'use strict'
const { randomUUID } = require('node:crypto')
const { assert, isUUID, decode } = require('./phone-crypto.cjs')
function createVoiceSessions({ getVoice, chats, store, send, deviceFor, notify }) {
  const calls = new Map()
  const current = (call, turn) =>
    calls.get(call.id) === call &&
    call.turn === turn &&
    (!call.peer.closed || call.detached) &&
    !!deviceFor(call.peer.deviceId)
  const event = (call, op, body) =>
    !call.detached && send(call.peer, 'voice', op, { ...body, voice_session_id: call.id, turn_id: call.turn })
  function status(call, phase) {
    call.phase = phase
    const { rtt = 0, jitter = 0 } = call.peer
    event(call, 'voice.state', { phase, rtt_ms: rtt, jitter_ms: jitter, slow_network: rtt > 800 })
  }
  function closeProducer(call, keep = false) {
    call.queue = []
    call.bytes = 0
    try {
      call.producer?.close()
    } catch {}
    call.producer = null
    if (call.runId && !keep && chats.running.get(call.chat)?.m?.id === call.runId)
      chats.handle('stop', { chatId: call.chat, id: call.runId }).catch(() => {})
    call.runId = null
  }
  function hangup(call, keep = false) {
    if (!calls.has(call.id)) return
    if (keep && call.engine === 'codex' && call.submitted && !call.detached) {
      status(call, 'ended')
      call.detached = true
      return
    }
    calls.delete(call.id)
    if (!call.peer.closed && !call.detached) status(call, 'ended')
    closeProducer(call, keep)
  }
  function produce(call) {
    const turn = call.turn
    function output(e) {
      if (!current(call, turn)) return
      if (e.type === 'pcm' && Buffer.isBuffer(e.pcm) && e.pcm.length && e.pcm.length % 2 === 0) {
        if (call.phase !== 'speaking') status(call, 'speaking')
        for (let start = 0; start < e.pcm.length; start += 12000) {
          const buf = e.pcm.subarray(start, start + 12000)
          let sq = 0
          for (let i = 0; i < buf.length; i += 2) sq += buf.readInt16LE(i) ** 2
          event(call, 'voice.audio_down', {
            pcm_b64: buf.toString('base64'),
            seq: ++call.down,
            sample_rate: call.rate,
            codec: 'pcm16',
            rms: Math.sqrt((2 * sq) / buf.length) / 32768,
            ts_ms: Date.now(),
          })
        }
      } else if (e.type === 'transcript' && e.text && ['user', 'assistant'].includes(e.role)) {
        if (e.role === 'user' && call.newUtterance) {
          call.utterance = randomUUID()
          call.newUtterance = false
        }
        event(call, 'voice.transcript', {
          role: e.role,
          text: e.text,
          is_final: !!e.final,
          dedup_id: call.utterance + '/' + e.role,
        })
        if (e.role === 'user' && e.final) call.newUtterance = true
        if (e.final && call.engine === 'codex') {
          call.submitted = e.role === 'user'
          // The local speech path uses dispatch(), which already persists both
          // sides. Realtime clients emit final transcripts independently.
          try {
            chats.recordVoice?.({ chatId: call.chat, role: e.role, content: e.text, mobile: true })
          } catch {
            hangup(call)
            return
          }
          if (call.detached && e.role === 'assistant') {
            hangup(call)
            notify?.({ title: 'Jarvis', body: 'Voice reply ready', chatId: call.chat })
          }
        }
      } else if (e.type === 'state' && ['listening', 'thinking', 'speaking', 'connecting'].includes(e.phase))
        status(call, e.phase)
      else if (e.type === 'error' || e.phase === 'ended') hangup(call)
    }
    async function dispatch({ prompt }) {
      assert(current(call, turn), 'revoked')
      // A desktop turn may have started since voice.start. Never adopt
      // that run ID as ours when dispatch rejects a busy conversation.
      assert(!chats.running.has(call.chat), 'busy')
      const task = chats.dispatch({ chatId: call.chat, prompt, mobile: true })
      const active = chats.running.get(call.chat)
      if (active) call.runId = active.m.id
      try {
        return await task
      } finally {
        if (current(call, turn)) call.runId = null
      }
    }
    Promise.resolve()
      .then(() => {
        assert(current(call, turn), 'revoked')
        return getVoice().openMobile({
          engine: call.engine,
          sampleRate: call.rate,
          chatId: call.chat,
          send: output,
          dispatch,
        })
      })
      .then((p) => {
        if (!current(call, turn)) {
          p.close()
          return
        }
        call.producer = p
        for (const part of call.queue) p.write(part)
        call.queue = []
        call.bytes = 0
        if (call.phase === 'connecting' && p.ready?.() !== false) status(call, 'listening')
      })
      .catch(() => {
        if (current(call, turn)) hangup(call)
      })
  }
  function start(peer, b) {
    const engine = b.engine ?? 'codex',
      rate = b.sample_rate ?? (engine === 'local' ? 16000 : 24000)
    assert(
      ['local', 'codex'].includes(engine) &&
        [16000, 24000].includes(rate) &&
        ['pcm16', 'adpcm'].includes(b.codec || 'pcm16'),
    )
    // Preflight before looking up a conversation or allocating a temporary
    // one. Keep local model installation and speech preferences private.
    let available = false
    try {
      const service = getVoice?.()
      available =
        typeof service?.openMobile === 'function' &&
        (service.canStartMobile === undefined || service.canStartMobile(engine) === true)
    } catch {
      // Configuration failures have the same mobile-facing error.
    }
    assert(available, 'unavailable')
    assert(calls.size < 8 && ![...calls.values()].some((c) => c.peer === peer && !c.detached), 'busy')
    let chat
    if (b.chat_id) {
      assert(isUUID(b.chat_id))
      chat = b.chat_id.toLowerCase()
      // With no selected conversation iOS generates a temporary UUID.
      // Allocate our own isolated chat and return its ID for reconnections.
      const existing = store.list ? store.list().find((row) => row.id === chat) : store.chat(chat)
      if (!existing) chat = null
      else {
        assert(!existing.work && !existing.host, 'invalid_access')
        assert(!chats.running?.has(chat) && ![...calls.values()].some((c) => c.chat === chat), 'busy')
      }
    }
    if (!chat) chat = chats.create({ mobile: true, scope: 'none', agent: 'codex', access: 'read' }).id
    const call = {
      peer,
      id: randomUUID(),
      chat,
      engine,
      rate,
      phase: 'connecting',
      turn: 1,
      up: -1,
      down: 0,
      queue: [],
      bytes: 0,
      newUtterance: true,
      utterance: randomUUID(),
    }
    calls.set(call.id, call)
    setImmediate(() => {
      if (current(call, 1)) produce(call)
    })
    return {
      voice_session_id: call.id,
      turn_id: 1,
      chat_id: chat,
      sample_rate: rate,
      codec: 'pcm16',
      phase: 'connecting',
    }
  }
  function handle(peer, op, b) {
    const call = calls.get(b.voice_session_id)
    assert(call && !call.detached && call.peer === peer && current(call, call.turn), 'not_found')
    if (op === 'voice.barge_in') {
      if (!Number.isSafeInteger(b.new_turn_id) || b.new_turn_id <= call.turn) return { dropped: true }
      call.turn = b.new_turn_id
      call.submitted = false
      call.up = -1
      call.down = 0
      call.utterance = randomUUID()
      call.newUtterance = true
      closeProducer(call)
      status(call, 'connecting')
      produce(call)
    } else if (op === 'voice.audio_up') {
      if (call.turn !== b.turn_id || !Number.isSafeInteger(b.seq) || b.seq <= call.up)
        return { dropped: true }
      assert(typeof b.pcm_b64 === 'string' && b.pcm_b64.length <= 128000)
      const pcm = decode(b.pcm_b64, undefined, 'base64')
      assert(pcm.length > 0 && pcm.length % 2 === 0)
      call.up = b.seq
      if (call.producer) call.producer.write(pcm)
      else {
        call.queue.push(pcm)
        call.bytes += pcm.length
        while (call.bytes > 144000) call.bytes -= call.queue.shift().length
      }
    } else if (op === 'voice.hangup') hangup(call, b.keep_background_turn === true)
    else throw Error('unsupported')
    return { ok: true, voice_session_id: call.id, turn_id: call.turn }
  }
  return {
    handle,
    start,
    revoke(id) {
      for (const c of calls.values()) if (c.peer.deviceId === id) hangup(c)
    },
    close(peer) {
      for (const c of calls.values()) if (!peer || (c.peer === peer && !c.detached)) hangup(c)
    },
  }
}
module.exports = { createVoiceSessions }
