import { connect } from 'node:http2'
import { createPrivateKey, createSign } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { appleRequest, APNS_TIMEOUT, checkConfig, jwtInput, JWT_LIFETIME } from './apple.mjs'
import { Failure, requireThat } from './protocol.mjs'

export class Apns {
  #sessions = new Map()
  #key
  #token
  #env
  #connect

  constructor(env, connectSession = connect) {
    checkConfig(env)
    const pem = env.APNS_KEY_PEM?.replace(/\\n/g, '\n') || readFileSync(env.APNS_KEY_PATH, 'utf8')
    this.#key = createPrivateKey(pem)
    requireThat(this.#key.asymmetricKeyType === 'ec' &&
      this.#key.asymmetricKeyDetails?.namedCurve === 'prime256v1', 503)
    this.#env = env
    this.#connect = connectSession
  }

  jwt(now = Math.floor(Date.now() / 1000)) {
    const cached = this.#token
    if (cached && now >= cached.iat && now - cached.iat < JWT_LIFETIME) return cached.value
    const input = jwtInput(this.#env, now)
    const signer = createSign('SHA256')
    signer.update(input)
    signer.end()
    const signature = signer.sign({ key: this.#key, dsaEncoding: 'ieee-p1363' })
    const value = input + '.' + signature.toString('base64url')
    this.#token = { value, iat: now }
    return value
  }

  #session(origin) {
    let session = this.#sessions.get(origin)
    if (session && !session.closed && !session.destroyed) return session
    session = this.#connect(origin)
    const forget = () => {
      if (this.#sessions.get(origin) === session) this.#sessions.delete(origin)
    }
    session.on('error', forget)
    session.once('close', forget)
    session.once('goaway', () => { forget(); session.close() })
    session.setTimeout(60_000, () => session.close())
    this.#sessions.set(origin, session)
    return session
  }

  async send(data) {
    const { origin, path, headers, body } = appleRequest(this.#env, this.jwt(), data)
    try {
      await new Promise((resolve, reject) => {
        const session = this.#session(origin)
        const stream = session.request({ ':method': 'POST', ':path': path, ...headers })
        // Absolute deadline covers DNS, TLS, and APNs streams that never finish.
        const timer = setTimeout(() => { stream.destroy(); session.destroy() }, APNS_TIMEOUT)
        let status
        stream.once('response', response => { status = response[':status'] })
        stream.on('error', reject)
        stream.once('close', () => {
          clearTimeout(timer)
          if (status === 200 && stream.rstCode === 0) resolve()
          else reject(new Failure(502))
        })
        stream.resume() // Drain but never retain, log or forward Apple's errors.
        stream.end(body)
      })
    } catch {
      throw new Failure(502)
    }
  }

  close() {
    for (const session of this.#sessions.values()) session.destroy()
    this.#sessions.clear()
  }
}
