'use strict'
const { DatabaseSync } = require('node:sqlite')
const { randomUUID } = require('node:crypto')
const fs = require('node:fs')
const path = require('node:path')
const { catalog, observations } = require('./connectors-catalog.cjs')
const { gateway, initial, DEFAULT_PORT } = require('./connectors-filter.cjs')
const adapters = require('./connectors-process.cjs')
const kits = require('./connectors-import.cjs')
const transfer = require('./connectors-transfer.cjs')
const { hash } = kits
const check = (test, reason = 'invalid_input') => {
  if (!test) throw Error(reason)
}
const reason = (e) => (/^[a-z][a-z0-9_]{1,50}$/.test(e?.message) ? e.message : 'sync_failed')
const epoch = (ts) => {
  const number = typeof ts === 'number' ? ts : new Date(ts).getTime()
  check(Number.isSafeInteger(number) && Math.abs(number) < 8640000000000000, 'time')
  return number
}
const iso = (n) => new Date(n).toISOString()
const int = (n, min, max) => {
  check(
    (typeof n === 'number' || (typeof n === 'string' && /^\d+$/.test(n))) &&
      Number.isSafeInteger(+n) &&
      +n >= min &&
      +n <= max,
  )
  return +n
}
const credential = (id) => 'connector.account.' + id
const pause = () => new Promise((resolve) => setImmediate(resolve))
function configFor(provider, input = {}, previous = {}, secret = {}, fixture = false) {
  if (provider.id === 'codex-remote' && input && input.codexHome != null && input.remote == null) {
    input = { ...input, remote: input.codexHome }
  }
  const config = {},
    secrets = {}
  for (const field of provider.fields) {
    const { key, type, when } = field
    if (when && when !== config.auth) continue
    const target = type === 'secret' ? secrets : config
    // A stored OAuth payload is not a bearer token. Changing sign-in method
    // or app identity must never replay it in another credential field.
    const matchAuth = config.auth === previous.auth && (!config.appId || config.appId === previous.appId)
    const saved = type === 'secret' ? (matchAuth ? secret[key] : undefined) : previous[key]
    const raw =
      (input[key] === '' && type === 'secret' ? undefined : input[key]) ??
      saved ??
      field.initial ??
      field.example ??
      ''
    check(typeof raw === 'number' || typeof raw === 'string')
    const value = String(raw).trim()
    check(
      value.length <= (type === 'secret' ? 32768 : key === 'scope' ? 131072 : 4096) &&
        !/[\x00-\x1f]/.test(value),
    )
    if (type === 'groups') check(value === '*' || /^[a-f0-9]{32}(,[a-f0-9]{32})*$/.test(value), 'scope')
    if (!value) {
      check(field.optional || fixture, 'required')
      continue
    }
    if (type === 'number') {
      target[key] = int(value, 1, 65535)
      continue
    }
    if (type === 'select') check(field.choices.includes(value))
    if (['file', 'directory', 'either'].includes(type) && !fixture) {
      if (key === 'identityFile') {
        const homeRel = value.startsWith('~/') || value.startsWith('~\\')
        check(
          (path.isAbsolute(value) || homeRel) &&
            !/^[/\\]{2}/.test(value) &&
            !/(?:^|[\\/])\.\.(?:$|[\\/])/.test(value),
          'path',
        )
      } else {
        check(path.isAbsolute(value) && !/^[/\\]{2}/.test(value), 'path')
      }
    }
    target[key] = value
  }
  if (
    config.auth === 'oauth' &&
    previous.auth === config.auth &&
    (provider.id === 'feishu' || config.scope === previous.scope) &&
    (!input.clientSecret || input.clientSecret === secret.clientSecret) &&
    config.appId === previous.appId &&
    config.clientFile === previous.clientFile &&
    config.tenant === previous.tenant &&
    secret.token &&
    !input.reauthorize
  ) {
    secrets.token = secret.token
  }
  if (provider.id === 'imap' && secret.password && !input.password) {
    check(
      config.user === previous.user && config.host === previous.host && config.port === previous.port,
      'required',
    )
  }
  if (provider.id === 'gmail' && config.auth === 'imap' && secret.password && !input.password)
    check(config.user === previous.user, 'required')
  if (provider.id === 'antigravity' && config.path && !fixture && fs.statSync(config.path,{throwIfNoEntry:false})?.isDirectory()) {
    const db = path.join(config.path,'conversation_summaries.db')
    check(fs.lstatSync(db,{throwIfNoEntry:false})?.isFile(),'path')
    config.path=db
  }
  if (provider.id === 'just-press-record') {
    config.allowAudio = (input.allowAudio ?? previous.allowAudio) === true
    config.memory = config.allowAudio && (input.memory ?? previous.memory) === true
  }
  if (provider.id === 'codex-remote') {
    const serverId = String(input.serverId ?? previous.serverId ?? '').trim()
    if (serverId) {
      check(/^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$/.test(serverId), 'invalid_input')
      config.serverId = serverId
    }
    if (typeof previous.lastOk === 'string' && previous.lastOk) config.lastOk = previous.lastOk
    if (typeof previous.resolvedDir === 'string' && previous.resolvedDir)
      config.resolvedDir = previous.resolvedDir
  }
  if (input.limit) config.limit = int(input.limit, 1, 1000000)
  else if (previous.limit && input.limit == null) config.limit = previous.limit
  return { config, secrets }
}
function normalize(r, account, source) {
  check(
    (typeof r.id === 'string' || Number.isSafeInteger(r.id)) &&
      String(r.id).length > 0 &&
      String(r.id).length <= 4096,
    'format',
  )
  const id = hash(account + '\0' + r.id)
  const updated = iso(epoch(r.updated ?? r.at))
  check(typeof r.title === 'string' && typeof r.body === 'string', 'format')
  return {
    id,
    account,
    source,
    updated,
    at: r.at != null && r.updated != null && r.at !== r.updated ? iso(epoch(r.at)) : updated,
    title: r.title.slice(0, 500),
    body: r.body.slice(0, 128000),
    actor: String(r.actor || '').slice(0, 180),
    url: String(r.url || '').slice(0, 4096),
    mine: typeof r.mine === 'boolean' ? r.mine : null,
    isPrivate: r.isPrivate === true,
    meta: r.meta && typeof r.meta === 'object' ? r.meta : {},
  }
}
// The background worker and its read-only caller must agree even if a policy
// changes between two reads. One SELECT observes both in the same snapshot.
const selectedPolicy = (source, policy) =>
  policy.enabled && (!policy.sources || policy.sources.includes(source))
function enrichRemoteCodexConfig(input = {}, previous = {}, hosts = []) {
  const raw = input && typeof input === 'object' ? input : {}
  if (!Array.isArray(hosts) || !hosts.length) return raw
  const nonEmpty = Object.fromEntries(
    Object.entries(raw).filter(
      ([, v]) => v !== undefined && v !== null && (typeof v !== 'string' || v.trim() !== ''),
    ),
  )
  const targetServerId = String(nonEmpty.serverId ?? previous?.serverId ?? '').trim()
  const targetHost = String(nonEmpty.host ?? previous?.host ?? '').trim()
  const targetUser = String(nonEmpty.user ?? previous?.user ?? '').trim()
  const targetPort = nonEmpty.port ?? previous?.port
  const match =
    (targetServerId && hosts.find((h) => h && h.id && h.id === targetServerId)) ||
    (targetHost &&
      (hosts.find(
        (h) =>
          h &&
          h.host === targetHost &&
          (!targetUser || (h.user || '') === targetUser) &&
          (!targetPort || !h.port || Number(h.port) === Number(targetPort)),
      ) ||
        hosts.find((h) => h && h.host === targetHost))) ||
    null
  if (!match) return raw
  const resolvedServerId = nonEmpty.serverId || match.id || previous?.serverId
  return {
    ...(match.host ? { host: match.host } : {}),
    ...(match.user ? { user: match.user } : {}),
    ...(match.port ? { port: match.port } : {}),
    ...(match.identityFile ? { identityFile: match.identityFile } : {}),
    ...(match.proxyJump ? { proxyJump: match.proxyJump } : {}),
    ...nonEmpty,
    ...(resolvedServerId ? { serverId: resolvedServerId } : {}),
  }
}
const visibilityKey = (id) => 'visibility.' + id
const scopeGrantKey = (id) => 'scope.grant.' + id
const remoteStateKey = (id) => 'remote.state.' + id
function scopeOf(config) {
  const { savedMinutes, lastOk, resolvedDir, lastProbe, ...scope } = config
  return JSON.stringify(scope)
}
function visibilityReader(db) {
  const current = db.prepare(
    "SELECT id,source,enabled,visible,(SELECT value FROM prefs WHERE key='filter') AS policy," +
      "(SELECT value FROM prefs WHERE key='visibility.' || accounts.id) AS withdrawal FROM accounts ORDER BY id",
  )
  return (sources) => {
    const subset = sources == null ? null : new Set(sources)
    const rows = current.all()
    const cfg = JSON.parse(rows[0]?.policy || 'null') || initial()
    return hash(
      JSON.stringify(
        rows
          .filter((r) => !subset || subset.has(r.source))
          .map((r) => [
            r.id,
            r.source,
            r.enabled,
            r.visible,
            selectedPolicy(r.source, cfg) ? cfg.policy : null,
            ...(r.withdrawal ? [r.withdrawal] : []),
          ]),
      ),
    )
  }
}
// Authorizations only. This is deliberately independent of visibility's
// per-record withdrawal marker and the currently published content generation.
// Read one committed snapshot, including policy, without touching records.
function scopeFingerprintReader(db) {
  const current = db.prepare(`
    SELECT id,source,identity,config,enabled,visible,
      (SELECT value FROM prefs WHERE key='filter') policy,
      (SELECT value FROM prefs WHERE key='scope.grant.' || accounts.id) grant_id
    FROM accounts WHERE ? IS NULL OR source IN (SELECT value FROM json_each(?))
    ORDER BY id`)
  return (keys) => {
    const subset = keys == null ? null : JSON.stringify([...new Set(keys)])
    const rows = current.all(subset, subset)
    const filter = JSON.parse(rows[0]?.policy || 'null') || initial()
    return hash(
      JSON.stringify(
        rows.map((r) => [
          r.id,
          r.source,
          r.identity,
          scopeOf(JSON.parse(r.config)),
          r.enabled,
          r.visible,
          selectedPolicy(r.source, filter) ? [filter.policy, filter.port] : null,
          r.grant_id,
        ]),
      ),
    )
  }
}
function createConnectors(options) {
  const { root, sandbox = false, setSecret, getSecret, emit = () => {}, pick, openExternal } = options
  const clock = options.now || Date.now
  function dueAt(row) {
    if (
      !row.enabled ||
      !row.minutes ||
      row.source === 'jarvis' ||
      row.source === 'x' ||
      JSON.parse(row.config).auth === 'foreground'
    )
      return null
    const now = clock()
    return row.attempt > now + 60000 ? now : row.attempt + row.minutes * 60000
  }
  fs.mkdirSync(root, { recursive: true })
  adapters.cleanScratch(root)
  const db = new DatabaseSync(path.join(root, 'connector-store.sqlite3'))
  const q = (sql) => db.prepare(sql)
  db.exec(
    'PRAGMA trusted_schema=OFF;PRAGMA temp_store=MEMORY;PRAGMA journal_mode=WAL;PRAGMA synchronous=NORMAL;PRAGMA secure_delete=ON;PRAGMA cache_size=-12288;PRAGMA wal_autocheckpoint=8192;' +
      'CREATE TABLE IF NOT EXISTS accounts(id TEXT PRIMARY KEY,source TEXT,label TEXT,config TEXT,identity TEXT,enabled INT,minutes INT,synced INT,attempt INT,error TEXT,generation TEXT,visible INT DEFAULT 1);' +
      // Snapshots are staged in a new generation. Index only the time range
      // used by readers, so random event hashes do not churn a second B-tree.
      // Live chat still needs ID replacement even when an edit moves in time.
      // Old databases keep their original primary key and remain compatible.
      'CREATE TABLE IF NOT EXISTS records(account TEXT,generation TEXT,id TEXT,ts INTEGER,title TEXT,body TEXT,detail TEXT);' +
      'CREATE UNIQUE INDEX IF NOT EXISTS records_time ON records(account,generation,ts,id);' +
      "CREATE UNIQUE INDEX IF NOT EXISTS records_live ON records(account,generation,id) WHERE account='jarvis';" +
      'CREATE TABLE IF NOT EXISTS dismissed_activity(id TEXT PRIMARY KEY,stamp INTEGER NOT NULL);' +
      'CREATE TABLE IF NOT EXISTS providers(id TEXT PRIMARY KEY,definition TEXT);' +
      'CREATE TABLE IF NOT EXISTS prefs(key TEXT PRIMARY KEY,value TEXT);',
  )
  q(
    "INSERT OR IGNORE INTO accounts VALUES('jarvis','jarvis','Jarvis','{}','jarvis',1,0,0,0,NULL,'live',1)",
  ).run()
  // A staged generation cannot become visible until the matching account row
  // points at it. Remove leftovers from an interrupted previous launch.
  db.exec(
    'DELETE FROM records WHERE NOT EXISTS (SELECT 1 FROM accounts a WHERE a.id=records.account AND a.generation=records.generation)',
  )
  const inFlight = new Map(),
    counter = new Map(),
    native = catalog(sandbox ? root : undefined)
  let closed = false,
    changing = false,
    notice,
    watcher
  const notify = () => {
    if (closed || notice) return
    notice = setTimeout(() => {
      notice = null
      if (!closed) emit('connectors.changed', {})
    }, 90)
    notice.unref?.()
  }
  const hook = gateway({ getSecret, setSecret, notify, timeout: options.filterTimeout })
  let cfg = JSON.parse(q("SELECT value FROM prefs WHERE key='filter'").get()?.value || 'null') || initial()
  let ready = hook.start(cfg).catch(() => {})
  const selected = (source, policy = cfg) => selectedPolicy(source, policy)
  function providers() {
    const base = native.map((x) => ({ ...x }))
    for (const { definition } of q('SELECT definition FROM providers').all()) {
      const def = JSON.parse(definition)
      if (def.builtin)
        Object.assign(
          base.find((x) => x.id === def.id),
          def,
        )
      else base.push(def)
    }
    return base
  }
  function provider(id) {
    const value = providers().find((x) => x.id === id)
    check(value, 'source')
    return value
  }
  function account(id) {
    const row = q('SELECT * FROM accounts WHERE id=?').get(String(id))
    check(row, 'account')
    return row
  }
  const counterView = () =>
    Object.entries(observations).map(([id, [zh, en]]) => ({
      id,
      zh,
      en,
      enabled: counter.has(id),
      count: counter.get(id) || 0,
    }))
  function observe(point) {
    if (!closed && counter.has(point)) {
      counter.set(point, counter.get(point) + 1)
      notify()
    }
  }
  const status = () => ({ ...hook.status(), points: counterView() })
  const counts = new Map()
  const countQuery = q('SELECT count(*) n FROM records WHERE account=? AND generation=?')
  const readVisibility = visibilityReader(db)
  const visibility = (sources) => (closed ? 'closed' : readVisibility(sources))
  const readScope = scopeFingerprintReader(db)
  const scopeFingerprint = (keys) => (closed ? 'closed' : readScope(keys))
  function count(a) {
    if (!a.visible) return 0
    const entry = counts.get(a.id)
    if (entry && entry.generation === a.generation && entry.synced === a.synced) return entry.n
    const n = countQuery.get(a.id, a.generation).n
    counts.set(a.id, { n, generation: a.generation, synced: a.synced })
    return n
  }
  function list(snapshot = false) {
    const accounts = q('SELECT * FROM accounts ORDER BY rowid').all()
    return {
      sandbox,
      accounts: accounts.map((r) => {
        const config = JSON.parse(r.config)
        return {
          id: r.id,
          source: r.source,
          label: r.label,
          config,
          enabled: !!r.enabled,
          count: count(r),
          interval: r.source === 'x' ? 0 : r.minutes,
          nextSync: dueAt(r) == null ? null : iso(dueAt(r)),
          lastSync: r.synced ? iso(r.synced) : null,
          lastOk: config.lastOk || (r.synced ? iso(r.synced) : null),
          resolvedDir: config.resolvedDir || null,
          ...(snapshot ? { snapshot: hash(JSON.stringify([r.generation, r.visible])) } : {}),
          error: r.error,
          busy: inFlight.has(r.id),
          needsSync: !r.visible,
        }
      }),
      providers: providers(),
      hook: status(),
      jobs: [...inFlight.values()].map((x) => ({ id: x.id, source: x.source })),
    }
  }
  const cursors = new Map()
  function records(p) {
    const limit = int(p.limit ?? 100, 1, 2000),
      offset = int(p.offset ?? 0, 0, Number.MAX_SAFE_INTEGER)
    const subset =
      p.sources == null
        ? null
        : (check(Array.isArray(p.sources) && p.sources.length <= 500), new Set(p.sources))
    const visible = q(
      'SELECT id,source,generation,visible,synced FROM accounts WHERE enabled=1 AND visible=1',
    )
      .all()
      .filter(
        (a) =>
          (!p.account || a.id === p.account) &&
          (!p.source || a.source === p.source) &&
          (!subset || subset.has(a.source)),
      )
    const filters = [],
      args = []
    // Dreaming scans each source in order. Use a covering range scan and
    // remember the last (timestamp, ID) so subsequent pages skip no records.
    const single = visible.length === 1
    if (single) {
      filters.push('r.account=?', 'r.generation=?')
      args.push(visible[0].id, visible[0].generation)
    } else {
      filters.push('a.id IN (SELECT value FROM json_each(?))')
      args.push(JSON.stringify(visible.map((x) => x.id)))
    }
    if (p.since != null) {
      filters.push('r.ts>=?')
      args.push(epoch(p.since))
    }
    if (p.until != null) {
      filters.push('r.ts<?')
      args.push(epoch(p.until))
    }
    const text = p.query?.trim()
    if (text) {
      check(text.length <= 256, 'size')
      // ASCII is the only case folded by SQLite lower(). Keep literal search
      // for wildcard characters, and avoid copying whole Chinese documents.
      if (/[a-z]/i.test(text)) {
        filters.push('(instr(lower(r.title),?)>0 OR instr(lower(r.body),?)>0)')
        const ascii = text.replace(/[A-Z]/g, (c) => c.toLowerCase())
        args.push(ascii, ascii)
      } else {
        filters.push('(instr(r.title,?)>0 OR instr(r.body,?)>0)')
        args.push(text, text)
      }
    }
    if (!visible.length) return { total: 0, records: [], offset, limit }
    const simple = !text && p.since == null && p.until == null
    const body =
      (single
        ? ' FROM records r '
        : ' FROM records r JOIN accounts a ON a.id=r.account AND a.generation=r.generation ') +
      'WHERE ' +
      filters.join(' AND ')
    const dir = p.desc ? ' DESC' : ' ASC'
    if (text) {
      // Materialize only matching row IDs once. Count and slice share the
      // same snapshot, even if the requested offset is past the last row.
      const order = ' ORDER BY ts' + dir + ',id' + dir
      const rows = q(
        'WITH hits AS MATERIALIZED (SELECT r.rowid AS key,r.ts,r.id' +
          body +
          '), page AS (SELECT key FROM hits' +
          order +
          ' LIMIT ? OFFSET ?)' +
          ' SELECT n.total,r.id,r.title,r.body,r.detail FROM (SELECT count(*) AS total FROM hits) n' +
          ' LEFT JOIN page ON 1 LEFT JOIN records r ON r.rowid=page.key' +
          order,
      ).all(...args, limit, offset)
      return {
        total: rows[0].total,
        limit,
        offset,
        records: rows
          .filter((r) => r.id != null)
          .map((r) => ({ ...JSON.parse(r.detail), id: r.id, title: r.title, body: r.body })),
      }
    }
    const total = simple
      ? visible.reduce((n, a) => n + count(a), 0)
      : q('SELECT count(*) total' + body).get(...args).total
    const key = single && simple ? JSON.stringify([visible[0], dir]) : null
    const cursor = key && cursors.get(key)
    const seek = cursor && cursor.offset === offset
    const after = seek ? ' AND (r.ts,r.id)' + (p.desc ? '<' : '>') + '(?,?)' : ''
    if (seek) args.push(cursor.ts, cursor.id)
    const rows = q(
      'SELECT r.id,r.ts,r.title,r.body,r.detail' +
        body +
        after +
        ' ORDER BY r.ts' +
        dir +
        ',r.id' +
        dir +
        ' LIMIT ? OFFSET ?',
    ).all(...args, limit, seek ? 0 : offset)
    if (key && rows.length && offset + rows.length < total) {
      if (cursors.size >= 256) cursors.delete(cursors.keys().next().value)
      const { ts, id } = rows.at(-1)
      cursors.set(key, { ts, id, offset: offset + rows.length })
    }
    return {
      total,
      records: rows.map((r) => ({ ...JSON.parse(r.detail), id: r.id, title: r.title, body: r.body })),
      limit,
      offset,
    }
  }
  function transaction(fn) {
    db.exec('BEGIN IMMEDIATE')
    try {
      fn()
      db.exec('COMMIT')
    } catch (e) {
      db.exec('ROLLBACK')
      throw e
    }
  }
  const insert = q('INSERT OR REPLACE INTO records VALUES (?,?,?,?,?,?,?)')
  // Invalidate a cached Dreaming projection in the same transaction as a
  // withdrawal. An unchanged sync or an append need not discard its progress.
  const invalidate = (id) =>
    q('INSERT OR REPLACE INTO prefs VALUES(?,?)').run(visibilityKey(id), randomUUID())
  // A grant that went A -> B -> A must not resurrect the original scope.
  // Rotate only on successful authorization transitions, never on row edits.
  const renewScope = (id) =>
    q('INSERT OR REPLACE INTO prefs VALUES(?,?)').run(scopeGrantKey(id), randomUUID())
  // Compare the final staged generation, not intermediate provider pages.
  // The time index covers the usual unchanged / append-only case. Some
  // providers restamp unchanged events, so recheck moved IDs at their final
  // timestamp before invalidating an in-progress Dreaming receipt.
  const sameContent = `fresh.title=old.title AND fresh.body=old.body AND
    (fresh.detail=old.detail OR
      json_extract(fresh.detail,'$.isPrivate','$.actor','$.mine') =
      json_extract(old.detail,'$.isPrivate','$.actor','$.mine'))`
  const replaced = q(`SELECT old.id,old.ts FROM records old
    WHERE old.account=? AND old.generation=? AND NOT EXISTS (
      SELECT 1 FROM records fresh WHERE fresh.account=old.account AND fresh.generation=?
        AND fresh.ts=old.ts AND fresh.id=old.id AND ${sameContent})`)
  const moved = q(`SELECT 1 FROM records old JOIN records fresh
    ON old.account=fresh.account AND old.id=fresh.id
    WHERE old.account=? AND old.generation=? AND old.ts=? AND old.id=?
      AND fresh.generation=? AND fresh.ts=? AND ${sameContent}`)
  const removeEarlier = q('DELETE FROM records WHERE account=? AND generation=? AND ts=? AND id=?')
  function add({ id, title, body, ...rest }, generation, times) {
    const ts = epoch(rest.at)
    if (times) {
      const previous = times.get(id)
      if (previous !== undefined && previous !== ts) removeEarlier.run(rest.account, generation, previous, id)
      times.set(id, ts)
    }
    insert.run(rest.account, generation, id, ts, title, body, JSON.stringify(rest))
  }
  // Only keep digests of withdrawn IDs while the process is alive. A queued
  // callback, including a late filter lease, must never recreate a deleted row.
  const withdrawn = new Set()
  const pendingActivity = new Map()
  const lastActivity = q(
    `SELECT title,body,json_extract(detail,'$.updated') updated,
       json_extract(detail,'$.isPrivate','$.actor','$.mine') labels
     FROM records WHERE account='jarvis' AND generation=? AND id=?`,
  )
  const lastDismissal = q('SELECT stamp FROM dismissed_activity WHERE id=?')
  function forgetActivity(ids) {
    check(!closed && Array.isArray(ids))
    const keys = ids.map((id) => {
      check(typeof id === 'string' && id.length > 0)
      return hash('jarvis\0' + id)
    })
    if (!keys.length) return 0
    for (const key of keys) {
      withdrawn.add(key)
      pendingActivity.get(key)?.controller.abort()
    }
    let n = 0
    transaction(() => {
      n = q("DELETE FROM records WHERE account='jarvis' AND id IN (SELECT value FROM json_each(?))").run(
        JSON.stringify(keys),
      ).changes
      if (n) invalidate('jarvis')
      q('DELETE FROM dismissed_activity WHERE id IN (SELECT value FROM json_each(?))').run(
        JSON.stringify(keys),
      )
      q("UPDATE accounts SET synced=max(synced+1,?) WHERE id='jarvis'").run(Date.now())
    })
    counts.delete('jarvis')
    notify()
    return n
  }
  async function activity(input, id = 'jarvis') {
    await ready
    if (closed || changing) return false
    const a = account(id)
    if (!a.enabled) return false
    const records = [normalize(input, id, a.source)]
    const key = records[0].id
    if (withdrawn.has(key)) return false
    const previous = id === 'jarvis' && lastActivity.get(a.generation, key)
    const stamp = epoch(records[0].updated)
    if (id === 'jarvis' && lastDismissal.get(key)?.stamp > stamp) return false
    if ((previous && epoch(previous.updated) > stamp) || pendingActivity.get(key)?.stamp > stamp) return false
    const revision = cfg.revision
    observe('connector.before_store')
    let rows = records
    if (selected(a.source)) {
      pendingActivity.get(key)?.controller.abort()
      const controller = new AbortController()
      pendingActivity.set(key, { controller, stamp })
      try {
        rows = await hook.filter(a.source, id, records, controller.signal)
      } catch (error) {
        if (controller.signal.aborted) return false
        throw error
      } finally {
        if (pendingActivity.get(key)?.controller === controller) pendingActivity.delete(key)
      }
      if (controller.signal.aborted) return false
    }
    if (closed || changing || cfg.revision !== revision || withdrawn.has(key)) return false
    const fresh = account(id)
    if (!fresh.enabled || fresh.generation !== a.generation) return false
    transaction(() => {
      // Retain only a hashed message ID and its revision when a Hook drops
      // a replacement. A late older callback must not recreate the row.
      if (id === 'jarvis') {
        if (rows.length) q('DELETE FROM dismissed_activity WHERE id=?').run(key)
        else q('INSERT OR REPLACE INTO dismissed_activity VALUES(?,?)').run(key, stamp)
      }
      if (rows.length) {
        const row = rows[0]
        if (
          previous &&
          (previous.title !== row.title ||
            previous.body !== row.body ||
            previous.labels !== JSON.stringify([row.isPrivate, row.actor, row.mine]))
        )
          invalidate(id)
        add(row, a.generation)
      } else if (q('DELETE FROM records WHERE account=? AND id=?').run(id, records[0].id).changes)
        invalidate(id)
      q('UPDATE accounts SET synced=max(synced+1,?),visible=1,error=NULL WHERE id=?').run(Date.now(), id)
    })
    observe('connector.after_sync')
    notify()
    return true
  }
  function startWatch() {
    if (watcher) {
      watcher()
      watcher = null
    }
    if (closed || sandbox || process.platform !== 'win32') return
    const a = q("SELECT * FROM accounts WHERE source='usage' AND enabled=1").get()
    if (!a || JSON.parse(a.config).auth !== 'foreground') return
    const warning = () => {
      if (closed) return
      q("UPDATE accounts SET error='usage_unavailable' WHERE id=?").run(a.id)
      notify()
    }
    watcher = adapters.foreground(options, (data) => {
      if (!data) return warning()
      const { when, app, duration } = data
      activity({ id: when, updated: when, title: app, body: '', mine: true, meta: { duration } }, a.id).catch(
        warning,
      )
    })
  }
  startWatch()
  function savedHosts() {
    const file = path.join(root, 'Jarvis.db')
    if (!fs.existsSync(file)) return []
    let settingsDb
    try {
      settingsDb = new DatabaseSync(file, { readOnly: true })
      const row = settingsDb.prepare("SELECT v FROM kv WHERE k='settings'").get()
      const parsed = row ? JSON.parse(row.v) : null
      return Array.isArray(parsed?.hosts) ? parsed.hosts : []
    } catch {
      return []
    } finally {
      try {
        settingsDb?.close()
      } catch {}
    }
  }
  function enrichRemoteCodex(input = {}, previous = {}) {
    return enrichRemoteCodexConfig(input, previous, savedHosts())
  }
  function inSandbox(file) {
    const diff = path.relative(fs.realpathSync(root), fs.realpathSync(file))
    return !!diff && !diff.startsWith('..') && !path.isAbsolute(diff)
  }
  async function collect(def, config, secrets, signal, id, background) {
    if (sandbox && options.testAdapter)
      return options.testAdapter({ source: def.id, config, secrets, signal, id })
    if (sandbox && config.path && fs.existsSync(config.path)) check(inSandbox(config.path), 'sandbox')
    if (def.transfer) return transfer.snapshot(config.path, def, signal)
    if (def.custom) return kits.snapshot(config.path, def)
    if (sandbox && (!config.path || !fs.existsSync(config.path))) {
      const now = Date.now()
      return {
        identity: 'test:' + id,
        ...(def.id === 'codex-remote'
          ? {
              last_ok: new Date(now).toISOString().replace(/Z$/, '000+00:00'),
              resolved_dir: config.remote || '~/.codex',
              server_id: config.serverId || config.host || id,
            }
          : {}),
        records: ['Project review · 本周计划', 'Client feedback · 客户反馈', 'Done · 已完成'].map(
          (title, i) => ({
            id: String(i),
            title,
            body: def.name + ' · Windows test ' + (i + 1),
            updated: now - (3 - i) * 60000,
            mine: i !== 1,
            isPrivate: i === 1,
            ...(def.id === 'feishu' && {
              meta: i === 1 ? { chat_mode: 'group' } : { chat_mode: 'p2p', chat_key: hash('sample-' + i) },
            }),
          }),
        ),
      }
    }
    if (def.id === 'dsh') return require('./connectors-dsh.cjs').read(config.path, signal)
    if (sandbox && def.id === 'just-press-record' && !/\.(?:txt|srt|vtt|jsonl?|csv)$/i.test(config.path))
      throw Error('sandbox')
    if (def.id === 'usage' && config.auth === 'foreground') {
      check(process.platform === 'win32' && fs.existsSync(options.python || ''), 'usage_unavailable')
      return { identity: 'foreground', records: [], foreground: true }
    }
    const audio = def.id === 'just-press-record'
    const serviceTools = audio && config.memory && !sandbox ? options.getLife?.()?.tools('all', true) : null
    if (audio && config.memory && !sandbox && !serviceTools) throw Error('memory_unavailable')
    const cached =
      (audio || def.id === 'codex-remote') && !selected(def.id)
        ? q(
            "SELECT DISTINCT coalesce(json_extract(detail,'$.meta.audioKey'), json_extract(detail,'$.meta.cacheKey')) AS key FROM records r JOIN accounts a ON r.account=a.id AND r.generation=a.generation WHERE r.account=? AND a.visible=1 LIMIT 10000",
          )
            .all(id)
            .map((x) => x.key)
            .filter(Boolean)
        : []
    const versions = {}
    if (!selected(def.id) && ['notion', 'gmail', 'imap'].includes(def.id)) {
      const keys = q(
        "SELECT json_extract(detail,'$.meta.cacheKey') AS key,json_extract(detail,'$.meta.cacheVersion') AS revision FROM records r JOIN accounts a ON r.account=a.id AND r.generation=a.generation WHERE r.account=? AND a.visible=1 LIMIT 6000",
      ).all(id)
      for (const item of keys) if (item.key) versions[item.key] = item.revision
    }
    let remoteSyncState
    if (def.id === 'codex-remote') {
      try {
        const stored = q('SELECT value FROM prefs WHERE key=?').get(remoteStateKey(id))?.value
        const parsed = stored ? JSON.parse(stored) : null
        if (parsed && typeof parsed === 'object') {
          if (!selected(def.id) && cached.length > 0) {
            remoteSyncState = parsed
          } else if (parsed.resolved_dir || parsed.binding) {
            remoteSyncState = {
              ...(parsed.resolved_dir ? { resolved_dir: parsed.resolved_dir } : {}),
              ...(parsed.binding ? { binding: parsed.binding } : {}),
            }
          }
        }
      } catch {}
    }
    const result = await adapters.run(
      options,
      {
        source: def.id,
        config,
        secrets,
        cached,
        versions,
        background,
        ...(def.id === 'codex-remote'
          ? { hosts: savedHosts(), ...(remoteSyncState ? { sync_state: remoteSyncState } : {}) }
          : {}),
      },
      signal,
      serviceTools,
    )
    return { ...result, serviceTools }
  }
  async function locations(source) {
    const home = sandbox ? root : require('node:os').homedir()
    const local = (!sandbox && process.env.LOCALAPPDATA) || path.join(home, 'AppData', 'Local')
    const roam = (!sandbox && process.env.APPDATA) || path.join(home, 'AppData', 'Roaming')
    const items = []
    async function candidate(title, location, directory = false) {
      const st = await fs.promises.lstat(location).catch(() => null)
      if (!st || st.isSymbolicLink() || !(directory ? st.isDirectory() : st.isFile())) return
      items.push({ title, config: { path: location } })
    }
    if (source === 'browser') {
      for (const [name, dir, db] of [
        ['Chrome', path.join(local, 'Google', 'Chrome', 'User Data'), 'History'],
        ['Edge', path.join(local, 'Microsoft', 'Edge', 'User Data'), 'History'],
        ['Brave', path.join(local, 'BraveSoftware', 'Brave-Browser', 'User Data'), 'History'],
        ['Firefox', path.join(roam, 'Mozilla', 'Firefox', 'Profiles'), 'places.sqlite'],
      ]) {
        const profiles = await fs.promises.readdir(dir, { withFileTypes: true }).catch(() => [])
        for (const p of profiles)
          if (
            p.isDirectory() &&
            !p.isSymbolicLink() &&
            (name === 'Firefox' || /^(Default|Profile [0-9]+)$/.test(p.name))
          )
            await candidate(name + ' · ' + p.name, path.join(dir, p.name, db))
      }
    } else if (source === 'just-press-record') {
      for (const dir of ['iCloudDrive', 'iCloud Drive', 'Documents'])
        await candidate(dir + ' · Just Press Record', path.join(home, dir, 'Just Press Record'), true)
    } else if (source === 'antigravity') {
      for (const dir of ['antigravity', 'antigravity-cli'])
        await candidate(dir, path.join(home, '.gemini', dir, 'conversation_summaries.db'))
    } else if (['codex', 'claude', 'dsh', 'orca', 'zoom'].includes(source)) {
      const def = provider(source)
      const field = def.fields.find((f) => f.key === 'path')
      const variable = { codex: 'CODEX_HOME', claude: 'CLAUDE_CONFIG_DIR', dsh: 'DSH_HOME' }[source]
      const specified = variable && !sandbox && process.env[variable]
      if (specified && path.isAbsolute(specified))
        await candidate(
          variable,
          path.join(specified, source === 'claude' ? 'projects' : source === 'dsh' ? 'sessions' : ''),
          true,
        )
      await candidate(def.name, field.example, field.type !== 'file')
    } else throw Error('source')
    return items
  }
  const selections = new Map()
  function proof(source, accountId, config, secrets) {
    const token = config.auth === 'oauth' ? null : secrets.token
    return hash(
      JSON.stringify([source, accountId || null, config.auth, config.appId, secrets.clientSecret, token]),
    )
  }
  function releaseSelection(key) {
    const entry = selections.get(key)
    if (!entry) return
    clearTimeout(entry.timer)
    selections.delete(key)
  }
  async function inventory(p) {
    const row = p.id ? account(p.id) : null,
      source = row?.source || p.source
    const local = provider(source).fields.some((f) => f.type === 'groups')
    check(local || source === 'github' || source === 'feishu', 'source')
    const id = row?.id || randomUUID()
    check(!inFlight.has(id) && !changing, 'busy')
    const previous = JSON.parse(row?.config || '{}')
    const old = row ? getSecret(credential(id)) : null
    const { config, secrets } = configFor(
      provider(source),
      { ...p.config, scope: '*' },
      previous,
      old ? JSON.parse(old) : {},
      sandbox,
    )
    const signature = proof(source, row?.id, config, secrets)
    const abort = new AbortController()
    inFlight.set(id, { id, source, abort })
    notify()
    try {
      const request = { source, config, secrets, inventory: true }
      if (local) {
        check(config.path, 'required')
        if (sandbox) check(fs.existsSync(config.path) && inSandbox(config.path), 'sandbox')
      }
      const result =
        sandbox && !local
          ? options.testInventory
            ? await options.testInventory(request)
            : {
                identity: 'test:' + id,
                label: 'QA',
                records:
                  source === 'feishu'
                    ? [
                        { id: 'oc_example', title: 'Design review' },
                        { id: 'oc_team', title: 'Project updates' },
                      ]
                    : [
                        { id: 'example/public', title: 'example/public' },
                        { id: 'example/private', title: 'example/private', private: true },
                      ],
              }
          : await adapters.run(options, request, abort.signal)
      check(!closed && !abort.signal.aborted, 'cancelled')
      const identity = hash(source + '\0' + result.identity)
      if (row && !local) check(identity === row.identity, 'account_changed')
      const choices = result.records.map((r) => {
        check(
          typeof r.id === 'string' &&
            typeof r.title === 'string' &&
            r.id.length <= 512 &&
            !/[\x00-\x1f,]/.test(r.id),
          'format',
        )
        return { id: r.id, title: r.title.slice(0, 200), private: r.private === true }
      })
      let key
      // A scope selector never receives the OAuth secret. Hold it briefly in
      // main-process memory until the matching account is explicitly bound.
      if (config.auth === 'oauth' && result.renewed) {
        if (
          row &&
          previous.appId === config.appId &&
          !p.config?.reauthorize &&
          secrets.token &&
          secrets.token !== result.renewed
        ) {
          setSecret(credential(id), JSON.stringify({ ...secrets, token: result.renewed }))
        }
        key = randomUUID()
        const timer = setTimeout(() => releaseSelection(key), 600000)
        timer.unref()
        selections.set(key, { token: result.renewed, signature, timer, identity })
      }
      return { choices, label: String(result.label || '').slice(0, 128), key }
    } catch (e) {
      throw Error(reason(e))
    } finally {
      inFlight.delete(id)
      notify()
    }
  }
  async function sync(p) {
    await ready
    check(!closed && !changing, 'busy')
    const saved = p.id ? account(p.id) : null
    const def = provider(saved?.source ?? p.source),
      source = def.id
    check(source !== 'jarvis', 'source')
    check(!saved || saved.enabled, 'paused')
    if (!saved && !def.multi)
      check(
        !q('SELECT 1 FROM accounts WHERE source=?').get(source) &&
          ![...inFlight.values()].some((j) => j.source === source),
        'duplicate',
      )
    const id = saved?.id || randomUUID(),
      generation = randomUUID()
    check(!inFlight.has(id), 'busy')
    const old = saved ? getSecret(credential(id)) : null
    const previousSecrets = old ? JSON.parse(old) : {}
    const previousConfig = JSON.parse(saved?.config || '{}')
    const rawInput =
      source === 'codex-remote' ? enrichRemoteCodex(p.config, previousConfig) : p.config
    const { config, secrets } = configFor(
      def,
      rawInput,
      previousConfig,
      previousSecrets,
      sandbox && !def.custom,
    )
    const selection = p.selection ? selections.get(p.selection) : null
    if (p.selection) {
      check(selection && selection.signature === proof(source, saved?.id, config, secrets), 'stale')
      secrets.token = selection.token
    }
    const minutes =
      source === 'x' || config.auth === 'foreground' ? 0 : int(p.interval ?? saved?.minutes ?? 20, 0, 10080)
    config.savedMinutes = minutes || saved?.minutes || JSON.parse(saved?.config || '{}').savedMinutes || 20
    // A background check must never pop up an interactive sign-in flow.
    if (p.background && config.auth === 'oauth' && !secrets.token) throw Error('login_required')
    const label = (p.label || saved?.label || '').trim()
    check(label.length <= 100, 'size')
    const abort = new AbortController()
    const job = { id, source, abort }
    const revision = cfg.revision
    inFlight.set(id, job)
    notify()
    const test = () =>
      check(!closed && !changing && !abort.signal.aborted && revision === cfg.revision, 'cancelled')
    let applied = false
    try {
      const result = await collect(def, config, secrets, abort.signal, id, p.background === true)
      test()
      const identity = hash(source + '\0' + result.identity)
      // These single-account sources identify a snapshot by channel or data
      // type. Only an explicit scope edit can replace that bound snapshot.
      const scopeEdit =
        saved &&
        !p.background &&
        ['google-workspace', 'ms-teams', 'slack'].includes(source) &&
        JSON.parse(saved.config).scope !== config.scope
      if (saved && !def.local && !scopeEdit) check(saved.identity === identity, 'account_changed')
      if (selection) check(selection.identity === identity, 'account_changed')
      const providerLabel = String(result.label || def.name).slice(0, 100)
      const name =
        label ||
        (/^[a-f0-9-]{30,}$/i.test(providerLabel)
          ? def.name + ' · ' + providerLabel.slice(0, 8)
          : providerLabel)
      check(Array.isArray(result.records), 'partial')
      const live = result.foreground && saved && JSON.parse(saved.config).auth === 'foreground'
      const next = live ? saved.generation : generation
      // A provider can return a later version of the same ID on another
      // page. Match INSERT OR REPLACE semantics after any Hook decisions.
      const times = new Map()
      const staged = []
      if (saved && result.reuse?.length) {
        // Only rows still present in the source index and from the same account
        // can be carried forward. Do not bypass a newly active filter policy.
        check(!selected(source) && !!saved.visible, 'mismatch')
        const reuse = q(
          "INSERT OR REPLACE INTO records SELECT account,?,id,ts,title,body,detail FROM records WHERE account=? AND generation=? AND coalesce(json_extract(detail,'$.meta.audioKey'), json_extract(detail,'$.meta.cacheKey')) IN (SELECT value FROM json_each(?))",
        )
        transaction(() => reuse.run(next, id, saved.generation, JSON.stringify(result.reuse)))
        for (const row of q('SELECT id,ts FROM records WHERE account=? AND generation=?').iterate(id, next))
          times.set(row.id, row.ts)
      }
      observe('connector.before_store')
      const filtering = selected(source)
      const batchSize = filtering ? 400 : 1200
      let incoming = result.records
      if (filtering) {
        // A later provider page can supersede an earlier row. Filter only
        // the final version so denying it cannot resurrect an earlier copy.
        const final = new Map()
        for (const row of incoming) final.set(String(row.id), row)
        if (final.size !== incoming.length) incoming = [...final.values()]
      }
      for (let i = 0; i < incoming.length; i += batchSize) {
        test()
        const raw = incoming.slice(i, i + batchSize)
        let chunk = raw.map((row) => normalize(row, id, source))
        const proposals = result.changes?.size
          ? new Map(chunk.map((r, j) => [r.id, result.changes.get(raw[j].id)]))
          : null
        if (selected(source)) chunk = await hook.filter(source, id, chunk, abort.signal)
        test()
        transaction(() => {
          for (const row of chunk) add(row, next, times)
        })
        if (proposals) for (const row of chunk) staged.push(...(proposals.get(row.id) || []))
        await pause()
      }
      test()
      check(
        !q('SELECT 1 FROM accounts WHERE source=? AND identity=? AND id<>?').get(source, identity, id),
        'duplicate',
      )
      if (result.renewed) secrets.token = result.renewed
      if (source === 'codex-remote') {
        if (typeof result.last_ok === 'string' && result.last_ok) config.lastOk = result.last_ok
        if (typeof result.resolved_dir === 'string' && result.resolved_dir)
          config.resolvedDir = result.resolved_dir
        if (typeof result.server_id === 'string' && result.server_id && !config.serverId)
          config.serverId = result.server_id
      }
      let revoked = saved && scopeOf(config) !== scopeOf(JSON.parse(saved.config))
      // An automatic OAuth token refresh is not a new user authorization.
      const authorizationChanged =
        !saved ||
        revoked ||
        !saved.visible ||
        saved.identity !== identity ||
        p.config?.reauthorize === true ||
        def.fields.some(
          ({ type, key }) => type === 'secret' && p.config?.[key] && secrets[key] !== previousSecrets[key],
        )
      if (saved && !live && !revoked) {
        if (filtering) {
          // The policy label may be unchanged while the new decisions
          // remove a previously approved revision or replace its content.
          revoked = !!q(
            'SELECT 1 FROM records old WHERE old.account=? AND old.generation=? AND NOT EXISTS (' +
              'SELECT 1 FROM records fresh WHERE fresh.account=old.account AND fresh.generation=? AND ' +
              'fresh.ts=old.ts AND fresh.id=old.id AND fresh.title=old.title AND fresh.body=old.body ' +
              'AND fresh.detail=old.detail) LIMIT 1',
          ).get(id, saved.generation, next)
        } else {
          for (const row of replaced.iterate(id, saved.generation, next)) {
            const at = times.get(row.id)
            if (
              at === undefined ||
              at === row.ts ||
              !moved.get(id, saved.generation, row.ts, row.id, next, at)
            ) {
              revoked = true
              break
            }
          }
        }
      }
      const value = Object.keys(secrets).length ? JSON.stringify(secrets) : null
      if (value !== (old || null)) setSecret(credential(id), value)
      const now =
        (saved?.synced || 0) > clock() + 60000 ? clock() : Math.max(clock(), (saved?.synced || 0) + 1)
      try {
        transaction(() => {
          if (revoked) invalidate(id)
          if (authorizationChanged) renewScope(id)
          q('INSERT OR REPLACE INTO accounts VALUES(?,?,?,?,?,1,?,?,?,NULL,?,1)').run(
            id,
            source,
            name,
            JSON.stringify(config),
            identity,
            result.foreground ? 0 : minutes,
            now,
            now,
            next,
          )
          if (source === 'codex-remote' && result.sync_state && typeof result.sync_state === 'object') {
            q('INSERT OR REPLACE INTO prefs VALUES(?,?)').run(
              remoteStateKey(id),
              JSON.stringify(result.sync_state),
            )
          }
          if (saved && next !== saved.generation)
            q('DELETE FROM records WHERE account=? AND generation=?').run(id, saved.generation)
        })
        applied = true
        if (!saved?.enabled) emit('connectors.orbit.changed', {})
      } catch (e) {
        if (value !== (old || null)) setSecret(credential(id), old || null)
        throw e
      }
      if (p.selection) releaseSelection(p.selection)
      if (source === 'usage') startWatch()
      let failed = 0
      for (const { name, fields } of staged) {
        if (closed || abort.signal.aborted) break
        try {
          await result.serviceTools.onTool(name, fields)
        } catch {
          failed++
        }
      }
      if (failed && !closed) q("UPDATE accounts SET error='memory_write' WHERE id=?").run(id)
      observe('connector.after_sync')
      return {
        id,
        source,
        lastSync: iso(now),
        lastOk: config.lastOk || iso(now),
        resolvedDir: config.resolvedDir || null,
        count: count(account(id)),
      }
    } catch (e) {
      const code = reason(e)
      if (!closed && saved && !abort.signal.aborted && code !== 'cancelled') {
        q('UPDATE accounts SET error=?,attempt=? WHERE id=?').run(code, clock(), id)
      }
      throw Error(code)
    } finally {
      if (!closed && !applied) q('DELETE FROM records WHERE account=? AND generation=?').run(id, generation)
      inFlight.delete(id)
      notify()
    }
  }
  async function probe(p) {
    await ready
    check(!closed && !changing, 'busy')
    const saved = p.id ? account(p.id) : null
    const def = provider(saved?.source ?? p.source ?? 'codex-remote')
    check(def.id === 'codex-remote', 'source')
    const id = saved?.id || 'probe:' + randomUUID()
    check(!inFlight.has(id), 'busy')
    const previous = JSON.parse(saved?.config || '{}')
    const old = saved ? getSecret(credential(saved.id)) : null
    const { config, secrets } = configFor(
      def,
      enrichRemoteCodex(p.config, previous),
      previous,
      old ? JSON.parse(old) : {},
      sandbox,
    )
    const abort = new AbortController()
    inFlight.set(id, { id, source: def.id, abort })
    notify()
    try {
      if (sandbox) {
        if (options.testAdapter) {
          const res = await options.testAdapter({
            source: def.id,
            config,
            secrets,
            signal: abort.signal,
            id,
            probe: true,
          })
          return {
            ok: true,
            resolvedDir: res.resolved_dir || config.remote || '~/.codex',
            threads: res.threads ?? 0,
            files: res.files ?? 0,
            lastOk: res.last_ok || new Date().toISOString().replace(/Z$/, '000+00:00'),
            serverId: res.server_id || config.serverId || config.host,
          }
        }
        return {
          ok: true,
          resolvedDir: config.remote || '~/.codex',
          threads: 2,
          files: 1,
          lastOk: new Date().toISOString().replace(/Z$/, '000+00:00'),
          serverId: config.serverId || config.host,
        }
      }
      const res = await adapters.run(
        options,
        { source: def.id, config, secrets, probe: true, hosts: savedHosts() },
        abort.signal,
      )
      if (saved && !closed && res.resolved_dir) {
        const latest = account(saved.id)
        const latestCfg = JSON.parse(latest.config)
        latestCfg.resolvedDir = res.resolved_dir
        q('UPDATE accounts SET config=? WHERE id=?').run(JSON.stringify(latestCfg), saved.id)
      }
      return {
        ok: true,
        resolvedDir: res.resolved_dir || config.remote || '~/.codex',
        threads: res.threads ?? 0,
        files: res.files ?? 0,
        lastOk: res.last_ok || null,
        serverId: res.server_id || config.serverId || config.host,
      }
    } catch (e) {
      throw Error(reason(e))
    } finally {
      inFlight.delete(id)
      notify()
    }
  }
  async function policy(p) {
    check(!changing && !inFlight.size, 'busy')
    const next = {
      enabled: p.enabled === true,
      port: int(p.port ?? cfg.port ?? DEFAULT_PORT, 0, 65535),
      policy: String(p.policy || '1'),
      revision: cfg.revision + 1,
      sources: p.sources == null ? null : [...new Set(p.sources.map((id) => provider(id).id))],
    }
    check(!next.enabled || next.sources === null || next.sources.length, 'scope')
    changing = true
    try {
      await hook.start(next)
      check(!closed)
      transaction(() => {
        q("INSERT OR REPLACE INTO prefs VALUES ('filter',?)").run(JSON.stringify(next))
        for (const a of q('SELECT id,source FROM accounts').all()) {
          const before = !!selected(a.source)
          const after = !!selected(a.source, next)
          if (before !== after || (after && (cfg.policy !== next.policy || cfg.port !== next.port)))
            renewScope(a.id)
          if (!selected(a.source, next)) continue
          if (selected(a.source) && cfg.policy === next.policy) continue
          invalidate(a.id)
          // A previous snapshot must never bypass a newly selected policy.
          // Rotate append-only generations as well so new activity cannot reveal old rows.
          if (a.source === 'jarvis' || a.source === 'usage') {
            q('UPDATE accounts SET generation=?,synced=0 WHERE id=?').run(randomUUID(), a.id)
          } else q('UPDATE accounts SET visible=0,synced=0 WHERE id=?').run(a.id)
        }
      })
      cfg = next
      return status()
    } catch (error) {
      if (!closed) await hook.start(cfg).catch(() => {})
      throw error
    } finally {
      changing = false
      notify()
    }
  }
  function install(def) {
    if (!def.builtin)
      check(
        !providers().some((d) => d.id === def.id || d.name.toLowerCase() === def.name.toLowerCase()),
        'duplicate',
      )
    q('INSERT OR REPLACE INTO providers VALUES(?,?)').run(def.id, JSON.stringify(def))
    notify()
    return def
  }
  // Recheck the account immediately before a background read. A user may
  // have disabled or removed it while another source was awaiting OAuth.
  async function syncAll(due = false) {
    const pending = q("SELECT id FROM accounts WHERE enabled=1 AND source<>'jarvis' ORDER BY attempt").all()
    const results = []
    async function worker() {
      while (pending.length && !closed && !changing) {
        const { id } = pending.shift()
        const row = q('SELECT * FROM accounts WHERE id=?').get(id)
        if (!row?.enabled || inFlight.has(id) || JSON.parse(row.config).auth === 'foreground') continue
        const next = dueAt(row)
        if (due && (next == null || next > clock())) continue
        try {
          results.push(await sync({ id, background: due }))
        } catch (e) {
          const code = reason(e)
          if (due && !closed && code !== 'cancelled' && code !== 'busy')
            q('UPDATE accounts SET error=?,attempt=? WHERE id=?').run(code, clock(), id)
          results.push({ id, error: code })
        }
      }
    }
    await Promise.all(Array.from({ length: Math.min(3, pending.length) }, worker))
    if (results.length) notify()
    return results
  }
  let scheduled
  function tick() {
    if (closed || changing) return Promise.resolve([])
    if (!scheduled)
      scheduled = ready
        .then(() => (closed ? [] : syncAll(true)))
        .finally(() => {
          scheduled = null
        })
    return scheduled
  }
  async function exportApproved(p) {
    const a = account(p.id)
    check(a.enabled && a.visible && p.confirm === true, 'consent')
    const version = cfg.revision
    const query = String(p.query || '')
      .trim()
      .toLowerCase()
    check(query.length <= 256, 'size')
    const config = JSON.parse(a.config)
    const def = provider(a.source)
    return transfer.exportRecords(
      options,
      {
        id: a.id,
        source: a.source,
        name: p.english ? def.nameEn : def.name,
        query,
        since: a.source === 'jarvis' ? clock() - 604800000 : null,
        includePrivate: p.includePrivate === true,
      },
      records,
      () => {
        check(!closed && !changing && version === cfg.revision, 'stale')
        const live = account(a.id)
        check(
          live.enabled && live.visible && a.synced === live.synced && a.generation === live.generation,
          'stale',
        )
      },
      [config.path, config.clientFile].filter(Boolean),
    )
  }
  async function handle(method, p = {}) {
    await ready
    check(!closed, 'closed')
    switch (method) {
      case 'recentSummary':
        return q("SELECT source,label,synced FROM accounts WHERE enabled=1 AND visible=1 AND synced>0 AND source<>'jarvis' ORDER BY synced DESC LIMIT 12").all()
      case 'orbit':
        // The welcome surface needs neither account/config details nor a
        // provider refresh. One enabled account is enough for each icon.
        return {
          items: q("SELECT source,max(enabled) enabled FROM accounts WHERE source<>'jarvis' GROUP BY source ORDER BY min(rowid)")
            .all().map(({source,enabled}) => ({source, enabled: !!enabled})),
        }
      case 'list':
        return list(p.snapshot === true)
      case 'records':
        return records(p)
      case 'activity':
        return activity(p)
      case 'pick': {
        const selected = await pick({ directory: !!p.directory })
        check(!sandbox || !selected || inSandbox(selected), 'sandbox')
        return selected
      }
      case 'locations':
        return locations(p.source)
      case 'inventory':
        return inventory(p)
      case 'releaseSelection':
        releaseSelection(p.key)
        return true
      case 'connect':
      case 'sync':
        return sync(p)
      case 'probe':
        return probe(p)
      case 'syncAll':
        return syncAll()
      case 'cancel':
        inFlight.get(p.id)?.abort.abort()
        return true
      case 'update': {
        const row = account(p.id)
        check(row.source !== 'jarvis' && !inFlight.has(row.id), 'busy')
        const enabled = p.enabled == null ? row.enabled : Number(p.enabled === true)
        const minutes =
          row.source === 'x' || JSON.parse(row.config).auth === 'foreground'
            ? 0
            : int(p.interval ?? row.minutes, 0, 10080)
        const label = String(p.label ?? row.label).trim()
        const config = JSON.parse(row.config)
        config.savedMinutes = minutes || row.minutes || config.savedMinutes || 20
        if (row.source === 'just-press-record' && p.revoke) {
          check(['audio', 'memory'].includes(p.revoke))
          config.memory = false
          if (p.revoke === 'audio') config.allowAudio = false
        }
        check(label.length > 0 && label.length <= 100)
        transaction(() => {
          const scopeChanged = scopeOf(config) !== scopeOf(JSON.parse(row.config))
          if (enabled !== row.enabled || scopeChanged) renewScope(row.id)
          if ((row.source === 'feishu' && enabled !== row.enabled) || scopeChanged) invalidate(row.id)
          q('UPDATE accounts SET enabled=?,minutes=?,label=?,config=? WHERE id=?').run(
            enabled,
            minutes,
            label,
            JSON.stringify(config),
            row.id,
          )
        })
        if (row.source === 'usage') startWatch()
        if (enabled !== row.enabled) emit('connectors.orbit.changed', {})
        notify()
        return true
      }
      case 'disconnect': {
        const row = account(p.id)
        check(row.source !== 'jarvis' && !inFlight.has(row.id), 'busy')
        counts.delete(row.id)
        setSecret(credential(row.id), null)
        transaction(() => {
          q('DELETE FROM records WHERE account=?').run(row.id)
          q('DELETE FROM accounts WHERE id=?').run(row.id)
          q('DELETE FROM prefs WHERE key=?').run(visibilityKey(row.id))
          q('DELETE FROM prefs WHERE key=?').run(scopeGrantKey(row.id))
          q('DELETE FROM prefs WHERE key=?').run(remoteStateKey(row.id))
        })
        if (row.source === 'usage') startWatch()
        emit('connectors.orbit.changed', {})
        notify()
        return true
      }
      case 'observe': {
        check(Object.hasOwn(observations, p.point))
        if (p.enabled) counter.set(p.point, 0)
        else counter.delete(p.point)
        notify()
        return status()
      }
      case 'stopHooks':
        counter.clear()
        notify()
        return status()
      case 'sample':
        check(counter.has('model.input'), 'disabled')
        observe('model.input')
        return 'Jarvis Hook sample'
      case 'hook':
        return policy(p)
      case 'bumpPolicy': {
        const current = String(cfg.policy || '1')
        const matchP = /^p(\d+)$/.exec(current)
        const nextPolicy = /^\d+$/.test(current)
          ? String(Number(current) + 1)
          : matchP
            ? 'p' + String(Number(matchP[1]) + 1)
            : 'p-' + randomUUID().slice(0, 8)
        return policy({
          enabled: cfg.enabled,
          port: cfg.port,
          policy: nextPolicy,
          sources: cfg.sources ?? null,
        })
      }
      case 'token': {
        if (!p.rotate) return hook.token()
        const token = hook.rotate()
        transaction(() => {
          for (const row of q('SELECT id,source FROM accounts').all())
            if (selected(row.source)) renewScope(row.id)
        })
        return token
      }
      case 'hookTest': {
        if (cfg.enabled) check(hook.status().online, 'filter_offline')
        return hook.selfTest({ isolated: p.isolated === true })
      }
      case 'saveTemplate':
        return transfer.template(options, p.english === true)
      case 'export':
        return exportApproved(p)
      case 'import': {
        const file = await pick({ directory: false })
        if (!file) return null
        check(!sandbox || inSandbox(file), 'sandbox')
        try {
          return install(/\.jsonl$/i.test(file) ? await transfer.inspect(file) : await kits.inspect(file))
        } catch (e) {
          throw Error(reason(e))
        }
      }
      case 'remove': {
        check(
          provider(p.source).custom &&
            !q('SELECT 1 FROM accounts WHERE source=?').get(p.source) &&
            ![...inFlight.values()].some((j) => j.source === p.source),
          'busy',
        )
        q('DELETE FROM providers WHERE id=?').run(p.source)
        notify()
        return true
      }
      case 'directory':
        check(!sandbox, 'sandbox')
        return kits.index()
      case 'website':
        check(!sandbox, 'sandbox')
        return openExternal(kits.hub)
      case 'download':
        check(!sandbox, 'sandbox')
        return install(await kits.download(p.id))
      case 'share':
        check(!sandbox, 'sandbox')
        return kits.share(p)
      default:
        throw Error('unknown_method')
    }
  }
  const resume = () => tick().catch(() => {})
  const power = Object.hasOwn(options, 'powerMonitor')
    ? options.powerMonitor
    : !sandbox && require('node:worker_threads').isMainThread && process.versions.electron
      ? require('electron').powerMonitor
      : null
  power?.on('resume', resume)
  const interval = setInterval(resume, 30000)
  interval.unref()
  const initialSync = sandbox ? null : setTimeout(resume, 3500)
  initialSync?.unref()
  function dispose() {
    if (closed) return
    closed = true
    clearInterval(interval)
    clearTimeout(initialSync)
    power?.off('resume', resume)
    clearTimeout(notice)
    if (watcher) watcher()
    for (const job of inFlight.values()) job.abort.abort()
    for (const key of selections.keys()) releaseSelection(key)
    hook.dispose()
    db.close()
  }
  return { handle, dispose, observe, visibility, scopeFingerprint, forgetActivity, tick }
}
module.exports = {
  createConnectors,
  configFor,
  visibilityReader,
  scopeFingerprintReader,
  enrichRemoteCodexConfig,
}
