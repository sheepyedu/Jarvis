'use strict'
const { randomUUID, createHash } = require('node:crypto')
const path = require('node:path')
const fs = require('node:fs')
const appId = 'edu.sheepy.Jarvis'
const toastId = '75ef49e8-9be2-48d6-924b-b03e49d0370a'
const label = {
  test: ['测试通知', 'Test notification'],
  reply: ['已收到回复', 'Reply ready'],
  parent: ['Work 结果已返回', 'Work result ready'],
  stopped: ['Work 任务未完成', 'Work task interrupted'],
  scheduled: ['定时任务已完成', 'Scheduled task completed'],
  failed: ['定时任务未完成', 'Scheduled task failed'],
  dream: ['整理有新消息', 'New Dreaming messages'],
  attention: ['整理需要处理', 'Dreaming needs attention'],
}
const kindOf = (p) =>
  Object.hasOwn(label, p.kind)
    ? p.kind
    : p.page === 'dream'
      ? p.initial === 'overview'
        ? 'attention'
        : 'dream'
      : p.childId
        ? 'parent'
        : 'reply'
const sensitivePatterns = [
  /-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----[\s\S]*?(?:-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----|$)/gi,
  /\b(?:sk-proj-|sk-[a-zA-Z0-9]{16,}|gh[pousr]_|github_pat_|xox[baprs]-|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{20,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})[A-Za-z0-9._~+/=-]*/gi,
  /\bBearer\s+[A-Za-z0-9._~+/=-]{8,}/gi,
  /\b(?:password|passwd|secret|token|api[_-]?key|access[_-]?key|auth[_-]?token|private[_-]?key)\s*[:=]\s*\S+/gi,
  /(?:密码|密钥|令牌|动态码|验证码|安全码|助记词|一次性密(?:码)?)\s*[:：=]\s*\S+/gi,
  /\b(?:one[- ]time (?:code|pin)|verification code|otp)\s*[:=]?\s*\S+/gi,
  /file:\/\/[^\s"'`<>|)}\]]+/gi,
  /(?:[A-Za-z]:\\|\\\\[^\s\\]+\\)[^\s"'`<>|*?]+/g,
  /(?:^|(?<=[\s(\["'=:：]))(?:\/(?:Users|private|var|etc|home|tmp|opt|Library|Volumes|Applications|System|root)|~\/)[^\s"'`<>|)}\]]+/g,
  /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi,
  /(?<![0-9])\d{6,}(?![0-9])/g,
]
function redactPreview(value, limit = 300) {
  if (typeof value !== 'string') return ''
  let clean = value.replace(/[\r\n\t]+/g, ' ')
  for (const pattern of sensitivePatterns) clean = clean.replace(pattern, ' ')
  clean = clean.replace(/\s+/g, ' ').trim()
  if (!clean || /^[\p{P}\p{S}\s]+$/u.test(clean)) return ''
  return clean.length > limit ? clean.slice(0, Math.max(1, limit - 1)).trimEnd() + '…' : clean
}
function opaqueId(value) {
  if (typeof value !== 'string') return null
  const s = value.trim()
  if (!s || s.length > 256 || /[\x00-\x1f\x7f]/.test(s)) return null
  return s
}
// Persist routing data, not conversation names, prompts, replies or task text.
// Cascading deletion also removes receipts targeting a deleted conversation.
function createNoticeStore(db) {
  db.exec(`CREATE TABLE IF NOT EXISTS reply_inbox (
    seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL, at INTEGER NOT NULL,
    kind TEXT NOT NULL, chat TEXT REFERENCES chats(id) ON DELETE CASCADE,
    seen INTEGER NOT NULL DEFAULT 0, mobile INTEGER NOT NULL DEFAULT 0, delivered INTEGER NOT NULL DEFAULT 0,
    notice_id TEXT, featured_todo TEXT, suggestion TEXT);
   CREATE INDEX IF NOT EXISTS inbox_chat ON reply_inbox(chat);`)
  const cols = db
    .prepare('PRAGMA table_info(reply_inbox)')
    .all()
    .map((c) => c.name)
  for (const col of ['notice_id', 'featured_todo', 'suggestion'])
    if (!cols.includes(col)) db.exec('ALTER TABLE reply_inbox ADD COLUMN ' + col + ' TEXT')
  const insert = db.prepare(
    'INSERT OR IGNORE INTO reply_inbox(id,at,kind,chat,notice_id,featured_todo,suggestion) VALUES (?,?,?,?,?,?,?)',
  )
  const lookup = db.prepare('SELECT * FROM reply_inbox WHERE id=?')
  const rows = db.prepare('SELECT id,at,kind,chat,seen FROM reply_inbox ORDER BY seq DESC')
  const prune = db.prepare(
    'DELETE FROM reply_inbox WHERE seq<=(SELECT seq FROM reply_inbox ORDER BY seq DESC LIMIT 1 OFFSET 2048)',
  )
  const seen = db.prepare('UPDATE reply_inbox SET seen=1 WHERE seen=0 AND (id=? OR (chat=? AND seq<=?))')
  const sent = db.prepare('UPDATE reply_inbox SET delivered=1 WHERE id=?')
  const mobile = db.prepare('UPDATE reply_inbox SET mobile=1 WHERE id=?')
  const valid = db.prepare('SELECT 1 FROM chats WHERE id=?')
  const clear = db.prepare(
    'UPDATE reply_inbox SET seen=1 WHERE seen=0 AND seq<=(SELECT seq FROM reply_inbox WHERE id=?)',
  )
  return {
    add(p, at) {
      const kind = kindOf(p)
      let chat = p.chatId || null
      if (chat && !valid.get(chat)) {
        // A scheduled occurrence outlives its Work target. Make that
        // failure actionable even if the linked conversation was removed.
        if (kind !== 'scheduled' && kind !== 'failed') return
        chat = null
      }
      const dreamKind = kind === 'dream' || kind === 'attention'
      const noticeMeta = dreamKind ? opaqueId(p.noticeId) : null
      const featuredTodo = dreamKind ? opaqueId(p.featuredTodo) : null
      const suggestion = dreamKind ? opaqueId(p.suggestion) : null
      const id = createHash('sha256')
        .update(JSON.stringify([kind, chat, p.noticeId || randomUUID()]))
        .digest('hex')
      if (insert.run(id, at, kind, chat, noticeMeta, featuredTodo, suggestion).changes) prune.run()
      return lookup.get(id)
    },
    items() {
      return rows.all().filter((r) => Object.hasOwn(label, r.kind))
    },
    get(id) {
      return typeof id === 'string' ? lookup.get(id) : undefined
    },
    sent: (id) => sent.run(id),
    mobile: (id) => mobile.run(id),
    seen(id) {
      const r = this.get(id)
      return r && seen.run(id, r.chat, r.seq).changes
    },
    allSeen: (id) => typeof id === 'string' && clear.run(id).changes,
  }
}
function destination(r) {
  if (r.kind === 'test') return { page: 'inbox' }
  if (r.chat) return { chatId: r.chat }
  if (r.kind === 'scheduled' || r.kind === 'failed') return { page: 'todos', initial: 'scheduled' }
  const tab = r.kind === 'attention' ? 'overview' : 'messages'
  const noticeId = r.notice_id || undefined
  const featuredTodo = r.featured_todo || undefined
  const suggestion = r.suggestion || undefined
  const targetTab = featuredTodo || suggestion ? 'messages' : tab
  const routeNoticeId = targetTab === 'messages' ? noticeId : undefined
  if (routeNoticeId || featuredTodo || suggestion) {
    const route = {
      tab: targetTab,
      ...(routeNoticeId ? { noticeId: routeNoticeId } : {}),
      ...(featuredTodo ? { featuredTodo } : {}),
      ...(suggestion ? { suggestion } : {}),
    }
    return {
      page: 'dream',
      initial: route,
      ...(routeNoticeId ? { noticeId: routeNoticeId } : {}),
      ...(featuredTodo ? { featuredTodo } : {}),
      ...(suggestion ? { suggestion } : {}),
    }
  }
  return { page: 'dream', initial: tab }
}
function shortcut({ shell, exe, folder, sandbox }) {
  // Shell folders can be missing in remote sessions, service accounts or
  // redirected profiles. This optional integration must never block startup.
  function getFile() {
    try {
      const dir = typeof folder === 'function' ? folder() : folder
      return dir && path.isAbsolute(dir) ? path.join(dir, 'Jarvis.lnk') : null
    } catch {
      return null
    }
  }
  const match = (x, y) =>
    String(x || '')
      .replace(/[{}]/g, '')
      .toLowerCase() === y.toLowerCase()
  const id = appId + (sandbox ? '.Tests' : '')
  function status(file = getFile()) {
    if (!file) return 'unavailable'
    try {
      if (!fs.existsSync(file)) return 'missing'
      const stat = fs.lstatSync(file)
      if (!stat.isFile() || stat.isSymbolicLink()) return 'conflict'
      const old = shell.readShortcutLink(file)
      if (old.appUserModelId !== id || old.args) return 'conflict'
      return path.resolve(old.target).toLowerCase() === path.resolve(exe).toLowerCase() &&
        match(old.toastActivatorClsid, toastId)
        ? 'ready'
        : 'moved'
    } catch {
      return 'conflict'
    }
  }
  function install() {
    const file = getFile()
    if (!file) throw Error('shortcut_unavailable')
    const prior = status(file)
    if (prior === 'conflict') throw Error('shortcut_conflict')
    if (prior === 'ready') return prior
    fs.mkdirSync(path.dirname(file), { recursive: true })
    if (
      !shell.writeShortcutLink(file, prior === 'moved' ? 'replace' : 'create', {
        target: exe,
        cwd: path.dirname(exe),
        appUserModelId: id,
        toastActivatorClsid: toastId,
        description: 'Jarvis',
      })
    )
      throw Error('shortcut_failed')
    const result = status(file)
    if (result !== 'ready') throw Error('shortcut_failed')
    return result
  }
  return { status, install }
}
function createNotifications({
  store,
  Notification,
  emit,
  phone,
  show,
  icon,
  sandbox,
  now = Date.now,
  locked = () => false,
}) {
  const inbox = store.inbox
  let stopped = false,
    renderer = false,
    pending = null,
    diagnostic = 'unknown'
  const live = new Map()
  function signal(topic, p) {
    if (!stopped)
      try {
        emit(topic, p)
      } catch {}
  }
  function activate(id) {
    if (stopped) return
    show()
    pending = id
    if (renderer) signal('inbox.open', id)
  }
  function ready() {
    renderer = true
    if (pending) signal('inbox.open', pending)
  }
  function resolve(id) {
    if (pending === id) pending = null
    const receipt = inbox.get(id)
    return receipt ? destination(receipt) : null
  }
  function items() {
    return inbox.items().map((r) => ({ id: r.id, at: r.at, kind: r.kind, chatId: r.chat, read: !!r.seen }))
  }
  function read(id, all = false) {
    const changed = all ? inbox.allSeen(id) : inbox.seen(id)
    if (changed || !inbox.get(id)) signal('inbox.change')
    return true
  }
  function supported() {
    try {
      return Notification.isSupported()
    } catch {
      return false
    }
  }
  function isScreenLocked() {
    try {
      const state = locked?.()
      if (typeof state === 'string') return state === 'locked'
      if (state === true && !sandbox && process.versions.electron) {
        try {
          const idle = require('electron').powerMonitor.getSystemIdleState(300)
          if (idle === 'unknown') return false
          return idle === 'locked'
        } catch {}
      }
      return Boolean(state)
    } catch {
      return false
    }
  }
  function submit(action) {
    if (stopped) return false
    const receipt = inbox.add(action, now())
    if (!receipt) return true
    const { id, kind } = receipt
    if (receipt.delivered) return true
    const prefs = store.prefs()
    const detail = prefs.notificationDetails === true && !isScreenLocked()
    let rawTitle = action.title || 'Jarvis'
    let rawBody = action.body || ''
    if (detail && typeof action.preview === 'function') {
      try {
        const preview = action.preview()
        if (preview?.title) rawTitle = preview.title
        if (preview?.body) rawBody = preview.body
      } catch {}
    }
    const fallbackBody = label[kind][Number(prefs.lang === 'en')]
    const title = detail ? redactPreview(String(rawTitle), 100) || 'Jarvis' : 'Jarvis'
    const body = detail ? redactPreview(String(rawBody), 300) || fallbackBody : fallbackBody
    if (!receipt.mobile) {
      inbox.mobile(id)
      signal('inbox.change')
      if (prefs.notify && kind !== 'test')
        try {
          const chatId = receipt.chat || undefined
          const work = chatId ? !!store.chat(chatId).work : false
          Promise.resolve(phone({ ...action, chatId, work, title, body })).catch(() => {})
        } catch {}
    }
    if (!prefs.notify || !supported()) {
      if (!stopped) diagnostic = !prefs.notify ? 'disabled' : 'unsupported'
      return false
    }
    if (sandbox) {
      inbox.sent(id)
      return true
    }
    if (live.has(id)) return live.get(id).ack
    let finish,
      done = false
    const ack = new Promise((f) => {
      finish = f
    })
    const controller = { ack }
    live.set(id, controller)
    function settle(value, reason) {
      if (!stopped) diagnostic = reason
      if (done) return
      done = true
      clearTimeout(timer)
      if (!stopped && value)
        try {
          inbox.sent(id)
        } catch {}
      finish(value)
    }
    // The OS may never signal success or failure. Uncertain delivery must
    // not cause duplicate notifications. Keep the click handler available.
    const timer = setTimeout(() => settle(true, 'submitted'), 5000)
    timer.unref?.()
    try {
      const note = new Notification({ title, body, icon, silent: true })
      controller.note = note
      controller.release = () => settle(true, 'submitted')
      note.once('show', () => settle(true, 'shown'))
      note.once('failed', () => {
        live.delete(id)
        settle(false, 'failed')
      })
      note.once('close', () => {
        live.delete(id)
        settle(true, 'submitted')
      })
      note.once('click', () => {
        live.delete(id)
        settle(true, 'shown')
        activate(id)
      })
      note.show()
      while (live.size > 80) {
        const oldest = live.keys().next().value
        live.get(oldest).release?.()
        live.delete(oldest)
      }
    } catch {
      live.delete(id)
      settle(false, 'failed')
    }
    return ack
  }
  return {
    submit,
    activate,
    items,
    ready,
    resolve,
    read,
    detach() {
      renderer = false
    },
    status() {
      return { supported: supported(), diagnostic, sandbox }
    },
    dispose() {
      stopped = true
      for (const v of live.values()) v.release?.()
      live.clear()
    },
  }
}
function attachWake(power, tick) {
  let timer
  const wake = () => {
    clearTimeout(timer)
    timer = setTimeout(() => {
      Promise.resolve()
        .then(tick)
        .catch(() => {})
    }, 150)
    timer.unref?.()
  }
  power.on('resume', wake)
  power.on('unlock-screen', wake)
  return () => {
    clearTimeout(timer)
    power.off('resume', wake)
    power.off('unlock-screen', wake)
  }
}
module.exports = { createNoticeStore, createNotifications, shortcut, appId, attachWake, redactPreview }
