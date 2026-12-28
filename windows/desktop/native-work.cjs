'use strict'

// Local Desktop history belongs to the native client. A selection authorizes
// neither a write nor a transfer into Jarvis chat, search, memory or mobile.
const { randomUUID } = require('node:crypto')
const { provider } = require('./agents-platform.cjs')
const fields = {
  list: ['query', 'cursor'],
  history: ['id', 'query', 'cursor'],
  state: ['id'],
  send: ['id', 'text', 'confirmed', 'access', 'updated', 'token'],
  stop: ['id', 'runId'],
  answer: ['id', 'runId', 'requestId', 'answers', 'accept'],
}
const errors = new Set(
  [
    'context',
    'missing',
    'remote',
    'workspace',
    'unavailable',
    'changed',
    'permission',
    'failed',
    'managed',
    'busy',
    'identity',
    'model',
    'cancelled',
    'auth',
    'quota',
    'offline',
  ].map((k) => 'desktop_' + k),
)
function reason(error) {
  const code = typeof error === 'string' ? error : error?.message
  return errors.has(code) ? code : 'desktop_failed'
}
function check(ok, code = 'desktop_context') {
  if (!ok) throw Error(code)
}
function identity(p) {
  return JSON.stringify([p.chatId, p.sourceAgent, p.cwd, p.agent, p.id])
}
function fingerprint(r) {
  return JSON.stringify([r.native, r.cwd, r.title, r.updated, r.revision, r.provider, r.model, r.mode])
}
function writer(agent, record) {
  check(typeof record.native === 'string' && record.native, 'desktop_identity')
  return JSON.stringify([agent, record.native.toLowerCase()])
}
function createNativeWork({ store, agents, catalog, emit = () => {}, now = Date.now }) {
  let disposed = false,
    seq = 0
  const tickets = new Map(),
    records = new Map(),
    running = new Map(),
    reading = new Set()
  function session(p) {
    check(!disposed, 'desktop_unavailable')
    let c
    try {
      c = store.chat(p.chatId)
    } catch {
      throw Error('desktop_context')
    }
    check(c && !c.host, 'desktop_remote')
    check(
      c.id === p.chatId &&
        c.work === true &&
        c.mobile === false &&
        c.archived === false &&
        c.agent === p.sourceAgent &&
        (c.cwd || '') === p.cwd,
    )
    return c
  }
  function scope(ctx) {
    if (!catalog.scope) return null
    try {
      const value = catalog.scope(ctx)
      if (typeof value === 'string' && value) return value
    } catch {}
    throw Error('desktop_changed')
  }
  function valid(item) {
    if (item.revoked) return false
    try {
      if (session(item.ctx).access === item.access && scope(item.ctx) === item.scope) return true
    } catch {}
    // Switching the account back must not revive an invalidated operation.
    item.revoked = true
    return false
  }
  const snapshot = (entry) => (entry ? structuredClone(entry.turn) : null)
  const driver = (agent, access, r) => ({
    agent,
    access,
    native: r.native,
    cwd: r.cwd,
    model: r.model,
    mode: r.mode,
    provider: r.provider,
  })
  // Room for recent send receipts only. Never retain native history pages.
  function prune() {
    let retained = 0
    for (const [key, item] of Array.from(records).reverse()) {
      if (item.turn.status === 'running') continue
      retained += item.turn.text.length + item.turn.content.length
      if (retained > 4 * 1024 * 1024 || (records.size > 40 && now() - item.turn.at > 3600000))
        records.delete(key)
    }
    for (const [key, item] of records) {
      if (records.size <= 40) break
      if (item.turn.status !== 'running') records.delete(key)
    }
  }
  function publish(entry) {
    clearTimeout(entry.timer)
    entry.timer = null
    if (!valid(entry)) return
    entry.turn.seq = ++seq
    try {
      emit('native.turn', snapshot(entry))
    } catch {}
  }
  function update(entry, e) {
    if (entry.turn.status !== 'running') return
    if (entry.revoked || entry.stopping) return
    const t = entry.turn
    if (e.type === 'delta' && typeof e.text === 'string') {
      t.content += e.text
      if (!entry.timer) entry.timer = setTimeout(() => publish(entry), 45)
    } else if (e.type === 'question' && !e.approval) {
      t.question = { requestId: e.requestId, text: e.text, questions: e.questions, approval: false }
      publish(entry)
    } else if (e.type === 'questionClosed' && t.question?.requestId === e.requestId) {
      delete t.question
      publish(entry)
    }
  }
  function stop(entry) {
    if (entry.stopping) return true
    entry.stopping = true
    clearTimeout(entry.timer)
    try {
      if (agents.cancel(entry.turn.runId)) return true
    } catch {}
    entry.stopping = false
    return false
  }
  async function run(entry, record, claim) {
    const t = entry.turn
    try {
      const response = await agents.nativeRun(
        {
          ...driver(t.agent, entry.access, record),
          id: t.runId,
          prompt: t.text,
          allowed: () => valid(entry) && !entry.stopping,
        },
        (e) => update(entry, e),
      )
      check(response?.sessionId === record.native, 'desktop_identity')
      if (typeof response.text === 'string' && response.text) t.content = response.text
      check(typeof t.content === 'string' && t.content, 'desktop_failed')
      t.status = 'done'
    } catch (e) {
      t.error = reason(e)
      if (t.error === 'desktop_identity' || !valid(entry)) t.content = ''
      t.status = t.error === 'desktop_cancelled' ? 'cancelled' : 'failed'
    } finally {
      if (entry.stopping) {
        t.status = 'cancelled'
        delete t.error
      }
      delete t.question
      running.delete(claim)
      publish(entry)
      prune()
    }
  }
  function invalidate(agent) {
    // Only one SQLite read per owner, even when several pages issued tokens.
    const owners = new Map()
    const missing = (item) => {
      if (agent) return item.ctx.agent === agent
      if (item.revoked) return true
      const key = JSON.stringify([
        item.ctx.chatId,
        item.ctx.sourceAgent,
        item.ctx.cwd,
        item.ctx.agent,
        item.scope,
        item.access,
      ])
      if (!owners.has(key)) owners.set(key, !valid(item))
      return owners.get(key)
    }
    for (const item of reading) if (missing(item)) item.revoked = true
    for (const [k, ticket] of tickets) if (missing(ticket)) tickets.delete(k)
    for (const [k, entry] of records)
      if (missing(entry)) {
        entry.revoked = true
        records.delete(k)
        if (entry.turn.status === 'running') stop(entry)
      }
  }
  async function exec(method, p) {
    check(Object.hasOwn(fields, method) && p && typeof p === 'object' && !Array.isArray(p))
    const allowed = ['chatId', 'agent', 'sourceAgent', 'cwd', ...fields[method]]
    check(Object.keys(p).every((k) => allowed.includes(k)))
    const { chatId, agent, sourceAgent, cwd, id } = p
    check(typeof chatId === 'string' && chatId && typeof cwd === 'string')
    try {
      provider(agent)
    } catch {
      throw Error('desktop_context')
    }
    if (method !== 'list') check(typeof id === 'string' && !!id)
    const ctx = { chatId, agent, sourceAgent, cwd, id },
      key = identity(ctx)
    const access = session(ctx).access
    const operation = { ctx, access, scope: scope(ctx) }
    const checkOwner = () => check(valid(operation), 'desktop_changed')
    reading.add(operation)
    try {
      if (method === 'list') {
        const { items, next } = await catalog.list(p)
        checkOwner()
        return { items: items.map(({ id, title, cwd, updated }) => ({ id, title, cwd, updated })), next }
      }
      const prior = () => {
        const item = records.get(key)
        return item && valid(item) ? item : null
      }
      if (method === 'state') return snapshot(prior())
      if (method === 'stop' || method === 'answer') {
        const entry = prior()
        if (!entry || entry.turn.status !== 'running' || entry.turn.runId !== p.runId) return false
        if (method === 'stop') return stop(entry)
        if (
          entry.stopping ||
          !entry.turn.question ||
          entry.turn.question.requestId !== p.requestId ||
          entry.answering === p.requestId
        )
          return false
        entry.answering = p.requestId
        try {
          const sent = await agents.handle('answer', {
            id: p.runId,
            requestId: p.requestId,
            answers: p.answers,
            accept: p.accept !== false,
          })
          if (!sent || !valid(entry)) return false
          // Questions.answer can publish its next question synchronously.
          // It sends no questionClosed when the answered one was the last.
          if (entry.turn.question?.requestId === p.requestId) {
            delete entry.turn.question
            publish(entry)
          }
          return true
        } finally {
          if (entry.answering === p.requestId) delete entry.answering
        }
      }
      if (method === 'history') {
        // A read may outlive the whole writer, including receipt eviction.
        // Remember only the native IDs which overlapped this read.
        operation.overlap = new Set(running.keys())
        const { items, next, record } = await catalog.history(p)
        checkOwner()
        const { title, cwd, updated } = record
        const route = { id, title, cwd, updated, baseRevision: record.revision }
        let cap
        try {
          cap = await agents.nativeCapability(driver(agent, access, record))
        } catch (e) {
          cap = { canSend: false, reason: reason(e) }
        }
        checkOwner()
        const claim = writer(agent, record)
        if (operation.overlap.has(claim)) cap = { canSend: false, reason: 'desktop_busy' }
        else if (p.cursor || p.query) cap = { canSend: false, reason: 'desktop_changed' }
        if (cap.canSend) {
          route.token = randomUUID()
          tickets.set(route.token, {
            key,
            ctx,
            access,
            scope: operation.scope,
            claim,
            signature: fingerprint(record),
            baseRevision: record.revision,
          })
          if (tickets.size > 96) tickets.delete(tickets.keys().next().value)
        }
        return {
          route,
          items: items.map(({ id, role, content, at }) => ({ id, role, content, at })),
          next,
          canSend: !!cap.canSend,
          reason: cap.reason ? reason(cap.reason) : undefined,
          turn: snapshot(prior()),
        }
      }
      // Snapshot and consume the confirmation before the first await. One
      // delayed renderer message can never resume the same action twice.
      check(p.confirmed === true && access === p.access, 'desktop_permission')
      check(typeof p.text === 'string' && p.text.trim() && !p.text.includes('\0'))
      const ticket = tickets.get(p.token)
      check(ticket?.key === key && ticket.access === access, 'desktop_changed')
      tickets.delete(p.token)
      check(ticket.scope === operation.scope, 'desktop_changed')
      // The same provider chat can have different opaque IDs in different
      // Work panes. Reserve the native writer before the first async check.
      const claim = ticket.claim
      check(!running.has(claim) && prior()?.turn.status !== 'running', 'desktop_busy')
      operation.claim = claim
      running.set(claim, operation)
      for (const read of reading) read.overlap?.add(claim)
      for (const [token, x] of tickets) if (x.claim === claim) tickets.delete(token)
      const record = await catalog.resolve(ctx)
      checkOwner()
      check(fingerprint(record) === ticket.signature && record.updated === p.updated, 'desktop_changed')
      const cap = await agents.nativeCapability(driver(agent, access, record))
      checkOwner()
      check(cap.canSend, reason(cap.reason))
      const entry = {
        claim,
        ctx,
        access,
        scope: operation.scope,
        turn: {
          id,
          chatId,
          agent,
          baseRevision: ticket.baseRevision,
          runId: randomUUID(),
          text: p.text,
          content: '',
          status: 'running',
          at: now(),
          seq: 0,
        },
      }
      records.delete(key)
      records.set(key, entry)
      running.set(claim, entry)
      publish(entry)
      void run(entry, record, claim)
      return snapshot(entry)
    } finally {
      if (operation.claim && running.get(operation.claim) === operation) running.delete(operation.claim)
      reading.delete(operation)
    }
  }
  return {
    async handle(method, p) {
      try {
        return await exec(method, p)
      } catch (e) {
        throw Error(reason(e))
      }
    },
    invalidate,
    dispose() {
      disposed = true
      invalidate()
      tickets.clear()
      catalog.dispose?.()
    },
  }
}
module.exports = { createNativeWork }
