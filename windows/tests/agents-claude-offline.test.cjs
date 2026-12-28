'use strict'
// Explicit opt-in only. No credentials, user profiles, or external endpoints.
// The child gets a fresh home and a synthetic API key for a loopback provider.
const path = require('node:path')
const os = require('node:os')
const fs = require('node:fs')
const { spawn } = require('node:child_process')
const http = require('node:http')
const { once } = require('node:events')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const key = 'jarvis-local-fixture-only'
const prefix = 'JARVIS_OFFLINE_'
async function runChild() {
  const { createAgents } = require('../desktop/agents.cjs')
  const root = process.cwd()
  const vault = new Map()
  const a = createAgents({ root, getSecret: (k) => vault.get(k), setSecret: (k, v) => vault.set(k, v) })
  const report = []
  const abort = setTimeout(() => a.dispose(), 90000)
  try {
    await a.handle('configure', {
      agent: 'claude',
      path: path.join(root, process.platform === 'win32' ? 'claude.exe' : 'claude'),
      apiKey: key,
      baseURL: process.env.JARVIS_TEST_SERVER,
      model: 'claude-sonnet-4-6',
    })
    let sessionId
    for (const mode of ['message', 'resume', 'question', 'mcp']) {
      const id = randomUUID(),
        events = [],
        calls = []
      const timer = setTimeout(() => a.cancel(id), 22000)
      const opts = {
        agent: 'claude',
        access: 'read',
        chatId: 'qa-' + (mode === 'resume' ? 'message' : mode),
        id,
        ...(mode === 'resume' ? { sessionId } : {}),
        prompt: prefix + mode,
        dynamicTools:
          mode === 'mcp'
            ? [
                {
                  name: 'lookup',
                  description: 'Read a synthetic item',
                  inputSchema: {
                    type: 'object',
                    properties: { id: { type: 'string' } },
                    required: ['id'],
                    additionalProperties: false,
                  },
                },
              ]
            : [],
        onTool: (name, args) => {
          calls.push([name, args])
          return { text: 'SYNTHETIC_RECEIPT' }
        },
      }
      try {
        const reply = await a.run(opts, (e) => {
          events.push(e)
          if (e.type === 'question') {
            const answers = Object.fromEntries(e.questions.map((q) => [q.id, 'Next']))
            a.handle('answer', { id, requestId: e.requestId, answers, accept: true }).catch(() =>
              a.cancel(id),
            )
          }
        })
        const result = {
          mode,
          correct: reply.text === 'SYNTHETIC_SUCCESS',
          session: !!reply.sessionId,
          resumed: mode === 'resume' && sessionId === reply.sessionId,
          events: events.map((v) => v.type),
          streamed:
            events
              .filter((v) => v.type === 'delta')
              .map((v) => v.text)
              .join('') === 'SYNTHETIC_SUCCESS',
          toolEvents: events
            .filter((v) => v.type === 'tool')
            .map((v) => ({ id: v.id, name: v.name, status: v.status })),
          called: calls.length === 1 && calls[0][0] === 'lookup' && calls[0][1].id === 'test',
        }
        if (mode === 'message') sessionId = reply.sessionId
        report.push(result)
      } catch (e) {
        report.push({ mode, error: String(e.message).slice(0, 180), events: events.map((v) => v.type) })
      } finally {
        clearTimeout(timer)
      }
    }
  } finally {
    clearTimeout(abort)
    a.dispose()
  }
  process.stdout.write(JSON.stringify(report) + '\n')
}
function serve(requests, problems) {
  return http.createServer((req, res) => {
    const address = new URL(req.url, 'http://127.0.0.1').pathname
    if (req.method !== 'POST' || !address.startsWith('/v1/messages')) {
      res.writeHead(404)
      res.end('{}')
      return
    }
    if (req.headers['x-api-key'] !== key) {
      problems.push('Incorrect fixture key')
      res.writeHead(401)
      res.end('{}')
      return
    }
    if (address.endsWith('/count_tokens')) {
      res.setHeader('Content-Type', 'application/json')
      res.end(JSON.stringify({ input_tokens: 11 }))
      return
    }
    const chunks = []
    req.on('data', (part) => chunks.push(part))
    req.on('end', () => {
      let p
      try {
        p = JSON.parse(Buffer.concat(chunks))
      } catch {
        problems.push('Malformed request')
        res.writeHead(400)
        res.end('{}')
        return
      }
      const input = JSON.stringify(p.messages || [])
      const mode = [...input.matchAll(/JARVIS_OFFLINE_(message|resume|question|mcp)/g)].at(-1)?.[1]
      const names = (p.tools || []).map((v) => v.name)
      const tool = mode === 'question' ? 'AskUserQuestion' : mode === 'mcp' ? 'mcp__jarvis__lookup' : ''
      const active =
        mode && requests.filter((r) => r.mode === mode).length === 0 && !!tool && names.includes(tool)
      if (mode)
        requests.push({
          mode,
          asked: active,
          ack: input.includes('Next') && input.includes('tool_result'),
          receipt: input.includes('SYNTHETIC_RECEIPT'),
          hasPrior: input.includes('JARVIS_OFFLINE_message'),
          stream: p.stream === true,
          available: !tool || names.includes(tool),
        })
      const answer = 'SYNTHETIC_SUCCESS',
        usage = { input_tokens: 12, output_tokens: 3 }
      const question = {
        header: 'Next step',
        question: 'Select a response',
        multiSelect: false,
        options: [
          { label: 'Next', description: 'Continue the test' },
          { label: 'Stop', description: 'Stop the test' },
        ],
      }
      const content = active
        ? {
            type: 'tool_use',
            id: 'toolu_qa',
            name: tool,
            input: mode === 'mcp' ? { id: 'test' } : { questions: [question] },
          }
        : { type: 'text', text: answer }
      const message = {
        id: 'msg_' + randomUUID().replaceAll('-', ''),
        model: p.model,
        role: 'assistant',
        type: 'message',
        content: [content],
        stop_reason: active ? 'tool_use' : 'end_turn',
        stop_sequence: null,
        usage,
      }
      if (!p.stream) {
        res.setHeader('Content-Type', 'application/json')
        res.end(JSON.stringify(message))
        return
      }
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' })
      const send = (type, fields) =>
        res.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...fields }) + '\n\n')
      send('message_start', {
        message: {
          ...message,
          content: [],
          stop_reason: null,
          usage: { input_tokens: 12, output_tokens: 0 },
        },
      })
      send('content_block_start', {
        index: 0,
        content_block: active ? { ...content, input: {} } : { type: 'text', text: '' },
      })
      if (active)
        send('content_block_delta', {
          index: 0,
          delta: { type: 'input_json_delta', partial_json: JSON.stringify(content.input) },
        })
      else
        for (const text of ['SYNTHETIC_', 'SUCCESS'])
          send('content_block_delta', { index: 0, delta: { type: 'text_delta', text } })
      send('content_block_stop', { index: 0 })
      send('message_delta', { delta: { stop_reason: message.stop_reason, stop_sequence: null }, usage })
      send('message_stop', {})
      res.end()
    })
  })
}
if (process.argv[2] === '--synthetic-only') {
  runChild().catch(() => {
    process.stderr.write('Claude fixture setup failed\n')
    process.exitCode = 1
  })
} else if (process.env.JARVIS_OFFLINE_CLAUDE) {
  const { test } = require('node:test')
  test('Real Claude Code against a local-only synthetic Messages API', { timeout: 130000 }, async (t) => {
    const source = process.env.JARVIS_OFFLINE_CLAUDE
    assert.ok(
      path.isAbsolute(source) && fs.statSync(source).isFile(),
      'Provide an absolute path to a native Claude binary',
    )
    assert.ok(['win32', 'darwin'].includes(process.platform))
    const root = fs.mkdtempSync(
      path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-claude-offline-'),
    )
    t.after(() => fs.promises.rm(root, { recursive: true, force: true, maxRetries: 15, retryDelay: 120 }))
    const requests = [],
      problems = [],
      server = serve(requests, problems)
    server.listen(0, '127.0.0.1')
    await once(server, 'listening')
    t.after(() => {
      server.closeAllConnections()
      server.close()
    })
    const config = path.join(root, 'claude-profile'),
      bin = path.join(root, process.platform === 'win32' ? 'claude.exe' : 'claude')
    for (const dir of ['tests', 'desktop', 'claude-profile']) fs.mkdirSync(path.join(root, dir))
    fs.copyFileSync(source, bin, fs.constants.COPYFILE_FICLONE)
    const testScript = path.join(root, 'tests', 'agents-claude-offline.test.cjs')
    fs.copyFileSync(__filename, testScript)
    for (const file of fs.readdirSync(path.resolve(__dirname, '../desktop'))) {
      if (/^(agents(?:-[a-z]+)?|desktop-channel|terminal)\.cjs$/.test(file))
        fs.copyFileSync(path.resolve(__dirname, '../desktop', file), path.join(root, 'desktop', file))
    }
    const disable = {
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
      DISABLE_AUTOUPDATER: '1',
      DISABLE_TELEMETRY: '1',
      DISABLE_ERROR_REPORTING: '1',
      CLAUDE_CODE_DISABLE_BACKGROUND_TASKS: '1',
      CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL: '1',
    }
    // Only this throwaway profile is configured. Never copy any host dotfile.
    fs.writeFileSync(path.join(config, 'settings.json'), JSON.stringify({ env: disable }))
    const env = {
      HOME: root,
      USERPROFILE: root,
      APPDATA: root,
      LOCALAPPDATA: root,
      TMP: root,
      TEMP: root,
      TMPDIR: root,
      CLAUDE_CONFIG_DIR: config,
      ELECTRON_RUN_AS_NODE: '1',
      JARVIS_TEST_SERVER: 'http://127.0.0.1:' + server.address().port,
      ...disable,
      HTTP_PROXY: 'http://127.0.0.1:1',
      HTTPS_PROXY: 'http://127.0.0.1:1',
      ALL_PROXY: 'http://127.0.0.1:1',
      NO_PROXY: '127.0.0.1,localhost',
    }
    let command = process.execPath,
      args = [testScript, '--synthetic-only']
    if (process.platform === 'darwin') {
      env.PATH = '/usr/bin:/bin'
      fs.chmodSync(bin, 0o700)
      assert.ok(
        !fs.realpathSync(root).startsWith(os.homedir() + '/'),
        'Use a non-home temporary test directory',
      )
      const policy =
        '(version 1)(allow default)(deny network*)(allow network-outbound (remote ip "localhost:*"))' +
        '(allow network-bind network-inbound (local ip "localhost:*"))(deny file-read* file-write* (subpath ' +
        JSON.stringify(os.homedir()) +
        '))' +
        '(deny process-exec (literal "/usr/bin/security"))(deny mach-lookup (global-name "com.apple.securityd") (global-name "com.apple.secd") (global-name "com.apple.trustd"))'
      args = ['-p', policy, command, ...args]
      command = '/usr/bin/sandbox-exec'
    } else {
      assert.ok(process.env.JARVIS_TEST_ROOT, 'Use an explicit disposable Windows test root')
      for (const [k, v] of Object.entries(process.env))
        if (/^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE)$/i.test(k)) env[k] = v
      const sys = process.env.SystemRoot || 'C:\\Windows'
      env.PATH = [
        sys,
        path.join(sys, 'System32'),
        path.join(sys, 'System32', 'WindowsPowerShell', 'v1.0'),
      ].join(';')
      env.HOMEDRIVE = path.parse(root).root.slice(0, 2)
      env.HOMEPATH = root.slice(2)
    }
    const child = spawn(command, args, {
      cwd: root,
      env,
      stdio: ['ignore', 'pipe', 'pipe'],
      windowsHide: true,
      timeout: 105000,
    })
    t.after(() => child.kill())
    let output = '',
      stderr = ''
    child.stdout.on('data', (buf) => (output += buf.toString()))
    child.stderr.on('data', (buf) => (stderr += buf.toString()))
    const [exitCode] = await once(child, 'close')
    assert.equal(exitCode, 0, 'Offline client runner failed ' + stderr.slice(0, 180))
    const report = JSON.parse(output.trim().split('\n').at(-1))
    t.diagnostic(JSON.stringify({ report, requests, problems }))
    assert.equal(report.length, 4)
    assert.equal(problems.length, 0)
    for (const r of report) {
      assert.ok(
        !r.error && r.correct && r.session && r.streamed,
        r.mode + ' did not deliver exactly one streamed synthetic reply',
      )
      assert.ok(requests.some((x) => x.mode === r.mode && x.stream))
      if (r.mode === 'resume') assert.ok(r.resumed && requests.some((x) => x.mode === 'resume' && x.hasPrior))
      if (r.mode === 'question')
        assert.ok(r.events.includes('question') && requests.some((x) => x.mode === 'question' && x.ack))
      if (r.mode === 'mcp') {
        assert.ok(r.called && requests.some((x) => x.mode === 'mcp' && x.receipt))
        assert.deepEqual(
          r.toolEvents.map((e) => e.name),
          ['lookup', 'lookup'],
        )
        assert.deepEqual(
          r.toolEvents.map((e) => e.status),
          ['running', 'completed'],
        )
        assert.equal(r.toolEvents[0].id, r.toolEvents[1].id)
      }
    }
  })
}
