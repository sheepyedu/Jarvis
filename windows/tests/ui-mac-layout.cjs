'use strict'
// Matching SwiftUI logical sizes. Exercise the production renderer with
// isolated accounts, including an empty connector orbit.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { app, root, profile, tag }) => {
  const rpc = async (m, p = {}) => {
    const r = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
    assert(!r.error, r.error)
    return r.data
  }
  const boot = await rpc('bootstrap')
  assert.ok(boot.sandbox && path.resolve(boot.root) === path.resolve(profile))
  assert.deepEqual((await rpc('connectors.orbit')).items, [])
  const settled = () =>
    page.evaluate(async () => {
      await document.fonts.ready
      await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))
      await Promise.all(
        document
          .getAnimations()
          .filter((a) => a.playState === 'running' && a.effect.getTiming().iterations === 1 && a.effect.getComputedTiming().endTime<500 && !a.effect.target.closest('[inert]'))
          .map((a) => Promise.race([a.finished.catch(() => {}),new Promise(r=>setTimeout(r,600))])),
      )
    })
  const size = async (w, h) => {
    await app.evaluate(
      ({ BrowserWindow }, [w, h]) => BrowserWindow.getAllWindows()[0].setContentSize(w, h),
      [w, h],
    )
    await page.waitForFunction(([w, h]) => innerWidth === w && innerHeight === h, [w, h])
  }
  const capture = async (name) => {
    await settled()
    await page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  }
  const go = async (id) => {
    if (['todos', 'review', 'dream'].includes(id)) {
      if (!(await page.locator('.j-top').isVisible())) await page.locator('[data-page=chat]').click()
      await page.locator('.j-top [data-nav=' + id + ']').click()
    } else await page.locator('[data-page=' + id + ']').click()
    const pane = page.locator('main[data-view=' + id + ']')
    await pane
      .locator(
        {
          chat: '.j-hello',
          memory: '.mp-welcome',
          work: '.work-intro',
          connectors: '.cw-jarvis',
          todos: '.todo-filter',
          review: '.rv h1',
          dream: '.dp-summary',
        }[id],
      )
      .first()
      .waitFor()
    return pane
  }
  const centered = async (d) => {
    await d.waitFor()
    await settled()
    const rect = await d.evaluate((el) => {
      const b = el.getBoundingClientRect()
      return [
        b.x + b.width / 2 - innerWidth / 2,
        b.y + b.height / 2 - innerHeight / 2,
        b.left,
        b.top,
        el.scrollWidth - el.clientWidth,
      ]
    })
    assert.ok(
      rect.slice(0, 2).every((x) => Math.abs(x) < 2) && rect.slice(2, 4).every((x) => x >= 0) && rect[4] < 3,
      JSON.stringify(rect),
    )
  }
  const close = async () => {
    await page.keyboard.press('Escape')
    await page.locator('dialog[open]').first().waitFor({ state: 'detached' })
  }
  await rpc('preferences', { name: 'Taylor', theme: 'dark', lang: 'zh', sidebarWidth: 230 })
  const dialog = page.locator('dialog[open]').first()
  for (const [w, h, lang] of [
    [1160, 748, 'zh'],
    [1020, 670, 'en'],
    [900, 620, 'zh'],
  ]) {
    await size(w, h)
    await rpc('preferences', { lang, sidebarWidth: w === 900 ? 239 : 230 })
    await page.waitForFunction((lang) => document.documentElement.lang.startsWith(lang), lang)
    for (const name of ['chat', 'todos', 'review', 'dream', 'memory', 'connectors', 'work']) {
      await check('同尺寸 ' + w + '×' + h + ' ' + lang + ' · ' + name + ' 主区就绪与控件边界', async () => {
        const pane = await go(name)
        await capture(w + '-' + name)
        const defects = await pane.evaluate((el) => {
          const errors = []
          if (el.scrollWidth > el.clientWidth + 2) errors.push('overflow')
          const side = document.querySelector('.j-side').getBoundingClientRect()
          const rb = el.getBoundingClientRect()
          if (Math.abs(side.right - rb.left) > 2 || Math.abs(rb.right - innerWidth) > 2)
            errors.push('content bounds')
          const actual = el.querySelector('.lf-page,.cw-root,.workspace,.j-home')
          if (!actual || actual.scrollWidth > actual.clientWidth + 2) errors.push('page width')
          const row = document.querySelector('.j-top:not([hidden]) .j-seg')?.getBoundingClientRect()
          if (row && Math.abs((row.left + row.right - rb.left - rb.right) / 2) > 1)
            errors.push('switcher alignment')
          if (row && row.right > document.querySelector('.j-top>.j-line').getBoundingClientRect().left)
            errors.push('switcher overlap')
          return errors
        })
        assert.deepEqual(defects, [])
      })
    }
    await check('同尺寸 ' + w + ' · Work 快捷任务只写草稿，四客户端切换可用', async () => {
      const area = page.locator('main[data-view=work] .pane.focused')
      const editor = area.locator('textarea[aria-label=Message]')
      const sel = area.locator('select[aria-label=Agent]')
      const group = area.locator('.work-clients button')
      assert.equal(await group.count(), 4)
      for (const [i, key] of [
        [1, 'antigravity'],
        [2, 'claude'],
        [3, 'dsh'],
        [0, 'codex'],
      ]) {
        await group.nth(i).click()
        await area.locator('.work-clients button[aria-pressed=true]').nth(0).waitFor()
        await page.waitForFunction(
          (k) => document.querySelector('.pane.focused select[aria-label=Agent]')?.value === k,
          key,
        )
        assert.equal(await sel.inputValue(), key)
      }
      await editor.fill('QA')
      await area.locator('.work-suggestions button').first().click()
      assert.ok((await editor.inputValue()).startsWith('QA\n'))
      assert.equal((await rpc('chat.history', { id: await area.getAttribute('data-work-id') })).length, 0)
      await editor.fill('')
    })
    for (const p of ['general', 'hosts', 'phone', 'voice', 'agents', 'about']) {
      await check('面板居中 ' + w + ' · ' + p, async () => {
        if (!(await dialog.count())) await page.locator('[data-page=settings]').click()
        await dialog.locator('[data-settings=' + p + ']').click()
        await dialog.locator('.j-settings[data-selected=' + p + '] .j-config').waitFor()
        await centered(dialog)
        const widths = await dialog
          .locator('.j-settings,.j-settings>aside,.j-config')
          .evaluateAll((els) => els.map((e) => e.scrollWidth - e.clientWidth))
        assert.ok(
          widths.every((n) => n < 3),
          JSON.stringify(widths),
        )
        if (w === 1160 || p === 'general') await capture(w + '-' + p)
      })
    }
    await close()
    for (const [name, selector] of [
      ['sidebar-editor', '[data-qa=edit-sidebar]'],
      ['quick', '.j-search'],
      ['inbox', '[data-qa=inbox]'],
      ['todo', '[data-testid=life-todo-add]'],
      ['memory-card', '[data-testid=life-memory-add]'],
    ]) {
      await check('面板居中 ' + w + ' · ' + name, async () => {
        if (name === 'todo') await go('todos')
        if (name === 'memory-card') await go('memory')
        await page.locator(selector).first().click()
        await centered(dialog)
        if (w === 1160) await capture(w + '-' + name)
        await close()
      })
    }
  }
  await size(1160, 748)
  await rpc('preferences', { theme: 'light', lang: 'zh', sidebarWidth: 230 })
  await page.waitForFunction(() => document.documentElement.classList.contains('light'))
  for (const name of ['chat', 'memory', 'todos', 'review', 'dream', 'work', 'connectors'])
    await check('浅色对照 · ' + name, async () => {
      await go(name)
      await capture('light-' + name)
    })
}
