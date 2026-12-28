'use strict'
// Synthetic QA only. The invitation travels through pipes, never argv or logs.
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const assert = require('node:assert/strict')
const { once } = require('node:events')
const { spawn, execFileSync } = require('node:child_process')
const { createInterface } = require('node:readline')

const cases = [
  'transport',
  'snapshot',
  'outbox',
  'conflict',
  'proposal',
  'memory',
  'chat',
  'work',
  'workMetadata',
  'workAccess',
  'review',
  'voice16000',
  'voice24000',
]
async function serve(t) {
  const { setup } = require('./phone-support.cjs')
  const getVoice = () => ({
    openMobile: async ({ send }) => ({
      write(pcm) {
        send({ type: 'pcm', pcm: Buffer.from(pcm) })
      },
      close() {},
    }),
  })
  const { phone, life, chats } = setup(t, true, getVoice)
  await life.handle('todo.save', {
    text: 'review this',
    proposal: { signature: 'qa-approval', reason: 'verified' },
  })
  await life.handle('todo.save', { text: 'desktop task' })
  const hidden = await life.handle('memory.save', { title: 'private', category: 'tasks', isPrivate: true })
  await life.handle('todo.save', { text: 'hidden', memoryId: hidden.id })
  await life.handle('memory.save', { title: 'frozen', frozen: true })
  for (let i = 0; i < 5; i++)
    await life.handle('memory.save', { title: 'Page ' + i, body: '样本'.repeat(12000) })
  chats.create({ title: 'Desktop chat' })
  await phone.handle('configure', { enabled: true, name: 'QA Windows' })
  return phone
}
function build(root) {
  assert.equal(process.platform, 'darwin')
  const src = path.resolve(__dirname, '../../ios/Packages/JarvisMobileCore/Sources/JarvisMobileCore')
  const files = [
    'PairingURI',
    'MobileCrypto',
    'MobileJSON',
    'MobileModels',
    'MobileCategories',
    'MobileTransportProtocol',
    'RelayTransportClient',
    'SyncOutboxEngine',
    'SyncProjection',
    'MobilePreviewCache',
    'AdaptiveJitterBuffer',
    'MobileVoicePipeline',
  ]
  const binary = path.join(root, 'phone-business')
  execFileSync(
    'swiftc',
    [
      '-parse-as-library',
      '-swift-version',
      '6',
      '-target',
      (process.arch === 'arm64' ? 'arm64' : 'x86_64') + '-apple-macosx15.0',
      '-o',
      binary,
      path.join(__dirname, 'phone-business.swift'),
      ...files.map((s) => path.join(src, s + '.swift')),
    ],
    { timeout: 100000 },
  )
  return binary
}
async function verify(binary, uri, port) {
  const inURL = new URL(uri)
  assert.ok(inURL.protocol === 'jarvis:' && !inURL.searchParams.has('relay'))
  assert.match(inURL.searchParams.get('lan') || '', /^ws:\/\/127\.0\.0\.1:\d+$/)
  if (port) {
    assert.ok(Number.isSafeInteger(+port) && +port > 0 && +port <= 65535)
    inURL.searchParams.set('lan', 'ws://127.0.0.1:' + port)
  }
  const child = spawn(binary, [], {
    cwd: path.dirname(binary),
    stdio: ['pipe', 'pipe', 'pipe'],
    timeout: 100000,
  })
  const done = once(child, 'close')
  const reports = new Map()
  child.stderr.resume()
  child.stdin.on('error', () => {})
  child.stdin.end((port ? inURL.href : uri) + '\n')
  for await (const line of createInterface({ input: child.stdout })) {
    const row = JSON.parse(line)
    assert.ok(cases.includes(row.name) && !reports.has(row.name))
    reports.set(row.name, row.result)
  }
  const [code] = await done
  assert.equal(code, 0, 'Swift client stopped before all checks finished')
  return reports
}
async function main() {
  const [mode, port] = process.argv.slice(2)
  const lines = createInterface({ input: process.stdin, terminal: false })
  const commands = lines[Symbol.asyncIterator]()
  let cleanup
  const watchdog = setTimeout(() => lines.close(), 240000)
  try {
    if (mode === 'serve') {
      assert.ok(!process.stdout.isTTY && !process.stdin.isTTY, 'Use protected pipes only')
      const phone = await serve({
        after(fn) {
          cleanup = fn
        },
      })
      const status = await phone.handle('status')
      process.stdout.write(JSON.stringify({ port: Number(new URL(status.lan).port) }) + '\n')
      if ((await commands.next()).value !== 'pair') return
      const { uri } = await phone.handle('pair')
      process.stdout.write(uri + '\n')
      await commands.next()
    } else if (mode === 'client') {
      assert.ok(!process.stdin.isTTY, 'Pass the one-time invitation through stdin')
      const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'swift-client-'))
      cleanup = async () => fs.rmSync(root, { recursive: true, force: true })
      const binary = build(root)
      const reports = await verify(binary, (await commands.next()).value, port)
      for (const name of cases) {
        const verdict = reports.get(name)
        console.log(name, verdict || 'missing')
        if (verdict !== 'pass') process.exitCode = 1
      }
    } else throw Error('Expected serve or client')
  } finally {
    clearTimeout(watchdog)
    lines.close()
    await cleanup?.()
  }
}
if (require.main === module)
  main().catch(() => {
    console.error('Interop failed. Check the isolated host, forwarding port and local Swift build.')
    process.exitCode = 1
  })
module.exports = { cases, serve, build, verify }
