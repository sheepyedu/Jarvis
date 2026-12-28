'use strict'
// Measure the real main-process store with generated rows. No network or user data.
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { performance, monitorEventLoopDelay } = require('node:perf_hooks')
const { createConnectors } = require('../desktop/connectors.cjs')
const assert = require('node:assert/strict')
const dir = process.env.JARVIS_TEST_ROOT || (process.platform === 'win32' ? __dirname : os.tmpdir())
fs.mkdirSync(dir, { recursive: true })
const root = fs.mkdtempSync(path.join(dir, 'connector-stress-'))
const now = Date.now()
const size = 110000
const period = 30 * 86400000
let generation = 0
const testAdapter = async () => ({
  identity: 'stress',
  records: Array.from({ length: size }, (_, i) => ({
    id: 'r' + i,
    title: 'Project ' + (i % 49),
    body: '阶段进度 · multilingual words · 📄 · ' + i + ' · ' + generation,
    updated: i >= 70000 ? now - (size - i) * 10000 : now - period - (70000 - i) * 10000,
    mine: i % 2 === 0,
    isPrivate: i % 3 === 0,
  })),
})
const service = createConnectors({ root, sandbox: true, getSecret: () => null, setSecret() {}, testAdapter })
const api = (method, payload) => service.handle(method, payload)
const stats = {}
const timed = async (name, fn) => {
  const start = performance.now()
  const result = await fn()
  stats[name] = +(performance.now() - start).toFixed(3)
  return result
}
;(async () => {
  const loop = monitorEventLoopDelay({ resolution: 8 })
  loop.enable()
  const created = await timed('firstMs', () => api('connect', { source: 'codex' }))
  assert.equal(created.count, size)
  assert.equal((await api('records', { since: now - period, limit: 1 })).total, 40000)
  await timed('catalog100Ms', async () => {
    for (let i = 0; i < 100; i++) await api('list')
  })
  const ids = new Set()
  await timed('read55PagesMs', async () => {
    for (let offset = 0; offset < size; offset += 2000) {
      const result = await api('records', { offset, limit: 2000, source: 'codex' })
      assert.equal(result.records.length, 2000)
      for (const r of result.records) ids.add(r.id)
      await new Promise((resolve) => setImmediate(resolve))
    }
  })
  assert.equal(ids.size, size)
  await timed('literalSearchMs', async () =>
    assert.equal((await api('records', { query: '📄 · 109999' })).total, 1),
  )
  generation = 1
  await timed('refreshMs', () => api('sync', { id: created.id }))
  assert.equal((await api('records', { query: '📄 · 109999 · 1' })).total, 1)
  assert.equal((await api('records', { limit: 1 })).total, size)
  loop.disable()
  Object.assign(stats, {
    eventLoopP95Ms: +(loop.percentile(95) / 1e6).toFixed(3),
    eventLoopMaxMs: +(loop.max / 1e6).toFixed(3),
    peakRssKB: process.resourceUsage().maxRSS,
  })
  console.log(JSON.stringify({ fixture: true, records: size, recent: 40000, ...stats }))
})()
  .catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
  .finally(() => {
    service.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 8, retryDelay: 200 })
  })
