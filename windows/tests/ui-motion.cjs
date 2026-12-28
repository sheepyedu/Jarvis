'use strict'
// Isolated renderer. Instrument DOM motion, not the physical display or network stream.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { root, tag, app }) => {
  const resize = (w) =>
    app.evaluate(
      ({ BrowserWindow }, w) =>
        BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width: w, height: 640 }),
      w,
    )
  const controls = page.locator('.j-top .j-seg')
  const current = (key) => page.locator('main[data-view="' + key + '"]')
  const btn = (key) => controls.locator('button[data-nav="' + key + '"]')
  const canvas = page.locator('.j-home canvas')
  const settle = () =>
    page.waitForFunction(() => {
      const c = document.querySelector('.j-home canvas')
      return !!c && c.width === Math.floor(Math.min(c.clientWidth * 1.4, 2100))
    })
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const box = () => controls.evaluate((el) => Array.from(el.children, (b) => b.getBoundingClientRect().x))
  const matches = () =>
    page.waitForFunction(() => {
      const el = document.querySelector('.j-top .j-seg'),
        chosen = el.querySelector('.chosen')
      const style = getComputedStyle(el, '::before'),
        r = chosen.getBoundingClientRect()
      return (
        Math.abs(new DOMMatrix(style.transform).m41 + el.getBoundingClientRect().x + 4 - r.x) < 1 &&
        Math.abs(parseFloat(style.width) - r.width) < 1
      )
    })
  await check('动效 · 初次绘制与选中位置，进入减弱动态效果', async () => {
    await matches()
    await settle()
    await page.emulateMedia({ reducedMotion: 'reduce' })
    await page.waitForFunction(() =>
      Array.from(document.querySelectorAll('.j-orbit')).every((el) =>
        el.getAnimations().every((a) => a.playState === 'paused'),
      ),
    )
    assert.equal(await controls.evaluate((el) => getComputedStyle(el, '::before').transitionDuration), '0s')
  })
  await check('动效 · 隐藏首页拖动 16 次不新建画布，返回后按实际宽度重绘', async () => {
    const width = await canvas.evaluate((el) => el.width)
    await btn('todos').click()
    await current('todos').waitFor()
    for (let i = 0; i < 16; i++) await resize(920 + i * 6)
    await page.waitForTimeout(180)
    assert.equal(await canvas.evaluate((el) => el.width), width)
    await btn('chat').click()
    await settle()
    assert.notEqual(await canvas.evaluate((el) => el.width), width)
  })
  await check('动效 · 连续 24 次变更窗口尺寸，背景收敛到最后一帧', async () => {
    await canvas.evaluate((el) => {
      window.bitmapUpdates = 0
      window.watchBitmap = new MutationObserver((entries) => (window.bitmapUpdates += entries.length))
      window.watchBitmap.observe(el, { attributes: true, attributeFilter: ['width'] })
    })
    for (let i = 0; i < 24; i++) await resize(960 + 6 * i)
    await settle()
    const n = await page.evaluate(() => {
      window.watchBitmap.disconnect()
      return window.bitmapUpdates
    })
    console.log('Resize changes 24 · canvas paints', n)
    assert(n >= 1 && n < 24)
  })
  await check('光带 · 每次换画布尺寸时同一帧已经含有像素，不显示黑色空帧', async () => {
    await canvas.evaluate((el) => {
      const probe = document.createElement('canvas')
      probe.width = probe.height = 12
      const ctx = probe.getContext('2d', { willReadFrequently: true })
      window.resizeSamples = []
      window.watchResizePixels = new MutationObserver(() => {
        ctx.clearRect(0, 0, 12, 12)
        ctx.drawImage(el, 0, 0, 12, 12)
        const px = ctx.getImageData(0, 0, 12, 12).data
        window.resizeSamples.push(px.some((v, i) => i % 4 !== 3 && v > 8))
      })
      window.watchResizePixels.observe(el, { attributes: true, attributeFilter: ['width', 'height'] })
    })
    for (const width of [970, 1300, 1196]) {
      await resize(width)
      await page.waitForFunction((w) => document.documentElement.clientWidth === w, width)
      await settle()
    }
    const frames = await page.evaluate(() => {
      window.watchResizePixels.disconnect()
      return window.resizeSamples
    })
    assert.ok(frames.length >= 3 && frames.every(Boolean), JSON.stringify(frames))
  })
  for (const lang of ['zh', 'en']) {
    await check('动效 · ' + lang + ' 最大侧栏、最小窗口及分段按钮点击区域', async () => {
      const r = await page.evaluate(
        (lang) => window.jarvis.call('preferences', { lang, sidebarWidth: 420 }),
        lang,
      )
      assert(!r.error, r.error)
      await page.emulateMedia({ reducedMotion: 'no-preference' })
      await page.waitForFunction((lang) => document.documentElement.lang === lang, lang)
      for (const width of [900, 1072, 1220, 1440]) {
        await resize(width)
        await page.waitForFunction((w) => document.documentElement.clientWidth === w, width)
        await matches()
        assert(
          await controls.evaluate((el) => {
            const right = el.nextElementSibling.getBoundingClientRect().left
            return (
              el.getBoundingClientRect().right <= right &&
              Array.from(el.children).every((b) => {
                const r = b.getBoundingClientRect()
                return (
                  b.scrollWidth <= b.clientWidth + 1 &&
                  b.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2))
                )
              })
            )
          }),
        )
      }
      await resize(900)
      await page.waitForFunction(() => document.documentElement.clientWidth === 900)
      await matches()
      const before = await box()
      for (const p of ['dream', 'todos', 'review', 'chat']) {
        await btn(p).click()
        await current(p).waitFor()
        assert.equal(await btn(p).getAttribute('aria-pressed'), 'true')
        assert.deepEqual(await box(), before)
      }
      await matches()
      await shot('compact-' + lang)
    })
  }
  await check('动效 · 快速来回切换 80 次后只有当前页面能获得焦点', async () => {
    const result = await controls.evaluate(async (el) => {
      const tabs = Array.from(el.children)
      for (let i = 0; i < 80; i++) {
        tabs[(i + 1) % 4].click()
        await new Promise((r) => requestAnimationFrame(r))
        if (
          document.querySelectorAll('main:not([inert])').length !== 1 ||
          !tabs[(i + 1) % 4].classList.contains('chosen')
        )
          return i
      }
      return 80
    })
    assert.equal(result, 80)
    await matches()
    await page.keyboard.press('Control+l')
    assert(
      await page
        .locator('.j-hello [aria-label="Ask Jarvis"]')
        .evaluate((el) => el === document.activeElement),
    )
  })
}
