'use strict'
const { spawn, execFile } = require('node:child_process')
const { join } = require('node:path')
const { StringDecoder } = require('node:string_decoder')
const { agentEnvironment } = require('./agents-platform.cjs')

function validRate(rate) {
  if (rate !== 16000 && rate !== 24000) throw Error('invalid_sample_rate')
  return rate
}
function checkedPCM(pcm) {
  if (!Buffer.isBuffer(pcm) || !pcm.length || pcm.length > 96000 || pcm.length % 2 !== 0)
    throw Error('invalid_pcm')
  return pcm
}
function decodePCM(value) {
  if (
    typeof value !== 'string' ||
    value.length > 128000 ||
    !/^[A-Za-z0-9+/]+={0,2}$/.test(value) ||
    value.length % 4
  )
    throw Error('invalid_pcm')
  const bytes = checkedPCM(Buffer.from(value, 'base64'))
  if (bytes.toString('base64') !== value) throw Error('invalid_pcm')
  return bytes
}
// Rational, causal linear resampler. Keep sub-frame phase and the previous
// sample across arbitrary IPC boundaries, including odd sample counts.
class PCMStream {
  constructor(input, output) {
    this.input = validRate(input)
    this.output = validRate(output)
    this.reset()
  }
  reset() {
    this.phase = 0
    this.last = null
  }
  push(bytes) {
    checkedPCM(bytes)
    if (this.input === this.output) return bytes
    const data = Buffer.allocUnsafe(2 * Math.ceil(((bytes.length / 2 + 1) * this.output) / this.input))
    let n = 0
    for (let i = 0; i < bytes.length; i += 2) {
      const value = bytes.readInt16LE(i)
      if (this.last === null) this.last = value
      this.phase += this.output
      while (this.phase >= this.input) {
        this.phase -= this.input
        data.writeInt16LE(Math.round(value + ((this.last - value) * this.phase) / this.output), n)
        n += 2
      }
      this.last = value
    }
    return data.subarray(0, n)
  }
}
// For the Windows Speech fallback only. The local neural engine and RTC
// adapter use their own gates from macOS.
function voiced(frame) {
  let energy = 0,
    change = 0,
    cross = 0,
    power = 0,
    mid = 0
  const n = frame.length / 2
  let previous = frame.readInt16LE(0),
    peak = 0,
    chunk = 0
  for (let i = 0; i < n; i++) {
    const v = frame.readInt16LE(i * 2)
    energy += v * v
    change += (v - previous) ** 2
    previous = v
    chunk += v * v
    if (i % 80 === 79) {
      peak = Math.max(peak, chunk)
      chunk = 0
    }
    if (i >= 6) {
      const pair = v + frame.readInt16LE((i - 6) * 2),
        center = frame.readInt16LE((i - 3) * 2)
      cross += pair * center
      power += pair * pair
      mid += center * center
    }
  }
  return (
    energy > n * 145 * 145 &&
    peak < energy * 0.72 &&
    change > 0.0003 * energy &&
    change < 0.9 * energy &&
    mid > 0 &&
    power - (cross * cross) / mid > 0.0005 * energy
  )
}
const STOP_HOLD_WORDS = new Set(['停止', '停下', '先停一下', '别说了', '先别说了', '停一下', '等一等', 'stop', 'cancel'])
const CONTINUATION_SUFFIXES = [
  '查一',
  '查',
  '查一下',
  '帮我',
  '等一下',
  '那个',
  '这个',
  '然后',
  '还有',
  '我想',
  '关于',
  '觉得',
  '对',
  '把',
  '和',
  '与',
  '给',
  '从',
  '在',
  '如果',
  '因为',
  '所以',
  '但是',
  '不过',
  '就是',
  '比如',
  '其实',
  '我们',
  '一下',
  '所有的',
  '刚才的',
]
// Adaptive silence hold budget matching macOS local_voice.py hold_frames (in 32ms frames).
function holdFrames(text = '', resumed = false, late = false) {
  const raw = String(text || '').trim()
  const s = raw.replace(/[\s。，、！？,.!?]+/g, '').toLowerCase()
  if (STOP_HOLD_WORDS.has(s)) return 13
  if (!s) return 70
  if (/[吗呢吧呀嘛]$/.test(s) || /[？?。！!]$/.test(raw)) return 43
  const tail = raw.slice(-24)
  const repeatRegex = resumed
    ? /(?:([\u3400-\u9fff])\1{2}|([\u3400-\u9fff]{2,4})\2|\b([a-z]{2,})\s+\3\b)$/i
    : /(?:([\u3400-\u9fff])\1{2}|([\u3400-\u9fff]{2,4})\2|\b([a-z]{2,})\s+\3\b)/i
  if (repeatRegex.test(tail)) return 70
  if (/[嗯呃啊]$/.test(s) || /\b(?:um|uh|er|erm)$/i.test(raw)) return 70
  if (CONTINUATION_SUFFIXES.some((suffix) => s.endsWith(suffix)) || /\b(?:and|or|but|then|about|the)$/i.test(raw))
    return 68
  if (late && !resumed) return 68
  return s.length <= 4 || /[0-9零一二三四五六七八九幺点]$/.test(s) ? 60 : 54
}
// Lower-threshold hysteresis detector once speech has already started,
// preventing quiet trailing syllables from falsely triggering silence.
function continuingVoiced(frame) {
  let energy = 0,
    change = 0
  const n = frame.length / 2
  let previous = frame.readInt16LE(0)
  for (let i = 0; i < n; i++) {
    const v = frame.readInt16LE(i * 2)
    energy += v * v
    change += (v - previous) ** 2
    previous = v
  }
  return energy > n * 85 * 85 && change > 0.0002 * energy && change < 0.92 * energy
}
class Utterance {
  constructor(onStart, onEnd, options = {}) {
    this.onStart = onStart
    this.onEnd = onEnd
    this.options = options
    this.reset()
  }
  reset() {
    this.pending = Buffer.alloc(0)
    this.frames = []
    this.n = 0
    this.trailing = 0
    this.started = false
    this.resumed = false
    this.voicedFrames = 0
    this.late = false
    this.partialText = ''
  }
  setPartial(text) {
    this.partialText = typeof text === 'string' ? text : ''
  }
  holdBudget() {
    if (typeof this.options.holdFrames === 'number') return this.options.holdFrames
    if (this.partialText || this.options.adaptive) {
      const target = holdFrames(this.partialText, this.resumed, this.late)
      return this.options.frameUnit === '32ms' ? target : Math.round((target * 32) / 20)
    }
    // Hysteresis: brief mid-sentence pauses extend hold budget slightly once
    // speech has resumed after a breath, without delaying short commands.
    return this.resumed && this.voicedFrames >= 30 ? 44 : 38
  }
  feed(chunk) {
    const input = Buffer.concat([this.pending, chunk])
    let offset = 0
    for (; offset + 640 <= input.length; offset += 640) {
      const block = input.subarray(offset, offset + 640)
      this.frames.push(block)
      const active = this.started ? voiced(block) || continuingVoiced(block) : voiced(block)
      if (active) {
        if (this.started && this.trailing >= 12) this.resumed = true
        this.n++
        this.voicedFrames++
        this.trailing = 0
      } else {
        this.trailing++
        if (this.trailing >= 22) this.late = true
        this.n = 0
      }
      if (!this.started && this.n >= 4) {
        this.started = true
        this.onStart()
      }
      if (!this.started && this.frames.length > 12) this.frames.shift()
      if (this.started && (this.trailing >= this.holdBudget() || this.frames.length >= 1300)) {
        const audio = Buffer.concat(this.frames)
        this.reset()
        this.onEnd(audio)
      }
    }
    this.pending = input.subarray(offset)
  }
}
// Voice selection is independent of the input recognizer. Numbers and
// punctuation follow their surrounding phrase. Never split surrogate pairs.
function speechSegments(text, fallback) {
  const result = []
  let value = '',
    language = '',
    length = 0
  const flush = () => {
    if (/[\p{L}\p{N}]/u.test(value)) result.push({ text: value.trim(), language: language || fallback })
    value = ''
    length = 0
  }
  for (const c of text) {
    const next = /\p{Script=Han}/u.test(c) ? 'zh' : /\p{Script=Latin}/u.test(c) ? 'en' : ''
    if (next && language && language !== next) flush()
    if (next) language = next
    value += c
    if (++length >= 80 || /[。！？!?；;\n]/.test(c)) flush()
  }
  flush()
  return result
}
// No text, voice command or path is interpolated into the PowerShell script.
// Only JSON on stdin crosses the boundary. No audio or transcripts on disk.
const nativeSpeech = String.raw`
$ErrorActionPreference='Stop'
[Console]::InputEncoding=New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding=New-Object System.Text.UTF8Encoding($false)
function Send-VoiceRecord($obj) { [Console]::WriteLine(($obj | ConvertTo-Json -Compress)); [Console]::Out.Flush() }
try {
 Add-Type -AssemblyName System.Speech
 $installed=[System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers()
 $culture=if ($args.Count) { $args[0] } else { [System.Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName }
 $choice=$installed | Where-Object { $_.Culture.TwoLetterISOLanguageName -eq $culture } | Select-Object -First 1
 if (-not $choice) { Send-VoiceRecord @{type='error';code='speech_pack'}; exit 1 }
 $asr=[System.Speech.Recognition.SpeechRecognitionEngine]::new($choice)
 $asr.LoadGrammar([System.Speech.Recognition.DictationGrammar]::new())
 $tts=$null
 $speakers=@()
 try {
   $tts=[System.Speech.Synthesis.SpeechSynthesizer]::new()
   $speakers=@($tts.GetInstalledVoices() | Where-Object { $_.Enabled })
 } catch { $speakers=@() }
 $format=[System.Speech.AudioFormat.SpeechAudioFormatInfo]::new(16000,[System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen,[System.Speech.AudioFormat.AudioChannel]::Mono)
 Send-VoiceRecord @{type='ready';voices=@($speakers | ForEach-Object { $_.VoiceInfo.Culture.TwoLetterISOLanguageName } | Select-Object -Unique)}
 while ($null -ne ($line=[Console]::ReadLine())) {
   $msg=ConvertFrom-Json -InputObject $line
   if ($msg.op -eq 'stop') { break }
   if ($msg.op -eq 'recognize') {
     $raw=[System.IO.MemoryStream]::new([Convert]::FromBase64String($msg.pcm))
     try {
       $asr.SetInputToAudioStream($raw,$format)
       $reply=$asr.Recognize()
       $text=if ($reply -and $reply.Confidence -ge .22) { $reply.Text } else { '' }
       Send-VoiceRecord @{type='final';text=$text;id=$msg.id}
     } finally { $asr.SetInputToNull(); $raw.Dispose() }
   }
   if ($msg.op -eq 'speak') {
     $language=if ($msg.language -in @('en','zh')) { $msg.language } else { $culture }
     $audible=$false
     foreach ($speaker in $speakers) {
       if ($speaker.VoiceInfo.Culture.TwoLetterISOLanguageName -ne $language) { continue }
       $wave=[System.IO.MemoryStream]::new()
       try {
         $tts.SelectVoice($speaker.VoiceInfo.Name)
         $tts.Rate=[int]$msg.rate
         $tts.SetOutputToAudioStream($wave,$format)
         $tts.Speak([string]$msg.text)
         $pcm=$wave.ToArray()
         # Some installed voices return only a silence pad for an unsupported phrase.
         for ($i=0; $i+1 -lt $pcm.Length; $i+=16) {
           if ([Math]::Abs([int][BitConverter]::ToInt16($pcm,$i)) -gt 32) { $audible=$true; break }
         }
       } catch { $audible=$false } finally {
         try { $tts.SetOutputToNull() } catch {}
         $wave.Dispose()
       }
       if ($audible) { break }
     }
     if ($audible) {
       for ($i=0; $i -lt $pcm.Length; $i+=3200) {
         Send-VoiceRecord @{type='pcm';id=$msg.id;pcm=[Convert]::ToBase64String($pcm,$i,[Math]::Min(3200,$pcm.Length-$i))}
       }
     } else {
       Send-VoiceRecord @{type='warning';id=$msg.id;code=('speech_voice_' + $language)}
     }
     Send-VoiceRecord @{type='segment';id=$msg.id;part=$msg.part}
   }
   if ($msg.op -eq 'finish') { Send-VoiceRecord @{type='finished';id=$msg.id} }
 }
 $asr.Dispose()
 if ($tts) { $tts.Dispose() }
} catch { Send-VoiceRecord @{type='error';code='speech_runtime'}; exit 1 }
`
function nativeCommand(english) {
  const file = join(
    process.env.SystemRoot || 'C:\\Windows',
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  )
  const source = nativeSpeech.replace(
    '$culture=if ($args.Count) { $args[0] } else { [System.Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName }',
    english ? "$culture='en'" : "$culture='zh'",
  )
  return [
    file,
    ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(source, 'utf16le').toString('base64')],
  ]
}
function speechCapabilities(cwd, run = execFile) {
  const [file, args] = nativeCommand(false)
  const script = [
    "$ErrorActionPreference='Stop'",
    'Add-Type -AssemblyName System.Speech',
    '[System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers() | ForEach-Object { [Console]::WriteLine($_.Culture.TwoLetterISOLanguageName) }',
    'try { $tts=[System.Speech.Synthesis.SpeechSynthesizer]::new(); $tts.GetInstalledVoices() | Where-Object { $_.Enabled } | ForEach-Object { [Console]::WriteLine("tts:" + $_.VoiceInfo.Culture.TwoLetterISOLanguageName) } } catch {} finally { if ($tts) { $tts.Dispose() } }',
  ].join('\n')
  args[args.length - 1] = Buffer.from(script, 'utf16le').toString('base64')
  return new Promise((resolve) =>
    run(
      file,
      args,
      {
        cwd,
        windowsHide: true,
        shell: false,
        timeout: 15000,
        env: { ...agentEnvironment('local', false, cwd), TEMP: cwd, TMP: cwd, TMPDIR: cwd },
      },
      (err, out) => {
        if (err) return resolve(null)
        const rows = new Set(String(out).trim().split(/\s+/))
        const languages = (prefix) => ['zh', 'en'].filter((key) => rows.has(prefix + key))
        resolve({ recognition: languages(''), synthesis: languages('tts:') })
      },
    ),
  )
}
async function speechLanguages(cwd, run) {
  return (await speechCapabilities(cwd, run))?.recognition ?? null
}
function jsonProcess(command, cwd, onMessage, onEnd, spawnChild = spawn) {
  let closed = false,
    ended = false,
    partial = ''
  const decoder = new StringDecoder('utf8')
  const [file, args] = command
  const child = spawnChild(file, args, {
    cwd,
    stdio: ['pipe', 'pipe', 'ignore'],
    windowsHide: true,
    shell: false,
    env: {
      ...agentEnvironment(args.includes('codex') ? 'codex' : 'local', false, cwd),
      PYTHONDONTWRITEBYTECODE: '1',
      TEMP: cwd,
      TMP: cwd,
      TMPDIR: cwd,
    },
  })
  const end = (code) => {
    if (!ended) {
      ended = true
      if (!closed) onEnd(code)
    }
  }
  child.stdin.on('error', () => end('voice_pipe'))
  child.once('error', () => end('voice_runtime'))
  child.once('close', () => end('voice_closed'))
  child.stdout.on('data', (chunk) => {
    if (closed || ended) return
    partial += decoder.write(chunk)
    let boundary
    while (!closed && !ended && (boundary = partial.indexOf('\n')) >= 0) {
      const line = partial.slice(0, boundary)
      partial = partial.slice(boundary + 1)
      if (line.trim()) {
        try {
          onMessage(JSON.parse(line))
        } catch {
          return end('voice_protocol')
        }
      }
    }
    if (partial.length > 16 * 1024 * 1024) end('voice_protocol')
  })
  const write = (value) => {
    if (closed || ended || child.stdin.destroyed) return false
    if (child.stdin.writableLength > 2 * 1024 * 1024) {
      end('voice_overflow')
      return false
    }
    child.stdin.write(JSON.stringify(value) + '\n')
    return true
  }
  return {
    write,
    close() {
      if (closed) return
      write({ op: 'stop' })
      closed = true
      child.stdin.end()
      if (child.exitCode == null) {
        const timer = setTimeout(() => {
          if (child.exitCode == null) child.kill()
        }, 5200)
        timer.unref()
        child.once('close', () => clearTimeout(timer))
      }
    },
  }
}
module.exports = {
  validRate,
  checkedPCM,
  decodePCM,
  PCMStream,
  voiced,
  continuingVoiced,
  holdFrames,
  hold_frames: holdFrames,
  Utterance,
  nativeCommand,
  speechSegments,
  speechCapabilities,
  speechLanguages,
  jsonProcess,
}
