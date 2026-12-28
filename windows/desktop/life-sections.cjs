'use strict'
// Section provenance is local-only. A public review or mobile snapshot
// contains the composed text, never the dependency ledger.
const { assert, hash, text, strings } = require('./life-store.cjs')
const keyOf = (job) => job.stage + ':' + job.scope.key
const noteDigest = (db, job) => hash(db.get('note', job.scope.key)?.body || '')
const selection = (job) =>
  hash(JSON.stringify([job.sources.slice().sort(), job.visibility ?? null, job.since, job.scope.end]))
function capture(db, job) {
  const previous = db.get('report', keyOf(job))
  return { version: previous?.version || 0, note: noteDigest(db, job), selection: selection(job) }
}
function verify(db, job) {
  if (!job.report || !job.baseline) return
  const { version, note, selection: chosen } = capture(db, job)
  assert(
    version === job.baseline.version && note === job.baseline.note && chosen === job.baseline.selection,
    'write_conflict',
  )
}
function refsFor(db, job, ids) {
  const refs = strings(ids)
  const verified = db
    .q(
      'SELECT t.id,t.source,t.hash FROM run_index AS r JOIN timeline AS t ON t.id=r.id AND t.hash=r.hash WHERE r.job=? AND t.id IN (SELECT value FROM json_each(?)) ORDER BY t.id',
    )
    .all(job.id, JSON.stringify(refs))
  assert(refs.length && refs.length === verified.length, 'unverified_source')
  return verified
}
function reusable(db, job, section) {
  const matched = db
    .q(
      "SELECT count(*) AS n FROM json_each(?) f CROSS JOIN run_index r ON r.id=json_extract(f.value,'$.id') AND r.hash=json_extract(f.value,'$.hash') JOIN timeline t ON t.id=r.id AND t.hash=r.hash WHERE r.job=?",
    )
    .get(JSON.stringify(section.inputs), job.id)
  return (
    matched.n === section.inputs.length &&
    matched.n > 0 &&
    !section.sources.some((s) => db.get('source', s)?.unavailable)
  )
}
// Reports can also use context from the library. Bind those observations
// to the receipt and any reused parts, not just the timeline citations.
function current(db, refs) {
  if (!refs) return false
  const get = db.q('SELECT payload FROM objects WHERE kind=? AND id=?')
  return refs.every(([kind, id, digest]) => {
    const row = get.get(kind, id)
    return row && hash(row.payload) === digest
  })
}
function previousParts(db, job) {
  if (!job.baseline?.version) return null
  verify(db, job)
  const k = keyOf(job)
  const v = db.get('report-parts', k)
  if (
    !v ||
    v.version !== job.baseline.version ||
    v.selection !== job.baseline.selection ||
    v.note !== job.baseline.note ||
    !current(db, v.library)
  )
    return null
  return v
}
function info(db, job) {
  const v = previousParts(db, job)
  if (!v) return null
  return {
    version: v.version,
    total: v.parts.length,
    verified: v.parts.filter((s) => reusable(db, job, s)).length,
  }
}
function create(db, job, stats, checkEvidence) {
  const read = new Set()
  const fingerprints = new Map()
  function inspect(kind, rows) {
    for (const row of rows) {
      const name = kind + ':' + row.id
      const raw = db.q('SELECT payload FROM objects WHERE kind=? AND id=?').get(kind, row.id)
      assert(raw, 'write_conflict')
      const digest = hash(raw.payload)
      const old = fingerprints.get(name)
      assert(!old || old[2] === digest, 'write_conflict')
      fingerprints.set(name, [kind, row.id, digest])
    }
  }
  function library() {
    const refs = [...fingerprints.values()]
    assert(current(db, refs), 'write_conflict')
    return refs
  }
  const get = (args) => {
    const start = args.offset ?? 0
    assert(Number.isSafeInteger(start) && start >= 0, 'invalid_page')
    const previous = previousParts(db, job)
    if (!previous) return { version: job.baseline?.version || 0, total: 0, items: [], next: null }
    const total = previous.parts.length
    const items = []
    let bytes = 0
    for (let index = start; index < total; index++) {
      const part = previous.parts[index]
      // Stale content is not returned, including the old heading or IDs.
      const item = reusable(db, job, part)
        ? {
            index,
            heading: part.heading,
            body: part.body,
            sources: part.sources,
            refs: part.inputs.slice(0, 32).map((i) => i.id),
            referenceCount: part.inputs.length,
            verified: true,
          }
        : { index, verified: false }
      const n = Buffer.byteLength(JSON.stringify(item))
      if (items.length && bytes + n > 62000) break
      bytes += n
      if (item.verified) {
        read.add(index)
        for (const r of previous.library) {
          const k = r[0] + ':' + r[1]
          assert(!fingerprints.has(k) || fingerprints.get(k)[2] === r[2], 'write_conflict')
          fingerprints.set(k, r)
        }
        if (previous.isPrivate) stats.isPrivate = true
      }
      items.push(item)
    }
    const next = start + items.length
    return { version: previous.version, total, items, next: next < total ? next : null }
  }
  function assemble(input) {
    verify(db, job)
    if (input.sections === undefined)
      return { library: library(), body: text(input.body ?? '', true, 100000) }
    assert(!input.body && Array.isArray(input.sections) && input.sections.length, 'invalid_sections')
    const previous = previousParts(db, job)
    const used = new Set()
    let length = 0
    const parts = input.sections.map((s) => {
      assert(s && typeof s === 'object' && !Array.isArray(s), 'invalid_section')
      let section
      if (Object.hasOwn(s, 'keep')) {
        assert(
          Object.keys(s).length === 1 &&
            Number.isSafeInteger(s.keep) &&
            read.has(s.keep) &&
            !used.has(s.keep),
          'read_section_first',
        )
        const original = previous?.parts[s.keep]
        assert(original && reusable(db, job, original), 'unverified_source')
        used.add(s.keep)
        section = { ...original, reusedFrom: previous.version }
      } else {
        assert(
          Object.keys(s).every((k) => ['heading', 'body', 'refs'].includes(k)),
          'invalid_section',
        )
        const heading = text(s.heading, true, 250)
        const body = text(s.body, true, 8000)
        assert(!/[\r\n]/.test(heading), 'invalid_section')
        if (checkEvidence(s.refs)) stats.isPrivate = true
        const inputs = refsFor(db, job, s.refs)
        section = { heading, body, inputs, sources: [...new Set(inputs.map((i) => i.source))] }
      }
      length += section.heading.length + section.body.length + 6
      assert(length <= 100002, 'invalid_text')
      return section
    })
    return {
      library: library(),
      parts,
      body: parts.map((s) => '## ' + s.heading + '\n' + s.body).join('\n\n'),
    }
  }
  return { get, assemble, inspect }
}
function save(db, job, receipt, entry) {
  db.put('report-context', entry.id, { version: entry.version, library: receipt.library || [] })
  if (!receipt.parts) {
    db.remove('report-parts', entry.id)
    return
  }
  db.put('report-parts', entry.id, {
    ...job.baseline,
    version: entry.version,
    library: receipt.library,
    parts: receipt.parts,
    isPrivate: entry.isPrivate,
  })
}
function shareable(db, entry) {
  const stored = db.get('report-context', entry.id)
  return stored?.version === entry.version && current(db, stored.library)
}
module.exports = { capture, verify, info, create, save, current, shareable }
