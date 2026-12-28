'use strict'
// Headless local rendering using the real renderer bundle, SQLite and the
// sandbox agent. All assets and records are synthetic or from this project.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const assert = require('node:assert/strict')
const project = path.resolve(__dirname, '..')
async function test() {
  const { chromium } = require('playwright-core')
  const { createAgents } = require('../desktop/agents.cjs')
  const { createLife } = require('../desktop/life.cjs')
  const { createStore } = require('../desktop/chats.cjs')

  const { build } = await import('vite')
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'settings-ui-'))
  const output = process.env.SETTINGS_QA_OUT || path.join(root, 'screens')
  fs.mkdirSync(output, { recursive: true })
  const dist = path.join(root, 'dist')
  const store = createStore(root)
  const agents = createAgents({ root, sandbox: true })
  const life = createLife({ root, sandbox: true, agents, autoTick: false, emit: () => {} })
  let browser, voice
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
      guided: { review: true, dream: true, chat: true, memory: true, connectors: true },
    }
    const profile = { customName: 'Taylor', enabled: false, systemName: 'Anonymous' }
    const boot = {
      profile,
      build: 'Windows · R9',
      settings,
      root,
      sandbox: true,
      version: 'QA',
      systemDark: true,
      host: 'QA',
      systemTone: '#5555ee',
    }
    voice = require(project + '/desktop/voice.cjs').createVoice({
      root,
      store,
      sandbox: true,
      agents,
      emit: () => {},
      chats: {},
    })
    const phone = {
      enabled: false,
      devices: [],
      name: 'QA',
      sandbox: true,
      addresses: [],
      address: '',
      relay: '',
      pushSandbox: true,
    }
    const notify = () => page.evaluate((b) => window.fire('preferences', b), boot)
    await page.exposeFunction('invoke', async (m, p = {}) => {
      try {
        if (m === 'bootstrap') return { data: boot }
        if (m === 'preferences') {
          if (Object.hasOwn(p, 'name')) profile.customName = p.name
          Object.assign(settings, p, { name: profile.customName || profile.login || profile.systemName })
          await notify()
          return { data: settings }
        }
        if (m === 'identity.refresh' || m === 'identity.disconnect') {
          profile.enabled = m === 'identity.refresh'
          profile.login = profile.enabled ? 'fixture' : undefined
          settings.name = profile.customName || profile.login || profile.systemName
          await notify()
          return { data: profile }
        }
        if (m === 'permissions.status') return { data: { microphone: 'unknown' } }
        if (m === 'about') return { data: { versions: { electron: '45.8', os: '10.0', platform: 'win32' } } }
        if (m === 'inbox.settings') return { data: { sandbox: true, shortcut: 'missing' } }
        if (m === 'phone.status') return { data: phone }
        if (m === 'agents.remoteState') return { data: { enabled: false, simulated: true } }
        if (['agents.status', 'agents.config', 'agents.configure'].includes(m))
          return { data: await agents.handle(m.slice(7), p) }
        if (['voice.status', 'voice.speechCapabilities', 'voice.save'].includes(m))
          return { data: await voice.handle(m.slice(6), p) }

        if (m === 'connectors.records') return { data: { records: [], total: 0 } }
        if (m === 'chat.list') return { data: { items: [], running: [], boards: [] } }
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

    const app = {
      evaluate: async (fn, args) => {
        if (Array.isArray(args)) await page.setViewportSize({ width: args[0], height: args[1] })
        else await page.setViewportSize({ width: 940, height: 660 })
      },
    }
    const check = async (n, fn) => {
      console.log(n)
      try {
        await fn()
      } catch (e) {
        await page.screenshot({ path: path.join(output, 'failed.png') })
        throw e
      }
    }
    const context = { app, root: path.dirname(output), tag: 'QA' }
    await require(project + '/tests/ui-settings-parity.cjs')(page, check, context)
    await require(project + '/tests/ui-voiceprefs.cjs')(page, check, context)
    await page.setViewportSize({ width: 1160, height: 748 })
    const panel = page.locator('.j-settings')
    const tab = (key) => panel.locator('[data-settings=' + key + ']').click()
    const key = () => page.keyboard.press('Escape')

    await page.locator('[data-page=settings]').click()
    await check('Permissions · read only, no media in sandbox', async () => {
      await panel.locator('[data-qa=permissions]').click()
      const dlg = page.locator('[data-qa=permissions-sheet]')
      await dlg.getByText('请在系统设置中核对').waitFor()
      assert.equal(await dlg.locator('button:disabled').count(), 2)
      await key()
    })
    await check('Display name · explicit, reset and offline GitHub changes', async () => {
      const input = panel.locator('#sp-name')
      await input.fill('Alex')
      await input.press('Enter')
      await panel.locator('.sp-profile strong').filter({ hasText: 'Alex' }).waitFor()
      await panel.locator('.sp-profile [role=switch]').click()
      await panel.getByText(/@fixture/).waitFor()
      assert.equal(settings.name, 'Alex')
      await panel.getByLabel('恢复自动称呼').click()
      await panel.locator('.sp-profile strong').filter({ hasText: 'fixture' }).waitFor()
      await panel.locator('.sp-profile [role=switch]').click()
      await panel.locator('.sp-profile strong').filter({ hasText: 'Anonymous' }).waitFor()
    })
    await check('Appearance · visual language segments and notification toggle', async () => {
      const lang = panel.locator('[aria-label=Language]')
      const box = await lang.boundingBox()
      await page.mouse.click(box.x + box.width * 0.75, box.y + box.height * 0.5)
      await page.locator('html[lang=en]').waitFor()
      await lang.selectOption('zh')
      await page.locator('html[lang=zh]').waitFor()
      for (const tone of ['blue', 'violet', 'coral', 'jade', 'graphite', 'system']) {
        await panel.locator('[data-tone=' + tone + ']').click()
        await panel.locator('[data-tone=' + tone + '][aria-pressed=true]').waitFor()
      }
      const notify = panel.getByRole('checkbox', { name: '桌面通知', exact: true })
      await notify.click()
      await panel.locator('[data-qa=test-notification]:disabled').waitFor({ state: 'attached' })
      await notify.click()
      await panel.locator('[data-qa=test-notification]:enabled').waitFor({ state: 'attached' })
    })
    await check('Device summary · refresh after online and revoked', async () => {
      Object.assign(phone, { enabled: true, devices: [{ online: true }, { online: false }] })
      await page.evaluate(() => window.fire('phone.changed'))
      await panel.getByText(/1 \/ 2/).waitFor()
      phone.devices = []
      await page.evaluate(() => window.fire('phone.changed'))
      await panel.getByText(/添加设备，连接后/).waitFor()
      await panel.locator('.sp-devices button').first().click()
      await panel.getByTestId('phone-settings').waitFor()
      await tab('general')
    })
    await check('Account · sandbox stays offline and custom keys require approval', async () => {
      await panel.getByText('账户与额度').click()
      const dlg = page.locator('[data-qa=usage]')
      await dlg.getByText('查看 Codex 用量').waitFor()
      assert.ok(await dlg.getByText('查看 Codex 用量').isDisabled())
      await dlg.getByText('智能体接入').click()
      await panel.locator('.agent-config summary').first().click()
      const config = panel.locator('.agent-config form').first()
      await config.locator('[aria-label="API URL"]').fill('https://fixture.invalid/v1')
      await config.locator('[aria-label="API Key"]').fill('QA-only')
      const save = config.locator('button.primary')
      assert.ok(await save.isDisabled())
      await config.locator('[type=checkbox]').check()
      await config.locator('[aria-label="API URL"]').fill('https://second.invalid/v1')
      assert.ok(await save.isDisabled())
      await config.locator('[type=checkbox]').check()
      await save.click()
      await config.getByText('移除密钥', { exact: true }).waitFor()
      assert.equal(await config.locator('[aria-label="API Key"]').inputValue(), '')
      await config.locator('[aria-label="API URL"]').fill('https://third.invalid/v1')
      assert.ok(await save.isDisabled())
      await tab('general')
      await panel.getByText('账户与额度').click()
      await dlg.getByText('https://second.invalid').waitFor()
      assert.equal(await dlg.locator('button.primary').count(), 0)
      await key()
    })
    await check('Remote · explicit import, preview, edit, undo without network access', async () => {
      await tab('hosts')
      const imported = panel.locator('input[type=file]')
      const contents = [
        'Host *',
        ' User ignored',
        'Host lab',
        '  HostName sample.invalid',
        '  User qa',
        '  Port 2244',
        '  Port 2200',
        '  IdentityFile do-not-read',
        'Match all',
        '  User wrong',
        'Host missing',
        '  Port 80000',
      ].join('\n')
      await imported.setInputFiles({ name: 'config', mimeType: 'text/plain', buffer: Buffer.from(contents) })
      const list = page.locator('[data-qa=ssh-hosts] button')
      await list.waitFor()
      assert.equal(await list.count(), 1)
      await list.click()
      assert.equal(settings.hosts.length, 0)
      const form = panel.locator('.sp-hosts form')
      assert.equal(await form.locator('[name=identityFile]').inputValue(), '')
      assert.equal(await form.locator('[name=port]').inputValue(), '2244')
      await form.locator('button.primary').click()
      const saved = panel.locator('[data-qa=saved-host]')
      await saved.getByText(/qa@sample.invalid/).waitFor()
      await saved.locator('.sp-edit').click()
      await form.locator('[name=cwd]').fill('~/工作')
      await form.locator('button.primary').click()
      await saved.getByText('~/工作').waitFor()
      await saved.locator('button.ic').click()
      await saved.waitFor({ state: 'hidden' })
      await panel.getByText('撤销', { exact: true }).click()
      await saved.getByText('~/工作').waitFor()
    })
    await check('Version · build and runtime facts without implicit checks', async () => {
      await tab('general')
      await panel.locator('.sp-links button').first().click()
      await panel.getByText('QA · Windows · R9').waitFor()
      await panel.getByText('45.8').waitFor()
    })

    assert.deepEqual(errors, [])
  } finally {
    await browser?.close()
    voice?.dispose()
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
