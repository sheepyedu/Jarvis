'use strict'
const fs = require('node:fs/promises')
const path = require('node:path')
const crypto = require('node:crypto')
const hash = (bytes) => crypto.hash('sha256', bytes, 'hex')
const check = (ok, code = 'format') => {
  if (!ok) throw Error(code)
}
const hub = 'https://syhy.work/jarvis-connectors/'
const digests = {
  'google-workspace': 'fd510099d1cdd56d28c5c086a8e34ac12e128d34fbc087c5621486d76ff84697',
  'ms-teams': '2d36db8066962f967710dd7eb71605db1e575e826a5a3c53b2f51badc87b89bf',
  linear: '2062fad000d61f1a9e27b061540528a0605c3b22439cd7ce897e02472c14ef31',
  slack: 'c465d3d4d768b4c9f6a283ef545baaf6f18f298fddbb2e80da2ec778adbe55e1',
  'wechat-export': '9fc70be121e11d9b5f6c38a03c2f78be8cc8a7e76f89b333cbda7eef9658a44f',
}
const publicKey = crypto.createPublicKey({
  type: 'spki',
  format: 'der',
  key: Buffer.concat([
    Buffer.from('302a300506032b6570032100', 'hex'),
    Buffer.from('WzU7wokVNz2RsYKSJYs7ACkIaXnPrBPaYwgSACTdA10=', 'base64'),
  ]),
})
async function read(file, max = 2097152) {
  const st = await fs.lstat(file)
  check(st.isFile() && !st.isSymbolicLink(), 'linked_path')
  check(st.size <= max, 'size')
  const raw = await fs.readFile(file)
  check(raw.length && raw.length <= max, 'size')
  return { text: new TextDecoder('utf-8', { fatal: true }).decode(raw), when: st.mtime.toISOString() }
}
function validate({ name, scope, guide, agent }) {
  for (const value of [name, scope, guide, agent]) {
    check(
      typeof value === 'string' &&
        value.trim() &&
        !value.includes('\0') &&
        Buffer.byteLength(value) <= 131072,
    )
    check(
      !/-----BEGIN .*PRIVATE KEY|\b(?:gh[pousr]_|sk-|ntn_|ya29\.)[a-z0-9_-]{12,}|(?:password|token|api[_-]?key)\s*[:=]\s*["']?[A-Za-z0-9_-]{10,}/i.test(
        value,
      ),
      'sensitive',
    )
  }
  check(name.length <= 60 && scope.length <= 90 && !/[\x00-\x1f]/.test(name + scope))
}
function parse(data) {
  check(data?.format === 'jarvis.connector.v1' && /^[a-z][a-z0-9-]{1,39}$/.test(data.id))
  check(
    Object.keys(data).every((k) =>
      ['format', 'id', 'name', 'scope', 'guide', 'agent', 'records'].includes(k),
    ),
  )
  validate(data)
  return {
    id: 'local-' + data.id,
    name: data.name,
    nameEn: data.name,
    description: data.scope,
    descriptionEn: data.scope,
    thirdParty: true,
    local: true,
    custom: true,
    guide: data.guide,
    agent: data.agent,
    fields: [{ type: 'file', key: 'path', zh: 'JSON 快照', en: 'JSON snapshot' }],
  }
}
async function inspect(file) {
  if (/\.md|\.markdown$/i.test(file) && /\.m(?:d|arkdown)$/i.test(file)) {
    const { text } = await read(file, 131072)
    const name = text.match(/^# (.+)$/m)?.[1]?.trim() || path.parse(file).name
    return parse({
      format: 'jarvis.connector.v1',
      name,
      id: 'doc-' + hash(name.toLowerCase()).slice(0, 20),
      scope: 'Markdown',
      guide: text,
      agent: text,
    })
  }
  check(/\.json$/i.test(file))
  const data = JSON.parse((await read(file)).text),
    provider = parse(data)
  if (data.records != null) {
    validateRows(data.records)
    provider.fields[0].example = file
  }
  return provider
}
function validateRows(rows) {
  check(Array.isArray(rows) && rows.length <= 500, 'size')
  for (const row of rows)
    check(
      typeof row?.title === 'string' &&
        row.title.trim() &&
        row.title.length <= 200 &&
        typeof row.summary === 'string' &&
        row.summary.length <= 4000,
    )
}
async function snapshot(file, provider) {
  const { text, when } = await read(file)
  const data = JSON.parse(text)
  if (Object.keys(data).length !== 1) {
    const def = parse(data)
    check(def.id === provider.id && def.name === provider.name, 'mismatch')
  }
  validateRows(data.records)
  return {
    identity: provider.id,
    records: data.records.map((r, i) => ({ id: String(i), updated: when, title: r.title, body: r.summary })),
  }
}
async function transfer(resource, body) {
  const response = await fetch(new URL(resource, hub), {
    redirect: 'error',
    signal: AbortSignal.timeout(20000),
    ...(body
      ? { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }
      : {}),
  })
  check(response.ok, 'network')
  const parts = []
  let size = 0
  for await (const buf of response.body) {
    size += buf.length
    check(size <= 1048576, 'size')
    parts.push(buf)
  }
  return Buffer.concat(parts)
}
async function index() {
  const data = JSON.parse(await transfer('index.json'))
  const entries = Array.isArray(data) ? data : data.packages
  check(Array.isArray(entries))
  return entries.filter(
    (x) =>
      x &&
      typeof x.id === 'string' &&
      (Object.hasOwn(digests, x.id) || /^community-[0-9a-f]{24}$/.test(x.id)) &&
      /^[a-f0-9]{64}$/.test(x.sha256) &&
      typeof x.name === 'string' &&
      x.name.length <= 60 &&
      typeof x.scope === 'string' &&
      x.scope.length <= 90,
  )
}
async function download(id) {
  const entry = (await index()).find((x) => x.id === id)
  check(entry)
  const bytes = await transfer('packages/' + id + '.json')
  check(hash(bytes) === entry.sha256, 'mismatch')
  const doc = JSON.parse(bytes)
  check(doc.id === 'hub-' + id && !doc.records, 'mismatch')
  const metadata = parse(doc)
  if (Object.hasOwn(digests, id)) {
    check(
      bytes.length <= 262144 &&
        (hash(bytes) === digests[id] ||
          crypto.verify(null, bytes, publicKey, Buffer.from(entry.signature || '', 'base64'))),
      'mismatch',
    )
    return { id, agent: doc.agent, guide: doc.guide, builtin: true }
  }
  return metadata
}
async function share({ name, scope, guide, consent }) {
  check(consent === true, 'consent')
  validate({ name, scope, guide, agent: guide })
  const { ticket } = JSON.parse(await transfer('share', { name, scope, guide }))
  check(typeof ticket === 'string' && ticket.length < 200, 'network')
  return ticket
}
module.exports = { inspect, parse, snapshot, index, download, share, hub, hash }
