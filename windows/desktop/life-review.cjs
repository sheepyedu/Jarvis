'use strict'
const { savedRows } = require('./life-first.cjs')
const { assert, text, normalize, hash } = require('./life-store.cjs')

// Mirrors MemoryMatch.Key. Candidate scores are leads for an explicit vote,
// never authority to change a record.
const stopPairs = new Set(
  '项目 任务 使用 确认 需要 进行 完成 相关 工作 处理 测试 检查 整理 用户 资料 计划 一个 今天 查看 内容 问题 系统'.split(
    ' ',
  ),
)
const stopWords = new Set('the and for with this project task from todo work review test update'.split(' '))
function titleKey(value) {
  const chars = Array.from(value.normalize('NFKC').toLowerCase())
  const compact = chars
    .filter((c) => /[\p{L}\p{N}]/u.test(c))
    .slice(0, 240)
    .join('')
  if (Array.from(compact).length < 2) return null
  const pairs = new Set(),
    words = new Set(),
    numbers = new Set()
  const prefix = chars.slice(0, 400)
  for (const term of prefix.join('').match(/[a-z0-9]+/g) || []) {
    if (term.length > 2 && !stopWords.has(term)) words.add(term)
    if (/\d/.test(term)) numbers.add(term)
  }
  let last = ''
  for (const c of prefix) {
    const letter = c.codePointAt(0) > 127 && /\p{L}/u.test(c)
    if (letter && last && !stopPairs.has(last + c)) pairs.add(last + c)
    last = letter ? c : ''
  }
  return { compact, pairs, words, numbers }
}
function common(a, b) {
  if (a.size > b.size) return common(b, a)
  let n = 0
  for (const k of a) if (b.has(k)) n++
  return n
}
function near(a, b) {
  if (a.length < 6 || Math.abs(a.length - b.length) > 1) return false
  // Swift CollectionDifference counts insertions and deletions. At most
  // two edits means a single deletion or one deletion on either side.
  function subsequence(shorter, longer) {
    let i = 0
    for (const c of longer) if (c === shorter[i]) i++
    return i === shorter.length
  }
  if (a.length !== b.length) return a.length < b.length ? subsequence(a, b) : subsequence(b, a)
  let i = 0
  while (i < a.length && a[i] === b[i]) i++
  return subsequence(a.slice(i + 1), b.slice(i)) || subsequence(b.slice(i + 1), a.slice(i))
}
function score(a, b) {
  if (a.compact === b.compact) return 100
  if (a.numbers.size && b.numbers.size && !common(a.numbers, b.numbers)) return 0
  const grams = common(a.pairs, b.pairs)
  let words = common(a.words, b.words)
  if (!words && grams >= 2) {
    for (const term of a.words) {
      if ([...b.words].some((other) => near(term, other))) {
        words = 1
        break
      }
    }
  }
  const overlap = grams + words
  const n = Math.max(1, Math.min(a.pairs.size + a.words.size, b.pairs.size + b.words.size))
  if (!(words && grams >= 2) && words < 3 && grams < 5) return 0
  if (100 * overlap < 46 * n) return 0
  return Math.min(99, 50 + Math.floor((40 * overlap) / n) + Math.min(9, overlap))
}
function domain(p) {
  return (
    p.memoryDomain ??
    (p.category === 'life' || (p.category === 'people' && p.isPrivate) ? 'personal' : 'work')
  )
}
function namespace(p) {
  return [p.category, domain(p), !!p.isPrivate].join('|')
}
function facts(card, newer = false) {
  const body = card.body || ''
  const prefix = Array.from(body.slice(0, 1024)).slice(0, 512).join('')
  const sample = normalize(prefix).replace(/^[。.! ]+|[。.! ]+$/gu, '')
  return {
    newer,
    body: Array.from(sample).length >= 20 ? hash(body.normalize('NFC')) : null,
    names: [card.title, ...(card.formerNames || []).slice(0, 7)].map(titleKey).filter(Boolean),
    refs: new Set(card.evidence || []),
  }
}
function clue(left, right) {
  if (left.body && left.body === right.body) return 'body'
  for (const a of left.names)
    for (const b of right.names) {
      if (score(left.newer ? a : b, left.newer ? b : a) >= 75)
        return a === left.names[0] && b === right.names[0] && a.compact === b.compact ? 'title' : 'alias'
    }
  return common(left.refs, right.refs) >= 2 ? 'ref' : null
}
function paired(db) {
  return new Set(
    db
      .rows('todo')
      .map((row) => row.memoryId)
      .filter(Boolean),
  )
}
const draftId = (id) => id.startsWith('draft:')
const pairKey = (a, b) => hash(a + '|' + b).slice(0, 24)
const revision = (id, card) => (draftId(id) ? hash(JSON.stringify(card)) : card.version)

// Only look up postings that can reach a match. Two shared references,
// two shared bigrams or three shared words are required, so skipping the
// one (or two) busiest postings cannot suppress a valid match.
function candidateIndex(db, actions, saved) {
  const partitions = new Map(),
    ids = [],
    groups = []
  let total = 0
  function add(id, card, fresh) {
    if (!card || card.frozen) return
    const key = namespace(card)
    let index = partitions.get(key)
    if (!index) {
      index = new Map()
      partitions.set(key, index)
    }
    const item = facts(card, fresh)
    item.index = ids.length
    ids.push(id)
    const candidates = new Set(),
      keys = new Set()
    function tokens(prefix, values, minimum = 1) {
      if (values.size < minimum) return
      const hits = []
      for (const value of values) {
        const token = prefix + value
        keys.add(token)
        if (fresh && index.has(token)) hits.push(index.get(token))
      }
      if (hits.length < minimum) return
      hits.sort((a, b) => a.length - b.length)
      for (let i = 0; i <= hits.length - minimum; i++) for (const row of hits[i]) candidates.add(row)
    }
    if (item.body) tokens('b:', new Set([item.body]))
    tokens('e:', item.refs, 2)
    // Before this audit a user may have changed one of two already
    // published cards. Keep that protected warning visible to existing
    // Windows clients. A single source never permits a merge.
    if (fresh && saved.has(id)) {
      const changed = saved.get(id) !== card.version
      for (const ref of item.refs) {
        for (const row of index.get((changed ? 'saved:' : 'changed:') + ref) || []) candidates.add(row)
        keys.add('saved:' + ref)
        if (changed) keys.add('changed:' + ref)
      }
    }
    for (const name of item.names) {
      tokens('t:', new Set([name.compact]))
      tokens('g:', name.pairs, 2)
      tokens('w:', name.words, 3)
    }
    if (candidates.size) {
      const matches = []
      for (const other of candidates) {
        const otherId = ids[other.index]
        if (
          clue(other, item) ||
          (saved.has(id) &&
            saved.has(otherId) &&
            (card.version !== saved.get(id) || other.changed) &&
            common(item.refs, other.refs))
        )
          matches.push(other.index)
      }
      if (matches.length) {
        matches.sort((a, b) => a - b)
        groups.push({ right: id, start: total, left: Uint32Array.from(matches) })
        total += matches.length
      }
    }
    item.changed = fresh && saved.has(id) && saved.get(id) !== card.version
    for (const token of keys) {
      const bucket = index.get(token)
      if (bucket) bucket.push(item)
      else index.set(token, [item])
    }
  }
  // Read one row at a time. The index holds normalized keys, not entire
  // card bodies. Newly saved cards can only be absorbed by an older card
  // or another reviewed new card, never the other way round.
  for (const { payload } of db.q("SELECT payload FROM objects WHERE kind='memory' ORDER BY id").iterate()) {
    const card = JSON.parse(payload)
    if (!saved.has(card.id)) add(card.id, card, false)
  }
  for (const id of [...saved.keys()].sort()) add(id, db.get('memory', id), true)
  for (const action of actions)
    if (action.tool === 'memory_create') add('draft:' + action.key, action.arguments, true)
  return { groups, ids, total }
}
function outline(id, card, protectedCard, refs) {
  const evidence = [...new Set([...refs, ...(card.evidence || [])])].slice(0, 10)
  return {
    id,
    title: card.title,
    category: card.category,
    memoryDomain: domain(card),
    body: (card.body || '').slice(0, 500),
    ...((card.body || '').length > 500 ? { clipped: true } : {}),
    isPrivate: !!card.isPrivate,
    protected: protectedCard,
    evidence,
  }
}
function mergeGroups(rows) {
  const groups = new Map(),
    owners = new Map()
  let bytes = 0
  for (const row of rows.values()) {
    const { left, right, action, reason, body } = row
    assert(left !== right && ['merge', 'separate', 'uncertain'].includes(action), 'invalid_decision')
    text(reason, true, 380)
    bytes += Buffer.byteLength(JSON.stringify({ left, right, action, reason }))
    if (action !== 'merge') continue
    assert(!row.protected, 'manual_record')
    assert(typeof body === 'string' && body.trim() && Array.from(body).length <= 15000, 'invalid_merge_body')
    let group = groups.get(left)
    if (!group) {
      group = { keep: left, body, rows: [] }
      groups.set(left, group)
      bytes += Buffer.byteLength(JSON.stringify(body))
    }
    assert(group.body === body, 'inconsistent_merge_body')
    assert((!owners.has(left) || owners.get(left) === left) && !owners.has(right), 'overlapping_merge')
    owners.set(left, left)
    owners.set(right, left)
    group.rows.push(row)
  }
  assert(bytes < 400000, 'decision_capacity')
  for (const { left, right, action } of rows.values()) {
    if (action === 'uncertain') assert(!owners.has(left) && !owners.has(right), 'conflicting_identity')
    if (action === 'separate')
      assert(!owners.has(left) || owners.get(left) !== owners.get(right), 'conflicting_identity')
  }
  return groups
}
function reviewPlan(db, job) {
  const draft = 'draft:' + job.id,
    table = 'decision:' + job.id,
    shown = new Map(),
    inspected = new Map(),
    partial = new Map()
  function inspect(id, card, offset = 0, end = null) {
    if (!card || card.frozen || card.clipped) return
    const version = revision(id, card)
    const prior = partial.get(id)
    if (offset && (prior?.version !== version || offset > prior.end)) return
    if (end == null) {
      inspected.set(id, version)
      partial.delete(id)
    } else partial.set(id, { version, end: Math.max(end, prior?.version === version ? prior.end : 0) })
  }
  function draftCard(id) {
    const row = db.get(draft, id.slice(6))
    if (row?.tool === 'memory_create') return row.arguments
  }
  let cached
  const stamp = () =>
    db.q('SELECT total_changes() n').get().n + '/' + db.q('PRAGMA data_version').get().data_version
  function context(actions = db.rows(draft).reverse()) {
    const saved = new Map(savedRows(db, job).map((row) => [row.id, row.version]))
    const pending = new Map(
      actions.filter((a) => a.tool === 'memory_create').map((a) => ['draft:' + a.key, a.arguments]),
    )
    const occupied = new Set(actions.flatMap((a) => a.ids))
    const linked = paired(db)
    const lookup = (id) => (draftId(id) ? pending.get(id) : db.get('memory', id))
    function protectedCard(id, row) {
      return (
        !draftId(id) &&
        (!row.dreamManaged ||
          row.pinned ||
          occupied.has(id) ||
          (saved.has(id) && saved.get(id) !== row.version))
      )
    }
    return { saved, actions, linked, lookup, protectedCard }
  }
  function page({ limit = 20, offset = 0 } = {}) {
    assert(
      Number.isSafeInteger(offset) && offset >= 0 && Number.isSafeInteger(limit) && limit > 0,
      'invalid_page',
    )
    const version = stamp()
    if (cached?.version !== version) {
      const ctx = context()
      const index = candidateIndex(db, ctx.actions, ctx.saved)
      cached = { version, ctx, index }
    }
    const {
      ctx,
      index: { groups, ids, total },
    } = cached
    const items = [],
      end = Math.min(total, offset + Math.min(limit, 20))
    for (const group of groups) {
      if (group.start >= end) break
      if (group.start + group.left.length <= offset) continue
      const right = group.right,
        b = ctx.lookup(right)
      for (let i = Math.max(0, offset - group.start); i < group.left.length && group.start + i < end; i++) {
        const left = ids[group.left[i]],
          a = ctx.lookup(left)
        assert(a && b && !a.frozen && !b.frozen && namespace(a) === namespace(b), 'write_conflict')
        const key = pairKey(left, right),
          prev = db.get(table, key) || db.get(table, pairKey(right, left))
        const x = facts(a, ctx.saved.has(left) || draftId(left)),
          y = facts(b, true)
        const refs = [...x.refs].filter((v) => y.refs.has(v))
        const lockedA = ctx.protectedCard(left, a),
          lockedB = ctx.protectedCard(right, b)
        const pair = {
          key,
          left,
          right,
          version: revision(left, a),
          rightVersion: revision(right, b),
          protected: lockedA || lockedB,
        }
        shown.set(key, pair)
        if ((a.body || '').length <= 500) inspect(left, a)
        if ((b.body || '').length <= 500) inspect(right, b)
        const blocked = pair.protected || (a.category === 'people' && !draftId(left)) || ctx.linked.has(right)
        items.push({
          key,
          clue: clue(x, y) || 'changed',
          left: outline(left, a, lockedA, refs),
          right: outline(right, b, lockedB, refs),
          decision: prev?.action,
          sharedEvidence: refs.length,
          ...(blocked ? { keep_separate: true } : {}),
        })
      }
    }
    return { items, offset, total, next: offset + items.length < total ? offset + items.length : null }
  }
  function checked(ctx, id, version) {
    const card = ctx.lookup(id)
    assert(card && !card.frozen, 'write_conflict')
    assert((draftId(id) && version == null) || revision(id, card) === version, 'write_conflict')
    return card
  }
  function validateGroup(ctx, group) {
    const { keep, rows } = group
    const first = checked(ctx, keep, rows[0].version),
      cards = [first]
    assert(!ctx.protectedCard(keep, first), 'manual_record')
    for (const row of rows) {
      const id = row.right,
        card = checked(ctx, id, row.rightVersion)
      assert(row.version === rows[0].version, 'write_conflict')
      assert(!draftId(keep) || draftId(id), 'invalid_merge')
      assert(draftId(id) || ctx.saved.has(id), 'manual_record')
      assert(!ctx.protectedCard(id, card), 'manual_record')
      assert(namespace(first) === namespace(card), 'privacy_locked')
      assert(!ctx.linked.has(id), 'linked_reminder')
      // The original Windows workflow allows an explicit vote to coalesce
      // two unsaved person drafts. Never consume a published contact.
      assert(first.category !== 'people' || (draftId(keep) && draftId(id)), 'protected_person')
      cards.push(card)
    }
    const tasks = first.category === 'tasks'
    if (tasks || first.category === 'projects') {
      const done = tasks ? 4 : 3
      const closed = (c) => (c.state ?? 0) >= done
      assert(
        cards.every((c) => closed(c) === closed(first)),
        'incompatible_state',
      )
    }
    if (tasks) {
      const deadlines = new Set(cards.map(deadline).filter((v) => v != null))
      const projects = new Set()
      for (const card of cards)
        for (const id of card.links || []) if (db.get('memory', id)?.category === 'projects') projects.add(id)
      assert(deadlines.size <= 1 && projects.size <= 1, 'incompatible_task')
    }
    // A combined field must fit the same bound used by db.memory. Catch
    // this before recording a vote that could never be committed.
    combinedFields(cards)
    return cards
  }
  function decide({ decisions }, protect) {
    assert(Array.isArray(decisions) && decisions.length > 0, 'invalid_decision')
    return db.atomic(() => {
      const unchanged = cached?.version === stamp()
      const ctx = context(),
        all = new Map(db.rows(table).map((row) => [row.key, row]))
      const results = []
      let saved = 0
      for (const [index, input] of decisions.entries()) {
        let row
        try {
          assert(
            input &&
              typeof input === 'object' &&
              !Array.isArray(input) &&
              Object.keys(input).every((k) =>
                ['key', 'left', 'right', 'action', 'reason', 'body'].includes(k),
              ),
            'invalid_decision',
          )
          let pair = shown.get(input.key)
          if (input.key == null) {
            const { left, right } = input
            assert(left !== right && inspected.has(left) && inspected.has(right), 'review_pair_first')
            const version = inspected.get(left),
              rightVersion = inspected.get(right)
            const a = checked(ctx, left, version),
              b = checked(ctx, right, rightVersion)
            assert(namespace(a) === namespace(b), 'privacy_locked')
            pair = {
              key: pairKey(left, right),
              left,
              right,
              version,
              rightVersion,
              protected: ctx.protectedCard(left, a) || ctx.protectedCard(right, b),
            }
          } else assert(input.left == null && input.right == null, 'invalid_decision')
          assert(pair, 'review_pair_first')
          const action = input.action
          assert(['merge', 'separate', 'uncertain'].includes(action), 'invalid_decision')
          const reason = text(input.reason, true, 380)
          const body = action === 'merge' ? text(input.body, true, 30000) : null
          protect({ reason, body })
          checked(ctx, pair.left, pair.version)
          checked(ctx, pair.right, pair.rightVersion)
          if (action === 'merge')
            assert(
              inspected.get(pair.left) === pair.version && inspected.get(pair.right) === pair.rightVersion,
              'read_full_memory',
            )
          row = { ...pair, action, reason, body }
          const trial = new Map(all).set(pair.key, row)
          trial.delete(pairKey(pair.right, pair.left))
          const groups = mergeGroups(trial)
          if (action === 'merge') validateGroup(ctx, groups.get(pair.left))
        } catch (error) {
          if (decisions.length === 1 || !/^[a-z_]+$/.test(error.code || '')) throw error
          results.push({ index, status: 'fix', error: error.code })
          continue
        }
        const reverse = pairKey(row.right, row.left)
        if (all.delete(reverse)) db.remove(table, reverse)
        if (JSON.stringify(all.get(row.key)) !== JSON.stringify(row)) db.put(table, row.key, row)
        all.set(row.key, row)
        results.push({ index, status: 'staged' })
        saved++
      }
      if (unchanged) cached.version = stamp()
      return { saved, decided: all.size, committed: false, results }
    })
  }
  function discard(keys) {
    const affected = new Set(keys.map((k) => 'draft:' + k))
    db.atomic(() => {
      for (const row of db.rows(table))
        if (affected.has(row.left) || affected.has(row.right)) db.remove(table, row.key)
      for (const key of keys) db.remove(draft, key)
    })
    shown.clear()
    for (const id of affected) {
      inspected.delete(id)
      partial.delete(id)
    }
    cached = null
  }
  function resolve(actions) {
    if (job.stage === 'initial') assert(!actions.some((a) => a.tool === 'memory_merge'), 'review_pair_first')
    const counts = { merge: 0, separate: 0, uncertain: 0 },
      savedMerges = []
    const rows = new Map(db.rows(table).map((row) => [row.key, row]))
    if (!rows.size) return { actions, counts, savedMerges }
    const groups = mergeGroups(rows),
      ctx = context(actions)
    const staged = new Map(actions.map((a) => ['draft:' + a.key, { ...a }]))
    const redirects = new Map()
    for (const row of rows.values()) {
      counts[row.action]++
      assert(row.key === pairKey(row.left, row.right), 'invalid_decision')
    }
    for (const group of groups.values()) {
      const cards = validateGroup(ctx, group)
      const { keep, body } = group,
        first = cards[0]
      const ids = group.rows.map((row) => row.right),
        drops = ids.filter((id) => !draftId(id))
      const aliases = [...new Set(cards.flatMap((c) => [c.title, ...(c.formerNames || [])]))]
        .filter((n) => n !== first.title)
        .sort()
      const importance = Math.max(...cards.map((card) => card.importance ?? 2))
      const due = first.category === 'tasks' ? cards.map(deadline).find((d) => d != null) : undefined
      if (drops.length) {
        assert(!draftId(keep), 'invalid_merge')
        savedMerges.push({ keep, drops, body, aliases, importance, due })
        for (const id of drops) redirects.set(id, keep)
      }
      const drafts = ids.filter(draftId)
      if (!drafts.length) continue
      const target = draftId(keep) ? keep : drafts[0]
      const action = staged.get(target)
      assert(action?.tool === 'memory_create', 'write_conflict')
      const fields = combinedFields(cards)
      const links = [...new Set(cards.flatMap((c) => c.links || []))].filter(
        (id) => id !== keep && !ids.includes(id),
      )
      // Only draft citations belong in this run's evidence check. The
      // library retains prior receipts and db.merge combines stored proofs.
      const incoming = [...(draftId(keep) ? [keep] : []), ...drafts]
      const evidence = [...new Set(incoming.flatMap((id) => ctx.lookup(id).evidence || []))]
      const combined = { body, fields, links, evidence, importance, ...(due != null ? { due } : {}) }
      if (draftId(keep)) action.arguments = { ...first, ...combined }
      else {
        action.arguments = { id: keep, ...combined }
        action.tool = 'memory_update'
        action.ids = [keep]
        action.versions = [first.version]
      }
      action.reviewNames = aliases
      for (const id of drafts) if (id !== target) staged.delete(id)
    }
    if (redirects.size)
      for (const action of staged.values()) {
        const { links, id } = action.arguments
        if (links)
          action.arguments = {
            ...action.arguments,
            links: [...new Set(links.map((k) => redirects.get(k) || k))].filter((k) => k !== id),
          }
      }
    return { actions: [...staged.values()], counts, savedMerges }
  }
  function applySaved(groups) {
    const updated = []
    for (const { keep, drops, body, aliases, importance, due } of groups) {
      let row
      for (const drop of drops) row = db.merge({ keep, drop, body }, 'dream')
      if (due != null && row.deadline == null) row = db.memory({ id: keep, due }, 'dream')
      db.put('memory', keep, { ...row, importance, formerNames: aliases })
      updated.push(keep)
    }
    return updated
  }
  return { page, decide, discard, resolve, applySaved, inspect, draftCard }
}
function deadline(card) {
  const value = card.deadline ?? card.due
  return typeof value === 'string' ? Date.parse(value) : value
}
function combinedFields(cards) {
  const fields = Object.create(null)
  for (const card of cards)
    for (const [key, value] of Object.entries(card.fields || {})) {
      if (!fields[key]) fields[key] = value
      else if (fields[key] !== value) fields[key] += '\n' + value
      assert(fields[key].length <= 8000, 'invalid_fields')
    }
  return fields
}
module.exports = { reviewPlan }
