// Dedicated server process so client CPU and memory are excluded from service
// metrics. The only IPC data returned are the ephemeral port and counters.
import { createRelay } from '../../server/server.mjs'
import { monitorEventLoopDelay } from 'node:perf_hooks'

const eventLoop = monitorEventLoopDelay({resolution:10})
eventLoop.enable()
let active = 0, peak = 0, joins = 0, leaves = 0, rejected = 0
const service = createRelay({env:{APNS_MODE:'queue'},log(event){
  if (event==='join') { joins++; peak = Math.max(peak,++active) }
  if (event==='leave') { leaves++; active-- }
  if (event==='upgrade') rejected++
}})
const {port} = await service.listen(0,'127.0.0.1')
function metrics() {
  return {active,peak,joins,leaves,rejected,maxRssKiB:process.resourceUsage().maxRSS,
    eventLoopP99Ms:Math.round(eventLoop.percentile(99)/1000)/1000}
}
process.on('message',async msg=>{
  if (msg==='close') {
    await service.close()
    eventLoop.disable()
    process.send(metrics(),()=>process.disconnect())
  } else process.send(metrics())
})
process.on('disconnect',()=>service.close())
process.send({port})
