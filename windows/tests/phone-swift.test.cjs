'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs'),
  path = require('node:path')
const { createInterface } = require('node:readline')
const { execFileSync, spawn } = require('node:child_process')
const { once } = require('node:events')
const { setup, socket } = require('./phone-support.cjs')
if (process.platform === 'darwin')
  test(
    'Real iPhone Swift core pairs, decrypts and resumes against Windows host',
    { timeout: 120000 },
    async (t) => {
      const { root, phone, life, chats } = setup(t, true)
      const sources = path.resolve(__dirname, '../../ios/Packages/JarvisMobileCore/Sources/JarvisMobileCore')
      const files = [
        'PairingURI',
        'MobileCrypto',
        'MobileJSON',
        'MobileModels',
        'MobileCategories',
        'MobileTransportProtocol',
      ].map((s) => path.join(sources, s + '.swift'))
      const exe = path.join(root, 'iphone')
      execFileSync('swiftc', [
        '-parse-as-library',
        '-target',
        process.arch === 'arm64' ? 'arm64-apple-macosx15.0' : 'x86_64-apple-macosx15.0',
        '-o',
        exe,
        path.join(__dirname, 'phone-client.swift'),
        ...files,
      ])
      await life.handle('todo.save', { text: 'Pending' })
      await life.handle('memory.save', { title: '公开', body: 'Sample' })
      await life.handle('memory.save', { title: '私密', body: 'Hidden', isPrivate: true })
      chats.create({ title: 'Chat' })
      chats.create({ title: 'Work', work: true })
      await phone.handle('configure', { enabled: true })
      const { uri, lan } = await phone.handle('pair')
      const swift = spawn(exe, [], { cwd: root, stdio: ['pipe', 'pipe', 'pipe'] })
      const closed = once(swift, 'close')
      t.after(() => swift.kill())
      let error = ''
      swift.stderr.on('data', (d) => {
        error += d.toString()
      })
      const input = createInterface({ input: swift.stdout })[Symbol.asyncIterator]()
      const next = async () => {
        const row = await input.next()
        if (row.done) throw Error('Swift interoperability failed ' + error.slice(0, 500))
        return JSON.parse(row.value)
      }
      swift.stdin.write(uri + '\n')
      for (let i = 0; i < 2; i++) {
        const peer = await socket(t, lan)
        peer.write(await next())
        swift.stdin.write(JSON.stringify(await peer.next()) + '\n')
        peer.write(await next())
        swift.stdin.write(JSON.stringify(await peer.next()) + '\n')
        assert.deepEqual(await next(), { memories: 1, todos: 1, chats: 1, work: 1 })
        peer.ws.close()
      }
      assert.equal((await closed)[0], 0)
      assert.ok(fs.existsSync(exe))
    },
  )
