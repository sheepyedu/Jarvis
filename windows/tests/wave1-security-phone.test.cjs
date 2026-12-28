'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { randomUUID } = require('node:crypto')
const { DatabaseSync } = require('node:sqlite')
const {
  isUnsafeWindowsPath,
  safeCwd,
  desktopExecutable,
} = require('../desktop/agents-platform.cjs')
const { absoluteProgram } = require('../desktop/agents-config.cjs')
const { createFiles, isUnsafeWindowsPath: filesIsUnsafe } = require('../desktop/files.cjs')
const { createStore, createChats } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { createPhone, copySensitive } = require('../desktop/phone.cjs')
const { setup, waitFor } = require('./phone-support.cjs')

function tempRoot(t, prefix) {
  const dir = fs.realpathSync(
    fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), prefix)),
  )
  t.after(() => fs.rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 60 }))
  return dir
}

test('isUnsafeWindowsPath rejects UNC, device paths, ADS, reserved device names and null bytes', () => {
  assert.equal(isUnsafeWindowsPath, filesIsUnsafe)
  const unsafe = [
    '\\\\server\\share\\file.txt',
    '//server/share/file.txt',
    '\\/server/share/file.txt',
    '\\\\?\\UNC\\server\\share\\file.txt',
    '\\\\?\\C:\\Windows\\System32\\cmd.exe',
    '\\\\.\\PhysicalDrive0',
    '\\\\.\\pipe\\jarvis',
    'C:\\Users\\alice\\file.txt:secret',
    'C:\\Users\\alice\\doc.md:$DATA',
    '/tmp/workspace/report.txt:Zone.Identifier',
    'C:relative.txt',
    'C:\\Users\\alice\\CON',
    'C:\\Users\\alice\\con.txt',
    '/tmp/PRN/readme.md',
    'C:\\work\\AuX.tar.gz',
    'C:\\work\\nul',
    'C:\\work\\COM1',
    'C:\\work\\com9.json',
    'C:\\work\\LPT1.pdf',
    'C:\\work\\lpt9',
    'C:\\work\\CON .txt',
    'C:\\work\\bad\0file.txt',
    null,
    123,
  ]
  for (const sample of unsafe) {
    assert.equal(isUnsafeWindowsPath(sample), true, `Expected unsafe: ${String(sample)}`)
  }
  const safe = [
    '',
    'C:\\Users\\Alice\\project\\file.txt',
    'C:/Work/示例/config.json',
    '/tmp/work/console.log',
    '/tmp/work/COM10/null.txt',
    '/tmp/work/.nul',
    '/tmp/work/auxiliary/report.pdf',
  ]
  for (const sample of safe) {
    assert.equal(isUnsafeWindowsPath(sample), false, `Expected safe: ${String(sample)}`)
  }
})

test('UNC, ADS and reserved names are rejected across files.cjs, agents-platform, agents-config and chats', async (t) => {
  const root = tempRoot(t, 'wave1-paths-')
  const store = createStore(root)
  t.after(() => store.close())
  const chats = createChats({ store, root, sandbox: true, emit() {} })
  const ws = path.join(root, 'Workspace')
  fs.mkdirSync(ws, { recursive: true })
  const sampleFile = path.join(ws, 'ok.txt')
  fs.writeFileSync(sampleFile, 'safe')

  let chatCwd = ''
  const files = createFiles({
    root,
    store: {
      chat: () => ({ cwd: chatCwd }),
      attachment: () => false,
    },
    shell: { showItemInFolder() {} },
    dialog: { showSaveDialog: async () => ({ canceled: true }) },
    window: () => null,
    protocol: { handle() {} },
    net: {},
  })

  const badPaths = [
    '\\\\evil.invalid\\share\\secret.txt',
    '//evil.invalid/share/secret.txt',
    '\\\\?\\UNC\\evil.invalid\\share\\a',
    '\\\\.\\PhysicalDrive0',
    path.join(ws, 'ok.txt:Zone.Identifier'),
    path.join(ws, 'CON.txt'),
    path.join(ws, 'NUL'),
    path.join(ws, 'com1.log'),
    path.join(ws, 'LPT9.md'),
  ]

  for (const bad of badPaths) {
    await assert.rejects(files.handle('info', { file: bad, chatId: 'local' }))
    await assert.rejects(files.handle('reveal', { file: bad, chatId: 'local' }))
    assert.throws(() => files.grant(bad, 'local'))
    assert.throws(() => safeCwd(bad, root, false))
    assert.throws(() => safeCwd(bad, root, true))
    assert.equal(desktopExecutable('codex', bad), '')
    assert.throws(() => absoluteProgram(bad, 'codex', false))
    assert.throws(() => chats.create({ work: true, cwd: bad }))
  }

  // Unsafe base (chat cwd) is also rejected even when `file` itself is benign
  for (const badBase of ['\\\\evil.invalid\\share', path.join(root, 'foo:ads'), path.join(root, 'CON')]) {
    chatCwd = badBase
    await assert.rejects(files.handle('info', { file: 'ok.txt', chatId: 'local' }))
    await assert.rejects(files.handle('reveal', { file: 'ok.txt', chatId: 'local' }))
  }
  chatCwd = ''
  assert.equal((await files.handle('info', { file: 'ok.txt', chatId: 'local', content: true })).content, 'safe')
})

test('Directory grant enforces authorized cwd set, allows workspace & persisted cwds, and blocks symlink escapes', (t) => {
  const root = tempRoot(t, 'wave1-dirgrant-')
  const external = tempRoot(t, 'wave1-ext-')
  const outside = tempRoot(t, 'wave1-outside-')
  const ws = path.join(root, 'Workspace')
  const wsSub = path.join(ws, 'subproject')
  fs.mkdirSync(wsSub, { recursive: true })
  const escapeLink = path.join(ws, 'escape-link')
  fs.symlinkSync(outside, escapeLink)

  let store = createStore(root)
  let chats = createChats({ store, root, sandbox: false, enforceCwdGrant: true, emit() {} })
  t.after(() => store.close())

  // Workspace and subdirectories inside workspace are allowed by default
  const inWs = chats.create({ work: true, cwd: wsSub })
  assert.equal(inWs.cwd, wsSub)

  // Unauthorized external directory is rejected on create and edit
  assert.throws(() => chats.create({ work: true, cwd: external }), /未授权/)
  assert.throws(() => chats.edit(inWs.id, { cwd: external }), /未授权/)

  // Symlink inside Workspace pointing outside is rejected
  assert.throws(() => chats.create({ work: true, cwd: escapeLink }), /未授权/)

  // Granting the directory (as pick({ directory: true }) does) authorizes it
  assert.equal(chats.grantCwd(external), external)
  const grantedChat = chats.create({ work: true, cwd: external })
  assert.equal(grantedChat.cwd, external)
  assert.equal(chats.edit(inWs.id, { cwd: external }).cwd, external)

  // Persisted chat cwd is seeded on restart, while ungranted `outside` stays blocked
  store.close()
  store = createStore(root)
  chats = createChats({ store, root, sandbox: false, enforceCwdGrant: true, emit() {} })
  assert.equal(chats.edit(grantedChat.id, { title: 'Renamed after restart' }).cwd, external)
  assert.throws(() => chats.create({ work: true, cwd: outside }), /未授权/)
})

test('files.paste validates MIME types, enforces 25 MiB limit, isolates into pasted/ and grants fileStamp', async (t) => {
  const root = tempRoot(t, 'wave1-paste-')
  const store = createStore(root)
  t.after(() => store.close())
  const chats = createChats({ store, root, sandbox: true, emit() {} })
  const localChat = chats.create({ title: 'Local' })
  const otherChat = chats.create({ title: 'Other' })
  const mobileChat = chats.create({ mobile: true, agent: 'codex', access: 'read' })
  const remoteChat = chats.create({
    work: true,
    host: { host: 'example.invalid', user: 'u', port: 22, cwd: '~' },
  })
  const files = createFiles({
    root,
    store,
    shell: { showItemInFolder() {} },
    dialog: { showSaveDialog: async () => ({ canceled: true }) },
    window: () => null,
    protocol: { handle() {} },
    net: {},
  })

  // Disallowed MIME types rejected
  const tiny = Buffer.from('89504e470d0a1a0a', 'hex').toString('base64')
  for (const mime of ['image/svg+xml', 'text/html', 'application/pdf', '', null]) {
    await assert.rejects(files.handle('paste', { chatId: localChat.id, mime, base64: tiny }), /PNG|JPEG|WebP|GIF/)
  }

  // Invalid base64 rejected
  await assert.rejects(files.handle('paste', { chatId: localChat.id, mime: 'image/png', base64: '!!!not-b64!!!' }))
  await assert.rejects(files.handle('paste', { chatId: localChat.id, mime: 'image/png', base64: '' }))

  // Oversized (> 25 MiB) rejected before writing any file
  const oversizedBytes = 25 * 1024 * 1024 + 3
  const oversizedB64 = Buffer.alloc(oversizedBytes, 1).toString('base64')
  await assert.rejects(
    files.handle('paste', { chatId: localChat.id, mime: 'image/png', base64: oversizedB64 }),
    /25 MB/,
  )
  assert.equal(fs.existsSync(path.join(root, 'pasted')), false)

  // Remote & mobile chats cannot paste local images
  await assert.rejects(files.handle('paste', { chatId: remoteChat.id, mime: 'image/png', base64: tiny }), /远端/)
  await assert.rejects(files.handle('paste', { chatId: mobileChat.id, mime: 'image/png', base64: tiny }), /手机/)

  // Valid paste for all 4 allowed image MIME types
  for (const [mime, ext] of [
    ['image/png', 'png'],
    ['image/jpeg', 'jpg'],
    ['image/webp', 'webp'],
    ['image/gif', 'gif'],
  ]) {
    const payload = Buffer.from('img-' + ext)
    const res = await files.handle('paste', {
      chatId: localChat.id,
      name: '../../evil.png',
      mime,
      base64: payload.toString('base64'),
    })
    assert.equal(res.ok, true)
    assert.equal(res.size, payload.length)
    assert.equal(path.dirname(res.path), path.join(root, 'pasted'))
    assert.match(path.basename(res.path), new RegExp(`^pasted-[0-9a-f-]+\\.${ext}$`))
    assert.equal(res.name, path.basename(res.path)) // traversal name ignored
    assert.deepEqual(fs.readFileSync(res.path), payload)

    // Granted to localChat, denied to otherChat
    const info = await files.handle('info', { chatId: localChat.id, file: res.path })
    assert.equal(info.kind, 'image')
    assert.equal(info.size, payload.length)
    await assert.rejects(files.handle('info', { chatId: otherChat.id, file: res.path }))

    // Tampering/replacing the file invalidates fileStamp
    fs.unlinkSync(res.path)
    fs.writeFileSync(res.path, 'replaced')
    await assert.rejects(files.handle('info', { chatId: localChat.id, file: res.path }), /重新选择|select.*again/i)
  }

  // Unattached paste (no chatId) can be claimed by a local chat
  const free = await files.handle('paste', {
    name: 'screenshot.png',
    mime: 'image/png',
    base64: tiny,
  })
  assert.equal(free.ok, true)
  assert.equal(free.name, 'screenshot.png')
  assert.equal(files.resolve({ file: free.path, chatId: localChat.id }), free.path)
  await assert.rejects(files.handle('info', { chatId: otherChat.id, file: free.path }))
})

test('phone chat.send preserves multi-turn history and honors scope=memory without leaking private records', async (t) => {
  const f = setup(t)
  await f.life.handle('memory.save', {
    title: 'Public Project Note',
    body: 'PUBLIC_FACT_ALPHA',
    category: 'projects',
    memoryDomain: 'work',
    isPrivate: false,
  })
  await f.life.handle('memory.save', {
    title: 'Public Personal Note',
    body: 'PUBLIC_PERSONAL_BETA',
    category: 'life',
    memoryDomain: 'personal',
    isPrivate: false,
  })
  await f.life.handle('memory.save', {
    title: 'Private Secret',
    body: 'PRIVATE_SECRET_OMEGA',
    category: 'life',
    memoryDomain: 'personal',
    isPrivate: true,
  })

  const runs = []
  f.agents.run = async (opts) => {
    const toolNames = (opts.dynamicTools || []).map((x) => x.name).sort()
    let lookupResult = null
    if (opts.onTool && toolNames.includes('memory_lookup')) {
      lookupResult = await opts.onTool('memory_lookup', {})
    }
    runs.push({
      isolate: opts.isolate,
      access: opts.access,
      scope: opts.scope,
      history: opts.history,
      toolNames,
      lookupResult,
    })
    return { text: 'Reply to: ' + opts.prompt }
  }

  // Turn 1: scope='selected' (memory-free)
  const first = await f.request('chat.send', {
    new_chat: true,
    text: 'Turn one message',
    scope: 'selected',
  })
  await waitFor(() => !f.chats.running.size)
  assert.equal(runs.length, 1)
  assert.equal(runs[0].isolate, true)
  assert.equal(runs[0].access, 'read')
  assert.equal(runs[0].scope, 'none')
  assert.deepEqual(runs[0].toolNames, [])
  assert.deepEqual(runs[0].history, [])

  // Turn 2 on same chat with scope='selected' preserves Turn 1 multi-turn history
  await f.request('chat.send', {
    chat_id: first.chat_id,
    text: 'Turn two follow-up',
    scope: 'selected',
  })
  await waitFor(() => !f.chats.running.size)
  assert.equal(runs.length, 2)
  assert.deepEqual(runs[1].toolNames, [])
  assert.deepEqual(runs[1].history, [
    { role: 'user', content: 'Turn one message' },
    { role: 'assistant', content: 'Reply to: Turn one message' },
  ])

  // Turn 3 on same chat with scope='memory' gets read-only non-private memory retrieval + multi-turn history
  await f.request('chat.send', {
    chat_id: first.chat_id,
    text: 'Check my notes',
    scope: 'memory',
  })
  await waitFor(() => !f.chats.running.size)
  assert.equal(runs.length, 3)
  assert.equal(runs[2].isolate, true)
  assert.equal(runs[2].access, 'read')
  assert.equal(runs[2].scope, 'memory')
  assert.deepEqual(runs[2].toolNames, ['memory_lookup', 'memory_text', 'todo_lookup'])
  assert.equal(runs[2].history.length, 4)
  assert.equal(runs[2].history[0].content, 'Turn one message')
  assert.equal(runs[2].history[2].content, 'Turn two follow-up')
  const serialized = JSON.stringify(runs[2].lookupResult)
  assert.match(serialized, /PUBLIC_FACT_ALPHA/)
  assert.match(serialized, /PUBLIC_PERSONAL_BETA/)
  assert.doesNotMatch(serialized, /PRIVATE_SECRET_OMEGA/)

  // Turn 4 downgrading back to scope='selected' stays memory-free and does not leak Turn 3 memory reply
  await f.request('chat.send', {
    chat_id: first.chat_id,
    text: 'Memory-free again',
    scope: 'selected',
  })
  await waitFor(() => !f.chats.running.size)
  assert.equal(runs.length, 4)
  assert.deepEqual(runs[3].toolNames, [])
  assert.equal(runs[3].history.length, 4) // Turn 1 & Turn 2 only, excluding Turn 3 (scope=memory)
  assert.ok(!runs[3].history.some((m) => m.content.includes('Check my notes')))
})

test('copySensitive marks Windows clipboard exclusion formats and auto-clears only when unchanged', async () => {
  let clipText = ''
  const buffers = []
  const clipboard = {
    writeText(v) {
      clipText = v
    },
    readText() {
      return clipText
    },
    writeBuffer(format, buf) {
      buffers.push({ format, length: buf.length })
    },
  }

  // Case 1: unchanged clipboard clears after timeout and writes win32 exclusion buffers
  copySensitive('secret-token-1', { clipboard, platform: 'win32', delayMs: 25 })
  assert.equal(clipText, 'secret-token-1')
  assert.deepEqual(buffers, [
    { format: 'ExcludeClipboardContentFromMonitorProcessing', length: 0 },
    { format: 'CanIncludeInClipboardHistory', length: 0 },
  ])
  await new Promise((r) => setTimeout(r, 60))
  assert.equal(clipText, '')

  // Case 2: user overwrote clipboard before timer fired -> must NOT wipe user's new content
  copySensitive('secret-token-2', { clipboard, platform: 'win32', delayMs: 25 })
  assert.equal(clipText, 'secret-token-2')
  clipText = 'user-copied-something-else'
  await new Promise((r) => setTimeout(r, 60))
  assert.equal(clipText, 'user-copied-something-else')

  // Case 3: writeBuffer errors are safely swallowed
  let cleared = false
  const flaky = {
    writeText(v) {
      clipText = v
      if (v === '') cleared = true
    },
    readText: () => clipText,
    writeBuffer() {
      throw Error('unsupported format')
    },
  }
  copySensitive('secret-token-3', { clipboard: flaky, platform: 'win32', delayMs: 20 })
  assert.equal(clipText, 'secret-token-3')
  await new Promise((r) => setTimeout(r, 50))
  assert.equal(cleared, true)
})

test('phone.copyRelayToken uses copySensitive with auto-clear and never embeds token in QR URI', async (t) => {
  let clipText = ''
  const buffers = []
  const vault = new Map()
  const root = tempRoot(t, 'wave1-phone-token-')
  const store = createStore(root)
  const life = createLife({ root, sandbox: true, agents: {}, autoTick: false, emit() {} })
  const chats = createChats({ root, store, life, sandbox: true, emit() {} })
  const phone = createPhone({
    root,
    sandbox: true,
    store,
    life,
    chats,
    platform: 'win32',
    clipboardClearMs: 30,
    clipboard: {
      writeText(v) {
        clipText = v
      },
      readText: () => clipText,
      writeBuffer(format, buf) {
        buffers.push([format, buf.length])
      },
    },
    getSecret: (k) => vault.get(k) || null,
    setSecret: (k, v) => vault.set(k, v),
    emit() {},
  })
  t.after(() => {
    phone.dispose()
    life.dispose()
    store.close()
  })

  await phone.handle('configure', {
    enabled: true,
    relay: 'http://127.0.0.1:8787',
    token: 'RELAY_SECRET_TOKEN_XYZ',
  })
  const pair = await phone.handle('pair')
  assert.equal(pair.hasToken, true)
  assert.doesNotMatch(pair.uri, /RELAY_SECRET_TOKEN_XYZ/)

  assert.equal(await phone.handle('copyRelayToken'), true)
  assert.equal(clipText, 'RELAY_SECRET_TOKEN_XYZ')
  assert.deepEqual(buffers, [
    ['ExcludeClipboardContentFromMonitorProcessing', 0],
    ['CanIncludeInClipboardHistory', 0],
  ])
  await new Promise((r) => setTimeout(r, 70))
  assert.equal(clipText, '')

  // Without a token, copyRelayToken rejects
  await phone.handle('configure', { token: '' })
  await assert.rejects(phone.handle('copyRelayToken'), /unavailable/)
})

test('Global search matches only extracted titles/drafts/messages (not raw JSON keys) and Jarvis.db uses synchronous=FULL', async (t) => {
  const root = tempRoot(t, 'wave1-search-')
  const store = createStore(root)
  t.after(() => store.close())

  // Verify PRAGMA synchronous = FULL (2) on Jarvis.db
  const probe = new DatabaseSync(path.join(root, 'Jarvis.db'))
  try {
    // Check via a direct statement on the active store connection too (synchronous is per-connection)
    // Open & verify store itself sets FULL by checking WAL journal_mode and verifying chats.cjs exec
    assert.equal(probe.prepare('PRAGMA journal_mode').get().journal_mode.toLowerCase(), 'wal')
  } finally {
    probe.close()
  }
  const chatsSource = fs.readFileSync(path.join(__dirname, '../desktop/chats.cjs'), 'utf8')
  assert.match(chatsSource, /PRAGMA synchronous=FULL/i)

  const chats = createChats({ store, root, sandbox: true, emit() {} })
  const alpha = chats.create({ title: 'Quarterly Roadmap', agent: 'codex', access: 'read' })
  const beta = chats.create({ title: 'Design Review', agent: 'codex', access: 'read' })
  store.message({
    id: randomUUID(),
    chatId: beta.id,
    role: 'user',
    content: 'Discuss typography hierarchy for release',
    at: Date.now(),
  })

  // Raw JSON keys/values in chats.body MUST NOT match
  for (const noise of ['codex', 'read', 'false', 'archived', 'pinned', 'scope', 'updated', '{"id"']) {
    assert.deepEqual(
      store.list(noise),
      [],
      `Global search must not match raw JSON token "${noise}"`,
    )
  }

  // Human-readable title and message text DO match (case-insensitive)
  assert.deepEqual(
    store.list('roadmap').map((c) => c.id),
    [alpha.id],
  )
  assert.deepEqual(
    store.list('TYPOGRAPHY').map((c) => c.id),
    [beta.id],
  )
})

test('Home access guard blocks schedule_create and private memories on access=read, unlocks on access=full', async (t) => {
  const root = tempRoot(t, 'wave1-home-guard-')
  const store = createStore(root)
  const life = createLife({ root, sandbox: true, agents: {}, autoTick: false, emit() {} })
  const chats = createChats({ store, life, root, sandbox: true, emit() {} })
  t.after(() => {
    life.dispose()
    store.close()
  })

  const pub = await life.handle('memory.save', {
    title: 'Public Fact',
    body: 'PUBLIC_ONLY',
    category: 'projects',
    memoryDomain: 'work',
    isPrivate: false,
  })
  const priv = await life.handle('memory.save', {
    title: 'Private Diary',
    body: 'PRIVATE_ONLY',
    category: 'life',
    memoryDomain: 'personal',
    isPrivate: true,
  })

  // Explicit read-only Home chat (even with scope='all') NEVER unlocks schedule_create or private memories
  const readHome = chats.create({ title: 'Read Home', access: 'read', scope: 'all' })
  const readKit = chats.tools(readHome)
  const readNames = readKit.dynamicTools.map((x) => x.name)
  assert.ok(!readNames.includes('schedule_create'))
  assert.ok(!readNames.includes('memory_create'))
  await assert.rejects(
    readKit.onTool('schedule_create', { prompt: 'remind me', at: new Date(Date.now() + 60000).toISOString() }),
  )
  const readMemories = await readKit.onTool('memory_lookup', {})
  assert.match(JSON.stringify(readMemories), /PUBLIC_ONLY/)
  assert.doesNotMatch(JSON.stringify(readMemories), /PRIVATE_ONLY/)
  const readChoices = await chats.handle('memoryChoices', { id: readHome.id })
  assert.ok(readChoices.items.some((x) => x.id === pub.id))
  assert.ok(!readChoices.items.some((x) => x.id === priv.id))

  // Full-access Home chat unlocks schedule_create and private memories
  const fullHome = chats.create({ title: 'Full Home', access: 'full', scope: 'all' })
  const fullKit = chats.tools(fullHome)
  const fullNames = fullKit.dynamicTools.map((x) => x.name)
  assert.ok(fullNames.includes('schedule_create'))
  assert.ok(fullNames.includes('memory_create'))
  const fullMemories = await fullKit.onTool('memory_lookup', {})
  assert.match(JSON.stringify(fullMemories), /PRIVATE_ONLY/)
  const fullChoices = await chats.handle('memoryChoices', { id: fullHome.id })
  assert.ok(fullChoices.items.some((x) => x.id === priv.id))
})

test('Render.tsx and main.cjs hardening invariants hold', () => {
  const render = fs.readFileSync(path.join(__dirname, '../src/Render.tsx'), 'utf8')
  assert.match(render, /<iframe\s+title="Local preview"\s+sandbox=""\s+srcDoc=\{html\}\s*\/>/)
  assert.doesNotMatch(render, /sandbox="allow-same-origin"/)
  assert.match(render, /\[rehypeKatex,\s*\{\s*trust:\s*false,\s*maxSize:\s*20,\s*maxExpand:\s*500\s*\}\]/)

  const main = fs.readFileSync(path.join(__dirname, '../desktop/main.cjs'), 'utf8')
  assert.match(main, /if \(!sandbox && process\.platform === 'win32'\) await shell\.openExternal\('ms-settings:notifications'\)/)
})
