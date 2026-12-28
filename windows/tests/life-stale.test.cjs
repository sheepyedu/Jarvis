'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { mkdtempSync, rmSync } = require('node:fs')
const { tmpdir } = require('node:os')
const { join } = require('node:path')
const { createStore } = require('../desktop/life-store.cjs')
const { createTools } = require('../desktop/life-tools.cjs')
const { setup } = require('./phone-support.cjs')

const list = async (rpc, kind) => (await rpc(kind + '.list', { scope: 'all', frozen: true })).items
const conflict = { code: 'write_conflict' }
const page = { scope: 'all', frozen: true, paged: true, limit: 1024 }

test('an aborted mobile batch preserves desktop page cursors and linked task versions', async (t) => {
  const { life } = setup(t)
  const rpc = life.handle
  const oldest = life.mobileAtomic((tx) => {
    const card = tx.memory({ title: 'Oldest', category: 'tasks' })
    tx.todo({ memoryId: card.id })
    for (let i = 0; i < 1099; i++) tx.memory({ title: 'Sample ' + i })
    return tx.get('memory', card.id)
  })
  const first = await rpc('memory.list', page)
  assert.equal(first.next, 1024)
  const todos = await rpc('todo.list', page)
  const more = { ...page, offset: first.next, snapshot: first.snapshot }
  assert.throws(
    () =>
      life.mobileAtomic((tx) => {
        tx.remove('memory', oldest.id)
        assert.equal(tx.get('todo', todos.items[0].id).memoryId, null)
        tx.memory({ title: 'Rolled back' })
        tx.memory({ id: oldest.id, title: 'No longer present' })
      }),
    /memory_missing/,
  )
  const last = await rpc('memory.list', more)
  assert.equal(last.items.length, 76)
  assert.deepEqual(last.items.at(-1), oldest)
  assert.equal((await rpc('todo.list', { ...page, ifSame: todos.snapshot })).unchanged, true)
  life.mobileAtomic((tx) => tx.remove('memory', oldest.id))
  await assert.rejects(rpc('memory.list', more), /list_changed/)
  assert.equal((await rpc('todo.list', { ...page, ifSame: todos.snapshot })).items[0].memoryId, null)
})

test('Dreaming preview savepoints do not invalidate desktop lists until the drafts commit', async (t) => {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'life-preview-'))
  const db = createStore(root, Date.now)
  t.after(() => {
    db.db.close()
    rmSync(root, { force: true, recursive: true, maxRetries: 10 })
  })
  db.memory({ title: 'A' })
  db.memory({ title: 'B' })
  const first = db.list('memory', { ...page, limit: 1 })
  const more = { ...page, offset: first.next, snapshot: first.snapshot }
  const todos = db.list('todo', page)
  const dream = { id: 'preview', phase: 'update', stage: 'increment', until: Date.now(), count: 1 }
  db.ingest([{ source: 'jarvis', id: 'sample', at: dream.until }])
  db.q('INSERT INTO run_index(job,id,hash) SELECT ?,id,hash FROM timeline').run(dream.id)
  const tools = createTools(db, { scope: 'all', allowWrite: true, dream })
  const evidence = (await tools.onTool('timeline_search')).items.map((r) => r.id)
  await tools.onTool('memory_lookup')
  await tools.onTool('todo_lookup')
  for (let i = 0; i < 3; i++) {
    assert.ok(
      (
        await tools.onTool('memory_create', {
          title: 'Draft ' + i,
          category: 'knowledge',
          body: 'Not saved yet',
          evidence,
        })
      ).pending,
    )
    assert.equal(db.list('memory', more).items[0].title, 'A')
  }
  assert.ok((await tools.onTool('todo_create', { text: 'Proposed', evidence })).pending)
  assert.equal(db.list('todo', { ...page, ifSame: todos.snapshot }).unchanged, true)
  await tools.onTool('dream_complete', { summary: 'Checked' })
  db.atomic(() => tools.commit())
  assert.throws(() => db.list('memory', more), /list_changed/)
  assert.equal(db.list('memory', page).total, 5)
  assert.equal(db.list('todo', { ...page, ifSame: todos.snapshot }).total, 1)
})

async function phoneEdit(request, kind, id, patch) {
  const snapshot = await request('sync.snapshot')
  const { rev } = snapshot[kind === 'memory' ? 'memories' : 'todos'].find((r) => r.id === id)
  const result = await request(kind + '.update', { [kind + '_id']: id, patch }, { base_rev: rev })
  assert.ok(result.rev > rev)
}

for (const [kind, field] of [
  ['memory', 'title'],
  ['todo', 'text'],
]) {
  test('stale desktop ' + kind + ' deletion preserves a phone edit and links', async (t) => {
    const {
      life: { handle: rpc },
      request,
    } = setup(t)
    const card = await rpc('memory.save', {
      category: 'tasks',
      title: 'Original',
    })
    await rpc('todo.save', { memoryId: card.id })
    const [before] = await list(rpc, kind)
    await phoneEdit(request, kind, before.id, { [field]: 'Phone edit' })
    const [after] = await list(rpc, kind)
    assert.equal(after[field], 'Phone edit')
    await assert.rejects(rpc(kind + '.delete', { id: before.id, version: before.version }), conflict)
    assert.deepEqual(await list(rpc, kind), [after])
    assert.equal((await list(rpc, 'todo'))[0].memoryId, card.id)
    assert.equal(await rpc(kind + '.delete', { id: after.id, version: after.version }), true)
    assert.deepEqual(await list(rpc, kind), [])
    await assert.rejects(rpc(kind + '.delete', { id: after.id, version: after.version }), conflict)
  })
}

for (const changed of ['keep', 'drop']) {
  test('stale desktop merge checks the ' + changed + ' version before moving links', async (t) => {
    const {
      life: { handle: rpc },
      request,
    } = setup(t)
    const keep = await rpc('memory.save', { title: 'Left', body: 'one' })
    const drop = await rpc('memory.save', { title: 'Right', body: 'two' })
    await rpc('memory.save', { title: 'Linked', links: [drop.id] })
    const selected = {
      keep: keep.id,
      drop: drop.id,
      keepVersion: keep.version,
      dropVersion: drop.version,
    }
    await phoneEdit(request, 'memory', selected[changed], {
      body: 'Phone edit',
    })
    const updated = await list(rpc, 'memory')
    await assert.rejects(rpc('memory.merge', selected), conflict)
    assert.deepEqual(await list(rpc, 'memory'), updated)
    selected[changed + 'Version'] = updated.find((r) => r.id === selected[changed]).version
    const merged = await rpc('memory.merge', selected)
    assert.match(merged.body, /Phone edit/)
    const left = await list(rpc, 'memory')
    assert.equal(left.length, 2)
    assert.deepEqual(left.find((r) => r.title === 'Linked').links, [keep.id])
  })
}

for (const accept of [false, true]) {
  test('stale proposal decision cannot ' + (accept ? 'accept' : 'dismiss') + ' a new proposal', async (t) => {
    const {
      life: { handle: rpc },
    } = setup(t)
    const first = await rpc('todo.save', {
      text: 'Task',
      proposal: 'Earlier',
    })
    const next = await rpc('todo.save', { ...first, proposal: 'Newer' })
    await assert.rejects(rpc('todo.confirm', { id: first.id, version: first.version, accept }), conflict)
    assert.deepEqual(await list(rpc, 'todo'), [next])
    const confirmed = await rpc('todo.confirm', {
      id: next.id,
      version: next.version,
      accept,
    })
    assert.equal(!!confirmed.finished, accept)
    assert.equal(confirmed.proposal, null)
  })
}

test('phone conflicts with a newer desktop edit or changed proposal', async (t) => {
  const {
    life: { handle: rpc },
    request,
  } = setup(t)
  const row = await rpc('todo.save', {
    text: 'Initial',
    proposal: { signature: 'old', reason: 'Earlier' },
  })
  const [mobile] = (await request('sync.snapshot')).todos
  const current = await rpc('todo.save', {
    ...row,
    text: 'Desktop edit',
    proposal: { signature: 'new', reason: 'Later' },
  })
  const deleted = await request('todo.delete', { todo_id: row.id }, { base_rev: mobile.rev })
  assert.equal(deleted.conflict, true)
  await assert.rejects(
    request('todo.resolve_proposal', {
      todo_id: row.id,
      signature: mobile.proposed_completion.signature,
      accept: true,
    }),
    /invalid_revision/,
  )
  assert.deepEqual(await list(rpc, 'todo'), [current])
})

test('linking a to-do returns the committed card version for saving an open draft', async (t) => {
  const {
    life: { handle: rpc },
  } = setup(t)
  const card = await rpc('memory.save', {
    title: 'Original',
    category: 'tasks',
  })
  const draft = { ...card, title: 'Draft title', body: 'Unsaved text' }
  const linked = await rpc('todo.save', {
    memoryId: card.id,
    memoryVersion: card.version,
  })
  const [afterLink] = await list(rpc, 'memory')
  assert.equal(linked.memoryVersion, afterLink.version)
  assert.ok(linked.memoryVersion > card.version)
  assert.equal(Object.hasOwn((await list(rpc, 'todo'))[0], 'memoryVersion'), false)
  const saved = await rpc('memory.save', {
    ...draft,
    version: linked.memoryVersion,
  })
  assert.equal(saved.body, draft.body)
  assert.equal((await list(rpc, 'todo'))[0].text, draft.title)
})

test('a phone edit before or after linking a to-do cannot be adopted by a stale draft', async (t) => {
  const {
    life: { handle: rpc },
    request,
  } = setup(t)
  const card = await rpc('memory.save', {
    title: 'Original',
    category: 'tasks',
  })
  await phoneEdit(request, 'memory', card.id, { body: 'Before linking' })
  await assert.rejects(rpc('todo.save', { memoryId: card.id, memoryVersion: card.version }), conflict)
  assert.deepEqual(await list(rpc, 'todo'), [])
  const [current] = await list(rpc, 'memory')
  const linked = await rpc('todo.save', {
    memoryId: card.id,
    memoryVersion: current.version,
  })
  await phoneEdit(request, 'memory', card.id, { body: 'After linking' })
  await assert.rejects(
    rpc('memory.save', {
      ...current,
      version: linked.memoryVersion,
      body: 'Draft',
    }),
    conflict,
  )
  assert.equal((await list(rpc, 'memory'))[0].body, 'After linking')
})

test('existing callers without version fields still merge, confirm and delete', async (t) => {
  const {
    life: { handle: rpc },
  } = setup(t)
  const a = await rpc('memory.save', { title: 'Left' })
  const b = await rpc('memory.save', { title: 'Right' })
  assert.equal((await rpc('memory.merge', { keep: a.id, drop: b.id })).id, a.id)
  assert.equal(await rpc('memory.delete', { id: a.id }), true)
  const todo = await rpc('todo.save', { text: 'Task', proposal: 'Done?' })
  assert.ok((await rpc('todo.confirm', { id: todo.id, accept: true })).finished)
  assert.equal(await rpc('todo.delete', { id: todo.id }), true)
})
