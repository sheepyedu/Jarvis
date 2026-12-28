'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')

// Run only in a fresh QA profile. Do not configure providers, record, or pair.
module.exports = async function parity(page, check, { root, tag, app }) {
  const active = page.locator('main[data-view]')
  const memory = page.getByTestId('life-memory')
  const button = (panel, name) => panel.getByRole('button', { name, exact: true })
  const select = (name) => page.locator('[data-page=' + name + ']').click()
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const fit = async (target) => {
    assert.ok(await target.evaluate((el) => el.scrollWidth <= el.clientWidth + 2))
  }
  await check('对照 · 仅使用新建 QA 资料', async () => {
    await page.evaluate(async () => {
      const rpc = async (name, data = {}) => {
        const result = await window.jarvis.call(name, data)
        if (result.error) throw Error(result.error)
        return result.data
      }
      if (!(await rpc('bootstrap')).sandbox) throw Error('QA only')
      if ((await rpc('life.memory.list', { scope: 'all', frozen: true })).items.length)
        throw Error('Fresh profile required')
      for (let i = 1; i <= 25; i++)
        await rpc('life.memory.save', { category: 'people', title: 'QA Contact ' + i, body: 'Fixture' })
    })
    await select('memory')
    await memory.locator('.lf-cell').nth(24).waitFor()
    assert.equal(await memory.locator('.lf-kind').count(), 6)
    await fit(memory)
  })
  await check('对照 · 分类快捷新建预设类别，取消保留列表', async () => {
    await button(memory, '新建生活').click()
    const editor = page.locator('dialog.lf-modal[open]')
    assert.equal(await editor.getByLabel('类别', { exact: true }).inputValue(), 'life')
    await page.keyboard.press('Escape')
    await editor.waitFor({ state: 'hidden' })
    assert.equal(await memory.locator('.lf-cell').count(), 25)
    await button(memory, '全部记忆时间线').click()
    await memory.getByLabel('选择日期').waitFor()
  })
  await check('对照 · 人物分页、缩放复位及窄窗口', async () => {
    await memory.locator('.lf-kind button').filter({ hasText: '人物' }).first().click()
    const map = memory.locator('.lf-map')
    await map.locator('.lf-person').nth(23).waitFor()
    await button(map, '下一页').click()
    assert.equal(await map.locator('.lf-person').count(), 1)
    await button(map, '上一页').click()
    await button(map, '放大').click()
    await button(map, '回到中心').click()
    assert.match(await map.innerText(), /100%/)
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width: 940, height: 664 }),
    )
    await fit(memory)
    await page.waitForFunction(() => {
      const graph = document.querySelector('.lf-graph')
      return (
        graph && graph.scrollWidth <= graph.clientWidth + 1 && graph.scrollHeight <= graph.clientHeight + 1
      )
    })
    await shot('people')
  })
  await check('对照 · 后台修改后返回，保留搜索并更新内容', async () => {
    const search = memory.getByPlaceholder('搜索记忆')
    await search.fill('QA refreshed')
    await memory.getByText('没有符合条件的记忆').waitFor()
    await select('connectors')
    await active.locator('.cw-root').waitFor()
    const result = await page.evaluate(() =>
      window.jarvis.call('life.memory.save', { category: 'people', title: 'QA refreshed', body: 'Fixture' }),
    )
    assert.ok(!result.error)
    await select('memory')
    await memory.locator('.lf-person').filter({ hasText: 'QA refreshed' }).waitFor()
    assert.equal(await search.inputValue(), 'QA refreshed')
  })
  await check('对照 · 降低动态效果，连接器与复盘使用相同默认选区', async () => {
    await page.emulateMedia({ reducedMotion: 'reduce' })
    await select('connectors')
    await active.locator('.cw-root [title="复盘来源"]').click()
    const dialog = page.locator('dialog.cw-modal[open]')
    await dialog.locator('footer button:not(:disabled)').waitFor()
    assert.equal(await dialog.locator('input:checked').count(), 1)
    assert.equal(await dialog.evaluate((el) => getComputedStyle(el).animationName), 'none')
    await page.keyboard.press('Escape')
    await select('chat')
    await page.locator('[data-nav=review]').click()
    await active.locator('.lf-bars span').nth(23).waitFor()
    await fit(active.locator('.lf-page'))
    await button(active, '复盘来源').click()
    const sheet = page.locator('dialog.lf-modal[open]')
    await sheet.locator('input:checked').first().waitFor()
    assert.equal(await sheet.locator('input:checked').count(), 1)
    await page.keyboard.press('Escape')
    await page.emulateMedia({ reducedMotion: 'no-preference' })
  })
}
