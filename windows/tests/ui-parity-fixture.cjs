'use strict'
// A renderer-only check. No Electron profile, provider, credential store,
// microphone, remote gateway or real conversation is opened. Life uses the
// production SQLite code in a fresh disposable folder.
const path = require('node:path'),
  { readFileSync, mkdtempSync, mkdirSync, rmSync } = require('node:fs')
const here = path.resolve(__dirname, '..')
const { chromium } = require('playwright-core')
const { build } = require('esbuild')
const { createLife } = require('../desktop/life.cjs')
const assert = require('assert/strict')
const root = mkdtempSync(path.join(require('node:os').tmpdir(), 'jarvis-parity-'))
mkdirSync(path.join(root, 'screens'), { recursive: true })
// The bare host supplies the minimum dependencies for each page. The actual
// bundled-app suite uses the native shell through ui-run.cjs instead.
const fixture = `
import React, { useState } from 'react'
import { createRoot } from 'react-dom/client'
import { Shell } from './Shared'
import Life from './Life'
import Connectors from './Connectors'
import Voice from './Voice'
import Phone from './Phone'
import Settings from './Settings'
import './base.css'
const types = ['memory', 'review', 'todos', 'dream', 'connectors', 'chat', 'voice', 'phone', 'settings']
const subscriptions = {}
window.ipcs = []
let ph = { name: 'Test', enabled: false, devices: [], sandbox: true, addresses: [], address: '', relay: '' }
const providers = [
  { id: 'jarvis', name: 'Jarvis', nameEn: 'Jarvis', fields: [] },
  { id: 'codex', name: 'Codex', nameEn: 'Codex', fields: [] },
]
const cfg = {
  engine: 'local',
  installed: true,
  language: 'auto',
  speed: 1,
  voices: [],
  models: [],
  sampleRate: 24000,
}
window.emit = (key, d) => {
  for (const h of subscriptions[key] || []) h(d)
}
window.jarvis = {
  on: (key, f) => {
    if (!subscriptions[key]) subscriptions[key] = new Set()
    subscriptions[key].add(f)
    return () => subscriptions[key].delete(f)
  },
  call: async (name, p = {}) => {
    window.ipcs.push(name)
    if (name === window.fail) return { error: window.failureCode || 'unavailable' }
    if (name === 'bootstrap') return { data: { sandbox: true } }
    if (name.startsWith('life.')) return window.invoke(name, p)
    if (name === 'connectors.list')
      return {
        data: {
          providers,
          accounts: [
            { id: 'jarvis', source: 'jarvis', enabled: true },
            ...['2026-01-01T00:00:00.000Z',1767225600000,'1767225600000','not-a-date',null].map((lastSync,index)=>({
              id:'clock-'+index, source:'codex',label:'Synthetic '+index,enabled:true,count:0,lastSync
            })),
          ],
          jobs: [],
          sandbox: true,
        },
      }
    if (name === 'phone.configure') ph = { ...ph, ...p }
    if (name.startsWith('phone.')) return { data: ph }
    if (name === 'voice.close') return { data: true }
    if (name === 'voice.status') return { data: cfg }
    if (name === 'voice.open') {
      window.sid = p.id
      window.emit('voice.event', { id: p.id, type: 'state', phase: 'listening' })
      return { data: true }
    }
    if (name === 'agents.status') return { data: [{ agent: 'codex', installed: true }] }
    if (name === 'agents.config')
      return { data: { path: '', desktopPath: '', baseURL: '', model: '', hasKey: true } }
    if (name === 'agents.configure') {
      window.sent = Object.keys(p)
      return { data: p }
    }
    throw Error('Unexpected fixture RPC ' + name)
  },
}
function App() {
  const [route, set] = useState('chat'),
    [pages, visit] = useState(['chat']),
    [lang, L] = useState('zh'),
    [initial, Init] = useState('')
  window.go = (name, init = '') => {
    set(name)
    visit((prev) => (prev.includes(name) ? prev : [...prev, name]))
    Init(init)
  }
  window.language = L
  return (
    <Shell.Provider
      value={{
        t: (a, b) => (lang === 'zh' ? a : b),
        boot: { settings: { lang, theme: 'dark', name: 'QA', agent: 'codex', fontSize: 14 } },
      }}
    >
      <div>
        {types.map((t) => (
          <button data-page={t} data-nav={t} key={t} onClick={() => window.go(t)}>
            {t}
          </button>
        ))}
        {pages.map((t) => (
          <main
            data-view={t === route ? t : undefined}
            key={t}
            style={{
              display: t === route ? 'block' : 'none',
              position: 'absolute',
              top: 40,
              left: 0,
              right: 0,
              bottom: 0,
            }}
          >
            {t === 'connectors' ? (
              <Connectors lang={lang} active={route === t} />
            ) : t === 'phone' ? (
              <Phone lang={lang} />
            ) : t === 'voice' ? (
              <Voice chatId="fixture" sandbox lang={lang} />
            ) : t === 'settings' ? (
              <Settings initial="agents" close={() => {}} />
            ) : t === 'chat' ? null : (
              <Life lang={lang} active={t === route} page={t} initial={t === route ? initial : ''} />
            )}
          </main>
        ))}
      </div>
    </Shell.Provider>
  )
}
createRoot(document.getElementById('root')).render(<App />)
`
;(async () => {
  const { outputFiles: files } = await build({
    write: false,
    absWorkingDir: here,
    outdir: 'no-write',
    bundle: true,
    format: 'iife',
    minify: true,
    stdin: { contents: fixture, resolveDir: path.join(here, 'src'), loader: 'tsx' },
    plugins: [
      {
        name: 'mock',
        setup(b) {
          b.onResolve({ filter: /^\.\/(Render|Chat)$/ }, (q) => ({ path: q.path, namespace: 'stub' }))
          b.onLoad({ filter: /.*/, namespace: 'stub' }, () => ({
            contents: 'export const Rich=()=>null, Question=()=>null',
          }))
          b.onLoad({ filter: /Settings\.tsx/ }, (q) => ({
            contents: readFileSync(q.path, 'utf8').replace("import.meta.glob('./Phone.tsx')", '{}'),
            loader: 'tsx',
          }))
        },
      },
    ],
  })
  const browser = await chromium.launch({
    ...(process.env.PARITY_CHROMIUM
      ? { executablePath: process.env.PARITY_CHROMIUM }
      : { channel: 'chrome' }),
    headless: true,
    args: ['--disable-background-networking', '--disable-extensions'],
  })
  const page = await browser.newPage({
    viewport: { width: 1070, height: 825 },
    ...(process.argv.includes('--journal') && process.env.JOURNAL_TZ
      ? { timezoneId: process.env.JOURNAL_TZ }
      : {}),
  })
  const errors = []
  page.on('pageerror', (e) => {
    console.error(e)
    errors.push(e.message)
  })
  page.setDefaultTimeout(5000)
  const profile = mkdtempSync(path.join(root, 'qa-'))
  const life = createLife({
    root: profile,
    sandbox: true,
    agents: {},
    autoTick: false,
    emit: (key, data) => page.evaluate(([key, data]) => window.emit(key, data), [key, data]).catch(() => {}),
  })
  try {
    await page.exposeFunction('invoke', async (m, p) => {
      try {
        return { data: await life.handle(m.slice(5), p) }
      } catch (e) {
        console.error(m, e)
        return { error: e.message }
      }
    })
    await page.route('**/*', (r) => {
      let u = new URL(r.request().url())
      if (u.origin === 'https://fixture.invalid' && /^\/icons\/[\w-]+\.png$/.test(u.pathname))
        return r.fulfill({ path: path.resolve(here, 'public' + u.pathname) })
      if (u.origin === 'https://fixture.invalid')
        return r.fulfill({ contentType: 'text/html', body: '<div id="root"></div>' })
      return r.abort()
    })
    await page.goto('https://fixture.invalid')
    await page.addStyleTag({ content: files.find((f) => f.path.endsWith('.css')).text })
    await page.addScriptTag({ content: files.find((f) => f.path.endsWith('.js')).text })
    const check = async (n, f) => {
      await f()
      console.log('PASS', n)
    }
    const app = { evaluate: async () => page.setViewportSize({ width: 654, height: 664 }) }
    if (process.argv.includes('--journal')) {
      if (process.env.JOURNAL_TZ)
        assert.equal(
          await page.evaluate(() => Intl.DateTimeFormat().resolvedOptions().timeZone),
          process.env.JOURNAL_TZ,
        )
      await require('./ui-journal.cjs')(page, check, { root, tag: 'ui', app })
      assert.deepEqual(errors, [])
      return
    }
    if (process.argv.includes('--boards')) {
      await require('./ui-boards.cjs')(page, check, { root, tag: 'ui', app })
      assert.deepEqual(errors, [])
      return
    }
    await require('./ui-parity.cjs')(page, check, { root, tag: 'ui', app })
    const go = async (t, init = '') => {
      await page.evaluate(([t, i]) => window.go(t, i), [t, init])
      await page.locator('main[data-view=' + t + ']').waitFor()
    }
    await check('connector timestamps accept ISO, milliseconds and invalid values', async () => {
      await go('connectors')
      const cells = page.locator('.cw-account > .cw-row small')
      await cells.nth(4).waitFor({ state: 'attached' })
      const [iso, ms, numeric, invalid, empty] = await cells.allTextContents()
      assert.notEqual(iso, '—')
      assert.equal(iso, ms)
      assert.equal(iso, numeric)
      assert.equal(invalid, '—')
      assert.equal(empty, '—')
    })
    await check('shortcut editor', async () => {
      await go('todos', { todo: true, text: 'Todo check' })
      assert.equal(await page.getByPlaceholder('待办内容').inputValue(), 'Todo check')
      await page.keyboard.press('Escape')
      const at = Date.now() + 5 * 60 * 1000
      await go('todos', { schedule: true, prompt: 'Timer check', at })
      const local = await page.locator('dialog input[type=datetime-local]').inputValue()
      assert.ok(Math.abs(new Date(local).getTime() - at) < 60000)
      await page.keyboard.press('Escape')
    })
    await check('offline memory retry', async () => {
      await page.evaluate(() => {
        window.fail = 'life.memory.list'
        window.emit('life.change', {})
      })
      await go('memory')
      const alert = page.locator('main[data-view] [role=alert]')
      await alert.waitFor()
      await page.evaluate(() => (window.fail = ''))
      await alert.locator('button').click()
      await page.locator('main[data-view] .lf-person').first().waitFor()
    })
    await check('local storage messages in both languages', async () => {
      for (const language of ['en', 'zh']) {
        await page.evaluate((lang) => {
          window.language(lang)
          window.fail = 'life.memory.list'
          window.failureCode = 'storage_error'
        }, language)
        await page.evaluate(() => window.emit('life.change', {}))
        const alert = page.locator('main[data-view] [role=alert]')
        await alert.filter({ hasText: language === 'zh' ? '本机存储异常' : 'Local storage error' }).waitFor()
        await page.evaluate(() => {
          window.fail = ''
          window.failureCode = ''
        })
        await alert.locator('button').click()
        await page.locator('main[data-view] .lf-person').first().waitFor()
      }
    })
    await check('rapid routes', async () => {
      await go('dream')
      await page.locator('main[data-view=dream] .lf-card').first().waitFor()
      const names = ['memory', 'connectors', 'todos', 'review', 'dream', 'chat']
      // Flush invalidations raised by the previous offline scenario before
      // counting reads across clean route switches.
      for (const name of names) await go(name)
      await page.waitForTimeout(180)
      await page.evaluate(() => (window.ipcs = []))
      for (let i = 0; i < 4; i++) for (const n of names) await go(n)
      const calls = await page.evaluate(() => window.ipcs)
      console.log({ calls })
      assert.equal(calls.length, 0)
    })
    await check('hidden contact activity reads wait for foreground after connector revocation', async () => {
      await go('chat')
      await page.evaluate(() => {
        window.ipcs = []
        window.emit('connectors.changed', {})
      })
      await page.waitForTimeout(150)
      assert.equal(
        await page.evaluate(() => window.ipcs.filter((m) => m === 'life.people.activity').length),
        0,
      )
      await go('memory')
      await page.waitForFunction(() => window.ipcs.includes('life.people.activity'))
      await page.waitForTimeout(120)
      assert.equal(
        await page.evaluate(() => window.ipcs.filter((m) => m === 'life.people.activity').length),
        1,
      )
    })
    await check('hourly activity and source heat map', async () => {
      await life.handle('event.ingest', {
        items: [{ id: 'j', title: 'Fixture', body: 'Event', at: Date.now(), source: 'jarvis' }],
      })
      await go('review')
      await page.locator('.lf-heat-grid').waitFor()
      assert.equal(await page.locator('.lf-heat-grid i').count(), 24)
      await page.screenshot({ path: path.join(root, 'screens/review.png') })
    })
    await check('compact English and light theme', async () => {
      await page.evaluate(() => {
        window.language('en')
        document.documentElement.className = 'light'
      })
      for (const name of ['memory', 'review', 'todos', 'dream', 'connectors']) {
        await go(name)
        assert.ok(
          await page
            .locator('main[data-view]>:first-child')
            .evaluate((el) => el.scrollWidth <= el.clientWidth + 2),
        )
      }
      await page.evaluate(() => window.language('zh'))
    })
    await check('phone offline retry, draft', async () => {
      await page.evaluate(() => (window.fail = 'phone.status'))
      await go('phone')
      await page.getByRole('alert').waitFor()
      await page.evaluate(() => (window.fail = ''))
      await page.getByText('重试', { exact: true }).click()
      await page.locator('main[data-view] summary').click()
      await page.locator('main[data-view] form input').first().fill('Draft')
      await page.locator('main[data-view] input[role=switch]').click()
      assert.equal(await page.locator('main[data-view] form input').first().inputValue(), 'Draft')
    })
    await check('voice offline retry, reduced motion', async () => {
      await page.evaluate(() => (window.fail = 'voice.status'))
      await go('voice')
      await page.getByRole('alert').waitFor()
      await page.evaluate(() => (window.fail = ''))
      await page.getByText('重试', { exact: true }).click()
      await page.getByTestId('voice-start').click()
      await page.emulateMedia({ reducedMotion: 'reduce' })
      assert.equal(
        await page
          .locator('.wv-active .wv-ring')
          .evaluate((el) => getComputedStyle(el, '::before').animationName),
        'none',
      )
      await page.getByTestId('voice-end').click()
    })
    await check('settings blank keeps previous, remove explicit', async () => {
      await go('settings')
      await page.locator('.agent-config summary').click()
      const input = page.locator('dialog input[type=password]')
      await input.fill('synthetic')
      await input.fill('')
      await page.locator('dialog form .primary').click()
      assert.ok(!(await page.evaluate(() => window.sent.includes('apiKey'))))
      await page.getByText('移除密钥', { exact: true }).click()
      await page.locator('dialog form .primary').click()
      assert.ok(await page.evaluate(() => window.sent.includes('apiKey')))
    })
    assert.deepEqual(errors, [])
  } catch (e) {
    await page.screenshot({ path: path.join(root, 'screens/fail.png') })
    console.error(e)
    process.exitCode = 1
  } finally {
    await browser.close()
    life.dispose()
    rmSync(profile, { recursive: true, force: true })
  }
})()
  .catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
  .finally(() => {
    if (process.exitCode || process.argv.includes('--keep')) console.error('Fixture diagnostics:', root)
    else rmSync(root, { recursive: true, force: true })
  })
