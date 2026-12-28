'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { mkdtempSync, rmSync } = require('node:fs')
const { join } = require('node:path')
const { createLife } = require('../desktop/life.cjs')
const { period } = require('../desktop/life-dream.cjs')
const { categories, localDay, dayKey, nextRun, failure, retry, hash } = require('../desktop/life-store.cjs')
const day = '2026-12-27'
const now = localDay(day) + 16 * 3600000
const dayStart = localDay(day)
const event = (n, p = {}) => ({
  source: 'jarvis',
  title: 'topic ' + n,
  body: 'activity ' + n,
  id: String(n),
  at: now - 4000 + n,
  ...p,
})
const filters = { scope: 'all', frozen: true, limit: 20000 }
async function scripts(opts) {
  let text = ''
  for (const line of opts.script || []) {
    if (line.tool) await opts.onTool(line.tool, line.arguments)
    if (line.text) text += line.text
  }
  return { text }
}
// Exercise the original deferred API alongside the production batch fixture.
function stagedScripts(o) {
  return scripts({
    ...o,
    script: o.script.map((x) =>
      x.tool === 'memory_save' ? { tool: 'memory_create', arguments: x.arguments.items[0] } : x,
    ),
  })
}
function fixture(t, extra = {}) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || __dirname, 'life-fixture-'))
  let at = now
  const jobs = [],
    events = [],
    notices = [],
    calls = []
  const opts = {
    root,
    now: () => at,
    autoTick: false,
    sandbox: true,
    agents: {
      run: async (o) => {
        calls.push(o)
        return scripts(o)
      },
      cancel() {},
    },
    notify: (n) => notices.push(n),
    emit: (name, data) => events.push({ name, data }),
    dispatch: async (p) => {
      jobs.push(p)
      return { text: 'Recorded', chatId: 'result' }
    },
    ...extra,
  }
  let life = createLife(opts)
  t.after(async () => {
    life.dispose()
    // Let node process close/exit events while Windows releases the child cwd.
    await require('node:fs/promises').rm(root, {
      recursive: true,
      force: true,
      maxRetries: 10,
      retryDelay: 100,
    })
  })
  const rpc = (m, p) => life.handle(m, p)
  return {
    get life() {
      return life
    },
    jobs,
    calls,
    notices,
    events,
    opts,
    rpc,
    restart() {
      life.dispose()
      life = createLife(opts)
    },
    at(ms) {
      at = ms
    },
    list: async (kind = 'memory', p = {}) => (await rpc(kind + '.list', { ...filters, ...p })).items,
    feed: (...items) => rpc('event.ingest', { items }),
    start: (p = {}) => rpc('dream.first', { confirm: true, sources: ['jarvis'], wait: true, ...p }),
    dream: (p = {}) => rpc('dream.run', { wait: true, ...p }),
  }
}
async function until(fn) {
  for (let n = 0; n < 120; n++) {
    if (await fn()) return
    await new Promise((r) => setTimeout(r, 20))
  }
  assert.fail('condition not reached')
}

for (const [i, category] of categories.entries()) {
  test('CRUD, version conflict, reboot, search, delete in ' + category, async (t) => {
    const { rpc, list, restart } = fixture(t)
    const created = await rpc('memory.save', {
      category,
      title: '单元测试',
      body: 'ＥＮＧ test',
      fields: { key: 'project' },
    })
    assert.equal(created.version, 1)
    const read = await rpc('memory.save', { id: created.id, version: 1, state: [4, 4, 5, 6, 4][i] })
    await assert.rejects(
      rpc('memory.save', { id: created.id, version: 1, body: 'outdated' }),
      /write_conflict/,
    )
    restart()
    for (const query of ['单元', 'eng', 'PROJECT']) assert.deepEqual(await list('memory', { query }), [read])
    await rpc('memory.delete', { id: created.id })
    assert.deepEqual(await list(), [])
  })
  test(category + ' rejects invalid status', async (t) =>
    assert.rejects(
      fixture(t).rpc('memory.save', { category, title: 'test', state: [5, 5, 6, 7, 5][i] }),
      /invalid_state/,
    ),
  )
}
for (const [input, expected] of [
  ['谢洋｜华电舍友', '谢洋'],
  ['王五 | 项目组', '王五'],
  ['John James (Work)', 'John James'],
  ['Susan-Marie', 'Susan-Marie'],
  ['许志峰【组长】', '许志峰'],
]) {
  test('graph name ' + input, async (t) =>
    assert.equal((await fixture(t).rpc('memory.save', { title: input, category: 'people' })).title, expected),
  )
}
for (const memoryDomain of ['work', 'personal'])
  for (const isPrivate of [true, false])
    for (const frozen of [true, false]) {
      test('Work visibility and linked to-do ' + [memoryDomain, isPrivate, frozen], async (t) => {
        const { rpc, list, life } = fixture(t)
        const card = await rpc('memory.save', {
          title: 'task',
          category: 'tasks',
          memoryDomain,
          isPrivate,
          frozen,
        })
        await rpc('todo.save', { memoryId: card.id })
        const canWork = memoryDomain === 'work' && !isPrivate && !frozen
        for (const kind of ['memory', 'todo']) {
          assert.equal((await list(kind)).length, 1)
          assert.equal((await list(kind, { scope: 'work' })).length, +canWork)
          assert.equal((await list(kind, { scope: 'none' })).length, 0)
          assert.equal(
            (
              await life
                .tools('work', true)
                .onTool(kind + '_lookup', { frozen: kind === 'memory' ? true : undefined })
                .catch(() => life.tools('work').onTool(kind + '_lookup', {}))
            ).total,
            +canWork,
          )
        }
      })
    }
test('redact private references in Work results and refuse writes', async (t) => {
  const { rpc, life } = fixture(t)
  const secret = await rpc('memory.save', { title: 'secret', isPrivate: true })
  await rpc('memory.save', { title: 'ordinary', links: [secret.id] })
  const kit = life.tools('work', true)
  const result = await kit.onTool('memory_lookup', {})
  assert.equal(result.items.length, 1)
  assert(!JSON.stringify(result).includes(secret.id))
  assert.deepEqual(
    kit.dynamicTools.map((x) => x.name),
    ['memory_lookup', 'memory_text', 'todo_lookup'],
  )
  await assert.rejects(kit.onTool('memory_create', { title: 'bad' }))
  assert.deepEqual(life.tools('none', true).dynamicTools, [])
})
test('atomic mobile writes rollback completely on invalid task, remove unlinks references', async (t) => {
  const { life, rpc, list } = fixture(t)
  assert.throws(() =>
    life.mobileAtomic((tx) => {
      tx.memory({ title: 'partial' })
      tx.todo({ text: '' })
    }),
  )
  assert.equal((await list()).length, 0)
  assert.throws(() => life.mobileAtomic((tx) => tx.get('thread', 'private')))
  const first = life.mobileAtomic((tx) => tx.memory({ title: 'A' }))
  await rpc('memory.save', { title: 'B', links: [first.id] })
  life.mobileAtomic((tx) => tx.remove('memory', first.id))
  assert.deepEqual((await list())[0].links, [])
})
test('merge retains unique fields, redirects backlinks and inherits stricter privacy', async (t) => {
  const { rpc, list } = fixture(t)
  const add = (p) => rpc('memory.save', p)
  const a = await add({ title: 'keep', fields: { k: '1' }, body: 'A' }),
    b = await add({ title: 'drop', fields: { k: '2' }, body: 'B', isPrivate: true })
  const r = await add({ title: 'other', links: [b.id] })
  const keep = await rpc('memory.merge', { keep: a.id, drop: b.id })
  assert.equal(keep.isPrivate, true)
  assert.equal(keep.fields.k, '1\n2')
  assert.equal(keep.body, 'A\n\nB')
  assert.deepEqual((await list('memory', { id: r.id }))[0].links, [a.id])
  assert.equal((await list()).length, 2)
})
test('task sync both directions, assistant cannot prematurely complete', async (t) => {
  const { life, rpc, list } = fixture(t)
  const task = await rpc('memory.save', { title: 'send', category: 'tasks', deadline: now })
  const todo = await rpc('todo.save', { memoryId: task.id })
  assert.equal(todo.due, now)
  await rpc('todo.save', { id: todo.id, text: 'send updated', due: null })
  assert.equal((await list())[0].title, 'send updated')
  const api = life.tools('all', true)
  await api.onTool('todo_update', { id: todo.id, done: true, completionReason: 'Looks done' })
  assert.equal((await list('todo'))[0].finished, null)
  await rpc('todo.confirm', { id: todo.id, accept: false })
  await api.onTool('memory_update', { id: task.id, state: 4 })
  assert.notEqual((await list())[0].state, 4)
  await rpc('todo.confirm', { id: todo.id, accept: true })
  assert.equal((await list())[0].state, 4)
  await rpc('memory.save', { id: task.id, state: 1 })
  assert.equal((await list('todo'))[0].finished, null)
})
for (const [field, value] of [
  ['title', ''],
  ['importance', 6],
  ['category', 'foo'],
  ['state', -1],
  ['peopleGroup', 'test'],
  ['memoryDomain', 'foo'],
  ['isPrivate', 'yes'],
  ['deadline', 'bad'],
  ['links', ['missing']],
  ['fields', { x: 0 }],
]) {
  test('reject invalid memory field ' + field, async (t) =>
    assert.rejects(fixture(t).rpc('memory.save', { category: 'people', title: 'A', [field]: value })),
  )
}
for (const field of [
  { text: '' },
  { due: 'bad' },
  { priority: 0 },
  { priority: 6 },
  { isPrivate: 1 },
  { memoryDomain: 'x' },
  { memoryId: 'missing' },
]) {
  test('reject invalid todo ' + JSON.stringify(field), async (t) =>
    assert.rejects(fixture(t).rpc('todo.save', { text: 'hi', ...field })),
  )
}
for (const body of [
  'password = testing',
  '密码：123456',
  'token: testing',
  '-----BEGIN PRIVATE KEY-----',
  'api_key=sample',
  'sk-proj-aaaaaaaaaaaa',
]) {
  test('reject credentials in model writes ' + body.slice(0, 6), async (t) => {
    const { life } = fixture(t)
    await assert.rejects(
      life.tools('all', true).onTool('memory_create', { title: 'a', category: 'knowledge', body }),
      /no_secrets/,
    )
  })
}
test('MCP rejects private downgrade, frozen writes, unknown fields and duplicate creations', async (t) => {
  const { life, list, rpc } = fixture(t)
  const kit = life.tools('all', true),
    p = { title: 'one', body: 'fact', category: 'knowledge', isPrivate: true }
  const a = await kit.onTool('memory_create', p)
  assert((await kit.onTool('memory_create', { ...p, title: ' ONE' })).duplicate)
  await assert.rejects(kit.onTool('memory_update', { id: a.id, isPrivate: false }), /privacy_locked/)
  await assert.rejects(kit.onTool('memory_update', { id: a.id, extra: 'no' }), /invalid_field/)
  await rpc('memory.save', { id: a.id, frozen: true })
  await assert.rejects(kit.onTool('memory_update', { id: a.id, appendBody: 'no' }), /frozen/)
  assert.equal((await list()).length, 1)
})
for (const [frequency, start, hours, expected] of [
  ['hourly', '2026-12-27T08:20', 4.1, '2026-12-27T13:20'],
  ['daily', '2026-12-31T15:00', 0, '2027-01-01T15:00'],
  ['weekdays', '2026-12-25T12:00', 0, '2026-12-28T12:00'],
  ['weekly', '2026-12-25T12:00', 24 * 15, '2027-01-15T12:00'],
  ['monthly', '2026-01-31T11:00', 0, '2026-03-31T11:00'],
  ['once', '2026-01-31T11:00', 0, null],
]) {
  test('local clock recurrence ' + frequency, () => {
    const at = Date.parse(start)
    assert.equal(nextRun({ at, frequency }, at + hours * 3600000), expected ? Date.parse(expected) : null)
  })
}
for (const [kind, start, end] of [
  ['daily', day, '2026-12-28'],
  ['weekly', '2026-12-21', '2026-12-28'],
  ['monthly', '2026-12-01', '2027-01-01'],
]) {
  test('calendar period ' + kind, () => {
    assert.deepEqual(period(kind, day), { kind, key: start, start: localDay(start), end: localDay(end) })
  })
}
for (const key of ['bad', '2026-02-29', '2026-01-32', '2026-3-01', '2025-00-00'])
  test('reject invalid day ' + key, () => assert.throws(() => localDay(key)))
test('scheduler claims each occurrence once through tick overlap and restart', async (t) => {
  let finish
  const calls = []
  const f = fixture(t, {
    dispatch: (p) => {
      calls.push(p)
      return new Promise((r) => {
        finish = r
      })
    },
  })
  const task = await f.rpc('schedule.save', { prompt: 'Run once', at: now + 3000 })
  await f.life.tick()
  assert.equal(calls.length, 0)
  f.at(now + 5000)
  await Promise.all([f.life.tick(), f.life.tick(), f.life.tick()])
  assert.equal(calls.length, 1)
  await assert.rejects(f.rpc('schedule.delete', { id: task.id }), /schedule_busy/)
  finish({ text: 'Done', chatId: 'abc' })
  await until(async () => !!(await f.list('schedule'))[0].result)
  f.restart()
  await f.life.tick()
  assert.equal(calls.length, 1)
  assert.equal((await f.rpc('schedule.history', { id: task.id })).length, 1)
  assert.equal(f.notices[0].chatId, 'abc')
})
test('manual execution does not consume scheduled run; private tasks excluded', async (t) => {
  const { rpc, jobs, list } = fixture(t)
  await rpc('todo.save', { text: 'hidden', isPrivate: true })
  await rpc('todo.save', { text: 'included' })
  const task = await rpc('schedule.save', { prompt: 'review', at: now + 10000, todos: true, web: true })
  await rpc('schedule.run', { id: task.id })
  assert.match(jobs[0].prompt, /included/)
  assert.doesNotMatch(jobs[0].prompt, /hidden/)
  assert.equal(jobs[0].web, false)
  assert((await list('schedule'))[0].enabled)
})
test('interrupted job recovered paused without duplicate side effects', async (t) => {
  const f = fixture(t, { dispatch: async () => new Promise(() => {}) })
  await f.rpc('schedule.save', { prompt: 'a', at: now + 1000 })
  f.at(now + 2000)
  await f.life.tick()
  f.restart()
  const [job] = await f.list('schedule')
  assert.equal(job.error, 'interrupted')
  assert(!job.running && !job.enabled)
})
for (const p of [
  { at: now },
  { at: now - 60000 },
  { frequency: 'minutely' },
  { enabled: 'yes' },
  { prompt: '' },
  { at: 'none' },
]) {
  test('reject invalid schedule ' + JSON.stringify(p), async (t) =>
    assert.rejects(fixture(t).rpc('schedule.save', { prompt: 'run', at: now + 1, ...p })),
  )
}

test('first run requires explicit consent and connected sources; no background model call initially', async (t) => {
  const f = fixture(t)
  await f.feed(event(1))
  await f.life.tick()
  assert.equal(f.calls.length, 0)
  await assert.rejects(f.dream(), /authorization_required/)
  await assert.rejects(f.start({ confirm: false }), /authorization_required/)
  await assert.rejects(f.start({ sources: [] }), /authorization_required/)
})
test('two phase first run reads private evidence and commits the final receipt after audit; no replay after reboot', async (t) => {
  const f = fixture(t)
  await f.feed(event(1, { isPrivate: true }), event(2), event(3, { source: 'notion' }))
  const job = await f.start()
  assert.equal(job.stage, 'initial')
  assert.equal(job.trace.length, 2)
  assert.equal(job.count, 2)
  assert.equal(job.created.length, 1)
  assert.equal((await f.list())[0].isPrivate, true)
  assert.equal((await f.rpc('dream.moments')).length, 2)
  const [n] = await f.rpc('dream.messages')
  assert(!n.read)
  await f.rpc('dream.read', { id: n.id })
  assert.equal((await f.rpc('dream.state')).unread, 0)
  f.restart()
  await f.dream()
  assert.equal(f.calls.length, 2)
  await assert.rejects(f.start(), /initialized/)
})
test('Dreaming stages batches, distinct dedup keys and multiple edits, rejects ungrounded evidence', async (t) => {
  const f = fixture(t, {
    sandbox: false,
    agents: {
      run: async ({ onTool, prompt }) => {
        await assert.rejects(onTool('dream_complete', { summary: 'early' }), /inspect_memories/)
        await onTool('memory_lookup', {})
        await onTool('todo_lookup', {})
        const first = (await onTool('timeline_search', { limit: 1 })).items[0]
        const args = { title: 'title', body: 'value', category: 'knowledge', evidence: [first.id] }
        if (!prompt.includes('Recheck')) {
          await assert.rejects(onTool('memory_create', { ...args, evidence: ['fake'] }), /evidence_required/)
          const reply = await onTool('dream_batch', {
            edits: [
              { tool: 'memory_create', arguments: args },
              { tool: 'memory_create', arguments: { ...args, title: ' TITLE ' } },
              { tool: 'todo_create', arguments: { text: 'call', evidence: [first.id] } },
              { tool: 'todo_create', arguments: {} },
            ],
          })
          assert.equal(reply.total, 3)
          assert.equal(reply.results[3].error, 'required_field_text')
        } else {
          assert.equal((await f.list()).length, 0)
          assert.equal((await onTool('dream_batch')).total, 3)
        }
        await onTool('dream_complete', { summary: 'checked' })
        await assert.rejects(onTool('memory_lookup'), /session_closed/)
      },
    },
  })
  await f.feed(event(1))
  const result = await f.start()
  assert.equal(result.created.length, 2)
  assert.equal(result.skipped.length, 1)
  assert.equal((await f.list()).length, 1)
  assert.equal((await f.list('todo')).length, 1)
})
test('resume audit after quota failure and restart, one durable commit, error clears', async (t) => {
  let calls = 0
  const f = fixture(t, {
    agents: {
      run: (o) => {
        if (++calls === 2) throw Error('usage limit reached')
        return scripts(o)
      },
    },
  })
  await f.feed(event(1))
  await assert.rejects(f.start(), /quota_exhausted/)
  assert.equal((await f.list()).length, 1)
  f.restart()
  const state = await f.rpc('dream.state')
  assert.equal(state.resume.phase, 'audit')
  assert(state.retry.next > now)
  await f.life.tick()
  assert.equal(calls, 2)
  f.at(state.retry.next + 1)
  await f.life.tick()
  await until(async () => !(await f.rpc('dream.state')).running)
  assert.equal(calls, 3)
  assert.equal((await f.list()).length, 1)
  assert.equal((await f.rpc('dream.state')).retry, null)
})
test('missing final receipt retries three times then waits for manual resume', async (t) => {
  const f = fixture(t, { agents: { run: async () => ({ text: 'done' }) } })
  await f.feed(event(1))
  for (const action of [f.start, f.dream, f.dream]) await assert.rejects(action(), /missing_receipt/)
  const state = await f.rpc('dream.state')
  assert.equal(state.retry.count, 3)
  assert.equal(state.retry.next, null)
  assert.equal((await f.list()).length, 0)
  await f.rpc('dream.clearPending')
  assert.equal((await f.rpc('dream.state')).resume, null)
  assert.equal((await f.rpc('event.list')).total, 1)
})
test('pause cancels in-flight processing without publishing partial memory', async (t) => {
  let finish,
    cancelled = 0
  const f = fixture(t, { agents: { run: () => new Promise((r) => (finish = r)), cancel: () => cancelled++ } })
  await f.feed(event(1))
  await f.start({ wait: false })
  await until(() => finish)
  await assert.rejects(f.dream(), /dream_busy/)
  await f.rpc('dream.pause', { paused: true })
  assert.equal(cancelled, 1)
  finish({})
  await until(async () => !(await f.rpc('dream.state')).running)
  assert.equal((await f.list()).length, 0)
  await assert.rejects(f.dream(), /paused/)
  await f.rpc('dream.pause', { paused: false })
  assert.equal((await f.rpc('dream.state')).paused, false)
})
test('late evidence revises a prior daily review and does not duplicate unchanged records', async (t) => {
  const f = fixture(t)
  await f.feed(event(1))
  await f.start()
  await f.dream({ report: true, kind: 'daily', day })
  await f.feed(event(2, { at: now - 200000 }))
  f.at(now + 2000)
  assert.equal((await f.dream()).stage, 'late')
  await f.life.tick()
  await until(async () => !(await f.rpc('dream.state')).running)
  const reports = await f.rpc('review.history')
  assert.equal(reports[0].version, 2)
  assert.equal(reports.length, 1)
})
test('Sunday without activity can generate weekly report from earlier records after 22:00', async (t) => {
  const f = fixture(t)
  f.at(dayStart + 22 * 3600000)
  await f.feed(event(1, { at: localDay(day, -4) }))
  await f.start()
  await f.life.tick()
  await until(async () => !(await f.rpc('dream.state')).running)
  const reports = await f.rpc('review.history')
  assert.equal(reports.length, 1)
  assert.equal(reports[0].kind, 'weekly')
  await f.life.tick()
  await until(async () => !(await f.rpc('dream.state')).running)
  assert.equal((await f.rpc('review.history')).length, 1)
})
test('review respects local day boundaries and counts bidirectional activity for chat sources', async (t) => {
  const { feed, rpc } = fixture(t)
  await rpc('dream.config', { reviewSources: ['jarvis', 'wechat', 'gmail'] })
  await feed(
    event(1, { at: dayStart }),
    event(2, { source: 'wechat', mine: false }),
    event(3, { source: 'wechat', mine: true }),
    event(4, { source: 'gmail', mine: false }),
    event(5, { at: localDay(day, 1) }),
    event(6, { at: dayStart - 1 }),
  )
  await rpc('review.note', { day, body: 'notes' })
  const r = await rpc('review.get', { day })
  assert.equal(r.total, 4)
  assert.equal(r.hours[0], 1)
  assert.equal(r.sourceHours.jarvis[0], 1)
  assert.equal(r.sourceHours.wechat[15], 2)
  assert.equal(r.sourceHours.gmail[15], 1)
  assert.deepEqual(Object.keys(r.sourceHours).sort(), ['gmail', 'jarvis', 'wechat'])
  for (const [source, bins] of Object.entries(r.sourceHours)) {
    assert.equal(bins.length, 24)
    assert.equal(
      bins.reduce((sum, n) => sum + n, 0),
      r.bySource[source],
    )
  }
  for (let h = 0; h < 24; h++)
    assert.equal(
      Object.values(r.sourceHours).reduce((sum, bins) => sum + bins[h], 0),
      r.hours[h],
    )
  assert.equal(r.note, 'notes')
  await rpc('dream.config', { reviewSources: [] })
  const cleared = await rpc('review.get', { day })
  assert.equal(cleared.total, 0)
  assert.deepEqual(Object.keys(cleared.sourceHours), [])
})
test('timelines support text offset, identical event IDs in two sources and stable pagination', async (t) => {
  const { feed, rpc } = fixture(t)
  const p = event(1, { body: 'a'.repeat(1500) + 'end' })
  await feed(p, { ...p, source: 'other' })
  assert.equal((await feed(p)).changed, 0)
  const rows = await rpc('event.list', { limit: 1, textOffset: 1500 })
  assert.equal(rows.next, 1)
  assert.equal(rows.items[0].body, 'end')
  assert.notEqual(rows.items[0].id, (await rpc('event.list', { offset: 1 })).items[0].id)
})
test('hook-filtered Jarvis events are paginated and synchronized, removed records disappear', async (t) => {
  let rows = [event(1), event(2), event(3)]
  const f = fixture(t, {
    connectors: {
      handle: async (m, p) =>
        m === 'list'
          ? {
              providers: [{ id: 'jarvis', name: 'Jarvis' }],
              accounts: [{ id: 'j', source: 'jarvis', count: rows.length, enabled: true, lastSync: now }],
            }
          : { total: rows.length, records: rows.slice(p.offset, p.offset + 1) },
    },
  })
  assert.equal((await f.start()).count, 3)
  rows = rows.slice(1)
  await f.dream()
  assert.equal((await f.rpc('event.list')).total, 2)
})
test('failed short snapshot preserves previous verified timeline and allows retry', async (t) => {
  let bad = false
  const f = fixture(t, {
    connectors: {
      handle: async (m, p) =>
        m === 'list'
          ? { accounts: [{ id: '1', source: 'jarvis', count: 2, enabled: true }] }
          : { total: 2, records: bad ? [] : [event(1), event(2)] },
    },
  })
  await f.start()
  bad = true
  await assert.rejects(f.dream(), /source_unavailable/)
  assert.equal((await f.rpc('event.list')).total, 2)
  bad = false
  await f.dream()
  assert.equal((await f.rpc('dream.state')).retry, null)
})
test('large first index and memory count stay out of the model prompt', async (t) => {
  const f = fixture(t)
  for (let n = 0; n < 110000; n += 2000)
    await f.feed(...Array.from({ length: 2000 }, (_, i) => event(n + i, { at: now - 200000 + n + i })))
  f.life.mobileAtomic((tx) => {
    for (let i = 0; i < 800; i++) tx.memory({ title: 'memory ' + i, body: '旧'.repeat(2500) })
  })
  const job = await f.start()
  assert.equal(job.count, 110000)
  for (const o of f.calls) assert(Buffer.byteLength(o.prompt) < 10000)
  assert.equal((await f.list()).length, 801)
  assert.equal((await f.dream()).total, 0)
})
for (const [message, code] of [
  ['quota', 'quota_exhausted'],
  ['429', 'provider_busy'],
  ['401', 'authorization'],
  ['ECONNREFUSED', 'provider_offline'],
  ['ENOENT', 'cli_unavailable'],
  ['missing_receipt', 'missing_receipt'],
  ['cancelled', 'cancelled'],
]) {
  test('diagnostic classification and privacy ' + message, () => {
    assert.equal(failure(Error(message + ' private')), code)
    const r = retry(code, null, now)
    assert.equal(r.count, 1)
    assert(r.next > now)
    assert(!JSON.stringify(r).includes('private'))
  })
}
test('Codex sandbox subprocess executes the same dynamic tools interface end to end', async (t) => {
  const { createAgents } = require('../desktop/agents.cjs')
  const f = fixture(t)
  const api = createAgents({ root: f.opts.root, sandbox: true })
  t.after(() => api.dispose())
  f.opts.agents = api
  f.restart()
  await f.feed(event(1))
  const result = await f.start()
  assert.equal(result.created.length, 1)
  assert.equal(result.trace[0].calls.length, 5)
  const request = await f.rpc('chat.send', { text: 'hi', page: 'memory', readOnly: true })
  await until(async () => !(await f.rpc('chat.list', { page: 'memory' }))[0].running)
  const [thread] = await f.rpc('chat.list', { page: 'memory' })
  assert.equal(thread.id, request.id)
  assert.equal(thread.entries.length, 2)
})
test('mobile combined search includes only non-private unfrozen work and personal cards', async (t) => {
  const { life, rpc } = fixture(t)
  for (const [i, p] of [
    { memoryDomain: 'work' },
    { memoryDomain: 'personal' },
    { isPrivate: true },
    { frozen: true },
  ].entries())
    await rpc('memory.save', { title: 'card ' + i, ...p })
  const api = life.tools('combined', true)
  assert.equal((await api.onTool('memory_lookup', { frozen: true })).items.length, 2)
  await assert.rejects(api.onTool('memory_create', { title: 'test' }))
})
test('changing hook while the model works invalidates all staged writes and removes inaccessible evidence', async (t) => {
  let policy = 'old'
  const connectors = {
    visibility: () => policy,
    handle: async (m) =>
      m === 'list'
        ? { accounts: [{ id: 'j', source: 'jarvis', enabled: true, lastSync: now, count: 1 }] }
        : { total: 1, records: [event(1)] },
  }
  const f = fixture(t, {
    connectors,
    agents: {
      run: async (o) => {
        const result = await stagedScripts(o)
        policy = 'new'
        return result
      },
    },
  })
  await assert.rejects(f.start(), /unverified_source/)
  assert.equal((await f.rpc('event.list')).total, 0)
  assert.equal((await f.list()).length, 0)
  assert.equal((await f.rpc('dream.state')).resume, null)
})
test('hook refresh replacing older payload cannot resurrect previously filtered text', async (t) => {
  let row = event(1, { body: 'before' }),
    sync = now
  const f = fixture(t, {
    connectors: {
      visibility: () => String(sync),
      handle: async (m) =>
        m === 'list'
          ? { accounts: [{ id: 'j', source: 'jarvis', enabled: true, lastSync: sync, count: 1 }] }
          : { total: 1, records: [row] },
    },
  })
  await f.start()
  row = event(1, { body: 'after', at: now - 20000 })
  sync++
  await f.dream()
  assert.deepEqual(
    (await f.rpc('event.list')).items.map((v) => v.body),
    ['after'],
  )
})
test('long offline wake keeps older context searchable without forcing a paid full replay', async (t) => {
  const f = fixture(t)
  await f.feed(event(1))
  await f.start()
  const later = localDay(day, 8) + 13 * 3600000
  f.at(later)
  await f.feed(event(4, { at: now + 4000 }), event(5, { at: later - 2000 }))
  const job = await f.dream()
  assert.equal(job.count, 1)
  assert.equal(job.retained, 1)
  assert.equal((await f.rpc('event.list')).total, 3)
  assert.equal((await f.dream()).total, 0)
})
test('bulk backfill yields to foreground, waits for idle, then finishes without rolling the cursor back', async (t) => {
  let idle = 0
  const f = fixture(t, { idleSeconds: () => idle })
  await f.feed(event(1))
  await f.start()
  f.at(now + 4000)
  await f.feed(
    ...Array.from({ length: 102 }, (_, i) => event(i + 100, { at: localDay(day, -4) + i })),
    event(999, { at: now + 2000 }),
  )
  const job = await f.dream()
  assert.equal(job.count, 1)
  const before = await f.rpc('dream.state')
  assert.equal(before.backlog[0].count, 102)
  await f.life.tick()
  assert.equal(f.calls.length, 3)
  idle = 600
  await f.life.tick()
  await until(async () => !(await f.rpc('dream.state')).running)
  const after = await f.rpc('dream.state')
  assert.equal(after.backlog.length, 0)
  assert.equal(after.cursor, before.cursor)
  assert.equal(f.calls.length, 4)
})
test('deferred schedule guards quiet period, upcoming increment, recent background load and starvation', () => {
  const { backgroundCandidate } = require('../desktop/life-queue.cjs')
  const backlog = [{ key: day, arrived: now - 30 * 60000 }]
  const initial = { backlog, next: now + 7200000, interval: 120 }
  assert(backgroundCandidate(initial, now, 300))
  assert(!backgroundCandidate(initial, now, 200))
  assert(!backgroundCandidate({ ...initial, next: now + 60000 }, now, 300))
  assert(!backgroundCandidate({ ...initial, backgroundRuns: [now - 600000] }, now, 600))
  assert(
    !backgroundCandidate(
      { ...initial, backgroundRuns: [4, 8, 10, 12].map((n) => now - n * 3600000) },
      now,
      600,
    ),
  )
  assert(!backgroundCandidate({ ...initial, reportHour: 16 }, now, 600))
  assert(backgroundCandidate({ ...initial, backlog: [{ key: day, arrived: now - 90000000 }] }, now, 0))
})
test('isolated connector service, Codex subprocess and review snapshot interoperate', async (t) => {
  const { createAgents } = require('../desktop/agents.cjs')
  const { createConnectors } = require('../desktop/connectors.cjs')
  const f = fixture(t)
  const opts = {
    root: f.opts.root,
    sandbox: true,
    service: join(__dirname, '../service'),
    getSecret: () => null,
    setSecret: () => {},
  }
  const api = createAgents(opts),
    connectors = createConnectors({ ...opts, agents: api })
  try {
    const { id } = await connectors.handle('connect', { source: 'codex', label: 'QA Codex' })
    f.opts.agents = api
    f.opts.connectors = connectors
    f.restart()
    await connectors.handle('activity', {
      id: 'message',
      title: 'Sample',
      body: 'Approved activity',
      updated: Date.now(),
      mine: true,
    })
    f.at(Date.now() + 1000)
    const catalog = await f.rpc('dream.sources')
    assert.equal(catalog.find((x) => x.id === 'codex').count, 3)
    const result = await f.start({ sources: ['codex', 'jarvis'] })
    assert.equal(result.count, 4)
    assert.equal(result.trace[1].rejected, 0)
    const events = await f.rpc('event.list')
    const review = await f.rpc('review.get', { day: dayKey(events.items[0].at) })
    assert(review.bySource.codex >= 1)
    await connectors.handle('disconnect', { id })
    assert.equal((await f.rpc('event.list')).total, 1)
  } finally {
    connectors.dispose()
    api.dispose()
  }
})
test('weekdays roll Saturday forward to Monday, minutes and explicit time are mutually exclusive', async (t) => {
  const { rpc } = fixture(t)
  const result = await rpc('schedule.save', { prompt: 'Monday standup', minutes: 15, frequency: 'weekdays' })
  assert.equal(dayKey(result.at), '2026-12-28')
  assert.equal(new Date(result.at).getMinutes(), 15)
  for (const p of [{ minutes: 0 }, { minutes: 1.2 }, { minutes: 525601 }, { minutes: 10, at: now + 120000 }])
    await assert.rejects(rpc('schedule.save', { prompt: 'invalid', ...p }), /invalid_schedule/)
})
test('to-do assistant can propose only a draft, user review is required exactly once', async (t) => {
  const f = fixture(t, {
    agents: {
      run: async ({ onTool }) => {
        const proposed = await onTool('schedule_propose', {
          prompt: 'Review calendar',
          minutes: 1,
          frequency: 'daily',
        })
        assert.equal(proposed.saved, false)
        return { text: 'Please review.' }
      },
    },
  })
  await f.rpc('chat.send', { page: 'todos', text: 'remind me' })
  await until(async () => !(await f.rpc('chat.list', { page: 'todos' }))[0].running)
  const [thread] = await f.rpc('chat.list', { page: 'todos' })
  assert.equal((await f.list('schedule')).length, 0)
  assert.equal(thread.proposal.prompt, 'Review calendar')
  const save = { id: thread.id, updated: thread.updated, save: thread.proposal }
  await f.rpc('chat.resolve', save)
  await assert.rejects(f.rpc('chat.resolve', save))
  assert.equal((await f.list('schedule')).length, 1)
})
test('chat deletion removes only matching filtered records and leaves already-confirmed memories', async (t) => {
  const f = fixture(t)
  await f.feed(event(1, { id: hash('jarvis\0one') }), event(2, { id: hash('jarvis\0two') }))
  await f.start()
  assert.equal(f.life.forgetActivity(['one']), 1)
  const records = await f.rpc('event.list')
  assert.deepEqual(
    records.items.map((e) => e.title),
    ['topic 2'],
  )
  assert.equal((await f.list()).length, 1)
  assert.equal(f.life.forgetActivity(['one']), 0)
})
test('chat deletion invalidates a paused first draft before audit', async (t) => {
  let n = 0
  const f = fixture(t, {
    agents: {
      run: (o) => {
        if (++n === 2) throw Error('quota')
        return stagedScripts(o)
      },
    },
  })
  await f.feed(event(1, { id: hash('jarvis\0one') }))
  await assert.rejects(f.start())
  assert((await f.rpc('dream.state')).resume)
  f.life.forgetActivity(['one'])
  assert.equal((await f.rpc('dream.state')).resume, null)
  assert.equal((await f.list()).length, 0)
})
test('large-history planning can discover authors and old clusters but cannot cite summaries as direct evidence', async (t) => {
  const f = fixture(t, {
    agents: {
      run: async (o) => {
        const byName = await o.onTool('timeline_overview', { group: 'actor' })
        assert.equal(byName.total, 2)
        assert.equal(byName.items[0].label, 'Alice')
        assert.equal(byName.items[0].outbound, 1)
        const monthly = await o.onTool('timeline_overview', { group: 'month', limit: 1 })
        assert.equal(monthly.next, 1)
        await assert.rejects(
          o.onTool('memory_create', { title: 'summary', category: 'life', body: 'a', evidence: ['Alice'] }),
          /evidence_required/,
        )
        const hits = await o.onTool('timeline_search', { actor: 'Alice' })
        assert.equal(hits.items.length, 2)
        assert.equal(hits.items[0].recent, false)
        assert.equal(hits.items[1].recent, true)
        assert.notEqual(hits.items[1].account, 'account-A')
        return scripts(o)
      },
    },
  })
  await f.feed(
    event(1, { actor: 'Alice', account: 'account-A', at: localDay(day, -45) }),
    event(2, { actor: 'Alice', mine: true, account: 'account-A' }),
    event(3, { actor: 'Bob' }),
  )
  const job = await f.start()
  assert.equal(job.count, 3)
})
test('concurrent chat deletion prevents a staged connector refresh from restoring deleted events', async (t) => {
  let finish
  const f = fixture(t, {
    connectors: {
      handle: async (m) =>
        m === 'list'
          ? { accounts: [{ id: 'j', source: 'jarvis', enabled: true }] }
          : new Promise((resolve) => {
              finish = resolve
            }),
    },
  })
  const pending = f.rpc('review.get', { day, refresh: true })
  await until(() => finish)
  f.life.forgetActivity(['one'])
  finish({ total: 1, records: [event(1, { id: hash('jarvis\0one') })] })
  assert.equal((await pending).warning, 'source_unavailable')
  assert.equal((await f.rpc('event.list')).total, 0)
})
test('successful commit has one hook signal, empty scans never increment it', async (t) => {
  const f = fixture(t)
  await f.feed(event(1))
  const job = await f.start()
  await f.dream()
  const commits = f.events.filter((e) => e.name === 'life.change' && e.data.kind === 'dream.commit')
  assert.deepEqual(
    commits.map((e) => e.data.id),
    [job.id],
  )
})
test('MCP memory_text preserves Unicode and cannot cross visibility boundaries', async (t) => {
  const f = fixture(t)
  const body = '问答🗒'.repeat(4800)
  const card = await f.rpc('memory.save', { title: 'long', body, fields: { note: 'extra' } })
  const kit = f.life.tools('work')
  let result = '',
    offset = 0
  do {
    const page = await kit.onTool('memory_text', { id: card.id, offset })
    result += page.text
    offset = page.next
  } while (offset != null)
  assert.equal(result, body)
  assert.equal((await kit.onTool('memory_text', { id: card.id, field: 'note' })).text, 'extra')
  await f.rpc('memory.save', { id: card.id, isPrivate: true })
  await assert.rejects(kit.onTool('memory_text', { id: card.id }), /memory_missing/)
})
test('diagnostic log keeps rejection reasons without raw messages, prompt or proposed values', async (t) => {
  const f = fixture(t, {
    agents: {
      run: async (o) => {
        await assert.rejects(o.onTool('memory_create', { title: 'must-not-leak' }))
        throw Error('provider leaked information here')
      },
    },
  })
  await f.feed(event(1))
  await assert.rejects(f.start())
  const [r] = await f.rpc('dream.attempts')
  assert.equal(r.stage, 'initial')
  assert.equal(r.rejected, 1)
  assert.equal(r.issues.required_field_body, 1)
  assert(!JSON.stringify(r).includes('leak'))
})
test('person activity uses matched authors, current scope and 30 local calendar days', async (t) => {
  const f = fixture(t)
  const card = await f.rpc('memory.save', { category: 'people', title: 'QA Lin' })
  await f.feed(
    event(1, { actor: 'QA Lin' }),
    event(2, { actor: 'QA Lin', source: 'notion' }),
    event(3, { actor: 'QA Lin', at: localDay(day, -30) }),
    event(4, { actor: 'Other' }),
  )
  await f.start()
  const data = await f.rpc('memory.contacts', { id: card.id })
  assert.equal(data.days.length, 30)
  assert.equal(data.total, 1)
  assert.equal(data.days.at(-1).n, 1)
})
test('first setup with no events waits for the configured interval, then continues when records arrive', async (t) => {
  const f = fixture(t)
  await assert.rejects(f.start(), /no_events/)
  const state = await f.rpc('dream.state')
  assert.equal(state.retry.next, now + state.interval * 60000)
  assert.equal(f.calls.length, 0)
  await f.feed(event(1))
  f.at(state.retry.next + 1)
  await f.life.tick()
  await until(async () => !(await f.rpc('dream.state')).running)
  assert.equal((await f.rpc('dream.state')).retry, null)
  assert.equal((await f.list()).length, 1)
})
test('outage alerts are rate-limited and do not include raw provider messages', async (t) => {
  const f = fixture(t, {
    agents: {
      run: async () => {
        throw Error('quota limit secret')
      },
    },
  })
  await f.feed(event(1))
  await assert.rejects(f.start())
  for (let i = 0; i < 4; i++) await assert.rejects(f.dream())
  assert.equal(f.notices.length, 1)
  assert.equal(f.notices[0].page, 'dream')
  assert(!f.notices[0].body.includes('secret'))
  assert((await f.rpc('dream.state')).retry.next > now)
})
for (const action of ['merge', 'separate', 'uncertain']) {
  test('first audit decision ' + action + ' after preview and explicit vote', async (t) => {
    let f
    f = fixture(t, {
      agents: {
        run: async ({ onTool, dynamicTools }) => {
          const audit = dynamicTools.some((t) => t.name === 'memory_decide')
          await onTool('memory_lookup')
          await onTool('todo_lookup')
          const rows = (await onTool('timeline_search')).items
          if (!audit) {
            for (const r of rows)
              await onTool('memory_create', {
                title: 'same name',
                category: 'people',
                body: r.body,
                evidence: [r.id],
              })
          } else {
            const { items, total } = await onTool('memory_review')
            assert.equal(total, 1)
            const [{ key, left, right }] = items
            assert.equal(left.title, right.title)
            const d = { key, action, reason: 'checked both rows', body: 'first and second' }
            assert.equal((await onTool('memory_decide', { decisions: [d] })).saved, 1)
            await onTool('memory_decide', { decisions: [d] })
            assert.equal((await onTool('memory_review')).items[0].decision, action)
            assert.equal((await f.list()).length, 0)
          }
          await onTool('dream_complete', { summary: 'complete' })
        },
      },
    })
    await f.feed(event(1), event(2))
    const job = await f.start()
    const cards = await f.list()
    assert.equal(cards.length, action === 'merge' ? 1 : 2)
    assert.equal(job.trace.at(-1).decisions[action], 1)
    if (action === 'merge') {
      assert.equal(cards[0].body, 'first and second')
      assert.equal(cards[0].evidence.length, 2)
    }
  })
}
test('manual and pinned cards cannot receive automatic duplicate merges', async (t) => {
  const f = fixture(t, {
    agents: {
      run: async (o) => {
        if (o.dynamicTools.some((t) => t.name === 'memory_decide')) {
          const { items } = await o.onTool('memory_review')
          assert.equal(items.length, 1)
          assert(items[0].left.protected)
          await assert.rejects(
            o.onTool('memory_decide', {
              decisions: [{ key: items[0].key, action: 'merge', reason: 'title', body: 'forbidden' }],
            }),
            /manual_record/,
          )
          await assert.rejects(
            o.onTool('memory_decide', {
              decisions: [{ key: 'unknown', action: 'separate', reason: 'unknown' }],
            }),
            /review_pair_first/,
          )
        }
        return stagedScripts(o)
      },
    },
  })
  await f.rpc('memory.save', {
    title: 'Sandbox · topic 1',
    body: 'reference',
    category: 'knowledge',
    pinned: true,
  })
  await f.feed(event(1))
  await f.start()
  assert.equal((await f.list()).length, 2)
})
test('removing a pending card removes prior merge votes and never mutates a separate card', async (t) => {
  const f = fixture(t, {
    agents: {
      run: async (o) => {
        if (!o.dynamicTools.some((t) => t.name === 'memory_decide')) {
          const first = (await o.onTool('timeline_search')).items[0]
          await o.onTool('memory_create', {
            title: 'Sandbox · topic 1',
            body: 'draft',
            category: 'knowledge',
            evidence: [first.id],
          })
        } else {
          const [{ key, right }] = (await o.onTool('memory_review')).items
          await o.onTool('memory_decide', {
            decisions: [{ key, action: 'merge', reason: 'same record', body: 'joined' }],
          })
          await o.onTool('dream_batch', { discard: [right.id.slice(6)] })
          assert.equal((await o.onTool('memory_review')).total, 0)
        }
        return stagedScripts(o)
      },
    },
  })
  await f.feed(event(1))
  await f.start()
  const cards = await f.list()
  assert.equal(cards.length, 1)
  assert.equal(cards[0].body, 'draft')
})
test('active task reminders omit private tasks, deduplicate deadlines and read current names', async (t) => {
  const f = fixture(t)
  await f.feed(event(1))
  await f.start()
  const task = await f.rpc('todo.save', { text: 'Open', priority: 5, due: now + 3600000 })
  await f.rpc('todo.save', { text: 'Private', priority: 5, isPrivate: true, due: now + 3600000 })
  await f.life.tick()
  f.at(now + 60001)
  await f.life.tick()
  const alerts = async () => (await f.rpc('dream.messages')).filter((row) => row.type === 'attention')
  assert.equal((await alerts()).length, 1)
  assert.equal((await alerts())[0].text, '• Open')
  await f.rpc('todo.save', { id: task.id, text: 'Renamed' })
  assert.equal((await alerts())[0].text, '• Renamed')
  await f.rpc('todo.save', { id: task.id, finished: now })
  assert.equal((await alerts()).length, 0)
})
test('non-urgent daytime notifications deliver across idle, wait while locked, and respect half-hour spacing', async (t) => {
  let locked = true
  const f = fixture(t, { idleSeconds: () => 600, isLocked: () => locked })
  await f.feed(event(1))
  await f.start()
  assert.equal(f.notices.length, 0)
  locked = false
  await f.life.tick()
  assert.equal(f.notices.length, 1)
  await f.rpc('todo.save', { text: 'Follow up', due: now + 7200000 })
  f.at(now + 10 * 60000)
  await f.life.tick()
  assert.equal(f.notices.length, 1)
  f.at(now + 30 * 60000)
  await f.life.tick()
  assert.equal(f.notices.length, 2)
  await f.life.tick()
  assert.equal(f.notices.length, 2)
  assert(!JSON.stringify(f.notices).includes('Follow up'))
})

test('memory_save returns per-row outcomes and publishes valid rows atomically before the audit', async (t) => {
  let f
  f = fixture(t, {
    agents: {
      run: async (o) => {
        if (!o.dynamicTools.some((t) => t.name === 'memory_decide')) {
          const events = await o.onTool('timeline_search', {})
          const item = {
            title: 'First',
            category: 'knowledge',
            body: 'lasting fact',
            evidence: [events.items[0].id],
          }
          const result = await o.onTool('memory_save', {
            items: [
              item,
              { ...item, title: '' },
              { ...item, title: 'bad state', state: -1 },
              { ...item, title: 'Other', evidence: ['unseen'] },
              item,
              { ...item, title: 'first', evidence: [events.items[1].id] },
            ],
            next: 'Other topics?',
          })
          assert.deepEqual(
            result.results.map((r) => r.status),
            ['saved', 'fix', 'fix', 'fix', 'already_saved', 'title_exists'],
          )
          const [saved] = await f.list()
          assert.equal(saved.id, result.results[0].id)
          assert.equal(saved.isPrivate, true)
          assert.equal(saved.occurred, events.items[0].at)
          assert.equal((await f.rpc('dream.state')).resume.checkpoint.saved, 1)
          assert.equal((await o.onTool('memory_review', { view: 'batches' })).total, 1)
        }
        return scripts({ ...o, script: o.script.filter((s) => s.tool !== 'memory_save') })
      },
    },
  })
  await f.feed(event(1, { isPrivate: true }), event(2))
  const job = await f.start()
  assert.equal(job.created.length, 1)
  assert.equal(job.exploration.batches, 1)
  assert.equal(job.exploration.saved, 1)
  assert.equal(f.events.filter((e) => e.data?.kind === 'dream.batch').length, 1)
})
test('checkpoint, read IDs and saved receipts survive a restart during exploration', async (t) => {
  let first = true,
    item,
    f
  f = fixture(t, {
    agents: {
      run: async (o) => {
        if (first) {
          first = false
          const row = (await o.onTool('timeline_search', {})).items[0]
          item = { title: 'Topic', body: 'Note', category: 'projects', evidence: [row.id] }
          await o.onTool('memory_checkpoint', { next: 'Check ownership', topics: ['project'] })
          await o.onTool('memory_save', { items: [item] })
          throw Error('provider quota')
        }
        assert.match(o.prompt, /Check ownership/)
        assert.equal((await o.onTool('memory_review', { view: 'saved' })).items[0].title, 'Topic')
        assert.equal((await o.onTool('memory_save', { items: [item] })).results[0].status, 'already_saved')
        return scripts({ ...o, script: o.script.filter((s) => s.tool !== 'memory_save') })
      },
    },
  })
  await f.feed(event(1))
  await assert.rejects(f.start(), /quota_exhausted/)
  f.restart()
  const job = await f.dream()
  assert.equal(job.exploration.saved, 1)
  assert.equal(job.exploration.read, 1)
  assert.equal((await f.list()).length, 1)
})
test('removing a published card during review does not recreate it on duplicate submission', async (t) => {
  let f
  f = fixture(t, {
    agents: {
      run: async (o) => {
        if (o.dynamicTools.some((t) => t.name === 'memory_decide')) {
          const [card] = await f.list()
          await f.rpc('memory.delete', { id: card.id })
          const retry = await o.onTool('memory_save', {
            items: [{ title: card.title, body: 'retry', category: card.category, evidence: card.evidence }],
          })
          assert.equal(retry.results[0].status, 'removed_by_user')
        }
        return scripts(o)
      },
    },
  })
  await f.feed(event(1))
  const job = await f.start()
  assert.equal(job.created.length, 0)
  assert.equal((await f.list()).length, 0)
})
test('recovery resumes from a validated completion receipt after provider exit', async (t) => {
  let calls = 0
  const f = fixture(t, {
    agents: {
      run: async (o) => {
        await scripts(o)
        if (++calls === 2) throw Error('network disconnected')
        return { text: 'ok' }
      },
    },
  })
  await f.feed(event(1))
  await assert.rejects(f.start(), /provider_offline/)
  f.restart()
  const job = await f.dream()
  assert.equal(calls, 2)
  assert.equal(job.trace[1].resumedReceipt, true)
  assert.equal(job.created.length, 1)
})
for (const edited of [true, false]) {
  test('review merges published batches only with unchanged revisions, user edit ' + edited, async (t) => {
    let f
    f = fixture(t, {
      agents: {
        run: async (o) => {
          const audit = o.dynamicTools.some((t) => t.name === 'memory_decide')
          const event = (await o.onTool('timeline_search', {})).items[0]
          if (!audit) {
            const items = ['A', 'Alias B'].map((title) => ({
              title,
              body: 'shared source evidence description',
              category: 'knowledge',
              evidence: [event.id],
            }))
            await o.onTool('memory_save', { items })
          } else {
            const [card] = await f.list()
            if (edited) await f.rpc('memory.save', { id: card.id, body: 'edited by hand' })
            const [pair] = (await o.onTool('memory_review', { view: 'pairs' })).items
            const decide = o.onTool('memory_decide', {
              decisions: [{ key: pair.key, action: 'merge', body: 'Combined', reason: 'verified' }],
            })
            if (edited) await assert.rejects(decide, /manual_record/)
            else await decide
          }
          return scripts({ ...o, script: o.script.filter((s) => s.tool !== 'memory_save') })
        },
      },
    })
    await f.feed(event(1))
    const job = await f.start()
    const cards = await f.list()
    assert.equal(job.exploration.saved, 2)
    assert.equal(cards.length, edited ? 2 : 1)
    assert.equal(cards[0].body, edited ? 'edited by hand' : 'Combined')
  })
}
for (const kind of ['daily', 'weekly', 'monthly']) {
  test(kind + ' report archives exact past versions and compares lines after restart', async (t) => {
    let n = 0
    const f = fixture(t, {
      agents: {
        run: async (o) => {
          if (!o.dynamicTools.some((t) => t.name === 'memory_create')) {
            for (const s of o.script)
              if (s.tool === 'dream_complete') s.arguments.body = n++ ? 'shared\nnew' : 'shared\nold\nold'
          }
          return scripts(o)
        },
      },
    })
    await f.feed(event(1))
    await f.start()
    await f.dream({ report: true, kind, day })
    await f.dream({ report: true, kind, day })
    f.restart()
    assert.deepEqual(
      (await f.rpc('review.versions', { kind, day })).map((v) => v.version),
      [2, 1],
    )
    const result = await f.rpc('review.compare', { kind, day, left: 1, right: 2 })
    assert.deepEqual(result.added, ['new'])
    assert.deepEqual(result.removed, ['old', 'old'])
    assert.equal(result.left.body, 'shared\nold\nold')
    assert.equal(result.right.coverage[0].count, 1)
    await assert.rejects(f.rpc('review.compare', { kind, day, left: 0, right: 2 }), /invalid_version/)
    await assert.rejects(f.rpc('review.compare', { kind, day, left: 1, right: 9 }), /version_missing/)
  })
}
test('degraded coverage preserves prior report and recovers when the source returns', async (t) => {
  let gone = false
  const f = fixture(t, {
    connectors: {
      handle: async (m) =>
        m === 'list'
          ? {
              accounts: [
                {
                  id: 'j',
                  source: 'jarvis',
                  enabled: true,
                  lastSync: gone ? now + 2000 : now,
                  count: gone ? 0 : 1,
                },
              ],
            }
          : gone
            ? { total: 0, records: [] }
            : { total: 1, records: [event(1)] },
    },
  })
  await f.feed(event(1))
  await f.start()
  const request = { report: true, kind: 'daily', day }
  await f.dream(request)
  gone = true
  const held = await f.dream(request)
  assert.equal(held.held, true)
  const preserved = await f.rpc('review.get', { day })
  assert.equal(preserved.reports[0].version, 1)
  assert.equal(preserved.holds.length, 1)
  assert.equal(f.calls.length, 3)
  gone = false
  await f.dream(request)
  const restored = await f.rpc('review.get', { day })
  assert.equal(restored.reports[0].version, 2)
  assert.equal(restored.holds.length, 0)
})
test('first discovery can resume a shrinking unread index without skipping unseen evidence', async (t) => {
  let first = true
  const f = fixture(t, {
    agents: {
      run: async (o) => {
        if (first) {
          first = false
          const { items } = await o.onTool('timeline_search', { unreadOnly: true, limit: 2 })
          assert.equal(items.length, 2)
          throw Error('quota')
        }
        if (!o.dynamicTools.some((t) => t.name === 'memory_decide')) {
          assert.match(o.prompt, /"inspected":2/)
          const { items, total } = await o.onTool('timeline_search', {
            unreadOnly: true,
            offset: 2,
            limit: 2,
          })
          assert.equal(total, 1)
          assert.equal(items[0].title, 'topic 3')
        }
        return scripts(o)
      },
    },
  })
  await f.feed(event(1), event(2), event(3))
  await assert.rejects(f.start())
  f.restart()
  const job = await f.dream()
  assert.equal(job.exploration.read, 3)
})

for (const change of ['lastSync', 'snapshot']) {
  test('mixed connector pages preserve the verified generation when ' + change + ' changes', async (t) => {
    let generation = 0,
      swap = false
    const f = fixture(t, {
      connectors: {
        handle: async (m, p) => {
          if (m === 'list')
            return {
              accounts: [
                {
                  id: 'a',
                  source: 'jarvis',
                  count: 2,
                  enabled: true,
                  lastSync: now,
                  snapshot: 'initial',
                  [change]: now + generation,
                },
              ],
            }
          const body = 'version ' + generation
          if (swap && p.offset === 0) {
            swap = false
            generation++
          }
          return { total: 2, records: [event(p.offset, { body })] }
        },
      },
    })
    const load = () => f.rpc('review.get', { day, refresh: true })
    const bodies = async () => (await f.rpc('event.list')).items.map((v) => v.body)
    assert.equal((await load()).warning, null)
    assert.deepEqual(await bodies(), ['version 0', 'version 0'])
    generation++
    swap = true
    assert.equal((await load()).warning, 'source_unavailable')
    assert.deepEqual(await bodies(), ['version 0', 'version 0'])
    assert.equal((await load()).warning, null)
    assert.deepEqual(await bodies(), ['version 2', 'version 2'])
  })
}
test('Dream overview · committed local evidence, calendar boundaries, no provider or model calls', async (t) => {
  const {feed, rpc, calls, start, list} = fixture(t)
  const view = (p={}) => rpc('dream.overview', { day, ...p })
  await feed(event(0,{at:dayStart-1}),event(1,{at:dayStart}),event(2),event(3,{source:'browser'}))
  assert.equal((await view()).total,0)
  await start()
  const n=calls.length
  const result=await view()
  assert.equal(result.key,day)
  assert.equal(result.total,2)
  assert.equal(result.hours.length,24)
  assert.equal(result.hours[0],1)
  assert.equal(result.hours[15],1)
  assert.equal(result.sourceCount,1)
  assert.equal(result.moments.length,2)
  assert.equal((await view({day:dayKey(dayStart-1)})).total,1)
  await rpc('memory.save',{title:'No body disclosure',body:'private body in card',category:'people',isPrivate:true})
  const after=await view()
  assert.equal(Object.values(after.categories).reduce((a,b)=>a+b,0),(await list()).length)
  assert.equal(JSON.stringify(after).includes('private body in card'),false)
  await feed(event(2,{body:'edited'}))
  assert.equal((await view()).total,1)
  assert.equal((await view()).moments.length,1)
  await assert.rejects(view({day:'2026-02-30'}),/invalid_day/)
  await assert.rejects(view({mobile:true}),/invalid_scope/)
  assert.equal(calls.length,n)
})
test('R9 · local evidence, clipping, exact lookup and revoked references',async t=>{
 const {rpc,feed,start}=fixture(t)
 const records=(p={})=>rpc('dream.records',{day,...p})
 const body='TestCase'+'猫'.repeat(611)
 await feed(event(1,{body,mine:false}),event(2,{mine:true}),event(3,{source:'notion'}))
 assert.equal((await records()).total,0)
 await start()
 const result=await records({query:'TESTcase'})
 assert.equal(result.total,1)
 assert.deepEqual(result.sources,['jarvis'])
 assert.equal(result.items[0].body.length,500)
 assert.equal(result.items[0].mine,false)
 const {id}=result.items[0]
 assert.equal((await records({id})).items[0].body,body)
 assert.equal((await records({offset:1,limit:1})).items[0].id,id)
 assert.equal((await records({id,source:'notion'})).total,0)
 await assert.rejects(records({mobile:true}),/invalid_scope/)
 await assert.rejects(rpc('dream.moments',{mobile:true}),/invalid_scope/)
 await assert.rejects(records({limit:-1}),/invalid_page/)
 await feed(event(1,{body:'changed'}))
 assert.equal((await records({id})).total,0)
 assert.equal((await rpc('dream.moments')).length,1)
})
test('R9 · stale proposals abort together, latest batch confirms atomically',async t=>{
 const {rpc,list,life}=fixture(t)
 const a=await rpc('todo.save',{text:'first'}), b=await rpc('todo.save',{text:'second'})
 for(const x of [a,b]) await life.tools('all',true).onTool('todo_update',{id:x.id,done:true,completionReason:'verified'})
 const pending=await list('todo')
 const batch=items=>rpc('todo.confirmAll',{items})
 await assert.rejects(batch([pending[0],pending[0]]),/invalid_selection/)
 await assert.rejects(batch([pending[0],{id:pending[1].id,version:'stale'}]),/write_conflict/)
 assert.ok((await list('todo')).every(x=>!x.finished && x.proposal))
 assert.equal((await batch(pending)).items.length,2)
 assert.ok((await list('todo')).every(x=>x.finished===now && !x.proposal))
 await assert.rejects(batch(pending),/write_conflict/)
})
test('R9 · explicit references respect scope and changes after picking',async t=>{
 const {rpc,life}=fixture(t)
 const make=(extra={})=>rpc('memory.save',{category:'knowledge',title:'R9 '+Math.random(),body:'QA note',memoryDomain:'work',...extra})
 const one=await make(), secret=await make({isPrivate:true})
 const selected=[{id:one.id,version:one.version}]
 assert.deepEqual(life.references({scope:'work'},selected),[{title:one.title,body:one.body}])
 for (const data of [{work:true},{mobile:true},{host:{host:'example'}},{scope:'none'}])
   assert.throws(()=>life.references({scope:'all',...data},selected),/invalid_scope/)
 assert.throws(()=>life.references({scope:'work'},[secret]),/invalid_scope/)
 assert.throws(()=>life.references({scope:'all'},[one,one]),/invalid_selection/)
 await rpc('memory.save',{id:one.id,version:one.version,body:'edited'})
 assert.throws(()=>life.references({scope:'all'},selected),/write_conflict/)
 const cold=await rpc('memory.save',{id:secret.id,version:secret.version,frozen:true})
 assert.throws(()=>life.references({scope:'all'},[cold]),/invalid_scope/)
})
