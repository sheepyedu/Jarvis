'use strict'
// The Swift client and QA desktop service each use a loopback WebSocket.
// Only Jarvis v1 frames cross the private process pipes. Never print input,
// full exceptions, endpoint URLs, pairing credentials or a child's stderr.
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { once } = require('node:events')
const { spawn } = require('node:child_process')
const { Socket } = require('node:net')
const { WebSocket, WebSocketServer } = require('ws')
const { build, verify, serve, cases } = require('./phone-core.cjs')

const maxFrame = 512 * 1024
const maxLine = 2 * maxFrame + 512
const maxPending = 8 * 1024 * 1024
const verdicts = new Set([
  'pass',
  'shape',
  'state',
  'timeout',
  'lostFinal',
  'metadata',
  'duplicate',
  'leaked',
  'unavailable',
  'busy',
  'not_found',
  'unauthorized',
  'invalid_access',
  'malformed',
  'rpc',
  'offline',
  'transport',
  'decode',
  'failed',
])
function privatePipe(stream) {
  if (stream.isTTY) return false
  // Node exposes Windows child-process pipes as net.Socket. Some Windows
  // pipe handles do not support fstat, so only fall back to it for other FDs.
  if (stream instanceof Socket) return true
  const stat = fs.fstatSync(stream.fd)
  return stat.isFIFO() || stat.isSocket()
}
function check(value) {
  if (!value) throw Error('Invalid QA protocol message')
}
function parse(text) {
  try {
    const value = JSON.parse(text)
    check(value && typeof value === 'object' && !Array.isArray(value))
    return value
  } catch {
    // SyntaxError from JSON.parse can include part of the secret input.
    throw Error('Invalid QA protocol message')
  }
}
// Bound individual lines before parsing. Support split UTF-8 sequences and
// both Windows CRLF and Unix LF without splitting the WebSocket messages.
async function* rows(stream) {
  let rest = Buffer.alloc(0)
  for await (const part of stream) {
    const buf = Buffer.concat([rest, Buffer.from(part)])
    let start = 0,
      end
    while ((end = buf.indexOf(10, start)) >= 0) {
      check(end - start <= maxLine)
      yield parse(buf.toString('utf8', start, end))
      start = end + 1
    }
    rest = buf.subarray(start)
    check(rest.length <= maxLine)
  }
  check(!rest.length)
}
function send(pipe, row) {
  if (pipe.destroyed || pipe.writableEnded) return
  const text = JSON.stringify(row) + '\n'
  check(Buffer.byteLength(text) <= maxLine && pipe.writableLength < maxPending)
  pipe.write(text)
}
function frame(buf, first) {
  check(Buffer.isBuffer(buf) || typeof buf === 'string')
  const text = buf.toString('utf8')
  check(Buffer.byteLength(text) <= maxFrame)
  const kind = parse(text).t
  check(kind === 'enc' || kind === first)
  return text
}
async function limit(task, ms) {
  let timer
  try {
    return await Promise.race([
      task,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(Error('QA timeout')), ms)
      }),
    ])
  } finally {
    clearTimeout(timer)
  }
}
async function host() {
  check(privatePipe(process.stdin) && privatePipe(process.stdout) && process.env.JARVIS_TEST_ROOT)
  let cleanup,
    failed = false,
    ending = false
  const peers = new Map()
  function fail() {
    failed = true
    process.stdin.destroy()
    for (const ws of peers.values()) ws.terminate()
  }
  process.stdout.on('error', fail)
  const watchdog = setTimeout(fail, 180000)
  try {
    const service = await serve({
      after(fn) {
        cleanup = fn
      },
    })
    const { lan } = await service.handle('status')
    check(/^ws:\/\/127\.0\.0\.1:\d+$/.test(lan))
    const { uri } = await service.handle('pair')
    send(process.stdout, { uri })
    for await (const { action, i, data } of rows(process.stdin)) {
      if (action === 'end') {
        ending = true
        break
      }
      check(Number.isSafeInteger(i) && i > 0 && i < 100)
      if (action === 'connect') {
        check(!peers.has(i) && peers.size < 6)
        const ws = new WebSocket(lan, {
          perMessageDeflate: false,
          maxPayload: maxFrame,
          handshakeTimeout: 8000,
        })
        peers.set(i, ws)
        ws.on('error', () => ws.terminate())
        ws.on('close', () => {
          peers.delete(i)
          if (ending || failed) return
          try {
            send(process.stdout, { action: 'closed', i })
          } catch {
            fail()
          }
        })
        ws.on('message', (buf) => {
          if (ending || failed) return
          try {
            send(process.stdout, { action: 'receive', i, data: frame(buf, 'server_hello') })
          } catch {
            fail()
          }
        })
        await once(ws, 'open')
      } else if (action === 'disconnect') peers.get(i)?.close()
      else if (action === 'write') {
        const ws = peers.get(i)
        check(ws?.readyState === WebSocket.OPEN && ws.bufferedAmount < maxPending)
        ws.send(frame(data, 'hello'))
      } else throw Error('Unknown QA operation')
    }
    check(!failed && ending)
  } finally {
    ending = true
    clearTimeout(watchdog)
    for (const ws of peers.values()) ws.terminate()
    await cleanup?.()
  }
}
async function run(spawnHost) {
  const sockets = new Map()
  let seq = 0,
    rx = 0,
    tx = 0,
    remote,
    closed,
    server,
    tmp
  let stage = 'build',
    failed = false,
    ending = false
  function fail() {
    failed = true
    for (const ws of sockets.values()) ws.terminate()
    remote?.stdout?.destroy()
  }
  try {
    tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-mobile-cross-'))
    const binary = build(tmp)
    stage = 'host startup'
    remote = spawnHost()
    remote.on('error', fail)
    closed = new Promise((resolve) => remote.once('close', resolve))
    remote.stderr?.on('error', fail)
    remote.stderr?.resume()
    check(remote.stdin && remote.stdout && !remote.stdin.isTTY && !remote.stdout.isTTY)
    remote.stdin.on('error', fail)
    remote.stdout.on('error', fail)
    const iterator = rows(remote.stdout)
    const first = await limit(iterator.next(), 30000)
    check(!first.done && !failed)
    const { uri } = first.value
    check(typeof uri === 'string' && Buffer.byteLength(uri) <= 8192)
    stage = 'loopback startup'
    server = new WebSocketServer({
      host: '127.0.0.1',
      port: 0,
      path: '/',
      maxPayload: maxFrame,
      perMessageDeflate: false,
      verifyClient: ({ origin }) => !origin && !failed && !ending && sockets.size < 4 && seq < 99,
    })
    server.on('error', fail)
    await limit(once(server, 'listening'), 8000)
    server.on('connection', (ws) => {
      const i = ++seq
      sockets.set(i, ws)
      ws.on('error', () => ws.terminate())
      try {
        send(remote.stdin, { action: 'connect', i })
      } catch {
        return fail()
      }
      ws.on('message', (buf) => {
        if (failed || ending) return
        try {
          send(remote.stdin, { action: 'write', i, data: frame(buf, 'hello') })
          tx++
        } catch {
          fail()
        }
      })
      ws.on('close', () => {
        sockets.delete(i)
        if (failed || ending) return
        try {
          send(remote.stdin, { action: 'disconnect', i })
        } catch {
          fail()
        }
      })
    })
    const relay = async () => {
      for await (const { action, i, data } of iterator) {
        check(Number.isSafeInteger(i) && i > 0 && i <= seq)
        check(action === 'receive' || action === 'closed')
        const ws = sockets.get(i)
        // A delayed close/event from an old connection must not reach its replacement.
        if (!ws || ws.readyState !== WebSocket.OPEN) continue
        if (action === 'receive') {
          check(ws.bufferedAmount < maxPending)
          ws.send(frame(data, 'server_hello'))
          rx++
        } else ws.close()
      }
      if (!ending) fail()
    }
    const done = relay().catch(fail)
    stage = 'Swift verification'
    const start = Date.now()
    const reports = await verify(binary, uri, server.address().port)
    check(!failed)
    stage = 'host shutdown'
    ending = true
    send(remote.stdin, { action: 'end' })
    remote.stdin.end()
    const [exit] = await limit(Promise.all([closed, done]), 20000)
    check(!failed && exit === 0)
    stage = 'results'
    check(seq >= 3 && tx >= seq && rx >= seq)
    const summary = { connections: seq, tx, rx, ms: Date.now() - start, exit }
    console.log(JSON.stringify(summary))
    for (const name of cases) {
      const verdict = reports.get(name)
      // Result strings come from a child process. Log only the known vocabulary.
      console.log(name, verdicts.has(verdict) ? verdict : 'missing')
      if (verdict !== 'pass') process.exitCode = 1
    }
    return { ...summary, passed: cases.every((name) => reports.get(name) === 'pass') }
  } catch {
    throw Error('Mobile QA failed during ' + stage)
  } finally {
    ending = true
    for (const ws of sockets.values()) ws.terminate()
    server?.close()
    if (remote?.stdin?.writable) remote.stdin.end()
    remote?.stdout?.destroy()
    if (closed) {
      try {
        await limit(closed, 3000)
      } catch {
        remote.kill()
        try {
          await limit(closed, 2000)
        } catch {
          remote.kill('SIGKILL')
        }
      }
    }
    if (tmp) {
      try {
        fs.rmSync(tmp, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 })
      } catch {
        throw Error('Mobile QA failed during cleanup')
      }
    }
  }
}
async function demo() {
  check(process.platform === 'darwin')
  const tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-mobile-host-')))
  try {
    await run(() =>
      spawn(process.execPath, [__filename, 'host'], {
        stdio: ['pipe', 'pipe', 'pipe'],
        windowsHide: true,
        env: { PATH: process.env.PATH, HOME: tmp, TMPDIR: tmp, JARVIS_TEST_ROOT: tmp },
      }),
    )
    check(fs.readdirSync(tmp).length === 0)
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true })
  }
}
if (require.main === module) {
  const mode = process.argv[2] || 'host'
  const task = mode === 'demo' ? demo() : mode === 'host' ? host() : Promise.reject(Error('Unknown QA mode'))
  task.catch(() => {
    console.error('Isolated mobile QA failed')
    process.exitCode = 1
  })
}
module.exports = { run }
