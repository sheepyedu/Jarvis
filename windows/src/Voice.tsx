import React, { useCallback, useEffect, useRef, useState, useSyncExternalStore } from 'react'
import {
  AudioLines,
  CheckCircle2,
  Circle,
  CircleDashed,
  Download,
  Hand,
  Info,
  Loader2,
  Mic,
  MicOff,
  PhoneOff,
  Play,
  RefreshCw,
  RotateCw,
  Trash2,
  TriangleAlert,
  Volume2,
  VolumeX,
  WifiOff,
  X,
} from 'lucide-react'
import { call, on, toast } from './api'
import { Question } from './Chat'
import './Voice.css'

const voice = (m: string, p: Record<string, any> = {}) => call('voice.' + m, p)

const DEFAULT_VOICES = [
  'arbor',
  'aube',
  'breeze',
  'bubbie',
  'cove',
  'ember',
  'haetsal',
  'hanul',
  'himari',
  'juniper',
  'leher',
  'maple',
  'marin',
  'miko',
  'neer',
  'porto',
  'rindo',
  'rio',
  'rivage',
  'selva',
  'sol',
  'sonna',
  'spruce',
  'tinta',
  'vale',
  'viola',
]

const DEFAULT_MODELS = ['gpt-6.3-astra', 'gpt-6.2-sol', 'follow_home']

type LocalComponentInfo = {
  id: string
  title_zh: string
  title_en: string
  ready: boolean
  size_bytes: number
  source_url: string
  versions?: Record<string, string>
}

const DEFAULT_LOCAL_COMPONENTS: LocalComponentInfo[] = [
  {
    id: 'runtime',
    title_zh: 'Python / ONNX 运行时',
    title_en: 'Python / ONNX runtime',
    ready: false,
    size_bytes: 0,
    source_url: 'https://pypi.org/project/sherpa-onnx/',
  },
  {
    id: 'silero',
    title_zh: 'Silero VAD',
    title_en: 'Silero VAD',
    ready: false,
    size_bytes: 0,
    source_url: 'https://github.com/k2-fsa/sherpa-onnx/releases',
  },
  {
    id: 'zipformer',
    title_zh: 'Zipformer 双语流式识别',
    title_en: 'Zipformer bilingual streaming ASR',
    ready: false,
    size_bytes: 0,
    source_url: 'https://github.com/k2-fsa/sherpa-onnx/releases',
  },
  {
    id: 'melo',
    title_zh: 'MeloTTS 中英合成',
    title_en: 'MeloTTS Chinese / English speech',
    ready: false,
    size_bytes: 0,
    source_url: 'https://github.com/k2-fsa/sherpa-onnx/releases',
  },
]

const DEFAULT_CFG = {
  engine: 'codex',
  sampleRate: 24000,
  voice: 'marin',
  model: 'gpt-6.3-astra',
  speed: 1,
  mic: '',
  speaker: '',
  allowWeb: false,
  allowSpeechFallback: false,
  language: 'auto',
  installed: false,
  installing: false,
  voices: DEFAULT_VOICES,
  models: DEFAULT_MODELS,
  sandbox: false,
  active: false,
  finishingInChat: false,
}

const preferenceKeys = [
  'engine',
  'voice',
  'model',
  'sampleRate',
  'mic',
  'speaker',
  'language',
  'allowWeb',
  'allowSpeechFallback',
  'speed',
] as const

// ---------------------------------------------------------------------------
// Module-level Singleton VoiceController (Owns AudioContext, MediaStream & IPC)
// ---------------------------------------------------------------------------

export type VoiceCreateOptions = {
  agent?: string
  model?: string
  effort?: string
  tier?: string
  access?: string
  scope?: string
  [key: string]: any
}

type VoiceDockState = {
  active: boolean
  chatId: string
  state: string
  level: number
  muted: boolean
  quiet: boolean
  finishingInChat: boolean
  error: string
  warning: string
  partial: { user: string; assistant: string }
  turns: any[]
  approval: any
  question: any
  latency: number
  cfg: any
  connectStartedAt: number
}

// High-frequency audio RMS meters (60fps canvas & emblem read without React re-renders).
const liveMeters = {
  mic: 0,
  ai: 0,
}

let dockSnapshot: VoiceDockState = {
  active: false,
  chatId: '',
  state: 'idle',
  level: 0,
  muted: false,
  quiet: false,
  finishingInChat: false,
  error: '',
  warning: '',
  partial: { user: '', assistant: '' },
  turns: [],
  approval: null,
  question: null,
  latency: 0,
  cfg: { ...DEFAULT_CFG },
  connectStartedAt: 0,
}

const dockListeners = new Set<() => void>()
let lastDockLevelPush = 0

function notifyDock() {
  for (const fn of dockListeners) {
    try {
      fn()
    } catch {}
  }
}

function patchDock(next: Partial<VoiceDockState>) {
  let changed = false
  for (const key of Object.keys(next) as (keyof VoiceDockState)[]) {
    if (dockSnapshot[key] !== next[key]) {
      changed = true
      break
    }
  }
  if (!changed) return
  dockSnapshot = { ...dockSnapshot, ...next }
  notifyDock()
}

function pushLiveLevel(kind: 'mic' | 'ai', rms: number) {
  const safe = Number.isFinite(rms) && rms > 0 ? rms : 0
  liveMeters[kind] = safe
  const now = performance.now()
  if (now - lastDockLevelPush > 110) {
    lastDockLevelPush = now
    const display =
      dockSnapshot.state === 'speaking' ? liveMeters.ai : dockSnapshot.muted ? 0 : liveMeters.mic
    const normalized = normalizeVoiceLevel(display)
    if (Math.abs(normalized - dockSnapshot.level) > 0.02 || (normalized === 0 && dockSnapshot.level !== 0)) {
      patchDock({ level: normalized })
    }
  }
}

function subscribeDock(listener: () => void) {
  voiceController.ensureSubscribed()
  dockListeners.add(listener)
  return () => {
    dockListeners.delete(listener)
  }
}

function getDockSnapshot() {
  return dockSnapshot
}

export function setVoiceDock(open: boolean, chatId?: string, createOpts?: VoiceCreateOptions): void {
  if (open) {
    voiceController.open(chatId, createOpts)
  } else {
    void voiceController.close()
  }
}

export function useVoiceDock(): {
  active: boolean
  chatId: string
  state: string
  level: number
  finishingInChat: boolean
  open: (chatId?: string, createOpts?: VoiceCreateOptions) => void
  hangup: () => Promise<boolean>
  close: () => void
} {
  const snap = useSyncExternalStore(subscribeDock, getDockSnapshot, getDockSnapshot)
  const open = useCallback(
    (id?: string, createOpts?: VoiceCreateOptions) => setVoiceDock(true, id, createOpts),
    [],
  )
  const hangup = useCallback(() => voiceController.hangup(), [])
  const close = useCallback(() => setVoiceDock(false), [])
  return {
    active: snap.active,
    chatId: snap.chatId,
    state: snap.state,
    level: snap.level,
    finishingInChat: snap.finishingInChat,
    open,
    hangup,
    close,
  }
}

// ---------------------------------------------------------------------------
// Audio Worklet + Playback + Math Helpers (100% Mac VoiceBarView.swift parity)
// ---------------------------------------------------------------------------

// Noise gate at 0.0045; sub-linear perceptual boost matching Mac VoiceWaveMotion.normalize.
function normalizeVoiceLevel(input: number): number {
  if (!Number.isFinite(input)) return 0
  const gated = Math.max(0, input - 0.0045)
  if (gated <= 0) return 0
  return Math.min(1, Math.pow(gated / 0.1, 0.58))
}

const WORKLET_CODE = `
class JarvisVoiceCaptureProcessor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.size = 1024;
    this.buf = new Float32Array(this.size);
    this.offset = 0;
    this.rmsTick = 0;
  }
  process(inputs) {
    const channel = inputs[0] && inputs[0][0];
    if (!channel || !channel.length) return true;
    let sumSq = 0;
    for (let i = 0; i < channel.length; i++) {
      const s = channel[i];
      sumSq += s * s;
      this.buf[this.offset++] = s;
      if (this.offset >= this.size) {
        const frame = this.buf;
        let frameSq = 0;
        for (let j = 0; j < frame.length; j++) frameSq += frame[j] * frame[j];
        const rms = Math.sqrt(frameSq / frame.length);
        this.port.postMessage({ type: 'pcm', pcm: frame, rms }, [frame.buffer]);
        this.buf = new Float32Array(this.size);
        this.offset = 0;
      }
    }
    this.rmsTick++;
    if (this.rmsTick >= 3) {
      this.rmsTick = 0;
      this.port.postMessage({ type: 'rms', rms: Math.sqrt(sumSq / channel.length) });
    }
    return true;
  }
}
registerProcessor('jarvis-voice-capture', JarvisVoiceCaptureProcessor);
`

type Capture = {
  id: string
  chatId?: string
  engine?: string
  ctx?: AudioContext
  media?: MediaStream
  input?: MediaStreamAudioSourceNode
  worklet?: AudioWorkletNode
  processor?: ScriptProcessorNode
  analyser?: AnalyserNode
  silentGain?: GainNode
  streams: Set<AudioBufferSourceNode>
  speaker?: HTMLAudioElement
  output?: AudioNode
  next: number
  playing: boolean
  pending: number
  muted: boolean
  quiet: boolean
  ready: boolean
  opened: boolean
  createdFromLanding: boolean
  chatNavigated: boolean
  latency: number
  first: boolean
  closed: boolean
  finishingInChat: boolean
  startup?: number
  interrupting?: boolean
}

function encodePCM16(input: Float32Array): string {
  const bytes = new Uint8Array(input.length * 2)
  const view = new DataView(bytes.buffer)
  for (let i = 0; i < input.length; i++) {
    view.setInt16(i * 2, Math.max(-32768, Math.min(32767, Math.round(input[i] * 32768))), true)
  }
  let binary = ''
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000))
  }
  return btoa(binary)
}

function clearOutput(s: Capture) {
  for (const node of s.streams) {
    node.onended = null
    try {
      node.stop()
      node.disconnect()
    } catch {}
  }
  s.streams.clear()
  s.next = 0
  s.playing = false
  pushLiveLevel('ai', 0)
}

function stopMediaOnly(s: Capture) {
  window.clearTimeout(s.startup)
  clearOutput(s)
  s.media?.getTracks().forEach((track) => track.stop())
  s.media = undefined
  if (s.worklet) {
    s.worklet.port.onmessage = null
    try {
      s.worklet.disconnect()
    } catch {}
    s.worklet = undefined
  }
  if (s.processor) {
    s.processor.onaudioprocess = null
    try {
      s.processor.disconnect()
    } catch {}
    s.processor = undefined
  }
  try {
    s.analyser?.disconnect()
  } catch {}
  s.analyser = undefined
  try {
    s.silentGain?.disconnect()
  } catch {}
  s.silentGain = undefined
  try {
    s.input?.disconnect()
  } catch {}
  s.input = undefined
  if (s.speaker) {
    s.speaker.pause()
    s.speaker.srcObject = null
    s.speaker = undefined
  }
  if (s.ctx && s.ctx.state !== 'closed') s.ctx.close().catch(() => {})
  s.ctx = undefined
  pushLiveLevel('mic', 0)
  pushLiveLevel('ai', 0)
}

function teardown(s: Capture, force = false) {
  if (s.closed) return
  s.closed = true
  stopMediaOnly(s)
  voice('close', { id: s.id, ...(force ? { force: true } : {}) }).catch(() => {})
}

function outputPCM(s: Capture, base64: string, ended: () => void) {
  const ctx = s.ctx
  if (!ctx || s.closed || s.finishingInChat || s.quiet || ctx.state === 'closed') return
  const bytes = atob(base64)
  const n = bytes.length / 2
  const data = ctx.createBuffer(1, n, ctx.sampleRate)
  const samples = data.getChannelData(0)
  let sumSq = 0
  for (let i = 0; i < n; i++) {
    const x = bytes.charCodeAt(i * 2) | (bytes.charCodeAt(i * 2 + 1) << 8)
    const f = (x > 32767 ? x - 65536 : x) / 32768
    samples[i] = f
    sumSq += f * f
  }
  const chunkRms = n > 0 ? Math.sqrt(sumSq / n) : 0
  pushLiveLevel('ai', chunkRms)
  const source = ctx.createBufferSource()
  source.buffer = data
  source.connect(s.output!)
  s.streams.add(source)
  source.onended = () => {
    source.disconnect()
    s.streams.delete(source)
    if (s.closed || s.streams.size) return
    s.playing = false
    pushLiveLevel('ai', 0)
    voice('playback', { id: s.id, active: false }).catch(() => {})
    ended()
  }
  s.next = Math.max(ctx.currentTime + 0.007, s.next)
  source.start(s.next)
  s.next += data.duration
  if (!s.playing) {
    s.playing = true
    voice('playback', { id: s.id, active: true }).catch(() => {})
  }
}

async function attachAudioCapture(
  ctx: AudioContext,
  media: MediaStream,
  s: Capture,
  onFrame: (pcm: Float32Array, rms: number) => void,
  onRms: (rms: number) => void,
) {
  const input = ctx.createMediaStreamSource(media)
  const silentGain = ctx.createGain()
  silentGain.gain.value = 0
  silentGain.connect(ctx.destination)
  s.input = input
  s.silentGain = silentGain

  // Prefer modern AudioWorkletNode with inline Blob URL processor.
  if (ctx.audioWorklet && typeof AudioWorkletNode !== 'undefined' && typeof Blob !== 'undefined') {
    const url = URL.createObjectURL(new Blob([WORKLET_CODE], { type: 'application/javascript' }))
    try {
      await ctx.audioWorklet.addModule(url)
      URL.revokeObjectURL(url)
      if (s.closed) return
      const worklet = new AudioWorkletNode(ctx, 'jarvis-voice-capture', {
        numberOfInputs: 1,
        numberOfOutputs: 1,
        channelCount: 1,
      })
      worklet.port.onmessage = (ev) => {
        if (s.closed || s.finishingInChat) return
        const msg = ev.data
        if (!msg) return
        if (msg.type === 'rms') {
          onRms(s.muted ? 0 : msg.rms)
        } else if (msg.type === 'pcm' && msg.pcm) {
          onRms(s.muted ? 0 : msg.rms)
          if (s.ready && !s.muted) onFrame(msg.pcm, msg.rms)
        }
      }
      s.worklet = worklet
      input.connect(worklet)
      worklet.connect(silentGain)
      return
    } catch {
      URL.revokeObjectURL(url)
    }
  }

  // Graceful fallback to AnalyserNode + ScriptProcessorNode when AudioWorklet is unavailable.
  const analyser = ctx.createAnalyser()
  analyser.fftSize = 256
  const rmsBuf = new Float32Array(analyser.fftSize)
  const processor = ctx.createScriptProcessor(1024, 1, 1)
  processor.onaudioprocess = (e) => {
    if (s.closed || s.finishingInChat) return
    const data = e.inputBuffer.getChannelData(0)
    if (s.muted) {
      onRms(0)
      return
    }
    analyser.getFloatTimeDomainData(rmsBuf)
    let sum = 0
    for (let i = 0; i < rmsBuf.length; i++) sum += rmsBuf[i] * rmsBuf[i]
    const rms = Math.sqrt(sum / rmsBuf.length)
    onRms(rms)
    if (s.ready) onFrame(data, rms)
  }
  s.analyser = analyser
  s.processor = processor
  input.connect(analyser)
  analyser.connect(processor)
  processor.connect(silentGain)
}

class VoiceController {
  private session: Capture | null = null
  private starting = false
  private closing = false
  private subscribed = false
  private lang = 'zh'
  private sandbox: boolean | undefined = undefined
  private pendingCreateOpts: VoiceCreateOptions | null = null
  private interruptResetTimer: number | undefined = undefined

  syncContext(lang?: string, sandbox?: boolean) {
    if (lang) this.lang = lang
    if (typeof sandbox === 'boolean') {
      this.sandbox = sandbox
      if (dockSnapshot.cfg?.sandbox !== sandbox) {
        patchDock({ cfg: { ...dockSnapshot.cfg, sandbox } })
      }
    }
  }

  private resolveEnglish(): boolean {
    if (this.lang) return this.lang === 'en'
    if (typeof document !== 'undefined') return document.documentElement.lang?.startsWith('en') || false
    return false
  }

  private notifyLandingChatCreated(s: Capture) {
    if (s.createdFromLanding && !s.chatNavigated && s.chatId && typeof window !== 'undefined') {
      s.chatNavigated = true
      try {
        window.dispatchEvent(new CustomEvent('voice-chat-created', { detail: { chatId: s.chatId } }))
      } catch {}
    }
  }

  private resetToIdle() {
    window.clearTimeout(this.interruptResetTimer)
    this.interruptResetTimer = undefined
    liveMeters.mic = 0
    liveMeters.ai = 0
    this.pendingCreateOpts = null
    patchDock({
      active: false,
      chatId: '',
      state: 'idle',
      level: 0,
      muted: false,
      quiet: false,
      finishingInChat: false,
      error: '',
      warning: '',
      partial: { user: '', assistant: '' },
      approval: null,
      question: null,
      connectStartedAt: 0,
    })
  }

  ensureSubscribed() {
    if (this.subscribed) return
    if (typeof window === 'undefined' || !(window as any).jarvis?.on) return
    this.subscribed = true
    try {
      on('voice.event', (e: any) => {
        if (!e || typeof e !== 'object') return
        const s = this.session
        if (!s || s.closed || (e.id && s.id !== e.id)) {
          // Only handle out-of-band muted/state resets when no local session is active.
          if (!s && e.type === 'state' && e.phase === 'ended' && dockSnapshot.finishingInChat) {
            this.resetToIdle()
          }
          return
        }
        switch (e.type) {
          case 'state':
            if (e.phase === 'finishingInChat' || e.finishingInChat) {
              s.finishingInChat = true
              stopMediaOnly(s)
              patchDock({
                active: false,
                state: 'finishingInChat',
                finishingInChat: true,
                level: 0,
                connectStartedAt: 0,
              })
              return
            }
            if (e.phase === 'ended') {
              this.session = null
              s.closed = true
              stopMediaOnly(s)
              this.resetToIdle()
              return
            }
            if (e.phase === 'listening') {
              s.ready = true
              window.clearTimeout(s.startup)
            }
            if (e.phase === 'speaking' && s.quiet) {
              voice('playback', { id: s.id, active: false }).catch(() => {})
            }
            if (e.phase === 'thinking') {
              s.first = false
              s.latency = performance.now()
              this.notifyLandingChatCreated(s)
            }
            if (e.phase === 'speaking') {
              this.notifyLandingChatCreated(s)
            }
            if (e.phase !== 'listening' || !s.playing) {
              patchDock({
                state: e.phase,
                ...(e.phase !== 'connecting' ? { connectStartedAt: 0 } : {}),
              })
            }
            break
          case 'muted': {
            const muted = !!e.muted
            s.muted = muted
            if (muted) liveMeters.mic = 0
            patchDock({ muted })
            break
          }
          case 'approval':
            patchDock({ approval: e })
            break
          case 'approvalClosed':
            if (dockSnapshot.approval?.requestId === e.requestId) {
              patchDock({ approval: null })
            }
            break
          case 'error':
            this.forceClose(String(e.code || 'voice_runtime'))
            break
          case 'warning':
            patchDock({ warning: String(e.code || '') })
            break
          case 'interrupt':
            s.interrupting = false
            clearOutput(s)
            if (!e.preservedTools) {
              patchDock({
                question: null,
                partial: { ...dockSnapshot.partial, assistant: '' },
                state: 'interrupted',
              })
              window.clearTimeout(this.interruptResetTimer)
              this.interruptResetTimer = window.setTimeout(() => {
                if (this.session === s && !s.closed && !s.finishingInChat) {
                  if (dockSnapshot.state === 'interrupted') patchDock({ state: 'listening' })
                }
              }, 300)
            }
            break
          case 'speech':
            s.latency = performance.now()
            s.first = false
            break
          case 'pcm':
            if (s.interrupting || s.quiet || s.finishingInChat) break
            if (!s.first && s.latency) {
              patchDock({ latency: Math.round(performance.now() - s.latency) })
              s.first = true
            }
            if (!(this.sandbox ?? dockSnapshot.cfg?.sandbox)) {
              outputPCM(s, e.pcm, () => {
                if (this.session === s && !s.closed && !s.finishingInChat && dockSnapshot.state === 'speaking') {
                  patchDock({ state: 'listening' })
                }
              })
            }
            break
          case 'transcript': {
            const nextPartial = { ...dockSnapshot.partial, [e.role]: e.final ? '' : e.text }
            const nextTurns =
              e.final && e.text ? [...dockSnapshot.turns.slice(-49), e] : dockSnapshot.turns
            if (e.final && e.text?.trim()) {
              this.notifyLandingChatCreated(s)
            }
            patchDock({
              ...(e.final && e.role === 'user' ? { warning: '' } : {}),
              partial: nextPartial,
              turns: nextTurns,
            })
            break
          }
        }
      })

      on('turn', (m: any) => {
        const s = this.session
        if (!s || s.closed || s.engine === 'codex' || s.chatId !== m?.chatId) return
        patchDock({ question: m.running && m.question ? m : null })
      })
    } catch {}

    if (typeof document !== 'undefined') {
      document.addEventListener('visibilitychange', () => {
        const s = this.session
        if (s && !s.closed && !s.finishingInChat && document.visibilityState === 'hidden') {
          void this.hangup()
        }
      })
    }
    if (typeof window !== 'undefined') {
      window.addEventListener('beforeunload', () => {
        const s = this.session
        if (s && !s.closed && !s.finishingInChat) {
          teardown(s, true)
        }
      })
    }
  }

  open(chatId?: string, createOpts?: VoiceCreateOptions) {
    this.ensureSubscribed()
    if ((this.session && !this.session.closed && !this.session.finishingInChat) || this.starting) {
      patchDock({ active: true })
      return
    }
    if (this.session?.finishingInChat) {
      patchDock({ active: true, state: 'finishingInChat', finishingInChat: true })
      return
    }
    const nextChatId = typeof chatId === 'string' ? chatId : ''
    this.pendingCreateOpts = nextChatId ? null : createOpts ? { ...createOpts } : null
    patchDock({
      active: true,
      chatId: nextChatId,
      state: 'connecting',
      connectStartedAt: performance.now(),
      level: 0,
      muted: false,
      quiet: false,
      finishingInChat: false,
      error: '',
      warning: '',
      partial: { user: '', assistant: '' },
      turns: [],
      approval: null,
      question: null,
      latency: 0,
    })
    void this.begin()
  }

  async begin(overrideCfg?: any): Promise<void> {
    this.ensureSubscribed()
    if ((this.session && !this.session.closed) || this.starting) return
    this.starting = true

    const s: Capture = {
      id: crypto.randomUUID(),
      streams: new Set(),
      pending: 0,
      next: 0,
      muted: false,
      quiet: false,
      playing: false,
      ready: false,
      opened: false,
      createdFromLanding: false,
      chatNavigated: false,
      latency: 0,
      first: false,
      closed: false,
      finishingInChat: false,
    }
    this.session = s
    s.startup = window.setTimeout(() => {
      if (this.session === s && !s.ready && !s.closed) this.forceClose('voice_timeout')
    }, 24000)

    patchDock({
      active: true,
      state: 'connecting',
      connectStartedAt: performance.now(),
      finishingInChat: false,
      latency: 0,
      muted: false,
      quiet: false,
      error: '',
      warning: '',
      turns: [],
      partial: { user: '', assistant: '' },
      approval: null,
      question: null,
    })

    try {
      let currentCfg = overrideCfg
      if (!currentCfg) {
        try {
          const remoteStatus = await voice('status')
          if (s.closed) return
          currentCfg = { ...DEFAULT_CFG, ...remoteStatus }
        } catch {
          currentCfg = { ...DEFAULT_CFG, ...dockSnapshot.cfg }
        }
      }
      if (s.closed) return
      const isSandbox = typeof this.sandbox === 'boolean' ? this.sandbox : !!currentCfg.sandbox
      currentCfg = { ...DEFAULT_CFG, ...currentCfg, sandbox: isSandbox }
      patchDock({ cfg: currentCfg })

      if (!isSandbox) {
        const sampleRate = currentCfg.engine === 'codex' ? 24000 : currentCfg.sampleRate || 24000
        const ctx = new AudioContext({ sampleRate, latencyHint: 'interactive' })
        s.ctx = ctx
        await ctx.resume()
        if (s.closed) {
          stopMediaOnly(s)
          return
        }
        const constraints: MediaTrackConstraints = {
          channelCount: 1,
          autoGainControl: true,
          noiseSuppression: true,
          echoCancellation: true,
        }
        if (currentCfg.mic) constraints.deviceId = { exact: currentCfg.mic }
        const media = await navigator.mediaDevices.getUserMedia({ audio: constraints, video: false })
        if (s.closed) {
          media.getTracks().forEach((tr) => tr.stop())
          stopMediaOnly(s)
          return
        }
        s.media = media
        const track = media.getAudioTracks()[0]
        track.onended = () => {
          if (!s.closed && !s.finishingInChat) this.forceClose('device_lost')
        }
        if (currentCfg.speaker) {
          const dest = ctx.createMediaStreamDestination()
          const speaker = new Audio()
          s.speaker = speaker
          speaker.srcObject = dest.stream
          if (typeof (speaker as any).setSinkId === 'function') {
            await (speaker as any).setSinkId(currentCfg.speaker)
          }
          if (s.closed) {
            stopMediaOnly(s)
            return
          }
          await speaker.play()
          if (s.closed) {
            stopMediaOnly(s)
            return
          }
          s.output = dest
        } else {
          s.output = ctx.destination
        }

        await attachAudioCapture(
          ctx,
          media,
          s,
          (pcmData) => {
            if (!s.ready || s.closed || s.finishingInChat || s.muted) return
            if (s.pending > 12) {
              this.forceClose('voice_overflow')
              return
            }
            s.pending++
            voice('pcm', { id: s.id, pcm: encodePCM16(pcmData) })
              .catch(() => {
                if (!s.closed && !s.finishingInChat) this.forceClose('voice_closed')
              })
              .finally(() => s.pending--)
          },
          (rms) => {
            pushLiveLevel('mic', s.muted ? 0 : rms)
          },
        )
        if (s.closed) {
          stopMediaOnly(s)
          return
        }
      }

      let targetChatId = dockSnapshot.chatId
      if (!targetChatId) {
        const createPayload: Record<string, any> = { work: false }
        const opts = this.pendingCreateOpts
        if (opts && typeof opts === 'object') {
          for (const key of ['agent', 'model', 'effort', 'tier', 'access', 'scope'] as const) {
            if (opts[key] !== undefined && opts[key] !== '') createPayload[key] = opts[key]
          }
        }
        const chat = await call('chat.create', createPayload)
        if (s.closed) return
        targetChatId = chat.id
        s.createdFromLanding = true
        s.chatNavigated = false
      }
      s.chatId = targetChatId
      s.engine = currentCfg.engine
      patchDock({ chatId: targetChatId })
      await voice('open', {
        ...currentCfg,
        english: this.resolveEnglish(),
        id: s.id,
        chatId: targetChatId,
      })
      if (s.closed) {
        voice('close', { id: s.id, force: true }).catch(() => {})
        return
      }
      s.opened = true
    } catch (e: any) {
      if (!s.closed && this.session === s) {
        this.forceClose(e?.name === 'Error' ? e.message : e?.name || 'voice_runtime')
      }
    } finally {
      this.starting = false
    }
  }

  async hangup(): Promise<boolean> {
    if (this.closing) return dockSnapshot.finishingInChat
    const s = this.session
    if (s && s.finishingInChat) {
      patchDock({ active: false })
      return true
    }
    if (s && !s.closed) {
      this.closing = true
      stopMediaOnly(s)
      window.clearTimeout(this.interruptResetTimer)
      this.interruptResetTimer = undefined
      if (!s.opened && !s.ready) {
        s.closed = true
        if (this.session === s) this.session = null
        this.closing = false
        this.resetToIdle()
        return false
      }
      try {
        const res = await voice('hangup', { id: s.id })
        if (res?.finishingInChat || s.finishingInChat) {
          s.finishingInChat = true
          patchDock({
            active: false,
            state: 'finishingInChat',
            finishingInChat: true,
            level: 0,
            connectStartedAt: 0,
          })
          this.closing = false
          return true
        }
      } catch {
        teardown(s, true)
      }
      if (this.session === s) this.session = null
      s.closed = true
      this.closing = false
      this.resetToIdle()
      return false
    }
    this.session = null
    this.resetToIdle()
    return false
  }

  async close(): Promise<boolean> {
    return this.hangup()
  }

  forceClose(code = '') {
    const s = this.session
    this.session = null
    this.closing = false
    if (s && !s.closed) teardown(s, true)
    window.clearTimeout(this.interruptResetTimer)
    this.interruptResetTimer = undefined
    liveMeters.mic = 0
    liveMeters.ai = 0
    if (code) {
      patchDock({
        state: 'error',
        error: code,
        level: 0,
        finishingInChat: false,
        approval: null,
        question: null,
        partial: { user: '', assistant: '' },
        connectStartedAt: 0,
      })
    } else {
      this.resetToIdle()
    }
  }

  mute(nextMuted?: boolean) {
    const s = this.session
    if (!s || s.closed || s.finishingInChat) return
    s.muted = typeof nextMuted === 'boolean' ? nextMuted : !s.muted
    s.media?.getAudioTracks().forEach((tr) => (tr.enabled = !s.muted))
    if (s.muted) {
      pushLiveLevel('mic', 0)
      patchDock({ muted: true, partial: { ...dockSnapshot.partial, user: '' } })
    } else {
      patchDock({ muted: false })
    }
    voice('mute', { id: s.id, muted: s.muted }).catch(toast)
  }

  toggleQuiet() {
    const s = this.session
    if (!s || s.closed || s.finishingInChat) return
    s.quiet = !s.quiet
    patchDock({ quiet: s.quiet })
    if (s.quiet) {
      clearOutput(s)
      voice('playback', { id: s.id, active: false }).catch(toast)
    }
  }

  interrupt() {
    const s = this.session
    if (!s || s.closed || s.finishingInChat) return
    s.interrupting = true
    clearOutput(s)
    voice('interrupt', { id: s.id }).catch(() => {
      if (this.session === s) this.forceClose('voice_closed')
    })
  }

  answer(requestId: string, accept: boolean) {
    const s = this.session
    if (!s || s.closed) return
    voice('answer', { id: s.id, requestId, accept }).catch(toast)
  }

  answerQuestion(args: any) {
    const q = dockSnapshot.question
    if (!q) return
    call('chat.answer', { ...args, id: q.id, chatId: q.chatId })
      .then((ok) => {
        if (ok && dockSnapshot.question?.id === q.id) patchDock({ question: null })
      })
      .catch(toast)
  }

  simulate(kind: string) {
    const s = this.session
    if (!s || s.closed) return
    voice('simulate', { id: s.id, kind }).catch(toast)
  }
}

const voiceController = new VoiceController()

// ---------------------------------------------------------------------------
// 60fps 3-Strand Aurora Wave Canvas (Direct port of Mac VoiceBarView.swift)
// ---------------------------------------------------------------------------

function isLightTheme(): boolean {
  return typeof document !== 'undefined' && document.documentElement.classList.contains('light')
}

function auroraPalette(light: boolean): string[] {
  return light
    ? ['#4fa1cc', '#5e85bf', '#7eb6d9']
    : ['#0d32ff', '#06dbff', '#7417ff', '#e32fff']
}

function VoiceWavesCanvas({
  mode,
  muted,
  paused,
}: {
  mode: 'listening' | 'speaking' | 'breathing' | 'idle'
  muted: boolean
  paused: boolean
}) {
  const canvasRef = useRef<HTMLCanvasElement>(null)
  const propsRef = useRef({ mode, muted, paused })
  propsRef.current = { mode, muted, paused }

  useEffect(() => {
    const canvas = canvasRef.current
    if (!canvas) return
    const ctx = canvas.getContext('2d')
    if (!ctx) return

    let raf = 0
    let width = 0
    let height = 0
    let dpr = Math.min(window.devicePixelRatio || 1, 2)
    let phase = 1.1
    let level = 0
    let lastTime = performance.now()

    const reduceMotion =
      typeof window !== 'undefined' &&
      window.matchMedia?.('(prefers-reduced-motion: reduce)').matches

    const resize = () => {
      const rect = canvas.getBoundingClientRect()
      width = Math.max(20, rect.width)
      height = Math.max(20, rect.height)
      dpr = Math.min(window.devicePixelRatio || 1, 2)
      canvas.width = Math.round(width * dpr)
      canvas.height = Math.round(height * dpr)
    }
    resize()
    let ro: ResizeObserver | null = null
    if (typeof ResizeObserver !== 'undefined') {
      ro = new ResizeObserver(resize)
      ro.observe(canvas)
    }

    const draw = (now: number) => {
      const { mode: curMode, muted: curMuted, paused: curPaused } = propsRef.current
      const still = reduceMotion || curPaused || curMode === 'idle'
      const dt = Math.min(0.1, Math.max(0, (now - lastTime) / 1000))
      lastTime = now

      const rawRms =
        curMode === 'speaking'
          ? liveMeters.ai
          : curMode === 'listening' && !curMuted
            ? liveMeters.mic
            : 0
      const target = normalizeVoiceLevel(rawRms)

      // Asymmetric envelope smoothing: 32ms attack / 150ms decay (exact Mac VoiceWaveMotion).
      if (!still) {
        const tau = target > level ? 0.032 : 0.15
        const decay = Math.exp(-dt / tau)
        const area = target * dt + (level - target) * tau * (1 - decay)
        phase += dt * 0.9 + area * 6.2
        level = target + (level - target) * decay
      }

      const drawPhase = still ? 1.1 : phase
      const energy = still
        ? 0.03
        : curMode === 'breathing'
          ? 0.09 + 0.06 * Math.sin(drawPhase * 1.45)
          : level

      ctx.save()
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
      ctx.clearRect(0, 0, width, height)

      const light = isLightTheme()
      const colors = auroraPalette(light)
      const grad = ctx.createLinearGradient(0, 0, width, 0)
      colors.forEach((c, idx) => grad.addColorStop(idx / Math.max(1, colors.length - 1), c))

      const amplitude = height * (0.028 + energy * 0.335)
      const steps = Math.max(36, Math.min(180, Math.floor(width / 2)))

      for (let strand = 0; strand < 3; strand++) {
        const offset = (strand * 2 * Math.PI) / 3
        const edgeX = new Float32Array(steps + 1)
        const edgeY = new Float32Array(steps + 1)
        const foldY = new Float32Array(steps + 1)

        for (let i = 0; i <= steps; i++) {
          const u = i / steps
          const taper = Math.sin(Math.PI * u)
          const a = 3.6 * Math.PI * u - drawPhase + offset
          const b = 5.4 * Math.PI * u + 0.64 * drawPhase + offset * 0.8
          const wave = 0.72 * Math.sin(a + 0.42 * Math.cos(b)) + 0.28 * Math.sin(b)
          const x = u * width
          const y = height / 2 + amplitude * taper * wave
          const ribbonW = taper * (0.7 + 0.36 * amplitude) * Math.sin(a * 0.66 + 0.7 * drawPhase + offset)
          edgeX[i] = x
          edgeY[i] = y
          foldY[i] = y + ribbonW
        }

        // 1. Soft bloom pass
        ctx.save()
        ctx.beginPath()
        for (let i = 0; i <= steps; i++) {
          if (i === 0) ctx.moveTo(edgeX[i], edgeY[i])
          else ctx.lineTo(edgeX[i], edgeY[i])
        }
        ctx.strokeStyle = grad
        ctx.lineWidth = 1.8 + 4.2 * energy
        ctx.globalAlpha = (light ? 0.16 : 0.3) + 0.42 * energy
        ctx.shadowColor = light ? colors[0] : colors[1]
        ctx.shadowBlur = 3 + 5 * energy
        ctx.stroke()
        ctx.restore()

        // 2. Translucent ribbon veil fill
        ctx.save()
        ctx.beginPath()
        for (let i = 0; i <= steps; i++) {
          if (i === 0) ctx.moveTo(edgeX[i], edgeY[i])
          else ctx.lineTo(edgeX[i], edgeY[i])
        }
        for (let i = steps; i >= 0; i--) {
          ctx.lineTo(edgeX[i], foldY[i])
        }
        ctx.closePath()
        ctx.fillStyle = grad
        ctx.globalAlpha = 0.14 + 0.28 * energy
        ctx.fill()
        ctx.restore()

        // 3. Crisp primary aurora strand
        ctx.save()
        ctx.beginPath()
        for (let i = 0; i <= steps; i++) {
          if (i === 0) ctx.moveTo(edgeX[i], edgeY[i])
          else ctx.lineTo(edgeX[i], edgeY[i])
        }
        ctx.strokeStyle = grad
        ctx.lineWidth = 1.1 + 0.6 * energy
        ctx.globalAlpha = 0.88 + 0.12 * energy
        ctx.stroke()

        // 4. Specular white highlight hairline
        ctx.strokeStyle = '#ffffff'
        ctx.lineWidth = 0.45
        ctx.globalAlpha = light ? 0.16 + 0.16 * energy : 0.32 + 0.3 * energy
        ctx.stroke()
        ctx.restore()
      }

      ctx.restore()
      if (!still) {
        raf = requestAnimationFrame(draw)
      }
    }

    raf = requestAnimationFrame(draw)
    return () => {
      cancelAnimationFrame(raf)
      ro?.disconnect()
    }
  }, [mode, muted, paused])

  return (
    <canvas
      ref={canvasRef}
      className="wv-waves-canvas"
      aria-hidden="true"
      data-testid="voice-waves-canvas"
    />
  )
}

// Speaker indicator with 3 arcs driven live by rendered assistant PCM RMS.
function VoiceSpeakerBadge() {
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    let raf = 0
    const tick = () => {
      const strength = normalizeVoiceLevel(liveMeters.ai)
      ref.current?.style.setProperty('--ai-strength', strength.toFixed(3))
      raf = requestAnimationFrame(tick)
    }
    raf = requestAnimationFrame(tick)
    return () => cancelAnimationFrame(raf)
  }, [])
  return (
    <div ref={ref} className="wv-indicator wv-indicator-speaker" aria-hidden="true">
      <Volume2 size={14} />
    </div>
  )
}

// ---------------------------------------------------------------------------
// VoiceLandingEmblem — Subtle aurora glow emblem on empty Home landing
// ---------------------------------------------------------------------------

export function VoiceLandingEmblem({ lang }: { lang: string }): React.ReactElement | null {
  const dock = useVoiceDock()
  const emblemRef = useRef<HTMLDivElement>(null)
  const en = lang === 'en'
  const t = (a: string, b: string) => (en ? b : a)

  useEffect(() => {
    if (!dock.active && !dock.finishingInChat) return
    const reduce =
      typeof window !== 'undefined' &&
      window.matchMedia?.('(prefers-reduced-motion: reduce)').matches
    if (reduce) return
    let raf = 0
    let smooth = 0
    let last = performance.now()
    const tick = (now: number) => {
      const dt = Math.min(0.1, Math.max(0, (now - last) / 1000))
      last = now
      const raw = dockSnapshot.state === 'speaking' ? liveMeters.ai : dockSnapshot.muted ? 0 : liveMeters.mic
      const target = normalizeVoiceLevel(raw)
      const tau = target > smooth ? 0.032 : 0.15
      smooth = target + (smooth - target) * Math.exp(-dt / tau)
      emblemRef.current?.style.setProperty('--emblem-energy', smooth.toFixed(3))
      raf = requestAnimationFrame(tick)
    }
    raf = requestAnimationFrame(tick)
    return () => cancelAnimationFrame(raf)
  }, [dock.active, dock.finishingInChat])

  if (!dock.active && !dock.finishingInChat) return null

  const failed = dock.state === 'error'
  const muted = dockSnapshot.muted
  const subtitle = dock.finishingInChat
    ? t('正在聊天中继续完成…', 'Finishing in chat…')
    : failed
      ? t('语音连接失败', 'Voice connection failed')
      : dock.state === 'connecting'
        ? t('正在连接…', 'Connecting…')
        : dock.state === 'thinking'
          ? t('思考中…', 'Thinking…')
          : dock.state === 'speaking'
            ? t('正在回答', 'Speaking')
            : dock.state === 'interrupted'
              ? t('已打断', 'Interrupted')
              : muted
                ? t('已静音', 'Muted')
                : t('聆听中', 'Listening')

  return (
    <div
      className={'wv-landing-emblem' + (failed ? ' is-error' : '') + (muted ? ' is-muted' : '')}
      ref={emblemRef}
      data-testid="voice-landing-emblem"
      aria-live="polite"
    >
      <div className="wv-landing-orb" aria-hidden="true">
        {failed ? (
          <TriangleAlert size={22} />
        ) : muted ? (
          <MicOff size={22} />
        ) : (
          <AudioLines size={24} />
        )}
      </div>
      <span className="wv-landing-subtitle">{subtitle}</span>
    </div>
  )
}

// ---------------------------------------------------------------------------
// Shared Localized Error Dictionary & Helpers
// ---------------------------------------------------------------------------

function makeErrors(t: (a: string, b: string) => string): Record<string, string> {
  return {
    voice_codex_missing: t(
      '没有找到 Codex 可执行文件，请在设置中检查路径。',
      'Codex not found. Check the executable path in Settings.',
    ),
    voice_busy: t('另一个通话或安装正在进行。', 'Another call or installation is active.'),
    voice_chat_busy: t('请等待当前文字回复结束后再开始。', 'Wait for the current text reply to finish.'),
    voice_reply_failed: t('未获得回复，可以重新说一次。', 'No reply received. You can try again.'),
    voice_steer_failed: t(
      '未确认本轮补充是否送达。请查看聊天记录后再决定是否重说。',
      'The follow-up could not be confirmed. Check the chat before repeating it.',
    ),
    voice_timeout: t(
      '语音连接超时，请检查麦克风权限或网络后重试。',
      'Voice connection timed out. Check microphone access or the network, then retry.',
    ),
    voice_closed: t('语音连接已断开，请重新连接。', 'Voice disconnected. Please reconnect.'),
    voice_context_changed: t(
      '会话或访问范围已更改，请重新连接。',
      'The conversation or access scope changed. Please reconnect.',
    ),
    voice_pipe: t('语音进程连接已中断，请重连。', 'The speech process disconnected. Please reconnect.'),
    voice_protocol: t(
      '语音服务返回异常，请重新连接。',
      'The voice service returned an invalid response. Please reconnect.',
    ),
    voice_runtime: t(
      '语音服务不可用，请检查组件后重试。',
      'Voice service unavailable. Check speech components and retry.',
    ),
    local: t(
      '本地语音模型启动失败，请检查安装。',
      'The local voice models failed to start. Check the installation.',
    ),
    tts: t(
      '本地语音合成启动失败，请检查 MeloTTS 安装。',
      'Local speech synthesis failed. Check your MeloTTS installation.',
    ),
    speech_voice_en: t(
      'Windows 无法朗读英文部分，已保留完整字幕。请检查英语语音包。',
      'Windows could not read the English passages. The full transcript is available. Check your English voice pack.',
    ),
    speech_voice_zh: t(
      'Windows 无法朗读中文部分，已保留完整字幕。请检查中文语音包。',
      'Windows could not read the Chinese passages. The full transcript is available. Check your Chinese voice pack.',
    ),
    speech_text_only: t(
      '本次回复仅显示字幕，可以继续说话。',
      'This reply is text only. You can keep speaking.',
    ),
    missing_module: t('缺少 WebRTC 运行组件。', 'WebRTC components are missing.'),
    voice_not_installed: t('请先在语音设置中安装本地语音模型。', 'Install the local speech models in Voice settings first.'),
    speech_runtime: t(
      'Windows 语音服务不可用，请改用本地模型。',
      'Windows Speech is unavailable. Choose local models instead.',
    ),
    speech_pack: t(
      '当前语言的 Windows 语音包不可用，请在语言设置中安装，或改用本地模型。',
      'The Windows speech pack is unavailable. Install it in Language settings or use local models.',
    ),
    NotAllowedError: t(
      '麦克风访问被拒绝，请检查 Windows 麦克风隐私设置。',
      'Microphone access denied. Check Windows microphone privacy settings.',
    ),
    NotFoundError: t('找不到麦克风，请检查设备。', 'No microphone found. Check your input device.'),
    NotReadableError: t(
      '无法使用所选设备，请检查连接与占用。',
      'Check that the selected device is connected and available.',
    ),
    OverconstrainedError: t(
      '所选设备无法使用，请重新选择。',
      'The selected device is unavailable. Choose another device.',
    ),
    device_lost: t(
      '音频设备已断开，请重新选择后再连接。',
      'Audio device disconnected. Select a device and reconnect.',
    ),
    voice_overflow: t('处理音频跟不上输入速度，请重连。', 'Audio processing fell behind. Please reconnect.'),
    webrtc: t(
      '实时音频连接失败，请检查网络及 Codex 登录状态。',
      'Real-time audio connection failed. Check the network and Codex sign-in.',
    ),
    transcript_unsaved: t('转写未能保存到当前会话。', 'Could not save the transcript in this chat.'),
    codex: t(
      'Codex 实时会话未能启动，请检查登录和模型权限。',
      'Could not start Codex realtime. Check sign-in and model permissions.',
    ),
    codex_version: t(
      '请升级支持实时语音的 Codex。',
      'Update Codex to a version with realtime audio support.',
    ),
    setup: t(
      '安装失败，请检查网络与磁盘空间。',
      'Installation failed. Check the network and available space.',
    ),
  }
}

function formatSizeMB(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 MB'
  const mb = bytes / 1_000_000
  return (mb >= 100 ? mb.toFixed(0) : mb >= 10 ? mb.toFixed(1) : mb.toFixed(2)) + ' MB'
}

// ---------------------------------------------------------------------------
// VoiceRibbonBar — Pure Stateless View over Singleton VoiceController
// ---------------------------------------------------------------------------

export function VoiceRibbonBar({
  lang,
  chatId,
  sandbox = false,
  close,
  inline = false,
}: {
  lang: string
  chatId?: string
  sandbox?: boolean
  close?: () => void
  inline?: boolean
}): React.ReactElement {
  const en = lang === 'en'
  const t = (a: string, b: string) => (en ? b : a)
  const errors = makeErrors(t)

  const snap = useSyncExternalStore(subscribeDock, getDockSnapshot, getDockSnapshot)
  const [connectElapsed, setConnectElapsed] = useState<number>(0)

  useEffect(() => {
    voiceController.syncContext(lang, sandbox)
  }, [lang, sandbox])

  const status = snap.state
  const finishingInChat = snap.finishingInChat
  const error = snap.error
  const warning = snap.warning
  const muted = snap.muted
  const quiet = snap.quiet
  const partial = snap.partial
  const turns = snap.turns
  const approval = snap.approval
  const question = snap.question
  const latency = snap.latency
  const cfg = snap.cfg || DEFAULT_CFG

  // Track connecting elapsed time (> 1.5s shows concise sub-detail).
  useEffect(() => {
    if (status !== 'connecting' || !snap.connectStartedAt) {
      setConnectElapsed(0)
      return
    }
    const update = () => setConnectElapsed(Math.max(0, (performance.now() - snap.connectStartedAt) / 1000))
    update()
    const timer = window.setInterval(update, 400)
    return () => window.clearInterval(timer)
  }, [status, snap.connectStartedAt])

  const teamQuestions: Record<string, string> = {
    create: t('创建协作组？', 'Create a team?'),
    rename: t('更改协作组名称？', 'Rename the team?'),
    add_member: t('添加协作组成员？', 'Add a team member?'),
    rename_member: t('更改成员名称？', 'Rename the team member?'),
    remove_member: t('移除协作组成员？', 'Remove the team member?'),
    create_board: t('创建协作组公告板？', 'Create a team board?'),
  }

  const approvalText = (details: Record<string, any>) => {
    const fieldLabels: Record<string, string> = {
      team: t('协作组', 'Team'),
      member: t('成员', 'Member'),
      name: t('名称', 'Name'),
      title: t('标题', 'Title'),
      board: t('公告板', 'Board'),
      board_title: t('公告板标题', 'Board title'),
      document: t('文档', 'Document'),
      section: t('分区', 'Section'),
      sections: t('分区', 'Sections'),
      display_name: t('显示名称', 'Display name'),
      directory: t('工作目录', 'Directory'),
      memory_scope: t('记忆范围', 'Memory scope'),
      server_id: t('远程服务器', 'Remote server'),
      agent: t('智能体', 'Agent'),
      provider: t('服务', 'Provider'),
    }
    const field = ([key, value]: [string, any]) =>
      fieldLabels[key] ? fieldLabels[key] + ' · ' + String(value) : String(value)
    return Object.entries(details)
      .filter(([key]) => !['server_id', 'action'].includes(key))
      .flatMap(([key, value]) =>
        key === 'members' && Array.isArray(value)
          ? value.map(
              (member, i) =>
                t('成员', 'Member') +
                ' ' +
                (i + 1) +
                ' · ' +
                Object.entries(member).map(field).join(' · '),
            )
          : [field([key, value])],
      )
      .join('\n')
  }

  const handleClose = async () => {
    const stillFinishing = await voiceController.close()
    if (!stillFinishing) close?.()
  }

  const handleStart = () => {
    if (status === 'error') {
      void voiceController.begin()
    } else {
      voiceController.open(chatId || snap.chatId || '')
    }
  }

  const failed = status === 'error'
  const running = !['idle', 'ended', 'error', 'finishingInChat'].includes(status)

  // Exact Mac 1.03 concise status copy matching VoiceBarView.swift.
  const statusText = finishingInChat
    ? t('正在聊天中继续完成…', 'Finishing in chat…')
    : failed
      ? (Object.hasOwn(errors, error) ? errors[error] : t('语音连接失败', 'Voice connection failed'))
      : status === 'connecting'
        ? t('正在连接…', 'Connecting…')
        : status === 'listening'
          ? muted
            ? t('已静音', 'Muted')
            : t('聆听中', 'Listening')
          : status === 'thinking'
            ? t('思考中…', 'Thinking…')
            : status === 'speaking'
              ? t('正在回答', 'Speaking')
              : status === 'interrupted'
                ? t('已打断', 'Interrupted')
                : t('语音已结束', 'Voice chat ended')

  const connectSubDetail =
    status === 'connecting' && connectElapsed >= 1.5
      ? cfg.engine === 'local'
        ? t(`正在启动本地语音引擎 · ${Math.floor(connectElapsed)}s`, `Starting local engine · ${Math.floor(connectElapsed)}s`)
        : t(`正在建立实时通道 · ${Math.floor(connectElapsed)}s`, `Establishing realtime link · ${Math.floor(connectElapsed)}s`)
      : ''

  const waveMode: 'listening' | 'speaking' | 'breathing' | 'idle' =
    failed || status === 'idle' || status === 'ended'
      ? 'idle'
      : status === 'connecting' || status === 'thinking' || finishingInChat
        ? 'breathing'
        : status === 'speaking'
          ? 'speaking'
          : 'listening'

  const hasCompanion = !!(
    partial.user ||
    partial.assistant ||
    approval ||
    question ||
    warning ||
    (sandbox && running) ||
    turns.length
  )

  return (
    <div
      className={'wv-ribbon-wrap' + (inline ? ' is-inline' : ' is-floating')}
      data-testid="voice-ribbon"
      data-phase={status}
    >
      {hasCompanion && (
        <div className="wv-companion">
          {warning && (
            <div className="wv-warning-pill" role="alert">
              <TriangleAlert size={13} />
              <span>{Object.hasOwn(errors, warning) ? errors[warning] : t('语音提示', 'Voice notice')}</span>
            </div>
          )}
          {partial.user && (
            <div className="wv-live-bubble wv-live-user">
              <AudioLines size={13} />
              <span>{partial.user}</span>
            </div>
          )}
          {(partial.assistant || (!inline && turns.length > 0)) && (
            <div className="wv-live-transcript">
              {!inline &&
                turns.slice(-3).map((row, idx) => (
                  <p key={idx}>
                    <b>{row.role === 'user' ? t('你', 'You') : 'Jarvis'}</b>
                    {row.text}
                  </p>
                ))}
              {partial.assistant && (
                <p className="wv-partial">
                  <b>Jarvis</b>
                  {partial.assistant}
                </p>
              )}
            </div>
          )}
          {question && (
            <Question
              key={question.question.requestId}
              q={question.question}
              control={(_name: string, args: any) => voiceController.answerQuestion(args)}
            />
          )}
          {approval && (
            <div className="wv-approval" data-testid="voice-approval">
              <b>
                {
                  (
                    {
                      schedule_create: t('保存定时任务？', 'Save scheduled task?'),
                      work_dispatch: t('派发 Work 任务？', 'Dispatch Work task?'),
                      board_post: t('发送到公告板？', 'Post to board?'),
                      team_create: t('创建协作组？', 'Create team?'),
                      work_team: Object.hasOwn(teamQuestions, approval.details.action)
                        ? teamQuestions[approval.details.action]
                        : t('修改协作组？', 'Change the team?'),
                      memory_merge: t('合并记忆？', 'Merge memories?'),
                    } as Record<string, string>
                  )[approval.tool] || t('确认操作？', 'Confirm action?')
                }
              </b>
              {approval.details.server_id && (
                <strong>
                  {t('远程服务器', 'Remote server')} · {approval.details.server_id}
                </strong>
              )}
              <p>{approvalText(approval.details)}</p>
              <div className="j-line end">
                <button
                  type="button"
                  className="j-btn"
                  onClick={() => voiceController.answer(approval.requestId, false)}
                >
                  {t('取消', 'Cancel')}
                </button>
                <button
                  type="button"
                  className="j-btn primary"
                  onClick={() => voiceController.answer(approval.requestId, true)}
                >
                  {t('允许', 'Allow')}
                </button>
              </div>
            </div>
          )}
          {sandbox && running && (
            <div className="wv-sandbox-bar">
              <button
                type="button"
                className="j-btn"
                disabled={muted}
                data-testid="voice-fixture"
                onClick={() => voiceController.simulate('reply')}
              >
                <AudioLines size={14} />
                {t('样本', 'Sample')}
              </button>
              <button
                type="button"
                className="j-btn"
                disabled={muted}
                onClick={() => voiceController.simulate('barge')}
              >
                {t('模拟插话', 'Simulate barge-in')}
              </button>
              <button
                type="button"
                className="j-btn"
                onClick={() => voiceController.simulate('offline')}
              >
                <WifiOff size={14} />
                {t('断网', 'Offline')}
              </button>
              {latency > 0 && <small>{latency} ms</small>}
            </div>
          )}
        </div>
      )}

      <div
        className={
          'wv-ribbon' +
          (failed ? ' is-error' : '') +
          (finishingInChat ? ' is-finishing' : '') +
          (status === 'speaking' ? ' is-speaking' : '')
        }
        role="region"
        aria-label={t('语音通话控制条', 'Voice chat ribbon')}
      >
        <div className="wv-ribbon-readout">
          {status === 'speaking' ? (
            <VoiceSpeakerBadge />
          ) : (
            <div
              className={
                'wv-indicator' +
                (failed || muted ? ' is-warn' : '') +
                (status === 'connecting' || finishingInChat ? ' is-busy' : '')
              }
              aria-hidden="true"
            >
              {failed ? (
                <TriangleAlert size={13} />
              ) : muted ? (
                <MicOff size={13} />
              ) : status === 'connecting' || finishingInChat ? (
                <Loader2 size={13} className="wv-spin" />
              ) : (
                <AudioLines size={14} />
              )}
            </div>
          )}
          <div className="wv-ribbon-text">
            <span className="wv-ribbon-status" aria-live="polite" data-testid="voice-status-text">
              {statusText}
            </span>
            {connectSubDetail && (
              <small className="wv-ribbon-sub" data-testid="voice-connect-detail">
                {connectSubDetail}
              </small>
            )}
          </div>
        </div>

        <div className="wv-ribbon-wave">
          <VoiceWavesCanvas
            mode={waveMode}
            muted={muted}
            paused={failed || status === 'idle' || status === 'ended'}
          />
        </div>

        <div className="wv-ribbon-controls">
          {failed ? (
            <button
              type="button"
              className="wv-ctrl"
              title={t('重试', 'Retry')}
              aria-label={t('重试', 'Retry')}
              data-testid="voice-retry"
              onClick={handleStart}
            >
              <RotateCw size={14} />
            </button>
          ) : !running && !finishingInChat ? (
            <button
              type="button"
              className="wv-ctrl wv-ctrl-start"
              title={t('开始语音', 'Start voice chat')}
              aria-label={t('开始语音', 'Start voice chat')}
              data-testid="voice-start"
              onClick={handleStart}
            >
              <Play size={14} />
            </button>
          ) : !finishingInChat ? (
            <>
              <button
                type="button"
                className={'wv-ctrl' + (muted ? ' is-muted' : '')}
                title={muted ? t('取消静音', 'Unmute microphone') : t('静音', 'Mute microphone')}
                aria-label={muted ? t('取消静音', 'Unmute microphone') : t('静音', 'Mute microphone')}
                aria-pressed={muted}
                disabled={status === 'connecting'}
                data-testid="voice-mute"
                onClick={() => voiceController.mute()}
              >
                {muted ? <MicOff size={14} /> : <Mic size={14} />}
              </button>
              <button
                type="button"
                className={'wv-ctrl' + (quiet ? ' is-muted' : '')}
                title={quiet ? t('打开扬声器', 'Unmute speaker') : t('关闭扬声器', 'Mute speaker')}
                aria-label={quiet ? t('打开扬声器', 'Unmute speaker') : t('关闭扬声器', 'Mute speaker')}
                aria-pressed={quiet}
                disabled={status === 'connecting'}
                onClick={() => voiceController.toggleQuiet()}
              >
                {quiet ? <VolumeX size={14} /> : <Volume2 size={14} />}
              </button>
              {(status === 'speaking' || status === 'thinking') && (
                <button
                  type="button"
                  className="wv-ctrl wv-ctrl-pill"
                  title={t('打断回答', 'Interrupt response')}
                  aria-label={t('打断回答', 'Interrupt response')}
                  data-testid="voice-interrupt"
                  onClick={() => voiceController.interrupt()}
                >
                  <Hand size={14} />
                </button>
              )}
            </>
          ) : null}
          <button
            type="button"
            className={'wv-ctrl wv-ctrl-end' + (failed || !running ? ' is-dismiss' : '')}
            title={failed || !running ? t('关闭', 'Close') : t('结束语音', 'End voice chat')}
            aria-label={failed || !running ? t('关闭', 'Close') : t('结束语音', 'End voice chat')}
            data-testid="voice-end"
            onClick={handleClose}
          >
            {failed || !running ? <X size={14} /> : <PhoneOff size={14} />}
          </button>
        </div>
      </div>
    </div>
  )
}

// ---------------------------------------------------------------------------
// VoicePreferences — Mac-Parity Dual-Engine Settings (ZERO blank loading!)
// ---------------------------------------------------------------------------

export function VoicePreferences({
  lang,
  sandbox = false,
}: {
  lang: string
  sandbox?: boolean
  t?: any
}): React.ReactElement {
  const en = lang === 'en'
  const t = (a: string, b: string) => (en ? b : a)
  const errors = makeErrors(t)

  // Initialize immediately with sensible defaults — never trap on a blank loading screen.
  const [cfg, setCfg] = useState<any>(() => ({ ...DEFAULT_CFG, sandbox }))
  const [baseline, setBaseline] = useState<any>(() => ({ ...DEFAULT_CFG, sandbox }))
  const [saving, setSaving] = useState(false)
  const [saveIssue, setSaveIssue] = useState(false)
  const [confirmed, setConfirmed] = useState(false)
  const [error, setError] = useState('')
  const [devices, setDevices] = useState<MediaDeviceInfo[]>([])
  const [wantsLocal, setWantsLocal] = useState(false)
  const wantsLocalRef = useRef(false)
  const checkingLocalRef = useRef(false)
  const [detailEngine, setDetailEngine] = useState<'codex' | 'local' | null>(null)
  const [refreshingVoices, setRefreshingVoices] = useState(false)

  const updateWantsLocal = useCallback((next: boolean) => {
    wantsLocalRef.current = next
    setWantsLocal(next)
  }, [])

  // Local Pulse component checklist & installer state
  const [localComponents, setLocalComponents] = useState<LocalComponentInfo[]>(DEFAULT_LOCAL_COMPONENTS)
  const [localTotalBytes, setLocalTotalBytes] = useState<number>(0)
  const [checkingLocal, setCheckingLocal] = useState<boolean>(false)
  const [installing, setInstalling] = useState<boolean>(false)
  const [installStage, setInstallStage] = useState<string>('')
  const [installMessage, setInstallMessage] = useState<string>('')
  const [installPercent, setInstallPercent] = useState<number>(0)
  const [installError, setInstallError] = useState<string>('')
  const [confirmUninstall, setConfirmUninstall] = useState<boolean>(false)
  const [uninstalling, setUninstalling] = useState<boolean>(false)

  // Optional Windows Speech capabilities (when TTS engine = windows inside Local Pulse)
  const [packs, setPacks] = useState<string[] | null | undefined>()
  const [speechVoices, setSpeechVoices] = useState<string[] | null>(null)
  const [languageCheck, setLanguageCheck] = useState(0)

  const dirtyRef = useRef(false)
  const dirty = preferenceKeys.some((key) => cfg[key] !== baseline[key])
  dirtyRef.current = dirty

  const patch = (next: Record<string, any>) => {
    setConfirmed(false)
    setSaveIssue(false)
    setCfg((cur: any) => ({ ...cur, ...next }))
  }

  const refreshDevices = useCallback(async () => {
    if (sandbox || !navigator.mediaDevices?.enumerateDevices) return
    try {
      const all = await navigator.mediaDevices.enumerateDevices()
      setDevices(all)
    } catch {}
  }, [sandbox])

  const checkLocalEnvironment = useCallback(async () => {
    if (checkingLocalRef.current) return
    checkingLocalRef.current = true
    setCheckingLocal(true)
    setInstallError('')
    try {
      const res = await voice('checkLocal')
      if (res && typeof res === 'object') {
        if (Array.isArray(res.components) && res.components.length) {
          setLocalComponents(res.components)
        }
        if (typeof res.total_bytes === 'number') setLocalTotalBytes(res.total_bytes)
        if (typeof res.ready === 'boolean') {
          setCfg((cur: any) => ({ ...cur, installed: res.ready }))
          setBaseline((cur: any) => ({ ...cur, installed: res.ready }))
          if (res.ready && wantsLocalRef.current) {
            setCfg((cur: any) => ({ ...cur, engine: 'local', installed: true }))
            updateWantsLocal(false)
          }
        }
      }
    } catch {
      // Older test harnesses may not mock voice.checkLocal — stay graceful.
    } finally {
      checkingLocalRef.current = false
      setCheckingLocal(false)
    }
  }, [updateWantsLocal])

  useEffect(() => {
    let alive = true
    voice('status')
      .then((v) => {
        if (!alive || !v) return
        const merged = {
          ...DEFAULT_CFG,
          ...v,
          voices: Array.isArray(v.voices) && v.voices.length ? v.voices : DEFAULT_VOICES,
          models: Array.isArray(v.models) && v.models.length ? v.models : DEFAULT_MODELS,
        }
        setBaseline(merged)
        setCfg((cur: any) => (dirtyRef.current ? { ...merged, ...cur, installed: merged.installed, voices: merged.voices } : merged))
        if (merged.installing) {
          setInstalling(true)
          setInstallStage('runtime')
        }
        if (merged.engine === 'local' || merged.installed) {
          checkLocalEnvironment()
        }
      })
      .catch(() => {
        // Never block UI on failed initial background read; keep defaults interactive.
      })

    const offSetup = on('voice.setup', (e: any) => {
      if (!alive || !e) return
      if (e.type === 'progress') {
        setInstalling(true)
        setInstallStage(e.stage || e.step || 'runtime')
        setInstallMessage(e.message || '')
        if (typeof e.percent === 'number') {
          setInstallPercent((prev) => Math.min(1, Math.max(prev, e.percent)))
        }
      } else if (e.type === 'installed') {
        setInstalling(false)
        setInstallPercent(1)
        setInstallStage('')
        setInstallMessage('')
        setInstallError('')
        if (Array.isArray(e.components) && e.components.length) setLocalComponents(e.components)
        if (typeof e.total_bytes === 'number') setLocalTotalBytes(e.total_bytes)
        setBaseline((cur: any) => ({ ...cur, installed: true }))
        if (wantsLocalRef.current) {
          setCfg((cur: any) => ({ ...cur, installed: true, engine: 'local' }))
          updateWantsLocal(false)
        } else {
          setCfg((cur: any) => ({ ...cur, installed: true }))
        }
        checkLocalEnvironment()
      } else if (e.type === 'cancelled') {
        setInstalling(false)
        setInstallPercent(0)
        setInstallStage('')
        setInstallMessage('')
      } else if (e.type === 'uninstalled') {
        setInstalling(false)
        setUninstalling(false)
        setConfirmUninstall(false)
        setInstallPercent(0)
        setLocalTotalBytes(0)
        if (Array.isArray(e.components) && e.components.length) setLocalComponents(e.components)
        else setLocalComponents(DEFAULT_LOCAL_COMPONENTS)
        setCfg((cur: any) => ({ ...cur, installed: false, engine: cur.engine === 'local' ? 'codex' : cur.engine }))
        setBaseline((cur: any) => ({ ...cur, installed: false, engine: cur.engine === 'local' ? 'codex' : cur.engine }))
      } else {
        setInstalling(false)
        setInstallError(e.error || errors.setup)
      }
    })

    return () => {
      alive = false
      offSetup()
    }
  }, [])

  useEffect(() => {
    refreshDevices()
    if (sandbox || !navigator.mediaDevices?.addEventListener) return
    const handle = () => refreshDevices()
    navigator.mediaDevices.addEventListener('devicechange', handle)
    return () => navigator.mediaDevices.removeEventListener('devicechange', handle)
  }, [refreshDevices, sandbox])

  useEffect(() => {
    if (cfg.engine !== 'windows') return
    setPacks(undefined)
    setSpeechVoices(null)
    let live = true
    voice('speechCapabilities')
      .then((v) => {
        if (live) {
          setPacks(v?.recognition ?? null)
          setSpeechVoices(v?.synthesis ?? null)
        }
      })
      .catch(() => {
        if (live) setPacks(null)
      })
    return () => {
      live = false
    }
  }, [cfg.engine, languageCheck])

  const isCodex = cfg.engine === 'codex' && !wantsLocal
  const showLocalPanel = cfg.engine === 'local' || cfg.engine === 'windows' || wantsLocal || installing
  const locked = saving || uninstalling

  const handleRefreshVoices = async () => {
    if (refreshingVoices) return
    setRefreshingVoices(true)
    try {
      const res = await voice('refreshVoices')
      if (Array.isArray(res?.voices) && res.voices.length) {
        setCfg((cur: any) => ({ ...cur, voices: res.voices }))
        setBaseline((cur: any) => ({ ...cur, voices: res.voices }))
      }
    } catch {
      // Keep current voice list when CLI is unavailable.
    } finally {
      setRefreshingVoices(false)
    }
  }

  const handleStartInstall = () => {
    setInstallError('')
    setInstallPercent(0)
    setInstallStage('runtime')
    setInstallMessage('')
    setInstalling(true)
    voice('install').catch((e: any) => {
      setInstalling(false)
      setInstallError(e?.message || errors.setup)
    })
  }

  const handleCancelInstall = () => {
    voice('cancelInstall').catch(() => {})
    setInstalling(false)
    setInstallPercent(0)
    setInstallStage('')
    setInstallMessage('')
  }

  const handleUninstall = async () => {
    setUninstalling(true)
    setInstallError('')
    try {
      const res = await voice('uninstall')
      setConfirmUninstall(false)
      if (Array.isArray(res?.components) && res.components.length) setLocalComponents(res.components)
      else setLocalComponents(DEFAULT_LOCAL_COMPONENTS)
      setLocalTotalBytes(res?.total_bytes ?? 0)
      setCfg((cur: any) => ({ ...cur, installed: false, engine: cur.engine === 'local' ? 'codex' : cur.engine }))
      setBaseline((cur: any) => ({ ...cur, installed: false, engine: cur.engine === 'local' ? 'codex' : cur.engine }))
    } catch (e: any) {
      setInstallError(e?.message || t('卸载失败，请重试。', 'Uninstall failed. Please try again.'))
    } finally {
      setUninstalling(false)
    }
  }

  const reset = () => {
    patch(Object.fromEntries(preferenceKeys.map((key) => [key, baseline[key]])))
    setError('')
    setConfirmed(false)
    setSaveIssue(false)
    updateWantsLocal(false)
  }

  const savePreferences = async () => {
    if (locked) return
    setSaving(true)
    setSaveIssue(false)
    try {
      const saved = await voice('save', cfg)
      setBaseline((cur: any) => ({ ...cur, ...saved }))
      setCfg((cur: any) => ({ ...cur, ...saved }))
      setConfirmed(true)
      updateWantsLocal(false)
    } catch {
      setSaveIssue(true)
    } finally {
      setSaving(false)
    }
  }

  const componentLabel = (item: string | LocalComponentInfo) => {
    const id = typeof item === 'string' ? item : item.id
    switch (id) {
      case 'runtime':
        return t('Python / ONNX 运行时', 'Python / ONNX runtime')
      case 'silero':
        return 'Silero VAD'
      case 'zipformer':
        return t('Zipformer 双语流式识别', 'Zipformer bilingual streaming ASR')
      case 'melo':
        return t('MeloTTS 中英合成', 'MeloTTS Chinese / English speech')
      default:
        return typeof item === 'string' ? item : en ? item.title_en : item.title_zh
    }
  }

  const deviceRow = (kind: string, key: 'mic' | 'speaker', title: string) => {
    const matching = devices.filter((d) => d.kind === kind && d.deviceId && d.deviceId !== 'default')
    const missingDevice = !!cfg[key] && !matching.some((d) => d.deviceId === cfg[key])
    return (
      <div className="wv-pref-row">
        <label htmlFor={'wv-' + key}>{title}</label>
        <select
          id={'wv-' + key}
          aria-label={title}
          disabled={locked || sandbox}
          value={cfg[key]}
          onChange={(e) => patch({ [key]: e.target.value })}
        >
          <option value="">{sandbox ? t('测试设备', 'Test device') : t('跟随系统默认', 'System default')}</option>
          {missingDevice && (
            <option value={cfg[key]}>{t('设备未连接', 'Device disconnected')}</option>
          )}
          {matching.map((d, i) => (
            <option value={d.deviceId} key={d.deviceId}>
              {d.label || title + ' ' + (i + 1)}
            </option>
          ))}
        </select>
      </div>
    )
  }

  const selectedLanguage = cfg.language === 'auto' ? lang : cfg.language
  const missingPack = cfg.engine === 'windows' && packs && !packs.includes(selectedLanguage)
  const localSelected = cfg.engine === 'local' || cfg.engine === 'windows'

  return (
    <div className="wv wv-preferences" data-testid="voice-preferences">
      {/* 1. Dual Recommended Engine Cards side-by-side (Mac VoiceSettingsView parity) */}
      <section className="wv-section">
        <div className="wv-section-head">
          <h3>{t('语音方案', 'Voice engine')}</h3>
        </div>
        <div className="wv-engine-cards" role="radiogroup" aria-label={t('语音方案', 'Voice engine')}>
          <div
            className={'wv-engine-card' + (cfg.engine === 'codex' && !wantsLocal ? ' is-selected' : '')}
            data-testid="voice-card-codex"
          >
            <button
              type="button"
              className="wv-engine-card-btn"
              role="radio"
              aria-checked={cfg.engine === 'codex' && !wantsLocal}
              disabled={locked || installing}
              onClick={() => {
                updateWantsLocal(false)
                setError('')
                patch({ engine: 'codex' })
              }}
            >
              <div className="wv-engine-title">
                {cfg.engine === 'codex' && !wantsLocal ? (
                  <CheckCircle2 size={16} className="wv-check-on" />
                ) : (
                  <Circle size={16} className="wv-check-off" />
                )}
                <strong>{t('原生 Codex 语音', 'Native Codex Realtime')}</strong>
              </div>
              <span className="wv-badge is-accent">{t('推荐', 'Recommended')}</span>
              <p>{t('自然对话，支持在播报时插话。', 'Talk naturally and interrupt a spoken reply.')}</p>
            </button>
            <button
              type="button"
              className="wv-info-btn"
              aria-label={t('了解原生 Codex 语音', 'About Native Codex Realtime')}
              onClick={() => setDetailEngine(detailEngine === 'codex' ? null : 'codex')}
            >
              <Info size={14} />
            </button>
          </div>

          <div
            className={'wv-engine-card' + (localSelected || wantsLocal ? ' is-selected' : '')}
            data-testid="voice-card-local"
          >
            <button
              type="button"
              className="wv-engine-card-btn"
              role="radio"
              aria-checked={localSelected || wantsLocal}
              disabled={locked || installing}
              onClick={() => {
                setError('')
                if (cfg.installed || sandbox) {
                  updateWantsLocal(false)
                  patch({ engine: 'local' })
                } else {
                  updateWantsLocal(true)
                }
                checkLocalEnvironment()
              }}
            >
              <div className="wv-engine-title">
                {localSelected || wantsLocal ? (
                  <CheckCircle2 size={16} className="wv-check-on" />
                ) : (
                  <Circle size={16} className="wv-check-off" />
                )}
                <strong>{t('本地脉冲语音', 'Local Pulse')}</strong>
              </div>
              <span className={'wv-badge' + (cfg.installed ? ' is-ready' : '')}>
                {cfg.installed ? t('已就绪', 'Ready') : t('开源离线', 'Open-source local')}
              </span>
              <p>
                {t(
                  '在电脑上离线识别和合成中英文语音。',
                  'Offline Chinese & English speech recognition and synthesis on this PC.',
                )}
              </p>
            </button>
            <button
              type="button"
              className="wv-info-btn"
              aria-label={t('了解本地脉冲语音', 'About Local Pulse')}
              onClick={() => setDetailEngine(detailEngine === 'local' ? null : 'local')}
            >
              <Info size={14} />
            </button>
          </div>
        </div>

        {detailEngine && (
          <div className="wv-engine-detail">
            <div className="wv-panel-head">
              <strong>
                {detailEngine === 'codex'
                  ? t('原生 Codex 语音', 'Native Codex Realtime')
                  : t('本地脉冲语音', 'Local Pulse')}
              </strong>
              <button type="button" className="wv-icon-btn" onClick={() => setDetailEngine(null)}>
                <X size={14} />
              </button>
            </div>
            <small className="wv-stack-line">
              {detailEngine === 'codex'
                ? 'Codex Realtime v3 · WebRTC · Echo Cancellation'
                : 'Silero VAD · Zipformer 160ms Streaming ASR · MeloTTS · sherpa-onnx / ONNX Runtime (CPU)'}
            </small>
            <ul>
              {(detailEngine === 'codex'
                ? [
                    t('复用本机 Codex 登录，无需下载语音模型', 'Uses your Codex sign-in with no speech models to download'),
                    t('全双工 WebRTC 通话，支持自然打断与回声消除', 'Full-duplex WebRTC audio with echo cancellation'),
                    t('支持多种实时音色及自定义后脑推理模型', 'Multiple realtime voices and selectable backing reasoning model'),
                  ]
                : [
                    t('本机离线识别和合成中英文语音（约 373 MB）', 'On-device Chinese and English ASR & TTS (~373 MB)'),
                    t('边说边识别，逐句流式播报并支持语速调节', 'Streaming recognition, clause-by-clause TTS & speed control'),
                    t('支持自由搭配任意首页大模型后端', 'Works with any selected Home reasoning model'),
                  ]
              ).map((line) => (
                <li key={line}>{line}</li>
              ))}
            </ul>
          </div>
        )}
      </section>

      {/* 2. Native Codex Section — NEVER shows Melo speed slider, sample rate, or web toggle */}
      {isCodex && (
        <section className="wv-panel" data-testid="voice-codex-section">
          <div className="wv-panel-head">
            <h4>{t('Codex 语音设置', 'Codex voice options')}</h4>
            <button
              type="button"
              className="wv-pill-btn"
              disabled={locked || refreshingVoices}
              data-testid="voice-refresh-voices"
              onClick={handleRefreshVoices}
            >
              <RefreshCw size={13} className={refreshingVoices ? 'wv-spin' : ''} />
              {t('刷新音色', 'Refresh voices')}
            </button>
          </div>
          <div className="wv-pref-row">
            <label htmlFor="wv-codex-voice">{t('Codex 音色', 'Voice')}</label>
            <select
              id="wv-codex-voice"
              aria-label={t('Codex 音色', 'Voice')}
              disabled={locked}
              value={cfg.voice}
              onChange={(e) => patch({ voice: e.target.value })}
            >
              {!cfg.voices.includes(cfg.voice) && <option value={cfg.voice}>{cfg.voice}</option>}
              {cfg.voices.map((v: string) => (
                <option value={v} key={v}>
                  {v}
                </option>
              ))}
            </select>
          </div>
          <div className="wv-pref-row">
            <label htmlFor="wv-codex-model">{t('后脑推理模型', 'Backing model')}</label>
            <select
              id="wv-codex-model"
              aria-label={t('后脑推理模型', 'Backing model')}
              disabled={locked}
              value={cfg.model === 'home' || cfg.model === '' ? 'follow_home' : cfg.model}
              onChange={(e) => patch({ model: e.target.value })}
            >
              <option value="gpt-6.3-astra">
                {t('gpt-6.3-astra · 默认', 'gpt-6.3-astra · Default')}
              </option>
              <option value="gpt-6.2-sol">
                {t('gpt-6.2-sol · 低延迟', 'gpt-6.2-sol · Low latency')}
              </option>
              <option value="follow_home">{t('跟随首页模型', 'Follow Home model')}</option>
            </select>
          </div>
          <small className="wv-muted-note">
            {t(
              '当首页会话为完全访问权限时，自动启用联网检索与工具调用。',
              'Web search and tools are enabled automatically when Home access is set to Full.',
            )}
          </small>
        </section>
      )}

      {/* 3. Local Pulse Section — Checklist, Live Download Progress, Cancel, Uninstall + Melo Speed */}
      {showLocalPanel && (
        <>
          <section className={'wv-panel' + (wantsLocal ? ' is-highlight' : '')} data-testid="voice-local-installer">
            <div className="wv-panel-head">
              <h4>{t('本地环境与模型', 'Local runtime and models')}</h4>
              <span className="wv-source-tag">k2-fsa/sherpa-onnx</span>
            </div>
            {!cfg.installed && !sandbox && (
              <small className="wv-muted-note">
                {t(
                  '开源语音模型约 373 MB，运行环境另计。安装完成后即可离线识别与合成中英文语音。',
                  'Open-source speech models take about 373 MB plus the Python runtime for offline ASR and TTS.',
                )}
              </small>
            )}
            {sandbox ? (
              <small className="wv-muted-note">
                {t(
                  '测试环境使用模拟语音事件，无需安装本地模型，也不会打开麦克风。',
                  'Test mode uses simulated voice events without installing local models or opening the microphone.',
                )}
              </small>
            ) : (
              <>
                <div className="wv-checklist" data-testid="voice-local-checklist">
                  {checkingLocal && (
                    <div className="wv-check-row is-loading">
                      <Loader2 size={14} className="wv-spin" />
                      <span>{t('正在检查环境…', 'Checking environment…')}</span>
                    </div>
                  )}
                  {localComponents.map((item) => {
                    const activeStage = installing && installStage === item.id
                    return (
                      <div className="wv-check-row" key={item.id}>
                        {item.ready ? (
                          <CheckCircle2 size={15} className="wv-icon-ready" />
                        ) : activeStage ? (
                          <Loader2 size={15} className="wv-spin wv-icon-accent" />
                        ) : (
                          <CircleDashed size={15} className="wv-icon-muted" />
                        )}
                        <span className="wv-check-name">{componentLabel(item)}</span>
                        <span className="wv-check-status">
                          {item.ready
                            ? t('已安装', 'Installed')
                            : activeStage
                              ? t('安装中', 'Installing')
                              : t('缺失', 'Missing')}
                        </span>
                        <span className="wv-check-size">{formatSizeMB(item.size_bytes)}</span>
                      </div>
                    )
                  })}
                </div>

                {installing ? (
                  <div className="wv-progress-box" data-testid="voice-install-progress">
                    <div className="wv-progress-meta">
                      <span>
                        {installStage ? componentLabel(installStage) : t('正在安装…', 'Installing…')}
                        {installMessage ? ' · ' + installMessage : ''}
                      </span>
                      <span className="wv-mono">{Math.round(installPercent * 100)}%</span>
                    </div>
                    <div
                      className="wv-progress-track"
                      role="progressbar"
                      aria-valuenow={Math.round(installPercent * 100)}
                      aria-valuemin={0}
                      aria-valuemax={100}
                    >
                      <div
                        className="wv-progress-fill"
                        style={{ width: `${Math.max(4, Math.round(installPercent * 100))}%` }}
                      />
                    </div>
                    <div className="wv-action-row end">
                      <button
                        type="button"
                        className="wv-pill-btn"
                        data-testid="voice-cancel-install"
                        onClick={handleCancelInstall}
                      >
                        {t('取消安装', 'Cancel install')}
                      </button>
                    </div>
                  </div>
                ) : (
                  <>
                    {installError && (
                      <div className="wv-inline-alert" role="alert">
                        <TriangleAlert size={14} />
                        <span>{installError}</span>
                        <button type="button" className="wv-pill-btn" onClick={handleStartInstall}>
                          {t('重试', 'Retry')}
                        </button>
                      </div>
                    )}
                    <div className="wv-action-row">
                      <button
                        type="button"
                        className="wv-pill-btn"
                        disabled={checkingLocal || uninstalling}
                        onClick={checkLocalEnvironment}
                      >
                        {t('检查环境', 'Check environment')}
                      </button>
                      <span className="grow" />
                      {!cfg.installed && (
                        <button
                          type="button"
                          className="wv-pill-btn is-primary"
                          disabled={checkingLocal || uninstalling}
                          data-testid="voice-install-local"
                          onClick={handleStartInstall}
                        >
                          <Download size={14} />
                          {t('一键下载安装', 'Download & Install')}
                        </button>
                      )}
                    </div>
                    {(localTotalBytes > 0 || cfg.installed) && (
                      <div className="wv-uninstall-row">
                        {confirmUninstall ? (
                          <>
                            <small>
                              {t(
                                '将移除本地运行环境与语音模型，下次使用需重新下载。',
                                'Local runtime and speech models will be removed.',
                              )}
                            </small>
                            <div className="j-line">
                              <button
                                type="button"
                                className="wv-pill-btn"
                                disabled={uninstalling}
                                onClick={() => setConfirmUninstall(false)}
                              >
                                {t('取消', 'Cancel')}
                              </button>
                              <button
                                type="button"
                                className="wv-pill-btn is-danger"
                                disabled={uninstalling}
                                data-testid="voice-confirm-uninstall"
                                onClick={handleUninstall}
                              >
                                {uninstalling ? t('卸载中…', 'Uninstalling…') : t('确认卸载', 'Confirm uninstall')}
                              </button>
                            </div>
                          </>
                        ) : (
                          <>
                            <button
                              type="button"
                              className="wv-danger-link"
                              disabled={checkingLocal || uninstalling}
                              data-testid="voice-uninstall-local"
                              onClick={() => setConfirmUninstall(true)}
                            >
                              <Trash2 size={13} />
                              {t('卸载本地组件', 'Uninstall local components')}
                            </button>
                            {localTotalBytes > 0 && (
                              <small>{t(`可释放 ${formatSizeMB(localTotalBytes)}`, `Reclaim ${formatSizeMB(localTotalBytes)}`)}</small>
                            )}
                          </>
                        )}
                      </div>
                    )}
                  </>
                )}
              </>
            )}
          </section>

          {(cfg.installed || sandbox || cfg.engine === 'windows') && (
            <section className="wv-panel" data-testid="voice-local-options">
              <div className="wv-panel-head">
                <h4>{t('本地语音设置', 'Local voice options')}</h4>
              </div>
              <div className="wv-pref-row">
                <label htmlFor="wv-tts-engine">{t('语音引擎 / TTS', 'Speech / TTS engine')}</label>
                <select
                  id="wv-tts-engine"
                  aria-label={t('本地语音合成引擎', 'Local TTS engine')}
                  disabled={locked || installing}
                  value={cfg.engine === 'windows' ? 'windows' : 'local'}
                  onChange={(e) => {
                    updateWantsLocal(false)
                    patch({ engine: e.target.value })
                  }}
                >
                  <option value="local">{t('MeloTTS · 本地离线中英', 'MeloTTS · Local bilingual')}</option>
                  <option value="windows">{t('Windows Speech · 系统语音包', 'Windows Speech · System packs')}</option>
                </select>
              </div>

              <div className="wv-pref-row">
                <label htmlFor="wv-melo-speed">{t('Melo 语速', 'Melo speed')}</label>
                <div className="wv-slider-wrap">
                  <input
                    id="wv-melo-speed"
                    type="range"
                    disabled={locked}
                    min="0.8"
                    max="1.35"
                    step="0.05"
                    aria-label={t('Melo 语速', 'Melo speed')}
                    value={cfg.speed}
                    onChange={(e) => patch({ speed: +e.target.value })}
                  />
                  <span className="wv-mono wv-speed-val">{Number(cfg.speed).toFixed(2)}×</span>
                </div>
              </div>

              {cfg.engine === 'windows' && (
                <div className="wv-win-speech">
                  <div className="wv-pref-row">
                    <label htmlFor="wv-win-lang">{t('Windows 识别语言', 'Windows recognition language')}</label>
                    <select
                      id="wv-win-lang"
                      aria-label={t('识别语言', 'Recognition language')}
                      disabled={locked}
                      value={cfg.language}
                      onChange={(e) => patch({ language: e.target.value })}
                    >
                      <option value="auto">{t('跟随界面语言', 'Match app language')}</option>
                      <option value="zh">中文</option>
                      <option value="en">English</option>
                    </select>
                  </div>
                  {speechVoices && (
                    <small className="wv-muted-note" data-testid="voice-synthesis">
                      {speechVoices.includes('zh') && speechVoices.includes('en')
                        ? t(
                            '朗读会按中英文自动选择已安装的 Windows 语音。',
                            'Playback automatically uses installed Chinese and English Windows voices.',
                          )
                        : speechVoices.includes('zh')
                          ? t(
                              '仅检测到中文朗读语音，英文部分将保留为字幕。',
                              'Only a Chinese voice was detected. English passages will appear as text.',
                            )
                          : speechVoices.includes('en')
                            ? t(
                                '仅检测到英文朗读语音，中文部分将保留为字幕。',
                                'Only an English voice was detected. Chinese passages will appear as text.',
                              )
                            : t(
                                '未检测到中英文朗读语音，仅保留听写与字幕。',
                                'No Chinese or English synthesis voice detected. Dictation and captions remain available.',
                              )}
                    </small>
                  )}
                  <label className="wv-fallback">
                    <input
                      type="checkbox"
                      checked={!!cfg.allowSpeechFallback}
                      disabled={locked}
                      onChange={(e) => patch({ allowSpeechFallback: e.target.checked })}
                    />
                    <span>
                      {t(
                        '手机选择本地语音但未安装模型时，允许改用本机 Windows Speech。',
                        'Allow Windows Speech on this PC for paired phones when local models are missing.',
                      )}
                    </span>
                  </label>
                  {missingPack ? (
                    <div className="wv-inline-alert" role="alert">
                      <TriangleAlert size={14} />
                      <span>
                        {selectedLanguage === 'en'
                          ? t('未检测到英语识别包。', 'English speech recognition pack is not installed.')
                          : t('未检测到中文识别包。', 'Chinese speech recognition pack is not installed.')}
                      </span>
                      <button
                        type="button"
                        className="wv-pill-btn"
                        onClick={() => setLanguageCheck((v) => v + 1)}
                      >
                        {t('重新检查', 'Check again')}
                      </button>
                    </div>
                  ) : (
                    <div className="wv-action-row">
                      <small className="grow" role="status">
                        {packs === undefined
                          ? t('正在检测语音包…', 'Checking speech packs…')
                          : packs === null
                            ? t('无法读取已安装的语音包。', 'Could not read installed speech packs.')
                            : t('已检测到所选语音包。', 'Selected speech pack found.')}
                      </small>
                      <button
                        type="button"
                        className="wv-pill-btn"
                        disabled={packs === undefined || locked}
                        onClick={() => setLanguageCheck((v) => v + 1)}
                      >
                        {t('重新检查', 'Check again')}
                      </button>
                    </div>
                  )}
                </div>
              )}
            </section>
          )}
        </>
      )}

      {/* 4. Audio Devices Section */}
      <section className="wv-panel" data-testid="voice-devices-section">
        <div className="wv-panel-head">
          <h4>{t('音频设备', 'Audio devices')}</h4>
          <button
            type="button"
            className="wv-icon-btn"
            title={t('刷新设备', 'Refresh devices')}
            aria-label={t('刷新设备', 'Refresh devices')}
            disabled={sandbox}
            onClick={refreshDevices}
          >
            <RefreshCw size={13} />
          </button>
        </div>
        {deviceRow('audioinput', 'mic', t('麦克风', 'Microphone'))}
        {deviceRow('audiooutput', 'speaker', t('扬声器', 'Speaker'))}
        <small className="wv-muted-note">
          {sandbox
            ? t(
                '隔离测试使用模拟设备，不启用麦克风，不播放声音。',
                'Test profile uses simulated devices with no microphone or audio output.',
              )
            : t(
                '此页不会开启麦克风。分开使用麦克风和扬声器可能影响插话识别，建议使用耳机。',
                'This page does not activate your microphone. Separate input and output devices can affect barge-in; headphones are recommended.',
              )}
        </small>
      </section>

      {error && (
        <div className="wv-error" role="alert">
          {Object.hasOwn(errors, error) ? errors[error] : t('操作失败，请重试。', 'Please try again.')}
        </div>
      )}
      {saveIssue && (
        <div className="wv-error" role="alert">
          {t(
            '语音设置保存失败，请检查本机存储并重试。',
            'Could not save voice settings. Check local storage and try again.',
          )}
        </div>
      )}

      <div className="wv-save j-line">
        <small role="status" className="grow" data-testid="voice-save-status">
          {saving
            ? t('正在保存…', 'Saving…')
            : dirty
              ? t('有未保存的更改', 'Unsaved changes')
              : confirmed
                ? t('已保存', 'Saved')
                : t('下次通话时生效', 'Applies to your next call')}
        </small>
        <button
          type="button"
          className="j-btn"
          disabled={!dirty || locked || installing}
          onClick={reset}
        >
          {t('撤销更改', 'Revert changes')}
        </button>
        <button
          type="button"
          className="j-btn primary"
          disabled={!dirty || locked || installing}
          onClick={savePreferences}
        >
          {t('保存设置', 'Save settings')}
        </button>
      </div>
    </div>
  )
}

// ---------------------------------------------------------------------------
// Default Export — Delegates cleanly to VoicePreferences or VoiceRibbonBar
// ---------------------------------------------------------------------------

export default function Voice(props: {
  lang: string
  chatId?: string
  preferences?: boolean
  sandbox?: boolean
  close?: () => void
}): React.ReactElement {
  if (props.preferences) {
    return <VoicePreferences lang={props.lang} sandbox={props.sandbox} />
  }
  return (
    <VoiceRibbonBar
      lang={props.lang}
      chatId={props.chatId}
      sandbox={props.sandbox}
      close={props.close}
      inline={false}
    />
  )
}
