'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
const { DatabaseSync } = require('node:sqlite')
module.exports = async (page, check, { profile, root, tag, app }) => {
  const rpc = async (m, p = {}) => {
    const r = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [m, p])
    if (r.error) throw Error(r.error)
    return r.data
  }
  const dream = page.getByTestId('life-dream')
  const screen = (key) => page.screenshot({ path: path.join(root, 'screens', tag + '-' + key + '.png') })
  const fit = async () =>
    assert(
      await dream.evaluate(
        (el) =>
          el.scrollWidth <= el.clientWidth + 1 &&
          Array.from(el.querySelectorAll('.dh-tools')).every((s) => s.scrollWidth <= s.clientWidth + 1),
      ),
    )
  const changeSize = (width) =>
    app.evaluate(
      ({ BrowserWindow }, width) =>
        BrowserWindow.getAllWindows()[0].setBounds({ x: 0, y: 0, width, height: width < 1000 ? 640 : 862 }),
      width,
    )
  const enter = async () => {
    await page.locator('[data-nav=dream]').click()
    await dream.locator('.lf-status').waitFor()
  }
  const select = (tab) => dream.locator('.lf-seg button').filter({ hasText: tab }).click()
  const detail = dream.getByTestId('dream-detail')
  const update = (fn) => {
    const db = new DatabaseSync(path.join(profile, 'life-v1.db'), { open: true, readOnly: false })
    try {
      db.exec('PRAGMA busy_timeout=3000;BEGIN IMMEDIATE')
      fn(db)
      db.exec('COMMIT')
    } finally {
      db.close()
    }
  }
  await check('接续 · 隔离资料模拟额度耗尽，显示正确重试时间与恢复操作', async () => {
    const boot = await rpc('bootstrap')
    assert(boot.sandbox && path.resolve(profile).toLowerCase() === path.resolve(boot.root).toLowerCase())
    assert.equal((await rpc('life.dream.history')).total, 0)
    await rpc('connectors.connect', { source: 'codex', label: 'QA', interval: 0 })
    const now = Date.now()
    update((db) => {
      const retry = { code: 'quota_exhausted', next: now + 3600000, count: 1 }
      const config = {
        authorized: true,
        sources: ['codex'],
        pending: { id: 'resume-qa', started: now, failures: 1, request: {} },
        retry,
      }
      db.prepare("INSERT OR REPLACE INTO objects VALUES('config','dream',?,?)").run(
        now,
        JSON.stringify(config),
      )
    })
    await enter()
    await dream.getByText('等待自动接续', { exact: true }).waitFor()
    await dream.getByText(/模型额度已用完.*下次重试/).waitFor()
    await screen('recover')
  })
  await check('接续 · 暂停时停用接续并隐藏自动重试提示，继续后恢复提示', async () => {
    await dream.getByRole('button', { name: '暂停', exact: true }).click()
    await dream.getByText('已暂停', { exact: true }).waitFor()
    assert(await dream.getByTestId('life-dream-start').isDisabled())
    assert.equal(await dream.locator('.lf-warn').count(), 0)
    await dream.getByRole('button', { name: '继续', exact: true }).click()
    await dream.getByText('等待自动接续', { exact: true }).waitFor()
  })
  await check('接续 · 用户立即接续，两阶段成功后清除旧错误和挂起请求', async () => {
    await dream.getByTestId('life-dream-start').click()
    await dream.getByText('已就绪', { exact: true }).waitFor({ timeout: 20000 })
    const s = await rpc('life.dream.state')
    assert(!s.pending && !s.retry && s.cursor)
    assert.equal(await dream.locator('.lf-warn').count(), 0)
  })
  await check('记录 · 展开加载两阶段来源与工具计数，可独立查看调用顺序', async () => {
    await select('运行记录')
    await dream.locator('summary').first().click()
    await detail.getByText(/接续成功/).waitFor()
    assert.equal(await detail.locator('.dh-tools').count(), 2)
    await detail.getByText('dream_complete', { exact: true }).first().waitFor()
    await detail.locator('.dh-sequence summary').first().click()
    await detail.locator('details[open] small').first().waitFor()
    await fit()
    await detail.scrollIntoViewIfNeeded()
    await screen('detail')
    await changeSize(920)
    await fit()
    await changeSize(1366)
  })
  await check('记录 · 注入历史格式，跨页查看成功和中断记录并返回', async () => {
    await select('消息')
    const now = Date.now()
    update((db) => {
      const put = db.prepare('INSERT INTO objects VALUES(?,?,?,?)')
      for (let i = 0; i < 23; i++) {
        const id = 'qa' + i,
          at = now - i - 100000
        put.run(
          'run',
          id,
          at,
          JSON.stringify({
            id,
            at,
            stage: 'increment',
            summary: 'QA Run ' + i,
            count: 1,
            trace: [{ stage: 'increment', elapsed: 1, calls: ['memory_list'], rejected: 0, inputs: 1 }],
            created: [],
            updated: [],
            skipped: [],
          }),
        )
        put.run(
          'attempt',
          id,
          at,
          JSON.stringify({
            id,
            at,
            stage: 'scan',
            calls: 0,
            elapsed: 11,
            inputs: 0,
            rejected: 0,
            code: 'provider_offline',
          }),
        )
      }
    })
    await select('运行记录')
    await dream.getByText(/未成功的尝试.*23/).click()
    const nav = dream.locator('.dh-step')
    await nav.first().getByLabel('下一页').click()
    await nav.first().getByText('21–23 / 23').waitFor()
    await nav.last().getByLabel('下一页').click()
    await nav.last().getByText('21–24 / 24').waitFor()
    await dream.getByText('QA Run 22', { exact: true }).waitFor()
    await nav.last().getByLabel('上一页').click()
    await nav.last().getByText('1–20 / 24').waitFor()
  })
  await check('记录 · 英文窄窗下展开与收起不溢出', async () => {
    await rpc('preferences', { lang: 'en' })
    await page.reload()
    await page.locator('main[data-view=chat] .j-hello').waitFor()
    await changeSize(920)
    await enter()
    await select('Run history')
    await dream.locator('summary').filter({ hasText: 'Added' }).first().click()
    await detail.getByText(/Recovered/).waitFor()
    await fit()
    await dream.locator('summary').filter({ hasText: 'Added' }).first().click()
    await detail.waitFor({ state: 'detached' })
  })
}
