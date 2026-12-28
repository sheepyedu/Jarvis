'use strict'
const { day, dayKey, localDay, id } = require('./life-store.cjs')
const { redactPreview } = require('./notifications.cjs')
const spacing = 30 * 60000
const daytime = (at) => {
  const hour = new Date(at).getHours()
  return hour >= 8 && hour < 22
}
function isIdleStateLocked(state) {
  return state === 'locked'
}
function formatDue(due, at, english) {
  const d = new Date(due)
  const hh = String(d.getHours()).padStart(2, '0')
  const mm = String(d.getMinutes()).padStart(2, '0')
  const sameDay = dayKey(due) === dayKey(at)
  if (sameDay) return english ? `Due today at ${hh}:${mm}` : `今天 ${hh}:${mm} 截止`
  const m = d.getMonth() + 1
  const dayNum = d.getDate()
  return english ? `Due ${m}/${dayNum} ${hh}:${mm}` : `${m}月${dayNum}日 ${hh}:${mm} 截止`
}
function previousEvening(at) {
  // Subtract a local calendar day, not 24 hours across DST changes.
  const start = new Date(localDay(dayKey(at), -1))
  start.setHours(22, 0, 0, 0)
  return start.getTime()
}
function createNotices({
  db,
  now,
  prefs,
  notify,
  idleSeconds,
  idleState,
  isLocked,
  stopped,
  allowed,
  sandbox,
  pruneRevoked,
}) {
  let sending = false
  const check = () => db.get('config', 'dream-notice-check')
  function screenLocked() {
    try {
      if (typeof idleState === 'function') return isIdleStateLocked(idleState())
      const state = isLocked?.()
      if (typeof state === 'string') return isIdleStateLocked(state)
      // In RDP / virtual sessions Electron's powerMonitor returns 'unknown'.
      // Never treat 'unknown' as locked so 08:30 catch-up is not silently blocked.
      if (state === true && !sandbox && process.versions.electron) {
        try {
          const raw = require('electron').powerMonitor.getSystemIdleState(300)
          if (raw === 'unknown') return false
          return raw === 'locked'
        } catch {}
      }
      return Boolean(state)
    } catch {
      return false
    }
  }
  function record(reason, at) {
    const old = check()
    if (
      !old ||
      old.reason !== reason ||
      at < old.at ||
      at - old.at >= 3600000 ||
      reason === 'failed' ||
      reason === 'sent'
    )
      db.put('config', 'dream-notice-check', { reason, at })
  }
  function save(row, live = true) {
    const settings = prefs()
    return db.put('notice', row.id, {
      ...row,
      noticeVersion: settings.noticeVersion || 0,
      queued: live && settings.notifications !== false,
      read: false,
      notified: false,
    })
  }
  function statusNotice(text, title, type = 'suggestion', isPrivate = false, access, live = true) {
    const at = now()
    // Unlike macOS the Windows tool supplies a single suggestion string,
    // so the shared localized header is not a valid deduplication key.
    if (type === 'suggestion') {
      const recent = db.q("SELECT payload FROM objects WHERE kind='notice' AND stamp>=?")
      for (const { payload } of recent.iterate(at - 7 * day)) {
        const old = JSON.parse(payload)
        if (
          old.type === type &&
          old.access === access &&
          !!old.isPrivate === isPrivate &&
          Math.abs(at - old.at) < 7 * day &&
          old.text?.normalize('NFC') === text.normalize('NFC')
        )
          return
      }
    }
    return save({ id: id(), at, text, title, type, isPrivate, access }, live)
  }
  function activeTask(task) {
    if (!task || task.isPrivate || task.finished || task.proposal) return false
    if (!task.memoryId) return true
    const card = db.get('memory', task.memoryId)
    return !!card && !card.isPrivate && !card.frozen
  }
  function tasksFor(row, at) {
    return (row.tasks || [])
      .flatMap(({ task, due }) => {
        const item = db.get('todo', task)
        if (!activeTask(item) || item.due !== due || (due != null && due < at)) return []
        if (item.priority < 4 && (due == null || due - at > 7200000)) return []
        return [item]
      })
      .sort(
        (a, b) =>
          (a.due ?? Infinity) - (b.due ?? Infinity) || b.priority - a.priority || a.id.localeCompare(b.id),
      )
  }
  function messages() {
    const english = prefs().english,
      at = now()
    return db
      .rows('notice')
      .flatMap((row) => {
        if (row.type !== 'attention') return [row]
        const tasks = tasksFor(row, at)
        return tasks.length
          ? [
              {
                ...row,
                title: english ? 'To-dos to follow up' : '需要跟进的待办',
                text: tasks.map((t) => '• ' + t.text).join('\n'),
              },
            ]
          : []
      })
      .sort((a, b) => b.at - a.at)
  }
  function collectAttention(created = []) {
    const at = now(),
      added = new Set(created)
    const known = new Set(db.rows('notice').flatMap((r) => r.keys || [])),
      keys = [],
      tasks = []
    for (const task of db.rows('todo')) {
      if (!activeTask(task)) continue
      const important = task.priority >= 4
      const remaining = task.due != null ? task.due - at : null
      const identifiers = []
      if (important && added.has(task.id)) identifiers.push('created-' + task.id)
      if (remaining != null && remaining >= 0 && (remaining <= 7200000 || (important && remaining <= day)))
        identifiers.push((remaining <= 7200000 ? 'urgent' : 'soon') + '-' + task.id + '-' + task.due)
      const fresh = identifiers.filter((k) => !known.has(k))
      if (fresh.length) {
        keys.push(...fresh)
        tasks.push({ task: task.id, due: task.due })
      }
    }
    if (!tasks.length) return false
    save({ id: id(), at, type: 'attention', keys, tasks })
    return true
  }
  function active(at, s) {
    if (screenLocked()) return false
    const idle = idleSeconds()
    if (Number.isFinite(idle) && idle >= 0 && idle < 300 && !sandbox) return true
    pruneRevoked()
    return !!db
      .q(
        `SELECT 1 FROM timeline WHERE at>=? AND at<=?
      AND source IN (SELECT value FROM json_each(?))
      AND (source IN ('browser','usage') OR (mine=1 AND source IN ('jarvis','codex','claude','antigravity','orca','chat','chats'))) LIMIT 1`,
      )
      .get(at - 900000, at, JSON.stringify(s.sources))
  }
  function buildPreview(primary, attentionTasks, at, english, fallbackBody) {
    if (primary.type === 'attention') {
      const task = attentionTasks[0]
      if (!task) return { title: 'Jarvis · Dreaming', body: fallbackBody }
      const title = redactPreview(task.text, 54)
      if (!title) return { title: 'Jarvis · Dreaming', body: fallbackBody }
      const parts = [
        task.due != null
          ? formatDue(task.due, at, english)
          : english
            ? 'New priority to-do'
            : '新增重要待办',
      ]
      if (attentionTasks.length > 1)
        parts.push(
          english ? `${attentionTasks.length - 1} more to review` : `另有 ${attentionTasks.length - 1} 项需关注`,
        )
      return { title, body: parts.join(' · ') }
    }
    if (primary.type === 'complete') {
      const snippet = !primary.isPrivate ? redactPreview(primary.text || '', 120) : ''
      return {
        title: english ? 'First Dream complete' : '首次 Dreaming 已完成',
        body: snippet || fallbackBody,
      }
    }
    const snippet = !primary.isPrivate ? redactPreview(primary.text || '', 120) : ''
    return { title: 'Jarvis · Dreaming', body: snippet || fallbackBody }
  }
  function deliverOutage(outage, at, previous, sentCount) {
    if (sentCount >= 12) return record('limited', at)
    if (screenLocked()) return record('inactive', at)
    if (!daytime(at)) return record('quietHours', at)
    const noticeId = outage.id
    const prevOutage = db.get('config', 'dream-outage')
    db.atomic(() => {
      db.put('config', 'dream-notice-slot', { at, noticeId })
      db.put('config', 'dream-outage', { at, noticeId })
      db.remove('config', 'dream-outage-pending')
    })
    sending = true
    function confirm(ok) {
      sending = false
      if (stopped()) return
      if (ok !== false) return record('sent', at)
      db.atomic(() => {
        if (previous) db.put('config', 'dream-notice-slot', previous)
        else db.remove('config', 'dream-notice-slot')
        if (prevOutage) db.put('config', 'dream-outage', prevOutage)
        else db.remove('config', 'dream-outage')
        db.put('config', 'dream-outage-pending', outage)
        record('failed', now())
      })
    }
    let outcome
    try {
      outcome = notify({
        title: outage.title || 'Jarvis · Dreaming',
        body: outage.body,
        page: 'dream',
        initial: 'overview',
        kind: 'attention',
        noticeId,
      })
    } catch {
      outcome = false
    }
    if (outcome?.then)
      Promise.resolve(outcome)
        .then(confirm, () => confirm(false))
        .catch(() => {})
    else confirm(outcome)
  }
  function recordOutage({ title, body }) {
    const s = prefs(),
      at = now()
    if (stopped() || s.notifications === false) return false
    const lastAlert = db.get('config', 'dream-outage')?.at
    if (lastAlert != null && lastAlert <= at && at - lastAlert < spacing) {
      record('limited', at)
      return false
    }
    db.put('config', 'dream-outage-pending', {
      id: id(),
      at,
      title: title || 'Jarvis · Dreaming',
      body,
    })
    deliver()
    return true
  }
  function clearOutage() {
    db.remove('config', 'dream-outage-pending')
  }
  function deliver() {
    if (sending || stopped()) return
    const s = prefs(),
      at = now()
    if (!s.authorized || s.paused || s.notifications === false) return
    const lastCheck = check()
    if (lastCheck?.reason === 'failed' && at >= lastCheck.at && at - lastCheck.at < 60000) return
    const previous = db.get('config', 'dream-notice-slot')
    if (previous && at < previous.at) {
      // A future wall-clock timestamp must neither mute delivery for days
      // nor permit a burst of immediate repeats after each restart.
      db.put('config', 'dream-notice-slot', { ...previous, at })
      return record('limited', at)
    }
    let limited = previous && at - previous.at < spacing
    const today = dayKey(at),
      daylight = daytime(at),
      nightStart = previousEvening(at)
    let pending = []
    const sent = new Set()
    const lastOutage = db.get('config', 'dream-outage')
    if (lastOutage?.at && dayKey(lastOutage.at) === today) sent.add(lastOutage.noticeId || 'outage')
    // The receipt is shared by all cards included in one notification.
    // Acknowledging the delivery never marks the individual cards as read.
    const recent = db.q(
      "SELECT payload FROM objects WHERE kind='notice' AND stamp>=? ORDER BY stamp DESC,rowid DESC",
    )
    for (const { payload } of recent.iterate(nightStart)) {
      const row = JSON.parse(payload)
      if (row.notified) {
        if (dayKey(row.notified) === today) sent.add(row.deliveryId || row.id)
        if (row.notified <= at && at - row.notified < spacing) limited = true
        continue
      }
      if (
        s.auto === false ||
        row.read ||
        row.dismissedAt ||
        row.replay ||
        row.queued === false ||
        row.at < nightStart ||
        row.at > at ||
        (row.noticeVersion || 0) !== (s.noticeVersion || 0)
      )
        continue
      if (daytime(row.at) && (dayKey(row.at) !== today || (!row.queued && row.type !== 'complete'))) continue
      if (!daylight && (daytime(row.at) || at - row.at > 60000)) continue
      if (row.type === 'attention' && !tasksFor(row, at).length) continue
      if (row.access && !allowed({ ...row, isPrivate: false })) continue
      pending.push(row)
    }
    const pendingOutage = db.get('config', 'dream-outage-pending')
    const validOutage =
      pendingOutage && pendingOutage.at >= nightStart && pendingOutage.at <= at && !!s.retry
        ? pendingOutage
        : null
    if (!pending.length) {
      if (!validOutage) return
      if (limited) return record('limited', at)
      return deliverOutage(validOutage, at, previous, sent.size)
    }
    if (limited || sent.size >= 12) return record('limited', at)
    // A previous desktop submission may already have reached the phone
    // and inbox. Reuse its exact receipt before attempting a new batch.
    const retry = pending.find((row) => row.deliveryId)?.deliveryId
    if (retry) pending = pending.filter((row) => row.deliveryId === retry)
    if (screenLocked()) return record('inactive', at)
    // Daytime alerts (08:00-22:00) deliver even when idle for 5+ minutes
    // (matching macOS DreamNotifications); nighttime alerts require active work
    // and otherwise stay queued to catch up automatically after 08:00.
    if (!daylight && !active(at, s)) return record('quietHours', at)
    const primary =
      pending.find((row) => row.type === 'complete') ||
      pending.find((row) => row.type === 'attention') ||
      pending[0]
    const noticeId = primary.deliveryId || primary.id
    const attentionTasks = primary.type === 'attention' ? tasksFor(primary, at) : []
    const featuredTodo = attentionTasks[0]?.id
    const suggestion = primary.type === 'suggestion' ? primary.id : undefined
    const fallbackBody =
      primary.type === 'complete'
        ? s.english
          ? 'First Dream complete'
          : '首次 Dreaming 已完成'
        : primary.type === 'attention'
          ? s.english
            ? 'To-dos to follow up'
            : '需要跟进的待办'
          : s.english
            ? 'A suggestion from Jarvis'
            : 'Jarvis 有一条建议'
    const preview = () => buildPreview(primary, attentionTasks, at, !!s.english, fallbackBody)
    const shown = s.notificationDetails === true ? preview() : { title: 'Jarvis · Dreaming', body: fallbackBody }
    db.atomic(() => {
      db.put('config', 'dream-notice-slot', { at, noticeId })
      for (const row of pending) db.put('notice', row.id, { ...row, notified: at, deliveryId: noticeId })
    })
    sending = true
    function confirm(ok) {
      sending = false
      if (stopped()) return
      if (ok !== false) return record('sent', at)
      db.atomic(() => {
        if (previous) db.put('config', 'dream-notice-slot', previous)
        else db.remove('config', 'dream-notice-slot')
        for (const { id } of pending) {
          const row = db.get('notice', id)
          if (row?.deliveryId === noticeId && row.notified === at)
            db.put('notice', id, { ...row, notified: false })
        }
        record('failed', now())
      })
    }
    let outcome
    try {
      outcome = notify({
        title: shown.title,
        body: shown.body,
        page: 'dream',
        initial: 'messages',
        noticeId,
        ...(featuredTodo ? { featuredTodo } : {}),
        ...(suggestion ? { suggestion } : {}),
        preview,
      })
    } catch {
      outcome = false
    }
    if (outcome?.then)
      Promise.resolve(outcome)
        .then(confirm, () => confirm(false))
        .catch(() => {})
    else confirm(outcome)
  }
  return { collectAttention, messages, statusNotice, deliver, recordOutage, clearOutage, check }
}
module.exports = { createNotices, previousEvening, isIdleStateLocked }
