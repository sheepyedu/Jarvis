'use strict'
const assert = require('node:assert/strict')
const { spawn } = require('node:child_process')
const { once } = require('node:events')
const fs = require('node:fs'),
  path = require('node:path')
const http = require('node:http')
const { randomUUID } = require('node:crypto')
const { createInterface } = require('node:readline')
const bin = process.env.JARVIS_OFFLINE_CODEX
const delay = (ms) => new Promise((r) => setTimeout(r, ms))
const observe = async (fn) => {
  for (let i = 0; i < 150; i++) {
    const v = await fn()
    if (v) return v
    await delay(60)
  }
  throw Error('fixture did not settle')
}
function loopback(calls) {
  return http.createServer((req, res) => {
    if (!req.url.endsWith('/responses') || req.method !== 'POST') {
      res.writeHead(404)
      return res.end()
    }
    let data = ''
    req.setEncoding('utf8')
    req.on('data', (v) => (data += v))
    req.on('end', () => {
      const text = 'NATIVE_REPLY_' + (calls.length + 1)
      calls.push({
        first: data.includes('NATIVE_INPUT_1'),
        second: data.includes('NATIVE_INPUT_2'),
        previous: data.includes('NATIVE_REPLY_1'),
        leak: data.includes('INTERNAL_ONLY'),
      })
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' })
      const write = (type, x) =>
        res.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...x }) + '\n\n')
      const response = {
        id: 'resp_' + randomUUID().replaceAll('-', ''),
        object: 'response',
        created_at: Math.floor(Date.now() / 1000),
        model: 'gpt-5',
        status: 'in_progress',
        output: [],
      }
      const item = {
        id: 'msg_' + calls.length,
        type: 'message',
        role: 'assistant',
        status: 'completed',
        phase: 'final_answer',
        content: [{ type: 'output_text', text, annotations: [] }],
      }
      write('response.created', { response })
      write('response.output_item.added', {
        output_index: 0,
        item: { ...item, status: 'in_progress', content: [] },
      })
      write('response.output_text.delta', {
        item_id: item.id,
        output_index: 0,
        content_index: 0,
        delta: text,
      })
      write('response.output_item.done', { output_index: 0, item })
      write('response.completed', { response: { ...response, status: 'completed', output: [item] } })
      res.end()
    })
  })
}
async function start(cwd, env = process.env) {
  const p = spawn(bin, ['app-server', '--listen', 'stdio://'], {
    cwd,
    env,
    stdio: ['pipe', 'pipe', 'ignore'],
    windowsHide: true,
  })
  const pending = new Map()
  let n = 0,
    completed
  const send = (x) => p.stdin.write(JSON.stringify(x) + '\n')
  const rpc = (method, params) =>
    new Promise((resolve, reject) => {
      pending.set(++n, { resolve, reject, method })
      send({ method, params, id: n })
    })
  const finished = once(p, 'close')
  p.once('close', () => {
    for (const job of pending.values()) job.reject(Error(job.method + ' interrupted'))
  })
  createInterface({ input: p.stdout }).on('line', (line) => {
    const m = JSON.parse(line)
    if (m.method === 'turn/completed') completed = m.params.turn.status
    if (m.id === undefined || m.method) return
    const job = pending.get(m.id)
    pending.delete(m.id)
    if (m.error) job.reject(Error(job.method + ' rejected by local provider ' + m.error.code))
    else job.resolve(m.result)
  })
  const timer = setTimeout(() => p.kill(), 15000)
  try {
    await rpc('initialize', {
      clientInfo: { name: 'Codex Desktop', title: 'Jarvis mock history', version: '0.1' },
      capabilities: { experimentalApi: true },
    })
    send({ method: 'initialized', params: {} })
    const out = await rpc('thread/start', {
      cwd,
      sandbox: 'read-only',
      approvalPolicy: 'never',
      model: 'gpt-5',
      ephemeral: false,
    })
    const id = out.thread.id
    await rpc('turn/start', { threadId: id, input: [{ type: 'text', text: 'NATIVE_INPUT_1' }] })
    await observe(() => completed)
    assert.equal(completed, 'completed')
    return id
  } finally {
    p.stdin.end()
    await finished
    clearTimeout(timer)
  }
}
function configure(profile, server) {
  fs.writeFileSync(
    path.join(profile, 'config.toml'),
    'openai_base_url = "http://127.0.0.1:' +
      server.address().port +
      '/v1"\ncli_auth_credentials_store = "file"\nmodel = "gpt-5"\ncheck_for_update_on_startup = false\n',
  )
  fs.writeFileSync(
    path.join(profile, 'auth.json'),
    JSON.stringify({ OPENAI_API_KEY: 'synthetic-loopback-credential' }),
  )
}
module.exports = { loopback, start, configure }
