'use strict'
// Runs only against an isolated Jarvis profile, through visible controls.
const assert = require('node:assert/strict')
module.exports = async function (page, check) {
  const app = page.locator('.cw-root')
  const modal = app.locator('dialog[open]')
  const button = (at, name) => at.getByRole('button', { name, exact: true })
  const tab = (name) => app.locator('.cw-toolbar .cw-seg button').filter({ hasText: name }).click()
  const tile = (id) => app.locator('.cw-tile[data-provider="' + id + '"]')
  const row = (id) => app.locator('.cw-account[data-provider="' + id + '"]')
  const search = app.locator('.cw-search input')
  const done = async () => {
    await modal.locator('[data-tour=done]').click()
    await modal.waitFor({ state: 'hidden' })
  }
  const connect = async () => {
    await modal.locator('[data-tour=connect]').click()
    await modal.locator('header small').filter({ hasText: '已连接' }).waitFor()
  }
  const disconnect = async (id) => {
    await tab('正在使用')
    await row(id).first().locator('.cw-account-label').click()
    await button(modal, '断开连接').click()
    await button(modal, '确认移除').click()
    await modal.waitFor({ state: 'hidden' })
  }
  async function fit(locator) {
    const box = await locator.boundingBox()
    assert.ok(box && box.width > 70 && box.height > 20)
    const { width, height } = await page.evaluate(() => ({
      width: window.innerWidth,
      height: window.innerHeight,
    }))
    assert.ok(
      box.x >= -1 && box.y >= -1 && box.x + box.width <= width + 2 && box.y + box.height <= height + 2,
      'dialog outside window',
    )
    assert.ok(
      await locator.evaluate((el) => el.scrollWidth <= el.clientWidth + 2),
      'visible horizontal overflow',
    )
  }
  await check('连接器 · 从侧栏打开并确认隔离测试', async () => {
    await page.locator('[data-page=connectors]').click()
    await app.locator('.cw-jarvis').waitFor()
    assert.match(await app.innerText(), /隔离测试/, 'Refuse to test a live user profile')
    await fit(app)
  })
  await check('连接器 · Jarvis 最近七天搜索空状态', async () => {
    await app.locator('.cw-jarvis').click()
    await modal.getByPlaceholder('搜索本机记录').fill('missing-42c90e1878c3')
    await modal.getByText('没有匹配的活动').waitFor()
    await fit(modal)
    await done()
  })
  await check('连接器 · 跨页模糊搜索及清空', async () => {
    await search.fill('远程')
    await tile('codex-remote').waitFor()
    assert.equal(await tile('codex').count(), 0)
    await search.fill('')
    await app.locator('.cw-jarvis').waitFor()
  })
  await check('连接器 · 无匹配搜索后跳转可使用', async () => {
    await search.fill('this-is-not-a-connector-9309')
    await app.locator('.cw-empty').getByRole('button').click()
    assert.equal(await search.inputValue(), '')
    await tile('codex').waitFor()
  })
  const sources = [
    'codex',
    'codex-remote',
    'claude',
    'dsh',
    'antigravity',
    'orca',
    'browser',
    'calendar',
    'usage',
    'messages',
    'whatsapp',
    'x',
    'just-press-record',
    'zoom',
    'tencent-meeting',
    'github',
    'notion',
    'gmail',
    'imap',
    'eml',
    'feishu',
    'wecom',
    'apple-notes',
    'apple-reminders',
    'apple-weather',
    'google-workspace',
    'ms-teams',
    'linear',
    'slack',
    'wechat-export',
  ]
  for (const source of sources) {
    await check('连接器 · ' + source + ' 配置、引导及可信标记', async () => {
      await tile(source).click()
      await modal.locator('.cw-guide').waitFor()
      await fit(modal)
      assert.ok((await modal.locator('.cw-guide').innerText()).length > 8)
      assert.equal(
        await modal.locator('header .cw-third').count(),
        ['google-workspace', 'slack', 'ms-teams', 'linear', 'wechat-export'].includes(source) ? 1 : 0,
      )
      assert.ok(await modal.locator('[data-tour=connect]').isVisible())
      await done()
    })
  }
  await check('连接器 · 在隔离目录查找浏览器配置不触碰个人档案', async () => {
    await tile('browser').click()
    await button(modal, '查找配置').click()
    await modal.locator('.cw-profiles small').filter({ hasText: '未找到匹配项' }).waitFor()
    await done()
  })
  await check('连接器 · X 归档按动作选择且不提供自动刷新', async () => {
    await tile('x').click()
    assert.equal(await modal.locator('.cw-choice input:checked').count(), 4)
    await modal.getByRole('checkbox', { name: '书签' }).uncheck()
    assert.equal(await modal.locator('.cw-choice input:checked').count(), 3)
    assert.equal(await modal.locator('[data-tour=sync]').count(), 0)
    await done()
  })
  await check('连接器 · 企业微信只默认选择日程、待办和会议', async () => {
    await tile('wecom').click()
    assert.equal(await modal.locator('.cw-choice input').count(), 5)
    assert.equal(await modal.locator('.cw-choice input:checked').count(), 3)
    assert.ok(!(await modal.getByRole('checkbox', { name: '文档索引' }).isChecked()))
    assert.ok(!(await modal.getByRole('checkbox', { name: '机器人会话' }).isChecked()))
    await done()
  })
  for (const [id, term, scope, placeholder] of [
    ['github', 'public', 'example/public', 'owner/repo'],
    ['feishu', 'design', 'oc_example', 'oc_…'],
  ]) {
    await check('连接器 · ' + id + ' 读取范围、搜索后全选、清空与退出', async () => {
      await tile(id).click()
      await button(modal, '读取范围').click()
      const input = modal.getByPlaceholder('搜索名称或 ID')
      await input.waitFor()
      const items = modal.locator('.cw-choice input[type=checkbox]')
      assert.equal(await items.count(), 2)
      await input.fill(term)
      assert.equal(await items.count(), 1)
      await button(modal, '全选当前范围').click()
      assert.equal(await modal.getByPlaceholder(placeholder).inputValue(), scope)
      await input.fill('')
      assert.equal(await modal.locator('.cw-choice input:checked').count(), 1)
      await button(modal, '清空').click()
      assert.equal(await modal.getByPlaceholder(placeholder).inputValue(), '')
      await fit(modal)
      await done()
      assert.doesNotMatch(await tile(id).innerText(), /其他.*账号/)
    })
  }
  await check('连接器 · 按 Escape 取消不创建连接', async () => {
    await tile('apple-notes').click()
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'hidden' })
    assert.ok(await tile('apple-notes').isVisible())
  })
  await check('连接器 · 远程目录示例与 SSH 端口校验', async () => {
    await tile('codex-remote').click()
    assert.equal(await modal.locator('input[value="~/.codex"]').count(), 1)
    await modal.locator('input[type=number]').fill('70000')
    await modal.locator('[data-tour=connect]').click()
    await modal.locator('.cw-warning').filter({ hasText: '端口' }).waitFor()
    await done()
  })
  await check('连接器 · Gmail OAuth 切换为 IMAP 不保留旧密码字段', async () => {
    await tile('gmail').click()
    const auth = modal.locator('fieldset select').first()
    await auth.selectOption('imap')
    const pass = modal.locator('input[type=password]')
    await pass.fill('not-a-real-credential')
    await auth.selectOption('oauth')
    assert.equal(await pass.count(), 0)
    await done()
  })
  await check('连接器 · Just Press Record 转写同意与记忆授权联动', async () => {
    await tile('just-press-record').click()
    const consent = modal.locator('fieldset input[type=checkbox]')
    assert.equal(await consent.count(), 2)
    assert.ok(await consent.last().isDisabled())
    await consent.first().check()
    await consent.last().check()
    await consent.first().uncheck()
    assert.ok(await consent.last().isDisabled())
    assert.ok(!(await consent.last().isChecked()))
    await done()
  })
  await check('连接器 · 进入 Codex 设置并切换 Agent 指南', async () => {
    await tile('codex').click()
    await button(modal, 'Agent').click()
    assert.match(await modal.locator('.cw-guide').innerText(), /Source: codex/)
    await button(modal, '用户指南').click()
    await modal.locator('fieldset').waitFor()
  })
  await check('连接器 · 按需与定时切换保留选择', async () => {
    const timing = modal.locator('[data-tour=sync]')
    await button(timing, '按需同步').click()
    assert.equal(await timing.locator('select').count(), 0)
    await button(timing, '定时同步').click()
    await timing.locator('select').selectOption('60')
    assert.equal(await timing.locator('select').inputValue(), '60')
  })
  await check('连接器 · 自定义间隔边界、回车确认与按需恢复', async () => {
    const timing = modal.locator('[data-tour=sync]')
    const select = timing.locator('select')
    await select.selectOption('custom')
    const input = modal.getByLabel('分钟', { exact: true })
    await input.fill('0')
    assert.ok(await button(modal, '应用').isDisabled())
    await input.fill('10081')
    assert.ok(await button(modal, '应用').isDisabled())
    await input.fill('17')
    await input.press('Enter')
    await input.waitFor({ state: 'hidden' })
    assert.equal(await select.inputValue(), '17')
    await button(timing, '按需同步').click()
    await button(timing, '定时同步').click()
    assert.equal(await select.inputValue(), '17')
    await select.selectOption('60')
  })
  await check('连接器 · Codex 首次连接并同步隔离样例', async () => {
    await modal.getByPlaceholder('Codex', { exact: true }).fill('测试 Codex')
    await connect()
    assert.match(await modal.locator('header small').innerText(), /3 条记录/)
    assert.equal(await modal.locator('[data-tour=sync] select').inputValue(), '60')
  })
  await check('连接器 · 阅读本机记录并按中文搜索', async () => {
    await button(modal, '本机记录').click()
    const filter = modal.getByPlaceholder('搜索本机记录')
    await modal.locator('.cw-event').nth(2).waitFor()
    await filter.fill('客户')
    await modal.locator('.cw-event').filter({ hasText: '客户' }).waitFor()
    await modal.locator('.cw-event').nth(1).waitFor({ state: 'hidden' })
    assert.equal(await modal.locator('.cw-event').count(), 1)
    assert.match(await modal.locator('.cw-event').innerText(), /客户|收到/)
  })
  await check('连接器 · 导出私密选项默认关闭、取消和搜索变化重置', async () => {
    await button(modal, '导出').click()
    const consent = modal.locator('.cw-export input[type=checkbox]')
    assert.ok(!(await consent.isChecked()))
    await consent.check()
    await button(modal.locator('.cw-export'), '取消').click()
    await button(modal, '导出').click()
    assert.ok(!(await consent.isChecked()))
    await consent.check()
    await modal.getByPlaceholder('搜索本机记录').fill('')
    await consent.waitFor({ state: 'hidden' })
    await modal.locator('.cw-event').nth(2).waitFor()
  })
  await check('连接器 · 将已过滤的隔离样本导出为 JSONL', async () => {
    await button(modal, '导出').click()
    assert.ok(!(await modal.locator('.cw-export input[type=checkbox]').isChecked()))
    await button(modal, '保存 JSONL').click()
    await modal.locator('.cw-export').waitFor({ state: 'hidden' })
    await page.getByText('已导出 2 条记录', { exact: true }).first().waitFor()
    await done()
  })
  await check('连接器 · 已连接单例从可使用移除', async () => {
    assert.equal(await tile('codex').count(), 0)
    await tab('正在使用')
    await row('codex').waitFor()
    assert.match(await row('codex').innerText(), /测试 Codex/)
    await tab('已连接')
    await app.getByText(/没有已停用的连接器/).waitFor()
    await tab('正在使用')
    await row('codex').waitFor()
  })
  await check('连接器 · 立即同步不重复写入记录', async () => {
    await row('codex').locator('[title="立即更新"]').click()
    await row('codex').locator('.cw-account-label').click()
    await modal.locator('header small').filter({ hasText: '3 条记录' }).waitFor()
    await done()
  })
  await check('连接器 · 暂停后移动到已停用并禁用同步', async () => {
    await row('codex').getByRole('switch').click()
    await row('codex').waitFor({ state: 'hidden' })
    await tab('已连接')
    await row('codex').waitFor()
    assert.ok(await row('codex').locator('[title="立即更新"]').isDisabled())
  })
  await check('连接器 · 从已停用恢复使用并取消删除', async () => {
    await row('codex').getByRole('switch').click()
    await row('codex').waitFor({ state: 'hidden' })
    await tab('正在使用')
    await row('codex').locator('.cw-account-label').click()
    await button(modal, '断开连接').click()
    await button(modal, '取消').click()
    await done()
    assert.ok(await row('codex').isVisible())
  })
  for (const [id, name] of [
    ['notion', 'Notion'],
    ['github', 'GitHub'],
    ['feishu', '飞书'],
    ['gmail', 'Gmail'],
  ]) {
    await check('连接器 · ' + name + ' 首次连接后显示其他账号', async () => {
      await tab('可使用')
      await tile(id).click()
      await connect()
      await done()
      assert.match(await tile(id).innerText(), /其他.*账号/)
    })
    await check('连接器 · ' + name + ' 第二个账号独立命名和暂停', async () => {
      await tile(id).click()
      await modal
        .locator('fieldset input')
        .first()
        .fill(name + ' 账号二')
      await connect()
      await done()
      await tab('正在使用')
      await row(id).nth(1).waitFor()
      await row(id).first().getByRole('switch').click()
      await row(id).nth(1).waitFor({ state: 'hidden' })
      assert.match(await row(id).innerText(), /账号二/)
      await tab('可使用')
      assert.match(await tile(id).innerText(), /其他.*账号/)
      await tab('已连接')
      await row(id).getByRole('switch').click()
      await row(id).waitFor({ state: 'hidden' })
    })
  }
  await check('连接器 · 查看同步与权限并切换同步时间', async () => {
    await app.locator('[title="同步与权限"]').click()
    const item = modal.locator('.cw-listing').filter({ hasText: '测试 Codex' })
    await button(item, '按需同步').click()
    await item.locator('select').waitFor({ state: 'hidden' })
    await button(modal, '完成').click()
  })
  await check('连接器 · 打开复盘来源全选、清空后取消', async () => {
    await app.locator('[title="复盘来源"]').click()
    await button(modal, '全选').click()
    assert.equal(await modal.locator('input:checked').count(), sources.length + 1)
    await button(modal, '清空').click()
    assert.equal(await modal.locator('input:checked').count(), 0)
    await button(modal, '恢复默认').click()
    await button(modal, '关闭').click()
  })
  await check('连接器 · 导入页显示第三方警示与可操作入口', async () => {
    await tab('导入连接器')
    assert.equal(await app.locator('.cw-listing .cw-third').count(), 5)
    assert.ok(await button(app, '选择文件').isVisible())
    assert.match(await app.locator('.cw-warning').innerText(), /甄别/)
  })
  await check('连接器 · 保存当前语言的本地连接器模板', async () => {
    await button(app, '保存模板').click()
    await page.getByText('模板已保存', { exact: true }).first().waitFor()
  })
  await check('连接器 · 分享操作未经同意不可提交，内容变更重置授权', async () => {
    await button(app, '分享连接器').click()
    const submit = button(modal, '提交审核')
    assert.ok(await submit.isDisabled())
    await modal.getByRole('checkbox').check()
    await modal.locator('textarea').fill('只检查表单，不上传。')
    assert.ok(await submit.isDisabled())
    await button(modal, '关闭').click()
  })
  await check('连接器 · Hook 默认不监听且所有计数关闭', async () => {
    await tab('Hook')
    await app.locator('.cw-hook').waitFor()
    assert.equal(await app.getByRole('switch').count(), 14)
    assert.equal(await app.locator('[aria-checked=true]').count(), 0)
  })
  await check('连接器 · Hook 模型输入样例计数与停止', async () => {
    const target = app.getByRole('switch', { name: 'model.input' })
    await target.click()
    await button(app, '运行样例').click()
    await target.locator('..').getByText('1', { exact: true }).waitFor()
    await button(app, '停止全部测试').click()
    await button(app, '运行样例').waitFor({ state: 'hidden' })
  })
  await check('连接器 · Hook 过滤端口校验，无真实外发', async () => {
    await app.getByRole('switch', { name: '启用隐私过滤' }).click()
    await app.locator('.cw-hook input[type=number]').fill('90')
    await button(app, '应用设置').click()
    await app.locator('.cw-alert').filter({ hasText: '端口' }).waitFor()
    await app.getByRole('switch', { name: '启用隐私过滤' }).click()
  })
  for (const id of ['notion', 'github', 'feishu', 'gmail', 'codex']) {
    await check('连接器 · 清理 ' + id + ' 测试连接并确认入口恢复', async () => {
      await disconnect(id)
      if (id !== 'codex') await disconnect(id)
      await tab('可使用')
      await tile(id).waitFor()
      assert.doesNotMatch(await tile(id).innerText(), /其他.*账号/)
    })
  }
  await check('连接器 · 离开后返回没有测试连接残留', async () => {
    await page.locator('[data-page=chat]').click()
    await page.locator('[data-page=connectors]').click()
    await tile('codex').waitFor() // 页面缓存应保留离开前的标签页。
    await tab('正在使用')
    await app.locator('.cw-jarvis').waitFor()
    assert.equal(await app.locator('.cw-account').count(), 0)
  })
}
