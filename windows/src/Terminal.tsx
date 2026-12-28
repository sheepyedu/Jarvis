import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Terminal } from '@xterm/xterm'
import { FitAddon } from '@xterm/addon-fit'
import '@xterm/xterm/css/xterm.css'
import {
  AlertTriangle,
  ChevronDown,
  ChevronUp,
  Copy,
  ExternalLink,
  RefreshCw,
  ScrollText,
  Search,
  Server,
  SquareTerminal,
  X,
} from 'lucide-react'
import { run, call, on, toast, labels, activeTerminals, confirmTerminal, hostLabel } from './api'
import { useApp, Modal } from './Shared'

const RECONNECT_REVEAL_DELAY_MS = 5000
const MAX_LOG_CHARS = 262144
const ANSI_RE = /\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])/g
const URL_RE = /https?:\/\/[^\s"'<>)\]]+/g

interface SearchMatch {
  row: number
  col: number
  len: number
}

interface ReconnectState {
  downSince: number | null
  attempt: number
  gaveUp: boolean
  reason: string
  reconnectedAt: number | null
}

function stripAnsi(text: string) {
  return text.replace(ANSI_RE, '').replace(/\r\n/g, '\n').replace(/\r/g, '\n')
}

function permittedExternalUrl(raw: string): string | null {
  try {
    const u = new URL(raw)
    if (u.protocol === 'https:') return u.href
    if (u.protocol === 'http:' && ['localhost', '127.0.0.1', '[::1]'].includes(u.hostname)) return u.href
    return null
  } catch {
    return null
  }
}

function formatElapsed(ms: number) {
  const sec = Math.max(0, Math.floor(ms / 1000))
  const m = Math.floor(sec / 60)
  const s = sec % 60
  return `${m}:${s < 10 ? '0' : ''}${s}`
}

function hostMatches(a: any, b: any) {
  if (!a || !b) return false
  if (a.id && b.id) return a.id === b.id
  return a.host === b.host && (a.user || '') === (b.user || '') && (a.port || null) === (b.port || null)
}

export default function PTY({ c, active, stage, consume }: any) {
  const div = useRef<HTMLDivElement>(null)
  const termRef = useRef<Terminal | null>(null)
  const searchInputRef = useRef<HTMLInputElement>(null)
  const [count, reconnect] = useState(0)
  const [client, choose] = useState(stage?.agent || c.agent)
  const [ready, readyState] = useState(false)
  const [state, status] = useState('')
  const [view, setView] = useState<'pty' | 'log'>('pty')
  const [logText, setLogText] = useState('')
  const [searching, setSearching] = useState(false)
  const [query, setQuery] = useState('')
  const [matchCase, setMatchCase] = useState(false)
  const [useRegex, setUseRegex] = useState(false)
  const [matches, setMatches] = useState<SearchMatch[]>([])
  const [matchIndex, setMatchIndex] = useState(-1)
  const [regexError, setRegexError] = useState(false)
  const [externalUrl, setExternalUrl] = useState<string | null>(null)
  const [now, setNow] = useState(() => Date.now())
  const [rcState, setRcState] = useState<ReconnectState>({
    downSince: null,
    attempt: 0,
    gaveUp: false,
    reason: '',
    reconnectedAt: null,
  })
  const { t } = useApp()
  const [persistent, attach] = useState(false)
  const [endPrompt, askEnd] = useState(false)
  const current = useRef('')

  useEffect(() => {
    if (stage?.switch) {
      choose(stage.agent)
      consume()
    }
  }, [stage])

  const fit = useRef<FitAddon>(null)
  const activeNow = useRef(active)
  activeNow.current = active
  const connectedRef = useRef(false)
  const wasDownRef = useRef(false)

  // Listen for remote host reconnect state updates for calm 5s overlay
  useEffect(() => {
    if (!c.host) return
    return on('remote.state', (payload) => {
      if (!hostMatches(payload?.host, c.host)) return
      const phase = payload.phase || 'idle'
      if (phase === 'connected') {
        const shouldReconnect = wasDownRef.current || !connectedRef.current
        wasDownRef.current = false
        setRcState((prev) =>
          prev.downSince || prev.gaveUp
            ? { downSince: null, attempt: 0, gaveUp: false, reason: '', reconnectedAt: Date.now() }
            : prev,
        )
        if (shouldReconnect) {
          reconnect((n) => n + 1)
        }
      } else if (phase === 'reconnecting') {
        wasDownRef.current = true
        setRcState((prev) => ({
          downSince: payload.downSince || prev.downSince || Date.now(),
          attempt: Number(payload.attempt || prev.attempt || 1),
          gaveUp: false,
          reason: payload.message || prev.reason,
          reconnectedAt: null,
        }))
      } else if (['failed', 'authRequired', 'hostKeyChanged', 'serverReplaced'].includes(phase)) {
        wasDownRef.current = true
        setRcState((prev) => ({
          downSince: payload.downSince || prev.downSince || Date.now(),
          attempt: Number(payload.attempt || prev.attempt || 1),
          gaveUp: true,
          reason: payload.message || t('远端连接已停止，请检查网络或配置。', 'Remote connection paused.'),
          reconnectedAt: null,
        }))
      }
    })
  }, [JSON.stringify(c.host)])

  // Tick timer while disconnected so the 5s calm reveal & elapsed counter advance
  useEffect(() => {
    if (!rcState.downSince) return
    const timer = setInterval(() => setNow(Date.now()), 500)
    return () => clearInterval(timer)
  }, [rcState.downSince])

  // Clear "Reconnected" banner after 2s healthy hold
  useEffect(() => {
    if (!rcState.reconnectedAt) return
    const timer = setTimeout(() => {
      setRcState((prev) => ({ ...prev, reconnectedAt: null }))
    }, 2000)
    return () => clearTimeout(timer)
  }, [rcState.reconnectedAt])

  const isReconnecting = !!(rcState.downSince && !rcState.reconnectedAt)
  const showReconnectOverlay =
    !!c.host &&
    (rcState.gaveUp ||
      (rcState.downSince !== null && now - rcState.downSince >= RECONNECT_REVEAL_DELAY_MS) ||
      rcState.reconnectedAt !== null)
  const canInput = ready && !isReconnecting && !rcState.gaveUp
  const canInputRef = useRef(canInput)
  canInputRef.current = canInput

  // Compute terminal buffer search matches
  const runSearch = useCallback(
    (q: string, exact: boolean, regex: boolean, step = 0) => {
      const term = termRef.current
      if (!term || !q) {
        setMatches([])
        setMatchIndex(-1)
        setRegexError(false)
        term?.clearSelection()
        return
      }
      let matcher: RegExp
      try {
        const pattern = regex ? q : q.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
        matcher = new RegExp(pattern, exact ? 'g' : 'gi')
        setRegexError(false)
      } catch {
        setRegexError(true)
        setMatches([])
        setMatchIndex(-1)
        return
      }
      const buf = term.buffer.active
      const found: SearchMatch[] = []
      for (let row = 0; row < buf.length; row++) {
        const line = buf.getLine(row)?.translateToString(true) || ''
        if (!line) continue
        matcher.lastIndex = 0
        let m: RegExpExecArray | null
        while ((m = matcher.exec(line)) !== null) {
          if (m[0].length === 0) {
            matcher.lastIndex++
            continue
          }
          found.push({ row, col: m.index, len: m[0].length })
          if (found.length >= 2000) break
        }
        if (found.length >= 2000) break
      }
      setMatches(found)
      if (!found.length) {
        setMatchIndex(-1)
        term.clearSelection()
        return
      }
      setMatchIndex((prev) => {
        const nextIdx =
          step === 0
            ? prev >= 0 && prev < found.length
              ? prev
              : found.length - 1
            : (prev + step + found.length) % found.length
        const hit = found[nextIdx]
        term.scrollToLine(Math.max(0, hit.row - Math.floor(term.rows / 2)))
        term.select(hit.col, hit.row, hit.len)
        return nextIdx
      })
    },
    [],
  )

  useEffect(() => {
    if (searching) runSearch(query, matchCase, useRegex, 0)
  }, [searching, query, matchCase, useRegex, runSearch])

  // Ctrl+F keyboard shortcut to open terminal search
  useEffect(() => {
    if (!active) return
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'f') {
        e.preventDefault()
        setSearching(true)
        setTimeout(() => searchInputRef.current?.focus(), 0)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [active])

  useEffect(() => {
    const id = crypto.randomUUID()
    current.current = id
    const owner = { id, persistent: false }
    activeTerminals.set(c.id, owner)
    const release = () => {
      if (activeTerminals.get(c.id) === owner) activeTerminals.delete(c.id)
    }
    attach(false)
    readyState(false)
    askEnd(false)
    setLogText('')
    const term = new Terminal({
      theme: { background: '#19191b' },
      fontSize: 14,
      fontFamily: 'Cascadia Mono, Consolas, monospace',
      cursorBlink: true,
      scrollback: 12000,
    })
    termRef.current = term
    const addon = new FitAddon()
    fit.current = addon
    term.loadAddon(addon)
    if (div.current) {
      term.open(div.current)
      addon.fit()
    }
    // External URL detection with explicit confirmation dialog (never open silently!)
    const linkDisp = term.registerLinkProvider({
      provideLinks(lineNumber, callback) {
        const line = term.buffer.active.getLine(lineNumber - 1)?.translateToString(true) || ''
        if (!line) return callback(undefined)
        const links: any[] = []
        URL_RE.lastIndex = 0
        let m: RegExpExecArray | null
        while ((m = URL_RE.exec(line)) !== null) {
          const href = permittedExternalUrl(m[0])
          if (!href) continue
          links.push({
            range: {
              start: { x: m.index + 1, y: lineNumber },
              end: { x: m.index + m[0].length, y: lineNumber },
            },
            text: m[0],
            activate: (_ev: MouseEvent, text: string) => {
              const safe = permittedExternalUrl(text)
              if (safe) setExternalUrl(safe)
            },
          })
        }
        callback(links.length ? links : undefined)
      },
    })
    status('')
    let connected = false,
      alive = true
    const off = on('terminal', (e) => {
      if (e.id !== id) return
      if (e.type === 'data') {
        term.write(e.data)
        const clean = stripAnsi(e.data)
        if (clean) setLogText((prev) => (prev + clean).slice(-MAX_LOG_CHARS))
        if (connected) readyState(true)
      } else {
        release()
        connected = false
        connectedRef.current = false
        readyState(false)
        attach(false)
        if (e.reconnect && c.host) {
          wasDownRef.current = true
          setRcState((prev) => ({
            downSince: prev.downSince || Date.now(),
            attempt: prev.attempt + 1,
            gaveUp: false,
            reason: t('连接中断，重新连接可恢复', 'Disconnected. Reconnect to resume'),
            reconnectedAt: null,
          }))
        }
        status(
          e.reconnect
            ? t('连接中断，重新连接可恢复', 'Disconnected. Reconnect to resume')
            : e.detached
              ? t('已断开，远端终端仍保留', 'Detached from remote terminal')
              : t('终端已结束', 'Exited') + ' · ' + e.exitCode,
        )
      }
    })
    term.onData((data) => connected && canInputRef.current && run('agents.terminalInput', { id, data }))
    term.onResize((s) => connected && run('agents.terminalSize', { id, ...s }))
    const observer = new ResizeObserver(() => {
      if (div.current?.clientWidth) addon.fit()
    })
    if (div.current) observer.observe(div.current)
    call('agents.terminalStart', {
      id,
      chatId: c.id,
      agent: client || undefined,
      cwd: c.cwd,
      host: c.host,
      access: client === 'orca' ? 'read' : c.access,
      cols: term.cols,
      rows: term.rows,
    })
      .then((result) => {
        connected = true
        connectedRef.current = true
        if (!alive) run('agents.terminalStop', { id })
        else {
          readyState(true)
          wasDownRef.current = false
          setRcState({ downSince: null, attempt: 0, gaveUp: false, reason: '', reconnectedAt: null })
          owner.persistent = !!result.persistent
          attach(owner.persistent)
          if (result.persistent)
            status(
              result.resumed
                ? t('已恢复远端终端', 'Remote session resumed')
                : t('已连接 · 关闭后保留', 'Connected · survives disconnect'),
            )
          if (activeNow.current) term.focus()
        }
      })
      .catch((e) => {
        release()
        connectedRef.current = false
        if (alive) {
          status(e.message)
          if (c.host) {
            wasDownRef.current = true
            setRcState((prev) => ({
              downSince: prev.downSince || Date.now(),
              attempt: prev.attempt + 1,
              gaveUp: false,
              reason: e.message || '',
              reconnectedAt: null,
            }))
          }
        }
      })
    return () => {
      alive = false
      connectedRef.current = false
      release()
      off()
      linkDisp.dispose()
      observer.disconnect()
      run('agents.terminalStop', { id })
      term.dispose()
      termRef.current = null
    }
  }, [count, client])

  useEffect(() => {
    if (active && view === 'pty') fit.current?.fit()
  }, [active, view])

  const lampColor = canInput ? '#22c55e' : isReconnecting || !state ? '#f59e0b' : '#ef4444'
  const lampLabel = canInput
    ? t('终端输入就绪', 'Terminal input ready')
    : isReconnecting
      ? t('终端输入已暂停，等待重连', 'Terminal input paused while reconnecting')
      : t('终端未就绪', 'Terminal not ready')

  const logLines = useMemo(() => {
    if (view !== 'log') return []
    const lines = logText.split('\n')
    if (!query.trim() || regexError) return lines
    try {
      const pattern = useRegex ? query : query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
      const re = new RegExp(pattern, matchCase ? '' : 'i')
      return lines.filter((l) => re.test(l))
    } catch {
      return lines
    }
  }, [view, logText, query, matchCase, useRegex, regexError])

  return (
    <>
      <div className="j-line" style={{ flexWrap: 'wrap', gap: 6 }}>
        <span
          data-qa="terminal-input-lamp"
          title={lampLabel}
          aria-label={lampLabel}
          style={{
            width: 8,
            height: 8,
            borderRadius: '50%',
            background: lampColor,
            flex: 'none',
          }}
        />
        <select
          aria-label="Terminal client"
          value={client}
          onChange={(e) => {
            const v = e.target.value
            confirmTerminal(c.id, () => choose(v))
          }}
        >
          <option value={c.agent}>{labels[c.agent]}</option>
          {!c.host && c.agent !== 'orca' && <option value="orca">Orca</option>}
          <option value="">{c.host ? 'SSH' : 'PowerShell'}</option>
        </select>

        <div
          role="group"
          aria-label={t('终端视图切换', 'Terminal view mode')}
          data-qa="terminal-view-toggle"
          style={{ display: 'inline-flex', gap: 2 }}
        >
          <button
            type="button"
            className={`j-btn${view === 'pty' ? ' primary' : ''}`}
            onClick={() => setView('pty')}
          >
            <SquareTerminal size={13} />
            {t('交互终端', 'Interactive CLI')}
          </button>
          <button
            type="button"
            className={`j-btn${view === 'log' ? ' primary' : ''}`}
            onClick={() => setView('log')}
          >
            <ScrollText size={13} />
            {t('执行记录', 'Session log')}
          </button>
        </div>

        <small className="grow truncate">
          {!canInput && isReconnecting
            ? t('终端输入已暂停，请等绿灯亮起后再输入。', 'Input paused. Wait for the green indicator.')
            : state || t('终端命令以当前用户权限运行。', 'Commands run as the current user.')}
        </small>

        <button
          type="button"
          className="ic"
          data-qa="terminal-search-toggle"
          title={t('查找终端内容 (Ctrl+F)', 'Find in terminal (Ctrl+F)')}
          aria-label={t('查找终端内容', 'Find in terminal')}
          onClick={() => {
            setSearching((v) => !v)
            setTimeout(() => searchInputRef.current?.focus(), 0)
          }}
        >
          <Search size={14} />
        </button>

        <button
          className="j-btn"
          onClick={() =>
            confirmTerminal(c.id, async () => {
              if (c.host && (isReconnecting || rcState.gaveUp || !ready)) {
                try {
                  await call('agents.remoteTest', { host: c.host, force: true })
                } catch {}
              }
              reconnect((n) => n + 1)
            })
          }
        >
          {t('重新连接', 'Reconnect')}
        </button>
        {persistent && (
          <button className="j-btn" data-qa="remote-end" onClick={() => askEnd(true)}>
            {t('结束终端', 'End terminal')}
          </button>
        )}
      </div>

      {searching && (
        <div
          className="j-line"
          data-qa="terminal-search-bar"
          style={{
            padding: '5px 8px',
            borderRadius: 8,
            background: 'var(--hover)',
            border: '1px solid var(--line)',
            gap: 6,
          }}
        >
          <Search size={14} />
          <input
            ref={searchInputRef}
            className="grow"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault()
                runSearch(query, matchCase, useRegex, e.shiftKey ? -1 : 1)
              } else if (e.key === 'Escape') {
                setSearching(false)
                setQuery('')
                termRef.current?.clearSelection()
                termRef.current?.focus()
              }
            }}
            placeholder={t('查找终端内容…', 'Find in terminal…')}
            aria-label={t('查找终端内容', 'Find in terminal')}
          />
          <small style={{ fontVariantNumeric: 'tabular-nums', opacity: 0.78 }}>
            {regexError
              ? '!'
              : query
                ? matches.length
                  ? `${matchIndex + 1} / ${matches.length}`
                  : '0 / 0'
                : ''}
          </small>
          <button
            type="button"
            className={`j-btn${matchCase ? ' primary' : ''}`}
            title={t('区分大小写', 'Match case')}
            onClick={() => setMatchCase((v) => !v)}
          >
            Aa
          </button>
          <button
            type="button"
            className={`j-btn${useRegex ? ' primary' : ''}`}
            title={t('正则表达式', 'Regular expression')}
            onClick={() => setUseRegex((v) => !v)}
          >
            .*
          </button>
          <button
            type="button"
            className="ic"
            title={t('上一个', 'Previous')}
            onClick={() => runSearch(query, matchCase, useRegex, -1)}
          >
            <ChevronUp size={14} />
          </button>
          <button
            type="button"
            className="ic"
            title={t('下一个', 'Next')}
            onClick={() => runSearch(query, matchCase, useRegex, 1)}
          >
            <ChevronDown size={14} />
          </button>
          <button
            type="button"
            className="ic"
            title={t('关闭搜索', 'Close search')}
            onClick={() => {
              setSearching(false)
              setQuery('')
              termRef.current?.clearSelection()
              termRef.current?.focus()
            }}
          >
            <X size={14} />
          </button>
        </div>
      )}

      {stage?.text && (
        <div className="j-line j-stage" data-qa="terminal-stage">
          <code className="grow truncate">{stage.text}</code>
          {client !== stage.agent ? (
            <button className="j-btn" onClick={() => confirmTerminal(c.id, () => choose(stage.agent))}>
              {labels[stage.agent]}
            </button>
          ) : (
            <button
              className="j-btn primary"
              disabled={!canInput}
              onClick={async () => {
                if (
                  !canInput ||
                  client !== stage.agent ||
                  !/^\/[a-z-]+(?: [^\x00-\x1f\x7f-\x9f\u2028\u2029]*)?$/.test(stage.text)
                )
                  return
                try {
                  await call('agents.terminalInput', { id: current.current, data: stage.text })
                  consume()
                  div.current?.querySelector('textarea')?.focus()
                } catch (e) {
                  toast(e)
                }
              }}
            >
              {t('填入终端，回车执行', 'Insert into CLI, Enter to run')}
            </button>
          )}
          <button className="j-btn" onClick={consume}>
            {t('取消', 'Cancel')}
          </button>
        </div>
      )}

      {endPrompt && (
        <Modal title={t('结束远端终端？', 'End remote terminal?')} close={() => askEnd(false)}>
          <p>
            {t(
              '终端内正在运行的命令也将停止。要保留任务，请取消并直接关闭终端页面。',
              'This stops commands running in the terminal. To preserve them, cancel and close the terminal view.',
            )}
          </p>
          <div className="j-line end">
            <button className="j-btn" onClick={() => askEnd(false)}>
              {t('取消', 'Cancel')}
            </button>
            <button
              className="j-btn danger"
              onClick={async () => {
                if (await run('agents.terminalEnd', { id: current.current, confirmed: true })) askEnd(false)
              }}
            >
              {t('结束终端', 'End terminal')}
            </button>
          </div>
        </Modal>
      )}

      {externalUrl && (
        <Modal title={t('在浏览器打开链接？', 'Open an external link?')} close={() => setExternalUrl(null)}>
          <div style={{ display: 'grid', gap: 12 }}>
            <code
              style={{
                padding: 10,
                borderRadius: 8,
                background: 'var(--hover)',
                border: '1px solid var(--line)',
                overflowWrap: 'anywhere',
                fontSize: 12,
                userSelect: 'text',
              }}
            >
              {externalUrl}
            </code>
            <div className="j-line end">
              <button type="button" className="j-btn" onClick={() => setExternalUrl(null)}>
                {t('取消', 'Cancel')}
              </button>
              <button
                type="button"
                className="j-btn"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(externalUrl)
                    toast(t('链接已复制', 'Link copied'))
                  } catch {}
                  setExternalUrl(null)
                }}
              >
                <Copy size={13} />
                {t('复制链接', 'Copy link')}
              </button>
              <button
                type="button"
                className="j-btn primary"
                data-qa="terminal-open-url"
                onClick={async () => {
                  const target = externalUrl
                  setExternalUrl(null)
                  await run('open', { url: target })
                }}
              >
                <ExternalLink size={13} />
                {t('打开', 'Open')}
              </button>
            </div>
          </div>
        </Modal>
      )}

      <div style={{ position: 'relative', flex: 1, minHeight: 0, display: 'flex', flexDirection: 'column' }}>
        <div
          className="xterm-host"
          ref={div}
          style={{ display: view === 'pty' ? 'block' : 'none', flex: 1, minHeight: 0 }}
        />

        {view === 'log' && (
          <div
            data-qa="terminal-log-view"
            style={{
              flex: 1,
              minHeight: 0,
              overflow: 'auto',
              padding: 12,
              borderRadius: 10,
              background: '#19191b',
              color: '#e5e7eb',
              fontFamily: 'Cascadia Mono, Consolas, monospace',
              fontSize: 13,
              lineHeight: 1.5,
              whiteSpace: 'pre-wrap',
              overflowWrap: 'anywhere',
              userSelect: 'text',
            }}
          >
            {logLines.length ? (
              logLines.map((line, idx) => {
                const parts = line.split(URL_RE)
                const urls = line.match(URL_RE) || []
                return (
                  <div key={idx}>
                    {parts.map((part, pIdx) => (
                      <React.Fragment key={pIdx}>
                        {part}
                        {urls[pIdx] && permittedExternalUrl(urls[pIdx]) ? (
                          <button
                            type="button"
                            style={{
                              background: 'none',
                              border: 'none',
                              color: '#60a5fa',
                              textDecoration: 'underline',
                              cursor: 'pointer',
                              padding: 0,
                              font: 'inherit',
                            }}
                            onClick={() => setExternalUrl(permittedExternalUrl(urls[pIdx]))}
                          >
                            {urls[pIdx]}
                          </button>
                        ) : (
                          urls[pIdx] || null
                        )}
                      </React.Fragment>
                    ))}
                  </div>
                )
              })
            ) : (
              <span style={{ opacity: 0.55 }}>{t('暂无终端输出记录。', 'No terminal output yet.')}</span>
            )}
          </div>
        )}

        {showReconnectOverlay && (
          <div
            data-qa="terminal-reconnect-overlay"
            role="status"
            style={{
              position: 'absolute',
              inset: 0,
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'center',
              background: 'rgba(12, 12, 16, 0.55)',
              backdropFilter: 'blur(6px)',
              padding: 16,
              zIndex: 10,
            }}
          >
            <div
              style={{
                width: 'min(100%, 370px)',
                padding: 18,
                borderRadius: 16,
                background: 'rgba(24, 24, 28, 0.92)',
                border: '1px solid rgba(255, 255, 255, 0.14)',
                color: '#f3f4f6',
                display: 'grid',
                gap: 12,
              }}
            >
              <div className="j-line" style={{ gap: 8 }}>
                <Server size={16} />
                <b className="truncate">{c.host ? hostLabel(c.host) : labels[client]}</b>
              </div>
              <div className="j-line" style={{ gap: 8 }}>
                {rcState.gaveUp ? (
                  <>
                    <AlertTriangle size={16} color="#f59e0b" />
                    <span className="grow" style={{ fontSize: 13 }}>
                      {rcState.reason}
                    </span>
                  </>
                ) : rcState.reconnectedAt ? (
                  <span className="grow" style={{ fontSize: 13, color: '#22c55e' }}>
                    {t('连接已恢复', 'Reconnected')}
                  </span>
                ) : (
                  <>
                    <i className="j-busy" />
                    <span className="grow" style={{ fontSize: 13 }}>
                      {t('网络中断，正在自动重连…', 'Connection lost. Reconnecting…')}
                    </span>
                  </>
                )}
                {rcState.downSince && (
                  <small style={{ fontVariantNumeric: 'tabular-nums', opacity: 0.78 }}>
                    {formatElapsed(now - rcState.downSince)}
                  </small>
                )}
              </div>
              {(rcState.gaveUp || rcState.attempt > 0) && !rcState.reconnectedAt && (
                <div className="j-line">
                  {!rcState.gaveUp && (
                    <small style={{ opacity: 0.75 }}>
                      {t(`第 ${rcState.attempt} 次尝试`, `Attempt ${rcState.attempt}`)}
                    </small>
                  )}
                  <span className="grow" />
                  <button
                    type="button"
                    className="j-btn primary"
                    onClick={async () => {
                      try {
                        await call('agents.remoteTest', { host: c.host, force: true })
                      } catch {}
                      reconnect((n) => n + 1)
                    }}
                  >
                    <RefreshCw size={13} />
                    {rcState.gaveUp ? t('重新连接', 'Reconnect') : t('立即重连', 'Reconnect now')}
                  </button>
                </div>
              )}
            </div>
          </div>
        )}
      </div>
    </>
  )
}
