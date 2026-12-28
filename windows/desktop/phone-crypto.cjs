'use strict'
// Jarvis Mobile v1, byte layout shared with MobileCrypto.swift. All primitive
// operations use Node's OpenSSL bindings. Session keys exist only in memory.
const crypto = require('node:crypto')
const bytes = (v) => (Buffer.isBuffer(v) ? v : Buffer.from(v, 'utf8'))
const join = (...list) => Buffer.concat(list.map(bytes))
const encode = (b) => b.toString('base64url')
const object = (x) => x !== null && typeof x === 'object' && !Array.isArray(x)
const isUUID = (x) => typeof x === 'string' && /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(x)
const assert = (condition, code = 'malformed') => {
  if (!condition) throw Object.assign(Error(code), { code })
}
function decode(s, size, format = 'base64url') {
  assert(typeof s === 'string' && s.length > 0 && s.length <= 524288)
  const b = Buffer.from(s, format)
  assert((size === undefined || b.length === size) && b.toString(format) === s)
  return b
}
function be(n) {
  assert(Number.isSafeInteger(n) && n >= 0)
  const b = Buffer.alloc(8)
  b.writeBigUInt64BE(BigInt(n))
  return b
}
const hash = (...parts) =>
  crypto
    .createHash('sha256')
    .update(join(...parts))
    .digest('hex')
const derive = (ikm, salt, info) => Buffer.from(crypto.hkdfSync('sha256', ikm, bytes(salt), bytes(info), 32))
const publicKey = (crv, raw) =>
  crypto.createPublicKey({ key: { kty: 'OKP', crv, x: encode(raw) }, format: 'jwk' })
const generate = (type) => crypto.generateKeyPairSync(type).privateKey.export({ format: 'jwk' })
const identity = () => ({ signing: generate('ed25519'), agreement: generate('x25519') })
const secret = (key) => crypto.createPrivateKey({ key, format: 'jwk' })
const agree = (key, peer) =>
  crypto.diffieHellman({ privateKey: secret(key), publicKey: publicKey('X25519', peer) })
const hostRID = (keys) => hash('jarvis-host-route-v1:', decode(keys.signing.x, 32))
const deviceRID = (keys, device) =>
  hash('jarvis-device-route-v1:', decode(keys.signing.x, 32), decode(device.clientIK, 32))
const deviceName = (value) =>
  Array.from(typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f-\u009f]/gu, '') : '')
    .slice(0, 64)
    .join('')
function offer(keys, { relay, lan, name }, now = Date.now()) {
  const code = crypto.randomBytes(32),
    exp = Math.floor(now / 1000) + 600
  const rid = hash('jarvis-route-v1:', code)
  assert(lan || relay, 'unavailable')
  const fields = {
    v: '1',
    ...(relay ? { relay } : {}),
    ...(lan ? { lan } : {}),
    rid,
    pk: keys.agreement.x,
    ik: keys.signing.x,
    code: encode(code),
    exp,
    name: deviceName(name) || 'Windows',
  }
  const uri =
    'jarvis://pair?' +
    Object.entries(fields)
      .map(([k, v]) => k + '=' + encodeURIComponent(v))
      .join('&')
  return { uri, rid, code, exp }
}
function encrypt(data, key, iv, aad) {
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv, { authTagLength: 16 })
  cipher.setAAD(aad)
  return join(cipher.update(data), cipher.final(), cipher.getAuthTag())
}
function encryptedPush(payload, device) {
  const iv = crypto.randomBytes(12),
    key = decode(device.pushKey, 32)
  const enc = encode(
    join(iv, encrypt(bytes(JSON.stringify(payload)), key, iv, bytes('jarvis-push-v1:' + device.id))),
  )
  assert(enc.length <= 3000, 'oversized')
  return enc
}
function frameCipher(sid, c2s, s2c, server = true) {
  assert(isUUID(sid) && c2s.length === 32 && s2c.length === 32)
  let outgoing = 0,
    highest = 0,
    seen = 0n
  const prefix = server ? 'S2C\0' : 'C2S\0',
    other = server ? 'C2S\0' : 'S2C\0'
  return {
    sid,
    seal(payload) {
      assert(object(payload))
      const data = bytes(JSON.stringify(payload))
      assert(data.length <= 390000, 'oversized')
      const seq = outgoing + 1,
        suffix = be(seq)
      const raw = encrypt(data, server ? s2c : c2s, join(prefix, suffix), join(sid + ':', suffix))
      outgoing = seq
      return { t: 'enc', sid, seq, ct: raw.toString('base64') }
    },
    open(frame) {
      assert(frame.t === 'enc' && frame.sid === sid && Number.isSafeInteger(frame.seq) && frame.seq > 0)
      const { seq } = frame,
        raw = decode(frame.ct, undefined, 'base64')
      assert(raw.length >= 16)
      if (seq <= highest)
        assert(highest - seq < 64 && (seen & (1n << BigInt(highest - seq))) === 0n, 'replay')
      const suffix = be(seq),
        cipher = crypto.createDecipheriv('aes-256-gcm', server ? c2s : s2c, join(other, suffix), {
          authTagLength: 16,
        })
      cipher.setAuthTag(raw.subarray(-16))
      cipher.setAAD(join(sid + ':', suffix))
      const plaintext = join(cipher.update(raw.subarray(0, -16)), cipher.final())
      const value = JSON.parse(plaintext.toString('utf8'))
      assert(object(value))
      if (seq > highest) {
        seen = seq - highest >= 64 ? 1n : BigInt.asUintN(64, seen << BigInt(seq - highest)) | 1n
        highest = seq
      } else seen |= 1n << BigInt(highest - seq)
      return value
    },
  }
}
function handshake({ frame, room, keys, invite, devices, nonces, now = Date.now() }) {
  assert(
    object(frame) &&
      frame.t === 'hello' &&
      frame.v === 1 &&
      isUUID(frame.device_id) &&
      Number.isSafeInteger(frame.ts) &&
      Math.abs(now / 1000 - frame.ts) <= 120,
    'unauthenticated',
  )
  const id = frame.device_id,
    ik = decode(frame.client_ik, 32),
    pk = decode(frame.client_pk, 32),
    eph = decode(frame.client_eph, 32),
    nonce = decode(frame.nonce, 16)
  const macIK = decode(keys.signing.x, 32),
    macPK = decode(keys.agreement.x, 32),
    stamp = be(frame.ts)
  const known = devices.find((d) => d.id.toLowerCase() === id.toLowerCase())
  assert(!known?.revoked, 'revoked')
  for (const [k, expiry] of nonces) if (expiry <= now) nonces.delete(k)
  const token = frame.client_ik + ':' + frame.nonce
  assert(!nonces.has(token) && nonces.size < 4096, 'replay')
  const clientIK = publicKey('Ed25519', ik)
  if (frame.pair_proof !== undefined) {
    assert(
      !known &&
        frame.sig === undefined &&
        invite &&
        invite.exp > now / 1000 &&
        (!room || room === invite.rid || room === hostRID(keys)) &&
        !devices.some((d) => !d.revoked && d.clientIK === frame.client_ik),
      'unauthenticated',
    )
    const psk = derive(invite.code, 'jarvis-pair-v1', join(macIK, macPK))
    const tag = crypto
      .createHmac('sha256', psk)
      .update(join(ik, pk, eph, nonce, stamp))
      .digest()
    assert(crypto.timingSafeEqual(tag, decode(frame.pair_proof, 32)), 'unauthenticated')
  } else {
    assert(
      known &&
        known.id === id &&
        known.clientIK === frame.client_ik &&
        known.clientPK === frame.client_pk &&
        (!room || room === hostRID(keys) || room === deviceRID(keys, known)),
      'unauthenticated',
    )
    const message = join('jarvis-reauth-v1:', macIK, eph, nonce, stamp)
    assert(crypto.verify(null, message, clientIK, decode(frame.sig, 64)), 'unauthenticated')
  }
  const ephemeral = generate('x25519'),
    pub = decode(ephemeral.x, 32),
    serverNonce = crypto.randomBytes(16),
    sid = crypto.randomUUID()
  const shared = agree(keys.agreement, pk),
    ikm = join(agree(ephemeral, eph), shared),
    salt = join(nonce, serverNonce)
  const cipher = frameCipher(
    sid,
    derive(ikm, salt, 'jarvis-c2s-v1:' + sid),
    derive(ikm, salt, 'jarvis-s2c-v1:' + sid),
  )
  const signature = crypto.sign(
    null,
    join('jarvis-srv-hello-v1:', ik, eph, pub, nonce, serverNonce),
    secret(keys.signing),
  )
  const hello = {
    t: 'server_hello',
    v: 1,
    mac_ik: keys.signing.x,
    mac_pk: keys.agreement.x,
    mac_eph: ephemeral.x,
    server_nonce: encode(serverNonce),
    session_id: sid,
    server_sig: encode(signature),
  }
  const device = known
    ? { ...known, lastSeen: now }
    : {
        id,
        clientIK: frame.client_ik,
        clientPK: frame.client_pk,
        pushKey: encode(derive(shared, 'jarvis-push-v1', join(macIK, ik))),
        name: deviceName(frame.device_name) || 'iPhone',
        access: 'read',
        lastSeen: now,
        pairedAt: now,
      }
  nonces.set(token, now + 241000)
  return { hello, cipher, device, fresh: !known }
}
module.exports = {
  identity,
  offer,
  handshake,
  frameCipher,
  encryptedPush,
  hostRID,
  deviceRID,
  hash,
  isUUID,
  assert,
  object,
  decode,
  deviceName,
}
