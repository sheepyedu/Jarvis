import { NotificationSettings } from './Inbox'
import React, { useEffect, useRef, useState } from 'react'
import {
  AudioLines,
  Bell,
  ChevronRight,
  CircleArrowDown,
  CircleX,
  FileUp,
  Folder,
  KeyRound,
  LockKeyhole,
  Mic,
  Monitor,
  Pencil,
  Plus,
  RefreshCw,
  Server,
  Settings,
  Shield,
  Smartphone,
  Trash2,
  User,
} from 'lucide-react'
import { useApp, Modal, Logo } from './Shared'
import { Appearance } from './Appearance'
import { run, toast, call, labels, on } from './api'
import './SettingsParity.css'
const VoicePreferences = React.lazy(() =>
  import('./Voice').then(({ VoicePreferences }) => ({ default: VoicePreferences })),
)
const phones = import.meta.glob('./Phone.tsx')
const Phone = phones['./Phone.tsx'] ? (React.lazy(phones['./Phone.tsx'] as any) as any) : null
function ClientConfig({ agent, refresh }: any) {
  const { t } = useApp(),
    [data, set] = useState<any>()
  const [saving, wait] = useState(false)
  const [error, fail] = useState(false)
  const [retry, reload] = useState(0)
  const [approved, approve] = useState(false)
  const [saved, done] = useState(false)
  const target = useRef('')
  const change = (key, value) => {
    if (['path', 'baseURL', 'apiKey'].includes(key)) approve(false)
    done(false)
    set((d) => {
      const next = { ...d, [key]: value }
      if (value === undefined) delete next[key]
      return next
    })
  }
  useEffect(() => {
    let active = true
    fail(false)
    call('agents.config', { agent })
      .then((cfg) => {
        if (!active) return
        target.current = cfg.baseURL || ''
        set(cfg)
      })
      .catch(() => {
        if (active) fail(true)
      })
    return () => {
      active = false
    }
  }, [agent, retry])
  if (!data)
    return error ? (
      <div className="sp-row" role="alert">
        {t('无法读取客户端设置', 'Could not load client settings')}
        <button className="j-btn" onClick={() => reload((n) => n + 1)}>
          {t('重试', 'Retry')}
        </button>
      </div>
    ) : (
      <p role="status">{t('正在读取…', 'Loading…')}</p>
    )
  const changedAddress = data.hasKey && data.baseURL !== target.current && data.apiKey === undefined
  const freshKey = !!data.apiKey?.trim()
  const custom = freshKey && !!data.baseURL
  const blocked = changedAddress || (custom && !approved)
  const client = ['codex', 'claude', 'dsh'].includes(agent)
  return (
    <form
      className="j-form"
      onSubmit={async (e) => {
        e.preventDefault()
        if (saving || blocked) return
        wait(true)
        try {
          const { apiKey: _secret, ...result } = await call('agents.configure', { ...data, agent })
          target.current = result.baseURL || ''
          set(result)
          approve(false)
          done(true)
          refresh()
          toast(t('已保存', 'Saved'))
        } catch (e) {
          toast(e)
        } finally {
          wait(false)
        }
      }}
    >
      <small>
        {t(
          '只选择可信的程序。CLI 会处理对话内容和对应的凭据。',
          'Choose trusted executables. The CLI processes your messages and provider credentials.',
        )}
      </small>
      {['path', 'desktopPath'].map((k, i) => (
        <div key={k} className="j-line">
          <span>{i ? 'Desktop' : 'CLI'}</span>
          <input
            className="grow"
            aria-label={i ? 'Desktop' : 'CLI'}
            disabled={saving}
            value={data[k]}
            onChange={(e) => change(k, e.target.value)}
            placeholder={t('自动查找 .exe', 'Find .exe automatically')}
          />
          <button
            type="button"
            className="ic"
            disabled={saving}
            aria-label={(i ? 'Desktop' : 'CLI') + t(' · 选择程序', ' · Choose executable')}
            onClick={async () => {
              const f = await run('pick')
              if (f) change(k, f)
            }}
          >
            <Folder />
          </button>
        </div>
      ))}
      {client && (
        <>
          <div className="sp-row sp-rule">
            <KeyRound size={16} />
            <b>{agent === 'codex' ? 'Responses API' : agent === 'dsh' ? 'DeepSeek API' : 'Anthropic API'}</b>
            <small>
              {data.hasKey ? t('密钥已保存', 'Key saved') : t('使用客户端配置', 'Client settings')}
            </small>
          </div>
          <input
            disabled={saving}
            aria-label="API URL"
            type="url"
            placeholder="API URL"
            value={data.baseURL}
            onChange={(e) => change('baseURL', e.target.value)}
          />
          <input
            placeholder={
              data.apiKey === ''
                ? t('保存后移除', 'Remove on save')
                : data.hasKey
                  ? t('已保存密钥，留空不更改', 'Key saved. Leave unchanged to keep')
                  : 'API Key'
            }
            disabled={saving}
            type="password"
            value={data.apiKey || ''}
            autoComplete="off"
            aria-label="API Key"
            onChange={(e) => change('apiKey', e.target.value.trim() ? e.target.value : undefined)}
          />
          {data.hasKey && (
            <button
              type="button"
              className="j-btn"
              disabled={saving}
              onClick={() => change('apiKey', data.apiKey === '' ? undefined : '')}
            >
              {data.apiKey === ''
                ? t('保存后将移除密钥 · 撤销', 'Key will be removed on save · Undo')
                : t('移除密钥', 'Remove key')}
            </button>
          )}
          <input
            disabled={saving}
            aria-label={t('模型 ID', 'Model ID')}
            placeholder={t('模型 ID', 'Model ID')}
            value={data.model}
            onChange={(e) => change('model', e.target.value)}
          />
          {changedAddress && (
            <small role="alert">
              {t('更换 API 地址时需重新输入密钥。', 'Re-enter the key to change the API URL.')}
            </small>
          )}
          {custom && (
            <label className="sp-check">
              <input
                type="checkbox"
                checked={approved}
                disabled={saving}
                onChange={(e) => approve(e.target.checked)}
              />
              {t(
                '我信任此地址，并允许向它发送 API 密钥与请求内容。',
                'I trust this endpoint to receive the API key and request content.',
              )}
            </label>
          )}
        </>
      )}
      <div className="sp-row">
        <small className="grow" role="status">
          {saving ? t('正在保存…', 'Saving…') : saved ? t('已保存', 'Saved') : ''}
        </small>
        <button disabled={saving || blocked} className="j-btn primary">
          {t('保存', 'Save')}
        </button>
      </div>
    </form>
  )
}
// Only read summaries on General. Each refresh supersedes older responses,
// including a slow reply arriving after a device has been revoked.
function useSnapshot(method: string, project: (v: any) => any = (v) => v, topic = '', watchFocus = false) {
  const [value, set] = useState<any>()
  const [pending, wait] = useState(true)
  const revision = useRef(0)
  const read = () => {
    const id = ++revision.current
    wait(true)
    call(method)
      .then((v) => {
        if (id === revision.current) set(project(v))
      })
      .catch(() => {
        if (id === revision.current) set(null)
      })
      .finally(() => {
        if (id === revision.current) wait(false)
      })
  }
  useEffect(() => {
    read()
    const off = topic ? on(topic, read) : undefined
    if (watchFocus) window.addEventListener('focus', read)
    return () => {
      revision.current++
      off?.()
      window.removeEventListener('focus', read)
    }
  }, [method, topic, watchFocus])
  return { value, pending, read }
}

function SystemPermissions() {
  const { t, boot } = useApp()
  const [open, show] = useState(false)
  const { value: status, pending, read } = useSnapshot('permissions.status', undefined, '', true)
  const denied = ['restricted', 'denied'].includes(status?.microphone)
  const mic = denied
    ? t('麦克风访问受限', 'Microphone restricted')
    : status?.microphone === 'granted'
      ? t('已允许', 'Allowed')
      : t('请在系统设置中核对', 'Check in Windows Settings')
  const description = denied ? mic : t('检查权限', 'Check permissions')
  return (
    <>
      <button
        className={'sp-row sp-access' + (denied ? ' sp-alert' : '')}
        onClick={() => show(true)}
        data-qa="permissions"
      >
        <Shield size={16} />
        <b className="grow">{t('系统权限', 'System permissions')}</b>
        <span>{description}</span>
        <ChevronRight size={13} />
      </button>
      {open && (
        <Modal
          title={t('系统权限', 'System permissions')}
          close={() => show(false)}
          symbol={<Shield />}
          doneLabel={t('完成', 'Done')}
        >
          <div className="sp-stack" data-qa="permissions-sheet">
            <div className="sp-card">
              <div className="sp-row">
                <Mic size={16} />
                <b className="grow">{t('麦克风', 'Microphone')}</b>
                <small role="status">{pending ? t('正在检查…', 'Checking…') : mic}</small>
              </div>
              <p>
                {t(
                  '语音通话需要麦克风。可在 Windows 设置 → 隐私和安全性 → 麦克风中允许桌面应用访问。检查权限不会启动录音。',
                  'Calls need microphone access. Allow desktop apps under Windows Settings → Privacy & security → Microphone. Checking permissions does not record audio.',
                )}
              </p>
              <div className="sp-row">
                <button className="j-btn" disabled={pending} onClick={read}>
                  <RefreshCw size={13} />
                  {t('重新检查', 'Check again')}
                </button>
                <button
                  className="j-btn"
                  disabled={boot.sandbox}
                  onClick={() => run('permissions.microphone')}
                >
                  {t('麦克风隐私设置', 'Microphone privacy settings')}
                </button>
              </div>
            </div>
            <div className="sp-card">
              <div className="sp-row">
                <Bell size={16} />
                <b className="grow">{t('桌面通知', 'Desktop notifications')}</b>
                <small>
                  {boot.settings.notify
                    ? t('应用内已启用', 'Enabled in Jarvis')
                    : t('应用内已关闭', 'Disabled in Jarvis')}
                </small>
              </div>
              <p>
                {t(
                  '在 Windows 的“系统 → 通知”中允许 Jarvis，并检查勿扰模式。回到通用设置可发送测试通知。',
                  'Allow Jarvis under System → Notifications and check Do not disturb. Send a test notification from General.',
                )}
              </p>
              <button className="j-btn" disabled={boot.sandbox} onClick={() => run('inbox.system')}>
                {t('打开系统通知设置', 'Windows notification settings')}
              </button>
            </div>
            {boot.sandbox && (
              <small>
                {t(
                  '隔离测试不会打开 Windows 设置。',
                  'Windows Settings is unavailable in this test profile.',
                )}
              </small>
            )}
          </div>
        </Modal>
      )}
    </>
  )
}

function Identity({ update }: any) {
  const { t, boot } = useApp()
  const p = boot.profile
  const display = boot.settings.name || t('个人空间', 'Personal space')
  const current = typeof p?.customName === 'string' ? p.customName : boot.settings.name
  const [draft, edit] = useState<string | null>(null)
  const [busy, wait] = useState(false)
  const [failed, error] = useState(false)
  const [broken, hide] = useState('')
  const submit = async (text: string) => {
    const name = text.trim()
    if (name === current) {
      edit(null)
      return
    }
    const result = await update({ name })
    if (result) edit((previous) => (previous === text ? null : previous))
  }
  const identity = async (action: string) => {
    if (busy) return
    wait(true)
    error(false)
    try {
      await call('identity.' + action)
      hide('')
    } catch {
      error(true)
    } finally {
      wait(false)
    }
  }
  const loading = busy || p?.status === 'loading'
  const note = failed
    ? boot.sandbox
      ? t('隔离测试不会读取本机 GitHub 资料。', 'This profile cannot access GitHub during an isolated test.')
      : p?.login
        ? t('刷新失败，已保留之前的资料。', 'Refresh failed. The previous profile was kept.')
        : t('请检查网络和 gh 登录后刷新。', 'Check your network and gh sign-in, then refresh.')
    : {
        partial: t('暂时无法显示头像，可稍后刷新。', 'Avatar unavailable. Refresh to retry.'),
        stale: t('刷新失败，已保留之前的资料。', 'Refresh failed. The previous profile was kept.'),
        sessionOnly: t(
          '无法保存资料，当前仅在本次运行中生效。',
          'The profile could only be loaded for this session.',
        ),
        removalFailed: t('已停用，无法删除本机缓存。', 'Disabled. Could not remove the local cache.'),
        unavailable: t('请检查网络和 gh 登录后刷新。', 'Check your network and gh sign-in, then refresh.'),
      }[p?.status]
  const avatar =
    p?.enabled && /^data:image\/(?:png|webp|jpeg);base64,/.test(p?.avatar || '') && p.avatar !== broken
      ? p.avatar
      : ''
  return (
    <div className="sp-profile">
      <div className="sp-row">
        {avatar ? (
          <img src={avatar} className="j-avatar" alt="" onError={() => hide(avatar)} />
        ) : (
          <span className="j-avatar">{Array.from(String(display))[0]?.toUpperCase()}</span>
        )}
        <div className="grow truncate">
          <strong title={display}>{display}</strong>
          <small className="truncate">
            {loading
              ? t('正在读取 GitHub 资料…', 'Loading GitHub profile…')
              : p?.enabled && p.login
                ? 'GitHub  ·  @' + p.login
                : p
                  ? t('使用 GitHub 头像和用户名', 'Use GitHub photo and username')
                  : t('本机个人资料', 'Local profile')}
          </small>
        </div>
        {p?.enabled && (
          <button
            type="button"
            className="ic"
            aria-label={t('刷新本机 GitHub 资料', 'Refresh GitHub profile')}
            disabled={loading}
            onClick={() => identity('refresh')}
          >
            <RefreshCw size={15} />
          </button>
        )}
        {p && (
          <input
            className="sp-switch"
            type="checkbox"
            role="switch"
            aria-label={t('使用 GitHub 资料', 'Use GitHub profile')}
            title={t(
              '关闭后移除本机资料，保留 GitHub 登录和连接器。',
              'Turning off removes the cached profile and keeps your GitHub login and connectors.',
            )}
            disabled={loading}
            checked={!!p.enabled}
            onChange={(e) => identity(e.currentTarget.checked ? 'refresh' : 'disconnect')}
          />
        )}
      </div>
      {note && <small role="status">{note}</small>}
      <div className="sp-row">
        <label htmlFor="sp-name" className="grow">
          {t('自定义称呼', 'Display name')}
        </label>
        <div className="sp-name">
          <input
            id="sp-name"
            value={draft ?? current ?? ''}
            maxLength={100}
            placeholder={p?.login || p?.systemName || t('使用系统名称', 'System name')}
            onChange={(e) => edit(e.currentTarget.value)}
            onBlur={(e) => {
              if (draft !== null && !e.currentTarget.parentElement.contains(e.relatedTarget as Node))
                void submit(e.currentTarget.value)
            }}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.nativeEvent.isComposing) e.currentTarget.blur()
            }}
          />
          {!!(draft ?? current)?.trim() && (
            <button
              type="button"
              aria-label={t('恢复自动称呼', 'Restore automatic name')}
              title={t('恢复自动称呼', 'Restore automatic name')}
              onMouseDown={(e) => e.preventDefault()}
              onBlur={(e) => {
                if (draft !== null && !e.currentTarget.parentElement.contains(e.relatedTarget as Node))
                  void submit(draft)
              }}
              onClick={() => {
                edit('')
                void submit('')
              }}
            >
              <CircleX size={15} />
            </button>
          )}
        </div>
      </div>
    </div>
  )
}

function Devices({ select }: any) {
  const { t, boot } = useApp()
  const { value: phone } = useSnapshot(
    'phone.status',
    (v) => ({
      enabled: v.enabled,
      total: v.devices.length,
      online: v.devices.filter((d) => d.online).length,
      issue: v.issue,
    }),
    'phone.changed',
  )
  const count = boot.settings.hosts?.length || 0
  return (
    <div className="sp-card sp-devices">
      <button className="sp-row" onClick={() => select('phone')}>
        <Smartphone size={18} />
        <div className="grow">
          <b>{t('连接 iPhone', 'Connect iPhone')}</b>
          <small>
            {!phone
              ? phone === null
                ? t('无法读取设备状态', 'Device status unavailable')
                : t('正在读取设备…', 'Loading devices…')
              : phone.issue
                ? t('请检查连接设置', 'Check connection settings')
                : !phone.enabled
                  ? t('手机端连接已关闭', 'Phone access is off')
                  : !phone.total
                    ? t(
                        '添加设备，连接后同步聊天、待办与记忆',
                        'Add a device to sync chats, to-dos and memories',
                      )
                    : t('设备在线', 'Devices online') + ' · ' + phone.online + ' / ' + phone.total}
          </small>
        </div>
        <ChevronRight size={14} />
      </button>
      <button className="sp-row" onClick={() => select('hosts')}>
        <Server size={18} />
        <div className="grow">
          <b>{t('远程服务器', 'Remote servers')}</b>
          <small>
            {count
              ? t('已保存', 'Saved') + ' · ' + count
              : t('为 Work 添加 SSH 主机', 'Add an SSH host for Work')}
          </small>
        </div>
        <ChevronRight size={14} />
      </button>
    </div>
  )
}

function Account({ close, setup }: any) {
  const { t, boot } = useApp()
  const {
    value: c,
    pending,
    read,
  } = useSnapshot('agents.status', (rows) => rows.find((item) => item.agent === 'codex') || null)
  const api = c?.hasKey
  const custom = api && c.baseURL && c.baseURL !== 'https://api.openai.com/v1'
  const usage = api ? 'https://platform.openai.com/usage' : 'https://chatgpt.com/codex/settings/usage'
  return (
    <Modal
      title={t('账户与额度', 'Account & usage')}
      close={close}
      doneLabel={t('完成', 'Done')}
      symbol={<User />}
    >
      <div className="sp-stack" data-qa="usage">
        <div className="sp-row">
          <Logo name="codex" size={38} />
          <div className="grow">
            <b>Codex</b>
            <small>
              {pending
                ? t('正在读取…', 'Loading…')
                : !c
                  ? t('无法读取本机配置', 'Configuration unavailable')
                  : api
                    ? 'Responses API'
                    : t('使用本机客户端配置', 'Using client settings')}
            </small>
          </div>
          <button className="j-btn" disabled={pending} onClick={read}>
            <RefreshCw size={14} />
            {t('刷新', 'Refresh')}
          </button>
        </div>
        {c && (
          <div className="sp-card sp-facts">
            <div>
              CLI{' '}
              <small>
                {c.simulated
                  ? t('模拟', 'Simulated')
                  : c.installed
                    ? t('已检测', 'Detected')
                    : t('未检测到', 'Not detected')}
              </small>
            </div>
            <div>
              Desktop{' '}
              <small>
                {c.simulated
                  ? t('模拟', 'Simulated')
                  : c.desktop
                    ? t('已检测', 'Detected')
                    : t('未检测到', 'Not detected')}
              </small>
            </div>
            <div>
              {t('模型', 'Model')}
              <small>{c.model || t('跟随客户端', 'Client default')}</small>
            </div>
            {custom && (
              <div>
                {t('自定义服务', 'Custom endpoint')}
                <small>{URL.canParse(c.baseURL) ? new URL(c.baseURL).origin : '—'}</small>
              </div>
            )}
          </div>
        )}
        <p>
          {custom
            ? t('请在自定义服务的控制台核对可用额度。', 'Check available usage with your custom provider.')
            : t(
                '本机程序检测无法确认登录状态或剩余额度。请在官方客户端或用量页面核对当前账户。',
                'Client detection cannot confirm sign-in or remaining usage. Verify the active account in the provider app or usage page.',
              )}
        </p>
        <div className="sp-row">
          <button className="j-btn" onClick={setup}>
            {t('智能体接入', 'Agent setup')}
          </button>
          {c && !custom && (
            <button
              className="j-btn primary"
              disabled={boot.sandbox}
              title={usage}
              onClick={() => run('open', { url: usage })}
            >
              {api ? t('查看 API 用量', 'View API usage') : t('查看 Codex 用量', 'View Codex usage')}
            </button>
          )}
        </div>
      </div>
    </Modal>
  )
}

function General({ update, select, close, openAgents }: any) {
  const { t, boot } = useApp(),
    s = boot.settings
  const { value: api } = useSnapshot('agents.config', (c) => !!c.hasKey, 'native.config')
  const [account, show] = useState(false)
  return (
    <div className="j-form desk-general desk-identity">
      <SystemPermissions />
      <Identity update={update} />
      <Appearance settings={s} t={t} update={update} />
      <div className="sp-row sp-card sp-agent">
        <div className="grow">
          <div className="j-line">
            <Logo name="codex" size={18} />
            <b>Codex</b>
          </div>
          <small>
            {api
              ? 'Responses API'
              : api === null
                ? t('配置状态未知', 'Configuration unknown')
                : t('使用自己的订阅', 'Use your own subscription')}
          </small>
        </div>
        <button className="j-btn" data-qa="agent-setup" onClick={openAgents}>
          {t('智能体接入', 'Agent setup')}
        </button>
        <button className="j-btn" onClick={() => show(true)}>
          {t('账户与额度', 'Account & usage')}
        </button>
      </div>
      {account && (
        <Account
          close={() => show(false)}
          setup={() => {
            show(false)
            openAgents()
          }}
        />
      )}
      <Devices select={select} />
      <div className="sp-card sp-options">
        <label>
          {t('聊天字号', 'Chat text size')}
          <input
            type="range"
            min="13"
            max="22"
            value={s.fontSize}
            onChange={(e) => update({ fontSize: +e.currentTarget.value })}
          />
          <output>{s.fontSize}</output>
        </label>
        <label>
          {t('桌面通知', 'Notifications')}
          <input
            className="sp-switch"
            type="checkbox"
            checked={s.notify}
            onChange={(e) => update({ notify: e.currentTarget.checked })}
          />
        </label>
        <NotificationSettings t={t} settings={s} update={update} />
      </div>
      <div className="sp-card">
        <div className="sp-row">
          <Monitor size={16} />
          <b className="grow">{t('开始使用', 'Getting started')}</b>
          <button
            className="j-btn"
            onClick={async () => {
              try {
                window.localStorage?.removeItem('jarvis.tour.progress.v1')
              } catch {}
              if (await update({ guided: {} })) close()
            }}
          >
            {t('重新显示首次指引', 'Show tours again')}
          </button>
        </div>
        <p>
          {t(
            '关闭主窗口后，Jarvis 留在系统托盘，定时任务继续运行。',
            'After the main window closes, scheduled tasks keep running in the system tray.',
          )}
        </p>
      </div>
      <div className="sp-row sp-links">
        <button title={t('软件更新', 'Software Update')} onClick={() => select('about')}>
          Jarvis · {boot.version} <ChevronRight size={12} />
        </button>
        <button onClick={() => run('showData')}>
          <Folder size={14} />
          {t('本机数据文件夹', 'Local data folder')}
        </button>
      </div>
    </div>
  )
}

const newHost = () => ({
  label: '',
  host: '',
  port: '22',
  cwd: '~',
  user: '',
  proxyJump: '',
  identityFile: '',
})
// Suggestions only. Never evaluate a shell, Includes, Match or proxy
// directives. Ignore identity paths: choosing a private key is separate.
function sshSuggestions(text: string) {
  if (text.includes('\0') || /-----BEGIN [^\n]*PRIVATE KEY-----/.test(text)) return []
  const result = new Map<string, Record<string, string>>()
  let active: string[] = []
  for (const line of text.split(/\r?\n/)) {
    const match = /^\s*([a-z]+)(?:\s*=\s*|\s+)(.*)$/i.exec(line)
    if (!match) continue
    const key = match[1].toLowerCase()
    const fields = match[2]
      .split('#')[0]
      .trim()
      .split(/\s+/)
      .map((s) => s.replace(/^"([^"]+)"$|^'([^']+)'$/, '$1$2'))
    if (key === 'match') {
      active = []
      continue
    }
    if (key === 'host') {
      active = fields.filter((x) => /^[a-zA-Z0-9_][.a-zA-Z0-9_-]{0,254}$/.test(x))
      for (const alias of active) if (!result.has(alias)) result.set(alias, {})
      continue
    }
    if (fields.length === 1 && ['hostname', 'user', 'port'].includes(key))
      for (const alias of active) result.get(alias)![key] ??= fields[0]
  }
  return Array.from(result, ([alias, row]) => ({
    alias,
    host: row.hostname ?? alias,
    user: row.user ?? '',
    port: row.port ?? '',
  })).filter(
    (h) =>
      /^(?:[a-zA-Z0-9_][.a-zA-Z0-9_-]{0,254}|[a-fA-F0-9:]+)$/.test(h.host) &&
      (!h.user || /^[a-zA-Z0-9_][a-zA-Z0-9_.$-]{0,127}$/.test(h.user)) &&
      (!h.port || (/^\d{1,5}$/.test(h.port) && +h.port > 0 && +h.port <= 65535)),
  )
}

const REMOTE_AGENTS = [
  ['codex', 'Codex'],
  ['claude', 'Claude'],
  ['antigravity', 'Antigravity'],
] as const

const CALM_RECONNECT_REVEAL_MS = 2000

function hostMatches(a: any, b: any) {
  if (!a || !b) return false
  if (a.id && b.id) return a.id === b.id
  return (
    a.host === b.host &&
    (a.user || '') === (b.user || '') &&
    (a.port || null) === (b.port || null) &&
    (a.identityFile || '') === (b.identityFile || '') &&
    (a.proxyJump || '') === (b.proxyJump || '')
  )
}

function remoteFailureReason(phase: string, t: (zh: string, en: string) => string) {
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

function RemoteServerCard({ host, busy, onEdit, onRemove }: any) {
  const { t } = useApp()
  const [info, setInfo] = useState<any>({})
  const [testing, setTesting] = useState(false)
  const [issue, setIssue] = useState('')
  const [pendingFingerprint, setPendingFingerprint] = useState('')
  const [now, setNow] = useState(() => Date.now())
  const req = useRef(0)
  const endpoint = `${host.user ? host.user + '@' : ''}${host.host}:${host.port || 22}`
  const displayName = host.label || host.host

  useEffect(() => {
    const ticket = ++req.current
    call('agents.remoteState', { host })
      .then((v) => {
        if (req.current === ticket) setInfo(v || {})
      })
      .catch(() => {})
    return () => {
      req.current++
    }
  }, [JSON.stringify(host)])

  useEffect(() => {
    return on('remote.state', (payload) => {
      if (hostMatches(payload?.host, host)) {
        setInfo((prev: any) => ({ ...prev, ...payload }))
      }
    })
  }, [JSON.stringify(host)])

  const rawPhase: string = info?.phase || 'idle'
  const downSince: number | null = typeof info?.downSince === 'number' ? info.downSince : null
  const nextRetryAt: number | null = typeof info?.nextRetryAt === 'number' ? info.nextRetryAt : null
  const reconnecting = rawPhase === 'reconnecting'

  useEffect(() => {
    if (!reconnecting && !downSince) return
    const timer = setInterval(() => setNow(Date.now()), 500)
    return () => clearInterval(timer)
  }, [reconnecting, downSince])

  const testConnection = async (confirmedFingerprint?: string) => {
    if (testing) return
    const ticket = ++req.current
    setTesting(true)
    setIssue('')
    try {
      const v = await call('agents.remoteTest', {
        host,
        ...(confirmedFingerprint ? { confirmedFingerprint } : {}),
      })
      if (req.current !== ticket) return
      if (v?.needsConfirmation && v?.fingerprint) {
        setPendingFingerprint(v.fingerprint)
      } else {
        setPendingFingerprint('')
        setInfo(v || {})
      }
    } catch (e: any) {
      if (req.current === ticket) {
        setIssue(e?.message || t('无法连接服务器', 'Could not reach server'))
      }
    } finally {
      if (req.current === ticket) setTesting(false)
    }
  }

  const stopped = ['failed', 'authRequired', 'hostKeyChanged', 'serverReplaced'].includes(rawPhase)
  const showReconnectBanner =
    reconnecting && (!downSince || now - downSince >= CALM_RECONNECT_REVEAL_MS)
  const retryCountdown = nextRetryAt ? Math.max(0, Math.ceil((nextRetryAt - now) / 1000)) : 0

  const phase = testing || rawPhase === 'connecting'
    ? 'connecting'
    : stopped || issue || info.status === 'offline' || info.status === 'failed'
      ? 'offline'
      : reconnecting
        ? 'reconnecting'
        : rawPhase === 'connected' || info.enabled || info.status === 'connected' || info.status === 'activated'
          ? 'online'
          : 'idle'

  const statusText = {
    online: t('在线', 'Online'),
    connecting: t('连接中…', 'Connecting…'),
    reconnecting: t('自动重连中…', 'Reconnecting…'),
    offline: t('连接异常', 'Disconnected'),
    idle: t('待测试', 'Not tested'),
  }[phase]

  const fingerprint =
    info.hostKeyFingerprint ||
    info.fingerprint ||
    host.trustedFingerprint ||
    host.fingerprint ||
    (info.hostId ? 'SHA256:' + String(info.hostId).slice(0, 16) : null)

  const detected = info.detectedAgents || info.agents || {}

  return (
    <>
      <div className="sp-card sp-host-card" data-qa="saved-host" data-host-status={phase} data-remote-phase={rawPhase}>
        <div className="sp-row sp-host-head">
          <i className={'sp-dot sp-dot-' + phase} aria-hidden="true" />
          <div className="grow truncate">
            <div className="sp-host-title">
              <b className="truncate">{displayName}</b>
              <small className="sp-host-endpoint truncate">
                {endpoint}
                {host.proxyJump ? ` · ProxyJump ${host.proxyJump}` : ''}
              </small>
            </div>
          </div>
          <span className={'sp-status-pill sp-status-' + phase} role="status">
            {statusText}
          </span>
        </div>

        <div className="sp-host-meta">
          {fingerprint ? (
            <span className="sp-fp-badge" title={fingerprint}>
              <KeyRound size={11} />
              <code>{fingerprint}</code>
            </span>
          ) : (
            <span className="sp-fp-badge sp-fp-muted">
              <KeyRound size={11} />
              {t('OpenSSH 指纹核验', 'OpenSSH host key')}
            </span>
          )}
          <span className="sp-memory-off" data-qa="remote-memory-off">
            <LockKeyhole size={11} />
            {t('本机记忆：始终关闭', 'Local memory: always off')}
          </span>
        </div>

        <div className="sp-agent-pills" aria-label={t('检测到的远端智能体', 'Detected remote agents')}>
          {REMOTE_AGENTS.map(([id, label]) => {
            const entry = detected[id]
            const available = entry === true || entry?.installed === true
            return (
              <span
                key={id}
                className={'sp-agent-pill' + (available ? ' is-ready' : '')}
                data-remote-agent={id}
              >
                {label} {available ? '✓' : '○'}
              </span>
            )
          })}
        </div>

        {stopped && (
          <div className="sp-alert sp-host-issue" role="alert" data-qa="remote-stopped-banner">
            {remoteFailureReason(rawPhase, t)}
            {info?.message ? ` · ${info.message}` : ''}
          </div>
        )}

        {!stopped && showReconnectBanner && (
          <div className="sp-host-issue" role="status" data-qa="remote-reconnect-banner">
            {t(
              `网络波动，正在自动重连（第 ${info.attempt || 1} 次）`,
              `Network interrupted. Reconnecting (attempt ${info.attempt || 1})`,
            )}
            {retryCountdown > 0 ? ` · ${retryCountdown}s` : '…'}
          </div>
        )}

        {issue && (
          <div className="sp-alert sp-host-issue" role="alert">
            {issue}
          </div>
        )}

        <div className="sp-row sp-host-actions">
          <button
            type="button"
            className="j-btn primary"
            data-qa="host-test"
            disabled={busy || testing || rawPhase === 'connecting'}
            onClick={() => void testConnection()}
          >
            {testing
              ? t('正在测试…', 'Testing…')
              : phase === 'offline' || stopped
                ? t('重新连接', 'Reconnect')
                : t('测试连接', 'Test connection')}
          </button>
          <span className="grow" />
          <button
            type="button"
            className="j-btn"
            data-qa="host-edit"
            disabled={busy || testing}
            onClick={onEdit}
          >
            <Pencil size={13} />
            {t('编辑', 'Edit')}
          </button>
          <button
            type="button"
            className="j-btn danger"
            data-qa="host-remove"
            disabled={busy || testing}
            onClick={onRemove}
          >
            <Trash2 size={13} />
            {t('移除', 'Remove')}
          </button>
        </div>
      </div>

      {pendingFingerprint && (
        <Modal title={t('确认主机指纹？', 'Trust this SSH fingerprint?')} close={() => setPendingFingerprint('')}>
          <div className="sp-stack">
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
              {endpoint}
              {'\n'}
              {pendingFingerprint}
            </code>
            <div className="sp-row end">
              <button type="button" className="j-btn" disabled={testing} onClick={() => setPendingFingerprint('')}>
                {t('取消', 'Cancel')}
              </button>
              <button
                type="button"
                className="j-btn primary"
                data-qa="remote-confirm"
                disabled={testing}
                onClick={() => void testConnection(pendingFingerprint)}
              >
                {t('确认并连接', 'Trust and connect')}
              </button>
            </div>
          </div>
        </Modal>
      )}
    </>
  )
}

function Hosts({ update }: any) {
  const { t, boot } = useApp()
  const hosts = boot.settings.hosts || []
  const [draft, edit] = useState(newHost)
  const [active, choose] = useState<any>()
  const [editorOpen, setEditorOpen] = useState(false)
  const [deleted, undo] = useState<any>()
  const [busy, wait] = useState(false)
  const [choices, show] = useState<any[]>()
  const [message, issue] = useState('')
  const upload = useRef<HTMLInputElement>(null)
  const openEditor = (h = newHost(), editingKey?: any) => {
    issue('')
    edit({ ...newHost(), ...h, port: String(h.port ?? '') })
    choose(editingKey)
    setEditorOpen(true)
  }
  const closeEditor = () => {
    if (busy) return
    setEditorOpen(false)
    choose(undefined)
    edit(newHost())
    issue('')
  }
  const key = (h) =>
    JSON.stringify([
      h.host,
      h.user || '',
      Number(h.port) || null,
      h.cwd || '.',
      h.identityFile || '',
      h.proxyJump || '',
    ])
  const apply = async (next: any[]) => {
    if (busy) return false
    wait(true)
    try {
      return !!(await update({ hosts: next }))
    } finally {
      wait(false)
    }
  }
  const submit = async (e) => {
    e.preventDefault()
    const next: any = {
      ...draft,
      label: (draft.label || '').trim(),
      host: draft.host.trim(),
      user: draft.user.trim(),
      port: draft.port === '' ? null : Number(draft.port),
      proxyJump: (draft.proxyJump || '').trim(),
      identityFile: draft.identityFile.trim(),
    }
    if (!next.label) delete next.label
    if (!next.proxyJump) delete next.proxyJump
    if (hosts.some((h, i) => i !== active?.index && key(h) === key(next)))
      return issue(t('该服务器配置已保存。', 'This server is already saved.'))
    if (active && key(hosts[active.index] || {}) !== active.key)
      return issue(t('原配置已变化，请重新选择服务器。', 'This profile changed. Select it again.'))
    if (await apply(active ? hosts.map((h, i) => (i === active.index ? next : h)) : [...hosts, next])) {
      setEditorOpen(false)
      choose(undefined)
      edit(newHost())
      issue('')
    }
  }
  const parse = async (e) => {
    const file = e.target.files?.[0]
    e.target.value = ''
    if (!file) return
    issue('')
    if (file.size > 1024 * 1024 || !/(?:^config$|\.(?:conf|config|txt)$)/i.test(file.name)) {
      issue(
        t(
          '请选择 1 MB 以内的 config、.conf、.config 或 .txt 文件。',
          'Select config, .conf, .config or .txt up to 1 MB.',
        ),
      )
      return
    }
    wait(true)
    try {
      show(sshSuggestions(await file.text()))
    } catch {
      issue(t('无法读取所选配置。', 'Could not read this file.'))
    } finally {
      wait(false)
    }
  }
  const fields = {
    label: t('名称（可选）', 'Name (optional)'),
    host: t('主机名或 SSH 别名', 'Host or SSH alias'),
    user: t('用户名', 'User'),
    port: t('端口', 'Port'),
    cwd: t('远端目录', 'Remote folder'),
    proxyJump: t('跳板机 ProxyJump（可选）', 'ProxyJump (optional)'),
    identityFile: t('密钥文件（可选）', 'Identity (optional)'),
  }
  return (
    <div className="sp-stack sp-hosts">
      <div className="sp-row">
        <input type="file" ref={upload} hidden data-qa="ssh-import" onChange={parse} />
        <button className="j-btn" disabled={busy} onClick={() => upload.current?.click()}>
          <FileUp size={14} />
          {t('导入 SSH 配置', 'Import SSH config')}
        </button>
        <span className="grow" />
        <button className="j-btn primary" data-qa="add-host" disabled={busy} onClick={() => openEditor()}>
          <Plus size={14} />
          {t('添加远程服务器', 'Add remote server')}
        </button>
      </div>
      {choices && (
        <Modal title={t('选择 SSH 主机', 'Select an SSH host')} close={() => show(undefined)}>
          <div className="sp-stack" data-qa="ssh-hosts">
            <small>
              {choices.length
                ? t(
                    '仅填入主机、用户名和端口。请核对后再保存。不会读取密钥或连接服务器。',
                    'Only the host, user and port are copied. Review before saving. No key is read or connection made.',
                  )
                : t('未找到可用的具体主机。', 'No valid literal host entries found.')}
            </small>
            {choices.map(({ alias, ...h }) => (
              <button
                key={alias}
                className="j-option"
                onClick={() => {
                  show(undefined)
                  openEditor({ ...newHost(), ...h })
                }}
              >
                <b>{alias}</b>
                <small>{(h.user ? h.user + '@' : '') + h.host + (h.port ? ':' + h.port : '')}</small>
              </button>
            ))}
          </div>
        </Modal>
      )}
      {!hosts.length && (
        <div className="sp-card sp-hosts-empty">
          <Server size={24} />
          <b>{t('还未添加远程服务器', 'No remote servers')}</b>
          <small>
            {t(
              '导入 SSH 配置或点击上方「添加远程服务器」。连接不会传输本机登录凭据或记忆。',
              'Import an SSH config or click Add remote server. Local logins and memory stay on this PC.',
            )}
          </small>
        </div>
      )}
      {hosts.map((a, i) => (
        <RemoteServerCard
          key={(a.id || key(a)) + i}
          host={a}
          busy={busy}
          onEdit={() => openEditor(a, { key: key(a), index: i })}
          onRemove={async () => {
            await call('agents.remoteForget', { host: a, confirmed: true }).catch(() => {})
            if (await apply(hosts.filter((_, j) => i !== j))) undo({ index: i, host: a })
          }}
        />
      ))}
      {deleted && (
        <div className="sp-row sp-card" role="status">
          <small className="grow">
            {t(
              '已移除本机配置，远端运行中的进程可能仍在继续。',
              'Server removed. Remote processes may still be running.',
            )}
          </small>
          <button
            className="j-btn"
            disabled={busy}
            onClick={async () => {
              if (hosts.some((h) => key(h) === key(deleted.host))) return undo(undefined)
              const next = [...hosts]
              next.splice(deleted.index, 0, deleted.host)
              if (await apply(next)) undo(undefined)
            }}
          >
            {t('撤销', 'Undo')}
          </button>
        </div>
      )}
      {editorOpen && (
        <Modal
          title={active ? t('编辑远程服务器', 'Edit remote server') : t('添加远程服务器', 'Add remote server')}
          close={closeEditor}
          symbol={<Server />}
        >
          <form className="j-form sp-stack" data-qa="host-editor-form" onSubmit={submit}>
            {Object.entries(fields).map(([k, label]) => (
              <label key={k}>
                {label}
                <input
                  data-initial-focus={k === 'host' ? '' : undefined}
                  name={k}
                  value={draft[k]}
                  required={k === 'host'}
                  disabled={busy}
                  pattern={k === 'port' ? '[0-9]{1,5}' : undefined}
                  placeholder={
                    k === 'port' || k === 'user'
                      ? t('使用 SSH 默认值', 'SSH default')
                      : k === 'host'
                        ? 'server.example.com'
                        : k === 'label'
                          ? t('例如：GPU 服务器', 'e.g. GPU Server')
                          : k === 'proxyJump'
                            ? 'bastion@jump.example.com'
                            : k === 'identityFile'
                              ? t('本机绝对路径', 'Absolute path')
                              : undefined
                  }
                  onChange={(e) => {
                    edit({ ...draft, [k]: e.target.value })
                    issue('')
                  }}
                />
              </label>
            ))}
            {message && (
              <div className="sp-alert" role="alert">
                {message}
              </div>
            )}
            <small>
              {t(
                '先用 Windows OpenSSH 验证主机指纹。远程主机无法读取本机记忆。',
                'Verify the host fingerprint with Windows OpenSSH first. Remote hosts cannot access local memory.',
              )}
            </small>
            <div className="sp-row end">
              <button disabled={busy} type="button" className="j-btn" onClick={closeEditor}>
                {t('取消', 'Cancel')}
              </button>
              <button disabled={busy} type="submit" className="j-btn primary">
                {active ? t('保存', 'Save') : t('添加服务器', 'Add server')}
              </button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  )
}

function Agents({ update }: any) {
  const { boot, t } = useApp()
  const { value: info, pending, read } = useSnapshot('agents.status')
  const [opened, load] = useState<string[]>([])
  return (
    <div className="sp-stack">
      <div className="sp-card sp-stack">
        <div className="sp-row">
          <Logo name="codex" size={18} />
          <b className="grow">Dreaming</b>Codex
        </div>
        <div className="sp-row sp-rule">
          <label htmlFor="sp-default" className="grow">
            {t('默认客户端', 'Default client')}
          </label>
          <select
            id="sp-default"
            value={boot.settings.agent}
            onChange={(e) => update({ agent: e.target.value })}
          >
            {Object.keys(labels)
              .filter((k) => k !== 'orca')
              .map((k) => (
                <option key={k} value={k}>
                  {labels[k]}
                </option>
              ))}
          </select>
          <button
            className="ic"
            disabled={pending}
            aria-label={t('刷新客户端', 'Refresh clients')}
            onClick={read}
          >
            <RefreshCw />
          </button>
        </div>
        <small>
          {t(
            '默认客户端用于新会话。已有会话保留原客户端。可沿用本机登录配置，或单独指定程序和 API。密钥由 Windows 保护。',
            'The default applies to new chats. Existing chats keep their client. Use local client settings or set an executable and API. Windows protects saved keys.',
          )}
        </small>
      </div>
      {pending && !info && <p role="status">{t('正在检查客户端…', 'Checking clients…')}</p>}
      {!pending && !info?.length && (
        <div role="alert">{t('未能读取客户端，请刷新重试。', 'Clients unavailable. Refresh to retry.')}</div>
      )}
      {info?.map((a) => (
        <details
          className="agent-config"
          key={a.agent}
          onToggle={(e) => {
            if (e.currentTarget.open) load((list) => (list.includes(a.agent) ? list : [...list, a.agent]))
          }}
        >
          <summary>
            <Logo name={a.agent} />
            <b className="grow">{labels[a.agent]}</b>
            <small>
              {a.simulated
                ? t('模拟', 'Simulated')
                : a.installed
                  ? t('已检测', 'Detected')
                  : t('未找到', 'Unavailable')}
              {a.protocol ? ' · ' + a.protocol : ''}
            </small>
            <ChevronRight size={14} />
          </summary>
          {opened.includes(a.agent) && <ClientConfig agent={a.agent} refresh={read} />}
        </details>
      ))}
    </div>
  )
}

function Version() {
  const { boot, t } = useApp()
  const { value: v, pending, read } = useSnapshot('about', (result) => result.versions)
  return (
    <>
      <Logo size={65} />
      <h2>Jarvis · Windows</h2>
      <div className="sp-version">
        {boot.version}
        {boot.build ? ' · ' + boot.build : ''}
      </div>
      <div className="sp-card sp-facts">
        <div>
          {t('本机', 'Computer')}
          <p>{boot.host}</p>
        </div>
        {v && (
          <>
            <div>
              {t('系统版本', 'OS version')}
              <small>{v.os}</small>
            </div>
            <div>
              Electron <small>{v.electron}</small>
            </div>
          </>
        )}
        {v === null && (
          <button className="j-btn" disabled={pending} onClick={read}>
            <RefreshCw size={14} />
            {t('重新读取系统版本', 'Retry system information')}
          </button>
        )}
      </div>
      <div className="sp-card">
        <div className="sp-row">
          <CircleArrowDown size={17} />
          <b>{t('软件更新', 'Software Update')}</b>
        </div>
        <p>
          {t(
            '此版本使用手动更新。请从原发布渠道获取可信的 Windows 安装包，待任务结束后从系统托盘退出 Jarvis，再运行新版。',
            'This build uses manual updates. Get a trusted Windows package from your release channel. Wait for tasks to finish and quit Jarvis from the system tray before starting the new version.',
          )}
        </p>
      </div>
      <button className="j-btn" onClick={() => run('showData')}>
        <Folder size={14} />
        {t('本机数据文件夹', 'Local data folder')}
      </button>
    </>
  )
}

export const SETTINGS_TABS = ['general', 'voice', 'hosts', 'phone', 'about'] as const

export default function Preferences({ initial, close }: any) {
  const { t, boot } = useApp()
  const tabs = [
    ['general', Settings, t('通用', 'General')],
    ['voice', AudioLines, t('语音', 'Voice')],
    ['hosts', Server, t('远程服务器', 'Remote servers')],
    ['phone', Smartphone, t('手机端', 'Phone')],
    ['about', CircleArrowDown, t('软件更新', 'Software update')],
  ] as const
  const [tab, select] = useState(tabs.some(([k]) => k === initial) ? initial : 'general')
  const [agentsSheet, setAgentsSheet] = useState(initial === 'agents')
  useEffect(() => {
    if (tabs.some(([k]) => k === initial)) select(initial)
    setAgentsSheet(initial === 'agents')
  }, [initial])
  const [, Icon, title] = tabs.find(([k]) => k === tab)!
  const update = (patch) => run('preferences', patch)
  return (
    <>
      <Modal title={t('设置', 'Settings')} close={close} wide doneLabel={t('完成', 'Done')} symbol={<Icon />}>
        <div className="j-settings sp" data-selected={tab}>
          <aside aria-label={t('设置页面', 'Settings page')}>
            {tabs.map(([k, , label]) => (
              <button
                key={k}
                aria-current={tab === k ? 'page' : undefined}
                data-settings={k}
                className={'j-nav ' + (tab === k ? 'active' : '')}
                onClick={() => select(k)}
              >
                {label}
              </button>
            ))}
          </aside>
          <div key={tab} className="j-config">
            <h2 className="desk-sr">{title}</h2>
            {tab === 'general' && (
              <General
                select={select}
                update={update}
                close={close}
                openAgents={() => setAgentsSheet(true)}
              />
            )}
            {tab === 'hosts' && <Hosts update={update} />}
            {tab === 'about' && <Version />}
            {tab === 'voice' && (
              <React.Suspense
                fallback={<p role="status">{t('正在读取语音设置…', 'Loading voice settings…')}</p>}
              >
                <VoicePreferences lang={boot.settings.lang} sandbox={boot.sandbox} />
              </React.Suspense>
            )}
            {tab === 'phone' &&
              (Phone ? (
                <React.Suspense fallback={<p role="status">{t('正在读取设备…', 'Loading devices…')}</p>}>
                  <Phone lang={boot.settings.lang} />
                </React.Suspense>
              ) : (
                <p role="alert">
                  {t('此版本未安装手机端组件。', 'The phone component is unavailable in this build.')}
                </p>
              ))}
          </div>
        </div>
      </Modal>
      {agentsSheet && (
        <Modal
          title={t('智能体接入', 'Agent setup')}
          close={() => setAgentsSheet(false)}
          wide
          doneLabel={t('完成', 'Done')}
          symbol={<User />}
        >
          <Agents update={update} />
        </Modal>
      )}
    </>
  )
}
