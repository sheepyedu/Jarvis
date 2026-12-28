'use strict'
// Match DreamSchedulerPolicy: keep a fresh two-day window after a long sleep.
// Bulk backfills run by local civil day and never advance the live cursor.
const { day, dayKey, localDay } = require('./life-store.cjs')
const lateThreshold = 100
function evening(at, hour = 22) {
  const d = new Date(at)
  // A midnight or morning publication must still leave a daytime slot.
  const minutes = d.getHours() * 60 + d.getMinutes()
  const until = (hour * 60 - minutes + 1440) % 1440
  return until <= 30 || minutes >= 21 * 60 + 30
}
function backgroundCandidate(s, now, idleSeconds) {
  const items = s.backlog || [],
    recent = (s.backgroundRuns || []).filter((t) => t <= now && t > now - day)
  if (!items.length || recent.length >= 4 || recent.some((t) => now - t < 3 * 3600000)) return
  if (
    evening(now, s.reportHour) ||
    evening(now + 300000, s.reportHour) ||
    s.next <= now + Math.min(300000, s.interval * 15000)
  )
    return
  return items.find((item) => idleSeconds >= 300 || now - item.arrived >= day)
}
function partition(db, job, s, save) {
  const floor = job.until - 2 * day
  if (job.since <= floor) {
    const ignored = db
      .q('SELECT count(*) n FROM timeline JOIN run_index USING(id) WHERE job=? AND at<?')
      .get(job.id, floor)
    if (ignored.n) {
      // Historical context remains addressable via context_search. Do not pay
      // for a forced replay of every missed interval when resuming after days.
      db.q('UPDATE timeline SET seen=hash WHERE at<? AND id IN (SELECT id FROM run_index WHERE job=?)').run(
        floor,
        job.id,
      )
      db.q('DELETE FROM run_index WHERE job=? AND id IN (SELECT id FROM timeline WHERE at<?)').run(
        job.id,
        floor,
      )
      job.retained = ignored.n
      job.count -= ignored.n
    }
    return
  }
  const today = localDay(dayKey(job.until))
  const past = db
    .q(
      "SELECT date(at/1000,'unixepoch','localtime') d,count(*) n,min(at) oldest FROM timeline JOIN run_index USING(id) WHERE job=? AND at<? GROUP BY d ORDER BY d",
    )
    .all(job.id, Math.min(today, job.since))
  if (!past.length) return
  const bulk = past.reduce((n, d) => n + d.n, 0) > lateThreshold
  const backlog = [...(s.backlog || [])]
  for (const { d, n, oldest } of past) {
    const item = backlog.find((i) => i.key === d)
    if (item || bulk || oldest < floor || evening(job.until, s.reportHour)) {
      if (item) item.count = n
      else backlog.push({ key: d, arrived: job.until, count: n })
      const removed = db
        .q('DELETE FROM run_index WHERE job=? AND id IN (SELECT id FROM timeline WHERE at>=? AND at<?)')
        .run(job.id, localDay(d), localDay(d, 1))
      job.count -= removed.changes
    }
  }
  if (backlog.length) save({ backlog })
}
function removeBackground(s, key, now) {
  return {
    backlog: (s.backlog || []).filter((i) => i.key !== key),
    backgroundRuns: [...(s.backgroundRuns || []).filter((t) => t > now - day), now],
  }
}
module.exports = { partition, removeBackground, backgroundCandidate, evening }
