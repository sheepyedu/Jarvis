'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')

// UI controls in a dedicated QA profile. All titles and relationships are synthetic.
module.exports = async function boards(page, check, { root, tag, app }) {
  const section = page.getByTestId('life-memory')
  const board = section.locator('[data-board]')
  const category = async (name, key) => {
    await section.locator('.lf-kind > button:first-child').filter({ hasText: name }).first().click()
    if (key) await section.locator('[data-board=' + key + ']').waitFor()
  }
  const button = (panel, name) => panel.getByRole('button', { name, exact: true })
  const modal = page.locator('dialog.lf-modal[open]').last()
  const escape = () => page.keyboard.press('Escape')
  const fit = async () => assert.ok(await section.evaluate((el) => el.scrollWidth <= el.clientWidth + 2))
  const shot = async (name) => {
    await board.scrollIntoViewIfNeeded()
    await page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  }
  let project
  await check('书架 · QA 双向关联去重、取消项和无来源进度', async () => {
    project = await page.evaluate(async () => {
      const rpc = async (name, p = {}) => {
        const result = await window.jarvis.call(name, p)
        if (result.error) throw Error(result.error)
        return result.data
      }
      if (!(await rpc('bootstrap')).sandbox) throw Error('QA only')
      if ((await rpc('life.memory.list', { scope: 'all', frozen: true })).items.length)
        throw Error('Fresh profile required')
      const save = (category, title, state = 0, extra = {}) =>
        rpc('life.memory.save', { category, title, state, ...extra })
      const person = await save('people', 'QA Person')
      const p = await save('projects', 'QA Apollo', 1, {
        isPrivate: true,
        pinned: true,
        fields: { 'Goal & acceptance': 'Goal A', 'Blockers & next step': 'Next step A' },
      })
      const outside = await save('projects', 'QA Outside', 0)
      await save('projects', 'QA Archive', 4)
      const task = await save('tasks', 'QA Open', 1, { importance: 5, links: [p.id], isPrivate: true })
      await save('tasks', 'QA Closed', 4, { links: [p.id] })
      await save('tasks', 'QA Cancelled', 5, { links: [p.id] })
      await save('tasks', 'QA Waiting', 3, { links: [outside.id], importance: 4 })
      await save('tasks', 'QA Independent', 1, { memoryDomain: 'personal' })
      for (let i = 0; i < 4; i++) await save('tasks', 'QA Completed ' + i, 4)
      const note = await save('knowledge', 'QA Decision', 5, {
        importance: 5,
        fields: { 'Evidence & counterexamples': 'Evidence A' },
      })
      await save('knowledge', 'QA Experience', 2, { importance: 2, fields: { Rationale: 'Reason B' } })
      await rpc('life.memory.save', { id: p.id, version: p.version, links: [person.id, task.id, note.id] })
      return p.id
    })
    await page.locator('[data-page=memory]').click()
    await category('项目', 'projects')
    const card = board.locator('.lf-project').filter({ hasText: 'QA Apollo' })
    await card.getByText('Next step A').waitFor()
    assert.equal(await card.getByRole('progressbar').innerText(), '1/2')
    assert.equal(
      await board
        .locator('.lf-project')
        .filter({ hasText: 'QA Outside' })
        .getByRole('progressbar')
        .innerText(),
      '0/1',
    )
    await fit()
    await shot('projects')
  })
  await check('书架 · 折叠归档、搜索已结束项目、切换列表与书架', async () => {
    await board.locator('.lf-archive').click()
    await board.getByText('QA Archive', { exact: true }).waitFor()
    await board.locator('.lf-archive').click()
    const search = section.getByPlaceholder('搜索记忆')
    await search.fill('QA Archive')
    await board.getByText('QA Archive', { exact: true }).waitFor()
    await search.fill('')
    await board.locator('.lf-project').first().waitFor()
    await button(section, '列表').click()
    await section.locator('.lf-cell').nth(2).waitFor()
    await page.getByTestId('life-board').click()
  })
  await check('书架 · 新任务继承私密和项目关联，取消后不落库', async () => {
    const card = board.locator('.lf-project').filter({ hasText: 'QA Apollo' })
    await button(card, '添加任务').click()
    assert.equal(await modal.getByLabel('类别', { exact: true }).inputValue(), 'tasks')
    assert.equal(await modal.getByLabel('状态', { exact: true }).inputValue(), '1')
    assert.ok(await modal.getByLabel('私密', { exact: true }).isChecked())
    await modal.getByText('QA Apollo', { exact: true }).waitFor()
    await escape()
    assert.equal(await card.getByRole('progressbar').innerText(), '1/2')
  })
  await check('任务 · 按领域分栏、按项目与重要度交叉筛选', async () => {
    await category('任务', 'tasks')
    const work = board.locator('[data-area=work]')
    await work.locator('[data-lane="1"]').getByText('QA Waiting').waitFor()
    await board.locator('[data-area=personal]').getByText('QA Independent').waitFor()
    const closed = work.locator('[data-lane="2"]')
    assert.equal(await closed.locator('.lf-task').count(), 1)
    await closed.locator('[aria-expanded=false]').click()
    assert.equal(await closed.locator('.lf-task').count(), 6)
    await closed.locator('[aria-expanded=true]').click()
    await shot('tasks')
    const membership = board.getByLabel('项目归属', { exact: true })
    await membership.selectOption('standalone')
    assert.equal(await board.getByText('QA Open').count(), 0)
    await membership.selectOption(project)
    await board.locator('button[data-rank="5"]').click()
    assert.equal(await board.locator('.lf-task').count(), 1)
    await board.getByText('QA Open', { exact: true }).waitFor()
    await button(board, '清除筛选').click()
  })
  await check('任务 · 状态回写后重新核对项目进度', async () => {
    const open = board.locator('.lf-task').filter({ hasText: 'QA Open' })
    await button(open, '标记完成').click()
    await board.locator('[data-area=work] [data-lane="0"] .lf-task').waitFor({ state: 'detached' })
    await category('项目', 'projects')
    const card = board.locator('.lf-project').filter({ hasText: 'QA Apollo' })
    await card.getByText('2/2', { exact: true }).waitFor()
    assert.equal(await card.locator('select').inputValue(), '1')
  })
  await check('知识 · 原始字段、分级和反向关联', async () => {
    await category('知识', 'knowledge')
    await board.getByText('Evidence A', { exact: true }).waitFor()
    await board.getByText('Reason B', { exact: true }).waitFor()
    await shot('knowledge')
    await board.locator('[data-subject="5"]').click()
    assert.equal(await board.locator('.lf-knowledge').count(), 1)
    await board.locator('button[data-rank="2"]').click()
    await board.getByText('当前筛选下没有记忆').waitFor()
    await button(board, '清除筛选').click()
    await board.locator('.lf-topic-links summary').click()
    await board.locator('.lf-topic-links').getByText('QA Apollo', { exact: true }).click()
    await page.getByTestId('memory-detail-edit').click()
    assert.equal(await modal.getByPlaceholder('标题').inputValue(), 'QA Apollo')
    await escape()
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(930, 660))
    await fit()
    await category('任务', 'tasks')
    await fit()
  })
  await check('人物 · 减少动态效果与后台暂停', async () => {
    await page.emulateMedia({ reducedMotion: 'reduce' })
    await category('人物')
    const wave = section.locator('canvas.lf-flow')
    await section.locator('canvas[data-motion=reduced]').waitFor()
    await wave.scrollIntoViewIfNeeded()
    await page.emulateMedia({ reducedMotion: 'no-preference' })
    await page.bringToFront()
    if (await page.evaluate(() => document.hasFocus()))
      await section.locator('canvas[data-motion=running]').waitFor()
    await page.locator('[data-page=chat]').click()
    await section.locator('canvas[data-motion=paused]').waitFor({ state: 'attached' })
    await page.locator('[data-page=memory]').click()
    await wave.waitFor()
    await fit()
  })
}
