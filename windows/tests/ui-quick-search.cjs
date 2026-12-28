'use strict'
// ui-run.cjs <tag> quick-search, or run directly with Node to compile
// the real renderer in memory and use an isolated local SQLite profile.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const assert = require('node:assert/strict')
async function suite(page, check, { root, tag, app, local = false }) {
  const modal = page.locator('dialog.qs-modal[open]'),
    input = modal.locator('.j-query')
  const enter = async (value = '') => {
    await page.keyboard.press('Control+k')
    await modal.locator('.j-query:focus').waitFor()
    if (value) await input.fill(value)
  }
  const escape = async () => {
    await page.keyboard.press('Escape')
    await page.locator('dialog[open]').waitFor({ state: 'hidden' })
  }
  const row = (kind) => modal.locator('[data-quick-kind="' + kind + '"] .j-option')
  const ready = () => modal.locator('.qs-results[aria-busy=false]').waitFor()
  const rpc = (m, p = {}) =>
    page.evaluate(
      async ([m, p]) => {
        const r = await window.jarvis.call(m, p)
        if (r.error) throw Error(r.error)
        return r.data
      },
      [m, p],
    )
  const shot = async (name) =>
    modal.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  const field = page.locator('.j-hello textarea')
  await check('Quick search · Ctrl+K, cursor restoration and native sheet geometry', async () => {
    assert.equal((await rpc('bootstrap')).sandbox, true)
    assert.equal((await rpc('chat.list')).items.length, 0)
    await field.fill('ABC')
    await field.evaluate((el) => el.setSelectionRange(1, 2))
    await enter()
    const box = await modal.evaluate(async (element) => {
      // Measure painted dimensions after the native-style open animation.
      const frame = () => new Promise((resolve) => requestAnimationFrame(resolve))
      await frame()
      await Promise.allSettled(
        element
          .getAnimations()
          .filter((a) => isFinite(a.effect?.getComputedTiming().endTime))
          .map((a) => a.finished),
      )
      await frame()
      const { width, height } = element.getBoundingClientRect()
      return { width, height, viewport: [innerWidth, innerHeight] }
    })
    assert.ok(Math.abs(box.width - 575) <= 1 && Math.abs(box.height - 440) <= 1, JSON.stringify(box))
    await shot('quick')
    await input.press('ArrowDown')
    assert.equal(await modal.locator('[aria-selected=true]').count(), 1)
    assert.ok(await input.evaluate((el) => el === document.activeElement))
    await escape()
    await page.keyboard.type('xyz')
    assert.equal(await field.inputValue(), 'AxyzC')
    await field.fill('')
  })
  await check('Quick search · Chinese composition Enter and Ctrl+N do not submit', async () => {
    await enter()
    await input.evaluate((el) => {
      el.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }))
      el.dispatchEvent(
        new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', isComposing: true, bubbles: true }),
      )
      el.dispatchEvent(new CompositionEvent('compositionend', { data: '记', bubbles: true }))
    })
    await page.keyboard.press('Control+n')
    assert.ok(await modal.isVisible())
    assert.equal((await rpc('chat.list')).items.length, 0)
    await input.fill('Network')
    await row('topic').filter({ hasText: '人物' }).click()
    await page.locator('main[data-view=memory] [data-memory-topic=people]').waitFor()
  })
  await check('Quick search · sidebar editor and bilingual page links', async () => {
    await enter('edit sidebar')
    await modal.locator('[data-quick-id=go-sidebar] button').click()
    await page.locator('dialog[open]').filter({ hasText: '编辑侧边栏' }).waitFor()
    await escape()
    await enter('Memory')
    await modal.locator('[data-quick-id=go-memory] button').click()
    await page.locator('[data-memory-topic=all]').waitFor()
  })
  await check('Memory · packaged native art and category shortcut toggle', async () => {
    const panel = page.locator('main[data-view=memory]')
    await panel.locator('[data-hero=all]').waitFor()
    const icons = await panel.locator('.lf-kind [data-motif], [data-hero]').evaluateAll((nodes) =>
      Promise.all(
        nodes.map(async (el) => {
          const img = new Image()
          img.src = getComputedStyle(el).backgroundImage.slice(5, -2)
          await img.decode()
          return img.naturalWidth
        }),
      ),
    )
    assert.deepEqual(icons, [200, 200, 200, 200, 200, 885])
    const pin = panel.locator('.lf-kind [data-pin=knowledge]')
    const previous = await pin.getAttribute('aria-pressed')
    await pin.click()
    await panel.locator('[data-pin=knowledge][aria-pressed="' + (previous === 'false') + '"]').waitFor()
    await pin.click()
    await panel.locator('[data-pin=knowledge][aria-pressed="' + previous + '"]').waitFor()
    assert.equal((await rpc('life.memory.list', { scope: 'all' })).items.length, 0)
    await panel.getByRole('button', { name: '新建生活', exact: true }).click()
    assert.ok(await page.locator('dialog[open]').getByLabel('私密', { exact: true }).isChecked())
    await escape()
  })
  let visible, todo
  await check(
    'Quick search · no private, frozen or linked hidden records, no memory body in results',
    async () => {
      visible = await rpc('life.memory.save', { title: 'QS open memory', body: 'BODY_OMITTED' })
      await rpc('life.memory.save', { title: 'QS PRIVATE', isPrivate: true })
      const hidden = await rpc('life.memory.save', { title: 'QS FROZEN', category: 'tasks', frozen: true })
      await rpc('life.todo.save', { memoryId: hidden.id })
      await rpc('life.todo.save', { text: 'QS PRIVATE', isPrivate: true })
      todo = await rpc('life.todo.save', { text: 'QS public todo' })
      await enter('QS')
      await ready()
      assert.equal(await row('memory').count(), 1)
      assert.equal(await row('todo').count(), 1)
      assert.doesNotMatch(await modal.innerText(), /PRIVATE|FROZEN|BODY_OMITTED/)
      await shot('public')
      await row('memory').click()
      await page.getByTestId('memory-detail-edit').click()
      const title = page.locator('dialog[open] .mp-editor-title')
      assert.equal(await title.inputValue(), 'QS open memory')
      await escape()
      await enter('QS')
      await row('todo').click()
      assert.equal(
        await page.locator('dialog[open]').getByPlaceholder('待办内容').inputValue(),
        'QS public todo',
      )
      await escape()
      assert.equal((await rpc('life.todo.list', { scope: 'all', id: todo.id })).items[0].finished, null)
    },
  )
  await check('Quick search · visibility invalidation and progressive result pages', async () => {
    await enter('QS open')
    await row('memory').waitFor()
    await rpc('life.memory.save', { id: visible.id, isPrivate: true })
    await row('memory').waitFor({ state: 'hidden' })
    await ready()
    assert.equal(await row('memory').count(), 0)
    await escape()
    for (let i = 0; i < 35; i++) await rpc('life.memory.save', { title: 'QP item ' + i })
    await enter('QP item')
    await ready()
    assert.equal(await row('memory').count(), 16)
    await modal.locator('[data-quick-id=more-memory] button').click()
    await row('memory').nth(31).waitFor()
    await modal.locator('[data-quick-id=more-memory] button').click()
    await row('memory').nth(34).waitFor()
    assert.equal(new Set(await row('memory').allTextContents()).size, 35)
    await escape()
  })
  await check('Quick search · archive discovery, recovery and conversation entry', async () => {
    const c = await rpc('chat.create', { title: 'QA archived conversation' })
    await rpc('chat.edit', { id: c.id, patch: { archived: true } })
    await enter('QA archived conversation')
    await row('chat').waitFor()
    assert.match(await row('chat').innerText(), /已归档/)
    await escape()
    await page.locator('.j-recent button').click()
    await row('chat').waitFor()
    assert.equal(await row('topic').count(), 0)
    await modal.locator('.qs-restore').click()
    await row('chat').waitFor({ state: 'hidden' })
    await escape()
    await enter('archived conversation')
    await row('chat').click()
    await page.locator('main[data-view=chat] .j-composer textarea').last().waitFor()
    assert.equal((await rpc('chat.list')).items.find((v) => v.id === c.id).archived, false)
  })
  await check('Quick search · English narrow window and asking creates only an unsent draft', async () => {
    if (local) await page.setViewportSize({ width: 640, height: 510 })
    else
      await app.evaluate(({ BrowserWindow }) =>
        BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width: 900, height: 620 }),
      )
    await rpc('preferences', { lang: 'en', theme: 'light' })
    await page.locator('html[lang=en]').waitFor()
    const text = 'QA unique draft only ' + 'text '.repeat(35) + 'end'
    await enter(text)
    await ready()
    assert.ok(await modal.evaluate((el) => el.scrollWidth <= el.clientWidth + 1))
    await shot('narrow')
    await row('ask').click()
    await page.waitForFunction(
      (text) =>
        [...document.querySelectorAll('main[data-view=chat] textarea')].some((el) => el.value === text),
      text,
    )
    const current = (await rpc('chat.list')).items.find((c) => c.draft === text)
    assert.ok(current)
    assert.equal((await rpc('chat.history', { id: current.id })).length, 0)
  })
}
module.exports = suite

async function isolated() {
  const { build } = await import('vite')
  const { chromium } = require('playwright-core')
  const { createStore, createChats } = require('../desktop/chats.cjs')
  const { createLife } = require('../desktop/life.cjs')
  const root = path.resolve(__dirname, '..')
  const { output } = await build({
    configFile: false,
    root,
    base: './',
    logLevel: 'error',
    build: { target: 'chrome140', write: false, minify: true },
  })
  const res = new Map(output.map((row) => ['/' + row.fileName, row.code ?? row.source]))
  const profile = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'quick-qa-'))
  const folder = process.argv[2]
    ? path.resolve(process.argv[2])
    : fs.mkdtempSync(path.join(os.tmpdir(), 'quick-proof-'))
  fs.mkdirSync(path.join(folder, 'screens'), { recursive: true })
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PARITY_CHROMIUM
      ? { executablePath: process.env.PARITY_CHROMIUM }
      : { channel: 'chrome' }),
    args: ['--disable-background-networking', '--disable-sync', '--disable-extensions'],
  })
  const page = await browser.newPage({
    viewport: { width: 1160, height: 748 },
    reducedMotion: process.env.QUICK_REDUCE ? 'reduce' : 'no-preference',
  })
  page.setDefaultTimeout(4500)
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  const store = createStore(profile)
  const emit = (key, data) => page.evaluate(([k, v]) => window.deliver?.(k, v), [key, data]).catch(() => {})
  const life = createLife({ root: profile, sandbox: true, agents: {}, emit, autoTick: false })
  const chats = createChats({ root: profile, sandbox: true, store, life, emit })
  store.put('settings', {
    name: 'QA',
    theme: 'dark',
    lang: 'zh',
    guided: {
      chat: true,
      memory: true,
      todos: true,
      review: true,
      dream: true,
      work: true,
      connectors: true,
    },
  })
  const boot = () => ({ sandbox: true, settings: store.prefs(), root: profile, version: 'QA', host: 'QA' })
  try {
    await page.route('**/*', (r) => {
      const url = new URL(r.request().url())
      if (url.origin !== 'https://fixture.invalid') return r.abort()
      const key = url.pathname
      if (/^\/icons\/[\w.-]+\.png$/.test(key)) return r.fulfill({ path: path.join(root, 'public', key) })
      const body = res.get(key)
      if (body === undefined) return r.abort()
      return r.fulfill({
        body: typeof body === 'string' ? body : Buffer.from(body),
        contentType: key.endsWith('.js')
          ? 'text/javascript'
          : key.endsWith('.css')
            ? 'text/css'
            : key.endsWith('.png')
              ? 'image/png'
              : 'text/html',
      })
    })
    await page.exposeFunction('mockRPC', async (m, p = {}) => {
      try {
        if (m === 'bootstrap') return { data: boot() }
        if (m === 'preferences') {
          store.put('settings', { ...store.prefs(), ...p })
          emit('preferences', boot())
          return { data: store.prefs() }
        }
        if (m === 'inbox.list') return { data: [] }
        if (m === 'inbox.ready' || m === 'work.saveLayout') return { data: true }
        if (m === 'chat.send') throw Error('unexpected_send')
        if (m.startsWith('chat.')) return { data: await chats.handle(m.slice(5), p) }
        if (m.startsWith('life.')) return { data: await life.handle(m.slice(5), p) }
        return { error: 'offline' }
      } catch (e) {
        return { error: e.message }
      }
    })
    await page.addInitScript(() => {
      const subscriptions = {}
      window.jarvis = {
        call: window.mockRPC,
        on: (name, cb) => {
          const s = (subscriptions[name] ??= new Set())
          s.add(cb)
          return () => s.delete(cb)
        },
      }
      window.deliver = (name, p) => {
        for (const f of subscriptions[name] || []) f(p)
      }
    })
    await page.goto('https://fixture.invalid/index.html')
    await page.locator('.j-hello textarea').waitFor()
    await suite(
      page,
      async (name, fn) => {
        await fn()
        console.log('PASS', name)
      },
      { root: folder, tag: 'search', local: true },
    )
    assert.deepEqual(errors, [])
  } catch (e) {
    await page.screenshot({ path: path.join(folder, 'screens', 'failed.png') })
    console.log(errors)
    throw e
  } finally {
    life.dispose()
    store.close()
    await browser.close()
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 8, retryDelay: 80 })
  }
}
if (require.main === module)
  isolated().catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
