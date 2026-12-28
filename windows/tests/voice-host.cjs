'use strict'
// Optional Windows-only native dependency probe. It never opens a microphone,
// starts a network session, plays media, or changes installed speech packs.
const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const { nativeCommand, decodePCM } = require('../desktop/voice-audio.cjs')
const { agentEnvironment } = require('../desktop/agents-platform.cjs')
const rows = []
const stamp = Date.now()
function run(file, args, commands, expected) {
  const start = Date.now()
  const result = spawnSync(file, args, {
    cwd: area,
    windowsHide: true,
    shell: false,
    env: { ...agentEnvironment('local', false, area), TMP: area, TEMP: area, TMPDIR: area },
    input: commands.map((item) => JSON.stringify(item) + '\n').join(''),
    maxBuffer: 4 * 1024 * 1024,
    timeout: 35000,
    encoding: 'utf8',
  })
  const events = String(result.stdout || '')
    .trim()
    .split(/\r?\n/)
    .filter(Boolean)
    .map((x) => JSON.parse(x.replace(/^\uFEFF/, '')))
  const summary = {
    expected,
    elapsed: Date.now() - start,
    code: result.status ?? result.error?.code ?? 'terminated',
    phases: [...new Set(events.map((e) => e.type))],
    error: events.find((e) => e.type === 'error')?.code,
  }
  rows.push(summary)
  return { events, summary }
}
const qa = path.resolve(process.env.JARVIS_QA || 'C:\\JarvisQA')
const area = path.resolve(process.env.JARVIS_TEST_ROOT || path.join(qa, 'profiles'), 'voice-host-' + stamp)
if (process.platform !== 'win32') throw Error('Windows only')
const service = process.env.JARVIS_SERVICE || path.join(qa, 'app', 'resources', 'service')
const python = process.env.JARVIS_PYTHON || path.join(qa, 'app', 'resources', 'runtime', 'python.exe')
fs.mkdirSync(area, { recursive: true })
try {
  const args = ['-IBu', '-X', 'utf8', path.join(service, 'voice_service.py')]
  const check = run(python, [...args, 'check', '--root', area], [], 'python-check')
  assert.equal(check.summary.code, 0)
  assert(check.events[0].ok)
  const close = run(python, [...args, 'codex', '--root', area], [{ op: 'stop' }], 'rtc-pipe-close')
  assert.equal(close.summary.code, 0)
  assert(!close.summary.error)
  for (const english of [true, false]) {
    const [file, opts] = nativeCommand(english)
    const speech = run(
      file,
      opts,
      [
        { op: 'speak', text: english ? 'Jarvis test' : '你好', id: 'one', rate: 0, part: 0 },
        { op: 'finish', id: 'one' },
        {
          op: 'speak',
          language: english ? 'zh' : 'en',
          text: english ? '你好' : 'English speech test',
          id: 'cross',
          rate: 0,
          part: 1,
        },
        { op: 'finish', id: 'cross' },
        { op: 'stop' },
      ],
      english ? 'system-speech-en' : 'system-speech-zh',
    )
    if (speech.summary.error === 'speech_pack' && !speech.events.some((e) => e.type === 'ready')) {
      speech.summary.unsupported = 'language_pack_or_runtime'
      continue
    }
    assert.equal(speech.summary.code, 0)
    assert.deepEqual(
      speech.events.filter((e) => e.type === 'finished').map((e) => e.id),
      ['one', 'cross'],
    )
    assert.deepEqual(
      speech.events.filter((e) => e.type === 'segment').map((e) => e.part),
      [0, 1],
    )
    speech.summary.bytes = speech.events
      .filter((e) => e.type === 'pcm' && e.id === 'one')
      .reduce((n, e) => n + decodePCM(e.pcm).length, 0)
    assert(speech.summary.bytes > 0)
    const cross = speech.events.filter((e) => e.id === 'cross')
    const language = english ? 'zh' : 'en'
    speech.summary.crossLanguage = language
    speech.summary.crossBytes = cross
      .filter((e) => e.type === 'pcm')
      .reduce((n, e) => n + decodePCM(e.pcm).length, 0)
    if (!speech.summary.crossBytes) {
      const warning = cross.find((e) => e.type === 'warning')
      assert.equal(warning?.code, 'speech_voice_' + language)
      speech.summary.crossWarning = warning.code
    } else
      assert.equal(
        cross.some((e) => e.type === 'warning'),
        false,
      )
  }
} finally {
  console.log(JSON.stringify(rows))
  fs.rmSync(area, { recursive: true, force: true, maxRetries: 8, retryDelay: 100 })
}
