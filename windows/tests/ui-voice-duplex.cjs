'use strict'
// Standalone renderer harness. The browser stays offline, media entry
// points are traps, and all bridge responses are synthetic JSON.
const { chromium } = require('playwright-core')
const { build } = require('esbuild')
const path = require('node:path')
const assert = require('node:assert/strict')
const fixture = `
import React from 'react'
import {createRoot} from 'react-dom/client'
import Voice,{VoicePreferences} from './Voice'
const subscriptions = {}
window.ipc=[]
window.mediaCalls=0
let sessionNumber=0
if(!crypto.randomUUID) crypto.randomUUID=()=>'test-session-'+(++sessionNumber)
function forbidden() {window.mediaCalls++;throw Error('Unexpected media access')}
Object.defineProperty(navigator,'mediaDevices',{value:{getUserMedia:forbidden,enumerateDevices:forbidden}})
window.AudioContext=forbidden
window.Audio=forbidden
window.caps={recognition:['zh'],synthesis:['zh']}
window.cfg={engine:'windows',language:'auto',sampleRate:16000,speed:1,installed:false,
 mic:'',speaker:'',allowWeb:false,allowSpeechFallback:false,voice:'marin',voices:['marin'],model:'sample',models:['sample']}
window.inject=(p)=>{for(const f of subscriptions['voice.event']||[])f({id:window.sid,...p})}
window.jarvis={
 on(topic,f){const list=subscriptions[topic]??=new Set();list.add(f);return ()=>list.delete(f)},
 async call(m,p){
  window.ipc.push(m)
  if(m==='voice.status')return {data:{...window.cfg}}
  if(m==='voice.speechCapabilities')return {data:window.caps}
  if(m==='voice.save'){window.cfg={...p};return {data:p}}
  if(m==='voice.open'){window.sid=p.id;window.inject({type:'state',phase:'listening'});return {data:true}}
  if(m==='voice.close')return {data:true}
  if(m==='voice.interrupt'){window.inject({type:'interrupt'});return {data:true}}
  if(m==='voice.answer'){window.approved=p.accept;window.inject({type:'approvalClosed',requestId:p.requestId});return {data:true}}
  throw Error('Unexpected RPC '+m)
 }
}
const root=createRoot(document.getElementById('root'))
window.render=(settings=false,lang='zh')=>root.render(settings?<VoicePreferences sandbox lang={lang} />:<Voice sandbox lang={lang} chatId="fixture-chat" />)
window.render()
`
;(async () => {
  const { outputFiles } = await build({
    write: false,
    bundle: true,
    format: 'iife',
    outdir: 'not-written',
    stdin: { contents: fixture, resolveDir: path.join(__dirname, '../src'), loader: 'tsx' },
    plugins: [
      {
        name: 'isolated-chat',
        setup(b) {
          b.onResolve({ filter: /^\.\/Chat$/ }, () => ({ path: 'chat', namespace: 'mock' }))
          b.onLoad({ filter: /.*/, namespace: 'mock' }, () => ({
            contents: 'export function Question(){return null}',
          }))
        },
      },
    ],
  })
  const browser = await chromium.launch({
    ...(process.env.PARITY_CHROMIUM
      ? { executablePath: process.env.PARITY_CHROMIUM }
      : { channel: 'chrome' }),
    headless: true,
    args: ['--disable-background-networking', '--mute-audio', '--disable-extensions'],
  })
  try {
    const page = await browser.newPage({ viewport: { width: 410, height: 760 }, offline: true })
    const errors = []
    page.on('pageerror', (error) => errors.push(error.message))
    page.setDefaultTimeout(3500)
    await page.route('**/*', (route) => route.abort())
    await page.setContent(
      '<!DOCTYPE html><meta charset=utf-8><style>body{font:14px sans-serif}.j-line{display:flex;gap:8px}button{display:flex;align-items:center}</style><main id="root"></main>',
    )
    for (const file of outputFiles)
      if (file.path.endsWith('.css')) await page.addStyleTag({ content: file.text })
    for (const file of outputFiles)
      if (file.path.endsWith('.js')) await page.addScriptTag({ content: file.text })
    const title = page.locator('.wv-stage strong'),
      note = page.getByTestId('voice-synthesis'),
      start = page.getByTestId('voice-start')
    const language = page.getByLabel('识别语言', { exact: true })
    const phase = (text) => title.filter({ hasText: text }).waitFor()
    const emit = (p) => page.evaluate((p) => window.inject(p), p)
    const check = async (name, run) => {
      await run()
      assert.equal(await page.evaluate(() => window.mediaCalls), 0)
      assert.deepEqual(errors, [])
      console.log('PASS', name)
    }
    await check('recognition missing versus synthesis missing', async () => {
      await note.filter({ hasText: '仅检测到中文' }).waitFor()
      await language.selectOption('en')
      await page.getByText('未检测到英语识别包。').waitFor()
      assert.equal(await start.isEnabled(), false)
      await page.getByText('改用中文').click()
      assert.equal(await start.isEnabled(), true)
    })
    await check('mixed answer and warning, no engine or microphone change', async () => {
      await start.click()
      await phase('正在聆听')
      await emit({ type: 'transcript', role: 'assistant', text: '您好 Windows Speech 测试', final: true })
      await emit({ type: 'warning', code: 'speech_voice_en' })
      await page.getByRole('alert').filter({ hasText: '无法朗读英文' }).waitFor()
      await page
        .locator('.wv-transcript')
        .getByText(/Windows Speech/)
        .waitFor()
      assert.equal(await language.inputValue(), 'zh')
      assert.equal(await page.getByLabel('语音引擎').inputValue(), 'windows')
      await emit({ type: 'transcript', role: 'user', text: '听得到', final: true })
      await page.getByRole('alert').waitFor({ state: 'hidden' })
      assert.ok(await page.locator('.wv').evaluate((el) => el.scrollWidth <= el.clientWidth + 1))
    })
    await check('speech alone leaves thinking active and manual interrupt returns to listening', async () => {
      await emit({ type: 'state', phase: 'thinking' })
      await emit({ type: 'speech' })
      await phase('正在处理')
      await page.getByTestId('voice-interrupt').click()
      await phase('正在聆听')
    })
    await check('team change identifies operation and member without exposing unknown fields', async () => {
      await emit({
        type: 'approval',
        requestId: 'test-approval',
        tool: 'work_team',
        details: {
          action: 'create',
          name: 'QA Group',
          members: [{ display_name: 'Builder', agent: 'codex', server_id: 'qa.example', directory: '/demo' }],
        },
      })
      const panel = page.locator('.wv-approval')
      await panel.getByText('创建协作组？').waitFor()
      const text = await panel.innerText()
      for (const expected of ['QA Group', 'Builder', '远程服务器', 'qa.example', '/demo'])
        assert.ok(text.includes(expected))
      await panel.getByText('取消').click()
      await panel.waitFor({ state: 'hidden' })
      assert.equal(await page.evaluate(() => window.approved), false)
      await emit({
        type: 'approval',
        requestId: 'test-approval-2',
        tool: 'work_team',
        details: { action: 'remove_member', team: 'qa', member: 'Builder' },
      })
      await panel.getByText('移除协作组成员？').waitFor()
      await panel.getByText('允许').click()
      assert.equal(await page.evaluate(() => window.approved), true)
    })
    await check('timeout, reconnect and old turn isolation', async () => {
      const old = await page.evaluate(() => window.sid)
      await emit({ type: 'error', code: 'voice_timeout' })
      await phase('通话已结束')
      await page.getByRole('alert').filter({ hasText: '连接超时' }).waitFor()
      await start.click()
      await phase('正在聆听')
      assert.notEqual(await page.evaluate(() => window.sid), old)
      await emit({ type: 'error', code: 'webrtc', id: old })
      await emit({ type: 'transcript', role: 'user', text: 'old', final: true, id: old })
      await phase('正在聆听')
      assert.equal(await page.getByRole('alert').count(), 0)
      assert.doesNotMatch(await page.locator('.wv-transcript').innerText(), /old/)
      await page.getByTestId('voice-end').click()
    })
    await check(
      'mobile fallback requires opt-in and synthetic device recheck reveals new voices',
      async () => {
        await page.evaluate(() => window.render(true))
        const allow = page.getByRole('checkbox', { name: /手机选择本地语音/ })
        await allow.waitFor()
        assert.equal(await allow.isChecked(), false)
        await allow.check()
        assert.equal(await page.evaluate(() => window.cfg.allowSpeechFallback), false)
        await page.getByRole('button', { name: '保存设置' }).click()
        await page.getByText('已保存', { exact: true }).waitFor()
        assert.equal(await page.evaluate(() => window.cfg.allowSpeechFallback), true)
        await page.evaluate(() => (window.caps = { recognition: ['zh'], synthesis: ['en', 'zh'] }))
        await page.getByText('重新检查', { exact: true }).click()
        await note.filter({ hasText: '自动选择' }).waitFor()
      },
    )
    await check('English prompt, captions-only recovery and no web requests', async () => {
      await page.evaluate(() => {
        window.caps = { recognition: ['en'], synthesis: [] }
        window.render(false, 'en')
      })
      await note.filter({ hasText: 'Dictation and captions' }).waitFor()
      await start.click()
      await phase('Listening')
      await emit({ type: 'error', code: 'untrusted PRIVATE_PROVIDER_TEXT' })
      await phase('Call ended')
      assert.doesNotMatch(await page.getByRole('alert').innerText(), /PRIVATE_PROVIDER_TEXT/)
      assert.ok(
        (await page.evaluate(() => window.ipc)).every((m) => m.startsWith('voice.') && m !== 'voice.install'),
      )
    })
  } finally {
    await browser.close()
  }
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
