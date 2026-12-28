'use strict'
// Create disposable UI history without accessing any installed client or live profile.
const fs = require('node:fs'),
  path = require('node:path'),
  { randomUUID } = require('node:crypto')
function seed(dir, appDir) {
  if (fs.existsSync(dir) && fs.readdirSync(dir).length) throw Error('Seed target must be empty')
  const root = path.resolve(dir)
  if (!path.basename(root).startsWith('UI-QA-')) throw Error('Not a test target')
  const desktop = path.resolve(appDir, 'resources', 'app', 'desktop')
  const { createStore, createChats } = require(path.join(desktop, 'chats.cjs'))
  const { createStore: openLife } = require(path.join(desktop, 'life-store.cjs'))
  const workspace = path.join(root, 'Workspace')
  fs.mkdirSync(workspace, { recursive: true })
  const s = createStore(root),
    l = openLife(root, Date.now)
  const topics = ['people', 'projects', 'tasks', 'life', 'knowledge'],
    names = ['林夏', 'Alex Martin', '周鹿', '陈语安', '夏清', '赵一乐', '杨伊白', '小满']
  l.atomic(() => {
    for (let i = 0; i < 800; i++)
      l.memory({
        title: i < 8 ? names[i] : ['同事', '项目', '交付', '旅行', '学习'][i % 5] + ' ' + i,
        category: i < 8 ? 'people' : topics[i % 5],
        body: '这是脱敏测试样本。周五下午讨论展览策划，整理文档并记录下一次会面的安排。'.repeat(4),
        memoryDomain: i % 5 === 3 ? 'personal' : 'work',
        isPrivate: i % 5 === 3,
      })
    for (let i = 0; i < 180; i++)
      l.todo({ text: '核对展览计划 · 第 ' + (i + 1) + ' 组', priority: 1 + (i % 3) })
  })
  const chats = createChats({ root, store: s, sandbox: true, emit() {} })
  s.put('settings', {
    ...s.prefs(),
    name: 'Taylor',
    guided: {
      chat: true,
      memory: true,
      work: true,
      todos: true,
      review: true,
      dream: true,
      connectors: true,
    },
  })
  const image = 'sample.png'
  fs.copyFileSync(
    path.join(appDir, 'resources', 'app', 'dist', 'icons', 'jarvis.png'),
    path.join(workspace, image),
  )
  fs.writeFileSync(path.join(workspace, 'demo.md'), '# Jarvis 工作计划\n\n- 方案 A\n- 方案 B\n\n$E=mc^2$\n')
  const first = chats.create({ title: 'QA · 6,000 条长会话', agent: 'codex' })
  const board = chats.board({ title: '协作组' })
  s.transaction(() => {
    for (let j = 0; j < 6000; j++) {
      const role = j % 2 ? 'assistant' : 'user'
      const content =
        j +
        1 +
        ' · ' +
        (j % 2
          ? '**进展** 本地模型评估 $x^2+1$，验证表格和中文换行。\n\n- 已完成核对\n- 继续检查结果\n\n'
          : '请核对本轮结果并继续。')
      s.message({
        id: randomUUID(),
        chatId: first.id,
        at: Date.now() - 6000000 + j * 1000,
        role,
        agent: 'codex',
        content,
      })
    }
    for (const [i, agent] of ['codex', 'claude', 'dsh', 'antigravity'].entries()) {
      const prompt = ['模拟提问', '模拟审批', '模拟工具', '模拟子智能体'][i]
      const c = chats.create({ title: 'QA · ' + agent, work: true, board: board.id, agent })
      s.save({ ...c, updated: Date.now() + i * 1000, draft: prompt })
    }
    for (const [i, prompt] of ['模拟慢速', '模拟错误', '模拟工具', '长回复', '模拟提问'].entries()) {
      const c = chats.create({ title: 'QA · ' + prompt })
      s.save({ ...c, updated: Date.now() + 10000 + i * 1000, draft: prompt })
    }
    const media = chats.create({ title: 'QA · 预览与公式' })
    s.save({ ...media, updated: Date.now() + 20000 })
    s.message({
      chatId: media.id,
      id: randomUUID(),
      role: 'assistant',
      agent: 'codex',
      at: Date.now(),
      content:
        '## 文档与预览\n\n[工作计划](demo.md)\n\n$E=mc^2$\n\n![Logo](sample.png)\n\n~~~mermaid\ngraph LR\n A --> B\n~~~',
    })
    s.save({ ...first, updated: Date.now() + 30000 })
  })
  l.db.close()
  s.close()
}
if (require.main === module) seed(process.argv[2], process.argv[3])
module.exports = { seed }
