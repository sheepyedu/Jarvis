import React from 'react'
import {useClientIcon} from './Shared'
import { ExternalLink, FolderSearch, Copy, Mail, Monitor, Database } from 'lucide-react'
import { call, toast, icon } from './api'

type Pair = [string, string]
const guidance: Record<string, Pair[]> = {
  codex: [
    [
      '先在 Windows 的 Codex 或 Codex CLI 中完成一次对话。选择用户目录下的 .codex，或自定义 CODEX_HOME。',
      'Start a conversation in Codex or Codex CLI. Select .codex in your user folder or your custom CODEX_HOME.',
    ],
    [
      '目录内通常有 sessions、archived_sessions 或 thread_history*.sqlite。无需选择认证文件。',
      'Look for sessions, archived_sessions or thread_history*.sqlite. No authentication file is needed.',
    ],
  ],
  'codex-remote': [
    [
      '在 Windows 设置的可选功能中安装 OpenSSH 客户端。先在终端连接目标主机，核对指纹，确保 SSH 可免交互登录。',
      'Install OpenSSH Client under Windows optional features. Connect from Terminal, verify the host key and set up noninteractive SSH access.',
    ],
    [
      '服务器需要 Python 3。选择远端账户的配置根目录，如 /home/guest/.codex。不会下载附件正文。',
      'The server needs Python 3. Choose the remote profile root, such as /home/guest/.codex. Attachments remain on the server.',
    ],
  ],
  claude: [
    [
      '在 Claude Code 打开项目并完成一次对话，然后选择 .claude 下的 projects 文件夹。',
      'Open a project and send a message in Claude Code, then choose the projects folder under .claude.',
    ],
  ],
  dsh: [
    [
      '打开一次 DeepSeek Harness，选择 .dsh 下的 sessions 目录。支持 JSONL 和 Zstandard 压缩的 v4 会话。',
      'Run DeepSeek Harness, then select sessions under .dsh. Both JSONL and Zstandard-compressed v4 sessions are supported.',
    ],
  ],
  antigravity: [
    [
      '选择 .gemini 下 antigravity 或 antigravity-cli 目录中的 conversation_summaries.db。',
      'Choose conversation_summaries.db inside .gemini/antigravity or .gemini/antigravity-cli.',
    ],
  ],
  orca: [
    [
      '选择 Orca 的 agent-session-domain.db。找不到文件时，请确认当前 Windows 账号已在 Orca 中保存过会话。',
      'Select agent-session-domain.db. If it is absent, check that Orca saved a conversation under this Windows account.',
    ],
  ],
  browser: [
    [
      '点击「查找配置」，只检查本机浏览器档案位置。确认要同步的用户配置后再连接。',
      'Select Find profiles to locate local browser profiles. Review the chosen profile before connecting.',
    ],
    [
      '如文件被占用，请关闭对应浏览器再试。输入域名可同时排除该站和它的子域名。',
      'Close the browser if its database is locked. Domain exclusions also apply to subdomains.',
    ],
  ],
  calendar: [
    [
      '在日历应用中导出 iCalendar（.ics），选择导出文件。要同步在线 Google 日历，请使用 Google Workspace。',
      'Export an iCalendar (.ics) file and select it here. For live Google Calendar access, choose Google Workspace.',
    ],
  ],
  usage: [
    [
      '选择前台应用后点击连接。切换应用或每满一分钟记录一次区间。停止使用时关闭「用于 Jarvis」。',
      'Choose Foreground app, then connect. Intervals are saved on app changes or every minute. Turn off Use in Jarvis to stop.',
    ],
  ],
  messages: [
    [
      '在设备或备份软件中导出明文 CSV、JSON 或 JSONL。每条记录应有 timestamp、chat、text 和可选的 direction（sent、received）。',
      'Export plaintext CSV, JSON or JSONL from your device. Include timestamp, chat, text and optionally direction (sent or received).',
    ],
  ],
  whatsapp: [
    [
      '在手机打开聊天详情，选择「导出聊天记录」，不附带媒体。将解压得到的 .txt 复制到 Windows。',
      'Open chat details on your phone and export without media. Extract the archive, then copy the .txt file to Windows.',
    ],
    [
      '日期为 31/12 时选 DMY，12/31 时选 MDY。本人名称需与导出文件中的拼写一致。',
      'Choose DMY for 31/12 or MDY for 12/31. Match your display name exactly to identify sent messages.',
    ],
  ],
  x: [
    [
      '在 X 的「你的账户」申请数据存档。下载后直接选择官方 ZIP，再勾选需要导入的活动。',
      'Request an archive under Your account in X. Select the downloaded ZIP and choose activity types to import.',
    ],
    [
      '每次更新需下载新的归档。点赞和书签缺少原始时间时使用归档文件时间。',
      'Choose a fresh export for later updates. Likes and bookmarks without timestamps use the archive’s file time.',
    ],
  ],
  'just-press-record': [
    [
      '在手机打开 Just Press Record，将录音存入 iCloud Drive。使用 iCloud for Windows 下载文件，或手动复制到本机。',
      'Save recordings to iCloud Drive in Just Press Record. Download them through iCloud for Windows, or copy the files manually.',
    ],
    [
      '在资源管理器中确认文件可离线播放。只读逐字稿时选 TXT、VTT 或 SRT，无需授权音频转写。',
      'Confirm playback works offline. Choose TXT, VTT or SRT for existing transcripts without audio permission.',
    ],
  ],
  zoom: [
    [
      '用本机文件时选择 Zoom 录制文件夹。在线同步时，请在 Zoom 应用市场创建用户 OAuth 应用并登记上面的回调地址。',
      'Select your Zoom recordings folder, or create a user OAuth app in Zoom Marketplace with the callback above.',
    ],
    [
      '日程需要 meeting:read:list_meetings 和 user:read:user。仅在需要时启用聊天只读范围。',
      'Meetings need meeting:read:list_meetings and user:read:user. Enable chat read permissions only if needed.',
    ],
  ],
  'tencent-meeting': [
    [
      '导出参会列表为 XLSX，保留姓名、入会时间和离会时间。填写本人在报表中的名称。',
      'Export the attendance list to XLSX with name, join time and leave time. Enter your exact name from the report.',
    ],
  ],
  github: [
    [
      '使用 GitHub CLI 时，请先安装 gh 并在终端运行 gh auth login。也可为指定仓库生成最小只读权限的令牌。',
      'Install GitHub CLI and run gh auth login in Terminal, or create a read-only token limited to the required repositories.',
    ],
    [
      '点击「读取范围」，选择仓库。使用 * 会包含此后新增的可见仓库。',
      'Load choices and select repositories. Entering * also includes repositories that become visible later.',
    ],
  ],
  notion: [
    [
      '创建内部连接，保留读取内容权限。在 Notion 的页面菜单中打开「连接」，添加该连接。',
      'Create an internal integration with read access. Open Connections in the Notion page menu and add your integration.',
    ],
    [
      '粘贴该连接的密钥。同一工作区中可通过页面菜单增减范围，随后点击「立即更新」。',
      'Paste its secret. Adjust shared pages in the same workspace through the page menu, then choose Sync now.',
    ],
  ],
  gmail: [
    [
      'OAuth 接入时启用 Gmail API，配置应用受众。如处于测试阶段，请将自己的账号列为测试用户。',
      'For OAuth, enable Gmail API and set the audience. Add your account as a test user if required.',
    ],
    [
      '创建桌面应用 OAuth 客户端，下载并选择 JSON。使用 IMAP 时请填写 Google 应用专用密码。',
      'Create a Desktop OAuth client and select the downloaded JSON. For IMAP, use a Google app password.',
    ],
  ],
  imap: [
    [
      '从邮箱服务商获取 IMAP 主机、TLS 端口和应用专用密码。默认只读 INBOX。',
      'Get the IMAP hostname, TLS port and app password from your email provider. INBOX is read-only by default.',
    ],
  ],
  eml: [
    [
      '在邮件客户端将邮件另存为 .eml。选择单个文件，或选择只存放这些邮件的目录。',
      'Save messages as .eml in your mail client. Select one file or a dedicated folder.',
    ],
  ],
  feishu: [
    [
      '在飞书开放平台的「安全设置」登记回调地址，并开通会话、消息、用户资料的只读权限和 offline_access。',
      'Register the callback in Feishu Security Settings. Enable read scopes for chats, messages and user profiles plus offline_access.',
    ],
    [
      '填写应用 ID 和密钥后点击「读取范围」。按提示授权，勾选会话后连接。用户令牌模式需手动更新过期令牌。',
      'Enter the App ID and secret, load choices, sign in and select chats. In user token mode, replace expired tokens manually.',
    ],
  ],
  wecom: [
    [
      '在已获企业授权的 Windows 账号下安装企业微信官方 CLI。先在终端运行 wecom-cli auth show，确认登录状态。',
      'Install the official WeCom CLI for your authorized Windows account. Check the login in Terminal with wecom-cli auth show.',
    ],
    [
      '只选择实际需要的内容。机器人会话仅同步会话信息，不同步聊天正文。',
      'Choose only the data you need. Bot sessions include metadata only.',
    ],
  ],
  'apple-notes': [
    [
      '在原设备导出 Markdown、HTML 或 TXT 文件并复制到独立目录，或选择已在 Windows 下载的同步目录。',
      'Export notes to Markdown, HTML or TXT. Copy them to a dedicated folder or select a downloaded sync folder on Windows.',
    ],
  ],
  'apple-reminders': [
    [
      '从原设备导出包含 VTODO 的 iCalendar 文件，更新后用同名文件替换。',
      'Export an iCalendar file containing VTODO records. Replace it at the same path when updated.',
    ],
  ],
  'apple-weather': [
    [
      '填写城市名。天气结果来自 Open-Meteo，请核对地点以免选中同名城市。',
      'Enter a city. Verify the selected location in the Open-Meteo results, especially for cities with identical names.',
    ],
  ],
  'google-workspace': [
    [
      '选择 Drive、日历或 Gmail。在 Google Cloud 启用相应 API，并下载桌面应用凭据 JSON。',
      'Choose Drive, Calendar or Gmail. Enable the corresponding API in Google Cloud and download the Desktop client JSON.',
    ],
  ],
  'ms-teams': [
    [
      '在 Microsoft Entra 登记桌面应用和本机重定向地址，申请必要的 Graph 只读权限。粘贴聊天 ID 或频道链接。',
      'Register a desktop app with a loopback redirect in Microsoft Entra. Request the relevant Graph read permissions. Paste a chat ID or channel link.',
    ],
  ],
  linear: [
    [
      '在 Linear 账号设置中申请只读 API 密钥。同步范围以该密钥可访问的团队为准。',
      'Create a read-only API key in your Linear account settings. Its team permissions determine the sync scope.',
    ],
  ],
  slack: [
    [
      '为 Slack 应用授予对应的频道历史只读权限。复制频道 ID 或 /archives/ 链接，确保该应用能访问此频道。',
      'Grant your app history access for the selected channel. Enter a channel ID or /archives/ link and check that the app can access it.',
    ],
  ],
  'wechat-export': [
    [
      '选择已经导出的明文文件。JSON 或 CSV 中需有时间、会话和正文；也可直接选择 ChatLab JSON。',
      'Choose an existing plaintext export. JSON or CSV needs time, conversation and message text. ChatLab JSON is also supported.',
    ],
    [
      '更新时将新导出覆盖至同一路径。只有被选择的文件会被重新读取。',
      'For updates, replace the export at the same path. Only the selected file is read again.',
    ],
  ],
}
const links: Record<string, [string, string, string][]> = {
  gmail: [
    ['应用专用密码', 'App passwords', 'https://myaccount.google.com/apppasswords'],
    ['启用 Gmail API', 'Gmail API', 'https://console.cloud.google.com/apis/library/gmail.googleapis.com'],
    ['设置受众', 'Audience', 'https://console.cloud.google.com/auth/audience'],
    ['创建客户端', 'Clients', 'https://console.cloud.google.com/auth/clients'],
  ],
  github: [
    ['安装 GitHub CLI', 'GitHub CLI', 'https://cli.github.com/'],
    ['GitHub 令牌', 'GitHub tokens', 'https://github.com/settings/personal-access-tokens'],
  ],
  notion: [['管理 Notion 连接', 'Notion connections', 'https://app.notion.com/developers/connections']],
  feishu: [
    ['飞书开放平台', 'Feishu apps', 'https://open.feishu.cn/app'],
    ['API 调试台', 'API explorer', 'https://open.feishu.cn/api-explorer'],
  ],
  zoom: [['Zoom 应用市场', 'Zoom Marketplace', 'https://marketplace.zoom.us/']],
  'tencent-meeting': [
    ['腾讯会议帮助', 'Tencent Meeting help', 'https://meeting.tencent.com/support/topic/1548/'],
  ],
  x: [['申请数据存档', 'Request archive', 'https://x.com/settings/download_your_data']],
  'google-workspace': [
    ['Google 客户端管理', 'Google clients', 'https://console.cloud.google.com/auth/clients'],
  ],
  imap: [['Apple 专用密码', 'Apple app passwords', 'https://support.apple.com/102654']],
}
export function setupSteps(d, t) {
  if (d.transfer)
    return [
      t(
        '选择另一台电脑由 Jarvis 导出的 JSONL 文件。只在核对来源后同步。',
        'Select a Jarvis JSONL export from another computer. Verify its source before syncing.',
      ),
    ]
  if (d.custom)
    return [
      t(
        '使用相同定义或仅含 records 数组的 JSON 快照。',
        'Choose a matching definition or a JSON snapshot containing only records.',
      ),
    ]
  return (guidance[d.id] || []).map(([zh, en]) => t(zh, en))
}
export function GuideLinks({ source, t }) {
  const examples: any = {
    messages: '{"timestamp":"2026-01-01T12:00:00Z","chat":"Example","text":"Hello","direction":"sent"}',
    'wechat-export':
      '{"timestamp":"2026-01-01T12:00:00Z","chat":"Example","text":"Hello","direction":"received"}',
    usage: '{"timestamp":"2026-01-01T12:00:00Z","app":"Editor"}',
    feishu:
      'im:chat:read\nim:message:readonly\nim:message.group_msg:get_as_user\nim:message.p2p_msg:get_as_user\ncontact:user.base:readonly\nim:chat.members:read\noffline_access',
    'codex-remote': '~/.codex/sessions/2026/12/26/rollout-*.jsonl',
  }
  const sample = examples[source]
  return (
    <>
      {(links[source] || []).length > 0 && (
        <div className="cw-row cw-wrap cw-links">
          {links[source].map(([zh, en, url]) => (
            <button key={url} title={url} onClick={() => call('open', { url }).catch(toast)}>
              <ExternalLink size={13} />
              {t(zh, en)}
            </button>
          ))}
        </div>
      )}
      {sample && (
        <div className="cw-ex">
          <code>{sample}</code>
          <button
            title={t('复制示例', 'Copy example')}
            onClick={() =>
              navigator.clipboard
                .writeText(sample)
                .then(() => toast(t('已复制', 'Copied')))
                .catch(toast)
            }
          >
            <Copy size={14} />
          </button>
        </div>
      )}
    </>
  )
}

export function ScopeList({ source, value, change, t, list }: any) {
  const [term, query] = React.useState('')
  const [count, more] = React.useState(60)
  const labels: any = {
    post: t('帖子', 'Posts'),
    reply: t('回复', 'Replies'),
    like: t('点赞', 'Likes'),
    bookmark: t('书签', 'Bookmarks'),
    todo: t('待办', 'Tasks'),
    calendar: t('日程', 'Calendar'),
    meeting: t('会议', 'Meetings'),
    sessions: t('机器人会话', 'Bot sessions'),
    docs: t('文档索引', 'Document index'),
  }
  const choices =
    list?.choices ||
    (source === 'x'
      ? ['post', 'reply', 'like', 'bookmark']
      : ['calendar', 'todo', 'meeting', 'sessions', 'docs']
    ).map((id) => ({ id, title: labels[id] }))
  const selected = new Set(
    (value || '')
      .split(',')
      .map((v) => v.trim())
      .filter(Boolean),
  )
  const found = choices.filter((v) =>
    (v.id + ' ' + v.title).toLowerCase().includes(term.trim().toLowerCase()),
  )
  const all = selected.has('*')
  return (
    <div className="cw-choice">
      {list && (
        <div className="cw-row cw-wrap">
          <input
            className="cw-grow"
            type="search"
            value={term}
            onChange={(e) => {
              query(e.target.value)
              more(60)
            }}
            placeholder={t('搜索名称或 ID', 'Search name or ID')}
          />
          <button
            type="button"
            disabled={!found.length}
            onClick={() =>
              change(
                [
                  ...new Set([...(all ? choices.map((x) => x.id) : selected), ...found.map((x) => x.id)]),
                ].join(','),
              )
            }
          >
            {t('全选当前范围', 'Select listed')}
          </button>
          <button type="button" onClick={() => change('')}>
            {t('清空', 'Clear')}
          </button>
        </div>
      )}
      <div className="cw-grid">
        {found.slice(0, count).map((x) => (
          <label key={x.id} title={x.id}>
            <input
              type="checkbox"
              checked={all || selected.has(x.id)}
              onChange={(e) => {
                const next = new Set(all ? choices.map((v) => v.id) : selected)
                if (e.target.checked) next.add(x.id)
                else next.delete(x.id)
                change([...next].join(','))
              }}
            />
            <span>
              {x.title}
              {x.private ? ' · ' + t('私有', 'Private') : ''}
            </span>
          </label>
        ))}
      </div>
      {!found.length && <small>{t('没有匹配项', 'No matches')}</small>}
      {found.length > count && (
        <button type="button" onClick={() => more((n) => n + 60)}>
          {t('显示更多', 'Show more')}
        </button>
      )}
    </div>
  )
}

export function ProfileChooser({ source, t, choose }: any) {
  const [items, set] = React.useState<any[] | undefined>()
  const [busy, wait] = React.useState(false)
  async function load() {
    wait(true)
    try {
      if (source === 'codex-remote') {
        const { settings } = await call('bootstrap')
        set(
          (settings.hosts || []).map((h: any) => {
            const endpoint =
              (h.user ? h.user + '@' : '') +
              h.host +
              (h.port && Number(h.port) !== 22 ? ':' + h.port : '')
            return {
              title: h.label ? `${h.label} (${endpoint})` : endpoint,
              detail: [
                endpoint,
                h.identityFile ? `key: ${h.identityFile}` : '',
                h.proxyJump ? `jump: ${h.proxyJump}` : '',
              ]
                .filter(Boolean)
                .join(' · '),
              config: {
                host: h.host,
                user: h.user || '',
                port: h.port || 22,
                identityFile: h.identityFile || '',
                proxyJump: h.proxyJump || '',
                serverId: h.id || '',
              },
            }
          }),
        )
      } else set(await call('connectors.locations', { source }))
    } catch (e) {
      toast(e)
    } finally {
      wait(false)
    }
  }
  return (
    <div className="cw-profiles">
      <button type="button" disabled={busy} onClick={load}>
        <FolderSearch size={15} />
        {source === 'codex-remote'
          ? t('从远程服务器列表选择', 'Choose saved host')
          : t('查找配置', 'Find profiles')}
      </button>
      {items &&
        (!items.length ? (
          <small>{t('未找到匹配项，可手动填写。', 'No matches. Enter the location manually.')}</small>
        ) : (
          items.map((r, i) => (
            <button
              type="button"
              className="cw-profile"
              key={i}
              onClick={() => {
                choose(r.config)
                set(undefined)
              }}
            >
              <span>{r.title}</span>
              <small>
                {r.config.path ||
                  r.detail ||
                  t('主机与端口，使用 OpenSSH 默认身份', 'Host and port, using default OpenSSH identity')}
              </small>
            </button>
          ))
        ))}
    </div>
  )
}

const markStyle: React.CSSProperties = {
  flex: 'none',
  verticalAlign: 'middle',
  borderRadius: '25%',
  overflow: 'hidden',
  display: 'inline-grid',
  placeItems: 'center',
  color: 'white',
}
export function ConnectorMark({ id, size = 36 }: { id: string; size?: number }) {
  const local=useClientIcon(id)
  id = String(id || 'jarvis')
  const style = { ...markStyle, width: size, height: size }
  const alt =
    id === 'usage'
      ? Monitor
      : id === 'imap' || id === 'eml'
        ? Mail
        : id.startsWith('local-')
          ? Database
          : null
  if (alt) {
    const Glyph = alt
    return (
      <span
        aria-hidden="true"
        className="cw-symbol"
        style={{ ...style, background: id === 'usage' ? '#6368ca' : id === 'imap' ? '#267ade' : '#616bc9' }}
      >
        <Glyph size={size * 0.62} />
      </span>
    )
  }

  const bg: any = {
    'just-press-record': 'linear-gradient(145deg,#ff5971,#ef314a)',
    'apple-reminders': '#fff',
    'apple-weather': 'linear-gradient(#237cff,#64d5ff)',
    'apple-notes': '#fff',
    wecom: 'linear-gradient(160deg,#28a9ff,#1160e4)',
    'tencent-meeting': '#f4f7ff',
    'ms-teams': 'linear-gradient(160deg,#7775e5,#4443bf)',
    slack: '#fff',
    feishu: '#fff',
    orca: 'linear-gradient(140deg,#192037,#121929)',
    'google-workspace': 'linear-gradient(160deg,#18bbff,#0078f7)',
    messages: 'linear-gradient(#65e957,#16bf41)',
  }
  if (!Object.hasOwn(bg, id))
    return <img draggable={false} alt="" className="cw-mark" style={style} src={local||icon(id)} data-origin={local?'installed':'bundle'} data-client-icon={id} />
  return (
    <span className="cw-symbol" style={{ ...style, background: bg[id] }} aria-hidden="true">
      <svg width={size} height={size} viewBox="0 0 48 48" fill="none" style={{ width: size, height: size }}>
        {id === 'just-press-record' ? (
          <>
            <circle cx="24" cy="24" r="14" stroke="#fff" strokeWidth="5.6" />
            <circle cx="24" cy="24" r="10.6" stroke="#b00e2a" strokeWidth="1.4" />
          </>
        ) : id === 'apple-reminders' ? (
          <>
            {['#2690fc', '#fa5c35', '#f9b522'].map((color, i) => (
              <g key={color} transform={'translate(0,' + i * 11 + ')'}>
                <circle cx="12" cy="13" r="4" stroke={color} strokeWidth="1" />
                <circle cx="12" cy="13" r="2.75" fill={color} />
                <path d="M22 13H39" stroke="#87878b" strokeWidth="2" strokeLinecap="round" />
              </g>
            ))}
          </>
        ) : id === 'apple-weather' ? (
          <>
            <circle cx="17" cy="18" r="9" fill="#ffe248" />
            <path d="M14 36a7 7 0 1 1 2-14 10 10 0 0 1 19 1 6.5 6.5 0 0 1-1 13Z" fill="#fff" opacity=".96" />
          </>
        ) : id === 'apple-notes' ? (
          <>
            <path fill="#ffc20b" d="M0 0h48v13H0z" />
            <path stroke="#aaaeb4" strokeWidth="1" d="M0 22H48M0 31H48M0 40H48" />
            <path stroke="#c7c7c7" strokeDasharray="1 2" d="M0 16H48" />
          </>
        ) : id === 'messages' ? (
          <path
            d="M24 9c10 0 18 6 18 14s-8 14-18 14a26 26 0 0 1-7-1l-9 4 3-8a12 12 0 0 1-5-9C6 15 14 9 24 9Z"
            fill="#fff"
          />
        ) : id === 'slack' ? (
          <>
            {['#34bbec', '#2eb67d', '#ecb22e', '#e01e5a'].map((color, i) => (
              <g key={color} transform={'rotate(' + i * 90 + ' 24 24)'} fill={color}>
                <rect x="6" y="15" width="17" height="7.5" rx="3.75" />
                <path d="M23 13h-3.75A3.75 3.75 0 1 1 23 9.25Z" />
              </g>
            ))}
          </>
        ) : id === 'ms-teams' ? (
          <>
            <circle cx="26" cy="14" r="6" fill="#fff" />
            <circle cx="37" cy="16" r="4" fill="#b9baf8" />
            <path fill="#b9baf8" d="M31 22H42V30a6 6 0 0 1-11 0Z" />
            <path d="M15 22h20v9a10 10 0 1 1-20 0Z" fill="#fff" />
            <rect x="5" y="15" width="20" height="21" rx="3" fill="#3e3bba" />
            <path d="M9 20h12M15 20v12" stroke="white" strokeWidth="3" />
          </>
        ) : id === 'feishu' ? (
          <>
            <path d="M9 9h15q9 0 11 11l-8 9Z" fill="#00c8b1" />
            <path d="M5 16q21 19 35 4Q31 47 5 36Z" fill="#3577ff" />
            <path d="M14 33q10-2 17-14l13-2Q31 40 14 33Z" fill="#1648b7" />
          </>
        ) : id === 'wecom' ? (
          <>
            <path d="M29 35a16 14 0 1 0-11 0l-7 5 2-9" fill="#fff" />
            <path d="M10 26 20 31 39 14 21 24Z" fill="#39b2fd" />
            <circle cx="35" cy="29" r="7" fill="#97e849" />
          </>
        ) : id === 'tencent-meeting' ? (
          <>
            <rect x="7" y="12" width="26" height="24" rx="5" fill="#287df1" />
            <path d="M34 20l8-5v18l-8-5Z" fill="#1ebcf8" />
            <path d="M12 29 20 18 28 29" stroke="white" strokeWidth="3" />
          </>
        ) : id === 'google-workspace' ? (
          <g fill="#fff">
            {[12, 25].map((x) =>
              [12, 25].map((y) => <rect key={x + '-' + y} x={x} y={y} width="11" height="11" rx="2" />),
            )}
          </g>
        ) : (
          <>
            <path d="M4 30 13 17 35 7l9 10-9 17-20 7Z" fill="#445eea" />
            <path d="m10 28 11-11 17-2-7 6-10 2-4 8Z" fill="#fff" />
            <path d="M17 31 30 24 35 32 22 35Z" fill="#93b7ff" />
          </>
        )}
      </svg>
    </span>
  )
}
