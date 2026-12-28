'use strict'
// Offline. Exercise the production SQLite adapter and real IPC protocol against
// disposable Codex and DSH clients. No account, existing DB, or network access.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { createAgents } = require('../desktop/agents.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const timeout = { timeout: 15000 }
function harness(t, agent = 'codex', work = true) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'goal-'))
  let store = createStore(root)
  const core = createAgents({ root, sandbox: true, store })
  const runs = []
  const agents = {
    ...core,
    run(options, event) {
      runs.push(options)
      return core.run({ ...options, fault: source.fault }, event)
    },
  }
  const open = () =>
    createChats({
      store,
      agents,
      connectors: {},
      life: { tools: () => ({ dynamicTools: [] }) },
      sandbox: true,
      root,
      notify() {},
      emit() {},
    })
  let app = open()
  const c = app.create({ agent, work }),
    chatId = c.id
  const source = {
    runs,
    fault: undefined,
    chatId,
    message: (prompt) => app.dispatch({chatId,prompt}),
    goal: (prompt) => app.dispatch({ chatId, prompt, goal: prompt }),
    read: () => store.chat(chatId),
    messages: () => store.history(chatId),
    clear: () => app.handle('goal', { chatId, status: 'cleared' }),
    action: (method, p = {}) => app.handle(method, { id: app.running.get(chatId)?.m.id, chatId, ...p }),
    apply: (patch) => app.handle('edit', { id: chatId, patch }),
    update: (patch) => store.save({ ...store.chat(chatId), ...patch }),
    restart() {
      store.close()
      store = createStore(root)
      app = open()
    },
  }
  t.after(async () => {
    core.dispose()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 15, retryDelay: 100 })
  })
  return source
}
async function wait(fn) {
  const until = Date.now() + 6000
  while (!fn()) {
    if (Date.now() >= until) throw Error('No native goal acknowledgment')
    await new Promise((r) => setTimeout(r, 15))
  }
}
for (const provider of ['codex', 'dsh']) {
  test(provider + ' · cancel stops UI activity, persisted goal and message', timeout, async (t) => {
    const h = harness(t, provider)
    const p = h.goal('模拟慢速').then(
      () => null,
      (e) => e,
    )
    await wait(() => h.read().goal?.type === 'goal')
    assert.equal(await h.action('stop'), true)
    assert.ok(await p)
    assert.equal(h.read().goal.status, 'blocked')
    assert.equal(h.read().goal.interrupted, true)
    assert.equal(h.messages().at(-1).goal.status, 'blocked')
    assert.equal(await h.clear(), true)
    assert.equal(h.read().goal, null)
  })
  test(provider + ' · explicit pause stays paused', timeout, async (t) => {
    const h = harness(t, provider)
    const p = h.goal('模拟慢速')
    await wait(() => h.read().goal?.type === 'goal')
    assert.equal(await h.action('goal', { status: 'paused' }), true)
    await p
    assert.equal(h.read().goal.status, 'paused')
    assert.equal(await h.clear(), true)
  })
  test(provider + ' · failed goal cannot masquerade as active', timeout, async (t) => {
    const h = harness(t, provider)
    await assert.rejects(h.goal('模拟错误'))
    assert.equal(h.read().goal.status, 'blocked')
    assert.equal(h.messages().at(-1).running, false)
    await assert.rejects(h.goal('another objective'))
    assert.equal(h.runs.length, 1)
  })
  for (const work of [true, false])
    test(
      provider + ' · ' + (work ? 'Work' : 'Home') + ' clears completed goal, no new message',
      timeout,
      async (t) => {
        const h = harness(t, provider, work)
        await h.goal('First')
        const prior = h.read()
        assert.equal(prior.goal.status, 'complete')
        await assert.rejects(h.apply({ goal: null }))
        assert.equal(await h.clear(), true)
        assert.equal(h.read().goal, null)
        assert.equal(h.messages().length, 2)
        assert.equal(h.runs.length, provider === 'dsh' ? 1 : 2)
        if (provider === 'codex') {
          assert.equal(h.runs[1].sessionId, prior.sessionId)
          assert.equal(h.runs[1].goalAction, 'clear')
        }
      },
    )
}
for (const fault of ['otherGoal', 'unconfirmedGoal', 'invalidGoal', 'incorrectAck'])
  test('Codex · preserve local goal if ' + fault, timeout, async (t) => {
    const h = harness(t)
    await h.goal('First')
    h.fault = fault
    await assert.rejects(h.clear())
    assert.equal(h.read().goal.status, 'complete')
    h.fault = undefined
    assert.ok(await h.clear())
  })
test('Codex · verified missing goal is idempotent', timeout, async (t) => {
  const h = harness(t)
  await h.goal('First')
  h.fault = 'missingGoal'
  assert.ok(await h.clear())
  assert.equal(h.read().goal, null)
})
test('Codex · idle clear rejects concurrent duplicate and new turn', timeout, async (t) => {
  const h = harness(t)
  await h.goal('First')
  const pending = h.clear()
  await assert.rejects(h.clear())
  await assert.rejects(h.goal('Second'))
  assert.ok(await pending)
})
test('Codex · resume an interrupted native goal with identical context', timeout, async (t) => {
  const h = harness(t)
  await h.goal('original')
  const c = h.read()
  h.update({ goal: { ...c.goal, status: 'active' } })
  h.restart()
  assert.equal(h.read().goal.status, 'blocked')
  await h.goal('original')
  assert.equal(h.runs[1].goalAction, 'resume')
  assert.equal(h.runs[1].sessionId, c.sessionId)
  assert.equal(h.read().goal.status, 'complete')
})
test('Codex · do not contact a different native thread', timeout, async (t) => {
  const h = harness(t)
  await h.goal('First')
  h.update({ sessionId: 'another' })
  await assert.rejects(h.clear())
  assert.equal(h.runs.length, 1)
  assert.equal(h.read().goal.status, 'complete')
})

for(const work of [false,true]){
  test('Read a client-created Goal from the active persistent thread · work='+work,timeout,async t=>{
    const h=harness(t,'codex',work)
    h.fault='nativeGoal'
    await h.message('Please create a goal')
    assert.equal(h.read().goal.objective,'Verify result')
    assert.equal(h.read().goal.usage,12)
    assert.equal(h.read().goal.status,'complete')
    assert.equal(h.read().goal.threadId,h.read().sessionId)
    assert.equal(h.messages().at(-1).goal.localOnly,false)
  })
  test('Ignore a Goal belonging to another thread · work='+work,timeout,async t=>{
    const h=harness(t,'codex',work)
    h.fault='foreignGoal'
    await h.message('Continue')
    assert(!h.read().goal)
  })
}
