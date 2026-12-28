'use strict'
const test = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const path = require('node:path')
const os = require('node:os')
const fs = require('node:fs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createAgents } = require('../desktop/agents.cjs')

function fixture(t, processApproval = false) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-groups-'))
  const calls = [],
    changes = [],
    scripts = []
  const core = processApproval ? createAgents({ root, sandbox: true, emit() {} }) : null
  const agents = {
    run(options, event) {
      calls.push(options)
      if (core && !options.work) return core.run({ ...options, script: scripts.shift() }, event)
      return Promise.resolve({ text: 'QA answer' })
    },
    cancel: (id) => core?.cancel(id),
    handle: (method, args) => core?.handle(method, args),
  }
  const f = { root, calls, changes, scripts }
  f.init = () => {
    f.store = createStore(root)
    f.chats = createChats({
      root,
      store: f.store,
      sandbox: true,
      agents,
      life: { tools: () => ({ dynamicTools: [] }) },
      connectors: { observe() {}, handle: async () => {} },
      emit: (topic) => changes.push(topic),
    })
  }
  f.init()
  f.reopen = () => {
    f.store.close()
    f.init()
  }
  t.after(async () => {
    core?.dispose()
    f.store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 12, retryDelay: 80 })
  })
  f.home = () => f.chats.create({ title: 'Coordinator' })
  f.invoke = (c, key, args) => f.chats.tools(f.store.chat(c.id)).onTool(key, args)
  f.team = (c, args) => f.invoke(c, 'work_team', args)
  f.request = (c, action, fields = {}) => f.team(c, { action, request_id: randomUUID(), ...fields })
  f.dispatch = (owner, m, team, fields = {}) =>
    f.invoke(owner, 'work_dispatch', {
      member: m.id,
      title: m.name,
      agent: m.agent,
      board: team.id,
      prompt: 'QA explicit',
      ...fields,
    })
  return f
}
const remote = () => ({
  host: 'example.invalid',
  user: 'worker',
  port: 2222,
  cwd: '~/qa',
  identityFile: path.resolve('QA-KEY-NEVER-READ'),
})
const waitUntil = async (condition) => {
  for (let i = 0; i < 500; i++) {
    if (condition()) return
    await new Promise((resolve) => setTimeout(resolve, 12))
  }
  assert.fail('Timed out waiting for the QA agent')
}
test('Home creates four providers and a saved remote seat without executing, publishing or leaking private fields', async (t) => {
  const f = fixture(t),
    owner = f.home()
  f.store.put('settings', { hosts: [remote()] })
  const server_id = (await f.invoke(owner, 'work_targets')).servers[0].id
  const args = {
    action: 'create',
    request_id: 'stable',
    name: 'Delivery',
    board_title: 'Coordination',
    sections: ['Decisions', 'Risks'],
    members: [
      { display_name: 'Lead', agent: 'codex' },
      { provider: 'claude', memory_scope: 'work' },
      { agent: 'dsh' },
      { agent: 'antigravity' },
      { agent: 'codex', server_id, display_name: 'QA remote' },
    ],
  }
  const initial = f.changes.length
  const group = await f.team(owner, args)
  assert.equal(f.changes.length - initial, 1)
  assert.equal(f.calls.length, 0)
  assert.equal(group.name, args.name)
  assert.equal(group.members.length, 5)
  assert.equal(group.boards[0].title, args.board_title)
  assert.deepEqual(group.boards[0].sections, args.sections)
  assert.doesNotMatch(JSON.stringify(group), /QA-KEY-NEVER-READ|identityFile|draft|ownerParent/)
  assert.deepEqual((await f.invoke(owner, 'team_members')).members, [])
  for (const m of group.members) {
    const child = f.store.chat(m.id)
    assert.equal(child.board, group.id)
    assert.equal(child.parent, owner.id)
    assert.equal(child.access, 'read')
    assert.equal(child.scope, m.agent === 'claude' ? 'work' : 'none')
    assert.equal(f.store.history(m.id).length, 0)
    assert.equal(child.assignment, undefined)
    assert.ok(!f.chats.tools(child).dynamicTools.some((tool) => tool.name === 'work_team'))
  }
  const replay = await f.team(owner, { members: args.members, ...args })
  assert.equal(replay.replayed, true)
  assert.equal(replay.id, group.id)
  assert.equal((await f.chats.handle('list')).items.length, 6)
  assert.equal((await f.chats.handle('list')).boards.length, 1)
  await assert.rejects(f.team(owner, { ...args, name: 'Other' }), /request_id_conflict/)
  f.reopen()
  const repeated = await f.team(owner, args)
  assert.equal(repeated.replayed, true)
  assert.equal(repeated.id, group.id)
  assert.equal(f.store.list().length, 6)
})
test('atomic failures do not consume the ID or publish half-created members', async (t) => {
  const f = fixture(t),
    owner = f.home(),
    events = f.changes.length
  const args = { action: 'create', request_id: 'new', name: 'QA' }
  for (const invalid of [
    { agent: 'orca' },
    { access: 'full' },
    { host: { host: 'fake' } },
    { server_id: 'unknown' },
    { target_id: 'unknown' },
    { kind: 'remote_ssh' },
    { directory: path.resolve('not-authorized') },
    { memory_scope: 'all' },
    { prompt: 'no implicit task' },
    null,
  ]) {
    await assert.rejects(f.team(owner, { ...args, members: [{ agent: 'codex' }, invalid] }))
  }
  for (const patch of [
    { request_id: '' },
    { request_id: 'x'.repeat(129) },
    { members: Array(25).fill({}) },
    { sections: Array(65).fill('slot') },
    { sections: ['a', ' a '] },
    { name: '\n' },
    { name: 'QA\u202e spoof' },
  ])
    await assert.rejects(f.team(owner, { ...args, ...patch }))
  assert.equal(f.store.list().length, 1)
  assert.deepEqual(f.store.get('boards', []), [])
  assert.equal(f.changes.length, events)
  const group = await f.team(owner, { ...args, members: Array(24).fill({}) })
  assert.equal(group.members.length, 24)
  await assert.rejects(f.request(owner, 'add_member', { team: group.id }), /capacity/)
  assert.equal(f.calls.length, 0)
})
test('Home can manage primary and extra boards immediately; section posts are scoped and metadata cannot change ownership', async (t) => {
  const f = fixture(t),
    owner = f.home(),
    other = f.home()
  const active = f.chats.tools(owner)
  const group = await active.onTool('work_team', {
    action: 'create',
    request_id: 'a',
    name: 'QA',
    board_title: 'Main',
    sections: ['M'],
    members: [{}],
  })
  const child = group.members[0]
  const extra = await f.request(owner, 'create_board', {
    team: group.id,
    title: 'Review',
    sections: ['A', 'B'],
  })
  const fields = { board: group.id, document: extra.document }
  await active.onTool('board_post', { board: group.id, section: 'M', text: 'main message' })
  await f.invoke(child, 'board_post', { document: extra.document, section: 'A', text: 'a message' })
  await f.chats.handle('board', {
    id: group.id,
    document: extra.document,
    section: 'B',
    text: 'b message',
    ownerParent: other.id,
  })
  const a = await active.onTool('board_read', { ...fields, section: 'A' })
  assert.deepEqual(
    a.posts.map((x) => x.text),
    ['a message'],
  )
  assert.equal((await active.onTool('board_read', fields)).posts.length, 2)
  assert.deepEqual(
    (await f.invoke(child, 'board_read')).posts.map((x) => x.text),
    ['main message'],
  )
  await assert.rejects(
    f.invoke(child, 'board_post', { document: extra.document, section: 'M', text: 'wrong' }),
  )
  await assert.rejects(f.invoke(other, 'board_read', fields))
  const second = await f.request(other, 'create', { name: 'Second' })
  await assert.rejects(f.invoke(owner, 'board_read', { board: group.id, document: second.id }))
  const viaUI = await f.chats.handle('board', {
    id: group.id,
    createDocument: true,
    title: 'Review 2',
    sections: ['Other'],
  })
  await f.chats.handle('board', { id: group.id, document: viaUI.id, title: 'UI title' })
  assert.equal((await f.invoke(child, 'board_read', { document: viaUI.id })).title, 'UI title')
  await f.request(owner, 'rename', { team: group.id, name: 'Team name' })
  const view = (await f.team(owner, { action: 'list' })).items[0]
  assert.equal(view.name, 'Team name')
  assert.equal(view.boards[0].title, 'Main')
  assert.equal(view.boards.length, 3)
})
test('owner and member IDs are enforced even across identical names, shared memberships and stale tools', async (t) => {
  const f = fixture(t),
    owner = f.home(),
    other = f.home()
  const group = await f.request(owner, 'create', { name: 'Same' })
  const added = await f.request(owner, 'add_member', { team: group.id, display_name: 'Same' })
  const child = added.members[0]
  const stale = f.chats.tools(f.store.chat(child.id))
  f.chats.edit(other.id, { board: group.id })
  assert.deepEqual((await f.team(other, { action: 'list' })).items, [])
  await assert.rejects(f.request(other, 'rename', { team: group.id, name: 'Overtake' }))
  await assert.rejects(f.request(other, 'remove_member', { team: group.id, member: child.id }))
  await assert.rejects(f.dispatch(other, child, group))
  await assert.rejects(f.request(child, 'rename', { team: group.id, name: 'Overtake' }))
  await assert.rejects(
    f.request(owner, 'rename_member', { team: group.id, member: other.id, display_name: 'Other' }),
  )
  const renamed = await f.request(owner, 'rename_member', {
    team: group.id,
    member: child.id,
    display_name: 'Reviewer',
  })
  assert.equal(renamed.members[0].name, 'Reviewer')
  const removed = await f.request(owner, 'remove_member', { team: group.id, member: child.id })
  assert.deepEqual(removed.members, [])
  assert.equal(f.store.chat(child.id).board, '')
  await assert.rejects(stale.onTool('board_post', { text: 'stale' }))
  await assert.rejects(stale.onTool('board_read', {}))
  await assert.rejects(f.dispatch(owner, child, group))
  assert.equal(f.calls.length, 0)
  const mobile = f.chats.create({ mobile: true, scope: 'none' })
  assert.equal(f.chats.tools(mobile).dynamicTools.length, 0)
  const homeKit = f.chats.tools(owner)
  f.chats.edit(owner.id, { archived: true })
  await assert.rejects(
    homeKit.onTool('work_team', { action: 'rename', team: group.id, name: 'Wrong', request_id: 'x' }),
    /inactive/,
  )
  await assert.rejects(homeKit.onTool('board_read', { board: group.id }))
})
test('explicit dispatch consumes only an unchanged empty member once; user drafts and archives stay untouched', async (t) => {
  const f = fixture(t),
    owner = f.home()
  const group = await f.request(owner, 'create', { name: 'QA', members: [{}, {}, {}, {}] })
  const [a, b, c, d] = group.members
  f.chats.edit(a.id, { draft: 'Unsent' })
  f.chats.edit(b.id, { archived: true })
  f.chats.edit(c.id, { access: 'full' })
  f.chats.edit(c.id, { access: 'read' })
  for (const m of [a, b, c]) await assert.rejects(f.dispatch(owner, m, group))
  await assert.rejects(f.dispatch(owner, d, group, { title: 'different' }))
  await assert.rejects(f.dispatch(owner, d, group, { agent: 'claude' }))
  assert.equal(f.calls.length, 0)
  assert.equal((await f.dispatch(owner, d, group)).chatId, d.id)
  await waitUntil(() => !f.chats.running.size)
  await assert.rejects(f.dispatch(owner, d, group))
  assert.equal(f.calls.length, 1)
  assert.equal(f.store.chat(a.id).draft, 'Unsent')
  assert.equal(f.store.chat(b.id).archived, true)
  assert.equal(f.store.list().length, 5)
  assert.equal((await f.invoke(owner, 'team_members')).members.length, 1)
  assert.equal((await f.invoke(owner, 'work_result', { id: d.id })).latest, 'QA answer')
})
test('remote targets never fall back to local, alternate identities, arbitrary directories or widened memory', async (t) => {
  const f = fixture(t),
    owner = f.home()
  f.store.put('settings', { hosts: [remote()] })
  const server_id = (await f.invoke(owner, 'work_targets')).servers[0].id
  const group = await f.request(owner, 'create', { name: 'Remote', members: [{ agent: 'codex', server_id }] })
  const m = group.members[0]
  for (const bad of [
    { agent: 'dsh' },
    { directory: '/other' },
    { memory_scope: 'work' },
    { access: 'full' },
  ]) {
    await assert.rejects(f.request(owner, 'add_member', { team: group.id, server_id, ...bad }))
  }
  await assert.rejects(f.dispatch(owner, m, group))
  await assert.rejects(f.dispatch(owner, m, group, { server_id: 'unknown' }))
  f.store.put('settings', { hosts: [{ ...remote(), identityFile: path.resolve('QA-OTHER') }] })
  const replacement = (await f.invoke(owner, 'work_targets')).servers[0].id
  await assert.rejects(f.dispatch(owner, m, group, { server_id }))
  await assert.rejects(f.dispatch(owner, m, group, { server_id: replacement }))
  assert.equal((await f.team(owner, { action: 'list' })).items[0].members[0].status, 'unavailable')
  assert.equal(f.calls.length, 0)
  f.store.put('settings', { hosts: [remote()] })
  const result = await f.dispatch(owner, m, group, { server_id })
  assert.equal(result.chatId, m.id)
  await waitUntil(() => !f.chats.running.size)
  assert.equal(f.calls.length, 1)
  assert.deepEqual(f.calls[0].host, remote())
  assert.equal(f.calls[0].scope, 'none')
})

for (const action of ['decline', 'cancel', 'replace', 'approve'])
  test(
    'QA tool protocol requires approval before remote team creation · ' + action,
    { timeout: 18000 },
    async (t) => {
      const f = fixture(t, true),
        owner = f.home()
      f.store.put('settings', { hosts: [remote()] })
      const server_id = (await f.invoke(owner, 'work_targets')).servers[0].id
      const args = {
        action: 'create',
        request_id: 'proposal',
        name: 'QA Approval',
        sections: ['Plan'],
        members: [{ display_name: 'Worker', agent: 'codex', server_id }],
      }
      f.scripts.push([
        { tool: 'work_team', arguments: args, expectFailure: action !== 'approve' },
        { text: 'Approved or rejected' },
      ])
      const turn = f.chats.dispatch({ chatId: owner.id, prompt: 'QA team approval' })
      await waitUntil(() => f.chats.running.get(owner.id)?.m.question)
      const message = f.chats.running.get(owner.id).m
      const question = message.question
      assert.equal(question.approval, true)
      for (const word of ['QA Approval', 'Worker', 'Plan', 'example.invalid', 'codex', 'off'])
        assert.ok(question.text.includes(word))
      assert.doesNotMatch(question.text, /QA-KEY-NEVER-READ/)
      assert.equal(f.store.list().length, 1)
      assert.deepEqual(f.store.get('boards', []), [])
      if (action === 'cancel') {
        await f.chats.handle('stop', { chatId: owner.id, id: message.id })
        await assert.rejects(turn)
      } else {
        if (action === 'replace')
          f.store.put('settings', { hosts: [{ ...remote(), identityFile: path.resolve('QA-REPLACED') }] })
        assert.ok(
          await f.chats.handle('answer', {
            chatId: owner.id,
            id: message.id,
            requestId: question.requestId,
            accept: action !== 'decline',
          }),
        )
        await turn
      }
      assert.equal(f.calls.length, 1)
      assert.equal(f.store.get('boards', []).length, action === 'approve' ? 1 : 0)
      assert.equal(f.store.list().length, action === 'approve' ? 2 : 1)
    },
  )
test(
  'QA protocol uses a second explicit approval to send to a provisioned remote member, and list does not mutate',
  { timeout: 18000 },
  async (t) => {
    const f = fixture(t, true),
      owner = f.home()
    f.store.put('settings', { hosts: [remote()] })
    const server_id = (await f.invoke(owner, 'work_targets')).servers[0].id
    const group = await f.request(owner, 'create', {
      name: 'QA group',
      members: [{ server_id, display_name: 'Reviewer' }],
    })
    const member = group.members[0]
    const args = {
      member: member.id,
      board: group.id,
      agent: 'codex',
      title: 'Reviewer',
      prompt: 'Explicit review',
      server_id,
    }
    f.scripts.push([
      { tool: 'work_team', arguments: { action: 'list' } },
      { tool: 'work_dispatch', arguments: args },
      { text: 'Settled' },
    ])
    const turn = f.chats.dispatch({ chatId: owner.id, prompt: 'QA dispatch' })
    await waitUntil(() => f.chats.running.get(owner.id)?.m.question)
    const message = f.chats.running.get(owner.id).m,
      q = message.question
    assert.equal(q.approval, true)
    assert.match(q.text, /Explicit review/)
    assert.equal(f.calls.length, 1)
    assert.equal(f.store.history(member.id).length, 0)
    await f.chats.handle('answer', { chatId: owner.id, id: message.id, requestId: q.requestId, accept: true })
    await turn
    await waitUntil(() => !f.chats.running.size)
    assert.equal(f.calls.length, 2)
    assert.equal(f.calls[1].chatId, member.id)
    assert.equal(f.calls[1].prompt, 'Explicit review')
    assert.equal(f.calls[1].scope, 'none')
    assert.equal(f.store.history(member.id).length, 2)
  },
)

test('previously shared Home cannot reuse a stale tool grant once detached; legacy bulletin posts survive', async (t) => {
  const f = fixture(t),
    owner = f.home(),
    other = f.home()
  const legacy = await f.invoke(owner, 'team_create', { title: 'Legacy' })
  await f.chats.handle('board', { id: legacy.id, text: 'original' })
  f.chats.edit(other.id, { board: legacy.id })
  const stale = f.chats.tools(f.store.chat(other.id))
  f.chats.edit(other.id, { board: '' })
  assert.equal((await stale.onTool('work_targets')).teams.length, 0)
  await assert.rejects(
    stale.onTool('work_dispatch', { board: legacy.id, title: 'No', prompt: 'Not authorized' }),
  )
  await assert.rejects(stale.onTool('board_post', { text: 'Not shared' }))
  assert.equal(f.calls.length, 0)
  const doc = await f.request(owner, 'create_board', { team: legacy.id, title: 'Extended' })
  assert.equal((await f.invoke(owner, 'board_read', { board: legacy.id })).posts[0].text, 'original')
  assert.equal(
    (await f.invoke(owner, 'board_read', { board: legacy.id, document: doc.document })).posts.length,
    0,
  )
})

test('a failed receipt commit rolls back all new tabs, and replay cannot resurrect a removed resource', async (t) => {
  const f = fixture(t),
    owner = f.home()
  const args = { action: 'create', request_id: 'stable-id', name: 'QA', members: [{ agent: 'claude' }] }
  const save = f.store.saveTeamReceipt
  f.store.saveTeamReceipt = () => {
    throw Error('storage')
  }
  await assert.rejects(f.team(owner, args), /storage/)
  assert.equal(f.store.list().length, 1)
  assert.equal(f.store.get('boards', []).length, 0)
  f.store.saveTeamReceipt = save
  const group = await f.team(owner, args)
  const removed = await f.request(owner, 'remove_member', { team: group.id, member: group.members[0].id })
  assert.equal(removed.members.length, 0)
  await f.chats.handle('board', { id: group.id, remove: true })
  const replay = await f.team(owner, args)
  assert.equal(replay.replayed, true)
  assert.equal(replay.status, 'removed')
  assert.equal(f.store.list().length, 2)
  assert.equal(f.store.get('boards', []).length, 0)
})
