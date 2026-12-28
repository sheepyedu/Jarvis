'use strict'
// Run only in the disposable desktop QA app. All messages use synthetic sessions.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function nativeHistory(page, check, { root, profile, tag, app }) {
  const rpc = async (method, p = {}) => {
    const reply = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, p])
    assert.ok(!reply.error, reply.error)
    return reply.data
  }
  const work = page.locator('main[data-view=work]')
  const pane = work.locator('.pane.focused')
  const editor = pane.locator('textarea[aria-label=Message]')
  const desktop = pane.locator('[data-tour=workModes] [data-nav=desktop]')
  const panel = pane.locator('[data-qa=desktop-panel]')
  const ui = (name) => panel.locator('[data-qa="' + name + '"]')
  const native = (name) => ui('native-' + name)
  const choose = (n) =>
    native('session')
      .filter({ hasText: '示例会话 ' + n })
      .click()
  const list = () => ui('desktop-native').click()
  const input = native('input')
  const lines = native('log').locator('[data-native-line]')
  const turn = (status) => panel.locator('[data-turn="' + status + '"]')
  const send = async (text) => {
    await input.fill(text)
    await native('send').click()
    await native('confirm').click()
  }
  const fit = async () => {
    assert.ok(await panel.evaluate((el) => el.scrollWidth <= el.clientWidth + 1))
    assert.ok(
      await native('log').evaluate((el) => el.clientHeight >= 100 && el.scrollWidth <= el.clientWidth + 1),
    )
  }
  const shot = (name) =>
    page.screenshot({ path: path.join(root, 'screens', tag + '-native-' + name + '.png') })
  let id
  const draft = 'QA Jarvis 未发送草稿\n请保留。'
  const original = '仅限原生会话一'
  await check('原生会话 · 验证隔离目录，手动交接和历史浏览分开', async () => {
    const boot = await rpc('bootstrap')
    assert.equal(boot.sandbox, true)
    assert.equal(path.resolve(boot.root).toLowerCase(), path.resolve(profile).toLowerCase())
    await page.locator('[data-page=work]').click()
    await editor.waitFor()
    id = await pane.getAttribute('data-work-id')
    const c = (await rpc('chat.list')).items.find((x) => x.id === id)
    assert.ok(c.work && !c.host && !c.mobile)
    assert.equal(c.agent, 'codex')
    assert.equal((await rpc('chat.history', { id })).length, 0)
    await editor.fill(draft)
    await desktop.click()
    await panel.locator('[data-state=simulated]').waitFor()
    assert.equal(await panel.locator('textarea').inputValue(), draft)
    assert.equal(await native('session').count(), 0)
    await list()
    await native('more').waitFor()
    assert.equal(await native('session').count(), 20)
  })
  await check('原生会话 · 24 条列表翻页、按标题搜索和刷新', async () => {
    await native('more').click()
    await native('session').nth(23).waitFor()
    assert.equal(await native('session').count(), 24)
    assert.equal(await native('more').count(), 0)
    const search = panel.locator('input[type=search]')
    await search.fill('示例会话 24')
    await search.press('Enter')
    await native('session').nth(1).waitFor({ state: 'detached' })
    await native('session').first().waitFor()
    assert.match(await native('session').first().innerText(), /Codex 示例会话 24/)
    await search.fill('')
    await search.press('Enter')
    await native('more').waitFor()
    await native('refresh').click()
    await native('more').waitFor()
    await shot('sessions')
  })
  await check('原生会话 · 32 → 64 → 80 条时间正序，向前翻页保留阅读位置', async () => {
    await choose('01')
    await input.waitFor()
    assert.equal(await lines.count(), 32)
    assert.match(await lines.first().innerText(), /合成问题 25/)
    assert.match(await lines.last().innerText(), /合成回答 40/)
    await lines.last().locator('.katex').waitFor()
    assert.equal(await native('log').locator('a,img,iframe').count(), 0)
    await fit()
    await shot('history')
    const earlier = native('earlier')
    await earlier.scrollIntoViewIfNeeded()
    const first = await lines.first().elementHandle()
    const y = () => first.evaluate((el) => el.getBoundingClientRect().top)
    const before = await y()
    await earlier.click()
    await lines.nth(63).waitFor()
    assert.equal(await lines.count(), 64)
    assert.ok(Math.abs((await y()) - before) < 6)
    await earlier.click()
    await lines.nth(79).waitFor()
    assert.equal(await lines.count(), 80)
    assert.match(await lines.first().innerText(), /合成问题 01/)
    assert.equal(new Set(await lines.evaluateAll((a) => a.map((el) => el.dataset.nativeLine))).size, 80)
    assert.equal(await earlier.count(), 0)
    await native('reload').click()
    await lines.nth(32).waitFor({ state: 'detached' })
    assert.equal(await lines.count(), 32)
  })
  await check('原生会话 · 分会话草稿与二次确认，取消后不发送', async () => {
    assert.equal(await input.inputValue(), '')
    await input.fill(original)
    await native('send').click()
    const verify = await native('confirmation').innerText()
    assert.match(verify, /CLI/)
    assert.match(verify, /Jarvis/)
    assert.match(verify, /Codex 示例会话 01/)
    assert.match(verify, /Workspace/i)
    await native('cancel').click()
    assert.equal(await input.inputValue(), original)
    assert.equal(await panel.locator('[data-turn]').count(), 0)
    await native('back').click()
    await choose('02')
    assert.equal(await input.inputValue(), '')
    await input.fill('会话二单独保留')
    await native('back').click()
    await choose('01')
    assert.equal(await input.inputValue(), original)
  })
  await check('原生会话 · 输入法与组合键不误触，Enter 仅确认，Esc 取消，Shift+Enter 换行', async () => {
    await panel.locator('[data-qa=native-send]:enabled').waitFor()
    await input.focus()
    await input.press('End')
    await input.press('Shift+Enter')
    assert.equal(await input.inputValue(), original + '\n')
    const event = async (options) =>
      input.evaluate((el, opts) => {
        const key = () =>
          el.dispatchEvent(
            new KeyboardEvent('keydown', {
              key: 'Enter',
              code: 'Enter',
              bubbles: true,
              cancelable: true,
              ...opts,
            }),
          )
        if (opts.composition) el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
        const result = key()
        if (opts.composition) el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }))
        return result
      }, options)
    assert.equal(await event({ composition: true }), true)
    assert.equal(await event({ isComposing: true }), true)
    assert.equal(await event({ keyCode: 229 }), true)
    assert.equal(await event({ repeat: true }), false)
    for (const k of ['Control', 'Alt', 'Meta']) await input.press(k + '+Enter')
    assert.equal(await native('confirmation').count(), 0)
    assert.equal(await input.inputValue(), original + '\n')
    await input.press('Enter')
    await native('confirmation').waitFor()
    await page.keyboard.press('Enter')
    await native('confirmation').waitFor()
    assert.equal(
      await native('confirm').evaluate((el) =>
        el.dispatchEvent(
          new KeyboardEvent('keydown', { key: 'Enter', repeat: true, cancelable: true, bubbles: true }),
        ),
      ),
      false,
    )
    await native('confirm').evaluate((el) =>
      el.dispatchEvent(new MouseEvent('click', { detail: 2, bubbles: true })),
    )
    await native('confirmation').waitFor()
    await page.keyboard.press('Escape')
    await native('confirmation').waitFor({ state: 'detached' })
    assert.ok(await input.evaluate((el) => document.activeElement === el))
    assert.equal(await input.inputValue(), original + '\n')
    assert.equal(await panel.locator('[data-turn]').count(), 0)
  })
  await check('原生会话 · 明确确认后发出，刷新只显示一次，回复不进入 Work', async () => {
    await send('隔离续聊一')
    await turn('done').waitFor({ timeout: 14000 })
    await lines.filter({ hasText: '已收到。隔离续聊一' }).waitFor()
    // A terminal event can race ahead of the original send acknowledgement.
    await panel.locator('[data-qa=native-input]:enabled').waitFor()
    assert.equal(await input.inputValue(), '')
    await native('reload').click()
    await lines.filter({ hasText: '已收到。隔离续聊一' }).waitFor()
    assert.equal(await lines.filter({ hasText: '已收到。隔离续聊一' }).count(), 1)
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
  await check('原生会话 · 同文再次确认会显示新回执，重新进入后只保留最新的一次', async () => {
    const latest = lines.filter({ hasText: '已收到。隔离续聊一' })
    const previous = await latest.getAttribute('data-native-line')
    await send('隔离续聊一')
    await panel
      .locator(
        '[data-qa=native-log] article[data-author=assistant]:not([data-native-line="' + previous + '"])',
      )
      .filter({ hasText: '已收到。隔离续聊一' })
      .waitFor({ timeout: 13000 })
    await turn('done').waitFor({ timeout: 13000 })
    await panel.locator('[data-qa=native-input]:enabled').waitFor()
    const next = await latest.getAttribute('data-native-line')
    assert.notEqual(previous, next)
    await native('back').click()
    await choose('01')
    await turn('done').waitFor()
    assert.equal(await latest.count(), 1)
    assert.equal(await latest.getAttribute('data-native-line'), next)
  })
  await check('原生会话 · 运行中切走再返回，确认停止后才恢复发送', async () => {
    await send('模拟慢速')
    await native('stop').waitFor()
    await native('back').click()
    await choose('02')
    assert.equal(await input.inputValue(), '会话二单独保留')
    assert.equal(await native('stop').count(), 0)
    await native('back').click()
    await choose('01')
    await native('stop').waitFor()
    await input.fill('下一条原生草稿')
    assert.ok(await native('send').isDisabled())
    await native('stop').click()
    await turn('cancelled').waitFor()
    await panel.locator('[data-qa=native-send]:enabled').waitFor()
    assert.equal(await input.inputValue(), '下一条原生草稿')
  })
  await check('原生会话 · 普通问答需显式选择，提交后等待完成', async () => {
    await input.fill('模拟提问')
    await native('send').click()
    const queued = await native('confirm').evaluate(
      (button, id) =>
        new Promise((resolve) => {
          const off = window.jarvis.on('native.turn', (turn) => {
            if (turn.chatId !== id || !turn.question) return
            off()
            clearTimeout(timer)
            resolve(true)
          })
          const timer = setTimeout(() => {
            off()
            resolve(false)
          }, 12000)
          button.click()
          document.querySelector('[data-page=chat]').click()
        }),
      id,
    )
    assert.ok(queued)
    await page.locator('main[data-view=chat] .j-hello').waitFor()
    await page.evaluate(
      () => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r()))),
    )
    assert.equal(await page.locator('main[data-route=work] [data-qa=native-question]').count(), 0)
    await page.locator('[data-page=work]').click()
    const q = native('question')
    await q.waitFor({ timeout: 13000 })
    const submit = q.locator('button[type=submit]')
    assert.ok(await submit.isDisabled())
    await q.locator('input[type=radio]').first().check()
    await submit.click()
    await q.waitFor({ state: 'detached', timeout: 13000 })
    await turn('done').waitFor({ timeout: 13000 })
    assert.equal(await q.count(), 0)
  })
  await check('原生会话 · 额度不足回执保留且可重新编辑，不自动重发', async () => {
    await send('模拟错误')
    await turn('failed').waitFor({ timeout: 13000 })
    assert.match(await turn('failed').innerText(), /额度|Quota/)
    await turn('failed').locator('button').click()
    assert.equal(await input.inputValue(), '模拟错误')
    await ui('desktop-launcher').click()
    assert.equal(await panel.locator('textarea').inputValue(), draft)
  })
  await check('原生会话 · Orca 只读，历史和聊天草稿隔离', async () => {
    await panel.getByLabel('Desktop client', { exact: true }).selectOption('orca')
    await list()
    await choose('01')
    await native('readonly').waitFor()
    assert.equal(await input.count(), 0)
    assert.equal(await native('send').count(), 0)
    assert.equal(await lines.count(), 32)
    await ui('desktop-launcher').click()
    await panel.getByLabel('Desktop client', { exact: true }).selectOption('codex')
    await ui('desktop-back').click()
    assert.equal(await editor.inputValue(), draft)
  })
  await check('原生会话 · 分屏窄栏可阅读与确认，两个 Work 标签互不串稿', async () => {
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 920, height: 640 }),
    )
    await work.locator('[aria-label="New work"]').click()
    await work.locator('[data-tab].picked:not([data-tab="' + id + '"])').waitFor()
    await editor.fill('第二个工作区')
    await work.locator('[data-qa=arrange-work]').click()
    const picker = page.locator('[data-qa=pane-picker]')
    await picker.locator('[data-add-pane="' + id + '"]').click()
    await picker.locator('button.primary').click()
    await desktop.click()
    await list()
    await choose('02')
    assert.equal(await input.inputValue(), '会话二单独保留')
    await lines.nth(31).waitFor()
    await fit()
    await shot('split')
    await native('send').click()
    await native('confirm').scrollIntoViewIfNeeded()
    await fit()
    await native('cancel').click()
    await ui('desktop-back').click()
    assert.equal(await editor.inputValue(), draft)
    assert.equal(
      await work.locator('.pane:not(.focused) textarea[aria-label=Message]').inputValue(),
      '第二个工作区',
    )
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
  await check('原生会话 · 两个分屏确认同一原生记录，较旧的请求失效并保留输入', async () => {
    const originalPane = work.locator('.pane[data-work-id="' + id + '"]')
    const otherPane = work.locator('.pane:not([data-work-id="' + id + '"])')
    await desktop.click()
    await list()
    await choose('02')
    await native('send').click()
    await native('confirmation').waitFor()
    await otherPane.locator('[data-tour=workModes] [data-nav=desktop]').click()
    await list()
    await choose('02')
    assert.equal(await input.inputValue(), '')
    await send('另一分屏明确续聊')
    await turn('done').waitFor({ timeout: 13000 })
    await originalPane.locator('[data-qa=native-confirm]').click()
    await panel
      .locator('[role=alert]')
      .filter({ hasText: /已变化|changed/i })
      .waitFor()
    assert.equal(await input.inputValue(), '会话二单独保留')
    assert.ok(await native('send').isDisabled())
    assert.equal(await panel.locator('[data-turn]').count(), 0)
    await native('reload').click()
    await panel.locator('[data-qa=native-send]:enabled').waitFor()
    assert.equal(await input.inputValue(), '会话二单独保留')
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
}
