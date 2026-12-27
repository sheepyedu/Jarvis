import AVFoundation
import JarvisMobileCore
import SwiftUI

/// AVAudioEngine captures at the hardware rate. The negotiated transport is mono LE PCM16.
private final class DuplexAudio {
    let engine = AVAudioEngine()
    private let speaker = AVAudioPlayerNode()
    private var wire: AVAudioFormat?
    private var tapping = false
    private var active = false

    func start(rate: Int, deliver: @escaping @Sendable (Data, Double) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        active = true
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0,
            let mono = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: Double(rate), channels: 1, interleaved: false),
            let output = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
            let converter = AVAudioConverter(from: native, to: mono)
        else { throw MobileTransportError.offline }
        wire = output
        engine.attach(speaker)
        engine.connect(speaker, to: engine.mainMixerNode, format: output)
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(native.sampleRate / 50), format: native) { pcm, _ in
            let frames = AVAudioFrameCount(ceil(Double(pcm.frameLength) * mono.sampleRate / native.sampleRate)) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: frames) else { return }
            var sent = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, state in
                if sent {
                    state.pointee = .noDataNow
                    return nil
                }
                sent = true
                state.pointee = .haveData
                return pcm
            }
            guard status != .error, let pointer = converted.int16ChannelData?[0], converted.frameLength > 0 else {
                return
            }
            let count = Int(converted.frameLength)
            var sum = 0.0
            for i in 0..<count {
                let x = Double(pointer[i]) / 32768
                sum += x * x
            }
            deliver(Data(bytes: pointer, count: count * 2), sqrt(sum / Double(count)))
        }
        tapping = true
        engine.prepare()
        try engine.start()
    }
    func play(_ bytes: Data) {
        guard let wire, engine.isRunning,
            let buffer = AVAudioPCMBuffer(pcmFormat: wire, frameCapacity: AVAudioFrameCount(bytes.count / 2)),
            let out = buffer.floatChannelData?[0]
        else { return }
        buffer.frameLength = buffer.frameCapacity
        bytes.withUnsafeBytes { raw in
            for i in 0..<(bytes.count / 2) {
                out[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
            }
        }
        speaker.scheduleBuffer(buffer)
        if !speaker.isPlaying { speaker.play() }
    }
    func silence() { if wire != nil { speaker.stop() } }
    func close() {
        silence()
        if tapping {
            engine.inputNode.removeTap(onBus: 0)
            tapping = false
        }
        engine.stop()
        if active {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
    }
}

@MainActor @Observable final class VoiceController {
    let pipeline: MobileVoicePipeline
    var failed = false
    var muted = false
    var micLevel = 0.0
    var aiLevel = 0.0
    var failureText = ""
    private var stopped = false
    private var chatID: String
    private let device = DuplexAudio()
    private weak var store: MobileAppStore?
    private let link: any MobileTransportProtocol
    private let engine: VoiceEngine
    private var playback: Task<Void, Never>?
    private var scripted: Task<Void, Never>?
    private var demoInput: Task<Void, Never>?
    private var out: AsyncStream<MobileEnvelope>.Continuation?
    private var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    init(app: MobileAppStore, link: any MobileTransportProtocol, engine: VoiceEngine) {
        self.link = link
        store = app
        self.engine = engine
        chatID = app.selectedChat ?? UUID().uuidString
        pipeline = .init(sampleRate: engine == .local ? 16000 : 24000)
        let (frames, sink) = AsyncStream<MobileEnvelope>.makeStream(bufferingPolicy: .bufferingNewest(96))
        out = sink
        pipeline.stopPlaybackImmediately = { [weak self] in
            self?.device.silence()
            self?.aiLevel = 0
        }
        pipeline.play = { [weak self] frame in
            self?.device.play(frame.pcm)
            self?.aiLevel = frame.rms
        }
        pipeline.emit = { frame in sink.yield(frame) }
        // One writer preserves voice sequence ordering. Hangup closes the stream after its last frame.
        Task { [weak self] in
            for await frame in frames {
                do { try await link.send(frame) } catch { self?.pipeline.connectionLost() }
            }
        }
    }
    func start() async {
        guard let app = store else { return }
        do {
            #if !targetEnvironment(simulator)
                if !app.demo, !(await AVAudioApplication.requestRecordPermission()) {
                    failureText = app.t("请在设置中允许麦克风访问。", "Allow microphone access in Settings.")
                    failed = true
                    return
                }
            #endif
            guard !stopped else { return }
            if let loop = link as? LoopbackTransport {
                try await loop.connect()
                let events = await loop.events()
                demoInput = Task { [weak self] in
                    for await event in events {
                        if Task.isCancelled { return }
                        self?.receive(event)
                    }
                }
            }
            try await beginSession()
            guard !stopped else { return }
            let rate = pipeline.buffer.sampleRate
            if !app.demo, let rtt = app.rtt { pipeline.observeRTT(Double(rtt)) }
            #if targetEnvironment(simulator)
                let synthetic = true
            #else
                let synthetic = app.demo
            #endif
            #if !targetEnvironment(simulator)
                if !synthetic {
                    try device.start(rate: rate) { [weak self] bytes, rms in
                        Task { @MainActor in self?.input(bytes, rms: rms) }
                    }
                }
            #endif
            if let loop = link as? LoopbackTransport {
                scripted = Task { [weak self] in await self?.sampleConversation(loop, app: app) }
            }
            playback = Task { [weak self] in
                var ticks = 0
                while !Task.isCancelled, let self, !self.stopped {
                    _ = self.pipeline.tick(nowMs: self.now)
                    if synthetic, ticks % 2 == 0 {
                        let rms = 0.035 + 0.027 * sin(Double(ticks) * 0.041)
                        let samples = (0..<(rate / 50)).map { Int16(sin(Double($0) * 0.0628) * rms * 32000) }
                        self.input(samples.withUnsafeBytes { Data($0) }, rms: rms)
                    }
                    ticks += 1
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        } catch {
            failureText = app.t("语音连接失败，请检查麦克风和电脑端语音服务。", "Check microphone access and the voice service on your Mac.")
            failed = true
            stop()
        }
    }
    private func beginSession() async throws {
        let result = try await link.request(pipeline.startRequest(chatID: chatID, engine: engine))
        try pipeline.begin(result)
        if stopped {
            // The sheet may close before the Mac acknowledges voice.start. The ordered
            // writer has already shut down, so explicitly close this late session.
            if let end = pipeline.hangup(nowMs: now) { try? await link.send(end) }
            return
        }
        chatID = result.body["chat_id"]?.string ?? chatID
    }
    func resume() async {
        guard pipeline.phase == .reconnecting, !stopped else { return }
        do { try await beginSession() } catch {
            failed = true
            failureText = store?.t("请重新开始语音。", "Start a new voice session.") ?? ""
            stop()
        }
    }
    private func input(_ bytes: Data, rms: Double) {
        guard !stopped, !muted, pipeline.phase != .reconnecting else {
            micLevel = 0
            return
        }
        micLevel = rms
        pipeline.sendAudio(bytes, rms: rms, nowMs: now)
    }
    func receive(_ event: MobileEnvelope) {
        if pipeline.receive(event, nowMs: now), pipeline.phase == .ended { stop() }
    }
    func interrupt() {
        pipeline.bargeIn(nowMs: now)
        haptic(.medium)
    }
    func stop() {
        guard !stopped else { return }
        stopped = true
        playback?.cancel()
        scripted?.cancel()
        demoInput?.cancel()
        if !pipeline.voiceSessionID.isEmpty { pipeline.hangup(keepBackgroundTurn: true, nowMs: now) }
        out?.finish()
        device.close()
    }
    private func sampleConversation(_ loop: LoopbackTransport, app: MobileAppStore) async {
        let slow = app.route == "home-voice-high-latency"
        func emit(_ op: String, _ body: MobileBody) async {
            var b = body
            b["voice_session_id"] = .string(pipeline.voiceSessionID)
            b["turn_id"] = 1
            try? await loop.emit(.init(kind: .voice, op: op, body: b))
        }
        await emit(
            "voice.transcript",
            [
                "role": "user", "text": .string(app.t("下午还有什么需要我确认？", "What needs my attention this afternoon?")),
                "is_final": true, "dedup_id": "user-1",
            ])
        if !slow {
            await emit(
                "voice.transcript",
                [
                    "role": "assistant",
                    "text": .string(
                        app.t(
                            "有一份发布清单等你确认，其他测试都已完成。",
                            "The release checklist needs your review. The other tests are done.")), "is_final": true,
                    "dedup_id": "ai-1",
                ])
        }
        await emit(
            "voice.state",
            [
                "phase": slow ? "thinking" : "listening", "rtt_ms": slow ? 1240 : 36, "jitter_ms": slow ? 129 : 6,
                "slow_network": .bool(slow),
            ])
    }
}
