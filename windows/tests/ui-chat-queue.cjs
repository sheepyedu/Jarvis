'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

// No store writes or application RPCs: the test moves through visible controls.
// The only fixture outside the built-in responder is a harmless local text file.
module.exports = async function queue(page, check, { root, tag, profile }) {
  const app = page.locator('main[data-view=work]')
  const active = app.locator('.pane.focused')
  const tabs = app.locator('[data-tab]')
  const editor = active.locator('textarea[aria-label="Message"]')
  const queued = active.locator('.j-queued')
  const bot = active.locator('article.bot').last()
  const dialog = page.locator('dialog[open]').last()
  const question = active.locator('.j-question')
  const stopping = active.locator('.j-toolbar .j-send:not([data-qa])')
  const mode = active.locator('[data-qa=busy-mode]')
  const selected = () => app.locator('[data-tab].picked').getAttribute('data-tab')
  const tab = (id) => app.locator('[data-tab="' + id + '"]')
  const screenshot = (label) =>
    page.screenshot({ path: path.join(root, 'screens', tag + '-' + label + '.png') })
  const type = async (text) => {
    await editor.fill(text)
    await editor.press('Enter')
  }
  const item = (txt) => queued.filter({ hasText: txt })
  const idle = () => stopping.waitFor({ state: 'hidden', timeout: 10000 })
  const answered = async (text) => {
    await bot.filter({ hasText: text }).waitFor({ timeout: 12000 })
    await idle()
  }
  const ask = async (text) => {
    await type('模拟提问 ' + text)
    await question.locator('input[type=radio]').first().waitFor()
  }
  const accept = async () => {
    await question.locator('input[type=radio]').first().check()
    await question.locator('button.primary').click()
  }
  const create = async () => {
    const prev = await selected()
    await app.locator('[aria-label="New work"]').click()
    await app.locator('[data-tab].picked:not([data-tab="' + prev + '"])').waitFor()
    await active.locator('.j-empty').waitFor()
    return selected()
  }
  const drag = async (from, to, right = false) => {
    const bounds = await to.boundingBox()
    assert.ok(bounds)
    await from.dragTo(to, {
      targetPosition: {
        x: Math.round(bounds.width * (right ? 0.8 : 0.2)),
        y: Math.min(110, Math.round(bounds.height / 2)),
      },
    })
  }
  let one, two, three
  await check('排队 · QA 独立配置进入 Work', async () => {
    assert.match(await page.locator('.j-profile').innerText(), /QA/)
    await page.locator('[data-page=work]').click()
    await editor.waitFor()
    one = await selected()
    assert.ok(one)
  })
  await check('排队 · 未回答前不能提交空的单选题', async () => {
    await ask('queue-A')
    assert.ok(await question.locator('button.primary').isDisabled())
    assert.equal(await mode.inputValue(), 'queue')
  })
  await check('排队 · 等待用户回答时连续排两条', async () => {
    await type('排队保留 1')
    await item('排队保留 1').waitFor()
    await type('取消测试 2')
    await item('取消测试 2').waitFor()
    assert.equal(await queued.count(), 2)
    assert.equal(await active.locator('article.mine').count(), 1)
    assert.equal(await editor.inputValue(), '')
    await screenshot('pending')
  })
  await check('排队 · 移除单条不影响其他消息', async () => {
    await item('取消测试 2').locator('[data-qa=queue-delete]').click()
    await item('取消测试 2').waitFor({ state: 'hidden' })
    assert.equal(await queued.count(), 1)
    assert.ok(await question.isVisible())
  })
  await check('排队 · 切换标签后回复原问题', async () => {
    await question.locator('input[type=radio]').last().check()
    assert.ok(await question.locator('button.primary').isEnabled())
    two = await create()
    await tab(one).click()
    await item('排队保留 1').waitFor()
    await question.waitFor()
    assert.ok(await question.locator('input[type=radio]').last().isChecked())
    assert.ok(await question.locator('button.primary').isEnabled())
    await accept()
    await answered('已收到。排队保留 1')
    assert.equal(await queued.count(), 0)
    assert.equal(await active.locator('article.mine').filter({ hasText: '取消测试 2' }).count(), 0)
  })
  await check('排队 · 消息使用量按客户端回执显示', async () => {
    await bot.locator('[data-qa=usage]').waitFor()
    assert.match(await bot.locator('[data-qa=usage]').innerText(), /\d+ tokens/)
  })
  await check('排队 · 自动发送严格按输入顺序执行', async () => {
    await ask('queue-B')
    for (const prompt of ['次序 A', '次序 B']) {
      await type(prompt)
      await item(prompt).waitFor()
    }
    await accept()
    await answered('已收到。次序 B')
    const rows = await active.locator('article.mine .j-bubble').allTextContents()
    assert.deepEqual(rows.slice(-2), ['次序 A', '次序 B'])
  })
  await check('排队 · 停止后不自动发送未处理消息', async () => {
    await ask('stop')
    await type('等待手动确认')
    await item('等待手动确认').waitFor()
    await stopping.click()
    await idle()
    await item('等待手动确认').locator('[data-qa=queue-resume]').waitFor()
    assert.equal(await active.locator('article.mine').filter({ hasText: '等待手动确认' }).count(), 0)
  })
  await check('排队 · 手动放行后保留新的输入草稿', async () => {
    await editor.fill('独立草稿')
    await item('等待手动确认').locator('[data-qa=queue-resume]').click()
    await answered('已收到。等待手动确认')
    assert.equal(await editor.inputValue(), '独立草稿')
  })
  await check('排队 · 稍早一轮的重新编辑定位原请求', async () => {
    const previous = active.locator('article.bot .j-error').last()
    await previous.locator('button').click()
    assert.equal(await editor.inputValue(), '模拟提问 stop')
    await editor.fill('')
  })
  await check('排队 · 本轮可切换为即时补充', async () => {
    await type('模拟慢速 steer')
    await bot.locator('.j-progress').filter({ hasText: '正在等待测试指令' }).waitFor()
    await mode.selectOption('steer')
    await type('steer-check')
    await answered('已接收补充：steer-check')
    assert.equal(await queued.count(), 0)
  })
  await check('排队 · 新回合恢复默认排队模式', async () => {
    await ask('queue-default')
    assert.equal(await mode.inputValue(), 'queue')
    await question.locator('button:not(.primary)').click()
    await answered('选择：跳过')
  })
  await check('Work · 真实文件拖入输入框', async () => {
    const file = path.join(profile, '队列附件.txt')
    fs.writeFileSync(file, 'Windows QA\n临时附件，用于检查路径恢复。\n', 'utf8')
    const client = await page.context().newCDPSession(page)
    try {
      const box = await editor.boundingBox()
      const position = {
        x: box.x + 30,
        y: box.y + 12,
        data: { items: [], files: [file], dragOperationsMask: 1 },
      }
      for (const type of ['dragEnter', 'dragOver', 'drop'])
        await client.send('Input.dispatchDragEvent', { type, ...position })
    } finally {
      await client.detach()
    }
    await active.locator('.j-files').filter({ hasText: '队列附件.txt' }).waitFor()
  })
  await check('Work · 切走再切回后文字和附件草稿保留', async () => {
    await editor.fill('带附件的草稿')
    await tab(two).click()
    await active.locator('.j-empty').waitFor()
    await tab(one).click()
    await active.locator('.j-files').filter({ hasText: '队列附件.txt' }).waitFor()
    assert.equal(await editor.inputValue(), '带附件的草稿')
  })
  await check('Work · 发送并预览刚才的本机附件', async () => {
    await editor.press('Enter')
    await answered('带附件的草稿')
    await active.locator('article.mine .j-file button').first().click()
    await dialog.locator('pre').filter({ hasText: 'Windows QA' }).waitFor()
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'hidden' })
  })
  await check('Work · 可选择非私密的工作及个人记忆', async () => {
    await active.locator('[data-tour=scope]').click()
    await dialog.locator('.j-option').filter({ hasText: '工作与个人' }).click()
    await active.locator('[data-tour=scope]').filter({ hasText: '非私密记忆' }).waitFor()
  })
  await check('Work · Orca 桌面入口独立于聊天客户端', async () => {
    await active.locator('[data-nav=desktop]').click()
    await active.getByLabel('Desktop client').selectOption('orca')
    await active.locator('h2').filter({ hasText: 'Orca Desktop' }).waitFor()
    await active.locator('.j-center button.primary:visible').click()
    assert.equal(await active.getByLabel('Agent', { exact: true }).inputValue(), 'codex')
  })
  await check('Work · Orca 终端入口使用隔离响应器', async () => {
    await active.locator('[data-nav=cli]').click()
    await active
      .locator('.xterm-rows')
      .filter({ hasText: 'Jarvis test terminal' })
      .waitFor({ timeout: 12000 })
    await active.getByLabel('Terminal client').selectOption('orca')
    await page.locator('[data-qa=confirm-terminal]').click()
    assert.equal(await active.getByLabel('Terminal client').inputValue(), 'orca')
    await active
      .locator('.xterm-rows')
      .filter({ hasText: 'Jarvis test terminal' })
      .waitFor({ timeout: 12000 })
    await active.locator('[data-nav=chat]').click()
    assert.equal(await active.getByLabel('Agent', { exact: true }).inputValue(), 'codex')
  })
  await check('分屏 · 拖动标签创建两栏', async () => {
    await drag(tab(two), active, true)
    await app.locator('.pane').nth(1).waitFor()
    assert.equal(await app.locator('.pane').count(), 2)
    assert.equal(await selected(), two)
  })
  await check('分屏 · 调节边界并用键盘细调', async () => {
    const divider = app.locator('.divider')
    const bounds = await divider.boundingBox()
    assert.ok(bounds && bounds.width > 0)
    await page.mouse.move(bounds.x + 3, bounds.y + bounds.height * 0.5)
    await page.mouse.down()
    await page.mouse.move(bounds.x + 68, bounds.y + bounds.height * 0.5, { steps: 8 })
    await page.mouse.up()
    assert.ok((await divider.boundingBox()).x > bounds.x + 25)
    await divider.press('ArrowLeft')
    await divider.press('Enter')
    await page.waitForFunction(
      (x) => Math.abs(document.querySelector('.divider').getBoundingClientRect().x - x) < 5,
      bounds.x,
    )
  })
  await check('分屏 · 拖入第三个标签，三栏独立显示', async () => {
    three = await create()
    await drag(tab(one), active, false)
    await app.locator('.pane').nth(1).waitFor()
    await drag(tab(two), active, true)
    await app.locator('.pane').nth(2).waitFor()
    assert.equal(await app.locator('.pane').count(), 3)
    assert.equal(await tabs.count(), 3)
    await screenshot('three-panes')
  })
  await check('分屏 · 拖动面板标题重排并保持唯一焦点', async () => {
    await drag(app.locator('.pane-title').first(), app.locator('.pane').last(), true)
    await app.locator('.pane').last().locator('.pane-title').filter({ hasText: 'queue-A' }).waitFor()
    assert.equal(await selected(), one)
    assert.equal(await active.count(), 1)
  })
  await check('分屏 · Ctrl+L 只聚焦最后激活的会话', async () => {
    for (const pane of await app.locator('.pane').all()) {
      await pane.locator('.pane-title').click()
      await page.keyboard.press('Control+l')
      assert.ok(
        await pane.locator('textarea[aria-label=Message]').evaluate((e) => e === document.activeElement),
      )
    }
  })
  await check('分屏 · 关闭当前面板后切换到剩余面板', async () => {
    await active.locator('.pane-title button').click()
    await app.locator('.pane').nth(2).waitFor({ state: 'hidden' })
    assert.equal(await app.locator('.pane').count(), 2)
    assert.equal(await active.count(), 1)
    assert.notEqual(await selected(), one)
  })
  await check('分屏 · 转到连接器不会被工作区抢焦点', async () => {
    await page.locator('[data-page=connectors]').click()
    await page.locator('.cw-root:visible').waitFor()
    await page.waitForFunction(
      () => document.querySelector('main[data-route=work]')?.getAttribute('aria-hidden') === 'true',
    )
    await page.locator('[data-page=work]').click()
    await active.waitFor()
    assert.equal(await app.locator('.pane').count(), 2)
  })
}
