'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { join } = require('node:path')
const { mkdtempSync, rmSync, writeFileSync, mkdirSync } = require('node:fs')
const { once, EventEmitter } = require('node:events')
const { PassThrough } = require('node:stream')
const { spawnSync } = require('node:child_process')
const { setTimeout: wait } = require('node:timers/promises')
const {
  validRate,
  decodePCM,
  PCMStream,
  voiced,
  Utterance,
  nativeCommand,
  jsonProcess,
} = require('../desktop/voice-audio.cjs')
const { configure, isStop, createVoice } = require('../desktop/voice.cjs')
function audio(samples, signal = (i) => Math.sin(0.12 * i) * 4400 + Math.sin(0.43 * i) * 1800) {
  const out = Buffer.alloc(samples * 2)
  for (let i = 0; i < samples; i++) out.writeInt16LE(Math.round(signal(i)), i * 2)
  return out
}
const input = audio(320),
  input64 = input.toString('base64')
for (const from of [16000, 24000])
  for (const to of [16000, 24000])
    for (const n of [1, 137, 320, 479, 480, 1024, 19200]) {
      test(
        'resample ' + from + ' to ' + to + ' at ' + n + ' samples is independent of microphone boundaries',
        () => {
          const stream = new PCMStream(from, to),
            buf = audio(n)
          const full = stream.push(buf)
          assert.equal(full.length, Math.floor((n * to) / from) * 2)
          stream.reset()
          const parts = []
          for (let i = 0; i < buf.length; i += 214) parts.push(stream.push(buf.subarray(i, i + 214)))
          assert.deepEqual(Buffer.concat(parts), full)
          if (from === to) assert.deepEqual(full, buf)
        },
      )
    }
for (const invalid of [0, 16001, 12000, 32000, '24000', null, NaN])
  test('reject sample rate ' + invalid, () => assert.throws(() => validRate(invalid)))
for (const [i, p] of [null, [], 0, '', 'not PCM', 'YQ==', 'AA==', 'Zg', 'a'.repeat(128004)].entries())
  test('reject malformed PCM ' + i, () => assert.throws(() => decodePCM(p)))
for (const [i, p] of [
  { engine: 'other' },
  { voice: 'invalid' },
  { speed: NaN },
  { speed: 0 },
  { speed: 1.6 },
  { model: 'a' },
  { mic: 32 },
  { speaker: [] },
  { allowWeb: 'yes' },
].entries())
  test('reject invalid voice setting ' + Object.keys(p), () => assert.throws(() => configure(p)))
for (const text of ['停止', '请先停一下。', '等等！', 'Please hold on.', 'stop', 'CANCEL'])
  test('standalone interruption ' + text, () => assert(isStop(text)))
for (const text of [
  '听',
  '请停止后继续。',
  '请先停止工作',
  'the word stop',
  'st+op',
  'cancel the appointment',
])
  test('do not stop on ordinary phrase ' + text, () => assert(!isStop(text)))
test('speech detector rejects silence, beeps, impulses, DC and broadband noise', () => {
  assert(voiced(input))
  assert(!voiced(Buffer.alloc(640)))
  assert(!voiced(audio(320, (i) => Math.sin(0.16 * i) * 4000)))
  assert(!voiced(audio(320, (i) => (i === 30 ? 9000 : 0))))
  assert(!voiced(audio(320, (i) => 1700)))
  assert(!voiced(audio(320, (i) => (i % 2 ? 5000 : -5000))))
})
test('speech segmenter preserves pre-roll and a mid-sentence pause', () => {
  const hits = []
  const vad = new Utterance(
    () => hits.push('start'),
    (samples) => hits.push(samples),
  )
  const samples = Buffer.concat([
    Buffer.alloc(640 * 20),
    audio(320 * 22),
    Buffer.alloc(640 * 15),
    audio(320 * 40),
    Buffer.alloc(640 * 50),
  ])
  for (let at = 0; at < samples.length; at += 386) vad.feed(samples.subarray(at, at + 386))
  assert.equal(hits.length, 2)
  assert.equal(hits[0], 'start')
  assert(hits[1].length > 640 * 100)
})
test('speech segmenter reset on mute and reject short bursts', () => {
  const hits = []
  const vad = new Utterance(
    () => hits.push('start'),
    () => hits.push('end'),
  )
  vad.feed(audio(320 * 3))
  vad.feed(Buffer.alloc(640 * 46))
  assert.deepEqual(hits, [])
  vad.feed(audio(320 * 20))
  vad.reset()
  vad.feed(Buffer.alloc(640 * 50))
  assert.deepEqual(hits, ['start'])
})
for (const en of [true, false]) {
  test(
    'Windows Speech command has static ' +
      (en ? 'English' : 'Chinese') +
      ' locale and no shell interpolation',
    () => {
      const [exe, args] = nativeCommand(en)
      assert(exe.endsWith('powershell.exe'))
      const script = Buffer.from(args.at(-1), 'base64').toString('utf16le')
      assert(script.includes(en ? "$culture='en'" : "$culture='zh'"))
      assert(!script.includes('Invoke-Expression'))
    },
  )
}
function fixture(t, p = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || __dirname, 'voice-fixture-'))
  const events = [],
    sent = [],
    children = [],
    records = [],
    calls = [],
    options = {}
  mkdirSync(join(root, 'voice'))
  writeFileSync(join(root, 'voice', 'ready'), '1')
  const fakeProcess = (command, cwd, onMessage, onEnd) => {
    const obj = {
      command,
      cwd,
      onMessage,
      onEnd,
      closed: false,
      close() {
        obj.closed = true
      },
      write(msg) {
        if (!obj.closed) sent.push(msg)
      },
    }
    children.push(obj)
    return obj
  }
  const opts = {
    root,
    python: 'python.exe',
    service: root,
    codexExe: async () => 'codex.exe',
    jsonProcess: fakeProcess,
    emit: (topic, e) => events.push(e),
    store: {
      get: (_, v) => options.cfg || v,
      put: (_, v) => (options.cfg = v),
      chat: () => ({ scope: 'all' }),
      history: () => [
        { seq: 1, role: 'user', content: 'private text' },
        { seq: 2, role: 'assistant', error: 'failed', content: 'not for context' },
      ],
    },
    chats: {
      running: new Map(),
      recordVoice: (r) => records.push(r),
      dispatch: async (p) => {
        calls.push(p)
        return { text: 'Hello' }
      },
      tools: (c) => ({
        dynamicTools: [{ name: 'memory_lookup' }],
        onTool: async (n) => {
          calls.push(n)
          return { total: 1 }
        },
      }),
    },
    ...p,
  }
  const service = createVoice(opts)
  t.after(() => {
    service.dispose()
    rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 })
  })
  const sid = 'voice-session'
  const h = (method, p = {}) => service.handle(method, { id: sid, ...p })
  const start = (p = {}) => h('open', { chatId: 'desktop-chat', ...p })
  const emit = (e) => children.at(-1).onMessage(e)
  return { service, opts, events, sent, children, records, calls, options, h, start, emit }
}
for (const engine of ['codex', 'local', 'windows'])
  for (const sampleRate of [16000, 24000]) {
    test(engine + ' desktop lifecycle at ' + sampleRate, async (t) => {
      const { start, h, events, children, emit, sent, service } = fixture(t)
      await start({ engine, sampleRate })
      await assert.rejects(start(), /voice_busy/)
      assert.equal(await h('pcm', { pcm: input64 }), false)
      emit({ type: 'ready' })
      assert.equal((await h('stats')).phase, 'listening')
      const frame = audio(sampleRate / 50).toString('base64')
      assert(await h('pcm', { pcm: frame }))
      if (engine !== 'windows')
        assert.equal(decodePCM(sent.at(-1).pcm).length, engine === 'codex' ? 960 : 640)
      await h('mute', { muted: true })
      assert.equal(await h('pcm', { pcm: frame }), false)
      await h('mute', { muted: false })
      const output = audio(engine === 'windows' ? 320 : 480)
      emit({ type: 'pcm', pcm: output.toString('base64'), id: '0' })
      assert.equal((await h('stats')).phase, 'speaking')
      assert.equal(decodePCM(events.at(-1).pcm).length, sampleRate / 25)
      await h('interrupt')
      assert(events.some((e) => e.type === 'interrupt'))
      assert.equal((await h('stats')).phase, 'listening')
      service.endDesktop()
      const n = events.length
      emit({ type: 'pcm', pcm: frame })
      assert.equal(events.length, n)
      assert(children[0].closed)
      assert(!(await h('status')).active)
      await assert.rejects(h('pcm', { pcm: frame }), /voice_closed/)
    })
    test(
      engine + ' sandbox does not start device or process, supports repeated interruptions at ' + sampleRate,
      async (t) => {
        const { start, h, events, children } = fixture(t, { sandbox: true })
        await start({ engine, sampleRate })
        await h('simulate', { kind: 'silence' })
        for (let i = 0; i < 6; i++) {
          await h('simulate', { kind: 'reply' })
          await h('simulate', { kind: 'barge' })
        }
        await wait(145)
        assert.equal(events.filter((v) => v.type === 'pcm').length, 0)
        await h('simulate', { kind: 'reply' })
        await wait(170)
        assert(events.some((v) => v.type === 'pcm'))
        await h('interrupt')
        await h('simulate', { kind: 'offline' })
        assert.equal(events.at(-1).phase, 'ended')
        assert.equal(children.length, 0)
      },
    )
  }
test('RTC history and finalized transcripts are scoped, deduplicated and no partial writes', async (t) => {
  const { start, h, emit, sent, records } = fixture(t)
  await start()
  assert.deepEqual(sent[0].history, [{ role: 'user', text: 'private text' }])
  emit({ type: 'ready' })
  const packet = (role, done, text) =>
    emit({
      type: 'rpc',
      method: 'thread/realtime/transcript/' + (done ? 'done' : 'delta'),
      params: { role, mediaTurnId: 'same', text, delta: text },
    })
  packet('user', false, 'hello')
  assert.equal(records.length, 0)
  packet('user', true, 'hello')
  packet('user', true, 'hello')
  packet('assistant', true, 'world')
  await h('mute', { muted: true })
  packet('user', true, 'muted')
  assert.deepEqual(
    records.map((r) => r.content),
    ['hello', 'world'],
  )
})
test('RTC dynamic tools accept only current chat scope with no replay', async (t) => {
  const { start, h, emit, sent, calls, opts } = fixture(t)
  await start()
  emit({ type: 'ready' })
  const method = (id, tool) =>
    emit({ type: 'rpc', id, method: 'item/tool/call', params: { tool, callId: id } })
  method(1, 'memory_lookup')
  method(1, 'memory_lookup')
  method(2, 'unexposed')
  await wait(0)
  assert.deepEqual(calls, ['memory_lookup'])
  assert.equal(sent.filter((o) => o.success === true).length, 1)
  opts.store.chat = () => ({ scope: 'none' })
  method(3, 'memory_lookup')
  await wait(0)
  assert.equal(sent.at(-1).success, false)
  assert.equal(calls.length, 1)
})
test('cancelling local inference suppresses stale text, audio and speaker completion', async (t) => {
  let done
  const f = fixture(t)
  f.opts.chats.dispatch = () =>
    new Promise((resolve) => {
      done = resolve
    })
  await f.start({ engine: 'local' })
  f.emit({ type: 'ready' })
  f.emit({ type: 'final', text: 'test' })
  await wait(0)
  assert.equal((await f.h('stats')).phase, 'thinking')
  await f.h('interrupt')
  done({ text: 'stale' })
  await wait(0)
  f.emit({ type: 'pcm', id: '1', pcm: input64 })
  f.emit({ type: 'finished', id: '1' })
  assert(!f.events.some((r) => r.type === 'pcm' || r.text === 'stale'))
  assert(!f.sent.some((r) => r.op === 'speak'))
})
test('local Chinese stop command interrupts without creating a chat turn', async (t) => {
  const f = fixture(t)
  await f.start({ engine: 'local' })
  f.emit({ type: 'ready' })
  f.emit({ type: 'final', text: '停一下。' })
  assert(!f.calls.length)
  f.emit({ type: 'final', text: '停止后继续提交' })
  await wait(0)
  assert.equal(f.calls.length, 1)
  assert(f.sent.find((r) => r.op === 'speak' && r.text === 'Hello'))
})
test('sandbox simulation cannot be called in production', async (t) => {
  const f = fixture(t)
  await f.start()
  f.emit({ type: 'ready' })
  await assert.rejects(f.h('simulate', { kind: 'reply' }), /test_only/)
})
test('stale close never affects new session', async (t) => {
  const f = fixture(t)
  await f.start()
  assert.equal(await f.h('close', { id: 'not-my-session' }), false)
  assert((await f.h('status')).active)
})
test('disposal while Codex resolves cannot leak a late subprocess', async (t) => {
  let resolve
  const f = fixture(t, { codexExe: () => new Promise((r) => (resolve = r)) })
  const pending = f.start()
  f.service.dispose()
  resolve('binary.exe')
  await pending
  assert.equal(f.children.length, 0)
})
test('missing CLI returns a visible error and leaves no active microphone lease', async (t) => {
  const f = fixture(t, { codexExe: async () => null })
  await assert.rejects(f.start(), /voice_codex_missing/)
  assert(!(await f.h('status')).active)
})
test('chat unavailable to desktop voice if remote work, mobile or busy', async (t) => {
  const f = fixture(t)
  for (const p of [{ mobile: true }, { work: true }]) {
    f.opts.store.chat = () => p
    await assert.rejects(f.start(), /voice_chat_busy/)
  }
  f.opts.store.chat = () => ({})
  f.opts.chats.running.set('desktop-chat', {})
  await assert.rejects(f.start(), /voice_chat_busy/)
})
for (const sampleRate of [16000, 24000])
  for (const engine of ['local', 'codex']) {
    test('paired mobile isolation and pre-ready queue ' + engine + ' ' + sampleRate, async (t) => {
      const f = fixture(t),
        out = [],
        dispatch = []
      const session = await f.service.openMobile({
        engine,
        sampleRate,
        chatId: 'phone-id',
        send: (e) => out.push(e),
        dispatch: async (p) => {
          dispatch.push(p)
          return { text: 'mobile answer' }
        },
      })
      const samples = audio(sampleRate / 50)
      session.write(samples)
      assert.equal(session.ready(), false)
      assert(!f.sent.some((msg) => msg.op === 'mic'))
      f.emit({ type: 'ready' })
      assert.equal(session.ready(), true)
      assert.equal(decodePCM(f.sent.at(-1).pcm).length, engine === 'codex' ? 960 : 640)
      if (engine === 'codex') {
        assert.deepEqual(f.sent[0].tools, [])
        assert.deepEqual(f.sent[0].history, [])
        f.emit({
          type: 'rpc',
          id: 'r',
          method: 'item/tool/call',
          params: { tool: 'memory_lookup', callId: 'q' },
        })
        assert.equal(f.sent.at(-1).success, false)
      } else {
        f.emit({ type: 'final', text: 'hello' })
        await wait(0)
        assert.equal(dispatch.length, 1)
      }
      f.emit({ type: 'pcm', id: '1', pcm: audio(480).toString('base64') })
      assert.equal(out.at(-1).pcm.length, sampleRate / 25)
      session.close()
      assert.equal(session.write(samples), false)
      assert.equal(f.calls.length, 0)
      assert.equal(f.records.length, 0)
    })
  }
test('JSON subprocess protocol preserves Unicode across split packets', async () => {
  const child = new EventEmitter(),
    events = [],
    end = []
  Object.assign(child, { stdin: new PassThrough(), stdout: new PassThrough(), exitCode: 0 })
  const worker = jsonProcess(
    ['fixture', []],
    '.',
    (e) => events.push(e),
    (e) => end.push(e),
    () => child,
  )
  const raw = Buffer.from('{"type":"partial","text":"你好🌍"}\r\n')
  for (const x of raw) child.stdout.write(Buffer.from([x]))
  assert.deepEqual(events, [{ type: 'partial', text: '你好🌍' }])
  child.stdout.write('not-json\n')
  assert.deepEqual(end, ['voice_protocol'])
  worker.close()
})
for (const action of ['allow', 'decline', 'mute', 'close', 'interrupt']) {
  test('RTC requires explicit one-use schedule confirmation, ' + action, async (t) => {
    const f = fixture(t)
    f.opts.chats.tools = () => ({
      dynamicTools: [{ name: 'schedule_create' }],
      onTool: async (n) => {
        f.calls.push(n)
        return { saved: true }
      },
    })
    await f.start()
    f.emit({ type: 'ready' })
    f.emit({
      type: 'rpc',
      id: 'one',
      method: 'item/tool/call',
      params: {
        tool: 'schedule_create',
        callId: 'call',
        arguments: { prompt: 'reminder', at: '2027-12-20T12:00:00Z' },
      },
    })
    await wait(0)
    const event = f.events.find((e) => e.type === 'approval')
    assert.equal(event.details.prompt, 'reminder')
    assert(!f.calls.length)
    if (action === 'allow' || action === 'decline')
      await f.h('answer', { requestId: event.requestId, accept: action === 'allow' })
    else await f.h(action, { muted: true })
    await wait(0)
    await assert.rejects(f.h('answer', { requestId: event.requestId, accept: true }))
    assert.equal(f.calls.length, action === 'allow' ? 1 : 0)
  })
}
test('voice history excludes messages before scope change, mobile and scheduled chat', async (t) => {
  const f = fixture(t)
  f.opts.store.chat = () => ({ scope: 'none', contextStart: 2 })
  f.opts.store.history = () => [
    { seq: 1, role: 'user', content: 'former private context' },
    { seq: 2, role: 'assistant', content: 'previous response' },
    { seq: 3, role: 'user', mobile: true, content: 'mobile' },
    { seq: 4, role: 'assistant', scheduleId: 'timer', content: 'scheduled' },
    { seq: 5, role: 'user', content: 'current context' },
  ]
  await f.start()
  assert.deepEqual(f.sent[0].history, [{ role: 'user', text: 'current context' }])
})
test('native recognition language changes without changing the app language', async (t) => {
  const f = fixture(t)
  await f.start({ engine: 'windows', english: true, language: 'zh' })
  assert.match(Buffer.from(f.children[0].command[1].at(-1), 'base64').toString('utf16le'), /\$culture='zh'/)
  await f.h('close')
  await f.start({ engine: 'windows', english: false, language: 'en' })
  assert.match(Buffer.from(f.children[1].command[1].at(-1), 'base64').toString('utf16le'), /\$culture='en'/)
  assert.equal((await f.h('status')).language, 'en')
  await f.h('close')
  await assert.rejects(f.start({ engine: 'windows', language: 'unknown' }))
})
test('native speech pack query distinguishes missing English, no languages and failed probe', async () => {
  const { speechLanguages } = require('../desktop/voice-audio.cjs')
  assert.deepEqual(await speechLanguages('.', (_f, _a, _p, cb) => cb(null, 'zh\r\nzh\r\nfr')), ['zh'])
  assert.deepEqual(await speechLanguages('.', (_f, _a, _p, cb) => cb(null, '')), [])
  assert.equal(await speechLanguages('.', (_f, _a, _p, cb) => cb(Error('unavailable'))), null)
})
test('remote RTC work approval shows the saved server identifier before dispatch', async (t) => {
  const f = fixture(t)
  f.opts.chats.tools = () => ({
    dynamicTools: [{ name: 'work_dispatch' }],
    onTool: async (n) => {
      f.calls.push(n)
      return { saved: true }
    },
  })
  await f.start()
  f.emit({ type: 'ready' })
  const server_id = JSON.stringify(['qa.local', 'tester', 22, '/work'])
  f.emit({
    type: 'rpc',
    id: 'task',
    method: 'item/tool/call',
    params: { tool: 'work_dispatch', callId: 'remote', arguments: { prompt: 'remote', server_id } },
  })
  await wait(0)
  const request = f.events.find((e) => e.type === 'approval')
  assert.equal(request.details.server_id, server_id)
  await f.h('answer', { requestId: request.requestId, accept: false })
  await wait(0)
  assert.equal(f.calls.length, 0)
})
