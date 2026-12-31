// Shared by both deployments. No node imports in the wire protocol.
export const MAX_BYTES = 512 * 1024
export const MAX_BODY = 8192
export const HEARTBEAT_MS = 20_000
export const RID = /^[0-9a-f]{64}$/
const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
const methods = new Map([
  ['/', 'GET'], ['/health', 'GET'], ['/v1/ws', 'GET'],
  ['/v1/push/register', 'POST'], ['/v1/push/send', 'POST'], ['/v1/push/pending', 'GET'],
])

export class Failure extends Error {
  constructor(status) {
    super('Relay request rejected')
    this.status = status
  }
}

export function requireThat(condition, status = 400) {
  if (!condition) throw new Failure(status)
}

export function mode(env) {
  const name = env.APNS_MODE || 'queue'
  requireThat(['apns', 'mock', 'queue'].includes(name), 503)
  return name
}

// Compare the complete value without a prefix-dependent early exit.
export function equalSecret(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string') return false
  let different = a.length ^ b.length
  for (let i = 0; i < b.length; i++) different |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return different === 0
}

export function parseRoute(method, url, authorization, env, upgrade = false) {
  const { pathname: path, searchParams: query } = url
  requireThat(methods.has(path), 404)
  requireThat(methods.get(path) === method, 405)
  if (upgrade) requireThat(path === '/v1/ws')
  if (path === '/' || path === '/health') return { path }
  if (env.RELAY_ACCESS_TOKEN) {
    requireThat(equalSecret(authorization, 'Bearer ' + env.RELAY_ACCESS_TOKEN), 401)
  }
  if (method === 'POST') return { path }
  const rid = query.get('rid')
  requireThat(RID.test(rid) && query.getAll('rid').length === 1)
  if (path === '/v1/ws') {
    requireThat(upgrade, 426)
    const role = query.get('role')
    const conn = query.get('conn') || ''
    requireThat((role === 'host' || role === 'client') && query.getAll('role').length === 1)
    requireThat(query.getAll('conn').length <= 1 && /^[A-Za-z0-9._~-]{0,128}$/.test(conn))
    return { path, rid, role, conn }
  }
  const device_id = query.get('device_id')
  requireThat(UUID.test(device_id) && query.getAll('device_id').length === 1)
  return { path, rid, device_id }
}

// Bound the body even when the transport uses chunked transfer encoding.
export async function readJSON(chunks, length) {
  if (length != null) requireThat(Number(length) <= MAX_BODY, 413)
  const bytes = new Uint8Array(MAX_BODY)
  let used = 0
  for await (const chunk of chunks) {
    requireThat(used + chunk.length <= MAX_BODY, 413)
    bytes.set(chunk, used)
    used += chunk.length
  }
  try {
    return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, used)))
  } catch {
    throw new Failure(400)
  }
}

// Only these fields cross the storage boundary. Ignore caller-supplied fallback text.
export function parsePush(route, body, env) {
  if (route.path === '/v1/push/pending') return route
  requireThat(body && typeof body === 'object')
  const { rid, device_id, device_token, host_secret_hash, enc, sandbox } = body
  requireThat(typeof rid === 'string' && RID.test(rid))
  requireThat(typeof device_id === 'string' && UUID.test(device_id))
  requireThat(sandbox === undefined || typeof sandbox === 'boolean')
  const data = { path: route.path, rid, device_id, sandbox }
  if (route.path === '/v1/push/register') {
    requireThat(typeof device_token === 'string' && /^[A-Za-z0-9_-]{1,512}$/.test(device_token))
    if (!env.RELAY_ACCESS_TOKEN) {
      requireThat(typeof host_secret_hash === 'string' && RID.test(host_secret_hash), 401)
      data.host_secret_hash = host_secret_hash
    }
    return { ...data, device_token }
  }
  requireThat(route.path === '/v1/push/send')
  requireThat(typeof enc === 'string' && /^[A-Za-z0-9_-]{1,3000}$/.test(enc))
  return { ...data, enc }
}

const headers = {
  'cache-control': 'no-store',
  'referrer-policy': 'no-referrer',
  'x-content-type-options': 'nosniff',
  'content-security-policy': "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
}

export function json(data, status = 200) {
  return Response.json(data, { status, headers })
}

export function failure(error) {
  const status = error instanceof Failure ? error.status : 500
  const response = json({ ok: false }, status)
  if (status === 401) response.headers.set('www-authenticate', 'Bearer')
  if (status === 426) response.headers.set('sec-websocket-version', '13')
  return response
}

export function publicPage(path, env, started, origin, platform) {
  const apnsMode = mode(env)
  if (path === '/health') {
    return json({ ok: true, service: 'jarvis-relay', version: '1.0.0', apnsMode,
      uptimeSec: Math.max(0, Math.floor((Date.now() - started) / 1000)) })
  }
  // origin comes exclusively from URL.origin or a validated Host, never the request target.
  const base = /^https?:\/\/[a-z0-9.:[\]-]+$/i.test(origin) ? origin : ''
  const page = [
    '<!DOCTYPE html><html lang="zh-Hans"><meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width,initial-scale=1">',
    '<title>MemoraX Work Relay · 中继状态</title><style>',
    ':root{color-scheme:dark}body{font:16px/1.6 system-ui;background:#0a1423;color:#eff5ff;margin:0}',
    'main{margin:11vh auto;max-width:39rem;padding:2rem}h1{font-size:clamp(2rem,8vw,3.6rem);margin:.3em 0}',
    'b{color:#79e9c0}p,dt{color:#b2c3d9}dl{border-block:1px solid #2f4158;padding:1rem 0}',
    'dd{margin:0 0 .7rem;overflow-wrap:anywhere}code{font-size:1.04rem}</style><main>',
    '<b>● 服务就绪 · Ready</b><h1>MemoraX Work Relay</h1><b>端到端加密 · Zero-knowledge</b>',
    '<dl><dt>中继地址 · Server URL</dt><dd><code>', base, '</code></dd>',
    '<dt>部署方式 · Relay</dt><dd>', platform, '</dd><dt>推送模式 · APNs</dt><dd>', apnsMode,
    '</dd></dl><p>请在 Mac 上填写中继地址，然后用 iPhone 扫描配对二维码。</p>',
    '<p lang="en">Enter this URL on your Mac, then scan its pairing QR code with your iPhone.</p>',
    '</main></html>',
  ].join('')
  return new Response(page, { headers: { ...headers, 'content-type': 'text/html; charset=utf-8' } })
}

// Fixed event names and scalar allowlist. Never pass exception objects, URLs or headers.
const events = new Set(['ready', 'shutdown', 'startup_failed', 'http', 'upgrade', 'join', 'leave'])
export function audit(event, rid, bytes, status) {
  if (!events.has(event)) return
  const row = { timestamp: new Date().toISOString(), event }
  if (typeof rid === 'string' && RID.test(rid)) row.rid_prefix = rid.slice(0, 8)
  if (Number.isSafeInteger(bytes) && bytes >= 0) row.bytes = bytes
  if (Number.isInteger(status) && status >= 100 && status <= 599) row.status = status
  console.log(JSON.stringify(row))
}
