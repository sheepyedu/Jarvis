// Real HTTP + RFC 6455 to a fresh Node relay for every case. Fixture bytes model
// opaque traffic only. The mobile test lab separately covers E2EE and RPC.
import assert from 'node:assert/strict'
import { setTimeout as sleep } from 'node:timers/promises'
import { appendFileSync, readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { auth, closePayload, encode, push, token } from '../wire.mjs'
import { check, directory, fence, lab, list, ms, proxy, rid, roster, save, stats } from './lab.mjs'

const cases = []
const directions = ['client-raw','client-wrapped','host-direct','host-all']
const sizes = [1,2,4,8]
const BOTH = ['up','down']
const json = JSON.stringify
const hostView = (cid,frame) => '{"cid":"'+cid+'","frame":'+frame+'}'
const packet = (seq,bytes=96,seed=1) => json({t:'enc',sid:'lab-'+seed,seq,ct:Buffer.alloc(bytes,seed+seq).toString('base64')})
const add = (suite,inputs,expected,run,options) => cases.push({
  id:'R'+String(cases.length+1).padStart(3,'0'),suite,inputs,expected,run,options,
})
async function empty(peer) { check(await fence(peer),[]) }

// Small control, two PCM-shaped chunk sizes, maximum exact integer, fragmented
// sync, larger snapshot. Every room shares a RID prefix and device name with
// its independent neighbour. Even the neighbour exchanges its own data.
const traffic = [
  {kind:'control',bytes:72,frames:1,opcode:1},
  {kind:'16k-20ms',bytes:640,frames:10,opcode:1},
  {kind:'24k-20ms',bytes:960,frames:12,opcode:2},
  {kind:'uint64',bytes:64,frames:2,opcode:2},
  {kind:'sync-fragments',bytes:12288,frames:3,opcode:1,split:true},
  {kind:'snapshot',bytes:131072,frames:1,opcode:2,split:true},
]
for (const direction of directions) for (const profile of traffic) for (const clients of sizes) {
  const up = direction.startsWith('client'), all = direction==='host-all'
  const recipients = up?['host']:all?list(clients,i=>'d'+i):['d0']
  const expected = {recipients,deliveries:recipients.length*profile.frames,opcode:profile.opcode,
    neighbourDeliveries:2,unexpected:0,byteExact:true}
  add('routing',{direction,clients,...profile},expected,async (service,out) => {
    const {host,clients:phones} = await service.join(clients)
    const {host:other,clients:[guest]} = await service.join(1,rid(2))
    const frames = list(profile.frames,i=>{
      const f = packet(i+1,profile.bytes,3)
      return profile.kind==='uint64'
        ? f.replace('"seq":'+(i+1),'"seq":'+(18446744073709551614n+BigInt(i))) : f
    })
    const sends = frames.map(frame=>{
      if (direction==='client-raw') return frame
      if (up) return '{"to":"host","client_id":"other","frame":'+frame+'}'
      return '{"to":"'+(all?'*':'d0')+'","frame":'+frame+'}'
    })
    const wire = sends.flatMap(frame=>{
      if (!profile.split) return [encode(profile.opcode,frame)]
      const b = Buffer.from(frame)
      return [encode(profile.opcode,b.subarray(0,113),{fin:false}),encode(0,b.subarray(113))]
    })
    const sender = up ? phones[0] : host
    const trace = packet(37,50,17)
    guest.socket.write(encode(1,trace))
    other.socket.write(encode(1,'{"to":"*","frame":'+trace+'}'))
    sender.socket.write(Buffer.concat(wire))
    await empty(sender)
    const destinations = up ? [host,...phones.slice(1)] : phones
    const got = await Promise.all(destinations.map(fence))
    out.recipients = []
    out.deliveries = out.unexpected = 0
    for (const [i,data] of got.entries()) {
      const name = destinations[i]===host?'host':'d'+phones.indexOf(destinations[i])
      if (data.length) out.recipients.push(name)
      out.deliveries += data.length
      if (!recipients.includes(name)) out.unexpected += data.length
      check(data, !recipients.includes(name)?[]:up?frames.map(f=>hostView('d0',f)):frames,profile.opcode)
    }
    const [otherData,guestData] = await Promise.all([fence(other),fence(guest)])
    out.neighbourDeliveries = otherData.length+guestData.length
    check(otherData,[hostView('d0',trace)])
    check(guestData,[trace])
    out.opcode = got[0][0].opcode
    out.byteExact = true
    out.inputBytes = sends.reduce((n,x)=>n+Buffer.byteLength(x),0)
    assert.deepEqual(out.recipients,expected.recipients)
  })
}

const faults = [
  {name:'isolated-loss',omit:[3]},
  {name:'burst-loss',omit:[4,5,6]},
  {name:'tail-loss',omit:[9,10]},
  {name:'out-of-order',swap:[2,7]},
  {name:'duplicate',repeat:[1,6]},
  {name:'loss-and-reorder',omit:[5,8],swap:[1,9]},
  {name:'jitter',delaysMs:[3,47,9,108,13]},
  {name:'intermittent-pause',delaysMs:[0,0,0,410,0]},
  {name:'high-latency',delaysMs:[1200]},
  {name:'long-stall',delaysMs:[2500]},
]
for (const direction of ['up','down','broadcast']) for (const packets of [10,20]) for (const fault of faults) {
  const clean = list(packets,i=>i+1)
  const order = clean.filter(x=>!fault.omit?.includes(x))
  for (const a of fault.swap||[]) {
    const i = order.indexOf(a)
    order.splice(i,2,a+1,a)
  }
  for (const a of fault.repeat||[]) order.splice(order.indexOf(a),0,a)
  const minMs = Math.max(...(fault.delaysMs||[0]))
  const expected = {affectedOrder:order,healthyPackets:packets,minimumDelayMs:minMs,
    lost:fault.omit?.length||0,swaps:fault.swap?.length||0,duplicated:fault.repeat?.length||0}
  const bytes = packets===10 ? 960 : 640
  add('link',{direction,packets,bytes,...fault},expected,async(service,out)=>{
    const control = {...fault,active:false}
    const {port,counters} = await proxy(service,direction,control)
    const {host,clients:[phone,healthy]} = await service.join(2,rid(1),port)
    const stream = clean.map(i=>packet(i,bytes))
    const sentinel = clean.map(i=>packet(i,120,35))
    const burst = values => Buffer.concat(values.map(s=>encode(1,s)))
    control.active = true
    const started = performance.now()
    let got,normal
    if (direction==='up') {
      phone.socket.write(burst(stream))
      healthy.socket.write(burst(sentinel))
      await Promise.all([empty(phone),empty(healthy)])
      const data = await fence(host)
      got = data.filter(f=>JSON.parse(f.payload).cid==='d0')
      normal = data.filter(f=>JSON.parse(f.payload).cid==='d1')
      assert.equal(got.length+normal.length,data.length)
      check(got,order.map(x=>hostView('d0',stream[x-1])))
      check(normal,sentinel.map(f=>hostView('d1',f)))
    } else {
      const all = direction==='broadcast'
      host.socket.write(burst(stream.map(f=>'{"to":"'+(all?'*':'d0')+'","frame":'+f+'}')))
      if (!all) host.socket.write(burst(sentinel.map(f=>'{"to":"d1","frame":'+f+'}')))
      await empty(host)
      ;[got,normal] = await Promise.all([fence(phone),fence(healthy)])
      check(got,order.map(x=>stream[x-1]))
      check(normal,all?stream:sentinel)
    }
    control.active = false
    Object.assign(out,counters,{throughBarrierMs:ms(performance.now()-started),healthyPackets:normal.length,
      affectedOrder:got.map(x=>{const v=JSON.parse(x.payload); return (v.frame||v).seq})})
    assert.equal(out.seen,packets)
    for (const key of ['lost','swaps','duplicated']) assert.equal(out[key],expected[key])
    assert.deepEqual(out.affectedOrder,order)
    assert.ok(out.throughBarrierMs>=minMs-1)
  })
}

for (const clients of sizes) for (const mode of [
  'host-replace','host-tcp-cut','host-partial-frame','host-close',
  'client-close','client-tcp-cut','client-partial-frame','client-migrate',
]) {
  const mac = mode.startsWith('host'), replace = mode==='host-replace'
  const expected = {hostOnlineAtGap:!mac||replace,clientsAtGap:mac?clients:clients-1,
    rejoined:clients,roundTrips:clients,stale:0,closeCode:replace?1000:mode.endsWith('close')?1001:null,
    collision:clients===8?429:409}
  add('reconnect',{mode,clients},expected,async(service,out)=>{
    let {host,clients:phones,room} = await service.join(clients)
    const leaving = mac?host:phones[0]
    const alive = mac?phones:[host,...phones.slice(1)]
    out.collision = (await service.open('client',room,'d0',undefined,expected.collision)).status
    out.closeCode = null
    let during
    if (replace) {
      host = await service.open('host',room)
      out.closeCode = (await leaving.expectClose(1000)).readUInt16BE(0)
    } else {
      if (mode.endsWith('close')) {
        leaving.socket.write(encode(8,closePayload(1001,'switch')))
        out.closeCode = (await leaving.expectClose(1001)).readUInt16BE(0)
      } else if (mode.endsWith('partial-frame')) {
        const fragment = mac ? '{"to":"*","frame":'+packet(77,8192)+'}' : packet(77,8192)
        leaving.socket.end(encode(1,fragment).subarray(0,4096))
      } else leaving.socket.destroy()
      during = await roster(alive,!mac,expected.clientsAtGap)
      const active = mac?phones[0]:host
      active.send(mac?{seq:910}:{to:'d0',frame:{seq:910}})
      await empty(active)
      if (mac) host = await service.open('host',room)
      else phones[0] = await service.open('client',room,mode==='client-migrate'?'moved':'d0')
    }
    const after = await roster([host,...phones],true,clients)
    const status = (during||after)[0]
    Object.assign(out,{hostOnlineAtGap:status.host_online,clientsAtGap:status.clients,
      rejoined:after[0].clients,roundTrips:0})
    if (mode==='client-migrate') host.send({to:'d0',frame:{seq:912}})
    for (const [i,phone] of phones.entries()) {
      const cid = i===0&&mode==='client-migrate'?'moved':'d'+i
      const frame = JSON.parse(packet(i+1))
      phone.send(frame)
      assert.deepEqual(await host.json(),{cid,frame})
      host.send({to:cid,frame})
      assert.deepEqual(await phone.json(),frame)
      out.roundTrips++
    }
    out.stale = (await Promise.all([host,...phones].map(fence))).flat().length
  })
}

const day = 86_400_000
for (const apnsMode of ['mock','queue']) for (const layout of ['one','same-room','same-device-id']) for (const plan of [
  {kind:'parallel-drain',writes:19,drains:8},
  {kind:'before-expiry',writes:4,ageMs:day-1},
  {kind:'at-expiry',writes:4,ageMs:day},
  {kind:'rolling-expiry',writes:6,ageMs:day,stagger:true},
  {kind:'full',writes:100},
  {kind:'overflow',writes:106},
  {kind:'parallel-writes',writes:32,parallel:true},
  {kind:'payload-limit',writes:4,bytes:3000},
]) {
  const useToken = apnsMode==='queue'
  const keep = plan.stagger?3:plan.ageMs===day?0:Math.min(100,plan.writes)
  const expected = {kept:keep,otherDevices:layout==='one'?0:2,repeatRead:0,
    fullDrains:keep?1:0,wrongCredential:useToken?401:403,receiptMatch:true}
  let clock = 1_800_000_000_000
  add('queue',{apnsMode,auth:useToken?'bearer':'pinned',layout,...plan},expected,async(service,out)=>{
    const keys = list(1+expected.otherDevices,i=>({
      rid:rid(layout==='same-device-id'?10+i:10),
      device_id:'11010203-0000-4000-8000-00000000000'+(layout==='same-device-id'?0:i),
    }))
    const headers = useToken?auth:{}
    const proof = '1'.repeat(64)
    const post = async (action,data)=>{
      const response = await push(service.base,action,data,headers)
      assert.equal(response.status,200)
      assert.equal(response.body.ok,true)
      return response.body
    }
    const register = {...keys[0],device_token:'lab-device',host_secret_hash:proof}
    await post('register',register)
    out.wrongCredential = (await push(service.base,'register',{...register,host_secret_hash:'2'.repeat(64)})).status
    assert.equal(out.wrongCredential,expected.wrongCredential)
    const send = async (key,i)=>{
      const enc = ('boxed-'+i+'-').padEnd(plan.bytes||96,'A')
      const {id,delivered,mode} = await post('send',{...key,enc})
      assert.equal(delivered,'queued')
      assert.equal(mode,apnsMode)
      return {id,device_id:key.device_id,enc}
    }
    const start = clock
    let receipts = []
    if (plan.parallel) receipts = await Promise.all(list(plan.writes,i=>send(keys[0],i)))
    else for (let i=0; i<plan.writes; i++) {
      if (plan.stagger && i===3) clock += 200
      receipts.push(await send(keys[0],i))
    }
    assert.equal(new Set(receipts.map(x=>x.id)).size,plan.writes)
    clock = start+(plan.ageMs||0)
    const neighbours = []
    for (const [i,k] of keys.slice(1).entries()) neighbours.push(await send(k,700+i))
    const results = await Promise.all(list(plan.drains||1,()=>post('pending',keys[0])))
    const values = results.flatMap(v=>v.items)
    out.fullDrains = results.filter(v=>v.items.length).length
    out.kept = values.length
    const wanted = receipts.slice(receipts.length-keep)
    if (plan.parallel) {
      const byId = (a,b)=>a.id.localeCompare(b.id)
      values.sort(byId); wanted.sort(byId)
    }
    assert.deepEqual(values,wanted)
    out.receiptMatch = true
    out.repeatRead = (await post('pending',keys[0])).items.length
    out.otherDevices = 0
    for (const [i,k] of keys.slice(1).entries()) {
      assert.deepEqual((await post('pending',k)).items,[neighbours[i]])
      out.otherDevices++
    }
  },{env:{APNS_MODE:apnsMode,...(useToken?{RELAY_ACCESS_TOKEN:token}:{})},now:()=>clock})
}

for (const direction of BOTH) for (const opcode of [1,2]) for (const bytes of [125,126,65535,65536,524288,524289]) {
  const up = direction==='up', accept = bytes<=524288
  const expected = {deliveries:accept?1:0,closeCode:accept?null:1009,bytes}
  add('size',{direction,opcode,bytes},expected,async(service,out)=>{
    const {host,clients:[phone]} = await service.join(1)
    const [sender,recipient] = up?[phone,host]:[host,phone]
    const wrap = frame=>up?frame:'{"to":"d0","frame":'+frame+'}'
    const inner = '{"t":"enc","seq":1,"ct":""}'
    const frame = inner.replace('""','"'+ 'A'.repeat(bytes-wrap(inner).length)+'"')
    out.bytes = Buffer.byteLength(wrap(frame))
    sender.socket.write(encode(opcode,wrap(frame)))
    if (accept) {
      await empty(sender)
      const got = await fence(recipient)
      check(got,[up?hostView('d0',frame):frame],opcode)
      Object.assign(out,{deliveries:got.length,closeCode:null})
    } else {
      out.closeCode = (await sender.expectClose(1009)).readUInt16BE(0)
      await recipient.online(up,up?0:1)
      out.deliveries = (await fence(recipient)).length
    }
  })
}

for (const direction of BOTH) for (const clients of sizes) for (const variant of ['at-limit','one-over','reset']) {
  const up = direction==='up', over = variant==='one-over', reset = variant==='reset'
  const expected = {delivered:reset?241:240,closeCode:over?1008:null,
    siblingDeliveries:clients>1&&up?1:0}
  add('rate',{direction,clients,attempts:over||reset?241:240,afterPauseMs:reset?1100:0},expected,async(service,out)=>{
    const {host,clients:phones} = await service.join(clients)
    const [sender,receiver] = up?[phones[0],host]:[host,phones[0]]
    const wrap = i => up?{seq:i}:{to:'d0',frame:{seq:i}}
    const want = i => up?{cid:'d0',frame:{seq:i}}:{seq:i}
    const writes = Buffer.concat(list(over?241:240,i=>encode(1,json(wrap(i+1)))))
    sender.socket.write(writes)
    out.delivered = 0
    for (let i=1;i<=240;i++) {
      assert.deepEqual(await receiver.json(),want(i))
      out.delivered++
    }
    out.closeCode = null
    if (over) {
      out.closeCode = (await sender.expectClose(1008)).readUInt16BE(0)
      await roster(up?[host,...phones.slice(1)]:phones,up,clients-Number(up))
    } else if (reset) {
      await sleep(1100)
      sender.send(wrap(241))
      assert.deepEqual(await receiver.json(),want(241))
      out.delivered++
    } else assert.equal(sender.socket.destroyed,false)
    out.siblingDeliveries = 0
    if (up && clients>1) {
      phones[1].send({seq:4242})
      assert.deepEqual(await host.json(),{cid:'d1',frame:{seq:4242}})
      out.siblingDeliveries++
    }
    await Promise.all([receiver,...phones.slice(1)].map(empty))
  })
}

// Two controls use the unchanged 20 s default (about 40 s each). The quicker
// cases exercise live and late replies with an explicit accelerated interval.
for (const role of ['host','client']) for (const response of ['match','late','omit']) {
  const interval = response==='omit'?20000:500
  const expected = {firstPing:9,secondPing:response==='omit'?null:9,closeCode:response==='match'?null:1001}
  add('heartbeat',{role,response,intervalMs:interval},expected,async(service,out)=>{
    const peer = await service.open(role,rid(1))
    await peer.online(role==='host',Number(role==='client'))
    const ping = await peer.next(interval+5000)
    out.firstPing = ping.opcode
    const start = performance.now()
    if (response!=='omit') {
      peer.socket.write(encode(10,ping.payload))
      const next = await peer.next()
      out.secondPing = next.opcode
      if (response==='match') {
        peer.socket.write(encode(10,next.payload))
        assert.equal((await peer.next()).opcode,9)
        out.closeCode = null
      } else peer.socket.write(encode(10,ping.payload)) // late response to previous probe
    } else out.secondPing = null
    if (response!=='match') {
      const bye = await peer.next(interval+5000)
      assert.equal(bye.opcode,8)
      out.closeCode = bye.payload.readUInt16BE()
      peer.socket.end(encode(8,bye.payload))
      await peer.closed
    }
    out.afterFirstPingMs = ms(performance.now()-start)
    assert.ok(out.afterFirstPingMs>=interval-5)
  },response==='omit'?{}:{heartbeatMs:interval})
}

assert.equal(new Set(cases.map(x=>json([x.suite,x.inputs]))).size,cases.length)
const tag = process.argv[2]||''
assert.match(tag,/^[a-z0-9-]{0,32}$/)
const suffix = tag?'-'+tag:''
const selected = process.argv.slice(3)
if (selected.length) assert.ok(tag,'use a tag to keep partial evidence separate')
const queue = cases.filter(c=>!selected.length||selected.includes(c.id)||selected.includes(c.suite))
assert.ok(queue.length)
const started = new Date()
const results = []
const progress = 'progress'+suffix+'.jsonl'
save(progress,'')
const sources = ['lab.mjs','matrix.mjs','../wire.mjs',...['server','protocol','routing','websocket','memory','push','apns','apple'].map(f=>'../../server/'+f+'.mjs')]
function hashes() { return Object.fromEntries(sources.map(name=>[name,createHash('sha256').update(readFileSync(new URL(name,import.meta.url))).digest('hex')])) }
const before = hashes()
async function execute({id,suite,inputs,expected,run,options}) {
  const row = {id,suite,inputs,expected,observed:{},passed:false}
  const start = performance.now()
  let s
  try {
    s = await lab(options)
    await run(s,row.observed)
    for (const [k,v] of Object.entries(expected)) {
      if (k==='minimumDelayMs') continue
      assert.deepEqual(row.observed[k],v,k)
    }
    row.passed = true
  } catch (err) {
    row.error = {type:err.name,code:err.code,reason:err.message.slice(0,300),
      location:err.stack.split('\n').filter(x=>x.startsWith('    at ')).slice(0,3)}
    console.error(id,suite,row.error)
  } finally {
    await s?.close()
  }
  row.durationMs = ms(performance.now()-start)
  results.push(row)
  appendFileSync(directory+progress,json(row)+'\n')
}
const long = queue.filter(x=>x.inputs.intervalMs===20000)
const short = queue.filter(x=>!long.includes(x))
await Promise.all([...long.map(execute),...list(4,async()=>{while(short.length) await execute(short.shift())})])
results.sort((a,b)=>a.id.localeCompare(b.id))
save('cases'+suffix+'.jsonl',results.map(json).join('\n')+'\n')
const aggregate = rows=>({total:rows.length,passed:rows.filter(r=>r.passed).length,failed:rows.filter(r=>!r.passed).length,
  durationMs:stats(rows.map(r=>r.durationMs))})
const suites = Object.fromEntries([...new Set(results.map(r=>r.suite))].map(name=>[name,aggregate(results.filter(r=>r.suite===name))]))
const summary = {started,finished:new Date(),runtime:process.version,platform:process.platform,arch:process.arch,
  ...aggregate(results),suites,failedIds:results.filter(r=>!r.passed).map(r=>r.id),sourceSha256:before}
save('summary'+suffix+'.json',JSON.stringify(summary,null,2)+'\n')
console.log(json({...aggregate(results),suites,failedIds:summary.failedIds}))
assert.deepEqual(before,hashes(),'relay files changed while measuring')
assert.equal(results.length,queue.length)
if (summary.failed) process.exitCode = 1
