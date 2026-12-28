import React, { useEffect, useState, useRef, useId, useMemo } from 'react'
import { call } from './api'
import {
  Sparkles,
  Gauge,
  Network,
  AtSign,
  Zap,
  Brain,
  FileDiff,
  ScrollText,
  Laptop,
  Hammer,
  CornerDownLeft,
  Command,
  PanelTop,
  SquareTerminal,
  CalendarClock,
  Settings2,
  GitFork,
  Briefcase,
  Plus,
  Users,
  Search,
  Paperclip,
  ListChecks,
  MoonStar,
  BookOpen,
  StopCircle,
  Target,
  Copy,
  AudioLines,
} from 'lucide-react'

export type CommandCategory = 'command' | 'jarvis' | 'skill'
export type CommandBadge = '' | '技能' | '终端' | '原生'
export type ArgHint = { zh: string; en: string }

export type CommandItem = {
  name: string
  zh: string
  en: string
  Icon: any
  hasArg: boolean
  argHint?: ArgHint | null
  category: CommandCategory
  badge: CommandBadge
  skill?: boolean
  terminal?: boolean
  native?: boolean
}

type RawSpec = [string, string, string, any, ArgHint?]

const JARVIS_SET = new Set([
  'memory',
  'search',
  'todo',
  'todos',
  'recap',
  'dream',
  'work',
  'connectors',
  'settings',
  'agents',
  'board',
  'orca',
  'timer',
  'schedule',
  'voice',
])

const HINT = {
  question: { zh: '问题', en: 'question' },
  task: { zh: '任务', en: 'task' },
  text: { zh: '内容', en: 'text' },
  objective: { zh: '目标', en: 'objective' },
  query: { zh: '关键词', en: 'query' },
  instructions: { zh: '指令', en: 'instructions' },
  file: { zh: '文件', en: 'file' },
  duration: { zh: '时长 任务', en: 'duration task' },
  args: { zh: '参数', en: 'args' },
} as const

const terminalRows: string[][] = [
  ['config', '配置客户端', 'Open client settings'],
  ['keymap', '设置终端快捷键', 'Remap shortcuts'],
  ['vim', '切换 Vim 模式', 'Toggle Vim mode'],
  ['ide', '选择编辑器上下文', 'Choose IDE context'],
  ['experimental', '管理实验功能', 'Manage experimental features'],
  ['hooks', '查看生命周期钩子', 'View lifecycle hooks'],
  ['presets', '选择预设', 'Choose a preset'],
  ['theme', '选择高亮主题', 'Select a color theme'],
  ['title', '设置终端标题', 'Set the terminal title'],
  ['statusline', '配置底部状态栏', 'Configure the status line'],
  ['export', '导出终端会话', 'Export a terminal conversation'],
  ['import', '导入客户端设置', 'Import settings'],
  ['warnings', '查看警告', 'Inspect warnings'],
  ['worktree', '管理工作树', 'Manage worktrees'],
  ['voice', '语音选项', 'Voice options'],
  ['feedback', '打开反馈表单', 'Open feedback'],
  ['rename', '命名终端会话', 'Name a terminal session'],
  ['approve', '查看待审批项', 'Review pending approvals'],
  ['app', '查看客户端打开选项', 'Review client hand-off'],
  ['daemon', '后台服务选项', 'Background service options'],
  ['rc', '远程控制选项', 'Remote control options'],
  ['tui', '终端界面选项', 'Terminal interface settings'],
  ['cd', '切换终端目录', 'Change terminal folder'],
]

const agy: Array<[string, string, string, ArgHint?]> = [
  ['schedule', '交给反重力的定时任务命令', 'Use Antigravity’s native scheduler', HINT.task],
  ['swarm', '并行会话，可能消耗较多额度', 'Parallel agent sessions · high usage', HINT.task],
  ['run-workflow', '运行指定工作流', 'Run an Antigravity workflow', HINT.task],
  ['agy-customizations', '查看反重力的自定义选项', 'Explore Antigravity customizations'],
  ['antigravity-guide', '查阅反重力使用指南', 'Read the Antigravity guide'],
  ['browser', '请求浏览器智能体完成网页任务', 'Ask the browser agent to work on the web', HINT.task],
  ['grill-me', '让智能体通过提问澄清计划', 'Ask questions to clarify the plan', HINT.task],
  ['teamwork', '通过 Antigravity 安排并行协作', 'Coordinate a team in Antigravity', HINT.task],
  ['boost', '让 Antigravity 协调复杂任务', 'Use the Antigravity orchestrator', HINT.task],
  ['learn', '提取本轮可复用的经验', 'Capture reusable lessons', HINT.text],
]

export function terminalCommand(name?: string) {
  return !!name && terminalRows.some(([k]) => k === name)
}

export function nativeCommand(name?: string) {
  return !!name && agy.some(([k]) => k === name)
}

const common: RawSpec[] = [
  ['usage', '查看当前会话用量及账号', 'View usage and account', Gauge],
  ['mcp', '检查此会话可用的 MCP 工具', 'Inspect tools available to this conversation', Network],
  ['tools', '查看可用工具和快捷操作', 'View tools and shortcuts', Hammer],
  ['skills', '选择当前客户端的本地技能', 'Choose a local client skill', Sparkles],
  ['mention', '引用工作区文件', 'Mention a workspace file', AtSign, HINT.file],
  ['effort', '调整思考强度', 'Choose reasoning effort', Brain],
  ['speed', '查看可用的速度档位', 'View available speed tiers', Zap],
  ['side', '在分支中提问', 'Ask in a separate branch', GitFork, HINT.question],
  ['fork', '从此对话创建分支', 'Branch from this conversation', GitFork],
  ['new', '开始新对话，保留当前记录', 'New chat, keep history', Plus],
  ['resume', '切换到已有会话', 'Open a conversation', Search],
  ['model', '选择模型和思考强度', 'Model and reasoning', Settings2],
  ['permissions', '调整当前权限', 'Permissions', Settings2],
  ['attach', '选择文件或图片', 'Attach local files', Paperclip],
  ['folder', '选择工作目录', 'Change folder', Briefcase],
  ['copy', '复制最近一次回答', 'Copy the last answer', Copy],
  ['context', '查看当前会话和权限', 'Conversation details', PanelTop],
  ['plan', '先拟定计划，等待确认', 'Plan first and wait for review', ListChecks, HINT.task],
  ['compact', '总结决定、约束与进展', 'Summarize progress and decisions', ListChecks],
  ['stop', '停止当前任务', 'Stop the running task', StopCircle],
  ['login', '打开客户端账户设置', 'Client accounts', Settings2],
  ['help', '命令和快捷键', 'Commands and shortcuts', Command],
  ['clear', '清空上下文，保留原会话', 'New context, keep this conversation', Plus],
  ['agents', '管理多智能体协作组', 'Manage the agent team', Users],
  ['board', '查看协作组公告板', 'Team board', Users],
  [
    'timer',
    '设置定时任务，如 /timer 5m 检查结果',
    'Schedule, e.g. /timer 5m Review results',
    CalendarClock,
    HINT.duration,
  ],
  ['schedule', '创建或查看计划任务', 'Schedule a task', CalendarClock, HINT.task],
  ['memory', '选择记忆或查看近 24 小时摘要', 'Attach memories or 24h summaries', BookOpen],
  ['find', '在当前对话中查找', 'Find in this chat', Search, HINT.query],
  ['search', '搜索会话', 'Search conversations', Search, HINT.query],
  ['todo', '填写待办，保存前可编辑', 'Prepare a to-do', ListChecks, HINT.text],
  ['todos', '查看待办', 'Open to-dos', ListChecks],
  ['recap', '查看复盘', 'Open reviews', PanelTop],
  ['dream', '查看整理进度和运行记录', 'Dreaming activity', MoonStar],
  ['connectors', '管理连接器', 'Manage connectors', PanelTop],
  ['settings', '打开设置', 'Settings', Settings2],
]

const workOnly: RawSpec[] = [
  ['orca', '访问 Orca 交互终端', 'Open the Orca terminal', Laptop],
  ['raw', '查看本会话的 CLI 记录', 'View CLI activity', ScrollText],
  ['diff', '查看工作区受跟踪文件的改动', 'Inspect tracked workspace changes', FileDiff],
  ['terminal', '打开交互终端', 'Open the terminal', SquareTerminal],
  ['init', '起草项目说明，不覆盖文件', 'Draft project instructions', BookOpen],
  ['review', '审查当前工作区', 'Review the workspace', ListChecks],
]

const homeOnly: RawSpec[] = [
  ['voice', '开启或关闭实时语音对话', 'Toggle realtime voice chat', AudioLines],
  ['work', '将草稿移至 Work', 'Move draft to Work', Briefcase, HINT.text],
  ['review', '打开复盘', 'Open reviews', PanelTop],
]

export const aliases: Record<string, string> = {
  btw: 'side',
  bulletin: 'board',
  team: 'agents',
  sessions: 'resume',
  status: 'context',
  agent: 'agents',
  subagents: 'agents',
  memories: 'memory',
  files: 'attach',
  provider: 'model',
  models: 'model',
  reasoning: 'effort',
  fast: 'speed',
  mcps: 'mcp',
  access: 'permissions',
  branch: 'fork',
}

const CLICK_LAUNCH_COMMANDS = new Set(['timer', 'schedule', 'todo'])

function toItem([name, zh, en, Icon, argHint]: RawSpec, extra: Partial<CommandItem> = {}): CommandItem {
  const category: CommandCategory =
    extra.category ?? (JARVIS_SET.has(name) && !extra.native && !extra.terminal ? 'jarvis' : 'command')
  const clickLaunch = !extra.native && !extra.terminal && CLICK_LAUNCH_COMMANDS.has(name)
  return {
    name,
    zh,
    en,
    Icon,
    hasArg: extra.hasArg ?? (clickLaunch ? false : !!argHint),
    argHint: argHint || null,
    category,
    badge: extra.badge ?? '',
    skill: extra.skill,
    terminal: extra.terminal,
    native: extra.native,
  }
}

function cleanHint(raw?: string): ArgHint | null {
  if (!raw || typeof raw !== 'string') return null
  const trimmed = raw.trim().replace(/^<|>$/g, '').trim()
  if (!trimmed) return null
  const enMap: Record<string, string> = {
    问题: 'question',
    任务: 'task',
    内容: 'text',
    目标: 'objective',
    关键词: 'query',
    指令: 'instructions',
    参数: 'args',
    文件: 'file',
  }
  return { zh: trimmed, en: enMap[trimmed] || trimmed }
}

export function commands(c: any, goal: boolean): CommandItem[] {
  const list: CommandItem[] = [...common, ...(c.work ? workOnly : homeOnly)].map((row) => toItem(row))
  list.push(toItem(['btw', '保留上下文的旁支提问', 'Side question with context', GitFork, HINT.question]))

  if (c.agent === 'antigravity') {
    for (const [name, zh, en, argHint] of agy) {
      const row = toItem([name, zh, en, Sparkles, argHint], {
        category: 'command',
        badge: '原生',
        native: true,
        hasArg: !!argHint,
      })
      const i = list.findIndex((item) => item.name === name)
      if (i < 0) list.push(row)
      else list[i] = row
    }
  }

  if (c.work && ['codex', 'claude'].includes(c.agent)) {
    for (const [name, zh, en] of terminalRows) {
      if (c.agent === 'codex' || name === 'config') {
        if (!list.some((item) => item.name === name)) {
          list.push(
            toItem([name, '交互终端 · ' + zh, 'Interactive CLI · ' + en, SquareTerminal], {
              category: 'command',
              badge: '终端',
              terminal: true,
              hasArg: false,
            }),
          )
        }
      }
    }
  }

  if (goal) {
    list.unshift(
      toItem(['goal', '启动目标，支持暂停和恢复', 'Set a goal', Target, HINT.objective], {
        category: 'command',
      }),
    )
  }

  // Merge dynamic ACP provider commands when available on the conversation.
  const dynamic = Array.isArray(c.commands)
    ? c.commands
    : Array.isArray(c.availableCommands)
      ? c.availableCommands
      : []
  const seen = new Set(list.map((item) => item.name.toLowerCase()))
  for (const entry of dynamic) {
    const rawName = typeof entry === 'string' ? entry : entry?.name
    if (!rawName || typeof rawName !== 'string') continue
    const name = rawName.replace(/^\/+/, '').trim()
    if (!name || seen.has(name.toLowerCase())) continue
    seen.add(name.toLowerCase())
    const desc = typeof entry === 'object' && typeof entry.description === 'string' ? entry.description : ''
    const hint = cleanHint(
      typeof entry === 'object' ? entry.argHint || entry.hint || entry.input?.hint || '' : '',
    )
    const rawKind = typeof entry === 'object' ? entry.kind : undefined
    const isTerminal = rawKind === 'terminal' || (typeof entry === 'object' && !!entry.terminal)
    const isSkill = rawKind === 'skill' || (typeof entry === 'object' && !!entry.skill)
    list.push({
      name,
      zh: desc || (isTerminal ? '交互终端命令' : isSkill ? '本地技能' : '客户端原生命令'),
      en:
        desc ||
        (isTerminal ? 'Interactive CLI command' : isSkill ? 'Local skill' : 'Provider native command'),
      Icon: isTerminal ? SquareTerminal : Sparkles,
      hasArg: isSkill ? true : isTerminal ? false : !!hint,
      argHint: isTerminal ? null : hint || (isSkill ? HINT.instructions : null),
      category: isSkill ? 'skill' : 'command',
      badge: isTerminal ? '终端' : isSkill ? '技能' : '原生',
      terminal: isTerminal || undefined,
      skill: isSkill || undefined,
      native: !isTerminal && !isSkill ? true : undefined,
    })
  }

  return list.filter(
    (item) =>
      !(
        (item.name === 'find' && !c.id) ||
        (c.host &&
          ['mention', 'folder', 'skills', 'orca', 'diff', 'timer', 'schedule', 'goal'].includes(
            item.name,
          )) ||
        (c.mobile && !['stop', 'copy', 'context', 'help'].includes(item.name))
      ),
  )
}

export function parseCommand(input: string) {
  const m = input.trimStart().match(/^[/／]([\w.:-]+)(?:\s+([\s\S]*))?$/)
  if (!m) return null
  const k = m[1].toLowerCase()
  return { name: Object.hasOwn(aliases, k) ? aliases[k] : k, arg: m[2]?.trim() || '' }
}

const baseReserved = ['goal', 'btw', ...[...common, ...workOnly, ...homeOnly].map(([k]) => k)]
const reserved = new Set([...baseReserved, ...[...terminalRows, ...agy].map(([k]) => k)])

export function reservedFor(agent?: string) {
  const names = [...baseReserved]
  if (agent === 'antigravity') names.push(...agy.map(([k]) => k))
  else if (agent === 'codex') names.push(...terminalRows.map(([k]) => k))
  else if (agent === 'claude') names.push('config')
  return new Set(names)
}

export function unavailable(name: string | undefined, list: CommandItem[], agent?: string) {
  const set = agent ? reservedFor(agent) : reserved
  return !!(name && set.has(name) && !list.some((item) => item.name === name))
}

export function timerDraft(text: string): { prompt: string; at?: number; minutes?: number } | null {
  const m = text.match(/^(\d+)(m|h|d)(?:\s+([\s\S]+))?$/i)
  if (!m) return { prompt: text }
  const n = Number(m[1])
  if (n < 1 || n > 36500) return null
  const unit = m[2].toLowerCase() as 'm' | 'h' | 'd'
  const factorMs = { m: 60000, h: 3600000, d: 86400000 }[unit]
  const totalMinutes = n * { m: 1, h: 60, d: 1440 }[unit]
  return {
    prompt: m[3]?.trim() || '',
    at: Date.now() + n * factorMs,
    ...(totalMinutes <= 525600 ? { minutes: totalMinutes } : {}),
  }
}

export function badgeLabel(badge: CommandBadge, t: (zh: string, en: string) => string) {
  if (badge === '技能') return t('技能', 'Skill')
  if (badge === '终端') return t('终端', 'Terminal')
  if (badge === '原生') return t('原生', 'Native')
  return ''
}

type PaletteTab = 'command' | 'jarvis' | 'skill' | 'all'

export function useCommands(
  c: any,
  canGoal: boolean,
  t: (zh: string, en: string) => string,
  value: string,
  draft: (next: string) => void,
  onExecute?: (command: string) => void,
) {
  const [n, set] = useState(0)
  const [tab, setTab] = useState<PaletteTab>('command')
  const [manualTab, setManualTab] = useState(false)
  const [dismissed, hide] = useState<string | null>(null)
  const [owner, focus] = useState(false)
  const id = useId()
  const ref = useRef<HTMLDivElement>(null)
  const [installed, update] = useState<{ key: string; items: any[] }>({ key: '', items: [] })
  const catalogKey = JSON.stringify([c.id, c.agent, c.cwd, !!c.mobile, !!c.host])
  const trimmed = value.trimStart()
  const normalized = trimmed.replace(/^／/, '/')
  const isSlash = /^\/[^\s/]*$/.test(normalized)
  const isDollar = c.agent === 'codex' && !c.host && !c.mobile && /^\$[^\s/$]*$/.test(normalized)
  const triggerOpen = owner && value !== dismissed && (isSlash || isDollar)
  const requesting = owner && (normalized.startsWith('/') || isDollar) && !c.mobile

  useEffect(() => {
    if (!requesting) return
    let current = true
    call('commands.skills', { id: c.id, agent: c.agent })
      .then((items) => {
        if (current && Array.isArray(items)) update({ key: catalogKey, items })
      })
      .catch(() => {})
    return () => {
      current = false
    }
  }, [catalogKey, requesting, c.id, c.agent])

  const { list, skills } = useMemo(() => {
    const base = commands(c, canGoal)
    const baseNames = new Set(base.map((x) => x.name.toLowerCase()))
    const agentReserved = reservedFor(c.agent)
    const seenLocal = new Set<string>()
    const localSkills =
      installed.key === catalogKey
        ? installed.items.filter((x) => {
            const lower = String(x?.name || '').trim().toLowerCase()
            if (!lower || baseNames.has(lower) || seenLocal.has(lower)) return false
            if (agentReserved.has(lower) || Object.hasOwn(aliases, lower)) return false
            seenLocal.add(lower)
            return true
          })
        : []
    const merged = [...base]
    for (const row of localSkills) {
      const rawHint = cleanHint(row.argHint || row.hint || row.input?.hint)
      const isTerminal = row.kind === 'terminal' || !!row.terminal
      const isClaudeCmd = row.kind === 'command' && row.source === 'claude-command'
      const isProviderCmd =
        !isTerminal &&
        row.kind === 'command' &&
        row.source !== 'claude-command' &&
        !!(row.provider || row.native || row.agent || row.description)
      const isCmd = row.kind === 'command'
      const isSkill = !isTerminal && !isProviderCmd && !isClaudeCmd
      const hint = rawHint || (isClaudeCmd ? HINT.args : isSkill ? HINT.instructions : null)
      merged.push({
        name: row.name,
        zh:
          typeof row.description === 'string' && row.description
            ? row.description
            : isTerminal
              ? '交互终端命令'
              : isProviderCmd
                ? '客户端原生命令'
                : isCmd
                  ? 'Claude Code 自定义命令'
                  : '本地技能',
        en:
          typeof row.description === 'string' && row.description
            ? row.description
            : isTerminal
              ? 'Interactive CLI command'
              : isProviderCmd
                ? 'Provider native command'
                : isCmd
                  ? 'Claude Code command'
                  : 'Local skill',
        Icon: isTerminal ? SquareTerminal : Sparkles,
        hasArg: isTerminal ? false : isProviderCmd ? !!rawHint : true,
        argHint: isTerminal ? null : isProviderCmd ? rawHint : hint,
        category: isSkill ? 'skill' : 'command',
        badge: (row.badge as CommandBadge) || (isTerminal ? '终端' : isCmd ? '原生' : '技能'),
        terminal: isTerminal || undefined,
        skill: isSkill || undefined,
        native: isProviderCmd || isClaudeCmd || undefined,
      })
    }
    return { list: merged, skills: localSkills }
  }, [c, canGoal, installed, catalogKey])

  const token = triggerOpen ? normalized.slice(1).toLowerCase() : ''
  const match = Object.hasOwn(aliases, token) ? aliases[token] : token
  const activeTab: PaletteTab = isDollar ? 'skill' : token && !manualTab ? 'all' : tab

  const choices = useMemo(() => {
    if (!triggerOpen) return []
    const pool =
      activeTab === 'skill'
        ? list.filter((item) => item.category === 'skill' || item.skill)
        : activeTab === 'jarvis'
          ? list.filter((item) => item.category === 'jarvis' && !item.skill)
          : list // 'command' (default) and 'all' include the full catalog (Mac parity)
    if (!token) return pool
    return pool
      .filter(
        (item) =>
          item.name.toLowerCase().includes(token) ||
          item.name === match ||
          (token.length > 1 &&
            (item.zh.toLowerCase().includes(token) || item.en.toLowerCase().includes(token))) ||
          Object.entries(aliases).some(([a, b]) => item.name === b && a.startsWith(token)),
      )
      .sort(
        (a, b) =>
          Number(b.name.toLowerCase() === token) - Number(a.name.toLowerCase() === token) ||
          Number(b.name === match) - Number(a.name === match) ||
          Number(b.name.toLowerCase().startsWith(token)) - Number(a.name.toLowerCase().startsWith(token)),
      )
  }, [triggerOpen, activeTab, list, token, match])

  const i = choices.length ? Math.min(n, choices.length - 1) : -1

  useEffect(() => {
    set(0)
    if (dismissed !== value) hide(null)
    if (!normalized.startsWith('/') && !isDollar) {
      setTab('command')
      setManualTab(false)
    }
  }, [value])

  useEffect(() => {
    if (!token) setManualTab(false)
  }, [token])

  useEffect(() => {
    if (i >= 0) ref.current?.children[i]?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [i])

  function activate(j: number, completeOnly = false) {
    if (j < 0 || !choices[j]) return
    const item = choices[j]
    const useDollar = isDollar || (c.agent === 'codex' && !!item.skill)
    const leading = (useDollar ? '$' : '/') + item.name
    const needsArg = completeOnly || item.hasArg || !!item.skill || isDollar
    if (!needsArg && onExecute) {
      hide(value)
      onExecute(leading)
      return
    }
    const next = leading + (needsArg ? ' ' : '')
    draft(next)
    hide(next)
  }

  function key(e: React.KeyboardEvent) {
    if (
      e.nativeEvent?.isComposing ||
      e.keyCode === 229 ||
      !triggerOpen ||
      e.altKey ||
      e.ctrlKey ||
      e.shiftKey ||
      e.metaKey
    )
      return false
    if (e.key === 'Escape') {
      hide(value)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    if (i < 0) return false
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      set((i + (e.key === 'ArrowDown' ? 1 : -1) + choices.length) % choices.length)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    if (e.key === 'Tab') {
      activate(i, true)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    if (e.key === 'Enter') {
      const selected = choices[i]
      // If user typed an exact command (e.g. "/help" or "/clear") let normal Enter or immediate execute handle it cleanly.
      if (!isDollar && (token === selected.name.toLowerCase() || match === selected.name)) {
        if (!selected.hasArg && onExecute) {
          activate(i, false)
          e.stopPropagation()
          e.preventDefault()
          return true
        }
        return false
      }
      activate(i, false)
      e.stopPropagation()
      e.preventDefault()
      return true
    }
    return false
  }

  const tabs: Array<[PaletteTab, string]> = isDollar
    ? [['skill', t('技能 ($)', 'Skills ($)')]]
    : [
        ...(token ? ([['all', t('全部', 'All')]] as Array<[PaletteTab, string]>) : []),
        ['command', t('命令', 'Commands')],
        ['jarvis', 'Jarvis'],
        ['skill', t('技能', 'Skills')],
      ]

  const showMenu = triggerOpen && (choices.length > 0 || isSlash || isDollar)

  return {
    list,
    skills,
    key,
    focus,
    id,
    expanded: showMenu && i >= 0,
    open: showMenu,
    index: i,
    menu: !showMenu ? null : (
      <div className="j-cmd" data-qa="command-palette" onMouseDown={(e) => e.preventDefault()}>
        <header className="j-line j-cmd-head">
          <div className="j-cmd-tabs" role="tablist" aria-label={t('命令分类', 'Command categories')}>
            {tabs.map(([k, label]) => (
              <button
                key={k}
                type="button"
                role="tab"
                data-cmd-tab={k}
                aria-selected={activeTab === k}
                className={'j-cmd-tab' + (activeTab === k ? ' active' : '')}
                onClick={() => {
                  setTab(k)
                  setManualTab(true)
                  set(0)
                }}
              >
                {label}
              </button>
            ))}
          </div>
          <span className="grow" />
          <small>{choices.length}　↑ ↓　Tab　Esc</small>
        </header>
        <div id={id} ref={ref} role="listbox" aria-label={t('命令', 'Commands')}>
          {choices.length === 0 ? (
            <div className="j-cmd-empty">
              {activeTab === 'skill'
                ? t('当前客户端暂无匹配的本地技能', 'No matching local skills for this client')
                : t('没有匹配的命令', 'No matching commands')}
            </div>
          ) : (
            choices.map((item, j) => {
              const Icon = item.Icon
              const displayPrefix = isDollar ? '$' : '/'
              const hintText = item.argHint ? t(item.argHint.zh, item.argHint.en) : ''
              const badgeText = badgeLabel(item.badge, t)
              const badgeType =
                item.badge === '技能' ? 'skill' : item.badge === '终端' ? 'terminal' : item.badge === '原生' ? 'native' : ''
              return (
                <button
                  key={item.name}
                  id={id + j}
                  type="button"
                  role="option"
                  aria-selected={i === j}
                  tabIndex={-1}
                  onPointerMove={() => {
                    if (i !== j) set(j)
                  }}
                  onClick={() => activate(j, false)}
                >
                  <Icon size={16} />
                  <span className="grow">
                    <span className="j-cmd-title">
                      {displayPrefix}
                      {item.name}
                      {hintText && <em className="j-cmd-arg">&lt;{hintText}&gt;</em>}
                    </span>
                    <small>{t(item.zh, item.en)}</small>
                  </span>
                  {badgeText && <span className={'j-cmd-badge ' + badgeType}>{badgeText}</span>}
                  {i === j && <CornerDownLeft size={14} />}
                </button>
              )
            })
          )}
        </div>
      </div>
    ),
  }
}
