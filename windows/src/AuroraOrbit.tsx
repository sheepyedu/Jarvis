import React, { memo, useLayoutEffect, useRef, useState } from 'react'
import { Logo, useView } from './Shared'
import { call, on, icon, labels, navigate } from './api'
import { shader, type Frame, type Surface } from './AuroraShader'

import { orbit, vectorSurface } from './AuroraVector'
import PaintWorker from './AuroraPaint.worker?worker&inline'

const { sin, cos, abs, min, max, exp, hypot, PI } = Math
const clamp = (n: number, low = 0, high = 1) => max(low, min(high, n))
const smooth = (t: number) => t * t * (3 - 2 * t)
const mix = (a: number, b: number, t: number) => a + (b - a) * t

function place(
  nodes: HTMLButtonElement[],
  w: number,
  h: number,
  m: Frame,
  progress: number,
  seat: { x: number; y: number },
) {
  const seatX = seat.x,
    seatY = seat.y
  const density = clamp(min(w, h) / (nodes.length * (nodes.length > 20 ? 27 : 21)), 0.35)
  nodes.forEach((el, i) => {
    const seed = i * 2.39996,
      slot = (i + 0.48 + 0.048 * sin(seed)) / nodes.length
    const base = 2 * PI * slot - 2.75 - m.time * 0.132,
      a = base + 0.036 * sin(2 * base + 0.24 * m.time)
    const r = orbit(a, w, h, m)
    const startX = clamp(w * (0.5 + 0.423 * r * cos(a)), 28, w - 28)
    const startY = clamp(h * (0.52 + 0.383 * r * sin(a)), 88, h - 32)
    const depth = 0.5 + 0.5 * cos(seed + 0.83 * sin(m.time * 0.44 + seed) + 0.53 * a)
    const delay = 0.19 * (0.5 + 0.5 * sin(seed + 0.65)),
      p = clamp((progress - delay) / 0.74),
      ease = smooth(p),
      wave = sin(ease * PI)
    const x = mix(startX, seatX, ease) + (startY - seatY) * 0.15 * wave
    const y = mix(startY, seatY, ease) - (startX - seatX) * 0.13 * wave - 55 * wave
    const scale = (0.62 + 0.38 * depth) * density * (1 - 0.87 * ease)
    el.style.transform = 'translate3d(' + (x - 14) + 'px,' + (y - 14) + 'px,0) scale(' + scale + ')'
    const badge = el.firstElementChild as HTMLElement
    badge.style.opacity = String(min(1, (1 - p) * 8))
  })
}

const dpr = () => min(typeof window !== 'undefined' ? window.devicePixelRatio || 1 : 1, 2)
const backingWidth = (w: number) => Math.floor(min(w * dpr(), 3840))
const backingHeight = (h: number) => Math.floor(min(h * dpr(), 2400))
function resizeBacking(c: HTMLCanvasElement, w: number, h: number) {
  const width = backingWidth(w),
    height = backingHeight(h)
  if (width !== c.width) c.width = width
  if (height !== c.height) c.height = height
}

// The fallback renderer used to stall every outgoing route while Chromium
// rasterized a conic gradient on the UI thread. Retain at most one in-flight
// bitmap and the latest requested state. Never queue a backlog of old frames.
function fallback(canvas: HTMLCanvasElement): Surface {
  canvas.dataset.engine = 'canvas'
  if (typeof Worker === 'undefined' || typeof OffscreenCanvas === 'undefined') return vectorSurface(canvas)
  let worker: Worker
  try {
    worker = new PaintWorker()
  } catch {
    return vectorSurface(canvas)
  }
  canvas.dataset.paint = 'worker'
  let view: CanvasRenderingContext2D | null = null
  const route = canvas.closest('main')
  let active = false,
    closed = false,
    painted = false,
    paintedLight: boolean | undefined
  type Sample = { w: number; h: number; light: boolean; m: Frame }
  let queued: Sample | undefined, latest: Sample | undefined, direct: Surface | undefined
  let previewCanvas: HTMLCanvasElement | undefined, preview: Surface | undefined
  const visible = () => !closed && !document.hidden && !route?.inert
  function ensureView() {
    if (!view) view = canvas.getContext('2d', { alpha: false })
    return view
  }
  // Paint an immediate low-cost synchronous frame on frame 1 or theme change
  // so light/dark Aurora is always visible before the worker frame returns.
  function paintImmediate(s: Sample) {
    const target = ensureView()
    if (!target || !s.w || !s.h) return
    if (!previewCanvas) {
      previewCanvas = document.createElement('canvas')
      preview = vectorSurface(previewCanvas)
    }
    const bw = backingWidth(s.w),
      bh = backingHeight(s.h)
    const scale = min(1, Math.sqrt(280000 / max(1, bw * bh)))
    const pw = max(1, Math.round(bw * scale)),
      ph = max(1, Math.round(bh * scale))
    if (previewCanvas.width !== pw) previewCanvas.width = pw
    if (previewCanvas.height !== ph) previewCanvas.height = ph
    if (preview?.paint(s.w, s.h, s.light, s.m, true)) {
      resizeBacking(canvas, s.w, s.h)
      target.drawImage(previewCanvas, 0, 0, canvas.width, canvas.height)
      painted = true
      paintedLight = s.light
      if (!canvas.dataset.painted) canvas.dataset.painted = 'true'
    }
  }
  function begin(s: Sample) {
    active = true
    worker.postMessage({ ...s, width: backingWidth(s.w), height: backingHeight(s.h) })
  }
  function failed() {
    if (closed || direct) return
    active = false
    queued = undefined
    worker.terminate()
    canvas.dataset.paint = 'main'
    direct = vectorSurface(canvas)
    if (visible() && latest) {
      resizeBacking(canvas, latest.w, latest.h)
      direct.paint(latest.w, latest.h, latest.light, latest.m, true)
      painted = true
      paintedLight = latest.light
      if (!canvas.dataset.painted) canvas.dataset.painted = 'true'
    }
  }
  worker.onerror = failed
  worker.onmessageerror = failed
  worker.onmessage = ({ data }) => {
    active = false
    const bitmap = data?.bitmap as ImageBitmap
    if (!bitmap) {
      failed()
      return
    }
    let stale = false
    try {
      if (!direct && visible() && latest) {
        if (data.light === latest.light && data.w === latest.w && data.h === latest.h) {
          const target = ensureView()
          if (target) {
            // Changing either dimension clears an opaque canvas to black. Keep the
            // last bitmap visible until its replacement can be drawn in this task.
            resizeBacking(canvas, data.w, data.h)
            target.drawImage(bitmap, 0, 0, canvas.width, canvas.height)
            painted = true
            paintedLight = data.light
            if (!canvas.dataset.painted) canvas.dataset.painted = 'true'
          }
        } else {
          stale = true
        }
      }
    } finally {
      bitmap.close()
    }
    if (queued && visible()) {
      const next = queued
      queued = undefined
      begin(next)
    } else if (stale && latest && visible()) {
      begin(latest)
    } else queued = undefined
  }
  return {
    fps: 20,
    close() {
      closed = true
      worker.terminate()
      direct?.close()
      preview?.close()
      previewCanvas = preview = undefined
      queued = latest = undefined
    },
    paint(w, h, light, m, still) {
      if (closed) return false
      if (direct) return direct.paint(w, h, light, m, still)
      latest = { w, h, light, m: { ...m } }
      if (!painted || paintedLight !== light) paintImmediate(latest)
      if (active) queued = latest
      else begin(latest)
      return true
    },
  }
}

type Connector = { source: string; enabled: boolean }
const art = (name: string) =>
  ({
    'google-workspace': 'google',
    'ms-teams': 'teams',
    'wechat-export': 'wechat',
    'apple-reminders': 'apple',
    'apple-weather': 'apple',
    'codex-remote': 'codex',
  })[name] || name
function useConnectors(canvas: React.RefObject<HTMLCanvasElement>) {
  const [items, setItems] = useState<Connector[]>([])
  useLayoutEffect(() => {
    let epoch = 0,
      timer = 0,
      retry = 0,
      dirty = true
    const route = canvas.current.closest('main')
    const visible = () => !document.hidden && !route?.inert
    function update(rows: Connector[]) {
      setItems((old) =>
        old.length === rows.length &&
        old.every((row, i) => row.source === rows[i].source && row.enabled === rows[i].enabled)
          ? old
          : rows,
      )
    }
    const read = () => {
      if (!dirty || !visible()) return
      const id = ++epoch
      dirty = false
      window.clearTimeout(timer)
      // The desktop returns one row per connected source, never activity,
      // account names, paths, or credentials. Disabled sources stay dimmed.
      call<{ items: Connector[] }>('connectors.orbit')
        .then((reply) => {
          if (id !== epoch) return
          const rows = reply.items.filter((x) => x.source && x.source !== 'jarvis')
          if (!visible()) {
            dirty = true
            return
          }
          retry = 0
          update(rows)
        })
        .catch(() => {
          if (id !== epoch) return
          dirty = true
          update([])
          if (visible() && retry < 3) timer = window.setTimeout(read, 250 * 4 ** retry++)
        })
    }
    const invalidate = () => {
      epoch++
      dirty = true
      retry = 0
      read()
    }
    const off = on('connectors.orbit.changed', invalidate)
    const observer = new MutationObserver(read)
    if (route) observer.observe(route, { attributes: true, attributeFilter: ['inert'] })
    document.addEventListener('visibilitychange', read)
    read()
    return () => {
      epoch++
      window.clearTimeout(timer)
      off()
      observer.disconnect()
      document.removeEventListener('visibilitychange', read)
    }
  }, [])
  return items
}
type Params = { light: boolean; editing: boolean; count: number }
export const AuroraOrbit = memo(function AuroraOrbit({ light, editing, count }: Params) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const group = useRef<HTMLDivElement>(null)
  const boundsRef = useRef<HTMLDivElement>(null)
  const [cpu, recover] = useState(false)
  const [tooltip, setTooltip] = useState<{
    source: string
    enabled: boolean
    x: number
    y: number
  } | null>(null)
  const sources = useConnectors(canvas)
  const replaceNodes = useRef<() => void>(null)
  useLayoutEffect(() => {
    replaceNodes.current?.()
  }, [sources])
  useLayoutEffect(() => {
    if (editing) setTooltip(null)
  }, [editing])
  const latest = useRef<Params>({ light, editing, count })
  const update = useRef<(value: Params) => void>(null)
  const { t } = useView()
  const names = {
    browser: t('浏览器', 'Browser'),
    github: 'GitHub',
    gmail: 'Gmail',
    whatsapp: 'WhatsApp',
    calendar: t('日历', 'Calendar'),
    wechat: t('微信', 'WeChat'),
    google: 'Google Workspace',
    notion: 'Notion',
    zoom: 'Zoom',
    x: 'X',
    linear: 'Linear',
    messages: t('信息', 'Messages'),
    feishu: t('飞书', 'Feishu'),
    teams: 'Microsoft Teams',
    slack: 'Slack',
    youtube: 'YouTube',
    vscode: 'Visual Studio Code',
    usage: t('应用使用', 'App usage'),
    apple: t('提醒事项', 'Reminders'),
    'just-press-record': 'Just Press Record',
    'codex-remote': t('远程 Codex', 'Remote Codex'),
    'apple-weather': t('天气', 'Weather'),
    'tencent-meeting': t('腾讯会议', 'Tencent Meeting'),
    'wechat-export': t('微信导出', 'WeChat export'),
    'google-workspace': 'Google Workspace',
    'ms-teams': 'Microsoft Teams',
    'apple-reminders': t('提醒事项', 'Reminders'),
  }
  useLayoutEffect(() => {
    const value = { light, editing, count }
    latest.current = value
    update.current?.(value)
  }, [light, editing, count])
  useLayoutEffect(() => {
    const c = canvas.current
    const root = c.closest<HTMLElement>('.j-home')!
    const route = root.closest('main')
    const reduced = matchMedia('(prefers-reduced-motion: reduce)')
    let nodes = Array.from(group.current.querySelectorAll('button'))
    let { light, editing, count } = latest.current
    let renderer: Surface
    try {
      renderer = (!cpu && shader(c)) || fallback(c)
    } catch {
      recover(true)
      return
    }
    const m: Frame = {
      time: 2,
      focus: +editing,
      typing: 0,
      age: 10,
      x: 0,
      y: 0,
      originX: 0,
      originY: 0,
      grab: 0,
    }
    const vector = c.dataset.engine === 'canvas'
    // The canvas path retraces the actual folds even when there is no input.
    // Use more samples while interacting without running a software GPU.
    let interactiveUntil = 0
    const wake = (ms: number) => {
      if (vector && !reduced.matches) interactiveUntil = performance.now() + ms
    }
    const seat = { x: 0, y: 0 }
    let w = 0,
      h = 0,
      left = 0,
      top = 0,
      dx = 0,
      dy = 0,
      pressure = 0,
      velocity = 0
    let flight = +editing,
      from = flight,
      elapsed = 0.88
    let last = 0,
      raf = 0,
      paused = true,
      timer = 0,
      dirty = true,
      force = true,
      dragging = false,
      hovered = false
    const animate = () =>
      nodes.map((node, i) =>
        node.animate([{ opacity: 0.89 }, { opacity: 1 }, { opacity: 0.89 }], {
          duration: 5662,
          delay: -i * 2162,
          iterations: Infinity,
          easing: 'ease-in-out',
        }),
      )
    let tracks = animate()
    let previous = new Map(nodes.map((node) => [node.dataset.source, node.dataset.muted]))
    const measure = () => {
      const b = root.getBoundingClientRect()
      if (!b.width || !b.height) return false
      const resized = w !== c.clientWidth || h !== c.clientHeight
      w = c.clientWidth
      h = c.clientHeight
      if (!seat.x) {
        seat.x = w / 2
        seat.y = h / 2
      }
      left = b.left
      top = b.top
      dirty = false
      if (resized) force = true
      return true
    }
    const draw = (now: number) => {
      raf = 0
      if (route?.inert || document.hidden) return
      if (!paused && reduced.matches) {
        preference()
        return
      }
      if (!paused) raf = requestAnimationFrame(draw)
      if (dirty && !timer && !measure()) return
      if (!w || !h) return
      const fps = !document.hasFocus() ? 12 : vector && now < interactiveUntil ? 30 : renderer.fps
      if ((!force || (vector && !paused)) && last && now - last < 1000 / fps - 1) return
      const dt = last ? clamp((now - last) / 1000, 0, 0.08) : 0
      last = now
      if (reduced.matches) {
        velocity = m.grab = pressure = m.typing = 0
        m.focus = flight = +editing
        m.age = 10
        elapsed = 0.88
      } else {
        const rate = editing ? 11.5 : 9.2,
          delta = m.focus - Number(editing)
        const slope = velocity + delta * rate,
          decay = exp(-rate * dt)
        velocity = (velocity - rate * dt * slope) * decay
        m.focus = Number(editing) + (delta + dt * slope) * decay
        const pull = 1 - exp(-dt * (pressure > 0 ? 14 : 6.8))
        m.x = mix(m.x, dx, pull)
        m.y = mix(m.y, dy, pull)
        m.grab = mix(m.grab, pressure, pull)
        m.typing *= exp(-dt * 4.3)
        m.age = min(10, m.age + dt)
        m.time += dt * (0.81 + 0.38 * m.grab + 0.65 * m.typing + 0.3 * abs(velocity))
        elapsed = min(0.88, elapsed + dt)
        flight = mix(from, +editing, elapsed / 0.88)
      }
      if (c.dataset.paint !== 'worker') resizeBacking(c, w, h)
      if (!renderer.paint(w, h, light, m, paused && force)) return
      force = false
      if (nodes.length && flight < 1) {
        if (editing && elapsed < 0.88) {
          const book = root.querySelector('[data-qa=home-book]')?.getBoundingClientRect()
          if (book && book.width) {
            seat.x = book.x + book.width / 2 - left
            seat.y = book.y + book.height / 2 - top
          }
        }
        place(nodes, w, h, m, flight, seat)
      }
      group.current.hidden = flight >= 1
    }
    const sync = () => {
      const hidden = route?.inert || document.hidden
      const blocked = hidden || !!document.querySelector('dialog[open]')
      const freeze =
        blocked ||
        reduced.matches ||
        (!editing && (hovered || group.current.contains(document.activeElement)))
      if (freeze !== paused || !last || reduced.matches) {
        paused = freeze
        last = 0
        for (const track of tracks) {
          if (reduced.matches) track.cancel()
          else if (freeze) track.pause()
          else track.play()
        }
      }
      if (blocked) {
        dragging = false
        pressure = 0
      }
      if (raf) cancelAnimationFrame(raf)
      raf = 0
      if (!hidden && (!paused || dirty || force)) raf = requestAnimationFrame(draw)
    }
    const resize = () => {
      dirty = true
      clearTimeout(timer)
      timer = 0
      if (route?.inert || document.hidden) return
      timer = window.setTimeout(() => {
        timer = 0
        sync()
      }, 95)
    }
    const visibility = () => {
      if (route?.inert || document.hidden) {
        hovered = false
        clearTimeout(timer)
        timer = 0
      }
      sync()
    }
    function preference() {
      last = 0
      force = true
      sync()
    }
    const aim = (e: PointerEvent, p: number) => {
      wake(dragging ? 1050 : 620)
      dx = e.clientX - left
      dy = e.clientY - top
      pressure = p
      if (m.grab < 0.001) {
        m.x = dx
        m.y = dy
      }
    }
    const move = (e: PointerEvent) => {
      const over = !!(e.target as Element).closest('.j-orbit')
      if (over !== hovered) {
        hovered = over
        sync()
      }
      if (!reduced.matches && !over && !(e.target as Element).closest('form,.j-cmd,.aurora-actions'))
        aim(e, dragging ? 1.72 : 0.86)
    }
    const leave = () => {
      hovered = false
      if (!dragging && pressure) {
        pressure = 0
        wake(920)
      }
      sync()
    }
    const press = (e: PointerEvent) => {
      if (
        e.button !== 0 ||
        reduced.matches ||
        (e.target as Element).closest('form,button,.j-cmd,.aurora-actions')
      )
        return
      dragging = true
      aim(e, 1.65)
      m.age = 0
      m.originX = dx
      m.originY = dy
    }
    const release = (e: PointerEvent) => {
      if (dragging) {
        dragging = false
        aim(e, root.contains(e.target as Node) ? 0.8 : 0)
      }
    }
    const lost = (e: Event) => {
      e.preventDefault()
      recover(true)
    }
    const orbitFocus = () =>
      queueMicrotask(() => {
        if (group.current) sync()
      })
    update.current = (next) => {
      if (reduced.matches && next.light === light && next.editing === editing) {
        count = next.count
        return
      }
      if (next.count !== count && next.editing) {
        m.typing = min(1, m.typing + 0.58)
        wake(830)
      }
      if (next.editing !== editing) {
        wake(1170)
        elapsed = 0
        from = flight
        hovered = false
      }
      editing = next.editing
      light = next.light
      count = next.count
      force = true
      sync()
    }
    replaceNodes.current = () => {
      for (const track of tracks) track.cancel()
      nodes = Array.from(group.current.querySelectorAll('button'))
      tracks = animate()
      hovered = false
      last = 0
      if (w && h && flight < 1) {
        place(nodes, w, h, m, flight, seat)
        // A new connection or availability change ripples from the actual
        // badge. Never look up the underlying account or its recent records.
        if (!editing && !route?.inert && !document.hidden && !reduced.matches) {
          const added = nodes.find((n) => previous.get(n.dataset.source) !== n.dataset.muted)
          const changed = added || (previous.size > nodes.length && nodes[0])
          if (changed) {
            const box = changed.getBoundingClientRect()
            m.originX = box.x + box.width / 2 - left
            m.originY = box.y + box.height / 2 - top
            m.age = 0
            wake(1050)
          }
        }
      }
      previous = new Map(nodes.map((node) => [node.dataset.source, node.dataset.muted]))
      sync()
    }
    const ro = new ResizeObserver(resize)
    ro.observe(c)
    const mo = new MutationObserver(visibility)
    if (route) mo.observe(route, { attributes: true, attributeFilter: ['inert'] })
    mo.observe(document.body, { attributes: true, attributeFilter: ['open'], subtree: true })
    const ctl = new AbortController(),
      options = { signal: ctl.signal }
    c.addEventListener('webglcontextlost', lost, options)
    document.addEventListener('visibilitychange', visibility, options)
    reduced.addEventListener('change', preference, options)
    for (const event of ['focus', 'blur']) window.addEventListener(event, sync, options)
    root.addEventListener('pointermove', move, options)
    root.addEventListener('pointerleave', leave, options)
    root.addEventListener('pointerdown', press, options)
    window.addEventListener('pointerup', release, options)
    window.addEventListener('pointercancel', release, options)
    group.current.addEventListener('focusin', sync, options)
    group.current.addEventListener('focusout', orbitFocus, options)
    if (!route?.inert && !document.hidden && measure()) draw(performance.now())
    sync()
    return () => {
      replaceNodes.current = null
      update.current = null
      ctl.abort()
      ro.disconnect()
      mo.disconnect()
      clearTimeout(timer)
      cancelAnimationFrame(raf)
      for (const track of tracks) track.cancel()
      renderer.close()
    }
  }, [cpu])
  const showTooltip = (el: HTMLElement, source: string, enabled: boolean) => {
    if (editing) return
    const host = boundsRef.current?.getBoundingClientRect()
    if (!host || !host.width || !host.height) return
    const box = el.getBoundingClientRect()
    const cx = box.left + box.width / 2 - host.left
    const cy = box.top + box.height / 2 - host.top
    const width = 236
    const x = clamp(cx, width / 2 + 12, max(width / 2 + 12, host.width - width / 2 - 12))
    const rawY = cy > host.height * 0.53 ? cy - 76 : cy + 76
    const y = clamp(rawY, 96, max(96, host.height - 56))
    setTooltip({ source, enabled, x, y })
  }
  const tipName = tooltip ? art(tooltip.source) : ''
  const tipLabel = tooltip
    ? names[tooltip.source] || labels[tipName] || names[tipName] || tooltip.source
    : ''
  return (
    <div className="aurora-bounds" ref={boundsRef}>
      <canvas key={String(cpu)} ref={canvas} aria-hidden="true" />
      <div
        ref={group}
        className="aurora-orbit"
        inert={editing}
        role="group"
        aria-label={t('打开连接器', 'Open connectors')}
      >
        {sources.map(({ source, enabled }) => {
          const name = art(source)
          const title =
            (names[source] || labels[name] || names[name] || source) +
            (enabled ? '' : t(' · 已暂停', ' · Paused'))
          return (
            <button
              type="button"
              key={source}
              data-source={source}
              data-muted={!enabled}
              className="j-orbit"
              aria-label={title}
              onPointerEnter={(e) => showTooltip(e.currentTarget, source, enabled)}
              onPointerLeave={() => setTooltip((cur) => (cur?.source === source ? null : cur))}
              onFocus={(e) => showTooltip(e.currentTarget, source, enabled)}
              onBlur={() => setTooltip((cur) => (cur?.source === source ? null : cur))}
              onClick={() => navigate('connectors', source)}
            >
              <span className="aurora-badge">
                {icon(name) === icon('jarvis') ? (
                  <b aria-hidden="true">{Array.from(String(title))[0]?.toUpperCase()}</b>
                ) : (
                  <Logo name={name} size={name === 'codex' ? 21 : 17} />
                )}
              </span>
            </button>
          )
        })}
      </div>
      {!editing && tooltip && (
        <div
          key={tooltip.source}
          className="aurora-tooltip"
          role="tooltip"
          style={{ left: tooltip.x, top: tooltip.y }}
        >
          <div className="aurora-tooltip-head">
            <Logo name={tipName} size={21} />
            <strong className="truncate">{tipLabel}</strong>
            <span
              className={'aurora-tooltip-dot ' + (tooltip.enabled ? 'live' : 'paused')}
              aria-hidden="true"
            />
          </div>
          <p>
            {tooltip.enabled
              ? t('已连接 · 自动同步已开启', 'Connected · Sync active')
              : t('已暂停 · 同步已关闭', 'Paused · Sync disabled')}
          </p>
          <small>{t('点击打开连接器管理同步状态', 'Click to manage sync in Connectors')}</small>
        </div>
      )}
    </div>
  )
})
