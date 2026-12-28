'use strict'
// Only read and edit the disposable QA preferences. Never start a call or install models.
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function voicePrefs(page, check, { root, tag, app }) {
  const section = page.getByTestId('voice-preferences')
  const tab = (key) => page.locator('[data-settings="' + key + '"]').click()
  const prefs = async () => {
    await page.locator('[data-page=settings]').click()
    await tab('voice')
    await section.waitFor()
  }
  const close = async () => {
    await page.keyboard.press('Escape')
    await page.locator('dialog[open]').waitFor({ state: 'hidden' })
  }
  const rpc = async (m) => {
    const r = await page.evaluate((m) => window.jarvis.call(m, {}), m)
    if (r.error) throw Error(r.error)
    return r.data
  }
  const engine = section.getByLabel('语音引擎', { exact: true })
  const save = section.getByRole('button', { name: '保存设置', exact: true })
  const revert = section.getByRole('button', { name: '撤销更改', exact: true })
  const saveAndRead = async () => {
    await save.click()
    await section.getByTestId('voice-save-status').filter({ hasText: '已保存' }).waitFor()
    const result = await rpc('voice.status')
    assert.ok(!result.active && !result.installing)
    return result
  }
  const fit = async () => {
    assert.ok(await section.evaluate((el) => el.scrollWidth <= el.clientWidth + 2))
    assert.ok(await page.locator('.j-config').evaluate((el) => el.scrollWidth <= el.clientWidth + 2))
  }
  const shot = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  let original, count
  await check('语音设置 · 未建立会话即可独立进入，禁止启动话筒', async () => {
    assert.equal((await rpc('bootstrap')).sandbox, true)
    original = await rpc('voice.status')
    assert.equal(original.sandbox, true)
    assert.ok(!original.active && !original.installing)
    count = (await rpc('chat.list')).items.length
    await prefs()
    assert.equal(await engine.inputValue(), original.engine)
    assert.equal(await section.locator('.wv-stage,.wv-controls,[data-testid=voice-start]').count(), 0)
    assert.ok(await section.getByLabel('麦克风', { exact: true }).isDisabled())
    assert.ok(await section.getByLabel('扬声器', { exact: true }).isDisabled())
    assert.ok(await save.isDisabled())
    await fit()
  })
  await check('语音设置 · 切换后撤销，不修改存储', async () => {
    await engine.selectOption('local')
    await section.getByRole('slider').press('ArrowRight')
    assert.ok(await save.isEnabled())
    assert.equal((await rpc('voice.status')).engine, original.engine)
    await revert.click()
    assert.equal(await engine.inputValue(), original.engine)
    assert.ok(await save.isDisabled())
  })
  await check('语音设置 · 保存 Codex 音色、模型、16 kHz 与网络开关', async () => {
    await engine.selectOption('codex')
    await section.getByLabel('音色', { exact: true }).selectOption('juniper')
    await section.getByLabel('模型', { exact: true }).selectOption('gpt-6.2-sol')
    await section.getByLabel('采样率', { exact: true }).selectOption('16000')
    await section.getByLabel('允许联网', { exact: true }).check()
    const cfg = await saveAndRead()
    assert.deepEqual(
      [cfg.engine, cfg.voice, cfg.model, cfg.sampleRate, cfg.allowWeb],
      ['codex', 'juniper', 'gpt-6.2-sol', 16000, true],
    )
    await shot('voice-codex')
    await close()
  })
  await check('语音设置 · 对话弹窗只读回显，不建立通话', async () => {
    await page.locator('.j-hello button[title="语音对话"]').click()
    const dialog = page.getByTestId('voice-dialog')
    await dialog.getByLabel('语音设置', { exact: true }).click()
    assert.equal(await dialog.getByLabel('音色', { exact: true }).inputValue(), 'juniper')
    assert.equal(await dialog.getByLabel('模型', { exact: true }).inputValue(), 'gpt-6.2-sol')
    assert.equal(await dialog.getByLabel('采样率', { exact: true }).inputValue(), '16000')
    assert.ok(await dialog.getByLabel('允许联网', { exact: true }).isChecked())
    await close()
    assert.equal((await rpc('voice.status')).active, false)
  })
  await check('语音设置 · 本地语速保存、页面切换后重载', async () => {
    await prefs()
    await engine.selectOption('local')
    const speed = section.getByRole('slider')
    await speed.press('End')
    await section.getByLabel('采样率', { exact: true }).selectOption('24000')
    const cfg = await saveAndRead()
    assert.deepEqual([cfg.engine, cfg.speed, cfg.sampleRate], ['local', 1.35, 24000])
    await tab('about')
    await tab('voice')
    assert.equal(await speed.inputValue(), '1.35')
    await fit()
  })
  await check('语音设置 · Windows Speech 语言包重新检查、紧凑窗口', async () => {
    await engine.selectOption('windows')
    await section.getByLabel('识别语言', { exact: true }).selectOption('en')
    await section.getByText('重新检查', { exact: true }).click()
    await section.getByText('已检测到所选语音包。', { exact: true }).waitFor()
    const cfg = await saveAndRead()
    assert.deepEqual([cfg.engine, cfg.language], ['windows', 'en'])
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setSize(940, 660))
    await fit()
    await page.waitForFunction(() => {
      const button = document.querySelector('.wv-preferences .wv-save .primary')
      const bounds = button.getBoundingClientRect()
      return button.closest('.j-config').getBoundingClientRect().bottom >= bounds.bottom
    })
    await shot('voice-win')
  })
  await check('语音设置 · 切回原引擎后保留独立选项，未生成会话', async () => {
    await engine.selectOption('codex')
    assert.equal(await section.getByLabel('音色', { exact: true }).inputValue(), 'juniper')
    await revert.click()
    assert.equal(await engine.inputValue(), 'windows')
    await close()
    assert.equal((await rpc('chat.list')).items.length, count)
    assert.equal((await rpc('voice.status')).active, false)
  })
}
