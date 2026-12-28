'use strict'

const { provider, safeCwd, desktopExecutable, launchDesktop } = require('./agents-platform.cjs')

// Desktop is an external window. It never consumes or creates an agent
// session, a grant, a terminal handle, an attachment or a queued prompt.
function createDesktop({ store, config, root, sandbox, launch = launchDesktop }) {
  const starting = new Set()
  return async function desktop(p = {}) {
    const agent = p.agent
    provider(agent)
    if (p.host) throw Error('desktop_remote')
    // Retain the standalone sandbox smoke probe. Electron always supplies a
    // store, including in QA, and therefore always verifies a real Work row.
    if (!store && sandbox && Object.keys(p).length === 1) return { opened: false, simulated: true, agent }
    if (!store || typeof p.chatId !== 'string' || !p.chatId) throw Error('desktop_context')
    const action = p.action ?? 'open'
    if (
      !['inspect', 'open'].includes(action) ||
      Object.keys(p).some((k) => !['action', 'chatId', 'agent', 'sourceAgent', 'cwd', 'host'].includes(k))
    )
      throw Error('desktop_context')
    let c
    try {
      c = store.chat(p.chatId)
    } catch {
      throw Error('desktop_context')
    }
    if (c.host) throw Error('desktop_remote')
    if (
      c.id !== p.chatId ||
      c.work !== true ||
      c.mobile !== false ||
      c.archived !== false ||
      (c.cwd || '') !== (p.cwd || '') ||
      c.agent !== p.sourceAgent
    )
      throw Error('desktop_context')
    if (sandbox)
      return action === 'inspect'
        ? { agent, available: true, simulated: true }
        : { opened: false, simulated: true, agent }
    const override = config.read(agent).desktopPath
    const file = desktopExecutable(agent, override)
    if (action === 'inspect') return { agent, available: !!file, configured: !!override, simulated: false }
    if (!file) throw Error(override ? 'desktop_path' : 'desktop_missing')
    if (starting.has(agent)) throw Error('desktop_starting')
    let cwd
    try {
      cwd = safeCwd(c.cwd, root, false)
    } catch {
      throw Error('desktop_workspace')
    }
    starting.add(agent)
    try {
      return await launch(agent, cwd, file)
    } catch {
      throw Error('desktop_launch_failed')
    } finally {
      starting.delete(agent)
    }
  }
}
module.exports = { createDesktop }
