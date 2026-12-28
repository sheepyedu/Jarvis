'use strict'
// Run in the dedicated Jarvis test profile only. No agent install,
// microphone, pairing, external application or SSH operation is requested.
const assert = require('node:assert/strict')
const path = require('node:path')

module.exports = async function settingsParity(page, check, { app, root, tag }) {
  const rpc = (method, payload = {}) =>
    page.evaluate(
      async ([method, payload]) => {
        const result = await window.jarvis.call(method, payload)
        if (result.error) throw Error(result.error)
        return result.data
      },
      [method, payload],
    )
  const boot = await rpc('bootstrap')
  assert.equal(boot.sandbox, true, 'requires a freshly created test profile')
  assert.equal(boot.settings.hosts.length, 0)
  const before = boot.settings
  const phone = await rpc('phone.status')
  assert.equal(phone.sandbox, true)
  assert.equal(phone.enabled, false)
  assert.equal(phone.devices.length, 0)
  const main = page.locator('dialog[open]:has(.j-settings)')
  const config = main.locator('.j-config')
  const tabs = main.locator('aside [data-settings]')
  const host = { host: 'desktop-settings.invalid', port: 22, cwd: '~/sample', user: 'qa', identityFile: '' }
  const shot = async (name) =>
    page.screenshot({
      path: path.join(root, 'screens', tag + '-settings-' + name + '.png'),
      mask: [
        page.locator('.j-settings[data-selected=about] .j-config p'),
        page.locator('.agent-config input'),
      ],
    })
  const resize = async (width, height) => {
    await app.evaluate(
      ({ BrowserWindow }, [width, height]) =>
        BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width, height }),
      [width, height],
    )
    await page.waitForFunction(
      ([w, h]) => Math.abs(innerWidth - w) < 4 && Math.abs(innerHeight - h) < 4,
      [width, height],
    )
  }
  const loaded = async (dlg) =>
    dlg.evaluate(async (el) => {
      await document.fonts.ready
      const config = el.querySelector('.j-config')
      const transitions = [...el.getAnimations(), ...(config?.getAnimations() || [])]
      await Promise.allSettled(transitions.map((a) => a.finished))
      await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)))
    })
  const fit = async (dlg) => {
    await loaded(dlg)
    const result = await dlg.evaluate((el) => {
      const rect = el.getBoundingClientRect()
      const content = el.querySelector('.j-config') || el.querySelector('.j-sheet > section')
      const outside = [...el.querySelectorAll('aside,button,input,select,summary,details,form')].filter(
        (e) => {
          const box = e.getBoundingClientRect()
          return box.width > 0 && box.height > 0 && (box.x < rect.x - 1 || box.right > rect.right + 1)
        },
      )
      return {
        centered:
          Math.abs(rect.x + rect.width / 2 - innerWidth / 2) <= 1 &&
          Math.abs(rect.y + rect.height / 2 - innerHeight / 2) <= 1,
        visible: rect.left >= 0 && rect.right <= innerWidth && rect.top >= 0 && rect.bottom <= innerHeight,
        outside: outside.length,
        overflow: Math.max(0, content.scrollWidth - content.clientWidth),
      }
    })
    assert.ok(result.centered && result.visible, 'settings dialog must be centered and on screen')
    assert.equal(result.outside, 0, 'interactive controls clipped')
    assert.ok(result.overflow <= 2, 'unexpected horizontal scroll')
  }
  try {
    for (const [lang, theme, width, height] of [
      ['zh', 'dark', 1160, 748],
      ['en', 'light', 900, 620],
    ]) {
      await resize(width, height)
      await rpc('preferences', { name: 'QA', lang, theme, hosts: [host] })
      await page.waitForFunction(
        ([lang, theme]) =>
          document.documentElement.lang === lang &&
          document.documentElement.classList.contains('light') === (theme === 'light'),
        [lang, theme],
      )
      await page.locator('[data-page=settings]').click()
      await main.waitFor()
      assert.equal(await tabs.count(), 6)
      let first, top
      for (const tab of ['general', 'voice', 'hosts', 'phone', 'agents', 'about']) {
        await check('Settings · ' + lang + ' · ' + tab, async () => {
          await main.locator('[data-settings=' + tab + ']').click()
          await main.locator('.j-settings[data-selected=' + tab + ']').waitFor()
          assert.equal(await main.locator('aside [aria-current=page]').count(), 1)
          if (tab === 'agents') {
            await config.locator('details.agent-config summary').first().click()
            await config.locator('[aria-label=CLI]').first().waitFor()
          }
          if (tab === 'phone') await config.getByTestId('phone-settings').waitFor()
          if (tab === 'voice') await config.getByTestId('voice-preferences').waitFor()
          await fit(main)
          const geometry = await main.evaluate((dlg) => {
            const nav = dlg.querySelector('aside')
            const panel = dlg.querySelector('.j-config')
            const head = panel.querySelector('.desk-identity') || panel.children[1]
            const positions = [...nav.querySelectorAll('[data-settings]')].map(
              (el) => el.getBoundingClientRect().left,
            )
            return {
              positions,
              gap: head.getBoundingClientRect().top - nav.getBoundingClientRect().bottom,
              paths: [...panel.querySelectorAll('.agent-config > form input[aria-label]')]
                .slice(0, 2)
                .map((e) => e.getBoundingClientRect().left),
              scrollTop: panel.scrollTop,
              overflow: nav.scrollWidth - nav.clientWidth,
            }
          })
          assert.ok(geometry.overflow <= 1, 'settings tab strip overflowed')
          assert.ok(geometry.scrollTop <= 1, 'new page inherited previous scroll')
          if (!first) first = geometry.positions
          const drift = Math.max(...first.map((x, i) => Math.abs(x - geometry.positions[i])))
          assert.ok(drift <= 2, 'tab moved by ' + Math.round(drift) + ' px')
          if (tab !== 'about') {
            if (top == null) top = geometry.gap
            assert.ok(
              Math.abs(top - geometry.gap) <= 3,
              'page top padding drifted by ' + Math.round(geometry.gap - top) + ' px',
            )
          }
          if (tab === 'agents') {
            assert.equal(geometry.paths.length, 2)
            assert.ok(
              Math.abs(geometry.paths[0] - geometry.paths[1]) <= 1,
              'desktop path labels do not align',
            )
          }
          if (tab === 'about') {
            const delta = await config.evaluate((el) => {
              const box = el.getBoundingClientRect()
              const range = document.createRange()
              range.selectNodeContents(el.querySelector('h2:not(.desk-sr)'))
              const title = range.getBoundingClientRect()
              return Math.abs(box.x + box.width / 2 - (title.x + title.width / 2))
            })
            assert.ok(delta <= 3, 'about heading is not centered')
          }
          await shot(lang + '-' + tab)
          if (tab === 'hosts') {
            await config.locator('[data-qa=remote-service]').click()
            const nested = page.locator('dialog[open]').nth(1)
            await nested.waitFor()
            await fit(nested)
            await nested.locator('[data-qa=remote-install]').click()
            await nested.locator('[data-qa=remote-confirm]').waitFor()
            await fit(nested)
            await shot(lang + '-confirmation')
            await page.keyboard.press('Escape')
            await nested.waitFor({ state: 'hidden' })
            assert.equal(await main.locator('.j-settings').getAttribute('data-selected'), 'hosts')
          }
          if (tab === 'phone') {
            await config.getByTestId('phone-settings').locator('details summary').click()
            await fit(main)
          }
          if (tab === 'general') {
            const boxes = await config.evaluate((el) => {
              const get = (selector) => el.querySelector(selector).getBoundingClientRect()
              const label = get('[aria-label=Language]')
              const left = get('[aria-label=Language] option[value=zh]')
              const right = get('[aria-label=Language] option[value=en]')
              return {
                aligned: Math.abs(get('.sp-profile').width - get('[data-qa=permissions]').width) < 2,
                segments:
                  left.width > 30 &&
                  right.width > 30 &&
                  right.left >= left.right - 1 &&
                  left.left >= label.left - 1 &&
                  right.right <= label.right + 1 &&
                  Math.abs(left.y - right.y) < 1 &&
                  right.bottom <= label.bottom + 1,
              }
            })
            assert.ok(boxes.aligned, 'system permissions do not span the profile card')
            assert.ok(boxes.segments, 'language segments must both be visible')
            await config.locator('[data-qa=permissions]').click()
            await page.locator('[data-qa=permissions-sheet]').waitFor()
            await page.keyboard.press('Escape')
            await page.locator('[data-qa=permissions-sheet]').waitFor({ state: 'hidden' })
            await config.locator('[data-qa=notifications-config] summary').click()
            await fit(main)
          }
          await config.evaluate((el) => {
            el.scrollTop = el.scrollHeight
          })
        })
      }
      await main.locator('.desk-done').click()
      await main.waitFor({ state: 'hidden' })
    }
  } finally {
    await rpc('preferences', {
      name: before.name,
      theme: before.theme,
      lang: before.lang,
      hosts: before.hosts,
    })
  }
}
