'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const crypto = require('node:crypto')
const http = require('node:http')
const { listenPhoneHTTP } = require('./phone-loopback.cjs')
const { once } = require('node:events')
const { WebSocketServer } = require('ws')
const { setup, socket, waitFor } = require('./phone-support.cjs')
const {
  frameCipher,
  decode,
  identity,
  offer,
  hostRID,
  deviceRID,
  encryptedPush,
} = require('../desktop/phone-crypto.cjs')
const { relayLocation, relayEndpoint } = require('../desktop/phone.cjs')
const { paged } = require('../desktop/phone-sync.cjs')
const { createVoiceSessions } = require('../desktop/phone-voice.cjs')
const { randomBytes, randomUUID } = crypto

const { client } = require('./phone-probe.cjs')
async function connect(t, phone) {
  await phone.handle('configure', { enabled: true })
  const { uri, lan, qr } = await phone.handle('pair')
  assert.ok(qr.startsWith('data:image/png;base64,'))
  const device = client(uri)
  const p = await socket(t, lan)
  const req = device.next()
  p.write(req.hello)
  const cipher = req.agreed(await p.next())
  return { uri, lan, p, device, cipher, hello: req.hello }
}
test('Phone starts disabled and QA only binds loopback', async (t) => {
  const { phone } = setup(t, true)
  assert.equal((await phone.handle('status')).enabled, false)
  await assert.rejects(phone.handle('pair'), /unavailable/)
  const cfg = await phone.handle('configure', { enabled: true })
  assert.match(cfg.lan, /^ws:\/\/127\.0\.0\.1:/)
  assert.deepEqual(cfg.addresses, [])
  const off = await phone.handle('configure', { enabled: false })
  assert.equal(off.lan, '')
})
test('One-use offer expires after 600s and QR refresh invalidates stale invitation', async (t) => {
  const { phone } = setup(t, true)
  await phone.handle('configure', { enabled: true })
  const first = await phone.handle('pair'),
    again = await phone.handle('pair')
  assert.equal(first.uri, again.uri)
  assert.ok(first.expires - Math.floor(Date.now() / 1000) <= 600)
  const second = await phone.handle('pair', { refresh: true })
  assert.notEqual(first.uri, second.uri)
  const p = await socket(t, first.lan)
  p.write(client(first.uri).next().hello)
  await once(p.ws, 'close')
  assert.equal((await phone.handle('status')).devices.length, 0)
  assert.equal((await phone.handle('cancel')).qr, null)
})
test('Paired device can ping and receive snapshot, secrets stay hidden', async (t) => {
  const { phone, auth } = setup(t, true),
    { p, cipher, device, uri } = await connect(t, phone)
  const state = await phone.handle('status')
  assert.equal(state.devices[0].id, device.id)
  assert.equal(state.devices[0].access, 'read')
  const code = new URL(uri).searchParams.get('code')
  assert.ok(!JSON.stringify([...auth.values()]).includes(code))
  assert.doesNotMatch(JSON.stringify(state), /clientIK|clientPK|pushKey|agreement|signing|pair_proof/)
  p.write(cipher.seal({ kind: 'ping', op: 'ping', id: 'one', body: { n: 1 } }))
  assert.equal(cipher.open(await p.next()).kind, 'pong')
  p.write(cipher.seal({ kind: 'req', op: 'sync.snapshot', id: 'two', body: {} }))
  const packet = cipher.open(await p.next())
  assert.equal(packet.id, 'two')
  assert.equal(packet.body.max_mobile_access, 'readOnly')
})
test('Double hello cannot reuse a spent QR invitation', async (t) => {
  const { phone } = setup(t, true),
    { uri, lan } = await connect(t, phone)
  const q = await socket(t, lan)
  q.write(client(uri).next().hello)
  await once(q.ws, 'close')
  assert.equal((await phone.handle('status')).devices.length, 1)
})
test('Pair, persist identity, reconnect, revoke, then reject reauth', async (t) => {
  const { phone, restart } = setup(t, true),
    { device } = await connect(t, phone)
  await phone.handle('policy', { id: device.id, access: 'workspace' })
  const next = restart(),
    status = await next.handle('status')
  assert.equal(status.devices[0].access, 'workspace')
  const q = await socket(t, status.lan),
    proof = device.next(true)
  q.write(proof.hello)
  const c = proof.agreed(await q.next())
  await next.handle('revoke', { id: device.id })
  assert.equal(c.open(await q.next()).op, 'device.revoke_notice')
  const p = await socket(t, status.lan)
  p.write(device.next(true).hello)
  await once(p.ws, 'close')
  assert.equal((await next.handle('status')).devices.length, 0)
})
test('Stale timestamp refuses registration, does not consume current invite', async (t) => {
  const { phone } = setup(t, true)
  await phone.handle('configure', { enabled: true })
  const { uri, lan } = await phone.handle('pair'),
    device = client(uri),
    p = await socket(t, lan)
  p.write(device.next(false, Math.floor(Date.now() / 1000) - 300).hello)
  await once(p.ws, 'close')
  assert.equal((await phone.handle('pair')).uri, uri)
})
test('Relay room delivery and encrypted push never contain body or QR secret', async (t) => {
  let push, auth
  const server = http.createServer((req, res) => {
    let s = ''
    req.setEncoding('utf8')
    req.on('data', (data) => (s += data))
    req.on('end', () => {
      push = JSON.parse(s)
      auth = req.headers.authorization
      res.end(JSON.stringify({ ok: true, delivered: 'queued' }))
    })
  })
  await listenPhoneHTTP(server)
  const rooms = new Map(),
    sent = []
  const wss = new WebSocketServer({ server })
  wss.on('connection', (ws, req) => {
    const rid = new URL(req.url, 'http://localhost').searchParams.get('rid')
    rooms.set(rid, ws)
    ws.on('message', (buf) => sent.push(JSON.parse(buf.toString())))
    ws.send(JSON.stringify({ t: 'relay_status', host_online: true, clients: 1 }))
  })
  t.after(() => {
    for (const ws of wss.clients) ws.terminate()
    wss.close()
    server.close()
  })
  const { phone } = setup(t, true)
  const relay = 'http://127.0.0.1:' + server.address().port
  await phone.handle('configure', { enabled: true, relay, token: 'synthetic-only' })
  const { uri } = await phone.handle('pair'),
    device = client(uri),
    rid = new URL(uri).searchParams.get('rid')
  await waitFor(() => rooms.has(rid))
  const room = rooms.get(rid),
    req = device.next()
  const relaySend = (frame) => room.send(JSON.stringify({ cid: 'iphone', frame }))
  relaySend(req.hello)
  await waitFor(() => sent.length > 0)
  const s = sent.shift()
  assert.equal(s.to, 'iphone')
  const c = req.agreed(s.frame)
  relaySend(c.seal({ kind: 'ping', op: 'ping', id: 'ping', body: { msg: 'TRACE_TEST_TEXT' } }))
  await waitFor(() => sent.length > 0)
  assert.ok(!JSON.stringify(sent).includes('TRACE_TEST_TEXT'))
  assert.equal(c.open(sent.shift().frame).kind, 'pong')
  const { delivered } = await phone.handle('push', { id: device.id })
  assert.equal(delivered, 'queued')
  assert.equal(auth, 'Bearer synthetic-only')
  assert.ok(!JSON.stringify(push).includes('Encrypted test'))
  const raw = decode(push.enc)
  const decrypt = crypto.createDecipheriv('aes-256-gcm', device.pushKey, raw.subarray(0, 12))
  decrypt.setAAD(Buffer.from('jarvis-push-v1:' + device.id))
  decrypt.setAuthTag(raw.subarray(-16))
  const body = JSON.parse(Buffer.concat([decrypt.update(raw.subarray(12, -16)), decrypt.final()]))
  assert.equal(body.kind, 'sync_alert')
  assert.match(body.body, /Encrypted test/)
})
test('Reject replay and accept valid out-of-order packets in the receive window', () => {
  const sid = randomUUID(),
    keys = [randomBytes(32), randomBytes(32)]
  const a = frameCipher(sid, ...keys),
    b = frameCipher(sid, ...keys, false)
  const frames = Array.from({ length: 68 }, (_, i) => a.seal({ i }))
  assert.equal(b.open(frames[67]).i, 67)
  assert.equal(b.open(frames[4]).i, 4)
  assert.throws(() => b.open(frames[3]), /replay/)
  assert.throws(() => b.open(frames[4]), /replay/)
  assert.throws(() => b.open({ ...frames[6], sid: randomUUID() }))
  assert.throws(() => b.open({ ...frames[6], seq: 0 }))
  assert.equal(b.open(frames[6]).i, 6)
})
test('QR and push bounds', () => {
  const keys = identity(),
    invite = offer(keys, { name: 'A B #🐱', lan: 'ws://127.0.0.1:8000' })
  assert.equal(new URL(invite.uri).searchParams.get('name'), 'A B #🐱')
  assert.equal(hostRID(keys).length, 64)
  assert.equal(deviceRID(keys, { clientIK: keys.signing.x }).length, 64)
  assert.throws(
    () => encryptedPush({ body: '过'.repeat(4000) }, { pushKey: keys.agreement.x, id: randomUUID() }),
    /oversized/,
  )
})
for (const [i, endpoint] of [
  'http://relay.example',
  'ws://public.example',
  'https://user@relay.example',
  'https://relay.example/?auth=x',
  'http://127.0.0.1:0',
  'file:///tmp/config',
  'bad',
].entries()) {
  test('Reject relay URL ' + i, () => assert.throws(() => relayLocation(endpoint, false)))
}
test('Relay prefix preserved, QA external relay blocked', () => {
  const url = relayLocation('https://relay.example/path/', false)
  assert.equal(relayEndpoint(url, '/v1/ws', 'id').href, 'wss://relay.example/path/v1/ws?role=host&rid=id')
  assert.throws(() => relayLocation(url, true))
})
test('Large synthetic rows paginate without skips', () => {
  const rows = Array.from({ length: 101 }, (_, i) => ({ id: i, value: '长文本'.repeat(i + 1) }))
  let page = {},
    out = []
  do {
    page = paged({ x: rows }, { offset: page.next_offset }, 1100)
    out.push(...page.x)
  } while (page.next_offset)
  assert.deepEqual(out, rows)
  assert.throws(() => paged({ x: rows }, {}, 1), /oversized/)
})
test('Snapshot does not expose frozen or private memories, files, links or hidden todos', async (t) => {
  const { life, request } = setup(t)
  const card = await life.handle('memory.save', { title: 'Private item', category: 'tasks', isPrivate: true })
  await life.handle('memory.save', { title: 'Frozen item', category: 'life', frozen: true })
  await life.handle('memory.save', { title: 'Shared item', category: 'people', links: [card.id] })
  await life.handle('todo.save', { text: 'Hidden todo', memoryId: card.id })
  const s = await request('sync.snapshot')
  assert.equal(s.memories.length, 1)
  assert.equal(s.todos.length, 0)
  assert.doesNotMatch(JSON.stringify(s), /Private item|Hidden todo|Frozen item|evidence|links/)
  assert.equal((await request('memory.list', { include_frozen: true })).memories.length, 2)
  await assert.rejects(request('memory.list', { include_private: true }), /private_locked/)
})
test('Concurrent independent todo changes merge, same field offers conflict', async (t) => {
  const { life, request } = setup(t),
    v = await request('todo.create', { text: 'First', priority: false })
  await life.handle('todo.save', { id: v.id, priority: 4 })
  const saved = await request(
    'todo.update',
    { todo_id: v.id, patch: { text: 'Revised' } },
    { base_rev: v.rev },
  )
  assert.equal(saved.rev, 3)
  const clash = await request('todo.update', { todo_id: v.id, patch: { text: 'Stale' } }, { base_rev: v.rev })
  assert.ok(clash.conflict)
  assert.deepEqual(clash.conflicting_fields, ['text'])
  assert.equal(clash.server_version.text, 'Revised')
  assert.equal(clash.server_version.priority, true)
  const deleted = await request('todo.delete', { todo_id: v.id }, { base_rev: v.rev })
  assert.ok(deleted.conflict)
  assert.ok((await request('todo.delete', { todo_id: v.id }, { base_rev: saved.rev })).deleted)
})
test('Repeated operation id produces one mutation and one original receipt', async (t) => {
  const { request } = setup(t),
    op_id = randomUUID()
  const replies = await Promise.all(
    Array.from({ length: 10 }, () => request('todo.create', { text: 'same' }, { op_id })),
  )
  assert.equal(new Set(replies.map((r) => r.id)).size, 1)
  assert.equal(replies.filter((r) => r.deduped).length, 9)
  assert.equal((await request('sync.snapshot')).todos.length, 1)
  await assert.rejects(request('memory.create', { title: 'New' }, { op_id }), /invalid_op_id/)
})
test('Priority/due/completion normalized for iOS', async (t) => {
  const { request } = setup(t),
    due = Date.now() + 50000
  const { id, rev } = await request('todo.create', { text: 'Finish', priority: true, due })
  await request('todo.update', { todo_id: id, patch: { finished: true } }, { base_rev: rev })
  const todo = (await request('sync.snapshot')).todos[0]
  assert.equal(todo.priority, true)
  assert.ok(todo.finished)
  assert.equal(Date.parse(todo.due), due)
})
test('Token-bound completion proposal', async (t) => {
  const { request, life } = setup(t),
    r = await life.handle('todo.save', { text: 'Task', proposal: { signature: 's', reason: 'finished' } })
  await assert.rejects(
    request('todo.resolve_proposal', { todo_id: r.id, signature: 'x', accept: true }),
    /invalid_revision/,
  )
  await request('todo.resolve_proposal', { todo_id: r.id, signature: 's', accept: true })
  assert.ok((await request('sync.snapshot')).todos[0].finished)
})
test('Delta, cursor confirmation and privacy transition compact stale history', async (t) => {
  const { request, life } = setup(t),
    start = await request('sync.snapshot'),
    v = await request('memory.create', { title: 'Former public text' })
  const delta = await request('sync.delta', { since_seq: start.sync_cursor })
  assert.equal(delta.events[0].op, 'memory.create')
  assert.equal(delta.gap, false)
  await request('sync.ack', { cursor: delta.cursor })
  await assert.rejects(request('sync.ack', { cursor: 99999 }), /revision/)
  await life.handle('memory.save', { id: v.id, isPrivate: true })
  const later = await request('sync.delta', { since_seq: start.sync_cursor })
  assert.equal(later.gap, true)
  assert.ok(!JSON.stringify(later).includes('Former public text'))
})
test('Memory edits, bulk organization and merge', async (t) => {
  const { request } = setup(t)
  const r = await request('memory.create', { title: 'First', body: 'one' }),
    s = await request('memory.create', { title: 'Second', body: 'two' })
  await request('memory.update', { memory_id: r.id, patch: { body: 'updated' } }, { base_rev: r.rev })
  const stale = await request(
    'memory.update',
    { memory_id: r.id, patch: { body: 'outdated' } },
    { base_rev: r.rev },
  )
  assert.equal(stale.conflict, true)
  for (const action of ['pin', 'unpin', 'archive', 'unfreeze'])
    assert.equal((await request('memory.organize', { action, ids: [r.id, s.id] })).count, 2)
  await request('memory.organize', { action: 'merge', ids: [r.id, s.id] })
  const publicRows = await request('memory.list', { query: 'updated' })
  assert.equal(publicRows.memories.length, 1)
  assert.match(publicRows.memories[0].body, /two/)
})
test('Unsuccessful mixed bulk update is atomic', async (t) => {
  const { request, life } = setup(t)
  const r = await request('memory.create', { title: 'Shared' }),
    p = await life.handle('memory.save', { title: 'Hidden', isPrivate: true })
  await assert.rejects(request('memory.organize', { action: 'pin', ids: [r.id, p.id] }), /private_locked/)
  assert.equal((await request('memory.list')).memories[0].pinned, false)
})
test('Real chat and isolated sub-process, resend dedupe, delayed-work hold, pagination', async (t) => {
  const { request, chats } = setup(t),
    op_id = randomUUID()
  const body = { new_chat: true, text: 'hello', scope: 'selected' }
  assert.equal((await request('chat.send', body, { op_id, ts: Date.now() - 400000 })).needs_confirm, true)
  assert.equal(chats.running.size, 0)
  const { chat_id } = await request('chat.send', body, { op_id })
  assert.equal((await request('chat.send', body, { op_id })).deduped, true)
  await waitFor(() => chats.running.size === 0)
  const state = await request('chat.get', { chat_id, limit: 1 })
  assert.equal(state.has_more, true)
  assert.match(state.entries[0].text, /hello/)
  const prev = await request('chat.get', { chat_id, before_seq: state.entries[0].seq })
  assert.equal(prev.entries.length, 1)
  assert.equal(prev.entries[0].user, true)
})
for (const agent of ['codex', 'claude', 'antigravity', 'dsh']) {
  test(agent + ' Work access cap and pagination over synthetic agent', async (t) => {
    const { request, chats } = setup(t)
    const b = { agent, prompt: 'hello world', memory_scope: 'off' }
    await assert.rejects(request('work.launch', { ...b, access: 'fullAccess' }), /invalid_access/)
    const { session_id } = await request('work.launch', b)
    await waitFor(() => chats.running.size === 0)
    const page = await request('work.stream', { session_id, direction: 'hydrate', limit: 1 })
    assert.equal(page.has_older, true)
    assert.match(page.lines[0].text, /hello world/)
    const rest = await request('work.stream', { session_id, direction: 'older', seq: page.oldest_seq })
    assert.equal(rest.lines[0].mine, true)
    const diff = await request('work.stream', { session_id, direction: 'after', seq: 1 })
    assert.equal(diff.lines.length, 1)
  })
}
test('Mobile Work answers question and resumes exactly once', async (t) => {
  const { request, chats } = setup(t)
  const { session_id } = await request('work.launch', {
    agent: 'codex',
    prompt: '模拟提问',
    memory_scope: 'off',
  })
  await waitFor(() => chats.running.get(session_id)?.m.question)
  const gates = (await request('work.list')).work_sessions[0].gates
  assert.equal(gates.length, 1)
  await request('work.answer_gate', { session_id, gate_id: gates[0].id, choice: '继续' })
  await waitFor(() => !chats.running.size)
  const page = await request('work.stream', { session_id })
  assert.match(page.lines.at(-1).text, /选择：继续/)
})
for (const [op, body] of [
  ['memory.create', { title: 'Secret', is_private: true }],
  ['memory.unlock_private', {}],
  ['memory.list', { include_private: true }],
  ['chat.send', { scope: 'full', new_chat: true, text: 'a' }],
  ['chat.send', { new_chat: true, text: 'a', attachments: ['c:/foo'] }],
  ['work.launch', { agent: 'codex', prompt: 'a', memory_scope: 'all' }],
  ['work.launch', { agent: 'dsh', access: 'danger', prompt: 'a' }],
  ['dream.trigger', { kind: 'daily' }],
  ['sync.ack', { cursor: -1 }],
  ['unknown', {}],
]) {
  test('Refuse ' + op + ' ' + Object.keys(body).join('/'), async (t) => {
    await assert.rejects(setup(t).request(op, body))
  })
}
for (const rate of [16000, 24000]) {
  test('PCM ' + rate + 'Hz barge-in drops late frames and stale transcripts', async () => {
    const calls = [],
      events = [],
      peer = { deviceId: randomUUID() }
    const getVoice = () => ({
      openMobile: async (opts) => {
        const rec = { ...opts, audio: [], closed: false }
        calls.push(rec)
        return {
          write: (b) => rec.audio.push(b),
          close: () => {
            rec.closed = true
          },
        }
      },
    })
    const voice = createVoiceSessions({
      getVoice,
      store: {},
      deviceFor: () => true,
      chats: { create: () => ({ id: randomUUID() }) },
      send: (p, k, op, body) => events.push({ op, body }),
    })
    const start = voice.start(peer, { sample_rate: rate }),
      id = start.voice_session_id
    await waitFor(() => calls.length === 1)
    const b = { voice_session_id: id, turn_id: 1, seq: 1, pcm_b64: Buffer.alloc(640).toString('base64') }
    assert.ok(voice.handle(peer, 'voice.audio_up', b).ok)
    assert.equal(calls[0].audio.length, 1)
    assert.ok(voice.handle(peer, 'voice.audio_up', b).dropped)
    assert.throws(() => voice.handle({}, 'voice.audio_up', b))
    calls[0].send({ type: 'pcm', pcm: Buffer.alloc(12400) })
    assert.equal(events.filter((e) => e.op === 'voice.audio_down').length, 2)
    voice.handle(peer, 'voice.barge_in', { voice_session_id: id, new_turn_id: 2 })
    assert.ok(calls[0].closed)
    calls[0].send({ type: 'transcript', role: 'assistant', text: 'STALE' })
    assert.ok(!JSON.stringify(events).includes('STALE'))
    assert.ok(voice.handle(peer, 'voice.audio_up', b).dropped)
    await waitFor(() => calls.length === 2)
    calls[1].send({ type: 'transcript', role: 'user', text: 'NEW', final: true })
    assert.equal(events.at(-1).body.turn_id, 2)
    voice.handle(peer, 'voice.hangup', b)
    assert.ok(calls[1].closed)
    assert.throws(() => voice.handle(peer, 'voice.audio_up', b))
  })
}
test('RTC mobile final transcripts persist once in the paired chat, even after keep-background', async (t) => {
  const { services, store } = setup(t)
  let child,
    closed = 0
  const voice = createVoiceSessions({
    ...services,
    send: () => {},
    getVoice: () => ({
      openMobile: async (opts) => {
        child = opts
        return { write: () => {}, close: () => closed++ }
      },
    }),
  })
  t.after(() => voice.close())
  const peer = { deviceId: services.deviceFor()?.id || randomUUID() }
  const start = voice.start(peer, { engine: 'codex' })
  await waitFor(() => child)
  child.send({ type: 'transcript', role: 'user', text: 'partial', final: false })
  child.send({ type: 'transcript', role: 'user', text: 'Mobile question', final: true })
  voice.handle(peer, 'voice.hangup', { voice_session_id: start.voice_session_id, keep_background_turn: true })
  assert.equal(closed, 0)
  peer.closed = true
  voice.close(peer)
  child.send({ type: 'transcript', role: 'assistant', text: 'Mobile answer', final: true })
  child.send({ type: 'transcript', role: 'assistant', text: 'Stale answer', final: true })
  const rows = store.history(start.chat_id)
  assert.deepEqual(
    rows.map((m) => m.content),
    ['Mobile question', 'Mobile answer'],
  )
  assert.ok(rows.every((m) => m.mobile && m.voice))
  assert.equal(closed, 1)
})
test('Revocation immediately cancels a detached mobile voice task', async () => {
  const peer = { deviceId: randomUUID() }
  let producer,
    closed = 0
  const voice = createVoiceSessions({
    deviceFor: () => true,
    send: () => {},
    chats: { create: () => ({ id: randomUUID() }) },
    getVoice: () => ({
      openMobile: async (opts) => {
        producer = opts
        return { write: () => {}, close: () => closed++ }
      },
    }),
  })
  const start = voice.start(peer, { engine: 'codex' })
  await waitFor(() => producer)
  producer.send({ type: 'transcript', role: 'user', text: 'pending', final: true })
  voice.handle(peer, 'voice.hangup', { voice_session_id: start.voice_session_id, keep_background_turn: true })
  voice.revoke(peer.deviceId)
  assert.equal(closed, 1)
})
test('Late producer opening after barge-in cannot replace the current voice session', async () => {
  const children = [],
    peer = { deviceId: randomUUID() }
  const voice = createVoiceSessions({
    deviceFor: () => true,
    send: () => {},
    chats: { create: () => ({ id: randomUUID() }) },
    getVoice: () => ({ openMobile: (opts) => new Promise((resolve) => children.push({ opts, resolve })) }),
  })
  const { voice_session_id } = voice.start(peer, { engine: 'local' })
  await waitFor(() => children.length === 1)
  voice.handle(peer, 'voice.barge_in', { voice_session_id, new_turn_id: 2 })
  await waitFor(() => children.length === 2)
  let stale = false,
    input = 0
  children[1].resolve({ write: () => input++, close: () => {} })
  children[0].resolve({
    close: () => {
      stale = true
    },
  })
  await waitFor(() => stale)
  voice.handle(peer, 'voice.audio_up', { voice_session_id, turn_id: 2, seq: 0, pcm_b64: 'AAAAAA==' })
  assert.equal(input, 1)
  voice.close()
})
test('Secret questions are never offered as mobile Work gates', async (t) => {
  const { request, chats } = setup(t)
  const c = chats.create({ work: true, agent: 'codex' })
  chats.running.set(c.id, {
    c,
    m: {
      id: randomUUID(),
      question: {
        requestId: 'secret',
        questions: [{ id: 'token', secret: true, question: 'Hidden prompt' }],
      },
    },
  })
  try {
    const reply = await request('work.list')
    assert.doesNotMatch(JSON.stringify(reply), /Hidden prompt/)
    await assert.rejects(
      request('work.answer_gate', { session_id: c.id, gate_id: 'secret/token', choice: 'x' }),
      /not_found/,
    )
  } finally {
    chats.running.delete(c.id)
  }
})

async function pushFixture(t, respond) {
  const { phone } = setup(t, true)
  const { device } = await connect(t, phone)
  const server = http.createServer((req, res) => {
    req.on('error', () => {})
    req.resume()
    req.on('end', () => respond?.(req, res))
  })
  server.on('upgrade', (_, socket) => socket.destroy())
  await listenPhoneHTTP(server)
  const relay = 'http://127.0.0.1:' + server.address().port
  t.after(() => {
    server.closeAllConnections()
    server.close()
  })
  await phone.handle('configure', { enabled: true, relay, token: 'synthetic-only' })
  if (!respond) await new Promise((resolve) => server.close(resolve))
  return { phone, device, id: device.id, push: () => phone.handle('push', { id: device.id }) }
}
test('closed relay loopback port returns a safe connection-refused diagnostic', async (t) => {
  const { push } = await pushFixture(t)
  await assert.rejects(push(), { message: 'relay_refused' })
})
test('a relay that drops a submitted POST yields unknown delivery and no retransmission', async (t) => {
  let posted = 0
  const { push } = await pushFixture(t, (req) => {
    posted++
    req.socket.destroy()
  })
  await assert.rejects(push(), { message: 'relay_unknown' })
  assert.equal(posted, 1)
})
for (const [status, reason] of [
  [401, 'relay_auth'],
  [429, 'relay_rate'],
  [503, 'relay_server'],
  [307, 'relay_redirect'],
  [200, 'relay_response'],
]) {
  test('relay returns a sanitized error for HTTP ' + status, async (t) => {
    let posts = 0
    const { push } = await pushFixture(t, (req, res) => {
      posts++
      res.writeHead(status, { Location: '/should-not-follow' })
      res.end('sensitive diagnostic must not be reflected')
    })
    await assert.rejects(push(), { message: reason })
    assert.equal(posts, 1)
  })
}
for (const action of ['revoke', 'cancelPush', 'configure']) {
  test(
    'a stalled relay does not block status, pairing cancellation or ' + action,
    { timeout: 5000 },
    async (t) => {
      let posts = 0
      const { phone, push, id } = await pushFixture(t, () => {
        posts++
      })
      await phone.handle('pair')
      const pending = push()
      pending.catch(() => {})
      await waitFor(() => posts === 1)
      const status = await phone.handle('status')
      assert.equal(status.devices[0].pushing, true)
      assert.equal((await phone.handle('cancel')).qr, null)
      await assert.rejects(push(), { message: 'busy' })
      await phone.handle(action, action === 'configure' ? { enabled: false } : { id })
      await assert.rejects(pending, { message: 'relay_cancelled' })
      assert.equal(posts, 1)
      const result = await phone.handle('status')
      assert.equal(
        result.devices.some((d) => d.pushing),
        false,
      )
      if (action === 'revoke') assert.equal(result.devices.length, 0)
    },
  )
}
test('same mobile op_id after uncertain relay delivery never repeats the POST', async (t) => {
  let posts = 0
  const { phone, device } = await pushFixture(t, (req, res) => {
    posts++
    res.writeHead(200, { 'Content-Length': 120 })
    res.write('{"ok":true')
    setImmediate(() => req.socket.destroy())
  })
  const socketForPhone = await socket(t, (await phone.handle('status')).lan)
  const hello = device.next(true)
  socketForPhone.write(hello.hello)
  const cipher = hello.agreed(await socketForPhone.next())
  const op_id = randomUUID()
  for (const expected of ['relay_unknown', 'busy']) {
    const id = randomUUID()
    socketForPhone.write(cipher.seal({ kind: 'req', id, op: 'push.test', op_id, body: {} }))
    const reply = cipher.open(await socketForPhone.next())
    assert.equal(reply.id, id)
    assert.equal(reply.body.error, expected)
  }
  assert.equal(posts, 1)
})

test('loopback HTTP fixture rebinds only when Fetch rejects a random port, before any relay traffic', async () => {
  const { EventEmitter } = require('node:events')
  const ports = [10080, 23456]
  const server = new EventEmitter()
  let binds = 0,
    closed = 0
  server.listen = (port, host) => {
    assert.equal(host, '127.0.0.1')
    assert.equal(port, 0)
    binds++
    queueMicrotask(() => server.emit('listening'))
  }
  server.address = () => ({ port: ports[binds - 1] })
  server.close = (done) => {
    closed++
    done()
  }
  assert.equal(await listenPhoneHTTP(server), 23456)
  assert.equal(binds, 2)
  assert.equal(closed, 1)
})

test('the loopback allocator closes every rejected listener, bounds retries and propagates unrelated failures', async (t) => {
  const { EventEmitter } = require('node:events')
  const server = new EventEmitter()
  let attempts = 0,
    closed = 0
  server.listen = () => {
    attempts++
    queueMicrotask(() => server.emit('listening'))
  }
  server.address = () => ({ port: 10080 })
  server.close = (done) => {
    closed++
    done()
  }
  await assert.rejects(listenPhoneHTTP(server), /Fetch-compatible/)
  assert.equal(attempts, 12)
  assert.equal(closed, attempts)
  t.mock.method(globalThis, 'fetch', async () => {
    throw Error('Unexpected transport failure')
  })
  await assert.rejects(listenPhoneHTTP(server), /Unexpected transport failure/)
  assert.equal(attempts, 13)
  assert.equal(closed, attempts)
})
