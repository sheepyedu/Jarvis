'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { createLife } = require('../desktop/life.cjs')
const { localDay } = require('../desktop/life-store.cjs')
const { read, exportFile } = require('../desktop/life-archive.cjs')
const day = '2026-12-20'
const now = localDay(day) + 600000
async function setup(t, kind = 'daily') {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'editions-'))
  let life
  const status = {
    root,
    version: 1,
    access: 'same',
    kind,
    script: null,
    events: [1, 2].map((i) => ({
      source: 'jarvis',
      at: now - i,
      id: '' + i,
      body: 'PRIVATE_EVENT_' + i,
      title: 'Event ' + i,
      isPrivate: i === 2,
    })),
  }
  const deps = {
    root,
    sandbox: true,
    autoTick: false,
    now: () => now,
    connectors: {
      visibility: () => status.access,
      handle: async (m) =>
        m === 'list'
          ? {
              accounts: [
                {
                  id: 'qa',
                  source: 'jarvis',
                  error: status.outage ? 'timeout' : null,
                  enabled: true,
                  lastSync: status.version,
                  count: status.events.length,
                },
              ],
            }
          : { total: status.events.length, records: status.events },
    },
    agents: {
      cancel() {},
      async run(o) {
        const tools = o.dynamicTools.map((t) => t.name)
        if (!tools.includes('report_read')) {
          for (const step of o.script) if (step.tool) await o.onTool(step.tool, step.arguments)
          return {}
        }
        assert(
          !tools.includes('memory_save') &&
            !tools.includes('memory_create') &&
            !tools.includes('dream_batch'),
        )
        await o.onTool('memory_lookup', {})
        await o.onTool('todo_lookup', {})
        const entries = (await o.onTool('timeline_search', { limit: 100 })).items.sort((a, b) =>
          a.title.localeCompare(b.title),
        )
        const refs = entries.map((e) => e.id)
        const finish = (args) => o.onTool('dream_complete', { summary: 'Private review summary', ...args })
        if (status.script) await status.script({ o, refs, finish })
        else
          await finish({
            sections: refs.map((id, i) => ({
              heading: '主题 ' + i,
              body: 'PRIVATE_SECTION_' + i,
              refs: [id],
            })),
          })
        return { usage: { input_tokens: 14, output_tokens: 10, private: 'PRIVATE_USAGE' } }
      },
    },
  }
  const restart = () => {
    life?.dispose()
    life = createLife(deps)
  }
  restart()
  t.after(async () => {
    life.dispose()
    await fs.promises.rm(root, { force: true, recursive: true, maxRetries: 10 })
  })
  const rpc = (m, p = {}) => life.handle(m, p)
  Object.assign(status, {
    rpc,
    tick: () => life.tick(),
    restart,
    run: () => rpc('dream.run', { report: true, kind, day, wait: true }),
    peek: async () => (await rpc('review.get', { day, cacheOnly: true })).reports[0],
  })
  await rpc('dream.first', { confirm: true, wait: true, sources: ['jarvis'] })
  return status
}
for (const kind of ['daily', 'weekly', 'monthly'])
  test(kind + ' keeps only verified sections and opens the original edition after restart', async (t) => {
    const f = await setup(t, kind)
    const original = await f.run()
    assert((await f.peek()).isPrivate)
    f.events[1].body = 'revised'
    f.version++
    f.script = async ({ o, refs, finish }) => {
      await assert.rejects(finish({ sections: [{ keep: 0 }] }), /read_section_first/)
      const page = await o.onTool('report_read', {})
      assert.equal(page.version, 1)
      assert.equal(page.items[0].verified, true)
      assert.deepEqual(page.items[1], { index: 1, verified: false })
      assert.doesNotMatch(JSON.stringify(page), /PRIVATE_SECTION_1/)
      await assert.rejects(finish({ sections: [{ keep: 1 }] }), /read_section_first/)
      await assert.rejects(finish({ sections: [{ keep: 0 }, { keep: 0 }] }), /read_section_first/)
      await finish({
        sections: [{ keep: 0 }, { heading: 'Revised', body: 'Second review', refs: [refs[1]] }],
      })
    }
    const next = await f.run()
    f.restart()
    assert.equal((await f.peek()).version, 2)
    assert.deepEqual(
      next.sections.map((s) => s.reusedFrom),
      [1, undefined],
    )
    const old = await f.rpc('dream.archive', { id: original.id, kind: 'review' })
    const current = await f.rpc('dream.archive', { id: next.id, kind: 'review' })
    assert.equal(old.version, 1)
    assert.equal(current.version, 2)
    assert.match(old.body, /PRIVATE_SECTION_1/)
    assert.doesNotMatch(current.body, /PRIVATE_SECTION_1/)
    assert.match(current.body, /PRIVATE_SECTION_0/)
    assert.match(current.body, /Second review/)
    assert(!JSON.stringify(await f.peek()).includes('PRIVATE_EVENT_'))
    assert.deepEqual(await f.rpc('dream.export', { kind: 'review', id: original.id }), { saved: true })
    const dir = path.join(f.root, 'Exports')
    assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, fs.readdirSync(dir)[0]), 'utf8')), old)
  })
test('report MCP read access is re-evaluated on changes of account, filter and notebook', async (t) => {
  const f = await setup(t)
  await f.run()
  const blank = async ({ o, finish, refs }) => {
    assert.equal((await o.onTool('report_read', {})).total, 0)
    assert.doesNotMatch(o.prompt, /PRIVATE_SECTION_0/)
    await finish({ sections: [{ heading: 'New', body: 'new data', refs: [refs[0]] }] })
  }
  f.script = blank
  f.access = 'new'
  await f.run()
  await f.rpc('review.note', { day, body: 'I revised this note' })
  await f.run()
  assert.equal((await f.peek()).version, 3)
})
test('changed note during review rejects stale receipt without corrupting published edition', async (t) => {
  const f = await setup(t)
  const first = await f.run()
  f.script = async ({ finish }) => {
    await finish({ body: 'STALE' })
    await f.rpc('review.note', { day, body: 'important change' })
  }
  await assert.rejects(f.run(), /write_conflict/)
  assert.equal((await f.peek()).runId, first.id)
  f.script = null
  const done = await f.rpc('dream.run', { wait: true })
  assert.equal(done.version, 2)
  assert.doesNotMatch((await f.peek()).body, /STALE/)
})
test('audit is free of conversation text and credentials, exported via a locally chosen destination', async (t) => {
  const f = await setup(t)
  const run = await f.run()
  for (const english of [true, false]) {
    const p = { id: run.id, kind: 'audit', english }
    const item = await f.rpc('dream.archive', p)
    assert.match(item.body, /dream_complete/)
    assert.match(item.body, english ? /Call order/ : /调用顺序/)
    assert.doesNotMatch(item.body, /PRIVATE|Private review|主题|Event [12]/)
    assert.deepEqual(await f.rpc('dream.export', { ...p, path: path.join(f.root, 'other.md') }), {
      saved: true,
    })
    assert(!fs.existsSync(path.join(f.root, 'other.md')))
  }
  const files = fs.readdirSync(path.join(f.root, 'Exports'))
  assert.equal(files.length, 2)
  assert(files.every((n) => n.endsWith('.md')))
  const first = (await f.rpc('dream.runs')).find((r) => r.stage === 'initial')
  await assert.rejects(f.rpc('dream.archive', { kind: 'review', id: first.id }), /version_missing/)
  await assert.rejects(f.rpc('dream.export', { kind: 'audit', id: '../does-not-exist' }), /run_missing/)
  await assert.rejects(f.rpc('dream.export', { kind: '../', id: run.id }), /invalid_input/)
})
test('cancelled exports leave no files and wrong extensions are rejected', async (t) => {
  const f = await setup(t)
  const run = await f.run()
  const db = { get: () => run }
  assert.deepEqual(await exportFile(db, { id: run.id, kind: 'audit' }, { chooseSave: async () => null }), {
    saved: false,
  })
  await assert.rejects(
    exportFile(db, { id: run.id, kind: 'audit' }, { chooseSave: async () => path.join(f.root, 'x.exe') }),
    /path/,
  )
  assert(!fs.existsSync(path.join(f.root, 'x.exe')))
  assert.throws(() => read(db, { kind: 'review', id: run.id }), /version_missing/)
})
test('unknown evidence, duplicate or mixed modes rejected and legacy body submission still works', async (t) => {
  const f = await setup(t)
  f.script = async ({ finish, refs, o }) => {
    await assert.rejects(o.onTool('report_read', { offset: -2 }), /invalid_page/)
    await assert.rejects(
      finish({ body: 'title', sections: [{ heading: 'H', body: 'B', refs }] }),
      /invalid_sections/,
    )
    await assert.rejects(
      finish({ sections: [{ heading: 'H', body: 'B', refs: ['not-read'] }] }),
      /evidence_required/,
    )
    await assert.rejects(
      finish({ sections: [{ heading: 'H', body: 'token=secret-value', refs }] }),
      /no_secrets/,
    )
    await finish({ body: 'Existing format' })
  }
  const r = await f.run()
  assert.equal((await f.peek()).body, 'Existing format')
  assert.equal(r.trace[0].rejected, 4)
})
test('large report is paginated without splitting paragraphs or returning hidden inputs', async (t) => {
  const f = await setup(t)
  f.script = async ({ finish, refs }) =>
    finish({
      sections: Array.from({ length: 12 }, (_, i) => ({ heading: 'H' + i, body: '示'.repeat(7900), refs })),
    })
  await f.run()
  f.script = async ({ o, finish }) => {
    const sections = []
    let offset = 0
    do {
      const p = await o.onTool('report_read', { offset })
      assert(Buffer.byteLength(JSON.stringify(p)) < 70000)
      assert(p.items.length)
      for (const { index, body } of p.items) {
        assert.equal(body.length, 7900)
        assert.equal(index, sections.length)
        sections.push({ keep: index })
      }
      offset = p.next
    } while (offset != null)
    assert.equal(sections.length, 12)
    await finish({ sections })
  }
  await f.run()
})
test('a reconnect never publishes the earlier public receipt after the same event becomes private', async (t) => {
  const f = await setup(t)
  f.events.forEach((d) => (d.isPrivate = false))
  f.version++
  const cards = await f.rpc('memory.list', { scope: 'all', frozen: true })
  for (const c of cards.items) await f.rpc('memory.delete', { id: c.id })
  f.script = async ({ finish, refs }) => {
    await finish({
      summary: 'OLD_PUBLIC_CAPTION',
      sections: [{ heading: 'Old', body: 'OLD_BODY', refs: [refs[0]] }],
    })
    throw Error('ECONNRESET')
  }
  await assert.rejects(f.run(), /provider_offline/)
  f.events[0].isPrivate = true
  f.version++
  f.restart()
  await assert.rejects(f.rpc('dream.run', { wait: true }), /unverified_source/)
  assert.equal(await f.peek(), undefined)
  f.script = async ({ o, finish, refs }) => {
    assert.doesNotMatch(o.prompt, /OLD_PUBLIC_CAPTION/)
    await finish({ sections: [{ heading: 'Now', body: 'new private report', refs }] })
  }
  const run = await f.rpc('dream.run', { wait: true })
  assert(run.isPrivate)
  assert.deepEqual((await f.rpc('review.get', { day, cacheOnly: true, mobile: true })).reports, [])
})
test('privacy changes while the provider writes require a fresh review before publication', async (t) => {
  const f = await setup(t)
  f.script = async ({ finish }) => {
    await finish({ body: 'DO NOT PUBLISH' })
    f.events[0].body = 'Corrected text'
    f.version++
  }
  await assert.rejects(f.run(), /unverified_source/)
  assert.equal(await f.peek(), undefined)
})
for (const kind of ['memory', 'todo'])
  test(kind + ' changes invalidate inherited report text and suppress mobile review', async (t) => {
    const f = await setup(t)
    f.events.forEach((d) => (d.isPrivate = false))
    f.version++
    for (const c of (await f.rpc('memory.list', { scope: 'all', frozen: true })).items)
      await f.rpc('memory.delete', { id: c.id })
    const item = await f.rpc(
      kind + '.save',
      kind === 'todo'
        ? { text: 'Public item' }
        : { title: 'Project', body: 'Public fact', category: 'knowledge' },
    )
    await f.run()
    const phone = async () => (await f.rpc('review.get', { day, mobile: true, cacheOnly: true })).reports
    assert.equal((await phone()).length, 1)
    await f.rpc(kind + '.delete', { id: item.id })
    assert.equal((await phone()).length, 0)
    assert.equal((await f.rpc('dream.runs', { mobile: true, limit: 1 })).length, 0)
    assert.equal((await f.peek()).version, 1)
    f.script = async ({ o, finish, refs }) => {
      const page = await o.onTool('report_read', {})
      assert.equal(page.total, 0)
      assert.doesNotMatch(o.prompt, /Private review summary/)
      await finish({ sections: [{ heading: 'Current', body: 'new data', refs }] })
    }
    await f.run()
    assert.equal((await phone()).length, 1)
  })
test('110k indexed rows, 32 sections and 1024 references use index lookups for the previous edition', async (t) => {
  const { createStore } = require('../desktop/life-store.cjs')
  const editions = require('../desktop/life-sections.cjs')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'report-pressure-'))
  const db = createStore(root, () => now)
  t.after(async () => {
    db.db.close()
    await fs.promises.rm(root, { force: true, recursive: true, maxRetries: 10 })
  })
  const job = {
    stage: 'monthly',
    scope: { key: '2026-12-01', end: now + 30000 },
    since: now - 1000000,
    sources: ['qa'],
    report: true,
    id: 'probe',
  }
  db.db.exec(
    "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<110000) INSERT INTO timeline(id,source,at,updated,title,body,private,hash) SELECT x,'qa',x,x,'','',0,'hash-'||x FROM n; INSERT INTO run_index SELECT 'probe',id,hash FROM timeline",
  )
  job.baseline = editions.capture(db, job)
  const tools = editions.create(db, job, {}, () => false)
  const sections = Array.from({ length: 32 }, (_, index) => ({
    heading: 'Section ' + index,
    body: 'Records',
    refs: Array.from({ length: 32 }, (_, k) => String(index * 3000 + k + 1)),
  }))
  const entry = { id: 'monthly:2026-12-01', version: 1, isPrivate: false }
  const start = performance.now()
  const receipt = tools.assemble({ sections })
  db.put('report', entry.id, entry)
  editions.save(db, job, receipt, entry)
  job.baseline = editions.capture(db, job)
  const then = performance.now()
  assert.deepEqual(editions.info(db, job), { version: 1, total: 32, verified: 32 })
  const result = tools.get({ offset: 0 })
  assert.equal(result.items.length, 32)
  assert.equal(result.next, null)
  assert.equal(tools.assemble({ sections: result.items.map((r) => ({ keep: r.index })) }).body, receipt.body)
  console.log('Report 110k timings ms', Math.round(then - start), Math.round(performance.now() - then))
  db.q("UPDATE timeline SET hash='changed' WHERE id='2'").run()
  assert.equal(editions.info(db, job).verified, 31)
  assert.deepEqual(tools.get({}).items[0], { index: 0, verified: false })
})
test('unchanged events recover a held edition once on the next healthy source scan', async (t) => {
  const f = await setup(t)
  await f.run()
  f.outage = true
  assert((await f.run()).held)
  assert.equal((await f.peek()).version, 1)
  const refresh = () => f.rpc('review.get', { day, refresh: true })
  assert.equal((await refresh()).holds.length, 1)
  assert.deepEqual((await f.rpc('dream.state')).revisions, [])
  f.outage = false
  await refresh()
  await refresh()
  assert.deepEqual((await f.rpc('dream.state')).revisions, ['daily:' + day])
  await f.tick()
  for (let i = 0; i < 100 && (await f.rpc('dream.state')).running; i++)
    await new Promise((r) => setImmediate(r))
  assert.equal((await f.peek()).version, 2)
  assert.equal((await refresh()).holds.length, 0)
  assert.deepEqual((await f.rpc('dream.state')).revisions, [])
})
test('a source failing during the model pass holds the previous published version', async (t) => {
  const f = await setup(t)
  await f.run()
  f.script = async ({ finish }) => {
    await finish({ body: 'This should never replace the prior version' })
    f.outage = true
  }
  assert((await f.run()).held)
  assert.equal((await f.peek()).version, 1)
  assert.equal((await f.rpc('dream.state')).pending, null)
})
