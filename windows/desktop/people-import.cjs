'use strict'
const { DatabaseSync } = require('node:sqlite')
const { join } = require('node:path')
const { Worker, workerData, parentPort } = require('node:worker_threads')
const { hash, assert, day, dayKey, localDay } = require('./life-store.cjs')
const { createProfiles, createPeopleAnalytics, mergeProfile } = require('./people-profile.cjs')

function read(file, fn) {
  let db
  try {
    db = new DatabaseSync(file, { readOnly: true })
    db.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN')
    return fn(db)
  } finally {
    db?.close()
  }
}
function accounts(db) {
  return db
    .prepare(
      `
    SELECT id,label,identity,generation,synced,
      (SELECT value FROM prefs WHERE key='visibility.' || accounts.id) grant_id
    FROM accounts WHERE source='feishu' AND enabled=1 AND visible=1 AND synced>0
      AND coalesce(error,'')='' ORDER BY id`,
    )
    .all()
}
const stamp = ({ id, identity, generation, synced, grant_id }) =>
  hash(JSON.stringify([id, identity, generation, synced, grant_id]))
const contact = (id, key) => hash(id + ':' + key)
const direct = `
  FROM records WHERE account=? AND generation=? AND ts BETWEEN ? AND ?
    AND json_extract(detail,'$.meta.chat_mode')='p2p'
    AND json_extract(detail,'$.meta.chat_key') IS NOT NULL
    AND coalesce(json_extract(detail,'$.meta.type'),'')!='system'
    AND coalesce(json_extract(detail,'$.meta.deleted'),0)=0`

// Aggregate in a worker, inside a single read-only snapshot. Never select
// message bodies, senders, raw chat IDs, account configuration or secrets.
function scan({ file, sources, until, bindings, chart }) {
  return read(file, (db) => {
    const active = accounts(db)
    const result = []
    for (const source of sources) {
      const a = active.find((r) => r.id === source.id && stamp(r) === source.snapshot)
      if (!a) throw Error('source_unavailable')
      const key = "json_extract(detail,'$.meta.chat_key')"
      if (!bindings) {
        const query = db.prepare(`
          SELECT ${key} AS token,title,count(*) interactions,max(ts) occurred ${direct}
          GROUP BY token ORDER BY occurred DESC,token`)
        for (const { token, title, interactions, occurred } of query.iterate(a.id, a.generation, 1, until)) {
          if (!/^[a-f0-9]{64}$/.test(token) || !title?.trim()) continue
          result.push({ key: contact(a.id, token), title: title.trim(), interactions, occurred })
        }
      } else {
        const selected = new Map(bindings.filter((r) => r.account === a.id).map((r) => [r.contact, r.memory]))
        const lookup = new Map()
        db.function('selected_contact', { deterministic: true }, (token) => {
          if (!lookup.has(token)) lookup.set(token, selected.get(contact(a.id, token)) || null)
          return lookup.get(token)
        })
        const bucket = chart ? "date(ts/1000,'unixepoch','localtime')" : 'NULL'
        const query = db.prepare(`
          SELECT selected_contact(${key}) AS person,CASE WHEN ts>=? THEN ${bucket} END AS bucket,
            count(CASE WHEN ts>=? THEN 1 END) n,max(CASE WHEN ts>=? THEN ts END) last ${direct}
          AND selected_contact(${key}) IS NOT NULL GROUP BY person,bucket`)
        const since = until - 30 * day
        for (const row of query.iterate(since, since, since, a.id, a.generation, 1, until)) result.push(row)
      }
    }
    return result
  })
}
if (workerData?.jarvisPeople) {
  try {
    parentPort.postMessage({ rows: scan(workerData.jarvisPeople) })
  } catch {
    parentPort.postMessage({ failed: true })
  }
}
function background(input) {
  return new Promise((resolve, reject) => {
    const worker = new Worker(__filename, { workerData: { jarvisPeople: input } })
    const fail = () => reject(Error('source_unavailable'))
    worker.once('message', (r) => (r.failed ? fail() : resolve(r.rows)))
    worker.once('error', fail)
    worker.once('exit', fail)
  })
}

// Invoked before unlink, in the same transaction as the graph rewrite.
function beforeMerge(sql, keep, drop) {
  mergeProfile(sql, keep, drop)
  if (!sql.prepare("SELECT 1 FROM sqlite_master WHERE name='people_bindings'").get()) return
  const bindings = sql.prepare('SELECT memory FROM people_bindings WHERE memory IN (?,?)').all(keep, drop)
  assert(bindings.length < 2, 'different_contacts')
  if (bindings.some((r) => r.memory === drop))
    sql.prepare('UPDATE people_bindings SET memory=? WHERE memory=?').run(keep, drop)
}

function createPeopleImport({ root, db, now, connectors, change, agents, pruneRevoked }) {
  const profiles = createProfiles(db)
  const analytics = createPeopleAnalytics({ db, root, now, connectors, agents, pruneRevoked })
  // Bindings live outside MemoryRecord so an editor, model or phone cannot
  // write or export a contact identifier, or overwrite it by renaming a card.
  db.db.exec(`
    CREATE TABLE IF NOT EXISTS people_bindings(
      contact TEXT PRIMARY KEY,memory TEXT NOT NULL UNIQUE,account TEXT NOT NULL,interactions INTEGER NOT NULL);
    CREATE TEMP TRIGGER people_removed AFTER DELETE ON main.objects WHEN OLD.kind='memory'
    BEGIN DELETE FROM people_bindings WHERE memory=OLD.id; END;`)
  const file = join(root, 'connector-store.sqlite3')
  function available() {
    try {
      if (!connectors?.visibility || connectors.visibility(['feishu']) === 'closed') return []
      return read(file, (sql) => accounts(sql).map((r) => ({ id: r.id, label: r.label, snapshot: stamp(r) })))
    } catch {
      throw Error('source_unavailable')
    }
  }
  function verify(sources) {
    const active = available()
    for (const { id, snapshot } of sources)
      assert(
        active.some((a) => a.id === id && a.snapshot === snapshot),
        'source_unavailable',
      )
  }
  const revision = () => db.list('memory', { scope: 'all', frozen: true, paged: true, limit: 1 }).snapshot
  const running = new Map()
  async function load(sources, bindings, chart = false) {
    verify(sources)
    const key = hash(JSON.stringify([sources, bindings, chart]))
    if (!running.has(key)) {
      assert(running.size < 4, 'source_unavailable')
      running.set(
        key,
        background({ file, sources, bindings, chart, until: now() }).finally(() => running.delete(key)),
      )
    }
    const result = await running.get(key)
    verify(sources)
    return result
  }
  async function candidates({ account, snapshot }) {
    assert(typeof account === 'string' && typeof snapshot === 'string', 'invalid_input')
    const rows = await load([{ id: account, snapshot }])
    const known = new Map(
      db
        .q(
          `
      SELECT b.contact,json_extract(o.payload,'$.frozen') frozen,json_extract(o.payload,'$.category') category
      FROM people_bindings b CROSS JOIN objects o ON o.kind='memory' AND o.id=b.memory WHERE b.account=?`,
        )
        .all(account)
        .map((r) => [r.contact, r]),
    )
    return rows
      .filter(
        (r) => !known.has(r.key) || (!known.get(r.key).frozen && known.get(r.key).category === 'people'),
      )
      .map((r) => ({ ...r, imported: known.has(r.key) }))
  }
  async function save(p) {
    const { account, snapshot, group, keys } = p
    assert(
      ['family', 'friends'].includes(group) &&
        Array.isArray(keys) &&
        keys.length > 0 &&
        keys.every((k) => typeof k === 'string' && /^[a-f0-9]{64}$/.test(k)) &&
        new Set(keys).size === keys.length,
    )
    assert(revision() === p.revision, 'write_conflict')
    const selected = new Set(keys)
    const rows = (await candidates(p)).filter((r) => !r.imported && selected.has(r.key))
    assert(rows.length === keys.length, 'write_conflict')
    const count = db.atomic(() => {
      assert(revision() === p.revision, 'write_conflict')
      const bind = db.q('INSERT INTO people_bindings VALUES(?,?,?,?)')
      for (const r of rows) {
        const card = db.memory({
          title: r.title,
          category: 'people',
          peopleGroup: group,
          isPrivate: true,
          memoryDomain: 'personal',
          occurred: r.occurred,
        })
        bind.run(r.key, card.id, account, r.interactions)
      }
      verify([{ id: account, snapshot }])
      return rows.length
    })
    change('memory.import')
    return { count }
  }
  async function activity(id) {
    const bindings = db
      .q(
        `
      SELECT b.* FROM people_bindings b CROSS JOIN objects o ON o.kind='memory' AND o.id=b.memory
      WHERE json_extract(o.payload,'$.category')='people' AND NOT json_extract(o.payload,'$.frozen')
      AND NOT EXISTS(SELECT 1 FROM people_profiles p WHERE p.memory=b.memory AND p.heat IS NOT NULL)
      AND (? IS NULL OR b.memory=?)`,
      )
      .all(id, id)
    if (!bindings.length) return null
    const sources = available().filter((s) => bindings.some((b) => b.account === s.id))
    if (!sources.length) return null
    const version = revision()
    const rows = await load(sources, bindings, !!id)
    assert(version === revision(), 'write_conflict')
    if (!id) return Object.fromEntries(rows.map((r) => [r.person, r.n]))
    if (!rows.length) return null
    const counts = new Map(rows.map((r) => [r.bucket, r.n]))
    // A rolling 30-day interval can span 31 calendar dates, including
    // partial first and last days. Advance by local date across DST.
    const end = now()
    const days = []
    for (let key = dayKey(end - 30 * day); key <= dayKey(end); key = dayKey(localDay(key, 1)))
      days.push({ key, n: counts.get(key) || 0 })
    return {
      source: 'feishu',
      days,
      total: rows.reduce((n, r) => n + r.n, 0),
      last: Math.max(0, ...rows.map((r) => r.last)),
      interactions: bindings[0].interactions,
    }
  }
  function contacts(id) {
    const manual = db.q('SELECT heat FROM people_profiles WHERE memory=?').get(id)
    if (manual?.heat != null && !db.get('memory', id)?.frozen)
      return { source: 'manual', heat: manual.heat, days: [], total: null }
    if (!db.q('SELECT 1 FROM people_bindings WHERE memory=?').get(id)) return null
    const unavailable = { source: 'feishu', days: [], total: null }
    return activity(id).then(
      (r) => r || unavailable,
      () => unavailable,
    )
  }
  return {
    contacts,
    actions: {
      ...profiles,
      'people.accounts': available,
      'people.preview': async (p) => ({ items: await candidates(p), revision: revision() }),
      'people.import': save,
      'people.activity': async () => (await activity(null)) || {},
      'people.frequency': (p) => analytics.frequency(p),
      'people.summary': (p) => analytics.summary(p),
    },
  }
}
module.exports = { createPeopleImport, beforeMerge }
