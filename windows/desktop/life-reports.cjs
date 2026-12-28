'use strict'
const editions = require('./life-sections.cjs')
const { assert } = require('./life-store.cjs')

function coverage(db, job) {
  const stats = db
    .q(
      'SELECT source,count(*) n FROM timeline JOIN run_index USING(id) WHERE job=? AND timeline.hash=run_index.hash GROUP BY source',
    )
    .all(job.id)
  return job.sources.map((source) => {
    const count = stats.find((row) => row.source === source)?.n || 0
    const cached = db.get('source', source)
    const status = cached?.unavailable ? 'unavailable' : count ? 'complete' : 'empty'
    return { source, count, status }
  })
}
function droppedSources(previous, rows) {
  if (!previous) return []
  const dropped = new Set()
  for (const now of rows) {
    const before = previous.coverage?.find((r) => r.source === now.source)
    if (before?.count > 0 && (now.count === 0 || now.status === 'unavailable')) dropped.add(now.source)
  }
  if (!rows.some((r) => r.count) && (!previous.coverage || previous.coverage.some((r) => r.count))) {
    for (const prior of previous.coverage || rows)
      if (prior.count || !previous.coverage) dropped.add(prior.source)
  }
  return [...dropped]
}
function holdIfDegraded(db, job, at) {
  const key = job.stage + ':' + job.scope.key
  const previous = db.get('report', key)
  const current = coverage(db, job)
  const lost = droppedSources(previous, current)
  if (!lost.length) return false
  db.put('report-hold', key, { key, sources: lost, at, previous: previous.version })
  return true
}
function saveReport(db, job, receipt, at, isPrivate) {
  const key = job.stage + ':' + job.scope.key
  const previous = db.get('report', key)
  const entry = {
    ...job.scope,
    id: key,
    isPrivate,
    body: receipt.body,
    summary: receipt.summary,
    updated: at,
    version: (previous?.version || 0) + 1,
    coverage: coverage(db, job),
    runId: job.id,
  }
  const table = 'edition:' + key
  // Preserve pre-archive versions on the first revision after an upgrade.
  if (previous && !db.get(table, String(previous.version))) db.put(table, String(previous.version), previous)
  editions.save(db, job, receipt, entry)
  db.put(table, String(entry.version), entry)
  db.put('report', key, entry)
  db.remove('report-hold', key)
  return entry
}
function readVersions(db, key) {
  const versions = db.rows('edition:' + key).sort((a, b) => b.version - a.version)
  if (!versions.length) {
    const old = db.get('report', key)
    if (old) versions.push(old)
  }
  return versions.map(({ version, updated, summary }) => ({
    version,
    updated,
    summary: summary.slice(0, 180),
  }))
}
function compareReports(db, key, left, right) {
  function read(version) {
    assert(Number.isInteger(version) && version > 0, 'invalid_version')
    const latest = db.get('report', key)
    const row = latest?.version === version ? latest : db.get('edition:' + key, String(version))
    assert(row, 'version_missing')
    return row
  }
  const a = read(left),
    b = read(right)
  // Linear line multisets avoid quadratic diff costs on large reports.
  function lines(body) {
    return body.split(/\r?\n/).filter((line) => line.trim())
  }
  function unmatched(values, reference) {
    const remaining = new Map()
    for (const x of reference) remaining.set(x, (remaining.get(x) || 0) + 1)
    return values.filter((x) => {
      const n = remaining.get(x) || 0
      if (!n) return true
      remaining.set(x, n - 1)
      return false
    })
  }
  const from = lines(a.body),
    to = lines(b.body)
  return { left: a, right: b, removed: unmatched(from, to), added: unmatched(to, from) }
}
function stripMarkdownPreview(body, maxLen = 360) {
  if (!body || typeof body !== 'string') return ''
  const cleaned = body
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/^#{1,6}\s+/gm, '')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/[*_`~]+/g, '')
    .replace(/^\s*[-*+]\s+/gm, '· ')
    .replace(/\r?\n{2,}/g, '\n')
    .trim()
  return cleaned.length > maxLen ? cleaned.slice(0, maxLen).trimEnd() + '…' : cleaned
}
function latestDailyPreview(db, day) {
  if (!day || typeof day !== 'string') return null
  const report = db.get('report', 'daily:' + day)
  if (!report) return null
  return {
    id: report.id,
    day,
    updated: report.updated,
    version: report.version,
    isPrivate: !!report.isPrivate,
    excerpt: stripMarkdownPreview(report.body || report.summary || ''),
    summary: String(report.summary || '').slice(0, 240),
  }
}
module.exports = {
  coverage,
  droppedSources,
  holdIfDegraded,
  saveReport,
  readVersions,
  compareReports,
  stripMarkdownPreview,
  latestDailyPreview,
}
