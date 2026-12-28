'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path'),
  os = require('node:os'),
  fs = require('node:fs')
const { createStore } = require('../desktop/life-store.cjs')
const { createLife } = require('../desktop/life.cjs')
const all = { scope: 'all', frozen: true, paged: true, limit: 1024 }
function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'scale-list-'))
  const life = createLife({ root, autoTick: false, sandbox: true, agents: {}, now: () => 1770000000000 })
  t.after(() => {
    life.dispose()
    fs.rmSync(root, { force: true, recursive: true, maxRetries: 10 })
  })
  return { root, life, rpc: life.handle }
}
async function read(rpc, method) {
  const rows = []
  let offset = 0,
    snapshot
  do {
    const page = await rpc(method, { ...all, offset, snapshot })
    assert.ok(page.snapshot)
    snapshot ??= page.snapshot
    assert.equal(page.snapshot, snapshot)
    assert.equal(page.offset, rows.length)
    assert.ok(page.items.length <= all.limit)
    rows.push(...page.items)
    offset = page.next
    if (offset == null) assert.equal(page.total, rows.length)
    else assert.equal(offset, rows.length)
  } while (offset != null)
  return rows
}
for (const kind of ['memory', 'todo'])
  test(
    kind +
      ' reads all equal-stamp records including the oldest, preserving every byte and optimistic versions',
    async (t) => {
      const { life, rpc } = fixture(t)
      const key = kind === 'memory' ? 'title' : 'text'
      const values = []
      life.mobileAtomic((tx) => {
        for (let i = 0; i < 10307; i++)
          values.push(
            tx[kind]({
              [key]: 'fixture ' + i,
              ...(!i && kind === 'memory'
                ? { body: '末尾'.repeat(36000), category: 'tasks', fields: { Owner: 'hidden marker' } }
                : {}),
            }).id,
          )
      })
      const items = await read(rpc, kind + '.list')
      assert.deepEqual(
        items.map((r) => r.id),
        values.reverse(),
      )
      const tail = items.at(-1)
      if (kind === 'memory') assert.equal(tail.body, '末尾'.repeat(36000))
      await rpc(kind + '.save', { ...tail, [key]: 'changed' })
      await assert.rejects(rpc(kind + '.save', tail), /write_conflict/)
      assert.equal((await rpc(kind + '.list', all)).items[0][key], 'changed')
    },
  )
test('empty and small desktop lists finish in one read, continued reads require same scope, collection and revision', async (t) => {
  const { rpc } = fixture(t)
  const list = (p = {}) => rpc('memory.list', { ...all, ...p })
  const empty = await list()
  assert.equal(empty.total, 0)
  assert.equal(empty.next, null)
  await rpc('memory.save', { title: 'private', isPrivate: true })
  await rpc('memory.save', { title: 'frozen', frozen: true })
  const first = await list({ limit: 1 })
  assert.equal(first.next, 1)
  assert.ok(first.snapshot)
  const more = { offset: first.next, snapshot: first.snapshot }
  for (const invalid of [
    { scope: 'work' },
    { scope: 'none' },
    { scope: 'combined' },
    { frozen: false },
    { query: 'foo' },
    { category: 'tasks' },
    { id: 'a' },
    { limit: 1000000 },
    { offset: 1, snapshot: undefined },
  ])
    await assert.rejects(list({ ...more, ...invalid }))
  await assert.rejects(rpc('todo.list', { ...all, ...more }))
  await rpc('todo.save', { text: 'irrelevant' })
  assert.equal((await list(more)).items[0].title, 'private')
  await rpc('memory.save', { title: 'new' })
  await assert.rejects(list(more), /list_changed/)
  assert.equal((await rpc('memory.list', { scope: 'work' })).total, 1)
  assert.equal((await list()).next, null)
})
test('a second database connection cannot silently shift the next page', async (t) => {
  const { root, rpc } = fixture(t)
  const a = await rpc('memory.save', { title: 'A' })
  await rpc('memory.save', { title: 'B' })
  const { next, snapshot } = await rpc('memory.list', { ...all, limit: 1 })
  const other = createStore(root, Date.now)
  try {
    other.memory({ id: a.id, isPrivate: true })
  } finally {
    other.db.close()
  }
  await assert.rejects(rpc('memory.list', { ...all, offset: next, snapshot }), /list_changed/)
})
test('long UTF-8 records page by byte budget without truncating fields', async (t) => {
  const { life, rpc } = fixture(t)
  life.mobileAtomic((tx) => {
    for (let i = 0; i < 12; i++) tx.memory({ title: 'card ' + i, body: '字'.repeat(127998) + i })
  })
  const first = await rpc('memory.list', all)
  assert.ok(first.next > 0 && first.next < 12)
  assert.ok(Buffer.byteLength(JSON.stringify(first)) < 4 * 1024 * 1024)
  const rows = await read(rpc, 'memory.list')
  assert.equal(rows.length, 12)
  assert.equal(rows.at(-1).body, '字'.repeat(127998) + '0')
})
test('unchanged lists avoid rematerialization but mutations, deletes, and linked tasks invalidate their own editions', async (t) => {
  const { rpc } = fixture(t)
  const card = await rpc('memory.save', { title: 'linked', category: 'tasks' })
  const todo = await rpc('todo.save', { memoryId: card.id })
  const memo = await rpc('memory.list', all)
  const tasks = await rpc('todo.list', all)
  const same = () => rpc('memory.list', { ...all, ifSame: memo.snapshot })
  assert.deepEqual(await same(), { unchanged: true, snapshot: memo.snapshot })
  await rpc('todo.save', { id: todo.id, text: 'changed', version: todo.version })
  assert.equal((await same()).items[0].title, 'changed')
  const changed = await rpc('todo.list', { ...all, ifSame: tasks.snapshot })
  assert.equal(changed.items[0].text, 'changed')
  await rpc('todo.delete', { id: todo.id })
  assert.equal((await rpc('todo.list', { ...all, ifSame: changed.snapshot })).total, 0)
})

for (const kind of ['memory', 'todo'])
  test(kind + ' packed desktop pages preserve content, versions and scope checks', async (t) => {
    const { rpc } = fixture(t)
    const key = kind === 'memory' ? 'title' : 'text'
    const list = (p) => rpc(kind + '.list', { ...all, ...p })
    assert.deepEqual(JSON.parse((await list({ packed: true })).itemsJSON), [])
    for (let i = 0; i < 7; i++)
      await rpc(kind + '.save', { [key]: 'QA ' + i + ' 🐋 \\n 中文 " ] } , { ', isPrivate: i % 2 === 1 })
    let offset = 0,
      snapshot
    do {
      const request = { limit: 3, offset, snapshot }
      const normal = await list(request)
      const { itemsJSON, ...packed } = await list({ ...request, packed: true })
      assert.deepEqual({ ...packed, items: JSON.parse(itemsJSON) }, normal)
      snapshot = normal.snapshot
      offset = normal.next
    } while (offset !== null)
    for (const scope of ['none', 'work', 'combined'])
      await assert.rejects(list({ packed: true, scope }), /invalid_page/)
    const unchanged = await list({ packed: true, ifSame: snapshot })
    assert.deepEqual(unchanged, { unchanged: true, snapshot })
    const first = await list({ packed: true, limit: 3 })
    await rpc(kind + '.save', { [key]: 'change' })
    await assert.rejects(
      list({ packed: true, limit: 3, offset: first.next, snapshot: first.snapshot }),
      /list_changed/,
    )
  })
