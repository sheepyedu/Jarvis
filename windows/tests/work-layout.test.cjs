'use strict'
const test = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { DatabaseSync } = require('node:sqlite')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { readWorkLayout, saveWorkLayout } = require('../desktop/work-layout.cjs')

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-work-'))
  let store = createStore(root)
  const chats = createChats({ root, store, sandbox: true, emit() {} })
  const create = (options = {}) => chats.create({ work: true, agent: 'codex', ...options }).id
  const ids = Array.from({ length: 4 }, () => create())
  t.after(() => {
    store.close()
    fs.rmSync(root, { recursive: true, force: true })
  })
  return {
    store,
    root,
    ids,
    create,
    reopen() {
      store.close()
      store = createStore(root)
      return store
    },
  }
}
const empty = { tabs: [], focus: '', group: [], ratios: [], vertical: false }

test('layout references only ordered Work IDs, restored independently of page or surface', (t) => {
  const { store, ids, reopen } = fixture(t)
  const [a, b, c, d] = ids
  assert.deepEqual(readWorkLayout(store), empty)
  const expected = {
    tabs: [b, a, d, c],
    focus: d,
    group: [a, c, b],
    ratios: [0.34, 0.33, 0.33],
    vertical: true,
  }
  const before = store.list()
  const input = {
    ...expected,
    terminal: true,
    mode: 'cli',
    question: { approval: true },
    draft: 'secret',
    access: 'full',
    command: 'not part of a layout',
    cwd: 'not a directory',
    files: ['file'],
    host: 'remote',
    queue: [{}],
  }
  assert.deepEqual(saveWorkLayout(store, input), expected)
  assert.deepEqual(store.get('work.layout.v1'), expected)
  const after = reopen()
  assert.deepEqual(readWorkLayout(after), expected)
  assert.deepEqual(after.list(), before)
  assert.ok(ids.every((id) => !after.history(id).length))
  assert.deepEqual(saveWorkLayout(after, empty), empty)
})

test('deleted, archived, mobile and non-Work tabs never reappear; stale ratios are dropped', (t) => {
  const { store, ids, create } = fixture(t)
  const [a, b, c, d] = ids
  const home = create({ work: false })
  const phone = create({ mobile: true, scope: 'none' })
  const clean = { tabs: ids, group: [a, c, b], focus: c, vertical: false, ratios: [0.25, 0.4, 0.35] }
  saveWorkLayout(store, {
    ...clean,
    tabs: [a, null, b, c, home, phone, {}, d, d, 'missing'],
    group: [a, a, phone, c, b, d],
    ratios: [],
  })
  assert.deepEqual(readWorkLayout(store), { ...clean, ratios: [] })
  saveWorkLayout(store, clean)
  store.save({ ...store.chat(c), archived: true })
  assert.deepEqual(readWorkLayout(store), {
    tabs: [a, b, d],
    group: [a, b],
    focus: a,
    vertical: false,
    ratios: [],
  })
  store.remove(a)
  assert.deepEqual(readWorkLayout(store), { ...empty, tabs: [b, d], focus: b })
  store.remove(b)
  assert.deepEqual(readWorkLayout(store), { ...empty, tabs: [d], focus: d })
  assert.equal(store.chat(c).archived, true)
})

test('invalid widths, duplicate panes, unknown focus and corrupt snapshot fail safely', (t) => {
  const { root, store, ids } = fixture(t)
  const [a, b, c] = ids
  for (const ratios of [[NaN, 0.5], [-0.1, 1.1], [0.4, '0.6'], [0.3, 0.3], [0, 1], [0.5, 0.5, 0.5], {}]) {
    const value = saveWorkLayout(store, {
      tabs: ids,
      group: [a, b],
      focus: 'missing',
      ratios,
      vertical: 'true',
    })
    assert.deepEqual(value, { ...empty, tabs: ids, group: [a, b], focus: a })
  }
  assert.deepEqual(saveWorkLayout(store, { tabs: ids, group: [a, b, a, c, ...ids] }).group, [a, b, c])
  assert.throws(() => saveWorkLayout(store, { tabs: 'invalid' }), /Invalid work layout/)
  assert.deepEqual(readWorkLayout(store).tabs, ids)
  const db = new DatabaseSync(path.join(root, 'Jarvis.db'))
  try {
    db.prepare("UPDATE kv SET v='not JSON' WHERE k='work.layout.v1'").run()
  } finally {
    db.close()
  }
  assert.deepEqual(readWorkLayout(store), empty)
})

test('renderer reload shows a pending question without answering; process restart follows interruption policy', (t) => {
  const { store, ids, reopen } = fixture(t)
  const [a] = ids
  const message = {
    id: 'qa-approval',
    chatId: a,
    role: 'assistant',
    content: '',
    running: true,
    question: { requestId: 'pending', approval: true, questions: [] },
  }
  store.message(message)
  saveWorkLayout(store, { tabs: [a], group: [], focus: a })
  assert.equal(readWorkLayout(store).focus, a)
  assert.equal(store.history(a)[0].question.requestId, 'pending')
  const restarted = reopen()
  assert.deepEqual(readWorkLayout(restarted), { ...empty, tabs: [a], focus: a })
  const interrupted = restarted.history(a)
  assert.equal(interrupted.length, 1)
  assert.equal(interrupted[0].running, false)
  assert.equal(interrupted[0].question, undefined)
  assert.ok(interrupted[0].error)
  assert.equal(restarted.chat(a).access, 'read')
})

test('only the exact Work, mobile and archive booleans qualify for a restored tab', (t) => {
  const { store, ids } = fixture(t)
  const [a] = ids
  const original = store.chat(a)
  const expected = { ...empty, tabs: [a], focus: a }
  assert.deepEqual(saveWorkLayout(store, expected), expected)
  for (const field of ['work', 'mobile', 'archived']) {
    for (const invalid of [null, undefined, 0, 1, 'false', 'true', {}, []]) {
      store.save({ ...original, [field]: invalid })
      assert.deepEqual(readWorkLayout(store), empty)
    }
  }
  store.save(original)
  assert.deepEqual(readWorkLayout(store), expected)
})
