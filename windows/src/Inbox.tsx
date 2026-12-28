import React, { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import {
  Bell,
  CheckCheck,
  ChevronRight,
  CircleAlert,
  Clock3,
  MessageSquare,
  MoonStar,
  Users,
  RefreshCw,
} from 'lucide-react'
import { call, on, run, toast } from './api'
import { Modal } from './Shared'
import './Inbox.css'
const descriptions = {
  reply: ['已收到回复', 'Reply ready'],
  parent: ['Work 结果已返回', 'Work result ready'],
  stopped: ['Work 任务未完成', 'Work task interrupted'],
  scheduled: ['定时任务已完成', 'Scheduled task completed'],
  failed: ['定时任务未完成', 'Scheduled task failed'],
  dream: ['整理有新消息', 'New Dreaming messages'],
  attention: ['整理需要处理', 'Dreaming needs attention'],
  test: ['测试通知', 'Test notification'],
}
type Receipt = { id: string; at: number; chatId?: string; kind: keyof typeof descriptions; read: boolean }
type T = (zh: string, en: string) => string

export function useInbox(activeId: string, blocked: boolean, go: (target: any) => void, t: T) {
  const [items, set] = useState<Receipt[]>([])
  const [requested, request] = useState('')
  const [focused, focus] = useState(document.hasFocus())
  const generation = useRef(0)
  const unread = useMemo(
    () => new Set(items.filter((m) => !m.read && m.chatId).map((m) => m.chatId)),
    [items],
  )
  const count = useMemo(() => items.reduce((a, m) => a + Number(!m.read), 0), [items])
  useEffect(() => {
    let active = true
    const refresh = () => {
      const n = ++generation.current
      call('inbox.list')
        .then((rows) => {
          if (active && n === generation.current && Array.isArray(rows)) set(rows)
        })
        .catch(() => {})
    }
    const sync = () => focus(document.hasFocus() && !document.hidden)
    const off = on('inbox.change', refresh),
      activate = on('inbox.open', request)
    window.addEventListener('focus', sync)
    window.addEventListener('blur', sync)
    document.addEventListener('visibilitychange', sync)
    refresh()
    void call('inbox.ready').catch(() => {})
    return () => {
      active = false
      off()
      activate()
      window.removeEventListener('focus', sync)
      window.removeEventListener('blur', sync)
      document.removeEventListener('visibilitychange', sync)
    }
  }, [])
  const dest = useRef({ go, t })
  dest.current = { go, t }
  useEffect(() => {
    if (!requested) return
    let live = true,
      busy = false
    const open = () => {
      // Never discard the contents of a dialog, including native approval
      // forms. Wait for the owner to dismiss it before opening this receipt.
      if (!live || busy || document.querySelector('dialog[open]')) return
      busy = true
      call('inbox.resolve', { id: requested })
        .then((v) => {
          if (!live) return
          if (document.querySelector('dialog[open]')) {
            busy = false
            return
          }
          request('')
          if (!v) {
            toast(dest.current.t('原记录已移除', 'This item was removed'))
            return
          }
          if (!v.chatId) void run('inbox.read', { id: requested })
          dest.current.go({ ...v, receipt: requested })
        })
        .catch((e) => {
          if (live) {
            request('')
            toast(e)
          }
        })
    }
    const observer = new MutationObserver(open)
    observer.observe(document.body, {
      attributes: true,
      subtree: true,
      childList: true,
      attributeFilter: ['open'],
    })
    open()
    return () => {
      live = false
      observer.disconnect()
    }
  }, [requested])
  useEffect(() => {
    if (!activeId || blocked || !focused || !unread.has(activeId)) return
    const row = items.find((x) => !x.read && x.chatId === activeId)
    if (!row) return
    // A visible terminal or Desktop tab does not display the reply.
    const visible = () => {
      const pane =
        document.querySelector('main[data-view=work] .pane.focused') ||
        document.querySelector('main[data-view=chat]')
      const transcript = pane?.querySelector<HTMLElement>('[data-transcript-id]:not([hidden])')
      const el = transcript?.dataset.transcriptId === activeId && transcript.querySelector('.j-log')
      return (
        !!el &&
        !!el.getClientRects().length &&
        !document.querySelector('dialog[open]') &&
        !document.hidden &&
        document.hasFocus()
      )
    }
    let timer: number | undefined
    // Do not force synchronous layout on every streamed text or tool update
    // in another pane. Only foreground changes can expose this transcript.
    const observe = new MutationObserver((records) => {
      if (
        records.some(
          (e) =>
            e.type === 'attributes' ||
            [...e.addedNodes, ...e.removedNodes].some(
              (node) =>
                node instanceof Element &&
                (node.matches('dialog,[data-transcript-id],.j-log') ||
                  node.querySelector('dialog,[data-transcript-id],.j-log')),
            ),
        )
      )
        check()
    })
    function check() {
      if (visible()) {
        if (!timer)
          timer = window.setTimeout(() => {
            timer = undefined
            if (visible()) {
              observe.disconnect()
              void run('inbox.read', { id: row.id })
            }
          }, 400)
      } else {
        clearTimeout(timer)
        timer = undefined
      }
    }
    observe.observe(document.body, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ['open', 'hidden', 'data-view'],
    })
    check()
    return () => {
      observe.disconnect()
      clearTimeout(timer)
    }
  }, [activeId, blocked, focused, items, unread])
  return { items, request, unread, count }
}
export function Inbox({ items, request, close, all, t, en }: any) {
  const [only, filter] = useState(false)
  const [n, more] = useState(50)
  const rows: Receipt[] = only ? items.filter((m) => !m.read) : items
  const titles = useMemo(() => new Map<string, string>(all.items.map((c) => [c.id, c.title])), [all.items])
  const date = useMemo(
    () =>
      new Intl.DateTimeFormat(en ? 'en-US' : 'zh-CN', {
        month: 'short',
        day: 'numeric',
        hour: '2-digit',
        minute: '2-digit',
      }),
    [en],
  )
  return (
    <Modal title={t('通知', 'Notifications')} close={close}>
      <div className="inbox-list" data-testid="notice-list">
        <header>
          <button
            className="j-btn"
            aria-pressed={only}
            onClick={() => {
              filter(!only)
              more(50)
            }}
          >
            {t('只看未读', 'Unread only')}
          </button>
          <button
            className="j-flat"
            data-qa="read-all"
            disabled={!items.some((m) => !m.read)}
            onClick={() => run('inbox.read', { id: items[0].id, all: true })}
          >
            <CheckCheck size={15} />
            {t('全部标为已读', 'Mark all as read')}
          </button>
        </header>
        {!rows.length && (
          <div className="inbox-empty">
            <Bell size={26} />
            {only ? t('没有未读通知', 'All caught up') : t('暂无通知', 'No notifications')}
          </div>
        )}
        {rows.slice(0, n).map((m) => {
          const Icon =
            m.kind === 'stopped' || m.kind === 'failed' || m.kind === 'attention'
              ? CircleAlert
              : m.kind === 'parent'
                ? Users
                : m.kind === 'scheduled'
                  ? Clock3
                  : m.kind === 'reply'
                    ? MessageSquare
                    : MoonStar
          const heading = m.chatId ? titles.get(m.chatId) : ''
          return (
            <button
              className="inbox-item"
              key={m.id}
              data-read={m.read}
              onClick={() => {
                close()
                request(m.id)
              }}
            >
              <span className="inbox-icon">
                <Icon size={17} />
              </span>
              <span className="inbox-label">
                <b className="truncate">{heading || descriptions[m.kind][Number(en)]}</b>
                <small className="truncate">
                  {heading ? descriptions[m.kind][Number(en)] + ' · ' : ''}
                  {date.format(m.at)}
                </small>
              </span>
              {!m.read && <i className="inbox-dot" aria-label={t('未读', 'Unread')} />}
              <ChevronRight size={15} />
            </button>
          )
        })}
        {rows.length > n && (
          <button className="j-btn" onClick={() => more(n + 50)}>
            {t('加载更多', 'Load more')}
          </button>
        )}
      </div>
    </Modal>
  )
}
export function NotificationSettings({
  t,
  settings,
  update,
}: {
  t: T
  settings: any
  update: (p: any) => unknown
}) {
  const [status, setStatus] = useState<any>()
  const [busy, work] = useState(false)
  const [test, result] = useState('')
  const rev = useRef(0)
  const refresh = () => {
    const n = ++rev.current
    call('inbox.settings')
      .then((s) => {
        if (rev.current === n) setStatus(s)
      })
      .catch(() => {})
  }
  useEffect(() => {
    refresh()
    window.addEventListener('focus', refresh)
    return () => {
      ++rev.current
      window.removeEventListener('focus', refresh)
    }
  }, [])
  const perform = async (method: string) => {
    work(true)
    try {
      const ok = await call(method)
      if (method === 'inbox.test') result(!ok ? 'failed' : status.sandbox ? 'sample' : 'sent')
    } catch {
      result('failed')
    } finally {
      work(false)
      refresh()
    }
  }
  return (
    <details className="inbox-config" data-qa="notifications-config">
      <summary>{t('通知详情与送达检查', 'Notification previews and delivery')}</summary>
      <label>
        {t('在系统和手机通知里显示标题和详情', 'Show titles and details on desktop and phone')}
        <input
          type="checkbox"
          disabled={!settings.notify}
          checked={!!settings.notificationDetails}
          onChange={(e) => update({ notificationDetails: e.target.checked })}
        />
      </label>
      <p>
        {t(
          '默认隐藏内容。开启后，系统或手机可能显示会话标题。应用内仍可查看通知。',
          'Previews are hidden by default. Enabling them may reveal chat titles. Notifications remain available inside Jarvis.',
        )}
      </p>
      {status && (
        <>
          <div className="note-check">
            <b>
              {status.sandbox
                ? t('隔离测试', 'Isolated test')
                : !settings.notify
                  ? t('桌面通知已关闭', 'Notifications off')
                  : !status.supported
                    ? t('系统通知不可用', 'Notifications unavailable')
                    : status.diagnostic === 'failed'
                      ? t('上次提交失败', 'Last delivery failed')
                      : status.diagnostic === 'shown'
                        ? t('系统已接收', 'Accepted by Windows')
                        : t('可尝试发送测试通知', 'Send a test to check delivery')}
            </b>
            <button className="ic" title={t('刷新', 'Refresh')} onClick={refresh}>
              <RefreshCw size={15} />
            </button>
          </div>
          <p>
            {status.shortcut === 'ready'
              ? t('开始菜单快捷方式已就绪。', 'Start menu shortcut ready.')
              : status.shortcut === 'unavailable'
                ? t(
                    '无法定位当前用户的开始菜单。仍可在 Jarvis 内查看通知。',
                    'The current user’s Start menu could not be located. You can still check notifications in Jarvis.',
                  )
                : status.shortcut === 'conflict'
                  ? t(
                      '已存在其他同名快捷方式，未覆盖。',
                      'A different shortcut has the same name. It has not been changed.',
                    )
                  : t(
                      '便携版可为当前用户创建开始菜单快捷方式，帮助 Windows 识别通知来源。',
                      'Create a Start menu shortcut for this Windows user to identify notifications from this portable copy.',
                    )}
          </p>
          <div className="inbox-actions">
            {['missing', 'moved'].includes(status.shortcut) && (
              <button
                className="j-btn"
                data-qa="install-shortcut"
                disabled={busy}
                onClick={() => perform('inbox.install')}
              >
                {status.shortcut === 'moved'
                  ? t('更新快捷方式', 'Update shortcut')
                  : t('创建快捷方式', 'Create shortcut')}
              </button>
            )}
            <button
              data-qa="test-notification"
              className="j-btn"
              disabled={busy || !settings.notify}
              onClick={() => perform('inbox.test')}
            >
              {t('测试通知', 'Test notification')}
            </button>
            <button className="j-flat" disabled={status.sandbox} onClick={() => perform('inbox.system')}>
              {t('打开系统通知设置', 'Windows notification settings')}
            </button>
          </div>
          {test && (
            <p role="status">
              {test === 'failed'
                ? t(
                    '操作失败，请检查 Windows 通知与快捷方式。',
                    'Check Windows notifications and the shortcut.',
                  )
                : test === 'sample'
                  ? t('仅写入测试收件箱。', 'Added to the test inbox only.')
                  : t('已提交，请确认是否收到。', 'Submitted. Check for a notification.')}
            </p>
          )}
        </>
      )}
    </details>
  )
}
