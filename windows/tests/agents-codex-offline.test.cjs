'use strict'
// Optional CLI conformance trial. An explicit native binary and empty profile
// are mandatory; no user account, network provider, or active session is used.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { once } = require('node:events')
const http = require('node:http')
const os = require('node:os')
const fs = require('node:fs')
const path = require('node:path')
const crypto = require('node:crypto')
const { createAgents } = require('../desktop/agents.cjs')
const bin = process.env.JARVIS_OFFLINE_CODEX
if (bin) {
  for (const mode of [
    'isolated exec + one-time MCP',
    'app-server + dynamic tool',
    'goal',
    'goal resume',
    'question',
    'resume',
    'home',
  ])
    test('Real Codex CLI ' + mode + ' with a loopback Responses service', { timeout: 60000 }, async (t) => {
      const isolate = mode.startsWith('isolated')
      const goalMode = mode.startsWith('goal'),
        resumeGoal = mode === 'goal resume'
      const target = goalMode ? 'update_goal' : mode === 'question' ? 'request_user_input' : 'lookup'
      const inputs = goalMode
        ? { status: 'complete' }
        : mode === 'question'
          ? {
              questions: [
                {
                  header: 'Next',
                  id: 'choice',
                  question: 'Select item',
                  options: [
                    { label: 'A', description: 'First' },
                    { label: 'B', description: 'Second' },
                  ],
                },
              ],
            }
          : { id: 'x' }
      assert.ok(path.isAbsolute(bin), 'Supply absolute path to codex binary')
      const profile = fs.mkdtempSync(
        path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-protocol-'),
      )
      t.after(async () =>
        fs.promises.rm(profile, { recursive: true, force: true, maxRetries: 12, retryDelay: 100 }),
      )
      const old = { ...process.env }
      t.after(() => {
        for (const name of Object.keys(process.env)) if (!Object.hasOwn(old, name)) delete process.env[name]
        Object.assign(process.env, old)
      })
      for (const name of Object.keys(process.env))
        if (
          !/^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE|LANG|LC_ALL|TZ|PATH|ProgramFiles)$/i.test(
            name,
          )
        )
          delete process.env[name]
      Object.assign(process.env, {
        HOME: profile,
        USERPROFILE: profile,
        TEMP: profile,
        TMP: profile,
        TMPDIR: profile,
        CODEX_HOME: profile,
        APPDATA: profile,
        LOCALAPPDATA: profile,
        HTTP_PROXY: 'http://127.0.0.1:1',
        HTTPS_PROXY: 'http://127.0.0.1:1',
        NO_PROXY: '127.0.0.1',
      })
      if (mode === 'home' || isolate) {
        // A required, deliberately absent synthetic MCP must stay outside these
        // scopes. Loading it would prevent the first model request entirely.
        fs.writeFileSync(
          path.join(profile, 'config.toml'),
          '[mcp_servers.external_test]\nrequired=true\ncommand=' +
            JSON.stringify(path.join(profile, 'not-installed.exe')) +
            '\n',
        )
      }
      const requests = [],
        calls = [],
        samples = []
      const server = http.createServer((req, res) => {
        if (req.method !== 'POST' || !req.url.endsWith('/responses')) {
          res.writeHead(404)
          res.end()
          return
        }
        let body = ''
        req.setEncoding('utf8')
        req.on('data', (s) => (body += s))
        req.on('end', async () => {
          let payload
          try {
            payload = JSON.parse(body)
          } catch {
            res.writeHead(400)
            res.end()
            return
          }
          const id = 'resp_' + crypto.randomUUID().replaceAll('-', '')
          const tools =
            payload.tools?.flatMap((v) => v.tools?.map((t) => v.name + '.' + t.name) || [v.name || v.type]) ||
            []
          requests.push({
            tools,
            gotResponse: body.includes('SYNTHETIC_RECEIPT'),
            hasKey: req.headers.authorization === 'Bearer test-local-key',
          })

          const tool = tools.find((n) => n?.endsWith(target))
          if (resumeGoal && requests.length === 1)
            await agents.handle('goal', { id: 'trial', status: 'paused' })
          if (requests.length > 5) {
            res.writeHead(400)
            res.end()
            return
          }
          res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' })
          const send = (type, data) =>
            res.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...data }) + '\n\n')
          const response = {
            id,
            object: 'response',
            created_at: Math.floor(Date.now() / 1000),
            model: 'gpt-5',
            status: 'in_progress',
            output: [],
          }
          send('response.created', { response })
          const use =
            !!tool &&
            (requests.length === (resumeGoal ? 2 : 1) || (mode === 'resume' && requests.length === 3))
          const text = 'OFFLINE_FINISHED'
          const item = use
            ? {
                id: 'fc_test',
                type: 'function_call',
                call_id: 'call_test',
                name: target,
                ...(tool.includes('.') ? { namespace: tool.split('.')[0] } : {}),
                arguments: JSON.stringify(inputs),
                status: 'completed',
              }
            : {
                id: 'msg_done',
                type: 'message',
                role: 'assistant',
                status: 'completed',
                phase: 'final_answer',
                content: [{ type: 'output_text', text, annotations: [] }],
              }
          send('response.output_item.added', {
            output_index: 0,
            item: use
              ? { ...item, status: 'in_progress', arguments: '' }
              : { ...item, status: 'in_progress', content: [] },
          })
          if (use)
            send('response.function_call_arguments.delta', {
              item_id: item.id,
              delta: item.arguments,
              output_index: 0,
            })
          else
            send('response.output_text.delta', {
              item_id: item.id,
              output_index: 0,
              content_index: 0,
              delta: text,
            })
          send('response.output_item.done', { output_index: 0, item })
          send('response.completed', { response: { ...response, status: 'completed', output: [item] } })
          res.end()
        })
      })
      server.listen(0, '127.0.0.1')
      await once(server, 'listening')
      t.after(() => {
        server.closeAllConnections()
        server.close()
      })
      const vault = new Map()
      const agents = createAgents({
        root: profile,
        getSecret: (k) => vault.get(k),
        setSecret: (k, v) => vault.set(k, v),
      })
      t.after(() => agents.dispose())
      await agents.handle('configure', {
        agent: 'codex',
        path: bin,
        model: 'gpt-5',
        apiKey: 'test-local-key',
        baseURL: 'http://127.0.0.1:' + server.address().port + '/v1',
      })
      const deadline = setTimeout(() => agents.cancel('trial'), 12000)
      try {
        const options = {
          agent: 'codex',
          work: mode !== 'home',
          isolate,
          id: 'trial',
          access: 'read',
          goal: goalMode ? 'Confirm local results' : undefined,
          prompt: 'Test synthetic data only.',
          dynamicTools: [
            {
              name: 'lookup',
              description: 'Test function',
              inputSchema: {
                type: 'object',
                properties: { id: { type: 'string' } },
                required: ['id'],
                additionalProperties: false,
              },
            },
          ],
          onTool: (name, args) => {
            calls.push([name, args])
            return { text: 'SYNTHETIC_RECEIPT' }
          },
        }
        let reply = await agents.run(options, (e) => {
          samples.push(e)
          if (e.type === 'question')
            agents.handle('answer', { id: 'trial', requestId: e.requestId, answers: { choice: 'A' } })
        })
        assert.equal(reply.text, 'OFFLINE_FINISHED')
        if (resumeGoal) {
          assert.equal(reply.goalStatus, 'paused')
          assert.equal(requests.length, 1)
          const native = reply.sessionId
          reply = await agents.run({ ...options, sessionId: native, goalAction: 'resume' })
          assert.equal(reply.sessionId, native)
          assert.equal(reply.text, 'OFFLINE_FINISHED')
        }
        assert.equal(requests.length, resumeGoal ? 3 : 2)
        if (goalMode) {
          assert.equal(reply.goalStatus, 'complete')
          const cleared = await agents.run({ ...options, sessionId: reply.sessionId, goalAction: 'clear' })
          assert.equal(cleared.goalStatus, 'cleared')
          assert.equal(cleared.sessionId, reply.sessionId)
          assert.equal(
            requests.length,
            resumeGoal ? 3 : 2,
            'Clearing an idle goal must not start a model turn',
          )
        } else if (mode === 'question') assert.ok(samples.some((e) => e.type === 'question'))
        else {
          assert.deepEqual(calls, [['lookup', { id: 'x' }]])
          assert.ok(requests[1].gotResponse)
        }
        if (mode === 'resume') {
          const next = await agents.run(
            { ...options, sessionId: reply.sessionId, prompt: 'Next turn.' },
            (e) => samples.push(e),
          )
          assert.equal(next.sessionId, reply.sessionId)
          assert.equal(next.text, 'OFFLINE_FINISHED')
          assert.equal(requests.length, 4)
          assert.equal(calls.length, 2)
        }
        assert.ok(requests.every((r) => r.hasKey))
        if (isolate)
          assert.ok(
            requests.every((r) =>
              r.tools.every((n) =>
                [
                  'request_user_input',
                  'list_mcp_resources',
                  'list_mcp_resource_templates',
                  'read_mcp_resource',
                  'mcp__jarvis.lookup',
                ].includes(n),
              ),
            ),
          )
      } finally {
        clearTimeout(deadline)
        t.diagnostic(
          JSON.stringify({
            requests: requests.length,
            firstTools: requests[0]?.tools,
            calls: calls.length,
            events: samples.map((v) => v.type),
          }),
        )
      }
    })
}
