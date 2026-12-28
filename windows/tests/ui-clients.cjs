'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
// Uses only visible controls and a disposable QA profile created by ui-run.
module.exports = async function clients(page, check, { root, tag }) {
  const section = page.locator('main[data-view="work"]')
  const pane = section.locator('.pane.focused')
  const editor = pane.locator('textarea[aria-label="Message"]')
  const agentMenu = pane.getByLabel('Agent', { exact: true })
  const latest = pane.locator('article.bot').last()
  const dialog = page.locator('dialog[open]').last()
  const work = page.locator('[data-page=work]')
  const newTab = section.locator('[aria-label="New work"]')
  const tabs = section.locator('[data-tab]')
  const model = pane.locator('.j-model')
  const access = pane.locator('.j-toolbar .j-flat[title="访问权限"],.j-toolbar .j-flat[title="Permissions"]')
  const question = pane.locator('.j-question')
  const stop = pane.locator('.j-toolbar .j-send:not([data-qa])')
  const mode = (k) => pane.locator('[data-tour=workModes] [data-nav=' + k + ']')
  const current = () => section.locator('[data-tab].picked').getAttribute('data-tab')
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const fit = async (selector) => {
    // Virtuoso measures the new row before the bottom-follow scroll is
    // applied. Sample after paint and require two unchanged frame intervals.
    // Do not scroll, resize, or wait until the viewport assertion passes.
    const deadline = Date.now() + 2400
    let b
    do {
      b = await selector.evaluate(async (e) => {
        const frame = () => new Promise((resolve) => requestAnimationFrame(resolve))
        const start = performance.now()
        let prior,
          stable = 0
        await frame()
        while (performance.now() - start < 1800) {
          await frame()
          if (!e.isConnected) return null // reacquire a recycled list row
          const r = e.getBoundingClientRect()
          const clip = e.closest('[data-virtuoso-scroller]')?.getBoundingClientRect()
          const sample = {
            width: r.width,
            height: r.height,
            left: r.left,
            top: r.top,
            right: r.right,
            bottom: r.bottom,
            minX: Math.max(0, clip?.left ?? 0),
            minY: Math.max(0, clip?.top ?? 0),
            maxX: Math.min(innerWidth, clip?.right ?? innerWidth),
            maxY: Math.min(innerHeight, clip?.bottom ?? innerHeight),
          }
          const signature = JSON.stringify(sample)
          stable = signature === prior ? stable + 1 : 0
          if (stable >= 2) return sample
          prior = signature
        }
        throw Error('Control geometry did not settle')
      })
    } while (!b && Date.now() < deadline)
    assert.ok(b && b.width > 64 && b.height > 14, 'invisible control')
    const within =
      b.left >= b.minX - 2 && b.top >= b.minY - 2 && b.right <= b.maxX + 2 && b.bottom <= b.maxY + 2
    assert.ok(within, 'outside visible window ' + JSON.stringify(b))
  }
  async function send(text, click = false) {
    await editor.fill(text)
    if (click) await pane.locator('[data-qa="send"]').click()
    else await editor.press('Enter')
  }
  async function idle() {
    await stop.waitFor({ state: 'hidden', timeout: 10000 })
    assert.ok(await agentMenu.isEnabled())
  }
  async function answer(text) {
    await pane.locator('article.bot').filter({ hasText: text }).last().waitFor({ timeout: 10000 })
    await idle()
    assert.ok((await latest.innerText()).includes(text), 'latest answer missing ' + text)
  }
  async function newWork() {
    const old = await current()
    await newTab.click()
    await section.locator('[data-tab].picked:not([data-tab="' + old + '"])').waitFor()
    await pane.locator('.j-empty').waitFor()
  }
  async function scope(label) {
    await pane.locator('[data-tour=scope]').click()
    await dialog.locator('.j-option').filter({ hasText: label }).click()
    await dialog.waitFor({ state: 'hidden' })
  }
  async function level(label) {
    await access.click()
    await dialog.locator('.j-option').filter({ hasText: label }).click()
    await dialog.waitFor({ state: 'hidden' })
  }
  const failures = []
  const recover = async (k) => {
    await shot('failed-' + k).catch(() => {})
    if (await dialog.count()) await page.keyboard.press('Escape')
    await work.click()
    if (await stop.isVisible()) await stop.click().catch(() => {})
  }
  await check('Clients · isolated Work entry', async () => {
    assert.match(await page.locator('.j-profile').innerText(), /QA/)
    await work.click()
    await agentMenu.waitFor()
    await fit(editor)
    assert.ok(await pane.locator('[data-qa=send]').isDisabled())
  })
  const icons = { codex: 'Codex', claude: 'Claude Code', dsh: 'DSH', antigravity: 'Antigravity' }
  const ids = []
  for (const [agent, name] of Object.entries(icons)) {
    const test = (what, fn) => check(name + ' · ' + what, fn)
    const goal = ['codex', 'dsh'].includes(agent)
    try {
      await test('new tab and matching native client', async () => {
        if (ids.length) await newWork()
        ids.push(await current())
        await agentMenu.selectOption(agent)
        await pane.locator('.j-empty .work-clients button[aria-pressed=true]').filter({ hasText: name }).waitFor()
        assert.equal(await agentMenu.inputValue(), agent)
        assert.equal(await pane.locator('button[title=Goal]').count(), 0)
      })
      await test('memory off', async () => {
        await scope(/不使用记忆|^None$/)
        await pane
          .locator('[data-tour=scope]')
          .filter({ hasText: /不使用记忆|No memory/ })
          .waitFor()
      })
      await test('restore Work memory excluding private cards', async () => {
        await scope(/工作记忆|Work memory/)
        await pane
          .locator('[data-tour=scope]')
          .filter({ hasText: /工作|Work memory/ })
          .waitFor()
      })
      await test('model dialog and effort selection', async () => {
        await model.click()
        await dialog.locator('.j-form').waitFor()
        const name = agent === 'dsh' ? 'deepseek-chat' : agent + '-qa'
        await dialog.locator('input').fill(name)
        await dialog.locator('select').selectOption('high')
        await dialog.locator('.primary').click()
        await model.filter({ hasText: name }).waitFor()
      })
      await test('permission menu reflects supported modes', async () => {
        await access.click()
        await dialog.locator('.j-option').first().waitFor()
        assert.equal(await dialog.locator('.j-option').count(), goal ? 3 : 2)
        await page.keyboard.press('Escape')
        await dialog.waitFor({ state: 'hidden' })
      })
      if (goal)
        await test('workspace access', async () => {
          await level(/工作区写入|Workspace write/)
          await access.filter({ hasText: /工作区|Workspace/ }).waitFor()
        })
      await test('read only', async () => {
        await level(/只读|Read only|规划模式|Plan mode/)
        await access.filter({ hasText: /只读|Read only|规划模式|Plan mode/ }).waitFor()
      })
      await test('Shift+Enter inserts a new line', async () => {
        await editor.fill(agent + ' initial')
        await editor.press('Shift+Enter')
        assert.match(await editor.inputValue(), /\n$/)
        assert.equal(await pane.locator('article').count(), 0)
      })
      await test('Enter submits a multilingual message', async () => {
        await send(agent + ' first 你好 🌎')
        await answer('已收到。' + agent + ' first')
      })
      await test('send button and second turn', async () => {
        await send(agent + ' continued', true)
        await answer('已收到。' + agent + ' continued')
      })
      await test('queried user and blocked permission controls', async () => {
        await send('模拟提问 ' + agent)
        await question.waitFor()
        await fit(question)
        assert.ok(await agentMenu.isDisabled())
        assert.ok(await access.isDisabled())
        await shot(agent + '-question')
      })
      await test('switch to another tab while awaiting the user, then reopen', async () => {
        const original = await current()
        if (ids.length === 1) await newWork()
        else await section.locator('[data-tab="' + ids[0] + '"]').click()
        assert.notEqual(await current(), original)
        await section.locator('[data-tab="' + original + '"]').click()
        await question.waitFor()
        assert.equal(await current(), original)
      })
      await test('answer the original question and receive a result', async () => {
        await question.locator('input[type=radio]').first().check()
        await question.locator('button.primary').click()
        await question.waitFor({ state: 'hidden' })
        await answer('选择：继续')
      })
      await test('decline a second request', async () => {
        await send('模拟提问 decline ' + agent)
        await question.waitFor()
        await question.locator('button:not(.primary)').click()
        await answer('选择：跳过')
      })
      await test('read-only rejects action without escalating', async () => {
        await send('模拟审批 restricted ' + agent)
        await answer('已拒绝。')
        assert.equal(await question.count(), 0)
      })
      await test('switch to full access', async () => {
        await level(/完全访问|Full access/)
        await access.filter({ hasText: /完全访问|Full access/ }).waitFor()
      })
      for (const allow of [true, false])
        await test(allow ? 'confirm an action' : 'deny an action', async () => {
          await send('模拟审批 full ' + agent + ' ' + allow)
          await question.waitFor()
          await question.locator(allow ? 'button.primary' : 'button:not(.primary)').click()
          await answer((allow ? '已批准。' : '已拒绝。') + '已收到。模拟审批 full ' + agent)
        })
      await test('tool groups alternate with progress summaries', async () => {
        await send('模拟工具 ' + agent)
        await answer('已收到。模拟工具 ' + agent)
        assert.ok((await latest.locator('.j-steps').count()) >= 2)
        assert.ok((await latest.locator('.j-progress').count()) >= 2)
        const rows = latest.locator('.j-steps')
        await rows.first().locator('summary').click()
        await rows.first().locator('code').first().waitFor()
        await rows.first().locator('summary').click()
        await shot(agent + '-progress')
      })
      await test('subagent report separate from main response', async () => {
        await send('模拟子智能体 ' + agent)
        await answer('已收到。模拟子智能体 ' + agent)
        await latest.locator('.j-progress').filter({ hasText: '子任务已完成' }).waitFor()
      })
      await test('steer in flight', async () => {
        await send('模拟慢速 steer ' + agent)
        await latest.locator('.j-progress').filter({ hasText: '正在等待测试指令' }).waitFor()
        const select = pane.locator('[data-qa=busy-mode]')
        if (await select.count()) await select.selectOption('steer')
        await send('adjust ' + agent)
        await answer('已接收补充：adjust ' + agent)
      })
      await test('stop an active generation', async () => {
        await send('模拟慢速 stop ' + agent)
        await latest.locator('.j-progress').filter({ hasText: '正在等待测试指令' }).waitFor()
        await stop.click()
        await latest
          .locator('.j-error')
          .filter({ hasText: /已停止|Stopped/ })
          .waitFor()
        await idle()
      })
      await test('quota error and re-edit button', async () => {
        await send('模拟错误 ' + agent)
        const failure = latest.locator('.j-error').filter({ hasText: /额度|quota/i })
        await failure.waitFor()
        await idle()
        await failure.locator('button').click()
        assert.equal(await editor.inputValue(), '模拟错误 ' + agent)
      })
      await test('recover after error', async () => {
        await send('recovered ' + agent)
        await answer('已收到。recovered ' + agent)
        assert.equal(await latest.locator('.j-error').count(), 0)
      })
      if (goal) {
        await test('Goal command creates and finishes objective', async () => {
          await send('/goal ' + agent + ' verify goal')
          await pane.locator('.goal').waitFor()
          await answer('已收到。' + agent + ' verify goal')
          await pane
            .locator('.goal')
            .filter({ hasText: /已完成|complete/i })
            .waitFor()
        })
        await test('clear completed Goal', async () => {
          await pane.locator('.goal button').last().click()
          await pane.locator('.goal').waitFor({ state: 'hidden' })
        })
        await test('slash Goal pauses during execution', async () => {
          await send('/goal 模拟慢速 paused ' + agent)
          await pane
            .locator('.goal')
            .filter({ hasText: /进行中|active/i })
            .waitFor()
          await latest.locator('.j-progress').filter({ hasText: '正在等待测试指令' }).waitFor()
          await pane.locator('.goal button').first().click()
          await pane
            .locator('.goal')
            .filter({ hasText: /已暂停|paused/i })
            .waitFor()
          await idle()
        })
        await test('restore paused objective then dismiss draft', async () => {
          await pane.locator('.goal button').first().click()
          assert.equal(await editor.inputValue(), '/goal 模拟慢速 paused ' + agent)
          await editor.press('Escape')
          assert.equal(await pane.locator('.goal button').last().getAttribute('title'), '清除目标')
          await pane.locator('.goal button').last().click()
          await editor.fill('')
          await pane.locator('.goal').waitFor({ state: 'hidden' })
        })
      }
      await test('Desktop opens only the client handoff UI in QA', async () => {
        await mode('desktop').click()
        await pane
          .locator('h2')
          .filter({ hasText: name + ' Desktop' })
          .waitFor()
        await pane.locator('.j-center button.primary:visible').click()
        await mode('chat').click()
        await editor.waitFor()
      })
      await test('long output and mouse wheel', async () => {
        await send('长回复 ' + agent)
        await latest
          .getByText(/已收到。长回复/)
          .last()
          .waitFor({ timeout: 12000 })
        await idle()
        const view = pane.locator('.j-log [data-virtuoso-scroller]').first()
        const b = await view.boundingBox()
        assert.ok(b)
        const pos = await view.evaluate((e) => e.scrollTop)
        assert.ok(pos > 0, 'long output did not scroll down')
        await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2)
        await page.mouse.wheel(0, -680)
        await page.waitForFunction((previous) => {
          const el = document.querySelector('.pane.focused .j-log [data-virtuoso-scroller]')
          return el && el.scrollTop < previous - 20
        }, pos)
        await pane.locator('.j-down').click()
        await pane.locator('.j-down').waitFor({ state: 'hidden' })
        await fit(editor)
        await shot(agent + '-long')
      })
      await test('real terminal attached to QA responder', async () => {
        await mode('cli').click()
        const term = pane.locator('.j-term')
        await term.locator('.xterm-screen').waitFor()
        await term
          .locator('.xterm-rows')
          .filter({ hasText: 'Jarvis test terminal' })
          .waitFor({ timeout: 10000 })
        await term.locator('.xterm-screen').click()
        await page.keyboard.type('pwd')
        await page.keyboard.press('Enter')
        await term.locator('.xterm-rows').filter({ hasText: 'Workspace' }).waitFor()
        await shot(agent + '-terminal')
      })
      await test('terminal exit, reconnect and return to chat', async () => {
        await page.keyboard.type('exit')
        await page.keyboard.press('Enter')
        const term = pane.locator('.j-term')
        await term
          .locator('small')
          .filter({ hasText: /终端已结束|Exited/ })
          .waitFor({ timeout: 8000 })
        await term.locator('button').first().click()
        await term
          .locator('small')
          .filter({ hasText: /终端命令|Commands run/ })
          .waitFor()
        await term
          .locator('.xterm-rows')
          .filter({ hasText: 'Jarvis test terminal' })
          .waitFor({ timeout: 8000 })
        await mode('chat').click()
        await fit(editor)
      })
    } catch (e) {
      failures.push(agent + ' ' + String(e.message).slice(0, 150))
      await recover(agent)
    }
  }
  if (ids.length === 4) {
    try {
      await check('Four clients · team creation', async () => {
        await pane.locator('[data-tour=team]').click()
        await dialog.locator('form input').first().fill('QA team')
        await dialog.locator('form input').first().press('Enter')
        await dialog
          .locator('h3')
          .filter({ hasText: /公告板|Bulletin board/ })
          .waitFor()
      })
      await check('Four clients · join another agent and post an update', async () => {
        const join = dialog.getByRole('button', { name: /^加入$|^Join$/ }).first()
        await join.click()
        const box = dialog.locator('input[placeholder^="同步进展"],input[placeholder^="Post an update"]')
        await box.fill('Milestone 1')
        await box.press('Enter')
        await dialog.locator('.j-post').filter({ hasText: 'Milestone 1' }).waitFor()
        await shot('board')
        await page.keyboard.press('Escape')
      })
      await check('Four clients · persisted bulletin', async () => {
        await pane.locator('[data-tour=board]').click()
        await dialog.locator('.j-post').filter({ hasText: 'Milestone 1' }).waitFor()
        await page.keyboard.press('Escape')
        assert.ok((await tabs.count()) >= 4)
      })
    } catch (e) {
      failures.push(String(e.message).slice(0, 150))
      await recover('team')
    }
  }
  assert.deepEqual(failures, [])
}
