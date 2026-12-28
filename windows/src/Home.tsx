import React, { useCallback, useEffect, useId, useMemo, useRef, useState } from 'react'
import {
  ChevronDown,
  Columns2,
  Users,
  Sparkles,
  ArrowUp,
  AudioLines,
  ArrowUpRightFromSquare,
  Sunrise,
  CircleCheck,
  BookMarked,
  Paperclip,
  ShieldCheck,
  SquarePen,
  FileText,
  Lock,
  LockOpen,
  X,
  Zap,
  Check,
} from 'lucide-react'
import { Logo, Modal, useApp } from './Shared'
import { AuroraOrbit } from './AuroraOrbit'
import './HomeParity.css'
import { useCommands, parseCommand, unavailable, timerDraft, nativeCommand } from './Commands'
import {
  useInlineMention,
  ScheduleEditorModal,
  ModelPickerModal,
  normalizeModelCatalog,
  supportsFastTier,
  effortLabel,
} from './CommandPanel'
import { MemoryChooser } from './MemoryChooser'
import { VoiceRibbonBar, VoiceLandingEmblem, useVoiceDock } from './Voice'
import { basename, call, labels, navigate, on, run, toast } from './api'

type LandingFile = {
  id: string
  name: string
  path?: string
  parts?: string[]
  fileObj?: File
}

const homeSentHistory: string[] = []

function PrismOrb({ engaged }: { engaged: boolean }) {
  return (
    <div className={'aurora-prism' + (engaged ? ' engaged' : '')} aria-hidden="true">
      <span className="aurora-prism-halo" />
      <span className="aurora-prism-ribbon r1" />
      <span className="aurora-prism-ribbon r2" />
      <span className="aurora-prism-ribbon r3" />
      <span className="aurora-prism-core" />
    </div>
  )
}

function GatheringBook({ animate }: { animate: boolean }) {
  return (
    <span className={'gathering-book' + (animate ? ' is-gathering' : '')} data-qa="home-book" aria-hidden="true">
      <span className="gb-stage">
        <span className="gb-cover-back" />
        <span className="gb-block" />
        <span className="gb-leaf l1" />
        <span className="gb-leaf l2" />
        <span className="gb-leaf l3" />
        <span className="gb-cover-front">
          <span className="gb-spine" />
          <span className="gb-spark" />
        </span>
      </span>
    </span>
  )
}

function clipboardImages(data: DataTransfer | null): File[] {
  if (!data) return []
  const found: File[] = []
  if (data.items?.length) {
    for (const item of Array.from(data.items)) {
      if (item.kind === 'file' && item.type.startsWith('image/')) {
        const f = item.getAsFile()
        if (f) found.push(f)
      }
    }
  }
  if (!found.length && data.files?.length) {
    for (const f of Array.from(data.files)) {
      if (f.type.startsWith('image/')) found.push(f)
    }
  }
  return found
}

function readBase64(file: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => {
      const result = String(reader.result || '')
      const comma = result.indexOf(',')
      resolve(comma >= 0 ? result.slice(comma + 1) : result)
    }
    reader.onerror = () => reject(reader.error || new Error('Failed to read clipboard image'))
    reader.readAsDataURL(file)
  })
}

const openInChat = new Set([
  'speed',
  'usage',
  'mcp',
  'tools',
  'help',
  'context',
  'folder',
  'skills',
])

export type LandingDraft = { preserve: () => Promise<{ id: string }> | undefined }

export function Home({ draftRef, active = true }: { draftRef?: React.Ref<LandingDraft>; active?: boolean }) {
  const { t, boot, create, overlay, open } = useApp()
  const sparkleGradId = useId()
  const lang: 'zh' | 'en' = boot.settings.lang === 'en' ? 'en' : 'zh'
  const voiceDock = useVoiceDock()
  const rootRef = useRef<HTMLDivElement>(null)
  const [surfaceVisible, setSurfaceVisible] = useState(true)
  const [value, set] = useState('')
  const [caret, setCaret] = useState(0)
  const field = useRef<HTMLTextAreaElement>(null)
  const sending = useRef(false)
  const composing = useRef(false)
  const backgroundPress = useRef<{ x: number; y: number } | null>(null)
  const saving = useRef<Promise<{ id: string }> | null>(null)
  const [locked, lock] = useState(false)
  const unsent = useRef('')
  const recallIndexRef = useRef(-1)
  const heldDraftRef = useRef('')

  // Track enclosing <main aria-hidden> so inactive landing surfaces never keep Voice mounted.
  useEffect(() => {
    const mainEl = rootRef.current?.closest('main')
    if (!mainEl) {
      setSurfaceVisible(true)
      return
    }
    const sync = () => setSurfaceVisible(mainEl.getAttribute('aria-hidden') !== 'true')
    sync()
    const observer = new MutationObserver(sync)
    observer.observe(mainEl, { attributes: true, attributeFilter: ['aria-hidden'] })
    return () => observer.disconnect()
  }, [])

  const isActive = active && surfaceVisible

  // Keep landing composer options, memories and attachments intact until first send.
  const [landingAgent, setLandingAgent] = useState<string>(boot.settings.agent || 'codex')
  const [agentOverridden, setAgentOverridden] = useState(false)
  const [landingModel, setLandingModel] = useState('')
  const [landingEffort, setLandingEffort] = useState('')
  const [landingTier, setLandingTier] = useState('')
  const [landingAccess, setLandingAccess] = useState<'full' | 'read' | 'workspace'>('full')
  const [landingScope, setLandingScope] = useState<'all' | 'work' | 'none'>(() =>
    ['all', 'work', 'none'].includes(boot.settings.homeScope) ? boot.settings.homeScope : 'all',
  )
  const [landingMemories, setLandingMemories] = useState<any[]>([])
  const [landingFiles, setLandingFiles] = useState<LandingFile[]>([])
  const [landingModal, setLandingModal] = useState<'' | 'memory' | 'permissions' | 'model'>('')
  const [scheduleDraft, setScheduleDraft] = useState<any>(null)
  const [modelCatalog, setModelCatalog] = useState(() => normalizeModelCatalog(null, boot.settings.agent || 'codex'))
  const [defaultModel, setDefaultModel] = useState('')

  useEffect(() => {
    if (!agentOverridden && boot.settings.agent) {
      setLandingAgent(boot.settings.agent)
    }
  }, [boot.settings.agent, agentOverridden])

  useEffect(() => {
    const next = boot.settings.homeScope
    if (next === 'all' || next === 'work' || next === 'none') {
      setLandingScope(next)
    }
  }, [boot.settings.homeScope])

  const updateLandingScope = useCallback((nextScope: 'all' | 'work' | 'none') => {
    setLandingScope(nextScope)
    if (nextScope === 'none') setLandingMemories([])
    void run('preferences', { homeScope: nextScope })
  }, [])

  useEffect(() => {
    const onVoiceChatCreated = (ev: Event) => {
      const detail = (ev as CustomEvent)?.detail
      if (!detail) return
      const chatObj = detail.chat || (typeof detail === 'object' && detail.id ? detail : null)
      const chatId = typeof detail === 'string' ? detail : detail.chatId || chatObj?.id
      if (chatObj && chatObj.id) {
        open(chatObj)
      } else if (chatId) {
        window.dispatchEvent(new CustomEvent('navigate', { detail: { page: 'chat', chatId } }))
      }
    }
    window.addEventListener('voice-chat-created', onVoiceChatCreated)
    return () => window.removeEventListener('voice-chat-created', onVoiceChatCreated)
  }, [open])

  useEffect(() => {
    let live = true
    const load = () => {
      call('agents.config', { agent: landingAgent })
        .then((cfg) => {
          if (live) setDefaultModel(cfg?.model || '')
        })
        .catch(() => {
          if (live) setDefaultModel('')
        })
      call('agents.models', { agent: landingAgent, detailed: true })
        .then((res) => {
          if (live) setModelCatalog(normalizeModelCatalog(res, landingAgent))
        })
        .catch(() => {
          if (live) setModelCatalog(normalizeModelCatalog(null, landingAgent))
        })
    }
    load()
    const off = on('native.config', (e) => {
      if (!e?.agent || e.agent === landingAgent) load()
    })
    return () => {
      live = false
      off()
    }
  }, [landingAgent])

  const landingStateRef = useRef({
    landingAgent,
    landingModel,
    landingEffort,
    landingTier,
    landingAccess,
    landingScope,
    landingFiles,
    landingMemories,
  })
  landingStateRef.current = {
    landingAgent,
    landingModel,
    landingEffort,
    landingTier,
    landingAccess,
    landingScope,
    landingFiles,
    landingMemories,
  }

  function change(next: string) {
    if (saving.current) return
    unsent.current = next
    set(next)
  }

  async function resolveLandingAttachments(chatId: string, items: LandingFile[]) {
    const resolved: string[] = []
    for (const item of items) {
      if (item.parts?.length) {
        const file = await call('commands.select', { id: chatId, parts: item.parts })
        if (file) resolved.push(file)
      } else if (item.fileObj) {
        const file = (window as any).jarvis.path(item.fileObj, chatId)
        if (file) resolved.push(file)
      } else if (item.path) {
        resolved.push(item.path)
      }
    }
    return [...new Set(resolved)]
  }

  // A landing draft has no conversation ID. Give it its own chat only when
  // the landing surface would be replaced, never on each keystroke or option click.
  React.useImperativeHandle(
    draftRef,
    () => ({
      preserve() {
        if (saving.current) return saving.current
        const text = unsent.current
        const st = landingStateRef.current
        if (sending.current || (!text.trim() && !st.landingFiles.length && !st.landingMemories.length)) return
        lock(true)
        const pending = call('chat.create', {
          work: false,
          agent: st.landingAgent,
          access: st.landingAccess,
          scope: st.landingScope,
          model: st.landingModel,
          effort: st.landingEffort,
          ...(st.landingAgent === 'codex' && st.landingTier ? { tier: st.landingTier } : {}),
        })
          .then(async (chat) => {
            const paths = await resolveLandingAttachments(chat.id, st.landingFiles).catch(() => [])
            const draftReferences = st.landingMemories.map(({ id, version, title, isPrivate }) => ({
              id,
              version,
              title,
              isPrivate,
            }))
            const saved = await call('chat.edit', {
              id: chat.id,
              patch: {
                draft: text,
                ...(paths.length ? { draftAttachments: paths } : {}),
                ...(draftReferences.length ? { draftReferences } : {}),
              },
            })
            unsent.current = ''
            set('')
            setLandingFiles([])
            setLandingMemories([])
            return saved
          })
          .finally(() => {
            saving.current = null
            lock(false)
          })
        saving.current = pending
        return pending
      },
    }),
    [],
  )

  const toggleVoiceDock = useCallback(() => {
    if (voiceDock?.active || voiceDock?.finishingInChat) {
      voiceDock.close?.()
    } else if (typeof (voiceDock as any)?.open === 'function') {
      ;(voiceDock as any).open('', {
        agent: landingAgent,
        model: landingModel,
        effort: landingEffort,
        tier: landingTier,
        access: landingAccess,
        scope: landingScope,
      })
    } else if (typeof (voiceDock as any)?.toggle === 'function') {
      ;(voiceDock as any).toggle()
    } else {
      overlay('voice')
    }
  }, [
    voiceDock,
    overlay,
    landingAgent,
    landingModel,
    landingEffort,
    landingTier,
    landingAccess,
    landingScope,
  ])

  const submitRef = useRef<(overrideText?: string) => Promise<void>>(null)

  const virtualChat = useMemo(
    () => ({
      work: false,
      agent: landingAgent,
      model: landingModel,
      effort: landingEffort,
      tier: landingTier,
      access: landingAccess,
      scope: landingScope,
    }),
    [landingAgent, landingModel, landingEffort, landingTier, landingAccess, landingScope],
  )

  const palette = useCommands(
    virtualChat,
    landingAccess === 'full' && (landingAgent === 'codex' || landingAgent === 'dsh'),
    t,
    value,
    (v) => {
      change(v)
      setCaret(v.length)
      field.current?.focus()
    },
    (cmd) => {
      void submitRef.current?.(cmd)
    },
  )

  const mention = useInlineMention({
    chatId: undefined,
    disabled: locked,
    value,
    caret,
    t,
    onSelect: (item, tokenStart, tokenEnd) => {
      const nextText = value.slice(0, tokenStart) + value.slice(tokenEnd)
      change(nextText)
      setCaret(tokenStart)
      setLandingFiles((old) =>
        old.some((f) => f.parts?.join('/') === item.parts.join('/'))
          ? old
          : [...old, { id: 'mention:' + item.relPath, name: item.name, parts: item.parts }],
      )
      expand(true)
      requestAnimationFrame(() => {
        field.current?.focus()
        field.current?.setSelectionRange(tokenStart, tokenStart)
      })
    },
    onBrowse: () => {
      void pickLandingFiles()
    },
  })

  const board = () => window.dispatchEvent(new CustomEvent('jarvis:board'))

  async function pickLandingFiles() {
    if (locked) return
    const list = await run('pick', { multi: true })
    if (!Array.isArray(list) || !list.length) return
    setLandingFiles((old) => {
      const existing = new Set(old.map((f) => f.path).filter(Boolean))
      const fresh: LandingFile[] = list
        .filter((p) => !existing.has(p))
        .map((p) => ({ id: 'path:' + p, name: basename(p) || p, path: p }))
      return [...old, ...fresh]
    })
    expand(true)
    requestAnimationFrame(() => field.current?.focus())
  }

  async function sendNewHomeChat(prompt: string, opts: { goal?: boolean; send?: boolean; work?: boolean } = {}) {
    const st = landingStateRef.current
    const creationOpts: any = {
      agent: st.landingAgent,
      access: opts.work ? 'read' : st.landingAccess,
      scope: opts.work ? (st.landingScope === 'none' ? 'none' : 'work') : st.landingScope,
      model: st.landingModel,
      effort: st.landingEffort,
      ...(st.landingAgent === 'codex' && st.landingTier ? { tier: st.landingTier } : {}),
    }
    const created = await call('chat.create', { work: !!opts.work, ...creationOpts })
    const attachments = await resolveLandingAttachments(created.id, st.landingFiles).catch((err) => {
      toast(err)
      return []
    })
    if (opts.send === false) {
      await call('chat.edit', {
        id: created.id,
        patch: { draft: prompt, ...(attachments.length ? { draftAttachments: attachments } : {}) },
      })
      open(created)
      return created
    }
    open(created)
    try {
      await call('chat.send', {
        chatId: created.id,
        prompt,
        attachments,
        ...(!opts.work && !opts.goal && st.landingMemories.length
          ? { references: st.landingMemories.map(({ id, version }) => ({ id, version })) }
          : {}),
        ...(opts.goal ? { goal: prompt } : {}),
      })
    } catch (error) {
      await call('chat.edit', {
        id: created.id,
        patch: {
          draft: opts.goal ? '/goal ' + prompt : prompt,
          ...(attachments.length ? { draftAttachments: attachments } : {}),
        },
      })
      toast(error)
    }
    return created
  }

  async function submit(overrideText?: string) {
    const raw = overrideText !== undefined ? overrideText : value
    if (composing.current || sending.current || saving.current || !raw.trim()) return
    const cmd = parseCommand(raw.trim())
    const k = cmd?.name,
      arg = cmd?.arg || ''
    if (unavailable(k, palette.list, landingAgent))
      return toast(t('当前会话不支持此命令', 'Command unavailable in this conversation'))
    sending.current = true
    try {
      if (k === 'stop') return toast(t('没有运行中的任务', 'No task is running'))
      else if (k === 'fork') return toast(t('请先开始对话', 'Start a conversation first'))
      else if (k === 'voice') {
        toggleVoiceDock()
      } else if (k === 'memory') {
        expand(true)
        setLandingModal('memory')
      } else if (k === 'permissions') {
        expand(true)
        setLandingModal('permissions')
      } else if (k === 'model' || k === 'effort') {
        expand(true)
        setLandingModal('model')
      } else if (k === 'attach') {
        await pickLandingFiles()
      } else if (k === 'side') {
        if (!arg) return toast(t('请填写分支问题', 'Enter a side question'))
        if (!(await sendNewHomeChat(arg, { send: true }))) return
      } else if (k === 'settings' || k === 'login') overlay('settings', k === 'login' ? 'agents' : 'general')
      else if (k === 'resume' || k === 'search') overlay('search', arg)
      else if (k === 'agents') overlay('team')
      else if (k === 'board') board()
      else if (k === 'goal') {
        if (landingAccess !== 'full')
          return toast(t('首页目标需要完全访问权限', 'Home Goal requires Full access'))
        if (!arg) return toast(t('请输入目标。', 'Enter a goal.'))
        if (['pause', 'resume', 'clear', '暂停', '继续', '恢复', '清除'].includes(arg.toLowerCase()))
          return toast(t('请在目标所属会话中操作', 'Open the conversation that owns this goal'))
        if (!(await sendNewHomeChat(arg, { send: true, goal: true }))) return
      } else if (k === 'plan' || k === 'compact') {
        if (k === 'plan' && !arg) return toast(t('请填写要规划的任务', 'Enter the task to plan'))
        const prefix =
          k === 'plan'
            ? t(
                '请先拟定计划，等我确认再执行。',
                'Plan first. Wait for my confirmation before making changes.',
              )
            : t(
                '请把本轮上下文精简为决定、约束、已完成工作和下一步，不修改文件。',
                'Summarize decisions, constraints, work completed and next steps. Do not modify files.',
              )
        const expandedPrompt = [prefix, arg].filter(Boolean).join('\n')
        if (!(await sendNewHomeChat(expandedPrompt, { send: true }))) return
      } else if (['review', 'recap', 'todos', 'connectors', 'dream'].includes(k || ''))
        navigate(['review', 'recap'].includes(k || '') ? 'review' : k!)
      else if (k === 'todo') navigate('todos', { todo: true, text: arg })
      else if (k && landingAgent === 'antigravity' && nativeCommand(k)) {
        if (!arg && !['agy-customizations', 'antigravity-guide'].includes(k))
          return toast(t('请输入任务内容', 'Enter task details'))
        if (!(await sendNewHomeChat('/' + k + (arg ? ' ' + arg : ''), { send: true }))) return
      } else if (k === 'timer' || k === 'schedule') {
        const timer = timerDraft(arg)
        if (!timer) return toast(t('请输入有效的时间', 'Enter a valid duration'))
        setScheduleDraft({ ...timer, isTimer: k === 'timer' })
      } else if (k === 'work' || k === 'new' || k === 'clear') {
        if (!(await sendNewHomeChat(arg, { work: k === 'work', send: false }))) return
      } else if (k === 'mention') {
        expand(true)
        const next = '@' + arg
        change(next)
        setCaret(next.length)
        requestAnimationFrame(() => field.current?.focus())
        return
      } else if (k && !arg && openInChat.has(k)) {
        if (!palette.list.some((item) => item.name === k))
          return toast(t('当前会话不支持此命令', 'Command unavailable in this conversation'))
        const st = landingStateRef.current
        const creationOpts: any = {
          agent: st.landingAgent,
          access: st.landingAccess,
          scope: st.landingScope,
          model: st.landingModel,
          effort: st.landingEffort,
          ...(st.landingAgent === 'codex' && st.landingTier ? { tier: st.landingTier } : {}),
          initialCommand: k,
        }
        if (!(await create(false, creationOpts))) return
      } else if (
        k &&
        palette.list.some((item) => item.name === k && !item.native && !item.skill) &&
        !palette.skills.some((x) => x.name === k)
      ) {
        if (!(await sendNewHomeChat(raw, { send: false }))) return
      } else {
        if (!(await sendNewHomeChat(raw, { send: true }))) return
        const trimmed = raw.trim()
        const idx = homeSentHistory.indexOf(trimmed)
        if (idx >= 0) homeSentHistory.splice(idx, 1)
        homeSentHistory.unshift(trimmed)
        if (homeSentHistory.length > 64) homeSentHistory.pop()
      }
      if (unsent.current === value || overrideText !== undefined) {
        change('')
        recallIndexRef.current = -1
        heldDraftRef.current = ''
      }
      if (!['voice', 'memory', 'permissions', 'model', 'effort', 'attach', 'timer', 'schedule', 'settings', 'login', 'resume', 'search', 'agents', 'board'].includes(k || '')) {
        setLandingFiles([])
        setLandingMemories([])
      }
    } finally {
      sending.current = false
    }
  }
  submitRef.current = submit

  const [editing, expand] = useState(false)
  const [dropping, drag] = useState(false)
  const voiceActive = isActive && !!(voiceDock?.active || voiceDock?.finishingInChat)
  const expanded = editing || voiceActive

  // The landing surface stays mounted under other pages. Its keyboard
  // shortcuts must never intercept a text field, modal or terminal there.
  function available() {
    return (
      !composing.current &&
      !sending.current &&
      !saving.current &&
      !document.hidden &&
      field.current?.closest('main[data-view="chat"][data-landing]:not([inert])') &&
      !document.querySelector('dialog[open],[aria-modal="true"]')
    )
  }

  const pasteImagesRef = useRef<(images: File[]) => Promise<void>>(null)
  async function pasteImages(images: File[]) {
    if (!images.length || !available()) return
    sending.current = true
    lock(true)
    try {
      const added: LandingFile[] = []
      for (const [index, file] of images.entries()) {
        const mime = file.type || 'image/png'
        const ext = (mime.split('/')[1] || 'png').replace(/[^a-z0-9]/gi, '') || 'png'
        const name = file.name || `clipboard-${Date.now()}-${index}.${ext === 'jpeg' ? 'jpg' : ext}`
        const pasted = await call('files.paste', { name, mime, base64: await readBase64(file) })
        const filePath = typeof pasted === 'string' ? pasted : pasted?.file || pasted?.path
        if (filePath) added.push({ id: 'paste:' + filePath, name, path: filePath })
      }
      if (!added.length) throw new Error(t('未能保存剪贴板图片', 'Could not save pasted image'))
      setLandingFiles((old) => [...old, ...added])
      expand(true)
    } catch (err) {
      toast(err)
    } finally {
      sending.current = false
      lock(false)
    }
  }
  pasteImagesRef.current = pasteImages

  useEffect(() => {
    if (expanded) return
    function append(e: Event, text: string) {
      if (!text || e.defaultPrevented || !available()) return
      const target = e.target
      if (
        target instanceof Element &&
        target.closest('input,textarea,select,[contenteditable],[role="textbox"],.xterm')
      )
        return
      e.preventDefault()
      const next = unsent.current + text
      change(next)
      setCaret(next.length)
      field.current?.focus({ preventScroll: true })
    }
    function slash(e: KeyboardEvent) {
      if (
        (e.key !== '/' && e.key !== '@' && !(e.key === '$' && landingAgent === 'codex')) ||
        e.repeat ||
        e.isComposing ||
        e.keyCode === 229 ||
        e.metaKey ||
        e.ctrlKey ||
        e.altKey
      )
        return
      if (e.key === '/' && e.shiftKey) return
      append(e, e.key)
    }
    function paste(e: ClipboardEvent) {
      if (!e.clipboardData || !available()) return
      const target = e.target
      if (
        target instanceof Element &&
        target.closest('input,textarea,select,[contenteditable],[role="textbox"],.xterm')
      )
        return
      const images = clipboardImages(e.clipboardData)
      if (images.length) {
        e.preventDefault()
        void pasteImagesRef.current?.(images)
        return
      }
      if (e.clipboardData.files.length) return
      append(e, e.clipboardData.getData('text/plain'))
    }
    window.addEventListener('keydown', slash)
    window.addEventListener('paste', paste)
    return () => {
      window.removeEventListener('keydown', slash)
      window.removeEventListener('paste', paste)
    }
  }, [expanded, landingAgent])

  const [hour, time] = useState(() => new Date().getHours())
  useEffect(() => {
    const sync = () => {
      if (!document.hidden) time(new Date().getHours())
    }
    const timer = window.setInterval(sync, 60000)
    document.addEventListener('visibilitychange', sync)
    return () => {
      window.clearInterval(timer)
      document.removeEventListener('visibilitychange', sync)
    }
  }, [])

  function fold() {
    if (voiceActive) voiceDock.close?.()
    field.current?.blur()
    expand(false)
  }

  async function handoffToWork() {
    if (!available()) return
    sending.current = true
    lock(true)
    const text = unsent.current
    try {
      await sendNewHomeChat(text, { work: true, send: false })
      if (unsent.current === text) change('')
      setLandingFiles([])
      setLandingMemories([])
    } catch (err) {
      toast(err)
    } finally {
      sending.current = false
      lock(false)
    }
  }

  const light = boot.settings.theme === 'system' ? !boot.systemDark : boot.settings.theme === 'light'
  const permissionLabel =
    landingAccess === 'read'
      ? ['claude', 'antigravity'].includes(landingAgent)
        ? t('规划模式', 'Plan mode')
        : t('只读', 'Read only')
      : landingAccess === 'workspace'
        ? t('工作区', 'Workspace')
        : t('完全访问', 'Full access')
  const modelLabel =
    modelCatalog.models.find((m) => m.id === (landingModel || defaultModel))?.name ||
    landingModel ||
    defaultModel ||
    labels[landingAgent] ||
    landingAgent
  const canFast =
    landingAgent === 'codex' && supportsFastTier(landingAgent, modelCatalog.speeds, null, false)

  const greeting =
    hour < 6
      ? t('夜深了', 'Hello')
      : hour < 12
        ? t('早上好', 'Good morning')
        : hour < 18
          ? t('下午好', 'Good afternoon')
          : t('晚上好', 'Good evening')

  return (
    <div
      ref={rootRef}
      className={'j-home' + (voiceActive ? ' voice-active' : '')}
      data-editing={expanded}
      onDragOver={(e) => {
        if (!e.dataTransfer.types.includes('Files')) return
        e.preventDefault()
        if (!available()) {
          e.dataTransfer.dropEffect = 'none'
          return
        }
        e.dataTransfer.dropEffect = 'copy'
        if (!dropping) drag(true)
      }}
      onDragLeave={(e) => {
        if (!(e.relatedTarget instanceof Node) || !e.currentTarget.contains(e.relatedTarget)) drag(false)
      }}
      onDrop={(e) => {
        drag(false)
        if (!e.dataTransfer.files.length) return
        e.preventDefault()
        e.stopPropagation()
        const dropped = Array.from(e.dataTransfer.files).map((file, i) => ({
          id: `drop:${file.name}:${file.size}:${Date.now()}:${i}`,
          name: file.name,
          fileObj: file,
        }))
        setLandingFiles((old) => [...old, ...dropped])
        expand(true)
        requestAnimationFrame(() => field.current?.focus())
      }}
      onPointerDown={(e) => {
        backgroundPress.current =
          e.target === e.currentTarget && e.button === 0 ? { x: e.clientX, y: e.clientY } : null
      }}
      onPointerUp={(e) => {
        const start = backgroundPress.current
        backgroundPress.current = null
        if (start && e.target === e.currentTarget && Math.hypot(e.clientX - start.x, e.clientY - start.y) < 5)
          fold()
      }}
    >
      <AuroraOrbit light={light} editing={expanded} count={value.length} />
      {expanded && !voiceActive && <PrismOrb engaged={value.length > 0} />}
      {voiceActive && (
        <div className="aurora-voice-emblem">
          <VoiceLandingEmblem lang={lang} />
        </div>
      )}
      <svg className="aurora-svg-defs" width="0" height="0" aria-hidden="true">
        <defs>
          <linearGradient id={sparkleGradId} x1="0%" y1="0%" x2="100%" y2="100%">
            <stop offset="0%" stopColor={light ? '#22b3d8' : '#6ce5ff'} />
            <stop offset="52%" stopColor={light ? '#587bf2' : '#a5b4fc'} />
            <stop offset="100%" stopColor={light ? '#8b5cf6' : '#c78dff'} />
          </linearGradient>
        </defs>
      </svg>
      {dropping && (
        <div className="aurora-drop" role="status">
          <Paperclip size={21} />
          {t('松开以添加附件', 'Drop to attach')}
        </div>
      )}
      <div className="j-hello">
        <h1>
          {greeting}
          {boot.settings.name ? t('，', ', ') + boot.settings.name : ''}
        </h1>
        {voiceActive && (
          <div className="aurora-voice-ribbon">
            <VoiceRibbonBar
              lang={lang}
              chatId={voiceDock.chatId || undefined}
              sandbox={boot?.sandbox}
              close={voiceDock.close}
              inline
            />
          </div>
        )}
        <form
          data-tour="composer"
          onKeyDown={(e) => {
            if (e.key === 'Escape' && e.target !== field.current && !e.nativeEvent.isComposing) {
              e.preventDefault()
              fold()
            }
          }}
          onClick={(e) => {
            if (!(e.target as Element).closest('button')) field.current?.focus()
          }}
          onSubmit={(e) => {
            e.preventDefault()
            void submit()
          }}
        >
          {expanded && (landingMemories.length > 0 || landingFiles.length > 0) && (
            <div className="aurora-chips">
              {landingMemories.map((m) => (
                <button
                  key={m.id}
                  type="button"
                  className="aurora-chip"
                  title={m.title}
                  onClick={() => setLandingMemories((old) => old.filter((x) => x.id !== m.id))}
                >
                  {m.isPrivate ? <Lock size={13} /> : <BookMarked size={13} />}
                  <span className="truncate">{m.title}</span>
                  <X size={12} />
                </button>
              ))}
              {landingFiles.map((f) => (
                <button
                  key={f.id}
                  type="button"
                  className="aurora-chip"
                  title={f.path || f.parts?.join('/') || f.name}
                  onClick={() => setLandingFiles((old) => old.filter((x) => x.id !== f.id))}
                >
                  <FileText size={13} />
                  <span className="truncate">{f.name}</span>
                  <X size={12} />
                </button>
              ))}
            </div>
          )}
          {!expanded &&
            (value ? (
              <SquarePen size={19} className="aurora-prompt-icon" stroke={`url(#${sparkleGradId})`} />
            ) : (
              <Sparkles size={19} className="aurora-prompt-icon" stroke={`url(#${sparkleGradId})`} />
            ))}
          <textarea
            rows={1}
            aria-label="Ask Jarvis"
            aria-keyshortcuts="Control+L /"
            aria-haspopup="listbox"
            aria-autocomplete="list"
            aria-controls={
              palette.expanded ? palette.id : mention.expanded ? mention.id : undefined
            }
            aria-activedescendant={
              palette.expanded
                ? palette.id + palette.index
                : mention.expanded
                  ? mention.id + mention.index
                  : undefined
            }
            ref={field}
            onCompositionStart={() => {
              composing.current = true
              palette.focus(false)
              mention.focus(false)
            }}
            onCompositionEnd={() => {
              composing.current = false
              if (field.current === document.activeElement) {
                palette.focus(true)
                mention.focus(true)
              }
            }}
            onFocus={(e) => {
              expand(true)
              setCaret(e.currentTarget.selectionStart ?? e.currentTarget.value.length)
              palette.focus(true)
              mention.focus(true)
            }}
            onBlur={() => {
              palette.focus(false)
              mention.focus(false)
            }}
            onClick={(e) => setCaret(e.currentTarget.selectionStart ?? e.currentTarget.value.length)}
            onSelect={(e) => setCaret(e.currentTarget.selectionStart ?? e.currentTarget.value.length)}
            onKeyDown={(e) => {
              if (e.nativeEvent.isComposing || e.nativeEvent.keyCode === 229) return
              if (composing.current) return
              if (e.key === 'Enter' && (e.ctrlKey || e.altKey || e.metaKey || e.repeat)) {
                e.preventDefault()
                return
              }
              if (palette.key(e)) return
              if (mention.key(e)) return
              // Empty-box ↑ / ↓ message history recall
              if (
                (e.key === 'ArrowUp' || e.key === 'ArrowDown') &&
                !e.altKey &&
                !e.ctrlKey &&
                !e.metaKey &&
                !e.shiftKey &&
                !palette.open &&
                !mention.open &&
                (value === '' || recallIndexRef.current >= 0) &&
                homeSentHistory.length > 0
              ) {
                if (e.key === 'ArrowUp') {
                  if (recallIndexRef.current < 0) heldDraftRef.current = value
                  const nextIdx = Math.min(homeSentHistory.length - 1, recallIndexRef.current + 1)
                  recallIndexRef.current = nextIdx
                  const recalled = homeSentHistory[nextIdx]
                  change(recalled)
                  setCaret(recalled.length)
                  e.preventDefault()
                  return
                }
                if (e.key === 'ArrowDown' && recallIndexRef.current >= 0) {
                  const nextIdx = recallIndexRef.current - 1
                  recallIndexRef.current = nextIdx
                  const nextText = nextIdx < 0 ? heldDraftRef.current : homeSentHistory[nextIdx]
                  change(nextText)
                  setCaret(nextText.length)
                  e.preventDefault()
                  return
                }
              }
              if (e.key === 'Escape') {
                e.preventDefault()
                fold()
                return
              }
              if (e.key === 'Enter' && !e.shiftKey && !e.ctrlKey && !e.metaKey && !e.altKey) {
                e.preventDefault()
                if (!e.repeat) void submit()
              }
            }}
            placeholder={t('问问 Jarvis，@ 引用文件，/ 使用命令', 'Ask Jarvis, @ files, / commands')}
            value={value}
            readOnly={locked}
            onPaste={(e) => {
              const images = clipboardImages(e.clipboardData)
              if (images.length) {
                e.preventDefault()
                void pasteImages(images)
              }
            }}
            onChange={(e) => {
              const nextVal = e.target.value
              const pos = e.currentTarget.selectionStart ?? nextVal.length
              recallIndexRef.current = -1
              setCaret(pos)
              if (!composing.current && e.currentTarget === document.activeElement) {
                palette.focus(true)
                mention.focus(true)
              }
              change(nextVal)
            }}
          />
          {expanded ? (
            <>
              <button
                type="button"
                className="ic aurora-collapse"
                data-qa="home-collapse"
                aria-label={t('收起输入框', 'Collapse composer')}
                title={t('收起输入框 · Esc', 'Collapse composer · Esc')}
                onClick={fold}
              >
                <ChevronDown size={17} />
              </button>
              <div className="aurora-sharing">
                <button
                  type="button"
                  className="ic"
                  data-qa="home-attach"
                  disabled={locked}
                  aria-label={t('添加文件或图片', 'Attach files or images')}
                  title={t('添加文件或图片', 'Attach files or images')}
                  onClick={() => void pickLandingFiles()}
                >
                  <Paperclip size={17} />
                </button>
                <button
                  type="button"
                  className="j-flat"
                  data-qa="home-memory"
                  disabled={locked}
                  aria-label={t('记忆范围', 'Memory access')}
                  title={t('记忆范围', 'Memory access')}
                  onClick={() => setLandingModal('memory')}
                >
                  <GatheringBook animate={expanded} />
                  <span>
                    {landingMemories.length
                      ? t(`已选 ${landingMemories.length} 条`, `${landingMemories.length} selected`)
                      : t('记忆', 'Memory')}
                  </span>
                </button>
                <button
                  type="button"
                  className="j-flat"
                  data-qa="home-board"
                  aria-label={t('共享公告板', 'Shared board')}
                  title={t('共享公告板', 'Shared board')}
                  onClick={board}
                >
                  <Columns2 size={15} />
                  <span>{t('共享公告板', 'Shared board')}</span>
                </button>
                <button
                  type="button"
                  className="j-flat"
                  data-qa="home-team"
                  aria-label={t('多智能体协作组', 'Agent team')}
                  title={t('多智能体协作组', 'Agent team')}
                  onClick={() => overlay('team')}
                >
                  <Users size={15} />
                  <span>{t('协作组', 'Team')}</span>
                </button>
                <button
                  type="button"
                  className="j-flat"
                  data-qa="home-permissions"
                  data-access={landingAccess}
                  disabled={locked}
                  aria-label={t('访问权限', 'Permissions') + ' · ' + permissionLabel}
                  title={t('访问权限', 'Permissions') + ' · ' + permissionLabel}
                  onClick={() => setLandingModal('permissions')}
                >
                  {landingAccess === 'full' ? <LockOpen size={15} /> : <ShieldCheck size={16} />}
                  <span>{permissionLabel}</span>
                </button>
                <button
                  type="button"
                  className="j-flat"
                  data-qa="home-model"
                  disabled={locked}
                  aria-label={t('模型与推理等级', 'Model and reasoning') + ' · ' + modelLabel}
                  title={t('模型与推理等级', 'Model and reasoning') + ' · ' + modelLabel}
                  onClick={() => setLandingModal('model')}
                >
                  <Logo name={landingAgent} size={16} />
                  <span className="truncate">{modelLabel}</span>
                  {!!landingEffort && <small>{effortLabel(landingEffort, t)}</small>}
                </button>
                {canFast && (
                  <button
                    type="button"
                    className={'j-flat j-speed-pill' + (landingTier === 'fast' ? ' fast' : '')}
                    data-qa="home-speed"
                    disabled={locked}
                    aria-pressed={landingTier === 'fast'}
                    title={
                      landingTier === 'fast'
                        ? t('快速模式（点击恢复标准速度）', 'Fast mode (click for standard)')
                        : t('标准速度（点击切换快速模式）', 'Standard speed (click for fast mode)')
                    }
                    onClick={() => setLandingTier((prev) => (prev === 'fast' ? '' : 'fast'))}
                  >
                    <Zap size={13} />
                    <span>{landingTier === 'fast' ? t('快', 'Fast') : t('标准', 'Std')}</span>
                  </button>
                )}
              </div>
            </>
          ) : (
            <kbd aria-hidden="true">Ctrl L</kbd>
          )}
          {value && expanded ? (
            <button className="j-send" aria-label={t('发送', 'Send')} disabled={locked || !value.trim()}>
              <ArrowUp />
            </button>
          ) : (
            <button
              title={t('语音对话', 'Voice chat')}
              aria-label={t('语音对话', 'Voice chat')}
              aria-pressed={voiceActive}
              type="button"
              className={'ic' + (voiceActive ? ' chosen' : '')}
              onClick={toggleVoiceDock}
            >
              <AudioLines size={18} />
            </button>
          )}
        </form>
        {palette.menu}
        {!palette.open && mention.menu}
        {expanded && !voiceActive && !palette.expanded && !mention.open && (
          <div className="aurora-actions">
            <button
              className="j-flat"
              type="button"
              data-qa="home-todo"
              onClick={() => navigate('todos', { todo: true, text: value })}
            >
              <CircleCheck size={15} />
              {t('添加待办', 'Add a to-do')}
            </button>
            <button className="j-flat" type="button" data-qa="home-review" onClick={() => navigate('review')}>
              <Sunrise size={15} />
              {t('回顾今天', 'Review today')}
            </button>
            <button
              className="j-flat"
              type="button"
              data-qa="home-work"
              onClick={() => void handoffToWork()}
              disabled={locked}
            >
              <ArrowUpRightFromSquare size={15} />
              {t('交给 Work', 'Hand off to Work')}
            </button>
          </div>
        )}
      </div>

      {landingModal === 'memory' && (
        <Modal title={t('记忆范围', 'Memory access')} close={() => setLandingModal('')}>
          <MemoryChooser
            c={virtualChat}
            t={t}
            selected={landingMemories}
            onChoose={(rows) => {
              setLandingMemories(rows)
              setLandingModal('')
              requestAnimationFrame(() => field.current?.focus())
            }}
            onInsertSummary={(summary) => {
              const next = unsent.current ? unsent.current + '\n' + summary : summary
              change(next)
              setCaret(next.length)
              expand(true)
              setLandingModal('')
              requestAnimationFrame(() => field.current?.focus())
            }}
            onManage={() => {
              setLandingModal('')
              navigate('memory')
            }}
          />
          {(
            [
              ['none', t('不使用记忆', 'None')],
              ['work', t('工作记忆，不含私密卡片', 'Work memory excluding private cards')],
              ['all', t('全部记忆，包含私密卡片', 'All memory including private cards')],
            ] as Array<['none' | 'work' | 'all', string]>
          ).map(([k, l]) => (
            <button
              key={k}
              type="button"
              className="j-option"
              onClick={() => {
                updateLandingScope(k)
                setLandingModal('')
              }}
            >
              <span className="grow">{l}</span>
              {landingScope === k && <Check />}
            </button>
          ))}
        </Modal>
      )}

      {landingModal === 'permissions' && (
        <Modal title={t('访问权限', 'Permissions')} close={() => setLandingModal('')}>
          <p>
            {t(
              '完全访问允许客户端以当前 Windows 用户权限执行命令和修改文件。',
              'Full access lets the client run commands and change files as your Windows user.',
            )}
          </p>
          {(
            [
              [
                'read',
                ['claude', 'antigravity'].includes(landingAgent)
                  ? t('规划模式', 'Plan mode')
                  : t('只读', 'Read only'),
              ],
              ...(['codex', 'dsh'].includes(landingAgent)
                ? ([['workspace', t('工作区写入', 'Workspace write')]] as Array<['workspace', string]>)
                : []),
              ['full', t('完全访问', 'Full access')],
            ] as Array<['read' | 'workspace' | 'full', string]>
          ).map(([k, l]) => (
            <button
              key={k}
              type="button"
              className="j-option"
              onClick={() => {
                setLandingAccess(k)
                if (k !== 'full' && landingScope === 'all') updateLandingScope('work')
                setLandingModal('')
              }}
            >
              <span className="grow">{l}</span>
              {landingAccess === k && <Check />}
            </button>
          ))}
        </Modal>
      )}

      {landingModal === 'model' && (
        <ModelPickerModal
          c={virtualChat}
          t={t}
          edit={async (patch) => {
            if (patch.model !== undefined) setLandingModel(patch.model)
            if (patch.effort !== undefined) setLandingEffort(patch.effort)
            if (patch.tier !== undefined) setLandingTier(patch.tier)
            return true
          }}
          switchAgent={async (patch) => {
            setAgentOverridden(true)
            setLandingAgent(patch.agent)
            setLandingModel(patch.model || '')
            setLandingEffort(patch.effort || '')
            setLandingTier(patch.agent === 'codex' ? patch.tier || '' : '')
            if (landingAccess === 'workspace' && !['codex', 'dsh'].includes(patch.agent)) {
              setLandingAccess('read')
            }
            return true
          }}
          close={() => setLandingModal('')}
        />
      )}

      {scheduleDraft && (
        <ScheduleEditorModal
          initial={scheduleDraft}
          t={t}
          close={() => setScheduleDraft(null)}
        />
      )}
    </div>
  )
}
