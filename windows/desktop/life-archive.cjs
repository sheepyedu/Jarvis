'use strict'
const { assert, dayKey } = require('./life-store.cjs')
const { usage } = require('./life-history.cjs')
const { save } = require('./connectors-transfer.cjs')
const reports = new Set(['weekly', 'monthly', 'daily'])
// The receipt points at the edition in force at commit. Never substitute the
// latest review when the selected edition is missing (or came from an old build).
function snapshot(db, run) {
  if (!reports.has(run.stage) || !run.report) return null
  const key = run.stage + ':' + run.report
  const past = run.version
    ? db.get('edition:' + key, String(run.version))
    : db
        .q("SELECT payload FROM objects WHERE kind=? AND json_extract(payload,'$.runId')=? LIMIT 1")
        .get('edition:' + key, run.id)
  const doc = run.version ? past : past ? JSON.parse(past.payload) : db.get('report', key)
  if (
    !doc ||
    doc.runId !== run.id ||
    doc.kind !== run.stage ||
    doc.key !== run.report ||
    (run.version && doc.version !== run.version)
  )
    return null
  return {
    kind: doc.kind,
    day: doc.key,
    version: doc.version,
    updated: doc.updated,
    body: doc.body,
    isPrivate: !!doc.isPrivate,
  }
}
function read(db, p) {
  assert(typeof p.id === 'string' && ['review', 'audit'].includes(p.kind), 'invalid_input')
  const run = db.get('run', p.id)
  assert(run, 'run_missing')
  if (p.kind === 'review') {
    const review = snapshot(db, run)
    assert(review, 'version_missing')
    return review
  }
  const t = (zh, en) => (p.english === true ? en : zh)
  const date = (n) => (Number.isFinite(n) ? new Date(n).toISOString() : '—')
  const count = (x) => (Number.isSafeInteger(x) && x >= 0 ? x : '—')
  const safe = (s) => (typeof s === 'string' && /^[a-z][a-z\d_]{0,63}$/.test(s) ? s : '—')
  const lines = [
    '# Jarvis · Dreaming ' + t('审计报告', 'audit'),
    '',
    t(
      '仅含过程统计，不含对话、正文、工具参数或凭据。时间为 UTC。',
      'Run statistics only. Chat, document text, tool arguments and credentials are excluded. Times are UTC.',
    ),
    '',
    '- ' + t('完成时间', 'Completed') + ' · ' + date(run.at),
    '- ' + t('阶段', 'Stage') + ' · ' + safe(run.stage),
    '- ' + t('时间范围', 'Window') + ' · ' + date(run.since) + ' → ' + date(run.until),
    '- ' + t('来源记录', 'Source records') + ' · ' + count(run.count),
    '- ' + t('接续前中断', 'Interruptions before recovery') + ' · ' + count(run.resumed),
    '- ' +
      t('新增 / 更新 / 跳过', 'Added / updated / skipped') +
      ' · ' +
      [run.created, run.updated, run.skipped].map((s) => count(s?.length)).join(' / '),
  ]
  if (run.version) lines.push('- ' + t('报告版本', 'Edition') + ' · ' + count(run.version))
  if (run.sections)
    lines.push(
      '- ' +
        t('沿用段落 / 总段落', 'Reused / total sections') +
        ' · ' +
        run.sections.filter((s) => s.reusedFrom).length +
        ' / ' +
        run.sections.length,
    )
  if (run.before && run.after)
    for (const [k, label] of [
      ['memory', t('记忆', 'Memories')],
      ['todo', t('待办', 'To-dos')],
    ])
      lines.push('- ' + label + ' · ' + count(run.before[k]) + ' → ' + count(run.after[k]))
  for (const [i, s] of (run.coverage || []).entries())
    lines.push('- ' + t('来源', 'Source') + ' ' + (i + 1) + ' · ' + safe(s.status) + ' · ' + count(s.count))
  for (const [index, phase] of (run.trace || []).entries()) {
    lines.push(
      '',
      '## ' + (index + 1) + ' · ' + safe(phase.stage),
      '',
      date(phase.at) +
        ' · ' +
        count(phase.elapsed) +
        ' ms · ' +
        t('查阅', 'Read') +
        ' ' +
        count(phase.inputs) +
        ' · ' +
        t('调用', 'Calls') +
        ' ' +
        count(phase.calls?.length) +
        ' · ' +
        t('拒绝', 'Rejected') +
        ' ' +
        count(phase.rejected),
    )
    const counters = usage(phase.usage)
    if (counters) lines.push('', ...Object.entries(counters).map(([key, n]) => '- ' + key + ' · ' + count(n)))
    if (phase.breakdown)
      lines.push(
        '',
        '| ' + t('工具 | 调用 | 拒绝', 'Tool | Calls | Rejected') + ' | ms |',
        '| --- | ---: | ---: | ---: |',
        ...Object.entries(phase.breakdown).map(
          ([tool, r]) =>
            '| ' +
            safe(tool) +
            ' | ' +
            count(r.calls) +
            ' | ' +
            count(r.rejected) +
            ' | ' +
            count(r.elapsed) +
            ' |',
        ),
      )
    if (phase.issues)
      for (const [label, n] of Object.entries(phase.issues)) lines.push('', safe(label) + ' × ' + count(n))
    if (phase.calls?.length)
      lines.push('', t('调用顺序', 'Call order'), '', phase.calls.map(safe).join(' → '))
  }
  return { body: lines.join('\n') + '\n', updated: run.at }
}
async function exportFile(db, p, options) {
  const doc = read(db, p)
  const audit = p.kind === 'audit'
  const filename =
    'Jarvis-' + dayKey(doc.updated) + '-' + (audit ? 'audit' : doc.kind + '-v' + doc.version + '-review')
  // Only trusted main-process options decide the destination. No paths from IPC.
  const output = await save(options, filename, audit ? 'md' : 'json', async (fd) => {
    await fd.writeFile(audit ? doc.body : JSON.stringify(doc, null, 2) + '\n')
    return { count: 1 }
  })
  return { saved: !!output }
}
module.exports = { read, exportFile }
