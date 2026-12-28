'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const tick = () => new Promise((r) => setImmediate(r))
const { createNativeWork } = require('../desktop/native-work.cjs')
function fixture(t) {
  const ctx = { chatId: 'work1', sourceAgent: 'dsh', agent: 'codex', cwd: '' }
  const chat = {
    id: 'work1',
    work: true,
    mobile: false,
    archived: false,
    cwd: '',
    agent: 'dsh',
    access: 'read',
    title: 'internal',
    draft: 'secret',
    scope: 'all',
  }
  const route = { ...ctx, id: 'opaque' }
  const native = {
    native: 'provider-internal',
    title: 'Test',
    cwd: 'folder',
    updated: 123,
    revision: 'A',
    provider: 'openai',
    mode: 'read-only',
  }
  const calls = [],
    events = [],
    cancel = [],
    answers = []
  const catalog = {
    list: async () => ({ items: [{ ...native, id: 'opaque', path: 'hidden' }], next: null }),
    history: async () => ({
      items: [{ id: 'msg', role: 'assistant', content: 'QA text', at: 42, secret: 'hidden' }],
      record: { ...native },
    }),
    resolve: async () => ({ ...native }),
  }
  const agents = {
    nativeCapability: async () => ({ canSend: true }),
    nativeRun: (opts, callback) =>
      new Promise((resolve, reject) => calls.push({ opts, callback, resolve, reject })),
    cancel: (id) => {
      cancel.push(id)
      calls.find((x) => x.opts.id === id)?.reject(Error('cancelled'))
      return true
    },
    handle: async (method, data) => {
      answers.push({ method, data })
      return true
    },
  }
  const store = {
    chat: (id) => {
      assert.ok(['work1', 'work2'].includes(id))
      return { ...chat, id }
    },
  }
  const desk = createNativeWork({ store, agents, catalog, emit: (topic, p) => events.push({ topic, p }) })
  t.after(() => desk.dispose())
  const prepare = async (target = route) => {
    const {
      route: { updated, token },
    } = await desk.handle('history', target)
    return { ...target, updated, token, text: 'hello', confirmed: true, access: chat.access }
  }
  return { ctx, chat, route, desk, native, catalog, calls, events, agents, cancel, answers, prepare }
}
test('desktop facade only projects visible fields and has no implicit side effects', async (t) => {
  const f = fixture(t)
  const r = await f.desk.handle('list', f.ctx),
    h = await f.desk.handle('history', f.route)
  assert.doesNotMatch(JSON.stringify([r, h]), /hidden|provider-internal|openai|secret|revision/)
  assert.equal(r.items[0].id, 'opaque')
  assert.equal(h.items[0].content, 'QA text')
  assert.equal(f.calls.length, 0)
  assert.ok(h.route.token)
  assert.equal(h.turn, null)
})
test('desktop facade rejects forged execution inputs, host, mobile, archived or changing owners', async (t) => {
  const f = fixture(t),
    data = await f.prepare()
  for (const patch of [
    { host: {} },
    { agent: 'other' },
    { sourceAgent: 'codex' },
    { chatId: 'work2' },
    { id: 'else' },
    { cwd: 'other' },
    { scope: 'all' },
    { native: 'injected' },
    { sessionId: 'injected' },
    { tools: [] },
    { model: 'override' },
    { access: 'full' },
    { confirmed: false },
    { token: 'forged' },
    { text: ' ' },
  ])
    await assert.rejects(f.desk.handle('send', { ...data, ...patch }), /desktop_/)
  const initial = { ...f.chat }
  for (const patch of [
    { archived: true },
    { work: false },
    { host: {} },
    { mobile: true },
    { agent: 'codex' },
    { cwd: 'new' },
  ]) {
    Object.assign(f.chat, initial, { host: null }, patch)
    for (const method of ['state', 'history', 'send'])
      await assert.rejects(f.desk.handle(method, method === 'send' ? data : f.route), /desktop_/)
  }
  assert.equal(f.calls.length, 0)
})
for (const [field, value] of Object.entries({
  updated: 124,
  cwd: 'else',
  native: 'other',
  revision: 'B',
  model: 'B',
  mode: 'full',
  provider: 'other',
  title: 'reloaded',
}))
  test('reject changed native selection before submit · ' + field, async (t) => {
    const f = fixture(t),
      data = await f.prepare()
    f.native[field] = value
    await assert.rejects(f.desk.handle('send', data), /desktop_changed/)
    assert.equal(f.calls.length, 0)
  })
test('native prompt has no attached history, credentials, Jarvis grants, memory, tools or local draft', async (t) => {
  const f = fixture(t)
  const pending = await f.desk.handle('send', await f.prepare())
  const [{ opts, callback, resolve }] = f.calls
  assert.deepEqual(Object.keys(opts).sort(), [
    'access',
    'agent',
    'allowed',
    'cwd',
    'id',
    'mode',
    'model',
    'native',
    'prompt',
    'provider',
  ])
  assert.equal(opts.native, f.native.native)
  assert.equal(opts.access, 'read')
  assert.equal(opts.cwd, 'folder')
  assert.equal(opts.prompt, 'hello')
  assert.equal(opts.allowed(), true)
  assert.equal(pending.status, 'running')
  callback({ type: 'delta', text: 'first' })
  resolve({ sessionId: f.native.native, text: 'ok' })
  await tick()
  callback({ type: 'delta', text: 'stale' })
  const status = await f.desk.handle('state', f.route)
  assert.equal(status.status, 'done')
  assert.equal(status.content, 'ok')
  assert.ok(status.seq > pending.seq)
  assert.equal(
    f.events.every((e) => e.topic === 'native.turn'),
    true,
  )
  assert.equal(f.chat.draft, 'secret')
  assert.equal(await f.desk.handle('state', { ...f.route, chatId: 'work2' }), null)
})
test('native confirmation survives neither reuse nor two simultaneous tabs targeting same thread', async (t) => {
  const f = fixture(t)
  const a = await f.prepare(),
    b = await f.prepare({ ...f.route, chatId: 'work2', id: 'different-selector' })
  const done = await Promise.allSettled([a, a, b].map((p) => f.desk.handle('send', p)))
  assert.equal(done.filter((x) => x.status === 'fulfilled').length, 1)
  assert.equal(f.calls.length, 1)
  f.calls[0].resolve({ sessionId: f.native.native, text: 'ok' })
  await tick()
  await assert.rejects(f.desk.handle('send', b), /desktop_changed/)
})
test('older answer and delayed stop cannot address a new native turn', async (t) => {
  const f = fixture(t)
  const first = await f.desk.handle('send', await f.prepare())
  f.calls[0].resolve({ sessionId: f.native.native, text: 'ok' })
  await tick()
  const next = await f.desk.handle('send', await f.prepare())
  const answer = { ...f.route, runId: next.runId, requestId: 'qa', answers: { q: ['yes'] } }
  f.calls[1].callback({ type: 'question', requestId: 'qa', questions: [{ id: 'q' }] })
  assert.equal(await f.desk.handle('stop', { ...f.route, runId: first.runId }), false)
  assert.equal(await f.desk.handle('answer', { ...answer, runId: first.runId }), false)
  assert.equal(await f.desk.handle('answer', { ...answer, requestId: 'old' }), false)
  assert.equal(await f.desk.handle('answer', answer), true)
  assert.equal(f.answers.length, 1)
  f.calls[1].callback({ type: 'questionClosed', requestId: 'qa' })
  assert.equal(await f.desk.handle('answer', answer), false)
  assert.equal(await f.desk.handle('stop', { ...f.route, runId: next.runId }), true)
  await tick()
  assert.deepEqual(f.cancel, [next.runId])
  assert.equal((await f.desk.handle('state', f.route)).status, 'cancelled')
})
test('a change of provider while waiting to resolve cancels even if the same selection becomes valid again', async (t) => {
  const f = fixture(t),
    data = await f.prepare()
  const pending = Promise.withResolvers()
  f.catalog.resolve = () => pending.promise
  const submitted = f.desk.handle('send', data)
  f.desk.invalidate('codex')
  pending.resolve({ ...f.native })
  await assert.rejects(submitted, /desktop_changed/)
  assert.equal(f.calls.length, 0)
})
test('scope revocation during an active turn invalidates state and ignores delayed output', async (t) => {
  const f = fixture(t),
    req = await f.desk.handle('send', await f.prepare())
  const { callback, opts } = f.calls[0]
  callback({ type: 'delta', text: 'private' })
  f.chat.access = 'full'
  f.desk.invalidate()
  assert.equal(opts.allowed(), false)
  f.chat.access = 'read'
  callback({ type: 'delta', text: 'late' })
  await tick()
  assert.equal(await f.desk.handle('state', f.route), null)
  assert.deepEqual(f.cancel, [req.runId])
  assert.doesNotMatch(JSON.stringify(f.events), /private|late/)
})
test('read-only clients and missing CLIs do not silently start fresh chats', async (t) => {
  const f = fixture(t)
  f.agents.nativeCapability = async () => ({ canSend: false, reason: 'desktop_unavailable' })
  const { canSend, route, reason } = await f.desk.handle('history', f.route)
  assert.equal(canSend, false)
  assert.equal(reason, 'desktop_unavailable')
  assert.equal(route.token, undefined)
  assert.equal(f.calls.length, 0)
})
test('desktop diagnostics never send raw stack traces, keys or local filenames into the renderer', async (t) => {
  const f = fixture(t)
  await f.desk.handle('send', await f.prepare())
  f.calls[0].reject(Error('hidden provider details'))
  await tick()
  assert.equal((await f.desk.handle('state', f.route)).error, 'desktop_failed')
  assert.doesNotMatch(JSON.stringify(f.events), /hidden provider/)
  f.catalog.history = async () => {
    throw Error('private metadata')
  }
  await assert.rejects(f.desk.handle('history', f.route), /^Error: desktop_failed$/)
})
test('a different native thread must not be folded into the original one', async (t) => {
  const f = fixture(t)
  await f.desk.handle('send', await f.prepare())
  f.calls[0].resolve({ sessionId: 'wrong', text: 'wrong conversation' })
  await tick()
  const r = await f.desk.handle('state', f.route)
  assert.equal(r.error, 'desktop_identity')
  assert.equal(r.content, '')
})

test('a second tab cannot obtain a fresh grant while the first submit is resolving', async (t) => {
  const f = fixture(t)
  const req = await f.prepare()
  const gate = Promise.withResolvers()
  f.catalog.resolve = async () => {
    const row = { ...f.native }
    await gate.promise
    return row
  }
  const submitting = f.desk.handle('send', req)
  const other = { ...f.route, chatId: 'work2', id: 'other-pane' }
  const overlap = await f.desk.handle('history', other)
  gate.resolve()
  await submitting
  f.calls[0].resolve({ sessionId: f.native.native, text: 'ok' })
  await tick()
  assert.equal(overlap.route.token, undefined)
  assert.equal(overlap.reason, 'desktop_busy')
  await assert.rejects(
    f.desk.handle('send', { ...req, ...other, token: overlap.route.token }),
    /desktop_changed/,
  )
  assert.equal(f.calls.length, 1)
  assert.ok((await f.prepare(other)).token)
})

test('a history read spanning a complete writer and revocation cannot renew an older ticket', async (t) => {
  const f = fixture(t)
  const owners = { work1: 'owner-1', work2: 'owner-2' }
  f.catalog.scope = ({ chatId }) => owners[chatId]
  const first = await f.prepare()
  const gate = Promise.withResolvers(),
    orig = f.catalog.history
  f.catalog.history = async () => {
    const value = await orig()
    await gate.promise
    return value
  }
  const reading = f.desk.handle('history', { ...f.route, chatId: 'work2', id: 'another' })
  await f.desk.handle('send', first)
  f.calls[0].resolve({ sessionId: f.native.native, text: 'ok' })
  await tick()
  // Eviction/removal of the cached receipt must not unlock an older page.
  owners.work1 = 'new-owner'
  f.desk.invalidate()
  gate.resolve()
  const result = await reading
  assert.equal(result.route.token, undefined)
})

test('a rejected preflight releases its writer reservation and never posts a prompt', async (t) => {
  const f = fixture(t),
    resolve = f.catalog.resolve
  f.catalog.resolve = async () => {
    throw Error('desktop_changed')
  }
  await assert.rejects(f.desk.handle('send', await f.prepare()), /desktop_changed/)
  assert.equal(f.calls.length, 0)
  f.catalog.resolve = resolve
  await f.desk.handle('send', await f.prepare())
  assert.equal(f.calls.length, 1)
})

test('only the latest complete unfiltered page authorizes a write and events retain its base revision', async (t) => {
  const f = fixture(t)
  for (const page of [{ query: 'match' }, { cursor: 'earlier' }]) {
    const result = await f.desk.handle('history', { ...f.route, ...page })
    assert.equal(result.route.token, undefined)
    assert.equal(result.canSend, false)
  }
  const h = await f.desk.handle('history', f.route)
  assert.equal(h.route.baseRevision, 'A')
  const started = await f.desk.handle('send', {
    ...f.route,
    token: h.route.token,
    updated: h.route.updated,
    access: 'read',
    text: 'same',
    confirmed: true,
  })
  assert.equal(started.baseRevision, 'A')
  f.calls[0].resolve({ sessionId: f.native.native, text: 'same' })
  await tick()
  f.native.revision = 'B'
  const next = await f.desk.handle('history', f.route)
  assert.equal(next.route.baseRevision, 'B')
  assert.equal(next.turn.baseRevision, 'A')
  assert.ok(f.events.every(({ p }) => p.baseRevision === 'A'))
})

test('account change during a question revokes answers, state, execution and delayed event publication', async (t) => {
  const f = fixture(t)
  let owner = 'first'
  f.catalog.scope = () => owner
  const current = await f.desk.handle('send', await f.prepare())
  const [{ opts, callback, resolve }] = f.calls
  callback({ type: 'question', requestId: 'stale', questions: [{ id: 'test' }] })
  owner = 'second'
  const count = f.events.length
  assert.equal(await f.desk.handle('state', f.route), null)
  assert.equal(
    await f.desk.handle('answer', {
      ...f.route,
      runId: current.runId,
      requestId: 'stale',
      answers: { test: ['a'] },
    }),
    false,
  )
  assert.equal(f.answers.length, 0)
  assert.equal(opts.allowed(), false)
  owner = 'first'
  assert.equal(opts.allowed(), false)
  resolve({ sessionId: f.native.native, text: 'private' })
  await tick()
  assert.equal(await f.desk.handle('state', f.route), null)
  assert.equal(f.events.length, count)
})

test('account and profile changes invalidate pending reads, grants and late preflight results', async (t) => {
  const f = fixture(t)
  let owner = 'first'
  f.catalog.scope = () => owner
  const stale = await f.prepare()
  owner = 'second'
  await assert.rejects(f.desk.handle('send', stale), /desktop_changed/)
  const gate = Promise.withResolvers()
  f.agents.nativeCapability = async () => {
    await gate.promise
    return { canSend: true }
  }
  const page = f.desk.handle('history', f.route)
  await tick()
  owner = 'third'
  gate.resolve()
  await assert.rejects(page, /desktop_changed/)
  const preflight = Promise.withResolvers()
  f.catalog.resolve = () => preflight.promise
  const send = f.desk.handle('send', await f.prepare())
  owner = 'fourth'
  preflight.resolve({ ...f.native })
  await assert.rejects(send, /desktop_changed/)
  assert.equal(f.calls.length, 0)
  f.catalog.scope = () => {
    throw Error('private profile')
  }
  await assert.rejects(f.desk.handle('history', f.route), /desktop_changed/)
})

test('scope revocation is independent per native provider on the same Work owner', async (t) => {
  const f = fixture(t)
  const profiles = { codex: 'account-a', claude: 'account-a' }
  f.catalog.scope = ({ agent }) => profiles[agent]
  const first = await f.prepare()
  const other = await f.prepare({ ...f.route, agent: 'claude' })
  profiles.claude = 'account-b'
  f.desk.invalidate()
  profiles.claude = 'account-a'
  await assert.rejects(f.desk.handle('send', other), /desktop_changed/)
  await f.desk.handle('send', first)
  assert.equal(f.calls.length, 1)
})

test('an answered question closes before model completion and cannot accidentally close the next identical question', async (t) => {
  const f = fixture(t)
  const { runId } = await f.desk.handle('send', await f.prepare())
  const [{ callback }] = f.calls
  const ask = (requestId) => callback({ type: 'question', requestId, text: 'same', questions: [{ id: 'q' }] })
  const answer = (requestId) =>
    f.desk.handle('answer', { ...f.route, runId, requestId, answers: { q: ['yes'] } })
  ask('one')
  assert.equal(await answer('one'), true)
  assert.equal((await f.desk.handle('state', f.route)).question, undefined)
  assert.equal(f.events.at(-1).p.question, undefined)
  assert.equal(await answer('one'), false)
  ask('two')
  const gate = Promise.withResolvers()
  let answered = 0
  f.agents.handle = async () => {
    answered++
    await gate.promise
    return true
  }
  const inFlight = answer('two')
  const duplicate = answer('two')
  ask('three')
  gate.resolve()
  assert.equal(await inFlight, true)
  assert.equal(await duplicate, false)
  assert.equal(answered, 1)
  assert.equal((await f.desk.handle('state', f.route)).question.requestId, 'three')
  f.agents.handle = async () => false
  assert.equal(await answer('three'), false)
  assert.equal((await f.desk.handle('state', f.route)).question.requestId, 'three')
})

test('live isolated catalog scope binds a real history route, pending answers and delivery to the original account', async (t) => {
  const fs = require('node:fs'),
    path = require('node:path'),
    os = require('node:os')
  const { randomUUID } = require('node:crypto')
  const { createCatalog } = require('../desktop/desktop-catalog.cjs')
  const { Questions, formFrom } = require('../desktop/agents-forms.cjs')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'native-account-'))
  const home = path.join(root, 'profile'),
    cwd = path.join(root, 'cwd'),
    native = randomUUID()
  const directory = path.join(home, '.claude', 'projects', 'demo')
  fs.mkdirSync(directory, { recursive: true })
  fs.mkdirSync(cwd)
  fs.writeFileSync(
    path.join(directory, native + '.jsonl'),
    JSON.stringify({
      accountId: 'first',
      sessionId: native,
      cwd,
      type: 'user',
      message: { role: 'user', content: 'demo' },
      timestamp: 1700000000000,
    }) + '\n',
  )
  const store = {
    chat: (id) => ({ id, agent: 'codex', work: true, mobile: false, archived: false, access: 'read', cwd }),
  }
  let account = 'first',
    questions,
    allowed,
    calls = 0
  const catalog = createCatalog({ root, store, home, env: {}, accountFor: () => account })
  const gate = Promise.withResolvers()
  const ask = (id) =>
    questions.ask(
      id,
      formFrom('item/tool/requestUserInput', { questions: [{ id: 'pick', question: 'test' }] }),
      () => calls++,
    )
  const agents = {
    nativeCapability: () => ({ canSend: true }),
    nativeRun: (p, emit) => {
      allowed = p.allowed
      questions = new Questions(emit)
      ask('one')
      return gate.promise
    },
    handle: async (_, p) => questions.answer(p),
    cancel: () => true,
  }
  const events = []
  const desk = createNativeWork({ store, agents, catalog, emit: (_, p) => events.push(p) })
  t.after(async () => {
    gate.resolve({ sessionId: native, text: 'done' })
    desk.dispose()
    await catalog.dispose()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })
  const ctx = { chatId: 'example', sourceAgent: 'codex', agent: 'claude', cwd }
  const list = await desk.handle('list', ctx)
  const target = { ...ctx, id: list.items[0].id }
  const { route } = await desk.handle('history', target)
  const turn = await desk.handle('send', {
    ...target,
    text: 'example',
    confirmed: true,
    access: 'read',
    updated: route.updated,
    token: route.token,
  })
  const answer = (requestId) =>
    desk.handle('answer', { ...target, runId: turn.runId, requestId, answers: { pick: ['yes'] } })
  assert.equal(await answer(turn.question.requestId), true)
  assert.equal(calls, 1)
  assert.equal((await desk.handle('state', target)).question, undefined)
  ask('two')
  const last = events.at(-1).question.requestId
  const count = events.length
  account = 'second'
  await assert.rejects(desk.handle('history', target), /desktop_changed/)
  assert.equal(await desk.handle('state', target), null)
  assert.equal(await answer(last), false)
  assert.equal(calls, 1)
  assert.equal(allowed(), false)
  gate.resolve({ sessionId: native, text: 'done' })
  await tick()
  assert.equal(events.length, count)
})
