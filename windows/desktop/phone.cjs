'use strict'
const os = require('node:os')
const { randomUUID, createHash } = require('node:crypto')
const { WebSocketServer, WebSocket } = require('ws')
const QR = require('qrcode')
const {
  offer,
  identity,
  handshake,
  hostRID,
  deviceRID,
  encryptedPush,
  assert,
  object,
  deviceName,
} = require('./phone-crypto.cjs')
const { createSync, wire } = require('./phone-sync.cjs')
const { createVoiceSessions } = require('./phone-voice.cjs')
const field = 'mobile.pairing.v1'
const relayErrors = [
  'relay_refused',
  'relay_dns',
  'relay_tls',
  'relay_offline',
  'relay_timeout',
  'relay_unknown',
  'relay_cancelled',
  'relay_auth',
  'relay_rate',
  'relay_redirect',
  'relay_response',
  'relay_server',
  'relay_rejected',
  'relay_local',
  'relay_port',
]
const cleanError = (e) =>
  [
    ...relayErrors,
    'malformed',
    'expired',
    'unauthenticated',
    'revoked',
    'replay',
    'oversized',
    'storage',
    'unavailable',
    'unauthorized',
    'invalid_op_id',
    'not_found',
    'busy',
    'private_locked',
    'invalid_revision',
    'unsupported',
    'invalid_access',
  ].includes(e?.message)
    ? e.message
    : 'unavailable'
function relayLocation(input, sandbox) {
  if (!input) return ''
  assert(typeof input === 'string' && input.length <= 1024 && !/\s/.test(input))
  let url
  try {
    url = new URL(input)
  } catch {
    throw Error('malformed')
  }
  const local = ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname)
  // An iPhone would resolve a loopback address to itself. WHATWG URL
  // normalises shorthand IPv4 and IPv4-mapped IPv6 before this check.
  const host = url.hostname.replace(/\.+$/, '')
  const loopback =
    /^(127\.|0\.0\.0\.0$)/.test(host) ||
    /(^|\.)localhost$/.test(host) ||
    ['[::]', '[::1]', '[::ffff:0:0]'].includes(host) ||
    /^\[::(?:ffff:)?7f[\da-f]{2}:[\da-f]{1,4}\]$/.test(host)
  assert(!/[?#]/.test(url.href) && !url.username && !url.password && url.port !== '0')
  if (sandbox) assert(local, 'unauthorized')
  else assert(!loopback, 'relay_loopback')
  assert(
    ['wss:', 'https:'].includes(url.protocol) ||
      (sandbox && local && ['ws:', 'http:'].includes(url.protocol)),
  )
  return url.href.replace(/\/+$/, '')
}
// Copy only a known, canonical origin. Paths may hold routing secrets.
// Never silently shorten a path-based relay to an unrelated root service.
function publicRelayOrigin(config, sandbox) {
  if (!config.enabled || !config.relay || sandbox) return ''
  const url = new URL(config.relay)
  if (!['https:', 'wss:'].includes(url.protocol) || url.pathname !== '/' || url.origin !== config.relay)
    return ''
  if (
    config.token &&
    (typeof config.token !== 'string' || url.origin.toLowerCase().includes(config.token.toLowerCase()))
  )
    return ''
  return url.origin
}
function relayEndpoint(base, path, rid) {
  const url = new URL(base + path)
  const secure = ['wss:', 'https:'].includes(url.protocol)
  url.protocol = rid ? (secure ? 'wss:' : 'ws:') : secure ? 'https:' : 'http:'
  if (rid) url.search = new URLSearchParams({ role: 'host', rid }).toString()
  return url
}
function relayHTTPFailure(status) {
  if (status === 401 || status === 403) return 'relay_auth'
  if (status === 429) return 'relay_rate'
  if (status >= 500) return 'relay_server'
  if (status >= 400) return 'relay_rejected'
  if (status >= 300) return 'relay_redirect'
  return 'relay_response'
}
function relayFailure(e, signal) {
  if (signal?.aborted) return signal.reason?.name === 'TimeoutError' ? 'relay_timeout' : 'relay_cancelled'
  // ws reports a refused upgrade via its error event. Leave the default
  // abort/close behavior intact and expose only a fixed diagnostic code.
  const refused = /^Unexpected server response: (\d{3})$/.exec(e?.message || '')
  if (refused) return relayHTTPFailure(Number(refused[1]))
  if (e?.message === 'Opening handshake has timed out') return 'relay_timeout'
  const cause = e?.cause ?? e
  const code = String(cause?.code || '')
  if (code === 'ECONNREFUSED') return 'relay_refused'
  if (['ENOTFOUND', 'EAI_AGAIN'].includes(code)) return 'relay_dns'
  if (['EADDRINUSE', 'EADDRNOTAVAIL', 'EMFILE', 'ENOBUFS', 'EACCES'].includes(code)) return 'relay_local'
  if (/CERT|TLS|SSL|VERIFY_LEAF/.test(code)) return 'relay_tls'
  if (
    ['ETIMEDOUT', 'UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_BODY_TIMEOUT', 'UND_ERR_HEADERS_TIMEOUT'].includes(code)
  )
    return 'relay_timeout'
  if (['ENETUNREACH', 'EHOSTUNREACH', 'ENETDOWN'].includes(code)) return 'relay_offline'
  if (cause?.message === 'bad port') return 'relay_port'
  return 'relay_unknown'
}
async function postRelay(url, headers, data, signal) {
  // Keep the runtime's proxy and TLS settings. Never follow redirects or
  // retry a POST when the relay might already have accepted it.
  let response
  try {
    response = await fetch(url, {
      method: 'POST',
      redirect: 'manual',
      signal,
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: data,
    })
    if (!response.ok) throw Error(relayHTTPFailure(response.status))
    assert(response.body, 'relay_response')
    const parts = []
    let bytes = 0
    for await (const chunk of response.body) {
      bytes += chunk.length
      assert(bytes <= 8192, 'relay_response')
      parts.push(chunk)
    }
    let reply
    try {
      reply = JSON.parse(Buffer.concat(parts).toString())
    } catch {
      throw Error('relay_response')
    }
    assert(reply?.ok === true && ['queued', 'apns', 'sent'].includes(reply.delivered), 'relay_response')
    return { ok: true, delivered: reply.delivered }
  } catch (e) {
    throw Error(relayErrors.includes(e?.message) ? e.message : relayFailure(e, signal))
  } finally {
    if (response?.body && !response.bodyUsed) await response.body.cancel().catch(() => {})
  }
}
function addresses() {
  let interfaces
  try {
    interfaces = os.networkInterfaces()
  } catch {
    // A network stack reset can briefly remove all adapters.
    return []
  }
  return Object.entries(interfaces)
    .flatMap(([name, rows]) =>
      (rows || [])
        .filter(
          (r) =>
            !r.internal &&
            r.family === 'IPv4' &&
            /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(r.address),
        )
        .map((r) => ({ name, address: r.address })),
    )
    .sort(
      (a, b) =>
        Number(/vpn|docker|loopback|wsl|virtual/i.test(a.name)) -
        Number(/vpn|docker|loopback|wsl|virtual/i.test(b.name)),
    )
}
async function copySensitive(
  text,
  {
    clipboard,
    platform = process.platform,
    delayMs = 60000,
    schedule = setTimeout,
    cancel = clearTimeout,
    previousTimer = null,
    onCleared,
  } = {},
) {
  const board = clipboard || require('electron').clipboard
  assert(
    board && (typeof board.write === 'function' || typeof board.writeText === 'function'),
    'unavailable',
  )
  let wroteAtomic = false
  if (
    platform === 'win32' &&
    typeof board.write === 'function' &&
    typeof ClipboardItem === 'function' &&
    typeof Blob === 'function'
  ) {
    try {
      await board.write([
        new ClipboardItem({
          'text/plain': text,
          'electron application/osclipboard;format="ExcludeClipboardContentFromMonitorProcessing"':
            new Blob([]),
          'electron application/osclipboard;format="CanIncludeInClipboardHistory"': new Blob([
            new Uint8Array(4),
          ]),
          'electron application/osclipboard;format="CanUploadToCloudClipboard"': new Blob([
            new Uint8Array(4),
          ]),
        }),
      ])
      wroteAtomic = true
    } catch {}
  }
  if (!wroteAtomic) {
    assert(typeof board.writeText === 'function', 'unavailable')
    const writeRes = board.writeText(text)
    if (writeRes && typeof writeRes.then === 'function') await writeRes
    if (platform === 'win32' && typeof board.writeBuffer === 'function') {
      for (const format of [
        'ExcludeClipboardContentFromMonitorProcessing',
        'CanIncludeInClipboardHistory',
      ]) {
        try {
          board.writeBuffer(format, Buffer.alloc(0))
        } catch {}
      }
    }
  }
  if (previousTimer) cancel(previousTimer)
  const timer = schedule(async () => {
    try {
      if (typeof board.readText === 'function') {
        const cur = await Promise.resolve(board.readText())
        if (cur === text && typeof board.writeText === 'function') {
          await Promise.resolve(board.writeText(''))
        }
      }
    } catch {}
    onCleared?.()
  }, delayMs)
  timer?.unref?.()
  return timer
}
function createPhone(options) {
  const { sandbox, store, getSecret, setSecret, emit = () => {}, getVoice } = options
  let config,
    storageIssue = false,
    invalidRelay = null,
    disposed = false,
    server,
    invite,
    pairQR,
    timer,
    clipboardTimer = null,
    networkError = '',
    lan = '',
    lastAddress = '',
    lanChanged = false,
    nextProbe = 0,
    command = Promise.resolve()
  let retry = 0
  try {
    const packed = getSecret(field)
    if (packed) {
      config = JSON.parse(packed)
      assert(
        Array.isArray(config.devices) &&
          [config.keys.signing.x, config.keys.agreement.x].every(
            (key) => typeof key === 'string' && Buffer.from(key, 'base64url').length === 32,
          ),
      )
      try {
        config.relay = relayLocation(config.relay, sandbox)
      } catch {
        // An obsolete relay is a recoverable settings error. Keep device
        // identities intact. Do not expose, connect to or advertise it.
        invalidRelay = { relay: config.relay, token: config.token }
        config.relay = ''
        config.token = ''
      }
    }
  } catch {
    storageIssue = true
    config = null
  }
  config ||= {
    enabled: false,
    name: deviceName(os.hostname()) || 'Windows',
    relay: '',
    token: '',
    address: '',
    pushSandbox: true,
    devices: [],
    keys: identity(),
  }
  // Match iPhone PairingView's 12-byte display of the host signing key.
  const fingerprint = storageIssue
    ? ''
    : createHash('sha256')
        .update(Buffer.from(config.keys.signing.x, 'base64url'))
        .digest('hex')
        .slice(0, 24)
        .toUpperCase()
        .match(/../g)
        .join(' ')
  const peers = new Set(),
    pushes = new Set(),
    rooms = new Map(),
    nonces = new Map()
  const deviceFor = (id) =>
    !disposed &&
    config.enabled &&
    !storageIssue &&
    (id ? config.devices.find((d) => d.id === id && !d.revoked) : [...peers].some((p) => p.deviceId))
  const voice = createVoiceSessions({ ...options, deviceFor, send })
  const sync = createSync({
    ...options,
    deviceFor,
    push,
    voiceEnabled: () => !!getVoice?.()?.openMobile,
    voiceStart: voice.start,
    broadcast: (packet) => {
      for (const p of peers)
        if (p.deviceId && !p.syncReads)
          send(p, 'event', packet.op, packet.body, undefined, { cursor: packet.seq })
    },
  })
  function save(next, replaceRelay = false) {
    assert(!disposed && !storageIssue, 'storage')
    try {
      // LAN activity and unrelated settings must not erase the previous
      // relay fields before the user explicitly clears or replaces them.
      setSecret(field, JSON.stringify(invalidRelay && !replaceRelay ? { ...next, ...invalidRelay } : next))
    } catch {
      throw Error('storage')
    }
    if (replaceRelay) invalidRelay = null
    config = next
  }
  function updateDevice(device) {
    const devices = config.devices.slice()
    const i = devices.findIndex((d) => d.id === device.id)
    if (i >= 0) devices[i] = device
    else devices.push(device)
    save({ ...config, devices })
  }
  function status() {
    const host = rooms.get(hostRID(config.keys))
    const pairing = invite && rooms.get(invite.rid)
    return {
      enabled: config.enabled,
      name: config.name,
      lan,
      relay: config.relay,
      hasToken: !!config.token,
      address: config.address,
      pushSandbox: config.pushSandbox !== false,
      addresses: sandbox ? [] : addresses(),
      sandbox: !!sandbox,
      invalidRelay: !!invalidRelay,
      fingerprint: config.enabled ? fingerprint : '',
      canCopyRelay: !!publicRelayOrigin(config, sandbox),
      relayRetryAt: host && !host.ws ? host.next : null,
      relayConnecting: !!host?.ws && !host.ready,
      relayOnline: !!host?.ready,
      relayIssue: host?.issue || '',
      pairingIssue: pairing?.issue || '',
      lanChanged,
      issue: storageIssue ? 'storage' : networkError,
      expires: invite?.exp,
      qr: pairQR,
      devices: config.devices
        .filter((d) => !d.revoked)
        .map((d) => {
          // TCP loss may be detected later than the successful fallback
          // handshake. Show the most recent authenticated path immediately.
          let peer
          for (const candidate of peers)
            if (candidate.deviceId === d.id && (!peer || candidate.last >= peer.last)) peer = candidate
          return {
            id: d.id,
            name: d.name,
            access: d.access,
            pairedAt: d.pairedAt,
            lastSeen: d.lastSeen,
            online: !!peer,
            pushing: [...pushes].some((job) => job.test && job.id === d.id && !job.controller.signal.aborted),
            via: peer?.room ? 'relay' : 'lan',
            rtt: peer?.rtt,
          }
        }),
    }
  }
  function changed() {
    if (!disposed) emit('phone.changed', {})
  }
  function closePeer(p, drain = false) {
    if (p.closed) return
    p.closed = true
    peers.delete(p)
    voice.close(p)
    if (p.ws) {
      if (drain) p.ws.close()
      else p.ws.terminate()
    }
    if (p.deviceId) changed()
  }
  function wireSend(ws, data) {
    assert(ws?.readyState === WebSocket.OPEN && ws.bufferedAmount < 1048576, 'unavailable')
    const raw = JSON.stringify(data)
    assert(Buffer.byteLength(raw) <= 524288, 'oversized')
    ws.send(raw)
  }
  function raw(p, frame) {
    if (p.room) wireSend(rooms.get(p.room)?.ws, { to: p.cid, frame })
    else wireSend(p.ws, frame)
  }
  function send(p, kind, op, body, id = randomUUID(), extra = {}) {
    if (p.closed || !p.cipher) return
    try {
      const packet = { kind, id, op, ts: Date.now(), body, ...extra }
      raw(p, p.cipher.seal(packet))
    } catch {
      closePeer(p)
    }
  }
  function newPeer(props) {
    assert(peers.size < 48, 'busy')
    const p = { ...props, lastPing: Date.now(), last: Date.now(), rate: 0, count: 0, jobs: 0 }
    peers.add(p)
    return p
  }
  async function receive(p, frame) {
    if (p.closed || !config.enabled || disposed) return
    const now = Date.now()
    try {
      if (now - p.rate >= 1000) {
        p.rate = now
        p.count = 0
      }
      assert(++p.count <= 240, 'busy')
      if (!p.cipher) {
        const result = handshake({
          frame,
          room: p.room,
          keys: config.keys,
          invite,
          nonces,
          devices: config.devices,
        })
        updateDevice(result.device)
        p.cipher = result.cipher
        p.deviceId = result.device.id
        p.sid = p.cipher.sid
        p.last = now
        if (result.fresh) clearPair()
        raw(p, result.hello)
        // A failed reauthentication must not evict a working connection.
        // A phone may keep LAN and relay alive during a handoff, but a new
        // session on the same transport supersedes its half-open predecessor.
        for (const old of peers) {
          if (old === p) continue
          if (
            (old.deviceId === p.deviceId && !!old.room === !!p.room) ||
            (p.room && p.room === old.room && p.cid === old.cid)
          )
            closePeer(old)
        }
        changed()
        return
      }
      // The relay can reuse a routing ID while old frames are in flight.
      // Discard frames for other sessions without refreshing liveness.
      if (p.room && frame.t === 'enc' && frame.sid !== p.sid) return
      const req = p.cipher.open(frame),
        device = deviceFor(p.deviceId)
      assert(
        device &&
          typeof req.op === 'string' &&
          typeof req.id === 'string' &&
          req.id.length <= 128 &&
          object(req.body),
      )
      p.last = now
      if (now - device.lastSeen >= 60000) updateDevice({ ...device, lastSeen: now })
      if (req.kind === 'ping') {
        send(p, 'pong', req.op, req.body, req.id)
        return
      }
      if (req.kind === 'pong') {
        if (p.ping?.id === req.id) {
          const sample = now - p.ping.at
          if (p.rtt) p.jitter = Math.round(((p.jitter || 0) * 3 + Math.abs(sample - p.rtt)) / 4)
          p.rtt = sample
          p.ping = null
          changed()
        }
        return
      }
      assert(['req', 'voice'].includes(req.kind) && p.jobs < 32)
      p.jobs++
      // The response already carries the missed changes. Broadcasting the
      // same backlog before the first page can exhaust the socket buffer.
      const pulling = req.op === 'sync.delta' || req.op === 'sync.snapshot'
      if (pulling) p.syncReads = (p.syncReads || 0) + 1
      try {
        let reply
        if (req.op.startsWith('voice.') && req.op !== 'voice.start') reply = voice.handle(p, req.op, req.body)
        else {
          assert(req.kind === 'req' || req.op === 'voice.start')
          reply = await sync.request(req, p)
        }
        assert(Buffer.byteLength(JSON.stringify(reply)) <= 389000, 'oversized')
        if (!p.closed && deviceFor(p.deviceId) && (req.kind === 'req' || req.op === 'voice.start'))
          send(p, 'res', req.op, reply, req.id, {
            op_id: req.op_id,
            cursor: reply.sync_cursor ?? sync.cursor,
          })
      } catch (e) {
        if (!p.closed && deviceFor(p.deviceId) && (req.kind === 'req' || req.op === 'voice.start'))
          send(p, 'res', req.op, { ok: false, error: cleanError(e) }, req.id, {
            op_id: req.op_id,
            cursor: sync.cursor,
          })
      } finally {
        if (pulling) p.syncReads--
        p.jobs--
      }
    } catch (e) {
      if (e.message !== 'replay' || !p.cipher) closePeer(p)
    }
  }
  function retireLocal(wss) {
    if (wss !== server) return
    server = null
    lan = ''
    for (const p of peers) if (p.ws) closePeer(p)
    try {
      wss.close()
    } catch {}
    // Previously issued invitations contain the old LAN endpoint. Never
    // silently replace the single-use code or affect established relay peers.
    if (invite) clearPair()
  }
  async function listen() {
    if (!config.enabled || disposed) return
    nextProbe = Date.now() + 5000
    if (server && (sandbox || !lan)) return
    const interfaces = sandbox ? [] : addresses()
    if (server) {
      // Keep a working bind across harmless changes in adapter ordering.
      if (interfaces.some((r) => r.address === lastAddress)) return
      retireLocal(server)
      changed()
    }
    const address = sandbox ? '127.0.0.1' : config.address || interfaces[0]?.address
    if (!sandbox && !interfaces.some((r) => r.address === address)) {
      const previous = networkError
      networkError = 'network'
      retry = nextProbe
      if (previous !== networkError) changed()
      return
    }
    const wss = new WebSocketServer({
      port: sandbox ? 0 : 47910,
      host: address,
      path: '/',
      maxPayload: 524288,
      perMessageDeflate: false,
      verifyClient: ({ origin }) => !origin && peers.size < 48,
    })
    server = wss
    await new Promise((resolve) => {
      const failed = () => {
        if (wss === server) {
          networkError = 'listen'
          retry = Date.now() + 5000
          retireLocal(wss)
          changed()
        }
        resolve()
      }
      wss.on('error', failed)
      wss.once('close', failed)
      wss.once('listening', () => {
        if (wss === server) {
          lan = 'ws://' + address + ':' + wss.address().port
          if (lastAddress && lastAddress !== address) lanChanged = true
          lastAddress = address
          networkError = ''
          changed()
        }
        resolve()
      })
      wss.on('connection', (ws) => {
        ws.on('error', () => ws.terminate())
        if (!config.enabled || wss !== server || peers.size >= 48) {
          ws.terminate()
          return
        }
        const p = newPeer({ ws })
        ws.on('message', (buf) => {
          try {
            receive(p, JSON.parse(buf.toString()))
          } catch {
            closePeer(p)
          }
        })
        ws.once('close', () => closePeer(p))
      })
    })
  }
  const auth = () => (config.token ? { Authorization: 'Bearer ' + config.token } : {})
  function connect(room) {
    const ws = (room.ws = new WebSocket(relayEndpoint(config.relay, '/v1/ws', room.id), {
      headers: auth(),
      perMessageDeflate: false,
      followRedirects: false,
      maxPayload: 528384,
      handshakeTimeout: 12000,
    }))
    ws.on('error', (error) => {
      if (rooms.get(room.id) === room && room.ws === ws) room.issue = relayFailure(error)
      ws.terminate()
    })
    room.last = Date.now()
    room.statusDue = room.last + 12000
    ws.on('pong', () => {
      room.last = Date.now()
    })
    ws.on('message', (buf) => {
      if (rooms.get(room.id) !== room || ws !== room.ws) return
      room.last = Date.now()
      let data
      try {
        data = JSON.parse(buf.toString())
      } catch {
        return
      }
      if (data?.t === 'relay_status') {
        room.ready = data.host_online === true
        if (room.ready) {
          room.issue = ''
          room.statusDue = 0
          room.retryCount = 0
        } else {
          room.issue = 'relay_offline'
          if (!room.statusDue) room.statusDue = Date.now() + 12000
        }
        if (data.clients === 0) for (const p of peers) if (p.room === room.id) closePeer(p)
        changed()
        return
      }
      if (
        !data?.cid ||
        typeof data.cid !== 'string' ||
        data.cid.length > 128 ||
        data.cid === '*' ||
        !object(data.frame)
      )
        return
      let p = [...peers].find((x) => x.room === room.id && x.cid === data.cid)
      if (p && data.frame.t === 'hello') p = null
      if (!p && peers.size >= 48) return
      receive(p || newPeer({ room: room.id, cid: data.cid }), data.frame)
    })
    ws.once('close', () => {
      if (rooms.get(room.id) !== room || ws !== room.ws) return
      for (const p of peers) if (p.room === room.id) closePeer(p)
      room.ws = null
      room.ready = false
      room.issue ||= 'relay_unknown'
      room.next = Date.now() + Math.min(60000, 1000 * 2 ** Math.min(room.retryCount++, 6))
      changed()
    })
  }
  function reconcile() {
    const wanted = new Set()
    if (config.enabled && config.relay && !disposed) {
      wanted.add(hostRID(config.keys))
      if (invite) wanted.add(invite.rid)
      for (const p of peers) if (p.room && p.deviceId) wanted.add(p.room)
    }
    for (const [id, room] of rooms)
      if (!wanted.has(id)) {
        rooms.delete(id)
        room.ws?.terminate()
      }
    for (const id of wanted) {
      if (!rooms.has(id)) rooms.set(id, { id, retryCount: 0, next: 0 })
      const room = rooms.get(id)
      if (!room.ws && Date.now() >= room.next) {
        try {
          connect(room)
        } catch (error) {
          room.ws = null
          room.issue = relayFailure(error)
          room.next = Date.now() + 10000
          changed()
        }
      }
      if (room.ws?.readyState === WebSocket.OPEN) {
        if ((room.statusDue && Date.now() >= room.statusDue) || Date.now() - room.last > 60000) {
          room.issue = 'relay_timeout'
          room.ws.terminate()
        } else if (Date.now() - (room.ping || 0) > 20000) {
          room.ping = Date.now()
          room.ws.ping()
        }
      }
    }
  }
  function discardInvitation() {
    invite?.code.fill(0)
    invite = null
    pairQR = null
  }
  function clearPair() {
    discardInvitation()
    reconcile()
    changed()
  }
  function tick() {
    if (!config.enabled || disposed) return
    const now = Date.now()
    if (invite && invite.exp <= now / 1000) clearPair()
    if (server ? !sandbox && now >= nextProbe : now >= retry)
      listen().catch(() => {
        networkError = 'listen'
        retry = Date.now() + 5000
        changed()
      })
    for (const p of peers) {
      if (now - p.last > (p.deviceId ? 65000 : 12000)) {
        closePeer(p)
        continue
      }
      if (p.deviceId && now - p.lastPing > 15000) {
        const id = randomUUID()
        p.ping = { id, at: now }
        p.lastPing = now
        send(p, 'ping', 'ping', {}, id)
      }
    }
    reconcile()
  }
  function cancelPush(id, testsOnly = false) {
    for (const job of pushes) if ((!id || id === job.id) && (!testsOnly || job.test)) job.controller.abort()
  }
  async function push(device, payload) {
    assert(config.enabled && config.relay && deviceFor(device.id), 'unavailable')
    if (!payload) assert(![...pushes].some((job) => job.id === device.id && job.test), 'busy')
    const content = payload || {
      kind: 'sync_alert',
      title: 'Jarvis',
      body: '加密通知已送达 · Encrypted test',
      route: 'settings',
    }
    const enc = encryptedPush(
      { id: randomUUID(), at: new Date().toISOString(), badge: 1, silent: false, ...content },
      device,
    )
    const job = { id: device.id, test: !payload, controller: new AbortController() }
    pushes.add(job)
    try {
      if (job.test) changed()
      const data = JSON.stringify({
        rid: deviceRID(config.keys, device),
        device_id: device.id,
        enc,
        fallback_title: 'Jarvis',
        fallback_body: '有新的进展',
        sandbox: config.pushSandbox !== false,
      })
      const signal = AbortSignal.any([job.controller.signal, AbortSignal.timeout(12000)])
      return await postRelay(relayEndpoint(config.relay, '/v1/push/send'), auth(), data, signal)
    } catch (e) {
      throw Error(relayErrors.includes(e?.message) ? e.message : 'relay_offline')
    } finally {
      pushes.delete(job)
      if (job.test) changed()
    }
  }
  function notify({ title, body, chatId, work }) {
    if (!config.enabled || !config.relay || disposed || !store.prefs().notify) return
    for (const d of config.devices)
      if (!d.revoked)
        push(d, {
          kind: chatId ? 'chat_reply' : 'sync_alert',
          title: String(title || 'Jarvis').slice(0, 100),
          body: String(body || '').slice(0, 300),
          route: chatId ? (work ? 'work/' : 'chat/') + chatId : 'dream',
        }).catch(() => {})
  }
  function stopRelay() {
    const old = [...rooms.values()]
    rooms.clear()
    for (const p of peers) if (p.room) closePeer(p)
    for (const room of old) room.ws?.terminate()
  }
  function stop() {
    cancelPush()
    clearInterval(timer)
    timer = null
    if (clipboardTimer) {
      ;(options.clearTimeout || clearTimeout)(clipboardTimer)
      clipboardTimer = null
    }
    voice.close()
    for (const p of peers) closePeer(p)
    stopRelay()
    discardInvitation()
    lan = ''
    lastAddress = ''
    lanChanged = false
    networkError = ''
    retry = 0
    const current = server
    server = null
    if (current) current.close()
  }
  async function start() {
    if (!config.enabled || storageIssue || disposed) return
    if (!timer) {
      timer = setInterval(tick, 1000)
      timer.unref()
    }
    reconcile()
    await listen()
  }
  async function action(method, p) {
    assert(!disposed, 'unavailable')
    if (method === 'status') return status()
    if (method === 'copy' || method === 'copyRelay' || method === 'copyRelayToken') {
      const clipboard = options.clipboard || require('electron').clipboard
      assert(
        clipboard && (typeof clipboard.write === 'function' || typeof clipboard.writeText === 'function'),
        'unavailable',
      )
      if (method === 'copyRelay') {
        const text = publicRelayOrigin(config, sandbox)
        assert(text, 'unavailable')
        assert(typeof clipboard.writeText === 'function', 'unavailable')
        await Promise.resolve(clipboard.writeText(text))
        return true
      }
      let secret
      if (method === 'copyRelayToken') {
        assert(config.enabled && !storageIssue && config.relay && config.token, 'unavailable')
        secret = config.token
      } else {
        assert(invite && config.enabled && invite.exp > Date.now() / 1000, 'expired')
        secret = invite.uri
        assert(secret, 'unavailable')
      }
      clipboardTimer = await copySensitive(secret, {
        clipboard,
        platform: options.platform ?? process.platform,
        delayMs: options.clipboardClearMs ?? 60000,
        schedule: options.setTimeout || setTimeout,
        cancel: options.clearTimeout || clearTimeout,
        previousTimer: clipboardTimer,
        onCleared: () => {
          clipboardTimer = null
        },
      })
      return true
    }
    if (method === 'reconnect') {
      assert(config.enabled && !storageIssue, 'unavailable')
      // Do not disturb open sockets, retry a notification or create a new
      // invitation. Keep the relay's rate-limit backoff, even on manual retry.
      for (const room of rooms.values()) if (!room.ws && room.issue !== 'relay_rate') room.next = 0
      await start()
    } else if (method === 'configure') {
      const next = { ...config }
      if (p.enabled !== undefined) {
        assert(typeof p.enabled === 'boolean')
        next.enabled = p.enabled
      }
      if (p.name !== undefined) {
        next.name = deviceName(p.name)
        assert(next.name)
      }
      if (p.address !== undefined) {
        assert(p.address === '' || (!sandbox && addresses().some((r) => r.address === p.address)))
        next.address = p.address
      }
      if (p.pushSandbox !== undefined) {
        assert(typeof p.pushSandbox === 'boolean')
        next.pushSandbox = p.pushSandbox
      }
      if (p.relay !== undefined) {
        next.relay = relayLocation(p.relay, sandbox)
        if (next.relay !== config.relay) next.token = ''
      }
      if (p.token !== undefined) {
        assert(typeof p.token === 'string' && /^[\x21-\x7e]{0,4096}$/.test(p.token))
        next.token = p.token
      }
      if (!next.relay) next.token = ''
      const relayChanged = config.relay !== next.relay || config.token !== next.token
      const adapterChanged = config.address !== next.address
      const invitationChanged = relayChanged || adapterChanged || config.name !== next.name
      const pushChanged = relayChanged || config.pushSandbox !== next.pushSandbox
      save(next, p.relay !== undefined)
      if (!next.enabled) stop()
      else {
        // Apply only the affected links. A phone editing its relay over
        // LAN must not lose that verified session during the hand-off.
        if (invitationChanged) discardInvitation()
        if (pushChanged) cancelPush()
        if (relayChanged) stopRelay()
        if (adapterChanged && server) retireLocal(server)
        await start()
      }
    } else if (method === 'pair') {
      // Recheck at point of use as well as on the periodic network probe.
      if (!sandbox && server && lan) await listen()
      assert(config.enabled && (lan || config.relay), 'unavailable')
      if (!invite || invite.exp <= Date.now() / 1000 || p.refresh === true) {
        const endpoint = lan
        const value = offer(config.keys, { lan, relay: config.relay, name: config.name })
        const qr = await QR.toDataURL(value.uri, { margin: 4, width: 700, errorCorrectionLevel: 'M' })
        assert(config.enabled && !disposed && endpoint === lan, 'unavailable')
        lanChanged = false
        invite?.code.fill(0)
        invite = value
        pairQR = qr
        reconcile()
      }
      changed()
      return { ...status(), uri: invite.uri }
    } else if (method === 'cancel') clearPair()
    else if (['policy', 'revoke', 'push', 'cancelPush'].includes(method)) {
      const d = config.devices.find((d) => d.id === p.id && !d.revoked)
      assert(d, 'not_found')
      if (method === 'push') return push(d)
      if (method === 'cancelPush') cancelPush(d.id, true)
      else if (method === 'policy') {
        assert(Object.hasOwn(wire, p.access), 'invalid_access')
        updateDevice({ ...d, access: p.access })
        // Access ceilings are part of sync.snapshot, not an entity delta.
        if (d.access !== p.access) {
          sync.lock(d.id)
          sync.reset()
        }
      } else {
        updateDevice({ ...d, revoked: true, pushKey: '' })
        sync.lock(d.id)
        cancelPush(d.id)
        voice.revoke(d.id)
        for (const peer of peers)
          if (peer.deviceId === d.id) {
            send(peer, 'event', 'device.revoke_notice', { device_id: d.id })
            closePeer(peer, true)
          }
      }
    } else throw Error('unsupported')
    changed()
    return status()
  }
  async function handle(method, p = {}) {
    const next = command.then(() => action(method, p))
    if (method !== 'push') command = next.catch(() => {})
    return next
  }
  command = start().catch(() => {
    networkError = 'listen'
  })
  return {
    handle,
    notify,
    observe(topic, data) {
      try {
        sync.observe(topic, data)
      } catch {}
    },
    dispose() {
      disposed = true
      stop()
      sync.dispose()
      voice.close()
    },
  }
}
module.exports = { createPhone, relayLocation, relayEndpoint, addresses, copySensitive }
