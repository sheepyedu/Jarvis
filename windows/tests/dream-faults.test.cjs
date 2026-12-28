'use strict'
const assert = require('node:assert/strict')
const history = require('../desktop/life-history.cjs')
const { test } = require('node:test'),
  { createStore, localDay } = require('../desktop/life-store.cjs'),
  { createDream } = require('../desktop/life-dream.cjs'),
  { mkdtempSync, rmSync } = require('node:fs'),
  { join } = require('node:path'),
  { tmpdir } = require('node:os')
const T = localDay('2026-12-24') + 11 * 3600000
function synthetic(t, sources = ['first', 'second']) {
  const root = mkdtempSync(join(process.env.JARVIS_TEST_ROOT || tmpdir(), 'history-handoff-')),
    f = { at: T, access: true, seen: [], calls: 0, notices: [], names: sources }
  const settings = {
    root,
    sandbox: true,
    now: () => f.at,
    emit() {},
    change() {},
    notify(v) {
      f.notices.push(v)
    },
    connectors: {
      visibility: (keys) => keys.map((k) => (k === 'first' ? f.access : true)).join('/'),
      handle: async (method, p) => {
        if (f.connector) await f.connector(method, p)
        if (method === 'list')
          return {
            accounts: sources.map((source) => ({
              id: 'fake-' + source,
              source,
              enabled: source !== 'first' || f.access,
              lastSync: 1,
              count: 1,
            })),
          }
        return {
          total: 1,
          records: [
            {
              source: p.source,
              id: 'sample',
              title: 'synthetic ' + p.source,
              body: 'synthetic ' + p.source,
              at: T - (p.source === 'first' ? 1 : 2),
            },
          ],
        }
      },
    },
    agents: {
      cancel() {},
      run: async (o) => {
        f.calls++
        if (f.agent) return f.agent(o)
        return f.sim(o)
      },
    },
  }
  f.sim = async (o) => {
    for (const s of o.script || [])
      if (s.tool) {
        const resp = await o.onTool(s.tool, s.arguments)
        if (s.tool === 'timeline_search') f.seen.push(resp.items.map((i) => i.source))
      }
    return { usage: { inputTokens: 100, outputTokens: 10 } }
  }
  f.open = () => {
    f.db = createStore(root, settings.now)
    f.d = createDream({ ...settings, db: f.db })
  }
  f.open()
  f.restart = () => {
    f.d.dispose()
    f.db.db.close()
    f.open()
  }
  f.first = () => f.d.first({ wait: true, confirm: true, sources })
  f.report = (kind = 'daily', day = '2026-12-24') => f.d.launch({ report: true, kind, day }, true)
  t.after(() => {
    f.d.dispose()
    f.db.db.close()
    rmSync(root, { force: true, recursive: true, maxRetries: 5 })
  })
  return f
}
test('revoking a previous source during the next source read prevents model access', async (t) => {
  const f = synthetic(t)
  f.connector = async (name, p) => {
    if (name === 'records' && p.source === 'second') f.access = false
  }
  await assert.rejects(f.first(), /unverified_source/)
  assert.equal(f.calls, 0)
  assert.equal(f.db.timeline({ sources: ['first'] }).total, 0)
  assert.equal(f.d.state().resume, null)
  assert.equal(f.d.state().cursor, null)
  f.restart()
  f.at = f.d.state().retry.next
  await f.d.tick()
  assert.deepEqual(f.seen, [['second'], ['second']])
  assert.equal(f.db.rows('run').length, 1)
})
test('job creation cannot replace the scan permission receipt with a later version', async (t) => {
  const f = synthetic(t, ['first'])
  const put = f.db.put
  f.db.put = (kind, id, row) => {
    if (kind === 'config' && row.lastScan) f.access = false
    return put(kind, id, row)
  }
  await assert.rejects(f.first(), /unverified_source/)
  assert.equal(f.calls, 0)
  assert.equal(f.db.timeline({ sources: ['first'] }).total, 0)
  assert.equal(f.d.state().resume, null)
})
test('review heatmap does not publish revoked counts on a failed multi-source refresh', async (t) => {
  const f = synthetic(t)
  f.d.config({ reviewSources: f.names })
  f.connector = async (name, p) => {
    if (name === 'records' && p.source === 'second') {
      f.access = false
      throw Error('unavailable')
    }
  }
  const review = await f.d.review({ day: '2026-12-24', refresh: true })
  assert.equal(review.warning, 'source_unavailable')
  assert.equal(review.bySource.first, undefined)
  assert.equal(f.db.timeline({ sources: ['first'] }).total, 0)
})
test('post-commit notification storage failure does not reissue a report after restart', async (t) => {
  const f = synthetic(t, ['first'])
  await f.first()
  f.at += 3600000
  f.db.put('notice', 'test', {
    id: 'test',
    title: 'synthetic',
    at: f.at,
    notified: false,
    read: false,
    type: 'complete',
  })
  f.db.db.exec(
    `CREATE TEMP TRIGGER sim BEFORE INSERT ON objects WHEN NEW.kind='notice' AND json_extract(NEW.payload,'$.notified')>0 BEGIN SELECT RAISE(ABORT,'storage_error'); END;`,
  )
  const run = await f.report()
  assert.equal(run.stage, 'daily')
  assert.equal(f.d.state().retry, null)
  assert.equal(f.d.state().pending, null)
  assert.equal(f.db.rows('attempt').length, 0)
  assert.equal(f.db.get('notice', 'test').notified, false)
  f.restart()
  f.at += 2 * 60000
  await f.d.tick()
  assert.equal(f.db.rows('edition:daily:2026-12-24').length, 1)
  assert.equal(f.calls, 3)
  assert.equal(f.notices.length, 2)
})
test('a failed commit retries with its receipt and never runs the model twice', async (t) => {
  const f = synthetic(t, ['first'])
  await f.first()
  f.db.db.exec(
    `CREATE TEMP TRIGGER sim BEFORE INSERT ON objects WHEN NEW.kind='run' BEGIN SELECT RAISE(ABORT,'synthetic write failure'); END;`,
  )
  await assert.rejects(f.report(), /storage_error/)
  assert.equal(f.db.rows('edition:daily:2026-12-24').length, 0)
  const [attempt] = f.db.rows('attempt')
  assert.equal(attempt.code, 'storage_error')
  assert.doesNotMatch(JSON.stringify(attempt), /synthetic write failure/)
  f.restart()
  f.at = f.d.state().retry.next
  await f.d.tick()
  const run = f.db.rows('run')[0]
  assert.equal(run.trace[0].resumedReceipt, true)
  assert.equal(f.db.rows('edition:daily:2026-12-24').length, 1)
  assert.equal(f.calls, 3)
  assert.equal(run.resumed, 1)
})
for (const kind of ['daily', 'weekly', 'monthly'])
  test('reject a future ' + kind + ' before persisting an intent', async (t) => {
    const f = synthetic(t, ['first'])
    await f.first()
    assert.throws(() => f.report(kind, '2027-01-19'), /invalid_day/)
    assert.equal(f.d.state().pending, null)
    assert.equal(f.db.rows('attempt').length, 0)
    assert.equal(f.calls, 2)
  })
test('a month ending today can be published after the configured report hour', async (t) => {
  const f = synthetic(t, ['first'])
  f.at = localDay('2026-12-31') + 22.5 * 3600000
  await f.first()
  for (let i = 0; i < 4; i++) await f.d.tick()
  assert.equal(f.db.rows('edition:monthly:2026-12-01').length, 1)
})
test('pausing persists across restart and fences the previous provider callback', async (t) => {
  const f = synthetic(t, ['first'])
  f.agent = async (o) => {
    f.d.pause(true)
    return f.sim(o)
  }
  await f.first()
  assert.equal(f.db.rows('run').length, 0)
  f.agent = null
  f.restart()
  await f.d.tick()
  assert.equal(f.calls, 1)
  f.d.pause(false)
  await f.d.tick()
  assert.equal(f.calls, 3)
  assert.equal(f.db.rows('run').length, 1)
})
test('history honours valid offsets inside the final page', (t) => {
  const { db } = synthetic(t)
  for (let i = 0; i < 23; i++)
    db.put('run', String(i), { id: i, created: [], updated: [], skipped: [], trace: [] })
  const page = history.page(db, { offset: 22, limit: 20 })
  assert.equal(page.offset, 22)
  assert.deepEqual(
    page.items.map((r) => r.id),
    [0],
  )
})
