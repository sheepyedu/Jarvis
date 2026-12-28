'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { pathToFileURL } = require('node:url')
const { createFiles } = require('../desktop/files.cjs')

function files(t) {
  const root = fs.realpathSync(
    fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'audit-files-')),
  )
  const dest = path.join(root, '导出', '另 存.pdf')
  const source = path.join(root, 'Workspace', '报告.pdf')
  let endpoint,
    show = async () => ({ filePath: dest }),
    selected,
    cwd
  fs.mkdirSync(path.dirname(dest))
  const api = createFiles({
    root,
    store: {
      chat: (id) => (id === 'remote' ? { host: {} } : { cwd }),
      attachment: () => false,
    },
    window: () => null,
    dialog: { showSaveDialog: (...args) => show(...args) },
    shell: { showItemInFolder: (file) => (selected = file) },
    protocol: {
      handle(name, fn) {
        assert.equal(name, 'jvasset')
        endpoint = fn
      },
    },
    net: {
      fetch: async (url, options) => {
        selected = { url, ...options }
        return new Response(options.method === 'HEAD' ? null : 'sample', {
          status: options.headers?.Range ? 206 : 200,
        })
      },
    },
  })
  fs.writeFileSync(source, Buffer.alloc(2 * 1024 * 1024 + 17, 73))
  t.after(() => fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 80 }))
  const call = (method, patch = {}) =>
    api.handle(method, { file: 'sandbox:/mnt/data/报告.pdf', chatId: 'local', ...patch })
  return {
    root,
    source,
    dest,
    api,
    call,
    show: (handler) => {
      show = handler
    },
    setCwd: (value) => {
      cwd = value
    },
    selected: () => selected,
    request: (url, options) => endpoint(new Request(url, options)),
    entries: () => fs.readdirSync(path.dirname(dest)),
  }
}
function ioError(code) {
  return Object.assign(Error(code), { code })
}
for (const existing of [false, true]) {
  test('save publishes a complete sibling temporary file by rename, existing=' + existing, async (t) => {
    const { source, dest, call, entries } = files(t)
    if (existing) fs.writeFileSync(dest, 'old')
    const rename = fs.promises.rename
    let published = 0
    t.mock.method(fs.promises, 'rename', async (from, to) => {
      assert.equal(path.dirname(from), path.dirname(dest))
      assert.notEqual(from, dest)
      assert.equal(to, dest)
      assert.deepEqual(fs.readFileSync(from), fs.readFileSync(source))
      if (existing) assert.equal(fs.readFileSync(dest, 'utf8'), 'old')
      else assert.equal(fs.existsSync(dest), false)
      published++
      return rename(from, to)
    })
    assert.equal(await call('save'), true)
    assert.equal(published, 1)
    assert.deepEqual(fs.readFileSync(dest), fs.readFileSync(source))
    assert.deepEqual(entries(), [path.basename(dest)])
  })
}
test('cancel, same pathname, hard link and empty source are safe', async (t) => {
  const { source, dest, show, call } = files(t)
  show(async (_, opts) => {
    assert.equal(opts.defaultPath, '报告.pdf')
    return { filePath: dest, canceled: true }
  })
  assert.equal(await call('save'), false)
  assert.equal(fs.existsSync(dest), false)
  fs.writeFileSync(source, 'keep')
  show(async () => ({ filePath: source }))
  assert.equal(await call('save'), true)
  fs.linkSync(source, dest)
  show(async () => ({ filePath: dest }))
  assert.equal(await call('save'), true)
  assert.equal(fs.readFileSync(source, 'utf8'), 'keep')
  assert.equal(fs.statSync(source).ino, fs.statSync(dest).ino)
  fs.unlinkSync(dest)
  fs.writeFileSync(source, '')
  assert.equal(await call('save'), true)
  assert.equal(fs.statSync(dest).size, 0)
})
test('read-only destination stays unchanged even when its parent directory is writable', async (t) => {
  const { call, dest, entries } = files(t)
  fs.writeFileSync(dest, 'protected')
  fs.chmodSync(dest, 0o444)
  try {
    await assert.rejects(call('save'))
    assert.equal(fs.readFileSync(dest, 'utf8'), 'protected')
    assert.deepEqual(entries(), [path.basename(dest)])
  } finally {
    fs.chmodSync(dest, 0o600)
  }
})
test('transient Windows file locks are retried before announcing success', async (t) => {
  const { call, source, dest } = files(t)
  const rename = fs.promises.rename
  let attempts = 0
  t.mock.method(fs.promises, 'rename', async (...args) => {
    if (++attempts < 3) throw ioError('EBUSY')
    return rename(...args)
  })
  assert.equal(await call('save'), true)
  assert.equal(attempts, 3)
  assert.deepEqual(fs.readFileSync(dest), fs.readFileSync(source))
})
test('failed publication preserves the old file, releases handles and removes the temporary copy', async (t) => {
  const { call, dest, entries } = files(t)
  fs.writeFileSync(dest, 'original')
  t.mock.method(fs.promises, 'rename', async () => {
    throw ioError('ENOSPC')
  })
  await assert.rejects(call('save'))
  assert.equal(fs.readFileSync(dest, 'utf8'), 'original')
  assert.deepEqual(entries(), [path.basename(dest)])
})
test('an exclusive temporary file collision cannot truncate or delete an existing file', async (t) => {
  const { call, dest, entries } = files(t)
  const open = fs.promises.open
  let other
  t.mock.method(fs.promises, 'open', async (filename, mode, ...args) => {
    if (mode === 'wx') {
      other = filename
      fs.writeFileSync(filename, 'external')
    }
    return open(filename, mode, ...args)
  })
  await assert.rejects(call('save'))
  assert.ok(other)
  assert.equal(fs.readFileSync(other, 'utf8'), 'external')
  assert.equal(fs.existsSync(dest), false)
  assert.deepEqual(entries(), [path.basename(other)])
})
test('an edited source during the native save dialog cannot silently replace the selected file', async (t) => {
  const { source, dest, show, call } = files(t)
  show(async () => {
    fs.writeFileSync(source, 'changed while choosing a file')
    return { filePath: dest }
  })
  await assert.rejects(call('save'))
  assert.equal(fs.existsSync(dest), false)
})
test('a literal percent-encoded filename chosen by the user remains intact', async (t) => {
  const { root, api, call } = files(t)
  const file = path.join(root, 'draft%20literal.md')
  fs.writeFileSync(file, 'literal')
  api.grant(file, 'local')
  assert.equal((await call('info', { file, content: true })).content, 'literal')
  await assert.rejects(call('info', { chatId: 'another', file, content: true }))
})
test('workspace and remote scope apply again when a preview URL is used after a cwd change', async (t) => {
  const { root, call, request, setCwd, selected, source } = files(t)
  const { url } = await call('info')
  assert.equal((await request(url, { headers: { Range: 'bytes=0-100' } })).status, 206)
  assert.equal(selected().url, pathToFileURL(source).href)
  assert.deepEqual(selected().headers, { Range: 'bytes=0-100' })
  assert.equal((await request(url, { method: 'POST' })).status, 404)
  const folder = path.join(root, 'other')
  fs.mkdirSync(folder)
  fs.writeFileSync(path.join(folder, '报告.pdf'), 'different')
  setCwd(folder)
  assert.equal((await request(url)).status, 404)
  await assert.rejects(call('info', { chatId: 'remote' }), /远端/)
  await assert.rejects(call('info', { file: '../unapproved.md' }), /工作区/)
})
test('encoded Unicode paths and file URLs work for preview and reveal', async (t) => {
  const { call, selected, source } = files(t)
  const file = path.join(path.dirname(source), '图 1.txt')
  fs.writeFileSync(file, '无损')
  assert.equal(
    (await call('info', { file: encodeURIComponent(path.basename(file)), content: true })).content,
    '无损',
  )
  assert.equal(await call('reveal', { file: pathToFileURL(file).href }), true)
  assert.equal(selected(), file)
})
test('short writes are completed rather than silently truncating an attachment', async (t) => {
  const { call, source, dest } = files(t)
  const open = fs.promises.open
  t.mock.method(fs.promises, 'open', async (...args) => {
    const handle = await open(...args)
    if (args[1] === 'wx') {
      const write = handle.write.bind(handle)
      handle.write = (buf, off, len, position) => write(buf, off, Math.min(len, 97000), position)
    }
    return handle
  })
  await call('save')
  assert.deepEqual(fs.readFileSync(source), fs.readFileSync(dest))
})
test('failure after a partial write removes only our temporary file', async (t) => {
  const { call, dest, entries } = files(t)
  fs.writeFileSync(dest, 'existing')
  const open = fs.promises.open
  t.mock.method(fs.promises, 'open', async (...args) => {
    const handle = await open(...args)
    if (args[1] === 'wx') {
      const write = handle.write.bind(handle)
      handle.write = async (buf, off) => {
        await write(buf, off, 7, null)
        throw ioError('ENOSPC')
      }
    }
    return handle
  })
  await assert.rejects(call('save'), /ENOSPC/)
  assert.equal(fs.readFileSync(dest, 'utf8'), 'existing')
  assert.deepEqual(entries(), [path.basename(dest)])
})
test('destination created during lock retry is never overwritten', async (t) => {
  const { call, dest, entries } = files(t)
  let attempts = 0
  t.mock.method(fs.promises, 'rename', async () => {
    attempts++
    fs.writeFileSync(dest, 'other application')
    throw ioError('EBUSY')
  })
  await assert.rejects(call('save'), /save_changed/)
  assert.equal(attempts, 1)
  assert.equal(fs.readFileSync(dest, 'utf8'), 'other application')
  assert.deepEqual(entries(), [path.basename(dest)])
})
test('directory destination is rejected without altering its contents', async (t) => {
  const { call, dest, entries } = files(t)
  fs.mkdirSync(dest)
  await assert.rejects(call('save'), /save_invalid/)
  assert.deepEqual(entries(), [path.basename(dest)])
  assert.deepEqual(fs.readdirSync(dest), [])
})
function draftFixture(t) {
  const { createStore, createChats } = require('../desktop/chats.cjs')
  const root = fs.realpathSync(
    fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'audit-grants-')),
  )
  let store, chats, resolver
  function restart() {
    store?.close()
    store = createStore(root)
    chats = createChats({ store, sandbox: true, root })
    resolver = createFiles({ store, root, protocol: { handle() {} } })
  }
  restart()
  const file = path.join(root, 'hand picked%20record.txt')
  fs.writeFileSync(file, 'original')
  const { id } = chats.create()
  t.after(() => {
    store.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 80 })
  })
  return {
    file,
    root,
    id,
    restart,
    create: (opts) => chats.create(opts),
    select: (chatId = id) => resolver.grant(file, chatId),
    save: (draftAttachments, chatId = id) => chats.edit(chatId, { draftAttachments }),
    resolve: (chatId = id) => resolver.resolve({ file, chatId }),
  }
}
test('confirmed external draft survives restart only in its original local conversation', (t) => {
  const a = draftFixture(t)
  a.select()
  a.save([a.file])
  const other = a.create({ work: true })
  a.save([a.file], other.id)
  a.restart()
  assert.equal(a.resolve(), a.file)
  assert.throws(() => a.resolve(other.id), /重新选择|select.*again/i)
  a.save([])
  a.restart()
  assert.throws(() => a.resolve(), /工作区/)
})
test('unverified paths in old drafts do not gain access merely from being in the database', (t) => {
  const a = draftFixture(t)
  a.save([a.file])
  a.restart()
  assert.throws(() => a.resolve(), /重新选择.*select.*again/i)
  a.select()
  assert.equal(a.resolve(), a.file)
})
test('replaced files require a fresh deliberate selection, including before restarting', (t) => {
  const a = draftFixture(t)
  a.select()
  a.save([a.file])
  fs.renameSync(a.file, a.file + '.old')
  fs.writeFileSync(a.file, 'original')
  assert.throws(() => a.resolve(), /重新选择.*select.*again/i)
  a.restart()
  assert.throws(() => a.resolve(), /重新选择.*select.*again/i)
  a.select()
  assert.equal(a.resolve(), a.file)
})
test('mobile and remote conversations cannot acquire local draft grants', (t) => {
  const a = draftFixture(t)
  const mobile = a.create({ mobile: true, agent: 'codex', access: 'read' })
  const remote = a.create({ work: true, host: { host: 'sample.example', user: 'demo', port: 22, cwd: '~' } })
  for (const c of [mobile, remote]) {
    a.select(c.id)
    assert.throws(() => a.resolve(c.id))
    a.save([a.file], c.id)
  }
  a.restart()
  for (const c of [mobile, remote]) assert.throws(() => a.resolve(c.id))
})
test('a paused queue rechecks previously selected files before consuming the queued message', async (t) => {
  const { createStore, createChats } = require('../desktop/chats.cjs')
  const root = fs.realpathSync(
    fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'audit-queue-')),
  )
  const file = path.join(root, 'selected.txt')
  fs.writeFileSync(file, 'first')
  const store = createStore(root)
  t.after(() => {
    store.close()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 80 })
  })
  const runs = []
  const agents = {
    run: async (opts) => {
      runs.push(opts.prompt)
      return { text: 'ok' }
    },
  }
  const chats = createChats({
    store,
    sandbox: true,
    agents,
    life: { tools: () => ({ dynamicTools: [] }) },
    root,
  })
  const c = chats.create()
  const files = createFiles({ root, store, protocol: { handle() {} } })
  files.grant(file, c.id)
  store.save({ ...c, queue: [{ id: 'pending', prompt: 'send', attachments: [file] }] })
  fs.renameSync(file, file + '.old')
  fs.writeFileSync(file, 'other')
  const resume = () => chats.handle('resumeQueue', { chatId: c.id, id: 'pending' })
  await assert.rejects(resume(), /重新选择.*select.*again/i)
  assert.deepEqual(runs, [])
  assert.equal(store.chat(c.id).queue.length, 1)
  files.grant(file, c.id)
  await resume()
  await new Promise(setImmediate)
  assert.deepEqual(runs, ['send'])
  assert.equal(store.chat(c.id).queue.length, 0)
})
