'use strict'
// Local projections matching the Codex, local_agents and DSH connector
// formats. This module runs only in the short-lived catalog worker.
const fs = require('node:fs')
const path = require('node:path')
const { DatabaseSync } = require('node:sqlite')
const { zstdDecompressSync } = require('node:zlib')
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i
const valid = (id) => typeof id === 'string' && uuid.test(id)
const modelPart = /^[a-zA-Z0-9][a-zA-Z0-9_.:+-]{0,127}$/
const maximum = 64 * 1024 * 1024
const decoder = new TextDecoder('utf-8', { fatal: true })
function requireValid(ok, code = 'desktop_changed') {
  if (!ok) throw Error(code)
}
function parse(raw) {
  try {
    return JSON.parse(raw)
  } catch {
    return null
  }
}
function stamp(raw) {
  let n =
    typeof raw === 'number'
      ? raw
      : typeof raw === 'string'
        ? /^\d+$/.test(raw)
          ? Number(raw)
          : Date.parse(raw)
        : 0
  if (n > 0 && n < 1e11) n *= 1000
  return n > 0 && n < 8.64e15 ? Math.floor(n) : 0
}
function clean(value) {
  if (typeof value !== 'string' || value.includes('\0')) return ''
  return value
    .trim()
    .replace(
      /\s*\[Jarvis (JVR-[0-9A-Fa-f-]{36})\] End the final reply with a separate line containing exactly \1\.\s*$/,
      '',
    )
    .replace(/(^|\n)JVR-[0-9A-Fa-f-]{36}\s*$/, '')
    .replace(
      /(?:bearer\s+|(?:password|api[_-]?key|token|secret)["']?\s*[:=]\s*["']?)[^\s"']+|(?:sk-|ghp_|github_pat_)[\w-]{12,}|data:[^\s,]+;base64,[\w+/=]+|(?<!\w)[a-zA-Z0-9+/]{512,}={0,2}/gi,
      '[redacted]',
    )
    .trim()
}
function title(raw, fallback) {
  return clean(raw).split('[Jarvis JVR-')[0].replace(/\s+/g, ' ').slice(0, 100).trim() || fallback
}
function hidden(row) {
  return (
    !row ||
    typeof row !== 'object' ||
    !!(
      (row.hidden && row.hidden !== '0') ||
      row.isHidden ||
      row.isMeta ||
      row.isSidechain ||
      row.isCompactSummary ||
      row.isApiErrorMessage ||
      row.isVirtual ||
      row.isPrivate ||
      row.is_private ||
      row.subagent_row ||
      row.isSubagent ||
      row.parentThreadId ||
      row.parent_thread_id ||
      row.attachedToThreadId ||
      row.ephemeral ||
      (row.archived && row.archived !== '0') ||
      row.isArchived ||
      ['analysis', 'commentary', 'reasoning'].includes(row.phase)
    )
  )
}
function text(content, codex = false) {
  if (Array.isArray(content))
    content = content
      .filter(
        (x) =>
          !hidden(x) &&
          typeof x.text === 'string' &&
          (x.type === 'text' || (codex && ['input_text', 'output_text'].includes(x.type))),
      )
      .map((x) => x.text)
      .join('\n')
  const value = clean(content)
  return /^(?:<environment_context>|<permissions instructions>|# AGENTS\.md instructions for |<turn_aborted>|<system-reminder>|<local-command-caveat>|<local-command-stdout>)/.test(
    value,
  )
    ? ''
    : value
}
function authorized(row, account) {
  if (!row || typeof row !== 'object') return false
  for (const key of ['account_id', 'accountId', 'accountID', 'ownerAccountId', 'account']) {
    const current = row[key]
    if (current == null || current === '') continue
    const id = typeof current === 'object' ? current.id : current
    if (!account || id !== account) return false
  }
  return true
}
function stat(file) {
  try {
    return fs.lstatSync(file, { bigint: true })
  } catch (e) {
    if (['ENOENT', 'ENOTDIR'].includes(e.code)) return null
    throw e
  }
}
function regular(info) {
  return !!info && info.isFile() && !info.isSymbolicLink() && info.nlink === 1n
}
function identity(info) {
  return [info.dev, info.ino, info.birthtimeNs].join(':')
}
function verifyPath(file) {
  const parts = []
  for (let p = file; path.dirname(p) !== p; p = path.dirname(p)) parts.push(p)
  for (const p of parts.reverse()) {
    const info = stat(p)
    requireValid(info, 'desktop_missing')
    if (info.isSymbolicLink()) {
      if (
        process.platform === 'darwin' &&
        ['/tmp', '/var'].includes(p) &&
        fs.realpathSync(p) === '/private' + p
      )
        continue
      throw Error('desktop_unavailable')
    }
    if (p !== file) requireValid(info.isDirectory(), 'desktop_unavailable')
  }
}
function dirs(root) {
  const info = stat(root)
  if (!info || !info.isDirectory() || info.isSymbolicLink()) return []
  return fs
    .readdirSync(root, { withFileTypes: true })
    .filter((e) => !e.name.startsWith('.') && !e.isSymbolicLink())
}
function openFile(file) {
  verifyPath(file)
  const info = stat(file)
  requireValid(regular(info))
  const fd = fs.openSync(file, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0))
  const live = fs.fstatSync(fd, { bigint: true })
  if (!regular(live) || identity(live) !== identity(info)) {
    fs.closeSync(fd)
    throw Error('desktop_changed')
  }
  return { fd, info }
}
function decompress(bytes) {
  const blocks = []
  let size = 0,
    offset = 0
  while (offset < bytes.length) {
    requireValid(size < maximum, 'desktop_unavailable')
    const data = zstdDecompressSync(bytes.subarray(offset), { info: true, maxOutputLength: maximum - size })
    requireValid(data.engine.bytesWritten > 0, 'desktop_unavailable')
    size += data.buffer.length
    offset += data.engine.bytesWritten
    blocks.push(data.buffer)
  }
  return Buffer.concat(blocks)
}
// Stream uncompressed rollouts, including files larger than the history
// return limit. Never concatenate an unbounded JSONL record.
function* lines(file, strict = false) {
  const { fd, info } = openFile(file)
  try {
    const compressed = /\.zst(?:d)?$/.test(file)
    if (compressed) requireValid(info.size <= BigInt(maximum), 'desktop_unavailable')
    const chunk = compressed ? decompress(fs.readFileSync(fd)) : Buffer.alloc(256 * 1024)
    let tail = Buffer.alloc(0),
      pos = 0,
      skip = false
    while (true) {
      const n = compressed ? (pos ? 0 : chunk.length) : fs.readSync(fd, chunk, 0, chunk.length, pos)
      if (!n) break
      pos += n
      const bytes = tail.length ? Buffer.concat([tail, chunk.subarray(0, n)]) : chunk.subarray(0, n)
      let first = 0,
        end
      while ((end = bytes.indexOf(10, first)) !== -1) {
        if (!skip && end - first <= 16 * 1024 * 1024) {
          const raw = bytes.subarray(first, end)
          const item = parse(raw)
          if (strict && !item && raw.toString().trim()) throw Error('desktop_unavailable')
          if (item) yield item
        } else if (strict) throw Error('desktop_unavailable')
        skip = false
        first = end + 1
      }
      if (bytes.length - first > 16 * 1024 * 1024) skip = true
      tail = skip ? Buffer.alloc(0) : Buffer.from(bytes.subarray(first))
    }
    const last = parse(tail)
    if (strict && (skip || (!last && tail.toString().trim()))) throw Error('desktop_unavailable')
    if (last) yield last
  } finally {
    fs.closeSync(fd)
    const after = stat(file)
    requireValid(
      regular(after) &&
        identity(after) === identity(info) &&
        after.mtimeNs === info.mtimeNs &&
        after.size === info.size,
    )
  }
}
// A corrupt or concurrently replaced log cannot supply a trusted header.
// Omit that candidate and keep other local projects available.
function headerOf(file, strict = false) {
  try {
    for (const row of lines(file, strict)) return row
  } catch {}
}
function fields(db, table) {
  return new Set(
    db
      .prepare('PRAGMA table_info(' + table + ')')
      .all()
      .map((x) => x.name),
  )
}
function project(db, table, keys) {
  const known = fields(db, table)
  return (keys + ' accountId ownerAccountId account')
    .split(' ')
    .filter((k) => known.has(k))
    .map((k) => '"' + k + '"')
    .join(',')
}
function database(file, dbs) {
  verifyPath(file)
  const info = stat(file)
  requireValid(regular(info), 'desktop_unavailable')
  for (const suffix of ['-wal', '-shm', '-journal']) {
    const side = stat(file + suffix)
    requireValid(!side || regular(side), 'desktop_unavailable')
  }
  const db = new DatabaseSync(file, { readOnly: true, allowExtension: false })
  dbs.push({ db, file, identity: identity(info) })
  db.exec(
    'PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA busy_timeout=800; BEGIN;',
  )
  return db
}
function collector() {
  const rows = []
  let bytes = 0
  function add(key, role, content, at) {
    if (!content || !['user', 'assistant'].includes(role)) return
    bytes += Buffer.byteLength(content)
    requireValid(bytes <= maximum && rows.length < 200000, 'desktop_unavailable')
    rows.push({ key, role, content, at: stamp(at) || null })
  }
  return { rows, add }
}
function codexMessage(o, kind = o?.type) {
  if (hidden(o) || (o.type && o.type !== kind && o.type !== 'message')) return null
  let role, body
  if (kind === 'message') {
    role = o.role
    body = o.content
  } else if (['userMessage', 'user_message'].includes(kind)) {
    role = 'user'
    body = o.content ?? o.message
  } else if (['agentMessage', 'agent_message'].includes(kind)) {
    role = 'assistant'
    body = o.text ?? o.message ?? o.content
  }
  if (!['user', 'assistant'].includes(role) || (o.role && o.role !== role)) return null
  const content = text(body, true)
  return content ? { role, content } : null
}
function codex(s, add, db, folder, canonical) {
  const files = dirs(s.profile)
  const latest = (name) =>
    files
      .filter(
        (e) =>
          e.isFile() && e.name.startsWith(name + '_') && /^\d+\.sqlite$/.test(e.name.slice(name.length + 1)),
      )
      .sort((a, b) => b.name.localeCompare(a.name, 'en', { numeric: true }))[0]?.name
  const state = latest('state'),
    history = latest('thread_history')
  const allowed = (meta) =>
    !hidden(meta) &&
    authorized(meta, s.account) &&
    meta.canAcceptDirectInput !== false &&
    (!meta.originator || meta.originator === 'Codex Desktop') &&
    (!meta.model_provider || meta.model_provider === 'openai') &&
    (!meta.modelProvider || meta.modelProvider === 'openai') &&
    ['vscode', 'appserver', 'app_server'].includes(String(meta.source).toLowerCase())
  const entries = new Map()
  if (state) {
    const index = db(path.join(s.profile, state))
    const columns = project(
      index,
      'threads',
      'id cwd title name updated_at updated_at_ms created_at archived source model_provider originator account_id parent_thread_id attachedToThreadId hidden ephemeral is_private',
    )
    for (const r of index.prepare('SELECT ' + columns + ' FROM threads').iterate()) {
      if (!valid(r.id) || !allowed(r) || !folder(r.cwd)) continue
      entries.set(r.id, {
        ...r,
        cwd: folder(r.cwd),
        updated: stamp(r.updated_at_ms || r.updated_at || r.created_at),
      })
    }
  }
  const store = history ? db(path.join(s.profile, history)) : null
  const columns =
    store &&
    project(
      store,
      'thread_items',
      'rollout_ordinal item_type created_at_ms item_json hidden phase account_id',
    )
  const readLog = (file, meta, result) => {
    const canonicalRoles = new Set(),
      mirrors = collector()
    let matched = false,
      n = 0
    for (const row of lines(file)) {
      const payload = row.payload
      if (row.type === 'session_meta') {
        requireValid(
          !matched &&
            payload?.id === meta.id &&
            canonical(folder(payload.cwd)) === canonical(meta.cwd) &&
            allowed(payload),
        )
        matched = true
      } else if (
        matched &&
        ['response_item', 'event_msg'].includes(row.type) &&
        !hidden(row) &&
        authorized(row, s.account) &&
        authorized(payload, s.account)
      ) {
        if (row.type === 'response_item' && payload.type === 'message') canonicalRoles.add(payload.role)
        if (
          (payload.thread_id && payload.thread_id !== meta.id) ||
          (payload.threadId && payload.threadId !== meta.id)
        )
          continue
        const visible = codexMessage(payload)
        if (!visible) continue
        const target = row.type === 'response_item' ? result : mirrors
        if (target === result) canonicalRoles.add(visible.role)
        target.add(n++, visible.role, visible.content, row.timestamp)
      }
    }
    requireValid(matched)
    for (const line of mirrors.rows) if (!canonicalRoles.has(line.role)) result.rows.push(line)
    result.rows.sort((a, b) => a.key - b.key)
  }
  function discover(dir, depth = 0) {
    for (const item of dirs(dir)) {
      const file = path.join(dir, item.name)
      if (item.isDirectory() && depth < 3 && /^\d{1,4}$/.test(item.name)) discover(file, depth + 1)
      if (!item.isFile() || !/^rollout-.*\.jsonl(?:\.zst)?$/.test(item.name)) continue
      const uid = item.name.match(/([a-f\d-]{36})\.jsonl/i)?.[1]
      if (!valid(uid) || (state && !entries.has(uid))) continue
      const info = stat(file)
      if (!regular(info)) continue
      const meta = entries.get(uid)
      if (!meta) {
        const header = headerOf(file)
        const r = header?.payload
        if (header?.type !== 'session_meta' || r?.id !== uid || !allowed(r) || !folder(r.cwd)) continue
        entries.set(uid, { ...r, cwd: folder(r.cwd), updated: Number(info.mtimeMs), file })
      } else if (meta.file) meta.duplicate = true
      else meta.file = file
    }
  }
  discover(path.join(s.profile, 'sessions'))
  for (const r of entries.values()) {
    if (r.duplicate || (!store && !r.file)) continue
    const attrs = {
      native: r.id,
      cwd: r.cwd,
      title: title(r.name || r.title, 'Codex'),
      updated: r.updated || 0,
      binding: r.file ? identity(stat(r.file)) : null,
    }
    add(attrs, () => {
      const result = collector()
      let found = false
      if (store) {
        const stmt = store.prepare(
          'SELECT ' +
            columns +
            " FROM thread_items WHERE thread_id=? AND item_type IN ('userMessage','agentMessage') ORDER BY rollout_ordinal",
        )
        for (const row of stmt.iterate(r.id)) {
          found = true
          const item = parse(row.item_json)
          if (
            hidden(row) ||
            !authorized(row, s.account) ||
            !authorized(item, s.account) ||
            (item.threadId && item.threadId !== r.id) ||
            (item.thread_id && item.thread_id !== r.id)
          )
            continue
          const msg = codexMessage(item, row.item_type)
          if (msg) result.add(row.rollout_ordinal, msg.role, msg.content, row.created_at_ms)
        }
      }
      if (!found && r.file) readLog(r.file, r, result)
      return result.rows
    })
  }
}

function claude(s, add, folder, canonical) {
  for (const dir of dirs(s.profile)) {
    if (!dir.isDirectory() || dir.name === 'subagents') continue
    const project = path.join(s.profile, dir.name)
    for (const entry of dirs(project)) {
      if (!entry.isFile() || !entry.name.endsWith('.jsonl')) continue
      const native = entry.name.slice(0, -6)
      if (!valid(native)) continue
      const file = path.join(project, entry.name)
      const info = stat(file)
      if (!regular(info)) continue
      const attrs = { native, updated: Number(info.mtimeMs), binding: identity(info) }
      const visible = (item) => {
        if (
          !['user', 'assistant'].includes(item.type) ||
          hidden(item) ||
          hidden(item.message) ||
          item.type !== item.message.role ||
          item.sessionId !== native
        )
          return ''
        if (!authorized(item, s.account) || !authorized(item.message, s.account)) return ''
        return text(item.message.content)
      }
      for (const item of lines(file)) {
        const body = visible(item)
        if (!body) continue
        attrs.cwd = folder(item.cwd)
        attrs.title = title(item.type === 'user' ? body : '', 'Claude Code')
        break
      }
      if (!attrs.cwd) continue
      add(attrs, () => {
        const result = collector()
        let n = 0
        for (const item of lines(file)) {
          const body = visible(item)
          if (!body) continue
          requireValid(!item.cwd || canonical(folder(item.cwd)) === canonical(attrs.cwd))
          result.add(n++, item.type, body, item.timestamp)
        }
        requireValid(result.rows.length)
        return result.rows
      })
    }
  }
}

function dsh(s, add, folder, canonical) {
  for (const project of dirs(s.profile)) {
    if (!project.isDirectory()) continue
    const parent = path.join(s.profile, project.name)
    for (const dir of dirs(parent)) {
      const native = dir.name
      if (!dir.isDirectory() || !valid(native.replace(/^session-/, ''))) continue
      const base = path.join(parent, native)
      const file = ['session.v4.jsonl.zstd', 'session.v4.jsonl', 'session.jsonl']
        .map((n) => path.join(base, n))
        .find((n) => stat(n))
      if (!file) continue
      const info = stat(file)
      if (!regular(info)) continue
      const header = headerOf(file, true)
      if (
        header?.type !== 'session' ||
        header.id !== native ||
        hidden(header) ||
        !authorized(header, s.account)
      )
        continue
      const cwd = folder(header.cwd)
      if (!cwd) continue
      const row = {
        native,
        cwd,
        updated: Number(info.mtimeMs),
        title: title(header.title, 'DSH · ' + native.slice(-8)),
        binding: identity(info),
      }
      add(row, () => {
        const result = collector()
        let matched = false,
          n = 0
        for (const event of lines(file, true)) {
          if (event.type === 'session') {
            requireValid(
              !matched &&
                event.id === native &&
                canonical(folder(event.cwd)) === canonical(cwd) &&
                authorized(event, s.account) &&
                !hidden(event),
            )
            matched = true
            continue
          }
          const data = event.data
          requireValid(authorized(event, s.account) && (!event.sessionId || event.sessionId === native))
          if (!matched || hidden(event) || hidden(data) || !authorized(data, s.account)) continue
          if (event.type === 'sandbox/mode')
            row.mode = ['read-only', 'workspace-write', 'danger-full-access'].includes(data.mode)
              ? data.mode
              : null
          if (event.type === 'model/selection' || (event.type === 'request/context' && !row.model)) {
            row.model =
              typeof data.provider === 'string' &&
              typeof data.model === 'string' &&
              modelPart.test(data.provider) &&
              modelPart.test(data.model)
                ? data.provider + '/' + data.model
                : null
          }
          const mine = event.type === 'user/message'
          if (!mine && event.type !== 'assistant/message') continue
          const message = mine ? data : data.message
          if (hidden(message) || !authorized(message, s.account) || (mine && message.source?.kind !== 'user'))
            continue
          const role = mine ? 'user' : 'assistant'
          if (message.role && message.role !== role) continue
          result.add(n++, role, text(message.content), event.time)
        }
        requireValid(matched)
        return result.rows
      })
    }
  }
}
function workspace(raw, folder) {
  const values = parse(raw)
  if (!Array.isArray(values) || values.length !== 1 || typeof values[0] !== 'string') return ''
  try {
    const parsed = new URL(values[0])
    if (parsed.protocol !== 'file:' || parsed.host || parsed.search || parsed.hash) return ''
    return folder(decodeURIComponent(parsed.pathname).replace(/^\/(?=[a-z]:\/)/i, ''))
  } catch {
    return ''
  }
}
function antigravity(s, add, db, folder) {
  const store = db(s.profile)
  const summary = project(
    store,
    'conversation_summaries',
    'conversation_id last_modified_time workspace_uris parent_conversation_id title account_id archived hidden',
  )
  const chunk = project(
    store,
    'conversations_fts',
    'chunk_index user_body agent_body user_step_byte_offsets agent_step_byte_offsets archived hidden account_id',
  )
  const archived = new Set()
  if (fields(store, 'conversations_fts').has('archived')) {
    for (const entry of store
      .prepare(
        "SELECT conversation_id FROM conversations_fts WHERE CAST(chunk_index AS INTEGER)=-1 AND (CAST(archived AS INTEGER)<>0 OR lower(archived)='true')",
      )
      .iterate())
      archived.add(entry.conversation_id)
  }
  for (const meta of store.prepare('SELECT ' + summary + ' FROM conversation_summaries').iterate()) {
    const native = meta.conversation_id,
      cwd = workspace(meta.workspace_uris, folder)
    if (
      !valid(native) ||
      !cwd ||
      archived.has(native) ||
      hidden(meta) ||
      meta.parent_conversation_id ||
      !authorized(meta, s.account)
    )
      continue
    const row = {
      native,
      cwd,
      title: title(meta.title, 'Antigravity'),
      updated: stamp(meta.last_modified_time),
    }
    add(row, () => {
      const result = collector()
      const seen = new Set()
      const chunks = store.prepare(
        'SELECT ' +
          chunk +
          ' FROM conversations_fts WHERE conversation_id=? AND CAST(chunk_index AS INTEGER)>=0 ORDER BY CAST(chunk_index AS INTEGER)',
      )
      for (const part of chunks.iterate(native)) {
        if (hidden(part) || !authorized(part, s.account)) continue
        for (const key of ['user', 'agent']) {
          const raw = Buffer.from(part[key + '_body'] || '')
          const offsets = parse(part[key + '_step_byte_offsets'] || '[]')
          requireValid(Array.isArray(offsets))
          for (let i = 0; i < offsets.length; i++) {
            const [n, start] = offsets[i]
            const stop = i + 1 < offsets.length ? offsets[i + 1][1] : raw.length
            requireValid(
              Number.isSafeInteger(n) &&
                Number.isSafeInteger(start) &&
                Number.isSafeInteger(stop) &&
                n >= 0 &&
                start >= 0 &&
                start <= stop &&
                stop <= raw.length,
            )
            if (seen.has(n)) continue
            seen.add(n)
            result.add(
              n,
              key === 'user' ? 'user' : 'assistant',
              text(decoder.decode(raw.subarray(start, stop))),
              row.updated,
            )
          }
        }
      }
      return result.rows.sort((a, b) => a.key - b.key)
    })
  }
}
function orca(s, add, db, folder) {
  const store = db(s.profile)
  const records = project(
    store,
    'agent_session_records',
    'session_id adopted_native_id record_json hidden archived account_id',
  )
  const states = project(store, 'journal_chat_state', 'epoch last_activity_at account_id')
  const current = store.prepare('SELECT ' + states + ' FROM journal_chat_state WHERE session_id=? LIMIT 2')
  const visible =
    " WHERE session_id=? AND epoch=? AND kind='message' AND message_role IN ('user','assistant') AND root=1 AND hidden=0 AND subagent_row=0"
  const exists = store.prepare('SELECT 1 FROM journal_items' + visible + ' LIMIT 1')
  for (const header of store.prepare('SELECT ' + records + ' FROM agent_session_records').iterate()) {
    const native = header.session_id,
      data = parse(header.record_json)
    if (
      !valid(native?.replace?.(/^local_/, '')) ||
      hidden(header) ||
      hidden(data) ||
      !authorized(data, s.account) ||
      !authorized(header, s.account)
    )
      continue
    if (!['codex', 'claude', 'antigravity', 'dsh'].includes(data.provider)) continue
    const location = data.location || {}
    if (
      location.remote ||
      location.isRemote ||
      location.host ||
      data.parentSessionId ||
      !authorized(location, s.account)
    )
      continue
    const raw = location.workspaceId || location.cwd || data.cwd
    const cwd = folder(typeof raw === 'string' ? raw.replace(/^(?:local|localhost)::/i, '') : null)
    if (!cwd) continue
    const states = current.all(native)
    if (states.length !== 1 || !authorized(states[0], s.account)) continue
    const state = states[0]
    if (!exists.get(native, state.epoch)) continue
    const adopted = header.adopted_native_id || ''
    if (adopted && !valid(adopted)) continue
    const row = {
      native,
      cwd,
      provider: data.provider,
      adopted,
      title: title(data.title, 'Orca'),
      updated: stamp(state.last_activity_at) || stamp(data.updatedAt),
      binding: [data.provider, adopted, state.epoch],
    }
    add(row, () => {
      const result = collector()
      for (const entry of store
        .prepare(
          'SELECT ordinal,message_role,payload_json FROM journal_items' + visible + ' ORDER BY ordinal',
        )
        .iterate(native, state.epoch)) {
        const message = parse(entry.payload_json)
        if (
          hidden(message) ||
          hidden(message.body) ||
          message.body.role !== entry.message_role ||
          !authorized(message, s.account) ||
          !authorized(message.body, s.account)
        )
          continue
        result.add(entry.ordinal, entry.message_role, text(message.body.blocks), message.observedAt)
      }
      return result.rows
    })
  }
}
function read(s, folder, canonical) {
  verifyPath(s.profile)
  const profileIdentity = identity(stat(s.profile))
  const dbs = [],
    pool = new Map()
  const db = (file) => database(file, dbs)
  const add = (row, load) => {
    const key = row.native.toLowerCase()
    row.binding = [profileIdentity, ...dbs.map((entry) => entry.identity), row.binding]
    // Resumption APIs identify a session by ID alone. Never guess when
    // another project has a record for the same native identity.
    pool.set(key, pool.has(key) ? null : { row, load })
  }
  if (s.agent === 'codex') codex(s, add, db, folder, canonical)
  else if (s.agent === 'claude') claude(s, add, folder, canonical)
  else if (s.agent === 'dsh') dsh(s, add, folder, canonical)
  else if (s.agent === 'antigravity') antigravity(s, add, db, folder)
  else if (s.agent === 'orca') orca(s, add, db, folder)
  else throw Error('desktop_context')
  return {
    rows: [...pool.values()].filter(Boolean).map((entry) => entry.row),
    load: (row) => pool.get(row.native.toLowerCase()).load(),
    close() {
      for (const entry of dbs) {
        entry.db.close()
        const current = stat(entry.file)
        requireValid(regular(current) && identity(current) === entry.identity)
      }
      requireValid(identity(stat(s.profile)) === profileIdentity)
    },
  }
}
module.exports = { read }
