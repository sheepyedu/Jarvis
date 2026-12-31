// Verify the evidence before publishing the compact report. A retry is a
// separate run and never increments the case count.
import assert from 'node:assert/strict'
import { readFileSync, existsSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { directory, save } from './lab.mjs'

const read = file => readFileSync(directory+file,'utf8')
const lines = file => read(file).trim().split('\n').map(line=>JSON.parse(line))
const summary = JSON.parse(read('summary.json'))
const rows = lines('cases.jsonl')
const load = lines('load.jsonl')
const perf = load.filter(x=>x.inputs.type==='rtt')
const backlogs = load.filter(x=>x.inputs.type==='backlog')
const mixed = load.find(x=>x.inputs.type==='mixed')
const slow = load.find(x=>x.inputs.type==='slow-reader')
const names = {
  routing:['上下行和跨房间隔离',96,'4 条路由 × 6 种帧 × 4 档设备数。逐字节比对目标、同名前缀邻居和无关设备。'],
  link:['弱网',60,'上行、定向下行、广播 × 2 种流 × 10 类故障。检查故障链路的精确序列和正常设备的全部数据。'],
  reconnect:['重连',32,'8 类主机替换、换号、正常关闭、断流、半帧中断 × 4 档设备数。检查旧连接和离线帧不滞留。'],
  queue:['推送队列',48,'2 种配置 × 3 种设备布局 × 8 类读写、过期或积压。核对注册凭据、回执、FIFO 和重复读取。'],
  size:['消息长度',24,'双向 × 文本或二进制 JSON × 125、126、65535、65536、524288、524289 字节。'],
  rate:['速率限制',24,'双向 × 4 档设备数 × 240 帧、241 帧、间隔 1.1 秒后再发。'],
  heartbeat:['心跳',6,'两种角色 × 正常、迟到、无响应。无响应使用原始 20 秒间隔，其他用 500 毫秒。'],
}
assert.equal(rows.length,290)
assert.equal(summary.total,rows.length)
assert.equal(summary.failed,0)
assert.equal(summary.passed,rows.length)
assert.equal(new Set(rows.map(x=>JSON.stringify([x.suite,x.inputs]))).size,rows.length)
for (const [i,r] of rows.entries()) {
  assert.equal(r.id,'R'+String(i+1).padStart(3,'0'))
  assert.ok(r.passed && r.durationMs>0)
  for (const [k,v] of Object.entries(r.expected)) {
    if (k==='minimumDelayMs') assert.ok(r.observed.throughBarrierMs>=v-1)
    else assert.deepEqual(r.observed[k],v)
  }
}
for (const [name,digest] of Object.entries(summary.sourceSha256)) {
  const source = readFileSync(new URL(name,import.meta.url))
  assert.equal(createHash('sha256').update(source).digest('hex'),digest,'Source drift in '+name)
}
assert.equal(load.length,10)
assert.deepEqual(perf.map(x=>x.ready.active),[9,72,288,576,1152,2304])
assert.deepEqual(backlogs.map(x=>x.inputs.pauseMs),[250,1000])
assert.equal(mixed.completedWhilePaused,2688)
assert.equal(mixed.pausedMs.n,384)
assert.equal(slow.evicted,1013)
for (const r of load) {
  assert.ok(r.passed)
  assert.equal(r.expected,r.succeeded)
  assert.equal(r.failed,0)
  assert.equal(r.latencyMs.n,r.expected)
  assert.equal(r.ready.active,r.inputs.rooms*(1+r.inputs.clients))
  assert.equal(r.closed.active,0)
  assert.equal(r.closed.joins,r.closed.leaves)
  assert.equal(r.closed.rejected,0)
}
const tests = read('tests.txt')
assert.match(tests,/pass 34\b/)
assert.match(tests,/fail 0\b/)
const links = rows.filter(r=>r.suite==='link')
const sum = (xs,f)=>xs.reduce((n,x)=>n+f(x),0)
const outcome = rows.map(r=>[r.id,names[r.suite][0],JSON.stringify(r.inputs),JSON.stringify(r.expected),
  JSON.stringify(r.observed),r.passed?'通过':'失败',r.durationMs].join('\t'))
save('cases.tsv',['编号\t场景\t输入\t预期\t实测\t判定\t总耗时毫秒',...outcome].join('\n')+'\n')
const linesOut = [
  '# MemoraX Work 中继联调与本机负载测试','',
  '在 '+summary.platform+' '+summary.arch+'、Node '+summary.runtime+' 上通过 **'+rows.length+' 个独立场景**、**'+load.length+' 组负载测试** 和 34 项回归测试。三组分开统计。开始时间为 '+summary.started+'。','',
  '全部使用 127.0.0.1 和临时端口。每个场景启动全新的 Node 中继，实际传输 HTTP、WebSocket 和 TCP 数据。使用合成密文形状的字节，不涉及真实账号、用户数据、Apple 推送、终端解密或真实音频。','',
  '[逐项表格](cases.tsv) · [逐项 JSONL](cases.jsonl) · [场景摘要与源码摘要](summary.json) · [压力明细](load.jsonl) · [回归输出](tests.txt)','',
  '## 场景矩阵','',
  '| 编号 | 类别 | 通过 / 总数 | 组合与判定 |','| --- | --- | ---: | --- |',
]
for (const [key,[name,n,notes]] of Object.entries(names)) {
  const group = rows.filter(x=>x.suite===key)
  assert.equal(group.length,n)
  assert.equal(summary.suites[key].passed,n)
  linesOut.push('| '+group[0].id+'–'+group.at(-1).id+' | '+name+' | '+n+' / '+n+' | '+notes+' |')
}
linesOut.push('',
  '每种设备规模分别为 1、2、4、8 台。路由含原始上行、带目标的上行、定向下行和广播。帧含控制流、16 kHz 与 24 kHz 的 20 毫秒等长样本、64 位序号、分片同步和大快照。用 Ping/Pong 标定数据流结束，检查接收字节、顺序及额外消息。','',
  '代理只改变一条连接上的完整 WebSocket 消息，模拟单帧丢失、连续丢失、尾部丢失、交换顺序、重复、丢失加乱序、抖动、间歇暂停、1.2 秒与 2.5 秒单向延迟。TCP 本身仍保持有序。累计按计划丢弃 '+sum(links,x=>x.observed.lost)+' 帧、调换 '+sum(links,x=>x.observed.swaps)+' 对、重复 '+sum(links,x=>x.observed.duplicated)+' 帧，正常对照链路收到 '+sum(links,x=>x.observed.healthyPackets)+' 帧。所有接收序列逐项匹配。','',
  '推送配置分别为 mock 加首次注册凭据固定、queue 加 Bearer。过期时间使用注入的队列时钟，未实际等待 24 小时。时间到达边界即清除，超出 100 条时只留最新 100 条。并发写核对回执集合，串行写核对 FIFO。预期 409、429、1008、1009 和 1001 属于断言，未将其计为异常失败。','',
  '## 并发闭环','',
  '每档在单独进程运行原始 Node 服务，驱动进程按每批最多 32 个房间建立连接。所有房间同时在线后，各房间 8 台设备并发向主机发 640 字节的合成内容并收定向回复，完成一轮再开始下一轮，共 8 轮，同时发 8 次健康探测。服务端连接计数在收尾后全部归零。','',
  '| 房间 | 在线 WS | 成功 / 失败 | RTT p50 ms | p95 ms | p99 ms | 最大 ms | WS 握手 p95 ms | 往返/秒 |','| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |',
  ...perf.map(r=>'| '+[r.inputs.rooms,r.ready.active,r.succeeded+' / '+r.failed,r.latencyMs.p50,r.latencyMs.p95,r.latencyMs.p99,r.latencyMs.max,r.handshakeMs.p95,Math.round(r.opsPerSec)].join(' | ')+' |'),'',
  '总计核对 '+sum(perf,x=>x.succeeded)+' 次往返。最近秩分位数涵盖驱动调度、排队、主机应答与两次中继，吞吐量还计入最后的收尾检查。最高档只表示本次实测点。该短时闭环测试不能推断公网延迟、长期容量或每秒新建连接上限。','',
  '## 积压与慢读','',
  ...backlogs.map(r=>'- 主机停读 '+r.inputs.pauseMs+' 毫秒，恢复后逐个设备按序收到 '+r.succeeded+' 帧。从开始写入起算，p95 为 '+r.latencyMs.p95+' 毫秒。'),
  '- 32 个房间各暂停一台设备 '+mixed.inputs.pauseMs+' 毫秒。其他 224 台在恢复前收到全部 '+mixed.completedWhilePaused+' 份广播，p95 为 '+mixed.healthyMs.p95+' 毫秒。暂停设备恢复后按序收到 '+mixed.pausedMs.n+' 份，p95 为 '+mixed.pausedMs.p95+' 毫秒。',
  '- 在持续停读的单个客户端上，主机尝试写入 '+slow.stallWrites+' 个 256 KiB 载荷，慢端在关闭前收到 '+slow.deliveredBeforeEviction+' 份，服务按预期以 1013 断开。另一台设备仍完成 '+slow.succeeded+' 次双向往返。慢端已排队但未送达的数据不计入正常链路成功数。','',
  '## 复现与证据','',
  '从 MemoraX Work 根目录依次运行，使用 Node 20 或更高版本并保留至少 2500 个可用文件描述符。','',
  '~~~sh','mkdir -p output/interop72/relay','node --test relay/tests/*.test.mjs > output/interop72/relay/tests.txt',
  'node relay/tests/interop/matrix.mjs','node relay/tests/interop/load.mjs','node relay/tests/interop/report.mjs','~~~','',
  '用 `node relay/tests/interop/matrix.mjs retry R097 R286` 单独复跑指定编号并生成带 retry 后缀的文件。也可将编号换为 link、queue 等分组。')
if (existsSync(directory+'status-before.txt')) linesOut.push('',
  '一次成员变动广播中，写失败会触发离线广播，外层广播随后仍发送旧的在线状态。现有实现会在发生更新后立即停止旧广播。对应回归通过本地 Durable Object 适配器模拟写失败，Node 和 Worker 共用修复。见[修复前](status-before.txt)与[修复后](status-after.txt)。')
if (existsSync(directory+'load-trial.jsonl')) {
  const trial = lines('load-trial.jsonl').find(x=>x.inputs.rooms===256)
  linesOut.push('','[试跑场景](cases-trial.jsonl)与[试跑压力](load-trial.jsonl)单独保留。试跑未含混合停读组，最高档 p95 为 '+trial.latencyMs.p95+' 毫秒。复测纳入混合停读，并让压力驱动自动响应协议 Ping。')
}
save('report.md',linesOut.join('\n')+'\n')
console.log('Validated',rows.length,'unique cases and',load.length,'load groups.')
