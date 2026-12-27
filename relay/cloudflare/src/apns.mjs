import { appleRequest, APNS_TIMEOUT, b64url, checkConfig, jwtInput, JWT_LIFETIME } from '../../server/apple.mjs'
import { Failure, requireThat } from '../../server/protocol.mjs'

export class WebApns {
  #key
  #token
  #env
  #fetch

  constructor(env, transport = (url, options) => fetch(url, options)) {
    checkConfig(env)
    requireThat(typeof env.APNS_KEY_PEM === 'string' && !!env.APNS_KEY_PEM, 503)
    this.#env = env
    this.#fetch = transport
  }

  async ready() {
    if (this.#key) return
    try {
      const text = this.#env.APNS_KEY_PEM.replace(/\\n/g, '\n')
        .replace(/-----(BEGIN|END) PRIVATE KEY-----|\s/g, '')
      this.#key = await crypto.subtle.importKey('pkcs8', Uint8Array.from(atob(text), c => c.charCodeAt(0)),
        { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'])
    } catch {
      throw new Failure(503)
    }
  }

  async jwt(now = Math.floor(Date.now() / 1000)) {
    const cached = this.#token
    if (cached && now >= cached.iat && now - cached.iat < JWT_LIFETIME) return cached.value
    await this.ready()
    const input = jwtInput(this.#env, now)
    const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, this.#key,
      new TextEncoder().encode(input))
    const value = input + '.' + b64url(new Uint8Array(sig))
    this.#token = { value, iat: now }
    return value
  }

  async send(data) {
    const { origin, path, headers, body } = appleRequest(this.#env, await this.jwt(), data)
    try {
      const response = await this.#fetch(origin + path, {
        method: 'POST', headers, body, redirect: 'error', signal: AbortSignal.timeout(APNS_TIMEOUT),
      })
      await response.body?.cancel()
      if (response.status !== 200) throw new Failure(502)
    } catch {
      throw new Failure(502)
    }
  }
}

// Cache within this isolate only. Different environments cannot reuse one another's JWT.
const senders = new WeakMap()
export function appleSender(env) {
  if (!senders.has(env)) senders.set(env, new WebApns(env))
  return senders.get(env)
}
