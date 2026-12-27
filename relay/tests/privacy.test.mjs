import assert from 'node:assert/strict'
import { test } from 'node:test'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { createServer } from 'node:net'
import { fileURLToPath } from 'node:url'
import { serialize } from 'node:v8'
import { PushRooms } from '../server/memory.mjs'
import { audit } from '../server/protocol.mjs'
import { auth, DEVICE, fixture, push, RID, token, upgrade } from './wire.mjs'

const canaries = {
  token, ct: 'CT_CANARY_P97AU', enc: 'ENC_CANARY_24850', device_token: 'DEVICE_TOKEN_CANARY_3949',
  code: 'CODE_CANARY_7722', fallback_body: 'PRIVATE-PUSH-BODY-9724', fallback_title: 'PRIVATE-TITLE-8934',
}
const expectedFields = new Set(['timestamp', 'event', 'rid_prefix', 'bytes', 'status'])
const key = { rid: RID, device_id: DEVICE }

function assertClean(data) {
  for (const secret of [...Object.values(canaries), RID, DEVICE]) {
    assert.equal(data.includes(secret), false, 'secret found in diagnostics')
  }
}

function assertLogs(log) {
  assertClean(log)
  const records = log.trim().split('\n').map(x => JSON.parse(x))
  for (const row of records) {
    assert.ok(Object.keys(row).every(key => expectedFields.has(key)))
    if (row.rid_prefix) assert.equal(row.rid_prefix, RID.slice(0, 8))
    assert.ok(Number.isFinite(Date.parse(row.timestamp)))
  }
  return records
}

async function exercise(base) {
  const host = await upgrade(base + '/v1/ws?role=host&rid=' + RID, auth)
  const phone = await upgrade(base + '/v1/ws?role=client&rid=' + RID + '&code=' + canaries.code, auth)
  await host.online(true, 0)
  await Promise.all([phone.online(true, 1), host.online(true, 1)])
  phone.send({ t: 'enc', ct: canaries.ct })
  const received = await host.json()
  assert.equal(received.frame.ct, canaries.ct)
  host.send({ to: received.cid, frame: received.frame })
  assert.equal((await phone.json()).ct, canaries.ct)
  phone.socket.destroy()
  host.socket.destroy()
  const data = { ...key, ...canaries }
  assert.equal((await push(base, 'register', data, auth)).status, 200)
  assert.equal((await push(base, 'send', data, auth)).status, 200)
  assert.equal((await push(base, 'send', { ...data, enc: 'bad!' }, auth)).status, 400)
  assert.equal((await push(base, 'send', data)).status, 401)
}

test('privacy: real server child process captures every stdout/stderr byte through SIGTERM', { timeout: 15000 }, async t => {
  const probe = createServer()
  await new Promise(resolve => probe.listen(0, '127.0.0.1', resolve))
  const port = String(probe.address().port)
  await new Promise(resolve => probe.close(resolve))
  const child = spawn(process.execPath, [fileURLToPath(new URL('../server/server.mjs', import.meta.url))], {
    env: { RELAY_ACCESS_TOKEN: token, APNS_MODE: 'mock', HOST: '127.0.0.1', PORT: port },
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  t.after(() => { if (child.exitCode === null && !child.killed) child.kill('SIGKILL') })
  const exit = once(child, 'close')
  let out = '', err = ''
  child.stdout.on('data', chunk => { out += chunk })
  child.stderr.on('data', chunk => { err += chunk })
  await once(child.stdout, 'data')
  const base = 'http://127.0.0.1:' + port
  await exercise(base)
  const drain = await push(base, 'pending', key, auth)
  assert.equal(drain.body.items[0].enc, canaries.enc)
  child.kill('SIGTERM')
  assert.deepEqual(await exit, [0, null])
  assert.equal(err, '')
  const records = assertLogs(out)
  for (const event of ['ready', 'join', 'leave', 'http', 'shutdown']) assert.ok(records.some(r => r.event === event))
})

test('privacy: inspect actual memory store bytes, logger allowlist and atomic drain', async t => {
  const storage = new PushRooms()
  const logs = []
  t.mock.method(console, 'log', line => logs.push(line))
  const { base } = await fixture(t, { env: { RELAY_ACCESS_TOKEN: token }, push: storage, log: audit })
  await exercise(base)
  audit(canaries.ct, canaries.code, canaries.enc, canaries.token)
  audit('http', canaries.ct, canaries.device_token, canaries.enc)
  assert.equal(storage.stores.size, 1)
  const snapshot = serialize([...storage.stores].map(([name, store]) => [name, store.values, store.alarm]))
  assertClean(snapshot)
  const pending = await push(base, 'pending', key, auth)
  const { id, device_id, enc } = pending.body.items[0]
  assert.deepEqual(pending.body, { ok: true, items: [{ id, device_id, enc }] })
  assert.equal(enc, canaries.enc)
  assert.equal(device_id, DEVICE)
  assertLogs(logs.join('\n'))
})
