'use strict'
// Two boundaries here: Windows keyboard routing, and renderer requests checked
// by the main process. Never run against a connected profile.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function commands(page, check, { root, tag }) {
  const modal = page.locator('dialog[open]').last(),
    home = page.locator('main[data-view=chat]'),
    field = home.locator('.j-hello [aria-label="Ask Jarvis"]'),
    text = home.locator('textarea[aria-label=Message]')
  const rpc = (method, args = {}) => page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, args])
  const list = async () => (await rpc('chat.list')).data.items
  assert.equal((await rpc('bootstrap')).data.sandbox, true)
  const enter = async (f, v) => {
    await f.fill(v)
    await f.press('Enter')
  }
  const escape = async () => {
    await modal.waitFor()
    await page.keyboard.press('Escape')
    await modal.waitFor({ state: 'hidden' })
  }
  const shot = (k) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + k + '.png') })
  const find = (txt) => page.locator('.j-notice').filter({ hasText: txt }).waitFor()
  const nav = (k) => page.locator('[data-page="' + k + '"]').click()
  const accounts = []
  try {
    await check('动效 · 首页图标使用独立动画轨道，无重叠和越界', async () => {
      assert.deepEqual((await rpc('connectors.orbit')).data.items, [])
      for (const source of [
        'codex',
        'claude',
        'dsh',
        'antigravity',
        'orca',
        'browser',
        'calendar',
        'zoom',
        'github',
        'feishu',
      ]) {
        const row = await rpc('connectors.connect', { source, label: 'QA', interval: 0 })
        assert.ok(!row.error, row.error)
        accounts.push(row.data.id)
      }
      // Source names arrive asynchronously from the isolated connector summary.
      await home.locator('.j-orbit').nth(9).waitFor()
      const positions = await home.locator('.j-orbit').evaluateAll((els) =>
        els.map((el) => {
          const r = el.getBoundingClientRect()
          return {
            x: r.x,
            y: r.y,
            w: r.width,
            h: r.height,
            inside: r.left >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && r.top >= 0,
            count: el.getAnimations().length,
          }
        }),
      )
      assert.ok(positions.length >= 10)
      for (const [i, a] of positions.entries()) {
        assert.ok(a.inside && a.count > 0, JSON.stringify(a))
        for (const b of positions.slice(i + 1))
          assert.ok(Math.abs(a.x - b.x) >= a.w || Math.abs(a.y - b.y) >= a.h, 'icons overlap')
      }
    })
    await check('动效 · 减少动态效果时停止轨道和背景', async () => {
      await page.emulateMedia({ reducedMotion: 'reduce' })
      try {
        await page.waitForFunction(
          () =>
            matchMedia('(prefers-reduced-motion: reduce)').matches &&
            [...document.querySelectorAll('.j-orbit')].every((el) =>
              el.getAnimations().every((a) => a.playState === 'paused'),
            ),
          undefined,
          { polling: 50 },
        )
      } catch (error) {
        console.log(
          'Orbit reduced motion',
          await page.evaluate(() => ({
            reduced: matchMedia('(prefers-reduced-motion: reduce)').matches,
            hidden: document.hidden,
            states: [...document.querySelectorAll('.j-orbit')].map((el) =>
              el.getAnimations().map((a) => [a.constructor.name, a.playState]),
            ),
          })),
        )
        throw error
      }
      assert.equal(
        await home
          .locator('canvas')
          .first()
          .evaluate((el) => el.getAnimations().length),
        0,
      )
      await page.emulateMedia({ reducedMotion: 'no-preference' })
    })
  } finally {
    for (const id of accounts) await rpc('connectors.disconnect', { id })
  }
  await check('首页 · 中文输入法确认不发送，Shift+Enter 真换行，长文本限制高度', async () => {
    await field.fill('第一行')
    await field.evaluate((el) =>
      el.dispatchEvent(
        new KeyboardEvent('keydown', { key: 'Enter', isComposing: true, cancelable: true, bubbles: true }),
      ),
    )
    assert.equal(await field.inputValue(), '第一行')
    const h = (await field.boundingBox()).height
    await field.press('End')
    await field.press('Shift+Enter')
    await page.keyboard.insertText('第二行')
    assert.equal(await field.inputValue(), '第一行\n第二行')
    assert.ok((await field.boundingBox()).height > h)
    await field.fill('很多行\n'.repeat(60))
    assert.ok(
      await field.evaluate(
        (el) => el.clientHeight < el.scrollHeight && el.clientHeight <= innerHeight * 0.21,
      ),
    )
    assert.equal((await list()).length, 0)
    await field.fill('')
    assert.equal((await field.boundingBox()).height, h)
  })
  await check('快捷键 · Ctrl+B 两次保留草稿，Ctrl+L 定位输入', async () => {
    await field.fill('QA-one')
    await page.keyboard.press('Control+b')
    await page.locator('aside.j-side').waitFor({ state: 'hidden' })
    await page.keyboard.press('Control+b')
    await page.locator('aside.j-side').waitFor()
    await page.locator('[data-page=chat]').focus()
    await page.keyboard.press('Control+l')
    assert.ok(await field.evaluate((el) => el === document.activeElement))
    assert.equal(await field.inputValue(), 'QA-one')
  })
  await check('快捷键 · 搜索弹窗内 Ctrl+N 不创建聊天', async () => {
    await page.keyboard.press('Control+k')
    await modal.locator('input').waitFor()
    await page.keyboard.press('Control+n')
    await escape()
    assert.equal((await list()).length, 0)
  })
  await check('首页 · 键盘选择、退出补全和 Tab 填入不发送', async () => {
    await field.fill('/')
    const selected = home.locator('[aria-selected=true][role=option]')
    const a = await selected.innerText()
    await field.press('ArrowDown')
    assert.notEqual(await selected.innerText(), a)
    await field.press('ArrowUp')
    assert.equal(await selected.innerText(), a)
    await field.press('Escape')
    await selected.waitFor({ state: 'hidden' })
    await field.fill('/tim')
    await selected.waitFor()
    await shot('palette')
    await field.press('Tab')
    assert.equal(await field.inputValue(), '/timer ')
    assert.equal((await list()).length, 0)
  })
  await check('首页 · 失败的定时指令保留文本', async () => {
    await enter(field, '/timer 0m invalid')
    await find('有效')
    assert.equal(await field.inputValue(), '/timer 0m invalid')
    assert.equal((await rpc('life.schedule.list')).data.items.length, 0)
  })
  await check('首页 · 不将 Work 专用命令发送给模型', async () => {
    await enter(field, '/terminal')
    await find('不支持')
    assert.equal((await list()).length, 0)
    assert.equal(await field.inputValue(), '/terminal')
  })
  await check('跨页 · 待办草稿只预填，关闭时不创建任务', async () => {
    await enter(field, '/todo QA-uncommitted')
    assert.equal(await modal.getByPlaceholder('待办内容').inputValue(), 'QA-uncommitted')
    await escape()
    assert.equal(await page.getByText('QA-uncommitted', { exact: true }).count(), 0)
    await nav('chat')
    await field.waitFor()
  })
  await check('聊天 · 输入法合成时按回车不发送', async () => {
    await page.keyboard.press('Control+n')
    await text.fill('QA-compose')
    await text.evaluate((el) =>
      el.dispatchEvent(
        new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, isComposing: true, cancelable: true }),
      ),
    )
    assert.equal(await text.inputValue(), 'QA-compose')
    assert.equal((await rpc('chat.history', { id: (await list())[0].id })).data.length, 0)
  })
  await check('聊天 · Shift+Enter 换行，Enter 发送一次', async () => {
    await text.press('End')
    await text.press('Shift+Enter')
    await page.keyboard.insertText('QA-line2')
    assert.equal(await text.inputValue(), 'QA-compose\nQA-line2')
    await text.press('Enter')
    await home.locator('article.bot').filter({ hasText: '已收到' }).waitFor({ timeout: 10000 })
    await home.locator('article.bot [data-qa=usage]').waitFor({ timeout: 10000 })
    assert.equal((await rpc('chat.history', { id: (await list())[0].id })).data.length, 2)
  })
  await check('聊天 · /status 显示当前 ID 和权限', async () => {
    await enter(text, '/status')
    assert.equal(await modal.locator('code').innerText(), (await list())[0].id)
    await escape()
  })
  await check('聊天 · /help 选择命令回填而不执行', async () => {
    await enter(text, '/help')
    await modal.locator('.j-option b').filter({ hasText: '/plan' }).click()
    assert.equal(await text.inputValue(), '/plan ')
    await text.press('Enter')
    await find('规划')
    assert.equal((await rpc('chat.history', { id: (await list())[0].id })).data.length, 2)
  })
  await check('聊天 · /side 独立分支执行，原会话历史不变', async () => {
    const id = (await list())[0].id
    await enter(text, '/side QA-fork')
    await home.locator('article.bot').filter({ hasText: 'QA-fork' }).waitFor({ timeout: 10000 })
    assert.equal((await list()).length, 2)
    assert.equal((await rpc('chat.history', { id })).data.length, 2)
  })
  await check('聊天 · /clear 切换空白上下文保留历史', async () => {
    await enter(text, '/clear')
    await home.locator('.j-empty').waitFor()
    assert.equal((await list()).length, 3)
  })
  await check('终端 · 拒绝首页会话直接启动终端', async () => {
    const reply = await rpc('agents.terminalStart', {
      id: 'qa-disabled',
      chatId: (await list())[0].id,
      access: 'read',
      agent: 'codex',
    })
    assert.match(reply.error, /Invalid terminal context/)
  })
  await check('Work · 首页进入工作区、拒绝错误的终端权限', async () => {
    await enter(text, '/work QA-sandbox')
    const work = page.locator('main[data-view=work]')
    const chatId = await work.locator('[data-tab].picked').getAttribute('data-tab')
    assert.equal(await work.locator('textarea[aria-label=Message]').inputValue(), 'QA-sandbox')
    const reply = await rpc('agents.terminalStart', {
      id: 'qa-context',
      chatId,
      access: 'full',
      agent: 'codex',
    })
    assert.match(reply.error, /Invalid terminal context/)
  })
  await check('Work · /terminal 进入真实 ConPTY，离开后保留进程', async () => {
    const work = page.locator('main[data-view=work]')
    await enter(work.locator('textarea[aria-label=Message]'), '/terminal')
    const terms = work.locator('.xterm-rows').filter({ hasText: 'Jarvis test terminal' })
    await terms.waitFor({ timeout: 10000 })
    await nav('memory')
    await page.getByTestId('life-memory').waitFor()
    await nav('work')
    await terms.waitFor()
  })
  await check('终端 · 重载窗口释放旧本地终端，旧输入不能接管新终端', async () => {
    const chatId = await page.locator('main[data-view=work] [data-tab].picked').getAttribute('data-tab')
    const id = require('node:crypto').randomUUID()
    const r = await rpc('agents.terminalStart', { id, chatId, agent: 'codex', access: 'read' })
    assert.ok(!r.error, r.error)
    await page.reload()
    await field.waitFor()
    const result = await rpc('agents.terminalStop', { id })
    assert.equal(result.data, false)
  })
}
