'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { mkdtempSync, rmSync, mkdirSync, writeFileSync } = require('node:fs')
const { join } = require('node:path')
const { tmpdir } = require('node:os')
const { setTimeout: wait } = require('node:timers/promises')
const { createVoice, configure } = require('../desktop/voice.cjs')
const { speechCapabilities, speechSegments, nativeCommand } = require('../desktop/voice-audio.cjs')
function fixture(t, opts = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'voice-duplex-'))
  mkdirSync(join(root, 'voice'))
  if (!opts.missing) writeFileSync(join(root, 'voice', 'ready'), '1')
  const f = {
    worker: [],
    events: [],
    logs: [],
    running: new Map(),
    commands: [],
    tasks: [],
    config: opts.cfg || {},
    scope: 'all',
  }
  const deps = {
    root,
    service: root,
    python: 'fake.exe',
    codexExe: async () => 'fixture.exe',
    startupTimeoutMs: opts.timeout,
    store: {
      chat: () => ({ scope: f.scope }),
      history: () => [],
      get: () => f.config,
      put: (_, cfg) => {
        f.config = cfg
      },
    },
    chats: {
      running: f.running,
      recordVoice: (row) => f.logs.push(row),
      tools: () => ({
        dynamicTools: ['schedule_create', 'work_team', 'work_dispatch', 'board_post'].map((name) => ({
          name,
        })),
        onTool: async (n, p) => {
          f.commands.push([n, p])
          return { ok: true }
        },
      }),
      dispatch: async (p) => {
        f.tasks.push(p)
        return opts.dispatch ? opts.dispatch(f, p) : { text: '请说 Hello world! 好的。' }
      },
      handle: async (n, p) => {
        f.commands.push([n, p])
        return opts.accept !== false
      },
    },
    emit: (topic, e) => f.events.push(e),
    jsonProcess: (command, _cwd, receive, fail) => {
      const child = {
        sent: [],
        receive,
        fail,
        command,
        write(p) {
          this.sent.push(p)
        },
        close() {
          this.closed = true
        },
      }
      f.worker.push(child)
      return child
    },
  }
  const service = createVoice(deps)
  f.service = service
  f.run = (m, p = {}) => service.handle(m, { id: 'fixture-session', ...p })
  f.open = async (engine, extra = {}) => {
    await f.run('open', { engine, chatId: 'fixture-chat', sampleRate: 16000, ...extra })
    const child = f.worker.at(-1)
    if (!opts.timeout) child.receive({ type: 'ready' })
    return child
  }
  t.after(() => {
    service.dispose()
    rmSync(root, { recursive: true, force: true, maxRetries: 8 })
  })
  return f
}
function speech() {
  const length = 320 * 6
  const buffer = Buffer.alloc((length + 320 * 40) * 2)
  for (let i = 0; i < length; i++)
    buffer.writeInt16LE(Math.round(3900 * Math.sin(i * 0.13) + 1800 * Math.sin(i * 0.43)), 2 * i)
  return buffer.toString('base64')
}
const last = (child, op) => child.sent.filter((x) => x.op === op).at(-1)
async function speak(f, child, text) {
  await f.run('pcm', { pcm: speech() })
  const pending = last(child, 'recognize')
  assert.ok(pending)
  child.receive({ type: 'final', id: pending.id, text })
  await wait(0)
}
test('recognition and enabled output languages are independent; probe reveals no voice names', async () => {
  const result = await speechCapabilities('.', (_cmd, args, opts, cb) => {
    assert.equal(opts.shell, false)
    assert.match(Buffer.from(args.at(-1), 'base64').toString('utf16le'), /GetInstalledVoices/)
    cb(null, 'zh\r\ntts:en\r\ntts:en\r\ntts:fr\r\nLOCAL_NAME')
  })
  assert.deepEqual(result, { recognition: ['zh'], synthesis: ['en'] })
  assert.deepEqual(await speechCapabilities('.', (_a, _b, _c, cb) => cb(null, 'zh')), {
    recognition: ['zh'],
    synthesis: [],
  })
  assert.equal(await speechCapabilities('.', (_a, _b, _c, cb) => cb(Error('fail'))), null)
})
test('native voice output is selected per short phrase and silent legacy voices produce a warning', () => {
  const [exe, args] = nativeCommand(false),
    script = Buffer.from(args.at(-1), 'base64').toString('utf16le')
  assert.match(exe, /powershell.exe$/)
  assert.ok(args.at(-1).length < 31000)
  assert.match(script, /\$tts.SelectVoice\(\$speaker.VoiceInfo.Name\)/)
  assert.match(script, /speech_voice_/)
  assert.match(script, /ToInt16/)
  assert.doesNotMatch(script, /DefaultAudioDevice|Invoke-Expression|SetOutputToWaveFile/)
  assert.deepEqual(speechSegments('你好 Hello, world! 第 2 轮。', 'zh'), [
    { language: 'zh', text: '你好' },
    { language: 'en', text: 'Hello, world!' },
    { language: 'zh', text: '第 2 轮。' },
  ])
  assert.deepEqual(speechSegments('2026。', 'en'), [{ language: 'en', text: '2026。' }])
  assert.equal(speechSegments('… 🧭', 'zh').length, 0)
  assert.ok(speechSegments('读'.repeat(300) + '𠀀', 'zh').every((x) => Array.from(x.text).length <= 80))
})
test('Chinese-only recognition stays active after failed English synthesis; other Chinese text still plays', async (t) => {
  const f = fixture(t),
    c = await f.open('windows', { language: 'zh', english: true })
  await speak(f, c, '说两种语言')
  const first = last(c, 'speak')
  assert.equal(first.language, 'zh')
  assert.equal(c.sent.filter((p) => p.op === 'speak').length, 1)
  c.receive({ type: 'segment', id: first.id, part: 0 })
  const english = last(c, 'speak')
  assert.equal(english.language, 'en')
  c.receive({ type: 'warning', code: 'speech_voice_en', id: first.id })
  c.receive({ type: 'segment', id: first.id, part: 1 })
  assert.equal(last(c, 'speak').language, 'zh')
  c.receive({ type: 'pcm', id: first.id, pcm: Buffer.alloc(640).toString('base64') })
  c.receive({ type: 'segment', id: first.id, part: 2 })
  assert.ok(last(c, 'finish'))
  c.receive({ type: 'finished', id: first.id })
  assert.equal((await f.run('stats')).phase, 'listening')
  assert.ok(f.events.some((e) => e.code === 'speech_voice_en'))
  assert.ok(f.events.some((e) => e.role === 'assistant' && e.text.includes('Hello world!')))
  await speak(f, c, '继续')
  assert.equal(f.tasks.length, 2)
  assert.equal(f.worker.length, 1)
  assert.equal(f.config.language, 'zh')
})
test('native interruption drops stale recognition, queued segments, warnings and PCM; mute flushes an unfinished utterance', async (t) => {
  const f = fixture(t),
    c = await f.open('windows')
  await f.run('pcm', { pcm: speech() })
  const pending = last(c, 'recognize')
  await f.run('mute', { muted: true })
  await f.run('mute', { muted: false })
  c.receive({ type: 'final', id: pending.id, text: 'old' })
  await speak(f, c, 'new')
  assert.deepEqual(
    f.tasks.map((t) => t.prompt),
    ['new'],
  )
  const { id } = last(c, 'speak')
  await f.run('interrupt')
  c.receive({ type: 'segment', id, part: 0 })
  c.receive({ type: 'warning', code: 'speech_voice_en', id })
  c.receive({ type: 'pcm', id, pcm: Buffer.alloc(640).toString('base64') })
  assert.equal(c.sent.filter((m) => m.op === 'speak').length, 1)
  assert.ok(!f.events.some((e) => ['warning', 'pcm'].includes(e.type)))
})
for (const accept of [true, false])
  test(
    'local VAD and noise do not cancel work; spoken follow-up steers only the current turn ' + accept,
    async (t) => {
      let finish
      const f = fixture(t, {
          accept,
          dispatch: (f, p) =>
            new Promise((done) => {
              f.running.set(p.chatId, { m: { id: 'original' } })
              finish = done
            }),
        }),
        c = await f.open('local')
      c.receive({ type: 'final', text: 'start' })
      await wait(0)
      c.receive({ type: 'speech' })
      c.receive({ type: 'final', text: '嗯。' })
      assert.equal((await f.run('stats')).phase, 'thinking')
      assert.equal(f.commands.length, 0)
      c.receive({ type: 'final', text: 'more' })
      await wait(0)
      assert.deepEqual(f.commands, [['steer', { id: 'original', chatId: 'fixture-chat', text: 'more' }]])
      assert.equal(
        f.events.some((e) => e.code === 'voice_steer_failed'),
        !accept,
      )
      f.running.clear()
      finish({ text: 'complete' })
      await wait(0)
      assert.equal(f.tasks.length, 1)
      assert.equal(last(c, 'speak').text, 'complete')
    },
  )
test('renderer drain can lag TTS finish; a matching partial still cuts the queued audio', async (t) => {
  const f = fixture(t),
    c = await f.open('local')
  c.receive({ type: 'final', text: 'start' })
  await wait(0)
  const { id } = last(c, 'speak')
  c.receive({ type: 'pcm', id, pcm: Buffer.alloc(640).toString('base64') })
  await f.run('playback', { active: true })
  c.receive({ type: 'finished', id })
  c.receive({ type: 'partial', text: '继续', playback_id: 'wrong' })
  assert.equal(
    f.events.some((e) => e.type === 'interrupt'),
    false,
  )
  c.receive({ type: 'partial', text: '继续', playback_id: id })
  assert.equal(f.events.filter((e) => e.type === 'interrupt').length, 1)
  c.receive({ type: 'final', text: '继续' })
  await wait(0)
  c.receive({ type: 'final', text: '停止', interruption: true, playback_id: id })
  assert.equal(f.tasks.length, 2)
  assert.equal(f.events.filter((e) => e.type === 'interrupt').length, 1)
})
test('RTC ignores interrupted media, keeps pending approval on acoustic barge in, and rejects on manual interrupt', async (t) => {
  const f = fixture(t),
    c = await f.open('codex', { allowWeb: true })
  assert.equal(c.sent[0].allowWeb, true)
  c.receive({
    type: 'rpc',
    method: 'thread/realtime/transcript/delta',
    params: { role: 'assistant', mediaTurnId: 'old', delta: 'stale' },
  })
  c.receive({
    type: 'rpc',
    method: 'item/tool/call',
    id: 'tool',
    params: { tool: 'schedule_create', callId: 'one', arguments: { prompt: 'demo' } },
  })
  await wait(0)
  c.receive({ type: 'barge' })
  await wait(0)
  assert.equal(last(c, 'result'), undefined)
  const pcm = Buffer.alloc(640).toString('base64')
  c.receive({ type: 'pcm', pcm })
  c.receive({ type: 'resumed' })
  c.receive({
    type: 'rpc',
    method: 'thread/realtime/transcript/done',
    params: { role: 'assistant', mediaTurnId: 'old', text: 'old' },
  })
  c.receive({ type: 'pcm', pcm })
  assert.equal(f.events.filter((e) => e.type === 'pcm').length, 1)
  await f.run('interrupt')
  await wait(0)
  assert.equal(last(c, 'result').success, false)
  assert.equal(f.logs.length, 0)
  assert.equal(f.commands.length, 0)
})
test('startup deadline releases the session, stale child cannot interrupt reconnect', async (t) => {
  const f = fixture(t, { timeout: 20 })
  const old = await f.open('codex')
  await wait(40)
  assert.equal(old.closed, true)
  assert.equal((await f.run('status')).active, false)
  assert.ok(f.events.some((e) => e.code === 'voice_timeout'))
  f.scope = 'none'
  const next = await f.open('codex', { allowWeb: true })
  next.receive({ type: 'ready' })
  old.receive({ type: 'error', code: 'webrtc' })
  assert.equal(next.sent[0].allowWeb, false)
  assert.equal((await f.run('stats')).ready, true)
})
test('a missing phone model never opens another engine without explicit saved consent', async (t) => {
  const f = fixture(t, { missing: true })
  const mobile = {
    engine: 'local',
    sampleRate: 16000,
    send: () => {},
    dispatch: () => {},
    chatId: 'synthetic',
  }
  assert.equal(f.service.canStartMobile('local'), false)
  await assert.rejects(f.service.openMobile(mobile), /voice_not_installed/)
  assert.equal(f.worker.length, 0)
  await f.run('save', { language: 'zh', allowSpeechFallback: true })
  const phone = await f.service.openMobile(mobile)
  assert.match(f.worker[0].command[0], /powershell.exe$/)
  phone.close()
  assert.throws(() => configure({ allowSpeechFallback: 'true' }))
})
for (const action of [
  'create',
  'rename',
  'add_member',
  'rename_member',
  'remove_member',
  'create_board',
  'list',
  'unknown',
])
  test('work_team ' + action + ' requires a single explicit vote except a read-only listing', async (t) => {
    const f = fixture(t),
      c = await f.open('codex')
    const member = {
      display_name: 'Tester',
      agent: 'codex',
      server_id: 'local-fixture',
      directory: '/demo',
      memory_scope: 'off',
    }
    const payload = {
      action,
      team: 'group',
      member: 'existing',
      name: 'New name',
      sections: ['Updates'],
      board_title: 'Status',
      ...(action === 'create' ? { members: [member] } : member),
    }
    const expected = structuredClone(payload)
    const req = {
      type: 'rpc',
      id: 'task',
      method: 'item/tool/call',
      params: { tool: 'work_team', callId: 'work-1', arguments: payload },
    }
    c.receive(req)
    payload.name = 'changed after request'
    await wait(0)
    const event = f.events.find((e) => e.type === 'approval')
    if (action === 'list') {
      assert.ok(!event)
    } else {
      assert.equal(f.commands.length, 0)
      assert.equal(event.details.action, action)
      assert.equal(event.details.name, expected.name)
      if (action === 'create') assert.deepEqual(event.details.members, [member])
      else assert.equal(event.details.server_id, member.server_id)
      await f.run('answer', { requestId: event.requestId, accept: action !== 'unknown' })
      await wait(0)
      await assert.rejects(f.run('answer', { requestId: event.requestId, accept: true }), /expired/)
    }
    c.receive(req)
    await wait(0)
    assert.deepEqual(f.commands, action === 'unknown' ? [] : [['work_team', expected]])
  })
for (const tool of ['board_post', 'work_dispatch'])
  test(tool + ' presents member and target metadata before approval', async (t) => {
    const f = fixture(t),
      c = await f.open('codex')
    const args = {
      board: 'team',
      member: 'target-id',
      document: 'doc',
      section: 'section',
      text: 'summary',
      prompt: 'task',
    }
    c.receive({
      type: 'rpc',
      id: 'task',
      method: 'item/tool/call',
      params: { tool, callId: 'work', arguments: args },
    })
    await wait(0)
    const event = f.events.find((e) => e.type === 'approval')
    assert.deepEqual(event.details, args)
    await f.run('interrupt')
    await assert.rejects(f.run('answer', { requestId: event.requestId, accept: true }), /expired/)
    assert.equal(f.commands.length, 0)
  })
