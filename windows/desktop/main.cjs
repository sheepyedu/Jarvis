'use strict'
const {
  app,
  BrowserWindow,
  ipcMain,
  session,
  protocol,
  shell,
  safeStorage,
  dialog,
  Notification,
  net,
  nativeTheme,
  systemPreferences,
  Menu,
  Tray,
} = require('electron')
const fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
const { pathToFileURL } = require('node:url')
const { createStore, createChats } = require('./chats.cjs')
const { readWorkLayout, saveWorkLayout } = require('./work-layout.cjs')
const { createFiles } = require('./files.cjs')
const { remoteHost, cliPath, isUnsafeWindowsPath } = require('./agents-platform.cjs')
const { normalizeHostProfile, migrateHostProfiles } = require('./agents-remote.cjs')
const {
  RemoteMediaRangeProxy,
  RemoteFilePreviewReader,
  RemoteThumbnailCache,
  createLiveRemoteFSBackend,
} = require('./remote-media-proxy.cjs')
const {
  createPeerCoordinator,
  readDocument,
  updateSection,
  ackDocument,
  exportBoardMarkdown,
} = require('./work-team.cjs')
const { createNotifications, shortcut, appId, attachWake } = require('./notifications.cjs')
function resolveSandboxMode({
  isPackaged = app.isPackaged,
  argv = process.argv,
  env = process.env,
  fixtureDir = __dirname,
} = {}) {
  if (!argv.includes('--jarvis-qa')) return false
  if (!isPackaged) return true
  return (
    env.JARVIS_ALLOW_PACKAGED_QA === '1' &&
    fs.existsSync(path.join(fixtureDir, 'agents-fixture.cjs'))
  )
}
const sandbox = resolveSandboxMode()
const qaDir = sandbox ? process.argv.find((s) => s.startsWith('--qa-root='))?.slice(10) : undefined
if (sandbox && (!qaDir || !path.isAbsolute(qaDir))) throw Error('Test runs require an isolated profile')
app.setName('Jarvis')
const root = sandbox ? path.resolve(qaDir) : path.join(app.getPath('userData'), 'Local')
fs.mkdirSync(root, { recursive: true })
if (sandbox) {
  for (const [name, sub] of [
    ['userData', 'app'],
    ['sessionData', 'session'],
    ['temp', 'temp'],
    ['crashDumps', 'dumps'],
    ['logs', 'logs'],
  ]) {
    const dir = path.join(root, sub)
    fs.mkdirSync(dir, { recursive: true })
    app.setPath(name, dir)
  }
}
app.setAppUserModelId(appId + (sandbox ? '.Tests' : ''))
protocol.registerSchemesAsPrivileged([
  {
    scheme: 'jvasset',
    privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true, corsEnabled: true },
  },
])
const dist = path.join(__dirname, '../dist')
const index = path.join(dist, 'index.html'),
  origin = pathToFileURL(index).href
const resources = app.isPackaged ? process.resourcesPath : path.join(__dirname, '..')
const icon = path.join(dist, 'icons', 'jarvis.png')
let notifications,
  noticeShortcut,
  detachWake,
  nativeWork,
  remoteMediaProxy,
  remoteFileReader,
  remoteThumbnailCache,
  peerCoordinator
let syncingDreamPrefs = false
const peerQueues = new Map() // chatId -> Array<{ prompt, resolveReceipt }>
function drainPeerQueue(chatId) {
  const q = peerQueues.get(chatId)
  if (!q || !q.length || !chats || chats.running.has(chatId)) return
  const next = q.shift()
  if (!q.length) peerQueues.delete(chatId)
  next.resolveReceipt({ status: 'running' })
  chats
    .dispatch({ chatId, prompt: next.prompt })
    .then(
      (r) => next.resolveReceipt({ status: 'done', reply: r?.text || '' }),
      (err) => next.resolveReceipt({ status: 'failed', error: String(err?.message || err) }),
    )
    .finally(() => {
      setTimeout(() => drainPeerQueue(chatId), 20)
    })
}
function remoteServerId(host) {
  if (!host || typeof host !== 'object') return ''
  return host.id || JSON.stringify([host.host, host.user, host.port, host.identityFile, host.cwd])
}
let dreamRunning = false,
  win,
  store,
  life,
  agents,
  connectors,
  chats,
  files,
  tray,
  phone,
  voice,
  closing = false
function show() {
  if (win && !win.isDestroyed()) {
    if (win.isMinimized()) win.restore()
    win.show()
    win.focus()
  }
}
const rendererTerminals = new Set()
function detachRenderer() {
  notifications?.detach()
  voice?.endDesktop?.()
  for (const id of rendererTerminals) {
    agents.handle('terminalStop', { id }).catch(() => {})
  }
  rendererTerminals.clear()
}
function emit(topic, payload) {
  if (topic === 'terminal' && payload.type === 'exit') rendererTerminals.delete(payload.id)
  if (!closing) {
    if (topic === 'chats') {
      nativeWork?.invalidate()
      if (peerQueues.size && chats) {
        queueMicrotask(() => {
          for (const cid of Array.from(peerQueues.keys())) {
            if (!chats.running.has(cid)) drainPeerQueue(cid)
          }
        })
      }
    }
    if (topic === 'remote.state' && payload?.host) {
      const serverID = remoteServerId(payload.host)
      if (serverID) {
        if (
          payload.enabled === false ||
          ['failed', 'authRequired', 'hostKeyChanged', 'serverReplaced', 'reconnecting'].includes(payload.phase)
        ) {
          remoteMediaProxy?.invalidateServer(serverID)
          remoteThumbnailCache?.clear()
        } else if (payload.phase === 'connected' && payload.serverInstanceId) {
          remoteMediaProxy?.invalidateServer(serverID, payload.serverInstanceId)
        }
      }
    }
    // Explicitly opened native history and replies stay out of the phone
    // replication layer, connector hooks and ordinary Jarvis chat stream.
    if (!topic.startsWith('native.')) phone?.observe?.(topic, payload)
    if (topic === 'life.change' && payload?.kind?.startsWith('memory'))
      connectors?.observe?.('memory.changed')
    if (topic === 'life.dream' && payload && !dreamRunning) {
      dreamRunning = true
      connectors?.observe?.('dream.before_pass')
    }
    if (topic === 'life.dream' && !payload) dreamRunning = false
    if (topic === 'life.change' && payload?.kind === 'dream.commit')
      connectors?.observe?.('dream.after_commit')
  }
  if (!closing && win && !win.isDestroyed() && !win.webContents.isDestroyed())
    win.webContents.send('ui:' + topic, payload)
}
function notify(p) {
  if (closing) return false
  return notifications.submit(p)
}
function isLocked() {
  try {
    const state = require('electron').powerMonitor.getSystemIdleState(300)
    if (state === 'unknown') return false
    return state === 'locked'
  } catch {
    return false
  }
}
function fail(msg) {
  throw Error(msg)
}
async function openExternal(url) {
  const u = new URL(url)
  if (
    u.protocol !== 'https:' &&
    !(u.protocol === 'http:' && ['localhost', '127.0.0.1', '[::1]'].includes(u.hostname))
  )
    fail('仅支持安全网页链接')
  if (!sandbox) await shell.openExternal(u.href)
}
async function pick({ directory = false, multi = false, chatId } = {}) {
  const { canceled, filePaths } = await dialog.showOpenDialog(win, {
    properties: [directory ? 'openDirectory' : 'openFile', ...(multi ? ['multiSelections'] : [])],
  })
  if (canceled) return multi ? [] : null
  const chosen = filePaths.map((f) => (directory ? chats.grantCwd(f) : files.grant(f, multi ? chatId : null)))
  return multi ? chosen : chosen[0]
}
function systemTone() {
  if (process.platform !== 'win32') return ''
  try {
    const tint = systemPreferences.getAccentColor()
    return /^[0-9a-f]{8}$/i.test(tint) ? '#' + tint.slice(0, 6) : ''
  } catch {
    return ''
  }
}
const profile = require('./identity.cjs').identity(() => store, sandbox)
function bootstrap() {
  return {
    settings: store.prefs(),
    profile: profile.state(),
    account: agents?.codexAuthStatus?.() || null,
    build: 'Windows · R9',
    sandbox,
    host: os.hostname(),
    version: app.getVersion(),
    systemDark: nativeTheme.shouldUseDarkColors,
    systemTone: systemTone(),
    root,
  }
}
async function route(m, p) {
  if (m === 'bootstrap') return { ...bootstrap(), workLayout: readWorkLayout(store) }
  if (m === 'appArtwork') {
    if (sandbox || process.platform !== 'win32') return {}
    const result = {}
    const { desktopExecutable }=require('./agents-platform.cjs')
    await Promise.all(['codex','claude','dsh','antigravity'].map(async agent=>{
      try {
        const info=await agents.handle('config',{agent})
        const exe=desktopExecutable(agent,info.desktopPath)
        if(!exe || !/^[A-Za-z]:[\\/]/.test(exe)) return
        const img=await app.getFileIcon(exe,{size:'large'})
        if(!img.isEmpty()) result[agent]=img.toDataURL()
      } catch { /* Unavailable app icons use the bundled logo. */ }
    }))
    return result
  }
  if (m === 'permissions.status') {
    let microphone = 'unknown'
    if (!sandbox) {
      try { microphone = systemPreferences.getMediaAccessStatus('microphone') } catch {}
    }
    return { microphone }
  }
  if (m === 'permissions.microphone') {
    if (!sandbox && process.platform === 'win32') await shell.openExternal('ms-settings:privacy-microphone')
    return !sandbox && process.platform === 'win32'
  }
  if (m === 'identity.refresh' || m === 'identity.disconnect') {
    if (m === 'identity.refresh') await profile.refresh()
    else profile.disconnect()
    emit('preferences', bootstrap())
    return profile.state()
  }
  if (m === 'inbox.ready') {
    notifications.ready()
    return true
  }
  if (m === 'inbox.list') return notifications.items()
  if (m === 'inbox.read') return notifications.read(p.id, p.all === true)
  if (m === 'inbox.resolve') return notifications.resolve(p.id)
  if (m === 'inbox.settings') return { ...notifications.status(), shortcut: noticeShortcut.status() }
  if (m === 'inbox.install') return noticeShortcut.install()
  if (m === 'inbox.system') {
    if (!sandbox && process.platform === 'win32') await shell.openExternal('ms-settings:notifications')
    return !sandbox && process.platform === 'win32'
  }
  if (m === 'inbox.test') {
    if (!store.prefs().notify) throw Error('notifications_disabled')
    return notify({
      kind: 'test',
      title: 'Jarvis',
      body: store.prefs().lang === 'en' ? 'Test notification' : '测试通知',
    })
  }
  if (m === 'work.saveLayout') return saveWorkLayout(store, p)
  if (m === 'preferences') {
    const a = store.prefs()
    for (const k of Object.keys(a)) if (Object.hasOwn(p, k)) a[k] = p[k]
    if (!['zh', 'en'].includes(a.lang) || !['light', 'dark', 'system'].includes(a.theme))
      fail('Invalid settings')
    if (
      !['system', 'blue', 'violet', 'jade', 'coral', 'graphite'].includes(a.tone) ||
      !Number.isInteger(a.sidebarWidth) ||
      a.sidebarWidth < 204 ||
      a.sidebarWidth > 420
    )
      fail('Invalid appearance settings')
    if (Object.hasOwn(p, 'sidebar')) {
      const valid = [
        'chat',
        'memory',
        'connectors',
        'work',
        'memory.people',
        'memory.projects',
        'memory.tasks',
        'memory.knowledge',
        'memory.life',
      ]
      if (
        !Array.isArray(p.sidebar) ||
        !p.sidebar.includes('chat') ||
        p.sidebar.some((id) => !valid.includes(id)) ||
        new Set(p.sidebar).size !== p.sidebar.length
      )
        fail('Invalid sidebar layout')
    }
    if (typeof a.notify !== 'boolean' || typeof a.notificationDetails !== 'boolean')
      fail('Invalid notification preference')
    a.hosts = migrateHostProfiles(a.hosts).hosts.map((h) => normalizeHostProfile(h))
    if (Object.hasOwn(p, 'name') && (typeof p.name !== 'string' || p.name.trim().length > 100))
      fail('Invalid display name')
    const dreamPatch = {}
    if (Object.hasOwn(p, 'lang')) dreamPatch.english = p.lang === 'en'
    if (Object.hasOwn(p, 'notify')) dreamPatch.notifications = a.notify
    if (Object.hasOwn(p, 'notificationDetails')) dreamPatch.notificationDetails = a.notificationDetails
    if (Object.keys(dreamPatch).length) {
      syncingDreamPrefs = true
      try {
        await life.handle('dream.config', dreamPatch)
      } finally {
        syncingDreamPrefs = false
      }
    }
    // Language synchronization can yield to another write, e.g. a sidebar drag.
    // Only apply the requested, validated fields to the latest settings.
    const latest = store.prefs()
    if (Object.hasOwn(p, 'name')) {
      profile.rename(p.name.trim())
    }
    for (const k of Object.keys(latest)) if (Object.hasOwn(p, k)) latest[k] = a[k]
    latest.name = profile.display()
    store.put('settings', latest)
    emit('preferences', bootstrap())
    return latest
  }
  if (m === 'window') {
    if (p.action === 'close') win.close()
    if (p.action === 'min') win.minimize()
    if (p.action === 'max') win.isMaximized() ? win.unmaximize() : win.maximize()
    if (p.action === 'background') win.hide()
    return
  }
  if (m === 'commands.files' || m === 'commands.select') {
    const c=store.chat(p.id)
    const result=await require('./command-library.cjs').workspace(c,{root,sandbox},p.parts,m==='commands.select')
    const latest=store.chat(p.id)
    if(latest.cwd!==c.cwd||latest.host||latest.mobile||latest.archived) fail('Workspace changed')
    return m==='commands.select'?files.grant(result,c.id):result
  }
  if (m === 'commands.skills' || m === 'commands.diff') {
    const lib = require('./command-library.cjs')
    if (m === 'commands.diff') return lib.diff(store.chat(p.id), { root, sandbox })
    const validAgents = ['codex', 'claude', 'dsh', 'antigravity']
    const requestedAgent = typeof p.agent === 'string' && validAgents.includes(p.agent) ? p.agent : null
    const targetChat = p.id ? store.chat(p.id) : { agent: requestedAgent || store.prefs().agent }
    const staticCmds = await lib.commands(targetChat, { root, sandbox })
    const dynamicCmds = agents?.providerCommands?.(p.id, targetChat.agent) || []
    if (!dynamicCmds.length) return staticCmds
    const seen = new Set(staticCmds.map((c) => c.name.toLowerCase()))
    const merged = [...staticCmds]
    for (const cmd of dynamicCmds) {
      if (!seen.has(cmd.name.toLowerCase())) {
        seen.add(cmd.name.toLowerCase())
        merged.push(cmd)
      }
    }
    return merged
  }
  if (m === 'pick') return pick(p)
  if (m === 'open') return openExternal(p.url)
  if (m === 'showData') {
    shell.showItemInFolder(path.join(root, 'Jarvis.db'))
    return
  }
  if (m === 'about')
    return { versions: { electron: process.versions.electron, os: os.release(), platform: process.platform } }
  const dot = m.indexOf('.'),
    ns = m.slice(0, dot),
    method = m.slice(dot + 1)
  if (ns === 'native') return nativeWork.handle(method, p)
  if (ns === 'files') return files.handle(method, p)
  if (ns === 'remote') {
    if (method === 'wake') return agents.wakeRemote()
    if (method === 'mediaClose') {
      if (typeof p.token === 'string' && p.token) remoteMediaProxy?.unregister(p.token)
      return true
    }
    const host = p.host || (p.chatId ? store.chat(p.chatId).host : null)
    if (!host) fail('Missing remote host')
    const resolveRemoteContext = async () => {
      const saved = agents.remote.validateHost(host)
      const tunnel = await agents.remote.openDaemonTunnel(saved, { deployIfMissing: false })
      const hostState = agents.remote.getHostState(saved)
      const serverInstanceID =
        p.serverInstanceID || tunnel?.serverInstanceId || hostState?.serverInstanceId
      if (!serverInstanceID) fail('远端服务实例不可用')
      const rawWs = p.workspacePath || saved.cwd || '~'
      const workspacePath = rawWs === '.' ? '~' : rawWs
      return {
        saved,
        context: {
          serverID: remoteServerId(saved),
          serverInstanceID,
          workspacePath,
        },
      }
    }
    if (method === 'mediaUrl') {
      if (!remoteMediaProxy) fail('Remote media proxy unavailable')
      const { saved, context } = await resolveRemoteContext()
      const registered = await remoteMediaProxy.register(context, p.path, p.filename)
      let stat = null
      try {
        stat = await agents.remote.fsStat(saved, p.path, { expectedInstance: context.serverInstanceID })
      } catch {}
      return { ...registered, stat }
    }
    if (method === 'thumbnail') {
      if (!remoteThumbnailCache) fail('Remote thumbnail unavailable')
      const { context } = await resolveRemoteContext()
      const { data, dims, stat } = await remoteThumbnailCache.loadImage(context, p.path)
      return {
        mime: stat.mime,
        dataUrl: `data:${stat.mime};base64,${data.toString('base64')}`,
        width: dims.width,
        height: dims.height,
        size: stat.size,
        name: path.posix.basename(stat.path),
        kind: stat.kind,
      }
    }
    if (method === 'download') {
      if (!remoteFileReader) fail('Remote download unavailable')
      const { context } = await resolveRemoteContext()
      const defaultName = path.posix.basename(String(p.path || 'download'))
      const { filePath, canceled } = await dialog.showSaveDialog(win, { defaultPath: defaultName })
      if (canceled || !filePath) return false
      if (isUnsafeWindowsPath(filePath)) fail('save_invalid')
      await remoteFileReader.download(context, p.path, filePath)
      return true
    }
    if (method === 'read') {
      if (!remoteFileReader) fail('Remote preview unavailable')
      const { context } = await resolveRemoteContext()
      const { data, stat } = await remoteFileReader.readAll(context, p.path, 4 * 1024 * 1024)
      const isText = stat.kind === 'text' || /^text\//i.test(stat.mime)
      return {
        stat,
        ...(isText ? { content: data.toString('utf8') } : { base64: data.toString('base64') }),
      }
    }
    if (method === 'fsList') return agents.remote.fsList(host, p.path || '~')
    if (method === 'fsStat') return agents.remote.fsStat(host, p.path)
    if (method === 'history') return agents.remote.agentEvents(host, p)
    if (method === 'event') return agents.remote.agentEvent(host, p.sessionId, p.seq)
    if (method === 'state') return agents.remote.getHostState(host)
    fail('Unsupported remote operation ' + method)
  }
  if (ns === 'board') {
    const all = store.get('boards', [])
    const group = all.find((b) => b.id === p.id)
    if (!group) fail('协作组不存在')
    if (method === 'read') return readDocument(group, p)
    if (method === 'export') return { markdown: exportBoardMarkdown(group, p.document || group.id) }
    if (method === 'ack') {
      const res = ackDocument(group, {
        document: p.document || group.id,
        actor: p.actor || store.prefs().name || 'local',
        through: p.through,
      })
      store.put('boards', all)
      emit('chats', {})
      return res
    }
    if (method === 'updateSection') {
      try {
        const res = updateSection(group, {
          document: p.document || group.id,
          section: p.section,
          base: p.base,
          body: p.body,
          append: p.append === true,
          author: p.author || store.prefs().name || 'User',
          request: p.request,
        })
        store.put('boards', all)
        emit('chats', {})
        return res
      } catch (err) {
        if (err?.code === 'section_version_conflict') {
          return {
            ok: false,
            conflict: true,
            code: err.code,
            section: err.section,
            expectedRev: err.expectedRev,
            actualBase: err.actualBase,
            currentBody: err.currentBody,
            currentAuthor: err.currentAuthor,
            currentUpdatedAt: err.currentUpdatedAt,
          }
        }
        throw err
      }
    }
    fail('Unsupported board operation ' + method)
  }
  if (ns === 'team' && method === 'peer') {
    if (!peerCoordinator) fail('Peer coordinator unavailable')
    const sender = store.chat(p.chatId)
    return peerCoordinator.handlePeerTool(sender, p.tool || 'jarvis_team', p.arguments || p)
  }
  if (ns === 'agents') {
    if (
      ![
        'status',
        'terminalStart',
        'terminalInput',
        'terminalSize',
        'terminalStop',
        'terminalEnd',
        'terminalLog',
        'remoteState',
        'remoteRuntimeState',
        'remoteInstall',
        'remoteCheck',
        'remoteForget',
        'remoteProbe',
        'remoteTest',
        'remoteWake',
        'desktop',
        'configure',
        'config',
        'settings',
        'setPath',
        'models',
        'modelCatalog',
        'providerCommands',
      ].includes(method)
    )
      fail('Operation not available')
    if (method === 'terminalStart') {
      const c = store.chat(p.chatId)
      const orca = p.agent === 'orca'
      if (
        !c.work ||
        c.mobile ||
        c.archived ||
        (p.agent && p.agent !== c.agent && (!orca || c.host)) ||
        (p.cwd || '') !== (c.cwd || '') ||
        !require('node:util').isDeepStrictEqual(p.host || null, c.host || null) ||
        p.access !== (orca ? 'read' : c.access) ||
        rendererTerminals.has(p.id)
      )
        fail('Invalid terminal context')
      rendererTerminals.add(p.id)
      try {
        const result = await agents.handle(method, p)
        if (!rendererTerminals.has(p.id)) await agents.handle('terminalStop', { id: p.id })
        return result
      } catch (e) {
        rendererTerminals.delete(p.id)
        throw e
      }
    }
    if (method.startsWith('terminal') && !rendererTerminals.has(p.id)) return false
    if (method === 'terminalStop') rendererTerminals.delete(p.id)
    if (method === 'configure' || method === 'setPath') {
      const saved = await agents.handle(method, p)
      nativeWork.invalidate(p.agent)
      emit('native.config', { agent: p.agent })
      emit('preferences', bootstrap())
      return saved
    }
    if (method === 'remoteForget') {
      const res = await agents.handle(method, p)
      const serverID = remoteServerId(p.host)
      if (serverID) remoteMediaProxy?.invalidateServer(serverID)
      remoteThumbnailCache?.clear()
      return res
    }
    return agents.handle(method, p)
  }
  if (ns === 'chat') {
    if (method === 'create' && (p.parent || p.mobile)) fail('Internal operation')
    if (method === 'send' && (p.scheduleId || p.mobile || p.queuedId || p.workBinding))
      fail('Internal operation')
    if (method === 'send' || method === 'queue' || method === 'edit') {
      const attachments = method === 'edit' ? p.patch.draftAttachments : p.attachments
      const targetId = p.chatId || p.id
      const targetChat = targetId ? store.chat(targetId) : null
      for (const file of attachments || []) {
        if (targetChat?.host) {
          files.verifyRemoteAttachment({ file, chatId: targetChat.id })
        } else {
          files.resolve({ file, chatId: targetId })
        }
      }
    }
    if (method === 'transfer') {
      const original = store.chat(p.id)
      if (original.work || original.mobile || original.host || !Array.isArray(p.files))
        fail('Cannot transfer this chat')
      const selected = p.files.map((file) => files.resolve({ file, chatId: original.id }))
      // Hand over only the explicit draft and selected files. Never inherit
      // home history, private-memory access or a native agent session.
      const work = chats.create({
        work: true,
        agent: original.agent,
        scope: original.scope === 'none' ? 'none' : 'work',
        access: 'read',
      })
      selected.forEach((file) => files.grant(file, work.id))
      return chats.edit(work.id, { draft: String(p.text || ''), draftAttachments: selected })
    }
    if (method === 'branch') {
      const copy = await chats.handle(method, p)
      for (const file of copy.draftAttachments || []) {
        try {
          files.resolve({ file, chatId: p.id })
          files.grant(file, copy.id)
        } catch {}
      }
      return copy
    }
    return chats.handle(method, p)
  }
  if (ns === 'life' && method !== 'event.ingest') return life.handle(method, p)
  if (ns === 'connectors' && method !== 'activity') return connectors.handle(method, p)
  if (ns === 'phone' && phone) return phone.handle(method, p)
  if (ns === 'voice' && voice) return voice.handle(method, p)
  fail('Unsupported action ' + m)
}
async function start() {
  const trusted = (sender) => sender === win?.webContents && sender.getURL() === origin
  session.defaultSession.setPermissionCheckHandler(
    (sender, permission) => trusted(sender) && !sandbox && permission === 'media',
  )
  session.defaultSession.setPermissionRequestHandler((sender, permission, respond, details) => {
    respond(
      trusted(sender) &&
        !sandbox &&
        permission === 'media' &&
        !!details.mediaTypes?.length &&
        details.mediaTypes.every((t) => t === 'audio'),
    )
  })
  store = createStore(root, safeStorage)
  const bootPrefs = store.prefs()
  if (Array.isArray(bootPrefs.hosts) && bootPrefs.hosts.length) {
    try {
      const { hosts: migratedHosts, migrated } = migrateHostProfiles(bootPrefs.hosts)
      if (migrated) store.put('settings', { ...bootPrefs, hosts: migratedHosts })
    } catch {}
  }
  files = createFiles({
    root,
    store,
    shell,
    dialog,
    window: () => win,
    protocol,
    net,
    getRemote: () => agents?.remote,
  })
  notifications = createNotifications({
    store,
    Notification,
    emit,
    phone: (p) => phone?.notify?.(p),
    show,
    icon,
    sandbox,
    locked: isLocked,
  })
  noticeShortcut = shortcut({
    shell,
    exe: process.execPath,
    folder: sandbox
      ? path.join(root, 'Shortcuts')
      : () => path.join(app.getPath('appData'), 'Microsoft', 'Windows', 'Start Menu', 'Programs'),
    sandbox,
  })
  const deps = {
    isLocked,
    idleSeconds: () => require('electron').powerMonitor.getSystemIdleTime(),
    root,
    resources,
    sandbox,
    emit,
    getSecret: store.getSecret,
    setSecret: store.setSecret,
    notify,
    openExternal,
    pick,
    python: path.join(resources, 'runtime', 'python.exe'),
    service: path.join(resources, 'service'),
    codexExe: async () => {
      const config = await agents.handle('config', { agent: 'codex' })
      if (config?.path) return config.path
      const c = cliPath('codex')
      return c && !c.args.length ? c.file : null
    },
  }
  agents = require('./agents.cjs').createAgents({ ...deps, store })
  const remoteFsBackend = createLiveRemoteFSBackend(agents.remote, store)
  remoteMediaProxy = new RemoteMediaRangeProxy(remoteFsBackend)
  remoteFileReader = new RemoteFilePreviewReader(remoteFsBackend)
  remoteThumbnailCache = new RemoteThumbnailCache(remoteFsBackend)
  connectors = await require('./source-worker.cjs').startWorker({
    ...deps,
    getLife: () => life,
    powerMonitor: require('electron').powerMonitor,
    chooseSave: async (opts) => {
      const r = await dialog.showSaveDialog(win, opts)
      return r.canceled ? null : r.filePath
    },
  })
  life = require('./life.cjs').createLife({
    ...deps,
    agents,
    connectors,
    scheduleBinding: (id) => chats.scheduleBinding(id),
    dispatch: (p) => chats.dispatch(p),
    homeScope: () => store.prefs().homeScope,
    onNotificationsChange: (enabled) => {
      if (syncingDreamPrefs) return
      const cur = store.prefs()
      if (cur.notify !== enabled) {
        store.put('settings', { ...cur, notify: !!enabled })
        emit('preferences', bootstrap())
      }
    },
  })
  detachWake = attachWake(require('electron').powerMonitor, () => {
    life.tick()
    agents?.wakeRemote?.().catch(() => {})
  })
  const services = { ...deps, store, life, agents, connectors }
  chats = createChats({
    ...services,
    enforceCwdGrant: true,
    getPeerCoordinator: () => peerCoordinator,
  })
  peerCoordinator = createPeerCoordinator({
    store,
    boards: () => store.get('boards', []),
    saveBoards: (all) => {
      store.put('boards', all)
      emit('chats', {})
    },
    running: chats.running,
    deliverMessage: (targetChat, receipt, resolveReceipt) => {
      const prompt = `[Peer message from ${receipt.from_name} (${receipt.from_host})]\n${receipt.message}`
      const enqueue = () => {
        let q = peerQueues.get(targetChat.id)
        if (!q) {
          q = []
          peerQueues.set(targetChat.id, q)
        }
        q.push({ prompt, resolveReceipt })
      }
      if (chats.running.has(targetChat.id)) {
        enqueue()
        return { status: 'queued' }
      }
      chats
        .dispatch({ chatId: targetChat.id, prompt })
        .then(
          (r) => resolveReceipt({ status: 'done', reply: r?.text || '' }),
          (err) => {
            if (String(err?.message || '').includes('已有任务正在进行')) {
              enqueue()
              resolveReceipt({ status: 'queued' })
              return
            }
            resolveReceipt({ status: 'failed', error: String(err?.message || err) })
          },
        )
        .finally(() => {
          setTimeout(() => drainPeerQueue(targetChat.id), 20)
        })
      return { status: 'running' }
    },
  })
  nativeWork = require('./native-work.cjs').createNativeWork({
    store,
    agents,
    catalog: require('./desktop-catalog.cjs').createCatalog({ root, sandbox, store }),
    emit,
  })
  if (fs.existsSync(path.join(__dirname, 'phone.cjs')))
    phone = require('./phone.cjs').createPhone({ ...services, chats, getVoice: () => voice })
  if (fs.existsSync(path.join(__dirname, 'voice.cjs')))
    voice = require('./voice.cjs').createVoice({ ...services, chats })
  ipcMain.on('attach', (e, chatId, file) => {
    if (trusted(e.sender) && e.senderFrame === win.webContents.mainFrame) {
      try {
        files.grant(file, chatId)
      } catch {}
    }
  })
  ipcMain.handle('jarvis-call', async (e, m, p) => {
    try {
      if (!trusted(e.sender) || e.senderFrame !== win.webContents.mainFrame) fail('Forbidden')
      return { data: await route(m, p || {}) }
    } catch (error) {
      return { error: String(error.message || error) }
    }
  })
  Menu.setApplicationMenu(null)
  win = new BrowserWindow({
    width: 1390,
    height: 915,
    minWidth: 900,
    minHeight: 620,
    icon,
    show: false,
    backgroundColor: '#242425',
    title: 'Jarvis',
    frame: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.cjs'),
      contextIsolation: true,
      sandbox: true,
      nodeIntegration: false,
      webSecurity: true,
      webviewTag: false,
    },
  })
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', (e) => e.preventDefault())
  win.webContents.on('will-attach-webview', (e) => e.preventDefault())
  win.on('close', (e) => {
    if (!closing && !sandbox && tray) {
      e.preventDefault()
      win.hide()
    }
  })
  if (!sandbox) {
    tray = new Tray(icon)
    tray.setToolTip('Jarvis')
    tray.on('click', show)
    tray.setContextMenu(
      Menu.buildFromTemplate([
        { label: 'Jarvis', click: show },
        { label: store.prefs().lang === 'zh' ? '退出' : 'Quit', click: () => app.quit() },
      ]),
    )
  }
  win.on('hide', () => voice?.endDesktop?.())
  win.webContents.on('render-process-gone', detachRenderer)
  win.webContents.on('did-start-navigation', (details) => {
    if (details.isMainFrame && !details.isSameDocument) detachRenderer()
  })
  win.once('ready-to-show', () => win.show())
  if (process.platform === 'win32')
    systemPreferences.on('accent-color-changed', () => emit('preferences', bootstrap()))
  nativeTheme.on('updated', () => emit('preferences', bootstrap()))
  await win.loadFile(index)
  if (voice && !sandbox) {
    const warmTimer = setTimeout(() => {
      try {
        voice?.warmUpIfIdle?.()
      } catch {}
    }, 1500)
    warmTimer.unref?.()
  }
}
if (!app.requestSingleInstanceLock({path:process.execPath})) app.quit()
else {
  app.on('second-instance', (_, __, ___, extra) => {
    show()
    if (extra?.path && extra.path !== process.execPath && win && !sandbox) {
      const en = store?.prefs().lang === 'en'
      dialog.showMessageBox(win, { type: 'info', title: 'Jarvis · Windows R9',
        message: en ? 'Jarvis is already running from another folder.' : 'Jarvis 已从另一个目录启动。',
        detail: (en ? 'Running from ' : '当前运行位置 ') + process.execPath +
          (en ? '\nQuit Jarvis before switching versions.' : '\n切换版本前请先完全退出当前 Jarvis。') })
    }
  })
  app.on('window-all-closed', () => app.quit())
  app.on('before-quit', (e) => {
    if (closing) return
    closing = true
    detachWake?.()
    nativeWork?.dispose()
    notifications?.dispose()
    tray?.destroy()
    phone?.dispose()
    voice?.dispose()
    life?.dispose()
    agents?.dispose()
    remoteMediaProxy?.close().catch(() => {})
    if (connectors) {
      e.preventDefault()
      connectors
        .dispose()
        .catch(() => {})
        .finally(() => {
          if (!chats?.running.size) store?.close()
          app.quit()
        })
    }
  })
  app
    .whenReady()
    .then(start)
    .catch((e) => {
      if (sandbox) fs.writeFileSync(path.join(root, 'startup-error.log'), e.stack || String(e))
      else dialog.showErrorBox('Jarvis', e.message)
      app.exit(1)
    })
}
module.exports = { resolveSandboxMode }
