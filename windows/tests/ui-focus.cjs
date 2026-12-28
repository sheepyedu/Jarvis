'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { app, root, tag }) => {
  const input = page.locator('.j-hello textarea')
  const modal = page.locator('dialog[open]')
  const rpc = async (method, p = {}) => {
    const result = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, p])
    assert.ok(!result.error, result.error)
    return result.data
  }
  const row = page.locator('.j-recent-list .j-history').first()
  const collapse = async () => {
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'hidden' })
  }
  await check('键盘 · Ctrl+K 立即输入，Escape 返回原输入框', async () => {
    await input.focus()
    await page.keyboard.press('Control+k')
    await modal.locator('.j-query:focus').waitFor()
    await page.keyboard.type('needle')
    assert.equal(await modal.locator('.j-query').inputValue(), 'needle')
    await collapse()
    assert.equal(await input.evaluate((e) => e === document.activeElement), true)
    await page.keyboard.type('/')
    await page.locator('.j-hello .j-cmd [aria-selected=true]').waitFor()
    await input.fill('')
  })
  await check('键盘 · 关闭搜索后在原选区继续输入，不丢字符', async () => {
    await input.fill('ABC')
    await input.evaluate((e) => e.setSelectionRange(1, 2))
    await page.keyboard.press('Control+k')
    await modal.locator('.j-query:focus').waitFor()
    await collapse()
    await page.keyboard.type('xyz')
    assert.equal(await input.inputValue(), 'AxyzC')
    await input.fill('')
  })
  await check('键盘 · F2 全选旧标题，输入替换，取消不误改', async () => {
    await rpc('chat.create', { title: 'QA first' })
    await row.waitFor()
    await row.press('F2')
    await modal.locator('input:focus').waitFor()
    await page.keyboard.type('Updated')
    assert.equal(await modal.locator('input').inputValue(), 'Updated')
    await collapse()
    assert.equal(await row.evaluate((e) => e === document.activeElement), true)
    assert.equal((await rpc('chat.list')).items[0].title, 'QA first')
  })
  const topics = ['people', 'projects', 'tasks', 'knowledge', 'life']
  const nav = (k) => page.locator('[data-page="' + k + '"]')
  await check('小窗 · 固定全部分类后右击菜单四个命令均可点击，Escape 关闭', async () => {
    await rpc('preferences', {
      sidebar: ['chat', 'memory', ...topics.map((x) => 'memory.' + x), 'connectors', 'work'],
    })
    await nav('memory.life').waitFor()
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 920, height: 640 }),
    )
    await row.click({ button: 'right' })
    const pop = row.locator('.j-menu')
    await pop.waitFor()
    await pop.evaluate((el) => Promise.all(el.getAnimations().map((a) => a.finished)))
    const hits = await pop.locator('button').evaluateAll((a) =>
      a.map((el) => {
        const b = el.getBoundingClientRect()
        return [b.top + 1, b.bottom - 1].every((y) =>
          el.contains(document.elementFromPoint(b.left + b.width / 2, y)),
        )
      }),
    )
    assert.deepEqual(hits, [true, true, true, true])
    await page.screenshot({ path: path.join(root, 'screens', tag + '-menu.png') })
    await page.keyboard.press('Escape')
    await pop.waitFor({ state: 'hidden' })
  })
  await check('小窗 · 从省略号打开菜单，重命名后回到会话列表', async () => {
    await row.hover()
    await row.locator('[aria-label="Chat menu"]').click()
    await row.locator('.j-menu button').first().click()
    await modal.locator('input:focus').waitFor()
    await page.keyboard.type('QA renamed')
    await page.keyboard.press('Enter')
    await row.getByText('QA renamed').waitFor()
    assert.equal(await page.locator('.j-menu').count(), 0)
  })
  await check('导航 · 分类内切换同步高亮，跨页保留，再点记忆回总览', async () => {
    await nav('memory.people').click()
    await page.locator('[data-pin=people]').waitFor()
    await page.locator('.lf-kind button').filter({ hasText: '任务' }).first().click()
    await page.locator('[data-pin=tasks]').waitFor()
    assert.equal(await nav('memory.tasks').getAttribute('aria-current'), 'page')
    await nav('chat').click()
    await nav('memory').click()
    await page.locator('main[data-view=memory] [data-pin=tasks]').waitFor()
    assert.equal(await nav('memory.tasks').getAttribute('aria-current'), 'page')
    await nav('memory').click()
    await page.locator('.lf-kind button[aria-pressed=true]').filter({ hasText: '总览' }).waitFor()
    assert.equal(await nav('memory').getAttribute('aria-current'), 'page')
  })
}
