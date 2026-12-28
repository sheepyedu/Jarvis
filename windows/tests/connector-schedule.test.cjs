'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { EventEmitter } = require('node:events')
const { setImmediate: pause } = require('node:timers/promises')
const { createConnectors } = require('../desktop/connectors.cjs')
const transfer = require('../desktop/connectors-transfer.cjs')
function setup(t, overrides = {}) {
  const base = process.env.JARVIS_TEST_ROOT || (process.platform === 'win32' ? __dirname : os.tmpdir())
  fs.mkdirSync(base, { recursive: true })
  const root = fs.realpathSync(fs.mkdtempSync(path.join(base, 'connector-schedule-')))
  const clock = { t: Date.now() },
    vault = new Map(),
    powerMonitor = new EventEmitter(),
    selected = { file: null }
  const deps = {
    root,
    sandbox: true,
    now: () => clock.t,
    getSecret: (k) => vault.get(k) || null,
    setSecret: (k, v) => (v ? vault.set(k, v) : vault.delete(k)),
    powerMonitor,
    pick: async () => selected.file,
    ...overrides,
  }
  const c = createConnectors(deps)
  t.after(() => {
    c.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 100 })
  })
  const api = (name, payload) => c.handle(name, payload)
  const row = async (id) => (await api('list')).accounts.find((a) => a.id === id)
  return { api, root, c, deps, clock, vault, powerMonitor, selected, row }
}
test('automatic sync waits for interval and coalesces wake events', async (t) => {
  let calls = 0
  const { api, clock, c, powerMonitor, row } = setup(t, {
    testAdapter: async () => {
      calls++
      await pause()
      return { records: [], identity: 'fixture' }
    },
  })
  const a = await api('connect', { source: 'codex', interval: 17 })
  const before = clock.t
  assert.equal(Date.parse((await row(a.id)).nextSync), before + 17 * 60000)
  clock.t += 16 * 60000
  await c.tick()
  assert.equal(calls, 1)
  clock.t += 10800000
  powerMonitor.emit('resume')
  powerMonitor.emit('resume')
  await Promise.all([c.tick(), c.tick(), c.tick()])
  assert.equal(calls, 2)
  await c.tick()
  assert.equal(calls, 2)
  c.dispose()
  assert.equal(powerMonitor.listenerCount('resume'), 0)
})
test('clock rollback prompts only one compensating sync', async (t) => {
  let calls = 0
  const { api, c, clock } = setup(t, {
    testAdapter: async () => ({ identity: 'fixture', records: [], sequence: ++calls }),
  })
  await api('connect', { source: 'notion' })
  clock.t -= 3600000
  await c.tick()
  await c.tick()
  assert.equal(calls, 2)
})
test('manual mode, paused profile and ZIP archives never auto-sync', async (t) => {
  const { api, clock, c, row } = setup(t)
  const a = await api('connect', { source: 'codex', interval: 13 })
  const b = await api('connect', { source: 'notion' })
  const x = await api('connect', { source: 'x', interval: 6 })
  await api('update', { id: a.id, interval: 0 })
  await api('update', { id: b.id, enabled: false })
  assert.equal((await row(a.id)).config.savedMinutes, 13)
  for (const id of [a.id, b.id, x.id]) assert.equal((await row(id)).nextSync, null)
  clock.t += 86400000
  assert.deepEqual(await c.tick(), [])
})
test('automatic sync cannot start browser login when credentials are missing', async (t) => {
  const { api, clock, c, row } = setup(t)
  const a = await api('connect', { source: 'gmail', config: { auth: 'oauth' } })
  clock.t += 3600000
  await c.tick()
  assert.equal((await row(a.id)).error, 'login_required')
  assert.equal((await row(a.id)).count, 3)
})
test('per-account failure leaves active neighbors available and recovers', async (t) => {
  let fail = false
  const { api, clock, c, row } = setup(t, {
    testAdapter: async ({ source }) => {
      if (fail && source === 'github') throw Error('network')
      return { identity: source, records: [] }
    },
  })
  const a = await api('connect', { source: 'github' }),
    b = await api('connect', { source: 'notion' })
  clock.t += 7200000
  fail = true
  const result = await c.tick()
  assert.equal(result.length, 2)
  assert.equal((await row(a.id)).error, 'network')
  assert.equal(Date.parse((await row(b.id)).lastSync), clock.t)
  clock.t += 7200000
  fail = false
  await c.tick()
  assert.equal((await row(a.id)).error, null)
})
test('explicit offline browser profile discovery does not open or import history', async (t) => {
  const { api, root } = setup(t)
  const dir = path.join(root, 'AppData', 'Local', 'Microsoft', 'Edge', 'User Data', 'Profile 2')
  fs.mkdirSync(dir, { recursive: true })
  fs.writeFileSync(path.join(dir, 'History'), 'not a database')
  const choices = await api('locations', { source: 'browser' })
  assert.equal(choices.length, 1)
  assert.equal(choices[0].title, 'Edge · Profile 2')
  assert.equal((await api('records')).total, 0)
  await assert.rejects(api('locations', { source: 'other' }))
})
test('scope inventory stays separate until an account is explicitly connected', async (t) => {
  const { api } = setup(t)
  const result = await api('inventory', { source: 'github', config: { auth: 'gh' } })
  assert.equal(result.choices.length, 2)
  assert.equal((await api('list')).accounts.length, 1)
  assert.equal(result.choices.filter((x) => x.private).length, 1)
  const a = await api('sync', { source: 'github', config: { auth: 'gh', scope: result.choices[0].id } })
  assert.equal(a.count, 3)
})
test('a pending sign-in is opaque, bound to app and invalidated on commit', async (t) => {
  const { api, vault } = setup(t, {
    testInventory: async () => ({
      identity: 'tenant',
      records: [{ id: 'oc_demo', title: 'Demo', secret: 'not-in-ui' }],
      renewed: 'opaque-oauth',
    }),
    testAdapter: async ({ secrets }) => {
      assert.equal(secrets.token, 'opaque-oauth')
      return { identity: 'tenant', records: [] }
    },
  })
  const source = 'feishu',
    config = { auth: 'oauth', appId: 'test', clientSecret: 'testcredential' }
  const result = await api('inventory', { source, config })
  assert.ok(result.key)
  assert.ok(!JSON.stringify(result).includes('opaque-oauth'))
  assert.ok(!JSON.stringify(result).includes('not-in-ui'))
  assert.equal(vault.size, 0)
  await assert.rejects(
    api('sync', { source, selection: result.key, config: { ...config, appId: 'another', scope: 'oc_demo' } }),
    /stale/,
  )
  await api('sync', { source, selection: result.key, config: { ...config, scope: 'oc_demo' } })
  assert.equal(vault.size, 1)
  await assert.rejects(
    api('sync', { source, selection: result.key, config: { ...config, scope: 'oc_demo' } }),
    /stale/,
  )
})
test('closing setup discards pending sign-in', async (t) => {
  const { api, vault } = setup(t, {
    testInventory: async () => ({ identity: 'fixture', records: [], renewed: 'opaque-oauth' }),
  })
  const source = 'feishu',
    config = { auth: 'oauth', appId: 'test', clientSecret: 'fake' }
  const { key } = await api('inventory', { source, config })
  await api('releaseSelection', { key })
  await assert.rejects(api('sync', { source, selection: key, config }), /stale/)
  assert.equal(vault.size, 0)
})
test('export template parses as a supported third-party definition', async (t) => {
  const { api, selected } = setup(t)
  const result = await api('saveTemplate', { english: true })
  selected.file = result.file
  const def = await api('import')
  assert.equal(def.thirdParty, true)
  assert.equal(def.name, 'Weekly reports')
  assert.equal((await api('sync', { source: def.id })).count, 1)
})
test('cross-device JSONL excludes private cards and credentials by default', async (t) => {
  const { api, selected } = setup(t)
  const a = await api('connect', { source: 'notion', config: { token: 'do-not-copy' } })
  await assert.rejects(api('export', { id: a.id }), /consent/)
  const file = await api('export', { id: a.id, confirm: true })
  assert.equal(file.count, 2)
  const raw = fs.readFileSync(file.file, 'utf8')
  assert.ok(!raw.includes('do-not-copy'))
  assert.ok(!raw.includes('客户反馈'))
  assert.ok(!raw.includes(a.id))
  selected.file = file.file
  const d = await api('import')
  assert.ok(d.transfer && d.thirdParty)
  const before = await api('records', { source: d.id })
  assert.equal(before.total, 0)
  const b = await api('connect', { source: d.id })
  assert.equal(b.count, 2)
  const after = await api('records', { source: d.id })
  assert.equal(after.total, 2)
  assert.ok(after.records.every((x) => !x.isPrivate))
})
test('private export requires user opt-in and follows a literal query', async (t) => {
  const { api, selected } = setup(t)
  const a = await api('connect', { source: 'codex' })
  const out = await api('export', { id: a.id, confirm: true, query: '客户', includePrivate: true })
  assert.equal(out.count, 1)
  selected.file = out.file
  const def = await api('import')
  const b = await api('connect', { source: def.id })
  assert.equal((await api('records', { account: b.id })).records[0].isPrivate, true)
})
test('paused connectors and pending policy snapshots cannot be exported', async (t) => {
  const { api } = setup(t)
  const a = await api('connect', { source: 'codex' })
  await api('update', { id: a.id, enabled: false })
  await assert.rejects(api('export', { id: a.id, confirm: true }), /consent/)
  await api('update', { id: a.id, enabled: true })
  await api('hook', { enabled: true, sources: ['codex'] })
  await assert.rejects(api('export', { id: a.id, confirm: true }), /consent/)
})
test('truncation never replaces an approved transfer snapshot', async (t) => {
  const { api, selected } = setup(t)
  const a = await api('connect', { source: 'codex' })
  selected.file = (await api('export', { id: a.id, confirm: true })).file
  const def = await api('import')
  const b = await api('connect', { source: def.id })
  const raw = fs.readFileSync(selected.file, 'utf8').trimEnd().split('\n')
  fs.writeFileSync(selected.file, raw.slice(0, -1).join('\n'))
  await assert.rejects(api('sync', b), /partial/)
  assert.equal((await api('records', { account: b.id })).total, 2)
})
test('scope change halfway through export removes its temporary file', async (t) => {
  const { root, deps } = setup(t)
  let checks = 0
  await assert.rejects(
    transfer.exportRecords(
      deps,
      { id: 'a', source: 'codex', name: 'Codex', includePrivate: false },
      () => ({ records: [], total: 0 }),
      () => {
        if (++checks === 2) throw Error('stale')
      },
    ),
    /stale/,
  )
  assert.deepEqual(fs.readdirSync(path.join(root, 'Exports')), [])
})
test('read-only visibility mirrors policy and account changes without exposing secrets', async (t) => {
  const { DatabaseSync } = require('node:sqlite')
  const { visibilityReader } = require('../desktop/connectors.cjs')
  const { root, c, api } = setup(t)
  const db = new DatabaseSync(path.join(root, 'connector-store.sqlite3'), { readOnly: true })
  try {
    const read = visibilityReader(db)
    const before = read(['codex'])
    const unaffected = read(['jarvis'])
    const a = await api('connect', { source: 'codex' })
    assert.notEqual(read(['codex']), before)
    assert.equal(c.visibility(), read())
    const connected = read(['codex'])
    await api('update', { id: a.id, enabled: false })
    assert.notEqual(read(['codex']), connected)
    await api('update', { id: a.id, enabled: true })
    assert.equal(read(['codex']), connected)
    await api('hook', { enabled: true, sources: ['codex'], policy: 'one' })
    const policy = read(['codex'])
    assert.notEqual(policy, connected)
    await api('hook', { enabled: true, sources: ['codex'], policy: 'two' })
    assert.notEqual(policy, read(['codex']))
    assert.equal(c.visibility(), read())
    assert.equal(unaffected, read(['jarvis']))
    await api('disconnect', { id: a.id })
    assert.equal(before, read(['codex']))
  } finally {
    db.close()
  }
})
test('editing time or repeating one ID across snapshot batches replaces the earlier version', async (t) => {
  const event = { id: 'a', title: 'Old', body: 'v1', updated: 1000 }
  const { api } = setup(t, {
    testAdapter: async () => ({
      identity: 'local',
      records: [
        event,
        ...Array.from({ length: 1450 }, (_, i) => ({ ...event, id: 'i' + i })),
        { ...event, title: 'New', updated: 1234 },
      ],
    }),
  })
  const a = await api('connect', { source: 'codex' })
  assert.equal(a.count, 1451)
  assert.equal((await api('records', { account: a.id, query: 'new' })).total, 1)
  await api('activity', event)
  await api('activity', { ...event, title: 'Other', updated: 2000 })
  const result = await api('records', { account: 'jarvis' })
  assert.equal(result.total, 1)
  assert.equal(result.records[0].title, 'Other')
})
test('literal search preserves wildcard, page direction, bounds, and no-match counts', async (t) => {
  const { api } = setup(t)
  for (let i = 0; i < 15; i++)
    await api('activity', {
      id: String(i),
      title: i < 11 ? 'abc_%' : 'other',
      body: '测试 📄',
      updated: 1000 + i,
    })
  const page = await api('records', { query: 'AbC_%', offset: 1, desc: true, limit: 3 })
  assert.equal(page.total, 11)
  assert.equal(page.records.length, 3)
  assert.equal(Date.parse(page.records[0].updated), 1009)
  assert.equal((await api('records', { query: '_', since: 1004, until: 1007 })).total, 3)
  assert.equal((await api('records', { query: '测试 📄' })).total, 15)
  assert.equal((await api('records', { query: '**' })).total, 0)
  const beyond = await api('records', { query: '%', offset: 999 })
  assert.equal(beyond.total, 11)
  assert.equal(beyond.records.length, 0)
})
test('legacy schema remains readable after restart and snapshot refresh', async (t) => {
  const { DatabaseSync } = require('node:sqlite')
  const { root, c, deps, api } = setup(t)
  const a = await api('connect', { source: 'codex' })
  c.dispose()
  const db = new DatabaseSync(path.join(root, 'connector-store.sqlite3'))
  db.exec(
    'ALTER TABLE records RENAME TO backup;CREATE TABLE records(account TEXT,generation TEXT,id TEXT,ts INTEGER,title TEXT,body TEXT,detail TEXT,PRIMARY KEY(account,generation,id));INSERT INTO records SELECT * FROM backup;DROP TABLE backup;CREATE INDEX records_time ON records(account,generation,ts,id);',
  )
  db.close()
  const c2 = createConnectors(deps)
  try {
    assert.equal((await c2.handle('records', { account: a.id })).total, a.count)
    await c2.handle('sync', { id: a.id })
    assert.equal((await c2.handle('records', { account: a.id })).total, a.count)
  } finally {
    c2.dispose()
  }
})
test('worker delegates native save, handles cancel and validates selected file extension', async (t) => {
  const { root, deps } = setup(t)
  let file = null,
    called = 0
  const options = {
    ...deps,
    sandbox: false,
    chooseSave: async (settings) => {
      called++
      assert.equal(settings.filters[0].extensions[0], 'json')
      return file
    },
  }
  assert.equal(await transfer.template(options, true), null)
  file = path.join(root, 'not-template.cmd')
  await assert.rejects(transfer.template(options, false), /path/)
  file = path.join(root, 'example.json')
  assert.equal((await transfer.template(options, true)).file, file)
  assert.equal(called, 3)
})
test('changing auth never reuses OAuth payload as bearer token or secret for another app', () => {
  const { catalog } = require('../desktop/connectors-catalog.cjs')
  const { configFor } = require('../desktop/connectors.cjs')
  const providers = catalog(__dirname)
  for (const id of ['google-workspace', 'feishu', 'ms-teams']) {
    const def = providers.find((x) => x.id === id)
    const previous = { auth: 'oauth', appId: 'app', scope: id === 'google-workspace' ? 'drive' : 'demo' }
    const secret = { token: 'opaque-refresh', clientSecret: 'for-app' }
    assert.throws(() => configFor(def, { auth: 'token' }, previous, secret), /required/)
    assert.equal(
      configFor(def, { auth: 'token', token: 'new-token' }, previous, secret).secrets.token,
      'new-token',
    )
  }
  const feishu = providers.find((x) => x.id === 'feishu')
  assert.throws(
    () =>
      configFor(
        feishu,
        { appId: 'different' },
        { appId: 'app', auth: 'oauth', scope: 'demo' },
        { token: 'payload', clientSecret: 'for-app' },
      ),
    /required/,
  )
})
test('changing scope intentionally replaces a single-channel source, background changes fail closed', async (t) => {
  const { api } = setup(t, {
    testAdapter: async ({ config }) => ({
      identity: config.scope,
      records: [{ id: 1, updated: 500, title: config.scope, body: '' }],
    }),
  })
  const a = await api('connect', { source: 'slack', config: { scope: 'old-channel' } })
  await assert.rejects(
    api('sync', { id: a.id, background: true, config: { scope: 'new-channel' } }),
    /account_changed/,
  )
  assert.equal((await api('records', { account: a.id })).records[0].title, 'old-channel')
  await api('sync', { id: a.id, config: { scope: 'new-channel' } })
  const result = await api('records', { account: a.id })
  assert.equal(result.total, 1)
  assert.equal(result.records[0].title, 'new-channel')
})
