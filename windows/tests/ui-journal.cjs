'use strict'
// Works in the renderer fixture and the packaged Windows QA harness. Fixtures
// are inserted only into a fresh, sandboxed store. Mutations go through the UI.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function journal(page, check, { root, tag, app }) {
  const section = page.getByTestId('life-memory')
  const board = section.locator('[data-board=life]')
  const date = (key) => board.locator('[data-date="' + key + '"]')
  const waitMonth = (key) => board.locator('[data-month="' + key + '"]').waitFor()
  const entries = board.locator('article.lf-journal-entry')
  const titles = () => entries.locator('strong').allTextContents()
  const modal = page.locator('dialog.lf-modal[open]').last()
  const button = (node, name) => node.getByRole('button', { name, exact: true })
  const previous = button(board, '上一个有记录的月份')
  const next = button(board, '下一个有记录的月份')
  const reset = button(board, '全部日期')
  const search = section.getByPlaceholder('搜索记忆')
  const filter = section.getByLabel('筛选', { exact: true })
  const fit = async () => {
    for (const locator of [section, board, board.locator('.lf-month')])
      assert.ok(await locator.evaluate((el) => el.scrollWidth <= el.clientWidth + 1), 'horizontal overflow')
  }
  const shot = async (name) => {
    await board.locator('.lf-month').scrollIntoViewIfNeeded()
    await page.screenshot({ path: path.join(root, 'screens', tag + '-journal-' + name + '.png') })
  }
  let fallbackMonth
  await check('生活日记 · 真实 SQLite 样本按发生日分组，更新日兜底，置顶不改变时间顺序', async () => {
    fallbackMonth = await page.evaluate(async () => {
      const rpc = async (m, p = {}) => {
        const result = await window.jarvis.call(m, p)
        if (result.error) throw Error(result.error)
        return result.data
      }
      if (!(await rpc('bootstrap')).sandbox) throw Error('QA only')
      if ((await rpc('life.memory.list', { scope: 'all', frozen: true })).items.length)
        throw Error('Fresh profile required')
      const save = (title, time, extra = {}) =>
        rpc('life.memory.save', {
          category: 'life',
          title,
          occurred: time ? Date.parse(time) : null,
          ...extra,
        })
      await save('冬日徒步', '2022-01-27T14:30', { pinned: true })
      await save('骑车', '2024-02-03T23:59', { fields: { 'Activity & setting': '沿湖散步' } })
      await save('早餐', '2024-02-29T00:01', { pinned: true, fields: { 0: '清晨料理' } })
      await save('晚饭', '2024-02-29T20:15', {
        isPrivate: true,
        body: '今天试了一道新菜。',
        fields: { 'Time & place': '市集旁的小馆', Frequency: '每月一次' },
      })
      await save('花园', '2024-04-15T12:00', {
        body: '初春花园记录。'.repeat(100),
        fields: { Frequency: 'weekly'.repeat(120) },
      })
      await save('冷冻记录', '2035-01-01T00:01', { frozen: true })
      const recent = await save('没有发生时间', null)
      const d = new Date(recent.updated)
      return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0')
    })
    await page.locator('[data-page=memory]').click()
    await section.locator('.lf-kind > button:first-child').filter({ hasText: '生活' }).click()
    await waitMonth(fallbackMonth)
    assert.deepEqual(await titles(), ['没有发生时间', '花园', '晚饭', '早餐', '骑车', '冬日徒步'])
    assert.equal(await board.locator('[data-entry-day]').count(), 5)
    assert.match(await entries.first().innerText(), /更新于/)
    assert.ok(await next.isDisabled())
    assert.ok(await reset.isDisabled())
    await fit()
  })
  await check('月历 · 跨空月、闰年与中文周一首列', async () => {
    await previous.click()
    await waitMonth('2024-04')
    assert.deepEqual(await titles(), ['花园'])
    await fit()
    await previous.click()
    await waitMonth('2024-02')
    assert.equal(await board.locator('button[data-date]').count(), 29)
    assert.equal(await board.locator('.lf-month-grid > span').count(), 3)
    assert.equal(await board.locator('.lf-month-grid small').first().innerText(), '一')
    assert.match(await date('2024-02-29').getAttribute('aria-label'), /2 条记录/)
    assert.ok(await date('2024-02-28').isDisabled())
    assert.deepEqual(await titles(), ['晚饭', '早餐', '骑车'])
    assert.match(await entries.first().innerText(), /市集旁的小馆/)
    assert.match(await entries.first().innerText(), /每月一次/)
    assert.match(await entries.nth(1).innerText(), /清晨料理/)
    assert.equal(await board.locator('svg[aria-label=私密]').count(), 1)
    assert.equal(await board.locator('svg[aria-label=置顶]').count(), 1)
    await shot('leap')
  })
  await check('月历 · 键盘跳过无记录日，按日切换、恢复整月与全部日期', async () => {
    const third = date('2024-02-03'),
      leap = date('2024-02-29')
    await third.press('ArrowRight')
    assert.ok(await leap.evaluate((el) => document.activeElement === el))
    await leap.press('Enter')
    assert.deepEqual(await titles(), ['晚饭', '早餐'])
    assert.equal(await leap.getAttribute('aria-pressed'), 'true')
    await leap.press('Space')
    assert.deepEqual(await titles(), ['晚饭', '早餐', '骑车'])
    await leap.press('Home')
    assert.ok(await third.evaluate((el) => document.activeElement === el))
    await third.press('PageUp')
    await waitMonth('2022-01')
    assert.ok(await previous.isDisabled())
    await page.keyboard.press('PageDown')
    await waitMonth('2024-02')
    await reset.click()
    await waitMonth(fallbackMonth)
    assert.equal(await entries.count(), 6)
  })
  await check('日记 · 按筛选结果重建日期，切换冷冻和私密不留下旧记录', async () => {
    await search.fill('骑车')
    await waitMonth('2024-02')
    await date('2024-02-03').click()
    await search.fill('市集旁')
    await board.getByText('晚饭', { exact: true }).waitFor()
    assert.deepEqual(await titles(), ['晚饭'])
    assert.ok(await date('2024-02-03').isDisabled())
    await search.fill('')
    await waitMonth(fallbackMonth)
    await filter.selectOption('frozen')
    await waitMonth('2035-01')
    assert.deepEqual(await titles(), ['冷冻记录'])
    await filter.selectOption('private')
    await waitMonth('2024-02')
    assert.deepEqual(await titles(), ['晚饭'])
    await filter.selectOption('active')
    await waitMonth(fallbackMonth)
  })
  await check('日记 · 状态回写、编辑发生时间后失效的日期选择自动清除', async () => {
    await previous.click()
    await date('2024-04-15').click()
    const status = entries.first().locator('select')
    await status.selectOption('3')
    await board.locator('select:has(option[value="3"]:checked)').waitFor()
    await board.getByText('花园', { exact: true }).click()
    await page.getByTestId('memory-detail-edit').click()
    assert.equal(await modal.getByLabel('状态', { exact: true }).inputValue(), '3')
    await modal.getByLabel('发生时间', { exact: true }).fill('2024-05-17T09:10')
    await modal.locator('footer button[type=submit]').click()
    await waitMonth(fallbackMonth)
    await previous.click()
    await waitMonth('2024-05')
    assert.equal(await date('2024-05-17').getAttribute('aria-pressed'), 'false')
    await reset.click()
  })
  await check('日记 · 列表、网格、时间线、分类新建与取消', async () => {
    await button(section, '列表').click()
    await section.locator('.lf-cell').nth(5).waitFor()
    await button(section, '网格').click()
    assert.equal(await section.locator('.lf-grid .lf-cell').count(), 6)
    await section.getByRole('button', { name: /时间线 ·/ }).click()
    await section.getByLabel('选择日期').waitFor()
    await button(section, '生活日记').click()
    await board.waitFor()
    await section.getByTestId('life-memory-add').click()
    assert.equal(await modal.getByLabel('类别', { exact: true }).inputValue(), 'life')
    assert.ok(await modal.getByLabel('发生时间', { exact: true }).inputValue())
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'hidden' })
    assert.equal(await entries.count(), 6)
  })
  await check('日记 · 窄屏浅色英文、周日首列与长文本布局', async () => {
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(910, 660))
    await previous.click()
    await waitMonth('2024-05')
    await fit()
    await page.evaluate(async () => {
      if (window.language) {
        document.documentElement.className = 'light'
        window.language('en')
      } else await window.jarvis.call('preferences', { lang: 'en', theme: 'light' })
    })
    await button(board, 'Previous month with entries').click()
    await waitMonth('2024-02')
    assert.equal(await board.locator('.lf-month-grid small').first().innerText(), 'Sun')
    assert.equal(await board.locator('.lf-month-grid > span').count(), 4)
    assert.match(await date('2024-02-29').getAttribute('aria-label'), /2 entries/)
    await fit()
    await shot('compact')
  })
  await check('日记 · 月历缩至单列时可键盘返回日期列表，筛选无结果可恢复', async () => {
    if (await page.evaluate(() => !!window.language)) {
      await page.setViewportSize({ width: 435, height: 715 })
      await fit()
      assert.ok(
        await board.evaluate(
          (el) =>
            el.querySelector('.lf-month').getBoundingClientRect().bottom <=
            el.querySelector('.lf-journal-days').getBoundingClientRect().top,
        ),
      )
    }
    await button(board, 'All dates').press('Enter')
    await waitMonth(fallbackMonth)
    const field = section.getByPlaceholder('Search memories')
    await field.fill('No such entry QA')
    await section.getByText('No matching memories', { exact: true }).waitFor()
    assert.equal(await board.count(), 0)
    await field.fill('')
    await waitMonth(fallbackMonth)
    assert.equal(await entries.count(), 6)
    await fit()
  })
  await check('日记 · 同一天 65 条同时间记录按 ID 排序，翻页不重复日期标题', async () => {
    const sorted = await page.evaluate(async () => {
      const rows = []
      for (let i = 0; i < 65; i++) {
        const { data, error } = await window.jarvis.call('life.memory.save', {
          category: 'life',
          title: 'QA batch ' + i,
          occurred: Date.parse('2024-11-03T01:30'),
          pinned: i % 2 === 0,
        })
        if (error) throw Error(error)
        rows.push(data)
      }
      return rows.sort((a, b) => a.id.localeCompare(b.id)).map((r) => r.title)
    })
    await section.getByPlaceholder('Search memories').fill('QA batch')
    await waitMonth('2024-11')
    await board.getByText('65 entries', { exact: true }).waitFor()
    assert.equal(await entries.count(), 60)
    await button(board, 'Load more · 5').click()
    assert.equal(await board.locator('[data-entry-day]').count(), 1)
    assert.deepEqual(await titles(), sorted)
    await fit()
  })
}
