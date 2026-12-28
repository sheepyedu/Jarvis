'use strict'
const path = require('node:path'),
  assert = require('node:assert/strict')
module.exports = async function (page, check, { root, app, tag }) {
  const card = page.locator('.j-tour:popover-open')
  const move = async (k) => {
    if (['dream', 'todos', 'review'].includes(k)) {
      if (!(await page.locator('.j-top').isVisible())) await page.locator('[data-page=chat]').click()
      await page
        .locator('[data-nav=' + k + ']')
        .first()
        .click()
    } else await page.locator('[data-page=' + k + ']').click()
  }
  const rect = async () =>
    card.evaluate((el) => {
      const a = el.getBoundingClientRect(),
        b = document.querySelector('.j-target')?.getBoundingClientRect()
      return {
        within: a.x >= 0 && a.y >= 0 && a.right <= innerWidth && a.bottom <= innerHeight,
        anchor: !!b,
        hit: el.contains(document.elementFromPoint(a.left + 25, a.top + 25)),
      }
    })
  async function stage(k, n, count) {
    await card
      .locator('small')
      .getByText('0' + n + ' / 0' + count)
      .waitFor()
    await page
      .waitForFunction(() => document.querySelector('.j-target')?.getBoundingClientRect().height > 0, null, {
        timeout: 1500,
      })
      .catch(() => {})
    const r = await rect()
    assert.ok(r.anchor && r.within && r.hit, 'position ' + JSON.stringify(r))
    if (k === 'dream' && n === 2) await page.locator('[data-tour=dream-settings].j-target').waitFor()
    await card.locator('[data-qa=next]').click()
  }
  const counts = { chat: 4, connectors: 7, work: 4, memory: 2, todos: 3, review: 1, dream: 2 }
  for (const [k, count] of Object.entries(counts)) {
    await move(k)
    for (let n = 1; n <= count; n++) await check(k + ' tour step ' + n, () => stage(k, n, count))
    await check(k + ' complete', async () => {
      await card.waitFor({ state: 'hidden' })
      if (k === 'connectors') await page.locator('dialog[open] [data-tour=done]').click()
      await page.reload()
      await move(k)
      await page.locator('main[data-view=' + k + ']').waitFor()
      assert.equal(await card.count(), 0)
    })
  }
  await check('Language switch and reset', async () => {
    await page.locator('.j-profile').click()
    await page.locator('[aria-label=Language]').selectOption('en')
    await page.getByText('Show tours again').click()
    await card.waitFor()
  })
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(910, 650))
  for (const [k, count] of Object.entries(counts)) {
    await move(k)
    await check(k + ' interrupted before skip', async () => {
      await card.waitFor()
      if (count > 1) await stage(k, 1, count)
      await page.reload()
      await move(k)
      await card.getByText('01 / 0' + count).waitFor()
      await card.locator('[data-qa=skip]').click()
      await card.waitFor({ state: 'hidden' })
    })
    await check(k + ' English · compact', async () => {
      await page.reload()
      await move(k)
      await page.locator('main[data-view=' + k + ']').waitFor()
      assert.equal(await card.count(), 0)
      await page.screenshot({ path: path.join(root, 'screens', tag + '-en-' + k + '.png') })
    })
  }
}
