// Independent final hop. This deterministic Codex event fixture has no Apple,
// OpenAI or user credentials. It accepts the 24 kHz PCM emitted by the Mac
// bridge and returns the same packet families the native process consumes.
import { createServer } from 'node:http'
import { createHash } from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'

const turns = new Map()
const event = (method, params = {}) => ({type: 'rpc', method, params})
const service = createServer(async (req, res) => {
  const send = (code, packet) => {
    res.writeHead(code, {'content-type':'application/json','cache-control':'no-store'})
    res.end(JSON.stringify(packet))
  }
  try {
    let body = ''
    for await (const b of req) {
      body += b
      if (body.length > 256000) throw Error()
    }
    const data = JSON.parse(body)
    const {session, turn, now} = data
    if (!Number.isInteger(now) || !session || !Number.isInteger(turn)) throw Error()
    const key = session + ':' + turn
    if (req.url === '/start') {
      if (turns.has(key)) return send(409, {error:'duplicate submission'})
      const chunks = data.input.map(x => Buffer.from(x,'base64'))
      if (!chunks.length || chunks.some(x => x.length !== 960)) throw Error()
      const token = createHash('sha256').update(Buffer.concat(chunks)).digest('hex')
      turns.set(key, {token, ready: now + data.think, input:chunks[0], completions:0})
      if (data.delay) await sleep(data.delay)
      const params = {role:'user', text:'Inspect sample ' + token.slice(0,10)}
      return send(200,{token, transcript:event('thread/realtime/transcript/done',params), started:event('turn/started')})
    }
    const job = turns.get(key)
    if (!job || data.token !== job.token) return send(404, {error:'unknown turn'})
    if (req.url === '/cancel') {
      turns.delete(key)
      return send(200,{cancelled:true})
    }
    if (req.url !== '/finish') throw Error()
    if (now < job.ready) return send(202,{thinking:true})
    const item = {type:'agentMessage',text:'Checked sample ' + job.token.slice(0,10)}
    const audio = []
    for (let n = 0; n < data.frames; n++) {
      // A synthetic, non-musical echo with a packet-specific marker.
      const pcm = Buffer.from(job.input)
      pcm.writeInt16LE(n+1,0)
      audio.push({type:'pcm',pcm:pcm.toString('base64')})
    }
    return send(200,{audio,completed:event('item/completed',{item}),count:++job.completions})
  } catch { send(400,{error:'invalid fixture input'}) }
})
service.listen(0,'127.0.0.1',() => console.log(service.address().port))
process.stdin.resume()
process.stdin.once('end',() => service.close())
