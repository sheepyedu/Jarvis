'use strict'
const { DatabaseSync } = require('node:sqlite')
const { join } = require('node:path')
const { mkdirSync } = require('node:fs')
const { randomUUID, createHash } = require('node:crypto')
const id = () => randomUUID()
const categories = ['people', 'projects', 'tasks', 'knowledge', 'life']
const frequencies = ['once', 'hourly', 'daily', 'weekdays', 'weekly', 'monthly']
const day = 86400000
function assert(ok, reason = 'invalid_input') {
  if (!ok) throw Object.assign(new Error(reason), { code: reason })
}
function text(value, required = false, max = 32000) {
  assert(typeof value === 'string' && value.length <= max, 'invalid_text')
  const result = value.trim()
  assert(!required || result, 'missing_text')
  return result
}
function timestamp(value) {
  if (value == null || value === '') return null
  const t = typeof value === 'number' ? value : typeof value === 'string' ? Date.parse(value) : NaN
  assert(Number.isFinite(t) && !isNaN(new Date(t).getTime()), 'invalid_date')
  return Math.floor(t)
}
function dayKey(ms) {
  const d = new Date(ms)
  return [
    d.getFullYear(),
    String(d.getMonth() + 1).padStart(2, '0'),
    String(d.getDate()).padStart(2, '0'),
  ].join('-')
}
function localDay(dayString, add = 0) {
  assert(typeof dayString === 'string' && /^\d{4}-\d\d-\d\d$/.test(dayString), 'invalid_day')
  const d = new Date(dayString + 'T00:00:00')
  assert(dayKey(d) === dayString, 'invalid_day')
  d.setDate(d.getDate() + add)
  return d.getTime()
}
function nextRun(job, now) {
  const { frequency, at } = job
  if (frequency === 'once') return null
  assert(frequencies.includes(frequency), 'invalid_frequency')
  const a = new Date(at),
    n = new Date(Math.max(now, at)),
    base = n.getTime()
  if (frequency === 'hourly') {
    n.setMinutes(a.getMinutes(), 0, 0)
    if (+n <= base) n.setHours(n.getHours() + 1)
    return +n
  }
  n.setHours(a.getHours(), a.getMinutes(), 0, 0)
  for (let i = 0; i < 70; i++) {
    if (
      +n > base &&
      (frequency === 'daily' ||
        (frequency === 'weekly' && n.getDay() === a.getDay()) ||
        (frequency === 'weekdays' && ![0, 6].includes(n.getDay())) ||
        (frequency === 'monthly' && n.getDate() === a.getDate()))
    )
      return +n
    n.setDate(n.getDate() + 1)
    n.setHours(a.getHours(), a.getMinutes(), 0, 0)
  }
  throw new Error('invalid_date')
}
function failure(e) {
  if (
    [
      'provider_offline',
      'provider_busy',
      'quota_exhausted',
      'authorization',
      'cli_unavailable',
      'cancelled',
      'schedule_busy',
      'schedule_context_changed',
    ].includes(e?.code)
  )
    return e.code
  const reason = String(e?.code || '') + ' ' + String(e?.message ?? e)
  if (reason.includes('schedule_busy')) return 'schedule_busy'
  if (reason.includes('schedule_context_changed')) return 'schedule_context_changed'
  if (/quota|usage[ _.\-]?limit|credits|额度/i.test(reason)) return 'quota_exhausted'
  if (/401|authorization|unauth|login|sign[ -]?in|api.key|登录/i.test(reason)) return 'authorization'
  if (
    /rate[ _.\-]?limit|overloaded|busy|429|50[0234]|high demand|service unavailable|服务繁忙|频率限制/i.test(
      reason,
    )
  )
    return 'provider_busy'
  if (
    /offline|ECONN|ENET|ETIME|network|connect|timeout|timed out|stream disconnected|dns|error sending request|网络|连接已断开|连接已关闭/i.test(
      reason,
    )
  )
    return 'provider_offline'
  if (/cli_unavailable|ENOENT|not (installed|found)|unavailable agent|未安装|未找到/i.test(reason))
    return 'cli_unavailable'
  if (/cancel|abort/i.test(reason)) return 'cancelled'
  for (const key of [
    'schedule_context_changed',
    'missing_receipt',
    'no_events',
    'source_unavailable',
    'write_conflict',
    'empty_response',
    'unknown_tool',
    'evidence_required',
    'manual_record',
    'unverified_source',
    'invalid_receipt',
    'storage_error',
    'context_too_large',
  ])
    if (reason.includes(key)) return key
  return 'provider_error'
}
function retry(code, previous, now, quotaResetAt) {
  const count = previous?.code === code ? Math.min(previous.count + 1, 1000) : 1
  const quota = code === 'quota_exhausted'
  if (quota && Number.isSafeInteger(quotaResetAt) && quotaResetAt > now && quotaResetAt - now <= 8 * day)
    return { code, count, next: quotaResetAt + 5000, quotaResetAt }
  const temporary =
    quota ||
    [
      'authorization',
      'provider_offline',
      'provider_busy',
      'cli_unavailable',
      'no_events',
      'source_unavailable',
    ].includes(code)
  const delay = Math.min(
    quota ? 3600 : 1800,
    (quota ? 900 : code === 'authorization' ? 300 : 60) * 2 ** Math.min(5, count - 1),
  )
  return { code, count, next: count >= 3 && !temporary ? null : now + delay * 1000 }
}
const hash = (s) => createHash('sha256').update(s).digest('hex')
const strings = (xs) => {
  assert(Array.isArray(xs) && xs.every((v) => typeof v === 'string' && v.trim()), 'invalid_ids')
  return [...new Set(xs)]
}
function cleanName(value) {
  return value.split(/\s*(?:[|｜]|·\s|\s[-—]\s|[（(【])\s*/u)[0].trim() || value
}
const normalize = (s) => s.normalize('NFKC').trim().replace(/\s+/g, ' ').toLowerCase()
function scopeAllows(row, scope) {
  return (
    scope === 'all' ||
    ((scope === 'combined' || (scope === 'work' && row.memoryDomain === 'work')) &&
      !row.isPrivate &&
      !row.frozen)
  )
}
function publicCopy(row) {
  const { evidence, formerNames, visibilityVersion, ...safe } = row
  return safe
}
// A phone can miss both sides of a visibility change, even across restarts.
// Reuse the existing row version; never take this marker from an edit payload.
function trackVisibility(before, row, linkedFreezeChanged = false) {
  if (before) {
    if (!!before.isPrivate !== !!row.isPrivate || !!before.frozen !== !!row.frozen || linkedFreezeChanged)
      row.visibilityVersion = row.version
    else if (before.visibilityVersion) row.visibilityVersion = before.visibilityVersion
  }
  return row
}
function createStore(root, now) {
  mkdirSync(root, { recursive: true })
  const db = new DatabaseSync(join(root, 'life-v1.db'))
  db.exec(`
    PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000; PRAGMA foreign_keys=ON;
    -- Demand-loaded, per connection. Avoid thrashing between timeline,
    -- run_index and seen pages during first Dreaming on Windows.
    PRAGMA cache_size=-65536;
    CREATE TABLE IF NOT EXISTS objects(kind TEXT NOT NULL,id TEXT NOT NULL,stamp INTEGER NOT NULL,payload TEXT NOT NULL,PRIMARY KEY(kind,id));
    CREATE INDEX IF NOT EXISTS recent ON objects(kind,stamp DESC);
    CREATE TABLE IF NOT EXISTS timeline(id TEXT PRIMARY KEY,source TEXT NOT NULL,at INTEGER NOT NULL,updated INTEGER NOT NULL,
      title TEXT NOT NULL,body TEXT NOT NULL,private INTEGER NOT NULL,mine INTEGER,hash TEXT NOT NULL,seen TEXT);
    CREATE INDEX IF NOT EXISTS chronology ON timeline(at,id);
    CREATE INDEX IF NOT EXISTS source_time ON timeline(source,at);
    CREATE INDEX IF NOT EXISTS unseen ON timeline(at,id) WHERE seen IS NOT hash;
    CREATE TABLE IF NOT EXISTS timeline_progress(source TEXT NOT NULL,id TEXT NOT NULL,hash TEXT NOT NULL,PRIMARY KEY(source,id)) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS run_index(job TEXT NOT NULL,id TEXT NOT NULL,hash TEXT NOT NULL,PRIMARY KEY(job,id));
    CREATE TABLE IF NOT EXISTS run_read(job TEXT NOT NULL,id TEXT NOT NULL,PRIMARY KEY(job,id),FOREIGN KEY(job,id) REFERENCES run_index(job,id) ON DELETE CASCADE);`)
  const columns = db.prepare('PRAGMA table_info(timeline)').all()
  for (const name of ['actor', 'account'])
    if (!columns.some((c) => c.name === name)) db.exec('ALTER TABLE timeline ADD COLUMN ' + name + ' TEXT')
  const cache = new Map()
  const q = (sql) => {
    if (!cache.has(sql)) {
      if (cache.size > 160) cache.clear()
      cache.set(sql, db.prepare(sql))
    }
    return cache.get(sql)
  }
  const get = (kind, key) => {
    const row = q('SELECT payload FROM objects WHERE kind=? AND id=?').get(kind, key)
    return row ? JSON.parse(row.payload) : null
  }
  // Per-connection editions follow both full rollbacks and Dreaming's
  // preview savepoints. TEMP triggers include autocommit writes as well.
  const epoch = id()
  db.exec(`
    CREATE TEMP TABLE list_editions(kind TEXT PRIMARY KEY, edition INTEGER NOT NULL);
    INSERT INTO temp.list_editions VALUES('memory',0),('todo',0);
    CREATE TEMP TRIGGER list_insert AFTER INSERT ON main.objects
    WHEN NEW.kind IN ('memory','todo') BEGIN
      UPDATE list_editions SET edition=edition+1 WHERE kind=NEW.kind;
    END;
    CREATE TEMP TRIGGER list_delete AFTER DELETE ON main.objects
    WHEN OLD.kind IN ('memory','todo') BEGIN
      UPDATE list_editions SET edition=edition+1 WHERE kind=OLD.kind;
    END;`)
  function snapshot(kind) {
    // data_version covers changes committed by *other* SQLite connections.
    const external = q('PRAGMA data_version').get().data_version
    const local = q('SELECT edition FROM temp.list_editions WHERE kind=?').get(kind).edition
    return [epoch, kind, local, external].join('/')
  }
  const put = (kind, key, row) => {
    q('INSERT OR REPLACE INTO objects VALUES(?,?,?,?)').run(kind, key, now(), JSON.stringify(row))
    return row
  }
  const remove = (kind, key) => q('DELETE FROM objects WHERE kind=? AND id=?').run(kind, key).changes > 0
  const rows = (kind, limit = -1, offset = 0) =>
    q('SELECT payload FROM objects WHERE kind=? ORDER BY stamp DESC,rowid DESC LIMIT ? OFFSET ?')
      .all(kind, limit, offset)
      .map((r) => JSON.parse(r.payload))
  let active = false
  function atomic(fn) {
    if (active) return fn()
    db.exec('BEGIN IMMEDIATE')
    active = true
    try {
      const v = fn()
      assert(!v?.then, 'async_transaction')
      db.exec('COMMIT')
      return v
    } catch (e) {
      db.exec('ROLLBACK')
      throw e
    } finally {
      active = false
    }
  }
  function list(kind, p = {}) {
    const { scope = 'work', query = '', id, category, offset = 0, limit = 100 } = p
    assert(['none', 'work', 'combined', 'all'].includes(scope), 'invalid_scope')
    const term = normalize(text(query))
    assert(
      Number.isSafeInteger(offset) && offset >= 0 && Number.isSafeInteger(limit) && limit > 0,
      'invalid_page',
    )
    if (p.paged === true) {
      // Only the desktop's existing full-library view uses this path. Keep
      // filtered, model, mobile and link-redaction semantics independent.
      assert(
        (kind === 'memory' || kind === 'todo') &&
          scope === 'all' &&
          p.frozen === true &&
          !term &&
          !category &&
          !id &&
          limit <= 1024,
        'invalid_page',
      )
      const token = snapshot(kind)
      assert(offset === 0 ? p.snapshot == null : p.snapshot === token, 'list_changed')
      if (!offset && p.ifSame === token) return { unchanged: true, snapshot: token }
      const total = q('SELECT COUNT(*) n FROM objects WHERE kind=?').get(kind).n
      const items = []
      let bytes = 0
      // Resolve ordered rowids before reading payloads. Equal timestamps
      // are common for imports, and sorting full JSON blobs is expensive.
      const page = q(
        'SELECT o.payload FROM (SELECT rowid AS rid,stamp FROM objects WHERE kind=? ORDER BY stamp DESC,rowid DESC LIMIT ? OFFSET ?) p JOIN objects o ON o.rowid=p.rid ORDER BY p.stamp DESC,p.rid DESC',
      )
      for (const { payload } of page.iterate(kind, limit, offset)) {
        bytes += Buffer.byteLength(payload)
        if (items.length && bytes > 3 * 1024 * 1024) break
        // These rows already contain JSON produced by put(). Only the
        // guarded desktop page reader opts in. Passing one string avoids
        // copying thousands of nested properties across contextBridge.
        items.push(p.packed === true ? payload : JSON.parse(payload))
      }
      assert(snapshot(kind) === token, 'list_changed')
      const end = offset + items.length
      const content = p.packed === true ? { itemsJSON: '[' + items.join(',') + ']' } : { items }
      return { ...content, total, offset, next: end < total ? end : null, snapshot: token }
    }
    const pool = rows(kind).filter((r) => scopeAllows(r, scope))
    const allowed = new Set(
      scope !== 'all'
        ? rows('memory')
            .filter((r) => scopeAllows(r, scope))
            .map((r) => r.id)
        : [],
    )
    const found = pool.filter(
      (r) =>
        (scope === 'all' || !r.memoryId || allowed.has(r.memoryId)) &&
        (!id || id === r.id) &&
        (!category || category === r.category) &&
        (!r.frozen || p.frozen === true) &&
        (!term ||
          normalize([r.title, r.body, r.text, ...Object.values(r.fields || {})].join(' ')).includes(term)),
    )
    const items = found.slice(offset, offset + limit).map((r) => {
      if (scope === 'all') return r
      const safe = publicCopy(r)
      if (safe.links) safe.links = safe.links.filter((l) => allowed.has(l))
      if (!allowed.has(safe.memoryId)) delete safe.memoryId
      return safe
    })
    return {
      items,
      total: found.length,
      offset,
      next: offset + items.length < found.length ? offset + items.length : null,
    }
  }
  function memory(p, mode = 'user', opts = {}) {
    const existing = p.id ? get('memory', p.id) : null
    if (p.id) assert(existing, 'memory_missing')
    if (p.version != null) assert(p.version === existing?.version, 'write_conflict')
    const key = existing?.id || id(),
      old = existing || {},
      category = p.category ?? old.category ?? 'knowledge'
    assert(categories.includes(category), 'invalid_category')
    if (existing && (mode === 'dream' || opts.protectManual))
      assert(old.dreamManaged && !old.pinned, 'manual_record')
    const state = p.state ?? (category === old.category ? old.state : 0)
    assert(
      Number.isInteger(state) && state >= 0 && state < [5, 5, 6, 7, 5][categories.indexOf(category)],
      'invalid_state',
    )
    const heading = text(p.title ?? old.title, true, 500)
    const title = category === 'people' ? cleanName(heading) : heading
    const domain =
      p.memoryDomain ??
      old.memoryDomain ??
      (['people', 'life'].includes(category) && p.isPrivate
        ? 'personal'
        : category === 'life'
          ? 'personal'
          : 'work')
    assert(['work', 'personal'].includes(domain), 'invalid_domain')
    const isPrivate = p.isPrivate ?? old.isPrivate ?? false
    assert(
      typeof isPrivate === 'boolean' && (!old.isPrivate || isPrivate || mode === 'user'),
      'privacy_locked',
    )
    const labels = p.fields ?? old.fields ?? {}
    assert(
      typeof labels === 'object' &&
        !Array.isArray(labels) &&
        Object.values(labels).every((x) => typeof x === 'string' && x.length <= 8000),
      'invalid_fields',
    )
    const links = strings(p.links ?? old.links ?? []).filter((x) => x !== key)
    assert(
      links.every((l) => get('memory', l)),
      'invalid_links',
    )
    const importance = p.importance ?? old.importance ?? 2
    assert(Number.isInteger(importance) && importance >= 1 && importance <= 5, 'invalid_importance')
    const content = text(p.body ?? old.body ?? '', false, 128000)
    const evidence =
      mode === 'user' ? old.evidence || [] : strings([...(old.evidence || []), ...(p.evidence || [])])
    const completed = (category === 'tasks' && state >= 4) || (category === 'projects' && state >= 3)
    const proposal =
      completed || !['tasks', 'projects'].includes(category)
        ? null
        : p.proposal === undefined
          ? old.proposal || null
          : p.proposal === null
            ? null
            : text(p.proposal, true, 1000)
    const proposalAt = proposal
      ? p.proposal !== undefined && p.proposal !== old.proposal
        ? now()
        : old.proposalAt || now()
      : null
    const row = {
      id: key,
      title,
      body: content,
      category,
      memoryDomain: domain,
      state,
      isPrivate,
      links,
      fields: labels,
      importance,
      deadline: timestamp(p.due !== undefined ? p.due : p.deadline !== undefined ? p.deadline : old.deadline),
      occurred: timestamp(p.occurred !== undefined ? p.occurred : old.occurred),
      created: old.created || now(),
      updated: now(),
      version: (old.version || 0) + 1,
      pinned: !!(p.pinned ?? old.pinned),
      frozen: !!(p.frozen ?? old.frozen),
      source: old.source || mode,
      dreamManaged: existing ? (mode === 'user' ? false : old.dreamManaged) : mode === 'dream',
      evidence,
      ...(proposal ? { proposal, proposalAt } : { proposal: null }),
    }
    if (category === 'people') {
      row.peopleGroup = p.peopleGroup ?? old.peopleGroup ?? 'friends'
      assert(['friends', 'family'].includes(row.peopleGroup), 'invalid_people_group')
      row.formerNames = [
        ...new Set([...(old.formerNames || []), old.title, heading].filter((n) => n && n !== title)),
      ]
    }
    put('memory', key, trackVisibility(existing, row))
    for (const todo of rows('todo').filter((t) => t.memoryId === key)) {
      const done = row.category === 'tasks' && row.state === 4
      const updated = {
        ...todo,
        memoryId: row.category === 'tasks' ? key : null,
        text: title,
        due: row.deadline,
        isPrivate,
        memoryDomain: domain,
        updated: now(),
        version: todo.version + 1,
      }
      if (done && mode !== 'user') updated.proposal = 'memory'
      if (mode === 'user') {
        updated.finished = done ? todo.finished || now() : null
        if (done) updated.proposal = null
        updated.dreamManaged = false
      }
      put('todo', todo.id, trackVisibility(todo, updated, !!old.frozen !== row.frozen))
    }
    return row
  }
  function todo(p, mode = 'user', opts = {}) {
    const old = p.id ? get('todo', p.id) : null
    if (p.id) assert(old, 'todo_missing')
    if (p.version != null) assert(p.version === old?.version, 'write_conflict')
    if (old && (mode === 'dream' || opts.protectManual))
      assert(old.dreamManaged ?? old.source === 'dream', 'manual_record')
    const linked = p.memoryId === undefined ? old?.memoryId : p.memoryId
    const card = linked ? get('memory', linked) : null
    if (p.memoryVersion !== undefined) assert(card?.version === p.memoryVersion, 'write_conflict')
    if (linked)
      assert(
        card?.category === 'tasks' && !rows('todo').some((t) => t.memoryId === linked && t.id !== p.id),
        'invalid_task_link',
      )
    const key = old?.id || id()
    const priority = p.priority ?? old?.priority ?? card?.importance ?? 2
    assert(Number.isInteger(priority) && priority >= 1 && priority <= 5, 'invalid_priority')
    const finished = timestamp(
      p.finished !== undefined ? p.finished : old ? old.finished : card?.state === 4 ? now() : null,
    )
    const isPrivate = p.isPrivate ?? old?.isPrivate ?? card?.isPrivate ?? false
    const memoryDomain = p.memoryDomain ?? old?.memoryDomain ?? card?.memoryDomain ?? 'work'
    assert(typeof isPrivate === 'boolean' && ['personal', 'work'].includes(memoryDomain))
    assert(!card?.isPrivate || isPrivate, 'privacy_locked')
    if (mode !== 'user' && old?.isPrivate) assert(isPrivate, 'privacy_locked')
    const row = {
      id: key,
      text: text(p.text ?? old?.text ?? card?.title, true, 2048),
      due: timestamp(p.due !== undefined ? p.due : old ? old.due : card?.deadline),
      priority,
      isPrivate,
      memoryDomain,
      finished,
      created: old?.created || now(),
      updated: now(),
      memoryId: linked || null,
      version: (old?.version || 0) + 1,
      proposal: finished ? null : p.proposal === undefined ? old?.proposal || null : p.proposal,
      source: old?.source || mode,
      dreamManaged: old
        ? mode === 'user'
          ? false
          : (old.dreamManaged ?? old.source === 'dream')
        : mode === 'dream',
      evidence:
        mode === 'user' ? old?.evidence || [] : strings([...(old?.evidence || []), ...(p.evidence || [])]),
    }
    let updatedCard
    if (card) {
      if (mode === 'dream' || opts.protectManual)
        assert(card.dreamManaged && !card.pinned, 'manual_record')
      const nextState = finished ? 4 : card.state === 4 ? 1 : card.state
      const clearCardProposal = !!finished || p.proposal === null
      updatedCard = put('memory', card.id, trackVisibility(card, {
        ...card,
        updated: now(),
        version: card.version + 1,
        title: row.text,
        isPrivate,
        memoryDomain,
        deadline: row.due,
        state: nextState,
        importance: priority,
        dreamManaged: mode === 'user' ? false : card.dreamManaged,
        ...(clearCardProposal ? { proposal: null, proposalAt: undefined } : {}),
      }))
    }
    put('todo', key, trackVisibility(old, row))
    // Only the editor that supplied a card version may advance its draft to
    // this transaction's version. Never persist the receipt on the to-do.
    return p.memoryVersion === undefined ? row : { ...row, memoryVersion: updatedCard.version }
  }
  function unlink(key, redirect = null, opts = {}) {
    const target = get('memory', key)
    for (const card of rows('memory').filter((c) => c.links.includes(key))) {
      const links = [
        ...new Set(card.links.map((l) => (l === key ? redirect : l)).filter((l) => l && l !== card.id)),
      ]
      put('memory', card.id, { ...card, links, version: card.version + 1, updated: now() })
    }
    for (const row of rows('todo').filter((t) => t.memoryId === key)) {
      if (!redirect && opts.cascade !== false && target?.category === 'tasks') {
        remove('todo', row.id)
      } else {
        put('todo', row.id, { ...row, memoryId: redirect, version: row.version + 1, updated: now() })
      }
    }
    return remove('memory', key)
  }
  function merge(p, mode = 'user', opts = {}) {
    const keep = get('memory', p.keep),
      drop = get('memory', p.drop)
    if (p.keepVersion !== undefined || p.dropVersion !== undefined)
      assert(
        keep && drop && keep.version === p.keepVersion && drop.version === p.dropVersion,
        'write_conflict',
      )
    assert(keep && drop && keep.id !== drop.id && keep.category === drop.category, 'invalid_merge')
    assert(keep.memoryDomain === drop.memoryDomain, 'different_domains')
    assert(
      rows('todo').filter((r) => r.memoryId === keep.id || r.memoryId === drop.id).length <= 1,
      'two_linked_tasks',
    )
    if (mode === 'dream' || opts.protectManual)
      assert(keep.dreamManaged && drop.dreamManaged && !drop.pinned && !keep.pinned, 'manual_record')
    const links = [...new Set([...keep.links, ...drop.links].filter((l) => l !== drop.id && l !== keep.id))]
    const body = p.body ?? [...new Set([keep.body, drop.body].filter(Boolean))].join('\n\n')
    const fields = { ...drop.fields, ...keep.fields }
    for (const k of Object.keys(drop.fields))
      if (keep.fields[k] && drop.fields[k] !== keep.fields[k])
        fields[k] = keep.fields[k] + '\n' + drop.fields[k]
    if (keep.category === 'people') require('./people-import.cjs').beforeMerge(db, keep.id, drop.id)
    unlink(drop.id, keep.id)
    const next = memory(
      {
        id: keep.id,
        links,
        fields,
        body,
        isPrivate: keep.isPrivate || drop.isPrivate,
        pinned: keep.pinned || drop.pinned,
      },
      mode,
      opts,
    )
    return put('memory', keep.id, { ...next, evidence: [...new Set([...keep.evidence, ...drop.evidence])] })
  }
  function ingest(items, staging) {
    assert(Array.isArray(items), 'invalid_events')
    const statement =
      staging ||
      q(`INSERT INTO timeline(id,source,at,updated,title,body,private,mine,actor,account,hash) VALUES(?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET source=excluded.source,at=excluded.at,updated=excluded.updated,title=excluded.title,body=excluded.body,private=excluded.private,mine=excluded.mine,actor=excluded.actor,account=excluded.account,hash=excluded.hash
      WHERE timeline.hash<>excluded.hash AND timeline.updated<=excluded.updated`)
    let changed = 0
    for (const item of items) {
      const source = text(item.source, true, 128),
        itemId = text(item.id, true, 2048),
        at = timestamp(item.at ?? item.updated)
      assert(at != null, 'missing_time')
      const updated = timestamp(item.updated ?? at),
        title = text(item.title ?? '', false, 20000),
        body = text(item.body ?? item.text ?? '', false, 10_000_000)
      const mine = item.mine ?? item.outbound
      const privateFlag = !!item.isPrivate
      const EventID = hash(JSON.stringify([source, itemId])).slice(0, 32)
      const actor = typeof item.actor === 'string' ? item.actor.slice(0, 180) : ''
      const account = item.account ? hash(source + '|' + String(item.account)).slice(0, 16) : null
      const values = [
        source,
        at,
        updated,
        title,
        body,
        Number(privateFlag),
        mine == null ? null : Number(!!mine),
        actor,
        account,
      ]
      changed += statement.run(EventID, ...values, hash(JSON.stringify(values))).changes
    }
    return { changed }
  }
  function timeline(p = {}, job = null) {
    const where = [],
      args = []
    if (job) {
      where.push(
        'EXISTS(SELECT 1 FROM run_index r WHERE r.id=timeline.id AND r.job=? AND r.hash=timeline.hash)',
      )
      args.push(job)
    }
    if (job && p.unreadOnly) {
      where.push('NOT EXISTS(SELECT 1 FROM run_read k WHERE k.id=timeline.id AND k.job=?)')
      args.push(job)
    }
    const { limit = 50, offset = 0 } = p
    assert(
      Number.isSafeInteger(limit) && limit > 0 && Number.isSafeInteger(offset) && offset >= 0,
      'invalid_page',
    )
    for (const [field, comparison] of [
      ['since', 'at>=?'],
      ['until', 'at<?'],
    ])
      if (p[field] != null) {
        where.push(comparison)
        args.push(timestamp(p[field]))
      }
    if (p.sources) {
      const sources = strings(p.sources)
      where.push('source IN (SELECT value FROM json_each(?))')
      args.push(JSON.stringify(sources))
    }
    if (p.source) {
      where.push('source=?')
      args.push(text(p.source, true))
    }
    if (p.actor) {
      where.push('actor=?')
      args.push(text(p.actor, true))
    }
    if (p.account) {
      where.push('account=?')
      args.push(text(p.account, true))
    }
    if (p.query) {
      where.push("instr(lower(title||' '||body||' '||coalesce(actor,'')),lower(?))>0")
      args.push(text(p.query, true))
    }
    if (p.ids) {
      where.push('id IN (SELECT value FROM json_each(?))')
      args.push(JSON.stringify(strings(p.ids)))
    }
    const clause = where.length ? ' WHERE ' + where.join(' AND ') : ''
    const total = q('SELECT count(*) n FROM timeline' + clause).get(...args).n
    const events = q(
      'SELECT id,source,at,actor,account,title,substr(body,?,?) AS body,length(body) AS textLength,private AS isPrivate,mine FROM timeline' +
        clause +
        ' ORDER BY at,id LIMIT ? OFFSET ?',
    ).all((p.textOffset ?? 0) + 1, p.full ? 10000000 : 1500, ...args, Math.min(limit, 1000), offset)
    return {
      items: events,
      total,
      offset,
      next: events.length + offset < total ? offset + events.length : null,
    }
  }
  function overview({ group = 'month', source, offset = 0, limit = 32 }, job) {
    const dimensions = {
      source: 'source',
      actor: 'actor',
      account: 'account',
      day: "date(at/1000,'unixepoch','localtime')",
      month: "strftime('%Y-%m',at/1000,'unixepoch','localtime')",
    }
    assert(
      Object.hasOwn(dimensions, group) &&
        Number.isSafeInteger(limit) &&
        limit > 0 &&
        Number.isSafeInteger(offset) &&
        offset >= 0,
      'invalid_page',
    )
    const sql =
      'SELECT ' +
      dimensions[group] +
      ' label,count(*) records,min(at) first,max(at) last,sum(at>=?) recent,sum(mine=1) outbound,max(private) isPrivate FROM timeline JOIN run_index USING(id) WHERE job=? AND timeline.hash=run_index.hash' +
      (source ? ' AND source=?' : '') +
      ' GROUP BY label'
    const params = [job.until - 30 * day, job.id, ...(source ? [source] : [])]
    const rows = q(
      'SELECT *,count(*) OVER() total FROM (' +
        sql +
        ') ORDER BY ' +
        (['day', 'month'].includes(group) ? 'label DESC' : 'records DESC,label') +
        ' LIMIT ? OFFSET ?',
    ).all(...params, Math.min(limit, 100), offset)
    const total = rows[0]?.total ?? offset
    return { items: rows.map(({ total, ...data }) => data), total, offset }
  }
  return {
    db,
    q,
    get,
    put,
    remove,
    rows,
    atomic,
    list,
    memory,
    todo,
    merge,
    unlink,
    ingest,
    timeline,
    overview,
  }
}
module.exports = {
  createStore,
  assert,
  id,
  categories,
  frequencies,
  text,
  timestamp,
  dayKey,
  localDay,
  nextRun,
  day,
  normalize,
  hash,
  strings,
  retry,
  failure,
}
