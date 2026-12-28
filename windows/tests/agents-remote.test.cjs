'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { spawn, execFileSync } = require('node:child_process')
const { randomUUID } = require('node:crypto')
const { createRemoteRuntime, openTransport, boot, bundle } = require('../desktop/agents-remote.cjs')
const { createAgents } = require('../desktop/agents.cjs')
const host = { host: 'qa.invalid', user: 'fixture', port: 2233, cwd: '~' }
function registry() {
  const map = new Map(),
    hosts = [host]
  return {
    hosts,
    prefs: () => ({ hosts }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
    map,
    chat: (id) => ({ id, agent: 'codex', access: 'read', work: true, host }),
  }
}
const wait = async (predicate) => {
  const end = Date.now() + 15000
  while (!predicate()) {
    if (Date.now() > end) throw Error('Expected terminal state did not arrive')
    await new Promise((r) => setTimeout(r, 25))
  }
}
const start = { host, id: 'term', chatId: 'qa-chat', cols: 90, rows: 24, access: 'read' }
function fixture(t) {
  const store = registry(),
    events = []
  let attempts = 0
  const rt = createRemoteRuntime({
    store,
    sandbox: true,
    emit: (_, e) => events.push(e),
    launch() {
      attempts++
      throw Error('No SSH allowed in QA')
    },
  })
  t.after(() => {
    rt.dispose()
    assert.equal(attempts, 0)
  })
  return { rt, events, store, call: rt.handle }
}
test('No implicit installation from settings or connection check', async (t) => {
  const { call, store } = fixture(t)
  assert.equal((await call('remoteState', { host })).enabled, false)
  await assert.rejects(call('remoteCheck', { host }), /not installed/)
  await assert.rejects(call('remoteInstall', { host }))
  await assert.rejects(call('remoteInstall', { host, confirmed: 'true' }))
  assert.equal(store.map.size, 0)
})
for (const changed of [
  { host: 'another.invalid' },
  { port: 2222 },
  { user: 'different' },
  { cwd: '~/other' },
  { identityFile: __filename },
]) {
  test('Refuse unsaved ' + Object.keys(changed)[0] + ' even with a confirmation flag', async (t) => {
    const { call } = fixture(t)
    await assert.rejects(
      call('remoteInstall', { host: { ...host, ...changed }, confirmed: true }),
      /saved SSH host/,
    )
  })
}
test('Explicit QA installation, activation and clean local disconnect', async (t) => {
  const { call, store } = fixture(t)
  const installed = await call('remoteInstall', { host, confirmed: true })
  assert.ok(installed.enabled && installed.simulated)
  assert.equal((await call('remoteCheck', { host })).status, 'connected')
  await assert.rejects(call('remoteForget', { host }))
  assert.equal((await call('remoteForget', { host, confirmed: true })).enabled, false)
  assert.ok((await call('remoteCheck', { host })).enabled)
  assert.ok(!JSON.stringify([...store.map]).includes('auth_token'))
})
test('One Work profile restores the same PTY and cannot accidentally send a command twice', async (t) => {
  const { call, events, store } = fixture(t)
  await call('remoteInstall', { host, confirmed: true })
  const open = await call('terminalStart', start)
  assert.ok(open.persistent && !open.resumed)
  const input = 'echo example'
  await call('terminalInput', { id: start.id, data: input + '\r' })
  await wait(() => events.some((e) => e.data?.includes(input)))
  await call('terminalSize', { id: start.id, cols: 131, rows: 46 })
  await call('terminalStop', { id: start.id })
  const next = await call('terminalStart', { ...start, id: 'second' })
  assert.ok(next.resumed)
  await wait(() => events.some((e) => e.id === 'second' && e.data?.includes(input)))
  assert.equal(
    events
      .filter((e) => e.id === 'second')
      .map((e) => e.data)
      .join('')
      .split(input).length,
    2,
  )
  await assert.rejects(call('terminalEnd', { id: 'second' }))
  assert.equal(await call('terminalEnd', { id: 'second', confirmed: true }), true)
  assert.ok(events.some((e) => e.id === 'second' && e.type === 'exit'))
  assert.ok(
    !JSON.stringify([...store.map]).includes(input),
    'terminal output should not be stored in local metadata',
  )
  assert.ok(!(await call('terminalStart', { ...start, id: 'fresh' })).resumed)
})
test('Different chat, shell and CLI bindings cannot share PTY input or output', async (t) => {
  const { call, events } = fixture(t)
  await call('remoteInstall', { host, confirmed: true })
  await call('terminalStart', start)
  await call('terminalInput', { id: start.id, data: 'SYNTHETIC_A' })
  await assert.rejects(call('terminalStart', { ...start, id: 'collision' }))
  await call('terminalStart', { ...start, id: 'next', chatId: 'another' })
  await call('terminalStart', { ...start, id: 'cli', agent: 'codex' })
  await wait(
    () =>
      events.some((e) => e.id === 'next') &&
      events.some((e) => e.id === 'cli' && e.data?.includes('exec codex')),
  )
  assert.ok(
    !events.filter((e) => ['next', 'cli'].includes(e.id)).some((e) => e.data?.includes('SYNTHETIC_A')),
  )
  await call('terminalStop', { id: 'cli' })
  const reopened = await call('terminalStart', { ...start, id: 'cli2', agent: 'codex' })
  assert.equal(reopened.resumed, true)
  await wait(() => events.some((e) => e.id === 'cli2'))
  assert.equal(
    events
      .filter((e) => e.id === 'cli2')
      .map((e) => e.data)
      .join('')
      .match(/exec codex/g).length,
    1,
  )
})
test('Losing the registered SSH host prevents further interactions', async (t) => {
  const { call, store } = fixture(t)
  await call('remoteInstall', { host, confirmed: true })
  await call('terminalStart', start)
  store.hosts.length = 0
  await assert.rejects(call('terminalInput', { id: start.id, data: 'typed' }), /saved SSH host/)
  await assert.rejects(call('remoteCheck', { host }), /saved SSH host/)
  await call('terminalStop', { id: start.id })
})
test('Mismatched pinned host prevents restore', async (t) => {
  const { call, store } = fixture(t)
  await call('remoteInstall', { host, confirmed: true })
  const k = [...store.map.keys()][0]
  store.map.get(k).hostId = 'a'.repeat(32)
  await assert.rejects(call('terminalStart', start), /identity/)
  await assert.rejects(call('remoteCheck', { host }), /identity/)
})
test('IPC method handoff to the saved host runtime without a real SSH transport', async (t) => {
  const store = registry(),
    root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'agent-ssh-'))
  const a = createAgents({ root, sandbox: true, store })
  t.after(() => {
    a.dispose()
    fs.rmSync(root, { recursive: true, force: true })
  })
  await a.handle('remoteInstall', { host, confirmed: true })
  assert.equal((await a.handle('terminalStart', start)).persistent, true)
  await assert.rejects(
    a.handle('terminalStart', { ...start, id: 'missing', host: { host: 'unregistered.invalid' } }),
  )
  await a.handle('terminalStop', { id: start.id })
  await assert.rejects(
    a.run({ id: 'hidden', agent: 'codex', host: { host: 'unregistered.invalid' }, prompt: 'nothing' }),
    /saved SSH host/,
  )
})
if (process.platform === 'darwin')
  test(
    'Mac release daemon staged only in a temporary home. PTY survives two transports',
    { timeout: 65000 },
    async (t) => {
      const temp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'agent-local-pseudo-host-')))
      const store = registry(),
        replies = []
      const config = {
        store,
        sandbox: false,
        emit: (_, e) => replies.push(e),
        launch(binary, args) {
          assert.equal(binary, '/usr/bin/ssh')
          for (const f of [
            'StrictHostKeyChecking=yes',
            'ForwardAgent=no',
            'ForwardX11=no',
            'BatchMode=yes',
            'ClearAllForwardings=yes',
          ])
            assert.ok(args.includes(f))
          assert.equal(args.at(-2), host.host)
          // Replace only the SSH transport, never connect anywhere. Everything after
          // the transport is the unmodified macOS release bundle and live loopback PTY.
          return spawn('/usr/bin/python3', ['-I', '-B', '-c', boot], {
            cwd: temp,
            env: { HOME: temp, TMPDIR: temp, SHELL: '/bin/sh', PATH: '/usr/bin:/bin', LANG: 'en_US.UTF-8' },
            stdio: 'pipe',
          })
        },
      }
      let runtime = createRemoteRuntime(config)
      const pinFile = path.join(temp, '.jarvis-remote', 'state', 'daemon.json')
      t.after(async () => {
        runtime.dispose()
        if (fs.existsSync(pinFile)) {
          const pin = JSON.parse(fs.readFileSync(pinFile, 'utf8'))
          // Only terminate the daemon created by this test, never any user service.
          if (pin.release.startsWith(temp + path.sep) && Number.isSafeInteger(pin.pid) && pin.pid > 1) {
            let launch = ''
            try {
              launch = execFileSync('/bin/ps', ['-p', String(pin.pid), '-o', 'command='], {
                encoding: 'utf8',
              })
            } catch {}
            if (launch.includes(temp) && launch.includes('jarvis_remote_daemon.py')) {
              const api = async (route, body) =>
                fetch('http://127.0.0.1:' + pin.port + '/v1/pty/' + route, {
                  headers: { Authorization: 'Bearer ' + pin.auth_token },
                  method: body ? 'POST' : 'GET',
                  body: body ? JSON.stringify(body) : undefined,
                  signal: AbortSignal.timeout(3000),
                })
              try {
                const q = await (await api('list')).json()
                for (const row of q.sessions)
                  if (row.verdict === 'live') await api('stop', { session_id: row.session_id })
              } catch {}
              process.kill(pin.pid, 'SIGTERM')
            }
          }
        }
        // The deployer deliberately makes immutable release directories. Restore
        // write permission only on our own disposable test directories.
        const releases = path.join(temp, '.jarvis-remote', 'releases')
        if (fs.existsSync(releases))
          for (const r of fs.readdirSync(releases, { withFileTypes: true })) {
            if (r.isDirectory() && !r.isSymbolicLink()) fs.chmodSync(path.join(releases, r.name), 0o700)
          }
        await fs.promises.rm(temp, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
      })
      const files = bundle()
      assert.deepEqual(Object.keys(files.files).sort(), [
        'codex_reader.py',
        'deploy.py',
        'jarvis_remote_daemon.py',
        'peer_mcp.py',
      ])
      await assert.rejects(runtime.handle('remoteCheck', { host }), /not installed/)
      assert.equal(fs.existsSync(pinFile), false)
      const installed = await runtime.handle('remoteInstall', { host, confirmed: true })
      assert.equal(installed.status, 'activated')
      assert.equal(
        (await runtime.handle('remoteInstall', { host, confirmed: true })).status,
        'already_active',
      )
      assert.equal((await runtime.handle('remoteCheck', { host })).live, 0)
      const mismatch = openTransport(host, { hostId: randomUUID().replaceAll('-', '') }, config.launch)
      try {
        await assert.rejects(mismatch.ready, /identity/)
      } finally {
        mismatch.close()
      }
      await runtime.handle('terminalStart', start)
      await runtime.handle('terminalInput', {
        id: start.id,
        data: 'x=retained; printf \'local-%s\\n\' "$x"\r',
      })
      const transcript = (id) =>
        replies
          .filter((r) => r.id === id)
          .map((r) => r.data || '')
          .join('')
      await wait(() => transcript(start.id).includes('local-retained'))
      assert.equal((await runtime.handle('remoteCheck', { host })).live, 1)
      await runtime.handle('terminalStop', { id: start.id })
      runtime.dispose()
      runtime = createRemoteRuntime(config)
      const reopened = await runtime.handle('terminalStart', { ...start, id: 'return' })
      assert.equal(reopened.resumed, true)
      await wait(() => transcript('return').includes('local-retained'))
      await runtime.handle('terminalInput', { id: 'return', data: 'printf \'after-%s\\n\' "$x"\r' })
      await wait(() => transcript('return').includes('after-retained'))
      await runtime.handle('terminalSize', { id: 'return', rows: 35, cols: 120 })
      await runtime.handle('terminalInput', { id: 'return', data: 'stty size\r' })
      await wait(() => transcript('return').includes('35 120'))
      await runtime.handle('terminalEnd', { id: 'return', confirmed: true })
      for (let i = 0; i < 10; i++) {
        if ((await runtime.handle('remoteCheck', { host })).live === 0) break
        await new Promise((r) => setTimeout(r, 100))
      }
      assert.equal((await runtime.handle('remoteCheck', { host })).live, 0)
      assert.doesNotMatch(JSON.stringify([...store.map]), /auth_token|local-retained|after-retained/)
    },
  )
