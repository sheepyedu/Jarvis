import Foundation

/// Seeded one-way link. All times use the same virtual millisecond clock as
/// MobileVoicePipeline. Loss and reordering probabilities are in 0...1.
public struct VoiceNetworkSimulator: Sendable {
    public struct Packet: Sendable, Equatable {
        public let atMs: Int64
        public let message: MobileEnvelope
        public init(atMs: Int64, message: MobileEnvelope) {
            self.atMs = atMs
            self.message = message
        }
    }
    public struct Trace: Sendable, Equatable {
        public var deliveries: [Packet]
        public var dropped: Int
        public var handovers: [Range<Int64>]
    }
    public var oneWayMs: Int
    public var jitterMs: Int
    public var dropRate: Double
    public var reorderRate: Double
    public var reorderDelayMs: Int
    public var blackouts: [Range<Int64>]
    public var reconnects: [Range<Int64>]
    public var seed: UInt64
    /// Override individual transmissions by zero-based index for scripted faults.
    public var extraDelayMs: [Int: Int] = [:]
    public var dropIndices: Set<Int> = []

    public init(
        oneWayMs: Int, jitterMs: Int = 0, dropRate: Double = 0, reorderRate: Double = 0,
        reorderDelayMs: Int = 80, blackouts: [Range<Int64>] = [], reconnects: [Range<Int64>] = [],
        seed: UInt64 = 1
    ) {
        self.oneWayMs = oneWayMs
        self.jitterMs = jitterMs
        self.dropRate = dropRate
        self.reorderRate = reorderRate
        self.reorderDelayMs = reorderDelayMs
        self.blackouts = blackouts
        self.reconnects = reconnects
        self.seed = seed
    }

    public func trace(_ packets: [Packet]) -> Trace {
        var state = seed
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / 9_007_199_254_740_992
        }
        let gaps = reconnects.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var windows = [Range<Int64>]()
        for gap in gaps {
            if let last = windows.last, gap.lowerBound <= last.upperBound {
                windows[windows.count - 1] = last.lowerBound..<max(last.upperBound, gap.upperBound)
            } else {
                windows.append(gap)
            }
        }
        var result = [Packet]()
        for (index, packet) in packets.enumerated() {
            let drop = random() < dropRate
            let jitter = Double(max(0, jitterMs)) * (2 * random() - 1)
            let delay = random() < reorderRate ? reorderDelayMs : 0
            let base = Double(oneWayMs) + Double(delay) + Double(extraDelayMs[index] ?? 0)
            let transit = Int64(min(1e12, max(0, base + jitter)).rounded())
            let (arrival, overflow) = packet.atMs.addingReportingOverflow(transit)
            guard !overflow, !drop, !dropIndices.contains(index),
                !blackouts.contains(where: { $0.contains(packet.atMs) }),
                !windows.contains(where: { $0.lowerBound <= arrival && packet.atMs < $0.upperBound })
            else { continue }
            result.append(Packet(atMs: arrival, message: packet.message))
        }
        return Trace(
            deliveries: result.sorted { $0.atMs < $1.atMs }, dropped: packets.count - result.count, handovers: windows)
    }

    /// Execute without sleeping. The simulated audio clock runs only when a
    /// packet or a playout deadline is due, even through long blackouts.
    @MainActor
    public func play(_ packets: [Packet], through pipeline: MobileVoicePipeline) -> [VoiceAudioFrame] {
        let trace = trace(packets)
        var output = [VoiceAudioFrame]()
        var gaps = trace.handovers[...]
        pipeline.observeRTT(Double(max(0, oneWayMs)) * 2)
        func drain(before end: Int64) {
            while let deadline = pipeline.buffer.nextPlayoutMs, deadline < end {
                guard let frame = pipeline.tick(nowMs: deadline) else { break }
                output.append(frame)
            }
        }
        func handover(_ window: Range<Int64>) {
            drain(before: window.lowerBound)
            pipeline.connectionLost()
            pipeline.reconnected()
        }
        for packet in trace.deliveries {
            while let gap = gaps.first, gap.upperBound <= packet.atMs {
                handover(gap)
                gaps = gaps.dropFirst()
            }
            drain(before: packet.atMs)
            pipeline.receive(packet.message, nowMs: packet.atMs)
        }
        for gap in gaps { handover(gap) }
        drain(before: .max)
        return output
    }
}
