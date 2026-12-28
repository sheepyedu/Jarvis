'use strict'
// Like GitHubIdentity.swift, ask the authenticated gh process only for public
// presentation fields. Authentication and token storage stay with gh.
const { execFile } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { promisify } = require('node:util')
const { directories } = require('./agents-platform.cjs')
const loginPattern = /^[a-z\d](?:[a-z\d-]{0,37}[a-z\d])?$/i
async function photo(raw) {
  const u = new URL(raw)
  if (u.origin !== 'https://avatars.githubusercontent.com' || u.username || u.password) return
  const res = await fetch(u, { redirect: 'error', signal: AbortSignal.timeout(6000), credentials: 'omit' })
  const type = res.headers.get('content-type')?.split(';')[0]
  if (!res.ok || !/^image\/(png|jpeg|webp)$/.test(type) || !res.body) return
  let bytes = 0
  const parts = []
  for await (const chunk of res.body) {
    bytes += chunk.length
    if (bytes > 150000) return
    parts.push(chunk)
  }
  if (bytes) return 'data:' + type + ';base64,' + Buffer.concat(parts).toString('base64')
}
async function readViewer() {
  const gh = [...directories(), path.join(process.env.ProgramFiles || 'C:\\Program Files', 'GitHub CLI')]
    .map((x) => path.join(x, process.platform === 'win32' ? 'gh.exe' : 'gh'))
    .find((f) => fs.existsSync(f))
  if (!gh) throw Error('GitHub CLI unavailable')
  const { stdout } = await promisify(execFile)(
    gh,
    [
      'api',
      'graphql',
      '--hostname',
      'github.com',
      '-f',
      'query=query { viewer { login avatarUrl(size: 192) } }',
      '--jq',
      '.data.viewer',
    ],
    {
      cwd: os.homedir(),
      env: { ...process.env, GH_PROMPT_DISABLED: '1' },
      timeout: 10000,
      maxBuffer: 8192,
      windowsHide: true,
    },
  )
  const v = JSON.parse(stdout)
  if (!loginPattern.test(v?.login || '')) throw Error('GitHub login unavailable')
  return { login: v.login, avatar: await photo(v.avatarUrl).catch(() => undefined) }
}
function identity(getStore, sandbox, read = readViewer) {
  let cache,
    generation = 0
  const systemName = os.userInfo().username || os.hostname()
  function state() {
    if (!cache) {
      const name = getStore().prefs().name
      cache = {
        enabled: false,
        status: 'disconnected',
        customName: name === systemName ? '' : name,
        ...getStore().get('display-profile', {}),
        systemName,
      }
    }
    return { ...cache }
  }
  function display() {
    const p = state()
    return p.customName || p.login || systemName
  }
  function commit(p) {
    const s = getStore()
    const persist = () => {
      s.put('display-profile', p)
      s.put('settings', { ...s.prefs(), name: p.customName || p.login || systemName })
    }
    s.transaction(persist)
    cache = p
  }
  function rename(customName) {
    commit({ ...state(), customName })
  }
  function disconnect() {
    generation++
    commit({ systemName, enabled: false, status: 'disconnected', customName: state().customName })
  }
  async function refresh() {
    const request = ++generation
    let v
    try {
      if (sandbox) throw Error('isolated')
      v = await read()
    } catch {
      if (generation === request) {
        commit({ ...state(), status: 'unavailable' })
        throw Error(
          getStore().prefs().lang === 'en'
            ? 'Sign in to GitHub CLI and check the network.'
            : '请先登录 GitHub CLI 并检查网络。',
        )
      }
    }
    if (generation === request)
      commit({ ...state(), login: v.login, avatar: v.avatar, enabled: true, status: 'connected' })
  }
  return { state, display, rename, disconnect, refresh }
}
module.exports = { identity, photo }
