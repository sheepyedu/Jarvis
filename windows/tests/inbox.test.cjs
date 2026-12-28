'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path'),
  fs = require('node:fs'),
  os = require('node:os')
const { EventEmitter } = require('node:events')
const { setTimeout: delay } = require('node:timers/promises')
const { createStore } = require('../desktop/chats.cjs')
const { createNotifications, shortcut, attachWake } = require('../desktop/notifications.cjs')
function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'qa-inbox-'))
  let store,
    hub,
    locked = false,
    fail = false
  const drops = [],
    mobile = [],
    events = []
  class Note extends EventEmitter {
    static isSupported() {
      return true
    }
    constructor(o) {
      super()
      this.data = o
      drops.push(this)
    }
    show() {
      if (fail) throw Error('rejected')
    }
  }
  function boot() {
    hub?.dispose()
    store?.close()
    store = createStore(root)
    hub = createNotifications({
      store,
      Notification: Note,
      show: () => events.push(['restore']),
      emit: (...e) => events.push(e),
      phone: (p) => mobile.push(p),
      locked: () => locked,
    })
  }
  boot()
  t.after(() => {
    hub.dispose()
    store.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8 })
  })
  return {
    get hub() {
      return hub
    },
    get store() {
      return store
    },
    boot,
    root,
    drops,
    mobile,
    events,
    lock: () => (locked = true),
    fail: (x) => (fail = x),
  }
}
const reply = (extra = {}) => ({
  chatId: 'chatA',
  noticeId: 'turn1',
  title: 'Sensitive subject',
  body: 'Private content',
  ...extra,
})
test('UI restored from opaque receipts after restart, never snapshot the name or body', async (t) => {
  const f = fixture(t)
  f.store.save({ id: 'chatA', updated: 1, title: 'sample' })
  const result = f.hub.submit(reply())
  f.drops[0].emit('show')
  assert.equal(await result, true)
  assert.equal(f.mobile[0].title, 'Jarvis')
  assert.doesNotMatch(JSON.stringify(f.drops[0].data), /Private|Sensitive/)
  const old = f.hub.items()
  assert.doesNotMatch(JSON.stringify(old), /Private|Sensitive|turn1/)
  f.boot()
  assert.deepEqual(f.hub.items(), old)
  assert.equal(await f.hub.submit(reply()), true)
  assert.equal(f.drops.length, 1)
  assert.equal(f.mobile.length, 1)
  f.store.remove('chatA')
  assert.deepEqual(f.hub.items(), [])
  assert.equal(f.hub.resolve(old[0].id), null)
})
test('mobile and desktop preview opt-in is ignored when the workstation is locked', async (t) => {
  const f = fixture(t)
  f.store.save({ id: 'chatA', updated: 1 })
  f.store.put('settings', { notificationDetails: true })
  f.hub.submit(reply())
  assert.equal(f.drops[0].data.title, 'Sensitive subject')
  f.lock()
  f.hub.submit(reply({ noticeId: 'turn2' }))
  assert.equal(f.drops[1].data.title, 'Jarvis')
  assert.equal(f.mobile[1].title, 'Jarvis')
})
test('native click arriving while renderer is detached resumes on listener handshake, newest click wins', async (t) => {
  const f = fixture(t)
  for (const chatId of ['A', 'B']) {
    f.store.save({ id: chatId, updated: 1 })
    const x = f.hub.submit(reply({ chatId }))
    f.drops.at(-1).emit('click')
    assert.equal(await x, true)
  }
  const routes = () => f.events.filter((x) => x[0] === 'inbox.open')
  assert.equal(routes().length, 0)
  f.hub.ready()
  assert.equal(routes().length, 1)
  assert.deepEqual(f.hub.resolve(routes()[0][1]), { chatId: 'B' })
  f.hub.detach()
  f.hub.ready()
  assert.equal(routes().length, 1)
})
test('read pointer consumes prior turns in the same chat but never newer completions or different chats', async (t) => {
  const f = fixture(t)
  for (const id of ['A', 'B']) f.store.save({ id, updated: 1 })
  f.store.put('settings', { notify: false })
  for (const [i, k] of ['A', 'B', 'A', 'B', 'A'].entries())
    await f.hub.submit(reply({ chatId: k, noticeId: String(i) }))
  const [latest, b] = f.hub.items()
  f.hub.read(f.hub.items()[2].id)
  assert.deepEqual(
    f.hub.items().map((x) => x.read),
    [false, false, true, false, true],
  )
  f.hub.read(b.id, true)
  assert.equal(f.hub.items().find((r) => r.id === latest.id).read, false)
  assert.equal(f.mobile.length + f.drops.length, 0)
})
test('native send throw, concurrent retry and failed callback do not duplicate the inbox or mobile push', async (t) => {
  const f = fixture(t)
  f.store.save({ id: 'chatA', updated: 1 })
  f.fail(true)
  assert.equal(await f.hub.submit(reply()), false)
  f.fail(false)
  const first = f.hub.submit(reply()),
    second = f.hub.submit(reply())
  f.drops.at(-1).emit('failed')
  assert.deepEqual(await Promise.all([first, second]), [false, false])
  assert.equal(f.drops.length, 2)
  const third = f.hub.submit(reply())
  f.drops.at(-1).emit('show')
  assert.equal(await third, true)
  assert.deepEqual([f.hub.items().length, f.mobile.length], [1, 1])
})
test('schedule, dream and diagnostic routes survive reload without executable arguments', async (t) => {
  const f = fixture(t)
  f.store.put('settings', { notify: false })
  for (const [p, target] of [
    [{ kind: 'scheduled' }, { page: 'todos', initial: 'scheduled' }],
    [
      { page: 'dream', initial: 'messages' },
      { page: 'dream', initial: 'messages' },
    ],
    [
      { page: 'dream', initial: 'overview' },
      { page: 'dream', initial: 'overview' },
    ],
    [{ kind: 'test' }, { page: 'inbox' }],
  ]) {
    await f.hub.submit({ ...p, body: 'untrusted', title: 'secret' })
    assert.deepEqual(f.hub.resolve(f.hub.items()[0].id), target)
  }
  assert.equal(f.hub.resolve('file:///ignored'), null)
})
test('access cleanup and receipt paging under repeated messages', async (t) => {
  const f = fixture(t)
  f.store.save({ id: 'chatA', updated: 1 })
  f.store.transaction(() => {
    for (let i = 0; i < 2111; i++) f.store.inbox.add(reply({ noticeId: String(i) }), i)
  })
  const items = f.hub.items()
  assert.equal(items.length, 2048)
  assert.equal(items[0].at, 2110)
  assert.equal(items.at(-1).at, 63)
  f.store.remove('chatA')
  assert.equal(f.hub.items().length, 0)
})
test('shortcut cleanup never replaces an unrelated file, a startup command or another app', (t) => {
  const f = fixture(t)
  let details,
    writes = 0
  const shell = {
    readShortcutLink() {
      return details
    },
    writeShortcutLink(file, action, opts) {
      fs.writeFileSync(file, 'test')
      writes++
      details = opts
      return true
    },
  }
  const at = (exe) => shortcut({ shell, folder: f.root, exe, sandbox: true })
  assert.equal(at('A').install(), 'ready')
  assert.equal(at('A').install(), 'ready')
  assert.equal(writes, 1)
  assert.equal(at('B').status(), 'moved')
  assert.equal(at('B').install(), 'ready')
  details.args = 'unrelated'
  assert.throws(() => at('B').install(), /conflict/)
  details.args = ''
  details.appUserModelId = 'Unrelated'
  assert.throws(() => at('B').install(), /conflict/)
  assert.equal(writes, 2)
})
test('resume and unlock coalesce, no live background handlers after dispose', async () => {
  const power = new EventEmitter()
  let calls = 0
  const detach = attachWake(power, () => {
    calls++
    throw Error('transient')
  })
  power.emit('resume')
  power.emit('unlock-screen')
  await delay(260)
  assert.equal(calls, 1)
  power.emit('unlock-screen')
  detach()
  await delay(200)
  assert.equal(calls, 1)
  for (const k of ['resume', 'unlock-screen']) assert.equal(power.listenerCount(k), 0)
})
test('a deleted Work target still delivers its failed schedule without reviving the chat', async (t) => {
  const f = fixture(t)
  f.store.save({ id: 'chatA', work: true, updated: 1 })
  f.store.remove('chatA')
  assert.equal(await f.hub.submit(reply()), true)
  assert.equal(f.drops.length, 0)
  for (const kind of ['failed', 'scheduled']) {
    const receipt = f.hub.submit(reply({ kind }))
    f.drops.at(-1).emit('show')
    assert.equal(await receipt, true)
    assert.equal(f.mobile.at(-1).chatId, undefined)
    assert.equal(f.hub.items()[0].chatId, null)
    assert.deepEqual(f.hub.resolve(f.hub.items()[0].id), { page: 'todos', initial: 'scheduled' })
  }
  assert.equal(f.drops.length, 2)
})
test('mobile destination comes from trusted Work state, never a supplied work flag', async (t) => {
  const f = fixture(t)
  for (const work of [false, true]) {
    f.store.save({ id: 'chatA', work, updated: 1 })
    const sent = f.hub.submit(reply({ work: !work, noticeId: String(work) }))
    f.drops.at(-1).emit('show')
    await sent
    assert.equal(f.mobile.at(-1).work, work)
    assert.equal(f.mobile.at(-1).chatId, 'chatA')
  }
})
test('a missing shell folder never blocks startup or writes to cwd, and can recover', (t) => {
  const f = fixture(t)
  let calls = 0
  const api = shortcut({
    folder() {
      if (++calls <= 2) throw Error('user profile offline')
      if (calls === 3) return '.'
      return f.root
    },
    shell: {},
    exe: path.join(f.root, 'Jarvis.exe'),
    sandbox: false,
  })
  assert.equal(calls, 0)
  assert.equal(api.status(), 'unavailable')
  assert.throws(() => api.install(), /shortcut_unavailable/)
  assert.equal(api.status(), 'unavailable')
  assert.equal(api.status(), 'missing')
  assert.ok(!fs.existsSync(path.join(f.root, 'Jarvis.lnk')))
})
