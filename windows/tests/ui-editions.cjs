'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
module.exports = async (page, check, { app, profile, root, tag }) => {
  const rpc = async (m, p = {}) => {
    const r = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
    if (r.error) throw Error(r.error)
    return r.data
  }
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const dream = page.getByTestId('life-dream')
  const dialog = page.locator('dialog[open][data-qa=archive]')
  const dir = path.join(profile, 'Exports')
  const go = async () => {
    await page.locator('[data-nav=dream]').click()
    await dream
      .locator('.lf-seg button')
      .filter({ hasText: /运行记录|Run history/ })
      .click()
    await dream.locator('section.lf-card summary').first().waitFor()
  }
  const fit = async () => {
    assert(
      await dialog.evaluate((el) => {
        const r = el.getBoundingClientRect()
        return (
          r.x >= 0 &&
          r.y >= 0 &&
          r.right <= innerWidth &&
          r.bottom <= innerHeight &&
          el.scrollWidth <= el.clientWidth + 1 &&
          getComputedStyle(el).resize === 'both'
        )
      }),
    )
  }
  await check('审计 · 新建两版隔离日报，历史快照独立', async () => {
    const boot = await rpc('bootstrap')
    assert(boot.sandbox && path.resolve(boot.root).toLowerCase() === path.resolve(profile).toLowerCase())
    await rpc('connectors.connect', { source: 'codex', label: 'QA', interval: 0 })
    await rpc('life.dream.first', { confirm: true, sources: ['codex'], wait: true })
    for (let i = 0; i < 2; i++) await rpc('life.dream.run', { report: true, kind: 'daily', wait: true })
    await go()
    await dream.locator('section.lf-card details >summary').nth(1).click()
    await dream.locator('[data-qa=review-view]').filter({ hasText: 'v1' }).click()
    await dialog.locator('header').filter({ hasText: 'v1' }).waitFor()
    await dialog
      .locator('section')
      .filter({ hasText: /Sandbox/ })
      .waitFor()
    await fit()
  })
  await check('审计 · 显式导出第一版复盘，检查版本、无数据库内部字段及退出', async () => {
    await dialog.locator('[data-qa=archive-export]').click()
    await dialog.getByText('已保存', { exact: true }).waitFor()
    const [file] = fs.readdirSync(dir)
    const doc = JSON.parse(fs.readFileSync(path.join(dir, file), 'utf8'))
    assert.equal(doc.version, 1)
    assert.equal(doc.kind, 'daily')
    assert.deepEqual(Object.keys(doc).sort(), ['body', 'day', 'isPrivate', 'kind', 'updated', 'version'])
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'hidden' })
  })
  await check('审计 · Markdown 预览和导出只含过程统计', async () => {
    await dream.locator('[data-qa=audit-view]').click()
    await dialog.locator('table').first().waitFor()
    await fit()
    await shot('audit')
    await dialog.locator('[data-qa=archive-export]').click()
    await dialog.getByText('已保存', { exact: true }).waitFor()
    const file = fs.readdirSync(dir).find((n) => n.endsWith('.md'))
    const body = fs.readFileSync(path.join(dir, file), 'utf8')
    assert.match(body, /dream_complete/)
    assert.doesNotMatch(body, /Sandbox|Client feedback|PRIVATE|prompt|原文内容|tool_arguments/i)
    await dialog.getByRole('button', { name: '完成' }).click()
    await dialog.waitFor({ state: 'hidden' })
  })
  await check('审计 · 英文小窗重启，第二版显示与退出恢复焦点', async () => {
    await rpc('preferences', { lang: 'en' })
    await page.reload()
    await page.locator('main[data-view=chat] .j-hello').waitFor()
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(920, 640))
    await go()
    await dream.locator('section.lf-card details >summary').first().click()
    const open = dream.locator('[data-qa=review-view]').filter({ hasText: 'v2' })
    await open.click()
    await dialog.getByText(/JSON includes/).waitFor()
    await dialog.locator('header').filter({ hasText: 'v2' }).waitFor()
    await fit()
    await shot('old-en')
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'hidden' })
    assert(await open.evaluate((el) => el === document.activeElement))
  })
}
