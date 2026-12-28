import { trackWorkDrag } from './WorkDrag'
import { TeamBoards } from './TeamBoards'
import React, { useEffect, useLayoutEffect, useState, useRef } from 'react'
import {
  X,
  Plus,
  Trash2,
  ArrowUp,
  ArrowDown,
  ArrowLeft,
  Rows2,
  ArrowRight,
  Columns2,
} from 'lucide-react'
import { Logo, Modal, useApp } from './Shared'
import { call, run, toast, labels, confirmTerminal, hostLabel } from './api'
import { Chat, flushDraft } from './Chat'
import './WorkLayout.css'
// The split group survives while a different tab is shown by itself. Keep
// navigation and pruning atomic to avoid ever focusing a removed conversation.
export function useWorkLayout(saved) {
  const [layout, update] = useState(
    () => saved ?? { tabs: [], focus: '', group: [], ratios: [], vertical: false },
  )
  const { tabs, focus, group, ratios, vertical } = layout
  const previous = useRef(layout)
  useLayoutEffect(() => {
    if (previous.current === layout) return
    previous.current = layout
    // IPC is ordered and synchronous on the storage side. No delayed write
    // to lose when the user reloads immediately after clicking a tab.
    void run('work.saveLayout', layout)
  }, [layout])
  const panes = React.useMemo(() => (group.includes(focus) ? group : focus ? [focus] : []), [group, focus])
  const select = React.useCallback((id) => {
    update((s) =>
      s.focus === id ? s : { ...s, focus: id, tabs: s.tabs.includes(id) ? s.tabs : [...s.tabs, id] },
    )
  }, [])
  const setTabs = React.useCallback((ids) => {
    update((s) => {
      const tabs = typeof ids === 'function' ? ids(s.tabs) : ids
      if (tabs === s.tabs) return s
      const members = s.group.filter((id) => tabs.includes(id))
      const group = members.length === s.group.length ? s.group : members.length > 1 ? members : []
      const focus = tabs.includes(s.focus) ? s.focus : members[0] || tabs.at(-1) || ''
      return { ...s, tabs, focus, group, ratios: group === s.group ? s.ratios : [] }
    })
  }, [])
  const setPanes = React.useCallback((ids) => {
    update((s) => ({
      ...s,
      group: ids.length > 1 ? ids : [],
      ratios: ids.length === s.group.length ? s.ratios : [],
    }))
  }, [])
  const size = React.useCallback((ratios) => update((s) => ({ ...s, ratios })), [])
  const orient = React.useCallback(
    (vertical) => update((s) => (s.vertical === vertical ? s : { ...s, vertical, ratios: [] })),
    [],
  )
  return { tabs, work: focus, select, panes, setTabs, setPanes, ratios, size, vertical, orient }
}

export function Team({ c, close }: any) {
  const { t, create, open, all, boot } = useApp()
  const [host, server] = useState('')
  const [id, pick] = useState(c?.initialBoard || c?.board || all.boards[0]?.id || ''),
    [name, set] = useState(''),
    [agent, choose] = useState('codex'),
    [title, rename] = useState('')
  const board = all.boards.find((b) => b.id === id)
  return (
    <Modal title={t('多智能体协作', 'Agent teams')} close={close}>
      <form
        className="j-form"
        onSubmit={async (e) => {
          e.preventDefault()
          if (!name.trim()) return
          const v = await run('chat.board', { title: name })
          if (v) {
            pick(v.id)
            set('')
            if (c?.work && c.id) {
              await flushDraft(c.id)
              await run('chat.edit', { id: c.id, patch: { board: v.id } })
            }
          }
        }}
      >
        <div className="j-line">
          <input
            className="grow"
            value={name}
            onChange={(e) => set(e.target.value)}
            placeholder={t('协作组名称', 'Team name')}
          />
          <button className="j-btn">
            <Plus />
            {t('创建组', 'New team')}
          </button>
        </div>
      </form>
      {board && (
        <>
          <div className="j-line">
            <select
              aria-label={t('切换协作组', 'Switch team')}
              className="grow"
              style={{ minWidth: 0 }}
              value={id}
              onChange={(e) => pick(e.target.value)}
            >
              {all.boards.map((b) => (
                <option key={b.id} value={b.id}>
                  {b.title}
                </option>
              ))}
            </select>
            <button
              className="ic"
              onClick={() => run('chat.board', { id, remove: true }).then((v) => v && pick(''))}
            >
              <Trash2 />
            </button>
          </div>
          <h3>{t('成员', 'Members')}</h3>
          {all.items
            .filter((a) => a.work && !a.mobile && !a.archived)
            .map((a) => (
              <div key={a.id} className="j-line">
                <button
                  className="j-flat grow truncate"
                  onClick={() => {
                    close()
                    open(a)
                  }}
                >
                  <Logo name={a.agent} size={18} />
                  {a.title || labels[a.agent]}
                </button>
                <button
                  className="j-btn"
                  onClick={async () => {
                    await flushDraft(a.id)
                    await run('chat.edit', { id: a.id, patch: { board: a.board === id ? '' : id } })
                  }}
                >
                  {a.board === id ? t('移出', 'Remove') : t('加入', 'Join')}
                </button>
              </div>
            ))}
          <form
            className="j-line"
            onSubmit={(e) => {
              e.preventDefault()
              const target = boot.settings.hosts.find((h) => JSON.stringify(h) === host)
              if (host && !target) return toast(t('主机已变更，请重新选择', 'Host changed. Select it again.'))
              create(true, { board: id, agent, title, host: target || null })
              close()
            }}
          >
            {!!boot.settings.hosts.length && (
              <select
                aria-label={t('成员主机', 'Member host')}
                style={{ maxWidth: '30%' }}
                value={host}
                onChange={(e) => {
                  server(e.target.value)
                  if (e.target.value !== '' && agent === 'dsh') choose('codex')
                }}
              >
                <option value="">{t('本机', 'Local')}</option>
                {boot.settings.hosts.map((h: any, i: number) => (
                  <option key={i} value={JSON.stringify(h)}>
                    {hostLabel(h)}
                  </option>
                ))}
              </select>
            )}
            <select value={agent} onChange={(e) => choose(e.target.value)}>
              {Object.entries(labels)
                .slice(0, 4)
                .filter(([k]) => !host || k !== 'dsh')
                .map(([k, l]) => (
                  <option value={k} key={k}>
                    {l}
                  </option>
                ))}
            </select>
            <input
              className="grow"
              style={{ minWidth: 0 }}
              placeholder={t('成员名称', 'Name')}
              value={title}
              onChange={(e) => rename(e.target.value)}
            />
            <button className="j-btn">
              <Plus />
              {t('新建', 'Add')}
            </button>
          </form>
          <TeamBoards board={board} key={board.id} t={t} actor={boot.settings.name || 'local'} />
        </>
      )}
    </Modal>
  )
}
// Mirror savedHost() identity rules for the warning banner. UUID-keyed profiles
// decouple host identity from cwd while legacy entries still require exact cwd.
function legacyTargetKey(h) {
  return JSON.stringify([
    h.host,
    h.user || '',
    Number(h.port) || null,
    h.identityFile || '',
    h.cwd || '.',
    h.proxyJump || '',
  ])
}
function targetKey(h) {
  if (h?.id) {
    return JSON.stringify([
      'id',
      h.id,
      h.host,
      h.user || '',
      Number(h.port) || null,
      h.identityFile || '',
      h.proxyJump || '',
    ])
  }
  return legacyTargetKey(h)
}
export function Work({ initial, active }: any) {
  const {
    all,
    t,
    current,
    boot,
    open,
    create,
    tabs,
    setTabs,
    panes,
    setPanes,
    overlay,
    ratios,
    size,
    vertical,
    orient,
  } = useApp()
  const [arranging, arrange] = useState(false)
  const [hover, over] = useState('')
  const root = useRef<HTMLDivElement>(null)
  const byId = React.useMemo(() => new Map<string, any>(all.items.map((c) => [c.id, c])), [all.items])
  const targets = React.useMemo(() => {
    const keys = new Set<string>()
    for (const h of boot.settings.hosts || []) {
      keys.add(targetKey(h))
      if (h?.id) keys.add(legacyTargetKey(h))
    }
    return keys
  }, [boot.settings.hosts])
  const get = (id) => byId.get(id)
  const chatTabs = tabs.map(get).filter(Boolean),
    visible = panes.map(get).filter(Boolean)
  const [held, hold] = useState<string[]>([])
  const keepAlive = React.useCallback((id) => hold((old) => (old.includes(id) ? old : [...old, id])), [])
  useEffect(
    () => hold((old) => (old.every((id) => tabs.includes(id)) ? old : old.filter((id) => tabs.includes(id)))),
    [tabs],
  )
  const mounted = [...visible, ...chatTabs.filter((c) => held.includes(c.id) && !panes.includes(c.id))]
  const widths = ratios.length === visible.length ? ratios : visible.map(() => 1 / visible.length)
  const release = useRef<() => void>(() => {})
  const tabList = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => () => release.current(), [active, panes, vertical, tabs])
  useEffect(() => {
    if (!active && arranging) arrange(false)
    if (!active || chatTabs.length < 2) return
    // A single tab already fits. Measure an overflowing tab strip once
    // after the synchronous route update, and cancel if the user left.
    const frame = requestAnimationFrame(() => {
      const list = tabList.current
      if (list && list.scrollWidth > list.clientWidth)
        list.querySelector('.picked')?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
    })
    return () => cancelAnimationFrame(frame)
  }, [active, current, chatTabs.length])
  function drag(e: React.PointerEvent<HTMLElement>, id: string) {
    trackWorkDrag(
      e,
      id,
      panes,
      vertical,
      over,
      (target) => {
        const right = target.edge === 'R' || target.edge === 'B'
        if (target.tab) dropTab(id, target.id, right)
        else positionTab(id, target.id, right, target.edge === 'T' || target.edge === 'B')
      },
      release,
    )
  }
  function positionTab(k: string, target: string, right: boolean, rows = vertical) {
    if (!tabs.includes(k) || !get(k) || !panes.includes(target) || target === k) return
    if (!panes.includes(k) && panes.length >= 3) {
      toast(t('最多同时打开三个分屏', 'Up to three panes'))
      return
    }
    const a = visible.map((c) => c.id).filter((id) => id !== k)
    a.splice(a.indexOf(target) + Number(right), 0, k)
    setPanes(a)
    orient(rows)
    open(get(k))
  }
  function dropTab(k: string, target: string, right: boolean) {
    if (!tabs.includes(k) || !tabs.includes(target) || target === k) return
    const a = tabs.filter((id) => id !== k)
    a.splice(a.indexOf(target) + Number(right), 0, k)
    setTabs(a)
    if (panes.includes(k) && panes.includes(target)) {
      const next = panes.filter((id) => id !== k)
      next.splice(next.indexOf(target) + Number(right), 0, k)
      setPanes(next)
    }
  }
  function remove(k, closeTab = true) {
    const rest = tabs.filter((v) => v !== k)
    const group = panes.filter((v) => v !== k)
    const remaining = group.length ? group : rest.slice(-1)
    if (closeTab) setTabs(rest)
    else setPanes(remaining)
    const next = remaining[Math.max(0, Math.min(remaining.length - 1, panes.indexOf(k)))]
    if ((k === current || !remaining.includes(current)) && next) open(get(next))
  }
  function span() {
    return (vertical ? root.current.clientHeight : root.current.clientWidth) - (visible.length - 1) * 7
  }
  function adjust(i, delta, span, initial) {
    if (span <= 0) return initial
    const a = [...initial],
      sum = a[i] + a[i + 1]
    const min = vertical ? 392 : Math.min(290, Math.max(215, 0.27 * span))
    const limit = Math.min(sum / 2, min / span)
    a[i] = Math.min(sum - limit, Math.max(limit, a[i] + delta / span))
    a[i + 1] = sum - a[i]
    return a
  }
  function resize(e, i) {
    if (e.button !== 0 || !root.current) return
    release.current()
    e.preventDefault()
    const axis = vertical ? 'clientY' : 'clientX'
    const start = e[axis],
      total = span()
    const nodes = Array.from(root.current.querySelectorAll<HTMLElement>(':scope > .pane'))
    let latest = widths
    const onmove = (v) => {
      if (v.pointerId !== e.pointerId) return
      latest = adjust(i, v[axis] - start, total, widths)
      // Local preview only. Avoid rerendering the chats and writing to
      // storage for every mouse sample during a resize.
      for (const pos of [i, i + 1]) nodes[pos].style.flexGrow = String(latest[pos])
    }
    const stop = (event?: Event) => {
      if (event instanceof PointerEvent && event.pointerId !== e.pointerId) return
      window.removeEventListener('pointermove', onmove)
      window.removeEventListener('pointerup', stop)
      window.removeEventListener('pointercancel', stop)
      window.removeEventListener('blur', stop)
      release.current = () => {}
      if (event?.type === 'pointerup' && latest !== widths) size(latest)
      else for (const pos of [i, i + 1]) nodes[pos].style.flexGrow = String(widths[pos])
    }
    release.current = stop
    window.addEventListener('pointermove', onmove)
    window.addEventListener('pointerup', stop)
    window.addEventListener('pointercancel', stop)
    window.addEventListener('blur', stop)
  }
  const paneOps = useRef({ drag, remove, open, current })
  paneOps.current = { drag, remove, open, current }
  const handlePaneDrag = React.useCallback(
    (e: React.PointerEvent<HTMLElement>, id: string) => paneOps.current.drag(e, id),
    [],
  )
  const handlePaneClose = React.useCallback((id: string) => paneOps.current.remove(id, false), [])
  const handlePaneFocus = React.useCallback(
    (chat: any) => {
      if (paneOps.current.current !== chat.id) paneOps.current.open(chat)
    },
    [],
  )
  return (
    <div className="workspace">
      <div className="j-line work-title">
        <h2>Work</h2>
        <span className="grow" />
        {!!visible.length && (
          <button className="j-flat" data-qa="arrange-work" onClick={() => arrange(true)}>
            <Columns2 size={15} />
            {t('分屏', 'Split view')}
          </button>
        )}
      </div>
      {active && arranging && (
        <Modal title={t('排列分屏', 'Arrange panes')} close={() => arrange(false)}>
          <section data-qa="pane-picker">
            <small>
              {t(
                '最多同时查看三个标签。拖到对话左右两侧可并排显示，拖到顶部或底部可上下排列。',
                'View up to three tabs. Drag to a side for columns, or to the top or bottom for rows.',
              )}
            </small>
            <div className="j-line work-direction">
              <button
                className="j-btn"
                data-orient="columns"
                aria-pressed={!vertical}
                onClick={() => orient(false)}
              >
                <Columns2 />
                {t('左右并排', 'Columns')}
              </button>
              <button
                className="j-btn"
                data-orient="rows"
                aria-pressed={vertical}
                onClick={() => orient(true)}
              >
                <Rows2 />
                {t('上下排列', 'Rows')}
              </button>
            </div>
            <h3>
              {t('当前分屏', 'Visible panes')} · {visible.length} / 3
            </h3>
            {visible.map((c, i) => (
              <div className="j-line j-option" key={c.id} data-pane={c.id}>
                <Logo name={c.agent} size={18} />
                <span className="grow truncate" title={c.title || labels[c.agent]}>
                  {c.title || labels[c.agent]}
                </span>
                <small>{c.id.slice(0, 6)}</small>
                <button
                  className="ic"
                  disabled={!i}
                  data-move="left"
                  aria-label={vertical ? t('上移', 'Move up') : t('左移', 'Move left')}
                  onClick={() => positionTab(c.id, visible[i - 1].id, false)}
                >
                  {vertical ? <ArrowUp /> : <ArrowLeft />}
                </button>
                <button
                  className="ic"
                  disabled={i === visible.length - 1}
                  data-move="right"
                  aria-label={vertical ? t('下移', 'Move down') : t('右移', 'Move right')}
                  onClick={() => positionTab(c.id, visible[i + 1].id, true)}
                >
                  {vertical ? <ArrowDown /> : <ArrowRight />}
                </button>
                <button
                  className="ic"
                  disabled={visible.length < 2}
                  data-move="hide"
                  aria-label={t('移出分屏', 'Hide pane')}
                  onClick={() => remove(c.id, false)}
                >
                  <X />
                </button>
              </div>
            ))}
            <h3>{t('其他标签', 'Other tabs')}</h3>
            {chatTabs
              .filter((c) => !panes.includes(c.id))
              .map((c) => (
                <button
                  className="j-line j-option"
                  key={c.id}
                  data-add-pane={c.id}
                  disabled={!visible.length || visible.length >= 3}
                  onClick={() => positionTab(c.id, visible.at(-1).id, true)}
                >
                  <Logo name={c.agent} size={18} />
                  <span className="grow truncate" title={c.title || labels[c.agent]}>
                    {c.title || labels[c.agent]}
                  </span>
                  <small>{c.id.slice(0, 6)}</small>
                  <Plus size={15} />
                </button>
              ))}
            {chatTabs.length === visible.length && (
              <p>
                {t(
                  '没有其他标签。新建或打开另一个 Work 对话即可添加。',
                  'Open another Work chat to add it here.',
                )}
              </p>
            )}
            <div className="j-line end">
              <button className="j-btn" disabled={visible.length < 2} onClick={() => size([])}>
                {vertical ? t('等高', 'Equal heights') : t('等宽', 'Equal widths')}
              </button>
              <button className="j-btn primary" onClick={() => arrange(false)}>
                {t('完成', 'Done')}
              </button>
            </div>
          </section>
        </Modal>
      )}
      <div className="work-tabs" role="tablist" aria-label={t('工作会话', 'Work sessions')} ref={tabList}>
        {chatTabs.map((c) => (
          <div
            key={c.id}
            data-tab={c.id}
            role="tab"
            aria-selected={current === c.id}
            title={c.title || labels[c.agent]}
            tabIndex={current === c.id ? 0 : -1}
            onKeyDown={(e) => {
              if (
                e.currentTarget !== e.target ||
                e.isDefaultPrevented() ||
                e.altKey ||
                e.ctrlKey ||
                e.metaKey
              )
                return
              const i = chatTabs.indexOf(c)
              if (e.key === 'F2') overlay('rename', c)
              else if (e.key === 'Enter' || e.key === ' ') open(c)
              else if (e.key === 'Delete') confirmTerminal(c.id, () => remove(c.id))
              else if (['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(e.key)) {
                const j =
                  e.key === 'Home'
                    ? 0
                    : e.key === 'End'
                      ? chatTabs.length - 1
                      : (i + (e.key === 'ArrowLeft' ? -1 : 1) + chatTabs.length) % chatTabs.length
                open(chatTabs[j])
                ;(tabList.current?.querySelectorAll('[data-tab]')[j] as HTMLElement)?.focus({
                  preventScroll: true,
                })
              } else return
              e.preventDefault()
            }}
            onAuxClick={(e) => {
              if (e.button === 1) confirmTerminal(c.id, () => remove(c.id))
            }}
            className={current === c.id ? 'picked' : ''}
            onPointerDown={(e) => drag(e, c.id)}
            onClick={() => open(c)}
            onDoubleClick={() => overlay('rename', c)}
          >
            <Logo name={c.agent} size={18} />
            <span className="truncate">{c.title || labels[c.agent]}</span>
            {all.running.includes(c.id) && (
              <i role="status" className="j-tab-live" aria-label={t('执行中', 'Running')} />
            )}
            <button
              className="ic"
              aria-label="Close tab"
              onClick={(e) => {
                e.stopPropagation()
                confirmTerminal(c.id, () => remove(c.id))
              }}
            >
              <X />
            </button>
          </div>
        ))}
        <button className="ic" aria-label="New work" onClick={() => create(true)}>
          <Plus />
        </button>
      </div>
      <div
        className="work-panes"
        ref={root}
        data-split={visible.length > 1 || undefined}
        data-rows={(vertical && visible.length > 1) || undefined}
      >
        {!visible.length && (
          <div className="j-center">
            <Logo name="codex" size={48} />
            <h2>{t('准备开始工作', 'Ready for work')}</h2>
            <div className="j-line">
              {Object.keys(labels)
                .filter((k) => k !== 'orca')
                .map((k) => (
                  <button className="j-btn" key={k} onClick={() => create(true, { agent: k })}>
                    <Logo name={k} />
                    {labels[k]}
                  </button>
                ))}
            </div>
          </div>
        )}
        {mounted.map((c, i) => (
          <React.Fragment key={c.id}>
            {i > 0 && i < visible.length && (
              <div
                className="divider"
                role="separator"
                aria-orientation={vertical ? 'horizontal' : 'vertical'}
                tabIndex={0}
                aria-label={t(vertical ? '调整分屏高度' : '调整分屏宽度', 'Resize pane')}
                onKeyDown={(e) => {
                  const keys = vertical ? ['ArrowUp', 'ArrowDown'] : ['ArrowLeft', 'ArrowRight']
                  if (keys.includes(e.key)) {
                    e.preventDefault()
                    size(adjust(i - 1, e.key === keys[0] ? -24 : 24, span(), widths))
                  } else if (e.key === 'Enter') size([])
                }}
                onPointerDown={(e) => resize(e, i - 1)}
                onDoubleClick={() => size([])}
              />
            )}
            <div
              hidden={i >= visible.length}
              inert={i >= visible.length}
              className={
                i >= visible.length ? 'parked-terminal' : 'pane ' + (current === c.id ? 'focused' : '')
              }
              style={{
                flex: (widths[i] || 0) + ' 1 0%',
                minWidth: vertical || visible.length === 1 ? 0 : 'clamp(215px, 27%, 290px)',
              }}
              data-work-id={c.id}
              onPointerDown={() => current !== c.id && open(c)}
              onFocusCapture={(e) => {
                // Tab and assistive technology can enter a different pane without a pointer.
                // React also bubbles events from detached popovers through this component.
                if (active && i < visible.length && current !== c.id && e.currentTarget.contains(e.target))
                  open(c)
              }}
            >
              {i < visible.length && c.host && !targets.has(targetKey(c.host)) && (
                <button
                  className="j-btn"
                  data-qa="work-host-unavailable"
                  style={{ margin: '4px 10px', flexShrink: 0, color: 'var(--accent)' }}
                  title={t(
                    '可继续查看历史和编辑草稿。请恢复原 SSH 配置或新建会话。',
                    'History and drafts are available. Restore the original SSH target or start a new chat.',
                  )}
                  onClick={() => overlay('settings', 'hosts')}
                >
                  <span className="truncate">
                    {t('原 SSH 配置已失效 · 查看设置', 'SSH target changed · Settings')}
                  </span>
                </button>
              )}
              <Chat
                c={c}
                split={visible.length > 1}
                onPaneDrag={handlePaneDrag}
                onPaneClose={handlePaneClose}
                onPaneFocus={handlePaneFocus}
                keepAlive={keepAlive}
                initial={c.id === current ? initial : ''}
                active={active && c.id === current}
                visible={active && i < visible.length}
              />
              {hover.startsWith(String(i)) && (
                <div className={'dropzone ' + hover[1]}>
                  <span className="dropzone-pill">
                    {hover[1] === 'T' || hover[1] === 'B' ? <Rows2 size={15} /> : <Columns2 size={15} />}
                    {hover[1] === 'T' || hover[1] === 'B'
                      ? t('上下分屏', 'Split vertically')
                      : t('左右分屏', 'Split side by side')}
                  </span>
                </div>
              )}
            </div>
          </React.Fragment>
        ))}
      </div>
    </div>
  )
}
