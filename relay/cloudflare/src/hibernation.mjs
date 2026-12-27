import { failure, json, mode } from '../../server/protocol.mjs'
import { expireQueues, handlePush } from '../../server/push.mjs'
import { RoutingRoom } from '../../server/routing.mjs'
import { appleSender } from './apns.mjs'

// Dependency-free adapter, also exercised by the Node tests with a mock state.
// Cloudflare itself answers protocol Ping frames while the object is asleep.
export class HibernatingRoom {
  #ctx
  #env
  #routing = new RoutingRoom()
  #known = new WeakSet()

  constructor(ctx, env) {
    this.#ctx = ctx
    this.#env = env
    for (const ws of ctx.getWebSockets()) {
      const meta = ws.deserializeAttachment()
      if (ws.readyState === 1 && meta) {
        this.#known.add(ws)
        this.#routing.peers.set(ws, meta)
      }
    }
  }

  async fetch(request) {
    try {
      if (request.headers.get('upgrade') === 'websocket') {
        const meta = this.#routing.plan(request.headers.get('x-role'), request.headers.get('x-conn'))
        const [client, server] = Object.values(new WebSocketPair())
        this.#ctx.acceptWebSocket(server)
        this.#known.add(server)
        server.serializeAttachment(meta)
        this.#routing.join(server, meta)
        return new Response(null, { status: 101, webSocket: client })
      }
      const data = await request.json()
      const sender = mode(this.#env) === 'apns' ? appleSender(this.#env) : undefined
      return json(await handlePush(data, this.#ctx.storage, this.#env, sender))
    } catch (error) {
      return failure(error)
    }
  }

  webSocketMessage(ws, message) {
    this.#routing.message(ws, message)
    const meta = this.#routing.peers.get(ws)
    if (meta) ws.serializeAttachment(meta)
  }

  #leave(ws) {
    // A close can itself wake the DO. In that case the closed socket may
    // already be absent from getWebSockets(), but survivors need a status.
    if (this.#known.has(ws)) this.#routing.leave(ws)
    else {
      this.#known.add(ws)
      this.#routing.status()
    }
  }

  webSocketClose(ws, code) {
    this.#leave(ws)
    if (code === 1006) return
    try {
      if (code === 1005) ws.close()
      else ws.close(code)
    } catch {} // Runtime may already have completed the close handshake.
  }

  webSocketError(ws) {
    this.#leave(ws)
    try { ws.close(1011, 'socket error') } catch {}
  }

  alarm() {
    return expireQueues(this.#ctx.storage)
  }
}
