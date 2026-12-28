'use strict'
// Launch without the QA switch in a disposable user-data directory. Do not connect
// an account, request microphone access, or talk to any external application.
const { _electron } = require('playwright-core')
const path = require('node:path'),
  fs = require('node:fs'),
  assert = require('node:assert/strict')
const root = path.resolve(process.env.JARVIS_QA)
const profile = fs.mkdtempSync(path.join(root, 'profiles', 'production-'))
const data = path.join(profile, '用户数据 Jarvis')
const exe = path.join(root, process.env.JARVIS_BUILD, 'Jarvis.exe')
const results = []
async function step(name, fn) {
  const at = Date.now()
  try {
    await fn()
    results.push({ name, ok: true, ms: Date.now() - at })
  } catch (e) {
    results.push({ name, ok: false, error: String(e.message) })
    throw e
  }
}
const env = { ...process.env }
for (const k of [
  'ELECTRON_RUN_AS_NODE',
  'NODE_PATH',
  'JARVIS_PYTHON',
  'JARVIS_SERVICE',
  'JARVIS_OFFLINE_CLAUDE',
  'JARVIS_OFFLINE_CODEX',
  'JARVIS_AGENT_FIXTURE',
])
  delete env[k]
for (const k of ['TEMP', 'TMP', 'APPDATA', 'LOCALAPPDATA', 'USERPROFILE', 'HOME']) {
  env[k] = path.join(profile, k)
  fs.mkdirSync(env[k], { recursive: true })
}
// Optional second launch variant with a complete disposable Roaming
// hierarchy. Never put a shortcut in the signed-in user's Start menu.
const shellFixture = process.argv.includes('--check-shortcut')
if (shellFixture) {
  env.APPDATA = path.join(env.USERPROFILE, 'AppData', 'Roaming')
  env.LOCALAPPDATA = path.join(env.USERPROFILE, 'AppData', 'Local')
  for (const dir of [env.APPDATA, env.LOCALAPPDATA]) fs.mkdirSync(dir, { recursive: true })
}
env.PATH = process.env.SystemRoot + '\\System32;' + process.env.SystemRoot
let app, page
async function launch() {
  app = await _electron.launch({
    executablePath: exe,
    cwd: root,
    env,
    args: ['--user-data-dir=' + data, '--no-first-run'],
    timeout: 25000,
  })
  page = await app.firstWindow({ timeout: 12000 })
  await page.waitForSelector('.j-app', { timeout: 8000 })
  const b = await page.evaluate(async () => (await window.jarvis.call('bootstrap', {})).data)
  assert.equal(b.sandbox, false)
  assert.equal(path.resolve(b.root).toLowerCase(), path.join(data, 'Local').toLowerCase())
  return b
}
async function run() {
  await step('正式入口 · 隔离应用目录、无 QA 开关、无外部 Node 和 Python', async () => {
    const b = await launch()
    assert.equal(b.settings.theme, 'dark')
    const state = await page.evaluate(async () => (await window.jarvis.call('inbox.settings', {})).data)
    assert.ok(!state.sandbox)
    assert.ok(['unavailable', 'conflict', 'missing', 'moved', 'ready'].includes(state.shortcut))
    console.log('Start menu status:', state.shortcut)
    if (shellFixture) {
      const inside = await app.evaluate(({ app }, root) => {
        try {
          return app.getPath('appData').toLowerCase() === root.toLowerCase()
        } catch {
          return false
        }
      }, env.APPDATA)
      assert.equal(inside, true, 'refusing to touch outside test AppData')
      assert.equal(state.shortcut, 'missing')
      const reply = await page.evaluate(() => window.jarvis.call('inbox.install', {}))
      assert.equal(reply.data, 'ready')
      assert.ok(
        fs.existsSync(path.join(env.APPDATA, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Jarvis.lnk')),
      )
      console.log('Verified isolated Start menu shortcut')
    }
  })
  await step('正式入口 · 原生窗口和隔离渲染环境', async () => {
    const prefs = await app.evaluate(({ BrowserWindow }) => {
      const { sandbox, contextIsolation, nodeIntegration } =
        BrowserWindow.getAllWindows()[0].webContents.getLastWebPreferences()
      return { sandbox, contextIsolation, nodeIntegration }
    })
    assert.deepEqual(prefs, { sandbox: true, contextIsolation: true, nodeIntegration: false })
    assert.equal(await page.evaluate(() => typeof window.require), 'undefined')
  })
  await step('正式入口 · 保存英文偏好并验证内置连接器入口', async () => {
    await page.evaluate(() =>
      window.jarvis.call('preferences', { lang: 'en', guided: { chat: true, connectors: true } }),
    )
    await page.locator('[data-page=connectors]').click()
    await page.waitForSelector('.cw-jarvis', { timeout: 5000 })
  })
  await step('正式入口 · 关闭到托盘，运行第二实例唤回原窗口', async () => {
    await page.locator('.winbar button[aria-label=close]').click()
    const inspect = () =>
      app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().filter((w) => w.isVisible()).length)
    for (let n = 0; n < 80 && (await inspect()); n++) await new Promise((r) => setTimeout(r, 50))
    assert.equal(await inspect(), 0)
    const child = require('node:child_process').spawn(exe, ['--user-data-dir=' + data], {
      env,
      cwd: root,
      stdio: 'ignore',
      windowsHide: true,
    })
    const ended = new Promise((resolve, reject) => {
      child.once('exit', resolve)
      child.once('error', reject)
    })
    for (let n = 0; n < 120 && !(await inspect()); n++) await new Promise((r) => setTimeout(r, 50))
    if (!(await inspect())) {
      child.kill()
      throw Error('Second instance did not restore window')
    }
    assert.equal(await inspect(), 1)
    await ended
  })
  await step('正式入口 · 完整退出并重新启动，设置保留', async () => {
    await app.close()
    app = null
    const b = await launch()
    assert.equal(b.settings.lang, 'en')
    assert.equal(b.settings.guided.chat, true)
  })
}
run()
  .catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
  .finally(async () => {
    if (app) await app.close()
    const file = path.join(root, 'logs', process.argv[2] + '.json')
    fs.writeFileSync(file, JSON.stringify({ tests: results, errors: [] }, null, 2))
    console.log(results.length, results.filter((e) => !e.ok).length)
  })
