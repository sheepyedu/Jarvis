'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')
const os = require('node:os')
const { createAgents } = require('../desktop/agents.cjs')
const waitFor = async (fn) => {
  const start = Date.now()
  while (!fn()) {
    if (Date.now() - start > 10000) throw Error('Missing PTY event')
    await new Promise((r) => setTimeout(r, 20))
  }
}
function nativePty(root) {
  if (process.platform !== 'darwin') return require('node-pty')
  // npm's Mac prebuild may arrive without x on the helper. Copy only the
  // applicable prebuild to the disposable test directory, not the project.
  const from = path.resolve(require.resolve('node-pty'), '../..')
  const native = 'prebuilds/darwin-' + process.arch
  for (const item of ['lib', native])
    fs.cpSync(path.join(from, item), path.join(root, item), { recursive: true })
  fs.chmodSync(path.join(root, native, 'spawn-helper'), 0o700)
  return require(path.join(root, 'lib/index.js'))
}
if (['win32', 'darwin'].includes(process.platform))
  test('Native PTY transport with synthetic command responder', { timeout: 35000 }, async (t) => {
    const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'agent-term-'))
    t.after(() => fs.promises.rm(root, { recursive: true, force: true, maxRetries: 12, retryDelay: 100 }))
    const events = []
    const a = createAgents({
      root,
      sandbox: true,
      ptyModule: nativePty(root),
      emit: (topic, p) => {
        if (topic === 'terminal') events.push(p)
      },
    })
    t.after(() => a.dispose())
    const id = 'trial',
      output = () => events.map((e) => e.data || '').join('')
    const start = await a.handle('terminalStart', { id, cols: 100, rows: 40 })
    assert.equal(start.simulated, true)
    await waitFor(() => output().includes('Jarvis test terminal'))
    await a.handle('terminalSize', { id, cols: 120, rows: 50 })
    await a.handle('terminalInput', { id, data: 'pwd\r' })
    await waitFor(() => output().includes('Workspace'))
    await a.handle('terminalInput', { id, data: 'echo abc123\r' })
    await waitFor(() => output().includes('abc123'))
    await a.handle('terminalInput', { id, data: 'exit\r' })
    await waitFor(() => events.some((e) => e.type === 'exit'))
    assert.equal(events.find((e) => e.type === 'exit').exitCode, 0)
    assert.equal(await a.handle('terminalStop', { id }), false)
  })
