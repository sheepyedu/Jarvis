'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { randomUUID } = require('node:crypto')
const { spawn } = require('node:child_process')
const {
  createAgents,
  validateOptions,
  transcript,
  inputBlocks,
  cleanMessage,
} = require('../desktop/agents.cjs')
const {
  providers,
  checkedId,
  checkAccess,
  cliPath,
  cliArgs,
  terminalArgs,
  remoteHost,
  sshCommand,
  safeCwd,
  agentEnvironment,
} = require('../desktop/agents-platform.cjs')
const { Questions, formFrom, briefError, dshModel } = require('../desktop/agents-forms.cjs')
const { buildConfig, applyConfig, endpoint } = require('../desktop/agents-config.cjs')
const { createToolBridge } = require('../desktop/agents-mcp.cjs')
const { dimension } = require('../desktop/terminal.cjs')

function work(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'agent-test-'))
  t.after(async () => {
    for (let i = 0; ; i++) {
      try {
        await fs.promises.rm(root, { recursive: true, force: true })
        return
      } catch (e) {
        if (i >= 45 || !['EBUSY', 'ENOENT', 'ENOTEMPTY', 'EPERM', 'EACCES'].includes(e.code)) throw e
      }
      await new Promise((resolve) => setTimeout(resolve, 100))
    }
  })
  return root
}
function fixture(t, other = {}) {
  const a = createAgents({ root: work(t), sandbox: true, ...other })
  t.after(() => a.dispose())
  return a
}
function request(agent, opts = {}) {
  return { id: randomUUID(), chatId: 'chat', agent, prompt: '测试 中文 👋 δ', ...opts }
}
const dyn = (name) => ({ name, description: name, inputSchema: { type: 'object', properties: {} } })
const timeout = { timeout: 15000 }
for (const agent of ['codex', 'claude', 'dsh', 'antigravity']) {
  const run = (title, fn) => test(agent + ' / ' + title, timeout, (t) => fn(fixture(t)))
  run('Unicode NDJSON, usage and snapshot dedup', async (a) => {
    const events = [],
      r = await a.run(
        request(agent, { script: [{ delta: '是' }, { delta: '一条 👩‍🔬' }, { text: '消息！' }] }),
        (e) => events.push(e),
      )
    assert.ok(r.sessionId)
    assert.ok(r.usage)
    assert.equal(r.text, '是一条 👩‍🔬消息！')
    assert.equal(
      events
        .filter((e) => e.type === 'delta')
        .map((e) => e.text)
        .join(''),
      r.text,
    )
  })
  run('resume original session in same scope', async (a) => {
    const r = await a.run(request(agent))
    const next = await a.run(request(agent, { sessionId: r.sessionId }))
    assert.equal(next.sessionId, r.sessionId)
  })
  run('reject reuse across chats', async (a) => {
    const r = await a.run(request(agent))
    await assert.rejects(a.run(request(agent, { sessionId: r.sessionId, chatId: 'different' })), /范围/)
  })
  run('reject reuse across permission levels', async (a) => {
    const r = await a.run(request(agent))
    await assert.rejects(a.run(request(agent, { sessionId: r.sessionId, access: 'full' })), /范围/)
  })
  run('permission question, unknown ID, replay and answer', async (a) => {
    const o = request(agent, { prompt: '模拟提问' }),
      events = []
    const p = a.run(o, (e) => {
      if (e.type === 'question') events.push(e)
    })
    await until(() => events.length)
    const q = events[0],
      form = { id: o.id, requestId: q.requestId, answers: { [q.questions[0].id]: '继续' } }
    assert.equal(await a.handle('answer', { ...form, id: 'other' }), false)
    assert.equal(await a.handle('answer', { ...form, requestId: 'bad' }), false)
    await assert.rejects(a.handle('answer', { ...form, answers: {} }))
    assert.equal(await a.handle('answer', form), true)
    assert.equal(await a.handle('answer', form), false)
    assert.match((await p).text, /选择：继续/)
  })
  run('skip question', async (a) => {
    const o = request(agent, { prompt: '模拟提问' })
    const p = await a.run(o, (e) => {
      if (e.type === 'question') a.handle('answer', { id: o.id, requestId: e.requestId, accept: false })
    })
    assert.match(p.text, /跳过/)
  })
  run('approve once in full access', async (a) => {
    const o = request(agent, { prompt: '模拟审批', access: 'full' })
    const p = await a.run(o, (e) => {
      if (e.approval) a.handle('answer', { id: o.id, requestId: e.requestId, accept: true })
    })
    assert.match(p.text, /已批准/)
  })
  run('read-only access cannot be promoted by request', async (a) => {
    const events = [],
      p = await a.run(request(agent, { prompt: '模拟审批' }), (e) => events.push(e))
    assert.match(p.text, /已拒绝/)
    assert.ok(!events.some((e) => e.approval))
  })
  run('progress, actions and subagent outputs separated', async (a) => {
    const events = [],
      r = await a.run(request(agent, { prompt: '模拟工具 模拟子智能体' }), (e) => events.push(e))
    assert.equal(events.filter((e) => e.type === 'subagent').length, 1)
    assert.equal(events.filter((e) => e.type === 'progress').length, 2)
    assert.ok(events.some((e) => e.type === 'tool' && e.status === 'completed'))
    assert.doesNotMatch(r.text, /子任务已完成|正在检查/)
  })
  run('interrupt running process; reject duplicate id; worker retired', async (a) => {
    const o = request(agent, { prompt: '模拟慢速' })
    let ready = false
    const p = a.run(o, (e) => {
      if (e.type === 'progress') ready = true
    })
    await until(() => ready)
    await assert.rejects(a.run(o), /已在运行/)
    assert.equal(a.cancel(o.id), true)
    await assert.rejects(p, { name: 'AbortError' })
    assert.equal(a.cancel(o.id), false)
  })
  run('steer running task', async (a) => {
    const o = request(agent, { prompt: '模拟慢速' })
    let ready = false
    const p = a.run(o, (e) => {
      if (e.type === 'progress') ready = true
    })
    await until(() => ready)
    assert.equal(await a.handle('steer', { id: o.id, text: '新方向' }), true)
    assert.match((await p).text, /新方向/)
  })
  run(
    'quota failure maps to an actionable message',
    async (a) => await assert.rejects(a.run(request(agent, { prompt: '模拟错误' })), /额度/),
  )
  run(
    'empty completed reply is not success',
    async (a) => await assert.rejects(a.run(request(agent, { fault: 'empty' })), /完整回复/),
  )
  run(
    'abnormal exit is not success',
    async (a) => await assert.rejects(a.run(request(agent, { fault: 'crash' })), /失败/),
  )
  run('cancel before startup', async (a) => {
    const o = request(agent),
      p = a.run(o)
    a.cancel(o.id)
    await assert.rejects(p, { name: 'AbortError' })
  })
  run('long answer avoids duplicate text on completion', async (a) => {
    const run = await a.run(request(agent, { prompt: '长回复' }))
    assert.equal(run.text.match(/渲染测试/g).length, 400)
  })
}
for (const agent of ['codex', 'dsh']) {
  test(agent + ' / goal to completion', timeout, async (t) => {
    const events = [],
      r = await fixture(t).run(request(agent, { goal: '目标 1' }), (e) => events.push(e))
    assert.equal(r.goalStatus, 'complete')
    assert.doesNotMatch(r.text, /GOAL_DONE/)
    assert.deepEqual(
      events.filter((v) => v.type === 'goal').map((v) => v.status),
      ['active', 'complete'],
    )
  })
  for (const status of ['paused', 'cleared']) {
    test(agent + ' / goal ' + status, timeout, async (t) => {
      const a = fixture(t),
        o = request(agent, { goal: '目标 2', prompt: '模拟慢速' })
      let ready = false
      const task = a.run(o, (e) => {
        if (e.type === 'progress') ready = true
      })
      await until(() => ready)
      assert.equal(await a.handle('goal', { id: o.id, status }), true)
      assert.equal((await task).goalStatus, status)
    })
  }
}
for (const access of ['read', 'full', 'workspace']) {
  for (const agent of ['dsh', 'codex', 'claude', 'antigravity']) {
    test(agent + ' / launch parameters ' + access, () => {
      if (access === 'workspace' && !['codex', 'dsh'].includes(agent))
        return assert.throws(() => checkAccess(agent, access))
      const args = cliArgs(agent, { access }, 'sandbox.yml')
      assert.ok(args.length > 0 && terminalArgs(agent, access).length > 0)
      if (agent === 'claude') assert.equal(args.includes('bypassPermissions'), access === 'full')
      if (agent === 'antigravity')
        assert.equal(args.includes('--dangerously-skip-permissions'), access === 'full')
      if (agent === 'dsh') assert.deepEqual(args, ['acp', '--patch', 'sandbox.yml'])
      if (agent === 'codex') assert.deepEqual(args, ['app-server', '--listen', 'stdio://'])
    })
  }
}
test('Codex isolated tool script, dedupe & cross-session rejection', timeout, async (t) => {
  const a = fixture(t),
    calls = []
  const script = [
    { tool: 'lookup', arguments: { id: 'item' }, callId: 'once' },
    { tool: 'lookup', callId: 'once', expectFailure: true },
    { tool: 'lookup', foreign: true, expectFailure: true },
    { tool: 'delete', expectFailure: true },
    { tool: 'commit' },
    { text: '保存完成' },
  ]
  const r = await a.run(
    request('codex', {
      script,
      isolate: true,
      dynamicTools: [dyn('lookup'), dyn('commit')],
      onTool: async (name, args) => {
        calls.push({ name, args })
        return { ok: true }
      },
    }),
  )
  assert.equal(r.text, '保存完成')
  assert.equal(r.sessionId, undefined)
  assert.deepEqual(calls, [
    { name: 'lookup', args: { id: 'item' } },
    { name: 'commit', args: {} },
  ])
})
test('Codex rejects missing isolation acknowledgement before tools', timeout, async (t) => {
  let called = false
  await assert.rejects(
    fixture(t).run(
      request('codex', {
        fault: 'unsafe',
        isolate: true,
        script: [{ tool: 'op' }],
        dynamicTools: [dyn('op')],
        onTool: () => {
          called = true
        },
      }),
    ),
    /隔离/,
  )
  assert.equal(called, false)
})
test('Codex delta-only response', timeout, async (t) => {
  const r = await fixture(t).run(request('codex', { fault: 'deltaOnly', script: ['增', '量'] }))
  assert.equal(r.text, '增量')
})
test('Remote scope strips local memory, system, tools and history', (t) => {
  const data = request('codex', {
    host: { host: 'remote' },
    dynamicTools: [dyn('memory_search')],
    onTool: () => {},
    system: 'SECRET',
    history: [{ role: 'user', content: 'PRIVATE' }],
  })
  const v = validateOptions(data, { root: work(t), sandbox: true })
  assert.equal(v.onTool, undefined)
  assert.equal(v.dynamicTools.length, 0)
  assert.doesNotMatch(transcript(v) + v.system, /SECRET|PRIVATE/)
})
test('Remote Codex board capability grant only', timeout, async (t) => {
  const calls = []
  const r = await fixture(t).run(
    request('codex', {
      host: { host: 'node.example', cwd: '~/work' },
      remoteBoard: true,
      dynamicTools: [dyn('memory_search'), dyn('board_read')],
      onTool: (name) => {
        calls.push(name)
        return {}
      },
      script: [{ tool: 'board_read' }, { tool: 'memory_search', expectFailure: true }, { text: 'ok' }],
    }),
  )
  assert.equal(r.text, 'ok')
  assert.deepEqual(calls, ['board_read'])
})
test('Valid scoped MCP requests use a private stdio subprocess', timeout, async (t) => {
  const calls = []
  const b = await createToolBridge({
    tools: [dyn('read')],
    call: async (name, args) => {
      calls.push([name, args])
      return { success: true, text: '示例' }
    },
  })
  t.after(() => b.close())
  const s = b.claude.mcpServers.jarvis
  const child = spawn(s.command, s.args, {
    env: { ...agentEnvironment('claude', true, work(t)), ...s.env },
    stdio: ['pipe', 'pipe', 'ignore'],
  })
  t.after(() => child.kill())
  let output = ''
  child.stdout.setEncoding('utf8')
  child.stdout.on('data', (v) => {
    output += v
  })
  const closed = new Promise((resolve) => child.on('close', resolve))
  for (const [i, method] of ['initialize', 'tools/list', 'tools/call', 'other'].entries())
    child.stdin.write(JSON.stringify({ id: i, method, params: { name: 'read', arguments: {} } }) + '\n')
  child.stdin.end()
  assert.equal(await closed, 0)
  const rows = output
    .trim()
    .split('\n')
    .map((v) => JSON.parse(v))
  assert.deepEqual(rows[1].result.tools, [dyn('read')])
  assert.equal(rows[2].result.content[0].text, '示例')
  assert.equal(rows[3].error.code, -32601)
  assert.deepEqual(calls, [['read', {}]])
})
test('Synthetic catalog and desktop never launch production clients', async (t) => {
  const a = fixture(t),
    v = await a.handle('status')
  assert.equal(v.length, Object.keys(providers).length)
  assert.ok(v.every((x) => x.simulated && x.installed && !x.desktop))
  assert.deepEqual(await a.handle('desktop', { agent: 'codex' }), {
    opened: false,
    simulated: true,
    agent: 'codex',
  })
  await assert.rejects(a.handle('desktop', { agent: 'codex', host: { host: 'test' } }))
})
for (const [name, bad] of Object.entries({
  'bad agent': { agent: 'toString' },
  'unsupported orca': { agent: 'orca' },
  blank: { prompt: ' ' },
  'bad id': { id: '..\\' },
  'bad mode': { access: 'unknown' },
  'unknown model': { model: 'x --unsafe' },
  'privileged goal': { agent: 'claude', goal: 'test' },
  'remote dsh': { host: { host: 'host' }, agent: 'dsh' },
  'remote attachments': { host: { host: 'host' }, attachments: ['local'] },
  'isolated full': { isolate: true, access: 'full' },
  'isolated resume': { isolate: true, sessionId: 'old' },
  'bad tools': { dynamicTools: [dyn('x'), dyn('x')] },
  'bad history': { history: [{ role: 'tool', content: 'x' }] },
  'bad attachments': { attachments: ['relative.png'] },
  'isolated file': { isolate: true, attachments: [__filename] },
})) {
  test('Reject ' + name, (t) =>
    assert.throws(() => validateOptions(request('codex', bad), { root: work(t), sandbox: true })),
  )
}
for (const [i, h] of [
  {},
  { host: '-Fconfig' },
  { host: 'a b' },
  { host: 'localhost', port: 0 },
  { host: 'node', port: 65536 },
  { host: 'a', port: 2.4 },
  { host: 'a', user: '-o' },
  { host: 'a', user: 'a b' },
  { host: 'node', cwd: '../tmp' },
  { host: 'node', cwd: '/tmp\nls' },
  { host: 'node', identityFile: 'id' },
].entries())
  test('Invalid SSH parameters ' + i, () => assert.throws(() => remoteHost(h)))
test('SSH destination, quoting, host verification and no forwarding', () => {
  const { args } = sshCommand({ host: 'example', user: 'user', cwd: "~/I'm here", port: '2233' }, [
    'codex',
    'app-server',
  ])
  assert.ok(
    args.includes('StrictHostKeyChecking=yes') &&
      args.includes('ForwardAgent=no') &&
      args.includes('BatchMode=yes'),
  )
  assert.deepEqual(args.slice(-3, -1), ['--', 'example'])
  assert.match(args.at(-1), /HOME/)
  assert.ok(args.at(-1).includes("'\\''"))
})
test('ACP provider disambiguation', () => {
  const rows = [{ id: 'model', options: [{ value: '["a","m"]' }, { value: '["b","m"]' }] }]
  assert.equal(dshModel(rows, 'm'), null)
  assert.equal(dshModel(rows, 'b/m'), '["b","m"]')
})
test('DSH configured model and effort acknowledged', timeout, async (t) => {
  const a = fixture(t),
    r = await a.run(request('dsh', { model: 'deepseek/deepseek-chat', effort: 'high' }))
  assert.ok(r.text)
  await assert.rejects(a.run(request('dsh', { model: 'not-installed' })), /模型/)
})
test('Encoded display directives do not leak', () =>
  assert.equal(cleanMessage('前\uE200genui\uE202{"id":"x"}\uE201后'), '前后'))
test('Transcript avoids duplicate current prompt or replay over resume', () => {
  const row = request('codex', {
    prompt: 'go',
    history: [
      { role: 'assistant', content: 'old' },
      { role: 'user', content: 'go' },
    ],
  })
  assert.equal(transcript(row).match(/go/g).length, 1)
  assert.match(transcript(row), /old/)
  assert.equal(transcript({ ...row, sessionId: 'sid' }), 'go')
})
test('Attachment framing per protocol', async (t) => {
  const file = path.join(work(t), 'example.png')
  fs.writeFileSync(file, 'image')
  for (const agent of ['codex', 'claude', 'dsh']) {
    const row = request(agent, { attachments: [file] })
    const [, part] = await inputBlocks(row, false)
    assert.equal(part.type, agent === 'codex' ? 'localImage' : 'image')
    assert.equal((await inputBlocks(row, true)).length, 1)
  }
})
test('Shell lookup avoids relative or arbitrary working-directory binaries', (t) => {
  const root = work(t)
  assert.throws(() => safeCwd('relative', root, false))
  assert.equal(cliPath('codex', { HOME: root, PATH: '.' }), null)
  assert.throws(() => checkedId('__\\..'))
})
test('Sandbox environment strips secrets', (t) => {
  const env = agentEnvironment('codex', true, work(t))
  assert.equal(env.JARVIS_AGENT_FIXTURE, '1')
  assert.ok(!Object.keys(env).some((k) => /secret|KEY|TOKEN|PROXY/i.test(k)))
})
test('Matrix of ACP dropdown, boolean and multiple selections', () => {
  let evt, value
  const q = new Questions((e) => {
    evt = e
  })
  q.ask(
    'a',
    formFrom('elicitation/create', {
      mode: 'form',
      requestedSchema: {
        properties: {
          consent: { type: 'boolean' },
          name: { type: 'string' },
          selection: { type: 'array', items: { enum: ['A', 'B'] } },
        },
      },
    }),
    (v) => {
      value = v
    },
  )
  assert.throws(() =>
    q.answer({ requestId: evt.requestId, answers: { consent: 'No', name: 'name', selection: 'C' } }),
  )
  q.answer({ requestId: evt.requestId, answers: { consent: 'No', name: 'name', selection: ['A', 'B'] } })
  assert.deepEqual(value.content, { consent: false, name: 'name', selection: ['A', 'B'] })
})
for (const [raw, hint] of [
  ['401', '授权'],
  ['403', '权限'],
  ['quota', '额度'],
  ['429', '频率'],
  ['host key', '主机'],
  ['network', '网络'],
  ['cancel', '取消'],
  ['model', '模型'],
  ['stacktrace', '失败'],
]) {
  test('Error message ' + raw, () => {
    const clean = briefError(raw + ' secret-value')
    assert.ok(clean.includes(hint))
    assert.ok(!clean.includes('secret-value'))
  })
}
for (const address of [
  'http://example.org',
  'file:///tmp/test',
  'https://user@example.org',
  'https://example.org/?key=x',
  'https://example.org/#x',
]) {
  test('Reject ambiguous API address ' + address, () => assert.throws(() => endpoint(address)))
}
for (const agent of ['codex', 'claude', 'dsh']) {
  test('Credential boundary for ' + agent, () => {
    const c = buildConfig({ sandbox: true })
    const row = c.configure({ agent, apiKey: 'test-key', baseURL: 'http://127.0.0.1:9000/v1' })
    assert.equal(row.hasKey, true)
    assert.ok(!JSON.stringify(row).includes('test-key'))
    assert.throws(() => c.configure({ agent, baseURL: 'https://different.example' }))
    const args = [],
      env = {}
    applyConfig(c.read(agent), args, env)
    assert.ok(!args.includes('test-key'))
    assert.ok(Object.values(env).includes('test-key'))
    assert.equal(c.configure({ agent, baseURL: '', apiKey: '' }).hasKey, false)
  })
}
test('Terminal start, resize, Unicode, closed-session event suppression', async (t) => {
  let data,
    exit,
    disposals = 0
  const events = [],
    writes = [],
    sizes = []
  const a = fixture(t, {
    ptyModule: {
      spawn: (bin, args, options) => {
        if (process.platform === 'win32') {
          assert.match(bin, /powershell\.exe$/i)
          assert.ok(args.includes('-NoProfile'))
          assert.match(args.at(-1), /Jarvis test terminal/)
        } else {
          assert.equal(bin, process.execPath)
          assert.match(args[0], /agents-fixture/)
        }
        assert.equal(options.cols, 80)
        const dispose = () => disposals++
        return {
          onData: (fn) => {
            data = fn
            return { dispose }
          },
          onExit: (fn) => {
            exit = fn
            return { dispose }
          },
          write: (x) => writes.push(x),
          resize: (x, y) => sizes.push([x, y]),
          kill: dispose,
        }
      },
    },
    emit: (name, p) => events.push([name, p]),
  })
  const id = 'term'
  await a.handle('terminalStart', { id, cols: 80 })
  await assert.rejects(a.handle('terminalStart', { id }))
  await a.handle('terminalInput', { id, data: '示例' })
  await a.handle('terminalSize', { id, cols: 120, rows: 55 })
  assert.deepEqual(writes, ['示例'])
  assert.deepEqual(sizes, [[120, 55]])
  data('消息')
  assert.equal(await a.handle('terminalStop', { id }), true)
  data('late')
  exit({ exitCode: 0 })
  assert.equal(disposals, 3)
  assert.deepEqual(events, [['terminal', { id, type: 'data', data: '消息' }]])
  await assert.rejects(a.handle('terminalInput', { id, data: 'x' }))
})
for (const v of [0, 3.5, -1, 1001, '80', null])
  test('Terminal invalid dimension ' + String(v), () => assert.throws(() => dimension(v, 80, 1, 1000)))
async function until(fn) {
  const start = Date.now()
  while (!fn()) {
    if (Date.now() - start > 7000) throw Error('Timed out waiting for sample')
    await new Promise((r) => setTimeout(r, 10))
  }
}
test('Simultaneous questions display in order and never accept a hidden form', () => {
  const events = [],
    results = []
  const q = new Questions((e) => events.push(e))
  for (const key of ['one', 'two'])
    q.ask(key, formFrom('item/tool/requestUserInput', { questions: [{ id: key, question: key }] }), (value) =>
      results.push(value),
    )
  assert.equal(events.length, 1)
  assert.equal(q.answer({ requestId: q.pending.get('two').requestId, answers: { two: 'hidden' } }), false)
  q.answer({ requestId: events[0].requestId, answers: { one: 'A' } })
  assert.equal(events.at(-1).text, 'two')
  q.remove('two')
  assert.equal(events.at(-1).type, 'questionClosed')
  assert.equal(results.length, 1)
})
test('Agent SSH bootstraps one absolute working path inside the established session', () => {
  const cmd = sshCommand({ host: 'test.example', cwd: '~/项目' }, ['codex', 'app-server'], false, true)
  const remote = cmd.args.at(-1)
  assert.ok(remote.includes('JARVIS_CWD=') && remote.includes('"$PWD"') && remote.includes('"$HOME"'))
  assert.ok(!remote.includes(process.cwd()))
})
test('Unattended Codex CLI configuration only grants listed tools on transient MCP', () => {
  const { isolatedCommand } = require('../desktop/agents-isolated.cjs')
  const bridge = {
    claude: {
      mcpServers: {
        jarvis: {
          command: process.execPath,
          args: ['bridge.cjs'],
          env: { JARVIS_TOOL_PORT: '50', JARVIS_TOOL_TOKEN: 'test_token_value' },
        },
      },
    },
  }
  const s = isolatedCommand({ dynamicTools: [dyn('safe_lookup'), dyn('safe_receipt')] }, bridge)
  assert.deepEqual(
    s.args.filter((x) => x.includes('approval_mode')),
    [
      'mcp_servers.jarvis.tools.safe_lookup.approval_mode="approve"',
      'mcp_servers.jarvis.tools.safe_receipt.approval_mode="approve"',
    ],
  )
  for (const name of [
    'view_image',
    'shell_tool',
    'unified_exec',
    'multi_agent',
    'goals',
    'apps',
    'plugins',
    'hooks',
  ])
    assert.ok(s.args.includes('features.' + name + '=false'))
  assert.ok(s.args.includes('--ignore-user-config') && s.args.includes('read-only'))
  assert.equal(s.env.JARVIS_TOOL_TOKEN, 'test_token_value')
  assert.ok(!s.args.join(' ').includes('test_token_value'))
})
test('Image generation event accepts only in-scope files, deduplicates, blocks SSH', timeout, async (t) => {
  const root = fs.realpathSync(work(t)),
    base = path.join(root, 'Workspace')
  fs.mkdirSync(base)
  const good = path.join(base, '测试.png'),
    bad = path.join(root, 'private.png')
  fs.writeFileSync(good, 'fixture')
  fs.writeFileSync(bad, 'off scope')
  const a = createAgents({ root, sandbox: true })
  t.after(() => a.dispose())
  const script = [
    { image: bad },
    { image: good },
    { image: good },
    { image: 'file:///other.jpg' },
    { image: 'missing.png' },
    { text: 'ok' },
  ]
  const events = []
  await a.run(request('codex', { script }), (e) => events.push(e))
  await a.run(request('codex', { script, host: { host: 'test' } }), (e) => events.push(e))
  assert.deepEqual(
    events.filter((e) => e.type === 'attachment'),
    [{ type: 'attachment', file: fs.realpathSync(good) }],
  )
})
test('Generated media only authorizes the expected output subdirectory', (t) => {
  const { generatedPath } = require('../desktop/agents.cjs')
  const root = work(t),
    home = path.join(root, 'client'),
    workspace = path.join(root, 'work'),
    out = path.join(home, 'generated_images')
  fs.mkdirSync(workspace)
  fs.mkdirSync(out, { recursive: true })
  const image = path.join(out, 'abc.png'),
    other = path.join(home, 'abc.png')
  fs.writeFileSync(image, 'fixture')
  fs.writeFileSync(other, 'fixture')
  assert.equal(generatedPath(image, workspace, home), fs.realpathSync(image))
  assert.equal(generatedPath(other, workspace, home), null)
  assert.equal(generatedPath('//example.invalid/a.png', workspace, home), null)
})
for (const decision of ['allow', 'deny', 'cancel'])
  test('Schedule confirmation ' + decision, timeout, async (t) => {
    const a = fixture(t),
      calls = []
    const args = { at: '2030-12-28T00:00:00Z', prompt: 'Remember meeting' }
    const o = request('codex', {
      dynamicTools: [dyn('schedule_create')],
      onTool: (name, p) => {
        calls.push([name, p])
        return { ok: true }
      },
      script: [
        { tool: 'schedule_create', arguments: args, expectFailure: decision !== 'allow' },
        { text: 'done' },
      ],
    })
    let q
    const p = a.run(o, (e) => {
      if (e.type === 'question') q = e
    })
    await until(() => q)
    assert.ok(q.approval && q.text.includes(args.at) && q.text.includes(args.prompt))
    assert.equal(calls.length, 0)
    if (decision === 'cancel') {
      a.cancel(o.id)
      await assert.rejects(p, { name: 'AbortError' })
    } else {
      assert.equal(
        await a.handle('answer', { id: o.id, requestId: q.requestId, accept: decision === 'allow' }),
        true,
      )
      assert.equal((await p).text, 'done')
    }
    assert.equal(calls.length, decision === 'allow' ? 1 : 0)
  })
test('Explicit clear API key also detaches the former custom endpoint', () => {
  const c = buildConfig({ sandbox: true })
  c.configure({ agent: 'codex', baseURL: 'https://example.invalid/v1', apiKey: 'temporary' })
  const v = c.configure({ agent: 'codex', apiKey: '' })
  assert.equal(v.hasKey, false)
  assert.equal(v.baseURL, '')
})
test('Natural ConPTY exit releases worker and listeners without killing a recycled pid', async (t) => {
  let exit,
    closed = 0
  const events = []
  const release = () => {
    closed++
  }
  const a = fixture(t, {
    ptyModule: {
      spawn: () => ({
        _agent: {
          _useConpty: true,
          inSocket: { destroy: release },
          _conoutSocketWorker: { dispose: release },
        },
        onData: () => ({ dispose: release }),
        onExit: (fn) => {
          exit = fn
          return { dispose: release }
        },
        kill: () => {
          closed += 100
        },
      }),
    },
    emit: (name, p) => events.push(p),
  })
  await a.handle('terminalStart', { id: 'pty' })
  exit({ exitCode: 0 })
  exit({ exitCode: 0 })
  assert.equal(await a.handle('terminalStop', { id: 'pty' }), false)
  assert.equal(events.length, 1)
  assert.equal(events[0].type, 'exit')
  assert.equal(closed, 4)
})
