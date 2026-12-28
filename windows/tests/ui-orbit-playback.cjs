'use strict'
// QA capture runs only on a disposable, empty Jarvis renderer. No desktop,
// browser tabs, credentials, clipboard or files from a real profile are used.
const path = require('node:path')
const fs = require('node:fs')
const assert = require('node:assert/strict')
module.exports = async (page, check, { root, tag, profile, app }) => {
  const rpc = (m, p) =>
    page.evaluate(
      async ([m, p]) => {
        const r = await window.jarvis.call(m, p)
        if (r.error) throw Error(r.error)
        return r.data
      },
      [m, p || {}],
    )
  const boot = await rpc('bootstrap')
  assert.ok(boot.sandbox && fs.realpathSync(profile) === fs.realpathSync(boot.root))
  assert.equal((await rpc('chat.list')).items.length, 0)
  assert.deepEqual((await rpc('connectors.orbit')).items, [])
  await app.evaluate(({ BrowserWindow }) =>
    BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width: 1160, height: 746 }),
  )
  await page.emulateMedia({ reducedMotion: 'no-preference' })
  await rpc('preferences', { name: 'Taylor', lang: 'zh', theme: 'dark', sidebarWidth: 230 })
  await page.getByText('Taylor', { exact: true }).first().waitFor()
  const folder = path.join(root, 'screens', tag + '-frames')
  fs.mkdirSync(folder, { recursive: true })
  const frames = []
  const at = performance.now()
  const tick = () => Math.round(performance.now() - at)
  const sample = async (step, duration) => {
    const end = tick() + duration
    do {
      const wall = tick()
      const idx = String(frames.length).padStart(4, '0')
      await page.screenshot({ type: 'jpeg', quality: 84, path: path.join(folder, idx + '.jpg') })
      frames.push({ step, ms: Math.round((tick() + wall) / 2), file: idx + '.jpg' })
      if (tick() - wall < 45) await page.waitForTimeout(45 - (tick() - wall))
    } while (tick() < end)
  }
  const ids = []
  const field = page.locator('.j-hello textarea')
  const orbit = page.locator('.j-home .aurora-orbit')
  const mount = async (source) => {
    const { id } = await rpc('connectors.connect', { source, label: 'QA', interval: 0 })
    ids.push(id)
    await orbit.locator('[data-source=' + source + ']').waitFor()
  }
  try {
    await check('光带回放 · 空档案加入三个内置客户端，继续接入第四来源', async () => {
      for (const key of ['codex', 'claude', 'antigravity']) await mount(key)
      await page.mouse.move(12, 12)
      await sample('orbit', 880)
      await mount('github')
      await sample('added', 950)
      assert.equal(await orbit.locator('.j-orbit').count(), 4)
    })
    await check('光带回放 · 录制点击输入、聚拢、退出和恢复，未生成空白会话', async () => {
      await field.click()
      await sample('fold', 1550)
      await page.waitForFunction(() => document.querySelector('.j-home .aurora-orbit')?.hidden)
      await page.locator('[data-qa=home-collapse]').click()
      await sample('return', 1550)
      await page.waitForFunction(
        () =>
          [...document.querySelectorAll('.j-home .j-orbit')].filter(
            (x) => x.getBoundingClientRect().width > 10,
          ).length === 4,
      )
      assert.equal((await rpc('chat.list')).items.length, 0)
      assert.ok(['added', 'fold', 'return', 'orbit'].every((s) => frames.some((f) => f.step === s)))
      fs.writeFileSync(path.join(folder, 'samples.json'), JSON.stringify(frames))
    })
  } finally {
    for (const id of ids) await rpc('connectors.disconnect', { id })
  }
}
