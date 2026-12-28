'use strict'
// Provision a fresh desktop-protocol conversation using the installed CLI,
// then close the origin process. Resume it in a new process through the actual
// catalog and IPC handler. The only model is the loopback Responses fixture.
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { once } = require('node:events')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { createAgents } = require('../desktop/agents.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createNativeWork } = require('../desktop/native-work.cjs')
const { createCatalog } = require('../desktop/desktop-catalog.cjs')
const bin = process.env.JARVIS_OFFLINE_CODEX
const delay = (ms) => new Promise((r) => setTimeout(r, ms))
const observe = async (fn) => {
  for (let i = 0; i < 150; i++) {
    const v = await fn()
    if (v) return v
    await delay(60)
  }
  throw Error('fixture did not settle')
}
const { loopback, start, configure } = require('./native-codec.cjs')
if (bin)
  test(
    'Real Codex app-server · Desktop list, history and same thread continuation over loopback',
    { timeout: 45000 },
    async (t) => {
      assert(path.isAbsolute(bin))
      const root = fs.realpathSync(
        fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'cli-native-')),
      )
      const old = { ...process.env }
      const profile = path.join(root, 'profile'),
        work = path.join(root, 'project'),
        app = path.join(root, 'Jarvis')
      for (const dir of [profile, work, app]) fs.mkdirSync(dir)
      for (const key of Object.keys(process.env))
        if (
          !/^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE|LANG|LC_ALL|TZ|PATH|ProgramFiles)$/i.test(
            key,
          )
        )
          delete process.env[key]
      Object.assign(process.env, {
        HOME: profile,
        USERPROFILE: profile,
        TEMP: root,
        TMP: root,
        TMPDIR: root,
        CODEX_HOME: profile,
        APPDATA: profile,
        LOCALAPPDATA: profile,
        HTTP_PROXY: 'http://127.0.0.1:1',
        HTTPS_PROXY: 'http://127.0.0.1:1',
        NO_PROXY: '127.0.0.1',
      })
      const requests = []
      const server = loopback(requests)
      let store, agents, desk
      t.after(async () => {
        desk?.dispose()
        agents?.dispose()
        store?.close()
        server.closeAllConnections()
        server.close()
        for (const key of Object.keys(process.env)) if (!Object.hasOwn(old, key)) delete process.env[key]
        Object.assign(process.env, old)
        await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 15, retryDelay: 100 })
      })
      server.listen(0, '127.0.0.1')
      await once(server, 'listening')
      configure(profile, server)
      const id = await start(work)
      assert.equal(requests.length, 1)
      store = createStore(app)
      const chats = createChats({ store, root: app, emit() {} })
      const owner = chats.create({ agent: 'codex', work: true, cwd: work, title: 'INTERNAL_ONLY' })
      const memory = new Map()
      agents = createAgents({
        store,
        root: app,
        getSecret: (k) => memory.get(k),
        setSecret: (k, v) => memory.set(k, v),
      })
      await agents.handle('configure', { agent: 'codex', path: bin })
      const catalog = createCatalog({ root: app, store })
      desk = createNativeWork({ store, catalog, agents })
      const ctx = { chatId: owner.id, agent: 'codex', sourceAgent: 'codex', cwd: work }
      const rows = await desk.handle('list', ctx)
      assert.equal(rows.items.length, 1)
      const entry = { ...ctx, id: rows.items[0].id }
      assert.equal((await catalog.resolve(entry)).native, id)
      const before = await desk.handle('history', entry)
      assert.deepEqual(
        before.items.map((m) => m.content),
        ['NATIVE_INPUT_1', 'NATIVE_REPLY_1'],
      )
      assert.equal(before.canSend, true, before.reason)
      const r = await desk.handle('send', {
        ...entry,
        token: before.route.token,
        updated: before.route.updated,
        text: 'NATIVE_INPUT_2',
        access: 'read',
        confirmed: true,
      })
      const done = await observe(async () => {
        const state = await desk.handle('state', entry)
        return state?.status !== 'running' && state
      })
      assert.equal(done.runId, r.runId)
      assert.equal(done.status, 'done', done.error)
      assert.equal(done.content, 'NATIVE_REPLY_2')
      assert.equal(requests.length, 2)
      assert.deepEqual(requests[1], { first: true, second: true, previous: true, leak: false })
      assert.equal(store.history(owner.id).length, 0)
      const after = await desk.handle('history', entry)
      assert.deepEqual(
        after.items.map((m) => m.content),
        ['NATIVE_INPUT_1', 'NATIVE_REPLY_1', 'NATIVE_INPUT_2', 'NATIVE_REPLY_2'],
      )
      assert.equal((await catalog.resolve(entry)).native, id)
    },
  )
