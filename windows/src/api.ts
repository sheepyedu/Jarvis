export function call<T = any>(method: string, payload: any = {}): Promise<T> {
  return (window as any).jarvis.call(method, payload).then(({ error, data }: any) => {
    if (error) throw new Error(error)
    return data
  })
}
export function on(topic: string, fn: (data: any) => void): () => void {
  return (window as any).jarvis.on(topic, fn)
}
export function toast(message: any) {
  window.dispatchEvent(new CustomEvent('notice', { detail: String(message?.message || message) }))
}
export function navigate(page: string, initial?: any) {
  window.dispatchEvent(new CustomEvent('navigate', { detail: { page, initial } }))
}
export const run = (method: string, payload: any = {}) => call(method, payload).catch(toast)
const keys = new Set([
  'jarvis',
  'codex',
  'claude',
  'dsh',
  'antigravity',
  'orca',
  'github',
  'slack',
  'notion',
  'gmail',
  'feishu',
  'linear',
  'google',
  'whatsapp',
  'x',
  'browser',
  'apple',
  'wechat',
  'zoom',
  'messages',
  'calendar',
  'vscode',
  'youtube',
  'teams',
])
export function icon(key: string) {
  key = String(key).replace('-remote', '').replace('-export', '')
  return './icons/' + (keys.has(key) ? key : 'jarvis') + '.png'
}
export const labels = {
  codex: 'Codex',
  claude: 'Claude Code',
  dsh: 'DSH',
  antigravity: 'Antigravity',
  orca: 'Orca',
}
export const basename = (path: string) => path.split(/[\\/]/).pop()

// Only terminal views that currently own a process can lose work on unmount.
export const activeTerminals = new Map<string, { id: string; persistent: boolean }>()
export function hostLabel(h, withDirectory = true) {
  const server = (h.user ? h.user + '@' : '') + h.host + ':' + (h.port || 22)
  return server + (withDirectory ? ' · ' + (h.cwd || '~') : '')
}
export function confirmTerminal(id: string, proceed: () => void) {
  const current = activeTerminals.get(id)
  if (!current || current.persistent) return proceed()
  window.dispatchEvent(new CustomEvent('end-local-terminal', { detail: { id, current, proceed } }))
}
