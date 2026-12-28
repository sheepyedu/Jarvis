'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
module.exports = async function (page, check, { root, tag }) {
  const panel = page.locator('.wv')
  const dialog = page.locator('dialog[open]')
  const by = (id) => page.getByTestId('voice-' + id)
  const click = (id) => by(id).click()
  const phase = (s) => panel.locator('.wv-stage strong').filter({ hasText: s }).waitFor()
  const engine = panel.locator('select[aria-label="语音引擎"]')
  const options = panel.getByLabel('语音设置')
  const fit = async () => {
    const bounds = await dialog.boundingBox()
    assert(bounds && bounds.width > 300 && bounds.height > 240 && bounds.x >= 0 && bounds.y >= 0)
    assert(await panel.evaluate((e) => e.scrollWidth <= e.clientWidth + 2))
    assert(await dialog.evaluate((e) => e.getBoundingClientRect().bottom <= innerHeight + 1))
  }
  const shot = (name) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + name + '.png') })
  await check('语音 · 首页启动截图与 QA 隔离', async () => {
    assert.match(await page.locator('.j-profile').innerText(), /QA/)
    await page.locator('.j-hello button[title="语音对话"]').click()
    await panel.getByText(/测试模式/).waitFor()
    await fit()
    await shot('voice-home')
  })
  await check('语音 · Escape 取消不生成会话', async () => {
    const n = await page.locator('.j-history').count()
    await page.keyboard.press('Escape')
    await panel.waitFor({ state: 'hidden' })
    assert.equal(await page.locator('.j-history').count(), n)
  })
  await check('语音 · 在首页无上下文建立第一通测试语音', async () => {
    await page.locator('.j-hello button[title="语音对话"]').click()
    await panel.getByText(/测试模式/).waitFor()
    await click('start')
    await phase('正在聆听')
    await click('end')
    await phase('通话已结束')
    await page.keyboard.press('Escape')
  })
  await check('语音 · 从有文字上下文的对话再次开始', async () => {
    const input = page.locator('.j-hello [aria-label="Ask Jarvis"]')
    await input.fill('QA voice context')
    await input.press('Enter')
    await page.locator('.j-composer [data-qa=send]').waitFor()
    await page.locator('.j-composer button[title="语音对话"]').click()
    await panel.getByText(/测试模式/).waitFor()
  })
  await check('语音 · 保存音色模型与网络开关', async () => {
    await options.click()
    await panel.getByLabel('音色').selectOption('juniper')
    await panel.getByLabel('模型').selectOption('gpt-6.2-sol')
    await panel.getByLabel('允许联网').check()
    assert(await panel.getByLabel('麦克风').isDisabled())
    assert(await panel.getByLabel('扬声器').isDisabled())
    await panel.getByText('保存设置').click()
    await panel.locator('.wv-grid').waitFor({ state: 'hidden' })
    await page.keyboard.press('Escape')
    await page.locator('.j-composer button[title="语音对话"]').click()
    await options.click()
    assert.equal(await panel.getByLabel('音色').inputValue(), 'juniper')
    assert.equal(await panel.getByLabel('模型').inputValue(), 'gpt-6.2-sol')
    assert(await panel.getByLabel('允许联网').isChecked())
    await options.click()
  })
  for (const mode of ['codex', 'local', 'windows'])
    for (const rate of ['16000', '24000']) {
      const cc = (name, fn) => check('语音 · ' + mode + ' ' + rate + ' · ' + name, fn)
      await cc('切换引擎与采样率', async () => {
        const changing = (await engine.inputValue()) !== mode
        await engine.selectOption(mode)
        if (changing) {
          await phase('准备就绪')
          assert.equal(await panel.locator('.wv-transcript,.wv-stage small').count(), 0)
        }
        if (mode === 'windows') {
          const language = panel.getByLabel('识别语言', { exact: true })
          await language.selectOption(rate === '16000' ? 'zh' : 'en')
          assert.equal(await language.inputValue(), rate === '16000' ? 'zh' : 'en')
        }
        await options.click()
        await panel.getByLabel('采样率').selectOption(rate)
        assert.equal(await panel.getByLabel('采样率').inputValue(), rate)
        await fit()
        await click('start')
        await phase('正在聆听')
        assert(await engine.isDisabled())
      })
      await cc('静音期间拒绝输入与模拟插话', async () => {
        await click('mute')
        await phase('麦克风已静音')
        assert(await by('fixture').isDisabled())
        assert(await panel.getByText('模拟插话').isDisabled())
        await click('mute')
        await phase('正在聆听')
      })
      await cc('只关闭扬声器，麦克风仍可使用', async () => {
        await panel.locator('[title="关闭扬声器"]').click()
        assert(await by('fixture').isEnabled())
        await panel.locator('[title="打开扬声器"]').click()
      })
      await cc('样本首帧、字幕、视觉布局', async () => {
        const before = await by('end').boundingBox()
        await click('fixture')
        await phase('正在说话')
        await panel
          .locator('.wv-transcript')
          .getByText(/语音测试样本/)
          .waitFor()
        await panel
          .locator('.wv-transcript')
          .getByText(/测试回答/)
          .waitFor()
        await panel.getByText(/首帧/).waitFor()
        const after = await by('end').boundingBox()
        assert.ok(
          Math.abs(before.y - after.y) <= 1,
          'Hang-up moved while captions appeared: ' + (after.y - before.y),
        )
        await fit()
        if (rate === '24000') await shot('voice-' + mode)
      })
      await cc('语音插话后立即恢复聆听', async () => {
        await panel.getByText('模拟插话').click()
        await phase('正在聆听')
      })
      await cc('连续手动打断及恢复', async () => {
        for (let n = 0; n < 2; n++) {
          await click('fixture')
          await phase('正在说话')
          await click('interrupt')
          await phase('正在聆听')
        }
      })
      await cc('模拟网络中断和重新连接', async () => {
        await panel.getByText('断网', { exact: true }).click()
        await phase('通话已结束')
        await panel.getByRole('alert').waitFor()
        await click('start')
        await phase('正在聆听')
        assert.equal(await panel.getByRole('alert').count(), 0)
      })
      await cc('挂断时终止当前播放与输入', async () => {
        await click('fixture')
        await phase('正在说话')
        await click('end')
        await phase('通话已结束')
        assert(await engine.isEnabled())
      })
    }
  await check('语音 · 自然结束不需手动打断', async () => {
    await click('start')
    await click('fixture')
    await phase('正在说话')
    await phase('正在聆听')
  })
  await check('语音 · 活跃时直接关闭弹窗后可重新呼叫', async () => {
    await click('fixture')
    await phase('正在说话')
    await page.keyboard.press('Escape')
    await panel.waitFor({ state: 'hidden' })
    await page.locator('.j-composer button[title="语音对话"]').click()
    await click('start')
    await phase('正在聆听')
    await click('end')
    await page.keyboard.press('Escape')
  })
}
