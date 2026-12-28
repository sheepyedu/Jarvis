'use strict'
// Remote host runtime for Windows Jarvis 1.03 parity with macOS 1.03.
// Supports:
// - Full HTTP + SSE client for jarvis_remote_daemon.py over SSH -L port forward
//   (with automatic 250ms polling fallback, 75-item initial hydrate, [1, 200]
//    upward pagination, >96 KiB lazy expand, and journal_gap tail re-hydration)
// - SshReconnectLadder (active/idle/wake/clock-jump/error classification + dedup)
// - Sleep/wake two-step [8s, 17s] probe & automatic tunnel + reverse-bridge recovery
// - Stable UUID host IDs decoupled from cwd (with legacy migration compatibility)
// - proxyJump (-J) & first-connect SHA256 host key fingerprint confirmation
// - Per-member reverse SSH tunnel (-R) + peer_mcp.py loopback bridge for ALL
//   remote agent types (codex, claude, antigravity) with auto-rebind on reconnect
// - Windows process tree cleanup (taskkill /T /F) and first-exec confirmation fix
// - Legacy stdio bridge (openTransport) & QA simulated fixture compatibility.

const fs = require('node:fs')
const http = require('node:http')
const net = require('node:net')
const path = require('node:path')
const { spawn } = require('node:child_process')
const { createHash, randomBytes, randomUUID, timingSafeEqual } = require('node:crypto')
const { StringDecoder } = require('node:string_decoder')
const {
  checkedId,
  remoteHost,
  agentEnvironment,
  sshCommand,
  provider,
  terminalArgs,
} = require('./agents-platform.cjs')
const { briefError } = require('./agents-forms.cjs')
const { dimension } = require('./terminal.cjs')

const CHUNK_SIZE = 384 * 1024 // 384 KiB
const MAX_UPLOAD_FILE_BYTES = 25 * 1024 * 1024 // 25 MiB
const MAX_UPLOAD_SESSION_BYTES = 64 * 1024 * 1024 // 64 MiB
const MAX_UPLOAD_FILES = 32
const INLINE_EVENT_LIMIT = 96 * 1024 // 96 KiB
const DEFAULT_HYDRATE_LIMIT = 75
const MIN_PAGE_LIMIT = 1
const MAX_PAGE_LIMIT = 200
const DEFAULT_BUDGET_BYTES = 1024 * 1024 // 1 MiB
const DEFAULT_POLL_MS = 250

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const PROXY_JUMP_RE = /^[A-Za-z0-9_\[][A-Za-z0-9_:.\[\]@,-]*$/
const FINGERPRINT_RE = /^SHA256:[A-Za-z0-9+/]{43}$/

// ─── SshReconnectLadder & CalmStatusReveal (1:1 macOS parity) ────────────────

const SshReconnectLadder = Object.freeze({
  activeBackoffSeconds: Object.freeze([1, 2, 5, 5, 10, 10, 10, 30, 30]),
  idleBackoffSeconds: Object.freeze([60, 120, 300]),
  statusProbeSeconds: Object.freeze([3, 6, 12, 30, 60]),
  stableConnectionSeconds: 60,
  connectTimeoutSeconds: 30,
  uiSlowConnectSeconds: 20,
  deployTimeoutSeconds: 180,
  wakeProbeDelaysSeconds: Object.freeze([8, 17]),

  delay(attempt, opts = {}) {
    const idle = typeof opts === 'boolean' ? opts : !!opts?.idle
    const ladder = idle ? SshReconnectLadder.idleBackoffSeconds : SshReconnectLadder.activeBackoffSeconds
    const idx = Math.min(Math.max(Math.trunc(Number(attempt) || 0), 0), ladder.length - 1)
    const rawJitter =
      typeof opts === 'object' && opts !== null && typeof opts.jitterFraction === 'number'
        ? opts.jitterFraction
        : Math.random() * 0.2
    const jitter = Math.min(Math.max(0, rawJitter), 0.2)
    return ladder[idx] * (1 + jitter)
  },

  isClockJump(elapsedSeconds, expectedHeartbeatSeconds) {
    return elapsedSeconds > expectedHeartbeatSeconds * 1.5
  },

  classifyError(message) {
    const text = String(message || '').toLowerCase()
    if (
      [
        'host key changed',
        'host key has changed',
        'remote host identification has changed',
        'host key verification failed',
        '主机指纹',
        '主机密钥',
      ].some((needle) => text.includes(needle))
    ) {
      return 'hostKeyChanged'
    }
    if (
      [
        'auth failure',
        'permission denied',
        'authentication failed',
        '配对凭据',
        'unauthorized',
        'identity_refused',
      ].some((needle) => text.includes(needle))
    ) {
      return 'authRequired'
    }
    if (
      [
        'server replaced',
        'host_reinstalled',
        'host_identity_changed',
        'identity_mismatch',
        'incumbent_identity_changed',
        '服务实例已更换',
        '服务身份',
      ].some((needle) => text.includes(needle))
    ) {
      return 'serverReplaced'
    }
    return 'reconnecting'
  },

  shouldGiveUp(failedHandshakes) {
    return failedHandshakes >= SshReconnectLadder.activeBackoffSeconds.length
  },

  isRetryable(phase) {
    return !['authRequired', 'hostKeyChanged', 'serverReplaced'].includes(phase)
  },
})

class CalmStatusReveal {
  constructor({ revealDelayMs = 2000, minVisibleMs = 2000, healthyHoldMs = 1000 } = {}) {
    this.revealDelayMs = revealDelayMs
    this.minVisibleMs = minVisibleMs
    this.healthyHoldMs = healthyHoldMs
    this.visible = false
    this.downSince = null
    this.shownAt = null
    this.healthySince = null
  }

  update(isDown, now = Date.now()) {
    if (isDown) {
      this.healthySince = null
      if (this.downSince === null) this.downSince = now
      if (!this.visible && now - this.downSince >= this.revealDelayMs) {
        this.visible = true
        this.shownAt = now
      }
    } else {
      if (this.visible && this.healthySince === null) this.healthySince = now
      if (
        !this.visible ||
        (now - (this.shownAt ?? now) >= this.minVisibleMs &&
          now - (this.healthySince ?? now) >= this.healthyHoldMs)
      ) {
        this.visible = false
        this.downSince = null
        this.shownAt = null
        this.healthySince = null
      }
    }
    return this.visible
  }

  reset() {
    this.visible = false
    this.downSince = null
    this.shownAt = null
    this.healthySince = null
  }
}

// ─── Process Tree Cleanup & SSH Utilities ───────────────────────────────────

function killProcessTree(child, spawnFn = spawn) {
  if (!child || child.exitCode !== null || child.signalCode !== null) return
  if (process.platform === 'win32' && child.pid) {
    try {
      const killer = spawnFn(
        path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'taskkill.exe'),
        ['/PID', String(child.pid), '/T', '/F'],
        { windowsHide: true, stdio: 'ignore' },
      )
      killer.once('error', () => {
        try {
          child.kill()
        } catch {}
      })
      return
    } catch {}
  }
  try {
    child.kill('SIGTERM')
  } catch {}
  const force = setTimeout(() => {
    if (child.exitCode === null && child.signalCode === null) {
      try {
        child.kill('SIGKILL')
      } catch {}
    }
  }, 1000)
  force.unref?.()
  child.once('close', () => clearTimeout(force))
}

function sshBinary() {
  return process.platform === 'win32'
    ? path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'OpenSSH', 'ssh.exe')
    : '/usr/bin/ssh'
}

// OpenSSH writes CRLF on macOS/Windows; only inspect Server host key lines so
// client keys never masquerade as server fingerprints.
function parseHostKeyFingerprint(log) {
  if (typeof log !== 'string' || !log) return null
  const prefix = 'debug1: Server host key:'
  let pin = null
  for (const line of log.split(/\r?\n/)) {
    if (!line.startsWith(prefix)) continue
    const fields = line.slice(prefix.length).trim().split(/\s+/)
    if (fields.length !== 2) return null
    const value = fields[1]
    if (!FINGERPRINT_RE.test(value)) return null
    if (pin !== null && pin !== value) return null
    pin = value
  }
  return pin
}

function freeLoopbackPort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer()
    srv.once('error', reject)
    srv.listen({ host: '127.0.0.1', port: 0, exclusive: true }, () => {
      const addr = srv.address()
      const port = addr && typeof addr === 'object' ? addr.port : 0
      srv.close(() => (port ? resolve(port) : reject(Error('无法分配本地回环端口'))))
    })
  })
}

function buildSshTunnelArgs(host, { localPort, remotePort, reverseForward, acceptNew = false, verbose = false, command = null } = {}) {
  const h = normalizeHostProfile(host)
  const hasForward = Boolean((localPort && remotePort) || reverseForward)
  const args = [
    ...(command ? ['-T'] : ['-N', '-T']),
    ...(verbose ? ['-v'] : []),
    '-o',
    'BatchMode=yes',
    '-o',
    'ConnectTimeout=' + SshReconnectLadder.connectTimeoutSeconds,
    '-o',
    'ServerAliveInterval=15',
    '-o',
    'ServerAliveCountMax=3',
    '-o',
    'ForwardAgent=no',
    '-o',
    'ForwardX11=no',
    '-o',
    hasForward ? 'ClearAllForwardings=no' : 'ClearAllForwardings=yes',
    '-o',
    'PermitLocalCommand=no',
    '-o',
    'UpdateHostKeys=no',
    '-o',
    'FingerprintHash=sha256',
    '-o',
    'StrictHostKeyChecking=' + (acceptNew && !h.trustedFingerprint ? 'accept-new' : 'yes'),
  ]
  if (localPort && remotePort) {
    args.push('-o', 'ExitOnForwardFailure=yes', '-L', `127.0.0.1:${localPort}:127.0.0.1:${remotePort}`)
  }
  if (reverseForward) {
    const rPort = reverseForward.remotePort ?? 0
    const lPort = reverseForward.localPort
    args.push('-o', 'ExitOnForwardFailure=yes', '-R', `127.0.0.1:${rPort}:127.0.0.1:${lPort}`)
  }
  if (h.port) args.push('-p', String(h.port))
  if (h.user) args.push('-l', h.user)
  if (h.identityFile) args.push('-o', 'IdentitiesOnly=yes', '-i', h.identityFile)
  if (h.proxyJump) args.push('-J', h.proxyJump)
  args.push('--', h.host)
  if (command) args.push(command)
  return { file: sshBinary(), args }
}

// ─── Host Identity & Migration (UUID decoupled from cwd) ─────────────────────

function normalizeHostProfile(raw) {
  const base = remoteHost(raw)
  const out = { ...base }
  if (raw.id !== undefined && raw.id !== '') {
    if (typeof raw.id !== 'string' || !UUID_RE.test(raw.id)) throw Error('无效的 SSH 主机 ID')
    out.id = raw.id
  }
  if (raw.label !== undefined && raw.label !== '') {
    if (typeof raw.label !== 'string' || /[\0\r\n]/.test(raw.label) || raw.label.length > 160) {
      throw Error('无效的主机名称')
    }
    out.label = raw.label.trim()
  }
  if (raw.proxyJump !== undefined && raw.proxyJump !== '') {
    const pj = String(raw.proxyJump).trim()
    if (pj.includes(',-') || !PROXY_JUMP_RE.test(pj) || pj.length > 512) {
      throw Error('无效的 ProxyJump 配置')
    }
    out.proxyJump = pj
  } else if (Object.hasOwn(raw, 'proxyJump')) {
    out.proxyJump = ''
  }
  for (const fpKey of ['fingerprint', 'trustedFingerprint']) {
    if (raw[fpKey] !== undefined && raw[fpKey] !== null && raw[fpKey] !== '') {
      if (typeof raw[fpKey] !== 'string' || !FINGERPRINT_RE.test(raw[fpKey])) {
        throw Error('无效的 SSH 主机指纹')
      }
      out[fpKey] = raw[fpKey]
    }
  }
  return out
}

function connectionKey(host) {
  const h = normalizeHostProfile(host)
  return JSON.stringify([h.host, h.user, h.port, h.identityFile, h.proxyJump || ''])
}

function canonicalHost(host) {
  const h = remoteHost(host)
  return JSON.stringify([h.host, h.user, h.port, h.identityFile, h.cwd])
}

function migrateHostProfiles(hosts = []) {
  if (!Array.isArray(hosts)) return { hosts: [], migrated: false }
  let migrated = false
  const seen = new Set()
  const next = hosts.map((item) => {
    const h = normalizeHostProfile(item)
    if (!h.id || seen.has(h.id)) {
      h.id = randomUUID()
      migrated = true
    }
    seen.add(h.id)
    return h
  })
  return { hosts: next, migrated }
}

function savedHost(store, value) {
  const normalized = normalizeHostProfile(value)
  const hosts = store?.prefs?.()?.hosts || []
  // New UUID-based lookup: decouples stable host identity from cwd so changing
  // defaultWorkDir/cwd never breaks existing remote chats.
  if (normalized.id) {
    const byId = hosts.find((v) => v && v.id === normalized.id)
    if (byId) {
      const saved = normalizeHostProfile(byId)
      verify(connectionKey(saved) === connectionKey(normalized), 'host')
      return { ...saved, cwd: normalized.cwd || saved.cwd }
    }
  }
  // Legacy compatibility: hosts without UUID id match exact canonicalHost
  // (preserving strict cwd equality for legacy records and existing tests).
  const target = canonicalHost(normalized)
  const match = hosts.find((v) => {
    try {
      return canonicalHost(v) === target && (v.proxyJump || '') === (normalized.proxyJump || '')
    } catch {
      return false
    }
  })
  verify(!!match, 'host')
  const saved = normalizeHostProfile(match)
  // Keep exact remoteHost shape when legacy host has no extended fields
  if (!saved.id && !saved.proxyJump && !saved.label && !saved.fingerprint && !saved.trustedFingerprint) {
    return remoteHost(match)
  }
  return saved
}

// ─── Legacy Stdio Transport & Bundle Resolution ──────────────────────────────

const boot = 'import sys;exec(sys.stdin.buffer.read(int(sys.stdin.buffer.readline())))'
const bridge = String.raw`
import os, sys, json, http.client, stat, base64, urllib.parse
from pathlib import Path
os.umask(0o077)
def reply(k,value):
    print(json.dumps({"id":k,"result":value},separators=(",",":")),flush=True)
def issue(k,error):
    print(json.dumps({"id":k,"error":error}),flush=True)
def secure_file(file):
    if file.is_symlink():
        raise PermissionError()
    info=file.stat()
    if info.st_uid!=os.getuid() or info.st_mode&0o077:
        raise PermissionError()
    return info
root=Path.home()/".jarvis-remote"
def descriptor():
    for p in [root,root/"state"]:
        if not stat.S_ISDIR(secure_file(p).st_mode):
            raise PermissionError()
    file=root/"state"/"daemon.json"
    info=secure_file(file)
    if not stat.S_ISREG(info.st_mode) or info.st_size>65536:
        raise PermissionError()
    return json.loads(file.read_bytes())
def local(method,route,data=None):
    body=None
    if method=="POST":
        body=json.dumps(data).encode()
    elif data:
        route+="?"+urllib.parse.urlencode(data)
    c=http.client.HTTPConnection("127.0.0.1",int(pin["port"]),timeout=12)
    try:
        c.request(method,route,body,{"Authorization":"Bearer "+pin["auth_token"],"Content-Type":"application/json"})
        r=c.getresponse()
        if r.status!=200:raise RuntimeError()
        return json.loads(r.read(4*1024*1024))
    finally:
        c.close()
def checked_status():
    v=local("GET","/v1/status")
    if not all(pin.get(k) and pin[k]==v.get(k) for k in ("host_id","server_instance_id","version","pid")):
        raise PermissionError()
    if "pty" not in v.get("capabilities",[]):raise RuntimeError()
    return {"hostId":v["host_id"],"serverInstanceId":v["server_instance_id"],"version":v["version"],"capabilities":v.get("capabilities",[]),"live":v.get("live_ptys",0),"liveAgents":v.get("live_agents",0),"port":pin["port"],"pid":pin["pid"]}
try:
    init=json.loads(sys.stdin.buffer.readline())
    status="connected"
    anchor=init.get("hostId")
    if init.get("install") is True:
        module={"__name__":"jarvis_bootstrap"}
        files={k:base64.b64decode(v,validate=True) for k,v in init["files"].items()}
        exec(compile(files["deploy.py"],"deploy.py","exec"),module)
        state=module["activate"](root,version=module["VERSION"],manifest=init["manifest"],receive=lambda:files,pinned_host_id=anchor,defer_if_busy=True)
        status=state["status"]
        anchor=state["host_id"]
    pin=descriptor()
    if anchor and pin["host_id"]!=anchor:raise PermissionError()
    reply(0,dict(checked_status(),status=status))
except FileNotFoundError:
    issue(0,"missing");sys.exit(1)
except PermissionError:
    issue(0,"identity");sys.exit(1)
except ConnectionRefusedError:
    issue(0,"offline");sys.exit(1)
except Exception as e:
    issue(0,"identity" if "identity" in str(e) or "reinstalled" in str(e) else "unavailable");sys.exit(1)
for line in sys.stdin.buffer:
    msg=json.loads(line)
    seq=msg["id"]
    try:
        name=msg["method"]
        fields=msg.get("body",{})
        if name not in ("start","output","input","resize","stop"):
            raise ValueError()
        row=local("GET" if name=="output" else "POST","/v1/pty/"+name,fields)
        reply(seq,{k:row[k] for k in ("session_id","operation_id","verdict","offset","next_offset","truncated","data","queued","exit_code") if k in row})
    except Exception:
        issue(seq,"unavailable")
`
const digest = (v) => createHash('sha256').update(v).digest('hex')
const required = ['jarvis_remote_daemon.py', 'peer_mcp.py', 'deploy.py', 'codex_reader.py']
const codes = {
  missing: '远端尚未安装 Jarvis 服务。Remote service not installed.',
  identity: '远端服务身份或文件权限不匹配。Remote identity or permissions changed.',
  offline: '远端服务未运行，请在设置里手动启动。Remote service is offline.',
  unavailable: '无法验证远端服务，请检查 Python 3 和 SSH 连接。Remote service unavailable.',
  closed: '远端连接中断。请点重新连接，未确认的输入不会自动重发。Connection lost. Reconnect to resume.',
  host: '只允许连接设置中保存的 SSH 主机。Select a saved SSH host.',
  session: '远端终端身份无法核实，已停止。Remote terminal identity not verified.',
}
function verify(ok, code = 'unavailable') {
  if (!ok) throw Object.assign(Error(codes[code] || codes.unavailable), { code })
}

// Dev-mode & packaged JarvisRemote bundle path resolution:
// Checks explicit service/JarvisRemote, resources/service/JarvisRemote, and
// monorepo ../macOS/Resources/JarvisRemote.
function resolveBundleDirectory(service) {
  const candidates = [
    service && path.join(service, 'JarvisRemote'),
    path.resolve(__dirname, '../resources/service/JarvisRemote'),
    path.resolve(__dirname, '../../macOS/Resources/JarvisRemote'),
  ].filter(Boolean)
  for (const dir of candidates) {
    if (fs.existsSync(path.join(dir, 'jarvis_remote_daemon.py'))) return dir
  }
  return candidates[0] || path.resolve(__dirname, '../../macOS/Resources/JarvisRemote')
}

function bundle(service) {
  const source = resolveBundleDirectory(service)
  const files = {}
  const manifest = {}
  for (const name of required) {
    let file = path.join(source, name)
    if (!fs.existsSync(file) && name === 'codex_reader.py') {
      file = path.resolve(__dirname, '../../connectors/jarvis_connectors/codex_remote/reader.py')
    }
    const data = fs.readFileSync(file)
    verify(data.length && data.length <= 1024 * 1024)
    files[name] = data.toString('base64')
    manifest[name] = digest(data)
  }
  return { files, manifest }
}

function openTransport(host, { hostId, install, service }, launch = spawn) {
  const payload = { hostId, install: !!install, ...(install ? bundle(service) : {}) }
  const source = Buffer.from(bridge)
  const h = normalizeHostProfile(host)
  const cmd = sshCommand({ ...h, cwd: '~' }, ['python3', '-I', '-B', '-c', boot])
  if (h.proxyJump) {
    const dashDash = cmd.args.indexOf('--')
    if (dashDash >= 0) cmd.args.splice(dashDash, 0, '-J', h.proxyJump)
  }
  const child = launch(cmd.file, cmd.args, {
    stdio: ['pipe', 'pipe', 'pipe'],
    windowsHide: true,
    shell: false,
    env: agentEnvironment('ssh', false),
  })
  const pending = new Map()
  let next = 0,
    closed = false,
    stderr = '',
    raw = ''
  function stop(reason = Error(codes.closed)) {
    if (closed) return
    closed = true
    for (const v of pending.values()) {
      clearTimeout(v.timeout)
      v.reject(reason)
    }
    pending.clear()
    if (child.stdin?.writable) {
      try {
        child.stdin.end()
      } catch {}
    }
    const timer = setTimeout(() => {
      if (child.exitCode === null && child.signalCode === null) killProcessTree(child)
    }, 1200)
    timer.unref?.()
    child.once('close', () => clearTimeout(timer))
  }
  function receive(data) {
    if (closed) return
    raw += data
    if (raw.length > 8 * 1024 * 1024) return stop(Error(codes.unavailable))
    let end
    while ((end = raw.indexOf('\n')) >= 0) {
      const line = raw.slice(0, end)
      raw = raw.slice(end + 1)
      let m
      try {
        m = JSON.parse(line)
      } catch {
        continue
      }
      const v = pending.get(m?.id)
      if (!v) continue
      clearTimeout(v.timeout)
      pending.delete(m.id)
      if (m.error || !m.result)
        v.reject(Error(Object.hasOwn(codes, m.error) ? codes[m.error] : codes.unavailable))
      else v.resolve(m.result)
    }
  }
  function request(id, bytes, ms) {
    if (closed) return Promise.reject(Error(codes.closed))
    return new Promise((resolve, reject) => {
      const timeout = setTimeout(() => stop(Error(codes.closed)), ms)
      pending.set(id, { resolve, reject, timeout })
      child.stdin.write(bytes)
    })
  }
  child.stdout.setEncoding('utf8')
  child.stdout.on('data', receive)
  child.stderr.on('data', (v) => {
    stderr = (stderr + v.toString('utf8')).slice(-2048)
  })
  child.stdin.on('error', () => stop())
  child.on('error', () => stop(Error('OpenSSH 启动失败。OpenSSH could not start.')))
  child.once('close', () => stop(Error(stderr ? briefError(stderr) : codes.closed)))
  const ready = request(
    0,
    Buffer.concat([
      Buffer.from(String(source.length) + '\n'),
      source,
      Buffer.from(JSON.stringify(payload) + '\n'),
    ]),
    install ? SshReconnectLadder.deployTimeoutSeconds * 1000 : 45000,
  )
  return {
    ready,
    close: () => stop(),
    call(method, body) {
      const id = ++next
      return request(id, JSON.stringify({ id, method, body }) + '\n', 20000)
    },
  }
}

// ─── Full HTTP + SSE Client for jarvis_remote_daemon.py ──────────────────────

function clampPageLimit(limit, fallback) {
  const n = limit === undefined || limit === null ? fallback : Math.trunc(Number(limit))
  if (!Number.isFinite(n)) return fallback
  return Math.min(MAX_PAGE_LIMIT, Math.max(MIN_PAGE_LIMIT, n))
}

function isTruncatedCompletionHead(head) {
  return typeof head === 'string' && /"(?:method|type)"\s*:\s*"(?:turn\/completed|result)"/.test(head)
}

class DaemonHttpClient {
  constructor({ port, token, hostId = null, serverInstanceId = null, capabilities = [], requestFn = null }) {
    this.port = port
    this.token = token
    this.hostId = hostId
    this.serverInstanceId = serverInstanceId
    this.capabilities = new Set(capabilities)
    this.requestFn = requestFn || http.request
  }

  hasCapability(cap) {
    return this.capabilities.has(cap)
  }

  get supportsSSE() {
    return this.capabilities.has('events.sse') || this.capabilities.has('sse')
  }

  _request(method, endpointPath, { query, body, timeoutMs = 40000, headers = {} } = {}) {
    return new Promise((resolve, reject) => {
      let fullPath = endpointPath.startsWith('/v1/') ? endpointPath : '/v1/' + endpointPath
      if (query && Object.keys(query).length) {
        const qs = new URLSearchParams()
        for (const [k, v] of Object.entries(query)) {
          if (v !== undefined && v !== null) qs.set(k, String(v))
        }
        const s = qs.toString()
        if (s) fullPath += '?' + s
      }
      const payload = body !== undefined && body !== null ? Buffer.from(JSON.stringify(body), 'utf8') : null
      const reqHeaders = {
        Authorization: 'Bearer ' + this.token,
        ...(payload ? { 'Content-Type': 'application/json', 'Content-Length': String(payload.length) } : {}),
        ...headers,
      }
      const req = this.requestFn(
        {
          host: '127.0.0.1',
          port: this.port,
          method,
          path: fullPath,
          headers: reqHeaders,
          timeout: timeoutMs,
        },
        (res) => {
          const chunks = []
          let total = 0
          res.on('data', (chunk) => {
            total += chunk.length
            if (total > 32 * 1024 * 1024) {
              res.destroy()
              reject(Object.assign(Error('远端服务响应过大'), { code: 'disconnected' }))
              return
            }
            chunks.push(chunk)
          })
          res.on('end', () => {
            const raw = Buffer.concat(chunks)
            if (res.statusCode === 401) {
              return reject(Object.assign(Error('服务拒绝了配对凭据。'), { code: 'authRequired', untrusted: true }))
            }
            if (endpointPath === 'agent/install' && res.statusCode === 200) {
              const lines = raw
                .toString('utf8')
                .split(/\r?\n/)
                .filter((l) => l.startsWith('data: '))
              const last = lines.at(-1)
              if (!last) return reject(Object.assign(Error('远端安装未返回结果'), { code: 'service' }))
              try {
                const parsed = JSON.parse(last.slice(6))
                if (parsed.exit_code !== 0) {
                  return reject(Object.assign(Error('远端安装未成功'), { code: 'service', exitCode: parsed.exit_code }))
                }
                return resolve(parsed)
              } catch {
                return reject(Object.assign(Error('远端安装响应无效'), { code: 'service' }))
              }
            }
            let obj
            try {
              obj = JSON.parse(raw.toString('utf8'))
            } catch {
              return reject(Object.assign(Error('远端服务响应无效'), { code: 'disconnected' }))
            }
            if (res.statusCode !== 200) {
              const code = typeof obj?.error === 'string' ? obj.error : 'request_failed'
              return reject(Object.assign(Error(code), { code, statusCode: res.statusCode, serviceError: true }))
            }
            resolve(obj)
          })
          res.on('error', (err) => reject(Object.assign(Error(err.message || '远端连接中断'), { code: 'disconnected' })))
        },
      )
      req.on('timeout', () => {
        req.destroy()
        reject(Object.assign(Error('远端请求超时'), { code: 'disconnected' }))
      })
      req.on('error', (err) => reject(Object.assign(Error(err.message || '远端暂时无法确认'), { code: 'disconnected' })))
      if (payload) req.write(payload)
      req.end()
    })
  }

  async identity(timeoutMs = 10000) {
    const info = await this._request('GET', 'identity', { timeoutMs })
    if (Array.isArray(info.capabilities)) {
      this.capabilities = new Set(info.capabilities)
    }
    if (info.host_id) this.hostId = info.host_id
    if (info.server_instance_id) this.serverInstanceId = info.server_instance_id
    return info
  }

  async status(timeoutMs = 6000) {
    return this._request('GET', 'status', { timeoutMs })
  }

  async doctor(timeoutMs = 20000) {
    return this._request('GET', 'doctor', { timeoutMs })
  }

  async agentLaunch({ agent, cwd, operation_id, peer, model, effort }) {
    const body = { agent, cwd, operation_id }
    if (peer) body.peer = peer
    if (model) body.model = model
    if (effort) body.effort = effort
    return this._request('POST', 'agent/launch', { body })
  }

  async agentSend(sessionId, message) {
    const res = await this._request('POST', 'agent/send', {
      body: { session_id: sessionId, message },
    })
    if (res.queued !== true) {
      throw Object.assign(Error('消息回执暂时无法确认。'), { code: 'disconnected' })
    }
    return res
  }

  async agentStop(sessionId) {
    return this._request('POST', 'agent/stop', { body: { session_id: sessionId } })
  }

  async agentList() {
    const res = await this._request('GET', 'agent/list')
    return Array.isArray(res.sessions) ? res.sessions : []
  }

  async agentModels({ agent, cwd }) {
    return this._request('POST', 'agent/models', { body: { agent, cwd }, timeoutMs: 18000 })
  }

  async agentInstall({ agent, confirmed = true, plan }) {
    return this._request('POST', 'agent/install', {
      body: { agent, confirmed, plan },
      timeoutMs: 600000,
    })
  }

  // Paginated agent events:
  // - direction: 'hydrate' (default limit 75), 'older' (before_seq, limit clamped [1, 200]),
  //   or 'after' (after_seq, limit clamped [1, 200]).
  async agentEvents({
    sessionId,
    direction = 'after',
    afterSeq,
    beforeSeq,
    limit,
    budgetBytes = DEFAULT_BUDGET_BYTES,
  }) {
    if (!['after', 'older', 'hydrate'].includes(direction)) {
      throw Object.assign(Error('invalid_history_request'), { code: 'invalid_history_request' })
    }
    const query = {
      session_id: sessionId,
      direction,
      budget_bytes: String(budgetBytes),
    }
    if (direction === 'hydrate') {
      const lim = limit === undefined ? DEFAULT_HYDRATE_LIMIT : clampPageLimit(limit, DEFAULT_HYDRATE_LIMIT)
      query.limit = String(lim)
    } else if (direction === 'older') {
      if (!Number.isSafeInteger(beforeSeq) || beforeSeq < 1) {
        throw Object.assign(Error('before_seq_required'), { code: 'before_seq_required' })
      }
      query.before_seq = String(beforeSeq)
      query.limit = String(clampPageLimit(limit, DEFAULT_HYDRATE_LIMIT))
    } else {
      query.after_seq = String(Math.max(0, Math.trunc(Number(afterSeq) || 0)))
      query.limit = String(clampPageLimit(limit, MAX_PAGE_LIMIT))
    }
    return this._request('GET', 'agent/events', { query })
  }

  async agentEvent(sessionId, seq) {
    return this._request('GET', 'agent/event', {
      query: { session_id: sessionId, seq: String(seq) },
    })
  }

  async ptyStart({ cwd, operation_id, cols, rows }) {
    return this._request('POST', 'pty/start', { body: { cwd, operation_id, cols, rows } })
  }

  async ptyInput(sessionId, dataBufferOrString) {
    const b64 = Buffer.isBuffer(dataBufferOrString)
      ? dataBufferOrString.toString('base64')
      : Buffer.from(String(dataBufferOrString), 'utf8').toString('base64')
    const res = await this._request('POST', 'pty/input', { body: { session_id: sessionId, data: b64 } })
    if (res.queued !== true) {
      throw Object.assign(Error('终端输入暂时无法确认。'), { code: 'disconnected' })
    }
    return res
  }

  async ptyResize(sessionId, cols, rows) {
    const res = await this._request('POST', 'pty/resize', { body: { session_id: sessionId, cols, rows } })
    if (res.queued !== true) {
      throw Object.assign(Error('终端大小暂时无法确认。'), { code: 'disconnected' })
    }
    return res
  }

  async ptyStop(sessionId) {
    return this._request('POST', 'pty/stop', { body: { session_id: sessionId } })
  }

  async ptyOutput(sessionId, offset = 0) {
    return this._request('GET', 'pty/output', {
      query: { session_id: sessionId, offset: String(Math.max(0, Math.trunc(Number(offset) || 0))) },
    })
  }

  async fsList(remotePath = '~') {
    return this._request('POST', 'fs/list', { body: { path: remotePath } })
  }

  async fsStat(remotePath) {
    return this._request('POST', 'fs/stat', { body: { path: remotePath }, timeoutMs: 15000 })
  }

  async fsReadChunk(remotePath, offset, length) {
    if (!Number.isSafeInteger(offset) || offset < 0 || !Number.isSafeInteger(length) || length < 1 || length > CHUNK_SIZE) {
      throw Object.assign(Error('无效的文件读取范围。'), { code: 'invalid_range' })
    }
    return this._request('POST', 'fs/read_chunk', {
      body: { path: remotePath, offset, length },
      timeoutMs: 20000,
    })
  }

  async fsUploadChunk({ sessionId, uploadId, filename, offset, data, final }) {
    const buf = Buffer.isBuffer(data) ? data : Buffer.from(data)
    if (!Number.isSafeInteger(offset) || offset < 0 || buf.length > CHUNK_SIZE) {
      throw Object.assign(Error('无效的文件上传范围。'), { code: 'invalid_range' })
    }
    return this._request('POST', 'fs/upload_chunk', {
      body: {
        session_id: sessionId,
        upload_id: uploadId,
        filename,
        offset,
        data_b64: buf.toString('base64'),
        final: !!final,
      },
      timeoutMs: 20000,
    })
  }

  // 384 KiB chunked attachment upload scoped to remote session, with
  // offset_mismatch recovery via fs/stat.
  async uploadFile({ sessionId, localPath, filename, uploadId = randomUUID().replaceAll('-', ''), onProgress }) {
    const stat = await fs.promises.stat(localPath)
    if (!stat.isFile() || stat.size < 0) {
      throw Object.assign(Error('远端仅支持上传普通文件。'), { code: 'invalid_file' })
    }
    if (stat.size > MAX_UPLOAD_FILE_BYTES) {
      throw Object.assign(Error('单个附件不能超过 25 MiB。'), { code: 'file_too_large' })
    }
    let safeName = filename || path.basename(localPath)
    if (
      Buffer.byteLength(safeName, 'utf8') > 180 ||
      safeName.includes('\\') ||
      safeName.includes('/') ||
      /[\x00-\x1f\x7f-\x9f]/.test(safeName)
    ) {
      const ext = path
        .extname(safeName)
        .replace(/[^A-Za-z0-9.]/g, '')
        .slice(0, 17)
      safeName = 'attachment' + ext
    }
    const fh = await fs.promises.open(localPath, 'r')
    let offset = 0
    let remotePath = null
    try {
      const buf = Buffer.allocUnsafe(CHUNK_SIZE)
      do {
        const toRead = Math.min(CHUNK_SIZE, stat.size - offset)
        let chunk = Buffer.alloc(0)
        if (toRead > 0) {
          const { bytesRead } = await fh.read(buf, 0, toRead, offset)
          if (bytesRead !== toRead) throw Object.assign(Error('读取本地附件失败。'), { code: 'read_failed' })
          chunk = buf.subarray(0, bytesRead)
        }
        const nextOffset = offset + chunk.length
        const isFinal = nextOffset >= stat.size
        let row
        try {
          row = await this.fsUploadChunk({
            sessionId,
            uploadId,
            filename: safeName,
            offset,
            data: chunk,
            final: isFinal,
          })
        } catch (err) {
          if (err?.code === 'offset_mismatch' && remotePath) {
            const st = await this.fsStat(remotePath)
            if (st.size !== nextOffset) throw Object.assign(Error('远端附件大小不一致。'), { code: 'offset_mismatch' })
            row = { path: remotePath, size: nextOffset, complete: isFinal }
          } else {
            throw err
          }
        }
        if (
          typeof row.path !== 'string' ||
          !row.path.startsWith('/') ||
          (remotePath && remotePath !== row.path) ||
          row.size !== nextOffset ||
          row.complete !== isFinal
        ) {
          throw Object.assign(Error('远端附件回执无效。'), { code: 'invalid_upload_reply' })
        }
        remotePath = row.path
        offset = nextOffset
        onProgress?.({ offset, total: stat.size, path: remotePath })
      } while (offset < stat.size)
      return { path: remotePath, size: stat.size, complete: true, filename: safeName }
    } finally {
      await fh.close().catch(() => {})
    }
  }

  // Real SSE HTTP stream parser with AbortSignal support.
  // Returns { endedNormally, usedSSE: true } or throws { code: 'sse_unsupported' } if
  // the endpoint did not respond with text/event-stream.
  _openSSE(endpointPath, query, { onRow, signal } = {}) {
    return new Promise((resolve, reject) => {
      const qs = new URLSearchParams({ stream: '1' })
      for (const [k, v] of Object.entries(query || {})) {
        if (v !== undefined && v !== null) qs.set(k, String(v))
      }
      const fullPath = (endpointPath.startsWith('/v1/') ? endpointPath : '/v1/' + endpointPath) + '?' + qs.toString()
      let settled = false
      const done = (err, val) => {
        if (settled) return
        settled = true
        if (signal && onAbort) signal.removeEventListener('abort', onAbort)
        if (err) reject(err)
        else resolve(val)
      }
      const req = this.requestFn(
        {
          host: '127.0.0.1',
          port: this.port,
          method: 'GET',
          path: fullPath,
          headers: {
            Authorization: 'Bearer ' + this.token,
            Accept: 'text/event-stream',
          },
        },
        (res) => {
          if (res.statusCode === 401) {
            res.resume()
            return done(Object.assign(Error('服务拒绝了配对凭据。'), { code: 'authRequired', untrusted: true }))
          }
          const ct = String(res.headers['content-type'] || '').toLowerCase()
          if (res.statusCode !== 200 || !ct.includes('text/event-stream')) {
            res.resume()
            return done(Object.assign(Error('SSE unavailable'), { code: 'sse_unsupported', statusCode: res.statusCode }))
          }
          let buffer = ''
          let endedNormally = false
          const decoder = new StringDecoder('utf8')
          const processLine = async (line) => {
            const clean = line.endsWith('\r') ? line.slice(0, -1) : line
            if (!clean || clean.startsWith(':')) return // empty separator or keepalive comment
            if (!clean.startsWith('data: ')) return
            let row
            try {
              row = JSON.parse(clean.slice(6))
            } catch {
              throw Object.assign(Error('远端事件格式无效。'), { code: 'service' })
            }
            if (row.journal_gap === true || (row.verdict !== 'live' && row.has_more !== true)) {
              endedNormally = true
            }
            await onRow(row)
          }
          let chain = Promise.resolve()
          res.on('data', (chunk) => {
            if (settled) return
            buffer += decoder.write(chunk)
            if (buffer.length > 16 * 1024 * 1024) {
              res.destroy()
              return done(Object.assign(Error('SSE buffer overflow'), { code: 'disconnected' }))
            }
            let nl
            while ((nl = buffer.indexOf('\n')) >= 0) {
              const line = buffer.slice(0, nl)
              buffer = buffer.slice(nl + 1)
              chain = chain.then(() => (settled ? undefined : processLine(line)))
              chain.catch((err) => {
                res.destroy()
                done(err)
              })
            }
          })
          res.on('end', () => {
            const tail = buffer + decoder.end()
            if (tail.trim()) {
              chain = chain.then(() => (settled ? undefined : processLine(tail)))
            }
            chain.then(
              () => {
                if (signal?.aborted) return done(null, { endedNormally: true, usedSSE: true })
                if (!endedNormally) {
                  return done(Object.assign(Error('远端事件流已中断。'), { code: 'disconnected' }))
                }
                done(null, { endedNormally: true, usedSSE: true })
              },
              (err) => done(err),
            )
          })
          res.on('error', (err) => {
            if (signal?.aborted) return done(null, { endedNormally: true, usedSSE: true })
            done(Object.assign(Error(err.message || '远端事件流已中断。'), { code: 'disconnected' }))
          })
        },
      )
      const onAbort = () => {
        req.destroy()
        done(null, { endedNormally: true, usedSSE: true, aborted: true })
      }
      if (signal) {
        if (signal.aborted) return onAbort()
        signal.addEventListener('abort', onAbort, { once: true })
      }
      req.on('error', (err) => {
        if (signal?.aborted) return done(null, { endedNormally: true, usedSSE: true, aborted: true })
        done(Object.assign(Error(err.message || '远端事件流已中断。'), { code: 'disconnected' }))
      })
      req.end()
    })
  }

  // Stream agent events with real SSE + automatic 250ms polling fallback +
  // automatic tail re-hydration on journal_gap (never fatal abort on gap!) +
  // lazy >96 KiB truncated event expansion for completion envelopes.
  async followAgentEvents({
    sessionId,
    afterSeq = 0,
    onEvent,
    onPage,
    onRehydrate,
    signal,
    pollIntervalMs = DEFAULT_POLL_MS,
    maxGapRehydrates = 10,
  }) {
    let cursor = Math.max(0, Math.trunc(Number(afterSeq) || 0))
    let usePolling = !this.supportsSSE
    let gapCount = 0
    let modeUsed = usePolling ? 'poll' : 'sse'

    const handleRowList = async (page) => {
      if (page.session_id && page.session_id !== sessionId) {
        throw Object.assign(Error('会话身份无法确认。'), { code: 'disconnected' })
      }
      const events = Array.isArray(page.events) ? page.events : []
      const hasDiscontinuity = events.some((ev, idx) => ev.seq !== cursor + 1 + idx)
      if (page.journal_gap === true || hasDiscontinuity) {
        return { gap: true }
      }
      for (const row of events) {
        if (signal?.aborted) return { aborted: true }
        let delivered = row
        if (row.truncated === true) {
          const head = row.event?.head || ''
          // Preserve >96 KiB non-completion payloads as lazy stubs, but auto-fetch
          // completion envelopes so RPC turns always settle cleanly.
          if (isTruncatedCompletionHead(head)) {
            const full = await this.agentEvent(sessionId, row.seq)
            if (full && full.seq === row.seq && full.event) {
              delivered = { seq: row.seq, event: full.event, expanded: true, full_bytes: full.full_bytes }
            }
          }
        }
        cursor = row.seq
        if (onEvent) await onEvent(delivered, page)
      }
      if (onPage) await onPage(page)
      const finished = page.verdict !== 'live' && page.has_more !== true
      return { gap: false, finished }
    }

    const performRehydrate = async () => {
      if (++gapCount > maxGapRehydrates) {
        throw Object.assign(Error('journal_gap re-hydration limit exceeded'), { code: 'disconnected' })
      }
      const hydrated = await this.agentEvents({
        sessionId,
        direction: 'hydrate',
        limit: DEFAULT_HYDRATE_LIMIT,
        budgetBytes: DEFAULT_BUDGET_BYTES,
      })
      const rows = Array.isArray(hydrated.events) ? hydrated.events : []
      cursor = Number.isSafeInteger(hydrated.latest_seq)
        ? hydrated.latest_seq
        : rows.length
          ? rows[rows.length - 1].seq
          : cursor
      if (onRehydrate) await onRehydrate(hydrated)
      return {
        finished: hydrated.verdict !== 'live' && hydrated.has_more !== true,
        hydrated,
      }
    }

    while (!signal?.aborted) {
      let needsRehydrate = false
      let finished = false
      if (!usePolling) {
        modeUsed = 'sse'
        try {
          await this._openSSE(
            'agent/events',
            { session_id: sessionId, after_seq: String(cursor) },
            {
              signal,
              onRow: async (page) => {
                const outcome = await handleRowList(page)
                if (outcome.gap) needsRehydrate = true
                if (outcome.finished) finished = true
              },
            },
          )
        } catch (err) {
          if (err?.code === 'sse_unsupported') {
            usePolling = true
            modeUsed = 'poll'
            continue
          }
          throw err
        }
      } else {
        modeUsed = 'poll'
        while (!signal?.aborted) {
          const page = await this.agentEvents({
            sessionId,
            direction: 'after',
            afterSeq: cursor,
            limit: DEFAULT_HYDRATE_LIMIT,
            budgetBytes: DEFAULT_BUDGET_BYTES,
          })
          const outcome = await handleRowList(page)
          if (outcome.gap) {
            needsRehydrate = true
            break
          }
          if (outcome.finished) {
            finished = true
            break
          }
          if (!page.has_more) {
            await new Promise((resolve) => {
              const timer = setTimeout(resolve, pollIntervalMs)
              if (signal) {
                const onAbort = () => {
                  clearTimeout(timer)
                  resolve()
                }
                signal.addEventListener('abort', onAbort, { once: true })
              }
            })
          }
        }
      }

      if (needsRehydrate && !signal?.aborted) {
        const res = await performRehydrate()
        if (res.finished) return { cursor, mode: modeUsed, rehydrations: gapCount }
        continue
      }
      if (finished || signal?.aborted) {
        return { cursor, mode: modeUsed, rehydrations: gapCount }
      }
    }
    return { cursor, mode: modeUsed, rehydrations: gapCount }
  }

  // Stream PTY output with real SSE + automatic 250ms polling fallback.
  async followPtyOutput({ sessionId, offset = 0, onChunk, signal, pollIntervalMs = DEFAULT_POLL_MS }) {
    let curOffset = Math.max(0, Math.trunc(Number(offset) || 0))
    let usePolling = !this.supportsSSE
    let modeUsed = usePolling ? 'poll' : 'sse'

    const handlePage = async (row) => {
      if (row.session_id && row.session_id !== sessionId) {
        throw Object.assign(Error('远端终端会话身份不匹配。'), { code: 'disconnected' })
      }
      if (typeof row.next_offset === 'number') curOffset = row.next_offset
      if (onChunk) await onChunk(row)
      return row.verdict !== 'live'
    }

    while (!signal?.aborted) {
      if (!usePolling) {
        modeUsed = 'sse'
        let finished = false
        try {
          await this._openSSE(
            'pty/output',
            { session_id: sessionId, offset: String(curOffset) },
            {
              signal,
              onRow: async (row) => {
                if (await handlePage(row)) finished = true
              },
            },
          )
          if (finished || signal?.aborted) return { offset: curOffset, mode: modeUsed }
        } catch (err) {
          if (err?.code === 'sse_unsupported') {
            usePolling = true
            modeUsed = 'poll'
            continue
          }
          throw err
        }
      } else {
        modeUsed = 'poll'
        while (!signal?.aborted) {
          const row = await this.ptyOutput(sessionId, curOffset)
          const finished = await handlePage(row)
          if (finished) return { offset: curOffset, mode: modeUsed }
          await new Promise((resolve) => {
            const timer = setTimeout(resolve, pollIntervalMs)
            if (signal) {
              const onAbort = () => {
                clearTimeout(timer)
                resolve()
              }
              signal.addEventListener('abort', onAbort, { once: true })
            }
          })
        }
      }
    }
    return { offset: curOffset, mode: modeUsed }
  }
}

// ─── Per-Member Reverse Tunnel + peer_mcp.py Loopback Bridge ─────────────────

const PEER_ALLOWED_TOOLS = new Set([
  'jarvis_team',
  'doc_list',
  'doc_read',
  'doc_update',
  'doc_ack',
  'board_read',
  'board_post',
])

class RemoteMemberPeerBridge {
  constructor({ host, hostKey, memberId, groupId, sessionId, onPeerCall, spawnFn = spawn, reverseForwarder = null }) {
    this.host = normalizeHostProfile(host)
    this.hostKey = hostKey
    this.memberId = memberId
    this.groupId = groupId
    this.sessionId = sessionId
    this.onPeerCall = onPeerCall
    this.spawnFn = spawnFn
    this.reverseForwarder = reverseForwarder
    this.token = randomBytes(32).toString('hex')
    this.server = null
    this.localPort = 0
    this.remotePort = 0
    this.reverseProc = null
    this.rebindCount = 0
    this.closed = false
  }

  async start() {
    if (this.closed) throw Error('Peer bridge already closed')
    if (!this.server) {
      await this._startLocalServer()
    }
    await this.bindReverseTunnel()
    return this.descriptor()
  }

  descriptor() {
    return {
      bridge_url: `http://127.0.0.1:${this.remotePort}/peer`,
      token: this.token,
      group_id: this.groupId,
      jarvis_session_id: this.sessionId,
    }
  }

  async _startLocalServer() {
    const server = http.createServer((req, res) => {
      this._handlePeerHttp(req, res).catch(() => {
        if (!res.headersSent) {
          res.writeHead(403, { 'Content-Length': '0', Connection: 'close' })
          res.end()
        }
      })
    })
    server.keepAliveTimeout = 0
    server.headersTimeout = 10000
    await new Promise((resolve, reject) => {
      server.once('error', reject)
      server.listen({ host: '127.0.0.1', port: 0, exclusive: true }, () => {
        const addr = server.address()
        this.localPort = addr && typeof addr === 'object' ? addr.port : 0
        this.server = server
        resolve()
      })
    })
  }

  async _handlePeerHttp(req, res) {
    const remote = req.socket?.remoteAddress
    if (remote && remote !== '127.0.0.1' && remote !== '::ffff:127.0.0.1' && remote !== '::1') {
      req.socket.destroy()
      return
    }
    if (
      req.method !== 'POST' ||
      req.url !== '/peer' ||
      req.headers.origin !== undefined ||
      req.headers['transfer-encoding'] !== undefined
    ) {
      res.writeHead(403, { 'Content-Length': '0', Connection: 'close' })
      res.end()
      return
    }
    const auth = String(req.headers.authorization || '')
    const expected = 'Bearer ' + this.token
    const aBuf = Buffer.from(auth, 'utf8')
    const bBuf = Buffer.from(expected, 'utf8')
    if (aBuf.length !== bBuf.length || !timingSafeEqual(aBuf, bBuf)) {
      res.writeHead(401, { 'Content-Length': '0', Connection: 'close' })
      res.end()
      return
    }
    const chunks = []
    let len = 0
    for await (const chunk of req) {
      len += chunk.length
      if (len > 1048576) {
        req.socket.destroy()
        return
      }
      chunks.push(chunk)
    }
    let packet
    try {
      packet = JSON.parse(Buffer.concat(chunks).toString('utf8'))
    } catch {
      res.writeHead(400, { 'Content-Length': '0', Connection: 'close' })
      res.end()
      return
    }
    if (
      !packet ||
      typeof packet !== 'object' ||
      packet.group_id !== this.groupId ||
      packet.jarvis_session_id !== this.sessionId ||
      !PEER_ALLOWED_TOOLS.has(packet.tool) ||
      !packet.arguments ||
      typeof packet.arguments !== 'object' ||
      Array.isArray(packet.arguments)
    ) {
      res.writeHead(403, { 'Content-Length': '0', Connection: 'close' })
      res.end()
      return
    }
    const output = await this.onPeerCall(packet.tool, packet.arguments, {
      groupId: this.groupId,
      sessionId: this.sessionId,
      memberId: this.memberId,
    })
    const payload = Buffer.from(JSON.stringify(typeof output === 'string' ? { result: output } : output ?? {}), 'utf8')
    res.writeHead(200, {
      'Content-Type': 'application/json',
      'Content-Length': String(payload.length),
      Connection: 'close',
    })
    res.end(payload)
  }

  async bindReverseTunnel() {
    if (this.closed) return
    this._stopReverseProc()
    if (typeof this.reverseForwarder === 'function') {
      const bound = await this.reverseForwarder({
        host: this.host,
        localPort: this.localPort,
        remotePort: this.remotePort,
      })
      if (!bound || !Number.isInteger(bound.remotePort) || bound.remotePort < 1 || bound.remotePort > 65535) {
        throw Error('无法建立协作反向隧道。')
      }
      this.remotePort = bound.remotePort
      this.reverseProc = bound.close ? { kill: bound.close, _custom: true } : null
      this.rebindCount++
      return this.remotePort
    }
    // Allocate ephemeral remote port (0) on first bind, then rebind the EXACT
    // same remotePort on reconnect so running peer_mcp.py seamlessly resumes!
    const requestedRemote = this.remotePort || 0
    const cmd = buildSshTunnelArgs(this.host, {
      reverseForward: { remotePort: requestedRemote, localPort: this.localPort },
      verbose: requestedRemote === 0,
    })
    const child = this.spawnFn(cmd.file, cmd.args, {
      stdio: ['ignore', 'pipe', 'pipe'],
      windowsHide: true,
      shell: false,
      env: agentEnvironment('ssh', false),
    })
    this.reverseProc = child
    if (requestedRemote > 0) {
      // Wait briefly to confirm SSH didn't fail ExitOnForwardFailure immediately.
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          child.off('exit', onExit)
          child.off('error', onError)
          resolve()
        }, 300)
        const onExit = (code) => {
          clearTimeout(timer)
          reject(Error('协作反向隧道启动失败 (' + code + ')'))
        }
        const onError = (err) => {
          clearTimeout(timer)
          reject(err)
        }
        child.once('exit', onExit)
        child.once('error', onError)
      })
      this.rebindCount++
      return this.remotePort
    }
    // Parse OpenSSH's "Allocated port <N> for remote forward to ..." line from stderr
    const port = await new Promise((resolve, reject) => {
      let buf = ''
      const timer = setTimeout(() => {
        killProcessTree(child)
        reject(Error('建立协作反向隧道超时。'))
      }, 15000)
      const finish = (err, val) => {
        clearTimeout(timer)
        child.stderr?.off('data', onData)
        child.off('exit', onExit)
        child.off('error', onError)
        if (err) reject(err)
        else resolve(val)
      }
      const onData = (chunk) => {
        buf += chunk.toString('utf8')
        const m = buf.match(/Allocated port (\d+) for remote forward/i)
        if (m) {
          const parsed = Number(m[1])
          if (parsed >= 1 && parsed <= 65535) finish(null, parsed)
        }
      }
      const onExit = (code) => finish(Error('协作反向隧道未能启动 (' + code + ')'))
      const onError = (err) => finish(err)
      child.stderr?.on('data', onData)
      child.once('exit', onExit)
      child.once('error', onError)
    })
    this.remotePort = port
    this.rebindCount++
    return this.remotePort
  }

  _stopReverseProc() {
    const proc = this.reverseProc
    this.reverseProc = null
    if (!proc) return
    if (proc._custom) {
      try {
        proc.kill()
      } catch {}
    } else {
      killProcessTree(proc, this.spawnFn)
    }
  }

  close() {
    if (this.closed) return
    this.closed = true
    this._stopReverseProc()
    if (this.server) {
      try {
        this.server.close()
      } catch {}
      this.server = null
    }
  }
}

// ─── QA Fixture Transport ────────────────────────────────────────────────────

function testTransport(pool, key, config) {
  if (config.install && !pool.has(key))
    pool.set(key, {
      hostId: randomUUID().replaceAll('-', ''),
      serverInstanceId: randomUUID().replaceAll('-', ''),
      sessions: new Map(),
    })
  const host = pool.get(key)
  let closed = false
  const ready = (async () => {
    verify(host, 'missing')
    return {
      hostId: host.hostId,
      serverInstanceId: host.serverInstanceId,
      version: 'QA',
      capabilities: [
        'agent',
        'pty',
        'peer',
        'fs',
        'sse',
        'fs.chunk',
        'fs.upload',
        'media.range',
        'agent.history.v1',
        'agent.models.v1',
        'events.sse',
      ],
      status: config.install ? 'activated' : 'connected',
      live: [...host.sessions.values()].filter((s) => !s.done).length,
      liveAgents: 0,
    }
  })()
  return {
    ready,
    close() {
      closed = true
    },
    async call(method, p) {
      verify(!closed, 'closed')
      let session =
        host.sessions.get(p.operation_id) ||
        [...host.sessions.values()].find((s) => s.session_id === p.session_id)
      if (!session && method === 'start') {
        session = {
          session_id: randomUUID().replaceAll('-', ''),
          operation_id: p.operation_id,
          text: 'Jarvis remote QA terminal\r\n> ',
          done: false,
        }
        host.sessions.set(p.operation_id, session)
      }
      verify(session, 'session')
      const result = {
        operation_id: session.operation_id,
        session_id: session.session_id,
        verdict: session.done ? 'exited' : 'live',
      }
      if (method === 'output') {
        const all = Buffer.from(session.text)
        return {
          ...result,
          offset: p.offset,
          next_offset: all.length,
          truncated: false,
          data: all.subarray(p.offset).toString('base64'),
          exit_code: session.done ? 0 : null,
        }
      }
      if (method === 'input') {
        const data = Buffer.from(p.data, 'base64').toString()
        session.text += data.replaceAll('\r', '\r\n> ')
      }
      if (method === 'stop') session.done = true
      return { ...result, queued: true }
    },
  }
}

// ─── Main Remote Runtime Factory ─────────────────────────────────────────────

function createRemoteRuntime({
  store,
  service,
  sandbox = false,
  emit = () => {},
  launch,
  daemonFactory = null,
  reverseForwarder = null,
  sleepFn = (ms) => new Promise((r) => setTimeout(r, ms)),
  nowFn = () => Date.now(),
  statusProbeSeconds = SshReconnectLadder.statusProbeSeconds,
}) {
  const active = new Map(), // terminal id -> rec
    pool = new Map(), // QA fixture pool
    admin = new Map(),
    locks = new Set(),
    tunnels = new Map(), // hostKey -> { client, proc, localPort, remotePort, host, hostId, serverInstanceId, capabilities }
    opening = new Map(), // hostKey -> Promise<tunnel> (in-flight connect deduplication!)
    retries = new Map(), // hostKey -> timer
    monitors = new Map(), // hostKey -> { stopped, timer, step, lastTickAt }
    runtimeStates = new Map(), // hostKey -> runtime state object
    peerBridges = new Map(), // memberId -> RemoteMemberPeerBridge
    waking = new Set()
  let disposed = false

  function hostMetaKey(host) {
    return host.id ? 'remote.host.id.' + host.id : 'remote.host.' + digest(canonicalHost(host))
  }

  function meta(value) {
    const host = savedHost(store, value)
    const key = hostMetaKey(host)
    let data = store.get(key, null)
    // Seamless migration lookup from legacy canonicalHost digest key
    if (!data && host.id) {
      const legacyKey = 'remote.host.' + digest(canonicalHost(host))
      const legacy = store.get(legacyKey, null)
      if (legacy) {
        data = legacy
        store.put(key, legacy)
      }
    }
    return { host, key, data: data || { enabled: false } }
  }

  function defaultRuntimeState(m) {
    return {
      hostKey: m.key,
      hostId: m.host.id || m.key,
      phase: m.data.enabled ? 'idle' : 'idle',
      attempt: 0,
      consecutiveFailures: 0,
      nextRetryAt: null,
      downSince: null,
      lastConnectedAt: null,
      connectingSlow: false,
      message: '',
      capabilities: [],
      deferredUpgrade: false,
      serverInstanceId: m.data.serverInstanceId || null,
      version: m.data.version || '',
      fingerprint: m.host.trustedFingerprint || m.host.fingerprint || m.data.fingerprint || '',
      agents: m.data.agents || {},
      enabled: !!m.data.enabled,
      simulated: sandbox,
    }
  }

  function getRuntimeState(m) {
    if (!runtimeStates.has(m.key)) {
      runtimeStates.set(m.key, defaultRuntimeState(m))
    }
    return runtimeStates.get(m.key)
  }

  function updateRuntimeState(m, patch) {
    const current = getRuntimeState(m)
    const next = {
      ...current,
      ...patch,
      enabled: m.data.enabled ?? current.enabled,
      version: patch.version !== undefined ? patch.version : m.data.version || current.version,
      simulated: sandbox,
    }
    runtimeStates.set(m.key, next)
    if (!disposed) {
      try {
        emit('remote.state', {
          hostKey: m.key,
          hostId: m.host.id || null,
          host: m.host,
          ...next,
        })
      } catch {}
    }
    return next
  }

  function state(m) {
    const rt = getRuntimeState(m)
    return {
      enabled: !!m.data.enabled,
      version: m.data.version || '',
      simulated: sandbox,
      phase: rt.phase,
      attempt: rt.attempt,
      consecutiveFailures: rt.consecutiveFailures,
      nextRetryAt: rt.nextRetryAt,
      downSince: rt.downSince,
      lastConnectedAt: rt.lastConnectedAt,
      connectingSlow: rt.connectingSlow,
      message: rt.message,
      capabilities: rt.capabilities,
      deferredUpgrade: rt.deferredUpgrade,
      fingerprint: rt.fingerprint || m.host.trustedFingerprint || m.data.fingerprint || '',
      agents: rt.agents || m.data.agents || {},
      serverInstanceId: rt.serverInstanceId || m.data.serverInstanceId || null,
    }
  }

  function channel(m, install = false) {
    const opts = { hostId: m.data.hostId || null, install, service }
    return sandbox ? testTransport(pool, m.key, opts) : openTransport(m.host, opts, launch)
  }

  function checkPin(m, r) {
    verify(
      !disposed &&
        r &&
        /^[a-f0-9]{32}$/.test(r.hostId) &&
        typeof r.version === 'string' &&
        r.version.length <= 64,
      'identity',
    )
    verify(!m.data.hostId || m.data.hostId === r.hostId, 'identity')
    savedHost(store, m.host)
  }

  function clearRetryTimer(hostKey) {
    const timer = retries.get(hostKey)
    if (timer) {
      clearTimeout(timer)
      retries.delete(hostKey)
    }
  }

  function stopTunnelMonitor(hostKey) {
    const mon = monitors.get(hostKey)
    if (!mon) return
    monitors.delete(hostKey)
    mon.stopped = true
    clearTimeout(mon.timer)
  }

  function startTunnelMonitor(m, tunnel) {
    stopTunnelMonitor(m.key)
    if (disposed || sandbox || !Array.isArray(statusProbeSeconds) || !statusProbeSeconds.length) return
    const mon = {
      stopped: false,
      timer: null,
      step: 0,
      lastTickAt: nowFn(),
    }
    monitors.set(m.key, mon)
    const scheduleNext = () => {
      if (mon.stopped || disposed || tunnels.get(m.key) !== tunnel || tunnel.closed) {
        stopTunnelMonitor(m.key)
        return
      }
      const delaySec = statusProbeSeconds[Math.min(mon.step, statusProbeSeconds.length - 1)]
      mon.lastTickAt = nowFn()
      mon.timer = setTimeout(async () => {
        if (mon.stopped || disposed || tunnels.get(m.key) !== tunnel || tunnel.closed) return
        const elapsedSec = (nowFn() - mon.lastTickAt) / 1000
        if (SshReconnectLadder.isClockJump(elapsedSec, delaySec)) {
          mon.step = 0
          wakeRemote().catch(() => {})
          scheduleNext()
          return
        }
        if (waking.has(m.key)) {
          scheduleNext()
          return
        }
        try {
          const supportsStatus =
            tunnel.client.hasCapability('status') || tunnel.client.hasCapability('agent.history.v1')
          const row = supportsStatus ? await tunnel.client.status(6000) : await tunnel.client.identity(6000)
          if (
            (tunnel.serverInstanceId && row.server_instance_id !== tunnel.serverInstanceId) ||
            (tunnel.hostId && row.host_id !== tunnel.hostId)
          ) {
            recordFailure(m, Object.assign(Error('服务身份不匹配 (identity_mismatch)'), { code: 'serverReplaced' }))
            return
          }
          if (supportsStatus && row.verdict !== 'ok') {
            throw Object.assign(Error('远端状态暂时无法确认。'), { code: 'disconnected' })
          }
          mon.step = Math.min(mon.step + 1, statusProbeSeconds.length - 1)
          scheduleNext()
        } catch (err) {
          if (mon.stopped || disposed || tunnels.get(m.key) !== tunnel) return
          recordFailure(m, err)
        }
      }, Math.max(10, Math.round(delaySec * 1000)))
      mon.timer.unref?.()
    }
    scheduleNext()
  }

  function closeTunnel(hostKey) {
    stopTunnelMonitor(hostKey)
    const existing = tunnels.get(hostKey)
    if (!existing) return
    tunnels.delete(hostKey)
    if (existing.proc) killProcessTree(existing.proc, launch || spawn)
    if (existing.close) {
      try {
        existing.close()
      } catch {}
    }
  }

  async function rebindPeerBridgesForHost(hostKey) {
    const bound = []
    for (const bridge of peerBridges.values()) {
      if (bridge.hostKey === hostKey && !bridge.closed) {
        try {
          await bridge.bindReverseTunnel()
          bound.push(bridge.memberId)
        } catch {}
      }
    }
    return bound
  }

  function scheduleReconnect(m, { idle = false } = {}) {
    if (disposed || retries.has(m.key) || opening.has(m.key)) return null
    const rt = getRuntimeState(m)
    if (!SshReconnectLadder.isRetryable(rt.phase)) return null
    if (SshReconnectLadder.shouldGiveUp(rt.attempt)) {
      updateRuntimeState(m, {
        phase: 'failed',
        nextRetryAt: null,
        message: `已尝试重连 ${rt.attempt} 次，请检查网络后重新连接。` + (rt.message ? ' ' + rt.message : ''),
      })
      return null
    }
    const delaySec = SshReconnectLadder.delay(rt.attempt, { idle })
    const nextAttempt = rt.attempt + 1
    const nextRetryAt = nowFn() + Math.round(delaySec * 1000)
    updateRuntimeState(m, {
      phase: 'reconnecting',
      attempt: nextAttempt,
      nextRetryAt,
    })
    const timer = setTimeout(async () => {
      retries.delete(m.key)
      if (disposed) return
      try {
        await openDaemonTunnel(m.host, { deployIfMissing: false })
      } catch {
        // openDaemonTunnel records the failure and schedules the next ladder step.
      }
    }, Math.round(delaySec * 1000))
    timer.unref?.()
    retries.set(m.key, timer)
    return { attempt: nextAttempt, delaySec, nextRetryAt }
  }

  function recordFailure(m, error) {
    const now = nowFn()
    const rt = getRuntimeState(m)
    let attempt = rt.attempt
    if (rt.phase === 'connected' && rt.lastConnectedAt && now - rt.lastConnectedAt >= SshReconnectLadder.stableConnectionSeconds * 1000) {
      attempt = 0
    }
    const phase =
      error?.code === 'authRequired'
        ? 'authRequired'
        : error?.code === 'hostKeyChanged'
          ? 'hostKeyChanged'
          : error?.code === 'serverReplaced'
            ? 'serverReplaced'
            : SshReconnectLadder.classifyError(error?.message || String(error))
    closeTunnel(m.key)
    clearRetryTimer(m.key)
    const updated = updateRuntimeState(m, {
      phase,
      attempt,
      consecutiveFailures: (rt.consecutiveFailures || 0) + 1,
      downSince: rt.downSince ?? now,
      connectingSlow: false,
      nextRetryAt: null,
      message: String(error?.message || error || ''),
      capabilities: [],
    })
    if (phase === 'reconnecting') {
      const hasLiveWork = [...active.values()].some((r) => r.m.key === m.key) || [...peerBridges.values()].some((b) => b.hostKey === m.key && !b.closed)
      scheduleReconnect(m, { idle: !hasLiveWork })
    }
    return updated
  }

  // Open or reuse HTTP/SSE tunnel to jarvis_remote_daemon.py with in-flight deduplication per host.
  async function openDaemonTunnel(hostValue, { deployIfMissing = true, forceReconnect = false } = {}) {
    verify(!disposed, 'closed')
    const m = meta(hostValue)
    if (!forceReconnect) {
      const existing = tunnels.get(m.key)
      if (existing && !existing.closed) return existing
    } else {
      closeTunnel(m.key)
    }
    // In-flight connect deduplication per host!
    if (opening.has(m.key)) return opening.get(m.key)

    const rt = getRuntimeState(m)
    const recovering = rt.downSince !== null
    clearRetryTimer(m.key)
    updateRuntimeState(m, {
      phase: rt.phase === 'reconnecting' ? 'reconnecting' : 'connecting',
      nextRetryAt: null,
      message: '',
    })

    const slowTimer = setTimeout(() => {
      const cur = getRuntimeState(m)
      if (cur.phase === 'connecting' || cur.phase === 'reconnecting') {
        updateRuntimeState(m, { connectingSlow: true })
      }
    }, SshReconnectLadder.uiSlowConnectSeconds * 1000)
    slowTimer.unref?.()

    const connectPromise = (async () => {
      try {
        let tunnel
        if (typeof daemonFactory === 'function') {
          tunnel = await daemonFactory(m.host, {
            hostId: m.data.hostId || null,
            deployIfMissing,
            hostKey: m.key,
          })
        } else {
          // Real SSH -L tunnel flow with automatic stale daemon.json self-healing:
          // 1. Read or deploy daemon descriptor via SSH (checking pinned host_id).
          const dialDescriptor = async (descriptor) => {
            verify(
              descriptor &&
                Number.isInteger(descriptor.port) &&
                descriptor.port >= 1 &&
                descriptor.port <= 65535 &&
                typeof descriptor.auth_token === 'string' &&
                descriptor.auth_token.length >= 24 &&
                typeof descriptor.server_instance_id === 'string' &&
                typeof descriptor.host_id === 'string',
              'identity',
            )
            if (m.data.hostId && m.data.hostId !== descriptor.host_id) {
              throw Object.assign(Error('远端服务身份已更换 (host_identity_changed)'), { code: 'serverReplaced' })
            }
            const localPort = await freeLoopbackPort()
            const cmd = buildSshTunnelArgs(m.host, {
              localPort,
              remotePort: descriptor.port,
            })
            const proc = (launch || spawn)(cmd.file, cmd.args, {
              stdio: ['ignore', 'ignore', 'pipe'],
              windowsHide: true,
              shell: false,
              env: agentEnvironment('ssh', false),
            })
            let stderr = ''
            proc.stderr?.on('data', (d) => {
              stderr = (stderr + d.toString('utf8')).slice(-2048)
            })
            const client = new DaemonHttpClient({
              port: localPort,
              token: descriptor.auth_token,
              hostId: descriptor.host_id,
              serverInstanceId: descriptor.server_instance_id,
            })
            const probeWindowMs = descriptor._fromCache
              ? Math.min(8000, SshReconnectLadder.connectTimeoutSeconds * 1000)
              : SshReconnectLadder.connectTimeoutSeconds * 1000
            const deadline = Date.now() + probeWindowMs
            let identityInfo = null
            let lastErr = null
            while (Date.now() < deadline) {
              if (proc.exitCode !== null) {
                throw Object.assign(Error(stderr ? briefError(stderr) : 'SSH 隧道启动失败'), {
                  code: SshReconnectLadder.classifyError(stderr),
                })
              }
              try {
                identityInfo = await client.identity(4000)
                break
              } catch (e) {
                lastErr = e
                if (e?.code === 'authRequired') {
                  killProcessTree(proc, launch || spawn)
                  throw e
                }
                await sleepFn(120)
              }
            }
            if (!identityInfo) {
              killProcessTree(proc, launch || spawn)
              throw Object.assign(lastErr || Error('SSH 隧道连接超时'), { staleCandidate: true })
            }
            if (
              identityInfo.server_instance_id !== descriptor.server_instance_id ||
              identityInfo.host_id !== descriptor.host_id ||
              identityInfo.pid !== descriptor.pid
            ) {
              killProcessTree(proc, launch || spawn)
              throw Object.assign(Error('隧道对端与服务身份不匹配 (identity_mismatch)'), { code: 'serverReplaced' })
            }
            const opened = {
              client,
              proc,
              localPort,
              remotePort: descriptor.port,
              hostId: identityInfo.host_id,
              serverInstanceId: identityInfo.server_instance_id,
              version: identityInfo.version || descriptor.version || '',
              capabilities: Array.from(client.capabilities),
              deferredUpgrade: descriptor.status === 'deferred',
              closed: false,
            }
            proc.once('close', () => {
              if (tunnels.get(m.key) === opened) {
                opened.closed = true
                stopTunnelMonitor(m.key)
                if (!waking.has(m.key) && !disposed) {
                  recordFailure(m, Error('SSH 已断开。'))
                }
              }
            })
            return opened
          }

          let descriptor = await fetchOrDeployDescriptor(m, { deployIfMissing })
          try {
            tunnel = await dialDescriptor(descriptor)
          } catch (err) {
            const cls = err?.code || SshReconnectLadder.classifyError(err?.message)
            const canSelfHeal =
              descriptor?._fromCache &&
              SshReconnectLadder.isRetryable(cls) &&
              (err?.staleCandidate || /ECONNREFUSED|ECONNRESET|timeout|超时|disconnected/i.test(String(err?.message || '')))
            if (!canSelfHeal) throw err
            // Stale daemon.json (e.g. server rebooted or daemon exited): self-heal via deploy.py!
            descriptor = await fetchOrDeployDescriptor(m, { deployIfMissing: true, forceDeploy: true })
            tunnel = await dialDescriptor(descriptor)
          }
        }

        // Negotiate identity/capabilities if factory returned a raw client
        if (tunnel.client && (!tunnel.capabilities || !tunnel.capabilities.length)) {
          const id = await tunnel.client.identity(10000)
          tunnel.hostId = id.host_id
          tunnel.serverInstanceId = id.server_instance_id
          tunnel.version = id.version || tunnel.version || ''
          tunnel.capabilities = Array.isArray(id.capabilities) ? id.capabilities : []
        }

        tunnels.set(m.key, tunnel)
        const saved = {
          ...m.data,
          hostId: tunnel.hostId || m.data.hostId,
          serverInstanceId: tunnel.serverInstanceId || m.data.serverInstanceId,
          version: tunnel.version || m.data.version || '',
          enabled: true,
        }
        store.put(m.key, saved)
        m.data = saved

        updateRuntimeState(m, {
          phase: 'connected',
          attempt: 0,
          consecutiveFailures: 0,
          downSince: null,
          connectingSlow: false,
          nextRetryAt: null,
          lastConnectedAt: nowFn(),
          message: '',
          capabilities: tunnel.capabilities || [],
          deferredUpgrade: !!tunnel.deferredUpgrade,
          serverInstanceId: tunnel.serverInstanceId || null,
          version: tunnel.version || '',
        })
        startTunnelMonitor(m, tunnel)

        // Rebind any active per-member reverse SSH tunnels after reconnect!
        if (recovering || peerBridges.size > 0) {
          await rebindPeerBridgesForHost(m.key)
        }
        return tunnel
      } catch (err) {
        recordFailure(m, err)
        throw err
      } finally {
        clearTimeout(slowTimer)
        if (opening.get(m.key) === connectPromise) opening.delete(m.key)
      }
    })()

    opening.set(m.key, connectPromise)
    return connectPromise
  }

  async function fetchOrDeployDescriptor(m, { deployIfMissing = true, forceDeploy = false } = {}) {
    const readCmd = 'cat "$HOME/.jarvis-remote/state/daemon.json"'
    const runSsh = (remoteCommand, stdinData = null, timeoutMs = 30000) =>
      new Promise((resolve, reject) => {
        const cmd = buildSshTunnelArgs(m.host, { command: remoteCommand })
        const child = (launch || spawn)(cmd.file, cmd.args, {
          stdio: ['pipe', 'pipe', 'pipe'],
          windowsHide: true,
          shell: false,
          env: agentEnvironment('ssh', false),
        })
        let out = ''
        let err = ''
        const timer = setTimeout(() => {
          killProcessTree(child, launch || spawn)
          reject(Error('SSH 命令超时'))
        }, timeoutMs)
        child.stdout.on('data', (d) => {
          out += d.toString('utf8')
        })
        child.stderr.on('data', (d) => {
          err += d.toString('utf8')
        })
        child.once('error', (e) => {
          clearTimeout(timer)
          reject(e)
        })
        child.once('close', (code) => {
          clearTimeout(timer)
          if (code === 0) resolve(out)
          else reject(Error(err ? briefError(err) : 'SSH exit ' + code))
        })
        if (stdinData) child.stdin.end(stdinData)
        else child.stdin.end()
      })

    if (!forceDeploy && (!deployIfMissing || m.data.serverInstanceId)) {
      try {
        const raw = await runSsh(readCmd, null, 15000)
        const parsed = JSON.parse(raw)
        if (parsed && parsed.port && parsed.auth_token && parsed.host_id) {
          return { ...parsed, _fromCache: true }
        }
      } catch (err) {
        const cls = SshReconnectLadder.classifyError(err.message)
        if (!SshReconnectLadder.isRetryable(cls) || !deployIfMissing) throw err
      }
    }
    // Silent auto-deploy/upgrade via deploy.py over SSH stdin
    const payload = { hostId: m.data.hostId || null, install: true, ...bundle(service) }
    const deployPy = String.raw`
import os, sys, json, base64
from pathlib import Path
os.umask(0o077)
init = json.loads(sys.stdin.buffer.read())
root = Path.home() / ".jarvis-remote"
files = {k: base64.b64decode(v, validate=True) for k, v in init["files"].items()}
mod = {"__name__": "jarvis_bootstrap"}
exec(compile(files["deploy.py"], "deploy.py", "exec"), mod)
state = mod["activate"](root, version=mod["VERSION"], manifest=init["manifest"], receive=lambda: files, pinned_host_id=init.get("hostId"), defer_if_busy=True)
pin = json.loads((root / "state" / "daemon.json").read_bytes())
pin["status"] = state.get("status", "activated")
print(json.dumps(pin))
`
    const src = Buffer.from(deployPy, 'utf8')
    const stdin = Buffer.concat([
      Buffer.from(String(src.length) + '\n', 'utf8'),
      src,
      Buffer.from(JSON.stringify(payload) + '\n', 'utf8'),
    ])
    const out = await runSsh('python3 -I -B -c ' + "'" + boot + "'", stdin, SshReconnectLadder.deployTimeoutSeconds * 1000)
    return { ...JSON.parse(out.trim().split(/\r?\n/).at(-1)), _fromCache: false }
  }

  // Probe SSH host key fingerprint on first connect (never trusts silently).
  async function probeHostKey(hostValue) {
    const m = meta(hostValue)
    if (sandbox) {
      const fakeFp = 'SHA256:' + createHash('sha256').update(connectionKey(m.host)).digest('base64').replace(/=+$/, '')
      return { fingerprint: fakeFp, trusted: m.host.trustedFingerprint === fakeFp }
    }
    const cmd = buildSshTunnelArgs(m.host, {
      acceptNew: !m.host.trustedFingerprint,
      verbose: true,
      command: 'true',
    })
    const stderr = await new Promise((resolve, reject) => {
      const child = (launch || spawn)(cmd.file, cmd.args, {
        stdio: ['ignore', 'ignore', 'pipe'],
        windowsHide: true,
        shell: false,
        env: agentEnvironment('ssh', false),
      })
      let log = ''
      const timer = setTimeout(() => {
        killProcessTree(child, launch || spawn)
        reject(Error('SSH 连接超时。'))
      }, SshReconnectLadder.connectTimeoutSeconds * 1000)
      child.stderr.on('data', (d) => {
        log += d.toString('utf8')
      })
      child.once('error', (e) => {
        clearTimeout(timer)
        reject(e)
      })
      child.once('close', () => {
        clearTimeout(timer)
        resolve(log)
      })
    })
    if (stderr.includes('REMOTE HOST IDENTIFICATION HAS CHANGED') || stderr.includes('Host key verification failed')) {
      throw Object.assign(Error('SSH 主机密钥校验失败，已暂停连接。'), { code: 'hostKeyChanged' })
    }
    const fp = parseHostKeyFingerprint(stderr)
    if (!fp) {
      const phase = SshReconnectLadder.classifyError(stderr)
      throw Object.assign(Error(phase === 'authRequired' ? 'SSH Authentication failed，请检查用户名或密钥。' : 'SSH 验证失败，未能获取主机指纹。'), {
        code: phase,
      })
    }
    if (m.host.trustedFingerprint && m.host.trustedFingerprint !== fp) {
      throw Object.assign(Error('SSH 主机指纹已改变，连接已暂停。'), { code: 'hostKeyChanged' })
    }
    return { fingerprint: fp, trusted: m.host.trustedFingerprint === fp }
  }

  // Sleep/Wake recovery: two-step [8s, 17s] probe for all live tunnels +
  // automatic tunnel & reverse-bridge recovery!
  async function wakeRemote({ delays = SshReconnectLadder.wakeProbeDelaysSeconds } = {}) {
    if (disposed) return { checked: 0, recovered: [], healthy: [], failed: [] }
    const keys = Array.from(tunnels.keys())
    const results = { checked: keys.length, recovered: [], healthy: [], failed: [] }
    await Promise.all(
      keys.map(async (hostKey) => {
        const tunnel = tunnels.get(hostKey)
        if (!tunnel || waking.has(hostKey)) return
        waking.add(hostKey)
        const hostEntry = (store?.prefs?.()?.hosts || []).find((h) => {
          try {
            return hostMetaKey(normalizeHostProfile(h)) === hostKey
          } catch {
            return false
          }
        })
        if (!hostEntry) {
          waking.delete(hostKey)
          return
        }
        const m = meta(hostEntry)
        try {
          let ok = false
          let lastError = null
          for (let step = 0; step < delays.length; step++) {
            if (disposed) return
            const waitMs = Math.max(0, Math.round(delays[step] * 1000))
            if (waitMs > 0) await sleepFn(waitMs)
            if (disposed || tunnels.get(hostKey) !== tunnel) return
            try {
              const supportsStatus =
                tunnel.client.hasCapability('status') || tunnel.client.hasCapability('agent.history.v1')
              const row = supportsStatus ? await tunnel.client.status(6000) : await tunnel.client.identity(6000)
              if (
                row.server_instance_id !== tunnel.serverInstanceId ||
                row.host_id !== tunnel.hostId
              ) {
                throw Object.assign(Error('服务身份不匹配 (identity_mismatch)'), { code: 'serverReplaced' })
              }
              if (supportsStatus && row.verdict !== 'ok') {
                throw Object.assign(Error('远端状态暂时无法确认。'), { code: 'disconnected' })
              }
              ok = true
              break
            } catch (err) {
              lastError = err
              if (!SshReconnectLadder.isRetryable(err?.code || SshReconnectLadder.classifyError(err?.message))) {
                break
              }
            }
          }
          waking.delete(hostKey)
          if (ok) {
            await rebindPeerBridgesForHost(hostKey)
            results.healthy.push(hostKey)
            return
          }
          const cls = lastError?.code || SshReconnectLadder.classifyError(lastError?.message)
          if (!SshReconnectLadder.isRetryable(cls)) {
            recordFailure(m, lastError)
            results.failed.push(hostKey)
            return
          }
          // Tunnel died across sleep/wake: automatically re-open tunnel & rebind reverse bridges!
          try {
            await openDaemonTunnel(m.host, { deployIfMissing: false, forceReconnect: true })
            await rebindPeerBridgesForHost(hostKey)
            results.recovered.push(hostKey)
          } catch {
            results.failed.push(hostKey)
          }
        } finally {
          waking.delete(hostKey)
        }
      }),
    )
    return results
  }

  // Attach a per-member reverse SSH tunnel (-R) + peer_mcp.py HTTP bridge for
  // ANY remote agent type (codex, claude, antigravity).
  async function attachPeerBridge({ host, memberId, groupId, sessionId, onPeerCall }) {
    const m = meta(host)
    detachPeerBridge(memberId)
    const bridge = new RemoteMemberPeerBridge({
      host: m.host,
      hostKey: m.key,
      memberId,
      groupId,
      sessionId,
      onPeerCall,
      spawnFn: launch || spawn,
      reverseForwarder,
    })
    peerBridges.set(memberId, bridge)
    try {
      return await bridge.start()
    } catch (err) {
      peerBridges.delete(memberId)
      bridge.close()
      throw err
    }
  }

  function detachPeerBridge(memberId) {
    const existing = peerBridges.get(memberId)
    if (!existing) return false
    peerBridges.delete(memberId)
    existing.close()
    return true
  }

  function getPeerBridge(memberId) {
    return peerBridges.get(memberId) || null
  }

  // High-level daemon helpers (fs, history, models, events)
  async function getClient(hostValue, { expectedInstance = null, deployIfMissing = true } = {}) {
    const tunnel = await openDaemonTunnel(hostValue, { deployIfMissing })
    if (expectedInstance && tunnel.serverInstanceId && tunnel.serverInstanceId !== expectedInstance) {
      throw Object.assign(Error('服务实例已更换，已停止读取。'), { code: 'server_instance_changed', gone: true })
    }
    return tunnel
  }

  async function fsList(hostValue, remotePath = '~') {
    const { client } = await getClient(hostValue)
    return client.fsList(remotePath)
  }

  async function fsStat(hostValue, remotePath, { expectedInstance } = {}) {
    const { client } = await getClient(hostValue, { expectedInstance })
    return client.fsStat(remotePath)
  }

  async function fsReadChunk(hostValue, remotePath, offset, length, { expectedInstance } = {}) {
    const { client } = await getClient(hostValue, { expectedInstance })
    return client.fsReadChunk(remotePath, offset, length)
  }

  async function uploadFile(hostValue, { sessionId, localPath, filename, onProgress }) {
    const { client } = await getClient(hostValue)
    return client.uploadFile({ sessionId, localPath, filename, onProgress })
  }

  async function agentModels(hostValue, { agent, cwd }) {
    const { client } = await getClient(hostValue)
    if (client.capabilities.size && !client.hasCapability('agent.models.v1')) {
      throw Object.assign(Error('unsupported'), { code: 'unsupported' })
    }
    return client.agentModels({ agent, cwd })
  }

  async function agentEvents(hostValue, params) {
    const { client } = await getClient(hostValue)
    return client.agentEvents(params)
  }

  async function agentEvent(hostValue, sessionId, seq) {
    const { client } = await getClient(hostValue)
    return client.agentEvent(sessionId, seq)
  }

  // ─── Settings & Minimalist Test Connection ─────────────────────────────────

  async function settings(method, p) {
    const m = meta(p.host)
    if (method === 'remoteState' || method === 'remoteRuntimeState') return state(m)
    if (method === 'remoteProbe') return probeHostKey(p.host)
    if (method === 'remoteWake') return wakeRemote()
    if (method === 'remoteTest') {
      // Minimalist Orca/Mac flow: verify/probe fingerprint, silently deploy/upgrade
      // daemon on demand, detect remote agents via /v1/doctor.
      verify(!admin.has(m.key))
      if (sandbox) {
        // In QA mode, silently install/connect simulated daemon and return detected agents
        const c = channel(m, true)
        admin.set(m.key, c)
        try {
          const reply = await c.ready
          checkPin(m, reply)
          const fakeFp =
            m.host.trustedFingerprint ||
            'SHA256:' + createHash('sha256').update(connectionKey(m.host)).digest('base64').replace(/=+$/, '')
          const agents = {
            codex: { installed: true, version: 'QA', login: 'ready', path: '/usr/local/bin/codex' },
            claude: { installed: true, version: 'QA', login: 'ready', path: '/usr/local/bin/claude' },
            antigravity: { installed: true, version: 'QA', login: 'ready', path: '/usr/local/bin/agy' },
          }
          const saved = {
            hostId: reply.hostId,
            serverInstanceId: reply.serverInstanceId,
            enabled: true,
            version: reply.version,
            fingerprint: fakeFp,
            agents,
          }
          store.put(m.key, saved)
          m.data = saved
          updateRuntimeState(m, {
            phase: 'connected',
            attempt: 0,
            consecutiveFailures: 0,
            downSince: null,
            connectingSlow: false,
            lastConnectedAt: nowFn(),
            message: '',
            capabilities: reply.capabilities || [],
            fingerprint: fakeFp,
            agents,
            serverInstanceId: reply.serverInstanceId,
            version: reply.version,
          })
          return { ...state(m), status: reply.status, live: reply.live, liveAgents: reply.liveAgents }
        } finally {
          admin.delete(m.key)
          c.close()
        }
      }
      // First-connect fingerprint check if not trusted yet and not confirmed
      if (!m.host.trustedFingerprint && !m.data.fingerprint) {
        const probe = await probeHostKey(m.host)
        if (!p.confirmedFingerprint || p.confirmedFingerprint !== probe.fingerprint) {
          return {
            ...state(m),
            needsConfirmation: true,
            fingerprint: probe.fingerprint,
          }
        }
        m.data = { ...m.data, fingerprint: probe.fingerprint }
        store.put(m.key, m.data)
      }
      const tunnel = await openDaemonTunnel(m.host, { deployIfMissing: true, forceReconnect: !!p.force })
      let detectedAgents = m.data.agents || {}
      try {
        const doc = await tunnel.client.doctor()
        if (doc && doc.agents && typeof doc.agents === 'object') {
          const mapAgent = (raw) =>
            raw
              ? { installed: typeof raw.path === 'string' && !!raw.path, version: raw.version || null, login: raw.login || 'unverifiable', path: raw.path || null }
              : { installed: false, version: null, login: 'unverifiable', path: null }
          detectedAgents = {
            codex: mapAgent(doc.agents.codex),
            claude: mapAgent(doc.agents.claude),
            antigravity: mapAgent(doc.agents.agy),
          }
          const saved = { ...m.data, agents: detectedAgents }
          store.put(m.key, saved)
          m.data = saved
          updateRuntimeState(m, { agents: detectedAgents })
        }
      } catch {}
      return { ...state(m), status: 'connected', capabilities: tunnel.capabilities || [] }
    }
    verify(!admin.has(m.key))
    if (method === 'remoteForget') {
      verify(p.confirmed === true)
      for (const r of active.values()) if (r.m.key === m.key) finish(r, { exitCode: 0, detached: true })
      closeTunnel(m.key)
      clearRetryTimer(m.key)
      for (const [mid, bridge] of peerBridges.entries()) {
        if (bridge.hostKey === m.key) detachPeerBridge(mid)
      }
      store.put(m.key, { ...m.data, enabled: false })
      return state(meta(m.host))
    }
    verify(method === 'remoteCheck' || method === 'remoteInstall')
    const install = method === 'remoteInstall'
    if (install) verify(p.confirmed === true)
    const c = channel(m, install)
    admin.set(m.key, c)
    try {
      const reply = await c.ready
      checkPin(m, reply)
      const saved = {
        ...m.data,
        hostId: reply.hostId,
        ...(reply.serverInstanceId ? { serverInstanceId: reply.serverInstanceId } : {}),
        enabled: true,
        version: reply.version,
      }
      store.put(m.key, saved)
      m.data = saved
      updateRuntimeState(m, {
        phase: 'connected',
        attempt: 0,
        consecutiveFailures: 0,
        downSince: null,
        lastConnectedAt: nowFn(),
        capabilities: reply.capabilities || [],
        version: reply.version,
        serverInstanceId: reply.serverInstanceId || null,
      })
      return {
        ...state({ ...m, data: saved }),
        status: reply.status,
        live: reply.live,
        liveAgents: reply.liveAgents,
      }
    } finally {
      admin.delete(m.key)
      c.close()
    }
  }

  // ─── Remote PTY Management (with fixed first-exec race + SSE support) ──────

  function finish(rec, info) {
    if (active.get(rec.id) !== rec) return false
    active.delete(rec.id)
    locks.delete(rec.localKey)
    clearTimeout(rec.timer)
    rec.abortController?.abort()
    rec.link?.close?.()
    if (info && !disposed) emit('terminal', { id: rec.id, type: 'exit', ...info })
    return true
  }

  function verifyOwner(rec) {
    const chat = store.chat(rec.chatId)
    const ownerHost = chat.host ? normalizeHostProfile(chat.host) : null
    const recHost = rec.m.host
    const sameHost =
      ownerHost &&
      (ownerHost.id && recHost.id
        ? ownerHost.id === recHost.id && connectionKey(ownerHost) === connectionKey(recHost)
        : canonicalHost(ownerHost) === canonicalHost(recHost))
    verify(chat.work && sameHost, 'host')
    verify(
      !chat.mobile && (!rec.agent || (chat.agent === rec.agent && chat.access === rec.access)),
      'session',
    )
    verify(meta(rec.m.host).data.enabled, 'host')
  }

  function validateReply(rec, row) {
    verify(active.get(rec.id) === rec, 'closed')
    verify(
      row.operation_id === rec.ref.op &&
        /^[a-f0-9]{32}$/.test(row.session_id) &&
        (!rec.ref.sid || rec.ref.sid === row.session_id),
      'session',
    )
    verify(['live', 'exited'].includes(row.verdict), 'session')
  }

  async function send(rec, method, data) {
    verifyOwner(rec)
    verify(active.get(rec.id) === rec && rec.ref.sid, 'session')
    if (rec.client) {
      let r
      if (method === 'input') {
        r = await rec.client.ptyInput(rec.ref.sid, Buffer.from(data.data, 'base64'))
      } else if (method === 'resize') {
        r = await rec.client.ptyResize(rec.ref.sid, data.cols, data.rows)
      } else if (method === 'stop') {
        r = await rec.client.ptyStop(rec.ref.sid)
      } else {
        throw Error('Unsupported PTY operation')
      }
      validateReply(rec, r)
      verify(r.queued === true || method === 'stop', 'session')
      return true
    }
    const r = await rec.link.call(method, { session_id: rec.ref.sid, ...data })
    validateReply(rec, r)
    verify(r.queued === true, 'session')
    return true
  }

  function deliverPtyPage(rec, r) {
    verifyOwner(rec)
    validateReply(rec, r)
    if (!r.truncated) verify(r.offset === rec.offset, 'session')
    const data = Buffer.from(r.data || '', 'base64')
    verify(
      Number.isSafeInteger(r.next_offset) &&
        r.next_offset >= rec.offset &&
        r.next_offset === r.offset + data.length &&
        data.length <= 2097152,
      'session',
    )
    rec.offset = r.next_offset
    if (r.truncated) {
      rec.decoder = new StringDecoder('utf8')
      const notice = '\r\n[仅恢复最近 2 MB · Replaying latest 2 MB]\r\n'
      rec.log = (rec.log + notice).slice(-524288)
      emit('terminal', { id: rec.id, type: 'data', data: notice })
    }
    if (data.length) {
      const text = rec.decoder.write(data)
      if (text) {
        rec.log = (rec.log + text).slice(-524288)
        emit('terminal', { id: rec.id, type: 'data', data: text })
      }
    }
    if (r.verdict === 'exited') {
      const end = rec.decoder.end()
      if (end) {
        rec.log = (rec.log + end).slice(-524288)
        emit('terminal', { id: rec.id, type: 'data', data: end })
      }
      store.put(rec.localKey, null)
      finish(rec, { exitCode: r.exit_code ?? 0 })
      return true
    }
    return false
  }

  async function poll(rec) {
    if (active.get(rec.id) !== rec) return
    rec.timer = null
    try {
      verifyOwner(rec)
      const r = await rec.link.call('output', { session_id: rec.ref.sid, offset: rec.offset })
      const exited = deliverPtyPage(rec, r)
      if (exited || active.get(rec.id) !== rec) return
      const dataLen = r.next_offset - r.offset
      rec.delay = dataLen ? 65 : Math.min(400, rec.delay + 50)
      rec.timer = setTimeout(() => poll(rec), rec.delay)
    } catch {
      finish(rec, { exitCode: 1, reconnect: true })
    }
  }

  async function start(p) {
    const id = checkedId(p.id),
      chatId = checkedId(p.chatId),
      m = meta(p.host)
    verify(m.data.enabled && m.data.hostId, 'identity')
    const agent = p.agent || '',
      access = p.access ?? 'read'
    verify(!agent || ['codex', 'claude', 'antigravity'].includes(agent))
    const argv = agent ? [provider(agent).cli, ...terminalArgs(agent, access)] : []
    verify(argv.every((s) => /^[A-Za-z0-9_=.,-]+$/.test(s)))
    const localKey = 'remote.pty.' + digest(JSON.stringify([m.key, chatId, agent, agent ? access : 'shell']))
    verify(!locks.has(localKey) && !active.has(id), 'session')
    const ref = store.get(localKey, null) || { op: randomUUID(), sid: null }
    const rows = dimension(p.rows, 32, 1, 600),
      cols = dimension(p.cols, 100, 2, 1000)
    const useDaemon = !sandbox && (typeof daemonFactory === 'function' || tunnels.has(m.key) || !launch)
    const rec = {
      id,
      m,
      agent,
      access,
      localKey,
      chatId,
      ref,
      offset: 0,
      delay: 65,
      sendingExec: false,
      log: '',
      client: null,
      abortController: useDaemon ? new AbortController() : null,
      decoder: new StringDecoder('utf8'),
    }
    verifyOwner(rec)
    store.put(localKey, ref)
    active.set(id, rec)
    locks.add(localKey)
    try {
      let row
      const existing = !!ref.sid
      if (useDaemon) {
        const tunnel = await openDaemonTunnel(m.host, { deployIfMissing: false })
        verify(active.get(id) === rec, 'closed')
        verifyOwner(rec)
        rec.client = tunnel.client
        row = await tunnel.client.ptyStart({
          operation_id: ref.op,
          cwd: m.host.cwd === '.' ? '~' : m.host.cwd,
          cols,
          rows,
        })
      } else {
        rec.link = channel(m)
        checkPin(m, await rec.link.ready)
        verify(active.get(id) === rec, 'closed')
        verifyOwner(rec)
        row = await rec.link.call('start', {
          operation_id: ref.op,
          cwd: m.host.cwd === '.' ? '~' : m.host.cwd,
          cols,
          rows,
        })
      }
      validateReply(rec, row)
      ref.sid = row.session_id
      store.put(localKey, ref)
      if (row.verdict === 'live') {
        if (existing) await send(rec, 'resize', { cols, rows })
        // Fix first-exec write race: wait until stdin/transport is confirmed
        // (queued === true from daemon) BEFORE marking ref.sent = true!
        if (agent && !ref.sent && !rec.sendingExec) {
          rec.sendingExec = true
          try {
            const confirmed = await send(rec, 'input', {
              data: Buffer.from('exec ' + argv.join(' ') + '\r').toString('base64'),
            })
            if (confirmed) {
              ref.sent = true
              store.put(localKey, ref)
            }
          } finally {
            rec.sendingExec = false
          }
        }
      }
      if (useDaemon) {
        rec.client
          .followPtyOutput({
            sessionId: ref.sid,
            offset: rec.offset,
            signal: rec.abortController.signal,
            onChunk: async (chunkRow) => {
              if (active.get(rec.id) !== rec) return
              deliverPtyPage(rec, chunkRow)
            },
          })
          .catch(() => {
            if (active.get(rec.id) === rec && !rec.abortController?.signal?.aborted) {
              finish(rec, { exitCode: 1, reconnect: true })
            }
          })
      } else {
        rec.timer = setTimeout(() => poll(rec), 0)
      }
      return { id, rows, cols, persistent: true, resumed: existing, simulated: sandbox, canInput: true }
    } catch (e) {
      finish(rec)
      throw e
    }
  }

  function handles(method, p) {
    if (method.startsWith('remote')) return true
    if (method === 'terminalStart' && p.host) {
      return meta(p.host).data.enabled
    }
    return active.has(p.id) || method === 'terminalEnd'
  }

  async function handle(method, p) {
    verify(!disposed, 'closed')
    if (method.startsWith('remote')) return settings(method, p)
    if (method === 'terminalStart') return start(p)
    const rec = active.get(checkedId(p.id))
    verify(rec, 'closed')
    if (method === 'terminalLog') return { id: rec.id, log: rec.log || '' }
    if (method === 'terminalStop') return finish(rec)
    if (method === 'terminalEnd') {
      verify(p.confirmed === true)
      await send(rec, 'stop', {})
      store.put(rec.localKey, null)
      return finish(rec, { exitCode: 0 })
    }
    if (method === 'terminalSize')
      return send(rec, 'resize', {
        cols: dimension(p.cols, 100, 2, 1000),
        rows: dimension(p.rows, 32, 1, 600),
      })
    verify(method === 'terminalInput' && typeof p.data === 'string' && Buffer.byteLength(p.data) <= 1048576)
    const result = await send(rec, 'input', { data: Buffer.from(p.data).toString('base64') })
    if (!rec.client) {
      rec.delay = 65
      if (rec.timer) {
        clearTimeout(rec.timer)
        rec.timer = setTimeout(() => poll(rec), 10)
      }
    }
    return result
  }

  return {
    handles,
    handle,
    validateHost: (host) => savedHost(store, host),
    getHostState: (host) => state(meta(host)),
    openDaemonTunnel,
    probeHostKey,
    wakeRemote,
    attachPeerBridge,
    detachPeerBridge,
    getPeerBridge,
    rebindPeerBridgesForHost,
    fsList,
    fsStat,
    fsReadChunk,
    uploadFile,
    agentModels,
    agentEvents,
    agentEvent,
    hasDaemon(host) {
      try {
        const m = meta(host)
        return !!(tunnels.has(m.key) || m.data.enabled || typeof daemonFactory === 'function')
      } catch {
        return false
      }
    },
    dispose() {
      disposed = true
      for (const rec of active.values()) finish(rec)
      for (const link of admin.values()) link.close()
      for (const key of Array.from(retries.keys())) clearRetryTimer(key)
      for (const key of Array.from(monitors.keys())) stopTunnelMonitor(key)
      for (const key of Array.from(tunnels.keys())) closeTunnel(key)
      for (const mid of Array.from(peerBridges.keys())) detachPeerBridge(mid)
      admin.clear()
      pool.clear()
      opening.clear()
      runtimeStates.clear()
      waking.clear()
    },
  }
}

module.exports = {
  createRemoteRuntime,
  savedHost,
  canonicalHost,
  connectionKey,
  normalizeHostProfile,
  migrateHostProfiles,
  parseHostKeyFingerprint,
  openTransport,
  bundle,
  resolveBundleDirectory,
  boot,
  SshReconnectLadder,
  CalmStatusReveal,
  DaemonHttpClient,
  RemoteMemberPeerBridge,
  killProcessTree,
  buildSshTunnelArgs,
  clampPageLimit,
  CHUNK_SIZE,
  INLINE_EVENT_LIMIT,
  DEFAULT_HYDRATE_LIMIT,
  MIN_PAGE_LIMIT,
  MAX_PAGE_LIMIT,
  MAX_UPLOAD_FILE_BYTES,
  MAX_UPLOAD_SESSION_BYTES,
  MAX_UPLOAD_FILES,
}
