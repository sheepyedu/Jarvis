'use strict'
// Real NDJSON adapters and two disposable SQLite stores. The CLI child is always
// the synthetic fixture. No account, installed client, network or SSH required.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { randomUUID } = require('node:crypto')
const { createAgents } = require('../desktop/agents.cjs')
const { createChats, createStore } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { failure } = require('../desktop/life-store.cjs')
const { setTimeout: delay } = require('node:timers/promises')
async function until(predicate) {
  const end = Date.now() + 10000
  while (!(await predicate())) {
    if (Date.now() > end) assert.fail('No state transition')
    await delay(12)
  }
}
function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'audit-recovery-'))
  const h = { scripts: new Map(), runs: [], notes: [], now: Date.now() }
  const open = () => {
    h.store = createStore(root)
    h.core = createAgents({ root, store: h.store, sandbox: true })
    const agents = {
      ...h.core,
      run(o, event) {
        h.runs.push(o)
        return h.core.run({ ...o, ...h.scripts.get(o.prompt), ...h.override?.(o) }, event)
      },
    }
    const deps = {
      root,
      sandbox: true,
      agents,
      store: h.store,
      emit() {},
      notify(n) {
        h.notes.push(n)
      },
      now: () => h.now,
    }
    h.life = createLife({
      ...deps,
      autoTick: false,
      dispatch: (p) => h.chats.dispatch(p),
      scheduleBinding: (k) => h.chats.scheduleBinding(k),
    })
    h.chats = createChats({ ...deps, connectors: {}, life: h.life })
  }
  function close() {
    h.life.dispose()
    h.core.dispose()
    h.store.close()
  }
  h.reopen = () => {
    assert.equal(h.chats.running.size, 0)
    close()
    open()
  }
  h.rpc = (method, p) => h.life.handle(method, p)
  open()
  t.after(async () => {
    for (const r of h.chats.running.values()) h.core.cancel(r.m.id)
    await until(() => !h.chats.running.size)
    close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 15, retryDelay: 100 })
  })
  return h
}
const runOptions = { timeout: 20000 }
const writable = { name: 'write', inputSchema: { type: 'object' } }
test(
  'Codex waits for the new turn ack before handling same-thread tools and completions',
  runOptions,
  async (t) => {
    const h = fixture(t)
    for (const fault of ['lateEvent', 'earlyStart']) {
      let writes = 0
      const r = await h.core.run({
        agent: 'codex',
        id: randomUUID(),
        prompt: 'new',
        fault,
        dynamicTools: [writable],
        onTool: () => {
          writes++
          return true
        },
        script: [{ tool: 'write' }, 'current'],
      })
      assert.equal(r.text, 'current')
      assert.equal(writes, 1)
    }
  },
)
test('Codex rejects an unconfirmed turn without waiting indefinitely', runOptions, async (t) => {
  const h = fixture(t)
  const id = randomUUID()
  const fallback = setTimeout(() => h.core.cancel(id), 2000)
  try {
    await assert.rejects(h.core.run({ agent: 'codex', id, prompt: 'check', fault: 'noTurn' }), /未确认/)
  } finally {
    clearTimeout(fallback)
  }
})
for (const agent of ['codex', 'claude', 'dsh', 'antigravity']) {
  test(
    agent +
      ' remembers native scope through first-turn disconnect and restart, keeps partial and pending messages',
    runOptions,
    async (t) => {
      const h = fixture(t)
      const chatId = h.chats.create({ agent, work: true }).id
      h.scripts.set('run', { script: ['partial', { wait: 45 }, { disconnect: true }] })
      const p = h.chats.dispatch({ chatId, prompt: 'run' })
      await h.chats.handle('queue', {
        chatId,
        expectedRunId: h.chats.running.get(chatId).m.id,
        prompt: 'queued',
      })
      await assert.rejects(p, /网络/)
      const first = h.store.chat(chatId),
        messages = h.store.history(chatId)
      assert.ok(first.sessionId)
      assert.equal(h.runs.length, 1)
      assert.equal(messages[1].content, 'partial')
      assert.equal(messages[1].running, false)
      assert.match(messages[1].error, /网络/)
      assert.equal(first.queue[0].prompt, 'queued')
      h.reopen()
      assert.equal(h.runs.length, 1)
      await h.chats.handle('resumeQueue', { chatId, id: first.queue[0].id })
      await until(() => !h.chats.running.has(chatId))
      assert.equal(h.runs.length, 2)
      assert.equal(h.runs[1].sessionId, first.sessionId)
      assert.equal(h.store.chat(chatId).sessionId, first.sessionId)
      assert.deepEqual(h.store.chat(chatId).queue, [])
      assert.equal(h.store.history(chatId).length, 4)
    },
  )
}
test(
  'Isolated mobile and ordinary scheduled errors never bind the ephemeral thread to Home',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create().id
    await h.chats.dispatch({ chatId, prompt: 'desktop' })
    const prior = h.store.chat(chatId).sessionId
    for (const option of [{ mobile: true }, { scheduleId: 'task' }]) {
      await assert.rejects(h.chats.dispatch({ chatId, prompt: '模拟错误', ...option }), /额度/)
      assert.equal(h.store.chat(chatId).sessionId, prior)
      assert.equal(h.runs.at(-1).sessionId, undefined)
    }
  },
)
test(
  'Retry notices stay separate from a partial answer, with exactly one dispatch and no private text',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create().id
    h.scripts.set('run', {
      script: [
        'before',
        { retry: 'rateLimitExceeded PRIVATE' },
        ' after',
        { error: 'usageLimitExceeded PRIVATE' },
      ],
    })
    await assert.rejects(h.chats.dispatch({ chatId, prompt: 'run' }), /额度/)
    const m = h.store.history(chatId).at(-1)
    assert.equal(h.runs.length, 1)
    assert.equal(m.content, 'before after')
    assert.equal(m.progress.filter((e) => e.type === 'retry' && e.code === 'provider_busy').length, 1)
    assert.doesNotMatch(JSON.stringify(m), /PRIVATE/)
  },
)
test(
  'A re-delivered dispatch on a resumed Home thread does not create a second Work child',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create().id
    const cmd = {
      tool: 'work_dispatch',
      callId: 'dispatch_1',
      arguments: { prompt: 'child', title: 'Reviewer' },
    }
    h.scripts.set('dispatch', { script: [cmd, { disconnect: true }] })
    h.scripts.set('continue', { script: [{ ...cmd, expectFailure: true }, 'reviewed'] })
    await assert.rejects(h.chats.dispatch({ chatId, prompt: 'dispatch' }))
    await until(() => !h.chats.running.size)
    h.reopen()
    await h.chats.dispatch({ chatId, prompt: 'continue' })
    assert.equal(h.store.list().filter((c) => c.parent === chatId).length, 1)
    assert.equal(h.runs.filter((r) => r.prompt === 'child').length, 1)
    const [child] = h.store.list().filter((c) => c.parent === chatId)
    const receipt = await h.chats.tools(h.store.chat(chatId)).onTool('work_result', { id: child.id })
    assert.equal(receipt.status, 'complete')
    assert.match(receipt.latest, /child/)
  },
)
test(
  'Confirmed steer survives restart without moving the pending assistant away from the last row',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create({ work: true }).id
    const p = h.chats.dispatch({ chatId, prompt: '模拟慢速' })
    await until(() => h.chats.running.get(chatId)?.m.progress.length)
    const id = h.chats.running.get(chatId).m.id
    assert.ok(await h.chats.handle('steer', { chatId, id, text: '补充 ①' }))
    await p
    h.reopen()
    const history = h.store.history(chatId)
    assert.equal(history.length, 2)
    assert.deepEqual(
      history[1].progress.filter((e) => e.type === 'steer').map((e) => e.userText),
      ['补充 ①'],
    )
    assert.equal(history[1].id, id)
  },
)
for (const [raw, code] of [
  ['usageLimitExceeded', 'quota_exhausted'],
  ['rateLimitExceeded', 'provider_busy'],
  ['high demand', 'provider_busy'],
  ['service unavailable (HTTP 503)', 'provider_busy'],
  ['stream disconnected', 'provider_offline'],
  ['error sending request', 'provider_offline'],
  ['timed out', 'provider_offline'],
  ['401 unauthorized', 'authorization'],
]) {
  test('Codex through Life preserves sanitized diagnostic ' + raw, runOptions, async (t) => {
    const h = fixture(t)
    await assert.rejects(
      h.core.run({ id: randomUUID(), agent: 'codex', prompt: 'x', script: [{ error: raw + ' PRIVATE' }] }),
      (e) => {
        assert.doesNotMatch(e.message, /PRIVATE/)
        assert.equal(failure(e), code)
        return true
      },
    )
  })
}
test(
  'Four real fixture outages during Dreaming do not exhaust validation attempts. Resume once after reboot',
  runOptions,
  async (t) => {
    const h = fixture(t)
    let attempts = 0
    h.override = () => (++attempts <= 4 ? { script: [{ error: 'stream disconnected PRIVATE' }] } : {})
    await h.rpc('event.ingest', {
      items: [{ id: '1', source: 'jarvis', title: 'Test', body: 'Test evidence', at: h.now - 1000 }],
    })
    await assert.rejects(
      h.rpc('dream.first', { confirm: true, sources: ['jarvis'], wait: true }),
      /provider_offline/,
    )
    for (let i = 1; i <= 4; i++) {
      const state = await h.rpc('dream.state')
      assert.equal(state.retry.count, i)
      assert.equal(state.retry.next, h.now + 60000 * 2 ** (i - 1))
      h.reopen()
      await h.life.tick()
      assert.equal(attempts, i)
      h.now = state.retry.next
      await h.life.tick()
      await until(async () => !(await h.rpc('dream.state')).running)
    }
    assert.equal((await h.rpc('dream.state')).retry, null)
    assert.equal((await h.rpc('dream.runs')).length, 1)
    assert.equal((await h.rpc('memory.list', { scope: 'all' })).total, 1)
    assert.equal(attempts, 6)
    assert.doesNotMatch(JSON.stringify(await h.rpc('dream.attempts')), /PRIVATE/)
  },
)
test(
  'A failed unbound schedule keeps its first chat and failure receipt on explicit retry',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const job = await h.rpc('schedule.save', { minutes: 1, prompt: 'job' })
    h.scripts.set('job', { script: ['half', { disconnect: true }] })
    h.now += 61000
    await h.life.tick()
    await until(async () => !(await h.rpc('schedule.list')).items[0].running)
    const [after] = (await h.rpc('schedule.list')).items
    assert.equal(after.error, 'provider_offline')
    assert.equal(after.chatId, h.runs[0].chatId)
    h.reopen()
    await h.life.tick()
    assert.equal(h.runs.length, 1)
    h.scripts.clear()
    await h.rpc('schedule.run', { id: job.id })
    assert.equal(h.runs[1].chatId, after.chatId)
    assert.equal(h.store.list().length, 1)
    assert.equal((await h.rpc('schedule.history', { id: job.id })).length, 2)
    assert.equal(h.store.history(after.chatId).length, 4)
  },
)
test(
  'Interrupted first schedule links to the chat and has exactly one failed occurrence after two reopens',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const job = await h.rpc('schedule.save', { minutes: 1, prompt: 'interrupted job', frequency: 'hourly' })
    h.scripts.set('interrupted job', { script: [{ progress: 'work begun' }, { wait: 6000 }] })
    h.now += 61000
    await h.life.tick()
    await until(() => h.chats.running.values().next().value?.m.progress.length)
    const chatId = h.runs[0].chatId
    h.life.dispose()
    h.core.dispose()
    await until(() => !h.chats.running.size)
    h.reopen()
    h.reopen()
    const row = (await h.rpc('schedule.list')).items[0]
    assert.equal(row.error, 'interrupted')
    assert.equal(row.enabled, false)
    assert.equal(row.chatId, chatId)
    const history = await h.rpc('schedule.history', { id: job.id })
    assert.equal(history.length, 1)
    assert.equal(history[0].chatId, chatId)
    assert.equal(history[0].error, 'interrupted')
    h.now += 7200000
    await h.life.tick()
    assert.equal(h.runs.length, 1)
  },
)
test(
  'Retrying an identical parent dispatch with a regenerated call id reuses the receipt, distinct children still launch',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create().id
    const task = { tool: 'work_dispatch', arguments: { prompt: 'first', title: 'worker' } }
    h.scripts.set('run', {
      script: [
        task,
        { retry: 'stream disconnected' },
        task,
        { ...task, arguments: { ...task.arguments, prompt: 'second' } },
        'ok',
      ],
    })
    await h.chats.dispatch({ chatId, prompt: 'run' })
    await until(() => !h.chats.running.size)
    assert.deepEqual(
      h.runs.filter((o) => o.work).map((o) => o.prompt),
      ['first', 'second'],
    )
    h.scripts.set('again', { script: [task, 'ok'] })
    await h.chats.dispatch({ chatId, prompt: 'again' })
    await until(() => !h.chats.running.size)
    assert.deepEqual(
      h.runs.filter((o) => o.work).map((o) => o.prompt),
      ['first', 'second', 'first'],
    )
  },
)
test('Declined steering leaves no accepted steer in history', runOptions, async (t) => {
  const h = fixture(t)
  const chatId = h.chats.create().id
  h.scripts.set('run', { script: [{ progress: 'ready' }, { wait: 300 }, 'ok'], steerAccept: false })
  const p = h.chats.dispatch({ chatId, prompt: 'run' })
  await until(() => h.chats.running.get(chatId)?.m.progress.length)
  const id = h.chats.running.get(chatId).m.id
  assert.equal(await h.chats.handle('steer', { chatId, id, text: 'declined' }), false)
  await p
  assert.equal(
    h.store
      .history(chatId)
      .at(-1)
      .progress.some((e) => e.type === 'steer'),
    false,
  )
})
test(
  'A lost renderer notification does not turn a completed task into a failed one or block the queue',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chats = createChats({
      store: h.store,
      life: h.life,
      agents: h.core,
      connectors: {},
      emit() {},
      notify() {
        throw Error('no renderer')
      },
    })
    const chatId = chats.create().id
    const reply = await chats.dispatch({ chatId, prompt: 'reply' })
    assert.match(reply.text, /reply/)
    assert.ok(!h.store.history(chatId).at(-1).error)
    assert.equal(chats.running.size, 0)
  },
)
test(
  'Lost renderer events never leave a durable running message with no agent process',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create().id
    const chats = createChats({
      store: h.store,
      life: h.life,
      agents: h.core,
      connectors: {},
      emit() {
        throw Error('renderer gone')
      },
      notify() {},
    })
    const reply = await chats.dispatch({ chatId, prompt: 'reply' })
    assert.match(reply.text, /reply/)
    assert.equal(h.store.history(chatId).at(-1).running, false)
    assert.equal(chats.running.size, 0)
  },
)
test('Local PTY startup observer failure frees its id and disposes handles before reconnect', async () => {
  const { createTerminals } = require('../desktop/terminal.cjs')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'term-recover-'))
  let disposed = 0,
    killed = 0,
    fail = true
  const ptyModule = {
    spawn() {
      return {
        onData() {
          return {
            dispose() {
              disposed++
            },
          }
        },
        onExit() {
          if (fail) throw Error('pty startup interrupted')
          return {
            dispose() {
              disposed++
            },
          }
        },
        kill() {
          killed++
        },
      }
    },
  }
  const terminal = createTerminals({ root, emit() {}, sandbox: true, ptyModule })
  try {
    const id = 'terminal1'
    assert.throws(() => terminal.handle('terminalStart', { id }), /interrupted/)
    assert.equal(disposed, 1)
    assert.equal(killed, 1)
    fail = false
    assert.equal(terminal.handle('terminalStart', { id }).id, id)
    assert.equal(terminal.handle('terminalStop', { id }), true)
    assert.equal(disposed, 3)
    assert.equal(killed, 2)
  } finally {
    terminal.dispose()
    fs.rmSync(root, { recursive: true, force: true })
  }
})
for (const agent of ['codex', 'dsh', 'antigravity'])
  test(agent + ' ignores stale resolution of the current question', runOptions, async (t) => {
    const h = fixture(t)
    const id = randomUUID(),
      events = []
    const result = h.core.run({ id, agent, fault: 'staleCancellation', prompt: '模拟提问' }, (e) =>
      events.push(e),
    )
    result.catch(() => {})
    await until(() => events.some((e) => e.type === 'question'))
    await delay(40)
    const q = events.find((e) => e.type === 'question')
    assert.ok(!events.some((e) => e.type === 'questionClosed'))
    assert.equal(
      await h.core.handle('answer', { id, requestId: q.requestId, answers: { [q.questions[0].id]: '继续' } }),
      true,
    )
    assert.match((await result).text, /继续/)
  })
test(
  'A late steering ack cannot revive a deleted conversation or emit stale output',
  runOptions,
  async (t) => {
    const h = fixture(t)
    let ack, resolve
    const events = []
    const agents = {
      run: () => new Promise((r) => (resolve = r)),
      handle: () => new Promise((r) => (ack = r)),
    }
    const chats = createChats({
      agents,
      store: h.store,
      life: h.life,
      connectors: {},
      emit: (topic, p) => events.push(topic),
    })
    const chatId = chats.create().id
    const p = chats.dispatch({ chatId, prompt: 'run' })
    const id = chats.running.get(chatId).m.id
    const control = chats.handle('steer', { chatId, id, text: 'accepted' })
    resolve({ text: 'done' })
    await p
    await chats.handle('remove', { id: chatId })
    const before = events.length
    ack(true)
    await control
    assert.equal(h.store.list().length, 0)
    assert.equal(events.length, before)
  },
)
test(
  'Private stdio MCP refuses a repeated RPC identifier without executing the write twice',
  runOptions,
  async (t) => {
    const { createToolBridge } = require('../desktop/agents-mcp.cjs')
    const { agentEnvironment } = require('../desktop/agents-platform.cjs')
    const { spawn } = require('node:child_process')
    const { once } = require('node:events')
    const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'tool-recovery-'))
    const effects = []
    const bridge = await createToolBridge({
      tools: [writable],
      call: async (name, args) => {
        effects.push(args.text)
        return { success: true, text: 'ok' }
      },
    })
    const cmd = bridge.claude.mcpServers.jarvis
    const child = spawn(cmd.command, cmd.args, {
      cwd: root,
      env: { ...agentEnvironment('claude', true, root), ...cmd.env },
      stdio: ['pipe', 'pipe', 'ignore'],
    })
    t.after(async () => {
      bridge.close()
      if (child.exitCode === null) child.kill()
      await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10 })
    })
    const done = once(child, 'close')
    let raw = ''
    child.stdout.setEncoding('utf8')
    child.stdout.on('data', (part) => (raw += part))
    for (const [id, text] of [
      [7, 'first'],
      [7, 'first'],
      [7, 'changed'],
      [8, 'second'],
    ])
      child.stdin.write(
        JSON.stringify({ id, method: 'tools/call', params: { name: 'write', arguments: { text } } }) + '\n',
      )
    child.stdin.end()
    assert.equal((await done)[0], 0)
    assert.deepEqual(effects, ['first', 'second'])
    assert.deepEqual(
      raw
        .trim()
        .split('\n')
        .map((row) => !!JSON.parse(row).error),
      [false, true, true, false],
    )
  },
)
test(
  'A transient SQLite error during a streaming flush stops the turn and preserves the queue',
  runOptions,
  async (t) => {
    const h = fixture(t)
    const chatId = h.chats.create().id
    h.scripts.set('fragile', { script: ['partial', { wait: 350 }, 'finished'] })
    const original = h.store.message
    let injected = false
    h.store.message = (m) => {
      if (!injected && m.running && m.content === 'partial') {
        injected = true
        throw Error('SYNTHETIC_DISK_FAILURE')
      }
      return original(m)
    }
    const p = h.chats.dispatch({ chatId, prompt: 'fragile' })
    await h.chats.handle('queue', { chatId, expectedRunId: h.chats.running.get(chatId).m.id, prompt: 'wait' })
    await assert.rejects(p, { code: 'storage_error' })
    assert.equal(injected, true)
    assert.equal(h.runs.length, 1)
    assert.equal(h.chats.running.size, 0)
    assert.equal(h.store.chat(chatId).queue[0].prompt, 'wait')
    const row = h.store.history(chatId).at(-1)
    assert.equal(row.running, false)
    assert.equal(row.content, 'partial')
    assert.doesNotMatch(row.error, /SYNTHETIC_DISK_FAILURE/)
  },
)
test('Queue must still refer to the active turn when it reaches the host', runOptions, async (t) => {
  const h = fixture(t)
  const chatId = h.chats.create().id
  const send = () => h.chats.handle('send', { chatId, prompt: '模拟提问' })
  const queue = (expectedRunId) => h.chats.handle('queue', { chatId, expectedRunId, prompt: 'do not replay' })
  const { runId } = await send()
  await until(() => h.chats.running.get(chatId)?.m.question)
  h.chats.edit(chatId, { draft: 'preserve this text' })
  await h.chats.handle('stop', { chatId, id: runId })
  await until(() => !h.chats.running.size)
  await assert.rejects(queue(runId), /排队/)
  await assert.rejects(queue(), /排队/)
  assert.equal(h.store.chat(chatId).draft, 'preserve this text')
  assert.equal(h.runs.length, 1)
  const next = await send()
  await until(() => h.chats.running.get(chatId)?.m.question)
  await assert.rejects(queue(runId), /排队/)
  await assert.rejects(queue(''), /排队/)
  await assert.rejects(queue(), /排队/)
  const [pending] = await queue(next.runId)
  assert.equal(pending.prompt, 'do not replay')
  await h.chats.handle('stop', { chatId, id: next.runId })
  await until(() => !h.chats.running.size)
  assert.equal(h.runs.length, 2)
  assert.equal(h.store.chat(chatId).queue.length, 1)
})
test(
  'Only an explicitly web-enabled isolated timer may use web search, never an attached to-do or a phone turn',
  runOptions,
  async (t) => {
    const { isolatedCommand } = require('../desktop/agents-isolated.cjs')
    const h = fixture(t)
    const chatId = h.chats.create().id
    const live = (o) => isolatedCommand(o).args.includes('web_search="live"')
    await h.rpc('todo.save', { text: 'task marker' })
    for (const setting of [{}, { web: true }, { web: true, todos: true }]) {
      const job = await h.rpc('schedule.save', { chatId, minutes: 5, prompt: 'schedule', ...setting })
      await h.rpc('schedule.run', { id: job.id })
      const req = h.runs.at(-1)
      assert.equal(req.isolate, true)
      assert.equal(live(req), !!setting.web && !setting.todos)
      assert.equal(req.prompt.includes('task marker'), !!setting.todos)
      assert.deepEqual(req.history, [])
      assert.deepEqual(req.dynamicTools, [])
      assert.equal(req.access, 'read')
    }
    await h.chats.dispatch({ chatId, mobile: true, web: true, prompt: 'mobile' })
    assert.equal(live(h.runs.at(-1)), false)
    assert.equal(live({ isolate: true, web: true }), false)
    assert.equal(live({ isolate: true, web: true, scheduleId: 'task', dynamicTools: [writable] }), false)
  },
)
test('A proposal cannot opt in to web access on behalf of the user', runOptions, async (t) => {
  const h = fixture(t)
  h.override = () => ({
    script: [
      { tool: 'schedule_propose', arguments: { prompt: 'suggestion', minutes: 5, web: true } },
      'draft',
    ],
  })
  const turn = await h.rpc('chat.send', { page: 'todos', text: 'suggest a reminder' })
  const row = async () => (await h.rpc('chat.list', { page: 'todos' })).find((r) => r.id === turn.id)
  await until(async () => !(await row()).running)
  assert.equal((await row()).proposal.web, false)
  assert.equal((await h.rpc('schedule.list')).items.length, 0)
})
