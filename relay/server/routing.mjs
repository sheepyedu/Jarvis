import { MAX_BYTES, requireThat } from './protocol.mjs'

const encoder = new TextEncoder()
const decoder = new TextDecoder('utf-8', { fatal: true })
const RATE = 240
const OPEN = 1

// A fixed-size ring also fits in a hibernating socket's 2 KiB attachment.
export function rateWindow() {
  return { times: new Uint32Array(RATE), count: 0, next: 0, last: 0 }
}

export function allowed(window, now = Date.now()) {
  // Preserve a full timestamp for idle connections and clock corrections.
  if (now - window.last >= 1000 || now < window.last) window.count = window.next = 0
  window.last = now
  const { times, count, next } = window
  if (count === RATE && ((now - times[next]) >>> 0) < 1000) return false
  times[next] = now
  window.count = Math.min(RATE, count + 1)
  window.next = (next + 1) % RATE
  return true
}

// JSON.parse validates the input, but serializing its result could round a uint64
// sequence number. Slice the last top-level "frame" value directly from the wire.
function frameSource(text) {
  let depth = 0
  let start = -1
  let result
  for (let i = 0; i < text.length; i++) {
    const c = text[i]
    if (c === '"') {
      const begin = i
      while (text[++i] !== '"') if (text[i] === '\\') i++
      if (depth === 1 && start < 0) {
        let j = i + 1
        while (/\s/.test(text[j])) j++
        if (text[j] === ':' && JSON.parse(text.slice(begin, i + 1)) === 'frame') start = j + 1
      }
      continue
    }
    if (depth === 1 && start >= 0 && (c === ',' || c === '}')) {
      result = text.slice(start, i).trim()
      start = -1
    }
    if (c === '{' || c === '[') depth++
    if (c === '}' || c === ']') depth--
  }
  return result
}

function opaque(bytes) {
  let raw = ''
  for (let i = 0; i < bytes.length; i += 8192) {
    raw += String.fromCharCode(...bytes.subarray(i, i + 8192))
  }
  return btoa(raw)
}

function route(meta, data) {
  const binary = typeof data !== 'string'
  let text, obj
  try {
    text = binary ? decoder.decode(data) : data
    obj = JSON.parse(text)
  } catch {
    if (!binary || meta.role !== 'client') throw new Error('Bad envelope')
    // Non-JSON binary is tagged without interpreting its contents.
    return { to: 'host', message: JSON.stringify({ cid: meta.cid, binary: true, frame: opaque(data) }) }
  }
  const wrapped = obj && typeof obj === 'object' && Object.hasOwn(obj, 'to')
  const asWire = value => binary ? encoder.encode(value) : value
  if (meta.role === 'client') {
    if (wrapped && (obj.to !== 'host' || !Object.hasOwn(obj, 'frame'))) throw new Error('Bad target')
    const inner = wrapped ? frameSource(text) : text
    // The caller's client_id / cid never determines the authenticated socket's identity.
    return { to: 'host', message: asWire('{"cid":' + JSON.stringify(meta.cid) + ',"frame":' + inner + '}') }
  }
  if (!wrapped || typeof obj.to !== 'string' || !Object.hasOwn(obj, 'frame')) throw new Error('Bad target')
  if (obj.binary === true && typeof obj.frame === 'string') {
    return { to: obj.to, message: Uint8Array.from(atob(obj.frame), x => x.charCodeAt(0)) }
  }
  return { to: obj.to, message: asWire(frameSource(text)) }
}

// A socket adapter implements send, close and readyState on either platform.
// Never retain a frame after routing it. Only metadata is serialized for hibernation.
export class RoutingRoom {
  peers = new Map()
  #statusRevision = 0

  plan(role, conn) {
    const peers = [...this.peers.values()]
    const clients = peers.filter(peer => peer.role === 'client')
    if (role === 'client') {
      requireThat(clients.length < 8, 429)
      requireThat(!conn || !clients.some(peer => peer.cid === conn), 409)
    }
    return { role, cid: role === 'host' ? '' : conn || crypto.randomUUID(), rate: rateWindow() }
  }

  join(socket, meta) {
    if (meta.role === 'host') {
      for (const [other, peer] of this.peers) {
        if (peer.role === 'host') {
          this.peers.delete(other)
          other.close(1000, 'replaced')
        }
      }
    }
    this.peers.set(socket, meta)
    this.status()
  }

  leave(socket) {
    if (this.peers.delete(socket)) this.status()
  }

  deliver(socket, message) {
    try {
      if (socket.readyState !== OPEN) return
      socket.send(message)
    } catch {
      this.leave(socket)
      try { socket.close(1011, 'send failed') } catch {}
    }
  }

  status() {
    const revision = ++this.#statusRevision
    const host_online = [...this.peers.values()].some(peer => peer.role === 'host')
    const clients = this.peers.size - Number(host_online)
    const status = JSON.stringify({ t: 'relay_status', host_online, clients })
    for (const socket of this.peers.keys()) {
      this.deliver(socket, status)
      // A failed write or Node backpressure can synchronously remove a peer
      // and broadcast the new roster. Never resume the superseded broadcast.
      if (this.#statusRevision !== revision) return
    }
  }

  message(socket, input) {
    const meta = this.peers.get(socket)
    if (!meta || socket.readyState !== OPEN) return
    const data = input instanceof ArrayBuffer ? new Uint8Array(input) : input
    const size = typeof data === 'string' ? encoder.encode(data).length : data.byteLength
    if (size > MAX_BYTES) return this.reject(socket, 1009)
    if (!allowed(meta.rate)) return this.reject(socket, 1008)
    let packet
    try {
      packet = route(meta, data)
    } catch {
      return this.reject(socket, 1008)
    }
    for (const [dest, target] of this.peers) {
      if (meta.role === target.role) continue
      if (meta.role === 'client' || packet.to === '*' || packet.to === target.cid) {
        this.deliver(dest, packet.message)
      }
    }
  }

  reject(socket, code) {
    this.leave(socket)
    socket.close(code, 'policy')
  }
}
