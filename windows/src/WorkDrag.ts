import type { PointerEvent as ReactPointer } from 'react'

type Direction = 'L' | 'R' | 'T' | 'B'
type Target = { tab: boolean; id: string; edge: Direction; index: number }

// Internal drags never leave the renderer. Some remote desktops coalesce
// moves into the final mouse-up, too late for native dragover/drop.
export function trackWorkDrag(
  event: ReactPointer<HTMLElement>,
  key: string,
  panes: string[],
  vertical: boolean,
  preview: (zone: string) => void,
  commit: (target: Target) => void,
  release: { current: () => void },
) {
  if (!event.isPrimary || event.button !== 0 || (event.target as Element).closest('button')) return
  const source = event.currentTarget,
    workspace = source.closest('.workspace')
  if (!workspace) return
  release.current()
  const { pointerId, clientX, clientY } = event
  const from = panes.indexOf(key)
  const limit = panes.length >= 3 && from < 0
  let floating: HTMLElement | undefined, marked: HTMLElement | undefined
  let cancelled = false
  function hit(x: number, y: number): Target | undefined {
    const el = document.elementFromPoint(x, y)
    if (!el || !workspace.contains(el)) return
    const tab = el.closest<HTMLElement>('.work-tabs [data-tab]')
    const container = tab || el.closest<HTMLElement>('.work-panes > .pane')
    if (!container) return
    const id = container.dataset.tab || container.dataset.workId
    if (!id || id === key) return
    const index = panes.indexOf(id)
    const box = container.getBoundingClientRect()
    const dx = (x - box.left) / box.width,
      dy = (y - box.top) / box.height
    if (tab) return { id, tab: true, index, edge: dx < 0.5 ? 'L' : 'R' }
    if (index < 0) return
    // Crossing a pane title reorders the panes without rotating the split.
    if (from >= 0 && el.closest('.pane-title')) {
      const before = from > index
      return { id, tab: false, index, edge: vertical ? (before ? 'T' : 'B') : before ? 'L' : 'R' }
    }
    const row = dx > 0.25 && dx < 0.75 && Math.min(dy, 1 - dy) < Math.min(dx, 1 - dx)
    return { id, tab: false, index, edge: row ? (dy < 0.5 ? 'T' : 'B') : dx < 0.5 ? 'L' : 'R' }
  }
  const far = (e: PointerEvent) => Math.hypot(e.clientX - clientX, e.clientY - clientY) >= 5
  function clearMark() {
    marked?.removeAttribute('data-insert')
    marked = undefined
  }
  function move(e: PointerEvent) {
    if (e.pointerId !== pointerId || cancelled) return
    if (!floating) {
      if (!far(e)) return
      floating = document.createElement('div')
      floating.className = 'work-float'
      floating.setAttribute('aria-hidden', 'true')
      floating.textContent = source.querySelector('.truncate')?.textContent || ''
      document.body.append(floating)
    }
    const left = Math.max(4, Math.min(innerWidth - floating.offsetWidth - 4, e.clientX + 11))
    const top = Math.max(4, Math.min(innerHeight - 42, e.clientY + 10))
    floating.style.transform = 'translate3d(' + left + 'px,' + top + 'px,0)'
    const target = hit(e.clientX, e.clientY)
    clearMark()
    if (target?.tab) {
      marked = document.elementFromPoint(e.clientX, e.clientY)?.closest<HTMLElement>('[data-tab]')
      if (marked) marked.dataset.insert = target.edge
    }
    preview(target && !target.tab && !limit ? target.index + target.edge : '')
  }
  function keydown(e: KeyboardEvent) {
    if (e.key !== 'Escape') return
    e.preventDefault()
    e.stopPropagation()
    cancelled = true
    clearMark()
    floating?.remove()
    preview('')
  }
  function finish(e?: Event) {
    if (e instanceof PointerEvent && e.pointerId !== pointerId) return
    window.removeEventListener('pointermove', move, true)
    window.removeEventListener('pointerup', finish, true)
    window.removeEventListener('pointercancel', finish, true)
    window.removeEventListener('blur', finish)
    window.removeEventListener('keydown', keydown, true)
    source.removeEventListener('lostpointercapture', finish)
    release.current = () => {}
    floating?.remove()
    clearMark()
    preview('')
    if (source.hasPointerCapture(pointerId)) source.releasePointerCapture(pointerId)
    if (!(e instanceof PointerEvent) || e.type !== 'pointerup') return
    if (!cancelled && !floating && !far(e)) return
    // Captured pointers may synthesize a click on the source after release.
    const suppress = (next: MouseEvent) => {
      if (next.composedPath().includes(source)) {
        next.stopImmediatePropagation()
        next.preventDefault()
      }
    }
    window.addEventListener('click', suppress, true)
    window.addEventListener('dblclick', suppress, true)
    setTimeout(() => {
      window.removeEventListener('click', suppress, true)
      window.removeEventListener('dblclick', suppress, true)
    }, 0)
    if (cancelled) return
    const target = hit(e.clientX, e.clientY)
    if (target) commit(target)
  }
  if (!source.isConnected) return
  try {
    source.setPointerCapture(pointerId)
  } catch {
    return
  }
  release.current = finish
  window.addEventListener('pointermove', move, true)
  window.addEventListener('pointerup', finish, true)
  window.addEventListener('pointercancel', finish, true)
  window.addEventListener('blur', finish)
  window.addEventListener('keydown', keydown, true)
  source.addEventListener('lostpointercapture', finish)
}
