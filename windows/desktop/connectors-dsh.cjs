'use strict'
// Port of DSHHistory’s public message projection (macOS/Jarvis/WorkDSH.swift).
const fs = require('node:fs/promises')
const path = require('node:path')
const { promisify } = require('node:util')
const { zstdDecompress } = require('node:zlib')
const decompress = promisify(zstdDecompress)
const limit = 64 * 1024 * 1024
const session = /^(?:session-)?[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i
async function entries(folder) {
  const stat = await fs.lstat(folder)
  if (!stat.isDirectory() || stat.isSymbolicLink()) throw Error('path')
  return (await fs.readdir(folder, { withFileTypes: true })).filter(
    (x) => x.isDirectory() && !x.isSymbolicLink() && !x.name.startsWith('.'),
  )
}
async function unpack(file, signal) {
  const bytes = await fs.readFile(file, { signal })
  if (bytes.length > limit) throw Error('size')
  if (!file.endsWith('.zstd')) return bytes
  const parts = []
  let written = 0,
    offset = 0
  // Node stops at the first frame. DSH appends a frame for each flush.
  while (offset < bytes.length) {
    if (signal.aborted) throw Error('cancelled')
    if (written >= limit) throw Error('size')
    const data = await decompress(bytes.subarray(offset), { info: true, maxOutputLength: limit - written })
    const n = data.engine.bytesWritten
    if (n <= 0 || n > bytes.length - offset) throw Error('format')
    written += data.buffer.length
    offset += n
    parts.push(data.buffer)
  }
  return Buffer.concat(parts)
}
async function read(folder, signal) {
  const records = []
  let size = 0
  const decoder = new TextDecoder('utf-8', { fatal: true })
  for (const project of await entries(folder)) {
    const parent = path.join(folder, project.name)
    for (const dir of await entries(parent)) {
      if (signal.aborted) throw Error('cancelled')
      if (!session.test(dir.name)) continue
      const target = path.join(parent, dir.name)
      let raw, stamp
      for (const name of ['session.v4.jsonl.zstd', 'session.v4.jsonl', 'session.jsonl']) {
        const file = path.join(target, name)
        const st = await fs.lstat(file).catch((error) => {
          if (error.code === 'ENOENT') return null
          throw error
        })
        if (!st) continue
        if (!st.isFile() || st.isSymbolicLink()) throw Error('linked_path')
        if (st.size > limit) throw Error('size')
        raw = await unpack(file, signal)
        stamp = Math.trunc(st.mtimeMs)
        break
      }
      if (!raw) continue
      let matched = false,
        n = 0
      for (const line of decoder.decode(raw).split('\n')) {
        if (!line.trim()) continue
        n++
        let event
        try {
          event = JSON.parse(line)
        } catch {
          throw Error('format')
        }
        if (event.type === 'session') {
          if (
            event.id !== dir.name ||
            !event.cwd ||
            !(path.win32.isAbsolute(event.cwd) || path.posix.isAbsolute(event.cwd))
          )
            throw Error('mismatch')
          matched = true
          continue
        }
        const mine = event.type === 'user/message'
        if (!mine && event.type !== 'assistant/message') continue
        const m = mine ? event.data : event.data?.message
        if (!m || (mine && m.source?.kind !== 'user') || !Array.isArray(m.content)) continue
        const body = m.content
          .filter((x) => x.type === 'text' && typeof x.text === 'string')
          .map((x) => x.text)
          .join('\n')
          .trim()
          .replace(
            /(?:bearer\s+|(?:password|api[_-]?key|token|secret)["']?\s*[:=]\s*["']?)[^\s"']+|(?:sk-|ghp_|github_pat_)[\w-]{12,}/gi,
            '[redacted]',
          )
        if (!body) continue
        size += Buffer.byteLength(body)
        if (size > 384 * 1024 * 1024) throw Error('size')
        let ts = event.time || stamp
        if (typeof ts === 'number' && ts < 1e11) ts *= 1000
        records.push({
          id: dir.name + '/' + n,
          title: 'DSH',
          updated: ts,
          mine,
          actor: mine ? 'user' : 'assistant',
          body,
          meta: { session: dir.name },
        })
      }
      if (!matched) throw Error('mismatch')
    }
  }
  return { identity: folder, records }
}
module.exports = { read }
