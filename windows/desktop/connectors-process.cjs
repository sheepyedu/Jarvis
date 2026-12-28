'use strict'
const fs = require('node:fs')
const path = require('node:path')
const { spawn } = require('node:child_process')
const { createInterface } = require('node:readline')
function environment(root, resources) {
  const env = {}
  for (const [k, v] of Object.entries(process.env)) {
    if (
      /^(path|pathext|systemroot|windir|home|homedrive|homepath|userprofile|username|appdata|localappdata|programfiles(?:\(x86\))?|programdata|lang|lc_all|tz|https?_proxy|no_proxy|all_proxy|ssh_auth_sock|wecom_cli_config_dir)$/i.test(
        k,
      )
    )
      env[k] = v
  }
  const scratch = path.resolve(root, 'connector-tmp')
  fs.mkdirSync(scratch, { recursive: true, mode: 0o700 })
  return {
    ...env,
    TMP: scratch,
    TEMP: scratch,
    TMPDIR: scratch,
    JARVIS_FFMPEG: path.join(resources || '', 'ffmpeg.exe'),
  }
}
function cleanScratch(root) {
  const dir = path.resolve(root, 'connector-tmp')
  if (!fs.existsSync(dir)) return
  if (fs.lstatSync(dir).isSymbolicLink()) throw Error('linked_path')
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory() && !entry.isSymbolicLink() && /^job-[A-Za-z0-9]{6}$/.test(entry.name))
      fs.promises
        .rm(path.join(dir, entry.name), { recursive: true, force: true, maxRetries: 4 })
        .catch(() => {})
  }
}
function stop(child) {
  if (child.exitCode !== null || child.signalCode !== null || !child.pid) return
  if (process.platform === 'win32') {
    const taskkill = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'taskkill.exe')
    try {
      const p = spawn(taskkill, ['/PID', String(child.pid), '/T', '/F'], {
        windowsHide: true,
        stdio: 'ignore',
      })
      p.on('error', () => child.kill())
      p.on('close', () => child.kill())
      return
    } catch {}
  }
  child.kill()
}
function audioBridge(service, signal) {
  if (!service) return { tools: [], invoke: () => ({ error: 'unauthorized' }), take: () => [] }
  const allowed = ['memory_lookup', 'memory_create', 'memory_update']
  const reads = new Set()
  let pending = []
  const tools = service.dynamicTools
    .filter((d) => allowed.includes(d.name))
    .map((d) => {
      if (d.name === 'memory_lookup') return d
      const spec = d.inputSchema
      return {
        ...d,
        inputSchema: {
          ...spec,
          properties: {
            ...spec.properties,
            quote: { type: 'string', description: 'Exact phrase spoken in this clip.' },
          },
          required: [...spec.required, 'quote'],
        },
      }
    })
  async function invoke(name, args) {
    if (signal.aborted || !allowed.includes(name) || !args || typeof args !== 'object' || Array.isArray(args))
      return { error: 'unauthorized' }
    if (name === 'memory_lookup') {
      const result = await service.onTool(name, {
        ...args,
        frozen: true,
        limit: Math.min(args.limit || 10, 25),
      })
      if (args.id && result.items?.some((x) => x.id === args.id)) reads.add(args.id)
      return result
    }
    const { quote, ...fields } = args
    if (typeof quote !== 'string' || quote.trim().length < 2 || quote.length > 500)
      return { error: 'quote_required' }
    if (name === 'memory_update' && !reads.has(fields.id)) return { error: 'read_before_update' }
    if (name === 'memory_update') pending = pending.filter((x) => x.fields.id !== fields.id)
    pending.push({ name, quote: quote.trim(), fields: { ...fields, isPrivate: true } })
    return { staged: true }
  }
  return {
    tools,
    invoke,
    take: (body) => {
      const edits = pending.filter((x) => body.includes(x.quote))
      pending = []
      return edits
    },
  }
}
async function run(options, request, signal, serviceTools) {
  const { python, service, resources, root, openExternal, codexExe } = options
  if (!python || !service || !fs.existsSync(python)) throw Error('runtime')
  const env = environment(root, resources)
  if (request.source === 'just-press-record' && codexExe) {
    const exe = await codexExe().catch(() => null)
    if (typeof exe === 'string' && path.isAbsolute(exe) && /\.exe$/i.test(exe)) env.JARVIS_CODEX = exe
  }
  if (signal.aborted) throw Error('cancelled')
  const scratch = fs.mkdtempSync(path.join(env.TEMP, 'job-'))
  env.TMP = env.TEMP = env.TMPDIR = scratch
  try {
    return await new Promise((resolve, reject) => {
      let auth = false,
        done = null,
        bytes = 0,
        error,
        closed = false
      const records = [],
        reuse = [],
        changes = new Map()
      const bridge = audioBridge(serviceTools, signal)
      const child = spawn(python, ['-IBu', '-X', 'utf8', path.join(service, 'sources.py')], {
        windowsHide: true,
        cwd: env.TEMP,
        env,
        stdio: ['pipe', 'pipe', 'ignore'],
      })
      const lines = createInterface({ input: child.stdout, crlfDelay: Infinity })
      function fail(reason) {
        if (!error && !closed) {
          error = reason
          stop(child)
        }
      }
      const abort = () => fail('cancelled')
      signal.addEventListener('abort', abort, { once: true })
      child.on('error', () => fail('runtime'))
      child.stdin.on('error', () => fail('runtime'))
      child.stdout.on('error', () => fail('runtime'))
      lines.on('line', (line) => {
        if (error) return
        try {
          if (done || line.length > 1048576 || (bytes += Buffer.byteLength(line)) > 384 * 1024 * 1024)
            return fail('size')
          const val = JSON.parse(line)
          if (val.error) return fail(/^[a-z][a-z_0-9]{1,48}$/.test(val.error) ? val.error : 'sync_failed')
          if (val.tool) {
            if (!serviceTools || request.source !== 'just-press-record') return fail('unexpected_tool')
            Promise.resolve(bridge.invoke(val.tool, val.args))
              .catch(() => ({ error: 'operation_failed' }))
              .then((response) => {
                if (!closed && !error && !signal.aborted)
                  child.stdin.write(JSON.stringify(response) + '\n', 'utf8')
              })
              .catch(() => fail('memory_unavailable'))
          } else if (val.reuse) {
            if (!request.cached?.includes(val.reuse) && !Object.hasOwn(request.versions || {}, val.reuse))
              return fail('mismatch')
            reuse.push(val.reuse)
          } else if (val.oauth) {
            if (request.background) return fail('login_required')
            if (
              auth ||
              request.config.auth !== 'oauth' ||
              !/^http:\/\/(127\.0\.0\.1|localhost):[0-9]{1,5}\/start\/[A-Za-z0-9_-]{18,90}$/.test(val.oauth)
            )
              return fail('auth')
            auth = true
            Promise.resolve(openExternal(val.oauth)).catch(() => fail('auth'))
          } else if (val.record) {
            records.push(val.record)
            if (serviceTools) {
              const edits = bridge.take(val.record.body)
              if (edits.length) changes.set(val.record.id, edits)
              else changes.delete(val.record.id)
            }
          } else if (val.done === true && typeof val.identity === 'string' && val.count === records.length)
            done = val
          else fail('partial')
        } catch {
          fail('format')
        }
      })
      child.once('close', (code) => {
        closed = true
        signal.removeEventListener('abort', abort)
        lines.close()
        if (error || code !== 0 || !done) return reject(Error(error || 'partial'))
        resolve({ ...done, records, reuse, changes })
      })
      const payload = JSON.stringify({ ...request, tools: bridge.tools }) + '\n'
      if (Buffer.byteLength(payload) > 1048576) return fail('size')
      if (serviceTools) child.stdin.write(payload, 'utf8')
      else child.stdin.end(payload, 'utf8')
    })
  } finally {
    await fs.promises
      .rm(scratch, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 })
      .catch(() => {})
  }
}
function foreground(options, update) {
  const env = environment(options.root, options.resources)
  const child = spawn(options.python, ['-IBu', '-X', 'utf8', path.join(options.service, 'foreground.py')], {
    cwd: env.TEMP,
    windowsHide: true,
    env,
    stdio: ['ignore', 'pipe', 'ignore'],
  })
  const lines = createInterface({ input: child.stdout })
  lines.on('line', (raw) => {
    try {
      const data = JSON.parse(raw)
      if (
        typeof data.app === 'string' &&
        data.app.length <= 240 &&
        Number.isSafeInteger(data.when) &&
        Number.isSafeInteger(data.duration)
      )
        update(data)
    } catch {}
  })
  let closing = false
  child.on('error', () => {})
  child.on('close', () => {
    lines.close()
    if (!closing) update(null)
  })
  return () => {
    closing = true
    stop(child)
  }
}
module.exports = { run, foreground, audioBridge, cleanScratch }
