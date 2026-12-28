'use strict'
const http = require('node:http')
const { randomUUID } = require('node:crypto')
const key = 'native-claude-test-key'
function mock(calls, problems) {
  return http.createServer((req, res) => {
    if (req.method !== 'POST' || !req.url.startsWith('/v1/messages')) {
      res.writeHead(404)
      res.end('{}')
      return
    }
    if (req.headers['x-api-key'] !== key) problems.push('unexpected credentials')
    if (req.url.includes('count_tokens')) return res.end('{"input_tokens":7}')
    let raw = ''
    req.setEncoding('utf8')
    req.on('data', (s) => (raw += s))
    req.on('end', () => {
      const p = JSON.parse(raw),
        body = JSON.stringify(p.messages)
      if (raw.includes('WORK_ONLY') || raw.includes('INTERNAL_ONLY') || raw.includes('NEVER_SEND'))
        problems.push('unexpected prompt')
      const first = body.includes('NATIVE_FIRST'),
        second = body.includes('NATIVE_SECOND')
      if (first || second) calls.push({ first, second, prior: body.includes('REPLY_FIRST') })
      const text = second ? 'REPLY_SECOND' : 'REPLY_FIRST'
      const usage = { input_tokens: 8, output_tokens: 4 }
      const message = {
        id: 'msg_' + randomUUID().replaceAll('-', ''),
        role: 'assistant',
        type: 'message',
        model: p.model,
        content: [{ type: 'text', text }],
        stop_reason: 'end_turn',
        stop_sequence: null,
        usage,
      }
      if (!p.stream) {
        res.setHeader('Content-Type', 'application/json')
        return res.end(JSON.stringify(message))
      }
      res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' })
      const send = (type, x) =>
        res.write('event: ' + type + '\ndata: ' + JSON.stringify({ type, ...x }) + '\n\n')
      send('message_start', { message: { ...message, content: [], stop_reason: null } })
      send('content_block_start', { index: 0, content_block: { type: 'text', text: '' } })
      send('content_block_delta', { index: 0, delta: { type: 'text_delta', text } })
      send('content_block_stop', { index: 0 })
      send('message_delta', { delta: { stop_reason: 'end_turn', stop_sequence: null }, usage })
      send('message_stop', {})
      res.end()
    })
  })
}
function config(server) {
  return {
    ANTHROPIC_API_KEY: key,
    ANTHROPIC_BASE_URL: 'http://127.0.0.1:' + server.address().port,
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: '1',
    DISABLE_AUTOUPDATER: '1',
    DISABLE_TELEMETRY: '1',
    DISABLE_ERROR_REPORTING: '1',
    CLAUDE_CODE_DISABLE_BACKGROUND_TASKS: '1',
    CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL: '1',
  }
}
module.exports = { mock, config }
