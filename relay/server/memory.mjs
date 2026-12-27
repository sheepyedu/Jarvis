import { digest, expireQueues, handlePush } from './push.mjs'
import { requireThat } from './protocol.mjs'

// Match the small subset of Durable Object storage used by push.mjs. Copy-on-write
// plus a per-room lock makes concurrent drains and first registration atomic.
export class MemoryStorage {
  values = new Map()
  alarm = null
  tail = Promise.resolve()

  async get(key) {
    if (Array.isArray(key)) return new Map(key.map(id => [id, this.values.get(id)]))
    return this.values.get(key)
  }

  async transaction(fn) {
    const run = this.tail.then(async () => {
      const values = new Map(this.values)
      let alarm = this.alarm
      const tx = {
        get: key => Array.isArray(key) ? new Map(key.map(id => [id, values.get(id)])) : values.get(key),
        put: (key, value) => { values.set(key, value) },
        delete: keys => { for (const key of [keys].flat()) values.delete(key) },
        list: ({ prefix }) => new Map([...values].filter(([key]) => key.startsWith(prefix))),
        getAlarm: () => alarm,
        setAlarm: when => { alarm = when },
        deleteAlarm: () => { alarm = null },
      }
      const result = await fn(tx)
      requireThat(values.size <= 4096, 503)
      this.values = values
      this.alarm = alarm
      return result
    })
    this.tail = run.then(() => {}, () => {})
    return run
  }
}

export class PushRooms {
  stores = new Map()

  async dispatch(data, env, sender, now) {
    const name = await digest('room:' + data.rid)
    let store = this.stores.get(name)
    if (!store) {
      requireThat(this.stores.size < 4096, 503)
      store = new MemoryStorage()
      store.busy = 0
      this.stores.set(name, store)
    }
    store.busy++
    try {
      return await handlePush(data, store, env, sender, now)
    } finally {
      store.busy--
      if (!store.busy && !store.values.size) this.stores.delete(name)
    }
  }

  async sweep(now = Date.now()) {
    for (const [name, store] of this.stores) {
      if (store.alarm !== null && store.alarm <= now) {
        await expireQueues(store, now)
        if (!store.busy && !store.values.size) this.stores.delete(name)
      }
    }
  }
}
