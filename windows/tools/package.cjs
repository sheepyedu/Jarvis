'use strict'
// Stage application resources only. The QA harness and Windows runtime are separate.
const fs = require('node:fs'),
  path = require('node:path')
const meta = require('../package.json')
const ROOT = path.join(__dirname, '..')

const QA_FIXTURES = new Set(['agents-fixture.cjs', 'desktop-channel-fixture.cjs'])
const RUNTIME_PACKAGES = ['node-pty', 'qrcode', 'ws']
const DEV_ONLY_ROOTS = new Set([
  'electron',
  'playwright-core',
  'vite',
  'typescript',
  'esbuild',
  'prettier',
  'eslint',
  'jsqr',
  'resedit',
  'png-to-ico',
  '@resvg/resvg-js',
])

function normalizePosix(p) {
  return p.replaceAll('\\', '/')
}

function isDevOnlyRoot(name) {
  return DEV_ONLY_ROOTS.has(name) || name.startsWith('@types/') || name.startsWith('@vitejs/')
}

function shouldIncludeDesktopFile(relPath) {
  const norm = normalizePosix(relPath)
  return norm.endsWith('.cjs') && !QA_FIXTURES.has(path.posix.basename(norm))
}

function shouldIncludeRuntimeEntry(sub, pkgRoot, isDirectory) {
  if (!sub) return true
  if (sub === '/node_modules' || sub.startsWith('/node_modules/')) return false
  if (/(?:^|\/)(?:third_party|__tests__|tests|test|coverage)(?:\/|$)/i.test(sub)) return false
  if (sub === '/deps/winpty' || sub.startsWith('/deps/winpty/')) return false
  if (
    sub.startsWith('/prebuilds/') &&
    sub !== '/prebuilds/win32-x64' &&
    !sub.startsWith('/prebuilds/win32-x64/')
  )
    return false
  if (sub === '/build/Debug' || sub.startsWith('/build/Debug/')) return false
  if (
    pkgRoot.endsWith('/node-pty') &&
    (sub === '/src' ||
      sub.startsWith('/src/') ||
      sub === '/scripts' ||
      sub.startsWith('/scripts/') ||
      sub === '/deps' ||
      sub.startsWith('/deps/') ||
      sub === '/typings' ||
      sub.startsWith('/typings/'))
  )
    return false
  if (isDirectory) return true
  if (/(?:\.test|\.spec)\.[cm]?[jt]s$/i.test(sub)) return false
  if (/\.(?:map|pdb|ts|cpp|gyp|cc|h)$/i.test(sub)) return false
  return true
}

function shouldIncludePythonEntry(sub, isDirectory) {
  if (!sub) return true
  if (/(?:^|\/)(?:wechat[^/]*|mac|tests|__tests__)(?:\/|$)/i.test(sub)) return false
  if (sub.includes('/certifi/tests')) return false
  if (isDirectory) return true
  if (!sub.endsWith('.py')) return false
  const base = path.posix.basename(sub)
  if (/^(?:test_.*|.*_test)\.py$/i.test(base)) return false
  return true
}

function copy(a, b, filter = () => true, dirFilter = () => true) {
  const srcRoot = normalizePosix(path.resolve(a))
  fs.cpSync(a, b, {
    recursive: true,
    filter: (f) => {
      if (fs.lstatSync(f).isSymbolicLink()) return false
      const resolved = normalizePosix(path.resolve(f))
      const sub = resolved.startsWith(srcRoot) ? resolved.slice(srcRoot.length) : '/' + normalizePosix(f)
      if (sub.includes('__pycache__')) return false
      if (fs.statSync(f).isDirectory()) return dirFilter(sub, normalizePosix(f))
      return filter(sub, normalizePosix(f))
    },
  })
}

function pruneEmptyDirs(dirPath, isRoot = true) {
  if (!fs.existsSync(dirPath)) return false
  const entries = fs.readdirSync(dirPath, { withFileTypes: true })
  let remaining = 0
  for (const entry of entries) {
    const full = path.join(dirPath, entry.name)
    if (entry.isDirectory()) {
      if (!pruneEmptyDirs(full, false)) remaining++
    } else {
      remaining++
    }
  }
  if (!isRoot && remaining === 0) {
    fs.rmdirSync(dirPath)
    return true
  }
  return false
}

function resolveLockPackage(lockPackages, name, parent = '') {
  for (let base = parent; ; base = path.posix.dirname(base)) {
    const candidate = base ? path.posix.join(base, 'node_modules', name) : 'node_modules/' + name
    if (Object.hasOwn(lockPackages, candidate)) return candidate
    if (!base || base === '.') return null
  }
}

function collectProductionNoticePackages(pkgMeta, lockPackages, copiedRuntimeDeps = []) {
  const roots = new Set(RUNTIME_PACKAGES)
  for (const name of Object.keys(pkgMeta.dependencies || {})) {
    if (!isDevOnlyRoot(name)) roots.add(name)
  }
  const seen = new Set()
  const stack = [...roots]
  for (const copied of copiedRuntimeDeps) {
    const norm = normalizePosix(copied)
    if (Object.hasOwn(lockPackages, norm)) stack.push(norm)
  }
  while (stack.length) {
    const item = stack.pop()
    const loc = item.startsWith('node_modules/')
      ? Object.hasOwn(lockPackages, item)
        ? item
        : null
      : resolveLockPackage(lockPackages, item)
    if (!loc || seen.has(loc)) continue
    const pkgName = loc.replace(/^(?:.*\/)?node_modules\//, '')
    if (isDevOnlyRoot(pkgName)) continue
    seen.add(loc)
    const entry = lockPackages[loc]
    for (const dep of Object.keys(entry?.dependencies || {})) {
      if (dep === 'node-addon-api' || isDevOnlyRoot(dep)) continue
      const child = resolveLockPackage(lockPackages, dep, loc)
      if (child && !seen.has(child)) stack.push(child)
    }
  }
  return [...seen].sort()
}

function buildNotices(pkgMeta, lockPackages, copiedRuntimeDeps, baseDir) {
  const notices = []
  for (const name of collectProductionNoticePackages(pkgMeta, lockPackages, copiedRuntimeDeps)) {
    if (!name || name.includes('..') || name.includes('\\') || !name.startsWith('node_modules/')) continue
    const dirPath = path.resolve(baseDir, name)
    if (!fs.existsSync(dirPath)) continue
    const license = fs.readdirSync(dirPath).find((f) => /^licen[sc]e(?:-mit)?(?:\.(?:md|txt))?$/i.test(f))
    if (license && fs.statSync(path.join(dirPath, license)).isFile())
      notices.push(name + '\n' + fs.readFileSync(path.join(dirPath, license), 'utf8'))
  }
  return notices.join('\n\n')
}

function stage() {
  process.chdir(ROOT)
  const dir = 'artifacts/resources',
    out = dir + '/app'
  fs.rmSync(dir, { recursive: true, force: true })
  fs.mkdirSync(out, { recursive: true })

  copy('desktop', out + '/desktop', (_sub, f) => shouldIncludeDesktopFile(f))
  if (fs.existsSync('dist')) copy('dist', out + '/dist', (_sub, f) => !f.endsWith('.map'))
  fs.writeFileSync(
    out + '/package.json',
    JSON.stringify({
      name: 'jarvis',
      productName: 'Jarvis',
      main: meta.main,
      version: meta.version,
      license: meta.license,
    }),
  )

  const deps = new Set()
  function include(name, parent = '') {
    // npm may nest a version under its consumer. Preserve the resolved layout.
    let src
    for (let base = parent; ; base = path.posix.dirname(base)) {
      const candidate = path.posix.join(base, 'node_modules', name)
      if (fs.existsSync(candidate + '/package.json')) {
        src = candidate
        break
      }
      if (!base || base === '.') throw new Error('Missing runtime package ' + name)
    }
    if (deps.has(src)) return
    deps.add(src)
    copy(
      src,
      out + '/' + src,
      (sub) => shouldIncludeRuntimeEntry(sub, src, false),
      (sub) => shouldIncludeRuntimeEntry(sub, src, true),
    )
    const { dependencies = {} } = JSON.parse(fs.readFileSync(src + '/package.json', 'utf8'))
    for (const k of Object.keys(dependencies)) if (k !== 'node-addon-api') include(k, src)
  }
  for (const dep of RUNTIME_PACKAGES) include(dep)

  const pyFile = (sub) => shouldIncludePythonEntry(sub, false)
  const pyDir = (sub) => shouldIncludePythonEntry(sub, true)
  copy('service', dir + '/service', pyFile, pyDir)
  copy('../connectors/jarvis_connectors', dir + '/service/connectors/jarvis_connectors', pyFile, pyDir)
  copy('../macOS/Resources/JarvisID/connector_sources.py', dir + '/service/connector_sources.py')
  // Ship the audited SSH release sources only. No user directories, state, or keys.
  const remote = dir + '/service/JarvisRemote'
  fs.mkdirSync(remote, { recursive: true })
  for (const file of ['deploy.py', 'jarvis_remote_daemon.py', 'peer_mcp.py'])
    copy('../macOS/Resources/JarvisRemote/' + file, remote + '/' + file)
  copy('../connectors/jarvis_connectors/codex_remote/reader.py', remote + '/codex_reader.py')
  for (const file of ['codex_webrtc.py', 'local_voice.py'])
    copy('../macOS/Resources/JarvisVoice/' + file, dir + '/service/' + file)

  pruneEmptyDirs(dir)

  // Include attribution only for shipped runtime packages and bundled renderer libraries.
  const lockPackages = require('../package-lock.json').packages
  fs.writeFileSync(out + '/notices.txt', buildNotices(meta, lockPackages, deps, ROOT))
  console.log(out, deps.size, 'runtime packages')
}

if (require.main === module) stage()

module.exports = {
  QA_FIXTURES,
  RUNTIME_PACKAGES,
  DEV_ONLY_ROOTS,
  isDevOnlyRoot,
  shouldIncludeDesktopFile,
  shouldIncludeRuntimeEntry,
  shouldIncludePythonEntry,
  collectProductionNoticePackages,
  buildNotices,
  stage,
}
