'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function (page, check, { root, tag }) {
  const work = page.locator('main[data-view=work]'),
    active = work.locator('.pane.focused'),
    tab = work.locator('[data-tab].picked')
  const editor = active.locator('textarea[aria-label=Message]'),
    client = active.locator('select[aria-label=Agent]'),
    mode = (k) => active.locator('[data-tour=workModes] [data-nav=' + k + ']')
  const term = active.locator('.xterm-screen'),
    output = active.locator('.xterm-rows'),
    confirm = page.locator('[data-qa=confirm-terminal]')
  const send = async (text) => {
    await editor.fill(text)
    await editor.press('Enter')
  }
  const modal = page.locator('dialog.lf-modal[open]')
  let id
  await check('Work · 切换客户端，旧草稿不带到下一客户端', async () => {
    await page.locator('[data-page=work]').click()
    id = await tab.getAttribute('data-tab')
    await editor.fill('note-A')
    await client.selectOption('claude')
    await active.locator('.j-empty .work-clients button[aria-pressed=true]').filter({ hasText: 'Claude' }).waitFor()
    assert.equal(await editor.inputValue(), '')
  })
  await check('Work · 返回原客户端恢复独立草稿', async () => {
    await editor.fill('note-B')
    await client.selectOption('codex')
    await active.locator('.j-empty .work-clients button[aria-pressed=true]').filter({ hasText: 'Codex' }).waitFor()
    await page.waitForFunction(
      () => document.querySelector('.pane.focused textarea[aria-label=Message]').value === 'note-A',
    )
  })
  await check('终端 · 在 ConPTY 中输入工作目录查询', async () => {
    await mode('cli').click()
    await output.filter({ hasText: 'Jarvis test terminal' }).waitFor({ timeout: 10000 })
    await term.click()
    await page.keyboard.type('pwd')
    await page.keyboard.press('Enter')
    await output.filter({ hasText: 'Workspace' }).waitFor()
    await term.evaluate((e) => (e.dataset.alive = 'same'))
  })
  await check('终端 · 打开新标签，返回后进程与输出保留', async () => {
    await work.locator('[aria-label="New work"]').click()
    await editor.waitFor()
    await work.locator('[data-tab="' + id + '"]').click()
    await output.filter({ hasText: 'Workspace' }).waitFor()
    assert.equal(await term.getAttribute('data-alive'), 'same')
  })
  await check('终端 · 关闭标签前取消，进程保留', async () => {
    await tab.locator('button').click()
    await confirm.waitFor()
    await page.keyboard.press('Escape')
    await output.filter({ hasText: 'Workspace' }).waitFor()
  })
  await check('终端 · 切换客户端取消，保持原会话', async () => {
    await client.selectOption('claude')
    await confirm.waitFor()
    await page.keyboard.press('Escape')
    assert.equal(await client.inputValue(), 'codex')
    assert.equal(await term.getAttribute('data-alive'), 'same')
  })
  await check('终端 · 确认切换客户端，结束原终端并恢复草稿', async () => {
    await client.selectOption('claude')
    await confirm.click()
    await editor.waitFor()
    await page.waitForFunction(
      () => document.querySelector('.pane.focused textarea[aria-label=Message]').value === 'note-B',
    )
    assert.equal(await term.count(), 0)
  })
  await check('定时任务 · /schedule 携带指令，保存前可核对绑定和权限', async () => {
    await send('/schedule QA-Bound-Work')
    await modal.locator('[data-qa=work-timer-scope]').filter({ hasText: 'claude' }).waitFor()
    assert.equal(await modal.locator('textarea').inputValue(), 'QA-Bound-Work')
    await page.screenshot({ path: path.join(root, 'screens', tag + '-bound.png') })
    await modal.locator('footer button[type=submit]').click()
    await modal.waitFor({ state: 'hidden' })
  })
  await check('定时任务 · 执行后回到原 Work 客户端，不新建会话', async () => {
    await page.getByRole('button', { name: '立即执行', exact: true }).click()
    await page.locator('.j-history').filter({ hasText: 'QA-Bound-Work' }).click()
    await active
      .locator('article.bot')
      .filter({ hasText: '已收到。QA-Bound-Work' })
      .waitFor({ timeout: 10000 })
    assert.equal(await client.inputValue(), 'claude')
    assert.equal(await tab.getAttribute('data-tab'), id)
  })
  await check('分支 · 用户消息恢复为待编辑草稿，不自动发送', async () => {
    await active.locator('article.mine [title=从此处分支]').click()
    await work.locator('[data-tab].picked:not([data-tab="' + id + '"])').waitFor()
    assert.equal(await editor.inputValue(), 'QA-Bound-Work')
    assert.equal(await active.locator('article').count(), 0)
  })
}
