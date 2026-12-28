'use strict'
// Run with ui-run.cjs on Windows, or directly with Node for a headless,
// disposable renderer using the same SQLite adapter and Life component.
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const assert = require('node:assert/strict')
const { createStore } = require(
  require.main === module
    ? '../desktop/life-store.cjs'
    : path.resolve(
        process.env.JARVIS_QA || 'C:\\JarvisQA',
        process.env.JARVIS_BUILD || 'app',
        'resources/app/desktop/life-store.cjs',
      ),
)
const size = 10307
function populate(profile) {
  const stamp = Date.now() - 60000,
    store = createStore(profile, () => stamp)
  try {
    assert.equal(
      store.rows('memory', 1).length + store.rows('todo', 1).length,
      0,
      'Expected a fresh QA store',
    )
    return store.atomic(() => {
      const card = store.memory({
        title: 'Old task',
        category: 'tasks',
        state: 1,
        body: '长'.repeat(30000) + ' BODY_TAIL',
        fields: { Owner: 'OLDEST_FIELD' },
      })
      const linked = store.todo({ memoryId: card.id })
      store.memory({ title: 'Alias tail', category: 'people' })
      const name = store.memory({ title: 'EARLIER_NAME', category: 'people' })
      store.memory({ id: name.id, title: 'Renamed contact' })
      store.memory({ title: 'Frozen tail', frozen: true })
      store.memory({ title: 'Private tail', isPrivate: true })
      const project = store.memory({ category: 'projects', title: 'Old project', links: [card.id] })
      for (let i = 6; i < size; i++) store.memory({ title: 'QA note ' + i })
      const todo = store.todo({ text: 'OLDEST_TODO', due: 1640000000000 })
      for (let i = 2; i < size; i++) store.todo({ text: 'QA task ' + i })
      return { card: card.id, todo: todo.id, linked: linked.id, project: project.id }
    })
  } finally {
    store.db.close()
  }
}
async function scale(page, check, { profile, standalone = false }) {
  const read = async (method, p = {}) => {
    const result = await page.evaluate(([m, p]) => window.jarvis.call(m, p), [method, p])
    if (result.error) throw Error(result.error)
    return result.data
  }
  const memory = page.getByTestId('life-memory'),
    todos = page.getByTestId('life-todos')
  const field = memory.getByPlaceholder('搜索记忆')
  const list = memory.locator('.lf-cell')
  const modal = page.locator('dialog.lf-modal[open]').last()
  const save = async () => {
    await modal.locator('footer button[type=submit]').click()
    await modal.waitFor({ state: 'hidden' })
  }
  const gotoMemory = () => page.locator('[data-page=memory]').click()
  const gotoTodos = async () => {
    await page.locator('[data-page=chat]').click()
    await page.locator('[data-nav=todos]').click()
    await todos.waitFor()
  }
  let ids
  await check('分页 · 全新 QA 资料各建 10307 条记忆、待办', async () => {
    const boot = await read('bootstrap')
    assert.ok(boot.sandbox)
    assert.equal(fs.realpathSync(boot.root), fs.realpathSync(profile))
    ids = populate(profile)
  })
  if (standalone)
    await check('分页 · 离开页面后停止获取，隐藏期间的读取失败不污染已恢复页面', async () => {
      await page.evaluate(() => (window.mode = 'hide'))
      await gotoMemory()
      await page.waitForFunction(() => window.paused === true)
      assert.equal(await memory.isVisible(), false)
      assert.deepEqual(await page.evaluate(() => window.pages), [0, 1024])
    })
  if (standalone)
    await check('分页 · 中途失败不发布半份结果，重试时跨页修改重读', async () => {
      await page.evaluate(() => (window.mode = 'fail'))
      await gotoMemory()
      await memory.getByRole('alert').waitFor()
      assert.equal(await list.count(), 0)
      assert.equal(await memory.getByText('暂无记忆').count(), 0)
      await page.evaluate(() => (window.mode = 'change'))
      await memory.getByRole('alert').locator('button').click()
      await memory.getByText('Changed during paging', { exact: true }).waitFor()
      assert.ok(await page.evaluate(() => window.pages.filter((n) => n === 0).length >= 3))
    })
  else await gotoMemory()
  await check('分页 · 滚动到首屏缓冲区外自动补齐第一页，继续加载无重复或空行', async () => {
    await list.first().waitFor({ timeout: 20000 })
    const first = await list.first().locator('b').textContent()
    const more = memory.locator('.lf-more').first()
    await more.scrollIntoViewIfNeeded()
    await list.nth(59).waitFor()
    assert.equal(await list.count(), 60)
    await more.click()
    await list.nth(119).waitFor()
    assert.equal(await list.count(), 120)
    // Offscreen cells can be skipped by content-visibility. Check the
    // actual titles, then scroll back and verify the visible first cell.
    const texts = await list.locator('b').allTextContents()
    assert.equal(texts[0], first)
    assert.equal(new Set(texts).size, 120)
    assert.ok(texts.every((text) => text.trim().length > 0))
    await list.first().scrollIntoViewIfNeeded()
    assert.equal(await list.first().locator('b').innerText(), first)
  })
  await check('分页 · 全量总数、冻结与私密、曾用名、超长正文和任务字段', async () => {
    const total = memory.locator('.lf-kind').first().locator('small')
    await total.getByText(String(size - 1), { exact: true }).waitFor({ timeout: 20000 })
    const filter = memory.getByLabel('筛选', { exact: true })
    for (const [name, title] of [
      ['frozen', 'Frozen tail'],
      ['private', 'Private tail'],
    ]) {
      await filter.selectOption(name)
      await list.filter({ hasText: title }).waitFor()
      assert.equal(await list.count(), 1)
    }
    await filter.selectOption('work')
    await field.fill('Private tail')
    await memory.getByText('没有符合条件的记忆').waitFor()
    await filter.selectOption('active')
    for (const [query, title] of [
      ['EARLIER_NAME', 'Renamed contact'],
      ['BODY_TAIL', 'Old task'],
      ['OLDEST_FIELD', 'Old task'],
    ]) {
      await field.fill(query)
      await list.filter({ hasText: title }).waitFor()
      assert.equal(await list.count(), 1)
    }
  })
  await check('分页 · 编辑队尾记录不丢字段，关联待办同版本更新', async () => {
    await list.first().click()
    await page.getByTestId('memory-detail-edit').click()
    const body = modal.getByPlaceholder('记忆内容')
    assert.equal(await body.inputValue(), '长'.repeat(30000) + ' BODY_TAIL')
    await modal.getByPlaceholder('标题').fill('Changed old task')
    await save()
    await list.filter({ hasText: 'Changed old task' }).waitFor()
    const get = async (kind, id) =>
      (await read('life.' + kind + '.list', { scope: 'all', frozen: true, id })).items[0]
    const card = await get('memory', ids.card)
    assert.equal(card.fields.Owner, 'OLDEST_FIELD')
    assert.equal(card.body, '长'.repeat(30000) + ' BODY_TAIL')
    assert.equal((await get('todo', ids.linked)).text, 'Changed old task')
    await field.fill('Old project')
    await memory.locator('.lf-kind>button:first-child').filter({ hasText: '项目' }).click()
    await memory.getByRole('progressbar').filter({ hasText: '0/1' }).waitFor()
  })
  await check('分页 · 待办滚动补齐首批、加载第二批并在返回时保留首项', async () => {
    await gotoTodos()
    await todos.locator('.lf-seg').getByText(String(size), { exact: true }).waitFor({ timeout: 20000 })
    const entries = todos.locator('.todo-list .lf-box .lf-excerpt')
    const first = await entries.first().textContent()
    const more = todos.locator('.todo-list .lf-more')
    await more.scrollIntoViewIfNeeded()
    await entries.nth(59).waitFor()
    assert.equal(await entries.count(), 60)
    await more.click()
    await entries.nth(119).waitFor()
    const shown = await entries.allTextContents()
    assert.equal(shown.length, 120)
    assert.equal(new Set(shown).size, shown.length)
    assert.ok(shown.every((text) => text.trim().length > 0))
    await entries.first().scrollIntoViewIfNeeded()
    assert.equal(await entries.first().textContent(), first)
  })
  await check('分页 · 待办最早项可搜索和编辑，过滤和完成列表正确', async () => {
    const find = todos.getByTestId('life-todo-search')
    await find.fill('OLDEST_TODO')
    await todos.getByText('OLDEST_TODO', { exact: true }).click()
    await modal.getByPlaceholder('待办内容').fill('Edited tail')
    await save()
    await todos.getByText('没有符合条件的记录').waitFor()
    await find.fill('Edited tail')
    await todos.getByText('Edited tail', { exact: true }).waitFor()
    await todos.getByRole('button', { name: '标记完成', exact: true }).click()
    await todos.getByText('没有符合条件的记录').waitFor()
    await todos.locator('.lf-seg button').filter({ hasText: '已完成' }).click()
    await todos.getByText('Edited tail', { exact: true }).waitFor()
    const tail = (await read('life.todo.list', { scope: 'all', id: ids.todo })).items[0]
    assert.ok(tail.finished)
    assert.equal(tail.text, 'Edited tail')
  })
  await check('分页 · 后台更改后返回保留检索并刷新关联任务', async () => {
    await todos.getByTestId('life-todo-search').fill('Changed old task')
    await todos.locator('.lf-seg button').filter({ hasText: '未完成' }).click()
    await todos.getByText('Changed old task', { exact: true }).waitFor()
    await todos.getByRole('button', { name: '标记完成', exact: true }).click()
    await todos.getByText('没有符合条件的记录').waitFor()
    await gotoMemory()
    await memory.getByRole('progressbar').filter({ hasText: '1/1' }).waitFor()
    assert.equal(await field.inputValue(), 'Old project')
  })
  if (standalone)
    await check('侧栏 · 快捷分类清空旧搜索，手动切换同步快捷选择，不打开编辑器', async () => {
      await page.evaluate(() => window.go('memory', { sidebarTopic: 'tasks' }))
      await memory
        .locator('[data-board=tasks] [data-area=work] [data-lane="2"] [aria-expanded=false]')
        .click()
      await memory.locator('[data-board=tasks]').getByText('Changed old task', { exact: true }).waitFor()
      assert.equal(await field.inputValue(), '')
      assert.equal(await modal.count(), 0)
      await memory.locator('.lf-kind>button:first-child').filter({ hasText: '项目' }).click()
      assert.equal(await page.evaluate(() => window.activeTopic), 'projects')
      await page.evaluate(() => window.go('memory', { sidebarTopic: 'all' }))
      await list.first().waitFor()
    })
}
module.exports = scale

async function headless() {
  const { build } = require('esbuild')
  const { chromium } = require('playwright-core')
  const { createLife } = require('../desktop/life.cjs')
  const src = path.resolve(__dirname, '../src')
  const { outputFiles } = await build({
    write: false,
    loader: { '.png': 'dataurl' },
    outdir: 'no-write',
    bundle: true,
    format: 'iife',
    minify: true,
    stdin: {
      resolveDir: src,
      loader: 'tsx',
      contents: `
import React,{useState} from 'react'
import {createRoot} from 'react-dom/client'
import Life from './Life'
import './base.css'
import './MemoryParity.css'
const listeners=new Set()
window.refresh=()=>listeners.forEach(fn=>fn())
window.pages=[]
window.addEventListener('memory-topic',e=>window.activeTopic=e.detail)
window.jarvis={on:(name,fn)=>{if(name==='life.change')listeners.add(fn);return ()=>listeners.delete(fn)},call:async(m,p)=>{
 if(m==='life.memory.list' && p.paged){
  window.pages.push(p.offset)
  if(p.offset>0 && window.mode==='hide'){
    window.go('chat')
    await new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)))
    window.paused=true
    return {error:'storage_error'}
  }
  if(p.offset>0 && window.mode==='fail')return {error:'storage_error'}
  if(p.offset>0 && window.mode==='change'){
   window.mode=''
   await window.invoke('inject',{})
  }
 }
 return window.invoke(m,p)
}}
function App(){
 const [route,set]=useState('chat'),[seed,initial]=useState(''),[seen,visit]=useState([])
 window.go=(k,p='')=>{visit(list=>list.includes(k)?list:[...list,k]);set(k);initial(p)}
 return <>
 {['chat','memory','todos'].map(k=><button key={k} data-page={k} data-nav={k} onClick={()=>window.go(k)}>{k}</button>)}
 {seen.filter(k=>k!=='chat').map(k=><main key={k} data-view={route===k?k:undefined} style={{display:route===k?'block':'none',position:'absolute',inset:'40px 0 0'}}><Life lang="zh" page={k} active={k===route} initial={k===route?seed:''}/></main>)}
 </>
}
createRoot(document.getElementById('root')).render(<App/>)
`,
    },
    plugins: [
      {
        name: 'isolated',
        setup(b) {
          b.onResolve({ filter: /^\.\/(Render|Chat)$/ }, (args) => ({ path: args.path, namespace: 'stub' }))
          b.onLoad({ filter: /.*/, namespace: 'stub' }, () => ({
            contents: 'export const Rich=()=>null,Question=()=>null',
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
  const page = await browser.newPage({ viewport: { width: 920, height: 770 } })
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'scale-qa-'))
  const errors = []
  page.on('pageerror', (e) => errors.push(e.message))
  const life = createLife({
    root,
    sandbox: true,
    agents: {},
    autoTick: false,
    emit: (key) => {
      if (key === 'life.change') page.evaluate(() => window.refresh()).catch(() => {})
    },
  })
  try {
    page.setDefaultTimeout(9000)
    await page.route('**/*', (r) => r.abort())
    await page.exposeFunction('invoke', async (m, p) => {
      try {
        if (m === 'bootstrap') return { data: { sandbox: true, root } }
        if (m === 'inject') {
          const data = (await life.handle('memory.list', { limit: 1, scope: 'all' })).items[0]
          const other = createStore(root, Date.now)
          try {
            other.memory({ id: data.id, title: 'Changed during paging' })
          } finally {
            other.db.close()
          }
          return { data: true }
        }
        if (!m.startsWith('life.')) throw Error('Unexpected RPC')
        return { data: await life.handle(m.slice(5), p) }
      } catch (e) {
        return { error: e.message }
      }
    })
    await page.setContent('<div id="root"></div>')
    await page.addStyleTag({ content: outputFiles.find((f) => f.path.endsWith('.css')).text })
    await page.addScriptTag({ content: outputFiles.find((f) => f.path.endsWith('.js')).text })
    await scale(
      page,
      async (name, fn) => {
        await fn()
        console.log('PASS', name)
      },
      { profile: root, standalone: true },
    )
    assert.deepEqual(errors, [])
  } finally {
    await browser.close()
    life.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10 })
  }
}
if (require.main === module)
  headless().catch((e) => {
    console.error(e)
    process.exitCode = 1
  })
