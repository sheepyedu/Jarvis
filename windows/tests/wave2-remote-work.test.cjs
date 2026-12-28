'use strict'
// Wave 2 Track B comprehensive test suite:
// - SshReconnectLadder timing/jitter/idle/clock-jump/dedup/wake + CalmStatusReveal
// - UUID host ID migration & cwd independence + proxyJump + fingerprint + win32 taskkill
// - DaemonHttpClient HTTP/SSE, pagination (75 / [1,200] / >96 KiB lazy / journal_gap re-hydrate),
//   SSE + 250ms polling fallback, 384 KiB chunked upload with offset_mismatch recovery
// - RemoteMediaProxy (GET/HEAD/206/405/416/410/502, 384 KiB TOCTOU detection,
//   image bomb rejection >33554432 px / >32768 dim / >8 MiB, 128-entry / 16 MiB LRU, max 4 concurrency)
// - Cross-machine multi-agent reverse tunnel + peer_mcp.py for remote Codex, Claude & Antigravity
// - jarvis_team peer-to-peer messaging (list, send, idempotent replay, check, wait) across servers
// - Dynamic model catalog (remote /v1/agent/models + cache + gpt-6.3-astra fallback),
//   ACP available_commands_update, AGY steer literalACP escaping & ack, /goal blocked on SSH
// - Multi-section board optimistic rev conflict protection, ack, unread badges & Markdown export.

const { test } = require('node:test')
const assert = require('node:assert/strict')
const http = require('node:http')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { randomUUID, randomBytes } = require('node:crypto')
const { EventEmitter } = require('node:events')

const {
  createRemoteRuntime,
  savedHost,
  connectionKey,
  normalizeHostProfile,
  migrateHostProfiles,
  parseHostKeyFingerprint,
  bundle,
  SshReconnectLadder,
  CalmStatusReveal,
  DaemonHttpClient,
  RemoteMemberPeerBridge,
  killProcessTree,
  buildSshTunnelArgs,
  CHUNK_SIZE,
} = require('../desktop/agents-remote.cjs')
const {
  RemoteMediaLimits,
  RemoteFilePreviewReader,
  RemoteThumbnailCache,
  RemoteMediaRangeProxy,
  checkImageBomb,
  inspectImageDimensions,
  parseByteRange,
} = require('../desktop/remote-media-proxy.cjs')
const {
  createAgents,
  validateOptions,
  literalACP,
  parseProviderCommands,
  decodeRemoteModels,
} = require('../desktop/agents.cjs')
const { createFiles } = require('../desktop/files.cjs')
const {
  createPeerCoordinator,
  updateSection,
  ackDocument,
  boardUnreadCount,
  exportBoardMarkdown,
  addDocument,
} = require('../desktop/work-team.cjs')
const { peerToolDefinitions, validatePeerToolCall } = require('../desktop/agents-mcp.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')

function makeTempDir(t, prefix = 'wave2-') {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), prefix)))
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 }))
  return dir
}

// Build minimal valid PNG header buffer with arbitrary width & height (no giant allocation!)
function makePngHeader(width, height, totalLength = 64) {
  const buf = Buffer.alloc(Math.max(33, totalLength))
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0)
  buf.writeUInt32BE(13, 8)
  buf.write('IHDR', 12, 'ascii')
  buf.writeUInt32BE(width, 16)
  buf.writeUInt32BE(height, 20)
  buf[24] = 8
  buf[25] = 2
  return buf
}

// Start a real loopback HTTP/SSE mock of jarvis_remote_daemon.py
async function startMockDaemon(t, opts = {}) {
  const token = opts.token || 'test-token-' + randomBytes(16).toString('hex')
  const hostId = opts.hostId || randomUUID().replaceAll('-', '')
  const serverInstanceId = opts.serverInstanceId || randomUUID().replaceAll('-', '')
  const capabilities = opts.capabilities || [
    'agent',
    'pty',
    'peer',
    'fs',
    'sse',
    'fs.chunk',
    'fs.upload',
    'media.range',
    'agent.history.v1',
    'agent.models.v1',
    'events.sse',
  ]
  const state = {
    token,
    hostId,
    serverInstanceId,
    capabilities,
    statusOk: true,
    statusCalls: 0,
    launched: [],
    sent: [],
    uploads: new Map(), // uploadId -> { name, data: Buffer }
    eventsBySession: new Map(), // sid -> [{ seq, event, truncated?, full_bytes?, fullEvent? }]
    sseRequests: 0,
    pollRequests: 0,
    eventFetches: [],
    pageQueries: [],
    injectGapOnce: false,
    forceOffsetMismatchOnce: false,
    onAgentSend: opts.onAgentSend || null,
    modelsReply: opts.modelsReply || null,
    fsFiles: opts.fsFiles || new Map(),
  }

  const server = http.createServer(async (req, res) => {
    if (req.headers.authorization !== 'Bearer ' + token || req.headers.origin !== undefined) {
      res.writeHead(401, { 'Content-Type': 'application/json' })
      res.end(JSON.stringify({ error: 'unauthorized' }))
      return
    }
    const url = new URL(req.url, 'http://127.0.0.1')
    const pathname = url.pathname
    let body = {}
    if (req.method === 'POST') {
      const chunks = []
      for await (const c of req) chunks.push(c)
      body = JSON.parse(Buffer.concat(chunks).toString('utf8') || '{}')
    }
    const sendJson = (obj, code = 200) => {
      const raw = Buffer.from(JSON.stringify(obj), 'utf8')
      res.writeHead(code, { 'Content-Type': 'application/json', 'Content-Length': String(raw.length) })
      res.end(raw)
    }

    if (pathname === '/v1/identity') {
      return sendJson({
        server_instance_id: state.serverInstanceId,
        host_id: state.hostId,
        version: '1.03',
        pid: process.pid,
        capabilities: state.capabilities,
      })
    }
    if (pathname === '/v1/status') {
      state.statusCalls++
      if (!state.statusOk) {
        return sendJson({ error: 'offline' }, 500)
      }
      return sendJson({
        server_instance_id: state.serverInstanceId,
        host_id: state.hostId,
        version: '1.03',
        pid: process.pid,
        capabilities: state.capabilities,
        verdict: 'ok',
        live_agents: state.launched.length,
        live_ptys: 0,
      })
    }
    if (pathname === '/v1/doctor') {
      return sendJson({
        os: 'Linux',
        arch: 'x86_64',
        agents: {
          codex: { path: '/usr/bin/codex', version: '0.180.0', login: 'ready' },
          claude: { path: '/usr/bin/claude', version: '1.2.0', login: 'ready' },
          agy: { path: '/usr/bin/agy', version: '2.0.0', login: 'ready' },
        },
      })
    }
    if (pathname === '/v1/agent/models') {
      if (state.modelsReply) return sendJson(state.modelsReply(body))
      if (body.agent === 'codex') {
        return sendJson({
          agent: 'codex',
          models: [
            {
              model: 'gpt-6.3-astra',
              displayName: 'GPT-6.3-Astra',
              supportedReasoningEfforts: [
                { reasoningEffort: 'low' },
                { reasoningEffort: 'high' },
                { reasoningEffort: 'xhigh' },
              ],
              defaultReasoningEffort: 'high',
              serviceTiers: [{ id: 'fast', name: 'Fast', description: 'Priority' }],
              inputModalities: ['text', 'image'],
            },
          ],
        })
      }
      if (body.agent === 'agy') {
        return sendJson({
          agent: 'agy',
          models: 'gemini-3-pro-high\tGemini 3 Pro (High)\ngemini-3-pro-low\tGemini 3 Pro (Low)',
        })
      }
      return sendJson({
        agent: 'claude',
        picker: { options: [{ model: 'claude-opus-4-6', label: 'Opus 4.6' }], replaceBuiltInOptions: false },
        aliases: { sonnet: 'claude-sonnet-4-6' },
        ids: [],
      })
    }
    if (pathname === '/v1/agent/launch') {
      const sid = randomUUID().replaceAll('-', '')
      const rec = {
        session_id: sid,
        operation_id: body.operation_id,
        kind: 'agent',
        agent: body.agent,
        cwd: body.cwd === '~' ? '/home/remote' : body.cwd,
        peer: body.peer || null,
        verdict: 'live',
      }
      state.launched.push(rec)
      if (!state.eventsBySession.has(sid)) state.eventsBySession.set(sid, [])
      return sendJson(rec)
    }
    if (pathname === '/v1/agent/send') {
      state.sent.push(body)
      if (state.onAgentSend) {
        await state.onAgentSend(body, state)
      }
      return sendJson({ session_id: body.session_id, verdict: 'live', queued: true })
    }
    if (pathname === '/v1/agent/stop') {
      const rec = state.launched.find((s) => s.session_id === body.session_id)
      if (rec) rec.verdict = 'exited'
      return sendJson({ session_id: body.session_id, verdict: 'exited', queued: true })
    }
    if (pathname === '/v1/agent/event') {
      const sid = url.searchParams.get('session_id')
      const seq = Number(url.searchParams.get('seq'))
      state.eventFetches.push({ sid, seq })
      const rows = state.eventsBySession.get(sid) || []
      const hit = rows.find((r) => r.seq === seq)
      if (!hit) return sendJson({ error: 'not_found' }, 404)
      return sendJson({
        session_id: sid,
        seq,
        full_bytes: hit.full_bytes || Buffer.byteLength(JSON.stringify(hit.fullEvent || hit.event)),
        event: hit.fullEvent || hit.event,
      })
    }
    if (pathname === '/v1/agent/events') {
      const sid = url.searchParams.get('session_id')
      const direction = url.searchParams.get('direction') || 'after'
      const afterSeq = Number(url.searchParams.get('after_seq') || 0)
      const beforeSeq = url.searchParams.has('before_seq') ? Number(url.searchParams.get('before_seq')) : null
      const limit = Number(url.searchParams.get('limit') || (direction === 'after' ? 200 : 75))
      const wantStream =
        url.searchParams.get('stream') === '1' ||
        String(req.headers.accept || '').includes('text/event-stream')
      state.pageQueries.push({ sid, direction, afterSeq, beforeSeq, limit, wantStream })

      const buildPage = (dir, after, before, lim) => {
        const all = state.eventsBySession.get(sid) || []
        const oldest = all.length ? all[0].seq : 0
        const latest = all.length ? all[all.length - 1].seq : 0
        const sess = state.launched.find((s) => s.session_id === sid)
        const verdict = sess ? sess.verdict : 'exited'
        if (dir === 'after' && state.injectGapOnce) {
          state.injectGapOnce = false
          return {
            session_id: sid,
            verdict,
            events: [],
            oldest_seq: oldest,
            latest_seq: latest,
            has_older: oldest > 0,
            has_more: false,
            journal_gap: true,
          }
        }
        let slice
        if (dir === 'hydrate') {
          slice = all.slice(-lim)
        } else if (dir === 'older') {
          slice = all.filter((r) => r.seq < before).slice(-lim)
        } else {
          slice = all.filter((r) => r.seq > after).slice(0, lim)
        }
        const events = slice.map((r) =>
          r.truncated
            ? { seq: r.seq, truncated: true, full_bytes: r.full_bytes, event: { truncated: true, full_bytes: r.full_bytes, head: r.head } }
            : { seq: r.seq, event: r.event },
        )
        return {
          session_id: sid,
          verdict,
          events,
          oldest_seq: oldest,
          latest_seq: latest,
          has_older: events.length ? events[0].seq > oldest : false,
          has_more: events.length ? events[events.length - 1].seq < latest : false,
          journal_gap: false,
        }
      }

      if (wantStream && state.capabilities.includes('events.sse')) {
        state.sseRequests++
        res.writeHead(200, {
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-store',
          Connection: 'close',
        })
        res.write(': keepalive\n\n')
        let cur = afterSeq
        let alive = true
        req.once('close', () => {
          alive = false
        })
        for (let i = 0; i < 80 && alive; i++) {
          const page = buildPage('after', cur, null, 200)
          if (page.events.length || page.journal_gap || page.verdict !== 'live') {
            res.write('data: ' + JSON.stringify(page) + '\n\n')
            if (page.journal_gap) break
            if (page.events.length) cur = page.events[page.events.length - 1].seq
            if (page.verdict !== 'live' && !page.has_more) break
          }
          await new Promise((r) => setTimeout(r, 15))
        }
        res.end()
        return
      }
      state.pollRequests++
      return sendJson(buildPage(direction, afterSeq, beforeSeq, limit))
    }
    if (pathname === '/v1/fs/upload_chunk') {
      const { session_id, upload_id, filename, offset, data_b64, final } = body
      const chunk = Buffer.from(data_b64, 'base64')
      const key = `${session_id}/${upload_id}-${filename}`
      const remotePath = `/tmp/jarvis-remote-uploads/${key}`
      const existing = state.uploads.get(remotePath) || Buffer.alloc(0)
      if (state.forceOffsetMismatchOnce && offset > 0) {
        state.forceOffsetMismatchOnce = false
        // Simulate server already persisted the chunk before previous reply dropped
        const updated = Buffer.concat([existing, chunk])
        state.uploads.set(remotePath, updated)
        return sendJson({ error: 'offset_mismatch' }, 400)
      }
      if (offset !== existing.length) return sendJson({ error: 'offset_mismatch' }, 400)
      const next = Buffer.concat([existing, chunk])
      state.uploads.set(remotePath, next)
      return sendJson({ path: remotePath, size: next.length, complete: !!final })
    }
    if (pathname === '/v1/fs/stat') {
      const buf = state.uploads.get(body.path) || state.fsFiles.get(body.path)
      if (!buf) return sendJson({ error: 'not_found' }, 404)
      return sendJson({
        path: body.path,
        size: buf.length,
        mtime: 1700000000,
        ctime: 1700000000,
        is_regular: true,
        mime: 'application/octet-stream',
        kind: 'binary',
      })
    }
    if (pathname === '/v1/fs/list') {
      return sendJson({
        path: body.path === '~' ? '/home/remote' : body.path,
        entries: [{ name: 'src', kind: 'directory' }],
        branch: 'main',
      })
    }
    sendJson({ error: 'not_found' }, 404)
  })

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  const port = server.address().port
  t.after(() => new Promise((resolve) => server.close(() => resolve())))
  const client = new DaemonHttpClient({ port, token, hostId, serverInstanceId, capabilities })
  return { server, port, token, client, state }
}

// ─── 1. SshReconnectLadder, CalmStatusReveal, Keepalive, ProxyJump & Dedup ──

test('SshReconnectLadder timing, 0-20% jitter, idle cycle, clock jump, error classification', () => {
  assert.deepEqual([...SshReconnectLadder.activeBackoffSeconds], [1, 2, 5, 5, 10, 10, 10, 30, 30])
  assert.deepEqual([...SshReconnectLadder.idleBackoffSeconds], [60, 120, 300])
  assert.deepEqual([...SshReconnectLadder.wakeProbeDelaysSeconds], [8, 17])

  assert.equal(SshReconnectLadder.delay(0, { jitterFraction: 0 }), 1)
  assert.equal(SshReconnectLadder.delay(0, { jitterFraction: 0.2 }), 1.2)
  assert.equal(SshReconnectLadder.delay(0, { jitterFraction: 0.9 }), 1.2) // clamped at 20%
  assert.equal(SshReconnectLadder.delay(2, { jitterFraction: 0.1 }), 5.5)
  assert.equal(SshReconnectLadder.delay(99, { jitterFraction: 0 }), 30)
  assert.equal(SshReconnectLadder.delay(0, { idle: true, jitterFraction: 0 }), 60)
  assert.equal(SshReconnectLadder.delay(1, { idle: true, jitterFraction: 0 }), 120)
  assert.equal(SshReconnectLadder.delay(2, { idle: true, jitterFraction: 0.1 }), 330)

  assert.equal(SshReconnectLadder.shouldGiveUp(8), false)
  assert.equal(SshReconnectLadder.shouldGiveUp(9), true)
  assert.equal(SshReconnectLadder.isClockJump(16, 10), true)
  assert.equal(SshReconnectLadder.isClockJump(14, 10), false)

  assert.equal(SshReconnectLadder.classifyError('REMOTE HOST IDENTIFICATION HAS CHANGED'), 'hostKeyChanged')
  assert.equal(SshReconnectLadder.classifyError('Permission denied (publickey)'), 'authRequired')
  assert.equal(SshReconnectLadder.classifyError('host_identity_changed'), 'serverReplaced')
  assert.equal(SshReconnectLadder.classifyError('Connection reset by peer'), 'reconnecting')
  assert.equal(SshReconnectLadder.isRetryable('reconnecting'), true)
  assert.equal(SshReconnectLadder.isRetryable('hostKeyChanged'), false)
  assert.equal(SshReconnectLadder.isRetryable('authRequired'), false)
  assert.equal(SshReconnectLadder.isRetryable('serverReplaced'), false)
})

test('CalmStatusReveal enforces 2s chat and 5s terminal reveal delays with healthy hold', () => {
  const chatReveal = new CalmStatusReveal({ revealDelayMs: 2000, minVisibleMs: 2000, healthyHoldMs: 1000 })
  assert.equal(chatReveal.update(true, 1000), false)
  assert.equal(chatReveal.downSince, 1000)
  assert.equal(chatReveal.update(true, 2999), false)
  assert.equal(chatReveal.update(true, 3000), true)
  assert.equal(chatReveal.update(false, 4000), true) // minVisible not yet satisfied
  assert.equal(chatReveal.update(false, 5000), false) // minVisible + healthyHold satisfied

  const termReveal = new CalmStatusReveal({ revealDelayMs: 5000 })
  assert.equal(termReveal.update(true, 0), false)
  assert.equal(termReveal.update(true, 4999), false)
  assert.equal(termReveal.update(true, 5000), true)
})

test('buildSshTunnelArgs includes keepalive, proxyJump, fingerprint hash; parseHostKeyFingerprint parses OpenSSH log', () => {
  const fp = 'SHA256:' + 'A'.repeat(43)
  const { args } = buildSshTunnelArgs(
    {
      id: randomUUID(),
      host: 'gpu.example.com',
      user: 'dev',
      port: 2222,
      cwd: '~/proj',
      proxyJump: 'bastion@jump.example.com:22',
      trustedFingerprint: fp,
    },
    { localPort: 19001, remotePort: 29001 },
  )
  assert.ok(args.includes('ServerAliveInterval=15'))
  assert.ok(args.includes('ServerAliveCountMax=3'))
  assert.ok(args.includes('FingerprintHash=sha256'))
  assert.ok(args.includes('StrictHostKeyChecking=yes'))
  assert.equal(args[args.indexOf('-J') + 1], 'bastion@jump.example.com:22')
  assert.equal(args[args.indexOf('-L') + 1], '127.0.0.1:19001:127.0.0.1:29001')

  const log = [
    'debug1: Offering public key: /home/u/.ssh/id_ed25519 ED25519 SHA256:' + 'B'.repeat(43),
    'debug1: Server host key: ssh-ed25519 ' + fp,
    'debug1: Authenticated to gpu.example.com',
  ].join('\r\n')
  assert.equal(parseHostKeyFingerprint(log), fp)
  assert.equal(parseHostKeyFingerprint('debug1: Server host key: ssh-ed25519 bad'), null)
})

test('In-flight connect deduplication per host and wakeRemote two-step [8s, 17s] recovery + reverse-bridge rebind', async (t) => {
  const daemon = await startMockDaemon(t)
  const hostId = randomUUID()
  const host = { id: hostId, host: 'gpu.invalid', user: 'u', port: 22, cwd: '~/work' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [host] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
    chat: (id) => ({ id, work: true, host, agent: 'codex', access: 'read' }),
  }

  let factoryCalls = 0
  let rebindPort = 44123
  const sleepCalls = []
  const rt = createRemoteRuntime({
    store,
    sandbox: false,
    sleepFn: async (ms) => {
      sleepCalls.push(ms)
    },
    daemonFactory: async () => {
      factoryCalls++
      await new Promise((r) => setTimeout(r, 25))
      return {
        client: daemon.client,
        hostId: daemon.state.hostId,
        serverInstanceId: daemon.state.serverInstanceId,
        version: '1.03',
        capabilities: daemon.state.capabilities,
        closed: false,
      }
    },
    reverseForwarder: async ({ remotePort }) => ({
      remotePort: remotePort || rebindPort,
      close: () => {},
    }),
  })
  t.after(() => rt.dispose())

  // 5 concurrent openDaemonTunnel calls deduplicate into a SINGLE connection!
  const tunnels = await Promise.all(Array.from({ length: 5 }, () => rt.openDaemonTunnel(host)))
  assert.equal(factoryCalls, 1)
  for (const tun of tunnels) assert.equal(tun, tunnels[0])

  // Attach a reverse peer bridge
  const peerDesc = await rt.attachPeerBridge({
    host,
    memberId: 'member-1',
    groupId: 'group-1',
    sessionId: 'sess-1',
    onPeerCall: async () => ({ ok: true }),
  })
  assert.equal(peerDesc.bridge_url, `http://127.0.0.1:${rebindPort}/peer`)
  const bridge = rt.getPeerBridge('member-1')
  assert.equal(bridge.rebindCount, 1)

  // Simulate sleep/wake where status probe fails twice (after 8s & 17s), forcing tunnel + reverse bridge recovery!
  daemon.state.statusOk = false
  const wakeRes = await rt.wakeRemote()
  assert.deepEqual(sleepCalls, [8000, 17000])
  assert.equal(wakeRes.recovered.length, 1)
  assert.equal(factoryCalls, 2) // reopened tunnel!
  assert.ok(bridge.rebindCount >= 2, 'reverse peer bridge must automatically rebind after wake recovery')
  assert.equal(bridge.remotePort, rebindPort, 'reverse bridge must preserve remote port on rebind')
})

// ─── 2. UUID Host ID Migration, cwd Independence & Bundle Resolution ────────

test('UUID host ID migration decouples host identity from cwd while rejecting changed connection fields', () => {
  const legacy = { host: 'ml.example.com', user: 'alice', port: 2200, cwd: '~/old-dir', identityFile: '' }
  const { hosts, migrated } = migrateHostProfiles([legacy])
  assert.equal(migrated, true)
  assert.match(hosts[0].id, /^[0-9a-f-]{36}$/i)
  assert.equal(migrateHostProfiles(hosts).migrated, false)

  // Updating defaultWorkDir/cwd on saved host must NOT break existing remote chat referencing the same UUID!
  const updatedSaved = { ...hosts[0], cwd: '~/new-dir' }
  const store = { prefs: () => ({ hosts: [updatedSaved] }) }
  const resolved = savedHost(store, { ...hosts[0], cwd: '~/old-dir' })
  assert.equal(resolved.id, hosts[0].id)
  assert.equal(resolved.cwd, '~/old-dir')
  assert.equal(connectionKey(updatedSaved), connectionKey(hosts[0]))

  // Changing host, port, user, or proxyJump MUST still reject even with matching UUID!
  for (const bad of [
    { host: 'evil.example.com' },
    { port: 2201 },
    { user: 'bob' },
    { proxyJump: 'jump.evil.com' },
  ]) {
    assert.throws(() => savedHost(store, { ...hosts[0], ...bad }), /saved SSH host/)
  }

  // Dev-mode JarvisRemote bundle path resolution (falls back to ../macOS/Resources/JarvisRemote)
  const packaged = bundle(path.join(os.tmpdir(), 'nonexistent-dev-service-dir'))
  assert.deepEqual(Object.keys(packaged.files).sort(), [
    'codex_reader.py',
    'deploy.py',
    'jarvis_remote_daemon.py',
    'peer_mcp.py',
  ])
})

// ─── 3. Daemon Pagination, >96 KiB Lazy Expand, journal_gap, SSE & Polling ──

test('Daemon pagination (75 hydrate, [1,200] clamp), >96 KiB lazy expand, journal_gap re-hydrate, SSE + 250ms polling fallback', async (t) => {
  const daemon = await startMockDaemon(t)
  const launched = await daemon.client.agentLaunch({
    agent: 'codex',
    cwd: '~',
    operation_id: 'op-page-test',
  })
  const sid = launched.session_id

  // Populate 120 events; event #50 is >96 KiB truncated tool payload, event #120 is truncated turn/completed
  const rows = []
  for (let i = 1; i <= 120; i++) {
    if (i === 50) {
      rows.push({
        seq: i,
        truncated: true,
        full_bytes: 140000,
        head: '{"method":"item/completed","params":{"item":{"type":"mcpToolCall","text":"huge..."}}}',
        fullEvent: { method: 'item/completed', params: { item: { type: 'mcpToolCall', text: 'X'.repeat(140000) } } },
      })
    } else if (i === 120) {
      rows.push({
        seq: i,
        truncated: true,
        full_bytes: 110000,
        head: '{"method":"turn/completed","params":{"turn":{"id":"t1","status":"completed"}}}',
        fullEvent: { method: 'turn/completed', params: { turn: { id: 't1', status: 'completed' } } },
      })
    } else {
      rows.push({ seq: i, event: { method: 'item/agentMessage/delta', params: { delta: `chunk-${i}` } } })
    }
  }
  daemon.state.eventsBySession.set(sid, rows)
  daemon.state.launched[0].verdict = 'exited'

  // 1) Initial hydrate defaults to 75 items
  const hydrated = await daemon.client.agentEvents({ sessionId: sid, direction: 'hydrate' })
  assert.equal(hydrated.events.length, 75)
  assert.equal(hydrated.events[0].seq, 46)
  assert.equal(hydrated.events.at(-1).seq, 120)
  assert.equal(hydrated.has_older, true)

  // 2) Upward before_seq pagination clamps limit strictly to [1, 200]
  await daemon.client.agentEvents({ sessionId: sid, direction: 'older', beforeSeq: 46, limit: 0 })
  assert.equal(daemon.state.pageQueries.at(-1).limit, 1)
  await daemon.client.agentEvents({ sessionId: sid, direction: 'older', beforeSeq: 46, limit: 999 })
  assert.equal(daemon.state.pageQueries.at(-1).limit, 200)

  // 3) SSE follow with journal_gap automatic tail re-hydration + >96 KiB lazy vs auto-expand completion
  daemon.state.injectGapOnce = true
  const seen = []
  const rehydrates = []
  const sseRes = await daemon.client.followAgentEvents({
    sessionId: sid,
    afterSeq: 45,
    onEvent: (row) => seen.push(row),
    onRehydrate: (page) => rehydrates.push(page),
  })
  assert.equal(sseRes.mode, 'sse')
  assert.equal(sseRes.rehydrations, 1)
  assert.equal(rehydrates.length, 1)
  assert.equal(rehydrates[0].events.length, 75)
  assert.ok(daemon.state.sseRequests >= 1)

  // Follow without gap to verify >96 KiB lazy stub (seq 50) vs auto-expanded completion (seq 120)
  const received = []
  await daemon.client.followAgentEvents({
    sessionId: sid,
    afterSeq: 48,
    onEvent: (row) => received.push(row),
  })
  const ev50 = received.find((r) => r.seq === 50)
  const ev120 = received.find((r) => r.seq === 120)
  assert.equal(ev50.truncated, true, 'Non-completion >96 KiB event must stay lazy')
  assert.equal(ev120.expanded, true, 'Completion >96 KiB event must auto-expand')
  assert.equal(ev120.event.method, 'turn/completed')
  // Explicitly lazy-expand seq 50
  const expanded50 = await daemon.client.agentEvent(sid, 50)
  assert.equal(expanded50.seq, 50)
  assert.equal(expanded50.event.params.item.text.length, 140000)

  // 4) Automatic 250ms polling fallback when daemon lacks events.sse capability
  const pollDaemon = await startMockDaemon(t, { capabilities: ['agent', 'pty', 'agent.history.v1'] })
  const pLaunch = await pollDaemon.client.agentLaunch({ agent: 'codex', cwd: '~', operation_id: 'op-poll' })
  pollDaemon.state.eventsBySession.set(pLaunch.session_id, [
    { seq: 1, event: { method: 'turn/completed', params: { turn: { id: 't1', status: 'completed' } } } },
  ])
  pollDaemon.state.launched[0].verdict = 'exited'
  const polled = []
  const pollRes = await pollDaemon.client.followAgentEvents({
    sessionId: pLaunch.session_id,
    afterSeq: 0,
    pollIntervalMs: 20,
    onEvent: (row) => polled.push(row),
  })
  assert.equal(pollRes.mode, 'poll')
  assert.equal(pollDaemon.state.sseRequests, 0)
  assert.ok(pollDaemon.state.pollRequests >= 1)
  assert.equal(polled.length, 1)
})

test('384 KiB chunked attachment upload via DaemonHttpClient and files.remoteUpload with offset_mismatch recovery', async (t) => {
  const dir = makeTempDir(t, 'wave2-upload-')
  const daemon = await startMockDaemon(t)
  const launched = await daemon.client.agentLaunch({ agent: 'codex', cwd: '~', operation_id: 'op-up' })
  const payload = randomBytes(CHUNK_SIZE * 2 + 12345) // 3 chunks
  const localFile = path.join(dir, 'large-attachment.bin')
  fs.writeFileSync(localFile, payload)

  daemon.state.forceOffsetMismatchOnce = true
  const store = {
    chat: () => ({ id: 'c1', work: true, host: { host: 'gpu.invalid', cwd: '~' }, mobile: false, archived: false }),
    attachment: () => false,
    grantAttachment: () => {},
    attachmentStamp: () => null,
  }
  const filesApi = createFiles({
    root: dir,
    store,
    protocol: { handle() {} },
    getRemote: () => ({
      uploadFile: (_host, params) => daemon.client.uploadFile(params),
    }),
  })
  filesApi.grant(localFile, 'c1')
  const uploaded = await filesApi.handle('remoteUpload', {
    chatId: 'c1',
    sessionId: launched.session_id,
    files: [localFile],
  })
  assert.equal(uploaded.ok, true)
  assert.equal(uploaded.files.length, 1)
  assert.equal(uploaded.files[0].size, payload.length)
  const stored = daemon.state.uploads.get(uploaded.files[0].path)
  assert.deepEqual(stored, payload)
})

// ─── 4. RemoteMediaProxy (GET/HEAD/206/405/416/410/502, TOCTOU, Bomb, LRU) ───

test('RemoteMediaRangeProxy supports GET, HEAD, 206 Partial Content, 405, 416, 410 Gone, 502 Bad Gateway', async (t) => {
  const content = randomBytes(RemoteMediaLimits.rangeChunkSize * 2 + 5000)
  const stat = {
    path: '/home/u/video.mp4',
    size: content.length,
    mtime: 1700000100,
    ctime: 1700000100,
    isRegular: true,
    mime: 'video/mp4',
    kind: 'video',
  }
  let offline = false
  let instanceChanged = false

  const backend = {
    async stat(ctx, p) {
      if (offline) throw Object.assign(Error('network down'), { code: 'disconnected' })
      if (instanceChanged) throw Object.assign(Error('server_instance_changed'), { code: 'server_instance_changed' })
      assert.equal(p, stat.path)
      return { ...stat }
    },
    async readChunk(_ctx, _p, offset, length) {
      if (offline) throw Object.assign(Error('network down'), { code: 'disconnected' })
      const slice = content.subarray(offset, offset + length)
      return {
        data: slice,
        offset,
        size: stat.size,
        mtime: stat.mtime,
        ctime: stat.ctime,
        eof: offset + slice.length === stat.size,
      }
    },
  }

  const proxy = new RemoteMediaRangeProxy(backend)
  t.after(() => proxy.close())

  const ctx = { serverID: 'srv-1', serverInstanceID: 'inst-1', workspacePath: '/home/u' }
  const { url, token } = await proxy.register(ctx, 'video.mp4', 'video.mp4')
  assert.match(url, /^http:\/\/127\.0\.0\.1:\d+\/media\/[a-f0-9]{32}\/video\.mp4$/)

  // 405 Method Not Allowed
  const r405 = await fetch(url, { method: 'POST' })
  assert.equal(r405.status, 405)
  assert.equal(r405.headers.get('allow'), 'GET, HEAD')

  // HEAD
  const rHead = await fetch(url, { method: 'HEAD' })
  assert.equal(rHead.status, 200)
  assert.equal(rHead.headers.get('content-length'), String(content.length))
  assert.equal(rHead.headers.get('accept-ranges'), 'bytes')
  assert.equal(rHead.headers.get('content-type'), 'video/mp4')
  assert.equal((await rHead.arrayBuffer()).byteLength, 0)

  // 206 Partial Content across multiple 256 KiB chunks
  const start = 100
  const end = RemoteMediaLimits.rangeChunkSize + 500
  const r206 = await fetch(url, { headers: { Range: `bytes=${start}-${end}` } })
  assert.equal(r206.status, 206)
  assert.equal(r206.headers.get('content-range'), `bytes ${start}-${end}/${content.length}`)
  assert.deepEqual(Buffer.from(await r206.arrayBuffer()), content.subarray(start, end + 1))

  // 416 Range Not Satisfiable
  const r416 = await fetch(url, { headers: { Range: `bytes=${content.length + 10}-${content.length + 20}` } })
  assert.equal(r416.status, 416)
  assert.equal(r416.headers.get('content-range'), `bytes */${content.length}`)

  // 502 Bad Gateway (offline recoverable — token stays registered!)
  offline = true
  const r502 = await fetch(url)
  assert.equal(r502.status, 502)
  offline = false
  const rRecovered = await fetch(url, { headers: { Range: 'bytes=0-15' } })
  assert.equal(rRecovered.status, 206)
  assert.deepEqual(Buffer.from(await rRecovered.arrayBuffer()), content.subarray(0, 16))

  // 410 Gone (changed serverInstanceId invalidates token permanently)
  instanceChanged = true
  const r410 = await fetch(url)
  assert.equal(r410.status, 410)
  // Subsequent request to the expired token STILL returns 410 Gone
  instanceChanged = false
  const r410Again = await fetch(url)
  assert.equal(r410Again.status, 410)
  proxy.unregister(token)
})

test('RemoteFilePreviewReader detects 384 KiB TOCTOU mutation via post-read stat guard', async (t) => {
  const dir = makeTempDir(t, 'wave2-toctou-')
  const content = randomBytes(CHUNK_SIZE + 4096)
  let statCalls = 0
  const backend = {
    async stat() {
      statCalls++
      // Mutate mtime on post-read stat (call #2) to simulate concurrent remote edit!
      return {
        path: '/home/u/doc.bin',
        size: content.length,
        mtime: statCalls === 1 ? 1000 : 1001,
        ctime: 1000,
        isRegular: true,
        mime: 'application/octet-stream',
        kind: 'binary',
      }
    },
    async readChunk(_ctx, _p, offset, length) {
      const slice = content.subarray(offset, offset + length)
      return {
        data: slice,
        offset,
        size: content.length,
        mtime: 1000,
        ctime: 1000,
        eof: offset + slice.length === content.length,
      }
    },
  }
  const reader = new RemoteFilePreviewReader(backend)
  const ctx = { serverID: 's', serverInstanceID: 'i', workspacePath: '/home/u' }
  await assert.rejects(reader.readAll(ctx, 'doc.bin'), { code: 'file_changed_during_read' })

  // Atomic download also cleans up staging file on TOCTOU error
  statCalls = 0
  const dest = path.join(dir, 'out.bin')
  await assert.rejects(reader.download(ctx, 'doc.bin', dest), { code: 'file_changed_during_read' })
  assert.equal(fs.existsSync(dest), false)
  assert.deepEqual(fs.readdirSync(dir), [])
})

test('ImageBombGuard rejects >33554432 pixels, >32768 dim, and >8 MiB; RemoteThumbnailCache enforces LRU & max 4 concurrency', async () => {
  // Valid PNG
  const validPng = makePngHeader(1920, 1080, 128)
  assert.deepEqual(inspectImageDimensions(validPng), { format: 'png', width: 1920, height: 1080 })
  assert.deepEqual(checkImageBomb(validPng), { format: 'png', width: 1920, height: 1080 })

  // Pixel bomb: 8000 * 5000 = 40,000,000 > 33,554,432
  assert.throws(() => checkImageBomb(makePngHeader(8000, 5000, 128)), { code: 'image_bomb_rejected' })
  // Dimension bomb: width 40000 > 32768
  assert.throws(() => checkImageBomb(makePngHeader(40000, 10, 128)), { code: 'image_bomb_rejected' })
  // Byte-size bomb: > 8 MiB
  const oversized = makePngHeader(100, 100, RemoteMediaLimits.maxImageBytes + 1)
  assert.throws(() => checkImageBomb(oversized), { code: 'image_bomb_rejected' })

  // Concurrency limiter (max 4) + LRU eviction
  let inFlight = 0
  let peak = 0
  const backend = {
    async stat(_ctx, p) {
      inFlight++
      peak = Math.max(peak, inFlight)
      await new Promise((r) => setTimeout(r, 15))
      inFlight--
      return {
        path: p,
        size: validPng.length,
        mtime: 1000,
        ctime: 1000,
        isRegular: true,
        mime: 'image/png',
        kind: 'image',
      }
    },
    async readChunk() {
      return {
        data: validPng,
        offset: 0,
        size: validPng.length,
        mtime: 1000,
        ctime: 1000,
        eof: true,
      }
    },
  }
  const cache = new RemoteThumbnailCache(backend, { maxConcurrent: 4, maxItems: 3 })
  const ctx = { serverID: 's', serverInstanceID: 'i', workspacePath: '/home/u' }
  await Promise.all(Array.from({ length: 10 }, (_, idx) => cache.loadImage(ctx, `img-${idx}.png`)))
  assert.ok(peak <= 4, `Expected peak concurrency <= 4, got ${peak}`)
  assert.equal(cache.size, 3, 'LRU cache must evict beyond maxItems')
  const hit = await cache.loadImage(ctx, 'img-9.png')
  assert.equal(hit.cached, true)
})

// ─── 5. Cross-Machine Multi-Agent Reverse Tunnel & peer_mcp.py (All Agents) ──

test('Cross-machine remote Codex, Claude & Antigravity receive peer_mcp.py + reverse tunnel (-R) and board/team tools', async (t) => {
  const dir = makeTempDir(t, 'wave2-cross-')
  const daemon = await startMockDaemon(t, {
    onAgentSend: async (body, st) => {
      const rows = st.eventsBySession.get(body.session_id)
      const seq = () => rows.length + 1
      const msg = body.message
      const sess = st.launched.find((s) => s.session_id === body.session_id)
      if (sess.agent === 'claude' && msg.type === 'user') {
        rows.push({ seq: seq(), event: { type: 'system', subtype: 'init', session_id: 'claude-sess-1' } })
        rows.push({
          seq: seq(),
          event: { type: 'result', session_id: 'claude-sess-1', subtype: 'success', result: 'Claude remote done' },
        })
        sess.verdict = 'exited'
      } else if (sess.agent === 'agy') {
        if (msg.method === 'initialize') {
          rows.push({
            seq: seq(),
            event: { jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } },
          })
        } else if (msg.method === 'session/new') {
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { sessionId: 'agy-sess-1' } } })
        } else if (msg.method === 'session/set_mode') {
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: {} } })
        } else if (msg.method === 'session/prompt') {
          rows.push({
            seq: seq(),
            event: {
              jsonrpc: '2.0',
              method: 'session/update',
              params: {
                sessionId: 'agy-sess-1',
                update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'AGY remote done' } },
              },
            },
          })
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { stopReason: 'end_turn' } } })
          sess.verdict = 'exited'
        }
      }
    },
  })

  const hostA = { id: randomUUID(), host: 'server-a.invalid', user: 'u', port: 22, cwd: '/srv/a' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [hostA] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
    chat: () => ({ id: 'c', work: true, host: hostA }),
  }

  // Verify validateOptions allows board/team tools for ALL 3 remote agents, never memory_search
  const allTools = [
    ...peerToolDefinitions(),
    { name: 'board_read', description: 'r', inputSchema: { type: 'object', properties: {} } },
    { name: 'memory_search', description: 'm', inputSchema: { type: 'object', properties: {} } },
  ]
  for (const agent of ['codex', 'claude', 'antigravity']) {
    const validated = validateOptions(
      {
        id: randomUUID(),
        chatId: 'chat-' + agent,
        agent,
        host: hostA,
        remoteBoard: true,
        prompt: 'Collaborate',
        dynamicTools: allTools,
        onTool: async () => ({ ok: true }),
      },
      { root: dir, sandbox: false },
    )
    const names = validated.dynamicTools.map((d) => d.name)
    assert.ok(names.includes('jarvis_team'), `${agent} must get jarvis_team`)
    assert.ok(names.includes('doc_update'), `${agent} must get doc_update`)
    assert.ok(names.includes('board_read'), `${agent} must get board_read`)
    assert.ok(!names.includes('memory_search'), `${agent} must NOT get memory_search`)
  }

  // Test real HTTP peer bridge + reverse tunnel injection for remote Claude AND remote Antigravity
  const peerCalls = []
  const agents = createAgents({
    root: dir,
    sandbox: false,
    store,
    daemonFactory: async () => ({
      client: daemon.client,
      hostId: daemon.state.hostId,
      serverInstanceId: daemon.state.serverInstanceId,
      version: '1.03',
      capabilities: daemon.state.capabilities,
      closed: false,
    }),
    reverseForwarder: async ({ localPort }) => ({
      remotePort: localPort, // directly reachable on loopback for test
      close: () => {},
    }),
  })
  t.after(() => agents.dispose())

  for (const agent of ['claude', 'antigravity']) {
    const res = await agents.run({
      id: randomUUID(),
      chatId: 'member-' + agent,
      boardId: 'cross-group-1',
      agent,
      host: hostA,
      remoteBoard: true,
      prompt: 'Run cross-machine task',
      dynamicTools: peerToolDefinitions(),
      onTool: async (name, args) => {
        peerCalls.push({ agent, name, args })
        return { ok: true, from: agent }
      },
    })
    assert.match(res.text, agent === 'claude' ? /Claude remote done/ : /AGY remote done/)
  }

  // Confirm daemon /v1/agent/launch received valid peer_mcp.py descriptors for BOTH claude & agy!
  const claudeLaunch = daemon.state.launched.find((l) => l.agent === 'claude')
  const agyLaunch = daemon.state.launched.find((l) => l.agent === 'agy')
  assert.ok(claudeLaunch?.peer?.bridge_url?.startsWith('http://127.0.0.1:'))
  assert.equal(claudeLaunch.peer.group_id, 'cross-group-1')
  assert.ok(agyLaunch?.peer?.bridge_url?.startsWith('http://127.0.0.1:'))
  assert.equal(agyLaunch.peer.group_id, 'cross-group-1')

  // Verify RemoteMemberPeerBridge authentication, Origin rejection, group scoping, and tool invocation
  const bridge = new RemoteMemberPeerBridge({
    host: hostA,
    hostKey: 'k1',
    memberId: 'm-peer',
    groupId: 'grp-1',
    sessionId: 'sess-1',
    onPeerCall: async (tool, args) => ({ ok: true, tool, args }),
    reverseForwarder: async ({ localPort }) => ({ remotePort: localPort, close: () => {} }),
  })
  t.after(() => bridge.close())
  const desc = await bridge.start()

  const badAuth = await fetch(desc.bridge_url, {
    method: 'POST',
    headers: { Authorization: 'Bearer wrong', 'Content-Type': 'application/json' },
    body: JSON.stringify({ group_id: 'grp-1', jarvis_session_id: 'sess-1', tool: 'jarvis_team', arguments: { action: 'list' } }),
  })
  assert.equal(badAuth.status, 401)

  const badOrigin = await fetch(desc.bridge_url, {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + desc.token, Origin: 'https://evil.example', 'Content-Type': 'application/json' },
    body: JSON.stringify({ group_id: 'grp-1', jarvis_session_id: 'sess-1', tool: 'jarvis_team', arguments: { action: 'list' } }),
  })
  assert.equal(badOrigin.status, 403)

  const badGroup = await fetch(desc.bridge_url, {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + desc.token, 'Content-Type': 'application/json' },
    body: JSON.stringify({ group_id: 'wrong-group', jarvis_session_id: 'sess-1', tool: 'jarvis_team', arguments: { action: 'list' } }),
  })
  assert.equal(badGroup.status, 403)

  const good = await fetch(desc.bridge_url, {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + desc.token, 'Content-Type': 'application/json' },
    body: JSON.stringify({ group_id: 'grp-1', jarvis_session_id: 'sess-1', tool: 'jarvis_team', arguments: { action: 'list' } }),
  })
  assert.equal(good.status, 200)
  const goodJson = await good.json()
  assert.equal(goodJson.ok, true)
  assert.equal(goodJson.tool, 'jarvis_team')
})

// ─── 6. jarvis_team Peer Messaging Across Different Remote Servers + Local ──

test('jarvis_team peer messaging works seamlessly across local host + two different remote SSH servers', async (t) => {
  const dir = makeTempDir(t, 'wave2-peer-')
  const store = createStore(dir)
  t.after(() => store.close())

  const hostA = { id: randomUUID(), host: 'node-a.example', user: 'alice', port: 22, cwd: '~/a' }
  const hostB = { id: randomUUID(), host: 'node-b.example', user: 'bob', port: 2222, cwd: '~/b' }
  store.put('settings', { hosts: [hostA, hostB] })

  const chats = createChats({
    root: dir,
    store,
    sandbox: true,
    agents: { run: async () => ({ text: 'ok' }) },
    life: { tools: () => ({ dynamicTools: [] }) },
    connectors: {},
    emit() {},
  })
  const group = chats.board({ title: 'Cross-Machine Squad' })
  // Local member + Server A Claude + Server B Antigravity all on the SAME board!
  const localMem = chats.create({ work: true, title: 'Local Codex', agent: 'codex', board: group.id, scope: 'none' })
  const remoteA = chats.create({ work: true, title: 'Remote A Claude', agent: 'claude', host: hostA, board: group.id, scope: 'none' })
  const remoteB = chats.create({ work: true, title: 'Remote B AGY', agent: 'antigravity', host: hostB, board: group.id, scope: 'none' })

  const delivered = []
  const peer = createPeerCoordinator({
    store,
    boards: () => store.get('boards', []),
    saveBoards: (all) => store.put('boards', all),
    deliverMessage: (targetChat, receipt, resolveReceipt) => {
      delivered.push({ target: targetChat.id, message: receipt.message })
      setTimeout(() => resolveReceipt({ status: 'done', reply: `Ack from ${targetChat.title}` }), 30)
    },
  })

  // Validate tool schemas
  assert.equal(validatePeerToolCall('jarvis_team', { action: 'list' }), true)
  assert.throws(() => validatePeerToolCall('jarvis_team', { action: 'send', target: 'x' }), { code: 'invalid_action' })

  // List shows all 3 cross-machine teammates with host metadata and NO identityFile leak
  const listed = await peer.handlePeerTool(remoteA, 'jarvis_team', { action: 'list' })
  assert.equal(listed.members.length, 3)
  assert.ok(listed.members.some((m) => m.id === localMem.id && m.kind === 'local'))
  assert.ok(listed.members.some((m) => m.id === remoteA.id && m.host === 'alice@node-a.example:22'))
  assert.ok(listed.members.some((m) => m.id === remoteB.id && m.host === 'bob@node-b.example:2222'))

  // Send from Remote A -> Remote B with idempotent request ID
  const sent = await peer.handlePeerTool(remoteA, 'jarvis_team', {
    action: 'send',
    target: remoteB.id,
    message: 'Please run GPU benchmark',
    request: 'req-bench-1',
  })
  assert.equal(sent.ok, true)
  assert.equal(sent.receipt_id, 'req-bench-1')
  assert.equal(delivered.length, 1)

  // Replay same request ID -> idempotent, never delivers twice
  const replayed = await peer.handlePeerTool(remoteA, 'jarvis_team', {
    action: 'send',
    target: remoteB.id,
    message: 'Please run GPU benchmark',
    request: 'req-bench-1',
  })
  assert.equal(replayed.replayed, true)
  assert.equal(delivered.length, 1)

  // Conflicting payload with same request ID rejects
  await assert.rejects(
    peer.handlePeerTool(remoteA, 'jarvis_team', {
      action: 'send',
      target: remoteB.id,
      message: 'Different task',
      request: 'req-bench-1',
    }),
    { code: 'request_id_conflict' },
  )

  // Wait resolves with target reply
  const waited = await peer.handlePeerTool(remoteA, 'jarvis_team', {
    action: 'wait',
    target: remoteB.id,
    request: 'req-bench-1',
  })
  assert.equal(waited.status, 'done')
  assert.equal(waited.reply, 'Ack from Remote B AGY')
})

// ─── 7. P1: Model Catalog, ACP available_commands_update, AGY literalACP & /goal Block ─

test('Dynamic Model & Effort Catalog (remote daemon + caching + gpt-6.3-astra fallback) and /goal blocked on SSH', async (t) => {
  const dir = makeTempDir(t, 'wave2-models-')
  const daemon = await startMockDaemon(t)
  const host = { id: randomUUID(), host: 'gpu.invalid', user: 'u', port: 22, cwd: '~' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [host] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
  }
  const agents = createAgents({
    root: dir,
    sandbox: true,
    store,
    daemonFactory: async () => ({
      client: daemon.client,
      hostId: daemon.state.hostId,
      serverInstanceId: daemon.state.serverInstanceId,
      version: '1.03',
      capabilities: daemon.state.capabilities,
      closed: false,
    }),
  })
  t.after(() => agents.dispose())

  // Local fallback includes gpt-6.3-astra + efforts + speed tier
  const localIds = await agents.handle('models', { agent: 'codex' })
  assert.ok(localIds.includes('gpt-6.3-astra'))
  const localDetailed = await agents.handle('modelCatalog', { agent: 'codex' })
  assert.equal(localDetailed.models[0].id, 'gpt-6.3-astra')
  assert.ok(localDetailed.models[0].efforts.includes('xhigh'))
  assert.equal(localDetailed.cached, true) // cached from prior models call!

  // Remote daemon discovery for Codex, Claude & AGY
  const remoteCodex = await agents.handle('modelCatalog', { agent: 'codex', host, cwd: '~' })
  assert.equal(remoteCodex.source, 'remote')
  assert.equal(remoteCodex.models[0].id, 'gpt-6.3-astra')
  assert.equal(remoteCodex.models[0].tiers[0].id, 'fast')

  const remoteAgy = await agents.handle('modelCatalog', { agent: 'antigravity', host, cwd: '~' })
  assert.equal(remoteAgy.source, 'remote')
  assert.equal(remoteAgy.models[0].id, 'gemini-3-pro-high')
  assert.deepEqual(remoteAgy.models[0].efforts, ['low', 'high'])

  const remoteClaude = decodeRemoteModels(
    {
      agent: 'claude',
      picker: { options: [{ model: 'claude-opus-4-6', label: 'Opus 4.6' }], replaceBuiltInOptions: false },
      aliases: { sonnet: 'claude-sonnet-4-6' },
      ids: [],
    },
    'claude',
  )
  assert.ok(remoteClaude.some((m) => m.id === 'claude-opus-4-6'))
  assert.ok(remoteClaude.some((m) => m.id === 'claude-sonnet-4-6'))

  // Block /goal on remote SSH hosts!
  assert.throws(
    () =>
      validateOptions(
        { id: randomUUID(), chatId: 'c1', agent: 'codex', host, prompt: 'Run', goal: 'Ship feature' },
        { root: dir, sandbox: true },
      ),
    /不支持 \/goal/,
  )
})

test('ACP available_commands_update parsing + AGY steer literalACP escaping & ack confirmation', async (t) => {
  // 1) literalACP escapes leading `/` for paths like /src/app.ts and slash commands
  assert.equal(literalACP('/src/app.ts'), '/\u200bsrc/app.ts')
  assert.equal(literalACP('check /src/app.ts and /help please'), 'check /\u200bsrc/app.ts and /\u200bhelp please')
  assert.equal(literalACP('relative/path/only'), 'relative/path/only')

  // 2) parseProviderCommands strips leading slash, deduplicates, excludes logout
  const cmds = parseProviderCommands(
    [
      { name: '/deploy', description: 'Deploy service', input: { hint: '<env>' } },
      { name: 'deploy', description: 'Duplicate' },
      { name: 'logout', description: 'Should be excluded' },
      { name: 'custom-skill', description: 'My skill', kind: 'skill' },
    ],
    'antigravity',
  )
  assert.equal(cmds.length, 2)
  assert.equal(cmds[0].name, 'deploy')
  assert.equal(cmds[0].hint, 'env')
  assert.equal(cmds[1].kind, 'skill')

  // 3) End-to-end AGY ACP steer test over daemon: verifies available_commands_update +
  //    literalACP escaping of /src/app.ts + waiting for steer ack before resolving!
  const dir = makeTempDir(t, 'wave2-agy-steer-')
  let promptCount = 0
  let firstPromptId = null
  let secondPromptId = null
  let receivedSteerText = ''
  let releaseSteerAck = null

  const daemon = await startMockDaemon(t, {
    onAgentSend: async (body, st) => {
      const rows = st.eventsBySession.get(body.session_id)
      const seq = () => rows.length + 1
      const msg = body.message
      const sess = st.launched.find((s) => s.session_id === body.session_id)
      if (msg.method === 'initialize') {
        rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } } })
      } else if (msg.method === 'session/new') {
        rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { sessionId: 'agy-live-1' } } })
        // Emit available_commands_update right after session/new!
        rows.push({
          seq: seq(),
          event: {
            jsonrpc: '2.0',
            method: 'session/update',
            params: {
              sessionId: 'agy-live-1',
              update: {
                sessionUpdate: 'available_commands_update',
                availableCommands: [
                  { name: 'review-pr', description: 'Review pull request', input: { hint: 'pr-id' } },
                  { name: 'logout', description: 'Ignored' },
                ],
              },
            },
          },
        })
      } else if (msg.method === 'session/set_mode') {
        rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: {} } })
      } else if (msg.method === 'session/prompt') {
        promptCount++
        if (promptCount === 1) {
          firstPromptId = msg.id
          rows.push({
            seq: seq(),
            event: {
              jsonrpc: '2.0',
              method: 'session/update',
              params: { sessionId: 'agy-live-1', update: { sessionUpdate: 'plan', entries: [{ content: 'working' }] } },
            },
          })
        } else {
          secondPromptId = msg.id
          receivedSteerText = msg.params.prompt[0].text
          // Hold steer ack until test asserts steer promise is still pending!
          releaseSteerAck = () => {
            rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: firstPromptId, result: { stopReason: 'cancelled' } } })
            rows.push({
              seq: seq(),
              event: {
                jsonrpc: '2.0',
                method: 'session/update',
                params: {
                  sessionId: 'agy-live-1',
                  update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Steered cleanly' } },
                },
              },
            })
            rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: secondPromptId, result: { stopReason: 'end_turn' } } })
            sess.verdict = 'exited'
          }
        }
      }
    },
  })

  const host = { id: randomUUID(), host: 'agy.invalid', user: 'u', port: 22, cwd: '~' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [host] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
  }
  const agents = createAgents({
    root: dir,
    sandbox: false,
    store,
    daemonFactory: async () => ({
      client: daemon.client,
      hostId: daemon.state.hostId,
      serverInstanceId: daemon.state.serverInstanceId,
      version: '1.03',
      capabilities: daemon.state.capabilities,
      closed: false,
    }),
  })
  t.after(() => agents.dispose())

  const turnId = randomUUID()
  const events = []
  let gotPlan = false
  const turnPromise = agents.run(
    { id: turnId, chatId: 'chat-agy', agent: 'antigravity', host, prompt: 'Start work' },
    (e) => {
      events.push(e)
      if (e.type === 'progress') gotPlan = true
    },
  )

  // Wait until first turn is active
  for (let i = 0; i < 100 && !gotPlan; i++) await new Promise((r) => setTimeout(r, 20))
  assert.equal(gotPlan, true)

  // Verify ACP available_commands_update was captured & exposed!
  const exposedCmds = agents.providerCommands('chat-agy', 'antigravity')
  assert.equal(exposedCmds.length, 1)
  assert.equal(exposedCmds[0].name, 'review-pr')
  assert.ok(events.some((e) => e.type === 'commands' && e.commands[0].name === 'review-pr'))

  // Issue steer with leading path `/src/app.ts`
  let steerResolved = false
  const steerPromise = agents.handle('steer', { id: turnId, text: '/src/app.ts check imports' }).then((ok) => {
    steerResolved = true
    return ok
  })
  for (let i = 0; i < 100 && !releaseSteerAck; i++) await new Promise((r) => setTimeout(r, 20))
  assert.ok(releaseSteerAck, 'Steer prompt should reach daemon')
  assert.equal(receivedSteerText, '/\u200bsrc/app.ts check imports', 'AGY steer must escape leading / with literalACP')
  assert.equal(steerResolved, false, 'AGY steer MUST wait for ack confirmation before resolving!')

  releaseSteerAck()
  assert.equal(await steerPromise, true)
  const finalResult = await turnPromise
  assert.equal(finalResult.text, 'Steered cleanly')
})

// ─── 8. Multi-Section Collaborative Board Version Conflict, Ack & Export ────

test('Board section optimistic rev conflict protection, idempotency, unread badges, and Markdown export', () => {
  const team = {
    id: randomUUID(),
    title: 'Release Squad',
    boardTitle: '1.03 Parity Board',
    sections: ['Architecture', 'Testing'],
    posts: [],
    documents: [],
  }

  // Initial write on base 0 -> succeeds at rev 1
  const r1 = updateSection(team, {
    section: 'Architecture',
    base: 0,
    body: 'Initial design v1',
    author: 'Alice',
    request: 'edit-1',
  })
  assert.equal(r1.rev, 1)
  assert.equal(team.sectionState.Architecture.body, 'Initial design v1')

  // Replay same request ID -> idempotent
  const replay = updateSection(team, {
    section: 'Architecture',
    base: 0,
    body: 'Initial design v1',
    author: 'Alice',
    request: 'edit-1',
  })
  assert.equal(replay.replayed, true)
  assert.equal(replay.rev, 1)

  // Concurrent writer with stale base 0 -> throws optimistic version conflict!
  assert.throws(
    () =>
      updateSection(team, {
        section: 'Architecture',
        base: 0,
        body: 'Stale overwrite attempt',
        author: 'Bob',
        request: 'edit-2',
      }),
    (err) => {
      assert.equal(err.code, 'section_version_conflict')
      assert.equal(err.conflict, true)
      assert.equal(err.expectedRev, 1)
      assert.equal(err.actualBase, 0)
      assert.equal(err.currentBody, 'Initial design v1')
      assert.equal(err.currentAuthor, 'Alice')
      return true
    },
  )

  // Refresh to base 1 -> succeeds at rev 2
  const r2 = updateSection(team, {
    section: 'Architecture',
    base: 1,
    body: 'Merged design v2',
    author: 'Bob',
    request: 'edit-3',
  })
  assert.equal(r2.rev, 2)

  // Unread count & ack
  assert.equal(boardUnreadCount(team, 'Charlie'), 2)
  ackDocument(team, { actor: 'Charlie', through: 2 })
  assert.equal(boardUnreadCount(team, 'Charlie'), 0)

  // Secondary board document + Markdown export
  const extra = addDocument(team, 'QA Checklist', ['Smoke', 'Security'])
  updateSection(team, { document: extra.id, section: 'Smoke', base: 0, body: '- [x] All passed', author: 'QA' })
  const md = exportBoardMarkdown(team, team.id)
  assert.match(md, /# 1\.03 Parity Board/)
  assert.match(md, /## Architecture \(rev 2\)/)
  assert.match(md, /Merged design v2/)
})

test('killProcessTree uses taskkill /T /F on win32 simulation', () => {
  const spawned = []
  const origPlatform = Object.getOwnPropertyDescriptor(process, 'platform')
  Object.defineProperty(process, 'platform', { value: 'win32' })
  try {
    const fakeChild = Object.assign(new EventEmitter(), { pid: 98765, exitCode: null, signalCode: null, kill() {} })
    killProcessTree(fakeChild, (file, args) => {
      spawned.push({ file, args })
      return new EventEmitter()
    })
  } finally {
    Object.defineProperty(process, 'platform', origPlatform)
  }
  assert.equal(spawned.length, 1)
  assert.match(spawned[0].file, /taskkill\.exe$/i)
  assert.deepEqual(spawned[0].args, ['/PID', '98765', '/T', '/F'])
})

test('First-exec write race fix: ref.sent stays unset when first input fails and is set only after daemon confirms queued=true', async (t) => {
  const host = { host: 'exec-race.invalid', user: 'u', port: 22, cwd: '~' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [host] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
    chat: (id) => ({ id, work: true, host, agent: 'codex', access: 'read' }),
  }
  let inputAttempts = 0
  const hostId = randomUUID().replaceAll('-', '')
  const sid = randomUUID().replaceAll('-', '')
  const launchFake = () => {
    const child = new EventEmitter()
    child.exitCode = null
    child.signalCode = null
    child.stdout = new EventEmitter()
    child.stdout.setEncoding = () => {}
    child.stderr = new EventEmitter()
    child.kill = () => {
      child.exitCode = 0
      child.emit('close', 0)
    }
    let sawBoot = false
    let buf = ''
    child.stdin = new EventEmitter()
    child.stdin.writable = true
    child.stdin.end = () => {}
    child.stdin.write = (chunk) => {
      const s = Buffer.isBuffer(chunk) ? chunk.toString('utf8') : String(chunk)
      if (!sawBoot) {
        sawBoot = true
        setImmediate(() =>
          child.stdout.emit(
            'data',
            JSON.stringify({ id: 0, result: { hostId, version: '1.03', status: 'connected', live: 0, liveAgents: 0 } }) + '\n',
          ),
        )
        return true
      }
      buf += s
      let nl
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl)
        buf = buf.slice(nl + 1)
        const req = JSON.parse(line)
        if (req.method === 'start') {
          setImmediate(() =>
            child.stdout.emit(
              'data',
              JSON.stringify({
                id: req.id,
                result: { session_id: sid, operation_id: req.body.operation_id, verdict: 'live' },
              }) + '\n',
            ),
          )
        } else if (req.method === 'resize') {
          setImmediate(() =>
            child.stdout.emit(
              'data',
              JSON.stringify({
                id: req.id,
                result: {
                  session_id: sid,
                  operation_id: store.get([...map.keys()].find((k) => k.startsWith('remote.pty.'))).op,
                  verdict: 'live',
                  queued: true,
                },
              }) + '\n',
            ),
          )
        } else if (req.method === 'input') {
          inputAttempts++
          if (inputAttempts === 1) {
            // Fail first input before transport confirmation!
            setImmediate(() => child.stdout.emit('data', JSON.stringify({ id: req.id, error: 'unavailable' }) + '\n'))
          } else {
            setImmediate(() =>
              child.stdout.emit(
                'data',
                JSON.stringify({
                  id: req.id,
                  result: { session_id: sid, operation_id: store.get([...map.keys()].find((k) => k.startsWith('remote.pty.'))).op, verdict: 'live', queued: true },
                }) + '\n',
              ),
            )
          }
        } else if (req.method === 'output') {
          setImmediate(() =>
            child.stdout.emit(
              'data',
              JSON.stringify({
                id: req.id,
                result: {
                  session_id: sid,
                  operation_id: store.get([...map.keys()].find((k) => k.startsWith('remote.pty.'))).op,
                  verdict: 'live',
                  offset: req.body.offset,
                  next_offset: req.body.offset,
                  truncated: false,
                  data: '',
                },
              }) + '\n',
            ),
          )
        }
      }
      return true
    }
    return child
  }

  const rt = createRemoteRuntime({ store, sandbox: false, launch: launchFake })
  t.after(() => rt.dispose())
  await rt.handle('remoteCheck', { host })
  // First start fails during initial exec input -> ref.sent MUST NOT be marked true!
  await assert.rejects(rt.handle('terminalStart', { id: 't1', chatId: 'c1', host, agent: 'codex', access: 'read' }))
  const ptyKey = [...map.keys()].find((k) => k.startsWith('remote.pty.'))
  assert.ok(!store.get(ptyKey).sent, 'ref.sent must remain falsy when first exec input failed')

  // Retry succeeds -> ref.sent becomes true ONLY after daemon confirms queued=true!
  await rt.handle('terminalStart', { id: 't2', chatId: 'c1', host, agent: 'codex', access: 'read' })
  assert.equal(store.get(ptyKey).sent, true)
  assert.equal(inputAttempts, 2)
  await rt.handle('terminalStop', { id: 't2' })
})

test('AGY steer resolves false when provider rejects steer RPC instead of falsely returning true', async (t) => {
  const dir = makeTempDir(t, 'wave2-agy-reject-')
  let promptCount = 0
  const daemon = await startMockDaemon(t, {
    onAgentSend: async (body, st) => {
      const rows = st.eventsBySession.get(body.session_id)
      const seq = () => rows.length + 1
      const msg = body.message
      const sess = st.launched.find((s) => s.session_id === body.session_id)
      if (msg.method === 'initialize') {
        rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } } })
      } else if (msg.method === 'session/new') {
        rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { sessionId: 'agy-rej-1' } } })
      } else if (msg.method === 'session/set_mode') {
        rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: {} } })
      } else if (msg.method === 'session/prompt') {
        promptCount++
        if (promptCount === 1) {
          rows.push({
            seq: seq(),
            event: {
              jsonrpc: '2.0',
              method: 'session/update',
              params: { sessionId: 'agy-rej-1', update: { sessionUpdate: 'plan', entries: [{ content: 'working' }] } },
            },
          })
        } else {
          rows.push({
            seq: seq(),
            event: { jsonrpc: '2.0', id: msg.id, error: { code: -32000, message: 'steer refused' } },
          })
          sess.verdict = 'exited'
        }
      }
    },
  })
  const host = { id: randomUUID(), host: 'agy-rej.invalid', user: 'u', port: 22, cwd: '~' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [host] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
  }
  const agents = createAgents({
    root: dir,
    sandbox: false,
    store,
    daemonFactory: async () => ({
      client: daemon.client,
      hostId: daemon.state.hostId,
      serverInstanceId: daemon.state.serverInstanceId,
      version: '1.03',
      capabilities: daemon.state.capabilities,
      closed: false,
    }),
  })
  t.after(() => agents.dispose())

  const turnId = randomUUID()
  let gotPlan = false
  const turnPromise = agents.run(
    { id: turnId, chatId: 'chat-agy-rej', agent: 'antigravity', host, prompt: 'Start' },
    (e) => {
      if (e.type === 'progress') gotPlan = true
    },
  )
  for (let i = 0; i < 100 && !gotPlan; i++) await new Promise((r) => setTimeout(r, 20))
  const accepted = await agents.handle('steer', { id: turnId, text: '/src/bad.ts' })
  assert.equal(accepted, false, 'AGY steer must resolve false when provider returns an error')
  await assert.rejects(turnPromise)
})
