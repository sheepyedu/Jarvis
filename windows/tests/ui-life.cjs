'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
// Visible controls only. The harness supplies an empty isolated QA profile.
module.exports = async function (page, check, { root, tag, app }) {
  const section = page.locator('main[data-view] .lf-page')
  const modal = page.locator('dialog.lf-modal[open]').last()
  const allDialogs = page.locator('dialog.lf-modal[open]')
  const button = (at, name) => at.getByRole('button', { name, exact: true })
  const submit = async () => {
    await modal.locator('footer button[type=submit]').click()
    await allDialogs.first().waitFor({ state: 'hidden' })
  }
  const escape = () => page.keyboard.press('Escape')
  const go = async (p) => {
    if (p === 'memory') await page.locator('[data-page=memory]').click()
    else {
      if (!(await page.locator('.j-top').isVisible())) await page.locator('[data-page=chat]').click()
      await page.locator('[data-nav=' + p + ']').click()
    }
    const target = page.getByTestId('life-' + p)
    await target.waitFor()
    if (p === 'memory') {
      await page.locator('.desk-page-title').waitFor()
      await target.locator('.lf-kind').first().waitFor()
    } else await target.locator('h1').waitFor()
  }
  const shot = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  const fit = async (el) => {
    const bounds = await el.boundingBox()
    assert.ok(bounds && bounds.width > 200 && bounds.height > 90)
    assert.ok(
      await el.evaluate((e) => {
        const b = e.getBoundingClientRect()
        return (
          b.left >= -1 &&
          b.top >= -1 &&
          b.bottom <= innerHeight + 1 &&
          b.right <= innerWidth + 1 &&
          e.scrollWidth <= e.clientWidth + 3
        )
      }),
      'outside window or excessive horizontal scroll',
    )
  }
  const sheet = async (name) => {
    await modal.locator('header h2').getByText(name, { exact: true }).waitFor()
    await fit(modal)
  }
  const addMemory = () => page.getByTestId('life-memory-add').click()
  const field = (label) => modal.getByLabel(label, { exact: true })
  const list = section.locator('button.lf-cell')
  const personName = '李清河'
  const title = 'QA 测试记录'
  const choose = (el, text) => el.locator('button').filter({ hasText: text }).first().click()
  const tabs = (name) => choose(section.locator('.lf-seg').first(), name)
  const agent = section.locator('.lf-agent')
  const taskName = 'QA 修订说明'
  const press = (el, key) => el.press(key)
  await check('记忆 · 隔离资料与空白页面', async () => {
    assert.match(await page.locator('.j-profile').innerText(), /QA/)
    await go('memory')
    await section.getByText('暂无记忆').waitFor()
    await fit(section)
  })
  await check('记忆 · 新建标题为空禁用提交及 Escape 退出', async () => {
    await addMemory()
    await fit(modal)
    assert(await modal.locator('button[type=submit]').isDisabled())
    await escape()
    await allDialogs.first().waitFor({ state: 'hidden' })
  })
  for (const [k, name, state] of [
    ['people', personName + '｜项目联系人', '2'],
    ['projects', 'QA 项目', '1'],
    ['tasks', 'QA 任务记忆', '1'],
    ['knowledge', title, '2'],
    ['life', 'QA 生活计划', '1'],
  ]) {
    await check('记忆 · 新建 ' + k + ' 分类、状态、字段并核对列表', async () => {
      await addMemory()
      await field('类别').selectOption(k)
      const input = modal.getByPlaceholder(k === 'people' ? '姓名全称' : '标题', { exact: true })
      await input.fill(name)
      await field('状态').selectOption(state)
      await modal
        .locator('textarea')
        .first()
        .fill('项目笔记 • ' + k)
      await modal.locator('summary').filter({ hasText: '更多信息' }).click()
      await modal
        .locator('details textarea')
        .first()
        .fill('可搜索的字段 ' + k)
      if (k === 'knowledge') await modal.getByLabel('置顶', { exact: true }).check()
      if (k === 'life') await modal.getByLabel('私密', { exact: true }).check()
      await submit()
      await list.filter({ hasText: k === 'people' ? personName : name }).waitFor()
    })
  }
  await check('记忆 · 跨字段搜索、无匹配与清空', async () => {
    const search = section.getByPlaceholder('搜索记忆')
    await search.fill('可搜索的字段 projects')
    await page.waitForFunction(() => {
      const rows = document.querySelectorAll('main[data-view="memory"] button.lf-cell')
      return (
        rows.length === 1 &&
        rows[0].getBoundingClientRect().height > 0 &&
        rows[0].innerText.includes('QA 项目')
      )
    })
    assert.match(await list.first().innerText(), /QA 项目/)
    await search.fill('missing-c623a')
    await section.getByText('没有符合条件的记忆').waitFor()
    await search.fill('')
    await list.nth(4).waitFor()
  })
  for (const [filter, n] of [
    ['pinned', 1],
    ['private', 1],
    ['work', 4],
    ['frozen', 0],
    ['all', 5],
  ]) {
    await check('记忆 · 筛选 ' + filter, async () => {
      await section.getByLabel('筛选').selectOption(filter)
      assert.equal(await list.count(), n)
    })
  }
  await check('记忆 · 人物图谱显示全名且去除后缀', async () => {
    await choose(section.locator('.lf-types'), '人物')
    await section.locator('.lf-person').waitFor()
    assert.equal(await section.locator('.lf-person').innerText(), personName)
    await fit(section)
    await shot('people')
  })
  await check('人物 · 放大缩小及进入个人资料', async () => {
    const node = section.locator('.lf-person'),
      width = (await node.boundingBox()).width
    const map = section.locator('.lf-map')
    await button(map, '放大').click()
    assert((await node.boundingBox()).width > width)
    await button(map, '缩小').click()
    await node.click()
    await page.getByTestId('memory-detail-edit').click()
    assert.equal(await modal.getByPlaceholder('姓名全称').inputValue(), personName)
    await escape()
    await choose(section.locator('.lf-types'), '人物')
  })
  await check('记忆 · 列表网格双向切换', async () => {
    await button(section, '网格').click()
    assert.equal(await section.locator('.lf-grid .lf-cell').count(), 5)
    await button(section, '列表').click()
    assert.equal(await list.count(), 5)
    await shot('memory')
  })
  await check('记忆 · 冷冻、解除冷冻与私密设置保持独立', async () => {
    await list.filter({ hasText: 'QA 生活计划' }).click()
    await page.getByTestId('memory-detail-edit').click()
    await modal.getByLabel('冷冻', { exact: true }).check()
    await submit()
    await section.getByLabel('筛选').selectOption('frozen')
    await list.first().click()
    await page.getByTestId('memory-detail-edit').click()
    assert(await modal.getByLabel('私密', { exact: true }).isChecked())
    await modal.getByLabel('冷冻', { exact: true }).uncheck()
    await submit()
    await section.getByLabel('筛选').selectOption('active')
    await list.nth(4).waitFor()
  })
  await check('记忆 · 关联已有项目后重开校验', async () => {
    await list.filter({ hasText: title }).click()
    await page.getByTestId('memory-detail-edit').click()
    await modal.locator('summary').filter({ hasText: '关联记忆' }).click()
    await button(modal, 'QA 项目').click()
    await submit()
    await list.filter({ hasText: title }).click()
    await page.getByTestId('memory-detail-edit').click()
    await button(modal, '取消关联').waitFor()
    await escape()
  })
  await check('记忆 · 双层确认窗口取消不会退出编辑器', async () => {
    await list.filter({ hasText: title }).click()
    await page.getByTestId('memory-detail-edit').click()
    await button(modal, '删除').click()
    assert.equal(await allDialogs.count(), 2)
    await escape()
    await allDialogs.nth(1).waitFor({ state: 'hidden' })
    assert.equal(await allDialogs.count(), 1)
    await escape()
  })
  await check('记忆 · Enter 提交新记忆并执行合并', async () => {
    await addMemory()
    const input = modal.getByPlaceholder('标题', { exact: true })
    await input.fill('QA 合并来源')
    await modal.locator('textarea').first().fill('保留这段信息')
    await press(input, 'Enter')
    await list.filter({ hasText: 'QA 合并来源' }).waitFor()
    await list.filter({ hasText: title }).click()
    await page.getByTestId('memory-detail-edit').click()
    await button(modal, '合并…').click()
    await modal.getByLabel('QA 合并来源').check()
    await submit()
    await list.filter({ hasText: '保留这段信息' }).waitFor()
    assert.equal(await list.count(), 5)
  })
  await check('记忆 · 关联到待办', async () => {
    await list.filter({ hasText: 'QA 任务记忆' }).click()
    await page.getByTestId('memory-detail-edit').click()
    await button(modal, '添加到待办').click()
    await page.getByText('已添加到待办', { exact: true }).waitFor()
    await escape()
  })
  async function assistant(mode) {
    await check(mode + ' · 智能体输入自动展开、Shift+Enter、Enter 提交', async () => {
      const input = agent.locator('textarea')
      await input.fill('QA 帮我检查')
      await agent.locator('.lf-thread').waitFor()
      await press(input, 'Shift+Enter')
      assert.match(await input.inputValue(), /\n/)
      await agent.getByLabel('仅查询，不修改记录').check()
      await press(input, 'Enter')
      await agent.getByText('已核对现有记录。', { exact: true }).waitFor({ timeout: 10000 })
    })
    await check(mode + ' · 放大、还原、折叠与历史重开', async () => {
      await button(agent, '放大').click()
      await section.locator('.lf-full').waitFor()
      await button(agent, '缩小').click()
      await button(agent, '收起').click()
      await button(agent, '历史记录').click()
      await button(modal, 'QA 帮我检查').click()
      await agent.getByText('已核对现有记录。', { exact: true }).waitFor()
      await button(agent, '收起').click()
    })
  }
  await assistant('记忆')
  await check('待办 · 任务联动与完成、撤销', async () => {
    await go('todos')
    await section.getByText('QA 任务记忆', { exact: true }).waitFor()
    await button(section, '标记完成').click()
    await tabs('已完成')
    await button(section, '重新打开').click()
    await tabs('未完成')
    await button(section, '标记完成').waitFor()
  })
  await assistant('待办')
  await check('待办 · 自动归档空状态', async () => {
    await page.getByTestId('life-auto-archive').click()
    await modal.getByText('暂无需要确认的待办').waitFor()
    await escape()
  })
  await check('待办 · 新建带日期的待办', async () => {
    await page.getByTestId('life-todo-add').click()
    await modal.getByPlaceholder('待办内容').fill(taskName)
    await modal.locator('input[type=datetime-local]').fill('2024-10-13T12:00')
    await modal.locator('select').first().selectOption('5')
    await submit()
    await tabs('今天与逾期')
    await section.getByText(taskName, { exact: true }).waitFor()
    await fit(section)
    await shot('todos')
  })
  await check('待办 · 发给 Jarvis 只预填文本不直接发送', async () => {
    await button(section, '发送给 Jarvis').click()
    const input = page.locator('.j-composer textarea')
    await input.waitFor()
    assert.equal(await input.inputValue(), taskName)
    await go('todos')
  })
  await check('待办 · 取消删除与确认删除', async () => {
    await section.getByText(taskName, { exact: true }).click()
    await button(modal, '删除').click()
    await button(modal, '取消').click()
    await button(modal, '删除').click()
    await submit()
    await section.getByText(taskName, { exact: true }).waitFor({ state: 'hidden' })
  })
  await check('定时任务 · 新建及网页与待办互斥', async () => {
    await tabs('定时任务')
    await page.getByTestId('life-schedule-add').click()
    await modal.locator('textarea').fill('QA scheduled request')
    await modal.getByLabel('允许联网搜索').check()
    await modal.getByLabel(/附上未完成/).check()
    assert(await modal.getByLabel('允许联网搜索').isDisabled())
    assert(!(await modal.getByLabel('允许联网搜索').isChecked()))
    await modal.locator('select').selectOption('daily')
    await fit(modal)
    await submit()
    await section.getByText('QA scheduled request').waitFor()
  })
  await check('定时任务 · 开关、立即执行、历史记录', async () => {
    const enabled = section.getByRole('switch')
    await enabled.click()
    await section.getByText(/已停用/).waitFor()
    await enabled.click()
    await section.getByText(/已启用/).waitFor()
    await button(section, '立即执行').click()
    await page.locator('.j-history').filter({ hasText: 'QA scheduled request' }).waitFor({ timeout: 10000 })
    await section.getByText('QA scheduled request').click()
    await modal
      .locator('summary')
      .filter({ hasText: /执行记录 · 1/ })
      .waitFor({ timeout: 10000 })
    await modal.locator('summary').click()
    await modal.locator('.lf-pre').waitFor()
    await escape()
  })
  await check('定时任务 · 删除测试任务', async () => {
    await section.getByText('QA scheduled request').click()
    await button(modal, '删除').click()
    await submit()
    await section.getByText('暂无定时任务').waitFor()
  })
  await check('整理 · 通过连接器可见控件连接三条 QA Codex 样本', async () => {
    await page.locator('[data-page=connectors]').click()
    const c = page.locator('.cw-root'),
      dialog = c.locator('dialog[open]')
    await c.locator('.cw-toolbar .cw-seg button').filter({ hasText: '可使用' }).click()
    await c.locator('.cw-tile[data-provider=codex]').click()
    await dialog.locator('[data-tour=connect]').click()
    await dialog.locator('header small').filter({ hasText: '已连接' }).waitFor()
    await dialog.locator('[data-tour=done]').click()
    await dialog.waitFor({ state: 'hidden' })
  })
  await check('整理 · 首次说明与使用额度', async () => {
    await go('dream')
    await button(section, '详情').click()
    await modal.getByText(/GPT Pro 100 周额度/).waitFor()
    await escape()
  })
  await check('整理 · 周期、软提醒与报告时间保存', async () => {
    await button(section, '整理设置').click()
    await modal.locator('input[type=number]').first().fill('60')
    await modal.locator('input[type=number]').last().fill('12')
    await modal.locator('select').first().selectOption('21')
    await modal.getByRole('switch').first().uncheck()
    await submit()
    await button(section, '整理设置').click()
    assert.equal(await modal.locator('input[type=number]').last().inputValue(), '12')
    assert.equal(await modal.locator('select').first().inputValue(), '21')
    await escape()
  })
  await check('整理 · 首次授权前核对、全选与清空', async () => {
    await page.getByTestId('life-dream-start').click()
    await modal.locator('.lf-grid label').filter({ hasText: 'Codex' }).first().waitFor()
    await button(modal, '全选').click()
    assert((await modal.locator('input:checked').count()) > 10)
    await button(modal, '清空').click()
    assert(await modal.locator('button[type=submit]').isDisabled())
    await button(modal, '恢复默认').click()
    await fit(modal)
    await shot('dream-consent')
  })
  await check('整理 · 两阶段结束和自动任务控制', async () => {
    await submit()
    await section.getByText('记忆整理', { exact: true }).waitFor({ timeout: 20000 })
    await button(section, '暂停').click()
    await button(section, '继续').waitFor()
    assert(await page.getByTestId('life-dream-start').isDisabled())
    await button(section, '继续').click()
    await button(section, '暂停').waitFor()
    await shot('dream')
  })
  await check('整理 · 时间线查看证据并返回', async () => {
    await tabs('时间线')
    await button(section, '来源').first().click()
    await modal.locator('.lf-box').first().waitFor()
    await escape()
  })
  await check('整理 · 标为已读、运行记录与工具详情', async () => {
    await tabs('消息')
    await button(section, '标为已读').first().click()
    await button(section, '标为已读').waitFor({ state: 'hidden' })
    await tabs('运行记录')
    await section.locator('summary').first().click()
    await section
      .getByText(/dream_complete/)
      .first()
      .waitFor()
  })
  await check('复盘 · 小时图、切换日期与返回今天', async () => {
    await go('review')
    await section.locator('.lf-bars span').nth(23).waitFor()
    await button(section, '前一天').click()
    await button(section, '后一天').click()
    assert(await button(section, '后一天').isDisabled())
    await fit(section)
  })
  await check('复盘 · 仅选择同步来源、清空后保存，再恢复默认', async () => {
    await button(section, '复盘来源').click()
    await button(modal, '清空').click()
    await submit()
    await section.getByText('暂无本机已同步的活动。').waitFor()
    await button(section, '复盘来源').click()
    await button(modal, '恢复默认').click()
    await submit()
    await section.getByText(/codex · /).waitFor()
  })
  await check('复盘 · 笔记保存和刷新持久化', async () => {
    await button(section, '编辑').click()
    await modal.locator('textarea').fill('QA 今天完成了笔记')
    await submit()
    await button(section, '刷新').click()
    await section.getByText('QA 今天完成了笔记').waitFor()
  })
  for (const label of ['日报', '周报', '月报']) {
    await check('复盘 · 生成并从历史打开' + label, async () => {
      await tabs(label)
      await button(section, '生成报告').click()
      await button(section, '重新生成').waitFor({ timeout: 12000 })
      await button(section, '历史记录').click()
      await modal.locator('.lf-box').first().click()
      await allDialogs.first().waitFor({ state: 'hidden' })
      await button(section, '重新生成').waitFor()
    })
  }
  await check('复盘 · 重新生成报告并查看两版原文和来源覆盖', async () => {
    await button(section, '重新生成').click()
    await section.locator('article small').filter({ hasText: 'v2' }).first().waitFor({ timeout: 12000 })
    await button(section, '版本对比').click()
    await button(modal, 'v1').click()
    await modal.locator('summary').filter({ hasText: '来源覆盖' }).click()
    await modal.locator('details').filter({ hasText: 'codex' }).waitFor()
    await button(modal, 'v2').click()
    await modal.locator('article small').filter({ hasText: 'v2' }).first().waitFor()
    await button(modal, '内容变化').click()
    await fit(modal)
    await shot('report-comparison')
    await escape()
  })
  await check('复盘 · 视觉截图与紧凑窗口无横向滚动', async () => {
    await shot('review')
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width: 940, height: 664 }),
    )
    for (const name of ['review', 'dream', 'todos', 'memory']) {
      await go(name)
      await fit(section)
      await shot('compact-' + name)
    }
  })
}
