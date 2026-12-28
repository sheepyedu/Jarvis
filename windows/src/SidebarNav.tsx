import React, { createContext, useContext, useState, useRef, useEffect } from 'react'
import {
  ArrowDown,
  ArrowUp,
  BookOpen,
  CheckCircle2,
  Folder,
  GripVertical,
  Layers,
  Leaf,
  LayoutGrid,
  Lock,
  Minus,
  Plus,
  Sparkles,
  SquareTerminal,
  Users,
  PanelLeftOpen,
  PanelLeftClose,
} from 'lucide-react'
import { call, navigate, on, toast } from './api'
import { Modal, useApp } from './Shared'
import './SidebarNav.css'

const links = {
  chat: ['Jarvis', 'Jarvis', Sparkles],
  memory: ['记忆', 'Memory', Layers],
  connectors: ['连接器', 'Connectors', LayoutGrid],
  work: ['Work', 'Work', SquareTerminal],
  'memory.people': ['人物', 'People', Users, '#8b72da'],
  'memory.projects': ['项目', 'Projects', Folder, '#439ce1'],
  'memory.tasks': ['任务', 'Tasks', CheckCircle2, '#ee9638'],
  'memory.knowledge': ['知识', 'Knowledge', BookOpen, '#cc668b'],
  'memory.life': ['生活', 'Life', Leaf, '#32b298'],
} as const
type Key = keyof typeof links
const keys = Object.keys(links) as Key[]
const defaults = keys.filter((k) => !k.includes('.'))
const isTopic = (k: Key) => k.startsWith('memory.')
function layout(raw: unknown): Key[] {
  if (!Array.isArray(raw)) return defaults
  const clean = Array.from(new Set<Key>(raw.filter((k) => typeof k === 'string' && Object.hasOwn(links, k))))
  return clean.includes('chat') ? clean : defaults
}
function toggle(list: Key[], key: Key) {
  if (key === 'chat' || !keys.includes(key)) return list
  if (list.includes(key)) return list.filter((v) => v !== key)
  const anchor = list.findLastIndex((v) => v === 'memory' || isTopic(v))
  if (!isTopic(key) || anchor < 0) return [...list, key]
  return [...list.slice(0, anchor + 1), key, ...list.slice(anchor + 1)]
}
const Label = React.memo(function Label({
  id,
  t,
  showSub = false,
}: {
  id: Key
  t: any
  showSub?: boolean
}) {
  const [zh, en, Icon, color] = links[id]
  return (
    <>
      {color ? (
        <span
          className="j-topic-badge"
          style={{ '--badge-color': color } as React.CSSProperties}
          aria-hidden="true"
        >
          <Icon size={12} strokeWidth={2.4} />
        </span>
      ) : (
        <Icon size={18} />
      )}
      <span className="truncate">{t(zh, en)}</span>
      {showSub && color && <small className="j-link-sub">{t('记忆', 'Memory')}</small>}
    </>
  )
})
type NavSettings = { t: any; visible: Key[] }
export const SidebarSettings = createContext<NavSettings | null>(null)
export function useSidebarSettings(boot, t) {
  return React.useMemo(() => ({ visible: layout(boot.settings.sidebar), t }), [boot.settings.sidebar, t])
}
export function TopicPin({ id }: { id: string }) {
  const settings = useContext(SidebarSettings)
  const [busy, setBusy] = useState(false)
  const key = ('memory.' + id) as Key
  if (!settings || !isTopic(key) || !keys.includes(key)) return null
  const { visible, t } = settings
  const pinned = visible.includes(key)
  const label = pinned ? t('从侧边栏移除', 'Remove from sidebar') : t('添加到侧边栏', 'Add to sidebar')
  const Icon = pinned ? PanelLeftClose : PanelLeftOpen
  return (
    <button
      type="button"
      className="ic j-topic-pin"
      disabled={busy}
      aria-pressed={pinned}
      title={label}
      aria-label={label}
      data-pin={id}
      onClick={async () => {
        setBusy(true)
        try {
          await call('preferences', { sidebar: toggle(visible, key) })
          const name = t(links[key][0], links[key][1])
          toast(
            pinned
              ? t('已从侧边栏移除「' + name + '」', 'Removed ' + name + ' from the sidebar')
              : t('已将「' + name + '」添加到侧边栏', 'Added ' + name + ' to the sidebar'),
          )
        } catch (e) {
          toast(e)
        } finally {
          setBusy(false)
        }
      }}
    >
      <Icon size={16} />
    </button>
  )
}
export function SidebarNav({ topic }: { topic: string }) {
  const { t, visible } = useContext(SidebarSettings)
  const { page } = useApp()
  const selected =
    page === 'memory' && visible.includes(('memory.' + topic) as Key)
      ? 'memory.' + topic
      : ['review', 'todos', 'dream'].includes(page)
        ? 'chat'
        : page
  const nav = useRef<HTMLElement>(null)
  useEffect(() => {
    // Four default links always fit. Defer the optional scroll until
    // layout settles rather than forcing an immediate read on navigation.
    if (visible.length <= 5) return
    const frame = requestAnimationFrame(() => {
      const el = nav.current?.querySelector('[aria-current=page]') as HTMLElement
      if (el && nav.current.scrollHeight > nav.current.clientHeight) el.scrollIntoView({ block: 'nearest' })
    })
    return () => cancelAnimationFrame(frame)
  }, [selected, visible])
  return (
    <nav ref={nav} aria-label={t('主导航', 'Navigation')}>
      {visible.map((k, i) => (
        <button
          type="button"
          key={k}
          className={'j-nav ' + (k === selected ? 'active' : '')}
          aria-current={k === selected ? 'page' : undefined}
          data-page={k}
          aria-keyshortcuts={'Control+' + (i + 1)}
          title={t(links[k][0], links[k][1]) + ' · Ctrl+' + (i + 1)}
          onClick={() => sideRoute(k, page === 'memory' ? topic : '')}
        >
          <Label id={k} t={t} />
        </button>
      ))}
    </nav>
  )
}
export function SidebarEditor({ close }: { close: () => void }) {
  const { t, visible } = useContext(SidebarSettings)
  const [draft, change] = useState(visible)
  const [busy, saving] = useState(false)
  const [hover, mark] = useState<Key | null>(null)
  const source = useRef<Key | null>(null)
  const pending = useRef(false)
  const done = async () => {
    if (pending.current) return
    pending.current = true
    saving(true)
    try {
      await call('preferences', { sidebar: draft })
      close()
    } catch (e) {
      toast(e)
    } finally {
      pending.current = false
      saving(false)
    }
  }
  const move = (id: Key, at: number) => {
    if (at < 0 || at >= draft.length || !draft.includes(id)) return
    const copy = draft.filter((v) => v !== id)
    copy.splice(at, 0, id)
    change(copy)
  }
  const hidden = keys.filter((k) => !draft.includes(k))
  const row = (id: Key, i: number, shown: boolean) => {
    const name = t(links[id][0], links[id][1])
    const tint = links[id][3]
    return (
      <div
        key={id}
        className={'j-link-row j-line' + (hover === id ? ' j-insert' : '')}
        data-link={id}
        onDragOver={(e) => {
          if (!shown || !source.current || source.current === id) return
          e.preventDefault()
          e.dataTransfer.dropEffect = 'move'
          mark(id)
        }}
        onDrop={(e) => {
          if (!shown || !source.current) return
          e.preventDefault()
          if (e.dataTransfer.getData('application/x-jarvis-sidebar') === source.current)
            move(source.current, i)
          source.current = null
          mark(null)
        }}
      >
        {shown && (
          <span
            aria-hidden="true"
            draggable
            className="j-grip"
            onDragStart={(e) => {
              source.current = id
              e.dataTransfer.setData('application/x-jarvis-sidebar', id)
              e.dataTransfer.effectAllowed = 'move'
            }}
            onDragEnd={() => {
              source.current = null
              mark(null)
            }}
          >
            <GripVertical size={16} />
          </span>
        )}
        <Label id={id} t={t} showSub />
        <span className="grow" />
        {shown && (
          <>
            <button
              type="button"
              className="ic"
              data-step="up"
              aria-label={t('上移', 'Move up') + ' ' + name}
              disabled={busy || !i}
              onClick={() => move(id, i - 1)}
            >
              <ArrowUp size={15} />
            </button>
            <button
              type="button"
              className="ic"
              data-step="down"
              aria-label={t('下移', 'Move down') + ' ' + name}
              disabled={busy || i === draft.length - 1}
              onClick={() => move(id, i + 1)}
            >
              <ArrowDown size={15} />
            </button>
          </>
        )}
        {id === 'chat' ? (
          <button
            type="button"
            className="ic j-link-lock"
            data-step="remove"
            disabled
            aria-label={t('保留首页入口', 'Home stays visible')}
            title={t('保留首页入口', 'Home stays visible')}
          >
            <Lock size={14} />
          </button>
        ) : (
          <button
            type="button"
            className={'ic ' + (shown ? 'j-link-remove' : 'j-add j-add-circle')}
            data-step={shown ? 'remove' : 'add'}
            disabled={busy}
            style={!shown ? ({ '--row-tint': tint || 'var(--blue)' } as React.CSSProperties) : undefined}
            aria-label={(shown ? t('移除', 'Remove') : t('添加', 'Add')) + ' ' + name}
            onClick={() => change(toggle(draft, id))}
          >
            {shown ? <Minus size={14} /> : <Plus size={13} strokeWidth={2.8} />}
          </button>
        )}
      </div>
    )
  }
  return (
    <Modal
      symbol={<PanelLeftOpen />}
      title={t('编辑侧边栏', 'Edit sidebar')}
      hideClose
      close={() => !pending.current && close()}
    >
      <form
        className="j-nav-editor"
        onSubmit={(e) => {
          e.preventDefault()
          void done()
        }}
      >
        <p>
          {t(
            '拖动手柄或用箭头排序。隐藏入口不会删除数据。',
            'Drag the handles or use the arrows to reorder. Hiding a link keeps your data.',
          )}
        </p>
        <div className="j-order-scroll" tabIndex={0} data-initial-focus="">
          <h4>{t('在侧边栏中', 'In sidebar')}</h4>
          <div data-group="visible">{draft.map((k, i) => row(k, i, true))}</div>
          {hidden.length > 0 && (
            <>
              <h4>{t('可添加', 'Available')}</h4>
              <div data-group="hidden">{hidden.map((k, i) => row(k, i, false))}</div>
            </>
          )}
        </div>
        <footer className="j-line">
          <button
            className="j-flat"
            type="button"
            disabled={busy || defaults.join() === draft.join()}
            data-step="reset"
            onClick={() => change(defaults)}
          >
            {t('恢复默认', 'Restore defaults')}
          </button>
          <span className="grow" />
          <button type="button" className="j-btn" disabled={busy} onClick={close}>
            {t('取消', 'Cancel')}
          </button>
          <button type="submit" className="j-btn j-done-pill" disabled={busy}>
            {t('完成', 'Done')}
          </button>
        </footer>
      </form>
    </Modal>
  )
}

export function useCodexFooterStatus(boot: any, t: any) {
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
  return React.useMemo(() => {
    const account = codex?.account || boot?.account || null
    const signedIn =
      typeof codex?.signedIn === 'boolean'
        ? codex.signedIn
        : typeof account?.signedIn === 'boolean'
          ? account.signedIn
          : null
    if (signedIn === true) {
      const plan = account?.plan ? ` · ${account.plan}` : ''
      const email = !plan && account?.email ? ` · ${account.email}` : ''
      return {
        tone: 'ok' as const,
        signedIn: true,
        label: `Codex${plan || email || ' · ' + t('已登录', 'Signed in')}`,
      }
    }
    if (signedIn === false) {
      return {
        tone: 'warn' as const,
        signedIn: false,
        label: `Codex · ${t('请登录', 'Sign in')}`,
      }
    }
    if (codex?.hasKey) {
      return {
        tone: 'ok' as const,
        signedIn: true,
        label: `Codex · Responses API`,
      }
    }
    if (codex?.simulated || boot?.sandbox) {
      return {
        tone: 'ok' as const,
        signedIn: true,
        label: `Codex · QA`,
      }
    }
    if (codex?.installed) {
      return {
        tone: 'ok' as const,
        signedIn: true,
        label: `Codex · ${codex.model || t('已就绪', 'Ready')}`,
      }
    }
    if (codex && !codex.installed) {
      return {
        tone: 'warn' as const,
        signedIn: false,
        label: `Codex · ${t('未检测 CLI', 'CLI unavailable')}`,
      }
    }
    return {
      tone: 'muted' as const,
      signedIn: null,
      label: t('账户设置', 'Account'),
    }
  }, [boot?.account, boot?.sandbox, codex, t])
}

export function sideRoute(k: Key, topic: string) {
  if (isTopic(k)) navigate('memory', { sidebarTopic: k.slice(7) })
  else if (k === 'memory' && topic) navigate('memory', { sidebarTopic: 'all' })
  else navigate(k)
}

export const SidebarResize = React.memo(function SidebarResize({ width, t }: { width: number; t: any }) {
  const [limit, setLimit] = useState(() => maxWidth())
  const drag = useRef<{ id: number; x: number; start: number; value: number; frame?: number }>(null)
  const handle = useRef<HTMLDivElement>(null)
  function maxWidth() {
    return Math.max(204, Math.min(420, window.innerWidth - 661))
  }
  const fit = (n: number) => Math.round(Math.min(limit, Math.max(204, n)))
  // This is the only width editor. A new key repeat may arrive before
  // the previous preference message makes the round trip through IPC.
  const preferred = useRef(width || 230)
  const persisted = useRef(width || 230)
  const revision = useRef(0)
  const value = fit(preferred.current)
  function assign(n: number) {
    const el = handle.current
    if (!el) return
    el.parentElement.style.setProperty('--rail-size', fit(n) + 'px')
    el.setAttribute('aria-valuenow', String(fit(n)))
  }
  const save = (n: number) => {
    const next = fit(n)
    const request = ++revision.current
    preferred.current = next
    assign(next)
    call('preferences', { sidebarWidth: next })
      .then(() => {
        persisted.current = next
      })
      .catch((e) => {
        if (request !== revision.current) return
        preferred.current = persisted.current
        if (!drag.current) assign(preferred.current)
        toast(e)
      })
  }
  useEffect(() => {
    const resize = () => setLimit(maxWidth())
    window.addEventListener('resize', resize)
    return () => {
      window.removeEventListener('resize', resize)
      if (drag.current) cancelAnimationFrame(drag.current.frame)
    }
  }, [])
  React.useLayoutEffect(() => {
    if (!drag.current) assign(preferred.current)
  }, [width, limit])
  function finish(e, ok: boolean) {
    const p = drag.current
    if (!p || p.id !== e.pointerId) return
    cancelAnimationFrame(p.frame)
    drag.current = null
    if (ok && Math.abs(p.value - p.start) > 0) save(p.value)
    else assign(preferred.current)
  }
  const hint = t('拖动调整侧边栏宽度，双击还原', 'Drag to resize the sidebar. Double-click to reset.')
  return (
    <div
      ref={handle}
      role="separator"
      data-qa="sidebar-resize"
      className="j-rail-resize"
      tabIndex={0}
      aria-orientation="vertical"
      aria-label={hint}
      aria-valuemin={204}
      aria-valuemax={limit}
      aria-valuenow={value}
      title={hint}
      onKeyDown={(e) => {
        if (['ArrowLeft', 'ArrowRight', 'Enter', 'Home', 'End'].includes(e.key)) {
          e.preventDefault()
          save(
            e.key === 'Enter'
              ? 230
              : e.key === 'Home'
                ? 204
                : e.key === 'End'
                  ? limit
                  : fit(preferred.current) + (e.key === 'ArrowRight' ? 12 : -12),
          )
        }
      }}
      onDoubleClick={() => save(230)}
      onPointerDown={(e) => {
        if (e.button || drag.current) return
        e.currentTarget.setPointerCapture(e.pointerId)
        const start = fit(preferred.current)
        drag.current = { id: e.pointerId, x: e.clientX, start, value: start }
      }}
      onPointerMove={(e) => {
        const p = drag.current
        if (!p || p.id !== e.pointerId) return
        p.value = fit(p.start + e.clientX - p.x)
        if (!p.frame)
          p.frame = requestAnimationFrame(() => {
            p.frame = 0
            assign(p.value)
          })
      }}
      onPointerUp={(e) => finish(e, true)}
      onPointerCancel={(e) => finish(e, false)}
      onLostPointerCapture={(e) => finish(e, false)}
    />
  )
})
