'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
module.exports = async (page, check, { profile, app }) => {
  const side = page.locator('[data-page="work"]')
  const pane = page.locator('main[data-view="work"] .pane.focused')
  const editor = pane.locator('textarea[aria-label="Message"]')
  const folder = pane.locator('.j-status button').nth(1)
  const input = async (value) => {
    await editor.fill(value)
    await editor.press('Enter')
  }
  const workdir = (name) => path.join(profile, name)
  const pick = async (name) =>
    app.evaluate(
      ({ dialog }, target) => {
        dialog.showOpenDialog = async () => ({ filePaths: target ? [target] : [], canceled: !target })
      },
      name && workdir(name),
    )
  const waitDraft = (value) =>
    page.waitForFunction(
      (value) =>
        document.querySelector('main[data-view="work"] .pane.focused textarea[aria-label="Message"]')
          ?.value === value,
      value,
    )
  const current = async () => (await page.evaluate(() => window.jarvis.call('chat.list', {}))).data.items[0]
  await check('草稿 · 工具栏移动工作目录时临时草稿分开保存', async () => {
    fs.mkdirSync(workdir('QA-A'))
    fs.mkdirSync(workdir('QA-B'))
    await side.click()
    await pick('QA-B')
    await folder.click()
    await folder.filter({ hasText: 'QA-B' }).waitFor()
    await editor.fill('saved in B')
    await pick('QA-A')
    await folder.click()
    await folder.filter({ hasText: 'QA-A' }).waitFor()
    await waitDraft('')
    assert.equal((await current()).savedDrafts[0].text, 'saved in B')
  })
  await check('草稿 · /folder 取消后不更改目录和内容', async () => {
    await pick(null)
    await input('/folder')
    assert.equal((await current()).cwd, workdir('QA-A'))
    await folder.filter({ hasText: 'QA-A' }).waitFor()
    await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))))
    assert.equal(await editor.inputValue(), '/folder')
  })
  await check('草稿 · /folder 返回目标目录不会在下一帧被清空', async () => {
    await pick('QA-B')
    await input('/folder')
    await folder.filter({ hasText: 'QA-B' }).waitFor()
    await waitDraft('saved in B')
    const c = await current()
    assert.equal(c.draft, 'saved in B')
    assert.ok(!c.savedDrafts?.some((v) => v.text === '/folder'))
  })
  await check('草稿 · 刷新恢复目录和内容，历史中没有命令', async () => {
    const c = await current()
    await page.reload()
    await page.locator('[data-chat="' + c.id + '"]').click()
    await folder.filter({ hasText: 'QA-B' }).waitFor()
    await waitDraft('saved in B')
    const history = await page.evaluate((id) => window.jarvis.call('chat.history', { id }), c.id)
    assert.equal(history.data.length, 0)
  })
  await check('草稿 · 附件授权仅对当前本地聊天可用，重载渲染器后草稿可发', async () => {
    const file = workdir('Outside space.txt')
    fs.writeFileSync(file, 'QA only')
    await pick('Outside space.txt')
    await pane.locator('[title="添加附件"]').click()
    await pane.locator('.j-files').getByText('Outside space.txt').waitFor()
    const c = await current()
    assert.deepEqual(c.draftAttachments, [file])
    const other = await page.evaluate(() => window.jarvis.call('chat.create', { work: true }))
    const denied = await page.evaluate((args) => window.jarvis.call('files.info', args), {
      file,
      chatId: other.data.id,
    })
    assert.ok(denied.error)
    await page.reload()
    await page.locator('[data-chat="' + c.id + '"]').click()
    await pane.locator('.j-files').getByText('Outside space.txt').waitFor()
    await waitDraft('saved in B')
    await editor.fill('QA-before-reload')
    await page.reload()
    await page.locator('[data-chat="' + c.id + '"]').click()
    await waitDraft('QA-before-reload')
    await pane.locator('.j-files').getByText('Outside space.txt').waitFor()
    await editor.press('Enter')
    await pane.locator('article.bot').filter({ hasText: '已收到' }).waitFor({ timeout: 8000 })
  })
}
