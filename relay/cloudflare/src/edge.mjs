import {
  audit, failure, mode, parsePush, parseRoute, publicPage, readJSON,
} from '../../server/protocol.mjs'
import { digest } from '../../server/push.mjs'
import { appleSender } from './apns.mjs'

// Workerd's clock is zero at module initialization. Start it on the first event.
let started

export async function edgeFetch(request, env) {
  started ??= Date.now()
  let rid, result
  try {
    const url = new URL(request.url)
    const route = parseRoute(request.method, url, request.headers.get('authorization'), env,
      request.headers.get('upgrade')?.toLowerCase() === 'websocket')
    if (mode(env) === 'apns') await appleSender(env).ready()
    if (route.path === '/' || route.path === '/health') {
      return publicPage(route.path, env, started, url.origin, 'Cloudflare Workers')
    }
    // Build a fresh internal request. Do not forward client credentials, arbitrary
    // query parameters, HTTP headers, fallback text or the original request URL.
    let internal
    if (route.path === '/v1/ws') {
      rid = route.rid
      internal = new Request('https://room.internal/v1/ws', {
        headers: { Upgrade: 'websocket', 'x-role': route.role, 'x-conn': route.conn },
      })
    } else {
      const body = request.method === 'POST'
        ? await readJSON(request.body || [], request.headers.get('content-length')) : null
      const data = parsePush(route, body, env)
      rid = data.rid
      internal = new Request('https://room.internal' + route.path, {
        method: 'POST', body: JSON.stringify(data),
      })
    }
    const id = env.ROOMS.idFromName(await digest('room:' + rid))
    result = await env.ROOMS.get(id).fetch(internal)
  } catch (error) {
    result = failure(error)
  }
  audit('http', rid, undefined, result.status)
  return result
}
