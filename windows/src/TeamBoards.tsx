import React, { useMemo, useState } from 'react'
import {
  AlertTriangle,
  ArrowUp,
  CheckCheck,
  ClipboardList,
  Download,
  GitBranch,
  Plus,
  RefreshCw,
  Send,
  Server,
  SquarePen,
  Users,
} from 'lucide-react'
import { call, toast } from './api'
import { Modal, useApp, Logo } from './Shared'
import './TeamBoards.css'

interface SectionConflict {
  section: string
  expectedRev: number
  actualBase: number
  currentBody: string
  currentAuthor: string
}

function unreadCountForDoc(doc: any, actor: string) {
  if (!doc) return 0
  const effectiveActor = actor || 'local'
  const acked =
    doc.acks && Number.isInteger(doc.acks[effectiveActor]) ? doc.acks[effectiveActor] : 0
  const revs = Array.isArray(doc.revisions) ? doc.revisions : []
  if (revs.length > 0) {
    return revs.filter((r: any) => r.rev > acked && r.author !== effectiveActor).length
  }
  return 0
}

export function TeamBoards({ board, t, actor = '' }: any) {
  const effectiveActor = actor || 'local'
  const [selected, pick] = useState(board.id)
  const [syncedDocs, setSyncedDocs] = useState<Record<string, any>>({})
  const docs = [{ ...board, title: board.boardTitle || board.title }, ...(board.documents || [])]
  const rawDoc = docs.find((d) => d.id === selected)
  const syncedDoc = syncedDocs[selected]
  const doc = useMemo(() => {
    if (!rawDoc) return syncedDoc || null
    if (!syncedDoc) return rawDoc
    return (syncedDoc.rev || 0) >= (rawDoc.rev || 0) ? { ...rawDoc, ...syncedDoc } : rawDoc
  }, [rawDoc, syncedDoc])
  const [mode, setMode] = useState('')
  const [title, setTitle] = useState('')
  const [topics, setTopics] = useState('')
  const [section, filter] = useState('')
  const [drafts, update] = useState<Record<string, string>>({})
  const [busy, setBusy] = useState(false)
  const [limit, show] = useState(50)

  // Multi-section versioned editor + conflict protection state
  const [editingSection, setEditingSection] = useState<string | null>(null)
  const [sectionDraft, setSectionDraft] = useState('')
  const [sectionBaseRev, setSectionBaseRev] = useState(0)
  const [conflict, setConflict] = useState<SectionConflict | null>(null)
  const [exportedMd, setExportedMd] = useState<string | null>(null)
  const [lastSyncedAt, setLastSyncedAt] = useState<number>(0)

  const key = JSON.stringify([board.id, selected, section])
  const text = drafts[key] || ''
  const draft = (value: string) => update((prior) => ({ ...prior, [key]: value }))
  const options: string[] = doc?.sections || []
  const posts = (doc?.posts || []).filter((p: any) => !section || p.section === section)
  const sectionState: Record<string, { body: string; rev: number; author: string; updatedAt: number }> =
    doc?.sectionState || {}
  const docRev: number = Number(doc?.rev || 0)
  const unread = useMemo(() => unreadCountForDoc(doc, effectiveActor), [doc, effectiveActor])

  const visibleSections = useMemo(() => {
    const baseList = options.length ? options : Object.keys(sectionState)
    return section ? baseList.filter((s) => s === section) : baseList
  }, [options, sectionState, section])

  function switchBoard(id: string) {
    pick(id)
    filter('')
    setMode('')
    setTitle('')
    setTopics('')
    setEditingSection(null)
    setConflict(null)
    show(50)
  }

  function startEditSection(secName: string) {
    const st = sectionState[secName]
    setEditingSection(secName)
    setSectionBaseRev(st?.rev ?? 0)
    setSectionDraft(st?.body || '')
    setConflict(null)
  }

  async function saveSection(e: React.FormEvent) {
    e.preventDefault()
    if (!editingSection || busy || !doc) return
    setBusy(true)
    setConflict(null)
    try {
      const res = await call('board.updateSection', {
        id: board.id,
        document: selected,
        section: editingSection,
        base: sectionBaseRev,
        body: sectionDraft,
        request: crypto.randomUUID(),
      })
      if (res?.conflict) {
        setConflict({
          section: editingSection,
          expectedRev: res.expectedRev,
          actualBase: res.actualBase,
          currentBody: res.currentBody || '',
          currentAuthor: res.currentAuthor || '',
        })
      } else {
        setSyncedDocs((prev) => {
          const next = { ...prev }
          delete next[selected]
          return next
        })
        setEditingSection(null)
        setConflict(null)
      }
    } catch (err) {
      toast(err)
    } finally {
      setBusy(false)
    }
  }

  async function ackRead() {
    if (busy || !doc) return
    setBusy(true)
    try {
      const res = await call('board.ack', {
        id: board.id,
        document: selected,
        actor: effectiveActor,
        through: docRev,
      })
      setSyncedDocs((prev) => {
        const cur = prev[selected]
        if (!cur) return prev
        return {
          ...prev,
          [selected]: {
            ...cur,
            acks: { ...(cur.acks || {}), [effectiveActor]: res?.through ?? docRev },
          },
        }
      })
    } catch (err) {
      toast(err)
    } finally {
      setBusy(false)
    }
  }

  async function syncAndExport(exportOnly: boolean) {
    if (busy || !doc) return
    setBusy(true)
    try {
      if (exportOnly) {
        const res = await call('board.export', { id: board.id, document: selected })
        const md = res?.markdown || ''
        setExportedMd(md)
        try {
          await navigator.clipboard.writeText(md)
          toast(t('已复制 Markdown 到剪贴板', 'Markdown copied to clipboard'))
        } catch {}
      } else {
        const res = await call('board.read', { id: board.id, document: selected })
        if (res && typeof res === 'object') {
          setSyncedDocs((prev) => ({ ...prev, [selected]: res }))
        }
        setLastSyncedAt(Date.now())
      }
    } catch (err) {
      toast(err)
    } finally {
      setBusy(false)
    }
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault()
    if (busy) return
    const id = board.id
    setBusy(true)
    try {
      if (mode) {
        if (!title.trim()) return
        if (mode === 'create') {
          const sections = Array.from(
            new Set(
              topics
                .split(/[，,\n]/)
                .map((s) => s.trim())
                .filter(Boolean),
            ),
          )
          const added = await call('chat.board', { id, title: title.trim(), sections, createDocument: true })
          switchBoard(added.id)
        } else {
          await call('chat.board', { id, title: title.trim(), document: selected })
          setMode('')
        }
      } else if (text.trim() && doc) {
        await call('chat.board', { id, document: selected, ...(section ? { section } : {}), text })
        draft('')
      }
    } catch (err) {
      toast(err)
    } finally {
      setBusy(false)
    }
  }

  return (
    <section className="j-team-boards" data-qa="team-boards">
      <div className="j-line">
        <h3 className="grow">
          {t('公告板', 'Bulletin board')}
          {docRev > 0 && <span className="j-rev-pill">rev {docRev}</span>}
          {unread > 0 && (
            <span className="j-unread-badge" data-qa="board-unread">
              {unread} {t('未读', 'unread')}
            </span>
          )}
        </h3>
        {unread > 0 && (
          <button
            type="button"
            className="j-btn"
            disabled={busy || !doc}
            data-qa="board-ack"
            title={t('标记当前版本已读', 'Mark current revision read')}
            onClick={() => void ackRead()}
          >
            <CheckCheck size={14} />
            {t('已读', 'Ack')}
          </button>
        )}
        <button
          type="button"
          className="ic"
          disabled={busy || !doc}
          title={t('刷新同步', 'Sync board')}
          aria-label={t('刷新同步', 'Sync board')}
          onClick={() => void syncAndExport(false)}
        >
          <RefreshCw size={14} />
        </button>
        <button
          type="button"
          className="ic"
          disabled={busy || !doc}
          data-qa="board-export"
          title={t('导出 Markdown', 'Export Markdown')}
          aria-label={t('导出 Markdown', 'Export Markdown')}
          onClick={() => void syncAndExport(true)}
        >
          <Download size={14} />
        </button>
        <button
          type="button"
          className="ic"
          disabled={busy || !doc}
          aria-label={t('重命名公告板', 'Rename board')}
          onClick={() => {
            setMode('rename')
            setTitle(doc.title)
          }}
        >
          <SquarePen />
        </button>
        <button
          type="button"
          className="j-btn"
          disabled={busy}
          data-qa="add-board"
          onClick={() => {
            setTitle('')
            setTopics('')
            setMode('create')
          }}
        >
          <Plus />
          {t('新建公告板', 'New board')}
        </button>
      </div>
      <div className="j-line">
        <select
          className="grow"
          data-qa="pick-board"
          aria-label={t('选择公告板', 'Select board')}
          value={selected}
          disabled={busy || !!mode}
          onChange={(e) => switchBoard(e.target.value)}
        >
          {!doc && <option value={selected}>{t('正在更新…', 'Refreshing…')}</option>}
          {docs.map((d: any, i: number) => {
            const merged = syncedDocs[d.id] && (syncedDocs[d.id].rev || 0) >= (d.rev || 0) ? { ...d, ...syncedDocs[d.id] } : d
            const count = unreadCountForDoc(merged, effectiveActor)
            return (
              <option key={d.id} value={d.id}>
                {i === 0 ? t('主板 · ', 'Main · ') : ''}
                {d.title}
                {count > 0 ? ` (${count})` : ''}
              </option>
            )
          })}
        </select>
        {!!options.length && (
          <select
            data-qa="pick-section"
            aria-label={t('分区', 'Section')}
            value={section}
            disabled={busy || !!mode}
            onChange={(e) => {
              filter(e.target.value)
              show(50)
            }}
          >
            <option value="">{t('全部分区', 'All sections')}</option>
            {options.map((s) => (
              <option key={s} value={s}>
                {s}
              </option>
            ))}
          </select>
        )}
      </div>
      {mode ? (
        <form className="j-board-edit" onSubmit={submit}>
          <input
            data-qa="board-title"
            autoFocus
            required
            disabled={busy}
            value={title}
            onChange={(e) => setTitle(e.target.value)}
            placeholder={t('公告板名称', 'Board name')}
            aria-label={t('公告板名称', 'Board name')}
          />
          {mode === 'create' && (
            <input
              data-qa="board-sections"
              value={topics}
              disabled={busy}
              onChange={(e) => setTopics(e.target.value)}
              placeholder={t('可选分区，用逗号分隔', 'Optional sections, separated by commas')}
              aria-label={t('分区名称', 'Section names')}
            />
          )}
          <div className="j-line end">
            <button type="button" className="j-flat" disabled={busy} onClick={() => setMode('')}>
              {t('取消', 'Cancel')}
            </button>
            <button type="submit" className="j-btn primary" disabled={busy || !title.trim()}>
              {t('保存', 'Save')}
            </button>
          </div>
        </form>
      ) : (
        <>
          <small>
            {t(
              '同组成员可以共同编辑分区并查看版本历史。请勿发布私密内容。',
              'Members collaborate on versioned sections and updates. Keep private information out of posts.',
            )}
            {lastSyncedAt > 0 && ` · ${t('已同步', 'Synced')} ${new Date(lastSyncedAt).toLocaleTimeString()}`}
          </small>

          {visibleSections.length > 0 && (
            <div className="j-board-sections" data-qa="board-sections-grid">
              {visibleSections.map((secName) => {
                const st = sectionState[secName]
                const isEditing = editingSection === secName
                return (
                  <div key={secName} className="j-section-card" data-section={secName}>
                    <div className="j-section-head">
                      <b className="truncate">{secName}</b>
                      <span className="j-rev-pill">rev {st?.rev ?? 0}</span>
                      {st?.author && (
                        <small className="truncate">
                          {st.author} · {new Date(st.updatedAt).toLocaleTimeString()}
                        </small>
                      )}
                      <span className="grow" />
                      {!isEditing && (
                        <button
                          type="button"
                          className="j-flat"
                          disabled={busy}
                          onClick={() => startEditSection(secName)}
                        >
                          <SquarePen size={13} />
                          {t('编辑分区', 'Edit')}
                        </button>
                      )}
                    </div>
                    {isEditing ? (
                      <form className="j-section-form" onSubmit={saveSection}>
                        <textarea
                          value={sectionDraft}
                          onChange={(e) => setSectionDraft(e.target.value)}
                          rows={4}
                          disabled={busy}
                          placeholder={t('输入分区内容（支持 Markdown）…', 'Write section content (Markdown)…')}
                        />
                        {conflict && conflict.section === secName && (
                          <div className="j-section-conflict" role="alert" data-qa="section-conflict">
                            <div className="j-line">
                              <AlertTriangle size={14} />
                              <b>
                                {t(
                                  `版本冲突：远端已更新至 rev ${conflict.expectedRev}（基于 rev ${conflict.actualBase}）`,
                                  `Version conflict: updated to rev ${conflict.expectedRev} (your base was rev ${conflict.actualBase})`,
                                )}
                              </b>
                            </div>
                            <small>
                              {conflict.currentAuthor
                                ? `${t('最新编辑者', 'Latest author')}: ${conflict.currentAuthor}`
                                : ''}
                            </small>
                            <pre className="j-conflict-preview">{conflict.currentBody || t('（空）', '(empty)')}</pre>
                            <div className="j-line end">
                              <button
                                type="button"
                                className="j-btn"
                                onClick={() => {
                                  setSectionBaseRev(conflict.expectedRev)
                                  setConflict(null)
                                }}
                              >
                                {t('保留草稿并基于最新版保存', 'Keep my draft on latest rev')}
                              </button>
                              <button
                                type="button"
                                className="j-btn primary"
                                onClick={() => {
                                  setSectionDraft(conflict.currentBody)
                                  setSectionBaseRev(conflict.expectedRev)
                                  setConflict(null)
                                }}
                              >
                                {t('采用最新内容', 'Use latest')}
                              </button>
                            </div>
                          </div>
                        )}
                        <div className="j-line end">
                          <button
                            type="button"
                            className="j-flat"
                            disabled={busy}
                            onClick={() => {
                              setEditingSection(null)
                              setConflict(null)
                            }}
                          >
                            {t('取消', 'Cancel')}
                          </button>
                          <button type="submit" className="j-btn primary" disabled={busy}>
                            {t('保存分区', 'Save section')}
                          </button>
                        </div>
                      </form>
                    ) : (
                      <div className="j-section-body">
                        {st?.body ? (
                          st.body
                        ) : (
                          <small>{t('暂无内容，点击「编辑分区」添加。', 'No content yet. Click Edit to write.')}</small>
                        )}
                      </div>
                    )}
                  </div>
                )
              })}
            </div>
          )}

          {posts.length > limit && (
            <button type="button" className="j-btn" onClick={() => show((n) => n + 50)}>
              {t('更早的进展', 'Earlier updates')} · {posts.length - limit}
            </button>
          )}
          {posts.slice(-limit).map((a: any) => (
            <div key={a.id} className="j-post">
              <small>
                {a.section && a.section + ' · '}
                {a.rev ? `rev ${a.rev} · ` : ''}
                {a.author} · {new Date(a.at).toLocaleString()}
              </small>
              <div>{a.text}</div>
            </div>
          ))}
          <form className="j-line" onSubmit={submit}>
            <input
              disabled={!doc || busy}
              className="grow"
              data-qa="board-post"
              value={text}
              onChange={(e) => draft(e.target.value)}
              placeholder={t('同步进展…', 'Post an update…')}
              aria-label={t('同步进展', 'Post an update')}
            />
            <button
              className="j-send"
              aria-label={t('发布进展', 'Post')}
              disabled={busy || !doc || !text.trim()}
            >
              <ArrowUp />
            </button>
          </form>
        </>
      )}

      {exportedMd !== null && (
        <Modal title={t('Markdown 导出', 'Markdown export')} close={() => setExportedMd(null)}>
          <div style={{ display: 'grid', gap: 10 }}>
            <textarea
              readOnly
              rows={12}
              value={exportedMd}
              style={{ width: '100%', fontFamily: 'monospace', fontSize: 12, padding: 10 }}
            />
            <div className="j-line end">
              <button
                type="button"
                className="j-btn primary"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(exportedMd)
                    toast(t('已复制', 'Copied'))
                  } catch {}
                }}
              >
                {t('复制 Markdown', 'Copy Markdown')}
              </button>
            </div>
          </div>
        </Modal>
      )}
    </section>
  )
}

// Browsing a board is not a grant of access to the active assistant. Membership
// changes only through Team or explicit creation of a team for this conversation.
export function SharedBoard({ c, close }: any) {
  const { all, overlay, open, t } = useApp()
  const [selected, select] = useState('')
  const [name, editName] = useState('')
  const [pending, wait] = useState(false)
  const [peerTarget, setPeerTarget] = useState('')
  const [peerText, setPeerText] = useState('')
  const [peerReceipt, setPeerReceipt] = useState('')
  const current = all.items.find((x: any) => x.id === c?.id)
  const runningSet = useMemo(() => new Set<string>(all.running || []), [all.running])
  const boards = all.boards
  const board =
    boards.find((x: any) => x.id === selected) ||
    boards.find((x: any) => x.id === current?.board) ||
    boards.find((x: any) => x.ownerParent === c?.id) ||
    boards[0]
  const members = board ? all.items.filter((x: any) => x.board === board.id && !x.archived && x.work) : []
  const remoteHostsCount = new Set(
    members.filter((m: any) => m.host).map((m: any) => m.host.id || m.host.host),
  ).size

  async function sendPeer(e: React.FormEvent) {
    e.preventDefault()
    if (!current || !peerTarget || !peerText.trim() || pending) return
    wait(true)
    setPeerReceipt('')
    try {
      const res = await call('team.peer', {
        chatId: current.id,
        tool: 'jarvis_team',
        arguments: {
          action: 'send',
          target: peerTarget,
          message: peerText.trim(),
          request: crypto.randomUUID(),
        },
      })
      setPeerText('')
      setPeerReceipt(
        t(`已发送回执 (${res.status})`, `Sent (${res.status})`) +
          (res.to_host ? ` · ${res.to_host}` : ''),
      )
    } catch (err) {
      toast(err)
    } finally {
      wait(false)
    }
  }

  return (
    <Modal
      title={t('共享公告板', 'Shared board')}
      wide={!!board}
      symbol={<ClipboardList />}
      close={close}
      doneLabel={t('完成', 'Done')}
    >
      <div data-qa="shared-board" className="j-shared">
        <div className="j-line">
          {board && (
            <select
              className="grow"
              aria-label={t('切换协作组', 'Switch team')}
              value={board.id}
              onChange={(e) => select(e.target.value)}
            >
              {boards.map((b: any) => (
                <option key={b.id} value={b.id}>
                  {b.title}
                </option>
              ))}
            </select>
          )}
          {board && (
            <button className="j-btn" onClick={() => overlay('team', { ...c, initialBoard: board?.id })}>
              <Users />
              {t('管理协作组', 'Manage teams')}
            </button>
          )}
        </div>
        {!board ? (
          <form
            className="j-board-intro"
            onSubmit={async (e) => {
              e.preventDefault()
              if (!name.trim() || pending) return
              wait(true)
              try {
                const b = await call('chat.board', { title: name.trim() })
                select(b.id)
                if (current?.work && !current.board)
                  await call('chat.edit', { id: current.id, patch: { board: b.id } })
              } catch (err) {
                toast(err)
              } finally {
                wait(false)
              }
            }}
          >
            <ClipboardList size={40} />
            <h2>{t('创建第一个共享公告板', 'Create your first shared board')}</h2>
            <p>
              {t(
                '把目标、分工和最新进展放在同一处。本机与不同远程服务器上的智能体加入同一协作组后，可共同读写公告板并互发消息。',
                'Keep goals, assignments and updates together. Local and cross-machine remote agents in the same group share boards and exchange messages.',
              )}
            </p>
            <div className="j-line">
              <input
                data-initial-focus=""
                placeholder={t('协作组名称', 'Team name')}
                value={name}
                onChange={(e) => editName(e.target.value)}
              />
              <button className="j-btn primary" disabled={pending || !name.trim()}>
                {t('创建组', 'New team')}
              </button>
            </div>
          </form>
        ) : (
          <>
            <div className="j-dag-strip" data-qa="team-dag">
              <GitBranch size={14} />
              <span>
                {members.length} {t('位成员', 'members')}
                {remoteHostsCount > 0 &&
                  ` · ${remoteHostsCount} ${t('台远程主机跨机协作', 'remote host(s) linked')}`}
              </span>
              <span className="grow" />
              <small>
                {members.filter((m: any) => runningSet.has(m.id)).length}{' '}
                {t('运行中', 'running')}
              </small>
            </div>
            <div className="j-line j-members">
              {members.map((m: any) => {
                const isRunning = runningSet.has(m.id)
                return (
                  <button
                    key={m.id}
                    title={
                      m.title +
                      (m.host ? ` · SSH ${m.host.host}` : ` · ${t('本机', 'Local')}`)
                    }
                    onClick={() => {
                      close()
                      open(m)
                    }}
                    className="j-btn j-member-chip"
                  >
                    <span
                      className="j-status-dot"
                      data-status={isRunning ? 'running' : m.assignment ? 'assigned' : 'ready'}
                    />
                    <Logo name={m.agent} size={16} />
                    <span className="truncate">{m.title}</span>
                    {m.host && (
                      <span className="j-host-tag">
                        <Server size={11} />
                        {m.host.host}
                      </span>
                    )}
                  </button>
                )
              })}
              {current?.work && current.board !== board.id && (
                <small>{t('此会话未加入该组', 'This chat is not a member')}</small>
              )}
            </div>

            {current && current.board === board.id && members.some((m: any) => m.id !== current.id) && (
              <form className="j-peer-bar" onSubmit={sendPeer} data-qa="peer-message-bar">
                <select
                  aria-label={t('选择协作成员', 'Select peer member')}
                  value={peerTarget}
                  onChange={(e) => setPeerTarget(e.target.value)}
                >
                  <option value="">{t('给成员发消息…', 'Message a teammate…')}</option>
                  {members
                    .filter((m: any) => m.id !== current.id)
                    .map((m: any) => (
                      <option key={m.id} value={m.id}>
                        {m.title} ({m.host ? m.host.host : t('本机', 'Local')})
                      </option>
                    ))}
                </select>
                {peerTarget && (
                  <>
                    <input
                      className="grow"
                      value={peerText}
                      onChange={(e) => setPeerText(e.target.value)}
                      placeholder={t('输入协作指令或进展…', 'Send scoped message to teammate…')}
                    />
                    <button
                      type="submit"
                      className="j-btn primary"
                      disabled={pending || !peerText.trim()}
                    >
                      <Send size={13} />
                      {t('发送', 'Send')}
                    </button>
                  </>
                )}
                {peerReceipt && <small>{peerReceipt}</small>}
              </form>
            )}

            <TeamBoards board={board} key={board.id} t={t} actor={current?.id || ''} />
          </>
        )}
      </div>
    </Modal>
  )
}
