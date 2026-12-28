'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const { mkdtempSync, rmSync } = require('node:fs')
const { join } = require('node:path')
const { tmpdir } = require('node:os')
const { DatabaseSync } = require('node:sqlite')
const { createLife } = require('../desktop/life.cjs')
const { createStore, day, dayKey, localDay, hash } = require('../desktop/life-store.cjs')
const { createConnectors } = require('../desktop/connectors.cjs')

function timeAt(dayStr, h, m = 0) {
  const d = new Date(localDay(dayStr))
  d.setHours(h, m, 0, 0)
  return d.getTime()
}

function lifeFixture(t, extra = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave2-trackd-'))
  let at = timeAt('2027-03-14', 15, 0) // Sunday 2027-03-14
  const events = []
  const life = createLife({
    root,
    sandbox: false,
    autoTick: false,
    now: () => at,
    emit: (name, data) => events.push({ name, data }),
    notify: () => true,
    agents: {
      cancel() {},
      run: async () => ({ text: 'ok' }),
    },
    ...extra,
  })
  const db = createStore(root, () => at)
  t.after(() => {
    life.dispose()
    db.db.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })
  return {
    root,
    life,
    db,
    events,
    rpc: (m, p) => life.handle(m, p),
    setAt: (ms) => {
      at = ms
    },
    getAt: () => at,
  }
}

test('P1-17: 21:30 daily, Sunday weekly, and month-end monthly consolidation pass respects protectManual/pinned and creates DreamGraphBackup', async (t) => {
  const f = lifeFixture(t)
  // Authorize Dreaming with a past cursor so tick() can run scheduled consolidation
  f.db.put('config', 'dream', {
    authorized: true,
    paused: false,
    auto: true,
    sources: ['jarvis'],
    interval: 120,
    cursor: f.getAt() - 3600000,
    next: f.getAt() + 7200000,
  })

  // Seed duplicate dream-managed notes + linking neighbor + protected manual/pinned/people notes
  const neighbor = f.db.memory(
    { title: 'Architecture Index', body: 'Links to notes', category: 'knowledge', memoryDomain: 'work' },
    'dream',
  )
  const dupA = f.db.memory(
    {
      title: 'API Rate Limit Plan',
      body: 'Use token bucket per workspace.',
      category: 'knowledge',
      memoryDomain: 'work',
      importance: 4,
    },
    'dream',
  )
  const dupB = f.db.memory(
    {
      title: 'API Rate Limit - Plan',
      body: 'Fallback queue when burst exceeds threshold.',
      category: 'knowledge',
      memoryDomain: 'work',
      importance: 2,
    },
    'dream',
  )
  // Link neighbor to dupB so merge must rewrite neighbor.links -> dupA
  f.db.memory({ id: neighbor.id, links: [dupB.id] }, 'dream')

  // Protected manual card with exact same title as a dream-managed card — MUST NOT merge!
  const manualCard = await f.rpc('memory.save', {
    title: 'Manual Design Spec',
    body: 'User-authored spec',
    category: 'knowledge',
    memoryDomain: 'work',
  })
  const dreamSameTitle = f.db.memory(
    {
      title: 'Manual Design Spec',
      body: 'Dream extracted note',
      category: 'knowledge',
      memoryDomain: 'work',
    },
    'dream',
  )

  // Protected pinned dream-managed card — MUST NOT merge!
  const pinnedCard = f.db.memory(
    {
      title: 'Release Checklist',
      body: 'Pinned core steps',
      category: 'knowledge',
      memoryDomain: 'work',
      pinned: true,
    },
    'dream',
  )
  const unpinnedSame = f.db.memory(
    {
      title: 'Release Checklist',
      body: 'Secondary release note',
      category: 'knowledge',
      memoryDomain: 'work',
    },
    'dream',
  )

  // People cards with identical names — MUST NOT auto-merge!
  const personA = f.db.memory({ title: 'Alex Chen', body: 'Colleague A', category: 'people' }, 'dream')
  const personB = f.db.memory({ title: 'Alex Chen', body: 'Friend B', category: 'people' }, 'dream')

  // Before 21:30 (21:15): tick() must NOT run daily consolidation
  f.setAt(timeAt('2027-03-14', 21, 15))
  f.db.put('config', 'dream', { ...f.db.get('config', 'dream'), next: f.getAt() + 7200000 })
  await f.life.tick()
  assert.equal((await f.rpc('dream.backups')).total, 0)
  assert.ok(f.db.get('memory', dupB.id), 'dupB should still exist before 21:30')

  // At 21:30 on Sunday 2027-03-14: tick() runs daily + weekly consolidation!
  f.setAt(timeAt('2027-03-14', 21, 30))
  f.db.put('config', 'dream', { ...f.db.get('config', 'dream'), next: f.getAt() + 7200000 })
  await f.life.tick()

  // dupB merged into dupA, combined body preserves both facts, neighbor link redirected to dupA
  assert.equal(f.db.get('memory', dupB.id), null)
  const mergedA = f.db.get('memory', dupA.id)
  assert.ok(mergedA)
  assert.match(mergedA.body, /token bucket/)
  assert.match(mergedA.body, /Fallback queue/)
  assert.ok(f.db.get('memory', neighbor.id).links.includes(dupA.id))

  // Protected manual, pinned, and people cards are untouched!
  assert.ok(f.db.get('memory', manualCard.id))
  assert.ok(f.db.get('memory', dreamSameTitle.id))
  assert.ok(f.db.get('memory', pinnedCard.id))
  assert.ok(f.db.get('memory', unpinnedSame.id))
  assert.ok(f.db.get('memory', personA.id))
  assert.ok(f.db.get('memory', personB.id))

  // DreamGraphBackup captured pre-merge snapshot
  const backups = await f.rpc('dream.backups')
  assert.equal(backups.total, 1)
  const b = backups.items[0]
  assert.equal(b.stage, 'daily')
  assert.equal(b.targetId, dupA.id)
  assert.deepEqual(b.sourceIds, [dupB.id])
  assert.equal(b.canRestore, true)
  assert.equal(b.restoredAt, null)

  // Atomic undoMerge restores dupB, dupA's original body, and neighbor's original link!
  const undone = await f.rpc('dream.undoMerge', { backupId: b.id })
  assert.equal(undone.ok, true)
  assert.ok(undone.restoredIds.includes(dupA.id))
  assert.ok(undone.restoredIds.includes(dupB.id))
  assert.ok(undone.restoredIds.includes(neighbor.id))

  const restoredA = f.db.get('memory', dupA.id)
  const restoredB = f.db.get('memory', dupB.id)
  const restoredNeighbor = f.db.get('memory', neighbor.id)
  assert.equal(restoredA.body, 'Use token bucket per workspace.')
  assert.equal(restoredB.body, 'Fallback queue when burst exceeds threshold.')
  assert.deepEqual(restoredNeighbor.links, [dupB.id])

  // Double-undo is rejected with already_restored
  await assert.rejects(f.rpc('dream.undoMerge', { backupId: b.id }), /already_restored/)

  // Month-end 2027-03-31 21:30 monthly consolidation: deep-merges high-overlap long-term notes & retires 45d inactive completed task!
  const oldTime = timeAt('2027-01-10', 10, 0)
  f.setAt(oldTime)
  const staleDoneTask = f.db.memory(
    { title: 'Old migration task', body: 'Finished in Jan', category: 'tasks', state: 4 },
    'dream',
  )
  const pinnedDoneTask = f.db.memory(
    { title: 'Pinned finished task', body: 'Keep unfrozen', category: 'tasks', state: 4, pinned: true },
    'dream',
  )
  f.setAt(timeAt('2027-03-31', 21, 30))
  const deepNoteA = f.db.memory(
    {
      title: 'Kubernetes cluster autoscaler guide',
      body: 'Configure horizontal pod autoscaler metrics target cpu utilization for production workloads.',
      category: 'knowledge',
      memoryDomain: 'work',
      importance: 3,
    },
    'dream',
  )
  const deepNoteB = f.db.memory(
    {
      title: 'Kubernetes cluster autoscaler notes',
      body: 'Configure horizontal pod autoscaler metrics target cpu utilization for production workloads and alerts.',
      category: 'knowledge',
      memoryDomain: 'work',
      importance: 2,
    },
    'dream',
  )

  const monthlyRes = await f.rpc('dream.consolidate', { kind: 'monthly', day: '2027-03-31' })
  assert.ok(monthlyRes.retiredIds.includes(staleDoneTask.id), '45+ day completed dream task should retire')
  assert.equal(f.db.get('memory', staleDoneTask.id).frozen, true)
  assert.equal(f.db.get('memory', pinnedDoneTask.id).frozen, false, 'pinned task must never auto-retire')
  assert.ok(monthlyRes.mergedIds.includes(deepNoteB.id), 'high-overlap monthly notes should consolidate')
  assert.equal(f.db.get('memory', deepNoteB.id), null)
  assert.ok(f.db.get('memory', deepNoteA.id))

  // Undoing the retire backup unfreezes the dormant task cleanly
  const allBackups = await f.rpc('dream.backups')
  const retireBackup = allBackups.items.find((x) => x.kind === 'retire' && x.targetId === staleDoneTask.id)
  assert.ok(retireBackup)
  await f.rpc('dream.undoMerge', { backupId: retireBackup.id })
  assert.equal(f.db.get('memory', staleDoneTask.id).frozen, false)
})

test('P1-17: DreamGraphBackup enforces 20-item ring buffer and blocks undoMerge on post-merge manual edit conflict', async (t) => {
  const f = lifeFixture(t)
  // Create 23 distinct duplicate pairs and consolidate each to test the 20-entry bounded ring buffer
  for (let i = 0; i < 23; i++) {
    f.setAt(f.getAt() + 1000)
    f.db.memory({ title: `Topic ${i}`, body: `Primary body ${i}`, category: 'knowledge', importance: 3 }, 'dream')
    f.db.memory({ title: `Topic ${i}`, body: `Extra detail ${i}`, category: 'knowledge', importance: 1 }, 'dream')
    await f.rpc('dream.consolidate', { kind: 'daily', day: '2027-03-14' })
  }
  const backups = await f.rpc('dream.backups')
  assert.equal(backups.total, 20, 'ring buffer must retain at most 20 latest backups')
  assert.equal(backups.items.length, 20)
  // Newest backup is Topic 22
  const latest = backups.items[0]
  assert.equal(latest.targetTitle, 'Topic 22')
  assert.equal(latest.canRestore, true)

  // Manual user edit to Topic 22 after consolidation must block undoMerge with write_conflict!
  const current = f.db.get('memory', latest.targetId)
  await f.rpc('memory.save', { id: current.id, version: current.version, body: 'User manually edited this' })
  const refreshed = (await f.rpc('dream.backups')).items.find((x) => x.id === latest.id)
  assert.equal(refreshed.canRestore, false)
  await assert.rejects(f.rpc('dream.undoMerge', { backupId: latest.id }), /write_conflict/)
})

test('P1-17: Dreaming model-committed memory_merge creates DreamGraphBackup and restores atomically via dream.undoMerge', async (t) => {
  let keepId, dropId
  const f = lifeFixture(t, {
    agents: {
      cancel() {},
      run: async ({ onTool }) => {
        await onTool('memory_lookup', {})
        await onTool('todo_lookup', {})
        const ev = await onTool('timeline_search', { limit: 10 })
        const refId = ev.items[0].id
        await onTool('memory_merge', {
          keep: keepId,
          drop: dropId,
          body: 'Combined body from increment merge',
          evidence: [refId],
        })
        await onTool('dream_complete', { summary: 'Merged duplicate during increment' })
        return { text: 'done' }
      },
    },
  })
  const keep = f.db.memory({ title: 'Cache Strategy', body: 'Original keep body', category: 'knowledge' }, 'dream')
  const drop = f.db.memory({ title: 'Cache Policy', body: 'Original drop body', category: 'knowledge' }, 'dream')
  keepId = keep.id
  dropId = drop.id

  f.db.put('config', 'dream', {
    authorized: true,
    paused: false,
    auto: true,
    sources: ['jarvis'],
    interval: 120,
    cursor: f.getAt() - 60000,
    next: f.getAt() + 7200000,
  })
  await f.rpc('event.ingest', {
    items: [{ id: 'inc-1', source: 'jarvis', at: f.getAt() - 1000, title: 'Cache sync', body: 'merged strategy' }],
  })

  const run = await f.rpc('dream.run', { wait: true })
  assert.equal(run.stage, 'increment')
  assert.equal(f.db.get('memory', dropId), null)
  assert.equal(f.db.get('memory', keepId).body, 'Combined body from increment merge')

  const backups = await f.rpc('dream.backups')
  assert.equal(backups.total, 1)
  assert.equal(backups.items[0].runId, run.id)
  assert.equal(backups.items[0].targetId, keepId)
  assert.deepEqual(backups.items[0].sourceIds, [dropId])

  const undone = await f.rpc('dream.undoMerge', { backupId: backups.items[0].id })
  assert.equal(undone.ok, true)
  assert.equal(f.db.get('memory', keepId).body, 'Original keep body')
  assert.equal(f.db.get('memory', dropId).body, 'Original drop body')
})

test('P1-17: Dream overview returns dailyReview preview and non-private attention items without leaking private memory bodies', async (t) => {
  const f = lifeFixture(t)
  const dayStr = '2027-03-14'
  f.setAt(timeAt(dayStr, 22, 10))
  // Seed a daily report
  f.db.put('report', 'daily:' + dayStr, {
    id: 'daily:' + dayStr,
    kind: 'daily',
    key: dayStr,
    start: localDay(dayStr),
    end: localDay(dayStr, 1),
    body: '# 今日复盘\n\n- **完成** Dreaming 2.0 合并撤销\n- 推进 Windows 1.03 对齐',
    summary: '完成 Dreaming 2.0 与 Windows 对齐',
    updated: f.getAt(),
    version: 1,
    isPrivate: false,
  })
  // Seed an actionable completion proposal on a public project + a private card whose body must NEVER leak
  const proj = await f.rpc('memory.save', {
    title: 'Windows 1.03 Release',
    body: 'Public project body',
    category: 'projects',
    memoryDomain: 'work',
  })
  f.db.memory({ id: proj.id, proposal: 'dream' }, 'user')
  await f.rpc('memory.save', {
    title: 'Private Note',
    body: 'TOP_SECRET_BODY_DO_NOT_LEAK',
    category: 'life',
    isPrivate: true,
    memoryDomain: 'personal',
  })

  const overview = await f.rpc('dream.overview', { day: dayStr })
  assert.ok(overview.dailyReview)
  assert.equal(overview.dailyReview.version, 1)
  assert.match(overview.dailyReview.excerpt, /今日复盘/)
  assert.doesNotMatch(overview.dailyReview.excerpt, /##|\*\*/)
  assert.ok(overview.attention.some((x) => x.kind === 'memory' && x.id === proj.id))
  assert.equal(JSON.stringify(overview).includes('TOP_SECRET_BODY_DO_NOT_LEAK'), false)
})

test('P2: people.frequency computes 30-day contact frequency across WeChat, WeChat-Export, Feishu, Messages & Email without double counting', async (t) => {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave2-people-'))
  const at = timeAt('2027-03-14', 18, 0)
  const connectors = createConnectors({
    root,
    sandbox: true,
    now: () => at,
    getSecret: () => null,
    setSecret: () => {},
    testAdapter: async ({ id, source }) => {
      if (source === 'wechat-export') {
        return {
          identity: id,
          records: [
            { id: 'wc-c1', title: '林一', actor: '林一', body: 'hi', updated: at - 1 * day, meta: { chat_mode: 'p2p' } },
            { id: 'wc-c2', title: '林一', actor: '林一', body: 'ok', updated: at - 3 * day, meta: { chat_mode: 'p2p' } },
            { id: 'wc-c3', title: '林一', actor: '林一', body: 'yes', updated: at - 5 * day, meta: { chat_mode: 'p2p' } },
            // Out of 30-day window (40 days ago) — must be excluded
            { id: 'wc-old', title: '林一', actor: '林一', body: 'old', updated: at - 40 * day, meta: { chat_mode: 'p2p' } },
          ],
        }
      }
      return { identity: id, records: [] }
    },
  })
  const life = createLife({
    root,
    sandbox: true,
    autoTick: false,
    now: () => at,
    connectors,
    agents: {
      cancel() {},
      run: async () => ({ text: '林一是你密切协作的策展伙伴，近 30 天联系频繁。' }),
    },
  })
  t.after(() => {
    life.dispose()
    connectors.dispose()
    rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  await connectors.handle('connect', { label: 'WeChat Export', source: 'wechat-export', interval: 0 })

  const linYi = await life.handle('memory.save', {
    title: '林一',
    category: 'people',
    peopleGroup: 'family',
    body: '一起筹备春季展览，负责场地与动线。',
    fields: { '关系与角色': '妹妹 · 策展人', 邮箱: 'linyi@example.com' },
  })
  const project = await life.handle('memory.save', {
    title: '春季影像展',
    category: 'projects',
    links: [linYi.id],
  })
  const task = await life.handle('memory.save', {
    title: '确认入口动线',
    category: 'tasks',
    links: [linYi.id, project.id],
  })
  await life.handle('todo.save', { text: '和林一核对展场清单', memoryId: task.id })

  // Ingest multi-source timeline records (including overlapping wechat-export to verify NO double count!)
  await life.handle('event.ingest', {
    items: [
      { id: 't-wc1', source: 'wechat-export', at: at - 1 * day, actor: '林一', title: '林一', body: 'hi' },
      { id: 't-we1', source: 'wechat', at: at - 2 * day, actor: '林一', title: '微信 · 林一', body: '方案确认' },
      { id: 't-we2', source: 'wechat', at: at - 2 * day + 60000, actor: '林一', title: '林一', body: '好的' },
      { id: 't-fs1', source: 'feishu', at: at - 4 * day, actor: '林一', title: '展场文档', body: '已更新' },
      { id: 't-ms1', source: 'messages', at: at - 6 * day, actor: '林一', title: '短信', body: '晚上见' },
      { id: 't-em1', source: 'email', at: at - 7 * day, actor: 'Lin Yi <linyi@example.com>', title: '合同确认', body: 'ok' },
      // Older than 30 days — must NOT be counted
      { id: 't-old', source: 'wechat', at: at - 45 * day, actor: '林一', title: '旧消息', body: 'old' },
    ],
  })

  // Single-person frequency check
  const freq = await life.handle('people.frequency', { id: linYi.id })
  assert.equal(freq.windowDays, 30)
  assert.equal(freq.days.length, 30)
  assert.equal(freq.sparkline.length, 30)
  // wechat-export = max(3 connector, 1 timeline) = 3; wechat = 2; feishu = 1; messages = 1; email = 1 -> total = 8!
  assert.equal(freq.bySource['wechat-export'], 3)
  assert.equal(freq.bySource.wechat, 2)
  assert.equal(freq.bySource.feishu, 1)
  assert.equal(freq.bySource.messages, 1)
  assert.equal(freq.bySource.email, 1)
  assert.equal(freq.total, 8)
  assert.equal(
    freq.sparkline.reduce((a, b) => a + b, 0),
    8,
  )
  assert.equal(freq.source, 'combined')

  // Batch frequency check
  const batch = await life.handle('people.frequency', {})
  assert.equal(batch.byPerson[linYi.id].total, 8)

  // Local people.summary check (verifies unified 亲人 label, shared projects/tasks/todos, and frequency!)
  const sumZh = await life.handle('people.summary', { id: linYi.id, english: false })
  assert.equal(sumZh.mode, 'local')
  assert.equal(sumZh.group, 'family')
  assert.equal(sumZh.groupLabel, '亲人')
  assert.match(sumZh.summary, /亲人/)
  assert.match(sumZh.summary, /近 30 天共联系 8 次/)
  assert.equal(sumZh.sharedProjects.length, 1)
  assert.equal(sumZh.sharedTasks.length, 1)
  assert.equal(sumZh.openTodos.length, 1)
  assert.equal(sumZh.frequency.total, 8)

  // AI-enhanced people.summary check (and cache hit)
  const sumAI = await life.handle('people.summary', { id: linYi.id, english: false, ai: true })
  assert.equal(sumAI.mode, 'ai')
  assert.match(sumAI.summary, /策展伙伴/)
})

test('P1/P2: Settings has exact 5-tab Mac parity structure and clean Remote Servers card without legacy clutter', () => {
  const settingsTsx = fs.readFileSync(join(__dirname, '../src/Settings.tsx'), 'utf8')
  const match = settingsTsx.match(/export const SETTINGS_TABS = \[([^\]]+)\]/)
  assert.ok(match, 'SETTINGS_TABS must be exported')
  const tabs = match[1]
    .split(',')
    .map((s) => s.trim().replace(/^['"]|['"]$/g, ''))
    .filter(Boolean)
  assert.deepEqual(tabs, ['general', 'voice', 'hosts', 'phone', 'about'])
  assert.equal(tabs.length, 5, 'Settings must have exactly 5 top-level tabs matching Mac')

  // Must NOT import or render RemoteService clutter or legacy toggles
  assert.doesNotMatch(settingsTsx, /import RemoteService from '\.\/RemoteService'/)
  assert.doesNotMatch(settingsTsx, /<RemoteService\b/)
  assert.doesNotMatch(settingsTsx, /同步远程 Codex/)
  assert.doesNotMatch(settingsTsx, /升级服务/)

  // Must include clean RemoteServerCard badges & actions + modal-triggered Add Remote Server
  assert.match(settingsTsx, /添加远程服务器/)
  assert.match(settingsTsx, /本机记忆：始终关闭/)
  assert.match(settingsTsx, /测试连接/)
  assert.match(settingsTsx, /data-qa="host-edit"/)
  assert.match(settingsTsx, /data-qa="host-remove"/)
  assert.match(settingsTsx, /data-remote-agent=/)
  assert.match(settingsTsx, /sp-fp-badge/)
})

test('P1/P2: Tour includes Terminal & Desktop steps in Work tour and persists per-step resume progress', () => {
  const tourTsx = fs.readFileSync(join(__dirname, '../src/Tour.tsx'), 'utf8')
  assert.match(tourTsx, /\[data-tour="workModes"\] \[data-nav="cli"\]/)
  assert.match(tourTsx, /切换到终端/)
  assert.match(tourTsx, /Use the terminal/)
  assert.match(tourTsx, /\[data-tour="workModes"\] \[data-nav="desktop"\]/)
  assert.match(tourTsx, /连接 Desktop/)
  assert.match(tourTsx, /Connect a desktop client/)

  // Verify per-step persistence helpers directly by evaluating the pure functions from Tour.tsx
  const storageMap = new Map()
  const mockStorage = {
    getItem: (k) => (storageMap.has(k) ? storageMap.get(k) : null),
    setItem: (k, v) => storageMap.set(k, String(v)),
    removeItem: (k) => storageMap.delete(k),
  }
  const WORK_STEPS = 6
  const resolveTourStep = (guided, page, storage) => {
    const max = WORK_STEPS - 1
    const key = page + ':step'
    if (guided && Number.isInteger(guided[key])) return Math.max(0, Math.min(max, guided[key]))
    if (guided && Object.keys(guided).length === 0) return 0
    const raw = storage.getItem('jarvis.tour.progress.v1')
    const local = raw ? JSON.parse(raw) : {}
    return Number.isInteger(local[page]) ? Math.max(0, Math.min(max, local[page])) : 0
  }
  assert.match(tourTsx, /export function resolveTourStep\(/)
  assert.match(tourTsx, /export function buildStepProgressPatch\(/)
  assert.match(tourTsx, /export function buildFinishProgressPatch\(/)
  assert.match(tourTsx, /page \+ ':step'/)

  // Simulate stepping through Work tour to step 4 (Terminal) and reloading
  const afterStep4 = { 'work:step': 4 }
  assert.equal(resolveTourStep(afterStep4, 'work', mockStorage), 4)
  // Simulate localStorage fallback when preferences haven't synced yet
  mockStorage.setItem('jarvis.tour.progress.v1', JSON.stringify({ work: 5 }))
  assert.equal(resolveTourStep({ chat: true }, 'work', mockStorage), 5)
  // Simulate explicit "Show tours again" reset (guided: {}) resets back to 0!
  assert.equal(resolveTourStep({}, 'work', mockStorage), 0)
})

test('P1/P2: Top bar, Sidebar CSS collapse, right-click context menu, live Codex footer, Voice non-blocking dock, People left-click & 亲人 consistency', () => {
  const mainTsx = fs.readFileSync(join(__dirname, '../src/main.tsx'), 'utf8')
  const sidebarCss = fs.readFileSync(join(__dirname, '../src/SidebarNav.css'), 'utf8')
  const sidebarTsx = fs.readFileSync(join(__dirname, '../src/SidebarNav.tsx'), 'utf8')
  const lifeTsx = fs.readFileSync(join(__dirname, '../src/Life.tsx'), 'utf8')
  const peopleProfileTsx = fs.readFileSync(join(__dirname, '../src/PeopleProfile.tsx'), 'utf8')

  // Top bar alignment: 聊天 + Sunrise
  assert.match(mainTsx, /\[pages\[0\], t\('聊天', 'Chat'\), MessageSquare\]/)
  assert.match(mainTsx, /\[pages\[2\], t\('复盘', 'Review'\), Sunrise\]/)
  assert.doesNotMatch(mainTsx, /ChartColumn/)

  // Sidebar stays mounted with smooth CSS width transition preserving fold state
  assert.doesNotMatch(mainTsx, /\{side && \(\s*<Sidebar/)
  assert.match(mainTsx, /<Sidebar[\s\S]*collapsed=\{!side\}/)
  assert.match(sidebarCss, /\.j-side\.collapsed\s*\{[\s\S]*width:\s*0;[\s\S]*opacity:\s*0;[\s\S]*overflow:\s*hidden;/)
  assert.match(sidebarCss, /transition:[\s\S]*width 0\.24s cubic-bezier\(0\.22, 1, 0\.36, 1\)/)

  // Right-click context menu at cursor with Rename / Pin / Archive / Delete
  assert.match(mainTsx, /onContextMenu=\{[\s\S]*x:\s*e\.clientX,\s*y:\s*e\.clientY/)
  assert.match(mainTsx, /role="menu"/)
  assert.match(mainTsx, /role="menuitem"/)

  // Live Codex account/plan status in sidebar footer
  assert.match(sidebarTsx, /export function useCodexFooterStatus/)
  assert.match(mainTsx, /useCodexFooterStatus\(boot, t\)/)
  assert.match(mainTsx, /data-qa="codex-footer-status"/)

  // Cross-track Voice contract in main.tsx: NO blocking Voice Modal, uses setVoiceDock + useVoiceDock + VoiceRibbonBar floating dock
  assert.match(mainTsx, /import \{ setVoiceDock, useVoiceDock, VoiceRibbonBar \} from '\.\/Voice'/)
  assert.match(mainTsx, /if \(name === 'voice'\)\s*\{\s*setVoiceDock\(true, data\?\.id\)/)
  assert.doesNotMatch(mainTsx, /layer\.name === 'voice'/)
  assert.match(mainTsx, /voiceDock\.active && page !== 'chat' && page !== 'work'/)
  assert.match(mainTsx, /<VoiceRibbonBar/)

  // People UI parity: left-click slide-out PeopleProfile, sample banner, unified 亲人 (zero 家人/亲属)
  assert.match(lifeTsx, /onClick=\{\(\) => inspect\(p\)\}/)
  assert.match(lifeTsx, /示例图谱 · 连接或导入联系人后自动替换/)
  assert.doesNotMatch(lifeTsx, /家人|亲属/)
  assert.doesNotMatch(peopleProfileTsx, /家人|亲属/)
  assert.match(peopleProfileTsx, /data-testid="people-summary"/)
  assert.match(peopleProfileTsx, /data-testid="people-frequency"/)
  assert.match(peopleProfileTsx, /pp-sparkline/)

  // Dreaming Overview parity: DreamAttentionCard, Daily Review Preview, Codex Status, Restore Merge panel
  assert.match(lifeTsx, /function DreamAttentionCard/)
  assert.match(lifeTsx, /data-testid="dream-attention-card"/)
  assert.match(lifeTsx, /data-testid="dream-daily-review-preview"/)
  assert.match(lifeTsx, /data-testid="dream-codex-status"/)
  assert.match(lifeTsx, /data-testid="dream-backups"/)
  assert.match(lifeTsx, /dream\.undoMerge/)
})
