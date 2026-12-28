'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { createAgents } = require('../desktop/agents.cjs')
const { cliArgs } = require('../desktop/agents-platform.cjs')
const channel = require('../desktop/desktop-channel.cjs')

function fixture(t) {
  const root = fs.realpathSync(
    fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'native-channel-')),
  )
  const cwd = path.join(root, 'Workspace')
  fs.mkdirSync(cwd)
  const agents = createAgents({
    root,
    sandbox: true,
    getSecret: () => assert.fail('unexpected profile access'),
  })
  t.after(async () => {
    agents.dispose()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 20, retryDelay: 50 })
  })
  function request(agent, prompt = '继续上次的讨论') {
    return {
      agent,
      cwd,
      prompt,
      id: randomUUID(),
      access: 'read',
      native: (agent === 'dsh' ? 'session-' : '') + randomUUID(),
      ...(agent === 'dsh' ? { mode: 'read-only', model: 'demo/model' } : {}),
    }
  }
  return { root, cwd, agents, request }
}
const names = ['codex', 'dsh', 'antigravity', 'claude']
for (const agent of names) {
  test(
    agent + ' resumes the exact native session without Work history, tools, model or replay',
    async (t) => {
      const { agents, request } = fixture(t)
      const events = [],
        calls = []
      const options = request(agent)
      const forbidden = 'PRIVATE_WORK_CONTEXT'
      const o = {
        ...options,
        system: forbidden,
        history: [{ role: 'assistant', content: forbidden }],
        attachments: [forbidden],
        dynamicTools: [{ name: 'secret_tool', inputSchema: { type: 'object' } }],
        onTool: () => calls.push('called'),
        goal: forbidden,
      }
      assert.deepEqual(agents.nativeCapability(o), { canSend: true })
      const reply = await agents.nativeRun(o, (e) => events.push(e))
      assert.deepEqual(reply, { text: '已收到。' + o.prompt, sessionId: o.native })
      assert.deepEqual(
        events.filter((e) => e.type === 'session').map((e) => e.sessionId),
        [o.native],
      )
      assert.equal(
        events
          .filter((e) => e.type === 'delta')
          .map((e) => e.text)
          .join(''),
        reply.text,
      )
      assert.ok(!JSON.stringify(events).includes(forbidden))
      assert.deepEqual(calls, [])
      await assert.rejects(agents.run({ ...options, id: randomUUID(), sessionId: o.native }), /范围/)
      assert.equal((await agents.nativeRun({ ...options, id: randomUUID() })).sessionId, o.native)
    },
  )

  test(
    agent + ' answers a scoped question and refuses automatic approval even with full access',
    async (t) => {
      const { agents, request } = fixture(t)
      const o = request(agent, '模拟提问')
      let ready
      const question = new Promise((resolve) => {
        ready = resolve
      })
      const res = agents.nativeRun(o, (e) => {
        if (e.type === 'question') ready(e)
      })
      const ask = await question
      assert.equal(ask.approval, false)
      const data = { id: o.id, requestId: ask.requestId, answers: { [ask.questions[0].id]: '继续' } }
      assert.equal(await agents.handle('answer', { ...data, requestId: 'stale' }), false)
      assert.equal(await agents.handle('steer', { id: o.id, text: 'unexpected' }), false)
      assert.equal(await agents.handle('answer', data), true)
      assert.equal((await res).sessionId, o.native)
      assert.equal(await agents.handle('answer', data), false)
      const approvals = []
      await agents.nativeRun(
        { ...o, prompt: '模拟审批', access: 'full', mode: 'danger-full-access', id: randomUUID() },
        (e) => {
          if (e.type === 'question') {
            approvals.push(e)
            agents.cancel(o.id)
          }
        },
      )
      assert.equal(approvals.length, 0)
    },
  )

  test(agent + ' never starts a fresh chat on wrong identity, quota or disconnect', async (t) => {
    const { agents, request } = fixture(t)
    for (const [prompt, code] of [
      ['模拟身份错位', 'desktop_identity'],
      ['模拟错误', 'desktop_quota'],
      ['模拟断线', 'desktop_offline'],
    ]) {
      const options = request(agent, prompt),
        events = []
      await assert.rejects(
        agents.nativeRun(options, (e) => events.push(e)),
        { code, message: code },
      )
      assert.equal(events.filter((e) => e.type === 'session').length, code === 'desktop_identity' ? 0 : 1)
      assert.equal(agents.nativeCapability(options).canSend, true)
    }
  })
}

test('Native selection rejects malformed, remote, unsupported, missing, private, mismatched or managed records', async (t) => {
  const { agents, root, request } = fixture(t)
  const o = request('codex')
  const work = await agents.run({ agent: o.agent, id: randomUUID(), prompt: 'Jarvis chat' })
  for (const [p, reason] of [
    [{ agent: 'orca' }, 'desktop_unavailable'],
    [{ native: 'local_' + o.native }, 'desktop_identity'],
    [{ agent: 'dsh', mode: 'workspace-write' }, 'desktop_permission'],
    [{ agent: 'claude', access: 'workspace' }, 'desktop_permission'],
    [{ access: 'other' }, 'desktop_permission'],
    [{ host: { host: 'example.invalid' } }, 'desktop_context'],
    [{ cwd: path.join(root, 'missing') }, 'desktop_workspace'],
    [{ cwd: root }, 'desktop_workspace'],
    [{ cwd: path.join(root, 'agent-scopes') }, 'desktop_workspace'],
    [{ cwd: 'relative' }, 'desktop_workspace'],
    [{ native: work.sessionId }, 'desktop_managed'],
    [{ native: work.sessionId.toUpperCase() }, 'desktop_managed'],
    [{ provider: 'jarvis_api' }, 'desktop_identity'],
    [{ allowed: () => false }, 'desktop_permission'],
  ]) {
    assert.deepEqual(agents.nativeCapability({ ...o, ...p }), { canSend: false, reason })
    await assert.rejects(agents.nativeRun({ ...o, ...p }), { code: reason })
  }
  await assert.rejects(agents.handle('nativeRun', o))
  await assert.rejects(agents.run({ ...o, sessionId: o.native, native: true }), /范围/)
})

test('Concurrent sends, cancellation, revocation and later continuation share a native writer lock', async (t) => {
  const { agents, request } = fixture(t)
  const o = request('codex', '模拟慢速')
  let gotSession
  const ready = new Promise((resolve) => {
    gotSession = resolve
  })
  const waiting = agents.nativeRun(o, (e) => {
    if (e.type === 'session') gotSession()
  })
  const stopped = assert.rejects(waiting, { code: 'desktop_cancelled' })
  await ready
  assert.deepEqual(agents.nativeCapability(o), { canSend: false, reason: 'desktop_busy' })
  await assert.rejects(agents.nativeRun({ ...o, id: randomUUID() }), { code: 'desktop_busy' })
  assert.equal(agents.cancel(o.id), true)
  await stopped
  assert.equal(agents.cancel(o.id), false)
  assert.equal(agents.nativeCapability(o).canSend, true)
  let allowed = true
  await assert.rejects(
    agents.nativeRun({ ...o, id: randomUUID(), allowed: () => allowed }, (e) => {
      if (e.type === 'session') allowed = false
    }),
    { code: 'desktop_permission' },
  )
  allowed = true
  await assert.rejects(
    agents.nativeRun({ ...o, id: randomUUID(), prompt: '模拟提问', allowed: () => allowed }, (e) => {
      if (e.type === 'question') allowed = false
    }),
    { code: 'desktop_cancelled' },
  )
  assert.equal(
    (await agents.nativeRun({ ...o, id: randomUUID(), prompt: '重新连接' })).text,
    '已收到。重新连接',
  )
})

test('Codex lists only authenticated visible sessions and rejects stale cwd, subthreads and widened sandbox', async (t) => {
  const { cwd, root } = fixture(t)
  const o = { sessionId: randomUUID(), cwd, access: 'read', agent: 'codex' }
  const thread = {
    id: o.sessionId,
    cwd,
    source: 'vscode',
    originator: 'Codex Desktop',
    modelProvider: 'openai',
    ephemeral: false,
  }
  const response = { thread, modelProvider: 'openai', sandbox: { type: 'readOnly' }, approvalPolicy: 'never' }
  const calls = []
  const rpc = async (method, p) => {
    calls.push(method)
    assert.equal(p.currentAccountOnly, true)
    assert.equal(p.archived, false)
    assert.deepEqual(p.includedThreadIds, [o.sessionId])
    return p.cursor ? { data: [thread] } : { data: [], nextCursor: 'more' }
  }
  await channel.confirmCatalog({ o, rpc })
  assert.deepEqual(calls, ['thread/list', 'thread/list'])
  await assert.rejects(channel.confirmCatalog({ o, rpc: () => ({ data: [], nextCursor: 'repeat' }) }), {
    code: 'desktop_identity',
  })
  channel.confirmCodex(response, o)
  for (const bad of [
    { id: randomUUID() },
    { source: 'cli' },
    { modelProvider: 'other' },
    { originator: 'jarvis_windows' },
    { cwd: root },
    { status: { type: 'active' } },
    { canAcceptDirectInput: false },
    { ephemeral: true },
    { parentThreadId: 'parent' },
    { attachedToThreadId: 'other' },
  ])
    assert.throws(() => channel.confirmCodex({ ...response, thread: { ...thread, ...bad } }, o))
  for (const bad of [
    { modelProvider: 'other' },
    { cwd: root },
    { sandbox: { type: 'workspaceWrite' } },
    { sandbox: { type: 'readOnly', networkAccess: true } },
    { approvalPolicy: 'on-request' },
  ])
    assert.throws(() => channel.confirmCodex({ ...response, ...bad }, o))
})

test('ACP requires listing, never interprets another provider/model as the original, and rejects changed permissions', async (t) => {
  const { request } = fixture(t),
    row = request('dsh')
  const o = { ...row, sessionId: row.native }
  const model = (provider, name) => ({
    configOptions: [{ id: 'model', currentValue: JSON.stringify([provider, name]) }],
  })
  await assert.rejects(channel.confirmCatalog({ o }, {}), { code: 'desktop_unavailable' })
  channel.confirmACP(model('demo', 'model'), o)
  assert.throws(() => channel.confirmACP({ ...model('demo', 'model'), sessionId: '' }, o), {
    code: 'desktop_identity',
  })
  assert.throws(
    () => channel.confirmACP({ ...model('demo', 'model'), sandboxMode: 'danger-full-access' }, o),
    { code: 'desktop_permission' },
  )
  for (const other of [{}, model('demo', 'other'), model('other', 'model'), model('', 'demo/model')])
    assert.throws(() => channel.confirmACP(other, o), { code: 'desktop_model' })
})

test('Native CLI flags preserve the selected profile, explicitly resume and suppress Work overrides', () => {
  const sessionId = randomUUID(),
    cwd = path.resolve('test-profile')
  const env = channel.environment('claude', {
    CLAUDE_CONFIG_DIR: cwd,
    CODEX_HOME: cwd,
    ANTHROPIC_AUTH_TOKEN: 'sensitive',
    ANTHROPIC_BASE_URL: 'other',
    SSH_AUTH_SOCK: 'private',
    NODE_OPTIONS: 'unsafe',
  })
  assert.deepEqual({ ...env }, { CLAUDE_CONFIG_DIR: cwd })
  const claude = cliArgs('claude', { sessionId, access: 'full' }, null, 'empty.json', true)
  assert.equal(claude[claude.indexOf('--resume') + 1], sessionId)
  assert.ok(claude.includes('--strict-mcp-config'))
  assert.ok(!claude.includes('bypassPermissions'))
  const agy = cliArgs('antigravity', { access: 'read' }, null, null, true)
  assert.equal(agy[agy.indexOf('--app-data-dir') + 1], 'antigravity')
  assert.ok(agy.includes('--sandbox'))
  assert.ok(
    !cliArgs('antigravity', { access: 'full' }, null, null, true).includes('--dangerously-skip-permissions'),
  )
})
