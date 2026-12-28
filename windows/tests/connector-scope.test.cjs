'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { DatabaseSync } = require('node:sqlite')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { createConnectors, scopeFingerprintReader, visibilityReader } = require('../desktop/connectors.cjs')
const { startWorker } = require('../desktop/source-worker.cjs')

async function fixture(t, worker = false) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'qa-h-scope-'))
  const vault = new Map()
  let current, reader, scope, visible
  const state = {
    records: [{ id: 'one', title: 'Synthetic', body: 'First', updated: 1700000000000 }],
    identity: 'qa-scope',
  }
  const options = {
    root,
    sandbox: true,
    emit() {},
    getSecret: (k) => vault.get(k) || null,
    setSecret: (k, v) => (v ? vault.set(k, v) : vault.delete(k)),
    testAdapter: async () => {
      if (state.fail) throw Error('unavailable')
      return state
    },
  }
  const restart = async () => {
    reader?.close()
    if (current) {
      await current.dispose()
      assert.equal(current.scopeFingerprint(['codex']), 'closed')
    }
    current = worker ? await startWorker(options) : createConnectors(options)
    reader = new DatabaseSync(path.join(root, 'connector-store.sqlite3'), { readOnly: true })
    scope = scopeFingerprintReader(reader)
    visible = visibilityReader(reader)
  }
  t.after(async () => {
    reader?.close()
    await current?.dispose()
    fs.rmSync(root, { force: true, recursive: true, maxRetries: 12, retryDelay: 100 })
  })
  await restart()
  return {
    state,
    restart,
    call: (m, p = {}) => current.handle(m, p),
    scope: (keys) => {
      const value = current.scopeFingerprint(keys)
      assert.match(value, /^[a-f0-9]{64}$/)
      assert.equal(value, scope(keys))
      assert.equal(current.visibility(keys), visible(keys))
      return value
    },
    visible: (keys) => current.visibility(keys),
    forget: (ids) => current.forgetActivity(ids),
  }
}
test('scope reader works with only accounts and prefs, independent of row ordering or omitted schedule defaults', () => {
  const db = new DatabaseSync(':memory:')
  try {
    db.exec(
      "CREATE TABLE accounts(id,source,identity,config,enabled,visible);CREATE TABLE prefs(key PRIMARY KEY,value);INSERT INTO accounts VALUES ('one','custom','account','{}',1,1)",
    )
    const read = scopeFingerprintReader(db)
    const start = read(['custom'])
    db.prepare('UPDATE accounts SET config=?').run(JSON.stringify({ savedMinutes: 60 }))
    assert.equal(read(['custom']), start)
    db.prepare('UPDATE accounts SET identity=?').run('updated')
    const changed = read(['custom'])
    assert.notEqual(changed, start)
    db.exec('UPDATE accounts SET visible=0')
    assert.notEqual(read(['custom']), changed)
  } finally {
    db.close()
  }
})
test('withdrawal, title, content, privacy and failed publication preserve scope while visibility revokes', async (t) => {
  const f = await fixture(t)
  const { id } = await f.call('connect', { source: 'codex', interval: 0 })
  const keys = ['codex']
  const scope = f.scope(keys)
  for (const changes of [{ title: 'Updated' }, { body: 'Changed' }, { isPrivate: true }, null]) {
    const prior = f.visible(keys)
    f.state.records = changes ? [{ ...f.state.records[0], ...changes }] : []
    await f.call('sync', { id })
    assert.equal(f.scope(keys), scope)
    assert.notEqual(f.visible(keys), prior)
  }
  f.state.fail = true
  await assert.rejects(f.call('sync', { id, config: { reauthorize: true } }))
  assert.equal(f.scope(keys), scope)
  f.state.fail = false
  await f.restart()
  assert.equal(f.scope(keys), scope)
  f.state.identity = 'alternate-local-fixture'
  await f.call('sync', { id })
  assert.notEqual(f.scope(keys), scope)
  f.state.identity = 'qa-scope'
  await f.call('sync', { id })
  assert.notEqual(f.scope(keys), scope)
})
test('reauthorization changes the grant while routine provider token renewal does not', async (t) => {
  const f = await fixture(t)
  f.state.renewed = 'provider-test-1'
  const { id } = await f.call('connect', {
    source: 'feishu',
    config: { auth: 'oauth', appId: 'sample', scope: '*' },
    interval: 0,
  })
  const before = f.scope(['feishu'])
  f.state.renewed = 'provider-test-2'
  await f.call('sync', { id })
  assert.equal(f.scope(['feishu']), before)
  await f.call('sync', { id, config: { reauthorize: true } })
  assert.notEqual(f.scope(['feishu']), before)
})
for (const worker of [false, true]) {
  const label = worker ? 'real worker' : 'direct reader'
  test(label + ' distinguishes scope and grant changes from label, timing and other accounts', async (t) => {
    const f = await fixture(t, worker)
    const { id } = await f.call('connect', { source: 'messages', config: { scope: '*' }, interval: 0 })
    const keys = ['messages']
    const start = f.scope(keys),
      publicAccess = f.visible(keys)
    await f.call('connect', { source: 'codex', interval: 0 })
    assert.equal(f.scope(keys), start)
    assert.equal(f.scope(['messages', 'jarvis', 'messages']), f.scope(['jarvis', 'messages']))
    await f.call('update', { id, label: 'QA name', interval: 45 })
    await f.call('sync', { id, interval: 90 })
    assert.equal(f.scope(keys), start)
    await f.call('update', { id, enabled: false })
    assert.notEqual(f.scope(keys), start)
    await f.call('update', { id, enabled: true })
    const restored = f.scope(keys)
    assert.notEqual(restored, start)
    assert.equal(f.visible(keys), publicAccess)
    await f.call('sync', { id, config: { scope: 'f'.repeat(32) } })
    const narrowed = f.scope(keys)
    assert.notEqual(narrowed, restored)
    await f.call('sync', { id, config: { scope: '*' } })
    const reopened = f.scope(keys)
    assert.notEqual(reopened, narrowed)
    assert.notEqual(reopened, restored)
    await f.restart()
    assert.equal(f.scope(keys), reopened)
    await f.call('disconnect', { id })
    await f.call('connect', { source: 'messages', config: { scope: '*' }, interval: 0 })
    assert.notEqual(f.scope(keys), reopened)
  })
  test(
    label + ' keeps ordinary Jarvis deletions separate from Hook grants, even after toggling back',
    async (t) => {
      const f = await fixture(t, worker)
      const { id } = await f.call('connect', { source: 'messages', interval: 0 })
      const other = f.scope(['messages'])
      const before = f.scope(['jarvis'])
      const row = { id: 'sample', updated: 1700000000000, title: 'Label', body: 'Message' }
      await f.call('activity', row)
      await f.call('activity', { ...row, isPrivate: true })
      await f.forget(['sample'])
      assert.equal(f.scope(['jarvis']), before)
      const set = (policy) => f.call('hook', { enabled: true, sources: ['jarvis'], policy })
      await set('one')
      const one = f.scope(['jarvis'])
      assert.notEqual(one, before)
      await set('one')
      assert.equal(f.scope(['jarvis']), one)
      await set('two')
      assert.notEqual(f.scope(['jarvis']), one)
      await set('one')
      const again = f.scope(['jarvis'])
      assert.notEqual(again, one)
      await f.call('token', { rotate: true })
      assert.notEqual(f.scope(['jarvis']), again)
      await f.call('hook', { enabled: false })
      assert.notEqual(f.scope(['jarvis']), before)
      assert.equal(f.scope(['messages']), other)
      await f.call('disconnect', { id })
    },
  )
}
