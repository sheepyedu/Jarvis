'use strict'
const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const crypto = require('node:crypto')
const { execFileSync, spawnSync } = require('node:child_process')
const { pathToFileURL } = require('node:url')

const ROOT = path.resolve(__dirname, '..')
const PACKAGE_SCRIPT = path.join(ROOT, 'tools', 'package.cjs')
const PORTABLE_ZIP_SCRIPT = path.join(ROOT, 'tools', 'portable-zip.py')
const HARDEN_FUSES_SCRIPT = path.join(ROOT, 'tools', 'harden-fuses.mjs')
const MAIN_CJS = path.join(ROOT, 'desktop', 'main.cjs')
const STAGED_MAIN_CJS = path.join(ROOT, 'artifacts', 'resources', 'app', 'desktop', 'main.cjs')

function makePeBuffer({ machine = 0x8664, eLfanew = 0x80, payload = Buffer.alloc(0) } = {}) {
  const headerSize = Math.max(eLfanew + 64, 0x100)
  const buf = Buffer.alloc(headerSize + payload.length)
  buf[0] = 0x4d // 'M'
  buf[1] = 0x5a // 'Z'
  buf.writeUInt32LE(eLfanew, 0x3c)
  buf.write('PE\0\0', eLfanew, 'ascii')
  buf.writeUInt16LE(machine, eLfanew + 4)
  if (payload.length) payload.copy(buf, headerSize)
  return buf
}

function makeSyntheticElectronPe({
  machine = 0x8664,
  wireVersion = 0x01,
  fuses = '10110001',
  duplicateSentinel = false,
  omitSentinel = false,
} = {}) {
  const sentinel = Buffer.from('dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX', 'ascii')
  const parts = [Buffer.from('JARVIS_SYNTHETIC_SECTION_START\0', 'ascii')]
  if (!omitSentinel) {
    const fuseBytes = Buffer.from(fuses, 'ascii')
    const block = Buffer.concat([sentinel, Buffer.from([wireVersion, fuseBytes.length]), fuseBytes])
    parts.push(block)
    if (duplicateSentinel) {
      parts.push(Buffer.alloc(32, 0x90))
      parts.push(block)
    }
  }
  parts.push(Buffer.from('JARVIS_SYNTHETIC_SECTION_END\0', 'ascii'))
  return makePeBuffer({ machine, payload: Buffer.concat(parts) })
}

function walkFiles(dir, base = dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name)
    const rel = path.relative(base, full).replaceAll('\\', '/')
    if (entry.isDirectory()) {
      out.push({ rel, full, dir: true })
      walkFiles(full, base, out)
    } else {
      out.push({ rel, full, dir: false })
    }
  }
  return out
}

function createCleanPortableRoot(tmpRoot, source = 'Jarvis') {
  const app = path.join(tmpRoot, source)
  const write = (rel, content) => {
    const full = path.join(app, rel)
    fs.mkdirSync(path.dirname(full), { recursive: true })
    fs.writeFileSync(full, content)
  }
  const x64Exe = makeSyntheticElectronPe({ machine: 0x8664 })
  const x64Dll = makePeBuffer({ machine: 0x8664, payload: Buffer.from('dll-body') })
  write('Jarvis.exe', x64Exe)
  write('resources/ffmpeg.exe', x64Exe)
  write('resources/runtime/python.exe', x64Exe)
  write('resources/runtime/Lib/site-packages/certifi/cacert.pem', '-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n')
  write('resources/app/package.json', JSON.stringify({ name: 'jarvis', version: '1.3.0', main: 'desktop/main.cjs' }))
  write('resources/app/notices.txt', 'node_modules/react\nMIT License\n\nnode_modules/ws\nMIT License\n')
  write('resources/app/dist/index.html', '<!doctype html><html><body>Jarvis</body></html>')
  write('resources/app/desktop/main.cjs', "'use strict'\n")
  write('resources/app/node_modules/node-pty/prebuilds/win32-x64/conpty.node', x64Dll)
  write('resources/app/node_modules/node-pty/prebuilds/win32-x64/conpty/conpty.dll', x64Dll)
  write('resources/service/sources.py', 'SOURCES = []\n')
  return app
}

function runPortableZip(tmpRoot, source = 'Jarvis') {
  return spawnSync('python3', [PORTABLE_ZIP_SCRIPT, tmpRoot, '--source', source], {
    encoding: 'utf8',
  })
}

function runMainInChild({ mainPath, isPackaged, argv, env = {} }) {
  const runner = `
    'use strict'
    const Module = require('node:module')
    const fs = require('node:fs')
    const path = require('node:path')
    const os = require('node:os')
    const userData = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-main-userdata-'))
    const calls = { setPath: [], appUserModelId: null, quit: false }
    const fakeElectron = {
      app: {
        isPackaged: ${JSON.stringify(isPackaged)},
        setName() {},
        getPath(name) { return name === 'userData' ? userData : path.join(userData, name) },
        setPath(name, dir) { calls.setPath.push([name, dir]) },
        setAppUserModelId(id) { calls.appUserModelId = id },
        getVersion() { return '1.3.0' },
        requestSingleInstanceLock() { return false },
        quit() { calls.quit = true },
        on() {},
        whenReady() { return new Promise(() => {}) },
      },
      BrowserWindow: function() {},
      ipcMain: { on() {}, handle() {} },
      session: { defaultSession: { setPermissionCheckHandler() {}, setPermissionRequestHandler() {} } },
      protocol: { registerSchemesAsPrivileged() {} },
      shell: {},
      safeStorage: { isEncryptionAvailable: () => false },
      dialog: {},
      Notification: function() {},
      net: {},
      nativeTheme: { shouldUseDarkColors: true, on() {} },
      systemPreferences: { on() {} },
      Menu: { setApplicationMenu() {}, buildFromTemplate() { return {} } },
      Tray: function() {},
    }
    const origLoad = Module._load
    Module._load = function(request, parent, isMain) {
      if (request === 'electron') return fakeElectron
      return origLoad.apply(this, arguments)
    }
    process.argv = ${JSON.stringify(argv)}
    const mod = require(${JSON.stringify(mainPath)})
    const resolved = mod.resolveSandboxMode()
    fs.rmSync(userData, { recursive: true, force: true })
    process.stdout.write(JSON.stringify({ resolved, calls }))
  `
  const res = spawnSync(process.execPath, ['-e', runner], {
    encoding: 'utf8',
    env: { ...process.env, ...env },
  })
  return res
}

test('package.cjs stages clean production resources without QA fixtures, ARM64/winpty/test bloat, or dev notices', () => {
  const pkgTools = require(PACKAGE_SCRIPT)
  execFileSync(process.execPath, [PACKAGE_SCRIPT], { cwd: ROOT, stdio: 'pipe' })

  const staged = path.join(ROOT, 'artifacts', 'resources')
  const entries = walkFiles(staged)
  const rels = entries.map((e) => e.rel)

  // 1. QA fixtures MUST NOT be shipped
  assert.ok(!rels.some((r) => r.endsWith('/agents-fixture.cjs') || r === 'app/desktop/agents-fixture.cjs'))
  assert.ok(
    !rels.some((r) => r.endsWith('/desktop-channel-fixture.cjs') || r === 'app/desktop/desktop-channel-fixture.cjs'),
  )
  assert.ok(rels.includes('app/desktop/main.cjs'))
  assert.ok(rels.includes('app/desktop/agents.cjs'))
  assert.ok(rels.includes('app/desktop/terminal.cjs'))

  // 2. No third_party, deps/winpty, non-x64 prebuilds, or JS/Python test files
  assert.ok(!rels.some((r) => /(?:^|\/)third_party(?:\/|$)/i.test(r)), 'third_party/ must be excluded')
  assert.ok(!rels.some((r) => /deps\/winpty/i.test(r)), 'deps/winpty/ must be excluded')
  assert.ok(!rels.some((r) => /win32-arm64|win10-arm64|darwin-arm64|darwin-x64|linux-x64/i.test(r)))
  assert.ok(!rels.some((r) => /(?:^|\/)(?:__tests__|tests|test)(?:\/|$)/i.test(r)))
  assert.ok(!rels.some((r) => /(?:\.test|\.spec)\.[cm]?[jt]s$/i.test(r)))
  assert.ok(!rels.some((r) => /(?:^|\/)(?:test_[^/]+|[^/]+_test)\.py$/i.test(r)))
  assert.ok(!rels.some((r) => /certifi\/tests/i.test(r)))
  assert.ok(!rels.some((r) => /\.pdb$/i.test(r)))

  // 3. Required Windows x64 prebuilds remain intact and are pure x64 PE (0x8664)
  for (const requiredPrebuild of [
    'app/node_modules/node-pty/prebuilds/win32-x64/conpty.node',
    'app/node_modules/node-pty/prebuilds/win32-x64/conpty/conpty.dll',
    'app/node_modules/node-pty/prebuilds/win32-x64/conpty/OpenConsole.exe',
    'app/node_modules/node-pty/prebuilds/win32-x64/pty.node',
    'app/node_modules/node-pty/prebuilds/win32-x64/winpty.dll',
    'app/node_modules/node-pty/prebuilds/win32-x64/winpty-agent.exe',
  ]) {
    assert.ok(rels.includes(requiredPrebuild), `Missing required x64 prebuild: ${requiredPrebuild}`)
    const buf = fs.readFileSync(path.join(staged, requiredPrebuild))
    assert.equal(buf.subarray(0, 2).toString('ascii'), 'MZ')
    const eLfanew = buf.readUInt32LE(0x3c)
    assert.equal(buf.subarray(eLfanew, eLfanew + 4).toString('ascii'), 'PE\0\0')
    assert.equal(buf.readUInt16LE(eLfanew + 4), 0x8664, `Expected x64 PE machine for ${requiredPrebuild}`)
  }

  // 4. Staged runtime dependencies remain loadable
  const stagedQr = require(path.join(staged, 'app', 'node_modules', 'qrcode'))
  const stagedWs = require(path.join(staged, 'app', 'node_modules', 'ws'))
  assert.equal(typeof stagedQr.toDataURL, 'function')
  assert.equal(typeof stagedWs.WebSocketServer, 'function')

  // 5. Python filter excludes test files & certifi/tests/
  assert.equal(pkgTools.shouldIncludePythonEntry('/tests', true), false)
  assert.equal(pkgTools.shouldIncludePythonEntry('/tests/test_sync.py', false), false)
  assert.equal(pkgTools.shouldIncludePythonEntry('/connector_test.py', false), false)
  assert.equal(pkgTools.shouldIncludePythonEntry('/test_connector.py', false), false)
  assert.equal(pkgTools.shouldIncludePythonEntry('/certifi/tests/test_certifi.py', false), false)
  assert.equal(pkgTools.shouldIncludePythonEntry('/sources.py', false), true)

  // 6. Accurate production-only notices.txt
  const notices = fs.readFileSync(path.join(staged, 'app', 'notices.txt'), 'utf8')
  assert.match(notices, /^node_modules\/react$/m)
  assert.match(notices, /^node_modules\/ws$/m)
  assert.match(notices, /^node_modules\/qrcode$/m)
  assert.match(notices, /^node_modules\/node-pty$/m)
  for (const devPkg of [
    'playwright-core',
    'vite',
    'typescript',
    'esbuild',
    'electron',
    'prettier',
    'eslint',
    'resedit',
    'jsqr',
    '@types/react',
    '@types/react-dom',
  ]) {
    const headingRe = new RegExp(`^node_modules/(?:.*/node_modules/)?${devPkg.replace('/', '\\/')}$`, 'm')
    assert.equal(headingRe.test(notices), false, `Dev dependency ${devPkg} must not appear in notices.txt`)
  }
})

test('harden-fuses.mjs inspects and patches Electron Fuse v1 cleanly on buffer and file with full safety guards', async () => {
  const { inspectFuses, applyFuses } = await import(pathToFileURL(HARDEN_FUSES_SCRIPT).href)

  // Pure buffer roundtrip
  const orig = makeSyntheticElectronPe({ fuses: '10110001' })
  const snapshot = Buffer.from(orig)
  const before = inspectFuses(orig)
  assert.equal(before.wireVersion, 1)
  assert.equal(before.fuseCount, 8)
  assert.equal(before.pe.machine, 0x8664)
  assert.equal(before.fuses.RunAsNode.raw, '1')
  assert.equal(before.fuses.EnableNodeOptionsEnvironmentVariable.raw, '1')
  assert.equal(before.fuses.EnableNodeCliInspectArguments.raw, '1')
  assert.equal(before.fuses.GrantFileProtocolExtraPrivileges.raw, '1')

  const applied = applyFuses(orig)
  assert.equal(Buffer.compare(orig, snapshot), 0, 'Input buffer must not be mutated in place')
  assert.equal(applied.buffer.length, orig.length, 'Patched executable must keep exact byte length')
  assert.equal(applied.after.RunAsNode.raw, '1')
  assert.equal(applied.after.EnableCookieEncryption.raw, '0')
  assert.equal(applied.after.EnableNodeOptionsEnvironmentVariable.raw, '0')
  assert.equal(applied.after.EnableNodeCliInspectArguments.raw, '0')
  assert.equal(applied.after.EnableEmbeddedAsarIntegrityValidation.raw, '0')
  assert.equal(applied.after.OnlyLoadAppFromAsar.raw, '0')
  assert.equal(applied.after.LoadBrowserProcessSpecificV8Snapshot.raw, '0')
  assert.equal(applied.after.GrantFileProtocolExtraPrivileges.raw, '1')
  assert.equal(applied.changed.length, 2)

  // Optional --asar / --only-asar opt-in
  const withAsar = applyFuses(orig, { asar: true, onlyAsar: true })
  assert.equal(withAsar.after.EnableEmbeddedAsarIntegrityValidation.raw, '1')
  assert.equal(withAsar.after.OnlyLoadAppFromAsar.raw, '1')
  assert.equal(withAsar.after.RunAsNode.raw, '1')

  // CLI atomic file patching roundtrip
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-fuses-'))
  try {
    const exePath = path.join(tmpDir, 'Jarvis.exe')
    fs.writeFileSync(exePath, orig)

    const inspectOut = JSON.parse(
      execFileSync(process.execPath, [HARDEN_FUSES_SCRIPT, '--inspect', exePath], { encoding: 'utf8' }),
    )
    assert.equal(inspectOut.fuses.EnableNodeOptionsEnvironmentVariable.raw, '1')
    assert.equal(inspectOut.fuses.EnableNodeCliInspectArguments.raw, '1')

    const applyOut = JSON.parse(
      execFileSync(process.execPath, [HARDEN_FUSES_SCRIPT, '--apply', exePath], { encoding: 'utf8' }),
    )
    assert.equal(applyOut.byteLength, orig.length)
    assert.equal(fs.statSync(exePath).size, orig.length)
    assert.equal(applyOut.after.RunAsNode.raw, '1')
    assert.equal(applyOut.after.EnableNodeOptionsEnvironmentVariable.raw, '0')
    assert.equal(applyOut.after.EnableNodeCliInspectArguments.raw, '0')
    assert.deepEqual(fs.readdirSync(tmpDir), ['Jarvis.exe'], 'No temporary files left behind')

    // Idempotent second --apply
    const secondApply = JSON.parse(
      execFileSync(process.execPath, [HARDEN_FUSES_SCRIPT, '--apply', exePath], { encoding: 'utf8' }),
    )
    assert.deepEqual(secondApply.changed, [])
    assert.equal(secondApply.after.RunAsNode.raw, '1')
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true })
  }

  // Safety checks: missing sentinel, duplicate sentinel, wrong wire version, disabled RunAsNode, non-PE
  assert.throws(() => inspectFuses(makeSyntheticElectronPe({ omitSentinel: true })), /sentinel not found/i)
  assert.throws(() => applyFuses(makeSyntheticElectronPe({ omitSentinel: true })), /sentinel not found/i)
  assert.throws(() => inspectFuses(makeSyntheticElectronPe({ duplicateSentinel: true })), /Multiple.*sentinel/i)
  assert.throws(() => applyFuses(makeSyntheticElectronPe({ duplicateSentinel: true })), /Multiple.*sentinel/i)
  assert.throws(() => inspectFuses(makeSyntheticElectronPe({ wireVersion: 0x02 })), /wire version/i)
  assert.throws(() => applyFuses(makeSyntheticElectronPe({ fuses: '00110001' })), /RunAsNode/i)
  assert.throws(() => applyFuses(makeSyntheticElectronPe({ fuses: '10r10001' })), /removed fuse/i)
  assert.throws(() => inspectFuses(Buffer.from('SHORT')), /too small/i)
  assert.throws(
    () => inspectFuses(Buffer.concat([Buffer.alloc(128, 0x41), Buffer.from('dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX\x01\x0810110001')])),
    /MZ/,
  )
})

test('portable-zip.py accepts clean x64 PE staging and rejects fixtures, ARM64/Mach-O/ELF binaries, and dev notices', () => {
  // 1. Clean x64 PE staging passes
  const cleanRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-pzip-clean-'))
  try {
    createCleanPortableRoot(cleanRoot)
    const ok = runPortableZip(cleanRoot)
    assert.equal(ok.status, 0, `Expected clean build to succeed: ${ok.stderr}`)
    const zipPath = path.join(cleanRoot, 'artifacts', 'Jarvis-Windows-x64-preview.zip')
    const shaPath = path.join(cleanRoot, 'artifacts', 'Jarvis-Windows-x64-preview.zip.sha256')
    assert.ok(fs.existsSync(zipPath))
    const actualSha = crypto.createHash('sha256').update(fs.readFileSync(zipPath)).digest('hex')
    assert.equal(fs.readFileSync(shaPath, 'ascii').trim(), `${actualSha}  Jarvis-Windows-x64-preview.zip`)
  } finally {
    fs.rmSync(cleanRoot, { recursive: true, force: true })
  }

  // 2. Rejections
  const badCases = [
    {
      name: 'QA fixture agents-fixture.cjs',
      mutate: (app) => fs.writeFileSync(path.join(app, 'resources/app/desktop/agents-fixture.cjs'), '// qa'),
      expectErr: /QA fixture/i,
    },
    {
      name: 'QA fixture desktop-channel-fixture.cjs',
      mutate: (app) => fs.writeFileSync(path.join(app, 'resources/app/desktop/desktop-channel-fixture.cjs'), '// qa'),
      expectErr: /QA fixture/i,
    },
    {
      name: 'ARM64 PE (0xAA64) binary',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/node_modules/node-pty/prebuilds/win32-x64/arm.dll'),
          makePeBuffer({ machine: 0xaa64 }),
        ),
      expectErr: /ARM64 PE/i,
    },
    {
      name: 'x86 non-x64 PE (0x014C) binary',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/node_modules/node-pty/prebuilds/win32-x64/x86.dll'),
          makePeBuffer({ machine: 0x014c }),
        ),
      expectErr: /Non-x64 PE/i,
    },
    {
      name: 'Mach-O (0xCFFAEDFE) native binary',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/node_modules/node-pty/prebuilds/win32-x64/mac.node'),
          Buffer.concat([Buffer.from([0xcf, 0xfa, 0xed, 0xfe]), Buffer.alloc(128)]),
        ),
      expectErr: /Mach-O/i,
    },
    {
      name: 'Mach-O big-endian (0xFEEDFACF) native binary',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/node_modules/node-pty/prebuilds/win32-x64/macbe.dll'),
          Buffer.concat([Buffer.from([0xfe, 0xed, 0xfa, 0xcf]), Buffer.alloc(128)]),
        ),
      expectErr: /Mach-O/i,
    },
    {
      name: 'Mach-O universal fat (0xCAFEBABE) binary',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/node_modules/node-pty/prebuilds/win32-x64/fat.node'),
          Buffer.concat([Buffer.from([0xca, 0xfe, 0xba, 0xbe]), Buffer.alloc(128)]),
        ),
      expectErr: /Mach-O/i,
    },
    {
      name: 'ELF (\\x7fELF) binary',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/runtime/Lib/site-packages/mod.pyd'),
          Buffer.concat([Buffer.from('\x7fELF', 'latin1'), Buffer.alloc(128)]),
        ),
      expectErr: /ELF/i,
    },
    {
      name: 'third_party/conpty artifact',
      mutate: (app) => {
        const p = path.join(app, 'resources/app/node_modules/node-pty/third_party/conpty/conpty.dll')
        fs.mkdirSync(path.dirname(p), { recursive: true })
        fs.writeFileSync(p, makePeBuffer({ machine: 0x8664 }))
      },
      expectErr: /Forbidden.*third_party/i,
    },
    {
      name: 'win32-arm64 prebuild directory',
      mutate: (app) => {
        const p = path.join(app, 'resources/app/node_modules/node-pty/prebuilds/win32-arm64/conpty.node')
        fs.mkdirSync(path.dirname(p), { recursive: true })
        fs.writeFileSync(p, makePeBuffer({ machine: 0x8664 }))
      },
      expectErr: /Forbidden.*win32-arm64/i,
    },
    {
      name: 'deps/winpty artifact',
      mutate: (app) => {
        const p = path.join(app, 'resources/app/node_modules/node-pty/deps/winpty/Makefile')
        fs.mkdirSync(path.dirname(p), { recursive: true })
        fs.writeFileSync(p, 'all:\n')
      },
      expectErr: /Forbidden.*winpty/i,
    },
    {
      name: 'certifi/tests/ artifact',
      mutate: (app) => {
        const p = path.join(app, 'resources/runtime/Lib/site-packages/certifi/tests/test_certifi.py')
        fs.mkdirSync(path.dirname(p), { recursive: true })
        fs.writeFileSync(p, 'def test_ok(): pass\n')
      },
      expectErr: /Forbidden.*certifi\/tests/i,
    },
    {
      name: 'JS test file inside resources/app',
      mutate: (app) => {
        const p = path.join(app, 'resources/app/node_modules/node-pty/lib/terminal.test.js')
        fs.mkdirSync(path.dirname(p), { recursive: true })
        fs.writeFileSync(p, 'test()\n')
      },
      expectErr: /Test file not allowed/i,
    },
    {
      name: 'dev-only playwright-core in notices.txt',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/notices.txt'),
          'node_modules/react\nMIT\n\nnode_modules/playwright-core\nApache-2.0\n',
        ),
      expectErr: /Dev-only dependency.*playwright-core/i,
    },
    {
      name: 'dev-only vite in notices.txt',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/notices.txt'),
          'node_modules/react\nMIT\n\nnode_modules/vite\nMIT\n',
        ),
      expectErr: /Dev-only dependency.*vite/i,
    },
    {
      name: 'dev-only typescript in notices.txt',
      mutate: (app) =>
        fs.writeFileSync(
          path.join(app, 'resources/app/notices.txt'),
          'node_modules/react\nMIT\n\nnode_modules/typescript\nApache-2.0\n',
        ),
      expectErr: /Dev-only dependency.*typescript/i,
    },
  ]

  for (const tc of badCases) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-pzip-bad-'))
    try {
      const app = createCleanPortableRoot(dir)
      tc.mutate(app)
      const res = runPortableZip(dir)
      assert.notEqual(res.status, 0, `Expected portable-zip.py to reject: ${tc.name}`)
      assert.match(res.stderr, tc.expectErr, `Unexpected stderr for ${tc.name}: ${res.stderr}`)
      assert.equal(fs.existsSync(path.join(dir, 'artifacts', 'Jarvis-Windows-x64-preview.zip')), false)
    } finally {
      fs.rmSync(dir, { recursive: true, force: true })
    }
  }
})

test('main.cjs app.isPackaged guard disables --jarvis-qa in packaged production builds while preserving unpacked dev QA', () => {
  const qaRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-qa-guard-'))
  try {
    // 1. Packaged build + --jarvis-qa (without JARVIS_ALLOW_PACKAGED_QA) -> disabled
    const packagedBlocked = runMainInChild({
      mainPath: MAIN_CJS,
      isPackaged: true,
      argv: ['Jarvis.exe', '--jarvis-qa', `--qa-root=${qaRoot}`],
      env: { JARVIS_ALLOW_PACKAGED_QA: '' },
    })
    assert.equal(packagedBlocked.status, 0, packagedBlocked.stderr)
    const r1 = JSON.parse(packagedBlocked.stdout)
    assert.equal(r1.resolved, false)
    assert.equal(r1.calls.setPath.length, 0)
    assert.ok(!String(r1.calls.appUserModelId).endsWith('.Tests'))

    // 2. Packaged build + --jarvis-qa WITHOUT --qa-root -> cleanly ignored, does not throw
    const packagedNoQaRoot = runMainInChild({
      mainPath: MAIN_CJS,
      isPackaged: true,
      argv: ['Jarvis.exe', '--jarvis-qa'],
      env: { JARVIS_ALLOW_PACKAGED_QA: '' },
    })
    assert.equal(packagedNoQaRoot.status, 0, packagedNoQaRoot.stderr)
    assert.equal(JSON.parse(packagedNoQaRoot.stdout).resolved, false)

    // 3. Packaged production staging (no agents-fixture.cjs) even WITH JARVIS_ALLOW_PACKAGED_QA=1 -> STILL disabled
    assert.ok(fs.existsSync(STAGED_MAIN_CJS), 'Staged main.cjs must exist after package.cjs test')
    const stagedBlockedEvenWithEnv = runMainInChild({
      mainPath: STAGED_MAIN_CJS,
      isPackaged: true,
      argv: ['Jarvis.exe', '--jarvis-qa', `--qa-root=${qaRoot}`],
      env: { JARVIS_ALLOW_PACKAGED_QA: '1' },
    })
    assert.equal(stagedBlockedEvenWithEnv.status, 0, stagedBlockedEvenWithEnv.stderr)
    const r3 = JSON.parse(stagedBlockedEvenWithEnv.stdout)
    assert.equal(r3.resolved, false)
    assert.equal(r3.calls.setPath.length, 0)
    assert.ok(!String(r3.calls.appUserModelId).endsWith('.Tests'))

    // 4. Unpacked dev/test Electron launch (!app.isPackaged) + --jarvis-qa -> enabled seamlessly
    const unpackedAllowed = runMainInChild({
      mainPath: MAIN_CJS,
      isPackaged: false,
      argv: ['electron', '.', '--jarvis-qa', `--qa-root=${qaRoot}`],
      env: { JARVIS_ALLOW_PACKAGED_QA: '' },
    })
    assert.equal(unpackedAllowed.status, 0, unpackedAllowed.stderr)
    const r4 = JSON.parse(unpackedAllowed.stdout)
    assert.equal(r4.resolved, true)
    assert.ok(r4.calls.setPath.length >= 5)
    assert.ok(String(r4.calls.appUserModelId).endsWith('.Tests'))
  } finally {
    fs.rmSync(qaRoot, { recursive: true, force: true })
  }
})

test('README.md and docs/*.md contain zero dead native.md links or broken relative markdown links', () => {
  const mdFiles = [path.join(ROOT, 'README.md')]
  const docsDir = path.join(ROOT, 'docs')
  for (const e of walkFiles(docsDir)) {
    if (!e.dir && e.rel.endsWith('.md')) mdFiles.push(e.full)
  }
  const linkRe = /\[[^\]]+\]\(([^)]+)\)/g
  for (const file of mdFiles) {
    const text = fs.readFileSync(file, 'utf8')
    assert.equal(/\bnative\.md\b/.test(text), false, `Dead native.md reference in ${file}`)
    for (const match of text.matchAll(linkRe)) {
      const target = match[1].split('#')[0]
      if (!target || target.includes('://') || target.startsWith('mailto:')) continue
      const resolved = path.resolve(path.dirname(file), target)
      assert.ok(fs.existsSync(resolved), `Broken link (${match[1]}) in ${path.relative(ROOT, file)}`)
    }
  }
})
