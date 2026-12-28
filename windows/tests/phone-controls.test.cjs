'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const { setup, waitFor } = require('./phone-support.cjs')
const { createSync } = require('../desktop/phone-sync.cjs')
const { providerFailure } = require('../desktop/agents-forms.cjs')

for (const op of ['work.stop', 'chat.stop', 'work.steer', 'chat.steer']) {
  const work = op.startsWith('work.')
  const control = async (t, verify) => {
    const h = setup(t),
      c = h.chats.create({ work, mobile: !work, scope: 'none' })
    const turn = () => ({ c, m: { id: randomUUID(), at: Date.now() - 250 } })
    const set = () => {
      const row = turn()
      h.chats.running.set(c.id, row)
      return row.m
    }
    const calls = []
    h.chats.handle = async (method, p) => {
      calls.push({ method, ...p })
      return true
    }
    const body = {
      [work ? 'session_id' : 'chat_id']: c.id,
      ...(op.endsWith('steer') ? { text: 'guide' } : {}),
    }
    const m = set()
    try {
      await verify({
        h,
        c,
        m,
        set,
        body,
        calls,
        ask: (patch = {}, opts = {}) => h.request(op, { ...body, ...patch }, opts),
      })
    } finally {
      h.chats.running.clear()
    }
  }
  test(op + ' checks explicit targets and preserves legacy controls without a timestamp', (t) =>
    control(t, async ({ h, m, calls, ask }) => {
      const s = await h.request('sync.snapshot')
      assert.equal((work ? s.work_sessions : s.chats)[0].run_id, m.id)
      for (const field of ['turn_id', 'run_id', 'expected_run_id', 'expectedTurnId']) {
        await assert.rejects(ask({ [field]: randomUUID() }), /invalid_revision/)
      }
      await assert.rejects(ask({ run_id: m.id }, { expected_run_id: randomUUID() }), /invalid_revision/)
      assert.equal(calls.length, 0)
      assert.equal((await ask()).accepted, true)
      assert.equal((await ask({ run_id: m.id.toUpperCase() })).accepted, true)
      assert.ok(calls.every((r) => r.id === m.id && r.method === op.split('.')[1]))
    }),
  )
  test(
    op + ' holds queued commands for the previous turn and consumes a new iOS confirmation exactly once',
    (t) =>
      control(t, async ({ h, m, calls, ask, set }) => {
        const op_id = randomUUID()
        const stale = await ask({}, { op_id, ts: m.at - 600000 })
        assert.equal(stale.needs_confirm, true)
        assert.equal(stale.accepted, false)
        assert.equal((await ask({ queued_at_ms: m.at - 1 }, { ts: Date.now() })).needs_confirm, true)
        assert.equal(calls.length, 0)
        assert.equal(h.store.get('mobile.receipts', []).length, 0)
        const confirmed = await ask({ confirmed: true }, { op_id, ts: Date.now() })
        assert.equal(confirmed.accepted, true)
        set()
        assert.equal((await ask({ confirmed: true }, { op_id, ts: Date.now() })).deduped, true)
        assert.equal(calls.length, 1)
        assert.equal(calls[0].id, m.id)
      }),
  )
  test(op + ' cannot jump to a replacement run while waiting for the operation queue', (t) =>
    control(t, async ({ h, ask, set, calls }) => {
      const result = ask()
      set()
      assert.equal((await result).needs_confirm, true)
      h.chats.running.clear()
      const idle = ask()
      const replacement = set()
      assert.equal((await idle).needs_confirm, true)
      assert.equal(calls.length, 0)
      replacement.at = Date.now() - 1000000
      assert.equal((await ask({}, { ts: Date.now() - 600000 })).accepted, true)
      const op_id = randomUUID()
      assert.equal((await ask({}, { op_id, run_id: replacement.id })).accepted, true)
      await assert.rejects(ask({}, { op_id, run_id: randomUUID() }), /invalid_op_id/)
    }),
  )
}
test('a stale request without an operation ID cannot interrupt the replacement desktop Work turn', async (t) => {
  const f = setup(t)
  const { session_id } = await f.request('work.launch', { agent: 'codex', prompt: 'first' })
  await waitFor(() => !f.chats.running.has(session_id))
  const old = f.store.history(session_id).at(-1)
  await f.chats.handle('send', { chatId: session_id, prompt: '模拟提问' })
  await waitFor(() => !!f.chats.running.get(session_id)?.m.question)
  const current = f.chats.running.get(session_id).m.id
  try {
    assert.equal(
      (await f.request('work.stop', { session_id }, { op_id: null, ts: Date.now() - 650000 })).needs_confirm,
      true,
    )
    await assert.rejects(f.request('work.stop', { session_id, run_id: old.id }), /invalid_revision/)
    assert.equal(f.chats.running.get(session_id).m.id, current)
    assert.equal((await f.request('work.stop', { session_id, run_id: current })).accepted, true)
    await waitFor(() => !f.chats.running.has(session_id))
    assert.equal((await f.request('work.stream', { session_id })).lines.at(-1).failure.code, 'cancelled')
  } finally {
    if (f.chats.running.has(session_id)) f.agents.cancel(current)
  }
})

for (const work of [true, false])
  for (const [code, err, content] of [
    [
      'quota_exhausted',
      providerFailure({ type: 'usage_limit_reached', message: 'PRIVATE_REASON' }),
      'partial output',
    ],
    ['provider_offline', Error('ECONNRESET PRIVATE_REASON'), ''],
    ['interrupted', Error('PRIVATE_REASON'), 'pending'],
  ]) {
    test(
      (work ? 'work' : 'chat') + ' reconnect preserves ' + code + ' without exposing diagnostics',
      async (t) => {
        const f = setup(t)
        let runs = 0
        f.agents.run = async (_opts, event) => {
          runs++
          if (content) event({ type: 'delta', text: content })
          throw err
        }
        const op = work ? 'work.launch' : 'chat.send'
        const payload = work ? { agent: 'codex', prompt: 'sample' } : { new_chat: true, text: 'sample' }
        const op_id = randomUUID()
        const reply = await f.request(op, payload, { op_id })
        const id = reply.chat_id || reply.session_id
        await waitFor(() => !f.chats.running.has(id))
        const desk = f.store.history(id).at(-1)
        assert.ok(desk.error)
        assert.equal(desk.content, content)
        const resumed = createSync(f.services)
        try {
          const peer = { deviceId: f.device.id, sid: randomUUID() }
          const read = (op, body = {}, options = {}) => resumed.request({ op, body, ...options }, peer)
          const snapshot = await read('sync.snapshot')
          const row = (work ? snapshot.work_sessions : snapshot.chats)[0]
          assert.equal(row.failure.code, code)
          assert.equal(row.running ?? row.live, false)
          const page = await read(work ? 'work.stream' : 'chat.get', reply)
          const item = (page.lines || page.entries).at(-1)
          assert.equal(item.failure.code, code)
          assert.equal(item.interrupted, true)
          assert.equal(item.id, desk.id)
          assert.match(item.text, /^\[.+ \/ .+\]/)
          assert.ok(item.text.endsWith(content))
          if (!work) {
            assert.equal(row.preview, item.text)
            assert.equal(f.events.find((x) => x.op === 'chat.done').body.failure.code, code)
          }
          assert.doesNotMatch(JSON.stringify([snapshot, page, f.events]), /PRIVATE_REASON/)
          assert.equal((await read(op, payload, { op_id })).deduped, true)
          assert.equal(runs, 1)
        } finally {
          resumed.dispose()
        }
      },
    )
  }
