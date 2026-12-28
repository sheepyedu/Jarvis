'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { join } = require('node:path')
const {
  mkdtempSync,
  rmSync,
  mkdirSync,
  writeFileSync,
  readFileSync,
  existsSync,
  symlinkSync,
} = require('node:fs')
const { tmpdir } = require('node:os')
const { spawnSync } = require('node:child_process')
const { setTimeout: wait } = require('node:timers/promises')

const {
  createVoice,
  configure,
  isStop,
  isNoiseOnly,
  meaningful,
  localUtterance,
  splitClauses,
  NOISE_TOKENS,
} = require('../desktop/voice.cjs')
const { Utterance, holdFrames, hold_frames } = require('../desktop/voice-audio.cjs')

const WINDOWS_ROOT = join(__dirname, '..')
const VOICE_SETUP_PY = join(WINDOWS_ROOT, 'service', 'voice_setup.py')
const CODEX_WEBRTC_PY = join(WINDOWS_ROOT, '..', 'macOS', 'Resources', 'JarvisVoice', 'codex_webrtc.py')

function audio(samples, signal = (i) => Math.sin(0.12 * i) * 4400 + Math.sin(0.43 * i) * 1800) {
  const out = Buffer.alloc(samples * 2)
  for (let i = 0; i < samples; i++) out.writeInt16LE(Math.round(signal(i)), i * 2)
  return out
}

function createFixture(t, opts = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave2-voice-'))
  mkdirSync(join(root, 'voice'), { recursive: true })
  if (!opts.missing) writeFileSync(join(root, 'voice', 'ready'), '1')
  const f = {
    root,
    workers: [],
    events: [],
    records: [],
    running: new Map(),
    commands: [],
    tasks: [],
    config: opts.cfg || {},
    chat: opts.chat || { scope: 'all', access: 'full', agent: 'codex', model: 'gpt-6.3-astra' },
  }
  const deps = {
    root,
    service: root,
    python: 'python.exe',
    codexExe: async () => 'codex.exe',
    fillerDelayMs: opts.fillerDelayMs ?? 60,
    detachTimeoutMs: opts.detachTimeoutMs ?? 5000,
    store: {
      chat: () => f.chat,
      history: () => [],
      get: (_, fallback) => ({ ...fallback, ...f.config }),
      put: (_, cfg) => {
        f.config = cfg
      },
    },
    chats: {
      running: f.running,
      recordVoice: (row) => f.records.push(row),
      tools: () => ({
        dynamicTools: [
          { name: 'memory_lookup' },
          { name: 'schedule_create' },
          { name: 'work_dispatch' },
        ],
        onTool: async (name, args) => {
          f.commands.push([name, args])
          if (opts.onTool) return opts.onTool(name, args, f)
          return { ok: true, tool: name }
        },
      }),
      dispatch: async (p) => {
        f.tasks.push(p)
        if (opts.dispatch) return opts.dispatch(f, p)
        return { text: '好的，已经帮你查到了。' }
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
  f.run = (method, p = {}) => f.service.handle(method, { id: 'wave2-session', ...p })
  f.open = async (engine = 'codex', extra = {}) => {
    await f.run('open', { engine, chatId: 'wave2-chat', sampleRate: 24000, ...extra })
    const child = f.workers.at(-1)
    if (opts.autoReady !== false) child.receive({ type: 'ready' })
    return child
  }
  t.after(() => {
    f.service.dispose()
    rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 50 })
  })
  return f
}

// ---------------------------------------------------------------------------
// 1. Acoustic Barge-In Protection (In-Flight Dynamic Tools & Pending Approvals)
// ---------------------------------------------------------------------------

test('acoustic barge-in does NOT kill an in-flight dynamic tool', async (t) => {
  let resolveTool
  const f = createFixture(t, {
    onTool: () =>
      new Promise((resolve) => {
        resolveTool = resolve
      }),
  })
  const child = await f.open('codex')
  child.receive({
    type: 'rpc',
    id: 'tool-req-1',
    method: 'item/tool/call',
    params: { tool: 'memory_lookup', callId: 'call-1', arguments: { query: 'flight' } },
  })
  await wait(0)
  assert.equal((await f.run('stats')).inFlightTools, 1)

  // Acoustic barge-in arrives while memory_lookup is still running.
  child.receive({ type: 'barge' })
  await wait(0)
  // Must NOT send destructive op: 'cancel' or deny the in-flight tool!
  assert.equal(child.sent.some((m) => m.op === 'cancel'), false)
  assert.equal(child.sent.some((m) => m.op === 'result'), false)

  // Tool finishes and returns success cleanly.
  resolveTool({ matches: ['CA985'] })
  await wait(0)
  const resultMsg = child.sent.find((m) => m.op === 'result' && m.id === 'tool-req-1')
  assert.ok(resultMsg)
  assert.equal(resultMsg.success, true)
  assert.match(resultMsg.text, /CA985/)
})

test('acoustic barge-in does NOT cancel a pending user approval; manual interrupt DOES', async (t) => {
  const f = createFixture(t)
  const child = await f.open('codex')
  child.receive({
    type: 'rpc',
    id: 'sched-1',
    method: 'item/tool/call',
    params: { tool: 'schedule_create', callId: 'sched-call-1', arguments: { prompt: 'Standup', at: '2027-01-01T09:00:00Z' } },
  })
  await wait(0)
  const approvalEvent = f.events.find((e) => e.type === 'approval')
  assert.ok(approvalEvent)
  assert.equal((await f.run('stats')).pendingApproval, true)

  // Acoustic barge-in must preserve the pending approval gate!
  child.receive({ type: 'barge' })
  await wait(0)
  assert.equal((await f.run('stats')).pendingApproval, true)
  assert.equal(child.sent.some((m) => m.op === 'result'), false)

  // User approves explicitly after barge-in -> tool executes cleanly.
  await f.run('answer', { requestId: approvalEvent.requestId, accept: true })
  await wait(0)
  const resultMsg = child.sent.find((m) => m.op === 'result' && m.id === 'sched-1')
  assert.ok(resultMsg)
  assert.equal(resultMsg.success, true)
  assert.equal(f.commands.length, 1)

  // Now verify manual interrupt DOES cancel a pending approval.
  child.receive({
    type: 'rpc',
    id: 'sched-2',
    method: 'item/tool/call',
    params: { tool: 'schedule_create', callId: 'sched-call-2', arguments: { prompt: 'Cancel me' } },
  })
  await wait(0)
  await f.run('interrupt')
  await wait(0)
  assert.equal((await f.run('stats')).pendingApproval, false)
  const denied = child.sent.find((m) => m.op === 'result' && m.id === 'sched-2')
  assert.ok(denied)
  assert.equal(denied.success, false)
})

// ---------------------------------------------------------------------------
// 2. Clause-by-Clause Streaming TTS for Local Pulse
// ---------------------------------------------------------------------------

test('splitClauses progressively splits Chinese, English and newline clause boundaries', () => {
  const step1 = splitClauses('今天天气不错', '', false)
  assert.deepEqual(step1.clauses, [])
  assert.equal(step1.queued, '')

  const step2 = splitClauses('今天天气不错。明天会', step1.queued, false)
  assert.deepEqual(step2.clauses, ['今天天气不错。'])
  assert.equal(step2.queued, '今天天气不错。')

  const step3 = splitClauses('今天天气不错。明天会下雨！\nRemember umbrella.', step2.queued, false)
  assert.deepEqual(step3.clauses, ['明天会下雨！', 'Remember umbrella.'])

  const step4 = splitClauses('今天天气不错。明天会下雨！\nRemember umbrella. Stay warm', step3.queued, true)
  assert.deepEqual(step4.clauses, ['Stay warm'])
})

test('Local Pulse enqueues clause-by-clause TTS progressively before dispatch completes', async (t) => {
  let finishTurn
  let pushDelta
  const f = createFixture(t, {
    fillerDelayMs: 5000,
    dispatch: (_f, p) => {
      pushDelta = p.onDelta
      return new Promise((resolve) => {
        finishTurn = resolve
      })
    },
  })
  const child = await f.open('local')
  child.receive({ type: 'final', text: '今天天气怎么样' })
  await wait(0)

  // Verify localUtterance concise voice prompt was injected into dispatch, not user transcript!
  assert.match(f.tasks[0].prompt, /实时语音模式/)
  const userTranscript = f.events.find((e) => e.type === 'transcript' && e.role === 'user' && e.final)
  assert.equal(userTranscript.text, '今天天气怎么样')

  // Stream clauses while dispatch is still running.
  pushDelta('今天晴朗。')
  pushDelta('气温二十五度！')
  const midSpeaks = child.sent.filter((m) => m.op === 'speak').map((m) => m.text)
  assert.deepEqual(midSpeaks, ['今天晴朗。', '气温二十五度！'])
  assert.equal(child.sent.some((m) => m.op === 'finish'), false)

  // Finish the turn with final tail.
  finishTurn({ text: '今天晴朗。气温二十五度！适合出门散步。' })
  await wait(0)
  const allSpeaks = child.sent.filter((m) => m.op === 'speak').map((m) => m.text)
  assert.deepEqual(allSpeaks, ['今天晴朗。', '气温二十五度！', '适合出门散步。'])
  assert.equal(child.sent.filter((m) => m.op === 'finish').length, 1)
})

// ---------------------------------------------------------------------------
// 3. 600ms Filler Phrase Trigger (Once Per Slow Turn, Cancelled When Fast)
// ---------------------------------------------------------------------------

test('Local Pulse triggers filler phrase once when reasoning exceeds threshold', async (t) => {
  let finishTurn
  const f = createFixture(t, {
    fillerDelayMs: 35,
    dispatch: () =>
      new Promise((resolve) => {
        finishTurn = resolve
      }),
  })
  const child = await f.open('local', { english: false })
  child.receive({ type: 'final', text: '帮我查一下明天的日程' })
  await wait(80)

  const fillers = child.sent.filter((m) => m.op === 'filler')
  assert.equal(fillers.length, 1)
  assert.equal(fillers[0].text, '我帮你查一下。')

  finishTurn({ text: '明天上午十点有产品评审。' })
  await wait(45)
  // Still only spoken once!
  assert.equal(child.sent.filter((m) => m.op === 'filler').length, 1)
})

test('Local Pulse English filler uses "Let me check." and cancels filler when fast clause arrives', async (t) => {
  let finishFast
  const f1 = createFixture(t, {
    fillerDelayMs: 80,
    dispatch: (_f, p) =>
      new Promise((resolve) => {
        p.onDelta('Done.')
        finishFast = resolve
      }),
  })
  const c1 = await f1.open('local', { english: true })
  c1.receive({ type: 'final', text: 'Quick check' })
  await wait(110)
  assert.equal(c1.sent.filter((m) => m.op === 'filler').length, 0)
  finishFast({ text: 'Done.' })

  let finishSlow
  const f2 = createFixture(t, {
    fillerDelayMs: 30,
    dispatch: () =>
      new Promise((resolve) => {
        finishSlow = resolve
      }),
  })
  const c2 = await f2.open('local', { english: true })
  c2.receive({ type: 'final', text: 'Check my calendar' })
  await wait(70)
  const fillers = c2.sent.filter((m) => m.op === 'filler')
  assert.equal(fillers.length, 1)
  assert.equal(fillers[0].text, 'Let me check.')
  finishSlow({ text: 'You have one meeting.' })
})

// ---------------------------------------------------------------------------
// 4. finishingInChat on Hangup (Local Pulse & Codex RTC)
// ---------------------------------------------------------------------------

test('Local Pulse hangup during in-flight turn enters finishingInChat without killing chat turn', async (t) => {
  let finishTurn
  const f = createFixture(t, {
    fillerDelayMs: 5000,
    dispatch: (fx, p) => {
      fx.running.set(p.chatId, { m: { id: 'run-42', content: '' } })
      return new Promise((resolve) => {
        finishTurn = resolve
      })
    },
  })
  const child = await f.open('local')
  child.receive({ type: 'final', text: '整理这周会议纪要' })
  await wait(0)

  // Hang up while dispatch is in-flight!
  const res = await f.run('hangup')
  assert.equal(res.finishingInChat, true)
  assert.equal(child.closed, true) // Local speech worker closed immediately
  // Must NOT stop the underlying chat turn!
  assert.equal(f.commands.some(([name]) => name === 'stop'), false)
  assert.ok(f.events.some((e) => e.type === 'state' && e.phase === 'finishingInChat' && e.finishingInChat === true))
  assert.equal((await f.run('status')).finishingInChat, true)

  // Underlying turn finishes into chat cleanly -> emits ended with finishingInChat: false.
  f.running.clear()
  finishTurn({ text: '已整理完毕。' })
  await wait(0)
  assert.equal((await f.run('status')).finishingInChat, false)
  assert.ok(f.events.some((e) => e.type === 'state' && e.phase === 'ended' && e.finishingInChat === false))
})

test('Codex RTC hangup during in-flight dynamic tool detaches media and completes tool into chat', async (t) => {
  let resolveTool
  const f = createFixture(t, {
    onTool: () =>
      new Promise((resolve) => {
        resolveTool = resolve
      }),
  })
  const child = await f.open('codex')
  child.receive({ type: 'rpc', method: 'turn/started', params: { turn: { id: 'turn-99' } } })
  child.receive({
    type: 'rpc',
    id: 'call-rpc-99',
    method: 'item/tool/call',
    params: { tool: 'memory_lookup', callId: 'c99', arguments: { q: 'budget' } },
  })
  await wait(0)

  const res = await f.run('hangup')
  assert.equal(res.finishingInChat, true)
  assert.equal(child.closed, false) // Worker stays alive to deliver tool result & transcript!
  assert.ok(child.sent.some((m) => m.op === 'detach'))

  resolveTool({ total: 2 })
  await wait(0)
  assert.ok(child.sent.some((m) => m.op === 'result' && m.id === 'call-rpc-99' && m.success === true))

  child.receive({
    type: 'rpc',
    method: 'thread/realtime/transcript/done',
    params: { role: 'assistant', mediaTurnId: 'm99', text: '预算报告共 2 条记录。' },
  })
  child.receive({ type: 'rpc', method: 'turn/completed', params: { turn: { id: 'turn-99' } } })
  await wait(0)

  assert.equal(child.closed, true)
  assert.equal(f.records.at(-1).content, '预算报告共 2 条记录。')
  assert.equal((await f.run('status')).finishingInChat, false)
})

// ---------------------------------------------------------------------------
// 5. warmUpIfIdle Standby Adoption & Settings Sync
// ---------------------------------------------------------------------------

test('warmUpIfIdle pre-warms Local Pulse worker and adopts it on open without double-spawning', async (t) => {
  const f = createFixture(t, { autoReady: false })
  assert.equal(f.service.warmUpIfIdle('local'), true)
  assert.equal(f.workers.length, 1)
  const warmWorker = f.workers[0]
  warmWorker.receive({ type: 'ready' })

  // Opening Local Pulse adopts the already-ready warm worker!
  await f.open('local', { speed: 1.15 })
  assert.equal(f.workers.length, 1)
  assert.equal((await f.run('stats')).ready, true)
  assert.equal((await f.run('stats')).phase, 'listening')
  assert.ok(warmWorker.sent.some((m) => m.op === 'config' && m.speed === 1.15))
  assert.ok(warmWorker.sent.some((m) => m.op === 'reset'))

  // Events on adopted worker still reach the live session!
  warmWorker.receive({ type: 'final', text: '测试预热' })
  await wait(0)
  assert.equal(f.tasks.length, 1)
})

// ---------------------------------------------------------------------------
// 6. All 22 Mac Noise Tokens & Stop Commands (including 等一等 / 先别说了)
// ---------------------------------------------------------------------------

test('all 22 Mac noise tokens plus extended markers are filtered while real speech passes', () => {
  const mac22 = [
    '嗯',
    '呃',
    '啊',
    '哦',
    '额',
    '唔',
    '哼',
    '哈',
    '咳',
    '诶',
    '哎',
    '唉',
    '哇',
    'uh',
    'um',
    'ah',
    'oh',
    'hm',
    'hmm',
    'er',
    'eh',
    'mm',
  ]
  assert.equal(mac22.length, 22)
  for (const token of [...mac22, '呵', '嗯嗯', 'mhm', '[blank_audio]', '(music)', '  嗯。 ', 'HMM!']) {
    assert.equal(isNoiseOnly(token), true, `Expected noise token to be filtered: ${token}`)
    assert.equal(meaningful(token), '', `Expected meaningful("") for noise token: ${token}`)
  }
  for (const token of mac22) {
    assert.ok(NOISE_TOKENS.has(token), `NOISE_TOKENS missing: ${token}`)
  }
  for (const speech of ['你好', '明天天气', '帮我查一下', 'hello', 'yes', 'OK sure']) {
    assert.equal(isNoiseOnly(speech), false, `Real speech wrongly filtered: ${speech}`)
    assert.ok(meaningful(speech).length > 0)
  }
})

test('stop commands recognize 等一等, 先别说了, wait a second and all Mac stop phrases', () => {
  for (const cmd of [
    '等一等',
    '请等一等。',
    '先别说了',
    '先别说了！',
    '停一下',
    '别说了',
    '暂停',
    'stop',
    'hold on',
    'wait a second',
    'Please wait a second!',
  ]) {
    assert.equal(isStop(cmd), true, `Expected stop command: ${cmd}`)
  }
  for (const normal of ['等一等再告诉我', '先别说了之后帮我记一下', 'st+op', 'wait a second and check']) {
    assert.equal(isStop(normal), false, `Ordinary phrase wrongly stopped: ${normal}`)
  }
})

test('Local Pulse ignores noise tokens without dispatching a chat turn', async (t) => {
  const f = createFixture(t)
  const child = await f.open('local')
  for (const noise of ['嗯', '哦。', '唉', 'mhm', '[blank_audio]', '(music)']) {
    child.receive({ type: 'final', text: noise })
  }
  await wait(0)
  assert.equal(f.tasks.length, 0)
})

// ---------------------------------------------------------------------------
// 7. allowWeb Auto-Enable on Full Home Access & follow_home Backing Model
// ---------------------------------------------------------------------------

test('allowWeb enables automatically when Home access is full and follow_home resolves chat model', async (t) => {
  const f = createFixture(t, {
    chat: { scope: 'all', access: 'full', agent: 'codex', model: 'gpt-5.4-home' },
  })
  const child = await f.open('codex', { allowWeb: false, model: 'follow_home' })
  assert.equal(child.sent[0].allowWeb, true)
  assert.equal(child.sent[0].model, 'gpt-5.4-home')

  // Non-full read access with allowWeb: false keeps allowWeb disabled.
  await f.run('close', { force: true })
  f.chat = { scope: 'all', access: 'read', agent: 'codex', model: 'gpt-5.4-home' }
  const child2 = await f.open('codex', { allowWeb: false, model: 'gpt-6.3-astra' })
  assert.equal(child2.sent[0].allowWeb, false)
  assert.equal(child2.sent[0].model, 'gpt-6.3-astra')

  // Reject unknown model strings cleanly while allowing follow_home.
  assert.equal(configure({ model: 'follow_home' }).model, 'follow_home')
  assert.throws(() => configure({ model: 'invalid-model' }))
})

// ---------------------------------------------------------------------------
// 8. Adaptive hold_frames Hysteresis (desktop/voice-audio.cjs)
// ---------------------------------------------------------------------------

test('hold_frames matches Mac adaptive silence budgets across utterance categories', () => {
  assert.equal(hold_frames, holdFrames)
  assert.equal(holdFrames(''), 70)
  assert.equal(holdFrames('停一下'), 13)
  assert.equal(holdFrames('先别说了'), 13)
  assert.equal(holdFrames('等一等'), 13)
  assert.equal(holdFrames('你好吗'), 43)
  assert.equal(holdFrames('今天天气很好。'), 43)
  assert.equal(holdFrames('帮我查一下'), 68)
  assert.equal(holdFrames('I want to know about'), 68)
  assert.equal(holdFrames('你好'), 60)
  assert.equal(holdFrames('帮我看看看看', true), 70)
  assert.equal(holdFrames('take take', true), 70)
  assert.equal(holdFrames('继续研究本次问题', false, true), 68)
  assert.equal(holdFrames('看看我明天要做什么'), 54)
})

test('Utterance extends hold budget after mid-sentence breath pause and adapts to partial text', () => {
  const ended = []
  const vad = new Utterance(
    () => {},
    (buf) => ended.push(buf.length),
  )
  assert.equal(vad.holdBudget(), 38)
  // Feed 16 voiced blocks, 14 silent blocks (breath pause), 20 voiced blocks -> resumed = true!
  vad.feed(audio(320 * 16))
  vad.feed(Buffer.alloc(640 * 14))
  vad.feed(audio(320 * 20))
  assert.equal(vad.resumed, true)
  assert.equal(vad.holdBudget(), 44)

  // With adaptive partial text, stop command shrinks budget while continuation expands it.
  vad.setPartial('停一下')
  const stopBudget = vad.holdBudget()
  vad.setPartial('帮我查一下')
  const contBudget = vad.holdBudget()
  assert.ok(stopBudget < contBudget, `Expected stopBudget (${stopBudget}) < contBudget (${contBudget})`)
  assert.equal(ended.length, 0)
})

// ---------------------------------------------------------------------------
// 9. voice_setup.py --check, --uninstall & Pinned Packages
// ---------------------------------------------------------------------------

test('voice_setup.py --check reports structured component JSON and pinned versions; --uninstall cleans up safely', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'wave2-voice-setup-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))

  // 1. Fresh empty root -> --check returns structured JSON with ready: false and exact pins.
  const check1 = spawnSync('python3', ['-IB', VOICE_SETUP_PY, '--check', '--root', dir], {
    encoding: 'utf8',
    timeout: 15000,
  })
  assert.equal(check1.status, 0, check1.stderr)
  const parsed1 = JSON.parse(check1.stdout.trim())
  assert.equal(parsed1.type, 'result')
  assert.equal(parsed1.ok, true)
  assert.equal(parsed1.ready, false)
  assert.equal(parsed1.total_bytes, 0)
  assert.deepEqual(
    parsed1.components.map((c) => c.id),
    ['runtime', 'silero', 'zipformer', 'melo'],
  )
  for (const pkg of ['sherpa-onnx', 'onnxruntime', 'numpy', 'scipy']) {
    assert.ok(typeof parsed1.packages[pkg] === 'string' && /^\d+\.\d+/.test(parsed1.packages[pkg]))
  }

  // 2. Populate managed files + mock dist-info METADATA + staged temp dir -> check reads versions & bytes.
  const metaDir = join(dir, 'packages', 'sherpa_onnx-1.12.26.dist-info')
  mkdirSync(metaDir, { recursive: true })
  writeFileSync(join(metaDir, 'METADATA'), 'Metadata-Version: 2.1\nName: sherpa-onnx\nVersion: 1.12.26\n\n')
  mkdirSync(join(dir, 'models'), { recursive: true })
  writeFileSync(join(dir, 'models', 'silero_vad.onnx'), Buffer.alloc(4096, 1))
  writeFileSync(join(dir, 'ready'), '1')
  mkdirSync(join(dir, 'setup-stale'), { recursive: true })
  writeFileSync(join(dir, 'setup-stale', 'part.tmp'), 'stale')

  const check2 = spawnSync('python3', ['-IB', VOICE_SETUP_PY, '--check', '--root', dir], {
    encoding: 'utf8',
    timeout: 15000,
  })
  assert.equal(check2.status, 0)
  const parsed2 = JSON.parse(check2.stdout.trim())
  assert.equal(parsed2.installed_versions['sherpa-onnx'], '1.12.26')
  assert.ok(parsed2.total_bytes >= 4096)

  // 3. --uninstall removes managed runtime/models/ready/staging cleanly!
  const uninst = spawnSync('python3', ['-IB', VOICE_SETUP_PY, '--uninstall', '--root', dir], {
    encoding: 'utf8',
    timeout: 15000,
  })
  assert.equal(uninst.status, 0, uninst.stderr)
  const parsed3 = JSON.parse(uninst.stdout.trim())
  assert.equal(parsed3.ok, true)
  assert.equal(parsed3.uninstalled, true)
  assert.equal(parsed3.ready, false)
  assert.equal(parsed3.total_bytes, 0)
  assert.equal(existsSync(join(dir, 'ready')), false)
  assert.equal(existsSync(join(dir, 'packages')), false)
  assert.equal(existsSync(join(dir, 'models')), false)
  assert.equal(existsSync(join(dir, 'setup-stale')), false)

  // 4. Rejects symlink root safely.
  const linkDir = join(dir, 'symlink-root')
  symlinkSync(dir, linkDir)
  const bad = spawnSync('python3', ['-IB', VOICE_SETUP_PY, '--uninstall', '--root', linkDir], {
    encoding: 'utf8',
    timeout: 15000,
  })
  assert.equal(bad.status, 1)
  assert.equal(JSON.parse(bad.stdout.trim()).ok, false)
})

// ---------------------------------------------------------------------------
// 10. codex_webrtc.py CREATE_NO_WINDOW & py_compile
// ---------------------------------------------------------------------------

test('codex_webrtc.py passes py_compile and adds CREATE_NO_WINDOW only on win32', () => {
  const compile = spawnSync('python3', ['-m', 'py_compile', VOICE_SETUP_PY, CODEX_WEBRTC_PY], {
    encoding: 'utf8',
  })
  assert.equal(compile.status, 0, compile.stderr)
  const src = readFileSync(CODEX_WEBRTC_PY, 'utf8')
  assert.match(src, /import subprocess/)
  assert.match(src, /sys\.platform == "win32"/)
  assert.match(src, /getattr\(subprocess, "CREATE_NO_WINDOW", 0\)/)
})

// ---------------------------------------------------------------------------
// 11. Voice.tsx & Voice.css Mac 1.03 Contract & Copy Parity Checks
// ---------------------------------------------------------------------------

test('Voice.tsx exports required contract, Mac concise copy, AudioWorklet, 3-strand wave, and dual-engine prefs', () => {
  const tsx = readFileSync(join(WINDOWS_ROOT, 'src', 'Voice.tsx'), 'utf8')
  const css = readFileSync(join(WINDOWS_ROOT, 'src', 'Voice.css'), 'utf8')

  // Required exports for sibling tracks C & D
  for (const sym of [
    'export function VoicePreferences(',
    'export default function Voice(',
    'export function VoiceRibbonBar(',
    'export function VoiceLandingEmblem(',
    'export function useVoiceDock(',
    'export function setVoiceDock(',
  ]) {
    assert.ok(tsx.includes(sym), `Voice.tsx missing required export: ${sym}`)
  }

  // Exact Mac 1.03 listening copy (NEVER legacy verbose/wrong copy!)
  assert.ok(tsx.includes("t('聆听中', 'Listening')"))
  assert.ok(!tsx.includes('正在聆听'), 'Voice.tsx must NEVER contain 正在聆听')
  assert.ok(!tsx.includes('聆听中，可随时打断'), 'Voice.tsx must NEVER contain 聆听中，可随时打断')
  assert.ok(!tsx.includes('正在读取语音设置…'), 'VoicePreferences must NEVER show blank 正在读取语音设置… loading screen')

  // Modern AudioWorklet + graceful fallback + 3-strand aurora wave parameters
  assert.ok(tsx.includes('AudioWorkletProcessor'))
  assert.ok(tsx.includes('AudioWorkletNode'))
  assert.ok(tsx.includes('createAnalyser'))
  assert.ok(tsx.includes('0.0045'))
  assert.ok(tsx.includes('0.032'))
  assert.ok(tsx.includes('0.15'))

  // Dual-engine cards & follow_home & refresh voices & uninstall & cancel install
  assert.ok(tsx.includes('原生 Codex 语音'))
  assert.ok(tsx.includes('本地脉冲语音'))
  assert.ok(tsx.includes('follow_home'))
  assert.ok(tsx.includes('刷新音色'))
  assert.ok(tsx.includes('取消安装'))
  assert.ok(tsx.includes('卸载本地组件'))

  // 58px translucent glass ribbon CSS
  assert.match(css, /\.wv-ribbon\s*\{[^}]*height:\s*58px/s)
  assert.match(css, /backdrop-filter:\s*blur/)
})
