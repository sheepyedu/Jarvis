'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')

// This suite requires its own empty QA profile. It only uses sandbox accounts.
module.exports = async function peopleImport(page, check, { root, tag }) {
  const rpc = (m, p = {}) =>
    page.evaluate(
      async ([m, p]) => {
        const result = await window.jarvis.call(m, p)
        if (result.error) throw Error(result.error)
        return result.data
      },
      [m, p],
    )
  const memory = page.getByTestId('life-memory')
  const tools = memory.getByTestId('people-tools')
  const dialog = page.getByTestId('people-import')
  // Only capture the dialog after the fresh sandbox and sample accounts
  // have been verified. Do not capture the surrounding desktop or profile.
  const shot = (name) =>
    dialog.screenshot({ path: path.join(root, 'screens', tag + '-people-' + name + '.png') })
  const open = async () => {
    await tools.getByTestId('people-import-open').click()
    await dialog.waitFor()
  }
  const close = async () => {
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'hidden' })
  }
  const list = () => rpc('life.memory.list', { scope: 'all', frozen: true })
  const choice = dialog.locator('label.pi-person')
  const submit = dialog.locator('button[type=submit]')
  let a, b
  await check('人物导入 · 独立 QA 空账户、禁用状态和入口', async () => {
    assert.equal((await rpc('bootstrap')).sandbox, true)
    assert.equal((await list()).total, 0)
    assert.equal((await rpc('connectors.list')).accounts.filter((r) => r.source === 'feishu').length, 0)
    await page.locator('[data-page=memory]').click()
    await memory.locator('.lf-kind button').filter({ hasText: '人物' }).first().click()
    await open()
    await dialog.getByText('请先在连接器中启用并同步飞书').waitFor()
    assert.ok(await submit.isDisabled())
    await shot('empty')
    await close()
  })
  await check('人物导入 · 仅私聊、跨账号清除选择、搜索与取消', async () => {
    a = await rpc('connectors.connect', { source: 'feishu', label: 'QA A', interval: 0 })
    b = await rpc('connectors.connect', { source: 'feishu', label: 'QA B', interval: 0 })
    await tools.getByRole('button', { name: /家人/ }).click()
    await open()
    await choice.nth(1).waitFor()
    assert.equal(await choice.count(), 2)
    await dialog.getByLabel('飞书账号').selectOption(a.id)
    await choice.nth(1).waitFor()
    await dialog.getByPlaceholder('搜索姓名').fill('本周')
    assert.equal(await choice.count(), 1)
    await choice.first().locator('input').check()
    assert.ok(await submit.isEnabled())
    await shot('selected')
    await dialog.getByLabel('飞书账号').selectOption(b.id)
    await choice.nth(1).waitFor()
    assert.ok(await submit.isDisabled())
    assert.equal(await dialog.getByPlaceholder('搜索姓名').inputValue(), '')
    await close()
    assert.equal((await list()).total, 0)
  })
  await check('人物导入 · 私密家人、重新打开去重、近期计数与停用', async () => {
    await open()
    await dialog.getByLabel('飞书账号').selectOption(a.id)
    await choice.nth(1).waitFor()
    await choice.filter({ hasText: '本周' }).locator('input').check()
    await submit.click()
    await dialog.waitFor({ state: 'hidden' })
    const rows = await list()
    assert.equal(rows.total, 1)
    const person = rows.items[0]
    assert.equal(person.peopleGroup, 'family')
    assert.equal(person.isPrivate, true)
    assert.equal(person.body, '')
    assert.equal((await rpc('life.memory.list', { scope: 'combined' })).total, 0)
    const point = memory.locator('.lf-person .pi-activity')
    await point.waitFor()
    assert.equal(await point.innerText(), '1')
    await open()
    await dialog.getByLabel('飞书账号').selectOption(a.id)
    await choice.filter({ hasText: '已导入' }).waitFor()
    assert.ok(await choice.filter({ hasText: '已导入' }).locator('input').isDisabled())
    assert.ok(await submit.isDisabled())
    await shot('imported')
    await rpc('connectors.update', { id: a.id, enabled: false })
    await dialog.getByText('原账号已停用，请重新选择。').waitFor()
    assert.equal(await choice.count(), 0)
    await close()
    await point.waitFor({ state: 'hidden' })
    await rpc('connectors.update', { id: a.id, enabled: true })
    await rpc('connectors.sync', { id: a.id })
    await point.waitFor()
    await rpc('connectors.disconnect', { id: a.id })
    await rpc('connectors.disconnect', { id: b.id })
    await point.waitFor({ state: 'hidden' })
    assert.equal((await list()).total, 1)
  })
}
