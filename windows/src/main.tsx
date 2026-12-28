import { Inbox, useInbox } from './Inbox'
import { reconcileDrafts } from './DraftHandoff'
import React, { memo, useState, useEffect, useRef, useLayoutEffect, useCallback } from 'react'
import { createRoot } from 'react-dom/client'
import { createPortal } from 'react-dom'
import {
  Archive,
  ArrowRight,
  Bell,
  BookOpen,
  Check,
  CheckCircle2,
  ChevronRight,
  Clock3,
  Copy,
  Folder,
  Layers,
  LayoutGrid,
  MessageSquare,
  Minus,
  MoreHorizontal,
  MoonStar,
  PanelLeft,
  Pen,
  Pin,
  Plus,
  Search,
  Settings,
  Settings2,
  SlidersHorizontal,
  Sparkles,
  Square,
  SquarePen,
  SquareTerminal,
  Sunrise,
  Trash2,
  Users,
  X,
} from 'lucide-react'
import './base.css'
import { applyTone } from './Appearance'
import {
  SidebarResize,
  sideRoute,
  SidebarNav,
  SidebarEditor,
  SidebarSettings,
  useSidebarSettings,
  useCodexFooterStatus,
} from './SidebarNav'
import { ClientArtwork, ViewActions, Shell, useApp, Logo, Modal, Seg, Ask } from './Shared'
import { call, run, on, navigate, toast, labels, activeTerminals, confirmTerminal } from './api'
import { Chat, trackChoices } from './Chat'
import { SharedBoard } from './TeamBoards'
import { Work, Team, useWorkLayout } from './Work'
import { Home, type LandingDraft } from './Home'
import Tour from './Tour'
import SettingsPage from './Settings'
import SearchBox from './QuickSearch'
import Life, { prepareLifeDates } from './Life'
import Connectors from './Connectors'
import { setVoiceDock, useVoiceDock, VoiceRibbonBar } from './Voice'
import './DesktopParity.css'
import './ConnectorParity.css'
import './MemoryParity.css'
import './ReviewParity.css'
import './ChatParity.css'
const CachedHome = memo(Home)
const CachedWork = memo(Work)
const CachedChat = memo(Chat)
const pages = ['chat', 'todos', 'review', 'dream']
type MenuAnchor = { id: string; x?: number; y?: number } | null
function HistoryActions({
  children,
  anchor,
  more,
}: {
  children: React.ReactNode
  anchor?: { x?: number; y?: number }
  more: (key: MenuAnchor) => void
}) {
  const ref = useRef<HTMLDivElement>(null)
  const pointerX = anchor?.x
  const pointerY = anchor?.y
  const isContext = typeof pointerX === 'number' && typeof pointerY === 'number'
  useLayoutEffect(() => {
    const menu = ref.current!
    const row = menu.parentElement!
    const button = row.querySelector<HTMLButtonElement>('button')
    // Use the top layer so even the last row of a short, scrolled list
    // has room for every action without changing the list's scroll height.
    menu.showPopover()
    const place = () => {
      const box = { width: menu.offsetWidth, height: menu.offsetHeight }
      if (isContext) {
        const x = Math.min(pointerX!, innerWidth - box.width - 8)
        const y = pointerY! + box.height + 8 <= innerHeight ? pointerY! : pointerY! - box.height
        menu.style.left = Math.max(6, x) + 'px'
        menu.style.top = Math.max(6, y) + 'px'
        return
      }
      const r = row.getBoundingClientRect()
      const list = row.closest('.j-recent-list')?.getBoundingClientRect()
      if (list && (r.bottom <= list.top || r.top >= list.bottom)) return more(null)
      const x = Math.min(r.right - box.width, innerWidth - box.width - 6)
      const y = r.bottom + box.height + 8 <= innerHeight ? r.bottom + 2 : r.top - box.height - 2
      menu.style.left = Math.max(6, x) + 'px'
      menu.style.top = Math.max(6, y) + 'px'
    }
    const dismiss = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return
      e.preventDefault()
      more(null)
      button?.focus({ preventScroll: true })
    }
    const closeOnScroll = () => {
      if (isContext) more(null)
      else place()
    }
    place()
    const resize = new ResizeObserver(place)
    resize.observe(menu)
    resize.observe(row)
    window.addEventListener('resize', place)
    window.addEventListener('scroll', closeOnScroll, true)
    window.addEventListener('keydown', dismiss)
    return () => {
      resize.disconnect()
      window.removeEventListener('resize', place)
      window.removeEventListener('scroll', closeOnScroll, true)
      window.removeEventListener('keydown', dismiss)
      menu.hidePopover()
    }
  }, [more, isContext, pointerX, pointerY])
  return (
    <div
      ref={ref}
      role="menu"
      data-context-menu={isContext ? 'true' : undefined}
      popover="manual"
      className="j-menu"
      onClick={(e) => {
        e.stopPropagation()
        more(null)
      }}
      onContextMenu={(e) => e.preventDefault()}
    >
      {children}
    </div>
  )
}
const HistoryRow = memo(function HistoryRow({
  c,
  t,
  overlay,
  more,
  open,
  running,
  expanded,
  menuAnchor,
  active,
  unread,
}: any) {
  return (
    <div
      data-chat={c.id}
      role="button"
      tabIndex={0}
      onKeyDown={(e) => {
        if (e.target !== e.currentTarget || e.nativeEvent.isComposing) return
        if (e.key === 'Enter') {
          e.preventDefault()
          open(c)
        } else if (e.key === 'F2') {
          e.preventDefault()
          overlay('rename', c)
        } else if (e.key === 'Escape') more(null)
      }}
      className={'j-history j-line ' + (active ? 'active' : '')}
      onClick={() => open(c)}
      onDoubleClick={() => overlay('rename', c)}
      onContextMenu={(e) => {
        e.preventDefault()
        e.stopPropagation()
        more({ id: c.id, x: e.clientX, y: e.clientY })
      }}
    >
      {c.parent ? (
        <>
          <Logo size={17} />
          <ArrowRight size={12} />
        </>
      ) : c.work ? (
        <Logo name={c.agent} size={17} />
      ) : (
        <MessageSquare size={16} />
      )}
      <span
        title={c.title || t('草稿', 'Draft') + ' · ' + (c.draft || labels[c.agent])}
        className="grow truncate"
      >
        {c.title || t('草稿', 'Draft') + ' · ' + (c.draft || labels[c.agent])}
      </span>
      {unread && <i className="inbox-dot" aria-label={t('未读', 'Unread')} />}
      {c.pinned && <Pin size={12} />}
      {running && <i className="j-busy" />}
      <button
        className="ic"
        aria-label="Chat menu"
        aria-expanded={expanded}
        onClick={(e) => {
          e.stopPropagation()
          more(expanded ? null : { id: c.id })
        }}
      >
        <MoreHorizontal />
      </button>
      {expanded && (
        <HistoryActions more={more} anchor={menuAnchor}>
          <button role="menuitem" onClick={() => overlay('rename', c)}>
            <Pen />
            {t('重命名', 'Rename')}
          </button>
          <button role="menuitem" onClick={() => run('chat.edit', { id: c.id, patch: { pinned: !c.pinned } })}>
            <Pin />
            {c.pinned ? t('取消置顶', 'Unpin') : t('置顶', 'Pin')}
          </button>
          <button
            role="menuitem"
            onClick={() =>
              confirmTerminal(c.id, () => run('chat.edit', { id: c.id, patch: { archived: true } }))
            }
          >
            <Archive />
            {t('归档', 'Archive')}
          </button>
          <button role="menuitem" className="j-menu-danger" onClick={() => overlay('remove', c)}>
            <Trash2 />
            {t('删除', 'Delete')}
          </button>
        </HistoryActions>
      )}
    </div>
  )
})
// SidebarNav reads the active route directly. The surrounding chrome and
// history stay mounted across collapse/expand so section fold states persist.
const Sidebar = memo(function Sidebar({
  collapsed,
  hide,
  topic,
  t,
  boot,
  all,
  selected,
  open,
  overlay,
  count,
  unread,
}: any) {
  const [menu, more] = useState<MenuAnchor>(null),
    [fold, set] = useState({})
  const codexStatus = useCodexFooterStatus(boot, t)
  const running = React.useMemo(() => new Set(all.running), [all.running])
  const groups = React.useMemo(() => {
    const byBoard = new Map<string, any[]>()
    for (const c of all.items) {
      if (c.archived || !(c.title || c.draft || c.draftAttachments?.length || c.savedDrafts?.length)) continue
      const id = c.board || ''
      if (!byBoard.has(id)) byBoard.set(id, [])
      byBoard.get(id).push(c)
    }
    return [...all.boards, { id: '', title: '' }].map((b) => ({
      ...b,
      rows: (byBoard.get(b.id) || []).sort((a, b) => +b.pinned - +a.pinned),
    }))
  }, [all.items, all.boards])
  useEffect(() => {
    if (menu) {
      const reset = () => more(null)
      window.addEventListener('click', reset)
      window.addEventListener('contextmenu', reset)
      window.addEventListener('blur', reset)
      return () => {
        window.removeEventListener('click', reset)
        window.removeEventListener('contextmenu', reset)
        window.removeEventListener('blur', reset)
      }
    }
  }, [menu])
  useEffect(() => {
    if (collapsed && menu) more(null)
  }, [collapsed, menu])
  const historyRows = React.useMemo(
    () =>
      groups.map((b) => {
        const rows = b.rows
        if (!rows.length) return null
        return (
          <div key={b.id} className={b.id ? 'group' : ''}>
            {b.id && (
              <button className="j-line j-flat" onClick={() => set({ ...fold, [b.id]: !fold[b.id] })}>
                <Users />
                {b.title}
                <small>{rows.length}</small>
              </button>
            )}
            {!fold[b.id] &&
              rows.map((c) => (
                <HistoryRow
                  key={c.id}
                  c={c}
                  t={t}
                  overlay={overlay}
                  more={more}
                  open={open}
                  unread={unread.has(c.id)}
                  running={running.has(c.id)}
                  expanded={menu?.id === c.id}
                  menuAnchor={menu?.id === c.id ? menu : undefined}
                  active={selected === c.id}
                />
              ))}
          </div>
        )
      }),
    [groups, selected, menu, fold, t, running, open, overlay, unread],
  )
  return (
    <aside
      className={'j-side' + (collapsed ? ' collapsed' : '')}
      aria-hidden={collapsed || undefined}
      inert={collapsed || undefined}
    >
      <SidebarResize width={boot.settings.sidebarWidth} t={t} />
      <div className="drag j-line j-brand">
        <button
          className="rail-home"
          aria-label={t('回到首页并新建对话', 'Home and new chat')}
          onClick={() => navigate('home-editor')}
        >
          <Logo size={32} />
          <strong>Jarvis</strong>
        </button>
        <span className="grow" />
        <button
          className="ic"
          data-qa="edit-sidebar"
          aria-label={t('编辑侧边栏', 'Edit sidebar')}
          title={t('编辑侧边栏', 'Edit sidebar')}
          onClick={() => overlay('sidebar')}
        >
          <MoreHorizontal size={16} />
        </button>
        <button
          className="ic"
          data-qa="inbox"
          style={{ position: 'relative' }}
          title={
            count
              ? t(`通知 · ${count} 条未读`, `Notifications · ${count} unread`)
              : t('通知', 'Notifications')
          }
          aria-label={
            count
              ? t(`通知 · ${count} 条未读`, `Notifications · ${count} unread`)
              : t('通知', 'Notifications')
          }
          onClick={() => overlay('inbox')}
        >
          <Bell />
          {count > 0 && <span className="inbox-count">{count > 99 ? '99+' : count}</span>}
        </button>
        <button className="ic" aria-label="Collapse sidebar" onClick={hide}>
          <PanelLeft />
        </button>
      </div>
      <button className="j-search j-line" onClick={() => overlay('search')}>
        <Search size={16} />
        <span className="grow">{t('搜索', 'Search')}</span>
        <kbd>Ctrl K</kbd>
      </button>
      <SidebarNav topic={topic} />
      <div className="j-line j-recent">
        <span className="grow">{t('最近对话', 'Recent chats')}</span>
        <button className="j-flat" onClick={() => overlay('archive')}>
          <Archive />
          {t('归档', 'Archive')}
        </button>
      </div>
      <div className="j-recent-list">
        {historyRows}
        {!groups.some((g) => g.rows.length) && <small>{t('还没有对话', 'No chats yet')}</small>}
      </div>
      <button className="j-profile j-line" data-page="settings" onClick={() => overlay('settings')}>
        {boot.profile?.avatar ? (
          <img className="j-avatar" alt="" src={boot.profile.avatar} />
        ) : (
          <span className="j-avatar">
            {Array.from(boot.settings.name || '?')[0]
              ?.toString()
              .toUpperCase()}
          </span>
        )}
        <div className="grow truncate">
          <b>{boot.settings.name}</b>
          <small className="j-codex-status truncate" data-qa="codex-footer-status">
            <i className={'j-status-dot ' + codexStatus.tone} aria-hidden="true" />
            <span className="truncate">{codexStatus.label}</span>
          </small>
        </div>
        <Settings size={18} />
      </button>
    </aside>
  )
})
const CachedLife = memo(Life),
  CachedConnectors = memo(Connectors)
function App({ initialBoot }: any) {
  const [boot, configure] = useState(initialBoot),
    [page, move] = useState('chat'),
    [all, list] = useState<any>({ items: [], running: [], boards: [] }),
    [home, pin] = useState(''),
    [seed, initial] = useState(''),
    [side, show] = useState(true),
    [layer, display] = useState<any>({}),
    [notice, note] = useState('')
  const s = boot.settings,
    lang = s.lang,
    t = useCallback((zh, en) => (lang === 'en' ? en : zh), [lang])
  const navSettings = useSidebarSettings(boot, t)
  useEffect(() => prepareLifeDates(lang === 'en'), [lang])
  const [topic, setTopic] = useState('')
  useEffect(() => {
    const reset = (event: CustomEvent<string>) => setTopic(event.detail)
    window.addEventListener('memory-topic', reset)
    return () => window.removeEventListener('memory-topic', reset)
  }, [])
  const [ending, promptEnd] = useState<any>(null)
  useEffect(() => {
    const confirm = (e: CustomEvent) => promptEnd(e.detail)
    window.addEventListener('end-local-terminal', confirm)
    return () => window.removeEventListener('end-local-terminal', confirm)
  }, [])
  useLayoutEffect(() => reconcileDrafts(all.items), [all.items])
  const { work, select, tabs, setTabs, panes, setPanes, ratios, size, vertical, orient } = useWorkLayout(
    initialBoot.workLayout,
  )
  const current = page === 'work' ? work : home
  const voiceDock = useVoiceDock()
  const overlay = useCallback((name = '', data?) => {
    if (name === 'voice') {
      setVoiceDock(true, data?.id)
      return
    }
    display({ name, data })
  }, [])
  const close = () => overlay()
  const ref = useRef(null),
    tick = useRef(0)
  async function refresh() {
    const token = ++tick.current
    const data = await call('chat.list')
    if (token !== tick.current) return
    list((old) => {
      const pool = new Map(old.items.map((c) => [c.id, c]))
      data.items = data.items.map((c) => {
        const prior = pool.get(c.id)
        return prior && JSON.stringify(prior) === JSON.stringify(c) ? prior : c
      })
      if (old.running.length === data.running.length && old.running.every((v, i) => data.running[i] === v))
        data.running = old.running
      if (
        data.boards.length === old.boards.length &&
        JSON.stringify(data.boards) === JSON.stringify(old.boards)
      )
        data.boards = old.boards
      if (data.items.length === old.items.length && old.items.every((v, i) => data.items[i] === v))
        data.items = old.items
      return data.items === old.items && data.running === old.running && data.boards === old.boards
        ? old
        : data
    })
    const ids = new Set(data.items.filter((c) => !c.archived).map((c) => c.id))
    setTabs((old) => (old.every((k) => ids.has(k)) ? old : old.filter((k) => ids.has(k))))
  }
  const navigationEpoch = useRef(0)
  const openingWork = useRef<Promise<any> | null>(null)
  const landingDraft = useRef<LandingDraft>(null)
  const open = useCallback(
    (c, receipt?: string) => {
      const request = ++navigationEpoch.current
      if (!c) return
      const enter = () => {
        if (request !== navigationEpoch.current) return
        if (c.archived) run('chat.edit', { id: c.id, patch: { archived: false } })
        initial(receipt ? ({ receipt } as any) : '')
        move(c.work ? 'work' : 'chat')
        if (c.work) select(c.id)
        else pin(c.id)
      }
      const pending = !c.work && landingDraft.current?.preserve()
      if (pending) pending.then(enter).catch(toast)
      else enter()
    },
    [select],
  )
  async function create(
    work = false,
    opts: any = {},
    prompt = '',
    send = false,
    beforeOpen?: () => Promise<void>,
    goal = false,
  ) {
    const request = ++navigationEpoch.current
    try {
      // An explicit New chat on the landing page continues the existing
      // draft. Do not attach it to Work, a command or a transferred prompt.
      const pending =
        !work &&
        !prompt &&
        !send &&
        !Object.keys(opts).length &&
        ref.current.page === 'chat' &&
        landingDraft.current?.preserve()
      const { initialCommand, initialFiles, ...creation } = opts
      if (initialFiles?.length && (work || send || opts.host || opts.mobile)) throw Error('Local draft only')
      const c = await (pending || call('chat.create', { work, ...creation }))
      if (initialFiles?.length) {
        const paths = initialFiles.map((file) => (window as any).jarvis.path(file, c.id))
        if (paths.some((x) => !x)) throw Error(t('请拖入本地文件', 'Drop local files only'))
        await call('chat.edit', { id: c.id, patch: { draft: prompt, draftAttachments: [...new Set(paths)] } })
      } else if (prompt && !send) await call('chat.edit', { id: c.id, patch: { draft: prompt } })
      // Commit the origin's command consumption before exposing the new tab.
      if (beforeOpen) await beforeOpen()
      await refresh()
      if (request === navigationEpoch.current) {
        open(c)
        if (initialCommand) initial({ action: initialCommand, id: c.id } as any)
      }
      if (prompt && send) {
        try {
          await call('chat.send', { chatId: c.id, prompt, ...(goal ? { goal: prompt } : {}) })
        } catch (error) {
          await call('chat.edit', { id: c.id, patch: { draft: goal ? '/goal ' + prompt : prompt } })
          toast(error)
        }
      }
      return c
    } catch (e) {
      toast(e)
    }
  }
  function go({ page: k, initial: v, chatId, receipt }: any) {
    if (k === 'home-editor') {
      navigationEpoch.current++
      initial('')
      pin('')
      move('chat')
      return
    }
    if (receipt && k === 'inbox') {
      overlay('inbox')
      return
    }
    const request = ++navigationEpoch.current
    if (chatId) {
      close()
      call('chat.list')
        .then((r) => {
          const c = r.items.find((a) => a.id === chatId)
          if (request !== navigationEpoch.current) return
          if (c) open(c, receipt)
          else toast(t('原会话已删除', 'Conversation removed'))
        })
        .catch(toast)
      return
    }
    if (![...pages, 'work', 'connectors', 'memory'].includes(k)) return
    if (k === 'chat' && v) {
      create(false, {}, v)
      return
    }
    if (k === 'work' && !tabs.length) {
      const c = all.items.find((v) => v.work && !v.archived && !v.mobile)
      if (c) open(c)
      else {
        // Rapid first visits share a single durable conversation. Explicit
        // New, transfer and /new commands still create their own sessions.
        if (!openingWork.current) {
          openingWork.current = call('chat.create', { work: true, landing: true })
            .then((created) => {
              // We have the committed row. Let the normal chats event reconcile
              // the list without blocking the first frame on a second IPC.
              list((old) =>
                old.items.some((x) => x.id === created.id) ? old : { ...old, items: [created, ...old.items] },
              )
              return created
            })
            .finally(() => {
              openingWork.current = null
            })
        }
        openingWork.current
          .then((created) => {
            if (request === navigationEpoch.current) open(created)
          })
          .catch((e) => {
            if (request === navigationEpoch.current) toast(e)
          })
        return
      }
    }
    if (k === 'memory' && v?.sidebarTopic) setTopic(v.sidebarTopic !== 'all' ? v.sidebarTopic : '')
    initial(receipt ? { receipt, target: v } : v || '')
    move(k)
  }
  const inbox = useInbox(
    page === 'chat' ? home : page === 'work' ? work : '',
    !!layer.name || !!ending,
    go,
    t,
  )
  ref.current = { open, go, create, overlay, page, layer, tabs, work, all, topic, navSettings }
  useEffect(() => {
    let timer
    function navigation(e) {
      ref.current.go(e.detail)
    }
    function message(e) {
      clearTimeout(timer)
      note(e.detail)
      timer = setTimeout(() => note(''), 4500)
    }
    function key(e) {
      if (e.isComposing || e.repeat || document.querySelector('dialog[open]') || e.target.closest('.xterm'))
        return
      if (e.ctrlKey && !e.altKey && e.code === 'Tab' && ref.current.page === 'work') {
        const { tabs, work, all, open } = ref.current
        if (tabs.length > 1) {
          e.preventDefault()
          const id = tabs[(tabs.indexOf(work) + (e.shiftKey ? -1 : 1) + tabs.length) % tabs.length]
          open(all.items.find((c) => c.id === id))
        }
        return
      }
      if (e.defaultPrevented || e.metaKey) return
      if (e.ctrlKey && e.shiftKey && !e.altKey && e.code === 'KeyT') {
        e.preventDefault()
        ref.current.go({ page: 'todos', initial: { todo: true, text: '' } })
        return
      }
      if (e.ctrlKey && !e.altKey && !e.shiftKey) {
        if (/^Digit[1-9]$/.test(e.code)) {
          const { navSettings, topic } = ref.current
          const key = navSettings.visible[Number(e.code.slice(5)) - 1]
          if (key) {
            e.preventDefault()
            sideRoute(key, ref.current.page === 'memory' ? topic : '')
          }
          return
        }
        if (e.code === 'Comma') {
          e.preventDefault()
          ref.current.overlay('settings')
          return
        }
        if (e.code === 'KeyK') {
          e.preventDefault()
          ref.current.overlay('search')
        }
        if (e.code === 'KeyN') {
          e.preventDefault()
          ref.current.create(ref.current.page === 'work')
        }
        if (e.code === 'KeyB') {
          e.preventDefault()
          show((a) => !a)
        }
        if (e.code === 'KeyL') {
          e.preventDefault()
          ;(
            document.querySelector(
              'main[data-view=chat] .j-hello [aria-label="Ask Jarvis"],main[data-view=chat] .j-composer textarea,main[data-view=work] .pane.focused .j-chat:not([hidden]) > .j-foot .j-composer textarea',
            ) as HTMLElement
          )?.focus()
        }
      }
    }
    function showBoard() {
      ref.current.overlay('board')
    }
    function onVoiceChatCreated(e: Event) {
      const detail = (e as CustomEvent)?.detail
      const chatId = typeof detail === 'string' ? detail : detail?.chatId || detail?.id
      if (!chatId || typeof chatId !== 'string') return
      const provided = typeof detail === 'object' && detail?.chat ? detail.chat : null
      const applyChat = (match: any) => {
        if (!match) return
        if (match.work) {
          if (detail?.open === true || ref.current.page === 'work') ref.current.open(match)
          else select(match.id)
        } else {
          if (detail?.open === true || ref.current.page === 'chat') ref.current.open(match)
          else pin(match.id)
        }
      }
      if (provided && provided.id === chatId) {
        list((old) =>
          old.items.some((x) => x.id === chatId) ? old : { ...old, items: [provided, ...old.items] },
        )
        applyChat(provided)
        refresh().catch(() => {})
        return
      }
      call('chat.list')
        .then((r) => {
          const match = r?.items?.find((item: any) => item.id === chatId)
          if (!match) return
          list(r)
          applyChat(match)
        })
        .catch(() => {})
    }
    window.addEventListener('jarvis:board', showBoard)
    window.addEventListener('voice-chat-created', onVoiceChatCreated)
    window.addEventListener('navigate', navigation)
    window.addEventListener('notice', message)
    window.addEventListener('keydown', key)
    let refreshPending = false
    const scheduleRefresh = () => {
      if (refreshPending) return
      refreshPending = true
      requestAnimationFrame(() => {
        refreshPending = false
        refresh().catch(toast)
      })
    }
    const remove = [
      on('preferences', configure),
      on('chats', scheduleRefresh),
      on('turn', trackChoices),
      on('warning', toast),
      on('navigate', (e) => ref.current.go(e)),
    ]
    refresh().catch(toast)
    return () => {
      remove.forEach((f) => f())
      clearTimeout(timer)
      window.removeEventListener('jarvis:board', showBoard)
      window.removeEventListener('voice-chat-created', onVoiceChatCreated)
      window.removeEventListener('navigate', navigation)
      window.removeEventListener('notice', message)
      window.removeEventListener('keydown', key)
    }
  }, [])
  useLayoutEffect(() => {
    document.documentElement.lang = s.lang
    document.documentElement.className = (s.theme === 'system' ? !boot.systemDark : s.theme === 'light')
      ? 'light'
      : ''
    applyTone(
      document.documentElement,
      s.tone,
      boot.systemTone,
      document.documentElement.classList.contains('light'),
    )
    document.documentElement.style.setProperty('--chat', s.fontSize + 'px')
  }, [s, boot.systemDark, boot.systemTone])
  const c = all.items.find((c) => c.id === home && !c.archived)
  const top = pages.includes(page)
  // One surface per top-level page. Keep scroll positions, terminal and drafts alive.
  const visited = useRef(['chat'])
  const surfaces = visited.current.includes(page) ? visited.current : [...visited.current, page]
  useLayoutEffect(() => {
    visited.current = surfaces
  }, [surfaces])
  const actions = React.useMemo(() => ({ open, t }), [t, open])
  const attrs = React.useMemo(
    () => ({ t, boot, page, all, open, current, create, tabs, setTabs, panes, setPanes, overlay }),
    [t, boot, page, all, current, tabs, panes],
  )
  // Route transitions must not invalidate all the tabs, terminals and history
  // in a cached but unrelated workspace.
  const chatAttrs = React.useMemo(() => ({ ...attrs, page: 'chat', current: home }), [t, boot, all, home])
  const workAttrs = React.useMemo(
    () => ({ ...attrs, page: 'work', current: work, ratios, size, vertical, orient }),
    [t, boot, all, work, tabs, panes, ratios, vertical, size, orient],
  )
  const collapse = useCallback(() => show(false), [])
  const titleBar = React.useMemo(
    () => (
      <div className="winbar drag j-line">
        {!side && (
          <button className="ic" aria-label="Sidebar" onClick={() => show(true)}>
            <PanelLeft />
          </button>
        )}
        <i className="grow" />
        {['min', 'max', 'close'].map((k, i) => {
          const I = [Minus, Square, X][i]
          return (
            <button key={k} aria-label={k} onClick={() => run('window', { action: k })}>
              <I size={i === 1 ? 12 : 16} />
            </button>
          )
        })}
      </div>
    ),
    [side],
  )
  const navigationBar = React.useMemo(
    () => (
      <div
        hidden={!top}
        className="j-top"
        style={{ '--selected-page': Math.max(0, pages.indexOf(page)) } as React.CSSProperties}
      >
        <Seg
          value={page}
          set={navigate}
          items={[
            [pages[0], t('聊天', 'Chat'), MessageSquare],
            [pages[1], t('待办', 'To-do'), CheckCircle2],
            [pages[2], t('复盘', 'Review'), Sunrise],
            [pages[3], t('整理', 'Dreaming'), MoonStar],
          ]}
        />
        <div className="j-line">
          {page === 'todos' ? (
            <button
              className="ic"
              title={t('添加待办', 'Add to-do')}
              aria-label={t('添加待办', 'Add to-do')}
              onClick={() => navigate('todos', { todo: true, text: '' })}
            >
              <Plus />
            </button>
          ) : (
            <button
              className="j-flat"
              data-qa="new"
              aria-label={t('新对话', 'New chat')}
              onClick={() => ref.current.create(false)}
            >
              <SquarePen />
              <span>{t('新对话', 'New chat')}</span>
            </button>
          )}
          <button className="ic" aria-label="Settings" onClick={() => overlay('settings')}>
            <Settings />
          </button>
        </div>
      </div>
    ),
    [top, top ? page : '', t, overlay],
  )
  const data = layer.data
  return (
    <SidebarSettings.Provider value={navSettings}>
      <ViewActions.Provider value={actions}>
        <Shell.Provider value={attrs}>
          <div className="j-app">
            <Sidebar
              collapsed={!side}
              count={inbox.count}
              unread={inbox.unread}
              hide={collapse}
              topic={topic}
              t={t}
              boot={boot}
              all={all}
              selected={page === 'chat' || page === 'work' ? current : ''}
              open={open}
              overlay={overlay}
            />
            <div
              className={'j-body ' + (page === 'chat' && !c ? 'welcome' : '')}
              data-rail={side ? 'shown' : 'hidden'}
            >
              {titleBar}
              {navigationBar}
              {page === 'memory' && <h1 className="desk-page-title">{t('记忆', 'Memory')}</h1>}
              {!top && (
                <button
                  className="ic desk-preferences"
                  aria-label={t('外观与设置', 'Appearance & settings')}
                  onClick={() => overlay('settings')}
                >
                  <Settings />
                </button>
              )}
              {surfaces.map((k) => {
                const active = page === k,
                  entry = active ? seed : ''
                return (
                  <main
                    key={k}
                    data-route={k}
                    data-landing={k === 'chat' && !c ? '' : undefined}
                    data-view={active ? k : undefined}
                    aria-hidden={!active}
                    inert={!active}
                  >
                    {k === 'work' ? (
                      <Shell.Provider value={workAttrs}>
                        <CachedWork initial={entry} active={active} />
                      </Shell.Provider>
                    ) : k === 'chat' ? (
                      <Shell.Provider value={chatAttrs}>
                        {c ? (
                          <CachedChat active={active} key={c.id} c={c} initial={entry} />
                        ) : (
                          <CachedHome draftRef={landingDraft} />
                        )}
                      </Shell.Provider>
                    ) : k === 'connectors' ? (
                      <CachedConnectors active={active} lang={lang} initial={entry} />
                    ) : (
                      <CachedLife active={active} page={k as any} initial={entry} lang={lang} />
                    )}
                  </main>
                )
              })}
            </div>
            {ending && (
              <Modal title={t('结束当前终端？', 'End this terminal?')} close={() => promptEnd(null)}>
                <p>
                  {t(
                    '此操作会停止终端里正在执行的命令。切换标签页可保留终端。',
                    'This stops commands running in this terminal. Switch tabs to keep it running.',
                  )}
                </p>
                <div className="j-line end">
                  <button className="j-btn" data-initial-focus="" onClick={() => promptEnd(null)}>
                    {t('取消', 'Cancel')}
                  </button>
                  <button
                    data-qa="confirm-terminal"
                    className="j-btn danger"
                    onClick={() => {
                      promptEnd(null)
                      if (
                        !activeTerminals.has(ending.id) ||
                        activeTerminals.get(ending.id) === ending.current
                      )
                        ending.proceed()
                    }}
                  >
                    {t('结束并继续', 'End and continue')}
                  </button>
                </div>
              </Modal>
            )}
            {s.guided?.[page] !== true && !layer.name && !ending && <Tour key={page} page={page} />}
            {layer.name === 'sidebar' && <SidebarEditor close={close} />}
            {layer.name === 'settings' && <SettingsPage initial={data} close={close} />}
            {layer.name === 'board' && <SharedBoard c={data} close={close} />}
            {layer.name === 'team' && <Team c={data} close={close} />}
            {layer.name === 'rename' && (
              <Ask
                prompt={t('重命名', 'Rename')}
                initial={data.title}
                close={close}
                done={(title) => run('chat.edit', { id: data.id, patch: { title } })}
              />
            )}
            {layer.name === 'remove' && (
              <Ask
                prompt={t(
                  '删除对话和原始活动记录？已生成的记忆单独保留。',
                  'Delete this conversation and its activity? Saved memories are kept separately.',
                )}
                danger
                close={close}
                done={() => confirmTerminal(data.id, () => run('chat.remove', { id: data.id }))}
              />
            )}
            {['search', 'archive'].includes(layer.name) && (
              <SearchBox initial={data || ''} archived={layer.name === 'archive'} close={close} />
            )}
            {layer.name === 'inbox' && (
              <Inbox
                items={inbox.items}
                request={inbox.request}
                close={close}
                t={t}
                en={lang === 'en'}
                all={all}
              />
            )}
            {((voiceDock.active && page !== 'chat' && page !== 'work') ||
              (voiceDock.finishingInChat && page !== 'chat' && page !== 'work')) && (
              <div className="j-voice-float-dock" role="region" aria-label={t('语音对话', 'Voice chat')}>
                <VoiceRibbonBar
                  lang={lang}
                  chatId={voiceDock.chatId}
                  sandbox={boot.sandbox}
                  close={voiceDock.close}
                />
              </div>
            )}
          </div>
          {notice &&
            createPortal(
              <div className="j-notice" role="status" onClick={() => note('')}>
                {notice}
              </div>,
              Array.from(document.querySelectorAll('dialog[open]')).at(-1) || document.body,
            )}
        </Shell.Provider>
      </ViewActions.Provider>
    </SidebarSettings.Provider>
  )
}
class StartupBoundary extends React.Component<
  { children: React.ReactNode; english: boolean },
  { failed: boolean }
> {
  state = { failed: false }
  static getDerivedStateFromError() {
    return { failed: true }
  }
  render() {
    if (!this.state.failed) return this.props.children
    return <Recovery english={this.props.english} />
  }
}
function Recovery({ english = false }: { english?: boolean }) {
  return (
    <div className="j-center drag" role="alert" style={{ height: '100vh' }}>
      <Logo size={56} />
      <b>{english ? 'The window could not load' : '窗口未能正常加载'}</b>
      <p>
        {english
          ? 'Reload the window to try again. Running tasks will not be resubmitted.'
          : '可以重新加载窗口。正在执行的任务不会重新提交。'}
      </p>
      <button
        className="j-btn primary"
        style={{ WebkitAppRegion: 'no-drag' } as any}
        onClick={() => location.reload()}
      >
        {english ? 'Reload' : '重新加载'}
      </button>
    </div>
  )
}
const root = createRoot(document.getElementById('root'))
call('bootstrap')
  .then((v) =>
    root.render(
      <StartupBoundary english={v.settings.lang === 'en'}>
        <ClientArtwork sandbox={v.sandbox}><App initialBoot={v} /></ClientArtwork>
      </StartupBoundary>,
    ),
  )
  .catch(() => root.render(<Recovery english={!navigator.language.startsWith('zh')} />))
