'use strict'
const { randomUUID, createHash } = require('node:crypto')
const { isDeepStrictEqual } = require('node:util')
const path = require('node:path')
const { savedHost } = require('./agents-remote.cjs')
const { validatePeerToolCall, peerToolDefinitions } = require('./agents-mcp.cjs')

const clients = ['codex', 'claude', 'dsh', 'antigravity']
const text = { type: 'string' }
const sectionSchema = { type: 'array', items: text, maxItems: 64 }
const memberFields = {
  display_name: text,
  agent: { type: 'string', enum: clients },
  provider: { type: 'string', enum: clients },
  server_id: text,
  directory: text,
  kind: { type: 'string', enum: ['local', 'work', 'remote_ssh'] },
  memory_scope: { type: 'string', enum: ['off', 'work'] },
}
const actions = ['create', 'list', 'rename', 'add_member', 'rename_member', 'remove_member', 'create_board']
const teamTool = {
  name: 'work_team',
  description:
    'Manage this Home conversation’s groups without sending tasks. For every write supply a stable request_id. Create uses name, optional board_title, sections and members. For add_member put one member at the top level. Use exact team and member IDs. Only use server_id from work_targets. Local memory defaults off. Remote memory must stay off. New members have no task until an explicit work_dispatch.',
  inputSchema: {
    type: 'object',
    additionalProperties: false,
    required: ['action'],
    properties: {
      action: { type: 'string', enum: actions },
      request_id: text,
      name: text,
      team: text,
      member: text,
      board_title: text,
      title: text,
      sections: sectionSchema,
      members: {
        type: 'array',
        maxItems: 24,
        items: { type: 'object', properties: memberFields, additionalProperties: false },
      },
      ...memberFields,
    },
  },
}

function requireTeam(condition, code = 'invalid_team') {
  if (!condition) throw Object.assign(Error(code), { code })
}
function record(value) {
  return (
    value &&
    typeof value === 'object' &&
    !Array.isArray(value) &&
    [null, Object.prototype].includes(Object.getPrototypeOf(value))
  )
}
function only(value, keys) {
  requireTeam(record(value) && Object.keys(value).every((k) => keys.includes(k)), 'invalid_team_arguments')
}
function label(value, max = 256) {
  requireTeam(
    typeof value === 'string' &&
      value.trim() &&
      Buffer.byteLength(value) <= max &&
      !/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/.test(value),
    'invalid_team_label',
  )
  return value.trim()
}
function sections(values = []) {
  requireTeam(Array.isArray(values) && values.length <= 64, 'invalid_sections')
  const result = Array.from(values, (v) => label(v))
  requireTeam(new Set(result).size === result.length, 'invalid_sections')
  return result
}

// ─── Multi-Section Collaborative Bulletin Board (Versioned + Conflict Guard) ─

function ensureBoardFields(target) {
  if (!Array.isArray(target.posts)) target.posts = []
  if (!Array.isArray(target.sections)) target.sections = []
  if (!target.sectionState || typeof target.sectionState !== 'object') target.sectionState = {}
  if (!Array.isArray(target.revisions)) target.revisions = []
  if (!target.acks || typeof target.acks !== 'object') target.acks = {}
  if (!Number.isSafeInteger(target.rev)) target.rev = target.revisions.length
  if (!target.requests || typeof target.requests !== 'object') target.requests = {}
  return target
}

function addDocument(team, title, values) {
  const document = {
    id: randomUUID(),
    title: label(title),
    sections: sections(values),
    posts: [],
    rev: 0,
    sectionState: {},
    revisions: [],
    acks: {},
    requests: {},
  }
  ;(team.documents ??= []).push(document)
  return document
}

function mainDocumentRef(team) {
  ensureBoardFields(team)
  return {
    id: team.id,
    title: team.boardTitle || team.title,
    sections: team.sections,
    posts: team.posts,
    rev: team.rev,
    sectionState: team.sectionState,
    revisions: team.revisions,
    acks: team.acks,
    requests: team.requests,
    _owner: team,
  }
}

function documents(team) {
  return [
    mainDocumentRef(team),
    ...(team.documents || []).map((d) => ensureBoardFields(d)),
  ]
}

function documentFor(team, id = team.id, section) {
  const doc = documents(team).find((d) => d.id === id)
  requireTeam(doc, 'unknown_board_document')
  if (section !== undefined)
    requireTeam(typeof section === 'string' && doc.sections.includes(section), 'unknown_board_section')
  return doc
}

function readDocument(team, args = {}) {
  const doc = documentFor(team, args.document, args.section)
  const after = Number.isSafeInteger(args.after) && args.after >= 0 ? args.after : 0
  const revisions = (doc.revisions || []).filter(
    (r) => r.rev > after && (args.section === undefined || r.section === args.section),
  )
  const sectionHeads = {}
  for (const [sec, state] of Object.entries(doc.sectionState || {})) {
    if (args.section === undefined || sec === args.section) sectionHeads[sec] = state
  }
  return {
    id: doc.id,
    title: doc.title,
    sections: doc.sections,
    rev: doc.rev || 0,
    sectionState: sectionHeads,
    revisions,
    acks: doc.acks || {},
    posts: args.section === undefined ? doc.posts : doc.posts.filter((p) => p.section === args.section),
    ...(team.documents?.length
      ? {
          boards: documents(team).map(({ id, title, sections: secs, rev }) => ({
            id,
            title,
            sections: secs,
            rev: rev || 0,
          })),
        }
      : {}),
  }
}

// Optimistic section update with version conflict protection (`base` must match
// current section rev unless `append: true`). Writes commit back to team/doc cleanly.
function updateSection(
  team,
  { document = team.id, section, base, body, append = false, author = 'Member', request } = {},
) {
  const doc = documentFor(team, document)
  const target = doc._owner || doc
  ensureBoardFields(target)

  const secName = label(section, 128)
  if (target.sections.length > 0 && !target.sections.includes(secName)) {
    throw Object.assign(Error('unknown_board_section'), { code: 'unknown_board_section' })
  }
  if (target.sections.length === 0) {
    target.sections.push(secName)
  }
  if (typeof body !== 'string' || Buffer.byteLength(body, 'utf8') > 262144) {
    throw Object.assign(Error('invalid_section_body'), { code: 'invalid_section_body' })
  }
  const cleanAuthor =
    typeof author === 'string' && author.trim() ? author.trim().slice(0, 120) : 'Member'

  // Idempotent request check
  if (request !== undefined) {
    requireTeam(
      typeof request === 'string' && request.trim() && Buffer.byteLength(request) <= 128,
      'invalid_request_id',
    )
    const reqHash = digest({ section: secName, body, append: !!append })
    const prior = target.requests[request]
    if (prior) {
      if (prior.hash !== reqHash) {
        throw Object.assign(Error('request_id_conflict'), { code: 'request_id_conflict' })
      }
      return { ...prior.receipt, replayed: true }
    }
  }

  const current = target.sectionState[secName] || {
    body: '',
    rev: 0,
    author: '',
    updatedAt: 0,
  }

  // Optimistic concurrency conflict guard
  if (!append && base !== undefined && base !== null) {
    if (!Number.isSafeInteger(base) || base < 0) {
      throw Object.assign(Error('invalid_base_rev'), { code: 'invalid_base_rev' })
    }
    if (base !== current.rev) {
      throw Object.assign(Error('section_version_conflict'), {
        code: 'section_version_conflict',
        conflict: true,
        document: doc.id,
        section: secName,
        expectedRev: current.rev,
        actualBase: base,
        currentBody: current.body,
        currentAuthor: current.author,
        currentUpdatedAt: current.updatedAt,
      })
    }
  }

  const now = Date.now()
  const nextBody = append && current.body ? current.body + '\n' + body : body
  const nextRev = (target.rev || 0) + 1
  target.rev = nextRev
  target.sectionState[secName] = {
    body: nextBody,
    rev: nextRev,
    author: cleanAuthor,
    updatedAt: now,
  }
  target.revisions.push({
    rev: nextRev,
    section: secName,
    body: nextBody,
    author: cleanAuthor,
    at: now,
    ...(request ? { request } : {}),
  })
  // Keep flat posts log synced for legacy readers & UI timeline
  target.posts.push({
    id: randomUUID(),
    author: cleanAuthor,
    text: body,
    section: secName,
    rev: nextRev,
    at: now,
  })
  // Cap history arrays reasonably to avoid unbounded growth
  if (target.revisions.length > 2000) target.revisions = target.revisions.slice(-2000)

  const receipt = {
    ok: true,
    document: doc.id,
    section: secName,
    rev: nextRev,
    body: nextBody,
    author: cleanAuthor,
    updatedAt: now,
  }
  if (request !== undefined) {
    target.requests[request] = {
      hash: digest({ section: secName, body, append: !!append }),
      receipt,
    }
    const keys = Object.keys(target.requests)
    if (keys.length > 500) {
      for (const k of keys.slice(0, keys.length - 500)) delete target.requests[k]
    }
  }
  return receipt
}

function ackDocument(team, { document = team.id, actor, through } = {}) {
  const doc = documentFor(team, document)
  const target = doc._owner || doc
  ensureBoardFields(target)
  requireTeam(typeof actor === 'string' && actor.trim(), 'invalid_actor')
  requireTeam(Number.isSafeInteger(through) && through >= 0, 'invalid_through_rev')
  const clamped = Math.min(through, target.rev || 0)
  target.acks[actor] = Math.max(target.acks[actor] || 0, clamped)
  return { ok: true, document: doc.id, actor, through: target.acks[actor], latestRev: target.rev || 0 }
}

function boardUnreadCount(doc, actor = '') {
  if (!doc || typeof doc !== 'object') return 0
  const acked = (doc.acks && actor && Number.isSafeInteger(doc.acks[actor]) ? doc.acks[actor] : 0)
  const revs = Array.isArray(doc.revisions) ? doc.revisions : []
  if (revs.length > 0) {
    return revs.filter((r) => r.rev > acked && (!actor || r.author !== actor)).length
  }
  const posts = Array.isArray(doc.posts) ? doc.posts : []
  return acked > 0 ? Math.max(0, posts.length - acked) : posts.length
}

function exportBoardMarkdown(team, documentId = team.id) {
  const doc = documentFor(team, documentId)
  const lines = [
    `# ${doc.title}`,
    '',
    `- **Group**: ${team.title}`,
    `- **Document ID**: \`${doc.id}\``,
    `- **Revision**: rev ${doc.rev || 0}`,
    '',
  ]
  const sectionNames =
    doc.sections && doc.sections.length
      ? doc.sections
      : Object.keys(doc.sectionState || {})
  if (sectionNames.length) {
    for (const sec of sectionNames) {
      const st = doc.sectionState?.[sec]
      lines.push(`## ${sec}${st ? ` (rev ${st.rev})` : ''}`)
      if (st?.author) {
        lines.push(`> _Updated by ${st.author} at ${new Date(st.updatedAt).toISOString()}_`)
        lines.push('')
      }
      if (st?.body) {
        lines.push(st.body)
      } else {
        const secPosts = (doc.posts || []).filter((p) => p.section === sec)
        if (secPosts.length) {
          for (const p of secPosts) {
            lines.push(`- **${p.author}** (${new Date(p.at).toISOString()}): ${p.text}`)
          }
        } else {
          lines.push('_Empty_')
        }
      }
      lines.push('')
    }
  }
  const unsectioned = (doc.posts || []).filter((p) => !p.section)
  if (unsectioned.length) {
    lines.push('## Updates')
    lines.push('')
    for (const p of unsectioned) {
      lines.push(`- **${p.author}** (${new Date(p.at).toISOString()}): ${p.text}`)
    }
    lines.push('')
  }
  return lines.join('\n')
}

function digest(value) {
  return createHash('sha256')
    .update(
      JSON.stringify(value, (_, v) =>
        record(v)
          ? Object.fromEntries(
              Object.keys(v)
                .sort()
                .map((k) => [k, v[k]]),
            )
          : v,
      ),
    )
    .digest('hex')
}

// ─── Cross-Machine Peer Messaging Coordinator (`jarvis_team` + `doc_*`) ──────

function hostDisplayLabel(host) {
  if (!host) return 'local'
  return (host.user ? host.user + '@' : '') + host.host + (host.port ? ':' + host.port : '')
}

function createPeerCoordinator({
  store,
  boards,
  saveBoards,
  running = new Map(),
  deliverMessage = null,
}) {
  const waiters = new Map() // receiptKey -> Set<resolve>

  function receiptStoreKey(groupId) {
    return 'peer.receipts.' + groupId
  }

  function loadReceipts(groupId) {
    return store.get(receiptStoreKey(groupId), {}) || {}
  }

  function saveReceipts(groupId, map) {
    // Keep last 400 receipts per group
    const entries = Object.entries(map)
    const trimmed =
      entries.length > 400 ? Object.fromEntries(entries.slice(entries.length - 400)) : map
    store.put(receiptStoreKey(groupId), trimmed)
  }

  function receiptKey(groupId, senderId, requestId) {
    return digest([groupId, senderId, requestId])
  }

  function resolveGroupForSender(senderChat) {
    requireTeam(
      senderChat && !senderChat.archived && !senderChat.mobile && senderChat.board,
      'unauthorized_peer_group',
    )
    const all = boards()
    const group = all.find((b) => b.id === senderChat.board)
    requireTeam(group, 'unknown_peer_group')
    return { all, group }
  }

  // Cross-machine membership: local host + ANY number of remote SSH servers can
  // coexist in the same group with zero collaborationHost mismatch rejection!
  function groupMembers(groupId) {
    return store
      .list()
      .filter((c) => c.board === groupId && !c.archived && !c.mobile)
      .map((c) => ({
        id: c.id,
        name: c.title || c.agent,
        agent: c.agent,
        provider: c.agent,
        kind: c.host ? 'remote_ssh' : 'local',
        host: hostDisplayLabel(c.host),
        status: running.has(c.id) ? 'running' : 'ready',
      }))
  }

  function completeReceipt(groupId, senderId, requestId, { status = 'done', reply = '', error = '' } = {}) {
    const all = loadReceipts(groupId)
    const key = receiptKey(groupId, senderId, requestId)
    const rec = all[key]
    if (!rec) return null
    rec.status = status
    if (reply) rec.reply = String(reply).slice(0, 16384)
    if (error) rec.error = String(error).slice(0, 1024)
    rec.updated_at = Date.now()
    saveReceipts(groupId, all)
    if (status !== 'queued' && status !== 'running') {
      const set = waiters.get(key)
      if (set) {
        waiters.delete(key)
        for (const resolve of set) resolve(rec)
      }
    }
    return rec
  }

  async function handlePeerTool(senderChat, toolName, args = {}) {
    const { all, group } = resolveGroupForSender(senderChat)

    // Support direct board_read / board_post aliases for backward compatibility
    if (toolName === 'board_read') {
      return readDocument(group, args)
    }
    if (toolName === 'board_post') {
      const doc = documentFor(group, args.document, args.section)
      const target = doc._owner || doc
      ensureBoardFields(target)
      requireTeam(typeof args.text === 'string' && args.text.trim(), 'invalid_post')
      target.posts.push({
        id: randomUUID(),
        author: senderChat.title || senderChat.agent,
        text: args.text.trim(),
        at: Date.now(),
        ...(args.section !== undefined ? { section: args.section } : {}),
      })
      saveBoards(all)
      return { saved: true }
    }

    validatePeerToolCall(toolName, args)

    if (toolName === 'doc_list') {
      return {
        group_id: group.id,
        boards: documents(group).map((d) => ({
          id: d.id,
          title: d.title,
          sections: d.sections,
          rev: d.rev || 0,
          unread: boardUnreadCount(d, senderChat.id),
        })),
      }
    }

    if (toolName === 'doc_read') {
      let opts = {}
      if (args.message) {
        try {
          opts = JSON.parse(args.message)
        } catch {
          throw Object.assign(Error('invalid_json_message'), { code: 'invalid_json_message' })
        }
      }
      return readDocument(group, {
        document: args.target,
        after: opts.after,
        section: opts.section,
      })
    }

    if (toolName === 'doc_update') {
      let opts
      try {
        opts = JSON.parse(args.message)
      } catch {
        throw Object.assign(Error('invalid_json_message'), { code: 'invalid_json_message' })
      }
      const res = updateSection(group, {
        document: args.target,
        section: opts.section,
        base: opts.base,
        body: opts.body,
        append: opts.append === true,
        author: senderChat.title || senderChat.agent,
        request: args.request,
      })
      if (!res.replayed) saveBoards(all)
      return res
    }

    if (toolName === 'doc_ack') {
      let opts
      try {
        opts = JSON.parse(args.message)
      } catch {
        throw Object.assign(Error('invalid_json_message'), { code: 'invalid_json_message' })
      }
      const res = ackDocument(group, {
        document: args.target,
        actor: senderChat.id,
        through: opts.through,
      })
      saveBoards(all)
      return res
    }

    // toolName === 'jarvis_team'
    const action = args.action
    if (action === 'list') {
      return {
        group_id: group.id,
        group_name: group.title,
        self: senderChat.id,
        members: groupMembers(group.id),
      }
    }

    const requestId = args.request
    requireTeam(
      typeof requestId === 'string' && requestId.trim() && Buffer.byteLength(requestId, 'utf8') <= 128,
      'invalid_request_id',
    )
    const receipts = loadReceipts(group.id)
    const rKey = receiptKey(group.id, senderChat.id, requestId)

    if (action === 'send') {
      requireTeam(
        typeof args.message === 'string' &&
          args.message.trim() &&
          Buffer.byteLength(args.message, 'utf8') <= 8192,
        'invalid_peer_message',
      )
      const targetChat = store
        .list()
        .find((c) => c.id === args.target && c.board === group.id && !c.archived && !c.mobile)
      requireTeam(targetChat && targetChat.id !== senderChat.id, 'unknown_peer_target')

      const plan = digest({ target: targetChat.id, message: args.message })
      const prior = receipts[rKey]
      if (prior) {
        if (prior.plan !== plan) {
          throw Object.assign(Error('request_id_conflict'), { code: 'request_id_conflict' })
        }
        return {
          ok: true,
          receipt_id: prior.request,
          status: prior.status,
          target: prior.to,
          reply: prior.reply || '',
          replayed: true,
        }
      }

      const now = Date.now()
      const rec = {
        request: requestId,
        plan,
        group_id: group.id,
        from: senderChat.id,
        from_name: senderChat.title || senderChat.agent,
        from_host: hostDisplayLabel(senderChat.host),
        to: targetChat.id,
        to_name: targetChat.title || targetChat.agent,
        to_host: hostDisplayLabel(targetChat.host),
        message: args.message,
        status: 'queued',
        reply: '',
        created_at: now,
        updated_at: now,
      }
      receipts[rKey] = rec
      saveReceipts(group.id, receipts)

      if (typeof deliverMessage === 'function') {
        const resolveReceipt = (update) =>
          completeReceipt(group.id, senderChat.id, requestId, update)
        try {
          const outcome = deliverMessage(targetChat, rec, resolveReceipt)
          if (outcome && typeof outcome.then === 'function') {
            // Dispatch asynchronously so `send` returns immediately with a
            // receipt instead of blocking against peer_mcp.py's 65s timeout.
            outcome.then(
              (settled) => {
                if (settled && typeof settled === 'object' && settled.status) {
                  resolveReceipt(settled)
                }
              },
              (err) => {
                resolveReceipt({
                  status: 'failed',
                  error: err?.message || 'delivery_failed',
                })
              },
            )
          } else if (outcome && typeof outcome === 'object' && outcome.status) {
            resolveReceipt(outcome)
          }
        } catch (err) {
          resolveReceipt({
            status: 'failed',
            error: err?.message || 'delivery_failed',
          })
        }
      }

      const latest = loadReceipts(group.id)[rKey] || rec
      return {
        ok: true,
        receipt_id: latest.request,
        status: latest.status,
        target: latest.to,
        to_host: latest.to_host,
        reply: latest.reply || '',
      }
    }

    // action === 'check' || action === 'wait'
    const existing = receipts[rKey]
    requireTeam(existing && existing.to === args.target, 'unknown_receipt')
    if (action === 'wait' && (existing.status === 'queued' || existing.status === 'running')) {
      const timeoutMs = Number.isFinite(args._timeoutMs) ? args._timeoutMs : 15000
      const updated = await new Promise((resolve) => {
        let bucket = waiters.get(rKey)
        if (!bucket) {
          bucket = new Set()
          waiters.set(rKey, bucket)
        }
        const timer = setTimeout(() => {
          bucket.delete(done)
          if (!bucket.size) waiters.delete(rKey)
          resolve(loadReceipts(group.id)[rKey] || existing)
        }, timeoutMs)
        const done = (rec) => {
          clearTimeout(timer)
          resolve(rec)
        }
        bucket.add(done)
      })
      return {
        ok: true,
        receipt_id: updated.request,
        status: updated.status,
        target: updated.to,
        reply: updated.reply || '',
        error: updated.error || '',
        updated_at: updated.updated_at,
      }
    }

    return {
      ok: true,
      receipt_id: existing.request,
      status: existing.status,
      target: existing.to,
      reply: existing.reply || '',
      error: existing.error || '',
      updated_at: existing.updated_at,
    }
  }

  return {
    handlePeerTool,
    listMembers: (senderChat) => {
      const { group } = resolveGroupForSender(senderChat)
      return groupMembers(group.id)
    },
    completeReceipt,
    getReceipts: (groupId) => Object.values(loadReceipts(groupId)),
  }
}

// ─── Home Team Management (`work_team`) ──────────────────────────────────────

function createTeams({ store, boards, create, changed, workTargetId, busy, running }) {
  function ownerFor(c) {
    const owner = store.chat(c.id)
    requireTeam(
      !c.mobile &&
        !c.work &&
        !owner.mobile &&
        !owner.work &&
        !owner.archived &&
        !owner.host &&
        !busy(owner.id),
      'inactive',
    )
    return owner
  }
  function membersOf(group, rows) {
    return rows.filter((c) => c.parent === group.ownerParent && c.board === group.id && c.work && !c.mobile)
  }
  function connectedHost(c) {
    if (!c.host) return null
    try {
      return savedHost(store, c.host)
    } catch {
      return null
    }
  }
  function memberStatus(c) {
    if (c.archived) return 'archived'
    if (c.host && !connectedHost(c)) return 'unavailable'
    if (running.has(c.id)) return 'running'
    if (c.assignment) return 'assigned'
    if (
      !c.teamMember ||
      c.draft ||
      c.draftAttachments?.length ||
      c.queue?.length ||
      c.sessionId ||
      c.goal ||
      c.access !== 'read' ||
      store.history(c.id, undefined, 1).length
    )
      return 'in_use'
    return 'ready'
  }
  function summary(group, rows) {
    const members = membersOf(group, rows).map((c) => {
      const host = connectedHost(c)
      return {
        id: c.id,
        name: c.title,
        display_name: c.title,
        provider: c.agent,
        agent: c.agent,
        kind: c.host ? 'remote_ssh' : 'local',
        memory_scope: c.scope === 'none' ? 'off' : c.scope,
        status: memberStatus(c),
        ...(host ? { server_id: workTargetId(host) } : {}),
      }
    })
    return {
      id: group.id,
      team: group.id,
      name: group.title,
      status: 'ready',
      failures: [],
      board: group.id,
      members,
      boards: documents(group).map(({ id, title, sections: secs, rev }) => ({
        id,
        title,
        sections: secs,
        rev: rev || 0,
      })),
    }
  }
  function provision(owner, group, spec) {
    only(spec, Object.keys(memberFields))
    const client = spec.agent ?? spec.provider ?? 'codex'
    requireTeam(
      clients.includes(client) &&
        (!Object.hasOwn(spec, 'agent') || spec.agent === client) &&
        (!Object.hasOwn(spec, 'provider') || spec.provider === client),
      'invalid_agent',
    )
    requireTeam(
      spec.memory_scope === undefined || ['work', 'off'].includes(spec.memory_scope),
      'invalid_scope',
    )
    const title = spec.display_name === undefined ? client : label(spec.display_name)
    let host = null,
      cwd = '',
      scope = 'none'
    if (Object.hasOwn(spec, 'server_id')) {
      requireTeam(
        typeof spec.server_id === 'string' &&
          spec.server_id &&
          client !== 'dsh' &&
          (!Object.hasOwn(spec, 'kind') || spec.kind === 'remote_ssh'),
        'remote_unavailable',
      )
      const selected = store.prefs().hosts.find((h) => workTargetId(h) === spec.server_id)
      requireTeam(selected, 'remote_unavailable')
      host = savedHost(store, selected)
      requireTeam(
        (spec.directory === undefined || spec.directory === host.cwd) && spec.memory_scope !== 'work',
        'invalid_remote_scope',
      )
    } else {
      requireTeam(spec.kind === undefined || ['local', 'work'].includes(spec.kind), 'server_required')
      if (spec.directory !== undefined) {
        requireTeam(
          owner.cwd &&
            spec.directory === owner.cwd &&
            path.isAbsolute(owner.cwd) &&
            !/^[\\/]{2}/.test(owner.cwd),
          'directory_not_authorized',
        )
        cwd = owner.cwd
      }
      if (spec.memory_scope === 'work') {
        requireTeam(['work', 'all'].includes(owner.scope), 'invalid_scope')
        scope = 'work'
      }
    }
    return create({
      work: true,
      parent: owner.id,
      board: group.id,
      title,
      agent: client,
      scope,
      access: 'read',
      cwd,
      host,
    })
  }
  function team(c, args) {
    const owner = ownerFor(c)
    requireTeam(record(args) && actions.includes(args.action), 'unsupported_team_action')
    const action = args.action
    if (action === 'list') {
      only(args, ['action'])
      const rows = store.list()
      return {
        items: boards()
          .filter((b) => b.ownerParent === owner.id)
          .map((b) => summary(b, rows)),
      }
    }
    const allowed = {
      create: ['name', 'board_title', 'members', 'sections'],
      add_member: ['team', ...Object.keys(memberFields)],
      rename: ['team', 'name'],
      rename_member: ['team', 'member', 'display_name'],
      remove_member: ['team', 'member'],
      create_board: ['team', 'title', 'board_title', 'sections'],
    }
    only(args, ['action', 'request_id', ...allowed[action]])
    const request = args.request_id
    requireTeam(
      typeof request === 'string' && request.trim() && Buffer.byteLength(request) <= 128,
      'missing_request_id',
    )
    const key = digest(request)
    const plan = digest(args)
    const result = store.transaction(() => {
      const prior = store.teamReceipt(owner.id, key)
      if (prior) requireTeam(prior.plan === plan, 'request_id_conflict')
      const all = boards()
      let group = all.find((b) => b.id === (prior?.team ?? args.team) && b.ownerParent === owner.id)
      if (prior) {
        if (!group) return { id: prior.team, status: 'removed', replayed: true }
        return { ...summary(group, store.list()), ...prior.receipt, replayed: true }
      }
      const receipt = {}
      if (action === 'create') {
        const title = label(args.name)
        group = {
          id: randomUUID(),
          title,
          ownerParent: owner.id,
          posts: [],
          boardTitle: args.board_title === undefined ? title : label(args.board_title),
          sections: sections(args.sections),
          rev: 0,
          sectionState: {},
          revisions: [],
          acks: {},
          requests: {},
          documents: [],
        }
        all.unshift(group)
        store.put('boards', all)
      }
      requireTeam(group, 'owner_required')
      if (action === 'create' || action === 'add_member') {
        const spec = Object.fromEntries(Object.entries(args).filter(([k]) => Object.hasOwn(memberFields, k)))
        const specs = action === 'create' ? (args.members === undefined ? [] : args.members) : [spec]
        requireTeam(
          Array.isArray(specs) &&
            specs.length <= 24 &&
            membersOf(group, store.list()).length + specs.length <= 24,
          'invalid_member_or_capacity',
        )
        const created = Array.from(specs, (v) => provision(owner, group, v).id)
        if (action === 'add_member') receipt.member = created[0]
      } else if (action === 'rename') group.title = label(args.name)
      else if (action === 'create_board') {
        requireTeam(!(args.title !== undefined && args.board_title !== undefined), 'invalid_team_arguments')
        const doc = addDocument(group, args.title ?? args.board_title ?? group.title, args.sections)
        receipt.document = doc.id
      } else {
        const member = membersOf(group, store.list()).find((c) => c.id === args.member)
        requireTeam(member && !member.archived, 'member_unavailable')
        requireTeam(!running.has(member.id) && !busy(member.id) && !member.queue?.length, 'member_busy')
        if (action === 'rename_member') member.title = label(args.display_name)
        else {
          requireTeam(!member.goal || ['complete', 'cleared'].includes(member.goal.status), 'member_busy')
          member.board = ''
          delete member.teamMember
          delete member.sessionId
          member.contextStart = store.history(member.id, undefined, 1)[0]?.seq || 0
        }
        store.save(member)
        receipt.member = member.id
      }
      if (action !== 'create' && action !== 'add_member') store.put('boards', all)
      store.saveTeamReceipt(owner.id, key, { plan, team: group.id, receipt })
      return { ...summary(group, store.list()), ...receipt }
    })
    if (!result.replayed) changed()
    return result
  }
  function taskMember(c, args) {
    const owner = ownerFor(c)
    const group = boards().find((b) => b.id === args.board && b.ownerParent === owner.id)
    requireTeam(group, 'owner_required')
    const member = membersOf(group, store.list()).find((r) => r.id === args.member)
    requireTeam(member && memberStatus(member) === 'ready' && !busy(member.id), 'member_unavailable')
    requireTeam(args.agent === member.agent && args.title === member.title, 'member_changed')
    if (member.host) {
      const host = connectedHost(member)
      requireTeam(
        host &&
          args.server_id === workTargetId(host) &&
          isDeepStrictEqual(host, member.host) &&
          member.scope === 'none',
        'remote_unavailable',
      )
    } else {
      requireTeam(args.server_id === undefined && (!member.cwd || member.cwd === owner.cwd), 'member_changed')
      requireTeam(
        member.scope === 'none' || (member.scope === 'work' && ['all', 'work'].includes(owner.scope)),
        'invalid_scope',
      )
    }
    return member
  }
  return { team, taskMember, ownerFor }
}

module.exports = {
  teamTool,
  peerToolDefinitions,
  createTeams,
  createPeerCoordinator,
  addDocument,
  documentFor,
  readDocument,
  updateSection,
  ackDocument,
  boardUnreadCount,
  exportBoardMarkdown,
  label,
}
