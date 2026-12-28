'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { createProfiles, encodePhoto } = require('../desktop/people-profile.cjs')
const { createStore } = require('../desktop/life-store.cjs')
const { setup } = require('./phone-support.cjs')

function pixels(red = 6) {
  const raw = Buffer.alloc(192 * 192 * 4)
  raw.fill(Buffer.from([red, 12, 27, 255]))
  return raw.toString('base64')
}
// The native Electron JPEG encoder is exercised by ui-people-profile.
// Here the codec boundary records byte order and simulates the byte budget.
const codec = {
  createFromBitmap(bytes, shape) {
    assert.deepEqual(shape, { width: 192, height: 192, scaleFactor: 1 })
    assert.deepEqual([...bytes.subarray(0, 2)], [27, 12])
    return {
      toJPEG(quality) {
        return quality > 74 ? Buffer.alloc(65537) : Buffer.from([255, 216, bytes[2], quality, 255, 217])
      },
    }
  },
}
function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'people-profile-'))
  let db, actions
  function restart() {
    db?.db.close()
    db = createStore(root, Date.now)
    actions = createProfiles(db, codec)
  }
  restart()
  t.after(() => {
    db.db.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10 })
  })
  const save = (row) => db.atomic(() => actions['memory.people.save']({ category: 'people', ...row }))
  const photos = (items) => actions['people.portraits']({ items })
  const merge = (a, b) =>
    db.atomic(() => db.merge({ keep: a.id, drop: b.id, keepVersion: a.version, dropVersion: b.version }))
  return {
    save,
    photos,
    merge,
    profiles: () => actions['people.profiles'](),
    restart,
    get db() {
      return db
    },
  }
}
test('opaque pixels only, native BGRA channel order, reduced quality on oversized output', () => {
  assert.deepEqual([...encodePhoto(pixels(), codec)], [255, 216, 6, 74, 255, 217])
  for (const input of [
    'file.jpg',
    'data:image/jpeg;base64,AAAA',
    null,
    Buffer.alloc(192 * 192 * 4).toString('base64'),
    pixels().slice(4),
    pixels() + 'AAAA',
  ])
    assert.throws(() => encodePhoto(input, codec), /invalid_portrait/)
  assert.throws(
    () => encodePhoto(pixels(), { createFromBitmap: () => ({ toJPEG: () => Buffer.alloc(65537) }) }),
    /invalid_portrait/,
  )
})
test('profile data stays separate, survives rename and reboot, and is read only at the current version', (t) => {
  const f = fixture(t)
  const first = f.save({ title: 'First', portrait: pixels(), heatOverride: 0, isPrivate: true })
  assert.deepEqual(f.profiles()[first.id], { version: 1, heat: 0, hasPhoto: true })
  const picture = f.photos([first])[first.id]
  assert.match(picture, /^data:image\/jpeg;base64,/)
  assert.doesNotMatch(
    JSON.stringify(f.db.list('memory', { scope: 'all' })),
    /portrait|heatOverride|jpeg|data:image/,
  )
  const next = f.save({ ...first, title: 'Later', peopleGroup: 'family' })
  assert.deepEqual(f.photos([first]), {})
  assert.equal(f.photos([next])[first.id], picture)
  assert.throws(() => f.save({ ...first, portrait: null, heatOverride: 60 }), /write_conflict/)
  f.restart()
  assert.equal(f.photos([next])[first.id], picture)
  const replaced = f.save({ ...next, portrait: pixels(18) })
  assert.notEqual(f.photos([replaced])[first.id], picture)
  const near = f.save({ ...replaced, heatOverride: 100, portrait: null })
  assert.deepEqual(f.profiles()[first.id], { version: near.version, heat: 100, hasPhoto: false })
  assert.deepEqual(f.photos([near]), {})
  f.save({ ...near, heatOverride: null })
  assert.deepEqual(f.profiles(), {})
})
test('invalid photos or distance settings cannot partially overwrite a card or bypass the revision', (t) => {
  const f = fixture(t)
  const row = f.save({ title: 'Before', heatOverride: 30 })
  for (const heatOverride of [-1, 101, '0', false, 4.5, NaN])
    assert.throws(() => f.save({ ...row, title: 'Overwrite', heatOverride }), /invalid_distance/)
  for (const payload of [{ id: row.id }, { id: row.id, version: 99 }, { id: 'missing', version: 1 }])
    assert.throws(() => f.save(payload), /write_conflict/)
  assert.throws(() => f.save({ ...row, title: 'Overwrite', portrait: 'not a bitmap' }), /invalid_portrait/)
  assert.deepEqual(f.db.get('memory', row.id), row)
  assert.equal(f.profiles()[row.id].heat, 30)
})
test('frozen profiles are hidden, category change and deletion clear the local thumbnail', (t) => {
  const f = fixture(t)
  const card = f.save({ title: 'Private', portrait: pixels(), heatOverride: 10 })
  const frozen = f.db.memory({ ...card, frozen: true })
  assert.deepEqual(f.profiles(), {})
  assert.deepEqual(f.photos([card, frozen]), {})
  const restored = f.db.memory({ ...frozen, frozen: false })
  assert.ok(f.photos([restored])[card.id])
  const recategorized = f.db.memory({ ...restored, category: 'knowledge' })
  f.db.memory({ ...recategorized, category: 'people' })
  assert.deepEqual(f.profiles(), {})
  const second = f.save({ title: 'To remove', portrait: pixels(), heatOverride: 66 })
  f.db.atomic(() => f.db.unlink(second.id))
  assert.equal(f.db.q('SELECT count(*) n FROM people_profiles').get().n, 0)
})
test('merges preserve one portrait and the survivor distance, distinct photos abort all link changes', (t) => {
  const f = fixture(t)
  const keep = f.save({ title: 'A', heatOverride: 0 })
  const drop = f.save({ title: 'B', portrait: pixels(), heatOverride: 55 })
  const photo = f.photos([drop])[drop.id]
  const merged = f.merge(keep, drop)
  assert.deepEqual(f.profiles()[keep.id], { version: merged.version, heat: 0, hasPhoto: true })
  assert.equal(f.photos([merged])[keep.id], photo)
  const other = f.save({ title: 'C', portrait: pixels(99) })
  const linked = f.db.memory({ title: 'Note', links: [other.id] })
  assert.throws(() => f.merge(merged, other), /different_portraits/)
  assert.deepEqual(f.db.get('memory', linked.id), linked)
  assert.equal(Object.keys(f.photos([merged, other])).length, 2)
})
test('real Life and phone APIs exclude local profile metadata even when a contact is public', async (t) => {
  const { life, request } = setup(t)
  const row = await life.handle('memory.people.save', {
    category: 'people',
    title: 'Public',
    heatOverride: 58,
  })
  assert.equal((await life.handle('memory.contacts', { id: row.id })).heat, 58)
  assert.deepEqual(await life.handle('people.activity'), {})
  const snapshot = await request('sync.snapshot')
  const memory = snapshot.memories.find((r) => r.id === row.id)
  assert.ok(memory)
  const tools = life.tools('all', true)
  const model = await tools.onTool('memory_lookup', { id: row.id })
  assert.doesNotMatch(
    JSON.stringify([row, memory, model]),
    /heatOverride|portrait|heat"|hasPhoto|people_profiles/i,
  )
  await request(
    'memory.update',
    { memory_id: row.id, patch: { title: 'Phone edit' } },
    { base_rev: memory.rev },
  )
  await assert.rejects(life.handle('memory.people.save', { ...row, heatOverride: 89 }), /write_conflict/)
  assert.equal((await life.handle('people.profiles'))[row.id].heat, 58)
})
test('ten thousand cards return sparse descriptors and at most 24 requested thumbnails', (t) => {
  const f = fixture(t)
  const visible = []
  f.db.atomic(() => {
    for (let i = 0; i < 10000; i++) f.db.memory({ category: 'people', title: 'Profile ' + i })
    for (let i = 0; i < 25; i++) visible.push(f.save({ title: 'Sample ' + i, portrait: pixels() }))
  })
  assert.equal(Object.keys(f.profiles()).length, 25)
  assert.ok(JSON.stringify(f.profiles()).length < 4000)
  assert.equal(Object.keys(f.photos(visible.slice(0, 24))).length, 24)
  assert.throws(() => f.photos(visible), /invalid_page/)
  assert.throws(() => f.photos([{ id: visible[0].id }]), /invalid_page/)
})

test('manual distance suppresses Feishu counting and returning to automatic still requires permission', async (t) => {
  const { createConnectors } = require('../desktop/connectors.cjs')
  const { createLife } = require('../desktop/life.cjs')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'people-manual-'))
  const connectors = createConnectors({ root, sandbox: true, getSecret: () => null, setSecret: () => {} })
  const life = createLife({ root, connectors, sandbox: true, autoTick: false, agents: {} })
  t.after(() => {
    life.dispose()
    connectors.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10 })
  })
  const rpc = life.handle
  const { id: account } = await connectors.handle('connect', { source: 'feishu', interval: 0 })
  const [{ snapshot }] = await rpc('people.accounts')
  const { items, revision } = await rpc('people.preview', { account, snapshot })
  await rpc('people.import', { account, snapshot, revision, group: 'friends', keys: [items[0].key] })
  const [first] = (await rpc('memory.list', { scope: 'all' })).items
  assert.equal((await rpc('people.activity'))[first.id], 1)
  const manual = await rpc('memory.people.save', { ...first, heatOverride: 0 })
  assert.deepEqual(await rpc('people.activity'), {})
  assert.deepEqual(await rpc('memory.contacts', { id: first.id }), {
    source: 'manual',
    heat: 0,
    days: [],
    total: null,
  })
  await connectors.handle('update', { id: account, enabled: false })
  await rpc('memory.people.save', { ...manual, heatOverride: null, peopleGroup: 'family' })
  assert.deepEqual(await rpc('people.activity'), {})
  assert.equal((await rpc('memory.contacts', { id: first.id })).total, null)
  await connectors.handle('update', { id: account, enabled: true })
  assert.equal((await rpc('people.activity'))[first.id], 1)
  assert.equal((await rpc('memory.list', { scope: 'all' })).items[0].peopleGroup, 'family')
})
