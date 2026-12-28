'use strict'
// Cross-device snapshots contain approved text, timestamps and direction.
// Never pass a database row or connector configuration directly to the writer.
const path = require('node:path')
const fs = require('node:fs')
const { randomUUID, createHash } = require('node:crypto')
const { createInterface } = require('node:readline')
const { hash, parse } = require('./connectors-import.cjs')
const format = 'jarvis.events.v1'
const limit = 384 * 1024 * 1024
const maxLine = 1024 * 1024
const check = (ok, code = 'format') => {
  if (!ok) throw Error(code)
}
function header(row) {
  check(
    row?.format === format &&
      /^[a-f0-9]{24}$/.test(row.exportId) &&
      typeof row.name === 'string' &&
      row.name.length > 0 &&
      row.name.length <= 60,
  )
  return row
}
function entry(raw) {
  check(raw && typeof raw === 'object' && !Array.isArray(raw))
  for (const key of ['id', 'title', 'body', 'at', 'updated']) check(typeof raw[key] === 'string')
  check(/^[a-f0-9]{64}$/.test(raw.id) && raw.title.length <= 500 && raw.body.length <= 128000)
  check(raw.mine === null || typeof raw.mine === 'boolean')
  check(
    typeof raw.isPrivate === 'boolean' &&
      Number.isFinite(Date.parse(raw.at)) &&
      Number.isFinite(Date.parse(raw.updated)),
  )
  return {
    id: raw.id,
    title: raw.title,
    body: raw.body,
    at: raw.at,
    updated: raw.updated,
    mine: raw.mine,
    isPrivate: raw.isPrivate,
  }
}
async function saveTarget(options, filename, extension) {
  let file
  if (options.sandbox) {
    const dir = path.join(options.root, 'Exports')
    await fs.promises.mkdir(dir, { recursive: true })
    check(!(await fs.promises.lstat(dir)).isSymbolicLink(), 'linked_path')
    file = path.join(dir, filename + '-' + randomUUID().slice(0, 8) + '.' + extension)
  } else if (options.chooseSave) {
    file = await options.chooseSave({
      defaultPath: filename + '.' + extension,
      filters: [{ name: 'Jarvis · ' + extension.toUpperCase(), extensions: [extension] }],
    })
    if (!file) return null
  } else {
    check(process.versions.electron, 'runtime')
    const { dialog, BrowserWindow } = require('electron')
    const settings = {
      defaultPath: filename + '.' + extension,
      filters: [{ name: 'Jarvis · ' + extension.toUpperCase(), extensions: [extension] }],
    }
    const parent = BrowserWindow.getFocusedWindow()
    const result = await (parent ? dialog.showSaveDialog(parent, settings) : dialog.showSaveDialog(settings))
    if (result.canceled || !result.filePath) return null
    file = result.filePath
  }
  check(
    path.isAbsolute(file) && path.extname(file).toLowerCase() === '.' + extension && !/^[/\\]{2}/.test(file),
    'path',
  )
  return file
}
async function save(options, filename, extension, produce) {
  const destination = await saveTarget(options, filename, extension)
  if (!destination) return null
  const tmp = path.join(path.dirname(destination), '.jarvis-export-' + randomUUID() + '.tmp')
  let handle
  try {
    handle = await fs.promises.open(tmp, 'wx', 0o600)
    const result = await produce(handle, destination)
    await handle.sync()
    await handle.close()
    handle = null
    result.check?.()
    const info = await fs.promises.lstat(destination).catch((e) => {
      if (e.code !== 'ENOENT') throw e
      return null
    })
    check(!info || (info.isFile() && !info.isSymbolicLink()), 'linked_path')
    result.check?.()
    await fs.promises.rename(tmp, destination)
    return { file: destination, count: result.count }
  } finally {
    await handle?.close().catch(() => {})
    await fs.promises.unlink(tmp).catch(() => {})
  }
}
async function template(options, english) {
  const data = {
    format: 'jarvis.connector.v1',
    id: 'weekly-report',
    name: english ? 'Weekly reports' : '每周报告',
    scope: english ? 'Local snapshots' : '本机快照',
    guide: english ? 'Select your JSON snapshot.' : '选择导出的 JSON 快照。',
    agent: english ? 'Search report summaries.' : '搜索已同步的报告摘要。',
    records: [
      {
        title: english ? 'Week 1' : '第 1 周',
        summary: english ? 'Replace this entry with a summary.' : '请替换为实际报告摘要。',
      },
    ],
  }
  return save(options, 'jarvis-connector', 'json', async (fd) => {
    await fd.writeFile(JSON.stringify(data, null, 2))
    return { count: 0 }
  })
}
async function exportRecords(
  options,
  { id, source, name, includePrivate, query, since },
  read,
  assertCurrent,
  originals = [],
) {
  check(typeof includePrivate === 'boolean')
  const envelope = { format, name: name.slice(0, 60), exportId: hash('transfer/' + id).slice(0, 24) }
  return save(options, 'Jarvis-' + source, 'jsonl', async (fd, destination) => {
    check(
      !originals.some((f) => path.resolve(f).toLowerCase() === path.resolve(destination).toLowerCase()),
      'same_file',
    )
    let count = 0,
      bytes = 0,
      offset = 0
    const digest = createHash('sha256')
    const line = (obj) => {
      const text = JSON.stringify(obj) + '\n'
      bytes += Buffer.byteLength(text)
      check(bytes <= limit, 'size')
      digest.update(text)
      return text
    }
    await fd.writeFile(line(envelope))
    for (;;) {
      assertCurrent()
      const { records, total } = read({ account: id, limit: 250, offset })
      let block = ''
      for (const r of records) {
        if (!includePrivate && r.isPrivate) continue
        if (since && Date.parse(r.at) < since) continue
        if (query && ![r.title, r.body].some((text) => text.toLowerCase().includes(query))) continue
        block += line(entry(r))
        count++
      }
      if (block) await fd.writeFile(block)
      offset += records.length
      if (offset >= total) break
      check(records.length > 0, 'partial')
    }
    await fd.writeFile(JSON.stringify({ count, digest: digest.digest('hex') }) + '\n')
    return { count, check: assertCurrent }
  })
}
async function inspectFile(file) {
  const st = await fs.promises.lstat(file)
  check(st.isFile() && !st.isSymbolicLink() && st.size > 0 && st.size <= limit, 'path')
  return st
}
async function inspect(file) {
  await inspectFile(file)
  const input = await fs.promises.open(file, 'r')
  try {
    const { buffer, bytesRead } = await input.read(Buffer.alloc(4096), 0, 4096, 0)
    const i = buffer.subarray(0, bytesRead).indexOf(10)
    check(i > 0)
    const h = header(JSON.parse(buffer.subarray(0, i).toString('utf8')))
    const def = parse({
      format: 'jarvis.connector.v1',
      id: 'transfer-' + h.exportId,
      name: '↓ ' + h.name.slice(0, 57),
      scope: 'Jarvis JSONL',
      guide: 'Jarvis JSONL',
      agent: 'Jarvis JSONL',
    })
    def.transfer = true
    def.fields[0].example = file
    def.fields[0].zh = 'Jarvis 导出文件'
    def.fields[0].en = 'Jarvis export'
    return def
  } finally {
    await input.close()
  }
}
async function snapshot(file, provider, signal) {
  await inspectFile(file)
  const stream = fs.createReadStream(file, { encoding: 'utf8', signal })
  const lines = createInterface({ input: stream, crlfDelay: Infinity })
  const digest = createHash('sha256')
  let first = true,
    complete = false
  const records = [],
    ids = new Set()
  try {
    for await (const text of lines) {
      check(!complete && Buffer.byteLength(text) <= maxLine)
      const value = JSON.parse(text)
      if (first) {
        const h = header(value)
        check(provider.id === 'local-transfer-' + h.exportId, 'mismatch')
        first = false
      } else if (value.digest) {
        check(value.count === records.length && digest.digest('hex') === value.digest, 'partial')
        complete = true
        continue
      } else {
        const item = entry(value)
        check(!ids.has(item.id), 'duplicate')
        ids.add(item.id)
        records.push(item)
      }
      digest.update(text + '\n')
    }
    check(complete, 'partial')
    return { identity: provider.id, records }
  } finally {
    stream.destroy()
    lines.close()
  }
}
module.exports = { template, exportRecords, inspect, snapshot, save }
