'use strict'
// Exercise the same editor against each provider (isolated QA peers only).
// Do not use the user's clipboard: insertText sends text directly to Chromium.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function nativeClients(page, check, { profile }) {
  const boot = await page.evaluate(async () => (await window.jarvis.call('bootstrap', {})).data)
  assert.equal(boot.sandbox, true)
  assert.equal(path.resolve(boot.root), path.resolve(profile))
  await page.locator('[data-page=work]').click()
  const pane = page.locator('main[data-view=work] .pane.focused')
  const id = await pane.getAttribute('data-work-id')
  const editor = pane.locator('textarea[aria-label=Message]')
  const shared = '仅 Work 草稿，不能进入第三方会话'
  await editor.fill(shared)
  await pane.locator('[data-nav=desktop]').click()
  const panel = pane.locator('[data-qa=desktop-panel]')
  const pick = (key) => panel.locator('[data-qa="' + key + '"]')
  const input = pick('native-input')
  const ready = () => panel.locator('[data-qa=native-input]:enabled').waitFor()
  const outcome = (key) => panel.locator('[data-turn="' + key + '"]').waitFor({ timeout: 15000 })
  const send = async (text) => {
    await ready()
    await input.fill(text)
    await pick('native-send').click()
    await pick('native-confirm').click()
  }
  for (const agent of ['antigravity', 'dsh', 'claude', 'codex']) {
    const text = '777 · 原生草稿 ' + agent
    await check(agent + ' · 导入历史，输入数字及中文，不切页或串入 Work 草稿', async () => {
      await panel.getByLabel('Desktop client', { exact: true }).selectOption(agent)
      await pick('desktop-native').click()
      await pick('native-session').nth(1).click()
      await ready()
      assert.equal(await input.inputValue(), '')
      await input.click()
      await page.keyboard.type('777')
      await page.keyboard.insertText(' · 原生草稿 ' + agent)
      assert.equal(await input.inputValue(), text)
      assert.ok(await input.evaluate((el) => document.activeElement === el))
      assert.equal(await pane.getAttribute('data-work-id'), id)
      assert.equal(await pane.locator('[data-turn]').count(), 0)
      assert.equal(await page.locator('main[data-view]').count(), 1)
    })
    await check(agent + ' · 手动取消、再确认、刷新，仅收到一条回复', async () => {
      await input.press('Enter')
      await pick('native-cancel').click()
      assert.equal(await input.inputValue(), text)
      await input.press('Enter')
      await pick('native-confirm').click()
      await outcome('done')
      await ready()
      await pick('native-reload').click()
      const log = pick('native-log')
      await log.getByText('已收到。' + text, { exact: true }).waitFor()
      assert.equal((await log.innerText()).split('已收到。' + text).length, 2)
      assert.ok(!(await log.innerText()).includes(shared))
    })
    await check(agent + ' · 中途断流显示失败且允许恢复原文', async () => {
      await send('模拟断线')
      await outcome('failed')
      await ready()
      await panel.locator('[data-turn=failed] button').last().click()
      assert.equal(await input.inputValue(), '模拟断线')
    })
    await check(agent + ' · 失败后重新输入、模拟耗尽额度，未自动重发', async () => {
      await send('模拟错误')
      await outcome('failed')
      await ready()
      assert.match(await panel.locator('[data-turn=failed]').innerText(), /额度|quota/i)
      await pick('desktop-launcher').click()
      assert.equal(await panel.locator('textarea').inputValue(), shared)
      const history = await page.evaluate(
        async (id) => (await window.jarvis.call('chat.history', { id })).data,
        id,
      )
      assert.equal(history.length, 0)
    })
  }
}
