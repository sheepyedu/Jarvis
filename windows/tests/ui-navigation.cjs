'use strict'
const assert = require('node:assert/strict')
module.exports = async function navigation(page, check) {
  const burst = async (last) =>
    page.evaluate(async (last) => {
      for (let n = 0; n < 12; n++) document.querySelector('[data-page=work]').click()
      document.querySelector('[data-page=' + last + ']').click()
      await window.jarvis.call('chat.list', {})
      await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)))
    }, last)
  const works = () =>
    page.evaluate(async () => (await window.jarvis.call('chat.list', {})).data.items.filter((c) => c.work))
  const active = page.locator('main[data-view]')
  const pane = page.locator('main[data-view=work] .pane.focused')
  const input = pane.locator('textarea[aria-label=Message]')
  let id
  await check('导航 · 首次快速进入 Work 12 次，最后选记忆，不抢回焦点或重复创建', async () => {
    await burst('memory')
    await page.locator('main[data-view=memory] .lf-shell').waitFor()
    const list = await works()
    assert.equal(list.length, 1)
    id = list[0].id
    assert.equal(await active.getAttribute('data-view'), 'memory')
  })
  await check('导航 · 重入空白工作会话，草稿跨十二次焦点切换仍存在', async () => {
    await burst('work')
    await input.fill('QA kept draft')
    for (const last of ['connectors', 'chat', 'memory', 'work']) await burst(last)
    assert.equal(await input.inputValue(), 'QA kept draft')
    assert.equal((await works()).length, 1)
    assert.equal(await pane.getAttribute('data-work-id'), id)
    assert.equal(await active.count(), 1)
  })
  await check('导航 · 首次进入复用已有会话，显式新建允许独立会话', async () => {
    const existing = await page.evaluate(
      async () => (await window.jarvis.call('chat.create', { work: true, landing: true })).data,
    )
    assert.equal(existing.id, id)
    await input.press('Control+n')
    await page.waitForFunction(
      async () => (await window.jarvis.call('chat.list', {})).data.items.filter((c) => c.work).length === 2,
    )
    await page.waitForFunction(
      (id) => document.querySelector('main[data-view=work] .pane.focused')?.dataset.workId !== id,
      id,
    )
    assert.equal(await input.inputValue(), '')
  })
  await check('工作区 · 新面板能直接输入，多行草稿撑开，清空后恢复高度和焦点', async () => {
    const wait = (state) =>
      page.waitForFunction((state) => {
        const el = document.querySelector('main[data-view=work] .pane.focused textarea[aria-label=Message]')
        return (
          el &&
          document.activeElement === el &&
          (state === 'empty' ? el.value === '' && el.offsetHeight === 58 : el.offsetHeight > 58)
        )
      }, state)
    await wait('empty')
    await input.fill('First line\nSecond line\nThird line\nFourth line\nFifth line')
    await wait('expanded')
    await input.fill('')
    await wait('empty')
  })
}
