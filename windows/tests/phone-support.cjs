'use strict'
const path = require('node:path'),
  fs = require('node:fs'),
  os = require('node:os')
const { createChats, createStore } = require('../desktop/chats.cjs')
const { createLife } = require('../desktop/life.cjs')
const { createAgents } = require('../desktop/agents.cjs')
const { createPhone } = require('../desktop/phone.cjs')
const { createSync } = require('../desktop/phone-sync.cjs')
const { randomUUID } = require('node:crypto')
const { WebSocket } = require('ws')
const { once } = require('node:events')

async function waitFor(fn, ms = 5000) {
  const now = Date.now()
  while (!fn()) {
    if (Date.now() - now > ms) throw Error('Timed out waiting for test service')
    await new Promise((r) => setTimeout(r, 10))
  }
}
function setup(t, withPhone = false, getVoice) {
  const root = fs.mkdtempSync(path.join(process.env.JARVIS_TEST_ROOT || os.tmpdir(), 'jarvis-phone-test-'))
  const store = createStore(root)
  const auth = new Map(),
    sandbox = true,
    events = []
  const device = {
    id: randomUUID(),
    name: 'Test iPhone',
    access: 'read',
    pairedAt: Date.now(),
    lastSeen: Date.now(),
  }
  let phone, chats, sync
  const emit = (topic, p) => {
    phone?.observe(topic, p)
    sync?.observe(topic, p)
  }
  const agents = createAgents({ sandbox, root, emit })
  const connectors = { handle: async () => [], observe() {} }
  const life = createLife({ root, sandbox, agents, connectors, dispatch: (p) => chats.dispatch(p), emit })
  chats = createChats({ store, agents, root, sandbox, life, connectors, emit, notify: () => {} })
  const services = {
    emit,
    sandbox,
    root,
    chats,
    store,
    life,
    getSecret: (key) => auth.get(key),
    setSecret: (k, v) => auth.set(k, v),
    broadcast: (e) => events.push(e),
    deviceFor: (id) => (!id || id === device.id ? device : null),
    voiceEnabled: () => false,
    getVoice,
  }
  if (withPhone) phone = createPhone(services)
  else sync = createSync(services)
  t.after(async () => {
    phone?.dispose()
    sync?.dispose()
    await waitFor(() => chats.running.size === 0, 10000)
    agents.dispose()
    life.dispose()
    store.close()
    await fs.promises.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 80 })
  })
  const peer = { deviceId: device.id, sid: randomUUID() }
  const request = (op, body = {}, opts = {}) => sync.request({ op, body, op_id: randomUUID(), ...opts }, peer)
  return {
    root,
    request,
    life,
    chats,
    store,
    agents,
    device,
    sync,
    events,
    phone,
    services,
    auth,
    restart() {
      phone.dispose()
      phone = createPhone(services)
      return phone
    },
  }
}
async function socket(t, url) {
  const ws = new WebSocket(url)
  const rows = []
  ws.on('message', (buf) => rows.push(JSON.parse(buf.toString())))
  t.after(() => ws.terminate())
  await once(ws, 'open')
  return {
    ws,
    next: async () => {
      await waitFor(() => rows.length)
      return rows.shift()
    },
    write: (v) => ws.send(JSON.stringify(v)),
  }
}
module.exports = { setup, socket, waitFor }
