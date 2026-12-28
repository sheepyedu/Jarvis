'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const { mkdtempSync, rmSync } = require('node:fs')
const { join } = require('node:path')
const { tmpdir } = require('node:os')
const { DatabaseSync } = require('node:sqlite')
const { createLife } = require('../desktop/life.cjs')
const { createStore, day, dayKey, localDay } = require('../desktop/life-store.cjs')
const { createNoticeStore, createNotifications } = require('../desktop/notifications.cjs')

function timeAt(dayStr, h, m = 0) {
  const d = new Date(localDay(dayStr))
  d.setHours(h, m, 0, 0)
  return d.getTime()
}

function lifeFixture(t, extra = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'wave4-trackd-'))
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

test('W4-1: Multi-merge run-level DreamGraphBackup atomically undoes multiple memory_merge drafts without losing cards or corrupting versions', async (t) => {
  let stageArgs = null
  const f = lifeFixture(t, {
    agents: {
      cancel() {},
      async run(o) {
        await o.onTool('memory_lookup', {})
        await o.onTool('todo_lookup', {})
        const tl = await o.onTool('timeline_search', { limit: 10 })
        const evId = tl.items[0].id
        if (stageArgs) {
          for (const merge of stageArgs) {
            await o.onTool('memory_merge', { ...merge, evidence: [evId] })
          }
        }
        await o.onTool('dream_complete', { summary: 'Merged redundant cards' })
        return { text: 'done' }
      },
    },
  })

  // Seed 3 dream-managed notes + a neighbor linking to BOTH dropped cards
  const keep = f.db.memory(
    { title: 'API Spec', body: 'Core endpoint contract.', category: 'knowledge', memoryDomain: 'work' },
    'dream',
  )
  const drop1 = f.db.memory(
    { title: 'API Spec Copy 1', body: 'Auth header rules.', category: 'knowledge', memoryDomain: 'work' },
    'dream',
  )
  const drop2 = f.db.memory(
    { title: 'API Spec Copy 2', body: 'Pagination rules.', category: 'knowledge', memoryDomain: 'work' },
    'dream',
  )
  const neighbor = f.db.memory(
    {
      title: 'Backend Index',
      body: 'Points to both copies.',
      category: 'knowledge',
      memoryDomain: 'work',
      links: [drop1.id, drop2.id],
    },
    'dream',
  )

  // Configure authorized incremental Dreaming with an unseen timeline event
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
    items: [
      {
        source: 'jarvis',
        id: 'ev-multi-merge-1',
        at: f.getAt() - 5000,
        title: 'API review',
        body: 'Consolidate API specs',
      },
    ],
  })

  stageArgs = [
    { keep: keep.id, drop: drop1.id, body: 'Core endpoint contract.\n\nAuth header rules.' },
    {
      keep: keep.id,
      drop: drop2.id,
      body: 'Core endpoint contract.\n\nAuth header rules.\n\nPagination rules.',
    },
  ]

  await f.rpc('dream.run', { wait: true })

  // Both drop1 and drop2 were merged into keep, and neighbor links point to keep
  assert.equal(f.db.get('memory', drop1.id), null)
  assert.equal(f.db.get('memory', drop2.id), null)
  assert.match(f.db.get('memory', keep.id).body, /Pagination rules/)
  assert.deepEqual(f.db.get('memory', neighbor.id).links, [keep.id])

  // Exactly ONE atomic run-level dream-backup captures both drops & final expectedVersions
  const backups = await f.rpc('dream.backups')
  assert.equal(backups.total, 1)
  const backup = backups.items[0]
  assert.equal(backup.canRestore, true)
  assert.deepEqual(new Set(backup.sourceIds), new Set([drop1.id, drop2.id]))
  assert.equal(backup.expectedVersions[keep.id], f.db.get('memory', keep.id).version)
  assert.equal(backup.expectedVersions[neighbor.id], f.db.get('memory', neighbor.id).version)

  // Atomic undo restores survivor's original body, BOTH dropped cards, and neighbor's original links!
  const undone = await f.rpc('dream.undoMerge', { backupId: backup.id })
  assert.equal(undone.ok, true)
  assert.equal(f.db.get('memory', keep.id).body, 'Core endpoint contract.')
  assert.equal(f.db.get('memory', drop1.id).body, 'Auth header rules.')
  assert.equal(f.db.get('memory', drop2.id).body, 'Pagination rules.')
  assert.deepEqual(new Set(f.db.get('memory', neighbor.id).links), new Set([drop1.id, drop2.id]))
})

test('W4-2: First Dreaming audit-phase review.applySaved(savedMerges) captures DreamGraphBackup and atomically restores', async (t) => {
  const f = lifeFixture(t, {
    agents: {
      cancel() {},
      async run(o) {
        await o.onTool('memory_lookup', {})
        await o.onTool('todo_lookup', {})
        const tl = await o.onTool('timeline_search', { limit: 10 })
        const evIds = tl.items.map((x) => x.id)
        if (!o.dynamicTools.some((d) => d.name === 'memory_decide')) {
          // Draft phase: save two duplicate knowledge cards citing the same evidence
          await o.onTool('memory_save', {
            items: [
              {
                title: 'Deploy Pipeline Guide',
                body: 'Build with Vite and package with Electron Builder.',
                category: 'knowledge',
                memoryDomain: 'work',
                evidence: [evIds[0]],
              },
              {
                title: 'Deploy Pipeline - Guide',
                body: 'Sign Windows binaries before uploading artifacts.',
                category: 'knowledge',
                memoryDomain: 'work',
                evidence: [evIds[0]],
              },
            ],
            next: 'Audit duplicates',
          })
          await o.onTool('dream_complete', { summary: 'Initial draft complete' })
          return { text: 'draft ok' }
        }
        // Audit phase: review duplicate pairs and vote merge
        const pairs = await o.onTool('memory_review', { view: 'pairs' })
        assert.ok(pairs.items.length >= 1, 'Expected duplicate pair in audit review')
        const pair = pairs.items[0]
        await o.onTool('memory_decide', {
          decisions: [
            {
              key: pair.key,
              action: 'merge',
              reason: 'Same deployment guide',
              body: 'Build with Vite, sign Windows binaries, and upload artifacts.',
            },
          ],
        })
        await o.onTool('dream_complete', { summary: 'Audit merge complete' })
        return { text: 'audit ok' }
      },
    },
  })

  await f.rpc('event.ingest', {
    items: [
      {
        source: 'jarvis',
        id: 'ev-audit-1',
        at: f.getAt() - 10000,
        title: 'Release docs',
        body: 'Vite + Electron Builder + signing',
      },
    ],
  })

  await f.rpc('dream.first', { confirm: true, sources: ['jarvis'], wait: true })

  // After First Dreaming audit, only 1 merged knowledge card remains
  const remaining = f.db.rows('memory').filter((m) => m.category === 'knowledge')
  assert.equal(remaining.length, 1)
  assert.match(remaining[0].body, /sign Windows binaries/)

  // An audit-stage DreamGraphBackup was captured!
  const backups = await f.rpc('dream.backups')
  assert.equal(backups.total, 1)
  const auditBackup = backups.items[0]
  assert.equal(auditBackup.stage, 'audit')
  assert.equal(auditBackup.canRestore, true)
  assert.equal(auditBackup.sourceIds.length, 1)

  // Undoing the audit merge atomically restores both saved cards!
  const undone = await f.rpc('dream.undoMerge', { backupId: auditBackup.id })
  assert.equal(undone.ok, true)
  const afterUndo = f.db.rows('memory').filter((m) => m.category === 'knowledge')
  assert.equal(afterUndo.length, 2)
  const titles = afterUndo.map((m) => m.title).sort()
  assert.deepEqual(titles, ['Deploy Pipeline - Guide', 'Deploy Pipeline Guide'])
})

test('W4-3: Post-sleep consolidation catches up missed daily/weekly/monthly runs and runs BEFORE Codex retry gate', async (t) => {
  const f = lifeFixture(t)
  // Create memories on Sunday 2027-03-14 15:00
  f.setAt(timeAt('2027-03-14', 15, 0))
  const dupA = f.db.memory(
    { title: 'Cache Policy', body: 'TTL is 10 minutes.', category: 'knowledge', importance: 4 },
    'dream',
  )
  const dupB = f.db.memory(
    { title: 'Cache - Policy', body: 'Invalidate on write.', category: 'knowledge', importance: 2 },
    'dream',
  )
  // Active Codex outage retry gate in the future (would previously block local consolidation!)
  const wakeMonday = timeAt('2027-03-15', 9, 0)
  f.db.put('config', 'dream', {
    authorized: true,
    paused: false,
    auto: true,
    sources: ['jarvis'],
    interval: 120,
    cursor: timeAt('2027-03-14', 14, 0),
    next: wakeMonday + 7200000,
    retry: { code: 'provider_offline', count: 2, scheduledAt: wakeMonday - 1000, next: wakeMonday + 600000 },
  })

  // Laptop wakes Monday 2027-03-15 09:00 after sleeping through Sunday 21:30
  f.setAt(wakeMonday)
  await f.life.tick()

  // Catch-up ran despite being 09:00 AND despite active Codex retry backoff!
  assert.equal(f.db.get('memory', dupB.id), null)
  assert.match(f.db.get('memory', dupA.id).body, /Invalidate on write/)
  const stamps1 = f.db.get('config', 'dream-consolidations') || {}
  assert.ok(stamps1['daily:2027-03-14'], 'Missed Sunday daily consolidation should catch up')
  assert.ok(stamps1['weekly:2027-03-08'], 'Missed Sunday weekly consolidation should catch up')

  // Now test month-end catch-up after sleeping through 2027-03-31 21:30 and waking April 2 10:00
  f.setAt(timeAt('2027-01-10', 10, 0))
  const dormantTask = f.db.memory(
    { title: 'January Cleanup', body: 'Completed long ago', category: 'tasks', state: 4 },
    'dream',
  )
  const wakeApril2 = timeAt('2027-04-02', 10, 0)
  f.setAt(wakeApril2)
  f.db.put('config', 'dream', {
    ...f.db.get('config', 'dream'),
    next: wakeApril2 + 7200000,
    retry: { code: 'quota_exhausted', count: 1, scheduledAt: wakeApril2 - 1000, next: wakeApril2 + 3600000 },
  })
  await f.life.tick()

  const stamps2 = f.db.get('config', 'dream-consolidations') || {}
  assert.ok(stamps2['monthly:2027-03-01'], 'Missed March monthly consolidation should catch up on April 2')
  assert.equal(f.db.get('memory', dormantTask.id).frozen, true, 'Dormant completed task should retire during catch-up')
})

test('W4-4: 3-card multi-project and multi-deadline cluster safety prevents merging incompatible task clusters', async (t) => {
  const f = lifeFixture(t)
  const projA = f.db.memory({ title: 'Project Alpha', body: 'A', category: 'projects' }, 'dream')
  const projB = f.db.memory({ title: 'Project Beta', body: 'B', category: 'projects' }, 'dream')

  // Create project-linked cards first and unlinked seed LAST so db.rows('memory') (DESC) picks
  // the unlinked card as `seed`, specifically exercising the 3-card cumulative project check!
  f.db.memory(
    { title: 'Ship Release Notes', body: 'Alpha highlights.', category: 'tasks', state: 1, links: [projA.id] },
    'dream',
  )
  f.db.memory(
    { title: 'Ship Release Notes', body: 'Beta highlights.', category: 'tasks', state: 1, links: [projB.id] },
    'dream',
  )
  f.db.memory(
    { title: 'Ship Release Notes', body: 'Draft outline.', category: 'tasks', state: 1, links: [] },
    'dream',
  )

  // Same for 3-card multi-deadline check: two distinct deadlines first, then un-dated seed LAST
  const due1 = timeAt('2027-03-20', 12, 0)
  const due2 = timeAt('2027-03-25', 12, 0)
  f.db.memory(
    { title: 'Prepare Demo', body: 'Day 1 demo.', category: 'tasks', state: 1, deadline: due1 },
    'dream',
  )
  f.db.memory(
    { title: 'Prepare Demo', body: 'Day 2 demo.', category: 'tasks', state: 1, deadline: due2 },
    'dream',
  )
  f.db.memory(
    { title: 'Prepare Demo', body: 'Base slides.', category: 'tasks', state: 1 },
    'dream',
  )

  await f.rpc('dream.consolidate', { kind: 'daily', day: '2027-03-14' })

  // No surviving task card may link to BOTH projA and projB, and both projects remain represented separately!
  const remainingRelease = f.db
    .rows('memory')
    .filter((m) => m.category === 'tasks' && m.title === 'Ship Release Notes')
  assert.equal(remainingRelease.length, 2, 'Incompatible project task must remain separate')
  const seenProjects = new Set()
  for (const card of remainingRelease) {
    const projs = card.links.filter((l) => l === projA.id || l === projB.id)
    assert.equal(projs.length, 1, 'Each surviving task must link to at most one distinct project')
    seenProjects.add(projs[0])
  }
  assert.deepEqual(seenProjects, new Set([projA.id, projB.id]))

  // Distinct deadlines must also remain separate!
  const remainingDemo = f.db
    .rows('memory')
    .filter((m) => m.category === 'tasks' && m.title === 'Prepare Demo')
  assert.equal(remainingDemo.length, 2, 'Distinct deadline task must remain separate')
  assert.deepEqual(new Set(remainingDemo.map((c) => c.deadline)), new Set([due1, due2]))
})

test('W4-5: User-edited standalone Dream todo is protected under protectManual, and completing task memory clears linked todo proposal', async (t) => {
  const f = lifeFixture(t)

  // Dream creates a standalone todo
  const dreamTodo = f.db.todo({ text: 'Follow up with vendor', priority: 3 }, 'dream')
  assert.equal(dreamTodo.source, 'dream')
  assert.equal(dreamTodo.dreamManaged, true)

  // Under protectManual, agent CAN still update an unedited Dream todo
  const protectedTools = f.life.tools('all', true, { protectManual: true })
  await protectedTools.onTool('todo_update', { id: dreamTodo.id, text: 'Follow up with vendor ASAP' })
  assert.equal(f.db.get('todo', dreamTodo.id).text, 'Follow up with vendor ASAP')

  // User edits the standalone Dream todo -> dreamManaged flips to false while source remains 'dream'
  const userEdited = await f.rpc('todo.save', { id: dreamTodo.id, text: 'User custom wording' })
  assert.equal(userEdited.source, 'dream')
  assert.equal(userEdited.dreamManaged, false)

  // Now protectManual agent AND direct dream-mode write BOTH reject with manual_record!
  await assert.rejects(
    protectedTools.onTool('todo_update', { id: dreamTodo.id, text: 'Overwrite attempt' }),
    /manual_record/,
  )
  assert.throws(
    () => f.db.todo({ id: dreamTodo.id, text: 'Dream overwrite attempt' }, 'dream'),
    /manual_record/,
  )

  // Completing a task memory as user clears any pending proposal on the linked todo!
  const taskCard = await f.rpc('memory.save', {
    title: 'Submit tax form',
    category: 'tasks',
    state: 1,
  })
  const linkedTodo = await f.rpc('todo.save', { memoryId: taskCard.id })
  // Propose completion on the linked todo
  await f.life.tools('all', true).onTool('todo_update', {
    id: linkedTodo.id,
    done: true,
    completionReason: 'Receipt found',
  })
  assert.equal(f.db.get('todo', linkedTodo.id).proposal, 'Receipt found')
  assert.equal(f.db.get('todo', linkedTodo.id).finished, null)

  // User completes the task memory (state=4)
  await f.rpc('memory.save', { id: taskCard.id, state: 4 })
  const afterTodo = f.db.get('todo', linkedTodo.id)
  assert.ok(afterTodo.finished, 'Linked todo should be marked finished')
  assert.equal(afterTodo.proposal, null, 'Pending proposal on linked todo must be cleared on completion')
})

test('W4-6: schedule_busy keeps recurring Work schedule enabled, schedule.save refreshes bind, and dream.config syncs notifications without recursion', async (t) => {
  let currentBind = {
    id: 'work-chat-1',
    agent: 'codex',
    host: null,
    cwd: '/repo',
    access: 'read',
    model: 'gpt-6.3-astra',
    effort: 'high',
    scope: 'work',
    board: null,
  }
  let dispatchErr = 'schedule_busy'
  const notifyChanges = []
  let lifeRef
  const f = lifeFixture(t, {
    scheduleBinding: (chatId) => (chatId === 'work-chat-1' ? { ...currentBind } : null),
    dispatch: async () => {
      if (dispatchErr) throw Error(dispatchErr)
      return { text: 'Completed!', chatId: 'work-chat-1' }
    },
    onNotificationsChange: (val) => {
      notifyChanges.push(val)
      // Simulate re-entrant call back into dream.config from main.cjs preferences sync
      lifeRef.handle('dream.config', { notifications: val }).catch(() => {})
    },
  })
  lifeRef = f.life

  // Create recurring Work schedule
  const job = await f.rpc('schedule.save', {
    prompt: 'Check build status',
    minutes: 5,
    frequency: 'hourly',
    chatId: 'work-chat-1',
    bind: { ...currentBind },
  })
  assert.equal(job.enabled, true)

  // Advance clock so schedule is due, dispatch rejects with 'schedule_busy'
  f.setAt(job.at + 1000)
  const finished = await f.rpc('schedule.run', { id: job.id })
  assert.equal(finished.error, 'schedule_busy')
  assert.equal(finished.enabled, true, 'Recurring Work schedule MUST stay enabled after schedule_busy!')
  assert.ok(finished.at > job.at, 'Next slot should advance to next hourly run')

  // Explicit schedule.save edit with refreshed bind succeeds and clears stale error
  currentBind = { ...currentBind, model: 'gpt-6.2-sol', access: 'full' }
  const rebound = await f.rpc('schedule.save', {
    id: job.id,
    prompt: 'Check build status v2',
    chatId: 'work-chat-1',
    bind: { ...currentBind },
  })
  assert.equal(rebound.bind.model, 'gpt-6.2-sol')
  assert.equal(rebound.bind.access, 'full')
  assert.equal(rebound.error, null)

  // Tampered bind on edit is still rejected
  await assert.rejects(
    f.rpc('schedule.save', {
      id: job.id,
      chatId: 'work-chat-1',
      bind: { ...currentBind, scope: 'all' },
    }),
    /schedule_context_changed/,
  )

  // Bidirectional notifications sync guarded against recursion
  await f.rpc('dream.config', { notifications: false })
  assert.deepEqual(notifyChanges, [false], 'onNotificationsChange should fire once without recursion')
  await f.rpc('dream.config', { notifications: true, syncOrigin: 'preferences' })
  assert.deepEqual(notifyChanges, [false], 'syncOrigin: preferences must not bounce back')
  await f.rpc('dream.config', { notifications: true })
  assert.deepEqual(notifyChanges, [false, true])
})

test('W4-7: life.cjs allows combined scope in references() for non-private personal cards and enforces options.homeScope()', async (t) => {
  let hostScope = 'all'
  let capturedTools = null
  const f = lifeFixture(t, {
    homeScope: () => hostScope,
    agents: {
      cancel() {},
      async run(args) {
        capturedTools = args.dynamicTools
        return { text: 'Checked.' }
      },
    },
  })

  const personalPublic = await f.rpc('memory.save', {
    title: 'Weekend Hiking Plan',
    body: 'Trail starts at 8am',
    category: 'life',
    memoryDomain: 'personal',
    isPrivate: false,
  })
  const personalPrivate = await f.rpc('memory.save', {
    title: 'Private Medical Note',
    body: 'Confidential',
    category: 'life',
    memoryDomain: 'personal',
    isPrivate: true,
  })
  const workPublic = await f.rpc('memory.save', {
    title: 'Q2 Roadmap',
    body: 'Ship Wave 4',
    category: 'projects',
    memoryDomain: 'work',
    isPrivate: false,
  })

  // 'combined' scope permits non-private personal AND work cards chosen in MemoryChooser
  const refs = f.life.references({ scope: 'combined' }, [
    { id: personalPublic.id, version: personalPublic.version },
    { id: workPublic.id, version: workPublic.version },
  ])
  assert.equal(refs.length, 2)
  assert.equal(refs[0].title, 'Weekend Hiking Plan')

  // 'combined' scope rejects private cards
  assert.throws(
    () => f.life.references({ scope: 'combined' }, [{ id: personalPrivate.id, version: personalPrivate.version }]),
    /invalid_scope/,
  )

  // Host homeScope = 'work' clamps wider requested 'all' scope in references()
  hostScope = 'work'
  assert.throws(
    () => f.life.references({ scope: 'all' }, [{ id: personalPublic.id, version: personalPublic.version }]),
    /invalid_scope/,
  )
  assert.equal(
    f.life.references({ scope: 'all' }, [{ id: workPublic.id, version: workPublic.version }]).length,
    1,
  )

  // Host homeScope = 'none' clamps ask() with unspecified or 'all' scope to empty dynamicTools
  hostScope = 'none'
  await f.rpc('chat.send', { page: 'memory', text: 'List memories', scope: 'all' })
  await new Promise((r) => setTimeout(r, 25))
  assert.deepEqual(capturedTools, [], 'homeScope=none must strip memory/todo tools even when scope=all is requested')
})

test('W4-8: review.cancel cancels Dreaming report during scan phase and manualReviewError persists and surfaces in review.get', async (t) => {
  let releaseScan
  let agentShouldFail = true
  const f = lifeFixture(t, {
    connectors: {
      visibility: () => 'v1',
      scopeFingerprint: () => 's1',
      async handle(method) {
        if (method === 'list') {
          return {
            providers: [{ id: 'jarvis', name: 'Jarvis' }],
            accounts: [{ id: 'a1', source: 'jarvis', enabled: true, count: 1, lastSync: 0, snapshot: 'snap1' }],
          }
        }
        if (method === 'records') {
          await new Promise((resolve) => {
            releaseScan = resolve
          })
          return { records: [], total: 0 }
        }
        return {}
      },
    },
    agents: {
      cancel() {},
      async run() {
        if (agentShouldFail) throw Error('ECONNRESET network offline')
        return { text: '# 2027-03-14\n\nRecovered summary.' }
      },
    },
  })

  f.db.put('config', 'dream', {
    authorized: true,
    paused: false,
    auto: true,
    sources: ['jarvis'],
    interval: 120,
    cursor: f.getAt() - 3600000,
    next: f.getAt() + 7200000,
  })

  // 1. Launch Dreaming daily report -> pauses inside 'scan' phase before current() job is created
  const runPromise = f.rpc('dream.run', { report: true, kind: 'daily', day: '2027-03-14', wait: true })
  for (let i = 0; i < 30 && !releaseScan; i++) await new Promise((r) => setTimeout(r, 10))
  assert.ok(releaseScan, 'Expected Dreaming report to be in scan phase')

  // review.get reports generating even during scan phase
  const duringScan = await f.rpc('review.get', { day: '2027-03-14', cacheOnly: true })
  assert.equal(duringScan.generating?.key, 'daily:2027-03-14')

  // review.cancel cancels the scan-phase report cleanly!
  const cancelled = await f.rpc('review.cancel')
  assert.equal(cancelled, true)
  releaseScan()
  await runPromise
  const afterCancel = await f.rpc('review.get', { day: '2027-03-14', cacheOnly: true })
  assert.equal(afterCancel.generating, null)

  // 2. Manual review failure persists manualReviewError and surfaces in review.get
  agentShouldFail = true
  await f.rpc('review.generate', {
    kind: 'daily',
    day: '2027-03-14',
    prompt: 'Daily facts',
    english: true,
  })
  // Wait for async manual review rejection to settle
  let rev
  for (let i = 0; i < 40; i++) {
    rev = await f.rpc('review.get', { day: '2027-03-14', cacheOnly: true })
    if (rev.manualReviewError && !rev.generating) break
    await new Promise((r) => setTimeout(r, 10))
  }
  assert.ok(rev.manualReviewError, 'manualReviewError must be surfaced in review.get')
  assert.equal(rev.manualReviewError.code, 'provider_offline')
  assert.equal(rev.manualReviewError.key, 'daily:2027-03-14')
  assert.equal(rev.manualReviewErrors['daily:2027-03-14']?.code, 'provider_offline')

  // Subsequent successful manual review clears manualReviewError!
  agentShouldFail = false
  await f.rpc('review.generate', {
    kind: 'daily',
    day: '2027-03-14',
    prompt: 'Daily facts retry',
    english: true,
    wait: true,
  })
  const afterSuccess = await f.rpc('review.get', { day: '2027-03-14', cacheOnly: true })
  assert.equal(afterSuccess.manualReviewError, null)
  assert.equal(afterSuccess.reports.length, 1)
})

test('W4-9: notifications.cjs omits noticeId from route when kind=attention targets overview without featuredTodo/suggestion', (t) => {
  const db = new DatabaseSync(':memory:')
  db.exec('CREATE TABLE chats(id TEXT PRIMARY KEY)')
  t.after(() => db.close())
  const inbox = createNoticeStore(db)
  const store = {
    inbox,
    prefs: () => ({ notify: true, notificationDetails: false, lang: 'en' }),
  }
  const hub = createNotifications({
    store,
    Notification: { isSupported: () => false },
    emit() {},
    phone() {},
    show() {},
    sandbox: true,
    now: () => 1700000000000,
  })

  // Outage attention notification targeting overview with a noticeId
  const rOutage = inbox.add(
    { kind: 'attention', page: 'dream', initial: 'overview', noticeId: 'outage-99' },
    1700000000000,
  )
  const destOutage = hub.resolve(rOutage.id)
  assert.deepEqual(destOutage, { page: 'dream', initial: 'overview' })
  assert.equal('noticeId' in destOutage, false)

  // Attention notification WITH featuredTodo targets messages and preserves noticeId + featuredTodo
  const rTodo = inbox.add(
    { kind: 'attention', noticeId: 'att-42', featuredTodo: 'todo-7' },
    1700000001000,
  )
  const destTodo = hub.resolve(rTodo.id)
  assert.deepEqual(destTodo, {
    page: 'dream',
    initial: { tab: 'messages', noticeId: 'att-42', featuredTodo: 'todo-7' },
    noticeId: 'att-42',
    featuredTodo: 'todo-7',
  })
})

test('W4-10: Static UI parity checks across PeopleImport, Tour, ReviewParity.css, Life.css, SidebarNav, Life.tsx, and main.tsx', () => {
  const peopleImport = fs.readFileSync(join(__dirname, '../src/PeopleImport.tsx'), 'utf8')
  const tour = fs.readFileSync(join(__dirname, '../src/Tour.tsx'), 'utf8')
  const reviewCss = fs.readFileSync(join(__dirname, '../src/ReviewParity.css'), 'utf8')
  const lifeCss = fs.readFileSync(join(__dirname, '../src/Life.css'), 'utf8')
  const sidebarTsx = fs.readFileSync(join(__dirname, '../src/SidebarNav.tsx'), 'utf8')
  const sidebarCss = fs.readFileSync(join(__dirname, '../src/SidebarNav.css'), 'utf8')
  const lifeTsx = fs.readFileSync(join(__dirname, '../src/Life.tsx'), 'utf8')
  const mainTsx = fs.readFileSync(join(__dirname, '../src/main.tsx'), 'utf8')

  // PeopleImport uses 亲人 (never 家人)
  assert.match(peopleImport, /t\('亲人', 'Family'\)/)
  assert.doesNotMatch(peopleImport, /t\('家人'/)

  // Tour review selector targets .rv-date .lf-seg (not broken .lf-card .lf-seg)
  assert.match(tour, /review:\s*\[\s*\[\s*'\.rv-date \.lf-seg'/)
  assert.doesNotMatch(tour, /'\.lf-card \.lf-seg'/)

  // ReviewParity.css removes double-thumb ::after on modal switches & adds WCAG AA light-mode #b45309
  assert.match(
    reviewCss,
    /\.lf-modal :is\(\.rp-config, \.lf-grid label\.lf-box\.lf-row\) input\[role='switch'\]::after\s*\{\s*content:\s*none;\s*\}/,
  )
  assert.match(reviewCss, /\.light \.lf \.dp \.lf-status \.lf-warn[\s\S]*#b45309/)
  assert.match(lifeCss, /\.light \.lf \.lf-warn[\s\S]*#b45309/)

  // SidebarNav.css scopes .j-status-dot inside .j-codex-status; SidebarNav.tsx pins Codex & reads agents.status signedIn/account
  assert.match(sidebarCss, /\.j-codex-status \.j-status-dot\s*\{/)
  assert.doesNotMatch(sidebarCss, /^\.j-status-dot\b/m)
  assert.match(sidebarTsx, /codex\?\.account \|\| boot\?\.account/)
  assert.match(sidebarTsx, /typeof codex\?\.signedIn === 'boolean'/)
  assert.doesNotMatch(sidebarTsx, /activeName/)

  // Life.tsx: useHomeScope no stale chat fallback; bidirectional signal labels; Sources copy; manual review direct submit & error alert
  assert.doesNotMatch(lifeTsx, /chats\.find\(\(c: any\) => !c\.work && !c\.mobile && !c\.archived\)/)
  assert.match(lifeTsx, /messages:\s*t\('信息收发',\s*'Messages'\)/)
  assert.match(lifeTsx, /whatsapp:\s*t\('WhatsApp收发',\s*'WhatsApp'\)/)
  assert.match(lifeTsx, /feishu:\s*t\('飞书收发',\s*'Feishu'\)/)
  assert.match(lifeTsx, /wechat:\s*t\('微信收发',\s*'WeChat'\)/)
  assert.match(lifeTsx, /GitHub 仅统计本人的活动/)
  assert.match(lifeTsx, /data-testid="review-error"/)
  assert.match(lifeTsx, /HIDE_PEOPLE_SAMPLE_KEY/)
  assert.match(lifeTsx, /function useDataState/)
  assert.match(lifeTsx, /fetchedNonce < deepLink\.seq/)

  // main.tsx: Voice float dock checks finishingInChat and listens for voice-chat-created
  assert.match(mainTsx, /voiceDock\.finishingInChat/)
  assert.match(mainTsx, /addEventListener\('voice-chat-created'/)
})
