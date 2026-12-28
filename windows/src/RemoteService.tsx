import React, { useEffect, useRef, useState } from 'react'
import {
  AlertTriangle,
  Cable,
  CheckCircle2,
  Clock,
  Pencil,
  RefreshCw,
  Shield,
  ShieldCheck,
  Trash2,
  WifiOff,
} from 'lucide-react'
import { call, on } from './api'
import { Modal, useApp } from './Shared'

const CALM_REVEAL_MS = 2000

const REMOTE_AGENTS = [
  { id: 'codex', label: 'Codex' },
  { id: 'antigravity', label: 'Antigravity' },
  { id: 'claude', label: 'Claude Code' },
] as const

function hostMatches(a: any, b: any) {
  if (!a || !b) return false
  if (a.id && b.id) return a.id === b.id
  return (
    a.host === b.host &&
    (a.user || '') === (b.user || '') &&
    (a.port || null) === (b.port || null) &&
    (a.identityFile || '') === (b.identityFile || '')
  )
}

function statusDotColor(info: any) {
  const phase = info?.phase || 'idle'
  if (['failed', 'authRequired', 'hostKeyChanged', 'serverReplaced'].includes(phase)) return '#ef4444'
  if (phase === 'connecting' || phase === 'reconnecting') return '#f59e0b'
  if (phase === 'connected' || info?.enabled) return '#22c55e'
  return 'var(--muted, #888)'
}

function failureReasonText(phase: string, t: (zh: string, en: string) => string) {
  switch (phase) {
    case 'authRequired':
      return t(
        '登录失败，已停止重连。请检查 SSH 密钥和账号权限。',
        'Sign-in failed. Check SSH keys and account access before reconnecting.',
      )
    case 'hostKeyChanged':
      return t(
        '主机指纹已改变，连接已暂停。请核实服务器身份。',
        'The SSH fingerprint changed. Verify the server before reconnecting.',
      )
    case 'serverReplaced':
      return t(
        '远端服务身份已改变，已停止连接。请核实服务器。',
        'The service identity changed. Verify the server before reconnecting.',
      )
    default:
      return t('连接已停止。请检查服务器和网络。', 'Connection stopped. Check the server and your network.')
  }
}

export function RemoteHostCard({
  host,
  info,
  busy,
  error,
  onTest,
  onEdit,
  onRemove,
  t,
}: {
  host: any
  info: any
  busy: boolean
  error: string
  onTest: () => void
  onEdit?: () => void
  onRemove?: () => void
  t: (zh: string, en: string) => string
}) {
  const [now, setNow] = useState(() => Date.now())
  const [confirmRemove, setConfirmRemove] = useState(false)

  const phase: string = info?.phase || 'idle'
  const stopped = ['failed', 'authRequired', 'hostKeyChanged', 'serverReplaced'].includes(phase)
  const reconnecting = phase === 'reconnecting'
  const connecting = busy || phase === 'connecting'
  const downSince: number | null = typeof info?.downSince === 'number' ? info.downSince : null
  const nextRetryAt: number | null = typeof info?.nextRetryAt === 'number' ? info.nextRetryAt : null
  const consecutiveFailures: number = Number(info?.consecutiveFailures || 0)

  // Calm 2s reveal delay before showing reconnect banner so brief hiccups stay quiet.
  const showReconnectBanner = reconnecting && (!downSince || now - downSince >= CALM_REVEAL_MS)
  const retryCountdown = nextRetryAt ? Math.max(0, Math.ceil((nextRetryAt - now) / 1000)) : 0

  useEffect(() => {
    if (!reconnecting && !downSince) return
    const timer = setInterval(() => setNow(Date.now()), 500)
    return () => clearInterval(timer)
  }, [reconnecting, downSince])

  const endpoint = (host.user ? host.user + '@' : '') + host.host + (host.port ? ':' + host.port : '')
  const fingerprint = info?.fingerprint || host.trustedFingerprint || host.fingerprint || ''
  const detected = info?.agents || {}

  return (
    <>
      <div
        data-qa="remote-host-card"
      style={{
        display: 'grid',
        gap: 10,
        padding: 14,
        background: 'var(--hover)',
        border: '1px solid var(--line)',
        borderRadius: 12,
        minWidth: 0,
        overflowWrap: 'anywhere',
      }}
    >
      <div className="j-line" style={{ gap: 8, alignItems: 'center' }}>
        <span
          aria-label={phase}
          data-qa="remote-status-dot"
          style={{
            width: 8,
            height: 8,
            borderRadius: '50%',
            background: statusDotColor(info),
            flex: 'none',
          }}
        />
        <b className="truncate">{host.label || host.host}</b>
        <small className="truncate" style={{ opacity: 0.72 }}>
          {endpoint}
        </small>
        <span className="grow" />
        {connecting && <i className="j-busy" />}
        {onEdit && (
          <button
            type="button"
            className="ic"
            disabled={busy}
            title={t('编辑', 'Edit')}
            aria-label={t('编辑', 'Edit')}
            onClick={onEdit}
          >
            <Pencil size={14} />
          </button>
        )}
        {onRemove && (
          <button
            type="button"
            className="ic"
            disabled={busy}
            title={t('移除', 'Remove')}
            aria-label={t('移除', 'Remove')}
            onClick={() => setConfirmRemove(true)}
          >
            <Trash2 size={14} />
          </button>
        )}
      </div>

      <div style={{ fontSize: 12, opacity: 0.76 }} role="status" data-qa="remote-status">
        {host.cwd || '~'}
        {host.proxyJump ? ` · ProxyJump ${host.proxyJump}` : ''}
        {' · '}
        {info?.enabled
          ? t('已连接', 'Connected') + (info.version ? ` · ${info.version}` : '')
          : t('未连接', 'Not connected')}
        {typeof info?.live === 'number' && ` · ${info.live}${t(' 个活动终端', ' active terminals')}`}
      </div>

      {fingerprint && (
        <div className="j-line" style={{ gap: 6, flexWrap: 'wrap' }}>
          <code
            data-qa="remote-fingerprint"
            style={{
              fontSize: 11,
              padding: '2px 7px',
              borderRadius: 6,
              background: 'var(--panel)',
              border: '1px solid var(--line)',
              userSelect: 'text',
            }}
          >
            {fingerprint}
          </code>
          {info?.version && (
            <span
              style={{
                fontSize: 11,
                padding: '2px 7px',
                borderRadius: 999,
                background: 'var(--panel)',
                border: '1px solid var(--line)',
              }}
            >
              {info.version}
            </span>
          )}
        </div>
      )}

      <div className="j-line" style={{ gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
        {REMOTE_AGENTS.map(({ id, label }) => {
          const st = detected[id]
          const installed = st?.installed === true
          const tip = [st?.version, st?.path, st?.login].filter(Boolean).join(' · ')
          return (
            <span
              key={id}
              data-qa={`remote-agent-${id}`}
              title={tip || (installed ? t('已检测到', 'Detected') : t('未检测到', 'Not detected'))}
              style={{
                fontSize: 11,
                padding: '2px 8px',
                borderRadius: 999,
                background: 'var(--panel)',
                border: '1px solid var(--line)',
                opacity: installed ? 0.95 : 0.65,
              }}
            >
              {label} {installed ? '✓' : '○'}
            </span>
          )
        })}
        <span className="grow" />
        <span
          data-qa="remote-memory-off"
          className="j-line"
          style={{ gap: 4, fontSize: 11, opacity: 0.8 }}
        >
          <Shield size={12} />
          {t('本机记忆：始终关闭', 'Local memory: always off')}
        </span>
      </div>

      {stopped && (
        <div
          role="alert"
          data-qa="remote-stopped-banner"
          style={{
            display: 'grid',
            gap: 6,
            padding: 10,
            borderRadius: 9,
            background: 'rgba(239, 68, 68, 0.1)',
            border: '1px solid rgba(239, 68, 68, 0.35)',
            fontSize: 12,
          }}
        >
          <div className="j-line" style={{ gap: 6, color: '#ef4444', fontWeight: 500 }}>
            <AlertTriangle size={14} />
            <span>{failureReasonText(phase, t)}</span>
          </div>
          {consecutiveFailures > 0 && (
            <small style={{ opacity: 0.85 }}>
              {t(`连续失败 ${consecutiveFailures} 次`, `${consecutiveFailures} consecutive failures`)}
              {info?.message ? ` · ${info.message}` : ''}
            </small>
          )}
        </div>
      )}

      {!stopped && showReconnectBanner && (
        <div
          role="status"
          data-qa="remote-reconnect-banner"
          style={{
            display: 'flex',
            alignItems: 'center',
            gap: 8,
            flexWrap: 'wrap',
            padding: 9,
            borderRadius: 9,
            background: 'rgba(245, 158, 11, 0.1)',
            border: '1px solid rgba(245, 158, 11, 0.35)',
            fontSize: 12,
            color: '#f59e0b',
          }}
        >
          <WifiOff size={14} />
          <span className="grow">
            {t(
              `网络波动，正在自动重连（第 ${info.attempt || 1} 次）`,
              `Network interrupted. Reconnecting (attempt ${info.attempt || 1})`,
            )}
            {retryCountdown > 0 ? ` · ${retryCountdown}s` : '…'}
          </span>
          <button type="button" className="j-btn" disabled={busy} onClick={onTest}>
            <RefreshCw size={13} />
            {t('立即重连', 'Reconnect now')}
          </button>
        </div>
      )}

      {!stopped && !showReconnectBanner && info?.connectingSlow && (
        <div className="j-line" style={{ gap: 6, fontSize: 12, color: '#f59e0b' }}>
          <Clock size={13} />
          <span>{t('连接较慢，正在后台继续连接…', 'Connecting slowly. Still trying in the background…')}</span>
        </div>
      )}

      {info?.deferredUpgrade && (
        <small style={{ opacity: 0.78 }}>
          {t(
            '服务器仍有运行中的会话，服务更新将在会话结束后自动完成。',
            'Active sessions are running; service update will apply automatically when idle.',
          )}
        </small>
      )}

      {info?.simulated && (
        <small style={{ opacity: 0.72 }}>
          {t(
            '隔离测试只模拟远端，不会连接或修改服务器。',
            'QA uses a simulated host. No server will be contacted or modified.',
          )}
        </small>
      )}

      {error && (
        <div className="j-error" role="alert">
          {error}
        </div>
      )}

      <div className="j-line" style={{ gap: 8, flexWrap: 'wrap' }}>
        <button
          type="button"
          className="j-btn primary"
          data-qa="remote-test"
          disabled={busy || phase === 'connecting'}
          onClick={onTest}
        >
          <ShieldCheck size={14} />
          {stopped
            ? t('重新连接', 'Reconnect')
            : t('测试连接', 'Test connection')}
        </button>
        {onEdit && (
          <button type="button" className="j-btn" disabled={busy} onClick={onEdit}>
            {t('编辑', 'Edit')}
          </button>
        )}
        {onRemove && (
          <button type="button" className="j-btn" disabled={busy} onClick={() => setConfirmRemove(true)}>
            {t('移除', 'Remove')}
          </button>
        )}
      </div>

      </div>
      {confirmRemove && onRemove && (
        <Modal title={t('移除服务器？', 'Remove server?')} close={() => setConfirmRemove(false)}>
          <p style={{ fontSize: 13, lineHeight: 1.6 }}>
            {t(
              '将断开本机连接。远端进程可能仍在运行。',
              'Disconnects this device. Remote processes may continue running.',
            )}
          </p>
          <div className="j-line end">
            <button type="button" className="j-btn" onClick={() => setConfirmRemove(false)}>
              {t('取消', 'Cancel')}
            </button>
            <button
              type="button"
              className="j-btn danger"
              onClick={() => {
                setConfirmRemove(false)
                onRemove()
              }}
            >
              {t('移除', 'Remove')}
            </button>
          </div>
        </Modal>
      )}
    </>
  )
}

export default function RemoteService({
  host,
  onEdit,
  onRemove,
  inline = false,
}: {
  host: any
  onEdit?: () => void
  onRemove?: () => void
  inline?: boolean
}) {
  const { t } = useApp()
  const [open, show] = useState(false)
  const [info, setInfo] = useState<any>({})
  const [busy, wait] = useState(false)
  const [error, issue] = useState('')
  const [pendingFingerprint, setPendingFingerprint] = useState('')
  const request = useRef(0)

  useEffect(() => {
    const ticket = ++request.current
    call('agents.remoteState', { host })
      .then((v) => {
        if (request.current === ticket) setInfo(v || {})
      })
      .catch((e) => {
        if (request.current === ticket) issue(e.message)
      })
    return () => {
      request.current++
    }
  }, [JSON.stringify(host), open])

  useEffect(() => {
    return on('remote.state', (payload) => {
      if (hostMatches(payload?.host, host)) {
        setInfo((prev: any) => ({ ...prev, ...payload }))
      }
    })
  }, [JSON.stringify(host)])

  async function testConnection(confirmedFingerprint?: string) {
    if (busy) return
    ++request.current
    wait(true)
    issue('')
    try {
      const v = await call('agents.remoteTest', {
        host,
        ...(confirmedFingerprint ? { confirmedFingerprint } : {}),
      })
      if (v?.needsConfirmation && v?.fingerprint) {
        setPendingFingerprint(v.fingerprint)
      } else {
        setPendingFingerprint('')
        setInfo(v || {})
      }
    } catch (e: any) {
      issue(e?.message || String(e))
    } finally {
      wait(false)
    }
  }

  const close = () => {
    if (!busy) {
      show(false)
      setPendingFingerprint('')
      issue('')
    }
  }

  const handleRemove = onRemove
    ? async () => {
        await call('agents.remoteForget', { host, confirmed: true }).catch(() => {})
        onRemove()
      }
    : undefined

  const card = (
    <RemoteHostCard
      host={host}
      info={info}
      busy={busy}
      error={error}
      onTest={() => void testConnection()}
      onEdit={onEdit}
      onRemove={handleRemove}
      t={t}
    />
  )

  const fingerprintDialog = pendingFingerprint ? (
    <Modal title={t('确认主机指纹？', 'Trust this SSH fingerprint?')} close={() => setPendingFingerprint('')}>
      <div style={{ display: 'grid', gap: 12 }}>
        <p style={{ fontSize: 13, lineHeight: 1.6, margin: 0 }}>
          {t(
            '首次连接此服务器，请核对 SSH 主机指纹。确认后将按需自动部署远端服务（~/.jarvis-remote/），不会传输本机记忆。',
            'First connection to this host. Verify the SSH fingerprint below. Remote service (~/.jarvis-remote/) will deploy automatically on demand without transferring local memory.',
          )}
        </p>
        <code
          data-qa="remote-confirm-fingerprint"
          style={{
            padding: 10,
            borderRadius: 8,
            background: 'var(--hover)',
            border: '1px solid var(--line)',
            fontSize: 12,
            userSelect: 'text',
          }}
        >
          {(host.user ? host.user + '@' : '') + host.host + (host.port ? ':' + host.port : '')}
          {'\n'}
          {pendingFingerprint}
        </code>
        <div className="j-line end">
          <button type="button" className="j-btn" disabled={busy} onClick={() => setPendingFingerprint('')}>
            {t('取消', 'Cancel')}
          </button>
          <button
            type="button"
            className="j-btn primary"
            data-qa="remote-confirm"
            disabled={busy}
            onClick={() => void testConnection(pendingFingerprint)}
          >
            {t('确认并连接', 'Trust and connect')}
          </button>
        </div>
      </div>
    </Modal>
  ) : null

  if (inline) {
    return (
      <>
        {card}
        {fingerprintDialog}
      </>
    )
  }

  return (
    <>
      <button
        type="button"
        className="j-btn"
        data-qa="remote-service"
        onClick={() => show(true)}
        title={t('检查远程服务器状态', 'Inspect remote server status')}
      >
        {info.enabled || info.phase === 'connected' ? <CheckCircle2 size={15} /> : <Cable size={15} />}
        {t('测试连接', 'Connection')}
      </button>
      {open && (
        <Modal title={t('远程服务器', 'Remote server')} close={close}>
          <div style={{ display: 'grid', gap: 12, minWidth: 0 }}>{card}</div>
        </Modal>
      )}
      {fingerprintDialog}
    </>
  )
}
