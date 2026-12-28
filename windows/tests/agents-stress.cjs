'use strict'
// Optional stress run: synthetic agents only, mixed interruptions and questions.
// Writes the summary to stdout so the audit runner can save its own log.
const fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
const assert = require('node:assert/strict')
const { performance } = require('node:perf_hooks')
const { createAgents } = require('../desktop/agents.cjs')
async function main() {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-agents-load-'))
  const a = createAgents({ root, sandbox: true })
  const roles = ['codex', 'dsh', 'claude', 'antigravity']
  const timings = [],
    start = performance.now(),
    before = process.memoryUsage()
  let completed = 0,
    cancelled = 0,
    steered = 0,
    answered = 0,
    deltas = 0,
    active = 0,
    maxActive = 0,
    peakBytes = before.rss
  const sample = setInterval(() => {
    peakBytes = Math.max(peakBytes, process.memoryUsage().rss)
  }, 25)
  const deadline = setTimeout(() => a.dispose(), 120000)
  async function lane(k) {
    const chatId = 'lane-' + k,
      agent = roles[k % 4]
    let sessionId
    for (const [i, s] of [
      '模拟工具 模拟子智能体',
      '模拟提问',
      '模拟慢速 取消',
      '模拟慢速 补充',
      '长回复',
      '模拟提问',
      '结束',
    ].entries()) {
      const id = chatId + '-turn-' + i,
        marker = '[chat-' + k + '-turn-' + i + ']',
        prompt = s + ' ' + marker
      const begin = performance.now(),
        pending = []
      const fragments = []
      let question = false,
        sent = false
      active++
      maxActive = Math.max(active, maxActive)
      try {
        const r = await a.run({ chatId, agent, id, prompt, sessionId }, (e) => {
          if (e.type === 'delta') {
            deltas++
            fragments.push(e.text)
          }
          if (e.type === 'question') {
            question = true
            const answers = { [e.questions[0].id]: k % 2 ? '继续' : '停止' }
            pending.push(a.handle('answer', { id, requestId: e.requestId, answers }))
          }
          if (!sent && e.type === 'progress' && e.text.includes('等待')) {
            sent = true
            if (i === 2) a.cancel(id)
            else pending.push(a.handle('steer', { id, text: 'Follow-up ' + marker }))
          }
        })
        assert.notEqual(i, 2)
        if (sessionId) assert.equal(r.sessionId, sessionId)
        sessionId = r.sessionId
        assert.ok(r.text.includes(marker))
        assert.ok(!r.text.match(/\[chat-\d+-turn-\d+\]/g).some((value) => value !== marker))
        if ([1, 5].includes(i)) {
          assert.ok(question)
          assert.ok(r.text.includes(k % 2 ? '继续' : '停止'))
          answered++
        }
        if (i === 3) {
          assert.ok(r.text.includes('Follow-up'))
          steered++
        }
        if (i === 4) assert.equal(fragments.join(''), r.text)
        assert.ok((await Promise.all(pending)).every(Boolean))
        completed++
      } catch (e) {
        if (e.name !== 'AbortError' || i !== 2) throw e
        cancelled++
      } finally {
        active--
        timings.push(performance.now() - begin)
      }
    }
  }
  try {
    await Promise.all(Array.from({ length: 8 }, (_, i) => lane(i)))
    assert.equal(completed, 48)
    assert.equal(cancelled, 8)
    assert.equal(answered, 16)
    assert.equal(steered, 8)
    timings.sort((a, b) => a - b)
    const ms = (r) => Math.round(timings[Math.ceil(timings.length * r) - 1])
    console.log(
      JSON.stringify({
        type: 'synthetic-cli-stress',
        maxActive,
        completed,
        cancelled,
        answered,
        steered,
        deltas,
        elapsedMs: Math.round(performance.now() - start),
        p50: ms(0.5),
        p95: ms(0.95),
        max: ms(1),
        hostPeakRssBytes: peakBytes,
        hostInitialRssBytes: before.rss,
      }),
    )
  } finally {
    clearTimeout(deadline)
    clearInterval(sample)
    a.dispose()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 12, retryDelay: 120 })
  }
}
main().catch((e) => {
  console.error(e.stack)
  process.exitCode = 1
})
