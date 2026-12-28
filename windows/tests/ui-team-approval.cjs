'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { root, tag, app }) => {
  const chat = page.locator('main[data-view=chat]')
  const prompt = chat.locator('.j-question')
  const snapshot = async () => page.evaluate(async () => (await window.jarvis.call('chat.list', {})).data)
  const shot = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  const submit = async (el, text) => {
    await el.fill(text)
    await el.press('Enter')
    await prompt.waitFor({ timeout: 12000 })
  }
  await check('主会话 · 组建多客户端团队需要单独确认，不提前派发', async () => {
    assert.equal((await page.evaluate(() => window.jarvis.call('bootstrap', {}))).data.sandbox, true)
    await submit(chat.locator('[aria-label="Ask Jarvis"]'), '模拟协作组拒绝')
    const summary = await prompt.innerText()
    for (const part of [
      'QA Studio',
      'QA Designer',
      'QA Reviewer',
      'QA Checker',
      'QA Writer',
      'Launch',
      'Verification',
      'off',
    ])
      assert(summary.includes(part))
    assert.equal((await snapshot()).boards.length, 0)
    await shot('ask')
  })
  await check('主会话 · 拒绝后没有遗留组、成员或任务', async () => {
    await prompt.locator('button:not(.primary)').click()
    await chat.locator('article.bot').filter({ hasText: 'QA declined' }).waitFor()
    const { boards, items } = await snapshot()
    assert.equal(boards.length, 0)
    assert(!items.some((x) => x.work))
  })
  await check('主会话 · 窄窗同意，仅建立四个待命成员和一个公告板', async () => {
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(920, 640))
    await submit(chat.locator('textarea[aria-label=Message]'), '模拟协作组同意')
    await prompt.getByRole('button', { name: '允许一次' }).click()
    await chat.locator('article.bot').filter({ hasText: 'QA ready' }).waitFor()
    const { boards, items, running } = await snapshot()
    assert.equal(boards.length, 1)
    const members = items.filter((c) => c.work)
    assert.equal(members.length, 4)
    assert(members.every((c) => c.board === boards[0].id && c.scope === 'none' && !running.includes(c.id)))
    await shot('ready')
  })
  await check('主会话 · 重新进入后从侧栏到成员，确认新成员无历史、没有开终端', async () => {
    await page.reload()
    await page.locator('main[data-view=chat] .j-hello').waitFor()
    await page.locator('.j-side').getByText('QA Reviewer', { exact: true }).first().click()
    const pane = page.locator('main[data-view=work] .pane.focused')
    await pane.locator('[data-tour=board]').click()
    await page.locator('dialog[open] [data-qa=pick-section]').waitFor()
    assert.equal(await page.locator('[data-qa=pick-section] option').count(), 3)
    assert.equal(await pane.locator('article,.j-term').count(), 0)
  })
}
