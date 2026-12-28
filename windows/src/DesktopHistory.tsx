import React, {
  memo,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react'
import { ArrowLeft, ChevronRight, Folder, LoaderCircle, RefreshCw, Search, Send, Square } from 'lucide-react'
import Markdown from 'react-markdown'
import remarkGfm from 'remark-gfm'
import remarkMath from 'remark-math'
import rehypeKatex from 'rehype-katex'
import 'katex/dist/katex.min.css'
import { Question } from './Chat'
import { call, on, labels } from './api'

type T = (zh: string, en: string) => string
type Request = { chatId: string; sourceAgent: string; agent: keyof typeof labels; cwd: string }
type Route = {
  id: string
  title: string
  cwd: string
  updated: number
  token?: string
  baseRevision?: string
}
type Line = { id: string; role: 'user' | 'assistant'; content: string; at: number }
type Turn = {
  chatId: string
  agent: string
  id: string
  runId: string
  baseRevision?: string
  at: number
  status: 'running' | 'done' | 'cancelled' | 'failed'
  text: string
  content: string
  error?: string
  seq: number
  question?: { approval?: boolean; requestId: string; questions: any[] }
}
type Page = {
  items: Line[]
  next?: string | null
  route: Route
  canSend: boolean
  reason?: string
  turn?: Turn | null
}
type Props = { request: Request; access: string; active: boolean; visible: boolean; t: T }

// Draft text belongs only to this renderer, original Work chat and exact
// account-bound route. Never populate it from the normal chat draft.
const drafts = new Map<string, string>()
const waiting = new Map<string, Promise<Turn>>()
const draftKey = (request: Request, id: string) =>
  JSON.stringify([request.chatId, request.agent, request.sourceAgent, request.cwd, id])
function diagnostic(reason: unknown, t: T) {
  const messages: Record<string, string> = {
    desktop_missing: t(
      '未找到对应的命令行客户端。请检查智能体设置。',
      'Check the command-line client in agent settings.',
    ),
    desktop_workspace: t(
      '原工作目录不可用。请在客户端内核对。',
      'The original directory is unavailable. Check it in the client.',
    ),
    desktop_context: t(
      '工作会话已变更，请返回聊天后重试。',
      'Work chat changed. Return to chat and try again.',
    ),
    desktop_unavailable: t(
      '此会话暂时只能查看，请在原客户端中继续。',
      'This conversation is view-only. Continue in the original app.',
    ),
    desktop_changed: t(
      '原会话已变化，请刷新并核对最新消息。',
      'The original conversation changed. Refresh and review the latest messages.',
    ),
    desktop_busy: t('会话正在处理其他请求。请稍后刷新。', 'This session is busy. Refresh in a moment.'),
    desktop_permission: t(
      '当前权限无法续聊，请在原客户端中核对。',
      'Current permissions do not allow continuation. Check the original client.',
    ),
    desktop_managed: t('请回到关联的 Work 聊天中继续。', 'Continue in the linked Work chat.'),
    desktop_remote: t('远程工作区不支持本机客户端。', 'Local apps are unavailable for remote workspaces.'),
    desktop_identity: t(
      '无法核对原会话身份，请返回列表重新选择。',
      'The session identity could not be verified. Select the session again.',
    ),
    desktop_model: t(
      '原会话模型不可用，请在原客户端中核对。',
      'The original model is unavailable. Check the original app.',
    ),
    desktop_cancelled: t('操作已取消。', 'Cancelled.'),
    desktop_auth: t('请在原客户端中核对登录状态。', 'Check sign-in in the original client.'),
    desktop_quota: t(
      '额度不足，请在客户端中核对用量。',
      'Quota exhausted. Check usage in the original client.',
    ),
    desktop_offline: t('网络不可用，连接恢复后请刷新核对。', 'Offline. Refresh and review when connected.'),
    desktop_failed: t(
      '客户端未能完成请求，请核对原会话。',
      'The client could not finish. Check the original conversation.',
    ),
  }
  const code = reason instanceof Error ? reason.message : String(reason || '')
  return Object.hasOwn(messages, code)
    ? messages[code]
    : t(
        '无法完成此操作，请刷新后核对。',
        'Unable to complete this action. Refresh and check the conversation.',
      )
}
const dates = new Map<string, Intl.DateTimeFormat>()
function when(value: number, t: T) {
  if (!value || !Number.isFinite(new Date(value).getTime())) return ''
  const language = t('zh-CN', 'en-US')
  if (!dates.has(language))
    dates.set(
      language,
      new Intl.DateTimeFormat(language, {
        month: 'short',
        day: 'numeric',
        hour: '2-digit',
        minute: '2-digit',
      }),
    )
  return dates.get(language)!.format(value)
}
function listenVisibility(sync: () => void) {
  document.addEventListener('visibilitychange', sync)
  return () => document.removeEventListener('visibilitychange', sync)
}
const windowVisible = () => !document.hidden
const plugins = [remarkGfm, remarkMath]
const math: any = [[rehypeKatex, { trust: false, maxExpand: 500, maxSize: 30 }]]
// Native history is untrusted. No attachment resolution, embedded media,
// executable previews, URL clicks or desktop file capabilities.
const safeComponents = {
  a: ({ children }: any) => <span>{children}</span>,
  img: ({ alt }: any) => <span>{alt}</span>,
  table: ({ children }: any) => (
    <div className="dn-table">
      <table>{children}</table>
    </div>
  ),
}
const Message = memo(function Message({
  item,
  t,
  streaming = false,
}: {
  item: Line
  t: T
  streaming?: boolean
}) {
  return (
    <article data-native-line={item.id} data-author={item.role}>
      <div className="dn-meta">
        <b>{item.role === 'user' ? t('你', 'You') : t('助手', 'Assistant')}</b>
        <time>{when(item.at, t)}</time>
      </div>
      <div className="j-md">
        {item.role === 'assistant' && !streaming && item.content.length < 60000 ? (
          <Markdown
            skipHtml
            urlTransform={() => ''}
            components={safeComponents}
            remarkPlugins={plugins}
            rehypePlugins={math}
          >
            {item.content}
          </Markdown>
        ) : (
          <div className="dn-plain">{item.content}</div>
        )}
      </div>
    </article>
  )
})

const HistoryLines = memo(function HistoryLines({ items, t }: { items: Line[]; t: T }) {
  return (
    <>
      {items.map((item) => (
        <Message item={item} key={item.id} t={t} />
      ))}
    </>
  )
})

// A reply is a local receipt. Only place it at the end when it is live or
// the native client still exposes the same snapshot as before this run.
function receipt(page: Page | null, turn: Turn | null) {
  if (!turn) return null
  const live = turn.status === 'running'
  const same = !!turn.baseRevision && page?.route.baseRevision === turn.baseRevision
  if (
    !live &&
    !same &&
    page?.items.some((item, index, items) => {
      const prompt = items[index - 1]
      return (
        item.role === 'assistant' &&
        item.content === turn.content &&
        prompt?.role === 'user' &&
        prompt.content === turn.text
      )
    })
  )
    return null
  const items: Line[] = [{ role: 'user', content: turn.text, id: turn.runId + '-prompt', at: turn.at }]
  if (turn.content)
    items.push({ role: 'assistant', content: turn.content, id: turn.runId + '-answer', at: turn.at })
  return { items, inline: live || same }
}

export function DesktopHistory(props: Props) {
  const { request, t } = props
  const [selected, select] = useState<Route | null>(null)
  const [query, search] = useState('')
  const [term, apply] = useState('')
  const [rows, setRows] = useState<Route[]>([])
  const [next, more] = useState<string | null>(null)
  const [loading, load] = useState(true)
  const [failure, fail] = useState('')
  const serial = useRef(0)
  const shelf = useRef<HTMLDivElement>(null)
  const position = useRef(0)
  const read = useCallback(
    async (q: string, cursor?: string) => {
      const token = ++serial.current
      load(true)
      fail('')
      try {
        const result = await call<{ items: Route[]; next?: string | null }>('native.list', {
          ...request,
          ...(q ? { query: q } : {}),
          ...(cursor ? { cursor } : {}),
        })
        if (token !== serial.current) return
        if (!Array.isArray(result.items) || (cursor && cursor === result.next)) throw Error('desktop_failed')
        setRows((previous) =>
          Array.from(
            new Map([...(cursor ? previous : []), ...result.items].map((row) => [row.id, row])).values(),
          ),
        )
        more(result.next || null)
      } catch (error) {
        if (token === serial.current) fail(diagnostic(error, t))
      } finally {
        if (token === serial.current) load(false)
      }
    },
    [request.chatId, request.agent, request.sourceAgent, request.cwd],
  )
  useEffect(() => {
    void read(term)
    return () => {
      serial.current++
    }
  }, [term, read])
  useLayoutEffect(() => {
    if (!selected && shelf.current) shelf.current.scrollTop = position.current
  }, [selected])
  if (selected) return <Reader {...props} target={selected} close={() => select(null)} />
  const submit = (q: string) => {
    position.current = 0
    if (shelf.current) shelf.current.scrollTop = 0
    if (q === term) void read(term)
    else {
      setRows([])
      more(null)
      apply(q)
    }
  }
  return (
    <div className="dn-page" data-qa="native-list">
      <form
        className="dn-search"
        onSubmit={(e) => {
          e.preventDefault()
          submit(query.trim())
        }}
      >
        <input
          value={query}
          type="search"
          maxLength={512}
          aria-label={t('搜索已有会话', 'Search native sessions')}
          placeholder={t('搜索会话', 'Search sessions')}
          onChange={(e) => search(e.target.value)}
        />
        <button type="submit" className="ic" aria-label={t('搜索', 'Search')}>
          <Search />
        </button>
        <button
          type="button"
          className="ic"
          data-qa="native-refresh"
          disabled={loading}
          aria-label={t('刷新会话', 'Refresh sessions')}
          onClick={() => submit(term)}
        >
          <RefreshCw />
        </button>
      </form>
      {failure && (
        <div role="alert" className="dn-alert">
          {failure}
        </div>
      )}
      <div className="dn-scroll" ref={shelf}>
        {!loading && !failure && !rows.length && (
          <p>
            {term
              ? t('没有匹配的会话。', 'No matching conversations.')
              : t(
                  '没有可浏览的原生会话。请检查客户端和登录状态。',
                  'No sessions available. Check the client and sign-in status.',
                )}
          </p>
        )}
        {rows.map((row) => (
          <button
            key={row.id}
            type="button"
            data-qa="native-session"
            className="dn-row"
            onClick={() => {
              position.current = shelf.current?.scrollTop || 0
              select(row)
            }}
          >
            <span>
              <b className="truncate">{row.title || t('未命名会话', 'Untitled session')}</b>
              <small className="truncate" title={row.cwd}>
                {row.cwd}
              </small>
              <small>
                {when(row.updated, t)}
                {drafts.has(draftKey(request, row.id)) ? ' · ' + t('有草稿', 'Draft') : ''}
              </small>
            </span>
            <ChevronRight size={16} />
          </button>
        ))}
        {loading ? (
          <div role="status" className="dn-state">
            <LoaderCircle size={16} />
            {t('读取中…', 'Loading…')}
          </div>
        ) : (
          next && (
            <button className="j-btn" data-qa="native-more" onClick={() => void read(term, next)}>
              {t('加载更多会话', 'More sessions')}
            </button>
          )
        )}
      </div>
    </div>
  )
}

function Reader({
  request,
  access,
  active,
  visible,
  t,
  target,
  close,
}: Props & { target: Route; close: () => void }) {
  const key = draftKey(request, target.id)
  const [draft, setDraft] = useState(() => drafts.get(key) || '')
  const [page, setPage] = useState<Page | null>(null)
  const [turn, setTurn] = useState<Turn | null>(null)
  const [expanded, expand] = useState('')
  const foreground = useSyncExternalStore(listenVisibility, windowVisible)
  const present = visible && foreground
  const showing = useRef(present)
  const deferred = useRef<Turn | null>(null)
  const draftBox = useRef<HTMLTextAreaElement>(null)
  const composing = useRef(false)
  const reviewBox = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    showing.current = present
    if (present && deferred.current) {
      setTurn(deferred.current)
      deferred.current = null
    }
  }, [present])
  const [loading, load] = useState<'read' | 'earlier' | ''>('read')
  const [sending, send] = useState(waiting.has(key))
  const [command, busy] = useState('')
  const pending = useRef(false),
    latest = useRef(0),
    refreshAfter = useRef('')
  const [failure, fail] = useState('')
  const [confirm, review] = useState(false)
  const serial = useRef(0),
    alive = useRef(true),
    lock = useRef(false)
  const log = useRef<HTMLDivElement>(null)
  const anchor = useRef<{ height: number; top: number } | null>(null)
  const follow = useRef(true)
  const edit = (value: string) => {
    if (value) drafts.set(key, value)
    else drafts.delete(key)
    setDraft(value)
    review(false)
  }
  const accept = useCallback(
    (value: Turn | null) => {
      if (
        !alive.current ||
        !value ||
        value.id !== target.id ||
        value.chatId !== request.chatId ||
        value.agent !== request.agent
      )
        return
      if (value.seq <= latest.current) return
      latest.current = value.seq
      if (value.status === 'running') refreshAfter.current = value.runId
      if (!showing.current || document.hidden) deferred.current = value
      else {
        deferred.current = null
        setTurn(value)
      }
    },
    [key],
  )
  const read = useCallback(
    async (cursor?: string) => {
      const token = ++serial.current
      load(cursor ? 'earlier' : 'read')
      fail('')
      review(false)
      try {
        const data = await call<Page>('native.history', {
          ...request,
          id: target.id,
          ...(cursor ? { cursor } : {}),
        })
        if (!alive.current || token !== serial.current) return
        if (
          !data.route ||
          data.route.id !== target.id ||
          !Array.isArray(data.items) ||
          (cursor && data.next === cursor)
        )
          throw Error('desktop_changed')
        if (cursor && showing.current && !document.hidden && log.current)
          anchor.current = { height: log.current.scrollHeight, top: log.current.scrollTop }
        if (!cursor) follow.current = true
        setPage((previous) => {
          if (!cursor || !previous) return data
          const ids = new Set(previous.items.map((item) => item.id))
          return {
            // A page of older lines cannot confirm a newer, unread tail.
            ...previous,
            items: [...data.items.filter((item) => !ids.has(item.id)), ...previous.items],
            next: data.next,
          }
        })
        accept(data.turn)
      } catch (error) {
        if (alive.current && token === serial.current) {
          fail(diagnostic(error, t))
          if (!cursor) setPage(null)
        }
      } finally {
        if (alive.current && token === serial.current) load('')
      }
    },
    [key, accept],
  )
  useEffect(() => {
    alive.current = true
    const unsubscribe = on('native.turn', accept)
    void read()
    const task = waiting.get(key)
    if (task)
      task
        .then((value) => {
          accept(value)
          if (alive.current) {
            setDraft(drafts.get(key) || '')
            refreshAfter.current = value.runId
          }
        })
        .catch((e) => {
          if (alive.current) fail(diagnostic(e, t))
        })
        .finally(() => {
          if (alive.current) send(false)
        })
    return () => {
      alive.current = false
      serial.current++
      unsubscribe()
    }
  }, [key, read, accept])
  const running = turn?.status === 'running'
  useEffect(() => {
    if (!turn || running || sending || loading || !present || refreshAfter.current !== turn.runId) return
    refreshAfter.current = ''
    void read()
  }, [turn?.runId, running, sending, loading, present, read])
  useEffect(() => {
    if (!active || !present || !running) return
    const refresh = () => {
      if (!document.hidden)
        call('native.state', { ...request, id: target.id })
          .then(accept)
          .catch(() => {})
    }
    window.addEventListener('focus', refresh)
    document.addEventListener('visibilitychange', refresh)
    return () => {
      window.removeEventListener('focus', refresh)
      document.removeEventListener('visibilitychange', refresh)
    }
  }, [key, active, present, running, accept])
  useLayoutEffect(() => {
    if (!log.current || !present || document.hidden) return
    const el = log.current
    if (anchor.current) {
      el.scrollTop = anchor.current.top + el.scrollHeight - anchor.current.height
      anchor.current = null
    } else if (follow.current) el.scrollTop = el.scrollHeight
  }, [page, turn, present])
  const allowLabel =
    access === 'read'
      ? t('只读', 'Read only')
      : access === 'workspace'
        ? t('工作区写入', 'Workspace write')
        : access === 'full'
          ? t('完全访问', 'Full access')
          : ''
  const canSend =
    present &&
    !!page?.canSend &&
    !!page.route.token &&
    !!allowLabel &&
    !running &&
    !loading &&
    !sending &&
    !failure
  function showReview() {
    if (!canSend || !draft.trim() || confirm || composing.current || document.hidden) return
    draftBox.current?.focus({ preventScroll: true })
    review(true)
  }
  useLayoutEffect(() => {
    if (confirm && showing.current && !document.hidden && document.activeElement === draftBox.current)
      reviewBox.current?.scrollIntoView({ block: 'nearest' })
  }, [confirm])
  function dismiss() {
    review(false)
    if (showing.current && !document.hidden) draftBox.current?.focus({ preventScroll: true })
  }
  async function submit() {
    if (!canSend || document.hidden || !draft.trim() || !confirm || lock.current || waiting.has(key) || !page)
      return
    const text = draft
    lock.current = true
    follow.current = true
    review(false)
    send(true)
    fail('')
    setPage({ ...page, route: { ...page.route, token: undefined } })
    const task = call<Turn>('native.send', {
      ...request,
      id: target.id,
      text,
      confirmed: true,
      updated: page.route.updated,
      token: page.route.token,
      access,
    })
    waiting.set(key, task)
    try {
      const result = await task
      if (result.id !== target.id || result.chatId !== request.chatId || result.agent !== request.agent)
        throw Error('desktop_changed')
      if (['running', 'done'].includes(result.status) && drafts.get(key) === text) drafts.delete(key)
      if (alive.current) {
        setDraft(drafts.get(key) || '')
        accept(result)
        refreshAfter.current = result.runId
      }
    } catch (error) {
      if (alive.current) {
        fail(diagnostic(error, t))
        review(false)
      }
    } finally {
      if (waiting.get(key) === task) waiting.delete(key)
      lock.current = false
      if (alive.current) send(false)
    }
  }
  async function control(
    action: string,
    options?: { requestId: string; answers: Record<string, string[]>; accept: boolean },
  ) {
    if (
      !present ||
      document.hidden ||
      !turn ||
      !running ||
      pending.current ||
      !['stop', 'answer'].includes(action)
    )
      return false
    if (
      action === 'answer' &&
      (!turn.question || turn.question.approval || options?.requestId !== turn.question.requestId)
    )
      return false
    pending.current = true
    busy(action)
    fail('')
    try {
      const requestId = turn.question?.requestId
      const sent = await call<boolean>('native.' + action, {
        ...request,
        id: target.id,
        runId: turn.runId,
        ...options,
      })
      for (const wait of [0, 130, 320, 650, 1400]) {
        if (wait) await new Promise((resolve) => setTimeout(resolve, wait))
        if (!alive.current) return false
        const current = await call<Turn | null>('native.state', { ...request, id: target.id })
        if (!current || current.runId !== turn.runId) throw Error('desktop_changed')
        accept(current)
        if (
          current.status !== 'running' ||
          (action === 'answer' && current.question?.requestId !== requestId)
        )
          return sent
        if (!sent) break
      }
      throw Error('desktop_busy')
    } catch (error) {
      if (alive.current) fail(diagnostic(error, t))
      return false
    } finally {
      pending.current = false
      if (alive.current) busy('')
    }
  }
  const reply = useMemo(() => receipt(page, turn), [page, turn])
  const route = page?.route || target
  const progress = running
    ? t('正在处理', 'Running')
    : turn?.status === 'failed'
      ? diagnostic(turn.error, t)
      : turn?.status === 'cancelled'
        ? t('已停止', 'Stopped')
        : turn?.status === 'done'
          ? t('已完成', 'Completed')
          : ''
  return (
    <div
      className="dn-page"
      data-qa="native-reader"
      onKeyDown={(e) => {
        if (
          e.key === 'Escape' &&
          confirm &&
          !composing.current &&
          !e.nativeEvent.isComposing &&
          e.nativeEvent.keyCode !== 229
        ) {
          e.preventDefault()
          e.stopPropagation()
          dismiss()
        }
      }}
    >
      <div className="dn-title">
        <button
          className="ic"
          data-qa="native-back"
          aria-label={t('返回会话列表', 'Return to sessions')}
          onClick={close}
        >
          <ArrowLeft />
        </button>
        <b className="truncate" title={route.title}>
          {route.title || t('未命名会话', 'Untitled session')}
        </b>
        <button
          className="ic"
          data-qa="native-reload"
          aria-label={t('刷新记录', 'Refresh history')}
          disabled={!!loading || sending}
          onClick={() => void read()}
        >
          <RefreshCw />
        </button>
      </div>
      <small className="dn-path" title={route.cwd}>
        <Folder size={14} />
        <span className="truncate">{route.cwd}</span>
      </small>
      {failure && (
        <div role="alert" className="dn-alert">
          {failure}
        </div>
      )}
      <div
        className="dn-scroll dn-log"
        tabIndex={0}
        ref={log}
        data-qa="native-log"
        onScroll={(e) => {
          const el = e.currentTarget
          follow.current = el.scrollHeight - el.scrollTop - el.clientHeight < 48
        }}
      >
        {loading === 'read' && (
          <div className="dn-state" role="status">
            <LoaderCircle size={16} />
            {t('正在读取历史…', 'Loading history…')}
          </div>
        )}
        {page?.next && (
          <button
            className="j-btn"
            data-qa="native-earlier"
            disabled={!!loading || !!running || sending}
            onClick={() => void read(page.next || undefined)}
          >
            {loading === 'earlier' ? t('正在读取…', 'Loading…') : t('加载更早消息', 'Load earlier messages')}
          </button>
        )}
        {page && !page.items.length && !turn && <p>{t('暂无可显示的消息', 'No messages to display')}</p>}
        {page && <HistoryLines items={page.items} t={t} />}
        {reply?.inline &&
          reply.items.map((item) => (
            <Message item={item} key={item.id} t={t} streaming={running && item.role === 'assistant'} />
          ))}
      </div>
      {turn && (
        <div className="dn-state" role="status" data-turn={turn.status}>
          {running && <LoaderCircle size={15} />}
          <span>{progress}</span>
          {reply && !reply.inline && (
            <button
              className="j-btn"
              data-qa="native-receipt"
              aria-expanded={expanded === turn.runId}
              onClick={() => expand(expanded === turn.runId ? '' : turn.runId)}
            >
              {t('查看续聊回执', 'Continuation receipt')}
            </button>
          )}
          {running && (
            <button
              className="j-btn"
              data-qa="native-stop"
              disabled={!!command}
              onClick={() => void control('stop')}
            >
              <Square size={13} />
              {command === 'stop' ? t('正在停止…', 'Stopping…') : t('停止', 'Stop')}
            </button>
          )}
          {!running && turn.status !== 'done' && !draft && (
            <button className="j-btn" onClick={() => edit(turn.text)}>
              {t('重新编辑', 'Edit again')}
            </button>
          )}
        </div>
      )}
      {turn && reply && !reply.inline && expanded === turn.runId && (
        <aside className="dn-log dn-receipt" data-qa="native-receipt-body">
          <small>
            {t(
              '原会话已变化，以下为本次续聊的单独回执。',
              'The session changed. This is the receipt for this run.',
            )}
          </small>
          <HistoryLines items={reply.items} t={t} />
        </aside>
      )}
      {running && turn.question && !turn.question.approval && (
        <div className="dn-question" data-qa="native-question" inert={command === 'stop'}>
          <Question key={turn.runId + turn.question.requestId} q={turn.question} control={control} />
        </div>
      )}
      {page && !page.canSend && !running && !loading && (
        <small data-qa="native-readonly">{diagnostic(page.reason || 'desktop_unavailable', t)}</small>
      )}
      {page?.canSend && !page.route.token && !sending && !running && !loading && !failure && (
        <small role="alert">{diagnostic('desktop_changed', t)}</small>
      )}
      {(page?.canSend || draft || running) && (
        <div className="dn-compose">
          <textarea
            aria-label={t('原生会话草稿', 'Native session draft')}
            data-qa="native-input"
            rows={3}
            value={draft}
            ref={draftBox}
            disabled={sending}
            readOnly={confirm}
            onCompositionStart={() => {
              composing.current = true
            }}
            onCompositionEnd={() => {
              composing.current = false
            }}
            onKeyDown={(e) => {
              if (
                e.key !== 'Enter' ||
                composing.current ||
                e.nativeEvent.isComposing ||
                e.nativeEvent.keyCode === 229
              )
                return
              if (e.shiftKey && !e.ctrlKey && !e.altKey && !e.metaKey && !confirm) return
              e.preventDefault()
              if (!e.repeat && !e.ctrlKey && !e.altKey && !e.metaKey && !e.shiftKey) showReview()
            }}
            onChange={(e) => edit(e.target.value)}
            placeholder={t('仅发给选中的原生会话', 'Only for the selected native session')}
          />
          {confirm ? (
            <div className="dn-review" ref={reviewBox} data-qa="native-confirmation">
              <b>
                {labels[request.agent]} · {route.title}
              </b>
              <span>{route.cwd}</span>
              <span>
                {t(
                  '在原目录通过对应 CLI 继续。沿用 Work 权限，不使用 Jarvis 记忆、聊天记录或附件。',
                  'Continue with the CLI in the original folder under Work permissions. Jarvis memory, chat history and attachments are excluded.',
                )}
              </span>
              <b>{allowLabel}</b>
              <div className="j-line">
                <button
                  className="j-btn primary"
                  data-qa="native-confirm"
                  disabled={!canSend}
                  onKeyDown={(e) => {
                    if (
                      (e.key === 'Enter' || e.key === ' ') &&
                      (e.repeat || e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229)
                    )
                      e.preventDefault()
                  }}
                  onClick={(e) => {
                    if (e.detail <= 1) void submit()
                  }}
                >
                  {t('确认发送', 'Confirm send')}
                </button>
                <button className="j-btn" data-qa="native-cancel" onClick={dismiss}>
                  {t('取消', 'Cancel')}
                </button>
              </div>
            </div>
          ) : (
            <div className="j-line">
              <small>
                {t('独立草稿', 'Separate draft')} · {allowLabel}
              </small>
              <button
                className="j-btn primary"
                data-qa="native-send"
                disabled={!canSend || !draft.trim()}
                onClick={showReview}
              >
                <Send size={14} />
                {t('续聊', 'Continue')}
              </button>
            </div>
          )}
        </div>
      )}
    </div>
  )
}
