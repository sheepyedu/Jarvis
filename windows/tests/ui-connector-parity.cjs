'use strict'
// Only sandbox sources. Do not select real folders, start a client or sign in.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async (page, check, { app, root, tag, profile }) => {
  const rpc = async (method, p = {}) => {
    const reply = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, p])
    assert.ok(!reply.error, reply.error)
    return reply.data
  }
  const region = page.locator('.cw-root')
  const builtins = region.locator('[data-qa=connector-clients]')
  const button = (key) => builtins.locator('[data-qa=client-source-' + key + ']')
  const modal = region.locator('dialog[open]')
  const search = region.locator('.cw-search input')
  const tile = (id) => region.locator('.cw-tile[data-provider="' + id + '"]')
  const tab = (label) => region.locator('.cw-toolbar .cw-seg button').filter({ hasText: label }).click()
  const shot = async (k) => {
    await page.waitForTimeout(240)
    return page.screenshot({ path: path.join(root, 'screens', tag + '-builtin-' + k + '.png') })
  }
  const close = async () => {
    await modal.locator('[data-tour=done]').click()
    await modal.waitFor({ state: 'hidden' })
  }
  const fit = async (el) =>
    assert.ok(
      await el.evaluate(
        (e) =>
          e.scrollWidth <= e.clientWidth + 1 &&
          e.getBoundingClientRect().left >= 0 &&
          e.getBoundingClientRect().right <= innerWidth + 1,
      ),
    )
  const clients = new Map([
    ['codex', '.codex'],
    ['claude', '.claude/projects'],
    ['dsh', '.dsh/sessions'],
    ['antigravity', 'conversation_summaries.db'],
  ])
  await check('内置来源 · 隔离目录起步，正在使用首页显示四项入口和设置说明', async () => {
    const boot = await rpc('bootstrap')
    assert.equal(boot.sandbox, true)
    assert.equal(path.resolve(boot.root).toLowerCase(), path.resolve(profile).toLowerCase())
    assert.deepEqual((await rpc('connectors.orbit')).items, [])
    await page.locator('[data-page=connectors]').click()
    await builtins.waitFor()
    assert.match(await builtins.innerText(), /无需下载/)
    assert.equal(await builtins.locator('.cp-client').count(), 4)
    for (const key of clients.keys()) assert.equal(await button(key).getAttribute('data-connected'), 'false')
    await fit(builtins)
    await shot('in-use')
  })
  for (const [key, suffix] of clients)
    await check('内置来源 · ' + key + ' 选择本机已有记录，可退出且未触发同步', async () => {
      await button(key).click()
      const guide = modal.locator('[data-qa=builtin-guide]')
      assert.ok((await guide.innerText()).includes(suffix))
      await modal.locator('[data-qa=choose-folder-path]').waitFor()
      assert.equal(await modal.locator('[data-qa=choose-file-path]').count(), Number(key === 'antigravity'))
      assert.equal(await modal.locator('input[type=password]').count(), 0)
      assert.equal(await modal.locator('header .cw-third').count(), 0)
      await fit(modal)
      if (key === 'antigravity') await shot('database')
      await close()
      assert.deepEqual((await rpc('connectors.orbit')).items, [])
    })
  await check('内置来源 · 客户端登录按钮直达智能体设置，关闭后返回', async () => {
    await builtins.locator('[data-qa=connector-agent-settings]').click()
    await page.locator('.j-settings').waitFor()
    assert.match(await page.locator('.j-settings .j-nav.active').innerText(), /智能体|客户端|Agents/)
    await page.keyboard.press('Escape')
    await page.locator('.j-settings').waitFor({ state: 'hidden' })
    await builtins.waitFor()
    assert.deepEqual((await rpc('connectors.orbit')).items, [])
  })
  await check('内置来源 · 可使用不重复显示，路径与分类搜索可清空', async () => {
    await tab('可使用')
    for (const k of clients.keys()) assert.equal(await tile(k).count(), 1)
    await shot('available')
    await search.fill('内置')
    for (const k of clients.keys()) await tile(k).waitFor()
    await search.fill('.dsh/sessions')
    await tile('dsh').waitFor()
    assert.equal(await tile('codex').count(), 0)
    await search.press('Escape')
    assert.equal(await search.inputValue(), '')
    await search.fill('远程')
    await tile('codex-remote').waitFor()
    assert.equal(await tile('codex').count(), 0)
    await region.locator('.cp-clear').click()
    assert.equal(await search.inputValue(), '')
    assert.ok(await search.evaluate((e) => document.activeElement === e))
  })
  await check('内置来源 · 从配置确认同步，单例不会重复添加，暂停与断开反映到卡片', async () => {
    await button('codex').click()
    await modal.locator('[data-tour=connect]').click()
    await modal.locator('header small').filter({ hasText: '已连接' }).waitFor()
    await close()
    assert.equal(await tile('codex').count(), 0)
    await tab('正在使用')
    await button('codex').filter({ hasText: '正在使用' }).waitFor()
    await region.locator('.cw-account[data-provider=codex] [role=switch]').click()
    await button('codex').filter({ hasText: '已暂停' }).waitFor()
    await button('codex').click()
    assert.ok(await modal.locator('[data-tour=connect]').isDisabled())
    await modal.getByRole('button', { name: '断开连接', exact: true }).click()
    await modal.getByRole('button', { name: '确认移除', exact: true }).click()
    await modal.waitFor({ state: 'hidden' })
    await button('codex').filter({ hasText: '选择目录' }).waitFor()
    assert.deepEqual((await rpc('connectors.orbit')).items, [])
  })
  await check('内置来源 · 小窗英文和浅色不超宽，刷新状态不触发同步', async () => {
    await app.evaluate(({ BrowserWindow }) =>
      BrowserWindow.getAllWindows()[0].setBounds({ width: 920, height: 640 }),
    )
    await rpc('preferences', { lang: 'en', theme: 'light' })
    await builtins.filter({ hasText: 'No download' }).waitFor()
    await region.locator('[title="Refresh status"]').click()
    await fit(region)
    await fit(builtins)
    await shot('english')
    assert.deepEqual((await rpc('connectors.orbit')).items, [])
  })
}
