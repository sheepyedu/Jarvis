'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const os = require('node:os')
const fs = require('node:fs')
const path = require('node:path')
const { execFileSync } = require('node:child_process')
const lib = require('../desktop/command-library.cjs')
const { identity, photo } = require('../desktop/identity.cjs')
const { configFor } = require('../desktop/connectors.cjs')
function environment(t) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'J9-'))
  const write = (name, body = 'test') => {
    const f = path.join(root, name)
    fs.mkdirSync(path.dirname(f), { recursive: true })
    fs.writeFileSync(f, body)
  }
  t.after(async () => {
    // Git for Windows writes read-only loose objects. Change only the test's
    // disposable blobs before removing its directory.
    const objects = path.join(root, 'Workspace', '.git', 'objects')
    if (process.platform === 'win32' && fs.existsSync(objects)) {
      for (const rel of fs.readdirSync(objects, { recursive: true })) {
        const blob = path.join(objects, rel)
        if (fs.lstatSync(blob).isFile()) fs.chmodSync(blob, 0o600)
      }
    }
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 6 })
  })
  return { root, write }
}
for (const [agent, dir] of Object.entries({
  codex: '.codex',
  dsh: '.dsh',
  claude: '.claude',
  antigravity: '.gemini',
})) {
  test('R9 · client skills · ' + agent, async (t) => {
    const { root, write } = environment(t)
    write('Workspace/' + dir + '/skills/parity-check/SKILL.md')
    write('Workspace/' + dir + '/skills/unfinished/readme.md')
    write('Workspace/' + dir + '/skills/.hidden/SKILL.md')
    write('Workspace/.claude/commands/dev/build.md')
    write('home/' + dir + '/skills/user/SKILL.md')
    const fixture = { root, sandbox: true, home: path.join(root, 'home') }
    const visible = (await lib.commands({ agent }, fixture)).map((x) => x.name)
    assert.deepEqual(visible, agent === 'claude' ? ['dev:build', 'parity-check'] : ['parity-check'])
    for (const p of [{ mobile: true }, { host: { host: 'example.invalid' } }])
      assert.deepEqual(await lib.commands({ agent, ...p }, fixture), [])
    assert.ok((await lib.commands({ agent }, { ...fixture, sandbox: false })).find((s) => s.name === 'user'))
  })
}
test('R9 · path picker stays in the current workspace', async (t) => {
  const { root, write } = environment(t)
  write('Workspace/plans/checklist.txt')
  write('Workspace/.private/info.txt')
  const opts = { root, sandbox: true }
  assert.deepEqual(await lib.workspace({}, opts), [{ name: 'plans', directory: true }])
  assert.equal(
    path.basename(await lib.workspace({}, opts, ['plans', 'checklist.txt'], true)),
    'checklist.txt',
  )
  for (const parts of [['..'], ['.private'], ['plans/checklist.txt'], ['test\\file'], ['C:'], ['']])
    await assert.rejects(lib.workspace({}, opts, parts))
  for (const c of [{ mobile: true }, { host: 'example' }]) await assert.rejects(lib.workspace(c, opts))
})
test('R9 · Git changes never expose sibling projects', async (t) => {
  const { root, write } = environment(t)
  const cwd = path.join(root, 'Workspace', 'team')
  write('Workspace/team/readme', 'previous')
  write('Workspace/outside', 'excluded')
  const git = (...args) =>
    execFileSync('git', args, { cwd: path.dirname(cwd), windowsHide: true, stdio: 'ignore' })
  try {
    git('init', '-q')
  } catch (e) {
    if (e.code === 'ENOENT') return t.skip('No git executable available')
    throw e
  }
  git('add', '.')
  write('Workspace/team/readme', 'current')
  write('Workspace/outside', 'excluded-again')
  const result = await lib.diff({ work: true, cwd }, { root })
  assert.match(result.staged, /previous/)
  assert.match(result.working, /current/)
  assert(!JSON.stringify(result).includes('excluded'))
  await assert.rejects(lib.diff({ work: true, cwd, host: 'server' }, { root }))
})
test('R9 · database directory and explicit path resolve identically', (t) => {
  const { root, write } = environment(t)
  const def = { id: 'antigravity', fields: [{ type: 'file', key: 'path' }] }
  assert.throws(() => configFor(def, { path: root }), /path/)
  write('conversation_summaries.db')
  assert.deepEqual(
    configFor(def, { path: root }),
    configFor(def, { path: path.join(root, 'conversation_summaries.db') }),
  )
})
test('R9 · custom name, sign-out race, stale read and sandbox isolation', async () => {
  const map = new Map()
  const storage = () => ({
    transaction: (fn) => fn(),
    put: (k, v) => map.set(k, v),
    get: (k, f) => map.get(k) || f,
    prefs: () => map.get('settings') || { name: 'Test Name', lang: 'en' },
  })
  let release,
    reads = 0
  const read = () => {
    reads++
    return new Promise((resolve) => {
      release = resolve
    })
  }
  const client = identity(storage, false, read)
  let pending = client.refresh()
  client.disconnect()
  release({ login: 'ignored' })
  await pending
  assert.equal(client.state().enabled, false)
  pending = client.refresh()
  release({ login: 'active' })
  await pending
  assert.equal(client.display(), 'Test Name')
  client.rename('')
  assert.equal(client.display(), 'active')
  client.disconnect()
  assert.equal(client.display(), os.userInfo().username)
  await assert.rejects(identity(storage, true, read).refresh())
  assert.equal(reads, 2)
  assert.equal(await photo('https://not-an-avatar.invalid/file'), undefined)
})
test('R9 · failed profile writes cannot change the live display name', async () => {
  let refuse = false
  const previous = { name: 'custom', lang: 'en' }
  const storage = {
    transaction: (fn) => fn(),
    put: () => {
      if (refuse) throw Error('disk full')
    },
    get: (k, f) => f,
    prefs: () => previous,
  }
  const p = identity(
    () => storage,
    false,
    async () => ({ login: 'viewer' }),
  )
  await p.refresh()
  refuse = true
  assert.throws(() => p.disconnect(), /disk full/)
  assert.equal(p.state().login, 'viewer')
  assert.equal(p.display(), 'custom')
})
