'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { mkdtempSync, rmSync } = require('node:fs')
const { join } = require('node:path')
const { tmpdir } = require('node:os')
const { createStore, localDay, dayKey, day } = require('../desktop/life-store.cjs')
const { createDream } = require('../desktop/life-dream.cjs')
const { previousEvening } = require('../desktop/life-dream-notices.cjs')
const minute = 60000,
  hour = 60 * minute
function time(d, h, m = 0) {
  const date = new Date(localDay(d))
  date.setHours(h, m, 0, 0)
  return date.getTime()
}
const morning = time('2027-03-14', 8),
  noon = time('2027-03-14', 12)
function fixture(t) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'dream-wake-'))
  const f = { at: noon, idle: 0, locked: false, sent: [], calls: 0 }
  const deps = {
    root,
    sandbox: true,
    now: () => f.at,
    idleSeconds: () => f.idle,
    isLocked: () => f.locked,
    emit() {},
    change() {},
    notify(p) {
      f.sent.push(p)
      return f.submit?.(p)
    },
    connectors: {
      handle: async (method, args) => (f.connector ? f.connector(method, args) : { accounts: [] }),
    },
    agents: {
      cancel() {},
      run: async (o) => {
        f.calls++
        return f.agent ? f.agent(o) : simulate(o)
      },
    },
  }
  async function simulate(o) {
    for (const row of o.script || []) if (row.tool) await o.onTool(row.tool, row.arguments)
    return {}
  }
  f.simulate = simulate
  f.open = () => {
    f.db = createStore(root, deps.now)
    f.d = createDream({ ...deps, db: f.db })
  }
  f.open()
  f.set = (patch) => f.db.put('config', 'dream', { ...f.db.get('config', 'dream'), ...patch })
  f.set({
    authorized: true,
    cursor: noon - hour,
    sources: ['jarvis'],
    next: noon + hour,
    retry: { code: 'quota_exhausted', count: 1, next: noon + day, quotaResetAt: noon + day - 5000 },
  })
  f.restart = () => {
    f.d.dispose()
    f.db.db.close()
    f.open()
  }
  f.note = (id, extra = {}) =>
    f.db.put('notice', id, {
      id,
      at: f.at,
      queued: true,
      read: false,
      notified: false,
      type: 'suggestion',
      title: 'PRIVATE_TITLE',
      text: 'PRIVATE_TEXT',
      ...extra,
    })
  f.feed = (id = 'event') => f.db.ingest([{ source: 'jarvis', id, at: f.at - 1000, body: 'synthetic' }])
  t.after(() => {
    f.d.dispose()
    f.db.db.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })
  return f
}
test('morning catch-up groups only last local night, persists across restart and never reads cards for the user', async (t) => {
  const f = fixture(t)
  f.idle = 7200
  f.at = time('2027-03-13', 21, 59)
  f.note('old')
  f.at = time('2027-03-13', 22)
  f.note('first')
  f.note('read', { read: true })
  f.note('dismissed', { dismissedAt: f.at })
  f.note('replay', { replay: true })
  await f.d.tick()
  f.at = morning - minute
  f.note('second')
  await f.d.tick()
  f.restart()
  f.at = morning
  f.locked = true
  await f.d.tick()
  assert.equal(f.sent.length, 0)
  f.locked = false
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  assert.equal(f.calls, 0)
  assert.doesNotMatch(JSON.stringify(f.sent), /PRIVATE/)
  for (const id of ['first', 'second']) {
    const row = f.db.get('notice', id)
    assert.equal(row.deliveryId, f.sent[0].noticeId)
    assert.equal(row.read, false)
    assert.equal(row.notified, morning)
  }
  for (const id of ['old', 'read', 'dismissed', 'replay'])
    assert.equal(f.db.get('notice', id).notified, false)
  f.restart()
  f.at += hour
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  assert.equal(f.d.state().retry.quotaResetAt, noon + day - 5000)
})
for (const key of ['2027-03-14', '2027-11-07'])
  test('previous local evening across ' + key, () => {
    const d = new Date(previousEvening(time(key, 9)))
    assert.equal(dayKey(d), dayKey(localDay(key, -1)))
    assert.equal(d.getHours(), 22)
  })
test('night requires fresh activity and half-hour spacing across midnight', async (t) => {
  const f = fixture(t)
  f.at = time('2027-03-13', 23, 50)
  f.note('one')
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  f.at = time('2027-03-14', 0, 10)
  f.note('two')
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  f.at = time('2027-03-14', 0, 21)
  f.idle = 900
  f.note('third')
  f.db.ingest([{ source: 'jarvis', id: 'incoming', at: f.at - 200, mine: false, body: 'PRIVATE' }])
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  f.db.ingest([{ source: 'jarvis', id: 'mine', at: f.at - 100, mine: true, body: 'PRIVATE' }])
  await f.d.tick()
  assert.equal(f.sent.length, 2)
  assert.equal(f.db.get('notice', 'two').notified, false)
  f.at = morning
  await f.d.tick()
  assert.equal(f.sent.length, 3)
})
test('a dozen notification slots count grouped messages once and never exceed the daily cap', async (t) => {
  const f = fixture(t)
  for (let i = 0; i < 14; i++) {
    f.at = morning + i * 30 * minute
    f.note('a' + i)
    f.note('b' + i)
    await f.d.tick()
    await f.d.tick()
  }
  assert.equal(f.sent.length, 12)
  assert.equal(new Set(f.sent.map((n) => n.noticeId)).size, 12)
  assert.equal(f.db.get('notice', 'b11').notified, f.db.get('notice', 'a11').notified)
  assert.equal(f.db.get('notice', 'b12').notified, false)
  assert.equal(f.d.state().noticeCheck.reason, 'limited')
})
test('an explicit refusal rolls back the batch, preserves read status and retries after one minute', async (t) => {
  const f = fixture(t)
  let answer
  f.submit = () =>
    new Promise((resolve) => {
      answer = resolve
    })
  f.note('one')
  f.note('two')
  await f.d.tick()
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  const other = f.sent[0].noticeId === 'one' ? 'two' : 'one'
  f.db.put('notice', other, { ...f.db.get('notice', other), read: true })
  answer(false)
  await new Promise((r) => setImmediate(r))
  assert.equal(f.db.get('notice', other).read, true)
  assert.equal(f.db.get('notice', 'one').notified, false)
  f.restart()
  f.submit = () => true
  f.at += minute - 1
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  f.at++
  await f.d.tick()
  assert.equal(f.sent.length, 2)
  assert.equal(f.sent[0].noticeId, f.sent[1].noticeId)
})
test('paused, disabled, and revoked notice routes never wake the provider or replay opted-out rows', async (t) => {
  const f = fixture(t)
  f.d.pause(true)
  f.note('paused')
  await f.d.tick()
  assert.equal(f.sent.length, 0)
  f.d.pause(false)
  f.d.config({ notifications: false })
  await f.d.tick()
  f.at += minute
  f.d.config({ notifications: true })
  f.note('revoked', { access: 'expired' })
  await f.d.tick()
  assert.equal(f.sent.length, 0)
  f.d.config({ auto: false })
  f.note('auto')
  await f.d.tick()
  assert.equal(f.sent.length, 0)
  assert.equal(f.calls, 0)
})
test('reminder eligibility is re-read after sleep, private links and changed priorities stay hidden', async (t) => {
  const f = fixture(t)
  f.idle = 7200
  f.at = morning - hour
  const a = f.db.todo({ text: 'Ordinary', priority: 5, due: morning + 4 * hour })
  const b = f.db.todo({ text: 'To close', priority: 5, due: morning + hour })
  const c = f.db.todo({ text: 'Hidden', priority: 5, due: morning + hour })
  const secret = f.db.memory({ category: 'tasks', title: 'Private', isPrivate: true })
  await f.d.tick()
  f.db.todo({ id: a.id, priority: 1 })
  f.db.todo({ id: b.id, finished: morning - 1 })
  f.db.put('todo', c.id, { ...c, memoryId: secret.id })
  f.at = morning
  await f.d.tick()
  assert.equal(f.sent.length, 0)
  assert.equal(f.d.messages().length, 0)
  f.at = morning + 2 * hour
  f.idle = 0
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  assert.doesNotMatch(JSON.stringify(f.sent), /Ordinary|Hidden|Private/)
})
test('an ongoing provider call cannot monopolize morning catch-up', async (t) => {
  const f = fixture(t)
  f.at = morning - minute
  f.set({ cursor: f.at - hour, retry: null, next: f.at + hour })
  f.note('night')
  f.feed()
  let unblock
  const started = Promise.withResolvers()
  f.agent = async (o) => {
    started.resolve()
    await new Promise((resolve) => {
      unblock = resolve
    })
    return f.simulate(o)
  }
  const work = f.d.launch({}, true)
  await started.promise
  f.at = morning
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  unblock()
  await work
  assert.equal(f.calls, 1)
  assert.equal(f.sent.length, 1)
})
test('clock rollback rebases relative waits, not absolute quota windows or high-water marks', async (t) => {
  const f = fixture(t)
  const anchor = noon + day
  f.set({
    cursor: anchor,
    next: anchor + 2 * hour,
    retry: { code: 'provider_offline', count: 1, scheduledAt: anchor, next: anchor + minute },
  })
  await f.d.tick()
  assert.equal(f.d.state().next, noon + 2 * hour)
  assert.equal(f.d.state().retry.next, noon + minute)
  f.set({
    retry: {
      code: 'quota_exhausted',
      scheduledAt: anchor,
      quotaResetAt: anchor + day,
      next: anchor + day + 5000,
    },
  })
  await f.d.tick()
  assert.equal(f.d.state().retry.next, anchor + day + 5000)
  f.set({ retry: null })
  f.feed()
  const run = await f.d.launch({}, true)
  assert.ok(run.since <= run.until)
  assert.equal(f.d.state().cursor, anchor)
  assert.equal((await f.d.launch({}, true)).total, 0)
})
test('rolling the clock back does not permit immediate repeat alerts or block them until tomorrow', async (t) => {
  const f = fixture(t)
  f.note('first')
  await f.d.tick()
  f.at -= day
  f.note('after')
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  f.restart()
  f.at += 30 * minute
  await f.d.tick()
  assert.equal(f.sent.length, 2)
})
for (const mode of ['user', 'increment', 'outage'])
  test('background scan yields before model invocation on ' + mode, async (t) => {
    const f = fixture(t)
    f.idle = 600
    f.set({ retry: null, backlog: [{ key: '2027-03-12', arrived: noon - hour }], next: noon + hour })
    f.connector = async () => {
      if (mode === 'user') f.idle = 2
      if (mode === 'increment') f.at = noon + hour
      if (mode === 'outage') throw Error('simulated')
      return { accounts: [] }
    }
    if (mode === 'outage') await assert.rejects(f.d.tick(), /source_unavailable/)
    else await f.d.tick()
    assert.equal(f.calls, 0)
    const s = f.d.state()
    assert.equal(s.backlog.length, 1)
    assert.equal(s.pending, null)
    assert.equal(s.cursor, noon - hour)
    if (mode === 'outage') {
      assert.equal(s.retry, null)
      assert.equal(s.backlog[0].nextAttemptAt, noon + 15 * minute)
      assert.equal(s.backgroundRuns.length, 1)
    }
  })
test('alternating outage labels do not produce repeated urgent notifications', async (t) => {
  const f = fixture(t)
  f.set({ retry: null })
  f.feed()
  f.agent = async () => {
    throw Error(f.calls % 2 ? 'quota exhausted' : 'authorization')
  }
  for (let i = 0; i < 4; i++) await assert.rejects(f.d.launch({}, true), /quota_exhausted|authorization/)
  assert.equal(f.sent.length, 1)
  assert.equal(f.db.rows('attempt').length, 4)
})
test('production life adapter and synthetic notification service retry desktop only after an explicit failure', async (t) => {
  const { createLife } = require('../desktop/life.cjs')
  const { createNoticeStore, createNotifications } = require('../desktop/notifications.cjs')
  const { EventEmitter } = require('node:events')
  const { DatabaseSync } = require('node:sqlite')
  const f = fixture(t)
  f.note('pending')
  const sql = new DatabaseSync(':memory:')
  sql.exec('CREATE TABLE chats(id TEXT PRIMARY KEY)')
  const inbox = createNoticeStore(sql)
  let mobile = 0,
    desktop = 0
  class TestNotification extends EventEmitter {
    static isSupported() {
      return true
    }
    show() {
      queueMicrotask(() => this.emit(++desktop === 1 ? 'failed' : 'show'))
    }
  }
  const hub = createNotifications({
    store: { inbox, prefs: () => ({ notify: true }) },
    Notification: TestNotification,
    show() {},
    emit() {},
    now: () => f.at,
    phone() {
      mobile++
    },
  })
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'life-notice-integration-'))
  const db = createStore(root, () => f.at)
  db.put('config', 'dream', f.db.get('config', 'dream'))
  db.put('notice', 'pending', f.db.get('notice', 'pending'))
  db.db.close()
  const life = createLife({
    root,
    agents: {},
    sandbox: true,
    autoTick: false,
    now: () => f.at,
    notify: (p) => hub.submit(p),
    idleSeconds: () => 0,
    isLocked: () => f.locked,
  })
  t.after(() => {
    life.dispose()
    hub.dispose()
    sql.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 8 })
  })
  async function tick() {
    await life.tick()
    await new Promise((resolve) => setImmediate(resolve))
  }
  f.locked = true
  await tick()
  assert.equal(desktop, 0)
  f.locked = false
  await tick()
  assert.equal((await life.handle('dream.state')).noticeCheck.reason, 'failed')
  f.at += minute
  const external = createStore(root, () => f.at)
  external.put('notice', 'newer', { ...f.db.get('notice', 'pending'), id: 'newer', at: f.at })
  external.db.close()
  await tick()
  assert.equal((await life.handle('dream.state')).noticeCheck.reason, 'sent')
  assert.equal(desktop, 2)
  assert.equal(mobile, 1)
  assert.equal(hub.items().length, 1)
  assert.equal((await life.handle('dream.messages')).find((r) => r.id === 'newer').notified, false)
  f.at += 30 * minute
  await tick()
  assert.equal(mobile, 2)
  assert.equal(hub.items().length, 2)
})
test('the same suggestion stays deduplicated across fresh runs for seven days; unrelated advice stays visible', async (t) => {
  const f = fixture(t)
  f.set({ retry: null })
  let advice = 'Check A'
  f.agent = async (o) => {
    for (const step of o.script) if (step.tool === 'dream_complete') step.arguments.suggestion = advice
    return f.simulate(o)
  }
  for (const [i, at] of [noon, noon + hour, noon + 2 * hour, noon + 7 * day].entries()) {
    f.at = at
    advice = i === 2 ? 'Check B' : 'Check A'
    f.feed(String(i))
    await f.d.launch({}, true)
    if (i === 0) f.restart()
  }
  assert.equal(f.d.messages().filter((row) => row.type === 'suggestion').length, 3)
  assert.equal(f.sent.length, 3)
  assert.doesNotMatch(JSON.stringify(f.sent), /Check [AB]/)
})
test('a suggestion from a provider pass that slept for four hours stays in the inbox without a stale popup', async (t) => {
  const f = fixture(t)
  f.set({ retry: null })
  f.agent = async (o) => {
    f.at += 4 * hour
    for (const step of o.script)
      if (step.tool === 'dream_complete') step.arguments.suggestion = 'old suggestion'
    return f.simulate(o)
  }
  f.feed()
  await f.d.launch({}, true)
  assert.equal(f.d.messages()[0].text, 'old suggestion')
  assert.equal(f.sent.length, 0)
})
test('re-enabling notifications uses a new grant even if the system clock is set back', async (t) => {
  const f = fixture(t)
  f.note('old')
  f.d.config({ notifications: false })
  f.d.config({ notifications: true })
  f.at -= hour
  f.db.todo({ text: 'Current reminder', due: f.at + hour })
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  f.at += hour
  await f.d.tick()
  assert.equal(f.sent.length, 1)
  assert.equal(f.db.get('notice', 'old').notified, false)
})
