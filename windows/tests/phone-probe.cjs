'use strict'
const assert = require('node:assert/strict')
const crypto = require('node:crypto')
const { randomUUID, randomBytes } = crypto
const { frameCipher, decode } = require('../desktop/phone-crypto.cjs')
function client(uri, id = randomUUID(), name = 'Windows Test iPhone') {
  const params = new URL(uri).searchParams
  const macIK = decode(params.get('ik'), 32),
    macPK = decode(params.get('pk'), 32),
    pairSecret = decode(params.get('code'), 32)
  const join = (...s) => Buffer.concat(s.map((p) => (Buffer.isBuffer(p) ? p : Buffer.from(p))))
  const pair = (type) => crypto.generateKeyPairSync(type)
  const pub = (keys) => keys.publicKey.export({ format: 'jwk' }).x
  const raw = (keys) => decode(pub(keys), 32)
  const key = (crv, buf) =>
    crypto.createPublicKey({ key: { kty: 'OKP', crv, x: buf.toString('base64url') }, format: 'jwk' })
  const derive = (data, salt, info) => Buffer.from(crypto.hkdfSync('sha256', data, salt, info, 32))
  const ik = pair('ed25519'),
    pk = pair('x25519')
  const shared = crypto.diffieHellman({ privateKey: pk.privateKey, publicKey: key('X25519', macPK) })
  const pushKey = derive(shared, 'jarvis-push-v1', join(macIK, raw(ik)))
  const next = (resume = false, ts = Math.floor(Date.now() / 1000)) => {
    const eph = pair('x25519'),
      nonce = randomBytes(16),
      timestamp = Buffer.alloc(8)
    timestamp.writeBigUInt64BE(BigInt(ts))
    const hello = {
      t: 'hello',
      v: 1,
      device_id: id,
      device_name: name,
      ts,
      nonce: nonce.toString('base64url'),
      client_eph: pub(eph),
      client_pk: pub(pk),
      client_ik: pub(ik),
    }
    if (resume)
      hello.sig = crypto
        .sign(null, join('jarvis-reauth-v1:', macIK, raw(eph), nonce, timestamp), ik.privateKey)
        .toString('base64url')
    else {
      const psk = derive(pairSecret, 'jarvis-pair-v1', join(macIK, macPK))
      hello.pair_proof = crypto
        .createHmac('sha256', psk)
        .update(join(raw(ik), raw(pk), raw(eph), nonce, timestamp))
        .digest('base64url')
    }
    function agreed(server) {
      assert.equal(server.t, 'server_hello')
      const sid = server.session_id,
        peer = decode(server.mac_eph, 32),
        serverNonce = decode(server.server_nonce, 16)
      assert.ok(
        crypto.verify(
          null,
          join('jarvis-srv-hello-v1:', raw(ik), raw(eph), peer, nonce, serverNonce),
          key('Ed25519', macIK),
          decode(server.server_sig, 64),
        ),
      )
      const ephemeral = crypto.diffieHellman({ privateKey: eph.privateKey, publicKey: key('X25519', peer) })
      const secrets = join(ephemeral, shared),
        salt = join(nonce, serverNonce)
      return frameCipher(
        sid,
        derive(secrets, salt, 'jarvis-c2s-v1:' + sid),
        derive(secrets, salt, 'jarvis-s2c-v1:' + sid),
        false,
      )
    }
    return { hello, agreed }
  }
  return { id, next, pushKey }
}

module.exports = { client }
