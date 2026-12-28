'use strict'
// Journal only stable IDs and version receipts. Never copy message text into
// the retry ledger. Memory contents live once in their ordinary user cards.
const { assert, text, id, hash, strings, normalize, day } = require('./life-store.cjs')
function savedRows(db, job) {
  return db
    .rows('batch:' + job.id)
    .reverse()
    .flatMap((b) => b.items)
}
function progress(db, job) {
  const batches = db.rows('batch:' + job.id)
  const checkpoint = db.get('checkpoint', job.id)
  return {
    saved: batches.reduce((n, p) => n + p.items.length, 0),
    batches: batches.length,
    decisions: db.q('SELECT count(*) n FROM objects WHERE kind=?').get('decision:' + job.id).n,
    read: db.q('SELECT count(*) n FROM run_read WHERE job=?').get(job.id).n,
    next: checkpoint?.next,
    topics: checkpoint?.topics || [],
    lastSaved: batches[0]?.at,
  }
}
function forget(db, job) {
  db.q('DELETE FROM objects WHERE kind IN (?,?,?,?)').run(
    'draft:' + job.id,
    'decision:' + job.id,
    'receipt:' + job.id,
    'batch:' + job.id,
  )
  db.remove('checkpoint', job.id)
}
function firstPlan(db, job) {
  const clusters = db
    .q(
      "SELECT strftime('%Y-%m',at/1000,'unixepoch','localtime') month,count(*) records,sum(at>=?) recent FROM timeline JOIN run_index USING(id) WHERE job=? GROUP BY month ORDER BY records DESC LIMIT 12",
    )
    .all(job.until - 30 * day, job.id)
  const sourceCoverage = db
    .q(
      'SELECT source,count(*) records,count(rr.id) inspected,max(t.at) latest FROM run_index ri JOIN timeline t ON t.id=ri.id AND t.hash=ri.hash LEFT JOIN run_read rr ON rr.id=ri.id AND rr.job=ri.job WHERE ri.job=? GROUP BY source ORDER BY records DESC LIMIT 100',
    )
    .all(job.id)
  return {
    recentFrom: new Date(job.until - 30 * day).toISOString(),
    activeMonths: clusters,
    sourceCoverage,
    checkpoint: progress(db, job),
    questions: db
      .rows('batch:' + job.id, 5)
      .map((b) => b.next)
      .filter(Boolean),
  }
}
function stageTools(db, job, { valid, protect, checkEvidence, rejected, change, now }) {
  const batchKey = 'batch:' + job.id
  function checkpoint(input) {
    const next = text(input.next, true, 1400)
    const topics = strings(input.topics ?? []).map((x) => text(x, true, 120))
    assert(topics.length <= 40, 'too_many_topics')
    protect({ next, topics })
    db.put('checkpoint', job.id, { next, topics, phase: job.phase, at: now() })
    return { saved: true }
  }
  function save(input) {
    assert(input.items.length > 0, 'empty_batch')
    const next = text(input.next ?? '', false, 1400)
    protect(next)
    const values = input.items.map((row, index) => {
      try {
        valid('memory_create', row)
        protect(row)
        const refs = strings(row.evidence)
        const restricted = checkEvidence(refs)
        const title = text(row.title, true, 500)
        text(row.body, true, 128000)
        const key = normalize(row.category === 'people' ? title.split(/[|｜（(【]/)[0] : title)
        const token = hash(JSON.stringify([row.category, key, [...refs].sort()]))
        const at = db.q('SELECT at FROM timeline WHERE id=?').get(refs[0]).at
        return {
          index,
          key,
          token,
          payload: { ...row, evidence: refs, occurred: at, ...(restricted ? { isPrivate: true } : {}) },
        }
      } catch (err) {
        if (!err.code || err.code.startsWith('ERR_')) throw err
        return { index, status: 'fix', error: rejected(err) }
      }
    })
    const result = db.atomic(() => {
      const ledger = new Map(savedRows(db, job).map((r) => [r.token, r]))
      const titles = new Map()
      function register(card) {
        for (const label of [card.title, ...(card.formerNames || [])]) {
          const k = card.category + '|' + normalize(label)
          if (!titles.has(k)) titles.set(k, new Set())
          titles.get(k).add(card.id)
        }
      }
      for (const card of db.rows('memory')) register(card)
      const batch = { id: id(), at: now(), phase: job.phase, items: [], next }
      const results = values.map((value) => {
        if (value.status) return value
        const { token, payload, index, key } = value
        const known = ledger.get(token)
        if (known)
          return {
            index,
            status: db.get('memory', known.id) ? 'already_saved' : 'removed_by_user',
            id: known.id,
          }
        const matches = titles.get(payload.category + '|' + key)
        if (matches) return { index, status: 'title_exists', ids: [...matches] }
        let card
        // Each validation problem is local to its row. Storage failures and
        // revision conflicts abort the enclosing batch including its receipt.
        db.db.exec('SAVEPOINT first_row')
        try {
          card = db.memory(payload, 'dream')
          db.db.exec('RELEASE first_row')
        } catch (err) {
          db.db.exec('ROLLBACK TO first_row; RELEASE first_row')
          if (!err.code || !/^invalid_|^missing_text$/.test(err.code)) throw err
          return { index, status: 'fix', error: rejected(err) }
        }
        const entry = { token, id: card.id, version: card.version, refs: payload.evidence }
        ledger.set(token, entry)
        register(card)
        batch.items.push(entry)
        return { index, status: 'saved', id: card.id }
      })
      if (batch.items.length) {
        db.put(batchKey, batch.id, batch)
        if (next) checkpoint({ next, topics: db.get('checkpoint', job.id)?.topics || [] })
      }
      return { saved: batch.items.length, results }
    })
    if (result.saved) change('dream.batch', job.id)
    return result
  }
  function page({ view = 'saved', offset = 0, limit = 24 }) {
    assert(offset >= 0 && limit > 0, 'invalid_page')
    const entries = view === 'batches' ? db.rows(batchKey).reverse() : savedRows(db, job)
    const items = entries.slice(offset, offset + Math.min(limit, 30)).map((row) => {
      if (view === 'batches')
        return { id: row.id, at: row.at, phase: row.phase, saved: row.items.length, next: row.next }
      const card = db.get('memory', row.id)
      if (!card) return { id: row.id, status: 'removed' }
      return {
        id: row.id,
        title: card.title,
        body: card.body.slice(0, 600),
        category: card.category,
        protected: card.version !== row.version || !card.dreamManaged || card.pinned || card.frozen,
        isPrivate: card.isPrivate || card.frozen,
        refs: row.refs.slice(0, 10),
      }
    })
    return {
      items,
      total: entries.length,
      offset,
      next: offset + items.length < entries.length ? offset + items.length : null,
    }
  }
  return { page, checkpoint, save }
}
module.exports = { savedRows, firstPlan, progress, forget, stageTools }
