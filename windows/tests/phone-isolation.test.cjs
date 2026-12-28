'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { randomUUID } = require('node:crypto')
const http = require('node:http')
const fs = require('node:fs')
const path = require('node:path')
const { setup, socket, waitFor } = require('./phone-support.cjs')
const { listenPhoneHTTP } = require('./phone-loopback.cjs')
const { client } = require('./phone-probe.cjs')
const { Questions } = require('../desktop/agents-forms.cjs')
const { createConnectors } = require('../desktop/connectors.cjs')
const { createLife } = require('../desktop/life.cjs')
const { dayKey, localDay } = require('../desktop/life-store.cjs')

async function channel(t, phone, prior) {
  const status = await phone.handle(prior ? 'status' : 'pair')
  const device = prior || client(status.uri, randomUUID(), 'QA same name')
  const link = await socket(t, status.lan)
  const hello = device.next(!!prior)
  link.write(hello.hello)
  const cipher = hello.agreed(await link.next())
  async function ask(op, body = {}, op_id = randomUUID()) {
    const id = randomUUID()
    link.write(cipher.seal({ kind: 'req', op, id, op_id, body }))
    for (;;) {
      const message = cipher.open(await link.next())
      if (message.kind === 'event') continue
      assert.equal(message.id, id)
      return message.body
    }
  }
  return { device, link, ask }
}

test('same-name phones retain independent limits and receipts when signed LAN renewal replaces only one old link', async (t) => {
  const { phone } = setup(t, true)
  await phone.handle('configure', { enabled: true })
  const a = await channel(t, phone)
  const b = await channel(t, phone)
  await phone.handle('policy', { id: a.device.id, access: 'workspace' })
  const op = randomUUID()
  const first = await a.ask('todo.create', { text: 'first' }, op)
  const second = await b.ask('todo.create', { text: 'second' }, op)
  assert.ok(first.id && second.id && first.id !== second.id)
  const restored = await channel(t, phone, a.device)
  await waitFor(() => a.link.ws.readyState === 3)
  assert.equal((await restored.ask('todo.create', { text: 'first' }, op)).deduped, true)
  assert.equal((await restored.ask('sync.snapshot')).max_mobile_access, 'workspaceWrite')
  const independent = await b.ask('sync.snapshot')
  assert.equal(independent.max_mobile_access, 'readOnly')
  assert.equal(independent.todos.length, 2)
  await phone.handle('revoke', { id: b.device.id })
  await waitFor(() => b.link.ws.readyState === 3)
  assert.equal((await restored.ask('sync.snapshot')).todos.length, 2)
})

test('an unanswered relay POST cannot stall another phone or duplicate on reconnect', async (t) => {
  let posts = 0
  const { phone } = setup(t, true)
  const server = http.createServer((req) => {
    req.on('error', () => {})
    req.resume()
    req.on('end', () => posts++)
  })
  server.on('upgrade', (_, link) => link.destroy())
  await listenPhoneHTTP(server)
  t.after(() => {
    server.closeAllConnections()
    server.close()
  })
  await phone.handle('configure', { enabled: true, relay: 'http://127.0.0.1:' + server.address().port })
  const first = await channel(t, phone)
  const second = await channel(t, phone)
  const op = randomUUID()
  const pending = first.ask('push.test', {}, op)
  try {
    await waitFor(() => posts === 1)
    assert.ok((await second.ask('todo.create', { text: 'independent' })).id)
    assert.equal((await second.ask('sync.snapshot')).todos.length, 1)
    assert.equal((await phone.handle('status')).devices.find((d) => d.id === first.device.id).pushing, true)
  } finally {
    await phone.handle('cancelPush', { id: first.device.id })
    assert.ok((await pending).error)
  }
  const resumed = await channel(t, phone, first.device)
  assert.equal((await resumed.ask('push.test', {}, op)).error, 'busy')
  assert.equal(posts, 1)
})

test('remote Work disambiguates saved accounts and rejects stale profile IDs before making a tab', async (t) => {
  const { request, chats, store, root } = setup(t)
  const saved = ['ALPHA_USER', 'BETA_USER'].map((user) => ({
    host: 'same.invalid',
    user,
    port: 22,
    cwd: '~/QA',
    identityFile: path.join(root, 'KEY_' + user),
  }))
  store.put('settings', { hosts: saved })
  const ids = saved.map((host) => chats.create({ work: true, agent: 'codex', host }).id)
  const issued = (await request('work.list')).work_sessions
  const [a, b] = ids.map((id) => issued.find((r) => r.id === id))
  assert.ok(a.host_id && b.host_id && a.host_id !== b.host_id)
  assert.notEqual(a.host_name, b.host_name)
  assert.doesNotMatch(JSON.stringify(issued), /ALPHA_USER|BETA_USER|KEY_/)
  const calls = []
  chats.handle = async (op, params) => {
    assert.equal(op, 'send')
    calls.push(store.chat(params.chatId).host)
  }
  const launch = (host_id) => request('work.launch', { host_id, agent: 'codex', prompt: 'fixture' })
  await assert.rejects(launch('same.invalid'), /invalid_access/)
  assert.equal(store.list().length, 2)
  store.put('settings', { hosts: [...saved].reverse() })
  await launch(b.host_id)
  assert.deepEqual(calls, [saved[1]])
  for (const change of [
    { user: 'different' },
    { cwd: '~/changed' },
    { port: 2222 },
    { identityFile: path.join(root, 'different') },
  ]) {
    store.put('settings', { hosts: [{ ...saved[1], ...change }] })
    await assert.rejects(launch(b.host_id), /not_found/)
  }
  assert.equal(store.list().length, 3)
  store.put('settings', { hosts: [saved[0]] })
  await launch('same.invalid')
  assert.deepEqual(calls, [saved[1], saved[0]])
})

test('Work approvals honor both desktop option sets and cannot be replayed into another turn', async (t) => {
  const { request, chats, device, sync } = setup(t)
  const c = chats.create({ work: true, agent: 'codex' })
  const m = { id: randomUUID() }
  chats.running.set(c.id, { c, m })
  const decisions = []
  const q = new Questions((e) => {
    m.question = e.type === 'question' ? e : null
  })
  chats.handle = async (op, args) => {
    assert.equal(op, 'answer')
    return q.answer(args)
  }
  const submit = (gate_id, choice) => request('work.answer_gate', { session_id: c.id, gate_id, choice })
  try {
    let previous
    for (const options of [
      ['Allow', 'Decline'],
      ['允许一次', '拒绝'],
    ]) {
      for (const choice of options) {
        m.id = randomUUID()
        q.ask(
          1,
          {
            approval: true,
            rows: [{ id: 'approval', question: 'QA', options }],
            reply: (_, accepted) => accepted,
          },
          (v) => decisions.push(v),
        )
        sync.observe('chats')
        const gate = (await request('work.list')).work_sessions[0].gates[0]
        if (previous) await assert.rejects(submit(previous, choice), /not_found/)
        device.access = 'read'
        await assert.rejects(submit(gate.id, choice), /invalid_access/)
        device.access = 'full'
        await assert.rejects(submit(gate.id, 'unlisted'), /unauthorized/)
        await submit(gate.id, choice)
        previous = gate.id
      }
    }
    assert.deepEqual(decisions, [true, false, true, false])
  } finally {
    chats.running.clear()
  }
})

test('partial Work answers stay scoped to their chat, turn and access lifetime, including mixed secret forms', async (t) => {
  const { request, chats, device, sync } = setup(t)
  const submitted = []
  chats.handle = async (_, p) => {
    submitted.push({ ...p.answers })
    return true
  }
  const rows = ['first', 'second'].map((id) => ({ id, question: id, options: [], allowsText: true }))
  const create = (questions) => {
    const c = chats.create({ work: true, agent: 'codex' })
    chats.running.set(c.id, {
      c,
      m: { id: randomUUID(), question: { requestId: 'provider-local', questions } },
    })
    return c.id
  }
  const ids = [create(rows), create(rows), create([...rows, { ...rows[0], id: 'hidden', secret: true }])]
  try {
    const gates = (await request('work.list')).work_sessions
    const [a, b, mixed] = ids.map((id) => gates.find((r) => r.id === id))
    const answer = (row, i, choice) =>
      request('work.answer_gate', { session_id: row.id, gate_id: row.gates[i].id, choice })
    assert.deepEqual(mixed.gates, [])
    assert.equal((await answer(a, 0, 'A1')).waiting, true)
    assert.equal((await answer(b, 1, 'B2')).waiting, true)
    assert.deepEqual(submitted, [])
    await answer(b, 0, 'B1')
    assert.deepEqual(submitted, [{ first: 'B1', second: 'B2' }])
    sync.lock(device.id)
    assert.equal((await answer(a, 1, 'A2')).waiting, true)
    chats.running.get(a.id).m.id = randomUUID()
    await assert.rejects(answer(a, 0, 'new'), /not_found/)
    assert.equal(submitted.length, 1)
  } finally {
    chats.running.clear()
  }
})

test('real connector withdrawal invalidates the offline review and Dreaming event history', async (t) => {
  const f = setup(t)
  const root = fs.mkdtempSync(path.join(f.root, 'isolated-'))
  const day = dayKey(Date.now()),
    now = () => localDay(day) + 120000
  const emit = f.services.emit
  let hidden = false
  const connectors = createConnectors({
    root,
    sandbox: true,
    now,
    emit,
    getSecret: () => null,
    setSecret: () => {},
    testAdapter: async () => ({
      identity: 'fake',
      records: [{ id: 'test', title: 'QA', body: 'QA_EVIDENCE', isPrivate: hidden, updated: now() - 1000 }],
    }),
  })
  const life = createLife({
    root,
    connectors,
    sandbox: true,
    autoTick: false,
    now,
    emit,
    agents: {
      cancel() {},
      async run(o) {
        if (!o.dynamicTools.some((x) => x.name === 'report_read')) {
          for (const step of o.script) if (step.tool) await o.onTool(step.tool, step.arguments)
          return {}
        }
        await o.onTool('memory_lookup', {})
        await o.onTool('todo_lookup', {})
        const entries = (await o.onTool('timeline_search', {})).items
        await o.onTool('dream_complete', {
          summary: 'QA_SUMMARY',
          sections: [
            { heading: 'QA', body: entries.map((x) => x.body).join(' / '), refs: entries.map((x) => x.id) },
          ],
        })
        return {}
      },
    },
  })
  f.life.handle = life.handle
  try {
    const account = await connectors.handle('connect', { source: 'codex', interval: 0 })
    await life.handle('dream.first', { confirm: true, wait: true, sources: ['codex'] })
    await f.request('sync.snapshot')
    await life.handle('dream.run', { report: true, kind: 'daily', day, wait: true })
    const snapshot = await f.request('sync.snapshot')
    assert.match(snapshot.daily_review.daily_summary, /QA_EVIDENCE/)
    assert.match(snapshot.dream_digest.summary, /QA_SUMMARY/)
    const packet = f.events.find(
      (event) => event.op === 'review.update' && event.body.daily_summary.includes('QA_EVIDENCE'),
    )
    assert.ok(packet)
    const since_seq = packet.seq - 1
    assert.match(JSON.stringify(await f.request('sync.delta', { since_seq })), /QA_EVIDENCE/)
    hidden = true
    await connectors.handle('sync', { id: account.id })
    const stale = await f.request('sync.delta', { since_seq })
    assert.equal(stale.gap, true)
    for (const reply of [
      stale,
      await f.request('review.get'),
      await f.request('dream.status'),
      await f.request('sync.snapshot'),
    ])
      assert.doesNotMatch(JSON.stringify(reply), /QA_EVIDENCE|QA_SUMMARY/)
  } finally {
    life.dispose()
    connectors.dispose()
  }
})

for (const work of [false, true]) {
  const op = work ? 'work.list' : 'chat.list'
  const key = work ? 'work_sessions' : 'chats'
  test(op + ' continues after deletion and reordering without dropping unread sessions', async (t) => {
    const { request, store, chats, sync } = setup(t)
    const original = Array.from({ length: 7 }, (_, i) =>
      chats.create({ work, title: i + '字'.repeat(24500) }),
    )
    const first = await request(op)
    assert.ok(first.next_offset)
    const seen = first[key].map((r) => r.id)
    const unvisited = original.find((r) => !seen.includes(r.id))
    store.remove(seen[0])
    store.save({ ...unvisited, updated: Date.now() + 3000 })
    sync.observe('chats')
    let offset = first.next_offset
    while (offset) {
      const page = await request(op, { offset })
      seen.push(...page[key].map((r) => r.id))
      offset = page.next_offset
    }
    assert.deepEqual(seen.sort(), original.map((r) => r.id).sort())
  })
}

test('an invalid historical host does not block synchronization or silently start local Work', async (t) => {
  const { request, chats, store } = setup(t)
  const c = chats.create({ work: true })
  store.save({ ...c, host: { host: 'bad host', cwd: '~/unavailable' } })
  const row = (await request('sync.snapshot')).work_sessions[0]
  assert.equal(row.is_remote, true)
  assert.equal(row.host_id, undefined)
  assert.equal(row.host_name, 'SSH')
  for (const host_id of ['', false, '   ']) {
    await assert.rejects(
      request('work.launch', { agent: 'codex', prompt: 'sample', host_id }),
      /invalid_access/,
    )
  }
  assert.equal(store.list().length, 1)
})
