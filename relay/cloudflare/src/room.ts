import type { Env } from './index'
import { HibernatingRoom } from './hibernation.mjs'

// Keep the platform event signatures checked against Cloudflare's runtime types.
export class Room implements DurableObject {
  private readonly room: HibernatingRoom

  constructor(ctx: DurableObjectState, env: Env) {
    this.room = new HibernatingRoom(ctx, env)
  }

  fetch(request: Request): Promise<Response> {
    return this.room.fetch(request)
  }

  webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): void {
    this.room.webSocketMessage(ws, message)
  }

  webSocketClose(ws: WebSocket, code: number, _reason: string, _wasClean: boolean): void {
    this.room.webSocketClose(ws, code)
  }

  webSocketError(ws: WebSocket, _error: unknown): void {
    this.room.webSocketError(ws)
  }

  alarm(): Promise<void> {
    return this.room.alarm()
  }
}
