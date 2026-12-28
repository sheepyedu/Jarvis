'use strict'
const fs = require('node:fs'),
  path = require('node:path'),
  assert = require('node:assert/strict')
module.exports = async function (page, check, { root, tag }) {
  const rows = []
  await page.evaluate(async () => {
    const rpc = async (m, p) => {
      const r = await window.jarvis.call(m, p)
      if (r.error) throw Error(r.error)
      return r.data
    }
    if (!(await rpc('bootstrap')).sandbox) throw Error('Only isolated profiles')
    for (let i = 0; i < 800; i++)
      await rpc('life.memory.save', {
        category: ['people', 'projects', 'tasks', 'life', 'knowledge'][i % 5],
        title: 'Memory sample ' + i,
        body: '用于工作区性能验证的测试内容。'.repeat(10),
      })
    for (let i = 0; i < 180; i++) await rpc('life.todo.save', { text: 'Task sample ' + i })
  })
  const list = ['memory', 'connectors', 'work', 'chat', 'todos', 'review', 'dream', 'chat']
  for (let n = 0; n < 13; n++)
    for (const p of list) {
      const stats = await page.evaluate(async (p) => {
        await new Promise((r) => requestAnimationFrame(r))
        const btn = document.querySelector(
          '[' + (['review', 'dream', 'todos'].includes(p) ? 'data-nav' : 'data-page') + '="' + p + '"]',
        )
        const selector = {
          memory: '.lf-cell',
          connectors: '.cw-jarvis',
          work: 'textarea[aria-label=Message]',
          chat: '.j-hello [aria-label="Ask Jarvis"]',
          todos: '.lf-stack .lf-box',
          review: '.lf-card .lf-seg',
          dream: '.lf-card',
        }[p]
        const start = performance.now()
        return new Promise((res, rej) => {
          const timer = setTimeout(() => {
            observer.disconnect()
            rej(Error('Missing ' + p))
          }, 4000)
          function loaded() {
            const el = document.querySelector('main[data-view="' + p + '"] ' + selector)
            if (!el || !el.getBoundingClientRect().height) return
            clearTimeout(timer)
            observer.disconnect()
            const ready = performance.now() - start
            requestAnimationFrame(() => res({ ready, frame: performance.now() - start }))
          }
          const observer = new MutationObserver(loaded)
          observer.observe(document.body, { childList: true, subtree: true, attributes: true })
          btn.click()
          loaded()
        })
      }, p)
      assert.ok(stats.ready >= 0)
      rows.push({ page: p, round: n, ...stats })
    }
  const report = {}
  for (const k of [...new Set(list), 'all']) {
    const sample = rows.filter((v) => v.round > 0 && (k === v.page || k === 'all'))
    const stats = (key) => {
      const a = sample.map((s) => s[key]).sort((a, b) => a - b)
      return [a[Math.floor(a.length * 0.5)], a[Math.floor(a.length * 0.95)], a.at(-1)].map(
        (n) => +n.toFixed(2),
      )
    }
    report[k] = { ready: stats('ready'), frame: stats('frame') }
  }
  fs.writeFileSync(path.join(root, 'logs', tag + '-results.json'), JSON.stringify({ rows, report }))
  console.log(JSON.stringify(report))
}
