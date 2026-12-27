import { equalSecret, mode, requireThat } from './protocol.mjs'

export const TTL = 24 * 60 * 60 * 1000
const CAP = 100
const utf8 = new TextEncoder()
const bytes = value => utf8.encode(value)

export async function digest(value) {
  const result = await crypto.subtle.digest('SHA-256', bytes(value))
  return [...new Uint8Array(result)].map(b => b.toString(16).padStart(2, '0')).join('')
}

// Additional storage wrapping protects against accidental dumps of opaque tokens
// and wire ciphertext. The routing capability is known to this relay; this layer
// is NOT device E2EE. Only the paired devices have the real push key.
async function storageKey(rid, device) {
  const material = await crypto.subtle.importKey('raw', bytes(rid), 'HKDF', false, ['deriveKey'])
  return crypto.subtle.deriveKey({
    name: 'HKDF', hash: 'SHA-256', salt: bytes(device), info: bytes('jarvis-relay-storage-v1'),
  }, material, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt'])
}

async function seal(key, id, value) {
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const box = await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: bytes(id) },
    key, bytes(JSON.stringify(value)))
  return { iv, box }
}

async function open(key, id, { iv, box }) {
  const result = await crypto.subtle.decrypt({ name: 'AES-GCM', iv, additionalData: bytes(id) }, key, box)
  return JSON.parse(new TextDecoder().decode(result))
}

async function remove(tx, entries) {
  if (entries.length) await tx.delete(entries.map(entry => entry.id))
}

// One storage namespace per rid. A bounded index per device and one value per
// message keep individual KV values small even for 100 full-size notifications.
export async function handlePush(data, store, env, sender, now = Date.now()) {
  const { rid, device_id, path, enc, sandbox, device_token, host_secret_hash } = data
  const current = mode(env)
  const slot = await digest('device:' + rid + ':' + device_id)
  const tokenKey = 'token:' + slot
  const queueKey = 'queue:' + slot
  const key = await storageKey(rid, device_id)

  if (path === '/v1/push/register') {
    const proof = host_secret_hash && await digest('register:' + host_secret_hash)
    const record = await seal(key, tokenKey, { device_token, sandbox })
    await store.transaction(async tx => {
      if (proof) {
        const existing = await tx.get('owner')
        requireThat(!existing || equalSecret(existing, proof), 403)
        if (!existing) await tx.put('owner', proof)
      }
      await tx.put(tokenKey, record)
    })
    return { ok: true }
  }

  if (path === '/v1/push/pending') {
    const records = await store.transaction(async tx => {
      const queue = await tx.get(queueKey) || []
      if (!queue.length) return []
      const live = queue.filter(entry => entry.expires > now).map(entry => entry.id)
      const values = live.length ? await tx.get(live) : new Map()
      await remove(tx, queue)
      await tx.delete(queueKey)
      return live.map(id => [id, values.get(id)])
    })
    const items = await Promise.all(records.map(async ([id, value]) => ({
      id, device_id, enc: await open(key, id, value),
    })))
    return { ok: true, items }
  }

  const id = crypto.randomUUID()
  if (current === 'apns') {
    const record = await store.get(tokenKey)
    requireThat(record, 404)
    const registered = await open(key, tokenKey, record)
    await sender.send({
      id, device_id, enc, device_token: registered.device_token,
      sandbox: sandbox ?? registered.sandbox ?? true,
    })
    return { ok: true, delivered: 'apns', mode: current, id }
  }

  const sealed = await seal(key, id, enc)
  await store.transaction(async tx => {
    const entries = await tx.get(queueKey) || []
    const live = entries.filter(entry => entry.expires > now)
    await remove(tx, entries.filter(entry => entry.expires <= now))
    if (live.length >= CAP) await remove(tx, live.splice(0, live.length - CAP + 1))
    const expires = now + TTL
    live.push({ id, expires })
    await tx.put(id, sealed)
    await tx.put(queueKey, live)
    const alarm = await tx.getAlarm()
    if (alarm === null || expires < alarm) await tx.setAlarm(expires)
  })
  return { ok: true, delivered: 'queued', mode: current, id }
}

export async function expireQueues(store, now = Date.now()) {
  await store.transaction(async tx => {
    let next = Infinity
    for (const [key, queue] of await tx.list({ prefix: 'queue:' })) {
      const dead = queue.filter(entry => entry.expires <= now)
      const live = queue.filter(entry => entry.expires > now)
      await remove(tx, dead)
      if (live.length === 0) await tx.delete(key)
      else {
        if (dead.length) await tx.put(key, live)
        for (const entry of live) next = Math.min(next, entry.expires)
      }
    }
    if (Number.isFinite(next)) await tx.setAlarm(next)
    else await tx.deleteAlarm()
  })
}
