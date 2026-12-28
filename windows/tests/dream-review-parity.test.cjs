'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { mkdtempSync, rmSync } = require('node:fs')
const { join } = require('node:path')
const { tmpdir } = require('node:os')
const { createStore } = require('../desktop/life-store.cjs')
const { createTools } = require('../desktop/life-tools.cjs')
const { reviewPlan } = require('../desktop/life-review.cjs')
function fixture(t) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'review-parity-'))
  const db = createStore(root, Date.now),
    job = { id: 'synthetic', stage: 'initial', phase: 'audit', count: 0, until: Date.now() }
  t.after(() => {
    db.db.close()
    rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 })
  })
  const plan = reviewPlan(db, job)
  const create = (title, p = {}) => db.memory({ title, category: 'knowledge', body: 'short', ...p }, 'dream')
  function publish(...cards) {
    db.put('batch:' + job.id, 'receipt', {
      id: 'receipt',
      items: cards.map(({ id, version, evidence: refs }) => ({ id, version, refs })),
    })
  }
  function vote(...decisions) {
    return plan.decide({ decisions }, () => {})
  }
  return { db, job, plan, create, publish, vote }
}
const merge = ({ key }, body = 'combined') => ({
  key,
  action: 'merge',
  reason: 'verified independently',
  body,
})
for (const [old, name, match] of [
  ['Atlas Big Data Platform', 'atlas big data platform revised', true],
  ['Atlas Big Data Platform 12', 'atlas big data platform 42', false],
  ['核磁成像 Jarvis 文稿', '核磁成像 Jarivs 修改', true],
  ['项目 测试 用户 计划', '项目 测试 用户 任务', false],
  ['ＡＢＣ · 项目', 'abc 项目', true],
  ['X', 'X', false],
])
  test('MemoryMatch ' + old + ' / ' + name, (t) => {
    const { create, publish, plan } = fixture(t)
    create(old)
    publish(create(name))
    assert.equal(plan.page().total, Number(match))
  })
test('aliases, body equality, evidence beyond the first ten IDs and access domains', (t) => {
  const { create, publish, plan, db } = fixture(t)
  const body = 'x'.repeat(550)
  const alias = create('renamed')
  db.put('memory', alias.id, { ...alias, formerNames: ['old heading'] })
  create('prefix only', { body: body + 'y' })
  create('body match', { body })
  create('One source', { evidence: ['shared'] })
  create('Two sources', { evidence: ['shared', 'last'] })
  create('old heading', { isPrivate: true })
  create('old heading', { memoryDomain: 'personal' })
  create('old heading', { frozen: true })
  create('old heading', { category: 'tasks' })
  publish(
    create('old heading', {
      body,
      evidence: [...Array.from({ length: 12 }, (_, i) => String(i)), 'shared', 'last'],
    }),
  )
  const rows = plan.page().items
  assert.deepEqual(rows.map((p) => p.clue).sort(), ['alias', 'body', 'ref'])
  assert.deepEqual(rows.find((p) => p.clue === 'ref').right.evidence.slice(0, 2), ['shared', 'last'])
  assert.ok(rows.every((p) => !p.left.isPrivate))
})
test('one survivor can absorb multiple published records; failures are local and retries editable', async (t) => {
  const { create, publish, db, job } = fixture(t)
  const body = 'This is an identical long description'
  const a = create('Old', { body, evidence: ['a'], fields: { alpha: 'yes' } })
  const b = create('New A', { body, evidence: ['b'], importance: 5 })
  const c = create('New B', { body, evidence: ['c'], fields: { beta: 'yes' } })
  publish(b, c)
  const tools = createTools(db, { scope: 'all', allowWrite: true, dream: job }),
    call = tools.onTool
  const page = await call('memory_review', { view: 'pairs' })
  const [x, y] = page.items.filter((p) => p.left.id === a.id)
  const cross = page.items.find((p) => p.left.id !== a.id)
  const vote = (...decisions) => call('memory_decide', { decisions })
  const mixed = await vote(merge(x), merge(y, 'other'), merge({ key: 'not-seen' }))
  assert.deepEqual(
    mixed.results.map((r) => r.status),
    ['staged', 'fix', 'fix'],
  )
  assert.equal(mixed.decided, 1)
  assert.equal((await vote(merge(x), merge(y))).decided, 2)
  await assert.rejects(vote(merge(cross)), /overlapping_merge/)
  await assert.rejects(vote({ ...merge(cross), action: 'separate' }), /conflicting_identity/)
  await vote({ ...merge(y), action: 'separate' })
  await vote(merge(y))
  assert.equal(db.rows('memory').length, 3)
  await call('memory_lookup')
  await call('todo_lookup')
  await call('dream_complete', { summary: 'done' })
  const resumed = createTools(db, { scope: 'all', allowWrite: true, dream: job })
  const result = db.atomic(() => resumed.commit())
  assert.deepEqual(result.updated, [a.id])
  const [card] = db.rows('memory')
  assert.equal(db.rows('memory').length, 1)
  assert.equal(card.id, a.id)
  assert.equal(card.importance, 5)
  assert.deepEqual(card.formerNames, ['New A', 'New B'])
  assert.deepEqual(new Set(card.evidence), new Set(['a', 'b', 'c']))
  assert.deepEqual(card.fields, { alpha: 'yes', beta: 'yes' })
})
test('published and draft evidence survive the same reviewed group without duplicate updates', async (t) => {
  const { create, publish, job, db } = fixture(t)
  const body = 'Identical synthetic material for this test'
  const a = create('Old', { body, evidence: ['previous'] })
  const b = create('Saved', { body, evidence: ['saved'] })
  publish(b)
  db.ingest([{ source: 'sample', id: 'one', at: Date.now(), body: 'dummy' }])
  db.q('INSERT INTO run_index SELECT ?,id,hash FROM timeline').run(job.id)
  const tools = createTools(db, { scope: 'all', allowWrite: true, dream: job }),
    call = tools.onTool
  const [{ id }] = (await call('timeline_search')).items
  await call('memory_create', { title: 'Draft', body, category: 'knowledge', evidence: [id] })
  const pairs = (await call('memory_review')).items.filter((p) => p.left.id === a.id)
  assert.equal((await call('memory_decide', { decisions: pairs.map((p) => merge(p)) })).decided, 2)
  await call('memory_lookup')
  await call('todo_lookup')
  await call('dream_complete', { summary: 'done' })
  const result = db.atomic(() => tools.commit())
  assert.equal(db.rows('memory').length, 1)
  const card = db.get('memory', a.id)
  assert.deepEqual(card.formerNames, ['Draft', 'Saved'])
  assert.deepEqual(new Set(card.evidence), new Set(['previous', 'saved', id]))
  assert.deepEqual(result.updated, [a.id])
})
for (const [category, a, b, expected] of [
  ['people', {}, {}, /protected_person/],
  ['tasks', { state: 4 }, { state: 1 }, /incompatible_state/],
  ['projects', { state: 3 }, { state: 0 }, /incompatible_state/],
  ['tasks', { due: 1234 }, { due: 5678 }, /incompatible_task/],
])
  test('reject unsafe merge ' + category + ' ' + expected, (t) => {
    const { create, publish, vote, plan } = fixture(t)
    create('Topic', { category, ...a })
    publish(create('Topic', { category, ...b }))
    const pair = plan.page().items[0]
    assert.throws(() => vote(merge(pair)), expected)
  })
test('a new reminder or a revised card invalidates a previously approved reduction', (t) => {
  const { db, create, publish, vote, plan } = fixture(t)
  const a = create('Topic', { category: 'tasks' })
  const b = create('Topic', { category: 'tasks' })
  publish(b)
  const pair = plan.page().items[0]
  assert.throws(() => vote(merge(pair, '🧭'.repeat(15001))), /invalid_merge_body|invalid_text/)
  assert.equal(vote(merge(pair, '🧭'.repeat(15000))).saved, 1)
  db.put('todo', 'sample', { memoryId: b.id })
  assert.throws(() => plan.resolve([]), /linked_reminder/)
  db.remove('todo', 'sample')
  db.memory({ id: a.id, title: 'Edited' })
  assert.throws(() => plan.resolve([]), /write_conflict/)
  assert.throws(() => vote(merge(pair)), /write_conflict/)
})
test('no sample cap in hot evidence or title groups and repeat pages reuse the index', (t) => {
  const { create, publish, db, plan } = fixture(t)
  db.atomic(() => {
    for (let i = 0; i < 10000; i++) create('Archive ' + i, { evidence: ['popular', String(i)] })
    for (let i = 0; i < 87; i++) create('Shared heading')
    publish(create('Shared heading', { evidence: ['popular', '9999'] }))
  })
  let scans = 0
  const q = db.q
  db.q = (sql) => {
    if (sql.includes("kind='memory' ORDER BY id")) scans++
    return q(sql)
  }
  const seen = new Set(),
    start = performance.now()
  let offset = 0
  do {
    const page = plan.page({ offset, limit: 13 })
    assert.equal(page.total, 88)
    for (const p of page.items) seen.add(p.left.id)
    offset = page.next
  } while (offset != null)
  assert.equal(seen.size, 88)
  assert.equal(scans, 1)
  t.diagnostic('10088 cards, 7 pages: ' + Math.round(performance.now() - start) + ' ms')
  create('Shared heading')
  assert.equal(plan.page().total, 89)
  assert.equal(scans, 2)
})
test('initial review closes raw merge routes, keeps the explicit non-candidate path and limits absorption to new cards', async (t) => {
  const { db, job, create, publish, plan } = fixture(t)
  const a = create('A'),
    b = create('B'),
    c = create('C')
  publish(c)
  const { onTool: call, dynamicTools } = createTools(db, { scope: 'all', allowWrite: true, dream: job })
  assert.ok(!dynamicTools.some((r) => r.name === 'memory_merge'))
  const raw = { keep: a.id, drop: b.id, body: 'combined', evidence: ['fake'] }
  await assert.rejects(call('memory_merge', raw), /unknown_tool/)
  const batch = await call('dream_batch', { edits: [{ tool: 'memory_merge', arguments: raw }] })
  assert.equal(batch.results[0].error, 'unknown_tool')
  assert.throws(() => plan.resolve([{ tool: 'memory_merge', arguments: raw }]), /review_pair_first/)
  const vote = (left, right, action = 'merge') =>
    call('memory_decide', {
      decisions: [{ left: left.id, right: right.id, action, reason: 'verified', body: 'combined' }],
    })
  assert.equal((await call('memory_review')).total, 0)
  await assert.rejects(vote(a, c), /review_pair_first/)
  await call('memory_lookup')
  await assert.rejects(vote(a, b), /manual_record/)
  assert.equal((await vote(a, c)).decided, 1)
  assert.equal((await vote(c, a, 'separate')).decided, 1)
  assert.equal(plan.resolve([]).savedMerges.length, 0)
  assert.ok(
    createTools(db, {
      scope: 'all',
      allowWrite: true,
      dream: { ...job, stage: 'increment' },
    }).dynamicTools.some((r) => r.name === 'memory_merge'),
  )
})
test('clipped text must be read without gaps, including long pending drafts', async (t) => {
  const { db, job, create } = fixture(t)
  const old = create('Topic', { body: 'x'.repeat(8600) })
  const id = 'draft:sample'
  db.put('draft:' + job.id, 'sample', {
    key: 'sample',
    tool: 'memory_create',
    ids: [],
    arguments: { title: 'Topic', category: 'knowledge', body: 'y'.repeat(4600) },
  })
  const { onTool: call } = createTools(db, { scope: 'all', allowWrite: true, dream: job })
  const [pair] = (await call('memory_review')).items
  const vote = () => call('memory_decide', { decisions: [merge(pair)] })
  assert.ok(pair.left.clipped && pair.right.clipped)
  await assert.rejects(vote(), /read_full_memory/)
  await call('memory_text', { id: old.id, offset: 8000 })
  for (const offset of [0, 4000]) await call('memory_text', { id, offset })
  await assert.rejects(vote(), /read_full_memory/)
  for (const offset of [0, 4000, 8000]) await call('memory_text', { id: old.id, offset })
  assert.equal((await vote()).saved, 1)
  const restricted = createTools(db, { scope: 'work', allowWrite: true, dream: job })
  await assert.rejects(restricted.onTool('memory_text', { id }), /memory_missing/)
})
test('one project link on each task cannot mask two different projects', (t) => {
  const { create, publish, vote, plan } = fixture(t)
  const first = create('First', { category: 'projects' }),
    second = create('Second', { category: 'projects' })
  create('Topic', { category: 'tasks', links: [first.id] })
  publish(create('Topic', { category: 'tasks', links: [second.id] }))
  assert.throws(() => vote(merge(plan.page().items[0])), /incompatible_task/)
})
