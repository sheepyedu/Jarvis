import React, { useEffect, useRef, useState } from 'react'
import {
  ArrowLeft,
  CheckCircle2,
  ClipboardCopy,
  CornerDownRight,
  ExternalLink,
  Folder,
  History,
  Laptop,
  ListPlus,
  Play,
  Plus,
  RefreshCw,
  Send,
  Settings2,
  Shield,
  Trash2,
} from 'lucide-react'
import { call, labels, on, toast } from './api'
import { Logo, useApp } from './Shared'
import './DesktopUI.css'

const DesktopHistory = React.lazy(() =>
  import('./DesktopHistory').then((m) => ({ default: m.DesktopHistory })),
)
type Provider = keyof typeof labels
// Ordinary Work panes unmount when a different tab is shown. Retain only
// the provider choice in this window, never text, grants or a launch intent.
const choices = new Map<string, { source: Provider; client: Provider }>()
export function desktopChoice(c: { id: string; agent: Provider }) {
  const entry = choices.get(c.id)
  return entry?.source === c.agent ? entry.client : c.agent
}
function rememberChoice(c: { id: string; agent: Provider }, client: Provider) {
  choices.delete(c.id)
  if (choices.size >= 32) choices.delete(choices.keys().next().value)
  choices.set(c.id, { source: c.agent, client })
}
type DesktopState = 'checking' | 'missing' | 'path' | 'simulated' | 'ready' | 'error'
interface Props {
  c: { id: string; agent: Provider; cwd: string; title: string; access: string; queue?: any[] }
  client: Provider
  choose: (client: Provider) => void
  text: string
  edit: (text: string) => void
  fileCount: number
  back: () => void
  settings: () => void
  active: boolean
  visible?: boolean
  busy: boolean
  t: (zh: string, en: string) => string
}

export function DesktopUI({
  c,
  client,
  choose,
  text,
  edit,
  fileCount,
  back,
  settings,
  active,
  visible = active,
  busy,
  t,
}: Props) {
  const { all, open } = useApp()
  const [state, setState] = useState<DesktopState>('checking')
  const [notice, report] = useState('')
  const [native, browse] = useState(false)
  const [creatingNative, setCreatingNative] = useState(false)
  const [newSessionPrompt, setNewSessionPrompt] = useState('')
  const [steerInput, setSteerInput] = useState('')
  const [queueDraft, setQueueDraft] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [liveRunId, setLiveRunId] = useState<string>('')

  const currentChat = all?.items?.find((item: any) => item.id === c.id)
  const queueItems: any[] = Array.isArray(currentChat?.queue)
    ? currentChat.queue
    : Array.isArray(c.queue)
      ? c.queue
      : []

  useEffect(
    () =>
      on('turn', (msg: any) => {
        if (msg?.chatId === c.id) {
          setLiveRunId(msg.running ? msg.id : '')
        }
      }),
    [c.id],
  )

  useEffect(
    () =>
      on('native.config', ({ agent }) => {
        if (agent === client || agent === c.agent) {
          browse(false)
          report('desktop_changed')
          checkAgain((n) => n + 1)
        }
      }),
    [client, c.agent],
  )
  const [opening, wait] = useState(false)
  const [revision, checkAgain] = useState(0)
  const pending = useRef(false)
  const textBox = useRef<HTMLTextAreaElement>(null)
  const request = { chatId: c.id, agent: client, sourceAgent: c.agent, cwd: c.cwd || '' }
  useEffect(() => {
    let disposed = false
    setState('checking')
    call('agents.desktop', { ...request, action: 'inspect' })
      .then((result) => {
        if (disposed) return
        setState(
          result.simulated
            ? 'simulated'
            : result.available
              ? 'ready'
              : result.configured
                ? 'path'
                : 'missing',
        )
      })
      .catch(() => {
        if (!disposed) setState('error')
      })
    return () => {
      disposed = true
    }
  }, [c.id, c.agent, c.cwd, client, revision])
  useEffect(() => {
    if (!active || native) return
    const refresh = () => {
      if (!pending.current) checkAgain((n) => n + 1)
    }
    window.addEventListener('focus', refresh)
    return () => window.removeEventListener('focus', refresh)
  }, [active, native])
  const states = {
    checking: t('正在检查客户端…', 'Checking the client…'),
    missing: t(
      '未检测到桌面客户端。请在智能体设置中选择程序。',
      'Client not found. Select its executable in agent settings.',
    ),
    path: t(
      '已保存的程序路径不可用，请重新选择。',
      'The saved application is unavailable. Choose its executable again.',
    ),
    simulated: t('隔离测试模式，不启动外部程序。', 'Test mode. External apps will not launch.'),
    ready: t('已检测到桌面客户端', 'Desktop app detected'),
    error: t(
      '无法检查客户端，请确认工作区仍可用后重试。',
      'Could not check the client. Verify this Work chat and retry.',
    ),
  }
  const messages: Record<string, string> = {
    desktop_changed: t(
      '客户端配置已变化，请重新选择会话。',
      'Client configuration changed. Select a session again.',
    ),
    desktop_context: t(
      '工作会话已变化，请返回聊天后重新打开。',
      'The Work chat changed. Return to chat and reopen Desktop.',
    ),
    desktop_remote: t(
      '远端工作区不支持本机桌面客户端。',
      'Local desktop apps are unavailable for remote workspaces.',
    ),
    desktop_workspace: t(
      '工作目录不可用，请回到聊天重新选择。',
      'The working directory is unavailable. Choose another one in chat.',
    ),
    desktop_launch_failed: t(
      '启动失败，请检查程序和本机权限。',
      'Launch failed. Check the app and its permissions.',
    ),
    desktop_starting: t('客户端正在启动，请稍候。', 'The client is starting. Please wait.'),
    desktop_missing: states.missing,
    desktop_path: states.path,
    skipped: t('隔离测试未启动外部应用。', 'Test mode skipped the external launch.'),
    opened: t(
      '已请求启动。客户端可能复用已有窗口，请在客户端内确认会话。',
      'Launch requested. The app may reuse an open window. Verify the conversation there.',
    ),
    session_started: t(
      '已创建并启动新的桌面工作会话。',
      'New Desktop work session created and started.',
    ),
    steered: t('已向运行中的会话发送补充指引。', 'Steer instruction acknowledged.'),
    steer_declined: t(
      '当前会话暂无法接收补充指引，请稍候或加入队列。',
      'Active session could not accept steer right now. Queue it instead.',
    ),
    queued: t('已加入待发送队列。', 'Added to prompt queue.'),
    copied: t('文字已复制，未发送。', 'Text copied. Nothing sent.'),
    clipboard: t('无法复制，请在草稿中手动选择文字。', 'Could not copy. Select the draft text manually.'),
  }
  async function launch() {
    if (pending.current) return
    pending.current = true
    wait(true)
    report('')
    try {
      const response = await call('agents.desktop', { ...request, action: 'open' })
      report(response.simulated ? 'skipped' : response.opened ? 'opened' : 'desktop_launch_failed')
    } catch (error) {
      const reason = error instanceof Error ? error.message : ''
      report(
        reason.startsWith('desktop_') && Object.hasOwn(messages, reason) ? reason : 'desktop_launch_failed',
      )
      checkAgain((n) => n + 1)
    } finally {
      pending.current = false
      wait(false)
    }
  }
  async function createNativeSession(e: React.FormEvent) {
    e.preventDefault()
    if (submitting || pending.current) return
    setSubmitting(true)
    report('')
    try {
      const prompt = newSessionPrompt.trim()
      if (client === 'orca') {
        await launch()
        setCreatingNative(false)
        setNewSessionPrompt('')
        return
      }
      const rawAccess = c.access || 'read'
      const safeAccess =
        rawAccess === 'workspace' && !['codex', 'dsh'].includes(client) ? 'read' : rawAccess
      const created = await call('chat.create', {
        work: true,
        agent: client,
        cwd: c.cwd || '',
        access: safeAccess,
        title: prompt ? prompt.slice(0, 40) : `${labels[client]} Desktop`,
      })
      open?.(created)
      if (prompt) {
        await call('chat.send', { chatId: created.id, prompt })
      }
      setCreatingNative(false)
      setNewSessionPrompt('')
      report('session_started')
    } catch (err) {
      toast(err)
    } finally {
      setSubmitting(false)
    }
  }
  async function submitSteer(e: React.FormEvent) {
    e.preventDefault()
    if (!steerInput.trim() || submitting) return
    setSubmitting(true)
    report('')
    try {
      let runId = liveRunId
      if (!runId) {
        const rows = await call('chat.history', { id: c.id, n: 1 })
        const last = Array.isArray(rows) ? rows.at(-1) : null
        if (last?.running) runId = last.id
      }
      if (!runId) {
        report('steer_declined')
        return
      }
      const ok = await call('chat.steer', { chatId: c.id, id: runId, text: steerInput.trim() })
      if (ok) {
        setSteerInput('')
        report('steered')
      } else {
        report('steer_declined')
      }
    } catch (err) {
      toast(err)
    } finally {
      setSubmitting(false)
    }
  }
  async function submitQueue(e: React.FormEvent) {
    e.preventDefault()
    if (!queueDraft.trim() || submitting) return
    setSubmitting(true)
    report('')
    try {
      if (busy) {
        let runId = liveRunId
        if (!runId) {
          const rows = await call('chat.history', { id: c.id, n: 1 })
          const last = Array.isArray(rows) ? rows.at(-1) : null
          if (last?.running) runId = last.id
        }
        if (runId) {
          await call('chat.queue', {
            chatId: c.id,
            prompt: queueDraft.trim(),
            attachments: [],
            expectedRunId: runId,
          })
          setQueueDraft('')
          report('queued')
          return
        }
      }
      await call('chat.send', { chatId: c.id, prompt: queueDraft.trim() })
      setQueueDraft('')
      report('session_started')
    } catch (err) {
      toast(err)
    } finally {
      setSubmitting(false)
    }
  }
  async function copy() {
    const box = textBox.current
    const selection =
      box && box.selectionEnd > box.selectionStart
        ? box.value.slice(box.selectionStart, box.selectionEnd)
        : text
    if (!selection) return
    try {
      await navigator.clipboard.writeText(selection)
      report('copied')
    } catch {
      report('clipboard')
    }
  }
  if (native)
    return (
      <div className="j-center j-desktop" data-native="true" data-qa="desktop-panel">
        <section>
          <div className="dn-top j-line">
            <Logo size={25} name={client} />
            <strong>{labels[client]}</strong>
            <button className="j-flat" data-qa="desktop-launcher" onClick={() => browse(false)}>
              <ArrowLeft size={14} />
              {t('交接面板', 'Handoff')}
            </button>
            <button className="j-flat" data-qa="desktop-back" onClick={back}>
              {t('返回聊天', 'Back to chat')}
            </button>
          </div>
          <React.Suspense
            fallback={<small role="status">{t('正在打开会话列表…', 'Opening sessions…')}</small>}
          >
            <DesktopHistory
              key={JSON.stringify([c.id, c.agent, client, c.cwd, c.access])}
              request={request}
              access={c.access}
              active={active}
              visible={visible}
              t={t}
            />
          </React.Suspense>
        </section>
      </div>
    )
  return (
    <div className="j-center j-desktop" data-qa="desktop-panel">
      <section>
        <header>
          <Logo size={40} name={client} />
          <div>
            <h2>{labels[client]} Desktop</h2>
            <small title={c.title}>
              {t('当前聊天', 'Current chat')} · {c.title || labels[c.agent]}
            </small>
          </div>
        </header>
        <div className="j-line">
          <select
            className="j-btn grow"
            value={client}
            aria-label="Desktop client"
            disabled={opening}
            onChange={(e) => {
              const next = e.target.value as Provider
              rememberChoice(c, next)
              choose(next)
            }}
          >
            {Object.entries(labels).map(([key, label]) => (
              <option key={key} value={key}>
                {label}
              </option>
            ))}
          </select>
          <button
            className="ic"
            aria-label={t('重新检查客户端', 'Check client again')}
            disabled={opening}
            onClick={() => {
              report('')
              checkAgain((n) => n + 1)
            }}
          >
            <RefreshCw />
          </button>
          <button className="ic" aria-label={t('智能体设置', 'Agent settings')} onClick={settings}>
            <Settings2 />
          </button>
        </div>
        <small role="status" data-state={state}>
          {states[state]}
        </small>
        <div className="j-line">
          <Folder size={16} />
          <span className="truncate" title={c.cwd}>
            {c.cwd || t('默认工作目录', 'Default workspace')}
          </span>
        </div>

        {client === 'orca' && (
          <div
            data-qa="orca-handoff-status"
            style={{
              display: 'grid',
              gap: 6,
              padding: 10,
              borderRadius: 10,
              background: 'var(--hover)',
              border: '1px solid var(--line)',
              fontSize: 12,
            }}
          >
            <div className="j-line" style={{ gap: 6 }}>
              <Laptop size={14} />
              <b>{t('Orca 交接状态', 'Orca handoff status')}</b>
              <span className="grow" />
              <span className="j-line" style={{ gap: 4 }}>
                <CheckCircle2
                  size={13}
                  color={state === 'ready' || state === 'simulated' ? '#22c55e' : '#f59e0b'}
                />
                {state === 'ready'
                  ? t('已就绪', 'Ready')
                  : state === 'simulated'
                    ? t('模拟模式', 'Simulated')
                    : t('未连接', 'Unavailable')}
              </span>
            </div>
            <div className="j-line" style={{ gap: 5, opacity: 0.8 }}>
              <Shield size={12} />
              <span>
                {t(
                  'Orca 运行在独立工作树上下文中；本机记忆与历史记录不会自动移交。',
                  'Orca runs in its own worktree context; local memory and history stay in Jarvis.',
                )}
              </span>
            </div>
          </div>
        )}

        <p>
          {t(
            '打开的是独立应用。请在客户端内核对账号、目录和权限。聊天记录、附件和终端不会自动移交。',
            'This opens a separate app. Check its account, folder and permissions there. Chat history, files and terminals stay here.',
          )}
        </p>
        <div className="j-line">
          <button
            className="j-btn primary"
            data-qa="desktop-open"
            disabled={opening || !['ready', 'simulated'].includes(state)}
            onClick={(e) => {
              if (e.detail <= 1) void launch()
            }}
          >
            <ExternalLink size={15} />
            {opening ? t('启动中…', 'Opening…') : t('打开客户端', 'Open desktop')}
          </button>
          <button className="j-btn" data-qa="desktop-native" disabled={opening} onClick={() => browse(true)}>
            <History size={15} />
            {t('已有会话', 'Existing sessions')}
          </button>
          <button
            type="button"
            className="j-btn"
            data-qa="desktop-create-native"
            disabled={opening || submitting}
            onClick={() => setCreatingNative((v) => !v)}
          >
            <Plus size={15} />
            {t('新建会话', 'New session')}
          </button>
          <button className="j-btn" data-qa="desktop-back" onClick={back}>
            <ArrowLeft size={15} />
            {t('返回聊天', 'Back to chat')}
          </button>
        </div>

        {creatingNative && (
          <form
            onSubmit={createNativeSession}
            data-qa="desktop-new-session-form"
            style={{
              display: 'grid',
              gap: 8,
              padding: 10,
              borderRadius: 10,
              background: 'var(--hover)',
              border: '1px solid var(--line)',
            }}
          >
            <b style={{ fontSize: 13 }}>
              {t(`新建 ${labels[client]} 原生会话`, `Start a new ${labels[client]} session`)}
            </b>
            <input
              value={newSessionPrompt}
              onChange={(e) => setNewSessionPrompt(e.target.value)}
              disabled={submitting}
              placeholder={t('可选：输入首条任务指令…', 'Optional: initial task prompt…')}
              aria-label={t('新会话任务', 'New session prompt')}
            />
            <div className="j-line end">
              <button
                type="button"
                className="j-flat"
                disabled={submitting}
                onClick={() => setCreatingNative(false)}
              >
                {t('取消', 'Cancel')}
              </button>
              <button type="submit" className="j-btn primary" disabled={submitting}>
                <Play size={13} />
                {t('启动会话', 'Start session')}
              </button>
            </div>
          </form>
        )}

        {notice && (
          <small data-qa="desktop-notice" role="status">
            {messages[notice]}
          </small>
        )}

        {(busy || queueItems.length > 0) && (
          <div
            data-qa="desktop-queue-panel"
            style={{
              display: 'grid',
              gap: 8,
              padding: 10,
              borderRadius: 10,
              background: 'var(--hover)',
              border: '1px solid var(--line)',
            }}
          >
            <div className="j-line" style={{ gap: 6 }}>
              <ListPlus size={14} />
              <b style={{ fontSize: 13 }}>
                {t('排队指令与实时引导', 'Queued prompts & steer')}
                {queueItems.length > 0 ? ` (${queueItems.length})` : ''}
              </b>
            </div>

            {busy && (
              <form className="j-line" onSubmit={submitSteer} data-qa="desktop-steer-form">
                <input
                  className="grow"
                  value={steerInput}
                  onChange={(e) => setSteerInput(e.target.value)}
                  disabled={submitting}
                  placeholder={t('向运行中的会话发送补充指引 (Steer)…', 'Steer active turn…')}
                  aria-label={t('补充指引', 'Steer prompt')}
                />
                <button
                  type="submit"
                  className="j-btn primary"
                  disabled={submitting || !steerInput.trim()}
                >
                  <CornerDownRight size={13} />
                  {t('补充', 'Steer')}
                </button>
              </form>
            )}

            <form className="j-line" onSubmit={submitQueue} data-qa="desktop-enqueue-form">
              <input
                className="grow"
                value={queueDraft}
                onChange={(e) => setQueueDraft(e.target.value)}
                disabled={submitting}
                placeholder={
                  busy
                    ? t('添加下一条排队指令…', 'Queue next prompt…')
                    : t('直接提交到当前工作会话…', 'Submit prompt to session…')
                }
                aria-label={t('排队提示词', 'Queue prompt')}
              />
              <button type="submit" className="j-btn" disabled={submitting || !queueDraft.trim()}>
                <Send size={13} />
                {busy ? t('排队', 'Queue') : t('发送', 'Send')}
              </button>
            </form>

            {queueItems.map((item: any) => (
              <div
                key={item.id}
                className="j-line"
                style={{
                  padding: '6px 8px',
                  borderRadius: 8,
                  background: 'var(--panel)',
                  border: '1px solid var(--line)',
                  fontSize: 12,
                }}
              >
                <span className="grow truncate" title={item.prompt}>
                  {item.prompt}
                </span>
                {!busy && (
                  <button
                    type="button"
                    className="ic"
                    title={t('立即发送', 'Send now')}
                    onClick={() => call('chat.resumeQueue', { chatId: c.id, id: item.id }).catch(toast)}
                  >
                    <Play size={13} />
                  </button>
                )}
                <button
                  type="button"
                  className="ic"
                  title={t('移出队列', 'Remove from queue')}
                  onClick={() => call('chat.dequeue', { chatId: c.id, id: item.id }).catch(toast)}
                >
                  <Trash2 size={13} />
                </button>
              </div>
            ))}
          </div>
        )}

        <div className="j-desktop-draft">
          <div className="j-line">
            <b>{t('当前聊天草稿', 'Current chat draft')}</b>
            <button className="j-flat" data-qa="desktop-copy" disabled={!text} onClick={copy}>
              <ClipboardCopy size={14} />
              {t('复制文字', 'Copy text')}
            </button>
          </div>
          <textarea
            ref={textBox}
            aria-label={t('交接草稿', 'Handoff draft')}
            value={text}
            onChange={(e) => edit(e.target.value)}
            rows={4}
            placeholder={t(
              '可在这里粘贴桌面回复，回到聊天后核对再发送。',
              'Paste an app reply here, then review it in chat before sending.',
            )}
          />
          <small>
            {t(
              '与本标签的草稿同步。选中部分可只复制选区，未选择时复制全文。',
              'Changes also appear in chat. Copy uses selected text or the whole draft if nothing is selected.',
            )}
          </small>
          {!!fileCount && (
            <small>
              {t('附件留在聊天中', 'Files kept in chat')} · {fileCount}
            </small>
          )}
          {busy && (
            <small>
              {t(
                '聊天仍在运行，返回后可查看进度与待确认请求。',
                'Chat is still running. Return to check progress and pending requests.',
              )}
            </small>
          )}
        </div>
      </section>
    </div>
  )
}
