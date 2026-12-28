import Foundation

public struct VoiceAudioFrame: Equatable, Sendable {
    public var voiceSessionID: String
    public var turnID: Int
    public var seq: Int
    public var tsMs: Int64
    public var pcm: Data
    public var rms: Double
    public var concealed: Bool

    public init(
        voiceSessionID: String, turnID: Int, seq: Int, tsMs: Int64, pcm: Data, rms: Double = 0,
        concealed: Bool = false
    ) {
        self.voiceSessionID = voiceSessionID
        self.turnID = turnID
        self.seq = seq
        self.tsMs = tsMs
        self.pcm = pcm
        self.rms = rms
        self.concealed = concealed
    }

    public var body: MobileBody {
        [
            "voice_session_id": .string(voiceSessionID), "turn_id": .int(turnID), "seq": .int(seq),
            "ts_ms": .int(Int(tsMs)), "pcm_b64": .string(pcm.base64EncodedString()), "rms": .double(rms),
        ]
    }

    public init?(body: MobileBody) {
        guard let sid = body["voice_session_id"]?.string, let turn = body["turn_id"]?.int,
            let seq = body["seq"]?.int, seq > 0, seq < Int.max, let ts = body["ts_ms"]?.int, ts >= 0,
            let encoded = body["pcm_b64"]?.string, encoded.utf8.count <= 131_072,
            let pcm = Data(base64Encoded: encoded), !pcm.isEmpty,
            let rms = body["rms"]?.double, rms.isFinite, rms >= 0
        else { return nil }
        self.init(voiceSessionID: sid, turnID: turn, seq: seq, tsMs: Int64(ts), pcm: pcm, rms: rms)
    }
}

/// Pull on the audio playout clock. Timestamps are in milliseconds. The sender
/// and receiver need not share a clock because only transit *differences* matter.
public struct AdaptiveJitterBuffer: Sendable {
    public let sampleRate: Int
    public private(set) var rttMs: Double = 0
    public private(set) var jitterMs: Double = 0
    public private(set) var played = 0
    public private(set) var concealed = 0
    public private(set) var late = 0
    public private(set) var duplicates = 0
    public var count: Int { frames.count }
    public var packetLossRate: Double { played == 0 ? 0 : Double(concealed) / Double(played) }
    public var targetDelayMs: Int {
        Int(min(800, max(60, 40 + 0.12 * rttMs + 4 * jitterMs)).rounded())
    }
    public var nextPlayoutMs: Int64? { frames.isEmpty ? nil : deadline.map { Int64($0.rounded(.up)) } }

    private var frames = [Int: VoiceAudioFrame]()
    private var expected: Int?
    private var previousTransit: Double?
    private var deadline: Double?
    private var startup: Double?
    private var lastSize: Int?
    private var hasRTT = false
    private var timeline: (session: String, turn: Int)?
    private static let capacity = 256

    public init(sampleRate: Int = 24_000) {
        self.sampleRate = sampleRate == 16_000 ? 16_000 : 24_000
    }

    public mutating func observeRTT(_ sample: Double) {
        guard sample.isFinite, sample >= 0 else { return }
        rttMs = hasRTT ? rttMs + (sample - rttMs) / 8 : sample
        hasRTT = true
        adjustStartup()
    }

    private mutating func adjustStartup() {
        if let startup { deadline = startup + Double(targetDelayMs) }
    }

    @discardableResult
    public mutating func insert(_ frame: VoiceAudioFrame, arrivalMs: Int64) -> Bool {
        guard frame.seq > 0, frame.seq < Int.max, frame.turnID > 0, frame.tsMs >= 0,
            !frame.pcm.isEmpty, frame.pcm.count <= sampleRate * 4, frame.pcm.count.isMultiple(of: 2),
            arrivalMs >= 0, arrivalMs < Int64.max / 2
        else { return false }
        if let timeline, timeline.session != frame.voiceSessionID || timeline.turn != frame.turnID { return false }
        if frames[frame.seq] != nil {
            duplicates += 1
            return false
        }
        if let expected, frame.seq < expected {
            if startup != nil && lastSize == nil && expected - frame.seq < Self.capacity {
                self.expected = frame.seq
            } else {
                late += 1
                return false
            }
        }
        if let expected, frame.seq - expected >= Self.capacity {
            // A long outage must not synthesize minutes of silence or allocate
            // an unbounded dictionary. Re-prime at the new live edge.
            let missed = min(1_000_000, frame.seq - expected)
            played += missed
            concealed += missed
            clear()
        }
        guard frames.count < Self.capacity else { return false }
        timeline = (frame.voiceSessionID, frame.turnID)
        if expected == nil { expected = frame.seq }
        let transit = Double(arrivalMs) - Double(frame.tsMs)
        if let previousTransit { jitterMs += (abs(transit - previousTransit) - jitterMs) / 16 }
        previousTransit = transit
        if deadline == nil || (frames.isEmpty && Double(arrivalMs) - (deadline ?? 0) > Double(targetDelayMs)) {
            startup = Double(arrivalMs)
        }
        adjustStartup()
        frames[frame.seq] = frame
        return true
    }

    /// Conceal only known holes. An empty queue during model thinking never
    /// generates endless silence. PCM16 zero samples are a click-free fallback.
    public mutating func pop(nowMs: Int64) -> VoiceAudioFrame? {
        guard let expected, let deadline, Double(nowMs) >= deadline, !frames.isEmpty else { return nil }
        startup = nil
        let output: VoiceAudioFrame
        if let actual = frames.removeValue(forKey: expected) {
            output = actual
            lastSize = actual.pcm.count
        } else {
            guard let next = frames.keys.min(), let later = frames[next] else { return nil }
            let size = lastSize ?? later.pcm.count
            let interval = Double(size) * 500 / Double(sampleRate)
            let ts = max(0, later.tsMs - Int64((Double(next - expected) * interval).rounded()))
            output = VoiceAudioFrame(
                voiceSessionID: later.voiceSessionID, turnID: later.turnID, seq: expected,
                tsMs: ts, pcm: Data(count: size), concealed: true)
            concealed += 1
        }
        played += 1
        self.expected = expected + 1
        self.deadline = deadline + Double(output.pcm.count) * 500 / Double(sampleRate)
        return output
    }

    public mutating func clear() {
        frames.removeAll(keepingCapacity: true)
        expected = nil
        previousTransit = nil
        deadline = nil
        startup = nil
        lastSize = nil
        timeline = nil
    }
}
