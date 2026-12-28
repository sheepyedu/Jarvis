'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const { once } = require('node:events')
const { setup, socket, waitFor } = require('./phone-support.cjs')
const { client } = require('./phone-probe.cjs')
const bytes = (data) => Buffer.byteLength(JSON.stringify(data))
async function channel(t, host, existing) {
  if (!existing && !(await host.handle('status')).enabled) await host.handle('configure', { enabled: true })
  const status = await host.handle(existing ? 'status' : 'pair')
  const device = existing || client(status.uri)
  const connection = await socket(t, status.lan)
  const hello = device.next(!!existing)
  connection.write(hello.hello)
  const cipher = hello.agreed(await connection.next())
  const events = []
  const post = (op, body = {}, params = {}) => {
    const id = randomUUID()
    connection.write(cipher.seal({ kind: 'req', id, op, body, ...params }))
    return id
  }
  async function request(op, body, params) {
    const id = post(op, body, params)
    for (;;) {
      const message = cipher.open(await connection.next())
      if (message.kind === 'event') {
        events.push(message)
        continue
      }
      assert.equal(message.id, id)
      return message.body
    }
  }
  async function drop() {
    const closed = once(connection.ws, 'close')
    connection.ws.terminate()
    await closed
  }
  return { device, request, post, drop, events }
}
test('reconnect after a lost receipt reuses committed todo, including after host restart', async (t) => {
  const { phone, restart, life } = setup(t, true)
  const first = await channel(t, phone)
  const op_id = randomUUID()
  const body = { text: 'outbox', priority: true }
  first.post('todo.create', body, { op_id })
  let row
  const deadline = Date.now() + 5000
  do {
    row = (await life.handle('todo.list', {})).items[0]
    if (!row) await new Promise((resolve) => setTimeout(resolve, 10))
  } while (!row && Date.now() < deadline)
  assert.ok(row)
  await first.drop()
  const resumed = await channel(t, restart(), first.device)
  const reply = await resumed.request('todo.create', { priority: true, text: 'outbox' }, { op_id })
  assert.ok(reply.deduped)
  assert.equal(reply.todo_id, row.id)
  assert.equal((await resumed.request('sync.snapshot')).todos.length, 1)
  const wrong = await resumed.request('todo.create', { text: 'different intent' }, { op_id })
  assert.equal(wrong.error, 'invalid_op_id')
})
test('one op_id cannot acknowledge different edits or changed base revisions', async (t) => {
  const { request, store } = setup(t)
  const row = await request('todo.create', { text: 'first' })
  const body = { todo_id: row.id, patch: { text: 'second', priority: true } }
  const params = { op_id: randomUUID(), base_rev: row.rev }
  await request('todo.update', body, params)
  const replay = { patch: { priority: true, text: 'second' }, todo_id: row.id }
  assert.equal((await request('todo.update', replay, params)).deduped, true)
  await assert.rejects(request('todo.update', body, { ...params, base_rev: row.rev + 1 }), /invalid_op_id/)
  await assert.rejects(request('todo.update', { ...body, patch: { text: 'third' } }, params), /invalid_op_id/)
  assert.doesNotMatch(JSON.stringify(store.get('mobile.receipts')), /second|third/)
})
test('offline desktop changes reach reconnect reads before an explicit sync', async (t) => {
  const { phone, chats } = setup(t, true)
  const first = await channel(t, phone)
  const before = await first.request('sync.snapshot')
  assert.equal(before.chats.length, 0)
  await first.drop()
  for (let i = 0; (await phone.handle('status')).devices[0].online; i++) {
    assert.ok(i < 500, 'socket did not close')
    await new Promise((resolve) => setTimeout(resolve, 10))
  }
  const added = chats.create({ title: 'created while offline' })
  const resumed = await channel(t, phone, first.device)
  const list = await resumed.request('chat.list')
  assert.deepEqual(
    list.chats.map((c) => c.id),
    [added.id],
  )
})
test('privacy round trip fences stale edits without reviving the old public revision', async (t) => {
  const { request, life } = setup(t)
  const initial = await request('memory.create', { title: 'before', body: 'a' })
  await life.handle('memory.save', { id: initial.id, isPrivate: true, body: 'hidden' })
  assert.equal((await request('sync.snapshot')).memories.length, 0)
  await life.handle('memory.save', { id: initial.id, isPrivate: false, body: 'new' })
  const edit = await request(
    'memory.update',
    { memory_id: initial.id, patch: { body: 'offline' } },
    { base_rev: initial.rev },
  )
  assert.equal(edit.conflict, true)
  assert.ok(edit.server_version.rev > initial.rev)
  assert.equal(edit.server_version.body, 'new')
  assert.doesNotMatch(JSON.stringify(edit), /hidden/)
})
test('two paired phones and desktop merge independent fields, conflict on stale deletion and recover by delta', async (t) => {
  const { phone, life } = setup(t, true)
  const a = await channel(t, phone)
  const b = await channel(t, phone)
  assert.notEqual(a.device.id, b.device.id)
  const row = await a.request('todo.create', { text: 'base' }, { op_id: randomUUID() })
  const initial = await b.request('sync.snapshot')
  await life.handle('todo.save', { id: row.id, priority: 4 })
  const opts = { op_id: randomUUID(), base_rev: row.rev }
  const value = await a.request('todo.update', { todo_id: row.id, patch: { text: 'updated' } }, opts)
  assert.equal(value.rev, 3)
  const clash = await b.request(
    'todo.delete',
    { todo_id: row.id },
    { op_id: randomUUID(), base_rev: row.rev },
  )
  assert.equal(clash.conflict, true)
  assert.deepEqual(clash.conflicting_fields, ['priority', 'text'])
  const delta = await b.request('sync.delta', { since_seq: initial.sync_cursor })
  assert.equal(delta.events.length, 2)
  assert.equal(delta.events[1].body.priority, true)
  assert.equal(delta.events[1].body.text, 'updated')
  assert.equal(delta.events[1].seq, delta.events[0].seq + 1)
})
test('same-day completions do not duplicate an unbounded full daily review on every snapshot page', async (t) => {
  const { request, life } = setup(t)
  const now = Date.now()
  for (let i = 0; i < 140; i++)
    await life.handle('todo.save', { text: String(i) + '完'.repeat(1400), finished: now })
  const seen = new Set()
  let offset = 0
  do {
    const result = await request('sync.snapshot', { offset })
    assert.ok(bytes(result) <= 389000)
    assert.ok(result.todos.length)
    for (const item of result.todos) seen.add(item.id)
    offset = result.next_offset
  } while (offset)
  assert.equal(seen.size, 140)
  const review = await request('review.get')
  assert.ok(bytes(review) <= 389000)
  assert.equal(review.completed_todos.length, 140)
})
test('oversized escaped chat entries still return a decodable prefix and advance older paging', async (t) => {
  const { request, chats, store } = setup(t)
  const c = chats.create({ title: 'long' })
  for (const content of ['first', '\x01'.repeat(100000) + '🧪']) {
    store.message({ id: randomUUID(), role: 'assistant', content, at: Date.now(), chatId: c.id })
  }
  const page = await request('chat.get', { chat_id: c.id, limit: 1 })
  assert.equal(page.entries.length, 1)
  assert.equal(page.entries[0].truncated, true)
  assert.ok(page.entries[0].text.length > 0)
  assert.equal(page.has_more, true)
  assert.ok(bytes(page) <= 389000)
  const older = await request('chat.get', { chat_id: c.id, before_seq: page.entries[0].seq })
  assert.equal(older.entries[0].text, 'first')
})
test('completion proposals require the signature shown on the phone', async (t) => {
  const { request, life } = setup(t)
  const row = await life.handle('todo.save', { text: 'pending', proposal: { signature: 'current' } })
  await assert.rejects(
    request('todo.resolve_proposal', { todo_id: row.id, accept: true }),
    /invalid_revision/,
  )
  const current = (await request('sync.snapshot')).todos[0]
  assert.equal(current.finished, null)
  assert.equal(current.proposed_completion.signature, 'current')
})
test('an active desktop turn returns a retryable busy receipt to a phone submitting on the same chat', async (t) => {
  const { request, chats } = setup(t)
  const c = chats.create({})
  const opts = { op_id: randomUUID() }
  const body = { chat_id: c.id, text: 'follow-up' }
  chats.running.set(c.id, { c, m: { id: randomUUID() } })
  try {
    await assert.rejects(request('chat.send', body, opts), /^Error: busy$/)
  } finally {
    chats.running.delete(c.id)
  }
  assert.equal((await request('chat.send', body, opts)).chat_id, c.id)
  await waitFor(() => chats.running.size === 0)
})
test('deleting a chat removes earlier previews and streaming text from retained deltas', async (t) => {
  const { request, chats, sync } = setup(t)
  const before = await request('sync.snapshot')
  const c = chats.create({ title: 'expired preview' })
  await request('sync.snapshot')
  sync.observe('turn', { chatId: c.id, running: true, content: 'expired text' })
  await chats.handle('remove', { id: c.id })
  const after = await request('sync.delta', { since_seq: before.sync_cursor })
  assert.doesNotMatch(JSON.stringify(after), /expired/)
  assert.ok(after.gap)
})
test('a mobile voice interruption cannot stop a desktop task that started on the same thread', async (t) => {
  const { createVoiceSessions } = require('../desktop/phone-voice.cjs')
  const chatId = randomUUID()
  const peer = { deviceId: randomUUID() }
  const running = new Map()
  const stops = []
  let bridge
  const voice = createVoiceSessions({
    deviceFor: () => true,
    send() {},
    store: { chat: () => ({ id: chatId, work: false }) },
    chats: {
      running,
      dispatch: async () => {
        throw Error('desktop busy')
      },
      handle: async (method, p) => stops.push({ method, ...p }),
    },
    getVoice: () => ({
      openMobile: async (options) => {
        bridge = options
        return { close() {}, write() {} }
      },
    }),
  })
  t.after(() => voice.close())
  const reply = voice.start(peer, { engine: 'local', chat_id: chatId })
  await waitFor(() => bridge)
  running.set(chatId, { m: { id: randomUUID() } })
  const rejected = assert.rejects(bridge.dispatch({ prompt: 'voice' }), /busy/)
  voice.handle(peer, 'voice.barge_in', { voice_session_id: reply.voice_session_id, new_turn_id: 2 })
  await rejected
  assert.deepEqual(stops, [])
})
test('two devices cannot interleave voice transcripts into the same chat', async (t) => {
  const { createVoiceSessions } = require('../desktop/phone-voice.cjs')
  const chatId = randomUUID()
  const voice = createVoiceSessions({
    deviceFor: () => true,
    send() {},
    store: { chat: () => ({ id: chatId, work: false }) },
    chats: { running: new Map() },
    getVoice: () => ({ openMobile: async () => ({ close() {}, write() {} }) }),
  })
  t.after(() => voice.close())
  const first = { deviceId: randomUUID() }
  const second = { deviceId: randomUUID() }
  voice.start(first, { chat_id: chatId })
  assert.throws(() => voice.start(second, { chat_id: chatId }), /busy/)
  voice.close(first)
  assert.ok(voice.start(second, { chat_id: chatId }).voice_session_id)
})
test('a single large UTF-8 card cannot block other records or lose its hidden suffix on edit', async (t) => {
  const { request, life } = setup(t)
  const body = '四'.repeat(119999) + '🧭'
  const row = await life.handle('memory.save', { title: 'large', body })
  await life.handle('memory.save', { title: 'small' })
  const snapshot = await request('sync.snapshot')
  assert.ok(bytes(snapshot) <= 389000)
  const view = snapshot.memories.find((x) => x.id === row.id)
  assert.ok(view?.body.length && view.body.length < body.length)
  assert.deepEqual(view.truncated_fields, ['body'])
  assert.equal(snapshot.memories.length, 2)
  await assert.rejects(
    request(
      'memory.update',
      { memory_id: row.id, patch: { body: 'overwrite preview' } },
      { base_rev: view.rev },
    ),
    /oversized/,
  )
  await request('memory.update', { memory_id: row.id, patch: { title: 'renamed' } }, { base_rev: view.rev })
  const stored = (await life.handle('memory.list', { id: row.id, scope: 'all' })).items[0]
  assert.equal(stored.body, body)
  assert.equal(stored.title, 'renamed')
})
test('desktop language, Dreaming status and completed todos synchronize by delta; hiding removes review copy', async (t) => {
  const { request, life, sync, store } = setup(t)
  const first = await request('sync.snapshot')
  store.put('settings', { ...store.prefs(), lang: 'en' })
  sync.observe('preferences')
  await life.handle('dream.pause', { paused: true })
  const row = await life.handle('todo.save', { text: 'recent', finished: Date.now() })
  const changes = await request('sync.delta', { since_seq: first.sync_cursor })
  assert.equal(changes.events.find((e) => e.op === 'preferences.update')?.body.language, 'en')
  assert.equal(changes.events.find((e) => e.op === 'dream.status')?.body.status, 'paused')
  assert.equal(changes.events.find((e) => e.op === 'review.update')?.body.completed_todos[0].text, 'recent')
  await life.handle('todo.save', { id: row.id, isPrivate: true })
  const hidden = await request('sync.delta', { since_seq: changes.sync_cursor })
  assert.doesNotMatch(JSON.stringify(hidden), /recent/)
  assert.deepEqual(hidden.events.find((e) => e.op === 'review.update')?.body.completed_todos, [])
})
test('permission changes force a fresh snapshot, including for offline clients', async (t) => {
  const { phone } = setup(t, true)
  const peer = await channel(t, phone)
  const baseline = await peer.request('sync.snapshot')
  await peer.drop()
  await phone.handle('policy', { id: peer.device.id, access: 'workspace' })
  const resumed = await channel(t, phone, peer.device)
  const delta = await resumed.request('sync.delta', { since_seq: baseline.sync_cursor })
  assert.equal(delta.gap, true)
  assert.equal((await resumed.request('sync.snapshot')).max_mobile_access, 'workspaceWrite')
})
test('simultaneous writes from two independent protocol identities merge without a missing event', async (t) => {
  const { phone } = setup(t, true)
  const first = await channel(t, phone)
  const second = await channel(t, phone)
  const initial = await first.request('todo.create', { text: 'base' }, { op_id: randomUUID() })
  const checkpoint = await first.request('sync.snapshot')
  const op_id = randomUUID()
  const edits = await Promise.all(
    [first, second].map((peer, i) =>
      peer.request(
        'todo.update',
        { todo_id: initial.id, patch: i ? { priority: true } : { text: 'first' } },
        { op_id, base_rev: initial.rev },
      ),
    ),
  )
  assert.deepEqual(edits.map((r) => r.rev).sort(), [2, 3])
  const changes = await second.request('sync.delta', { since_seq: checkpoint.sync_cursor })
  assert.deepEqual(
    changes.events.map((e) => e.seq),
    [checkpoint.sync_cursor + 1, checkpoint.sync_cursor + 2],
  )
  assert.equal(changes.events.at(-1).body.text, 'first')
  assert.equal(changes.events.at(-1).body.priority, true)
})
test('a private flag outside a nested patch can never result in a public create', async (t) => {
  const { request } = setup(t)
  for (const [op, patch] of [
    ['memory.create', { title: 'hidden' }],
    ['todo.create', { text: 'hidden' }],
  ])
    await assert.rejects(request(op, { is_private: true, patch }), /private_locked/)
  const snapshot = await request('sync.snapshot')
  assert.equal(snapshot.memories.length + snapshot.todos.length, 0)
})
test('failed preflight receipt write is retryable, an ambiguous post-commit write never repeats the operation', async (t) => {
  const { request, store } = setup(t)
  const original = store.put
  let failAt = 1
  store.put = (name, value) => {
    if (name === 'mobile.receipts' && --failAt === 0) throw Error('storage')
    return original(name, value)
  }
  const opts = { op_id: randomUUID() }
  const first = () => request('todo.create', { text: 'first' }, opts)
  await assert.rejects(first(), /storage/)
  assert.equal((await request('sync.snapshot')).todos.length, 0)
  assert.ok((await first()).todo_id)
  failAt = 2
  const next = { op_id: randomUUID() }
  const retry = () => request('todo.create', { text: 'second' }, next)
  await assert.rejects(retry(), /storage/)
  assert.equal((await retry()).deduped, true)
  assert.equal((await request('sync.snapshot')).todos.length, 2)
})
test('an unavailable post-commit refresh cannot release the receipt and create a second todo', async (t) => {
  const { request, life } = setup(t)
  const opts = { op_id: randomUUID() }
  const call = () => request('todo.create', { text: 'only once' }, opts)
  const original = life.handle
  let reads = 0
  life.handle = async (method, p) => {
    if (method === 'todo.list' && ++reads === 2) throw Error('unavailable')
    return original(method, p)
  }
  await assert.rejects(call(), /unavailable/)
  const receipt = await call()
  const snapshot = await request('sync.snapshot')
  assert.equal(snapshot.todos.length, 1)
  assert.equal(receipt.deduped, true)
  assert.equal(receipt.todo_id, snapshot.todos[0].id)
  assert.equal(receipt.rev, snapshot.todos[0].rev)
})
test('mobile Work refuses a different cwd than the saved host before creating a conversation', async (t) => {
  const { request, store } = setup(t)
  const host = { id: 'test-host', host: 'sample.example', user: 'qa', port: 22, cwd: '/project' }
  store.put('settings', { ...store.prefs(), hosts: [host] })
  await assert.rejects(
    request('work.launch', { agent: 'codex', prompt: 'sample', host_id: host.id, cwd: '/other' }),
    /invalid_access/,
  )
  assert.equal(store.list().length, 0)
})
test('offline burst is recovered by bounded pages without broadcasting the backlog before the first reply', async (t) => {
  const { phone, life } = setup(t, true)
  const original = await channel(t, phone)
  const initial = await original.request('sync.snapshot')
  await original.drop()
  for (let i = 0; i < 900; i++) await life.handle('todo.save', { text: '长'.repeat(1980) + i })
  const resumed = await channel(t, phone, original.device)
  const seen = new Set()
  let cursor = initial.sync_cursor
  for (;;) {
    const page = await resumed.request('sync.delta', { since_seq: cursor })
    assert.equal(page.gap, false)
    for (const entry of page.events) {
      assert.equal(entry.seq, ++cursor)
      seen.add(entry.body.id)
    }
    if (!page.has_more) break
  }
  assert.equal(seen.size, 900)
  assert.equal(resumed.events.length, 0)
})
