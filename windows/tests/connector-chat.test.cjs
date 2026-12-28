'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { setImmediate: tick } = require('node:timers/promises')
const { createChats, createStore } = require('../desktop/chats.cjs')
const { createConnectors } = require('../desktop/connectors.cjs')

function fixture(t) {
  const parent = process.env.JARVIS_TEST_ROOT || (process.platform === 'win32' ? __dirname : os.tmpdir())
  fs.mkdirSync(parent, { recursive: true })
  const root = fs.mkdtempSync(path.join(parent, 'connector-chat-'))
  const calls = []
  const agents = {
    run: (options, event) =>
      new Promise((resolve, reject) => {
        calls.push({
          options,
          event,
          resolve: (text = 'done') =>
            resolve({ text, sessionId: 'session-test', usage: { totalTokens: 40 } }),
          reject,
        })
      }),
    cancel: (id) => {
      const item = calls.find((c) => c.options.id === id)
      if (item) {
        item.reject(Error('stop'))
        return true
      }
      return false
    },
  }
  const revoked = []
  const life = { tools: () => ({ dynamicTools: [] }), forgetActivity: (ids) => revoked.push(...ids) }
  const connectors = createConnectors({ sandbox: true, root, getSecret: () => null, setSecret() {} })
  let store = createStore(root)
  const build = () =>
    createChats({ root, store, agents, connectors, life, notify: () => {}, sandbox: true, emit() {} })
  let chats = build()
  const rpc = (m, p) => chats.handle(m, p)
  const read = (id) => store.chat(id)
  const restart = () => {
    store.close()
    store = createStore(root)
    chats = build()
  }
  t.after(() => {
    store.close()
    connectors.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  })
  return { rpc, read, restart, calls, revoked, connectors, root }
}
test('queue · FIFO, explicit removal, no premature send', async (t) => {
  const { rpc, read, calls } = fixture(t)
  const { chatId, runId } = await rpc('send', { prompt: 'first' })
  await rpc('queue', { chatId, expectedRunId: runId, prompt: 'second' })
  const waiting = await rpc('queue', { chatId, expectedRunId: runId, prompt: 'skip' })
  await rpc('queue', { chatId, expectedRunId: runId, prompt: 'third' })
  await rpc('dequeue', { chatId, id: waiting[1].id })
  assert.equal(calls.length, 1)
  calls[0].resolve()
  await tick()
  assert.equal(calls[1].options.prompt, 'second')
  calls[1].resolve()
  await tick()
  assert.equal(calls[2].options.prompt, 'third')
  calls[2].resolve()
  await tick()
  assert.equal(read(chatId).queue.length, 0)
  assert.equal((await rpc('history', { id: chatId })).length, 6)
})
test('queue · stop leaves attachments pending across application restart', async (t) => {
  const { rpc, read, calls, root, restart } = fixture(t)
  const file = path.join(root, 'fixture.txt')
  fs.writeFileSync(file, 'QA')
  const { chatId, runId } = await rpc('send', { prompt: 'wait' })
  const [queued] = await rpc('queue', { chatId, expectedRunId: runId, prompt: 'keep', attachments: [file] })
  await rpc('stop', { chatId, id: runId })
  await tick()
  assert.equal(calls.length, 1)
  restart()
  assert.deepEqual(read(chatId).queue[0].attachments, [file])
  await rpc('edit', { id: chatId, patch: { draft: 'pending draft' } })
  await rpc('resumeQueue', { chatId, id: queued.id })
  assert.equal(calls[1].options.prompt, 'keep')
  assert.deepEqual(calls[1].options.attachments, [file])
  assert.equal(read(chatId).draft, 'pending draft')
  calls[1].resolve()
  await tick()
  assert.equal(read(chatId).queue.length, 0)
})
test('queue · scoped settings remain locked after error until queued messages are cleared', async (t) => {
  const { rpc, calls } = fixture(t)
  const { chatId, runId } = await rpc('send', { prompt: 'wait' })
  const [queued] = await rpc('queue', { chatId, expectedRunId: runId, prompt: 'later' })
  calls[0].reject(Error('network'))
  await tick()
  assert.equal(calls.length, 1)
  await assert.rejects(rpc('edit', { id: chatId, patch: { scope: 'none' } }))
  await rpc('dequeue', { chatId, id: queued.id })
  await rpc('edit', { id: chatId, patch: { scope: 'none' } })
})
for (const patch of [
  { agent: 'claude' },
  { scope: 'none' },
  { access: 'workspace' },
  { model: 'custom' },
  { cwd: __dirname },
]) {
  test('privacy · changing ' + Object.keys(patch)[0] + ' drops previous session and context', async (t) => {
    const { rpc, calls, read } = fixture(t)
    const { chatId } = await rpc('send', { prompt: 'sensitive history' })
    calls[0].resolve('sensitive reply')
    await tick()
    assert.ok(read(chatId).sessionId)
    await rpc('edit', { id: chatId, patch })
    await rpc('send', { chatId, prompt: 'second public turn' })
    assert.equal(calls[1].options.sessionId, undefined)
    assert.deepEqual(calls[1].options.history, [])
    calls[1].resolve()
    await tick()
  })
}
test('privacy · mobile and scheduled requests never inherit a native session or local memory tools', async (t) => {
  const { rpc, calls } = fixture(t)
  const { chatId } = await rpc('send', { prompt: 'sensitive history' })
  calls[0].resolve()
  await tick()
  for (const option of [{ mobile: true }, { scheduleId: 'timer' }]) {
    await rpc('send', { chatId, prompt: 'isolated', ...option })
    const current = calls.at(-1)
    assert.equal(current.options.isolate, true)
    assert.equal(current.options.sessionId, undefined)
    assert.deepEqual(current.options.dynamicTools, [])
    assert.deepEqual(current.options.history, [])
    current.resolve()
    await tick()
  }
})
test('privacy · conversation removal revokes only corresponding connector records', async (t) => {
  const { rpc, calls, connectors, revoked } = fixture(t)
  const first = await rpc('send', { prompt: 'withdrawal' })
  calls[0].resolve('will disappear')
  await tick()
  const second = await rpc('send', { prompt: 'retained' })
  calls[1].resolve('kept')
  await tick()
  assert.equal((await connectors.handle('records')).total, 4)
  await rpc('remove', { id: first.chatId })
  assert.equal(revoked.length, 2)
  assert.equal((await connectors.handle('records')).total, 2)
  assert.equal((await connectors.handle('records', { query: 'withdrawal' })).total, 0)
  assert.equal((await rpc('history', { id: second.chatId })).length, 2)
})
test('chat · reply usage and grouped progress survive restart', async (t) => {
  const { rpc, calls, restart } = fixture(t)
  const { chatId } = await rpc('send', { prompt: 'hello' })
  const turn = calls[0]
  turn.event({ type: 'progress', text: 'Summary 1' })
  turn.event({ type: 'tool', name: 'read', id: 'a', status: 'running' })
  turn.event({ type: 'tool', name: 'read', id: 'a', status: 'completed' })
  turn.event({ type: 'progress', text: 'Summary 2' })
  turn.resolve('complete')
  await tick()
  restart()
  const m = (await rpc('history', { id: chatId })).at(-1)
  assert.equal(m.usage.totalTokens, 40)
  assert.equal(m.content, 'complete')
  assert.deepEqual(
    m.progress.map((x) => x.type),
    ['progress', 'tool', 'progress'],
  )
})
test('archive pauses automatic dequeue until restored and explicitly resumed', async (t) => {
  const { rpc, calls, read } = fixture(t)
  const { chatId, runId } = await rpc('send', { prompt: 'active' })
  const [item] = await rpc('queue', { chatId, expectedRunId: runId, prompt: 'pending' })
  await rpc('edit', { id: chatId, patch: { archived: true } })
  calls[0].resolve()
  await tick()
  assert.equal(read(chatId).archived, true)
  assert.equal(read(chatId).queue[0].id, item.id)
  assert.equal(calls.length, 1)
  await assert.rejects(rpc('resumeQueue', { chatId, id: item.id }))
  await rpc('edit', { id: chatId, patch: { archived: false } })
  await tick()
  assert.equal(calls.length, 1)
  await rpc('resumeQueue', { chatId, id: item.id })
  assert.equal(calls.length, 2)
  assert.equal(calls[1].options.prompt, 'pending')
  calls[1].resolve()
  await tick()
})
