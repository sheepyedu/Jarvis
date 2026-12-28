'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const { setup } = require('./phone-support.cjs')
const { createSync } = require('../desktop/phone-sync.cjs')
const { createStore } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')

async function roundTrip(life, id) {
  await life.handle('memory.save', { id, isPrivate: true, body: 'hidden interval' })
  await life.handle('memory.save', { id, isPrivate: false, body: 'original' })
}

test('a private interval with no sync invalidates every public field even with an unchanged timestamp and body', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: Date.now() })
  const { request, life, events, store } = setup(t)
  const row = await request('memory.create', { title: 'sample', body: 'original' })
  const before = (await request('sync.snapshot')).memories[0]
  await roundTrip(life, row.id)
  const body = { memory_id: row.id, patch: { title: 'offline', body: 'offline' } }
  const old = { base_rev: row.rev, op_id: randomUUID() }
  const rejected = await request('memory.update', body, old)
  assert.equal(rejected.conflict, true)
  assert.deepEqual(rejected.conflicting_fields, ['body', 'title'])
  const current = rejected.server_version
  assert.equal(current.updated, before.updated)
  assert.equal(current.body, 'original')
  assert.equal(current.title, 'sample')
  assert.equal(current.rev, row.rev + 1)
  assert.equal(Object.hasOwn(current.field_revs, 'is_private'), false)
  assert.ok(Object.values(current.field_revs).every((rev) => rev === current.rev))
  assert.doesNotMatch(JSON.stringify([events, rejected]), /hidden interval|visibilityVersion/)
  assert.doesNotMatch(JSON.stringify(store.get('mobile.revisions')), /hidden interval|original/)
  const accepted = await request('memory.update', body, { ...old, base_rev: current.rev })
  assert.equal(accepted.rev, current.rev + 1)
  assert.equal((await request('sync.snapshot')).memories[0].body, 'offline')
})

test('privacy changes made with the gateway stopped survive reopening both databases and later edits', async (t) => {
  const f = setup(t)
  const row = await f.request('memory.create', { title: 'before', body: 'original' })
  f.sync.dispose()
  await roundTrip(f.life, row.id)
  await f.life.handle('memory.save', { id: row.id, title: 'after', visibilityVersion: 0 })
  const store = createStore(f.root)
  const life = createLife({
    ...f.services,
    agents: f.agents,
    connectors: { handle: async () => [] },
    autoTick: false,
  })
  const gateway = createSync({ ...f.services, store, life })
  try {
    const stale = await gateway.request(
      {
        op: 'memory.update',
        op_id: randomUUID(),
        body: { memory_id: row.id, patch: { body: 'offline' }, base_rev: row.rev },
      },
      { deviceId: f.device.id, sid: randomUUID() },
    )
    assert.equal(stale.conflict, true)
    assert.deepEqual(stale.conflicting_fields, ['body'])
    assert.equal(stale.server_version.title, 'after')
    assert.equal(stale.server_version.body, 'original')
  } finally {
    gateway.dispose()
    life.dispose()
    store.close()
  }
})

test('multiple unrelated edits still merge with legacy mobile revisions and after re-publication', async (t) => {
  const { request, life, store } = setup(t)
  const row = await request('memory.create', { title: 'sample', body: 'original' })
  const key = 'memory/' + row.id
  assert.deepEqual(Object.keys(store.get('mobile.revisions')[key]).sort(), ['field_revs', 'hashes', 'rev'])
  for (const privacy of [false, true]) {
    if (privacy) await roundTrip(life, row.id)
    const before = (await request('sync.snapshot')).memories[0]
    await life.handle('memory.save', { id: row.id, title: 'different' })
    await life.handle('memory.save', { id: row.id, title: 'latest', pinned: privacy })
    const edit = await request(
      'memory.update',
      { memory_id: row.id, patch: { body: 'offline-' + privacy } },
      { base_rev: before.rev },
    )
    assert.ok(edit.rev > before.rev)
    const current = (await request('sync.snapshot')).memories[0]
    assert.equal(current.title, 'latest')
    assert.equal(current.body, 'offline-' + privacy)
    assert.equal(current.rev, edit.rev)
  }
})

test('a rolled-back privacy transition leaves independent offline edits valid', async (t) => {
  const { request, life } = setup(t)
  const row = await request('memory.create', { title: 'sample', body: 'original' })
  assert.throws(
    () =>
      life.mobileAtomic((db) => {
        db.memory({ id: row.id, isPrivate: true })
        throw Error('rollback')
      }),
    /rollback/,
  )
  const res = await request(
    'memory.update',
    { memory_id: row.id, patch: { body: 'offline' } },
    { base_rev: row.rev },
  )
  assert.equal(res.rev, row.rev + 1)
})

for (const path of ['memory', 'todo', 'freeze']) {
  test('a hidden linked task fences edits to its memory and deletion of its to-do via ' + path, async (t) => {
    const { request, life } = setup(t)
    const m = await life.handle('memory.save', { title: 'sample', category: 'tasks', body: 'original' })
    const todo = await life.handle('todo.save', { memoryId: m.id })
    const before = await request('sync.snapshot')
    if (path === 'todo') {
      await life.handle('todo.save', { id: todo.id, isPrivate: true })
      await assert.rejects(life.handle('todo.save', { id: todo.id, isPrivate: false }), /privacy_locked/)
      await life.handle('memory.save', { id: m.id, isPrivate: false })
    } else if (path === 'freeze') {
      await life.handle('memory.save', { id: m.id, frozen: true })
      await life.handle('memory.save', { id: m.id, frozen: false })
    } else await roundTrip(life, m.id)
    const memoryConflict = await request(
      'memory.update',
      { memory_id: m.id, patch: { body: 'offline' } },
      { base_rev: before.memories[0].rev },
    )
    assert.equal(memoryConflict.conflict, true)
    assert.deepEqual(memoryConflict.conflicting_fields, ['body'])
    const todoConflict = await request('todo.delete', { todo_id: todo.id }, { base_rev: before.todos[0].rev })
    assert.equal(todoConflict.conflict, true)
    assert.ok(todoConflict.conflicting_fields.includes('text'))
    assert.equal((await request('sync.snapshot')).todos.length, 1)
    assert.doesNotMatch(JSON.stringify([memoryConflict, todoConflict]), /visibilityVersion/)
  })
}

test('a missed privacy interval also discards outdated event text and issues a usable current snapshot', async (t) => {
  const { request, life } = setup(t)
  const baseline = await request('sync.snapshot')
  const row = await request('memory.create', { title: 'sample', body: 'earlier public copy' })
  await request('memory.update', { memory_id: row.id, patch: { body: 'original' } }, { base_rev: row.rev })
  const latest = await request('sync.snapshot')
  await roundTrip(life, row.id)
  const stale = await request('sync.delta', { since_seq: baseline.sync_cursor })
  assert.equal(stale.gap, true)
  const recent = await request('sync.delta', { since_seq: latest.sync_cursor })
  const current = await request('sync.snapshot')
  assert.equal(current.memories[0].body, 'original')
  assert.ok(current.memories[0].rev > latest.memories[0].rev)
  assert.doesNotMatch(
    JSON.stringify([stale, recent, current]),
    /earlier public copy|hidden interval|visibilityVersion/,
  )
})
