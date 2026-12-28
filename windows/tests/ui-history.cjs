'use strict'
const fs = require('node:fs'),
  path = require('node:path'),
  assert = require('node:assert/strict')
module.exports = async (page, check, { root, tag, profile, app }) => {
  const chat = page.locator('main[data-view=chat]')
  const side = page.locator('.j-side')
  const list = chat.locator('[data-virtuoso-scroller]')
  const title = side.locator('.j-history').filter({ hasText: '6,000' })
  const trace = []
  const snap = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  const capture = async () =>
    page.evaluate(() => {
      const log = document.querySelector('main[data-view=chat] [data-virtuoso-scroller]')
      return {
        offset: log.scrollTop,
        remaining: log.scrollHeight - log.clientHeight - log.scrollTop,
        rows: log.querySelectorAll('article').length,
        heap: performance.memory?.usedJSHeapSize,
        bottom: log.querySelector('article:last-of-type')?.innerText.slice(0, 10),
      }
    })
  await check('新资料 · 载入合成会话与协作组', async () => {
    await title.waitFor()
    assert(await side.getByText('协作组', { exact: false }).isVisible())
  })
  await check('长聊天 · 默认定位末尾', async () => {
    await title.click()
    await list.waitFor()
    await chat.locator('article').filter({ hasText: '6000 ·' }).waitFor()
    await page.waitForFunction(() => {
      const el = document.querySelector('main[data-view=chat] [data-virtuoso-scroller]')
      return el.scrollHeight - el.scrollTop - el.clientHeight < 10
    })
    const v = await capture()
    assert.ok(v.rows > 0 && v.rows < 55)
    trace.push(v)
    await snap('bottom')
  })
  await check('长聊天 · 滚轮与触控滚动', async () => {
    const r = await list.boundingBox()
    await page.mouse.move(r.x + r.width / 2, r.y + r.height / 2)
    await page.mouse.wheel(0, -1520)
    await chat.locator('.j-down').waitFor()
    assert.ok((await capture()).remaining > 500)
  })
  await check('长聊天 · 上拉分页不重置末尾', async () => {
    for (let i = 0; i < 6; i++) {
      await list.evaluate((el) => (el.scrollTop = 0))
      await page.waitForFunction(
        () => document.querySelector('main[data-view=chat] [data-virtuoso-scroller]').scrollTop > 50,
      )
      trace.push(await capture())
    }
    assert.ok(trace.at(-1).rows < 55)
    await snap('older')
  })
  await check('长聊天 · 多次切换页面保留阅读位置和未发草稿', async () => {
    const editor = chat.locator('textarea[aria-label=Message]')
    await editor.fill('QA reading bookmark')
    const position = await capture()
    for (const route of ['connectors', 'work', 'memory']) {
      await page.locator('[data-page=' + route + ']').click()
      await page.locator('main[data-view=' + route + ']').waitFor()
      await page.locator('[data-page=chat]').click()
      await list.waitFor()
      await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))))
      const after = await capture()
      assert.ok(Math.abs(after.offset - position.offset) < 6, JSON.stringify({ position, after }))
      assert.equal(await editor.inputValue(), 'QA reading bookmark')
    }
    await editor.fill('')
  })
  await check('记忆 · 800 张卡首屏分段加载，滚动后接续到 60 并可加载下页', async () => {
    await page.locator('[data-page=memory]').click()
    const deck = page.locator('main[data-view=memory]')
    const cells = deck.locator('button.lf-cell')
    // Wait for the initial batch. The observer can already have filled
    // page one on a very tall screen. Verify coverage, not a fixed index
    // outside the buffer, before scrolling like a reader.
    await cells.nth(17).waitFor()
    const initial = await cells.count()
    assert.ok(initial === 18 || initial === 60)
    if (initial < 60)
      assert.ok(
        await cells
          .last()
          .evaluate(
            (el) => el.getBoundingClientRect().bottom > el.closest('.lf-page').getBoundingClientRect().bottom,
          ),
      )
    await cells.last().scrollIntoViewIfNeeded()
    await cells.nth(59).waitFor()
    assert.equal(await cells.count(), 60)
    await deck.locator('.lf-more').click()
    await cells.nth(119).waitFor()
    assert.equal(await cells.count(), 120)
    await page.locator('[data-page=chat]').click()
    await chat.locator('.j-down').waitFor()
  })
  await check('长聊天 · 一键回到底部', async () => {
    await chat.locator('.j-down').click()
    await chat.locator('article').filter({ hasText: '6000 ·' }).waitFor()
  })
  for (const [i, name] of [
    '模拟提问',
    '模拟工具',
    '长回复',
    '模拟错误',
    '模拟慢速',
    '预览与公式',
  ].entries()) {
    await check('聊天恢复 · ' + name + ' 切回原始长会话', async () => {
      await side.locator('.j-history').filter({ hasText: name }).first().click()
      await title.click()
      await chat.locator('article').filter({ hasText: '6000 ·' }).waitFor()
      const m = await capture()
      assert.ok(m.rows < 55)
      trace.push(m)
    })
  }
  await check('搜索 · 从早期消息查找长对话', async () => {
    await page.keyboard.press('Control+k')
    const query = page.locator('.j-query')
    await query.fill('1842 ·')
    await page.locator('dialog .j-option').filter({ hasText: '6,000' }).waitFor()
    await page.keyboard.press('Escape')
  })
  await check('双击重命名 · 确认与取消', async () => {
    await title.dblclick()
    const form = page.locator('.j-modal[open] form input')
    await form.fill('测试 · 長会話 🌟')
    await form.press('Enter')
    await side.locator('.j-history').filter({ hasText: '長会話' }).dblclick()
    await form.fill('cancel')
    await form.press('Escape')
    await side.getByText('测试 · 長会話 🌟').waitFor()
  })
  await check('分支 · 一条新会话，保留原始历史', async () => {
    await chat.locator('article.bot').last().locator('[title=从此处分支]').click()
    await side.locator('.j-history').filter({ hasText: '分支' }).waitFor({ timeout: 9000 })
    await chat.locator('article').filter({ hasText: '6000 ·' }).waitFor()
  })
  await check('归档 · 从归档打开，并恢复至侧栏', async () => {
    await side.locator('.j-history.active [aria-label="Chat menu"]').click()
    await side.locator('.j-menu').getByText('归档').click()
    await side.locator('.j-recent').getByText('归档').click()
    await page.locator('dialog .j-option').filter({ hasText: '分支' }).click()
    await side.locator('.j-history.active').filter({ hasText: '分支' }).waitFor()
    await chat.locator('article').filter({ hasText: '6000 ·' }).waitFor()
  })
  await check('历史 · 重开渲染器恢复记录', async () => {
    await page.reload()
    await side.locator('.j-history').filter({ hasText: '分支' }).click()
    await chat.locator('article').filter({ hasText: '6000 ·' }).waitFor()
    trace.push(await capture())
  })
  await check('长对话 · 收起并恢复侧栏', async () => {
    await page.keyboard.press('Control+b')
    await side.waitFor({ state: 'hidden' })
    await page.keyboard.press('Control+b')
    await side.waitFor()
  })
  fs.writeFileSync(path.join(root, 'logs', tag + '-history.json'), JSON.stringify(trace))
  console.log(JSON.stringify(trace.at(-1)))
}
