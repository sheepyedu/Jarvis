'use strict'
// Deterministic adapter and socket events only. No interface inspection,
// actual listeners, relay traffic, stored credentials or phone are needed.
const test = require('node:test')
const assert = require('node:assert/strict')
const { EventEmitter } = require('node:events')
const os = require('node:os')
const sent = []
const listening = []
class Server extends EventEmitter {
  constructor(options) {
    super()
    this.options = options
    listening.push(this)
    queueMicrotask(() => this.emit('listening'))
  }
  address() {
    return { port: this.options.port || 44444 }
  }
  close() {
    this.closed = true
    this.emit('close')
  }
}
class Socket extends EventEmitter {
  static OPEN = 1
  constructor(url) {
    super()
    this.readyState = 1
    this.bufferedAmount = 0
    this.url = url
    this.frames = []
    if (url) sent.push(this)
  }
  send(raw) {
    this.frames.push(JSON.parse(raw))
  }
  deliver(frame) {
    this.emit('message', Buffer.from(JSON.stringify(this.url ? { cid: 'QA-phone', frame } : frame)))
    const reply = this.frames.shift()
    return this.url ? reply?.frame : reply
  }
  close() {
    this.terminate()
  }
  ping() {}
  status(online = true) {
    this.emit('message', Buffer.from(JSON.stringify({ t: 'relay_status', host_online: online, clients: 0 })))
  }
  terminate() {
    if (this.readyState === 3) return
    this.readyState = 3
    this.emit('close')
  }
}
// Substitute only this gateway import. Never accidentally use real sockets
// if another test already imported phone.cjs in the same Node process.
function simulatedPhone() {
  const transport = require.resolve('ws')
  const gateway = require.resolve('../desktop/phone.cjs')
  const prior = [require.cache[transport], require.cache[gateway]]
  try {
    delete require.cache[gateway]
    require.cache[transport] = { loaded: true, exports: { WebSocketServer: Server, WebSocket: Socket } }
    return require(gateway).createPhone
  } finally {
    for (const [i, file] of [transport, gateway].entries()) {
      if (prior[i]) require.cache[file] = prior[i]
      else delete require.cache[file]
    }
  }
}
const createPhone = simulatedPhone()

const first = '192.168.1.22',
  second = '10.0.0.81'
async function setup(t, options = {}, sandbox = false, vault = {}, services = {}) {
  sent.length = 0
  listening.length = 0
  let adapters = [first]
  let changes = 0
  t.mock.method(os, 'networkInterfaces', () => ({
    QA: adapters.map((address) => ({ family: 'IPv4', address, internal: false })),
  }))
  t.mock.method(os, 'hostname', () => 'QA')
  t.mock.timers.enable({ apis: ['Date', 'setInterval'], now: Date.now() })
  const phone = createPhone({
    sandbox,
    clipboard: {
      writeText(text) {
        vault.clipboard = text
      },
    },
    store: { get: (_, v) => v, put: () => {} },
    ...services,
    getSecret: () => vault.value || null,
    setSecret(_, value) {
      if (vault.fail) throw new Error('QA failure')
      vault.value = value
    },
    emit() {
      changes++
    },
  })
  t.after(() => phone.dispose())
  if (options !== null) await phone.handle('configure', { enabled: true, ...options })
  const status = () => phone.handle('status')
  return {
    phone,
    status,
    changes: () => changes,
    adapters: (...values) => (adapters = values),
    tick: async (ms = 5000) => {
      t.mock.timers.tick(ms)
      await Promise.resolve()
      return status()
    },
  }
}

test('automatic bind follows DHCP, keeps a valid bind on reorder and invalidates stale invitations', async (t) => {
  const { phone, status, adapters, tick } = await setup(t)
  const invite = await phone.handle('pair')
  assert.equal(new URL(invite.uri).searchParams.get('lan'), 'ws://' + first + ':47910')
  adapters(second, first)
  assert.equal((await tick()).lan, invite.lan)
  assert.equal(listening.length, 1)
  adapters(second)
  const fresh = await tick()
  assert.equal(listening[0].closed, true)
  assert.equal(fresh.lan, 'ws://' + second + ':47910')
  assert.equal(fresh.lanChanged, true)
  assert.equal(fresh.qr, null)
  assert.equal(fresh.issue, '')
  assert.equal(listening[1].options.host, second)
  assert.equal(listening[1].options.verifyClient({ origin: 'https://invalid.example' }), false)
  const next = await phone.handle('pair')
  assert.equal(new URL(next.uri).searchParams.get('lan'), fresh.lan)
  assert.notEqual(next.uri, invite.uri)
  assert.equal((await status()).lanChanged, false)
})

test('manual address fails closed, reconnects only to selected address and clears the error', async (t) => {
  const { phone, adapters, tick, status, changes } = await setup(t, { address: first })
  await phone.handle('pair')
  adapters(second)
  const start = changes()
  await assert.rejects(phone.handle('pair'), /unavailable/)
  const offline = await status()
  assert.equal(offline.address, first)
  assert.equal(offline.issue, 'network')
  assert.equal(offline.lan, '')
  assert.equal(offline.qr, null)
  assert.ok(changes() > start)
  await tick(20000)
  assert.equal(listening.length, 1)
  adapters(second, first)
  const online = await tick()
  assert.equal(online.issue, '')
  assert.equal(online.lan, 'ws://' + first + ':47910')
  assert.equal(online.lanChanged, false)
})

test('link loss closes local peers without dropping an established relay or auto-pairing', async (t) => {
  const { phone, adapters, tick } = await setup(t, { relay: 'https://qa.invalid' })
  sent[0].status()
  const local = new EventEmitter()
  local.terminate = () => {
    local.closed = true
  }
  listening[0].emit('connection', local)
  await phone.handle('pair')
  adapters()
  const down = await tick()
  assert.equal(local.closed, true)
  assert.equal(down.issue, 'network')
  assert.equal(down.relayOnline, true)
  assert.equal(sent[0].readyState, 1)
  assert.equal(down.qr, null)
  adapters(second)
  const up = await tick()
  assert.equal(up.issue, '')
  assert.equal(up.relayOnline, true)
  assert.equal(up.qr, null)
})

test('sandbox remains bound to loopback, including after simulated network loss', async (t) => {
  const { adapters, tick } = await setup(t, {}, true)
  adapters()
  assert.equal((await tick(90000)).lan, 'ws://127.0.0.1:44444')
  assert.equal(listening.length, 1)
})

for (const [code, reason] of [
  ['ENOTFOUND', 'relay_dns'],
  ['ECONNREFUSED', 'relay_refused'],
  ['ENETDOWN', 'relay_offline'],
  ['CERT_HAS_EXPIRED', 'relay_tls'],
  ['ETIMEDOUT', 'relay_timeout'],
  [401, 'relay_auth'],
  [403, 'relay_auth'],
  [429, 'relay_rate'],
  [503, 'relay_server'],
  [302, 'relay_redirect'],
])
  test('relay upgrade ' + code + ' reports only a safe reason and clears on host readiness', async (t) => {
    const { status, tick } = await setup(t, { relay: 'https://qa.invalid' })
    const failed = sent[0]
    const error =
      typeof code === 'number'
        ? Error('Unexpected server response: ' + code)
        : Object.assign(Error('QA-REDACT-ME'), { code })
    failed.emit('error', error)
    const down = await status()
    assert.equal(down.relayOnline, false)
    assert.equal(down.relayIssue, reason)
    assert.equal(down.issue, '')
    assert.doesNotMatch(JSON.stringify(down), /QA-REDACT-ME/)
    const pending = await tick(1000)
    assert.equal(sent.length, 2)
    assert.equal(pending.relayIssue, reason)
    sent[1].status()
    failed.status(false)
    const ready = await status()
    assert.equal(ready.relayOnline, true)
    assert.equal(ready.relayIssue, '')
  })

test('relay status timeout is distinct from a pairing room error and from push receipts', async (t) => {
  const { phone, status, tick } = await setup(t, { relay: 'https://qa.invalid' })
  sent[0].status()
  await phone.handle('pair')
  const down = await tick(12000)
  assert.equal(down.relayOnline, true)
  assert.equal(down.relayIssue, '')
  assert.equal(down.pairingIssue, 'relay_timeout')
  await tick(1000)
  sent.at(-1).status()
  assert.equal((await status()).pairingIssue, '')
  sent[0].terminate()
  assert.equal((await status()).relayIssue, 'relay_unknown')
  const disabled = await phone.handle('configure', { enabled: false })
  assert.equal(disabled.relayIssue, '')
  assert.equal(disabled.pairingIssue, '')
})

test('production rejects loopback and unspecified addresses, even for TLS and IPv4 shorthand', async (t) => {
  const { phone, status } = await setup(t)
  for (const relay of [
    'http://127.0.0.1:47910',
    'ws://localhost',
    'https://LOCALHOST.',
    'https://app.localhost',
    'https://127.2',
    'https://2130706433',
    'wss://127.10.3.12',
    'https://[::1]',
    'wss://[::ffff:127.0.0.1]',
    'https://0.0.0.0',
    'https://[::]',
  ]) {
    await assert.rejects(phone.handle('configure', { relay }), /relay_loopback/)
  }
  for (const relay of ['http://qa.invalid', 'ws://qa.invalid', 'https://qa.invalid?', 'https://qa.invalid#'])
    await assert.rejects(phone.handle('configure', { relay }), /malformed/)
  assert.equal(sent.length, 0)
  assert.equal((await status()).relay, '')
})
test('isolated QA keeps its explicit loopback endpoints and refuses external relays', async (t) => {
  const { phone } = await setup(t, {}, true)
  for (const relay of ['http://127.0.0.1:47910', 'ws://localhost:47910', 'https://[::1]']) {
    const next = await phone.handle('configure', { relay })
    assert.equal(next.relay, relay)
    assert.equal(next.invalidRelay, false)
  }
  await assert.rejects(phone.handle('configure', { relay: 'https://qa.invalid' }), /unauthorized/)
})

for (const replacement of ['', 'https://qa.invalid/relay'])
  test(
    'cold start preserves pairing registry while recovering obsolete relay by ' +
      (replacement ? 'replacement' : 'removal'),
    async (t) => {
      const { identity } = require('../desktop/phone-crypto.cjs')
      const devices = [{ id: 'QA-DEVICE', name: 'QA', access: 'read', pairedAt: 1, lastSeen: 2 }]
      const seed = {
        enabled: true,
        name: 'QA fixture',
        address: '',
        devices,
        keys: identity(),
        relay: 'http://127.0.0.1:9988',
        token: 'QA-FIXTURE',
      }
      const vault = { value: JSON.stringify(seed) }
      const { phone, status } = await setup(t, null, false, vault)
      const initial = await status()
      assert.equal(initial.invalidRelay, true)
      assert.equal(initial.issue, '')
      assert.equal(initial.hasToken, false)
      assert.equal(initial.relay, '')
      assert.equal(initial.devices[0].id, devices[0].id)
      assert.equal(sent.length, 0)
      assert.doesNotMatch(JSON.stringify(initial), /9988|QA-FIXTURE/)
      assert.equal(new URL((await phone.handle('pair')).uri).searchParams.has('relay'), false)
      await phone.handle('configure', { name: 'QA renamed' })
      assert.equal(JSON.parse(vault.value).relay, seed.relay)
      vault.fail = true
      await assert.rejects(phone.handle('configure', { relay: replacement }), /storage/)
      assert.equal((await status()).invalidRelay, true)
      vault.fail = false
      const next = await phone.handle('configure', { relay: replacement })
      assert.equal(next.invalidRelay, false)
      assert.equal(next.relay, replacement)
      assert.equal(next.hasToken, false)
      assert.equal(next.devices[0].access, 'read')
      assert.equal(sent.length, replacement ? 1 : 0)
      const saved = JSON.parse(vault.value)
      assert.equal(saved.token, '')
      assert.equal(saved.relay, replacement)
      assert.ok(JSON.stringify(saved.keys) === JSON.stringify(seed.keys))
      assert.deepEqual(saved.devices, devices)
    },
  )

test('explicit recheck retries only offline rooms and preserves active links and pairing', async (t) => {
  const { phone, status } = await setup(t, { relay: 'https://qa.invalid' })
  const invite = await phone.handle('pair')
  const [host, room] = sent
  room.status()
  host.terminate()
  const pending = await phone.handle('reconnect')
  assert.equal(pending.relayConnecting, true)
  assert.equal(sent.length, 3)
  sent[2].status()
  await phone.handle('reconnect')
  assert.equal(sent.length, 3)
  assert.ok((await status()).qr === invite.qr)
  assert.equal(room.readyState, 1)
  assert.equal(listening.length, 1)
  sent[2].emit('error', Error('Unexpected server response: 429'))
  const limited = await phone.handle('reconnect')
  assert.equal(sent.length, 3)
  assert.equal(limited.relayIssue, 'relay_rate')
  assert.ok(limited.relayRetryAt > Date.now())
  await phone.handle('configure', { enabled: false })
  await assert.rejects(phone.handle('reconnect'), /unavailable/)
})

test('copy relay ignores caller data and rejects credentials, paths, stale values and QA addresses', async (t) => {
  const vault = {}
  const { phone } = await setup(t, { relay: 'https://qa.invalid:8443', token: 'QA-UNRELATED' }, false, vault)
  await phone.handle('copyRelay', { text: 'ignored' })
  assert.equal(vault.clipboard, 'https://qa.invalid:8443')
  vault.clipboard = ''
  for (const args of [
    { relay: 'wss://qa.invalid/room/path' },
    { relay: 'https://qa.invalid', token: 'qa' },
    { relay: '' },
    { enabled: false, relay: 'https://qa.invalid' },
  ]) {
    const state = await phone.handle('configure', args)
    assert.equal(state.canCopyRelay, false)
    await assert.rejects(phone.handle('copyRelay'), /unavailable/)
    assert.equal(vault.clipboard, '')
  }
})

function localSocket() {
  const socket = new Socket()
  listening.at(-1).emit('connection', socket)
  return socket
}
test('a duplicate relay hello and delayed frames cannot knock out the current authenticated session', async (t) => {
  const { phone, status } = await setup(t, { relay: 'https://qa.invalid' })
  const { client } = require('./phone-probe.cjs')
  const offer = await phone.handle('pair')
  const device = client(offer.uri)
  const relay = sent[0]
  relay.status()
  const greeting = device.next()
  const old = greeting.agreed(relay.deliver(greeting.hello))
  const ping = { kind: 'ping', op: 'ping', id: 'probe', body: {} }
  assert.equal(relay.deliver(greeting.hello), undefined)
  assert.equal(old.open(relay.deliver(old.seal(ping))).kind, 'pong')
  const next = device.next(true)
  const current = next.agreed(relay.deliver(next.hello))
  assert.equal(relay.deliver(old.seal(ping)), undefined)
  assert.equal(current.open(relay.deliver(current.seal(ping))).kind, 'pong')
  assert.equal((await status()).devices[0].online, true)
})
test('preserve permitted LAN across relay and display changes, revoke all links together', async (t) => {
  const { phone, status, adapters } = await setup(t)
  const { client } = require('./phone-probe.cjs')
  const offer = await phone.handle('pair')
  const device = client(offer.uri)
  const lan = localSocket()
  const hello = device.next()
  const session = hello.agreed(lan.deliver(hello.hello))
  const probe = () =>
    session.open(lan.deliver(session.seal({ kind: 'ping', op: 'ping', id: 'QA ping', body: {} })))
  await phone.handle('configure', { relay: 'https://qa.invalid', name: 'Paired QA', pushSandbox: false })
  const relay = sent[0]
  relay.status()
  assert.equal(probe().kind, 'pong')
  const signed = device.next(true)
  signed.agreed(relay.deliver(signed.hello))
  assert.equal((await status()).devices[0].via, 'relay')
  assert.equal((await status()).devices.length, 1)
  await phone.handle('configure', { name: 'Other name' })
  assert.equal(relay.readyState, 1)
  assert.equal(probe().kind, 'pong')
  await phone.handle('configure', { token: 'QA-SYNTHETIC' })
  assert.equal(relay.readyState, 3)
  assert.equal(probe().kind, 'pong')
  const current = sent.at(-1)
  current.status()
  const reconnection = device.next(true)
  reconnection.agreed(current.deliver(reconnection.hello))
  adapters(second)
  const changed = await phone.handle('reconnect')
  assert.equal(changed.lanChanged, true)
  assert.equal(lan.readyState, 3)
  assert.equal(current.readyState, 1)
  assert.equal(changed.devices[0].online, true)
  assert.equal(changed.devices[0].access, 'read')
  await phone.handle('revoke', { id: device.id })
  assert.equal((await status()).devices.length, 0)
  current.frames.length = 0
  assert.equal(current.deliver(device.next(true).hello), undefined)
  assert.equal(localSocket().deliver(device.next(true).hello), undefined)
})
if (process.platform === 'darwin')
  test(
    'iOS Swift core verifies the exact displayed fingerprint and reauthenticates after LAN change and relay loss without re-pairing',
    { timeout: 120000 },
    async (t) => {
      const { execFileSync, spawn } = require('node:child_process')
      const { once } = require('node:events')
      const { createInterface } = require('node:readline')
      const path = require('node:path'),
        fs = require('node:fs')
      const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-iphone-handoff-'))
      t.after(() => fs.rmSync(dir, { recursive: true, force: true }))
      const core = path.resolve(__dirname, '../../iOS/Packages/JarvisMobileCore/Sources/JarvisMobileCore')
      const files = [
        'PairingURI',
        'MobileCrypto',
        'MobileJSON',
        'MobileModels',
        'MobileCategories',
        'MobileTransportProtocol',
      ].map((name) => path.join(core, name + '.swift'))
      const exe = path.join(dir, 'check')
      execFileSync(
        'swiftc',
        [
          '-parse-as-library',
          '-target',
          (process.arch === 'arm64' ? 'arm64' : 'x86_64') + '-apple-macosx15.0',
          '-o',
          exe,
          path.join(__dirname, 'phone-reconnect.swift'),
          ...files,
        ],
        { timeout: 90000 },
      )
      const { phone, status, adapters } = await setup(t)
      const offer = await phone.handle('pair')
      const probe = spawn(exe, [], {
        cwd: dir,
        env: { HOME: dir, TMPDIR: dir },
        stdio: ['pipe', 'pipe', 'ignore'],
        timeout: 15000,
      })
      probe.stdin.on('error', () => {})
      t.after(() => probe.kill())
      const closed = once(probe, 'close')
      const rows = createInterface({ input: probe.stdout })[Symbol.asyncIterator]()
      const read = async () => {
        const next = await rows.next()
        if (next.done) throw Error('Probe ended before handoff was confirmed')
        return JSON.parse(next.value)
      }
      const exchange = async (socket) => {
        const answer = socket.deliver(await read())
        assert.ok(answer?.t === 'server_hello')
        probe.stdin.write(JSON.stringify(answer) + '\n')
        const pong = socket.deliver(await read())
        assert.ok(pong)
        probe.stdin.write(JSON.stringify(pong) + '\n')
        assert.equal(await read(), true)
      }
      probe.stdin.write(offer.uri + '\n')
      assert.equal(await read(), offer.fingerprint)
      assert.match(offer.fingerprint, /^(?:[A-F\d]{2} ){11}[A-F\d]{2}$/)
      await exchange(localSocket())
      const prev = (await status()).devices[0]
      assert.equal(prev.access, 'read')
      adapters(second)
      const newLan = await phone.handle('reconnect')
      assert.equal(newLan.devices[0].online, false)
      assert.equal(newLan.lanChanged, true)
      const url = 'https://qa.invalid'
      await phone.handle('configure', { relay: url })
      for (let i = 0; i < 2; i++) {
        if (i) await phone.handle('reconnect')
        const host = sent.at(-1)
        host.status()
        probe.stdin.write(url + '\n')
        assert.ok((await read()) === host.url.searchParams.get('rid'))
        await exchange(host)
        const next = await status()
        assert.equal(next.qr, null)
        assert.equal(next.devices.length, 1)
        assert.equal(next.devices[0].id, prev.id)
        assert.equal(next.devices[0].pairedAt, prev.pairedAt)
        assert.equal(next.devices[0].access, prev.access)
        assert.equal(next.devices[0].via, 'relay')
        assert.equal(next.fingerprint, offer.fingerprint)
        host.terminate()
      }
      assert.equal((await closed)[0], 0)
    },
  )

test('mobile local voice preflight rejects before a temporary chat, hides settings and permits a later explicit retry', async (t) => {
  const path = require('node:path'),
    fs = require('node:fs')
  const { randomUUID } = require('node:crypto')
  const { createStore, createChats } = require('../desktop/chats.cjs')
  const { createLife } = require('../desktop/life.cjs')
  const { createVoice } = require('../desktop/voice.cjs')
  const { client } = require('./phone-probe.cjs')
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'jarvis-voice-preflight-'))
  const store = createStore(root)
  const life = createLife({ root, sandbox: true, agents: {}, autoTick: false, emit() {} })
  const chats = createChats({ root, store, life, sandbox: true, emit() {} })
  const backend = createVoice({ root, store, chats })
  let attempts = 0
  const voice = {
    canStartMobile: backend.canStartMobile,
    openMobile: async () => {
      attempts++
      return { close() {}, write() {} }
    },
  }
  const { phone } = await setup(t, {}, true, {}, { root, chats, store, life, getVoice: () => voice })
  t.after(() => {
    phone.dispose()
    backend.dispose()
    life.dispose()
    store.close()
    fs.rmSync(root, { recursive: true, force: true })
  })
  const invite = await phone.handle('pair')
  const device = client(invite.uri)
  const socket = localSocket()
  const pair = device.next()
  const session = pair.agreed(socket.deliver(pair.hello))
  const request = {
    kind: 'req',
    op: 'voice.start',
    op_id: randomUUID(),
    body: { chat_id: randomUUID(), engine: 'local', codec: 'pcm16', sample_rate: 16000 },
  }
  const submit = async (kind = 'req') => {
    const id = randomUUID()
    socket.emit('message', Buffer.from(JSON.stringify(session.seal({ ...request, kind, id }))))
    for (let i = 0; i < 120; i++) {
      await new Promise((resolve) => setImmediate(resolve))
      while (socket.frames.length) {
        const reply = session.open(socket.frames.shift())
        if (reply.kind === 'res' && reply.id === id) return reply.body
      }
    }
    throw Error('No response to voice start')
  }
  assert.equal(backend.canStartMobile('local'), false)
  assert.equal(backend.canStartMobile('codex'), true)
  assert.deepEqual(await submit(), { ok: false, error: 'unavailable' })
  assert.deepEqual(await submit('voice'), { ok: false, error: 'unavailable' })
  voice.canStartMobile = () => {
    throw Error('QA-SENSITIVE-LOCAL-CONFIG')
  }
  assert.deepEqual(await submit(), { ok: false, error: 'unavailable' })
  assert.equal(attempts, 0)
  assert.equal(store.list().length, 0)
  voice.canStartMobile = backend.canStartMobile
  store.put('voice', { allowSpeechFallback: true })
  assert.equal(backend.canStartMobile('local'), true)
  const result = await submit()
  assert.ok(result.voice_session_id)
  assert.equal(result.sample_rate, 16000)
  await new Promise((resolve) => setImmediate(resolve))
  assert.equal(attempts, 1)
  assert.equal(store.list().length, 1)
  assert.equal(store.chat(result.chat_id).access, 'read')
  assert.equal(store.chat(result.chat_id).scope, 'none')
  const duplicate = await submit()
  assert.equal(duplicate.voice_session_id, result.voice_session_id)
  assert.equal(duplicate.deduped, true)
  assert.equal(attempts, 1)
  assert.equal(store.list().length, 1)
})
