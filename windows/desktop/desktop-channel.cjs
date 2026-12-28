'use strict'
// An existing native conversation can only be selected by the trusted Desktop
// catalog. Never accept an arbitrary Work launch object or create a new session.
const fs = require('node:fs')
const path = require('node:path')
const { cliPath, checkAccess, permission, desktopEnvironment } = require('./agents-platform.cjs')

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i
const errors = new Set([
  'unavailable',
  'context',
  'workspace',
  'managed',
  'busy',
  'identity',
  'permission',
  'model',
  'cancelled',
  'auth',
  'quota',
  'offline',
  'failed',
])
function issue(kind) {
  const code = 'desktop_' + (errors.has(kind) ? kind : 'failed')
  return Object.assign(Error(code), { code })
}
function failure(error) {
  if (typeof error?.code === 'string' && error.code.startsWith('desktop_')) return issue(error.code.slice(8))
  return issue(
    {
      cancelled: 'cancelled',
      quota_exhausted: 'quota',
      authorization: 'auth',
      cli_unavailable: 'unavailable',
      permission_denied: 'permission',
      provider_busy: 'busy',
      provider_offline: 'offline',
    }[error?.code],
  )
}
function local(value) {
  if (typeof value !== 'string' || /[\0\r\n]/.test(value)) return ''
  if (process.platform === 'win32') {
    // Rust may serialize a canonical Windows drive path with a verbatim
    // prefix. Accept the same local volume spelling as the catalog, not UNC.
    const drive = value.replace(/^\\\\\?\\(?=[a-z]:\\)/i, '')
    return /^[a-z]:[\\/]/i.test(drive) ? drive : ''
  }
  return path.isAbsolute(value) && !/^[\\/]{2}/.test(value) ? value : ''
}
function directory(value) {
  const name = local(value)
  if (name) {
    try {
      const real = local(fs.realpathSync(name))
      if (real && fs.statSync(real).isDirectory()) return real
    } catch {}
  }
  throw issue('workspace')
}
function sameDirectory(expected, actual) {
  if (path.relative(expected, directory(actual))) throw issue('workspace')
}
function environment(agent, source = process.env) {
  // Use the native client's own profile. Do not import Work API overrides,
  // model choices, SSH agent sockets or another provider's credentials.
  const env = desktopEnvironment(source)
  const key = { codex: 'CODEX_HOME', claude: 'CLAUDE_CONFIG_DIR', dsh: 'DSH_HOME' }[agent]
  if (key && source[key]) {
    if (!local(source[key])) throw issue('context')
    env[key] = source[key]
  }
  return env
}
function prepare(p, { root, sandbox, config, scopeFile, resuming }, run) {
  const { agent, access, native, mode, model, id, prompt, allowed } = p || {}
  if (!['codex', 'claude', 'dsh', 'antigravity'].includes(agent)) throw issue('unavailable')
  if (p.host || (allowed !== undefined && typeof allowed !== 'function')) throw issue('context')
  if (typeof native !== 'string' || !uuid.test(agent === 'dsh' ? native.replace(/^session-/, '') : native))
    throw issue('identity')
  if (
    run &&
    (typeof id !== 'string' ||
      !uuid.test(id) ||
      typeof prompt !== 'string' ||
      !prompt.trim() ||
      prompt.includes('\0'))
  )
    throw issue('context')
  try {
    checkAccess(agent, access)
  } catch {
    throw issue('permission')
  }
  if (agent === 'dsh') {
    if (mode !== permission(access)) throw issue('permission')
    if (model && (typeof model !== 'string' || model.length > 256 || !/^[\w.+:-]+\/[\w.+:/-]+$/.test(model)))
      throw issue('model')
  }
  if (agent === 'codex' && p.provider && p.provider !== 'openai') throw issue('identity')
  const cwd = directory(p.cwd)
  const realRoot = directory(root)
  const rel = path.relative(realRoot, cwd)
  if (
    !rel ||
    (!path.isAbsolute(rel) &&
      rel !== '..' &&
      !rel.startsWith('..' + path.sep) &&
      !/^Workspace(?:[\\/]|$)/i.test(rel))
  )
    throw issue('workspace')
  const o = {
    id,
    agent,
    access,
    sessionId: native,
    cwd,
    prompt,
    dynamicTools: [],
    ...(agent === 'dsh' && model ? { model } : {}),
  }
  const lock = scopeFile(o, native.toLowerCase())
  const scopeFiles = [...new Set([native, native.toLowerCase(), native.toUpperCase()])].map((sid) =>
    scopeFile(o, sid),
  )
  const check = () => {
    if (allowed && allowed() !== true) throw issue('permission')
    for (const file of scopeFiles) {
      // Any scope record belongs to Jarvis. A native send must never adopt,
      // overwrite, or bypass it, including on a later catalog refresh.
      try {
        if (fs.lstatSync(file, { throwIfNoEntry: false })) throw issue('managed')
      } catch {
        throw issue('managed')
      }
    }
    sameDirectory(cwd, p.cwd)
  }
  check()
  if (resuming.has(lock)) throw issue('busy')
  let auth
  if (!sandbox) {
    auth = { path: config.publicInfo(agent).path }
    const file = auth.path || cliPath(agent)?.file
    if (!file || !fs.statSync(file, { throwIfNoEntry: false })?.isFile()) throw issue('unavailable')
  }
  return { o, lock, auth, check }
}

function codexThread(thread, o) {
  if (
    thread?.id !== o.sessionId ||
    thread.ephemeral !== false ||
    thread.canAcceptDirectInput === false ||
    thread.parentThreadId ||
    thread.attachedToThreadId ||
    thread.archived === true ||
    !['vscode', 'appServer'].includes(thread.source) ||
    thread.modelProvider !== 'openai' ||
    (thread.originator && thread.originator !== 'Codex Desktop')
  )
    throw issue('identity')
  if (thread.status?.type === 'active' || thread.status === 'active') throw issue('busy')
  sameDirectory(o.cwd, thread.cwd)
}
async function confirmCatalog(turn, caps) {
  const o = turn.o
  const codex = o.agent === 'codex'
  if (!codex && !caps?.sessionCapabilities?.list) throw issue('unavailable')
  const seen = new Set()
  let cursor
  do {
    const result = await turn.rpc(codex ? 'thread/list' : 'session/list', {
      ...(codex
        ? {
            currentAccountOnly: true,
            archived: false,
            includedThreadIds: [o.sessionId],
            sourceKinds: ['vscode', 'appServer'],
            sortKey: 'updated_at',
            limit: 100,
          }
        : {}),
      cursor,
    })
    const rows = codex ? result.data : result.sessions
    if (!Array.isArray(rows)) throw issue('identity')
    const row = rows.find((v) => v?.[codex ? 'id' : 'sessionId'] === o.sessionId)
    if (row) {
      if (codex) codexThread(row, o)
      else {
        if (row.archived || row.isArchived || row.parentSessionId) throw issue('identity')
        if (row.status === 'active' || row.status?.type === 'active') throw issue('busy')
        sameDirectory(o.cwd, row.cwd)
      }
      return
    }
    cursor = result.nextCursor
    if (typeof cursor !== 'string' || !cursor || seen.has(cursor)) break
    seen.add(cursor)
  } while (seen.size < 20)
  throw issue('identity')
}
function confirmCodex(result, o) {
  codexThread(result.thread, o)
  if (result.modelProvider !== 'openai') throw issue('identity')
  sameDirectory(o.cwd, result.cwd ?? result.thread.cwd)
  const policy = result.sandbox
  // Some clients echo the already selected workspace as a writable root.
  if (o.access !== 'full') {
    for (const root of result.runtimeWorkspaceRoots ?? []) sameDirectory(o.cwd, root)
    if (o.access === 'workspace') for (const root of policy?.writableRoots ?? []) sameDirectory(o.cwd, root)
  }
  if (
    policy?.type !== { read: 'readOnly', workspace: 'workspaceWrite', full: 'dangerFullAccess' }[o.access] ||
    (o.access !== 'full' && policy.networkAccess === true) ||
    (o.access === 'read' && policy.writableRoots?.length) ||
    result.approvalPolicy !== 'never'
  )
    throw issue('permission')
}
function confirmACP(result, o) {
  // ACP resume/load may omit the session ID. Its RPC id is bound to our
  // verified catalog entry. An explicitly different or empty ID never passes.
  if (Object.hasOwn(result, 'sessionId') && result.sessionId !== o.sessionId) throw issue('identity')
  if (Object.hasOwn(result, 'cwd')) sameDirectory(o.cwd, result.cwd)
  if (o.agent !== 'dsh') return
  const configs = result.configOptions || []
  if (!Array.isArray(configs)) throw issue('model')
  const current = configs.find((c) => c?.id === 'model')?.currentValue
  if (o.model) {
    let parts
    try {
      parts = JSON.parse(current)
    } catch {}
    if (
      !Array.isArray(parts) ||
      parts.length !== 2 ||
      !parts.every((s) => typeof s === 'string' && s) ||
      parts[0].includes('/') ||
      parts.join('/') !== o.model
    )
      throw issue('model')
  }
  const mode = result.sandboxMode ?? configs.find((c) => c?.id === 'sandbox_mode')?.currentValue
  if (mode != null && mode !== permission(o.access)) throw issue('permission')
}
module.exports = {
  issue,
  failure,
  environment,
  prepare,
  sameDirectory,
  confirmCatalog,
  confirmCodex,
  confirmACP,
}
