'use strict'
const { test } = require('node:test')
const assert = require('node:assert/strict')
const { setTimeout: wait } = require('node:timers/promises')
const { createConnectors } = require('../desktop/connectors.cjs')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const event = (id, body = 'body', updated = 1730000000000) => ({ id, title: 'sample', body, updated })
function fixture(t, read) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'audit-connectors-'))
  const vault = new Map()
  const options = {
    root,
    sandbox: true,
    filterTimeout: 5000,
    testAdapter: read,
    getSecret: (key) => vault.get(key),
    setSecret: (key, value) => vault.set(key, value),
  }
  let provider = createConnectors(options)
  t.after(() => {
    provider.dispose()
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 })
  })
  const call = (method, value) => provider.handle(method, value)
  const sign = (source = 'notion') => provider.visibility([source])
  async function hook(source) {
    const { port } = await call('hook', { enabled: true, sources: [source], policy: 'sample' })
    const url = 'http://127.0.0.1:' + port + '/v1/filter/batches/'
    const headers = { Authorization: 'Bearer ' + (await call('token')) }
    return async (allowed) => {
      for (let i = 0; i < 300; i++) {
        const res = await fetch(url + 'next', { headers })
        if (res.status === 204) {
          await wait(10)
          continue
        }
        assert.equal(res.status, 200)
        const lines = (await res.text()).trimEnd().split('\n')
        const keep = lines.map((line) => (allowed(JSON.parse(line).payload) ? '1' : '0'))
        const reply = await fetch(url + res.headers.get('x-batch') + '/result', {
          method: 'POST',
          headers: {
            ...headers,
            'X-Lease': res.headers.get('x-lease'),
            'X-Policy': 'sample',
            'X-Keep': keep.join(''),
          },
          body: lines.map((line, i) => (keep[i] === '1' ? line + '\n' : '')).join(''),
        })
        await reply.text()
        assert.equal(reply.status, 200)
        return
      }
      assert.fail('missing hook batch')
    }
  }
  return {
    call,
    sign,
    hook,
    restart: () => {
      provider.dispose()
      provider = createConnectors(options)
    },
  }
}
test('approved duplicate must not survive a later denied revision in a provider snapshot', async (t) => {
  const { call, hook } = fixture(t, async () => ({
    identity: 'synthetic',
    records: [event('a', 'old'), event('b', 'other'), event('a', 'revoked', 1730000000001)],
  }))
  const approve = await hook('notion')
  const start = call('connect', { source: 'notion' })
  await approve((r) => r.body !== 'revoked')
  assert.equal((await start).count, 1)
  assert.deepEqual(
    (await call('records')).records.map((r) => r.body),
    ['other'],
  )
})
test('narrowed source scope changes visibility even when identity, row count and policy stay stable', async (t) => {
  const { call, sign, restart } = fixture(t, async () => ({ identity: 'local', records: [event('a')] }))
  const initial = await call('connect', { source: 'messages', config: { scope: '*' } })
  const all = sign('messages')
  await call('update', { id: initial.id, interval: 120, label: 'renamed' })
  assert.equal(sign('messages'), all)
  await call('sync', { id: initial.id, config: { scope: 'f'.repeat(32) } })
  const limited = sign('messages')
  assert.notEqual(limited, all)
  restart()
  assert.equal(sign('messages'), limited)
})
test('same policy removes access to earlier approved records when Hook changes its decision', async (t) => {
  const { call, sign, hook } = fixture(t, async () => ({
    identity: 'example',
    records: [event('a'), event('b')],
  }))
  const approve = await hook('notion')
  async function run(method, params, allow) {
    const pending = call(method, params)
    await approve(allow)
    return pending
  }
  const initial = await run('connect', { source: 'notion' }, () => true)
  const both = sign()
  await run('sync', initial, () => true)
  assert.equal(sign(), both)
  await run('sync', initial, () => false)
  assert.equal((await call('records')).total, 0)
  assert.notEqual(sign(), both)
})
test('late activity cannot overwrite newer connector text, even across restart', async (t) => {
  const { call, restart } = fixture(t)
  assert.ok(await call('activity', event('a', 'current', 1730000000002)))
  restart()
  const result = await call('activity', event('a', 'stale', 1730000000001))
  assert.equal(result, false)
  assert.equal((await call('records')).records[0].body, 'current')
})
test('a Hook policy round trip cannot resurrect a removed live activity projection', async (t) => {
  const { hook, call, sign } = fixture(t)
  const approve = await hook('jarvis')
  const start = call('activity', event('a'))
  await approve(() => true)
  assert.ok(await start)
  const before = sign('jarvis')
  await call('hook', { enabled: true, sources: ['jarvis'], policy: 'other' })
  await hook('jarvis')
  assert.equal((await call('records')).total, 0)
  assert.notEqual(sign('jarvis'), before)
})
test('a delayed old activity cannot be reapproved after rejection of its replacement and a restart', async (t) => {
  const { hook, call, restart } = fixture(t)
  const approve = await hook('jarvis')
  const first = call('activity', event('a', 'first'))
  await approve(() => true)
  await first
  const denial = call('activity', event('a', 'denied', 1730000000002))
  await approve(() => false)
  await denial
  restart()
  const stale = call('activity', event('a', 'late', 1730000000001))
  stale.catch(() => {})
  await wait(50)
  assert.equal((await call('list')).hook.pending, 0)
  assert.equal(await stale, false)
  assert.equal((await call('records')).total, 0)
})
