'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const lib = require('../desktop/command-library.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')

function makeEnv(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'wave2-c-'))
  const write = (rel, body = 'test') => {
    const target = path.join(root, rel)
    fs.mkdirSync(path.dirname(target), { recursive: true })
    fs.writeFileSync(target, body, 'utf8')
    return target
  }
  t.after(async () => {
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 })
  })
  return { root, write }
}

function makeChatFixture(t, customAgents) {
  const { root, write } = makeEnv(t)
  const store = createStore(root)
  const runs = []
  let now = Date.now()
  let steerResult = true
  const deferreds = []

  const agents = customAgents || {
    run(opts, onEvent) {
      runs.push(opts)
      if (opts.prompt === '__ACP_COMMANDS__') {
        onEvent?.({
          type: 'commands',
          commands: [
            { name: 'refactor', description: 'Refactor selection', input: { hint: 'target' } },
          ],
        })
        return Promise.resolve({ text: 'Done ACP' })
      }
      if (opts.prompt.startsWith('HOLD')) {
        return new Promise((resolve) => {
          deferreds.push({ opts, resolve, onEvent })
        })
      }
      return Promise.resolve({ text: 'Reply: ' + opts.prompt })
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

  let chats
  const life = createLife({
    root,
    sandbox: true,
    agents,
    connectors: {},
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
    connectors: {},
    life,
    emit() {},
    notify() {},
    sandbox: true,
    root,
  })

  t.after(async () => {
    life.dispose()
    store.close()
  })

  return {
    root,
    write,
    store,
    life,
    chats,
    runs,
    deferreds,
    setSteer: (v) => {
      steerResult = v
    },
    advance: (ms) => {
      now += ms
    },
    getNow: () => now,
  }
}

test('command-library · scans DSH_HOME/skills + Jarvis skills, deduplicates and tags entries', async (t) => {
  const { root, write } = makeEnv(t)
  const dshHome = path.join(root, 'custom-dsh-home')
  const userHome = path.join(root, 'user-home')

  write('Workspace/.dsh/skills/shared-skill/SKILL.md', '# workspace copy')
  write('Workspace/.jarvis/skills/jarvis-helper/SKILL.md', '# jarvis skill')
  write('custom-dsh-home/skills/shared-skill/SKILL.md', '# dsh home duplicate')
  write('custom-dsh-home/skills/dsh-only/SKILL.md', '# from DSH_HOME')
  write('custom-dsh-home/skills/missing-doc/README.md', '# ignored')
  write('custom-dsh-home/skills/.hidden/SKILL.md', '# hidden ignored')
  write('user-home/.dsh/skills/home-skill/SKILL.md', '# from home')

  const list = await lib.commands(
    { agent: 'dsh' },
    { root, sandbox: false, home: userHome, env: { DSH_HOME: dshHome } },
  )
  const names = list.map((x) => x.name)
  assert.deepEqual(names, ['dsh-only', 'home-skill', 'jarvis-helper', 'shared-skill'])

  const shared = list.find((x) => x.name === 'shared-skill')
  assert.equal(shared.source, '.dsh/skills') // Workspace wins deduplication
  assert.equal(shared.category, 'skill')
  assert.equal(shared.badge, '技能')
  assert.equal(shared.argHint, '<指令>')

  const dshOnly = list.find((x) => x.name === 'dsh-only')
  assert.equal(dshOnly.source, 'DSH_HOME/skills')
  assert.equal(dshOnly.category, 'skill')
  assert.equal(dshOnly.badge, '技能')
})

test('command-library · 3-category classification (command | jarvis | skill) and badges', () => {
  const skill = lib.classifyCommand({ name: 'lint-fix', kind: 'skill' })
  assert.equal(skill.category, 'skill')
  assert.equal(skill.badge, '技能')
  assert.equal(skill.argHint, '<指令>')

  const jarvisCmd = lib.classifyCommand({ name: 'memory' })
  assert.equal(jarvisCmd.category, 'jarvis')
  assert.equal(jarvisCmd.badge, '')

  const terminalCmd = lib.classifyCommand({ name: 'worktree' }, { agent: 'codex', work: true })
  assert.equal(terminalCmd.category, 'command')
  assert.equal(terminalCmd.badge, '终端')

  const nativeAcp = lib.classifyCommand({ name: 'swarm' }, { agent: 'antigravity', work: true })
  assert.equal(nativeAcp.category, 'command')
  assert.equal(nativeAcp.badge, '原生')

  const claudeCustom = lib.classifyCommand({ name: 'dev:build', kind: 'command', source: 'claude-command' })
  assert.equal(claudeCustom.category, 'command')
  assert.equal(claudeCustom.badge, '原生')
  assert.equal(claudeCustom.argHint, '<参数>')
})

test('command-library · recursive @ search skips node_modules/.git/.venv/dist/__pycache__ and ranks fuzzy matches', async (t) => {
  const { root, write } = makeEnv(t)
  write('Workspace/src/components/CommandPanel.tsx', 'export {}')
  write('Workspace/src/Chat.tsx', 'export {}')
  write('Workspace/src/utils/chapter_helper.txt', 'hello')
  write('Workspace/README.md', '# hi')
  write('Workspace/node_modules/pkg/Chat.tsx', 'ignored')
  write('Workspace/.git/hooks/pre-commit', 'ignored')
  write('Workspace/.venv/lib/site.py', 'ignored')
  write('Workspace/dist/bundle.js', 'ignored')
  write('Workspace/__pycache__/mod.pyc', 'ignored')
  write('Workspace/.secret/hidden.txt', 'ignored')

  const all = await lib.searchWorkspace({}, { root, sandbox: true }, '', 50)
  const rels = all.items.map((x) => x.relPath)
  assert.ok(rels.includes('src/Chat.tsx'))
  assert.ok(rels.includes('src/components/CommandPanel.tsx'))
  assert.ok(rels.includes('README.md'))
  for (const forbidden of ['node_modules', '.git', '.venv', 'dist', '__pycache__', '.secret']) {
    assert.ok(!rels.some((r) => r.includes(forbidden)), 'should skip ' + forbidden)
  }

  // Exact/prefix basename ranking
  const chatRes = await lib.searchWorkspace({}, { root, sandbox: true }, 'chat', 10)
  assert.equal(chatRes.items[0].relPath, 'src/Chat.tsx')
  assert.deepEqual(chatRes.items[0].parts, ['src', 'Chat.tsx'])

  // Subsequence fuzzy ranking ("cmp" -> CommandPanel.tsx)
  const fuzzy = await lib.searchWorkspace({}, { root, sandbox: true }, 'cmp', 10)
  assert.ok(fuzzy.items.some((x) => x.name === 'CommandPanel.tsx'))

  // Reject mobile and remote hosts
  await assert.rejects(lib.searchWorkspace({ mobile: true }, { root, sandbox: true }, 'chat'))
  await assert.rejects(lib.searchWorkspace({ host: { host: 'srv.invalid' } }, { root, sandbox: true }, 'chat'))
})

test('chats · workspaceSearch IPC works with chatId and on Home landing (no chatId)', async (t) => {
  const f = makeChatFixture(t)
  f.write('Workspace/docs/plan.md', '# plan')
  f.write('Workspace/node_modules/skip/plan.md', '# skip')

  const c = f.chats.create({ work: true })
  const r1 = await f.chats.handle('workspaceSearch', { chatId: c.id, query: 'plan' })
  assert.equal(r1.items.length, 1)
  assert.equal(r1.items[0].relPath, 'docs/plan.md')

  const r2 = await f.chats.handle('workspaceSearch', { query: 'plan' })
  assert.equal(r2.items.length, 1)
  assert.equal(r2.items[0].relPath, 'docs/plan.md')
})

test('chats · queue 24-cap, reorder, inline edit, move-to-draft, pause/resume & single-card steer', async (t) => {
  const f = makeChatFixture(t)
  const c = f.chats.create({ work: true })

  // Start a held turn so we can queue messages
  const { runId } = await f.chats.handle('send', { chatId: c.id, prompt: 'HOLD turn 1' })
  assert.equal(f.deferreds.length, 1)

  // Fill queue up to 24 items
  for (let i = 1; i <= 24; i++) {
    const q = await f.chats.handle('queue', {
      chatId: c.id,
      expectedRunId: runId,
      prompt: `Queued item ${i}`,
    })
    assert.equal(q.length, i)
  }

  // 25th item is rejected by 24-cap
  await assert.rejects(
    f.chats.handle('queue', { chatId: c.id, expectedRunId: runId, prompt: 'Overflow 25' }),
    /24/,
  )

  // Reorder: move item 3 to index 0
  const initialQueue = f.store.chat(c.id).queue
  const thirdId = initialQueue[2].id
  const reordered = await f.chats.handle('queueReorder', { chatId: c.id, id: thirdId, toIndex: 0 })
  assert.equal(reordered[0].id, thirdId)

  // Inline edit
  const edited = await f.chats.handle('queueEdit', {
    chatId: c.id,
    id: thirdId,
    prompt: 'Edited item 3',
  })
  assert.equal(edited[0].prompt, 'Edited item 3')

  // Single-card Steer (confirmed)
  f.setSteer(true)
  const steerOk = await f.chats.handle('queueSteer', { chatId: c.id, id: thirdId, runId })
  assert.equal(steerOk.steered, true)
  assert.equal(f.store.chat(c.id).queue.length, 23)
  assert.ok(!f.store.chat(c.id).queue.some((x) => x.id === thirdId))
  assert.ok(f.store.history(c.id).at(-1).progress.some((p) => p.type === 'steer' && p.userText === 'Edited item 3'))

  // Single-card Steer (unconfirmed) -> stays in queue marked unconfirmed & pauses queue
  const nextId = f.store.chat(c.id).queue[0].id
  f.setSteer(false)
  const steerFail = await f.chats.handle('queueSteer', { chatId: c.id, id: nextId, runId })
  assert.equal(steerFail.steered, false)
  assert.equal(f.store.chat(c.id).queuePaused, true)
  assert.equal(f.store.chat(c.id).queue[0].unconfirmed, true)

  // Move item back to draft
  const moveId = f.store.chat(c.id).queue[1].id
  const moved = await f.chats.handle('queueMoveToDraft', { chatId: c.id, id: moveId })
  assert.equal(moved.item.id, moveId)
  assert.equal(f.store.chat(c.id).draft, moved.item.prompt)
  assert.equal(f.store.chat(c.id).queue.length, 22)

  // Dequeue remaining except 2 items to test pause/resume draining cleanly
  for (const item of f.store.chat(c.id).queue.slice(2)) {
    await f.chats.handle('dequeue', { chatId: c.id, id: item.id })
  }
  // Clear unconfirmed flag by editing item 0
  const remaining = f.store.chat(c.id).queue
  await f.chats.handle('queueEdit', { chatId: c.id, id: remaining[0].id, prompt: 'First after resume' })
  await f.chats.handle('queueEdit', { chatId: c.id, id: remaining[1].id, prompt: 'Second after resume' })

  // Finish held turn while queuePaused is true -> should NOT auto-drain!
  f.deferreds.shift().resolve({ text: 'Turn 1 complete' })
  await new Promise((r) => setTimeout(r, 30))
  assert.equal(f.runs.length, 1)
  assert.equal(f.store.chat(c.id).queue.length, 2)

  // Resume queue -> drains both remaining items in order!
  await f.chats.handle('queuePause', { chatId: c.id, paused: false })
  await new Promise((r) => setTimeout(r, 60))
  assert.equal(f.runs.length, 3)
  assert.equal(f.runs[1].prompt, 'First after resume')
  assert.equal(f.runs[2].prompt, 'Second after resume')
  assert.equal(f.store.chat(c.id).queue.length, 0)
  assert.equal(f.store.chat(c.id).queuePaused, false)
})

test('chats · queue preserves memory references through enqueue, move-to-draft, and execution', async (t) => {
  const f = makeChatFixture(t)
  const home = f.chats.create({ work: false, access: 'full', scope: 'all' })
  const mem = await f.life.handle('memory.save', {
    title: 'Release Checklist',
    body: 'Verify Windows 1.03 parity tests before shipping.',
    category: 'knowledge',
  })

  const { runId } = await f.chats.handle('send', { chatId: home.id, prompt: 'HOLD active turn' })
  const ref = { id: mem.id, version: mem.version, title: mem.title, isPrivate: false }

  // Enqueue two items with memory references
  const q1 = await f.chats.handle('queue', {
    chatId: home.id,
    expectedRunId: runId,
    prompt: 'Draft candidate with memory',
    references: [ref],
  })
  const q2 = await f.chats.handle('queue', {
    chatId: home.id,
    expectedRunId: runId,
    prompt: 'Apply checklist now',
    references: [ref],
  })
  assert.equal(q2.length, 2)
  assert.equal(q2[0].references[0].id, mem.id)

  // Move first item back to draft and verify references are returned for restoration
  const moved = await f.chats.handle('queueMoveToDraft', { chatId: home.id, id: q1[0].id })
  assert.equal(moved.references.length, 1)
  assert.equal(moved.references[0].id, mem.id)
  assert.equal(moved.references[0].title, 'Release Checklist')

  // Complete held turn -> second queued item drains with preserved memory references!
  f.deferreds.shift().resolve({ text: 'Done 1' })
  await new Promise((r) => setTimeout(r, 50))

  assert.equal(f.runs.length, 2)
  assert.match(f.runs[1].prompt, /Release Checklist/)
  assert.match(f.runs[1].prompt, /Verify Windows 1\.03 parity tests/)
  assert.match(f.runs[1].prompt, /Apply checklist now/)
  const userMessages = f.store.history(home.id).filter((m) => m.role === 'user')
  assert.equal(userMessages.at(-1).memoryCount, 1)
})

test('chats · in-session schedule/timer creation with minutes param (Home & Work + tool)', async (t) => {
  const f = makeChatFixture(t)
  const home = f.chats.create({ work: false, access: 'full', scope: 'all' })
  const work = f.chats.create({ work: true })

  // Home schedule via chat.scheduleSave with minutes param
  const before = f.getNow()
  const homeJob = await f.chats.handle('scheduleSave', {
    chatId: home.id,
    prompt: 'Check build status',
    minutes: 15,
    frequency: 'once',
  })
  assert.equal(homeJob.chatId, home.id)
  assert.equal(homeJob.prompt, 'Check build status')
  assert.equal(homeJob.at, before + 15 * 60000)

  // Work schedule via chat.scheduleSave with minutes param -> auto-binds Work session
  const workJob = await f.chats.handle('scheduleSave', {
    chatId: work.id,
    prompt: 'Run nightly tests',
    minutes: 10,
    frequency: 'daily',
  })
  assert.equal(workJob.chatId, work.id)
  assert.deepEqual(workJob.bind, f.chats.scheduleBinding(work.id))
  assert.equal(workJob.at, before + 10 * 60000)

  // Dynamic tool schedule_create accepts minutes param directly
  const kit = f.chats.tools(home)
  const spec = kit.dynamicTools.find((d) => d.name === 'schedule_create')
  assert.ok(spec.inputSchema.properties.minutes)
  const toolJob = await kit.onTool('schedule_create', {
    prompt: 'Remind me in 5 min',
    minutes: 5,
    frequency: 'once',
  })
  assert.equal(toolJob.chatId, home.id)
  assert.equal(toolJob.at, before + 5 * 60000)

  // Reject invalid minutes
  await assert.rejects(
    f.chats.handle('scheduleSave', { chatId: home.id, prompt: 'Invalid', minutes: 0 }),
    /invalid_schedule/,
  )

  // Advance clock by 11 minutes -> Work timer executes in bound Work chat
  f.advance(11 * 60000)
  await f.life.tick()
  await new Promise((r) => setTimeout(r, 40))
  assert.ok(f.runs.some((r) => r.chatId === work.id && r.prompt.includes('Run nightly tests')))
})

test('chats · remote attachments accept POSIX remote paths & reject local Windows paths, plus ACP commands persist', async (t) => {
  const f = makeChatFixture(t)
  const host = { host: 'dev.invalid', user: 'alice', port: 22, cwd: '~/proj', identityFile: '' }
  f.store.put('settings', { hosts: [host] })
  const remoteWork = f.chats.create({ work: true, host, scope: 'none' })

  // Local Windows drive path must still be rejected on remote host
  await assert.rejects(
    f.chats.handle('send', {
      chatId: remoteWork.id,
      prompt: 'Inspect file',
      attachments: ['C:\\Users\\alice\\secret.txt'],
    }),
    /远程会话不发送本机文件/,
  )

  // Valid remote POSIX path is accepted
  await f.chats.dispatch({
    chatId: remoteWork.id,
    prompt: 'Inspect remote file',
    attachments: ['/home/alice/proj/spec.md'],
  })
  assert.deepEqual(f.runs.at(-1).attachments, ['/home/alice/proj/spec.md'])

  // Dynamic ACP provider commands event persists onto chat
  const localWork = f.chats.create({ work: true, agent: 'antigravity' })
  await f.chats.dispatch({ chatId: localWork.id, prompt: '__ACP_COMMANDS__' })
  const updated = f.store.chat(localWork.id)
  assert.equal(updated.availableCommands?.length, 1)
  assert.equal(updated.availableCommands[0].name, 'refactor')
  assert.equal(updated.availableCommands[0].argHint, 'target')
})
