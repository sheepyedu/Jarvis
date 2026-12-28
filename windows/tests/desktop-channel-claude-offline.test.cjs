'use strict'
// Explicit opt-in. A disposable client profile, mock Messages endpoint and
// separate child are essential: nativeRun never applies Work API credentials.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { mock, config } = require('./native-messages.cjs')
const { once } = require('node:events')
const { spawn, spawnSync } = require('node:child_process')
const { randomUUID } = require('node:crypto')
const exe = process.platform === 'win32' ? 'claude.exe' : 'claude'
async function isolated() {
  const { createAgents } = require('../desktop/agents.cjs')
  const root = process.cwd(),
    cwd = path.join(root, 'project'),
    bin = path.join(root, exe)
  const start = spawnSync(
    bin,
    ['--print', '--permission-mode', 'plan', '--output-format', 'json', 'NATIVE_FIRST'],
    { cwd, env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined }, timeout: 30000, windowsHide: true },
  )
  assert.equal(start.status, 0)
  const first = JSON.parse(start.stdout)
  assert.equal(first.result, 'REPLY_FIRST')
  const native = first.session_id
  assert.ok(native)
  const agents = createAgents({
    root: path.join(root, 'app'),
    getSecret: () =>
      JSON.stringify({
        agent: 'claude',
        path: bin,
        apiKey: 'WORK_ONLY',
        model: 'WORK_ONLY',
        baseURL: 'http://127.0.0.1:1',
      }),
  })
  const guard = setTimeout(() => agents.dispose(), 45000)
  try {
    const opts = {
      agent: 'claude',
      cwd,
      access: 'read',
      native,
      history: [{ role: 'user', content: 'WORK_ONLY' }],
      system: 'WORK_ONLY',
    }
    const events = []
    const reply = await agents.nativeRun({ ...opts, id: randomUUID(), prompt: 'NATIVE_SECOND' }, (e) =>
      events.push(e),
    )
    assert.deepEqual(reply, { sessionId: native, text: 'REPLY_SECOND' })
    assert.deepEqual(
      events.filter((e) => e.type === 'session').map((e) => e.sessionId),
      [native],
    )
    assert.equal(
      events
        .filter((e) => e.type === 'delta')
        .map((e) => e.text)
        .join(''),
      'REPLY_SECOND',
    )
    const files = fs
      .readdirSync(path.join(root, 'profile', 'projects'), { recursive: true })
      .filter((file) => file.endsWith(native + '.jsonl'))
    assert.equal(files.length, 1)
    const history = fs.readFileSync(path.join(root, 'profile', 'projects', files[0]), 'utf8')
    assert.ok(
      history.includes('NATIVE_SECOND') && history.includes('REPLY_SECOND') && !history.includes('WORK_ONLY'),
    )
    await assert.rejects(
      agents.nativeRun({ ...opts, id: randomUUID(), native: randomUUID(), prompt: 'NEVER_SEND' }),
    )
  } finally {
    clearTimeout(guard)
    agents.dispose()
  }
}
if (process.argv[2] === '--disposable-profile')
  isolated().catch((e) => {
    // Print only a safe diagnostic category, never the CLI's stderr or profile.
    process.stderr.write(
      (/^desktop_[a-z]+$/.test(e.code) ? e.code : 'fixture_failed') +
        ' ' +
        String(e.stack).match(/desktop-channel-claude-offline\.test\.cjs:\d+/)?.[0],
    )
    process.exitCode = 1
  })
else if (process.env.JARVIS_OFFLINE_CLAUDE_NATIVE) {
  const { test } = require('node:test')
  test(
    'Real Claude Code · native CLI --resume preserves one session and never recreates a missing target',
    { timeout: 100000 },
    async (t) => {
      const source = process.env.JARVIS_OFFLINE_CLAUDE_NATIVE
      assert.ok(path.isAbsolute(source) && fs.statSync(source).isFile())
      assert.ok(['darwin', 'win32'].includes(process.platform))
      if (process.platform === 'win32') {
        assert.ok(
          /^[a-z]:[\\/]/i.test(process.env.JARVIS_TEST_ROOT || ''),
          'Use an explicit disposable Windows test root',
        )
        assert.ok(/^[a-z]:[\\/]/i.test(source), 'Use a local Windows executable')
      }
      const root = fs.realpathSync(
        fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'claude-native-')),
      )
      t.after(() => fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 }))
      if (process.platform === 'darwin') assert.ok(!root.startsWith(os.homedir() + '/'))
      for (const dir of ['project', 'app', 'desktop', 'tests', 'profile']) fs.mkdirSync(path.join(root, dir))
      fs.copyFileSync(source, path.join(root, exe), fs.constants.COPYFILE_FICLONE)
      if (process.platform === 'darwin') fs.chmodSync(path.join(root, exe), 0o700)
      const script = path.join(root, 'tests', path.basename(__filename))
      fs.copyFileSync(__filename, script)
      fs.copyFileSync(
        path.join(__dirname, 'native-messages.cjs'),
        path.join(root, 'tests', 'native-messages.cjs'),
      )
      const directory = path.resolve(__dirname, '../desktop')
      for (const file of fs.readdirSync(directory))
        if (/^(agents(?:-[a-z]+)?|desktop-channel|terminal)\.cjs$/.test(file))
          fs.copyFileSync(path.join(directory, file), path.join(root, 'desktop', file))
      const calls = [],
        problems = [],
        server = mock(calls, problems)
      server.listen(0, '127.0.0.1')
      await once(server, 'listening')
      t.after(() => {
        server.closeAllConnections()
        server.close()
      })
      const settings = config(server)
      fs.writeFileSync(path.join(root, 'profile', 'settings.json'), JSON.stringify({ env: settings }))
      const env = {
        ...settings,
        HTTP_PROXY: 'http://127.0.0.1:1',
        HTTPS_PROXY: 'http://127.0.0.1:1',
        ALL_PROXY: 'http://127.0.0.1:1',
        HOME: root,
        USERPROFILE: root,
        APPDATA: root,
        LOCALAPPDATA: root,
        TMP: root,
        TEMP: root,
        TMPDIR: root,
        CLAUDE_CONFIG_DIR: path.join(root, 'profile'),
        PATH: '/usr/bin:/bin',
        NO_PROXY: '127.0.0.1,localhost',
      }
      const policy =
        '(version 1)(allow default)(deny network*)(allow network-outbound (remote ip "localhost:' +
        server.address().port +
        '"))' +
        '(deny file-read* file-write* (subpath "/Users"))(deny process-exec (literal "/usr/bin/security"))(deny mach-lookup (global-name "com.apple.securityd") (global-name "com.apple.secd") (global-name "com.apple.trustd"))'
      let command = process.execPath,
        args = [script, '--disposable-profile']
      if (process.platform === 'darwin') {
        args = ['-p', policy, command, ...args]
        command = '/usr/bin/sandbox-exec'
      } else {
        for (const [k, v] of Object.entries(process.env))
          if (/^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE)$/i.test(k))
            env[k] = v
        const sys = process.env.SystemRoot || 'C:\\Windows'
        env.PATH = [
          sys,
          path.join(sys, 'System32'),
          path.join(sys, 'System32', 'WindowsPowerShell', 'v1.0'),
        ].join(';')
        // A portable build runs the nested test harness with Jarvis.exe.
        // Without node mode Electron tries to open a GUI for the script.
        if (process.versions.electron) env.ELECTRON_RUN_AS_NODE = '1'
        env.HOMEDRIVE = path.parse(root).root.slice(0, 2)
        env.HOMEPATH = root.slice(2)
      }
      const child = spawn(command, args, {
        env,
        cwd: root,
        timeout: 85000,
        windowsHide: true,
        stdio: ['ignore', 'ignore', 'pipe'],
      })
      t.after(() => child.kill())
      let reason = ''
      child.stderr.on('data', (v) => (reason += v))
      const [code] = await once(child, 'close')
      t.diagnostic(JSON.stringify({ calls, problems }))
      assert.equal(
        code,
        0,
        reason.match(/(?:desktop_[a-z]+|fixture_failed)[ a-z\d.:-]*/)?.[0] || 'isolated CLI failed',
      )
      assert.deepEqual(problems, [])
      assert.deepEqual(calls, [
        { first: true, second: false, prior: false },
        { first: true, second: true, prior: true },
      ])
    },
  )
}
