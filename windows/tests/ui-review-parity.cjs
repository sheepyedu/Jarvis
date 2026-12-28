'use strict'
// Headless local rendering using the real renderer bundle, SQLite and the
// sandbox agent. All assets and records are synthetic or from this project.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const assert = require('node:assert/strict')
const project = path.resolve(__dirname, '..')
async function test() {
  const { chromium } = require('playwright-core')
  const { createAgents } = require('../desktop/agents.cjs')
  const { createLife } = require('../desktop/life.cjs')
  const { createStore } = require('../desktop/chats.cjs')

  const { build } = await import('vite')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'review-ui-'))
  const output = process.env.REVIEW_QA_OUT || path.join(root, 'screens')
  fs.mkdirSync(output, { recursive: true })
  const dist = path.join(root, 'dist')
  const store = createStore(root)
  const agents = createAgents({ root, sandbox: true })
  const life = createLife({ root, sandbox: true, agents, autoTick: false, emit: () => {} })
  let browser
  try {
    await build({
      root: project,
      base: './',
      configFile: false,
      cacheDir: path.join(root, 'cache'),
      logLevel: 'error',
      build: { outDir: dist, emptyOutDir: true, target: 'chrome140', chunkSizeWarningLimit: 1800 },
    })
    browser = await chromium.launch({
      ...(process.env.PARITY_CHROMIUM
        ? { executablePath: process.env.PARITY_CHROMIUM }
        : { channel: 'chrome' }),
      headless: true,
      args: [
        '--disable-background-networking',
        '--disable-extensions',
        '--disable-sync',
        '--host-resolver-rules=MAP * ~NOTFOUND',
      ],
    })
    const page = await browser.newPage({ viewport: { width: 1160, height: 748 } })
    page.setDefaultTimeout(4500)
    const errors = []
    page.on('pageerror', (e) => {
      errors.push(e.message)
      console.error(e.message)
    })
    await page.route('**/*', (r) => {
      const url = new URL(r.request().url())
      if (url.origin !== 'https://fixture.invalid') return r.abort()
      const file = path.join(dist, url.pathname === '/' ? 'index.html' : url.pathname)
      if (!file.startsWith(dist + path.sep) || !fs.existsSync(file)) return r.abort()
      return r.fulfill({ path: file })
    })
    const settings = {
      ...store.prefs(),
      name: 'Taylor',
      guided: { review: true, dream: true, chat: true, memory: true },
    }
    const boot = {
      settings,
      root,
      sandbox: true,
      version: 'QA',
      systemDark: true,
      host: 'QA',
      systemTone: '#5555ee',
    }
    await page.exposeFunction('invoke', async (m, p = {}) => {
      try {
        if (m === 'bootstrap') return { data: boot }
        if (m === 'chat.list') return { data: { items: [], running: [], boards: [] } }
        if (m === 'connectors.orbit') return { data: { items: [], sample: true } }
        if (m === 'inbox.list') return { data: [] }
        if (m === 'inbox.ready') return { data: true }
        if (m.startsWith('life.')) return { data: await life.handle(m.slice(5), p) }
        throw Error('unexpected ' + m)
      } catch (e) {
        errors.push(m + ' ' + e.message)
        return { error: e.message }
      }
    })
    await page.addInitScript(() => {
      const subs = {}
      window.fire = (k, p) => {
        for (const fn of subs[k] || []) fn(p)
      }
      window.jarvis = {
        call: (m, p) => window.invoke(m, p),
        on: (k, f) => {
          ;(subs[k] ??= new Set()).add(f)
          return () => subs[k].delete(f)
        },
      }
    })
    await page.goto('https://fixture.invalid')
    const active = page.locator('main[data-view] .lf-page')
    const button = (name) => active.getByRole('button', { name, exact: true })
    const modal = page.locator('dialog.lf-modal[open]').last()
    const go = async (name) => {
      await page.locator('[data-nav=' + name + ']').click()
      await page.locator('main[data-view=' + name + '] .rp').waitFor()
    }
    const update = () => page.evaluate(() => window.fire('life.change', {}))
    const shot = async (name) => {
      await page.waitForTimeout(280)
      const target = (await modal.isVisible()) ? modal : active
      const fits = await target.evaluate((e) =>
        [
          e,
          ...e.querySelectorAll(
            '.lf-shell, .rp-scroll, .dp-grid, .rv-actions, .lf-seg, .rv-date, .lf-card, .dp-nav',
          ),
        ]
          .filter((el) => el.scrollWidth > el.clientWidth + 2)
          .map((el) => [el.className, el.scrollWidth, el.clientWidth]),
      )
      await page.screenshot({ path: path.join(output, name + '.png') })
      assert.deepEqual(fits, [], name + ' overflow ' + JSON.stringify(fits))
    }
    const submit = async () => {
      await modal.locator('button[type=submit]').click()
      await modal.waitFor({ state: 'hidden' })
    }
    const close = async () => {
      await page.keyboard.press('Escape')
      await modal.waitFor({ state: 'hidden' })
    }
    await go('review')
    await active.locator('.rv-empty').waitFor()
    await shot('review')
    await button('前一天').click()
    assert.ok(await button('后一天').isEnabled())
    const initialDate = await active.locator('input[type=date]').inputValue()
    for (const [hour, phase] of [
      [6, 'dawn'],
      [10, 'day'],
      [18, 'dusk'],
      [22, 'night'],
    ]) {
      const now = new Date()
      now.setHours(hour, 0, 0, 0)
      await page.clock.setFixedTime(now)
      await page.evaluate(() => window.dispatchEvent(new Event('focus')))
      await active.locator('.rv-sky[data-sky=' + phase + ']').waitFor()
      assert.equal(await active.locator('input[type=date]').inputValue(), initialDate)
      if (phase === 'night') {
        await page.waitForTimeout(900)
        await shot('review-night')
      }
    }
    await page.clock.setFixedTime(new Date())
    await button('后一天').click()
    await go('dream')
    await active.locator('.dp-library button').nth(4).waitFor()
    await shot('dream')
    await button('整理设置').click()
    await shot('settings')
    await modal.locator('input[type=number]').first().fill('60')
    await submit()
    await active.getByTestId('life-dream-start').click()
    await shot('consent')
    await close()
    const at = Date.now()
    const sources = ['jarvis', 'codex', 'github', 'browser', 'claude', 'calendar', 'dsh']
    await life.handle('event.ingest', {
      items: Array.from({ length: 72 }, (_, i) => ({
        id: String(i),
        at: at - (i + 1) * Math.min(180000, Math.max(1, (at - new Date().setHours(0, 0, 0, 0)) / 76)),
        source: sources[i % sources.length],
        mine: true,
        title: '核对项目进度 ' + i,
        body: '复查界面样本',
      })),
    })
    await life.handle('dream.first', { confirm: true, sources, wait: true })
    await update()
    await active.locator('.dp-moment').first().waitFor()
    await shot('dream-full')
    await button('暂停').click()
    await button('继续').waitFor()
    assert.ok(await active.getByTestId('life-dream-start').isDisabled())
    await button('继续').click()
    await button('暂停').waitFor()
    await button('前一天').click()
    await active.locator('.dp-quiet').waitFor()
    await button('后一天').click()
    await active.locator('.dp-moment').first().waitFor()
    await button('查看时间线').click()
    await button('来源').first().click()
    await modal.locator('.lf-box').first().waitFor()
    await close()
    await active.locator('input[type=search]').fill('ZZZ')
    await active.getByText('没有匹配的事件').waitFor()
    await active.locator('input[type=search]').fill('')
    await shot('timeline')
    await button('运行记录').click()
    await active.locator('section.lf-card summary').first().click()
    await active.getByTestId('dream-detail').waitFor()
    await shot('runs')
    await active.locator('.lf-seg button').filter({ hasText: '消息' }).click()
    await button('标为已读').first().click()
    await button('标为已读').first().waitFor({ state: 'hidden' })
    await go('review')
    await active.locator('.lf-heat-grid').first().waitFor()
    assert.equal(await active.locator('.rv-bars span').count(), 24)
    await active.locator('.lf-heat-grid').first().focus()
    await page.keyboard.press('End')
    assert.equal(await active.locator('.lf-heat-grid i[data-selected]').count(), sources.length)
    await page.keyboard.press('Escape')
    await shot('review-full')
    await button('复盘来源').click()
    await shot('review-sources')
    await close()
    await button('编辑').click()
    await modal.locator('textarea').fill('完成复盘界面校对。')
    await submit()
    await active.getByText('完成复盘界面校对。').waitFor()
    await button('保存到私密生活记忆').click()
    await submit()
    const saved = await life.handle('memory.list', { scope: 'all', category: 'life' })
    assert.ok(saved.items.some((m) => m.isPrivate && m.body.includes('完成复盘界面校对。')))
    for (const label of ['日报', '周报', '月报']) {
      await button(label).click()
      await button('生成报告').click()
      for (let i = 0; i < 180; i++) {
        if (!(await life.handle('dream.state')).running) break
        await page.waitForTimeout(50)
      }
      await update()
      await button('重新生成').waitFor()
      await button('历史记录').click()
      await modal.locator('.lf-box').first().click()
      await modal.waitFor({ state: 'hidden' })
    }
    await button('重新生成').click()
    for (let i = 0; i < 180; i++) {
      if (!(await life.handle('dream.state')).running) break
      await page.waitForTimeout(50)
    }
    await update()
    await active.locator('article small').filter({ hasText: 'v2' }).first().waitFor()
    await shot('report')
    await button('版本对比').click()
    await modal.getByRole('button', { name: 'v1', exact: true }).click()
    await modal.locator('article').waitFor()
    await modal.locator('summary').filter({ hasText: '来源覆盖' }).click()
    await modal.locator('details').filter({ hasText: 'codex' }).waitFor()
    await modal.getByRole('button', { name: 'v2', exact: true }).click()
    await modal.getByRole('button', { name: '内容变化', exact: true }).click()
    await shot('comparison')
    await close()
    await button('活动与手记').click()
    settings.lang = 'en'
    settings.theme = 'light'
    await page.evaluate((boot) => window.fire('preferences', boot), boot)
    await page.emulateMedia({ reducedMotion: 'reduce' })
    const wave = active.locator('canvas.rv-wave')
    await page.waitForTimeout(60)
    const still = await wave.evaluate((c) => c.toDataURL())
    await page.waitForTimeout(120)
    assert.equal(await wave.evaluate((c) => c.toDataURL()), still)
    for (const width of [940, 730, 570]) {
      await page.setViewportSize({ width, height: 664 })
      await go('review')
      await shot('review-' + width)
      await go('dream')
      await active.locator('.lf-seg button').first().click()
      await shot('dream-' + width)
    }
    assert.deepEqual(errors, [])
    console.log(
      'PASS Review and Dreaming · day, sources, notes, private memory, reports, history, timeline, audit, responsive views',
    )
  } finally {
    await browser?.close()
    life.dispose()
    agents.dispose()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  }
}
if (require.main === module)
  test().catch((e) => {
    console.error(e)
    process.exitCode = 1
  })

// Packaged Windows smoke via ui-run.cjs <tag> review-parity. This uses
// the same selector contract and never starts a provider or a Dreaming pass.
module.exports = async function reviewParity(page, check, { root, tag, app }) {
  const main = page.locator('main[data-view]')
  const go = async (key) => {
    await page.locator('[data-nav=' + key + ']').click()
    await page.locator('main[data-view=' + key + '] .rp').waitFor()
  }
  const shot = async (label) => {
    const surface = main.locator('.lf-page')
    await surface.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))))
    assert.ok(await surface.evaluate((e) => e.scrollWidth <= e.clientWidth + 2))
    await page.screenshot({ path: path.join(root, 'screens', tag + '-' + label + '.png') })
  }
  const setSize = (width, height) =>
    app.evaluate(({ BrowserWindow }, bounds) => BrowserWindow.getAllWindows()[0].setBounds(bounds), {
      x: 0,
      y: 0,
      width,
      height,
    })
  await check('复盘 · 山景、小时统计与固定操作栏', async () => {
    assert.equal(await page.evaluate(async () => (await window.jarvis.call('bootstrap')).data.sandbox), true)
    await setSize(1160, 748)
    await go('review')
    await main.locator('.rv-sky[data-sky]').waitFor()
    await main.locator('.rv-bars span').nth(23).waitFor()
    await shot('review')
    await main.getByRole('button', { name: '复盘来源', exact: true }).click()
    await page.locator('dialog.lf-modal[open] .lf-grid label').first().waitFor()
    await shot('sources')
    await page.keyboard.press('Escape')
    await page.locator('dialog.lf-modal[open]').waitFor({ state: 'hidden' })
  })
  await check('整理 · 双栏脉络、日期切换与设置', async () => {
    await go('dream')
    await main.locator('.dp-library button').nth(4).waitFor()
    await shot('dream')
    await main.getByRole('button', { name: '前一天', exact: true }).click()
    await main.getByRole('button', { name: '后一天', exact: true }).click()
    await main.getByRole('button', { name: '整理设置', exact: true }).click()
    await page.locator('dialog.lf-modal[open] .rp-config').first().waitFor()
    await shot('settings')
    await page.keyboard.press('Escape')
  })
  await check('整理与复盘 · 小窗口布局及减弱动效', async () => {
    await setSize(940, 664)
    await page.emulateMedia({ reducedMotion: 'reduce' })
    await shot('compact-dream')
    await go('review')
    await shot('compact-review')
  })
}
