'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const { setup, waitFor } = require('./phone-support.cjs')

for (const change of [{ isPrivate: true }, { frozen: true }, null]) {
  test(
    'chat attachments recheck a simultaneous ' + (change ? Object.keys(change)[0] : 'deletion'),
    async (t) => {
      const { life, request, store } = setup(t)
      const { id } = await life.handle('memory.save', { title: 'Public at first', body: 'synthetic marker' })
      const pending = request('chat.send', { new_chat: true, text: 'sample', attachments: [id] })
      // The two list reads have started. Change visibility before the send commits.
      await Promise.resolve()
      await life.handle(change ? 'memory.save' : 'memory.delete', { id, ...change })
      await assert.rejects(pending, /unauthorized/)
      assert.equal(store.list().length, 0)
      assert.equal((await request('sync.snapshot')).memories.length, 0)
    },
  )
}

for (const op of ['sync.snapshot', 'memory.list']) {
  test(op + ' pages survive concurrent deletion, reordering and a second reader', async (t) => {
    const { request, life } = setup(t)
    for (let i = 0; i < 7; i++)
      await life.handle('memory.save', { title: 'Row ' + i, body: 'x'.repeat(87000) })
    const first = await request(op)
    assert.ok(first.next_offset)
    const initial = (await life.handle('memory.list', { scope: 'all' })).items
    const hidden = initial.at(-1).id
    await life.handle('memory.delete', { id: first.memories[0].id })
    await life.handle('memory.save', { id: hidden, isPrivate: true })
    await life.handle('memory.save', { id: initial.at(-2).id, pinned: true })
    const other = await request(op)
    const current = (await life.handle('memory.list', { scope: 'all' })).items.filter((r) => !r.isPrivate)
    for (const start of [first, other]) {
      const seen = new Set(start.memories.map((m) => m.id))
      let page = start
      while (page.next_offset != null) {
        const offset = page.next_offset
        page = await request(op, { offset })
        if (page.next_offset != null) assert.ok(page.next_offset > offset)
        if (start === first && op === 'sync.snapshot') assert.notEqual(page.sync_cursor, first.sync_cursor)
        for (const row of page.memories) {
          assert.notEqual(row.id, hidden)
          assert.ok(!seen.has(row.id), 'a row was repeated')
          seen.add(row.id)
        }
      }
      for (const row of current) assert.ok(seen.has(row.id), 'missed ' + row.title)
    }
  })
}

for (const op of ['chat.send', 'work.launch']) {
  test(op + ' checks both the queue and transport timestamps before launching', async (t) => {
    const { request, store, chats } = setup(t)
    const opts = { op_id: randomUUID(), ts: Date.now() }
    const body = {
      ...(op === 'chat.send' ? { new_chat: true, text: 'sample' } : { agent: 'codex', prompt: 'sample' }),
      queued_at_ms: opts.ts - 650000,
    }
    assert.equal((await request(op, body, opts)).needs_confirm, true)
    assert.equal(store.list().length, 0)
    const confirmed = { ...body, confirmed: true }
    await request(op, confirmed, opts)
    assert.equal((await request(op, confirmed, opts)).deduped, true)
    await waitFor(() => !chats.running.size)
    assert.equal(store.list().length, 1)
  })
}

test('a continuation cannot silently finish on another device, changed search or expired session', async (t) => {
  const { request, life, sync, device } = setup(t)
  for (let i = 0; i < 4; i++)
    await life.handle('memory.save', { title: 'Match ' + i, body: 'x'.repeat(89000) })
  const op = 'memory.list'
  const { next_offset: offset } = await request(op, { query: 'Match' })
  assert.ok(offset)
  await assert.rejects(request(op, { offset, query: 'Other' }), /invalid_revision/)
  const peer = { deviceId: device.id, sid: randomUUID() }
  await assert.rejects(sync.request({ op, body: { offset, query: 'Match' } }, peer), /invalid_revision/)
  assert.equal((await request(op, { offset, query: 'Match' })).memories.length, 1)
  for (let i = 0; i < 9; i++) await request(op)
  await assert.rejects(request(op, { offset, query: 'Match' }), /invalid_revision/)
})

test('a privacy change during snapshot metadata fetch removes the card before delivery', async (t) => {
  const { life, request } = setup(t)
  const row = await life.handle('memory.save', { title: 'Sensitive marker' })
  await request('sync.snapshot')
  const original = life.handle
  let changed = false
  life.handle = async (method, value) => {
    if (method === 'dream.state' && !changed) {
      changed = true
      await original('memory.save', { id: row.id, isPrivate: true })
    }
    return original(method, value)
  }
  const reply = await request('sync.snapshot')
  assert.equal(changed, true)
  assert.equal(reply.memories.length, 0)
  assert.doesNotMatch(JSON.stringify(reply), /Sensitive marker/)
})

test('a rejected life transaction releases its reservation, even after partial merge work', async (t) => {
  const { request } = setup(t)
  const ids = []
  for (const category of ['knowledge', 'knowledge', 'projects'])
    ids.push((await request('memory.create', { title: category, category })).id)
  const opts = { op_id: randomUUID() }
  for (let i = 0; i < 2; i++) {
    await assert.rejects(request('memory.organize', { action: 'merge', ids }, opts), /malformed/)
    assert.equal((await request('sync.snapshot')).memories.length, 3)
  }
})

test('a validation failure never leaves an uncommitted todo marked busy', async (t) => {
  const { request, store } = setup(t)
  const opts = { op_id: randomUUID() }
  for (let i = 0; i < 2; i++)
    await assert.rejects(request('todo.create', { text: 'x'.repeat(3000) }, opts), /invalid_text|oversized/)
  assert.equal((await request('sync.snapshot')).todos.length, 0)
  assert.equal(store.get('mobile.receipts', []).length, 0)
  const retry = await request('todo.create', { text: 'corrected' }, opts)
  assert.ok(retry.todo_id)
  assert.equal((await request('sync.snapshot')).todos.length, 1)
})
