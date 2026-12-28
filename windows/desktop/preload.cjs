const { contextBridge, ipcRenderer, webUtils } = require('electron')
contextBridge.exposeInMainWorld('jarvis', {
  call: (m, p) => ipcRenderer.invoke('jarvis-call', m, p),
  on: (topic, fn) => {
    const receive = (_, v) => fn(v)
    ipcRenderer.on('ui:' + topic, receive)
    return () => ipcRenderer.removeListener('ui:' + topic, receive)
  },
  path: (file, chatId) => {
    const f = webUtils.getPathForFile(file)
    if (f) ipcRenderer.send('attach', chatId, f)
    return f
  },
})
