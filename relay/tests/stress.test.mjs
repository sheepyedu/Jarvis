import { test } from 'node:test'
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { encode, fixture } from './wire.mjs'

test('64 rapid reconnects including abrupt disconnects never leave phantom slots', async t => {
  const { ws } = await fixture(t)
  const host = await ws('host')
  await host.online(true, 0)
  for (let i = 0; i < 64; i++) {
    const client = await ws('client', 'reconnect')
    await Promise.all([client.online(true, 1), host.online(true, 1)])
    client.send({ t: 'enc', seq: i + 1, ct: 'opaque' })
    assert.deepEqual(await host.json(), { cid: 'reconnect', frame: { t: 'enc', seq: i + 1, ct: 'opaque' } })
    if (i % 2) client.socket.destroy()
    else client.socket.end(encode(8, ''))
    await host.online(true, 0)
  }
})

test('1,280 simultaneous uplink frames survive a paused host and preserve per-sender order', async t => {
  const { ws } = await fixture(t)
  const host = await ws('host')
  await host.online(true, 0)
  const clients = await Promise.all(Array.from({ length: 8 }, (_, index) => ws('client', 'phone' + index)))
  for (let i = 1; i <= 8; i++) await host.online(true, i)
  host.socket.pause()
  await Promise.all(clients.map(async client => {
    const frames = Array.from({ length: 160 }, (_, i) => encode(1, JSON.stringify({
      t: 'enc', seq: i + 1, ct: 'a'.repeat(480),
    })))
    if (!client.socket.write(Buffer.concat(frames))) await once(client.socket, 'drain')
  }))
  await new Promise(resolve => setTimeout(resolve, 50))
  host.socket.resume()
  const received = new Map()
  for (let i = 0; i < 1280; i++) {
    const { cid, frame } = await host.json()
    assert.equal(frame.seq, (received.get(cid) || 0) + 1)
    assert.equal(frame.ct.length, 480)
    received.set(cid, frame.seq)
  }
  assert.equal(received.size, 8)
  assert.ok([...received.values()].every(n => n === 160))
})

test('backpressure evicts a stalled recipient without delaying a healthy peer', async t => {
  const { ws } = await fixture(t)
  const host = await ws('host')
  await host.online(true, 0)
  const slow = await ws('client', 'slow')
  await host.online(true, 1)
  await slow.online(true, 1)
  const fast = await ws('client', 'fast')
  await Promise.all([host.online(true, 2), slow.online(true, 2), fast.online(true, 2)])
  slow.socket.pause()
  const text = JSON.stringify({ to: 'slow', frame: { ct: 'A'.repeat(256 * 1024) } })
  for (let i = 0; i < 100; i++) {
    if (!host.socket.write(encode(1, text))) await once(host.socket, 'drain')
    if (host.messages.length) break
  }
  host.send({ to: 'fast', frame: { ct: 'still-connected' } })
  await host.online(true, 1)
  const messages = [await fast.json(), await fast.json()]
  assert.ok(messages.some(m => m.ct === 'still-connected'))
  assert.ok(messages.some(m => m.t === 'relay_status' && m.clients === 1))
  slow.socket.resume()
  let frame
  do { frame = await slow.next() } while (frame.opcode === 1)
  assert.equal(frame.opcode, 8)
  assert.equal(frame.payload.readUInt16BE(), 1013)
  fast.send({ ct: 'ok' })
  assert.deepEqual(await host.json(), { cid: 'fast', frame: { ct: 'ok' } })
})
