'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { readWorkLayout, saveWorkLayout } = require('../desktop/work-layout.cjs')
const { createAgents } = require('../desktop/agents.cjs')

const target = { host: 'work.invalid', user: 'first', port: 2200, cwd: '~/project', identityFile: '' }
function fixture(t, mock) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'work-recovery-'))
  let store, agents, chats
  const warnings = []
  const restart = () => {
    agents?.dispose?.()
    store?.close()
    store = createStore(root)
    const emit = (topic, p) => {
      if (topic === 'warning') warnings.push(p)
    }
    agents = mock || createAgents({ root, store, sandbox: true, emit })
    chats = createChats({ store, agents, connectors: {}, root, sandbox: true, emit })
  }
  restart()
  const set = (hosts, lang = 'zh') => store.put('settings', { hosts, lang })
  set([target])
  const card = chats.create({ work: true, host: target, title: 'Synthetic remote' })
  const queue = [{ id: 'queued', prompt: 'Waiting for manual review', attachments: [], at: Date.now() }]
  store.save({ ...card, draft: 'Unsent text', queue })
  saveWorkLayout(store, { tabs: [card.id], focus: card.id })
  t.after(async () => {
    agents.dispose?.()
    store.close()
    // Let the event loop handle child exit before Windows releases its cwd.
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 80 })
  })
  return {
    root,
    set,
    restart,
    card,
    warnings,
    get store() {
      return store
    },
    get chats() {
      return chats
    },
    get agents() {
      return agents
    },
  }
}
for (const field of ['host', 'user', 'port', 'cwd', 'identityFile', 'removed']) {
  test('restored remote Work preserves drafts and queued prompts after changing ' + field, async (t) => {
    const f = fixture(t)
    const replacement = {
      ...target,
      [field]: {
        host: 'other.invalid',
        user: 'second',
        port: 2201,
        cwd: '~/other',
        identityFile: path.join(f.root, 'different'),
      }[field],
    }
    f.set(field === 'removed' ? [] : [replacement])
    f.restart()
    const chatId = f.card.id
    const original = f.store.chat(chatId)
    assert.equal(readWorkLayout(f.store).focus, chatId)
    await assert.rejects(f.chats.handle('send', { chatId, prompt: original.draft }), /原.*SSH.*未发送/)
    assert.deepEqual(f.store.chat(chatId), original)
    f.set(field === 'removed' ? [] : [replacement], 'en')
    await assert.rejects(f.chats.handle('resumeQueue', { chatId, id: 'queued' }), /SSH.*not sent/i)
    assert.deepEqual(f.store.chat(chatId), original)
    assert.deepEqual(f.store.history(chatId), [])
    assert.equal(f.chats.running.size, 0)
  })
}
test('a restored matching host allows an explicit retry once, retaining the unsent draft', async (t) => {
  const runs = []
  const f = fixture(t, {
    run: async (o) => {
      runs.push(o)
      return { text: 'ok' }
    },
  })
  f.set([])
  f.restart()
  const chatId = f.card.id
  await assert.rejects(f.chats.handle('resumeQueue', { chatId, id: 'queued' }))
  const initial = f.store.chat(chatId)
  f.set([
    { ...target, user: 'second' },
    { ...target, port: '2200' },
  ])
  assert.equal(runs.length, 0)
  await f.chats.handle('resumeQueue', { chatId, id: 'queued' })
  await new Promise((resolve) => setImmediate(resolve))
  assert.equal(runs.length, 1)
  assert.deepEqual(runs[0].host, target)
  assert.equal(runs[0].prompt, initial.queue[0].prompt)
  assert.equal(f.store.chat(chatId).draft, initial.draft)
  assert.equal(f.store.chat(chatId).queue.length, 0)
  await assert.rejects(f.chats.handle('resumeQueue', { chatId, id: 'queued' }))
  assert.equal(runs.length, 1)
})
for (const requeue of [false, true])
  test('a withdrawn host keeps pending work until explicit retry, requeue=' + requeue, async (t) => {
    let finish
    const runs = []
    const f = fixture(t, {
      run: (o) => {
        runs.push(o)
        return runs.length === 1
          ? new Promise((r) => {
              finish = r
            })
          : Promise.resolve({ text: 'ok' })
      },
    })
    const chatId = f.card.id
    await f.chats.handle('dequeue', { chatId, id: 'queued' })
    const { runId } = await f.chats.handle('send', { chatId, prompt: 'First' })
    const queued = await f.chats.handle('queue', { chatId, prompt: 'Waiting', expectedRunId: runId })
    f.chats.edit(chatId, { draft: 'Another draft' })
    f.set([])
    if (requeue)
      await assert.rejects(
        f.chats.handle('queue', { chatId, prompt: 'Another draft', expectedRunId: runId }),
        /SSH/,
      )
    finish({ text: 'Complete' })
    await new Promise((resolve) => setImmediate(resolve))
    assert.equal(f.store.chat(chatId).draft, 'Another draft')
    assert.deepEqual(f.store.chat(chatId).queue, queued)
    assert.equal(f.store.history(chatId).length, 2)
    if (!requeue) assert.ok(f.warnings.some((message) => message.includes('SSH')))
    f.set([target])
    await f.chats.dispatch({ chatId, prompt: 'Separate manual prompt' })
    await new Promise((resolve) => setImmediate(resolve))
    assert.equal(runs.length, 2)
    assert.deepEqual(f.store.chat(chatId).queue, queued)
  })

test(
  'pending handoff approval cannot move to a replacement identity or disclose either local path',
  { timeout: 20000 },
  async (t) => {
    const f = fixture(t)
    const original = { ...target, identityFile: path.join(f.root, 'KEY_ONE') }
    const replacement = { ...target, identityFile: path.join(f.root, 'KEY_TWO') }
    f.set([original])
    const home = f.chats.create({ work: false, scope: 'none' })
    const invoke = f.chats.tools(home).onTool
    const server_id = (await invoke('work_targets')).servers[0].id
    const dispatch = { title: 'Synthetic task', prompt: 'Isolated payload', server_id }
    const run = f.agents.run
    let remoteRuns = 0
    f.agents.run = (o, publish) => {
      if (o.host) {
        remoteRuns++
        return Promise.resolve({ text: 'Blocked by test' })
      }
      return run(
        {
          ...o,
          script: [{ tool: 'work_dispatch', arguments: dispatch, expectFailure: true }, { text: 'Settled' }],
        },
        publish,
      )
    }
    const turn = f.chats.dispatch({ chatId: home.id, prompt: 'Request approval' })
    const until = Date.now() + 12000
    while (!f.chats.running.get(home.id)?.m.question) {
      if (!f.chats.running.has(home.id) || Date.now() > until) assert.fail('Approval missing')
      await new Promise((r) => setTimeout(r, 10))
    }
    const pending = f.chats.running.get(home.id).m
    f.set([replacement])
    const fresh = (await invoke('work_targets')).servers[0].id
    assert.doesNotMatch(
      JSON.stringify([pending.question, server_id, fresh]),
      /KEY_ONE|KEY_TWO|work-recovery-|identityFile/,
    )
    await f.chats.handle('answer', {
      chatId: home.id,
      id: pending.id,
      requestId: pending.question.requestId,
      accept: true,
    })
    await turn
    assert.notEqual(server_id, fresh)
    assert.equal(remoteRuns, 0)
    assert.equal(f.store.list().filter((r) => r.parent === home.id).length, 0)
    await assert.rejects(invoke('work_dispatch', dispatch))
    await assert.rejects(
      invoke('work_dispatch', {
        ...dispatch,
        server_id: JSON.stringify([target.host, target.user, target.port, target.cwd]),
      }),
    )
    const accepted = await invoke('work_dispatch', { ...dispatch, server_id: fresh })
    assert.deepEqual(f.store.chat(accepted.chatId).host, replacement)
    assert.equal(remoteRuns, 1)
  },
)
