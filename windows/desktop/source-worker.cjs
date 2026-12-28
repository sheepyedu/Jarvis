'use strict'
// The connector database has one writer. The main thread only reads the small
// access snapshot when Dreaming validates a source generation.
const {
  Worker,
  MessageChannel,
  isMainThread,
  workerData,
  parentPort,
  receiveMessageOnPort,
} = require('node:worker_threads')
const { DatabaseSync } = require('node:sqlite')
const path = require('node:path')
const { createConnectors, visibilityReader, scopeFingerprintReader } = require('./connectors.cjs')
const allowed = new Set(['memory_lookup', 'memory_create', 'memory_update'])
function unpack({ error, value }) {
  if (error) throw Error(error)
  return value
}
async function startWorker(options) {
  const { root, service, python, resources, sandbox, powerMonitor } = options
  const worker = new Worker(__filename, {
    workerData: { root, service, python, resources, sandbox, jarvisSources: true },
  })
  let done = false,
    settle,
    rejectStart,
    db
  const ready = new Promise((yes, no) => {
    settle = yes
    rejectStart = no
  })
  const pending = new Set()
  function call(method, ...args) {
    if (done) return Promise.reject(Error('Connector service closed'))
    return new Promise((resolve, reject) => {
      const { port1, port2 } = new MessageChannel()
      const record = { port1, reject }
      pending.add(record)
      port1.once('message', (v) => {
        port1.close()
        pending.delete(record)
        try {
          resolve(unpack(v))
        } catch (e) {
          reject(e)
        }
      })
      try {
        worker.postMessage({ method, args, returnPort: port2 }, [port2])
      } catch (e) {
        port1.close()
        port2.close()
        pending.delete(record)
        reject(e)
      }
    })
  }
  const resume = () => {
    if (!done) call('tick').catch(() => {})
  }
  powerMonitor?.on('resume', resume)
  function close(reason = Error('Connector service closed')) {
    if (done) return
    done = true
    powerMonitor?.off('resume', resume)
    rejectStart(reason)
    for (const item of pending) {
      item.port1.close()
      item.reject(reason)
    }
    pending.clear()
    db?.close()
  }
  const audio = () => options.getLife().tools('all', true)
  worker.on('message', async ({ type, method, args, port, signal }) => {
    if (type === 'ready') {
      settle()
      return
    }
    if (type === 'event') {
      if (!done) options.emit(...args)
      return
    }
    if (type !== 'request') return
    try {
      if (done) throw Error('closed')
      let value
      if (method === 'getSecret' || method === 'setSecret') {
        if (!/^connector[.-]/.test(args[0])) throw Error('invalid_key')
        value = options[method](...args)
        if (method === 'setSecret') value = true
      } else if (method === 'audioSchema') {
        value = audio().dynamicTools.filter((t) => allowed.has(t.name))
      } else if (method === 'audioCall' && allowed.has(args[0])) {
        value = await audio().onTool(...args)
      } else if (['chooseSave', 'pick', 'openExternal', 'codexExe'].includes(method)) {
        value = await options[method](...args)
      } else throw Error('unknown_callback')
      port.postMessage({ value })
    } catch (e) {
      port.postMessage({ error: e.message })
    } finally {
      if (signal) {
        Atomics.store(signal, 0, 1)
        Atomics.notify(signal, 0)
      }
      port.close()
    }
  })
  worker.once('error', close)
  worker.once('exit', () => {
    if (!done) {
      close()
      options.emit('warning', '连接器服务已停止，请重新启动 Jarvis。')
    }
  })
  await ready
  try {
    db = new DatabaseSync(path.join(root, 'connector-store.sqlite3'), { readOnly: true })
  } catch (e) {
    close(e)
    await worker.terminate()
    throw e
  }
  const read = visibilityReader(db)
  const readScope = scopeFingerprintReader(db)
  return {
    handle: (method, p = {}) => call('handle', method, p),
    visibility: (keys) => (done ? 'closed' : read(keys)),
    scopeFingerprint: (keys) => (done ? 'closed' : readScope(keys)),
    observe: (point) => {
      if (!done) worker.postMessage({ method: 'observe', args: [point] })
    },
    forgetActivity: (ids) => call('forgetActivity', ids),
    async dispose() {
      if (done) return
      powerMonitor?.off('resume', resume)
      try {
        await call('dispose')
      } finally {
        close()
        await worker.terminate()
      }
    },
  }
}
if (!isMainThread && workerData?.jarvisSources) {
  function callback(method, ...args) {
    const { port1, port2 } = new MessageChannel()
    return new Promise((resolve, reject) => {
      port1.once('message', (m) => {
        port1.close()
        try {
          resolve(unpack(m))
        } catch (e) {
          reject(e)
        }
      })
      parentPort.postMessage({ type: 'request', method, args, port: port2 }, [port2])
    })
  }
  // The existing connector credential contract is synchronous. Only the
  // background worker waits for OS credential protection, never the UI.
  function sync(method, ...args) {
    const { port1, port2 } = new MessageChannel()
    const signal = new Int32Array(new SharedArrayBuffer(4))
    try {
      parentPort.postMessage({ type: 'request', method, args, signal, port: port2 }, [port2])
      if (Atomics.wait(signal, 0, 0, 30000) === 'timed-out') throw Error('protected_storage_unavailable')
      return unpack(receiveMessageOnPort(port1).message)
    } finally {
      port1.close()
    }
  }
  const provider = createConnectors({
    ...workerData,
    powerMonitor: null,
    emit: (...args) => parentPort.postMessage({ type: 'event', args }),
    getSecret: (key) => sync('getSecret', key),
    setSecret: (key, value) => sync('setSecret', key, value),
    pick: (options) => callback('pick', options),
    chooseSave: (options) => callback('chooseSave', options),
    openExternal: (url) => callback('openExternal', url),
    codexExe: () => callback('codexExe'),
    getLife: () => ({
      tools: () => ({
        dynamicTools: sync('audioSchema'),
        onTool: (...args) => callback('audioCall', ...args),
      }),
    }),
  })
  parentPort.on('message', async ({ method, args, returnPort }) => {
    try {
      const value = await provider[method](...args)
      returnPort?.postMessage({ value })
    } catch (e) {
      returnPort?.postMessage({ error: e.message })
    } finally {
      returnPort?.close()
    }
  })
  parentPort.postMessage({ type: 'ready' })
}
module.exports = { startWorker }
