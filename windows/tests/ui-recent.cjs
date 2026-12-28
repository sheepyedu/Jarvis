'use strict'
const path = require('node:path')
const fs = require('node:fs')
const assert = require('node:assert/strict')
module.exports = async (page, check, { root, tag }) => {
  const side = page.locator('.j-recent-list')
  const items = side.locator('.j-history')
  await check('侧栏 · 600 条独立会话只存在于本轮资料目录', async () => {
    await page.evaluate(async () => {
      const rpc = async (m, p) => {
        const reply = await window.jarvis.call(m, p)
        if (reply.error) throw Error(reply.error)
        return reply.data
      }
      if (!(await rpc('bootstrap')).sandbox) throw Error('Not isolated')
      for (let i = 0; i < 600; i += 30)
        await Promise.all(
          Array.from({ length: 30 }, (_, j) =>
            rpc('chat.create', { title: 'QA #' + (i + j) + ' · Read only', work: (i + j) % 3 === 0 }),
          ),
        )
    })
    await items.nth(599).waitFor({ state: 'attached', timeout: 12000 })
    assert.equal(await items.count(), 600)
  })
  const rows = []
  await check('侧栏 · 600 条会话下循环切换工作区，入口始终可用', async () => {
    for (let i = 0; i < 9; i++) {
      for (const pageName of ['memory', 'connectors', 'work', 'chat']) {
        const value = await page.evaluate(async (p) => {
          await new Promise((r) => requestAnimationFrame(r))
          const s = performance.now()
          document.querySelector('[data-page="' + p + '"]').click()
          const el = await new Promise((resolve, reject) => {
            function ready() {
              const result = document.querySelector('main[data-view="' + p + '"]')
              if (result && result.getBoundingClientRect().width > 0) return resolve(result)
              if (performance.now() - s > 3000) return reject(Error('No view'))
              requestAnimationFrame(ready)
            }
            const observer = new MutationObserver(() => {
              observer.disconnect()
              ready()
            })
            observer.observe(document.body, { subtree: true, attributes: true })
            setTimeout(() => {
              observer.disconnect()
              reject(Error('No navigation'))
            }, 4200)
          })
          return { page: p, ready: performance.now() - s, focus: !el.inert }
        }, pageName)
        assert.ok(value.focus)
        rows.push({ ...value, round: i })
      }
    }
    fs.writeFileSync(path.join(root, 'logs', tag + '-tab-times.json'), JSON.stringify(rows))
    console.log(
      rows
        .filter((r) => r.round > 0)
        .map((r) => r.ready)
        .sort((a, b) => a - b)
        .map((v) => v.toFixed(1))
        .join(','),
    )
  })
  await check('侧栏 · 列表末尾打开会话并置顶，检查更新后的位置', async () => {
    const row = items.last()
    const id = await row.getAttribute('data-chat')
    await row.scrollIntoViewIfNeeded()
    await row.click()
    const selected = side.locator('[data-chat="' + id + '"]')
    await selected.locator('[aria-label="Chat menu"]').click()
    await selected.locator('.j-menu').getByText('置顶').click()
    await page.waitForFunction(
      (id) => document.querySelector('.j-recent-list .j-history').dataset.chat === id,
      id,
    )
    assert.equal(await items.count(), 600)
  })
}
