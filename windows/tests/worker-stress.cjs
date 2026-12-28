'use strict'
const assert = require('node:assert/strict'),
  fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
const { monitorEventLoopDelay, performance } = require('node:perf_hooks')
const { startWorker } = require('../desktop/source-worker.cjs')
const { EventEmitter } = require('node:events')
const base = process.env.JARVIS_TEST_ROOT || os.tmpdir()
const root = fs.mkdtempSync(path.join(base, 'jv-worker-')),
  now = Date.now()
const codex = path.join(root, 'fixtures', 'sessions')
fs.mkdirSync(codex, { recursive: true })
const before = now - 30 * 86400000
for (let i = 0; i < 110; i++) {
  let body = ''
  for (let j = 0; j < 1000; j++) {
    const n = i * 1000 + j
    body +=
      JSON.stringify({
        type: 'event_msg',
        timestamp: new Date(
          n < 70000 ? before - (70000 - n) * 10000 : now - (110000 - n) * 10000,
        ).toISOString(),
        payload: { type: 'user_message', message: '阶段进度 · multilingual words · 📄 · ' + n },
      }) + '\n'
  }
  fs.writeFileSync(path.join(codex, 'rollout-' + i + '.jsonl'), body)
}
async function run() {
  const prefs = new Map(),
    powerMonitor = new EventEmitter()
  const w = await startWorker({
    root,
    powerMonitor,
    emit: () => {},
    getSecret: (k) => prefs.get(k),
    setSecret: (k, v) => prefs.set(k, v),
    sandbox: true,
    python: process.env.JARVIS_PYTHON,
    service: process.env.JARVIS_SERVICE,
    resources: path.resolve(process.env.JARVIS_SERVICE, '..'),
  })
  const time = performance.now(),
    delay = monitorEventLoopDelay({ resolution: 8 }),
    timing = {},
    values = new Set()
  const measure = async (label, fn) => {
    const start = performance.now()
    const result = await fn()
    timing[label] = +(performance.now() - start).toFixed(2)
    return result
  }
  delay.enable()
  try {
    const fingerprint = w.visibility(['codex'])
    const created = await measure('import', () =>
      w.handle('connect', { source: 'codex', config: { path: path.dirname(codex) } }),
    )
    assert.notEqual(fingerprint, w.visibility(['codex']))
    assert.equal(created.count, 110000)
    assert.equal((await w.handle('records', { since: before, limit: 1 })).total, 40000)
    await measure('read55', async () => {
      for (let offset = 0; offset < 110000; offset += 2000) {
        const result = await w.handle('records', { offset, limit: 2000, source: 'codex' })
        assert.equal(result.records.length, 2000)
        result.records.forEach((v) => values.add(v.id))
      }
    })
    assert.equal(values.size, 110000)
    await measure('search', async () =>
      assert.equal((await w.handle('records', { query: '📄 · 109999' })).total, 1),
    )
    await measure('refresh', () => w.handle('sync', { id: created.id }))
    assert.equal((await w.handle('records', { source: 'codex', limit: 1 })).total, 110000)
    await w.handle('activity', { id: 'test', updated: now, title: 't', body: 'hello', mine: true })
    await w.forgetActivity(['test'])
    assert.equal((await w.handle('records', { source: 'jarvis' })).total, 0)
    await w.handle('disconnect', { id: created.id })
    assert.equal(w.visibility(['codex']), fingerprint)
    powerMonitor.emit('resume')
    delay.disable()
    console.log(
      JSON.stringify({
        timing,
        count: values.size,
        recent: 40000,
        hostP95: delay.percentile(95) / 1e6,
        hostMax: delay.max / 1e6,
        peakKB: process.resourceUsage().maxRSS,
        elapsedMs: Math.round(performance.now() - time),
      }),
    )
  } finally {
    await w.dispose()
    await fs.promises.rm(root, { recursive: true, maxRetries: 12, retryDelay: 90 })
  }
}
run().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
