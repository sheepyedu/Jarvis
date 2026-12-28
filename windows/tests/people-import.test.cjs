'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { DatabaseSync } = require('node:sqlite')
const { createConnectors } = require('../desktop/connectors.cjs')
const { createLife } = require('../desktop/life.cjs')
const { hash, day } = require('../desktop/life-store.cjs')

const at = 1770000000000
const direct = (name) => ({ chat_mode: 'p2p', chat_key: hash(name) })
const event = (id, title, days = 0, meta = direct('a')) => ({
  id,
  title,
  updated: at - days * day,
  meta,
  body: 'HIDDEN_CONTENT',
  actor: 'HIDDEN_SENDER',
})
function example() {
  return [
    event('1', 'First', 35),
    event('2', 'First', 30),
    event('3', 'First', 0),
    event('4', 'Second', 70, direct('b')),
    event('5', 'First', 1, direct('other')),
    event('6', 'Group', 0, { ...direct('group'), chat_mode: 'group' }),
    event('7', 'Legacy', 0, {}),
    event('8', 'System', 0, { ...direct('sys'), type: 'system' }),
    event('9', 'Deleted', 0, { ...direct('del'), deleted: true }),
    event('10', 'Future', -1),
    event('11', 'Unnamed', 0, { chat_mode: 'p2p' }),
  ]
}
function setup(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'people-fixture-'))
  const all = { scope: 'all', frozen: true }
  let records = example(),
    fail = false,
    life,
    connectors
  const restart = () => {
    life?.dispose()
    connectors?.dispose()
    connectors = createConnectors({
      root,
      sandbox: true,
      now: () => at,
      getSecret: () => null,
      setSecret: () => {},
      testAdapter: async ({ id }) => {
        if (fail) throw Error('network')
        return { identity: id, records }
      },
    })
    life = createLife({ root, sandbox: true, now: () => at, connectors, agents: {}, autoTick: false })
  }
  restart()
  t.after(() => {
    life.dispose()
    connectors.dispose()
    fs.rmSync(root, { force: true, recursive: true, maxRetries: 10 })
  })
  const rpc = (m, p) => life.handle(m, p)
  const source = (m, p = {}) => connectors.handle(m, p)
  const connect = async (label = 'QA') =>
    (await source('connect', { label, source: 'feishu', interval: 0 })).id
  const preview = async (id) => {
    const account = (await rpc('people.accounts')).find((r) => r.id === id)
    const p = { account: id, snapshot: account.snapshot }
    const { items, revision } = await rpc('people.preview', p)
    return { items, p: { ...p, revision, group: 'family', keys: items.slice(0, 1).map((r) => r.key) } }
  }
  return {
    root,
    rpc,
    source,
    connect,
    preview,
    restart,
    change: (rows) => {
      records = rows
    },
    fail: () => {
      fail = true
    },
    list: async () => (await rpc('memory.list', all)).items,
    save: (p) => rpc('people.import', p),
    stats: (id) => rpc('memory.contacts', { id }),
  }
}

test('only verified Feishu direct metadata, same names stay distinct and no body is needed', async (t) => {
  const f = setup(t)
  assert.deepEqual(await f.rpc('people.accounts'), [])
  await f.source('connect', { source: 'codex', interval: 0 })
  const id = await f.connect()
  assert.equal((await f.rpc('people.accounts')).length, 1)
  // In this disposable fixture a body column does not exist during import.
  const db = new DatabaseSync(path.join(f.root, 'connector-store.sqlite3'))
  try {
    db.exec('ALTER TABLE records RENAME COLUMN body TO forbidden')
  } finally {
    db.close()
  }
  const { items, p } = await f.preview(id)
  assert.deepEqual(
    items.map((r) => [r.title, r.interactions]),
    [
      ['First', 3],
      ['First', 1],
      ['Second', 1],
    ],
  )
  assert.equal(new Set(items.map((r) => r.key)).size, 3)
  assert.doesNotMatch(JSON.stringify(items), /HIDDEN|System|Future|Deleted|Legacy|Group/)
  assert.deepEqual(
    await f.save({ ...p, keys: items.map((r) => r.key), title: 'Forged', body: 'Forged', isPrivate: false }),
    { count: 3 },
  )
  const cards = await f.list()
  assert.ok(
    cards.every(
      (r) =>
        r.category === 'people' &&
        r.isPrivate &&
        r.peopleGroup === 'family' &&
        r.memoryDomain === 'personal' &&
        !r.dreamManaged &&
        r.body === '',
    ),
  )
  assert.doesNotMatch(JSON.stringify(cards), /Forged|HIDDEN|chat_key|contactKey|interactions|[a-f0-9]{64}/)
  assert.equal((await f.rpc('memory.list', { scope: 'combined' })).total, 0)
  const activity = await f.rpc('people.activity')
  assert.deepEqual(Object.values(activity).sort(), [0, 1, 2])
  const current = cards.find((r) => r.occurred === at)
  const chart = await f.stats(current.id)
  assert.equal(chart.total, 2)
  assert.equal(chart.interactions, 3)
  assert.equal(chart.last, at)
  assert.equal(
    chart.days.reduce((n, d) => n + d.n, 0),
    2,
  )
})
test('an unbound person keeps the original authorized sender-name lookup', async (t) => {
  const f = setup(t)
  const card = await f.rpc('memory.save', { title: 'First', category: 'people' })
  await f.connect()
  await f.rpc('event.ingest', { items: [{ id: 'demo', source: 'jarvis', actor: 'First', at: at - 1 }] })
  assert.equal((await f.stats(card.id)).total, 0)
  const db = new DatabaseSync(path.join(f.root, 'life-v1.db'))
  try {
    db.prepare("INSERT OR REPLACE INTO objects VALUES('config','dream',?,?)").run(
      at,
      JSON.stringify({ authorized: true, sources: ['jarvis'] }),
    )
  } finally {
    db.close()
  }
  const stats = await f.stats(card.id)
  assert.equal(stats.total, 1)
  assert.equal(stats.days.length, 30)
  assert.equal(stats.source, undefined)
  assert.deepEqual(await f.rpc('people.activity'), {})
})
test('two accounts, forged keys, duplicate requests and stale desktop revisions are isolated', async (t) => {
  const f = setup(t),
    a = await f.connect('QA A'),
    b = await f.connect('QA B')
  const { items, p } = await f.preview(a),
    other = await f.preview(b)
  assert.notEqual(items[0].key, other.items[0].key)
  await assert.rejects(f.save({ ...p, keys: [p.keys[0], other.items[0].key] }), /write_conflict/)
  await assert.rejects(f.save({ ...p, keys: [...p.keys, ...p.keys] }), /invalid_input/)
  await assert.rejects(f.save({ ...p, group: 'unknown' }), /invalid_input/)
  assert.equal((await f.list()).length, 0)
  const results = await Promise.allSettled([f.save(p), f.save(p)])
  assert.equal(results.filter((r) => r.status === 'fulfilled').length, 1)
  assert.equal(results.find((r) => r.status === 'rejected').reason.message, 'write_conflict')
  await assert.rejects(f.save(other.p), /write_conflict/)
  assert.equal((await f.preview(a)).items[0].imported, true)
  assert.equal((await f.preview(b)).items[0].imported, false)
  await f.save({ ...(await f.preview(b)).p, group: 'friends' })
  assert.deepEqual((await f.list()).map((c) => c.peopleGroup).sort(), ['family', 'friends'])
  assert.deepEqual(Object.values(await f.rpc('people.activity')), [2, 2])
})
test('pausing revokes an open preview, a timer edit preserves it, fresh sync and restart work', async (t) => {
  const f = setup(t),
    id = await f.connect(),
    { p } = await f.preview(id)
  await f.source('update', { id, interval: 40 })
  assert.equal((await f.preview(id)).p.snapshot, p.snapshot)
  await f.source('update', { id, enabled: false })
  assert.deepEqual(await f.rpc('people.accounts'), [])
  await assert.rejects(f.save(p), /source_unavailable/)
  await f.source('update', { id, enabled: true })
  await assert.rejects(f.save(p), /source_unavailable/)
  const stale = await f.preview(id)
  await f.source('sync', { id })
  await assert.rejects(f.save(stale.p), /source_unavailable/)
  await f.save((await f.preview(id)).p)
  const [row] = await f.list()
  f.restart()
  assert.equal((await f.preview(id)).items[0].imported, true)
  assert.equal((await f.stats(row.id)).total, 2)
  await f.source('update', { id, enabled: false })
  assert.equal((await f.stats(row.id)).total, null)
  assert.deepEqual(await f.rpc('people.activity'), {})
  await f.source('update', { id, enabled: true })
  await f.source('sync', { id })
  assert.equal((await f.stats(row.id)).total, 2)
  await f.source('disconnect', { id })
  assert.deepEqual(await f.rpc('people.activity'), {})
  assert.equal((await f.stats(row.id)).total, null)
  assert.deepEqual(await f.list(), [row])
})
test('rename and merge retain one binding, distinct bindings cannot merge, frozen keys stay hidden', async (t) => {
  const f = setup(t),
    id = await f.connect(),
    { items, p } = await f.preview(id)
  await f.save({ ...p, keys: items.slice(0, 2).map((r) => r.key) })
  const [original, other] = await f.list()
  const row = await f.rpc('memory.save', { ...original, title: 'Renamed', frozen: true })
  assert.equal((await f.preview(id)).items.length, 2)
  assert.equal((await f.stats(row.id)).total, null)
  const thaw = await f.rpc('memory.save', { ...row, frozen: false })
  const count = (await f.stats(thaw.id)).total
  assert.ok(count > 0)
  await assert.rejects(
    f.rpc('memory.merge', {
      keep: thaw.id,
      drop: other.id,
      keepVersion: thaw.version,
      dropVersion: other.version,
    }),
    /different_contacts/,
  )
  const keep = await f.rpc('memory.save', { category: 'people', title: 'Kept', isPrivate: true })
  const merged = await f.rpc('memory.merge', {
    keep: keep.id,
    drop: thaw.id,
    keepVersion: keep.version,
    dropVersion: thaw.version,
  })
  assert.equal((await f.stats(merged.id)).total, count)
  assert.equal((await f.preview(id)).items.filter((r) => r.imported).length, 2)
  await f.rpc('memory.delete', { id: merged.id, version: merged.version })
  assert.equal((await f.preview(id)).items.filter((r) => r.imported).length, 1)
  await assert.rejects(f.stats(merged.id), /memory_missing/)
})
test('revoked or failed sync never re-displays an old interaction count', async (t) => {
  const f = setup(t),
    id = await f.connect()
  await f.save((await f.preview(id)).p)
  const [card] = await f.list()
  f.change([event('new', 'First', 0, direct('unrelated'))])
  await f.source('sync', { id })
  assert.equal((await f.stats(card.id)).total, null)
  assert.deepEqual(await f.rpc('people.activity'), {})
  const { p } = await f.preview(id)
  f.fail()
  await assert.rejects(f.source('sync', { id }))
  assert.deepEqual(await f.rpc('people.accounts'), [])
  await assert.rejects(f.save(p), /source_unavailable/)
})

test('import aborts if permission is withdrawn or a card changes during the worker read', async (t) => {
  const f = setup(t),
    id = await f.connect()
  const first = await f.preview(id)
  const revoked = assert.rejects(f.save(first.p), /source_unavailable/)
  await f.source('update', { id, enabled: false })
  await revoked
  assert.deepEqual(await f.list(), [])
  await f.source('update', { id, enabled: true })
  const next = await f.preview(id)
  const edited = assert.rejects(f.save(next.p), /write_conflict/)
  const card = await f.rpc('memory.save', { category: 'people', title: 'Manual' })
  await edited
  assert.deepEqual(await f.list(), [card])
})

test('a multi-page Feishu snapshot groups repeated messages across connector batches', async (t) => {
  const f = setup(t)
  const records = Array.from({ length: 4800 }, (_, i) =>
    event('msg-' + i, 'Contact ' + (i % 80), Math.floor(i / 80), direct('key-' + (i % 80))),
  )
  f.change(records)
  const id = await f.connect(),
    { items, p } = await f.preview(id)
  assert.equal(items.length, 80)
  assert.ok(items.every((r) => r.interactions === 60))
  const selected = [items[0].key, items[79].key]
  assert.equal((await f.save({ ...p, keys: selected })).count, 2)
  assert.deepEqual(Object.values(await f.rpc('people.activity')), [31, 31])
  assert.equal((await f.preview(id)).items.filter((r) => r.imported).length, 2)
})
