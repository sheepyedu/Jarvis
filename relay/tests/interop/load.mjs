// Closed-loop per-room load. There is deliberately no external target option.
import assert from 'node:assert/strict'
import { fork } from 'node:child_process'
import { once } from 'node:events'
import { appendFileSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'
import { encode, upgrade } from '../wire.mjs'
import { directory, fence, list, local, ms, rid, roster, save, stats } from './lab.mjs'

const tag = process.argv[2]||''
assert.match(tag,/^[a-z0-9-]{0,32}$/)
const file = 'load'+(tag?'-'+tag:'')+'.jsonl'
save(file,'')
let failed = false
async function run(inputs,operation) {
  const row = {inputs,started:new Date(),passed:false,runtime:process.version,attempted:0,succeeded:0}
  const started = performance.now()
  const child = fork(new URL('child.mjs',import.meta.url),[],{env:{},execArgv:[],silent:true})
  const exit = once(child,'exit')
  const peers = new Set(),handshake = [],latencies = []
  let logBytes = 0
  for (const stream of [child.stdout,child.stderr]) stream.on('data',b=>{logBytes+=b.length})
  const get = async msg=>{
    const waiting = once(child,'message',{signal:AbortSignal.timeout(15000)})
    if (msg) child.send(msg)
    return (await waiting)[0]
  }
  try {
    const {port} = await get()
    const base = 'http://'+local+':'+port
    const open = async (i,role,id='')=>{
      const t = performance.now()
      const peer = await upgrade(base+'/v1/ws?'+new URLSearchParams({role,rid:rid(i+1),conn:id}),{},{autoPong:true})
      if (peer.socket) peers.add(peer)
      assert.equal(peer.status,101)
      handshake.push(performance.now()-t)
      return peer
    }
    const rooms = []
    async function join(i) {
      const host = await open(i,'host')
      await host.online(true,0)
      const phones = []
      for (let j=0;j<inputs.clients;j++) {
        phones.push(await open(i,'client','d'+j))
        await roster([host,...phones],true,j+1)
      }
      rooms[i] = {host,phones,index:i}
    }
    const init = performance.now()
    // Open in bounded waves, then verify all rooms concurrently connected.
    for (let i=0;i<inputs.rooms;i+=32) {
      await Promise.all(list(Math.min(32,inputs.rooms-i),j=>join(i+j)))
    }
    row.setupMs = ms(performance.now()-init)
    row.ready = await get('measure')
    assert.equal(row.ready.active,inputs.rooms*(inputs.clients+1))
    const begin = performance.now()
    await operation({rooms,inputs,row,latencies,base})
    row.trafficMs = ms(performance.now()-begin)
    row.opsPerSec = ms(row.succeeded*1000/row.trafficMs)
    row.endTraffic = await get('measure')
    assert.equal(row.endTraffic.active,row.ready.active-(inputs.type==='slow-reader'?1:0))
    assert.equal(row.endTraffic.rejected,0)
    assert.equal(row.attempted,row.succeeded)
    row.passed = true
  } catch (err) {
    row.error = {message:err.message.slice(0,180),code:err.code,location:err.stack.split('\n').filter(x=>x.startsWith('    at ')).slice(0,3)}
    console.error(row.error)
  } finally {
    for (const p of peers) p.socket.destroy()
    try {
      row.closed = await get('close')
      assert.deepEqual(await exit,[0,null])
      assert.equal(row.closed.active,0)
      assert.equal(row.closed.joins,row.closed.leaves)
      assert.equal(logBytes,0)
    } catch (err) {
      if (child.exitCode===null) child.kill()
      row.passed=false
      row.closeError = err.message.slice(0,200)
    }
    row.handshakeMs = stats(handshake)
    row.latencyMs = stats(latencies)
    row.failed = row.attempted-row.succeeded
    row.wallMs = ms(performance.now()-started)
    appendFileSync(directory+file,JSON.stringify(row)+'\n')
    console.log(inputs.type,inputs.rooms,row.passed,row.ready?.active,row.succeeded,row.failed,row.latencyMs)
    if (!row.passed) failed = true
  }
}

async function roundTrips({rooms,inputs,row,latencies,base}) {
  const ct = Buffer.alloc(inputs.bytes,71).toString('base64')
  row.expected = inputs.rooms*inputs.clients*inputs.rounds
  const probes = []
  const exchanges = rooms.map(async ({host,phones,index})=>{
    const samples = []
    for (let round=1;round<=inputs.rounds;round++) {
      const started = []
      const messages = phones.map((phone,i)=>{
        const frame = {t:'enc',sid:index+'.'+i,seq:round,ct}
        started.push(performance.now())
        row.attempted++
        phone.send(frame)
        return frame
      })
      const seen = new Set()
      for (let i=0;i<phones.length;i++) {
        const {cid,frame} = await host.json()
        assert.match(cid,/^d[0-7]$/)
        assert.ok(!seen.has(cid))
        seen.add(cid)
        assert.deepEqual(frame,messages[Number(cid.slice(1))])
        host.send({to:cid,frame})
      }
      await Promise.all(phones.map(async (phone,i)=>{
        assert.deepEqual(await phone.json(),messages[i])
        samples.push(performance.now()-started[i])
        row.succeeded++
      }))
    }
    latencies.push(...samples)
  })
  const health = async()=>{
    const t = performance.now()
    const response = await fetch(base+'/health',{signal:AbortSignal.timeout(5000),redirect:'error'})
    assert.equal(response.status,200)
    assert.equal((await response.json()).ok,true)
    probes.push(performance.now()-t)
  }
  const settled = await Promise.allSettled([...exchanges,...list(8,health)])
  const errors = settled.filter(x=>x.status==='rejected')
  row.probeMs = stats(probes)
  row.failedTasks = errors.length
  if (errors.length) throw errors[0].reason
  assert.equal(row.succeeded,row.expected)
  assert.equal(latencies.length,row.expected)
  // The pong barrier detects duplicates or leaks even after the last reply.
  await Promise.all(rooms.map(async ({host,phones})=>{
    for (const batch of await Promise.all([host,...phones].map(fence))) assert.equal(batch.length,0)
  }))
}
async function backlog({rooms:[{host,phones}],inputs,row,latencies}) {
  host.socket.pause()
  const ct = Buffer.alloc(inputs.bytes,67).toString('base64')
  const outgoing = phones.map((_,i)=>Buffer.concat(list(inputs.perClient,seq=>
    encode(1,JSON.stringify({sid:i,seq:seq+1,ct})))))
  const started = performance.now()
  phones.forEach((phone,i)=>phone.socket.write(outgoing[i]))
  row.expected = row.attempted = inputs.perClient*phones.length
  await sleep(inputs.pauseMs)
  host.socket.resume()
  row.actualPauseMs = ms(performance.now()-started)
  const counts = Array(phones.length).fill(0)
  for (let i=0;i<row.attempted;i++) {
    const {cid,frame} = await host.json()
    const source = Number(cid.slice(1))
    assert.deepEqual(frame,{sid:source,seq:++counts[source],ct})
    row.succeeded++
    latencies.push(performance.now()-started)
  }
  assert.deepEqual(counts,Array(phones.length).fill(inputs.perClient))
  assert.equal((await fence(host)).length,0)
}

// Keep one phone in each room suspended while every host broadcasts. The
// other devices must complete their reads before we release the paused ones.
async function mixed({rooms,inputs,row,latencies}) {
  const ct = Buffer.alloc(inputs.bytes,66).toString('base64')
  const healthy = [], delayed = []
  const bursts = rooms.map(({phones,index})=>{
    phones[0].socket.pause()
    return Buffer.concat(list(inputs.rounds,i=>encode(1,JSON.stringify({
      to:'*',frame:{sid:index,seq:i+1,ct},
    }))))
  })
  row.expected = row.attempted = inputs.rooms*inputs.clients*inputs.rounds
  const start = performance.now()
  const release = sleep(inputs.pauseMs).then(()=>{
    row.releaseMs = ms(performance.now()-start)
    for (const {phones} of rooms) phones[0].socket.resume()
  })
  for (const {host,index} of rooms) host.socket.write(bursts[index])
  const reads = rooms.flatMap(({phones,index})=>phones.map(async (phone,device)=>{
    for (let seq=1;seq<=inputs.rounds;seq++) {
      assert.deepEqual(await phone.json(),{sid:index,seq,ct})
      const elapsed = performance.now()-start
      if (device) healthy.push(elapsed)
      else delayed.push(elapsed)
      latencies.push(elapsed)
      row.succeeded++
    }
    assert.equal((await fence(phone)).length,0)
  }))
  await Promise.all([...reads,release])
  row.healthyMs = stats(healthy)
  row.pausedMs = stats(delayed)
  row.completedWhilePaused = healthy.filter(x=>x<row.releaseMs).length
  assert.equal(row.completedWhilePaused,healthy.length)
  assert.equal(row.expected,row.succeeded)
}

async function stalled({rooms:[{host,phones:[slow,fast]}],row,inputs,latencies}) {
  slow.socket.pause()
  const message = JSON.stringify({to:'d0',frame:{ct:'C'.repeat(inputs.bytes)}})
  row.stallWrites = 0
  for (let i=0;i<120;i++) {
    if (!host.socket.write(encode(1,message))) await once(host.socket,'drain')
    row.stallWrites++
    if (host.messages.length) break
  }
  await roster([host,fast],true,1)
  row.expected = inputs.rounds
  for (let i=1;i<=inputs.rounds;i++) {
    const t = performance.now()
    row.attempted++
    host.send({to:'d1',frame:{seq:i}})
    const response = await fast.json()
    assert.deepEqual(response,{seq:i})
    fast.send(response)
    assert.deepEqual(await host.json(),{cid:'d1',frame:{seq:i}})
    row.succeeded++
    latencies.push(performance.now()-t)
  }
  slow.socket.resume()
  let frame
  row.deliveredBeforeEviction = 0
  do {
    frame = await slow.next()
    if (frame.opcode===1) row.deliveredBeforeEviction++
  } while(frame.opcode===1)
  assert.equal(frame.opcode,8)
  row.evicted = frame.payload.readUInt16BE()
  assert.equal(row.evicted,1013)
  slow.socket.end(encode(8,frame.payload))
}

for (const rooms of [1,8,32,64,128,256]) {
  await run({type:'rtt',rooms,clients:8,rounds:8,bytes:640},roundTrips)
}
for (const pauseMs of [250,1000]) {
  await run({type:'backlog',rooms:1,clients:8,perClient:160,pauseMs,bytes:640},backlog)
}
await run({type:'mixed',rooms:32,clients:8,rounds:12,bytes:960,pauseMs:1500},mixed)
await run({type:'slow-reader',rooms:1,clients:2,rounds:16,bytes:256*1024},stalled)
if (failed) process.exitCode=1
