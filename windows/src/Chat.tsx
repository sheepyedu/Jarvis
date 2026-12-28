import { DesktopUI, desktopChoice } from './DesktopUI'
import { draftContext, forgetDraft, pendingFor, stageDraft } from './DraftHandoff'
import React, {
  memo,
  useCallback,
  useState,
  useRef,
  useEffect,
  useLayoutEffect,
  useMemo,
  lazy,
  Suspense,
} from 'react'
import { Virtuoso } from 'react-virtuoso'
import {
  Archive,
  ArrowUp,
  ArrowDown,
  ArrowUpRightFromSquare,
  AlertTriangle,
  Bell,
  BookMarked,
  Bookmark,
  Check,
  CheckCircle,
  CheckCircle2,
  ChevronDown,
  ChevronUp,
  Search,
  ChevronRight,
  CheckSquare,
  Copy,
  CornerDownRight,
  Download,
  FileText,
  Folder,
  FolderOpen,
  GitFork,
  Globe,
  GripVertical,
  Info,
  Layers,
  Link,
  Loader2,
  Lock,
  Maximize,
  ClipboardList,
  Gauge,
  LockOpen,
  ShieldCheck,
  Brain,
  Paperclip,
  Pencil,
  Zap,
  MessageCircle,
  Mic,
  Monitor,
  MoreHorizontal,
  Network,
  Pause,
  Play,
  Plus,
  RotateCw,
  Send,
  Server,
  Settings2,
  Sparkles,
  Square,
  SquarePen,
  SquareTerminal,
  Target,
  TerminalSquare,
  Undo,
  Users,
  X,
  XCircle,
} from 'lucide-react'
import { useView, useApp, Logo, Modal, Ask, Seg } from './Shared'
import { call, on, run, toast, basename, navigate, labels, hostLabel, confirmTerminal } from './api'
import { MemoryChooser } from './MemoryChooser'
import {
  CommandPanel,
  WorkspacePicker,
  useInlineMention,
  ScheduleEditorModal,
  SessionScheduleBar,
  ModelPickerModal,
  normalizeModelCatalog,
  supportsFastTier,
  effortLabel,
} from './CommandPanel'
import {
  parseCommand,
  unavailable,
  timerDraft,
  useCommands,
  terminalCommand,
  nativeCommand,
} from './Commands'
import { VoiceRibbonBar, useVoiceDock } from './Voice'
import { Rich, Attachment } from './Render'
import './Conversation.css'
const Terminal = lazy(() => import('./Terminal'))
const draftFlushers = new Map<string, () => Promise<any>>()
export async function flushDraft(id?: string) {
  if (id) {
    await draftFlushers.get(id)?.()
    return
  }
  await Promise.all([...draftFlushers.values()].map((fn) => fn()))
}
function clipboardImages(data: DataTransfer | null): File[] {
  if (!data) return []
  const found: File[] = []
  if (data.items?.length) {
    for (const item of Array.from(data.items)) {
      if (item.kind === 'file' && item.type.startsWith('image/')) {
        const f = item.getAsFile()
        if (f) found.push(f)
      }
    }
  }
  if (!found.length && data.files?.length) {
    for (const f of Array.from(data.files)) {
      if (f.type.startsWith('image/')) found.push(f)
    }
  }
  return found
}
function readBase64(file: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => {
      const result = String(reader.result || '')
      const comma = result.indexOf(',')
      resolve(comma >= 0 ? result.slice(comma + 1) : result)
    }
    reader.onerror = () => reject(reader.error || new Error('Failed to read clipboard image'))
    reader.readAsDataURL(file)
  })
}
function statusText(status: string, t) {
  const states = {
    active: t('进行中', 'Active'),
    usageLimited: t('已达用量上限', 'Usage limit reached'),
    budgetLimited: t('已达预算上限', 'Budget limit reached'),
    running: t('执行中', 'Running'),
    in_progress: t('执行中', 'In progress'),
    blocked: t('需处理', 'Blocked'),
    paused: t('已暂停', 'Paused'),
    complete: t('已完成', 'Complete'),
    completed: t('已完成', 'Completed'),
    failed: t('失败', 'Failed'),
    cancelled: t('已取消', 'Cancelled'),
    canceled: t('已取消', 'Cancelled'),
    pending: t('等待中', 'Pending'),
    started: t('已开始', 'Started'),
    success: t('成功', 'Success'),
  }
  return states[status] || status
}
function toolDisplayName(rawName: string | undefined, t: (zh: string, en: string) => string) {
  if (!rawName) return t('调用工具', 'Tool')
  const cleaned = String(rawName).replace(/^mcp__[^_]+__/, '').trim()
  const key = cleaned.toLowerCase()
  const dict: Record<string, [string, string]> = {
    read: ['读取文件', 'Read file'],
    read_file: ['读取文件', 'Read file'],
    file_read: ['读取文件', 'Read file'],
    view_file: ['读取文件', 'Read file'],
    edit: ['修改代码', 'Edit code'],
    edit_file: ['修改代码', 'Edit code'],
    write: ['写入文件', 'Write file'],
    write_file: ['写入文件', 'Write file'],
    file_change: ['修改代码', 'File changes'],
    filechange: ['修改代码', 'File changes'],
    apply_patch: ['应用补丁', 'Apply patch'],
    patch: ['修改代码', 'Patch file'],
    bash: ['运行命令', 'Run command'],
    command_execution: ['运行命令', 'Run command'],
    commandexecution: ['运行命令', 'Run command'],
    run_command: ['运行命令', 'Run command'],
    shell: ['运行命令', 'Run command'],
    execute: ['运行命令', 'Run command'],
    terminal: ['运行命令', 'Run command'],
    grep: ['搜索代码', 'Search code'],
    grep_search: ['搜索代码', 'Search code'],
    glob: ['查找文件', 'Find files'],
    find_by_name: ['查找文件', 'Find files'],
    file_search: ['搜索文件', 'Search files'],
    search: ['搜索文件', 'Search files'],
    web_search: ['联网搜索', 'Web search'],
    websearch: ['联网搜索', 'Web search'],
    webfetch: ['抓取网页', 'Fetch web page'],
    memory_catalog: ['记忆目录', 'Memory overview'],
    memory_search: ['搜索记忆', 'Search memory'],
    memory_lookup: ['搜索记忆', 'Search memory'],
    memory_get: ['查看记忆详情', 'Memory details'],
    memory_related: ['关联记忆', 'Related memories'],
    memory_create: ['新建记忆', 'Create memory'],
    memory_update: ['更新记忆', 'Update memory'],
    memory_merge: ['合并记忆', 'Merge memories'],
    memory_delete: ['删除记忆', 'Delete memory'],
    desktop_search: ['待办与复盘', 'Tasks & reviews'],
    todo_lookup: ['查看待办', 'Lookup to-dos'],
    todo_create: ['创建待办', 'Create to-do'],
    todo_update: ['更新待办', 'Update to-do'],
    database_search: ['搜索数据库', 'Database search'],
    evidence_search: ['核对来源', 'Check evidence'],
    board_read: ['读取公告板', 'Read board'],
    board_post: ['写入公告板', 'Post to board'],
    team_create: ['创建协作组', 'Create team'],
    work_team: ['管理协作组', 'Manage team'],
    team_members: ['查看协作成员', 'Team members'],
    work_targets: ['查看派发目标', 'Work targets'],
    work_dispatch: ['派发 Work 任务', 'Dispatch Work'],
    work_send: ['派发 Work 任务', 'Send to Work'],
    work_result: ['读取 Work 回执', 'Work result'],
    work_status: ['查看 Work 进度', 'Work status'],
    schedule_create: ['创建定时任务', 'Create schedule'],
    schedule_list: ['查看定时任务', 'List schedules'],
    schedule_propose: ['建议定时任务', 'Propose schedule'],
    review_generate: ['生成复盘', 'Generate review'],
    review_status: ['复盘进度', 'Review status'],
    dream_first: ['首次整理', 'Initial organization'],
    dream_status: ['整理进度', 'Dreaming status'],
    imageview: ['查看图片', 'View image'],
    imagegeneration: ['生成图片', 'Generate image'],
    collabagenttoolcall: ['子智能体协作', 'Subagent'],
    askuserquestion: ['等待确认', 'Ask question'],
  }
  const hit = dict[key]
  return hit ? t(hit[0], hit[1]) : cleaned
}

function scrubDetail(value: string) {
  const secret =
    /(?:bearer\s+|authorization|api[_ -]?key|password|passphrase|private[_ -]?key|(?:^|[_ -])(?:token|secret)[\s'":=]|sk-[a-z0-9_-]{8,}|gh[pousr]_|:\/\/[^/\s]+:[^/\s]+@)/i
  return value
    .slice(0, 6000)
    .split('\n')
    .slice(0, 80)
    .map((line) => (secret.test(line) ? '••••' : line.slice(0, 1000)))
    .join('\n')
}

function formatDuration(ms: number, t: (zh: string, en: string) => string) {
  const sec = Math.max(0, Math.floor(ms / 1000))
  if (sec < 1) return t('不到 1 秒', '<1s')
  if (sec < 60) return t(`${sec} 秒`, `${sec}s`)
  return t(`${Math.floor(sec / 60)} 分 ${sec % 60} 秒`, `${Math.floor(sec / 60)}m ${sec % 60}s`)
}

function stepDetailText(s: any): string {
  const chunks: string[] = []
  const push = (label: string, val: any) => {
    if (val == null || val === '') return
    const text = typeof val === 'string' ? val : JSON.stringify(val, null, 2)
    if (text && text !== '{}' && text !== '[]') chunks.push(label ? `${label}: ${text}` : text)
  }
  if (s.command) push('$', s.command)
  if (s.path || s.file_path) push('path', s.path || s.file_path)
  if (s.diff) push('', s.diff)
  if (s.detail && s.detail !== s.name) push('', s.detail)
  if (s.args || s.input) push('args', s.args || s.input)
  if (s.output || s.result) push('output', s.output || s.result)
  if (s.error) push('error', s.error)
  return chunks.length ? scrubDetail(chunks.join('\n')) : ''
}

function ToolDetailInspector({ text, t }: { text: string; t: (zh: string, en: string) => string }) {
  const lines = text.split('\n')
  const isDiff =
    lines.some((l) => l.startsWith('@@ ')) ||
    (lines.some((l) => l.startsWith('+')) && lines.some((l) => l.startsWith('-')))
  const preview = lines[0]?.slice(0, 96) || t('执行详情', 'Execution details')
  return (
    <details className="j-tool-detail">
      <summary className="truncate">{preview}</summary>
      <div className="j-tool-detail-body">
        <div className="j-line end">
          <button
            type="button"
            className="j-flat"
            onClick={() =>
              navigator.clipboard
                .writeText(text)
                .then(() => toast(t('已复制详情', 'Details copied')))
                .catch(toast)
            }
          >
            <Copy size={12} />
            {t('复制详情', 'Copy')}
          </button>
        </div>
        <pre>
          {lines.map((line, idx) => (
            <span
              key={idx}
              className={
                isDiff
                  ? line.startsWith('+')
                    ? 'j-diff-add'
                    : line.startsWith('-')
                      ? 'j-diff-del'
                      : line.startsWith('@@')
                        ? 'j-diff-hunk'
                        : ''
                  : ''
              }
            >
              {line}
              {idx < lines.length - 1 ? '\n' : ''}
            </span>
          ))}
        </pre>
      </div>
    </details>
  )
}

const Progress = memo(
  function Progress({ steps, t, running = false, startedAt, endedAt, lastEventAt, hasReplyText = false }: any) {
    const [now, setNow] = useState(() => Date.now())
    useEffect(() => {
      if (!running) return
      setNow(Date.now())
      const id = window.setInterval(() => setNow(Date.now()), 1000)
      return () => window.clearInterval(id)
    }, [running])

    const lines: any[] = []
    let latestStepAt = startedAt || 0
    for (const s of steps || []) {
      const ts = s.endedAt || s.startedAt || s.at || 0
      if (ts > latestStepAt) latestStepAt = ts
      if (s.type === 'tool') {
        if (!Array.isArray(lines.at(-1))) lines.push([])
        lines.at(-1).push(s)
      } else lines.push(s)
    }

    const lastSignal = Math.max(lastEventAt || 0, latestStepAt || 0, startedAt || 0)
    const stallSeconds = running && lastSignal ? Math.floor((now - lastSignal) / 1000) : 0
    const elapsedMs = startedAt ? Math.max(0, (running ? now : endedAt || now) - startedAt) : 0
    const hasRetry = (steps || []).some((s: any) => s.type === 'retry')

    return (
      <>
        {lines.map((v, i) => {
          if (v.type === 'steer')
            return (
              <div key={i} className="j-steer">
                <small>{t('你补充了指令', 'Your follow-up')}</small>
                {v.userText || v.text}
              </div>
            )
          if (v.type === 'retry')
            return (
              <div key={i} className="j-progress j-stall-hint">
                <AlertTriangle size={14} />
                <span>{v.text || t('模型繁忙，正在自动重试…', 'Model busy, retrying automatically…')}</span>
              </div>
            )
          if (!Array.isArray(v))
            return (
              <div key={i} className="j-progress">
                {v.type === 'subagent' && <Users size={15} />} {v.text}
              </div>
            )
          const bad = v.filter((a: any) => a.status === 'failed').length
          const activeTool = running
            ? v.findLast((a: any) => a.status === 'running' || a.status === 'in_progress')
            : null
          const isLastGroup = i === lines.length - 1
          return (
            <details key={i} className="j-steps j-activity-card">
              <summary>
                {activeTool ? (
                  <Loader2 size={15} className="j-spin" />
                ) : (
                  <SquareTerminal size={15} />
                )}
                <span className="j-activity-title">
                  {activeTool
                    ? t('正在执行 · ', 'Running · ') + toolDisplayName(activeTool.name, t)
                    : t(`已调用 ${v.length} 次工具`, `${v.length} tool call${v.length === 1 ? '' : 's'}`)}
                  {bad ? ' · ' + bad + t(' 个失败', ' failed') : ''}
                </span>
                {isLastGroup && elapsedMs > 0 && (
                  <small className="j-activity-timer">{formatDuration(elapsedMs, t)}</small>
                )}
                <ChevronRight size={14} />
              </summary>
              <div className="j-activity-list">
                {v.map((s: any, j: number) => {
                  const detail = stepDetailText(s)
                  const friendly = toolDisplayName(s.name, t)
                  const showRaw = s.name && friendly !== s.name
                  const isRunningStep = s.status === 'running' || s.status === 'in_progress'
                  const isFailed = s.status === 'failed'
                  return (
                    <div key={s.id || j} className="j-tool-row">
                      <div className="j-line">
                        {isRunningStep ? (
                          <Loader2 size={13} className="j-spin j-tool-state running" />
                        ) : isFailed ? (
                          <XCircle size={13} className="j-tool-state failed" />
                        ) : (
                          <CheckCircle2 size={13} className="j-tool-state done" />
                        )}
                        <strong className="j-tool-name">{friendly}</strong>
                        {showRaw && <code className="j-tool-raw">{s.name}</code>}
                        <span className="grow" />
                        {typeof s.durationMs === 'number' && (
                          <small className="j-activity-timer">
                            {s.durationMs < 1000 ? `${s.durationMs} ms` : formatDuration(s.durationMs, t)}
                          </small>
                        )}
                        <small>{statusText(s.status, t)}</small>
                      </div>
                      {detail && <ToolDetailInspector text={detail} t={t} />}
                    </div>
                  )
                })}
              </div>
            </details>
          )
        })}
        {running && !hasReplyText && stallSeconds >= 20 && (
          <div className="j-stall-hint" data-qa="stall-hint" role="status">
            <AlertTriangle size={14} />
            <span>
              {hasRetry
                ? t(
                    `客户端正在自动重试，无需重复发送（已等待 ${stallSeconds} 秒）`,
                    `Client is retrying automatically (${stallSeconds}s elapsed)`,
                  )
                : t(
                    `执行时间较长，仍在等待响应…（已等待 ${stallSeconds} 秒）`,
                    `Taking longer than usual, still waiting for a response… (${stallSeconds}s)`,
                  )}
            </span>
          </div>
        )}
      </>
    )
  },
  (prev: any, next: any) => {
    if (
      prev.t !== next.t ||
      prev.running !== next.running ||
      prev.hasReplyText !== next.hasReplyText ||
      prev.lastEventAt !== next.lastEventAt ||
      prev.endedAt !== next.endedAt ||
      prev.steps?.length !== next.steps?.length
    )
      return false
    const a = prev.steps?.at(-1),
      b = next.steps?.at(-1)
    return (
      a?.type === b?.type &&
      a?.id === b?.id &&
      a?.text === b?.text &&
      a?.status === b?.status &&
      a?.name === b?.name &&
      a?.detail === b?.detail &&
      a?.diff === b?.diff &&
      a?.output === b?.output
    )
  },
)
// A virtualized row or a Work tab can unmount while a question is still pending.
// Keep only the option choices, never free text, secrets or approval responses.
const selections = new Map<string, { requestId: string; chosen: Record<string, string[]> }>()
export function trackChoices(turn: any) {
  const cached = selections.get(turn.id)
  if (cached && (!turn.running || cached.requestId !== turn.question?.requestId)) selections.delete(turn.id)
}
export function Question({ q, control, turnId }: any) {
  const { t } = useView()
  const [chosen, choose] = useState<Record<string, string[]>>(() => {
      const cache = turnId && selections.get(turnId)
      return cache && cache.requestId === q.requestId ? cache.chosen : {}
    }),
    [extra, write] = useState<Record<string, string>>({})
  const [waiting, wait] = useState(false)
  useLayoutEffect(() => {
    if (!turnId || q.approval) return
    const answers = Object.fromEntries(
      q.questions.filter((a) => !a.secret && Object.hasOwn(chosen, a.id)).map((a) => [a.id, chosen[a.id]]),
    )
    if (Object.keys(answers).length) selections.set(turnId, { requestId: q.requestId, chosen: answers })
    else selections.delete(turnId)
  }, [chosen, q.requestId, turnId])
  const selectedOptions = (id: string) => (Object.hasOwn(chosen, id) ? chosen[id] : [])
  const freeform = (id: string) => (Object.hasOwn(extra, id) ? extra[id] : '')
  const values = (id: string) => [
    ...selectedOptions(id),
    ...(freeform(id).trim() ? [freeform(id).trim()] : []),
  ]
  const missing = !q.approval && q.questions.some((a) => !values(a.id).length)
  async function send(accept: boolean) {
    if (waiting || (accept && missing)) return
    const answers = Object.fromEntries(q.questions.map((a) => [a.id, values(a.id)]))
    wait(true)
    try {
      if (await control('answer', { answers, requestId: q.requestId, accept })) selections.delete(turnId)
    } finally {
      wait(false)
    }
  }
  function select(a, label, checked) {
    if (!a.multiple) write((v) => ({ ...v, [a.id]: '' }))
    choose((v) => {
      const selected = new Set(Object.hasOwn(v, a.id) ? v[a.id] : [])
      if (checked) selected.add(label)
      else selected.delete(label)
      return { ...v, [a.id]: a.multiple ? [...selected] : [label] }
    })
  }
  return (
    <form
      className="j-question"
      onSubmit={(e) => {
        e.preventDefault()
        void send(true)
      }}
    >
      {q.questions.map((a) => (
        <section key={a.id}>
          {a.header && <small>{a.header}</small>}
          <strong style={{ display: 'block', whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
            {a.question}
          </strong>
          {!q.approval &&
            (a.options || []).map((o) => (
              <label key={o.label} className="j-line">
                <input
                  type={a.multiple ? 'checkbox' : 'radio'}
                  name={q.requestId + '-' + a.id}
                  disabled={waiting}
                  checked={selectedOptions(a.id).includes(o.label)}
                  onChange={(e) => select(a, o.label, e.target.checked)}
                />
                <span style={{ overflowWrap: 'anywhere' }}>{o.label}</span>
                <small>{o.description}</small>
              </label>
            ))}
          {a.allowsText && (
            <input
              type={a.secret ? 'password' : 'text'}
              autoComplete="off"
              spellCheck={!a.secret}
              aria-label={a.question}
              disabled={waiting}
              value={freeform(a.id)}
              placeholder={t('其他回答', 'Other')}
              onChange={(e) => {
                write({ ...extra, [a.id]: e.target.value })
                if (!a.multiple) choose({ ...chosen, [a.id]: [] })
              }}
            />
          )}
        </section>
      ))}
      <div className="j-line end">
        <button className="j-btn" type="button" disabled={waiting} onClick={() => send(false)}>
          {t('拒绝', 'Decline')}
        </button>
        <button type="submit" disabled={waiting || missing} className="j-btn primary">
          {q.approval ? t('允许一次', 'Allow once') : t('提交回答', 'Submit')}
        </button>
      </div>
    </form>
  )
}
function Usage({ usage }: any) {
  const { t } = useView()
  const number = (...values: any[]) =>
    values.find((v) => typeof v === 'number' && Number.isFinite(v) && v >= 0)
  if (!usage) return null
  const input = number(usage.inputTokens, usage.input_tokens, usage.prompt_tokens)
  const output = number(usage.outputTokens, usage.output_tokens, usage.completion_tokens)
  const total = number(
    usage.totalTokens,
    usage.total_tokens,
    usage.used,
    usage.tokensUsed,
    input == null && output == null ? null : (input || 0) + (output || 0),
  )
  if (total == null) return null
  const details = [
    input == null ? null : t('输入 ', 'Input ') + input.toLocaleString(),
    output == null ? null : t('输出 ', 'Output ') + output.toLocaleString(),
    usage.size ? t('上下文 ', 'Context ') + Number(usage.size).toLocaleString() : null,
  ]
    .filter(Boolean)
    .join(' · ')
  return (
    <small
      data-qa="usage"
      title={details || t('模型报告的用量', 'Provider-reported usage')}
      style={{ fontVariantNumeric: 'tabular-nums' }}
    >
      {total.toLocaleString()} tokens
    </small>
  )
}
// Transcript state stays in this renderer. Do not retain message excerpts or
// query results when a tab is unmounted.
type FindLocation = { id: string; ordinal: number }
type FindState = { open: boolean; query: string; selected?: FindLocation }
const findTabs = new Map<string, FindState>()
const quoteParts = (s: string) =>
  /^(> (?:回复 |Replying to )[^\n]{1,64}[:：])\n((?:>(?: [^\n]*)?(?:\n|$))+)(?:\n)?([\s\S]*)$/.exec(s)
function quotedDraft(text: string, author: string, current: string, t) {
  const normalized = text.replace(/\r\n?/g, '\n').trim()
  const body = quoteParts(normalized)?.[3].trim() || normalized
  if (!body) return current
  const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' })
  const chars: string[] = []
  for (const part of segmenter.segment(body)) {
    if (chars.length === 500) {
      chars[499] = '…'
      break
    }
    chars.push(part.segment)
  }
  const lines = chars
    .join('')
    .split('\n')
    .map((line) => (line ? '> ' + line : '>'))
    .join('\n')
  return t('> 回复 ' + author + '：', '> Replying to ' + author + ':') + '\n' + lines + '\n\n' + current
}
function UserBubble({ text }: { text: string }) {
  const parts = quoteParts(text)
  return (
    <div className="j-bubble">
      {parts ? (
        <>
          <blockquote className="j-reply">
            <b>{parts[1].slice(2)}</b>
            {parts[2].trimEnd().replace(/^> ?/gm, '')}
          </blockquote>
          {parts[3]}
        </>
      ) : (
        text
      )}
    </div>
  )
}
function matchPattern(value: string) {
  return new RegExp(value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'giu')
}
// Index occurrences by message. A repeated character in a large code block
// should not allocate a separate object and snippet for every occurrence.
function occurrences(rows: any[], query: string) {
  const pattern = matchPattern(query)
  const groups: { id: string; content: string; index: number; start: number; count: number }[] = []
  let total = 0
  rows.forEach(({ id, content }, index) => {
    if (!content) return
    let count = 0
    while (pattern.test(content)) count++
    if (count) groups.push({ id, content, index, start: total, count })
    total += count
  })
  return { groups, total }
}
function excerpt(text: string, query: string, ordinal: number) {
  const pattern = matchPattern(query)
  let start = 0,
    end = 0
  for (let n = 0; n <= ordinal; n++) {
    const hit = pattern.exec(text)
    if (!hit) break
    start = hit.index
    end = pattern.lastIndex
  }
  return {
    start,
    before: text.slice(Math.max(0, start - 20), start),
    marked: text.slice(start, end),
    after: text.slice(end, end + 26),
  }
}
function useTranscriptFind({
  chatId,
  data,
  active,
  finder,
  form,
  ready,
  complete,
  paging,
  earlier,
  ref,
  log,
  bottomRef,
}: any) {
  const { t } = useView()
  const [state, update] = useState<FindState>(() => findTabs.get(chatId) ?? { open: false, query: '' })
  const { open, query, selected } = state
  const [needle, setNeedle] = useState('')
  const field = useRef<HTMLInputElement>(null)
  const [error, setError] = useState(false)
  const [focus, request] = useState(0)
  const show = useCallback((value?: string) => {
    update((prev) => (value === undefined ? { ...prev, open: true } : { open: true, query: value }))
    request((n) => n + 1)
  }, [])
  const close = useCallback(() => {
    update((prev) => ({ ...prev, open: false }))
    form.current?.focus()
  }, [form])
  React.useImperativeHandle(finder, () => ({ show }), [show])
  useLayoutEffect(() => {
    findTabs.delete(chatId)
    if (findTabs.size >= 32) findTabs.delete(findTabs.keys().next().value)
    findTabs.set(chatId, state)
  }, [chatId, state])
  useEffect(() => {
    if (!focus || !open) return
    field.current?.focus()
    field.current?.select()
  }, [focus, open])
  useEffect(() => {
    setError(false)
    if (!open || !query.trim()) {
      setNeedle('')
      return
    }
    const timer = setTimeout(() => setNeedle(query), 120)
    return () => clearTimeout(timer)
  }, [query, open])
  const pending = !!(open && query.trim() && (!ready || !complete || needle !== query))
  useEffect(() => {
    if (active && open && needle && ready && !complete && !paging && !error) {
      earlier(true).catch(() => setError(true))
    }
  }, [active, open, !!needle, ready, complete, paging, error])
  const { groups, total } = useMemo(
    () => (open && needle && !pending ? occurrences(data, needle) : { groups: [], total: 0 }),
    [data, needle, pending, open],
  )
  const match = groups.find((g) => g.id === selected?.id) ?? groups[0]
  const ordinal = match?.id === selected?.id && match ? Math.min(selected.ordinal, match.count - 1) : 0
  const current = (match?.start || 0) + ordinal
  const clip = useMemo(
    () => (match ? excerpt(match.content, needle, ordinal) : null),
    [match?.content, ordinal, needle],
  )
  function step(increment: number) {
    if (!total) return
    const i = (current + increment + total) % total
    const group = groups.find((g) => g.start + g.count > i)!
    update((prev) => ({ ...prev, selected: { id: group.id, ordinal: i - group.start } }))
  }
  useEffect(() => {
    if (!active || !match) return
    bottomRef.current = false
    // Allow Virtuoso to measure a prepended history page before jumping.
    let tries = 0,
      frame = 0
    function reveal() {
      const article = log.current?.querySelector('article[data-match="true"]')
      const scroller = log.current?.querySelector('[data-virtuoso-scroller]')
      if (article && scroller) {
        const rect = article.getBoundingClientRect(),
          bounds = scroller.getBoundingClientRect()
        const fraction =
          match.content.length > 1100
            ? Math.max(0.15, Math.min(0.89, clip.start / match.content.length))
            : 0.5
        scroller.scrollTop += rect.top + rect.height * fraction - bounds.top - bounds.height * 0.5
        return
      }
      if (tries++ >= 12) return
      ref.current?.scrollToIndex({ index: match.index, align: 'center' })
      frame = requestAnimationFrame(reveal)
    }
    frame = requestAnimationFrame(reveal)
    return () => cancelAnimationFrame(frame)
  }, [active, match?.id, match?.index, ordinal, needle, focus])
  useEffect(() => {
    if (!active) return
    function keyboard(e: KeyboardEvent) {
      if (
        e.isComposing ||
        e.keyCode === 229 ||
        e.altKey ||
        e.metaKey ||
        document.querySelector('dialog[open]') ||
        (e.target as HTMLElement)?.closest?.('.xterm')
      )
        return
      if (e.ctrlKey && e.code === 'KeyF') {
        e.preventDefault()
        show()
      } else if (open && ((e.ctrlKey && e.code === 'KeyG') || e.key === 'F3')) {
        e.preventDefault()
        step(e.shiftKey ? -1 : 1)
      } else if (open && e.key === 'Escape' && document.activeElement === field.current) {
        e.preventDefault()
        close()
      }
    }
    window.addEventListener('keydown', keyboard)
    return () => window.removeEventListener('keydown', keyboard)
  }, [active, open, total, current, groups, close, show])
  return {
    id: match?.id,
    close,
    panel: open && (
      <section className="j-find" role="search" aria-label={t('在对话中查找', 'Find in chat')}>
        <div className="j-line">
          <Search size={16} />
          <input
            ref={field}
            value={query}
            placeholder={t('在对话中查找', 'Find in chat')}
            aria-label={t('在对话中查找', 'Find in chat')}
            autoComplete="off"
            spellCheck={false}
            onChange={(e) => update({ open: true, query: e.target.value })}
            onKeyDown={(e) => {
              if (e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return
              if (e.key === 'Enter') {
                e.preventDefault()
                step(e.shiftKey ? -1 : 1)
              }
            }}
          />
          {error ? (
            <button className="j-btn" onClick={() => setError(false)}>
              {t('重试', 'Retry')}
            </button>
          ) : (
            <small role="status">
              {pending
                ? t('查找中…', 'Searching…')
                : total
                  ? current + 1 + '/' + total
                  : query.trim()
                    ? t('无结果', 'No results')
                    : '0/0'}
            </small>
          )}
          <button className="ic" disabled={!total} title={t('上一处', 'Previous')} onClick={() => step(-1)}>
            <ChevronUp />
          </button>
          <button className="ic" disabled={!total} title={t('下一处', 'Next')} onClick={() => step(1)}>
            <ChevronDown />
          </button>
          <button className="ic" title={t('关闭查找', 'Close search')} onClick={close}>
            <X />
          </button>
        </div>
        {clip && (
          <div className="j-find-context">
            {clip.before}
            <mark>{clip.marked}</mark>
            {clip.after}
          </div>
        )}
      </section>
    ),
  }
}
const Message = memo(function Message({
  m,
  c,
  control,
  draft,
  quote,
  matched,
  expandedContent,
  onExpandTruncated,
}: any) {
  const { t, open } = useView()
  const [expanding, setExpanding] = useState(false)
  const mine = m.role === 'user',
    agent = m.agent || c.agent
  const author = mine ? t('你', 'You') : c.work ? labels[agent] || 'Jarvis' : 'Jarvis'
  const content = expandedContent ?? m.content ?? ''
  const isTruncated =
    !!c.host &&
    expandedContent == null &&
    !!(m.truncated || m.contentTruncated || (m.truncatedBytes && m.truncatedBytes > 0) || (m.byteLength && m.byteLength > 98304))
  const cite = useCallback((text: string) => quote(text, author), [author, quote])

  async function saveAsMemory() {
    const body = String(content || '').trim()
    if (!body) return
    const title = Array.from(body.replace(/\s+/g, ' ')).slice(0, 46).join('') || t('对话摘录', 'Chat excerpt')
    try {
      await call('life.memory.save', {
        title,
        body,
        category: 'knowledge',
        isPrivate: false,
      })
      toast(t('已存入知识记忆', 'Saved to Knowledge'))
    } catch (err) {
      toast(err)
    }
  }

  async function handoffToWork() {
    const body = String(content || '').trim()
    if (!body) return
    try {
      if (!c.work && !c.mobile && !c.host) {
        const branch = await call('chat.transfer', { id: c.id, text: body, files: [] })
        open(branch)
      } else {
        const created = await call('chat.create', {
          work: true,
          agent: c.agent,
          cwd: c.host ? '' : c.cwd || '',
        })
        const saved = await call('chat.edit', { id: created.id, patch: { draft: body } })
        open(saved || created)
      }
      toast(t('已转交到 Work 草稿', 'Handed off to Work'))
    } catch (err) {
      toast(err)
    }
  }

  return (
    <article
      data-match={matched || undefined}
      data-role={m.role}
      className={'j-turn ' + (mine ? 'mine' : 'bot')}
    >
      {!mine && (
        <div className="j-line j-agent">
          <Logo name={c.work ? agent : 'jarvis'} size={25} />
          <b>{c.work ? labels[agent] : 'Jarvis'}</b>
          <small>
            {c.work ? '' : labels[agent]} {c.model}
          </small>
          {m.running && <i className="j-busy" />}
          <Usage usage={m.usage} />
        </div>
      )}
      {mine && c.parent && <small>{t('Jarvis 派发', 'From Jarvis')}</small>}
      {!!m.memoryCount && (
        <small>
          {t('引用记忆', 'Attached memories')} · {m.memoryCount}
        </small>
      )}
      <Progress
        steps={m.progress}
        t={t}
        running={!!m.running}
        startedAt={m.startedAt || m.at}
        endedAt={m.endedAt}
        lastEventAt={m.lastEventAt}
        hasReplyText={!!content}
      />
      {m.attachments?.map((file: string) => (
        <Attachment key={file} chatId={c.id} file={file} inline />
      ))}
      {mine ? (
        <UserBubble text={content} />
      ) : content ? (
        <Rich chatId={c.id} text={content} quote={cite} streaming={!!m.running} />
      ) : null}
      {isTruncated && onExpandTruncated && (
        <div className="j-truncated-bar">
          <small>
            {t('此条远程消息超过 96 KiB，已折叠完整正文。', 'Remote message exceeds 96 KiB and is truncated.')}
          </small>
          <button
            type="button"
            className="j-btn"
            data-qa="expand-truncated"
            disabled={expanding}
            onClick={async () => {
              setExpanding(true)
              try {
                await onExpandTruncated(m)
              } finally {
                setExpanding(false)
              }
            }}
          >
            {expanding ? t('加载中…', 'Loading…') : t('展开完整内容', 'Expand full message')}
          </button>
        </div>
      )}
      {m.question && (
        <Question turnId={m.id} key={m.id + ':' + m.question.requestId} q={m.question} control={control} />
      )}
      {m.error && (
        <div className="j-error">
          {m.error === 'storage_error'
            ? t('保存失败，请检查可用磁盘空间和写入权限', 'Save failed. Check disk space and write access.')
            : m.error}{' '}
          <button className="j-btn" onClick={() => draft(null, m)}>
            {t('重新编辑', 'Edit again')}
          </button>
        </div>
      )}
      {!m.running && (
        <div className="j-line j-actions">
          <button
            className="ic"
            title={t('复制', 'Copy')}
            onClick={() =>
              navigator.clipboard
                .writeText(content)
                .then(() => toast(t('已复制', 'Copied')))
                .catch(toast)
            }
          >
            <Copy />
          </button>
          <button className="ic" title={t('引用', 'Quote')} onClick={() => cite(content)}>
            <Undo />
          </button>
          <button
            className="ic"
            title={t('从此处分支', 'Branch')}
            onClick={() => call('chat.branch', { id: c.id, seq: m.seq }).then(open).catch(toast)}
          >
            <GitFork />
          </button>
          <button
            className="ic"
            data-qa="msg-save-memory"
            title={t('保存为记忆', 'Save as memory')}
            onClick={() => void saveAsMemory()}
          >
            <Bookmark />
          </button>
          <button
            className="ic"
            title={t('添加到待办', 'Add to to-do')}
            onClick={() => {
              const trimmed = String(content || '').trim()
              if (!trimmed) return
              call('life.todo.save', { text: trimmed.slice(0, 2048), isPrivate: false })
                .then(() => toast(t('已添加到待办', 'Added')))
                .catch(toast)
            }}
          >
            <CheckSquare />
          </button>
          <button
            className="ic"
            data-qa="msg-to-work"
            title={t('交给 Work', 'Hand off to Work')}
            onClick={() => void handoffToWork()}
          >
            <ArrowUpRightFromSquare />
          </button>
          <span>
            {new Date(m.at).toLocaleString([], {
              month: 'short',
              day: 'numeric',
              hour: '2-digit',
              minute: '2-digit',
            })}
          </span>
        </div>
      )}
    </article>
  )
})
const Transcript = memo(function Transcript({
  c,
  welcome,
  live,
  recover,
  control,
  draft,
  quote,
  finder,
  reveal,
  form,
  active,
  visible,
  onUserHistory,
}: any) {
  const [rows, load] = useState<any[]>([]),
    [index, first] = useState(1e7),
    [bottom, atBottom] = useState(true),
    [ready, setReady] = useState(false)
  const ref = useRef<any>(null),
    busy = useRef(false)
  const [complete, finish] = useState(false),
    [paging, setPaging] = useState(false)
  const [remoteHasOlder, setRemoteHasOlder] = useState(!!c.host)
  const [expandedMap, setExpandedMap] = useState<Record<string, string>>({})
  const reading = useRef(false)
  useEffect(
    () => () => {
      reading.current = false
    },
    [],
  )
  const { t } = useView()
  const recovered = useRef<any>(null)
  const loaded = useRef('')
  const newest = useRef<number | undefined>(undefined)
  const revision = JSON.stringify([c.id, c.updated, live?.id, live?.running])
  useEffect(() => {
    // A route change alone doesn't invalidate a loaded tail. A turn that
    // started or finished while hidden needs one fresh read on return.
    if (!visible || loaded.current === revision) return
    // The initial tail already contains the latest pending question. Avoid
    // reading it separately, and avoid refetching the same 80 rows when
    // recovering that exact turn. A newer live event always takes priority.
    if (live && recovered.current === live) {
      recovered.current = null
      loaded.current = revision
      return
    }
    let ok = true
    call('chat.history', { id: c.id })
      .then(async (rawTail) => {
        const tailPage = Array.isArray(rawTail) ? rawTail : []
        let list = tailPage
        const known = newest.current
        if (ok && known != null && tailPage.length === 80 && tailPage[0].seq > known) {
          // More than a page may have arrived while the pane was hidden.
          // Bridge back to the previous tail, including its final state,
          // without resetting the reader's earlier pages or scroll anchor.
          const pages = [tailPage]
          let before = tailPage[0].seq
          while (ok && before > known) {
            const rawBatch = await call('chat.history', { id: c.id, before, n: 240 })
            const batch = Array.isArray(rawBatch) ? rawBatch : []
            if (!batch.length) break
            if (!(batch[0].seq < before)) throw Error(t('无法继续读取历史', 'History did not advance'))
            pages.push(batch.filter((row) => row.seq >= known))
            before = batch[0].seq
            if (batch.length < 240) break
          }
          list = pages.reverse().flat()
        }
        if (ok) {
          loaded.current = revision
          const tail = list.at(-1)
          newest.current = tail?.seq
          if (tail?.running && recover(tail)) recovered.current = tail
          load((old) => {
            const safeOld = Array.isArray(old) ? old : []
            const ids = new Set(list.map((r) => r.id))
            return [...safeOld.filter((v) => !ids.has(v.id)), ...list]
          })
          if (tailPage.length < 80) {
            finish(true)
            if (c.host && tailPage.length === 0) setRemoteHasOlder(false)
          }
          setReady(true)
        }
      })
      .catch(toast)
    return () => {
      ok = false
    }
    // Scope invalidation to this conversation: drafts in other panes and
    // unrelated sidebar updates must not fetch another 80 messages here.
  }, [revision, visible, recover])
  async function older(full = false) {
    const safeRows = Array.isArray(rows) ? rows : []
    if (!visible || busy.current || !safeRows.length) return
    if (complete && (!c.host || !remoteHasOlder)) return
    busy.current = true
    setPaging(true)
    try {
      let before = safeRows[0].seq
      const n = c.host ? 75 : full ? 240 : 80
      const pages: any[][] = []
      let done = false
      do {
        let list: any[] = []
        if (c.host) {
          try {
            const res = await call('remote.history', {
              chatId: c.id,
              sessionId: c.daemonSessionId || c.sessionId || c.id,
              direction: 'older',
              beforeSeq: before,
              limit: 75,
            })
            const rawItems = Array.isArray(res)
              ? res
              : Array.isArray(res?.items)
                ? res.items
                : Array.isArray(res?.events)
                  ? res.events
                  : []
            list = rawItems
            if (res && typeof res === 'object' && !Array.isArray(res)) {
              const more = res.hasMore ?? res.hasOlder ?? rawItems.length >= 75
              if (!more) {
                setRemoteHasOlder(false)
                done = true
              }
            } else if (rawItems.length < 75) {
              setRemoteHasOlder(false)
              done = true
            }
          } catch {
            // Fall back to local cached history if remote.history is unavailable.
            const fallback = await call('chat.history', { id: c.id, before, n: 75 })
            list = Array.isArray(fallback) ? fallback : []
            if (list.length < 75) {
              setRemoteHasOlder(false)
              done = true
            }
          }
        } else {
          const localPage = await call('chat.history', { id: c.id, before, n })
          list = Array.isArray(localPage) ? localPage : []
        }
        if (list.length && before != null && !(list[0].seq < before))
          throw new Error(t('无法继续读取历史', 'History did not advance'))
        pages.push(list)
        if (!list.length || list.length < n) {
          done = true
          if (c.host) setRemoteHasOlder(false)
          break
        }
        before = list[0].seq
      } while (full && reading.current)
      const list = pages.reverse().flat()
      if (list.length) {
        const seenIds = new Set(safeRows.map((r) => r.id))
        const fresh = list.filter((r) => !seenIds.has(r.id))
        if (fresh.length) {
          first((i) => i - fresh.length)
          load((old) => [...fresh, ...(Array.isArray(old) ? old : [])])
        }
      }
      if (done) finish(true)
    } catch (error) {
      if (full) throw error
      toast(error)
    } finally {
      busy.current = false
      setPaging(false)
    }
  }
  const expandTruncated = useCallback(
    async (m: any) => {
      try {
        const res = await call('remote.event', {
          chatId: c.id,
          sessionId: c.daemonSessionId || c.sessionId || c.id,
          seq: m.remoteSeq ?? m.seq,
        })
        const ev = res?.event
        const fullText =
          typeof res === 'string'
            ? res
            : typeof ev === 'string'
              ? ev
              : ev?.content ??
                ev?.text ??
                ev?.body ??
                ev?.message ??
                (ev && typeof ev === 'object' ? JSON.stringify(ev, null, 2) : null) ??
                res?.content ??
                res?.text ??
                res?.body ??
                m.content ??
                ''
        setExpandedMap((prev) => ({ ...prev, [m.id]: String(fullText) }))
      } catch (err) {
        toast(err)
      }
    },
    [c.id, c.daemonSessionId, c.sessionId],
  )
  const data = useMemo(() => {
    const safeRows = Array.isArray(rows) ? rows : []
    return live && safeRows.at(-1)?.id === live.id
      ? [...safeRows.slice(0, -1), { ...live, seq: safeRows.at(-1).seq }]
      : safeRows
  }, [live, rows])
  useEffect(() => {
    if (!onUserHistory) return
    const mine = data
      .filter((r) => r.role === 'user' && typeof r.content === 'string' && r.content.trim())
      .map((r) => r.content)
      .reverse()
    onUserHistory(mine)
  }, [data, onUserHistory])
  const messageDraft = useCallback(
    async (value: string | null, target?: any) => {
      if (value !== null) return draft(value)
      if (!target?.seq) return
      let prior = rows.findLast((r) => r.seq < target.seq)
      if (!prior) {
        try {
          prior = (await call('chat.history', { id: c.id, before: target.seq, n: 1 }))[0]
        } catch (e) {
          toast(e)
          return
        }
      }
      if (prior?.role === 'user') draft(prior.content, prior.attachments || [])
    },
    [c.id, rows, draft],
  )
  const bottomRef = useRef(true),
    log = useRef<HTMLDivElement>(null)
  const find = useTranscriptFind({
    chatId: c.id,
    data,
    active,
    finder,
    form,
    ready,
    complete,
    paging,
    earlier: older,
    ref,
    log,
    bottomRef,
  })
  const revealed = useRef(null)
  useLayoutEffect(() => {
    if (!active || !reveal || !ready || revealed.current === reveal) return
    revealed.current = reveal
    if (find.panel) find.close()
    bottomRef.current = true
    requestAnimationFrame(() => {
      if (log.current && !document.hidden && !log.current.closest('[inert],[hidden]'))
        ref.current?.scrollToIndex({ index: 'LAST', align: 'end' })
    })
  }, [reveal, ready, active])
  reading.current = !!(active && find.panel)
  useLayoutEffect(() => {
    if (visible && data.length && bottomRef.current && !find.id) {
      // After a question expands, let the virtual list finish measuring before
      // bringing the controls into view. Never follow a reader scrolling back.
      let next = 0
      const id = requestAnimationFrame(() => {
        if (!log.current || document.hidden || log.current.closest('[inert],[hidden]')) return
        ref.current?.scrollToIndex({ index: 'LAST', align: 'end' })
        if (data.at(-1)?.question)
          next = requestAnimationFrame(() => {
            const el = log.current?.querySelector('article:last-child .j-question')
            if (!el || document.hidden || el.closest('[inert],[hidden]')) return
            const outer = log.current.getBoundingClientRect(),
              inner = el.getBoundingClientRect()
            if (inner.bottom > outer.bottom && inner.top >= outer.top) el.scrollIntoView({ block: 'nearest' })
          })
      })
      return () => {
        cancelAnimationFrame(id)
        cancelAnimationFrame(next)
      }
    }
  }, [data])
  return (
    <>
      {find.panel}
      <div ref={log} className="j-log">
        {data.length && ready ? (
          <Virtuoso
            data={data}
            ref={ref}
            firstItemIndex={index}
            computeItemKey={(_, m) => m.id}
            increaseViewportBy={360}
            initialTopMostItemIndex={{ index: 'LAST', align: 'end' }}
            startReached={() => older()}
            atBottomThreshold={70}
            atBottomStateChange={(v) => {
              bottomRef.current = v
              atBottom(v)
            }}
            followOutput={(v) => (v ? 'auto' : false)}
            components={
              c.host && (!complete || remoteHasOlder)
                ? {
                    Header: () => (
                      <div className="j-remote-older">
                        <button
                          type="button"
                          className="j-btn"
                          data-qa="load-older-remote"
                          disabled={paging}
                          onClick={() => void older(false)}
                        >
                          {paging ? t('加载中…', 'Loading…') : t('加载更早消息', 'Load earlier messages')}
                        </button>
                      </div>
                    ),
                  }
                : undefined
            }
            itemContent={(_, m) => (
              <Message
                c={c}
                m={m}
                control={control}
                draft={messageDraft}
                quote={quote}
                matched={find.id === m.id}
                expandedContent={expandedMap[m.id]}
                onExpandTruncated={c.host ? expandTruncated : undefined}
              />
            )}
          />
        ) : c.work && welcome ? (
          welcome
        ) : (
          <div className="j-center j-empty">
            <Logo name={c.work ? c.agent : 'jarvis'} size={50} />
            <h2>{c.work ? labels[c.agent] : t('问问 Jarvis', 'Ask Jarvis')}</h2>
          </div>
        )}
        {!bottom && (
          <button
            className="j-down ic"
            onClick={() => ref.current?.scrollToIndex({ index: 'LAST', align: 'end' })}
          >
            <ArrowDown />
          </button>
        )}
      </div>
    </>
  )
})
function effortName(key: string, t: any) {
  return effortLabel(key, t)
}
export function Chat(props: any) {
  const { t, boot, all, create, overlay, open } = useApp()
  // Context also carries sidebar data and the focused tab. Keep the costly
  // subtree subscribed only to the current session and its own activity.
  const creator = useRef(create)
  useLayoutEffect(() => {
    creator.current = create
  }, [create])
  const createChat = useCallback((...args) => creator.current(...args), [])
  return (
    <ChatBody
      {...props}
      t={t}
      boot={boot}
      creating={createChat}
      overlay={overlay}
      open={open}
      running={all.running.includes(props.c.id)}
    />
  )
}
function observeWindowVisibility(notify: () => void) {
  document.addEventListener('visibilitychange', notify)
  return () => document.removeEventListener('visibilitychange', notify)
}
const windowVisible = () => !document.hidden

const ChatBody = memo(function ChatBody({
  c,
  initial = '',
  active = true,
  visible = active,
  split = false,
  onPaneDrag,
  onPaneClose,
  onPaneFocus,
  keepAlive,
  t,
  boot,
  creating: create,
  overlay,
  open,
  running,
}: any) {
  // Draft saves and tab renames must not invalidate existing Markdown rows.
  const transcriptChat = useMemo(
    () => ({
      id: c.id,
      sessionId: c.sessionId,
      daemonSessionId: c.daemonSessionId,
      agent: c.agent,
      model: c.model,
      scope: c.scope,
      work: c.work,
      parent: c.parent,
      host: c.host,
      cwd: c.cwd,
      mobile: c.mobile,
      updated: c.updated,
    }),
    [
      c.id,
      c.sessionId,
      c.daemonSessionId,
      c.agent,
      c.model,
      c.scope,
      c.work,
      c.parent,
      c.host,
      c.cwd,
      c.mobile,
      c.updated,
    ],
  )
  const lang: 'zh' | 'en' = boot?.settings?.lang === 'en' ? 'en' : 'zh'
  const voiceDock = useVoiceDock()
  const [handoff] = useState(() => pendingFor(c))
  const [mode, switchMode] = useState('chat'),
    [value, input] = useState(
      (active && typeof initial === 'string' && initial) || (handoff?.draft ?? c.draft) || '',
    ),
    [files, setFiles] = useState<string[]>(() => handoff?.draftAttachments || c.draftAttachments || []),
    [menu, pop] = useState(''),
    [mentionQuery, setMentionQuery] = useState(''),
    [caret, setCaret] = useState(0),
    [displayed, setLive] = useState<any>(),
    [stage, stageCommand] = useState<any>(null),
    [terminal, launch] = useState(false),
    [scheduleDraft, setScheduleDraft] = useState<any>(null)
  const [clearing, clearBusy] = useState(false)
  const [references, chooseMemories] = useState<any[]>(() =>
    Array.isArray(c.draftReferences) ? c.draftReferences : [],
  )
  const prevRefScope = useRef({ id: c.id, scope: c.scope, agent: c.agent, cwd: c.cwd, access: c.access })
  const [modelCatalog, setModelCatalog] = useState(() => normalizeModelCatalog(null, c.agent))
  const [configuredModel, setConfiguredModel] = useState('')
  const [editingQueueId, setEditingQueueId] = useState<string | null>(null)
  const [editingQueueText, setEditingQueueText] = useState('')
  const [dragQueueId, setDragQueueId] = useState<string | null>(null)
  const [dragOverQueueId, setDragOverQueueId] = useState<string | null>(null)
  const [steeringQueueId, setSteeringQueueId] = useState<string | null>(null)
  const sentHistoryRef = useRef<string[]>([])
  const recallIndexRef = useRef(-1)
  const heldDraftRef = useRef('')
  const syncUserHistory = useCallback((rows: string[]) => {
    sentHistoryRef.current = rows
  }, [])
  useEffect(() => {
    let alive = true
    call('agents.models', { agent: c.agent, ...(c.host ? { host: c.host } : {}), detailed: true })
      .then((res) => {
        if (alive) setModelCatalog(normalizeModelCatalog(res, c.agent))
      })
      .catch(() => {
        if (alive) setModelCatalog(normalizeModelCatalog(null, c.agent))
      })
    if (!c.host) {
      call('agents.config', { agent: c.agent })
        .then((cfg) => {
          if (alive) setConfiguredModel(cfg?.model || '')
        })
        .catch(() => {
          if (alive) setConfiguredModel('')
        })
    } else {
      setConfiguredModel('')
    }
    return () => {
      alive = false
    }
  }, [c.agent, c.host])
  useLayoutEffect(() => {
    const prev = prevRefScope.current
    if (
      prev.id === c.id &&
      prev.scope === c.scope &&
      prev.agent === c.agent &&
      prev.cwd === c.cwd &&
      prev.access === c.access
    ) {
      return
    }
    const sameChat = prev.id === c.id
    prevRefScope.current = { id: c.id, scope: c.scope, agent: c.agent, cwd: c.cwd, access: c.access }
    chooseMemories(!sameChat && Array.isArray(c.draftReferences) ? c.draftReferences : [])
    recallIndexRef.current = -1
    heldDraftRef.current = ''
  }, [c.id, c.scope, c.agent, c.cwd, c.access, c.draftReferences])
  const [busyMode, modeForTurn] = useState('queue'),
    [desktop, setDesktop] = useState(() => desktopChoice(c))
  useLayoutEffect(() => {
    if (mode === 'desktop' && (c.host || c.mobile || !c.work || split)) switchMode('chat')
  }, [mode, c.host, c.mobile, c.work, split])
  useEffect(() => {
    if (menu !== 'remote-memory') return
    const closeOnKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') pop('')
    }
    const closeOnOutside = (e: PointerEvent) => {
      const el = e.target as Element | null
      if (!el?.closest?.('.j-remote-pop,[data-qa="remote-host-badge"]')) pop('')
    }
    window.addEventListener('keydown', closeOnKey)
    window.addEventListener('pointerdown', closeOnOutside)
    return () => {
      window.removeEventListener('keydown', closeOnKey)
      window.removeEventListener('pointerdown', closeOnOutside)
    }
  }, [menu])
  useLayoutEffect(() => {
    if (menu === 'remote-memory' && !c.host) pop('')
  }, [menu, c.host])
  const queued = Array.isArray(c.queue) ? c.queue : []
  const queuePaused = !!c.queuePaused
  const isMobile = !!c.mobile
  const isRemote = !!c.host
  const restricted = isMobile || isRemote
  const contextKey = draftContext(c)
  const priorKey = useRef(contextKey)
  const previous = useRef('')
  const activeNow = useRef(active)
  activeNow.current = active
  const structuredGoal =
    !c.mobile && !c.host && (c.work || c.access === 'full') && ['codex', 'dsh'].includes(c.agent)
  const nativeGoal = !c.mobile && !c.host && c.work && ['claude', 'antigravity'].includes(c.agent)
  const canGoal = structuredGoal || nativeGoal
  const form = useRef<HTMLTextAreaElement>(null),
    current = useRef(null),
    sending = useRef(false)
  // Focus is only for keyboard actions. Other visible split panes must
  // still receive live replies. Keep the authoritative turn for control
  // requests even if this transcript is parked under another surface.
  const foreground = React.useSyncExternalStore(observeWindowVisibility, windowVisible)
  const showTranscript = visible && mode === 'chat' && foreground
  const rendering = useRef(showTranscript)
  const deferred = useRef(false)
  const live = showTranscript && deferred.current ? current.current : displayed
  useLayoutEffect(() => {
    rendering.current = showTranscript
    if (showTranscript && deferred.current) {
      deferred.current = false
      setLive(current.current)
    }
  }, [showTranscript])
  const busy = !!(showTranscript ? live : current.current)?.running || running
  const edit = useCallback((patch: any) => run('chat.edit', { id: c.id, patch }), [c.id])
  useEffect(() => {
    if (!busy) modeForTurn(c.mobile ? 'steer' : 'queue')
  }, [busy, c.mobile])
  useEffect(() => {
    setDesktop(desktopChoice(c))
    stageCommand(null)
  }, [c.agent])
  const recover = useCallback(
    (tail) => {
      if (current.current || tail.chatId !== c.id) return false
      current.current = tail
      setLive(tail)
      return true
    },
    [c.id],
  )
  useEffect(
    () =>
      on('turn', (m) => {
        if (m.chatId === c.id) {
          current.current = m
          deferred.current = !rendering.current || document.hidden
          if (!deferred.current) setLive(m)
        }
      }),
    [c.id],
  )
  useEffect(() => {
    if (!active || mode !== 'chat') return
    // Do not steal keyboard focus from a question, finder or title button
    // when its owning pane becomes active.
    const editor = form.current
    const current = document.activeElement
    if (!editor || editor.closest('.pane')?.contains(current) || document.querySelector('dialog[open]'))
      return
    // Finish the other panes' commit effects before focus forces layout.
    // A new selection, opener, or modal always wins over this request.
    let live = true
    queueMicrotask(() => {
      if (!live || !activeNow.current || form.current !== editor || !editor.isConnected) return
      if (document.activeElement !== current && document.activeElement !== document.body) return
      if (!editor.closest('[hidden],[inert],[aria-hidden=true]') && !document.querySelector('dialog[open]'))
        editor.focus()
    })
    return () => {
      live = false
    }
  }, [mode, active])
  useEffect(() => {
    if (active && initial?.receipt && previous.current !== initial) switchMode('chat')
    if (active && typeof initial === 'string' && initial && previous.current !== initial) input(initial)
    previous.current = active ? initial : ''
  }, [initial, active])
  useEffect(() => {
    const a = form.current
    if (a) {
      // Empty panes have a known composer height. Avoid forcing a layout
      // per pane on first open (and on every send that clears the editor).
      if (!value) {
        a.style.height = '58px'
        return
      }
      a.style.height = '0px'
      a.style.height = Math.min(180, Math.max(58, a.scrollHeight)) + 'px'
    }
  }, [value, mode])
  const pendingDraft = useRef<any>(null)
  const persistPromise = useRef<Promise<any> | null>(null)
  // The previous pane may still be committing its draft when this one
  // mounts. A change from chat.list is not an edit in this input.
  const renderedDraft = useRef({
    text: handoff?.draft ?? c.draft ?? '',
    files: JSON.stringify(handoff?.draftAttachments || c.draftAttachments || []),
  })
  const inFlightDraft = useRef<{ text: string; files: string } | null>(handoff ? renderedDraft.current : null)
  const persist = useCallback(async () => {
    const next = pendingDraft.current
    if (!next || sending.current) {
      if (persistPromise.current) await persistPromise.current
      return
    }
    pendingDraft.current = null
    inFlightDraft.current = { text: next.draft, files: JSON.stringify(next.draftAttachments) }
    const entry = stageDraft(c.id, priorKey.current, next)
    const task = edit(next).then((saved) => {
      if (!saved) forgetDraft(c.id, entry)
      return saved
    })
    persistPromise.current = task
    try {
      return await task
    } finally {
      if (persistPromise.current === task) persistPromise.current = null
    }
  }, [edit, c.id])
  const saveEdit = useCallback(
    async (patch: any) => {
      await persist()
      return edit(patch)
    },
    [persist, edit],
  )
  useLayoutEffect(() => {
    draftFlushers.set(c.id, persist)
    return () => {
      if (draftFlushers.get(c.id) === persist) draftFlushers.delete(c.id)
    }
  }, [c.id, persist])
  useLayoutEffect(() => {
    const local = { text: value, files: JSON.stringify(files) }
    const remote = { text: c.draft || '', files: JSON.stringify(c.draftAttachments || []) }
    const same = (a: typeof local, b: typeof local) => a.text === b.text && a.files === b.files
    const edited = !same(local, renderedDraft.current)
    renderedDraft.current = local
    if (priorKey.current !== contextKey) {
      priorKey.current = contextKey
      current.current = null
      setLive(null)
      pendingDraft.current = null
      const staged = pendingFor(c)
      const nextText = staged ? staged.draft : c.draft || ''
      const nextFiles = staged ? staged.draftAttachments : c.draftAttachments || []
      inFlightDraft.current = staged
        ? { text: staged.draft, files: JSON.stringify(staged.draftAttachments) }
        : null
      renderedDraft.current = { text: nextText, files: JSON.stringify(nextFiles) }
      input(nextText)
      setFiles(nextFiles)
      return
    }
    const issued = inFlightDraft.current
    if (issued && same(issued, remote)) inFlightDraft.current = null
    if (same(local, remote) && !inFlightDraft.current) {
      pendingDraft.current = null
      return
    }
    if (!edited && !pendingDraft.current) {
      if (!inFlightDraft.current && !sending.current) {
        renderedDraft.current = remote
        input(remote.text)
        setFiles(c.draftAttachments || [])
      }
      return
    }
    const filesChanged = local.files !== remote.files
    pendingDraft.current = { draft: value, draftAttachments: files }
    // A picker selection or removal is discrete and must survive an immediate
    // refresh. Debounce only continuous text entry.
    if (filesChanged && !sending.current) {
      void persist()
      return
    }
    const h = setTimeout(() => {
      void persist()
    }, 420)
    return () => clearTimeout(h)
  }, [value, files, c.draft, c.draftAttachments, persist, contextKey])
  useLayoutEffect(() => {
    const flush = () => {
      void persist()
    }
    window.addEventListener('beforeunload', flush)
    return () => {
      window.removeEventListener('beforeunload', flush)
      void persist()
    }
  }, [persist])
  const draft = useCallback(
    (v: string, attachments?: string[]) => {
      input(v)
      if (attachments && !isMobile) setFiles(attachments)
      if (activeNow.current) form.current?.focus()
    },
    [isMobile],
  )
  const control = useCallback(
    async (method, p = {}) => {
      try {
        let id = current.current?.id
        if (!id) {
          const latest = (await call('chat.history', { id: c.id, n: 1 }))[0]
          if (latest?.running) {
            current.current = latest
            id = latest.id
          }
        }
        const ok = await call('chat.' + method, { id, chatId: c.id, ...p })
        if (!ok) throw Error(t('当前客户端未接受操作', 'Client did not accept this action'))
        return true
      } catch (e) {
        toast(e)
        return false
      }
    },
    [c.id, t],
  )
  function editContext(patch) {
    confirmTerminal(c.id, async () => {
      await persist()
      if (await edit(patch)) {
        launch(false)
        switchMode('chat')
      }
    })
  }
  const switchModelAgent = useCallback(
    async (patch: { agent: string; model: string; effort: string; tier?: string }) => {
      const safeAccess =
        c.access === 'workspace' && !['codex', 'dsh'].includes(patch.agent) ? 'read' : undefined
      const fullPatch = { ...patch, ...(safeAccess ? { access: safeAccess } : {}) }
      if (patch.agent === c.agent)
        return saveEdit({
          model: patch.model,
          effort: patch.effort,
          ...(patch.tier !== undefined && patch.agent === 'codex' && !c.host && !c.mobile
            ? { tier: patch.tier }
            : {}),
        })
      if (c.work) {
        return new Promise<boolean>((resolve) => {
          confirmTerminal(c.id, async () => {
            await persist()
            const saved = await edit(fullPatch)
            if (saved) {
              launch(false)
              switchMode('chat')
            }
            resolve(!!saved)
          })
        })
      }
      const keepText = value
      const keepFiles = files
      await persist()
      const saved = await edit(fullPatch)
      if (!saved) return false
      if (keepText || keepFiles.length) {
        const nextContext = draftContext({ ...c, ...fullPatch })
        const nextDraft = { draft: keepText, draftAttachments: keepFiles }
        const entry = stageDraft(c.id, nextContext, nextDraft)
        const restored = await edit(nextDraft)
        if (!restored) forgetDraft(c.id, entry)
      }
      return true
    },
    [c, value, files, persist, edit, saveEdit],
  )
  const composing = useRef(false)
  const finder = useRef<{ show: (query?: string) => void }>(null)
  const quote = useCallback(
    (text: string, author: string) => {
      input((v) => quotedDraft(text, author, v, t))
      form.current?.focus()
    },
    [t],
  )
  const sendRef = useRef<(forceSteer?: boolean, overridePrompt?: string) => Promise<void>>(null)
  const toggleVoiceDock = useCallback(() => {
    if (voiceDock?.active || voiceDock?.finishingInChat) {
      voiceDock.close?.()
    } else if (typeof (voiceDock as any)?.open === 'function') {
      ;(voiceDock as any).open(c.id)
    } else if (typeof (voiceDock as any)?.toggle === 'function') {
      ;(voiceDock as any).toggle(c.id)
    } else {
      overlay('voice', c)
    }
  }, [voiceDock, c, overlay])
  const palette = useCommands(c, canGoal, t, value, draft, (cmd) => {
    void sendRef.current?.(false, cmd)
  })
  const handleInlineMentionSelect = useCallback(
    async (item: { parts: string[]; relPath: string }, tokenStart: number, tokenEnd: number) => {
      try {
        const file = await call('commands.select', { id: c.id, parts: item.parts })
        if (file) setFiles((old) => [...new Set([...old, file])])
        const nextText = value.slice(0, tokenStart) + value.slice(tokenEnd)
        input(nextText)
        setCaret(tokenStart)
        requestAnimationFrame(() => {
          form.current?.focus()
          form.current?.setSelectionRange(tokenStart, tokenStart)
        })
      } catch (err) {
        toast(err)
      }
    },
    [c.id, value],
  )
  const mention = useInlineMention({
    chatId: c.id,
    disabled: restricted,
    value,
    caret,
    t,
    onSelect: (item, start, end) => void handleInlineMentionSelect(item, start, end),
    onBrowse: () => {
      setMentionQuery('')
      pop('mention')
    },
  })
  // Pasting a command or restoring a draft into the focused editor can
  // change the prefix without a focus event. Plain text needs no palette.
  const commandPrefix = /^\s*([/／]|\$)/.test(value)
  useEffect(() => {
    if (commandPrefix && form.current === document.activeElement) palette.focus(true)
  }, [commandPrefix, palette.focus])
  const appliedCommand = useRef<any>(null)
  useEffect(() => {
    if (!active || !initial?.action || initial.id !== c.id || appliedCommand.current === initial) return
    appliedCommand.current = initial
    const k = initial.action
    if (
      [
        'memory',
        'model',
        'effort',
        'speed',
        'usage',
        'mcp',
        'skills',
        'help',
        'tools',
        'context',
        'permissions',
      ].includes(k)
    )
      pop(k === 'permissions' ? 'access' : k === 'effort' ? 'model' : k)
    else if (k === 'mention' || (typeof k === 'string' && k.startsWith('mention:'))) {
      setMentionQuery(k.startsWith('mention:') ? k.slice(8) : '')
      pop('mention')
    }
    else if (k === 'attach') void attach()
    else if (k === 'folder')
      run('pick', { directory: true }).then((cwd) => {
        if (cwd) editContext({ cwd })
      })
  }, [active, initial, c.id])
  async function send(forceSteer = false, overridePrompt?: string) {
    const rawValue = overridePrompt !== undefined ? overridePrompt : value
    let prompt = rawValue.trim()
    if (!prompt || sending.current) return
    const beforeSend = pendingFor(c)
    const cmd = parseCommand(prompt)
    // Always allow /stop even when memories or attachments are present.
    if (cmd?.name === 'stop') {
      if (!busy) return toast(t('没有运行中的任务', 'No task is running'))
      sending.current = true
      try {
        if (!(await control('stop'))) return
        forgetDraft(c.id, beforeSend)
        pendingDraft.current = null
        input((v) => (v === value ? '' : v))
        await edit({ draft: '' })
      } catch (err) {
        toast(err)
      } finally {
        sending.current = false
      }
      return
    }
    if (
      references.length &&
      ['work', 'new', 'fork', 'side', 'clear', 'schedule', 'timer', 'goal', 'todo'].includes(cmd?.name || '')
    )
      return toast(
        t(
          '引用的记忆仅用于普通消息或排队消息，请先发送或移除。',
          'Send or remove attached memories before starting another action.',
        ),
      )
    if (forceSteer && busy && (files.length || references.length))
      return toast(
        t(
          '补充本轮不支持附件或记忆引用，请先移除或排队发送',
          'Steer does not support attachments or memories. Remove them or queue instead.',
        ),
      )
    const acp = c.agent === 'antigravity' && nativeCommand(cmd?.name)
    const name = acp ? undefined : cmd?.name,
      arg = cmd?.arg || ''
    if (acp) {
      if (!arg && !['agy-customizations', 'antigravity-guide'].includes(cmd.name))
        return toast(t('请输入任务内容', 'Enter task details'))
      prompt = '/' + cmd.name + (arg ? ' ' + arg : '')
    }
    if (unavailable(cmd?.name, palette.list, c.agent))
      return toast(t('当前会话不支持此命令', 'Command unavailable in this conversation'))
    const matchedCmd = name ? palette.list.find((v) => v.name === name) : undefined
    const isDynamicNative = !!matchedCmd?.native
    const isDynamicSkill =
      !!matchedCmd?.skill || (!!name && palette.skills.some((x) => x.name === name && !x.terminal))
    const isTerminalCmd = !!matchedCmd?.terminal || terminalCommand(name)
    const nativeGoalCmd = nativeGoal && name === 'goal'
    const nativeWorkSlash =
      c.work &&
      ((c.agent === 'claude' && ['compact', 'init', 'review', 'goal'].includes(name || '')) ||
        (c.agent === 'antigravity' && ['plan', 'compact', 'goal'].includes(name || '')))
    if (nativeGoalCmd) {
      if (!arg) return toast(t('请输入目标。', 'Enter a goal.'))
      prompt = '/goal ' + arg
    } else if (isDynamicNative) {
      prompt = '/' + name + (arg ? ' ' + arg : '')
    } else if (
      name &&
      matchedCmd &&
      !isDynamicSkill &&
      !['goal', 'timer', 'schedule', 'new', 'clear'].includes(name)
    ) {
      if (['plan', 'compact', 'init'].includes(name) || (name === 'review' && c.work)) {
        if (name === 'plan' && !arg) return toast(t('请填写要规划的任务', 'Enter the task to plan'))
        if (nativeWorkSlash) {
          prompt = '/' + name + (arg ? ' ' + arg : '')
        } else {
          const prefix = {
            plan: t(
              '请先拟定计划，等我确认再执行。',
              'Plan first. Wait for my confirmation before making changes.',
            ),
            compact: t(
              '请把本轮上下文精简为决定、约束、已完成工作和下一步，不修改文件。',
              'Summarize decisions, constraints, work completed and next steps. Do not modify files.',
            ),
            init: t(
              '阅读当前工作区并起草项目说明供我审核，不覆盖任何文件。',
              'Read this workspace and draft project instructions for review, without overwriting files.',
            ),
            review: t(
              '请审查工作区改动，按优先级说明问题与测试，不修改文件。',
              'Review workspace changes and tests in priority order. Do not edit files.',
            ),
          }[name]
          prompt = [prefix, arg].filter(Boolean).join('\n')
        }
      } else {
        if (
          ['model', 'effort', 'speed', 'folder', 'permissions', 'fork', 'side'].includes(name) &&
          (busy || queued.length)
        )
          return toast(t('请先结束运行并处理队列', 'Finish this turn and handle pending messages first'))
        if (name === 'side' && !arg) return toast(t('请填写分支问题', 'Enter a side question'))
        if (files.length && ['fork', 'side', 'todo'].includes(name))
          return toast(t('请先移除附件', 'Remove attachments first'))
        sending.current = true
        try {
          let replacement = ''
          if (
            ['help', 'context', 'model', 'usage', 'mcp', 'tools', 'skills', 'speed', 'raw', 'diff', 'memory'].includes(
              name,
            )
          )
            pop(name)
          else if (name === 'voice' && !c.work && !c.mobile) toggleVoiceDock()
          else if (name === 'effort') pop('model')
          else if (name === 'permissions') pop('access')
          else if (name === 'agents' || name === 'board') overlay(name === 'agents' ? 'team' : 'board', c)
          else if (name === 'login' || name === 'settings')
            overlay('settings', name === 'login' ? 'agents' : 'general')
          else if (name === 'find') finder.current?.show(arg)
          else if (name === 'search' || name === 'resume') overlay('search', arg)
          else if (name === 'mention') {
            replacement = '@' + arg
            forgetDraft(c.id, beforeSend)
            pendingDraft.current = null
            input(replacement)
            setCaret(replacement.length)
            await edit({ draft: replacement })
            requestAnimationFrame(() => {
              form.current?.focus()
              form.current?.setSelectionRange(replacement.length, replacement.length)
              mention.focus(true)
            })
            return
          } else if (name === 'attach') await attach()
          else if (name === 'terminal' || name === 'orca' || isTerminalCmd) {
            if (isTerminalCmd) {
              if (/[\x00-\x1f\x7f-\x9f\u2028\u2029]/.test(arg))
                return toast(t('终端命令仅支持单行输入', 'Use a single line in the terminal'))
              stageCommand({ agent: c.agent, text: '/' + name + (arg ? ' ' + arg : '') })
            }
            const enter = () => {
              if (name === 'orca') stageCommand({ agent: 'orca', switch: true })
              keepAlive?.(c.id)
              launch(true)
              switchMode('cli')
            }
            if (name === 'orca' && terminal) confirmTerminal(c.id, enter)
            else enter()
          } else if (name === 'folder') {
            const cwd = await call('pick', { directory: true })
            if (!cwd) return
            // Consume /folder in the old draft slot in the same edit that
            // restores the destination. Never clear the newly selected slot.
            await confirmTerminal(c.id, async () => {
              const next = await edit({ cwd, draft: '', draftAttachments: files })
              if (!next) return
              forgetDraft(c.id, beforeSend)
              pendingDraft.current = null
              input(next.draft || '')
              setFiles(next.draftAttachments || [])
              launch(false)
              switchMode('chat')
            })
            return
          } else if (name === 'copy') {
            const text = (await call('chat.history', { id: c.id })).findLast(
              (row) => row.role === 'assistant' && !row.running && !row.error && row.content,
            )?.content
            if (!text) return toast(t('还没有完整回复', 'No completed reply'))
            await navigator.clipboard.writeText(text)
            toast(t('已复制', 'Copied'))
          } else if (name === 'fork' || name === 'side') {
            const row = (await call('chat.history', { id: c.id, n: 1 }))[0]
            if (!row) return toast(t('请先开始对话', 'Start a conversation first'))
            const branch = await call('chat.branch', { id: c.id, seq: row.seq })
            open(branch)
            if (name === 'side') await call('chat.send', { chatId: branch.id, prompt: arg })
          } else if (name === 'work') {
            const branch = await call('chat.transfer', { id: c.id, text: arg, files })
            open(branch)
            setFiles([])
          } else if (name === 'todo') navigate('todos', { todo: true, text: arg })
          else if (name === 'review' || name === 'recap') navigate('review')
          else navigate(name)
          forgetDraft(c.id, beforeSend)
          pendingDraft.current = null
          input((v) => (v === value ? replacement : v))
          await edit({ draft: '', ...(name === 'work' ? { draftAttachments: [] } : {}) })
        } catch (err) {
          toast(err)
        } finally {
          sending.current = false
        }
        return
      }
    }
    if (name === 'clear' || name === 'new') {
      if (c.mobile) return toast(t('请在手机上新建隔离会话', 'Start an isolated chat on your phone'))
      if (files.length) return toast(t('请先移除附件', 'Remove attachments first'))
      const { agent, host, scope, access, model, effort, cwd, board, tier } = c
      sending.current = true
      try {
        await create(
          c.work,
          { agent, host, scope, access, model, effort, cwd, board, tier },
          arg,
          false,
          async () => {
            if (priorKey.current !== contextKey) return
            // Only consume the issued command. A delayed creation may have
            // left enough time to type a new draft or select another file.
            sending.current = false
            const latest = renderedDraft.current
            if (latest.text !== value || latest.files !== JSON.stringify(files)) {
              persist()
              return
            }
            pendingDraft.current = null
            const blank = { draft: '', draftAttachments: [] }
            const consumed = stageDraft(c.id, contextKey, blank)
            inFlightDraft.current = { text: '', files: '[]' }
            input('')
            if (!(await edit(blank))) {
              forgetDraft(c.id, consumed)
              input((v) => v || value)
            }
          },
        )
      } finally {
        sending.current = false
      }
      return
    }
    if (name === 'timer' || name === 'schedule') {
      if (c.mobile || files.length)
        return toast(
          t('定时任务不接受手机会话或附件', 'Scheduling requires a desktop chat without attachments'),
        )
      const timer = timerDraft(arg)
      if (!timer) return toast(t('时间数值应在 1 到 36500 之间', 'Choose a duration from 1 to 36500'))
      input('')
      forgetDraft(c.id, beforeSend)
      pendingDraft.current = null
      void edit({ draft: '' })
      setScheduleDraft({
        ...timer,
        isTimer: name === 'timer',
      })
      return
    }
    const target = name === 'goal' && !nativeGoalCmd
    let body = target ? arg : prompt
    const action = arg.toLowerCase()
    if (target && ['pause', 'resume', 'clear', '暂停', '继续', '恢复', '清除'].includes(action)) {
      if (!g?.objective || g.status === 'cleared') return toast(t('没有可操作的目标', 'No goal to control'))
      const resume = ['resume', '继续', '恢复'].includes(action)
      const pause = ['pause', '暂停'].includes(action)
      if (resume && !busy) {
        if (g.status === 'complete') return toast(t('这个目标已完成', 'This goal is already complete'))
        body = g.objective
      } else {
        if (pause && !busy) return toast(t('目标未在执行', 'The goal is not running'))
        sending.current = true
        try {
          if (busy) {
            if (!(await control('goal', { status: pause ? 'paused' : resume ? 'active' : 'cleared' }))) return
          } else {
            await call('chat.goal', { chatId: c.id, status: 'cleared' })
            setLive(null)
            current.current = null
          }
          forgetDraft(c.id, beforeSend)
          pendingDraft.current = null
          input((v) => (v === value ? '' : v))
          await edit({ draft: '' })
        } catch (e) {
          toast(e)
        } finally {
          sending.current = false
        }
        return
      }
    }
    if (target && (!structuredGoal || busy || !body)) {
      toast(
        !structuredGoal
          ? t('Goal 支持本机 Codex 与 DSH。', 'Goal requires local Codex or DSH.')
          : busy
            ? t('请等待当前任务结束后再设置目标。', 'Set a goal once this turn finishes.')
            : t('请输入目标。', 'Enter a goal.'),
      )
      return
    }
    sending.current = true
    try {
      if (busy || (!busy && !target && queued.length > 0)) {
        if (busy && (forceSteer || c.mobile || busyMode === 'steer') && !files.length && !references.length) {
          if (!(await control('steer', { text: prompt }))) return
        } else {
          if (queued.length >= 24) {
            toast(t('队列已满（最多 24 条消息），请先处理现有排队消息。', 'Queue is full (maximum 24 messages).'))
            return
          }
          let expectedRunId = ''
          if (busy) {
            expectedRunId = current.current?.id || ''
            if (!expectedRunId) {
              const latest = (await call('chat.history', { id: c.id, n: 1 }))?.[0]
              if (latest?.running) {
                current.current = latest
                expectedRunId = latest.id
              }
            }
          }
          await call('chat.queue', {
            chatId: c.id,
            ...(busy ? { expectedRunId } : { allowPaused: true }),
            prompt,
            attachments: files,
            ...(references.length
              ? {
                  references: references.map(({ id, version, title, isPrivate }) => ({
                    id,
                    version,
                    title,
                    isPrivate,
                  })),
                }
              : {}),
          })
        }
      } else
        await call('chat.send', {
          chatId: c.id,
          prompt: body,
          ...(references.length
            ? { references: references.map(({ id, version }) => ({ id, version })) }
            : {}),
          attachments: files,
          goal: target ? body : undefined,
        })
      sentHistoryRef.current = [prompt, ...sentHistoryRef.current.filter((x) => x !== prompt)].slice(0, 64)
      recallIndexRef.current = -1
      heldDraftRef.current = ''
      forgetDraft(c.id, beforeSend)
      pendingDraft.current = null
      input((v) => (v === value ? '' : v))
      setFiles((previous) => previous.filter((f) => !files.includes(f)))
      if (references.length) chooseMemories([])
      if (activeNow.current) form.current?.focus()
    } catch (e) {
      if(references.length && ['write_conflict','invalid_scope'].includes(e.message))
        toast(t('所选记忆已更新或不可用。草稿已保留，请移除后重新选择。','Selected memories changed or became unavailable. Your draft is saved. Remove them and select again.'))
      else toast(e)
    } finally {
      sending.current = false
    }
  }
  sendRef.current = send
  async function attach() {
    if (isMobile) return
    const list = await run('pick', { multi: true, chatId: c.id })
    if (!list?.length) return
    setFiles((old) => [...new Set([...old, ...list])])
  }
  async function dropFiles(e: React.DragEvent) {
    if (!e.dataTransfer.files.length) return
    e.preventDefault()
    e.stopPropagation()
    if (isMobile) {
      toast(t('此会话不接收本机附件', 'This session cannot access local files.'))
      return
    }
    try {
      const paths = Array.from(e.dataTransfer.files as FileList, (f) =>
        (window as any).jarvis.path(f, c.id),
      ).filter(Boolean)
      if (!paths.length) return
      setFiles((old) => [...new Set([...old, ...paths])])
    } catch (error) {
      toast(error)
    }
  }
  async function pasteFiles(e: React.ClipboardEvent<HTMLTextAreaElement>) {
    const images = clipboardImages(e.clipboardData)
    if (!images.length) return
    e.preventDefault()
    if (isMobile) {
      toast(t('此会话不接收本机附件', 'This session cannot access local files.'))
      return
    }
    try {
      const added: string[] = []
      for (const [index, file] of images.entries()) {
        const mime = file.type || 'image/png'
        const ext = (mime.split('/')[1] || 'png').replace(/[^a-z0-9]/gi, '') || 'png'
        const name = file.name || `clipboard-${Date.now()}-${index}.${ext === 'jpeg' ? 'jpg' : ext}`
        const base64 = await readBase64(file)
        const pasted = await call('files.paste', { chatId: c.id, name, mime, base64 })
        const filePath = typeof pasted === 'string' ? pasted : pasted?.file || pasted?.path
        if (filePath) added.push(filePath)
      }
      if (added.length) setFiles((old) => [...new Set([...old, ...added])])
    } catch (error) {
      toast(error)
    }
  }
  async function resumeGoal() {
    if (sending.current || busy || clearing || !structuredGoal || !g?.objective) return
    if (g.status === 'complete') return toast(t('这个目标已完成', 'This goal is already complete'))
    const keepText = value
    const keepFiles = files
    sending.current = true
    try {
      if (keepText || keepFiles.length) {
        pendingDraft.current = { draft: keepText, draftAttachments: keepFiles }
      }
      await call('chat.send', { chatId: c.id, prompt: g.objective, goal: g.objective })
      if (keepText || keepFiles.length) {
        const nextDraft = { draft: keepText, draftAttachments: keepFiles }
        const entry = stageDraft(c.id, priorKey.current, nextDraft)
        inFlightDraft.current = { text: keepText, files: JSON.stringify(keepFiles) }
        pendingDraft.current = null
        const saved = await edit(nextDraft)
        if (!saved) forgetDraft(c.id, entry)
      }
    } catch (err) {
      toast(err)
    } finally {
      sending.current = false
    }
  }
  const g = live?.running ? live.goal : c.goal || live?.goal
  // Keep the transcript memoized while editing. Shortcuts are drafts only,
  // and never replace a message that was already in the composer.
  const startHere = useRef({ editContext, value })
  startHere.current = { editContext, value }
  const clientLocked = busy || !!queued.length
  const localWork = c.work && !c.mobile && !c.host
  const welcome = useMemo(
    () =>
      localWork &&
      (split ? (
        <div className="j-center j-empty j-empty-compact">
          <Logo name={c.agent} size={32} />
          <small>{labels[c.agent]}</small>
        </div>
      ) : (
        <div className="j-center j-empty work-intro">
          <div className="work-clients" role="group" aria-label={t('选择客户端', 'Choose a client')}>
            {['codex', 'antigravity', 'claude', 'dsh'].map((agent) => (
              <button
                key={agent}
                disabled={clientLocked}
                aria-pressed={agent === c.agent}
                onClick={() => {
                  if (agent !== c.agent)
                    startHere.current.editContext({ agent, access: 'read', model: '', effort: '' })
                  else form.current?.focus()
                }}
              >
                <Logo name={agent} size={36} />
                <span>{labels[agent]}</span>
              </button>
            ))}
          </div>
          <h2>{t('今天要完成什么？', 'What shall we build?')}</h2>
          <div className="work-suggestions">
            {(
              [
                [
                  BookMarked,
                  t('理解项目', 'Explore project'),
                  t(
                    '请阅读项目结构，并概括主要模块及其关系。',
                    'Explore this project and summarize how its main modules fit together.',
                  ),
                ],
                [
                  CheckCircle,
                  t('检查改动', 'Review changes'),
                  t(
                    '请审查当前工作区的改动，按严重程度列出问题及验证方式。',
                    'Review the current changes for issues. Sort by impact and include verification steps.',
                  ),
                ],
                [
                  CheckSquare,
                  t('拆解任务', 'Plan a task'),
                  t(
                    '请将以下工作拆为可执行步骤，并给出每一步的验收标准。\n',
                    'Break this work into actionable steps with acceptance criteria.\n',
                  ),
                ],
              ] as const
            ).map(([Icon, title, prompt]) => (
              <button
                key={title}
                disabled={clientLocked}
                onClick={() => {
                  const previous = startHere.current.value
                  draft(previous ? previous + '\n' + prompt : prompt)
                }}
              >
                <Icon size={13} />
                {title}
              </button>
            ))}
          </div>
        </div>
      )),
    [localWork, split, clientLocked, c.agent, t, draft],
  )
  return (
    <div
      className="j-chat"
      onDragOver={(e) => {
        if (e.dataTransfer.types.includes('Files')) e.preventDefault()
      }}
      onDrop={dropFiles}
    >
      {c.work &&
        (split ? (
          <div className="work-head-split j-line">
            <div
              className="pane-title j-line"
              onPointerDown={(e) => {
                // Activate on a completed click or drop, never on a cancelled drag.
                e.stopPropagation()
                onPaneDrag?.(e, c.id)
              }}
              onClick={() => onPaneFocus?.(c)}
            >
              <Logo size={16} name={c.agent} />
              <span className="truncate grow">{c.title || labels[c.agent]}</span>
              <span className="pane-title-gap" aria-hidden="true" />
              <button
                className="ic"
                aria-label={t('关闭分屏', 'Close pane')}
                onMouseDown={(e) => e.preventDefault()}
                onClick={(e) => {
                  e.stopPropagation()
                  onPaneClose?.(c.id)
                }}
              >
                <X />
              </button>
            </div>
            <div className="pane-split-mode" role="group" aria-label={t('工作模式', 'Work mode')}>
              <button
                type="button"
                className={'ic' + (mode === 'chat' ? ' chosen' : '')}
                aria-pressed={mode === 'chat'}
                title={t('聊天', 'Chat')}
                onClick={() => switchMode('chat')}
              >
                <MessageCircle size={14} />
              </button>
              <button
                type="button"
                className={'ic' + (mode === 'cli' ? ' chosen' : '')}
                aria-pressed={mode === 'cli'}
                title={t('终端', 'Terminal')}
                onClick={() => {
                  switchMode('cli')
                  keepAlive?.(c.id)
                  launch(true)
                }}
              >
                <SquareTerminal size={14} />
              </button>
            </div>
          </div>
        ) : (
          <div className="work-head j-line">
            <div className="j-line compact">
              <Logo name={c.agent} />
              <select
                aria-label="Agent"
                disabled={busy || !!queued.length}
                value={c.agent}
                onChange={(e) => editContext({ agent: e.target.value, access: 'read', model: '', effort: '' })}
              >
                {Object.keys(labels)
                  .filter((k) => k !== 'orca' && !(c.host && k === 'dsh'))
                  .map((k) => (
                    <option key={k} value={k}>
                      {labels[k]}
                    </option>
                  ))}
              </select>
              <button
                className="ic"
                onClick={() => create(true, { agent: c.agent, host: c.host, cwd: c.cwd, board: c.board })}
                title={t('新对话', 'New chat')}
              >
                <SquarePen />
                <span>{t('新对话', 'New chat')}</span>
              </button>
            </div>
            <div data-tour="workModes">
              <Seg
                items={[
                  ['chat', t('聊天', 'Chat')],
                  ['cli', t('终端', 'Terminal')],
                  ...(c.host || c.mobile ? [] : [['desktop', 'Desktop']]),
                ]}
                value={mode}
                set={(v) => {
                  switchMode(v)
                  if (v === 'cli') {
                    keepAlive?.(c.id)
                    launch(true)
                  }
                }}
              />
            </div>
            <div className="j-line work-actions">
              {!c.host && (
                <button
                  className="j-btn"
                  title={t('Orca 终端', 'Orca terminal')}
                  data-qa="orca-client"
                  onClick={() => {
                    confirmTerminal(c.id, () => {
                      stageCommand({ agent: 'orca', switch: true })
                      keepAlive?.(c.id)
                      launch(true)
                      switchMode('cli')
                    })
                  }}
                >
                  <Layers />
                  <span>Orca</span>
                </button>
              )}
              <button
                className="j-btn"
                data-tour="board"
                onClick={() => overlay('board', c)}
                title={t('公告板', 'Board')}
              >
                <ClipboardList />
                <span>{t('公告板', 'Board')}</span>
              </button>
              <button
                className="j-btn"
                title={t('账号与用量', 'Account and usage')}
                onClick={() => pop('usage')}
              >
                <Gauge />
                <span>{t('用量', 'Usage')}</span>
              </button>
            </div>
          </div>
        ))}
      {terminal && (
        <div className="j-term" hidden={mode !== 'cli'}>
          <Suspense fallback="…">
            <Terminal
              key={[c.id, c.agent, c.access, c.cwd].join(':')}
              c={c}
              stage={stage}
              consume={() => stageCommand(null)}
              active={mode === 'cli' && active}
            />
          </Suspense>
        </div>
      )}
      {mode === 'desktop' && !c.host && !c.mobile && c.work && (
        <DesktopUI
          key={desktop}
          c={c}
          client={desktop}
          choose={setDesktop}
          text={value}
          edit={input}
          fileCount={files.length}
          back={() => switchMode('chat')}
          settings={() => overlay('settings', 'agents')}
          active={active}
          visible={visible}
          busy={busy}
          t={t}
        />
      )}
      <div className="j-chat" data-transcript-id={c.id} hidden={mode !== 'chat'}>
        <Transcript
          c={transcriptChat}
          welcome={welcome}
          recover={recover}
          live={live}
          control={control}
          draft={draft}
          quote={quote}
          form={form}
          reveal={initial?.receipt ? initial : undefined}
          finder={finder}
          active={active && showTranscript}
          visible={showTranscript}
          onUserHistory={syncUserHistory}
        />
        <div className="j-foot">
          {g?.objective && g.status !== 'cleared' && (
            <div className="j-line goal" role="status" title={g.objective}>
              <Target />
              {!busy && g.status === 'active' ? t('已中断', 'Interrupted') : statusText(g.status, t)}
              <span className="grow truncate">{g.objective}</span>
              {!!g.seconds && <small>{g.seconds} s</small>}
              {!!g.usage && <small>{Number(g.usage).toLocaleString()} tokens</small>}
              {busy && (
                <button
                  className="ic"
                  title={g.status === 'paused' ? t('继续目标', 'Resume goal') : t('暂停目标', 'Pause goal')}
                  onClick={() => control('goal', { status: g.status === 'paused' ? 'active' : 'paused' })}
                >
                  {g.status === 'paused' ? <Play /> : <Pause />}
                </button>
              )}
              {!busy &&
                structuredGoal &&
                g &&
                ['blocked', 'paused', 'active', 'usageLimited', 'budgetLimited'].includes(g.status) && (
                  <button
                    className="ic"
                    disabled={clearing}
                    title={t('继续目标', 'Resume goal')}
                    aria-label={t('继续目标', 'Resume goal')}
                    onClick={() => void resumeGoal()}
                  >
                    <RotateCw />
                  </button>
                )}
              <button
                className="ic"
                disabled={clearing}
                title={t('清除目标', 'Clear goal')}
                onClick={async () => {
                  if (busy) return control('goal', { status: 'cleared' })
                  clearBusy(true)
                  try {
                    await call('chat.goal', { chatId: c.id, status: 'cleared' })
                    setLive(null)
                    current.current = null
                  } catch (err) {
                    toast(err)
                  } finally {
                    clearBusy(false)
                  }
                }}
              >
                <X />
              </button>
            </div>
          )}
          <SessionScheduleBar c={c} t={t} onEdit={(job) => setScheduleDraft(job)} />
          {!!queued.length && (
            <section
              className="j-queue-panel"
              data-qa="queue-panel"
              aria-label={t('排队消息', 'Queued messages')}
            >
              <header className="j-line j-queue-head">
                <small className="grow">
                  {queuePaused
                    ? t('队列已暂停', 'Queue paused')
                    : busy
                      ? t('排队等待中', 'Up next')
                      : t('待发送队列', 'Pending queue')}{' '}
                  · <b>{queued.length}</b>/24
                </small>
                <button
                  type="button"
                  className="j-flat j-queue-pause"
                  data-qa="queue-pause-toggle"
                  onClick={() => run('chat.queuePause', { chatId: c.id, paused: !queuePaused })}
                >
                  {queuePaused ? <Play size={12} /> : <Pause size={12} />}
                  <span>{queuePaused ? t('恢复队列', 'Resume') : t('暂停队列', 'Pause')}</span>
                </button>
              </header>
              <div className="j-queue-list">
                {queued.map((item: any, idx: number) => {
                  const isEditing = editingQueueId === item.id
                  const isSteering = steeringQueueId === item.id
                  const canSteerItem =
                    busy &&
                    !isMobile &&
                    !item.unconfirmed &&
                    !(item.attachments?.length) &&
                    !(item.references?.length) &&
                    !isSteering
                  return (
                    <div
                      className={
                        'j-line j-queued' +
                        (dragOverQueueId === item.id ? ' drag-over' : '') +
                        (item.unconfirmed ? ' unconfirmed' : '')
                      }
                      key={item.id}
                      data-queue-id={item.id}
                      draggable={!isEditing && !isSteering}
                      onDragStart={(e) => {
                        setDragQueueId(item.id)
                        e.dataTransfer.effectAllowed = 'move'
                        e.dataTransfer.setData('text/plain', item.id)
                      }}
                      onDragOver={(e) => {
                        if (!dragQueueId || dragQueueId === item.id) return
                        e.preventDefault()
                        e.dataTransfer.dropEffect = 'move'
                        if (dragOverQueueId !== item.id) setDragOverQueueId(item.id)
                      }}
                      onDragLeave={() => {
                        if (dragOverQueueId === item.id) setDragOverQueueId(null)
                      }}
                      onDrop={(e) => {
                        e.preventDefault()
                        const fromId = dragQueueId || e.dataTransfer.getData('text/plain')
                        setDragQueueId(null)
                        setDragOverQueueId(null)
                        if (fromId && fromId !== item.id) {
                          void run('chat.queueReorder', { chatId: c.id, id: fromId, targetId: item.id })
                        }
                      }}
                      onDragEnd={() => {
                        setDragQueueId(null)
                        setDragOverQueueId(null)
                      }}
                    >
                      <span className="j-queue-drag" title={t('拖动排序', 'Drag to reorder')}>
                        <GripVertical size={13} />
                      </span>
                      {isEditing ? (
                        <form
                          className="j-line grow j-queue-edit-form"
                          onSubmit={async (e) => {
                            e.preventDefault()
                            const trimmed = editingQueueText.trim()
                            if (!trimmed) return
                            if (await run('chat.queueEdit', { chatId: c.id, id: item.id, prompt: trimmed })) {
                              setEditingQueueId(null)
                              setEditingQueueText('')
                            }
                          }}
                        >
                          <input
                            className="grow"
                            autoFocus
                            value={editingQueueText}
                            onChange={(e) => setEditingQueueText(e.target.value)}
                            onKeyDown={(e) => {
                              if (e.key === 'Escape') {
                                e.preventDefault()
                                setEditingQueueId(null)
                                setEditingQueueText('')
                              }
                            }}
                          />
                          <button type="submit" className="ic" title={t('保存', 'Save')}>
                            <Check size={14} />
                          </button>
                          <button
                            type="button"
                            className="ic"
                            title={t('取消', 'Cancel')}
                            onClick={() => {
                              setEditingQueueId(null)
                              setEditingQueueText('')
                            }}
                          >
                            <X size={14} />
                          </button>
                        </form>
                      ) : (
                        <>
                          <small className="j-queue-tag">
                            {item.unconfirmed
                              ? t('待确认', 'Unconfirmed')
                              : queuePaused
                                ? t('已暂停', 'Paused')
                                : busy
                                  ? t('排队中', 'Queued')
                                  : t('待发送', 'Pending')}
                          </small>
                          <span className="grow truncate" title={item.prompt}>
                            {item.prompt}
                          </span>
                          {!!item.attachments?.length && (
                            <small className="j-queue-meta" title={t('附件', 'Attachments')}>
                              <FileText size={13} /> {item.attachments.length}
                            </small>
                          )}
                          {!!item.references?.length && (
                            <small className="j-queue-meta" title={t('已附记忆', 'Attached memories')}>
                              <BookMarked size={13} /> {item.references.length}
                            </small>
                          )}
                          {canSteerItem && (
                            <button
                              type="button"
                              className="j-flat j-queue-steer"
                              data-qa="queue-steer"
                              title={t('立即引导当前回复', 'Steer current turn with this item')}
                              onClick={async () => {
                                setSteeringQueueId(item.id)
                                try {
                                  const res = await call('chat.queueSteer', {
                                    chatId: c.id,
                                    id: item.id,
                                    runId: current.current?.id,
                                  })
                                  if (!res?.steered) {
                                    toast(
                                      t(
                                        '未收到引导回执，已保留在队列中并暂停队列',
                                        'Steer unconfirmed. Item kept in queue.',
                                      ),
                                    )
                                  }
                                } catch (err) {
                                  toast(err)
                                } finally {
                                  setSteeringQueueId(null)
                                }
                              }}
                            >
                              <CornerDownRight size={13} />
                              <span>{t('立即引导', 'Steer')}</span>
                            </button>
                          )}
                          {!busy && (
                            <button
                              type="button"
                              className="ic"
                              data-qa="queue-resume"
                              title={t('发送这条消息', 'Send message')}
                              onClick={() => run('chat.resumeQueue', { chatId: c.id, id: item.id })}
                            >
                              <Send size={13} />
                            </button>
                          )}
                          <button
                            type="button"
                            className="ic"
                            data-qa="queue-up"
                            disabled={idx === 0}
                            title={t('上移', 'Move up')}
                            onClick={() =>
                              run('chat.queueReorder', { chatId: c.id, id: item.id, toIndex: idx - 1 })
                            }
                          >
                            <ArrowUp size={13} />
                          </button>
                          <button
                            type="button"
                            className="ic"
                            data-qa="queue-down"
                            disabled={idx === queued.length - 1}
                            title={t('下移', 'Move down')}
                            onClick={() =>
                              run('chat.queueReorder', { chatId: c.id, id: item.id, toIndex: idx + 1 })
                            }
                          >
                            <ArrowDown size={13} />
                          </button>
                          <button
                            type="button"
                            className="ic"
                            data-qa="queue-edit"
                            title={t('编辑', 'Edit')}
                            onClick={() => {
                              setEditingQueueId(item.id)
                              setEditingQueueText(item.prompt)
                            }}
                          >
                            <Pencil size={13} />
                          </button>
                          <button
                            type="button"
                            className="ic"
                            data-qa="queue-to-draft"
                            title={t('取回到输入框', 'Move back to draft')}
                            onClick={async () => {
                              try {
                                await persist()
                                const res = await call('chat.queueMoveToDraft', {
                                  chatId: c.id,
                                  id: item.id,
                                })
                                if (res?.chat) {
                                  input(res.chat.draft || item.prompt)
                                  setFiles(res.chat.draftAttachments || [])
                                  if (Array.isArray(res.references) && res.references.length) {
                                    chooseMemories((old) => {
                                      const ids = new Set(old.map((m) => m.id))
                                      return [
                                        ...old,
                                        ...res.references.filter((m: any) => !ids.has(m.id)),
                                      ]
                                    })
                                  }
                                  form.current?.focus()
                                }
                              } catch (err) {
                                toast(err)
                              }
                            }}
                          >
                            <Undo size={13} />
                          </button>
                          <button
                            type="button"
                            className="ic"
                            data-qa="queue-delete"
                            title={t('移出队列', 'Remove from queue')}
                            onClick={() => run('chat.dequeue', { chatId: c.id, id: item.id })}
                          >
                            <X size={13} />
                          </button>
                        </>
                      )}
                    </div>
                  )
                })}
              </div>
            </section>
          )}
          {!c.work &&
            !c.mobile &&
            active &&
            (voiceDock?.active || voiceDock?.finishingInChat) &&
            voiceDock.chatId === c.id && (
              <VoiceRibbonBar
                lang={lang}
                chatId={c.id}
                sandbox={boot?.sandbox}
                close={voiceDock.close}
                inline
              />
            )}
          <div className="j-composer" data-tour="composer">
            {!!references.length && (
              <div className="j-files" data-qa="chosen-memories">
                {references.map((m) => (
                  <button
                    key={m.id}
                    title={m.title}
                    onClick={() => {
                      const next = references.filter((x) => x.id !== m.id)
                      chooseMemories(next)
                      if (c.draftReferences?.length) void edit({ draftReferences: next })
                    }}
                  >
                    {m.isPrivate ? <Lock /> : <BookMarked />}
                    <span className="truncate">{m.title}</span>
                    <X />
                  </button>
                ))}
              </div>
            )}
            {files.length > 0 && (
              <div className="j-files">
                {files.map((f) => (
                  <button key={f} title={f} onClick={() => setFiles(files.filter((v) => v !== f))}>
                    <FileText />
                    {basename(f)}
                    <X />
                  </button>
                ))}
              </div>
            )}
            {palette.menu}
            {!palette.open && mention.menu}
            {menu === 'remote-memory' && c.host && (
              <div
                className="j-remote-pop"
                role="dialog"
                aria-label={t('远程主机无法使用记忆', 'Remote hosts cannot access local Jarvis memory')}
              >
                <div className="j-line">
                  <ShieldCheck size={16} />
                  <strong>
                    {t('远程主机无法使用记忆', 'Remote hosts cannot access local Jarvis memory')}
                  </strong>
                  <span className="grow" />
                  <button
                    type="button"
                    className="ic"
                    aria-label={t('关闭', 'Close')}
                    onClick={() => pop('')}
                  >
                    <X size={14} />
                  </button>
                </div>
                <p>
                  {t(
                    '为保护隐私，远程服务器上的对话不会读取或同步 Jarvis 本机记忆。',
                    'For privacy, conversations on remote servers never access local Jarvis memory.',
                  )}
                </p>
              </div>
            )}
            <textarea
              ref={form}
              aria-label="Message"
              onFocus={(e) => {
                setCaret(e.currentTarget.selectionStart ?? e.currentTarget.value.length)
                mention.focus(true)
                if (/^\s*([/／]|\$)/.test(e.currentTarget.value)) palette.focus(true)
              }}
              onBlur={() => {
                palette.focus(false)
                mention.focus(false)
              }}
              onClick={(e) => setCaret(e.currentTarget.selectionStart ?? e.currentTarget.value.length)}
              onSelect={(e) => setCaret(e.currentTarget.selectionStart ?? e.currentTarget.value.length)}
              aria-controls={
                palette.expanded ? palette.id : mention.expanded ? mention.id : undefined
              }
              aria-activedescendant={
                palette.expanded
                  ? palette.id + palette.index
                  : mention.expanded
                    ? mention.id + mention.index
                    : undefined
              }
              spellCheck={false}
              placeholder={
                busy
                  ? busyMode === 'steer' && !files.length && !references.length
                    ? t('补充本轮指令，Enter 发送', 'Steer this turn')
                    : t('当前回复结束后发送，Ctrl+Enter 补充本轮', 'Send after this turn · Ctrl+Enter to steer')
                  : c.work
                    ? t('随心输入，@ 引用文件，/ 使用命令', 'Message, @ files, / commands')
                    : t('问问 Jarvis，@ 引用文件，/ 使用命令', 'Ask Jarvis, @ files, / commands')
              }
              value={value}
              onPaste={(e) => void pasteFiles(e)}
              onChange={(e) => {
                const nextVal = e.target.value
                const pos = e.currentTarget.selectionStart ?? nextVal.length
                recallIndexRef.current = -1
                setCaret(pos)
                if (/^\s*([/／]|\$)/.test(nextVal) && e.currentTarget === document.activeElement)
                  palette.focus(true)
                if (e.currentTarget === document.activeElement) mention.focus(true)
                input(nextVal)
              }}
              onCompositionStart={() => {
                composing.current = true
              }}
              onCompositionEnd={() => {
                composing.current = false
              }}
              onKeyDown={(e) => {
                if (composing.current || e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return
                if (e.key === 'Enter' && e.ctrlKey && !e.altKey && !e.metaKey && !e.repeat && !e.shiftKey && busy) {
                  e.preventDefault()
                  void send(true)
                  return
                }
                if (e.key === 'Enter' && (e.ctrlKey || e.altKey || e.metaKey || e.repeat)) {
                  e.preventDefault()
                  return
                }
                if (palette.key(e)) return
                if (mention.key(e)) return
                // Empty-box ↑ / ↓ message history recall (Mac parity)
                if (
                  (e.key === 'ArrowUp' || e.key === 'ArrowDown') &&
                  !e.altKey &&
                  !e.ctrlKey &&
                  !e.metaKey &&
                  !e.shiftKey &&
                  !palette.open &&
                  !mention.open &&
                  (value === '' || recallIndexRef.current >= 0)
                ) {
                  const history = sentHistoryRef.current
                  if (history.length > 0) {
                    if (e.key === 'ArrowUp') {
                      if (recallIndexRef.current < 0) heldDraftRef.current = value
                      const nextIdx = Math.min(history.length - 1, recallIndexRef.current + 1)
                      recallIndexRef.current = nextIdx
                      const recalled = history[nextIdx]
                      input(recalled)
                      setCaret(recalled.length)
                      e.preventDefault()
                      return
                    }
                    if (e.key === 'ArrowDown' && recallIndexRef.current >= 0) {
                      const nextIdx = recallIndexRef.current - 1
                      recallIndexRef.current = nextIdx
                      const nextText = nextIdx < 0 ? heldDraftRef.current : history[nextIdx]
                      input(nextText)
                      setCaret(nextText.length)
                      e.preventDefault()
                      return
                    }
                  }
                }
                if (e.key === 'Enter' && !e.shiftKey) {
                  e.preventDefault()
                  if (!e.repeat) void send()
                }
              }}
            />
            <div className="j-line j-toolbar">
              <div className="j-line j-toolbar-tools">
                {!isMobile && (
                  <button
                    className="ic"
                    title={isRemote ? t('上传文件到远程主机', 'Upload files to remote host') : t('添加附件', 'Add files')}
                    onClick={attach}
                  >
                    <Plus />
                  </button>
                )}
                <button
                  disabled={busy || c.mobile || !!queued.length}
                  className="j-flat"
                  title={t('访问权限', 'Permissions')}
                  onClick={() => pop('access')}
                >
                  {c.access === 'read' ? (
                    <ShieldCheck />
                  ) : c.access === 'workspace' ? (
                    <SquarePen />
                  ) : (
                    <LockOpen />
                  )}
                  <span>
                    {c.access === 'read'
                      ? ['claude', 'antigravity'].includes(c.agent)
                        ? t('规划模式', 'Plan mode')
                        : t('只读', 'Read only')
                      : c.access === 'workspace'
                        ? t('工作区', 'Workspace')
                        : t('完全访问', 'Full access')}
                  </span>
                </button>
                {c.host ? (
                  <button
                    type="button"
                    className="j-flat j-remote-badge"
                    data-qa="remote-host-badge"
                    aria-expanded={menu === 'remote-memory'}
                    aria-label={t('远程主机无法使用记忆', 'Remote hosts cannot access local Jarvis memory')}
                    title={t('远程主机无法使用记忆', 'Remote hosts cannot access local Jarvis memory')}
                    onClick={() => pop(menu === 'remote-memory' ? '' : 'remote-memory')}
                  >
                    <Server size={15} />
                    <span>{t('远程主机', 'Remote host')}</span>
                    <Info size={14} />
                  </button>
                ) : (
                  <button
                    disabled={restricted || busy || !!queued.length}
                    data-tour="scope"
                    className="j-flat"
                    onClick={() => pop('memory')}
                    title={t('记忆范围', 'Memory scope')}
                  >
                    <Brain />
                    <span>
                      {c.scope === 'all'
                        ? t('全部记忆', 'All memory')
                        : c.scope === 'work'
                          ? t('记忆 · 工作', 'Work memory')
                          : c.scope === 'combined'
                            ? t('非私密记忆', 'Non-private memory')
                            : t('不使用记忆', 'No memory')}
                    </span>
                  </button>
                )}
                {c.work && !restricted && (
                  <button
                    className="ic j-context-files"
                    onClick={() => pop('context')}
                    title={t('附件与上下文', 'Files and context')}
                    data-qa="context-files"
                  >
                    <Paperclip />
                    {!!files.length && <b>{files.length}</b>}
                  </button>
                )}
                {c.work && (
                  <button
                    className="ic j-cli-action"
                    title={t('CLI 执行记录', 'CLI activity')}
                    onClick={() => pop('raw')}
                  >
                    <SquareTerminal />
                  </button>
                )}
                <button
                  className="ic"
                  data-qa="find-in-chat"
                  title={t('在对话中查找', 'Find in chat') + ' · Ctrl+F'}
                  onClick={() => finder.current?.show()}
                >
                  <Search />
                </button>
                {!c.work && !c.mobile && (
                  <>
                    <button
                      className="ic"
                      data-qa="chat-team"
                      title={t('多智能体协作', 'Agent teams')}
                      onClick={() => overlay('team', c)}
                    >
                      <Users />
                    </button>
                    <button
                      className="ic"
                      data-qa="chat-board"
                      title={t('共享公告板', 'Shared board')}
                      onClick={() => overlay('board', c)}
                    >
                      <Layers />
                    </button>
                  </>
                )}
                {!c.work && !c.mobile && (
                  <button
                    className={
                      'ic' +
                      ((voiceDock?.active || voiceDock?.finishingInChat) && voiceDock.chatId === c.id
                        ? ' chosen'
                        : '')
                    }
                    aria-pressed={!!((voiceDock?.active || voiceDock?.finishingInChat) && voiceDock.chatId === c.id)}
                    title={t('语音对话', 'Voice chat')}
                    onClick={toggleVoiceDock}
                  >
                    <Mic />
                  </button>
                )}
              </div>
              <div className="j-line j-toolbar-end">
                {busy && !c.mobile && (
                  <select
                    data-qa="busy-mode"
                    disabled={!!files.length || !!references.length}
                    aria-label={t('发送方式', 'Send mode')}
                    value={files.length || references.length ? 'queue' : busyMode}
                    onChange={(e) => modeForTurn(e.target.value)}
                    style={{
                      background: 'var(--hover)',
                      color: 'var(--text)',
                      fontSize: 12,
                      padding: '4px 7px',
                      borderRadius: 9,
                      border: '1px solid var(--line)',
                    }}
                  >
                    <option value="queue">{t('排队', 'Queue')}</option>
                    <option value="steer">{t('补充本轮', 'Steer')}</option>
                  </select>
                )}
                <button
                  className="j-flat j-model"
                  disabled={busy || c.mobile || !!queued.length}
                  onClick={() => pop('model')}
                >
                  <Logo name={c.agent} size={17} />
                  <span className="truncate">
                    {modelCatalog.models.find((m) => m.id === (c.model || configuredModel))?.name ||
                      c.model ||
                      configuredModel ||
                      labels[c.agent]}
                  </span>
                  {!!c.effort && <small>{effortName(c.effort, t)}</small>}
                  <ChevronDown />
                </button>
                {c.agent === 'codex' &&
                  !c.host &&
                  !c.mobile &&
                  supportsFastTier(c.agent, modelCatalog.speeds, c.host, c.mobile) && (
                  <button
                    type="button"
                    className={'j-flat j-speed-pill' + (c.tier === 'fast' ? ' fast' : '')}
                    data-qa="chat-speed"
                    disabled={busy || !!queued.length}
                    aria-pressed={c.tier === 'fast'}
                    title={
                      c.tier === 'fast'
                        ? t('快速模式（点击恢复标准速度）', 'Fast mode (click for standard)')
                        : t('标准速度（点击切换快速模式）', 'Standard speed (click for fast mode)')
                    }
                    onClick={() => void saveEdit({ tier: c.tier === 'fast' ? '' : 'fast' })}
                  >
                    <Zap size={13} />
                    <span>{c.tier === 'fast' ? t('快', 'Fast') : t('标准', 'Std')}</span>
                  </button>
                )}
                {busy && (
                  <button className="j-send" title={t('停止', 'Stop')} onClick={() => control('stop')}>
                    <Square fill="currentColor" size={14} />
                  </button>
                )}
                {(!busy || value.trim()) && (
                  <button
                    data-qa="send"
                    className="j-send"
                    disabled={!value.trim()}
                    onClick={() => void send()}
                    title={t('发送', 'Send')}
                  >
                    <ArrowUp />
                  </button>
                )}
              </div>
            </div>
          </div>
          {c.work && (
            <div className="j-line j-status">
              <button className="j-flat" onClick={() => pop('host')}>
                <Monitor />
                <span className="truncate">{c.host ? hostLabel(c.host, false) : boot.host}</span>
              </button>
              <button
                className="j-flat"
                disabled={busy || !!c.host || !!queued.length}
                onClick={async () => {
                  const cwd = await run('pick', { directory: true })
                  if (cwd) editContext({ cwd })
                }}
              >
                <Folder />
                <span className="truncate">{c.host?.cwd || basename(c.cwd) || 'Workspace'}</span>
              </button>
              <span className="grow" />
              <button data-tour="team" className="j-flat" onClick={() => overlay('team', c)}>
                <Link />
                {t('多智能体', 'Team')} · {c.id.slice(0, 8).toUpperCase()}
              </button>
            </div>
          )}
        </div>
      </div>
      {['usage', 'mcp', 'tools', 'skills', 'raw', 'speed', 'diff'].includes(menu) && (
        <CommandPanel
          kind={menu}
          c={c}
          close={() => pop('')}
          show={pop}
          overlay={overlay}
          edit={saveEdit}
          t={t}
          insert={(text) => {
            pop('')
            draft(text)
            requestAnimationFrame(() => form.current?.focus())
          }}
        />
      )}
      {menu === 'mention' && !restricted && (
        <WorkspacePicker
          key={c.id + c.cwd}
          c={c}
          t={t}
          initialQuery={mentionQuery}
          attach={() => {
            setMentionQuery('')
            pop('')
            void attach()
          }}
          close={() => {
            setMentionQuery('')
            pop('')
          }}
          add={(file) => {
            setFiles((old) => [...new Set([...old, file])])
            setMentionQuery('')
            pop('')
            requestAnimationFrame(() => form.current?.focus())
          }}
        />
      )}
      {scheduleDraft && (
        <ScheduleEditorModal
          c={c}
          initial={scheduleDraft}
          t={t}
          close={() => setScheduleDraft(null)}
        />
      )}
      {menu === 'help' && (
        <Modal title={t('命令与快捷键', 'Commands and shortcuts')} close={() => pop('')}>
          <p>
            Ctrl + F　{t('在对话中查找', 'Find in chat')} · Ctrl + L　{t('输入消息', 'Focus message')} · Ctrl
            + K　{t('搜索', 'Search')} · Shift + Enter　
            {t('换行', 'New line')}
          </p>
          {palette.list.map((item) => {
            const Icon = item.Icon
            return (
              <button
                className="j-option"
                key={item.name}
                onClick={() => {
                  pop('')
                  draft('/' + item.name + ' ')
                  requestAnimationFrame(() => form.current?.focus())
                }}
              >
                <Icon size={16} />
                <b>/{item.name}</b>
                <span className="grow" />
                {t(item.zh, item.en)}
              </button>
            )
          })}
        </Modal>
      )}
      {menu === 'context' && (
        <Modal title={t('会话信息', 'Conversation details')} close={() => pop('')}>
          <p>
            {labels[c.agent]} · {c.model || t('默认模型', 'Default model')} · {c.access} ·{' '}
            {t('记忆', 'Memory')} {c.scope}
          </p>
          <p style={{ overflowWrap: 'anywhere' }}>{c.host ? hostLabel(c.host) : c.cwd || 'Workspace'}</p>
          <p>
            {t('附件', 'Attachments')} · {files.length}　{t('等待发送', 'Queued')} · {queued.length}
          </p>
          {files.map((file) => (
            <div key={file} className="j-line j-file-link">
              <FileText />
              <span className="grow truncate" title={file}>
                {basename(file)}
              </span>
              <button
                className="ic"
                title={t('移除附件', 'Remove attachment')}
                onClick={() => setFiles((items) => items.filter((x) => x !== file))}
              >
                <X />
              </button>
            </div>
          ))}
          <p>
            {t('会话 ID', 'Conversation ID')}　<code>{c.id}</code>
          </p>
        </Modal>
      )}
      {menu === 'model' && (
        <ModelPickerModal c={c} t={t} edit={saveEdit} switchAgent={switchModelAgent} close={() => pop('')} />
      )}
      {menu === 'memory' && (
        <Modal title={t('记忆范围', 'Memory access')} close={() => pop('')}>
          {!c.work && !restricted && (
            <MemoryChooser
              key={c.id + c.scope}
              c={c}
              t={t}
              selected={references}
              onChoose={(rows) => {
                chooseMemories(rows)
                pop('')
                requestAnimationFrame(() => form.current?.focus())
              }}
              onInsertSummary={(summary) => {
                input((v) => (v ? v + '\n' + summary : summary))
                pop('')
                requestAnimationFrame(() => form.current?.focus())
              }}
              onManage={() => {
                pop('')
                navigate('memory')
              }}
            />
          )}
          {[
            ['none', t('不使用记忆', 'None')],
            ['work', t('工作记忆，不含私密卡片', 'Work memory excluding private cards')],
            ...(c.work
              ? [
                  [
                    'combined',
                    t(
                      '工作与个人，不含私密和冷冻卡片',
                      'Work and personal, excluding private and frozen cards',
                    ),
                  ],
                ]
              : [['all', t('全部记忆，包含私密卡片', 'All memory including private cards')]]),
          ].map(([k, l]) => (
            <button
              className="j-option"
              key={k}
              onClick={() => {
                void saveEdit({ scope: k })
                if (!c.work && !c.mobile && ['all', 'work', 'none'].includes(k)) {
                  void run('preferences', { homeScope: k })
                }
                pop('')
              }}
            >
              {l}
              {c.scope === k && <Check />}
            </button>
          ))}
        </Modal>
      )}
      {menu === 'access' && (
        <Modal title={t('访问权限', 'Permissions')} close={() => pop('')}>
          <p>
            {t(
              '完全访问允许客户端以当前 Windows 用户权限执行命令和修改文件。',
              'Full access lets the client run commands and change files as your Windows user.',
            )}
          </p>
          {[
            [
              'read',
              ['claude', 'antigravity'].includes(c.agent)
                ? t('规划模式', 'Plan mode')
                : t('只读', 'Read only'),
            ],
            ...(['codex', 'dsh'].includes(c.agent)
              ? [['workspace', t('工作区写入', 'Workspace write')]]
              : []),
            ['full', t('完全访问', 'Full access')],
          ].map(([k, l]) => (
            <button
              className="j-option"
              key={k}
              onClick={() => {
                editContext({ access: k })
                pop('')
              }}
            >
              {l}
              {c.access === k && <Check />}
            </button>
          ))}
        </Modal>
      )}
      {menu === 'host' && (
        <Modal title={t('在新会话中使用主机', 'Start a conversation on')} close={() => pop('')}>
          <p>
            {t(
              '远端 Work 不使用本机记忆和附件。',
              'Remote Work does not receive local memory or attachments.',
            )}
          </p>
          {[null, ...boot.settings.hosts].map((h, i) => (
            <button
              key={i}
              className="j-option"
              onClick={() => {
                create(true, { agent: h && c.agent === 'dsh' ? 'codex' : c.agent, host: h })
                pop('')
              }}
            >
              <Monitor />
              {h ? hostLabel(h) : boot.host}
            </button>
          ))}
          <button
            className="j-option blue"
            onClick={() => {
              pop('')
              overlay('settings', 'hosts')
            }}
          >
            <Plus />
            {t('添加服务器', 'Add server')}
          </button>
        </Modal>
      )}
    </div>
  )
})
