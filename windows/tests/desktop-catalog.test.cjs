'use strict'
const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
const { randomUUID } = require('node:crypto')
const { DatabaseSync } = require('node:sqlite')
const { zstdCompressSync } = require('node:zlib')
const { createCatalog } = require('../desktop/desktop-catalog.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const cwd = 'C:\\Work\\示例'
const time = 1700000000000
function fixture(t, agent, opts = {}) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'qa-desktop-native-'))
  const home = path.join(root, 'synthetic'),
    env = { APPDATA: path.join(home, 'roaming') }
  fs.mkdirSync(home)
  const store = createStore(root)
  const chats = createChats({ store, root, sandbox: true, emit() {} })
  const c = chats.create({ work: true, agent: 'codex', cwd: opts.empty ? '' : cwd })
  const p = { agent, chatId: c.id, cwd: c.cwd, sourceAgent: c.agent }
  const state = { account: null }
  const api = createCatalog({
    root,
    store,
    home,
    env,
    sandbox: !!opts.sandbox,
    accountFor: () => state.account,
  })
  t.after(async () => {
    await api.dispose()
    store.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 60 })
  })
  return { root, home, store, c, p, api, env, state }
}
function write(file, contents) {
  fs.mkdirSync(path.dirname(file), { recursive: true })
  fs.writeFileSync(file, contents)
}
function db(file, fn) {
  fs.mkdirSync(path.dirname(file), { recursive: true })
  const handle = new DatabaseSync(file)
  try {
    fn(handle)
  } finally {
    handle.close()
  }
}
const lines = (rows) => rows.map((x) => JSON.stringify(x) + '\n').join('')
const blocks = (text) => [
  { type: 'text', text },
  { type: 'thinking', text: 'PRIVATE' },
  { type: 'text', text: 'PRIVATE', hidden: true },
  { type: 'tool_result', text: 'PRIVATE' },
]
const content = (page) => page.items.map((m) => m.content)
const select = async ({ api, p }) => {
  const page = await api.list(p)
  assert.equal(page.items.length, 1)
  assert.deepEqual(Object.keys(page.items[0]).sort(), ['cwd', 'id', 'title', 'updated'])
  assert.doesNotMatch(JSON.stringify(page), /PRIVATE/)
  return { ...p, id: page.items[0].id }
}

for (const agent of ['codex', 'claude', 'antigravity', 'dsh', 'orca']) {
  test('QA ' + agent + ' pagination, search and independent Work IDs', async (t) => {
    const { api, p, root } = fixture(t, agent, { empty: true, sandbox: true })
    const a = await api.list(p)
    assert.equal(a.items.length, 20)
    assert.deepEqual(await api.list(p), a)
    assert.equal((await api.list({ ...p, cursor: a.next })).items.length, 4)
    const second = await api.list({ ...p, query: '示例会话 02' })
    assert.equal(second.items.length, 1)
    const args = { ...p, id: a.items[0].id }
    const h = await api.history(args)
    assert.deepEqual(h.record, await api.resolve(args))
    assert.equal(h.record.cwd, path.join(root, 'Workspace'))
    assert.equal(h.items.length, 32)
    assert.match(h.items.at(-1).content, /合成回答 40.*\$E=mc\^2\$/)
    const b = await api.history({ ...args, cursor: h.next })
    const c = await api.history({ ...args, cursor: b.next })
    assert.equal(c.next, null)
    assert.equal(new Set([...c.items, ...b.items, ...h.items].map((m) => m.id)).size, 80)
    await assert.rejects(api.list({ ...p, query: 'changed', cursor: a.next }), /desktop_changed/)
    await assert.rejects(api.history({ ...args, id: second.items[0].id, cursor: h.next }), /desktop_changed/)
    await assert.rejects(
      api.history({ ...args, agent: agent === 'dsh' ? 'codex' : 'dsh' }),
      /desktop_changed/,
    )
  })
}
test('Codex picks the newest numeric state, only authorized desktop roots and public projected messages', async (t) => {
  const f = fixture(t, 'codex')
  f.env.CODEX_HOME = path.join(f.home, 'custom-profile')
  const file = path.join(f.env.CODEX_HOME, 'state_10.sqlite')
  const id = randomUUID()
  write(path.join(f.env.CODEX_HOME, 'state_9.sqlite'), 'not sqlite')
  db(file, (d) => {
    d.exec(
      'CREATE TABLE threads(id,cwd,updated_at,title,source,model_provider,archived,account_id,originator,parent_thread_id)',
    )
    const insert = d.prepare('INSERT INTO threads VALUES(?,?,?,?,?,?,?,?,?,?)')
    const base = [
      id,
      cwd.toLowerCase(),
      time / 1000,
      'QA 中文',
      'vscode',
      'openai',
      0,
      'authorized',
      'Codex Desktop',
      null,
    ]
    insert.run(...base)
    for (const [i, bad] of [
      [1, 'C:\\other'],
      [4, 'subagent'],
      [5, 'other'],
      [6, 1],
      [7, 'other'],
      [8, 'unknown'],
      [9, 'parent'],
    ]) {
      const row = [...base]
      row[0] = randomUUID()
      row[3] = 'PRIVATE'
      row[i] = bad
      insert.run(...row)
    }
  })
  db(path.join(f.env.CODEX_HOME, 'thread_history_1.sqlite'), (d) => {
    d.exec('CREATE TABLE thread_items(thread_id,rollout_ordinal,item_type,created_at_ms,item_json)')
    const q = d.prepare('INSERT INTO thread_items VALUES(?,?,?,?,?)')
    for (const [i, [type, payload]] of [
      ['userMessage', { content: blocks('问题') }],
      ['agentMessage', { phase: 'commentary', text: 'PRIVATE' }],
      ['agentMessage', { hidden: true, text: 'PRIVATE' }],
      ['agentMessage', { text: '回答' }],
      ['fileChange', { text: 'PRIVATE' }],
    ].entries())
      q.run(id, i, type, time + i, JSON.stringify(payload))
  })
  assert.equal((await f.api.list(f.p)).items.length, 0)
  f.state.account = 'authorized'
  const args = await select(f)
  const page = await f.api.history(args)
  assert.deepEqual(content(page), ['问题', '回答'])
  assert.equal(page.record.native, id)
  assert.equal(page.record.updated, time)
  f.state.account = 'other'
  await assert.rejects(f.api.history(args), /desktop_changed/)
})
test('Codex single-session JSONL preserves repeated user prompts, strips internal prompts and ignores mirrors', async (t) => {
  const f = fixture(t, 'codex'),
    id = randomUUID()
  const file = path.join(f.home, '.codex', 'sessions', '2026', '04', '07', 'rollout-qa-' + id + '.jsonl')
  const evt = (type, payload) => ({ type, payload, timestamp: time })
  const message = (role, value) => evt('response_item', { type: 'message', role, content: blocks(value) })
  write(
    file,
    lines([
      evt('session_meta', { id, cwd, source: 'appServer', originator: 'Codex Desktop' }),
      message('user', '<environment_context>PRIVATE'),
      evt('event_msg', { type: 'user_message', message: 'PRIVATE' }),
      message('user', 'repeat'),
      message('user', 'repeat'),
      message('assistant', 'token=PRIVATE'),
      evt('response_item', { type: 'reasoning', text: 'PRIVATE' }),
    ]) + '{"partial"',
  )
  const args = await select(f)
  assert.deepEqual(content(await f.api.history(args)), ['repeat', 'repeat', '[redacted]'])
  fs.appendFileSync(file, '\n' + lines([evt('session_meta', { id: randomUUID(), cwd, source: 'vscode' })]))
  await assert.rejects(f.api.history(args), /desktop_changed/)
})
const cl = (id, body, extra = {}) => ({
  sessionId: id,
  type: 'user',
  cwd,
  message: { role: 'user', content: blocks(body) },
  timestamp: time,
  ...extra,
})
test('Claude current CLI log verifies ID, role and workspace, skips hidden, meta, tool and subagent records', async (t) => {
  const f = fixture(t, 'claude'),
    id = randomUUID()
  const file = path.join(f.home, '.claude', 'projects', 'project', id + '.jsonl')
  write(
    file,
    lines([
      cl(id, 'visible'),
      cl(id, 'PRIVATE', { isMeta: true }),
      cl(id, 'PRIVATE', { isSidechain: true }),
      cl(id, 'PRIVATE', { isCompactSummary: true }),
      cl(id, 'PRIVATE', { type: 'assistant' }),
      cl(randomUUID(), 'PRIVATE'),
      cl(id, 'ok', { type: 'assistant', message: { role: 'assistant', content: blocks('answer') } }),
    ]),
  )
  write(path.join(path.dirname(file), 'subagents', randomUUID() + '.jsonl'), lines([cl(id, 'PRIVATE')]))
  const args = await select(f)
  assert.equal((await f.api.resolve(args)).native, id)
  assert.deepEqual(content(await f.api.history(args)), ['visible', 'answer'])
  fs.appendFileSync(file, lines([cl(id, 'PRIVATE', { cwd: 'C:\\other' })]))
  await assert.rejects(f.api.resolve(args), /desktop_changed/)
})
test('Claude append during backward paging stays aligned, in-place edit with identical timestamp changes revision', async (t) => {
  const f = fixture(t, 'claude'),
    id = randomUUID()
  const file = path.join(f.home, '.claude', 'projects', 'project', id + '.jsonl')
  const rows = Array.from({ length: 83 }, (_, n) => cl(id, 'QA line ' + n))
  write(file, lines(rows))
  const args = await select(f)
  const a = await f.api.history(args)
  fs.appendFileSync(file, lines([cl(id, 'appended')]))
  const b = await f.api.history({ ...args, cursor: a.next })
  assert.equal(b.items.at(-1).content, 'QA line 50')
  const current = await f.api.resolve(args)
  write(file, lines(rows).replace('QA line 2', 'QA line X') + lines([cl(id, 'appended')]))
  fs.utimesSync(file, current.updated / 1000, current.updated / 1000)
  const after = await f.api.resolve(args)
  assert.notEqual(after.revision, current.revision)
  await assert.rejects(f.api.history({ ...args, cursor: a.next }), /desktop_changed/)
})
for (const zipped of [false, true])
  test(
    'DSH ' + (zipped ? 'multi-frame Zstd' : 'plain session') + ' verifies saved mode and provider/model',
    async (t) => {
      const f = fixture(t, 'dsh'),
        native = 'session-' + randomUUID()
      const file = path.join(
        f.home,
        '.dsh',
        'sessions',
        'project',
        native,
        'session.v4.jsonl' + (zipped ? '.zstd' : ''),
      )
      const events = [
        { type: 'session', id: native, cwd, title: 'QA' },
        { type: 'sandbox/mode', data: { mode: 'read-only' } },
        { type: 'request/context', data: { provider: 'dsh', model: 'old' } },
        { type: 'model/selection', data: { provider: 'deepseek', model: 'test' } },
        { type: 'user/message', time, data: { source: { kind: 'system' }, content: blocks('PRIVATE') } },
        { type: 'user/message', time, data: { source: { kind: 'user' }, content: blocks('问题') } },
        { type: 'assistant/message', time: time + 1, data: { message: { content: blocks('完成') } } },
      ]
      write(file, zipped ? Buffer.concat(events.map((e) => zstdCompressSync(lines([e])))) : lines(events))
      const args = await select(f),
        page = await f.api.history(args)
      assert.deepEqual(content(page), ['问题', '完成'])
      assert.equal(page.record.mode, 'read-only')
      assert.equal(page.record.model, 'deepseek/test')
      assert.equal(page.record.native, native)
      assert.equal(page.items[1].at, time + 1)
    },
  )
test('Antigravity validates local workspace URI, parent and archive header; UTF-8 byte offsets avoid overlapping messages', async (t) => {
  const f = fixture(t, 'antigravity'),
    uid = randomUUID(),
    archived = randomUUID()
  const file = path.join(f.home, '.gemini', 'antigravity', 'conversation_summaries.db')
  db(file, (d) => {
    d.exec(
      'CREATE TABLE conversation_summaries(conversation_id,last_modified_time,workspace_uris,parent_conversation_id,title);CREATE TABLE conversations_fts(conversation_id,chunk_index,user_body,agent_body,user_step_byte_offsets,agent_step_byte_offsets,archived)',
    )
    const summary = d.prepare('INSERT INTO conversation_summaries VALUES(?,?,?,?,?)')
    const uri = '["file:///C:/Work/%E7%A4%BA%E4%BE%8B"]'
    summary.run(uid, time, uri, null, 'QA')
    summary.run(archived, time, uri, null, 'PRIVATE')
    summary.run(randomUUID(), time, uri, uid, 'PRIVATE')
    summary.run(randomUUID(), time, '["file://remote/folder"]', null, 'PRIVATE')
    const part = d.prepare('INSERT INTO conversations_fts VALUES (?,?,?,?,?,?,?)')
    part.run(archived, -1, '', '', '[]', '[]', 1)
    part.run(uid, 0, '问题', '答', '[[0,0],[2,3]]', '[[1,0]]', 0)
    part.run(uid, 1, '题', '🙂', '[[2,0]]', '[[3,0]]', 0)
  })
  assert.deepEqual(content(await f.api.history(await select(f))), ['问', '答', '题', '🙂'])
})
test('Orca exposes only current epoch root messages; replacing adopted ID invalidates selection', async (t) => {
  const f = fixture(t, 'orca'),
    uid = randomUUID(),
    adopted = randomUUID()
  const file = path.join(f.env.APPDATA, 'orca', 'agent-session-domain.db')
  db(file, (d) => {
    d.exec(
      'CREATE TABLE agent_session_records(session_id,adopted_native_id,record_json);CREATE TABLE journal_chat_state(session_id,epoch,last_activity_at);CREATE TABLE journal_items(session_id,epoch,ordinal,kind,message_role,root,hidden,subagent_row,payload_json)',
    )
    d.prepare('INSERT INTO agent_session_records VALUES(?,?,?)').run(
      uid,
      adopted,
      JSON.stringify({ provider: 'codex', title: 'QA', location: { workspaceId: 'local::' + cwd } }),
    )
    d.prepare('INSERT INTO journal_chat_state VALUES(?,?,?)').run(uid, 2, time)
    const q = d.prepare('INSERT INTO journal_items VALUES(?,?,?,?,?,?,?,?,?)')
    for (const [i, [epoch, root, hidden, child]] of [
      [1, 1, 0, 0],
      [2, 0, 0, 0],
      [2, 1, 1, 0],
      [2, 1, 0, 1],
      [2, 1, 0, 0],
    ].entries())
      q.run(
        uid,
        epoch,
        i,
        'message',
        'user',
        root,
        hidden,
        child,
        JSON.stringify({
          observedAt: time,
          body: { role: 'user', blocks: blocks(i === 4 ? 'visible' : 'PRIVATE') },
        }),
      )
  })
  const args = await select(f)
  assert.deepEqual(content(await f.api.history(args)), ['visible'])
  db(file, (d) => d.prepare('UPDATE agent_session_records SET adopted_native_id=?').run(randomUUID()))
  await assert.rejects(f.api.history(args), /desktop_changed/)
})
test('reject non-Work, changed, archived, mobile or remote rows, missing sources and traversal before file lookup', async (t) => {
  const f = fixture(t, 'codex')
  await assert.rejects(f.api.list(f.p), /desktop_missing/)
  await assert.rejects(f.api.history({ ...f.p, id: '../../other' }), /desktop_context/)
  f.env.CODEX_HOME = '../private'
  await assert.rejects(f.api.list(f.p), /desktop_unavailable/)
  for (const patch of [
    { work: false },
    { mobile: true },
    { archived: true },
    { host: {} },
    { agent: 'dsh' },
    { cwd: 'D:\\other' },
  ]) {
    f.store.save({ ...f.c, ...patch })
    await assert.rejects(f.api.list(f.p), /desktop_context/)
  }
})
test('worker result is discarded on context change and dispose interrupts work', async (t) => {
  const f = fixture(t, 'claude'),
    id = randomUUID()
  write(path.join(f.home, '.claude', 'projects', 'project', id + '.jsonl'), lines([cl(id, 'example')]))
  const early = f.api.list(f.p)
  f.store.save({ ...f.c, archived: true })
  await assert.rejects(early, /desktop_context/)
  f.store.save(f.c)
  const late = f.api.list(f.p)
  const rejected = assert.rejects(late, /desktop_unavailable/)
  await f.api.dispose()
  await rejected
  await assert.rejects(f.api.list(f.p), /desktop_unavailable/)
})
test('catalog IDs and history cursors stay local to Work but confirmation revisions agree between tabs', async (t) => {
  const f = fixture(t, 'codex', { empty: true, sandbox: true })
  const tab = { ...f.c, id: randomUUID() }
  f.store.save(tab)
  const left = await f.api.list(f.p),
    right = await f.api.list({ ...f.p, chatId: tab.id })
  const a = { ...f.p, id: left.items[0].id },
    b = { ...f.p, chatId: tab.id, id: right.items[0].id }
  const page = await f.api.history(a),
    other = await f.api.history(b)
  assert.notEqual(a.id, b.id)
  assert.equal(page.record.revision, other.record.revision)
  assert.equal(page.record.native, other.record.native)
  await assert.rejects(f.api.history({ ...b, cursor: page.next }), /desktop_changed/)
  await assert.rejects(f.api.resolve({ ...b, id: a.id }), /desktop_changed/)
})
test('a reparse directory, files linked outside the profile and duplicate native IDs cannot confer access', async (t) => {
  const f = fixture(t, 'claude', { empty: true })
  const id = randomUUID(),
    project = path.join(f.home, '.claude', 'projects')
  const earlier = path.join(project, 'one', id + '.jsonl')
  const foreign = path.join(f.root, 'outside', randomUUID() + '.jsonl')
  write(earlier, lines([cl(id, 'authorized')]))
  write(foreign, lines([cl(path.basename(foreign, '.jsonl'), 'PRIVATE')]))
  fs.symlinkSync(
    path.dirname(foreign),
    path.join(project, 'junction'),
    process.platform === 'win32' ? 'junction' : 'dir',
  )
  fs.linkSync(foreign, path.join(project, 'one', path.basename(foreign)))
  const args = await select(f)
  write(path.join(project, 'two', id + '.jsonl'), lines([cl(id, 'PRIVATE', { cwd: 'D:\\other' })]))
  assert.equal((await f.api.list(f.p)).items.length, 0)
  await assert.rejects(f.api.resolve(args), /desktop_changed/)
})
test('corrupt DSH frames or policy changes cannot silently select a stale sandbox mode', async (t) => {
  const f = fixture(t, 'dsh'),
    id = randomUUID()
  const dir = path.join(f.home, '.dsh', 'sessions', 'project')
  write(path.join(dir, randomUUID(), 'session.v4.jsonl.zstd'), 'invalid compressed log')
  const file = path.join(dir, id, 'session.v4.jsonl')
  const header = lines([
    { type: 'session', id, cwd },
    { type: 'sandbox/mode', data: { mode: 'read-only' } },
  ])
  write(file, header)
  const args = await select(f)
  const before = await f.api.resolve(args)
  fs.appendFileSync(file, lines([{ type: 'sandbox/mode', data: { mode: 'workspace-write' } }]))
  const after = await f.api.resolve(args)
  assert.equal(after.mode, 'workspace-write')
  assert.notEqual(before.revision, after.revision)
  fs.appendFileSync(file, '{"partial"')
  await assert.rejects(f.api.resolve(args), /desktop_unavailable/)
})

test('Antigravity FTS textual archiving flags and profile replacement with the same IDs', async (t) => {
  const f = fixture(t, 'antigravity')
  const uid = randomUUID(),
    archived = randomUUID()
  const file = path.join(f.home, '.gemini', 'antigravity', 'conversation_summaries.db')
  const setupDB = (text) =>
    db(file, (d) => {
      d.exec(
        'CREATE TABLE conversation_summaries(conversation_id,last_modified_time,workspace_uris,title); CREATE VIRTUAL TABLE conversations_fts USING fts5(conversation_id,chunk_index,user_body,agent_body,user_step_byte_offsets,agent_step_byte_offsets,archived)',
      )
      const summary = d.prepare('INSERT INTO conversation_summaries VALUES(?,?,?,?)')
      const part = d.prepare('INSERT INTO conversations_fts VALUES(?,?,?,?,?,?,?)')
      for (const id of [uid, archived]) {
        summary.run(id, time, '["file:///C:/Work/%E7%A4%BA%E4%BE%8B"]', 'QA')
        part.run(id, '-1', '', '', '[]', '[]', id === archived ? '1' : '0')
        part.run(id, '0', text, '', '[[0,0]]', '[]', '0')
      }
    })
  setupDB('first')
  const args = await select(f)
  assert.deepEqual(content(await f.api.history(args)), ['first'])
  fs.renameSync(file, file + '.old')
  setupDB('second')
  await assert.rejects(f.api.history(args), /desktop_changed/)
  assert.deepEqual(content(await f.api.history(await select(f))), ['second'])
})

test('large local history pages remain ordered, filterable, and never block the main event loop', async (t) => {
  const f = fixture(t, 'claude'),
    id = randomUUID()
  const rows = Array.from({ length: 16000 }, (_, n) => cl(id, 'visible ' + n))
  write(path.join(f.home, '.claude', 'projects', 'one', id + '.jsonl'), lines(rows))
  const args = await select(f)
  let ticks = 0
  const timer = setInterval(() => ticks++, 2)
  try {
    const page = await f.api.history(args)
    assert.equal(page.items.length, 32)
    assert.equal(page.items.at(-1).content, 'visible 15999')
    assert.ok(ticks > 0)
    const previous = await f.api.history({ ...args, cursor: page.next })
    assert.equal(previous.items.at(-1).content, 'visible 15967')
    assert.deepEqual(content(await f.api.history({ ...args, query: 'VISIBLE 15998' })), ['visible 15998'])
  } finally {
    clearInterval(timer)
  }
})
test('a formerly external thread becoming Jarvis managed disappears from search, old selectors and sends', async (t) => {
  const f = fixture(t, 'codex')
  const id = randomUUID()
  write(
    path.join(f.home, '.codex', 'sessions', 'rollout-test-' + id + '.jsonl'),
    lines([
      { type: 'session_meta', payload: { id, cwd, source: 'appServer', originator: 'Codex Desktop' } },
      {
        type: 'response_item',
        payload: {
          type: 'message',
          role: 'user',
          content: [{ type: 'input_text', text: 'only for original app' }],
        },
      },
    ]),
  )
  const selected = await select(f)
  const original = require('node:crypto')
    .createHash('sha256')
    .update('false|codex|' + id.toUpperCase())
    .digest('hex')
  write(path.join(f.root, 'agent-scopes', original), 'metadata not readable')
  assert.equal((await f.api.list(f.p)).items.length, 0)
  assert.equal((await f.api.list({ ...f.p, query: 'Codex' })).items.length, 0)
  await assert.rejects(f.api.history(selected), /desktop_changed/)
  await assert.rejects(f.api.resolve(selected), /desktop_changed/)
})
test('an inaccessible agent scope index blocks the native listing instead of disclosing titles', async (t) => {
  const f = fixture(t, 'codex', { sandbox: true, empty: true })
  write(path.join(f.root, 'agent-scopes'), 'broken user profile')
  await assert.rejects(f.api.list(f.p), /desktop_unavailable/)
})

test('main-only scope is synchronous and identical for lists and selections, even before any native file exists', async (t) => {
  const { api, p, home, env, state, c, store } = fixture(t, 'codex')
  const selected = { ...p, id: 'a'.repeat(64) }
  const scope = api.scope(p)
  assert.match(scope, /^[a-f0-9]{64}$/)
  assert.equal(api.scope(selected), scope)
  assert.equal(api.scope({ ...selected, query: 'other', cursor: null }), scope)
  assert.equal(api.scope({ ...p, id: undefined }), scope)
  assert.equal(fs.existsSync(path.join(home, '.codex')), false)
  assert.throws(() => api.scope({ ...selected, id: '../not-an-id' }), /desktop_context/)
  state.account = 'new-account'
  const changed = api.scope(selected)
  assert.notEqual(changed, scope)
  assert.equal(api.scope(p), changed)
  env.CODEX_HOME = path.join(home, 'changed')
  assert.notEqual(api.scope(selected), changed)
  assert.notEqual(api.scope({ ...p, agent: 'claude' }), api.scope(selected))
  const other = { ...c, id: randomUUID() }
  store.save(other)
  assert.notEqual(api.scope({ ...selected, chatId: other.id }), api.scope(selected))
  store.save({ ...c, archived: true })
  assert.throws(() => api.scope(selected), /desktop_context/)
  store.remove(c.id)
  assert.throws(() => api.scope(selected), /desktop_context/)
  await api.dispose()
  assert.throws(() => api.scope(p), /desktop_unavailable/)
})

test('switching the active account during a read invalidates data and the original catalog selection', async (t) => {
  const f = fixture(t, 'claude')
  const native = randomUUID()
  const file = path.join(f.home, '.claude', 'projects', 'one', native + '.jsonl')
  f.state.account = 'A'
  write(file, lines([cl(native, 'only for A', { accountId: 'A' })]))
  const args = await select(f)
  const original = f.api.scope(args)
  const pending = f.api.history(args)
  f.state.account = 'B'
  assert.notEqual(f.api.scope(args), original)
  await assert.rejects(pending, /desktop_changed/)
  await assert.rejects(f.api.resolve(args), /desktop_changed/)
  assert.deepEqual((await f.api.list(f.p)).items, [])
  f.state.account = null
  assert.notEqual(f.api.scope(args), original)
  assert.deepEqual((await f.api.list(f.p)).items, [])
})
