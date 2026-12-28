'use strict'
const path = require('node:path')
const { applyConfig } = require('./agents-config.cjs')
const {
  checkedId,
  cliPath,
  sshCommand,
  terminalArgs,
  safeCwd,
  agentEnvironment,
} = require('./agents-platform.cjs')

function dimension(n, fallback, min, max) {
  if (n === undefined) return fallback
  if (!Number.isInteger(n) || n < min || n > max) throw Error('无效的终端尺寸')
  return n
}

const powershell = () =>
  path.join(
    process.env.SystemRoot || 'C:\\Windows',
    'System32',
    'WindowsPowerShell',
    'v1.0',
    'powershell.exe',
  )
// Electron's GUI executable may inherit pipes yet receive EOF under ConPTY.
// A console-subsystem host keeps the test protocol on the real PTY. No user
// input is interpolated, evaluated or sent through a command interpreter.
const fixtureScript = [
  "$ErrorActionPreference='Stop'",
  '[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)',
  '[Console]::InputEncoding=[Text.UTF8Encoding]::new($false)',
  "[Console]::WriteLine('Jarvis test terminal')",
  'while($true) {',
  "  [Console]::Write('> ')",
  '  $line=[Console]::ReadLine()',
  "  if($null -eq $line -or $line.Trim() -eq 'exit'){break}",
  "  if($line -eq 'pwd'){[Console]::WriteLine($PWD.Path)}",
  "  elseif($line.StartsWith('echo ')){[Console]::WriteLine($line.Substring(5))}",
  '  else{[Console]::WriteLine($line)}',
  '}',
].join('\n')
function terminalCommand(p, sandbox, auth) {
  if (sandbox && process.platform === 'win32')
    return {
      file: powershell(),
      args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', fixtureScript],
    }
  if (sandbox)
    return { file: process.execPath, args: [path.join(__dirname, 'agents-fixture.cjs'), 'terminal'] }
  if (p.host) {
    if (p.agent === 'dsh') throw Error('DSH 仅支持本机运行')
    return sshCommand(
      p.host,
      p.agent ? [p.agent === 'antigravity' ? 'agy' : p.agent, ...terminalArgs(p.agent, p.access)] : [],
      true,
    )
  }
  if (p.agent) {
    const flags = terminalArgs(p.agent, p.access)
    const binary = auth?.path ? { file: auth.path, args: [] } : cliPath(p.agent)
    if (!binary) throw Error('未检测到智能体客户端，请先安装')
    return { ...binary, args: [...binary.args, ...flags] }
  }
  return process.platform === 'win32'
    ? { file: powershell(), args: ['-NoLogo', '-NoProfile'] }
    : { file: '/bin/sh', args: ['-i'] }
}

function createTerminals({ root, emit, sandbox, ptyModule, config }) {
  const sessions = new Map()
  function notify(rec, kind, details) {
    if (sessions.get(rec.id) !== rec) return
    if (kind === 'exit') {
      sessions.delete(rec.id)
      rec.dispose(false)
    }
    try {
      emit('terminal', { id: rec.id, type: kind, ...details })
    } catch {
      if (sessions.get(rec.id) === rec) stop(rec)
    }
  }
  function stop(rec) {
    if (!rec) return false
    sessions.delete(rec.id)
    rec.dispose()
    return true
  }
  function handle(method, p) {
    const id = checkedId(p.id)
    const rec = sessions.get(id)
    if (method === 'terminalStop') return stop(rec)
    if (method === 'terminalStart') {
      if (rec) throw Error('终端已在运行')
      const cols = dimension(p.cols, 100, 2, 1000),
        rows = dimension(p.rows, 32, 1, 600)
      const cwd = safeCwd(p.host ? null : p.cwd, root, sandbox)
      const env = agentEnvironment(p.host ? 'ssh' : p.agent, sandbox, cwd)
      const auth = p.agent && !sandbox && !p.host ? config?.read(p.agent) : null
      const cmd = terminalCommand(p, sandbox, auth)
      applyConfig(auth, cmd.args, env)
      if (sandbox && process.platform === 'win32') {
        delete env.ELECTRON_RUN_AS_NODE
        env.PATH =
          path.dirname(cmd.file) +
          ';' +
          path.join(env.SystemRoot || env.SYSTEMROOT || 'C:\\Windows', 'System32')
      }
      if (cmd.electronNode) env.ELECTRON_RUN_AS_NODE = '1'
      let pty
      try {
        pty = ptyModule || require('node-pty')
      } catch {
        throw Error('缺少终端组件，请重新安装 Windows 版 Jarvis')
      }
      const child = pty.spawn(cmd.file, cmd.args, {
        cwd,
        env,
        cols,
        rows,
        name: 'xterm-256color',
        useConpty: true,
      })
      const active = { id, child, log: '' }
      sessions.set(id, active)
      let out, end
      const release = (observer) => {
        try {
          observer?.dispose()
        } catch {}
      }
      active.dispose = (running = true) => {
        release(out)
        release(end)
        if (running) {
          try {
            child.kill()
          } catch {
            /* terminal already closed */
          }
        }
        // node-pty 1.1 destroys only outSocket on natural ConPTY exit. Its
        // named-pipe worker retains a server until disposed. Avoid calling
        // kill() on a shell that has already exited (possible PID reuse).
        const backend = child._agent
        if (!running && backend?._useConpty) {
          try {
            backend.inSocket?.destroy()
          } catch {}
          release(backend._conoutSocketWorker)
        }
      }
      try {
        out = child.onData((data) => {
          active.log = (active.log + data).slice(-524288)
          notify(active, 'data', { data })
        })
        if (sessions.get(id) !== active) {
          release(out)
          throw Error('终端已关闭，请重新连接')
        }
        end = child.onExit(({ exitCode, signal }) => notify(active, 'exit', { exitCode, signal }))
        if (sessions.get(id) !== active) {
          release(end)
          throw Error('终端已关闭，请重新连接')
        }
      } catch (error) {
        if (sessions.get(id) === active) stop(active)
        throw error
      }
      return { id, cols, rows, simulated: sandbox, canInput: true }
    }
    if (!rec) throw Error('终端已关闭，请重新连接')
    if (method === 'terminalLog') return { id, log: rec.log || '' }
    if (method === 'terminalSize') {
      rec.child.resize(dimension(p.cols, 100, 2, 1000), dimension(p.rows, 32, 1, 600))
      return true
    }
    if (method === 'terminalInput') {
      if (typeof p.data !== 'string' || Buffer.byteLength(p.data) > 1048576)
        throw Error('无效或过长的终端输入')
      rec.child.write(p.data)
      return true
    }
    throw Error('未知终端操作')
  }
  return {
    has: (id) => sessions.has(id),
    handle,
    dispose: () => {
      for (const rec of sessions.values()) stop(rec)
    },
  }
}
module.exports = { createTerminals, terminalCommand, dimension }
