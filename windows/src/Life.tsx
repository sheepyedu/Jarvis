import { usePresentDialog } from './Dialog'
import React, {
  createContext,
  useCallback,
  useContext,
  useLayoutEffect,
  useDeferredValue,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react'
import { createPortal } from 'react-dom'
import {
  ArrowUp,
  BarChart3,
  Bell,
  BookOpen,
  Calendar,
  CalendarCheck2,
  Check,
  CheckCircle2,
  CheckSquare2,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  ChevronUp,
  Circle,
  CircleAlert,
  Copy,
  Crosshair,
  Clock3,
  ExternalLink,
  FolderKanban,
  Flag,
  History,
  Info,
  LayoutGrid,
  List,
  LockKeyhole,
  LockOpen,
  MapPin,
  Maximize2,
  Minimize2,
  MoonStar,
  Network,
  Pause,
  Pencil,
  Pin,
  Play,
  Plus,
  Repeat,
  RefreshCw,
  RotateCcw,
  Search,
  Send,
  Settings2,
  ShieldCheck,
  SlidersHorizontal,
  Snowflake,
  Sparkles,
  Square,
  Sun,
  Sunrise,
  Trash2,
  TriangleAlert,
  Users,
  X,
  Minus,
  Leaf,
  MessageCircle,
  Save,
  Link,
  FileText,
} from 'lucide-react'
import { call, on, toast, navigate, icon } from './api'
import { useApp } from './Shared'
import { TopicPin } from './SidebarNav'
import PeopleImport, { type PeopleGroup, usePeopleActivity } from './PeopleImport'
import { PeopleProfile, PersonOptions, Portrait, distanceScore } from './PeopleProfile'
import './Life.css'
import { RunStepper, RunDetails, RunTools } from './DreamHistory'

type T = (zh: string, en: string) => string
type Props = {
  page: 'memory' | 'todos' | 'review' | 'dream'
  lang: 'zh' | 'en'
  initial?: string
  active?: boolean
}
const Context = createContext<{
  t: T
  en: boolean
  version: number
  refresh: () => void
  fail: (reason: string) => void
  visible: React.RefObject<boolean>
  dirty: React.RefObject<boolean>
}>(null!)
const useLife = () => useContext(Context)
const rpc = (method: string, data = {}) => call('life.' + method, data)
const all = { scope: 'all', frozen: true, paged: true, limit: 1024 }
const pad = (n: number) => String(n).padStart(2, '0')
const keyOf = (ms: number) => {
  const d = new Date(ms)
  return [d.getFullYear(), pad(d.getMonth() + 1), pad(d.getDate())].join('-')
}
const timeOf = (ms: number) => {
  const d = new Date(ms)
  return ms ? keyOf(ms) + 'T' + pad(d.getHours()) + ':' + pad(d.getMinutes()) : ''
}
const shiftDay = (day: string, n: number) => {
  const d = new Date(day + 'T12:00')
  return keyOf(d.setDate(d.getDate() + n))
}
const ms = (input: string) => (input ? +new Date(input) : null)
// Reuse the eight locale/time/year variants across long lists and search keystrokes.
const dateFormats = new Map<string, Intl.DateTimeFormat>()
function when(at: number, en: boolean, time = true) {
  if (!at) return '—'
  const date = new Date(at)
  if (!Number.isFinite(date.getTime())) return '—'
  const year = date.getFullYear() !== new Date().getFullYear()
  const key = [en, time, year].join('/')
  if (!dateFormats.has(key))
    dateFormats.set(
      key,
      new Intl.DateTimeFormat(en ? 'en-US' : 'zh-CN', {
        month: 'short',
        day: 'numeric',
        year: year ? 'numeric' : undefined,
        hour: time ? '2-digit' : undefined,
        minute: time ? '2-digit' : undefined,
      }),
    )
  return dateFormats.get(key)!.format(date)
}
// Prime ICU only after the first paint and only in spare time. The first
// card otherwise pays for locale data and time-zone setup during navigation.
// No store access or memory/request data is needed here.
export function prepareLifeDates(english: boolean) {
  if (typeof window.requestIdleCallback !== 'function') return
  let idle = 0,
    frame = 0,
    remaining = 10
  const schedule = () => {
    idle = window.requestIdleCallback((budget) => {
      if (document.hidden || dateFormats.size) return
      // The first idle period after startup can be shorter than 1ms.
      // Wait for another frame rather than competing with an active paint.
      if (budget.timeRemaining() >= 8) when(Date.now(), english)
      else if (--remaining) frame = requestAnimationFrame(schedule)
    })
  }
  frame = requestAnimationFrame(schedule)
  return () => {
    cancelAnimationFrame(frame)
    if (idle) window.cancelIdleCallback(idle)
  }
}
function hint(e: any, t: T) {
  const code = String(e?.message || e)
    .split('Error: ')
    .at(-1)!
  const map = {
    resume_required: t(
      '请先在 Dreaming 接续上次整理，或放弃未完成的任务。',
      'Resume or discard your pending run in Dreaming first.',
    ),
    unverified_source: t(
      '整理来源已变化，请核对来源后重试。',
      'The selected sources changed. Review them before retrying.',
    ),
    run_missing: t('这条运行记录已不存在。', 'This run is no longer available.'),
    list_changed: t('列表正在更新，请稍后重试。', 'The list changed while loading. Retry in a moment.'),
    incomplete_list: t('列表未能完整读取，请重试。', 'Could not load the complete list. Please retry.'),
    storage_error: t(
      '本机存储异常，请检查可用空间和写入权限，再核对最近一次保存。',
      'Local storage error. Check free space and write access, then verify the last save.',
    ),
    invalid_text: t('请检查文本的长度。', 'Check the length of your text.'),
    missing_text: t('请填写内容。', 'Enter some text.'),
    no_sources: t('请至少选中一项来源。', 'Select at least one source.'),
    no_events: t('当前没有可整理的记录。', 'No synced records yet.'),
    invalid_task_link: t('该任务已关联待办或已被移除。', 'This task is already linked or unavailable.'),
    schedule_context_changed: t(
      'Work 会话或权限已变更，任务已暂停。请核对原会话后重新设置。',
      'Work session or permissions changed. Review the chat and recreate this task.',
    ),
    schedule_busy: t(
      '原会话当前正忙，本次跳过执行，将在下一次计划时间继续。',
      'The linked chat is busy right now. This run was skipped and the next scheduled slot stays enabled.',
    ),
    invalid_schedule: t('请填写有效的执行时间和重复频率。', 'Choose a valid time and frequency.'),
    past_schedule: t('请设置未来的执行时间。', 'Choose a future time.'),
    authorization: t('请先登录 Codex，并检查任务状态。', 'Sign in to Codex and check the task status.'),
    quota_exhausted: t(
      '模型额度已用完，请检查客户端用量。',
      'Model quota exhausted. Check usage in your client.',
    ),
    cli_unavailable: t(
      '未找到 Codex，请检查客户端配置。',
      'Codex is unavailable. Check the client settings.',
    ),
    provider_offline: t('无法连接模型，请检查网络。', 'Check your network connection.'),
    provider_busy: t('模型服务繁忙，请稍后重试。', 'The model service is busy. Try again later.'),
    provider_error: t('模型未能完成处理。', 'The model could not complete this request.'),
    write_conflict: t('内容已更新。请关闭窗口，重新打开后再试。', 'The record changed. Reopen it to edit.'),
    source_unavailable: t('来源暂时无法读取。请检查连接器。', 'Source unavailable. Check the connector.'),
    missing_receipt: t('模型尚未提交完整结果。', 'The model did not submit complete results.'),
    interrupted: t(
      '上次运行被中断，请核对后重试。',
      'The previous run was interrupted. Review it before retrying.',
    ),
    cancelled: t('已停止。', 'Stopped.'),
    empty_response: t('模型未回复。', 'The model returned no response.'),
    dream_busy: t('请先完成当前整理。', 'Finish the current Dreaming run first.'),
    invalid_merge: t('请选择同一类别的另一条记忆。', 'Select another memory of the same type.'),
    different_domains: t('请在同一领域内合并记忆。', 'Merge memories within the same domain.'),
    different_contacts: t(
      '这两个人物绑定了不同的私聊，无法合并。',
      'These people belong to different direct chats.',
    ),
    different_portraits: t(
      '两个人物使用不同头像。请先移除其中一个头像。',
      'These people have different photos. Remove one before merging.',
    ),
    invalid_portrait: t(
      '头像处理失败，请重新选择图片。',
      'Could not process the photo. Choose another image.',
    ),
    invalid_distance: t('距离应为 0 到 100 的整数。', 'Choose a whole number from 0 to 100.'),
    privacy_locked: t('关联记录已设为私密。', 'A linked record is private.'),
    two_linked_tasks: t(
      '两条任务都有关联待办，请先解除其中一个关联。',
      'Unlink one of the two to-dos before merging.',
    ),
    manual_record: t(
      '手动或置顶记录受默认保护。如需修改，请开启「本次允许直接编辑手动记忆」后再发送。',
      'Manual and pinned records are protected by default. Enable one-time manual edits for this turn to modify them.',
    ),
    review_busy: t('当前正在生成复盘报告。', 'A review is already being generated.'),
    no_proposal: t('这条待确认建议已处理或不再有效。', 'This completion proposal is no longer pending.'),
    invalid_scope: t('当前记忆访问权限不允许此操作。', 'Current memory access settings do not allow this action.'),
    backup_missing: t('找不到这条合并快照，可能已过期。', 'This merge backup is no longer available.'),
    already_restored: t('这次合并已经撤销过了。', 'This merge has already been restored.'),
  }
  return map[code as keyof typeof map] || code
}
// Publish only a complete generation. A partial list would make search,
// project progress, linked-card editing and badge counts disagree.
async function collection(method: string, previous: any, needed: () => boolean) {
  for (let attempt = 0; attempt < 3; attempt++) {
    const items: any[] = []
    let snapshot: string | undefined, total: number | undefined
    try {
      while (needed()) {
        const offset = items.length
        const page = await rpc(method, {
          ...all,
          packed: true,
          offset,
          snapshot,
          ifSame: offset ? undefined : previous?.snapshot,
        })
        if (!needed()) return
        if (!offset && page?.unchanged && previous && page.snapshot === previous.snapshot) return previous
        const batch = typeof page?.itemsJSON === 'string' ? JSON.parse(page.itemsJSON) : page?.items
        if (
          !page?.snapshot ||
          !Array.isArray(batch) ||
          batch.length > all.limit ||
          page.offset !== offset ||
          !Number.isSafeInteger(page.total) ||
          page.total < 0 ||
          (offset && (snapshot !== page.snapshot || total !== page.total))
        )
          throw Error('incomplete_list')
        total = page.total
        snapshot = page.snapshot
        items.push(...batch)
        if (page.next === null && items.length === total) return { items, total, snapshot }
        if (!batch.length || page.next !== items.length || items.length >= total)
          throw Error('incomplete_list')
      }
      return
    } catch (error) {
      if (error?.message !== 'list_changed') throw error
    }
  }
  throw Error('list_changed')
}
function useDataState(method: string | null, payload: any = {}, reloadToken = 0) {
  const [result, set] = useState<{
    key: string
    value: any
    version: number
    reloadToken: number
  }>()
  const [loading, setLoading] = useState(false)
  const life = useLife()
  const key = JSON.stringify([method, payload])
  const requestVersion = life.version
  useEffect(() => {
    if (!method) {
      setLoading(false)
      return
    }
    let live = true
    setLoading(true)
    const needed = () => {
      if (!live) return false
      if (!life.visible.current) life.dirty.current = true
      return life.visible.current
    }
    const request =
      payload === all
        ? collection(method, result?.key === key ? result.value : undefined, needed)
        : rpc(method, payload)
    request
      .then((r) => {
        if (live && (payload !== all || r !== undefined))
          set((old) =>
            old?.key === key &&
            old.value === r &&
            old.version === requestVersion &&
            old.reloadToken === reloadToken
              ? old
              : { key, value: r, version: requestVersion, reloadToken },
          )
      })
      .catch((e) => {
        if (live && (payload !== all || needed())) {
          set(undefined)
          life.fail(hint(e, life.t))
        }
      })
      .finally(() => {
        if (live) setLoading(false)
      })
    return () => {
      live = false
    }
  }, [key, requestVersion, reloadToken])
  const matched = result?.key === key
  const data = matched ? result.value : undefined
  const fetchedVersion = matched ? result.version : -1
  const fetchedToken = matched ? result.reloadToken : -1
  const fresh =
    !!method &&
    matched &&
    !loading &&
    fetchedVersion === life.version &&
    fetchedToken === reloadToken &&
    !life.dirty.current
  return { data, loading, fresh, fetchedVersion, fetchedToken }
}
function useData(method: string | null, payload: any = {}) {
  // A changed source, thread or report must never render the previous query's data.
  return useDataState(method, payload).data
}
function useSend() {
  const { t, refresh } = useLife()
  return async (method: string, payload: any = {}, after?: (data: any) => void) => {
    try {
      const data = await rpc(method, payload)
      refresh()
      after?.(data)
      return data
    } catch (e) {
      toast(hint(e, t))
    }
  }
}
export default function Life({ page, lang, initial, active = true }: Props) {
  const [version, set] = useState(0)
  const [failure, fail] = useState('')
  const [importing, setImporting] = useState(false)
  const showImport = active && importing
  const dirty = useRef(false)
  const visible = useRef(active)
  const pending = useRef<number>(undefined)
  const refresh = useCallback(() => {
    window.clearTimeout(pending.current)
    dirty.current = !visible.current
    if (visible.current) {
      fail('')
      set((i) => i + 1)
    }
  }, [])
  useLayoutEffect(() => {
    visible.current = active
    if (active && dirty.current) refresh()
  }, [active, refresh])
  const state = useMemo(
    () => ({
      version,
      t: (zh: string, en: string) => (lang === 'en' ? en : zh),
      en: lang === 'en',
      refresh,
      fail,
      visible,
      dirty,
    }),
    [version, lang, refresh],
  )
  useEffect(() => {
    const off = on('life.change', () => {
      dirty.current = true
      if (!visible.current) return
      window.clearTimeout(pending.current)
      pending.current = window.setTimeout(refresh, 70)
    })
    return () => {
      off()
      window.clearTimeout(pending.current)
    }
  }, [page, refresh])
  // Keep list components stable on clean route changes. Only an open
  // import modal needs a synchronous visibility update.
  return useMemo(
    () => (
      <Context.Provider value={state}>
        <div className="lf lf-page" data-testid={'life-' + page} key={page}>
          {failure && (
            <div className="lf-failure lf-row" role="alert">
              <CircleAlert size={17} />
              <span className="lf-grow">{failure}</span>
              <Btn icon={RefreshCw} onClick={refresh}>
                {state.t('重试', 'Retry')}
              </Btn>
            </div>
          )}
          {page === 'memory' ? (
            <Memories initial={initial} importing={showImport} setImporting={setImporting} />
          ) : page === 'todos' ? (
            <Todos initial={initial} />
          ) : page === 'review' ? (
            <Review initial={initial} />
          ) : (
            <Dream initial={initial} visible={visible} dirty={dirty} />
          )}
        </div>
      </Context.Provider>
    ),
    [page, initial, state, failure, refresh, showImport],
  )
}
function Btn({ label, icon: Icon, children, ...p }: any) {
  return (
    <button type="button" title={label} aria-label={label} {...p}>
      {Icon && <Icon size={16} />}
      {children}
    </button>
  )
}
function Modal({ title, close, children, wide = false, submit, save, disabled, foot }: any) {
  const { t } = useLife()
  const [busy, setBusy] = useState(false)
  const ref = usePresentDialog()
  return createPortal(
    <dialog
      ref={ref}
      aria-label={typeof title === 'string' ? title : undefined}
      className={'lf lf-modal' + (wide ? ' lf-wide' : '')}
      onCancel={(e) => {
        e.stopPropagation()
        e.preventDefault()
        if (!busy) close()
      }}
    >
      <form
        onSubmit={async (e) => {
          e.preventDefault()
          e.stopPropagation()
          if (busy || disabled || !submit) return
          setBusy(true)
          try {
            await submit()
          } catch (err) {
            toast(hint(err, t))
          } finally {
            setBusy(false)
          }
        }}
      >
        <header className="lf-row">
          <h2>{title}</h2>
          <span className="lf-grow" />
          <Btn icon={X} label={t('关闭', 'Close')} onClick={close} disabled={busy} />
        </header>
        <section>{children}</section>
        {(submit || foot) && (
          <footer className="lf-row">
            {foot}
            <span className="lf-grow" />
            <Btn onClick={close} disabled={busy}>
              {t('取消', 'Cancel')}
            </Btn>
            {submit && (
              <button type="submit" className="lf-primary" disabled={busy || disabled}>
                {save || t('完成', 'Done')}
              </button>
            )}
          </footer>
        )}
      </form>
    </dialog>,
    document.body,
  )
}
function Confirm({ action, name, onConfirm, close }: any) {
  const { t } = useLife()
  return (
    <Modal
      title={action || t('删除记录', 'Delete record')}
      close={close}
      submit={onConfirm}
      save={action || t('删除', 'Delete')}
    >
      <p className="lf-pre">{name}</p>
      <small>{t('此操作无法撤销。', 'This action cannot be undone.')}</small>
    </Modal>
  )
}
function Seg({ options, value, select }: any) {
  return (
    <div className="lf-seg">
      {options.map(([key, label, n]: any) => (
        <Btn key={key} aria-pressed={value === key} onClick={() => select(key)}>
          {label}
          {n != null && <small>{n}</small>}
        </Btn>
      ))}
    </div>
  )
}
function Empty({ icon: Icon = BookOpen, children }: any) {
  return (
    <div className="lf-empty">
      <Icon size={36} />
      <span>{children}</span>
    </div>
  )
}
function Pages({ items, limit = 60, progressive = false, render }: any) {
  const { t } = useLife()
  const [n, set] = useState(limit)
  // Large card lists only mount the first viewport plus a buffer. Top up
  // the rest of page one before it is visible, keeping later pages explicit.
  const [filled, setFilled] = useState(false)
  const partial = progressive && !filled && n === limit && items.length > limit
  const visible = partial ? Math.min(18, n) : n
  const more = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    if (!partial || !more.current) return
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) setFilled(true)
      },
      { root: more.current.closest('.lf-page'), rootMargin: '640px 0px' },
    )
    observer.observe(more.current)
    return () => observer.disconnect()
  }, [partial])
  return (
    <>
      {items.slice(0, visible).map(render)}
      {items.length > visible && (
        <Btn
          ref={more}
          className="lf-more"
          icon={ChevronDown}
          onClick={() => (partial ? setFilled(true) : set(n + limit))}
        >
          {t('加载更多', 'Load more')} · {items.length - visible}
        </Btn>
      )}
    </>
  )
}
function Privacy({ v, patch }: any) {
  const { t } = useLife()
  return (
    <div className="lf-row lf-wrap">
      <Seg
        value={v.memoryDomain || 'work'}
        options={[
          ['work', t('工作', 'Work')],
          ['personal', t('个人', 'Personal')],
        ]}
        select={(memoryDomain: string) => patch({ memoryDomain })}
      />
      <label>
        <input
          type="checkbox"
          checked={!!v.isPrivate}
          onChange={(e) => patch({ isPrivate: e.target.checked })}
        />
        {t('私密', 'Private')}
      </label>
      <small>{t('Work 只能读取非私密工作记录。', 'Work can only read non-private work records.')}</small>
    </div>
  )
}
function Sources({ review = false, first = false, state, close }: any) {
  const { t, en } = useLife()
  const providers = useData('dream.sources') || []
  const [selected, set] = useState<string[] | null>(
    review ? state.reviewSources : state.sources?.length ? state.sources : null,
  )
  const enabled = providers.filter((p: any) => p.enabled).map((p: any) => p.id)
  const ids = selected ?? (review && state.authorized ? state.sources : first ? enabled : ['jarvis'])
  const send = useSend()
  return (
    <Modal
      title={
        review
          ? t('复盘来源', 'Review sources')
          : first
            ? t('首次 Dreaming', 'First Dreaming')
            : t('追踪来源', 'Tracking sources')
      }
      close={close}
      wide
      save={first ? t('确认并开始', 'Confirm and start') : null}
      disabled={!review && !ids.length}
      submit={() =>
        send(
          first ? 'dream.first' : 'dream.config',
          first
            ? { confirm: true, sources: ids, english: en }
            : review
              ? { reviewSources: selected }
              : { sources: ids },
          close,
        )
      }
    >
      <p>
        {review
          ? t(
              '按小时统计本机已同步的记录。GitHub 仅统计本人的活动，信息、微信、WhatsApp 与飞书包含收发记录。',
              'Hourly activity uses synced local records. GitHub counts only your own activity; Messages, WeChat, WhatsApp and Feishu include sent and received activity.',
            )
          : t(
              '仅处理已选择且同步到本机的来源。整理时，所选记录及已有记忆（含私密记忆）可能发送给已配置的 Codex。',
              'Only synced records from selected sources are processed. Selected records and existing memories, including private ones, may be sent to your configured Codex client.',
            )}
      </p>
      {first && <FirstInfo />}
      <div className="lf-row lf-wrap">
        <Btn className="lf-link" onClick={() => set(providers.map((p: any) => p.id))}>
          {t('全选', 'Select all')}
        </Btn>
        <Btn className="lf-link" onClick={() => set([])}>
          {t('清空', 'Clear')}
        </Btn>
        <small>
          {t('已选', 'Selected')} {ids.length} · {t('已启用', 'Enabled')} {enabled.length}
        </small>
        <span className="lf-grow" />
        <Btn className="lf-link" onClick={() => set(null)}>
          {t('恢复默认', 'Restore defaults')}
        </Btn>
      </div>
      <div className="lf-grid">
        {providers.map((p: any) => (
          <label key={p.id} className={'lf-box lf-row' + (ids.includes(p.id) ? ' lf-active' : '')}>
            <img alt="" src={icon(p.id)} width={26} />
            <div className="lf-grow">
              <b>
                {en && p.nameEn ? p.nameEn : typeof p.name === 'string' ? p.name : p.name[en ? 'en' : 'zh']}
              </b>
              <small>
                {p.enabled ? p.count + ' ' + t('条记录', 'records') : t('尚未连接', 'Not connected')}
              </small>
            </div>
            <input
              type="checkbox"
              role="switch"
              checked={ids.includes(p.id)}
              onChange={(e) =>
                set(e.target.checked ? [...ids, p.id] : ids.filter((id: string) => id !== p.id))
              }
            />
          </label>
        ))}
      </div>
    </Modal>
  )
}
const VALID_HOME_SCOPES = ['none', 'work', 'combined', 'all'] as const
type HomeScope = (typeof VALID_HOME_SCOPES)[number]
const HOME_SCOPE_RANK: Record<HomeScope, number> = { none: 0, work: 1, combined: 2, all: 3 }
function normalizeHomeScope(raw: unknown): HomeScope | null {
  if (typeof raw !== 'string' || !raw) return null
  const mapped = ({ selected: 'none', memory: 'combined', full: 'all' } as Record<string, string>)[raw] ?? raw
  return (VALID_HOME_SCOPES as readonly string[]).includes(mapped) ? (mapped as HomeScope) : null
}
function useHomeScope(): HomeScope {
  const app = useApp()
  const hostScope =
    normalizeHomeScope(app?.boot?.settings?.homeScope) ??
    normalizeHomeScope(app?.boot?.settings?.scope)
  const fallback: HomeScope = hostScope ?? 'all'
  const current = app?.current
  const chats = app?.all?.items
  if (!current || !Array.isArray(chats)) return fallback
  const activeHomeChat = chats.find(
    (c: any) => c.id === current && !c.work && !c.mobile && !c.archived,
  )
  const chatScope = normalizeHomeScope(activeHomeChat?.scope)
  if (!chatScope) return fallback
  if (hostScope && HOME_SCOPE_RANK[chatScope] > HOME_SCOPE_RANK[hostScope]) return hostScope
  return chatScope
}
function useArchiveProposals(todosInput?: any[], memoriesInput?: any[]) {
  const todosData = useData(todosInput ? null : 'todo.list', all)
  const memoriesData = useData(memoriesInput ? null : 'memory.list', all)
  const todos = todosInput ?? todosData?.items ?? []
  const memories = memoriesInput ?? memoriesData?.items ?? []
  return useMemo(() => {
    const todoProposals = todos
      .filter((r: any) => !r.finished && r.proposal)
      .map((r: any) => ({
        kind: 'todo' as const,
        category: 'todo',
        id: r.id,
        version: r.version,
        title: r.text,
        proposal: r.proposal,
        at: r.updated,
        isPrivate: !!r.isPrivate,
        memoryId: r.memoryId || null,
        evidence: r.evidence,
      }))
    const linkedMemoryIds = new Set(todoProposals.map((t: any) => t.memoryId).filter(Boolean))
    const memoryProposals = memories
      .filter(
        (r: any) =>
          !r.frozen &&
          r.proposal &&
          ((r.category === 'tasks' && r.state < 4 && !linkedMemoryIds.has(r.id)) ||
            (r.category === 'projects' && r.state < 3)),
      )
      .map((r: any) => ({
        kind: 'memory' as const,
        category: r.category,
        id: r.id,
        version: r.version,
        title: r.title,
        proposal: r.proposal,
        at: r.proposalAt || r.updated,
        isPrivate: !!r.isPrivate,
        memoryId: null,
        evidence: r.evidence,
      }))
    return [...todoProposals, ...memoryProposals].sort((a, b) => (b.at || 0) - (a.at || 0))
  }, [todos, memories])
}
function AutoArchiveSheet({ items, close, inspectTodo }: any) {
  const { t, en } = useLife()
  const send = useSend()
  const [batch, confirmBatch] = useState<Array<{ kind: 'todo' | 'memory'; id: string; version: number }>>()
  const [evidenceIds, setEvidenceIds] = useState<string[]>()
  const batchChanged =
    batch &&
    (batch.length !== items.length ||
      batch.some(
        (item, i) =>
          item.kind !== items[i]?.kind ||
          item.id !== items[i]?.id ||
          item.version !== items[i]?.version,
      ))
  const dismiss = () => {
    confirmBatch(undefined)
    close()
  }
  const proposalText = (item: any) =>
    item.proposal === 'memory'
      ? t('关联任务已建议完成，请核对进度。', 'A linked task suggested completion. Check progress.')
      : item.proposal === 'dream'
        ? t('Dreaming 检测到已完成线索，请核对进度。', 'Dreaming found completion evidence. Check progress.')
        : item.proposal === 'assistant'
          ? t('助手建议完成并归档，请核对进度。', 'Assistant suggested completion. Check progress.')
          : String(item.proposal)
  return (
    <Modal title={t('自动归档', 'Auto archive')} close={dismiss}>
      <p>
        {t(
          '以下是 Jarvis 认为可能已经完成的项目、任务或待办。确认后会同步更新对应记录。',
          'Jarvis thinks these projects, tasks, or to-dos may be complete. Confirming updates matching records.',
        )}
      </p>
      {!items.length && <Empty icon={CheckCircle2}>{t('暂无需要确认的工作', 'Nothing to review')}</Empty>}
      <Pages
        items={items}
        render={(r: any) => {
          const isProject = r.kind === 'memory' && r.category === 'projects'
          const isTask = r.kind === 'memory' && r.category === 'tasks'
          const Icon = isProject ? FolderKanban : isTask ? CheckSquare2 : BadgeCheck
          const label = isProject
            ? t('项目', 'Project')
            : isTask
              ? t('任务', 'Task')
              : r.memoryId
                ? t('任务与待办', 'Task & to-do')
                : t('待办', 'To-do')
          return (
            <div key={r.kind + ':' + r.id} className="lf-box lf-stack daily-auto">
              <div className="lf-row">
                <Icon size={15} />
                {label}
                {r.isPrivate && <LockKeyhole size={12} />}
                <span className="lf-grow" />
                <small>{when(r.at, en)}</small>
              </div>
              <b>{r.title}</b>
              <small>{proposalText(r)}</small>
              {!r.isPrivate && !!r.evidence?.length && (
                <Btn
                  icon={Link}
                  onClick={() =>
                    r.kind === 'todo' && inspectTodo ? inspectTodo(r.id) : setEvidenceIds(r.evidence)
                  }
                >
                  {t('查看来源', 'View sources')}
                </Btn>
              )}
              <div className="lf-row">
                <Btn
                  onClick={() =>
                    send(
                      r.kind === 'todo' ? 'todo.confirm' : 'memory.confirm',
                      { id: r.id, version: r.version, accept: false },
                    )
                  }
                >
                  {r.kind === 'todo' ? t('保留待办', 'Keep open') : t('仍需跟进', 'Keep open')}
                </Btn>
                <Btn
                  icon={Check}
                  className="lf-primary"
                  onClick={() =>
                    send(
                      r.kind === 'todo' ? 'todo.confirm' : 'memory.confirm',
                      { id: r.id, version: r.version, accept: true },
                    )
                  }
                >
                  {t('确认完成', 'Confirm done')}
                </Btn>
              </div>
            </div>
          )
        }}
      />
      {!!items.length && (
        <div className="lf-row daily-archive-bar">
          <small className="lf-grow">{t('关联任务和待办只计一次', 'Linked tasks count once')}</small>
          <Btn
            className="lf-primary"
            onClick={() =>
              confirmBatch(items.map(({ kind, id, version }: any) => ({ kind, id, version })))
            }
          >
            {t('全部确认完成', 'Confirm all')} · {items.length}
          </Btn>
        </div>
      )}
      {batch && (
        <Modal
          title={t('全部确认完成', 'Confirm all')}
          close={() => confirmBatch(undefined)}
          disabled={batchChanged}
          save={t('确认完成', 'Confirm done')}
          submit={() => {
            const todoItems = batch
              .filter((x) => x.kind === 'todo')
              .map(({ id, version }) => ({ id, version }))
            const memItems = batch
              .filter((x) => x.kind === 'memory')
              .map(({ id, version }) => ({ id, version }))
            return send('todo.confirmAll', { items: todoItems, memories: memItems }, dismiss)
          }}
        >
          <p>
            {t(
              '将同时完成以下数量的项目、任务和待办并同步关联记录。',
              'Complete these projects, tasks, and to-dos together.',
            )}{' '}
            · {batch.length}
          </p>
          {batchChanged && (
            <small className="lf-warn">
              {t('待办已更新，请返回核对。', 'The list changed. Go back and review it.')}
            </small>
          )}
        </Modal>
      )}
      {evidenceIds && <Evidence ids={evidenceIds} close={() => setEvidenceIds(undefined)} />}
    </Modal>
  )
}
function AutoArchiveButton({ todos, memories, inspectTodo }: any) {
  const { t } = useLife()
  const [open, setOpen] = useState(false)
  const items = useArchiveProposals(todos, memories)
  return (
    <>
      <Btn icon={BadgeCheck} data-testid="life-auto-archive" onClick={() => setOpen(true)}>
        {t('自动归档', 'Auto archive')}
        <b className="lf-badge">{items.length}</b>
      </Btn>
      {open && <AutoArchiveSheet items={items} close={() => setOpen(false)} inspectTodo={inspectTodo} />}
    </>
  )
}
function Assistant({ page, tools }: any) {
  const { t, en } = useLife()
  const homeScope = useHomeScope()
  const [open, setOpen] = useState(false),
    [large, setLarge] = useState(false),
    [id, setId] = useState(''),
    [q, setQ] = useState(''),
    [busy, setBusy] = useState(false),
    [history, show] = useState(false),
    [readOnly, setRead] = useState(false),
    [allowManualOnce, setAllowManualOnce] = useState(false),
    [confirmManual, setConfirmManual] = useState(false),
    [live, setLive] = useState(''),
    [remove, drop] = useState<any>()
  const send = useSend(),
    threads = useData(id || history ? 'chat.list' : null, { page }) || []
  const current = threads.find((r: any) => r.id === id)
  const [proposed, offer] = useState<any>()
  const tail = useRef<HTMLDivElement>(null)
  const follow = useRef(true)
  const effectiveReadOnly = (current?.readOnly ?? readOnly) || homeScope !== 'all'
  const effectiveScope =
    homeScope === 'none'
      ? 'none'
      : effectiveReadOnly && homeScope === 'all'
        ? 'combined'
        : homeScope
  const canAllowManualOnce = !effectiveReadOnly && effectiveScope === 'all'
  useEffect(() => {
    setAllowManualOnce(false)
    setConfirmManual(false)
  }, [effectiveReadOnly, effectiveScope, id])
  useLayoutEffect(() => {
    follow.current = true
  }, [open, id])
  useEffect(() => {
    setLive('')
    return on('life.chat', (v) => {
      if (v.id === id && v.text && ['delta', 'text', 'assistant'].includes(v.type))
        setLive((s) => (s + v.text).slice(-32000))
    })
  }, [id])
  useEffect(() => {
    const el = tail.current
    if (!open || !el || !follow.current) return
    const frame = requestAnimationFrame(() => {
      if (follow.current) el.scrollTop = el.scrollHeight
    })
    return () => cancelAnimationFrame(frame)
  }, [open, id, current?.entries.length, live])
  const sendText = async (overrideManualOnce = false) => {
    if (!q.trim() || busy || current?.running || effectiveScope === 'none') return
    const once = (overrideManualOnce || allowManualOnce) && canAllowManualOnce
    setAllowManualOnce(false)
    follow.current = true
    setBusy(true)
    setLive('')
    await send(
      'chat.send',
      {
        page,
        text: q,
        id: id || undefined,
        english: en,
        readOnly: effectiveReadOnly,
        scope: effectiveScope,
        ...(once ? { allowManualOnce: true } : {}),
      },
      (thread) => {
        setId(thread.id)
        setQ('')
        setOpen(true)
      },
    )
    setBusy(false)
  }
  const subtitle =
    effectiveScope === 'none'
      ? t('仅所选 · 记忆检索已关闭', 'Selected only · Memory search off')
      : effectiveReadOnly
        ? effectiveScope === 'work'
          ? t('仅检索 · 工作记忆（非私密）', 'Search · Work non-private')
          : t('仅检索 · 非私密', 'Search · Non-private')
        : allowManualOnce
          ? t('含私密记忆 · 本次允许直接编辑手动记忆', 'Includes private · Manual edits allowed once')
          : t('含私密记忆 · 默认保护手动记录', 'Includes private · Protects manual records by default')
  return (
    <section className={'lf-agent' + (large ? ' lf-full' : '')} data-expanded={open}>
      <div className="lf-row lf-wrap">
        <Sparkles size={18} className="lf-blue" />
        <strong>
          {page === 'memory' ? t('与 Jarvis 对话', 'Chat with Jarvis') : t('主动追踪', 'Active tracking')}
        </strong>
        <small className="lf-grow">{subtitle}</small>
        {canAllowManualOnce && (page === 'memory' || open) && (
          <Btn
            icon={LockOpen}
            className="lf-manual-once"
            data-testid="life-allow-manual-once"
            aria-pressed={allowManualOnce}
            disabled={busy || current?.running}
            label={t('本次允许直接编辑手动记忆', 'Allow direct edits to manual memories once')}
            onClick={() =>
              allowManualOnce ? setAllowManualOnce(false) : setConfirmManual(true)
            }
          >
            {open && <span>{t('本次允许直接编辑手动记忆', 'Allow manual edits once')}</span>}
          </Btn>
        )}
        {open && (
          <Btn
            icon={Plus}
            label={t('新对话', 'New chat')}
            onClick={() => {
              setId('')
              setQ('')
              setAllowManualOnce(false)
            }}
          />
        )}
        {tools}
        <Btn icon={History} label={t('历史记录', 'History')} onClick={() => show(true)}>
          {page === 'todos' && !open && <span>{t('历史记录', 'History')}</span>}
        </Btn>
        <Btn
          icon={open ? ChevronUp : ChevronDown}
          label={open ? t('收起', 'Collapse') : t('展开', 'Expand')}
          onClick={() => {
            setOpen(!open)
            setLarge(false)
          }}
        />
        <Btn
          icon={large ? Minimize2 : Maximize2}
          label={large ? t('缩小', 'Restore') : t('放大', 'Maximize')}
          onClick={() => {
            setOpen(true)
            setLarge(!large)
          }}
        />
      </div>
      {open && (
        <div
          className="lf-thread"
          ref={tail}
          onScroll={(e) => {
            const el = e.currentTarget
            follow.current = el.scrollHeight - el.scrollTop - el.clientHeight < 32
          }}
        >
          {effectiveScope === 'none' && (
            <small>
              {t(
                '当前记忆范围为「不使用记忆」，记忆检索已关闭。可在对话输入框的记忆权限中调整。',
                'Memory access is off. Change memory access under the Chat composer to enable search.',
              )}
            </small>
          )}
          {!id && effectiveScope !== 'none' && (
            <div className="lf-stack">
              <strong>
                <img alt="" width={24} src={icon('jarvis')} /> Jarvis
              </strong>
              <small>
                {page === 'memory'
                  ? t('找找重复的记忆，告诉我哪些适合合并。', 'Find duplicate memories and suggest merges.')
                  : t(
                      '帮我梳理今天的待办，提醒我需要跟进的人。',
                      'Review today’s tasks and who I need to follow up with.',
                    )}
              </small>
              {homeScope === 'all' && (
                <label>
                  <input type="checkbox" checked={readOnly} onChange={(e) => setRead(e.target.checked)} />
                  {t('仅查询，不修改记录', 'Read only')}
                </label>
              )}
            </div>
          )}
          {current?.entries.map((e: any) => (
            <p key={e.id} className={'lf-pre lf-msg ' + (e.role === 'user' ? 'lf-user' : '')}>
              {e.text}
            </p>
          ))}
          {current?.running && <p className="lf-pre">{live || t('正在处理…', 'Working…')}</p>}
          {current?.error && <small>{hint(current.error, t)}</small>}
          {current?.proposal && !current.running && (
            <div className="lf-row lf-wrap">
              <Clock3 size={18} />
              <strong>{t('定时任务草稿', 'Scheduled task draft')}</strong>
              <small>{when(current.proposal.at, en)}</small>
              <Btn onClick={() => send('chat.resolve', { id, updated: current.updated })}>
                {t('取消', 'Discard')}
              </Btn>
              <Btn className="lf-primary" onClick={() => offer(current)}>
                {t('核对并保存', 'Review and save')}
              </Btn>
            </div>
          )}
        </div>
      )}
      {effectiveScope !== 'none' && (
        <div className="lf-input lf-row">
          {page === 'todos' && !open && (
            <span className="desk-prism" aria-hidden="true" style={{ width: 25, height: 25 }} />
          )}
          <textarea
            aria-label={t('与 Jarvis 对话', 'Chat with Jarvis')}
            rows={q.includes('\n') ? 3 : 1}
            placeholder={
              page === 'memory'
                ? t('找找重复的记忆，告诉我哪些适合合并。', 'Find duplicate memories and suggest merges.')
                : t('和 Jarvis 整理待办，或设置定时任务…', 'Ask Jarvis to organize tasks or set a schedule…')
            }
            value={q}
            onChange={(e) => {
              setQ(e.target.value)
              setOpen(true)
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing && e.nativeEvent.keyCode !== 229) {
                e.preventDefault()
                if (e.repeat || e.altKey || e.ctrlKey || e.metaKey) return
                sendText()
              }
            }}
          />
          <Btn
            icon={current?.running ? Square : ArrowUp}
            label={current?.running ? t('停止', 'Stop') : t('发送', 'Send')}
            className="lf-primary lf-round"
            disabled={busy || (!q.trim() && !current?.running)}
            onClick={() => (current?.running ? send('chat.stop', { id }) : sendText())}
          />
        </div>
      )}
      {confirmManual && (
        <Modal
          title={t('本次允许直接编辑手动记忆？', 'Allow direct edits to manual memories for this turn?')}
          close={() => setConfirmManual(false)}
          save={q.trim() ? t('仅本次允许并发送', 'Allow once and send') : t('仅本次允许', 'Allow once')}
          submit={async () => {
            setConfirmManual(false)
            if (q.trim()) {
              await sendText(true)
            } else {
              setAllowManualOnce(true)
            }
          }}
        >
          <p>
            {t(
              '可修改或合并指定的手动及置顶记忆，操作将直接保存。下一次发送自动恢复保护。',
              'This allows changing or merging manual and pinned memories for this turn only. Changes save directly and protection resumes on the next turn.',
            )}
          </p>
          {q.trim() && (
            <p className="lf-pre">
              {q.trim().slice(0, 350)}
              {q.trim().length > 350 ? '…' : ''}
            </p>
          )}
        </Modal>
      )}
      {proposed && <JobEditor item={proposed.proposal} close={() => offer(null)} thread={proposed} />}
      {history && (
        <Modal close={() => show(false)} title={t('历史记录', 'History')}>
          {threads.length === 0 && <Empty icon={History}>{t('暂无记录', 'No history yet')}</Empty>}
          {threads.map((h: any) => (
            <div key={h.id} className="lf-row">
              <Btn
                className="lf-grow lf-left"
                onClick={() => {
                  setOpen(true)
                  setId(h.id)
                  setQ('')
                  show(false)
                }}
              >
                {h.title}
              </Btn>
              <small>{when(h.updated, en)}</small>
              <Btn icon={Trash2} disabled={h.running} label={t('删除', 'Delete')} onClick={() => drop(h)} />
            </div>
          ))}
        </Modal>
      )}
      {remove && (
        <Confirm
          name={remove.title}
          close={() => drop(null)}
          onConfirm={() =>
            send('chat.delete', { id: remove.id }, () => {
              if (id === remove.id) setId('')
              drop(null)
            })
          }
        />
      )}
    </section>
  )
}

const typeInfo = (t: T) => [
  {
    id: 'people',
    name: t('人物', 'People'),
    icon: Users,
    color: '#8b72da',
    states: t('未分类|亲友|同事|师生|合作者', 'Unsorted|Friends & family|Colleague|Academic|Collaborator'),
    fields: t(
      '关系与角色|组织与其他身份|共同经历|双方承诺',
      'Relationship & role|Organization & aliases|Shared experiences|Mutual commitments',
    ),
  },
  {
    id: 'projects',
    name: t('项目', 'Projects'),
    icon: FolderKanban,
    color: '#439ce1',
    states: t('规划中|进行中|遇阻|已完成|已归档', 'Planned|In progress|Blocked|Done|Archived'),
    fields: t(
      '目标与验收|成员分工|进度与里程碑|阻塞与下一步|文档与仓库',
      'Goal & acceptance|Ownership|Progress & milestones|Blockers & next step|Documents & repositories',
    ),
  },
  {
    id: 'tasks',
    name: t('任务', 'Tasks'),
    icon: CheckSquare2,
    color: '#ee9638',
    states: t('待确认|待办|进行中|等待|完成|取消', 'Unconfirmed|To do|In progress|Waiting|Done|Canceled'),
    fields: t(
      '提出人|负责人|交付给|截止与提醒|依赖与等待|完成依据',
      'Requested by|Owner|Deliver to|Due & reminder|Dependencies|Evidence of completion',
    ),
  },
  {
    id: 'knowledge',
    name: t('知识', 'Knowledge'),
    icon: BookOpen,
    color: '#cc668b',
    states: t(
      '笔记|事实|经验|偏好|观点|决策|推断',
      'Note|Fact|Experience|Preference|Opinion|Decision|Inference',
    ),
    fields: t(
      '适用范围|证据与反例|备选方案|取舍原因|失效条件',
      'Scope|Evidence & counterexamples|Alternatives|Rationale|Invalidation',
    ),
  },
  {
    id: 'life',
    name: t('生活', 'Life'),
    icon: Leaf,
    color: '#32b298',
    states: t('个人记录|计划|自述|观测|趋势', 'Personal note|Plan|Reported|Observed|Trend'),
    fields: t(
      '活动与场景|频率|时间与地点|习惯与变化',
      'Activity & setting|Frequency|Time & place|Habits & changes',
    ),
  },
]
// Rendered at 2x from the production MemoryArt and SamplePortrait SwiftUI views.
// Each control owns its artwork, including controls in a portal or a second tab.
function MemoryGlyph({ kind, size = 34 }: { kind: string; size?: number }) {
  const style = { '--mp-glyph': size + 'px' } as React.CSSProperties
  return kind ? (
    <i className="mp-art" aria-hidden="true" data-motif={kind} style={style} />
  ) : (
    <span className="mp-art mp-art-overview" aria-hidden="true" style={style}>
      <svg viewBox="0 0 32 32" aria-hidden="true">
        {[5.5, 17.5].flatMap((x) =>
          [5.5, 17.5].map((y) => (
            <rect key={x + '-' + y} x={x} y={y} width={9} height={9} rx={2.5} fill="currentColor" />
          )),
        )}
      </svg>
    </span>
  )
}
function SampleFace({ index }: { index: number }) {
  return <i className="mp-face" data-portrait={index} aria-hidden="true" />
}
function MemoryAvatar({ row, profile, size = 36 }: any) {
  return row.category === 'people' ? (
    <span className="mp-avatar" style={{ width: size, height: size, fontSize: size * 0.42 }}>
      {row.samplePortraitIndex != null ? (
        <SampleFace index={row.samplePortraitIndex} />
      ) : (
        <Portrait row={row} profile={profile}>
          <MemoryInitial title={row.title} />
        </Portrait>
      )}
    </span>
  ) : (
    <MemoryGlyph kind={row.category} size={size} />
  )
}
function MemoryInitial({ title }: { title: string }) {
  const palette = ['#786ba6', '#478c85', '#6b8aa6', '#ba8052', '#997596', '#5e99a6', '#ba6b70', '#789263']
  const chars = Array.from(title.trim())
  const color = palette[chars.reduce((a, c) => a + c.codePointAt(0)!, 0) % palette.length]
  return (
    <span aria-hidden="true" className="mp-initial" style={{ backgroundColor: color }}>
      {chars[0]}
    </span>
  )
}

function Evidence({ ids, close }: any) {
  const { t, en } = useLife()
  const data = useData('event.list', { ids, limit: 1000 })
  return (
    <Modal title={t('来源记录', 'Source records')} close={close} wide>
      {data?.items.length === 0 && (
        <Empty>{t('本机没有可用的来源记录。', 'No source records are available.')}</Empty>
      )}
      <Pages
        items={data?.items || []}
        render={(r: any) => (
          <article className="lf-box lf-stack" key={r.id}>
            <small>
              {r.source} · {when(r.at, en)}
              {r.actor ? ' · ' + r.actor : ''}
            </small>
            <b>{r.title}</b>
            <div className="lf-pre">{r.body}</div>
          </article>
        )}
      />
    </Modal>
  )
}
function Rating({ value, onChange }: any) {
  const { t } = useLife()
  return (
    <label>
      {t('重要度', 'Importance')}
      <select value={value || 2} onChange={(e) => onChange(+e.target.value)}>
        {[1, 2, 3, 4, 5].map((n) => (
          <option key={n}>{n}</option>
        ))}
      </select>
    </label>
  )
}
function Contacts({ id }: any) {
  const { t, en, version } = useLife()
  const stats = usePeopleActivity(true, version, id)
  const maximum = Math.max(1, ...(stats?.days?.map((d: any) => d.n) || []))
  return (
    <div className="lf-box">
      <div className="lf-row lf-wrap">
        <Users size={15} />
        <strong>{t('联系频率', 'Contact frequency')}</strong>
        <span className="lf-grow" />
        <small>{stats?.last ? when(stats.last, en) : t('暂无近期联系数据', 'No recent contact data')}</small>
      </div>
      {stats?.source === 'feishu' && stats.total != null && (
        <small>
          {t(
            '飞书私聊 · 近 30 天 ' + stats.total + ' 条 · 导入时共 ' + stats.interactions + ' 条',
            'Feishu direct messages · ' + stats.total + ' in 30 days · ' + stats.interactions + ' at import',
          )}
        </small>
      )}
      {stats?.total > 0 && (
        <>
          <div
            className="lf-contact-chart"
            style={{ gridTemplateColumns: 'repeat(' + stats.days.length + ',minmax(0,1fr))' }}
          >
            {stats.days.map((d: any) => (
              <i
                key={d.key}
                title={d.key + ' · ' + d.n}
                style={{ height: Math.max(2, (d.n / maximum) * 42) }}
              />
            ))}
          </div>
          {stats.source !== 'feishu' && (
            <small>
              {t('近 30 天发送人名称一致的记录', 'Records with matching sender names in the last 30 days')} ·{' '}
              {stats.total}
            </small>
          )}
        </>
      )}
    </div>
  )
}
function MemoryEditor({ item, items, edit, close, saved, profile, count, onDelete }: any) {
  const { t, en } = useLife(),
    send = useSend()
  const [v, set] = useState<any>(item),
    [mode, setMode] = useState(''),
    [query, search] = useState(''),
    [merge, choose] = useState<{ id: string; version: number }>(),
    [linking, setLinking] = useState(false)
  const [portraitDraft, changePhoto] = useState<any>({}),
    [loadingPhoto, loadPhoto] = useState(false)
  const linkedTodos = useData(v.id && v.category === 'tasks' ? 'todo.list' : null, all)
  const pairedTodo =
    v.id && v.category === 'tasks'
      ? linkedTodos?.items?.find((row: any) => row.memoryId === v.id)
      : undefined
  const profileEdit = v.category === 'people' && !item.frozen
  const manual = portraitDraft.heatOverride === undefined ? profile?.heat : portraitDraft.heatOverride
  const patch = (p: any) => set({ ...v, ...p })
  const addTodo = async () => {
    setLinking(true)
    try {
      await send('todo.save', { memoryId: v.id, memoryVersion: v.version }, (receipt) => {
        // Preserve unsaved fields. A later phone edit must still cause a conflict.
        if (Number.isSafeInteger(receipt.memoryVersion))
          set((draft: any) =>
            draft.id === v.id && draft.version === v.version
              ? { ...draft, version: receipt.memoryVersion }
              : draft,
          )
        toast(t('已添加到待办', 'Added to to-dos'))
      })
    } finally {
      setLinking(false)
    }
  }
  const types = typeInfo(t),
    type = types.find((k) => k.id === v.category)!
  const fields = type.fields.split('|'),
    defaults = typeInfo((a, b) => b)
      .find((k) => k.id === v.category)!
      .fields.split('|')
  const other = items.filter((r: any) => r.id !== v.id),
    matches = other.filter((r: any) => r.title.toLowerCase().includes(query.toLowerCase()))
  const valid = matches.filter((r: any) => r.category === v.category && r.memoryDomain === v.memoryDomain)
  const done = () => close(),
    cancel = () => setMode('')
  return (
    <Modal
      title={(v.id ? t('编辑', 'Edit ') : t('新建', 'New ')) + type.name}
      close={close}
      wide
      submit={() =>
        send(
          profileEdit ? 'memory.people.save' : 'memory.save',
          profileEdit
            ? { ...v, heatOverride: portraitDraft.heatOverride, portrait: portraitDraft.portrait }
            : v,
          (row) => {
            if (row.category === 'people') saved?.(row)
            done()
          },
        )
      }
      disabled={linking || loadingPhoto || !v.title?.trim()}
      foot={
        v.id && (
          <>
            <Btn
              icon={Trash2}
              className="lf-danger"
              label={t('删除', 'Delete')}
              disabled={linking}
              onClick={() => setMode('remove')}
            />
            <Btn
              disabled={linking}
              onClick={() => {
                search('')
                choose(undefined)
                setMode('merge')
              }}
            >
              {t('合并…', 'Merge…')}
            </Btn>
            {v.category === 'tasks' && (
              <Btn disabled={linking} onClick={addTodo}>
                {t('添加到待办', 'Add to to-dos')}
              </Btn>
            )}
          </>
        )
      }
    >
      <div className="lf-row lf-wrap mp-editor-tools" style={{ '--color': type.color } as React.CSSProperties}>
        <MemoryGlyph kind={type.id} size={39} />
        <select
          aria-label={t('类别', 'Category')}
          value={type.id}
          onChange={(e) => {
            changePhoto({})
            patch({
              category: e.target.value,
              state: 0,
              ...(!v.id ? { memoryDomain: e.target.value === 'life' ? 'personal' : 'work' } : {}),
              ...(!v.id && e.target.value === 'life' ? { isPrivate: true } : {}),
            })
          }}
        >
          {types.map((k) => (
            <option key={k.id} value={k.id}>
              {k.name}
            </option>
          ))}
        </select>
        <select
          aria-label={t('状态', 'Status')}
          value={v.state || 0}
          onChange={(e) => patch({ state: +e.target.value })}
        >
          {type.states.split('|').map((s, i) => (
            <option key={i} value={i}>
              {s}
            </option>
          ))}
        </select>
        {type.id === 'people' && (
          <select
            aria-label={t('分组', 'Group')}
            value={v.peopleGroup || 'friends'}
            onChange={(e) => patch({ peopleGroup: e.target.value })}
          >
            <option value="friends">{t('朋友', 'Friends')}</option>
            <option value="family">{t('亲人', 'Family')}</option>
          </select>
        )}
        <span className="lf-grow" />
        <Rating value={v.importance} onChange={(importance: number) => patch({ importance })} />
      </div>
      <input
        data-initial-focus=""
        className="mp-editor-title"
        required
        maxLength={500}
        placeholder={type.id === 'people' ? t('姓名全称', 'Full name') : t('标题', 'Title')}
        value={v.title || ''}
        onChange={(e) => patch({ title: e.target.value })}
      />
      <textarea
        placeholder={
          type.id === 'people' ? t('人物笔记', 'Notes about this person') : t('记忆内容', 'Memory details')
        }
        maxLength={128000}
        value={v.body || ''}
        rows={6}
        onChange={(e) => patch({ body: e.target.value })}
      />
      <Privacy v={v} patch={patch} />
      {profileEdit && (
        <PersonOptions
          row={item}
          profile={profile}
          count={count}
          draft={portraitDraft}
          change={changePhoto}
          busy={loadingPhoto}
          loading={loadPhoto}
          t={t}
        />
      )}
      {item.id && item.category === 'people' && profileEdit && manual == null && <Contacts id={item.id} />}
      <div className="lf-row lf-wrap mp-editor-dates">
        <label>
          {t('发生时间', 'Occurred')}
          <input
            type="datetime-local"
            value={timeOf(v.occurred)}
            onChange={(e) => patch({ occurred: ms(e.target.value) })}
          />
        </label>
        <label>
          {t('截止时间', 'Due')}
          <input
            type="datetime-local"
            value={timeOf(v.deadline)}
            onChange={(e) => patch({ deadline: ms(e.target.value) })}
          />
        </label>
        <label>
          <input type="checkbox" checked={!!v.pinned} onChange={(e) => patch({ pinned: e.target.checked })} />
          {t('置顶', 'Pin')}
        </label>
        <label>
          <input type="checkbox" checked={!!v.frozen} onChange={(e) => patch({ frozen: e.target.checked })} />
          {t('冷冻', 'Freeze')}
        </label>
      </div>
      <details>
        <summary>{t('更多信息', 'More details')}</summary>
        {[...defaults, ...Object.keys(v.fields || {}).filter((k) => !defaults.includes(k))].map((name, i) => (
          <label className="lf-block" key={name}>
            {fields[i] || name}
            <textarea
              maxLength={8000}
              rows={2}
              value={v.fields?.[name] || ''}
              onChange={(e) => patch({ fields: { ...v.fields, [name]: e.target.value } })}
            />
          </label>
        ))}
      </details>
      <details open={!!v.links?.length || undefined}>
        <summary>
          {t('关联记忆', 'Linked memories')} · {v.links?.length || 0}
        </summary>
        <div className="lf-row lf-wrap">
          {other
            .filter((r: any) => v.links?.includes(r.id))
            .map((r: any) => (
              <div key={r.id} className="lf-row">
                <Btn icon={Link} onClick={() => edit(r)}>
                  {r.title}
                </Btn>
                <Btn
                  icon={X}
                  label={t('取消关联', 'Unlink')}
                  onClick={() => patch({ links: v.links.filter((l: string) => l !== r.id) })}
                />
              </div>
            ))}
        </div>
        <input
          type="search"
          placeholder={t('搜索要关联的记忆', 'Find a memory to link')}
          value={query}
          onChange={(e) => search(e.target.value)}
        />
        <div className="lf-row lf-wrap">
          <Pages
            key={query}
            limit={8}
            items={matches.filter((r: any) => !v.links?.includes(r.id))}
            render={(r: any) => (
              <Btn key={r.id} icon={Plus} onClick={() => patch({ links: [...(v.links || []), r.id] })}>
                {r.title}
              </Btn>
            )}
          />
        </div>
      </details>
      {v.id && (
        <div className="lf-row lf-wrap">
          <small>
            {v.source === 'dream' ? 'Dreaming' : t('手动记录', 'Manual')} · {when(v.updated, en)}
          </small>
          {!!v.evidence?.length && (
            <Btn onClick={() => setMode('evidence')}>
              {t('查看来源', 'View sources')} · {v.evidence.length}
            </Btn>
          )}
        </div>
      )}
      {mode === 'evidence' && <Evidence ids={v.evidence} close={cancel} />}
      {mode === 'remove' && (
        <Confirm
          name={
            pairedTodo
              ? t(
                  '「' + item.title + '」及其同步的待办将一并删除，所属项目会保留。',
                  '“' + item.title + '” and its linked to-do will be deleted. Its project will remain.',
                )
              : item.title
          }
          close={cancel}
          onConfirm={() =>
            send('memory.delete', { id: v.id, version: v.version }, () => {
              onDelete?.(v)
              done()
            })
          }
        />
      )}
      {mode === 'merge' && (
        <Modal
          close={cancel}
          title={t('合并已保存的记忆', 'Merge saved memories')}
          save={t('合并', 'Merge')}
          submit={() =>
            merge &&
            send(
              'memory.merge',
              { keep: v.id, keepVersion: v.version, drop: merge.id, dropVersion: merge.version },
              done,
            )
          }
          disabled={!merge}
        >
          <p>
            {t(
              '选择要并入以下记忆的一条记录。合并仅使用已保存的内容，不能撤销。',
              'Choose a record to merge into this memory. Only saved contents will be used. This cannot be undone.',
            )}{' '}
            <b>{item.title}</b>
          </p>
          <input
            type="search"
            value={query}
            onChange={(e) => {
              choose(undefined)
              search(e.target.value)
            }}
            placeholder={t('搜索记忆', 'Search memories')}
          />
          <Pages
            items={valid}
            render={(r: any) => (
              <label key={r.id}>
                <input
                  type="radio"
                  name="merge"
                  checked={merge?.id === r.id}
                  onChange={() => choose({ id: r.id, version: r.version })}
                />
                {r.title}
              </label>
            )}
          />
          {!valid.length && (
            <small>{t('没有同类别、同领域的记录。', 'No records of the same type and domain.')}</small>
          )}
        </Modal>
      )}
    </Modal>
  )
}
// The contact layout is independent of the animation clock. As in PeopleFlow.swift,
// share 27 samples across the strands in a ribbon and keep the pointer trail bounded.
type Ripple = { x: number; y: number; born: number; strength: number }
function drawRibbons(
  ctx: CanvasRenderingContext2D,
  width: number,
  height: number,
  time: number,
  trail: Ripple[],
  light: boolean,
) {
  ctx.clearRect(0, 0, width, height)
  const radius = Math.min(205, Math.max(135, height * 0.36))
  const waves = trail.map(({ x, y, born, strength }) => {
    const age = Math.max(0, time - born)
    return {
      x: x * width,
      y: y * height,
      amplitude: strength * (1 - Math.exp(-30 * age)) * Math.exp(-4.25 * age) * Math.cos(8 * age),
    }
  })
  const dx = width / 24
  for (const top of [true, false]) {
    const phase = time * (top ? 0.36 : -0.32) + (top ? 0 : 1.47)
    const samples = []
    for (let i = -1; i <= 25; i++) {
      const x = i * dx,
        u = (top ? x : width - x) / width,
        edge = u ** 6
      const drift = 0.075 * Math.sin(7.4 * u - phase + 1.8) + 0.029 * Math.cos(12 * u + phase * 0.69 - 1.1)
      const base = (0.1 + drift + 0.185 * edge) * height
      const y = top ? base : height - base
      let pull = 0
      for (const wave of waves) {
        const ds = (x - wave.x) / radius,
          dt = (y - wave.y) / radius
        pull += wave.amplitude * Math.max(0, 1 - ds * ds - dt * dt) ** 3
      }
      const d = (36 * pull) / Math.sqrt(1 + 0.57 * pull * pull)
      const spread = height * (0.089 * Math.sin(7.1 * u + phase * 0.8 - 1.12) + 0.121 * edge)
      const bow = height * 0.045 * Math.cos(9.3 * u - phase * 0.95 + 0.48) + d * 0.19
      samples.push({ baseline: y + d, spread, bow })
    }
    const gradient = ctx.createLinearGradient(width * (top ? 0.08 : 0.92), 0, top ? width : 0, 0)
    gradient.addColorStop(0, '#409aff00')
    gradient.addColorStop(0.32, '#7867ea47')
    gradient.addColorStop(0.64, light ? '#197ce8df' : '#5ca4ffdf')
    gradient.addColorStop(0.91, light ? '#6757df' : '#a289ff')
    gradient.addColorStop(1, '#896ef6ad')
    ctx.strokeStyle = gradient
    const ys = new Float64Array(27)
    for (let line = 0; line <= 24; line++) {
      const s = line / 12 - 1
      for (let i = 0; i < samples.length; i++) {
        const c = samples[i]
        ys[i] = c.baseline + s * c.spread + (1 - s * s) * c.bow
      }
      ctx.globalAlpha = (light ? 0.3 : 0.34) * (0.68 + 0.32 * Math.cos(8.4 * s + time * 0.49))
      ctx.lineWidth = line % 8 === 0 ? 0.93 : 0.61
      ctx.beginPath()
      ctx.moveTo(0, ys[1])
      for (let i = 1; i <= 24; i++) {
        ctx.bezierCurveTo(
          dx * (i - 2 / 3),
          ys[i] + (ys[i + 1] - ys[i - 1]) / 6,
          dx * (i - 1 / 3),
          ys[i + 1] - (ys[i + 2] - ys[i]) / 6,
          i * dx,
          ys[i + 1],
        )
      }
      ctx.stroke()
    }
  }
}
const PeopleFlow = React.memo(function PeopleFlow() {
  const surface = useRef<HTMLCanvasElement>(null)
  useEffect(() => {
    const canvas = surface.current!,
      ctx = canvas.getContext('2d')
    if (!ctx) return
    const area = canvas.parentElement!,
      route = canvas.closest('main')
    const reduced = matchMedia('(prefers-reduced-motion: reduce)')
    const trail: Ripple[] = []
    let width = 0,
      height = 0,
      raf = 0,
      last = 0,
      visible = false,
      active = false,
      time = 1.2
    let previous: { x: number; y: number; at: number } | null = null
    const draw = () =>
      drawRibbons(ctx, width, height, time, trail, document.documentElement.classList.contains('light'))
    const tick = (timestamp: number) => {
      if (!active) return
      if (timestamp - last >= 1000 / 30 - 1) {
        time += Math.min(0.1, (timestamp - last) / 1000)
        last = timestamp
        while (trail.length && time - trail[0].born >= 1.45) trail.shift()
        draw()
      }
      raf = requestAnimationFrame(tick)
    }
    const update = () => {
      cancelAnimationFrame(raf)
      const present =
        visible && width > 0 && height > 0 && !document.hidden && (!route || route.hasAttribute('data-view'))
      active = present && document.hasFocus() && !reduced.matches
      canvas.dataset.motion = active ? 'running' : reduced.matches ? 'reduced' : 'paused'
      if (!active) {
        trail.length = 0
        previous = null
        if (reduced.matches) time = 1.2
      }
      if (present) draw()
      if (active) {
        last = performance.now()
        raf = requestAnimationFrame(tick)
      }
    }
    const resize = new ResizeObserver(([entry]) => {
      width = entry.contentRect.width
      height = entry.contentRect.height
      const ratio = Math.min(1.5, window.devicePixelRatio)
      canvas.width = Math.round(width * ratio)
      canvas.height = Math.round(height * ratio)
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0)
      update()
    })
    const observer = new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting
      update()
    })
    const changes = new MutationObserver(update)
    if (route) changes.observe(route, { attributes: true, attributeFilter: ['data-view'] })
    changes.observe(document.documentElement, { attributes: true, attributeFilter: ['class'] })
    const hover = (e: PointerEvent) => {
      if (!active) return
      const at = performance.now(),
        x = e.clientX,
        y = e.clientY
      const anchor = previous
      if (!anchor || at - anchor.at > 250) {
        previous = { at, x, y }
        return
      }
      const travel = Math.hypot(x - anchor.x, y - anchor.y),
        elapsed = at - anchor.at
      if (travel < 2 || (elapsed < 45 && travel < 19)) return
      previous = { at, x, y }
      const bounds = canvas.getBoundingClientRect()
      const sign =
        Math.abs(y - anchor.y) > 0.32 * travel
          ? Math.sign(y - anchor.y)
          : y - bounds.top < height / 2
            ? 1
            : -1
      if (trail.length >= 16) trail.shift()
      trail.push({
        x: (x - bounds.left) / width,
        y: (y - bounds.top) / height,
        born: time,
        strength: sign * Math.min(1, travel / Math.max(12, elapsed * 0.49)),
      })
    }
    const leave = () => {
      previous = null
    }
    area.addEventListener('pointermove', hover)
    area.addEventListener('pointerleave', leave)
    resize.observe(canvas)
    observer.observe(canvas)
    window.addEventListener('focus', update)
    window.addEventListener('blur', update)
    document.addEventListener('visibilitychange', update)
    reduced.addEventListener('change', update)
    return () => {
      cancelAnimationFrame(raf)
      observer.disconnect()
      resize.disconnect()
      changes.disconnect()
      area.removeEventListener('pointermove', hover)
      area.removeEventListener('pointerleave', leave)
      window.removeEventListener('focus', update)
      window.removeEventListener('blur', update)
      document.removeEventListener('visibilitychange', update)
      reduced.removeEventListener('change', update)
    }
  }, [])
  return <canvas className="lf-flow" aria-hidden="true" ref={surface} />
})
function People({ items, edit, activity, profiles, inspect, selected }: any) {
  const { t } = useLife()
  const [zoom, set] = useState(1),
    [page, go] = useState(0)
  const area = useRef<HTMLDivElement>(null),
    [width, measure] = useState(760),
    [available, fit] = useState(460)
  useEffect(() => {
    const graph = area.current!
    const screen = graph.closest<HTMLElement>('.lf-page')
    const observer = new ResizeObserver(() => {
      if (!graph.clientWidth) return
      measure(graph.clientWidth)
      if (screen) {
        const top = graph.getBoundingClientRect().top - screen.getBoundingClientRect().top + screen.scrollTop
        fit(Math.max(320, Math.floor(screen.clientHeight - top - 64)))
      }
    })
    observer.observe(graph)
    if (screen) observer.observe(screen)
    return () => observer.disconnect()
  }, [])
  const count = 24,
    max = Math.max(0, Math.ceil(items.length / count) - 1),
    start = Math.min(max, page) * count
  const visible = items.slice(start, start + count),
    w = Math.max(visible.length > 8 ? 390 : 320, width) * zoom,
    h = Math.min(available, visible.length > 8 ? 520 : 470) * zoom,
    diameter = Math.min(50 * zoom, h * (visible.length > 8 ? 0.13 : 0.16))
  const center = () => {
    const node = area.current
    if (node)
      node.scrollTo((node.scrollWidth - node.clientWidth) / 2, (node.scrollHeight - node.clientHeight) / 2)
  }
  useLayoutEffect(center, [w, h, start])
  return (
    <section className="lf-map">
      <PeopleFlow />
      <div className="lf-graph" ref={area}>
        <div style={{ position: 'relative', marginInline: 'auto', width: w, height: h }}>
          <div className="lf-center" style={{ width: diameter * 1.21, height: diameter * 1.21 }}>
            {t('我', 'Me')}
          </div>
          {visible.map((p: any, i: number) => {
            const profile = profiles?.[p.id]?.version === p.version ? profiles[p.id] : undefined
            const score = distanceScore(profile?.heat, activity?.[p.id])
            const ring = i < 8 ? 1 : 2,
              n = ring === 1 ? Math.min(visible.length, 8) : visible.length - 8,
              a = ((i - (ring === 1 ? 0 : 8)) * 2 * Math.PI) / n + 0.16
            const f =
                score < 0
                  ? visible.length <= 8
                    ? 0.377
                    : ring === 1
                      ? 0.23
                      : 0.414
                  : visible.length <= 8
                    ? 0.377 - 0.09 * score
                    : ring === 1
                      ? 0.23 - 0.018 * score
                      : 0.414 - 0.015 * score,
              x = w * f * Math.cos(a),
              y = h * f * Math.sin(a)
            return (
              <React.Fragment key={p.id}>
                <div
                  className="lf-ray"
                  style={{ width: Math.hypot(x, y), transform: 'rotate(' + Math.atan2(y, x) + 'rad)' }}
                />
                <Btn
                  className="lf-person"
                  style={{
                    left: w / 2 + x,
                    top: h / 2 + y,
                    width: diameter,
                    height: diameter,
                    fontSize: Math.max(10, Math.min(14, diameter / (p.title.length > 5 ? 4.6 : 4))),
                  }}
                  label={p.title}
                  aria-pressed={selected === p.id}
                  onClick={() => inspect(p)}
                  onContextMenu={(e) => {
                    e.preventDefault()
                    inspect(p)
                  }}
                >
                  {p.samplePortraitIndex != null ? (
                    <>
                      <SampleFace index={p.samplePortraitIndex} />
                      <span className="mp-face-name">{p.title}</span>
                    </>
                  ) : (
                    <Portrait row={p} profile={profile}>
                      <span>{p.title}</span>
                    </Portrait>
                  )}
                  {profile?.heat != null ? (
                    <small className="pi-activity pp-manual" title={t('手动调整距离', 'Manual position')}>
                      ✎ {profile.heat}
                    </small>
                  ) : (
                    activity?.[p.id] != null && (
                      <small
                        className="pi-activity"
                        title={t('近 30 天联系次数', 'Contacts in the past 30 days')}
                      >
                        {activity[p.id]}
                      </small>
                    )
                  )}
                </Btn>
              </React.Fragment>
            )
          })}
        </div>
      </div>
      <div className="lf-row">
        <span className="lf-grow" />
        {max > 0 && (
          <>
            <Btn
              icon={ChevronLeft}
              label={t('上一页', 'Previous')}
              disabled={!start}
              onClick={() => go(start / count - 1)}
            />
            {start / count + 1}/{max + 1}
            <Btn
              icon={ChevronRight}
              label={t('下一页', 'Next')}
              disabled={start / count === max}
              onClick={() => go(start / count + 1)}
            />
          </>
        )}
        <Btn
          icon={Minus}
          label={t('缩小', 'Zoom out')}
          disabled={zoom <= 0.8}
          onClick={() => set(Math.max(0.8, zoom - 0.2))}
        />
        <Btn
          icon={Crosshair}
          label={t('回到中心', 'Recenter')}
          onClick={() => {
            set(1)
            center()
          }}
        />
        <small>
          {items.length} · {Math.round(zoom * 100)}%
        </small>
        <Btn
          icon={Plus}
          label={t('放大', 'Zoom in')}
          disabled={zoom >= 2}
          onClick={() => set(Math.min(2, zoom + 0.2))}
        />
      </div>
    </section>
  )
}
type Topic = {
  id: string
  version: number
  category: string
  state: number
  updated: number
  occurred?: number
  deadline?: number
  title: string
  body: string
  source: string
  importance?: number
  pinned: boolean
  isPrivate: boolean
  frozen: boolean
  memoryDomain: string
  dreamManaged: boolean
  fields: Record<string, string>
  links: string[]
  evidence: string[]
  preview?: boolean
  peopleGroup?: PeopleGroup
  samplePortraitIndex?: number
  sampleInteractions?: number
}
type EditTopic = (item: Partial<Topic>) => void
type TopicProps = { row: Topic; edit: EditTopic; linked: Topic[] }
type BoardProps = { rows: Topic[]; edit: EditTopic; related: (r: Topic) => Topic[] }

// Mirror macOS TopicIndex. Only explicit edges in the visible library count.
// A link in either direction is sufficient. Mutual links count once.
function topicIndex(library: Topic[]) {
  const records = new Map(library.map((r) => [r.id, r]))
  const neighbors = new Map<string, Set<Topic>>()
  const add = (id: string, other: Topic) => {
    if (!neighbors.has(id)) neighbors.set(id, new Set())
    neighbors.get(id)!.add(other)
  }
  for (const row of library)
    for (const id of row.links || []) {
      const other = records.get(id)
      if (!other || other === row) continue
      add(row.id, other)
      add(other.id, row)
    }
  const links = new Map([...neighbors].map(([key, set]) => [key, Array.from(set)]))
  return (row: Topic) => links.get(row.id) || []
}

const topicKeys = new Map(typeInfo((_, en) => en).map((k) => [k.id, k.fields.split('|')]))
function topicField(row: Topic, slot: number) {
  return row.fields?.[topicKeys.get(row.category)![slot]]?.trim() || row.fields?.[slot]?.trim()
}
function lastActivity(row: Topic) {
  return row.dreamManaged ? row.occurred || row.updated : Math.max(row.occurred || 0, row.updated)
}
function dormant(row: Topic, cutoff: number) {
  return row.category === 'projects' && row.state < 3 && !row.pinned && lastActivity(row) <= cutoff
}
function TopicMarks({ row }: { row: Topic }) {
  const { t } = useLife()
  return (
    <>
      {row.pinned && <Pin size={14} aria-label={t('置顶', 'Pinned')} />}
      {row.isPrivate && <LockKeyhole size={14} aria-label={t('私密', 'Private')} />}
      {row.frozen && <Snowflake size={14} aria-label={t('冷冻', 'Frozen')} />}
    </>
  )
}
function TopicState({ row, held = false }: { row: Topic; held?: boolean }) {
  const { t } = useLife(),
    send = useSend()
  const [busy, wait] = useState(false)
  const names = typeInfo(t)
    .find((item) => item.id === row.category)!
    .states.split('|')
  if (row.preview) return <span className="lf-topic-status">{names[row.state]}</span>
  return (
    <select
      className="lf-topic-status"
      aria-label={t('更改状态', 'Change status') + ' · ' + row.title}
      value={held ? 'held' : row.state}
      disabled={busy}
      onChange={async (e) => {
        const state = Number(e.target.value)
        wait(true)
        try {
          await send('memory.save', { id: row.id, version: row.version, state })
        } finally {
          wait(false)
        }
      }}
    >
      {held && (
        <option disabled value="held">
          {t('已搁置', 'On hold')}
        </option>
      )}
      {names.map((name, i) => (
        <option key={i} value={i}>
          {held && i === 1 ? t('恢复跟进', 'Resume tracking') : name}
        </option>
      ))}
    </select>
  )
}
function Rank({ row }: { row: Topic }) {
  const { t } = useLife()
  return (
    <small className="lf-rank" data-rank={row.importance} aria-label={t('重要度', 'Importance')}>
      <Flag size={11} />
      {row.importance ?? t('未分级', 'Unrated')}
    </small>
  )
}
function Discuss({ row, onDismiss }: { row: Topic; onDismiss?: () => void }) {
  const { t } = useLife()
  if (row.preview) return null
  const title = t('与 Jarvis 讨论', 'Discuss with Jarvis')
  return (
    <Btn
      className="lf-link"
      label={title + ' · ' + row.title}
      icon={Send}
      onClick={() => {
        onDismiss?.()
        // Only prepare the draft. Never send, or expand hidden linked content.
        const kind = typeInfo(t).find((item) => item.id === row.category)!
        navigate(
          'chat',
          [kind.name + ' · ' + row.title, kind.states.split('|')[row.state], row.body]
            .filter(Boolean)
            .join('\n\n'),
        )
      }}
    />
  )
}

function Related({ rows, edit, title }: { rows: Topic[]; edit: EditTopic; title: string }) {
  if (!rows.length) return null
  return (
    <details className="lf-topic-links">
      <summary>
        {title} · {rows.length}
      </summary>
      <div className="lf-stack">
        <Pages
          items={rows}
          limit={10}
          render={(r: Topic) => (
            <Btn key={r.id} className="lf-left" icon={Link} onClick={() => edit(r)}>
              <span className="lf-ellipsis lf-grow">{r.title}</span>
              <TopicMarks row={r} />
            </Btn>
          )}
        />
      </div>
    </details>
  )
}
function addTask(edit: EditTopic, parent?: Topic, overrides: Partial<Topic> = {}) {
  edit({
    category: 'tasks',
    state: 1,
    memoryDomain: parent?.memoryDomain || 'work',
    links: parent ? [parent.id] : [],
    isPrivate: parent?.isPrivate || false,
    ...overrides,
  })
}
function ProjectCard({ row, linked, edit }: TopicProps) {
  const { t, en } = useLife()
  const tasks = linked.filter((r) => r.category === 'tasks' && r.state !== 5)
  const done = tasks.filter((r) => r.state === 4).length
  const people = linked.filter((r) => r.category === 'people')
  const progress = done / (tasks.length || 1)
  const progressColor =
    progress === 1 ? '#24b883' : progress >= 0.5 ? '#20a99d' : progress ? 'var(--blue)' : 'var(--muted)'
  return (
    <article className="lf-topic-card lf-project">
      <div className="lf-row lf-wrap">
        <TopicState row={row} />
        <TopicMarks row={row} />
        <span className="lf-grow" />
        {!row.preview && (
          <Btn icon={Plus} className="lf-link" onClick={() => addTask(edit, row)}>
            {t('添加任务', 'Add task')}
          </Btn>
        )}
      </div>
      <Btn className="lf-topic-body lf-left" onClick={() => edit(row)}>
        <div className="lf-grow">
          <strong className="lf-excerpt">{row.title}</strong>
          <p className="lf-excerpt">{topicField(row, 0) || row.body}</p>
        </div>
        {tasks.length ? (
          <span
            className="lf-project-count"
            role="progressbar"
            aria-valuemin={0}
            aria-valuemax={tasks.length}
            aria-valuenow={done}
            aria-label={t(
              '可见关联任务完成数，排除取消项',
              'Visible linked tasks completed, excluding cancellations',
            )}
            title={t(
              '可见关联任务完成数，排除取消项',
              'Visible linked tasks completed, excluding cancellations',
            )}
            style={{
              backgroundImage:
                'conic-gradient(' + progressColor + ' ' + progress * 100 + '%,var(--lf-bright) 0)',
            }}
          >
            <b>
              {done}/{tasks.length}
            </b>
          </span>
        ) : (
          <MemoryGlyph kind="projects" size={49} />
        )}
      </Btn>
      <div className="lf-milestone lf-row">
        <Calendar size={14} />
        <span className="lf-ellipsis">
          {topicField(row, 3) ||
            topicField(row, 2) ||
            t('更新于 ', 'Updated ') + when(row.updated, en, false)}
        </span>
      </div>
      <div className="lf-row">
        <div className="lf-row lf-grow">
          {people.slice(0, 4).map((p) => (
            <Btn key={p.id} className="lf-initial" label={p.title} onClick={() => edit(p)}>
              {p.samplePortraitIndex == null ? Array.from(p.title)[0] : <SampleFace index={p.samplePortraitIndex} />}
            </Btn>
          ))}
          {people.length > 4 && <small>+{people.length - 4}</small>}
          {!people.length && <small className="lf-ellipsis">{topicField(row, 1)}</small>}
        </div>
        <Btn className="lf-link" onClick={() => edit(row)}>
          {t('详情', 'Details')} <ChevronRight size={13} />
        </Btn>
        <Discuss row={row} />
      </div>
      <Related rows={linked} edit={edit} title={t('关联记忆', 'Linked memories')} />
    </article>
  )
}
function ProjectGroup({
  rows,
  edit,
  related,
  closed,
  cutoff,
}: BoardProps & { closed: boolean; cutoff: number }) {
  const { t, en } = useLife()
  const [expanded, toggle] = useState(false)
  return (
    <>
      <div className={closed ? 'lf-stack' : 'lf-projects'}>
        <Pages
          items={expanded ? rows : rows.slice(0, 10)}
          render={(row: Topic) =>
            closed ? (
              <article key={row.id} className="lf-archived lf-row lf-wrap">
                <Btn className="lf-grow lf-left" onClick={() => edit(row)}>
                  <b className="lf-ellipsis">{row.title}</b>
                </Btn>
                <TopicMarks row={row} />
                <small>{when(lastActivity(row), en, false)}</small>
                <TopicState row={row} held={dormant(row, cutoff)} />
                <Discuss row={row} />
              </article>
            ) : (
              <ProjectCard row={row} linked={related(row)} edit={edit} key={row.id} />
            )
          }
        />
      </div>
      {rows.length > 10 && (
        <Btn className="lf-more" icon={expanded ? ChevronUp : ChevronDown} onClick={() => toggle(!expanded)}>
          {expanded
            ? t('收起项目', 'Show fewer projects')
            : t(
                '展开其余 ' + (rows.length - 10) + ' 个项目',
                'Show ' + (rows.length - 10) + ' more projects',
              )}
        </Btn>
      )}
    </>
  )
}
function ProjectShelf({
  rows,
  cutoff,
  focused,
  ...props
}: BoardProps & { focused: boolean; cutoff: number }) {
  const { t } = useLife()
  const active: Topic[] = [],
    closed: Topic[] = []
  for (const row of rows) (row.state >= 3 || dormant(row, cutoff) ? closed : active).push(row)
  const [reveal, show] = useState(false)
  const explicit = focused && !active.length
  return (
    <>
      {!!active.length && <ProjectGroup rows={active} {...props} closed={false} cutoff={cutoff} />}
      {!!closed.length && (
        <>
          {!explicit && (
            <Btn
              className="lf-archive"
              aria-expanded={reveal}
              icon={FolderKanban}
              onClick={() => show(!reveal)}
            >
              {t('已结束与搁置', 'Closed & inactive')} <small>{closed.length}</small>
              <span className="lf-grow" />
              {reveal ? <ChevronUp size={15} /> : <ChevronDown size={15} />}
            </Btn>
          )}
          {(reveal || explicit) && <ProjectGroup rows={closed} {...props} closed cutoff={cutoff} />}
        </>
      )}
    </>
  )
}

function TaskTile({ row, linked, edit }: TopicProps) {
  const { t, en } = useLife(),
    send = useSend()
  const closed = row.state >= 4,
    projects = linked.filter((r) => r.category === 'projects')
  const [busy, wait] = useState(false)
  const due = row.deadline ? when(row.deadline, en) : topicField(row, 3)
  const note = topicField(row, closed ? 5 : 4)
  return (
    <article className="lf-topic-card lf-task">
      <div className="lf-row lf-wrap">
        <div className="lf-grow">
          {!projects.length ? (
            <small>{t('独立任务', 'Standalone')}</small>
          ) : projects.length === 1 ? (
            <Btn className="lf-left lf-link lf-parent" icon={FolderKanban} onClick={() => edit(projects[0])}>
              <span className="lf-ellipsis">{projects[0].title}</span>
            </Btn>
          ) : (
            <Related rows={projects} edit={edit} title={t('关联项目', 'Projects')} />
          )}
        </div>
        <Rank row={row} />
      </div>
      <div className="lf-row lf-task-title">
        <Btn
          icon={row.state === 4 ? CheckCircle2 : row.state === 5 ? X : Circle}
          label={closed ? t('重新打开', 'Reopen') : t('标记完成', 'Mark complete')}
          className={row.state === 4 ? 'lf-mint' : ''}
          disabled={busy || row.preview}
          onClick={async () => {
            if (row.preview) return
            wait(true)
            try {
              await send('memory.save', { id: row.id, version: row.version, state: closed ? 1 : 4 })
            } finally {
              wait(false)
            }
          }}
        />
        <Btn className="lf-topic-body lf-left lf-grow" onClick={() => edit(row)}>
          <div className="lf-grow">
            <b className={'lf-excerpt' + (closed ? ' lf-strike' : '')}>{row.title}</b>
            {!closed && row.body && <p className="lf-excerpt">{row.body.slice(0, 220)}</p>}
          </div>
        </Btn>
      </div>
      {!closed && topicField(row, 1) && (
        <small>
          <Users size={13} />
          <span className="lf-excerpt">{topicField(row, 1)}</span>
        </small>
      )}
      {!closed && due && (
        <small>
          <Clock3 size={13} />
          <span className="lf-excerpt">{due}</span>
        </small>
      )}
      {note && (
        <small>
          <Info size={13} />
          <span className="lf-excerpt">{note}</span>
        </small>
      )}
      <div className="lf-row lf-wrap">
        <TopicState row={row} />
        <span className="lf-grow" />
        <TopicMarks row={row} />
        <Discuss row={row} />
      </div>
    </article>
  )
}
function TaskArea({
  rows,
  edit,
  related,
  focused,
  domain,
  title,
  create,
  state,
}: BoardProps & {
  focused: boolean
  domain: string
  title: string
  create: (domain: string, state: number) => void
  state: string
}) {
  const { t } = useLife()
  const lanes: Topic[][] = [[], [], []]
  for (const row of rows) lanes[Math.floor(row.state / 2)].push(row)
  const open = Math.max(lanes[0].length, lanes[1].length)
  const limit = open || (focused ? 10 : 0)
  const [expanded, show] = useState(false)
  const remaining = lanes[2].length - limit
  const identity = lanes[2].map((row) => row.id).join(',')
  useEffect(() => show(false), [identity])
  const headings = [t('待开始', 'Backlog'), t('推进中', 'In progress'), t('已结束', 'Closed')]
  return (
    <section className="lf-area lf-stack" data-area={domain}>
      <div className="lf-row">
        {domain === 'personal' ? <Leaf size={17} /> : <FolderKanban size={17} />}
        <h2>{title}</h2>
        <small>{rows.length}</small>
        <span className="lf-grow" />
        {!rows[0]?.preview && (
          <Btn
            icon={Plus}
            label={t('新增任务', 'New task') + ' · ' + title}
            onClick={() => create(domain, 1)}
          />
        )}
      </div>
      <div className="lf-lanes">
        {lanes.map((items, i) =>
          state && !items.length ? null : (
            <section className="lf-stack lf-lane" data-lane={i} key={i}>
              <header className="lf-row">
                <i />
                <b>{headings[i]}</b>
                <small>{items.length}</small>
                <span className="lf-grow" />
                {i !== 2 && !rows[0]?.preview && (
                  <Btn
                    icon={Plus}
                    label={t('添加任务', 'Add task') + ' · ' + headings[i]}
                    onClick={() => create(domain, state ? Number(state) : i + 1)}
                  />
                )}
              </header>
              {!items.length && <small>{t('暂无任务', 'No tasks')}</small>}
              <Pages
                items={i === 2 && !expanded ? items.slice(0, limit) : items}
                render={(row: Topic) => <TaskTile key={row.id} row={row} linked={related(row)} edit={edit} />}
              />
              {i === 2 && remaining > 0 && (
                <Btn
                  aria-expanded={expanded}
                  icon={expanded ? ChevronUp : ChevronDown}
                  onClick={() => show(!expanded)}
                >
                  {expanded
                    ? t('收起已结束', 'Collapse closed')
                    : t('展开其余 ' + remaining + ' 项', 'Show ' + remaining + ' more')}
                </Btn>
              )}
            </section>
          ),
        )}
      </div>
    </section>
  )
}
function KnowledgeNote({ row, edit, linked }: TopicProps) {
  const { t, en } = useLife()
  const evidence = topicField(row, 1),
    rationale = topicField(row, 3)
  return (
    <article className="lf-topic-card lf-knowledge">
      <div className="lf-row lf-wrap">
        <TopicState row={row} />
        <Rank row={row} />
        <TopicMarks row={row} />
        <span className="lf-grow" />
        <small>{when(row.updated, en, false)}</small>
      </div>
      <Btn className="lf-topic-body lf-left" onClick={() => edit(row)}>
        <div className="lf-grow">
          <strong className="lf-excerpt">{row.title}</strong>
          <p className="lf-excerpt">{row.body || topicField(row, 0)}</p>
          {(evidence || rationale) && (
            <div className="lf-quote">
              <small>{evidence ? t('证据与反例', 'Evidence') : t('取舍原因', 'Rationale')}</small>
              <div className="lf-excerpt">{evidence || rationale}</div>
            </div>
          )}
        </div>
      </Btn>
      <div className="lf-row lf-wrap lf-note-foot">
        <small>
          <BookOpen size={14} />
          {row.source === 'dream' ? 'Dreaming' : row.source === 'user' ? t('手动记录', 'Manual') : row.source}
        </small>
        <span className="lf-grow" />
        <Related rows={linked} edit={edit} title={t('关联记忆', 'Linked memories')} />
      </div>
    </article>
  )
}

// LifeDates on Mac groups by local civil day, with the update timestamp as
// a fallback. Pinned cards keep their chronological position in the journal.
function journalIndex(rows: Topic[]) {
  const entries = rows
    .map((row) => {
      const at = row.occurred ?? row.updated
      return { row, at, day: keyOf(at) }
    })
    .sort((a, b) => b.at - a.at || a.row.id.localeCompare(b.row.id))
  const counts = new Map<string, number>()
  const months = new Set<string>()
  for (const { day } of entries) {
    counts.set(day, (counts.get(day) || 0) + 1)
    months.add(day.slice(0, -3))
  }
  return { entries, counts, months: [...months].reverse() }
}

function JournalEntry({ row, edit, clock }: { row: Topic; edit: EditTopic; clock: string }) {
  const { t } = useLife()
  // Windows stores named fields. Older imported cards can use numeric keys.
  const field = (i: number) => topicField(row, i) || row.fields?.[i]?.trim()
  const place = field(2),
    setting = place || field(0),
    frequency = field(1)
  return (
    <article className="lf-topic-card lf-journal-entry">
      <div className="lf-row lf-wrap">
        <TopicState row={row} />
        <TopicMarks row={row} />
        <span className="lf-grow" />
        <small>
          {row.occurred == null && t('更新于 ', 'Updated ')}
          {clock}
        </small>
      </div>
      <Btn className="lf-topic-body lf-left" onClick={() => edit(row)}>
        <span className="lf-grow">
          <strong className="lf-excerpt">{row.title}</strong>
          {row.body && <span className="lf-excerpt lf-journal-body">{row.body}</span>}
          {setting && (
            <small>
              {place ? <MapPin size={14} /> : <Leaf size={14} />}
              <span className="lf-ellipsis">{setting}</span>
            </small>
          )}
          {frequency && (
            <small>
              <Repeat size={14} />
              <span className="lf-ellipsis">{frequency}</span>
            </small>
          )}
        </span>
      </Btn>
    </article>
  )
}

function LifeJournal({ rows, edit }: { rows: Topic[]; edit: EditTopic }) {
  const { en, t } = useLife()
  const [month, chooseMonth] = useState(''),
    [day, chooseDay] = useState('')
  const calendar = useRef<HTMLDivElement>(null)
  const focusDate = useRef('')
  const { entries, months, counts } = useMemo(() => journalIndex(rows), [rows])
  const focus = months.includes(month) ? month : ''
  const active = focus || months.at(-1)
  const selected = counts.has(day) ? day : ''
  const visible = useMemo(
    () =>
      !selected && !focus
        ? entries
        : entries.filter((e) => (selected ? e.day === selected : e.day.startsWith(focus + '-'))),
    [entries, selected, focus],
  )
  const formats = useMemo(() => {
    const locale = en ? 'en-US' : 'zh-CN'
    const dayFmt = new Intl.DateTimeFormat(locale, {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
      weekday: 'short',
    })
    return {
      month: new Intl.DateTimeFormat(locale, { year: 'numeric', month: 'long' }),
      day: {
        format: (v: Date | number) => dayFmt.format(v).replace(/([^\s])(星期|周)/, '$1 $2'),
      },
      time: new Intl.DateTimeFormat(locale, { hour: 'numeric', minute: '2-digit' }),
    }
  }, [en])
  useEffect(() => {
    if (day && !selected) chooseDay('')
    if (month && !focus) chooseMonth('')
  }, [day, month, selected, focus])
  useLayoutEffect(() => {
    if (focusDate.current) {
      calendar.current?.querySelector<HTMLButtonElement>('[data-date="' + focusDate.current + '"]')?.focus()
      focusDate.current = ''
    }
  }, [active])
  if (!active) return null
  const position = months.indexOf(active)
  // Noon avoids UTC parsing and changes in local offsets around midnight.
  const first = new Date(entries.find((e) => e.day.startsWith(active + '-'))!.at)
  first.setDate(1)
  first.setHours(12, 0, 0, 0)
  const last = new Date(+first)
  last.setMonth(first.getMonth() + 1, 0)
  const offset = (first.getDay() + (en ? 0 : 6)) % 7
  const weekdays = en ? ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'] : Array.from('一二三四五六日')
  const today = keyOf(Date.now())
  const countLabel = (n: number) => t(n + ' 条记录', n === 1 ? '1 entry' : n + ' entries')
  function moveMonth(step: number, byKeyboard = false) {
    const target = months[position + step]
    if (!target) return
    if (byKeyboard) focusDate.current = entries.find((e) => e.day.startsWith(target + '-'))!.day
    chooseMonth(target)
    chooseDay('')
  }
  function onKey(event: React.KeyboardEvent<HTMLDivElement>) {
    if (event.altKey || event.ctrlKey || event.metaKey) return
    const buttons = Array.from(
      calendar.current!.querySelectorAll<HTMLButtonElement>('button[data-date]:enabled'),
    )
    const i = buttons.indexOf(event.target as HTMLButtonElement)
    if (i < 0) return
    const key = event.key
    if (key === 'PageUp' || key === 'PageDown') {
      event.preventDefault()
      moveMonth(key === 'PageUp' ? -1 : 1, true)
      return
    }
    const date = Number(buttons[i].textContent)
    const next = {
      Home: buttons[0],
      End: buttons.at(-1),
      ArrowRight: buttons[i + 1],
      ArrowLeft: buttons[i - 1],
      ArrowDown: buttons.find((b) => Number(b.textContent) >= date + 7) || buttons.at(-1),
      ArrowUp: buttons.findLast((b) => Number(b.textContent) <= date - 7) || buttons[0],
    }
    if (Object.hasOwn(next, key)) {
      event.preventDefault()
      next[key as keyof typeof next]?.focus()
    }
  }
  return (
    <section className="lf-board lf-journal" data-board="life" aria-label={t('生活日记', 'Life journal')}>
      <div className="lf-card lf-month" data-month={active}>
        <header className="lf-row">
          <strong className="lf-grow" aria-live="polite">
            {formats.month.format(first)}
          </strong>
          <Btn
            icon={ChevronLeft}
            label={t('上一个有记录的月份', 'Previous month with entries')}
            disabled={!position}
            onClick={(e) => moveMonth(-1, e.detail === 0)}
          />
          <Btn
            icon={ChevronRight}
            label={t('下一个有记录的月份', 'Next month with entries')}
            disabled={position === months.length - 1}
            onClick={(e) => moveMonth(1, e.detail === 0)}
          />
        </header>
        <div className="lf-month-grid" ref={calendar} onKeyDown={onKey}>
          {weekdays.map((name) => (
            <small key={name} aria-hidden="true">
              {name}
            </small>
          ))}
          {Array.from({ length: offset }, (_, i) => (
            <span key={i} aria-hidden="true" />
          ))}
          {Array.from({ length: last.getDate() }, (_, i) => {
            const key = active + '-' + pad(i + 1),
              count = counts.get(key) || 0
            return (
              <Btn
                key={key}
                data-date={key}
                disabled={!count}
                aria-pressed={selected === key}
                aria-current={key === today ? 'date' : undefined}
                label={formats.day.format(new Date(+first).setDate(i + 1)) + ' · ' + countLabel(count)}
                onClick={() => chooseDay(selected === key ? '' : key)}
              >
                {i + 1}
              </Btn>
            )
          })}
        </div>
        <footer className="lf-row">
          <Btn
            icon={Calendar}
            className="lf-link"
            disabled={!focus && !selected}
            onClick={() => {
              chooseMonth('')
              chooseDay('')
            }}
          >
            {t('全部日期', 'All dates')}
          </Btn>
          <span className="lf-grow" />
          <small>{t(counts.size + ' 天', counts.size === 1 ? '1 day' : counts.size + ' days')}</small>
        </footer>
      </div>
      <div className="lf-stack lf-journal-days">
        <Pages
          key={focus + '/' + selected}
          items={visible}
          render={({ row, at, day }, i) => (
            <React.Fragment key={row.id}>
              {visible[i - 1]?.day !== day && (
                <h3 className="lf-row" data-entry-day={day}>
                  {formats.day.format(at)} <small>{countLabel(counts.get(day)!)}</small>
                </h3>
              )}
              <JournalEntry row={row} edit={edit} clock={formats.time.format(at)} />
            </React.Fragment>
          )}
        />
      </div>
    </section>
  )
}

const boardNames = (t: T): Record<string, string> => ({
  life: t('生活日记', 'Life journal'),
  projects: t('项目书架', 'Project shelf'),
  tasks: t('任务看板', 'Task board'),
  knowledge: t('知识分层', 'Knowledge shelf'),
})
type SortProps = { sort: string; order: (value: string) => void }
function MemorySort({ sort, order }: SortProps) {
  const { t } = useLife()
  return (
    <select
      aria-label={t('排序', 'Sort')}
      data-testid="life-memory-sort"
      value={sort}
      onChange={(e) => order(e.target.value)}
    >
      <option value="recent">{t('最近更新', 'Recently updated')}</option>
      <option value="priority">{t('重要度优先', 'By importance')}</option>
      <option value="title">{t('按名称', 'By title')}</option>
    </select>
  )
}

// One order for a category's board, compact list and grid. Task priority
// follows TaskOrder (rank, deadline, update, id) instead of moving pins first.
function byTopic(sort: string, tasks: boolean, en: boolean) {
  const collator = sort === 'title' ? new Intl.Collator(en ? 'en' : 'zh-CN', { numeric: true }) : null
  return (a: Topic, b: Topic) => {
    if ((!tasks || sort !== 'priority') && a.pinned !== b.pinned) return +b.pinned - +a.pinned
    if (collator) return collator.compare(a.title, b.title)
    if (sort === 'priority') {
      const delta = (b.importance ?? -1) - (a.importance ?? -1)
      if (delta) return delta
      if (tasks && (a.deadline ?? Infinity) !== (b.deadline ?? Infinity))
        return (a.deadline ?? Infinity) - (b.deadline ?? Infinity)
    }
    return b.updated - a.updated || (tasks && sort === 'priority' ? a.id.localeCompare(b.id) : 0)
  }
}
const TopicBoard = React.memo(function TopicBoard({
  category,
  rows,
  library,
  edit,
  searching,
  sort,
  order,
  clear,
}: SortProps & {
  clear: () => void
  category: string
  rows: Topic[]
  library: Topic[]
  edit: EditTopic
  searching: boolean
}) {
  const { t } = useLife()
  const [rank, chooseRank] = useState(''),
    [domain, chooseDomain] = useState(''),
    [project, chooseProject] = useState(''),
    [status, chooseStatus] = useState('')
  const tasks = category === 'tasks',
    knowledge = category === 'knowledge',
    projects = category === 'projects'
  const type = typeInfo(t).find((v) => v.id === category)!
  const names = type.states.split('|')
  const domains = [
    ['work', t('工作', 'Work')],
    ['personal', t('个人', 'Personal')],
  ]
  const related = useMemo(() => topicIndex(library), [library])
  const parents = useMemo(
    () => (tasks ? library.filter((r) => r.category === 'projects') : []),
    [library, tasks],
  )
  const parent = parents.find((r) => r.id === project)
  const standalone = project === 'standalone'
  useEffect(() => {
    if (project && !standalone && !parent) chooseProject('')
  }, [project, parent, standalone])
  const now = new Date()
  const cutoff = now.setDate(now.getDate() - 45)
  const refined = useMemo(() => {
    return rows.filter((row) => {
      if (rank && row.importance !== Number(rank)) return false
      if (domain && row.memoryDomain !== domain) return false
      if (parent || standalone) {
        const links = related(row)
        if (standalone) return !links.some((r) => r.category === 'projects')
        return links.some((r) => r.id === parent!.id)
      }
      return true
    })
  }, [rows, rank, domain, parent, standalone, related])
  const visible = refined.filter((r) => !status || (dormant(r, cutoff) ? 4 : r.state) === Number(status))
  const create = (area: string, state: number) =>
    addTask(edit, parent, {
      memoryDomain: area,
      state,
      ...(rank ? { importance: Number(rank) } : {}),
    })
  const focused = searching || !!status
  const key = [status, rank, domain, project].join(':')
  const chips = ['', '5', '4', '3', '2', '1']
  return (
    <div className="lf-board lf-stack" data-board={category}>
      <div className="lf-row lf-wrap lf-refine">
        {!projects && (
          <div className="lf-row lf-ranks" role="group" aria-label={t('重要度', 'Importance')}>
            <small>{t('重要度', 'Importance')}</small>
            {chips.map((value) => (
              <Btn
                key={value}
                data-rank={value}
                aria-pressed={rank === value}
                onClick={() => chooseRank(rank === value ? '' : value)}
              >
                {value || t('全部', 'All')}
              </Btn>
            ))}
          </div>
        )}
        {!knowledge && (
          <select
            aria-label={t('按状态筛选', 'Filter by status')}
            value={status}
            onChange={(e) => chooseStatus(e.target.value)}
          >
            <option value="">{t('全部状态', 'All statuses')}</option>
            {names.map((name, i) => (
              <option key={i} value={i}>
                {projects && i === 4 ? t('已归档与搁置', 'Archived & on hold') : name}
              </option>
            ))}
          </select>
        )}
        {tasks && (
          <>
            <select
              aria-label={t('任务领域', 'Task domain')}
              value={domain}
              onChange={(e) => chooseDomain(e.target.value)}
            >
              <option value="">{t('全部领域', 'All domains')}</option>
              {domains.map(([id, title]) => (
                <option key={id} value={id}>
                  {title}
                </option>
              ))}
            </select>
            <select
              className="lf-by-project"
              aria-label={t('项目归属', 'Project')}
              value={project}
              onChange={(e) => chooseProject(e.target.value)}
            >
              <option value="">{t('全部项目与独立任务', 'All projects and standalone tasks')}</option>
              <option value="standalone">{t('独立任务', 'Standalone')}</option>
              {parents.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.title}
                </option>
              ))}
            </select>
          </>
        )}
        {!!rows.length && (rank || domain || project || status) && (
          <Btn
            className="lf-link"
            icon={X}
            label={t('清除筛选', 'Clear filters')}
            onClick={() => {
              chooseRank('')
              chooseProject('')
              chooseStatus('')
              chooseDomain('')
              if (!visible.length) clear()
            }}
          />
        )}
        <span className="lf-grow" />
        <small>
          {visible.length} / {rows.length}
        </small>
        <MemorySort sort={sort} order={order} />
      </div>
      {projects && <ProjectShelf key={key} {...{ rows: visible, edit, related, cutoff, focused }} />}
      {tasks &&
        domains.map(([id, title]) => {
          const group = visible.filter((r) => r.memoryDomain === id)
          return group.length ? (
            <TaskArea
              key={key + id}
              domain={id}
              rows={group}
              state={status}
              {...{ edit, related, title, create, focused }}
            />
          ) : null
        })}
      {knowledge && (
        <div className="lf-reading">
          <aside className="lf-subjects">
            <h3>{t('知识类型', 'Type')}</h3>
            {[t('全部', 'All'), ...names].map((name, i) => {
              const value = i ? String(i - 1) : ''
              const count = i ? refined.filter((r) => r.state === i - 1).length : refined.length
              return (
                <Btn
                  key={value}
                  aria-pressed={status === value}
                  data-subject={value}
                  onClick={() => chooseStatus(value)}
                >
                  <span>{name}</span>
                  <small>{count}</small>
                </Btn>
              )
            })}
          </aside>
          <section className="lf-stack">
            <Pages
              key={key}
              items={visible}
              render={(row: Topic) => (
                <KnowledgeNote key={row.id} row={row} edit={edit} linked={related(row)} />
              )}
            />
          </section>
        </div>
      )}
      {!visible.length && !!rows.length && (
        <Empty>{t('当前筛选下没有记忆', 'No memories match these filters')}</Empty>
      )}
    </div>
  )
})
function RenamePerson({ row, done, close }: any) {
  const { t } = useLife(),
    send = useSend()
  const [name, rename] = useState(row.title),
    [group, select] = useState(row.peopleGroup || 'friends')
  return (
    <Modal
      title={t('重命名与分组', 'Rename and group')}
      close={close}
      save={t('保存', 'Save')}
      disabled={!name.trim() || (name.trim() === row.title && group === row.peopleGroup)}
      submit={() =>
        send(
          'memory.people.save',
          { id: row.id, version: row.version, category: 'people', title: name.trim(), peopleGroup: group },
          done,
        )
      }
    >
      <input
        data-initial-focus=""
        aria-label={t('显示名称', 'Display name')}
        value={name}
        maxLength={120}
        onChange={(e) => rename(e.target.value)}
      />
      <select aria-label={t('分组', 'Group')} value={group} onChange={(e) => select(e.target.value)}>
        <option value="friends">{t('朋友', 'Friends')}</option>
        <option value="family">{t('亲人', 'Family')}</option>
      </select>
      <small>
        {t(
          '只修改 Jarvis 中的称呼。原名仍可搜索，私聊绑定和关联记忆保持不变。',
          'Only the Jarvis name changes. Search still matches the old name. Direct chat links and related memories are preserved.',
        )}
      </small>
    </Modal>
  )
}
function MemoryCaption({ row }: { row: Topic }) {
  const { en } = useLife()
  const caption = {
    projects: [ChevronRight, topicField(row, 3) || topicField(row, 2)],
    tasks: [Calendar, row.deadline ? when(row.deadline, en) : topicField(row, 3)],
    knowledge: [BookOpen, row.source && row.source !== 'manual' ? row.source : topicField(row, 0)],
    life: [MapPin, topicField(row, 2)],
  }[row.category]
  if (!caption?.[1]) return null
  const [Icon, text] = caption as [typeof BookOpen, string]
  return <small className="lf-ellipsis mp-caption"><Icon size={12} /> {text}</small>
}

function sampleCards(t: T): Topic[] {
  // Localized, fictional MemoryPreview records share the Mac relationships and
  // relative dates. Their IDs are never handed to the store or the assistant.
  const samples: Topic[] = []
  const now = Date.now()
  const id = (i: number) => 'sample-' + i
  const row = (category: string, title: string, body: string, state: number, links: number[], role = '') => {
    const i = samples.length
    const date = now - (3 + i * 9) * 3600000
    samples.push({
      id: id(i),
      version: 0,
      category,
      title,
      body,
      state,
      links: links.map(id),
      preview: true,
      source: t('演示资料', 'Sample'),
      updated: date,
      occurred: date,
      isPrivate: category === 'life',
      pinned: [0, 8, 9, 10].includes(i),
      frozen: false,
      dreamManaged: false,
      evidence: [],
      memoryDomain: category === 'life' ? 'personal' : 'work',
      importance: [9, 10].includes(i) ? 5 : i === 13 ? 3 : i === 14 ? 1 : undefined,
      fields: role ? { 'Relationship & role': role } : {},
      ...(category === 'people'
        ? {
            peopleGroup: i < 5 ? 'friends' : 'family',
            samplePortraitIndex: i,
            sampleInteractions: [264, 24, 1, 106, 6, 151, 4, 36][i],
          }
        : {}),
    })
  }
  row(
    'people',
    t('林一', 'Yi Lin'),
    t(
      '一起筹备春季展览，负责场地和观众动线。下次见面一起确认入口设计。',
      'Planning the spring exhibition together. Yi is reviewing the venue layout and the entrance design.',
    ),
    4,
    [1, 6],
    t('策展人', 'Curator'),
  )
  row(
    'people',
    t('陈亦南', 'Yinan Chen'),
    t(
      '专注城市更新，常在周末一起散步取景。',
      'Studies urban renewal. We often explore the city on weekend walks.',
    ),
    1,
    [2],
    t('摄影师', 'Photographer'),
  )
  row(
    'people',
    t('夏宁', 'Ning Xia'),
    t(
      '在收集沿江街区的旧照片，计划做一本小册子。',
      'Collecting old photos of the waterfront district for a small book.',
    ),
    3,
    [3],
    t('研究员', 'Researcher'),
  )
  row(
    'people',
    t('周遥', 'Yao Zhou'),
    t('负责互动原型的技术评估和设备清单。', 'Reviews prototype feasibility and prepares the equipment list.'),
    2,
    [4],
    t('工程师', 'Engineer'),
  )
  row(
    'people',
    t('许澄', 'Cheng Xu'),
    t(
      '交流过投影装置的方案，下周一起检查现场光线。',
      'We discussed a projection installation and will check the lighting next week.',
    ),
    4,
    [5],
    t('艺术家', 'Artist'),
  )
  row(
    'people',
    t('森予', 'Sen Yu'),
    t(
      '周末常一起爬山，约好下次带录音笔去听山里的鸟鸣。',
      'We hike together on weekends and plan to record birdsong on our next trip.',
    ),
    1,
    [],
    t('哥哥', 'Brother'),
  )
  row(
    'people',
    t('陆晨', 'Chen Lu'),
    t(
      '在出版社工作，常帮我看展览导览的文稿。',
      'Works in publishing and often helps me proofread exhibition guides.',
    ),
    1,
    [7],
    t('表姐 · 编辑', 'Cousin · Editor'),
  )
  row(
    'people',
    t('叶子', 'Zi Ye'),
    t(
      '每月交换书单，最近在读设计史。',
      'We exchange reading lists each month and have been reading design history.',
    ),
    1,
    [0],
    t('妹妹', 'Sister'),
  )
  row(
    'projects',
    t('城市切片', 'City Fragments'),
    t(
      '春季影像展，已选定六组作品。下一步确认展场动线。',
      'A spring photography show. Six sets selected. Next up is a walkthrough of the venue.',
    ),
    1,
    [0, 1, 3, 4, 6],
  )
  row(
    'tasks',
    t('确认展览动线', 'Review the visitor route'),
    t('和林一逐一核对入口、出口和无障碍路线。', 'Check entrances, exits and step-free routes with Yi.'),
    1,
    [0, 8],
  )
  row(
    'knowledge',
    t('柔光下的印刷测试', 'Prints under soft light'),
    t(
      '比较了哑光与亮面纸在窗边的反光表现，展览优先选用哑光纸。',
      'Window tests showed less glare on matte paper, our first choice for the exhibition.',
    ),
    5,
    [4, 8],
  )
  row(
    'life',
    t('周末城市漫步', 'Weekend city walks'),
    t(
      '沿江步道到旧仓库，带相机和便携录音笔。',
      'Follow the river path to the old warehouse. Pack a camera and a field recorder.',
    ),
    1,
    [1, 5],
  )
  row(
    'projects',
    t('河畔小志', 'Riverside zine'),
    t(
      '用街区口述史和老照片做第一期。',
      'The first issue pairs neighborhood oral histories with old photographs.',
    ),
    0,
    [2, 6],
  )
  row(
    'tasks',
    t('校对双语导览', 'Proofread the guide'),
    t('等编辑确认第二组图注。', 'Waiting for the editor to confirm the second set of captions.'),
    3,
    [6, 8],
  )
  row(
    'knowledge',
    t('城市声音采集', 'Recording city sounds'),
    t(
      '街边收音时记录风向与时间，便于之后对照。',
      'Record the wind direction and time for each take to help compare locations.',
    ),
    2,
    [5],
  )
  return samples
}

function emptyMemory(t: T, category: string) {
  switch (category) {
    case 'people':
      return [
        t('记下一个人', 'Remember someone'),
        t(
          '记录你们的关系、共同经历和值得跟进的约定。',
          'Capture your relationship, shared moments and promises to follow up on.',
        ),
        t('添加人物', 'Add person'),
      ]
    case 'projects':
      return [
        t('创建第一个项目', 'Start your first project'),
        t(
          '从目标开始，记录分工、里程碑和下一步。',
          'Keep track of goals, ownership, milestones and next steps.',
        ),
        t('添加项目', 'Add project'),
      ]
    case 'tasks':
      return [
        t('记下待办与承诺', 'Keep track of commitments'),
        t('记录要做什么、由谁负责、何时交付。', 'Capture what needs doing, who owns it and when it’s due.'),
        t('添加任务', 'Add task'),
      ]
    case 'knowledge':
      return [
        t('留下第一条笔记', 'Capture an idea'),
        t('保存一个发现，也记下得出结论的依据。', 'Keep a discovery and the evidence behind it together.'),
        t('添加笔记', 'Add note'),
      ]
    case 'life':
      return [
        t('记录生活里的片刻', 'Keep a moment from your day'),
        t(
          '写下习惯、计划或重要日期，生活记忆默认私密。',
          'Save habits, plans or important dates. Life entries are private by default.',
        ),
        t('添加记录', 'Add entry'),
      ]
    default:
      return [
        t('从第一条记忆开始', 'Create your first memory'),
        t(
          '记下一个人、一项决定，或今天不想忘记的事。',
          'Keep a person, a decision or a moment you want to remember.',
        ),
        t('添加记忆', 'Add memory'),
      ]
  }
}

import MemoryReading from './MemoryReading'

function MemoryDetail({ id, items, pool, preview, edit, close, profile, activity, onDelete }: any) {
  const { t, en } = useLife(),
    send = useSend()
  const dialog = usePresentDialog()
  const [path, trail] = useState<string[]>([])
  const [deletion, confirm] = useState<Topic>()
  const [evidence, showEvidence] = useState(false)
  const [busy, wait] = useState(false)
  const content = useRef<HTMLElement>(null)
  const current = path.at(-1) || id
  const row: Topic | undefined = items.find((r: Topic) => r.id === current && !!r.preview === preview)
  const linkedTodos = useData(!preview && row?.category === 'tasks' ? 'todo.list' : null, all)
  const pairedTodo =
    row?.category === 'tasks'
      ? linkedTodos?.items?.find((tRow: any) => tRow.memoryId === row.id)
      : undefined
  const lookup = useMemo(() => topicIndex(pool), [pool])
  const links = row ? lookup(row) : []
  const type = typeInfo(t).find((k) => k.id === row?.category)
  const family = row?.peopleGroup === 'family'
  const interactions = row?.sampleInteractions ?? activity?.[current]
  const portrait = row && !preview ? profile(row) : undefined
  const project = row?.category === 'projects',
    task = row?.category === 'tasks'
  const special = links.filter(
    (r) => (project && r.category === 'tasks') || (task && r.category === 'projects'),
  )
  const related = links.filter(
    (r) => !((project && r.category === 'tasks') || (task && r.category === 'projects')),
  )
  const jump = (r: Topic) => trail((p) => [...p.slice(-39), r.id])
  const back = () => trail((p) => p.slice(0, -1))
  useLayoutEffect(() => {
    if (!content.current) return
    content.current.scrollTo(0, 0)
    content.current.focus({ preventScroll: true })
    showEvidence(false)
  }, [current])
  const linked = (rows: Topic[]) => (
    <div className="mp-relations">
      <Pages
        key={current}
        items={rows}
        limit={18}
        render={(r: Topic) => (
          <Btn key={r.id} className="lf-left mp-related" onClick={() => jump(r)}>
            <MemoryAvatar row={r} size={30} profile={profile(r)} />
            <span className="lf-grow lf-ellipsis">{r.title}</span>
            <TopicMarks row={r} />
            {['tasks', 'projects'].includes(r.category) && (
              <span
                className="mp-status"
                style={
                  { '--color': typeInfo(t).find((k) => k.id === r.category)?.color } as React.CSSProperties
                }
              >
                {
                  typeInfo(t)
                    .find((k) => k.id === r.category)
                    ?.states.split('|')[r.state]
                }
              </span>
            )}
            <ChevronRight size={14} />
          </Btn>
        )}
      />
    </div>
  )
  const addLinked = (category: string) => {
    if (!row || preview || !['projects', 'tasks', 'knowledge', 'life'].includes(category)) return
    edit({
      category,
      links: [row.id],
      isPrivate: row.isPrivate || category === 'life',
      memoryDomain: category === 'life' ? 'personal' : row.memoryDomain,
      ...(category === 'tasks' ? { state: 1 } : {}),
      ...(category === 'life' ? { occurred: Date.now() } : {}),
    })
  }
  const source =
    row?.source === 'dream'
      ? 'Dreaming'
      : row?.source && row.source !== 'manual'
        ? row.source
        : t('手动记录', 'Manual')
  const fields =
    row && type
      ? Object.entries(row.fields || {}).flatMap(([key, value]) => {
          if (!value?.trim()) return []
          const keys = topicKeys.get(row.category) || []
          const index = /^\d+$/.test(key) ? Number(key) : keys.indexOf(key)
          if (/^\d+$/.test(key) && row.fields[keys[index]]?.trim() === value.trim()) return []
          return [{ key, label: type.fields.split('|')[index] || key, value }]
        })
      : []
  return createPortal(
    <dialog
      ref={dialog}
      className="lf lf-modal mp-detail"
      aria-label={preview ? t('示例记忆', 'Sample memory') : t('记忆详情', 'Memory details')}
      style={{ '--color': type?.color } as React.CSSProperties}
      onCancel={(e) => {
        e.stopPropagation()
        e.preventDefault()
        close()
      }}
    >
      <header className="lf-row">
        {!!path.length && (
          <Btn icon={ChevronLeft} label={t('返回上条记忆', 'Back to previous memory')} onClick={back} />
        )}
        <span>{type?.name}</span>
        {preview && <span className="mp-sample-tag">{t('示例', 'Sample')}</span>}
        <span className="lf-grow" />
        {!preview && row && (
          <>
            <Btn
              icon={Pin}
              aria-pressed={row.pinned}
              label={row.pinned ? t('取消置顶', 'Unpin') : t('置顶', 'Pin')}
              disabled={busy}
              onClick={async () => {
                wait(true)
                try {
                  await send('memory.save', { id: row.id, version: row.version, pinned: !row.pinned })
                } finally {
                  wait(false)
                }
              }}
            />
            <Btn
              className="mp-edit"
              data-testid="memory-detail-edit"
              disabled={busy}
              onClick={() => edit(row)}
            >
              {t('编辑', 'Edit')}
            </Btn>
          </>
        )}
        <Btn icon={X} label={t('关闭', 'Close')} onClick={close} />
      </header>
      <section className="mp-details" tabIndex={-1} data-initial-focus="" ref={content}>
        {!row || !type ? (
          <Empty>{t('这条记忆已不在当前记忆库中', 'This memory is no longer available')}</Empty>
        ) : (
          <article key={row.id}>
            <div className="lf-row mp-heading">
              <MemoryAvatar row={row} profile={portrait} size={54} />
              <div className="lf-grow">
                <h2>{row.title}</h2>
                <div className="lf-row lf-wrap">
                  {row.category === 'people' ? (
                    <span className="mp-status">{type.states.split('|')[row.state]}</span>
                  ) : (
                    <TopicState row={row} />
                  )}
                  {(task || row.category === 'knowledge') && <Rank row={row} />}
                  {task && (
                    <small>
                      {row.memoryDomain === 'personal' ? t('个人', 'Personal') : t('工作', 'Work')}
                    </small>
                  )}
                  {row.isPrivate && (
                    <small>
                      <LockKeyhole size={12} /> {t('私密', 'Private')}
                    </small>
                  )}
                  {row.frozen && (
                    <small>
                      <Snowflake size={12} /> {t('冷冻', 'Frozen')}
                    </small>
                  )}
                </div>
              </div>
            </div>
            {row.category === 'people' && (
              <div className="lf-row lf-wrap mp-circle">
                <Users size={14} />
                <span>{family ? t('亲人', 'Family') : t('朋友', 'Friends')}</span>
                {portrait?.heat != null && (
                  <small>
                    {t('手动联系频率', 'Manual frequency')} · {portrait.heat}
                  </small>
                )}
                {interactions != null && (
                  <small>
                    {t('近 30 天互动', 'Activity in 30 days')} · {interactions}
                  </small>
                )}
              </div>
            )}
            {(project || !!special.length) && (
              <section className="mp-group">
                <div className="lf-row">
                  <strong>{project ? t('关联任务', 'Tasks') : t('所属项目', 'Projects')}</strong>
                  {project && (
                    <small>
                      {special.filter((r) => r.state === 4).length} /{' '}
                      {special.filter((r) => r.state !== 5).length}
                    </small>
                  )}
                  <span className="lf-grow" />
                  {project && !preview && (
                    <Btn className="lf-link" icon={Plus} onClick={() => addLinked('tasks')}>
                      {t('添加任务', 'Add task')}
                    </Btn>
                  )}
                </div>
                {linked(special)}
              </section>
            )}
            {!!row.deadline && (
              <small className="lf-row">
                <Calendar size={15} />
                {t('截止', 'Due')} · {when(row.deadline, en)}
              </small>
            )}
            {row.body && <MemoryReading text={row.body} />}
            {fields.map(({ key, label, value }) => (
              <div key={key} className="mp-field">
                <small>{label}</small>
                <MemoryReading text={value} />
              </div>
            ))}
            <div className="mp-info">
              <div>
                <span>{t('来源', 'Source')}</span>
                {!preview && !!row.evidence?.length ? (
                  <Btn icon={FileText} className="lf-link" onClick={() => showEvidence(true)}>
                    {t('查看来源', 'View sources')} · {row.evidence.length}
                  </Btn>
                ) : (
                  <span>{source}</span>
                )}
              </div>
              {!!row.occurred && (
                <div>
                  <span>{t('发生时间', 'Occurred')}</span>
                  <time>{when(row.occurred, en)}</time>
                </div>
              )}
              <div>
                <span>{t('更新时间', 'Updated')}</span>
                <time>{when(row.updated, en)}</time>
              </div>
            </div>
            {!!related.length && (
              <section className="mp-group">
                <strong>{t('关联记忆', 'Linked memories')}</strong>
                {linked(related)}
              </section>
            )}
          </article>
        )}
      </section>
      {preview ? (
        <small className="mp-demo-foot">
          {t('仅供预览，不会保存到记忆库。', 'This example is read-only and stays out of your library.')}
        </small>
      ) : (
        row && (
          <footer className="lf-row">
            <Btn icon={Trash2} className="lf-danger" onClick={() => confirm(row)}>
              {t('删除', 'Delete')}
            </Btn>
            <span className="lf-grow" />
            {row.category !== 'people' && (
              <label className="mp-link-create">
                <Link size={14} />
                {t('新建关联', 'Create linked')}
                <select
                  aria-label={t('新建关联', 'Create linked')}
                  value=""
                  onChange={(e) => addLinked(e.target.value)}
                >
                  <option value="" disabled>
                    {t('新建关联', 'Create linked')}
                  </option>
                  {typeInfo(t)
                    .filter((k) => k.id !== 'people')
                    .map((k) => (
                      <option key={k.id} value={k.id}>
                        {k.name}
                      </option>
                    ))}
                </select>
              </label>
            )}
            {!row.isPrivate && !row.frozen && <Discuss row={row} onDismiss={close} />}
          </footer>
        )
      )}
      {deletion && !preview && (
        <Confirm
          name={
            pairedTodo
              ? t(
                  '「' + deletion.title + '」及其同步的待办将一并删除，所属项目会保留。',
                  '“' + deletion.title + '” and its linked to-do will be deleted. Its project will remain.',
                )
              : t(
                  '删除「' + deletion.title + '」？关联关系会一并移除，其他记忆与原始资料将保留。',
                  'Delete “' +
                    deletion.title +
                    '”? Links will be removed. Other memories and source files will stay intact.',
                )
          }
          close={() => confirm(undefined)}
          onConfirm={() =>
            send('memory.delete', { id: deletion.id, version: deletion.version }, () => {
              onDelete?.(deletion)
              close()
            })
          }
        />
      )}
      {evidence && !preview && !!row?.evidence?.length && (
        <Evidence ids={row.evidence} close={() => showEvidence(false)} />
      )}
    </dialog>,
    document.body,
  )
}

const HIDE_PEOPLE_SAMPLE_KEY = 'jarvis.memory.hidePeopleSample.v1'
function readHidePeopleSample() {
  try {
    return typeof window !== 'undefined' && window.localStorage?.getItem(HIDE_PEOPLE_SAMPLE_KEY) === '1'
  } catch {
    return false
  }
}
function writeHidePeopleSample(value: boolean) {
  try {
    if (typeof window === 'undefined' || !window.localStorage) return
    if (value) window.localStorage.setItem(HIDE_PEOPLE_SAMPLE_KEY, '1')
    else window.localStorage.removeItem(HIDE_PEOPLE_SAMPLE_KEY)
  } catch {}
}

function Memories({ initial, importing, setImporting }: any) {
  const [showChat, setChat] = useState(false)
  const [preview, previewLibrary] = useState(false)
  const life = useLife()
  const { t, en, version, refresh } = life,
    types = typeInfo(t)
  const [query, search] = useState(''),
    [cat, select] = useState(''),
    [filter, set] = useState('active'),
    [privateOnly, restrict] = useState(false),
    [date, setDate] = useState(''),
    [rankedSort, rankBy] = useState('priority'),
    [standardSort, sortBy] = useState('recent'),
    [reset, resetBoard] = useState(0),
    [layout, change] = useState('list'),
    [group, setGroup] = useState<PeopleGroup>('friends'),
    [focusPerson, focus] = useState(''),
    [renaming, rename] = useState<any>(),
    [removing, remove] = useState<any>(),
    [item, edit] = useState<any>(),
    [detailID, see] = useState('')
  const open = useCallback(
    (record: Partial<Topic>) => {
      if (record.id) see(record.id)
      else if (!preview) edit(record)
    },
    [preview],
  )
  const libraryState = useRef<(() => void) | null>(null)
  const sample = () => {
    libraryState.current = () => {
      select(cat)
      change(layout)
      setGroup(group)
      search(query)
      set(filter)
      restrict(privateOnly)
      setDate(date)
      rankBy(rankedSort)
      sortBy(standardSort)
    }
    focus('')
    setGroup('friends')
    clear()
    previewLibrary(true)
    change(cat === 'people' ? 'map' : cat ? 'board' : 'list')
  }
  const exitSample = () => {
    previewLibrary(false)
    clear()
    libraryState.current?.()
    libraryState.current = null
  }
  const send = useSend()
  const [hidePeopleSample, setHidePeopleSampleState] = useState(readHidePeopleSample)
  const setHidePeopleSample = useCallback((value: boolean) => {
    setHidePeopleSampleState(value)
    writeHidePeopleSample(value)
  }, [])
  const allCards = useData('memory.list', all)
  const hasRealPeople = useMemo(
    () => (allCards?.items || []).some((r: any) => r.category === 'people'),
    [allCards],
  )
  const viewingRealDetail = useMemo(
    () => !!detailID && (allCards?.items || []).some((r: any) => r.id === detailID),
    [detailID, allCards],
  )
  const isPeopleDefaultSample =
    !preview &&
    !viewingRealDetail &&
    cat === 'people' &&
    !!allCards &&
    !hasRealPeople &&
    !hidePeopleSample &&
    !query &&
    !privateOnly &&
    filter === 'active'
  const showSample = preview || isPeopleDefaultSample
  const samples = useMemo(() => (showSample ? sampleCards(t) : []), [showSample, en])
  const items = showSample ? samples : allCards?.items || []
  const filtered = useDeferredValue(query.toLowerCase().trim())
  const ranked = cat === 'tasks' || cat === 'knowledge'
  const sort = ranked ? rankedSort : standardSort
  const order = ranked ? rankBy : sortBy
  const searchHint =
    {
      people: t('搜索人物', 'Search people'),
      projects: t('搜索项目', 'Search projects'),
      tasks: t('搜索任务', 'Search tasks'),
      knowledge: t('搜索知识', 'Search knowledge'),
      life: t('搜索生活记录', 'Search life entries'),
    }[cat] || t('搜索记忆', 'Search memories')
  const clear = useCallback(() => {
    search('')
    set('active')
    restrict(false)
    setDate('')
    resetBoard((i) => i + 1)
  }, [])
  useEffect(() => {
    if (typeof initial === 'string' && initial && allCards) {
      if (preview) exitSample()
      const target = (allCards.items || []).find((r: any) => r.id === initial)
      if (target) {
        if ((cat && cat !== target.category) || isPeopleDefaultSample) {
          select('')
          window.dispatchEvent(new CustomEvent('memory-topic', { detail: '' }))
        }
        if (target.frozen && filter !== 'frozen' && filter !== 'all') set('all')
        else if (filter !== 'all' && filter !== 'active') set('active')
      } else if (isPeopleDefaultSample) {
        select('')
        window.dispatchEvent(new CustomEvent('memory-topic', { detail: '' }))
      }
      edit(null)
      see(initial)
    }
  }, [initial, !!allCards])
  const pool = useMemo(
    () =>
      items.filter(
        (r: any) =>
          (!privateOnly || r.isPrivate) &&
          (filter === 'all' ||
            (filter === 'frozen'
              ? r.frozen
              : !r.frozen &&
                (filter === 'active' ||
                  (filter === 'private' && r.isPrivate) ||
                  (filter === 'work' && !r.isPrivate && r.memoryDomain === 'work') ||
                  (filter === 'pinned' && r.pinned)))),
      ),
    [items, filter, privateOnly],
  )
  const counts = useMemo(() => {
    const values: Record<string, number> = {}
    for (const row of pool) values[row.category] = (values[row.category] || 0) + 1
    return values
  }, [pool])
  const matching = useMemo(
    () =>
      pool.filter(
        (r: any) =>
          (!cat || cat === r.category) &&
          (!filtered ||
            [r.title, r.body, ...Object.values(r.fields), ...(r.formerNames || [])]
              .join(' ')
              .toLowerCase()
              .includes(filtered)),
      ),
    [pool, cat, filtered],
  )
  const groups = useMemo(() => {
    const result = { friends: [], family: [] } as Record<PeopleGroup, any[]>
    if (cat === 'people')
      for (const row of matching) result[row.peopleGroup === 'family' ? 'family' : 'friends'].push(row)
    return result
  }, [cat, matching])
  const matches = cat === 'people' ? groups[group] : matching
  const liveActivity = usePeopleActivity(
    !showSample && ((cat === 'people' && layout !== 'history') || !!detailID),
    version,
    undefined,
    life,
  )
  const peopleFrequency = useData(
    !showSample && ((cat === 'people' && layout !== 'history') || !!detailID)
      ? 'people.frequency'
      : null,
  )
  const sampleActivity = useMemo(
    () =>
      Object.fromEntries(
        samples.filter((r) => r.category === 'people').map((r) => [r.id, r.sampleInteractions]),
      ),
    [samples],
  )
  const mergedLiveActivity = useMemo(() => {
    const out: Record<string, number> = { ...(liveActivity || {}) }
    const byPerson = peopleFrequency?.byPerson || {}
    for (const [pid, info] of Object.entries<any>(byPerson)) {
      if (info?.total > 0) out[pid] = Math.max(out[pid] || 0, info.total)
    }
    return Object.keys(out).length ? out : liveActivity
  }, [liveActivity, peopleFrequency])
  const activity = showSample ? sampleActivity : mergedLiveActivity
  const profiles = useData(
    !showSample && (cat === 'people' || item?.category === 'people' || !!counts.people || !!detailID)
      ? 'people.profiles'
      : null,
  )
  const chronological = layout === 'history' || (cat === 'life' && layout === 'board')
  const rows = useMemo(
    () => (chronological ? matches : matches.slice().sort(byTopic(sort, cat === 'tasks', en))),
    [matches, chronological, sort, cat, en],
  )
  const people = useMemo(() => {
    if (cat !== 'people' || layout !== 'map' || (!activity && !profiles)) return rows
    const scores = new Map<string, number>()
    for (const r of rows) {
      const profile = profiles?.[r.id]
      const score = distanceScore(profile?.version === r.version ? profile.heat : null, activity?.[r.id])
      if (score >= 0) scores.set(r.id, score)
    }
    return scores.size
      ? rows.slice().sort((a: any, b: any) => (scores.get(b.id) ?? -1) - (scores.get(a.id) ?? -1))
      : rows
  }, [cat, layout, rows, activity, profiles])
  const info = (r: any) =>
    r && !r.frozen && profiles?.[r.id]?.version === r.version ? profiles?.[r.id] : undefined
  const tileFaces = useMemo(() => {
    const selected = []
    for (const r of pool) {
      if (r.category !== 'people' || r.frozen || (!r.preview && r.isPrivate)) continue
      const details = profiles?.[r.id]
      if (r.preview || (details?.hasPhoto && details.version === r.version)) selected.push(r)
      if (selected.length === 2) break
    }
    return selected
  }, [pool, profiles])
  const focused =
    focusPerson &&
    cat === 'people' &&
    layout !== 'history' &&
    rows.find((r: any) => r.id === focusPerson && !r.frozen)
  useEffect(() => {
    if (!focused && focusPerson) focus('')
  }, [focused, focusPerson])
  useEffect(() => focus(''), [filtered, cat])
  const inspect = (row: any) => {
    if (!row) return
    if (row.frozen) {
      open(row)
      return
    }
    focus((current) => (current === row.id ? '' : row.id))
  }
  const openPerson = (row: any) => inspect(row)
  const sidebar = focused && (
    <PeopleProfile
      key={focused.id}
      item={focused}
      rows={pool}
      profile={info(focused)}
      t={t}
      en={en}
      preview={showSample || !!focused.preview}
      count={activity?.[focused.id]}
      frequency={peopleFrequency?.byPerson?.[focused.id]}
      date={when(focused.occurred || focused.updated, en, false)}
      status={types.find((r) => r.id === 'people').states.split('|')[focused.state]}
      edit={open}
      rename={() => rename(focused)}
      remove={() => remove(focused)}
      close={() => focus('')}
      add={() =>
        edit({
          category: 'knowledge',
          links: [focused.id],
          memoryDomain: focused.memoryDomain,
          isPrivate: focused.isPrivate,
        })
      }
    />
  )
  useLayoutEffect(() => {
    const topic = initial?.sidebarTopic
    if (!topic || !(topic === 'all' || types.some((r) => r.id === topic))) return
    previewLibrary(false)
    libraryState.current = null
    see(typeof initial.detailID === 'string' ? initial.detailID : '')
    clear()
    select(topic === 'all' ? '' : topic)
    change(topic === 'all' ? 'list' : topic === 'people' ? 'map' : 'board')
  }, [initial, clear])
  const dates = useMemo(
    () => [...new Set<string>(matches.map((r: any) => keyOf(r.occurred || r.updated)))].sort().reverse(),
    [matches],
  )
  const selectedDate = dates.includes(date) ? date : dates[0]
  const timeline = useMemo(
    () =>
      layout === 'history'
        ? rows
            .filter((r: any) => keyOf(r.occurred || r.updated) === selectedDate)
            .sort((a: any, b: any) => (b.occurred || b.updated) - (a.occurred || a.updated))
        : [],
    [layout, rows, selectedDate],
  )
  const add = (category: string) =>
    edit({
      category: category || 'knowledge',
      memoryDomain: category === 'life' ? 'personal' : 'work',
      ...(category === 'people' ? { peopleGroup: group } : {}),
      ...(category === 'life' ? { occurred: Date.now(), isPrivate: true } : {}),
    })
  const welcome = allCards && !rows.length && !query && !privateOnly && filter === 'active' && !preview
  const welcomeCopy = emptyMemory(t, cat)
  const toggle = (id: string) => {
    const next = cat === id ? '' : id
    if (!preview) window.dispatchEvent(new CustomEvent('memory-topic', { detail: next }))
    select(next)
    change(next === 'people' ? 'map' : boardNames(t)[next] ? 'board' : 'list')
  }
  return (
    <div
      className="lf-shell lf-memories"
      data-memory-topic={cat || 'all'}
      data-memory-layout={layout}
      data-sample={preview}
      lang={en ? 'en' : 'zh'}
      style={{ '--mp-color': types.find((k) => k.id === cat)?.color || 'var(--blue)' } as React.CSSProperties}
    >
      <div className="lf-types">
        {[{ id: '', name: t('总览', 'Overview'), color: 'var(--blue)', icon: LayoutGrid }, ...types].map(
          (r) => (
            <div key={r.id} className="lf-kind" style={{ '--color': r.color } as React.CSSProperties}>
              <Btn aria-pressed={cat === r.id} onClick={() => toggle(r.id)}>
                {r.id === 'people' && tileFaces.length ? (
                  <i className="mp-art mp-faces" aria-hidden="true">
                    {tileFaces.map((row) => (
                      <MemoryAvatar
                        key={row.id}
                        row={row}
                        profile={info(row)}
                        size={tileFaces.length === 1 ? 30 : 24}
                      />
                    ))}
                  </i>
                ) : (
                  <MemoryGlyph kind={r.id} size={32} />
                )}
                <span>{r.name}</span>
                <small>{r.id ? counts[r.id] || 0 : pool.length}</small>
              </Btn>
              {r.id ? (
                <>
                  <div className="mp-tile-pin" role="group" aria-label={r.name}>
                    <TopicPin id={r.id} />
                    <i aria-hidden="true">
                      <Plus size={13} />
                      <Check size={13} />
                    </i>
                  </div>
                  {!preview && (
                    <Btn
                      className="mp-quick-new"
                      icon={Pencil}
                      label={t('新建' + r.name, 'New · ' + r.name)}
                      onClick={() => add(r.id)}
                    />
                  )}
                </>
              ) : (
                <Btn
                  className="lf-kind-add"
                  icon={History}
                  label={t('全部记忆时间线', 'All memories timeline')}
                  onClick={() => {
                    if (!preview) window.dispatchEvent(new CustomEvent('memory-topic', { detail: '' }))
                    select('')
                    change('history')
                    setDate('')
                  }}
                />
              )}
            </div>
          ),
        )}
      </div>
      <div className="lf-row lf-wrap mp-toolbar">
        {preview ? (
          <Btn icon={X} className="mp-exit" onClick={exitSample}>
            {t('退出示例', 'Exit preview')}
          </Btn>
        ) : (
          <h2>
            {(() => {
              const activeType = types.find((k) => k.id === cat)
              if (!activeType) return null
              const ActiveIcon = activeType.icon
              return (
                <span
                  className="mp-cat-badge"
                  style={{ '--badge-color': activeType.color } as React.CSSProperties}
                  aria-hidden="true"
                >
                  <ActiveIcon size={13} strokeWidth={2.3} />
                </span>
              )
            })()}
            {cat ? types.find((k) => k.id === cat)?.name : t('记忆更新', 'Memory updates')}{' '}
            <small>{rows.length}</small>
          </h2>
        )}
        {!preview && !!dates.length && (
          <Btn
            icon={History}
            className="lf-link mp-timeline"
            aria-pressed={layout === 'history'}
            onClick={() => {
              change(layout === 'history' ? 'list' : 'history')
              setDate('')
            }}
          >
            {t('时间线', 'Timeline')} · {dates.length} {t('天', dates.length === 1 ? 'day' : 'days')}
          </Btn>
        )}
        <span className="lf-grow" />
        <label className="lf-search">
          <Search size={15} />
          <input
            type="search"
            placeholder={t('搜索记忆', 'Search memories')}
            aria-label={searchHint}
            title={searchHint}
            value={query}
            onChange={(e) => search(e.target.value)}
          />
        </label>
        <>
          <label className="mp-picker" data-active={filter !== 'active'} title={t('筛选', 'Filter')}>
            <SlidersHorizontal size={15} />
            <select aria-label={t('筛选', 'Filter')} value={filter} onChange={(e) => set(e.target.value)}>
              {[
                ['active', t('常用', 'Active')],
                ['all', t('全部', 'All')],
                ['pinned', t('置顶', 'Pinned')],
                ['work', t('工作', 'Work')],
                ['private', t('私密', 'Private')],
                ['frozen', t('冷冻', 'Frozen')],
              ].map(([k, n]) => (
                <option key={k} value={k}>
                  {n}
                </option>
              ))}
            </select>
          </label>
          <Btn
            icon={LockKeyhole}
            label={t('仅私密', 'Private only')}
            aria-pressed={privateOnly}
            className="lf-private-only"
            onClick={() => restrict(!privateOnly)}
          />
          {!chronological && layout !== 'board' && (
            <label
              className="mp-picker"
              data-active={sort !== (ranked ? 'priority' : 'recent')}
              title={t('排序', 'Sort')}
            >
              <List size={15} />
              <MemorySort sort={sort} order={order} />
            </label>
          )}
          {boardNames(t)[cat] && (
            <Btn
              icon={
                cat === 'life'
                  ? Calendar
                  : cat === 'projects'
                    ? FolderKanban
                    : cat === 'tasks'
                      ? CheckSquare2
                      : BookOpen
              }
              data-testid="life-board"
              aria-pressed={layout === 'board'}
              onClick={() => change('board')}
            >
              <span className="mp-board-label">{boardNames(t)[cat]}</span>
            </Btn>
          )}
          {cat === 'people' && (
            <Btn
              icon={Network}
              aria-pressed={layout === 'map'}
              label={t('人物关系', 'People graph')}
              onClick={() => change('map')}
            />
          )}
        </>
        <Btn
          icon={layout === 'list' ? LayoutGrid : List}
          label={layout === 'list' ? t('网格', 'Grid') : t('列表', 'List')}
          onClick={() => change(layout === 'list' ? 'grid' : 'list')}
        />
        {!preview && (
          <>
            {(cat === 'projects' || cat === 'tasks') && <AutoArchiveButton memories={items} />}
            {!welcome && !!allCards && (
              <Btn icon={Play} label={t('查看示例', 'Explore sample')} onClick={sample} />
            )}
            {!!cat && (
              <Btn
                icon={MessageCircle}
                label={t('与 Jarvis 对话', 'Chat with Jarvis')}
                aria-pressed={showChat}
                onClick={() => setChat(!showChat)}
              />
            )}
            <Btn icon={Plus} data-testid="life-memory-add" onClick={() => add(cat)}>
              {t('新建', 'New')}
            </Btn>
          </>
        )}
      </div>
      {cat === 'people' && (
        <div className="lf-row lf-wrap" data-testid="people-tools">
          <div className="lf-seg" role="group" aria-label={t('人物分组', 'People group')}>
            {(['friends', 'family'] as const).map((k) => (
              <Btn key={k} aria-pressed={group === k} onClick={() => setGroup(k)}>
                {k === 'family' ? t('亲人', 'Family') : t('朋友', 'Friends')} · {groups[k].length}
              </Btn>
            ))}
          </div>
          <span className="lf-grow" />
          {!showSample && layout === 'map' && activity && Object.keys(activity).length > 0 && (
            <small>
              {t(
                '近 30 天联系频次 · 联系越多排在内圈',
                '30-day contact frequency · more frequent contacts sit closer',
              )}
            </small>
          )}
          {!preview && layout !== 'history' && people.some((r: any) => !r.frozen) && (
            <Btn
              icon={Info}
              data-testid="people-inspect"
              aria-pressed={!!focused}
              onClick={() => (focused ? focus('') : inspect(people.find((r: any) => !r.frozen)))}
            >
              {t('人物资料', 'Profile')}
            </Btn>
          )}
          {!preview && (
            <Btn icon={Users} data-testid="people-import-open" onClick={() => setImporting(true)}>
              {t('导入联系人', 'Import contacts')}
            </Btn>
          )}
        </div>
      )}
      {isPeopleDefaultSample && (
        <div className="pp-sample-banner" data-testid="people-sample-banner" role="status">
          <Sparkles size={15} className="pp-accent-icon" />
          <b className="lf-grow">
            {t(
              '示例图谱 · 连接或导入联系人后自动替换',
              'Sample graph · Automatically replaced once you connect or import contacts',
            )}
          </b>
          <Btn icon={Plus} onClick={() => add('people')}>
            {t('添加人物', 'Add person')}
          </Btn>
          <Btn icon={Users} onClick={() => setImporting(true)}>
            {t('导入联系人', 'Import contacts')}
          </Btn>
          <Btn icon={X} className="lf-link" onClick={() => setHidePeopleSample(true)}>
            {t('隐藏示例', 'Hide sample')}
          </Btn>
        </div>
      )}
      <div hidden={preview || (!!cat && !showChat)} className="mp-agent">
        <Assistant page="memory" />
      </div>
      {welcome ? null : layout === 'history' && dates.length > 0 ? (
        <section className="lf-card mp-chronicle">
          <div className="lf-row lf-wrap">
            <Calendar size={17} />
            <select
              aria-label={t('选择日期', 'Choose date')}
              value={selectedDate}
              onChange={(e) => setDate(e.target.value)}
            >
              {dates.map((d) => (
                <option key={d}>{d}</option>
              ))}
            </select>
            <small>
              {t(
                '按发生时间排列，未填写时使用最后更新时间。',
                'Uses event date or, if missing, the last update.',
              )}
            </small>
          </div>
          <Pages
            items={timeline}
            render={(r: any) => (
              <Btn className="lf-left mp-moment" key={r.id} onClick={() => open(r)}>
                <small>{timeOf(r.occurred || r.updated).slice(-5)}</small>
                <div className="lf-grow">
                  <strong>{r.title}</strong>
                  {r.body && <p className="lf-excerpt">{r.body}</p>}
                  <small>
                    {types.find((k) => k.id === r.category)?.name} · {when(r.occurred || r.updated, en)}
                  </small>
                </div>
              </Btn>
            )}
          />
        </section>
      ) : layout === 'board' && cat === 'life' ? (
        <LifeJournal rows={rows} edit={open} />
      ) : layout === 'board' && boardNames(t)[cat] ? (
        <TopicBoard
          key={cat + ':' + reset}
          category={cat}
          rows={rows}
          library={pool}
          edit={open}
          searching={!!filtered}
          sort={sort}
          order={order}
          clear={clear}
        />
      ) : layout === 'map' && cat === 'people' && rows.length > 0 ? (
        <div className="pp-zone">
          <People
            key={group}
            items={people}
            edit={openPerson}
            activity={activity}
            profiles={profiles}
            inspect={inspect}
            selected={focused?.id}
          />
          {sidebar}
        </div>
      ) : (
        <div key={cat + layout + preview} className={cat === 'people' ? 'pp-zone' : 'pp-pass'}>
          <div className={layout === 'grid' ? 'lf-grid' : 'lf-stack'}>
            <Pages
              progressive
              key={cat + filter + filtered}
              items={rows}
              render={(r: any) => {
                const type = types.find((v) => v.id === r.category)!
                return (
                  <Btn
                    key={r.id}
                    className="lf-box lf-left lf-cell"
                    style={{ '--color': type.color } as React.CSSProperties}
                    onContextMenu={
                      !preview && cat === 'people' && !r.frozen
                        ? (e) => {
                            e.preventDefault()
                            inspect(r)
                          }
                        : undefined
                    }
                    onClick={() => (cat === 'people' ? openPerson(r) : open(r))}
                  >
                    <span className="lf-tile">
                      <MemoryAvatar row={r} profile={info(r)} size={layout === 'grid' ? 30 : 36} />
                    </span>
                    {layout === 'grid' && <span className="mp-grid-label lf-ellipsis">{type.name}</span>}
                    <div className="lf-grow mp-copy">
                      <b className="lf-ellipsis">{r.title}</b>
                      <p className="lf-excerpt">
                        {r.body || (layout === 'grid' ? type.states.split('|')[r.state] : type.name)}
                      </p>
                      {!!cat && layout !== 'grid' && <MemoryCaption row={r} />}
                    </div>
                    <div className="mp-tail">
                      {r.isPrivate && <LockKeyhole size={13} aria-label={t('私密', 'Private')} />}
                      {r.pinned && <Pin size={13} className="mp-pin" aria-label={t('置顶', 'Pinned')} />}
                      {r.frozen && <Snowflake size={13} aria-label={t('冷冻', 'Frozen')} />}
                      {!!cat && ranked && <Rank row={r} />}
                      {layout === 'grid' && !!r.links?.length && (
                        <small>
                          <Link size={11} /> {r.links.length}
                        </small>
                      )}
                      <span className="mp-status">
                        <span className="mp-category">{type.name} · </span>
                        {type.states.split('|')[r.state]}
                      </span>
                      <time title={when(r.updated, en)}>{when(r.updated, en, false)}</time>
                    </div>
                  </Btn>
                )
              }}
            />
          </div>
          {sidebar}
        </div>
      )}
      {welcome ? (
        <div className="mp-welcome" key={cat}>
          <div className="mp-illustration" aria-hidden="true" data-hero={cat || 'all'} />
          <span className="mp-category">{t('暂无记忆', 'No memories yet')}</span>
          <h2>{welcomeCopy[0]}</h2>
          <p>{welcomeCopy[1]}</p>
          <div className="lf-row">
            <Btn onClick={() => (cat === 'people' && !hasRealPeople ? setHidePeopleSample(false) : sample())}>
              {t('查看示例', 'Explore sample')}
            </Btn>
            <Btn icon={Plus} onClick={() => add(cat)}>
              {welcomeCopy[2]}
            </Btn>
          </div>
          {cat && !!items.length && (
            <Btn icon={X} className="lf-link" onClick={() => toggle(cat)}>
              {t('清除分类', 'Clear category')}
            </Btn>
          )}
        </div>
      ) : (
        allCards &&
        !rows.length && (
          <Empty>
            {query || privateOnly || filter !== 'active' ? (
              <>
                <span>{t('没有符合条件的记忆', 'No matching memories')}</span>
                <Btn icon={X} className="lf-link" onClick={clear}>
                  {t('清除筛选', 'Clear filters')}
                </Btn>
              </>
            ) : (
              <>
                <span>
                  {cat === 'people'
                    ? t(
                        '此分组暂无人物，可新建人物或从飞书导入。',
                        'No people in this group. Add someone or import from Feishu.',
                      )
                    : t('暂无记忆', 'No memories yet')}
                </span>
                {cat && !!items.length && (
                  <Btn icon={X} className="lf-link" onClick={() => toggle(cat)}>
                    {t('清除分类', 'Clear category')}
                  </Btn>
                )}
              </>
            )}
          </Empty>
        )
      )}
      {!preview && cat === 'people' && importing && (
        <PeopleImport
          group={group}
          en={en}
          close={() => setImporting(false)}
          done={() => {
            setImporting(false)
            clear()
            change('map')
            refresh()
          }}
        />
      )}
      {!!detailID && (
        <MemoryDetail
          key={detailID}
          id={detailID}
          items={items}
          pool={pool}
          preview={showSample}
          profile={info}
          activity={activity}
          close={() => see('')}
          onDelete={(row: any) => {
            if (row?.category === 'people') setHidePeopleSample(true)
          }}
          edit={(row: any) => {
            if (showSample || row.preview) return
            see('')
            edit(row)
          }}
        />
      )}
      {item && !preview && (
        <MemoryEditor
          key={item.id || 'new'}
          item={item}
          items={items}
          profile={info(item)}
          count={activity?.[item.id]}
          edit={edit}
          close={() => edit(null)}
          onDelete={(row: any) => {
            if (row?.category === 'people') setHidePeopleSample(true)
          }}
          saved={(row: any) => {
            setGroup(row.peopleGroup || 'friends')
            if (cat === 'people' && !item.id) clear()
          }}
        />
      )}
      {renaming && (
        <RenamePerson
          row={renaming}
          close={() => rename(null)}
          done={(row: any) => {
            rename(null)
            setGroup(row.peopleGroup)
            search('')
          }}
        />
      )}
      {removing && (
        <Confirm
          name={t(
            '删除「' + removing.title + '」及其关联？其他记忆和原始私聊会保留。',
            'Delete “' + removing.title + '” and its links? Other memories and original chats will be kept.',
          )}
          close={() => remove(null)}
          onConfirm={() =>
            send('memory.delete', { id: removing.id, version: removing.version }, () => {
              if (removing.category === 'people') setHidePeopleSample(true)
              remove(null)
              focus('')
            })
          }
        />
      )}
    </div>
  )
}

const repeats = (t: T) => [
  ['once', t('仅一次', 'Once')],
  ['hourly', t('每小时', 'Hourly')],
  ['daily', t('每日', 'Every day')],
  ['weekdays', t('工作日', 'Weekdays')],
  ['weekly', t('每周', 'Weekly')],
  ['monthly', t('每月', 'Monthly')],
]
import { CircleHelp, ArrowRight, Layers, Bookmark, BadgeCheck, CalendarClock } from 'lucide-react'
function JobEditor({ item, close, thread }: any) {
  const { t, en } = useLife(),
    send = useSend()
  const [v, set] = useState<any>(item),
    [removing, del] = useState(false)
  const history = useData(item.id ? 'schedule.history' : null, { id: item.id }) || []
  return (
    <Modal
      title={item.id ? t('编辑定时任务', 'Edit scheduled task') : t('新建定时任务', 'New scheduled task')}
      close={close}
      submit={() =>
        thread
          ? send('chat.resolve', { id: thread.id, updated: thread.updated, save: v }, close)
          : send('schedule.save', v, close)
      }
      disabled={
        !v.prompt?.trim() || !v.at || v.running || (v.at <= Date.now() && (!item.id || v.at !== item.at))
      }
      foot={
        item.id && (
          <Btn
            icon={Trash2}
            className="lf-danger"
            label={t('删除', 'Delete')}
            onClick={() => del(true)}
            disabled={item.running}
          />
        )
      }
    >
      <textarea
        className="daily-edit"
        data-initial-focus=""
        required
        rows={5}
        maxLength={2000}
        placeholder={t('到时间后，希望 Jarvis 做什么？', 'What should Jarvis do at that time?')}
        value={v.prompt || ''}
        onChange={(e) => set({ ...v, prompt: e.target.value })}
      />
      <div className="lf-row lf-wrap">
        <label>
          {t('执行时间', 'Run at')}
          <input
            required
            type="datetime-local"
            value={timeOf(v.at)}
            onChange={(e) => set({ ...v, at: ms(e.target.value) })}
          />
        </label>
        <label>
          {t('重复', 'Repeat')}
          <select value={v.frequency} onChange={(e) => set({ ...v, frequency: e.target.value })}>
            {repeats(t).map(([k, label]) => (
              <option value={k} key={k}>
                {label}
              </option>
            ))}
          </select>
        </label>
      </div>
      {v.at && v.enabled && v.frequency === 'weekdays' && [0, 6].includes(new Date(v.at).getDay()) && (
        <small role="status" className="lf-warn">
          {t('周末不执行，启用后首轮会顺延至工作日。', 'Weekend runs move to the next weekday.')}
        </small>
      )}
      {v.at && v.at <= Date.now() && (!item.id || v.at !== item.at) && (
        <small role="alert" className="lf-warn">
          {t('请选择以后的时间。', 'Choose a future time.')}
        </small>
      )}
      <small>
        {t(
          '按本地时间执行。请保持 Jarvis 运行，错过的任务将在下次打开时补执行一次。',
          'Uses local time. Keep Jarvis open. Missed tasks run once on the next launch.',
        )}
      </small>
      <label>
        <input
          type="checkbox"
          checked={!!v.enabled}
          onChange={(e) => set({ ...v, enabled: e.target.checked })}
        />
        {t('启用定时任务', 'Enable scheduled task')}
      </label>
      {v.bind ? (
        <div data-qa="work-timer-scope" style={{ overflowWrap: 'anywhere' }}>
          <b>{t('在原 Work 会话中执行', 'Run in the original Work chat')}</b>
          <p>
            {v.bind.agent} · {v.bind.model || t('默认模型', 'Default model')} · {v.bind.access} ·{' '}
            {t('记忆', 'Memory')} {v.bind.scope}
          </p>
          <p>
            {v.bind.host
              ? v.bind.host.user + '@' + v.bind.host.host + ':' + v.bind.host.port + ' · ' + v.bind.host.cwd
              : v.bind.cwd || 'Workspace'}
          </p>
          {t(
            '保留当前会话的上下文和工具权限。更换客户端、主机、目录或权限后自动暂停。',
            'Uses this chat’s context and tool permissions. A change of client, host, directory or access pauses the task.',
          )}
        </div>
      ) : (
        <>
          {' '}
          <label>
            <input
              type="checkbox"
              checked={!!v.web}
              disabled={v.todos}
              onChange={(e) => set({ ...v, web: e.target.checked })}
            />
            {t('允许联网搜索', 'Allow web search')}
          </label>
          <label>
            <input
              type="checkbox"
              checked={!!v.todos}
              onChange={(e) => set({ ...v, todos: e.target.checked, web: false })}
            />
            {t(
              '附上未完成的工作待办（不含私密，关闭联网）',
              'Include non-private work to-dos and disable web search',
            )}
          </label>
        </>
      )}
      {item.id && (
        <details>
          <summary>
            {t('执行记录', 'Run history')} · {history.length}
          </summary>
          <Pages
            items={history}
            render={(r: any) => (
              <div key={r.id} className="lf-box lf-stack">
                <small>
                  {when(r.at, en)} · {r.manual ? t('手动', 'Manual') : t('自动', 'Automatic')}
                </small>
                <p className="lf-pre">{r.error ? hint(r.error, t) : r.result}</p>
                {r.chatId && (
                  <Btn
                    icon={ExternalLink}
                    onClick={() => {
                      close()
                      window.dispatchEvent(
                        new CustomEvent('navigate', { detail: { page: 'chat', chatId: r.chatId } }),
                      )
                    }}
                  >
                    {t('查看原会话', 'Open conversation')}
                  </Btn>
                )}
              </div>
            )}
          />
        </details>
      )}
      {removing && (
        <Confirm
          name={item.prompt}
          close={() => del(false)}
          onConfirm={() => send('schedule.delete', { id: item.id }, close)}
        />
      )}
    </Modal>
  )
}
function TodoEditor({ item, close }: any) {
  const { t } = useLife(),
    send = useSend()
  const [v, set] = useState<any>(item),
    [mode, toggle] = useState('')
  const patch = (p: any) => set({ ...v, ...p })
  const lastDue = useRef<number>(v.due)
  const lastPriority = useRef<number>(v.priority || 2)
  return (
    <Modal
      title={item.id ? t('编辑待办', 'Edit to-do') : t('新建待办', 'New to-do')}
      close={close}
      submit={() => send('todo.save', v, close)}
      disabled={!v.text?.trim()}
      foot={
        item.id && (
          <Btn
            icon={Trash2}
            className="lf-danger"
            label={t('删除', 'Delete')}
            onClick={() => toggle('remove')}
          />
        )
      }
    >
      <textarea
        data-initial-focus=""
        rows={3}
        className="daily-edit"
        onKeyDown={(e) => {
          if (
            e.key === 'Enter' &&
            !e.shiftKey &&
            !e.nativeEvent.isComposing &&
            e.nativeEvent.keyCode !== 229
          ) {
            e.preventDefault()
            if (!e.repeat) e.currentTarget.form?.requestSubmit()
          }
        }}
        required
        placeholder={t('待办内容', 'What needs doing?')}
        maxLength={2048}
        value={v.text || ''}
        onChange={(e) => patch({ text: e.target.value })}
      />
      <div className="lf-box daily-options">
        <Privacy v={v} patch={patch} />
        <div className="lf-row lf-wrap">
          <Btn
            icon={CalendarCheck2}
            aria-pressed={!!v.due}
            onClick={() => {
              if (v.due) lastDue.current = v.due
              patch({ due: v.due ? null : lastDue.current || Date.now() + 3600000 })
            }}
          >
            {v.due ? t('清除截止时间', 'Clear due date') : t('设置截止时间', 'Set due date')}
          </Btn>
          <span className="lf-grow" />
          <label>
            {t('截止时间', 'Due')}
            <input
              type="datetime-local"
              value={timeOf(v.due)}
              onChange={(e) => patch({ due: ms(e.target.value) })}
            />
          </label>
        </div>
        <div className="lf-row lf-wrap">
          <Btn
            icon={Flag}
            aria-pressed={v.priority >= 4}
            onClick={() => {
              if (v.priority < 4) lastPriority.current = v.priority
              patch({ priority: v.priority >= 4 ? Math.min(lastPriority.current, 3) : 5 })
            }}
          >
            {t('标为重要', 'Mark as important')}
          </Btn>
          <span className="lf-grow" />
          <Rating value={v.priority} onChange={(priority: number) => patch({ priority })} />
        </div>
      </div>
      <label>
        <input
          type="checkbox"
          checked={!!v.finished}
          onChange={(e) => patch({ finished: e.target.checked ? Date.now() : null })}
        />
        {t('已完成', 'Done')}
      </label>
      {item.memoryId && (
        <label>
          <input
            type="checkbox"
            checked={!!v.memoryId}
            onChange={(e) => patch({ memoryId: e.target.checked ? item.memoryId : null })}
          />
          {t('与任务记忆保持同步', 'Sync with linked task memory')}
        </label>
      )}
      {!!item.evidence?.length && (
        <Btn icon={Link} onClick={() => toggle('sources')}>
          {t('查看来源', 'View sources')}
        </Btn>
      )}
      {mode === 'sources' && <Evidence ids={item.evidence} close={() => toggle('')} />}
      {mode === 'remove' && (
        <Confirm
          name={item.text}
          close={() => toggle('')}
          onConfirm={() => send('todo.delete', { id: v.id, version: v.version }, close)}
        />
      )}
    </Modal>
  )
}
function TodoOrigin({ item, close }: any) {
  const { t, en } = useLife()
  const privateTask = !!item.isPrivate
  const refs = privateTask ? [] : item.evidence || []
  const [more, show] = useState(false)
  return (
    <Modal title={t('来源摘要', 'Sources')} close={close}>
      <div className="lf-stack daily-origin">
        <div className="lf-row lf-wrap">
          {privateTask ? (
            <LockKeyhole size={16} />
          ) : item.memoryId ? (
            <Layers size={16} />
          ) : (
            <Pencil size={16} />
          )}
          <b>
            {privateTask
              ? t('私密待办', 'Private to-do')
              : item.memoryId
                ? t('关联任务', 'Linked task')
                : item.source === 'dream'
                  ? 'Dreaming'
                  : t('手动添加', 'Manual')}
          </b>
          <span className="lf-grow" />
          <small>{when(item.created, en)}</small>
        </div>
        <p className="lf-pre">{item.text}</p>
        {privateTask ? (
          <small>
            {t(
              '这条待办已标记为私密，来源摘要不展示原始记录。',
              'This to-do is private. Original records are hidden in this summary.',
            )}
          </small>
        ) : refs.length ? (
          <Btn icon={Link} onClick={() => show(true)}>
            {t('查看来源', 'View sources')} · {refs.length}
          </Btn>
        ) : (
          <small>{t('这条待办没有附加来源记录。', 'No source records were attached to this to-do.')}</small>
        )}
        {item.memoryId && (
          <Btn
            icon={ExternalLink}
            onClick={() => {
              close()
              navigate('memory', { sidebarTopic: 'tasks', detailID: item.memoryId })
            }}
          >
            {t('在任务中查看', 'Open in Tasks')}
          </Btn>
        )}
      </div>
      {more && refs.length > 0 && <Evidence ids={refs} close={() => show(false)} />}
    </Modal>
  )
}

function Todos({ initial }: any) {
  const { t, en } = useLife(),
    send = useSend()
  const [tab, select] = useState((initial?.target ?? initial) === 'scheduled' ? 'scheduled' : 'open'),
    [editing, edit] = useState<any>(),
    [shown, show] = useState(''),
    [sort, order] = useState('priority'),
    [origin, inspect] = useState('')
  const [clock, tick] = useState(Date.now)
  useEffect(() => {
    const sync = () => tick(Date.now())
    const timer = window.setInterval(sync, 60000)
    document.addEventListener('visibilitychange', sync)
    window.addEventListener('focus', sync)
    return () => {
      window.clearInterval(timer)
      document.removeEventListener('visibilitychange', sync)
      window.removeEventListener('focus', sync)
    }
  }, [])
  useEffect(() => {
    if ((initial?.target ?? initial) === 'scheduled') select('scheduled')
    if (initial?.todo) {
      select('open')
      edit({ text: initial.text || '' })
    } else if (initial?.schedule) {
      select('scheduled')
      edit({
        prompt: initial.prompt,
        chatId: initial.chatId,
        bind: initial.bind,
        at: initial.at || Date.now() + 3600000,
        enabled: true,
        frequency: 'once',
      })
    }
  }, [initial])
  const [term, search] = useState('')
  const filtered = useDeferredValue(term.trim().toLowerCase())
  useEffect(() => {
    if (!initial?.editTodoID) return
    let active = true
    call('life.todo.list', { id: initial.editTodoID, scope: 'combined', limit: 1 })
      .then(({ items }) => {
        if (!active) return
        const row = items.find((x) => x.id === initial.editTodoID)
        if (!row) {
          toast(t('该待办不可用', 'To-do unavailable'))
          return
        }
        search('')
        select(row.finished ? 'done' : 'open')
        edit(row)
      })
      .catch((e) => {
        if (active) toast(e)
      })
    return () => {
      active = false
    }
  }, [initial])
  const data = useData('todo.list', all),
    tasks = data?.items || [],
    schedules = useData('schedule.list'),
    jobs = schedules?.items || [],
    state = useData('dream.state')
  const today = keyOf(clock)
  const preview = origin && tasks.find((r) => r.id === origin)
  const { done, open, due, completed } = useMemo(() => {
    const done = tasks.filter((r: any) => r.finished).sort((a: any, b: any) => b.finished - a.finished)
    const open = tasks
      .filter((r: any) => !r.finished)
      .sort(
        (a: any, b: any) =>
          (sort === 'priority' ? b.priority - a.priority : 0) ||
          (a.due || Infinity) - (b.due || Infinity) ||
          b.updated - a.updated,
      )
    const due = open.filter((r: any) => r.due && keyOf(r.due) <= today)
    return { done, open, due, completed: done.filter((r: any) => keyOf(r.finished) === today).length }
  }, [tasks, sort, today])
  const scheduled = tab === 'scheduled'
  const candidates = scheduled ? jobs : tab === 'today' ? due : tab === 'done' ? done : open
  const rows = useMemo(
    () =>
      filtered
        ? candidates.filter((r: any) => (r.text || r.prompt || '').toLowerCase().includes(filtered))
        : candidates,
    [filtered, candidates],
  )
  const close = () => {
    show('')
  }
  return (
    <div className="lf-shell todo-desk" data-empty={(!tasks.length && !jobs.length && !term) || undefined}>
      <header className="lf-row lf-wrap lf-hero">
        <div className="todo-art" aria-hidden="true">
          <i />
          <div>
            <i />
            <i />
            <i />
          </div>
          <Sparkles size={18} />
        </div>
        <div className="lf-grow">
          <h1>{t('Jarvis 待办', 'Jarvis To-do')}</h1>
          <small>
            {new Date(clock)
              .toLocaleDateString(en ? 'en-US' : 'zh-CN', {
                weekday: 'long',
                month: 'long',
                day: 'numeric',
              })
              .replace(/([^\s])星期/, '$1 星期')}
          </small>
        </div>
        <Btn
          className="todo-metric"
          title={t('查看全部已完成的待办', 'View all completed tasks')}
          onClick={() => {
            search('')
            select('done')
          }}
        >
          <span className="todo-done-badge" aria-hidden="true">
            <Check size={16} strokeWidth={3} />
          </span>
          <span>
            <b key={completed}>{completed}</b>
            <small>{t('今日完成', 'Completed today')}</small>
          </span>
          ›
        </Btn>
      </header>
      <Assistant
        page="todos"
        tools={<AutoArchiveButton todos={tasks} inspectTodo={inspect} />}
      />
      <div className="lf-row lf-wrap todo-tools">
        <label className="lf-search">
          <Search size={15} />
          <input
            type="search"
            data-testid="life-todo-search"
            value={term}
            onChange={(e) => search(e.target.value)}
            placeholder={
              scheduled ? t('搜索定时任务', 'Search scheduled tasks') : t('搜索待办', 'Search to-dos')
            }
          />
        </label>
        <span className="lf-grow" />
        <Btn
          icon={SlidersHorizontal}
          label={t('追踪来源', 'Tracking sources')}
          disabled={!state || state.running || !!state.resume || !!state.pending}
          onClick={() => show('sources')}
        >
          <span>{t('追踪来源', 'Tracking sources')}</span>
        </Btn>
        <Btn
          icon={RefreshCw}
          label={t('立即追踪', 'Track now')}
          disabled={!state || state.running || state.paused}
          onClick={() => (state?.authorized ? send('dream.run') : navigate('dream'))}
        />
      </div>
      <div className="lf-row lf-wrap todo-filter">
        <Seg
          value={tab}
          options={[
            ['open', t('未完成', 'Open'), open.length],
            ['today', t('今天与逾期', 'Today & overdue'), due.length],
            ['done', t('已完成', 'Done'), done.length],
            ['scheduled', t('定时任务', 'Scheduled'), jobs.length],
          ]}
          select={select}
        />
        <span className="lf-grow" />
        {tab === 'done' && !!rows.length && <small>{t('最近完成', 'Latest first')}</small>}
        {!scheduled && tab !== 'done' && !!candidates.length && (
          <select aria-label={t('排序', 'Sort')} value={sort} onChange={(e) => order(e.target.value)}>
            <option value="priority">{t('按重要度排序', 'By importance')}</option>
            <option value="due">{t('按截止时间排序', 'By due date')}</option>
          </select>
        )}
        {scheduled && (
          <Btn
            icon={Plus}
            data-testid="life-schedule-add"
            label={t('新建定时任务', 'New scheduled task')}
            className="lf-primary"
            onClick={() => edit({ at: Date.now() + 3600000, enabled: true, frequency: 'once' })}
          >
            {t('新建', 'New')}
          </Btn>
        )}
        <Btn
          icon={CircleHelp}
          className="todo-help"
          label={t('待办说明', 'About to-dos')}
          onClick={() => show('help')}
        />
      </div>
      <div className="lf-stack todo-list" key={tab}>
        <Pages
          progressive
          key={tab + ':' + filtered}
          items={rows}
          render={(r: any) =>
            scheduled ? (
              <div className="lf-box lf-row" key={r.id}>
                <Clock3 className="lf-blue" size={22} />
                <Btn className="lf-left lf-grow" onClick={() => edit(r)}>
                  <div className="lf-grow">
                    <b className="lf-excerpt">{r.prompt}</b>
                    <small>
                      {repeats(t).find((v) => v[0] === r.frequency)?.[1]} · {when(r.at, en)} ·{' '}
                      {r.running
                        ? t('执行中', 'Running')
                        : r.enabled
                          ? t('已启用', 'Enabled')
                          : t('已停用', 'Disabled')}
                    </small>
                    {(r.bind || r.todos || r.web) && (
                      <small>
                        {r.bind
                          ? t('原 Work 会话', 'Original Work chat')
                          : r.todos
                            ? t('附带工作待办', 'Work to-dos attached')
                            : t('允许联网搜索', 'Web search allowed')}
                      </small>
                    )}
                    {r.lastRun && (
                      <small>
                        {t('上次执行', 'Last run')} · {when(r.lastRun, en)}
                      </small>
                    )}
                    {r.error && <small className="lf-warn">{hint(r.error, t)}</small>}
                  </div>
                </Btn>
                <Btn
                  icon={Play}
                  label={t('立即执行', 'Run now')}
                  disabled={r.running}
                  onClick={() => send('schedule.run', { id: r.id })}
                />
                <input
                  type="checkbox"
                  role="switch"
                  aria-label={t('启用', 'Enable')}
                  checked={!!r.enabled}
                  disabled={r.running}
                  onChange={(e) => send('schedule.save', { id: r.id, enabled: e.target.checked })}
                />
              </div>
            ) : (
              <div className="lf-box lf-row" key={r.id}>
                <Btn
                  className={r.finished ? 'todo-toggle-done' : ''}
                  label={r.finished ? t('重新打开', 'Reopen') : t('标记完成', 'Mark as done')}
                  onClick={() =>
                    r.proposal && !r.finished
                      ? send('todo.confirm', { id: r.id, version: r.version, accept: true })
                      : send('todo.save', {
                          id: r.id,
                          version: r.version,
                          finished: r.finished ? null : Date.now(),
                        })
                  }
                >
                  {r.finished ? (
                    <span className="todo-check-done" aria-hidden="true">
                      <Check size={12} strokeWidth={3.2} />
                    </span>
                  ) : (
                    <Circle size={20} />
                  )}
                </Btn>
                <Btn
                  className="daily-source"
                  label={t('查看待办来源', 'Task source')}
                  onClick={() => inspect(r.id)}
                >
                  <span className="desk-prism" aria-hidden="true" style={{ width: 25, height: 25 }} />
                  {!r.isPrivate && r.evidence?.length > 1 && <i>+{r.evidence.length - 1}</i>}
                </Btn>
                <Btn className="lf-left lf-grow" onClick={() => edit(r)}>
                  <div className="lf-grow">
                    <b className={'lf-excerpt ' + (r.finished ? 'lf-strike' : '')}>
                      {r.priority >= 4 && (
                        <Flag size={13} className="daily-important" aria-label={t('重要', 'Important')} />
                      )}
                      {r.text}
                    </b>
                    <small className={!r.finished && r.due && r.due < clock ? 'lf-warn' : ''}>
                      {r.isPrivate && <LockKeyhole size={12} />}{' '}
                      {r.source === 'dream' ? 'Dreaming' : t('手动添加', 'Manual')} ·{' '}
                      {r.finished
                        ? when(r.finished, en)
                        : r.due
                          ? when(r.due, en)
                          : t('无截止时间', 'No due date')}
                    </small>
                  </div>
                </Btn>
                <Btn
                  className="lf-link"
                  icon={Send}
                  label={t('发送给 Jarvis', 'Send to Jarvis')}
                  onClick={() => navigate('chat', r.text)}
                />
                {r.memoryId && (
                  <Btn
                    icon={Layers}
                    label={t('在任务中查看', 'Open in Tasks')}
                    onClick={() => navigate('memory', { sidebarTopic: 'tasks', detailID: r.memoryId })}
                  />
                )}
                <Btn icon={Pencil} label={t('编辑', 'Edit')} onClick={() => edit(r)} />
              </div>
            )
          }
        />
        {(scheduled ? schedules : data) && rows.length === 0 && (
          <div className="todo-empty">
            <div className="todo-inbox">
              <i />
              {scheduled ? <Clock3 size={20} /> : <Sparkles size={19} />}
            </div>
            <b>
              {filtered
                ? t('没有符合条件的记录', 'No matching records')
                : scheduled
                  ? t('暂无定时任务', 'No scheduled tasks')
                  : tab === 'done'
                    ? t('还没有完成记录', 'No completed tasks')
                    : tab === 'today'
                      ? t('没有今天到期或逾期的待办', 'Nothing due today or overdue')
                      : t('暂无待跟进的事项', 'Nothing to follow up on')}
            </b>
            {filtered ? (
              <Btn className="lf-link" onClick={() => search('')}>
                {t('清除筛选', 'Clear filters')}
              </Btn>
            ) : tab === 'open' ? (
              <small>
                {t(
                  'Jarvis 发现需要你跟进的事项后，会把待办和来源放在这里。',
                  'Tasks Jarvis identifies will appear here with their sources.',
                )}
              </small>
            ) : (
              scheduled && (
                <small>
                  {t(
                    '告诉 Jarvis 需要定期完成的事，或新建定时任务。',
                    'Ask Jarvis to plan a repeating task or add a schedule.',
                  )}
                </small>
              )
            )}
          </div>
        )}
      </div>
      {preview && <TodoOrigin item={preview} close={() => inspect('')} />}
      {shown === 'help' && (
        <Modal title={t('待办是怎样更新的？', 'How do to-dos change?')} close={close}>
          <div className="lf-stack daily-help">
            <p>
              <LockKeyhole size={16} />
              {t(
                '私密待办带有锁形标记，来源摘要会隐藏原始记录。',
                'Private to-dos carry a lock and hide original records in the source summary.',
              )}
            </p>
            <p>
              <Link size={16} />
              {t(
                '点 Jarvis 图标查看来源摘要，角标显示其他依据的数量。',
                'Select the Jarvis icon to review sources. The badge counts extra references.',
              )}
            </p>
            <p>
              <BadgeCheck size={16} />
              {t(
                '在自动归档中逐条核对或全部确认。确认完成时，关联任务同步更新。仍在进行的事情请选择“保留待办”。',
                'Review proposals individually or together in Auto archive. Confirmation updates linked tasks. Choose Keep open for ongoing work.',
              )}
            </p>
            <p>
              <Send size={16} />
              {t(
                '发送给 Jarvis 只会填入新的对话草稿。请核对内容后再发送。',
                'Send to Jarvis creates a chat draft. Review it before sending.',
              )}
            </p>
          </div>
        </Modal>
      )}
      {editing &&
        (scheduled ? (
          <JobEditor item={editing} close={() => edit(null)} />
        ) : (
          <TodoEditor item={editing} close={() => edit(null)} />
        ))}
      {shown === 'sources' && state && <Sources state={state} close={close} />}
    </div>
  )
}

import { Rich } from './Render'
function ReportVersions({ kind, day, close }: any) {
  const { t, en } = useLife()
  const versions = useData('review.versions', { kind, day }) || []
  const [a, selectA] = useState<number>(),
    [b, selectB] = useState<number>()
  const left = a || versions[1]?.version || versions[0]?.version,
    right = b || versions[0]?.version
  const label = (v: any) => 'v' + v.version + ' · ' + when(v.updated, en)
  return (
    <Modal wide title={t('报告版本对比', 'Compare report versions')} close={close}>
      {versions.length > 0 && (
        <>
          <div className="lf-row lf-wrap rp-sheet rp-versions">
            <label>
              {t('原版本', 'From')}
              <select value={left} onChange={(e) => selectA(+e.target.value)}>
                {versions.map((v: any) => (
                  <option value={v.version} key={v.version}>
                    {label(v)}
                  </option>
                ))}
              </select>
            </label>
            <label>
              {t('对比版本', 'To')}
              <select value={right} onChange={(e) => selectB(+e.target.value)}>
                {versions.map((v: any) => (
                  <option value={v.version} key={v.version}>
                    {label(v)}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <Comparison kind={kind} day={day} left={left} right={right} />
        </>
      )}
    </Modal>
  )
}
function Comparison({ kind, day, left, right }: any) {
  const { t, en } = useLife()
  const result = useData('review.compare', { kind, day, left, right })
  const [mode, select] = useState('diff')
  if (!result || result.left.version !== left || result.right.version !== right) return <small>…</small>
  const { added, removed } = result
  const version = mode === 'before' ? result.left : result.right
  return (
    <>
      {left !== right && (
        <Seg
          options={[
            ['diff', t('内容变化', 'Changes')],
            ['before', 'v' + left],
            ['after', 'v' + right],
          ]}
          value={mode}
          select={select}
        />
      )}
      {mode === 'diff' && left !== right ? (
        <div className="lf-stack">
          <small>
            {t('按非空行比较，单独移动行不会计为修改。', 'Compares non-empty lines and ignores reordering.')}
          </small>
          {!added.length && !removed.length && <Empty>{t('没有内容变化', 'No content changes')}</Empty>}
          {removed.length > 0 && (
            <div className="lf-box lf-removed">
              <strong>
                {t('删除', 'Removed')} · {removed.length}
              </strong>
              <div className="lf-pre">{removed.join('\n')}</div>
            </div>
          )}
          {added.length > 0 && (
            <div className="lf-box lf-added">
              <strong>
                {t('新增', 'Added')} · {added.length}
              </strong>
              <div className="lf-pre">{added.join('\n')}</div>
            </div>
          )}
        </div>
      ) : (
        <article className="lf-stack">
          <small>
            v{version.version} · {when(version.updated, en)}
          </small>
          <Rich text={version.body} />
          {!!version.coverage?.length && (
            <details>
              <summary>{t('来源覆盖', 'Source coverage')}</summary>
              {version.coverage.map((r: any) => (
                <div className="lf-row" key={r.source}>
                  <img width={18} alt="" src={icon(r.source)} />
                  {r.source}
                  <span className="lf-grow" />
                  <small>
                    {r.count} ·{' '}
                    {r.status === 'complete'
                      ? t('已读取', 'Read')
                      : r.status === 'empty'
                        ? t('本期无记录', 'No records')
                        : t('暂不可用', 'Unavailable')}
                  </small>
                </div>
              ))}
            </details>
          )}
        </article>
      )}
    </>
  )
}

function useDeskDate(initial?: string) {
  const [today, sync] = useState(() => keyOf(Date.now()))
  const [selected, pick] = useState(() =>
    typeof initial === 'string' && /^\d{4}-\d\d-\d\d$/.test(initial) && initial < today ? initial : '',
  )
  const select = (day: string) => {
    if (/^\d{4}-\d\d-\d\d$/.test(day) && day <= today) pick(day === today ? '' : day)
  }
  useEffect(() => {
    const update = () => sync(keyOf(Date.now()))
    const timer = window.setInterval(update, 60000)
    window.addEventListener('focus', update)
    document.addEventListener('visibilitychange', update)
    return () => {
      window.clearInterval(timer)
      window.removeEventListener('focus', update)
      document.removeEventListener('visibilitychange', update)
    }
  }, [])
  useEffect(() => {
    if (typeof initial === 'string') select(initial)
  }, [initial])
  return { day: selected && selected < today ? selected : today, today, select }
}
function deskDate(day: string, en: boolean, year = true) {
  return new Date(day + 'T12:00')
    .toLocaleDateString(en ? 'en-US' : 'zh-CN', {
      year: year ? 'numeric' : undefined,
      month: 'long',
      day: 'numeric',
      weekday: 'long',
    })
    .replace(/([^\s])星期/, '$1 星期')
}
function deskClock(at: number) {
  const date = new Date(at)
  return Number.isFinite(+date) ? pad(date.getHours()) + ':' + pad(date.getMinutes()) : '—'
}

// The landscape follows the local clock, independent of the report date.
const ReviewLandscape = React.memo(function ReviewLandscape() {
  const phase = () => {
    const h = new Date().getHours()
    return h < 5 || h >= 19 ? 'night' : h < 8 ? 'dawn' : h < 17 ? 'day' : 'dusk'
  }
  const [sky, set] = useState(phase)
  const previous = useRef(sky)
  useEffect(() => {
    previous.current = sky
  }, [sky])
  useEffect(() => {
    const update = () => set(phase())
    const timer = window.setInterval(update, 60000)
    window.addEventListener('focus', update)
    document.addEventListener('visibilitychange', update)
    return () => {
      window.clearInterval(timer)
      window.removeEventListener('focus', update)
      document.removeEventListener('visibilitychange', update)
    }
  }, [])
  return (
    <div
      className="rv-sky"
      data-shift={previous.current !== sky || undefined}
      data-sky={sky}
      aria-hidden="true"
      key={sky}
    >
      <div className="rv-orb" />
      {sky === 'night' || sky === 'dusk' ? (
        Array.from({ length: sky === 'night' ? 38 : 14 }, (_, i) => {
          const x = (((i * 59 + 29) % 113) / 113) * 100,
            y = ((i * i * 19 + i * 7 + 9) % 41) + 5
          if (Math.hypot((x - (sky === 'night' ? 50 : 57)) * 2, y - (sky === 'night' ? 32 : 54)) < 26)
            return null
          return <i key={i} style={{ left: x + '%', top: y + '%', animationDelay: -i * 0.29 + 's' }} />
        })
      ) : (
        <svg className="rv-clouds" viewBox="0 0 310 88" preserveAspectRatio="none">
          <path d="M23 30 Q32 25 43 23 C48 12 61 10 75 20 C84 12 94 25 106 30 Q69 27 23 30 M204 20 Q213 17 219 15 C226 5 238 5 244 13 Q258 7 270 20 Q244 18 204 20" />
        </svg>
      )}
      <svg className="rv-ridges" viewBox="0 0 300 88" preserveAspectRatio="none">
        <path d="M0 70 17 42 33 55 50 48 67 39 83 49 100 42 117 55 133 69 150 61 167 64 183 53 200 50 217 38 233 47 250 35 267 47 283 43 300 46 V88 H0Z" />
        <path d="M0 31 17 40 33 30 50 43 67 51 83 47 100 54 117 60 133 65 150 63 167 71 183 65 200 58 217 59 233 47 250 43 267 49 283 50 300 39 V88 H0Z" />
        <path d="M0 57 19 46 38 55 56 49 75 62 94 69 113 70 131 73 150 80 169 77 188 70 206 70 225 63 244 58 263 57 281 50 300 54 V88 H0Z" />
      </svg>
    </div>
  )
})
const ReviewWave = React.memo(function ReviewWave() {
  const ref = useRef<HTMLCanvasElement>(null)
  useEffect(() => {
    const canvas = ref.current
    const ctx = canvas?.getContext('2d')
    if (!ctx || !canvas) return
    const surface = canvas.closest('main')
    const quiet = matchMedia('(prefers-reduced-motion: reduce)')
    const gradient = ctx.createLinearGradient(0, 0, canvas.width, canvas.height * 0.4)
    ;['#33ebff', '#427aff', '#a166ff', '#f085ff'].forEach((color, i) => gradient.addColorStop(i / 3, color))
    ctx.strokeStyle = gradient
    // Cache the four spatial terms. Only the common phase and the strand's
    // offset vary over time. No geometry reads or React updates per frame.
    const samples = Array.from({ length: 87 }, (_, i) => {
      const x = i / 86
      return [
        x * canvas.width,
        Math.sin(x * 5.7),
        Math.cos(x * 5.7),
        Math.sin(x * 6.1),
        Math.cos(x * 6.1),
        Math.sin(x * 14.6),
        Math.cos(x * 14.6),
        Math.sin(x * 9.9),
        Math.cos(x * 9.9),
      ]
    })
    const paint = (t: number) => {
      ctx.clearRect(0, 0, canvas.width, canvas.height)
      for (let i = 0; i <= 10; i++) {
        const v = i / 10,
          p = v * Math.PI
        const a = Math.cos(t + p) * 0.08,
          b = -Math.sin(t + p) * 0.08,
          c = Math.cos(0.35 * p - 0.33 * t) * 0.2,
          d = Math.sin(0.35 * p - 0.33 * t) * 0.2
        const e = Math.cos(t - 1.15 * p) * 0.085,
          f = -Math.sin(t - 1.15 * p) * 0.085,
          g = Math.cos(t) * 0.2 * (v - 0.5),
          h = Math.sin(t) * 0.2 * (v - 0.5)
        ctx.beginPath()
        for (const s of samples) {
          const y =
            0.66 +
            (v - 0.5) * 0.33 +
            b * s[1] +
            a * s[2] +
            c * s[3] +
            d * s[4] +
            f * s[5] +
            e * s[6] +
            g * s[7] +
            h * s[8]
          ctx.lineTo(s[0], y * canvas.height)
        }
        if (i % 3 === 0) {
          ctx.globalAlpha = 0.1
          ctx.lineWidth = 6
          ctx.stroke()
        }
        ctx.globalAlpha = 0.42 + 0.26 * Math.sin(p * 3.8 + t)
        ctx.lineWidth = 1.25
        ctx.stroke()
      }
    }
    let frame = 0,
      last = 0
    const draw = (now: number) => {
      if (now - last >= 30) {
        paint(now * 0.00163)
        last = now
      }
      frame = requestAnimationFrame(draw)
    }
    const sync = () => {
      cancelAnimationFrame(frame)
      if (quiet.matches) paint(1.65)
      else if (!document.hidden && document.hasFocus() && !surface?.inert) frame = requestAnimationFrame(draw)
    }
    const observer = new MutationObserver(sync)
    if (surface) observer.observe(surface, { attributes: true, attributeFilter: ['inert'] })
    document.addEventListener('visibilitychange', sync)
    window.addEventListener('focus', sync)
    window.addEventListener('blur', sync)
    quiet.addEventListener('change', sync)
    paint(1.65)
    sync()
    return () => {
      cancelAnimationFrame(frame)
      observer.disconnect()
      document.removeEventListener('visibilitychange', sync)
      window.removeEventListener('focus', sync)
      window.removeEventListener('blur', sync)
      quiet.removeEventListener('change', sync)
    }
  }, [])
  return <canvas ref={ref} className="rv-wave" aria-hidden="true" width={460} height={92} />
})
function signalName(source: string, t: T) {
  const labels: Record<string, string> = {
    browser: t('浏览器访问', 'Browser visits'),
    github: t('我的 GitHub 动态', 'My GitHub activity'),
    messages: t('信息收发', 'Messages'),
    calendar: t('日程开始', 'Calendar starts'),
    jarvis: t('Jarvis 对话', 'Jarvis chats'),
    gmail: t('Gmail 邮件', 'Gmail'),
    whatsapp: t('WhatsApp收发', 'WhatsApp'),
    feishu: t('飞书收发', 'Feishu'),
    notion: t('Notion 页面', 'Notion pages'),
    wechat: t('微信收发', 'WeChat'),
    zoom: t('Zoom 记录', 'Zoom records'),
    x: t('X 动态', 'X posts'),
    claude: t('Claude 会话更新', 'Claude sessions'),
    antigravity: t('Antigravity 会话更新', 'Antigravity sessions'),
    orca: t('Orca 会话更新', 'Orca sessions'),
    dsh: t('DSH 会话更新', 'DSH sessions'),
    codex: t('codex · 会话更新', 'codex · Sessions'),
  }
  return Object.hasOwn(labels, source) ? labels[source] : source
}

function ActivityMap({ data, refresh, reload, sources }: any) {
  const { t } = useLife()
  const [hover, show] = useState<number | null>(null)
  const palette = ['#1595ff', '#18c2c5', '#2ccb58', '#d348ee', '#7576fd', '#ff9b39', '#f53763', '#43d7ff']
  const rows = Object.entries<number[]>(data?.sourceHours || {})
  const bins: number[] = data?.hours || Array(24).fill(0)
  const max = Math.max(...bins, 1)
  const label = (n: number) => pad(n) + ':00'
  return (
    <section className="lf-card rv-panel rv-activity" onMouseLeave={() => show(null)}>
      <div className="lf-row lf-wrap rv-head">
        <BarChart3 size={20} />
        <h2>{t('活动分布', 'Activity by hour')}</h2>
        <div
          className="lf-bars rv-bars"
          data-empty={!data?.total || undefined}
          aria-label={t('每小时活动', 'Hourly activity')}
        >
          {bins.map((value, i) => (
            <div key={i} onMouseEnter={() => show(i)} title={label(i) + ' · ' + value}>
              <span style={{ minWidth: 2, height: value ? 4 + Math.sqrt(value / max) * 18 : 3 }} />
            </div>
          ))}
        </div>
        <span className="lf-grow" />
        {data?.total > 0 && (
          <small className="rv-when">
            {hover === null ? t('全天', 'All day') : label(hover)} ·{' '}
            {hover === null ? data?.total || 0 : bins[hover]}
          </small>
        )}
        <Btn
          className="rp-pill"
          icon={SlidersHorizontal}
          onClick={sources}
          label={t('复盘来源', 'Review sources')}
        >
          {t('选择来源', 'Sources')}
        </Btn>
        <Btn
          className={'rp-icon' + (refresh ? ' lf-spin' : '')}
          icon={RefreshCw}
          label={t('刷新', 'Refresh')}
          disabled={refresh}
          onClick={reload}
        />
      </div>
      {data?.warning && <small className="lf-warn">{hint(data.warning, t)}</small>}
      {rows.length ? (
        <div
          className="lf-heat"
          aria-label={t('分来源活动', 'Hourly activity by source')}
          onMouseLeave={() => show(null)}
          onBlur={() => show(null)}
        >
          {rows.map(([source, hours], row) => {
            const peak = Math.max(...hours, 1),
              color = palette[row % palette.length],
              n = hover === null ? data.bySource[source] : hours[hover]
            return (
              <div className="lf-heat-row" key={source} style={{ '--signal': color } as React.CSSProperties}>
                <small title={source + ' · ' + n}>
                  <img width={17} height={17} src={icon(source)} alt="" />
                  <span className="lf-ellipsis">{signalName(source, t)}</span>
                </small>
                <div
                  className="lf-heat-grid"
                  role="slider"
                  tabIndex={0}
                  aria-label={source}
                  aria-valuemin={0}
                  aria-valuemax={23}
                  aria-valuenow={hover ?? 0}
                  aria-valuetext={hover === null ? t('全天', 'All day') : label(hover) + ' · ' + n}
                  onFocus={() => show(hover ?? 0)}
                  onKeyDown={(e) => {
                    if (!['ArrowLeft', 'ArrowRight', 'Home', 'End', 'Escape'].includes(e.key)) return
                    e.preventDefault()
                    show(
                      e.key === 'Escape'
                        ? null
                        : e.key === 'Home'
                          ? 0
                          : e.key === 'End'
                            ? 23
                            : Math.min(23, Math.max(0, (hover ?? 0) + (e.key === 'ArrowLeft' ? -1 : 1))),
                    )
                  }}
                >
                  {hours.map((count, h) => (
                    <i
                      key={h}
                      title={source + ' · ' + label(h) + ' · ' + count}
                      onMouseEnter={() => show(h)}
                      onClick={() => show(h)}
                      data-selected={h === hover || undefined}
                      style={
                        count
                          ? {
                              background:
                                'color-mix(in srgb, ' +
                                color +
                                ' ' +
                                (21 + 79 * Math.sqrt(count / peak)) +
                                '%, transparent)',
                            }
                          : undefined
                      }
                    />
                  ))}
                </div>
                <output>{n}</output>
              </div>
            )
          })}
          <div className="lf-heat-row" aria-hidden="true">
            <span />
            <div className="lf-heat-axis">
              {[0, 6, 12, 18, 23].map((h) => (
                <small key={h}>{label(h)}</small>
              ))}
            </div>
          </div>
          <small className="rv-caption">
            {t(
              '同一行颜色越深，记录越多。不同来源可能记录同一事件，计数不代表工时。',
              'Darker cells mean more records within a row. Sources may overlap. Counts do not measure working hours.',
            )}
          </small>
        </div>
      ) : (
        <p className="rv-empty">
          {!data
            ? t('正在读取活动…', 'Loading activity…')
            : t('暂无本机已同步的活动。', 'No synced activity yet.')}
        </p>
      )}
    </section>
  )
}
function ReportArchive({ kind: initial, options, state, open, close }: any) {
  const { t, en } = useLife()
  const [kind, select] = useState(initial)
  const [q, search] = useState('')
  const [selected, preview] = useState('')
  const history = useData('review.history', { kind })
  const term = useDeferredValue(q.trim().toLocaleLowerCase())
  const reports = useMemo(
    () =>
      history
        ?.filter((r) => !term || [r.key, r.summary, r.body].join('\n').toLocaleLowerCase().includes(term))
        .sort((a, b) => b.key.localeCompare(a.key)) || [],
    [term, history],
  )
  const active = reports.find((r) => r.id === selected) || reports[0]
  const range = (r: any) =>
    r.kind === 'daily'
      ? r.key
      : r.key + ' – ' + (r.end ? keyOf(r.end - 1) : r.kind === 'weekly' ? shiftDay(r.key, 6) : r.key)
  return (
    <Modal wide title={t('报告历史', 'Report history')} close={close}>
      <div className="rp-sheet rv-archive">
        <div className="lf-row lf-wrap rp-versions">
          <Seg
            value={kind}
            options={options}
            select={(k) => {
              select(k)
              search('')
              preview('')
            }}
          />
          <span className="lf-grow" />
          <label className="lf-search">
            <Search size={15} />
            <input
              type="search"
              value={q}
              onChange={(e) => search(e.target.value)}
              placeholder={t('搜索历史报告', 'Search reports')}
            />
          </label>
        </div>
        {kind === 'weekly' && state?.cursor && state.auto !== false && !state.paused && (
          <small>
            {t('每周日 ', 'Sundays at ')}
            {pad(state.reportHour ?? 22)}:00
          </small>
        )}
        {!history ? (
          <small role="status">{t('正在读取…', 'Loading…')}</small>
        ) : !reports.length ? (
          <Empty icon={History}>
            {term ? (
              <>
                <span>{t('没有符合条件的报告', 'No matching reports')}</span>
                <Btn className="lf-link" onClick={() => search('')}>
                  {t('清除筛选', 'Clear filters')}
                </Btn>
              </>
            ) : kind === 'weekly' ? (
              t('暂无周报', 'No weekly reports yet')
            ) : (
              t('暂无报告', 'No reports yet')
            )}
          </Empty>
        ) : (
          <div className="rv-archive-grid">
            <aside>
              <Pages
                key={kind + term}
                items={reports}
                render={(r: any) => (
                  <Btn
                    className="lf-box lf-left rv-history"
                    key={r.id}
                    aria-current={active.id === r.id ? 'true' : undefined}
                    onMouseEnter={() => preview(r.id)}
                    onFocus={() => preview(r.id)}
                    onClick={() => open(kind, r.key)}
                  >
                    <Calendar size={16} />
                    <div>
                      <b>{r.key}</b>
                      <small>{kind === 'daily' ? when(r.updated, en) : range(r)}</small>
                      <p className="lf-excerpt">{r.summary}</p>
                    </div>
                    <ChevronRight size={14} />
                  </Btn>
                )}
              />
            </aside>
            <article key={active.id}>
              <div className="lf-row lf-wrap">
                <b>{range(active)}</b>
                <small>v{active.version}</small>
                {active.isPrivate && <LockKeyhole size={12} aria-label={t('私密', 'Private')} />}
              </div>
              <Rich text={active.body || active.summary || ''} />
            </article>
          </div>
        )}
      </div>
    </Modal>
  )
}

function Review({ initial }: any) {
  const { t, en, version, fail } = useLife(),
    send = useSend()
  const { day, today, select: set } = useDeskDate(initial)
  const [modal, show] = useState(''),
    [kind, select] = useState('daily'),
    [note, setNote] = useState(''),
    [noteDay, editDay] = useState(''),
    [preview, setPreview] = useState<{ title: string; body: string; occurred: number }>(),
    [hideReport, hide] = useState(''),
    [refresh, refetch] = useState(false),
    [manual, request] = useState(0),
    [raw, store] = useState<any>()
  const state = useData('dream.state')
  const consumed = useRef(0)
  useEffect(() => {
    let valid = true
    const force = manual !== consumed.current
    consumed.current = manual
    refetch(force)
    rpc('review.get', { day, refresh: force })
      .then((next) => {
        if (valid) store(next)
      })
      .catch((e) => {
        if (valid) {
          store(undefined)
          fail(hint(e, t))
        }
      })
      .finally(() => {
        if (valid) refetch(false)
      })
    return () => {
      valid = false
    }
  }, [day, version, manual])
  const data = raw?.key === day ? raw : null
  const options = [
    ['daily', t('日报', 'Daily')],
    ['weekly', t('周报', 'Weekly')],
    ['monthly', t('月报', 'Monthly')],
  ]
  const report = data?.reports?.find((r: any) => r.kind === kind)
  const hold = data?.holds?.find((r: any) => r.key === report?.id)
  const close = () => show('')
  const title = options.find(([id]) => id === kind)?.[1]
  const revision = report ? [day, kind, report.version].join('/') : ''
  const reading = report && hideReport !== revision
  const dayLabel = deskDate(day, en)
  const periodKey = useMemo(() => {
    if (kind === 'daily') return day
    const d = new Date(day + 'T12:00')
    if (kind === 'weekly') {
      d.setDate(d.getDate() - ((d.getDay() + 6) % 7))
      return keyOf(+d)
    }
    d.setDate(1)
    return keyOf(+d)
  }, [kind, day])
  const generating =
    Boolean(data?.generating && data.generating.key === kind + ':' + periodKey) ||
    Boolean(state?.running && state.progress?.stage === kind)
  useEffect(() => {
    if (modal === 'preview') show('')
  }, [day, kind])
  const reviewPrompt = useMemo(() => {
    if (!data) return ''
    const header = en
      ? `Write a concise, structured Markdown ${title?.toLowerCase() || 'review'} based only on these local facts:`
      : `请仅根据以下本地事实，生成一份结构清晰、简洁的 Markdown ${title || '复盘'}：`
    const stats = Object.entries(data.sourceHours || {}).map(([source, bins]: any) => {
      const total = data.bySource?.[source] || 0
      const activeHours = (bins as number[])
        .map((n, h) => (n ? `${pad(h)}:00 × ${n}` : ''))
        .filter(Boolean)
        .join(', ')
      return `${signalName(source, t)} · ${total}${activeHours ? ` (${activeHours})` : ''}`
    })
    const completedList = (data.completed || []).map((r: any) => '✓ ' + r.text)
    return [
      header,
      '',
      dayLabel,
      ...stats,
      t('已完成待办', 'Completed to-dos') + ' · ' + (data.completed?.length || 0),
      ...completedList,
      t('记忆更新', 'Memories updated') + ' · ' + (data.updates || 0),
      ...(data.note ? ['', t('今日手记', 'Daily notes'), data.note] : []),
    ].join('\n')
  }, [data, dayLabel, title, en])
  const status = generating
    ? t('停止生成', 'Stop generating')
    : report
      ? t('重新生成', 'Regenerate')
      : t('生成报告', 'Generate')
  const reportKey = kind + ':' + periodKey
  const reviewError =
    data?.manualReviewErrors?.[reportKey] ||
    (data?.manualReviewError &&
    (!data.manualReviewError.key || data.manualReviewError.key === reportKey)
      ? data.manualReviewError
      : null)
  const previewMemory = () => {
    if (!data) return
    const body = reading
      ? report.body
      : [
          dayLabel,
          ...Object.entries(data.bySource || {}).map(([source, total]) => source + ' · ' + total),
          t('已完成待办', 'Completed to-dos') + ' · ' + data.completed.length,
          ...data.completed.map((r: any) => '✓ ' + r.text),
          t('记忆更新', 'Memory updates') + ' · ' + data.updates,
          data.note,
        ].join('\n')
    setPreview({
      title: (reading ? title : t('复盘', 'Review')) + ' · ' + day,
      body,
      occurred: +new Date(day + 'T12:00'),
    })
    show('save')
  }
  return (
    <div className="lf-shell rp rv">
      <header className="rv-panel rv-date">
        <div className="rv-date-label">
          <h1>{dayLabel}</h1>
          <small>{t('本地时间 · 仅汇总已启用的来源', 'Local time · Enabled sources only')}</small>
        </div>
        <ReviewLandscape />
        <div className="lf-row rv-date-controls">
          <div className="rv-kind-wrap">
            <Seg
              value={kind}
              options={options}
              select={(next: string) => {
                select(next)
                hide('')
              }}
            />
          </div>
          <Btn
            icon={CalendarClock}
            className="rp-pill"
            label={t('历史记录', 'History')}
            onClick={() => show('history')}
          >
            {!state?.cursor || kind === 'weekly' ? t('周报历史', 'Weekly reports') : t('报告历史', 'Reports')}
          </Btn>
          <div className="rp-calendar">
            <Btn
              icon={ChevronLeft}
              label={t('前一天', 'Previous day')}
              onClick={() => set(shiftDay(day, -1))}
            />
            <Btn onClick={() => set(today)}>{t('今天', 'Today')}</Btn>
            <Btn
              icon={ChevronRight}
              label={t('后一天', 'Next day')}
              disabled={day >= today}
              onClick={() => set(shiftDay(day, 1))}
            />
          </div>
          <input
            aria-label={t('日期', 'Date')}
            type="date"
            value={day}
            max={today}
            onChange={(e) => set(e.target.value)}
          />
        </div>
      </header>
      <div className="rv-scroll rp-scroll" key={day + '/' + kind + '/' + !!reading}>
        {reviewError && !generating && (
          <div className="lf-warn lf-row lf-wrap dp-alert" role="alert" data-testid="review-error">
            <CircleAlert size={16} />
            <span className="lf-grow">
              {t('生成复盘失败：', 'Could not generate review: ')}
              {hint(reviewError.code || reviewError, t)}
            </span>
          </div>
        )}
        {hold && (
          <p className="lf-warn">
            {t(
              '来源记录减少或暂时无法读取，已保留原报告。请确认连接器后再生成。',
              'Some sources are missing. The previous report was kept. Check connectors before regenerating.',
            )}{' '}
            {hold.sources.join(' · ')}
          </p>
        )}
        {reading ? (
          <article className="rv-report">
            <div className="lf-row lf-wrap">
              <FileText size={19} />
              <h2>Jarvis · {title}</h2>
              <span className="lf-grow" />
              <small>
                {report.key} · {t('更新于', 'Updated')} {when(report.updated, en)} · v{report.version}
              </small>
              <Btn icon={FileText} className="rp-pill" onClick={() => show('versions')}>
                {t('版本对比', 'Versions')}
              </Btn>
              <Btn
                icon={Copy}
                className="rp-pill"
                label={t('复制全文', 'Copy markdown')}
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(report.body)
                    toast(t('已复制 Markdown', 'Copied Markdown'))
                  } catch {
                    toast(t('复制失败', 'Could not copy'))
                  }
                }}
              >
                {t('复制全文', 'Copy')}
              </Btn>
              <Btn
                icon={Trash2}
                className="rp-icon"
                disabled={generating}
                label={t('删除本地生成稿', 'Delete local draft')}
                onClick={() => show('deleteReport')}
              />
            </div>
            <Rich text={report.body} />
          </article>
        ) : (
          <>
            <ActivityMap
              key={day}
              data={data}
              refresh={refresh}
              reload={() => request((v) => v + 1)}
              sources={() => show('sources')}
            />
            <div className="rv-pair">
              <section className="lf-card rv-panel">
                <div className="lf-row">
                  <span className="rp-glyph">
                    <CheckCircle2 size={16} />
                  </span>
                  <h2>{t('完成的待办', 'Completed to-dos')}</h2>
                  <span className="lf-grow" />
                  <b className="rv-count">{data?.completed?.length || 0}</b>
                </div>
                {data && !data.completed?.length && (
                  <p className="lf-muted">{t('这一天还没有完成记录', 'No completed tasks on this date')}</p>
                )}
                <Pages
                  items={data?.completed || []}
                  render={(r: any) => (
                    <Btn
                      key={r.id}
                      className="lf-row daily-done"
                      disabled={r.isPrivate}
                      onClick={() => navigate('todos', { editTodoID: r.id })}
                    >
                      <span className="todo-check-done sm" aria-hidden="true">
                        <Check size={10} strokeWidth={3.4} />
                      </span>
                      <span className="lf-grow lf-excerpt">{r.text}</span>
                      {r.isPrivate ? <LockKeyhole size={13} /> : <ChevronRight size={13} />}
                    </Btn>
                  )}
                />
                <Btn className="rv-memory" onClick={() => navigate('memory')}>
                  <Layers size={15} />
                  {t('更新记忆', 'Memories updated')}
                  <span className="lf-grow" />
                  <b>{data?.updates || 0}</b>
                </Btn>
              </section>
              <section className="lf-card rv-panel rv-journal">
                <div className="lf-row">
                  <span className="rp-glyph">
                    <Pencil size={16} />
                  </span>
                  <h2>{t('今日手记', 'Daily notes')}</h2>
                  <span className="lf-grow" />
                  {data?.note && <small>{t('本地手记', 'On this PC')}</small>}
                </div>
                <Btn
                  className={'rv-note lf-pre' + (!data?.note ? ' is-empty' : '')}
                  label={t('编辑', 'Edit')}
                  disabled={!data}
                  onClick={() => {
                    setNote(data.note)
                    editDay(day)
                    show('note')
                  }}
                >
                  {data?.note || t('今天有什么值得记住？', 'What stood out today?')}
                </Btn>
              </section>
            </div>
          </>
        )}
      </div>
      <footer className="lf-card rv-actions">
        {report && (
          <Btn
            className="rp-pill"
            icon={reading ? ChevronLeft : FileText}
            onClick={() => hide(reading ? revision : '')}
          >
            {reading ? t('活动与手记', 'Activity & notes') : title}
          </Btn>
        )}
        <Btn
          className="rp-pill rv-save-pill"
          icon={Bookmark}
          label={t('保存到私密生活记忆', 'Save as private life memory')}
          disabled={!data}
          onClick={previewMemory}
        >
          {!report && t('保存到记忆', 'Save to memory')}
        </Btn>
        <span className="lf-grow" />
        <small className="rv-schedule" aria-live="polite">
          {state && state.auto !== false && !state.paused && (
            <span>
              {t('每天 ', 'Daily at ')}
              {pad(state.reportHour ?? 22)}:00{t(' 生成日报 · 周日生成周报', ' · Weekly on Sunday')}
            </span>
          )}
          {generating
            ? t('Jarvis 正在整理…', 'Jarvis is writing…')
            : state?.paused
              ? t('自动整理已暂停 · 可手动生成复盘', 'Dreaming paused · Manual review available')
              : state?.running
                ? t('正在整理', 'Dreaming in progress')
                : report
                  ? t('生成于 ', 'Written at ') + deskClock(report.updated)
                  : t('发送前可预览', 'Preview before sending')}
        </small>
        <Btn
          label={status}
          className="rv-generate"
          disabled={!generating && !data}
          onClick={() => (generating ? send('review.cancel') : show('preview'))}
        >
          <ReviewWave />
          {generating ? <Square size={15} /> : <Sparkles size={16} />}
          <b>{!report && !generating ? t('交给 Jarvis 复盘', 'Review with Jarvis') : status}</b>
        </Btn>
      </footer>
      {modal === 'sources' && state && <Sources state={state} review close={close} />}
      {modal === 'versions' && report && (
        <ReportVersions key={revision} kind={kind} day={day} close={close} />
      )}
      {modal === 'preview' && data && (
        <Modal
          wide
          title={t('发送前预览', 'Preview before sending') + ' · ' + title}
          close={close}
          save={t('确认并发送', 'Confirm and send')}
          disabled={!reviewPrompt.trim()}
          foot={
            <Btn
              onClick={() => {
                close()
                navigate('chat', reviewPrompt)
              }}
            >
              {t('转为对话草稿', 'Edit in chat')}
            </Btn>
          }
          submit={() =>
            send('review.generate', { kind, day, prompt: reviewPrompt, english: en }, close)
          }
        >
          <p className="rp-sheet">
            {t(
              '确认后将下方文本发给已登录的 Codex，生成结果保存在本机。',
              'Only the text below goes to your signed-in Codex account. The result stays on this PC.',
            )}
          </p>
          {report && (
            <small>
              {t('生成成功后会替换这一天的旧稿。', 'On success, this will replace the previous version for this date.')}
            </small>
          )}
          <div className="lf-pre rv-preview-prompt">{reviewPrompt}</div>
        </Modal>
      )}
      {modal === 'deleteReport' && report && (
        <Confirm
          action={t('删除本地生成稿', 'Delete local draft')}
          name={t(
            '删除这份本地生成稿？保留原始待办、手记和已保存的记忆。',
            'Delete this local copy? Tasks, notes and saved memories will remain.',
          )}
          close={close}
          onConfirm={() =>
            send('review.delete', { kind, day }, () => {
              hide('')
              close()
            })
          }
        />
      )}
      {modal === 'save' && preview && (
        <Modal
          title={t('保存到私密生活记忆', 'Save as private life memory')}
          close={close}
          save={t('保存', 'Save')}
          disabled={!preview.body}
          submit={() =>
            send(
              'memory.save',
              {
                ...preview,
                category: 'life',
                isPrivate: true,
              },
              () => {
                close()
                toast(t('已保存为私密生活记忆', 'Saved as private life memory'))
              },
            )
          }
        >
          <div className="rp-sheet lf-pre">{preview.body}</div>
        </Modal>
      )}
      {modal === 'note' && (
        <Modal
          title={noteDay}
          close={close}
          submit={() => send('review.note', { day: noteDay, body: note }, close)}
        >
          <textarea
            className="rp-sheet"
            data-initial-focus=""
            rows={10}
            maxLength={60000}
            value={note}
            onChange={(e) => setNote(e.target.value)}
          />
        </Modal>
      )}
      {modal === 'history' && (
        <ReportArchive
          kind={!state?.cursor ? 'weekly' : kind}
          options={options}
          state={state}
          close={close}
          open={(k, key) => {
            select(k)
            set(key)
            hide('')
            close()
          }}
        />
      )}
    </div>
  )
}

function FirstInfo() {
  const { t } = useLife()
  return (
    <p className="lf-note rp-sheet">
      {t(
        '首次 Dreaming 完成后，Jarvis 会通知你。预计用时 20 分钟左右，消耗约 1% 的 GPT Pro 100 周额度（以 15 万条数据计算）。实际耗时和用量会有差异。',
        'Jarvis will notify you when First Dreaming is complete. For 150,000 records, estimated time is about 20 minutes and usage is about 1% of the GPT Pro 100 weekly allowance. Actual time and usage will vary.',
      )}
    </p>
  )
}
function DreamConfig({ state, close }: any) {
  const { t, en } = useLife(),
    send = useSend()
  const app = useApp()
  const globalNotify = app?.boot?.settings?.notify
  const [v, set] = useState({
    interval: state.interval,
    reportHour: state.reportHour ?? 22,
    auto: state.auto !== false,
    notifications: state.notifications !== false && globalNotify !== false,
    english: !!state.english,
  })
  return (
    <Modal
      title={t('整理设置', 'Dreaming settings')}
      close={close}
      submit={async () => {
        await send('dream.config', v)
        if (app?.boot?.settings && typeof globalNotify === 'boolean' && v.notifications !== globalNotify) {
          await call('preferences', { notify: v.notifications }).catch(() => {})
        }
        close()
      }}
    >
      <label className="rp-config rp-sheet">
        <input
          type="checkbox"
          role="switch"
          checked={v.auto}
          onChange={(e) => set({ ...v, auto: e.target.checked })}
        />
        {t('自动整理与生成报告', 'Automatic Dreaming and reports')}
      </label>
      <div className="lf-row lf-wrap rp-period">
        <label>
          {t('每隔（分钟）', 'Interval (minutes)')}
          <input
            type="number"
            min="1"
            max="1440"
            required
            value={v.interval || ''}
            onChange={(e) => set({ ...v, interval: +e.target.value })}
          />
        </label>
        <label>
          {t('报告时间', 'Reports at')}
          <select value={v.reportHour} onChange={(e) => set({ ...v, reportHour: +e.target.value })}>
            {Array.from({ length: 24 }, (_, i) => (
              <option key={i} value={i}>
                {pad(i)}:00
              </option>
            ))}
          </select>
        </label>
      </div>
      <label className="rp-config">
        <input
          type="checkbox"
          role="switch"
          checked={v.notifications}
          onChange={(e) => set({ ...v, notifications: e.target.checked })}
        />
        {t('允许主动通知', 'Allow proactive notifications')}
      </label>
      <small>
        {t(
          '白天（08:00–22:00）正常提醒；夜间仅在检测到你正在工作时即时提醒，未发出的夜间提醒会在次日 08:00 后自动补发。每天最多 12 次，至少间隔 30 分钟。',
          'Delivers alerts during daytime (08:00–22:00). Nighttime alerts fire while you are actively working; missed overnight alerts catch up after 08:00. Up to 12 daily, at least 30 minutes apart.',
        )}
      </small>
      {globalNotify === false && (
        <small className="lf-warn">
          {t(
            '全局桌面通知当前已关闭，开启此开关将同步启用桌面通知。',
            'Global desktop notifications are currently off. Enabling this will also re-enable desktop notifications.',
          )}
        </small>
      )}
      {state.noticeCheck?.at && (
        <small className="daily-check">
          {t('上次检查', 'Last check')} · {when(state.noticeCheck.at, en)} ·{' '}
          {{
            failed: t('桌面通知发送失败', 'Desktop delivery failed'),
            sent: t('已派发', 'Submitted'),
            limited: t('已达频率限制', 'Rate limited'),
            inactive: t('等待设备活跃', 'Waiting for activity'),
            quietHours: t('静默时段', 'Quiet hours'),
          }[state.noticeCheck.reason] || t('已检查', 'Checked')}
        </small>
      )}
      <label>
        {t('输出语言', 'Output language')}
        <select
          value={v.english ? 'en' : 'zh'}
          onChange={(e) => set({ ...v, english: e.target.value === 'en' })}
        >
          <option value="zh">简体中文</option>
          <option value="en">English</option>
        </select>
      </label>
    </Modal>
  )
}
function stages(t: T) {
  return {
    scan: t('正在建立全量索引', 'Indexing sources'),
    initial: t('正在整理基础稿', 'Drafting memories'),
    audit: t('正在复核与去重', 'Checking and merging duplicates'),
    increment: t('增量整理', 'Incremental Dreaming'),
    late: t('补充迟到记录', 'Processing late records'),
    daily: t('日报', 'Daily report'),
    weekly: t('周报', 'Weekly report'),
    monthly: t('月报', 'Monthly report'),
    review: t('复盘', 'Review'),
  }
}
function DreamRun({ r, names }: any) {
  const { t } = useLife()
  const [open, set] = useState(false)
  const detail = useData(open ? 'dream.detail' : null, { id: r.id })
  return (
    <details onToggle={(e) => set(e.currentTarget.open)}>
      <summary>
        {t('新增', 'Added')} {r.added} · {t('修改', 'Updated')} {r.changed} · {t('跳过', 'Skipped')}{' '}
        {r.omitted}
      </summary>
      {open && <RunDetails item={r} names={names} detail={detail} t={t} />}
    </details>
  )
}

function DreamNext({ at }: { at: number }) {
  const { t } = useLife()
  const [now, tick] = useState(Date.now)
  useEffect(() => {
    const advance = () => tick(Date.now())
    const timer = window.setInterval(advance, 15000)
    window.addEventListener('focus', advance)
    return () => {
      window.clearInterval(timer)
      window.removeEventListener('focus', advance)
    }
  }, [])
  const minutes = Math.max(0, Math.ceil((at - now) / 60000))
  return (
    <div className="dp-next">
      <b>
        {t('下次整理 ', 'Next pass ')}
        {deskClock(at)}
      </b>
      <small>
        {minutes ? t('还有 ' + minutes + ' 分钟', 'In ' + minutes + ' min') : t('等待执行', 'Due now')}
      </small>
    </div>
  )
}
function DreamDate({ day, today, change }: any) {
  const { t, en } = useLife()
  return (
    <div className="rp-calendar">
      <Btn icon={ChevronLeft} label={t('前一天', 'Previous day')} onClick={() => change(shiftDay(day, -1))} />
      <label className="dp-picker">
        <Calendar size={14} />
        {day === today ? t('今天', 'Today') : deskDate(day, en, false)}
        <input
          aria-label={t('日期', 'Date')}
          type="date"
          max={today}
          value={day}
          onChange={(e) => change(e.target.value)}
        />
      </label>
      <Btn
        icon={ChevronRight}
        label={t('后一天', 'Next day')}
        onClick={() => change(shiftDay(day, 1))}
        disabled={day >= today}
      />
    </div>
  )
}
function DreamChart({ hours }: { hours: number[] }) {
  const { t } = useLife()
  const peak = Math.max(...hours, 1)
  return (
    <div className="dp-chart" aria-label={t('每小时记录数量', 'Recorded events per hour')}>
      <div>
        {hours.map((value, i) => (
          <i
            key={i}
            data-empty={!value || undefined}
            style={{ height: value ? 5 + 58 * Math.sqrt(value / peak) : 3 }}
            title={pad(i) + ':00 · ' + value}
          />
        ))}
      </div>
      <small>
        {['00', '06', '12', '18', '24'].map((h) => (
          <span key={h}>{h}</span>
        ))}
      </small>
    </div>
  )
}
function DreamAttentionCard({ items, onJumpTodo, onJumpSuggestion, onJumpMemory, onDismissNotice }: any) {
  const { t, en } = useLife()
  if (!Array.isArray(items) || !items.length) return null
  const noticeIds = Array.from(new Set(items.map((x: any) => x.noticeId).filter(Boolean)))
  return (
    <section
      className="lf-card"
      data-testid="dream-attention-card"
      style={{
        background: 'color-mix(in srgb, var(--iris, var(--lf-link)) 7%, transparent)',
        borderColor: 'color-mix(in srgb, var(--iris, var(--lf-link)) 22%, transparent)',
      }}
    >
      <div className="lf-row lf-wrap">
        <Bell size={16} style={{ color: 'var(--iris, var(--lf-link))' }} />
        <b className="lf-grow">
          {t('本次整理需要关注', 'Needs attention')} · {items.length}
        </b>
        {noticeIds.length > 0 && (
          <Btn
            className="rp-pill"
            onClick={() => onDismissNotice?.(noticeIds)}
          >
            {t('全部标为已读', 'Mark all read')}
          </Btn>
        )}
      </div>
      <div className="lf-stack">
        {items.slice(0, 6).map((item: any) => {
          const isTodo = item.kind === 'todo'
          const isSuggestion = item.kind === 'suggestion'
          const Icon = isTodo ? CheckCircle2 : isSuggestion ? Sparkles : FolderKanban
          const tag = isTodo
            ? t('待办', 'To-do')
            : isSuggestion
              ? t('建议', 'Suggestion')
              : item.category === 'projects'
                ? t('项目', 'Project')
                : t('记忆', 'Memory')
          return (
            <Btn
              key={item.kind + ':' + item.id}
              className="lf-box lf-left"
              data-attention-kind={item.kind}
              onClick={() => {
                if (isTodo) onJumpTodo?.(item)
                else if (isSuggestion) onJumpSuggestion?.(item)
                else onJumpMemory?.(item)
              }}
            >
              <Icon size={15} style={{ color: 'var(--iris, var(--lf-link))', flexShrink: 0 }} />
              <div className="lf-grow" style={{ minWidth: 0 }}>
                <b className="lf-ellipsis">{item.title}</b>
                <small className="lf-ellipsis">
                  {tag}
                  {item.due ? ' · ' + when(item.due, en) : item.detail ? ' · ' + item.detail : ''}
                </small>
              </div>
              <ChevronRight size={14} />
            </Btn>
          )
        })}
      </div>
    </section>
  )
}

function DreamAccessStatus({ state, homeScope, openSettings, openSources }: any) {
  const { t } = useLife()
  const app = useApp()
  const [codex, setCodex] = useState<any>(null)
  useEffect(() => {
    let alive = true
    const load = () => {
      call('agents.status')
        .then((rows: any[]) => {
          if (!alive || !Array.isArray(rows)) return
          setCodex(rows.find((r) => r.agent === 'codex') || null)
        })
        .catch(() => {})
    }
    load()
    const off = on('native.config', load)
    window.addEventListener('focus', load)
    return () => {
      alive = false
      off()
      window.removeEventListener('focus', load)
    }
  }, [])
  const account = codex?.account || app?.boot?.account
  const signedIn =
    typeof codex?.signedIn === 'boolean'
      ? codex.signedIn
      : typeof account?.signedIn === 'boolean'
        ? account.signedIn
        : null
  const codexReady =
    signedIn === true ||
    !!codex?.hasKey ||
    !!codex?.installed ||
    !!codex?.simulated
  const codexLabel =
    signedIn === false
      ? t('Codex 未登录', 'Codex sign-in required')
      : codex?.hasKey
        ? t('Codex · Responses API 已配置', 'Codex · Responses API ready')
        : signedIn === true
          ? t('Codex 已登录', 'Codex signed in') + (account?.plan ? ' · ' + account.plan : '')
          : codex?.simulated
            ? t('Codex · 沙盒模拟就绪', 'Codex · Sandbox ready')
            : codex?.installed
              ? t('Codex 本机已就绪', 'Codex local ready')
              : codex === null
                ? t('正在检查 Codex 状态…', 'Checking Codex…')
                : t('未检测到 Codex CLI', 'Codex CLI unavailable')
  const fullAccess = homeScope === 'all'
  return (
    <section
      className="lf-card lf-row lf-wrap"
      data-testid="dream-codex-status"
      style={{ padding: '12px 16px', gap: 10 }}
    >
      <ShieldCheck
        size={16}
        style={{ color: codexReady && fullAccess ? 'var(--mint, #3cb7a4)' : '#efa356', flexShrink: 0 }}
      />
      <div className="lf-grow" style={{ minWidth: 160 }}>
        <b>{codexLabel}</b>
        <small>
          {fullAccess
            ? t('记忆权限：完全访问', 'Memory access: Full')
            : t('记忆权限受限（自动整理需完全访问）', 'Restricted access (Full access required for Dreaming)')}
          {' · '}
          {state.authorized
            ? t(
                `已授权 ${state.sources?.length || 0} 个来源 · 21:30 归纳 / 22:00 复盘`,
                `${state.sources?.length || 0} sources authorized · 21:30 consolidate / 22:00 review`,
              )
            : t('尚未完成首次授权', 'First authorization pending')}
        </small>
      </div>
      {(!codexReady || !fullAccess) && openSettings && (
        <Btn className="rp-pill" onClick={openSettings}>
          {t('检查接入设置', 'Check setup')}
        </Btn>
      )}
      {state.authorized && openSources && (
        <Btn className="rp-pill" onClick={openSources}>
          {t('来源权限', 'Sources')}
        </Btn>
      )}
    </section>
  )
}

function DreamBackupsPanel({ backups, active, onUndo }: any) {
  const { t, en } = useLife()
  const [busyId, setBusyId] = useState('')
  const items = backups?.items || []
  if (!items.length) return null
  const stageText = (s: string) =>
    ({
      daily: t('21:30 日间整理', '21:30 Daily consolidation'),
      weekly: t('周度整理', 'Weekly consolidation'),
      monthly: t('月度整理', 'Monthly consolidation'),
      increment: t('增量整理', 'Incremental merge'),
      audit: t('复核去重', 'Audit merge'),
    })[s] || s
  return (
    <section className="lf-card lf-stack" data-testid="dream-backups">
      <div className="lf-row lf-wrap">
        <RotateCcw size={15} style={{ color: 'var(--iris, var(--lf-link))' }} />
        <b className="lf-grow">
          {t('合并撤销', 'Restore Merge')} · {items.length}
        </b>
        <small>
          {t('仅保留最近 20 次自动合并快照，手动与置顶卡片默认受保护', 'Keeps the latest 20 automatic merge snapshots; manual & pinned cards stay protected')}
        </small>
      </div>
      <div className="lf-stack">
        {items.map((b: any) => (
          <div key={b.id} className="lf-box lf-row lf-wrap" data-backup-id={b.id}>
            <div className="lf-grow" style={{ minWidth: 180 }}>
              <b>
                {stageText(b.stage)} · {b.targetTitle || t('记忆合并', 'Memory merge')}
              </b>
              <small>
                {when(b.createdAt, en)}
                {b.sourceTitles?.length
                  ? ' · ' + t('合并来源：', 'Merged: ') + b.sourceTitles.join('、')
                  : ''}
                {b.reason ? ' · ' + b.reason : ''}
              </small>
            </div>
            {b.restoredAt ? (
              <small data-backup-restored="true">
                {t('已撤销', 'Restored')} · {when(b.restoredAt, en)}
              </small>
            ) : (
              <Btn
                icon={RotateCcw}
                className="rp-pill"
                disabled={active || !b.canRestore || busyId === b.id}
                title={
                  !b.canRestore
                    ? t('合并后记录已被手动修改，无法安全撤销', 'Cannot safely undo after subsequent manual edits')
                    : t('恢复合并前的记忆卡片并撤销本次合并', 'Restore pre-merge cards and revert this merge')
                }
                onClick={async () => {
                  setBusyId(b.id)
                  try {
                    await onUndo(b.id)
                  } finally {
                    setBusyId('')
                  }
                }}
              >
                {busyId === b.id ? t('正在恢复…', 'Restoring…') : t('撤销合并', 'Restore merge')}
              </Btn>
            )}
          </div>
        ))}
      </div>
    </section>
  )
}

function DreamSummary({
  data,
  day,
  today,
  openDay,
  openReview,
  previewReview,
  unread,
  openMessages,
}: any) {
  const { t, en } = useLife()
  const [expanded, expand] = useState(false)
  const moments = data?.moments || []
  const text =
    moments[0]?.detail ||
    moments[0]?.title ||
    (data?.total
      ? t(
          '资料已收录，可在时间线查看整理出的关键节点。',
          'Records have been indexed. See Timeline for highlights.',
        )
      : data
        ? t('这一天还没有整理记录。', 'No events have been organized for this day.')
        : t('正在读取…', 'Loading…'))
  const stats = [
    [data?.total, t('条记录', 'events')],
    [data?.sourceCount, t('个来源', 'sources')],
    [data?.moments?.length, t('个节点', 'moments')],
  ]
  const dailyReview = data?.dailyReview
  return (
    <>
      <section className="lf-card dp-summary">
        <div className="dp-summary-top">
          <div>
            <h2>{today ? t('今日脉络', 'Today at a glance') : t('当日脉络', 'Day at a glance')}</h2>
            <p className={!expanded ? 'dp-clamp' : ''}>{text}</p>
            {text.length > (en ? 170 : 65) && (
              <Btn className="rp-text" onClick={() => expand(!expanded)}>
                {expanded ? t('收起', 'Less') : t('展开', 'Read more')}
              </Btn>
            )}
          </div>
          {data?.total > 0 && <DreamChart hours={data.hours} />}
        </div>
        <div className="lf-row lf-wrap dp-metrics">
          {stats.map(([value, label]) => (
            <div key={label}>
              <b>{value?.toLocaleString() ?? '—'}</b>
              <small>{label}</small>
            </div>
          ))}
          <span className="lf-grow" />
          <Btn className="rp-pill" onClick={openDay}>
            <ArrowRight size={14} />
            {t('查看时间线', 'Timeline')}
          </Btn>
        </div>
      </section>
      <section className="lf-card" data-testid="dream-daily-review-preview">
        <div className="lf-row lf-wrap">
          <Sunrise size={16} style={{ color: 'var(--iris, var(--lf-link))' }} />
          <h2 className="lf-grow">{t('每日复盘预览', 'Daily review preview')}</h2>
          {dailyReview && (
            <Btn className="rp-text" onClick={() => previewReview?.(dailyReview)}>
              {t('快速预览', 'Quick preview')}
            </Btn>
          )}
          <Btn className="rp-pill" onClick={openReview}>
            {dailyReview ? t('阅读全文', 'Read full review') : t('前往复盘', 'Open review')}
          </Btn>
        </div>
        {dailyReview ? (
          <>
            <p className="dp-clamp" style={{ margin: 0, color: 'var(--muted)' }}>
              {dailyReview.excerpt || dailyReview.summary}
            </p>
            <small>
              {day} · {t('第 ', 'v')}
              {dailyReview.version}
              {t(' 版', '')} · {when(dailyReview.updated, en)}
            </small>
          </>
        ) : (
          <small>
            {t(
              '今日 21:30 自动归纳记忆，22:00 生成每日复盘；也可随时在复盘页手动生成。',
              'Automatic consolidation runs at 21:30 and Daily Review at 22:00, or generate one anytime in Review.',
            )}
          </small>
        )}
      </section>
      <div className="dp-grid">
        <section className="lf-card dp-moments">
          <div className="lf-row">
            <h2>{t('关键节点', 'Key moments')}</h2>
            <span className="lf-grow" />
            {moments.length > 4 && (
              <Btn className="rp-text" onClick={openDay}>
                {t('查看全部', 'See all')}
              </Btn>
            )}
          </div>
          {!moments.length && (
            <p className="dp-quiet">
              <Clock3 size={14} />
              {data
                ? t(
                    '暂无关键节点。整理后，最近发生的事会排在最前面。',
                    'No key moments yet. Recent events will appear first.',
                  )
                : t('正在读取…', 'Loading…')}
            </p>
          )}
          {moments.slice(0, 4).map((r: any, i: number) => (
            <Btn key={i} className="dp-moment" onClick={openDay}>
              <time>{deskClock(r.at)}</time>
              <i />
              <div>
                <b className="lf-excerpt">{r.title}</b>
                {r.detail && <small className="lf-excerpt">{r.detail}</small>}
              </div>
            </Btn>
          ))}
        </section>
        <aside>
          {!!unread && (
            <Btn className="dp-attention" onClick={openMessages}>
              <MessageCircle size={15} />
              {t('待回应', 'For you')}
              <span className="lf-grow" />
              {unread}
              <ChevronRight size={14} />
            </Btn>
          )}
          <section className="lf-card dp-library">
            <h2>{t('记忆库', 'Memory')}</h2>
            {typeInfo(t).map(({ id, name, icon: Icon, color }) => (
              <Btn key={id} onClick={() => navigate('memory', { sidebarTopic: id })}>
                <span
                  className="mp-cat-badge"
                  style={{ '--badge-color': color } as React.CSSProperties}
                  aria-hidden="true"
                >
                  <Icon size={12} strokeWidth={2.3} />
                </span>
                {name}
                <span className="lf-grow" />
                <small>{data?.categories?.[id]?.toLocaleString() ?? '—'}</small>
                <ChevronRight size={12} />
              </Btn>
            ))}
          </section>
        </aside>
      </div>
    </>
  )
}
function DreamTimeline({ day, items, allDays, toggle, inspect, authorized, raw, mode }: any) {
  const { t, en, version, refresh, visible, dirty } = useLife()
  const [text, query] = useState('')
  const [source, choose] = useState('')
  const [offset, jump] = useState(0)
  const [id, open] = useState('')
  const [serial, reset] = useState(0)
  const needle = useDeferredValue(text.trim().toLocaleLowerCase())
  // Drop original text before re-fetching a changed grant. Do not use
  // event.list as a fallback: it does not enforce this Dreaming selection.
  const payload = { day, source, offset, limit: 30, query: needle }
  const key = JSON.stringify([payload, version, serial])
  const [loaded, store] = useState<any>()
  const [full, detail] = useState<any>()
  useEffect(() => {
    if (!id || !raw || !authorized) {
      detail(undefined)
      return
    }
    let current = true
    rpc('dream.records', { day, id })
      .then((record) => {
        if (current) detail({ key, id, record: record.items.find((item) => item.id === id) })
      })
      .catch(() => {
        if (current) detail({ key, id })
      })
    return () => {
      current = false
    }
  }, [key, id, authorized, raw])
  useEffect(() => {
    if (!raw || !authorized) {
      store(undefined)
      return
    }
    let current = true
    const timer = window.setTimeout(
      () => {
        rpc('dream.records', payload)
          .then((batch) => {
            if (!current) return
            if (!visible.current) {
              dirty.current = true
              return
            }
            if (offset >= batch.total && offset) {
              jump(0)
              return
            }
            store({ key, batch })
          })
          .catch(() => {
            if (current) store({ key, error: true })
          })
      },
      text ? 120 : 0,
    )
    return () => {
      current = false
      window.clearTimeout(timer)
    }
  }, [raw, authorized, key])
  useEffect(() => {
    if (!raw) return
    const check = () => {
      if (visible.current) reset((n) => n + 1)
    }
    window.addEventListener('focus', check)
    return () => window.removeEventListener('focus', check)
  }, [raw])
  const value = loaded?.key === key && authorized ? loaded : null
  const result = value?.batch
  const highlights = useMemo(
    () =>
      needle
        ? items.filter(
            (m) => m && [m.title, m.detail, m.text].join('\n').toLocaleLowerCase().includes(needle),
          )
        : items,
    [items, needle],
  )
  const rows = raw ? result?.items || [] : highlights
  const clear = () => {
    query('')
    choose('')
    jump(0)
    open('')
  }
  const loadedDetail = full?.key === key && full?.id === id
  const x = loadedDetail && authorized && full?.record
  return (
    <>
      <div className="lf-row lf-wrap dp-filter">
        <Seg
          options={[
            [false, t('整理事件', 'Highlights')],
            [true, t('原始记录', 'Source records')],
          ]}
          value={raw}
          select={(v) => {
            clear()
            mode(v)
          }}
        />
        {!raw && (
          <Btn className="rp-pill" aria-pressed={allDays} onClick={() => toggle(!allDays)}>
            {t('所有日期', 'All dates')}
          </Btn>
        )}
        <small>{raw ? (result?.total ?? '…') : rows.length}</small>
        <span className="lf-grow" />
        <label>
          <Search size={14} />
          <input
            type="search"
            aria-label={t('搜索时间线', 'Search timeline')}
            maxLength={500}
            value={text}
            placeholder={raw ? t('搜索当天内容', 'Search this day') : t('搜索时间线', 'Search timeline')}
            onChange={(e) => {
              query(e.target.value)
              jump(0)
            }}
          />
        </label>
        {raw && (
          <>
            <select
              aria-label={t('来源', 'Source')}
              value={source}
              onChange={(e) => {
                choose(e.target.value)
                jump(0)
              }}
            >
              <option value="">{t('全部来源', 'All sources')}</option>
              {[...new Set<string>([...(result?.sources || []), ...(source ? [source] : [])])].map((k) => (
                <option key={k} value={k}>
                  {signalName(k, t)}
                </option>
              ))}
            </select>
            <Btn
              icon={RefreshCw}
              className="rp-icon"
              label={t('刷新', 'Refresh')}
              onClick={() => {
                jump(0)
                refresh()
              }}
            />
          </>
        )}
      </div>
      {raw && result?.total > 30 && (
        <div className="lf-row dp-pager">
          <Btn
            icon={ChevronLeft}
            label={t('上一页', 'Previous page')}
            disabled={!offset}
            onClick={() => jump((n) => Math.max(0, n - 30))}
          />
          <small>
            {offset + 1}–{offset + rows.length} / {result.total}
          </small>
          <Btn
            icon={ChevronRight}
            label={t('下一页', 'Next page')}
            disabled={offset + rows.length >= result.total}
            onClick={() => jump((n) => n + 30)}
          />
        </div>
      )}
      {raw && !authorized ? (
        <Empty icon={LockKeyhole}>{t('请先选择整理来源。', 'Select Dreaming sources first.')}</Empty>
      ) : raw && !value ? (
        <small role="status">{t('正在读取当天记录…', 'Loading this day…')}</small>
      ) : value?.error ? (
        <div role="alert">{t('读取失败，请刷新重试。', 'Could not read this day. Refresh to retry.')}</div>
      ) : (
        !rows.length && (
          <Empty icon={Clock3}>
            {needle || source ? (
              <>
                <span>{t('没有匹配的事件', 'No matching events')}</span>
                <Btn className="lf-link" onClick={clear}>
                  {t('清除筛选', 'Clear filters')}
                </Btn>
              </>
            ) : raw ? (
              t('这一天没有可读取的记录', 'No available records for this day')
            ) : (
              t('暂无时间线', 'No timeline yet')
            )}
          </Empty>
        )
      )}
      <div className="dp-timeline">
        <Pages
          key={String(raw) + needle + source + offset}
          items={rows}
          limit={30}
          render={(r: any, i: number) => (
            <article key={r.id || i}>
              <time>
                {allDays && !raw ? when(r.at, en, false) : ''} <b>{deskClock(r.at)}</b>
              </time>
              <div className="lf-card">
                {raw ? (
                  <Btn className="daily-record" onClick={() => open(r.id)}>
                    <b>{r.title || signalName(r.source, t)}</b>
                    <span className="lf-excerpt">{r.body}</span>
                    <small>
                      {signalName(r.source, t)}
                      {r.mine === true ? ' · ' + t('我', 'Me') : ''}
                    </small>
                  </Btn>
                ) : (
                  <>
                    <div className="lf-row">
                      <b className="lf-grow">{r.title}</b>
                      {!!r.refs?.length && (
                        <Btn className="rp-pill" icon={Link} onClick={() => inspect(r.refs)}>
                          {t('来源', 'Sources')}
                        </Btn>
                      )}
                    </div>
                    {(r.text || r.detail) && <Rich text={r.text || r.detail} />}
                  </>
                )}
              </div>
            </article>
          )}
        />
      </div>
      {raw && id && (
        <Modal title={t('事件与来源', 'Event and sources')} close={() => open('')}>
          <div className="lf-stack daily-record-detail">
            {x ? (
              <>
                <small>
                  {signalName(x.source, t)} · {when(x.at, en)}
                  {x.mine === true ? ' · ' + t('我', 'Me') : ''}
                </small>
                <b>{x.title}</b>
                <div className="lf-pre">{x.body}</div>
              </>
            ) : !loadedDetail && authorized ? (
              <small role="status">{t('正在读取…', 'Loading…')}</small>
            ) : (
              <small>
                {t('原始记录不可用，请核对整理来源。', 'Record unavailable. Check your Dreaming sources.')}
              </small>
            )}
          </div>
        </Modal>
      )}
    </>
  )
}

function parseDreamInitial(initial: any) {
  const raw = initial?.target ?? initial
  if (typeof raw === 'string') return { tab: raw }
  if (raw && typeof raw === 'object') {
    const noticeId = typeof raw.noticeId === 'string' ? raw.noticeId : undefined
    const featuredTodo = typeof raw.featuredTodo === 'string' ? raw.featuredTodo : undefined
    const suggestion = typeof raw.suggestion === 'string' ? raw.suggestion : undefined
    const tab =
      typeof raw.tab === 'string'
        ? raw.tab
        : noticeId || featuredTodo || suggestion
          ? 'messages'
          : undefined
    return { tab, noticeId, featuredTodo, suggestion }
  }
  return {}
}
function DreamAttentionDetailModal({ notice, featuredTodo, close }: any) {
  const { t, en } = useLife()
  const send = useSend()
  const todoData = useData('todo.list', all)
  const todoMap = useMemo(
    () => new Map<string, any>((todoData?.items || []).map((item: any) => [item.id, item])),
    [todoData],
  )
  const taskIds = useMemo(() => {
    const ids = (notice?.tasks || []).map((entry: any) => entry.task).filter(Boolean)
    if (featuredTodo && !ids.includes(featuredTodo)) return [featuredTodo, ...ids]
    return ids
  }, [notice, featuredTodo])
  const featured = featuredTodo ? taskIds.filter((id: string) => id === featuredTodo) : []
  const others = taskIds.filter((id: string) => id !== featuredTodo)
  const renderTask = (todoId: string, isFeatured: boolean) => {
    const item = todoMap.get(todoId)
    if (!item) {
      return (
        <small key={todoId}>{t('此待办已移除', 'This to-do has been removed')}</small>
      )
    }
    return (
      <Btn
        key={todoId}
        className="lf-row dp-attention-todo"
        data-featured={isFeatured || undefined}
        onClick={() => {
          close()
          navigate('todos', { editTodoID: item.id })
        }}
      >
        {item.finished ? (
          <CheckCircle2 size={16} className="lf-mint" />
        ) : item.priority >= 4 ? (
          <Flag size={15} className="daily-important" />
        ) : (
          <Circle size={15} />
        )}
        <div className="lf-grow">
          <b className={item.finished ? 'lf-strike' : ''}>{item.text}</b>
          {item.due && <small>{when(item.due, en)}</small>}
        </div>
        <ChevronRight size={14} />
      </Btn>
    )
  }
  return (
    <Modal
      title={t('本次整理需要关注', 'Needs attention')}
      close={close}
      foot={
        notice?.id && !notice.read ? (
          <Btn
            onClick={() => send('dream.read', { id: notice.id }, close)}
          >
            {t('标为已读', 'Mark read')}
          </Btn>
        ) : null
      }
    >
      <small className="rp-sheet">{when(notice.at, en)}</small>
      {!!featured.length && (
        <div className="lf-stack">
          <strong>{t('本条提醒', 'This reminder')}</strong>
          {featured.map((id: string) => renderTask(id, true))}
        </div>
      )}
      {!!others.length && (
        <div className="lf-stack">
          <strong>{t('需要跟进的待办', 'To-dos to follow up')}</strong>
          {others.map((id: string) => renderTask(id, false))}
        </div>
      )}
    </Modal>
  )
}
function hasMessageDeepLink(parsed: ReturnType<typeof parseDreamInitial>) {
  return Boolean(
    parsed.featuredTodo ||
      parsed.suggestion ||
      (parsed.noticeId && (!parsed.tab || parsed.tab === 'messages')),
  )
}
function DreamMessages({ list, loaded, fresh, fetchedNonce, inspect, deepLink, clearDeepLink }: any) {
  const { t, en } = useLife()
  const send = useSend()
  const [needle, query] = useState('')
  const [unread, filter] = useState(false)
  const [reply, answer] = useState('')
  const [text, write] = useState('')
  const [attentionDetail, setAttentionDetail] = useState<{ notice: any; featuredTodo?: string } | null>(null)
  const [focusedId, setFocusedId] = useState('')
  const term = useDeferredValue(needle.trim().toLocaleLowerCase())
  const current = list.find((r: any) => r.id === reply)
  useEffect(() => {
    if (!deepLink || !loaded) return
    const target =
      (deepLink.suggestion && list.find((r: any) => r.id === deepLink.suggestion)) ||
      (deepLink.noticeId &&
        list.find((r: any) => r.id === deepLink.noticeId || r.deliveryId === deepLink.noticeId)) ||
      (deepLink.featuredTodo &&
        list.find(
          (r: any) =>
            r.type === 'attention' && r.tasks?.some((entry: any) => entry.task === deepLink.featuredTodo),
        ))
    if (target) {
      filter(false)
      query('')
      setFocusedId(target.id)
      if (target.type === 'attention' || deepLink.featuredTodo) {
        setAttentionDetail({ notice: target, featuredTodo: deepLink.featuredTodo })
      }
      if (target.id && !target.read) void send('dream.read', { id: target.id })
      clearDeepLink?.()
      return
    }
    // Wait until a fresh dream.messages fetch initiated AFTER deepLink arrived completes
    // before treating noticeId/suggestion as expired!
    if (!fresh || (deepLink.seq != null && fetchedNonce < deepLink.seq)) return
    if (deepLink.featuredTodo) {
      clearDeepLink?.()
      navigate('todos', { editTodoID: deepLink.featuredTodo })
    } else {
      clearDeepLink?.()
      toast(t('这条提醒已过期，已打开整理消息。', 'That reminder has expired. Showing the Dreaming inbox.'))
    }
  }, [deepLink, loaded, fresh, fetchedNonce, list])
  useEffect(() => {
    if (!focusedId) return
    const el = document.querySelector(`[data-notice-id="${CSS.escape(focusedId)}"]`)
    el?.scrollIntoView({ behavior: 'smooth', block: 'center' })
  }, [focusedId, list.length])
  const rows = list.filter(
    (r: any) =>
      (!unread || !r.read) &&
      (!term || [r.title, r.text, r.detail, r.response].join('\n').toLocaleLowerCase().includes(term)),
  )
  const close = () => {
    answer('')
    write('')
  }
  return (
    <>
      <div className="lf-row lf-wrap dp-filter">
        <Btn className="rp-pill" aria-pressed={unread} onClick={() => filter(!unread)}>
          {t('只看未读', 'Unread only')}
        </Btn>
        <span className="lf-grow" />
        <label>
          <Search size={14} />
          <input
            type="search"
            aria-label={t('搜索消息', 'Search messages')}
            value={needle}
            placeholder={t('搜索消息', 'Search messages')}
            onChange={(e) => query(e.target.value)}
          />
        </label>
      </div>
      {!rows.length && (
        <Empty icon={MessageCircle}>
          {term || unread ? (
            <>
              <span>{t('没有符合条件的消息', 'No matching messages')}</span>
              <Btn
                className="lf-link"
                onClick={() => {
                  query('')
                  filter(false)
                }}
              >
                {t('清除筛选', 'Clear filters')}
              </Btn>
            </>
          ) : (
            t('暂无消息', 'No messages yet')
          )}
        </Empty>
      )}
      <Pages
        key={String(unread) + term}
        items={rows}
        render={(r: any, i: number) => (
          <article
            className="lf-card dp-message"
            data-read={!!r.read}
            data-focused={focusedId && r.id === focusedId ? 'true' : undefined}
            data-notice-id={r.id || undefined}
            key={r.id || i}
          >
            <div className="lf-row lf-wrap">
              <MessageCircle size={16} />
              <b>{r.title}</b>
              <small>{when(r.at, en)}</small>
              <span className="lf-grow" />
              {!!r.refs?.length && (
                <Btn icon={Link} onClick={() => inspect(r.refs)}>
                  {t('来源', 'Sources')}
                </Btn>
              )}
              {r.id && !r.read && (
                <Btn className="lf-link rp-pill" onClick={() => send('dream.read', { id: r.id })}>
                  {t('标为已读', 'Mark read')}
                </Btn>
              )}
            </div>
            <Rich text={r.text || r.detail || ''} />
            {r.response && (
              <p className="daily-response lf-pre">
                {t('我的答复', 'My answer')} · {r.response}
              </p>
            )}
            {r.id && (
              <div className="lf-row lf-wrap">
                {!r.read && (
                  <Btn className="rp-pill" onClick={() => answer(r.id)}>
                    {t('回复', 'Reply')}
                  </Btn>
                )}
                {r.type === 'attention' && r.tasks?.length > 0 && (
                  <>
                    <Btn
                      className="rp-pill"
                      onClick={() => setAttentionDetail({ notice: r, featuredTodo: r.tasks[0]?.task })}
                    >
                      {t('查看详情', 'View details')}
                    </Btn>
                    <Btn
                      className="rp-pill"
                      onClick={() =>
                        r.tasks.length === 1 && r.tasks[0]?.task
                          ? navigate('todos', { editTodoID: r.tasks[0].task })
                          : navigate('todos')
                      }
                    >
                      {t('查看待办', 'Open to-dos')}
                    </Btn>
                  </>
                )}
                <Btn
                  className="rp-pill"
                  icon={Send}
                  onClick={() => {
                    if (!r.read) send('dream.read', { id: r.id })
                    navigate('chat', r.text || r.detail || r.title)
                  }}
                >
                  {t('与 Jarvis 讨论', 'Discuss with Jarvis')}
                </Btn>
              </div>
            )}
          </article>
        )}
      />
      {attentionDetail && (
        <DreamAttentionDetailModal
          notice={attentionDetail.notice}
          featuredTodo={attentionDetail.featuredTodo}
          close={() => setAttentionDetail(null)}
        />
      )}
      {reply && (
        <Modal
          title={t('回复', 'Reply')}
          close={close}
          disabled={!current || current.read || !text.trim()}
          save={t('保存并打开草稿', 'Save and open draft')}
          submit={async () => {
            const response = text.trim()
            if (!current || current.read || !response) return
            await send('dream.read', { id: reply, response }, () => {
              close()
              navigate(
                'chat',
                t(
                  '关于此前的提醒「' +
                    current.title +
                    '」，我的答复是「' +
                    response +
                    '」。请核对相关信息并按我的答复更新。',
                  'My answer to the reminder “' +
                    current.title +
                    '” is “' +
                    response +
                    '”. Check the relevant information and update accordingly.',
                ),
              )
            })
          }}
        >
          {current && !current.read ? (
            <>
              <b>{current.title}</b>
              <p className="lf-pre">{current.text || current.detail}</p>
            </>
          ) : (
            <p role="alert">{t('消息已变化，请返回查看。', 'The message changed. Return to the list.')}</p>
          )}
          <textarea
            rows={4}
            data-initial-focus=""
            maxLength={4000}
            value={text}
            onChange={(e) => write(e.target.value)}
            placeholder={t('告诉 Jarvis 你的决定', 'Your answer')}
          />
          <small>
            {t(
              '将答复保存在消息中，并在新对话里打开草稿，核对后再发送。',
              'The answer will be saved here and opened in a new chat draft. Review it before sending.',
            )}
          </small>
        </Modal>
      )}
    </>
  )
}

function Dream({ initial, visible, dirty }: any) {
  const { t, en } = useLife(),
    send = useSend()
  const app = useApp()
  const homeScope = useHomeScope()
  const unauthenticated = app?.boot?.account?.signedIn === false
  const parsedInitial = useMemo(() => parseDreamInitial(initial), [initial])
  const initialHasDeepLink = hasMessageDeepLink(parsedInitial)
  const deepLinkSeqRef = useRef(initialHasDeepLink ? 1 : 0)
  const lastInitialRef = useRef(initial)
  const [messagesNonce, setMessagesNonce] = useState(initialHasDeepLink ? 1 : 0)
  const state = useData('dream.state'),
    [tab, select] = useState(
      initialHasDeepLink
        ? 'messages'
        : ['overview', 'messages', 'runs', 'timeline'].includes(parsedInitial.tab || '')
          ? parsedInitial.tab!
          : 'overview',
    ),
    [deepLink, setDeepLink] = useState<{
      seq: number
      noticeId?: string
      featuredTodo?: string
      suggestion?: string
    } | null>(
      initialHasDeepLink
        ? {
            seq: 1,
            noticeId: parsedInitial.noticeId,
            featuredTodo: parsedInitial.featuredTodo,
            suggestion: parsedInitial.suggestion,
          }
        : null,
    ),
    [modal, show] = useState(''),
    [ids, refs] = useState<string[]>(),
    [live, publish] = useState<any>()
  const snapshot = useRef(state)
  useLayoutEffect(() => {
    snapshot.current = state
  }, [state])
  useEffect(() => {
    // Coalesce scan bursts without delaying the final completion event.
    let frame = 0,
      latest: any
    const off = on('life.dream', (value) => {
      latest = value
      if (!visible.current) dirty.current = true
      if (!value) {
        cancelAnimationFrame(frame)
        frame = 0
        publish(undefined)
      } else if (visible.current && !frame) {
        frame = requestAnimationFrame(() => {
          frame = 0
          if (visible.current) publish({ snapshot: snapshot.current, value: latest })
        })
      }
    })
    return () => {
      cancelAnimationFrame(frame)
      off()
    }
  }, [visible, dirty])
  useEffect(() => {
    if (lastInitialRef.current === initial) return
    lastInitialRef.current = initial
    const parsed = parseDreamInitial(initial)
    if (hasMessageDeepLink(parsed)) {
      const seq = ++deepLinkSeqRef.current
      setMessagesNonce(seq)
      select('messages')
      setDeepLink({
        seq,
        noticeId: parsed.noticeId,
        featuredTodo: parsed.featuredTodo,
        suggestion: parsed.suggestion,
      })
    } else if (parsed.tab && ['overview', 'timeline', 'messages', 'runs'].includes(parsed.tab)) {
      setDeepLink(null)
      select(parsed.tab)
    }
  }, [initial])
  const [runPage, setRunPage] = useState(0),
    [failurePage, setFailurePage] = useState(0),
    [failureOpen, setFailureOpen] = useState(false)
  const failed = useData(tab === 'runs' ? 'dream.history' : null, {
    failed: true,
    limit: 20,
    offset: failurePage,
  })
  const history = useData(tab === 'runs' || tab === 'overview' ? 'dream.history' : null, {
    limit: tab === 'runs' ? 20 : 3,
    offset: tab === 'runs' ? runPage : 0,
  })
  const backups = useData(tab === 'runs' || tab === 'timeline' || tab === 'overview' ? 'dream.backups' : null)
  const [reviewPreview, setReviewPreview] = useState<any>(null)
  const runs = history?.items || [],
    attempts = failed?.items || []
  const { day, today, select: pick } = useDeskDate()
  const [allDays, setAllDays] = useState(false)
  const [raw, setRaw] = useState(false)
  const daily = useData(
    tab === 'overview' || (tab === 'timeline' && !allDays && !raw) ? 'dream.overview' : null,
    {
      day,
    },
  )
  const contentState = useDataState(
    tab === 'messages' ? 'dream.messages' : tab === 'timeline' && allDays && !raw ? 'dream.moments' : null,
    {},
    tab === 'messages' ? messagesNonce : 0,
  )
  const content = contentState.data
  const list = Array.isArray(content) ? content : []
  if (!state)
    return (
      <div className="lf-shell">
        <h1>Dreaming</h1>
      </div>
    )
  const progress = live?.snapshot === state ? live.value : state.progress,
    active = !!progress || state.running
  const names: any = stages(t)
  const labels = {
    ...names,
    scan: t('来源索引', 'Source indexing'),
    initial: t('基础稿', 'Draft'),
    audit: t('复核与去重', 'Review and merge'),
  }
  const checkpoint = progress?.checkpoint || state.resume?.checkpoint
  const waiting = !!(state.retry?.next && state.auto !== false && !state.paused)
  const pending = state.resume || state.pending
  const title = state.paused
    ? t('已暂停', 'Paused')
    : active
      ? names[progress?.stage] || t('正在整理', 'Working')
      : state.retry
        ? waiting
          ? t('等待自动接续', 'Scheduled to resume')
          : t('需要处理', 'Needs attention')
        : pending
          ? t('等待接续', 'Waiting to resume')
          : homeScope !== 'all'
            ? t('需要完全访问', 'Full access required')
            : unauthenticated
              ? t('等待登录', 'Sign in')
              : state.cursor
                ? t('已就绪', 'Ready')
                : t('等待首次整理', 'Ready for First Dreaming')
  const showWarn = !state.paused && (!!state.retry || unauthenticated || homeScope !== 'all')
  const close = () => show('')
  return (
    <div className="lf-shell rp dp">
      <header className="lf-row lf-wrap dp-header">
        <MoonStar size={21} className="dp-moon" />
        <h1>Dreaming</h1>
        <small className="lf-status">
          {active ? (
            <RefreshCw size={12} className="lf-spin" />
          ) : showWarn ? (
            <TriangleAlert size={14} className="lf-warn" aria-hidden="true" />
          ) : null}
          <span>{title}</span>
        </small>
        <span className="lf-grow" />
        {state.next &&
          !state.paused &&
          state.auto !== false &&
          state.authorized &&
          !active &&
          !state.retry && <DreamNext at={state.next} />}
        <div className="lf-row dp-actions">
          <Btn
            icon={Sparkles}
            className="rp-pill"
            data-testid="life-dream-start"
            disabled={state.paused || active}
            onClick={() => (state.authorized ? send('dream.run') : show('first'))}
          >
            {active
              ? t('整理中', 'Running')
              : pending || state.retry
                ? t('重新接续', 'Resume')
                : t('开始整理', 'Start Dreaming')}
          </Btn>
          {state.authorized && (
            <Btn
              className="rp-icon"
              icon={state.paused ? Play : Pause}
              label={state.paused ? t('继续', 'Resume') : t('暂停', 'Pause')}
              onClick={() => send('dream.pause', { paused: !state.paused })}
            />
          )}
          <Btn className="rp-icon" icon={Info} label={t('详情', 'Details')} onClick={() => show('info')} />
          <Btn
            className="rp-icon"
            data-tour="dream-settings"
            icon={Settings2}
            label={t('整理设置', 'Dreaming settings')}
            onClick={() => show('settings')}
          />
        </div>
      </header>
      <div className="lf-row lf-wrap dp-nav">
        <Seg
          value={tab}
          select={(key: string) => {
            setDeepLink(null)
            select(key)
            setAllDays(false)
            setRaw(false)
          }}
          options={[
            ['overview', t('概览', 'Overview')],
            ['timeline', t('时间线', 'Timeline')],
            ['messages', t('消息', 'Messages'), state.unread ? '· ' + state.unread : null],
            ['runs', t('运行记录', 'Run history')],
          ]}
        />
        <span className="lf-grow" />
        {(tab === 'overview' || tab === 'timeline') && (
          <div className="lf-row dp-date">
            {day !== today && (
              <Btn
                className="rp-text"
                onClick={() => {
                  pick(today)
                  setAllDays(false)
                }}
              >
                {t('今天', 'Today')}
              </Btn>
            )}
            <DreamDate
              day={day}
              today={today}
              change={(value: string) => {
                pick(value)
                setAllDays(false)
              }}
            />
            <Btn
              className="rp-pill"
              label={t('查看复盘', 'Open review')}
              icon={FileText}
              onClick={() => navigate('review', day)}
            >
              {t('复盘', 'Review')}
            </Btn>
          </div>
        )}
        {tab === 'messages' && (
          <small>
            {state.unread || 0} {t('条待回应', 'unanswered')}
          </small>
        )}
        {tab === 'runs' && state.cursor && (
          <small>
            {t('上次整理', 'Last run')} · {when(state.cursor, en)}
          </small>
        )}
      </div>
      <div className="rp-scroll dp-scroll" key={tab + (tab === 'overview' || tab === 'timeline' ? day : '')}>
        {state.retry && !active && !state.paused && (
          <div className="lf-warn lf-row lf-wrap dp-alert">
            <CircleAlert size={17} />
            <span>
              {hint(state.retry.code, t)}{' '}
              {waiting
                ? t('下次重试 ', 'Retry at ') + when(state.retry.next, en)
                : t('自动重试已停止，原资料仍保留。', 'Automatic retry stopped. Your data is preserved.')}
            </span>
          </div>
        )}
        {tab === 'runs' && (
          <div className="lf-row lf-wrap daily-totals">
            <History size={15} />
            <b>
              {t('已完成', 'Completed')} · {history?.total ?? '…'}
            </b>
            <span className="lf-grow" />
            <small>
              {t('未成功', 'Unsuccessful')} · {failed?.total ?? '…'}
            </small>
          </div>
        )}
        {tab === 'overview' && (
          <>
            {(progress || checkpoint || pending) && (
              <section className="lf-card dp-progress">
                <h2>
                  {state.cursor ? t('接续进度', 'Saved progress') : t('首次 Dreaming', 'First Dreaming')}
                </h2>

                {progress && (
                  <div className="lf-stack">
                    <b>
                      {names[progress.stage]} {progress.source || ''}
                    </b>
                    <progress
                      value={progress.stage === 'scan' ? progress.scanned : undefined}
                      max={progress.available || 1}
                    />
                    <small>
                      {progress.stage === 'scan'
                        ? t('已扫描', 'Scanned') +
                          ' ' +
                          progress.scanned +
                          ' / ' +
                          (progress.available ?? '…')
                        : t('本轮索引', 'Records in this run') +
                          ' ' +
                          progress.total +
                          ' · ' +
                          t('本阶段已查阅', 'Read this phase') +
                          ' ' +
                          progress.read +
                          ' · ' +
                          t('工具调用', 'Tool calls') +
                          ' ' +
                          progress.tools}
                    </small>
                  </div>
                )}
                {checkpoint && (
                  <div className="lf-stack">
                    <small>
                      {t('已保存', 'Saved')} {checkpoint.saved} {t('张卡 · 批次', 'cards · Batches')}{' '}
                      {checkpoint.batches} · {t('累计查阅', 'Reviewed')} {checkpoint.read} ·{' '}
                      {t('复核决策', 'Decisions')} {checkpoint.decisions}
                    </small>
                    {checkpoint.next && (
                      <small>
                        {t('待核实', 'Follow-up')} · {checkpoint.next}
                      </small>
                    )}
                  </div>
                )}
                {!!state.backlog?.length && (
                  <small>
                    {t('后台待补充', 'Pending history')} · {state.backlog.length}{' '}
                    {t('天，空闲时处理', 'days, processed while idle')}
                  </small>
                )}

                {pending && !active && (
                  <Btn className="rp-pill" onClick={() => show('clear')}>
                    {state.resume ? t('放弃草稿', 'Discard draft') : t('放弃接续', 'Discard pending run')}
                  </Btn>
                )}
              </section>
            )}
            <DreamAccessStatus
              state={state}
              homeScope={homeScope}
              openSettings={() => app?.overlay?.('settings', 'agents')}
              openSources={state.authorized && !active && !pending ? () => show('sources') : undefined}
            />
            <DreamAttentionCard
              items={daily?.attention || []}
              onJumpTodo={(item: any) => navigate('todos', { editTodoID: item.id })}
              onJumpSuggestion={(item: any) => {
                const seq = ++deepLinkSeqRef.current
                setMessagesNonce(seq)
                setDeepLink({ seq, suggestion: item.id })
                select('messages')
              }}
              onJumpMemory={(item: any) => navigate('memory', item.id)}
              onDismissNotice={async (noticeIds: string[]) => {
                for (const nid of noticeIds) await send('dream.read', { id: nid })
              }}
            />
            <DreamSummary
              key={day}
              data={daily}
              day={day}
              today={today === day}
              openDay={() => {
                setDeepLink(null)
                setAllDays(false)
                setRaw(false)
                select('timeline')
              }}
              openReview={() => navigate('review', day)}
              previewReview={(rev: any) => setReviewPreview(rev)}
              unread={state.unread}
              openMessages={() => {
                setDeepLink(null)
                select('messages')
              }}
            />
            {state.authorized && (
              <div className="lf-row lf-wrap dp-running">
                <MoonStar size={16} />
                <b>
                  {state.cursor ? t('记忆整理', 'Organize memories') : t('首次 Dreaming', 'First Dreaming')}
                </b>
                {state.cursor && (
                  <small>
                    {t('上次整理', 'Last run')} · {when(state.cursor, en)}
                  </small>
                )}
                <small>
                  {state.auto === false
                    ? t('自动整理已关闭', 'Automatic Dreaming is off')
                    : t('每隔 ', 'Every ') + state.interval + t(' 分钟', ' min')}
                </small>
                <span className="lf-grow" />
                <Btn
                  className="rp-pill"
                  icon={SlidersHorizontal}
                  disabled={active || !!pending}
                  onClick={() => show('sources')}
                >
                  {t('整理来源', 'Sources')} · {state.sources.length}
                </Btn>
              </div>
            )}
            {!progress && !checkpoint && !pending && !!state.backlog?.length && (
              <small>
                {t('后台待补充', 'Pending history')} · {state.backlog.length}{' '}
                {t('天，空闲时处理', 'days, processed while idle')}
              </small>
            )}
            {runs.length > 0 && <h2>{t('最近整理', 'Recent runs')}</h2>}
          </>
        )}

        {(tab === 'overview' || tab === 'runs') && (
          <>
            {tab === 'runs' && (
              <DreamBackupsPanel
                backups={backups}
                active={active}
                onUndo={async (backupId: string) => {
                  const res = await send('dream.undoMerge', { backupId })
                  if (res?.ok) toast(t('已撤销本次合并并恢复原有记忆卡片', 'Restored pre-merge cards'))
                }}
              />
            )}
            {tab === 'runs' && attempts.length > 0 && (
              <details
                className="lf-card"
                open={failureOpen}
                onToggle={(e) => setFailureOpen(e.currentTarget.open)}
              >
                <summary>
                  {t('未成功的尝试', 'Unsuccessful attempts')} · {failed.total}
                </summary>
                <RunStepper data={failed} go={setFailurePage} t={t} />
                <Pages
                  items={attempts}
                  render={(r: any) => (
                    <div className="lf-box" key={r.id}>
                      <b>
                        {labels[r.stage]} · {when(r.at, en)}
                      </b>
                      <span>{hint(r.code, t)}</span>
                      <small>
                        {(r.elapsed / 1000).toFixed(1)}s · {t('查阅', 'Read')} {r.inputs} ·{' '}
                        {t('调用', 'Calls')} {r.calls} · {t('拒绝', 'Rejected')} {r.rejected}
                      </small>
                      {r.requested && r.requested !== r.stage && (
                        <small>{labels[r.requested] || r.requested}</small>
                      )}
                      <RunTools trace={r} t={t} />
                    </div>
                  )}
                />
              </details>
            )}
            {tab === 'runs' && <RunStepper data={history} go={setRunPage} t={t} />}
            {tab === 'runs' && history && !runs.length && (
              <Empty icon={History}>{t('还没有整理记录', 'No runs yet')}</Empty>
            )}
            <Pages
              items={runs}
              render={(r: any) => (
                <section key={r.id} className="lf-card dp-run">
                  <div className="daily-run-head">
                    <span>
                      {r.stage === 'initial'
                        ? t('首次 Dreaming', 'First Dreaming')
                        : names[r.stage] || r.stage}
                    </span>
                    {r.isPrivate && <LockKeyhole size={13} aria-label={t('私密', 'Private')} />}
                    <span className="lf-grow" />
                    {r.resumed > 0 && (
                      <small>
                        {t('已接续', 'Resumed')} · {r.resumed}
                      </small>
                    )}
                    <small>{when(r.at, en)}</small>
                    <b>
                      {r.count} {t('条来源记录', 'records')}
                    </b>
                  </div>

                  <Rich text={r.summary} />
                  {r.exploration && (
                    <small>
                      {t('逐批保存', 'Batch writes')} · {r.exploration.batches} {t('批', 'batches')} ·{' '}
                      {r.exploration.saved} {t('张卡', 'cards')} · {t('复核', 'Decisions')}{' '}
                      {r.exploration.decisions}
                    </small>
                  )}
                  <DreamRun r={r} names={labels} />
                </section>
              )}
            />
          </>
        )}

        {tab === 'timeline' && (
          <>
            <DreamBackupsPanel
              backups={backups}
              active={active}
              onUndo={async (backupId: string) => {
                const res = await send('dream.undoMerge', { backupId })
                if (res?.ok) toast(t('已撤销本次合并并恢复原有记忆卡片', 'Restored pre-merge cards'))
              }}
            />
            <DreamTimeline
              day={day}
              raw={raw}
              mode={(value: boolean) => {
                setRaw(value)
                setAllDays(false)
              }}
              authorized={state.authorized}
              key={day + String(allDays)}
              items={allDays ? list : daily?.moments || []}
              allDays={allDays}
              toggle={setAllDays}
              inspect={refs}
            />
          </>
        )}
        {tab === 'messages' && (
          <DreamMessages
            list={list}
            loaded={Array.isArray(content)}
            fresh={contentState.fresh}
            fetchedNonce={contentState.fetchedToken}
            inspect={refs}
            deepLink={deepLink}
            clearDeepLink={() => setDeepLink(null)}
          />
        )}
      </div>
      {ids && <Evidence ids={ids} close={() => refs(undefined)} />}
      {reviewPreview && (
        <Modal
          title={t('每日复盘预览', 'Daily review preview') + ' · ' + reviewPreview.day}
          close={() => setReviewPreview(null)}
          foot={
            <Btn
              className="lf-primary"
              onClick={() => {
                const targetDay = reviewPreview.day
                setReviewPreview(null)
                navigate('review', targetDay)
              }}
            >
              {t('在复盘页阅读全文', 'Open in Review')}
            </Btn>
          }
        >
          <p className="lf-pre">{reviewPreview.excerpt || reviewPreview.summary}</p>
        </Modal>
      )}
      {modal === 'info' && (
        <Modal title={t('什么是 Dreaming？', 'What is Dreaming?')} close={close}>
          <p>
            {t(
              'Jarvis 会从已选择的记录中提炼长期记忆，检查重复与过时的信息，提出待办和建议。你可以暂停，再从已保存的阶段继续。',
              'Jarvis uses selected records to organize lasting memories, review duplicates and outdated facts, and suggest tasks. You can pause and resume from a saved phase.',
            )}
          </p>
          <FirstInfo />
        </Modal>
      )}
      {modal === 'settings' && <DreamConfig state={state} close={close} />}
      {(modal === 'first' || modal === 'sources') && (
        <Sources first={modal === 'first'} state={state} close={close} />
      )}
      {modal === 'clear' && (
        <Confirm
          action={state.resume ? t('放弃草稿', 'Discard draft') : t('放弃接续', 'Discard pending run')}
          name={
            !state.resume
              ? t(
                  '放弃本次待接续的请求，已有记忆和来源不受影响。',
                  'Discard this pending request and keep existing memories and sources.',
                )
              : t(
                  '清除本次未提交的草稿，保留已有记忆和来源。',
                  'Discard only the uncommitted draft. Existing memories and sources are kept.',
                )
          }
          close={close}
          onConfirm={() => send('dream.clearPending', {}, close)}
        />
      )}
    </div>
  )
}
