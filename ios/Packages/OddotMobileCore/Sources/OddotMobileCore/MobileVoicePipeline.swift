import Foundation
import Observation

public enum VoiceNetworkQuality: String, Sendable, Codable { case optimal, elevated, highLatency, reconnecting }
public enum VoicePhase: String, Sendable, Codable {
    case connecting, listening, thinking, speaking, reconnecting, ended
}
public enum BargeInReason: String, Sendable, Codable {
    case speech
    case tapStop = "tap_stop"
}
public enum VoiceEngine: String, Sendable, Codable { case codex, local }
public enum VoiceCodec: String, Sendable, Codable { case pcm16, adpcm }

public struct VoiceTranscript: Equatable, Sendable, Identifiable {
    public enum Role: String, Sendable { case user, assistant }
    public var id: String { dedupID }
    public var turnID: Int
    public var role: Role
    public var text: String
    public var isFinal: Bool
    public var dedupID: String

    public init(turnID: Int, role: Role, text: String, isFinal: Bool, dedupID: String) {
        self.turnID = turnID
        self.role = role
        self.text = text
        self.isFinal = isFinal
        self.dedupID = dedupID
    }
}

/// Audio I/O is supplied by the app; this state machine can run on a virtual
/// millisecond clock. All output callbacks are synchronous, including barge-in.
/// PCM callbacks carry little-endian signed 16-bit mono samples.
@MainActor @Observable
public final class MobileVoicePipeline {
    public private(set) var voiceSessionID: String
    public private(set) var turnID: Int
    public private(set) var phase: VoicePhase
    public private(set) var buffer: AdaptiveJitterBuffer
    public private(set) var transcripts = [VoiceTranscript]()
    public private(set) var backgroundTurnID: Int?
    public private(set) var slowThinking = false
    public private(set) var staleDrops = 0
    public private(set) var submittedTurnID: Int?
    public var rmsGate: Double
    public var rttMs: Double { buffer.rttMs }
    public var jitterMs: Double { max(buffer.jitterMs, remoteJitter) }
    public var packetLossRate: Double { buffer.packetLossRate }
    public var quality: VoiceNetworkQuality {
        if phase == .reconnecting { return .reconnecting }
        if rttMs >= 1000 || jitterMs > 100 || packetLossRate >= 0.1 || remoteSlow { return .highLatency }
        if rttMs >= 300 || jitterMs > 25 || packetLossRate >= 0.03 { return .elevated }
        return .optimal
    }
    public var statusText: String {
        switch phase {
        case .connecting: "正在连接"
        case .listening: "正在聆听"
        case .thinking: slowThinking ? "Mac 仍在处理，可以继续等待或打断" : "正在思考"
        case .speaking: "正在回答"
        case .reconnecting: "网络切换中，正在重连"
        case .ended: backgroundTurnID == nil ? "通话已结束" : "通话已结束，Mac 将在后台完成请求"
        }
    }

    @ObservationIgnored public var stopPlaybackImmediately: () -> Void
    @ObservationIgnored public var emit: (MobileEnvelope) -> Void
    @ObservationIgnored public var play: (VoiceAudioFrame) -> Void = { _ in }
    @ObservationIgnored public var onTranscript: (VoiceTranscript) -> Void = { _ in }
    /// Supply a negotiated ADPCM decoder when using that optional wire codec.
    @ObservationIgnored public var decodeADPCM: ((Data) -> Data?)?
    @ObservationIgnored private var codec: VoiceCodec = .pcm16
    @ObservationIgnored private var seen = Set<String>()
    @ObservationIgnored private var finalText = Set<String>()
    @ObservationIgnored private var thinkingSince: Int64?
    @ObservationIgnored private var previousPhase: VoicePhase = .listening
    @ObservationIgnored private var uplinkSeq = 0
    @ObservationIgnored private var lastSpeechMs: Int64?
    @ObservationIgnored private var sustainedMs = 0
    @ObservationIgnored private var speechPrefix = Data()
    private var remoteJitter = 0.0
    private var remoteSlow = false

    public init(
        voiceSessionID: String = "", turnID: Int = 1, sampleRate: Int = 24_000, rmsGate: Double = 0.025,
        stopPlaybackImmediately: @escaping () -> Void = {}, emit: @escaping (MobileEnvelope) -> Void = { _ in }
    ) {
        self.voiceSessionID = voiceSessionID
        self.turnID = max(1, turnID)
        self.rmsGate = rmsGate
        self.stopPlaybackImmediately = stopPlaybackImmediately
        self.emit = emit
        phase = voiceSessionID.isEmpty ? .connecting : .listening
        buffer = .init(sampleRate: sampleRate)
    }

    public func startRequest(
        chatID: String, engine: VoiceEngine = .codex, codec: VoiceCodec = .pcm16,
        opId: String = UUID().uuidString
    ) -> MobileEnvelope {
        .init(
            op: "voice.start", opId: opId,
            body: [
                "chat_id": .string(chatID), "engine": .string(engine.rawValue),
                "sample_rate": .int(buffer.sampleRate), "codec": .string(codec.rawValue),
            ])
    }

    public func begin(_ receipt: MobileEnvelope, codec: VoiceCodec = .pcm16) throws {
        guard receipt.op == "voice.start", receipt.kind == .res,
            let id = receipt.body["voice_session_id"]?.string, !id.isEmpty,
            let turn = receipt.body["turn_id"]?.int, turn > 0, turn < Int.max
        else {
            throw MobileTransportError.malformedResponse
        }
        if voiceSessionID == id && phase != .ended { return }
        stopPlaybackImmediately()
        voiceSessionID = id
        turnID = turn
        self.codec = receipt.body["codec"]?.string.flatMap(VoiceCodec.init) ?? codec
        buffer = .init(sampleRate: receipt.body["sample_rate"]?.int ?? buffer.sampleRate)
        transcripts.removeAll()
        seen.removeAll()
        finalText.removeAll()
        staleDrops = 0
        remoteJitter = 0
        remoteSlow = false
        backgroundTurnID = nil
        resetTurn()
        phase = .listening
    }

    private func resetTurn() {
        buffer.clear()
        submittedTurnID = nil
        thinkingSince = nil
        slowThinking = false
        lastSpeechMs = nil
        sustainedMs = 0
        speechPrefix.removeAll()
        uplinkSeq = 0
    }

    @discardableResult
    public func bargeIn(reason: BargeInReason = .tapStop, nowMs: Int64) -> MobileEnvelope? {
        guard phase != .ended, !voiceSessionID.isEmpty, turnID < Int.max else { return nil }
        // The audio player is stopped on this stack frame, before any network I/O.
        stopPlaybackImmediately()
        turnID += 1
        resetTurn()
        if phase == .reconnecting { previousPhase = .listening } else { phase = .listening }
        let message = voice(
            "voice.barge_in",
            [
                "new_turn_id": .int(turnID), "client_ts_ms": .int(Int(nowMs)),
                "reason": .string(reason.rawValue),
            ], nowMs: nowMs)
        emit(message)
        return message
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().components(separatedBy: .punctuationCharacters.union(.whitespacesAndNewlines)).joined()
    }

    @discardableResult
    public func observeMicrophone(rms: Double, durationMs: Int, nowMs: Int64, phrase: String? = nil) -> Bool {
        guard phase == .speaking || buffer.count > 0 else {
            sustainedMs = 0
            lastSpeechMs = nil
            return false
        }
        if let phrase,
            ["停", "停止", "停下", "停一下", "别说了", "stop", "stopplease", "pleasestop", "cancel"]
                .contains(Self.normalized(phrase))
        {
            return bargeIn(reason: .speech, nowMs: nowMs) != nil
        }
        guard rms.isFinite, rms >= rmsGate, (1...1000).contains(durationMs), nowMs >= 0 else {
            sustainedMs = 0
            lastSpeechMs = nil
            return false
        }
        let delta = nowMs - (lastSpeechMs ?? nowMs)
        if lastSpeechMs == nil || delta < 0 || delta > Int64(durationMs + 20) {
            sustainedMs = durationMs
        } else {
            sustainedMs += min(durationMs, Int(delta))
        }
        lastSpeechMs = nowMs
        guard sustainedMs >= 128 else { return false }
        return bargeIn(reason: .speech, nowMs: nowMs) != nil
    }

    /// The caller supplies negotiated wire audio. For PCM16 the duration is
    /// calculated from sample count if no explicit duration is supplied.
    @discardableResult
    public func sendAudio(_ data: Data, rms: Double, nowMs: Int64, durationMs: Int? = nil) -> MobileEnvelope? {
        guard !voiceSessionID.isEmpty, phase != .ended, phase != .reconnecting, !data.isEmpty,
            data.count <= buffer.sampleRate * 4, codec == .adpcm || data.count.isMultiple(of: 2), rms.isFinite,
            rms >= 0, nowMs >= 0
        else { return nil }
        let duration = durationMs ?? data.count * 500 / buffer.sampleRate
        var samples = data
        if phase == .speaking || buffer.count > 0 {
            // Do not forward echo or a knock to the host recognizer. Once the
            // gate opens, preserve the initial consonants of sustained speech.
            if rms < rmsGate
                || (lastSpeechMs.map { nowMs < $0 || nowMs - $0 > Int64(min(1000, max(0, duration)) + 20) } ?? true)
            {
                speechPrefix.removeAll()
            }
            if rms >= rmsGate && codec == .pcm16 {
                speechPrefix.append(data)
                speechPrefix = Data(speechPrefix.suffix(buffer.sampleRate))
                samples = speechPrefix
            }
            guard observeMicrophone(rms: rms, durationMs: duration, nowMs: nowMs) else { return nil }
        } else {
            speechPrefix.removeAll()
        }
        uplinkSeq += 1
        let sample = VoiceAudioFrame(
            voiceSessionID: voiceSessionID, turnID: turnID, seq: uplinkSeq,
            tsMs: nowMs, pcm: samples, rms: rms)
        let message = voice("voice.audio_up", sample.body, nowMs: nowMs)
        emit(message)
        return message
    }

    public func observeRTT(_ ms: Double) { buffer.observeRTT(ms) }

    @discardableResult
    public func receive(_ message: MobileEnvelope, nowMs: Int64) -> Bool {
        guard phase != .ended, phase != .reconnecting, !voiceSessionID.isEmpty,
            message.kind == .voice || message.kind == .event,
            message.body["voice_session_id"]?.string == voiceSessionID,
            let turn = message.body["turn_id"]?.int, turn < Int.max
        else { return false }
        if turn < turnID {
            staleDrops += 1
            return false
        }
        let body = message.body
        switch message.op {
        case "voice.audio_down":
            guard var frame = VoiceAudioFrame(body: body) else { return false }
            if codec == .adpcm {
                guard let decoded = decodeADPCM?(frame.pcm) else { return false }
                frame.pcm = decoded
            }
            guard !frame.pcm.isEmpty, frame.pcm.count <= buffer.sampleRate * 4, frame.pcm.count.isMultiple(of: 2) else {
                return false
            }
            advance(to: turn)
            guard buffer.insert(frame, arrivalMs: nowMs) else { return false }
            phase = .speaking
            slowThinking = false
            thinkingSince = nil
            return true
        case "voice.transcript":
            guard let role = body["role"]?.string.flatMap(VoiceTranscript.Role.init),
                let text = body["text"]?.string, !text.isEmpty,
                let isFinal = body["is_final"]?.bool, let dedup = body["dedup_id"]?.string, !dedup.isEmpty
            else {
                return false
            }
            let normalized = Self.normalized(text)
            let content = String(turn) + ":" + role.rawValue + ":" + (normalized.isEmpty ? text : normalized)
            guard !seen.contains(dedup), !finalText.contains(content) else { return false }
            if let index = transcripts.firstIndex(where: { $0.dedupID == dedup }) {
                let old = transcripts[index]
                guard old.turnID == turn, old.role == role, !old.isFinal, old.text != text || isFinal else {
                    return false
                }
            }
            advance(to: turn)
            if isFinal {
                seen.insert(dedup)
                finalText.insert(content)
            }
            if role == .user, isFinal, phase == .speaking,
                observeMicrophone(rms: 0, durationMs: 0, nowMs: nowMs, phrase: text)
            {
                return true
            }
            let transcript = VoiceTranscript(turnID: turn, role: role, text: text, isFinal: isFinal, dedupID: dedup)
            if let i = transcripts.firstIndex(where: { $0.dedupID == dedup }) {
                transcripts[i] = transcript
            } else {
                transcripts.append(transcript)
            }
            if role == .user && isFinal { markSubmitted(nowMs: nowMs) }
            onTranscript(transcript)
            return true
        case "voice.state":
            guard let next = body["phase"]?.string.flatMap(VoicePhase.init) else { return false }
            advance(to: turn)
            if let ms = body["rtt_ms"]?.double { observeRTT(ms) }
            if let ms = body["jitter_ms"]?.double, ms.isFinite { remoteJitter = max(0, ms) }
            if let slow = body["slow_network"]?.bool { remoteSlow = slow }
            switch next {
            case .thinking: markSubmitted(nowMs: nowMs)
            case .reconnecting: connectionLost()
            case .ended:
                stopPlaybackImmediately()
                buffer.clear()
                phase = .ended
            default:
                phase = next
                thinkingSince = nil
                slowThinking = false
                if next == .listening { submittedTurnID = nil }
            }
            return true
        default: return false
        }
    }

    private func advance(to value: Int) {
        guard value > turnID else { return }
        stopPlaybackImmediately()
        turnID = value
        resetTurn()
    }

    public func markSubmitted(nowMs: Int64) {
        guard phase != .ended else { return }
        submittedTurnID = turnID
        thinkingSince = thinkingSince ?? nowMs
        phase = .thinking
    }

    @discardableResult
    public func tick(nowMs: Int64) -> VoiceAudioFrame? {
        if phase == .thinking, let thinkingSince, nowMs >= thinkingSince {
            slowThinking = nowMs - thinkingSince >= 45_000
        }
        guard phase != .ended, phase != .reconnecting, let frame = buffer.pop(nowMs: nowMs),
            frame.turnID == turnID
        else { return nil }
        play(frame)
        return frame
    }

    public func connectionLost() {
        guard phase != .ended, phase != .reconnecting else { return }
        previousPhase = phase
        phase = .reconnecting
        stopPlaybackImmediately()
        buffer.clear()
        speechPrefix.removeAll()
        sustainedMs = 0
        lastSpeechMs = nil
    }

    public func reconnected() {
        guard phase == .reconnecting else { return }
        phase = previousPhase == .speaking ? .listening : previousPhase
    }

    @discardableResult
    public func hangup(keepBackgroundTurn: Bool = true, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000))
        -> MobileEnvelope?
    {
        guard phase != .ended else { return nil }
        stopPlaybackImmediately()
        buffer.clear()
        backgroundTurnID = keepBackgroundTurn ? submittedTurnID : nil
        speechPrefix.removeAll()
        phase = .ended
        let message = voice("voice.hangup", ["keep_background_turn": .bool(keepBackgroundTurn)], nowMs: nowMs)
        emit(message)
        return message
    }

    private func voice(_ op: String, _ fields: MobileBody, nowMs: Int64) -> MobileEnvelope {
        var body = fields
        body["voice_session_id"] = .string(voiceSessionID)
        return .init(kind: .voice, op: op, ts: nowMs, body: body)
    }
}
