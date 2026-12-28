'use strict'
// Disposable QA only. The selected test name is a reserved, invalid domain.
// Neither the fixture nor the installer tests ever invoke OpenSSH or a daemon.
const path = require('node:path')
const fs = require('node:fs')
const assert = require('node:assert/strict')
module.exports = async function remoteSuite(page, check, { root, profile, tag, app }) {
  const settings = page.locator('[data-page=settings]'),
    hosts = page.locator('[data-settings=hosts]')
  const pageHosts = page.locator('.j-config')
  const saved = page.locator('[data-qa=saved-host]')
  const service = page.locator('[data-qa=remote-service]')
  const status = page.locator('[data-qa=remote-status]')
  const confirm = page.locator('[data-qa=remote-confirm]')
  const install = page.locator('[data-qa=remote-install]')
  const inspect = page.locator('[data-qa=remote-check]')
  const overlay = page.locator('dialog[open]').last()
  const pane = page.locator('main[data-view=work] .pane.focused')
  const statusBar = pane.locator('.j-status')
  const editor = pane.locator('textarea[aria-label=Message]')
  const modes = pane.locator('[data-tour=workModes]')
  const term = pane.locator('.j-term')
  const out = term.locator('.xterm-rows')
  const end = pane.locator('[data-qa=remote-end]')
  const reconnect = term.locator('button').filter({ hasText: /重新连接|Reconnect/ })
  const screenshot = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  const escape = () => page.keyboard.press('Escape')
  const host = 'qa.invalid',
    cwd = '~/远端项目 Test Project'
  await check('SSH · verify private QA profile before any action', async () => {
    const { data } = await page.evaluate(() => window.jarvis.call('bootstrap', {}))
    assert.equal(data.sandbox, true)
    assert.equal(path.resolve(data.root).toLowerCase(), path.resolve(profile).toLowerCase())
    assert.deepEqual(data.settings.hosts, [])
  })
  await check('SSH · production package resource manifest under a Unicode path with spaces', async () => {
    const resources = await app.evaluate(() => process.resourcesPath)
    const desktop = path.join(resources, 'app', 'desktop')
    const stage = path.join(profile, '安装目录 QA', 'Jarvis Windows', 'resources')
    const target = path.join(stage, 'app', 'desktop')
    fs.mkdirSync(target, { recursive: true })
    try {
      const folder = path.join(resources, 'service', 'JarvisRemote')
      const staged = path.join(stage, 'service', 'JarvisRemote')
      assert.deepEqual(fs.readdirSync(folder).sort(), [
        'codex_reader.py',
        'deploy.py',
        'jarvis_remote_daemon.py',
        'peer_mcp.py',
      ])
      fs.cpSync(folder, staged, { recursive: true })
      for (const f of [
        'terminal.cjs',
        'agents-platform.cjs',
        'agents-config.cjs',
        'agents-forms.cjs',
        'agents-remote.cjs',
      ])
        fs.copyFileSync(path.join(desktop, f), path.join(target, f))
      const { bundle } = require(path.join(target, 'agents-remote.cjs'))
      const a = bundle(path.join(resources, 'service')),
        b = bundle(path.join(stage, 'service'))
      assert.deepEqual(a.manifest, b.manifest)
      assert.equal(Object.keys(a.manifest).length, 4)
    } finally {
      await fs.promises.rm(stage, { recursive: true, force: true, maxRetries: 8, retryDelay: 50 })
    }
  })
  await check('SSH · register one simulated host with a multi-word Unicode cwd', async () => {
    await settings.click()
    await hosts.click()
    const form = pageHosts.locator('form')
    for (const [name, value] of Object.entries({ host, user: 'fixture', port: '2233', cwd }))
      await form.locator('input[name=' + name + ']').fill(value)
    await form.locator('button.primary').click()
    await saved.waitFor()
    assert.equal(await saved.count(), 1)
    assert.ok((await saved.innerText()).includes(cwd))
    assert.ok(await pageHosts.evaluate((e) => e.scrollWidth <= e.clientWidth + 2))
    await screenshot('saved')
  })
  await check('SSH · no implicit install, no external access in QA', async () => {
    await service.click()
    await overlay.getByText(/隔离测试只模拟|QA uses a simulated/).waitFor()
    await status.filter({ hasText: /未关联|Not linked/ }).waitFor()
    await inspect.click()
    await overlay
      .getByRole('alert')
      .filter({ hasText: /尚未安装|not installed/ })
      .waitFor()
    await status.filter({ hasText: /未关联|Not linked/ }).waitFor()
  })
  await check('SSH · cancel installation without changing service state', async () => {
    await install.click()
    await confirm.waitFor()
    assert.ok((await overlay.innerText()).includes(cwd))
    await overlay.getByRole('button', { name: /取消|Cancel/ }).click()
    await status.filter({ hasText: /未关联|Not linked/ }).waitFor()
  })
  await check('SSH · explicitly install the QA fixture and verify status', async () => {
    await install.click()
    await confirm.click()
    await status.filter({ hasText: 'QA' }).waitFor()
    assert.equal(await overlay.locator('[role=alert]').count(), 0)
    await inspect.click()
    await status.filter({ hasText: /0 个活动终端|0 active terminals/ }).waitFor()
    await screenshot('service')
    await escape()
    await status.waitFor({ state: 'hidden' })
    await escape()
  })
  await check('Work · choose simulated remote host, verify absent local grants', async () => {
    await page.locator('[data-page=work]').click()
    await editor.waitFor()
    await statusBar.locator('button').first().click()
    await overlay.locator('.j-option').filter({ hasText: host }).click()
    await statusBar.filter({ hasText: host }).waitFor()
    assert.ok((await statusBar.innerText()).includes(cwd))
    const memory = pane.locator('[data-tour=scope]')
    assert.ok(await memory.isDisabled())
    assert.match(await memory.innerText(), /不使用记忆|No memory/)
    assert.equal(await modes.locator('[data-nav=desktop]').count(), 0)
    assert.equal(await pane.locator('[aria-label=Agent] option[value=dsh]').count(), 0)
    assert.equal(await pane.locator('[title=添加附件],[title="Add files"]').count(), 0)
    await screenshot('work')
  })
  await check('Work · simulated remote Codex reply', async () => {
    await editor.fill('Synthetic remote request')
    await editor.press('Enter')
    await pane.locator('article.bot').filter({ hasText: '已收到。Synthetic remote request' }).waitFor()
  })
  await check('PTY · open scoped remote terminal and receive output', async () => {
    await modes.locator('[data-nav=cli]').click()
    await end.waitFor()
    await out.filter({ hasText: 'Jarvis remote QA terminal' }).waitFor()
    await out.filter({ hasText: 'exec codex' }).waitFor()
    await term.locator('.xterm-screen').click()
    await page.keyboard.type('persist123')
    await page.keyboard.press('Enter')
    await out.filter({ hasText: 'persist123' }).waitFor()
    await screenshot('connected')
  })
  await check('PTY · reconnect restores prior output exactly once', async () => {
    await reconnect.click()
    await end.waitFor()
    await term
      .locator('small')
      .filter({ hasText: /已恢复远端终端|session resumed/ })
      .waitFor()
    await out.filter({ hasText: 'persist123' }).waitFor()
    assert.equal((await out.innerText()).split('persist123').length, 2)
  })
  await check('PTY · new terminal size retains the active binding', async () => {
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 1040, height: 730 }),
    )
    await term.locator('.xterm-screen').click()
    await page.keyboard.type('resize-pass')
    await page.keyboard.press('Enter')
    await out.filter({ hasText: 'resize-pass' }).waitFor()
    await screenshot('resumed')
  })
  await check('PTY · cancel end terminal, retain existing shell', async () => {
    await end.click()
    await overlay.locator('button.danger').waitFor()
    await escape()
    await end.waitFor()
    assert.ok((await out.innerText()).includes('persist123'))
  })
  await check('PTY · explicit termination and fresh start do not replay old output', async () => {
    await end.click()
    await overlay.locator('button.danger').click()
    await end.waitFor({ state: 'hidden' })
    await term
      .locator('small')
      .filter({ hasText: /已结束|Exited/ })
      .waitFor()
    await reconnect.click()
    await end.waitFor()
    await out.filter({ hasText: 'Jarvis remote QA terminal' }).waitFor()
    assert.ok(!(await out.innerText()).includes('persist123'))
    await end.click()
    await overlay.locator('button.danger').click()
    await end.waitFor({ state: 'hidden' })
  })
  await check('Work · /clear preserves the full SSH identity and access isolation', async () => {
    await modes.locator('[data-nav=chat]').click()
    const old = await page.locator('[data-tab].picked').getAttribute('data-tab')
    await editor.fill('/clear')
    await editor.press('Enter')
    await page.locator('[data-tab].picked:not([data-tab="' + old + '"])').waitFor()
    await statusBar.getByText('fixture@qa.invalid:2233').waitFor()
    assert.ok((await statusBar.innerText()).includes(cwd))
    assert.ok(await pane.locator('[data-tour=scope]').isDisabled())
    assert.equal(await pane.locator('article').count(), 0)
  })
  await check('SSH · disable service and remove QA-only host', async () => {
    await settings.click()
    await hosts.click()
    await service.click()
    await page.locator('[data-qa=remote-disable]').click()
    await confirm.click()
    await status.filter({ hasText: /未关联|Not linked/ }).waitFor()
    await escape()
    await saved.locator('button.ic').click()
    await saved.waitFor({ state: 'hidden' })
    await escape()
  })
}
