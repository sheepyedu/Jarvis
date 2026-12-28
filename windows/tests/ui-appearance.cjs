'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { app, root, tag }) => {
  const open = () => page.keyboard.press('Control+,')
  const change = (p) => page.evaluate((p) => window.jarvis.call('preferences', p), p)
  const actual = async () => page.evaluate(async () => (await window.jarvis.call('bootstrap')).data.settings)
  const settings = page.locator('.j-settings')
  const pane = page.locator('.j-side')
  const drag = pane.locator('[data-qa=sidebar-resize]')
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const width = async () => Math.round((await pane.boundingBox()).width)
  const close = async () => {
    await page.keyboard.press('Escape')
    await settings.waitFor({ state: 'hidden' })
  }
  const awaitWidth = async (w) =>
    page.waitForFunction(
      (w) => Math.round(document.querySelector('.j-side').getBoundingClientRect().width) === w,
      w,
    )
  const nav = (key) => page.locator('main[data-view="' + key + '"]')
  const resize = async (w, h) =>
    app.evaluate(
      ({ BrowserWindow }, [width, height]) => BrowserWindow.getAllWindows()[0].setBounds({ width, height }),
      [w, h],
    )
  await check('外观 · 使用独立资料启动，深色默认，Ctrl+, 打开设置', async () => {
    assert.equal(await page.evaluate(async () => (await window.jarvis.call('bootstrap')).data.sandbox), true)
    assert.equal((await actual()).theme, 'dark')
    await open()
    await settings.waitFor()
    assert.equal(await settings.locator('[data-theme=dark]').getAttribute('aria-pressed'), 'true')
    assert.equal(await settings.locator('[data-tone=system]').getAttribute('aria-pressed'), 'true')
    await settings.evaluate((el) =>
      Promise.all((el.closest('dialog') || el).getAnimations().map((a) => a.finished)),
    )
    await shot('default')
  })
  await check('外观 · 弹窗内 Ctrl+数字 不切换页面，Ctrl+Shift+T 不打开待办', async () => {
    await page.keyboard.press('Control+2')
    await page.keyboard.press('Control+Shift+t')
    assert.ok(await nav('chat').isVisible())
    assert.equal(await page.locator('dialog[open]').count(), 1)
  })
  for (const tone of ['blue', 'violet', 'jade', 'coral', 'graphite', 'system']) {
    await check('强调色 · ' + tone + ' 保存回读，选中项仅一个且颜色有效', async () => {
      await settings.locator('[data-tone=' + tone + ']').click()
      await settings.locator('[data-tone=' + tone + '][aria-pressed=true]').waitFor()
      assert.equal((await actual()).tone, tone)
      assert.equal(await settings.locator('.j-tone[aria-pressed=true]').count(), 1)
      const color = await page
        .locator('.j-tone[aria-pressed=true]')
        .first()
        .evaluate((e) =>
          getComputedStyle(e).backgroundImage === 'none' ? getComputedStyle(e).backgroundColor : 'system',
        )
      assert.ok(!['rgba(0, 0, 0, 0)', 'transparent', ''].includes(color))
    })
  }
  await check('主题 · 小窗下亮色、跟随系统与用户选择可恢复', async () => {
    await resize(920, 640)
    await settings.locator('[data-theme=system]').click()
    await settings.locator('[data-theme=system][aria-pressed=true]').waitFor()
    await settings.locator('[data-theme=light]').click()
    await page.locator('html.light').waitFor()
    await settings.locator('[data-tone=jade]').click()
    await settings.locator('[data-tone=jade][aria-pressed=true]').waitFor()
    assert.ok(await settings.evaluate((el) => el.scrollWidth <= el.clientWidth + 1))
    await shot('compact')
    await close()
    await page.reload()
    await page.locator('html.light .j-side').waitFor()
    assert.equal((await actual()).tone, 'jade')
  })
  await check('侧栏 · 连续按键在偏好回执前也逐次生效，持久化最后宽度', async () => {
    await drag.evaluate((el) => {
      for (const key of ['Home', 'ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowLeft'])
        el.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key }))
    })
    const saved = await actual()
    assert.equal(saved.sidebarWidth, 228)
    await awaitWidth(228)
    await drag.press('Enter')
    await awaitWidth(230)
  })
  await check('侧栏 · 小窗限制上界、支持键盘缩放和还原', async () => {
    await drag.press('End')
    await awaitWidth(259)
    await drag.press('Home')
    await awaitWidth(204)
    assert.ok(await pane.locator('.j-brand').evaluate((el) => el.scrollWidth <= el.clientWidth + 2))
    await drag.press('ArrowRight')
    await awaitWidth(216)
    await drag.press('Enter')
    await awaitWidth(230)
  })
  await check('侧栏 · 拖动调整宽度，重启后保留，双击还原', async () => {
    await resize(1366, 862)
    const b = await drag.boundingBox()
    await page.mouse.move(b.x + b.width / 2, b.y + 130)
    await page.mouse.down()
    await page.mouse.move(b.x + b.width / 2 + 106, b.y + 130, { steps: 8 })
    await page.mouse.up()
    const w = await width()
    assert.ok(w > 331 && w < 340, 'Actual rail width ' + w)
    assert.equal((await actual()).sidebarWidth, w)
    await page.reload()
    await awaitWidth(w)
    await drag.dblclick()
    await awaitWidth(230)
    assert.equal((await actual()).sidebarWidth, 230)
  })
  await check('快捷键 · Ctrl+数字跟随自定义排序，侧栏折叠时可用', async () => {
    await change({ sidebar: ['chat', 'memory.life', 'work', 'memory', 'connectors'] })
    await pane.locator('[data-page="memory.life"]').waitFor()
    await page.keyboard.press('Control+2')
    await nav('memory').locator('[data-pin=life]').waitFor()
    await page.keyboard.press('Control+b')
    await pane.waitFor({ state: 'hidden' })
    await page.keyboard.press('Control+3')
    await nav('work').locator('.j-composer').waitFor()
    await page.keyboard.press('Control+5')
    await nav('connectors').locator('.cw-jarvis').waitFor()
    await page.keyboard.press('Control+b')
    await page.keyboard.press('Control+1')
    await nav('chat').waitFor()
  })
  await check('快捷键 · Ctrl+Shift+T 打开待办草稿，取消无写入', async () => {
    await page.keyboard.press('Control+Shift+t')
    await page.locator('dialog[open]').getByPlaceholder('待办内容').waitFor()
    await page.keyboard.press('Escape')
    await page.locator('dialog[open]').waitFor({ state: 'hidden' })
    assert.equal(
      await page.evaluate(
        async () => (await window.jarvis.call('life.todo.list', { scope: 'all' })).data.total,
      ),
      0,
    )
  })
  await check('外观 · 非法颜色和宽度不会破坏已保存配置', async () => {
    for (const p of [
      { tone: 'grayish' },
      { sidebarWidth: 0 },
      { sidebarWidth: 1270 },
      { sidebarWidth: 'abc' },
    ])
      assert.ok((await change(p)).error)
    assert.equal((await actual()).sidebarWidth, 230)
    assert.equal((await actual()).tone, 'jade')
  })
}
