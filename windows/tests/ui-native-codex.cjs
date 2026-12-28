'use strict'
// The CLI is real, the account and Responses or Messages services are
// disposable. No QA flag and no reads or writes to an existing Jarvis profile.
const { _electron } = require('playwright-core')
const fs = require('node:fs'),
  path = require('node:path')
const { once } = require('node:events')
const assert = require('node:assert/strict')
const { loopback, start, configure } = require('./native-codec.cjs')
const messages = require('./native-messages.cjs')
const client = process.argv[3] || 'codex'
assert.ok(['codex', 'claude'].includes(client))
const claude = client === 'claude'
const [first, reply, second, last] = claude
  ? ['NATIVE_FIRST', 'REPLY_FIRST', 'NATIVE_SECOND', 'REPLY_SECOND']
  : ['NATIVE_INPUT_1', 'NATIVE_REPLY_1', 'NATIVE_INPUT_2', 'NATIVE_REPLY_2']
const bin = claude ? process.env.JARVIS_OFFLINE_CLAUDE_NATIVE : process.env.JARVIS_OFFLINE_CODEX,
  root = process.env.JARVIS_QA
const tag = process.argv[2]
assert(process.platform === 'win32' && path.isAbsolute(root) && /^[a-z0-9-]+$/i.test(tag))
const exe = path.join(root, process.env.JARVIS_BUILD, 'Jarvis.exe')
for (const file of [exe, bin])
  assert(
    !path.relative(root, fs.realpathSync(file)).startsWith('..') &&
      !path.isAbsolute(path.relative(root, fs.realpathSync(file))),
  )
const dir = fs.mkdtempSync(path.join(root, 'profiles', 'CLI-'))
const profile = path.join(dir, 'profile'),
  work = path.join(dir, '项目 Native'),
  data = path.join(dir, 'Jarvis')
for (const p of [profile, work, data]) fs.mkdirSync(p)
const env = {
  HOME: profile,
  USERPROFILE: profile,
  APPDATA: profile,
  LOCALAPPDATA: profile,
  ...(claude ? { CLAUDE_CONFIG_DIR: profile } : { CODEX_HOME: profile }),
  HOMEDRIVE: path.parse(profile).root.slice(0, 2),
  HOMEPATH: profile.slice(2),
  TMP: dir,
  TEMP: dir,
  TMPDIR: dir,
  HTTP_PROXY: 'http://127.0.0.1:1',
  HTTPS_PROXY: 'http://127.0.0.1:1',
  NO_PROXY: '127.0.0.1,localhost',
  PATH: [path.dirname(bin), process.env.SystemRoot, path.join(process.env.SystemRoot, 'System32')].join(';'),
}
for (const [k, v] of Object.entries(process.env))
  if (/^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE|LANG|LC_ALL|TZ)$/i.test(k))
    env[k] = v
const calls = [],
  errors = [],
  tests = []
const server = claude ? messages.mock(calls, errors) : loopback(calls)
let app, page, owner, selected
async function check(name, fn) {
  const at = Date.now()
  try {
    await fn()
    tests.push({ name, ms: Date.now() - at, ok: true })
  } catch (e) {
    tests.push({ name, ms: Date.now() - at, ok: false })
    throw e
  }
}
const ui = (name) => page.locator('[data-qa="' + name + '"]')
async function launch() {
  app = await _electron.launch({
    executablePath: exe,
    cwd: dir,
    env,
    args: ['--user-data-dir=' + data, '--no-first-run'],
    timeout: 25000,
  })
  page = await app.firstWindow()
  page.setDefaultTimeout(12000)
  page.on('pageerror', (e) => errors.push(e.name))
  await page.waitForSelector('.j-app')
  const b = await page.evaluate(async () => (await window.jarvis.call('bootstrap', {})).data)
  assert.equal(b.sandbox, false)
  assert.equal(path.resolve(b.root).toLowerCase(), path.join(data, 'Local').toLowerCase())
  await page.evaluate(() => window.jarvis.call('preferences', { guided: { chat: true, work: true } }))
  await page.locator('[data-page=work]').click()
  const pane = page.locator('.pane.focused')
  await pane.locator('textarea[aria-label=Message]').waitFor()
  const current = await pane.getAttribute('data-work-id')
  if (owner) assert.equal(current, owner)
  owner = current
}
async function native() {
  await page.locator('.pane.focused [data-nav=desktop]').click()
  if (claude) await page.getByLabel('Desktop client', { exact: true }).selectOption('claude')
  await ui('desktop-native').click()
  await ui('native-session').first().waitFor()
  assert.equal(await ui('native-session').count(), 1)
  await ui('native-session').click()
  await ui('native-input').waitFor()
  const titles = await page.evaluate(
    async (context) => (await window.jarvis.call('native.list', context)).data.items,
    { chatId: owner, agent: client, sourceAgent: 'codex', cwd: '' },
  )
  if (selected) assert.equal(titles[0].id, selected)
  selected = titles[0].id
}
async function run() {
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  if (claude) {
    const settings = messages.config(server)
    fs.writeFileSync(path.join(profile, 'settings.json'), JSON.stringify({ env: settings }))
  } else configure(profile, server)
  await check('实机 CLI · 在临时配置创建原生会话并退出首进程', async () => {
    if (claude) {
      const execFile = require('node:util').promisify(require('node:child_process').execFile)
      const cli = await execFile(
        bin,
        ['--print', '--permission-mode', 'plan', '--output-format', 'json', first],
        { cwd: work, env: { ...env, ...messages.config(server) }, timeout: 30000, windowsHide: true },
      )
      assert.equal(JSON.parse(cli.stdout).result, reply)
    } else assert.ok(await start(work, env))
    assert.equal(calls.length, 1)
  })
  await check('普通启动 · 未传 QA 开关，打开工作区并在原聊天保留草稿', async () => {
    await launch()
    await page.locator('.pane.focused textarea[aria-label=Message]').fill('INTERNAL_ONLY')
  })
  await check('Desktop · 从真实磁盘选择历史、阅读首轮，核对所选原目录', async () => {
    await native()
    const log = ui('native-log')
    await log.getByText(reply, { exact: true }).first().waitFor()
    assert.ok((await log.innerText()).includes(first))
    assert.equal(calls.length, 1)
  })
  await check('Desktop · 取消不发送，确认后仅向原生会话发送一次', async () => {
    await ui('native-input').fill(second)
    await ui('native-send').click()
    assert.match(await ui('native-confirmation').innerText(), /项目 Native/)
    await ui('native-cancel').click()
    assert.equal(calls.length, 1)
    await ui('native-send').click()
    await ui('native-confirm').click()
    await page.locator('[data-turn=done]').waitFor({ timeout: 26000 })
    await ui('native-log').getByText(last, { exact: true }).first().waitFor()
    assert.equal(calls.length, 2)
    assert.deepEqual(
      calls[1],
      claude
        ? { first: true, second: true, prior: true }
        : { first: true, second: true, previous: true, leak: false },
    )
  })
  await check('完整退出重开 · 原生四条记录各一次，Work 历史未注入', async () => {
    await app.close()
    app = null
    await launch()
    await native()
    const text = await ui('native-log').innerText()
    for (const s of [first, reply, second, last]) assert.equal(text.split(s).length, 2, s)
    const entries = await page.evaluate(
      async (id) => (await window.jarvis.call('chat.history', { id })).data,
      owner,
    )
    assert.equal(entries.length, 0)
    assert.equal(calls.length, 2)
    await page.screenshot({ path: path.join(root, 'screens', tag + '-resume.png') })
    assert.deepEqual(errors, [])
  })
}
run()
  .catch(async (e) => {
    console.error(e.stack?.slice(0, 490))
    process.exitCode = 1
    await page?.screenshot({ path: path.join(root, 'screens', tag + '-fail.png') }).catch(() => {})
  })
  .finally(async () => {
    if (app) await app.close()
    server.closeAllConnections()
    server.close()
    fs.writeFileSync(path.join(root, 'logs', tag + '.json'), JSON.stringify({ tests, errors, calls }))
    console.log(tests.length, tests.filter((t) => !t.ok).length, 'failures', calls.length, 'requests')
  })
