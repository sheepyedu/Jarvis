'use strict'
const fs = require('node:fs')
const path = require('node:path')
const { randomUUID } = require('node:crypto')
const { provider, checkedText, isUnsafeWindowsPath } = require('./agents-platform.cjs')

function endpoint(raw) {
  if (!raw) return ''
  let url
  try {
    url = new URL(checkedText(raw, 'API 地址'))
  } catch {
    throw Error('无效的 API 地址')
  }
  if (
    url.username ||
    url.password ||
    url.search ||
    url.hash ||
    !(
      url.protocol === 'https:' ||
      (url.protocol === 'http:' && ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname))
    )
  )
    throw Error('API 仅允许 HTTPS 或本机 HTTP，不包含认证信息或查询参数')
  return url.href.replace(/\/+$/, '')
}
function absoluteProgram(raw, agent, desktop) {
  if (!raw) return ''
  const value = checkedText(raw, '客户端路径')
  if (isUnsafeWindowsPath(value)) throw Error('不安全的客户端路径')
  if (!path.isAbsolute(value) || !fs.statSync(value, { throwIfNoEntry: false })?.isFile())
    throw Error('请选择已安装的程序')
  if (process.platform === 'win32') {
    const allowed = desktop
      ? provider(agent).desktop.map((item) => path.basename(item).toLowerCase())
      : [provider(agent).cli + '.exe']
    if (!allowed.includes(path.basename(value).toLowerCase())) throw Error('请选择对应客户端的 .exe 文件')
  }
  const resolved = fs.realpathSync(value)
  if (isUnsafeWindowsPath(resolved)) throw Error('不安全的客户端路径')
  return resolved
}
function buildConfig({ sandbox, getSecret, setSecret }) {
  const cache = new Map()
  const read = (agent) => {
    provider(agent)
    if (cache.has(agent)) return cache.get(agent)
    const raw = !sandbox && getSecret?.('agents.config.' + agent)
    const config = {
      agent,
      path: '',
      desktopPath: '',
      apiKey: '',
      baseURL: '',
      model: '',
      revision: '',
      ...(raw ? JSON.parse(raw) : {}),
    }
    cache.set(agent, config)
    return config
  }
  const publicInfo = (agent) => {
    const { apiKey, ...rest } = read(agent)
    return { ...rest, hasKey: !!apiKey }
  }
  function configure(p) {
    const agent = p.agent,
      prev = read(agent),
      next = { ...prev }
    for (const key of ['path', 'desktopPath'])
      if (Object.hasOwn(p, key)) next[key] = absoluteProgram(p[key], agent, key === 'desktopPath')
    if (Object.hasOwn(p, 'baseURL')) next.baseURL = endpoint(p.baseURL)
    if (Object.hasOwn(p, 'apiKey')) next.apiKey = p.apiKey ? checkedText(p.apiKey, '密钥', 16384).trim() : ''
    if (Object.hasOwn(p, 'model')) {
      if (typeof p.model !== 'string' || (p.model && !/^[\w][\w.\/+:-]{0,255}$/.test(p.model)))
        throw Error('无效的模型名称')
      next.model = p.model
    }
    if (prev.baseURL !== next.baseURL && prev.apiKey && next.apiKey && !Object.hasOwn(p, 'apiKey'))
      throw Error('更换 API 地址时请重新输入密钥')
    if ((next.baseURL || next.apiKey) && !['codex', 'claude', 'dsh'].includes(agent))
      throw Error('该智能体请在客户端配置账户')
    if (!next.apiKey && prev.apiKey && p.apiKey === '' && next.baseURL === prev.baseURL) next.baseURL = ''
    if (next.baseURL && !next.apiKey) throw Error('自定义服务地址需要独立的 API 密钥')
    if (
      prev.path !== next.path ||
      prev.baseURL !== next.baseURL ||
      prev.apiKey !== next.apiKey ||
      prev.model !== next.model
    )
      next.revision = randomUUID()
    if (!sandbox) {
      if (!setSecret) throw Error('凭据存储不可用')
      setSecret('agents.config.' + agent, JSON.stringify(next))
    }
    cache.set(agent, next)
    return publicInfo(agent)
  }
  return { read, configure, publicInfo }
}
function applyConfig(config, args, env) {
  if (!config?.apiKey) return
  const { agent, apiKey, baseURL } = config
  switch (agent) {
    case 'codex': {
      delete env.OPENAI_API_KEY
      delete env.OPENAI_BASE_URL
      env.JARVIS_RESPONSES_KEY = apiKey
      const updates = [
        'model_provider="jarvis_api"',
        'model_providers.jarvis_api.name="Jarvis API"',
        'model_providers.jarvis_api.base_url=' + JSON.stringify(baseURL || 'https://api.openai.com/v1'),
        'model_providers.jarvis_api.wire_api="responses"',
        'model_providers.jarvis_api.env_key="JARVIS_RESPONSES_KEY"',
        'shell_environment_policy.exclude=["JARVIS_RESPONSES_KEY"]',
      ]
      for (const s of updates) args.push('-c', s)
      break
    }
    case 'claude':
      delete env.ANTHROPIC_AUTH_TOKEN
      delete env.CLAUDE_CODE_OAUTH_TOKEN
      env.ANTHROPIC_API_KEY = apiKey
      env.ANTHROPIC_BASE_URL = baseURL || 'https://api.anthropic.com'
      break
    case 'dsh':
      env.DEEPSEEK_API_KEY = apiKey
      env.DEEPSEEK_BASE_URL = baseURL || 'https://api.deepseek.com'
      break
  }
}
module.exports = { buildConfig, applyConfig, endpoint, absoluteProgram }
