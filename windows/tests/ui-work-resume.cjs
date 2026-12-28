'use strict'
// Run only in ui-run's disposable QA profile. No provider, terminal command,
// permission change or answer is needed to exercise renderer recovery.
const assert = require('node:assert/strict')
const { DatabaseSync } = require('node:sqlite')
const { randomUUID } = require('node:crypto')
const path = require('node:path')
module.exports = async (page, check, { root, profile, tag }) => {
  const rpc = async (method, p = {}) => {
    const reply = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, p])
    assert.ok(!reply.error, reply.error)
    return reply.data
  }
  const work = page.locator('main[data-view=work]')
  const pane = (id) => work.locator('.pane[data-work-id="' + id + '"]')
  const editor = (id) => pane(id).locator('textarea[aria-label=Message]')
  const tab = (id) => work.locator('[data-tab="' + id + '"]')
  const menu = page.locator('[data-qa=pane-picker]')
  const arrange = () => work.locator('[data-qa=arrange-work]').click()
  const done = () => menu.locator('button.primary').click()
  const layout = async () => (await rpc('bootstrap')).workLayout
  const state = async () =>
    work.evaluate((el) => ({
      tabs: Array.from(el.querySelectorAll('[data-tab]'), (node) => node.dataset.tab),
      focus: el.querySelector('.pane.focused')?.dataset.workId,
      group: Array.from(el.querySelectorAll('.pane'), (node) => node.dataset.workId),
    }))
  const enterWork = async (id) => {
    await page.reload()
    await page.locator('main[data-view=chat] .j-hello').waitFor()
    assert.equal(await page.locator('main[data-route=work], .j-term, .xterm').count(), 0)
    await page.locator('[data-page=work]').click()
    await pane(id).waitFor()
    assert.equal(await work.locator('.j-term, .xterm').count(), 0)
  }
  const ids = []
  let a, b, c, d
  const note = (i) => 'QA draft ' + i + ' · unsent'
  const order = () => [c, a, b]
  const widths = () => work.locator('.pane').evaluateAll((panes) => panes.map((el) => el.clientWidth))
  await check('恢复 · 初始化隔离库、四个标签、三份 6000 条合成历史和一条待审批记录', async () => {
    const boot = await rpc('bootstrap')
    assert.equal(boot.sandbox, true)
    assert.equal(path.resolve(profile).toLowerCase(), path.resolve(boot.root).toLowerCase())
    assert.equal((await rpc('chat.list')).items.length, 0)
    for (let i = 0; i < 4; i++) {
      const row = await rpc('chat.create', { work: true, agent: 'codex', title: 'QA Layout ' + i })
      ids.push(row.id)
      await rpc('chat.edit', { id: row.id, patch: { draft: note(i) } })
    }
    ;[a, b, c, d] = ids
    const db = new DatabaseSync(path.join(profile, 'Jarvis.db'))
    try {
      db.exec('PRAGMA busy_timeout=3000; PRAGMA foreign_keys=ON; BEGIN IMMEDIATE')
      const insert = db.prepare('INSERT INTO messages(id,chat,role,content,body) VALUES(?,?,?,?,?)')
      const meta = JSON.stringify({ agent: 'codex', at: Date.now() })
      for (let i = 0; i < 3; i++) {
        for (let j = 1; j <= 6000; j++)
          insert.run(
            randomUUID(),
            ids[i],
            j % 2 ? 'user' : 'assistant',
            'QA ' + i + ' · ' + j + ' **Work**',
            meta,
          )
      }
      insert.run(
        randomUUID(),
        c,
        'assistant',
        '',
        JSON.stringify({
          agent: 'codex',
          at: Date.now(),
          running: true,
          question: {
            approval: true,
            requestId: 'QA-PENDING',
            questions: [{ id: 'once', question: 'QA waiting for manual approval' }],
          },
        }),
      )
      db.exec('COMMIT')
    } finally {
      db.close()
    }
    for (const id of ids) await page.locator('.j-history[data-chat="' + id + '"]').click()
    await tab(c).click()
    await arrange()
    for (const id of [a, b]) await menu.locator('[data-add-pane="' + id + '"]').click()
    assert.ok(await menu.locator('[data-add-pane="' + d + '"]').isDisabled())
    await done()
    await pane(c).locator('.j-question').waitFor()
    await editor(a).click()
    assert.deepEqual(await state(), { tabs: ids, focus: a, group: order() })
  })
  let expected
  await check('恢复 · 调整分隔条并保留选中的输入框', async () => {
    const separator = work.locator('.divider').first()
    const before = await widths()
    await separator.press('ArrowRight')
    expected = await widths()
    assert.ok(expected[0] > before[0])
    await page.keyboard.press('Control+l')
    assert.ok(await editor(a).evaluate((e) => e === document.activeElement))
    const saved = await layout()
    assert.deepEqual(saved.group, order())
    assert.equal(saved.ratios.length, 3)
    assert.equal(saved.focus, a)
  })
  await check('恢复 · 重载只读布局，手动进入后恢复焦点、分屏比例、草稿和待审批', async () => {
    await enterWork(a)
    await pane(c).locator('.j-question').filter({ hasText: 'QA waiting' }).waitFor()
    assert.deepEqual(await state(), { tabs: ids, focus: a, group: order() })
    assert.ok((await widths()).every((w, i) => Math.abs(w - expected[i]) <= 2))
    for (let i = 0; i < 3; i++) {
      assert.equal(await editor(ids[i]).inputValue(), note(i))
      await pane(ids[i])
        .locator('article')
        .filter({ hasText: 'QA ' + i + ' · 6000' })
        .waitFor()
      assert.ok((await pane(ids[i]).locator('article').count()) < 55)
    }
    await page.screenshot({ path: path.join(root, 'screens', tag + '-resume.png') })
  })
  await check('分栏 · 从分隔条按 Tab 移入末栏，查找与输入命令跟随键盘焦点', async () => {
    await work.locator('.divider').last().focus()
    await page.keyboard.press('Tab')
    assert.ok(await pane(b).evaluate((el) => el.contains(document.activeElement)))
    await page.keyboard.press('Control+l')
    assert.ok(await editor(b).evaluate((el) => el === document.activeElement))
    await page.keyboard.press('Control+f')
    await pane(b).locator('.j-find input').waitFor()
    assert.equal(await pane(a).locator('.j-find').count(), 0)
    await page.keyboard.press('Escape')
    await editor(a).click()
    assert.equal((await state()).focus, a)
  })
  await check('切换 · 三份长记录连续切换 30 次，不重建消息列表、不移动阅读位置', async () => {
    const log = pane(a).locator('[data-virtuoso-scroller]')
    await log.evaluate((el) => (el.scrollTop = Math.max(0, el.scrollHeight - el.clientHeight - 650)))
    await pane(a).locator('.j-down').waitFor()
    const before = await log.evaluate((el) => el.scrollTop)
    const result = await work.evaluate(async (el, ids) => {
      const logs = Array.from(el.querySelectorAll('.pane [data-virtuoso-scroller]'))
      const times = []
      for (let i = 0; i < 30; i++) {
        const id = ids[i % 3],
          start = performance.now()
        el.querySelector('[data-tab="' + id + '"]').click()
        await new Promise((resolve) => requestAnimationFrame(resolve))
        if (el.querySelector('.pane.focused')?.dataset.workId !== id) throw Error('Lost pane focus')
        times.push(performance.now() - start)
      }
      times.sort((a, b) => a - b)
      return {
        intact: logs.length === 3 && logs.every((e) => e.isConnected),
        median: times[15],
        p95: times[28],
      }
    }, order())
    assert.ok(result.intact)
    assert.ok(Math.abs((await log.evaluate((el) => el.scrollTop)) - before) < 6)
    console.log('Work 30 switches (ms to next animation frame)', result)
  })
  await check('切换 · 组外标签独立显示，重载后点组内标签找回三栏', async () => {
    await tab(d).click()
    assert.deepEqual(await state(), { tabs: ids, focus: d, group: [d] })
    await enterWork(d)
    assert.deepEqual((await layout()).group, order())
    await tab(b).click()
    await pane(c).locator('.j-question button.primary').waitFor()
    assert.deepEqual(await state(), { tabs: ids, focus: b, group: order() })
    assert.equal(await editor(b).inputValue(), note(1))
  })
  await check('上下分屏 · 方向持久化，小窗口可滚动访问每栏', async () => {
    await arrange()
    await menu.locator('[data-orient=rows]').click()
    await done()
    await enterWork(b)
    const dividers = work.locator('.divider[aria-orientation=horizontal]')
    await dividers.first().waitFor()
    assert.equal(await dividers.count(), 2)
    const boxes = await work
      .locator('.pane')
      .evaluateAll((nodes) => nodes.map((el) => [el.offsetTop, el.clientHeight]))
    assert.ok(boxes.every(([y, h], i) => h >= 390 && (!i || y > boxes[i - 1][0])))
    for (const id of order()) {
      await pane(id).locator('[data-virtuoso-scroller]').waitFor()
      assert.ok(
        (await pane(id)
          .locator('.j-log')
          .evaluate((e) => e.clientHeight)) >= 120,
      )
      await editor(id).click()
      assert.ok(await editor(id).evaluate((el) => document.activeElement === el))
    }
    assert.equal((await layout()).vertical, true)
  })
  await check('恢复 · 归档一栏、删除另一栏，第三栏及组外标签不丢失', async () => {
    await rpc('chat.edit', { id: b, patch: { archived: true } })
    await pane(b).waitFor({ state: 'detached' })
    await rpc('chat.remove', { id: a })
    await pane(a).waitFor({ state: 'detached' })
    await enterWork(c)
    assert.deepEqual(await state(), { tabs: [c, d], focus: c, group: [c] })
    const last = (await rpc('chat.history', { id: c, n: 1 }))[0]
    assert.equal(last.running, true)
    assert.equal(last.question.requestId, 'QA-PENDING')
    const chats = (await rpc('chat.list')).items
    assert.equal(chats.length, 3)
    assert.ok(chats.every((row) => row.access === 'read' && row.scope === 'work' && !row.queue?.length))
    assert.equal(chats.find((row) => row.id === b).archived, true)
    assert.equal((await rpc('chat.history', { id: d })).length, 0)
  })
}
