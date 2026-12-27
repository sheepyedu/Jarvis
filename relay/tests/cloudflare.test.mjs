import assert from 'node:assert/strict'
import { test } from 'node:test'
import { serialize } from 'node:v8'
import { edgeFetch } from '../cloudflare/src/edge.mjs'
import { HibernatingRoom } from '../cloudflare/src/hibernation.mjs'
import { TTL } from '../server/push.mjs'
import { auth, DEVICE, fixture, push, RID, RID2, token } from './wire.mjs'

class MockSocket {
  readyState = 1
  received = []
  serializeAttachment(value) {
    assert.ok(serialize(value).byteLength <= 2048)
    this.meta = structuredClone(value)
  }
  deserializeAttachment() { return structuredClone(this.meta) }
  send(data) { this.peer.received.push(data) }
  close(code) { this.closeCode = code; this.readyState = 3 }
  read() { return JSON.parse(this.received.shift()) }
}
class MockPair {
  constructor() {
    this[0] = new MockSocket()
    this[1] = new MockSocket()
    this[0].peer = this[1]
    this[1].peer = this[0]
  }
}

// Independent in-memory DO transactions, including the alarm and KV limits.
class MockStorage {
  map = new Map()
  alarm = null
  lock = Promise.resolve()
  get(key) {
    return structuredClone(Array.isArray(key)
      ? new Map(key.map(id => [id, this.map.get(id)])) : this.map.get(key))
  }
  transaction(fn) {
    const run = this.lock.then(async () => {
      const copy = structuredClone(this.map)
      let alarm = this.alarm
      const result = await fn({
        get: id => this.get(id),
        put: (id, value) => {
          assert.ok(serialize(value).length < 128 * 1024)
          copy.set(id, structuredClone(value))
        },
        delete: ids => { for (const id of [ids].flat()) copy.delete(id) },
        list: ({ prefix }) => new Map([...copy].filter(([id]) => id.startsWith(prefix))),
        getAlarm: () => alarm,
        setAlarm: value => { alarm = value },
        deleteAlarm: () => { alarm = null },
      })
      this.map = copy
      this.alarm = alarm
      return result
    })
    this.lock = run.then(() => {}, () => {})
    return run
  }
}

function worker(t, vars = {}) {
  const logs = []
  t.mock.method(console, 'log', value => logs.push(value))
  const Original = globalThis.Response
  const originalPair = globalThis.WebSocketPair
  globalThis.WebSocketPair = MockPair
  globalThis.Response = class extends Original {
    constructor(body, init) {
      if (init?.status === 101) return { status: 101, webSocket: init.webSocket }
      super(body, init)
    }
  }
  t.after(() => {
    globalThis.Response = Original
    if (originalPair) globalThis.WebSocketPair = originalPair
    else delete globalThis.WebSocketPair
  })
  const rooms = new Map()
  const env = { ...vars, ROOMS: {
    idFromName: name => name,
    get(name) {
      if (!rooms.has(name)) {
        const sockets = []
        const ctx = {
          storage: new MockStorage(),
          getWebSockets: () => sockets.filter(s => s.readyState === 1),
          acceptWebSocket: socket => { sockets.push(socket) },
        }
        rooms.set(name, {
          ctx, room: new HibernatingRoom(ctx, env),
          wake() { this.room = new HibernatingRoom(ctx, env) },
          fetch(request) {
            assert.equal(request.headers.get('authorization'), null)
            assert.equal(request.url.includes(RID), false)
            return this.room.fetch(request)
          },
        })
      }
      return rooms.get(name)
    },
  } }
  const fetchWorker = request => edgeFetch(request, env)
  async function ws(role, conn = '', rid = RID, headers = {}) {
    const result = await fetchWorker(new Request('https://relay.test/v1/ws?' + new URLSearchParams({ role, conn, rid }),
      { headers: { Upgrade: 'websocket', ...headers } }))
    return result.webSocket || result.status
  }
  return { fetchWorker, ws, rooms, logs }
}

test('Cloudflare edge and Node enforce identical validation and protected health/queue semantics', async t => {
  const env = { RELAY_ACCESS_TOKEN: token, APNS_MODE: 'mock' }
  const { base } = await fixture(t, { env })
  const { fetchWorker, ws } = worker(t, env)
  const health = await (await fetchWorker(new Request('https://relay.test/health'))).json()
  assert.equal(health.apnsMode, 'mock')
  assert.ok(health.uptimeSec < 60)
  const page = await (await fetchWorker(new Request('https://relay.test/?code=SECRET'))).text()
  assert.ok(page.includes('https://relay.test') && !page.includes('SECRET'))
  assert.equal(await ws('host'), 401)
  assert.equal(await ws('host', '', 'bad', auth), 400)
  const key = { rid: RID, device_id: DEVICE }
  for (const [op, value, headers] of [
    ['register', { ...key, device_token: 'apple' }, {}], ['register', { ...key, device_token: 'apple' }, auth],
    ['send', { ...key, enc: 'opaque' }, {}], ['send', { ...key, enc: '!' }, auth],
    ['send', { ...key, enc: 'opaque' }, auth], ['pending', key, {}], ['pending', key, auth], ['pending', key, auth],
  ]) {
    const actual = await push(fetchWorker, op, value, headers)
    const expected = await push(base, op, value, headers)
    for (const { body } of [actual, expected]) {
      if (body.id) { assert.match(body.id, /^[0-9a-f-]{36}$/); delete body.id }
      for (const item of body.items || []) delete item.id
    }
    assert.deepEqual(actual, expected)
  }
})

test('hibernating DO: isolation, direct/broadcast, host replacement, disconnect, errors, binary and size cap', async t => {
  const { ws, rooms } = worker(t)
  const host = await ws('host')
  const [main] = rooms.values()
  const phone = await ws('client', 'phone')
  const tablet = await ws('client', 'tablet')
  const outside = await ws('host', '', RID2)
  assert.equal(rooms.size, 2)
  assert.equal(await ws('client', 'phone'), 409)
  assert.deepEqual(host.read(), { t: 'relay_status', host_online: true, clients: 0 })
  assert.deepEqual(phone.read(), host.read())
  assert.deepEqual(host.read(), tablet.read())
  assert.equal(phone.read().clients, 2)
  assert.equal(outside.read().clients, 0)
  main.wake()
  main.room.webSocketMessage(phone.peer, '{"to":"host","client_id":"tablet","frame":{"ct":"CANARY_CT_SAMPLE"}}')
  assert.deepEqual(host.read(), { cid: 'phone', frame: { ct: 'CANARY_CT_SAMPLE' } })
  assert.equal(serialize(phone.peer.meta).includes('CANARY_CT_SAMPLE'), false)
  main.room.webSocketMessage(host.peer, '{"to":"tablet","frame":{"t":"server_hello"}}')
  assert.deepEqual(tablet.read(), { t: 'server_hello' })
  assert.equal(phone.received.length, 0)
  const bytes = new TextEncoder().encode('{"to":"*","frame":{"ct":"ciphertext"}}')
  main.room.webSocketMessage(host.peer, bytes.buffer)
  for (const peer of [phone, tablet]) assert.equal(Buffer.from(peer.received.shift()).toString(), '{"ct":"ciphertext"}')
  const next = await ws('host')
  assert.equal(host.peer.closeCode, 1000)
  main.room.webSocketClose(host.peer, 1000)
  main.wake()
  for (const p of [phone, tablet, next]) assert.deepEqual(p.read(), { t: 'relay_status', clients: 2, host_online: true })
  main.room.webSocketMessage(host.peer, '{"to":"*","frame":{"ct":"stale"}}')
  main.room.webSocketError(tablet.peer)
  assert.equal(tablet.peer.closeCode, 1011)
  assert.equal(phone.read().clients, 1)
  assert.equal(next.read().clients, 1)
  main.room.webSocketMessage(phone.peer, new ArrayBuffer(512 * 1024 + 1))
  assert.equal(phone.peer.closeCode, 1009)
  assert.equal(next.read().clients, 0)
  assert.equal(outside.received.length, 0)
})

test('DO keeps its sliding window across hibernation and enforces eight clients', async t => {
  const { ws, rooms } = worker(t)
  const p = await ws('client')
  for (let i = 1; i < 8; i++) await ws('client')
  assert.equal(await ws('client'), 429)
  const [main] = rooms.values()
  const fixed = Date.now()
  t.mock.method(Date, 'now', () => fixed)
  for (let i = 0; i < 240; i++) {
    if (!(i % 20)) main.wake()
    main.room.webSocketMessage(p.peer, '{}')
  }
  assert.equal(p.peer.readyState, 1)
  main.wake()
  main.room.webSocketMessage(p.peer, '{}')
  assert.equal(p.peer.closeCode, 1008)
})

test('a closed host that wakes a sleeping DO still triggers the offline broadcast', async t => {
  const { ws, rooms } = worker(t)
  const host = await ws('host')
  const client = await ws('client')
  assert.equal(client.read().host_online, true)
  host.peer.readyState = 3
  const [main] = rooms.values()
  main.wake()
  main.room.webSocketClose(host.peer, 1006)
  assert.deepEqual(client.read(), { t: 'relay_status', host_online: false, clients: 1 })
})

test('a failed status write during join cannot follow a fresh offline status with stale online data', async t => {
  const { ws } = worker(t)
  const host = await ws('host')
  const phone = await ws('client', 'phone')
  phone.read()
  host.peer.send = () => { throw new Error('Disconnected during broadcast') }
  const tablet = await ws('client', 'tablet')
  assert.equal(host.peer.closeCode, 1011)
  for (const client of [phone, tablet]) {
    assert.deepEqual(client.received.map(value => JSON.parse(value)), [
      { t: 'relay_status', host_online: false, clients: 2 },
    ])
  }
})

test('DO storage: 100 full-size items, no raw canaries, rehydration, alarm expiry and rescheduling', async t => {
  const { fetchWorker, rooms, logs } = worker(t)
  const key = { rid: RID, device_id: DEVICE }
  const device_token = 'DEVICE_TOKEN_CANARY_893485'
  const host_secret_hash = 'e'.repeat(64)
  let now = 1700000000000
  t.mock.method(Date, 'now', () => now)
  assert.equal((await push(fetchWorker, 'register', { ...key, device_token, host_secret_hash })).status, 200)
  const [main] = rooms.values()
  const box = 'PAYLOAD_CANARY_7915'.padEnd(3000, 'z')
  for (let i = 0; i < 101; i++) {
    const r = await push(fetchWorker, 'send', { ...key, enc: box, fallback_title: 'FALLBACK_CANARY' })
    assert.equal(r.status, 200)
  }
  const { storage } = main.ctx
  assert.equal(storage.alarm, now + TTL)
  assert.equal([...storage.map.values()].find(Array.isArray).length, 100)
  assert.equal(storage.map.size, 103)
  const snapshot = serialize([[...rooms.keys()], storage.map, logs])
  for (const value of [RID, DEVICE, host_secret_hash, device_token, 'PAYLOAD_CANARY_7915', 'FALLBACK_CANARY']) {
    assert.equal(snapshot.includes(value), false)
  }
  main.wake()
  now += 20
  await push(fetchWorker, 'send', { ...key, enc: 'last' })
  now += TTL - 20
  await main.room.alarm()
  assert.equal(storage.alarm, now + 20)
  assert.equal(storage.map.size, 4)
  main.wake()
  const pending = await push(fetchWorker, 'pending', key)
  assert.deepEqual(pending.body.items.map(i => i.enc), ['last'])
  now += 20
  await main.room.alarm()
  assert.equal(storage.alarm, null)
  assert.equal(storage.map.size, 2)
})
