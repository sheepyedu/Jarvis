'use strict'
// Isolated QA only. No prompts are sent and no external clients are opened.
const assert = require('node:assert/strict')
module.exports = async function unsent(page, check) {
  const rpc = async (m, p = {}) => {
    const result = await page.evaluate(([method, args]) => window.jarvis.call(method, args), [m, p])
    if (result.error) throw Error(result.error)
    return result.data
  }
  const list = async () => (await rpc('chat.list')).items
  const home = page.locator('main[data-view=chat]')
  const landing = home.getByLabel('Ask Jarvis', { exact: true })
  const editor = home.locator('textarea[aria-label=Message]')
  const nav = (key) => page.locator('[data-page="' + key + '"]').click()
  const row = (id) => page.locator('.j-history[data-chat="' + id + '"]')
  const hide = async (id) => {
    await rpc('chat.edit', { id, patch: { archived: true } })
    await landing.waitFor()
  }
  const fresh = async (prompt) => {
    const matches = (await list()).filter((c) => c.draft === prompt)
    assert.equal(matches.length, 1, 'Expected a single independent draft')
    assert.ok(!matches[0].work && !matches[0].archived)
    assert.equal((await rpc('chat.history', { id: matches[0].id })).length, 0)
    return matches[0].id
  }
  const alpha = 'QA-landing-早上好\n第二行  '
  let target, other
  await check('首页草稿 · 切换主区、收起侧栏再返回，保留输入且不提前建会话', async () => {
    assert.equal((await rpc('bootstrap')).sandbox, true)
    assert.equal((await list()).length, 0)
    await landing.fill(alpha)
    await nav('memory')
    await page.locator('main[data-view=memory]').waitFor()
    await page.keyboard.press('Control+b')
    await page.locator('.j-side').waitFor({ state: 'hidden' })
    await page.keyboard.press('Control+b')
    await nav('chat')
    assert.equal(await landing.inputValue(), alpha)
    assert.equal((await list()).length, 0)
  })
  await check('首页草稿 · Ctrl+N 只创建一条，保留多行与尾部空格', async () => {
    await landing.press('Control+n')
    await editor.waitFor()
    assert.equal(await editor.inputValue(), alpha)
    assert.equal((await list()).length, 1)
    const id = await fresh(alpha)
    await hide(id)
  })
  await check('首页草稿 · 点击新对话不发送、不复制两份', async () => {
    const text = 'QA-landing-button'
    await landing.fill(text)
    await page.locator('[data-qa=new]').click()
    await editor.waitFor()
    assert.equal(await editor.inputValue(), text)
    assert.equal((await list()).length, 2)
    await hide(await fresh(text))
  })
  await check('首页草稿 · 打开已有聊天保留两份独立内容', async () => {
    target = await rpc('chat.create', { title: 'QA target' })
    other = await rpc('chat.create', { title: 'QA other' })
    await rpc('chat.edit', { id: target.id, patch: { draft: 'QA pre-existing' } })
    await row(target.id).waitFor()
    const text = 'QA before sidebar'
    await landing.fill(text)
    await row(target.id).click()
    await editor.waitFor()
    assert.equal(await editor.inputValue(), 'QA pre-existing')
    const id = await fresh(text)
    assert.notEqual(id, target.id)
    await row(id).click()
    await page.waitForFunction(
      (value) => document.querySelector('main[data-view=chat] textarea[aria-label=Message]')?.value === value,
      text,
    )
    assert.equal((await list()).find((c) => c.id === target.id).draft, 'QA pre-existing')
    await hide(id)
  })
  await check('首页草稿 · 快速连点两条历史只存一次，最后一次导航生效', async () => {
    const text = 'QA before double navigation'
    const n = (await list()).length
    await landing.fill(text)
    await page.evaluate(
      ([a, b]) => {
        for (const id of [a, b]) document.querySelector('[data-chat="' + id + '"]').click()
      },
      [target.id, other.id],
    )
    await row(other.id).and(page.locator('.active')).waitFor()
    assert.equal(await editor.inputValue(), '')
    await fresh(text)
    assert.equal((await list()).length, n + 1)
    await hide(other.id)
  })
  await check('首页草稿 · 主动 /new 指令不被误存成草稿', async () => {
    const n = (await list()).length
    await landing.fill('/new')
    await landing.press('Enter')
    await editor.waitFor()
    assert.equal(await editor.inputValue(), '')
    const items = await list()
    assert.equal(items.length, n + 1)
    assert.ok(!items.some((c) => c.draft === '/new'))
    for (const c of items) assert.equal((await rpc('chat.history', { id: c.id })).length, 0)
  })

  await check('Work · 归档单栏中当前会话，恢复前一个标签及两份草稿', async () => {
    const a = await rpc('chat.create', { work: true, title: 'QA previous work' })
    const b = await rpc('chat.create', { work: true, title: 'QA archive work' })
    const active = page.locator('main[data-view=work]')
    const field = active.locator('.pane.focused textarea[aria-label=Message]')
    await row(a.id).click()
    await field.fill('Draft A')
    await row(b.id).click()
    await active.locator('[data-tab="' + b.id + '"].picked').waitFor()
    await field.fill('Draft B')
    await row(b.id).locator('[aria-label="Chat menu"]').click()
    await page.locator('.j-menu button').filter({ hasText: '归档' }).click()
    await active.locator('[data-tab="' + a.id + '"].picked').waitFor()
    await page.waitForFunction(
      () =>
        document.querySelector('main[data-view=work] .pane.focused textarea[aria-label=Message]')?.value ===
        'Draft A',
    )
    assert.equal(await active.locator('.pane').count(), 1)
    await page.waitForFunction(
      async (id) =>
        (await window.jarvis.call('chat.list', {})).data.items.some(
          (c) => c.id === id && c.archived && c.draft === 'Draft B',
        ),
      b.id,
    )
  })
  await check('外观 · 两种主题下核对按钮白字和强调色文本的实际对比度', async () => {
    await page.keyboard.press('Control+,')
    for (const theme of ['dark', 'light']) {
      await page.locator('[data-theme=' + theme + ']').click()
      await page.locator('[data-theme=' + theme + '][aria-pressed=true]').waitFor()
      for (const key of ['blue', 'violet', 'jade', 'coral', 'graphite', 'system']) {
        await page.locator('[data-tone=' + key + ']').click()
        await page.locator('[data-tone=' + key + '][aria-pressed=true]').waitFor()
        const ratios = await page.evaluate(() => {
          const style = getComputedStyle(document.documentElement)
          const canvas = document.createElement('canvas')
          canvas.width = canvas.height = 1
          const ctx = canvas.getContext('2d')
          function y(name) {
            ctx.fillStyle = style.getPropertyValue(name)
            ctx.fillRect(0, 0, 1, 1)
            return Array.from(ctx.getImageData(0, 0, 1, 1).data.slice(0, 3), (channel) => {
              const v = channel / 255
              return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4
            }).reduce((sum, v, i) => sum + v * [0.2126, 0.7152, 0.0722][i], 0)
          }
          const accent = y('--accent')
          return [
            1.05 / (y('--blue') + 0.05),
            ...['--panel', '--card', '--input'].map((name) => {
              const bg = y(name)
              return (Math.max(accent, bg) + 0.05) / (Math.min(accent, bg) + 0.05)
            }),
          ]
        })
        assert.ok(
          ratios.every((n) => n >= 4.5),
          JSON.stringify({ theme, key, ratios }),
        )
      }
    }
    await page.keyboard.press('Escape')
  })
}
