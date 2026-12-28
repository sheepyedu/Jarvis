'use strict'
const { assert, dayKey, localDay, id } = require('./life-store.cjs')

// Persist intent before the first async connector read. A report cannot
// silently turn into an increment after a reboot or crossing midnight.
function intent(s, input, job, at) {
  const pending = s.pending
  if (input.report) {
    assert(s.cursor !== null, 'first_dream_required')
    assert(['daily', 'weekly', 'monthly'].includes(input.kind), 'invalid_stage')
    const day = input.day ?? dayKey(at)
    assert(localDay(day) <= at, 'invalid_day')
    if (pending)
      assert(
        pending.request.report && pending.request.kind === input.kind && pending.request.day === day,
        'resume_required',
      )
  }
  if (pending) return pending
  let request = {}
  if (job?.report) request = { report: true, kind: job.stage, day: job.scope.key }
  else if (input.report) request = { report: true, kind: input.kind, day: input.day ?? dayKey(at) }
  else if (job?.background || input.background) {
    const key = job?.background || input.background
    localDay(key)
    assert(
      s.backlog?.some((i) => i.key === key),
      'invalid_day',
    )
    request = { background: key }
  } else assert(!input.kind || input.kind === 'increment', 'invalid_stage')
  return { id: job?.id || id(), request, started: at, failures: 0 }
}
function usage(usage) {
  if (!usage) return null
  const result = {}
  for (const k of [
    'input_tokens',
    'output_tokens',
    'cached_input_tokens',
    'reasoning_output_tokens',
    'total_tokens',
  ]) {
    const value = usage[k] ?? usage[k.replace(/_([a-z])/g, (_, c) => c.toUpperCase())]
    if (Number.isSafeInteger(value) && value >= 0) result[k] = value
  }
  return Object.keys(result).length ? result : null
}
function size(db) {
  const out = { memory: 0, todo: 0 }
  for (const r of db
    .q("SELECT kind, count(*) AS n FROM objects WHERE kind IN ('memory','todo') GROUP BY kind")
    .all())
    out[r.kind] = r.n
  return out
}
function page(db, p) {
  const kind = p.failed === true ? 'attempt' : 'run'
  const limit = p.limit ?? 20,
    offset = p.offset ?? 0
  assert(
    Number.isSafeInteger(limit) && limit > 0 && limit <= 50 && Number.isSafeInteger(offset) && offset >= 0,
    'invalid_page',
  )
  const total = db.q('SELECT count(*) n FROM objects WHERE kind=?').get(kind).n
  // Read only one page of metadata. Full card IDs, event refs and tool
  // sequences remain in the local database until the user expands a run.
  const start = offset < total ? offset : total ? Math.floor((total - 1) / limit) * limit : 0
  const items = db.rows(kind, limit, start).map((r) => {
    if (kind === 'attempt') return r
    const { id, stage, at, count, summary, exploration, resumed, isPrivate } = r
    return {
      id,
      stage,
      at,
      count,
      summary,
      exploration,
      resumed,
      isPrivate,
      added: r.created.length,
      changed: r.updated.length,
      omitted: r.skipped.length,
    }
  })
  return { total, items, offset: start, next: start + items.length < total ? start + items.length : null }
}
function detail(db, p) {
  assert(typeof p.id === 'string', 'invalid_input')
  const run = db.get('run', p.id)
  assert(run, 'run_missing')
  return {
    since: run.since,
    until: run.until,
    before: run.before,
    after: run.after,
    sources: run.coverage || run.sources?.map((source) => ({ source })) || [],
    trace: run.trace.map((phase) => ({ ...phase, usage: usage(phase.usage) })),
    late: run.late,
    retained: run.retained,
    report: run.report,
    sections: run.sections,
    version: run.version,
    resumed: run.resumed,
  }
}
module.exports = { intent, size, usage, page, detail }
