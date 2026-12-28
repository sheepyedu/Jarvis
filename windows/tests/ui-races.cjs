'use strict'
// Run via ui-run.cjs with the isolated Windows QA build. Interactions go
// through visible controls. Read-only IPC checks are fences for queued events
// and assert durable state across renderer reloads.
const assert = require('node:assert/strict')
module.exports = async function races(page, check) {
  const active = (name) => page.locator('main[data-view="' + name + '"]')
  const home = active('chat')
  const hero = home.locator('[aria-label="Ask Jarvis"]')
  const work = active('work')
  const pane = work.locator('.pane.focused')
  const message = (owner) => owner.locator('textarea[aria-label="Message"]')
  const editor = message(pane)
  const current = work.locator('[data-tab].picked')
  const modal = page.locator('dialog.lf-modal[open]')
  const dialog = page.locator('dialog.j-modal[open]')
  const scope = (owner) => owner.locator('[data-tour="scope"]')
  const enter = async (field, text) => {
    await field.fill(text)
    await field.press('Enter')
  }
  const peek = async (m, p = {}) => {
    const reply = await page.evaluate(([method, payload]) => window.jarvis.call(method, payload), [m, p])
    assert.ok(!reply.error, reply.error)
    return reply.data
  }
  const settled = () =>
    page.evaluate(
      () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)))),
    )
  const dismiss = async () => {
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'hidden' })
    assert.equal((await peek('life.schedule.list')).items.length, 0)
  }
  const duration = async (minutes) => {
    const at = await modal
      .locator('input[type=datetime-local]')
      .evaluate((el) => Date.parse(el.value) - Date.now())
    // The time editor displays local minutes, so seconds are hidden.
    assert.ok(
      at > (minutes - 1) * 60000 - 10000 && at < minutes * 60000 + 10000,
      'Unexpected timer offset ' + at,
    )
  }
  let chatId
  await check('首页 · 只有时长的定时指令保留五分钟、等待补正文', async () => {
    assert.equal((await peek('bootstrap')).sandbox, true)
    await enter(hero, '/timer 5m')
    await modal.waitFor()
    await duration(5)
    assert.equal(await modal.locator('textarea').inputValue(), '')
    assert.ok(await modal.locator('footer [type=submit]').isDisabled())
    await dismiss()
  })
  await check('导航 · 创建会话与切换记忆页相邻时最后一次导航有效', async () => {
    await page.locator('[data-page=chat]').click()
    await hero.waitFor()
    await page.evaluate(() => {
      document.querySelector('[data-qa=new]').click()
      document.querySelector('[data-page=memory]').click()
    })
    await active('memory').getByTestId('life-memory').waitFor()
    const list = await peek('chat.list')
    assert.equal(list.items.length, 1)
    await settled()
    assert.ok(await active('memory').isVisible())
    assert.equal((await peek('chat.history', { id: list.items[0].id })).length, 0)
  })
  await check('首页 · 记忆设为关闭，转交 Work 只复制草稿且权限不扩大', async () => {
    await page.locator('[data-page=chat]').click()
    await page.locator('[data-qa=new]').click()
    await scope(home).click()
    const off = dialog.locator('.j-option').filter({ hasText: /不使用记忆|None/ })
    await off.click()
    await scope(home)
      .filter({ hasText: /不使用记忆|No memory/ })
      .waitFor()
    await enter(message(home), '/work QA-draft-only')
    await editor.waitFor()
    chatId = await current.getAttribute('data-tab')
    assert.equal(await editor.inputValue(), 'QA-draft-only')
    assert.match(await scope(pane).innerText(), /不使用记忆|No memory/)
    const c = (await peek('chat.list')).items.find((row) => row.id === chatId)
    assert.equal(c.scope, 'none')
    assert.equal(c.access, 'read')
    assert.ok(!c.sessionId)
    assert.equal((await peek('chat.history', { id: chatId })).length, 0)
  })
  await check('Work · /timer 在保存前准确显示原权限，取消不会生成定时任务', async () => {
    await enter(editor, '/timer 15m QA-scope')
    const binding = modal.locator('[data-qa=work-timer-scope]')
    await binding.waitFor()
    assert.match(await binding.innerText(), /codex[\s\S]*read[\s\S]*none/)
    assert.equal(await modal.locator('textarea').inputValue(), 'QA-scope')
    await duration(15)
    await dismiss()
    await page.locator('[data-page=work]').click()
    await editor.waitFor()
    assert.equal(await current.getAttribute('data-tab'), chatId)
  })
  await check('Work · 停止和排队回执交错不自动执行新指令', async () => {
    await enter(editor, '模拟提问 QA-stop-A')
    await pane.locator('.j-question').waitFor({ timeout: 10000 })
    await editor.fill('QA-delayed-queue-B')
    // Same renderer task: both handlers see the original running turn.
    // Main handles stop before the stale queue request arrives.
    await pane.evaluate((el) => {
      const stop = el.querySelector('.j-toolbar .j-send:not([data-qa])')
      const send = el.querySelector('.j-toolbar [data-qa=send]')
      if (!stop || !send) throw Error('Missing active turn controls')
      stop.click()
      send.click()
    })
    await pane.locator('article.bot .j-error').waitFor()
    await settled()
    const rows = await peek('chat.history', { id: chatId })
    assert.equal(rows.length, 2)
    assert.equal(rows[0].content, '模拟提问 QA-stop-A')
    assert.equal(rows[1].running, false)
    const pending = await pane.locator('.j-queued').filter({ hasText: 'QA-delayed-queue-B' }).count()
    assert.ok(
      pending === 1 || (await editor.inputValue()) === 'QA-delayed-queue-B',
      'Input vanished after cancellation',
    )
    if (pending) await pane.locator('[data-qa=queue-delete]').click()
    else await editor.fill('')
    await pane.locator('.j-queued').waitFor({ state: 'hidden' })
  })
  await check('Work · 窗口重载后会话和消息不重复，仍可主动继续', async () => {
    await page.reload()
    await page.locator('.j-history[data-chat="' + chatId + '"]').click()
    await pane.locator('article.bot .j-error').waitFor()
    assert.equal((await peek('chat.history', { id: chatId })).length, 2)
    await enter(editor, 'QA-explicit-resume')
    await pane
      .locator('article.bot')
      .filter({ hasText: '已收到。QA-explicit-resume' })
      .waitFor({ timeout: 10000 })
    const rows = await peek('chat.history', { id: chatId })
    assert.deepEqual(
      rows.filter((row) => row.role === 'user').map((row) => row.content),
      ['模拟提问 QA-stop-A', 'QA-explicit-resume'],
    )
  })
  await check('终端 · 聊天页取消权限变更，原进程与只读权限保持', async () => {
    const mode = (k) => pane.locator('[data-tour=workModes] [data-nav=' + k + ']')
    await mode('cli').click()
    const output = pane.locator('.xterm-rows')
    await output.filter({ hasText: 'Jarvis test terminal' }).waitFor({ timeout: 10000 })
    await pane.locator('.xterm-screen').click()
    await page.keyboard.type('echo QA-running-terminal')
    await page.keyboard.press('Enter')
    await output.filter({ hasText: 'QA-running-terminal' }).waitFor()
    await mode('chat').click()
    await pane.locator('.j-toolbar button[title="访问权限"],.j-toolbar button[title="Permissions"]').click()
    await dialog
      .locator('.j-option')
      .filter({ hasText: /完全访问|Full access/ })
      .click()
    await page.locator('[data-qa=confirm-terminal]').waitFor()
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'hidden' })
    const c = (await peek('chat.list')).items.find((row) => row.id === chatId)
    assert.equal(c.access, 'read')
    await mode('cli').click()
    await output.filter({ hasText: 'QA-running-terminal' }).waitFor()
  })
}
