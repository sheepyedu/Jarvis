'use strict'
module.exports = async (page, check, { app }) => {
  console.log(
    await app.evaluate(({ safeStorage }) => {
      try {
        return [
          safeStorage.isEncryptionAvailable(),
          safeStorage.decryptString(safeStorage.encryptString('test')) === 'test',
        ]
      } catch (e) {
        return e.name + ' ' + e.message
      }
    }),
  )
  console.log(
    await page.evaluate(async () => {
      const x = await window.jarvis.call('phone.configure', { enabled: true })
      return [x.error, x.data?.issue, x.data?.enabled, x.data?.lan?.startsWith('ws://127.0.0.1')]
    }),
  )
}
