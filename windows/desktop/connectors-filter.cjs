'use strict'
const http = require('node:http')
const crypto = require('node:crypto')

const DEFAULT_PORT = 47890
const LEASE_TTL_MS = 30000
const RECEIPT_TTL_MS = 86400000
const MAX_RECEIPTS = 4096
const MAX_WAITERS = 32
const MAX_BATCH_BYTES = 1048576
const CLIENT_HEARTBEAT_MS = 40000

const assert = (value, code = 'filter_invalid') => {
  if (!value) throw Error(code)
}
const key = () => crypto.randomBytes(32).toString('hex')
const same = (a, b) =>
  typeof a === 'string' &&
  typeof b === 'string' &&
  a.length > 0 &&
  Buffer.byteLength(a) === Buffer.byteLength(b) &&
  crypto.timingSafeEqual(Buffer.from(a), Buffer.from(b))
const initial = () => ({ enabled: false, port: DEFAULT_PORT, policy: '1', revision: 0 })

function loopbackRequest({ port, method, path, headers = {}, body = null, timeoutMs = 5000 }) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      {
        hostname: '127.0.0.1',
        port,
        method,
        path,
        headers: {
          Host: '127.0.0.1:' + port,
          ...headers,
          ...(body != null ? { 'Content-Length': Buffer.byteLength(body) } : {}),
        },
        timeout: timeoutMs,
      },
      (res) => {
        const chunks = []
        res.on('data', (chunk) => chunks.push(chunk))
        res.on('end', () => {
          resolve({
            status: res.statusCode || 0,
            headers: res.headers,
            body: Buffer.concat(chunks),
          })
        })
      },
    )
    req.on('timeout', () => req.destroy(Error('filter_timeout')))
    req.on('error', reject)
    if (body != null) req.write(body)
    req.end()
  })
}

function gateway({ getSecret, setSecret, notify, timeout = 90000 }) {
  let server,
    config = initial(),
    token,
    port = 0,
    closed = false,
    lastPollAt = null,
    lastNotifiedPoll = 0
  const pending = new Map()
  const waiters = []
  const receipts = new Map()
  const totals = { seen: 0, kept: 0, rejected: 0 }
  const buckets = new Map()
  let lastBatch = { seen: 0, kept: 0, dropped: 0, lastProcessedAt: null }

  function pruneMetrics(now) {
    const curMin = Math.floor(now / 60000)
    for (const minute of buckets.keys()) {
      if (minute <= curMin - 1440 || minute > curMin) buckets.delete(minute)
    }
    if (lastBatch.lastProcessedAt && now - lastBatch.lastProcessedAt > RECEIPT_TTL_MS) {
      lastBatch = { seen: 0, kept: 0, dropped: 0, lastProcessedAt: null }
    }
  }

  function recordMetric(source, seenCount, keptCount) {
    if (source === 'self-test') return
    const now = Date.now()
    const minute = Math.floor(now / 60000)
    const droppedCount = Math.max(0, seenCount - keptCount)
    lastBatch = { seen: seenCount, kept: keptCount, dropped: droppedCount, lastProcessedAt: now }
    let bySource = buckets.get(minute)
    if (!bySource) {
      bySource = new Map()
      buckets.set(minute, bySource)
    }
    const prev = bySource.get(source) || { seen: 0, kept: 0, dropped: 0, lastProcessedAt: 0 }
    prev.seen += seenCount
    prev.kept += keptCount
    prev.dropped += droppedCount
    prev.lastProcessedAt = now
    bySource.set(source, prev)
    if (buckets.size > 1440) pruneMetrics(now)
  }

  function metricsSnapshot() {
    const now = Date.now()
    pruneMetrics(now)
    const bySource = {}
    for (const row of buckets.values()) {
      for (const [source, counts] of row.entries()) {
        const total = bySource[source] || { seen: 0, kept: 0, dropped: 0, lastProcessedAt: 0 }
        total.seen += counts.seen
        total.kept += counts.kept
        total.dropped += counts.dropped
        if (counts.lastProcessedAt > total.lastProcessedAt) total.lastProcessedAt = counts.lastProcessedAt
        bySource[source] = total
      }
    }
    return { last: { ...lastBatch }, bySource }
  }

  function touchClient() {
    const now = Date.now()
    const wasConnected = lastPollAt != null && now - lastPollAt < CLIENT_HEARTBEAT_MS
    lastPollAt = now
    if (!wasConnected || now - lastNotifiedPoll > 5000) {
      lastNotifiedPoll = now
      notify()
    }
  }

  function isLeased(item, now = Date.now()) {
    return !!(item.lease && item.leased && now - item.leased < LEASE_TTL_MS)
  }

  function leaseItem(item) {
    const lease = key()
    item.leased = Date.now()
    item.lease = lease
    clearTimeout(item.leaseTimer)
    item.leaseTimer = setTimeout(() => {
      if (pending.get(item.id) !== item || item.lease !== lease) return
      item.lease = null
      item.leased = null
      item.leaseTimer = null
      distribute()
    }, LEASE_TTL_MS)
    item.leaseTimer.unref?.()
    return lease
  }

  function takeNextEligible() {
    const now = Date.now()
    const busyScopes = new Set()
    for (const item of pending.values()) {
      if (isLeased(item, now)) busyScopes.add(item.scopeKey)
    }
    for (const item of pending.values()) {
      if (!isLeased(item, now) && !busyScopes.has(item.scopeKey)) return item
    }
    return null
  }

  function sendBatch(respond, item) {
    const lease = leaseItem(item)
    respond(200, item.raw, {
      'Content-Type': 'application/x-ndjson; charset=utf-8',
      'X-Batch': item.id,
      'X-Lease': lease,
      'X-Count': String(item.rows.length),
      'X-Source': item.source,
      'X-Scope': item.scope,
      'X-Policy': config.policy,
    })
  }

  function distribute() {
    while (waiters.length > 0) {
      const item = takeNextEligible()
      if (!item) break
      const waiter = waiters.shift()
      waiter.cleanup()
      if (!waiter.res.headersSent && !waiter.res.writableEnded && !waiter.res.destroyed) {
        sendBatch(waiter.respond, item)
      }
    }
  }

  function clearWaiters(code = 204, headers = {}) {
    while (waiters.length > 0) {
      const waiter = waiters.shift()
      waiter.cleanup()
      waiter.respond(code, '', headers)
    }
  }

  function status() {
    const now = Date.now()
    const { last, bySource } = metricsSnapshot()
    const online = !!server?.listening
    const clientConnected =
      online && (waiters.length > 0 || (lastPollAt != null && now - lastPollAt < CLIENT_HEARTBEAT_MS))
    return {
      ...config,
      port: port || config.port,
      configuredPort: config.port,
      online,
      pending: pending.size,
      ...totals,
      dropped: Math.max(0, totals.seen - totals.kept - totals.rejected),
      lastPollAt,
      clientConnected,
      lastBatch: last,
      stats: bySource,
    }
  }

  const tokenKey = 'connector-filter-token'

  function hasDuplicateHost(rawHeaders = []) {
    let count = 0
    for (let i = 0; i < rawHeaders.length; i += 2) {
      if (rawHeaders[i].toLowerCase() === 'host') count++
    }
    return count !== 1
  }

  function allowedHost(hostHeader) {
    if (typeof hostHeader !== 'string' || !port) return false
    const lower = hostHeader.toLowerCase()
    return lower === '127.0.0.1:' + port || lower === 'localhost:' + port
  }

  function route(req, res) {
    const respond = (code, body = '', headers = {}) => {
      if (res.headersSent || res.writableEnded || res.destroyed) return
      const payload = Buffer.isBuffer(body) ? body : Buffer.from(body)
      const base = {
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
        Connection: 'close',
        ...(code !== 204 ? { 'Content-Length': String(payload.length) } : {}),
        ...headers,
      }
      res.writeHead(code, base)
      res.end(code === 204 ? undefined : payload)
    }

    if (
      req.headers.origin !== undefined ||
      hasDuplicateHost(req.rawHeaders) ||
      !allowedHost(req.headers.host)
    ) {
      return respond(403)
    }

    if (!token || !same(req.headers.authorization, 'Bearer ' + token)) {
      return respond(401, '', { 'WWW-Authenticate': 'Bearer' })
    }

    let parsed
    try {
      parsed = new URL(req.url || '/', 'http://127.0.0.1')
    } catch {
      return respond(400)
    }

    if (req.headers['content-encoding'] !== undefined || req.headers['transfer-encoding'] !== undefined) {
      return respond(400)
    }

    if (req.method === 'GET' && parsed.pathname === '/v1/filter/batches/next') {
      if (
        req.headers['content-length'] !== undefined &&
        !/^0+$/.test(String(req.headers['content-length']).trim())
      ) {
        return respond(400)
      }
      let waitMs = 0
      if (parsed.search) {
        const keys = [...parsed.searchParams.keys()]
        const rawWaits = parsed.searchParams.getAll('wait_ms')
        if (keys.some((k) => k !== 'wait_ms') || rawWaits.length !== 1 || !/^-?\d+$/.test(rawWaits[0])) {
          return respond(400)
        }
        waitMs = Math.max(0, Math.min(30000, Number(rawWaits[0])))
      }
      if (waiters.length >= MAX_WAITERS) return respond(429)
      touchClient()
      const item = takeNextEligible()
      if (item) return sendBatch(respond, item)
      if (waitMs === 0) return respond(204)

      let settled = false
      const waiter = { req, res, respond, timer: null, cleanup: null }
      const onClose = () => {
        waiter.cleanup()
      }
      waiter.cleanup = () => {
        if (settled) return
        settled = true
        clearTimeout(waiter.timer)
        const idx = waiters.indexOf(waiter)
        if (idx >= 0) waiters.splice(idx, 1)
        req.off('close', onClose)
        res.off('close', onClose)
      }
      waiter.timer = setTimeout(() => {
        waiter.cleanup()
        respond(204)
      }, waitMs)
      waiter.timer.unref?.()
      waiters.push(waiter)
      req.once('close', onClose)
      res.once('close', onClose)
      return
    }

    const id = parsed.pathname.match(/^\/v1\/filter\/batches\/([a-f0-9-]{16,64})\/result$/)?.[1]
    if (!id || req.method !== 'POST') return respond(404)

    touchClient()
    const lease = req.headers['x-lease']
    const policyHeader = req.headers['x-policy']
    const keep = req.headers['x-keep'] ?? ''
    if (typeof lease !== 'string' || !lease || policyHeader !== config.policy) {
      return respond(409)
    }

    const now = Date.now()
    const prior = receipts.get(id)
    const hasPrior = !!(prior && prior.expires > now)
    const item = pending.get(id)
    if (!hasPrior) {
      if (!item || !item.lease || !same(lease, item.lease)) return respond(409)
      if (typeof keep !== 'string' || !/^[01]+$/.test(keep) || keep.length !== item.rows.length) {
        return respond(400)
      }
    }

    if (req.headers['content-length'] !== undefined) {
      const rawLen = String(req.headers['content-length']).trim()
      if (!/^\d+$/.test(rawLen)) return respond(400)
      const declaredLen = Number(rawLen)
      if (!Number.isSafeInteger(declaredLen)) return respond(400)
      if (declaredLen > MAX_BATCH_BYTES) return respond(413)
      if (!hasPrior && declaredLen > item.raw.length) return respond(422)
    }

    const buffers = []
    let size = 0
    let tooLarge = false

    req.on('data', (buf) => {
      if (tooLarge || res.headersSent) return
      size += buf.length
      if (size > MAX_BATCH_BYTES) {
        tooLarge = true
        respond(413)
        return
      }
      buffers.push(buf)
    })

    req.on('end', () => {
      if (tooLarge || res.headersSent) return
      const body = Buffer.concat(buffers)
      const digest = crypto
        .createHash('sha256')
        .update(`${lease}\n${policyHeader}\n${keep}\n`)
        .update(body)
        .digest('hex')

      const currentTime = Date.now()
      const existing = receipts.get(id)
      if (existing && existing.expires > currentTime) {
        if (same(existing.digest, digest)) {
          return respond(200, JSON.stringify({ ok: true, replayed: true }), {
            'Content-Type': 'application/json; charset=utf-8',
          })
        }
        return respond(409)
      }

      const current = pending.get(id)
      if (!current || !current.lease || !same(lease, current.lease)) return respond(409)
      if (typeof keep !== 'string' || !/^[01]+$/.test(keep) || keep.length !== current.rows.length) {
        return respond(400)
      }
      const expected = Buffer.from(current.lines.filter((_, i) => keep[i] === '1').join(''))
      if (!expected.equals(body)) return respond(422)

      if (receipts.size >= MAX_RECEIPTS) {
        for (const [receiptId, entry] of receipts.entries()) {
          if (entry.expires <= currentTime) receipts.delete(receiptId)
        }
        if (receipts.size >= MAX_RECEIPTS) {
          const oldest = receipts.keys().next().value
          if (oldest !== undefined) receipts.delete(oldest)
        }
      }
      receipts.set(id, { digest, expires: currentTime + RECEIPT_TTL_MS })

      current.finish(
        null,
        current.rows.filter((_, i) => keep[i] === '1'),
      )
      respond(200, JSON.stringify({ ok: true, replayed: false }), {
        'Content-Type': 'application/json; charset=utf-8',
      })
    })
    req.on('error', () => respond(400))
  }

  function stop() {
    port = 0
    token = null
    lastPollAt = null
    clearWaiters(503)
    receipts.clear()
    for (const job of [...pending.values()]) job.finish(Error('filter_stopped'))
    if (server) {
      server.close()
      server.closeAllConnections()
      server = null
    }
  }

  function listenOn(tryPort) {
    return new Promise((resolve, reject) => {
      const instance = http.createServer({ headersTimeout: 10000, requestTimeout: 45000 }, route)
      instance.setTimeout(45000, (s) => s.destroy())
      instance.maxConnections = 64
      server = instance
      instance.once('error', (err) => {
        if (server === instance) {
          server = null
          port = 0
        }
        try {
          instance.close()
        } catch {}
        reject(err)
      })
      instance.listen(tryPort, '127.0.0.1', () => {
        if (closed || instance !== server) {
          instance.close()
          reject(Error('filter_stopped'))
          return
        }
        port = instance.address().port
        resolve()
      })
    })
  }

  async function start(settings) {
    assert(!closed)
    const next = { ...initial(), ...settings }
    assert(
      Number.isInteger(next.port) && (!next.port || (next.port >= 1024 && next.port < 65536)),
      'invalid_port',
    )
    assert(typeof next.policy === 'string' && /^[a-zA-Z0-9._-]{1,64}$/.test(next.policy), 'invalid_policy')
    stop()
    config = next
    if (!next.enabled) return status()
    token = getSecret(tokenKey)
    if (!token) {
      token = key()
      setSecret(tokenKey, token)
    }
    try {
      await listenOn(next.port)
    } catch (err) {
      if (err?.code === 'EADDRINUSE' && next.port === DEFAULT_PORT && !closed && !settings?.strictPort) {
        try {
          await listenOn(0)
        } catch (fallbackErr) {
          stop()
          throw Error(fallbackErr?.message === 'filter_stopped' ? 'filter_stopped' : 'port_in_use')
        }
      } else {
        stop()
        throw Error(err?.message === 'filter_stopped' ? 'filter_stopped' : 'port_in_use')
      }
    }
    return status()
  }

  function batch(source, scope, rows, lines, signal) {
    assert(server?.listening, 'filter_offline')
    assert(!signal?.aborted, 'cancelled')
    assert(pending.size < 64, 'filter_busy')
    const isSelfTest = source === 'self-test'
    const scopeKey = `${source}\0${scope || ''}`
    return new Promise((resolve, reject) => {
      const id = key()
      const raw = Buffer.from(lines.join(''))
      const abort = () => finish(Error('cancelled'))
      const timer = setTimeout(() => finish(Error('filter_timeout')), timeout)
      timer.unref?.()
      const entry = {
        id,
        source,
        scope: String(scope || ''),
        scopeKey,
        lines,
        rows,
        raw,
        lease: null,
        leased: null,
        leaseTimer: null,
        finish,
      }
      function finish(error, result) {
        if (!pending.delete(id)) return
        clearTimeout(timer)
        clearTimeout(entry.leaseTimer)
        signal?.removeEventListener('abort', abort)
        if (error) {
          if (!isSelfTest) totals.rejected += rows.length
          reject(error)
        } else {
          if (!isSelfTest) {
            totals.kept += result.length
            recordMetric(source, rows.length, result.length)
          }
          resolve(result)
        }
        distribute()
        if (!isSelfTest) notify()
      }
      if (!isSelfTest) totals.seen += rows.length
      pending.set(id, entry)
      signal?.addEventListener('abort', abort, { once: true })
      distribute()
      if (!isSelfTest) notify()
    })
  }

  async function filter(source, scope, records, signal) {
    if (!config.enabled) return records
    const revision = config.revision
    let kept = [],
      lines = [],
      rows = [],
      size = 0
    async function flush() {
      if (!rows.length) return
      kept.push(...(await batch(source, scope, rows, lines, signal)))
      assert(config.revision === revision, 'filter_stopped')
      lines = []
      rows = []
      size = 0
    }
    for (const r of records) {
      const line =
        JSON.stringify({ id: r.id, source, rev: r.updated, record_type: 'activity', payload: r }) + '\n'
      const len = Buffer.byteLength(line)
      assert(len <= MAX_BATCH_BYTES, 'size')
      if (size + len > MAX_BATCH_BYTES || rows.length >= 250) await flush()
      rows.push(r)
      lines.push(line)
      size += len
    }
    await flush()
    return kept
  }

  async function selfTest({ isolated = false } = {}) {
    const startedAt = Date.now()
    const sample = [
      { id: 'test-1', updated: new Date().toISOString(), title: 'Sample 1', body: 'public' },
      { id: 'test-2', updated: new Date().toISOString(), title: 'Sample 2', body: 'private' },
    ]
    const useExternal =
      !isolated &&
      !!server?.listening &&
      (waiters.length > 0 || (lastPollAt != null && Date.now() - lastPollAt < CLIENT_HEARTBEAT_MS))
    if (useExternal) {
      const ac = new AbortController()
      const timer = setTimeout(() => ac.abort(), 5000)
      timer.unref?.()
      try {
        const kept = await filter('self-test', 'jarvis-self-test', sample, ac.signal)
        return {
          ok: true,
          success: true,
          external: true,
          kept: kept.length,
          seen: sample.length,
          latencyMs: Date.now() - startedAt,
          status: 200,
        }
      } catch (err) {
        return {
          ok: false,
          success: false,
          external: true,
          kept: 0,
          seen: sample.length,
          latencyMs: Date.now() - startedAt,
          status: err?.message === 'cancelled' ? 504 : 0,
          error: err?.message || 'filter_timeout',
        }
      } finally {
        clearTimeout(timer)
      }
    }

    // Isolated ephemeral loopback self-test: separate listener, token, and state so it
    // completes in <500ms without hanging when no external client is attached and never
    // increments production seen/kept/rejected counters or per-source stats.
    let ephemeralSecret = null
    const probe = gateway({
      getSecret: () => ephemeralSecret,
      setSecret: (_, v) => {
        ephemeralSecret = v
      },
      notify: () => {},
      timeout: 5000,
    })
    try {
      const st = await probe.start({
        enabled: true,
        port: 0,
        policy: config.policy || '1',
        revision: 0,
      })
      const probeToken = probe.token()
      const auth = { Authorization: 'Bearer ' + probeToken }
      const pendingFilter = probe.filter('self-test', 'jarvis-self-test', sample)
      const nextRes = await loopbackRequest({
        port: st.port,
        method: 'GET',
        path: '/v1/filter/batches/next?wait_ms=3000',
        headers: auth,
      })
      if (nextRes.status !== 200) {
        probe.dispose()
        await pendingFilter.catch(() => {})
        return {
          ok: false,
          success: false,
          external: false,
          kept: 0,
          seen: sample.length,
          latencyMs: Date.now() - startedAt,
          status: nextRes.status,
        }
      }
      const lines = nextRes.body
        .toString('utf8')
        .split('\n')
        .filter(Boolean)
        .map((line) => line + '\n')
      const batchId = nextRes.headers['x-batch']
      const leaseId = nextRes.headers['x-lease']
      const policyVer = nextRes.headers['x-policy']
      const postRes = await loopbackRequest({
        port: st.port,
        method: 'POST',
        path: `/v1/filter/batches/${batchId}/result`,
        headers: {
          ...auth,
          'Content-Type': 'application/x-ndjson; charset=utf-8',
          'X-Lease': leaseId,
          'X-Policy': policyVer,
          'X-Keep': '10',
        },
        body: Buffer.from(lines[0] || '', 'utf8'),
      })
      const kept = await pendingFilter
      let ack = null
      try {
        ack = JSON.parse(postRes.body.toString('utf8'))
      } catch {}
      const ok = postRes.status === 200 && ack?.ok === true && kept.length === 1 && kept[0].id === 'test-1'
      return {
        ok,
        success: ok,
        external: false,
        kept: kept.length,
        seen: sample.length,
        latencyMs: Date.now() - startedAt,
        status: postRes.status,
      }
    } finally {
      probe.dispose()
    }
  }

  return {
    start,
    status,
    filter,
    selfTest,
    token: () => {
      assert(token, 'filter_offline')
      return token
    },
    rotate: () => {
      assert(token, 'filter_offline')
      const next = key()
      setSecret(tokenKey, next)
      token = next
      lastPollAt = null
      clearWaiters(401, { 'WWW-Authenticate': 'Bearer' })
      for (const job of pending.values()) {
        clearTimeout(job.leaseTimer)
        job.lease = null
        job.leased = null
        job.leaseTimer = null
      }
      notify()
      return next
    },
    dispose() {
      closed = true
      stop()
    },
  }
}

module.exports = { gateway, initial, DEFAULT_PORT }
