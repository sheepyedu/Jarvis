'use strict'
// Loopback-only authenticated HTTP proxy and verified chunked reader for remote
// files, images, videos, and audio served by jarvis_remote_daemon.py.
// Mirrors macOS RemoteMediaProxy.swift with TOCTOU guards, image bomb checks,
// bounded LRU caching, and concurrency limiting.

const http = require('node:http')
const fs = require('node:fs')
const path = require('node:path')
const { randomBytes, randomUUID } = require('node:crypto')

const RemoteMediaLimits = Object.freeze({
  readChunkSize: 384 * 1024, // 384 KiB
  rangeChunkSize: 256 * 1024, // 256 KiB
  maxFullReadBytes: 50 * 1024 * 1024, // 50 MiB
  maxImageBytes: 8 * 1024 * 1024, // 8 MiB
  maxImageDimension: 32768,
  maxImagePixels: 33554432, // 32M pixels
  lruMaxItems: 128,
  lruMaxBytes: 16 * 1024 * 1024, // 16 MiB
  maxConcurrentPreviews: 4,
})

function mediaError(code, message) {
  return Object.assign(Error(message || code), { code, mediaError: true })
}

function validWorkspacePath(value) {
  return (
    typeof value === 'string' &&
    (value === '~' || value.startsWith('~/') || value.startsWith('/')) &&
    Buffer.byteLength(value, 'utf8') <= 4096 &&
    !/[\x00-\x1f\x7f-\x9f]/.test(value)
  )
}

function resolveRemotePath(context, remotePath) {
  if (
    !context ||
    typeof context.serverID !== 'string' ||
    !context.serverID ||
    typeof context.serverInstanceID !== 'string' ||
    !context.serverInstanceID ||
    !validWorkspacePath(context.workspacePath)
  ) {
    throw mediaError('invalid_context', 'Invalid remote context')
  }
  if (
    typeof remotePath !== 'string' ||
    !remotePath ||
    remotePath.startsWith('//') ||
    remotePath.startsWith('~') ||
    remotePath.includes('\\') ||
    /[\x00-\x1f\x7f-\x9f]/.test(remotePath)
  ) {
    throw mediaError('invalid_path', 'Invalid remote path')
  }
  const full = remotePath.startsWith('/') ? remotePath : context.workspacePath + '/' + remotePath
  const parts = full.split('/').filter((p) => p && p !== '.')
  if (!parts.length || parts.includes('..') || Buffer.byteLength(full, 'utf8') > 4096) {
    throw mediaError('invalid_path', 'Invalid remote path')
  }
  return (full.startsWith('/') ? '/' : '') + parts.join('/')
}

function parseRemoteStat(row) {
  if (
    !row ||
    typeof row !== 'object' ||
    typeof row.path !== 'string' ||
    !Number.isSafeInteger(row.size) ||
    row.size < 0 ||
    typeof row.mtime !== 'number' ||
    !Number.isFinite(row.mtime) ||
    typeof row.ctime !== 'number' ||
    !Number.isFinite(row.ctime) ||
    typeof row.is_regular !== 'boolean' ||
    typeof row.mime !== 'string' ||
    typeof row.kind !== 'string'
  ) {
    throw mediaError('invalid_reply', 'Invalid remote stat reply')
  }
  return {
    path: row.path,
    size: row.size,
    mtime: row.mtime,
    ctime: row.ctime,
    isRegular: row.is_regular,
    mime: row.mime,
    kind: row.kind,
  }
}

function matchesStat(a, b) {
  return (
    !!a &&
    !!b &&
    b.isRegular === true &&
    a.path === b.path &&
    a.size === b.size &&
    a.mtime === b.mtime &&
    a.ctime === b.ctime
  )
}

function parseRemoteChunk(row) {
  if (
    !row ||
    typeof row !== 'object' ||
    !Number.isSafeInteger(row.offset) ||
    row.offset < 0 ||
    !Number.isSafeInteger(row.size) ||
    row.size < 0 ||
    typeof row.mtime !== 'number' ||
    !Number.isFinite(row.mtime) ||
    typeof row.ctime !== 'number' ||
    !Number.isFinite(row.ctime) ||
    typeof row.eof !== 'boolean' ||
    typeof row.data_b64 !== 'string' ||
    Buffer.byteLength(row.data_b64, 'utf8') > 512 * 1024 ||
    !Number.isSafeInteger(row.length) ||
    row.length < 0
  ) {
    throw mediaError('invalid_reply', 'Invalid remote chunk reply')
  }
  const data = Buffer.from(row.data_b64, 'base64')
  if (data.length !== row.length) {
    throw mediaError('invalid_reply', 'Chunk byte length mismatch')
  }
  return {
    data,
    offset: row.offset,
    size: row.size,
    mtime: row.mtime,
    ctime: row.ctime,
    eof: row.eof,
  }
}

function validateChunk(stat, chunk, expectedOffset, expectedLength) {
  if (
    chunk.size !== stat.size ||
    chunk.mtime !== stat.mtime ||
    chunk.ctime !== stat.ctime ||
    chunk.offset !== expectedOffset ||
    chunk.data.length !== expectedLength ||
    chunk.eof !== (expectedOffset + expectedLength === stat.size)
  ) {
    throw mediaError('file_changed_during_read', 'Remote file changed during read')
  }
}

// Parse single HTTP Range header (`bytes=start-end`, `bytes=start-`, `bytes=-suffix`).
// Returns half-open `[start, end)` or `null` if unsatisfiable/invalid.
function parseByteRange(headerValue, size) {
  if (typeof headerValue !== 'string' || !Number.isSafeInteger(size) || size <= 0) return null
  if (!/^bytes=/i.test(headerValue)) return null
  const spec = headerValue.slice(6)
  if (spec.includes(',')) return null
  const parts = spec.split('-')
  if (parts.length !== 2) return null
  const parseNum = (s) => {
    if (!s || !/^[0-9]+$/.test(s)) return null
    const n = Number(s)
    if (!Number.isFinite(n)) return Number.MAX_SAFE_INTEGER
    return n > Number.MAX_SAFE_INTEGER ? Number.MAX_SAFE_INTEGER : n
  }
  if (parts[0] === '') {
    const suffix = parseNum(parts[1])
    if (suffix === null || suffix <= 0) return null
    return { start: size - Math.min(suffix, size), end: size }
  }
  const start = parseNum(parts[0])
  if (start === null || start >= size) return null
  if (parts[1] === '') return { start, end: size }
  const last = parseNum(parts[1])
  if (last === null || start > last) return null
  return { start, end: Math.min(last, size - 1) + 1 }
}

// Pure binary image header inspector (PNG, JPEG, GIF, WebP, BMP) so we reject
// decompression bombs BEFORE any pixel decoder allocates memory.
function inspectImageDimensions(buf) {
  if (!Buffer.isBuffer(buf) || buf.length < 10) return null
  // PNG: 89 50 4E 47 0D 0A 1A 0A + IHDR
  if (
    buf.length >= 24 &&
    buf[0] === 0x89 &&
    buf[1] === 0x50 &&
    buf[2] === 0x4e &&
    buf[3] === 0x47 &&
    buf[4] === 0x0d &&
    buf[5] === 0x0a &&
    buf[6] === 0x1a &&
    buf[7] === 0x0a &&
    buf.toString('ascii', 12, 16) === 'IHDR'
  ) {
    return { format: 'png', width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) }
  }
  // GIF87a / GIF89a
  if (buf.length >= 10 && (buf.toString('ascii', 0, 6) === 'GIF87a' || buf.toString('ascii', 0, 6) === 'GIF89a')) {
    return { format: 'gif', width: buf.readUInt16LE(6), height: buf.readUInt16LE(8) }
  }
  // BMP
  if (buf.length >= 26 && buf[0] === 0x42 && buf[1] === 0x4d) {
    const dibSize = buf.readUInt32LE(14)
    if (dibSize === 12 && buf.length >= 22) {
      return { format: 'bmp', width: buf.readUInt16LE(18), height: buf.readUInt16LE(20) }
    }
    if (dibSize >= 40) {
      return { format: 'bmp', width: Math.abs(buf.readInt32LE(18)), height: Math.abs(buf.readInt32LE(22)) }
    }
  }
  // WebP: RIFF <size> WEBP <VP8 |VP8L|VP8X>
  if (buf.length >= 30 && buf.toString('ascii', 0, 4) === 'RIFF' && buf.toString('ascii', 8, 12) === 'WEBP') {
    const chunk = buf.toString('ascii', 12, 16)
    if (chunk === 'VP8X' && buf.length >= 30) {
      const width = 1 + (buf[24] | (buf[25] << 8) | (buf[26] << 16))
      const height = 1 + (buf[27] | (buf[28] << 8) | (buf[29] << 16))
      return { format: 'webp', width, height }
    }
    if (chunk === 'VP8L' && buf.length >= 25 && buf[20] === 0x2f) {
      const bits = buf.readUInt32LE(21)
      const width = (bits & 0x3fff) + 1
      const height = ((bits >> 14) & 0x3fff) + 1
      return { format: 'webp', width, height }
    }
    if (chunk === 'VP8 ' && buf.length >= 30 && buf[23] === 0x9d && buf[24] === 0x01 && buf[25] === 0x2a) {
      const width = buf.readUInt16LE(26) & 0x3fff
      const height = buf.readUInt16LE(28) & 0x3fff
      return { format: 'webp', width, height }
    }
  }
  // JPEG: FF D8 ... SOF0..SOF15 (excluding DHT=C4, JPG=C8, DAC=CC)
  if (buf[0] === 0xff && buf[1] === 0xd8) {
    let offset = 2
    while (offset + 4 < buf.length) {
      while (offset < buf.length && buf[offset] !== 0xff) offset++
      while (offset < buf.length && buf[offset] === 0xff) offset++
      if (offset >= buf.length) break
      const marker = buf[offset++]
      if (marker === 0xd9 || marker === 0xda) break // EOI or SOS
      if (marker >= 0xd0 && marker <= 0xd8) continue // standalone RST/SOI
      if (offset + 2 > buf.length) break
      const segLen = buf.readUInt16BE(offset)
      if (segLen < 2 || offset + segLen > buf.length) break
      const isSOF =
        (marker >= 0xc0 && marker <= 0xc3) ||
        (marker >= 0xc5 && marker <= 0xc7) ||
        (marker >= 0xc9 && marker <= 0xcb) ||
        (marker >= 0xcd && marker <= 0xcf)
      if (isSOF && segLen >= 7 && offset + 7 <= buf.length) {
        const height = buf.readUInt16BE(offset + 3)
        const width = buf.readUInt16BE(offset + 5)
        return { format: 'jpeg', width, height }
      }
      offset += segLen
    }
  }
  return null
}

function checkImageBomb(buf) {
  if (!Buffer.isBuffer(buf) || buf.length === 0 || buf.length > RemoteMediaLimits.maxImageBytes) {
    throw mediaError('image_bomb_rejected', 'Image exceeds 8 MiB limit or is empty')
  }
  const dims = inspectImageDimensions(buf)
  if (!dims || !Number.isInteger(dims.width) || !Number.isInteger(dims.height) || dims.width <= 0 || dims.height <= 0) {
    throw mediaError('image_bomb_rejected', 'Could not verify image dimensions')
  }
  if (
    dims.width > RemoteMediaLimits.maxImageDimension ||
    dims.height > RemoteMediaLimits.maxImageDimension
  ) {
    throw mediaError('image_bomb_rejected', `Image dimensions ${dims.width}x${dims.height} exceed limit`)
  }
  if (BigInt(dims.width) * BigInt(dims.height) > BigInt(RemoteMediaLimits.maxImagePixels)) {
    throw mediaError('image_bomb_rejected', `Image pixels ${dims.width}x${dims.height} exceed 33554432 limit`)
  }
  return dims
}

function isGoneError(err) {
  if (!err) return false
  const code = String(err.code || '')
  const msg = String(err.message || '')
  if (
    [
      'untrusted',
      'file_changed_during_read',
      'not_regular',
      'not_found',
      'file_not_found',
      'file_changed',
      'forbidden_path',
      'invalid_path',
      'forbidden_memory',
      'server_instance_changed',
      'identity',
      'hostKeyChanged',
      'serverReplaced',
      'authRequired',
      'ENOENT',
    ].includes(code)
  ) {
    return true
  }
  if (err.gone === true || err.untrusted === true) return true
  return /file_changed|not_regular|forbidden_path|not_found|invalid_path|server_instance|服务实例已更换|服务身份|主机指纹|request_failed/i.test(
    msg,
  )
}

class RemoteFilePreviewReader {
  constructor(backend) {
    this.backend = backend
  }

  async _stream(context, resolvedPath, preStat, consume) {
    if (!preStat.isRegular || preStat.size < 0) {
      throw mediaError('not_regular', 'Remote file is not a regular file')
    }
    let offset = 0
    let totalBytes = 0
    try {
      while (offset < preStat.size) {
        const length = Math.min(RemoteMediaLimits.readChunkSize, preStat.size - offset)
        const rawChunk = await this.backend.readChunk(context, resolvedPath, offset, length)
        const chunk = rawChunk.data ? rawChunk : parseRemoteChunk(rawChunk)
        validateChunk(preStat, chunk, offset, length)
        await consume(chunk.data)
        offset += chunk.data.length
        totalBytes += chunk.data.length
      }
      if (totalBytes !== preStat.size) {
        throw mediaError('file_changed_during_read', 'Byte count mismatch after chunked read')
      }
      // Post-read stat TOCTOU guard: verify size, mtime, and ctime remain identical.
      const rawPost = await this.backend.stat(context, resolvedPath)
      const postStat = rawPost.isRegular !== undefined ? rawPost : parseRemoteStat(rawPost)
      if (!matchesStat(preStat, postStat)) {
        throw mediaError('file_changed_during_read', 'Remote file changed during read (post-read stat mismatch)')
      }
    } catch (err) {
      if (
        ['file_changed', 'not_regular', 'request_failed', 'not_found'].includes(err?.code) ||
        /file_changed|not_regular|not_found/.test(String(err?.message || ''))
      ) {
        throw mediaError('file_changed_during_read', err.message || 'Remote file changed during read')
      }
      throw err
    }
  }

  async readAll(context, remotePath, maxBytes = RemoteMediaLimits.maxFullReadBytes) {
    const resolved = resolveRemotePath(context, remotePath)
    const rawStat = await this.backend.stat(context, resolved)
    const preStat = rawStat.isRegular !== undefined ? rawStat : parseRemoteStat(rawStat)
    if (!preStat.isRegular || preStat.size < 0) throw mediaError('not_regular', 'Not a regular file')
    const cap = Math.min(maxBytes, RemoteMediaLimits.maxFullReadBytes)
    if (preStat.size > cap) throw mediaError('file_too_large', 'Remote file exceeds maximum read size')
    const chunks = []
    await this._stream(context, resolved, preStat, (buf) => {
      chunks.push(buf)
    })
    const combined = Buffer.concat(chunks)
    if (combined.length !== preStat.size) {
      throw mediaError('file_changed_during_read', 'Final buffer size does not match stat size')
    }
    return { data: combined, stat: preStat }
  }

  async download(context, remotePath, destPath) {
    if (typeof destPath !== 'string' || !path.isAbsolute(destPath) || destPath.includes('\0')) {
      throw mediaError('invalid_path', 'Invalid destination path')
    }
    const resolved = resolveRemotePath(context, remotePath)
    const rawStat = await this.backend.stat(context, resolved)
    const preStat = rawStat.isRegular !== undefined ? rawStat : parseRemoteStat(rawStat)
    if (!preStat.isRegular || preStat.size < 0) throw mediaError('not_regular', 'Not a regular file')
    if (preStat.size > RemoteMediaLimits.maxFullReadBytes) {
      throw mediaError('file_too_large', 'Remote file exceeds 50 MiB limit')
    }
    const dir = path.dirname(destPath)
    const staging = path.join(dir, '.jarvis-' + randomUUID() + '.tmp')
    let fh = null
    let committed = false
    try {
      fh = await fs.promises.open(staging, 'wx', 0o600)
      await this._stream(context, resolved, preStat, async (buf) => {
        let written = 0
        while (written < buf.length) {
          const res = await fh.write(buf, written, buf.length - written, null)
          if (!res.bytesWritten) throw mediaError('write_failed', 'Short write')
          written += res.bytesWritten
        }
      })
      await fh.sync()
      await fh.close()
      fh = null
      const existing = await fs.promises.lstat(destPath).catch((e) => (e.code === 'ENOENT' ? null : Promise.reject(e)))
      if (existing && !existing.isFile()) throw mediaError('invalid_path', 'Destination is not a regular file')
      await fs.promises.rename(staging, destPath)
      committed = true
      return preStat
    } finally {
      if (fh) await fh.close().catch(() => {})
      if (!committed) await fs.promises.unlink(staging).catch(() => {})
    }
  }
}

class RemoteThumbnailCache {
  constructor(backend, { maxConcurrent = RemoteMediaLimits.maxConcurrentPreviews, maxItems = RemoteMediaLimits.lruMaxItems, maxBytes = RemoteMediaLimits.lruMaxBytes } = {}) {
    this.backend = backend
    this.reader = new RemoteFilePreviewReader(backend)
    this.maxConcurrent = maxConcurrent
    this.maxItems = maxItems
    this.maxBytes = maxBytes
    this.cache = new Map() // key -> { data, dims, stat, bytes }
    this.totalBytes = 0
    this.active = 0
    this.waiting = []
  }

  get size() {
    return this.cache.size
  }

  async _acquire() {
    if (this.active < this.maxConcurrent) {
      this.active++
      return
    }
    await new Promise((resolve) => this.waiting.push(resolve))
    this.active++
  }

  _release() {
    this.active--
    const next = this.waiting.shift()
    if (next) next()
  }

  _remove(key) {
    const existing = this.cache.get(key)
    if (!existing) return
    this.cache.delete(key)
    this.totalBytes -= existing.bytes
  }

  _put(key, entry) {
    if (entry.bytes > this.maxBytes) return
    this._remove(key)
    while (this.cache.size >= this.maxItems || this.totalBytes + entry.bytes > this.maxBytes) {
      const oldest = this.cache.keys().next().value
      if (oldest === undefined) break
      this._remove(oldest)
    }
    this.cache.set(key, entry)
    this.totalBytes += entry.bytes
  }

  clear() {
    this.cache.clear()
    this.totalBytes = 0
  }

  async loadImage(context, remotePath) {
    await this._acquire()
    try {
      const resolved = resolveRemotePath(context, remotePath)
      const rawStat = await this.backend.stat(context, resolved)
      const preStat = rawStat.isRegular !== undefined ? rawStat : parseRemoteStat(rawStat)
      if (!preStat.isRegular || preStat.size < 0) throw mediaError('not_regular', 'Not a regular file')
      if (preStat.size > RemoteMediaLimits.maxImageBytes) {
        throw mediaError('image_bomb_rejected', 'Image exceeds 8 MiB limit')
      }
      const key = JSON.stringify([
        context.serverID,
        context.serverInstanceID,
        resolved,
        preStat.size,
        preStat.mtime,
      ])
      const hit = this.cache.get(key)
      if (hit) {
        // Refresh LRU recency
        this.cache.delete(key)
        this.cache.set(key, hit)
        return { ...hit, cached: true }
      }
      const chunks = []
      await this.reader._stream(context, resolved, preStat, (buf) => chunks.push(buf))
      const data = Buffer.concat(chunks)
      if (data.length !== preStat.size) {
        throw mediaError('file_changed_during_read', 'Image size changed during read')
      }
      const dims = checkImageBomb(data)
      const entry = { data, dims, stat: preStat, bytes: data.length }
      this._put(key, entry)
      return { ...entry, cached: false }
    } finally {
      this._release()
    }
  }
}

class RemoteMediaRangeProxy {
  constructor(backend) {
    this.backend = backend
    this.registrations = new Map() // token -> { context, path, target, expectedStat }
    this.expiredTokens = new Set() // bounded set of invalidated/expired tokens -> 410 Gone
    this.activeSockets = new Map() // token -> Set<Socket>
    this.server = null
    this.port = null
    this.starting = null
  }

  _markExpired(token) {
    this.expiredTokens.add(token)
    if (this.expiredTokens.size > 4096) {
      const first = this.expiredTokens.values().next().value
      if (first !== undefined) this.expiredTokens.delete(first)
    }
  }

  async start() {
    if (this.port) return this.port
    if (this.starting) return this.starting
    this.starting = new Promise((resolve, reject) => {
      const server = http.createServer((req, res) => {
        this._handleRequest(req, res).catch(() => {
          if (!res.headersSent) {
            try {
              res.writeHead(502, {
                'Content-Length': '0',
                Connection: 'close',
                'Cache-Control': 'no-store',
                'X-Content-Type-Options': 'nosniff',
                'Content-Security-Policy': "default-src 'none'; sandbox",
                'Cross-Origin-Resource-Policy': 'same-origin',
              })
              res.end()
            } catch {}
          } else {
            try {
              res.destroy()
            } catch {}
          }
        })
      })
      server.keepAliveTimeout = 0
      server.headersTimeout = 10000
      server.requestTimeout = 60000
      server.once('error', (err) => {
        this.starting = null
        this.server = null
        this.port = null
        reject(err)
      })
      server.listen({ host: '127.0.0.1', port: 0, exclusive: true }, () => {
        const addr = server.address()
        if (!addr || typeof addr === 'string' || !addr.port) {
          server.close()
          this.starting = null
          reject(mediaError('listener_unavailable', 'Loopback media proxy failed to bind'))
          return
        }
        this.server = server
        this.port = addr.port
        this.starting = null
        resolve(this.port)
      })
    })
    return this.starting
  }

  async register(context, remotePath, filename) {
    const resolved = resolveRemotePath(context, remotePath)
    const rawName = filename || path.posix.basename(resolved)
    if (
      typeof rawName !== 'string' ||
      !rawName ||
      rawName === '.' ||
      rawName === '..' ||
      rawName.includes('/') ||
      rawName.includes('\\') ||
      /[\x00-\x1f\x7f-\x9f]/.test(rawName)
    ) {
      throw mediaError('invalid_path', 'Invalid media filename')
    }
    const encoded = encodeURIComponent(rawName).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase())
    const port = await this.start()
    const token = randomBytes(16).toString('hex')
    const target = `/media/${token}/${encoded}`
    if (this.registrations.size >= 2048) {
      const oldest = this.registrations.keys().next().value
      if (oldest !== undefined) this.unregister(oldest)
    }
    this.registrations.set(token, {
      context: { ...context },
      path: resolved,
      target,
      expectedStat: null,
    })
    return { token, url: `http://127.0.0.1:${port}${target}` }
  }

  unregister(token, { expired = false } = {}) {
    this.registrations.delete(token)
    if (expired) this._markExpired(token)
    const sockets = this.activeSockets.get(token)
    if (sockets) {
      this.activeSockets.delete(token)
      for (const s of sockets) {
        try {
          s.destroy()
        } catch {}
      }
    }
  }

  invalidateServer(serverID, currentInstanceID = null) {
    for (const [token, reg] of Array.from(this.registrations.entries())) {
      if (
        reg.context.serverID === serverID &&
        (!currentInstanceID || reg.context.serverInstanceID !== currentInstanceID)
      ) {
        this.unregister(token, { expired: true })
      }
    }
  }

  _sendEmpty(res, statusCode, extraHeaders = {}) {
    if (res.headersSent) return
    res.writeHead(statusCode, {
      'Content-Length': '0',
      Connection: 'close',
      'Cache-Control': 'no-store',
      'X-Content-Type-Options': 'nosniff',
      'Content-Security-Policy': "default-src 'none'; sandbox",
      'Cross-Origin-Resource-Policy': 'same-origin',
      ...extraHeaders,
    })
    res.end()
  }

  async _handleRequest(req, res) {
    const remote = req.socket?.remoteAddress
    if (remote && remote !== '127.0.0.1' && remote !== '::ffff:127.0.0.1' && remote !== '::1') {
      req.socket.destroy()
      return
    }
    const rawHost = req.headers.host
    let hostHeaderCount = 0
    if (Array.isArray(req.rawHeaders)) {
      for (let i = 0; i < req.rawHeaders.length; i += 2) {
        if (String(req.rawHeaders[i]).toLowerCase() === 'host') hostHeaderCount++
      }
    } else {
      hostHeaderCount = rawHost ? 1 : 0
    }
    if (
      !this.port ||
      hostHeaderCount !== 1 ||
      Array.isArray(rawHost) ||
      rawHost !== '127.0.0.1:' + this.port ||
      req.headers.origin !== undefined
    ) {
      return this._sendEmpty(res, 403)
    }
    const method = req.method || ''
    if (method !== 'GET' && method !== 'HEAD') {
      return this._sendEmpty(res, 405, { Allow: 'GET, HEAD' })
    }
    const rawUrl = req.url || ''
    const qIdx = rawUrl.indexOf('?')
    const pathname = qIdx >= 0 ? rawUrl.slice(0, qIdx) : rawUrl
    const parts = pathname.split('/').filter(Boolean)
    if (parts.length !== 3 || parts[0] !== 'media') {
      return this._sendEmpty(res, 404)
    }
    const token = parts[1]
    if (this.expiredTokens.has(token)) {
      return this._sendEmpty(res, 410)
    }
    const entry = this.registrations.get(token)
    if (!entry || entry.target !== pathname) {
      return this._sendEmpty(res, 404)
    }

    // Track active socket for this token
    let bucket = this.activeSockets.get(token)
    if (!bucket) {
      bucket = new Set()
      this.activeSockets.set(token, bucket)
    }
    bucket.add(req.socket)
    const cleanupSocket = () => {
      const set = this.activeSockets.get(token)
      if (set) {
        set.delete(req.socket)
        if (!set.size) this.activeSockets.delete(token)
      }
    }
    req.socket.once('close', cleanupSocket)

    let committed = false
    let aborted = false
    req.once('close', () => {
      if (!res.writableEnded) aborted = true
    })

    try {
      const rawStat = await this.backend.stat(entry.context, entry.path)
      const stat = rawStat.isRegular !== undefined ? rawStat : parseRemoteStat(rawStat)
      if (!stat.isRegular || stat.size < 0) throw mediaError('not_regular', 'Not a regular file')

      const current = this.registrations.get(token)
      if (!current) {
        if (this.expiredTokens.has(token)) return this._sendEmpty(res, 410)
        return this._sendEmpty(res, 404)
      }
      if (current.expectedStat && !matchesStat(current.expectedStat, stat)) {
        throw mediaError('file_changed_during_read', 'Pinned stat changed')
      }
      current.expectedStat = stat

      let safeMime = /^[a-zA-Z0-9.+_-]+\/[a-zA-Z0-9.+_-]+$/.test(stat.mime)
        ? stat.mime
        : 'application/octet-stream'
      const isActiveDoc =
        /^(?:text\/html|application\/xhtml\+xml|image\/svg\+xml)$/i.test(safeMime) ||
        /\.(?:html?|xhtml|svg)$/i.test(entry.path)
      if (isActiveDoc) safeMime = 'application/octet-stream'

      const rawRangeHeader = req.headers.range
      const headers = {
        'Accept-Ranges': 'bytes',
        'Content-Type': safeMime,
        'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff',
        'Content-Security-Policy': "default-src 'none'; sandbox",
        'Cross-Origin-Resource-Policy': 'same-origin',
        ...(isActiveDoc ? { 'Content-Disposition': 'attachment' } : {}),
        Connection: 'close',
      }

      let range = { start: 0, end: stat.size }
      let statusCode = 200
      if (rawRangeHeader !== undefined) {
        if (Array.isArray(rawRangeHeader)) {
          return this._sendEmpty(res, 416, {
            'Accept-Ranges': 'bytes',
            'Content-Range': `bytes */${stat.size}`,
          })
        }
        const parsed = parseByteRange(String(rawRangeHeader).trim(), stat.size)
        if (!parsed) {
          return this._sendEmpty(res, 416, {
            'Accept-Ranges': 'bytes',
            'Content-Range': `bytes */${stat.size}`,
          })
        }
        range = parsed
        statusCode = 206
        headers['Content-Range'] = `bytes ${range.start}-${range.end - 1}/${stat.size}`
      }

      const contentLength = range.end - range.start
      headers['Content-Length'] = String(contentLength)

      if (method === 'HEAD' || contentLength === 0) {
        res.writeHead(statusCode, headers)
        res.end()
        return
      }

      let offset = range.start
      while (offset < range.end) {
        if (aborted || !this.registrations.has(token)) {
          if (committed) res.destroy()
          return
        }
        const count = Math.min(RemoteMediaLimits.rangeChunkSize, range.end - offset)
        const rawChunk = await this.backend.readChunk(entry.context, entry.path, offset, count)
        const chunk = rawChunk.data ? rawChunk : parseRemoteChunk(rawChunk)
        validateChunk(stat, chunk, offset, count)
        if (aborted || !this.registrations.has(token)) {
          if (committed) res.destroy()
          return
        }
        if (!committed) {
          committed = true
          res.writeHead(statusCode, headers)
        }
        if (!res.write(chunk.data)) {
          await new Promise((resolve) => {
            const done = () => {
              res.off('drain', done)
              res.off('close', done)
              resolve()
            }
            res.once('drain', done)
            res.once('close', done)
          })
        }
        offset += count
      }
      if (!aborted) res.end()
    } catch (err) {
      const gone = isGoneError(err)
      if (gone) {
        this.registrations.delete(token)
        this._markExpired(token)
      }
      if (!committed) {
        this._sendEmpty(res, gone ? 410 : 502)
      } else {
        try {
          res.destroy()
        } catch {}
      }
    }
  }

  async close() {
    for (const token of Array.from(this.registrations.keys())) {
      this.unregister(token)
    }
    this.expiredTokens.clear()
    const srv = this.server
    this.server = null
    this.port = null
    this.starting = null
    if (srv) {
      await new Promise((resolve) => srv.close(() => resolve()))
    }
  }
}

// Adapter connecting RemoteMediaProxy to agents-remote.cjs runtime.
function createLiveRemoteFSBackend(remoteRuntime, store) {
  function resolveHost(context) {
    const hosts = store?.prefs?.()?.hosts || []
    const host = hosts.find(
      (h) => h.id === context.serverID || JSON.stringify([h.host, h.user, h.port, h.identityFile, h.cwd]) === context.serverID,
    )
    if (!host) throw mediaError('untrusted', 'Remote server no longer saved')
    const state = remoteRuntime.getHostState?.(host)
    if (
      state?.serverInstanceId &&
      context.serverInstanceID &&
      state.serverInstanceId !== context.serverInstanceID
    ) {
      throw mediaError('server_instance_changed', 'Remote server instance ID changed')
    }
    return host
  }
  return {
    async stat(context, remotePath) {
      const host = resolveHost(context)
      const row = await remoteRuntime.fsStat(host, remotePath, {
        expectedInstance: context.serverInstanceID,
      })
      resolveHost(context)
      return parseRemoteStat(row)
    },
    async readChunk(context, remotePath, offset, length) {
      const host = resolveHost(context)
      const row = await remoteRuntime.fsReadChunk(host, remotePath, offset, length, {
        expectedInstance: context.serverInstanceID,
      })
      resolveHost(context)
      return parseRemoteChunk(row)
    },
  }
}

module.exports = {
  RemoteMediaLimits,
  mediaError,
  resolveRemotePath,
  parseRemoteStat,
  parseRemoteChunk,
  matchesStat,
  validateChunk,
  parseByteRange,
  inspectImageDimensions,
  checkImageBomb,
  isGoneError,
  RemoteFilePreviewReader,
  RemoteThumbnailCache,
  RemoteMediaRangeProxy,
  createLiveRemoteFSBackend,
}
