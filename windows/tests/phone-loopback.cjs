'use strict'
const { once } = require('node:events')

// The OS may allocate a port forbidden by this version of Fetch. Ask the
// same runtime before exposing the fixture. The probe cannot reach a server,
// so it cannot affect request counters, authentication, or POST retries.
async function acceptsHTTPPort(port) {
  const accepted = new Error('Reached the test dispatcher')
  try {
    await fetch('http://127.0.0.1:' + port + '/', {
      method: 'HEAD',
      signal: AbortSignal.timeout(2000),
      dispatcher: {
        dispatch() {
          throw accepted
        },
      },
    })
  } catch (error) {
    if (error.cause === accepted) return true
    if (error.cause?.message === 'bad port') return false
    throw error
  }
  throw Error('Test dispatcher was bypassed')
}
async function listenPhoneHTTP(server) {
  for (let attempt = 0; attempt < 12; attempt++) {
    server.listen(0, '127.0.0.1')
    let allowed = false
    try {
      await once(server, 'listening', { signal: AbortSignal.timeout(3000) })
      const { port } = server.address()
      allowed = await acceptsHTTPPort(port)
      if (allowed) return port
    } finally {
      if (!allowed)
        await new Promise((resolve) => {
          server.close(resolve)
          server.closeAllConnections?.()
        })
    }
  }
  throw Error('Could not allocate a Fetch-compatible loopback port')
}
module.exports = { listenPhoneHTTP }
