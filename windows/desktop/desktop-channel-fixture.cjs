'use strict'
// Synthetic stdio peer only. No files, shell, client, network, or credentials.
if (process.env.JARVIS_AGENT_FIXTURE !== '1') process.exit(70)
const { randomUUID } = require('node:crypto')
const { isDeepStrictEqual: equal } = require('node:util')
const agent = process.argv[2],
  codex = agent === 'codex',
  claude = agent === 'claude'
const lines = require('node:readline').createInterface({ input: process.stdin })
const send = (row) => process.stdout.write(JSON.stringify(row) + '\n')
const reply = (id, result = {}) => send({ jsonrpc: '2.0', id, result })
const notify = (method, params) => send({ jsonrpc: '2.0', method, params })
let spec,
  session,
  thread,
  turn,
  request,
  prompt,
  resumed = false
const has = (word) => prompt.includes(word)
const question = {
  id: 'choice',
  question: '接下来如何操作？',
  options: [{ label: '继续' }, { label: '停止' }],
}
function check(ok) {
  if (!ok) process.exit(71)
}
function finish() {
  const text = '已收到。' + Array.from(prompt).slice(0, 128).join('')
  const sid = has('模拟错误回执') ? randomUUID() : session
  if (codex) {
    const item = { type: 'agentMessage', id: 'reply', text }
    notify('item/completed', { threadId: sid, turnId: turn, item })
    notify('turn/completed', {
      threadId: session,
      turn: {
        id: turn,
        status: has('模拟错误') ? 'failed' : 'completed',
        error: { message: 'quota exhausted' },
      },
    })
  } else if (claude) {
    send({ type: 'assistant', session_id: session, message: { content: [{ type: 'text', text }] } })
    send({
      type: 'result',
      session_id: sid,
      subtype: has('模拟错误') ? 'error' : 'success',
      is_error: has('模拟错误'),
      result: has('模拟错误') ? 'quota exhausted' : text,
    })
  } else {
    notify('session/update', {
      sessionId: session,
      update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text } },
    })
    if (has('模拟错误') && sid === session) send({ id: request, error: { message: 'quota exhausted' } })
    else reply(request, { sessionId: sid, stopReason: 'end_turn' })
    notify('session/update', {
      sessionId: session,
      update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'late' } },
    })
  }
}
function start(id, input) {
  check(!request && equal(input, [{ type: 'text', text: prompt }]))
  request = id
  if (has('模拟断线')) return process.exit(0)
  if (has('模拟慢速')) return setTimeout(finish, 6000)
  if (!has('模拟提问') && !has('模拟审批')) return finish()
  const ask = has('模拟提问')
  if (claude)
    return send({
      type: 'control_request',
      request_id: 'q',
      request: {
        subtype: 'can_use_tool',
        tool_name: ask ? 'AskUserQuestion' : 'Bash',
        tool_use_id: 'q',
        input: { questions: [question] },
      },
    })
  if (codex)
    return send({
      id: 'q',
      method: ask ? 'item/tool/requestUserInput' : 'item/commandExecution/requestApproval',
      params: { threadId: session, turnId: turn, questions: [question] },
    })
  if (agent === 'antigravity' && ask)
    return send({
      id: 'q',
      method: 'elicitation/create',
      params: {
        sessionId: session,
        mode: 'form',
        message: 'The agent has a question.',
        requestedSchema: {
          properties: { choice: { type: 'string', title: question.question, enum: ['继续', '停止'] } },
        },
      },
    })
  send({
    id: 'q',
    method: 'session/request_permission',
    params: {
      sessionId: session,
      toolCall: { toolCallId: ask ? 'interaction_q' : 'command', title: question.question },
      options: ask
        ? question.options.map(({ label }) => ({ name: label, optionId: label }))
        : [{ kind: 'allow_once', optionId: 'yes', name: 'Allow' }],
    },
  })
}
lines.on('line', (line) => {
  const m = JSON.parse(line),
    { id, method, params: p } = m
  if (!spec) {
    check(m.fixture && m.session)
    spec = m
    session = m.session
    prompt = m.prompt
    thread = {
      id: session,
      cwd: process.cwd(),
      ephemeral: false,
      modelProvider: 'openai',
      source: 'appServer',
      originator: 'Codex Desktop',
    }
    return
  }
  if (id === 'q' || m.response?.request_id === 'q') {
    if (has('模拟审批'))
      check(
        claude
          ? m.response.response.behavior === 'deny'
          : codex
            ? m.result.decision === 'decline'
            : m.result.outcome.outcome === 'cancelled',
      )
    return finish()
  }
  const sid = has('模拟身份错位') ? randomUUID() : session
  if (claude) {
    if (m.type === 'control_request') return process.exit(0)
    check(m.type === 'user')
    send({ type: 'system', subtype: 'init', session_id: sid, cwd: thread.cwd })
    send({
      type: 'assistant',
      session_id: sid,
      isReplay: true,
      message: { content: [{ type: 'text', text: 'old' }] },
    })
    return start(m.uuid, m.message.content)
  }
  switch (method) {
    case 'initialize':
      return reply(
        id,
        codex
          ? {}
          : {
              agentCapabilities: {
                sessionCapabilities: { list: {}, resume: agent === 'dsh' },
                loadSession: true,
              },
            },
      )
    case 'initialized':
      return
    case 'thread/list':
      check(p.currentAccountOnly === true && p.archived === false)
      return reply(id, { data: [thread] })
    case 'session/list':
      return reply(id, { sessions: [{ sessionId: session, cwd: thread.cwd }] })
    case 'config/read':
      return reply(id, { config: { mcp_servers: { other: { enabled: true } } } })
    case 'thread/resume':
      check(
        !resumed &&
          p.threadId === session &&
          p.excludeTurns &&
          p.modelProvider === 'openai' &&
          !p.developerInstructions &&
          !p.model &&
          !p.dynamicTools &&
          p.config?.mcp_servers?.other?.enabled === false,
      )
      resumed = true
      return reply(id, {
        thread: { ...thread, id: sid },
        approvalPolicy: p.approvalPolicy,
        modelProvider: p.modelProvider,
        sandbox: {
          type: { read: 'readOnly', workspace: 'workspaceWrite', full: 'dangerFullAccess' }[spec.access],
        },
      })
    case 'turn/start':
      check(resumed && p.threadId === session && !p.model && !p.outputSchema)
      turn = randomUUID()
      notify('item/completed', {
        threadId: session,
        turnId: 'old',
        item: { type: 'agentMessage', id: 'old', text: 'old' },
      })
      reply(id, { turn: { id: turn, status: 'inProgress' } })
      return start(id, p.input)
    case 'session/load':
    case 'session/resume': {
      check(!resumed && p.sessionId === session && equal(p.mcpServers, []))
      resumed = true
      notify('session/update', {
        sessionId: session,
        update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'old' } },
      })
      const model = spec.model || 'demo/model',
        slash = model.indexOf('/')
      return reply(id, {
        sessionId: sid,
        configOptions: [
          { id: 'model', currentValue: JSON.stringify([model.slice(0, slash), model.slice(slash + 1)]) },
        ],
      })
    }
    case 'session/set_mode':
      return reply(id, { modeId: p.modeId })
    case 'session/prompt':
      check(resumed && p.sessionId === session)
      return start(id, p.prompt)
    case 'turn/interrupt':
    case 'session/cancel':
      return process.exit(0)
    default:
      process.exit(72)
  }
})
