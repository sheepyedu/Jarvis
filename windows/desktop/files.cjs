'use strict'
const path = require('node:path')
const fs = require('node:fs')
const { randomUUID, createHash } = require('node:crypto')
const { pathToFileURL, fileURLToPath } = require('node:url')
const { setTimeout: delay } = require('node:timers/promises')
const { isUnsafeWindowsPath } = require('./agents-platform.cjs')
const reselect = '附件授权已失效或文件已变更，请重新选择。Select the attachment again.'
const PASTE_MIMES = Object.freeze({
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/webp': 'webp',
  'image/gif': 'gif',
})
const MAX_PASTE_BYTES = 25 * 1024 * 1024
const MAX_REMOTE_UPLOAD_FILES = 32
const MAX_REMOTE_UPLOAD_FILE_BYTES = 25 * 1024 * 1024
const MAX_REMOTE_UPLOAD_TOTAL_BYTES = 64 * 1024 * 1024
const digest = (value) => createHash('sha256').update(value).digest('hex')
function fileStamp(full) {
  // Do not establish a reusable grant for a redirected path or a filesystem
  // without a stable file ID. Never infer permission from draft text alone.
  try {
    const stat = fs.lstatSync(full, { bigint: true })
    if (!stat.isFile() || !stat.ino || path.relative(full, fs.realpathSync(full))) return null
    return digest([stat.dev, stat.ino, stat.birthtimeNs, stat.size, stat.mtimeNs, stat.ctimeNs].join('/'))
  } catch {
    return null
  }
}
// Checking a stored identity never grants access by itself. In particular,
// a queued selection may go stale between enqueue and actual dispatch.
function checkSelectedFile(store, chatId, file) {
  if (isUnsafeWindowsPath(file)) throw Error('不自动读取网络或设备路径')
  const full = path.resolve(file)
  if (isUnsafeWindowsPath(full)) throw Error('不自动读取网络或设备路径')
  const stamp = store.attachmentStamp?.(chatId, digest(full))
  if (stamp && stamp !== fileStamp(full)) throw Error(reselect)
  return !!stamp
}
const sameFile = (a, b) => !!a.ino && a.ino === b.ino && a.dev === b.dev
const unchanged = (a, b) =>
  a === b ||
  (!!a &&
    !!b &&
    a.dev === b.dev &&
    a.ino === b.ino &&
    a.size === b.size &&
    a.mtimeNs === b.mtimeNs &&
    a.ctimeNs === b.ctimeNs)
async function destinationInfo(file) {
  let current
  try {
    current = await fs.promises.lstat(file, { bigint: true })
  } catch (error) {
    if (error.code === 'ENOENT') return null
    throw error
  }
  if (!current.isFile() || current.isSymbolicLink()) throw Error('save_invalid')
  return current
}
async function retryLock(action) {
  for (let i = 0; ; i++) {
    try {
      return await action()
    } catch (error) {
      if (i === 4 || !['EBUSY', 'EACCES', 'EPERM'].includes(error.code)) throw error
      await delay(30 * 2 ** i)
    }
  }
}
async function saveCopy(file, source, selected, validate) {
  if (
    typeof selected !== 'string' ||
    !path.isAbsolute(selected) ||
    selected.includes('\0') ||
    isUnsafeWindowsPath(selected)
  )
    throw Error('save_invalid')
  const target = path.resolve(selected)
  const previous = await destinationInfo(target)
  if (target === file || (previous && sameFile(previous, source))) return true
  if (previous) {
    // Rename can replace a read-only file on a writable volume. Check the
    // target itself rather than relying on directory write permissions.
    if (!(previous.mode & 0o222n)) throw Error('save_readonly')
    await fs.promises.access(target, fs.constants.W_OK)
  }
  const tmp = path.join(path.dirname(target), '.jarvis-save-' + randomUUID() + '.tmp')
  let input,
    output,
    owned = false
  try {
    validate()
    input = await fs.promises.open(file, 'r')
    if (!unchanged(source, await input.stat({ bigint: true }))) throw Error('save_changed')
    output = await fs.promises.open(tmp, 'wx', 0o600)
    owned = true
    const bytes = Buffer.allocUnsafe(1024 * 1024)
    let remaining = source.size
    while (remaining > 0n) {
      const { bytesRead } = await input.read(bytes, 0, Math.min(bytes.length, Number(remaining)), null)
      if (!bytesRead) throw Error('save_changed')
      let offset = 0
      while (offset < bytesRead) {
        const { bytesWritten } = await output.write(bytes, offset, bytesRead - offset, null)
        if (!bytesWritten) throw Error('save_incomplete')
        offset += bytesWritten
      }
      remaining -= BigInt(bytesRead)
    }
    await output.sync()
    if ((await output.stat({ bigint: true })).size !== source.size) throw Error('save_incomplete')
    await output.close()
    output = null
    await input.close()
    input = null
    // Publish only after both handles close. Retry short Windows sharing
    // violations, but never overwrite a new or modified destination on retry.
    await retryLock(async () => {
      validate()
      if (
        !unchanged(source, await fs.promises.stat(file, { bigint: true })) ||
        !unchanged(previous, await destinationInfo(target))
      )
        throw Error('save_changed')
      await fs.promises.rename(tmp, target)
    })
    owned = false
    return true
  } finally {
    await output?.close().catch(() => {})
    await input?.close().catch(() => {})
    if (owned)
      await retryLock(() => fs.promises.unlink(tmp)).catch((error) => {
        if (error.code !== 'ENOENT') throw Error('save_cleanup')
      })
  }
}
const images = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'avif', 'bmp', 'ico']
const movies = ['webm', 'mp4', 'mov', 'm4v', 'ogv']
const sounds = ['wav', 'mp3', 'm4a', 'ogg', 'aac', 'flac', 'opus']
const documents = [
  'txt',
  'md',
  'mdx',
  'sql',
  'js',
  'ts',
  'jsx',
  'java',
  'cs',
  'c',
  'h',
  'cpp',
  'py',
  'sh',
  'ini',
  'css',
  'json',
  'csv',
  'xml',
  'tex',
  'log',
  'rs',
  'toml',
  'html',
  'htm',
  'svg',
  'yaml',
  'yml',
]
const fileKind = (ext) =>
  images.includes(ext)
    ? 'image'
    : movies.includes(ext)
      ? 'video'
      : sounds.includes(ext)
        ? 'audio'
        : ext === 'pdf'
          ? 'pdf'
          : documents.includes(ext)
            ? 'text'
            : 'file'
function createFiles({ root, store, shell, dialog, window, protocol, net, getRemote }) {
  const assets = new Map(),
    grants = new Map(),
    pendingPastes = new Map(),
    pendingPicks = new Map()
  const workspace = path.join(root, 'Workspace')
  const pastedDir = path.join(root, 'pasted')
  fs.mkdirSync(workspace, { recursive: true })
  const granted = (chatId, name) => chatId + '|' + path.resolve(name)
  const grant = (value, chatId) => {
    if (!value) return value
    if (isUnsafeWindowsPath(value)) throw Error(chatId ? reselect : '不自动读取网络或设备路径')
    if (!chatId) {
      if (path.isAbsolute(value)) {
        const full = path.resolve(value)
        if (isUnsafeWindowsPath(full)) throw Error('不自动读取网络或设备路径')
        const stamp = fileStamp(full)
        if (stamp) {
          pendingPicks.set(full, stamp)
          if (pendingPicks.size > 256) pendingPicks.delete(pendingPicks.keys().next().value)
        }
      }
      return value
    }
    const chat = store.chat(chatId)
    if (chat.mobile) return value
    if (!path.isAbsolute(value)) throw Error(reselect)
    const full = path.resolve(value)
    if (isUnsafeWindowsPath(full)) throw Error(reselect)
    const stamp = fileStamp(full)
    if (!stamp) throw Error(reselect)
    store.rememberAttachment?.(chatId, digest(full), stamp)
    grants.set(granted(chatId, full), stamp)
    pendingPastes.delete(full)
    pendingPicks.delete(full)
    return value
  }
  const within = (base, file) => {
    const r = path.relative(base, file)
    return !path.isAbsolute(r) && r !== '..' && !r.startsWith('..' + path.sep)
  }
  function resolve({ file, chatId }) {
    let c = chatId ? store.chat(chatId) : {}
    if (c.host) throw Error('远端文件只显示路径。Remote files are shown as paths only.')
    if (c.mobile) throw Error('手机会话不能访问本机文件。Mobile chats cannot access local files.')
    const draft = (name) => Array.isArray(c.draftAttachments) && c.draftAttachments.includes(name)
    if (typeof file !== 'string' || !file.trim() || file.includes('\0')) throw Error('文件名称无效')
    const rawBase = c.cwd || workspace
    if (typeof rawBase !== 'string' || isUnsafeWindowsPath(rawBase))
      throw Error('不自动读取网络或设备路径')
    const base = path.resolve(rawBase)
    if (isUnsafeWindowsPath(base)) throw Error('不自动读取网络或设备路径')
    if (/^file:/i.test(file)) file = fileURLToPath(file)
    else if (
      !path.isAbsolute(file) ||
      (!draft(file) && !grants.has(granted(chatId, file)) && !store.attachment(chatId || '', file))
    ) {
      try {
        file = decodeURIComponent(file)
      } catch {}
    }
    file = file.replace(/^sandbox:\/mnt\/data\//i, '').replace(/^sandbox:/i, '')
    if (!file || isUnsafeWindowsPath(file)) throw Error('不自动读取网络或设备路径')
    const full = path.resolve(base, file)
    if (isUnsafeWindowsPath(full)) throw Error('不自动读取网络或设备路径')
    const saved = () => chatId && store.attachment(chatId, full)
    const live = grants.get(granted(chatId, full))
    if (live) {
      if (live !== fileStamp(full)) throw Error(reselect)
      return full
    }
    const pendingStamp = pendingPastes.get(full)
    if (pendingStamp) {
      if (pendingStamp !== fileStamp(full)) {
        pendingPastes.delete(full)
        throw Error(reselect)
      }
      if (chatId) grant(full, chatId)
      return full
    }
    const pendingPickStamp = pendingPicks.get(full)
    if (pendingPickStamp) {
      if (pendingPickStamp !== fileStamp(full)) {
        pendingPicks.delete(full)
        throw Error(reselect)
      }
      if (chatId) grant(full, chatId)
      return full
    }
    if (draft(full)) {
      if (checkSelectedFile(store, chatId, full)) return full
      if (!within(base, full)) throw Error(reselect)
    }
    if (!within(base, full)) {
      if (!saved()) throw Error('文件位于工作区之外，请手动选择文件')
      checkSelectedFile(store, chatId, full)
    }
    const resolved = fs.realpathSync(full)
    if (isUnsafeWindowsPath(resolved)) throw Error('不自动读取网络或设备路径')
    if (!within(fs.realpathSync(base), resolved) && !(resolved === full && saved()))
      throw Error('文件链接指向工作区之外')
    return resolved
  }
  async function paste({ chatId, name, mime, base64 } = {}) {
    const normalizedMime = typeof mime === 'string' ? mime.trim().toLowerCase() : ''
    if (!Object.hasOwn(PASTE_MIMES, normalizedMime))
      throw Error('仅支持 PNG、JPEG、WebP 或 GIF 图片')
    if (typeof base64 !== 'string') throw Error('无效的图片数据')
    const clean = base64.replace(/\s+/g, '')
    if (!clean || clean.length % 4 === 1 || !/^[A-Za-z0-9+/]*={0,2}$/.test(clean))
      throw Error('无效的图片数据')
    const pad = clean.endsWith('==') ? 2 : clean.endsWith('=') ? 1 : 0
    const estimated = Math.floor((clean.length * 3) / 4) - pad
    if (estimated <= 0 || estimated > MAX_PASTE_BYTES) throw Error('图片大小超过 25 MB 限制')
    if (chatId) {
      const chat = store.chat(chatId)
      if (chat.host) throw Error('远端会话不能粘贴本机图片。Remote chats cannot attach local images.')
      if (chat.mobile) throw Error('手机会话不能访问本机文件。Mobile chats cannot access local files.')
    }
    const buf = Buffer.from(clean, 'base64')
    if (!buf.length || buf.length > MAX_PASTE_BYTES) throw Error('图片大小超过 25 MB 限制')
    const ext = PASTE_MIMES[normalizedMime]
    const filename = `pasted-${randomUUID()}.${ext}`
    await fs.promises.mkdir(pastedDir, { recursive: true, mode: 0o700 })
    const target = path.join(pastedDir, filename)
    const fh = await fs.promises.open(target, 'wx', 0o600)
    try {
      await fh.writeFile(buf)
      await fh.sync()
    } finally {
      await fh.close()
    }
    const resolved = fs.realpathSync(target)
    const stamp = fileStamp(resolved)
    if (!stamp) throw Error(reselect)
    if (chatId) {
      grant(resolved, chatId)
    } else {
      pendingPastes.set(resolved, stamp)
      if (pendingPastes.size > 256) pendingPastes.delete(pendingPastes.keys().next().value)
    }
    const safeName =
      typeof name === 'string' &&
      name.trim() &&
      !/[\0\r\n/\\:]/.test(name) &&
      !isUnsafeWindowsPath(name.trim())
        ? name.trim().slice(0, 120)
        : filename
    return { ok: true, path: resolved, name: safeName, size: buf.length }
  }
  protocol.handle('jvasset', async (request) => {
    const id = new URL(request.url).hostname
    const item = assets.get(id)
    if (!item || !['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 404 })
    try {
      const f = resolve(item)
      if (f !== item.resolved || !(await fs.promises.stat(f)).isFile())
        return new Response(null, { status: 404 })
      const response = await net.fetch(pathToFileURL(f).href, {
        method: request.method,
        headers: request.headers.has('range') ? { Range: request.headers.get('range') } : undefined,
      })
      const headers = new Headers(response.headers)
      headers.set('Access-Control-Allow-Origin', 'null')
      headers.set('Cache-Control', 'no-store')
      headers.set('Content-Security-Policy', "default-src 'none'; sandbox")
      return new Response(response.body, { status: response.status, headers })
    } catch {
      return new Response(null, { status: 404 })
    }
  })
  function isRemotePosixPath(value) {
    if (
      typeof value !== 'string' ||
      !value.trim() ||
      value.includes('\0') ||
      /[\r\n]/.test(value) ||
      isUnsafeWindowsPath(value) ||
      /^[A-Za-z]:[\\/]/.test(value)
    )
      return false
    if (value.startsWith('remote:') || value.startsWith('~/') || value.startsWith('/tmp/jarvis-remote-uploads'))
      return true
    if (value.startsWith('/')) {
      return process.platform === 'win32' || !fs.existsSync(value)
    }
    return false
  }
  function verifyGrantedLocalUpload(chatId, rawPath) {
    if (
      typeof rawPath !== 'string' ||
      !rawPath.trim() ||
      rawPath.includes('\0') ||
      /[\r\n]/.test(rawPath) ||
      isUnsafeWindowsPath(rawPath)
    ) {
      throw Error('不安全或无效的文件路径。')
    }
    if (!path.isAbsolute(rawPath)) throw Error('请选择绝对路径的本地文件。')
    const full = path.resolve(rawPath)
    if (isUnsafeWindowsPath(full)) throw Error('不安全或无效的文件路径。')
    let lst
    try {
      lst = fs.lstatSync(full)
    } catch {
      throw Error(reselect)
    }
    if (lst.isSymbolicLink() || !lst.isFile()) {
      throw Error('远端仅支持可读的普通文件，不能上传符号链接或文件夹。')
    }
    let real
    try {
      real = fs.realpathSync(full)
    } catch {
      throw Error(reselect)
    }
    if (real !== full || isUnsafeWindowsPath(real)) {
      throw Error(reselect)
    }
    const stamp = fileStamp(full)
    if (!stamp) throw Error(reselect)
    const live = grants.get(granted(chatId, full))
    if (live) {
      if (live !== stamp) throw Error(reselect)
      return { localPath: full, size: lst.size }
    }
    const stored = store.attachmentStamp?.(chatId, digest(full))
    if (stored) {
      if (stored !== stamp) throw Error(reselect)
      grants.set(granted(chatId, full), stamp)
      return { localPath: full, size: lst.size }
    }
    const pendingPaste = pendingPastes.get(full)
    if (pendingPaste) {
      if (pendingPaste !== stamp) {
        pendingPastes.delete(full)
        throw Error(reselect)
      }
      grant(full, chatId)
      return { localPath: full, size: lst.size }
    }
    const pendingPick = pendingPicks.get(full)
    if (pendingPick) {
      if (pendingPick !== stamp) {
        pendingPicks.delete(full)
        throw Error(reselect)
      }
      grant(full, chatId)
      return { localPath: full, size: lst.size }
    }
    throw Error(reselect)
  }
  function verifyRemoteAttachment({ file, chatId }) {
    const chat = store.chat(chatId)
    if (!chat?.host || chat.mobile) throw Error('无效的远端会话')
    if (isRemotePosixPath(file)) return file
    return verifyGrantedLocalUpload(chatId, file).localPath
  }
  async function remoteUpload({ chatId, sessionId, files: inputFiles, file } = {}) {
    const remote = typeof getRemote === 'function' ? getRemote() : null
    if (!remote || typeof remote.uploadFile !== 'function') {
      throw Error('远端上传服务不可用。Remote upload service unavailable.')
    }
    if (!chatId || typeof chatId !== 'string') throw Error('无效的远端会话')
    const chat = store.chat(chatId)
    if (!chat?.work || !chat.host || chat.mobile || chat.archived) {
      throw Error('仅允许向远端 Work 会话上传附件。')
    }
    if (typeof sessionId !== 'string' || !/^[A-Za-z0-9_-]{1,160}$/.test(sessionId)) {
      throw Error('无效的远端会话 ID。')
    }
    const list = Array.isArray(inputFiles) ? inputFiles : file ? [file] : []
    if (!list.length) throw Error('请选择要上传的文件。')
    if (list.length > MAX_REMOTE_UPLOAD_FILES) {
      throw Error('最多 32 个附件。32 attachments maximum.')
    }
    let totalBytes = 0
    const validated = []
    for (const rawPath of list) {
      const item = verifyGrantedLocalUpload(chatId, rawPath)
      if (item.size > MAX_REMOTE_UPLOAD_FILE_BYTES) {
        throw Error('单个附件不能超过 25 MiB。Each attachment must be at most 25 MiB.')
      }
      totalBytes += item.size
      if (totalBytes > MAX_REMOTE_UPLOAD_TOTAL_BYTES) {
        throw Error('附件总大小不能超过 64 MiB。Attachments must total at most 64 MiB.')
      }
      validated.push(item)
    }
    const uploaded = []
    for (const item of validated) {
      const res = await remote.uploadFile(chat.host, {
        sessionId,
        localPath: item.localPath,
      })
      uploaded.push(res)
    }
    return { ok: true, files: uploaded }
  }
  async function handle(m, p) {
    if (m === 'paste') return paste(p)
    if (m === 'remoteUpload') return remoteUpload(p)
    const f = resolve(p)
    const stat = await fs.promises.stat(f, { bigint: m === 'save' })
    const ext = path.extname(f).slice(1).toLowerCase()
    if (m === 'reveal') {
      shell.showItemInFolder(f)
      return true
    }
    if (!stat.isFile()) throw Error('请选择普通文件')
    if (m === 'save') {
      const { filePath, canceled } = await dialog.showSaveDialog(window(), { defaultPath: path.basename(f) })
      if (canceled) return false
      return saveCopy(f, stat, filePath, () => {
        if (resolve(p) !== f) throw Error('save_changed')
      })
    }
    if (m === 'info') {
      const kind = fileKind(ext)
      const info = { file: f, name: path.basename(f), ext, size: stat.size, kind }
      if (kind === 'text' && p.content) {
        const handle = await fs.promises.open(f, 'r')
        try {
          const length = Math.min(stat.size, 4 * 1024 * 1024)
          const { buffer, bytesRead } = await handle.read(Buffer.alloc(length), 0, length, 0)
          info.truncated = stat.size > bytesRead
          info.content = new TextDecoder().decode(buffer.subarray(0, bytesRead), { stream: info.truncated })
        } finally {
          await handle.close()
        }
      }
      if (['image', 'video', 'audio', 'pdf'].includes(kind)) {
        const token = randomUUID()
        assets.set(token, { file: p.file, chatId: p.chatId, resolved: f })
        if (assets.size > 2048) assets.delete(assets.keys().next().value)
        info.url = 'jvasset://' + token + '/preview.' + ext
      }
      return info
    }
    throw Error('无效的文件操作')
  }
  return { handle, grant, resolve, paste, remoteUpload, verifyRemoteAttachment }
}
module.exports = { createFiles, fileKind, checkSelectedFile, isUnsafeWindowsPath }
