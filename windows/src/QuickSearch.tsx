import React, { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import {
  Archive,
  ArrowDown,
  BookOpen,
  ChartColumn,
  CheckCircle2,
  CircleX,
  Folder,
  Layers,
  LayoutGrid,
  Leaf,
  ListChecks,
  MessageCircle,
  MoonStar,
  PanelLeft,
  Pin,
  RefreshCw,
  Search,
  Settings,
  Sparkles,
  SquareTerminal,
  Users,
  type LucideIcon,
} from 'lucide-react'
import { call, navigate, on, toast } from './api'
import { useApp } from './Shared'
import { usePresentDialog } from './Dialog'
import './QuickSearch.css'

type Translator = (zh: string, en: string) => string
type SearchProps = { archived?: boolean; close: () => void; initial?: string }
type Chat = {
  id: string
  title?: string
  archived?: boolean
  pinned?: boolean
  draft?: string
  work?: boolean
  draftAttachments?: string[]
  savedDrafts?: unknown[]
}
type Kind = 'memory' | 'todo'
type Hit = { id: string; title: string; category?: string; done: boolean }
type Slice = { hits: Hit[]; next: number | null; failed?: boolean }
type Row = {
  key: string
  kind: 'page' | 'topic' | 'settings' | 'chat' | Kind | 'ask' | 'more' | 'retry'
  title: string
  label: string
  icon: LucideIcon
  action: () => void
  archived?: Chat
  done?: boolean
}
const chatPage = 24
const lifePage = 16
const normalize = (value: string) => value.normalize('NFKC').toLowerCase().trim().replace(/\s+/g, ' ')
const sections: [string, string, string, LucideIcon, string?][] = [
  ['chat', 'Jarvis', 'Jarvis', Sparkles, '聊天 chat home 首页'],
  ['memory', '记忆', 'Memory', Layers, 'memories'],
  ['connectors', '连接器', 'Connectors', LayoutGrid],
  ['work', 'Work', 'Work', SquareTerminal, '工作区 workspace'],
]
const categories: [string, string, string, LucideIcon, string?][] = [
  ['people', '人物', 'People', Users, '人脉 network contacts 联系人'],
  ['projects', '项目', 'Projects', Folder],
  ['tasks', '任务', 'Tasks', CheckCircle2],
  ['knowledge', '知识', 'Knowledge', BookOpen],
  ['life', '生活', 'Life', Leaf],
]
const extra: typeof sections = [
  ['sidebar', '编辑侧边栏', 'Edit sidebar', PanelLeft, '导航 navigation'],
  ['todos', '待办', 'To-dos', ListChecks, 'todos to do'],
  ['review', '复盘', 'Review', ChartColumn],
  ['dream', '整理', 'Dreaming', MoonStar, '梦境'],
  ['settings', '设置', 'Settings', Settings, 'preferences 偏好'],
]
const records: Kind[] = ['todo', 'memory']

// Ask Life for the explicitly public view. Its combined scope also removes
// to-dos whose parent is private or frozen. Retain only the display label.
async function lookup(kind: Kind, query: string, offset = 0, id?: string): Promise<Slice> {
  const page = await call('life.' + kind + '.list', {
    scope: 'combined',
    frozen: false,
    query,
    offset,
    limit: id ? 1 : lifePage,
    ...(id ? { id } : {}),
  })
  if (!Array.isArray(page?.items)) throw Error('invalid_page')
  const hits: Hit[] = []
  for (const row of page.items) {
    if (!row || row.isPrivate !== false || row.frozen || typeof row.id !== 'string' || (id && id !== row.id))
      continue
    const title = kind === 'memory' ? row.title : row.text
    if (typeof title !== 'string' || !title.trim()) continue
    hits.push({ id: row.id, title, category: row.category, done: !!row.finished })
  }
  const next = page.next
  if (next != null && (!Number.isSafeInteger(next) || next <= offset)) throw Error('invalid_page')
  return { hits, next: next ?? null }
}

function activeChat(c: Chat) {
  return c.title || c.draft || c.draftAttachments?.length || c.savedDrafts?.length
}

export default function SearchBox({ archived = false, close, initial = '' }: SearchProps) {
  const {
    t,
    open,
    all,
    overlay,
  }: { t: Translator; open: (c: Chat) => void; all: { items: Chat[] }; overlay: (name: string) => void } =
    useApp()
  const dialog = usePresentDialog()
  const input = useRef<HTMLInputElement>(null)
  const results = useRef<HTMLDivElement>(null)
  const composing = useRef(false)
  const alive = useRef(true)
  const generation = useRef(0)
  const [value, setValue] = useState(initial)
  const [term, commit] = useState(initial.trim())
  const [selected, select] = useState('')
  const [pages, load] = useState(1)
  const [browse, showPublic] = useState(false)
  const [revision, invalidate] = useState(0)
  const [pending, lock] = useState('')
  const [chats, setChats] = useState<{ term: string; items: Chat[]; failed?: boolean }>()
  const [library, setLibrary] = useState<{ term: string; revision: number; todo: Slice; memory: Slice }>()
  const needsLife = !archived && (!!term || browse)
  const expanded = needsLife && library?.term === term && library.revision === revision ? library : null
  const current = term ? (chats?.term === term ? chats.items : []) : all.items
  const normalized = normalize(term)
  const waiting = (!!term && chats?.term !== term) || (needsLife && !expanded)
  const active = (resultKey) => resultKey === selected
  const reset = () => {
    generation.current++
    select('')
    load(1)
    lock('')
    results.current?.scrollTo(0, 0)
  }
  function change(next: string) {
    setValue(next)
    if (!composing.current) {
      reset()
      commit(next.trim())
      showPublic(false)
    }
  }
  useEffect(() => {
    alive.current = true
    return () => {
      alive.current = false
      generation.current++
    }
  }, [])
  // Keep focus inside the query field when walking the list. Native dialog
  // cleanup restores the original editor and its selection, including Ctrl+K.
  useLayoutEffect(() => {
    if (!selected) return
    results.current?.querySelector('[aria-selected=true]')?.scrollIntoView({ block: 'nearest' })
  }, [selected])

  useEffect(() => {
    if (!term) {
      setChats(undefined)
      return
    }
    let live = true
    const timer = window.setTimeout(() => {
      call('chat.list', { query: term })
        .then(({ items }) => {
          if (live) setChats({ term, items })
        })
        .catch(() => {
          if (live) setChats({ term, items: [], failed: true })
        })
    }, 90)
    return () => {
      live = false
      clearTimeout(timer)
    }
  }, [term, all.items, revision])

  useEffect(() => {
    if (!needsLife) {
      setLibrary(undefined)
      return
    }
    // Invalidate synchronously on a desktop edit, a mobile transaction or
    // a Dreaming commit. A pending selection must not open an obsolete row.
    const off = on('life.change', () => {
      generation.current++
      lock('')
      invalidate((v) => v + 1)
    })
    let live = true
    const timer = window.setTimeout(async () => {
      const read = (kind: Kind) => lookup(kind, term).catch(() => ({ hits: [], next: null, failed: true }))
      const [todo, memory] = await Promise.all(records.map(read))
      if (live) setLibrary({ term, revision, todo, memory })
    }, 130)
    return () => {
      live = false
      off()
      clearTimeout(timer)
    }
  }, [term, needsLife, revision])

  function retry() {
    reset()
    setChats(undefined)
    invalidate((v) => v + 1)
    input.current?.focus()
  }
  async function nextPage(kind: Kind) {
    if (!expanded || pending) return
    const before = expanded[kind]
    if (before.next == null) return
    const issued = generation.current
    lock('more-' + kind)
    try {
      const page = await lookup(kind, term, before.next)
      if (!alive.current || issued !== generation.current) return
      const unique = new Map([...before.hits, ...page.hits].map((row) => [row.id, row]))
      setLibrary({ ...expanded, [kind]: { hits: [...unique.values()], next: page.next } })
      const next = page.hits.find((row) => !before.hits.some((previous) => previous.id === row.id))
      if (next) select(kind + '-' + next.id)
    } catch {
      if (alive.current && issued === generation.current)
        setLibrary({ ...expanded, [kind]: { ...before, failed: true } })
    } finally {
      if (alive.current && issued === generation.current) {
        lock('')
        input.current?.focus()
      }
    }
  }
  async function visit(kind: Kind, row: Hit) {
    if (pending) return
    const issued = generation.current
    lock(kind + '-' + row.id)
    try {
      const fresh = (await lookup(kind, '', 0, row.id)).hits[0]
      if (!alive.current || issued !== generation.current) return
      if (!fresh || fresh.title !== row.title) {
        retry()
        toast(
          t('记录已变化或不可见，请重新选择。', 'This record changed or is no longer visible. Choose again.'),
        )
        return
      }
      close()
      if (kind === 'memory') navigate('memory', row.id)
      else navigate('todos', { editTodoID: row.id })
    } catch {
      if (alive.current && issued === generation.current)
        toast(t('暂时无法打开记录，请重试。', 'Cannot open this record. Try again.'))
    } finally {
      if (alive.current && issued === generation.current) lock('')
    }
  }
  async function restore(c: Chat) {
    if (pending) return
    const issued = generation.current
    lock('restore-' + c.id)
    try {
      await call('chat.edit', { id: c.id, patch: { archived: false } })
      if (alive.current && issued === generation.current) retry()
    } catch {
      if (alive.current && issued === generation.current)
        toast(t('未能恢复对话，请重试。', 'Could not restore the chat. Try again.'))
    } finally {
      if (alive.current && issued === generation.current) lock('')
    }
  }

  const rows: Row[] = []
  if (!archived) {
    for (const [key, zh, en, icon, tags] of [...sections, ...categories, ...extra]) {
      if (normalized && !normalize([key, zh, en, tags].join(' ')).includes(normalized)) continue
      const topic = categories.some(([id]) => id === key)
      const settings = key === 'sidebar' || key === 'settings'
      rows.push({
        key: 'go-' + key,
        kind: topic ? 'topic' : settings ? 'settings' : 'page',
        title: t(zh, en),
        icon,
        label: topic ? t('记忆', 'Memory') : settings ? t('设置', 'Settings') : t('页面', 'Page'),
        action: () => {
          close()
          if (settings) overlay(key)
          else if (topic || key === 'memory') navigate('memory', { sidebarTopic: topic ? key : 'all' })
          else navigate(key)
        },
      })
    }
  }
  const matching = current.filter((c) => activeChat(c) && (archived ? c.archived : !!term || !c.archived))
  const count = pages * chatPage
  for (const c of matching.slice(0, count)) {
    rows.push({
      key: 'chat-' + c.id,
      kind: 'chat',
      title: c.title || t('草稿', 'Draft') + (c.draft ? ' · ' + c.draft : ''),
      icon: c.archived ? Archive : c.pinned ? Pin : c.work ? SquareTerminal : MessageCircle,
      label: c.archived ? t('已归档', 'Archived') : c.work ? 'Work' : t('聊天', 'Chat'),
      archived: archived ? c : undefined,
      action: () => {
        open(c)
        close()
      },
    })
  }
  if (matching.length > count)
    rows.push({
      key: 'more-chat',
      kind: 'more',
      icon: ArrowDown,
      title: t('更多对话', 'More chats'),
      label: String(matching.length - count),
      action: () => {
        load((p) => p + 1)
        select('chat-' + matching[count].id)
        input.current?.focus()
      },
    })
  if (!archived && !term && !browse)
    rows.push({
      key: 'browse',
      kind: 'more',
      icon: ArrowDown,
      title: t('查看待办与公开记忆', 'Browse to-dos and public memories'),
      label: '',
      action: () => {
        showPublic(true)
        input.current?.focus()
      },
    })
  let failure = !!(term && chats?.term === term && chats.failed)
  if (expanded) {
    for (const kind of records) {
      const { hits, next, failed } = expanded[kind]
      if (failed) failure = true
      const memory = kind === 'memory'
      for (const row of hits) {
        const icon = memory ? categories.find(([id]) => id === row.category)?.[3] || Layers : CheckCircle2
        rows.push({
          kind,
          key: kind + '-' + row.id,
          title: row.title,
          icon,
          done: !memory && row.done,
          label: memory ? t('记忆', 'Memory') : t('待办', 'To-do'),
          action: () => visit(kind, row),
        })
      }
      if (next != null && !failed)
        rows.push({
          key: 'more-' + kind,
          kind: 'more',
          icon: ArrowDown,
          label: '',
          title: memory ? t('更多记忆', 'More memories') : t('更多待办', 'More to-dos'),
          action: () => nextPage(kind),
        })
    }
  }
  if (failure)
    rows.push({
      key: 'retry',
      kind: 'retry',
      icon: RefreshCw,
      title: t('部分结果未能加载，请重试', 'Some results could not load. Retry'),
      label: '',
      action: retry,
    })
  if (!archived && term)
    rows.push({
      key: 'ask',
      kind: 'ask',
      icon: Sparkles,
      title: t('问 Jarvis · ', 'Ask Jarvis · ') + term,
      label: 'Jarvis',
      action: () => {
        close()
        navigate('chat', term)
      },
    })
  const index = rows.findIndex((row) => active(row.key))
  function keyDown(event: React.KeyboardEvent<HTMLInputElement>) {
    if (composing.current || event.nativeEvent.isComposing || event.keyCode === 229) {
      if (event.key === 'Escape') event.preventDefault()
      return
    }
    if (event.ctrlKey || event.altKey || event.metaKey || event.shiftKey || !rows.length) return
    if (event.key === 'Enter') {
      event.preventDefault()
      if (!event.repeat && !pending && (!waiting || index >= 0)) rows[index < 0 ? 0 : index].action()
      return
    }
    let target
    if (event.key === 'ArrowDown') target = (index + 1) % rows.length
    else if (event.key === 'ArrowUp') target = index <= 0 ? rows.length - 1 : index - 1
    else if (event.key === 'PageDown') target = Math.min(rows.length - 1, Math.max(index, 0) + 8)
    else if (event.key === 'PageUp') target = Math.max(0, index - 8)
    if (target !== undefined) {
      event.preventDefault()
      select(rows[target].key)
    }
  }
  const label = archived ? t('归档', 'Archive') : t('快速搜索', 'Quick search')
  const hint = archived
    ? t('搜索标题和消息', 'Search titles and messages')
    : t('搜索页面、对话、待办与记忆', 'Search pages, chats, to-dos and memories')
  return createPortal(
    <dialog
      className="j-modal qs-modal"
      aria-label={label}
      ref={dialog}
      onCancel={(e) => {
        e.preventDefault()
        e.stopPropagation()
        if (!composing.current) close()
      }}
      onPointerDown={(e) => {
        if (e.target !== e.currentTarget) return
        const box = e.currentTarget.getBoundingClientRect()
        if (e.clientX < box.left || e.clientX > box.right || e.clientY < box.top || e.clientY > box.bottom)
          close()
      }}
    >
      <div className="qs-head">
        {archived ? <Archive size={16} /> : <Search size={16} />}
        <input
          className="j-query"
          data-initial-focus=""
          ref={input}
          role="combobox"
          autoComplete="off"
          aria-autocomplete="list"
          aria-expanded="true"
          aria-label={hint}
          aria-controls="qs-results"
          aria-activedescendant={index >= 0 ? 'qs-row-' + index : undefined}
          maxLength={4000}
          placeholder={hint}
          value={value}
          onCompositionStart={() => {
            composing.current = true
            reset()
          }}
          onCompositionEnd={(e) => {
            composing.current = false
            change(e.currentTarget.value)
          }}
          onChange={(e) => change(e.target.value)}
          onKeyDown={keyDown}
        />
        {value && (
          <button
            className="qs-clear"
            aria-label={t('清除搜索', 'Clear search')}
            onClick={() => {
              change('')
              input.current?.focus()
            }}
          >
            <CircleX size={15} />
          </button>
        )}
        <button className="qs-cancel" onClick={close}>
          {t('取消', 'Cancel')}
        </button>
      </div>
      <div
        className="qs-results"
        id="qs-results"
        ref={results}
        role="listbox"
        aria-label={label}
        aria-busy={waiting}
      >
        {rows.map(({ key, title, label, icon: Icon, kind, action, archived: original, done }, i) => (
          <div className="qs-row" key={key} data-quick-kind={kind} data-quick-id={key}>
            <button
              type="button"
              id={'qs-row-' + i}
              role="option"
              className="j-option"
              aria-selected={selected === key}
              onClick={() => {
                if (!pending && !composing.current) action()
              }}
            >
              <span aria-hidden="true" className="qs-icon">
                <Icon size={15} />
              </span>
              <span className={'truncate grow' + (done ? ' qs-finished' : '')}>{title}</span>
              {label && <small>{label}</small>}
            </button>
            {original && (
              <button
                type="button"
                className="j-btn qs-restore"
                disabled={!!pending}
                onClick={() => restore(original)}
              >
                {t('恢复', 'Restore')}
              </button>
            )}
          </div>
        ))}
        {!rows.length && !waiting && (
          <p className="qs-empty">{t('没有找到对话', 'No conversations found')}</p>
        )}
        {waiting && (
          <p className="qs-wait" role="status">
            {t('正在搜索…', 'Searching…')}
          </p>
        )}
      </div>
    </dialog>,
    document.body,
  )
}
