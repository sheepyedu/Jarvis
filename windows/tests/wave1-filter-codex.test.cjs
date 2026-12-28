'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const http = require('node:http')
const net = require('node:net')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { spawnSync } = require('node:child_process')
const { setTimeout: delay } = require('node:timers/promises')

const { gateway, initial, DEFAULT_PORT } = require('../desktop/connectors-filter.cjs')
const { createConnectors, configFor } = require('../desktop/connectors.cjs')
const { catalog } = require('../desktop/connectors-catalog.cjs')

function rawRequest({ port, method = 'GET', reqPath, host, headers = {}, body = null }) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port,
        method,
        path: reqPath,
        headers: {
          Host: host ?? `127.0.0.1:${port}`,
          ...headers,
          ...(body != null ? { 'Content-Length': Buffer.byteLength(body) } : {}),
        },
      },
      (res) => {
        const chunks = []
        res.on('data', (c) => chunks.push(c))
        res.on('end', () => {
          resolve({
            status: res.statusCode,
            headers: res.headers,
            text: Buffer.concat(chunks).toString('utf8'),
          })
        })
      },
    )
    req.on('error', reject)
    if (body != null) req.write(body)
    req.end()
  })
}

function makeGateway(t, opts = {}) {
  const secrets = new Map()
  let notifications = 0
  const gw = gateway({
    getSecret: (k) => secrets.get(k) || null,
    setSecret: (k, v) => secrets.set(k, v),
    notify: () => {
      notifications++
    },
    timeout: opts.timeout ?? 5000,
  })
  t.after(() => gw.dispose())
  return { gw, secrets, getNotifications: () => notifications }
}

function makeConnectors(t, overrides = {}) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'wave1-filter-codex-')))
  const vault = new Map()
  const instance = createConnectors({
    root,
    sandbox: true,
    filterTimeout: 5000,
    getSecret: (k) => vault.get(k) || null,
    setSecret: (k, v) => (v == null ? vault.delete(k) : vault.set(k, v)),
    ...overrides,
  })
  t.after(() => {
    instance.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  })
  return {
    root,
    vault,
    instance,
    api: (m, p = {}) => instance.handle(m, p),
  }
}

const sampleRecord = (id, body = 'hello') => ({
  id,
  updated: '2026-12-28T06:00:00.000Z',
  title: 'Item ' + id,
  body,
})

test('P0-5 · default port is 47890 and falls back to ephemeral when busy or 0 requested', async (t) => {
  assert.equal(DEFAULT_PORT, 47890)
  assert.equal(initial().port, 47890)

  // Explicitly request port 0 -> ephemeral port
  const { gw: gwZero } = makeGateway(t)
  const stZero = await gwZero.start({ enabled: true, port: 0, policy: 'p1', revision: 1 })
  assert.equal(stZero.online, true)
  assert.ok(stZero.port >= 1024 && stZero.port <= 65535)

  // Occupy 47890 (if free) and verify fallback to ephemeral
  const blocker = net.createServer()
  let blocking47890 = false
  try {
    await new Promise((resolve, reject) => {
      blocker.once('error', reject)
      blocker.listen(DEFAULT_PORT, '127.0.0.1', resolve)
    })
    blocking47890 = true
  } catch {
    // 47890 is already busy on host — fallback case still exercises cleanly!
  }
  t.after(() => {
    if (blocking47890) blocker.close()
  })

  const { gw: gwFallback } = makeGateway(t)
  const stFallback = await gwFallback.start({ enabled: true, port: DEFAULT_PORT, policy: 'p1', revision: 1 })
  assert.equal(stFallback.online, true)
  assert.ok(stFallback.port >= 1024 && stFallback.port <= 65535)
  assert.notEqual(stFallback.port, DEFAULT_PORT)
})

test('P0-5 · Host localhost:<port> accepted, external Host & Origin rejected (403), auth failures return 401 WWW-Authenticate: Bearer', async (t) => {
  const { gw } = makeGateway(t)
  const st = await gw.start({ enabled: true, port: 0, policy: 'p1', revision: 1 })
  const token = gw.token()
  const auth = { Authorization: 'Bearer ' + token }

  // Missing Authorization -> 401 with WWW-Authenticate: Bearer
  const noAuth = await rawRequest({ port: st.port, reqPath: '/v1/filter/batches/next' })
  assert.equal(noAuth.status, 401)
  assert.equal(noAuth.headers['www-authenticate'], 'Bearer')

  // Wrong token -> 401 with WWW-Authenticate: Bearer
  const badAuth = await rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next',
    headers: { Authorization: 'Bearer wrong-token' },
  })
  assert.equal(badAuth.status, 401)
  assert.equal(badAuth.headers['www-authenticate'], 'Bearer')

  // localhost:<port> accepted!
  const localhostOk = await rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next?wait_ms=0',
    host: `localhost:${st.port}`,
    headers: auth,
  })
  assert.equal(localhostOk.status, 204)

  // 127.0.0.1:<port> accepted!
  const loopbackOk = await rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next?wait_ms=0',
    host: `127.0.0.1:${st.port}`,
    headers: auth,
  })
  assert.equal(loopbackOk.status, 204)

  // External Host rejected with 403
  const badHost = await rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next',
    host: `evil.example:${st.port}`,
    headers: auth,
  })
  assert.equal(badHost.status, 403)

  // Any Origin header rejected with 403 even with valid Host & token
  const withOrigin = await rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next',
    host: `localhost:${st.port}`,
    headers: { ...auth, Origin: 'http://localhost:3000' },
  })
  assert.equal(withOrigin.status, 403)
})

test('P0-5 · GET /v1/filter/batches/next?wait_ms=500 long-poll timeout (204) and immediate wake-up on enqueue', async (t) => {
  const { gw } = makeGateway(t)
  const st = await gw.start({ enabled: true, port: 0, policy: 'p1', revision: 1 })
  const auth = { Authorization: 'Bearer ' + gw.token() }

  // 1. Long-poll timeout returns 204 after ~wait_ms
  const t0 = Date.now()
  const timedOut = await rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next?wait_ms=180',
    headers: auth,
  })
  const elapsedTimeout = Date.now() - t0
  assert.equal(timedOut.status, 204)
  assert.ok(elapsedTimeout >= 140, `expected >=140ms wait, got ${elapsedTimeout}ms`)

  // 2. Long-poll wakes immediately when a batch is enqueued
  const t1 = Date.now()
  const pollPromise = rawRequest({
    port: st.port,
    reqPath: '/v1/filter/batches/next?wait_ms=2500',
    host: `localhost:${st.port}`,
    headers: auth,
  })
  await delay(60)
  const filterPromise = gw.filter('codex', 'acc-1', [sampleRecord('r1', 'public'), sampleRecord('r2', 'secret')])
  const woke = await pollPromise
  const elapsedWake = Date.now() - t1
  assert.equal(woke.status, 200)
  assert.ok(elapsedWake < 1000, `expected immediate wake-up, got ${elapsedWake}ms`)
  assert.equal(woke.headers['x-source'], 'codex')
  assert.equal(woke.headers['x-scope'], 'acc-1')
  assert.equal(woke.headers['x-count'], '2')
  assert.equal(woke.headers['x-policy'], 'p1')

  const lines = woke.text.split('\n').filter(Boolean).map((l) => l + '\n')
  const ack = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: `/v1/filter/batches/${woke.headers['x-batch']}/result`,
    headers: {
      ...auth,
      'Content-Type': 'application/x-ndjson; charset=utf-8',
      'X-Lease': woke.headers['x-lease'],
      'X-Policy': woke.headers['x-policy'],
      'X-Keep': '10',
    },
    body: lines[0],
  })
  assert.equal(ack.status, 200)
  assert.deepEqual(JSON.parse(ack.text), { ok: true, replayed: false })
  const kept = await filterPromise
  assert.equal(kept.length, 1)
  assert.equal(kept[0].id, 'r1')

  // Verify lastPollAt heartbeat and per-source 24h metrics
  const after = gw.status()
  assert.equal(typeof after.lastPollAt, 'number')
  assert.equal(after.clientConnected, true)
  assert.equal(after.stats.codex.seen, 2)
  assert.equal(after.stats.codex.kept, 1)
  assert.equal(after.stats.codex.dropped, 1)
  assert.equal(after.lastBatch.seen, 2)
  assert.equal(after.lastBatch.kept, 1)
  assert.equal(after.lastBatch.dropped, 1)
})

test('P0-5 · per-scope lease serialization (same scope waits, different scope proceeds immediately)', async (t) => {
  const { gw } = makeGateway(t)
  const st = await gw.start({ enabled: true, port: 0, policy: 'p1', revision: 1 })
  const auth = { Authorization: 'Bearer ' + gw.token() }

  // Enqueue two batches on scope-A and one batch on scope-B
  const fA1 = gw.filter('notion', 'scope-A', [sampleRecord('a1')])
  const fA2 = gw.filter('notion', 'scope-A', [sampleRecord('a2')])
  const fB1 = gw.filter('notion', 'scope-B', [sampleRecord('b1')])

  // First pull leases batch A1
  const r1 = await rawRequest({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=0', headers: auth })
  assert.equal(r1.status, 200)
  assert.equal(r1.headers['x-scope'], 'scope-A')
  assert.ok(r1.text.includes('"a1"'))

  // Second pull while A1 is leased MUST skip A2 (same scope) and lease B1 instead!
  const r2 = await rawRequest({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=0', headers: auth })
  assert.equal(r2.status, 200)
  assert.equal(r2.headers['x-scope'], 'scope-B')
  assert.ok(r2.text.includes('"b1"'))

  // Third pull while A1 is STILL leased MUST NOT lease A2 (returns 204!)
  const r3 = await rawRequest({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=0', headers: auth })
  assert.equal(r3.status, 204)

  // Start long-poll waiting for A2, then complete A1 -> long-poll wakes immediately with A2!
  const waitA2 = rawRequest({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=2000', headers: auth })
  await delay(40)
  const doneA1 = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: `/v1/filter/batches/${r1.headers['x-batch']}/result`,
    headers: {
      ...auth,
      'X-Lease': r1.headers['x-lease'],
      'X-Policy': 'p1',
      'X-Keep': '1',
    },
    body: r1.text,
  })
  assert.equal(doneA1.status, 200)

  const rA2 = await waitA2
  assert.equal(rA2.status, 200)
  assert.equal(rA2.headers['x-scope'], 'scope-A')
  assert.ok(rA2.text.includes('"a2"'))

  // Complete B1 and A2
  for (const r of [r2, rA2]) {
    const ok = await rawRequest({
      port: st.port,
      method: 'POST',
      reqPath: `/v1/filter/batches/${r.headers['x-batch']}/result`,
      headers: { ...auth, 'X-Lease': r.headers['x-lease'], 'X-Policy': 'p1', 'X-Keep': '1' },
      body: r.text,
    })
    assert.equal(ok.status, 200)
  }
  assert.equal((await fA1).length, 1)
  assert.equal((await fA2).length, 1)
  assert.equal((await fB1).length, 1)
})

test('P0-5 · 24h bounded idempotent replay returns 200 {ok:true,replayed:true} and conflicting replay returns 409', async (t) => {
  const { gw } = makeGateway(t)
  const st = await gw.start({ enabled: true, port: 0, policy: 'p1', revision: 1 })
  const auth = { Authorization: 'Bearer ' + gw.token() }

  const pending = gw.filter('github', 'repo-1', [sampleRecord('1', 'keep'), sampleRecord('2', 'drop')])
  const pull = await rawRequest({ port: st.port, reqPath: '/v1/filter/batches/next?wait_ms=500', headers: auth })
  assert.equal(pull.status, 200)
  const lines = pull.text.split('\n').filter(Boolean).map((l) => l + '\n')
  const resultPath = `/v1/filter/batches/${pull.headers['x-batch']}/result`
  const baseHeaders = {
    ...auth,
    'Content-Type': 'application/x-ndjson; charset=utf-8',
    'X-Lease': pull.headers['x-lease'],
    'X-Policy': pull.headers['x-policy'],
  }

  // First submission -> 200 replayed:false
  const first = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: { ...baseHeaders, 'X-Keep': '10' },
    body: lines[0],
  })
  assert.equal(first.status, 200)
  assert.deepEqual(JSON.parse(first.text), { ok: true, replayed: false })
  assert.equal((await pending).length, 1)

  // Identical replay -> 200 replayed:true (and does NOT double-count metrics!)
  const replay = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: { ...baseHeaders, 'X-Keep': '10' },
    body: lines[0],
  })
  assert.equal(replay.status, 200)
  assert.deepEqual(JSON.parse(replay.text), { ok: true, replayed: true })
  assert.equal(gw.status().stats.github.seen, 2)
  assert.equal(gw.status().stats.github.kept, 1)

  // Conflicting mask replay -> 409 Conflict
  const conflictMask = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: { ...baseHeaders, 'X-Keep': '01' },
    body: lines[1],
  })
  assert.equal(conflictMask.status, 409)

  // Conflicting body replay -> 409 Conflict
  const conflictBody = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: { ...baseHeaders, 'X-Keep': '10' },
    body: '',
  })
  assert.equal(conflictBody.status, 409)

  // Conflicting lease replay -> 409 Conflict
  const conflictLease = await rawRequest({
    port: st.port,
    method: 'POST',
    reqPath: resultPath,
    headers: { ...baseHeaders, 'X-Lease': 'other-lease', 'X-Keep': '10' },
    body: lines[0],
  })
  assert.equal(conflictLease.status, 409)
})

test('P0-5 · isolated hookTest completes in <500ms without external client and never pollutes production counters', async (t) => {
  const { api } = makeConnectors(t)
  await api('hook', { enabled: true, port: 0, policy: 'p1', sources: ['codex'] })
  const before = (await api('list')).hook
  assert.equal(before.seen, 0)
  assert.equal(before.kept, 0)
  assert.equal(before.rejected, 0)

  const t0 = Date.now()
  const report = await api('hookTest')
  const elapsed = Date.now() - t0

  assert.equal(report.ok, true)
  assert.equal(report.external, false)
  assert.equal(report.kept, 1)
  assert.equal(report.seen, 2)
  assert.equal(report.status, 200)
  assert.ok(elapsed < 500, `expected isolated hookTest <500ms, took ${elapsed}ms`)

  const after = (await api('list')).hook
  assert.equal(after.seen, 0)
  assert.equal(after.kept, 0)
  assert.equal(after.rejected, 0)
  assert.deepEqual(after.stats, {})
  assert.equal(after.lastPollAt, null)
})

test('P0-5 · bumpPolicy increments policy version and invalidates prior snapshots', async (t) => {
  const { api } = makeConnectors(t)
  const acc = await api('connect', { source: 'codex' })
  assert.equal((await api('records', { account: acc.id })).total, 3)

  const st1 = await api('hook', { enabled: true, port: 0, policy: 'p1', sources: ['codex'] })
  assert.equal(st1.policy, 'p1')

  const st2 = await api('bumpPolicy')
  assert.equal(st2.policy, 'p2')
  assert.equal((await api('records', { account: acc.id })).total, 0)
})

test('P0-11 · codex-remote is in multi catalog and supports multiple independent remote hosts + probe + lastOk', async (t) => {
  const providers = catalog('/examples')
  const remoteDef = providers.find((p) => p.id === 'codex-remote')
  assert.ok(remoteDef)
  assert.equal(remoteDef.multi, true)
  const fieldKeys = remoteDef.fields.map((f) => f.key)
  assert.ok(fieldKeys.includes('identityFile'))
  assert.ok(fieldKeys.includes('proxyJump'))

  // configFor accepts codexHome alias and ~/.ssh identityFile
  const normalized = configFor(
    remoteDef,
    {
      host: 'dev.example.com',
      user: 'alice',
      port: 2222,
      codexHome: '/home/用户/my codex/.codex',
      identityFile: '~/.ssh/id_ed25519',
      proxyJump: 'bastion.example.com',
      serverId: 'dev-host-1',
    },
    {},
    {},
    false,
  )
  assert.equal(normalized.config.remote, '/home/用户/my codex/.codex')
  assert.equal(normalized.config.identityFile, '~/.ssh/id_ed25519')
  assert.equal(normalized.config.proxyJump, 'bastion.example.com')
  assert.equal(normalized.config.serverId, 'dev-host-1')

  // Multi-host connect + probe preserves microsecond ISO-8601 lastOk
  const { api } = makeConnectors(t, {
    testAdapter: async ({ config, probe }) => ({
      identity: 'host:' + config.host + ':' + config.remote,
      last_ok: '2026-12-28T06:55:12.123456+00:00',
      resolved_dir: config.remote,
      server_id: config.serverId || config.host,
      threads: 4,
      files: 2,
      records: probe
        ? []
        : [
            {
              id: 'file/ref1',
              updated: 1735368912000,
              title: 'diagram.png',
              body: '',
              url: `jarvis-remote://${config.host}/ref1`,
              meta: {
                uri: `jarvis-remote://${config.host}/ref1`,
                remotePath: `${config.remote}/attachments/t1/diagram.png`,
                size: 5242880,
                mime: 'image/png',
              },
            },
          ],
    }),
  })

  const first = await api('connect', {
    source: 'codex-remote',
    label: 'GPU Box',
    config: { host: 'gpu-1.example', remote: '/home/alice/.codex' },
  })
  const second = await api('connect', {
    source: 'codex-remote',
    label: 'Build Box',
    config: { host: 'build-2.example', remote: '/data/用户 codex/.codex' },
  })
  assert.notEqual(first.id, second.id)
  assert.equal(first.lastOk, '2026-12-28T06:55:12.123456+00:00')
  assert.equal(second.resolvedDir, '/data/用户 codex/.codex')

  const probed = await api('probe', { id: first.id })
  assert.equal(probed.ok, true)
  assert.equal(probed.threads, 4)
  assert.equal(probed.files, 2)
  assert.equal(probed.lastOk, '2026-12-28T06:55:12.123456+00:00')

  const rows = await api('records', { account: first.id })
  assert.equal(rows.total, 1)
  assert.equal(rows.records[0].url, 'jarvis-remote://gpu-1.example/ref1')
  assert.equal(rows.records[0].body, '')
  assert.equal(rows.records[0].meta.mime, 'image/png')
  assert.equal(rows.records[0].meta.size, 5242880)
})

test('P0-11 & P1 · Python sources.py: Remote Codex flags/profile/URI/last_ok + WeCom .cmd/Node shim + connectors-process -X utf8', () => {
  // Check connectors-process.cjs passes -X utf8 for both sources.py and foreground.py
  const procSrc = fs.readFileSync(path.resolve(__dirname, '../desktop/connectors-process.cjs'), 'utf8')
  const matches = procSrc.match(/spawn\([^)]*'-IBu',\s*'-X',\s*'utf8'/g) || []
  assert.equal(matches.length, 2, 'Expected -X utf8 in both sources.py and foreground.py spawn calls')

  // Verify Python sources.py behavior directly in isolated offline Python snippet
  const venvPython = process.env.JARVIS_PYTHON || path.resolve(__dirname, '../../connectors/.venv/bin/python')
  const pyBin = fs.existsSync(venvPython) ? venvPython : 'python3'
  const serviceDir = path.resolve(__dirname, '../service')
  const script = `
import json, os, sys, tempfile, types
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

if "requests" not in sys.modules:
    try:
        import requests  # noqa: F401
    except ModuleNotFoundError:
        sys.modules["requests"] = types.ModuleType("requests")

sys.path.insert(0, ${JSON.stringify(serviceDir)})
import sources as s

# 1. Remote Codex: profile reuse + -i / -J / -p / Unicode codexHome with spaces + jarvis-remote:// URI + microsecond last_ok
remote_data = {
    "binding": "bind-123",
    "resolved_dir": "/home/用户/my codex/.codex",
    "threads": [{"id": "t1"}],
    "messages": [
        {"thread_id": "t1", "ordinal": 1, "at_ms": 1735368912000, "text": "hello", "role": "user"}
    ],
    "files": [
        {
            "ref_id": "abc999",
            "thread_id": "t1",
            "remote_path": "/home/用户/my codex/.codex/attachments/t1/report.pdf",
            "provider": "codex",
            "bytes": 10485760,
            "mtime_ms": 1735368912000,
        }
    ],
}
saved_hosts = [
    {
        "id": "srv-gpu",
        "host": "gpu.example.com",
        "user": "dev",
        "port": 2222,
        "identityFile": "/keys/id_ed25519",
        "proxyJump": "jump.example.com",
    }
]
with patch.object(s.shutil, "which", return_value="/usr/bin/ssh"), patch.object(
    s.subprocess,
    "run",
    return_value=SimpleNamespace(returncode=0, stdout=json.dumps(remote_data).encode("utf-8"), stderr=b""),
) as run_mock:
    out = []
    s.execute(
        {
            "source": "codex-remote",
            "config": {
                "serverId": "srv-gpu",
                "codexHome": "/home/用户/my codex/.codex",
            },
            "hosts": saved_hosts,
        },
        out.append,
    )
    args = run_mock.call_args.args[0]
    assert "-p" in args and "2222" in args, args
    assert "-l" in args and "dev" in args, args
    assert "-i" in args and "/keys/id_ed25519" in args, args
    assert "-J" in args and "jump.example.com" in args, args
    assert args[-1] == "python3 -I -B -", args
    records = [x["record"] for x in out if "record" in x]
    done = out[-1]
    assert done["done"] is True
    assert done["resolved_dir"] == "/home/用户/my codex/.codex"
    assert "." in done["last_ok"] and len(done["last_ok"].split(".")[1].split("+")[0]) == 6, done["last_ok"]
    file_rec = [r for r in records if r["id"].startswith("file/")][0]
    assert file_rec["body"] == ""
    assert file_rec["url"] == "jarvis-remote://srv-gpu/abc999"
    assert file_rec["meta"]["uri"] == "jarvis-remote://srv-gpu/abc999"
    assert file_rec["meta"]["mime"] == "application/pdf"
    assert file_rec["meta"]["size"] == 10485760
    assert file_rec["meta"]["remotePath"] == "/home/用户/my codex/.codex/attachments/t1/report.pdf"

    # Probe mode returns counts + resolved_dir + last_ok with 0 emitted records
    probe_out = []
    s.execute(
        {
            "source": "codex-remote",
            "probe": True,
            "config": {"serverId": "srv-gpu", "codexHome": "/home/用户/my codex/.codex"},
            "hosts": saved_hosts,
        },
        probe_out.append,
    )
    assert len(probe_out) == 1 and probe_out[0]["done"] is True
    assert probe_out[0]["count"] == 0
    assert probe_out[0]["threads"] == 1
    assert probe_out[0]["files"] == 1

# 2. WeCom .cmd npm shim resolution -> [node, script.js] with shell=False, plus .exe support
with tempfile.TemporaryDirectory() as tmp:
    base = Path(tmp)
    js_entry = base / "node_modules" / "wecom-cli" / "bin" / "wecom-cli.js"
    js_entry.parent.mkdir(parents=True)
    js_entry.write_text("console.log('ok')", "utf-8")
    (base / "node_modules" / "wecom-cli" / "package.json").write_text(
        json.dumps({"name": "wecom-cli", "bin": {"wecom-cli": "bin/wecom-cli.js"}}), "utf-8"
    )
    cmd_shim = base / "wecom-cli.cmd"
    cmd_shim.write_text(
        '@ECHO off\\r\\n"%_prog%"  "%dp0%\\\\node_modules\\\\wecom-cli\\\\bin\\\\wecom-cli.js" %*\\r\\n',
        "utf-8",
    )
    fake_node = base / "node"
    fake_node.write_text("#!/bin/sh\\n", "utf-8")
    fake_node.chmod(0o755)
    with patch.object(s.shutil, "which", side_effect=lambda name: str(cmd_shim) if name == "wecom-cli" else str(fake_node) if name in ("node", "node.exe") else None):
        resolved = s._resolve_wecom_command()
        assert len(resolved) == 2, resolved
        assert Path(resolved[0]).name.startswith("node"), resolved
        assert Path(resolved[1]).resolve() == js_entry.resolve(), resolved

    # Verify wecom-cli.exe direct support
    fake_exe = base / "wecom-cli.exe"
    fake_exe.write_bytes(b"MZ")
    with patch.object(s.shutil, "which", side_effect=lambda name: str(fake_exe) if name == "wecom-cli.exe" else None):
        assert s._resolve_wecom_command() == [str(fake_exe)]

print("PY_OK")
`
  const res = spawnSync(pyBin, ['-X', 'utf8', '-c', script], { encoding: 'utf8' })
  assert.equal(res.status, 0, `Python verification failed:\nstdout: ${res.stdout}\nstderr: ${res.stderr}`)
  assert.match(res.stdout, /PY_OK/)
})
