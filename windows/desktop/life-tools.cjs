'use strict'
const { assert, text, strings, categories, normalize, hash } = require('./life-store.cjs')
const first = require('./life-first.cjs')
const { reviewPlan } = require('./life-review.cjs')
const str = { type: 'string' },
  num = { type: 'integer' },
  flag = { type: 'boolean' },
  strs = { type: 'array', items: str }
const page = { query: str, id: str, limit: num, offset: num }
const domain = { memoryDomain: { type: 'string', enum: ['work', 'personal'] }, isPrivate: flag }
const memoryFields = {
  title: str,
  body: str,
  category: { type: 'string', enum: categories },
  ...domain,
  state: num,
  importance: num,
  due: str,
  peopleGroup: { type: 'string', enum: ['friends', 'family'] },
  links: strs,
  fields: { type: 'object', additionalProperties: str },
}
const todoFields = { text: str, priority: num, due: str, ...domain }
const privatePrompt =
  'isPrivate defaults to false and controls visibility independently of memoryDomain. Use false for ordinary work, school projects, colleagues and collaborators. Protect personal relationships, family, health, finances, sensitive identity, confidential information, private conversations, private life and protected sources. Never save passwords, keys or tokens. Set memoryDomain from the subject, not the originating chat.'
const schema = (name, description, properties, required = []) => ({
  name,
  description,
  inputSchema: { type: 'object', properties, required, additionalProperties: false },
})
const writeNames = ['memory_create', 'memory_update', 'todo_create', 'todo_update', 'memory_merge']
const safetyPattern =
  /-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----|\b(?:sk-proj-|github_pat_|gh[pousr]_|xox[baprs]-)[a-zA-Z0-9_-]{12,}|\b(?:password|secret|token|api[_-]?key)\s*[:=]\s*[^\s]{4,}|(?:密码|密钥|令牌)\s*[:：=]\s*[^\s]{4,}/i
function protect(value) {
  if (value && typeof value === 'object') {
    for (const [k, v] of Object.entries(value)) {
      if (typeof v === 'string') assert(!safetyPattern.test(k + '=' + v), 'no_secrets')
      else protect(v)
    }
  } else if (typeof value === 'string') assert(!safetyPattern.test(value), 'no_secrets')
}
const editions = require('./life-sections.cjs')
function definitions(write, dream) {
  const items = [
    schema(
      'memory_lookup',
      'Page through accessible memories. Search text or pass an exact id. Use offset=next.',
      { ...page, category: memoryFields.category, frozen: flag },
    ),
    schema(
      'memory_text',
      'Read long card text without truncation. Pass an exact id. For a structured field pass its key in field. Iterate offset=next.',
      { id: str, field: str, offset: num },
      ['id'],
    ),
    schema('todo_lookup', 'Read tasks and due dates, including completion proposals.', page),
  ]
  if (write) {
    const refs = dream
      ? { evidence: { ...strs, description: 'IDs from timeline_search that support this fact.' } }
      : {}
    const required = dream ? ['evidence'] : []
    items.push(
      schema('memory_create', 'Create a new card. ' + privatePrompt, { ...memoryFields, ...refs }, [
        'title',
        'body',
        'category',
        ...required,
      ]),
      schema(
        'memory_update',
        'Update only supplied fields. Never remove privacy. Append via appendBody. Completing a task (state=4) or project (state=3) creates a completion proposal for user confirmation.',
        { id: str, ...memoryFields, appendBody: str, completionReason: str, ...refs },
        ['id', ...required],
      ),
      schema(
        'todo_create',
        'Record a commitment. Do not duplicate existing tasks.',
        { ...todoFields, ...refs },
        ['text', ...required],
      ),
      schema(
        'todo_update',
        'Update a task. done=true proposes completion for user confirmation.',
        { ...todoFields, id: str, done: flag, completionReason: str, ...refs },
        ['id', ...required],
      ),
      schema(
        'memory_merge',
        'Merge two cards for the same subject after checking their evidence. Preserve all unique facts.',
        { keep: str, drop: str, body: str, ...refs },
        ['keep', 'drop', ...required],
      ),
    )
  }
  if (write && dream?.stage === 'initial')
    items.push(
      schema(
        'memory_save',
        'Persist new cards now in a single batch. Each item cites timeline IDs that you read. Retry only fix rows. Existing titles are never overwritten. next is an optional short question for your next batch.',
        {
          items: {
            type: 'array',
            items: {
              type: 'object',
              properties: { ...memoryFields, evidence: strs },
              required: ['title', 'body', 'category', 'evidence'],
              additionalProperties: false,
            },
          },
          next: str,
        },
        ['items'],
      ),
      schema(
        'memory_checkpoint',
        'Keep a short plan or question to resume from, not private record contents.',
        { next: str, topics: strs },
        ['next'],
      ),
      schema(
        'memory_review',
        'Page saved memories, batch receipts or duplicate candidates. Use view=pairs to compare and verify. Similar names or shared evidence are only clues. Leave protected cards, published contacts and linked reminders separate.',
        { view: { type: 'string', enum: ['pairs', 'saved', 'batches'] }, offset: num, limit: num },
      ),
    )
  if (write && dream?.phase === 'audit')
    items.push(
      schema(
        'memory_decide',
        'Vote using a reviewed pair key or explicit left and right IDs read via memory_lookup. Read clipped bodies via memory_text first. Revise a vote by repeating the pair. Keep the left identity. Only an unchanged new right may be absorbed. Use the same full body (up to 15000 characters) across one group. Retry only fix rows.',
        {
          decisions: {
            type: 'array',
            items: {
              type: 'object',
              properties: {
                key: str,
                left: str,
                right: str,
                action: { type: 'string', enum: ['merge', 'separate', 'uncertain'] },
                reason: str,
                body: str,
              },
              required: ['action', 'reason'],
              additionalProperties: false,
            },
          },
        },
        ['decisions'],
      ),
    )
  if (dream)
    items.push(
      schema(
        'timeline_overview',
        'Discover activity clusters in this run. Recent is the last 30 days. Then use timeline_search to inspect actual records.',
        {
          group: { type: 'string', enum: ['source', 'actor', 'account', 'day', 'month'] },
          source: str,
          offset: num,
          limit: num,
        },
      ),
      schema(
        'context_search',
        'Look up historical context from authorized sources. Do not cite these results as new events.',
        {
          query: str,
          since: str,
          until: str,
          source: str,
          actor: str,
          account: str,
          ids: strs,
          limit: num,
          offset: num,
          textOffset: num,
        },
      ),
      schema(
        'timeline_search',
        'Read the chronological index. Use next for paging. Sources are evidence only. Retrieve more text via ids and textOffset. For initial discovery only, unreadOnly skips IDs inspected before this call. Use offset 0 in this mode because the list shrinks.',
        {
          ...(dream.stage === 'initial' ? { unreadOnly: flag } : {}),
          query: str,
          since: str,
          until: str,
          source: str,
          actor: str,
          account: str,
          ids: strs,
          limit: num,
          offset: num,
          textOffset: num,
        },
      ),
      schema(
        'dream_batch',
        'Inspect pending actions, discard a pending key, or validate and stage a list of edits in one call.',
        {
          discard: strs,
          offset: num,
          limit: num,
          edits: {
            type: 'array',
            items: {
              type: 'object',
              properties: {
                tool: {
                  type: 'string',
                  enum:
                    dream.stage === 'initial' ? writeNames.filter((n) => n !== 'memory_merge') : writeNames,
                },
                arguments: { type: 'object', additionalProperties: true },
              },
              required: ['tool', 'arguments'],
              additionalProperties: false,
            },
          },
        },
      ),
      schema(
        'dream_complete',
        'Save a checked receipt after inspecting evidence, memories and todos. Include a readable summary. Optional report, moments and suggestions must be grounded in this period.',
        {
          summary: str,
          body: str,
          moments: {
            type: 'array',
            items: {
              type: 'object',
              properties: { title: str, detail: str, at: str, refs: strs },
              required: ['title', 'refs'],
              additionalProperties: false,
            },
          },
          suggestion: str,
        },
        ['summary'],
      ),
    )
  if (dream?.report) {
    const complete = items.find((t) => t.name === 'dream_complete')
    complete.description +=
      ' For reports use either body or an ordered sections array. New sections need heading, body (up to 8000 characters) and refs from timeline_search. Use {keep: index} only for a verified section read via report_read that remains accurate after changes.'
    complete.inputSchema.properties.sections = {
      type: 'array',
      items: {
        type: 'object',
        properties: { heading: str, body: str, refs: strs, keep: num },
        additionalProperties: false,
      },
    }
    return [
      ...items.filter((t) => t.name !== 'dream_batch'),
      schema(
        'report_read',
        'Read the previous edition by section. Page via offset=next. Only verified sections have text. Examine new evidence before reusing an index. Missing sections need fresh review.',
        { offset: num },
      ),
    ]
  }
  return dream?.stage === 'initial' ? items.filter((t) => t.name !== 'memory_merge') : items
}
function compactPage(page) {
  let bytes = 0
  const items = []
  for (const item of page.items) {
    const trimmed = { ...item }
    for (const key of ['body', 'text', 'title'])
      if (trimmed[key]?.length > 3500) {
        trimmed[key] = trimmed[key].slice(0, 3500)
        trimmed.clipped = true
      }
    if (Buffer.byteLength(JSON.stringify(trimmed)) > 30000) {
      delete trimmed.fields
      delete trimmed.evidence
      trimmed.clipped = true
    }
    const n = Buffer.byteLength(JSON.stringify(trimmed))
    if (bytes + n > 70000 && items.length > 0) break
    bytes += n
    items.push(trimmed)
  }
  return { ...page, items, next: page.offset + items.length < page.total ? page.offset + items.length : null }
}
function createTools(db, opts) {
  const {
    scope = 'work',
    allowWrite = false,
    protectManual = false,
    dream,
    active = () => true,
    change = () => {},
  } = opts
  const write = allowWrite && scope === 'all',
    dynamicTools = scope === 'none' ? [] : definitions(write, dream)
  const specs = new Map(dynamicTools.map((t) => [t.name, t.inputSchema]))
  const stats = { calls: [], rejected: 0, inputs: 0, isPrivate: false, issues: {} }
  function rejected(err) {
    const code =
      typeof err?.code === 'string' && /^[a-z_]{1,64}$/.test(err.code) ? err.code : 'invalid_action'
    stats.rejected++
    stats.issues[code] = (stats.issues[code] || 0) + 1
    return code
  }
  const read = new Set(),
    evidence = new Set()
  const review = dream && reviewPlan(db, dream)
  const edition = dream?.report && editions.create(db, dream, stats, checkEvidence)
  const firstTools =
    dream?.stage === 'initial'
      ? first.stageTools(db, dream, {
          valid,
          protect,
          checkEvidence,
          rejected,
          change,
          now: opts.now || Date.now,
        })
      : null
  const saved = dream && db.get('receipt:' + dream.id, dream.phase)
  let receipt = saved?.receipt
  if (saved) Object.assign(stats, saved.stats)
  function valid(name, args) {
    const spec = specs.get(name)
    assert(spec && args && typeof args === 'object' && !Array.isArray(args), 'unknown_tool')
    for (const key of spec.required) assert(args[key] !== undefined, 'required_field_' + key)
    for (const field of ['id', 'keep', 'drop']) if (args[field] != null) text(args[field], true, 256)
    for (const [k, v] of Object.entries(args)) {
      const field = Object.hasOwn(spec.properties, k) ? spec.properties[k] : null
      assert(
        field &&
          v != null &&
          (field.type === 'array'
            ? Array.isArray(v)
            : field.type === 'integer'
              ? Number.isSafeInteger(v)
              : typeof v === field.type && !Array.isArray(v)),
        'invalid_field',
      )
      if (field.enum) assert(field.enum.includes(v), 'invalid_field')
    }
  }
  function apply(name, args) {
    const { appendBody, done, completionReason, ...p } = args
    const mode = dream ? 'dream' : 'agent'
    const storeOpts = protectManual ? { protectManual: true } : undefined
    if (name === 'memory_merge') {
      const keep = db.get('memory', p.keep)
      const drop = db.get('memory', p.drop)
      assert(keep && drop, 'memory_missing')
      assert(!keep.frozen && !drop.frozen, 'frozen_record')
      if (protectManual)
        assert(keep.dreamManaged && !keep.pinned && drop.dreamManaged && !drop.pinned, 'manual_record')
      return db.merge(p, mode, storeOpts)
    }
    const kind = name.startsWith('memory') ? 'memory' : 'todo'
    const old = p.id && db.get(kind, p.id)
    if (p.id) assert(old, kind + '_missing')
    assert(!old?.frozen, 'frozen_record')
    if (old && protectManual) {
      if (kind === 'memory') assert(old.dreamManaged && !old.pinned, 'manual_record')
      else {
        assert(old.dreamManaged ?? old.source === 'dream', 'manual_record')
        if (old.memoryId) {
          const linkedCard = db.get('memory', old.memoryId)
          assert(!linkedCard || (linkedCard.dreamManaged && !linkedCard.pinned), 'manual_record')
        }
      }
    }
    assert(!old?.isPrivate || p.isPrivate !== false, 'privacy_locked')
    if (appendBody) p.body = [old.body, appendBody].filter(Boolean).join('\n')
    if (name === 'memory_update' && old.category === 'tasks' && p.state === 4 && old.state !== 4) {
      const linked = db.rows('todo').find((t) => t.memoryId === p.id)
      if (linked && !linked.finished) {
        db.todo({ id: linked.id, proposal: completionReason || 'memory' }, mode, storeOpts)
      } else {
        p.proposal = completionReason || (dream ? 'dream' : 'assistant')
      }
      delete p.state
    }
    if (name === 'memory_update' && old.category === 'projects' && p.state === 3 && old.state !== 3) {
      p.proposal = completionReason || (dream ? 'dream' : 'assistant')
      delete p.state
    }
    if (done) p.proposal = completionReason || 'assistant'
    if (name.endsWith('_create')) {
      const key = normalize(p.title || p.text)
      const prior = db
        .rows(kind)
        .find(
          (row) =>
            normalize(row.title || row.text) === key &&
            (!p.category || p.category === row.category) &&
            (kind === 'todo' ? !row.finished : normalize(row.body) === normalize(p.body)),
        )
      if (prior) return { ...prior, duplicate: true }
    }
    return db[kind](p, mode, storeOpts)
  }
  function checkEvidence(ids) {
    const unique = strings(ids)
    assert(
      unique.length > 0 &&
        unique.every(
          (ref) =>
            evidence.has(ref) ||
            (firstTools && db.q('SELECT 1 FROM run_read WHERE job=? AND id=?').get(dream.id, ref)),
        ),
      'evidence_required',
    )
    const row = db
      .q(
        'SELECT count(*) n, max(private) protected FROM timeline JOIN run_index USING(id) WHERE run_index.job=? AND run_index.hash=timeline.hash AND id IN (SELECT value FROM json_each(?))',
      )
      .get(dream.id, JSON.stringify(unique))
    assert(row.n === unique.length, 'unverified_source')
    return !!row.protected
  }
  function stage(name, input) {
    valid(name, input)
    assert(writeNames.includes(name), 'unknown_action')
    const args = { ...input }
    protect(args)
    if (!dream) {
      const row = db.atomic(() => apply(name, args))
      change(name, row.id)
      return { id: row.id, duplicate: !!row.duplicate, saved: true }
    }
    const privateEvidence = checkEvidence(args.evidence)
    if (privateEvidence) {
      if (name === 'memory_merge')
        assert(
          db.get('memory', args.keep)?.isPrivate || db.get('memory', args.drop)?.isPrivate,
          'privacy_locked',
        )
      else args.isPrivate = true
    }
    for (const l of args.links || []) assert(db.get('memory', l), 'invalid_links')
    const ids = [args.id, args.keep, args.drop].filter(Boolean)
    const kind = name.startsWith('memory') ? 'memory' : 'todo'
    const versions = ids.map((k) => {
      const item = db.get(kind, k)
      assert(item && !item.frozen, kind + '_missing')
      assert(
        kind === 'todo' ? (item.dreamManaged ?? item.source === 'dream') : item.dreamManaged,
        'manual_record',
      )
      return item.version
    })
    const key = hash(JSON.stringify([name, args])).slice(0, 20)
    // Validate using the same schema and transaction as the final write.
    db.db.exec('SAVEPOINT preview')
    try {
      apply(name, args)
    } finally {
      db.db.exec('ROLLBACK TO preview;RELEASE preview')
    }
    db.put('draft:' + dream.id, key, { key, tool: name, arguments: args, ids, versions, kind })
    return { key, pending: true }
  }
  function commit(options = {}) {
    assert(dream && receipt, 'missing_receipt')
    const { actions, counts, savedMerges } = review.resolve(db.rows('draft:' + dream.id).reverse())
    for (const a of actions) {
      assert(
        a.ids.every((k, i) => db.get(a.kind, k)?.version === a.versions[i]),
        'write_conflict',
      )
      const ids = a.arguments.evidence
      const hits = db.timeline({ ids }, dream.id)
      assert(hits.total === new Set(ids).size, 'unverified_source')
    }
    const mergePlans = []
    for (const group of savedMerges) {
      if (group.drops?.length) {
        mergePlans.push({ keep: group.keep, drops: [...group.drops], phase: 'audit' })
      }
    }
    for (const a of actions) {
      if (a.tool === 'memory_merge' && a.arguments?.keep && a.arguments?.drop) {
        mergePlans.push({ keep: a.arguments.keep, drops: [a.arguments.drop], phase: 'draft' })
      }
    }
    const beforeMergeState = options.onBeforeMerge?.(mergePlans)
    const updated = [],
      created = [],
      skipped = []
    updated.push(...review.applySaved(savedMerges))
    for (const row of first.savedRows(db, dream)) if (db.get('memory', row.id)) created.push(row.id)
    for (const a of actions) {
      const row = apply(a.tool, a.arguments)
      if (a.reviewNames) {
        assert(!row.duplicate, 'write_conflict')
        db.put('memory', row.id, { ...row, formerNames: a.reviewNames })
      }
      if (row.duplicate) skipped.push(row.id)
      else if (a.tool.endsWith('_create')) created.push(row.id)
      else if (!a.reviewNames || !updated.includes(row.id)) updated.push(row.id)
    }
    first.forget(db, dream)
    stats.decisions = counts
    return { created, updated, skipped, receipt, stats, mergePlans, beforeMergeState }
  }
  async function onTool(name, args = {}) {
    assert(active() && !receipt, 'session_closed')
    // Account for calls before validation. Never persist untrusted names
    // or model arguments. This also covers concurrent RPCs and bad fields.
    const label = specs.has(name) ? name : 'unknown_tool'
    const clock = opts.now || Date.now
    const started = clock()
    const counters = (stats.breakdown ??= {})
    const counter = (counters[label] ??= { calls: 0, rejected: 0, elapsed: 0 })
    const rejections = stats.rejected
    counter.calls++
    stats.calls.push(label)
    try {
      valid(name, args)
      if (name === 'report_read') return edition.get(args)
      if (name === 'memory_lookup' || name === 'todo_lookup') {
        const result = compactPage(
          db.list(name.split('_')[0], { ...args, scope, limit: Math.min(100, args.limit ?? 32) }),
        )
        if (edition) edition.inspect(name.split('_')[0], result.items)
        if (result.items.some((x) => x.isPrivate || x.frozen)) stats.isPrivate = true
        if (firstTools && name === 'memory_lookup')
          for (const card of result.items) review.inspect(card.id, card)
        read.add(name)
        return result
      }
      if (name === 'memory_text') {
        const draft = write && firstTools && dream.phase === 'audit' && args.id.startsWith('draft:')
        const row = draft
          ? review.draftCard(args.id)
          : db.list('memory', { id: args.id, scope, frozen: true }).items[0]
        assert(row, 'memory_missing')
        if (edition) edition.inspect('memory', [row])
        if (row.isPrivate || row.frozen) stats.isPrivate = true
        const offset = args.offset ?? 0
        assert(offset >= 0, 'invalid_page')
        if (args.field != null) assert(Object.hasOwn(row.fields || {}, args.field), 'invalid_field')
        const value = Array.from(args.field != null ? row.fields[args.field] : row.body)
        const next = offset + 4000 < value.length ? offset + 4000 : null
        if (firstTools && args.field == null) review.inspect(args.id, row, offset, next)
        return {
          id: args.id,
          offset,
          total: value.length,
          next,
          text: value.slice(offset, offset + 4000).join(''),
        }
      }
      if (name === 'timeline_overview') {
        const summary = compactPage(db.overview(args, dream))
        if (summary.items.some((r) => r.isPrivate)) stats.isPrivate = true
        return summary
      }
      if (name === 'timeline_search' || name === 'context_search') {
        const { textOffset = 0, ...p } = args
        assert(textOffset >= 0, 'invalid_page')
        const history = name === 'context_search'
        const hits = db.timeline(
          {
            ...p,
            ...(p.unreadOnly ? { offset: 0 } : {}),
            textOffset,
            limit: Math.min(p.limit ?? 28, 100),
            ...(history ? { sources: dream.sources } : {}),
          },
          history ? null : dream.id,
        )
        const result = compactPage(hits)
        if (firstTools && !history)
          db.atomic(() => {
            const store = db.q('INSERT OR IGNORE INTO run_read(job,id) VALUES(?,?)')
            for (const row of result.items) store.run(dream.id, row.id)
          })
        if (!history)
          result.items.forEach((v) => {
            evidence.add(v.id)
            v.recent = v.at >= dream.until - 30 * 86400000
          })
        if (result.items.some((x) => x.isPrivate)) stats.isPrivate = true
        stats.inputs = evidence.size
        return result
      }
      if (name === 'memory_save') return firstTools.save(args)
      if (name === 'memory_checkpoint') return firstTools.checkpoint(args)
      if (name === 'memory_review') {
        if (args.view && args.view !== 'pairs') {
          const page = firstTools.page(args)
          if (args.view === 'saved')
            for (const item of page.items) {
              const card = db.get('memory', item.id)
              if (card && item.body === card.body) review.inspect(item.id, card)
            }
          if (page.items.some((row) => row.isPrivate)) stats.isPrivate = true
          return page
        }
        const page = review.page(args)
        if (page.items.some((pair) => pair.left.isPrivate || pair.right.isPrivate)) stats.isPrivate = true
        return page
      }
      if (name === 'memory_decide') return review.decide(args, protect)
      if (name === 'dream_batch') {
        const offset = args.offset ?? 0,
          limit = args.limit ?? 32
        assert(offset >= 0 && limit > 0, 'invalid_page')
        if (args.discard?.length) review.discard(strings(args.discard))
        const results = (args.edits || []).map((edit, index) => {
          try {
            return stage(edit.tool, edit.arguments)
          } catch (e) {
            return { index, error: rejected(e) }
          }
        })
        const rows = db.rows('draft:' + dream.id).reverse()
        return {
          results,
          ...compactPage({
            items: rows
              .slice(offset, offset + limit)
              .map(({ key, tool, arguments: p }) => ({ key, tool, ...p })),
            total: rows.length,
            offset,
          }),
        }
      }
      if (name === 'dream_complete') {
        assert(
          read.has('memory_lookup') && read.has('todo_lookup') && (!dream.count || evidence.size),
          'inspect_memories_todos_and_timeline_first',
        )
        protect(args)
        const summary = text(args.summary, true, 16000)
        const document = edition ? edition.assemble(args) : { body: text(args.body ?? '', false, 100000) }
        const moments = (args.moments || []).map((m) => {
          checkEvidence(m.refs)
          const refs = strings(m.refs)
          const row = db.timeline({ ids: refs, limit: 1 }, dream.id).items[0]
          return { title: text(m.title, true, 250), detail: text(m.detail ?? ''), refs, at: row.at }
        })
        const checked = {
          summary,
          ...document,
          moments,
          suggestion: text(args.suggestion ?? '', false, 1500),
        }
        db.put('receipt:' + dream.id, dream.phase, { receipt: checked, stats })
        receipt = checked
        return { received: true, pending: db.rows('draft:' + dream.id).length }
      }
      return stage(name, args)
    } catch (e) {
      rejected(e)
      throw e
    } finally {
      counter.elapsed += Math.max(0, clock() - started)
      counter.rejected += stats.rejected - rejections
    }
  }
  return {
    dynamicTools,
    onTool,
    commit,
    stats,
    get receipt() {
      return receipt
    },
  }
}
module.exports = { createTools, compactPage, privatePrompt }
