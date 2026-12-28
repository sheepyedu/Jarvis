'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const { mkdtempSync, rmSync } = require('node:fs')
const { join } = require('node:path')
const { tmpdir } = require('node:os')
const { EventEmitter } = require('node:events')
const { DatabaseSync } = require('node:sqlite')
const { createLife } = require('../desktop/life.cjs')
const { createStore, localDay } = require('../desktop/life-store.cjs')
const { createDream } = require('../desktop/life-dream.cjs')
const { createNoticeStore, createNotifications, redactPreview } = require('../desktop/notifications.cjs')
const { createStore: createChatStore } = require('../desktop/chats.cjs')

const minute = 60000
const hour = 60 * minute

function timeAt(dayStr, h, m = 0) {
  const d = new Date(localDay(dayStr))
  d.setHours(h, m, 0, 0)
  return d.getTime()
}

async function until(fn) {
  for (let i = 0; i < 150; i++) {
    if (await fn()) return
    await new Promise((r) => setTimeout(r, 15))
  }
  assert.fail('condition not reached in time')
}

function lifeFixture(t, extra = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave1-life-'))
  let at = timeAt('2027-03-14', 14, 0)
  const notices = []
  const events = []
  const opts = {
    root,
    sandbox: false,
    autoTick: false,
    now: () => at,
    emit: (name, data) => events.push({ name, data }),
    notify: (payload) => {
      notices.push(payload)
      return true
    },
    agents: {
      cancel() {},
      run: async () => ({ text: 'ok' }),
    },
    ...extra,
  }
  const life = createLife(opts)
  t.after(() => {
    life.dispose()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })
  return {
    life,
    root,
    notices,
    events,
    rpc: (m, p) => life.handle(m, p),
    setAt: (ms) => {
      at = ms
    },
    getAt: () => at,
  }
}

test('P0-8: inline memory/todo chat protects manual and pinned records by default, unlocks for ONE turn via allowManualOnce, and enforces privacy scope', async (t) => {
  const errors = []
  let mode = 'default'
  let capturedTools = []
  let capturedLookup = null

  const f = lifeFixture(t, {
    agents: {
      cancel() {},
      run: async ({ onTool, dynamicTools }) => {
        capturedTools = dynamicTools.map((tool) => tool.name)
        if (mode === 'lookup') {
          capturedLookup = await onTool('memory_lookup', {})
          return { text: 'checked' }
        }
        if (mode === 'none') {
          return { text: 'no tools' }
        }
        if (mode === 'edit_manual') {
          const all = await onTool('memory_lookup', {})
          const manual = all.items.find((m) => m.title === 'Manual Note')
          const pinned = all.items.find((m) => m.title === 'Pinned Dream')
          const managed = all.items.find((m) => m.title === 'Managed Dream')
          try {
            await onTool('memory_update', { id: manual.id, body: 'rewritten' })
          } catch (err) {
            errors.push(['manual', err.code || err.message])
          }
          try {
            await onTool('memory_update', { id: pinned.id, body: 'rewritten' })
          } catch (err) {
            errors.push(['pinned', err.code || err.message])
          }
          try {
            await onTool('memory_merge', { keep: manual.id, drop: managed.id, body: 'merged' })
          } catch (err) {
            errors.push(['merge_manual', err.code || err.message])
          }
          // Dream-managed unpinned record IS editable in routine cleanup.
          await onTool('memory_update', { id: managed.id, body: 'refined by chat' })
          return { text: 'protected turn done' }
        }
        if (mode === 'edit_manual_once') {
          const all = await onTool('memory_lookup', {})
          const manual = all.items.find((m) => m.title === 'Manual Note')
          await onTool('memory_update', { id: manual.id, body: 'explicitly updated once' })
          return { text: 'manual edit done' }
        }
        if (mode === 'edit_manual_after_reset') {
          const all = await onTool('memory_lookup', {})
          const manual = all.items.find((m) => m.title === 'Manual Note')
          try {
            await onTool('memory_update', { id: manual.id, body: 'should fail after reset' })
          } catch (err) {
            errors.push(['after_reset', err.code || err.message])
          }
          return { text: 'reset verified' }
        }
        return { text: 'ok' }
      },
    },
  })

  // Seed manual, private, pinned-dream, and managed-dream records
  const manual = await f.rpc('memory.save', {
    title: 'Manual Note',
    body: 'original manual',
    category: 'knowledge',
    memoryDomain: 'work',
  })
  await f.rpc('memory.save', {
    title: 'Secret Diary',
    body: 'private secret',
    category: 'life',
    isPrivate: true,
    memoryDomain: 'personal',
  })
  // Create dream-managed records via first dream
  await f.rpc('event.ingest', {
    items: [
      { source: 'jarvis', id: 'e1', at: f.getAt() - 1000, title: 'T1', body: 'B1' },
    ],
  })
  const dbDirect = createStore(f.root, () => f.getAt())
  t.after(() => dbDirect.db.close())
  const managed = dbDirect.memory(
    { title: 'Managed Dream', body: 'initial dream', category: 'knowledge' },
    'dream',
  )
  const pinnedDream = dbDirect.memory(
    { title: 'Pinned Dream', body: 'pinned dream', category: 'knowledge', pinned: true },
    'dream',
  )
  assert.equal(managed.dreamManaged, true)
  assert.equal(pinnedDream.pinned, true)

  // 1. Privacy scope: 'work' excludes private memories and disables write tools
  mode = 'lookup'
  const workThread = await f.rpc('chat.send', { page: 'memory', text: 'check', scope: 'work' })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' })).find((x) => x.id === workThread.id).running)
  assert.ok(!capturedTools.includes('memory_update'))
  assert.ok(!capturedTools.includes('memory_create'))
  assert.ok(!capturedLookup.items.some((m) => m.isPrivate))

  // 2. Privacy scope: 'selected' / 'none' exposes ZERO tools
  mode = 'none'
  const noneThread = await f.rpc('chat.send', { page: 'memory', text: 'check', scope: 'selected' })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' })).find((x) => x.id === noneThread.id).running)
  assert.deepEqual(capturedTools, [])

  // 3. Read-only mode disables write tools and excludes private memories
  mode = 'lookup'
  const roThread = await f.rpc('chat.send', { page: 'memory', text: 'check', scope: 'all', readOnly: true })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' })).find((x) => x.id === roThread.id).running)
  assert.ok(!capturedTools.includes('memory_update'))
  assert.ok(!capturedLookup.items.some((m) => m.isPrivate))

  // 4. Default full inline chat protects manual & pinned records, allows editing unpinned dream-managed records
  mode = 'edit_manual'
  const thread = await f.rpc('chat.send', { page: 'memory', text: 'organize', scope: 'all' })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' })).find((x) => x.id === thread.id).running)
  assert.deepEqual(errors, [
    ['manual', 'manual_record'],
    ['pinned', 'manual_record'],
    ['merge_manual', 'manual_record'],
  ])
  const afterDefault = (await f.rpc('memory.list', { scope: 'all' })).items
  assert.equal(afterDefault.find((m) => m.id === manual.id).body, 'original manual')
  assert.equal(afterDefault.find((m) => m.id === managed.id).body, 'refined by chat')

  // 5. allowManualOnce === true unlocks manual edit for THIS ONE turn only
  mode = 'edit_manual_once'
  await f.rpc('chat.send', {
    id: thread.id,
    page: 'memory',
    text: 'edit my manual note',
    scope: 'all',
    allowManualOnce: true,
  })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' })).find((x) => x.id === thread.id).running)
  const afterOnce = (await f.rpc('memory.list', { scope: 'all' })).items
  assert.equal(afterOnce.find((m) => m.id === manual.id).body, 'explicitly updated once')

  // 6. Next turn on the SAME thread automatically resets to protected!
  mode = 'edit_manual_after_reset'
  await f.rpc('chat.send', {
    id: thread.id,
    page: 'memory',
    text: 'try editing again without flag',
    scope: 'all',
  })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' })).find((x) => x.id === thread.id).running)
  assert.deepEqual(errors.at(-1), ['after_reset', 'manual_record'])
  const afterReset = (await f.rpc('memory.list', { scope: 'all' })).items
  assert.equal(afterReset.find((m) => m.id === manual.id).body, 'explicitly updated once')
})

test('P0-9: Dreaming standalone tasks and projects completion proposals route to Auto-Archive instead of silently dropping or directly completing', async (t) => {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave1-archive-'))
  let at = timeAt('2027-03-14', 15, 0)
  const dbDirect = createStore(root, () => at)
  const standaloneTask = dbDirect.memory(
    { title: 'Standalone Ship Checklist', body: 'Task without todo', category: 'tasks', state: 2 },
    'dream',
  )
  const projectCard = dbDirect.memory(
    { title: 'Q1 Platform Migration', body: 'Core project', category: 'projects', state: 1 },
    'dream',
  )
  dbDirect.db.close()

  let phaseRun = 0
  const life = createLife({
    root,
    sandbox: false,
    autoTick: false,
    now: () => at,
    emit() {},
    notify: () => true,
    agents: {
      cancel() {},
      run: async ({ onTool, dynamicTools }) => {
        await onTool('memory_lookup', {})
        await onTool('todo_lookup', {})
        const ev = (await onTool('timeline_search', { limit: 10 })).items
        if (phaseRun++ === 0 && !dynamicTools.some((d) => d.name === 'memory_decide')) {
          await onTool('memory_update', {
            id: standaloneTask.id,
            state: 4,
            completionReason: 'Deployment confirmation found',
            evidence: [ev[0].id],
          })
          await onTool('memory_update', {
            id: projectCard.id,
            state: 3,
            completionReason: 'All milestones marked complete',
            evidence: [ev[0].id],
          })
        }
        await onTool('dream_complete', { summary: 'Proposed completion for task and project' })
        return { text: 'done' }
      },
    },
  })
  t.after(() => {
    life.dispose()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  await life.handle('event.ingest', {
    items: [{ source: 'jarvis', id: 'done-1', at: at - 5000, title: 'Shipped', body: 'All done' }],
  })
  await life.handle('dream.first', { confirm: true, sources: ['jarvis'], wait: true })

  const cards = (await life.handle('memory.list', { scope: 'all' })).items
  const taskAfter = cards.find((c) => c.id === standaloneTask.id)
  const projectAfter = cards.find((c) => c.id === projectCard.id)

  // Standalone task state NOT directly set to 4, and proposal IS persisted (not silently dropped!)
  assert.equal(taskAfter.state, 2)
  assert.equal(taskAfter.proposal, 'Deployment confirmation found')

  // Project state NOT directly set to 3, and proposal IS routed into Auto-Archive!
  assert.equal(projectAfter.state, 1)
  assert.equal(projectAfter.proposal, 'All milestones marked complete')

  // Keep open clears proposal while preserving state
  const kept = await life.handle('memory.confirm', {
    id: taskAfter.id,
    version: taskAfter.version,
    accept: false,
  })
  assert.equal(kept.state, 2)
  assert.equal(kept.proposal, null)

  // Confirm project via memory.confirm transitions state to 3 and clears proposal
  const doneProj = await life.handle('memory.confirm', {
    id: projectAfter.id,
    version: projectAfter.version,
    accept: true,
  })
  assert.equal(doneProj.state, 3)
  assert.equal(doneProj.proposal, null)

  // Confirm mixed batch of todo + standalone task + project via todo.confirmAll
  const db2 = createStore(root, () => at)
  const t2 = db2.memory({ title: 'Task 2', category: 'tasks', state: 1, proposal: 'Done' }, 'dream')
  const p2 = db2.memory({ title: 'Project 2', category: 'projects', state: 1, proposal: 'Shipped' }, 'dream')
  db2.db.close()
  const todo2 = await life.handle('todo.save', { text: 'Todo 2', proposal: 'Verified' })
  const batchRes = await life.handle('todo.confirmAll', {
    items: [{ id: todo2.id, version: todo2.version }],
    memories: [
      { id: t2.id, version: t2.version },
      { id: p2.id, version: p2.version },
    ],
  })
  assert.equal(batchRes.items.length, 1)
  assert.equal(batchRes.memories.length, 2)
  const finalCards = (await life.handle('memory.list', { scope: 'all' })).items
  assert.equal(finalCards.find((c) => c.id === t2.id).state, 4)
  assert.equal(finalCards.find((c) => c.id === p2.id).state, 3)
})

test('P1-3: daytime notification delivers without 5m idle blocking, and RDP unknown idle state does NOT block 08:30 catch-up', async (t) => {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave1-notice-idle-'))
  const f = {
    at: timeAt('2027-03-14', 14, 0),
    idle: 900, // 15 minutes idle!
    idleState: 'idle',
    sent: [],
  }
  const db = createStore(root, () => f.at)
  const dream = createDream({
    db,
    root,
    sandbox: true,
    now: () => f.at,
    idleSeconds: () => f.idle,
    idleState: () => f.idleState,
    emit() {},
    change() {},
    notify(payload) {
      f.sent.push(payload)
      return true
    },
    agents: { cancel() {}, run: async () => ({}) },
  })
  t.after(() => {
    dream.dispose()
    db.db.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  db.put('config', 'dream', {
    authorized: true,
    cursor: f.at - hour,
    sources: ['jarvis'],
    next: f.at + hour,
    interval: 120,
    paused: false,
    auto: true,
    notifications: true,
  })

  // 1. Daytime (14:00) with 15-minute idle MUST still deliver!
  db.put('notice', 'day-idle-1', {
    id: 'day-idle-1',
    at: f.at,
    queued: true,
    read: false,
    notified: false,
    type: 'suggestion',
    title: 'Suggestion',
    text: 'Follow up with Alice',
  })
  await dream.tick()
  assert.equal(f.sent.length, 1, 'Daytime alert must not be blocked by 5-minute idle')

  // 2. Overnight notice at 23:30 with idle user waits for morning catch-up
  f.at = timeAt('2027-03-14', 23, 30)
  db.put('notice', 'night-rdp-1', {
    id: 'night-rdp-1',
    at: f.at,
    queued: true,
    read: false,
    notified: false,
    type: 'suggestion',
    title: 'Overnight',
    text: 'Overnight summary',
  })
  await dream.tick()
  assert.equal(f.sent.length, 1, 'Nighttime idle alert stays queued')

  // 3. At 08:30, 'locked' DOES block, while RDP 'unknown' does NOT block catch-up!
  f.at = timeAt('2027-03-15', 8, 30)
  f.idleState = 'locked'
  await dream.tick()
  assert.equal(f.sent.length, 1, 'Locked workstation should hold catch-up')

  f.idleState = 'unknown' // RDP session!
  await dream.tick()
  assert.equal(f.sent.length, 2, 'RDP unknown idle state must NOT block 08:30 catch-up')
})

test('P1-3: disabled or unsupported notifications return false WITHOUT marking inbox.sent, preserving deferred notices for retry', async (t) => {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave1-disabled-'))
  const store = createChatStore(root)
  let isSupported = true
  const shown = []
  class FakeNotification extends EventEmitter {
    static isSupported() {
      return isSupported
    }
    constructor(opts) {
      super()
      this.opts = opts
    }
    show() {
      shown.push(this.opts)
      queueMicrotask(() => this.emit('show'))
    }
  }
  const hub = createNotifications({
    store,
    Notification: FakeNotification,
    show() {},
    emit() {},
    phone() {},
    sandbox: false,
    now: () => timeAt('2027-03-14', 10, 0),
    locked: () => false,
  })
  t.after(() => {
    hub.dispose()
    store.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  // Disabled global notify: submit returns false AND does NOT mark delivered
  store.put('settings', { notify: false, notificationDetails: false })
  const r1 = await hub.submit({ page: 'dream', initial: 'messages', noticeId: 'deferred-1', body: 'Hi' })
  assert.equal(r1, false)
  const item1 = hub.items()[0]
  assert.equal(store.inbox.get(item1.id).delivered, 0)
  assert.equal(shown.length, 0)

  // Unsupported OS notifications: submit returns false AND does NOT mark delivered
  store.put('settings', { notify: true, notificationDetails: false })
  isSupported = false
  const r2 = await hub.submit({ page: 'dream', initial: 'messages', noticeId: 'deferred-1', body: 'Hi' })
  assert.equal(r2, false)
  assert.equal(store.inbox.get(item1.id).delivered, 0)
  assert.equal(shown.length, 0)

  // Once re-enabled & supported, retrying the same noticeId delivers cleanly!
  isSupported = true
  const r3 = await hub.submit({ page: 'dream', initial: 'messages', noticeId: 'deferred-1', body: 'Hi' })
  assert.equal(r3, true)
  assert.equal(store.inbox.get(item1.id).delivered, 1)
  assert.equal(shown.length, 1)
})

test('P1-2: sensitive redaction strips paths, tokens, UUIDs and 6+ digit codes; deep-link stores & resolves noticeId, featuredTodo and suggestion', async (t) => {
  // Unit checks on redactPreview
  assert.equal(
    redactPreview('Check C:\\Users\\alice\\secret.key and /Users/alice/.ssh/id_rsa soon'),
    'Check and soon',
  )
  assert.equal(
    redactPreview('Rotate sk-proj-abcdef1234567890xyz and ghp_1234567890abcdef1234 now'),
    'Rotate and now',
  )
  assert.equal(
    redactPreview('Task 550e8400-e29b-41d4-a716-446655440000 login code 482910 verified'),
    'Task login code verified',
  )
  assert.equal(redactPreview('验证码482910请勿泄露'), '验证码 请勿泄露')
  assert.equal(redactPreview('123456'), '')
  assert.equal(redactPreview('提交季度报告 · 今天 18:00 截止'), '提交季度报告 · 今天 18:00 截止')

  // End-to-end integration: Dream attention notice -> notifications.cjs -> redacted preview + deep-link resolve
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave1-deeplink-'))
  const chatStore = createChatStore(root)
  chatStore.put('settings', { notify: true, notificationDetails: true, lang: 'zh' })
  const deliveredToasts = []
  class FakeNotification extends EventEmitter {
    static isSupported() {
      return true
    }
    constructor(opts) {
      super()
      this.opts = opts
    }
    show() {
      deliveredToasts.push(this.opts)
      queueMicrotask(() => this.emit('show'))
    }
  }
  let at = timeAt('2027-03-14', 10, 0)
  const hub = createNotifications({
    store: chatStore,
    Notification: FakeNotification,
    show() {},
    emit() {},
    phone() {},
    sandbox: false,
    now: () => at,
    locked: () => 'unknown', // RDP unknown must NOT hide details or block
  })
  const db = createStore(root, () => at)
  const dream = createDream({
    db,
    root,
    sandbox: true,
    now: () => at,
    idleSeconds: () => 0,
    idleState: () => 'active',
    emit() {},
    change() {},
    notify: (p) => hub.submit(p),
    agents: { cancel() {}, run: async () => ({}) },
  })
  t.after(() => {
    dream.dispose()
    hub.dispose()
    db.db.close()
    chatStore.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  db.put('config', 'dream', {
    authorized: true,
    cursor: at - hour,
    sources: ['jarvis'],
    next: at + hour,
    interval: 120,
    paused: false,
    auto: true,
    notifications: true,
  })
  const urgentTodo = db.todo({
    text: '审核 /Users/alice/key.pem 验证码 998877 发布清单',
    priority: 5,
    due: at + hour,
  })
  await dream.tick()
  await new Promise((r) => setImmediate(r))

  assert.equal(deliveredToasts.length, 1)
  assert.doesNotMatch(deliveredToasts[0].title, /\/Users\/|998877|key\.pem/)
  assert.match(deliveredToasts[0].title, /审核.*发布清单/)
  assert.match(deliveredToasts[0].body, /今天 11:00 截止/)

  // Deep-link metadata resolves directly to attention notice + featuredTodo
  const receipt = hub.items()[0]
  const target = hub.resolve(receipt.id)
  assert.equal(target.page, 'dream')
  assert.equal(target.featuredTodo, urgentTodo.id)
  assert.ok(target.noticeId)
  assert.equal(target.initial.tab, 'messages')
  assert.equal(target.initial.featuredTodo, urgentTodo.id)
  assert.equal(target.initial.noticeId, target.noticeId)

  // Suggestion deep-link also persists and resolves
  await hub.submit({
    page: 'dream',
    initial: 'messages',
    noticeId: 'notice-s1',
    suggestion: 'notice-s1',
    title: 'Jarvis · Dreaming',
    body: 'Check token sk-proj-secret1234567890abcdef before deploy',
  })
  const suggTarget = hub.resolve(hub.items()[0].id)
  assert.equal(suggTarget.suggestion, 'notice-s1')
  assert.equal(suggTarget.initial.suggestion, 'notice-s1')
  assert.doesNotMatch(deliveredToasts[1].body, /sk-proj-/)
})

test('P1-3: Dreaming outage failure alerts (quota_exhausted/authorization/cli_unavailable) obey quiet hours (22:00-08:00) and catch up at 08:00', async (t) => {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave1-outage-'))
  let at = timeAt('2027-03-14', 2, 30) // 02:30 AM quiet hours!
  const sent = []
  const db = createStore(root, () => at)
  const dream = createDream({
    db,
    root,
    sandbox: false,
    now: () => at,
    idleSeconds: () => 0,
    idleState: () => 'active',
    emit() {},
    change() {},
    notify(p) {
      sent.push(p)
      return true
    },
    agents: {
      cancel() {},
      run: async () => {
        throw Error('quota exhausted')
      },
    },
  })
  t.after(() => {
    dream.dispose()
    db.db.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  db.put('config', 'dream', {
    authorized: true,
    cursor: at - hour,
    sources: ['jarvis'],
    next: at + hour,
    interval: 120,
    paused: false,
    auto: true,
    notifications: true,
  })
  db.ingest([{ source: 'jarvis', id: 'q1', at: at - 1000, title: 'A', body: 'B' }])

  await assert.rejects(dream.launch({}, true), /quota_exhausted/)
  assert.equal(sent.length, 0, 'Failure alert must NOT wake user during 22:00-08:00 quiet hours')
  assert.equal(dream.state().noticeCheck.reason, 'quietHours')

  // Morning 08:05 catch-up delivers the pending outage alert once (even if retry also fires & fails)
  at = timeAt('2027-03-14', 8, 5)
  await dream.tick().catch(() => {})
  assert.equal(sent.length, 1)
  assert.equal(sent[0].page, 'dream')
  assert.equal(sent[0].initial, 'overview')
})

test('P1-5: review chat activity counts BOTH sent and received for chat sources and only mine=1 for github; manual Daily Review works before First Dream', async (t) => {
  const day = '2027-03-14'
  const base = timeAt(day, 10, 0)
  let cancelCount = 0
  let releasePending = null

  const f = lifeFixture(t, {
    agents: {
      cancel: () => {
        cancelCount++
      },
      run: async ({ prompt }) => {
        if (prompt.includes('HOLD_FOR_CANCEL')) {
          await new Promise((resolve) => {
            releasePending = resolve
          })
          return { text: 'should not save' }
        }
        return { text: '# 日报\n\n- 完成两项沟通\n- 提交代码' }
      },
    },
  })
  f.setAt(timeAt(day, 16, 0))

  await f.rpc('dream.config', {
    reviewSources: ['feishu', 'messages', 'whatsapp', 'wechat', 'wecom', 'github'],
  })
  await f.rpc('event.ingest', {
    items: [
      { source: 'feishu', id: 'f1', at: base, mine: false, body: 'in' },
      { source: 'feishu', id: 'f2', at: base + 1000, mine: true, body: 'out' },
      { source: 'messages', id: 'm1', at: base, mine: false, body: 'in' },
      { source: 'messages', id: 'm2', at: base + 1000, mine: true, body: 'out' },
      { source: 'whatsapp', id: 'wa1', at: base, mine: false, body: 'in' },
      { source: 'whatsapp', id: 'wa2', at: base + 1000, mine: true, body: 'out' },
      { source: 'wechat', id: 'wc1', at: base, mine: false, body: 'in' },
      { source: 'wechat', id: 'wc2', at: base + 1000, mine: true, body: 'out' },
      { source: 'wecom', id: 'we1', at: base, mine: false, body: 'in' },
      { source: 'wecom', id: 'we2', at: base + 1000, mine: true, body: 'out' },
      { source: 'github', id: 'g1', at: base, mine: false, body: 'other user event' },
      { source: 'github', id: 'g2', at: base + 1000, mine: true, body: 'my commit' },
    ],
  })

  const rev = await f.rpc('review.get', { day })
  assert.equal(rev.bySource.feishu, 2)
  assert.equal(rev.bySource.messages, 2)
  assert.equal(rev.bySource.whatsapp, 2)
  assert.equal(rev.bySource.wechat, 2)
  assert.equal(rev.bySource.wecom, 2)
  assert.equal(rev.bySource.github, 1, 'github must continue filtering mine === 1')
  assert.equal(rev.total, 11)

  // Manual Daily Review works even BEFORE First Dream is authorized or completed!
  assert.equal((await f.rpc('dream.state')).cursor, null)
  const generated = await f.rpc('review.generate', {
    kind: 'daily',
    day,
    prompt: 'Review today',
    wait: true,
  })
  assert.equal(generated.version, 1)
  assert.match(generated.body, /日报/)
  assert.equal((await f.rpc('review.get', { day })).reports.length, 1)

  // Delete local draft removes report while preserving daily notes & todos
  await f.rpc('review.note', { day, body: 'Keep my note' })
  await f.rpc('review.delete', { kind: 'daily', day })
  const afterDelete = await f.rpc('review.get', { day })
  assert.equal(afterDelete.reports.length, 0)
  assert.equal(afterDelete.note, 'Keep my note')

  // Cancel in-flight review generation
  await f.rpc('review.generate', { kind: 'daily', day, prompt: 'HOLD_FOR_CANCEL' })
  await until(() => releasePending !== null)
  assert.ok((await f.rpc('review.get', { day })).generating)
  const cancelled = await f.rpc('review.cancel')
  assert.equal(cancelled, true)
  assert.equal(cancelCount, 1)
  releasePending()
  await new Promise((r) => setTimeout(r, 20))
  assert.equal((await f.rpc('review.get', { day })).reports.length, 0)
})

test('P1-6: deleting a task memory cascade-deletes its paired Todo while preserving project and other memories', async (t) => {
  const f = lifeFixture(t)
  const project = await f.rpc('memory.save', { title: 'Parent Project', category: 'projects' })
  const task = await f.rpc('memory.save', {
    title: 'Linked Task',
    category: 'tasks',
    links: [project.id],
  })
  const pairedTodo = await f.rpc('todo.save', { memoryId: task.id })
  const standaloneTodo = await f.rpc('todo.save', { text: 'Independent Todo' })

  assert.equal(pairedTodo.memoryId, task.id)
  assert.equal((await f.rpc('todo.list', { scope: 'all' })).items.length, 2)

  // Deleting the task memory cascade-deletes its paired Todo!
  const latestTask = (await f.rpc('memory.list', { scope: 'all', id: task.id })).items[0]
  await f.rpc('memory.delete', { id: latestTask.id, version: latestTask.version })

  const remainingTodos = (await f.rpc('todo.list', { scope: 'all' })).items
  assert.deepEqual(
    remainingTodos.map((x) => x.id),
    [standaloneTodo.id],
  )
  // Parent project remains intact
  const remainingMemories = (await f.rpc('memory.list', { scope: 'all' })).items
  assert.deepEqual(
    remainingMemories.map((x) => x.id),
    [project.id],
  )
})

test('UI & CSS parity guards: no cyan dot, capsule segmented pills, softDeadline hidden, weekday spacing, manual protection & auto-archive controls', () => {
  const css = fs.readFileSync(join(__dirname, '../src/ReviewParity.css'), 'utf8')
  const tsx = fs.readFileSync(join(__dirname, '../src/Life.tsx'), 'utf8')

  // P1-1: Cyan dot removed & segmented controls use full capsule pills
  assert.doesNotMatch(css, /#19bec7/i)
  assert.doesNotMatch(css, /\.lf\s+\.dp\s+\.lf-status\s+i\s*\{/)
  assert.match(css, /\.lf\s+:is\(\.rp,\s*\.rp-versions\)\s+\.lf-seg\s*\{[^}]*border-radius:\s*999px/)
  assert.match(css, /\.lf\s+:is\(\.rp,\s*\.rp-versions\)\s+\.lf-seg\s+button\s*\{[^}]*border-radius:\s*999px/)

  // P1-1: softDeadline input hidden from user-facing Dreaming settings
  assert.doesNotMatch(tsx, /提醒模型收尾/)
  assert.doesNotMatch(tsx, /softDeadline/)

  // P0-8: Accurate manual-record protection subtitle & one-time edit dialog
  assert.match(tsx, /默认保护手动记录/)
  assert.match(tsx, /Protects manual records by default/)
  assert.match(tsx, /本次允许直接编辑手动记忆/)

  // P0-9: AutoArchiveButton rendered on Projects & Tasks views
  assert.match(tsx, /\(cat === 'projects' \|\| cat === 'tasks'\) && <AutoArchiveButton/)

  // P1-5: Daily Review preview modal, 转为对话草稿, cancel, copy markdown, delete draft, weekday spacing
  assert.match(tsx, /转为对话草稿/)
  assert.match(tsx, /停止生成/)
  assert.match(tsx, /复制全文/)
  assert.match(tsx, /删除本地生成稿/)
  assert.match(tsx, /\.replace\(\/\(\[\^\\s\]\)星期\/, '\$1 星期'\)/)

  // P1-6: Cascade delete warning text in MemoryDetail/MemoryEditor
  assert.match(tsx, /及其同步的待办将一并删除，所属项目会保留/)
})
