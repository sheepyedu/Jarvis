'use strict'
// Protocol fixture. Never spawns a shell, opens a file, connects to a CLI, or
// accepts arbitrary commands. Requires the synthetic environment of a test run.
const { randomUUID } = require('node:crypto')
const readline = require('node:readline')
if (process.env.JARVIS_AGENT_FIXTURE !== '1') process.exit(70)
const agent = process.argv[2],
  codex = agent === 'codex',
  claude = agent === 'claude'
const lines = readline.createInterface({
  input: process.stdin,
  crlfDelay: Infinity,
  terminal: agent === 'terminal',
})
if (agent === 'terminal') {
  process.stdout.write('Jarvis test terminal\r\n> ')
  lines.on('SIGINT', () => {
    process.stdout.write('^C\r\n> ')
    lines.prompt()
  })
  lines.on('line', (v) => {
    if (v.trim() === 'exit') process.exit(0)
    process.stdout.write((v.startsWith('echo ') ? v.slice(5) : v === 'pwd' ? process.cwd() : v) + '\r\n> ')
  })
} else {
  const send = (value) => process.stdout.write(JSON.stringify(value) + '\r\n')
  const result = (id, value = {}) => send({ jsonrpc: '2.0', id, result: value })
  const error = (id, message = 'permission denied') =>
    send({ jsonrpc: '2.0', id, error: { code: -32000, message } })
  let fixture,
    session,
    turn,
    promptID,
    serial = 0,
    active = false,
    goal = false
  const question = {
    id: 'choice',
    header: '选择',
    question: '接下来如何操作？',
    options: [
      { label: '继续', description: '继续处理' },
      { label: '停止', description: '停止本轮' },
    ],
  }
  const waiting = new Map()
  const signal = (method, params, otherThread) =>
    send({ jsonrpc: '2.0', method, params: { threadId: otherThread || session, turnId: turn, ...params } })
  const update = (u) =>
    send({ jsonrpc: '2.0', method: 'session/update', params: { sessionId: session, update: u } })
  const stream = (e) => send({ type: 'stream_event', session_id: session, event: e })
  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
  function call(method, params) {
    const id = randomUUID()
    return new Promise((resolve) => {
      waiting.set(id, resolve)
      if (claude)
        send({ type: 'control_request', request_id: id, request: { subtype: 'can_use_tool', ...params } })
      else
        send({
          jsonrpc: '2.0',
          method,
          id,
          params: { ...(codex ? { threadId: session, turnId: turn } : { sessionId: session }), ...params },
        })
      if (fixture.fault === 'staleCancellation') {
        if (codex) {
          signal('serverRequest/resolved', { requestId: id, turnId: 'old' })
          signal('serverRequest/resolved', { requestId: id }, 'other')
        } else {
          send({ jsonrpc: '2.0', method: '$/cancel_request', params: { id, sessionId: 'other' } })
        }
      }
    })
  }
  function ask(approval) {
    if (claude)
      return call('', {
        tool_name: approval ? 'Bash' : 'AskUserQuestion',
        tool_use_id: 'q',
        input: approval ? { command: 'echo example' } : { questions: [question] },
      })
    if (codex)
      return approval
        ? call('item/commandExecution/requestApproval', { command: 'echo example' })
        : call('item/tool/requestUserInput', { questions: [question] })
    if (approval)
      return call('session/request_permission', {
        toolCall: { title: 'echo example', toolCallId: 'approval' },
        options: [
          { kind: 'allow_once', optionId: 'one', name: 'Allow' },
          { kind: 'reject_once', optionId: 'no', name: 'Reject' },
        ],
      })
    if (agent === 'dsh')
      return call('session/request_permission', {
        toolCall: { title: question.question, toolCallId: 'interaction_test' },
        options: question.options.map((o) => ({ name: o.label, optionId: o.label })),
      })
    return call('elicitation/create', {
      mode: 'form',
      requestedSchema: {
        type: 'object',
        properties: { choice: { type: 'string', title: question.question, enum: ['继续', '停止'] } },
      },
    })
  }
  function simulateTool(name = 'read_file') {
    const id = randomUUID()
    if (codex) {
      signal('item/started', { item: { type: 'mcpToolCall', id, tool: name } })
      signal('item/completed', { item: { type: 'mcpToolCall', id, tool: name, status: 'completed' } })
    } else if (claude) {
      send({ type: 'assistant', session_id: session, message: { content: [{ type: 'tool_use', name, id }] } })
      send({
        type: 'user',
        session_id: session,
        message: { content: [{ type: 'tool_result', tool_use_id: id }] },
      })
    } else {
      update({ sessionUpdate: 'tool_call', title: name, toolCallId: id, status: 'running' })
      update({ sessionUpdate: 'tool_call_update', toolCallId: id, status: 'completed' })
    }
  }
  function child() {
    if (codex)
      signal(
        'item/completed',
        { item: { type: 'agentMessage', id: 'child', text: '子任务已完成' } },
        'child-session',
      )
    else if (claude)
      send({
        type: 'assistant',
        session_id: session,
        parent_tool_use_id: 'child',
        message: { content: [{ type: 'text', text: '子任务已完成' }] },
      })
    else
      update({
        sessionUpdate: 'agent_message_chunk',
        content: { type: 'text', text: '子任务已完成' },
        subagentId: 'child',
      })
  }
  function progress(text) {
    if (codex) {
      const id = randomUUID()
      signal('item/started', { item: { type: 'agentMessage', id, phase: 'commentary' } })
      signal('item/agentMessage/delta', { itemId: id, delta: text })
      signal('item/completed', { item: { type: 'agentMessage', id, phase: 'commentary', text } })
    } else if (claude) {
      send({
        type: 'assistant',
        session_id: session,
        message: {
          content: [
            { type: 'text', text },
            { type: 'tool_use', id: 'step', name: 'check' },
          ],
        },
      })
    } else update({ sessionUpdate: 'plan', entries: [{ content: text }] })
  }
  function schedule() {
    if (Array.isArray(fixture.script)) return fixture.script
    const s = fixture.prompt,
      script = []
    if (codex && /^模拟协作组(同意|拒绝)$/.test(s)) {
      const denied = s.endsWith('拒绝')
      return [
        {
          tool: 'work_team',
          arguments: {
            action: 'create',
            request_id: 'qa-' + s,
            name: 'QA Studio',
            board_title: 'Launch',
            sections: ['Design', 'Verification'],
            members: [
              { display_name: 'QA Designer', agent: 'claude' },
              { display_name: 'QA Reviewer', agent: 'codex', memory_scope: 'off' },
              { display_name: 'QA Checker', agent: 'dsh' },
              { display_name: 'QA Writer', agent: 'antigravity' },
            ],
          },
          expectFailure: denied,
        },
        { text: denied ? 'QA declined' : 'QA ready' },
      ]
    }
    if (s.includes('模拟错误')) return [{ error: 'usage limit' }]
    if (s.includes('模拟工具'))
      script.push(
        { progress: '正在检查文件。' },
        { simulateTool: 'read_file' },
        { progress: '已检查文件，正在整理结果。' },
        { simulateTool: 'verify' },
      )
    if (s.includes('模拟子智能体')) script.push({ child: true })
    if (s.includes('模拟审批')) script.push({ approval: true })
    if (s.includes('模拟提问')) script.push({ question: true })
    if (s.includes('模拟慢速')) script.push({ progress: '正在等待测试指令。' }, { wait: 6000 })
    if (s.includes('长回复'))
      script.push({
        text: Array.from(
          { length: 400 },
          (_, i) => i + 1 + '. 这是长对话渲染测试，含中文和 English。\n',
        ).join(''),
      })
    script.push({ text: '已收到。' + Array.from(s).slice(0, 128).join('') })
    return script
  }
  function fail(reason) {
    active = false
    if (codex) signal('turn/completed', { turn: { id: turn, status: 'failed', error: { message: reason } } })
    else if (claude)
      send({ type: 'result', session_id: session, subtype: 'error', is_error: true, result: reason })
    else error(promptID, reason)
  }
  async function run(script, instance) {
    active = true
    let answer = '',
      current = false
    if (codex) signal('turn/started', { turn: { id: turn, status: 'inProgress' } })
    if (codex && ['nativeGoal','foreignGoal'].includes(fixture.fault)) {
      goal=fixture.fault==='nativeGoal'
      signal('thread/goal/updated',{goal:{threadId:goal?session:'another',status:'active',objective:'Verify result',tokensUsed:12}})
    }
    const emit = async (text) => {
      if (claude && !current) stream({ type: 'message_start' })
      if (codex && !current)
        signal('item/started', {
          item: { type: 'agentMessage', id: 'final', phase: 'final_answer', text: '' },
        })
      current = true
      for (const delta of text.match(/[\s\S]{1,256}/gu) || []) {
        if (serial !== instance) return
        answer += delta
        if (codex) signal('item/agentMessage/delta', { itemId: 'final', delta })
        else if (claude) stream({ type: 'content_block_delta', delta: { type: 'text_delta', text: delta } })
        else update({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: delta } })
        await wait(3)
      }
    }
    for (const step of script) {
      if (serial !== instance) return
      if (typeof step === 'string') {
        await emit(step)
        continue
      }
      if (step.error) return fail(step.error)
      if (step.disconnect) {
        process.stderr.write('stream disconnected\n', () => process.exit(9))
        return
      }
      if (step.retry && codex) signal('error', { willRetry: true, error: { message: step.retry } })
      if (step.wait) await wait(step.wait)
      if (step.progress) progress(step.progress)
      if (step.child) child()
      if (step.image && codex)
        signal('item/completed', {
          item: { type: 'imageGeneration', id: 'img', status: 'completed', savedPath: step.image },
        })
      if (step.simulateTool) simulateTool(step.simulateTool)
      if (step.question || step.approval) {
        const value = await ask(step.approval)
        if (serial !== instance) return
        const selected =
          value?.answers?.choice?.answers?.[0] ||
          value?.updatedInput?.answers?.[question.question] ||
          value?.content?.choice ||
          value?.outcome?.optionId
        await emit(
          step.question
            ? '选择：' + (selected || '跳过') + '。'
            : selected === 'one' || value?.decision === 'accept' || value?.behavior === 'allow'
              ? '已批准。'
              : '已拒绝。',
        )
      }
      if (step.tool) {
        if (!codex) return fail('Dynamic tool script requires app-server')
        const value = await call('item/tool/call', {
          tool: step.tool,
          arguments: step.arguments ?? {},
          callId: step.callId || randomUUID(),
          ...(step.foreign ? { threadId: 'other' } : {}),
        })
        if (value?.success !== true && !step.expectFailure) return fail('permission denied')
        if (value?.success === true && step.expectFailure) return fail('Expected rejection')
      }
      if (step.text || step.delta) await emit(step.text || step.delta)
    }
    if (serial !== instance) return
    if (agent === 'dsh' && fixture.goal && !answer.includes('[GOAL_')) await emit(' [GOAL_DONE]')
    if (serial !== instance) return
    if (!answer && !fixture.fault) await emit('已完成。')
    if (serial !== instance) return
    active = false
    const usage = { inputTokens: 50, outputTokens: answer.length, totalTokens: 50 + answer.length }
    if (codex) {
      const item = { id: 'final', type: 'agentMessage', phase: 'final_answer', text: answer }
      signal('thread/tokenUsage/updated', { tokenUsage: { total: usage } })
      if (fixture.fault !== 'deltaOnly') signal('item/completed', { item })
      if (goal) signal('thread/goal/updated', { goal: { status: 'complete', objective: fixture.goal } })
      signal('turn/completed', {
        turn: { id: turn, status: 'completed', items: fixture.fault === 'deltaOnly' ? [] : [item] },
      })
    } else if (claude) {
      send({ type: 'assistant', session_id: session, message: { content: [{ type: 'text', text: answer }] } })
      send({ type: 'result', session_id: session, subtype: 'success', result: answer, usage })
    } else {
      update({ sessionUpdate: 'usage_update', used: usage.totalTokens, size: 128000 })
      result(promptID, { stopReason: 'end_turn' })
    }
  }
  function start(id, script) {
    if (!script && fixture.fault === 'crash') process.exit(9)
    if (!script && fixture.fault === 'empty') script = []
    promptID = id
    run(script || schedule(), ++serial).catch(() => fail('Protocol error'))
  }
  function receive(m) {
    if (!fixture) {
      if (!m.fixture) process.exit(71)
      fixture = m
      session = m.session || randomUUID()
      return
    }
    const id = m.id ?? m.response?.request_id,
      p = m.params || {}
    if (waiting.has(id)) {
      const handler = waiting.get(id)
      waiting.delete(id)
      handler(m.result ?? m.response?.response)
      return
    }
    if (claude) {
      if (m.type === 'control_request') {
        ++serial
        fail('interrupted')
        return
      }
      if (m.type !== 'user') return
      send({ type: 'system', subtype: 'init', session_id: session })
      send({ ...m, session_id: session, isReplay: true })
      start(null, serial ? [{ text: '已接收补充：' + m.message.content[0].text }] : null)
      return
    }
    switch (m.method) {
      case 'initialize':
        return result(
          id,
          codex
            ? { userAgent: 'fixture' }
            : {
                protocolVersion: 1,
                agentCapabilities: {
                  sessionCapabilities: { resume: true },
                  promptCapabilities: { image: true },
                },
              },
        )
      case 'initialized':
        return
      case 'config/read':
        return result(id, { config: { mcp_servers: { test_other: { enabled: true } } } })
      case 'thread/start':
      case 'thread/resume':
        return result(id, {
          thread: { id: session, ephemeral: p.ephemeral === true },
          sandbox: { type: p.sandbox === 'read-only' ? 'readOnly' : 'workspaceWrite' },
          isolatedDynamicTools:
            fixture.fault !== 'unsafe' &&
            p.isolatedDynamicTools === true &&
            p.environments?.length === 0 &&
            p.selectedCapabilityRoots?.length === 0,
        })
      case 'thread/inject_items':
        return result(id)
      case 'thread/goal/get':
        if (fixture.fault === 'invalidGoal') return result(id, {})
        return result(id, {
          goal:
            fixture.fault === 'missingGoal'
              ? null
              : {
                  threadId: session,
                  status: 'paused',
                  objective: fixture.fault === 'otherGoal' ? 'Different' : fixture.goal,
                },
        })
      case 'thread/goal/clear':
      case 'thread/goal/set': {
        if (!p.status && fixture.fault === 'unconfirmedGoal') return result(id, { cleared: false })
        if (!p.status && fixture.fault === 'incorrectAck') return result(id, { cleared: 'false' })
        goal = p.status === 'active'
        result(id, !p.status ? { cleared: true } : { goal: { objective: fixture.goal, status: p.status } })
        signal(!p.status ? 'thread/goal/cleared' : 'thread/goal/updated', {
          goal: { objective: fixture.goal, status: p.status },
        })
        if (!goal) {
          ++serial
          if (active) signal('turn/completed', { turn: { id: turn, status: 'interrupted' } })
          return
        }
        turn = randomUUID()
        start(id)
        return
      }
      case 'turn/start':
        turn = randomUUID()
        if (fixture.fault === 'lateEvent') {
          // A replay that arrived on the right thread before the new turn ack.
          call('item/tool/call', { tool: 'write', arguments: {}, callId: 'stale', turnId: 'previous' })
          signal('turn/completed', {
            turnId: 'previous',
            turn: {
              id: 'previous',
              status: 'completed',
              items: [{ type: 'agentMessage', id: 'old', text: 'previous' }],
            },
          })
        }
        if (fixture.fault === 'noTurn') return result(id, {})
        if (fixture.fault === 'earlyStart')
          signal('turn/started', { turn: { id: turn, status: 'inProgress' } })
        result(id, { turn: { id: turn, status: 'inProgress' } })
        return start(id)
      case 'turn/steer':
        if (!active || turn !== p.expectedTurnId || fixture.steerAccept === false) return error(id)
        result(id, { turnId: turn })
        start(id, [{ text: '已接收补充：' + p.input[0].text }])
        return
      case 'turn/interrupt':
        ++serial
        return
      case 'session/new':
      case 'session/resume':
      case 'session/load':
        return result(id, {
          sessionId: session,
          configOptions: [
            {
              id: 'model',
              options: ['deepseek-chat', 'deepseek-v4-pro', 'deepseek-v4-flash', 'deepseek-reasoner'].map(
                (v) => ({ value: JSON.stringify(['deepseek', v]) }),
              ),
            },
          ],
        })
      case 'session/set_config_option':
        return result(id, { configOptions: [{ id: p.configId, currentValue: p.value }] })
      case 'session/set_mode':
      case 'session/set_model':
        return result(id)
      case 'session/prompt':
        return start(id, serial ? [{ text: '已接收补充：' + p.prompt[0].text }] : null)
      case 'session/cancel':
        ++serial
        return result(promptID, { stopReason: 'cancelled' })
      default:
        if (id != null) error(id, 'Unknown method')
    }
  }
  lines.on('line', (line) => receive(JSON.parse(line)))
  lines.on('close', () => process.exit(0))
}
