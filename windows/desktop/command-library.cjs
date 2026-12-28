'use strict'
// Mirror ChatCommands.skills + WorkWorkspace.files. Return names/paths only.
// Never import project code or read instructions during enumeration, and never
// follow symlinks.
const fs = require('node:fs/promises')
const path = require('node:path')
const os = require('node:os')
const { execFile } = require('node:child_process')
const { promisify } = require('node:util')
const { safeCwd, directories, isUnsafeWindowsPath } = require('./agents-platform.cjs')

const locations = {
  codex: ['.agents/skills', '.codex/skills', '.jarvis/skills'],
  dsh: ['.dsh/skills', '.jarvis/skills'],
  claude: ['.claude/skills', '.jarvis/skills'],
  antigravity: ['.agents/skills', '.gemini/skills', '.gemini/antigravity/skills', '.jarvis/skills'],
}

const JARVIS_COMMANDS = new Set([
  'memory',
  'search',
  'todo',
  'todos',
  'recap',
  'dream',
  'work',
  'connectors',
  'settings',
  'agents',
  'board',
  'orca',
  'timer',
  'schedule',
  'voice',
])

const TERMINAL_COMMANDS = new Set([
  'config',
  'keymap',
  'vim',
  'ide',
  'experimental',
  'hooks',
  'presets',
  'theme',
  'title',
  'statusline',
  'export',
  'import',
  'warnings',
  'worktree',
  'voice',
  'feedback',
  'rename',
  'approve',
  'app',
  'daemon',
  'rc',
  'tui',
  'cd',
])

const NATIVE_ACP_COMMANDS = new Set([
  'schedule',
  'swarm',
  'run-workflow',
  'agy-customizations',
  'antigravity-guide',
  'browser',
  'grill-me',
  'teamwork',
  'boost',
  'learn',
])

const SKIP_DIRS = new Set([
  'node_modules',
  '.git',
  '.venv',
  'venv',
  'dist',
  '__pycache__',
  'DerivedData',
  'Pods',
  'vendor',
  'build',
  'target',
  '.next',
  '.nuxt',
  '.turbo',
  '.cache',
])

const UNSAFE_SEGMENT = /^[.]|[\\/:*?"<>|\x00-\x1f]|[. ]$/
const MAX_WORKSPACE_SCAN = 30000

function classifyCommand(entry, opts = {}) {
  const raw = typeof entry === 'string' ? { name: entry } : entry || {}
  const name = String(raw.name || '')
  const lower = name.toLowerCase()
  const agent = opts.agent || raw.agent || ''
  if (raw.kind === 'skill' || raw.skill || raw.category === 'skill') {
    return {
      ...raw,
      name,
      kind: raw.kind || 'skill',
      category: 'skill',
      argHint: raw.argHint !== undefined ? raw.argHint : '<指令>',
      badge: raw.badge !== undefined ? raw.badge : '技能',
    }
  }
  if (raw.kind === 'command' && raw.source === 'claude-command') {
    return {
      ...raw,
      name,
      kind: 'command',
      category: 'command',
      argHint: raw.argHint !== undefined ? raw.argHint : '<参数>',
      badge: raw.badge !== undefined ? raw.badge : '原生',
    }
  }
  if (raw.native || (agent === 'antigravity' && NATIVE_ACP_COMMANDS.has(lower))) {
    return {
      ...raw,
      name,
      category: 'command',
      argHint: raw.argHint || '',
      badge: raw.badge !== undefined ? raw.badge : '原生',
    }
  }
  if (raw.terminal || (opts.work && ['codex', 'claude'].includes(agent) && TERMINAL_COMMANDS.has(lower))) {
    return {
      ...raw,
      name,
      category: 'command',
      argHint: raw.argHint || '',
      badge: raw.badge !== undefined ? raw.badge : '终端',
    }
  }
  if (JARVIS_COMMANDS.has(lower)) {
    return {
      ...raw,
      name,
      category: 'jarvis',
      argHint: raw.argHint || '',
      badge: raw.badge || '',
    }
  }
  return {
    ...raw,
    name,
    category: 'command',
    argHint: raw.argHint || '',
    badge: raw.badge || '',
  }
}

async function folder(base, sub) {
  let dir = base
  if (sub) {
    for (const part of sub.split('/').filter(Boolean)) {
      dir = path.join(dir, part)
      const stat = await fs.lstat(dir).catch(() => null)
      if (!stat || stat.isSymbolicLink() || !stat.isDirectory()) return []
    }
  } else {
    const stat = await fs.lstat(dir).catch(() => null)
    if (!stat || stat.isSymbolicLink() || !stat.isDirectory()) return []
  }
  return (await fs.readdir(dir, { withFileTypes: true }).catch(() => [])).filter(
    (f) => !f.name.startsWith('.') && !f.isSymbolicLink(),
  )
}

function resolveDshHome(opts) {
  const candidate =
    opts.dshHome !== undefined
      ? opts.dshHome
      : !opts.sandbox
        ? (opts.env || process.env).DSH_HOME
        : ''
  if (
    typeof candidate !== 'string' ||
    !candidate.trim() ||
    /[\0\r\n]/.test(candidate) ||
    isUnsafeWindowsPath(candidate) ||
    !path.isAbsolute(candidate)
  )
    return ''
  return path.resolve(candidate)
}

async function scanSkillDir(dirPath, found, source) {
  const list = await folder(dirPath, '')
  for (const f of list) {
    if (
      !f.isDirectory() ||
      !/^[a-z0-9][a-z0-9_-]{0,90}$/i.test(f.name) ||
      found.has(f.name.toLowerCase())
    )
      continue
    const file = await fs.lstat(path.join(dirPath, f.name, 'SKILL.md')).catch(() => null)
    if (file && !file.isSymbolicLink() && file.isFile()) {
      found.set(
        f.name.toLowerCase(),
        classifyCommand({
          name: f.name,
          kind: 'skill',
          source,
          argHint: '<指令>',
          badge: '技能',
        }),
      )
    }
  }
}

async function commands(c, opts = {}) {
  const { root, sandbox, home = os.homedir() } = opts
  if (c.mobile || c.host || !Object.hasOwn(locations, c.agent)) return []
  const found = new Map()
  const cwd = safeCwd(c.cwd, root, sandbox)
  const roots = new Set([cwd])
  if (!sandbox) roots.add(home)

  // Workspace skills take precedence; then DSH_HOME/skills; then user home & Jarvis data root.
  for (const sub of locations[c.agent]) {
    const dir = path.join(cwd, ...sub.split('/'))
    const ok = await folder(cwd, sub)
    if (ok.length) await scanSkillDir(dir, found, sub)
  }

  const dshHome = resolveDshHome(opts)
  if (dshHome && (c.agent === 'dsh' || opts.includeDshHome === true)) {
    const dshSkills = path.join(dshHome, 'skills')
    const stat = await fs.lstat(dshHome).catch(() => null)
    if (stat && !stat.isSymbolicLink() && stat.isDirectory()) {
      await scanSkillDir(dshSkills, found, 'DSH_HOME/skills')
    }
  }

  if (!sandbox) {
    for (const sub of locations[c.agent]) {
      const dir = path.join(home, ...sub.split('/'))
      const ok = await folder(home, sub)
      if (ok.length) await scanSkillDir(dir, found, 'home/' + sub)
    }
    if (root) {
      const jarvisSkills = path.join(root, 'skills')
      await scanSkillDir(jarvisSkills, found, 'jarvis/skills')
    }
  }

  if (c.agent === 'claude') {
    for (const base of roots) {
      const pending = ['.claude/commands']
      let seen = 0
      while (pending.length && seen < 1024) {
        const sub = pending.shift()
        for (const f of await folder(base, sub)) {
          if (++seen > 1024) break
          if (f.isDirectory()) {
            pending.push(sub + '/' + f.name)
            continue
          }
          if (!f.isFile() || !f.name.toLowerCase().endsWith('.md')) continue
          const name = [...sub.split('/').slice(2), f.name.slice(0, -3)].join(':')
          if (/^[a-z0-9][a-z0-9:_.-]{0,119}$/i.test(name) && !found.has(name.toLowerCase()))
            found.set(
              name.toLowerCase(),
              classifyCommand({
                name,
                kind: 'command',
                source: 'claude-command',
                argHint: '<参数>',
                badge: '原生',
              }),
            )
        }
      }
    }
  }
  return [...found.values()].sort((a, b) => a.name.localeCompare(b.name))
}

async function diff(c, { root, sandbox }) {
  if (!c.work || c.mobile || c.host) throw Error('Local Work only')
  const cwd = safeCwd(c.cwd, root, sandbox)
  // Resolve before switching cwd, disable external diff drivers and pagers.
  const candidates = [
    ...directories(),
    path.join(process.env.ProgramFiles || 'C:\\Program Files', 'Git', 'cmd'),
  ]
  const git = candidates
    .map((p) => path.join(p, process.platform === 'win32' ? 'git.exe' : 'git'))
    .find((p) => require('node:fs').existsSync(p))
  if (!git) return { error: 'missing' }
  try {
    const run = async (staged) =>
      (
        await promisify(execFile)(
          git,
          [
            '--no-pager',
            '-c',
            'core.fsmonitor=false',
            'diff',
            '--relative',
            '--no-renames',
            '--no-color',
            '--no-ext-diff',
            '--no-textconv',
            ...(staged ? ['--cached'] : []),
            '--',
            '.',
          ],
          {
            cwd,
            env: { ...process.env, GIT_OPTIONAL_LOCKS: '0', GIT_TERMINAL_PROMPT: '0' },
            windowsHide: true,
            maxBuffer: 4 * 1024 * 1024,
            timeout: 10000,
          },
        )
      ).stdout
    const [working, staged] = await Promise.all([run(false), run(true)])
    return { working, staged }
  } catch (e) {
    return { error: e.code === 'ERR_CHILD_PROCESS_STDIO_MAXBUFFER' ? 'large' : 'repo' }
  }
}

// Directory-at-a-time workspace picker. Never accept an absolute renderer path.
async function workspace(c, opts, parts = [], file = false) {
  if (
    c.mobile ||
    c.host ||
    !Array.isArray(parts) ||
    parts.some((f) => typeof f !== 'string' || !f || UNSAFE_SEGMENT.test(f))
  )
    throw Error('Invalid workspace selection')
  let dir = safeCwd(c.cwd, opts.root, opts.sandbox)
  for (const [index, part] of parts.entries()) {
    const child = path.join(dir, part)
    const stat = await fs.lstat(child)
    if (path.relative(child, await fs.realpath(child))) throw Error('Workspace changed')
    if (file && index === parts.length - 1 && stat.isFile()) return child
    if (!stat.isDirectory()) throw Error('Invalid workspace item')
    dir = child
  }
  if (file) throw Error('Select a file')
  return (await folder(dir, ''))
    .filter((f) => f.isFile() || f.isDirectory())
    .map((f) => ({ name: f.name, directory: f.isDirectory() }))
    .sort((a, b) => Number(b.directory) - Number(a.directory) || a.name.localeCompare(b.name))
}

function subsequenceScore(target, query) {
  let qi = 0
  let score = 0
  let consecutive = 0
  for (let i = 0; i < target.length && qi < query.length; i++) {
    if (target[i] === query[qi]) {
      const boundary = i === 0 || '/_- .'.includes(target[i - 1])
      score += boundary ? 12 : 4
      score += consecutive * 6
      consecutive++
      qi++
    } else {
      consecutive = 0
    }
  }
  if (qi < query.length) return 0
  return Math.max(1, score - (target.length - query.length) * 0.25)
}

function scoreWorkspaceMatch(relPath, name, query) {
  if (!query) return 1
  const q = query.toLowerCase()
  const base = name.toLowerCase()
  const rel = relPath.toLowerCase()
  if (base === q) return 1000 - rel.length * 0.05
  if (base.startsWith(q)) return 850 - rel.length * 0.05
  const baseIdx = base.indexOf(q)
  if (baseIdx >= 0) return 680 - baseIdx * 2 - rel.length * 0.05
  if (rel.startsWith(q)) return 560 - rel.length * 0.05
  const segIdx = ('/' + rel).indexOf('/' + q)
  if (segIdx >= 0) return 520 - segIdx - rel.length * 0.05
  const relIdx = rel.indexOf(q)
  if (relIdx >= 0) return 420 - relIdx - rel.length * 0.05
  const baseSub = subsequenceScore(base, q)
  if (baseSub > 0) return 260 + baseSub
  const relSub = subsequenceScore(rel, q)
  if (relSub > 0) return 120 + relSub
  return 0
}

// Recursive workspace file search for inline `@` mentions. Skips heavy/hidden
// directories and symlinks, capped cleanly at 30,000 scanned entries.
async function searchWorkspace(c, opts, query = '', limit = 24) {
  if (c.mobile || c.host) throw Error('Invalid workspace selection')
  const rootDir = safeCwd(c.cwd, opts.root, opts.sandbox)
  const q = String(query || '').trim().replaceAll('\\', '/')
  const maxItems = Math.min(Math.max(Number(limit) || 24, 1), 100)
  const queue = [{ dir: rootDir, parts: [] }]
  const matches = []
  let scanned = 0
  let truncated = false
  const emptyCap = Math.max(maxItems * 3, 60)

  while (queue.length && scanned < MAX_WORKSPACE_SCAN) {
    const { dir, parts } = queue.shift()
    const entries = await fs.readdir(dir, { withFileTypes: true }).catch(() => [])
    for (const entry of entries) {
      if (++scanned > MAX_WORKSPACE_SCAN) {
        truncated = true
        break
      }
      if (entry.name.startsWith('.') || entry.isSymbolicLink() || UNSAFE_SEGMENT.test(entry.name)) continue
      if (entry.isDirectory()) {
        if (SKIP_DIRS.has(entry.name)) continue
        queue.push({ dir: path.join(dir, entry.name), parts: [...parts, entry.name] })
        continue
      }
      if (!entry.isFile()) continue
      const nextParts = [...parts, entry.name]
      const relPath = nextParts.join('/')
      const score = scoreWorkspaceMatch(relPath, entry.name, q)
      if (score > 0) {
        matches.push({ name: entry.name, relPath, parts: nextParts, directory: false, score })
        if (!q && matches.length >= emptyCap) break
      }
    }
    if (!q && matches.length >= emptyCap) break
  }

  matches.sort(
    (a, b) =>
      b.score - a.score ||
      a.parts.length - b.parts.length ||
      a.relPath.localeCompare(b.relPath),
  )

  return {
    items: matches.slice(0, maxItems).map(({ name, relPath, parts, directory }) => ({
      name,
      relPath,
      parts,
      directory,
    })),
    scanned: Math.min(scanned, MAX_WORKSPACE_SCAN),
    truncated,
  }
}

module.exports = {
  commands,
  classifyCommand,
  diff,
  workspace,
  searchWorkspace,
  scoreWorkspaceMatch,
  SKIP_DIRS,
  MAX_WORKSPACE_SCAN,
  JARVIS_COMMANDS,
  TERMINAL_COMMANDS,
  NATIVE_ACP_COMMANDS,
}
