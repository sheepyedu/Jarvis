import { createHash, randomBytes } from 'node:crypto'
import { isUtf8 } from 'node:buffer'
import { MAX_BYTES, requireThat } from './protocol.mjs'
import { allowed, rateWindow } from './routing.mjs'

const CLOSE = 8, PING = 9, PONG = 10
const MAX_BUFFERED = 2 * 1024 * 1024
const EMPTY = Buffer.alloc(0)
const GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'

export function handshake(req) {
  const key = req.headers['sec-websocket-key']
  requireThat(req.httpVersion === '1.1' && req.headers.host)
  requireThat(req.headers.upgrade?.toLowerCase() === 'websocket')
  requireThat(req.headers.connection?.split(',').some(part => part.trim().toLowerCase() === 'upgrade'))
  requireThat(req.headers['sec-websocket-version'] === '13', 426)
  requireThat(typeof key === 'string' && /^[A-Za-z0-9+/]{22}==$/.test(key) &&
    Buffer.from(key, 'base64').toString('base64') === key)
  requireThat(!req.headers['transfer-encoding'] && !Number(req.headers['content-length']))
  const accept = createHash('sha1').update(key + GUID).digest('base64')
  return 'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n' +
    'Sec-WebSocket-Accept: ' + accept + '\r\n\r\n'
}

function packet(opcode, payload) {
  const n = payload.length
  const offset = n < 126 ? 2 : n < 65536 ? 4 : 10
  const frame = Buffer.allocUnsafe(offset + n)
  frame[0] = 0x80 | opcode
  frame[1] = n < 126 ? n : n < 65536 ? 126 : 127
  if (offset === 4) frame.writeUInt16BE(n, 2)
  if (offset === 10) frame.writeBigUInt64BE(BigInt(n), 2)
  frame.set(payload, offset)
  return frame
}

function validCode(code) {
  return (code >= 1000 && code <= 1014 && ![1004, 1005, 1006].includes(code)) ||
    (code >= 3000 && code <= 4999)
}

// Incremental RFC 6455 decoder. A split header needs at most 14 bytes. Each
// payload byte is unmasked once even if TCP delivers it one byte at a time.
export class WebSocketPeer {
  readyState = 1
  #socket
  #onMessage
  #onGone
  #header = Buffer.allocUnsafe(14)
  #filled = 0
  #needed = 2
  #payload = null
  #used = 0
  #fragments = []
  #total = 0
  #kind = 0
  #window = rateWindow()
  #challenge
  #deadline
  #ended = false

  constructor(socket, onMessage, onGone) {
    this.#socket = socket
    this.#onMessage = onMessage
    this.#onGone = onGone
    socket.setTimeout(0)
    socket.setNoDelay(true)
    socket.on('data', chunk => this.receive(chunk))
    socket.on('error', () => socket.destroy())
    socket.once('end', () => socket.end())
    socket.once('close', () => {
      clearTimeout(this.#deadline)
      this.readyState = 3
      this.#detach()
    })
  }

  #detach() {
    const fn = this.#onGone
    this.#onGone = null
    fn?.()
  }

  #write(opcode, bytes) {
    if (this.#ended || !this.#socket.writable) return
    // net.Socket queues writes until drain. Cap that queue independently for
    // each destination so a stalled client cannot block other clients.
    if (opcode !== CLOSE && this.#socket.writableLength + bytes.length + 10 > MAX_BUFFERED) {
      return this.close(1013, 'slow consumer')
    }
    this.#socket.write(packet(opcode, bytes))
  }

  send(message) {
    if (this.readyState !== 1) return
    this.#write(typeof message === 'string' ? 1 : 2, Buffer.from(message))
  }

  heartbeat() {
    if (this.readyState !== 1) return
    if (this.#challenge) return this.close(1001, 'timeout')
    this.#challenge = randomBytes(4)
    this.#write(PING, this.#challenge)
  }

  #beginClose(bytes) {
    if (this.readyState !== 1) return
    this.readyState = 2
    this.#write(CLOSE, bytes)
    this.#deadline = setTimeout(() => this.#socket.destroy(), 2000).unref()
    this.#detach()
  }

  close(code = 1000, reason = '') {
    const payload = Buffer.from('\0\0' + reason)
    payload.writeUInt16BE(code)
    this.#beginClose(payload)
  }

  #finish() {
    this.#ended = true
    this.#socket.end()
  }

  #fail(code) {
    this.close(code)
    this.#finish()
  }

  #prepare() {
    const h = this.#header
    const op = h[0] & 15
    const fin = (h[0] & 128) !== 0
    const marker = h[1] & 127
    if ((h[0] & 0x70) || !(h[1] & 128) || ![0, 1, 2, CLOSE, PING, PONG].includes(op)) return 1002
    if (op >= CLOSE && (!fin || marker > 125)) return 1002
    if (op < CLOSE && ((op === 0) !== (this.#kind !== 0))) return 1002
    let length = marker
    if (marker === 126) {
      length = h.readUInt16BE(2)
      if (length < 126) return 1002
    } else if (marker === 127) {
      const n = h.readBigUInt64BE(2)
      if (n < 65536n || (h[2] & 128)) return 1002
      if (n > BigInt(MAX_BYTES)) return 1009
      length = Number(n)
    }
    if (op < CLOSE && length + this.#total > MAX_BYTES) return 1009
    if (op !== CLOSE && !allowed(this.#window)) return 1008
    this.#payload = length ? Buffer.allocUnsafe(length) : EMPTY
    this.#used = 0
    return 0
  }

  receive(chunk) {
    let pos = 0
    while (!this.#ended && pos < chunk.length) {
      if (this.#payload === null) {
        const n = Math.min(this.#needed - this.#filled, chunk.length - pos)
        chunk.copy(this.#header, this.#filled, pos, pos + n)
        pos += n
        this.#filled += n
        if (this.#filled < this.#needed) return
        if (this.#needed === 2) {
          if (!(this.#header[1] & 128)) return this.#fail(1002)
          const marker = this.#header[1] & 127
          this.#needed = 6 + (marker === 126 ? 2 : marker === 127 ? 8 : 0)
          continue
        }
        const error = this.#prepare()
        if (error) return this.#fail(error)
      }
      const payload = this.#payload
      const until = Math.min(chunk.length, pos + payload.length - this.#used)
      const mask = this.#needed - 4
      while (pos < until) {
        payload[this.#used] = chunk[pos++] ^ this.#header[mask + (this.#used & 3)]
        this.#used++
      }
      if (this.#used !== payload.length) return
      this.#filled = 0
      this.#needed = 2
      this.#payload = null
      this.#dispatch(this.#header[0], payload)
    }
  }

  #dispatch(first, bytes) {
    const opcode = first & 15
    if (opcode === CLOSE) {
      if (bytes.length === 1 || (bytes.length && !validCode(bytes.readUInt16BE()))) return this.#fail(1002)
      if (bytes.length && !isUtf8(bytes.subarray(2))) return this.#fail(1007)
      this.#beginClose(bytes)
      return this.#finish()
    }
    if (this.readyState !== 1) return
    if (opcode === PING) return this.#write(PONG, bytes)
    if (opcode === PONG) {
      if (this.#challenge?.equals(bytes)) this.#challenge = undefined
      return
    }
    if (opcode) this.#kind = opcode
    if (!(first & 128)) {
      if (bytes.length) this.#fragments.push(bytes)
      this.#total += bytes.length
      return
    }
    const kind = this.#kind
    const data = this.#total ? Buffer.concat([...this.#fragments, bytes]) : bytes
    this.#kind = this.#total = 0
    this.#fragments = []
    if (kind === 1 && !isUtf8(data)) return this.#fail(1007)
    this.#onMessage(kind === 1 ? data.toString('utf8') : data)
  }
}
