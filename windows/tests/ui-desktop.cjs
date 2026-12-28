'use strict'
// Run only in the disposable QA app. No external program or real clipboard.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function desktop(page, check, { root, tag, profile, app }) {
  const rpc = async (method, p = {}) => {
    const reply = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, p])
    assert.ok(!reply.error, reply.error)
    return reply.data
  }
  const work = page.locator('main[data-view=work]')
  const pane = work.locator('.pane.focused')
  const editor = pane.locator('textarea[aria-label=Message]')
  const mode = (key) => pane.locator('[data-tour=workModes] [data-nav="' + key + '"]')
  const panel = pane.locator('[data-qa=desktop-panel]')
  const draft = panel.locator('textarea')
  const open = panel.locator('[data-qa=desktop-open]')
  const back = panel.locator('[data-qa=desktop-back]')
  const selector = panel.getByLabel('Desktop client', { exact: true })
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const first = 'QA draft · Desktop\nUnsent  '
  const second = first + '\nQA pasted answer'
  let id
  const current = async () => (await rpc('chat.list')).items.find((x) => x.id === id)
  const fit = async () => assert.ok(await panel.evaluate((el) => el.scrollWidth <= el.clientWidth + 1))
  await check('Desktop · QA 工作区只使用模拟客户端', async () => {
    const boot = await rpc('bootstrap')
    assert.equal(boot.sandbox, true)
    assert.equal(path.resolve(boot.root).toLowerCase(), path.resolve(profile).toLowerCase())
    await page.locator('[data-page=work]').click()
    await editor.waitFor()
    id = await pane.getAttribute('data-work-id')
    const c = await current()
    assert.ok(c.work && !c.host && !c.mobile)
    await editor.fill(first)
    await mode('desktop').click()
    await panel.locator('[data-state=simulated]').waitFor()
    assert.equal(await draft.inputValue(), first)
  })
  await check('Desktop · 切换五种客户端不改变聊天身份或触发发送', async () => {
    const before = await current()
    for (const agent of ['codex', 'claude', 'antigravity', 'dsh', 'orca']) {
      await selector.selectOption(agent)
      await panel.locator('[data-state=simulated]').waitFor()
      assert.equal(await selector.inputValue(), agent)
      assert.equal(await draft.inputValue(), first)
      await open.click()
      await panel
        .locator('[data-qa=desktop-notice]')
        .filter({ hasText: /未启动|skipped/ })
        .waitFor()
      await fit()
    }
    const after = await current()
    for (const key of ['agent', 'access', 'cwd', 'host', 'scope', 'sessionId'])
      assert.deepEqual(after[key], before[key])
    assert.equal((await rpc('chat.history', { id })).length, 0)
    await shot('desktop')
  })
  await check('Desktop · 编辑交接草稿后回到原会话，保留换行、光标焦点和客户端选择', async () => {
    await draft.fill(second)
    await back.click()
    assert.equal(await editor.inputValue(), second)
    await page.waitForFunction(() => document.activeElement?.getAttribute('aria-label') === 'Message')
    await mode('desktop').click()
    assert.equal(await selector.inputValue(), 'orca')
    await page.waitForTimeout(690)
    assert.equal((await current()).draft, second)
    await mode('chat').click()
    assert.equal(await editor.inputValue(), second)
  })
  await check('Desktop · 切离标签再返回，仍使用原桌面客户端且不主动启动', async () => {
    await work.locator('[aria-label="New work"]').click()
    await work.locator('[data-tab].picked:not([data-tab="' + id + '"])').waitFor()
    await mode('desktop').click()
    assert.equal(await selector.inputValue(), 'codex')
    await work.locator('[data-tab="' + id + '"]').click()
    await mode('desktop').click()
    assert.equal(await selector.inputValue(), 'orca')
    assert.equal(await draft.inputValue(), second)
    assert.equal(await panel.locator('[data-qa=desktop-notice]').count(), 0)
    await back.click()
  })
  await check('Desktop · 复制仅选中文字或全文，失败不改草稿，不访问系统剪贴板', async () => {
    await mode('desktop').click()
    const samples = await panel.evaluate(async (root) => {
      const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
      const writes = []
      Object.defineProperty(navigator, 'clipboard', {
        configurable: true,
        value: {
          writeText: async (text) => {
            if (writes.length === 2) throw Error('blocked')
            writes.push(text)
          },
        },
      })
      try {
        const field = root.querySelector('textarea')
        const copy = root.querySelector('[data-qa=desktop-copy]')
        field.focus()
        field.setSelectionRange(3, 8)
        copy.click()
        await Promise.resolve()
        field.setSelectionRange(0, 0)
        copy.click()
        await Promise.resolve()
        copy.click()
        return writes
      } finally {
        if (original) Object.defineProperty(navigator, 'clipboard', original)
        else delete navigator.clipboard
      }
    })
    assert.deepEqual(samples, [second.slice(3, 8), second])
    await panel
      .locator('[data-qa=desktop-notice]')
      .filter({ hasText: /无法复制|Could not copy/ })
      .waitFor()
    await back.click()
    assert.equal(await editor.inputValue(), second)
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
  await check('Desktop · 隔离终端来回切换保留同一视图和原有输入', async () => {
    await mode('cli').click()
    const terminal = pane.locator('.xterm-rows')
    await terminal.filter({ hasText: 'Jarvis test terminal' }).waitFor({ timeout: 13000 })
    const previous = await terminal.elementHandle()
    await mode('desktop').click()
    await open.click()
    await mode('cli').click()
    await terminal.waitFor()
    assert.ok(await previous.evaluate((el) => el.isConnected))
    await mode('chat').click()
    assert.equal(await editor.inputValue(), second)
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
  await check('Desktop · 小窗分屏可滚动，两个标签的草稿互不串写', async () => {
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 920, height: 640 }),
    )
    await work.locator('[aria-label="New work"]').click()
    await work.locator('[data-tab].picked:not([data-tab="' + id + '"])').waitFor()
    await editor.fill('QA other workspace')
    await work.locator('[data-qa=arrange-work]').click()
    const picker = page.locator('[data-qa=pane-picker]')
    await picker.locator('[data-add-pane="' + id + '"]').click()
    await picker.locator('button.primary').click()
    await mode('desktop').click()
    await panel.locator('[data-state=simulated]').waitFor()
    await fit()
    await draft.scrollIntoViewIfNeeded()
    assert.equal(await draft.inputValue(), second)
    assert.equal(
      await work.locator('.pane:not(.focused) textarea[aria-label=Message]').inputValue(),
      'QA other workspace',
    )
    await shot('desktop-small')
    await back.click()
    assert.equal(await editor.inputValue(), second)
  })
}
