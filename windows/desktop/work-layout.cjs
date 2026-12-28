'use strict'

// A layout references existing conversations in this profile only. Never
// serialize a chat object, terminal surface, pending action or permission.
const key = 'work.layout.v1'
function normalize(store, value) {
  const unique = (ids) => (Array.isArray(ids) ? [...new Set(ids)] : [])
  const requested = unique(value?.tabs).filter((id) => typeof id === 'string' && id)
  const valid = new Set(requested.length ? store.workTabs(requested) : [])
  const tabs = requested.filter((id) => valid.has(id))
  const members = unique(value?.group)
    .filter((id) => valid.has(id))
    .slice(0, 3)
  const group = members.length > 1 ? members : []
  const focus = valid.has(value?.focus) ? value.focus : members[0] || tabs.at(-1) || ''
  const sizes = value?.ratios
  const ratios =
    group.length &&
    value.group.length === group.length &&
    Array.isArray(sizes) &&
    sizes.length === group.length &&
    sizes.every((n) => Number.isFinite(n) && n > 0 && n < 1) &&
    Math.abs(sizes.reduce((a, b) => a + b, 0) - 1) < 1e-6
      ? sizes
      : []
  return { tabs, focus, group, ratios, vertical: value?.vertical === true }
}
function readWorkLayout(store) {
  try {
    return normalize(store, store.get(key, null))
  } catch (error) {
    // A malformed optional snapshot must not prevent startup.
    if (error instanceof SyntaxError) return normalize(store, null)
    throw error
  }
}
function saveWorkLayout(store, value) {
  if (!Array.isArray(value?.tabs)) throw new Error('Invalid work layout')
  return store.put(key, normalize(store, value))
}
module.exports = { readWorkLayout, saveWorkLayout }
