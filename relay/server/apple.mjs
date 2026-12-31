import { requireThat } from './protocol.mjs'

export const JWT_LIFETIME = 50 * 60
export const APNS_TIMEOUT = 10_000

export function checkConfig(env) {
  for (const id of [env.APNS_KEY_ID, env.APNS_TEAM_ID]) {
    requireThat(typeof id === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(id), 503)
  }
  requireThat(typeof env.APNS_BUNDLE_ID === 'string' && /^[A-Za-z0-9.-]{1,255}$/.test(env.APNS_BUNDLE_ID), 503)
}

export function b64url(bytes) {
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

export function jwtInput(env, iat) {
  const part = obj => b64url(new TextEncoder().encode(JSON.stringify(obj)))
  return part({ alg: 'ES256', kid: env.APNS_KEY_ID }) + '.' + part({ iss: env.APNS_TEAM_ID, iat })
}

export function appleRequest(env, jwt, { id, device_id, device_token, enc, sandbox }) {
  const body = JSON.stringify({
    aps: {
      alert: { title: 'MemoraX Work', body: '有新的进展，点击查看' },
      'mutable-content': 1, sound: 'default', category: 'JARVIS_UPDATE',
    },
    jarvis_v: 1, device_id, enc,
  })
  requireThat(new TextEncoder().encode(body).byteLength <= 4096, 413)
  return {
    origin: sandbox ? 'https://api.sandbox.push.apple.com' : 'https://api.push.apple.com',
    path: '/3/device/' + encodeURIComponent(device_token),
    headers: {
      authorization: 'bearer ' + jwt, 'apns-topic': env.APNS_BUNDLE_ID,
      'apns-push-type': 'alert', 'apns-priority': '10', 'apns-id': id,
      'content-type': 'application/json',
    },
    body,
  }
}
