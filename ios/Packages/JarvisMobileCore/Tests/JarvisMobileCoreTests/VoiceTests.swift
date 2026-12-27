import XCTest

@testable import JarvisMobileCore

@MainActor
final class VoiceTests: XCTestCase {
    private let sid = "call-1"
    private func make(_ seq: Int, turn: Int = 1, rate: Int = 24_000, session: String? = nil) -> VoiceAudioFrame {
        .init(
            voiceSessionID: session ?? sid, turnID: turn, seq: seq, tsMs: Int64((seq - 1) * 20),
            pcm: Data(repeating: UInt8(truncatingIfNeeded: seq), count: rate / 25), rms: 0.1)
    }
    private func audio(_ seq: Int, turn: Int = 1, rate: Int = 24_000, session: String? = nil) -> MobileEnvelope {
        let frame = make(seq, turn: turn, rate: rate, session: session)
        return .init(kind: .voice, id: String(seq), op: "voice.audio_down", ts: frame.tsMs, body: frame.body)
    }
    private func transcript(
        _ text: String, dedup: String = "key", turn: Int = 1, final: Bool = true,
        role: String = "user"
    ) -> MobileEnvelope {
        .init(
            kind: .voice, op: "voice.transcript",
            body: [
                "voice_session_id": .string(sid), "turn_id": .int(turn), "role": .string(role),
                "text": .string(text), "is_final": .bool(final), "dedup_id": .string(dedup),
            ])
    }
    private func packets(_ count: Int, rate: Int = 24_000) -> [VoiceNetworkSimulator.Packet] {
        (1...count).map { .init(atMs: Int64(($0 - 1) * 20), message: audio($0, rate: rate)) }
    }
    private func pipeline(rate: Int = 24_000) -> MobileVoicePipeline {
        .init(voiceSessionID: sid, sampleRate: rate)
    }
    private func checkRTT(
        _ rtt: Int, _ expected: VoiceNetworkQuality, rate: Int = 24_000,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let pipe = pipeline(rate: rate)
        let link = VoiceNetworkSimulator(oneWayMs: rtt / 2)
        let output = link.play(packets(80, rate: rate), through: pipe)
        XCTAssertEqual(output.map(\.seq), Array(1...80), file: file, line: line)
        XCTAssertEqual(output.first?.pcm.count, rate / 25, file: file, line: line)
        XCTAssertEqual(pipe.quality, expected, file: file, line: line)
        XCTAssertEqual(pipe.rttMs, Double(rtt), file: file, line: line)
        XCTAssertEqual(pipe.packetLossRate, 0, file: file, line: line)
    }
    func test150ms() { checkRTT(150, .optimal) }
    func test500ms() { checkRTT(500, .elevated) }
    func test1200ms() { checkRTT(1200, .highLatency) }
    func test2500ms() { checkRTT(2500, .highLatency) }
    func test16kFirstPCM() { checkRTT(150, .optimal, rate: 16_000) }
    func test24kFirstPCM() { checkRTT(150, .optimal, rate: 24_000) }
    func testMinimumPlayoutDelay() {
        var b = AdaptiveJitterBuffer()
        XCTAssertTrue(b.insert(make(1), arrivalMs: 400))
        XCTAssertNil(b.pop(nowMs: 459))
        XCTAssertEqual(b.pop(nowMs: 460), make(1))
    }
    func testMaximumDelay() {
        var b = AdaptiveJitterBuffer()
        b.observeRTT(20_000)
        XCTAssertEqual(b.targetDelayMs, 800)
    }
    func testEWMA() {
        var b = AdaptiveJitterBuffer()
        b.observeRTT(120)
        b.observeRTT(200)
        XCTAssertEqual(b.rttMs, 130)
        b.observeRTT(-1)
        XCTAssertEqual(b.rttMs, 130)
    }
    func testRFC3550Jitter() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(1), arrivalMs: 100)
        b.insert(make(2), arrivalMs: 280)
        XCTAssertEqual(b.jitterMs, 10)
        b.insert(make(3), arrivalMs: 300)
        XCTAssertEqual(b.jitterMs, 9.375)
    }
    func testAdaptiveJitterBurst() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(1), arrivalMs: 0)
        b.insert(make(2), arrivalMs: 400)
        let peak = b.targetDelayMs
        XCTAssertGreaterThan(peak, 60)
        for n in 3...65 { b.insert(make(n), arrivalMs: Int64(400 + (n - 2) * 20)) }
        XCTAssertLessThan(b.targetDelayMs, peak)
    }
    func testStartupReordering() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(3), arrivalMs: 40)
        b.insert(make(1), arrivalMs: 41)
        b.insert(make(2), arrivalMs: 42)
        XCTAssertEqual(b.pop(nowMs: 200)?.seq, 1)
        XCTAssertEqual(b.pop(nowMs: 200)?.seq, 2)
        XCTAssertEqual(b.pop(nowMs: 200)?.seq, 3)
    }
    func testMissingFrameGetsCorrectSizeSilence() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(1), arrivalMs: 50)
        b.insert(make(3), arrivalMs: 90)
        XCTAssertEqual(b.pop(nowMs: 110), make(1))
        XCTAssertNil(b.pop(nowMs: 129))
        let plc = b.pop(nowMs: 130)
        XCTAssertTrue(plc?.concealed == true)
        XCTAssertEqual(plc?.pcm, Data(count: 960))
        XCTAssertEqual(b.pop(nowMs: 150), make(3))
        XCTAssertEqual(b.packetLossRate, 1.0 / 3)
    }
    func testNoInfiniteSilence() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(1), arrivalMs: 10)
        _ = b.pop(nowMs: 100)
        XCTAssertNil(b.pop(nowMs: 60_000))
    }
    func testLatePLCReplacementRejected() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(1), arrivalMs: 0)
        b.insert(make(3), arrivalMs: 40)
        _ = b.pop(nowMs: 60)
        _ = b.pop(nowMs: 80)
        XCTAssertFalse(b.insert(make(2), arrivalMs: 85))
        XCTAssertEqual(b.late, 1)
    }
    func testDuplicateAudio() {
        let p = pipeline()
        XCTAssertTrue(p.receive(audio(1), nowMs: 0))
        XCTAssertFalse(p.receive(audio(1), nowMs: 1))
        XCTAssertEqual(p.buffer.duplicates, 1)
    }
    func testWrongSessionRejected() {
        let p = pipeline()
        XCTAssertFalse(p.receive(audio(1, session: "other"), nowMs: 0))
        XCTAssertEqual(p.buffer.count, 0)
    }
    func testMalformedPCMRejectedBeforeTurnAdvance() {
        let p = pipeline()
        var msg = audio(1, turn: 2)
        msg.body["pcm_b64"] = "AA=="
        XCTAssertFalse(p.receive(msg, nowMs: 0))
        XCTAssertEqual(p.turnID, 1)
    }
    func testBoundedLongOutage() {
        var b = AdaptiveJitterBuffer()
        b.insert(make(1), arrivalMs: 0)
        b.insert(make(3000), arrivalMs: 100_000)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b.pop(nowMs: 101_000)?.seq, 3000)
    }
    func testSeededSimulatorIsRepeatable() {
        let input = packets(100)
        let sim = VoiceNetworkSimulator(oneWayMs: 250, jitterMs: 70, dropRate: 0.15, reorderRate: 0.1, seed: 91)
        XCTAssertEqual(sim.trace(input), sim.trace(input))
        XCTAssertGreaterThan(sim.trace(input).dropped, 0)
    }
    func testFifteenPercentLoss() {
        let p = pipeline()
        let input = packets(500)
        let sim = VoiceNetworkSimulator(oneWayMs: 600, dropRate: 0.15, seed: 27)
        let trace = sim.trace(input)
        let output = sim.play(input, through: p)
        XCTAssertTrue((55...95).contains(trace.dropped))
        XCTAssertEqual(output.filter { !$0.concealed }.count, 500 - trace.dropped)
        XCTAssertEqual(output.filter(\.concealed).count, p.buffer.concealed)
        XCTAssertEqual(p.packetLossRate, 0.15, accuracy: 0.05)
    }
    func testBlackoutConcealsBurst() {
        let p = pipeline()
        let sim = VoiceNetworkSimulator(oneWayMs: 75, blackouts: [200..<320])
        let output = sim.play(packets(40), through: p)
        XCTAssertEqual(output.filter(\.concealed).map(\.seq), Array(11...16))
        XCTAssertEqual(output.last?.seq, 40)
    }
    func testOutOfOrderSimulation() {
        let p = pipeline()
        var sim = VoiceNetworkSimulator(oneWayMs: 250)
        sim.extraDelayMs = [1: 42, 6: 28]
        let input = packets(30)
        XCTAssertNotEqual(sim.trace(input).deliveries.map(\.message.id), input.map(\.message.id))
        let output = sim.play(input, through: p)
        XCTAssertEqual(output.map(\.seq), Array(1...30))
        XCTAssertEqual(p.packetLossRate, 0)
    }
    func testSimulatedWiFiToCellular() {
        let p = pipeline()
        var stops = 0
        p.stopPlaybackImmediately = { stops += 1 }
        let sim = VoiceNetworkSimulator(oneWayMs: 75, reconnects: [500..<900])
        let output = sim.play(packets(80), through: p)
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(output.first?.seq, 1)
        XCTAssertEqual(output.last?.seq, 80)
        XCTAssertFalse(output.contains { (26...45).contains($0.seq) })
        XCTAssertEqual(p.phase, .speaking)
    }
    func testBargeStopsSynchronouslyBeforeEmission() {
        var order = [String]()
        let p = MobileVoicePipeline(
            voiceSessionID: sid, stopPlaybackImmediately: { order.append("stop") },
            emit: { order.append($0.op) })
        p.receive(audio(1), nowMs: 12)
        let sent = p.bargeIn(nowMs: 13)
        XCTAssertEqual(order, ["stop", "voice.barge_in"])
        XCTAssertEqual(sent?.body["new_turn_id"], 2)
        XCTAssertEqual(sent?.body["client_ts_ms"], 13)
        XCTAssertEqual(sent?.body["reason"], "tap_stop")
        XCTAssertEqual(p.buffer.count, 0)
        XCTAssertNil(p.tick(nowMs: 1000))
    }
    func testStaleAudioAfterTwoInterruptions() {
        let p = pipeline()
        p.bargeIn(nowMs: 100)
        p.bargeIn(nowMs: 200)
        for old in 1...2 { XCTAssertFalse(p.receive(audio(1, turn: old), nowMs: 999)) }
        XCTAssertEqual(p.staleDrops, 2)
        XCTAssertTrue(p.receive(audio(1, turn: 3), nowMs: 1000))
        XCTAssertEqual(p.tick(nowMs: 1100)?.turnID, 3)
    }
    func testStaleTranscriptAfterBargeIn() {
        let p = pipeline()
        p.bargeIn(nowMs: 12)
        XCTAssertFalse(p.receive(transcript("late"), nowMs: 13))
        XCTAssertTrue(p.transcripts.isEmpty)
    }
    func testTranscriptRetransmit() {
        let p = pipeline()
        var submissions = 0
        p.onTranscript = { if $0.isFinal { submissions += 1 } }
        for i in 1...10 { p.receive(transcript("去开会"), nowMs: Int64(i)) }
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(p.transcripts.count, 1)
    }
    func testDualPathDeduplication() {
        let p = pipeline()
        XCTAssertTrue(p.receive(transcript("Hello world!", dedup: "rtc"), nowMs: 0))
        XCTAssertFalse(p.receive(transcript("hello world", dedup: "stdout"), nowMs: 1))
        XCTAssertEqual(p.transcripts.count, 1)
    }
    func testPartialBecomesFinalWithoutDuplicate() {
        let p = pipeline()
        p.receive(transcript("一", final: false), nowMs: 0)
        p.receive(transcript("一二", final: false), nowMs: 1)
        p.receive(transcript("一二三"), nowMs: 2)
        XCTAssertFalse(p.receive(transcript("迟到", final: false), nowMs: 3))
        XCTAssertEqual(p.transcripts.count, 1)
        XCTAssertEqual(p.transcripts.first?.text, "一二三")
        XCTAssertEqual(p.submittedTurnID, 1)
    }
    func testSameTextDifferentTurnsPermitted() {
        let p = pipeline()
        p.receive(transcript("yes"), nowMs: 10)
        p.receive(transcript("yes", dedup: "second", turn: 2), nowMs: 20)
        XCTAssertEqual(p.transcripts.count, 2)
    }
    func testDifferentRolesPermitted() {
        let p = pipeline()
        p.receive(transcript("yes"), nowMs: 10)
        p.receive(transcript("yes", dedup: "assistant", role: "assistant"), nowMs: 20)
        XCTAssertEqual(p.transcripts.count, 2)
    }
    func test127msKnock() {
        let p = pipeline()
        p.receive(audio(1), nowMs: 0)
        XCTAssertFalse(p.observeMicrophone(rms: 0.99, durationMs: 127, nowMs: 127))
        XCTAssertEqual(p.turnID, 1)
    }
    func test128msGenuineSpeech() {
        let p = pipeline()
        p.receive(audio(1), nowMs: 0)
        for i in 1...7 { XCTAssertFalse(p.observeMicrophone(rms: 0.08, durationMs: 16, nowMs: Int64(i * 16))) }
        XCTAssertTrue(p.observeMicrophone(rms: 0.08, durationMs: 16, nowMs: 128))
        XCTAssertEqual(p.turnID, 2)
    }
    func testIntermittentKnocksDoNotAccumulate() {
        let p = pipeline()
        p.receive(audio(1), nowMs: 0)
        for i in 1...10 { XCTAssertFalse(p.observeMicrophone(rms: 0.09, durationMs: 32, nowMs: Int64(i * 100))) }
        XCTAssertEqual(p.turnID, 1)
    }
    func testQuietResetsGate() {
        let p = pipeline()
        p.receive(audio(1), nowMs: 0)
        _ = p.observeMicrophone(rms: 0.2, durationMs: 100, nowMs: 100)
        _ = p.observeMicrophone(rms: 0, durationMs: 10, nowMs: 110)
        XCTAssertFalse(p.observeMicrophone(rms: 0.2, durationMs: 60, nowMs: 170))
    }
    func testExplicitStopPhrase() {
        let p = pipeline()
        p.receive(audio(1), nowMs: 0)
        XCTAssertTrue(p.observeMicrophone(rms: 0.001, durationMs: 10, nowMs: 10, phrase: "停一下！"))
        XCTAssertEqual(p.turnID, 2)
    }
    func testLongThinkingIsNotLinkFailure() {
        let p = pipeline()
        p.markSubmitted(nowMs: 1)
        _ = p.tick(nowMs: 45_000)
        XCTAssertFalse(p.slowThinking)
        _ = p.tick(nowMs: 45_001)
        XCTAssertTrue(p.slowThinking)
        XCTAssertEqual(p.phase, .thinking)
        XCTAssertNotEqual(p.quality, .reconnecting)
        XCTAssertTrue(p.receive(audio(1), nowMs: 48_000))
        XCTAssertFalse(p.slowThinking)
    }
    func testThinkingAcrossReconnect() {
        let p = pipeline()
        p.markSubmitted(nowMs: 0)
        p.connectionLost()
        XCTAssertEqual(p.quality, .reconnecting)
        XCTAssertNil(p.sendAudio(Data(count: 640), rms: 0.12, nowMs: 160))
        p.reconnected()
        XCTAssertEqual(p.phase, .thinking)
        XCTAssertEqual(p.submittedTurnID, 1)
    }
    func testHangupPreservesSubmittedTurn() {
        let p = pipeline()
        p.receive(transcript("finish this"), nowMs: 0)
        let hangup = p.hangup(keepBackgroundTurn: true, nowMs: 1)
        XCTAssertEqual(p.backgroundTurnID, 1)
        XCTAssertEqual(hangup?.body["keep_background_turn"], true)
        XCTAssertEqual(p.phase, .ended)
        XCTAssertFalse(p.receive(audio(1), nowMs: 2))
        XCTAssertNil(p.hangup())
    }
    func testHangupCancel() {
        let p = pipeline()
        p.markSubmitted(nowMs: 0)
        p.hangup(keepBackgroundTurn: false, nowMs: 100)
        XCTAssertNil(p.backgroundTurnID)
    }
    func testNoBackgroundTurnBeforeSubmission() {
        let p = pipeline()
        p.hangup(keepBackgroundTurn: true)
        XCTAssertNil(p.backgroundTurnID)
    }
    func testUplinkSequenceResetsOnBargeIn() {
        let p = pipeline(rate: 16_000)
        let bytes = Data(count: 640)
        XCTAssertEqual(p.sendAudio(bytes, rms: 0, nowMs: 12)?.body["seq"], 1)
        XCTAssertEqual(p.sendAudio(bytes, rms: 0, nowMs: 32)?.body["seq"], 2)
        p.bargeIn(nowMs: 40)
        let frame = p.sendAudio(bytes, rms: 0, nowMs: 52)
        XCTAssertEqual(frame?.body["seq"], 1)
        XCTAssertEqual(frame?.body["turn_id"], 2)
        XCTAssertEqual(frame?.op, "voice.audio_up")
    }
    func testVoiceStartEnvelopeAndReceipt() throws {
        let p = MobileVoicePipeline(sampleRate: 16_000)
        let req = p.startRequest(chatID: "c", engine: .local)
        XCTAssertNotNil(req.opId)
        XCTAssertEqual(req.body["engine"], "local")
        XCTAssertEqual(req.body["codec"], "pcm16")
        XCTAssertEqual(req.body["sample_rate"], 16_000)
        try p.begin(req.response(body: ["voice_session_id": "sid", "turn_id": 1]))
        XCTAssertEqual(p.phase, .listening)
        XCTAssertEqual(p.voiceSessionID, "sid")
    }
    func testStateEventTelemetry() {
        let p = pipeline()
        let e = MobileEnvelope(
            kind: .voice, op: "voice.state",
            body: [
                "voice_session_id": .string(sid),
                "turn_id": 1, "phase": "thinking", "rtt_ms": 2100, "jitter_ms": 112, "slow_network": true,
            ])
        XCTAssertTrue(p.receive(e, nowMs: 120))
        XCTAssertEqual(p.jitterMs, 112)
        XCTAssertEqual(p.quality, .highLatency)
        XCTAssertEqual(p.phase, .thinking)
    }
    func testKnockDoesNotReachMacRecognizer() {
        let p = pipeline()
        var sent = [MobileEnvelope]()
        p.emit = { sent.append($0) }
        p.receive(audio(1), nowMs: 0)
        for i in 1...6 {
            XCTAssertNil(p.sendAudio(Data(count: 960), rms: 0.4, nowMs: Int64(i * 20)))
        }
        XCTAssertNil(p.sendAudio(Data(count: 960), rms: 0.001, nowMs: 140))
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(p.turnID, 1)
    }
    func testSpeechPrefixFollowsBargeInAtBothRates() throws {
        for rate in [16_000, 24_000] {
            let p = pipeline(rate: rate)
            var sent = [MobileEnvelope]()
            p.emit = { sent.append($0) }
            p.receive(audio(1, rate: rate), nowMs: 0)
            var speech = Data()
            for i in 1...7 {
                let part = Data(repeating: UInt8(i), count: rate / 25)
                speech.append(part)
                _ = p.sendAudio(part, rms: 0.04, nowMs: Int64(i * 20))
            }
            XCTAssertEqual(sent.map(\.op), ["voice.barge_in", "voice.audio_up"])
            let sample = try XCTUnwrap(sent.last.flatMap { VoiceAudioFrame(body: $0.body) })
            XCTAssertEqual(sample.turnID, 2)
            XCTAssertEqual(sample.pcm, speech)
        }
    }
    func testStopTranscriptInterruptsInsteadOfSubmitting() {
        let p = pipeline()
        p.receive(audio(1), nowMs: 0)
        XCTAssertTrue(p.receive(transcript("Stop!"), nowMs: 5))
        XCTAssertEqual(p.turnID, 2)
        XCTAssertNil(p.submittedTurnID)
        XCTAssertEqual(p.phase, .listening)
    }
    func testNegotiatedPCMOverridesRequestedCodec() throws {
        let p = MobileVoicePipeline()
        let req = p.startRequest(chatID: "c", codec: .adpcm)
        try p.begin(
            req.response(body: ["voice_session_id": .string(sid), "turn_id": 1, "codec": "pcm16"]), codec: .adpcm)
        XCTAssertTrue(p.receive(audio(1), nowMs: 100))
    }
    func testVoiceThroughEncryptedLoopback() async throws {
        let link = LoopbackTransport()
        try await link.connect()
        let p = pipeline()
        var events = await link.events().makeAsyncIterator()
        try await link.emit(audio(1))
        let first = await events.next()
        XCTAssertTrue(p.receive(try XCTUnwrap(first), nowMs: 30))
        try await link.send(XCTUnwrap(p.bargeIn(nowMs: 32)))
        let lastSent = await link.requests.last
        XCTAssertEqual(lastSent?.op, "voice.barge_in")
        try await link.emit(audio(2))
        let late = await events.next()
        XCTAssertFalse(p.receive(try XCTUnwrap(late), nowMs: 1024))
    }
}
