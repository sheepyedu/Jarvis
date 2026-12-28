'use strict'
const fs = require('node:fs')
const { join } = require('node:path')
const { DatabaseSync } = require('node:sqlite')
const { assert, text, day, dayKey, localDay, normalize } = require('./life-store.cjs')

const CONTACT_SOURCES = Object.freeze([
  'wechat',
  'wechat-export',
  'feishu',
  'messages',
  'imessage',
  'whatsapp',
  'email',
  'gmail',
  'mail',
  'imap',
  'eml',
  'wecom',
])
const SOURCE_LABELS = Object.freeze({
  wechat: ['微信', 'WeChat'],
  'wechat-export': ['微信导入', 'WeChat Export'],
  feishu: ['飞书', 'Feishu'],
  messages: ['信息', 'Messages'],
  imessage: ['信息', 'Messages'],
  whatsapp: ['WhatsApp', 'WhatsApp'],
  email: ['邮件', 'Email'],
  gmail: ['Gmail', 'Gmail'],
  mail: ['邮件', 'Email'],
  imap: ['邮件', 'Email'],
  eml: ['邮件', 'Email'],
  wecom: ['企业微信', 'WeCom'],
})

const edge = 192
function encodePhoto(pixels, image) {
  // Accept only a cropped, opaque bitmap. No encoded source file, metadata,
  // URL or path is ever opened by the main process.
  assert(typeof pixels === 'string' && pixels.length === ((edge * edge * 4) / 3) * 4, 'invalid_portrait')
  const data = Buffer.from(pixels, 'base64')
  assert(data.length === edge * edge * 4, 'invalid_portrait')
  for (let i = 0; i < data.length; i += 4) {
    assert(data[i + 3] === 255, 'invalid_portrait')
    const red = data[i]
    data[i] = data[i + 2]
    data[i + 2] = red
  }
  try {
    const native = image || require('electron').nativeImage
    const bitmap = native.createFromBitmap(data, { width: edge, height: edge, scaleFactor: 1 })
    for (const quality of [86, 74, 60]) {
      const jpeg = bitmap.toJPEG(quality)
      if (
        jpeg.length > 4 &&
        jpeg.length <= 65536 &&
        jpeg.readUInt16BE() === 0xffd8 &&
        jpeg.readUInt16BE(jpeg.length - 2) === 0xffd9
      )
        return jpeg
    }
  } catch {}
  throw Error('invalid_portrait')
}

function mergeProfile(sql, keep, drop) {
  if (!sql.prepare("SELECT 1 FROM sqlite_master WHERE name='people_profiles'").get()) return
  const get = sql.prepare('SELECT heat,photo FROM people_profiles WHERE memory=?')
  const right = get.get(drop)
  if (!right) return
  const left = get.get(keep)
  if (left?.photo && right.photo) assert(Buffer.from(left.photo).equals(right.photo), 'different_portraits')
  sql
    .prepare('INSERT OR REPLACE INTO people_profiles VALUES(?,?,?)')
    .run(keep, left?.heat ?? right.heat, left?.photo ?? right.photo)
}

function cleanAlias(raw) {
  if (!raw || typeof raw !== 'string') return ''
  return normalize(raw.split(/\s*(?:[|｜]|·\s|\s[-—]\s|[（(【])\s*/u)[0] || raw)
}

function personTokens(card) {
  const out = new Set()
  const add = (val) => {
    if (!val || typeof val !== 'string') return
    const norm = normalize(val)
    if (norm) out.add(norm)
    const cleaned = cleanAlias(val)
    if (cleaned) out.add(cleaned)
  }
  add(card.title)
  for (const former of card.formerNames || []) add(former)
  for (const [k, v] of Object.entries(card.fields || {})) {
    if (typeof v !== 'string') continue
    if (/email|mail|邮箱|alias|别名|昵称|微信|wechat/i.test(k)) {
      for (const piece of v.split(/[,，;；/\n]+/)) add(piece)
    } else if (v.includes('@')) {
      const match = v.match(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/)
      if (match) add(match[0])
    }
  }
  return [...out]
}

function matchCandidateText(value, tokenMap) {
  if (!value || typeof value !== 'string') return null
  const norm = normalize(value)
  if (norm && tokenMap.has(norm)) return tokenMap.get(norm)
  const cleaned = cleanAlias(value)
  if (cleaned && tokenMap.has(cleaned)) return tokenMap.get(cleaned)
  // Handle common email header format "Name <user@example.com>" or chat titles like "微信 · Name"
  const emailMatch = value.match(/<([^>\s]+@[^>\s]+)>/)
  if (emailMatch) {
    const emailNorm = normalize(emailMatch[1])
    if (tokenMap.has(emailNorm)) return tokenMap.get(emailNorm)
  }
  const stripped = normalize(value.replace(/^(?:与|和|wechat|微信|feishu|飞书|chat with)\s*[:：·\-]?\s*/i, ''))
  if (stripped && tokenMap.has(stripped)) return tokenMap.get(stripped)
  return null
}

function readConnectorFrequency(root, connectors, tokenMap, since, until) {
  const file = root ? join(root, 'connector-store.sqlite3') : ''
  if (!file || !fs.existsSync(file)) return new Map()
  const byPersonSource = new Map()
  let sql
  try {
    sql = new DatabaseSync(file, { readOnly: true })
    sql.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN')
    const tables = new Set(
      sql
        .prepare("SELECT name FROM sqlite_master WHERE type='table'")
        .all()
        .map((r) => r.name),
    )
    if (!tables.has('accounts') || !tables.has('records')) return byPersonSource
    const activeAccounts = sql
      .prepare(
        `SELECT id,source,generation FROM accounts
         WHERE enabled=1 AND visible=1 AND synced>0 AND coalesce(error,'')=''
           AND source IN (SELECT value FROM json_each(?))`,
      )
      .all(JSON.stringify(CONTACT_SOURCES))
      .filter((a) => !connectors?.visibility || connectors.visibility([a.source]) !== 'closed')
    if (!activeAccounts.length) return byPersonSource
    const recordCols = new Set(sql.prepare('PRAGMA table_info(records)').all().map((c) => c.name))
    const hasActor = recordCols.has('actor')
    const hasTitle = recordCols.has('title')
    const hasDetail = recordCols.has('detail')
    const stmt = sql.prepare(
      `SELECT ts,
         ${hasTitle ? 'title' : "'' AS title"},
         ${hasActor ? 'actor' : "'' AS actor"},
         ${hasDetail ? "json_extract(detail,'$.meta.chat_name')" : 'NULL'} AS chat_name,
         ${hasDetail ? "json_extract(detail,'$.meta.actor')" : 'NULL'} AS meta_actor,
         ${hasDetail ? "json_extract(detail,'$.meta.sender')" : 'NULL'} AS meta_sender,
         ${hasDetail ? "json_extract(detail,'$.meta.chat_mode')" : 'NULL'} AS chat_mode,
         ${hasDetail ? "coalesce(json_extract(detail,'$.meta.type'),'')" : "''"} AS msg_type,
         ${hasDetail ? "coalesce(json_extract(detail,'$.meta.deleted'),0)" : '0'} AS is_deleted
       FROM records
       WHERE account=? AND generation=? AND ts BETWEEN ? AND ?`,
    )
    for (const acc of activeAccounts) {
      for (const row of stmt.iterate(acc.id, acc.generation, since, until)) {
        if (row.is_deleted || row.msg_type === 'system') continue
        if (row.chat_mode && row.chat_mode === 'group') continue
        const personId =
          matchCandidateText(row.actor, tokenMap) ||
          matchCandidateText(row.meta_actor, tokenMap) ||
          matchCandidateText(row.meta_sender, tokenMap) ||
          matchCandidateText(row.chat_name, tokenMap) ||
          matchCandidateText(row.title, tokenMap)
        if (!personId) continue
        const key = personId + '\0' + acc.source
        let bucket = byPersonSource.get(key)
        if (!bucket) {
          bucket = { personId, source: acc.source, total: 0, last: 0, days: Object.create(null) }
          byPersonSource.set(key, bucket)
        }
        bucket.total++
        if (row.ts > bucket.last) bucket.last = row.ts
        const dk = dayKey(row.ts)
        bucket.days[dk] = (bucket.days[dk] || 0) + 1
      }
    }
  } catch {
    return new Map()
  } finally {
    try {
      sql?.close()
    } catch {}
  }
  return byPersonSource
}

function createPeopleAnalytics({ db, root, now, connectors, agents, pruneRevoked }) {
  function buildTokenMap(targetCards, allPeople) {
    const counts = new Map()
    for (const card of allPeople) {
      for (const tok of personTokens(card)) {
        counts.set(tok, (counts.get(tok) || 0) + 1)
      }
    }
    const tokenMap = new Map()
    const singleMode = targetCards.length === 1
    for (const card of targetCards) {
      for (const tok of personTokens(card)) {
        // Avoid ambiguous name collisions in batch mode; in single-card lookup allow card's own tokens.
        if (singleMode || counts.get(tok) === 1) {
          tokenMap.set(tok, card.id)
        }
      }
    }
    return tokenMap
  }

  function frequency(p = {}) {
    pruneRevoked?.()
    const until = now()
    const today = dayKey(until)
    const since = localDay(today, -29)
    const allPeople = db.rows('memory').filter((m) => m.category === 'people' && !m.frozen)
    let targetCards
    if (p.id) {
      const card = db.get('memory', text(p.id, true))
      assert(card?.category === 'people', 'memory_missing')
      targetCards = [card]
    } else if (Array.isArray(p.ids) && p.ids.length) {
      const want = new Set(p.ids)
      targetCards = allPeople.filter((c) => want.has(c.id))
    } else {
      targetCards = allPeople
    }

    const heatMap = new Map()
    try {
      for (const r of db.q('SELECT memory,heat FROM people_profiles WHERE heat IS NOT NULL').all()) {
        heatMap.set(r.memory, r.heat)
      }
    } catch {}

    const tokenMap = buildTokenMap(targetCards, allPeople)
    const timelineStats = new Map()
    const allowedSources = CONTACT_SOURCES.filter(
      (s) => !connectors?.visibility || connectors.visibility([s]) !== 'closed',
    )
    if (tokenMap.size && allowedSources.length) {
      const rows = db
        .q(
          `SELECT source,at,actor,title FROM timeline
           WHERE at>=? AND at<=? AND source IN (SELECT value FROM json_each(?))
           ORDER BY at`,
        )
        .all(since, until, JSON.stringify(allowedSources))
      for (const row of rows) {
        const personId =
          matchCandidateText(row.actor, tokenMap) || matchCandidateText(row.title, tokenMap)
        if (!personId) continue
        const key = personId + '\0' + row.source
        let bucket = timelineStats.get(key)
        if (!bucket) {
          bucket = { personId, source: row.source, total: 0, last: 0, days: Object.create(null) }
          timelineStats.set(key, bucket)
        }
        bucket.total++
        if (row.at > bucket.last) bucket.last = row.at
        const dk = dayKey(row.at)
        bucket.days[dk] = (bucket.days[dk] || 0) + 1
      }
    }

    const connectorStats = tokenMap.size
      ? readConnectorFrequency(root, connectors, tokenMap, since, until)
      : new Map()

    // Merge timelineStats and connectorStats per (personId, source) without double-counting the same source.
    const mergedKeys = new Set([...timelineStats.keys(), ...connectorStats.keys()])
    const byPersonBuckets = new Map()
    for (const key of mergedKeys) {
      const a = timelineStats.get(key)
      const b = connectorStats.get(key)
      const chosen = !a ? b : !b ? a : b.total >= a.total ? b : a
      let list = byPersonBuckets.get(chosen.personId)
      if (!list) {
        list = []
        byPersonBuckets.set(chosen.personId, list)
      }
      list.push(chosen)
    }

    const dayKeys = Array.from({ length: 30 }, (_, i) => dayKey(localDay(today, i - 29)))
    const formatCard = (card) => {
      const buckets = byPersonBuckets.get(card.id) || []
      const bySource = {}
      const dayCounts = Object.create(null)
      let total = 0
      let last = null
      for (const b of buckets) {
        if (!b.total) continue
        bySource[b.source] = (bySource[b.source] || 0) + b.total
        total += b.total
        if (b.last && (!last || b.last > last)) last = b.last
        for (const [dk, n] of Object.entries(b.days)) {
          dayCounts[dk] = (dayCounts[dk] || 0) + n
        }
      }
      const days = dayKeys.map((k) => ({ key: k, n: dayCounts[k] || 0 }))
      const sparkline = days.map((d) => d.n)
      const heat = card.frozen ? null : (heatMap.get(card.id) ?? null)
      const sources = Object.keys(bySource)
      const source =
        heat != null
          ? 'manual'
          : sources.length === 0
            ? 'none'
            : sources.length === 1
              ? sources[0]
              : 'combined'
      return {
        id: card.id,
        windowDays: 30,
        total,
        last,
        bySource,
        days,
        sparkline,
        heat,
        source,
      }
    }

    if (p.id) return formatCard(targetCards[0])
    const byPerson = {}
    for (const card of targetCards) {
      byPerson[card.id] = formatCard(card)
    }
    return { windowDays: 30, byPerson }
  }

  async function summary(p = {}) {
    pruneRevoked?.()
    const card = db.get('memory', text(p.id, true))
    assert(card?.category === 'people', 'memory_missing')
    const english = p.english === true
    const freq = frequency({ id: card.id })
    const group = card.peopleGroup === 'family' ? 'family' : 'friends'
    const groupLabel = english ? (group === 'family' ? 'Family' : 'Friends') : group === 'family' ? '亲人' : '朋友'
    const role =
      card.fields?.['关系与角色'] || card.fields?.['Relationship & role'] || card.fields?.['0'] || ''

    const linkedSet = new Set(card.links || [])
    const allMem = db.rows('memory').filter((m) => m.id !== card.id && !m.frozen)
    const related = allMem.filter((m) => linkedSet.has(m.id) || (m.links || []).includes(card.id))
    const sharedProjects = related
      .filter((m) => m.category === 'projects')
      .map((m) => ({ id: m.id, title: m.title, state: m.state, updated: m.updated }))
    const sharedTasks = related
      .filter((m) => m.category === 'tasks')
      .map((m) => ({ id: m.id, title: m.title, state: m.state, deadline: m.deadline || null, updated: m.updated }))
    const relatedMemories = related
      .filter((m) => !['projects', 'tasks'].includes(m.category))
      .slice(0, 8)
      .map((m) => ({ id: m.id, title: m.title, category: m.category, updated: m.updated }))

    const sharedTaskIds = new Set(sharedTasks.map((t) => t.id))
    const normTitle = normalize(card.title)
    const openTodos = db
      .rows('todo')
      .filter(
        (t) =>
          !t.finished &&
          (!t.isPrivate || card.isPrivate) &&
          ((t.memoryId && sharedTaskIds.has(t.memoryId)) ||
            (normTitle && normalize(t.text || '').includes(normTitle))),
      )
      .slice(0, 6)
      .map((t) => ({ id: t.id, text: t.text, due: t.due || null, priority: t.priority }))

    const tokenMap = buildTokenMap([card], [card])
    const since = localDay(dayKey(now()), -29)
    const recentInteractions = []
    const allowedSources = CONTACT_SOURCES.filter(
      (s) => !connectors?.visibility || connectors.visibility([s]) !== 'closed',
    )
    if (allowedSources.length) {
      const rows = db
        .q(
          `SELECT source,at,actor,title FROM timeline
           WHERE at>=? AND at<=? AND source IN (SELECT value FROM json_each(?))
           ORDER BY at DESC LIMIT 400`,
        )
        .all(since, now(), JSON.stringify(allowedSources))
      for (const row of rows) {
        if (matchCandidateText(row.actor, tokenMap) || matchCandidateText(row.title, tokenMap)) {
          recentInteractions.push({
            at: row.at,
            source: row.source,
            title: String(row.title || '').slice(0, 120),
          })
          if (recentInteractions.length >= 5) break
        }
      }
    }

    const channelParts = Object.entries(freq.bySource)
      .sort((a, b) => b[1] - a[1])
      .map(([src, count]) => {
        const pair = SOURCE_LABELS[src]
        const label = pair ? pair[english ? 1 : 0] : src
        return english ? `${label} (${count})` : `${label} ${count} 次`
      })

    const highlights = []
    if (role) {
      highlights.push(english ? `${groupLabel} · ${role}` : `${groupLabel} · ${role}`)
    } else {
      highlights.push(english ? `Group: ${groupLabel}` : `分组：${groupLabel}`)
    }
    if (freq.total > 0) {
      highlights.push(
        english
          ? `${freq.total} interactions in the past 30 days via ${channelParts.join(', ')}.`
          : `近 30 天联系 ${freq.total} 次（${channelParts.join('、')}）。`,
      )
    } else if (freq.heat != null) {
      highlights.push(
        english
          ? `Manual closeness set to ${freq.heat}/100.`
          : `已手动设置关系距离（${freq.heat}/100）。`,
      )
    } else {
      highlights.push(
        english
          ? 'No recent 30-day messages recorded yet.'
          : '近 30 天暂无同步的联系记录。',
      )
    }
    if (sharedProjects.length || sharedTasks.length) {
      const parts = []
      if (sharedProjects.length)
        parts.push(
          english
            ? `${sharedProjects.length} shared project(s): ${sharedProjects
                .slice(0, 2)
                .map((x) => x.title)
                .join(', ')}`
            : `共同项目 ${sharedProjects.length} 个（${sharedProjects
                .slice(0, 2)
                .map((x) => x.title)
                .join('、')}）`,
        )
      if (sharedTasks.length)
        parts.push(
          english
            ? `${sharedTasks.length} linked task(s)`
            : `关联任务 ${sharedTasks.length} 项`,
        )
      highlights.push(parts.join(english ? '; ' : '，'))
    }
    if (openTodos.length) {
      highlights.push(
        english
          ? `${openTodos.length} open to-do(s) to follow up.`
          : `有 ${openTodos.length} 项未完成待办需跟进。`,
      )
    }

    const noteSnippet = String(card.body || '')
      .replace(/\s+/g, ' ')
      .trim()
      .slice(0, 140)
    let summaryText = english
      ? `${card.title}${role ? ` (${role})` : ''} is in your ${groupLabel} circle. ` +
        (freq.total > 0
          ? `You had ${freq.total} recent interactions over the past 30 days (${channelParts.join(', ')}). `
          : '') +
        (sharedProjects.length || sharedTasks.length
          ? `Linked to ${sharedProjects.length} project(s) and ${sharedTasks.length} task(s). `
          : '') +
        (noteSnippet || '')
      : `${card.title}${role ? `（${role}）` : ''}属于「${groupLabel}」分组。` +
        (freq.total > 0 ? `近 30 天共联系 ${freq.total} 次（${channelParts.join('、')}）。` : '') +
        (sharedProjects.length || sharedTasks.length
          ? `共同关联 ${sharedProjects.length} 个项目、${sharedTasks.length} 项任务。`
          : '') +
        (noteSnippet || '')
    summaryText = summaryText.trim()

    let mode = 'local'
    const cacheKey = card.id + ':' + (english ? 'en' : 'zh')
    const signature = [card.version, freq.total, sharedProjects.length, sharedTasks.length, openTodos.length].join(':')
    if (p.ai === true && agents?.run && !card.frozen) {
      const cached = !p.refresh ? db.get('people-summary', cacheKey) : null
      if (cached && cached.signature === signature && cached.summary) {
        summaryText = cached.summary
        mode = 'ai'
      } else {
        try {
          const facts = {
            name: card.title,
            group: groupLabel,
            role,
            note: noteSnippet,
            contacts30d: freq.total,
            channels: freq.bySource,
            sharedProjects: sharedProjects.slice(0, 4).map((x) => x.title),
            sharedTasks: sharedTasks.slice(0, 4).map((x) => x.title),
            openTodos: openTodos.slice(0, 4).map((x) => x.text),
          }
          const runId = 'people-summary-' + card.id
          const res = await agents.run(
            {
              id: runId,
              chatId: runId,
              agent: 'codex',
              access: 'read',
              isolate: true,
              prompt:
                'Summarize this relationship in 2 concise sentences based strictly on the provided facts:\n' +
                JSON.stringify(facts),
              system:
                'You are Jarvis. Write a concise relationship summary based only on the supplied JSON facts. Reply in ' +
                (english ? 'English' : 'Simplified Chinese') +
                '.',
            },
            () => {},
          )
          const generated = String(res?.text || '').trim().slice(0, 600)
          if (generated) {
            summaryText = generated
            mode = 'ai'
            db.put('people-summary', cacheKey, { signature, summary: generated, at: now() })
          }
        } catch {
          // Gracefully retain local structured summary if AI client is unavailable.
        }
      }
    }

    return {
      id: card.id,
      name: card.title,
      group,
      groupLabel,
      role,
      summary: summaryText,
      highlights,
      sharedProjects,
      sharedTasks,
      relatedMemories,
      openTodos,
      recentInteractions,
      frequency: freq,
      generatedAt: now(),
      mode,
    }
  }

  return { frequency, summary }
}

function createProfiles(db, image) {
  db.db.exec(`
    CREATE TABLE IF NOT EXISTS people_profiles(
      memory TEXT PRIMARY KEY NOT NULL,
      heat INTEGER CHECK(heat BETWEEN 0 AND 100),
      photo BLOB CHECK(length(photo)<=65536)
    );
    CREATE TEMP TRIGGER profile_unlink AFTER DELETE ON main.objects WHEN OLD.kind='memory'
    BEGIN DELETE FROM people_profiles WHERE memory=OLD.id; END;
    CREATE TEMP TRIGGER profile_category AFTER INSERT ON main.objects
    WHEN NEW.kind='memory' AND EXISTS(SELECT 1 FROM people_profiles WHERE memory=NEW.id)
      AND json_extract(NEW.payload,'$.category')!='people'
    BEGIN DELETE FROM people_profiles WHERE memory=NEW.id; END;`)
  function save(p) {
    assert(p.category === 'people' && (!p.id || Number.isSafeInteger(p.version)), 'write_conflict')
    if (p.id) assert(db.get('memory', p.id)?.version === p.version, 'write_conflict')
    const patchPhoto = p.portrait !== undefined
    const patchHeat = p.heatOverride !== undefined
    assert(
      !patchHeat ||
        p.heatOverride === null ||
        (Number.isInteger(p.heatOverride) && p.heatOverride >= 0 && p.heatOverride <= 100),
      'invalid_distance',
    )
    const photo = patchPhoto && p.portrait !== null ? encodePhoto(p.portrait, image) : null
    const card = db.memory(p)
    if (patchPhoto || patchHeat) {
      const current = db.q('SELECT heat,photo FROM people_profiles WHERE memory=?').get(card.id)
      const heat = patchHeat ? p.heatOverride : (current?.heat ?? null)
      const picture = patchPhoto ? photo : (current?.photo ?? null)
      if (heat === null && picture === null) db.q('DELETE FROM people_profiles WHERE memory=?').run(card.id)
      else db.q('INSERT OR REPLACE INTO people_profiles VALUES(?,?,?)').run(card.id, heat, picture)
    }
    return card
  }
  // Metadata is small even for large libraries. Photos travel only for a
  // bounded set of visible, version-matched cards in the local People view.
  // Start with sparse profiles. Starting with objects would parse the
  // entire memory library on each map refresh, even with no portraits.
  const visible = `
      FROM people_profiles p CROSS JOIN objects o ON o.kind='memory' AND o.id=p.memory
      WHERE json_extract(o.payload,'$.category')='people'
      AND NOT json_extract(o.payload,'$.frozen')`
  function profiles() {
    return Object.fromEntries(
      db
        .q(
          `
      SELECT p.memory,p.heat,p.photo IS NOT NULL hasPhoto,
        json_extract(o.payload,'$.version') version ${visible}`,
        )
        .all()
        .map((r) => [r.memory, { version: r.version, heat: r.heat, hasPhoto: !!r.hasPhoto }]),
    )
  }
  function portraits({ items }) {
    assert(
      Array.isArray(items) &&
        items.length <= 24 &&
        items.every((item) => typeof item?.id === 'string' && Number.isSafeInteger(item.version)),
      'invalid_page',
    )
    const get = db.q(`SELECT p.photo ${visible} AND p.memory=? AND json_extract(o.payload,'$.version')=?`)
    const data = {}
    for (const { id, version } of items) {
      const photo = get.get(id, version)?.photo
      if (photo) data[id] = 'data:image/jpeg;base64,' + Buffer.from(photo).toString('base64')
    }
    return data
  }
  return { 'memory.people.save': save, 'people.profiles': profiles, 'people.portraits': portraits }
}
module.exports = { createProfiles, createPeopleAnalytics, mergeProfile, encodePhoto, CONTACT_SOURCES }
