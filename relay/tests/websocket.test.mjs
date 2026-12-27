import assert from 'node:assert/strict'
import { test } from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'
import { MAX_BYTES } from '../server/protocol.mjs'
import { allowed, rateWindow } from '../server/routing.mjs'
import { auth, closePayload, encode, fixture, RID, RID2, token, upgrade } from './wire.mjs'

async function pair(t, options) {
  const { ws } = await fixture(t, options)
  const host = await ws('host')
  await host.online(true, 0)
  const phone = await ws('client', 'phone')
  await host.online(true, 1)
  await phone.online(true, 1)
  return { host, phone }
}

test('RFC 6455: fragmented UTF-8 across byte boundaries, interleaved control, empty continuation', async t => {
  const { host, phone } = await pair(t)
  const bytes = Buffer.from('{"t":"hello","device_name":"测试🚀"}')
  const split = bytes.indexOf(Buffer.from('🚀')) + 1
  const data = Buffer.concat([
    encode(1, bytes.subarray(0, split), { fin: false }), encode(9, 'howdy'),
    encode(0, '', { fin: false }), encode(0, bytes.subarray(split)), encode(9, ''),
  ])
  for (const byte of data) phone.socket.write(Buffer.of(byte))
  assert.deepEqual(await phone.next(), { opcode: 10, payload: Buffer.from('howdy') })
  assert.deepEqual(await phone.next(), { opcode: 10, payload: Buffer.alloc(0) })
  assert.deepEqual(await host.json(), { cid: 'phone', frame: JSON.parse(bytes) })
})

test('RFC 6455: binary JSON, raw binary round trip and an exact 64-bit sequence', async t => {
  const { host, phone } = await pair(t)
  const inner = '{"t":"enc","seq":18446744073709551614,"ct":"}\\\\\\" ,{😃"}'
  const packet = '{"client_id":"fake","to":"host","frame":' + inner + '}'
  phone.socket.write(encode(2, packet))
  assert.deepEqual(await host.next(), { opcode: 2, payload: Buffer.from('{"cid":"phone","frame":' + inner + '}') })
  host.socket.write(encode(2, '{"to":"phone","frame":' + inner + '}'))
  assert.deepEqual(await phone.next(), { opcode: 2, payload: Buffer.from(inner) })
  const opaque = Buffer.from([255, 1, 18, 230, 19, 0, 254])
  phone.socket.write(encode(2, opaque))
  const forwarded = await host.json()
  assert.equal(forwarded.cid, 'phone')
  assert.equal(forwarded.binary, true)
  host.send({ to: 'phone', frame: forwarded.frame, binary: true })
  assert.deepEqual(await phone.next(), { opcode: 2, payload: opaque })
})

test('RFC 6455: 400 KiB and exact 512 KiB messages, over-limit header closes with 1009', async t => {
  const { host, phone } = await pair(t)
  for (const length of [400 * 1024, MAX_BYTES]) {
    const payload = '{"ct":"' + 'A'.repeat(length - 9) + '"}'
    assert.equal(Buffer.byteLength(payload), length)
    phone.socket.write(encode(1, payload))
    assert.equal((await host.json()).frame.ct.length, length - 9)
  }
  const header = encode(1, Buffer.alloc(MAX_BYTES + 1)).subarray(0, 14)
  phone.socket.write(header)
  await phone.expectClose(1009)
  await host.online(true, 0)
})

test('RFC 6455: fragmented aggregate limit cannot be bypassed', async t => {
  const { phone } = await pair(t)
  phone.socket.write(encode(2, Buffer.alloc(400 * 1024), { fin: false }))
  phone.socket.write(encode(0, Buffer.alloc(120 * 1024)))
  await phone.expectClose(1009)
})

test('RFC 6455: reject masks, reserved bits/opcodes, invalid lengths, sequences, UTF-8 and close codes', async t => {
  const { ws } = await fixture(t)
  for (const [frame, code] of [
    [encode(1, '{}', { masked: false }), 1002], [encode(1, '{}', { rsv: 64 }), 1002],
    [encode(3, ''), 1002], [encode(0, '{}'), 1002], [encode(1, '{}', { marker: 126 }), 1002],
    [encode(2, 'bad', { marker: 127 }), 1002], [encode(9, '', { fin: false }), 1002],
    [encode(9, Buffer.alloc(126)), 1002], [encode(8, Buffer.of(1)), 1002],
    [encode(8, closePayload(1005)), 1002], [encode(8, closePayload(2000)), 1002],
    [encode(8, Buffer.of(3, 232, 255)), 1007], [encode(1, Buffer.of(0xc3, 0x28)), 1007],
    [Buffer.concat([encode(1, '{', { fin: false }), encode(1, '}')]), 1002],
  ]) {
    const client = await ws('client')
    await client.online(false, 1)
    client.socket.write(frame)
    await client.expectClose(code)
  }
})

test('RFC 6455: close handshake echoes status and reason, empty close is valid', async t => {
  const { host, phone } = await pair(t)
  const bye = closePayload(4002, '再见')
  phone.socket.write(encode(8, bye))
  assert.deepEqual(await phone.expectClose(4002, false), bye)
  await host.online(true, 0)
  host.socket.write(encode(8, ''))
  await host.expectClose(1005, false)
})

test('ping challenge accepts the matching pong, detects an idle broken peer', async t => {
  const { ws } = await fixture(t, { heartbeatMs: 120 })
  const host = await ws('host')
  await host.online(true, 0)
  const ping = await host.next()
  assert.equal(ping.opcode, 9)
  host.socket.write(encode(10, ping.payload))
  assert.equal((await host.next()).opcode, 9)
  await host.expectClose(1001)
})

test('routing: raw/targeted/broadcast, cid spoof protection, same-prefix room isolation, host reconnect', async t => {
  const { ws } = await fixture(t)
  const a = await ws('client', 'phone')
  await a.online(false, 1)
  const host = await ws('host')
  await Promise.all([host.online(true, 1), a.online(true, 1)])
  const b = await ws('client', 'tablet')
  await Promise.all([host.online(true, 2), a.online(true, 2), b.online(true, 2)])
  const other = await ws('host', '', RID2)
  await other.online(true, 0)
  const c = await ws('client', 'phone', RID2)
  await Promise.all([other.online(true, 1), c.online(true, 1)])
  a.send({ to: 'host', client_id: 'tablet', cid: 'tablet', frame: { ct: 'A' } })
  c.send({ ct: 'B' })
  assert.deepEqual(await host.json(), { cid: 'phone', frame: { ct: 'A' } })
  assert.deepEqual(await other.json(), { cid: 'phone', frame: { ct: 'B' } })
  host.send({ to: 'phone', frame: { ct: 'private' } })
  host.send({ to: '*', frame: { ct: 'everyone' } })
  other.send({ to: '*', frame: { ct: 'B-only' } })
  assert.deepEqual(await a.json(), { ct: 'private' })
  assert.deepEqual(await a.json(), { ct: 'everyone' })
  assert.deepEqual(await b.json(), { ct: 'everyone' })
  assert.deepEqual(await c.json(), { ct: 'B-only' })
  const fresh = await ws('host')
  await host.expectClose(1000)
  await Promise.all([fresh.online(true, 2), a.online(true, 2), b.online(true, 2)])
  b.send({ ct: 'only-new-host' })
  assert.deepEqual(await fresh.json(), { cid: 'tablet', frame: { ct: 'only-new-host' } })
  fresh.socket.end(encode(8, closePayload()))
  await Promise.all([a.online(false, 2), b.online(false, 2)])
  a.socket.destroy()
  await b.online(false, 1)
  await delay(10)
  for (const p of [other, c, b]) assert.equal(p.messages.length, 0)
})

test('room limit: eight clients, unique assigned IDs, reject ambiguous live conn and bad targets', async t => {
  const { ws } = await fixture(t)
  const host = await ws('host')
  await host.online(true, 0)
  const first = await ws('client', 'first')
  await host.online(true, 1)
  assert.equal((await ws('client', 'first')).status, 409)
  const ids = new Set()
  for (let i = 2; i <= 8; i++) {
    const next = await ws('client')
    await host.online(true, i)
    next.send({ t: 'hello' })
    const message = await host.json()
    assert.match(message.cid, /^[a-f0-9-]{36}$/)
    ids.add(message.cid)
  }
  assert.equal(ids.size, 7)
  assert.equal((await ws('client')).status, 429)
  for (let i = 1; i <= 8; i++) await first.online(true, i)
  first.send({ to: '*', frame: { ct: 'bad' } })
  await first.expectClose(1008)
  await host.online(true, 7)
})

test('handshake authentication, endpoint checks and rid syntax', async t => {
  const { ws, base } = await fixture(t, { env: { RELAY_ACCESS_TOKEN: token } })
  assert.equal((await ws('host')).status, 401)
  assert.equal((await ws('client', '', RID, { authorization: 'Bearer wrong' })).status, 401)
  for (const rid of [RID.toUpperCase(), RID.slice(1), RID + '0', 'z'.repeat(64), '']) {
    assert.equal((await ws('host', '', rid, auth)).status, 400)
  }
  assert.equal((await ws('none', '', RID, auth)).status, 400)
  assert.equal((await ws('client', '*', RID, auth)).status, 400)
  assert.equal((await ws('host', '', RID, { ...auth, 'Sec-WebSocket-Version': '8' })).status, 426)
  assert.equal((await ws('host', '', RID, { ...auth, 'Sec-WebSocket-Key': 'bad' })).status, 400)
  assert.equal((await upgrade(base + '/other', auth)).status, 404)
  const plain = await fetch(base + '/v1/ws?role=host&rid=' + RID, { headers: auth })
  assert.equal(plain.status, 426)
  await (await ws('host', '', RID, auth)).online(true, 0)
})

test('sliding rate window rolls over one frame at a time and rejects live frame 241', async t => {
  const w = rateWindow()
  for (let i = 0; i < 240; i++) assert.ok(allowed(w, 1000 + i))
  assert.equal(allowed(w, 1999), false)
  assert.ok(allowed(w, 2000))
  assert.equal(allowed(w, 2000), false)
  assert.ok(allowed(w, 2001))
  const { ws } = await fixture(t)
  const peer = await ws('client')
  await peer.online(false, 1)
  peer.socket.write(Buffer.concat(Array.from({ length: 241 }, () => encode(1, '{}'))))
  await peer.expectClose(1008)
})

test('SIGTERM-style shutdown sends going away and waits for clean closure', async t => {
  const { ws, server } = await fixture(t)
  const client = await ws('client')
  await client.online(false, 1)
  const stopping = server.close()
  await client.expectClose(1001)
  await stopping
})
