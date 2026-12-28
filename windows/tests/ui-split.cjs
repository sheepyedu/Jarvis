'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { root, tag, app }) => {
  const work = page.locator('main[data-view=work]')
  const menu = page.locator('[data-qa=pane-picker]')
  const open = () => work.locator('[data-qa=arrange-work]').click()
  const current = () => work.locator('[data-tab].picked').getAttribute('data-tab')
  const panes = work.locator('.pane')
  const order = () => menu.locator('[data-pane]').evaluateAll((a) => a.map((el) => el.dataset.pane))
  const item = (id) => menu.locator('[data-pane="' + id + '"]')
  const add = (id) => menu.locator('[data-add-pane="' + id + '"]')
  const done = async () => {
    await menu.locator('button.primary').click()
    await menu.waitFor({ state: 'hidden' })
  }
  const ids = []
  await check('点选分屏 · 单栏不允许移除最后一栏，退出不新建', async () => {
    await page.locator('[data-page=work]').click()
    await work.locator('.pane textarea[aria-label=Message]').waitFor()
    await open()
    assert.ok(await menu.locator('[data-move=hide]').isDisabled())
    await page.keyboard.press('Escape')
    await menu.waitFor({ state: 'hidden' })
    assert.equal(await work.locator('[data-tab]').count(), 1)
  })
  await check('点选分屏 · 新建三个标签并分别填写草稿', async () => {
    for (let i = 0; i < 4; i++) {
      if (i) {
        await work.locator('[aria-label="New work"]').click()
        await work.locator('[data-tab].picked:not([data-tab="' + ids[i - 1] + '"])').waitFor()
      }
      ids.push(await current())
      await work.locator('.pane.focused textarea[aria-label=Message]').fill('QA draft ' + i)
    }
    assert.equal(new Set(ids).size, 4)
  })
  await check('点选分屏 · 从一栏到三栏，第四个被禁用，三份草稿分别保留', async () => {
    await open()
    await add(ids[0]).click()
    await item(ids[0]).waitFor()
    await add(ids[1]).click()
    await item(ids[1]).waitFor()
    assert.deepEqual(await order(), [ids[3], ids[0], ids[1]])
    assert.ok(await add(ids[2]).isDisabled())
    await done()
    assert.equal(await panes.count(), 3)
    for (const [i, k] of [3, 0, 1].entries())
      assert.equal(await panes.nth(i).locator('textarea[aria-label=Message]').inputValue(), 'QA draft ' + k)
  })
  await check('点选分屏 · 移动左右两端、检查边界和小窗口', async () => {
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 920, height: 640 }),
    )
    await open()
    await item(ids[0]).locator('[data-move=left]').click()
    assert.deepEqual(await order(), [ids[0], ids[3], ids[1]])
    assert.ok(await item(ids[0]).locator('[data-move=left]').isDisabled())
    await item(ids[3]).locator('[data-move=right]').click()
    assert.deepEqual(await order(), [ids[0], ids[1], ids[3]])
    assert.ok(await item(ids[3]).locator('[data-move=right]').isDisabled())
    assert.ok(await menu.evaluate((e) => e.scrollWidth <= e.clientWidth + 1))
    await page.screenshot({ path: path.join(root, 'screens', tag + '-picker.png') })
    await done()
    assert.equal(await work.locator('.pane.focused').count(), 1)
    assert.equal(await current(), ids[3])
  })
  await check('点选分屏 · 移除后保留标签、换入第四栏、恢复等宽', async () => {
    await open()
    await item(ids[3]).locator('[data-move=hide]').click()
    await add(ids[2]).click()
    await menu.getByText('等宽', { exact: true }).click()
    assert.deepEqual(await order(), [ids[0], ids[1], ids[2]])
    await done()
    assert.equal(await work.locator('[data-tab]').count(), 4)
    const w = await panes.evaluateAll((a) => a.map((el) => el.offsetWidth))
    assert.ok(Math.max(...w) - Math.min(...w) <= 1)
    assert.equal(await panes.nth(2).locator('textarea[aria-label=Message]').inputValue(), 'QA draft 2')
  })
  const visibleOrder = () => panes.evaluateAll((all) => all.map((e) => e.dataset.workId))
  const point = async (el, side = 0.4) => {
    const b = await el.boundingBox()
    assert.ok(b)
    return [b.x + b.width * side, b.y + b.height * 0.5]
  }
  const header = (index) => panes.nth(index).locator('.pane-title')
  const startDrag = async (i, j) => {
    const a = await point(header(i)),
      b = await point(header(j))
    await page.mouse.move(...a)
    await page.mouse.down()
    await page.mouse.move(...b)
  }
  await check('分屏 · 单次移动跨过标题，预览指示换位方向，释放后只有一个焦点', async () => {
    const a = await visibleOrder()
    await startDrag(1, 0)
    await panes.first().locator('.dropzone.L').waitFor()
    assert.ok(await page.locator('.work-float').isVisible())
    await page.screenshot({ path: path.join(root, 'screens', tag + '-drag.png') })
    await page.mouse.up()
    assert.deepEqual(await visibleOrder(), [a[1], a[0], a[2]])
    assert.equal(await current(), a[1])
    assert.equal(await work.locator('.work-panes[data-rows]').count(), 0)
    assert.equal(await page.locator('.work-float,.dropzone').count(), 0)
  })
  await check('分屏 · Esc 取消后释放不能换位，下一次拖动仍可用', async () => {
    const a = await visibleOrder()
    await startDrag(0, 2)
    await panes.last().locator('.dropzone.R').waitFor()
    await page.keyboard.press('Escape')
    await page.mouse.up()
    assert.deepEqual(await visibleOrder(), a)
    assert.equal(await page.locator('.work-float,.dropzone').count(), 0)
    await startDrag(0, 1)
    await page.mouse.up()
    assert.deepEqual(await visibleOrder(), [a[1], a[0], a[2]])
  })
  await check('分屏 · 拖到应用侧栏放弃，标签和草稿不丢失', async () => {
    const a = await visibleOrder()
    const b = await point(header(2))
    await page.mouse.move(...b)
    await page.mouse.down()
    await page.mouse.move(40, 203, { steps: 5 })
    await page.mouse.up()
    assert.deepEqual(await visibleOrder(), a)
    assert.equal(await page.locator('.work-float,.dropzone').count(), 0)
    assert.equal(await work.locator('[data-tab]').count(), 4)
    assert.equal(await panes.nth(2).locator('textarea[aria-label=Message]').inputValue(), 'QA draft 2')
  })
  await check('分屏 · 从标签中点按住拖到另一标签之前并保留关闭按钮', async () => {
    const selector = work.locator('[data-tab]')
    const order = () => selector.evaluateAll((nodes) => nodes.map((x) => x.dataset.tab))
    const a = await order()
    const from = await point(selector.nth(1)),
      to = await point(selector.first(), 0.1)
    await page.mouse.move(...from)
    await page.mouse.down()
    await page.mouse.move(...to)
    await selector.first().locator('button').waitFor()
    await page.mouse.up()
    assert.deepEqual(await order(), [a[1], a[0], a[2], a[3]])
    assert.equal(await page.locator('[data-insert],.work-float').count(), 0)
    await selector.first().locator('button').click()
    assert.deepEqual(await order(), [a[0], a[2], a[3]])
  })

  // The remaining tabs are A, B and C. A and B share the split, C is
  // outside it, so switching to C unmounts both ordinary chat composers.
  const [a, b, c] = [ids[0], ids[2], ids[3]]
  const tab = (id) => work.locator('[data-tab="' + id + '"]')
  const editor = (id) => work.locator('.pane[data-work-id="' + id + '"] textarea[aria-label=Message]')
  const drafts = async () => {
    const reply = await page.evaluate(() => window.jarvis.call('chat.list', {}))
    assert.ok(!reply.error, reply.error)
    return new Map(reply.data.items.map((row) => [row.id, row.draft || '']))
  }
  const settled = () =>
    page.evaluate(
      () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done(true)))),
    )
  const expectFocus = async (id) => {
    assert.equal(await current(), id)
    assert.equal(await work.locator('.pane.focused').count(), 1)
    await page.keyboard.press('Control+l')
    assert.ok(await editor(id).evaluate((el) => el === document.activeElement))
  }
  const expectSaved = async (text) => {
    // Wait beyond both the IPC refresh and the 420 ms draft debounce. An
    // early assertion can miss a stale second write by a remounted chat.
    await page.waitForTimeout(720)
    const saved = await drafts()
    assert.equal(saved.get(a), text)
    assert.equal(saved.get(b), 'QA draft 2')
    assert.equal(saved.get(c), 'QA draft 3')
    assert.equal(await editor(a).inputValue(), text)
    assert.equal(await editor(b).inputValue(), 'QA draft 2')
    assert.deepEqual(await visibleOrder(), [a, b])
  }
  await check('分屏 · 同一帧离开再重挂载，旧草稿不能覆盖新输入', async () => {
    await tab(a).click()
    await editor(a).fill('QA newest A\n保留尾部空格  ')
    await work.evaluate(
      async (root, [first, outside]) => {
        const openTab = (id) => root.querySelector('[data-tab="' + id + '"]').click()
        openTab(outside)
        await Promise.resolve()
        openTab(first)
      },
      [a, c],
    )
    await expectSaved('QA newest A\n保留尾部空格  ')
  })
  await check('分屏 · 真实鼠标快速跨组往返，新草稿和主动清空均持久化', async () => {
    const here = await point(tab(a)),
      outside = await point(tab(c))
    for (const value of ['QA mouse A', '', 'QA mouse A final']) {
      await editor(a).fill(value)
      // Don't insert a locator wait, animation frame or storage read between
      // these two pointer sequences. The original race occurred in this gap.
      await page.mouse.click(...outside)
      await page.mouse.click(...here)
      await expectSaved(value)
    }
  })
  await check('分屏 · 拖动未选中的标题后 Esc 取消，Ctrl+L 仍返回原会话', async () => {
    await editor(a).click()
    await startDrag(1, 0)
    await page.locator('.work-float').waitFor()
    await page.keyboard.press('Escape')
    await page.mouse.up()
    await settled()
    assert.deepEqual(await visibleOrder(), [a, b])
    assert.equal(await page.locator('.dropzone,.work-float,[data-insert]').count(), 0)
    await expectFocus(a)
  })
  await check('分屏 · 关闭未选中的第三栏，保留原焦点及标签里的草稿', async () => {
    await open()
    await add(c).click()
    await item(c).waitFor()
    await done()
    assert.deepEqual(await visibleOrder(), [a, b, c])
    await tab(a).click()
    await header(2).locator('button').click()
    assert.deepEqual(await visibleOrder(), [a, b])
    await expectFocus(a)
    assert.equal(await work.locator('[data-tab]').count(), 3)
    assert.equal((await drafts()).get(c), 'QA draft 3')
  })
  await check('分屏 · 第二次按下拖动再取消，松开后不触发重命名', async () => {
    const source = await point(tab(a)),
      target = await point(tab(b), 0.7)
    await page.mouse.click(...source)
    await page.mouse.down({ clickCount: 2 })
    await page.mouse.move(...target)
    await page.locator('.work-float').waitFor()
    await page.keyboard.press('Escape')
    await page.mouse.up({ clickCount: 2 })
    await settled()
    assert.equal(await page.locator('dialog[open]').count(), 0)
    assert.equal(await page.locator('.dropzone,.work-float,[data-insert]').count(), 0)
    assert.deepEqual(await visibleOrder(), [a, b])
    await expectFocus(a)
  })
  await check('分屏 · 正常双击仍可重命名，跨栏草稿与持久化内容不变', async () => {
    await tab(a).dblclick()
    const rename = page.locator('dialog[open] form input[data-initial-focus]')
    await rename.fill('QA renamed tab')
    await rename.press('Enter')
    await rename.waitFor({ state: 'hidden' })
    await tab(a).filter({ hasText: 'QA renamed tab' }).waitFor()
    await expectSaved('QA mouse A final')
  })
  await check('分屏 · 回到原标签立即续写，未到达的列表回执不得替换最新草稿', async () => {
    const latest = 'QA before switch'
    const suffix = ' · return and type'
    await editor(a).fill(latest)
    // Stay in one browser task to type before the list refresh. Inserting
    // at the actual caret exposes a stale base value that fill() would hide.
    const result = await work.evaluate(
      async (root, { first, outside, suffix }) => {
        const click = (id) => root.querySelector('[data-tab="' + id + '"]').click()
        click(outside)
        await Promise.resolve()
        const visited = root.querySelector('[data-tab].picked')?.dataset.tab
        click(first)
        await Promise.resolve()
        const field = root.querySelector('.pane[data-work-id="' + first + '"] textarea[aria-label=Message]')
        field.focus()
        field.setSelectionRange(field.value.length, field.value.length)
        const base = field.value
        const inserted = document.execCommand('insertText', false, suffix)
        return { visited, base, inserted, value: field.value }
      },
      { first: a, outside: c, suffix },
    )
    await expectSaved(latest + suffix)
    assert.deepEqual(result, { visited: c, base: latest, inserted: true, value: latest + suffix })
  })
  await check('分屏 · /new 后立即回原标签，输入内容不会拼接已消费的命令', async () => {
    const prompt = 'QA separate draft'
    const next = 'QA typed after new'
    const command = '/new ' + prompt
    await editor(a).fill(command)
    await page.waitForTimeout(720)
    assert.equal((await drafts()).get(a), command)
    // React has committed the new tab, but the IPC acknowledgement for
    // clearing the old composer has not yet updated the list. Observe this
    // real boundary instead of adding network latency or a test-only hook.
    const observation = await work.evaluateHandle(
      (root, { first, next }) => {
        const strip = root.querySelector('.work-tabs')
        const previous = new Set(Array.from(strip.querySelectorAll('[data-tab]'), (item) => item.dataset.tab))
        const result = new Promise((resolve, reject) => {
          const observer = new MutationObserver(() => {
            const added = Array.from(strip.querySelectorAll('[data-tab]')).find(
              (item) => !previous.has(item.dataset.tab),
            )
            if (!added) return
            observer.disconnect()
            clearTimeout(timer)
            strip.querySelector('[data-tab="' + first + '"]').click()
            queueMicrotask(() => {
              const field = root.querySelector(
                '.pane[data-work-id="' + first + '"] textarea[aria-label=Message]',
              )
              if (!field) return reject(Error('Original composer did not remount'))
              field.focus()
              field.setSelectionRange(field.value.length, field.value.length)
              const base = field.value
              const inserted = document.execCommand('insertText', false, next)
              resolve({ base, inserted, id: added.dataset.tab })
            })
          })
          const timer = setTimeout(() => {
            observer.disconnect()
            reject(Error('New tab did not appear'))
          }, 4000)
          observer.observe(strip, { childList: true, subtree: true })
        })
        return { result }
      },
      { first: a, next },
    )
    let received
    try {
      await editor(a).press('Enter')
      received = await observation.evaluate(({ result }) => result)
    } finally {
      await observation.dispose()
    }
    await expectSaved(next)
    assert.equal(received.base, '')
    assert.equal(received.inserted, true)
    assert.equal((await drafts()).get(received.id), prompt)
    assert.equal(await work.locator('[data-tab]').count(), 4)
    await expectFocus(a)
  })
}
