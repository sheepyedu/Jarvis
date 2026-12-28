import { createServer, STATUS_CODES } from 'node:http'
import { pathToFileURL } from 'node:url'
import { Apns } from './apns.mjs'
import { PushRooms } from './memory.mjs'
import {
  audit, failure, HEARTBEAT_MS, json, mode, parsePush, parseRoute, publicPage, readJSON, requireThat,
} from './protocol.mjs'
import { RoutingRoom } from './routing.mjs'
import { handshake, WebSocketPeer } from './websocket.mjs'

function requestURL(req) {
  requireThat(req.url.startsWith('/') && !req.url.startsWith('//'))
  return new URL('http://relay.invalid' + req.url)
}

function publicOrigin(req, env) {
  const host = env.RELAY_DOMAIN || req.headers.host || ''
  return (env.RELAY_DOMAIN || req.socket.encrypted ? 'https://' : 'http://') + host
}

export function createRelay({
  env = process.env, push = new PushRooms(), sender, log = audit,
  heartbeatMs = HEARTBEAT_MS, now = Date.now,
} = {}) {
  const started = Date.now()
  const rooms = new Map()
  let stopping = false
  if (mode(env) === 'apns') sender ??= new Apns(env)

  async function request(req, res) {
    res.on('error', () => res.destroy())
    let response, rid
    try {
      requireThat(!stopping, 503)
      const route = parseRoute(req.method, requestURL(req), req.headers.authorization, env)
      if (route.path === '/' || route.path === '/health') {
        response = publicPage(route.path, env, started, publicOrigin(req, env), 'Node.js')
      } else {
        const body = req.method === 'POST'
          ? await readJSON(req.iterator({ destroyOnReturn: false }), req.headers['content-length']) : null
        const data = parsePush(route, body, env)
        rid = data.rid
        response = json(await push.dispatch(data, env, sender, now()))
      }
    } catch (error) {
      response = failure(error)
      if (!req.complete) res.setHeader('connection', 'close')
    }
    const bytes = Buffer.from(await response.arrayBuffer())
    log('http', rid, bytes.length, response.status)
    if (!res.destroyed) {
      res.writeHead(response.status, { ...Object.fromEntries(response.headers), 'content-length': bytes.length })
      res.end(bytes)
    }
  }

  const server = createServer({
    headersTimeout: 10_000, requestTimeout: 15_000, connectionsCheckingInterval: 5000,
    keepAliveTimeout: 5000, maxHeaderSize: 16_384,
  }, (req, res) => { request(req, res).catch(() => res.destroy()) })
  server.on('clientError', (_error, socket) => {
    if (socket.writable) socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n')
    else socket.destroy()
  })
  server.on('upgrade', (req, socket, head) => {
    socket.on('error', () => socket.destroy())
    let route, handshakeReply, room, meta
    try {
      requireThat(!stopping, 503)
      route = parseRoute(req.method, requestURL(req), req.headers.authorization, env, true)
      handshakeReply = handshake(req)
      room = rooms.get(route.rid) || new RoutingRoom()
      meta = room.plan(route.role, route.conn)
    } catch (error) {
      const { status } = failure(error)
      log('upgrade', route?.rid, 0, status)
      const hint = status === 426 ? 'Sec-WebSocket-Version: 13\r\n' :
        status === 401 ? 'WWW-Authenticate: Bearer\r\n' : ''
      socket.end('HTTP/1.1 ' + status + ' ' + STATUS_CODES[status] +
        '\r\n' + hint + 'Connection: close\r\nContent-Length: 0\r\n\r\n')
      return
    }
    const { rid } = route
    socket.write(handshakeReply)
    const ws = new WebSocketPeer(socket, data => room.message(ws, data), () => {
      room.leave(ws)
      if (!room.peers.size && rooms.get(rid) === room) rooms.delete(rid)
      log('leave', rid)
    })
    room.join(ws, meta)
    rooms.set(rid, room)
    log('join', rid, 0, 101)
    if (head.length) ws.receive(head)
  })

  const heartbeat = setInterval(() => {
    for (const room of rooms.values()) {
      for (const ws of room.peers.keys()) ws.heartbeat()
    }
  }, heartbeatMs).unref()
  const cleanup = setInterval(() => {
    push.sweep(now()).catch(() => log('http', undefined, 0, 500))
  }, 60_000).unref()

  function listen(port = Number(env.PORT || env.RELAY_PORT || 8787), host = env.RELAY_HOST || env.HOST || '0.0.0.0') {
    return new Promise((resolve, reject) => {
      server.once('error', reject)
      server.listen(port, host, () => {
        server.off('error', reject)
        log('ready')
        resolve(server.address())
      })
    })
  }

  async function close() {
    if (stopping) return
    stopping = true
    clearInterval(heartbeat)
    clearInterval(cleanup)
    const closed = new Promise(resolve => server.close(resolve))
    for (const room of rooms.values()) {
      for (const ws of room.peers.keys()) ws.close(1001, 'shutdown')
    }
    const deadline = setTimeout(() => server.closeAllConnections(), 2500).unref()
    await closed
    clearTimeout(deadline)
    sender?.close?.()
    log('shutdown')
  }

  return { server, listen, close }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  try {
    const relay = createRelay()
    await relay.listen()
    const stop = () => { relay.close().catch(() => { process.exitCode = 1 }) }
    process.once('SIGINT', stop)
    process.once('SIGTERM', stop)
  } catch {
    audit('startup_failed')
    process.exitCode = 1
  }
}
