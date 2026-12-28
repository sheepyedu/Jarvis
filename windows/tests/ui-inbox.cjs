'use strict'
const assert = require('node:assert/strict')
const path = require('node:path'),
  fs = require('node:fs')
module.exports = async (page, check, { app, root, profile, tag }) => {
  const rpc = async (m, p = {}) => {
    const r = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
    if (r.error) throw Error(r.error)
    return r.data
  }
  const shot = async (key) => {
    // Capture the final modal, not an intermediate translucent frame.
    const dialog = page.locator('dialog[open]').last()
    await dialog.evaluate(async (el) => {
      await Promise.allSettled(el.getAnimations().map((a) => a.finished))
      if (getComputedStyle(el).opacity !== '1') throw Error('Unexpected modal transparency')
    })
    await page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  }
  const inbox = page.getByTestId('notice-list'),
    bell = page.locator('[data-qa=inbox]')
  const chat = page.locator('main[data-view=chat]'),
    work = page.locator('main[data-view=work]')
  const settings = page.locator('.j-settings'),
    details = page.locator('[data-qa=notifications-config]')
  const close = async () => {
    await page.keyboard.press('Escape')
    await page.locator('dialog[open]').waitFor({ state: 'hidden' })
  }
  const waitInbox = async (n) =>
    page.waitForFunction(async (n) => (await window.jarvis.call('inbox.list', {})).data.length === n, n)
  const config = async () => {
    await page.locator('[data-page=settings]').click()
    await details.locator('summary').click()
    await details.locator('[data-qa=test-notification]').waitFor()
  }
  const item = (s) => inbox.locator('.inbox-item').filter({ hasText: s }).first()
  let home, w
  await check('收件箱 · 空库默认隐藏系统详情，不创建任何快捷方式', async () => {
    const b = await rpc('bootstrap')
    assert.ok(b.sandbox && !b.settings.notificationDetails)
    assert.equal(path.resolve(b.root).toLowerCase(), path.resolve(profile).toLowerCase())
    await bell.click()
    await inbox.getByText('暂无通知').waitFor()
    await close()
    assert.equal((await rpc('inbox.settings')).shortcut, 'missing')
  })
  await check('收件箱 · 桌面开关与预览、隔离快捷方式、无声测试通知', async () => {
    await config()
    const toggle = settings.getByRole('checkbox', { name: '桌面通知', exact: true })
    await toggle.click()
    await details.locator('[data-qa=test-notification]:disabled').waitFor()
    assert.equal((await rpc('bootstrap')).settings.notify, false)
    assert.ok(await details.locator('[data-qa=test-notification]').isDisabled())
    await toggle.click()
    await details.locator('[data-qa=test-notification]:enabled').waitFor()
    await details.getByRole('checkbox').click()
    await details.locator('input:checked').waitFor()
    await details.locator('[data-qa=install-shortcut]').click()
    await page.waitForFunction(
      async () => (await window.jarvis.call('inbox.settings', {})).data.shortcut === 'ready',
    )
    assert.ok(fs.existsSync(path.join(profile, 'Shortcuts', 'Jarvis.lnk')))
    await details.locator('[data-qa=test-notification]').click()
    await details.getByText('仅写入测试收件箱。').waitFor()
    await shot('options')
    await close()
    await waitInbox(1)
  })
  await check('收件箱 · 收到首页和 Work 后台消息，未读提示按会话显示', async () => {
    await page.locator('[data-page=connectors]').click()
    home = await rpc('chat.create', { title: 'QA Home' })
    w = await rpc('chat.create', { title: 'QA Work', work: true })
    for (const c of [home, w]) await rpc('chat.send', { chatId: c.id, prompt: 'sample ' + c.title })
    await waitInbox(3)
    await bell.getByText('3', { exact: true }).waitFor()
    assert.equal(await page.locator('.j-history .inbox-dot').count(), 2)
    assert.ok(!(await rpc('inbox.list')).some((r) => r.title || r.body))
  })
  await check('收件箱 · 重载、按标题进入原 Work，仅清掉当前未读', async () => {
    await page.reload()
    await bell.getByText('3', { exact: true }).waitFor()
    await bell.click()
    await item('QA Work').waitFor()
    await shot('list')
    await item('QA Work').click()
    await work.locator('.pane.focused article.bot').last().waitFor()
    assert.equal(await work.locator('.pane.focused').getAttribute('data-work-id'), w.id)
    await bell.getByText('2', { exact: true }).waitFor()
  })
  await check('收件箱 · 在 Desktop 收到通知，点击返回聊天，未发送内容不被接收令牌替换', async () => {
    const pane = work.locator('.pane.focused')
    await pane.locator('[data-nav=desktop]').click()
    const draft = pane.locator('[data-qa=desktop-panel] textarea')
    await rpc('chat.send', { chatId: w.id, prompt: 'another turn' })
    await waitInbox(4)
    await draft.fill('保留待处理内容')
    await bell.click()
    await item('QA Work').click()
    await pane.locator('.j-composer textarea').waitFor()
    assert.equal(await pane.locator('.j-composer textarea').inputValue(), '保留待处理内容')
    assert.equal((await rpc('chat.history', { id: w.id })).length, 4)
    await bell.getByText('2', { exact: true }).waitFor()
  })
  await check('收件箱 · 首页回复重命名联动，消息可筛选和清除未读', async () => {
    await rpc('chat.edit', { id: home.id, patch: { title: 'QA renamed' } })
    await page.locator('.j-history').filter({ hasText: 'QA renamed' }).waitFor()
    await bell.click()
    await inbox.getByText('只看未读').click()
    await item('QA renamed').click()
    await chat.locator('article.bot').last().waitFor()
    await bell.getByText('1', { exact: true }).waitFor()
    await bell.click()
    await inbox.locator('[data-qa=read-all]').click()
    await inbox.getByText('只看未读').click()
    await inbox.getByText('没有未读通知').waitFor()
    await close()
    assert.equal((await rpc('inbox.list')).filter((v) => !v.read).length, 0)
  })
  await check('收件箱 · 删除会话撤销旧记录，过期点击不激活其他聊天', async () => {
    const id = (await rpc('inbox.list')).find((x) => x.chatId === w.id).id
    await rpc('chat.remove', { id: w.id })
    assert.equal(await rpc('inbox.resolve', { id }), null)
    await bell.click()
    await item('QA renamed').waitFor()
    assert.equal(await item('QA Work').count(), 0)
    assert.equal(await inbox.locator('.inbox-item').count(), 2)
    await close()
  })
  await check('收件箱 · 英文小窗、设置重载、已创建快捷方式可再次检查', async () => {
    await rpc('preferences', { lang: 'en' })
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(920, 640))
    await page.reload()
    await config()
    await details.getByText('Start menu shortcut ready.').waitFor()
    assert.equal(await details.getByRole('checkbox').isChecked(), true)
    assert.ok(await settings.evaluate((e) => e.scrollWidth <= e.clientWidth + 1))
    await close()
    await bell.click()
    await inbox.getByText('Test notification').waitFor()
    assert.ok(await inbox.evaluate((e) => e.scrollWidth <= e.clientWidth + 1))
    await shot('compact')
    await close()
  })
}
