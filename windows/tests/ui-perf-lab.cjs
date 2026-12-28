'use strict'
module.exports = async (page, check, { root, tag }) => {
  const rpc = async () =>
    page.evaluate(async () => {
      if (!(await window.jarvis.call('bootstrap', {})).data.sandbox) throw Error('Test only')
      for (let i = 0; i < 800; i++)
        await window.jarvis.call('life.memory.save', {
          category: 'projects',
          title: 'entry ' + i,
          body: 'Test '.repeat(50),
        })
    })
  await rpc()
  for (const k of ['memory', 'connectors', 'work', 'chat', 'todos', 'review', 'dream', 'chat'])
    await page
      .locator(['review', 'todos', 'dream'].includes(k) ? '[data-nav=' + k + ']' : '[data-page=' + k + ']')
      .click()
  for (const [v, style] of Object.entries({
    current: '',
    nohome: '.j-home{visibility:hidden!important}',
    simple: '.j-home{background:none!important}.j-home canvas{visibility:hidden}',
    noauto: '.lf-cell{content-visibility:visible!important}',
    opacity:
      'main[aria-hidden=true]{opacity:0!important;visibility:visible!important}main{will-change:opacity!important}',
    raster:
      '.j-home{background:none!important;will-change:opacity!important}.j-home canvas{opacity:1!important}',
    noStack: '.lf-cell{visibility:hidden!important}',
    noIcon: 'img{display:none!important}',
  })) {
    const s = await page.addStyleTag({ content: style || 'body{}' })
    const out = await page.evaluate(async () => {
      const stats = [],
        raf = () => new Promise((r) => requestAnimationFrame(r))
      for (let i = 0; i < 9; i++) {
        for (const k of ['chat', 'memory', 'connectors', 'work', 'chat', 'todos', 'review', 'dream']) {
          await raf()
          const start = performance.now()
          document
            .querySelector(
              ['review', 'todos', 'dream'].includes(k) ? '[data-nav=' + k + ']' : '[data-page=' + k + ']',
            )
            .click()
          await raf()
          if (k === 'memory' && i > 0) stats.push(+(performance.now() - start).toFixed(1))
        }
      }
      return stats
    })
    console.log(v, JSON.stringify(out))
    await s.evaluate((e) => e.remove())
  }
}
