'use strict'
const test = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { EventEmitter } = require('node:events')
const { createDesktop } = require('../desktop/agents-desktop.cjs')
const { createAgents } = require('../desktop/agents.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const {
  desktopEnvironment,
  desktopExecutable,
  launchDesktop,
  providers,
} = require('../desktop/agents-platform.cjs')

function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-desktop-'))
  const store = createStore(root)
  const chats = createChats({ root, store, sandbox: true, emit() {} })
  const work = chats.create({ work: true, agent: 'codex', title: 'QA Work', cwd: root })
  const args = { chatId: work.id, sourceAgent: work.agent, cwd: root, agent: 'claude' }
  const program = path.join(root, 'QA 中文 Desktop', 'Claude.exe')
  fs.mkdirSync(path.dirname(program))
  fs.writeFileSync(program, 'Not an executable. Test metadata only.', { mode: 0o700 })
  const config = { read: () => ({ desktopPath: program }) }
  const calls = []
  const launch = async (...args) => {
    calls.push(args)
    return { opened: true, agent: args[0] }
  }
  const desktop = createDesktop({ store, root, config, launch })
  t.after(() => {
    store.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 50 })
  })
  return { root, store, chats, args, work, program, config, calls, desktop }
}
test('inspecting a registered Desktop client cannot launch it or expose executable details', async (t) => {
  const { desktop, args, calls, program } = fixture(t)
  assert.deepEqual(await desktop({ ...args, action: 'inspect' }), {
    agent: 'claude',
    available: true,
    configured: true,
    simulated: false,
  })
  assert.equal(calls.length, 0)
  fs.unlinkSync(program)
  assert.equal((await desktop({ ...args, action: 'inspect' })).available, false)
  await assert.rejects(desktop(args), /desktop_path/)
  assert.equal(calls.length, 0)
})
test('an external launch keeps the Work identity, client, grant, queue, draft and history untouched', async (t) => {
  const { desktop, args, store, calls, program, root, work } = fixture(t)
  store.save({
    ...work,
    sessionId: 'QA-SAVED-SESSION',
    draft: 'QA private text',
    draftAttachments: ['not for Desktop'],
    queue: [{ prompt: 'Do not send me' }],
  })
  const before = store.chat(work.id)
  assert.deepEqual(await desktop({ ...args, action: 'open' }), { opened: true, agent: 'claude' })
  assert.deepEqual(calls, [['claude', fs.realpathSync(root), program]])
  assert.deepEqual(store.chat(work.id), before)
  assert.deepEqual(store.history(work.id), [])
})
test('reject stale, archived, deleted, remote, mobile, ordinary or forged launch contexts before inspecting any installation', async (t) => {
  const { desktop, args, store, work, config, calls } = fixture(t)
  let reads = 0
  config.read = () => {
    reads++
    throw Error('must not read credentials')
  }
  for (const patch of [
    { chatId: '' },
    { sourceAgent: 'dsh' },
    { cwd: path.join(args.cwd, 'changed') },
    { host: { host: 'qa.invalid' } },
    { agent: 'bad' },
    { action: 'resume' },
    { prompt: 'untrusted' },
    { path: 'wrong.exe' },
  ])
    await assert.rejects(desktop({ ...args, ...patch }))
  for (const patch of [
    { host: { host: 'qa.invalid' } },
    { archived: true },
    { work: false },
    { mobile: true },
    { cwd: '' },
    { agent: 'claude' },
  ]) {
    store.save({ ...work, ...patch })
    for (const action of ['inspect', 'open'])
      await assert.rejects(desktop({ ...args, action }), /desktop_(context|remote)/)
  }
  store.remove(work.id)
  await assert.rejects(desktop(args), /desktop_context/)
  assert.equal(reads, 0)
  assert.equal(calls.length, 0)
})
test('unavailable workspace cannot launch into a default directory', async (t) => {
  const { store, desktop, args, work, calls } = fixture(t)
  const cwd = path.join(args.cwd, 'removed')
  store.save({ ...work, cwd })
  await assert.rejects(desktop({ ...args, cwd }), /desktop_workspace/)
  assert.equal(calls.length, 0)
})
test('deduplicate in-flight launch and permit explicit retry after a sanitized failure', async (t) => {
  const f = fixture(t)
  let reject,
    tries = 0
  const desktop = createDesktop({
    ...f,
    launch: async () => {
      if (tries++) return { opened: true }
      return new Promise((_, fail) => {
        reject = fail
      })
    },
  })
  const pending = desktop(f.args)
  await assert.rejects(desktop(f.args), /desktop_starting/)
  reject(Error('private path and diagnostics'))
  await assert.rejects(pending, { message: 'desktop_launch_failed' })
  assert.deepEqual(await desktop(f.args), { opened: true })
  assert.equal(tries, 2)
})
test('QA service checks persisted local Work on all five launchers and rejects a hidden remote target', async (t) => {
  const { store, root, work, args } = fixture(t)
  const service = createAgents({ store, root, sandbox: true })
  t.after(() => service.dispose())
  for (const agent of Object.keys(providers)) {
    assert.deepEqual(await service.handle('desktop', { ...args, agent, action: 'inspect' }), {
      agent,
      simulated: true,
      available: true,
    })
    assert.deepEqual(await service.handle('desktop', { ...args, agent }), {
      agent,
      simulated: true,
      opened: false,
    })
  }
  await assert.rejects(service.handle('desktop', { agent: 'codex' }), /desktop_context/)
  store.save({ ...work, host: { host: 'qa.invalid' } })
  await assert.rejects(service.handle('desktop', args), /desktop_remote/)
})
test('automatic discovery supports all configured Windows locations and never replaces an explicit missing path', (t) => {
  const { root } = fixture(t)
  const env = { LOCALAPPDATA: path.join(root, 'local') }
  for (const [name, { desktop }] of Object.entries(providers)) {
    const file = path.join(env.LOCALAPPDATA, 'Programs', desktop[0])
    fs.mkdirSync(path.dirname(file), { recursive: true })
    fs.writeFileSync(file, 'QA fixture', { mode: 0o700 })
    assert.equal(desktopExecutable(name, '', env), file)
    assert.equal(desktopExecutable(name, file + '.gone', env), '')
  }
})
test('launch uses a literal executable and empty argv with an isolated environment', async (t) => {
  const { program, root } = fixture(t)
  const child = new EventEmitter()
  let unref = false
  child.unref = () => {
    unref = true
  }
  const pending = launchDesktop('claude', root, program, (file, args, opts) => {
    assert.equal(file, program)
    assert.deepEqual(args, [])
    assert.equal(opts.shell, false)
    assert.equal(opts.cwd, root)
    assert.equal(opts.detached, true)
    assert.equal(opts.stdio, 'ignore')
    assert.ok(opts.env)
    return child
  })
  child.emit('spawn')
  assert.deepEqual(await pending, { agent: 'claude', opened: true })
  assert.equal(unref, true)
})
test('desktop environment keeps OS and command lookup dependencies without inheriting API keys, injected arguments or proxy credentials', () => {
  const keep = {
    Path: 'C:\\Tools',
    USERPROFILE: 'C:\\local',
    ComSpec: 'cmd.exe',
    PATHEXT: '.EXE',
    APPDATA: 'QA',
    SystemRoot: 'C:\\Windows',
    HTTPS_PROXY: 'http://localhost:9000',
    NO_PROXY: 'localhost',
  }
  const drop = {
    ELECTRON_RUN_AS_NODE: '1',
    NODE_OPTIONS: 'private',
    JARVIS_QA: 'private',
    OPENAI_API_KEY: 'private',
    CLAUDE_CODE_OAUTH_TOKEN: 'private',
    GEMINI_API_KEY: 'private',
    HTTP_PROXY: 'https://token:private@qa.invalid',
    ALL_PROXY: 'http://qa.invalid/hidden',
  }
  assert.deepEqual({ ...desktopEnvironment({ ...keep, ...drop }) }, keep)
})

test('Work landing · fetch one live target even with 5000 other chats or tied timestamps', async (t) => {
  const { store, chats, work } = fixture(t)
  const next = chats.create({ work: true, title: 'Second' })
  const at = Date.now()
  store.transaction(() => {
    for (let i = 0; i < 5000; i++)
      store.save({ ...work, id: 'regular-' + i, work: false, updated: at + 5 })
    store.save({ ...work, id: 'invalid-mobile', mobile: true, updated: at + 4 })
    store.save({ ...work, id: 'hidden-work', archived: true, updated: at + 3 })
    store.save({ ...work, updated: at })
    store.save({ ...next, updated: at })
  })
  const expected = store.list().find((c) => c.work && !c.archived && !c.mobile)
  store.list = () => assert.fail('Do not materialize all chats on Work landing')
  const enter = () => chats.handle('create', { work: true, landing: true })
  assert.deepEqual(await enter(), expected)
  store.save({ ...next, updated: at + 1 })
  assert.equal((await enter()).id, next.id)
  store.save({ ...next, archived: true })
  store.save({ ...work, archived: true })
  assert.equal(store.latestWork(), undefined)
  const fresh = await enter()
  assert.ok(fresh.work && !fresh.archived && !fresh.mobile)
  assert.equal((await enter()).id, fresh.id)
})
