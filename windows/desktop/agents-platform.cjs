'use strict'
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const { spawn } = require('node:child_process')

const providers = Object.freeze({
  codex: {
    protocol: 'app-server',
    cli: 'codex',
    desktop: ['Codex/Codex.exe', 'OpenAI/Codex/Codex.exe'],
    pkg: '@openai/codex',
  },
  claude: {
    protocol: 'stream-json',
    cli: 'claude',
    desktop: ['Claude/Claude.exe', 'AnthropicClaude/Claude.exe'],
    pkg: '@anthropic-ai/claude-code',
  },
  antigravity: {
    protocol: 'acp',
    cli: 'agy',
    desktop: ['Antigravity/Antigravity.exe', 'Google/Antigravity/Antigravity.exe'],
  },
  dsh: { protocol: 'acp', cli: 'dsh', desktop: ['DeepSeek Harness/DeepSeek Harness.exe', 'DSH/DSH.exe'] },
  orca: { protocol: 'terminal', cli: 'orca', desktop: ['Orca/Orca.exe'] },
})
const checkedId = (value) => {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_.:-]{1,160}$/.test(value)) throw Error('无效的任务标识')
  return value
}
function provider(agent) {
  if (typeof agent !== 'string' || !Object.hasOwn(providers, agent)) throw Error('未知的智能体')
  return providers[agent]
}
function checkAccess(agent, access) {
  provider(agent)
  if (!['read', 'workspace', 'full'].includes(access)) throw Error('未知的权限范围')
  if (access === 'workspace' && !['codex', 'dsh'].includes(agent)) throw Error('此智能体仅支持只读或完全访问')
}
function executable(name) {
  try {
    const stat = fs.statSync(name)
    if (!stat.isFile()) return false
    fs.accessSync(name, fs.constants.X_OK)
    return true
  } catch {
    return false
  }
}
function directories(env = process.env) {
  const home = env.USERPROFILE || env.HOME || os.homedir()
  return [
    ...new Set(
      [
        ...(env.PATH || env.Path || '').split(path.delimiter).map((v) => v.replace(/^"|"$/g, '')),
        path.join(home, '.local/bin'),
        path.join(home, '.volta/bin'),
        path.join(home, '.bun/bin'),
        path.join(home, '.cargo/bin'),
        path.join(home, '.antigravity/antigravity/bin'),
        path.join(home, '.dsh/bin'),
        env.APPDATA && path.join(env.APPDATA, 'npm'),
        env.LOCALAPPDATA && path.join(env.LOCALAPPDATA, 'pnpm'),
        env.LOCALAPPDATA && path.join(env.LOCALAPPDATA, 'Microsoft/WindowsApps'),
        env.ProgramFiles && path.join(env.ProgramFiles, 'nodejs'),
      ].filter((v) => v && path.isAbsolute(v)),
    ),
  ]
}
function installedApps(env) {
  return [
    env.LOCALAPPDATA && path.join(env.LOCALAPPDATA, 'Programs'),
    env.LOCALAPPDATA,
    env.ProgramFiles,
    env['ProgramFiles(x86)'],
  ].filter((x) => x && path.isAbsolute(x))
}
// npm's .cmd entrypoints are command scripts. Resolve the declared JS entrypoint
// and use argv, rather than concatenating user/model input into cmd.exe.
function cliPath(agent, env = process.env) {
  const { cli, pkg } = provider(agent)
  const extra = {
    codex: ['Codex/resources', 'Codex/resources/codex-cli', 'OpenAI/Codex/resources'],
    antigravity: ['Antigravity/bin', 'Antigravity/resources/app/bin'],
    dsh: ['DeepSeek Harness/resources/runtime/cli/bin', 'DSH/resources/runtime/cli/bin'],
    claude: ['Claude/resources'],
    orca: ['Orca/resources'],
  }
  const dirs = directories(env).concat(
    installedApps(env).flatMap((root) => extra[agent].map((p) => path.join(root, p))),
  )
  for (const dir of dirs) {
    const candidate = path.join(dir, cli + (process.platform === 'win32' ? '.exe' : ''))
    if (executable(candidate)) return { file: candidate, args: [] }
    if (!pkg) continue
    try {
      const root = path.join(dir, 'node_modules', pkg)
      const meta = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'))
      const bin = typeof meta.bin === 'string' ? meta.bin : meta.bin?.[cli]
      if (meta.name !== pkg || !bin) continue
      const script = path.resolve(root, bin)
      if (!script.startsWith(root + path.sep) || !fs.statSync(script).isFile()) continue
      if (/\.exe$/i.test(script) && executable(script)) return { file: script, args: [] }
      if (/\.[cm]?js$/i.test(script)) {
        const node = dirs.map((d) => path.join(d, 'node.exe')).find(executable)
        return { file: node || process.execPath, args: [script], electronNode: !node }
      }
    } catch {
      /* not an npm installation */
    }
  }
  return null
}
function desktopPath(agent, env = process.env) {
  return (
    installedApps(env)
      .flatMap((d) => provider(agent).desktop.map((p) => path.join(d, p)))
      .find(executable) || ''
  )
}
const RESERVED_WINDOWS_NAME = /^(?:CON|CONIN\$|CONOUT\$|PRN|AUX|NUL|(?:COM|LPT)[0-9\u00b9\u00b2\u00b3])$/i
function isUnsafeWindowsPath(p) {
  if (typeof p !== 'string' || p.includes('\0')) return true
  if (!p) return false
  // Reject UNC / network paths (\\server\share, //server/share, \\?\UNC\...) and device paths (\\.\..., \\?\...)
  if (/^[/\\]{2}/.test(p) || /^\\\\[.?]\\/.test(p)) return true
  // Reject NTFS Alternate Data Streams (any ':' outside a leading Windows drive letter like C:\ or C:/)
  const withoutDrive = /^[A-Za-z]:(?=[\\/]|$)/.test(p) ? p.slice(2) : p
  if (withoutDrive.includes(':')) return true
  // Reject Windows reserved device names as any path segment (with or without extension)
  for (const segment of withoutDrive.split(/[/\\]+/)) {
    if (!segment) continue
    const stem = segment.split('.')[0].trimEnd()
    if (RESERVED_WINDOWS_NAME.test(stem)) return true
  }
  return false
}
function desktopExecutable(agent, overridePath, env = process.env) {
  const meta = provider(agent)
  if (!overridePath) return desktopPath(agent, env)
  // A missing configured program must not fall back to another installation.
  if (
    typeof overridePath !== 'string' ||
    isUnsafeWindowsPath(overridePath) ||
    !path.isAbsolute(overridePath) ||
    !executable(overridePath)
  )
    return ''
  if (
    process.platform === 'win32' &&
    !meta.desktop.some((p) => path.basename(p).toLowerCase() === path.basename(overridePath).toLowerCase())
  )
    return ''
  return overridePath
}
function desktopEnvironment(source = process.env) {
  // Preserve OS, executable lookup and network settings, never grant the
  // desktop client another provider’s credentials or Electron startup hooks.
  const env = Object.create(null)
  for (const name of Object.keys(source)) {
    if (
      /^(?:SystemRoot|windir|SystemDrive|OS|PROCESSOR_ARCHITECTURE|COMSPEC|PATHEXT|PATH|HOME|SHELL|TMP|TEMP|TMPDIR|HOMEDRIVE|HOMEPATH|USERNAME|USERDOMAIN|USERPROFILE|ALLUSERSPROFILE|APPDATA|LOCALAPPDATA|PROGRAMDATA|PROGRAMFILES|PROGRAMFILES\(x86\)|PROGRAMW6432|COMMONPROGRAMFILES|COMMONPROGRAMFILES\(x86\)|COMMONPROGRAMW6432|LANG|LC_ALL|TZ|SSL_CERT_FILE|SSL_CERT_DIR|NODE_EXTRA_CA_CERTS|NO_PROXY)$/i.test(
        name,
      )
    )
      env[name] = source[name]
    if (/^(?:HTTPS?|ALL)_PROXY$/i.test(name)) {
      try {
        const value = source[name]
        const proxy = new URL(value.includes('://') ? value : 'http://' + value)
        if (
          !proxy.username &&
          !proxy.password &&
          !proxy.search &&
          !proxy.hash &&
          ['', '/'].includes(proxy.pathname)
        )
          env[name] = value
      } catch {}
    }
  }
  return env
}
function launchDesktop(agent, cwd, overridePath, spawnClient = spawn) {
  const file = desktopExecutable(agent, overridePath)
  if (!file) throw Error('未检测到桌面客户端，请使用聊天或终端')
  return new Promise((resolve, reject) => {
    const child = spawnClient(file, [], {
      cwd,
      detached: true,
      stdio: 'ignore',
      shell: false,
      env: desktopEnvironment(),
    })
    child.once('error', () => reject(Error('桌面客户端启动失败')))
    child.once('spawn', () => {
      child.unref()
      resolve({ opened: true, agent })
    })
  })
}
function cliArgs(agent, opts, patch, mcpConfig, native = false) {
  const { access = 'read', model, effort, sessionId } = opts
  checkAccess(agent, access)
  if (agent === 'codex') return ['app-server', '--listen', 'stdio://']
  if (agent === 'antigravity')
    return [
      'acp',
      '--stdio',
      '--disable-telemetry',
      ...(native ? ['--app-data-dir', 'antigravity'] : []),
      ...(access !== 'full' ? ['--sandbox'] : native ? [] : ['--dangerously-skip-permissions']),
    ]
  if (agent === 'dsh') return ['acp', ...(patch ? ['--patch', patch] : [])]
  if (agent !== 'claude') throw Error('此客户端仅支持终端或 Desktop')
  return [
    '--print',
    '--verbose',
    '--input-format',
    'stream-json',
    '--replay-user-messages',
    '--output-format',
    'stream-json',
    '--include-partial-messages',
    '--permission-prompt-tool',
    'stdio',
    '--permission-mode',
    access === 'full' ? (native ? 'default' : 'bypassPermissions') : 'plan',
    ...(native ? ['--disable-slash-commands', '--settings', '{"disableAllHooks":true}'] : []),
    ...(access === 'read' ? ['--tools', 'Read,Grep,Glob,AskUserQuestion'] : []),
    ...(model ? ['--model', model] : []),
    ...(effort ? ['--effort', effort] : []),
    ...(sessionId ? ['--resume', sessionId] : []),
    ...(mcpConfig ? ['--strict-mcp-config', '--mcp-config', mcpConfig] : []),
  ]
}
function terminalArgs(agent, access = 'read') {
  checkAccess(agent, access)
  if (agent === 'codex') return ['--sandbox', permission(access)]
  if (agent === 'antigravity')
    return access === 'full'
      ? ['--mode', 'auto', '--dangerously-skip-permissions']
      : ['--mode', 'plan', '--sandbox']
  if (agent === 'claude')
    return access === 'full'
      ? ['--permission-mode', 'bypassPermissions']
      : ['--permission-mode', 'plan', '--tools', 'Read,Grep,Glob,AskUserQuestion']
  if (agent === 'dsh')
    return ['headless', '--permission-mode', permission(access), '--approval-policy', 'never']
  return []
}
function permission(access) {
  return { read: 'read-only', workspace: 'workspace-write', full: 'danger-full-access' }[access]
}
function checkedText(value, title, limit = 4096) {
  if (typeof value !== 'string' || !value.trim() || /[\0\r\n]/.test(value) || value.length > limit)
    throw Error('无效的' + title)
  return value
}
function safeCwd(cwd, root, sandbox) {
  const fallback = path.join(root, 'Workspace')
  fs.mkdirSync(fallback, { recursive: true, mode: 0o700 })
  if (cwd != null && cwd !== '') {
    checkedText(cwd, '工作目录')
    if (isUnsafeWindowsPath(cwd)) throw Error('工作目录包含不安全路径')
  }
  const value = !cwd || sandbox ? fallback : checkedText(cwd, '工作目录')
  if (isUnsafeWindowsPath(value)) throw Error('工作目录包含不安全路径')
  if (!path.isAbsolute(value)) throw Error('工作目录必须是绝对路径')
  if (!fs.statSync(value, { throwIfNoEntry: false })?.isDirectory()) throw Error('工作目录不可用，请重新选择')
  const resolved = fs.realpathSync(value)
  if (isUnsafeWindowsPath(resolved)) throw Error('工作目录包含不安全路径')
  return resolved
}
function remoteHost(h) {
  if (!h || typeof h !== 'object' || Array.isArray(h)) throw Error('无效的 SSH 主机')
  const name = checkedText(h.host, 'SSH 主机', 255)
  if (!/^(?:[A-Za-z0-9_][.a-zA-Z0-9_-]*|[0-9a-fA-F:]+)$/.test(name)) throw Error('SSH 主机名无效')
  if (
    h.user != null &&
    h.user !== '' &&
    !/^[a-zA-Z0-9_][a-zA-Z0-9_.$-]{0,127}$/.test(checkedText(h.user, '用户名'))
  )
    throw Error('SSH 用户名无效')
  const port = h.port == null || h.port === '' ? null : Number(h.port)
  if (
    port !== null &&
    (!['number', 'string'].includes(typeof h.port) || !Number.isInteger(port) || port < 1 || port > 65535)
  )
    throw Error('SSH 端口无效')
  if (h.identityFile) {
    const idFile = checkedText(h.identityFile, 'SSH 身份文件')
    if (isUnsafeWindowsPath(idFile)) throw Error('SSH 身份文件包含不安全路径')
    if (!path.isAbsolute(idFile)) throw Error('SSH 身份文件必须使用绝对路径')
  }
  const cwd = checkedText(h.cwd || '.', '远程目录')
  if (cwd !== '.' && cwd !== '~' && !cwd.startsWith('/') && !cwd.startsWith('~/'))
    throw Error('请填写远端绝对路径或 ~/ 目录')
  const out = { host: name, user: h.user || '', port, cwd, identityFile: h.identityFile || '' }
  if (h.id !== undefined && h.id !== '') {
    if (
      typeof h.id !== 'string' ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(h.id)
    )
      throw Error('无效的 SSH 主机 ID')
    out.id = h.id
  }
  if (h.label !== undefined && h.label !== '') {
    if (typeof h.label !== 'string' || /[\0\r\n]/.test(h.label) || h.label.length > 160)
      throw Error('无效的主机名称')
    out.label = h.label.trim()
  }
  if (h.proxyJump !== undefined && h.proxyJump !== '') {
    const pj = String(h.proxyJump).trim()
    if (pj.includes(',-') || !/^[A-Za-z0-9_\[][A-Za-z0-9_:.\[\]@,-]*$/.test(pj) || pj.length > 512)
      throw Error('无效的 ProxyJump 配置')
    out.proxyJump = pj
  }
  for (const fpKey of ['fingerprint', 'trustedFingerprint']) {
    if (h[fpKey] !== undefined && h[fpKey] !== null && h[fpKey] !== '') {
      if (typeof h[fpKey] !== 'string' || !/^SHA256:[A-Za-z0-9+/]{43}$/.test(h[fpKey]))
        throw Error('无效的 SSH 主机指纹')
      out[fpKey] = h[fpKey]
    }
  }
  return out
}
function quoteRemote(s) {
  return "'" + checkedText(s, '参数', 65536).replaceAll("'", "'\\''") + "'"
}
function sshCommand(host, command = [], pty = false, announceCwd = false) {
  const h = remoteHost(host)
  const dir =
    h.cwd === '~' || h.cwd === '.'
      ? '"$HOME"'
      : h.cwd.startsWith('~/')
        ? '"$HOME"/' + quoteRemote(h.cwd.slice(2) || '.')
        : quoteRemote(h.cwd)
  const invocation = command.length ? command.map(quoteRemote).join(' ') : '"$SHELL" -l'
  const cwdNotice = announceCwd ? 'printf \'JARVIS_CWD=%s\\n\' "$PWD" && ' : ''
  const file =
    process.platform === 'win32'
      ? path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'OpenSSH', 'ssh.exe')
      : '/usr/bin/ssh'
  const args = [
    pty ? '-tt' : '-T',
    '-o',
    'ForwardAgent=no',
    '-o',
    'ForwardX11=no',
    '-o',
    'ClearAllForwardings=yes',
    '-o',
    'StrictHostKeyChecking=yes',
    '-o',
    'ConnectTimeout=15',
    '-o',
    'ServerAliveInterval=15',
    '-o',
    'ServerAliveCountMax=3',
    ...(!pty ? ['-o', 'BatchMode=yes'] : []),
    ...(h.port ? ['-p', String(h.port)] : []),
    ...(h.user ? ['-l', h.user] : []),
    ...(h.identityFile ? ['-o', 'IdentitiesOnly=yes', '-i', h.identityFile] : []),
    ...(h.proxyJump ? ['-J', h.proxyJump] : []),
    '--',
    h.host,
    'cd ' + dir + ' && ' + cwdNotice + 'exec ' + invocation,
  ]
  return { file, args }
}
function agentEnvironment(agent, sandbox, home) {
  const env = Object.create(null)
  const shared =
    /^(SystemRoot|windir|COMSPEC|PATHEXT|SystemDrive|OS|PROCESSOR_ARCHITECTURE|LANG|LC_ALL|TZ|TERM|COLORTERM)$/i
  const trusted =
    /^(AppData|LocalAppData|ProgramData|ProgramFiles|ProgramFiles\(x86\)|USERPROFILE|USERNAME|HOMEDRIVE|HOMEPATH|TEMP|TMP|TMPDIR|HOME|PATH|SHELL|SSH_AUTH_SOCK|HTTPS?_PROXY|ALL_PROXY|NO_PROXY|SSL_CERT_FILE|NODE_EXTRA_CA_CERTS)$/i
  const specific = {
    codex: /^(CODEX_HOME|OPENAI_API_KEY|OPENAI_BASE_URL)$/,
    claude:
      /^(CLAUDE_CONFIG_DIR|ANTHROPIC_API_KEY|ANTHROPIC_BASE_URL|ANTHROPIC_AUTH_TOKEN|ANTHROPIC_MODEL|CLAUDE_CODE_OAUTH_TOKEN)$/,
    dsh: /^(DSH_HOME|DEEPSEEK_API_KEY|DEEPSEEK_BASE_URL)$/,
    antigravity: /^(GEMINI_API_KEY|GOOGLE_API_KEY|GOOGLE_CLOUD_PROJECT|GOOGLE_CLOUD_LOCATION)$/,
  }[agent]
  for (const [k, v] of Object.entries(process.env))
    if (shared.test(k) || (!sandbox && (trusted.test(k) || specific?.test(k)))) env[k] = v
  if (sandbox)
    Object.assign(env, {
      HOME: home,
      USERPROFILE: home,
      APPDATA: home,
      LOCALAPPDATA: home,
      TEMP: home,
      TMP: home,
      TMPDIR: home,
      PATH: path.dirname(process.execPath),
      JARVIS_AGENT_FIXTURE: '1',
      ELECTRON_RUN_AS_NODE: '1',
    })
  return env
}
// Shared by Jarvis-owned CLI scope records and the native history reader.
// Keep this encoding compatible with existing per-conversation grants.
function scopeFileName(sandbox, agent, sid) {
  return require('node:crypto').createHash('sha256').update([sandbox, agent, sid].join('|')).digest('hex')
}
module.exports = {
  directories,
  scopeFileName,
  providers,
  provider,
  checkedId,
  checkedText,
  checkAccess,
  isUnsafeWindowsPath,
  cliPath,
  desktopPath,
  desktopExecutable,
  desktopEnvironment,
  launchDesktop,
  cliArgs,
  terminalArgs,
  permission,
  safeCwd,
  remoteHost,
  sshCommand,
  agentEnvironment,
}
