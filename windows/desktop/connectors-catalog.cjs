'use strict'
const path = require('node:path')
const os = require('node:os')

const observations = {
  'model.input': ['模型输入', 'Model input'],
  'chat.started': ['首页对话开始', 'Home chat started'],
  'chat.before_send': ['首页发送前', 'Before sending'],
  'chat.finished': ['首页对话结束', 'Home chat finished'],
  'home.tool.started': ['首页工具开始', 'Home tool started'],
  'home.tool.finished': ['首页工具完成', 'Home tool finished'],
  'memory.changed': ['记忆变化', 'Memory changed'],
  'dream.before_pass': ['整理开始', 'Before Dreaming'],
  'dream.after_commit': ['整理提交', 'After Dreaming'],
  'work.before_dispatch': ['Work 派发', 'Work dispatch'],
  'work.after_result': ['Work 返回', 'Work result'],
  'connector.before_store': ['连接器入库前', 'Before storage'],
  'connector.after_sync': ['连接器同步后', 'After sync'],
}
function catalog(base) {
  const home = base || os.homedir()
  const local = (!base && process.env.LOCALAPPDATA) || path.join(home, 'AppData', 'Local')
  const roaming = (!base && process.env.APPDATA) || path.join(home, 'AppData', 'Roaming')
  const f = (key, zh, en, type = 'text', options = {}) => ({ key, zh, en, type, ...options })
  const file = (example = '', type = 'file', options = {}) =>
    f(
      'path',
      type === 'directory' ? '文件夹' : '本地路径',
      type === 'directory' ? 'Folder' : 'Local path',
      type,
      {
        example,
        ...options,
      },
    )
  const folder = (part) => file(path.join(home, part), 'directory')
  const user = f('user', '账户', 'Account')
  const pass = f('password', '应用专用密码', 'App password', 'secret')
  const token = f('token', '只读访问令牌', 'Read-only access token', 'secret')
  const google = f('clientFile', 'Google 桌面客户端 JSON', 'Google desktop client JSON', 'file', {
    when: 'oauth',
  })
  const bearer = { ...token, when: 'token' }
  const auth = (...choices) => f('auth', '授权方式', 'Sign-in', 'select', { choices, initial: choices[0] })
  const scope = (zh, en, placeholder) => f('scope', zh, en, 'text', { placeholder })
  const appId = f('appId', '应用 ID', 'Application ID')
  const port = (initial) => f('port', '端口', 'Port', 'number', { initial })
  const localGroups = new Set(['messages', 'whatsapp', 'wechat-export', 'calendar', 'apple-reminders'])
  const providers = []
  function add(id, name, en, description, descriptionEn, fields = [], extra = {}) {
    providers.push({
      id,
      name,
      nameEn: en || name,
      description,
      descriptionEn,
      fields: localGroups.has(id)
        ? [...fields, f('scope', '导入范围', 'Import scope', 'groups', { initial: '*' })]
        : fields,
      multi: ['gmail', 'github', 'feishu', 'notion', 'codex-remote'].includes(id),
      thirdParty: ['wechat-export', 'google-workspace', 'linear', 'slack', 'ms-teams'].includes(id),
      local: fields.some((x) => x.key === 'path'),
      ...extra,
    })
  }
  add('jarvis', 'Jarvis', '', '保存在本机的对话与操作记录', 'Local chat and activity history')
  add(
    'codex',
    'Codex',
    '',
    '选择 .codex 文件夹，读取会话文本和归档，跳过工具输出。',
    'Choose your .codex folder for conversations and archives. Tool output is excluded.',
    [folder('.codex')],
  )
  add(
    'codex-remote',
    '远程 Codex',
    'Remote Codex',
    '先在终端用 OpenSSH 确认主机，远端需要 Python 3。同步会话文本，文件仅保留地址。',
    'Verify the host in OpenSSH first. The remote host needs Python 3. Syncs conversation text and file paths only.',
    [
      f('host', 'SSH 主机或别名', 'SSH host or alias', 'text', { placeholder: 'work.example.com' }),
      { ...user, optional: true },
      port('22'),
      f('remote', 'Codex 目录', 'Codex directory', 'text', { initial: '~/.codex' }),
      f('identityFile', 'SSH 密钥文件', 'SSH identity file', 'file', {
        optional: true,
        placeholder: '~/.ssh/id_ed25519',
      }),
      f('proxyJump', '跳板机 ProxyJump', 'ProxyJump', 'text', {
        optional: true,
        placeholder: 'jump.example.com',
      }),
    ],
  )
  add(
    'claude',
    'Claude Code',
    '',
    '选取项目日志目录，跳过子智能体和工具结果。',
    'Choose the projects log folder. Subagents and tool results are skipped.',
    [folder('.claude/projects')],
  )
  add(
    'dsh',
    'DSH',
    '',
    '选择 DeepSeek Harness 的 sessions 目录。仅读取用户与助手的可见文本，跳过内部工具轨迹。',
    'Choose the DeepSeek Harness sessions folder. Only visible user and assistant text is read.',
    [folder('.dsh/sessions')],
  )
  add(
    'antigravity',
    'Antigravity',
    '',
    '选择会话摘要数据库。显示的时间取自会话最后更新。',
    'Select the conversation summary database. Times reflect conversation updates.',
    [file(path.join(home, '.gemini', 'antigravity', 'conversation_summaries.db'))],
  )
  add(
    'orca',
    'Orca',
    '',
    '选择本地会话数据库，仅导入可见的对话。',
    'Choose the local session database. Only visible messages are imported.',
    [file(path.join(roaming, 'orca', 'agent-session-domain.db'))],
  )
  add(
    'browser',
    '浏览器',
    'Browser',
    '选择 Chrome 或 Edge 的 History，或 Firefox 的 places.sqlite。排除网址查询参数和片段。',
    'Choose History from Chrome or Edge, or places.sqlite from Firefox. Query strings and fragments are removed.',
    [
      file(path.join(local, 'Google', 'Chrome', 'User Data', 'Default', 'History')),
      f('excluded', '排除域名，用逗号分隔', 'Excluded domains, comma-separated', 'text', {
        optional: true,
        placeholder: 'example.org, bank.example',
      }),
    ],
  )
  add(
    'calendar',
    '日历',
    'Calendar',
    '导出日历为 .ics 文件，选择其中的活动。默认按本地时区解析浮动时间。',
    'Choose an .ics calendar export. Floating dates use local time.',
    [file()],
  )
  add(
    'usage',
    '应用使用情况',
    'App usage',
    '按使用区间统计前台应用名称，不记录窗口标题。也可读取 CSV、JSON 或 JSONL。',
    'Track foreground app intervals without window titles, or import CSV, JSON or JSONL.',
    [auth('foreground', 'export'), file('', 'file', { when: 'export' })],
  )
  add(
    'messages',
    '信息',
    'Messages',
    '选择已导出的对话 CSV、JSON 或 JSONL，按发送方向区分收发。',
    'Choose a CSV, JSON or JSONL conversation export with message direction.',
    [file()],
  )
  add(
    'whatsapp',
    'WhatsApp',
    '',
    '在手机上导出不带媒体的聊天，选择 .txt 文件。填写本人名称以识别发出的消息。',
    'Export a chat without media on your phone, then select the .txt file. Enter your display name for sent messages.',
    [
      file(),
      f('user', '本人在聊天中的名字', 'Your display name', 'text', { optional: true }),
      f('dateOrder', '日期顺序', 'Date order', 'select', { initial: 'DMY', choices: ['DMY', 'MDY', 'YMD'] }),
    ],
  )
  add(
    'x',
    'X',
    '',
    '选择 X 导出的 ZIP 或 tweets.js，导入发帖、回复、点赞和书签。',
    'Choose an X archive ZIP or tweets.js. Imports posts, replies, likes and bookmarks.',
    [file(), { ...scope('动作类型', 'Actions', ''), initial: 'post,reply,like,bookmark', type: 'actions' }],
  )
  add(
    'just-press-record',
    'Just Press Record',
    '',
    '选择已下载到本机的录音、逐字稿或文件夹。音频将交给已登录的 Codex 转写。',
    'Choose downloaded recordings, transcripts or a folder. Audio goes to your signed-in Codex account for transcription.',
    [file('', 'either'), f('notes', '说话人线索', 'Speaker notes', 'text', { optional: true })],
  )
  add(
    'zoom',
    'Zoom',
    '',
    '选择会议材料目录，或通过 Zoom 用户 OAuth 同步排期及可选的 Team Chat。回调地址 http://127.0.0.1:56329/zoom/callback。',
    'Choose the meeting files folder or authorize Zoom meetings and optional Team Chat. Redirect URL http://127.0.0.1:56329/zoom/callback.',
    [
      auth('export', 'oauth'),
      file(path.join(home, 'Documents', 'Zoom'), 'either', { when: 'export' }),
      { ...appId, when: 'oauth' },
      f('scope', '授权范围', 'Scope', 'select', {
        when: 'oauth',
        initial: 'meetings',
        choices: ['meetings', 'chat'],
      }),
    ],
  )
  add(
    'tencent-meeting',
    '腾讯会议',
    'Tencent Meeting',
    '选择会议报表、逐字稿或文件夹。Excel 报表请填写本人名称。',
    'Choose a meeting report, transcript or folder. Enter your name for Excel reports.',
    [file('', 'either'), { ...user, optional: true }],
  )
  add(
    'github',
    'GitHub',
    '',
    '授权 gh CLI 或填入只读令牌。选择仓库同步提交、议题、拉取请求和讨论。',
    'Authorize gh or enter a read-only token. Select repositories for commits, issues, pull requests and discussions.',
    [
      auth('gh', 'token'),
      bearer,
      scope('仓库，用逗号分隔。* 代表全部', 'Repositories, comma-separated. * for all', 'owner/repo'),
    ],
  )
  add(
    'notion',
    'Notion',
    '',
    '在 Notion 的页面连接菜单添加集成，然后粘贴该集成的只读密钥。只会读取已共享的页面。',
    'Add your integration under Connections on each page. Paste its read-only token to sync shared pages.',
    [token],
  )
  add(
    'gmail',
    'Gmail',
    '',
    '在 Google Cloud 开启 Gmail API 并下载桌面应用凭据。也可使用 IMAP 和应用专用密码。',
    'Enable Gmail API in Google Cloud and download desktop credentials, or use IMAP with an app password.',
    [auth('oauth', 'imap'), google, { ...user, when: 'imap' }, { ...pass, when: 'imap' }],
  )
  add(
    'imap',
    'IMAP',
    '',
    '使用加密 IMAP 读取指定邮箱文件夹。请使用邮件服务提供的应用专用密码。',
    'Read one mailbox folder over TLS. Use an app password from your email provider.',
    [
      f('host', 'IMAP 主机', 'IMAP host'),
      port('993'),
      user,
      pass,
      f('folder', '邮箱文件夹', 'Mailbox folder', 'text', { initial: 'INBOX' }),
    ],
  )
  add(
    'eml',
    '本地邮件',
    'Local mail',
    '选择一份 .eml 邮件或存放邮件的文件夹。',
    'Choose an .eml file or a folder of messages.',
    [file('', 'either')],
  )
  add(
    'feishu',
    '飞书',
    'Feishu',
    '登录飞书或使用用户访问令牌，同步指定私聊和群聊。回调地址 http://127.0.0.1:56330/feishu/callback。',
    'Sign in with Feishu or provide a user access token. Redirect URL http://127.0.0.1:56330/feishu/callback.',
    [
      auth('oauth', 'token'),
      appId,
      f('clientSecret', '应用密钥', 'Application secret', 'secret', { when: 'oauth' }),
      bearer,
      scope('会话 ID 用逗号分隔，* 代表全部', 'Chat IDs, comma-separated or * for all', 'oc_…'),
    ],
  )
  add(
    'wecom',
    '企业微信',
    'WeCom',
    '先在终端登录 wecom-cli。选择可用的日程、待办和会议。',
    'Sign in with wecom-cli first. Select available calendars, tasks and meetings.',
    [{ ...scope('范围', 'Scope', ''), initial: 'todo,calendar,meeting', type: 'actions' }],
  )
  add(
    'apple-notes',
    '备忘录',
    'Apple Notes',
    '选择导出为 Markdown、HTML 或纯文本的备忘录文件夹。',
    'Choose an exported Markdown, HTML or plain text notes folder.',
    [file('', 'directory')],
  )
  add(
    'apple-reminders',
    '提醒事项',
    'Apple Reminders',
    '选择包含待办（VTODO）的 .ics 导出文件。',
    'Choose an .ics export containing reminders (VTODO).',
    [file()],
  )
  add(
    'apple-weather',
    '天气',
    'Weather',
    '输入城市名，通过 Open-Meteo 获取公开天气，不读取系统定位。',
    'Enter a city to query Open-Meteo without system location access.',
    [f('city', '城市', 'City')],
  )
  add(
    'google-workspace',
    'Google Workspace',
    '',
    '选择数据范围，使用桌面应用凭据登录或填写访问令牌。',
    'Choose one source. Use desktop OAuth credentials or an access token.',
    [
      auth('oauth', 'token'),
      google,
      bearer,
      f('scope', '范围', 'Scope', 'select', { choices: ['drive', 'calendar', 'gmail'], initial: 'drive' }),
    ],
  )
  add(
    'ms-teams',
    'Microsoft Teams',
    '',
    '授权 Microsoft Graph，填写聊天 ID 或频道链接。',
    'Authorize Microsoft Graph, then enter a chat ID or channel URL.',
    [
      auth('oauth', 'token'),
      { ...appId, when: 'oauth' },
      f('tenant', '租户', 'Tenant', 'text', { when: 'oauth', initial: 'organizations' }),
      bearer,
      scope('聊天 ID 或频道链接', 'Chat ID or channel URL', '19:…'),
    ],
  )
  add(
    'linear',
    'Linear',
    '',
    '使用只读 API 密钥同步可访问的议题。',
    'Sync accessible issues with a read-only API key.',
    [token],
  )
  add(
    'slack',
    'Slack',
    '',
    '使用具备相应历史记录权限的令牌读取指定频道。',
    'Read a selected channel with a token authorized for its history.',
    [token, scope('频道 ID', 'Channel ID', 'C…')],
  )
  add(
    'wechat-export',
    '微信',
    'WeChat',
    '只读取用户导出的明文聊天记录。支持 JSON、JSONL、CSV 和 ChatLab。',
    'Read exported conversations only. JSON, JSONL, CSV and ChatLab are supported.',
    [file()],
  )
  return providers
}
module.exports = { catalog, observations }
