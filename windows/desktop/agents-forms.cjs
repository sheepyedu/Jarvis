'use strict'
const { randomUUID } = require('node:crypto')
const record = (v) => v !== null && typeof v === 'object' && !Array.isArray(v)
// Keep a machine-readable cause across CLI, chat and background scheduling.
// Only these safe labels and codes leave this boundary.
function providerFailure(raw) {
  const s = String(typeof raw === 'object' ? JSON.stringify(raw) : raw).slice(0, 16384)
  const make = (code, message) => Object.assign(Error(message), { code })
  if (/quota|usage[ _.\-]?limit|credits|余额|额度/i.test(s)) {
    const error = make('quota_exhausted', '额度不足，请在客户端检查用量后重试')
    // Only accept the provider's numeric reset field. Free-form diagnostics
    // may contain dates unrelated to a quota window.
    const payload = record(raw?.error) ? raw.error : raw
    const reset = payload?.resets_at ?? payload?.resetsAt
    if (Number.isSafeInteger(reset) && reset > 0) error.quotaResetAt = reset < 1e11 ? reset * 1000 : reset
    return error
  }
  if (/not installed|not found|command not recognized|未安装/i.test(s))
    return make('cli_unavailable', '未安装或找不到指定的程序或模型')
  if (/unauthorized|not.logged|authenticat|\b401\b|login|api.key|需要登录|未登录/i.test(s))
    return make('authorization', '尚未登录或登录已失效，请在对应客户端完成授权')
  if (
    /rate[ _.\-]?limit|\b(429|50[0234])\b|overloaded|busy|high demand|too many requests|service unavailable|server_error|bad gateway|gateway timeout|服务繁忙|频率限制/i.test(
      s,
    )
  )
    return make('provider_busy', '服务繁忙或达到频率限制，请稍后重试')
  if (/permission denied|forbidden|denied|not.allowed|eacces|\b403\b/i.test(s))
    return make('permission_denied', '权限不足，请检查当前访问范围和工作目录')
  if (/host key|fingerprint|verification failed/i.test(s))
    return make('host_identity', 'SSH 主机身份尚未核实或已更改，请检查 known_hosts')
  if (
    /ENET|EAI_AGAIN|ENOTFOUND|ECONN|ETIME|EPIPE|connection|timeout|timed out|network|网络|offline|disconnected|failed to connect|dns error|error sending request|streamDisconnected|连接已断开|连接已关闭/i.test(
      s,
    )
  )
    return make('provider_offline', '网络连接异常，请核对任务进展后再重试')
  if (/model|reasoning_effort|provider/i.test(s))
    return make('provider_error', '当前客户端不支持所选模型或推理等级')
  if (/interrupt|cancel/i.test(s)) return make('cancelled', '任务已取消')
  return make('provider_error', '智能体执行失败，请检查客户端、权限和模型设置')
}
function briefError(raw) {
  return providerFailure(raw).message
}
function toQuestion(q, index) {
  if (!record(q) || typeof q.question !== 'string' || !q.question.trim()) throw Error('问题格式无效')
  const id = String(q.id ?? index),
    options = (q.options ?? []).map((v) => ({
      label: String(v.label ?? v.name ?? v),
      description: String(v.description ?? ''),
    }))
  if (
    !id.trim() ||
    ['__proto__', 'constructor', 'prototype'].includes(id) ||
    options.length > 150 ||
    options.some((v) => !v.label.trim()) ||
    new Set(options.map((x) => x.label)).size !== options.length
  )
    throw Error('问题选项无效')
  return {
    id,
    question: q.question,
    header: q.header || '',
    options,
    secret: q.isSecret === true || q.secret === true,
    multiple: q.multiSelect === true || q.multiple === true,
    allowsText: options.length === 0 || q.isOther === true,
  }
}
function formFrom(method, p) {
  if (method === 'item/tool/requestUserInput')
    return {
      rows: p.questions,
      reply: (values) => ({
        answers: Object.fromEntries(Object.entries(values).map(([k, v]) => [k, { answers: v }])),
      }),
      reject: { answers: {} },
    }
  if (method === 'claude' && p.tool_name === 'AskUserQuestion')
    return {
      rows: p.input?.questions?.map((q) => ({ ...q, id: q.question, isOther: true })),
      reply: (values) => ({
        behavior: 'allow',
        toolUseID: p.tool_use_id,
        updatedInput: {
          ...p.input,
          answers: Object.fromEntries(Object.entries(values).map(([k, v]) => [k, v.join(', ')])),
        },
      }),
      reject: { behavior: 'deny', message: 'User cancelled' },
    }
  if (method === 'session/request_permission' && p.toolCall?.toolCallId?.startsWith('interaction_')) {
    const key = p.toolCall.toolCallId
    return {
      rows: [{ id: key, question: p.toolCall.title, options: p.options }],
      reply: (values) => ({
        outcome: { outcome: 'selected', optionId: p.options.find((o) => o.name === values[key][0]).optionId },
      }),
      reject: { outcome: { outcome: 'cancelled' } },
    }
  }
  if (method === 'elicitation/create' && p.mode === 'form' && record(p.requestedSchema?.properties)) {
    const props = p.requestedSchema.properties,
      mapping = new Map()
    const rows = Object.entries(props).map(([id, v]) => {
      if (!['array', 'string', 'boolean'].includes(v.type)) throw Error('问题类型不受支持')
      const spec = v.items || v
      const choices =
        v.type === 'boolean'
          ? [
              { const: true, title: 'Yes' },
              { const: false, title: 'No' },
            ]
          : spec.oneOf || (spec.enum || []).map((x) => ({ const: x }))
      const options = choices.map((x) => ({
        label: String(x.title ?? x.const),
        description: x.description || '',
      }))
      mapping.set(id, new Map(options.map((o, i) => [o.label, choices[i].const])))
      return { id, question: v.title || v.description || id, options, multiple: v.type === 'array' }
    })
    return {
      rows,
      reply: (values) => ({
        action: 'accept',
        content: Object.fromEntries(
          Object.entries(values).map(([k, list]) => {
            const v = list.map((x) => mapping.get(k).get(x) ?? x)
            return [k, props[k].type === 'array' ? v : v[0]]
          }),
        ),
      }),
      reject: { action: 'decline' },
    }
  }
  return null
}
function permissionForm(method, p, allow) {
  let yes, no, title
  if (method === 'session/request_permission') {
    const choice = p.options?.find((o) => o.kind === 'allow_once')
    title = p.toolCall?.title
    if (choice) yes = { outcome: { outcome: 'selected', optionId: choice.optionId } }
    no = { outcome: { outcome: 'cancelled' } }
  } else if (method === 'claude' && p.subtype === 'can_use_tool') {
    title = p.tool_name + ' ' + (p.input?.command || p.input?.file_path || '')
    yes = { behavior: 'allow', updatedInput: p.input, toolUseID: p.tool_use_id }
    no = { behavior: 'deny', message: 'Permission was not granted' }
  } else if (['item/commandExecution/requestApproval', 'item/fileChange/requestApproval'].includes(method)) {
    title = p.command || p.reason || method
    yes = { decision: 'accept' }
    no = { decision: 'decline' }
  } else return null
  return {
    approval: true,
    rows: [{ id: 'approval', question: String(title || method), options: ['允许一次', '拒绝'] }],
    reply: (_, accepted) => (accepted && yes && allow ? yes : no),
    reject: no,
    blocked: !allow || !yes,
  }
}
class Questions {
  constructor(emit) {
    this.pending = new Map()
    this.emit = emit
  }
  ask(key, form, send) {
    if (!form || form.blocked) {
      send(form?.reject)
      return
    }
    const questions = form.rows.map(toQuestion)
    if (
      !questions.length ||
      questions.length > 40 ||
      new Set(questions.map((q) => q.id)).size !== questions.length ||
      this.pending.has(key)
    )
      throw Error('无效或重复的用户问题')
    const requestId = randomUUID()
    this.pending.set(key, { requestId, questions, send, form })
    if (this.pending.size === 1) this.showNext()
  }
  showNext() {
    const next = this.pending.values().next().value
    if (!next) return
    const { questions, requestId, form } = next
    this.emit({
      type: 'question',
      requestId,
      text: questions[0].question,
      questions,
      approval: !!form.approval,
    })
  }
  answer({ requestId, answers, accept }) {
    for (const [key, item] of this.pending) {
      if (item.requestId !== requestId) return false
      let result = item.form.reject
      if (item.form.approval) {
        if (typeof accept !== 'boolean') throw Error('需要明确的批准或拒绝')
        result = item.form.reply({}, accept)
      } else if (accept !== false) {
        if (!record(answers)) throw Error('请填写回答')
        const all = Object.create(null)
        for (const q of item.questions) {
          const v = Object.hasOwn(answers, q.id) ? answers[q.id] : null
          const values = Array.isArray(v) ? v : [v]
          if (
            !values.length ||
            (!q.multiple && values.length !== 1) ||
            values.some(
              (s) =>
                typeof s !== 'string' ||
                !s.trim() ||
                (!q.allowsText && !q.options.some((o) => o.label === s)),
            )
          )
            throw Error('请完整填写回答')
          all[q.id] = values
        }
        result = item.form.reply(all)
      }
      this.pending.delete(key)
      item.send(result)
      this.showNext()
      return true
    }
    return false
  }
  remove(key) {
    const item = this.pending.get(key)
    if (!item) return
    const visible = this.pending.keys().next().value === key
    this.pending.delete(key)
    if (visible) {
      this.emit({ type: 'questionClosed', requestId: item.requestId })
      this.showNext()
    }
  }
  clear() {
    const current = this.pending.values().next().value
    this.pending.clear()
    if (current) this.emit({ type: 'questionClosed', requestId: current.requestId })
  }
}

function dshModel(config, model) {
  const row = config.find((x) => x.id === 'model' || x.category === 'model')
  const options = (row?.options || []).flatMap((x) => x.options || [x])
  const matches = []
  for (const { value } of options) {
    if (value === model) return value
    let pair
    try {
      pair = JSON.parse(value)
    } catch {
      continue
    }
    if (!Array.isArray(pair) || pair.length !== 2 || !pair.every((s) => typeof s === 'string' && s)) continue
    if (pair.join('/') === model) return value
    if (pair[1] === model) matches.push(value)
  }
  return matches.length === 1 ? matches[0] : null
}
module.exports = { Questions, formFrom, permissionForm, briefError, providerFailure, record, dshModel }
