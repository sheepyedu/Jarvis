import React, { useEffect, useRef, useState } from 'react'
import {
  Check,
  Copy,
  Globe,
  KeyRound,
  Link2,
  LockKeyhole,
  RefreshCw,
  Smartphone,
  Unlink,
  Wifi,
} from 'lucide-react'
import { call, on, toast } from './api'
import { Modal } from './Shared'

const card: React.CSSProperties = {
  padding: 14,
  border: '1px solid color-mix(in srgb,currentColor 12%,transparent)',
  borderRadius: 14,
  display: 'grid',
  gap: 10,
  minWidth: 0,
}
const line: React.CSSProperties = { display: 'flex', alignItems: 'center', gap: 9, flexWrap: 'wrap' }
const note: React.CSSProperties = {
  opacity: 0.74,
  fontSize: 13,
  lineHeight: 1.55,
  margin: 0,
  overflowWrap: 'anywhere',
}
function Countdown({ expires }: { expires: number }) {
  const [now, clock] = useState(Date.now)
  useEffect(() => {
    const id = setInterval(() => clock(Date.now()), 1000)
    return () => clearInterval(id)
  }, [expires])
  const seconds = Math.max(0, Math.ceil(expires - now / 1000))
  return (
    <span role="timer" style={{ fontVariantNumeric: 'tabular-nums' }}>
      {Math.floor(seconds / 60)}:{String(seconds % 60).padStart(2, '0')}
    </span>
  )
}

export function PhoneRecovery({ state, t, busy, unsaved, inspect, network }: any) {
  const [expanded, expand] = useState(!!state.lanChanged)
  useEffect(() => {
    if (state.lanChanged) expand(true)
  }, [state.lanChanged, state.lan])
  const online = state.devices.filter((d) => d.online).length
  const retry = !!state.relayRetryAt && state.relayRetryAt > Date.now()
  return (
    <section style={{ display: 'grid', gap: 9, minWidth: 0 }} data-testid="phone-recovery">
      <div style={line}>
        <span className="grow" style={note} role="status">
          {t('设备在线', 'Devices online')} · {online} / {state.devices.length}
        </span>
        <button type="button" className="j-btn" data-testid="phone-recheck" disabled={busy} onClick={inspect}>
          <RefreshCw size={15} />
          {t('检查并重连', 'Check connection')}
        </button>
        <button
          type="button"
          className="j-flat"
          aria-expanded={expanded}
          data-testid="phone-handoff-toggle"
          onClick={() => expand((v) => !v)}
        >
          {expanded ? t('收起说明', 'Hide instructions') : t('换网后无法连接？', 'Changed networks?')}
        </button>
      </div>
      {retry && (
        <span style={note}>
          {t('中继下次重试 ', 'Relay retry in ')}
          <Countdown expires={state.relayRetryAt / 1000} />
        </span>
      )}
      {expanded && (
        <div style={{ ...card, padding: 12 }} data-testid="phone-handoff">
          <b>{t('恢复原有配对', 'Reconnect an existing phone')}</b>
          <span style={note}>
            {t(
              '在 iPhone 上选择原来的电脑记录。保留这条记录，待发送的更改才能在重连后继续同步。',
              'Choose the existing computer on iPhone. Keep that record so pending changes can sync after reconnecting.',
            )}
          </span>
          {state.relay ? (
            <>
              <span style={note}>
                {t(
                  '在 iPhone 的「设置 → 连接与中继」填入这台电脑保存的中继地址，再点「保存并重连」。地址变更时须重新输入令牌。',
                  'In Settings → Network & relay on iPhone, enter the saved relay URL and choose Save & reconnect. Re-enter your token if the URL changed.',
                )}
              </span>
              {unsaved ? (
                <span style={note}>
                  {t('请先保存下方的网络设置。', 'Save the network settings below first.')}
                </span>
              ) : state.canCopyRelay ? (
                <div style={line}>
                  <button
                    type="button"
                    className="j-btn"
                    disabled={busy}
                    data-testid="phone-copy-relay"
                    onClick={async () => {
                      try {
                        await call('phone.copyRelay')
                        toast(t('已复制中继地址，不含令牌', 'Relay URL copied without the token'))
                      } catch {
                        toast(
                          t(
                            '无法复制中继地址，请核对网络设置。',
                            'Could not copy the relay URL. Check network settings.',
                          ),
                        )
                      }
                    }}
                  >
                    <Copy size={15} />
                    {t('复制中继地址', 'Copy relay URL')}
                  </button>
                  <small style={note}>{t('仅复制地址，不含令牌。', 'The token stays private.')}</small>
                </div>
              ) : (
                <span style={note}>
                  {t(
                    '为避免泄露路径或凭据，此地址不能快捷复制。请在下方核对完整地址。',
                    'Quick copy is unavailable to protect paths or credentials. Check the full URL below.',
                  )}
                </span>
              )}
            </>
          ) : (
            <span style={note}>
              {t(
                '手机保存了配对时的局域网地址。可恢复电脑原来的局域网地址，或在电脑和 iPhone 上配置同一个可信中继。',
                'iPhone keeps the LAN address from pairing. Restore that address on the PC, or set up the same trusted relay on both devices.',
              )}
            </span>
          )}
          <span style={note}>
            {t(
              '重新扫码会新增设备，无法接续旧设备的待发送修改。请先核对同步状态。',
              'Scanning again adds another device. Pending edits do not transfer. Check sync before pairing again.',
            )}
          </span>
          <button type="button" className="j-btn" onClick={network}>
            <Globe size={15} />
            {t('查看网络设置', 'View network settings')}
          </button>
        </div>
      )}
    </section>
  )
}

export default function Phone({ lang }: { lang: string }) {
  const t = (zh: string, en: string) => (lang === 'en' ? en : zh)
  const [state, show] = useState<any>(null),
    [busy, working] = useState(false)
  const [edit, form] = useState<any>({}),
    [expiredAt, expire] = useState(0),
    [failed, failure] = useState(''),
    [confirmation, confirm] = useState<any>()
  const [copied, mark] = useState(false)
  const sequence = useRef(0)
  const network = useRef<HTMLDetailsElement>(null)
  const openNetwork = () => {
    if (!network.current) return
    network.current.open = true
    network.current.querySelector<HTMLInputElement>('input[type=url]')?.focus()
  }
  const message = (reason: string) =>
    (
      ({
        storage: t(
          'Windows 无法访问配对凭据，请检查当前用户的凭据保护。',
          'Windows could not access protected pairing credentials.',
        ),
        unavailable: t(
          '暂时无法连接，请检查本机网络或中继地址。',
          'Connection unavailable. Check the local network or relay address.',
        ),
        listen: t(
          '无法监听本机端口 47910，将自动重试。',
          'Could not open local port 47910. Retrying automatically.',
        ),
        network: t(
          '未找到可用的局域网，请选择网络或配置中继。',
          'No local network found. Select an adapter or configure a relay.',
        ),
        malformed: t('请检查设备名、中继地址和访问令牌。', 'Check the device name, relay URL, and token.'),
        unauthorized: t('测试模式仅允许连接本机。', 'Test mode allows loopback connections only.'),
        busy: t('正在等待上一条通知的回执。', 'A test notification is already pending.'),
        relay_loopback: t(
          '手机无法访问电脑的回环地址。请填写手机可达的 HTTPS 或 WSS 中继地址，或留空使用局域网。',
          'The phone cannot use a loopback relay. Enter a reachable HTTPS or WSS URL, or leave it blank for LAN.',
        ),
        relay_refused: t(
          '中继拒绝连接，请检查服务和端口。',
          'Relay refused the connection. Check the service and port.',
        ),
        relay_dns: t('无法解析中继域名。', 'Could not resolve the relay hostname.'),
        relay_tls: t(
          '无法验证中继的安全连接，请检查证书。',
          'Could not verify the secure relay connection. Check its certificate.',
        ),
        relay_offline: t('无法连接中继，请检查网络。', 'Relay unreachable. Check the network.'),
        relay_local: t(
          '本机无法建立网络连接，请检查可用端口和权限。',
          'Local connection failed. Check available ports and permissions.',
        ),
        relay_port: t('网络客户端不允许使用这个端口。', 'The network client blocks this port.'),
        relay_timeout: t(
          '中继回执超时，无法确认是否送达。未自动重发。',
          'Relay timed out. Delivery unknown. No automatic retry.',
        ),
        relay_unknown: t(
          '中继连接中断，无法确认是否送达。未自动重发。',
          'Relay connection interrupted. Delivery unknown. No automatic retry.',
        ),
        relay_cancelled: t(
          '已停止等待回执，已发出的通知仍可能送达。',
          'Stopped waiting. A submitted notification may still arrive.',
        ),
        relay_auth: t('中继拒绝授权，请检查访问令牌。', 'Relay access denied. Check the access token.'),
        relay_rate: t('中继请求过于频繁，请稍后再试。', 'The relay is rate limiting requests. Try later.'),
        relay_redirect: t(
          '中继请求被重定向，已停止。请核对地址。',
          'Relay redirect blocked. Check the relay URL.',
        ),
        relay_server: t(
          '中继服务异常，无法确认是否送达。未自动重发。',
          'Relay service error. Delivery unknown. No automatic retry.',
        ),
        relay_rejected: t(
          '中继拒绝本次通知，请检查地址和设备状态。',
          'Relay rejected the notification. Check its URL and the device status.',
        ),
        relay_response: t(
          '中继回执无效，无法确认是否送达。未自动重发。',
          'Invalid relay receipt. Delivery unknown. No automatic retry.',
        ),
      }) as Record<string, string>
    )[reason] ||
    t('连接未成功，请检查网络和设备状态。', 'Unable to connect. Check the network and device status.')
  // WebSocket retries are independent of a push POST. Never suggest a
  // notification was submitted, or that it will be sent again.
  const connectionMessage = (reason: string) => {
    switch (reason) {
      case 'relay_timeout':
        return t('中继连接超时。', 'Relay connection timed out.')
      case 'relay_unknown':
        return t('中继连接已中断。', 'Relay connection was interrupted.')
      case 'relay_server':
        return t('中继服务暂不可用。', 'Relay service temporarily unavailable.')
      case 'relay_rejected':
      case 'relay_response':
        return t('中继未接受连接，请检查服务地址。', 'Relay did not accept the connection. Check its URL.')
      default:
        return message(reason)
    }
  }
  const refresh = async () => {
    const n = ++sequence.current
    try {
      const next = await call('phone.status')
      if (n === sequence.current) {
        failure('')
        show(next)
        if (!next.qr) mark(false)
      }
    } catch (e) {
      if (n === sequence.current) failure(message(e.message))
    }
  }
  useEffect(() => {
    refresh()
    const unsubscribe = on('phone.changed', refresh)
    return () => {
      sequence.current++
      unsubscribe()
    }
  }, [])
  useEffect(() => {
    const expiry = state?.expires
    if (!expiry) return
    const id = setTimeout(() => expire(expiry), Math.max(0, expiry * 1000 - Date.now()))
    return () => clearTimeout(id)
  }, [state?.expires])
  const act = async (method: string, args: any = {}) => {
    if (method !== 'push') working(true)
    try {
      const next = await call('phone.' + method, args)
      if (method === 'push') {
        toast(
          next.delivered === 'queued'
            ? t('测试通知已进入队列', 'Test notification queued')
            : t('测试通知已发送', 'Test notification sent'),
        )
        return
      }
      if (method === 'reconnect')
        toast(
          next.devices.some((d) => d.online)
            ? t('连接已检查，在线设备保持连接。', 'Connection checked. Active phones stayed connected.')
            : next.lan || next.relayOnline
              ? t(
                  '电脑已就绪，请在手机上选择原来的配对记录。',
                  'PC ready. Choose the existing computer on your phone.',
                )
              : t(
                  '尚未恢复连接，请检查网络和中继设置。',
                  'Still offline. Check the network and relay settings.',
                ),
        )
      sequence.current++
      failure('')
      show({ ...next, uri: undefined })
      if (method !== 'reconnect' || !next.qr) mark(false)
      if (method === 'configure' && args.enabled === undefined)
        form((current) => (current === args ? {} : current))
    } catch (e) {
      toast(message(e.message))
    } finally {
      if (method !== 'push') working(false)
    }
  }
  if (failed)
    return (
      <div role="alert" style={card}>
        {failed}
        <button className="j-btn" onClick={refresh}>
          {t('重试', 'Retry')}
        </button>
      </div>
    )
  if (!state) return <p role="status">{t('正在读取设备…', 'Loading devices…')}</p>
  const validInvite = !!state.qr && state.expires > Date.now() / 1000 && state.expires !== expiredAt
  const relay = edit.relay ?? state.relay
  const address = edit.address ?? state.address
  const relayIssue = state.relayIssue || state.pairingIssue
  const allow = [
    ['read', t('只读', 'Read only')],
    ['workspace', t('工作区写入', 'Write workspace')],
    ['full', t('完全访问', 'Full access')],
  ]
  const confirmChange = (method: string, d: any, extra: any = {}) =>
    confirm({ method, device: d, args: { id: d.id, ...extra } })
  const deviceTag = (id: string) => {
    const short = id.slice(0, 8)
    return state.devices.some((other) => other.id !== id && other.id.startsWith(short)) ? id : short
  }
  return (
    <div style={{ display: 'grid', gap: 14, minWidth: 0 }} data-testid="phone-settings">
      <div style={card}>
        <label style={line}>
          <Smartphone size={20} />
          <b className="grow">{t('连接 iPhone', 'Connect iPhone')}</b>
          <input
            type="checkbox"
            role="switch"
            aria-label={t('允许手机连接', 'Enable phone access')}
            checked={state.enabled}
            disabled={busy || state.issue === 'storage'}
            onChange={(e) => act('configure', { enabled: e.target.checked })}
          />
        </label>
        <div style={note}>
          {t(
            '让 iPhone 连接这台电脑，查看聊天、待办和非私密记忆。电脑需保持开机并运行 Jarvis。',
            'Access chats, to-dos and non-private memories on iPhone. Keep this PC awake with Jarvis running.',
          )}
        </div>
        {state.enabled && (
          <div style={line}>
            <Wifi size={16} />
            <span data-testid="phone-endpoint" style={note}>
              {state.lan || t('局域网未连接', 'LAN unavailable')}
            </span>
            {state.relay && (
              <>
                <Globe size={16} />
                <span style={note}>
                  {state.relayOnline
                    ? t('中继在线', 'Relay online')
                    : state.relayIssue && !state.relayConnecting
                      ? t('中继离线', 'Relay offline')
                      : t('中继连接中', 'Connecting to relay')}
                </span>
              </>
            )}
          </div>
        )}
        {state.issue && (
          <span role="alert" style={{ ...note, color: '#df933b' }}>
            {message(state.issue)}
          </span>
        )}
        {state.invalidRelay && (
          <div role="alert" data-testid="phone-invalid-relay" style={note}>
            {t(
              '旧中继地址不可用，已停用中继。请在网络设置中填写手机可达的 HTTPS 或 WSS 地址，或移除旧配置以使用局域网。',
              'The saved relay is disabled. Enter a reachable HTTPS or WSS URL in network settings, or remove the old relay for LAN access.',
            )}{' '}
            <button
              type="button"
              className="j-btn"
              disabled={busy}
              onClick={() => act('configure', { relay: '' })}
            >
              {t('移除旧中继和令牌', 'Remove old relay and token')}
            </button>
          </div>
        )}
        {state.enabled && relayIssue && (
          <div role="alert" data-testid="phone-relay-error" style={{ ...note, overflowWrap: 'anywhere' }}>
            {!state.relayIssue && t('配对通道未就绪。', 'Pairing channel unavailable. ')}
            {connectionMessage(relayIssue)} {t('将自动重连。', 'Reconnecting automatically.')}
          </div>
        )}
        {state.enabled && state.lanChanged && state.lan && (
          <div role="status" style={note}>
            {t(
              '局域网地址已更换，手机可能仍在使用原地址。',
              'LAN address changed. The phone may still be using the previous address.',
            )}
          </div>
        )}
        {state.enabled && state.sandbox && (
          <div style={note}>
            {t(
              '测试模式使用本机回环地址，其他设备无法扫描连接。',
              'The test profile listens on loopback only. Other devices cannot pair.',
            )}
          </div>
        )}
        {state.enabled && !validInvite && (!!state.devices.length || state.issue || state.relay) && (
          <PhoneRecovery
            state={state}
            t={t}
            busy={busy}
            unsaved={edit.relay !== undefined || edit.token !== undefined}
            inspect={() => act('reconnect')}
            network={openNetwork}
          />
        )}
        {state.enabled && !validInvite && (
          <button
            type="button"
            className="j-btn primary"
            disabled={busy || !(state.lan || state.relay)}
            onClick={() => act('pair')}
          >
            <Link2 size={16} />
            {t('配对新设备', 'Pair a new device')}
          </button>
        )}
        {state.enabled && validInvite && (
          <div
            style={{
              ...card,
              gridTemplateColumns: 'repeat(auto-fit,minmax(min(205px,100%),1fr))',
              alignItems: 'center',
              gap: 16,
            }}
          >
            <img
              src={state.qr}
              data-testid="phone-qr"
              width={220}
              height={220}
              alt={t('一次性配对码', 'One-time pairing code')}
              style={{
                width: 'min(220px,100%)',
                height: 'auto',
                borderRadius: 12,
                imageRendering: 'pixelated',
                justifySelf: 'center',
              }}
            />
            <div style={{ display: 'grid', gap: 12, minWidth: 0 }}>
              <b>{t('在 iPhone 的 Jarvis 中选择扫一扫', 'Open the scanner in Jarvis on iPhone')}</b>
              <span style={{ ...note, opacity: 1 }}>
                {t('核对电脑名称和指纹后再连接', 'Verify the PC name and fingerprint before connecting')}
              </span>
              <div style={{ display: 'grid', gap: 4, minWidth: 0, overflowWrap: 'anywhere' }}>
                <b dir="auto">{state.name}</b>
                <code
                  data-testid="phone-fingerprint"
                  dir="ltr"
                  style={{ fontSize: 13, lineHeight: 1.5, userSelect: 'text' }}
                >
                  {state.fingerprint}
                </code>
              </div>
              <span style={note}>
                {t('请勿分享二维码。有效期剩余 ', 'Keep this code private. Expires in ')}
                <Countdown key={state.expires} expires={state.expires} />
              </span>
              <div style={line}>
                <button
                  className="j-btn"
                  disabled={busy}
                  onClick={async () => {
                    try {
                      await call('phone.copy')
                      mark(true)
                    } catch {
                      toast(t('无法访问剪贴板', 'Clipboard unavailable'))
                    }
                  }}
                >
                  {copied ? <Check size={16} /> : <Copy size={16} />}
                  {copied ? t('已复制', 'Copied') : t('复制配对链接', 'Copy link')}
                </button>
                {state.relay && state.hasToken && (
                  <button
                    type="button"
                    className="j-btn"
                    data-testid="phone-copy-relay-token"
                    disabled={busy}
                    onClick={async () => {
                      try {
                        await call('phone.copyRelayToken')
                        toast(
                          t(
                            '令牌已复制，请在手机确认页粘贴。60 秒后自动清除。',
                            'Relay token copied. Paste on your phone. Clipboard clears in 60 seconds.',
                          ),
                        )
                      } catch {
                        toast(t('无法复制中继令牌', 'Could not copy the relay token'))
                      }
                    }}
                  >
                    <KeyRound size={16} />
                    {t('复制中继令牌', 'Copy relay token')}
                  </button>
                )}
                <button className="j-btn" disabled={busy} onClick={() => act('pair', { refresh: true })}>
                  <RefreshCw size={16} />
                  {t('刷新', 'Refresh')}
                </button>
                <button className="j-btn" disabled={busy} onClick={() => act('cancel')}>
                  {t('取消配对', 'Cancel')}
                </button>
              </div>
            </div>
          </div>
        )}
      </div>
      <div style={card}>
        <b>
          {t('已配对设备', 'Paired devices')} · {state.devices.length}
        </b>
        <span style={note}>
          {t(
            '新设备的 Work 权限默认为只读。提高上限会允许手机发起可修改本机文件的任务。',
            'New devices have read-only Work access. Raising the limit allows tasks that can modify files on this PC.',
          )}
        </span>
        {state.devices.map((d) => (
          <div key={d.id} data-phone-device={d.id} style={card}>
            <div style={line}>
              <Smartphone size={19} />
              <b className="grow" style={{ overflowWrap: 'anywhere' }}>
                {d.name}
              </b>
              <span style={note}>
                {d.online
                  ? (d.via === 'relay' ? t('中继', 'Relay') : t('局域网', 'LAN')) +
                    (d.rtt ? ' · ' + d.rtt + ' ms' : '')
                  : t('离线', 'Offline')}
              </span>
            </div>
            <span style={note}>
              {t('设备 ID ', 'Device ID ')}
              {deviceTag(d.id)} · {t('上次连接 ', 'Last seen ')}
              {new Date(d.lastSeen).toLocaleString(lang === 'en' ? 'en' : 'zh-CN')}
            </span>
            <label style={line}>
              {t('Work 权限上限', 'Work access limit')}
              <select
                aria-label={t('权限上限', 'Access limit')}
                disabled={busy}
                value={d.access}
                onChange={(e) =>
                  e.target.value === 'read'
                    ? act('policy', { id: d.id, access: 'read' })
                    : confirmChange('policy', d, { access: e.target.value })
                }
              >
                {allow.map(([v, label]) => (
                  <option key={v} value={v}>
                    {label}
                  </option>
                ))}
              </select>
            </label>
            <div style={line}>
              <button
                className="j-btn"
                disabled={busy || !state.enabled || !state.relay}
                onClick={() => act(d.pushing ? 'cancelPush' : 'push', { id: d.id })}
              >
                {d.pushing ? t('停止等待', 'Stop waiting') : t('测试通知', 'Test notification')}
              </button>
              <button className="j-btn danger" disabled={busy} onClick={() => confirmChange('revoke', d)}>
                <Unlink size={15} />
                {t('撤销配对', 'Revoke')}
              </button>
            </div>
          </div>
        ))}
      </div>
      <details style={card} ref={network}>
        <summary style={{ cursor: 'pointer' }}>{t('网络和中继设置', 'Network and relay settings')}</summary>
        <form
          className="j-form"
          style={{ marginTop: 10 }}
          onSubmit={(e) => {
            e.preventDefault()
            if (!busy) act('configure', edit)
          }}
        >
          <label>
            {t('电脑名称', 'PC name')}
            <input
              disabled={busy}
              required
              maxLength={64}
              value={edit.name ?? state.name}
              onChange={(e) => form({ ...edit, name: e.target.value })}
            />
          </label>
          <label>
            {t('本地网络', 'Local network')}
            <select
              disabled={busy}
              value={address}
              onChange={(e) => form({ ...edit, address: e.target.value })}
            >
              <option value="">{t('自动选择', 'Automatic')}</option>
              {address && !state.addresses.some((a) => a.address === address) && (
                <option disabled value={address}>
                  {address} · {t('当前不可用', 'Unavailable')}
                </option>
              )}
              {state.addresses.map((a) => (
                <option key={a.address} value={a.address}>
                  {a.name} · {a.address}
                </option>
              ))}
            </select>
          </label>
          <label>
            {t('中继地址（可选）', 'Relay URL (optional)')}
            <input
              disabled={busy}
              type="url"
              value={relay}
              onChange={(e) =>
                form({
                  ...edit,
                  relay: e.target.value,
                  token: e.target.value === state.relay ? undefined : '',
                })
              }
              placeholder="https://relay.example.com"
            />
          </label>
          <label>
            {t('访问令牌', 'Access token')}
            <input
              type="password"
              autoComplete="off"
              disabled={busy || !relay}
              value={edit.token ?? ''}
              onChange={(e) => form({ ...edit, token: e.target.value })}
              placeholder={
                state.hasToken && edit.token === undefined ? t('已保存', 'Saved') : t('可选', 'Optional')
              }
            />
          </label>
          {state.hasToken && (
            <button
              className="j-btn"
              type="button"
              disabled={busy || relay !== state.relay}
              onClick={() => form({ ...edit, token: edit.token === '' ? undefined : '' })}
            >
              {edit.token === ''
                ? t('保存后将移除令牌 · 撤销', 'Token will be removed on save · Undo')
                : t('移除令牌', 'Clear token')}
            </button>
          )}
          {relay && (
            <label style={line}>
              <input
                type="checkbox"
                disabled={busy}
                checked={edit.pushSandbox ?? state.pushSandbox}
                onChange={(e) => form({ ...edit, pushSandbox: e.target.checked })}
              />
              {t('使用 APNs 沙盒（开发版 iPhone 应用）', 'Use sandbox APNs for development iPhone builds')}
            </label>
          )}
          <div style={note}>
            <LockKeyhole size={14} />{' '}
            {t(
              '已设置中继时，iPhone 优先通过中继连接。若你已允许局域网备用连接，中继不可用时会尝试直连。消息采用端到端加密。',
              'iPhone tries the relay first when configured, then uses LAN if fallback is allowed. Messages are end-to-end encrypted.',
            )}
          </div>
          <button className="j-btn primary" type="submit" disabled={busy || !Object.keys(edit).length}>
            {t('保存并重新连接', 'Save and reconnect')}
          </button>
        </form>
      </details>
      {confirmation && (
        <Modal title={confirmation.device.name} close={() => confirm(null)}>
          <div style={note} data-testid="phone-confirm-device">
            {t('设备 ID ', 'Device ID ')}
            {deviceTag(confirmation.device.id)} · {t('配对时间 ', 'Paired ')}
            {new Date(confirmation.device.pairedAt).toLocaleString(lang === 'en' ? 'en' : 'zh-CN')}
          </div>
          <p>
            {confirmation.method === 'revoke'
              ? t(
                  '撤销后手机会立即断开，重新连接需要再次配对。',
                  'This phone will disconnect and must pair again.',
                )
              : confirmation.args.access === 'full'
                ? t(
                    '允许此设备在项目目录外读写文件，发起完全访问的 Work 任务？',
                    'Allow this device to launch Work tasks that can read and write files outside the project?',
                  )
                : t(
                    '允许此设备发起可修改项目文件的 Work 任务？',
                    'Allow Work tasks that modify project files?',
                  )}
          </p>
          <div className="j-line end">
            <button className="j-btn" onClick={() => confirm(null)}>
              {t('取消', 'Cancel')}
            </button>
            <button
              className="j-btn danger"
              onClick={() => {
                act(confirmation.method, confirmation.args)
                confirm(null)
              }}
            >
              {confirmation.method === 'revoke' ? t('撤销配对', 'Revoke') : t('允许', 'Allow')}
            </button>
          </div>
        </Modal>
      )}
    </div>
  )
}
