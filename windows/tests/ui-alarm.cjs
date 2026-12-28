'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function alarm(page, check, { root, tag }) {
  const pane = page.locator('main[data-view=work] .pane.focused')
  const editor = pane.locator('textarea[aria-label=Message]')
  const modal = page.locator('dialog.lf-modal[open]')
  const section = page.locator('main[data-view=todos] .lf-page')
  const label = 'QA-TIMER-WALL-CLOCK'
  let deadline, tab
  await check('实钟 · 新建 Work 会话，选择 DSH 和单次任务', async () => {
    await page.locator('[data-page=work]').click()
    const client = pane.locator('[aria-label=Agent]')
    await client.selectOption('dsh')
    await pane.locator('.j-empty .work-clients button[aria-pressed=true]').filter({ hasText: 'DSH' }).waitFor()
    tab = await page.locator('[data-tab].picked').getAttribute('data-tab')
    await editor.fill('/schedule ' + label)
    await editor.press('Enter')
    await modal.locator('[data-qa=work-timer-scope]').filter({ hasText: 'dsh' }).waitFor()
    assert.equal(await modal.locator('select').inputValue(), 'once')
  })
  await check('实钟 · 在原生日期输入框指定下一分钟，无手动运行', async () => {
    deadline = Math.ceil((Date.now() + 12000) / 60000) * 60000
    const local = new Date(deadline - new Date(deadline).getTimezoneOffset() * 60000)
      .toISOString()
      .slice(0, 16)
    await modal.locator('[type=datetime-local]').fill(local)
    await modal.locator('footer [type=submit]').click()
    await section.getByText(label).waitFor()
    assert.equal(await page.locator('.j-history').filter({ hasText: label }).count(), 0)
    console.log('scheduled', deadline, 'wait', deadline - Date.now())
  })
  await check('实钟 · 在其他页面等自动触发，按时出现单条回复', async () => {
    await page.locator('[data-page=memory]').click()
    const chat = page.locator('.j-history').filter({ hasText: label })
    await chat.waitFor({ timeout: 91000 })
    const lag = Date.now() - deadline
    console.log('visible after target ms', lag)
    assert.ok(lag >= 0 && lag < 18000)
    await chat.click()
    await pane
      .locator('article.bot')
      .filter({ hasText: '已收到。' + label })
      .waitFor({ timeout: 12000 })
    assert.equal(await page.locator('[data-tab].picked').getAttribute('data-tab'), tab)
    assert.equal(await pane.locator('[aria-label=Agent]').inputValue(), 'dsh')
    await page.screenshot({ path: path.join(root, 'screens', tag + '-timer.png') })
  })
  await check('实钟 · 跨过第二个后台轮询，任务已停用，只有一条回执', async () => {
    await new Promise((done) => setTimeout(done, 5500))
    assert.equal(await pane.locator('article.mine').count(), 1)
    assert.equal(await pane.locator('article.bot').count(), 1)
    await page.locator('[data-page=chat]').click()
    await page.locator('[data-nav=todos]').click()
    await section
      .locator('.lf-seg')
      .first()
      .getByText(/定时任务/)
      .click()
    await section.getByText(/已停用/).waitFor()
    await section.getByText(label).click()
    await modal
      .locator('summary')
      .filter({ hasText: /执行记录 · 1/ })
      .waitFor()
  })
}
