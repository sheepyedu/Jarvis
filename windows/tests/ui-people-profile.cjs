'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function peopleProfile(page, check, { root, tag }) {
  const rpc = (method, p = {}) =>
    page.evaluate(
      async ([m, p]) => {
        const response = await window.jarvis.call(m, p)
        if (response.error) throw Error(response.error)
        return response.data
      },
      [method, p],
    )
  const memory = page.getByTestId('life-memory')
  const point = memory.locator('.lf-person').first()
  const panel = memory.getByTestId('people-profile')
  const dialog = page.locator('dialog.lf-modal[open]').last()
  const button = (at, name) => at.getByRole('button', { name, exact: true })
  const submit = async () => {
    await dialog.locator('button[type=submit]').click()
    await dialog.waitFor({ state: 'hidden' })
  }
  const list = async () => (await rpc('life.memory.list', { scope: 'all', frozen: true })).items
  const enter = async () => {
    await page.locator('[data-page=memory]').click()
    await memory.locator('.lf-kind button').filter({ hasText: '人物' }).first().click()
  }
  const file = async (color) => {
    const base64 = await page.evaluate((color) => {
      const canvas = document.createElement('canvas')
      canvas.width = 320
      canvas.height = 240
      const ctx = canvas.getContext('2d')
      ctx.fillStyle = color
      ctx.fillRect(0, 0, 320, 240)
      ctx.fillStyle = '#ffffff'
      ctx.beginPath()
      ctx.arc(160, 90, 42, 0, Math.PI * 2)
      ctx.fill()
      ctx.beginPath()
      ctx.arc(160, 235, 90, Math.PI, Math.PI * 2)
      ctx.fill()
      return canvas.toDataURL().split(',')[1]
    }, color)
    await dialog
      .getByTestId('portrait-file')
      .setInputFiles({ name: 'qa-only.png', mimeType: 'image/png', buffer: Buffer.from(base64, 'base64') })
    await dialog.locator('.pp-avatar img').waitFor()
    await button(dialog, '更换头像').waitFor()
  }
  let id
  await check('人物资料 · 仅新建空白沙箱，手动距离、头像与私密设置', async () => {
    assert.equal((await rpc('bootstrap')).sandbox, true)
    assert.equal((await list()).length, 0)
    await enter()
    await memory.getByTestId('life-memory-add').click()
    await dialog.getByPlaceholder('姓名全称').fill('图形样例')
    await dialog.getByPlaceholder('人物笔记').fill('仅用于隔离测试的笔记')
    await dialog.getByLabel('私密', { exact: true }).check()
    await dialog.getByLabel('手动调整距离', { exact: true }).check()
    await dialog.locator('input[type=range]').press('End')
    await file('#437d90')
    await submit()
    await point.locator('img').waitFor()
    const [person] = await list()
    id = person.id
    assert.equal(person.isPrivate, true)
    assert.equal((await rpc('life.people.profiles'))[id].heat, 100)
    const [width, height] = await point.locator('img').evaluate(async (image) => {
      await image.decode()
      return [image.naturalWidth, image.naturalHeight]
    })
    assert.deepEqual([width, height], [192, 192])
    assert.doesNotMatch(JSON.stringify(person), /jpeg|portrait|heatOverride|data:image|qa-only/i)
  })
  await check('人物资料 · 重新加载后查看侧栏和关联记忆，取消更换保留头像', async () => {
    await page.reload()
    await page.locator('main[data-view=chat]').waitFor()
    await enter()
    await point.locator('img').waitFor()
    await memory.getByTestId('people-inspect').click()
    await panel.getByText('手动 · 100').waitFor()
    await panel.locator('img').waitFor()
    const photo = await panel.locator('img').getAttribute('src')
    await panel.screenshot({ path: path.join(root, 'screens', tag + '-profile.png') })
    await button(panel, '查看详情').click()
    await page.getByTestId('memory-detail-edit').click()
    await file('#ac643a')
    await button(dialog, '取消').click()
    await dialog.waitFor({ state: 'hidden' })
    assert.equal(await panel.locator('img').getAttribute('src'), photo)
    await button(panel, '关联新记忆').click()
    assert.equal(await dialog.getByLabel('私密', { exact: true }).isChecked(), true)
    await dialog.getByPlaceholder('标题', { exact: true }).fill('合成关联')
    await submit()
    await panel.getByText('合成关联').waitFor()
    assert.ok((await list()).find((r) => r.title === '合成关联').links.includes(id))
  })
  await check('人物资料 · 重命名及切换分组，移除头像、恢复自动和按版本删除', async () => {
    await button(panel, '重命名与分组').click()
    await dialog.getByLabel('显示名称').fill('模拟家人')
    await dialog.getByLabel('分组', { exact: true }).selectOption('family')
    await submit()
    await memory.getByRole('button', { name: '模拟家人', exact: true }).waitFor()
    if (!(await panel.isVisible())) await memory.getByTestId('people-inspect').click()
    await button(panel, '查看详情').click()
    await page.getByTestId('memory-detail-edit').click()
    await button(dialog, '移除头像').click()
    await dialog.getByLabel('手动调整距离', { exact: true }).uncheck()
    await submit()
    await point.locator('img').waitFor({ state: 'detached' })
    assert.equal((await rpc('life.people.profiles'))[id], undefined)
    assert.ok((await list()).find((r) => r.id === id).formerNames.includes('图形样例'))
    await button(panel, '删除人物').click()
    await submit()
    await panel.waitFor({ state: 'detached' })
    const remaining = await list()
    assert.equal(remaining.length, 1)
    assert.deepEqual(remaining[0].links, [])
  })
}
