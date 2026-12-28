'use strict'
// Opt-in integration. The only provider is a synthetic HTTP loopback server.
// A real Codex process drives Jarvis' production SQLite and board_post handler.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const http = require('node:http')
const { randomUUID } = require('node:crypto')
const { once } = require('node:events')
const { setTimeout: delay } = require('node:timers/promises')
const { createAgents } = require('../desktop/agents.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { failure } = require('../desktop/life-store.cjs')
const bin = process.env.JARVIS_OFFLINE_CODEX
function profile(t, cleanup) {
  assert.ok(path.isAbsolute(bin))
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'recovery-loopback-'))
  const env = { ...process.env }
  t.after(async () => {
    for (const k of Object.keys(process.env)) if (!Object.hasOwn(env, k)) delete process.env[k]
    Object.assign(process.env, env)
    cleanup()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 15, retryDelay: 120 })
  })
  for (const key of Object.keys(process.env))
    if (
      !/^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE|LANG|LC_ALL|TZ|PATH|ProgramFiles)$/i.test(
        key,
      )
    )
      delete process.env[key]
  Object.assign(process.env, {
    HOME: root,
    USERPROFILE: root,
    APPDATA: root,
    LOCALAPPDATA: root,
    TEMP: root,
    TMP: root,
    TMPDIR: root,
    CODEX_HOME: root,
    HTTP_PROXY: 'http://127.0.0.1:1',
    HTTPS_PROXY: 'http://127.0.0.1:1',
    NO_PROXY: '127.0.0.1',
  })
  return root
}
function limited(res, exhausted) {
  const error = exhausted
    ? {
        type: 'usage_limit_reached',
        code: 'insufficient_quota',
        message: 'Usage limit reached. PRIVATE_SENTINEL',
        resets_at: Math.floor(Date.now() / 1000) + 3600,
      }
    : {
        type: 'rate_limit_exceeded',
        code: 'rate_limit_exceeded',
        message: 'Too many requests. PRIVATE_SENTINEL',
      }
  res.writeHead(429, { 'Content-Type': 'application/json', 'Retry-After': '1' })
  res.end(JSON.stringify({ error }))
}
async function respond(res, kind) {
  res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' })
  const send = (type, p) => res.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...p }) + '\n\n')
  const response = {
    id: 'resp_' + randomUUID().replaceAll('-', ''),
    object: 'response',
    created_at: Math.floor(Date.now() / 1000),
    model: 'gpt-5',
    status: 'in_progress',
    output: [],
  }
  send('response.created', { response })
  const write = ['write', 'new_call_id'].includes(kind),
    text = kind === 'drop' ? 'FRAGMENT' : 'COMPLETED'
  const item = write
    ? {
        id: 'fc_1',
        type: 'function_call',
        call_id: kind === 'new_call_id' ? 'call_generated_after_retry' : 'call_replayed',
        name: 'board_post',
        arguments: JSON.stringify({ text: 'single update' }),
        status: 'completed',
      }
    : {
        id: 'msg_' + randomUUID().replaceAll('-', ''),
        type: 'message',
        role: 'assistant',
        phase: 'final_answer',
        status: 'completed',
        content: [{ type: 'output_text', text, annotations: [] }],
      }
  send('response.output_item.added', {
    output_index: 0,
    item: { ...item, status: 'in_progress', ...(write ? { arguments: '' } : { content: [] }) },
  })
  if (write)
    send('response.function_call_arguments.delta', {
      item_id: item.id,
      delta: item.arguments,
      output_index: 0,
    })
  else
    send('response.output_text.delta', { item_id: item.id, output_index: 0, content_index: 0, delta: text })
  if (kind === 'drop') {
    await delay(50)
    res.destroy()
    return
  }
  if (kind === 'slow') await delay(450)
  send('response.output_item.done', { output_index: 0, item })
  send('response.completed', { response: { ...response, status: 'completed', output: [item] } })
  res.end()
}
if (bin)
  for (const mode of [
    'quota',
    'isolated quota',
    'rate',
    'drop',
    'drop plus repeated write',
    'slow',
    'timer search',
  ])
    test('Codex CLI network recovery · ' + mode, { timeout: 35000 }, async (t) => {
      let cleanup = () => {}
      const root = profile(t, () => cleanup())
      const requests = [],
        traces = []
      let resume = false,
        replayed = false,
        injected = false
      const server = http.createServer((req, res) => {
        if (
          req.method !== 'POST' ||
          !req.url.endsWith('/responses') ||
          req.headers.authorization !== 'Bearer synthetic-loopback'
        ) {
          res.writeHead(400)
          res.end()
          return
        }
        let body = ''
        req.setEncoding('utf8')
        req.on('data', (part) => (body += part))
        req.on('end', () => {
          requests.push({ resume, receipt: body.includes('saved') })
          if (requests.length > 15) {
            res.writeHead(400)
            return res.end()
          }
          if (mode === 'isolated quota') return limited(res, true)
          if (mode === 'timer search') {
            const payload = JSON.parse(body)
            requests.at(-1).tools = payload.tools.map((t) => t.name || t.type)
            requests.at(-1).hasTodo = body.includes('SYNTHETIC_TODO')
            return respond(res, 'done')
          }
          if (requests.length === 1) return respond(res, 'write')
          if (!resume && (mode === 'quota' || !injected)) {
            injected = true
            if (mode === 'quota' || mode === 'rate') return limited(res, mode === 'quota')
            return respond(res, mode === 'drop plus repeated write' ? 'drop' : mode)
          }
          if (mode === 'drop plus repeated write' && requests.length === 3) return respond(res, 'new_call_id')
          if (resume && !replayed) {
            replayed = true
            return respond(res, 'write')
          }
          return respond(res, 'done')
        })
      })
      server.listen(0, '127.0.0.1')
      await once(server, 'listening')
      const vault = new Map()
      const store = createStore(root)
      const agents = createAgents({
        root,
        store,
        getSecret: (k) => vault.get(k),
        setSecret: (k, v) => vault.set(k, v),
      })
      const chats = createChats({
        root,
        store,
        agents,
        connectors: {},
        life: {},
        notify() {},
        emit(topic, v) {
          if (topic === 'turn') traces.push(...v.progress.map((e) => e.type))
        },
      })
      const deadline = setTimeout(() => agents.dispose(), 25000)
      cleanup = () => {
        clearTimeout(deadline)
        server.closeAllConnections()
        server.close()
        agents.dispose()
        store.close()
      }
      await agents.handle('configure', {
        agent: 'codex',
        path: bin,
        model: 'gpt-5',
        apiKey: 'synthetic-loopback',
        baseURL: 'http://127.0.0.1:' + server.address().port + '/v1',
      })
      if (mode === 'isolated quota') {
        await assert.rejects(
          agents.run({ agent: 'codex', prompt: 'fixture only', id: randomUUID(), isolate: true }),
          (e) => {
            assert.equal(failure(e), 'quota_exhausted')
            assert.doesNotMatch(e.message, /PRIVATE_SENTINEL/)
            return true
          },
        )
        assert.ok(requests.length)
        return
      }
      if (mode === 'timer search') {
        const life = createLife({ root, agents, autoTick: false, dispatch: (p) => chats.dispatch(p) })
        try {
          await life.handle('todo.save', { text: 'SYNTHETIC_TODO' })
          for (const settings of [{}, { web: true }, { web: true, todos: true }]) {
            const job = await life.handle('schedule.save', {
              prompt: 'fixture only',
              minutes: 2,
              ...settings,
            })
            const result = await life.handle('schedule.run', { id: job.id })
            assert.equal(result.result, 'COMPLETED')
          }
          t.diagnostic(JSON.stringify(requests))
          assert.deepEqual(
            requests.map((r) => r.tools.includes('web_search')),
            [false, true, false],
          )
          assert.deepEqual(
            requests.map((r) => r.hasTodo),
            [false, false, true],
          )
          assert.ok(
            requests.every((r) =>
              r.tools.every((name) => ['web_search', 'request_user_input'].includes(name)),
            ),
          )
        } finally {
          life.dispose()
        }
        return
      }
      const board = chats.board({ title: 'Fixture board' })
      const chatId = chats.create({ agent: 'codex', work: true, scope: 'none', board: board.id }).id
      const posts = () => store.get('boards', [])[0].posts.map((p) => p.text)
      let result, err
      try {
        result = await chats.dispatch({ chatId, prompt: 'fixture only' })
      } catch (e) {
        err = e
      }
      const original = store.chat(chatId).sessionId
      t.diagnostic(
        JSON.stringify({
          mode,
          http: requests.length,
          code: err && failure(err),
          events: [...new Set(traces)],
          writes: posts().length,
        }),
      )
      assert.ok(original)
      assert.ok(injected)
      assert.ok(requests[1].receipt)
      assert.deepEqual(posts(), ['single update'])
      assert.doesNotMatch(JSON.stringify(store.history(chatId)), /PRIVATE_SENTINEL/)
      if (mode === 'quota') {
        assert.equal(failure(err), 'quota_exhausted')
        assert.equal(requests.length, 2)
        assert.ok(store.history(chatId).at(-1).error)
      } else {
        assert.ifError(err)
        assert.equal(result.text, 'COMPLETED')
        assert.equal(requests.length, mode === 'slow' ? 2 : mode === 'drop plus repeated write' ? 4 : 3)
        if (mode !== 'slow') assert.ok(traces.includes('retry'))
      }
      // A user explicitly continues the original thread. Re-deliver the already
      // committed call id to check that a new CLI process cannot duplicate it.
      resume = true
      const follow = await chats.dispatch({ chatId, prompt: 'inspect the original receipt' })
      assert.ok(replayed)
      assert.equal(follow.text, 'COMPLETED')
      assert.equal(store.chat(chatId).sessionId, original)
      assert.deepEqual(posts(), ['single update'])
      assert.equal(store.history(chatId).length, 4)
      assert.equal(chats.running.size, 0)
    })
