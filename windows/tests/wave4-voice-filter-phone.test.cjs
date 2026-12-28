'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const http = require('node:http')
const net = require('node:net')
const os = require('node:os')
const path = require('node:path')
const { randomUUID } = require('node:crypto')
const { spawnSync } = require('node:child_process')
const { setTimeout: delay } = require('node:timers/promises')

const { createPhone, copySensitive } = require('../desktop/phone.cjs')
const { createVoice } = require('../desktop/voice.cjs')
const { gateway } = require('../desktop/connectors-filter.cjs')
const { enrichRemoteCodexConfig } = require('../desktop/connectors.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { Questions } = require('../desktop/agents-forms.cjs')
const { setup } = require('./phone-support.cjs')

const WINDOWS_ROOT = path.resolve(__dirname, '..')

function tempRoot(t, prefix) {
  const dir = fs.realpathSync(
    fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), prefix)),
  )
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 }))
  return dir
}

// ---------------------------------------------------------------------------
// 1. Electron 45 Async Clipboard in copySensitive & phone.cjs handlers
// ---------------------------------------------------------------------------

test('copySensitive uses Electron 45 async clipboard.write with 4-byte history/cloud exclusion Blobs and async readText clear', async (t) => {
  const prevClipboardItem = globalThis.ClipboardItem
  class MockClipboardItem {
    constructor(items) {
      this.items = items
      this.types = Object.keys(items)
    }
  }
  globalThis.ClipboardItem = MockClipboardItem
  t.after(() => {
    if (prevClipboardItem === undefined) delete globalThis.ClipboardItem
    else globalThis.ClipboardItem = prevClipboardItem
  })

  let clipText = ''
  const writtenItems = []
  const asyncBoard = {
    async write(items) {
      await delay(5)
      writtenItems.push(...items)
      clipText = items[0].items['text/plain']
    },
    async readText() {
      await delay(5)
      return clipText
    },
    async writeText(val) {
      await delay(5)
      clipText = val
    },
  }

  let cleared = false
  await copySensitive('secret-e45-token', {
    clipboard: asyncBoard,
    platform: 'win32',
    delayMs: 30,
    onCleared: () => {
      cleared = true
    },
  })

  assert.equal(clipText, 'secret-e45-token')
  assert.equal(writtenItems.length, 1)
  const payload = writtenItems[0].items
  assert.equal(payload['text/plain'], 'secret-e45-token')

  const monitorKey = 'electron application/osclipboard;format="ExcludeClipboardContentFromMonitorProcessing"'
  const historyKey = 'electron application/osclipboard;format="CanIncludeInClipboardHistory"'
  const cloudKey = 'electron application/osclipboard;format="CanUploadToCloudClipboard"'

  assert.ok(payload[monitorKey] instanceof Blob)
  assert.equal(payload[monitorKey].size, 0)

  assert.ok(payload[historyKey] instanceof Blob)
  assert.equal(payload[historyKey].size, 4)
  assert.deepEqual(new Uint8Array(await payload[historyKey].arrayBuffer()), new Uint8Array([0, 0, 0, 0]))

  assert.ok(payload[cloudKey] instanceof Blob)
  assert.equal(payload[cloudKey].size, 4)
  assert.deepEqual(new Uint8Array(await payload[cloudKey].arrayBuffer()), new Uint8Array([0, 0, 0, 0]))

  // Wait for async 30ms timer -> awaits readText() and clears unchanged secret
  await delay(80)
  assert.equal(cleared, true)
  assert.equal(clipText, '')

  // Overwritten clipboard must NOT be cleared
  await copySensitive('secret-e45-token-2', {
    clipboard: asyncBoard,
    platform: 'win32',
    delayMs: 30,
  })
  assert.equal(clipText, 'secret-e45-token-2')
  clipText = 'user-copied-other-data'
  await delay(80)
  assert.equal(clipText, 'user-copied-other-data')

  // Verify phone.copy / phone.copyRelayToken await async clipboard cleanly
  const root = tempRoot(t, 'wave4-phone-clip-')
  const vault = new Map()
  const store = createStore(root)
  const life = createLife({ root, sandbox: true, agents: {}, autoTick: false, emit() {} })
  const chats = createChats({ root, store, life, sandbox: true, emit() {} })
  const phone = createPhone({
    root,
    sandbox: true,
    store,
    life,
    chats,
    platform: 'win32',
    clipboardClearMs: 35,
    clipboard: asyncBoard,
    getSecret: (k) => vault.get(k) || null,
    setSecret: (k, v) => vault.set(k, v),
    emit() {},
  })
  t.after(() => {
    phone.dispose()
    life.dispose()
    store.close()
  })

  await phone.handle('configure', { enabled: true, relay: 'http://127.0.0.1:8787', token: 'ASYNC_RELAY_TOK' })
  await phone.handle('pair')
  assert.equal(await phone.handle('copyRelayToken'), true)
  assert.equal(clipText, 'ASYNC_RELAY_TOK')
  assert.equal(await phone.handle('copy'), true)
  assert.match(clipText, /^jarvis:\/\/pair\?/)
  await delay(90)
  assert.equal(clipText, '')
})

// ---------------------------------------------------------------------------
// 2. Phone work.answer_gate iOS canonical choices & Home/team approval gates
// ---------------------------------------------------------------------------

test('work.answer_gate normalizes canonical iOS choices and routes Home/team approval gates', async (t) => {
  const { request, chats, device, sync } = setup(t)
  device.access = 'full'

  // Part A: Canonical iOS choices against BOTH zh and en approval option labels
  const workChat = chats.create({ work: true, agent: 'codex', access: 'full' })
  const workMsg = { id: randomUUID() }
  chats.running.set(workChat.id, { c: workChat, m: workMsg })
  const decisions = []
  const q = new Questions((e) => {
    workMsg.question = e.type === 'question' ? e : null
  })
  const answeredForms = []
  chats.handle = async (op, args) => {
    assert.equal(op, 'answer')
    answeredForms.push(args)
    return q.answer(args)
  }

  try {
    const cases = [
      [['允许一次', '拒绝'], 'approved', true],
      [['允许一次', '拒绝'], 'denied', false],
      [['允许一次', '拒绝'], 'approve', true],
      [['允许一次', '拒绝'], 'decline', false],
      [['Allow', 'Decline'], 'allow', true],
      [['Allow', 'Decline'], 'deny', false],
      [['Allow', 'Decline'], '允许一次', true],
      [['Allow', 'Decline'], '拒绝', false],
    ]
    for (const [options, choice, expected] of cases) {
      workMsg.id = randomUUID()
      q.ask(
        1,
        {
          approval: true,
          rows: [{ id: 'approval', question: 'Confirm action?', options }],
          reply: (_, accepted) => accepted,
        },
        (v) => decisions.push(v),
      )
      sync.observe('chats')
      const gate = (await request('work.list')).work_sessions.find((s) => s.id === workChat.id).gates[0]
      assert.ok(gate)
      await request('work.answer_gate', { session_id: workChat.id, gate_id: gate.id, choice })
      assert.equal(decisions.at(-1), expected, `choice=${choice} expected ${expected}`)
    }

    // Unknown choice still rejects with unauthorized
    workMsg.id = randomUUID()
    q.ask(
      1,
      {
        approval: true,
        rows: [{ id: 'approval', question: 'Confirm action?', options: ['允许一次', '拒绝'] }],
        reply: (_, accepted) => accepted,
      },
      () => {},
    )
    sync.observe('chats')
    const badGate = (await request('work.list')).work_sessions.find((s) => s.id === workChat.id).gates[0]
    await assert.rejects(
      request('work.answer_gate', { session_id: workChat.id, gate_id: badGate.id, choice: 'unlisted' }),
      /unauthorized/,
    )
    chats.running.delete(workChat.id)

    // Part B: Pending Home/team approval gate (!c.work, non-private) exposed in sync state & routed via work.answer_gate
    const homeChat = chats.create({ work: false, title: 'Home Team Chat', agent: 'codex', access: 'full' })
    const homeMsg = { id: randomUUID() }
    chats.running.set(homeChat.id, { c: homeChat, m: homeMsg })
    const homeDecisions = []
    const homeQ = new Questions((e) => {
      homeMsg.question = e.type === 'question' ? e : null
    })
    chats.handle = async (op, args) => {
      assert.equal(op, 'answer')
      answeredForms.push(args)
      return homeQ.answer(args)
    }

    homeQ.ask(
      1,
      {
        approval: true,
        rows: [{ id: 'team_create', question: '创建协作组？', options: ['允许一次', '拒绝'] }],
        reply: (_, accepted) => accepted,
      },
      (v) => homeDecisions.push(v),
    )
    sync.observe('chats')
    const snap = await request('sync.snapshot')
    const syncedHome = snap.chats.find((row) => row.id === homeChat.id)
    assert.ok(syncedHome, 'Home chat must appear in sync.snapshot.chats')
    assert.equal(syncedHome.gates.length, 1)
    assert.equal(syncedHome.gates[0].question, '创建协作组？')

    // Answer via work.answer_gate using canonical iOS string 'approved' without needing c.work === true
    const homeGateId = syncedHome.gates[0].id
    const res = await request('work.answer_gate', {
      session_id: homeChat.id,
      gate_id: homeGateId,
      choice: 'approved',
    })
    assert.equal(res.accepted, true)
    assert.deepEqual(homeDecisions, [true])
    assert.equal(answeredForms.at(-1).chatId, homeChat.id)
    assert.equal(answeredForms.at(-1).accept, true)

    // Also works when caller passes only gate_id (resolves across chats.running)
    homeMsg.id = randomUUID()
    homeQ.ask(
      2,
      {
        approval: true,
        rows: [{ id: 'board_post', question: '发送到公告板？', options: ['Allow', 'Decline'] }],
        reply: (_, accepted) => accepted,
      },
      (v) => homeDecisions.push(v),
    )
    sync.observe('chats')
    const chatList = await request('chat.list')
    const gate2 = chatList.chats.find((row) => row.id === homeChat.id).gates[0]
    await request('work.answer_gate', { gate_id: gate2.id, choice: 'denied' })
    assert.deepEqual(homeDecisions, [true, false])
  } finally {
    chats.running.clear()
  }
})

// ---------------------------------------------------------------------------
// 3. Voice Backend: Partial Barge-In Steering, RTC Stop/finishingInChat,
//    voice_setup result wait, voice.save re-warm, policy guards, voice_service
// ---------------------------------------------------------------------------

function makeVoiceFixture(t, opts = {}) {
  const root = tempRoot(t, 'wave4-voice-')
  fs.mkdirSync(path.join(root, 'voice'), { recursive: true })
  fs.writeFileSync(path.join(root, 'voice', 'ready'), '1')
  const f = {
    root,
    workers: [],
    events: [],
    records: [],
    running: new Map(),
    commands: [],
    tasks: [],
    config: opts.cfg || {},
    chat: opts.chat || { scope: 'all', access: 'full', agent: 'codex', model: '' },
    codexConfigModel: opts.codexConfigModel || '',
  }
  const deps = {
    root,
    service: root,
    python: 'python.exe',
    codexExe: async () => 'codex.exe',
    fillerDelayMs: opts.fillerDelayMs ?? 5000,
    detachTimeoutMs: opts.detachTimeoutMs ?? 5000,
    detachTranscriptGraceMs: opts.detachTranscriptGraceMs ?? 120,
    agents: {
      handle: async (method, p) => {
        if (method === 'config' && p?.agent === 'codex') {
          return { path: 'codex.exe', model: f.codexConfigModel }
        }
        return null
      },
    },
    store: {
      chat: () => f.chat,
      history: () => [],
      prefs: () => ({ lang: 'zh', agent: 'codex', model: opts.prefModel || '' }),
      get: (_, fallback) => ({ ...fallback, ...f.config }),
      put: (_, cfg) => {
        f.config = cfg
      },
    },
    chats: {
      running: f.running,
      recordVoice: (row) => f.records.push(row),
      tools: () => ({
        dynamicTools: [{ name: 'memory_lookup' }, { name: 'schedule_create' }],
        onTool: async (name, args) => {
          f.commands.push([name, args])
          if (opts.onTool) return opts.onTool(name, args, f)
          return { ok: true }
        },
      }),
      dispatch: async (p) => {
        f.tasks.push(p)
        if (opts.dispatch) return opts.dispatch(f, p)
        return { text: '默认回答。' }
      },
      handle: async (name, p) => {
        f.commands.push([name, p])
        return true
      },
    },
    emit: (topic, e) => f.events.push({ topic, ...e }),
    jsonProcess: (command, cwd, onMessage, onEnd) => {
      const child = {
        command,
        cwd,
        sent: [],
        closed: false,
        receive: onMessage,
        fail: onEnd,
        write(msg) {
          if (!this.closed) this.sent.push(msg)
          return !this.closed
        },
        close() {
          this.closed = true
        },
      }
      f.workers.push(child)
      return child
    },
  }
  f.service = createVoice(deps)
  f.run = (method, p = {}) => f.service.handle(method, { id: 'wave4-session', ...p })
  f.open = async (engine = 'codex', extra = {}) => {
    await f.run('open', { engine, chatId: 'wave4-chat', sampleRate: 24000, ...extra })
    const child = f.workers.at(-1)
    if (opts.autoReady !== false) child.receive({ type: 'ready' })
    return child
  }
  t.after(() => f.service.dispose())
  return f
}

test('Voice Local Pulse partial barge-in hushes playback without calling stopLocal so final transcript steers', async (t) => {
  let finishTurn
  let pushDelta
  const f = makeVoiceFixture(t, {
    dispatch: (fx, p) => {
      fx.running.set(p.chatId, { m: { id: 'run-steer-1', content: '第一句。' } })
      pushDelta = p.onDelta
      return new Promise((resolve) => {
        finishTurn = resolve
      })
    },
  })
  const child = await f.open('local')
  child.receive({ type: 'final', text: '帮我写一份计划' })
  await delay(0)

  // Progressive clause starts speaking while dispatch is STILL in flight
  pushDelta('第一句。')
  const firstSpeak = child.sent.find((m) => m.op === 'speak')
  assert.ok(firstSpeak)
  child.receive({ type: 'pcm', id: firstSpeak.id, pcm: Buffer.alloc(640).toString('base64') })
  await f.run('playback', { active: true })
  assert.equal((await f.run('stats')).phase, 'speaking')

  // Partial barge-in arrives while localInFlight is true!
  child.receive({ type: 'partial', text: '其实' })
  await delay(0)

  // Must NOT hard-stop the active chat run, and must cancel playback cleanly without killing worker!
  assert.equal(
    f.commands.some(([cmd]) => cmd === 'stop'),
    false,
    'Partial barge-in while localInFlight must NOT call stop',
  )
  assert.equal(child.closed, false)
  assert.ok(child.sent.some((m) => m.op === 'cancel'))
  assert.ok(f.events.some((e) => e.type === 'interrupt'))

  // Stale PCM with old epoch id is dropped
  const pcmCountBefore = f.events.filter((e) => e.type === 'pcm').length
  child.receive({ type: 'pcm', id: firstSpeak.id, pcm: Buffer.alloc(640).toString('base64') })
  assert.equal(f.events.filter((e) => e.type === 'pcm').length, pcmCountBefore)

  // Subsequent final transcript steers the active turn cleanly!
  child.receive({ type: 'final', text: '其实改成明天上午' })
  await delay(0)
  assert.deepEqual(f.commands, [
    ['steer', { chatId: 'wave4-chat', id: 'run-steer-1', text: '其实改成明天上午' }],
  ])

  // Steered reply finishes and speaks with new epoch id!
  f.running.clear()
  finishTurn({ text: '第一句。好的，已改成明天上午。' })
  await delay(0)
  const speaksAfterSteer = child.sent.filter((m) => m.op === 'speak')
  assert.ok(speaksAfterSteer.some((m) => m.text.includes('改成明天上午') && m.id !== firstSpeak.id))
})

test('Voice Codex RTC handles user stop command, finishingInChat turn.items extraction, and bounded grace wait', async (t) => {
  // Part A: User stop command in RTC rpc()
  const f1 = makeVoiceFixture(t)
  const c1 = await f1.open('codex')
  c1.receive({
    type: 'rpc',
    method: 'thread/realtime/transcript/done',
    params: { role: 'user', mediaTurnId: 'u-stop', text: '先别说了！' },
  })
  await delay(0)
  assert.equal(f1.records.length, 0)
  assert.ok(c1.sent.some((m) => m.op === 'hush'))
  assert.ok(f1.events.some((e) => e.type === 'interrupt'))

  // Part B: finishingInChat extracts final assistant text from turn/completed params.turn.items
  const f2 = makeVoiceFixture(t)
  const c2 = await f2.open('codex')
  c2.receive({ type: 'rpc', method: 'turn/started', params: { turn: { id: 'turn-items-1' } } })
  const res2 = await f2.run('hangup')
  assert.equal(res2.finishingInChat, true)
  c2.receive({
    type: 'rpc',
    method: 'turn/completed',
    params: {
      turn: {
        id: 'turn-items-1',
        items: [{ type: 'agentMessage', text: '来自 turn.items 的最终回复。' }],
      },
    },
  })
  await delay(0)
  assert.equal(c2.closed, true)
  assert.equal(f2.records.at(-1).content, '来自 turn.items 的最终回复。')

  // Part C: finishingInChat waits boundedly when turn/completed precedes transcript/done
  const f3 = makeVoiceFixture(t, { detachTranscriptGraceMs: 300 })
  const c3 = await f3.open('codex')
  c3.receive({ type: 'rpc', method: 'turn/started', params: { turn: { id: 'turn-grace-1' } } })
  assert.equal((await f3.run('hangup')).finishingInChat, true)
  c3.receive({ type: 'rpc', method: 'turn/completed', params: { turn: { id: 'turn-grace-1', items: [] } } })
  await delay(20)
  assert.equal(c3.closed, false, 'Must wait boundedly for trailing transcript/done')
  c3.receive({
    type: 'rpc',
    method: 'thread/realtime/transcript/done',
    params: { role: 'assistant', mediaTurnId: 'm-grace', text: '延迟送达的完整回答。' },
  })
  await delay(0)
  assert.equal(c3.closed, true)
  assert.equal(f3.records.at(-1).content, '延迟送达的完整回答。')
})

test('Voice setup waits for result event, voice.save re-warms on switch, allowWeb respects read-only Home, follow_home uses Codex default model', async (t) => {
  // Part A: voice_setup.py completion waits for result event (not killed on installed)
  const f = makeVoiceFixture(t, {
    codexConfigModel: 'gpt-6.4-codex-default',
    chat: { scope: 'all', access: 'read', agent: 'codex', model: '' },
  })
  fs.writeFileSync(path.join(f.root, 'voice_setup.py'), '# stub\n')
  await f.run('install')
  const setupChild = f.workers.at(-1)
  setupChild.receive({ type: 'installed' })
  assert.equal(setupChild.closed, false, 'Must NOT kill voice_setup.py immediately on installed')
  assert.equal(
    f.events.some((e) => e.topic === 'voice.setup' && e.type === 'installed'),
    false,
  )
  setupChild.receive({
    type: 'result',
    ok: true,
    total_bytes: 373000000,
    components: [{ id: 'melo', ready: true, size_bytes: 185000000 }],
  })
  assert.equal(setupChild.closed, true)
  const doneSetup = f.events.find((e) => e.topic === 'voice.setup' && e.type === 'installed')
  assert.ok(doneSetup)
  assert.equal(doneSetup.total_bytes, 373000000)
  assert.equal(doneSetup.components[0].id, 'melo')

  // Part B: voice.save re-warms standby on engine switch
  const workersBeforeSave = f.workers.length
  await f.run('save', { engine: 'local', sampleRate: 24000, voice: 'marin', model: 'gpt-6.3-astra', speed: 1 })
  assert.equal(f.workers.length, workersBeforeSave + 1, 'voice.save switching to local must warmUpIfIdle')

  // Part C: Read-only Home chat does NOT enable allowWeb from stale cfg.allowWeb === true,
  // and follow_home resolves configured Codex default model when voiceChat.model is empty!
  const rtcChild = await f.open('codex', { allowWeb: true, model: 'follow_home' })
  assert.equal(rtcChild.sent[0].allowWeb, false, 'Read-only Home chat must keep allowWeb=false')
  assert.equal(rtcChild.sent[0].model, 'gpt-6.4-codex-default')

  // Part D: voice_service.py dev-mode fallback path resolves codex_webrtc & local_voice cleanly
  const checkRes = spawnSync(
    'python3',
    [
      '-c',
      `import sys; sys.path.insert(0, ${JSON.stringify(path.join(WINDOWS_ROOT, 'service'))}); import voice_service; import codex_webrtc; assert (voice_service.DEV_VOICE_RESOURCES / 'local_voice.py').is_file(); print('VOICE_DEV_OK')`,
    ],
    { encoding: 'utf8' },
  )
  assert.equal(checkRes.status, 0, checkRes.stderr)
  assert.match(checkRes.stdout, /VOICE_DEV_OK/)
})

// ---------------------------------------------------------------------------
// 4. Privacy Filter: 40s heartbeat selfTest, 400 on Encoding/GET body, 422 vs 413
// ---------------------------------------------------------------------------

function rawHttp({ port, method = 'GET', reqPath, headers = {}, body = null }) {
  return new Promise((resolve, reject) => {
    let responded = false
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port,
        method,
        path: reqPath,
        headers: {
          Host: `127.0.0.1:${port}`,
          ...headers,
          ...(body != null && headers['Content-Length'] === undefined && headers['Transfer-Encoding'] === undefined
            ? { 'Content-Length': Buffer.byteLength(body) }
            : {}),
        },
      },
      (res) => {
        responded = true
        const chunks = []
        res.on('data', (c) => chunks.push(c))
        res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, text: Buffer.concat(chunks).toString('utf8') }))
      },
    )
    req.on('error', (err) => {
      // Early 413/422 responses with Connection: close can trigger EPIPE/ECONNRESET on the client write side
      // while the server's HTTP response is still delivered on `res`.
      if (responded || err?.code === 'EPIPE' || err?.code === 'ECONNRESET') return
      reject(err)
    })
    if (body != null) req.write(body)
    req.end()
  })
}

function rawTcpHttp(port, payload) {
  return new Promise((resolve, reject) => {
    const sock = net.createConnection({ host: '127.0.0.1', port }, () => sock.end(payload))
    const chunks = []
    sock.on('data', (c) => chunks.push(c))
    sock.on('end', () => {
      const text = Buffer.concat(chunks).toString('utf8')
      const m = text.match(/^HTTP\/1\.1\s+(\d{3})/)
      resolve({ status: m ? Number(m[1]) : 0, raw: text })
    })
    sock.on('error', reject)
  })
}

test('Privacy Filter selfTest uses 40s lastPollAt heartbeat, rejects Content-Encoding/Transfer-Encoding/GET body with 400, returns 422 for >raw <=1MiB', async (t) => {
  const secrets = new Map()
  const gw = gateway({
    getSecret: (k) => secrets.get(k) || null,
    setSecret: (k, v) => secrets.set(k, v),
    notify: () => {},
    timeout: 5000,
  })
  t.after(() => gw.dispose())
  const st = await gw.start({ enabled: true, port: 0, policy: 'p1', revision: 1 })
  const token = gw.token()
  const auth = { Authorization: 'Bearer ' + token }

  // 1. Reject Content-Encoding with 400
  const encRes = await rawHttp({
    port: st.port,
    reqPath: '/v1/filter/batches/next?wait_ms=0',
    headers: { ...auth, 'Content-Encoding': 'gzip' },
  })
  assert.equal(encRes.status, 400)

  // 2. Reject Transfer-Encoding with 400
  const teRes = await rawTcpHttp(
    st.port,
    `GET /v1/filter/batches/next?wait_ms=0 HTTP/1.1\r\nHost: 127.0.0.1:${st.port}\r\nAuthorization: Bearer ${token}\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n`,
  )
  assert.equal(teRes.status, 400)

  // 3. Reject non-empty GET body with 400
  const getBodyRes = await rawTcpHttp(
    st.port,
    `GET /v1/filter/batches/next?wait_ms=0 HTTP/1.1\r\nHost: 127.0.0.1:${st.port}\r\nAuthorization: Bearer ${token}\r\nContent-Length: 5\r\n\r\nhello`,
  )
  assert.equal(getBodyRes.status, 400)

  // 4. POST .../result body > item.raw.length while <= 1 MiB returns 422 (NOT 413), > 1 MiB returns 413
  const pending = gw.filter('codex', 'acc-1', [
    { id: 'r1', updated: '2026-12-28T06:00:00.000Z', title: 'T', body: 'hi' },
  ])
  const leased = await rawHttp({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=500', headers: auth })
  assert.equal(leased.status, 200)
  const resultPath = `/v1/filter/batches/${leased.headers['x-batch']}/result`
  const baseHeaders = {
    ...auth,
    'Content-Type': 'application/x-ndjson',
    'X-Lease': leased.headers['x-lease'],
    'X-Policy': leased.headers['x-policy'],
    'X-Keep': '1',
  }

  const longerThanRaw = leased.text + 'EXTRA_BYTES_WITHIN_1MIB'
  const res422 = await rawHttp({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: baseHeaders,
    body: longerThanRaw,
  })
  assert.equal(res422.status, 422, 'Body > item.raw.length and <= 1 MiB must return 422')

  const res413 = await rawHttp({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: baseHeaders,
    body: Buffer.alloc(1048576 + 16, 0x61),
  })
  assert.equal(res413.status, 413, 'Body > 1 MiB must return 413')

  // Complete the batch cleanly
  const okPost = await rawHttp({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: baseHeaders,
    body: leased.text,
  })
  assert.equal(okPost.status, 200)
  await pending

  // 5. selfTest detects external client via lastPollAt (< 40s) even with waiters.length === 0!
  // At this moment, waiters.length === 0, but lastPollAt was just touched above!
  const selfTestPromise = gw.selfTest()
  await delay(30)
  const testBatch = await rawHttp({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=1000', headers: auth })
  assert.equal(testBatch.status, 200)
  assert.equal(testBatch.headers['x-source'], 'self-test')
  const testLines = testBatch.text.split('\n').filter(Boolean).map((l) => l + '\n')
  await rawHttp({
    port: st.port,
    method: 'POST',
    reqPath: `/v1/filter/batches/${testBatch.headers['x-batch']}/result`,
    headers: {
      ...auth,
      'X-Lease': testBatch.headers['x-lease'],
      'X-Policy': testBatch.headers['x-policy'],
      'X-Keep': '10',
    },
    body: testLines[0],
  })
  const report = await selfTestPromise
  assert.equal(report.ok, true)
  assert.equal(report.external, true, 'selfTest must use external filter when lastPollAt < 40s')
  assert.equal(report.kept, 1)
})

// ---------------------------------------------------------------------------
// 5. Remote Codex enrichRemoteCodexConfig & sources.py Incremental + WeCom Auth
// ---------------------------------------------------------------------------

test('enrichRemoteCodexConfig matches by serverId first, preserves identityFile/proxyJump/user against empty strings, and propagates serverId', () => {
  const hosts = [
    {
      id: 'srv-alpha',
      label: 'Alpha GPU',
      host: '10.0.0.10',
      user: 'alice',
      port: 2222,
      identityFile: '~/.ssh/id_alpha',
      proxyJump: 'bastion-a',
    },
    {
      id: 'srv-beta',
      label: 'Beta GPU',
      host: '10.0.0.10',
      user: 'bob',
      port: 2222,
      identityFile: '~/.ssh/id_beta',
      proxyJump: 'bastion-b',
    },
  ]

  // Empty form fields must NEVER clobber saved host identityFile/proxyJump/user, and serverId is matched first!
  const mergedBeta = enrichRemoteCodexConfig(
    {
      serverId: 'srv-beta',
      host: '10.0.0.10',
      user: '',
      port: 2222,
      identityFile: '',
      proxyJump: '',
      remote: '~/.codex',
    },
    {},
    hosts,
  )
  assert.equal(mergedBeta.serverId, 'srv-beta')
  assert.equal(mergedBeta.user, 'bob')
  assert.equal(mergedBeta.identityFile, '~/.ssh/id_beta')
  assert.equal(mergedBeta.proxyJump, 'bastion-b')

  // Host match without serverId propagates match.id as serverId and preserves saved fields
  const mergedByHost = enrichRemoteCodexConfig(
    { host: '10.0.0.10', user: 'alice', identityFile: '', proxyJump: '' },
    {},
    hosts,
  )
  assert.equal(mergedByHost.serverId, 'srv-alpha')
  assert.equal(mergedByHost.identityFile, '~/.ssh/id_alpha')
  assert.equal(mergedByHost.proxyJump, 'bastion-a')
})

test('sources.py Remote Codex incremental sync + rc classification + WeCom Status: authorized & stderr classification', () => {
  const venvPython = process.env.JARVIS_PYTHON || path.resolve(__dirname, '../../connectors/.venv/bin/python')
  const pyBin = fs.existsSync(venvPython) ? venvPython : 'python3'
  const serviceDir = path.join(WINDOWS_ROOT, 'service')

  const script = `
import json, sys, types
from types import SimpleNamespace
from unittest.mock import patch

if "requests" not in sys.modules:
    try:
        import requests  # noqa: F401
    except ModuleNotFoundError:
        sys.modules["requests"] = types.ModuleType("requests")

sys.path.insert(0, ${JSON.stringify(serviceDir)})
import sources as s

# 1. Incremental Remote Codex: passes known/since_ms/resolved_dir/binding into request and returns updated sync_state
prior_state = {
    "resolved_dir": "/home/dev/.codex",
    "binding": "bind-xyz",
    "cursor_ms": 1735368912000,
    "since_ms": 1735368792000,
    "known": {
        "t1": {"updated": 1735368900000, "bytes": 100, "mtime_ns": 111, "hashes": {"0": "h0"}}
    },
}
remote_resp = {
    "binding": "bind-xyz",
    "resolved_dir": "/home/dev/.codex",
    "threads": [
        {"id": "t1", "updated": 1735368900000, "bytes": 100, "mtime_ns": 111},
        {"id": "t2", "updated": 1735369000000, "bytes": 240, "mtime_ns": 222},
    ],
    "checked": {"t2": [0]},
    "messages": [
        {"thread_id": "t2", "ordinal": 0, "role": "user", "at_ms": 1735369000000, "text": "new msg", "content_hash": "h2"}
    ],
    "files": [],
}

captured_stdin = []
def fake_run(args, **kwargs):
    captured_stdin.append(kwargs.get("input", b"").decode("utf-8"))
    return SimpleNamespace(returncode=0, stdout=json.dumps(remote_resp).encode("utf-8"), stderr=b"")

with patch.object(s.shutil, "which", return_value="/usr/bin/ssh"), patch.object(s.subprocess, "run", side_effect=fake_run):
    out = []
    s.execute(
        {
            "source": "codex-remote",
            "config": {"host": "gpu.local", "remote": "~/.codex"},
            "sync_state": prior_state,
            "cached": ["t1/0"],
        },
        out.append,
    )
    assert '"known"' in captured_stdin[0] and '"since_ms": 1735368792000' in captured_stdin[0], captured_stdin[0]
    assert '"resolved_dir": "/home/dev/.codex"' in captured_stdin[0]
    assert '"binding": "bind-xyz"' in captured_stdin[0]
    reuses = [e["reuse"] for e in out if "reuse" in e]
    assert reuses == ["t1/0"], reuses
    done = out[-1]
    assert done["done"] is True
    assert done["sync_state"]["binding"] == "bind-xyz"
    assert done["sync_state"]["resolved_dir"] == "/home/dev/.codex"
    assert done["sync_state"]["cursor_ms"] == 1735369000000
    assert done["sync_state"]["known"]["t1"]["hashes"]["0"] == "h0"
    assert done["sync_state"]["known"]["t2"]["hashes"]["0"] == "h2"

# 2. Remote Codex rc == 255 -> ssh_offline; rc == 1 -> remote_reader_failed
with patch.object(s.shutil, "which", return_value="/usr/bin/ssh"):
    with patch.object(s.subprocess, "run", return_value=SimpleNamespace(returncode=255, stdout=b"", stderr=b"Connection refused")):
        try:
            s.remote_codex({"host": "gpu.local"})
            raise AssertionError("expected ssh_offline")
        except s.ReaderError as e:
            assert str(e) == "ssh_offline", str(e)
    with patch.object(s.subprocess, "run", return_value=SimpleNamespace(returncode=127, stdout=b"", stderr=b"python3: not found")):
        try:
            s.remote_codex({"host": "gpu.local"})
            raise AssertionError("expected remote_reader_failed")
        except s.ReaderError as e:
            assert str(e) == "remote_reader_failed", str(e)

# 3. WeCom Auth: requires Status: authorized + Bot ID:, errors="replace", classifies stderr
with patch.object(s, "_resolve_wecom_command", return_value=["/usr/bin/wecom-cli"]):
    # Missing Status: authorized -> wecom_auth
    with patch.object(s.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=b"Status: expired\\nBot ID: bot123\\n", stderr=b"")):
        try:
            s.wecom({"scope": "todo"})
            raise AssertionError("expected wecom_auth")
        except s.ReaderError as e:
            assert str(e) == "wecom_auth", str(e)

    # Valid Status: authorized + Bot ID with non-UTF-8 bytes (errors="replace") succeeds through AUTH!
    calls = []
    def wecom_fake(cmd, **kwargs):
        calls.append(cmd)
        if cmd[-2:] == ["auth", "show"]:
            return SimpleNamespace(returncode=0, stdout=b"Status: authorized\\r\\nBot ID: bot-999\\r\\nNote: \\xff\\xfe\\r\\n", stderr=b"")
        return SimpleNamespace(returncode=0, stdout=json.dumps({"data": {"items": [], "userid": "u1"}}).encode("utf-8"), stderr=b"")

    with patch.object(s.subprocess, "run", side_effect=wecom_fake):
        who, rows = s.wecom({"scope": "todo"})
        assert who and isinstance(who, str)
        list(rows)

    # Stderr classification: permission/scope -> wecom_scope, rate limit -> rate, network/timeout -> network
    for stderr_bytes, expected_err in [
        (b"Error: missing permission scope \\xff", "wecom_scope"),
        (b"HTTP 429 rate limit exceeded", "rate"),
        (b"connection timed out over network", "network"),
    ]:
        with patch.object(s.subprocess, "run", return_value=SimpleNamespace(returncode=1, stdout=b"", stderr=stderr_bytes)):
            try:
                s.wecom({"scope": "todo"})
                raise AssertionError("expected " + expected_err)
            except s.ReaderError as e:
                assert str(e) == expected_err, f"got {e} expected {expected_err}"

print("WAVE4_PY_OK")
`
  const res = spawnSync(pyBin, ['-X', 'utf8', '-c', script], { encoding: 'utf8' })
  assert.equal(res.status, 0, `Python failed:\nstdout: ${res.stdout}\nstderr: ${res.stderr}`)
  assert.match(res.stdout, /WAVE4_PY_OK/)
})

// ---------------------------------------------------------------------------
// 6. Frontend Structural Invariants (Voice Singleton, Preferences, CSS, Connectors)
// ---------------------------------------------------------------------------

test('Frontend fixes preserve singleton VoiceController, VoicePreferences guards, WCAG AA light mode, and Connector fixes', () => {
  const voiceTsx = fs.readFileSync(path.join(WINDOWS_ROOT, 'src', 'Voice.tsx'), 'utf8')
  const voiceCss = fs.readFileSync(path.join(WINDOWS_ROOT, 'src', 'Voice.css'), 'utf8')
  const connTsx = fs.readFileSync(path.join(WINDOWS_ROOT, 'src', 'Connectors.tsx'), 'utf8')
  const guidesTsx = fs.readFileSync(path.join(WINDOWS_ROOT, 'src', 'ConnectorsGuides.tsx'), 'utf8')
  const parityCss = fs.readFileSync(path.join(WINDOWS_ROOT, 'src', 'ConnectorParity.css'), 'utf8')

  // Singleton VoiceController + stateless VoiceRibbonBar
  assert.match(voiceTsx, /class VoiceController/)
  assert.match(voiceTsx, /const voiceController = new VoiceController\(\)/)
  assert.match(voiceTsx, /new CustomEvent\('voice-chat-created'/)
  assert.match(voiceTsx, /wantsLocalRef/)
  assert.match(voiceTsx, /componentLabel\(installStage\)/)
  assert.match(voiceTsx, /\{\(cfg\.installed \|\| sandbox \|\| cfg\.engine === 'windows'\) && \(\s*<section className="wv-panel" data-testid="voice-local-options">/)

  // VoiceRibbonBar must NOT instantiate AudioContext or tear down on unmount
  const ribbonStart = voiceTsx.indexOf('export function VoiceRibbonBar(')
  const prefsStart = voiceTsx.indexOf('export function VoicePreferences(')
  const ribbonBody = voiceTsx.slice(ribbonStart, prefsStart)
  assert.ok(!ribbonBody.includes('new AudioContext'), 'VoiceRibbonBar must not own AudioContext')
  assert.ok(!ribbonBody.includes('getUserMedia'), 'VoiceRibbonBar must not own MediaStream')
  assert.ok(!ribbonBody.includes('teardown('), 'VoiceRibbonBar unmount must not call teardown()')

  // Voice.css left alignment + light mode WCAG AA overrides
  assert.match(voiceCss, /\.wv-error\s*\{[^}]*text-align:\s*left/s)
  assert.match(voiceCss, /:root\.light \.wv-warning-pill[\s\S]*?#9a3412/)
  assert.match(voiceCss, /:root\.light \.wv-badge\.is-ready[\s\S]*?#15803d/)
  assert.match(voiceCss, /:root\.light \.wv-error[\s\S]*?#b45309/)

  // Connectors.tsx empty port guard, disabled bumpPolicy guard, RemoteCodexPanel serverId matching
  assert.match(connTsx, /trimmedPort === ''/)
  assert.match(connTsx, /disabled=\{!h\.enabled\}/)
  assert.match(connTsx, /h\?\.id && h\.id === cfg\.serverId/)

  // ConnectorsGuides.tsx ProfileChooser propagates identityFile, proxyJump, serverId, label
  assert.match(guidesTsx, /identityFile:\s*h\.identityFile \|\| ''/)
  assert.match(guidesTsx, /proxyJump:\s*h\.proxyJump \|\| ''/)
  assert.match(guidesTsx, /serverId:\s*h\.id \|\| ''/)
  assert.match(guidesTsx, /h\.label/)

  // ConnectorParity.css light-mode WCAG AA overrides
  assert.match(parityCss, /:root\.light \.cw-root \.cp-client-state\.cp-online[\s\S]*?#15803d/)
  assert.match(parityCss, /:root\.light \.cw-root \.cp-ok-note[\s\S]*?#15803d/)
})
