// No configurable target. The lab binds ephemeral loopback ports only.
import { createServer, connect } from 'node:net'
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { fileURLToPath } from 'node:url'
import { mkdirSync, writeFileSync } from 'node:fs'
import { createRelay } from '../../server/server.mjs'
import { encode, upgrade } from '../wire.mjs'

export const local = '127.0.0.1'
export const directory = fileURLToPath(new URL('../../../output/interop72/relay/', import.meta.url))
mkdirSync(directory, { recursive: true })
export const save = (name, contents) => writeFileSync(directory + name, contents)
export const rid = n => 'acbd1234' + n.toString(16).padStart(56, '0')
export const ms = n => Math.round(n * 1000) / 1000
export const list = (n, f) => Array.from({length:n}, (_, i) => f(i))
export function stats(values) {
  const sorted = [...values].sort((a,b) => a-b)
  const at = p => sorted.length ? ms(sorted[Math.ceil(sorted.length*p)-1]) : null
  return {n:sorted.length,p50:at(.5),p95:at(.95),p99:at(.99),max:at(1)}
}

export async function lab(options = {}) {
  const service = createRelay({env:{APNS_MODE:'queue'},log(){},...options})
  const {port} = await service.listen(0, local)
  const base = 'http://' + local + ':' + port
  const peers = new Set()
  const stops = []
  async function open(role, room, conn = '', via = port, expected = 101) {
    const peer = await upgrade('http://' + local + ':' + via + '/v1/ws?' +
      new URLSearchParams({role,rid:room,conn}))
    if (peer.socket) peers.add(peer)
    assert.equal(peer.status, expected)
    return peer
  }
  async function join(count, room = rid(1), firstPort) {
    const host = await open('host',room)
    await host.online(true,0)
    const clients = []
    for (let i=0; i<count; i++) {
      clients.push(await open('client',room,'d'+i,i===0 ? firstPort : port))
      await roster([host,...clients],true,i+1)
    }
    return {host,clients,room}
  }
  async function close() {
    for (const peer of peers) peer.socket.destroy()
    for (const stop of stops) stop()
    await service.close()
  }
  return {base,port,stops,open,join,close}
}

export const roster = (peers,online,n) => Promise.all(peers.map(async peer => {
  const event = await peer.json()
  assert.deepEqual(event,{t:'relay_status',host_online:online,clients:n})
  return event
}))

// Send a ping only after earlier writes. Its pong is a stream barrier, so
// unexpected extra frames are caught without inferring success from a sleep.
export async function fence(peer) {
  const marker = Buffer.from('fence')
  peer.socket.write(encode(9,marker))
  const data = []
  for (;;) {
    const message = await peer.next(10_000)
    if (message.opcode === 10) {
      assert.deepEqual(message.payload,marker)
      return data
    }
    assert.ok([1,2].includes(message.opcode),'unexpected control frame')
    data.push(message)
  }
}

export function check(data,expected,opcode=1) {
  assert.equal(data.length,expected.length)
  for (const [i,item] of data.entries()) {
    assert.equal(item.opcode,opcode)
    assert.ok(item.payload.equals(Buffer.from(expected[i])),'payload or destination mismatch at index '+i)
  }
}

// Narrow WS link emulator. Only a synthetic client uses this proxy. Forward the
// upgrade as-is, then apply faults to complete, still-masked/opaque WS messages.
// Delay the end barrier as well, otherwise a fast pong could hide a late frame.
export async function proxy(lab, direction, fault) {
  const sockets = new Set()
  const counters = {seen:0,lost:0,duplicated:0,swaps:0,delayed:0}
  const server = createServer(client => {
    const upstream = connect(lab.port,local)
    const [source,target] = direction==='up' ? [client,upstream] : [upstream,client]
    for (const socket of [client,upstream]) {
      sockets.add(socket)
      socket.setNoDelay(true)
      socket.on('error',()=>socket.destroy())
      socket.once('close',()=>{ sockets.delete(socket); client.destroy(); upstream.destroy() })
    }
    target.pipe(source)
    let upgraded = false, buffer = Buffer.alloc(0), hold, deadline = 0, flushing = false
    const queue = []
    function flush() {
      flushing = true
      while (queue.length && !target.destroyed) {
        const left = queue[0].due-performance.now()
        if (left>0) return setTimeout(flush, Math.ceil(left)).unref()
        target.write(queue.shift().packet)
      }
      flushing = false
    }
    function send(packet,lag=0) {
      deadline = Math.max(deadline,performance.now()+lag)
      if (lag) counters.delayed++
      queue.push({packet,due:deadline})
      if (!flushing) flush()
    }
    source.on('data',chunk=>{
      buffer = Buffer.concat([buffer,chunk])
      if (!upgraded) {
        const split = buffer.indexOf('\r\n\r\n')
        if (split<0) return
        target.write(buffer.subarray(0,split+4))
        buffer = buffer.subarray(split+4)
        upgraded = true
      }
      while (buffer.length>=2) {
        const tag = buffer[1]&127, opcode = buffer[0]&15
        const head = tag===127?10:tag===126?4:2
        if (buffer.length<head) return
        const n = head===10?Number(buffer.readBigUInt64BE(2)):head===4?buffer.readUInt16BE(2):tag
        const total = head+((buffer[1]&128)?4:0)+n
        if (buffer.length<total) return
        const packet = buffer.subarray(0,total)
        buffer = buffer.subarray(total)
        if (!fault.active || opcode>=8) {
          if (hold) { send(hold); hold = null }
          send(packet)
          continue
        }
        const seq = ++counters.seen
        if (fault.omit?.includes(seq)) { counters.lost++; continue }
        if (fault.swap?.includes(seq)) { hold = packet; continue }
        const lag = fault.delaysMs?.[(seq-1)%fault.delaysMs.length] || 0
        send(packet,lag)
        if (hold) { send(hold); hold = null; counters.swaps++ }
        if (fault.repeat?.includes(seq)) { send(packet); counters.duplicated++ }
      }
    })
  })
  server.listen(0,local)
  await once(server,'listening')
  lab.stops.push(()=>{ for (const s of sockets) s.destroy(); server.close() })
  return {port:server.address().port,counters}
}
