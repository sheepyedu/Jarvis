// Loopback only. Use the real service, its default logger, limits, rooms and storage.
// The proxy adapts a query-free LAN URL accepted by the public iOS client to
// /v1/ws?role=client&rid=... without modifying a handshake or encrypted payload.
import { createRelay } from '../relay/server/server.mjs'
import { PushRooms } from '../relay/server/memory.mjs'
import { appendFileSync, writeFileSync, renameSync } from 'node:fs'
import { createServer } from 'node:http'
import { connect } from 'node:net'
import { serialize } from 'node:v8'

const [out, ready, relayPort, proxyPort] = process.argv.slice(2)
const local = '127.0.0.1'
const push = new PushRooms()
const dispatch = push.dispatch.bind(push)
push.dispatch = async (...params) => {
  const result = await dispatch(...params)
  // Read the *actual* stored records, including binary ciphertext and IVs.
  // No keys, canaries, crypto hooks or user data are given to this process.
  const records = [...push.stores].map(([name, store]) => [name, [...store.values]])
  appendFileSync(out + '/storage.bin', serialize(records))
  return result
}
const relay = createRelay({push})
const address = await relay.listen(Number(relayPort), local)
const sockets = new Set()
const rules = new Map()
const events = { drops: 0, halfFrames: 0, cuts: 0, delays: 0, joins: 0, sent: 0, received: 0, peakUp: 0, peakDown: 0, policyCloses: 0 }
let closing = false

function rule(rid) {
  if (!rules.has(rid)) rules.set(rid, { drop: 0, half: false, latency: 0, jitter: 0, until: 0 })
  return rules.get(rid)
}
const proxy = createServer((req, res) => {
  const url = new URL(req.url, 'http://localhost')
  const rid = url.pathname.slice(1)
  if (req.method !== 'POST' || !/^[a-f0-9]{64}$/.test(rid)) {
    res.writeHead(400).end()
    return
  }
  const cfg = rule(rid)
  const p = url.searchParams
  if (p.has('drop')) cfg.drop = Number(p.get('drop'))
  if (p.has('half')) cfg.half = true
  if (p.has('ms')) cfg.latency = Number(p.get('ms'))
  if (p.has('jitter')) cfg.jitter = Number(p.get('jitter'))
  if (p.has('cut')) {
    cfg.until = Date.now() + Number(p.get('cut'))
    for (const link of sockets) if (link.rid === rid) { events.cuts++; link.close() }
  }
  res.setHeader('content-type', 'application/json')
  res.end(JSON.stringify(events))
})

// Preserve WS masking, FIN, all lengths, status frames and TCP order. The test
// drops complete encrypted messages, or cuts an uplink halfway through a frame.
function pipeFrames(link, target, upstream) {
  let tail = Buffer.alloc(0)
  let due = 0
  const window = []
  return chunk => {
    tail = tail.length ? Buffer.concat([tail, chunk]) : chunk
    while (tail.length >= 2) {
      let len = tail[1] & 127
      const prefix = len === 126 ? 4 : len === 127 ? 10 : 2
      if (tail.length < prefix) return
      if (prefix === 4) len = tail.readUInt16BE(2)
      if (prefix === 10) len = Number(tail.readBigUInt64BE(2))
      if (len > 524288) return link.close()
      const offset = prefix + (tail[1] & 128 ? 4 : 0)
      if (tail.length < len + offset) return
      const frame = tail.subarray(0, len + offset)
      tail = tail.subarray(len + offset)
      const opcode = frame[0] & 15
      const cfg = rule(link.rid)
      if (!upstream && opcode === 8 && len >= 2 && frame.readUInt16BE(offset) === 1008) events.policyCloses++
      if (opcode === 1 || opcode === 2) {
        const at = Date.now()
        while (window.length && at - window[0] >= 1000) window.shift()
        window.push(at)
        const peak = upstream ? 'peakUp' : 'peakDown'
        events[peak] = Math.max(events[peak], window.length)
        events[upstream ? 'sent' : 'received']++
        if (upstream && cfg.half) {
          cfg.half = false
          events.halfFrames++
          target.write(frame.subarray(0, offset + Math.floor(len / 2)), link.close)
          return
        }
        if (!upstream && cfg.drop > 0 && frame.subarray(offset).includes(Buffer.from('"t":"enc"'))) {
          cfg.drop--
          events.drops++
          continue
        }
      }
      const lag = cfg.latency + Math.round(Math.sin(events.sent * 47 + events.received * 17) * cfg.jitter)
      const now = Date.now()
      due = Math.max(due, now + lag)
      if (due <= now) target.write(frame)
      else {
        events.delays++
        setTimeout(() => { if (!target.destroyed) target.write(frame) }, due - now).unref()
      }
    }
  }
}
proxy.on('upgrade', (req, client, head) => {
  const rid = req.url.slice(1)
  if (closing || !/^[a-f0-9]{64}$/.test(rid) || rule(rid).until > Date.now()) return client.destroy()
  const upstream = connect(address.port, local)
  const link = { rid, close() { sockets.delete(link); client.destroy(); upstream.destroy() } }
  sockets.add(link)
  events.joins++
  for (const socket of [client, upstream]) {
    socket.setNoDelay(true)
    socket.on('error', link.close)
    socket.on('close', link.close)
  }
  const headers = []
  for (let i = 0; i < req.rawHeaders.length; i += 2) {
    headers.push(req.rawHeaders[i] + ': ' + req.rawHeaders[i + 1])
  }
  upstream.write(['GET /v1/ws?role=client&rid=' + rid + ' HTTP/1.1', ...headers, '', ''].join('\r\n'))
  const up = pipeFrames(link, upstream, true)
  const down = pipeFrames(link, client, false)
  if (head.length) up(head)
  client.on('data', up)
  let header = Buffer.alloc(0)
  function upgrade(chunk) {
    header = Buffer.concat([header, chunk])
    const stop = header.indexOf('\r\n\r\n')
    if (stop < 0) return
    upstream.off('data', upgrade)
    client.write(header.subarray(0, stop + 4))
    down(header.subarray(stop + 4))
    header = null
    upstream.on('data', down)
  }
  upstream.on('data', upgrade)
})
await new Promise((resolve, reject) => {
  proxy.on('error', reject)
  proxy.listen(Number(proxyPort), local, resolve)
})
writeFileSync(ready + '.tmp', JSON.stringify({relay: address.port, proxy: proxy.address().port}))
renameSync(ready + '.tmp', ready)

async function finish() {
  if (closing) return
  closing = true
  for (const link of sockets) link.close()
  proxy.close()
  await relay.close()
  appendFileSync(out + '/faults.ndjson', JSON.stringify(events) + '\n')
  process.exit(0)
}
process.once('SIGTERM', finish)
process.once('SIGINT', finish)
process.stdin.resume()
process.stdin.once('end', finish)
