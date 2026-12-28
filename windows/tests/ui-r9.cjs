'use strict'
// Real packaged renderer, temporary QA root. Interactive commands use the
// application bridge and the normal terminal. No user account or external I/O.
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')
module.exports = async (page, check, { root, profile, tag, app }) => {
  const rpc = (method, p = {}) =>
    page.evaluate(
      async ([k, v]) => {
        const r = await window.jarvis.call(k, v)
        if (r.error) throw Error(r.error)
        return r.data
      },
      [method, p],
    )
  const boot = await rpc('bootstrap')
  assert.ok(boot.sandbox && path.resolve(boot.root) === path.resolve(profile))
  const cwd = path.join(profile, 'Workspace')
  fs.mkdirSync(path.join(cwd, '.codex', 'skills', 'check-r9'), { recursive: true })
  fs.writeFileSync(path.join(cwd, '.codex', 'skills', 'check-r9', 'SKILL.md'), 'QA')
  fs.mkdirSync(path.join(cwd, 'documents'), { recursive: true })
  fs.writeFileSync(path.join(cwd, 'documents', '测试.pdf'), 'test')
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const home = page.locator('main[data-view=chat]')
  const work = page.locator('main[data-view=work]')
  const pane = work.locator('.pane.focused')
  const modal = page.locator('dialog[open]').last()
  const close = async () => {
    await page.keyboard.press('Escape')
    await page.locator('dialog[open]').waitFor({ state: 'hidden' })
  }
  const turn = async (field, text) => {
    await field.fill(text)
    await field.press('Enter')
  }
  await check('Build code and isolated profile', async () => {
    assert.match(boot.build, /R9/)
    assert.equal(boot.profile.enabled, false)
    assert.equal((await rpc('permissions.status')).microphone, 'unknown')
  })
  await check('Home · shared board is a separate action and has balanced insets', async () => {
    const field = home.locator('[aria-label="Ask Jarvis"]')
    await turn(field, '/board')
    await modal.locator('[data-qa=shared-board]').waitFor()
    const b = await modal.locator('.j-board-intro').boundingBox()
    const r = await modal.boundingBox()
    assert(Math.abs(b.x + b.width / 2 - (r.x + r.width / 2)) < 8)
    assert(r.height - b.height < 175)
    await shot('empty')
    await modal.locator('form input').fill('R9 group')
    await modal.locator('form input').press('Enter')
    await modal.locator('[data-qa=board-post]').waitFor()
    await turn(modal.locator('[data-qa=board-post]'), 'First shared post')
    await modal.locator('.j-post').waitFor()
    await close()
  })
  await check('Home · team and shared board buttons survive creating a conversation', async () => {
    await page.locator('[data-qa=new]').click()
    await home.locator('[data-qa=chat-team]').waitFor()
    await home.locator('[data-qa=chat-board]').click()
    await modal.locator('.j-post').filter({ hasText: 'First shared post' }).waitFor()
    await close()
  })
  const activeHome = (await rpc('chat.list')).items.find((x) => !x.work)
  const card = await rpc('life.memory.save', {
    title: 'R9 card',
    body: 'Only for the selected turn',
    category: 'knowledge',
    isPrivate: true,
  })
  const showPicker = async () => {
    await home.locator('[data-tour=scope]').click()
    await modal.locator('[data-qa=card-choices]').click()
    await modal.getByText('R9 card', { exact: true }).click()
    await modal.locator('.j-choose .primary').click()
    await home.locator('[data-qa=chosen-memories]').waitFor()
  }
  await check('Home · current-scope picker and unsent card removal', async () => {
    await showPicker()
    await home.locator('[data-qa=chosen-memories] button').click()
    assert.equal(await home.locator('[data-qa=chosen-memories]').count(), 0)
    assert.equal((await rpc('chat.history', { id: activeHome.id })).length, 0)
  })
  await check('Home · block stale references, preserve draft, explicit resubmission', async () => {
    await showPicker()
    const input = home.getByLabel('Message', { exact: true })
    await rpc('life.memory.save', {
      id: card.id,
      version: card.version,
      title: 'R9 card',
      body: 'Revised excerpt',
    })
    await turn(input, 'Check selection')
    // Informational toasts deliberately do not take input from the composer.
    const warning=page.locator('.j-notice').filter({hasText:'草稿已保留'})
    await warning.waitFor()
    assert.equal(await warning.evaluate(el=>getComputedStyle(el).pointerEvents),'none')
    await page.locator('.j-notice').waitFor({state:'hidden',timeout:8000})
    assert.equal(await input.inputValue(), 'Check selection')
    assert.equal((await rpc('chat.history', { id: activeHome.id })).length, 0)
    await home.locator('[data-qa=chosen-memories] button').click()
    await showPicker()
    await input.press('Enter')
    await home.locator('article.bot').waitFor()
    const first = (await rpc('chat.history', { id: activeHome.id }))[0]
    assert.equal(first.memoryCount, 1)
    assert.equal(first.content, 'Check selection')
    assert(!JSON.stringify(first).includes('Revised excerpt'))
  })
  await page.locator('[data-page=work]').click()
  const field = pane.getByLabel('Message', { exact: true })
  await field.waitFor()
  const id = await pane.getAttribute('data-work-id')
  const state = async () => (await rpc('chat.list')).items.find((v) => v.id === id)
  await check('Work · no separate Goal button, active client, one memory label', async () => {
    assert.equal(await pane.locator('[title=Goal]').count(), 0)
    assert.equal(await pane.locator('.work-clients button').count(), 4)
    assert.equal((await pane.locator('[data-tour=scope]').innerText()).split('记忆').length, 2)
  })
  await check('Work · slash and skills include the terminal-only catalog', async () => {
    await field.fill('/')
    const list = pane.locator('.j-cmd')
    await list.getByText('/check-r9', { exact: false }).waitFor()
    assert((await list.locator('[role=option]').count()) >= 60)
    for (const k of [
      'usage',
      'mcp',
      'speed',
      'skills',
      'diff',
      'raw',
      'terminal',
      'orca',
      'goal',
      'board',
      'hooks',
      'keymap',
      'rc',
      'config',
      'title',
      'worktree',
    ])
      assert.ok((await list.innerText()).includes('/' + k))
    await shot('commands')
    await field.press('Escape')
  })
  for (const [v, k] of [
    ['／usage', 'usage'],
    ['/mcps', 'mcp'],
    ['/tools', 'tools'],
    ['/raw', 'raw'],
    ['/skills', 'skills'],
    ['/diff', 'diff'],
    ['/fast', 'speed'],
  ]) {
    await check('Command panel ' + v + ' reached without sending to AI', async () => {
      await turn(field, v)
      await modal.locator('[data-qa=cmd-' + k + ']').waitFor()
      if (k === 'skills') await modal.getByText('/check-r9').waitFor()
      if (k === 'mcp') await modal.locator('summary').first().waitFor()
      if (k === 'speed') {
        await modal.locator('.j-option').last().click()
        await page.locator('dialog[open]').waitFor({ state: 'hidden' })
        assert.equal((await state()).tier, 'fast')
        await turn(field, '/speed')
        await modal.locator('.j-option').first().click()
        await page.locator('dialog[open]').waitFor({ state: 'hidden' })
        assert.equal((await state()).tier, '')
      } else await close()
      assert.equal((await rpc('chat.history', { id })).length, 0)
    })
  }
  await check('Mention · nested directory, Chinese filename, remove without sending', async () => {
    await turn(field, '/mention')
    await modal.getByText('documents', { exact: true }).click()
    await modal.getByText('测试.pdf', { exact: true }).waitFor()
    await shot('picker')
    await modal.getByText('测试.pdf', { exact: true }).click()
    const file = pane.locator('.j-files button').filter({ hasText: '测试.pdf' })
    await file.waitFor()
    await file.click()
    await file.waitFor({ state: 'hidden' })
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
  await check('Work · selecting a client command switches to PTY without executing it', async () => {
    await turn(field, '/config')
    await pane.locator('[data-qa=terminal-stage] code').filter({ hasText: '/config' }).waitFor()
    await shot('terminal-stage')
    await pane.locator('[data-qa=terminal-stage] button').last().click()
    await pane.locator('[data-nav=chat]').click()
    await field.waitFor()
    assert.equal((await rpc('chat.history', { id })).length, 0)
  })
  await check('Work · footer and board visible at 900 px', async () => {
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(900, 620))
    const board = pane.locator('[data-tour=board]')
    await board.click()
    await modal.locator('.j-post').filter({ hasText: 'First shared post' }).waitFor()
    await shot('board')
    await close()
    await shot('narrow')
  })
  await check('Work · reserve goal subcommands so pause cannot start a new goal', async () => {
    await turn(field, '/goal pause')
    await page.locator('.j-notice').waitFor()
    assert.equal((await rpc('chat.history', { id })).length, 0)
    await field.fill('')
  })
  await check('Work · active goal state and /goal clear on completed objective', async () => {
    await turn(field, '/goal first R9 objective')
    await pane.locator('.goal').filter({ hasText: '已完成' }).waitFor({ timeout: 12000 })
    await turn(field, '/goal clear')
    await pane.locator('.goal').waitFor({ state: 'hidden' })
    assert.equal((await state()).goal, null)
  })
  await check('Work · left keyboard navigation in the tabs', async () => {
    await work.locator('[aria-label="New work"]').click()
    await work.locator('[data-tab]').nth(1).waitFor()
    await work.locator('[data-tab]').nth(1).press('ArrowLeft')
    await work.locator('[data-tab="' + id + '"][aria-selected=true]').waitFor()
  })
}
