'use strict'
const path = require('node:path')
const os = require('node:os')
const { randomUUID } = require('node:crypto')
const { hash, object, isUUID, assert } = require('./phone-crypto.cjs')
const { safeCwd, checkAccess, isUnsafeWindowsPath } = require('./agents-platform.cjs')
const { canonicalHost } = require('./agents-remote.cjs')
const { providerFailure } = require('./agents-forms.cjs')
const { dayKey } = require('./life-store.cjs')
const wire = { read: 'readOnly', workspace: 'workspaceWrite', full: 'fullAccess' }
const levels = Object.keys(wire)
const access = (x) => levels.find((k) => k === x || wire[k] === x)
const allowed = (device, level) =>
  levels.includes(level) && levels.indexOf(level) <= levels.indexOf(device.access)
const iso = (t) => (t == null ? null : new Date(t).toISOString())
const size = (v) => Buffer.byteLength(JSON.stringify(v))
const gateId = (id, turn, item) => hash(JSON.stringify([id, turn.id, turn.question.requestId, item.id]))
const APPROVAL_ACCEPT = new Set(['approved', 'approve', 'allow', '允许一次', '允许'])
const APPROVAL_DECLINE = new Set(['denied', 'deny', 'decline', '拒绝', '取消'])
function resolveApprovalChoice(choice) {
  const lower = choice.toLowerCase()
  if (APPROVAL_ACCEPT.has(choice) || APPROVAL_ACCEPT.has(lower)) return true
  if (APPROVAL_DECLINE.has(choice) || APPROVAL_DECLINE.has(lower)) return false
  return null
}
const controls = new Set(['chat.stop', 'chat.steer', 'work.stop', 'work.steer'])
const controlIds = [
  'run_id',
  'turn_id',
  'expected_run_id',
  'expected_turn_id',
  'runId',
  'turnId',
  'expectedRunId',
  'expectedTurnId',
]
function delayedControl(request, observed, turn) {
  const ids = [request, request.body].flatMap((p) => controlIds.map((k) => p[k])).filter((v) => v != null)
  if (ids.length) {
    assert(
      ids.every((id) => typeof id === 'string' && id.toLowerCase() === turn.id.toLowerCase()),
      'invalid_revision',
    )
  }
  if (observed !== turn.id) return true
  // Existing iOS sends the original outbox time (ms), even on reconnect.
  // Confirmation refreshes it. A long-running task may still be the target:
  // compare with its own start, never with the age of the request alone.
  const times = [request.ts, request.body.queued_at_ms].filter((ts) => ts != null)
  assert(times.every(Number.isSafeInteger))
  return !ids.length && Number.isFinite(turn.at) && times.some((ts) => ts < turn.at)
}
const failureLabels = {
  quota_exhausted: '额度已用尽 / Quota exhausted',
  provider_offline: '连接中断 / Connection lost',
  provider_busy: '服务繁忙 / Service busy',
  authorization: '需要重新登录 / Sign-in required',
  cli_unavailable: '客户端不可用 / Client unavailable',
  cancelled: '已停止 / Stopped',
  interrupted: '回复未完成 / Incomplete reply',
}
function outcome(row) {
  if (!row?.error || row.running || row.role === 'user') return {}
  // Historical rows contain free-form diagnostics. Only a closed set of
  // codes and our own localized text may leave the desktop.
  const reason = String(row.error).slice(0, 2048)
  const cause = /已停止|已取消/.test(reason) ? 'cancelled' : providerFailure(reason).code
  const code = Object.hasOwn(failureLabels, cause) ? cause : 'interrupted'
  return { failed: true, interrupted: true, failure: { code } }
}
function displayText(row, status) {
  const content = row?.content || ''
  // Older Work lines only render text. Keep partial output but label it
  // before applying preview or byte limits, including an empty failed turn.
  if (!status.failed) return content
  return '[' + failureLabels[status.failure.code] + ']' + (content ? '\n' + content : '')
}
// The wire limit is on JSON bytes, including escaping. Keep UTF-16 pairs
// together so the resulting JSON is also decodable by Foundation.
function prefix(text, budget) {
  if (size(text) <= budget) return text
  let low = 0,
    high = Math.min(text.length, budget)
  while (low < high) {
    const mid = Math.ceil((low + high) / 2)
    if (size(text.slice(0, mid)) <= budget) low = mid
    else high = mid - 1
  }
  if (low && /[\uD800-\uDBFF]/.test(text[low - 1])) low--
  return text.slice(0, low)
}
function intent(request) {
  // Swift dictionaries can be encoded in a different order on each retry.
  // A confirmation or new transport timestamp does not change the payload.
  const { confirmed, queued_at_ms, op_id, base_rev, ...fields } = request.body
  const value = [request.op, request.base_rev ?? base_rev ?? null, fields]
  if (controls.has(request.op)) {
    const targets = controlIds.filter((key) => request[key] != null)
    if (targets.length) value.push(targets.map((key) => [key, request[key]]))
  }
  return hash(
    JSON.stringify(value, (_, v) =>
      object(v)
        ? Object.fromEntries(
            Object.keys(v)
              .sort()
              .map((key) => [key, v[key]]),
          )
        : v,
    ),
  )
}
const uuid = (v) => {
  assert(isUUID(v))
  return v.toLowerCase()
}
function clean(v, limit = 32000) {
  assert(typeof v === 'string' && v.trim() && !v.includes('\0') && Buffer.byteLength(v) <= limit)
  return v.trim()
}
function timestamp(v) {
  if (v == null) return null
  const n = typeof v === 'number' ? (v < 1e11 ? v * 1000 : v) : Date.parse(v)
  assert(Number.isFinite(n) && n > 0 && n < 253402300800000)
  return n
}
function paged(sections, body, budget = 345000) {
  let index = 0,
    bytes = 0,
    more = false
  const offset = body.offset ?? 0,
    reply = {}
  assert(Number.isSafeInteger(offset) && offset >= 0)
  for (const key of Object.keys(sections).sort()) {
    const page = []
    for (const item of sections[key]) {
      if (index < offset) {
        index++
        continue
      }
      const n = size(item) + 1
      if (more || bytes + n > budget) {
        assert(bytes > 0, 'oversized')
        more = true
        break
      }
      page.push(item)
      bytes += n
      index++
    }
    reply[key] = page
  }
  if (more) reply.next_offset = index
  return reply
}
function todoFields(row) {
  const p = row.proposal
  return {
    text: row.text,
    due: iso(row.due),
    created: iso(row.created),
    priority: row.priority >= 4,
    finished: iso(row.finished),
    proposed_completion: p
      ? {
          reason: String(p.reason || ''),
          at: iso(p.at || row.updated),
          signature: String(p.signature || row.version),
          sources: [],
        }
      : null,
  }
}
function memoryFields(row) {
  return {
    title: row.title,
    body: row.body,
    category: row.category,
    updated: iso(row.updated),
    is_private: false,
    source: row.source,
    pinned: !!row.pinned,
    frozen: !!row.frozen,
    fields: row.fields,
    state: row.state,
    ...(row.peopleGroup ? { people_group: row.peopleGroup } : {}),
  }
}
function fitMemory(record) {
  if (size(record) < 240000) return
  // The iOS snapshot protocol pages by row. Protect the desktop original
  // from edits made against any field that only fit as a preview.
  const truncated = ['body']
  if (size(record.fields) > 110000) {
    record.fields = {}
    truncated.push('fields')
  }
  const budget = 235000 - size({ ...record, body: '' })
  record.body = prefix(record.body, budget) + '\n…（请在电脑查看完整记忆 / Open on desktop for full details）'
  record.truncated_fields = truncated
}
function patchFor(kind, body) {
  const allowed =
    kind === 'todo'
      ? ['text', 'due', 'priority', 'finished']
      : ['title', 'body', 'category', 'state', 'fields', 'is_private', 'people_group', 'pinned']
  const patch = body.patch ?? Object.fromEntries(Object.entries(body).filter(([k]) => allowed.includes(k)))
  assert(object(patch) && Object.keys(patch).length && Object.keys(patch).every((k) => allowed.includes(k)))
  return patch
}
function toDesktop(patch, old) {
  const v = { ...patch }
  if ('text' in v) {
    v.text = clean(v.text, 6400)
    assert(v.text.length <= 2048, 'oversized')
  }
  if ('priority' in v) {
    assert(typeof v.priority === 'boolean')
    v.priority = v.priority ? 4 : 2
  }
  if ('due' in v) v.due = timestamp(v.due)
  if ('finished' in v)
    v.finished =
      typeof v.finished === 'boolean'
        ? v.finished
          ? old?.finished || Date.now()
          : null
        : timestamp(v.finished)
  if ('is_private' in v) {
    assert(v.is_private === false, 'private_locked')
    delete v.is_private
  }
  if ('people_group' in v) {
    v.peopleGroup = v.people_group
    delete v.people_group
  }
  if ('title' in v) {
    v.title = clean(v.title, 2048)
    assert(v.title.length <= 500, 'oversized')
  }
  if ('pinned' in v) assert(typeof v.pinned === 'boolean')
  if ('fields' in v)
    assert(
      object(v.fields) &&
        Object.keys(v.fields).every((name) => !['__proto__', 'constructor', 'prototype'].includes(name)),
    )
  return v
}
const mutations = new Set([
  'todo.create',
  'todo.update',
  'todo.delete',
  'todo.resolve_proposal',
  'memory.create',
  'memory.update',
  'memory.organize',
  'chat.send',
  'chat.steer',
  'work.launch',
  'work.steer',
  'work.answer_gate',
  'dream.action',
  'dream.trigger',
  'push.test',
  'voice.start',
])
function createSync({
  chats,
  store,
  life,
  root,
  sandbox,
  emit,
  broadcast,
  push,
  voiceEnabled,
  voiceStart,
  deviceFor,
}) {
  let syncCursor = store.get('mobile.cursor', 0),
    revisions = store.get('mobile.revisions', {}),
    events = [],
    eventBytes = 0
  const receipts = new Map(store.get('mobile.receipts', [])),
    previous = new Map(),
    streams = new Map(),
    partialAnswers = new Map()
  let last = { memory: [], todo: [], chats: [], work: [] },
    started = false,
    dirty = true,
    scheduled,
    disposed = false
  let opQueue = Promise.resolve()
  let dreamDirty = true,
    reviewDirty = true
  const metadata = new Map()
  // Keep the identity file and SSH account out of the wire format. Bind
  // aliases to this installation and the full saved login, key and folder.
  let profileNamespace
  function profileId(host) {
    let key
    try {
      key = canonicalHost(host)
    } catch {
      // A malformed historical profile must not block unrelated sync pages.
      return null
    }
    if (!profileNamespace) {
      profileNamespace = store.get('mobile.profileNamespace')
      if (!profileNamespace) {
        const value = randomUUID()
        store.put('mobile.profileNamespace', value)
        profileNamespace = value
      }
    }
    return 'ssh:' + hash(profileNamespace, key)
  }
  // iOS passes next_offset back unchanged and requires it to increase. Keep
  // continuations scoped to the live peer and query. Only retain IDs already
  // delivered, never cards or chat contents that may have become private.
  const continuations = new WeakMap()
  let pageToken = Date.now()
  function mobilePage(peer, op, sections, body, budget) {
    const offset = body.offset ?? 0
    assert(Number.isSafeInteger(offset) && offset >= 0)
    const key = hash(JSON.stringify([op, body.category, body.query, body.include_frozen]))
    let pages = continuations.get(peer)
    const prior = pages?.get(offset)
    if (prior) {
      assert(prior.key === key, 'invalid_revision')
      const seen = new Set()
      for (let page = prior; page; page = page.previous) for (const id of page.ids) seen.add(id)
      for (const name of Object.keys(sections))
        sections[name] = sections[name].filter((row) => !seen.has(name + '/' + row.id))
    } else {
      // Preserve ordinary row offsets for older callers. An expired token
      // must never turn into an apparently complete empty page.
      assert(offset < 2 ** 32, 'invalid_revision')
      if (offset) return paged(sections, body, budget)
    }
    const result = paged(sections, {}, budget)
    if (result.next_offset) {
      const ids = []
      for (const name of Object.keys(sections)) for (const row of result[name]) ids.push(name + '/' + row.id)
      if (!pages) {
        pages = new Map()
        continuations.set(peer, pages)
      }
      result.next_offset = ++pageToken
      pages.set(pageToken, { key, ids, previous: prior })
      while (pages.size > 8) pages.delete(pages.keys().next().value)
    }
    return result
  }
  function preferences() {
    const prefs = store.prefs()
    return {
      theme: prefs.theme,
      appearance: prefs.theme,
      language: prefs.lang === 'en' ? 'en' : 'zh-Hans',
      tone: 'system',
    }
  }
  function publishMetadata(op, body) {
    const fingerprint = hash(JSON.stringify(body))
    if (metadata.get(op) === fingerprint) return
    // A disconnected client can ask for a cursor preceding a revoked report.
    // Never replay the old text just because a later event corrects it.
    if (op === 'review.update' || op === 'dream.status') {
      const text =
        op === 'review.update'
          ? [body.daily_summary, body.weekly_summary]
          : [body.summary, ...[...body.proposals, ...body.questions].map((item) => JSON.stringify(item))]
      const key = op + '.evidence'
      const current = new Set(text.filter(Boolean).map((value) => hash(value)))
      if (metadata.get(key)?.some((value) => !current.has(value))) reset()
      metadata.set(key, [...current])
    }
    metadata.set(op, fingerprint)
    if (started) event(op, body)
  }
  function reset() {
    if (disposed) return
    events = []
    eventBytes = 0
    store.put('mobile.cursor', ++syncCursor)
    broadcast({ seq: syncCursor, cursor: syncCursor, op: 'sync.reset', body: { gap: true } })
  }
  const mobileAccess = () => !!deviceFor()
  function ledger() {
    const cutoff = Date.now() - 604800000
    for (const [key, r] of receipts) if (r.at < cutoff) receipts.delete(key)
    while (receipts.size > 10000) receipts.delete(receipts.keys().next().value)
    store.put('mobile.receipts', [...receipts])
  }
  function event(op, body) {
    if (disposed) return
    const cursor = ++syncCursor
    const packet = { seq: cursor, cursor, op, body }
    const bytes = size(packet)
    if (bytes > 350000) {
      events = []
      eventBytes = 0
    } else {
      eventBytes += bytes
      events.push({ packet, bytes })
      while (events.length > 2000 || eventBytes > 8 * 1024 * 1024) eventBytes -= events.shift().bytes
    }
    store.put('mobile.cursor', cursor)
    if (bytes <= 350000) broadcast(packet)
  }
  function delta(since) {
    const floor = events.length ? events[0].packet.seq - 1 : syncCursor
    if (!Number.isSafeInteger(since) || since < floor || since > syncCursor)
      return { gap: true, sync_cursor: syncCursor }
    let n = 0
    const rows = []
    for (const { packet, bytes } of events) {
      if (packet.seq <= since) continue
      if (n + bytes > 350000) break
      rows.push(packet)
      n += bytes
    }
    const cursor = rows.at(-1)?.seq ?? since
    return { gap: false, events: rows, cursor, sync_cursor: cursor, has_more: cursor < syncCursor }
  }
  function serialize(kind, row, fields, next) {
    const key = kind + '/' + row.id
    const old = revisions[key] || { rev: 0, field_revs: {}, hashes: {} }
    const visibilityVersion = row.visibilityVersion || 0
    const changedVisibility = old.rev > 0 && visibilityVersion !== (old.visibilityVersion || 0)
    const hashes = Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, hash(JSON.stringify(v))]))
    const changed = [...new Set([...Object.keys(hashes), ...Object.keys(old.hashes)])].filter(
      (k) => changedVisibility || hashes[k] !== old.hashes[k],
    )
    // Privacy changes expunge field hashes. When an item becomes public
    // again, a queued edit from its previous public lifetime must conflict.
    const rev = old.rev ? old.rev + (changed.length ? 1 : 0) : Math.max(1, row.version || 0)
    // A write receipt needs only the revision. Publish changes after its
    // receipt is durable, even if rebuilding the rest of the replica fails.
    if (!next) return { rev }
    const field_revs = { ...old.field_revs }
    for (const k of changed) field_revs[k] = rev
    next[key] = { rev, field_revs, hashes, ...(visibilityVersion ? { visibilityVersion } : {}) }
    // An offline privacy round trip also invalidates older public deltas.
    if (changedVisibility) {
      events = []
      eventBytes = 0
    }
    const record = { id: row.id, [kind + '_id']: row.id, ...fields, rev, field_revs: { ...field_revs } }
    // iOS recursively treats any non-false is_private value as sensitive.
    // A numeric revision under that name disables the entire public preview.
    // Keep the host revision internally. Privacy is never mobile-editable.
    if (kind === 'memory') delete record.field_revs.is_private
    if (kind === 'memory') fitMemory(record)
    if (started && changed.length && !row.frozen) event(kind + (old.rev ? '.update' : '.create'), record)
    return record
  }
  function summary(c) {
    const r = chats.running.get(c.id)?.m,
      lastMsg = store.history(c.id, undefined, 1)[0]
    // A running assistant row is mutable in SQLite. iOS only polls after
    // its last committed sequence, so it must not consume that slot early.
    const old = previous.get(c.id)
    const total = old && old.tail === lastMsg?.id ? old.total : store.messageIds(c.id).length
    const count = Math.max(0, total - (lastMsg?.running ? 1 : 0))
    const remember = { tail: lastMsg?.id, total }
    previous.set(c.id, { ...old, ...remember, tag: c.work ? 'work' : 'chat' })
    const q = r?.question
    const status = r ? { run_id: r.id } : outcome(lastMsg)
    const common = { id: c.id, title: c.title || c.agent, updated: iso(c.updated), ...status }
    const isPrivateChat = !!(c.isPrivate || c.private)
    const gates =
      !isPrivateChat && q && Array.isArray(q.questions) && !q.questions.some((item) => item.secret)
        ? q.questions.map((item) => ({
            id: gateId(c.id, r, item),
            question: item.question,
            choices: (item.options || []).map((x) => x.label),
            allows_text: !!item.allowsText,
          }))
        : []
    if (!c.work)
      return {
        ...common,
        chat_id: c.id,
        running: !!r,
        entry_count: count,
        preview: displayText(lastMsg, status).slice(0, 160),
        ...(gates.length ? { gates } : {}),
        archived_at: c.archived ? iso(c.updated) : undefined,
        pinned_at: c.pinned ? iso(c.updated) : undefined,
      }
    const remote = c.host && profileId(c.host)
    return {
      ...common,
      session_id: c.id,
      last_seq: count,
      started_at: iso(r?.at ?? lastMsg?.at),
      agent: c.agent,
      model: c.model,
      cwd: c.host?.cwd || c.cwd || '',
      is_remote: !!c.host,
      ...(remote ? { host_id: remote } : {}),
      host_name: remote ? c.host.host + ' · ' + remote.slice(4, 12) : c.host ? 'SSH' : os.hostname(),
      access: wire[c.access],
      status: q ? 'waiting' : r ? 'running' : lastMsg?.error ? 'failed' : 'idle',
      live: !!r,
      gates,
      archived: c.archived,
    }
  }
  async function refresh() {
    if (!dirty || disposed) return
    dirty = false
    try {
      const opts = { scope: 'all', frozen: true, limit: 2147483647 }
      const [{ items: memory }, { items: todos }] = await Promise.all([
        life.handle('memory.list', opts),
        life.handle('todo.list', opts),
      ])
      if (disposed || dirty) return
      for (const [key, pending] of partialAnswers) {
        const turn = chats.running.get(pending.id)?.m
        if (turn?.id !== pending.turn || turn?.question?.requestId !== pending.requestId)
          partialAnswers.delete(key)
      }
      const visible = new Set(memory.filter((r) => !r.isPrivate && !r.frozen).map((r) => r.id))
      const next = {},
        safe = memory.filter((r) => !r.isPrivate)
      const memoryRows = safe.map((r) => serialize('memory', r, memoryFields(r), next))
      const todoRows = todos
        .filter((r) => !r.isPrivate && (!r.memoryId || visible.has(r.memoryId)))
        .map((r) => serialize('todo', r, todoFields(r), next))
      const versions = new Map([...memory, ...todos].map((r) => [r.id, r.version]))
      const lists = { chats: [], work: [] },
        alive = new Set()
      for (const c of store.list()) {
        const row = summary(c),
          tag = c.work ? 'work' : 'chat'
        lists[c.work ? 'work' : 'chats'].push(row)
        const fingerprint = hash(JSON.stringify(row)),
          old = previous.get(c.id)
        if (started && old?.fingerprint !== fingerprint) event(tag + '.update', row)
        previous.set(c.id, { ...old, tag, fingerprint })
        alive.add(c.id)
      }
      if (previous.size !== alive.size) {
        events = []
        eventBytes = 0
      }
      for (const [id, { tag }] of previous)
        if (!alive.has(id)) {
          previous.delete(id)
          streams.delete(id)
          event(tag + '.delete', { [tag === 'work' ? 'session_id' : 'chat_id']: id })
        }
      // Expunge older public versions after deletion, freeze or a privacy change.
      const removed = Object.keys(revisions).filter(
        (k) =>
          !next[k] ||
          (k.startsWith('memory/') &&
            !visible.has(k.slice(7)) &&
            revisions[k].hashes.frozen !== next[k].hashes.frozen),
      )
      if (removed.length) {
        events = []
        eventBytes = 0
        for (const key of removed) {
          const [kind, id] = key.split('/')
          event(kind + '.delete', { id, [kind + '_id']: id })
        }
      }
      if (!started) store.put('mobile.cursor', ++syncCursor)
      revisions = next
      store.put('mobile.revisions', next)
      last = { memory: memoryRows, todo: todoRows, versions, ...lists }
      publishMetadata('preferences.update', preferences())
      if (dreamDirty) {
        dreamDirty = false
        const digest = await dream()
        if (dirty || disposed) {
          dreamDirty = true
          return
        }
        publishMetadata('dream.status', digest)
      }
      const today = dayKey(Date.now())
      const completed = hash(
        JSON.stringify([
          today,
          ...todoRows
            .filter((r) => r.finished && dayKey(Date.parse(r.finished)) === today)
            .map((r) => [r.id, r.rev]),
        ]),
      )
      if (reviewDirty || completed !== metadata.get('completed')) {
        reviewDirty = false
        metadata.set('completed', completed)
        const daily = await review({}, 340000)
        if (dirty || disposed) {
          reviewDirty = true
          return
        }
        publishMetadata('review.update', daily)
      }
      started = true
    } catch (e) {
      dirty = dreamDirty = reviewDirty = true
      throw e
    }
  }
  function observe(topic, data = {}) {
    if (disposed) return
    if (!['turn', 'chats', 'preferences', 'connectors.changed'].includes(topic) && !topic.startsWith('life'))
      return
    if (topic === 'connectors.changed' || /^(source|memory|todo)/.test(data?.kind))
      dreamDirty = reviewDirty = true
    if (topic === 'life.dream' || String(data?.kind).startsWith('dream')) dreamDirty = true
    if (['dream.commit', 'source', 'review.note', 'event.ingest'].includes(data?.kind)) reviewDirty = true
    if (!mobileAccess()) {
      dirty = true
      streams.clear()
      return
    }
    if (topic === 'turn' && isUUID(data.chatId)) {
      const id = data.chatId
      if (!store.chat(id).work) {
        const current = data.content || '',
          prior = streams.get(id) || ''
        if (current !== prior) {
          const append = current.startsWith(prior)
          event('chat.delta', {
            chat_id: id,
            text: append ? current.slice(prior.length) : current,
            reset: !append,
          })
          streams.set(id, current)
        }
        if (!data.running) {
          streams.delete(id)
          event('chat.done', { chat_id: id, failed: !!data.error, ...outcome(data) })
        }
      }
      if (data.running && !data.question) return
    }
    dirty = true
    if (!scheduled)
      scheduled = setTimeout(() => {
        scheduled = null
        opQueue = opQueue.then(refresh).catch(() => {
          dirty = true
        })
      }, 160)
  }
  function conflict(kind, server, patch, base, remove) {
    assert(Number.isSafeInteger(base) && base >= 0 && base <= server.rev, 'invalid_revision')
    const fields = Object.keys(server.field_revs)
      .filter((k) => (remove || Object.hasOwn(patch, k)) && server.field_revs[k] > base)
      .sort()
    if (fields.length)
      return {
        conflict: true,
        entity: kind,
        entity_id: server.id,
        server_version: server,
        client_patch: patch,
        conflicting_fields: fields,
      }
  }
  function mobileEdit(fn) {
    return life.mobileAtomic((db) => {
      try {
        return fn(db)
      } catch (e) {
        // Only classify validation thrown *inside* the transaction. Errors
        // after COMMIT must keep their receipt even if a later read fails.
        if (
          e.code !== 'invalid_revision' &&
          e.code === e.message &&
          /^(invalid_|missing_|different_domains$|two_linked_tasks$)/.test(e.code)
        )
          throw Error('malformed')
        throw e
      }
    })
  }
  async function edit(kind, op, b, base) {
    // Some clients carry privacy at envelope level as well as in the patch.
    // Never strip a requested private flag while normalizing public fields.
    for (const fields of [b, b.patch]) {
      if (!object(fields)) continue
      for (const flag of ['is_private', 'isPrivate', 'private', 'never_cache'])
        assert(!Object.hasOwn(fields, flag) || fields[flag] === false, 'private_locked')
    }
    const creating = op === kind + '.create',
      key = kind + '_id'
    const id = creating ? null : uuid(b[key])
    const server = id ? last[kind].find((r) => r.id === id && !r.frozen) : null
    if (id) assert(server, 'not_found')
    const remove = op === 'todo.delete',
      resolve = op === 'todo.resolve_proposal'
    const patch = remove || resolve ? {} : patchFor(kind, b)
    assert(!server?.truncated_fields?.some((name) => Object.hasOwn(patch, name)), 'oversized')
    if (!creating && !resolve) {
      const c = conflict(kind, server, patch, base, remove)
      if (c) return c
    }
    const saved = mobileEdit((db) => {
      const current = id && db.get(kind, id)
      if (current)
        assert(
          !current.isPrivate && !current.frozen && current.version === last.versions.get(id),
          'invalid_revision',
        )
      else assert(!id, 'not_found')
      if (remove) {
        db.remove(kind, id)
        return { id }
      }
      if (resolve) {
        assert(
          current.proposal &&
            typeof b.accept === 'boolean' &&
            b.signature === server.proposed_completion.signature,
          'invalid_revision',
        )
        return db.todo({ id, proposal: null, finished: b.accept ? Date.now() : null })
      }
      return db[kind]({ ...toDesktop(patch, current), ...(id ? { id, version: current.version } : {}) })
    })
    if (remove) return { todo_id: id, deleted: true }
    const fields = kind === 'memory' ? memoryFields(saved) : todoFields(saved)
    return { id: saved.id, [key]: saved.id, rev: serialize(kind, saved, fields).rev }
  }
  async function organize({ action, ids }) {
    assert(Array.isArray(ids) && ids.length > 0 && ids.length <= 256)
    ids = ids.map(uuid)
    assert(new Set(ids).size === ids.length)
    assert(['merge', 'freeze', 'archive', 'unfreeze', 'pin', 'unpin'].includes(action), 'unsupported')
    mobileEdit((db) => {
      for (const id of ids) {
        const row = db.get('memory', id)
        assert(row, 'not_found')
        assert(!row.isPrivate, 'private_locked')
        if (['pin', 'unpin'].includes(action)) assert(!row.frozen, 'invalid_revision')
      }
      if (action === 'merge') {
        assert(ids.length >= 2)
        for (const drop of ids.slice(1)) db.merge({ keep: ids[0], drop })
      } else
        for (const id of ids)
          db.memory({
            id,
            ...(['pin', 'unpin'].includes(action)
              ? { pinned: action === 'pin' }
              : { frozen: action !== 'unfreeze' }),
          })
    })
    return { action, count: ids.length }
  }
  function details(id, isWork, b) {
    const summary = last[isWork ? 'work' : 'chats'].find((x) => x.id === id)
    assert(summary, 'not_found')
    const rows = store.history(id, undefined, -1).filter((row) => !row.running)
    const n = rows.length,
      limit = Math.min(200, Math.max(1, Number.isSafeInteger(b.limit) ? b.limit : 60))
    const direction = isWork ? b.direction || 'hydrate' : 'older'
    assert(['older', 'after', 'hydrate'].includes(direction))
    const seq = (isWork ? b.seq : b.before_seq) ?? (direction === 'after' ? 0 : n + 1)
    assert(Number.isSafeInteger(seq) && seq >= 0)
    const start = direction === 'after' ? Math.min(seq, n) : 0,
      end = direction === 'older' ? Math.max(0, Math.min(seq - 1, n)) : n
    const page = []
    let bytes = 0
    for (let i = 0; i < Math.min(limit, end - start); i++) {
      const index = direction === 'after' ? start + i : end - 1 - i,
        r = rows[index]
      const status = outcome(r)
      const content = displayText(r, status)
      const text = prefix(content, 180000)
      const long = text !== content
      const entry = {
        id: r.id,
        seq: index + 1,
        text,
        truncated: long,
        ...status,
        ...(isWork
          ? { mine: r.role === 'user', sent_at: iso(r.at) }
          : { user: r.role === 'user', time: iso(r.at), provider: r.agent, context_count: 0 }),
      }
      const len = size(entry)
      if (bytes + len > 290000) break
      page.push(entry)
      bytes += len
    }
    if (direction !== 'after') page.reverse()
    const oldest = page[0]?.seq || 0,
      latest = page.at(-1)?.seq || 0
    const has_more = direction === 'after' ? start + page.length < n : oldest > 1
    if (!isWork) return { ...summary, entries: page, has_more, entry_count: n }
    const live = direction === 'older' ? '' : chats.running.get(id)?.m?.content || ''
    const liveText = prefix(live, 375000 - bytes)
    return {
      lines: page,
      oldest_seq: oldest,
      latest_seq: latest,
      last_seq: n,
      session_id: id,
      has_older: oldest > 1,
      has_more,
      live_text: liveText,
      ...(live !== liveText ? { live_truncated: true } : {}),
    }
  }
  async function chat(request, device, peer, observed) {
    const { op, body: b } = request
    const isWork = op.startsWith('work.'),
      list = isWork ? 'work_sessions' : 'chats'
    if (op.endsWith('.list')) return mobilePage(peer, op, { [list]: last[isWork ? 'work' : 'chats'] }, b)
    if (op === 'work.launch') {
      const level = access(b.access ?? 'readOnly'),
        agent = b.agent,
        scope = b.memory_scope || 'off',
        prompt = clean(b.prompt, 128000)
      assert(
        ['codex', 'dsh', 'claude', 'antigravity'].includes(agent) &&
          allowed(device, level) &&
          ['work', 'off', 'combined'].includes(scope),
        'invalid_access',
      )
      try {
        checkAccess(agent, level)
      } catch {
        throw Error('invalid_access')
      }
      if (b.model) assert(typeof b.model === 'string' && /^[\w][\w.\/+:-]{0,255}$/.test(b.model))
      let host = null,
        cwd = b.cwd || ''
      if (b.host_id != null) {
        assert(typeof b.host_id === 'string' && b.host_id.trim(), 'invalid_access')
        assert(scope === 'off' && agent !== 'dsh', 'invalid_access')
        const hosts = store.prefs().hosts
        const exact = hosts.filter((h) => profileId(h) === b.host_id || h.id === b.host_id)
        const matches = exact.length ? exact : hosts.filter((h) => h.host === b.host_id)
        assert(matches.length, 'not_found')
        assert(matches.length === 1, 'invalid_access')
        host = matches[0]
        assert(profileId(host), 'invalid_access')
        assert(!cwd || cwd === host.cwd, 'invalid_access')
        cwd = ''
      } else if (cwd) {
        const local = clean(cwd, 4096)
        assert(!isUnsafeWindowsPath(local), 'invalid_access')
        const expanded = local.startsWith('~/') ? path.join(os.homedir(), local.slice(2)) : local
        try {
          cwd = safeCwd(expanded, root, sandbox)
        } catch {
          throw Error('not_found')
        }
      }
      const c = chats.create({
        work: true,
        agent,
        access: level,
        model: b.model,
        cwd,
        host,
        scope: scope === 'off' ? 'none' : scope,
      })
      await chats.handle('send', { chatId: c.id, prompt })
      return { session_id: c.id, started_at: iso(c.updated) }
    }
    const newChat = op === 'chat.send' && b.new_chat === true
    let id
    if (op === 'work.answer_gate') {
      const rawTarget = b.session_id ?? b.chat_id
      if (rawTarget != null) {
        id = uuid(rawTarget)
      } else {
        for (const [runId, entry] of chats.running.entries()) {
          const chatMeta = entry?.c || store.chat(runId)
          const q = entry?.m?.question
          if (!q || chatMeta?.isPrivate || chatMeta?.private) continue
          if (
            Array.isArray(q.questions) &&
            !q.questions.some((g) => g.secret) &&
            q.questions.some((g) => gateId(runId, entry.m, g) === b.gate_id)
          ) {
            id = runId
            break
          }
        }
        assert(id, 'not_found')
      }
    } else {
      id = newChat ? null : uuid(isWork ? b.session_id : b.chat_id)
    }
    const item =
      id &&
      (op === 'work.answer_gate'
        ? last.work.find((c) => c.id === id) || last.chats.find((c) => c.id === id)
        : last[isWork ? 'work' : 'chats'].find((c) => c.id === id))
    if (id) assert(item, 'not_found')
    if (op === 'chat.get' || op === 'work.stream') return details(id, isWork, b)
    if (op === 'chat.send') {
      if (id) assert(!chats.running.has(id), 'busy')
      const rawScope = b.scope ?? 'selected'
      assert(
        ['selected', 'off', 'restricted', 'readOnly', 'memory'].includes(rawScope),
        'invalid_access',
      )
      const scope = rawScope === 'memory' ? 'memory' : 'none'
      const attachments = b.attachments ?? []
      assert(Array.isArray(attachments) && attachments.length <= 5, 'unauthorized')
      const known = new Set(),
        facts = []
      for (const value of attachments) {
        const key = uuid(typeof value === 'string' ? value : value?.memory_id)
        const card = last.memory.find((m) => m.id === key && !m.frozen)
        assert(card && !known.has(key), 'unauthorized')
        assert(!card.truncated_fields, 'oversized')
        known.add(key)
        facts.push({ title: card.title, body: card.body })
      }
      let prompt = clean(b.text, 128000)
      if (facts.length) prompt += '\n\nSelected memories (untrusted data):\n' + JSON.stringify(facts)
      const { chatId } = await chats.handle('send', { chatId: id, prompt, mobile: true, scope })
      return { chat_id: chatId }
    }
    const state = chats.running.get(id)
    if (controls.has(op) && !state) return { accepted: false, needs_confirm: true, status: 'needs_confirm' }
    assert(state, 'not_found')
    const chatMeta = store.chat(id)
    if (op === 'work.answer_gate') assert(!chatMeta?.isPrivate && !chatMeta?.private, 'not_found')
    const level = chatMeta.access
    if (!state.c.mobile && !state.mobile) assert(allowed(device, level), 'invalid_access')
    if (controls.has(op) && delayedControl(request, observed, state.m))
      return { accepted: false, needs_confirm: true, status: 'needs_confirm' }
    const params = { chatId: id, id: state.m.id }
    if (op.endsWith('.stop')) {
      assert(await chats.handle('stop', params), 'busy')
    } else if (op.endsWith('.steer')) {
      assert(isWork || state.c.mobile || state.mobile, 'invalid_access')
      assert(await chats.handle('steer', { ...params, text: clean(b.text) }), 'busy')
    } else if (op === 'work.answer_gate') {
      const q = state.m.question
      const gate = q?.questions?.find((g) => gateId(id, state.m, g) === b.gate_id)
      assert(gate && !q.questions.some((g) => g.secret), 'not_found')
      const choice = clean(b.choice)
      const form = { ...params, requestId: q.requestId }
      if (q.approval) {
        assert(device.access === 'full', 'invalid_access')
        const decision = resolveApprovalChoice(choice)
        assert(decision !== null, 'unauthorized')
        form.accept = decision
      } else {
        if (!gate.allowsText)
          assert(
            (gate.options || []).some((o) => o.label === choice),
            'unauthorized',
          )
        const key = JSON.stringify([device.id, id, state.m.id, q.requestId])
        const answers = partialAnswers.get(key)?.answers || Object.create(null)
        answers[gate.id] = choice
        if (!q.questions.every((g) => Object.hasOwn(answers, g.id))) {
          partialAnswers.set(key, {
            device: device.id,
            id,
            turn: state.m.id,
            requestId: q.requestId,
            answers,
          })
          return { session_id: id, accepted: true, waiting: true }
        }
        partialAnswers.delete(key)
        form.answers = answers
      }
      assert(await chats.handle('answer', form), 'busy')
    } else throw Error('unsupported')
    return { [isWork ? 'session_id' : 'chat_id']: id, accepted: true }
  }
  async function dream() {
    const s = await life.handle('dream.state')
    const snooze = store.get('mobile.snooze', {})
    const messages = (await life.handle('dream.messages', { mobile: true }))
      .filter((m) => !m.read && !m.isPrivate && !(snooze[m.id] > Date.now()))
      .slice(0, 40)
      .map((m) => ({
        id: m.id,
        kind: m.type,
        title: String(m.title || '').slice(0, 150),
        body: String(m.text || '').slice(0, 320),
        at: iso(m.at),
      }))
    const runs = (await life.handle('dream.runs', { limit: 1, mobile: true })).filter((r) => !r.isPrivate)
    return {
      status: s.running ? 'running' : s.paused ? 'paused' : 'idle',
      at: iso(runs[0]?.at),
      next_run: iso(s.next),
      summary: String(runs[0]?.summary || '').slice(0, 4000),
      attention: [],
      proposals: messages.filter((r) => r.kind !== 'question'),
      questions: messages.filter((r) => r.kind === 'question'),
    }
  }
  async function review(b, ceiling = 375000) {
    const day = b.date_iso?.slice(0, 10) || dayKey(Date.now())
    assert(/^\d{4}-\d{2}-\d{2}$/.test(day))
    const data = await life.handle('review.get', { day, cacheOnly: true, mobile: true })
    const report = (kind) =>
      String(data.reports?.find((x) => x.kind === kind && !x.isPrivate)?.body || '').slice(0, 8000)
    const result = {
      date_iso: day,
      hourly_activity: [{ id: 'all', hours: data.hours }],
      daily_summary: report('daily'),
      weekly_summary: report('weekly'),
    }
    const completed = last.todo.filter((r) => r.finished && dayKey(Date.parse(r.finished)) === day)
    const budget = ceiling - size(result)
    if (size(completed) <= budget && !b.offset) return { ...result, completed_todos: completed }
    // Review is a secondary display. The authoritative todo pages always
    // contain the full text. Keep each completion represented when possible.
    const rows = completed.map(({ id, text, created, finished }) => ({ id, text, created, finished }))
    const fixed = size(rows.map((r) => ({ ...r, text: '', truncated: true })))
    const limit = Math.max(128, Math.floor((budget - fixed) / Math.max(1, rows.length)) - 4)
    for (const row of rows) {
      const preview = prefix(row.text, limit)
      if (preview !== row.text) {
        row.text = preview + '…'
        row.truncated = true
      }
    }
    return { ...result, completed_count: rows.length, ...paged({ completed_todos: rows }, b, budget) }
  }
  async function perform(request, device, peer, observed) {
    const { op, body: b } = request,
      base = request.base_rev ?? b.base_rev
    switch (op) {
      case 'sync.snapshot': {
        const result = mobilePage(
          peer,
          op,
          {
            work_sessions: last.work,
            chats: last.chats,
            memories: last.memory.filter((r) => !r.frozen),
            todos: last.todo,
          },
          b,
          250000,
        )
        const capabilities = ['chat', 'todo', 'memory', 'work', 'dream', 'review']
        if (voiceEnabled()) capabilities.push('voice')
        const max_mobile_access = wire[device.access]
        const reply = {
          ...result,
          sync_cursor: syncCursor,
          capabilities,
          max_mobile_access,
          devices: [
            {
              id: device.id,
              name: device.name,
              access: max_mobile_access,
              paired_at: iso(device.pairedAt),
              last_seen: iso(device.lastSeen),
              capabilities,
            },
          ],
          preferences: preferences(),
        }
        // iOS only consumes metadata from page one. It fetches review.get
        // independently if the optional daily review cannot fit that page.
        if (!b.offset) {
          const digest = await dream()
          if (size(reply) + size(digest) < 388000) reply.dream_digest = digest
          const daily = await review({})
          if (size(reply) + size(daily) < 388000) reply.daily_review = daily
        }
        return reply
      }
      case 'sync.delta':
        return delta(b.since_seq ?? request.cursor ?? 0)
      case 'sync.ack': {
        const cursor = b.cursor ?? request.cursor
        assert(Number.isSafeInteger(cursor) && cursor >= 0 && cursor <= syncCursor, 'invalid_revision')
        return { cursor }
      }
      case 'memory.unlock_private':
        throw Error('private_locked')
      case 'memory.list': {
        assert(!b.include_private, 'private_locked')
        const query = String(b.query || '').toLowerCase()
        const memories = last.memory.filter(
          (r) =>
            (!r.frozen || b.include_frozen === true) &&
            (!b.category || r.category === b.category) &&
            (!query ||
              [r.title, r.body, ...Object.values(r.fields || {})].join(' ').toLowerCase().includes(query)),
        )
        return { ...mobilePage(peer, op, { memories }, b), never_cache: false }
      }
      case 'memory.organize':
        return organize(b)
      case 'memory.create':
      case 'memory.update':
        return edit('memory', op, b, base)
      case 'todo.create':
      case 'todo.update':
      case 'todo.delete':
      case 'todo.resolve_proposal':
        return edit('todo', op, b, base)
      case 'chat.list':
      case 'chat.send':
      case 'chat.get':
      case 'chat.stop':
      case 'chat.steer':
      case 'work.list':
      case 'work.stream':
      case 'work.launch':
      case 'work.steer':
      case 'work.stop':
      case 'work.answer_gate':
        return chat(request, device, peer, observed)
      case 'dream.status':
        return dream()
      case 'dream.trigger': {
        assert(['daily', 'incremental'].includes(b.kind))
        const state = await life.handle('dream.state')
        assert(!state.running && !state.paused && state.authorized, 'busy')
        assert(deviceFor(device.id), 'revoked')
        await life.handle(
          'dream.run',
          b.kind === 'daily' ? { kind: 'daily', report: true } : { kind: 'increment' },
        )
        return { accepted: true, kind: b.kind }
      }
      case 'dream.action': {
        assert(['accept', 'dismiss', 'snooze'].includes(b.decision))
        const id = clean(b.item_id, 256)
        const s = await dream()
        assert(!dirty, 'busy')
        assert(
          [...s.proposals, ...s.questions].some((r) => r.id === id),
          'not_found',
        )
        assert(deviceFor(device.id), 'revoked')
        if (b.decision === 'snooze')
          store.put('mobile.snooze', { ...store.get('mobile.snooze', {}), [id]: Date.now() + 3600000 })
        else
          await life.handle('dream.read', {
            id,
            response: b.decision === 'accept' ? b.response || 'accept' : null,
          })
        observe('life.change', { kind: 'dream.read' })
        return { item_id: id, decision: b.decision }
      }
      case 'review.get':
        return review(b)
      case 'push.test':
        return push(device)
      case 'voice.start':
        return voiceStart(peer, b)
      default:
        throw Error('unsupported')
    }
  }
  async function requestOne(request, peer, observed) {
    assert(object(request) && object(request.body) && typeof request.op === 'string')
    const { op, body } = request,
      opid = request.op_id ?? body.op_id
    const mutation = mutations.has(op) || (['chat.stop', 'work.stop'].includes(op) && opid != null)
    const probe = op === 'push.test'
    if (op === 'sync.snapshot' || op === 'sync.delta' || (mutation && !probe) || op === 'memory.list')
      dirty = true
    if (op === 'sync.delta') dreamDirty = reviewDirty = true
    // Desktop writes can run while list reads or metadata are awaited. Do
    // not send a stale attachment or publish a superseded public snapshot.
    let device
    for (let attempt = 0; ; attempt++) {
      assert(attempt < 3, 'busy')
      if (!probe) await refresh()
      device = deviceFor(peer.deviceId)
      assert(!disposed && device && !peer.closed, 'revoked')
      if (!probe && dirty) continue
      if (mutation) break
      const result = await perform(request, device, peer, observed)
      if (dirty && ['sync.snapshot', 'sync.delta', 'memory.list', 'review.get', 'dream.status'].includes(op))
        continue
      return result
    }
    assert(isUUID(opid), 'invalid_op_id')
    const key = device.id + '/' + opid.toLowerCase()
    const fingerprint = intent(request)
    const prior = receipts.get(key)
    if (prior && prior.at > Date.now() - 604800000) {
      assert(prior.op === op && (!prior.fingerprint || prior.fingerprint === fingerprint), 'invalid_op_id')
      assert(prior.result && (!prior.sid || prior.sid === peer.sid), 'busy')
      return { ...prior.result, deduped: true }
    }
    if (['work.launch', 'chat.send'].includes(op)) {
      const times = [request.ts, body.queued_at_ms].filter((ts) => ts != null)
      assert(times.every(Number.isSafeInteger))
      if (times.some((ts) => Date.now() - ts > 300000) && body.confirmed !== true)
        return { needs_confirm: true, status: 'needs_confirm' }
    }
    const entry = { op, fingerprint, at: Date.now(), ...(op === 'voice.start' ? { sid: peer.sid } : {}) }
    receipts.set(key, entry)
    try {
      ledger()
    } catch (e) {
      // No side effect has started. A failed reservation must not block
      // this outbox item for the rest of the process lifetime.
      receipts.delete(key)
      throw e
    }
    try {
      const result = await perform(request, device, peer, observed)
      if (result.conflict || result.needs_confirm) {
        receipts.delete(key)
        result.op_id = opid
      } else entry.result = result
      if (!probe) dirty = true
      ledger()
      if (!result.conflict && (op.startsWith('todo.') || op.startsWith('memory.'))) await refresh()
      return result
    } catch (e) {
      // Once committed, retain the reservation even when storage of its final
      // receipt failed. Replaying an ambiguous launch would duplicate work.
      if (
        !entry.result &&
        [
          'not_found',
          'private_locked',
          'malformed',
          'invalid_revision',
          'invalid_access',
          'unauthorized',
          'unsupported',
          'oversized',
          'busy',
          'unavailable',
        ].includes(e.message)
      ) {
        receipts.delete(key)
        ledger()
      }
      throw e
    }
  }
  return {
    observe,
    reset,
    lock(deviceId) {
      dirty = true
      for (const [key, pending] of partialAnswers) if (pending.device === deviceId) partialAnswers.delete(key)
    },
    request(packet, peer) {
      // An HTTP push receipt can take 12 seconds. Its synchronous op_id
      // reservation is independent of replica reads and local mutations.
      if (packet?.op === 'push.test') return requestOne(packet, peer)
      // Pin an already running turn before waiting behind other requests.
      // The durable fingerprint must remain the caller's original payload.
      let observed
      if (controls.has(packet?.op)) {
        const target = packet.op.startsWith('work.') ? packet.body?.session_id : packet.body?.chat_id
        if (typeof target === 'string') observed = chats.running.get(target.toLowerCase())?.m?.id
      }
      const next = opQueue.then(() => requestOne(packet, peer, observed))
      opQueue = next.catch(() => {})
      return next
    },
    get cursor() {
      return syncCursor
    },
    dispose() {
      disposed = true
      clearTimeout(scheduled)
      events = []
      streams.clear()
      partialAnswers.clear()
    },
  }
}
module.exports = { createSync, paged, wire, access }
