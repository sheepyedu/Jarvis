'use strict'
// Private stdio adapter for the two ACP clients and Claude, plus universal
// jarvis_team / doc_* peer MCP tool schemas shared across local and remote agents.
// Each run has a separate listener and token. The bridge never opens an
// application-wide API.
const { randomBytes, timingSafeEqual } = require('node:crypto')
const net = require('node:net')
const readline = require('node:readline')

const PEER_ACTIONS = Object.freeze(['list', 'send', 'wait', 'check'])
const PEER_TOOL_DESCRIPTIONS = Object.freeze({
  jarvis_team:
    'List group members across local and remote hosts, send a scoped task once with a unique request ID, check or wait for its receipt.',
  doc_list: 'List group bulletin boards and sections.',
  doc_read: 'Read a bulletin board by target ID. Optional message is JSON with after or section.',
  doc_update:
    'Update a bulletin board section with optimistic version control. Supply target, request, and JSON message with section, base (or append:true), and body.',
  doc_ack:
    'Acknowledge a bulletin board revision. Supply target, request, and JSON message with through.',
})

function peerToolSchema(name) {
  const props = {
    target: { type: 'string' },
    message: { type: 'string' },
    request: { type: 'string' },
  }
  const required = []
  if (name === 'jarvis_team') {
    props.action = { type: 'string', enum: [...PEER_ACTIONS] }
    required.push('action')
  } else if (name !== 'doc_list') {
    required.push('target')
    if (name !== 'doc_read') required.push('message', 'request')
  }
  return {
    type: 'object',
    properties: props,
    required,
    additionalProperties: false,
  }
}

function peerToolDefinitions() {
  return Object.entries(PEER_TOOL_DESCRIPTIONS).map(([name, description]) => ({
    name,
    description,
    inputSchema: peerToolSchema(name),
  }))
}

function validatePeerToolCall(name, args) {
  if (!Object.hasOwn(PEER_TOOL_DESCRIPTIONS, name)) {
    throw Object.assign(Error('unknown_tool'), { code: 'unknown_tool' })
  }
  if (!args || typeof args !== 'object' || Array.isArray(args)) {
    throw Object.assign(Error('invalid_arguments'), { code: 'invalid_arguments' })
  }
  const spec = peerToolSchema(name)
  const allowed = Object.keys(spec.properties)
  for (const [k, v] of Object.entries(args)) {
    if (!allowed.includes(k) || typeof v !== 'string') {
      throw Object.assign(Error('invalid_arguments'), { code: 'invalid_arguments' })
    }
  }
  for (const req of spec.required) {
    if (!args[req]) {
      throw Object.assign(Error('invalid_arguments'), { code: 'invalid_arguments' })
    }
  }
  if (name === 'jarvis_team') {
    const action = args.action
    if (!PEER_ACTIONS.includes(action)) {
      throw Object.assign(Error('invalid_action'), { code: 'invalid_action' })
    }
    if (action !== 'list' && (!args.target || !args.request)) {
      throw Object.assign(Error('invalid_action'), { code: 'invalid_action' })
    }
    if (action === 'send' && !args.message) {
      throw Object.assign(Error('invalid_action'), { code: 'invalid_action' })
    }
  }
  return true
}

async function createToolBridge({ tools, call, serverName = 'jarvis' }) {
  const token = randomBytes(32).toString('hex')
  const sockets = new Set()
  const server = net.createServer((socket) => {
    if (socket.remoteAddress !== '127.0.0.1' || sockets.size >= 32) {
      socket.destroy()
      return
    }
    sockets.add(socket)
    socket.once('close', () => sockets.delete(socket))
    socket.on('error', () => socket.destroy())
    socket.setTimeout(10000, () => socket.destroy())
    socket.setEncoding('utf8')
    let raw = '',
      received = false
    socket.on('data', async (chunk) => {
      if (received) return
      raw += chunk
      if (raw.length > 2097152) {
        socket.destroy()
        return
      }
      if (!raw.includes('\n')) return
      received = true
      try {
        const packet = JSON.parse(raw)
        const key = Buffer.from(String(packet.token))
        if (key.length !== token.length || !timingSafeEqual(key, Buffer.from(token))) throw Error()
        socket.setTimeout(0)
        if (packet.method === 'tools/list') {
          socket.end(JSON.stringify({ tools }) + '\n')
          return
        }
        const params = packet.params
        if (packet.method !== 'tools/call' || !tools.some((t) => t.name === params?.name)) throw Error()
        const output = await call(params.name, params.arguments ?? {})
        socket.end(
          JSON.stringify({ isError: !output.success, content: [{ type: 'text', text: output.text }] }) + '\n',
        )
      } catch {
        socket.destroy()
      }
    })
  })
  await new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen({ port: 0, host: '127.0.0.1', exclusive: true }, resolve)
  })
  const env = {
    ELECTRON_RUN_AS_NODE: '1',
    JARVIS_TOOL_PORT: String(server.address().port),
    JARVIS_TOOL_TOKEN: token,
  }
  const stdio = { command: process.execPath, args: [__filename] }
  return {
    claude: { mcpServers: { [serverName]: { type: 'stdio', ...stdio, env } } },
    acp: { name: serverName, ...stdio, env: Object.entries(env).map(([name, value]) => ({ name, value })) },
    port: server.address().port,
    close() {
      server.close()
      for (const socket of sockets) socket.destroy()
    },
  }
}

async function sendToHost(packet) {
  const port = Number(process.env.JARVIS_TOOL_PORT)
  if (!Number.isInteger(port) || port < 1 || port > 65535 || !process.env.JARVIS_TOOL_TOKEN)
    throw Error('Missing tool grant')
  return new Promise((resolve, reject) => {
    const socket = net.createConnection(port, '127.0.0.1')
    socket.on('connect', () =>
      socket.write(JSON.stringify({ ...packet, token: process.env.JARVIS_TOOL_TOKEN }) + '\n'),
    )
    let raw = ''
    socket.setEncoding('utf8')
    socket.on('data', (part) => {
      raw += part
      if (raw.length > 33554432) socket.destroy(Error('Tool response too large'))
    })
    socket.on('error', reject)
    socket.on('end', () => {
      try {
        resolve(JSON.parse(raw))
      } catch {
        reject(Error('Unexpected tool response'))
      }
    })
  })
}

async function stdio() {
  const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity })
  const calls = new Set()
  const output = (row) => process.stdout.write(JSON.stringify({ jsonrpc: '2.0', ...row }) + '\n')
  for await (const line of lines) {
    let id = null
    try {
      const input = JSON.parse(line)
      if (input.id === undefined) continue
      id = input.id
      // A stdio adapter owns exactly one MCP session. A lost result must
      // never make a repeated request ID execute a second tool operation.
      if (input.method === 'tools/call') {
        if (!(typeof id === 'string' || Number.isSafeInteger(id)) || calls.has(id)) {
          output({
            id,
            error: { code: -32600, message: 'Invalid or repeated tool request. Check prior results.' },
          })
          continue
        }
        calls.add(id)
      }
      switch (input.method) {
        case 'ping':
          output({ id, result: {} })
          break
        case 'initialize':
          output({
            id,
            result: {
              protocolVersion: input.params?.protocolVersion || '2024-11-05',
              serverInfo: { name: 'jarvis', version: '1.03' },
              capabilities: { tools: {} },
            },
          })
          break
        case 'tools/list':
        case 'tools/call':
          output({ id, result: await sendToHost({ method: input.method, params: input.params }) })
          break
        default:
          output({ id, error: { code: -32601, message: 'Unknown method' } })
      }
    } catch {
      output({ id, error: { code: -32603, message: 'Tool unavailable for this session' } })
    }
  }
}

module.exports = {
  createToolBridge,
  PEER_ACTIONS,
  PEER_TOOL_DESCRIPTIONS,
  peerToolSchema,
  peerToolDefinitions,
  validatePeerToolCall,
}
if (require.main === module)
  stdio().catch(() => {
    process.exitCode = 1
  })
