'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

// Run only against a fresh isolated profile, with no real connector accounts.
module.exports = async (page, check, { root, profile, tag, app }) => {
  const rpc = async (method, p = {}) => {
    const result = await page.evaluate(([m, v]) => window.jarvis.call(m, v), [method, p])
    assert(!result.error, result.error)
    return result.data
  }
  const home = page.locator('main[data-view=chat] .j-home')
  const field = home.getByLabel('Ask Jarvis', { exact: true })
  const orbit = home.locator('.aurora-orbit')
  const icons = orbit.locator('.j-orbit')
  const settle = () =>
    page.evaluate(
      () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))),
    )
  const shot = (k) => page.screenshot({ path: path.join(root, 'screens', tag + '-aurora-' + k + '.png') })
  const sample = '测试草稿 · 保留换行\n第二行  '
  const paste = (text) =>
    page.evaluate((text) => {
      const data = new DataTransfer()
      data.setData('text/plain', text)
      const e = new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: data })
      document.activeElement.dispatchEvent(e)
      return e.defaultPrevented
    }, text)
  const position = () => icons.evaluateAll((nodes) => nodes.map((el) => el.style.transform))
  const idle = () =>
    page.waitForFunction(() => document.querySelector('.j-home .aurora-orbit')?.hidden === false)
  const sources = []
  const add = async (source) => {
    const { id } = await rpc('connectors.connect', { source, label: 'QA isolated', interval: 0 })
    assert.ok(id)
    sources.push(id)
    return id
  }
  const remove = async (id) => {
    await rpc('connectors.disconnect', { id })
    sources.splice(sources.indexOf(id), 1)
  }
  const count = async (n) =>
    page.waitForFunction((n) => document.querySelectorAll('.j-home .j-orbit').length === n, n)
  const clear = async () => {
    for (const id of [...sources]) await remove(id)
  }
  const source = (id) => orbit.locator('[data-source="' + id + '"]')
  const inspectDraws = () =>
    home.locator('canvas').evaluate((c) => {
      const mode = c.dataset.engine === 'webgl' ? 'webgl2' : '2d'
      const ctx = c.getContext(mode)
      const method = mode === '2d' ? (c.dataset.paint==='worker'?'drawImage':'fillRect') : 'drawArrays'
      const draw = ctx[method]
      window.frames = 0
      ctx[method] = function (...args) {
        window.frames++
        return draw.apply(this, args)
      }
      window.restoreFrames = () => {
        ctx[method] = draw
      }
    })
  const anchor = () =>
    page.evaluate(() => {
      const el = document.querySelector('[data-qa=home-book]')
      if (!el) return null
      const b = el.getBoundingClientRect()
      return { x: b.x + b.width / 2, y: b.y + b.height / 2 }
    })
  try {
    await check('首页光环 · 隔离应用未接入来源时保持空轨迹', async () => {
      const boot = await rpc('bootstrap')
      assert.equal(boot.sandbox, true)
      assert.equal(path.resolve(boot.root).toLowerCase(), path.resolve(profile).toLowerCase())
      assert.equal((await rpc('chat.list')).items.length, 0)
      await field.waitFor()
      const state = await rpc('connectors.orbit')
      assert.deepEqual(state.items, [])
      assert.equal(await icons.count(), 0)
      await page.emulateMedia({ reducedMotion: 'reduce' })
      await settle()
      assert.match(await home.locator('canvas').getAttribute('data-engine'), /^(canvas|webgl|software-gl)$/)
      const { width, height } = await home.locator('form').boundingBox()
      assert.ok(width <= 329 && height >= 53 && height <= 56)
      assert.equal(await home.locator('.aurora-actions').count(), 0)
      assert.match(await home.locator('kbd').innerText(), /Ctrl L/)
      await shot('dark')
    })
    await check('首页快捷键 · 未聚焦时按 / 打开命令，粘贴追加文字且不抢占搜索框', async () => {
      await page.keyboard.press('/')
      await home.locator('[role=listbox]').waitFor()
      assert.equal(await field.inputValue(), '/')
      await field.fill('已有')
      await field.press('Escape')
      await idle()
      assert.equal(await paste(sample), true)
      await home.locator('textarea:focus').waitFor()
      assert.equal(await field.inputValue(), '已有' + sample)
      await field.fill('')
      await field.press('Escape')
      await page.keyboard.press('Control+k')
      await page.locator('dialog[open] .j-query:focus').waitFor()
      await page.keyboard.press('/')
      assert.equal(await page.locator('dialog[open] .j-query').inputValue(), '/')
      assert.equal(await paste(sample), false)
      await page.keyboard.press('Escape')
      await page.locator('dialog[open]').waitFor({ state: 'hidden' })
      assert.equal(await field.inputValue(), '')
      assert.equal(await home.getAttribute('data-editing'), 'false')
    })
    await check('首页光环 · 浅色、减弱动态效果和键盘均能进入编辑态', async () => {
      const before = await position()
      await rpc('preferences', { theme: 'light' })
      await page.waitForFunction(() => document.documentElement.classList.contains('light'))
      await settle()
      assert.deepEqual(await position(), before)
      await shot('light')
      await page.keyboard.press('Control+l')
      await home.locator('textarea:focus').waitFor()
      await page.waitForFunction(() => document.querySelector('.j-home .aurora-orbit')?.hidden)
      assert.ok(await orbit.evaluate((el) => el.inert))
      await field.fill(sample)
      assert.equal(await home.locator('.aurora-actions button').count(), 3)
      await shot('editor')
      await field.press('Escape')
      await idle()
      assert.equal(await field.inputValue(), sample)
      assert.equal(await home.getAttribute('data-editing'), 'false')
      assert.equal((await rpc('chat.list')).items.length, 0)
    })
    await check('首页光环 · 减弱动态时不持续画帧，空轨迹恢复后光带真实流动', async () => {
      await inspectDraws()
      await page.waitForTimeout(280)
      const n = await page.evaluate(() => window.frames)
      await page.waitForTimeout(300)
      assert.equal(await page.evaluate(() => window.frames), n)
      await page.emulateMedia({ reducedMotion: 'no-preference' })
      await page.mouse.move(12, 12)
      await page.waitForTimeout(1450)
      const start = await page.evaluate(() => window.frames)
      await page.waitForFunction((initial) => window.frames >= initial + 6, start, { timeout: 4500 })
      await page.evaluate(() => window.restoreFrames())
    })
    await check('首页光环 · 接入与独立多账号按来源汇总，停用和移除立即生效', async () => {
      const a = await add('feishu')
      await count(1)
      assert.equal(await source('feishu').getAttribute('data-muted'), 'false')
      const b = await add('feishu')
      assert.equal((await rpc('connectors.orbit')).items.length, 1)
      await rpc('connectors.update', { id: a, enabled: false })
      await rpc('connectors.update', { id: b, enabled: false })
      await orbit.locator('[data-source=feishu][data-muted=true]').waitFor()
      await rpc('connectors.update', { id: a, enabled: true })
      await orbit.locator('[data-source=feishu][data-muted=false]').waitFor()
      await remove(a)
      await orbit.locator('[data-source=feishu][data-muted=true]').waitFor()
      await remove(b)
      await count(0)
    })
    await check('首页光环 · 重载从已接入来源恢复，不读取账号资料', async () => {
      for (const key of ['codex', 'claude', 'antigravity', 'github']) await add(key)
      await count(4)
      await page.reload()
      await field.waitFor()
      await count(4)
      const meta = await rpc('connectors.orbit')
      for (const row of meta.items) assert.deepEqual(Object.keys(row).sort(), ['enabled', 'source'])
      assert.deepEqual(
        (await icons.evaluateAll((nodes) => nodes.map((el) => el.dataset.source))).sort(),
        meta.items.map((x) => x.source).sort(),
      )
      assert.ok(!(await orbit.innerText()).includes('QA isolated'))
      await shot('connected')
    })
    await check('首页光环 · 轨迹运动、键盘悬停、离开后暂停', async () => {
      await rpc('preferences', { theme: 'dark' })
      await page.mouse.move(12, 12)
      await page.emulateMedia({ reducedMotion: 'no-preference' })
      {
        const before = await position()
        if (await page.evaluate(() => document.hasFocus())) {
          await page.waitForFunction(
            (old) =>
              Array.from(document.querySelectorAll('.j-orbit')).some(
                (node, i) => node.style.transform !== old[i],
              ),
            before,
          )
        }
        await icons.first().focus()
        await settle()
        const fixed = await position()
        await settle()
        assert.deepEqual(await position(), fixed)
        await icons.first().blur()
      }
      await inspectDraws()
      await page.locator('[data-page=work]').click()
      await page.locator('main[data-view=work] textarea[aria-label=Message]').waitFor()
      await settle()
      const parked = page.locator('main[data-landing] .j-orbit')
      await page.waitForFunction(() =>
        Array.from(document.querySelectorAll('main[data-landing] .j-orbit')).every((el) =>
          el.getAnimations().every((a) => a.playState === 'paused'),
        ),
      )
      const still = await parked.evaluateAll((nodes) => nodes.map((el) => el.style.transform))
      await settle()
      assert.deepEqual(await parked.evaluateAll((nodes) => nodes.map((el) => el.style.transform)), still)
      const frozen = await page.evaluate(() => window.frames)
      const parkedField = page.locator('main[data-landing] .j-hello textarea')
      const prior = await parkedField.inputValue()
      await page.evaluate(() => document.activeElement.blur())
      await page.keyboard.press('/')
      assert.equal(await paste(sample), false)
      assert.equal(await parkedField.inputValue(), prior)
      await add('orca')
      await page.waitForTimeout(340)
      assert.equal(await page.evaluate(() => window.frames), frozen)
      await page.evaluate(() => window.restoreFrames())
      await page.locator('[data-page=chat]').click()
      await field.waitFor()
      await count(5)
      await source('orca').waitFor()
    })
    await check('首页光环 · 点击后图标沿弧线进入真实书本位置，收起后恢复', async () => {
      await field.click()
      await page.waitForFunction(() => document.querySelector('.j-orbit')?.style.transform.includes('scale('))
      const travel = await page.evaluate(
        () =>
          new Promise((resolve) => {
            const start = performance.now(),
              result = []
            const next = () => {
              const group = document.querySelector('.aurora-orbit')
              if (!group || group.hidden || performance.now() - start > 3400) return resolve(result)
              const rect = document.querySelector('[data-qa=home-book]')?.getBoundingClientRect()
              if (rect) {
                const distances = [...group.querySelectorAll('.j-orbit')].map((el) => {
                  const b = el.getBoundingClientRect()
                  return Math.hypot(
                    b.x + b.width / 2 - rect.x - rect.width / 2,
                    b.y + b.height / 2 - rect.y - rect.height / 2,
                  )
                })
                result.push(Math.max(...distances))
              }
              requestAnimationFrame(next)
            }
            next()
          }),
      )
      assert.ok(
        travel.length >= 3 && travel[0] > 120 && Math.min(...travel) < 50,
        'expected a visible flight toward the book',
      )
      assert.ok(await anchor())
      await field.fill(sample)
      await home.locator('[data-qa=home-collapse]').click()
      await idle()
      await page.waitForFunction(() =>
        Array.from(document.querySelectorAll('.j-orbit')).every(
          (el) => el.getBoundingClientRect().width > 10,
        ),
      )
      assert.equal(await field.inputValue(), sample)
      assert.equal(await home.locator('[data-qa=home-board],[data-qa=home-team]').count(), 0)
    })
    await check('首页光环 · 展开后进入团队和公告板并保留草稿', async () => {
      await field.focus()
      await home.locator('[data-qa=home-team]').click()
      await page.locator('dialog[open]').last().waitFor()
      await page.keyboard.press('Escape')
      await page.locator('dialog[open]').waitFor({ state: 'hidden' })
      await home.locator('[data-qa=home-board]').click()
      await page.locator('[data-qa=shared-board]').waitFor()
      await page.keyboard.press('Escape')
      await page.locator('[data-qa=shared-board]').waitFor({ state: 'hidden' })
      assert.equal(await field.inputValue(), sample)
    })
    await check('首页光环 · 草稿交给 Work，未自动执行', async () => {
      await field.focus()
      await page.waitForFunction(() => document.querySelector('.j-home .aurora-orbit')?.hidden)
      await home.locator('[data-qa=home-work]').click()
      const work = page.locator('main[data-view=work]')
      const box = work.locator('.pane.focused textarea[aria-label=Message]')
      await box.waitFor()
      assert.equal(await box.inputValue(), sample)
      const id = await work.locator('.pane.focused').getAttribute('data-work-id')
      assert.equal((await rpc('chat.history', { id })).length, 0)
      await page.locator('[data-page=chat]').click()
      await field.waitFor()
      assert.equal(await field.inputValue(), '')
    })
    await check('首页命令 · 斜杠键盘选中、输入法、重复按键与焦点收起', async () => {
      await field.fill('/')
      await page.locator('.j-hello [role=listbox]').waitFor()
      const active = () =>
        field.evaluate((el) => {
          const box = document.getElementById(el.getAttribute('aria-controls'))
          const option = document.getElementById(el.getAttribute('aria-activedescendant'))
          return box?.contains(option) && option.getAttribute('aria-selected') === 'true' ? option.id : ''
        })
      const initial = await active()
      assert.ok(initial)
      await field.press('ArrowDown')
      assert.notEqual(await active(), initial)
      await field.evaluate((el) =>
        el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true })),
      )
      assert.equal(await field.getAttribute('aria-controls'), null)
      await field.evaluate((el) => {
        el.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'Enter', isComposing: true }))
        el.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true }))
        el.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, key: 'Enter', repeat: true }))
      })
      assert.equal(await field.inputValue(), '/')
      await field.press('Escape')
      assert.equal(await field.getAttribute('aria-activedescendant'), null)
      assert.equal(await home.getAttribute('data-editing'), 'true')
      await field.press('Escape')
      assert.equal(await home.getAttribute('data-editing'), 'false')
      await field.focus()
    })
    await check('首页命令 · /board 打开公告板，/goal 空参数不发，输入目标后实际进入目标模式', async () => {
      await field.fill('/board')
      await field.press('Enter')
      await page.locator('[data-qa=shared-board]').waitFor()
      await page.keyboard.press('Escape')
      await page.locator('[data-qa=shared-board]').waitFor({ state: 'hidden' })
      const before = (await rpc('chat.list')).items.length
      await field.fill('/goal ')
      await field.press('Enter')
      assert.equal(await field.inputValue(), '/goal ')
      assert.equal((await rpc('chat.list')).items.length, before)
      const objective = 'QA verify an existing project'
      await field.fill('/goal ' + objective)
      await field.press('Enter')
      await page
        .locator('main[data-view=chat] .goal')
        .filter({ hasText: objective })
        .waitFor({ timeout: 14000 })
      const c = (await rpc('chat.list')).items.find((c) => !c.work)
      assert.equal(c.goal.objective, objective)
      assert.equal(
        (await rpc('chat.history', { id: c.id })).find((m) => m.role === 'user').content,
        objective,
      )
    })
    for (const key of [
      'help',
      'permissions',
      'model',
      'usage',
      'tools',
      'speed',
      'mcp',
      'skills',
      'context',
      'effort',
    ]) {
      await check('首页命令 · /' + key + ' 直接进入面板，未发起对话轮次', async () => {
        await page.locator('button.rail-home').click()
        await field.waitFor()
        const previous = new Set((await rpc('chat.list')).items.map((c) => c.id))
        await field.fill('/' + key)
        await field.press('Enter')
        await page.locator('dialog[open]').last().waitFor({ timeout: 10000 })
        if (key === 'context')
          await page.getByRole('dialog', { name: /会话信息|Conversation details/ }).waitFor()
        if (key === 'effort')
          await page.getByRole('dialog', { name: /模型与推理等级|Model and reasoning/ }).waitFor()
        if (['usage', 'tools', 'speed', 'mcp', 'skills'].includes(key))
          await page.locator('[data-qa="cmd-' + key + '"]').waitFor()
        const created = (await rpc('chat.list')).items.filter((c) => !previous.has(c.id))
        assert.equal(created.length, 1)
        assert.equal((await rpc('chat.history', { id: created[0].id })).length, 0)
        assert.equal(created[0].draft || '', '')
        await page.keyboard.press('Escape')
        await page.locator('dialog[open]').waitFor({ state: 'hidden' })
      })
    }
    for (const [key, name] of [
      ['memory', /记忆范围|Memory access/],
      ['permissions', /访问权限|Permissions/],
      ['model', /模型与推理等级|Model and reasoning/],
    ]) {
      await check('首页编辑器 · ' + key + ' 带入草稿，未发起对话轮次', async () => {
        await page.locator('button.rail-home').click()
        await field.fill(sample)
        const previous = new Set((await rpc('chat.list')).items.map((c) => c.id))
        await home.locator('[data-qa=home-' + key + ']').click()
        await page.getByRole('dialog', { name }).waitFor()
        await page.keyboard.press('Escape')
        await page.locator('dialog[open]').waitFor({ state: 'hidden' })
        const created = (await rpc('chat.list')).items.filter((c) => !previous.has(c.id))
        assert.equal(created.length, 1)
        assert.equal(created[0].draft, sample)
        assert.equal(
          await page.locator('main[data-view=chat] textarea[aria-label=Message]').inputValue(),
          sample,
        )
        assert.equal((await rpc('chat.history', { id: created[0].id })).length, 0)
      })
    }
    const file = path.join(profile, '队列附件.txt')
    fs.writeFileSync(file, 'QA landing attachment', { flag: 'wx' })
    const attached = page.locator('main[data-view=chat] .j-files').filter({ hasText: path.basename(file) })
    await check('首页编辑器 · 收起态拖入真实测试文件，附到本机新草稿', async () => {
      await page.locator('button.rail-home').click()
      await field.fill(sample)
      await field.press('Escape')
      await idle()
      const previous = new Set((await rpc('chat.list')).items.map((c) => c.id))
      const client = await page.context().newCDPSession(page)
      try {
        const b = await home.boundingBox()
        const target = { x: b.x + 35, y: b.y + 95, data: { items: [], files: [file], dragOperationsMask: 1 } }
        for (const type of ['dragEnter', 'dragOver'])
          await client.send('Input.dispatchDragEvent', { type, ...target })
        await home.locator('.aurora-drop').waitFor()
        await client.send('Input.dispatchDragEvent', { type: 'drop', ...target })
      } finally {
        await client.detach()
      }
      await attached.waitFor()
      const created = (await rpc('chat.list')).items.filter((c) => !previous.has(c.id))
      assert.equal(created.length, 1)
      const c = created[0]
      assert.ok(!c.work && !c.mobile && !c.host)
      assert.equal(c.draft, sample)
      assert.deepEqual(c.draftAttachments, [file])
      assert.equal((await rpc('chat.history', { id: c.id })).length, 0)
    })
    await check('首页编辑器 · /attach 和附件入口调用选择器，保留未发送草稿', async () => {
      await app.evaluate(({ dialog }, file) => {
        globalThis.jarvisQAOriginalOpen = dialog.showOpenDialog
        dialog.showOpenDialog = async () => ({ filePaths: [file], canceled: false })
      }, file)
      try {
        for (const fromButton of [false, true]) {
          await page.locator('button.rail-home').click()
          await field.fill(fromButton ? sample : '/attach')
          if (fromButton) await home.locator('[data-qa=home-attach]').click()
          else await field.press('Enter')
          await attached.waitFor()
          assert.equal(
            await page.locator('main[data-view=chat] textarea[aria-label=Message]').inputValue(),
            fromButton ? sample : '',
          )
        }
      } finally {
        await app.evaluate(({ dialog }) => {
          dialog.showOpenDialog = globalThis.jarvisQAOriginalOpen
          delete globalThis.jarvisQAOriginalOpen
        })
      }
    })
  } finally {
    await clear()
  }
}
