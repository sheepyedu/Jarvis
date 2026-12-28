'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs'),
  os = require('node:os'),
  path = require('node:path')
const { createChats, createStore } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'guard-'))
  const runs = [],
    store = createStore(root),
    logs = []
  let now = Date.now()
  const deps = {
    store,
    root,
    emit() {},
    notify: (n) => logs.push(n),
    agents: {
      async run(p) {
        runs.push(p)
        return { text: 'OK' }
      },
    },
    connectors: {},
    sandbox: true,
  }
  const life = createLife({
    ...deps,
    dispatch: (o) => chats.dispatch(o),
    scheduleBinding: (k) => chats.scheduleBinding(k),
    now: () => now,
  })
  const chats = createChats({ ...deps, life })
  const host = { host: 'test.invalid', user: 'unit', cwd: '/qa', identityFile: '', port: 2222 }
  store.put('settings', { hosts: [host] })
  const c = chats.create({ work: true, host, scope: 'none' })
  const save = () =>
    life.handle('schedule.save', {
      minutes: 1,
      frequency: 'daily',
      bind: chats.scheduleBinding(c.id),
      chatId: c.id,
      prompt: 'Check',
    })
  t.after(async () => {
    life.dispose()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10 })
  })
  return { save, root, life, chats, c, runs, store, host, logs, clock: () => (now += 61000) }
}
test('Workspace drafts restore text and files for each client', async (t) => {
  const { chats, root } = fixture(t)
  const c = chats.create({ work: true, cwd: root })
  chats.edit(c.id, { draft: 'secret', draftAttachments: ['qa.txt'] })
  const empty = chats.edit(c.id, { agent: 'claude' })
  assert.equal(empty.draft, '')
  assert.deepEqual(empty.draftAttachments, [])
  chats.edit(c.id, { draft: 'two' })
  const old = chats.edit(c.id, { agent: 'codex' })
  assert.equal(old.draft, 'secret')
  assert.deepEqual(old.draftAttachments, ['qa.txt'])
  assert.equal(chats.edit(c.id, { agent: 'claude' }).draft, 'two')
  assert.equal(chats.edit(c.id, { cwd: '' }).draft, '')
})
test('Branch before a user message restores editable draft without replay or duplicate user message', async (t) => {
  const { chats, store, runs } = fixture(t)
  const c = chats.create({ work: true })
  await chats.dispatch({ chatId: c.id, prompt: 'First' })
  await chats.dispatch({ chatId: c.id, prompt: 'Second', attachments: ['qa.txt'] })
  const seq = store.history(c.id).find((m) => m.content === 'Second').seq
  const fork = await chats.handle('branch', { id: c.id, seq })
  assert.equal(store.history(fork.id).length, 2)
  assert.equal(fork.draft, 'Second')
  assert.deepEqual(fork.draftAttachments, ['qa.txt'])
  assert.equal(runs.length, 2)
})
for (const k of ['agent', 'access', 'board', 'model', 'effort', 'archive', 'removedHost', 'deleted']) {
  test('Work timer pauses without executing after ' + k + ' changes', async (t) => {
    const { save, life, chats, c, runs, store, logs } = fixture(t)
    const job = await save()
    if (k === 'deleted') store.remove(c.id)
    else if (k === 'removedHost') store.put('settings', { hosts: [] })
    else if (k === 'archive') chats.edit(c.id, { archived: true })
    else if (k === 'board') chats.edit(c.id, { board: chats.board({ title: 'Team' }).id })
    else chats.edit(c.id, { [k]: { agent: 'claude', access: 'full', model: 'updated', effort: 'high' }[k] })
    await life.handle('schedule.run', { id: job.id })
    assert.equal(runs.length, 0)
    const row = (await life.handle('schedule.list')).items[0]
    assert.equal(row.error, 'schedule_context_changed')
    assert.equal(row.enabled, false)
    assert.ok(logs.length)
  })
}
test('Scheduled remote task fires once and keeps the host and no local memory', async (t) => {
  const { save, life, chats, c, runs, clock, host } = fixture(t)
  await save()
  clock()
  await life.tick()
  for (let i = 0; i < 20 && !runs.length; i++) await new Promise((r) => setTimeout(r, 10))
  await life.tick()
  assert.equal(runs.length, 1)
  assert.equal(runs[0].scope, 'none')
  assert.deepEqual(runs[0].host, host)
  assert.equal(runs[0].chatId, c.id)
})
test('Reject tampered timer binding before storage', async (t) => {
  const { life, chats, c } = fixture(t)
  await assert.rejects(
    life.handle('schedule.save', {
      minutes: 1,
      bind: { ...chats.scheduleBinding(c.id), scope: 'all' },
      chatId: c.id,
      prompt: 'x',
    }),
    /schedule_context_changed/,
  )
  assert.equal((await life.handle('schedule.list')).items.length, 0)
})
