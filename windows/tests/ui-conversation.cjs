'use strict'
// Seed only the two newly created chats in the runner's disposable QA profile.
// The interactive checks use the visible renderer, not a privileged renderer API.
const path = require('node:path')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const { DatabaseSync } = require('node:sqlite')
module.exports = async function conversation(page, check, { root, profile, tag }) {
  const active = page.locator('main[data-view]')
  const finder = active.locator('.j-find')
  const query = finder.locator('input')
  const editor = active.locator('textarea[aria-label="Message"]')
  const status = async (text) =>
    finder.locator('[role=status]').filter({ hasText: text }).waitFor({ timeout: 12000 })
  const matched = active.locator('article[data-match=true]')
  const open = (title) => page.locator('.j-history').filter({ hasText: title }).first().click()
  const shot = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  const rpc = async (m, p = {}) => {
    const r = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
    if (r.error) throw Error(r.error)
    return r.data
  }
  const homeTitle = 'QA-Scan-6000',
    workTitle = 'QA-Code-Panel'
  let home, work
  await check('会话 · 独立测试目录与 6000 条长历史', async () => {
    const boot = await rpc('bootstrap')
    assert.equal(boot.sandbox, true)
    assert.equal(path.resolve(profile).toLowerCase(), path.resolve(boot.root).toLowerCase())
    home = await rpc('chat.create', { title: homeTitle })
    work = await rpc('chat.create', { title: workTitle, work: true })
    const db = new DatabaseSync(path.join(profile, 'Jarvis.db'))
    try {
      const insert = db.prepare('INSERT INTO messages(id,chat,role,content,body) VALUES(?,?,?,?,?)')
      const push = (id, role, text) =>
        insert.run(randomUUID(), id, role, text, JSON.stringify({ agent: 'codex', at: Date.now() }))
      db.exec('PRAGMA busy_timeout=3000; PRAGMA foreign_keys=ON; BEGIN IMMEDIATE')
      for (let i = 1; i <= 6000; i++)
        push(
          home.id,
          i % 2 ? 'user' : 'assistant',
          i === 3
            ? '03 · Needle.* QA old'
            : i === 5999
              ? '5999 · needle.* NEEDLE.*'
              : i === 6000
                ? '6000 · Last answer'
                : 'QA sample #' + i,
        )
      push(work.id, 'user', '> 回复 Jarvis：\n> old content\n\nMy question')
      push(
        work.id,
        'assistant',
        '~~~ts\n' + Array.from({ length: 30 }, (_, i) => 'const line' + i + ' = ' + i).join('\n') + '\n~~~',
      )
      push(
        work.id,
        'assistant',
        '| Header | Value |\n|---|---|\n' +
          Array.from({ length: 63 }, (_, i) => '| Row ' + i + ' | ' + i + ' |').join('\n'),
      )
      push(
        work.id,
        'assistant',
        '~~~html\n<h1>Static preview</h1><script>document.body.innerHTML="unsafe"</script>\n~~~',
      )
      db.exec('COMMIT')
    } finally {
      db.close()
    }
    await open(homeTitle)
    await active
      .getByText(/6000 · Last answer/)
      .first()
      .waitFor()
  })
  await check('会话 · 修饰键、输入法和重复按键不发送', async () => {
    await editor.fill('QA draft')
    for (const key of ['Control+Enter', 'Alt+Enter', 'Meta+Enter']) await editor.press(key)
    await editor.evaluate((el) => {
      for (const flags of [{ isComposing: true }, { repeat: true }])
        el.dispatchEvent(
          new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true, ...flags }),
        )
    })
    await editor.evaluate((el) => {
      el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
      el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
      el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }))
    })
    assert.equal(await editor.inputValue(), 'QA draft')
    assert.equal((await rpc('chat.history', { id: home.id, n: 1 }))[0].content, '6000 · Last answer')
    await editor.press('End')
    await editor.press('Shift+Enter')
    assert.equal(await editor.inputValue(), 'QA draft\n')
  })
  await check('会话 · 引用保留原草稿', async () => {
    await active.locator('article.bot').last().locator('[title="引用"]').click()
    assert.equal(await editor.inputValue(), '> 回复 Jarvis：\n> 6000 · Last answer\n\nQA draft\n')
  })
  await check('会话 · 跨历史页逐处查找、字面转义、大小写与首尾循环', async () => {
    await editor.press('Control+f')
    await query.fill('needle.*')
    await status('1/3')
    await matched.filter({ hasText: 'QA old' }).waitFor()
    await page.waitForFunction(() => {
      const row = document.querySelector('main[data-view] article[data-match=true]'),
        list = row?.closest('[data-virtuoso-scroller]')
      if (!list) return false
      const a = row.getBoundingClientRect(),
        b = list.getBoundingClientRect()
      return a.bottom > b.top && a.top < b.bottom
    })
    await shot('find')
    await query.press('Shift+Enter')
    await status('3/3')
    await matched.filter({ hasText: '5999' }).waitFor()
    assert.equal(await finder.locator('mark').innerText(), 'NEEDLE.*')
    await query.press('Enter')
    await status('1/3')
    await query.press('Control+g')
    await status('2/3')
    assert.ok((await active.locator('article').count()) < 65)
  })
  await check('会话 · 清空、无结果、Esc 还原焦点、查询不覆盖草稿', async () => {
    await query.fill('unmatched-qa-1748')
    await status('无结果')
    await query.fill('')
    await status('0/0')
    await query.press('Escape')
    await finder.waitFor({ state: 'hidden' })
    assert.ok(await editor.evaluate((el) => document.activeElement === el))
    assert.ok((await editor.inputValue()).includes('QA draft'))
    await editor.fill('/find needle.*')
    await editor.press('Enter')
    await status('1/3')
    await query.press('Enter')
    await status('2/3')
  })
  await check('Work · 独立查找和过滤重复嵌套引用', async () => {
    await open(workTitle)
    await active.locator('[data-qa=find-in-chat]').click()
    assert.equal(await query.inputValue(), '')
    await query.fill('My question')
    await status('1/1')
    await matched.locator('[title="引用"]').click()
    const draft = await editor.inputValue()
    assert.match(draft, /My question/)
    assert.doesNotMatch(draft, /old content/)
    await finder.locator('[title="关闭查找"]').click()
  })
  await check('Work · 代码折叠、字号、长行与引用', async () => {
    const panel = active.locator('.j-code-panel').filter({ hasText: 'const line0' })
    assert.doesNotMatch(await panel.locator('pre').innerText(), /line29/)
    await panel.getByText('展开全部代码').click()
    assert.match(await panel.locator('pre').innerText(), /line29/)
    await panel.locator('[title="自动换行"]').click()
    assert.equal(await panel.locator('pre').getAttribute('data-wrap'), 'true')
    await panel.locator('[title="增大字号"]').click()
    assert.equal(await panel.locator('pre').evaluate((el) => getComputedStyle(el).fontSize), '15px')
    await panel.locator('[title="恢复默认字号"]').click()
    await panel.getByText('收起代码').click()
    await panel.locator('[title="引用代码到草稿"]').click()
    assert.match(await editor.inputValue(), /line28 = …/)
    assert.match(await editor.inputValue(), /My question/)
    await shot('code')
  })
  await check('Work · 63 行表格翻页，标题保留', async () => {
    await editor.press('Control+f')
    await query.fill('Header')
    await status('1/1')
    await matched.locator('.j-table').waitFor()
    await query.press('Escape')
    const table = active.locator('.j-table')
    await table.locator('[title="下一页"]').click()
    assert.equal(await table.locator('tbody tr').count(), 3)
    await table.getByText('Row 62', { exact: true }).waitFor()
    assert.equal(await table.locator('thead th').first().innerText(), 'Header')
    await table.locator('[title="上一页"]').click()
    assert.equal(await table.locator('tbody tr').count(), 60)
  })
  await check('Work · HTML 静态预览与源码切换', async () => {
    await editor.press('Control+f')
    await query.fill('Static preview')
    await status('1/1')
    await matched.locator('.j-code-panel').waitFor()
    await query.press('Escape')
    const panel = active.locator('.j-code-panel').filter({ hasText: 'HTML' })
    await panel.locator('button').filter({ hasText: '预览' }).first().click()
    const preview = panel.frameLocator('iframe')
    await preview.locator('h1').filter({ hasText: 'Static preview' }).waitFor()
    assert.equal(await preview.locator('script').count(), 0)
    await panel.getByText('源码').click()
    await panel.locator('pre').waitFor()
  })
  await check('会话 · 返回后恢复原查询和选中位置', async () => {
    await open(homeTitle)
    await status('2/3')
    assert.equal(await query.inputValue(), 'needle.*')
    await matched.filter({ hasText: '5999' }).waitFor()
  })
}
