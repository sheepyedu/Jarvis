import assert from 'node:assert/strict'
import { generateKeyPairSync, verify } from 'node:crypto'
import { connect, createServer } from 'node:http2'
import { test } from 'node:test'
import { TTL } from '../server/push.mjs'
import { Apns } from '../server/apns.mjs'
import { WebApns } from '../cloudflare/src/apns.mjs'
import { PushRooms } from '../server/memory.mjs'
import { auth, DEVICE, fixture, OTHER, push, RID, RID2, token } from './wire.mjs'

const key = { rid: RID, device_id: DEVICE }
const register = { ...key, device_token: 'abc123', host_secret_hash: 'f'.repeat(64) }
const send = { ...key, enc: 'YWJjZGVm', fallback_body: 'NEVER-PASS-THIS', fallback_title: 'private', sandbox: true }

test('readiness and bilingual setup page are public and contain no secret or query string', async t => {
  const { base } = await fixture(t, { env: { RELAY_ACCESS_TOKEN: token, RELAY_DOMAIN: 'relay.example.com' } })
  const health = await fetch(base + '/health')
  assert.equal(health.status, 200)
  assert.equal(health.headers.get('cache-control'), 'no-store')
  const info = await health.json()
  assert.deepEqual(info, { ok: true, service: 'jarvis-relay', version: '1.0.0', apnsMode: 'queue', uptimeSec: info.uptimeSec })
  assert.ok(Number.isInteger(info.uptimeSec) && info.uptimeSec >= 0 && info.uptimeSec < 60)
  const html = await (await fetch(base + '/?code=PAIR_SECRET')).text()
  for (const text of ['https://relay.example.com', '服务就绪', 'Ready', 'Zero-knowledge', 'queue', 'Node.js']) assert.ok(html.includes(text))
  assert.ok(!html.includes(token) && !html.includes('PAIR_SECRET'))
  assert.equal((await fetch(base + '/unknown')).status, 404)
  assert.equal((await fetch(base + '/v1/push/send')).status, 405)
})

test('registration pins a room owner on first use, rejects missing or changed proof and allows token rotation', async t => {
  const { base } = await fixture(t)
  assert.equal((await push(base, 'register', { ...key, device_token: 'abc' })).status, 401)
  const first = await push(base, 'register', register)
  assert.deepEqual(first, { status: 200, body: { ok: true } })
  assert.equal((await push(base, 'register', { ...register, device_token: 'changed' })).status, 200)
  assert.equal((await push(base, 'register', { ...register, host_secret_hash: RID })).status, 403)
  assert.equal((await push(base, 'register', { ...register, host_secret_hash: RID, rid: RID2 })).status, 200)
})

test('configured Bearer protects all v1 push routes, accepts registration without a host proof', async t => {
  const { base } = await fixture(t, { env: { RELAY_ACCESS_TOKEN: token } })
  for (const [action, data] of [['register', register], ['send', send], ['pending', key]]) {
    assert.equal((await push(base, action, data)).status, 401)
    assert.equal((await push(base, action, data, { authorization: 'Bearer ' + token + 'x' })).status, 401)
    assert.equal((await push(base, action, { ...data, host_secret_hash: undefined }, auth)).status, 200)
  }
})

test('push validates rid, UUID, opaque fields, raw size and encoding without echoing bad inputs', async t => {
  const { base } = await fixture(t)
  for (const extra of [
    { rid: RID.toUpperCase() }, { device_id: 'not-uuid' }, { enc: '' }, { enc: 'padded=' },
    { enc: 'A'.repeat(3001) }, { enc: ['array'] }, { sandbox: 'false' },
  ]) {
    assert.deepEqual(await push(base, 'send', { ...send, ...extra }), { status: 400, body: { ok: false } })
  }
  assert.equal((await push(base, 'register', { ...register, device_token: '../bad' })).status, 400)
  assert.equal((await push(base, 'pending', { ...key, device_id: 'a' })).status, 400)
  assert.equal((await push(base, 'send', { ...send, enc: 'a'.repeat(3000) })).status, 200)
  assert.equal((await push(base, 'send', { ...send, enc: 'a'.repeat(9000) })).status, 413)
  assert.equal((await fetch(base + '/v1/push/send', { method: 'POST', body: '{bad' })).status, 400)
  const body = new ReadableStream({ start(c) { c.enqueue(new Uint8Array(8200)); c.close() } })
  assert.equal((await fetch(base + '/v1/push/send', { method: 'POST', duplex: 'half', body })).status, 413)
})

for (const mode of ['mock', 'queue']) {
  test(mode + ': 100-item FIFO cap, 24h boundary, room and device isolation, atomic concurrent drain', async t => {
    let now = 100000
    const { base } = await fixture(t, { env: { APNS_MODE: mode }, now: () => now })
    await push(base, 'register', register)
    const records = []
    for (let i = 0; i < 105; i++) {
      const enc = 'box_' + i
      const { status, body } = await push(base, 'send', { ...send, enc })
      assert.equal(status, 200)
      assert.deepEqual(body, { ok: true, delivered: 'queued', mode, id: body.id })
      assert.match(body.id, /^[a-f0-9-]{36}$/)
      records.push({ id: body.id, device_id: DEVICE, enc })
    }
    await push(base, 'send', { ...send, device_id: OTHER })
    await push(base, 'send', { ...send, rid: RID2 })
    now += TTL - 1
    const two = await Promise.all([push(base, 'pending', key), push(base, 'pending', key)])
    assert.deepEqual(two.map(r => r.body.items.length).sort((a, b) => a - b), [0, 100])
    assert.deepEqual(two.flatMap(r => r.body.items), records.slice(-100))
    assert.equal((await push(base, 'pending', { ...key, device_id: OTHER })).body.items.length, 1)
    await push(base, 'send', { ...send, rid: RID2, enc: 'recent' })
    now++
    assert.deepEqual((await push(base, 'pending', { ...key, rid: RID2 })).body.items.map(i => i.enc), ['recent'])
    assert.deepEqual((await push(base, 'pending', key)).body, { ok: true, items: [] })
  })
}

test('in-memory sweeper physically deletes expired items without a client drain', async t => {
  const store = new PushRooms()
  const { base } = await fixture(t, { push: store, now: () => 123 })
  await push(base, 'send', send)
  await store.sweep(122 + TTL)
  assert.equal(store.stores.size, 1)
  await store.sweep(123 + TTL)
  assert.equal(store.stores.size, 0)
})

const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' })
const env = {
  APNS_MODE: 'apns', APNS_KEY_PEM: privateKey.export({ format: 'pem', type: 'pkcs8' }),
  APNS_TEAM_ID: 'TESTTEAM01', APNS_KEY_ID: 'TESTKEY001', APNS_BUNDLE_ID: 'local.jarvis.mobile',
}

function verifyJWT(jwt, iat) {
  const [header, claims, signature] = jwt.split('.')
  const decode = part => JSON.parse(Buffer.from(part, 'base64url'))
  assert.deepEqual(decode(header), { alg: 'ES256', kid: env.APNS_KEY_ID })
  assert.deepEqual(decode(claims), { iss: env.APNS_TEAM_ID, iat })
  const sig = Buffer.from(signature, 'base64url')
  assert.equal(sig.length, 64)
  assert.ok(verify('sha256', Buffer.from(header + '.' + claims),
    { key: publicKey, dsaEncoding: 'ieee-p1363' }, sig))
}

test('Node and Worker JWTs verify with P-256, cache for 50 minutes and refresh at the boundary', async () => {
  for (const sender of [new Apns(env), new WebApns(env)]) {
    const first = await sender.jwt(12345678)
    verifyJWT(first, 12345678)
    assert.equal(await sender.jwt(12345678 + 2999), first)
    const second = await sender.jwt(12345678 + 3000)
    assert.notEqual(second, first)
    verifyJWT(second, 12345678 + 3000)
  }
  assert.throws(() => new Apns({ ...env, APNS_KEY_PEM: 'bad' }))
  await assert.rejects(new WebApns({ ...env, APNS_KEY_PEM: 'bad' }).ready())
})

function checkApple(body, headers, id) {
  assert.deepEqual(JSON.parse(body), {
    aps: { alert: { title: 'MemoraX Work', body: '有新的进展，点击查看' }, 'mutable-content': 1, sound: 'default', category: 'JARVIS_UPDATE' },
    jarvis_v: 1, device_id: DEVICE, enc: send.enc,
  })
  assert.ok(!body.includes(send.fallback_body) && !body.includes(send.fallback_title))
  assert.equal(headers['apns-topic'], env.APNS_BUNDLE_ID)
  assert.equal(headers['apns-push-type'], 'alert')
  assert.equal(headers['apns-priority'], '10')
  assert.equal(headers['apns-id'], id)
  assert.match(headers.authorization, /^bearer /)
  const jwt = headers.authorization.slice(7)
  const { iat } = JSON.parse(Buffer.from(jwt.split('.')[1], 'base64url'))
  assert.ok(Math.abs(Date.now() / 1000 - iat) < 10)
  verifyJWT(jwt, iat)
}

test('real loopback HTTP/2 POST to APNs stub: both origins, generic payload and sanitized rejection', async t => {
  const stub = createServer()
  const requests = []
  const origins = []
  let status = 200
  stub.on('stream', (stream, headers) => {
    let body = ''
    stream.setEncoding('utf8')
    stream.on('data', chunk => { body += chunk })
    stream.on('end', () => {
      requests.push({ headers, body })
      stream.respond({ ':status': status })
      stream.end(status === 200 ? '' : 'APNS_PRIVATE_FAILURE')
    })
  })
  await new Promise(resolve => stub.listen(0, '127.0.0.1', resolve))
  const sender = new Apns(env, origin => {
    origins.push(origin)
    return connect('http://127.0.0.1:' + stub.address().port)
  })
  t.after(() => { sender.close(); stub.close() })
  const { base } = await fixture(t, { env, sender })
  assert.equal((await push(base, 'send', send)).status, 404)
  await push(base, 'register', register)
  for (const sandbox of [true, false]) {
    const response = await push(base, 'send', { ...send, sandbox })
    assert.equal(response.status, 200)
    assert.equal(response.body.delivered, 'apns')
    const { body, headers } = requests.at(-1)
    assert.equal(headers[':method'], 'POST')
    assert.equal(headers[':path'], '/3/device/abc123')
    checkApple(body, headers, response.body.id)
  }
  assert.deepEqual(origins, ['https://api.sandbox.push.apple.com', 'https://api.push.apple.com'])
  status = 410
  assert.deepEqual(await push(base, 'send', send), { status: 502, body: { ok: false } })
  assert.equal(origins.length, 2)
})

test('Worker fetch sends the same APNs request, forbids redirects and handles a provider error', async () => {
  const calls = []
  const sender = new WebApns(env, async (url, options) => {
    calls.push({ url, options })
    return new Response('', { status: calls.length <= 2 ? 200 : 403 })
  })
  const data = { ...send, id: DEVICE, device_token: register.device_token }
  for (const sandbox of [true, false]) {
    await sender.send({ ...data, sandbox })
    const { url, options } = calls.at(-1)
    assert.equal(url, 'https://api.' + (sandbox ? 'sandbox.' : '') + 'push.apple.com/3/device/abc123')
    assert.equal(options.redirect, 'error')
    assert.equal(options.method, 'POST')
    checkApple(options.body, options.headers, DEVICE)
  }
  await assert.rejects(sender.send(data), { status: 502 })
})
