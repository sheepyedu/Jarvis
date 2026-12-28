'use strict'
const path = require('node:path'),
  fs = require('node:fs'),
  assert = require('node:assert/strict')
const { _electron } = require('playwright-core')
const root = path.resolve(process.env.JARVIS_QA || 'C:\\JarvisQA')
const tag = process.argv[2] || 'baseline'
const suite = process.argv[3] || 'baseline'
assert(/^[\w-]+$/.test(tag) && /^[\w-]+$/.test(suite))
const out = path.join(root, 'logs', tag),
  profile = path.join(root, 'profiles', (suite === 'history' ? 'UI-QA-' : '') + tag + '-' + Date.now())
let initialized = false
const events = [],
  errors = []
fs.mkdirSync(profile, { recursive: true })
if (suite === 'history')
  require('./fixture.cjs').seed(profile, path.join(root, process.env.JARVIS_BUILD || 'app'))
const record = (obj) => {
  events.push(obj)
  fs.appendFileSync(out + '.jsonl', JSON.stringify(obj) + '\n')
}
async function check(name, fn) {
  const start = Date.now()
  try {
    await fn()
    record({ name, ok: true, ms: Date.now() - start })
  } catch (e) {
    record({ name, ok: false, ms: Date.now() - start, error: e.stack || String(e) })
    throw e
  }
}
async function nav(page) {
  const values = []
  for (let round = 0; round < 7; round++) {
    for (const p of ['memory', 'connectors', 'work', 'chat', 'todos', 'review', 'dream', 'chat']) {
      const route =
        '[' + (['todos', 'review', 'dream'].includes(p) ? 'data-nav' : 'data-page') + '=' + p + ']'
      const key = {
        memory: '.lf-page .lf-shell',
        connectors: '.cw-jarvis',
        work: '.j-composer',
        chat: '.j-hello',
        todos: '.lf-page .lf-shell',
        review: '.lf-page .lf-shell',
        dream: '.lf-page .lf-shell',
      }[p]
      await check('nav ' + round + ' ' + p, async () => {
        const ms = await page.evaluate(
          async ({ route, key, p }) => {
            const t = performance.now()
            document.querySelector(route).click()
            return new Promise((resolve, reject) => {
              function ready() {
                if (performance.now() - t > 5000) return reject(Error('Page timeout ' + p))
                const target = document.querySelector('main[data-view="' + p + '"] ' + key)
                if (target?.getBoundingClientRect().height > 0)
                  return requestAnimationFrame(() => resolve(performance.now() - t))
                requestAnimationFrame(ready)
              }
              requestAnimationFrame(ready)
            })
          },
          { route, key, p },
        )
        values.push({ p, ms, round })
      })
    }
  }
  fs.writeFileSync(out + '-perf.json', JSON.stringify(values))
  const report = {}
  for (const p of new Set(values.map((v) => v.p))) {
    const times = values
      .filter((v) => v.p === p)
      .map((v) => v.ms)
      .sort((a, b) => a - b)
    report[p] = { median: times[times.length >> 1], max: times.at(-1) }
  }
  console.log(report)
}
;(async () => {
  const env = { ...process.env }
  delete env.ELECTRON_RUN_AS_NODE
  env.TEMP = env.TMP = path.join(root, 'temp')
  env.LOCALAPPDATA = path.join(profile, 'local')
  env.APPDATA = path.join(profile, 'roaming')
  for (const k of ['LOCALAPPDATA', 'APPDATA']) fs.mkdirSync(env[k], { recursive: true })
  const app = await _electron.launch({
    executablePath: path.join(root, process.env.JARVIS_BUILD || 'app', 'Jarvis.exe'),
    cwd: root,
    env,
    args: [
      '--jarvis-qa',
      '--qa-root=' + profile,
      '--disable-gpu',
      '--disable-background-timer-throttling',
      '--disable-renderer-backgrounding',
      '--no-first-run',
    ],
    timeout: 24000,
  })
  const page = await app.firstWindow({ timeout: 13000 })
  page.on('pageerror', (e) => errors.push(e.stack))
  page.on('console', (msg) => {
    if (msg.type() === 'error') errors.push(msg.text().slice(0, 300))
  })
  page.setDefaultTimeout(4200)
  try {
    await page.waitForSelector('.j-app main[data-view=chat] .j-hello [aria-label="Ask Jarvis"]')
    const boot = await page.evaluate(() => window.jarvis.call('bootstrap', {}))
    assert.equal(boot.data.sandbox, true)
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width: 1366, height: 862 }),
    )
    if (suite !== 'guide')
      await page.evaluate(() =>
        window.jarvis.call('preferences', {
          guided: {
            chat: true,
            memory: true,
            work: true,
            todos: true,
            review: true,
            dream: true,
            connectors: true,
          },
        }),
      )
    await page.screenshot({ path: path.join(root, 'screens', tag + '-home.png') })
    initialized = true
    if (suite === 'baseline') await nav(page)
    else await require('./ui-' + (suite === 'aurora-empty' ? 'aurora' : suite) + '.cjs')(page, check, { root, tag, profile, app })
    assert.deepEqual(errors, [])
  } catch (e) {
    if (!events.some((r) => !r.ok))
      record({
        name: initialized ? 'Uncaught UI error' : 'Application startup',
        ok: false,
        error: String(e.stack || e),
      })
    await page.screenshot({ path: path.join(root, 'screens', tag + '-fail.png') }).catch(() => {})
    console.error(e.stack)
    process.exitCode = 1
  } finally {
    fs.writeFileSync(out + '.json', JSON.stringify({ tag, suite, tests: events, errors }, null, 2))
    console.log(tag, events.length, events.filter((v) => !v.ok).length, 'failures', errors.slice(0, 4))
    await app.close()
  }
})().catch((e) => {
  record({ name: 'Application launch', ok: false, error: String(e.stack || e) })
  fs.writeFileSync(out + '.json', JSON.stringify({ tag, suite, tests: events, errors }, null, 2))
  console.error(e.stack)
  process.exitCode = 1
})
