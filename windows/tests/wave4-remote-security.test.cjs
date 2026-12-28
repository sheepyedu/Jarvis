'use strict'
// Wave 4 Track A comprehensive verification suite:
// 1. OpenSSH ClearAllForwardings fix with -L / -R vs non-forwarding commands
// 2. Remote Codex/ACP check_input() parity (omitting config, dynamicTools, mcpServers)
// 3. Remote multi-turn daemon session reuse, leak prevention & POSIX/local attachments
// 4. peerCoordinator non-blocking async dispatch + Antigravity jarvis_peer auto-allow
// 5. files.remoteUpload exfiltration guard, pendingPicks promotion, agents-platform hardening
// 6. RemoteMediaRangeProxy hardening (Host, Origin, CSP, CORP, HTML/SVG sandbox, 2048 cap) + index.html CSP
// 7. agents.cjs schedule_create(minutes), parseProviderCommands, scrubbed tool metadata, Codex auth probe
// 8. Remote PTY via DaemonHttpClient + terminalLog + package.cjs @types/* exclusion + UI/main wiring checks

const { test } = require('node:test')
const assert = require('node:assert/strict')
const http = require('node:http')
const net = require('node:net')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { randomUUID, randomBytes } = require('node:crypto')

const {
  buildSshTunnelArgs,
  createRemoteRuntime,
  DaemonHttpClient,
} = require('../desktop/agents-remote.cjs')
const {
  remoteHost,
  isUnsafeWindowsPath,
} = require('../desktop/agents-platform.cjs')
const {
  createAgents,
  parseProviderCommands,
  probeCodexAuth,
  scrubToolValue,
} = require('../desktop/agents.cjs')
const { createFiles } = require('../desktop/files.cjs')
const { RemoteMediaRangeProxy } = require('../desktop/remote-media-proxy.cjs')
const { createPeerCoordinator } = require('../desktop/work-team.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { peerToolDefinitions } = require('../desktop/agents-mcp.cjs')
const pkgTools = require('../tools/package.cjs')

const ROOT = path.resolve(__dirname, '..')

function makeTempDir(t, prefix = 'wave4-') {
  const dir = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), prefix)))
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 }))
  return dir
}

// Mirror jarvis_remote_daemon.py check_input() strictly so tests catch any forbidden key!
function daemonCheckInput(obj) {
  if (obj && typeof obj === 'object' && !Array.isArray(obj)) {
    for (const [k, v] of Object.entries(obj)) {
      const key = k.toLowerCase().replace(/[^a-z]/g, '')
      if (
        key === 'config' ||
        ['memory', 'mcp', 'jarvishome', 'dynamictools', 'credential'].some((s) => key.includes(s))
      ) {
        throw Object.assign(Error('forbidden_capability'), { code: 'forbidden_capability' })
      }
      daemonCheckInput(v)
    }
  } else if (Array.isArray(obj)) {
    for (const v of obj) daemonCheckInput(v)
  } else if (
    typeof obj === 'string' &&
    /(?:\/Library\/Application Support\/Jarvis(?:\/|$)|jarvis[_-]memory|memory_search|memory:\/\/)/i.test(obj)
  ) {
    throw Object.assign(Error('forbidden_memory'), { code: 'forbidden_memory' })
  }
}

async function startStrictMockDaemon(t, opts = {}) {
  const token = 'w4-token-' + randomBytes(16).toString('hex')
  const hostId = randomUUID().replaceAll('-', '')
  const serverInstanceId = randomUUID().replaceAll('-', '')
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
    launched: [],
    sent: [],
    stopped: [],
    uploads: new Map(),
    eventsBySession: new Map(),
    ptySessions: new Map(),
    onAgentSend: opts.onAgentSend || null,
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

    try {
      if (pathname === '/v1/fs/upload_chunk') {
        const rest = { ...body }
        delete rest.data_b64
        daemonCheckInput(rest)
      } else if (req.method === 'POST') {
        daemonCheckInput(body)
      }
    } catch (err) {
      return sendJson({ error: err.code || 'forbidden_capability' }, 400)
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
      return sendJson({
        server_instance_id: state.serverInstanceId,
        host_id: state.hostId,
        version: '1.03',
        pid: process.pid,
        capabilities: state.capabilities,
        verdict: 'ok',
        live_agents: state.launched.filter((s) => s.verdict === 'live').length,
        live_ptys: [...state.ptySessions.values()].filter((s) => s.verdict === 'live').length,
      })
    }
    if (pathname === '/v1/agent/list') {
      return sendJson({ sessions: state.launched })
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
      state.eventsBySession.set(sid, [])
      return sendJson(rec)
    }
    if (pathname === '/v1/agent/send') {
      state.sent.push(body)
      if (state.onAgentSend) await state.onAgentSend(body, state)
      return sendJson({ session_id: body.session_id, verdict: 'live', queued: true })
    }
    if (pathname === '/v1/agent/stop') {
      state.stopped.push(body.session_id)
      const rec = state.launched.find((s) => s.session_id === body.session_id)
      if (rec) rec.verdict = 'exited'
      return sendJson({ session_id: body.session_id, verdict: 'exited', queued: true })
    }
    if (pathname === '/v1/agent/events') {
      const sid = url.searchParams.get('session_id')
      const direction = url.searchParams.get('direction') || 'after'
      const afterSeq = Number(url.searchParams.get('after_seq') || 0)
      const limit = Number(url.searchParams.get('limit') || 200)
      const wantStream =
        url.searchParams.get('stream') === '1' ||
        String(req.headers.accept || '').includes('text/event-stream')
      const buildPage = (dir, after) => {
        const all = state.eventsBySession.get(sid) || []
        const oldest = all.length ? all[0].seq : 0
        const latest = all.length ? all[all.length - 1].seq : 0
        const sess = state.launched.find((s) => s.session_id === sid)
        const verdict = sess ? sess.verdict : 'exited'
        const slice =
          dir === 'hydrate' ? all.slice(-limit) : all.filter((r) => r.seq > after).slice(0, limit)
        return {
          session_id: sid,
          verdict,
          events: slice,
          oldest_seq: oldest,
          latest_seq: latest,
          has_older: slice.length ? slice[0].seq > oldest : false,
          has_more: slice.length ? slice[slice.length - 1].seq < latest : false,
          journal_gap: false,
        }
      }
      if (wantStream) {
        res.writeHead(200, {
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-store',
          Connection: 'close',
        })
        let cur = afterSeq
        let alive = true
        req.once('close', () => {
          alive = false
        })
        for (let i = 0; i < 120 && alive; i++) {
          const page = buildPage('after', cur)
          if (page.events.length || page.verdict !== 'live') {
            res.write('data: ' + JSON.stringify(page) + '\n\n')
            if (page.events.length) cur = page.events[page.events.length - 1].seq
            if (page.verdict !== 'live' && !page.has_more) break
          }
          await new Promise((r) => setTimeout(r, 10))
        }
        res.end()
        return
      }
      return sendJson(buildPage(direction, afterSeq))
    }
    if (pathname === '/v1/fs/upload_chunk') {
      const { session_id, upload_id, filename, offset, data_b64, final } = body
      const chunk = Buffer.from(data_b64, 'base64')
      const remotePath = `/tmp/jarvis-remote-uploads-1000/${session_id}/${upload_id}-${filename}`
      const existing = state.uploads.get(remotePath) || Buffer.alloc(0)
      if (offset !== existing.length) return sendJson({ error: 'offset_mismatch' }, 400)
      const next = Buffer.concat([existing, chunk])
      state.uploads.set(remotePath, next)
      return sendJson({ path: remotePath, size: next.length, complete: !!final })
    }
    if (pathname === '/v1/pty/start') {
      let sess = [...state.ptySessions.values()].find((s) => s.operation_id === body.operation_id)
      if (!sess) {
        const sid = randomUUID().replaceAll('-', '')
        sess = {
          session_id: sid,
          operation_id: body.operation_id,
          verdict: 'live',
          buf: Buffer.from('remote-pty-ready\r\n'),
        }
        state.ptySessions.set(sid, sess)
      }
      return sendJson({
        session_id: sess.session_id,
        operation_id: sess.operation_id,
        verdict: sess.verdict,
      })
    }
    if (pathname === '/v1/pty/input') {
      const sess = state.ptySessions.get(body.session_id)
      if (!sess) return sendJson({ error: 'not_found' }, 404)
      const decoded = Buffer.from(body.data, 'base64')
      sess.buf = Buffer.concat([sess.buf, decoded])
      return sendJson({
        session_id: sess.session_id,
        operation_id: sess.operation_id,
        verdict: sess.verdict,
        queued: true,
      })
    }
    if (pathname === '/v1/pty/resize') {
      const sess = state.ptySessions.get(body.session_id)
      if (!sess) return sendJson({ error: 'not_found' }, 404)
      return sendJson({
        session_id: sess.session_id,
        operation_id: sess.operation_id,
        verdict: sess.verdict,
        queued: true,
      })
    }
    if (pathname === '/v1/pty/stop') {
      const sess = state.ptySessions.get(body.session_id)
      if (!sess) return sendJson({ error: 'not_found' }, 404)
      sess.verdict = 'exited'
      return sendJson({
        session_id: sess.session_id,
        operation_id: sess.operation_id,
        verdict: 'exited',
        queued: true,
      })
    }
    if (pathname === '/v1/pty/output') {
      const sid = url.searchParams.get('session_id')
      const startOff = Number(url.searchParams.get('offset') || 0)
      const sess = state.ptySessions.get(sid)
      if (!sess) return sendJson({ error: 'not_found' }, 404)
      const wantStream = url.searchParams.get('stream') === '1'
      if (wantStream) {
        res.writeHead(200, {
          'Content-Type': 'text/event-stream',
          'Cache-Control': 'no-store',
          Connection: 'close',
        })
        let cur = startOff
        let alive = true
        req.once('close', () => {
          alive = false
        })
        for (let i = 0; i < 80 && alive; i++) {
          if (sess.buf.length > cur || sess.verdict !== 'live') {
            const slice = sess.buf.subarray(cur)
            const row = {
              session_id: sess.session_id,
              operation_id: sess.operation_id,
              verdict: sess.verdict,
              offset: cur,
              next_offset: sess.buf.length,
              truncated: false,
              data: slice.toString('base64'),
              exit_code: sess.verdict === 'exited' ? 0 : null,
            }
            cur = sess.buf.length
            res.write('data: ' + JSON.stringify(row) + '\n\n')
            if (sess.verdict !== 'live') break
          }
          await new Promise((r) => setTimeout(r, 15))
        }
        res.end()
        return
      }
      const slice = sess.buf.subarray(startOff)
      return sendJson({
        session_id: sess.session_id,
        operation_id: sess.operation_id,
        verdict: sess.verdict,
        offset: startOff,
        next_offset: sess.buf.length,
        truncated: false,
        data: slice.toString('base64'),
        exit_code: sess.verdict === 'exited' ? 0 : null,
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

// ─── 1. OpenSSH ClearAllForwardings fix ──────────────────────────────────────

test('buildSshTunnelArgs omits ClearAllForwardings=yes with -L and -R, keeps it without forwardings', () => {
  const host = { id: randomUUID(), host: 'gpu.example.com', user: 'dev', port: 22, cwd: '~' }

  const localFwd = buildSshTunnelArgs(host, { localPort: 19001, remotePort: 29001 })
  assert.equal(localFwd.args.includes('ClearAllForwardings=yes'), false)
  assert.equal(localFwd.args.includes('ClearAllForwardings=no'), true)
  assert.ok(localFwd.args.includes('-L'))

  const revFwd = buildSshTunnelArgs(host, { reverseForward: { remotePort: 0, localPort: 19002 } })
  assert.equal(revFwd.args.includes('ClearAllForwardings=yes'), false)
  assert.equal(revFwd.args.includes('ClearAllForwardings=no'), true)
  assert.ok(revFwd.args.includes('-R'))

  const plainCmd = buildSshTunnelArgs(host, { command: 'true' })
  assert.equal(plainCmd.args.includes('ClearAllForwardings=yes'), true)
  assert.equal(plainCmd.args.includes('ClearAllForwardings=no'), false)
})

// ─── 2. Remote Codex & ACP check_input() compliance + Multi-Turn Session Reuse ─

test('Remote Codex & ACP omit config/dynamicTools/mcpServers (passing strict daemon check_input) and reuse live daemon session across turns', async (t) => {
  const dir = makeTempDir(t, 'wave4-remote-turns-')
  let codexTurnCount = 0
  let claudeTurnCount = 0
  const daemon = await startStrictMockDaemon(t, {
    onAgentSend: async (body, st) => {
      const rows = st.eventsBySession.get(body.session_id)
      const seq = () => rows.length + 1
      const msg = body.message
      const sess = st.launched.find((s) => s.session_id === body.session_id)

      if (sess.agent === 'codex') {
        if (msg.method === 'initialize') {
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: {} } })
        } else if (msg.method === 'thread/start') {
          assert.equal(Object.hasOwn(msg.params, 'config'), false, 'Remote Codex must omit config')
          assert.equal(Object.hasOwn(msg.params, 'dynamicTools'), false, 'Remote Codex must omit dynamicTools')
          rows.push({
            seq: seq(),
            event: { jsonrpc: '2.0', id: msg.id, result: { thread: { id: 'thr-remote-1', ephemeral: false } } },
          })
        } else if (msg.method === 'turn/start') {
          codexTurnCount++
          const turnId = 'turn-' + codexTurnCount
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { turn: { id: turnId } } } })
          rows.push({
            seq: seq(),
            event: {
              jsonrpc: '2.0',
              method: 'item/completed',
              params: {
                threadId: 'thr-remote-1',
                turnId,
                item: {
                  type: 'commandExecution',
                  id: 'cmd-' + codexTurnCount,
                  command: 'echo hello && curl -H "Authorization: Bearer supersecret123"',
                  cwd: '/home/remote',
                  aggregatedOutput: 'hello\nOPENAI_API_KEY=sk-proj-secret1234567890',
                  status: 'completed',
                  exitCode: 0,
                },
              },
            },
          })
          rows.push({
            seq: seq(),
            event: {
              jsonrpc: '2.0',
              method: 'turn/completed',
              params: {
                threadId: 'thr-remote-1',
                turnId,
                turn: {
                  id: turnId,
                  status: 'completed',
                  items: [{ type: 'agentMessage', id: 'msg-' + codexTurnCount, text: 'Codex reply #' + codexTurnCount }],
                },
              },
            },
          })
          // Keep daemon session LIVE for Turn 2 reuse!
        }
      } else if (sess.agent === 'claude' && msg.type === 'user') {
        claudeTurnCount++
        if (claudeTurnCount === 1) {
          rows.push({ seq: seq(), event: { type: 'system', subtype: 'init', session_id: 'claude-live-1' } })
        }
        rows.push({
          seq: seq(),
          event: {
            type: 'result',
            session_id: 'claude-live-1',
            subtype: 'success',
            result: 'Claude reply #' + claudeTurnCount,
          },
        })
        // Keep daemon session LIVE for Turn 2 reuse!
      } else if (sess.agent === 'agy') {
        if (msg.method === 'initialize') {
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 1, agentCapabilities: {} } } })
        } else if (msg.method === 'session/new') {
          assert.equal(Object.hasOwn(msg.params, 'mcpServers'), false, 'Remote ACP must omit mcpServers')
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { sessionId: 'agy-remote-1' } } })
        } else if (msg.method === 'session/set_mode') {
          rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: {} } })
        } else if (msg.method === 'session/prompt') {
          // Verify jarvis_peer permission auto-allow!
          rows.push({
            seq: seq(),
            event: {
              jsonrpc: '2.0',
              id: 777,
              method: 'session/request_permission',
              params: {
                sessionId: 'agy-remote-1',
                toolCall: {
                  toolCallId: 'tc-peer-1',
                  name: 'call_mcp_tool',
                  status: 'pending',
                  args: { ServerName: 'jarvis_peer', ToolName: 'jarvis_team', Arguments: { action: 'list' } },
                  rawInput: { ServerName: 'jarvis_peer', ToolName: 'jarvis_team', Arguments: { action: 'list' } },
                },
                options: [{ optionId: 'allow-1', kind: 'allow_once', name: 'Allow once' }],
              },
            },
          })
          // Wait briefly for auto-allow reply, then complete prompt
          setTimeout(() => {
            rows.push({
              seq: seq(),
              event: {
                jsonrpc: '2.0',
                method: 'session/update',
                params: {
                  sessionId: 'agy-remote-1',
                  update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'AGY ok' } },
                },
              },
            })
            rows.push({ seq: seq(), event: { jsonrpc: '2.0', id: msg.id, result: { stopReason: 'end_turn' } } })
          }, 40)
        }
      }
    },
  })

  const host = { id: randomUUID(), host: 'remote.invalid', user: 'dev', port: 22, cwd: '~' }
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
    reverseForwarder: async ({ localPort }) => ({ remotePort: localPort, close: () => {} }),
  })
  t.after(() => agents.dispose())

  // Codex Turn 1 (with both local upload file AND already-uploaded remote POSIX path)
  const localAtt = path.join(dir, 'notes.txt')
  fs.writeFileSync(localAtt, 'local data')
  const codexEvents = []
  const c1 = await agents.run(
    {
      id: randomUUID(),
      chatId: 'chat-codex-multi',
      agent: 'codex',
      host,
      prompt: 'Turn 1',
      remoteUpload: true,
      attachments: [localAtt, '/home/remote/already-there.csv'],
    },
    (e) => codexEvents.push(e),
  )
  assert.equal(c1.text, 'Codex reply #1')
  assert.ok(c1.daemonSessionId)
  assert.equal(daemon.state.launched.filter((s) => s.agent === 'codex').length, 1)
  assert.equal(daemon.state.uploads.size, 1, 'Local file uploaded, remote POSIX path passed without fs.stat')

  // Verify tool metadata was emitted and scrubbed!
  const toolEv = codexEvents.find((e) => e.type === 'tool' && e.status === 'completed')
  assert.ok(toolEv, 'Codex tool event emitted')
  assert.equal(toolEv.path, '/home/remote')
  assert.ok(toolEv.command && !toolEv.command.includes('supersecret123'), 'Bearer secret scrubbed from command')
  assert.ok(toolEv.output && !toolEv.output.includes('sk-proj-secret1234567890'), 'API key scrubbed from output')

  // Codex Turn 2 reuses the SAME live daemonSessionId (no second launch, no second initialize!)
  const c2 = await agents.run({
    id: randomUUID(),
    chatId: 'chat-codex-multi',
    agent: 'codex',
    host,
    sessionId: c1.sessionId,
    daemonSessionId: c1.daemonSessionId,
    prompt: 'Turn 2',
  })
  assert.equal(c2.text, 'Codex reply #2')
  assert.equal(c2.daemonSessionId, c1.daemonSessionId)
  assert.equal(daemon.state.launched.filter((s) => s.agent === 'codex').length, 1)
  const codexInits = daemon.state.sent.filter((s) => s.session_id === c1.daemonSessionId && s.message?.method === 'initialize')
  assert.equal(codexInits.length, 1, 'Reused live Codex session must not send duplicate initialize')

  // Claude Turn 1 + Turn 2 reuse live daemonSessionId cleanly without Turn-2 crash
  const cl1 = await agents.run({
    id: randomUUID(),
    chatId: 'chat-claude-multi',
    agent: 'claude',
    host,
    prompt: 'Hello Claude',
  })
  assert.equal(cl1.text, 'Claude reply #1')
  const cl2 = await agents.run({
    id: randomUUID(),
    chatId: 'chat-claude-multi',
    agent: 'claude',
    host,
    sessionId: cl1.sessionId,
    daemonSessionId: cl1.daemonSessionId,
    prompt: 'Follow-up Claude',
  })
  assert.equal(cl2.text, 'Claude reply #2')
  assert.equal(cl2.daemonSessionId, cl1.daemonSessionId)
  assert.equal(daemon.state.launched.filter((s) => s.agent === 'claude').length, 1)

  // Antigravity remote ACP omits mcpServers AND auto-allows verified jarvis_peer permission
  const agyEvents = []
  const a1 = await agents.run(
    {
      id: randomUUID(),
      chatId: 'chat-agy-peer',
      boardId: 'grp-agy',
      agent: 'antigravity',
      host,
      remoteBoard: true,
      dynamicTools: peerToolDefinitions(),
      onTool: async () => ({ ok: true }),
      prompt: 'Check teammates',
    },
    (e) => agyEvents.push(e),
  )
  assert.equal(a1.text, 'AGY ok')
  assert.equal(agyEvents.some((e) => e.type === 'question'), false, 'jarvis_peer must be auto-allowed without prompting user')
  const permReply = daemon.state.sent.find((s) => s.message?.id === 777)
  assert.deepEqual(permReply?.message?.result, { outcome: { outcome: 'selected', optionId: 'allow-1' } })
})

// ─── 3. peerCoordinator Non-Blocking Async Dispatch ──────────────────────────

test('peerCoordinator send returns immediately without blocking on long turn and resolves receipt asynchronously', async (t) => {
  const dir = makeTempDir(t, 'wave4-peer-async-')
  const store = createStore(dir)
  t.after(() => store.close())

  const chats = createChats({
    root: dir,
    store,
    sandbox: true,
    agents: { run: async () => ({ text: 'ok' }) },
    life: { tools: () => ({ dynamicTools: [] }) },
    connectors: {},
    emit() {},
  })
  const group = chats.board({ title: 'Async Team' })
  const sender = chats.create({ work: true, title: 'Sender', agent: 'codex', board: group.id, scope: 'none' })
  const target = chats.create({ work: true, title: 'Target', agent: 'claude', board: group.id, scope: 'none' })

  let releaseTurn
  const peer = createPeerCoordinator({
    store,
    boards: () => store.get('boards', []),
    saveBoards: (all) => store.put('boards', all),
    deliverMessage: async (_targetChat, _receipt, resolveReceipt) => {
      resolveReceipt({ status: 'running' })
      await new Promise((r) => {
        releaseTurn = r
      })
      resolveReceipt({ status: 'done', reply: 'Async reply finished' })
    },
  })

  const t0 = Date.now()
  const sent = await peer.handlePeerTool(sender, 'jarvis_team', {
    action: 'send',
    target: target.id,
    message: 'Long running task',
    request: 'async-req-1',
  })
  const elapsed = Date.now() - t0
  assert.ok(elapsed < 500, `send must return immediately without blocking (took ${elapsed}ms)`)
  assert.equal(sent.ok, true)
  assert.equal(sent.status, 'running')
  assert.equal(sent.receipt_id, 'async-req-1')

  // Complete asynchronously and verify wait receives the final done receipt
  setTimeout(() => releaseTurn(), 30)
  const waited = await peer.handlePeerTool(sender, 'jarvis_team', {
    action: 'wait',
    target: target.id,
    request: 'async-req-1',
  })
  assert.equal(waited.status, 'done')
  assert.equal(waited.reply, 'Async reply finished')
})

// ─── 4. files.remoteUpload Exfiltration Guard & pendingPicks Promotion ───────

test('files.remoteUpload rejects ungranted/symlink/UNC files, accepts granted files; pendingPicks promotes outside-workspace picks', async (t) => {
  const dir = makeTempDir(t, 'wave4-files-')
  const outsideFile = path.join(dir, 'outside-secret.txt')
  const grantedFile = path.join(dir, 'granted.txt')
  const symlinkFile = path.join(dir, 'link.txt')
  fs.writeFileSync(outsideFile, 'top-secret')
  fs.writeFileSync(grantedFile, 'user-selected')
  fs.symlinkSync(grantedFile, symlinkFile)

  const stamps = new Map()
  const store = {
    chat: (id) =>
      id === 'remote-1'
        ? { id, work: true, host: { host: 'srv.invalid', cwd: '~' }, mobile: false, archived: false }
        : { id, work: false, host: null, mobile: false, archived: false, cwd: path.join(dir, 'Workspace') },
    attachment: () => false,
    rememberAttachment: (cid, h, st) => stamps.set(cid + '|' + h, st),
    attachmentStamp: (cid, h) => stamps.get(cid + '|' + h),
  }

  const uploaded = []
  const filesApi = createFiles({
    root: dir,
    store,
    protocol: { handle() {} },
    getRemote: () => ({
      uploadFile: async (_host, params) => {
        uploaded.push(params.localPath)
        return { path: '/tmp/jarvis-remote-uploads/' + path.basename(params.localPath), size: 13, complete: true }
      },
    }),
  })

  // 1) Ungranted file MUST be rejected!
  await assert.rejects(
    filesApi.handle('remoteUpload', { chatId: 'remote-1', sessionId: 'sess1', files: [outsideFile] }),
    /重新选择|Select the attachment again/i,
  )
  assert.equal(uploaded.length, 0)

  // 2) Symlink MUST be rejected even if target is granted!
  filesApi.grant(grantedFile, 'remote-1')
  await assert.rejects(
    filesApi.handle('remoteUpload', { chatId: 'remote-1', sessionId: 'sess1', files: [symlinkFile] }),
    /符号链接|重新选择/i,
  )

  // 3) UNC / unsafe Windows path MUST be rejected!
  await assert.rejects(
    filesApi.handle('remoteUpload', { chatId: 'remote-1', sessionId: 'sess1', files: ['\\\\evil\\share\\secret.txt'] }),
    /不安全|无效/i,
  )

  // 4) Granted file on remote chat succeeds!
  const ok = await filesApi.handle('remoteUpload', {
    chatId: 'remote-1',
    sessionId: 'sess1',
    files: [grantedFile],
  })
  assert.equal(ok.ok, true)
  assert.deepEqual(uploaded, [grantedFile])

  // 5) verifyRemoteAttachment allows granted local files AND remote POSIX paths, blocks ungranted files
  assert.equal(filesApi.verifyRemoteAttachment({ chatId: 'remote-1', file: grantedFile }), grantedFile)
  assert.equal(filesApi.verifyRemoteAttachment({ chatId: 'remote-1', file: '/home/remote/report.png' }), '/home/remote/report.png')
  assert.throws(() => filesApi.verifyRemoteAttachment({ chatId: 'remote-1', file: outsideFile }), /重新选择|Select/i)

  // 6) pendingPicks: picking a file outside Workspace with null chatId (Home Landing) promotes cleanly on resolve!
  const homePick = path.join(dir, 'home-landing-pick.md')
  fs.writeFileSync(homePick, 'picked on home landing')
  filesApi.grant(homePick, null)
  const resolved = filesApi.resolve({ file: homePick, chatId: 'local-home-1' })
  assert.equal(resolved, homePick)
  // Modifying the file invalidates the promoted grant
  fs.writeFileSync(homePick, 'tampered content')
  assert.throws(() => filesApi.resolve({ file: homePick, chatId: 'local-home-1' }), /重新选择|Select/i)
})

// ─── 5. agents-platform.cjs Hardening ────────────────────────────────────────

test('agents-platform.cjs rejects UNC identityFile & CONIN$/COM0/superscript device names while preserving extended host fields', () => {
  assert.equal(isUnsafeWindowsPath('C:\\Users\\a\\CONIN$'), true)
  assert.equal(isUnsafeWindowsPath('C:\\Users\\a\\CONOUT$.txt'), true)
  assert.equal(isUnsafeWindowsPath('C:\\Users\\a\\COM0'), true)
  assert.equal(isUnsafeWindowsPath('C:\\Users\\a\\LPT0.log'), true)
  assert.equal(isUnsafeWindowsPath('C:\\Users\\a\\COM\u00b9'), true)
  assert.equal(isUnsafeWindowsPath('C:\\Users\\a\\LPT\u00b3.txt'), true)
  assert.equal(isUnsafeWindowsPath('\\\\evil\\share\\id_ed25519'), true)
  assert.equal(isUnsafeWindowsPath('//evil/share/id_ed25519'), true)

  assert.throws(
    () => remoteHost({ host: 'srv.example', cwd: '~', identityFile: '\\\\evil\\share\\id_rsa' }),
    /不安全路径/,
  )
  assert.throws(
    () => remoteHost({ host: 'srv.example', cwd: '~', identityFile: '//evil/share/id_rsa' }),
    /不安全路径/,
  )

  const id = randomUUID()
  const fp = 'SHA256:' + 'A'.repeat(43)
  const preserved = remoteHost({
    id,
    host: 'gpu.example.com',
    user: 'alice',
    port: 2222,
    cwd: '~/proj',
    label: 'GPU Box',
    proxyJump: 'bastion@jump.example.com',
    fingerprint: fp,
    trustedFingerprint: fp,
  })
  assert.equal(preserved.id, id)
  assert.equal(preserved.label, 'GPU Box')
  assert.equal(preserved.proxyJump, 'bastion@jump.example.com')
  assert.equal(preserved.fingerprint, fp)
  assert.equal(preserved.trustedFingerprint, fp)
})

// ─── 6. RemoteMediaRangeProxy Hardening & index.html CSP ─────────────────────

test('RemoteMediaRangeProxy rejects Origin & bad Host, sandboxes HTML/SVG, caps registrations at 2048', async (t) => {
  const htmlBody = Buffer.from('<html><script>alert(1)</script></html>', 'utf8')
  const svgBody = Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>', 'utf8')
  const files = {
    '/home/u/page.html': { data: htmlBody, mime: 'text/html', kind: 'text' },
    '/home/u/icon.svg': { data: svgBody, mime: 'image/svg+xml', kind: 'image' },
  }
  const backend = {
    async stat(_ctx, p) {
      const f = files[p]
      if (!f) throw Object.assign(Error('not_found'), { code: 'not_found' })
      return { path: p, size: f.data.length, mtime: 100, ctime: 100, isRegular: true, mime: f.mime, kind: f.kind }
    },
    async readChunk(_ctx, p, offset, length) {
      const f = files[p]
      const slice = f.data.subarray(offset, offset + length)
      return { data: slice, offset, size: f.data.length, mtime: 100, ctime: 100, eof: offset + slice.length === f.data.length }
    },
  }

  const proxy = new RemoteMediaRangeProxy(backend)
  t.after(() => proxy.close())
  const ctx = { serverID: 'srv-1', serverInstanceID: 'inst-1', workspacePath: '/home/u' }
  const htmlReg = await proxy.register(ctx, 'page.html', 'page.html')
  const svgReg = await proxy.register(ctx, 'icon.svg', 'icon.svg')

  // Reject Origin header with 403
  const badOrigin = await fetch(htmlReg.url, { headers: { Origin: 'https://evil.example' } })
  assert.equal(badOrigin.status, 403)

  // Reject bad Host header (DNS rebinding) with 403 via raw loopback socket
  const badHostStatus = await new Promise((resolve, reject) => {
    const parsed = new URL(htmlReg.url)
    const sock = net.createConnection(Number(parsed.port), '127.0.0.1', () => {
      sock.write(`GET ${parsed.pathname} HTTP/1.1\r\nHost: evil.attacker.example\r\nConnection: close\r\n\r\n`)
    })
    let raw = ''
    sock.setEncoding('utf8')
    sock.on('data', (d) => {
      raw += d
    })
    sock.on('end', () => resolve(Number(raw.split(' ')[1])))
    sock.on('error', reject)
  })
  assert.equal(badHostStatus, 403)

  // HTML and SVG responses are forced to application/octet-stream + attachment + sandbox CSP + CORP
  for (const reg of [htmlReg, svgReg]) {
    const r = await fetch(reg.url)
    assert.equal(r.status, 200)
    assert.equal(r.headers.get('content-type'), 'application/octet-stream')
    assert.equal(r.headers.get('content-disposition'), 'attachment')
    assert.equal(r.headers.get('content-security-policy'), "default-src 'none'; sandbox")
    assert.equal(r.headers.get('cross-origin-resource-policy'), 'same-origin')
  }

  // Cap registrations at 2048
  for (let i = 0; i < 2055; i++) {
    await proxy.register(ctx, 'page.html', `f-${i}.html`)
  }
  assert.equal(proxy.registrations.size, 2048)

  // Verify index.html CSP allows http://127.0.0.1:* in img-src, media-src, connect-src
  const html = fs.readFileSync(path.join(ROOT, 'index.html'), 'utf8')
  assert.match(html, /img-src[^;]*http:\/\/127\.0\.0\.1:\*/)
  assert.match(html, /media-src[^;]*http:\/\/127\.0\.0\.1:\*/)
  assert.match(html, /connect-src[^;]*http:\/\/127\.0\.0\.1:\*/)
})

// ─── 7. agents.cjs: schedule_create(minutes), parseProviderCommands, Scrubbing & Codex Auth ─

test('schedule_create accepts integer minutes, parseProviderCommands emits argHint+hint, scrubToolValue redacts secrets, probeCodexAuth checks auth file without reading secrets', async (t) => {
  const dir = makeTempDir(t, 'wave4-agents-')

  // parseProviderCommands standardized shape
  const cmds = parseProviderCommands(
    [{ name: '/plan', description: 'Make a plan', input: { hint: '<goal>' } }],
    'codex',
  )
  assert.deepEqual(cmds[0], {
    name: 'plan',
    description: 'Make a plan',
    kind: 'command',
    argHint: 'goal',
    hint: 'goal',
    agent: 'codex',
  })

  // scrubToolValue redacts credentials while keeping safe output
  const scrubbed = scrubToolValue('ok line\nAuthorization: Bearer topsecret999\nsk-proj-1234567890abcdef\ndone')
  assert.ok(scrubbed.includes('ok line'))
  assert.ok(scrubbed.includes('done'))
  assert.ok(!scrubbed.includes('topsecret999'))
  assert.ok(!scrubbed.includes('sk-proj-1234567890abcdef'))

  // probeCodexAuth checks auth.json existence without reading contents
  const fakeCodexHome = path.join(dir, 'codex-home')
  fs.mkdirSync(fakeCodexHome)
  const beforeAuth = probeCodexAuth({
    info: { hasKey: false },
    sandbox: false,
    installed: true,
    env: { CODEX_HOME: fakeCodexHome },
  })
  assert.equal(beforeAuth.signedIn, false)
  fs.writeFileSync(path.join(fakeCodexHome, 'auth.json'), '{"token":"never-read"}')
  const afterAuth = probeCodexAuth({
    info: { hasKey: false },
    sandbox: false,
    installed: true,
    env: { CODEX_HOME: fakeCodexHome },
  })
  assert.equal(afterAuth.signedIn, true)
  assert.equal(afterAuth.account.signedIn, true)

  // schedule_create with minutes in sandbox fixture
  const agents = createAgents({ root: dir, sandbox: true })
  t.after(() => agents.dispose())
  const statusRows = await agents.handle('status')
  const codexRow = statusRows.find((r) => r.agent === 'codex')
  assert.equal(codexRow.signedIn, true)
  assert.equal(codexRow.account.signedIn, true)

  const scheduled = []
  const events = []
  const runId = randomUUID()
  const turnPromise = agents.run(
    {
      id: runId,
      chatId: 'c-sched',
      agent: 'codex',
      prompt: 'Remind me in 15 minutes',
      dynamicTools: [
        {
          name: 'schedule_create',
          description: 'Schedule',
          inputSchema: { type: 'object', properties: {} },
        },
      ],
      script: [
        { tool: 'schedule_create', arguments: { prompt: 'Check build', minutes: 15, frequency: 'once' } },
        { text: 'Scheduled!' },
      ],
      onTool: async (name, args) => {
        scheduled.push({ name, args })
        return { ok: true, id: 'job-1' }
      },
    },
    (e) => {
      events.push(e)
      if (e.type === 'question') {
        agents.handle('answer', { id: runId, requestId: e.requestId, accept: true })
      }
    },
  )
  const res = await turnPromise
  assert.equal(res.text, 'Scheduled!')
  assert.equal(scheduled.length, 1)
  assert.equal(scheduled[0].args.minutes, 15)
  const toolStart = events.find((e) => e.type === 'tool' && e.name === 'schedule_create' && e.status === 'running')
  const toolDone = events.find((e) => e.type === 'tool' && e.name === 'schedule_create' && e.status === 'completed')
  assert.ok(toolStart?.args && toolStart.args.includes('Check build'))
  assert.ok(toolDone?.output && toolDone.output.includes('job-1'))
  assert.equal(typeof toolDone.durationMs, 'number')

  // Invalid schedule_create minutes (0 or both minutes and at) must be rejected without invoking onTool
  const badScheduled = []
  const badRes = await agents.run({
    id: randomUUID(),
    chatId: 'c-sched-bad',
    agent: 'codex',
    prompt: 'Invalid schedule',
    dynamicTools: [
      {
        name: 'schedule_create',
        description: 'Schedule',
        inputSchema: { type: 'object', properties: {} },
      },
    ],
    script: [
      { tool: 'schedule_create', arguments: { prompt: 'Bad 0', minutes: 0 }, expectFailure: true },
      { tool: 'schedule_create', arguments: { prompt: 'Bad both', minutes: 10, at: new Date(Date.now() + 60000).toISOString() }, expectFailure: true },
      { text: 'Rejected invalid schedule' },
    ],
    onTool: async (name, args) => {
      badScheduled.push({ name, args })
      return { ok: true }
    },
  })
  assert.equal(badRes.text, 'Rejected invalid schedule')
  assert.equal(badScheduled.length, 0)
})

// ─── 8. Remote PTY via DaemonHttpClient + terminalLog + package.cjs @types/* ─

test('Remote PTY routes through DaemonHttpClient with SSE output & terminalLog', async (t) => {
  const daemon = await startStrictMockDaemon(t)
  const host = { id: randomUUID(), host: 'pty.invalid', user: 'dev', port: 22, cwd: '~' }
  const map = new Map()
  const store = {
    prefs: () => ({ hosts: [host] }),
    get: (k, f) => (map.has(k) ? structuredClone(map.get(k)) : f),
    put: (k, v) => map.set(k, structuredClone(v)),
    chat: (id) => ({ id, work: true, host, agent: 'codex', access: 'read' }),
  }
  const events = []
  const rt = createRemoteRuntime({
    store,
    sandbox: false,
    emit: (_topic, e) => events.push(e),
    daemonFactory: async () => ({
      client: daemon.client,
      hostId: daemon.state.hostId,
      serverInstanceId: daemon.state.serverInstanceId,
      version: '1.03',
      capabilities: daemon.state.capabilities,
      closed: false,
    }),
  })
  t.after(() => rt.dispose())

  await rt.openDaemonTunnel(host)
  const started = await rt.handle('terminalStart', {
    id: 'pty-1',
    chatId: 'chat-pty',
    host,
    cols: 100,
    rows: 30,
    access: 'read',
  })
  assert.equal(started.persistent, true)
  await rt.handle('terminalInput', { id: 'pty-1', data: 'echo wave4\r' })

  for (let i = 0; i < 60 && !events.some((e) => e.id === 'pty-1' && e.data?.includes('echo wave4')); i++) {
    await new Promise((r) => setTimeout(r, 25))
  }
  assert.ok(events.some((e) => e.id === 'pty-1' && e.data?.includes('echo wave4')))
  const log = await rt.handle('terminalLog', { id: 'pty-1' })
  assert.match(log.log, /remote-pty-ready/)
  assert.match(log.log, /echo wave4/)
  await rt.handle('terminalEnd', { id: 'pty-1', confirmed: true })
})

test('package.cjs excludes all transitive @types/* packages from notices.txt', () => {
  const pkgMeta = require(path.join(ROOT, 'package.json'))
  const lockPackages = require(path.join(ROOT, 'package-lock.json')).packages
  const collected = pkgTools.collectProductionNoticePackages(pkgMeta, lockPackages, [])
  const typesLeaks = collected.filter((p) => /(?:^|\/)@types\//.test(p))
  assert.deepEqual(typesLeaks, [], `Found leaked @types/* packages: ${typesLeaks.join(', ')}`)
  const notices = pkgTools.buildNotices(pkgMeta, lockPackages, [], ROOT)
  assert.equal(/^node_modules\/(?:.*\/node_modules\/)?@types\//m.test(notices), false)
})

test('UI & main.cjs wiring invariants: Settings agentsSheet sibling modal, TeamBoards effectiveActor & sync, Terminal canInputRef, DesktopUI access clamp', () => {
  const settingsSrc = fs.readFileSync(path.join(ROOT, 'src', 'Settings.tsx'), 'utf8')
  assert.match(settingsSrc, /agents\.remoteTest/)
  assert.match(settingsSrc, /agents\.remoteForget/)
  assert.equal(/const REMOTE_AGENTS\s*=\s*\[[\s\S]*?'dsh'/.test(settingsSrc), false, 'dsh must not be in REMOTE_AGENTS')
  assert.match(settingsSrc, /proxyJump/)
  // agentsSheet modal must be rendered as sibling AFTER main Settings modal closes
  const closeMainIdx = settingsSrc.indexOf('</Modal>\n      {agentsSheet && (')
  assert.ok(closeMainIdx > 0, 'agentsSheet Modal must be sibling after main Settings Modal')

  const teamBoardsSrc = fs.readFileSync(path.join(ROOT, 'src', 'TeamBoards.tsx'), 'utf8')
  assert.match(teamBoardsSrc, /const effectiveActor = actor \|\| 'local'/)
  assert.match(teamBoardsSrc, /setSyncedDocs/)

  const terminalSrc = fs.readFileSync(path.join(ROOT, 'src', 'Terminal.tsx'), 'utf8')
  assert.match(terminalSrc, /canInputRef\.current/)
  assert.match(terminalSrc, /await call\('agents\.remoteTest'/)

  const desktopUiSrc = fs.readFileSync(path.join(ROOT, 'src', 'DesktopUI.tsx'), 'utf8')
  assert.match(desktopUiSrc, /rawAccess === 'workspace' && !\['codex', 'dsh'\]\.includes\(client\)/)
  assert.match(desktopUiSrc, /open\?\.\(created\)/)

  const mainSrc = fs.readFileSync(path.join(ROOT, 'desktop', 'main.cjs'), 'utf8')
  assert.match(mainSrc, /getPeerCoordinator:\s*\(\)\s*=>\s*peerCoordinator/)
  assert.match(mainSrc, /migrateHostProfiles/)
  assert.match(mainSrc, /if \(state === 'unknown'\) return false/)
  assert.match(mainSrc, /homeScope:\s*\(\)\s*=>\s*store\.prefs\(\)\.homeScope/)
  assert.match(mainSrc, /onNotificationsChange/)
  assert.match(mainSrc, /warmUpIfIdle/)
})
