'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { createLife } = require('../desktop/life.cjs')
const { localDay, dayKey } = require('../desktop/life-store.cjs')
const { backgroundCandidate, evening } = require('../desktop/life-queue.cjs')
const { providerFailure } = require('../desktop/agents-forms.cjs')
const now = localDay('2026-12-21') + 11 * 3600000
function fixture(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'journey-'))
  const state = { at: now, interrupt: false, rev: 1, calls: [], notifications: [], events: [] }
  const options = {
    root,
    sandbox: true,
    autoTick: false,
    now: () => state.at,
    emit: (name, p) => state.events.push([name, p]),
    notify: (r) => state.notifications.push(r),
    connectors: {
      handle: async (method) => {
        if (state.interrupt) throw Error('PRIVATE_STRING')
        if (method === 'list')
          return {
            accounts: [{ id: 'fake', source: 'jarvis', enabled: true, lastSync: state.rev, count: 1 }],
          }
        return {
          total: 1,
          records: [
            { id: 'sample', at: now - 1, source: 'jarvis', title: 'PRIVATE_TITLE', body: 'PRIVATE_STRING' },
          ],
        }
      },
    },
    agents: {
      run: async (o) => {
        state.calls.push(o)
        if (state.run) return state.run(o)
        return simulate(o)
      },
      cancel() {},
    },
  }
  async function simulate(o) {
    for (const step of o.script || []) if (step.tool) await o.onTool(step.tool, step.arguments)
    return { usage: { input_tokens: 20, output_tokens: 13, extraneous: 'PRIVATE_STRING' } }
  }
  let life = createLife(options)
  const rpc = (m, p) => life.handle(m, p)
  Object.assign(state, {
    rpc,
    simulate,
    first: () => rpc('dream.first', { wait: true, confirm: true, sources: ['jarvis'] }),
    resume: () => rpc('dream.run', { wait: true }),
    report: (kind, day) => rpc('dream.run', { wait: true, report: true, kind, day }),
    restart: () => {
      life.dispose()
      life = createLife(options)
    },
    tick: async () => {
      await life.tick()
      for (let i = 0; i < 100 && (await rpc('dream.state')).running; i++)
        await new Promise((r) => setImmediate(r))
    },
  })
  t.after(async () => {
    life.dispose()
    await fs.promises.rm(root, { force: true, recursive: true, maxRetries: 5 })
  })
  return state
}
for (const kind of ['weekly', 'monthly', 'daily']) {
  test(kind + ' survives scan failure, midnight, and restart without running an increment', async (t) => {
    const f = fixture(t)
    await f.first()
    const day = '2026-11-24'
    f.interrupt = true
    await assert.rejects(f.report(kind, day), /source_unavailable/)
    f.restart()
    f.interrupt = false
    f.at += 86400000
    await f.tick()
    assert.equal((await f.rpc('dream.runs'))[0].stage, kind)
    assert.ok((await f.rpc('review.get', { day, cacheOnly: true })).reports.some((r) => r.kind === kind))
    const s = await f.rpc('dream.state')
    assert.equal(s.retry, null)
    assert.equal(s.cursor, now)
  })
}
test('an invalid report request cannot poison a healthy scheduler', async (t) => {
  const f = fixture(t)
  await f.first()
  await assert.rejects(f.report('weekly', '2026-02-30'), /invalid_day/)
  assert.equal((await f.rpc('dream.state')).retry, null)
  assert.equal((await f.rpc('dream.attempts')).length, 0)
})
test('abandoning a failed report before indexing removes that precise pending request', async (t) => {
  const f = fixture(t)
  await f.first()
  f.interrupt = true
  await assert.rejects(f.report('weekly', '2026-11-02'), /source_unavailable/)
  f.interrupt = false
  await f.rpc('dream.clearPending')
  const result = await f.resume()
  assert.equal(result.total, 0)
  assert.equal((await f.rpc('dream.runs')).length, 1)
})
test('midnight report hour never blocks the background queue all day', () => {
  const state = {
    reportHour: 0,
    interval: 120,
    next: now + 3600000,
    backlog: [{ key: '2026-11-01', arrived: now - 90000000 }],
  }
  assert.equal(evening(now, 0), false)
  assert.equal(evening(localDay(dayKey(now)) + 23 * 3600000 + 50 * 60000, 0), true)
  assert.equal(backgroundCandidate(state, now, 0)?.key, '2026-11-01')
})
test('terminal tool rejections and elapsed time are counted even before schema validation', async (t) => {
  const f = fixture(t)
  f.run = async (o) => {
    await assert.rejects(o.onTool('PRIVATE_MISSING', { secret: 'PRIVATE_UNKNOWN' }), /unknown_tool/)
    f.at += 100
    await assert.rejects(o.onTool('memory_create', { title: 'PRIVATE_STRING' }))
    f.at += 400
    throw Error('ECONNRESET PRIVATE_STRING')
  }
  await assert.rejects(f.first(), /provider_offline/)
  const [r] = await f.rpc('dream.attempts')
  assert.equal(r.calls, 2)
  assert.equal(r.elapsed, 500)
  assert.equal(r.rejected, 2)
  assert.equal(r.breakdown.unknown_tool.calls, 1)
  assert.equal(r.breakdown.memory_create.rejected, 1)
  assert.doesNotMatch(JSON.stringify(r), /PRIVATE_/)
})
test('quota resets from a structured failure control the precise next attempt without provider data', async (t) => {
  const f = fixture(t)
  const resets = Math.floor((now + 2 * 3600000) / 1000)
  const error = providerFailure({ type: 'usage_limit_reached', resets_at: resets, message: 'PRIVATE_STRING' })
  f.run = async () => {
    throw error
  }
  await assert.rejects(f.first(), /quota_exhausted/)
  f.restart()
  const s = await f.rpc('dream.state')
  assert.equal(s.retry.next, resets * 1000 + 5000)
  assert.doesNotMatch(JSON.stringify(s.retry), /PRIVATE_/)
  f.run = null
  f.at = s.retry.next - 1
  await f.tick()
  assert.equal(f.calls.length, 1)
  f.at++
  await f.tick()
  assert.equal(f.calls.length, 3)
  assert.equal((await f.rpc('dream.state')).retry, null)
  assert.equal((await f.rpc('dream.runs'))[0].resumed, 1)
})
for (const seconds of [-30, 0, 9 * 86400, Infinity])
  test('quota reset fallback ' + seconds, async (t) => {
    const f = fixture(t)
    f.run = async () => {
      throw providerFailure({ code: 'insufficient_quota', resets_at: now / 1000 + seconds })
    }
    await assert.rejects(f.first(), /quota_exhausted/)
    assert.equal((await f.rpc('dream.state')).retry.next, now + 900000)
  })
test('compact history pages are stable across ties and include every old run and interrupted attempt', async (t) => {
  const { createStore } = require('../desktop/life-store.cjs')
  const history = require('../desktop/life-history.cjs')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'history-'))
  const db = createStore(root, () => now)
  t.after(() => {
    db.db.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 5 })
  })
  db.atomic(() => {
    for (let i = 0; i < 1207; i++) {
      const id = String(i)
      db.put('run', id, {
        id,
        trace: [{ calls: ['memory_list'], usage: { totalTokens: 20, prompt: 'PRIVATE' } }],
        created: [1],
        updated: [1, 2],
        skipped: [],
        sources: ['codex'],
      })
      if (i < 107) db.put('attempt', id, { id, code: 'quota_exhausted' })
    }
  })
  for (const failed of [false, true]) {
    const result = []
    let offset = 0
    do {
      const data = history.page(db, { failed, offset })
      assert.ok(data.items.length <= 20)
      assert.doesNotMatch(JSON.stringify(data), /calls|PRIVATE|memory_list|trace/)
      result.push(...data.items.map((r) => r.id))
      offset = data.next
    } while (offset !== null)
    assert.deepEqual(
      result,
      Array.from({ length: failed ? 107 : 1207 }, (_, i) => String(result.length - 1 - i)),
    )
  }
  const page = history.page(db, { offset: 999999 })
  assert.equal(page.offset, 1200)
  assert.equal(page.items[0].changed, 2)
  assert.throws(() => history.page(db, { offset: -1 }), /invalid_page/)
  assert.throws(() => history.page(db, { limit: 200 }), /invalid_page/)
  assert.throws(() => history.detail(db, { id: 'missing' }), /run_missing/)
  const d = history.detail(db, { id: '1' })
  assert.deepEqual(d.trace[0].usage, { total_tokens: 20 })
  assert.deepEqual(d.sources, [{ source: 'codex' }])
})
test('saved details carry only allowlisted counters and preserve pre- and post-run counts', async (t) => {
  const f = fixture(t)
  await f.first()
  const summary = await f.rpc('dream.history')
  assert.equal(summary.items.length, 1)
  const detail = await f.rpc('dream.detail', { id: summary.items[0].id })
  assert.equal(detail.trace.length, 2)
  assert.equal(detail.before.memory, 0)
  assert.equal(detail.after.memory, summary.items[0].added)
  assert.ok(detail.sources.some((s) => s.source === 'jarvis' && s.count === 1))
  assert.doesNotMatch(JSON.stringify(detail), /PRIVATE_|extraneous/)
  for (const phase of detail.trace) {
    assert.equal(phase.usage.input_tokens, 20)
    assert.equal(
      phase.calls.length,
      Object.values(phase.breakdown).reduce((n, x) => n + x.calls, 0),
    )
  }
})
