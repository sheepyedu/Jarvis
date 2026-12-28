// The IPC edit acknowledgement and the refreshed chat list are separate
// events. Keep only drafts in transit, in this renderer and identity only.
export function draftContext(c: any) {
  return JSON.stringify([c.agent, c.access, c.model, c.scope, c.cwd, c.board, c.host, c.mobile])
}
type Entry = { context: string; draft: string; draftAttachments: string[] }
const saving = new Map<string, Entry>()
export function pendingFor(c: any) {
  const entry = saving.get(c.id)
  return entry && entry.context === draftContext(c) ? entry : undefined
}
export function stageDraft(id: string, context: string, next: Pick<Entry, 'draft' | 'draftAttachments'>) {
  const entry = { context, ...next }
  saving.set(id, entry)
  return entry
}
export function forgetDraft(id: string, expected: Entry | undefined) {
  if (expected && saving.get(id) === expected) saving.delete(id)
}
export function reconcileDrafts(items: any[]) {
  if (!saving.size) return
  const remaining = new Set(saving.keys())
  for (const row of items) {
    if (!remaining.delete(row.id)) continue
    const item = pendingFor(row)
    if (
      !item ||
      row.archived ||
      (item.draft === (row.draft || '') &&
        JSON.stringify(item.draftAttachments) === JSON.stringify(row.draftAttachments || []))
    )
      saving.delete(row.id)
    if (!remaining.size) break
  }
  for (const id of remaining) saving.delete(id)
}
