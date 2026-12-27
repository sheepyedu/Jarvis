import assert from 'node:assert/strict'
import { createHash, randomBytes } from 'node:crypto'
import { request } from 'node:http'
import { createRelay } from '../server/server.mjs'

export const RID = 'ab'.repeat(32)
export const RID2 = 'ab'.repeat(31) + 'cd'
export const DEVICE = '0abe8707-4e67-4da8-9b3e-bfd4a0319d71'
export const OTHER = '43da17cb-3603-48a7-8cf9-9b675b6bb091'
export const token = 'ACCESS_TOKEN_CANARY_37992'
export const auth = { authorization: 'Bearer ' + token }

export async function fixture(t, options = {}) {
  const server = createRelay({ env: {}, log() {}, ...options })
  const { port } = await server.listen(0, '127.0.0.1')
  const base = 'http://127.0.0.1:' + port
  const peers = new Set()
  t.after(async () => {
    for (const peer of peers) peer.socket.destroy()
    await server.close()
  })
  async function ws(role, conn = '', rid = RID, headers = {}) {
    const url = base + '/v1/ws?' + new URLSearchParams({ role, rid, conn })
    const peer = await upgrade(url, headers)
    if (peer.socket) peers.add(peer)
    return peer
  }
  return { server, base, ws }
}

export async function push(target, action, data, headers = {}) {
  const pending = action === 'pending'
  const init = pending ? { headers } : {
    method: 'POST', headers: { 'content-type': 'application/json', ...headers }, body: JSON.stringify(data),
  }
  const path = '/v1/push/' + action + (pending ? '?' + new URLSearchParams(data) : '')
  const response = typeof target === 'string'
    ? await fetch(target + path, init) : await target(new Request('https://relay.test' + path, init))
  return { status: response.status, body: await response.json() }
}

export function encode(opcode, data, { fin = true, masked = true, marker, rsv = 0 } = {}) {
  const bytes = Buffer.from(data)
  const n = bytes.length
  const type = marker ?? (n < 126 ? n : n <= 65535 ? 126 : 127)
  const offset = type === 127 ? 10 : type === 126 ? 4 : 2
  const payload = offset + (masked ? 4 : 0)
  const buffer = Buffer.alloc(payload + n)
  buffer[0] = (fin ? 128 : 0) | opcode | rsv
  buffer[1] = type | (masked ? 128 : 0)
  if (type === 127) buffer.writeBigUInt64BE(BigInt(n), 2)
  if (type === 126) buffer.writeUInt16BE(n, 2)
  if (masked) buffer.set(randomBytes(4), offset)
  for (let i = 0; i < n; i++) buffer[payload + i] = bytes[i] ^ (masked ? buffer[offset + i % 4] : 0)
  return buffer
}

export function closePayload(code = 1000, reason = '') {
  const body = Buffer.from('\0\0' + reason)
  body.writeUInt16BE(code)
  return body
}

export function upgrade(url, headers = {}, options = {}) {
  const key = randomBytes(16).toString('base64')
  return new Promise((resolve, reject) => {
    const req = request(url, { headers: {
      Connection: 'keep-alive, Upgrade', Upgrade: 'websocket',
      'Sec-WebSocket-Version': '13', 'Sec-WebSocket-Key': key, ...headers,
    } })
    req.on('error', reject)
    req.on('response', res => {
      res.resume()
      resolve({ status: res.statusCode })
    })
    req.on('upgrade', (res, socket, head) => {
      const expected = createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64')
      assert.equal(res.headers['sec-websocket-accept'], expected)
      resolve(new Wire(socket, head, options))
    })
    req.end()
  })
}

class Wire {
  buffer = Buffer.alloc(0)
  messages = []
  waiters = []
  status = 101
  constructor(socket, head, { autoPong = false }) {
    this.socket = socket
    this.autoPong = autoPong
    socket.on('data', data => this.parse(data))
    socket.on('error', () => {})
    this.closed = new Promise(resolve => socket.once('close', resolve))
    if (head.length) this.parse(head)
  }

  parse(chunk) {
    this.buffer = Buffer.concat([this.buffer, chunk])
    while (this.buffer.length >= 2) {
      const b = this.buffer
      assert.equal(b[0] & 240, 128)
      assert.equal(b[1] & 128, 0)
      const offset = b[1] === 126 ? 4 : b[1] === 127 ? 10 : 2
      if (b.length < offset) return
      const n = offset === 10 ? Number(b.readBigUInt64BE(2)) : offset === 4 ? b.readUInt16BE(2) : b[1]
      if (b.length < offset + n) return
      const frame = { opcode: b[0] & 15, payload: b.subarray(offset, offset + n) }
      this.buffer = b.subarray(offset + n)
      if (this.autoPong && frame.opcode === 9) {
        this.socket.write(encode(10,frame.payload))
        continue
      }
      if (this.waiters.length) this.waiters.shift()(frame)
      else this.messages.push(frame)
    }
  }

  next(timeout = 5000) {
    if (this.messages.length) return Promise.resolve(this.messages.shift())
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('Frame timeout')), timeout)
      this.waiters.push(frame => { clearTimeout(timer); resolve(frame) })
    })
  }

  async json(op = 1) {
    const frame = await this.next()
    assert.equal(frame.opcode, op)
    return JSON.parse(frame.payload)
  }

  async online(host_online, clients) {
    assert.deepEqual(await this.json(), { t: 'relay_status', host_online, clients })
  }

  async expectClose(expected, respond = true) {
    const { opcode, payload } = await this.next()
    assert.equal(opcode, 8)
    assert.equal(payload.length ? payload.readUInt16BE(0) : 1005, expected)
    if (respond && this.socket.writable) this.socket.end(encode(8, payload))
    await this.closed
    return payload
  }

  send(value, opcode = 1) {
    this.socket.write(encode(opcode, JSON.stringify(value)))
  }
}
