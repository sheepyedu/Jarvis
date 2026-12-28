'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { setTimeout: delay } = require('node:timers/promises')
const { createConnectors, configFor } = require('../desktop/connectors.cjs')
const { catalog, observations } = require('../desktop/connectors-catalog.cjs')
const { audioBridge } = require('../desktop/connectors-process.cjs')
const kits = require('../desktop/connectors-import.cjs')
const service = process.env.JARVIS_SERVICE || path.resolve(__dirname, '../service')
const python = process.env.JARVIS_PYTHON || path.resolve(__dirname, '../../connectors/.venv/bin/python')
const providers = catalog('/examples')
const provider = (id) => providers.find((d) => d.id === id)
const event = (i = 1, o = {}) => ({
  id: 'record-' + i,
  title: 'Review',
  body: 'Introduction ' + i,
  updated: 1700000000000 + i,
  mine: i % 2 === 0,
  ...o,
})
function fixture(t, overrides = {}) {
  const parent = process.env.JARVIS_TEST_ROOT || (process.platform === 'win32' ? __dirname : os.tmpdir())
  fs.mkdirSync(parent, { recursive: true })
  const root = fs.realpathSync(fs.mkdtempSync(path.join(parent, 'jarvis-connector-')))
  const vault = new Map()
  const options = {
    root,
    service,
    python,
    sandbox: true,
    filterTimeout: 3000,
    getSecret: (k) => vault.get(k) || null,
    setSecret: (k, v) => (v == null ? vault.delete(k) : vault.set(k, v)),
    ...overrides,
  }
  let instance = createConnectors(options)
  function restart() {
    instance.dispose()
    instance = createConnectors(options)
  }
  const api = (method, p = {}) => instance.handle(method, p)
  t.after(() => {
    instance.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  })
  return {
    root,
    api,
    vault,
    restart,
    observe: (key) => instance.observe(key),
    dispose: () => instance.dispose(),
    options,
  }
}
test('catalog complete, unique and bilingual', () => {
  assert.equal(providers.length, 31)
  assert.equal(new Set(providers.map((p) => p.id)).size, providers.length)
  assert.ok(!provider('apple-watch'))
  assert.deepEqual(
    providers
      .filter((p) => p.multi)
      .map((p) => p.id)
      .sort(),
    ['codex-remote', 'feishu', 'github', 'gmail', 'notion'],
  )
  assert.deepEqual(
    providers
      .filter((p) => p.thirdParty)
      .map((p) => p.id)
      .sort(),
    ['google-workspace', 'linear', 'ms-teams', 'slack', 'wechat-export'],
  )
  for (const d of providers) {
    assert.ok(d.name && d.nameEn && d.description && d.descriptionEn)
    for (const field of d.fields) assert.ok(field.en && field.zh)
  }
})
for (const d of providers.slice(1)) {
  test(d.id + ' · isolated lifecycle, paging, pause, reload and disconnect', async (t) => {
    const { api, restart } = fixture(t)
    const { id, count } = await api('connect', { source: d.id, label: '演示 𝄞' })
    assert.equal(count, 3)
    await api('sync', { id })
    const { records, total } = await api('records', { source: d.id, offset: 1, limit: 1 })
    assert.equal(total, 3)
    assert.equal(records[0].mine, false)
    assert.equal(records[0].isPrivate, true)
    assert.equal(records[0].source, d.id)
    assert.equal(records[0].account, id)
    assert.equal((await api('records', { query: '客户', sources: [d.id] })).total, 1)
    if (!d.multi) await assert.rejects(api('connect', { source: d.id }), /duplicate/)
    await api('update', { id, enabled: false, interval: 0 })
    assert.equal((await api('records')).total, 0)
    await assert.rejects(api('sync', { id }), /paused/)
    restart()
    const [a] = (await api('list')).accounts.filter((a) => a.id === id)
    assert.equal(a.interval, 0)
    assert.equal(a.label, '演示 𝄞')
    assert.equal(a.enabled, false)
    await api('update', { id, enabled: true })
    assert.equal((await api('records', { account: id })).records[1].id, records[0].id)
    await api('disconnect', { id })
    restart()
    assert.equal((await api('list')).accounts.length, 1)
    assert.equal((await api('records')).total, 0)
  })
}
for (const d of providers.filter((d) => d.multi)) {
  test(d.id + ' · independent credentials and IDs despite first account outage', async (t) => {
    let offline = false
    const { api } = fixture(t, {
      testAdapter: async ({ id }) => {
        if (offline && id === first.id) throw Error('network')
        return { identity: id, records: [event()] }
      },
    })
    const first = await api('connect', { source: d.id }),
      second = await api('connect', { source: d.id })
    offline = true
    await assert.rejects(api('sync', first), /network/)
    const third = await api('connect', { source: d.id })
    assert.equal((await api('records')).total, 3)
    assert.equal(new Set((await api('records')).records.map((x) => x.id)).size, 3)
    await api('disconnect', first)
    assert.equal((await api('sync', second)).count, 1)
    assert.equal((await api('sync', third)).count, 1)
  })
}
test('Jarvis activity idempotency, explicit time range, no accidental unbind', async (t) => {
  const { api } = fixture(t)
  await api('activity', event())
  await api('activity', event(1, { title: 'Changed' }))
  await api('activity', event(2))
  const exact = await api('records', { since: 1700000000001, until: 1700000000002 })
  assert.equal(exact.total, 1)
  assert.equal(exact.records[0].title, 'Changed')
  assert.equal((await api('records', { since: exact.records[0].updated })).total, 2)
  for (const m of ['disconnect', 'update', 'sync']) await assert.rejects(api(m, { id: 'jarvis' }))
})
for (const point of Object.keys(observations)) {
  test(point + ' · opt-in counter, stop and restart isolation', async (t) => {
    const { api, observe, restart } = fixture(t)
    const counter = async () => (await api('list')).hook.points.find((p) => p.id === point)
    observe(point)
    assert.equal((await counter()).count, 0)
    await api('observe', { point, enabled: true })
    observe(point)
    observe(point)
    assert.equal((await counter()).count, 2)
    assert.equal((await api('list')).hook.online, false)
    await api('stopHooks')
    assert.equal((await counter()).enabled, false)
    await api('observe', { point, enabled: true })
    restart()
    assert.equal((await counter()).enabled, false)
  })
}
test('secrets held out of records, settings and store during refresh', async (t) => {
  let generation = 0
  const { api, vault, root } = fixture(t, {
    testAdapter: async ({ secrets }) => {
      assert.equal(secrets.token, 'FAKE-CREDENTIAL-' + generation++)
      return { identity: 'user', records: [event()], renewed: 'FAKE-CREDENTIAL-' + generation }
    },
  })
  const account = await api('connect', { source: 'notion', config: { token: 'FAKE-CREDENTIAL-0' } })
  await api('sync', account)
  assert.equal(vault.size, 1)
  assert.ok(!JSON.stringify(await api('list')).includes('FAKE-CREDENTIAL'))
  assert.ok(!JSON.stringify(await api('records')).includes('FAKE-CREDENTIAL'))
  for (const f of fs.readdirSync(root))
    assert.ok(!fs.readFileSync(path.join(root, f)).includes('FAKE-CREDENTIAL'))
  await api('disconnect', account)
  assert.equal(vault.size, 0)
})
test('old credential never sent to another IMAP host', () => {
  const previous = { host: 'a.example.org', user: 'me@example.org', port: 993, folder: 'INBOX' }
  assert.throws(
    () => configFor(provider('imap'), { host: 'b.example.org' }, previous, { password: 'secret' }),
    /required/,
  )
  assert.throws(
    () => configFor(provider('imap'), { user: 'someone' }, previous, { password: 'secret' }),
    /required/,
  )
})
test('OAuth scope changes require sign-in and never inherit bearer credentials', () => {
  const previous = { auth: 'oauth', scope: 'drive', clientFile: path.join(__dirname, 'empty.json') }
  const a = configFor(provider('google-workspace'), { scope: 'gmail' }, previous, { token: 'credential' })
  assert.equal(a.secrets.token, undefined)
  assert.equal(
    configFor(provider('google-workspace'), {}, previous, { token: 'credential' }).secrets.token,
    'credential',
  )
})
test('failed resync preserves committed snapshot and recovers', async (t) => {
  let mode = 'normal'
  const { api } = fixture(t, {
    testAdapter: async () => {
      if (mode === 'network') throw Error('network')
      if (mode === 'format')
        return { identity: 'alice', records: [...Array.from({ length: 500 }, (_, i) => event(i)), {}] }
      return { identity: mode === 'switch' ? 'bob' : 'alice', records: [event()] }
    },
  })
  const a = await api('connect', { source: 'notion' })
  await assert.rejects(api('connect', { source: 'notion' }), /duplicate/)
  for (mode of ['switch', 'format', 'network']) {
    await assert.rejects(api('sync', a))
    assert.equal((await api('records')).total, 1)
    assert.ok((await api('list')).accounts[1].error)
  }
  mode = 'normal'
  await api('sync', a)
  assert.equal((await api('list')).accounts[1].error, null)
})
test('cancellation leaves no attached account', async (t) => {
  const { api } = fixture(t, {
    testAdapter: ({ signal }) =>
      new Promise((_, reject) => signal.addEventListener('abort', () => reject(Error('cancelled')))),
  })
  const task = assert.rejects(api('connect', { source: 'codex' }), /cancelled/)
  await delay(1)
  const [job] = (await api('list')).jobs
  await assert.rejects(api('hook', { enabled: true }), /busy/)
  await api('cancel', { id: job.id })
  await task
  assert.equal((await api('list')).accounts.length, 1)
})
test('10k records: stable multi-page read, no overlap, exact boundary queries', async (t) => {
  const { api } = fixture(t, {
    testAdapter: async () => ({
      identity: 'load',
      records: Array.from({ length: 10000 }, (_, i) => event(i)),
    }),
  })
  await api('connect', { source: 'codex' })
  const ids = new Set()
  for (let offset = 0; offset < 10000; offset += 2000) {
    const rows = await api('records', { offset, limit: 2000 })
    assert.equal(rows.total, 10000)
    assert.equal(rows.records.length, 2000)
    for (const r of rows.records) ids.add(r.id)
  }
  assert.equal(ids.size, 10000)
  assert.equal((await api('records', { since: 1700000000000, until: 1700000005000 })).total, 5000)
  assert.equal((await api('records', { query: '%' })).total, 0)
  assert.equal((await api('records', { sources: [] })).total, 0)
})
for (const [name, method, input] of [
  ['SQL text bound as number', 'records', { limit: '100;delete' }],
  ['excessive page', 'records', { limit: 2001 }],
  ['negative offset', 'records', { offset: -1 }],
  ['invalid date', 'records', { since: 'bad date' }],
  ['unknown source', 'connect', { source: 'other' }],
  ['unknown point', 'observe', { point: '__proto__' }],
  ['unauthorized publication', 'share', { name: 'x', consent: true }],
  ['sandbox website', 'website', {}],
  ['secret disabled', 'token', {}],
  ['reserved port', 'hook', { port: 80, enabled: true }],
  ['invalid policy', 'hook', { policy: 'bad\r\nx', enabled: true }],
])
  test(name + ' rejected', async (t) => {
    const { api } = fixture(t)
    await assert.rejects(api(method, input))
    assert.equal((await api('list')).accounts.length, 1)
  })
async function startFilter(api, sources = null) {
  const status = await api('hook', { enabled: true, policy: 'test-v1', sources })
  const token = await api('token')
  return {
    url: 'http://127.0.0.1:' + status.port + '/v1/filter/batches/',
    headers: { Authorization: 'Bearer ' + token },
  }
}
async function lease(config) {
  for (let i = 0; i < 80; i++) {
    const res = await fetch(config.url + 'next', { headers: config.headers })
    if (res.status === 204) {
      await delay(5)
      continue
    }
    assert.equal(res.status, 200)
    const rows = (await res.text())
      .split('\n')
      .filter(Boolean)
      .map((x) => x + '\n')
    assert.equal(+res.headers.get('x-count'), rows.length)
    const url = config.url + res.headers.get('x-batch') + '/result'
    const base = {
      ...config.headers,
      'X-Lease': res.headers.get('x-lease'),
      'X-Policy': res.headers.get('x-policy'),
      'Content-Type': 'application/x-ndjson',
    }
    const send = async (mask, text, extra = {}) => {
      const reply = await fetch(url, {
        method: 'POST',
        headers: { ...base, 'X-Keep': mask, ...extra },
        body: text,
      })
      await reply.text()
      return reply.status
    }
    return { rows, send }
  }
  assert.fail('batch not available')
}
test('loopback API: unauthorized, browser, stale lease, mutation, replay and exact subset', async (t) => {
  const { api } = fixture(t)
  const c = await startFilter(api)
  assert.equal((await fetch(c.url + 'next')).status, 401)
  assert.equal(
    (await fetch(c.url + 'next', { headers: { ...c.headers, Origin: 'https://example.org' } })).status,
    403,
  )
  assert.equal((await fetch(c.url + 'next', { headers: c.headers })).status, 204)
  const finish = api('connect', { source: 'codex' })
  const batch = await lease(c)
  assert.equal(batch.rows.length, 3)
  assert.equal((await api('records')).total, 0)
  assert.equal(await batch.send('100', batch.rows[1]), 422)
  assert.equal(await batch.send('11', ''), 400)
  assert.equal(await batch.send('100', batch.rows[0], { 'X-Lease': 'expired' }), 409)
  assert.equal(await batch.send('100', batch.rows[0]), 200)
  assert.equal(await batch.send('100', batch.rows[0]), 200)
  assert.equal(await batch.send('010', batch.rows[1]), 409)
  assert.equal((await finish).count, 1)
  assert.equal((await api('records')).total, 1)
  const next = await api('token', { rotate: true })
  assert.notEqual(next, c.headers.Authorization.slice(7))
  assert.equal((await fetch(c.url + 'next', { headers: c.headers })).status, 401)
})
test('selective Hook hides unfiltered history; offline fails closed', async (t) => {
  const { api } = fixture(t, { filterTimeout: 100 })
  const a = await api('connect', { source: 'codex' })
  await api('connect', { source: 'usage' })
  await startFilter(api, ['codex'])
  assert.equal((await api('records', { source: 'codex' })).total, 0)
  assert.equal((await api('records', { source: 'usage' })).total, 3)
  await assert.rejects(api('sync', a), /filter_timeout/)
  assert.equal((await api('records', { source: 'codex' })).total, 0)
  await api('hook', { enabled: false })
  await api('sync', a)
  assert.equal((await api('records', { source: 'codex' })).total, 3)
})
test('model has no editing tools without consent and must quote accepted, examined transcript text', async () => {
  const signal = new AbortController().signal
  assert.deepEqual(audioBridge(null, signal).tools, [])
  const b = audioBridge(
    {
      dynamicTools: ['memory_create', 'memory_update', 'memory_lookup', 'memory_merge'].map((name) => ({
        name,
        inputSchema: { properties: {}, required: [] },
      })),
      onTool: async () => ({ items: [{ id: 'abc' }] }),
    },
    signal,
  )
  assert.equal(b.tools.length, 3)
  assert.ok((await b.invoke('memory_merge', {})).error)
  assert.ok((await b.invoke('memory_update', { id: 'abc', quote: 'speaker' })).error)
  await b.invoke('memory_lookup', { id: 'abc' })
  assert.ok((await b.invoke('memory_update', { id: 'abc', quote: 'speaker' })).staged)
  assert.equal(b.take('no evidence').length, 0)
  assert.ok((await b.invoke('memory_create', { quote: '你好' })).staged)
  assert.equal(b.take('说话人 1: 你好')[0].fields.isPrivate, true)
})
const definition = {
  format: 'jarvis.connector.v1',
  id: 'my-kit',
  name: '报告',
  scope: '会议',
  guide: '使用指南',
  agent: 'Agent docs',
}
test('custom package and matching snapshot import with no automatic activation', async (t) => {
  let file
  const { api, root } = fixture(t, { pick: async () => file })
  file = path.join(root, 'my-kit.json')
  fs.writeFileSync(file, JSON.stringify({ ...definition, records: [{ title: '测试', summary: 'summary' }] }))
  const d = await api('import')
  assert.ok(d.custom && d.thirdParty)
  assert.equal((await api('records')).total, 0)
  const account = await api('connect', { source: d.id })
  assert.equal(account.count, 1)
  await assert.rejects(api('remove', { source: d.id }), /busy/)
  fs.writeFileSync(file, JSON.stringify({ ...definition, id: 'another', records: [] }))
  await assert.rejects(api('sync', account), /mismatch/)
  assert.equal((await api('records')).total, 1)
  await api('disconnect', account)
  await api('remove', { source: d.id })
  assert.ok(!(await api('list')).providers.some((x) => x.id === d.id))
})
for (const [title, entry] of [
  ['invalid ID', { id: '../dir' }],
  ['foreign schema', { format: 'other' }],
  ['script', { command: 'run' }],
  ['unsafe title', { name: 'name\nline' }],
  ['credential', { guide: 'token = ABCDEFGHIJKLMNOPQ' }],
  ['empty name', { name: '' }],
  ['oversize guide', { guide: '甲'.repeat(45000) }],
]) {
  test('reject import · ' + title, () => assert.throws(() => kits.parse({ ...definition, ...entry })))
}
test(
  'Python adapter real NDJSON, Chinese and emoji over stdin, zero cache in source',
  { skip: !fs.existsSync(python) },
  async (t) => {
    const { api, root } = fixture(t)
    const dir = path.join(root, '样本 📁')
    fs.mkdirSync(dir)
    const file = path.join(dir, 'rollout-abc.jsonl')
    fs.writeFileSync(
      file,
      JSON.stringify({
        type: 'event_msg',
        timestamp: '2026-07-02',
        payload: { type: 'user_message', message: '你好 👨🏽‍💻' },
      }),
    )
    const a = await api('connect', { source: 'codex', config: { path: dir } })
    assert.equal(a.count, 1)
    assert.equal((await api('records')).records[0].body, '你好 👨🏽‍💻')
    assert.deepEqual(fs.readdirSync(dir), ['rollout-abc.jsonl'])
  },
)
for (const compressed of [true, false]) {
  test(
    'DSH · ' +
      (compressed ? 'concatenated Zstd frames' : 'plain session') +
      ' yields only user and assistant messages',
    async (t) => {
      const { api, root } = fixture(t)
      const sid = 'session-a1111111-2222-3333-4444-555555555555'
      const base = path.join(root, 'sessions')
      const folder = path.join(base, 'project', sid)
      fs.mkdirSync(folder, { recursive: true })
      const text = (content) => [
        { type: 'text', text: content },
        { type: 'thinking', text: 'omitted' },
      ]
      const events = [
        { type: 'session', id: sid, cwd: 'C:\\project' },
        { type: 'user/message', data: { source: { kind: 'user' }, content: text('问题') } },
        { type: 'user/message', data: { source: { kind: 'system' }, content: text('omitted') } },
        { type: 'assistant/message', data: { message: { content: text('answer') } } },
        { type: 'request/context', data: { content: text('omitted') } },
      ].map((row) => JSON.stringify(row) + '\n')
      const file = path.join(folder, 'session.v4.jsonl' + (compressed ? '.zstd' : ''))
      fs.writeFileSync(
        file,
        compressed
          ? Buffer.concat(events.map((line) => require('node:zlib').zstdCompressSync(line)))
          : events.join(''),
      )
      await api('connect', { source: 'dsh', config: { path: base } })
      const rows = (await api('records', { source: 'dsh' })).records
      assert.equal(rows.length, 2)
      assert.deepEqual(rows.map((r) => r.body).sort(), ['answer', '问题'])
      assert.equal(rows.find((x) => x.mine).body, '问题')
    },
  )
}
test('Dreaming visibility signature changes only when access or policy changes', async (t) => {
  const { options } = fixture(t)
  const c = createConnectors({ ...options, root: path.join(options.root, 'profile2') })
  try {
    const signature = () => c.visibility(['notion'])
    const none = signature()
    const a = await c.handle('connect', { source: 'notion' })
    const enabled = signature()
    assert.notEqual(none, enabled)
    await c.handle('sync', a)
    await c.handle('connect', { source: 'github' })
    assert.equal(signature(), enabled)
    await c.handle('update', { id: a.id, enabled: false })
    assert.notEqual(signature(), enabled)
    await c.handle('update', { id: a.id, enabled: true })
    assert.equal(signature(), enabled)
    await c.handle('hook', { enabled: true, sources: ['notion'] })
    assert.notEqual(signature(), enabled)
    assert.equal((await c.handle('list')).accounts.find((x) => x.id === a.id).count, 0)
    await c.handle('disconnect', a)
    assert.equal(signature(), none)
  } finally {
    c.dispose()
  }
})
test('audio consent is only effective after opt-in; revocation is persisted immediately', async (t) => {
  const { api, restart } = fixture(t)
  const a = await api('connect', { source: 'just-press-record' })
  const read = async () => (await api('list')).accounts.find((x) => x.id === a.id).config
  assert.equal((await read()).allowAudio, false)
  assert.equal((await read()).memory, false)
  await api('sync', { id: a.id, config: { allowAudio: true, memory: true } })
  assert.equal((await read()).memory, true)
  await api('update', { id: a.id, revoke: 'memory' })
  restart()
  assert.equal((await read()).memory, false)
  assert.equal((await read()).allowAudio, true)
  await api('update', { id: a.id, revoke: 'audio' })
  await api('sync', { id: a.id })
  assert.equal((await read()).allowAudio, false)
})
test('changed Gmail auth method drops old IMAP app password', () => {
  const clientFile = path.join(__dirname, 'credentials.json')
  const value = configFor(
    provider('gmail'),
    { auth: 'oauth', clientFile },
    { auth: 'imap', user: 'local@example.org' },
    { password: 'no-login-secret' },
  )
  assert.deepEqual(value.config, { auth: 'oauth', clientFile })
  assert.deepEqual(value.secrets, {})
})
test('scope and account settings do not leak across disconnect and reconnect', async (t) => {
  const { api } = fixture(t)
  const a = await api('connect', { source: 'notion', config: { token: 'temporary' } })
  await api('disconnect', a)
  const b = await api('connect', { source: 'notion', label: 'Beta' })
  assert.notEqual(a.id, b.id)
  assert.equal((await api('records', { account: a.id })).total, 0)
  assert.equal((await api('records', { account: b.id })).total, 3)
})
test('equal-time pages ascend, descend and tolerate random access without duplicates', async (t) => {
  const { api } = fixture(t, {
    testAdapter: async () => ({
      identity: 'paged',
      records: Array.from({ length: 600 }, (_, i) => event(i, { updated: 1700000000000 })),
    }),
  })
  await api('connect', { source: 'codex' })
  for (const desc of [false, true]) {
    const page = (offset) => api('records', { source: 'codex', limit: 100, offset, desc })
    const expected = (await api('records', { source: 'codex', limit: 1000, desc })).records.map((x) => x.id)
    for (const n of [0, 100, 200, 500, 0, 100, 100])
      assert.deepEqual(
        (await page(n)).records.map((x) => x.id),
        expected.slice(n, n + 100),
      )
  }
})
test('on startup only abandoned private scratch jobs are removed', async (t) => {
  const { root, restart } = fixture(t)
  const tmp = path.join(root, 'connector-tmp')
  for (const name of ['job-123456', 'other-user-directory'])
    fs.mkdirSync(path.join(tmp, name), { recursive: true })
  fs.writeFileSync(path.join(tmp, 'job-123456', 'partial.wav'), 'dummy')
  restart()
  for (let i = 0; i < 60 && fs.existsSync(path.join(tmp, 'job-123456')); i++) await delay(5)
  assert.ok(!fs.existsSync(path.join(tmp, 'job-123456')))
  assert.ok(fs.existsSync(path.join(tmp, 'other-user-directory')))
})
test('approved cloud snapshot reuses only provider-confirmed keys', async (t) => {
  let revision = 0
  const { api } = fixture(t, {
    testAdapter: async () =>
      revision++ === 0
        ? {
            identity: 'account',
            records: [
              event(1, { meta: { cacheKey: 'persist' } }),
              event(2, { meta: { cacheKey: 'withdrawn' } }),
            ],
          }
        : { identity: 'account', records: [event(3)], reuse: ['persist'] },
  })
  const a = await api('connect', { source: 'notion' })
  await api('sync', a)
  const rows = await api('records', { source: 'notion' })
  assert.deepEqual(
    rows.records.map((x) => x.body),
    ['Introduction 1', 'Introduction 3'],
  )
})
test('filter activation prevents previously cached rows bypassing a decision', async (t) => {
  let revision = 0
  const { api } = fixture(t, {
    testAdapter: async () =>
      revision++ === 0
        ? { identity: 'account', records: [event(1, { meta: { cacheKey: 'x' } })] }
        : { identity: 'account', records: [], reuse: ['x'] },
  })
  const a = await api('connect', { source: 'notion' })
  await api('hook', { enabled: true, sources: ['notion'] })
  await assert.rejects(api('sync', a), /mismatch/)
  assert.equal((await api('records')).total, 0)
})
test('withdrawing a chat removes only its events and refuses stale asynchronous activity', async (t) => {
  const { options } = fixture(t)
  const c = createConnectors({ ...options, root: path.join(options.root, 'revoke') })
  try {
    await c.handle('activity', event(1))
    await c.handle('activity', event(2))
    const late = c.handle('activity', event(3))
    assert.equal(c.forgetActivity(['record-1', 'record-3']), 1)
    assert.equal(await late, false)
    const data = await c.handle('records', { source: 'jarvis' })
    assert.equal(data.total, 1)
    assert.equal(data.records[0].body, 'Introduction 2')
  } finally {
    c.dispose()
  }
})
test('withdrawal revokes an existing filter lease', async (t) => {
  const { options } = fixture(t)
  const c = createConnectors({ ...options, root: path.join(options.root, 'filter-revoke') })
  try {
    const config = await startFilter(c.handle, ['jarvis'])
    const pending = c.handle('activity', event(1))
    const batch = await lease(config)
    c.forgetActivity(['record-1'])
    assert.equal(await batch.send('1', batch.rows[0]), 409)
    assert.equal(await pending, false)
    assert.equal((await c.handle('records')).total, 0)
  } finally {
    c.dispose()
  }
})
