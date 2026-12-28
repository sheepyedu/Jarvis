import { useLayoutEffect, useRef } from 'react'

// React's autoFocus fires before a native dialog is open. Mark the intended
// control explicitly and close before removal so Chromium can restore focus.
export function usePresentDialog() {
  const ref = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => {
    const d = ref.current!
    const opener = document.activeElement
    const selection =
      (opener instanceof HTMLTextAreaElement || opener instanceof HTMLInputElement) &&
      opener.selectionStart !== null
        ? { start: opener.selectionStart, end: opener.selectionEnd, direction: opener.selectionDirection }
        : null
    d.showModal()
    d.querySelector<HTMLElement>('[data-initial-focus]:not(:disabled)')?.focus({ preventScroll: true })
    return () => {
      d.close()
      // When the dialog unmounts, Chromium can return keyboard focus to the
      // editor without restoring its caret. Reapply the existing selection
      // after the commit, only if navigation hasn't moved focus elsewhere.
      const target = document.activeElement
      if (
        target === opener &&
        selection &&
        (target instanceof HTMLTextAreaElement || target instanceof HTMLInputElement)
      )
        queueMicrotask(() => {
          if (document.activeElement === target && target.selectionStart !== null)
            target.setSelectionRange(selection.start, selection.end, selection.direction)
        })
    }
  }, [])
  return ref
}
