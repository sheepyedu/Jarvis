'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { randomUUID, createHash } = require('node:crypto')

const { createStore, createChats } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { createPeerCoordinator } = require('../desktop/work-team.cjs')

const SRC_DIR = path.join(__dirname, '..', 'src')

function makeFixture(t, opts = {}) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'wave4-c-'))
  const store = createStore(root)
  const runs = []
  const activities = []
  const deferreds = []
  let now = Date.now()
  let steerResult = true
  let peerCoordinator = null

  const agents = opts.agents || {
    run(runOpts, onEvent) {
      runs.push(runOpts)
      if (typeof opts.onRun === 'function') {
        return opts.onRun(runOpts, onEvent, deferreds)
      }
      if (runOpts.prompt.startsWith('HOLD')) {
        return new Promise((resolve) => deferreds.push({ opts: runOpts, resolve, onEvent }))
      }
      return Promise.resolve({ text: 'OK: ' + runOpts.prompt })
    },
    cancel() {
      const d = deferreds.shift()
      d?.resolve({ text: '' })
      return true
    },
    async handle(method, p) {
      if (method === 'steer') return typeof steerResult === 'function' ? steerResult(p) : steerResult
      return false
    },
  }

  const connectors = {
    async handle(method, payload) {
      if (method === 'activity') activities.push(payload)
      return true
    },
    observe() {},
  }

  let chats
  const life =
    opts.life ||
    createLife({
      root,
      sandbox: true,
      agents,
      connectors,
      emit() {},
      notify() {},
      now: () => now,
      dispatch: (o) => chats.dispatch(o),
      scheduleBinding: (id) => chats.scheduleBinding(id),
      autoTick: false,
    })

  chats = createChats({
    store,
    agents,
    connectors,
    life,
    emit() {},
    notify() {},
    sandbox: true,
    root,
    ...(opts.withPeer ? { getPeerCoordinator: () => peerCoordinator } : {}),
  })

  if (opts.withPeer) {
    peerCoordinator = createPeerCoordinator({
      store,
      boards: () => store.get('boards', []),
      saveBoards: (all) => store.put('boards', all),
      running: chats.running,
      deliverMessage: opts.deliverMessage || (async () => ({ status: 'done', reply: 'ack-from-peer' })),
    })
  }

  t.after(async () => {
    life?.dispose?.()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })

  return {
    root,
    store,
    life,
    chats,
    runs,
    activities,
    deferreds,
    peerCoordinator,
    setSteer: (v) => {
      steerResult = v
    },
    advance: (ms) => {
      now += ms
    },
  }
}

test('chats · Claude/Antigravity/DSH -> Codex switch accepts tier while non-Codex still rejects tier', async (t) => {
  const f = makeFixture(t)
  for (const fromAgent of ['claude', 'antigravity', 'dsh']) {
    const c = f.chats.create({ work: true, agent: fromAgent })
    // Reject changing tier while staying on non-Codex
    assert.throws(() => f.chats.edit(c.id, { tier: 'fast' }), /无法在此会话更改速度/)
    // Allow switching to Codex with tier in the same patch
    const switched = f.chats.edit(c.id, { agent: 'codex', model: 'gpt-6.3-astra', effort: 'high', tier: 'fast' })
    assert.equal(switched.agent, 'codex')
    assert.equal(switched.tier, 'fast')
  }

  // Switching to remote host + tier must still be rejected
  const host = { host: 'srv.invalid', user: 'u', port: 22, cwd: '~', identityFile: '' }
  f.store.put('settings', { hosts: [host] })
  const local = f.chats.create({ work: true, agent: 'codex' })
  assert.throws(() => f.chats.edit(local.id, { host, tier: 'fast' }), /无法在此会话更改速度/)
})

test('chats · remote /goal is rejected BEFORE SQLite mutation (no poisoned blocked goal or orphan messages)', async (t) => {
  const f = makeFixture(t)
  const host = { host: 'remote.invalid', user: 'alice', port: 22, cwd: '~/proj', identityFile: '' }
  f.store.put('settings', { hosts: [host] })
  const remoteChat = f.chats.create({ work: true, agent: 'codex', host, scope: 'none' })
  const before = f.store.chat(remoteChat.id)

  await assert.rejects(
    f.chats.dispatch({ chatId: remoteChat.id, prompt: 'Deploy', goal: 'Deploy' }),
    /远端 SSH 会话不支持 \/goal/,
  )

  // Zero DB mutations: no goal field saved, no user/assistant rows inserted, no agent run started
  assert.equal(f.runs.length, 0)
  assert.deepEqual(f.store.history(remoteChat.id), [])
  assert.equal(f.store.chat(remoteChat.id).goal, undefined)
  assert.deepEqual(f.store.chat(remoteChat.id), before)
})

test('chats · Home /goal requires full access while Work /goal still works with read access', async (t) => {
  const f = makeFixture(t)
  const readHome = f.chats.create({ work: false, agent: 'codex', access: 'read', scope: 'work' })
  const wsHome = f.chats.create({ work: false, agent: 'codex', access: 'workspace', scope: 'work' })
  const fullHome = f.chats.create({ work: false, agent: 'codex', access: 'full', scope: 'all' })
  const readWork = f.chats.create({ work: true, agent: 'codex', access: 'read', scope: 'work' })

  await assert.rejects(
    f.chats.dispatch({ chatId: readHome.id, prompt: 'Ship', goal: 'Ship' }),
    /完全访问/,
  )
  await assert.rejects(
    f.chats.dispatch({ chatId: wsHome.id, prompt: 'Ship', goal: 'Ship' }),
    /完全访问/,
  )
  assert.equal(f.store.history(readHome.id).length, 0)
  assert.equal(f.store.history(wsHome.id).length, 0)
  assert.equal(f.runs.length, 0)

  // Full-access Home and read-only Work both succeed (mark goal complete via onEvent)
  const f2 = makeFixture(t, {
    onRun(runOpts, onEvent) {
      onEvent?.({ type: 'goal', objective: runOpts.goal, status: 'complete' })
      return Promise.resolve({ text: 'Done goal' })
    },
  })
  const fullHome2 = f2.chats.create({ work: false, agent: 'codex', access: 'full', scope: 'all' })
  const readWork2 = f2.chats.create({ work: true, agent: 'codex', access: 'read', scope: 'work' })
  await f2.chats.dispatch({ chatId: fullHome2.id, prompt: 'Ship home', goal: 'Ship home' })
  await f2.chats.dispatch({ chatId: readWork2.id, prompt: 'Ship work', goal: 'Ship work' })
  assert.equal(f2.runs.length, 2)
  assert.equal(f2.store.chat(fullHome2.id).goal.status, 'complete')
  assert.equal(f2.store.chat(readWork2.id).goal.status, 'complete')
})

test('chats · rawPrompt keeps chat history, title & activity log clean while onDelta streams & resets on tool flush', async (t) => {
  const deltas = []
  const f = makeFixture(t, {
    onRun(runOpts, onEvent) {
      onEvent?.({ type: 'delta', text: 'Checking ' })
      onEvent?.({ type: 'delta', text: 'calendar.' })
      onEvent?.({ type: 'tool', id: 't1', name: 'calendar_read', status: 'running' })
      onEvent?.({ type: 'delta', text: 'You have 2 meetings.' })
      return Promise.resolve({ text: 'You have 2 meetings.' })
    },
  })

  const home = f.chats.create({ work: false, access: 'full', scope: 'all' })
  const rawPrompt = 'What is on my calendar today?'
  const decoratedPrompt =
    rawPrompt + '\n\nLive voice: answer immediately and directly. Omit process narration.'

  await f.chats.dispatch({
    chatId: home.id,
    prompt: decoratedPrompt,
    rawPrompt,
    onDelta: (delta, full, meta) => deltas.push({ delta, full, meta }),
  })

  // Agent received the decorated prompt
  assert.equal(f.runs[0].prompt, decoratedPrompt)

  // Stored user row, chat title, and activity log stay clean with rawPrompt only
  const rows = f.store.history(home.id)
  assert.equal(rows[0].role, 'user')
  assert.equal(rows[0].content, rawPrompt)
  assert.doesNotMatch(rows[0].content, /Live voice/)
  assert.equal(f.store.chat(home.id).title, rawPrompt)
  assert.equal(f.activities[0].body, rawPrompt)

  // onDelta streamed incremental text + reset signal on tool flush + post-tool text
  assert.deepEqual(deltas[0], { delta: 'Checking ', full: 'Checking ', meta: undefined })
  assert.deepEqual(deltas[1], { delta: 'calendar.', full: 'Checking calendar.', meta: undefined })
  assert.deepEqual(deltas[2], { delta: '', full: '', meta: { reset: true } })
  assert.deepEqual(deltas[3], {
    delta: 'You have 2 meetings.',
    full: 'You have 2 meetings.',
    meta: undefined,
  })
})

test('chats · peerCoordinator wires jarvis_team & doc_* for local + remote members, passes boardId & updates toolList', async (t) => {
  const f = makeFixture(t, { withPeer: true })
  const host = {
    id: randomUUID(),
    host: 'gpu.invalid',
    user: 'dev',
    port: 22,
    cwd: '~/repo',
    identityFile: '',
    label: 'GPU Box',
    proxyJump: 'bastion.invalid',
  }
  f.store.put('settings', { hosts: [host] })

  const group = f.chats.board({ title: 'Cross-Machine Team' })
  const localClaude = f.chats.create({ work: true, agent: 'claude', board: group.id, title: 'Local Claude' })
  const remoteClaude = f.chats.create({
    work: true,
    agent: 'claude',
    host,
    board: group.id,
    title: 'Remote Claude',
    scope: 'none',
  })
  const remoteAgy = f.chats.create({
    work: true,
    agent: 'antigravity',
    host,
    board: group.id,
    title: 'Remote AGY',
    scope: 'none',
  })

  // Extended host fields preserved cleanly on c.host
  assert.equal(remoteClaude.host.id, host.id)
  assert.equal(remoteClaude.host.proxyJump, 'bastion.invalid')
  assert.equal(remoteClaude.host.label, 'GPU Box')

  const expectedPeerTools = ['jarvis_team', 'doc_list', 'doc_read', 'doc_update', 'doc_ack']
  for (const member of [localClaude, remoteClaude, remoteAgy]) {
    const kit = f.chats.tools(member)
    const names = kit.dynamicTools.map((d) => d.name)
    for (const toolName of expectedPeerTools) {
      assert.ok(names.includes(toolName), `${member.title} missing ${toolName}`)
    }
    const listed = (await f.chats.handle('toolList', { id: member.id })).map((x) => x.name)
    for (const toolName of ['board_read', 'board_post', ...expectedPeerTools]) {
      assert.ok(listed.includes(toolName), `toolList for ${member.title} missing ${toolName}`)
    }
  }

  // Invoke jarvis_team list and doc_update -> routed through peerCoordinator
  const listRes = await f.chats.tools(remoteClaude).onTool('jarvis_team', { action: 'list' })
  assert.equal(listRes.group_id, group.id)
  assert.equal(listRes.members.length, 3)

  const docRes = await f.chats.tools(localClaude).onTool('doc_update', {
    target: group.id,
    request: 'req-1',
    message: JSON.stringify({ section: 'Plan', base: 0, body: 'Initial plan' }),
  })
  assert.equal(docRes.ok, true)
  assert.equal(docRes.rev, 1)

  const readRes = await f.chats.tools(remoteAgy).onTool('doc_read', { target: group.id })
  assert.equal(readRes.sectionState.Plan.body, 'Initial plan')

  // Dispatch passes boardId into agents.run
  await f.chats.dispatch({ chatId: remoteClaude.id, prompt: 'Check board' })
  assert.equal(f.runs.at(-1).boardId, group.id)
})

test('chats · remoteSession, truncatedEvent & rehydrate persist daemonSessionId/serverInstanceId and forward daemonSessionId', async (t) => {
  const f = makeFixture(t, {
    onRun(runOpts, onEvent) {
      if (f.runs.length === 1) {
        onEvent?.({
          type: 'remoteSession',
          daemonSessionId: 'daemon-sess-01',
          serverInstanceId: 'srv-inst-abc',
          cwd: '/home/dev/repo',
        })
        onEvent?.({
          type: 'truncatedEvent',
          seq: 42,
          fullBytes: 150000,
          head: 'Truncated preview...',
          daemonSessionId: 'daemon-sess-01',
        })
        onEvent?.({
          type: 'rehydrate',
          daemonSessionId: 'daemon-sess-01',
          latestSeq: 45,
          oldestSeq: 10,
          hasOlder: true,
          count: 35,
        })
      }
      return Promise.resolve({ text: 'Done' })
    },
  })

  const host = { host: 'srv.invalid', user: 'dev', port: 22, cwd: '~/repo', identityFile: '' }
  f.store.put('settings', { hosts: [host] })
  const c = f.chats.create({ work: true, agent: 'codex', host, scope: 'none' })

  await f.chats.dispatch({ chatId: c.id, prompt: 'Turn 1' })
  const saved = f.store.chat(c.id)
  assert.equal(saved.daemonSessionId, 'daemon-sess-01')
  assert.equal(saved.serverInstanceId, 'srv-inst-abc')

  const assistantMsg = f.store.history(c.id).at(-1)
  assert.equal(assistantMsg.truncated, true)
  assert.equal(assistantMsg.remoteSeq, 42)
  assert.equal(assistantMsg.remoteLatestSeq, 45)
  assert.equal(assistantMsg.remoteOldestSeq, 10)
  assert.equal(assistantMsg.remoteHasOlder, true)

  // Second turn passes persisted daemonSessionId into agents.run
  await f.chats.dispatch({ chatId: c.id, prompt: 'Turn 2' })
  assert.equal(f.runs[1].daemonSessionId, 'daemon-sess-01')
})

test('chats · mobile persists mobile:isMobile and retains non-all desktop history while filtering all/memory when mobileScope=none', async (t) => {
  const f = makeFixture(t)

  // 1. Mobile-only chat called without explicit mobile:true still persists mobile:true on rows
  const mobileChat = f.chats.create({ mobile: true, scope: 'none' })
  await f.chats.dispatch({ chatId: mobileChat.id, prompt: 'Hello from mobile chat' })
  const mobileRows = f.store.history(mobileChat.id)
  assert.equal(mobileRows.length, 2)
  assert.equal(mobileRows[0].mobile, true)
  assert.equal(mobileRows[1].mobile, true)

  // 2. Desktop work-scoped chat continued on mobile with scope=none retains prior desktop turns
  const desktopWork = f.chats.create({ work: false, access: 'read', scope: 'work' })
  await f.chats.dispatch({ chatId: desktopWork.id, prompt: 'Desktop public context' })
  await f.chats.dispatch({ chatId: desktopWork.id, prompt: 'Mobile follow-up', mobile: true, scope: 'none' })
  const mobileContinuationRun = f.runs.at(-1)
  assert.ok(
    mobileContinuationRun.history.some((h) => h.content === 'Desktop public context'),
    'desktop non-all turn should be retained on mobile continuation',
  )

  // 3. Desktop scope=all chat continued on mobile with mobileScope=none filters out scope=all desktop turns
  const desktopAll = f.chats.create({ work: false, access: 'full', scope: 'all' })
  await f.chats.dispatch({ chatId: desktopAll.id, prompt: 'Private desktop secret' })
  await f.chats.dispatch({ chatId: desktopAll.id, prompt: 'Mobile isolated check', mobile: true, scope: 'none' })
  const filteredRun = f.runs.at(-1)
  assert.ok(
    !filteredRun.history.some((h) => h.content === 'Private desktop secret'),
    'scope=all desktop turn must be filtered when mobileScope=none',
  )
})

test('chats · scheduled Work run throws schedule_busy (not schedule_context_changed) when running or queued, keeping schedule enabled', async (t) => {
  const f = makeFixture(t)
  const work = f.chats.create({ work: true, agent: 'codex' })
  const job = await f.chats.handle('scheduleSave', {
    chatId: work.id,
    prompt: 'Periodic check',
    minutes: 5,
    frequency: 'daily',
  })

  // Start a held turn so running.has(work.id) is true
  await f.chats.handle('send', { chatId: work.id, prompt: 'HOLD active work' })

  // Trigger schedule while busy -> records schedule_busy WITHOUT disabling schedule!
  const ran = await f.life.handle('schedule.run', { id: job.id })
  assert.equal(ran.error, 'schedule_busy')
  assert.equal(ran.enabled, true)

  // Enqueue a paused item, finish active turn -> still busy due to pending queue -> schedule_busy & stays enabled!
  const activeRunId = f.chats.running.get(work.id).m.id
  await f.chats.handle('queuePause', { chatId: work.id, paused: true })
  await f.chats.handle('queue', { chatId: work.id, expectedRunId: activeRunId, prompt: 'Pending item' })
  f.deferreds.shift().resolve({ text: 'Finished active' })
  await new Promise((r) => setTimeout(r, 30))

  const ranQueued = await f.life.handle('schedule.run', { id: job.id })
  assert.equal(ranQueued.error, 'schedule_busy')
  assert.equal(ranQueued.enabled, true)
})

test('chats · defaults.homeScope, granted remote attachments, combined references & paused-queue/unconfirmed-steer rules', async (t) => {
  const capturedRefTargets = []
  const f = makeFixture(t, {
    life: {
      tools: () => ({ dynamicTools: [] }),
      references(target, refs) {
        capturedRefTargets.push(target.scope)
        return refs.map((r) => ({ title: 'Card ' + r.id, body: 'Body' }))
      },
      async handle() {
        return { items: [], total: 0, next: null }
      },
    },
  })

  // 1. defaults includes homeScope: 'all'
  assert.equal(f.store.prefs().homeScope, 'all')

  // 2. Non-full Home chat with scope='all' passes scope='combined' to life.references
  const home = f.chats.create({ work: false, access: 'read', scope: 'all' })
  await f.chats.dispatch({
    chatId: home.id,
    prompt: 'Use selected card',
    references: [{ id: 'card-1', version: 1 }],
  })
  assert.deepEqual(capturedRefTargets, ['combined'])

  // 3. Remote chat accepts explicitly granted local file while still rejecting ungranted Windows paths
  const host = { host: 'dev.invalid', user: 'alice', port: 22, cwd: '~/proj', identityFile: '' }
  f.store.put('settings', { hosts: [host] })
  const remoteWork = f.chats.create({ work: true, host, scope: 'none' })
  const localFile = path.join(f.root, 'diagram.png')
  fs.writeFileSync(localFile, 'PNGDATA')
  const realFile = fs.realpathSync(localFile)
  const st = fs.lstatSync(realFile, { bigint: true })
  const stamp = createHash('sha256')
    .update([st.dev, st.ino, st.birthtimeNs, st.size, st.mtimeNs, st.ctimeNs].join('/'))
    .digest('hex')
  const pathHash = createHash('sha256').update(realFile).digest('hex')
  f.store.rememberAttachment(remoteWork.id, pathHash, stamp)

  await f.chats.dispatch({
    chatId: remoteWork.id,
    prompt: 'Analyze uploaded diagram',
    attachments: [realFile],
  })
  assert.deepEqual(f.runs.at(-1).attachments, [realFile])
  assert.equal(f.runs.at(-1).remoteUpload, true)

  await assert.rejects(
    f.chats.dispatch({
      chatId: remoteWork.id,
      prompt: 'Read ungranted Windows file',
      attachments: ['C:\\Users\\alice\\ungranted.txt'],
    }),
    /远程会话不发送本机文件/,
  )

  // 4. Appending behind a paused idle queue works with allowPaused:true, and unconfirmed item blocks Steer
  const qChat = f.chats.create({ work: true })
  const { runId } = await f.chats.handle('send', { chatId: qChat.id, prompt: 'HOLD turn' })
  const q1 = await f.chats.handle('queue', { chatId: qChat.id, expectedRunId: runId, prompt: 'Queued 1' })
  f.setSteer(false)
  const steerFail = await f.chats.handle('queueSteer', { chatId: qChat.id, id: q1[0].id, runId })
  assert.equal(steerFail.steered, false)
  assert.equal(f.store.chat(qChat.id).queue[0].unconfirmed, true)

  // Re-steering an unconfirmed item must be rejected
  await assert.rejects(
    f.chats.handle('queueSteer', { chatId: qChat.id, id: q1[0].id, runId }),
    /待确认|unconfirmed/i,
  )

  // Finish held turn while queue is paused -> append behind paused queue with allowPaused:true
  f.deferreds.shift().resolve({ text: 'Held done' })
  await new Promise((r) => setTimeout(r, 30))
  const afterAppend = await f.chats.handle('queue', {
    chatId: qChat.id,
    allowPaused: true,
    prompt: 'Queued 2 behind paused',
  })
  assert.equal(afterAppend.length, 2)
  assert.equal(afterAppend[1].prompt, 'Queued 2 behind paused')
  assert.equal(f.chats.running.has(qChat.id), false)
})

test('CommandPanel.tsx · inline @ mention guards missing parts safely without crashing', () => {
  const src = fs.readFileSync(path.join(SRC_DIR, 'CommandPanel.tsx'), 'utf8')
  assert.match(src, /Array\.isArray\(item\??\.parts\)/)
  assert.match(src, /item\??\.relPath \|\| item\??\.path \|\| item\??\.name/)
  assert.match(src, /className="j-line j-option"/)
  assert.match(src, /refreshTick > 0 \? \{ refresh: true \}/)
  assert.match(src, /initial\?\.isTimer === true && !initial\?\.at/)
  assert.match(src, /!job\.frequency \|\| job\.frequency === 'once'/)
  assert.match(src, /if \(agent !== 'codex' \|\| mobile \|\| host\) return false/)

  // Verify the exact defensive fallback expression handles malformed entries (missing parts, Windows separators, path-only)
  const computeParts = (item) =>
    Array.isArray(item?.parts)
      ? item.parts
      : String(item?.relPath || item?.path || item?.name || '')
          .split(/[\\/]/)
          .filter(Boolean)
  assert.deepEqual(computeParts({ name: 'foo.ts' }), ['foo.ts'])
  assert.deepEqual(computeParts({ path: 'src\\ui\\Chat.tsx' }), ['src', 'ui', 'Chat.tsx'])
  assert.deepEqual(computeParts({ relPath: 'docs/plan.md' }), ['docs', 'plan.md'])
  assert.deepEqual(computeParts({}), [])
})

test('CSS fixes · .j-client-antigravity/.j-client-dsh have zero percentage padding & cascade/contrast rules fixed', () => {
  const baseCss = fs.readFileSync(path.join(SRC_DIR, 'base.css'), 'utf8')
  const chatParityCss = fs.readFileSync(path.join(SRC_DIR, 'ChatParity.css'), 'utf8')
  const settingsParityCss = fs.readFileSync(path.join(SRC_DIR, 'SettingsParity.css'), 'utf8')
  const teamBoardsCss = fs.readFileSync(path.join(SRC_DIR, 'TeamBoards.css'), 'utf8')

  // 1. Zero percentage padding in .j-client-dsh and .j-client-antigravity
  const dshBlock = baseCss.match(/\.j-client-dsh\s*\{[^}]*\}/)?.[0] || ''
  const agyBlock = baseCss.match(/\.j-client-antigravity\s*\{[^}]*\}/)?.[0] || ''
  assert.ok(dshBlock, '.j-client-dsh rule must exist')
  assert.ok(agyBlock, '.j-client-antigravity rule must exist')
  assert.doesNotMatch(dshBlock, /padding\s*:\s*[^;]*%/)
  assert.doesNotMatch(agyBlock, /padding\s*:\s*[^;]*%/)
  assert.match(baseCss, /\.j-client-dsh img,\s*\.j-client-antigravity img\s*\{[^}]*width:\s*76%[^}]*height:\s*76%/)

  // 2. .j-cmd button restricted to listbox/option, never clobbering .j-cmd-tab
  assert.doesNotMatch(baseCss, /\.j-cmd\s+button(?:\s*\{|:hover|\[aria-selected|\s*>\s*svg|\s+small)/)
  assert.match(baseCss, /\.j-cmd \[role='listbox'\] button,\s*\.j-cmd button\[role='option'\]/)
  assert.match(chatParityCss, /\.j-cmd button\.j-cmd-tab[\s\S]*width:\s*auto/)
  assert.match(chatParityCss, /\.j-cmd button\.j-cmd-tab\.active,\s*\.j-cmd button\.j-cmd-tab\[aria-selected='true'\]/)

  // 3. .j-status-dot scoped strictly to .j-member-chip in TeamBoards.css
  assert.doesNotMatch(teamBoardsCss, /^\.j-status-dot/m)
  assert.match(teamBoardsCss, /\.j-member-chip \.j-status-dot/)

  // 4. client-in animation uses backwards (not both)
  assert.match(chatParityCss, /animation:\s*client-in\s+0\.25s[^;]*\bbackwards\b/)
  assert.doesNotMatch(chatParityCss, /animation:\s*client-in\s+0\.25s[^;]*\bboth\b/)

  // 5. WCAG AA light-mode contrast overrides
  assert.match(settingsParityCss, /\.light\s+\.sp\s+\.sp-status-online\s*\{[^}]*#15803d/)
  assert.match(settingsParityCss, /\.light\s+\.sp\s+\.sp-status-connecting[\s\S]*#b45309/)
  assert.match(chatParityCss, /\.light\s+\.j-speed-pill\.fast\s*\{[^}]*#b45309/)
  assert.match(chatParityCss, /\.light\s+\.j-diff-add\s*\{[^}]*#15803d/)
  assert.match(chatParityCss, /\.light\s+\.j-stall-hint\s*\{[^}]*#b45309/)
  assert.match(baseCss, /\.light\s+\.j-error\s*\{[^}]*#b91c1c/)
})

test('Frontend wiring · Commands, Home, Chat & Work match Wave 4 Track C contracts', () => {
  const commandsTsx = fs.readFileSync(path.join(SRC_DIR, 'Commands.tsx'), 'utf8')
  const homeTsx = fs.readFileSync(path.join(SRC_DIR, 'Home.tsx'), 'utf8')
  const chatTsx = fs.readFileSync(path.join(SRC_DIR, 'Chat.tsx'), 'utf8')
  const workTsx = fs.readFileSync(path.join(SRC_DIR, 'Work.tsx'), 'utf8')

  // Commands.tsx
  assert.match(commandsTsx, /new Set\(base\.map\(\(x\) => x\.name\.toLowerCase\(\)\)\)/)
  assert.match(commandsTsx, /call\('commands\.skills', \{ id: c\.id, agent: c\.agent \}\)/)
  assert.match(commandsTsx, /CLICK_LAUNCH_COMMANDS = new Set\(\['timer', 'schedule', 'todo'\]\)/)

  // Home.tsx
  assert.match(homeTsx, /boot\.settings\.homeScope/)
  assert.match(homeTsx, /run\('preferences', \{ homeScope: nextScope \}\)/)
  assert.match(homeTsx, /voice-chat-created/)
  assert.match(homeTsx, /landingAccess === 'full' && \(landingAgent === 'codex' \|\| landingAgent === 'dsh'\)/)
  assert.match(homeTsx, /k === 'plan' \|\| k === 'compact'/)

  // Chat.tsx
  assert.match(chatTsx, /direction: 'older'/)
  assert.match(chatTsx, /c\.daemonSessionId \|\| c\.sessionId \|\| c\.id/)
  assert.match(chatTsx, /!c\.work &&[\s\S]*!c\.mobile &&[\s\S]*active &&[\s\S]*voiceDock\.chatId === c\.id/)
  assert.match(chatTsx, /c\.agent === 'codex' &&[\s\S]*!c\.host &&[\s\S]*!c\.mobile/)
  assert.match(chatTsx, /await persist\(\)\s+const res = await call\('chat\.queueMoveToDraft'/)
  assert.match(chatTsx, /!item\.unconfirmed/)
  assert.doesNotMatch(chatTsx, /files\.remoteUpload/)

  // Work.tsx
  assert.match(workTsx, /if \(h\?\.id\)/)
  assert.match(workTsx, /actor=\{boot\.settings\.name \|\| 'local'\}/)
})
