'use strict'
// Independent integration suite for Home -> Work, using the production SQLite
// stores and chat service with isolated, protocol-faithful client processes.
// No account, network request, OS notification, SSH or real workspace.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const path = require('node:path')
const os = require('node:os')
const fs = require('node:fs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { createAgents } = require('../desktop/agents.cjs')
const teamNames = ['team_create', 'team_members', 'work_dispatch', 'work_result']
const timeout = { timeout: 25000 }
const tools = (kit) => kit.dynamicTools.map((x) => x.name)
const wait = async (f) => {
  const until = Date.now() + 12500
  while (!f()) {
    if (Date.now() >= until) throw Error('Team response did not settle')
    await new Promise((r) => setTimeout(r, 12))
  }
}
function harness(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-team-'))
  const store = createStore(root),
    notes = [],
    traces = [],
    runs = [],
    hooks = [],
    scripts = new Map()
  const emit = () => {}
  const core = createAgents({ root, sandbox: true, emit })
  const agents = {
    ...core,
    run: (o, publish) => {
      const run = {
        id: o.id,
        parent: store.chat(o.chatId).parent,
        chatId: o.chatId,
        work: o.work,
        agent: o.agent,
        access: o.access,
        scope: o.scope,
        isolate: o.isolate,
        prompt: o.prompt,
        attachments: o.attachments,
        history: o.history,
        dynamic: tools(o),
        host: o.host,
      }
      runs.push(run)
      const script = scripts.get(o.prompt)
      const original = o.onTool
      return core.run(
        {
          ...o,
          script,
          onTool: original
            ? async (name, args) => {
                const value = await original(name, args)
                traces.push({ id: o.id, chatId: o.chatId, name, value })
                return value
              }
            : undefined,
        },
        publish,
      )
    },
  }
  let chats
  const connectors = { handle: async () => [], observe: (name, p) => hooks.push({ name, ...p }) }
  const life = createLife({
    root,
    sandbox: true,
    connectors,
    emit,
    agents,
    dispatch: (p) => chats.dispatch(p),
  })
  chats = createChats({
    root,
    sandbox: true,
    store,
    life,
    connectors,
    emit,
    agents,
    notify: (n) => notes.push(n),
  })
  t.after(async () => {
    for (const r of chats.running.values()) agents.cancel(r.m.id)
    await wait(() => chats.running.size === 0)
    core.dispose()
    life.dispose()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 14, retryDelay: 100 })
  })
  const home = (title) => chats.create({ title, agent: 'codex', access: 'read', scope: 'all' })
  const kit = (id) => chats.tools(store.chat(typeof id === 'string' ? id : id.id))
  const invoke = (id, name, args = {}) => kit(id).onTool(name, args)
  const team = (parent, title = 'Test group') => invoke(parent, 'team_create', { title })
  const launch = async (parent, fields = {}) => {
    const result = await invoke(parent, 'work_dispatch', {
      title: 'Reporter',
      agent: 'codex',
      prompt: 'Verified test brief',
      ...fields,
    })
    assert.ok(result.chatId, 'Dispatch must return a stable chatId')
    return store.chat(result.chatId)
  }
  const finish = async (child) => {
    await wait(() => !chats.running.has(child.id))
    return store.history(child.id)
  }
  const report = (owner, child) => invoke(owner, 'work_result', { id: child.id })
  const members = async (owner) => {
    const r = await invoke(owner, 'team_members')
    assert.ok(Array.isArray(r.members), 'Expected a members list')
    return r.members
  }
  return {
    root,
    store,
    life,
    chats,
    agents,
    notes,
    traces,
    runs,
    hooks,
    scripts,
    home,
    kit,
    invoke,
    team,
    launch,
    finish,
    report,
    members,
  }
}

test('Home advertises exact team operations, Work cannot create or dispatch teams', timeout, (t) => {
  const { home, kit, chats } = harness(t)
  const h = home('Main'),
    a = kit(h)
  for (const name of teamNames) {
    const tool = a.dynamicTools.find((t) => t.name === name)
    assert.ok(tool, name + ' must be discoverable')
    assert.equal(tool.inputSchema.type, 'object')
    assert.equal(tool.inputSchema.additionalProperties, false)
  }
  for (const scope of ['none', 'work', 'combined']) {
    const child = chats.create({ work: true, scope })
    assert.ok(teamNames.every((n) => !tools(kit(child)).includes(n)))
  }
})
test(
  'Main chat performs team_create through Codex dynamic tools and gets a board identifier',
  timeout,
  async (t) => {
    const { home, scripts, chats, traces, hooks } = harness(t),
      owner = home('Dispatcher')
    const prompt = 'Create a project group'
    scripts.set(prompt, [
      { tool: 'team_create', arguments: { title: 'Prototype review' } },
      { text: 'Board ready' },
    ])
    const reply = await chats.dispatch({ chatId: owner.id, prompt })
    assert.equal(reply.text, 'Board ready')
    const row = traces.find((e) => e.name === 'team_create' && e.chatId === owner.id)
    assert.ok(row?.value?.id)
    assert.equal(row.value.title, 'Prototype review')
    assert.ok(
      hooks.some((e) => e.name === 'home.tool.started') && hooks.some((e) => e.name === 'home.tool.finished'),
    )
    assert.ok((await chats.handle('list')).boards.some((b) => b.id === row.value.id))
  },
)
test('A Home agent cannot add a member to a different Home owner’s board', timeout, async (t) => {
  const { home, team, launch, store } = harness(t)
  const a = home('A'),
    b = home('B'),
    board = await team(a)
  const before = store.list().length
  await assert.rejects(launch(b, { board: board.id }))
  assert.equal(store.list().length, before)
})
test('Explicit membership allows dispatch without transferring parental rights', timeout, async (t) => {
  const { home, team, launch, chats, finish, report } = harness(t)
  const a = home('A'),
    b = home('B'),
    board = await team(a)
  chats.edit(b.id, { board: board.id })
  const child = await launch(b, { board: board.id })
  await finish(child)
  assert.equal(child.parent, b.id)
  await assert.rejects(report(a, child))
  const r = await report(b, child)
  assert.equal(r.running, false)
})
test('Dispatching to an unknown board creates no orphan chat', timeout, async (t) => {
  const { home, launch, store } = harness(t)
  const owner = home('A'),
    before = store.list().length
  await assert.rejects(launch(owner, { board: randomUUID() }))
  assert.equal(store.list().length, before)
})
for (const [field, value] of [
  ['agent', 'unknown'],
  ['prompt', '   '],
  ['title', ''],
]) {
  test('Invalid Work dispatch ' + field + ' is rejected before creating any record', timeout, async (t) => {
    const { home, launch, runs, store } = harness(t)
    const owner = home('A'),
      before = store.list().length
    await assert.rejects(launch(owner, { [field]: value }))
    assert.equal(runs.length, 0)
    assert.equal(store.list().length, before)
  })
}
for (const agent of ['codex', 'claude', 'dsh', 'antigravity']) {
  test(
    'Isolated ' + agent + ' receives only the explicit Work brief and authorized board tools',
    timeout,
    async (t) => {
      const { home, team, launch, finish, runs, life, store, kit } = harness(t)
      const owner = home('Sensitive parent')
      const marker = 'PRIVATE_' + randomUUID()
      await life.handle('memory.save', { title: marker, body: marker, isPrivate: true })
      store.message({ id: randomUUID(), chatId: owner.id, role: 'user', content: marker, at: Date.now() })
      const board = await team(owner)
      const c = await launch(owner, {
        agent,
        board: board.id,
        title: 'Worker ' + agent,
        prompt: 'Public task ' + agent,
      })
      const rows = await finish(c)
      assert.equal(c.scope, 'none')
      assert.equal(c.access, 'read')
      assert.equal(c.parent, owner.id)
      assert.equal(c.board, board.id)
      assert.equal(c.work, true)
      assert.equal(c.agent, agent)
      const run = runs.find((r) => r.chatId === c.id)
      assert.equal(run.prompt, 'Public task ' + agent)
      assert.equal(run.access, 'read')
      assert.deepEqual(run.history, [])
      assert.deepEqual(run.attachments, [])
      assert.equal(run.scope, 'none')
      assert.ok(!run.host)
      assert.ok(!JSON.stringify([run, rows]).includes(marker))
      assert.deepEqual(tools(kit(c)).sort(), ['board_post', 'board_read'])
      assert.equal(rows.length, 2)
      assert.equal(rows[0].role, 'user')
      assert.equal(rows[1].role, 'assistant')
      assert.ok(!rows[1].error)
    },
  )
}
test(
  'Boardless child has no retrieval, management, sibling dispatch or inherited attachments',
  timeout,
  async (t) => {
    const { home, launch, finish, kit, invoke } = harness(t),
      owner = home('Parent')
    const child = await launch(owner)
    await finish(child)
    assert.deepEqual(tools(kit(child)), [])
    for (const name of [
      ...teamNames,
      'board_post',
      'board_read',
      'memory_lookup',
      'memory_create',
      'schedule_create',
    ])
      await assert.rejects(invoke(child, name, { title: 'No grant', prompt: 'No grant', id: owner.id }))
  },
)
test('Work members read and post only in the assigned group', timeout, async (t) => {
  const { home, team, launch, finish, invoke } = harness(t),
    owner = home('Dispatcher')
  const a = await team(owner, 'A'),
    b = await team(owner, 'B')
  const [one, two, elsewhere] = await Promise.all([
    launch(owner, { board: a.id, title: 'Reviewer' }),
    launch(owner, { board: a.id, title: 'Owner' }),
    launch(owner, { board: b.id, title: 'Reviewer' }),
  ])
  await Promise.all([one, two, elsewhere].map(finish))
  await invoke(one, 'board_post', { text: 'A-only update' })
  const same = await invoke(two, 'board_read'),
    other = await invoke(elsewhere, 'board_read')
  assert.equal(same.id, a.id)
  assert.equal(other.id, b.id)
  assert.ok(same.posts.some((p) => p.text === 'A-only update' && p.author === 'Reviewer'))
  assert.ok(!JSON.stringify(other).includes('A-only update'))
})
test('Work result is visible to its exact parent, not another owner or a sibling', timeout, async (t) => {
  const { home, launch, finish, report } = harness(t)
  const a = home('Main'),
    b = home('Main'),
    child = await launch(a),
    sibling = await launch(a)
  await Promise.all([child, sibling].map(finish))
  await assert.rejects(report(b, child))
  await assert.rejects(report(sibling, child))
  const r = await report(a, child)
  assert.equal(r.running, false)
  assert.match(r.latest, /Verified test brief/)
})
test(
  'Main can list only its own child metadata even when another parent shares the board',
  timeout,
  async (t) => {
    const { home, team, launch, finish, members, chats } = harness(t)
    const a = home('A'),
      b = home('B'),
      group = await team(a)
    chats.edit(b.id, { board: group.id })
    const c = await launch(a, { title: 'Same name', board: group.id, prompt: 'Known brief' })
    const d = await launch(b, { title: 'Same name', board: group.id, prompt: 'Unrelated brief' })
    await Promise.all([c, d].map(finish))
    chats.edit(c.id, { draft: 'Sensitive not-yet-sent material' })
    const all = await members(a)
    assert.equal(all.length, 1)
    assert.equal(all[0].id, c.id)
    assert.equal(all[0].title, 'Same name')
    assert.equal(all[0].agent, c.agent)
    for (const key of ['host', 'cwd', 'sessionId', 'history', 'draft', 'draftAttachments', 'queue'])
      assert.ok(!Object.hasOwn(all[0], key))
    assert.doesNotMatch(JSON.stringify(all), /Unrelated brief|Sensitive not-yet/)
    assert.equal((await members(b))[0].id, d.id)
  },
)
test(
  'A dispatched child remains a normal chat; later private follow-ups never replace its original result',
  timeout,
  async (t) => {
    const { home, launch, finish, report, chats, notes } = harness(t)
    const a = home('A'),
      c = await launch(a, { prompt: 'Task A' })
    await finish(c)
    const baseline = await report(a, c)
    assert.match(baseline.latest, /Task A/)
    await chats.dispatch({ chatId: c.id, prompt: 'Separate sensitive follow-up' })
    const r = await report(a, c)
    assert.equal(r.latest, baseline.latest)
    assert.doesNotMatch(JSON.stringify(r), /sensitive follow-up/)
    assert.equal(
      notes.filter((v) => v.childId === c.id && v.chatId === a.id).length,
      1,
      'One notification per original assignment',
    )
  },
)
test(
  'Successful worker completion leaves a parent notification and preserves the child destination',
  timeout,
  async (t) => {
    const { home, launch, finish, notes } = harness(t),
      owner = home('Main')
    const child = await launch(owner)
    await finish(child)
    assert.equal(notes.filter((v) => v.chatId === owner.id && v.childId === child.id).length, 1)
    assert.equal(notes.filter((v) => v.chatId === child.id).length, 1)
  },
)
test(
  'Four simultaneous children have independent status and results, without overwriting a busy parent',
  timeout,
  async (t) => {
    const { home, team, launch, finish, report, store, chats, notes, scripts } = harness(t)
    const owner = home('Coordinator'),
      board = await team(owner)
    const prompt = 'Continue working'
    scripts.set(prompt, [{ wait: 600 }, { text: 'Original parent answer' }])
    const parentRun = chats.dispatch({ chatId: owner.id, prompt })
    const children = await Promise.all(
      ['codex', 'claude', 'dsh', 'antigravity'].map((agent, i) =>
        launch(owner, { title: 'Worker ' + i, agent, board: board.id, prompt: 'Brief ' + i }),
      ),
    )
    const tasks = children.map(finish)
    await Promise.all([parentRun, ...tasks])
    for (const [i, c] of children.entries()) {
      assert.match((await report(owner, c)).latest, new RegExp('Brief ' + i))
      assert.equal(notes.filter((v) => v.chatId === owner.id && v.childId === c.id).length, 1)
    }
    const rows = store.history(owner.id)
    assert.equal(rows.filter((r) => r.content === 'Original parent answer').length, 1)
    assert.ok(rows.every((r) => !r.running))
  },
)
test('A pending child cannot move to a different board before completion', timeout, async (t) => {
  const { home, team, launch, finish, report, chats } = harness(t)
  const owner = home('Main'),
    one = await team(owner, 'One'),
    two = await team(owner, 'Two')
  const child = await launch(owner, { prompt: '模拟提问', board: one.id })
  await wait(() => chats.running.get(child.id)?.m.question)
  assert.equal((await report(owner, child)).running, true)
  assert.throws(() => chats.edit(child.id, { board: two.id }))
  const msg = chats.running.get(child.id).m
  await chats.handle('answer', {
    id: msg.id,
    chatId: child.id,
    requestId: msg.question.requestId,
    answers: { [msg.question.questions[0].id]: '继续' },
  })
  await finish(child)
  assert.equal((await report(owner, child)).running, false)
})
for (const scenario of ['failed', 'cancelled']) {
  test('Main receives an explicit ' + scenario + ' receipt for the original dispatch', timeout, async (t) => {
    const { home, launch, finish, report, chats, notes } = harness(t),
      owner = home('Parent')
    const child = await launch(owner, { prompt: scenario === 'failed' ? '模拟错误' : '模拟慢速' })
    if (scenario === 'cancelled') {
      const m = chats.running.get(child.id).m
      await chats.handle('stop', { chatId: child.id, id: m.id })
    }
    const rows = await finish(child)
    assert.ok(rows.at(-1).error)
    const result = await report(owner, child)
    assert.equal(result.running, false)
    assert.ok(
      result.error || ['failed', 'stopped', 'cancelled', 'canceled'].includes(result.status),
      'Missing failure status',
    )
    assert.ok(notes.some((n) => n.chatId === owner.id && n.childId === child.id))
  })
}
test('Mobile and scheduled messages do not inherit Home dispatch authority', timeout, async (t) => {
  const { home, chats, runs } = harness(t)
  const original = home('Main')
  await chats.dispatch({ chatId: original.id, mobile: true, prompt: 'Mobile' })
  await chats.dispatch({ chatId: original.id, scheduleId: randomUUID(), prompt: 'Scheduled' })
  for (const run of runs) {
    assert.equal(run.isolate, true)
    assert.equal(run.scope, 'none')
    assert.deepEqual(run.dynamic, [])
    assert.deepEqual(run.history, [])
  }
})
test(
  'Removing a child keeps neither a stale member nor a reusable work_result handle',
  timeout,
  async (t) => {
    const { home, launch, finish, chats, members, report } = harness(t),
      owner = home('A')
    const c = await launch(owner)
    await finish(c)
    await chats.handle('remove', { id: c.id })
    await assert.rejects(report(owner, c))
    assert.equal((await members(owner)).length, 0)
  },
)
test(
  'Real parent tool request launches a second process and returns to the requesting chat',
  timeout,
  async (t) => {
    const { home, chats, runs, traces, scripts, finish, store, notes, hooks } = harness(t)
    const owner = home('Main')
    scripts.set('Delegate one task', [
      { tool: 'work_dispatch', arguments: { agent: 'claude', title: 'Inspector', prompt: 'Isolated child' } },
      { text: 'Sent to worker' },
    ])
    const primary = await chats.dispatch({ chatId: owner.id, prompt: 'Delegate one task' })
    assert.equal(primary.text, 'Sent to worker')
    const result = traces.find((r) => r.name === 'work_dispatch')
    assert.equal(result.chatId, owner.id)
    const worker = store.chat(result.value.chatId)
    await finish(worker)
    assert.equal(runs.length, 2)
    assert.equal(runs[1].agent, 'claude')
    assert.ok(notes.some((v) => v.chatId === owner.id && v.childId === worker.id))
    assert.ok(hooks.some((e) => e.name === 'work.before_dispatch' && e.chatId === worker.id))
    assert.ok(hooks.some((e) => e.name === 'work.after_result' && e.chatId === worker.id && !e.failed))
  },
)
test('Work targets list only authorized groups and redact local identity paths', timeout, async (t) => {
  const { home, team, invoke, store, root } = harness(t)
  const a = home('A'),
    b = home('B'),
    own = await team(a, 'A group'),
    other = await team(b, 'B group')
  store.put('settings', {
    hosts: [
      {
        host: 'test.invalid',
        user: 'test',
        port: 2222,
        cwd: '~/project',
        identityFile: path.join(root, 'NOT_SHARED.key'),
      },
    ],
  })
  const v = await invoke(a, 'work_targets')
  assert.equal(v.servers.length, 1)
  assert.ok(v.servers[0].id)
  assert.ok(v.teams.some((r) => r.id === own.id))
  assert.ok(!v.teams.some((r) => r.id === other.id))
  assert.doesNotMatch(JSON.stringify(v), /NOT_SHARED|identityFile|ownerParent/)
})
test(
  'Unknown or removed servers and unsupported remote DSH do not start a local process',
  timeout,
  async (t) => {
    const { home, store, runs, invoke, launch } = harness(t)
    const p = home('A')
    store.put('settings', { hosts: [{ host: 'test.invalid', user: 'qa', cwd: '/srv', port: 22 }] })
    const server_id = (await invoke(p, 'work_targets')).servers[0].id
    await assert.rejects(launch(p, { agent: 'dsh', server_id }))
    store.put('settings', { hosts: [] })
    await assert.rejects(launch(p, { server_id }))
    assert.equal(runs.length, 0)
  },
)
test('Remote Codex in QA may access its board only; no inherited memory access', timeout, async (t) => {
  const { home, store, invoke, team, launch, finish, report, scripts } = harness(t)
  const p = home('A'),
    group = await team(p)
  store.put('settings', { hosts: [{ host: 'host.invalid', user: 'qa', cwd: '~/project', port: 22 }] })
  const server_id = (await invoke(p, 'work_targets')).servers[0].id
  const prompt = 'Board-only test'
  scripts.set(prompt, [
    { tool: 'board_read', arguments: {} },
    { tool: 'board_post', arguments: { text: 'Remote summary' } },
    { tool: 'memory_lookup', arguments: {}, expectFailure: true },
    { tool: 'work_targets', arguments: {}, expectFailure: true },
    { text: 'Verified' },
  ])
  const c = await launch(p, { agent: 'codex', server_id, board: group.id, prompt })
  await finish(c)
  assert.equal(c.host.host, 'host.invalid')
  assert.equal(c.scope, 'none')
  assert.equal(c.access, 'read')
  assert.equal((await report(p, c)).latest, 'Verified')
  assert.deepEqual(
    (await invoke(c, 'board_read')).posts.map((r) => r.text),
    ['Remote summary'],
  )
})
test(
  'A branch is not an original assignment and cannot be queried with parent credentials',
  timeout,
  async (t) => {
    const { home, chats, launch, finish, members, report } = harness(t)
    const parent = home('Main'),
      c = await launch(parent),
      rows = await finish(c)
    const branch = await chats.handle('branch', { id: c.id, seq: rows.at(-1).seq })
    assert.ok(!branch.parent && !branch.assignment)
    await assert.rejects(report(parent, branch))
    assert.deepEqual(
      (await members(parent)).map((m) => m.id),
      [c.id],
    )
  },
)
test('Assignment result survives independent storage reopen and child rename', timeout, async (t) => {
  const { home, launch, finish, root, chats, agents, life, store } = harness(t),
    owner = home('Coordinator')
  const c = await launch(owner, { prompt: 'Original record' })
  await finish(c)
  chats.edit(c.id, { title: 'Renamed' })
  await chats.dispatch({ chatId: c.id, prompt: 'Follow-up should remain private' })
  const reopened = createStore(root)
  try {
    const second = createChats({
      store: reopened,
      agents,
      life,
      connectors: {},
      root,
      sandbox: true,
      notify: () => {},
      emit: () => {},
    })
    const kit = second.tools(reopened.chat(owner.id))
    const result = await kit.onTool('work_result', { id: c.id })
    assert.match(result.latest, /Original record/)
    assert.doesNotMatch(result.latest, /Follow-up/)
    const { members } = await kit.onTool('team_members')
    assert.equal(members[0].title, 'Renamed')
    assert.equal(store.history(c.id).length, 4)
  } finally {
    reopened.close()
  }
})
for (const action of ['approve', 'decline', 'cancel', 'forget'])
  test('Explicit remote handoff confirmation · ' + action, timeout, async (t) => {
    const { home, team, invoke, chats, store, scripts, finish, members, runs } = harness(t)
    const parent = home('Coordinator'),
      board = await team(parent)
    store.put('settings', { hosts: [{ host: 'qa.invalid', user: 'worker', port: 2200, cwd: '~/team' }] })
    const server_id = (await invoke(parent, 'work_targets')).servers[0].id
    const prompt = 'Use the specified server'
    scripts.set(prompt, [
      {
        tool: 'work_dispatch',
        arguments: {
          agent: 'codex',
          server_id,
          board: board.id,
          prompt: 'Approved remote task',
          title: 'QA remote',
        },
        expectFailure: action !== 'approve',
      },
      { text: 'Request settled' },
    ])
    const turn = chats.dispatch({ chatId: parent.id, prompt })
    await wait(() => chats.running.get(parent.id)?.m.question)
    const message = chats.running.get(parent.id).m,
      question = message.question
    assert.equal(question.approval, true)
    for (const detail of [
      'worker@qa.invalid',
      '2200',
      '~/team',
      'QA remote',
      'Approved remote task',
      board.id,
    ])
      assert.ok(question.text.includes(detail))
    assert.equal(runs.length, 1, 'No child before consent')
    assert.equal((await members(parent)).length, 0)
    if (action === 'cancel') {
      assert.ok(await chats.handle('stop', { chatId: parent.id, id: message.id }))
      await assert.rejects(turn)
    } else {
      if (action === 'forget') store.put('settings', { hosts: [] })
      const approval = {
        chatId: parent.id,
        id: message.id,
        requestId: question.requestId,
        accept: action !== 'decline',
      }
      assert.equal(await chats.handle('answer', approval), true)
      await turn
    }
    const children = await members(parent)
    if (action === 'approve') {
      assert.equal(children.length, 1)
      const c = store.chat(children[0].id)
      assert.equal(c.host.host, 'qa.invalid')
      assert.equal(c.scope, 'none')
      assert.equal(c.access, 'read')
      await finish(c)
    } else {
      assert.equal(children.length, 0)
      assert.equal(runs.length, 1)
    }
  })
test(
  'Public chat commands cannot assign a parent, take ownership or replace a completed receipt',
  timeout,
  async (t) => {
    const { home, chats, store, launch, finish, report } = harness(t),
      owner = home('Coordinator')
    const independent = await chats.handle('create', { work: true, parent: owner.id, title: 'Ordinary chat' })
    assert.ok(!independent.parent)
    const board = await chats.handle('board', { ownerParent: owner.id, title: 'User board' })
    assert.ok(!board.ownerParent)
    const c = await launch(owner, { prompt: 'Original assignment' })
    await finish(c)
    const original = store.chat(c.id).assignment
    await chats.handle('send', { chatId: c.id, prompt: 'Later question', assignment: true })
    await finish(c)
    assert.equal(store.chat(c.id).assignment, original)
    assert.match((await report(owner, c)).latest, /Original assignment/)
  },
)
test('No notification is sent to a deleted parent, while its child can still finish', timeout, async (t) => {
  const { home, launch, finish, chats, notes } = harness(t)
  const parent = home('Owner'),
    child = await launch(parent, { prompt: '模拟提问' })
  await wait(() => chats.running.get(child.id)?.m.question)
  const m = chats.running.get(child.id).m
  await chats.handle('remove', { id: parent.id })
  assert.ok(
    await chats.handle('answer', {
      id: m.id,
      chatId: child.id,
      requestId: m.question.requestId,
      accept: false,
    }),
  )
  await finish(child)
  assert.ok(!notes.some((n) => n.chatId === parent.id))
  assert.ok(notes.some((n) => n.chatId === child.id))
})
