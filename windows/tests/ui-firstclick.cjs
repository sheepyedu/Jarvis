'use strict'
// Run in a disposable interactive session. Report foreground focus separately
// from Chromium input handling. No retries or focus() before the first click.
const assert = require('node:assert/strict')
module.exports = async (page, check, { app }) => {
  await check('首次进入 · 不预先聚焦窗口，单击一次进入记忆页面', async () => {
    const status = await app.evaluate(({ BrowserWindow }) => {
      const w = BrowserWindow.getAllWindows()[0]
      return { foreground: w.isFocused(), visible: w.isVisible(), minimized: w.isMinimized() }
    })
    assert.ok(status.visible && !status.minimized)
    const box = await page.locator('[data-page=memory]').boundingBox()
    assert.ok(box)
    console.log(JSON.stringify({ ...status, documentFocus: await page.evaluate(() => document.hasFocus()) }))
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2)
    await page.locator('main[data-view=memory] .lf-shell').waitFor()
    assert.equal(await page.locator('main[data-view]').count(), 1)
  })
}
