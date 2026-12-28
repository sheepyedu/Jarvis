'use strict'
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const assert = require('node:assert/strict')
const { test } = require('node:test')
const { cases, serve, build, verify } = require('./phone-core.cjs')
if (process.platform === 'darwin')
  test(
    'iOS Swift application core → Windows phone service over URLSession WebSocket',
    { timeout: 210000 },
    async (t) => {
      const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'swift-business-'))
      t.after(() => fs.rmSync(root, { recursive: true, force: true }))
      const binary = build(root)
      const phone = await serve(t)
      const { uri } = await phone.handle('pair')
      const reports = await verify(binary, uri)
      for (const name of cases) await t.test(name, () => assert.equal(reports.get(name), 'pass'))
      assert.equal((await phone.handle('status')).devices.length, 1)
    },
  )

// These assertions also run on Windows without a Swift toolchain.
const { setup, waitFor } = require('./phone-support.cjs')
test('public memory revisions do not mark the whole iOS offline index as private', async (t) => {
  const { request, store } = setup(t)
  const row = await request('memory.create', { title: 'visible', body: 'public' })
  const snapshot = await request('sync.snapshot')
  const card = snapshot.memories.find((r) => r.id === row.id)
  assert.equal(card.is_private, false)
  assert.equal(Object.hasOwn(card.field_revs, 'is_private'), false)
  assert.equal(store.get('mobile.revisions')['memory/' + row.id].field_revs.is_private, row.rev)
  await assert.rejects(
    request('memory.update', { memory_id: row.id, patch: { is_private: true } }, { base_rev: row.rev }),
    /private_locked/,
  )
})
test('Work hydration before a gate does not use up the sequence number of the pending reply', async (t) => {
  const { request, chats } = setup(t)
  const { session_id } = await request('work.launch', {
    agent: 'codex',
    prompt: '模拟提问',
    access: 'readOnly',
    memory_scope: 'off',
  })
  await waitFor(() => chats.running.get(session_id)?.m.question)
  const {
    work_sessions: [row],
  } = await request('work.list')
  const open = await request('work.stream', { session_id, direction: 'hydrate', seq: 0, limit: 60 })
  await request('work.answer_gate', { session_id, gate_id: row.gates[0].id, choice: '继续' })
  await waitFor(() => chats.running.size === 0)
  const completed = await request('work.stream', { session_id, direction: 'after', seq: open.latest_seq })
  assert.ok(Date.parse(row.started_at))
  assert.equal(row.last_seq, 1)
  assert.deepEqual(
    open.lines.map((line) => line.seq),
    [1],
  )
  assert.deepEqual(
    completed.lines.map((line) => line.seq),
    [2],
  )
  assert.match(completed.lines[0].text, /选择：继续/)
})
test('voice allocates an isolated chat for a client temporary UUID and cannot attach to Work', async (t) => {
  const { services, store, chats } = setup(t)
  const { createVoiceSessions } = require('../desktop/phone-voice.cjs')
  const { randomUUID } = require('node:crypto')
  const voice = createVoiceSessions({
    ...services,
    send() {},
    deviceFor: () => true,
    getVoice: () => ({ openMobile: async () => ({ close() {}, write() {} }) }),
  })
  t.after(() => voice.close())
  const peer = { deviceId: randomUUID() }
  const temporary = randomUUID()
  const a = voice.start(peer, { chat_id: temporary, sample_rate: 16000, engine: 'local' })
  assert.notEqual(a.chat_id, temporary)
  const created = store.chat(a.chat_id)
  assert.equal(created.scope, 'none')
  assert.equal(created.mobile, true)
  assert.equal(created.access, 'read')
  voice.close(peer)
  assert.equal(voice.start(peer, { chat_id: a.chat_id }).chat_id, a.chat_id)
  voice.close(peer)
  const work = chats.create({ work: true })
  assert.throws(() => voice.start(peer, { chat_id: work.id }), /invalid_access/)
  assert.equal(store.list().length, 2)
})
