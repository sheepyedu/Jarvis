'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
const { createConnectors, visibilityReader } = require('../desktop/connectors.cjs')
const { createLife } = require('../desktop/life.cjs')
const { localDay } = require('../desktop/life-store.cjs')
const { DatabaseSync } = require('node:sqlite')
const day = '2026-12-20',
  now = () => localDay(day) + 120000
const sample = (id, p = {}) => ({
  id,
  title: 'Fixture ' + id,
  body: 'Original ' + id,
  updated: now() - 1000,
  isPrivate: false,
  ...p,
})

async function fixture(t, source = 'codex') {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'qa-h-reclassify-'))
  let rows = [sample('A'), sample('B')],
    life,
    connectors,
    account,
    attempts = 0
  let onComplete
  function restart() {
    life?.dispose()
    connectors?.dispose()
    connectors = createConnectors({
      root,
      sandbox: true,
      now,
      getSecret: () => null,
      setSecret: () => {},
      testAdapter: async () => ({ identity: 'sample', records: rows }),
    })
    life = createLife({
      root,
      connectors,
      sandbox: true,
      autoTick: false,
      now,
      agents: {
        cancel() {},
        async run(o) {
          if (!o.dynamicTools.some((x) => x.name === 'report_read')) {
            for (const step of o.script) if (step.tool) await o.onTool(step.tool, step.arguments)
            return {}
          }
          attempts++
          await o.onTool('memory_lookup', {})
          await o.onTool('todo_lookup', {})
          const entries = (await o.onTool('timeline_search', {})).items
          const body = entries.map((e) => e.body).join(' / ')
          await o.onTool('dream_complete', {
            summary: 'Synthetic report',
            sections: [{ heading: 'Sample', body, refs: entries.map((e) => e.id) }],
          })
          if (onComplete) await onComplete()
          return {}
        },
      },
    })
  }
  restart()
  t.after(() => {
    life.dispose()
    connectors.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  })
  const rpc = (method, p) => life.handle(method, p)
  const call = (method, p) => connectors.handle(method, p)
  const sync = async (next) => {
    rows = next
    if (source === 'jarvis') {
      for (const row of rows) await call('activity', row)
    } else if (account) await call('sync', { id: account })
    else account = (await call('connect', { source, interval: 0 })).id
  }
  await sync(rows)
  const report = () => rpc('dream.run', { report: true, kind: 'daily', day, wait: true })
  return {
    rpc,
    call,
    sync,
    restart,
    root,
    report,
    sign: () => connectors.visibility([source]),
    forget: (ids) => connectors.forgetActivity(ids),
    setup: () => rpc('dream.first', { confirm: true, wait: true, sources: [source] }),
    async interrupted() {
      onComplete = async () => {
        throw Error('offline')
      }
      await assert.rejects(report(), /provider_offline/)
      onComplete = null
    },
    onComplete: (fn) => {
      onComplete = fn
    },
    resume: () => rpc('dream.run', { wait: true }),
    published: async () => (await rpc('review.get', { day, cacheOnly: true })).reports,
    attempts: () => attempts,
  }
}

for (const source of ['codex', 'jarvis']) {
  for (const change of ['private', 'body', 'withdraw']) {
    test(source + ' ' + change + ' invalidates a saved report receipt across restart', async (t) => {
      const f = await fixture(t, source)
      await f.setup()
      await f.interrupted()
      const original = f.sign()
      if (change === 'withdraw' && source === 'jarvis') f.forget(['A'])
      else
        await f.sync([
          sample('B'),
          ...(change === 'withdraw'
            ? []
            : [sample('A', change === 'private' ? { isPrivate: true } : { body: 'Updated' })]),
        ])
      assert.notEqual(f.sign(), original)
      const readonly = new DatabaseSync(path.join(f.root, 'connector-store.sqlite3'), { readOnly: true })
      try {
        assert.equal(visibilityReader(readonly)([source]), f.sign())
      } finally {
        readonly.close()
      }
      f.restart()
      await assert.rejects(f.resume(), /unverified_source/)
      assert.deepEqual(await f.published(), [])
      const fresh = await f.resume()
      assert.equal(f.attempts(), 2)
      assert.equal(fresh.version, 1)
      const [report] = await f.published()
      if (change === 'private') assert.equal(report.isPrivate, true)
      else assert.doesNotMatch(report.body, /Original A/)
    })
  }
  test(source + ' pure append or identical delivery preserves in-progress receipts', async (t) => {
    const f = await fixture(t, source)
    await f.setup()
    await f.interrupted()
    const before = f.sign()
    await f.sync([sample('A'), sample('B'), sample('New', { isPrivate: true })])
    assert.equal(f.sign(), before)
    f.restart()
    const report = await f.resume()
    assert.equal(report.version, 1)
    assert.equal(report.trace.at(-1).resumedReceipt, true)
    assert.equal(f.attempts(), 1)
    assert.equal((await f.published()).length, 1)
  })
}
test('private replacement while the report is active blocks the final commit', async (t) => {
  const f = await fixture(t)
  await f.setup()
  f.onComplete(() => f.sync([sample('A', { isPrivate: true }), sample('B')]))
  await assert.rejects(f.report(), /unverified_source/)
  assert.deepEqual(await f.published(), [])
})
test('compare only the last published revision across batches and ignore clock-only movement', async (t) => {
  const f = await fixture(t)
  const before = f.sign()
  const append = Array.from({ length: 2500 }, (_, i) => sample('extra-' + i))
  await f.sync([
    sample('A', { isPrivate: true }),
    sample('B'),
    ...append,
    sample('A', { updated: now() - 12 }),
  ])
  assert.equal(f.sign(), before)
  await f.sync([sample('A'), sample('B'), ...append, sample('A', { updated: now() - 11, isPrivate: true })])
  assert.notEqual(f.sign(), before)
  const latest = f.sign()
  await f.sync([sample('A', { isPrivate: true }), sample('B'), ...append])
  assert.equal(f.sign(), latest)
  await f.sync([sample('A', { isPrivate: true }), sample('B', { title: 'Changed' }), ...append])
  assert.notEqual(f.sign(), latest)
})

test('a published review stays local after reclassification, even before another report refresh', async (t) => {
  const f = await fixture(t)
  await f.setup()
  const run = await f.report()
  const mobile = async () => (await f.rpc('review.get', { day, cacheOnly: true, mobile: true })).reports
  assert.equal((await mobile()).length, 1)
  assert.equal((await f.rpc('dream.runs', { limit: 1, mobile: true }))[0].id, run.id)
  await f.sync([sample('A'), sample('B'), sample('extra')])
  assert.equal((await mobile()).length, 1)
  await f.sync([sample('A', { isPrivate: true }), sample('B'), sample('extra')])
  assert.deepEqual(await mobile(), [])
  assert.deepEqual(await f.rpc('dream.runs', { limit: 1, mobile: true }), [])
  assert.equal((await f.published())[0].version, 1)
  assert.equal((await f.rpc('dream.archive', { id: run.id, kind: 'review' })).version, 1)
  f.restart()
  assert.deepEqual(await mobile(), [])
})
for (const source of ['codex', 'jarvis']) {
  test(
    source + ' one private replacement does not replay unchanged history after a cache clear and restart',
    async (t) => {
      const f = await fixture(t, source)
      await f.setup()
      await f.sync([sample('A', { isPrivate: true }), sample('B')])
      const visible = await f.rpc('event.list', { limit: 100 })
      assert.equal(visible.total, 0)
      f.restart()
      const run = await f.resume()
      assert.equal(run.count, 1)
      assert(run.isPrivate)
      assert.equal((await f.resume()).total, 0)
    },
  )
}
test('deleting one source item does not replay the others, newly appended history still runs', async (t) => {
  const f = await fixture(t)
  await f.setup()
  await f.sync([sample('A'), sample('C')])
  assert.equal((await f.resume()).count, 1)
  await f.sync([sample('A')])
  assert.equal((await f.resume()).total, 0)
  assert.equal((await f.rpc('event.list')).total, 1)
})
test('a grant change between cache flush and refresh cannot inherit the old completion ledger', async (t) => {
  const f = await fixture(t)
  await f.setup()
  await f.sync([sample('A', { body: 'Changed' }), sample('B')])
  assert.equal((await f.rpc('event.list')).total, 0)
  const { id } = (await f.call('list', {})).accounts.find((a) => a.source === 'codex')
  for (const enabled of [false, true]) await f.call('update', { id, enabled })
  f.restart()
  assert.equal((await f.resume()).count, 2)
  assert.equal((await f.resume()).total, 0)
})
async function restoreGrant(f) {
  const { id } = (await f.call('list', {})).accounts.find((a) => a.source === 'codex')
  for (const enabled of [false, true]) await f.call('update', { id, enabled })
}
test('a reversible toggle between reads invalidates in-flight receipts and the old evidence cache', async (t) => {
  const f = await fixture(t)
  await f.setup()
  await f.interrupted()
  const before = f.sign()
  await restoreGrant(f)
  assert.equal(before, f.sign())
  f.restart()
  assert.equal((await f.rpc('event.list')).total, 0)
  await assert.rejects(f.resume(), /unverified_source/)
  assert.equal((await f.resume()).version, 1)
  assert.equal(f.attempts(), 2)
})
test('mobile report cannot outlive a disable and restore between requests', async (t) => {
  const f = await fixture(t)
  await f.setup()
  await f.report()
  const mobile = async () => (await f.rpc('review.get', { day, cacheOnly: true, mobile: true })).reports
  assert.equal((await mobile()).length, 1)
  await restoreGrant(f)
  assert.deepEqual(await mobile(), [])
})
