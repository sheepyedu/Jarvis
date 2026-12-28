'use strict'
const fs = require('node:fs'),
  path = require('node:path'),
  assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
module.exports = async function (page, check, { root, tag, profile, app }) {
  const work = path.join(profile, 'Workspace')
  fs.mkdirSync(work, { recursive: true })
  const shots = (n) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + n + '.png') })
  const q = (s) => page.locator('main[data-view="chat"] ' + s).last()
  const msg = q('.j-turn.bot')
  const dialog = page.locator('dialog[open]').last()
  const close = () => dialog.locator('[aria-label=Close]').click()
  const send = async (text) => {
    const editor = q('textarea')
    await editor.fill(text)
    await editor.press('Enter')
    await msg.filter({ hasText: text.split(' ')[0] }).waitFor({ timeout: 6000 })
    await q('.j-busy').waitFor({ state: 'hidden' })
  }
  const open = () => msg.locator('.j-file button').first().click()
  const sample = path.join(
    root,
    process.env.JARVIS_BUILD || 'app',
    'resources',
    'app',
    'dist',
    'icons',
    'jarvis.png',
  )
  fs.copyFileSync(sample, path.join(work, '图 1.png'))
  fs.writeFileSync(
    path.join(work, 'guide.md'),
    '# 研究笔记\n\n$x^2+1$\n\n* Checklist\n\n' + '中文段落\n\n'.repeat(150),
  )
  fs.writeFileSync(
    path.join(work, 'lab.html'),
    '<h1>Local report</h1><script>document.body.innerText="do not run"</script>',
  )
  fs.writeFileSync(
    path.join(work, '报告.pdf'),
    Buffer.from(
      await app.evaluate(async ({ BrowserWindow }) =>
        (await BrowserWindow.getAllWindows()[0].webContents.printToPDF({ printBackground: true })).toString(
          'base64',
        ),
      ),
      'base64',
    ),
  )
  for (const [name, src, encoder] of [
    ['clip.webm', 'testsrc2=size=320x240:rate=3', 'libvpx'],
    ['tone.wav', 'sine=frequency=400', 'pcm_s16le'],
  ]) {
    execFileSync(
      path.join(root, process.env.JARVIS_BUILD || 'app', 'resources/ffmpeg.exe'),
      [
        '-nostdin',
        '-loglevel',
        'error',
        '-f',
        'lavfi',
        '-i',
        src,
        '-t',
        '1',
        '-c',
        encoder,
        path.join(work, name),
      ],
      { windowsHide: true },
    )
  }
  await page.locator('[data-qa=new]').click()
  await check('数学 · 混排行内公式及独立行公式', async () => {
    await send('math1 $x^2+1$\n\n$$\n\\sum_{k=0}^n k\n$$')
    await msg.locator('.katex-display').waitFor()
    assert.equal(await msg.locator('.katex').count(), 2)
  })
  await check('数学 · 方括号和圆括号', async () => {
    await send('math2 \\(\\alpha+\\beta\\)\n\n\\[\\int_0^1x dx\\]')
    await msg.locator('.katex-display').waitFor()
    assert.equal(await msg.locator('.katex').count(), 2)
  })
  await check('富文本 · 标题、清单与代码块', async () => {
    await send('rich1 \n\n# 说明\n\n- [x] 第一项\n- [ ] second\n\n~~~python\nprint("hello")\n~~~')
    await msg.locator('pre code').waitFor()
    assert.equal(await msg.locator('input[type=checkbox]').count(), 2)
  })
  await check('富文本 · GFM 表格', async () => {
    await send('rich2 \n\n| 日期 | 目标 |\n|---|---|\n| 2026-08-15 | 40% |')
    await msg.locator('table td').nth(1).waitFor()
  })
  await check('图片 · Unicode 相对路径内联加载', async () => {
    await send('photo ![图](%E5%9B%BE%201.png)')
    await msg.locator('.inpic').waitFor()
    await msg.locator('.inpic').evaluate((el) => el.decode())
    await shots('photo')
  })
  await check('图片 · 点击打开与按 Escape 关闭', async () => {
    await msg.locator('.inpic').click()
    await dialog.locator('.viewpic').waitFor()
    await page.keyboard.press('Escape')
    await dialog.waitFor({ state: 'hidden' })
  })
  await check('文件 · PDF 中文文件名并加载第一页', async () => {
    await send('pdf3 [下载报告](sandbox:/mnt/data/报告.pdf)')
    await open()
    await dialog.locator('canvas[data-painted]').waitFor({ timeout: 8000 })
    assert.ok(
      await dialog.locator('canvas').evaluate((c) => {
        const data = c.getContext('2d').getImageData(0, 0, c.width, c.height).data
        return c.width > 20 && data.some((val, i) => i % 4 === 0 && val < 160)
      }),
      'PDF canvas is entirely white',
    )
    await shots('pdf')
  })
  // Exercise the real renderer -> IPC -> copy path. Supply only the native
  // dialog reply and capture the Explorer target to keep tests isolated.
  await check('文件 · 另存 PDF，字节一致（模拟目标选择）', async () => {
    const dest = path.join(profile, '另 存.pdf')
    await app.evaluate(({ dialog, shell }, filePath) => {
      global.__savedCalls = []
      global.__revealCalls = []
      dialog.showSaveDialog = async (_, opts) => {
        global.__savedCalls.push(opts.defaultPath)
        return global.__savedCalls.length === 1 ? { filePath, canceled: false } : { canceled: true }
      }
      shell.showItemInFolder = (f) => global.__revealCalls.push(f)
    }, dest)
    await dialog.locator('.j-heading [title=另存为]').click()
    // A file can have its final size while a Windows copy still holds a
    // sharing lock. Wait for the renderer to receive the completed IPC reply.
    await dialog.locator('.j-heading [data-save=saved]').waitFor({ timeout: 10000 })
    await dialog.getByText('文件已另存', { exact: true }).waitFor()
    assert.deepEqual(fs.readFileSync(dest), fs.readFileSync(path.join(work, '报告.pdf')))
    assert.deepEqual(await app.evaluate(() => global.__savedCalls), ['报告.pdf'])
  })
  await check('文件 · 取消另存不覆盖已有文件（模拟取消）', async () => {
    const dest = path.join(profile, '另 存.pdf')
    fs.writeFileSync(dest, 'Keep this')
    await dialog.locator('.j-heading [title=另存为]').click()
    await dialog.locator('.j-heading [data-save=cancelled]').waitFor()
    assert.deepEqual(await app.evaluate(() => global.__savedCalls), ['报告.pdf', '报告.pdf'])
    assert.equal(fs.readFileSync(dest, 'utf8'), 'Keep this')
  })
  await check('文件 · 拒绝只读目标并保留原文', async () => {
    const dest = path.join(profile, '另 存.pdf')
    fs.chmodSync(dest, 0o444)
    try {
      await app.evaluate(({ dialog }, filePath) => {
        dialog.showSaveDialog = async () => ({ filePath, canceled: false })
      }, dest)
      await dialog.locator('.j-heading [title=另存为]').click()
      await dialog.locator('.j-heading [data-save=failed]').waitFor()
      await dialog.getByText('无法写入，请检查目标是否只读或选择其他位置。', { exact: true }).waitFor()
      assert.equal(fs.readFileSync(dest, 'utf8'), 'Keep this')
    } finally {
      fs.chmodSync(dest, 0o600)
    }
  })
  await check('文件 · 资源管理器收到原始 PDF 完整路径（拦截系统打开动作）', async () => {
    await dialog.locator('.j-heading [title=在文件资源管理器中显示]').click()
    for (let n = 0; n < 50 && (await app.evaluate(() => global.__revealCalls.length)) === 0; n++)
      await new Promise((r) => setTimeout(r, 30))
    assert.deepEqual(await app.evaluate(() => global.__revealCalls), [path.join(work, '报告.pdf')])
  })
  await check('文件 · 放大、缩小、另存和显示位置入口', async () => {
    const bar = dialog.locator('.pdf button'),
      canvas = dialog.locator('canvas')
    const initial = await canvas.evaluate((e) => e.style.width)
    await bar.nth(3).click()
    await page.waitForFunction((w) => document.querySelector('.pdf canvas').style.width !== w, initial)
    await bar.nth(2).click()
    assert.equal(await dialog.locator('.j-heading button').count(), 3)
    await close()
  })
  await check('文件 · 预览 Markdown，调整弹窗尺寸', async () => {
    await send('markdown [记录](guide.md)')
    await open()
    await dialog.locator('h1').filter({ hasText: '研究笔记' }).waitFor()
    await dialog.locator('.katex').waitFor()
    const r = await dialog.boundingBox(),
      x = r.x + r.width - 5,
      y = r.y + r.height - 5
    await page.mouse.move(x, y)
    await page.mouse.down()
    await page.mouse.move(x - 150, y - 60, { steps: 8 })
    await page.mouse.up()
    const v = await dialog.boundingBox()
    assert.ok(v.width < r.width - 20)
    await shots('markdown')
    await close()
  })
  await check('文件 · 内联 HTML 不运行脚本', async () => {
    await send('html [页面](lab.html)')
    await open()
    const frame = dialog.frameLocator('iframe')
    await frame.locator('h1').waitFor({ state: 'attached' })
    await frame.getByText('Local report').waitFor()
    await close()
  })
  await check('文件 · 拦截目录外的未授权文件', async () => {
    await send('outside [未授权](../Jarvis.db)')
    await msg.locator('.j-attachment[title*="工作区"]').waitFor()
    assert.equal(await msg.locator('.j-file button').count(), 1)
  })
  await check('音频 · 可加载元数据，不播放', async () => {
    await send('audio ![voice](tone.wav)')
    await page.waitForFunction(() => document.querySelector('audio')?.duration > 0)
  })
  await check('视频 · 可加载元数据，不播放', async () => {
    await send('video ![clip](clip.webm)')
    await page.waitForFunction(() => document.querySelector('video')?.videoWidth === 320)
  })
  await check('流程图 · 生成可见 SVG', async () => {
    await send('flow \n\n~~~mermaid\ngraph LR\n A[Input] --> B[Output]\n~~~')
    await msg.locator('.diagram svg').first().waitFor()
    await shots('diagram')
  })
}
