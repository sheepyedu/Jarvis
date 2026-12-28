'use strict'
// Exercise the actual worker transport, consent boundary and local reader
// without starting Electron or touching any installed account.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { setTimeout: delay } = require('node:timers/promises')
const { EventEmitter } = require('node:events')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { startWorker } = require('../desktop/source-worker.cjs')

async function useWorker(t) {
  const base = process.env.JARVIS_TEST_ROOT || (process.platform === 'win32' ? __dirname : os.tmpdir())
  fs.mkdirSync(base, { recursive: true })
  const root = fs.realpathSync(fs.mkdtempSync(path.join(base, 'connector-integration-')))
  const vault = new Map(),
    picked = { file: null },
    powerMonitor = new EventEmitter()
  const options = {
    root,
    sandbox: true,
    powerMonitor,
    service: process.env.JARVIS_SERVICE || path.resolve(__dirname, '../service'),
    python: process.env.JARVIS_PYTHON || path.resolve(__dirname, '../../connectors/.venv/bin/python'),
    pick: async () => picked.file,
    getSecret: (key) => vault.get(key) ?? null,
    setSecret: (key, value) => (value == null ? vault.delete(key) : vault.set(key, value)),
    openExternal: async () => assert.fail('unexpected network authorization'),
    emit: () => {},
  }
  let worker = await startWorker(options)
  t.after(async () => {
    try {
      await worker.dispose()
      assert.equal(powerMonitor.listenerCount('resume'), 0)
    } finally {
      fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 200 })
    }
  })
  return {
    root,
    picked,
    vault,
    call: (method, payload) => worker.handle(method, payload),
    sign: (sources) => worker.visibility(sources),
    forget: (ids) => worker.forgetActivity(ids),
    restart: async () => {
      await worker.dispose()
      worker = await startWorker(options)
    },
  }
}

async function filter(call, sources, policy = 'unit') {
  const { port } = await call('hook', { enabled: true, sources, policy })
  const token = await call('token')
  const endpoint = 'http://127.0.0.1:' + port + '/v1/filter/batches/'
  const headers = { Authorization: 'Bearer ' + token }
  return async () => {
    for (let i = 0; i < 250; i++) {
      const response = await fetch(endpoint + 'next', { headers })
      if (response.status === 204) {
        await delay(30)
        continue
      }
      assert.equal(response.status, 200)
      const batch = response.headers.get('x-batch')
      const lines = (await response.text()).split('\n').filter(Boolean)
      assert.equal(+response.headers.get('x-count'), lines.length)
      assert.equal(response.headers.get('x-policy'), policy)
      const source = response.headers.get('x-source')
      return {
        source,
        rows: lines.map((line) => JSON.parse(line).payload),
        async commit(mask) {
          const result = await fetch(endpoint + batch + '/result', {
            method: 'POST',
            headers: {
              ...headers,
              'X-Policy': policy,
              'X-Lease': response.headers.get('x-lease'),
              'X-Keep': mask,
            },
            body: lines
              .filter((_, i) => mask[i] === '1')
              .map((x) => x + '\n')
              .join(''),
          })
          await result.text()
          return result.status
        },
      }
    }
    throw Error('No local filtering batch received')
  }
}

test('worker + Python → Hook → export → import → Hook → restart never republishes excluded text', async (t) => {
  const { root, picked, call, restart, sign } = await useWorker(t)
  const dir = path.join(root, '会话')
  fs.mkdirSync(dir)
  const file = path.join(dir, 'rollout-connector.jsonl')
  const events = ['accepted 📄', 'deny-before-storage', 'accepted-until-import'].map((message, i) =>
    JSON.stringify({
      timestamp: new Date(1700000000000 + i).toISOString(),
      type: 'event_msg',
      payload: { type: 'user_message', message },
    }),
  )
  fs.writeFileSync(file, events.join('\n') + '\n')
  const first = sign(['codex'])
  const next = await filter(call, null)
  const connect = call('connect', { source: 'codex', config: { path: dir } })
  connect.catch(() => {})
  const lease = await next()
  assert.equal(lease.source, 'codex')
  assert.equal(lease.rows.length, 3)
  assert.equal((await call('records')).total, 0)
  assert.equal(await lease.commit('101'), 200)
  const a = await connect
  assert.equal(a.count, 2)
  assert.notEqual(sign(['codex']), first)
  const matches = await call('records', { query: 'deny-before-storage' })
  assert.equal(matches.total, 0)
  for (const entry of fs.readdirSync(root).filter((x) => x.startsWith('connector-store.sqlite3'))) {
    assert.ok(!fs.readFileSync(path.join(root, entry)).includes('deny-before-storage'))
  }
  const exported = await call('export', { id: a.id, confirm: true })
  const raw = fs.readFileSync(exported.file, 'utf8')
  assert.equal(exported.count, 2)
  assert.ok(raw.includes('accepted 📄'))
  assert.ok(!raw.includes('deny-before-storage'))
  assert.ok(!raw.includes('会话'))
  assert.ok(!raw.includes(a.id))
  picked.file = exported.file
  const def = await call('import')
  assert.equal(def.thirdParty, true)
  assert.equal((await call('records', { source: def.id })).total, 0)
  const reimport = call('connect', { source: def.id })
  reimport.catch(() => {})
  const approval = await next()
  assert.equal(approval.source, def.id)
  assert.equal(approval.rows.length, 2)
  assert.equal(await approval.commit('10'), 200)
  const b = await reimport
  assert.equal(b.count, 1)
  await call('disconnect', { id: a.id })
  assert.equal(sign(['codex']), first)
  const imported = sign([def.id])
  await restart()
  assert.equal(sign([def.id]), imported)
  const after = await call('records')
  assert.equal(after.total, 1)
  assert.equal(after.records[0].body, 'accepted 📄')
  assert.equal((await call('list')).hook.online, true)
  await call('hook', { enabled: true, sources: null, policy: 'changed' })
  assert.notEqual(sign([def.id]), imported)
  assert.equal((await call('records')).total, 0)
  await assert.rejects(call('export', { id: b.id, confirm: true }), /consent/)
})

test('worker export protects private records across restart and independent account pauses', async (t) => {
  const { call, restart, sign, vault } = await useWorker(t)
  const a = await call('connect', { source: 'notion', config: { token: 'testonly-first-account' } })
  const b = await call('connect', { source: 'notion', config: { token: 'testonly-second-account' } })
  assert.equal(vault.size, 2)
  const previous = sign(['notion'])
  await call('update', { id: a.id, enabled: false })
  assert.notEqual(sign(['notion']), previous)
  assert.equal((await call('records', { account: a.id })).total, 0)
  assert.equal((await call('records', { account: b.id })).total, 3)
  await restart()
  await assert.rejects(call('export', { id: a.id, confirm: true }), /consent/)
  await assert.rejects(call('export', { id: b.id }), /consent/)
  const excluded = await call('export', { id: b.id, confirm: true, includePrivate: 'true' })
  assert.equal(excluded.count, 2)
  const text = fs.readFileSync(excluded.file, 'utf8')
  assert.ok(!text.includes('客户反馈'))
  assert.ok(!text.includes('testonly-'))
  const included = await call('export', { id: b.id, confirm: true, includePrivate: true })
  assert.equal(included.count, 3)
  assert.ok(fs.readFileSync(included.file, 'utf8').includes('客户反馈'))
  await call('disconnect', { id: a.id })
  assert.equal(vault.size, 1)
  await call('disconnect', { id: b.id })
  assert.equal(vault.size, 0)
})

test('worker invalidates outstanding leases when activity is withdrawn, even after a restart', async (t) => {
  const { call, forget, restart } = await useWorker(t)
  const next = await filter(call, ['jarvis'])
  const message = { id: 'withdrawn', title: 'Sample', body: 'late reply', updated: Date.now() }
  const pending = call('activity', message)
  pending.catch(() => {})
  const batch = await next()
  assert.equal(batch.source, 'jarvis')
  await forget([message.id])
  assert.equal(await batch.commit('1'), 409)
  assert.equal(await pending, false)
  assert.equal(await call('activity', message), false)
  await restart()
  assert.equal((await call('records', { source: 'jarvis' })).total, 0)
})

test('worker cancels an in-flight snapshot without erasing the last approved generation', async (t) => {
  const { call } = await useWorker(t)
  const next = await filter(call, ['notion'])
  const create = call('connect', { source: 'notion' })
  create.catch(() => {})
  assert.equal(await (await next()).commit('011'), 200)
  const a = await create
  const prior = await call('records', { account: a.id })
  const pending = call('sync', { id: a.id })
  pending.catch(() => {})
  const lease = await next()
  await call('cancel', { id: a.id })
  await assert.rejects(pending, /cancelled/)
  assert.equal(await lease.commit('111'), 409)
  assert.deepEqual(await call('records', { account: a.id }), prior)
})
test('local conversation selection is applied before data reaches the worker API and Hook', async (t) => {
  const { call, root, restart } = await useWorker(t)
  const source = 'messages'
  const file = path.join(root, '聊天.json')
  const publicRow = { chat: 'Design & research', text: 'scheduled', timestamp: 1710000000, direction: 'sent' }
  const privateRow = { chat: 'Private', text: 'not-selected', timestamp: 1710000001, direction: 'received' }
  fs.writeFileSync(file, JSON.stringify([publicRow, privateRow]))
  const next = await filter(call, [source])
  const inventory = await call('inventory', { source, config: { path: file } })
  assert.deepEqual(
    inventory.choices.map((r) => r.title),
    [publicRow.chat, privateRow.chat],
  )
  assert.ok(!JSON.stringify(inventory).includes(privateRow.text))
  assert.equal((await call('records')).total, 0)
  const scope = inventory.choices[0].id
  await assert.rejects(call('connect', { source, config: { path: file, scope: '' } }), /scope/)
  const pending = call('connect', { source, config: { path: file, scope } })
  pending.catch(() => {})
  const lease = await next()
  assert.deepEqual(
    lease.rows.map((r) => r.body),
    [publicRow.text],
  )
  assert.equal(await lease.commit('1'), 200)
  const a = await pending
  assert.equal(a.count, 1)
  await restart()
  fs.writeFileSync(file, JSON.stringify([privateRow]))
  await assert.rejects(call('sync', { id: a.id }), /missing_scope/)
  const current = await call('records', { account: a.id })
  assert.equal(current.total, 1)
  assert.equal(current.records[0].body, publicRow.text)
})
