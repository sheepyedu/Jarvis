'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { app, root, tag }) => {
  const edit = page.locator('[data-qa=edit-sidebar]')
  const side = page.locator('.j-side nav')
  const modal = page.locator('.j-nav-editor')
  const link = (k) => side.locator('[data-page="' + k + '"]')
  const control = (k, op) => modal.locator('[data-link="' + k + '"] [data-step=' + op + ']')
  const list = () => side.locator('[data-page]').evaluateAll((els) => els.map((el) => el.dataset.page))
  const done = async () => {
    await modal.locator('[type=submit]').click()
    await modal.waitFor({ state: 'hidden' })
  }
  const rpc = async (m, p = {}) => page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
  const core = ['chat', 'memory', 'connectors', 'work']
  const categories = ['people', 'projects', 'tasks', 'knowledge', 'life']
  const all = [...core.slice(0, 2), ...categories.map((k) => 'memory.' + k), ...core.slice(2)]
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  await check('侧栏 · 新资料默认布局，Ctrl 或 Alt 加 Enter 不误发', async () => {
    assert.equal((await rpc('bootstrap')).data.sandbox, true)
    assert.deepEqual(await list(), core)
    const f = page.locator('.j-hello textarea')
    for (const k of ['Alt', 'Control']) {
      await f.fill('QA-test')
      await f.press(k + '+Enter')
      assert.equal((await rpc('chat.list')).data.items.length, 0)
    }
    await f.fill('')
    for (const category of categories) {
      const r = await rpc('life.memory.save', { category, title: 'Sidebar QA ' + category, body: 'Fixture' })
      assert.ok(!r.error, r.error)
    }
  })
  await check('侧栏 · 主入口不可删除，Escape 撤销未保存排序', async () => {
    await edit.click()
    assert.ok(await control('chat', 'remove').isDisabled())
    await control('work', 'up').click()
    await control('connectors', 'remove').click()
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'hidden' })
    assert.deepEqual(await list(), core)
  })
  await check('侧栏 · 五类记忆在记忆后依次插入，按钮和布局完整', async () => {
    await edit.click()
    for (const cat of categories) await control('memory.' + cat, 'add').click()
    await modal.evaluate((el) =>
      Promise.all((el.closest('dialog') || el).getAnimations().map((a) => a.finished)),
    )
    await shot('editor')
    await done()
    await link('memory.life').waitFor()
    assert.deepEqual(await list(), all)
  })
  for (const cat of categories)
    await check('侧栏 · ' + cat + ' 一键进入正确的图谱、看板或月历', async () => {
      const k = 'memory.' + cat
      await link(k).click()
      await page
        .locator('main[data-view=memory] ' + (cat === 'people' ? '.lf-person' : '[data-board=' + cat + ']'))
        .first()
        .waitFor()
      assert.equal(await link(k).getAttribute('aria-current'), 'page')
      assert.equal(await page.locator('[data-pin=' + cat + ']').getAttribute('aria-pressed'), 'true')
    })
  await check('侧栏 · 进入记忆总览并清除分类，收起后再次展开', async () => {
    await link('memory').click()
    await page.locator('button.lf-cell').nth(4).waitFor()
    await page.keyboard.press('Control+b')
    await side.waitFor({ state: 'hidden' })
    await page.keyboard.press('Control+b')
    await side.waitFor()
    assert.deepEqual(await list(), all)
  })
  await check('侧栏 · 当前分类可直接移除和加回，数据完整', async () => {
    await link('memory.projects').click()
    const pin = page.locator('[data-pin=projects]')
    await pin.click()
    await link('memory.projects').waitFor({ state: 'hidden' })
    await page.locator('[data-board=projects]').waitFor()
    assert.equal(await link('memory').getAttribute('aria-current'), 'page')
    await pin.click()
    await link('memory.projects').waitFor()
    assert.equal((await rpc('life.memory.list', { scope: 'all' })).data.items.length, 5)
  })
  await check('侧栏 · 拖动手柄调整位置并重开恢复', async () => {
    await edit.click()
    const row = (k) => modal.locator('[data-link="' + k + '"]')
    await row('work').locator('.j-grip').dragTo(row('connectors'))
    const order = await modal
      .locator('[data-group=visible] [data-link]')
      .evaluateAll((nodes) => nodes.map((n) => n.dataset.link))
    assert.ok(order.indexOf('work') < order.indexOf('connectors'))
    await done()
    await page.reload()
    await side.waitFor()
    assert.deepEqual(await list(), order)
  })
  await check('侧栏 · 小窗与英文下可滚动，侧栏不会盖住设置', async () => {
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 920, height: 640 }),
    )
    const r = await rpc('preferences', { theme: 'light', lang: 'en' })
    assert.ok(!r.error)
    await page.getByRole('button', { name: 'Edit sidebar' }).waitFor()
    await link('memory.knowledge').click()
    await page.locator('[data-board=knowledge]').waitFor()
    const small = await page.locator('.j-side').evaluate((el) => ({
      wide: el.scrollWidth > el.clientWidth + 1,
      bottom: el.querySelector('.j-profile').getBoundingClientRect().bottom,
      max: innerHeight,
    }))
    assert.ok(!small.wide && small.bottom <= small.max + 1, JSON.stringify(small))
    await shot('compact')
    await edit.click()
    await control('memory', 'remove').click()
    await done()
    assert.ok(!(await list()).includes('memory'))
    await link('memory.life').click()
    await page.locator('[data-board=life]').waitFor()
  })
  await check('侧栏 · 恢复默认不会删除内容', async () => {
    await edit.click()
    await modal.locator('[data-step=reset]').click()
    await done()
    await link('memory').waitFor()
    assert.deepEqual(await list(), core)
    assert.equal((await rpc('life.memory.list', { scope: 'all' })).data.total, 5)
  })
  await check('侧栏 · 缺失主入口、未知或重复入口不能写入', async () => {
    for (const v of [[], ['work'], ['chat', 'chat'], ['chat', 'other'], 'bad', null]) {
      assert.ok((await rpc('preferences', { sidebar: v })).error)
    }
    assert.deepEqual((await rpc('bootstrap')).data.settings.sidebar, core)
  })
}
