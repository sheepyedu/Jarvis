'use strict'
// Inject only synthetic turn updates in an empty disposable QA profile.
// No application hooks, real messages, external clients or network access.
const assert = require('node:assert/strict')
const path = require('node:path')
const { randomUUID } = require('node:crypto')
const { DatabaseSync } = require('node:sqlite')
module.exports = async (page, check, { profile, app }) => {
  const call = async (m, p = {}) => {
    const result = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
    assert.ok(!result.error, result.error)
    return result.data
  }
  const boot = await call('bootstrap')
  assert.equal(boot.sandbox, true)
  assert.equal(path.resolve(profile).toLowerCase(), path.resolve(boot.root).toLowerCase())
  assert.equal((await call('chat.list')).items.length, 0)
  const a = await call('chat.create', { title: 'QA Live A', work: true })
  const b = await call('chat.create', { title: 'QA Live B', work: true })
  const db = new DatabaseSync(path.join(profile, 'Jarvis.db'))
  const work = page.locator('main[data-route=work]')
  const panel = (id) => work.locator('[data-transcript-id="' + id + '"]')
  const field = (id) => panel(id).locator('textarea[aria-label=Message]')
  const title = (id) => page.locator('.j-history[data-chat="' + id + '"]')
  const choose = (id) => work.locator('[data-tab="' + id + '"]').click()
  const nav = (k) => page.locator('[data-page="' + k + '"]').click()
  const tick = () =>
    page.evaluate(
      () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)))),
    )
  const turn = (chatId) => ({
    id: randomUUID(),
    chatId,
    role: 'assistant',
    at: Date.now(),
    agent: 'codex',
    content: 'QA initial',
    running: true,
  })
  const push = (m) =>
    app.evaluate(
      ({ BrowserWindow }, msg) => BrowserWindow.getAllWindows()[0].webContents.send('ui:turn', msg),
      m,
    )
  const statement = db.prepare(
    'INSERT INTO messages(id,chat,role,content,body) VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body,content=excluded.content',
  )
  const save = ({ id, chatId, role, content, ...body }) =>
    statement.run(id, chatId, role, content, JSON.stringify(body))
  const live = turn(a.id)
  try {
    db.exec('PRAGMA busy_timeout=3000; PRAGMA foreign_keys=ON')
    await check('隐藏聊天 · 临时 Work 建立模拟回复和独立草稿', async () => {
      save(live)
      await title(b.id).click()
      await field(b.id).fill('QA pending draft')
      await title(a.id).click()
      await panel(a.id).locator('article').filter({ hasText: 'QA initial' }).waitFor()
      await field(a.id).fill('QA independent')
    })
    await check('隐藏聊天 · 后台流式更新不改正文，返回时拿到完整回复', async () => {
      await nav('chat')
      await tick()
      for (let i = 0; i < 12; i++) {
        live.content += ' **hidden-' + i + '**'
        await push(live)
        await tick()
      }
      live.running = false
      save(live)
      await push(live)
      await tick()
      assert.equal((await panel(a.id).textContent()).includes('hidden-'), false)
      await nav('work')
      await panel(a.id).locator('article.bot').filter({ hasText: 'hidden-11' }).waitFor()
      assert.equal(await field(a.id).inputValue(), 'QA independent')
      assert.equal(await panel(a.id).locator('article.bot').count(), 1)
    })
    await check('隐藏聊天 · 跨页返回时补齐超过 80 条的未加载内容', async () => {
      await nav('chat')
      let last
      db.exec('BEGIN IMMEDIATE')
      for (let i = 1; i <= 345; i++) {
        last = { ...turn(a.id), running: false, content: i === 9 ? 'QA middle coverage' : 'QA batch ' + i }
        save(last)
      }
      db.exec('COMMIT')
      await push(last)
      await tick()
      await nav('work')
      const pane = panel(a.id)
      await pane.locator('article').filter({ hasText: 'QA batch 345' }).waitFor()
      await page.keyboard.press('Control+f')
      await pane.locator('.j-find input').fill('QA middle coverage')
      await pane
        .locator('article[data-match=true]')
        .filter({ hasText: 'QA middle coverage' })
        .waitFor({ timeout: 9000 })
      await page.keyboard.press('Escape')
      assert.equal(await field(a.id).inputValue(), 'QA independent')
    })
    await check('隐藏聊天 · 未聚焦但可见的分屏仍然实时更新', async () => {
      await work.locator('[data-qa=arrange-work]').click()
      const picker = page.locator('[data-qa=pane-picker]')
      await picker.locator('[data-add-pane="' + b.id + '"]').click()
      await picker.locator('button.primary').click()
      await choose(a.id)
      const current = turn(b.id)
      save(current)
      await push(current)
      await panel(b.id).locator('article').filter({ hasText: 'QA initial' }).waitFor()
      current.content = 'QA live in second pane'
      await push(current)
      await panel(b.id).locator('article').filter({ hasText: current.content }).waitFor()
      assert.equal(await work.locator('[data-tab].picked').getAttribute('data-tab'), a.id)
      assert.equal(await field(b.id).inputValue(), 'QA pending draft')
      current.running = false
      save(current)
      await push(current)
      await tick()
    })
    await check('隐藏聊天 · Desktop 后台收到审批，返回后显示同一请求且未自动答复', async () => {
      await choose(b.id)
      const pane = work.locator('.pane.focused')
      await pane.locator('[data-nav=desktop]').click()
      await pane.locator('[data-qa=desktop-panel]').waitFor()
      const current = {
        ...turn(b.id),
        content: 'QA checkpoint',
        question: {
          approval: true,
          requestId: randomUUID(),
          questions: [{ id: 'approval', question: 'QA approve manually', options: [] }],
        },
      }
      save(current)
      await push(current)
      await tick()
      assert.equal(await panel(b.id).locator('.j-question').count(), 0)
      await pane.locator('[data-qa=desktop-back]').click()
      await panel(b.id).locator('.j-question').filter({ hasText: 'QA approve manually' }).waitFor()
      assert.equal(
        (await call('chat.history', { id: b.id, n: 1 }))[0].question.requestId,
        current.question.requestId,
      )
      assert.equal(await field(b.id).inputValue(), 'QA pending draft')
      await nav('chat')
      delete current.question
      current.running = false
      current.content = 'QA approval resolved by fixture'
      save(current)
      await push(current)
      await nav('work')
      await panel(b.id).locator('article').filter({ hasText: current.content }).waitFor()
      assert.equal(await panel(b.id).locator('.j-question').count(), 0)
    })
  } finally {
    db.close()
  }
}
