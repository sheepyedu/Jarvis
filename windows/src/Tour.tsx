import React, { useState, useEffect, useRef } from 'react'
import { createPortal } from 'react-dom'
import { useApp } from './Shared'
import { run } from './api'
import { Sparkles, ArrowRight } from 'lucide-react'

export const TOUR_STORAGE_KEY = 'jarvis.tour.progress.v1'

export const TOUR_PATHS = {
  chat: [
    [
      'composer',
      '和 Jarvis 对话',
      'Talk to Jarvis',
      '输入问题并按 Enter 发送。Shift + Enter 可以换行。',
      'Press Enter to send, Shift + Enter for a new line.',
    ],
    [
      '[data-nav=todos]',
      '管理待办',
      'To-dos',
      '查看待办和自动归档，也可以请求 Jarvis 创建定时任务。',
      'Review tasks and automatic archives, or ask Jarvis to schedule something.',
    ],
    [
      '[data-nav=review]',
      '复盘你的活动',
      'Review',
      '查看日报、周报和每天的活动分布。',
      'Read daily and weekly reports and explore activity by hour.',
    ],
    [
      '[data-nav=dream]',
      '整理记忆',
      'Dreaming',
      '选择来源，开始首次整理，也可设置后续自动整理时间。',
      'Choose sources and start your first pass. You can schedule future runs.',
    ],
  ],
  work: [
    [
      'workModes',
      '工作方式',
      'Work modes',
      '选择「聊天」发送任务、引用文件或查看执行过程。每个标签页保留自己的会话。',
      'Use Chat to send requests, attach files or follow progress. Each tab keeps its own conversation.',
    ],
    [
      'scope',
      '设置记忆范围',
      'Choose memory access',
      '可关闭记忆或仅使用非私密工作记忆。远程会话不共享本机记忆。',
      'Restrict access to work memory or turn it off. Remote chats have no local memory.',
    ],
    [
      'team',
      '多智能体协作',
      'Team up',
      '建立协作组，添加并命名不同客户端的智能体。',
      'Create a team and add named agents from different clients.',
    ],
    [
      'board',
      '多智能体通过公告板同步进展',
      'Share progress on the board',
      '成员可以阅读和发布阶段结果、待办与分工。',
      'Share milestones and responsibilities with other agents in this group.',
    ],
    [
      '[data-tour="workModes"] [data-nav="cli"]',
      '切换到终端',
      'Use the terminal',
      '选「终端」，可以在当前工作目录使用命令行，查看输出。需要继续对话时切回「聊天」。',
      'Choose Terminal to use the command line and inspect output in the current workspace.',
    ],
    [
      '[data-tour="workModes"] [data-nav="desktop"]',
      '连接 Desktop',
      'Connect a desktop client',
      '选 Desktop，再选择支持的客户端和会话。受第三方软件限制，连接时可能弹出授权窗口，或切换到对应软件。',
      'Choose Desktop to select a supported client and session. Some apps require a permission prompt or switching to their window.',
    ],
  ],
  connectors: [
    [
      'available',
      '可使用的连接器',
      'Available connectors',
      '从这里选择希望接入的数据源。',
      'Explore sources you can connect.',
    ],
    [
      'codex',
      '选择 Codex',
      'Choose Codex',
      '以本机 Codex 会话为例。',
      'Use local Codex conversations as an example.',
    ],
    [
      'connect',
      '连接与同步',
      'Connect and sync',
      '核对本机目录后再连接。下一步不会读取任何资料。',
      'Check the folder before connecting. Next will not import data.',
    ],
    [
      'sync',
      '按需更新',
      'On demand',
      '按需同步只在你主动操作时运行。',
      'Sync only when you request an update.',
    ],
    [
      'sync',
      '定时同步',
      'Scheduled sync',
      '也可以选择定时同步和间隔。',
      'Choose a frequency to check automatically.',
    ],
    [
      'now',
      '需要时立即更新',
      'Update now',
      '连接后可以在这里发起一次更新。',
      'Once connected, start a manual refresh here.',
    ],
    [
      'done',
      '确认连接成功',
      'Verify the connection',
      '标题下出现「已连接」、数量和时间就说明同步成功。点击「完成」退出。',
      'Look for Connected, the count and sync time under the title. Select Done to close.',
    ],
  ],
  memory: [
    [
      '.lf-agent',
      '与 Jarvis 优化记忆',
      'Refine memory',
      '告诉 Jarvis 哪些内容需要更正、补充或合并。',
      'Ask Jarvis to correct, enrich or merge memories.',
    ],
    [
      '[data-testid=life-memory-add]',
      '新建记忆',
      'Create a memory',
      '选择分类，确认哪些记录应保持私密。',
      'Choose a category and decide what stays private.',
    ],
  ],
  todos: [
    [
      '.lf-agent',
      '主动追踪',
      'Track tasks',
      '在这里与 Jarvis 讨论待办和下一步。',
      'Talk to Jarvis about next steps.',
    ],
    [
      '.lf-seg',
      '定时任务',
      'Scheduled tasks',
      '设置触发时间与频率，也可发送请求给 Jarvis。',
      'Choose a time and frequency, or send a request to Jarvis.',
    ],
    [
      '[data-testid=life-auto-archive]',
      '自动归档',
      'Auto archive',
      '核对 Jarvis 判断已完成的事项。',
      'Review tasks Jarvis believes are complete.',
    ],
  ],
  dream: [
    [
      '[data-testid=life-dream-start]',
      '开始整理',
      'Start Dreaming',
      '核对同步记录和访问范围后开始。',
      'Review synced sources and access before you start.',
    ],
    [
      'dream-settings',
      '自动整理',
      'Automatic runs',
      '在设置里调整自动整理与报告时间。',
      'Open settings to change processing and report times.',
    ],
  ],
  review: [
    [
      '.rv-date .lf-seg',
      '日报与周报',
      'Daily and weekly reports',
      '切换周期，阅读本周重点与每日进展。',
      'Choose the period to see daily progress or weekly highlights.',
    ],
  ],
} as const

function readLocalTourMap(storage?: Storage | null): Record<string, number> {
  try {
    const raw = storage?.getItem(TOUR_STORAGE_KEY)
    const parsed = raw ? JSON.parse(raw) : null
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {}
  } catch {
    return {}
  }
}

function writeLocalTourStep(page: string, stepIndex: number | null, storage?: Storage | null) {
  try {
    if (!storage) return
    const map = readLocalTourMap(storage)
    if (stepIndex == null) delete map[page]
    else map[page] = stepIndex
    if (Object.keys(map).length) storage.setItem(TOUR_STORAGE_KEY, JSON.stringify(map))
    else storage.removeItem(TOUR_STORAGE_KEY)
  } catch {}
}

export function resolveTourStep(
  guided: Record<string, any> | undefined,
  page: string,
  storage?: Storage | null,
): number {
  const steps = TOUR_PATHS[page as keyof typeof TOUR_PATHS] || []
  if (!steps.length) return 0
  const max = steps.length - 1
  const key = page + ':step'
  if (guided && Number.isInteger(guided[key])) {
    return Math.max(0, Math.min(max, guided[key]))
  }
  // If preferences guided was explicitly reset to empty object {}, ignore stale local cache.
  if (guided && Object.keys(guided).length === 0) return 0
  const local = readLocalTourMap(storage)
  if (Number.isInteger(local[page])) {
    return Math.max(0, Math.min(max, local[page]))
  }
  return 0
}

export function buildStepProgressPatch(
  guided: Record<string, any> | undefined,
  page: string,
  nextStep: number,
): Record<string, any> {
  return { ...(guided || {}), [page + ':step']: nextStep }
}

export function buildFinishProgressPatch(
  guided: Record<string, any> | undefined,
  page: string,
): Record<string, any> {
  const next: Record<string, any> = { ...(guided || {}), [page]: true }
  delete next[page + ':step']
  return next
}

export default function Tour({ page }) {
  const { boot, t } = useApp(),
    guided = boot.settings.guided || {}
  const steps = TOUR_PATHS[page as keyof typeof TOUR_PATHS] || []
  const storage = typeof window !== 'undefined' ? window.localStorage : null
  const [i, setStep] = useState(() => resolveTourStep(guided, page, storage))
  const [target, portal] = useState<Element>(document.body)
  const card = useRef<HTMLDivElement>(null)
  const done = guided[page] === true || !steps.length
  const safeIndex = Math.max(0, Math.min(steps.length - 1, i))

  useEffect(() => {
    setStep(resolveTourStep(guided, page, storage))
  }, [page, guided[page + ':step']])

  useEffect(() => {
    if (done) return
    const k = steps[safeIndex][0],
      el = card.current
    let last: Element = null,
      frame = 0
    const schedule = () => {
      if (!frame)
        frame = requestAnimationFrame(() => {
          frame = 0
          position()
        })
    }
    const resize = new ResizeObserver(schedule)
    const position = () => {
      if (!el?.isConnected) {
        portal(document.body)
        return
      }
      const dialog = document.querySelector('dialog.cw-modal[open]') || document.body
      if (dialog !== el.parentElement) {
        portal(dialog)
        return
      }
      const selector = k[0] === '[' || k[0] === '.' ? k : '[data-tour="' + k + '"]'
      let targetEl = Array.from(document.querySelectorAll(selector)).find(
        (v) => v.getClientRects().length && !v.closest('[inert]'),
      )
      // Fallback to the parent workModes segmented bar when e.g. Desktop is hidden on remote hosts.
      if (!targetEl && selector.startsWith('[data-tour="workModes"]')) {
        targetEl = Array.from(document.querySelectorAll('[data-tour="workModes"]')).find(
          (v) => v.getClientRects().length && !v.closest('[inert]'),
        )
      }
      if (last !== targetEl) {
        last?.classList.remove('j-target')
        if (last) resize.unobserve(last)
        last = targetEl
        if (last) resize.observe(last)
        last?.classList.add('j-target')
      }
      const rect = targetEl?.getBoundingClientRect()
      if (!el.matches(':popover-open')) el.showPopover()
      const left = rect ? rect.left + (rect.width - el.offsetWidth) / 2 : innerWidth - el.offsetWidth - 32
      const y =
        rect && rect.bottom + el.offsetHeight + 18 < innerHeight
          ? rect.bottom + 12
          : rect
            ? rect.top - el.offsetHeight - 12
            : innerHeight - el.offsetHeight - 28
      el.style.left = Math.max(14, Math.min(innerWidth - el.offsetWidth - 14, left)) + 'px'
      el.style.top = Math.max(25, Math.min(innerHeight - el.offsetHeight - 14, y)) + 'px'
    }
    if (safeIndex && page === 'connectors') window.dispatchEvent(new CustomEvent('connector-tour', { detail: k }))
    const observer = new MutationObserver(schedule)
    observer.observe(document.body, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ['open', 'hidden', 'inert'],
    })
    resize.observe(el)
    window.addEventListener('resize', schedule)
    window.addEventListener('scroll', schedule, true)
    position()
    return () => {
      cancelAnimationFrame(frame)
      observer.disconnect()
      resize.disconnect()
      window.removeEventListener('resize', schedule)
      window.removeEventListener('scroll', schedule, true)
      last?.classList.remove('j-target')
    }
  }, [safeIndex, page, done, target])
  if (done) return null
  const [, a, b, d, e] = steps[safeIndex]
  const finish = () => {
    writeLocalTourStep(page, null, storage)
    void run('preferences', { guided: buildFinishProgressPatch(guided, page) })
  }
  const advance = () => {
    const nextStep = safeIndex + 1
    setStep(nextStep)
    writeLocalTourStep(page, nextStep, storage)
    void run('preferences', { guided: buildStepProgressPatch(guided, page, nextStep) })
  }
  const end = safeIndex === steps.length - 1
  return createPortal(
    <div className="j-tour" ref={card} popover="manual" data-tour-step={safeIndex}>
      <div className="j-line">
        <Sparkles size={16} />
        <b className="grow">{t(a, b)}</b>
        <small>
          {String(safeIndex + 1).padStart(2, '0')} / {String(steps.length).padStart(2, '0')}
        </small>
      </div>
      <div className="j-dots">
        {steps.map((_, j) => (
          <i key={j} className={j <= safeIndex ? 'lit' : ''} />
        ))}
      </div>
      <p>{t(d, e)}</p>
      <div className="j-line">
        <button className="j-flat" data-qa="skip" onClick={finish}>
          {t('跳过', 'Skip')}
        </button>
        <span className="grow" />
        <button className="j-btn primary" data-qa="next" onClick={() => (end ? finish() : advance())}>
          {end ? t('完成', 'Done') : t('下一步', 'Next')}
          <ArrowRight />
        </button>
      </div>
    </div>,
    target,
  )
}
