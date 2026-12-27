import Foundation
import JarvisMobileCore
@testable import DeskTwin

private let rtts = [150,500,1200,2000,2500]
private let jitters = [25,75,150,250,350]
private let losses = [0,5,15,25]
private typealias Packet = VoiceNetworkSimulator.Packet

// Three one-way legs in each direction, with a reproducible independent clock
// and fault schedule per leg. The script drops exactly 0/1/3/5 of 20 chunks,
// distributed across legs. Jitter and late delivery are independent of loss.
private struct Profile {
    let rtt, jitter, loss, seed: Int
    init(_ i: Int, _ high: Bool, _ seed: Int) {
        let level = high ? 2 + (i % 3) : (i/4)%5
        rtt = rtts[level]; jitter = jitters[level]; loss = losses[i%4]; self.seed = seed
    }
    func path(_ messages: [MobileEnvelope], start: Int64, down: Bool, split: Bool = false) throws -> [Packet] {
        var packets = messages.enumerated().map { i,m in
            Packet(atMs:start+Int64(i*20 + (split && i >= 10 ? 1700 : 0)),message:m)
        }
        let sizes = [rtt/5, rtt/6, rtt/2-rtt/5-rtt/6]
        let lost = Dictionary(uniqueKeysWithValues:(0..<(loss/5)).map { n in
            (messages[2+(n*7+seed)%17].id, n%3)
        })
        for hop in 0..<3 {
            var link = VoiceNetworkSimulator(oneWayMs:sizes[down ? 2-hop : hop],jitterMs:jitter/3,
                reorderRate:0.12,reorderDelayMs:75,seed:UInt64(seed*10+hop+(down ? 3000 : 0)))
            link.dropIndices = Set(packets.indices.filter { lost[packets[$0].message.id] == hop })
            if hop == 0 { link.extraDelayMs[0] = 210 + jitter }
            packets = link.trace(packets).deliveries
        }
        try require(messages.count == 20 && packets.count == 20-loss/5)
        return packets
    }
}

@MainActor private final class Call {
    let p: Phone
    let mac: Host
    let rate: Int
    let chat: String
    let pipe: MobileVoicePipeline
    var sid = ""
    var id: String { pipe.voiceSessionID }
    var played = [VoiceAudioFrame]()
    var finals = [VoiceTranscript]()
    var outbound = [MobileEnvelope]()
    var stops = 0
    var stopAt = 0.0
    var stopBeforeEmit = false
    var token = ""
    var startAt: Int64 = 0
    let endpoint = ProcessInfo.processInfo.environment["LAB_CODEX"]!

    init(_ p: Phone,_ rate: Int,chat: String = uid()) {
        self.p = p; mac = p.mac; self.rate = rate; self.chat = chat
        pipe = MobileVoicePipeline(sampleRate:rate)
        pipe.play = { [weak self] frame in self?.played.append(frame) }
        pipe.stopPlaybackImmediately = { [weak self] in
            self?.stopAt = uptime()
            self?.stops += 1
        }
        pipe.emit = { [weak self] msg in
            guard let self else { return }
            if msg.op == "voice.barge_in" { stopBeforeEmit = stops == 1 }
            outbound.append(msg)
        }
        pipe.onTranscript = { [weak self] item in
            if item.role == .user && item.isFinal { self?.finals.append(item) }
        }
    }
    func begin() async throws {
        try await p.paceMedia()
        p.events.removeAll(); mac.audio.removeAll(); mac.hangups.removeAll(); mac.cancelled.removeAll(); mac.completed.removeAll()
        sid = try await need(p.client.sessionID)
        let response = try await p.client.request(pipe.startRequest(chatID:chat))
        try pipe.begin(response)
        try require(pipe.phase == .listening && pipe.turnID == 1 && pipe.buffer.sampleRate == rate)
        stops = 0
        ev.add("voice_\(rate)_starts")
    }
    // 20 ms of deterministic synthetic PCM16. The real bridge resamples a
    // 16 kHz chunk to 960 bytes at 24 kHz before it reaches the final peer.
    func pcm(_ n: Int) -> Data {
        var input = Data(capacity:rate/25)
        for index in 0..<(rate/50) {
            let value = Int16((index*251+n*53)%16000-8000)
            withUnsafeBytes(of:value.littleEndian) { input.append(contentsOf:$0) }
        }
        return input
    }
    func rpc(_ path: String,_ at: Int64,extras: Wire = [:],status: Int = 200) async throws -> Wire {
        var body: Wire = ["session":id,"turn":1,"now":at,"token":token]
        body.merge(extras) { _,new in new }
        let t = uptime()
        let reply = try await mac.lab.request(endpoint+"/"+path,post:body,status:status)
        ev.measure("codex_fixture_http_ms",uptime()-t)
        return reply
    }
    func submit(_ at: Int64,think: Int,delay: Int = 0) async throws -> Wire {
        try require(!mac.audio.isEmpty && mac.audio.allSatisfy { $0.0 == id && $0.1 == 1 && $0.2.count == 960 })
        let input = mac.audio.map { $0.2.base64EncodedString() }
        let data = try await rpc("start",at,extras:["input":input,"think":think,"delay":delay])
        token = try need(data.mobileString("token"))
        let raw = mac.audio.reduce(into:Data()) { $0.append($1.2) }
        try require(token == Native.digest(raw),"third hop did not receive the Mac PCM")
        startAt = at
        ev.add("codex_fixture_submissions")
        return data
    }
    func consume(_ packet: Wire,turn: Int = 1) { mac.bridge.consume(packet,id:id,turn:turn) }
    func hangup(keep: Bool,now: Int64) async throws {
        let msg = try need(pipe.hangup(keepBackgroundTurn:keep,nowMs:now))
        try require(pipe.phase == .ended && pipe.buffer.count == 0)
        try await p.client.send(msg)
        try await waitUntil("Mac hangup") { self.mac.hangups == [keep] }
        let end = try await p.nextEvent("voice.state")
        try require(end.body["phase"] == "ended")
        try require(!pipe.receive(end,nowMs:now+1))
    }
    func background(_ think: Int) async throws {
        try await hangup(keep:true,now:startAt+100)
        try require(pipe.backgroundTurnID == 1 && mac.completed.isEmpty)
        try require(!mac.bridge.deliver("voice.audio_down",id:id,turn:1,body:[:]))
        let early = try await rpc("finish",startAt+Int64(think)-1,status:202)
        try require(early.mobileBool("thinking") == true)
        let result = try await rpc("finish",startAt+Int64(think),extras:["frames":1])
        let done = try need(result["completed"] as? Wire)
        consume(done,turn:0)
        try require(mac.completed.isEmpty)
        consume(done); consume(done)
        try require(mac.completed.count == 1 && mac.completed[0].0 == p.id && mac.completed[0].1.uuidString == chat)
        try require(pipe.phase == .ended && played.isEmpty && mac.voiceQueue.isEmpty)
        let route = "chat/" + mac.completed[0].1.uuidString
        let text = ev.tag("push") + "/" + token.prefix(8)
        try await p.notify(String(text),route:route,kind:"chat_reply")
        let alert = try await p.drainOne(String(text))
        try require(alert.route == route && alert.kind == .chatReply)
        try require(try await p.pending().isEmpty)
        ev.add("background_pushes")
    }
}

@MainActor private func runMatrix(_ call: Call,profile: Profile,group: String,index: Int) async throws {
    let p = call.p, mac = call.mac, pipe = call.pipe
    let barge = group == "barge-in", slow = group == "slow thinking"
    let background = group == "background", late = group == "late transcript"
    let think = slow ? 5000 + (25000 * index)/19 : background ? 5000+index*300 : 50
    let epoch: Int64 = 10000
    try await call.begin()
    var evidence: Wire = ["group":group,"profile":profile.seed,"rtt_ms":profile.rtt,
        "jitter_ms":profile.jitter,"loss_pct":profile.loss,"sample_rate":call.rate,"think_ms":think]
    var input = [MobileEnvelope]()
    for i in 0..<20 {
        input.append(try need(pipe.sendAudio(call.pcm(i),rms:0.13,nowMs:epoch+Int64(i*20))))
    }
    let up = try profile.path(input,start:epoch,down:false)
    for pkt in up { try await p.client.send(pkt.message) }
    // Same ordered encrypted stream. Pong establishes a delivery barrier.
    _ = try await p.client.request(.init(kind:.ping,op:"voice-barrier"))
    let arrived = try need(up.last?.atMs)
    let reply = try await call.submit(arrived,think:think)
    evidence["up_delivered"] = up.count; evidence["up_accepted"] = mac.audio.count
    ev.add("up_link_losses",20-up.count)
    ev.add("up_reorder_drops",up.count-mac.audio.count)
    try require(mac.audio.count <= up.count)
    mac.bridge.measure(sid:call.sid,rttMS:profile.rtt-profile.jitter)
    mac.bridge.measure(sid:call.sid,rttMS:profile.rtt)
    let transcript = try need(reply["transcript"] as? Wire)
    call.consume(transcript)
    call.consume(try need(reply["started"] as? Wire))
    try await mac.flush()
    let first = try await p.nextEvent("voice.state"), quality = try await p.nextEvent("voice.state")
    let spoken = try await p.nextEvent("voice.transcript")
    let state = try await p.nextEvent("voice.state")
    try require(quality.body["rtt_ms"]?.int == profile.rtt && (quality.body["jitter_ms"]?.int ?? 0) > 0)
    for msg in [first,quality,spoken,state] { try require(pipe.receive(msg,nowMs:arrived)) }
    try require(pipe.phase == .thinking && pipe.submittedTurnID == 1 && call.finals.count == 1)
    if slow {
        try require(state.body["slow_network"] == true && pipe.quality == .highLatency)
        for time in stride(from:0,to:think,by:250) {
            try require(pipe.tick(nowMs:arrived+Int64(time)) == nil && pipe.phase == .thinking && mac.hangups.isEmpty)
        }
        let pending = try await call.rpc("finish",arrived+Int64(think)-1,status:202)
        try require(pending.mobileBool("thinking") == true)
        ev.add("slow_turns")
    }
    if background {
        try await call.background(think)
        evidence["background_push"] = true
        ev.voice.append(evidence)
        return
    }
    let ready = arrived + Int64(think)
    let result = try await call.rpc("finish",ready,extras:["frames":20])
    let blocks = try need(result["audio"] as? [Wire])
    try require(blocks.count == 20 && result.mobileInt("count") == 1)
    for packet in blocks { call.consume(packet) }
    try await mac.flush()
    let speaking = try await p.nextEvent("voice.state")
    try require(speaking.body["phase"] == "speaking" && pipe.receive(speaking,nowMs:ready))
    var down = [MobileEnvelope]()
    for _ in 0..<20 { down.append(try await p.nextEvent("voice.audio_down")) }
    let received = try profile.path(down,start:ready,down:true,split:barge)
    let order = received.compactMap { $0.message.body["seq"]?.int }
    try require(order != order.sorted(),"missing out-of-order media")
    ev.add("down_link_losses",20-received.count)
    evidence["down_delivered"] = received.count
    evidence["out_of_order"] = true
    let lead = try need(received.first?.atMs)
    var now = lead
    func playTo(_ time: Int64) {
        while let deadline = pipe.buffer.nextPlayoutMs,deadline <= time {
            if pipe.tick(nowMs:deadline) == nil { break }
        }
    }
    let split = barge ? Int64(ready)+1500 : Int64.max
    for packet in received where packet.atMs < split {
        playTo(packet.atMs)
        _ = pipe.receive(packet.message,nowMs:packet.atMs)
        if call.played.isEmpty, let deadline = pipe.buffer.nextPlayoutMs {
            now = deadline
        }
        now = max(now,packet.atMs)
    }
    // Wait for at least one *real* chunk, excluding concealed silence.
    if call.played.isEmpty, let time = pipe.buffer.nextPlayoutMs { now = max(now,time); playTo(now) }
    let audio = try need(call.played.first(where: { !$0.concealed }),"no real PCM played")
    try require(audio.pcm.count == call.rate/25 && audio.turnID == 1 && pipe.phase == .speaking)
    try require(audio.pcm.contains(where: { $0 != 0 }))
    let spacing = 20
    let firstMs = Double(lead - epoch)
    evidence["first_pcm_arrival_ms"] = firstMs
    ev.measure("modeled_first_pcm_\(call.rate)_ms",firstMs)
    if barge {
        let before = call.played.count
        let mic = call.pcm(23)
        let speech = index.isMultiple(of:2)
        if speech {
            for i in 0..<6 {
                try require(pipe.sendAudio(mic,rms:0.15,nowMs:now+Int64(i*spacing)) == nil)
            }
        }
        now += 120
        let tick = now
        let t = uptime()
        if speech {
            _ = try need(pipe.sendAudio(mic,rms:0.15,nowMs:now))
        } else {
            _ = try need(pipe.bargeIn(reason:.tapStop,nowMs:now))
        }
        let actual = call.stopAt-t
        try require(call.stops == 1 && call.stopBeforeEmit && pipe.turnID == 2 && pipe.buffer.count == 0)
        let interruption = try need(call.outbound.last(where: { $0.op == "voice.barge_in" }))
        let logical = Int64(try need(interruption.body["client_ts_ms"]?.int))-tick
        try require(logical == 0 && actual >= 0)
        ev.measure("synchronous_stop_ms",actual)
        evidence["stop_on_callback_ms"] = actual
        evidence["logical_stop_ms"] = logical
        let inFlight = received.filter { $0.atMs >= split }
        try require(!inFlight.isEmpty)
        for packet in inFlight {
            try require(!pipe.receive(packet.message,nowMs:max(now+1,packet.atMs)))
        }
        playTo(now+6000)
        try require(pipe.staleDrops == inFlight.count && call.played.count == before)
        try await p.client.send(interruption)
        try await waitUntil("barge cancellation") { mac.cancelled == [1] }
        let cancel = try await call.rpc("cancel",now)
        try require(cancel.mobileBool("cancelled") == true)
        let resume = try await p.nextEvent("voice.state")
        try require(pipe.receive(resume,nowMs:now+Int64(profile.rtt)) && pipe.phase == .listening)
        try require(!mac.bridge.deliver("voice.audio_down",id:call.id,turn:1,body:[:]))
        try require(!mac.bridge.deliver("voice.transcript",id:call.id,turn:1,body:[:]))
        if speech {
            let prefix = try need(call.outbound.last)
            try require(prefix.body["turn_id"] == 2)
            try await p.client.send(prefix)
            try await waitUntil("speech prefix delivered on new turn") { mac.audio.last?.1 == 2 }
        }
        ev.add("barge_stops"); ev.add("stale_media_rejected",pipe.staleDrops)
        evidence["stale_dropped"] = pipe.staleDrops
        evidence["stale_played"] = call.played.count-before
    } else if late {
        // Reissue the same final with the original delivery ID, then a fresh
        // producer ID for identical content. Both travel over encrypted WS.
        mac.voiceQueue.append((call.sid,"voice.transcript",try wire(spoken.body)))
        call.consume(transcript)
        try await mac.flush()
        let retry = try await p.nextEvent("voice.transcript"), duplicate = try await p.nextEvent("voice.transcript")
        try require(retry.body["dedup_id"] == spoken.body["dedup_id"])
        try require(duplicate.body["dedup_id"] != spoken.body["dedup_id"])
        try require(!pipe.receive(retry,nowMs:now+1500) && !pipe.receive(duplicate,nowMs:now+4000))
        try require(call.finals.count == 1 && pipe.transcripts.filter { $0.role == .user && $0.isFinal }.count == 1)
        ev.add("duplicate_finals_rejected",2)
        evidence["final_submissions"] = call.finals.count
    } else if !slow {
        let count = call.outbound.count
        for i in 0..<(index%6+1) {
            try require(pipe.sendAudio(call.pcm(i),rms:0.85,nowMs:now+Int64(i*20)) == nil)
        }
        try require(pipe.sendAudio(Data(count:call.rate/25),rms:0.001,nowMs:now+140) == nil)
        try require(pipe.turnID == 1 && call.stops == 0 && call.outbound.count == count && mac.cancelled.isEmpty)
        ev.add("noise_rejected")
        evidence["false_interruptions"] = call.stops
        // Burst loss and Wi-Fi -> cellular handover run on the same active
        // pipeline clock. The independent wall-clock cases also cut real TCP.
        let span = Int64(3000+(index%3)*1000), start = now+200
        let window = start..<(start+span)
        let blocked = stride(from:window.lowerBound,to:window.upperBound,by:20).map {
            Packet(atMs:$0,message:down[0])
        }
        let sim = VoiceNetworkSimulator(oneWayMs:profile.rtt/2,blackouts:[window],reconnects:[window])
        let burst = sim.trace(blocked)
        try require(burst.dropped == blocked.count && burst.deliveries.isEmpty && burst.handovers == [window])
        pipe.connectionLost()
        try require(pipe.phase == .reconnecting && pipe.tick(nowMs:start+span-1) == nil)
        pipe.reconnected()
        try require(pipe.phase == .listening && pipe.turnID == 1)
        call.consume(blocks[0])
        try await mac.flush()
        let returned = try await p.nextEvent("voice.audio_down")
        let recovered = start+span+Int64(profile.rtt/2)
        try require(pipe.receive(returned,nowMs:recovered))
        let deadline = try need(pipe.buffer.nextPlayoutMs)
        try require(pipe.tick(nowMs:deadline)?.concealed == false)
        now = deadline
        ev.add("modeled_handovers"); ev.add("blackout_packets",burst.dropped)
        evidence["blackout_ms"] = span
    }
    try await call.hangup(keep:false,now:now+8000)
    try require(call.finals.count == 1 && pipe.backgroundTurnID == nil)
    evidence["played_pcm_frames"] = call.played.filter { !$0.concealed }.count
    ev.voice.append(evidence)
}

// Five slower controls use wall clocks throughout. Inject delay on both legs
// of the WS proxy and on the independent fixture server. Record the measured
// path through first playout separately from the virtual matrix.
@MainActor private func realTurn(_ call: Call,level: Int) async throws {
    let rtt = rtts[level], jitter = jitters[level], p = call.p, mac = call.mac
    let delay = rtt/4, ws = (rtt-delay)/2
    try await call.begin()
    try await mac.lab.fault(mac.rid,"ms=\(ws)&jitter=\(jitter/2)")
    let t = uptime()
    let mic = try need(call.pipe.sendAudio(call.pcm(level),rms:0.14,nowMs:Int64(t)))
    try await p.client.send(mic)
    try await waitUntil("wall-clock uplink") { !mac.audio.isEmpty }
    _ = try await call.submit(Int64(uptime()),think:0,delay:delay)
    let result = try await call.rpc("finish",Int64(uptime()),extras:["frames":1])
    call.consume(try need((result["audio"] as? [Wire])?.first))
    try await mac.flush()
    let speaking = try await p.nextEvent("voice.state")
    let audio = try await p.nextEvent("voice.audio_down")
    let received = uptime()
    let elapsed = received-t
    try require(elapsed >= Double(rtt-jitter-4),"wall clock path did not incur configured latency")
    call.pipe.observeRTT(elapsed)
    try require(call.pipe.receive(speaking,nowMs:Int64(received)) && call.pipe.receive(audio,nowMs:Int64(received)))
    let deadline = try need(call.pipe.buffer.nextPlayoutMs)
    try await sleepMS(max(1,Int(deadline)-Int(uptime())+2))
    let frame = try need(call.pipe.tick(nowMs:Int64(uptime())))
    try require(!frame.concealed && frame.pcm.count == call.rate/25)
    let playout = uptime()-t
    ev.measure("wall_first_pcm_ms",elapsed)
    ev.measure("wall_first_playout_ms",playout)
    ev.measure("wall_first_pcm_\(call.rate)_ms",elapsed)
    try await mac.lab.fault(mac.rid,"ms=0&jitter=0")
    let before = call.sid, oldID = call.id
    let cut = uptime()
    try await mac.lab.fault(mac.rid,"cut=300")
    try await waitUntil("physical path loss") { await p.client.state == .disconnected }
    call.pipe.connectionLost()
    try require(call.pipe.phase == .reconnecting && call.pipe.buffer.count == 0)
    try await sleepMS(320)
    try await p.connect()
    try await call.begin()
    try require(call.sid != before && oldID != call.id)
    try require(!call.pipe.receive(audio,nowMs:Int64(uptime())))
    let resume = try need(call.pipe.sendAudio(call.pcm(level+1),rms:0.2,nowMs:Int64(uptime())))
    try await p.client.send(resume)
    try await waitUntil("new transport after handover") { mac.audio.last?.0 == call.id }
    let after = uptime()-cut
    try await call.hangup(keep:false,now:Int64(uptime()))
    ev.add("physical_voice_cuts")
    ev.voice.append(["group":"wall clock","rtt_ms":rtt,"jitter_ms":jitter,"sample_rate":call.rate,
                     "first_pcm_arrival_ms":elapsed,"first_playout_ms":playout,"recovery_ms":after])
}

@MainActor func voice(_ lab: RelayLab) async throws {
    let mac = try Host(lab), p = Phone(mac)
    defer { mac.close() }
    try await mac.open(); try await p.attach()
    var seed = 0
    for group in ["barge-in","late transcript","noise","slow thinking","background"] {
        for i in 0..<(group == "barge-in" ? 25 : 20) {
            seed += 1
            let profile = Profile(i,group == "barge-in" || group == "slow thinking",seed)
            let rate = (i+seed/20).isMultiple(of:2) ? 16000 : 24000
            let label = "\(profile.rtt) ms · ±\(profile.jitter) ms · \(profile.loss)% · \(rate/1000) kHz · #\(seed)"
            try await ev.test("D",group,label) {
                try await runMatrix(Call(p,rate),profile:profile,group:group,index:i)
            }
        }
    }
    for i in rtts.indices {
        try await ev.test("D","wall clock","Three-hop PCM and live WS path switch · \(rtts[i]) ms") {
            try await realTurn(Call(p,i.isMultiple(of:2) ? 16000 : 24000),level:i)
        }
    }
    try mac.check(); await p.disconnect()
}
