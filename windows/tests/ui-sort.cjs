'use strict'
const assert = require('node:assert/strict')
const path = require('node:path')
async function sortSuite(page, check, { standalone = false } = {}) {
  const memory = page.getByTestId('life-memory')
  const search = memory.getByPlaceholder('搜索记忆')
  const scope = memory.getByLabel('筛选', { exact: true })
  const sorter = memory.getByTestId('life-memory-sort')
  const button = (txt) => memory.getByRole('button', { name: txt, exact: true })
  const privacy = button('仅私密')
  const titles = () => memory.locator('.lf-cell b').allTextContents()
  const sorted = async (mode, expected) => {
    await sorter.selectOption(mode)
    assert.deepEqual(await titles(), expected)
  }
  const open = async (key) => {
    await page.evaluate(
      (k) =>
        window.dispatchEvent(
          new CustomEvent('navigate', { detail: { page: 'memory', initial: { sidebarTopic: k } } }),
        ),
      key,
    )
  }
  await check('排序 · 建立独立 QA 样本并核对分类搜索提示', async () => {
    await page.evaluate(async () => {
      const rpc = async (m, p = {}) => {
        const { data, error } = await window.jarvis.call(m, p)
        if (error) throw Error(error)
        return data
      }
      if (
        !(await rpc('bootstrap')).sandbox ||
        (await rpc('life.memory.list', { scope: 'all', frozen: true })).total
      )
        throw Error('Fresh QA only')
      const save = (title, importance, extra = {}) =>
        rpc('life.memory.save', { category: 'knowledge', title, importance, ...extra })
      await save('Note 10', 5)
      await save('Note 2', 1, { isPrivate: true })
      await save('Note 99', 2, { pinned: true, isPrivate: true })
      await save('Note 5', 3, { pinned: true })
      await save('Frozen private', 4, { isPrivate: true, frozen: true })
      await save('Later', 5, { category: 'tasks', state: 1, deadline: 1800000000000 })
      await save('Earlier', 5, { category: 'tasks', state: 1, deadline: 1700000000000 })
      await save('Pinned task', 1, { category: 'tasks', state: 1, pinned: true, isPrivate: true })
      for (const category of ['life', 'people', 'projects']) await save('QA ' + category, 2, { category })
    })
    await page.locator('[data-page=memory]').click()
    await memory.locator('.lf-cell').nth(9).waitFor()
    for (const [key, hint] of [
      ['people', '搜索人物'],
      ['life', '搜索生活记录'],
      ['tasks', '搜索任务'],
      ['projects', '搜索项目'],
      ['knowledge', '搜索知识'],
    ]) {
      await open(key)
      await memory.getByLabel(hint, { exact: true }).waitFor()
      assert.equal(await search.getAttribute('title'), hint)
    }
    assert.equal(await page.locator('dialog[open]').count(), 0)
  })
  await check('排序 · 看板、列表、网格沿用同一排序，数字名称自然排序且保留置顶', async () => {
    await sorter.selectOption('title')
    await button('列表').click()
    assert.equal(await sorter.inputValue(), 'title')
    const byName = ['Note 5', 'Note 99', 'Note 2', 'Note 10']
    assert.deepEqual(await titles(), byName)
    await button('网格').click()
    assert.deepEqual(await titles(), byName)
    await sorted('priority', ['Note 5', 'Note 99', 'Note 10', 'Note 2'])
    await sorted('recent', ['Note 5', 'Note 99', 'Note 2', 'Note 10'])
  })
  await check('筛选 · 仅私密可叠加置顶、冷冻、工作范围和搜索；清除后保留类别', async () => {
    await privacy.click()
    await scope.selectOption('pinned')
    assert.deepEqual(await titles(), ['Note 99'])
    await scope.selectOption('frozen')
    assert.deepEqual(await titles(), ['Frozen private'])
    await scope.selectOption('work')
    await memory.getByText('没有符合条件的记忆').waitFor()
    await search.fill('nothing')
    await button('清除筛选').click()
    await memory.locator('.lf-cell').nth(3).waitFor()
    assert.equal(await search.inputValue(), '')
    assert.equal(await privacy.getAttribute('aria-pressed'), 'false')
    assert.equal(await scope.inputValue(), 'active')
    assert.equal(await search.getAttribute('aria-label'), '搜索知识')
  })
  await check('任务 · 同重要度先排较早截止，看板条件和私密筛选交叉且可清空', async () => {
    await open('tasks')
    await sorter.selectOption('priority')
    const board = memory.locator('[data-board=tasks]')
    const tasks = board.locator('.lf-task .lf-topic-body b')
    await tasks.nth(2).waitFor()
    assert.deepEqual(await tasks.allTextContents(), ['Earlier', 'Later', 'Pinned task'])
    await board.locator('button[data-rank="5"]').click()
    await privacy.click()
    await memory.getByText('当前筛选下没有记忆').waitFor()
    await button('清除筛选').click()
    await tasks.nth(2).waitFor()
    await sorter.selectOption('title')
    assert.deepEqual(await tasks.allTextContents(), ['Pinned task', 'Earlier', 'Later'])
  })
  await check('直达 · 再次打开同一分类清空残留条件，日记和时间线仍依时间排列', async () => {
    const rank = memory.locator('button[data-rank="5"]')
    await rank.click()
    await search.fill('not found')
    await memory.getByText('没有符合条件的记忆').waitFor()
    await open('tasks')
    await memory.locator('.lf-task').nth(2).waitFor()
    assert.equal(await rank.getAttribute('aria-pressed'), 'false')
    await open('life')
    await memory.locator('.lf-journal').waitFor()
    assert.equal(await sorter.count(), 0)
    await button('列表').click()
    assert.equal(await sorter.inputValue(), 'recent')
    await memory.getByRole('button', { name: /时间线 ·/ }).click()
    await memory.getByLabel('选择日期').waitFor()
    assert.equal(await sorter.count(), 0)
    if (standalone) assert.equal(await page.evaluate(() => window.fetches), 1)
  })
}
module.exports = sortSuite
if (require.main === module)
  run().catch((error) => {
    console.error(error)
    process.exitCode = 1
  })
async function run() {
  const { build } = require('esbuild')
  const { chromium } = require('playwright-core')
  const { createLife } = require('../desktop/life.cjs')
  const fs = require('node:fs')
  const { outputFiles } = await build({
    bundle: true,
    write: false,
    outdir: 'unused',
    minify: true,
    stdin: {
      loader: 'tsx',
      resolveDir: path.resolve(__dirname, '../src'),
      contents: `
  import React from 'react'
  import {createRoot} from 'react-dom/client'
  import Life from './Life'
  import './base.css'
  const root=createRoot(document.getElementById('root'))
  window.fetches=0
  window.jarvis={on:()=>()=>{},call:async(m,p={})=>{
    if(m==='life.memory.list'&&p.paged)window.fetches++
    return window.rpc(m,p)
  }}
  const go=initial=>root.render(<Life page="memory" lang="zh" initial={initial}/>)
  document.querySelector('[data-page]').onclick=()=>go('')
  addEventListener('navigate',e=>go(e.detail.initial))
  `,
    },
    plugins: [
      {
        name: 'no-model',
        setup(b) {
          b.onResolve({ filter: /^\.\/(Chat|Render)$/ }, (q) => ({ path: q.path, namespace: 'stub' }))
          b.onLoad({ filter: /.*/, namespace: 'stub' }, () => ({
            contents: 'export const Question=()=>null,Rich=()=>null',
          }))
        },
      },
    ],
  })
  const browser = await chromium.launch({
    headless: true,
    ...(process.env.PARITY_CHROMIUM
      ? { executablePath: process.env.PARITY_CHROMIUM }
      : { channel: 'chrome' }),
    args: ['--disable-background-networking', '--disable-extensions'],
  })
  const root = fs.mkdtempSync(path.join(require('os').tmpdir(), 'sort-fixture-'))
  let time = Date.now()
  const life = createLife({ root, sandbox: true, agents: {}, autoTick: false, now: () => time++ })
  try {
    const page = await browser.newPage({ viewport: { width: 660, height: 704 } })
    const errors = []
    page.on('pageerror', (e) => errors.push(e.message))
    page.setDefaultTimeout(4000)
    await page.route('**/*', (r) => r.abort())
    await page.exposeFunction('rpc', async (m, p) =>
      m === 'bootstrap' ? { data: { sandbox: true } } : { data: await life.handle(m.slice(5), p) },
    )
    await page.setContent('<button data-page="memory">Memory</button><div id="root"></div>')
    await page.addStyleTag({ content: outputFiles.find((f) => f.path.endsWith('.css')).text })
    await page.addScriptTag({ content: outputFiles.find((f) => f.path.endsWith('.js')).text })
    await sortSuite(
      page,
      async (name, fn) => {
        await fn()
        console.log('PASS', name)
      },
      { standalone: true },
    )
    assert.deepEqual(errors, [])
  } finally {
    await browser.close()
    life.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10 })
  }
}
