'use strict'
// Packaged QA: ui-run.cjs <tag> daily-parity. This suite only operates in
// a new isolated profile. The renderer-only fixture additionally supplies
// synthetic raw events to exercise paging, originals and permission expiry.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function daily(page, check, { root, tag, profile, app, fixture }) {
  const rpc = async (m, p = {}) =>
    page.evaluate(
      async ([m, p]) => {
        const result = await window.jarvis.call(m, p)
        if (result.error) throw Error(result.error)
        return result.data
      },
      [m, p],
    )
  const boot = await rpc('bootstrap')
  assert(boot.sandbox && path.resolve(boot.root).toLowerCase() === path.resolve(profile).toLowerCase())
  assert.equal((await rpc('life.todo.list', { scope: 'all' })).total, 0)
  const go = async (k) => {
    await page.locator('[data-nav=' + k + ']').click()
    await page.locator('main[data-view=' + k + '] .lf-page').waitFor()
  }
  const active = page.locator('main[data-view] .lf-page')
  const button = (name, el = active) => el.getByRole('button', { name, exact: true })
  const tab = (name) => active.locator('.lf-seg button').filter({ hasText: name }).first().click()
  const dialogs = page.locator('dialog.lf-modal[open]')
  const modal = dialogs.last()
  const close = async () => {
    const n = await dialogs.count()
    await page.keyboard.press('Escape')
    await page.waitForFunction((n) => document.querySelectorAll('dialog.lf-modal[open]').length < n, n)
  }
  const snap = async (name) => {
    await page.waitForTimeout(300)
    const target = (await modal.isVisible()) ? modal : active
    const failures = await target.evaluate((el) =>
      [
        el,
        ...el.querySelectorAll(
          '.lf-shell,.lf-seg,.todo-list,.lf-card,.rv-archive-grid,.dp-filter,.dp-timeline,.daily-record,.dp-scroll',
        ),
      ]
        .filter((e) => e.scrollWidth - e.clientWidth > 2)
        .map((e) => e.className),
    )
    await page.screenshot({
      path: path.join(fixture?.output || path.join(root, 'screens'), tag + '-' + name + '.png'),
    })
    assert.deepEqual(failures, [])
  }
  const update = async () => {
    if (fixture) await fixture.update()
  }
  let first
  await check('待办 · 空态、说明与多行输入', async () => {
    await go('todos')
    await active.locator('.todo-empty').waitFor()
    await snap('todo-empty')
    await button('待办说明').click()
    await modal.locator('.daily-help').waitFor()
    await close()
    await active.getByTestId('life-todo-add').click()
    const body = modal.getByPlaceholder('待办内容')
    await body.fill('QA line')
    await body.press('Shift+Enter')
    assert.equal(await body.inputValue(), 'QA line\n')
    const due = modal.locator('input[type=datetime-local]')
    await due.fill('2025-01-13T09:00')
    await button('清除截止时间', modal).click()
    assert.equal(await due.inputValue(), '')
    await button('设置截止时间', modal).click()
    assert.equal(await due.inputValue(), '2025-01-13T09:00')
    await button('标为重要', modal).click()
    assert.equal(await modal.locator('select').first().inputValue(), '5')
    await snap('todo-editor')
    await close()
  })
  await check('待办 · 来源、私密和空搜索恢复', async () => {
    first = await rpc('life.todo.save', { text: 'QA private', isPrivate: true, proposal: 'Review this task' })
    await rpc('life.todo.save', { text: 'QA normal', proposal: 'Check completion' })
    await update()
    const row = active.locator('.todo-list .lf-box').filter({ hasText: 'QA private' })
    await button('查看待办来源', row).click()
    await modal.getByText(/来源摘要不展示原始记录/).waitFor()
    await close()
    const search = active.getByTestId('life-todo-search')
    await search.fill('no such task')
    await button('清除筛选').click()
    assert.equal(await search.inputValue(), '')
    await snap('todo-list')
  })
  await check('自动归档 · 快照冲突取消后重新核对，原子完成两项', async () => {
    await active.getByTestId('life-auto-archive').click()
    const all = modal.getByText(/全部确认完成.*2/)
    await all.click()
    await rpc('life.todo.save', { id: first.id, version: first.version, text: 'QA revised' })
    await update()
    await modal.getByText('待办已更新，请返回核对。').waitFor()
    assert(await modal.locator('[type=submit]').isDisabled())
    await close()
    await snap('todo-archive')
    await all.click()
    await modal.locator('[type=submit]').click()
    await dialogs.first().waitFor({ state: 'hidden' })
    await active.locator('.todo-metric').click()
    await active.getByText('QA revised').waitFor()
    const items = (await rpc('life.todo.list', { scope: 'all' })).items
    assert.equal(items.length, 2)
    assert.ok(items.every((x) => x.finished && !x.proposal))
  })
  await check('定时任务 · 过期时间、工作日顺延提示及取消', async () => {
    await tab('定时任务')
    await active.getByTestId('life-schedule-add').click()
    await modal.locator('textarea').fill('QA schedule')
    await modal.locator('input[type=datetime-local]').fill('2020-01-01T11:00')
    assert(await modal.locator('[type=submit]').isDisabled())
    await modal.locator('input[type=datetime-local]').fill('2060-01-04T11:00')
    await modal.locator('select').selectOption('weekdays')
    await modal.getByText(/首轮会顺延/).waitFor()
    await close()
    assert.equal((await rpc('life.schedule.list')).items.length, 0)
  })
  await check('复盘 · 周报入口、未生成空态与取消保留日期', async () => {
    await go('review')
    await active.locator('.rv-empty').waitFor()
    const date = active.locator('input[type=date]')
    const before = await date.inputValue()
    await button('历史记录').click()
    await modal.getByText('暂无周报').waitFor()
    await modal.getByText('月报', { exact: true }).click()
    await close()
    assert.equal(await date.inputValue(), before)
    assert.equal(await button('日报').getAttribute('aria-pressed'), 'true')
    await snap('review')
  })
  if (fixture)
    await check('时间线 · 原文授权、来源分页、末页正文搜索、撤销', async () => {
      await fixture.seed()
      await go('dream')
      await active.locator('.dp-moment').first().waitFor()
      await tab('时间线')
      await button('原始记录').click()
      await active.getByText('1–30 / 72').waitFor()
      await button('下一页').click()
      await active.getByText('31–60 / 72').waitFor()
      await active.locator('.dp-filter select').selectOption('codex')
      await active.getByText('1–30 / 36').waitFor()
      await snap('raw-timeline')
      const filter = active.locator('.dp-filter input')
      await filter.fill('END_OF_BODY')
      await active.locator('.daily-record').waitFor()
      assert.equal(await active.locator('.daily-record').count(), 1)
      assert.ok(!(await active.locator('.daily-record').innerText()).includes('END_OF_BODY'))
      await active.locator('.daily-record').click()
      await modal.getByText(/END_OF_BODY/).waitFor()
      await snap('raw-detail')
      await fixture.revoke()
      await modal.getByText(/原始记录不可用/).waitFor()
      assert.ok(!(await modal.innerText()).includes('END_OF_BODY'))
      await close()
      await button('清除筛选').click()
      await active.getByText('1–30 / 36').waitFor()
      await button('前一天').click()
      assert.equal(await button('原始记录').getAttribute('aria-pressed'), 'true')
      await button('今天').click()
      await button('后一天').waitFor()
      assert(await button('后一天').isDisabled())
    })
  if (fixture) {
    await check('消息 · 未读筛选、答复保存、仅转草稿', async () => {
      await tab('消息')
      await button('只看未读').click()
      await active.locator('input[type=search]').fill('not-a-message')
      await button('清除筛选').click()
      await button('回复').first().click()
      await modal.locator('textarea').fill('QA decision 1')
      await modal.locator('button[type=submit]').click()
      const draft = page.locator('main[data-view=chat] .j-composer textarea')
      await draft.waitFor()
      assert.match(await draft.inputValue(), /QA decision 1/)
      const chats = await rpc('chat.list')
      assert.equal(chats.items.length, 1)
      assert.equal((await rpc('chat.history', { id: chats.items[0].id })).length, 0)
      await go('dream')
      await active.getByText(/我的答复.*QA decision 1/).waitFor()
      const rows = await rpc('life.dream.messages')
      assert.ok(rows.some((r) => r.read && r.response === 'QA decision 1'))
    })
    await check('报告历史 · 搜索原文、清除筛选与版本预览', async () => {
      await fixture.report()
      await go('review')
      await active.locator('.rv-report').waitFor()
      await button('历史记录').click()
      await modal.locator('.rv-archive-grid article').waitFor()
      await snap('report-archive')
      await modal.getByPlaceholder('搜索历史报告').fill('unknown-report')
      await button('清除筛选', modal).click()
      await modal.locator('.rv-history').first().click()
      await active.locator('.rv-report').waitFor()
    })
    await check('运行记录 · 展开统计、审计快照与关闭', async () => {
      await go('dream')
      await tab('运行记录')
      await active.locator('.dp-run summary').first().click()
      await active.locator('.dh-rollup').waitFor()
      await snap('run-open')
      await active.locator('[data-qa=audit-view]').click()
      await modal.locator('table').first().waitFor()
      await close()
    })
  }
  await check('整理 · 窄窗口与减弱动效', async () => {
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(920, 650))
    await page.emulateMedia({ reducedMotion: 'reduce' })
    await go('dream')
    await tab('运行记录')
    await active.locator('.daily-totals').waitFor()
    await snap('run-history')
    await go('todos')
    await snap('todo-compact')
  })
}

const fs = require('node:fs')
const os = require('node:os')

const project = path.resolve(__dirname, '..')
async function test() {
  const { chromium } = require('playwright-core')
  const { createAgents } = require('../desktop/agents.cjs')
  const { createLife } = require('../desktop/life.cjs')
  const { createStore, createChats } = require('../desktop/chats.cjs')

  const { build } = await import('vite')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'daily-ui-'))
  const output = process.env.DAILY_QA_OUT || path.join(root, 'screens')
  fs.mkdirSync(output, { recursive: true })
  const dist = path.join(root, 'dist')
  const store = createStore(root)
  const agents = createAgents({ root, sandbox: true })
  const life = createLife({ root, sandbox: true, agents, autoTick: false, emit: () => {} })
  const chats = createChats({ root, store, agents, life, sandbox: true, emit: () => {}, notify: () => {} })
  let browser
  try {
    await build({
      root: project,
      base: './',
      configFile: false,
      cacheDir: path.join(root, 'cache'),
      logLevel: 'error',
      build: { outDir: dist, emptyOutDir: true, target: 'chrome140', chunkSizeWarningLimit: 1800 },
    })
    browser = await chromium.launch({
      ...(process.env.PARITY_CHROMIUM
        ? { executablePath: process.env.PARITY_CHROMIUM }
        : { channel: 'chrome' }),
      headless: true,
      args: [
        '--disable-background-networking',
        '--disable-extensions',
        '--disable-sync',
        '--host-resolver-rules=MAP * ~NOTFOUND',
      ],
    })
    const page = await browser.newPage({ viewport: { width: 1160, height: 748 } })
    page.setDefaultTimeout(4500)
    const errors = []
    page.on('pageerror', (e) => {
      errors.push(e.message)
      console.error(e.message)
    })
    await page.route('**/*', (r) => {
      const url = new URL(r.request().url())
      if (url.origin !== 'https://fixture.invalid') return r.abort()
      const file = path.join(dist, url.pathname === '/' ? 'index.html' : url.pathname)
      if (!file.startsWith(dist + path.sep) || !fs.existsSync(file)) return r.abort()
      return r.fulfill({ path: file })
    })
    const settings = {
      ...store.prefs(),
      name: 'Taylor',
      guided: { todos: true, review: true, dream: true, chat: true, memory: true },
    }
    const boot = {
      settings,
      root,
      sandbox: true,
      version: 'QA',
      systemDark: true,
      host: 'QA',
      systemTone: '#5555ee',
    }
    await page.exposeFunction('invoke', async (m, p = {}) => {
      try {
        if (m === 'bootstrap') return { data: boot }
        if (['chat.list', 'chat.create', 'chat.edit', 'chat.history'].includes(m))
          return { data: await chats.handle(m.slice(5), p) }
        if (m === 'agents.status') return { data: await agents.handle('status', {}) }
        if (m === 'connectors.orbit') return { data: { items: [], sample: true } }
        if (m === 'inbox.list') return { data: [] }
        if (m === 'inbox.ready') return { data: true }
        if (m.startsWith('life.')) return { data: await life.handle(m.slice(5), p) }
        throw Error('unexpected ' + m)
      } catch (e) {
        errors.push(m + ' ' + e.message)
        return { error: e.message }
      }
    })
    await page.addInitScript(() => {
      const subs = {}
      window.fire = (k, p) => {
        for (const fn of subs[k] || []) fn(p)
      }
      window.jarvis = {
        call: (m, p) => window.invoke(m, p),
        on: (k, f) => {
          ;(subs[k] ??= new Set()).add(f)
          return () => subs[k].delete(f)
        },
      }
    })
    await page.goto('https://fixture.invalid')

    const update = () => page.evaluate(() => window.fire('life.change', {}))
    const app = { evaluate: () => page.setViewportSize({ width: 920, height: 650 }) }
    const fixture = {
      output,
      update,
      seed: async () => {
        const at = Date.now(),
          start = new Date().setHours(0, 0, 0, 0)
        const sources = ['github', 'codex']
        await life.handle('event.ingest', {
          items: Array.from({ length: 72 }, (_, i) => ({
            id: 'QA' + i,
            source: sources[i % 2],
            at: Math.max(start, at - i * 1000),
            mine: true,
            title: 'QA sample ' + i,
            body: '合成资料'.repeat(140) + (i === 71 ? ' END_OF_BODY' : ''),
          })),
        })
        await life.handle('dream.first', { confirm: true, sources, wait: true })
        await update()
      },
      report: async () => {
        await life.handle('dream.run', { report: true, kind: 'daily', wait: true })
        await update()
      },
      revoke: async () => {
        await life.handle('dream.config', { sources: ['github'] })
        await update()
      },
    }
    const check = async (label, fn) => {
      console.log(label)
      try {
        await fn()
      } catch (err) {
        await page.screenshot({ path: path.join(output, 'failed.png') })
        throw err
      }
    }
    await module.exports(page, check, { root: path.dirname(output), profile: root, tag: 'QA', fixture, app })
    assert.deepEqual(errors, [])
  } finally {
    await browser?.close()
    life.dispose()
    agents.dispose()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  }
}
if (require.main === module)
  test().catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
