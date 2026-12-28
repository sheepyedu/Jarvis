'use strict'
// Live, read-only native session catalog. Public IDs are selectors, never
// filenames. Rebuild and reauthorize the mapping for every history or send.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { createHash } = require('node:crypto')
const { Worker, isMainThread, workerData, parentPort } = require('node:worker_threads')

const names = { codex: 'Codex', claude: 'Claude Code', dsh: 'DSH', antigravity: 'Antigravity', orca: 'Orca' }
const errors = new Set([
  'desktop_missing',
  'desktop_workspace',
  'desktop_context',
  'desktop_unavailable',
  'desktop_changed',
])
const digest = (...parts) => createHash('sha256').update(JSON.stringify(parts)).digest('hex')
function check(value, code = 'desktop_context') {
  if (!value) throw Error(code)
}
function folder(raw) {
  if (typeof raw !== 'string' || !raw || raw.length > 4096 || /[\r\n\0]/.test(raw)) return ''
  const value = raw.replace(/^\\\\\?\\(?=[a-z]:\\)/i, '')
  if (/^[a-z]:[\\/]/i.test(value))
    return path.win32.normalize(value).replace(/(.+)\\$/, (m, p) => (p.endsWith(':') ? m : p))
  if (process.platform !== 'win32' && /^\/(?!\/)/.test(value))
    return path.posix.normalize(value).replace(/(.)\/$/, '$1')
  return ''
}
const canonical = (value) => (/^[a-z]:/i.test(value) ? value.toLowerCase() : value)
function source(agent, home, env) {
  const alias = { codex: 'CODEX_HOME', claude: 'CLAUDE_CONFIG_DIR', dsh: 'DSH_HOME' }[agent]
  const profile =
    alias && env[alias]
      ? env[alias]
      : agent === 'orca'
        ? env.APPDATA || path.join(home, 'AppData', 'Roaming')
        : home
  check(
    typeof profile === 'string' && path.isAbsolute(profile) && folder(profile) && !/^[\\/]{2}/.test(profile),
    'desktop_unavailable',
  )
  if (agent === 'codex') return alias && env[alias] ? profile : path.join(profile, '.codex')
  if (agent === 'claude') return path.join(env[alias] ? profile : path.join(profile, '.claude'), 'projects')
  if (agent === 'dsh') return path.join(env[alias] ? profile : path.join(profile, '.dsh'), 'sessions')
  if (agent === 'antigravity')
    return path.join(profile, '.gemini', 'antigravity', 'conversation_summaries.db')
  return path.join(profile, 'orca', 'agent-session-domain.db')
}
function demo(s) {
  const rows = Array.from({ length: 24 }, (_, index) => {
    const n = String(index + 1).padStart(2, '0')
    return {
      native: (s.agent === 'dsh' ? 'session-' : '') + '00000000-0000-4000-8000-0000000000' + n,
      title: names[s.agent] + ' 示例会话 ' + n,
      cwd: s.cwd || s.profile,
      updated: Date.UTC(2026, 0, 25 - index, 12),
      ...(s.agent === 'dsh' ? { mode: 'read-only', model: 'demo/model' } : {}),
    }
  })
  return {
    rows,
    load: (row) =>
      Array.from({ length: 80 }, (_, i) => {
        const n = String(Math.floor(i / 2) + 1).padStart(2, '0')
        return {
          key: i,
          role: i % 2 ? 'assistant' : 'user',
          at: row.updated - (79 - i) * 60000,
          content: i % 2 ? '合成回答 ' + n + ' · 中文公式 $E=mc^2$' : '合成问题 ' + n + ' · ' + row.title,
        }
      }),
  }
}
function pageMarker(n, stamp) {
  return n.toString(36) + '.' + digest(n, stamp)
}
function query(s) {
  const source = s.sandbox ? demo(s) : require('./desktop-catalog-reader.cjs').read(s, folder, canonical)
  try {
    return select(s, source)
  } finally {
    source.close?.()
  }
}
// A provider may persist *Jarvis* conversations in the same index. Their
// scopes can include private memories. Exclude them before titles, search
// matches or counts are exposed, including adopted IDs represented by Orca.
function excluded(s) {
  let files
  try {
    files = new Set(fs.readdirSync(path.join(s.root, 'agent-scopes')))
  } catch (e) {
    if (e.code === 'ENOENT') return () => false
    throw Error('desktop_unavailable')
  }
  if (!files.size) return () => false
  const { scopeFileName } = require('./agents-platform.cjs')
  function managed(agent, id) {
    if (!id) return false
    const choices = new Set([id, id.toLowerCase(), id.toUpperCase()])
    if (agent === 'dsh') {
      const key = id.replace(/^session-/i, '')
      choices.add(key)
      choices.add('session-' + key.toLowerCase())
      choices.add('session-' + key.toUpperCase())
    }
    for (const sid of choices) if (files.has(scopeFileName(s.sandbox, agent, sid))) return true
    return false
  }
  return (row) => managed(s.agent, row.native) || (s.agent === 'orca' && managed(row.provider, row.adopted))
}
function select(s, { rows, load }) {
  const owned = excluded(s)
  const usable = rows.filter(
    (row) => row.cwd && !owned(row) && (!s.cwd || canonical(row.cwd) === canonical(s.cwd)),
  )
  const idOf = (row) => digest(s.scope, row.native, canonical(row.cwd), row.binding)
  const needle = s.query.toLowerCase()
  const matches = (v) => !needle || v.toLowerCase().includes(needle)
  if (s.method === 'list') {
    const items = usable
      .filter((row) => matches(row.title + '\n' + row.cwd))
      .map((row) => ({
        id: idOf(row),
        title: row.title,
        cwd: row.cwd,
        updated: row.updated,
      }))
      .sort((a, b) => b.updated - a.updated || a.id.localeCompare(b.id))
    const stamp = digest(s.scope, needle, items)
    const start = s.cursor ? parseInt(s.cursor, 36) : 0
    if (s.cursor)
      check(start > 0 && start < items.length && s.cursor === pageMarker(start, stamp), 'desktop_changed')
    const end = start + 20
    return { items: items.slice(start, end), next: end < items.length ? pageMarker(end, stamp) : null }
  }
  const selected = usable.filter((row) => idOf(row) === s.id)
  check(selected.length === 1, 'desktop_changed')
  const row = selected[0]
  const lines = load(row)
  // The send coordinator consumes confirmations across all Work tabs
  // for one native revision. Unlike a renderer ID, it must be tab-neutral.
  const hash = createHash('sha256').update(
    digest(s.agent, s.profile, s.account, row.native, row.binding, lines.length, row.mode, row.model),
  )
  for (const line of lines) hash.update(JSON.stringify(line))
  const revision = hash.digest('hex')
  const { native, cwd, title, updated, mode, model, adopted, provider } = row
  const record = {
    native,
    cwd,
    title,
    updated,
    revision,
    ...(mode ? { mode } : {}),
    ...(model ? { model } : {}),
    ...(provider ? { provider } : {}),
    ...(adopted ? { adopted } : {}),
  }
  if (s.method === 'resolve') return record
  const messages = lines.filter((line) => matches(line.content))
  // Pin the older prefix, not an offset from the moving tail. Appending
  // a turn while someone pages backwards cannot duplicate or skip history.
  const marker = (n) => {
    const h = createHash('sha256').update(digest(s.id, needle))
    for (let i = 0; i < n; i++) h.update(JSON.stringify(messages[i]))
    return pageMarker(n, h.digest('hex'))
  }
  let end = messages.length
  if (s.cursor) {
    end = parseInt(s.cursor, 36)
    check(end > 0 && end <= messages.length && s.cursor === marker(end), 'desktop_changed')
  }
  const items = []
  let bytes = 0,
    start = end
  while (start > 0 && items.length < 32) {
    const { key, role, content, at } = messages[start - 1]
    const length = Buffer.byteLength(content)
    if (items.length && bytes + length > 1024 * 1024) break
    items.unshift({ id: digest(s.id, key, role), role, content, at })
    bytes += length
    start--
  }
  return { items, next: start ? marker(start) : null, record }
}

function createCatalog({ root, store, sandbox = false, home, env, accountFor = () => null }) {
  const tasks = new Set()
  let disposed = false
  function context(method, p) {
    check(!disposed, 'desktop_unavailable')
    check(p && typeof p === 'object' && !Array.isArray(p))
    const { agent, sourceAgent, chatId, cwd = '', query = '', cursor = '', id } = p
    check(
      typeof agent === 'string' &&
        Object.hasOwn(names, agent) &&
        typeof sourceAgent === 'string' &&
        Object.hasOwn(names, sourceAgent) &&
        typeof chatId === 'string' &&
        chatId,
    )
    const c = store.chat(chatId)
    check(
      c.id === chatId &&
        c.work === true &&
        c.mobile === false &&
        c.archived === false &&
        !c.host &&
        c.agent === sourceAgent &&
        (c.cwd || '') === cwd,
    )
    check(!cwd || folder(cwd), 'desktop_workspace')
    check(typeof query === 'string' && query.length <= 512)
    check(cursor == null || (typeof cursor === 'string' && cursor.length < 100))
    if (method !== 'list') check(typeof id === 'string' && /^[a-f0-9]{64}$/.test(id))
    const profile = sandbox
      ? path.join(root, 'Workspace')
      : source(agent, home || os.homedir(), env || (home ? {} : process.env))
    const account = sandbox ? null : accountFor(agent)
    check(account == null || (typeof account === 'string' && account.length > 0), 'desktop_unavailable')
    const scope = digest(chatId, agent, sourceAgent, canonical(folder(cwd)), profile, account)
    return {
      method,
      root,
      agent,
      profile,
      account,
      cwd: folder(cwd),
      sandbox,
      scope,
      query: query.trim(),
      cursor,
      id,
    }
  }
  function dispatch(s) {
    if (s.sandbox) {
      if (!s.cwd) fs.mkdirSync(s.profile, { recursive: true })
      return query(s)
    }
    check(tasks.size < 6, 'desktop_unavailable')
    return new Promise((resolve, reject) => {
      const worker = new Worker(__filename, {
        workerData: { desktopCatalog: s },
        resourceLimits: { maxOldGenerationSizeMb: 384 },
      })
      tasks.add(worker)
      const timer = setTimeout(() => worker.terminate(), 45000)
      worker.once('error', () => reject(Error('desktop_unavailable')))
      worker.once('message', (msg) => (msg.error ? reject(Error(msg.error)) : resolve(msg.value)))
      worker.once('exit', () => {
        clearTimeout(timer)
        tasks.delete(worker)
        reject(Error('desktop_unavailable'))
      })
    })
  }
  async function run(method, p) {
    try {
      const s = context(method, p)
      const result = await dispatch(s)
      check(context(method, p).scope === s.scope, 'desktop_changed')
      return result
    } catch (error) {
      throw Error(errors.has(error?.message) ? error.message : 'desktop_context')
    }
  }
  return {
    // Main process only. Check the Work owner and active profile without
    // opening a history file on every live turn poll. A send still needs
    // resolve() to revalidate the actual native session and its revision.
    scope(ctx) {
      try {
        return context(ctx?.id == null ? 'list' : 'history', ctx).scope
      } catch (error) {
        throw Error(errors.has(error?.message) ? error.message : 'desktop_context')
      }
    },
    list: (p) => run('list', p),
    history: (p) => run('history', p),
    resolve: (p) => run('resolve', p),
    async dispose() {
      disposed = true
      await Promise.allSettled([...tasks].map((worker) => worker.terminate()))
    },
  }
}
if (!isMainThread && workerData?.desktopCatalog) {
  try {
    parentPort.postMessage({ value: query(workerData.desktopCatalog) })
  } catch (e) {
    parentPort.postMessage({ error: errors.has(e?.message) ? e.message : 'desktop_unavailable' })
  }
}
module.exports = { createCatalog }
