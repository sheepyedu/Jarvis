import AVFoundation
import CoreMedia
import Foundation
import SoundAnalysis

// MARK: - Stage 2 Sound Classification Protocol & Apple SoundAnalysis Implementation

public struct SpeechClassificationScore: Equatable, Sendable {
    public let speechScore: Double
    public let noiseScore: Double
    public let crowdScore: Double
    public let topLabel: String
    public let timestampMs: Int64

    public init(
        speechScore: Double,
        noiseScore: Double,
        crowdScore: Double = 0.0,
        topLabel: String,
        timestampMs: Int64
    ) {
        self.speechScore = speechScore
        self.noiseScore = noiseScore
        self.crowdScore = crowdScore
        self.topLabel = topLabel
        self.timestampMs = timestampMs
    }
}

public protocol SpeechClassificationProvider: AnyObject {
    var isAvailable: Bool { get }
    var latestScore: SpeechClassificationScore? { get }
    func feed(samples: [Float], samplePosition: AVAudioFramePosition, wallClockMs: Int64)
    func reset()
}

/// Apple native on-device CoreML sound classifier (`SoundAnalysis` `.version1`).
/// Runs on Apple Watch Neural Engine with zero extra app bundle weight.
/// Keeps all clear human speech (dialogue + solo voice memos) while vetoing pure music,
/// TV/media, keyboard typing, wind, traffic, alarms, coughing, and ambient noise.
public final class SoundAnalysisSpeechClassifier: NSObject, SpeechClassificationProvider, SNResultsObserving {
    /// Exact Apple SoundAnalysis (.version1) labels representing direct human communication.
    /// Deliberately excludes diffuse crowd/babble/chatter/singing.
    private static let speechLabels: Set<String> = [
        "speech",
        "whispering",
        "shout",
        "yell",
        "laughter",
        "chuckle_chortle",
        "giggle",
    ]

    /// Diffuse public crowd / mall / cafe chatter labels tracked separately to distinguish
    /// distant background babble from near-field human conversation.
    private static let crowdBabbleLabels: Set<String> = [
        "chatter",
        "crowd",
        "babble",
        "applause",
        "cheering",
    ]

    private let format: AVAudioFormat
    private let queue = DispatchQueue(label: "local.jarvis.watch.sound-analysis", qos: .utility)
    private let synchronous: Bool
    private let lock = NSLock()
    private var analyzer: SNAudioStreamAnalyzer?
    private var _latestScore: SpeechClassificationScore?
    private var lastWallMs: Int64 = 0
    private var _isAvailable = false

    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isAvailable
    }

    public var latestScore: SpeechClassificationScore? {
        lock.lock()
        defer { lock.unlock() }
        return _latestScore
    }

    public init(sampleRate: Double = AcousticSpeechDSP.canonicalSampleRate, synchronous: Bool = false) {
        self.synchronous = synchronous
        self.format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!
        super.init()
        setupAnalyzer()
    }

    private func setupAnalyzer() {
        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: Int32(format.sampleRate))
            request.overlapFactor = 0.5
            let stream = SNAudioStreamAnalyzer(format: format)
            try stream.add(request, withObserver: self)
            lock.lock()
            analyzer = stream
            _isAvailable = true
            lock.unlock()
        } catch {
            lock.lock()
            analyzer = nil
            _isAvailable = false
            lock.unlock()
        }
    }

    public func feed(samples: [Float], samplePosition: AVAudioFramePosition, wallClockMs: Int64) {
        guard !samples.isEmpty else { return }
        lock.lock()
        let current = analyzer
        lastWallMs = wallClockMs
        lock.unlock()
        guard let current else { return }

        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    channel.update(from: base, count: samples.count)
                }
            }
        }
        if synchronous {
            current.analyze(buffer, atAudioFramePosition: samplePosition)
        } else {
            queue.async {
                current.analyze(buffer, atAudioFramePosition: samplePosition)
            }
        }
    }

    public func reset() {
        let work = { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self._latestScore = nil
            let old = self.analyzer
            self.analyzer = nil
            self.lock.unlock()
            // completeAnalysis can synchronously invoke the observer, which takes this lock.
            old?.completeAnalysis()
            self.lock.lock()
            self._latestScore = nil
            self.lock.unlock()
            self.setupAnalyzer()
        }
        if synchronous {
            work()
        } else {
            queue.async { work() }
        }
    }

    public func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let classification = result as? SNClassificationResult else { return }
        var maxSpeech = 0.0
        var maxCrowd = 0.0
        var maxNoise = 0.0
        var topLabel = ""
        var topConfidence = -1.0

        for item in classification.classifications {
            if item.confidence > topConfidence {
                topConfidence = item.confidence
                topLabel = item.identifier
            }
            if Self.speechLabels.contains(item.identifier) {
                maxSpeech = max(maxSpeech, item.confidence)
            } else if Self.crowdBabbleLabels.contains(item.identifier) {
                maxCrowd = max(maxCrowd, item.confidence)
            } else if item.identifier != "silence" {
                // Treat ALL remaining 290+ SoundAnalysis classes (music, typing, copier,
                // rail_transport, subway_metro, air_conditioner, door, traffic, water, etc.)
                // as non-speech noise/media so no environmental noise slips through unlabeled.
                maxNoise = max(maxNoise, item.confidence)
            }
        }

        lock.lock()
        let wallMs = lastWallMs
        _latestScore = SpeechClassificationScore(
            speechScore: maxSpeech,
            noiseScore: maxNoise,
            crowdScore: maxCrowd,
            topLabel: topLabel,
            timestampMs: wallMs
        )
        lock.unlock()
    }

    public func request(_ request: SNRequest, didFailWithError error: Error) {
        lock.lock()
        _isAvailable = false
        lock.unlock()
    }
}

// MARK: - Crash-Safe Audio Clip Writer

public protocol AudioClipWriting: AnyObject {
    var url: URL { get }
    var writtenFrames: Int64 { get }
    func append(samples: [Float]) throws
    func finalize() throws -> Double
    func discard()
}

/// Writes 16 kHz mono Float32 PCM directly to a compact AAC `.m4a` file and validates
/// MP4 top-level atoms (`ftyp`, `moov`, `mdat`) before declaring it complete.
public final class AACClipWriter: AudioClipWriting {
    public let url: URL
    public let sampleRate: Double
    private var file: AVAudioFile?
    private let pcmFormat: AVAudioFormat
    public private(set) var writtenFrames: Int64 = 0

    public init(url: URL, sampleRate: Double = AcousticSpeechDSP.canonicalSampleRate, bitRate: Int = 32_000) throws {
        self.url = url
        self.sampleRate = sampleRate
        self.pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        )!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        self.file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
    }

    public func append(samples: [Float]) throws {
        guard !samples.isEmpty, let file else { return }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: pcmFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let dst = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: samples.count)
                }
            }
        }
        try file.write(from: buffer)
        writtenFrames += Int64(samples.count)
    }

    public func finalize() throws -> Double {
        file = nil // Releases ExtAudioFile & flushes `moov` atom cleanly.
        let duration = Double(writtenFrames) / sampleRate
        guard duration > 0, Self.isValidM4AContainer(at: url) else {
            discard()
            throw NSError(
                domain: "JarvisWatch.AudioWriter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Incomplete M4A container"]
            )
        }
        return duration
    }

    public func discard() {
        file = nil
        try? FileManager.default.removeItem(at: url)
    }

    /// Mirrors `just_press_record.incomplete_container` check so Watch never uploads a corrupt M4A.
    public static func isValidM4AContainer(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count >= 24 else {
            return false
        }
        var offset = 0
        var foundMoov = false
        var foundMdat = false
        while offset + 8 <= data.count {
            let size32 = data.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
                $0.loadUnaligned(as: UInt32.self).bigEndian
            }
            let kind = String(data: data.subdata(in: (offset + 4)..<(offset + 8)), encoding: .ascii) ?? ""
            if offset == 0 && kind != "ftyp" { return false }
            var size = UInt64(size32)
            var minSize: UInt64 = 8
            if size == 1 {
                guard offset + 16 <= data.count else { return false }
                size = data.subdata(in: (offset + 8)..<(offset + 16)).withUnsafeBytes {
                    $0.loadUnaligned(as: UInt64.self).bigEndian
                }
                minSize = 16
            } else if size == 0 {
                size = UInt64(data.count - offset)
            }
            if size < minSize || size > UInt64(data.count - offset) { return false }
            if kind == "moov" { foundMoov = true }
            if kind == "mdat" && size > minSize { foundMdat = true }
            offset += Int(size)
        }
        return offset == data.count && foundMoov && foundMdat
    }
}

// MARK: - Two-Stage Speech Gate & Segmenter State Machine

public enum SpeechGateActivity: String, Equatable, Sendable {
    case idle
    case monitoringSilence
    case filteringNoise
    case capturingSpeech
    case interruptedRecovering
}

public struct FinalizedWatchClip: Equatable, Sendable {
    public let audioURL: URL
    public let manifestURL: URL
    public let manifest: WatchAudioManifest
}

public struct SpeechGateSnapshot: Equatable, Sendable {
    public let activity: SpeechGateActivity
    public let levelNormalized: Float
    public let monitoredSeconds: Double
    public let keptSeconds: Double
    public let rejectedSilenceSeconds: Double
    public let rejectedNoiseSeconds: Double
    public let clipsFinalized: Int
    public let interruptionCount: Int
    public let routeChangeCount: Int
    public let lastClassifierLabel: String

    public var savedRatio: Double {
        guard monitoredSeconds > 1.0 else { return 0 }
        return max(0, min(1, 1.0 - keptSeconds / monitoredSeconds))
    }
}

/// Core speech-vs-noise gating engine that retains all clear human speech (conversations +
/// solo memos) while rejecting silence, ambient noise, and media playback, and rolls out
/// crash-safe `.m4a` + `.jarvis-audio.json` clips with exact wall-clock segment timestamps.
public final class SpeechGateEngine {
    public typealias ClipWriterFactory = (URL) throws -> AudioClipWriting

    public private(set) var config: WatchRecorderConfig
    private let stagingDirectory: URL
    private let classifier: SpeechClassificationProvider?
    private let writerFactory: ClipWriterFactory
    private let dsp: AcousticSpeechDSP
    private let preRoll: PreRollRingBuffer

    private var sessionId: String = UUID().uuidString
    private var clipIndex: Int = 0
    private var sampleCursor: AVAudioFramePosition = 0
    private var residual = [Float]()

    // Active clip state
    private var activeWriter: AudioClipWriting?
    private var activeClipURL: URL?
    private var activeClipStartWallMs: Int64 = 0
    private var activeClipAudioDuration: Double = 0
    private var activeClipConfirmedSpeechSec: Double = 0
    private var activeClipMonitoredSec: Double = 0
    private var activeClipRejectedSilenceSec: Double = 0
    private var activeClipRejectedNoiseSec: Double = 0
    private var activeSegments: [WatchAudioSegment] = []
    private var openSegmentAudioStart: Double?
    private var openSegmentWallStartMs: Int64 = 0
    private var openSegmentPeakScore: Double = 0

    // Gate timers
    private var onsetSpeechSec: Double = 0
    private var silenceSinceSpeechSec: Double = 0
    private var mlWarmUntilSec: Double = 0
    private var lastFrameWallMs: Int64 = 0
    private var sessionRunning = false
    private var interrupted = false

    // Cumulative session stats
    private var totalMonitoredSec: Double = 0
    private var totalKeptSec: Double = 0
    private var totalRejectedSilenceSec: Double = 0
    private var totalRejectedNoiseSec: Double = 0
    private var clipsFinalized: Int = 0
    private var interruptionCount: Int = 0
    private var routeChangeCount: Int = 0
    private var latestLevel: Float = 0
    private var currentActivity: SpeechGateActivity = .idle

    public var onWriteFailure: (() -> Void)?
    private var failedWrite = false
    private var reportedInterruptions = 0
    private var reportedRoutes = 0
    public var onClipFinalized: ((FinalizedWatchClip) -> Void)?
    public var onSnapshotChanged: ((SpeechGateSnapshot) -> Void)?

    public init(
        config: WatchRecorderConfig = WatchRecorderConfig(),
        stagingDirectory: URL,
        classifier: SpeechClassificationProvider? = nil,
        writerFactory: @escaping ClipWriterFactory = { url in try AACClipWriter(url: url) }
    ) {
        self.config = config
        self.stagingDirectory = stagingDirectory
        self.classifier = classifier
        self.writerFactory = writerFactory
        self.dsp = AcousticSpeechDSP(sensitivity: config.sensitivity)
        self.preRoll = PreRollRingBuffer(
            seconds: config.preRollSeconds,
            sampleRate: AcousticSpeechDSP.canonicalSampleRate
        )
    }

    public func updateConfig(_ newConfig: WatchRecorderConfig) {
        config = newConfig
        dsp.updateSensitivity(newConfig.sensitivity)
    }

    public func startSession(sessionId: String = UUID().uuidString) {
        if sessionRunning { stopSession() }
        failedWrite = false
        reportedInterruptions = 0
        reportedRoutes = 0
        lastFrameWallMs = 0
        self.sessionId = sessionId
        clipIndex = 0
        sampleCursor = 0
        residual.removeAll(keepingCapacity: true)
        dsp.reset()
        preRoll.reset()
        classifier?.reset()
        resetActiveClipState()
        totalMonitoredSec = 0
        totalKeptSec = 0
        totalRejectedSilenceSec = 0
        totalRejectedNoiseSec = 0
        clipsFinalized = 0
        interruptionCount = 0
        routeChangeCount = 0
        onsetSpeechSec = 0
        silenceSinceSpeechSec = 0
        mlWarmUntilSec = 0
        sessionRunning = true
        interrupted = false
        currentActivity = .monitoringSilence
        emitSnapshot()
    }

    public func markInterruptionBegan(at wallClockMs: Int64) {
        guard sessionRunning else { return }
        interruptionCount += 1
        interrupted = true
        // Immediately finalize any in-progress speech so an unrecoverable interruption
        // never corrupts or loses already-captured dialogue.
        finalizeActiveClipIfNeeded(endWallMs: wallClockMs)
        preRoll.reset()
        residual.removeAll(keepingCapacity: true)
        onsetSpeechSec = 0
        silenceSinceSpeechSec = 0
        currentActivity = .interruptedRecovering
        emitSnapshot()
    }

    public func markInterruptionEndedAndResumed() {
        guard sessionRunning else { return }
        interrupted = false
        dsp.reset()
        preRoll.reset()
        classifier?.reset()
        currentActivity = .monitoringSilence
        emitSnapshot()
    }

    public func markRouteChanged(at wallClockMs: Int64) {
        guard sessionRunning else { return }
        routeChangeCount += 1
        // Flush partial residual without tearing down the session; active speech stays seamless
        // unless we prefer to seal on format discontinuities.
        residual.removeAll(keepingCapacity: true)
        if activeWriter != nil {
            finalizeActiveClipIfNeeded(endWallMs: wallClockMs)
        }
        preRoll.reset()
        emitSnapshot()
    }

    public func stopSession(at wallClockMs: Int64? = nil) {
        guard sessionRunning else { return }
        let endMs = wallClockMs ?? (lastFrameWallMs > 0 ? lastFrameWallMs : Int64(Date().timeIntervalSince1970 * 1000))
        finalizeActiveClipIfNeeded(endWallMs: endMs)
        sessionRunning = false
        interrupted = false
        preRoll.reset()
        residual.removeAll(keepingCapacity: true)
        currentActivity = .idle
        latestLevel = 0
        emitSnapshot()
    }

    /// Feeds 16 kHz mono Float32 PCM samples with the wall-clock end timestamp of the buffer.
    public func process(samples: [Float], endWallMs: Int64) {
        guard sessionRunning, !interrupted, !samples.isEmpty else { return }
        residual.append(contentsOf: samples)
        let frameSize = AcousticSpeechDSP.frameSize
        let totalSamples = residual.count
        let frameCount = totalSamples / frameSize
        guard frameCount > 0 else { return }

        let consumed = frameCount * frameSize
        let leftover = totalSamples - consumed
        let frameDurationSec = Double(frameSize) / AcousticSpeechDSP.canonicalSampleRate
        let frameDurationMs = frameDurationSec * 1000.0
        // Compute the end timestamp of the last full frame we are about to process.
        let lastConsumedEndMs = Double(endWallMs) - (Double(leftover) / AcousticSpeechDSP.canonicalSampleRate * 1000.0)

        for idx in 0..<frameCount {
            let offset = idx * frameSize
            let frame = Array(residual[offset..<(offset + frameSize)])
            let framesRemainingAfter = frameCount - 1 - idx
            let frameEndMs = Int64((lastConsumedEndMs - Double(framesRemainingAfter) * frameDurationMs).rounded())
            processSingleFrame(frame, frameDurationSec: frameDurationSec, frameEndMs: frameEndMs)
        }

        residual.removeFirst(consumed)
        emitSnapshot()
    }

    public func snapshot() -> SpeechGateSnapshot {
        SpeechGateSnapshot(
            activity: currentActivity,
            levelNormalized: latestLevel,
            monitoredSeconds: totalMonitoredSec,
            keptSeconds: totalKeptSec,
            rejectedSilenceSeconds: totalRejectedSilenceSec,
            rejectedNoiseSeconds: totalRejectedNoiseSec,
            clipsFinalized: clipsFinalized,
            interruptionCount: interruptionCount,
            routeChangeCount: routeChangeCount,
            lastClassifierLabel: classifier?.latestScore?.topLabel ?? ""
        )
    }

    // MARK: - Internal Frame Decision Logic

    private func processSingleFrame(_ frame: [Float], frameDurationSec: Double, frameEndMs: Int64) {
        lastFrameWallMs = frameEndMs
        totalMonitoredSec += frameDurationSec
        activeClipMonitoredSec += frameDurationSec

        let metrics = dsp.analyze(frame: frame)
        // Map [-60 dBFS, -10 dBFS] to [0, 1] for UI waveform display
        latestLevel = min(1, max(0, (metrics.rmsDBFS + 60.0) / 50.0))

        // Stage 2 battery-saving gate: feed SoundAnalysis whenever energy exceeds floor or ML is warm.
        // Keep feeding during moderate ambient energy so continuous SoundAnalysis windows stay fresh
        // in noisy malls, subways, and offices without missing speech onset.
        let aboveWakeFloor = metrics.rmsDBFS >= (config.sensitivity.minRMSdBFS - 4.0)
        if aboveWakeFloor || activeWriter != nil || totalMonitoredSec <= mlWarmUntilSec {
            if metrics.isSpeechCandidate || activeWriter != nil {
                mlWarmUntilSec = totalMonitoredSec + 2.5
            }
            classifier?.feed(samples: frame, samplePosition: sampleCursor, wallClockMs: frameEndMs)
        }
        sampleCursor += AVAudioFramePosition(frame.count)

        let (speechActive, confidence, vetoedByMediaNoise) = evaluateSpeechDecision(
            metrics: metrics,
            frameEndMs: frameEndMs
        )

        if speechActive {
            onsetSpeechSec += frameDurationSec
            silenceSinceSpeechSec = 0
        } else {
            // Decay onset quickly on non-speech so isolated knocks/clicks never accumulate
            onsetSpeechSec = max(0, onsetSpeechSec - frameDurationSec * 1.5)
            silenceSinceSpeechSec += frameDurationSec
        }

        if let writer = activeWriter {
            // Currently inside an active speech clip
            if speechActive {
                activeClipConfirmedSpeechSec += frameDurationSec
                currentActivity = .capturingSpeech
                if openSegmentAudioStart == nil {
                    openSegmentAudioStart = activeClipAudioDuration
                    openSegmentWallStartMs = frameEndMs - Int64((frameDurationSec * 1000.0).rounded())
                    openSegmentPeakScore = confidence
                } else {
                    openSegmentPeakScore = max(openSegmentPeakScore, confidence)
                }
                appendToActiveClip(writer: writer, samples: frame, durationSec: frameDurationSec)
            } else if silenceSinceSpeechSec <= config.hangoverSeconds {
                // Keep natural speech pauses inside the clip for smooth listening
                currentActivity = .capturingSpeech
                appendToActiveClip(writer: writer, samples: frame, durationSec: frameDurationSec)
            } else {
                // Beyond hangover: stop writing silence/noise to disk, keep only in pre-roll
                closeOpenSegmentIfNeeded(endWallMs: frameEndMs)
                preRoll.append(frame, endWallMs: frameEndMs)
                recordRejected(
                    durationSec: frameDurationSec,
                    isNoise: metrics.isNoiseLike || vetoedByMediaNoise
                )
                currentActivity = (metrics.isNoiseLike || vetoedByMediaNoise)
                    ? .filteringNoise
                    : .monitoringSilence

                if silenceSinceSpeechSec >= config.clipCloseSilenceSeconds {
                    finalizeActiveClipIfNeeded(endWallMs: frameEndMs)
                }
            }

            // Crash-safe maximum clip duration rollover
            if activeWriter != nil && activeClipAudioDuration >= config.maxClipDurationSeconds {
                finalizeActiveClipIfNeeded(endWallMs: frameEndMs)
            }
        } else {
            // Monitoring mode: hold only in pre-roll ring buffer (zero disk writes)
            preRoll.append(frame, endWallMs: frameEndMs)

            if speechActive && onsetSpeechSec >= config.minSpeechOnsetSeconds {
                // Confirmed speech onset! Open a new clip and drain pre-roll so the first syllable is intact.
                openNewClipWithPreRoll(initialConfidence: confidence, onsetConfirmedSec: onsetSpeechSec)
            } else {
                recordRejected(
                    durationSec: frameDurationSec,
                    isNoise: metrics.isNoiseLike || vetoedByMediaNoise
                )
                currentActivity = (metrics.isNoiseLike || vetoedByMediaNoise)
                    ? .filteringNoise
                    : .monitoringSilence
            }
        }
    }

    private func evaluateSpeechDecision(
        metrics: AcousticFrameMetrics,
        frameEndMs: Int64
    ) -> (isSpeech: Bool, confidence: Double, vetoedByNoise: Bool) {
        let mlFreshWindowMs: Int64 = 1_800
        let recentML: SpeechClassificationScore?
        if let provider = classifier,
           provider.isAvailable,
           let score = provider.latestScore,
           abs(frameEndMs - score.timestampMs) <= mlFreshWindowMs {
            recentML = score
        } else {
            recentML = nil
        }

        if let ml = recentML {
            let speechThreshold = config.sensitivity.mlSpeechThreshold
            let aboveMinEnergy = metrics.rmsDBFS >= (config.sensitivity.minRMSdBFS - 4.0)
            guard aboveMinEnergy else {
                return (false, ml.speechScore, false)
            }

            // 1. Trust SoundAnalysis when it clearly sees non-speech (copier, AC, typing, music,
            // subway, traffic, mall fountains): never let DSP alone override a low ML speech score.
            if ml.speechScore < speechThreshold {
                return (false, ml.speechScore, ml.noiseScore >= 0.20 || ml.crowdScore >= 0.08 || metrics.isNoiseLike)
            }

            // 2. Non-speech media/noise dominance veto (e.g. loud music, TV, loud machinery).
            if ml.noiseScore >= 0.42 && ml.speechScore < max(0.62, ml.noiseScore * 0.95) {
                return (false, ml.speechScore, true)
            }

            // 3. Distant mall / cafe / crowd babble discriminator:
            // Diffuse background chatter has elevated `crowdScore` (`chatter`/`crowd`/`babble`)
            // and compressed 3-second envelope dynamic range (typically 4-11 dB) because dozens
            // of overlapping distant voices fill every syllable gap. Near-field human dialogue
            // exhibits strong dynamic range (>= 12 dB) and crisp speech dominance over crowd.
            let strongNearFieldDynamics = metrics.envelopeDynamicRangeDB >= 12.5
                || (metrics.envelopeDynamicRangeDB >= 10.5 && metrics.localCrestDB >= 7.0)

            if ml.crowdScore >= 0.08 {
                let margin = ml.speechScore - ml.crowdScore
                let strongSpeechOverCrowd = ml.speechScore >= 0.78 && margin >= 0.45 && strongNearFieldDynamics
                if !strongSpeechOverCrowd {
                    return (false, ml.speechScore, true)
                }
            }

            // 4. Stationary loud ambient bed check (e.g. pedestrian street / cafeteria roar without
            // explicit crowd label): when noise floor is high (> -40 dBFS) AND 3-second dynamic range
            // stays flat (< 11 dB), require very high ML speech clarity to accept as real conversation.
            if metrics.noiseFloorDBFS > -40.0 && metrics.envelopeDynamicRangeDB < 11.0 {
                let clearVoiceInNoise = ml.speechScore >= 0.80 && ml.noiseScore < 0.25 && metrics.localCrestDB >= 6.5
                if !clearVoiceInNoise {
                    return (false, ml.speechScore, true)
                }
            }

            // 5. Require genuine close-up speech dominance over background noise
            if ml.speechScore >= speechThreshold && ml.speechScore >= ml.noiseScore * 0.85 {
                return (true, ml.speechScore, false)
            }

            return (false, ml.speechScore, true)
        }

        // Fallback ONLY when SoundAnalysis is unavailable (e.g. unit tests without ML provider).
        if metrics.isSpeechCandidate {
            return (true, Double(metrics.speechLikelihood), false)
        }
        return (false, Double(metrics.speechLikelihood), metrics.isNoiseLike)
    }

    private func openNewClipWithPreRoll(initialConfidence: Double, onsetConfirmedSec: Double) {
        let drained = preRoll.drain()
        guard !drained.samples.isEmpty else { return }
        let startWallMs = drained.startWallMs
        let startDate = Date(timeIntervalSince1970: Double(startWallMs) / 1000.0)
        clipIndex += 1
        let stem = "\(WatchSyncContract.clipStem(for: startDate))_\(String(format: "%03d", clipIndex))"
        let url = stagingDirectory.appendingPathComponent("\(stem)_\(UUID().uuidString.prefix(12)).m4a")

        do {
            let writer = try writerFactory(url)
            try writer.append(samples: drained.samples)
            let preRollDuration = Double(drained.samples.count) / AcousticSpeechDSP.canonicalSampleRate
            activeWriter = writer
            activeClipURL = url
            activeClipStartWallMs = startWallMs
            activeClipAudioDuration = preRollDuration
            activeClipConfirmedSpeechSec = onsetConfirmedSec
            totalKeptSec += preRollDuration
            openSegmentAudioStart = 0
            openSegmentWallStartMs = startWallMs
            openSegmentPeakScore = initialConfidence
            currentActivity = .capturingSpeech
        } catch {
            if !failedWrite { onWriteFailure?() }
            failedWrite = true
            onsetSpeechSec = 0
            resetActiveClipState()
        }
    }

    private func appendToActiveClip(writer: AudioClipWriting, samples: [Float], durationSec: Double) {
        do {
            // If we resumed speech after a trimmed silence gap (> hangover), re-drain preRoll first!
            if preRoll.count > 0 {
                let drained = preRoll.drain()
                if !drained.samples.isEmpty {
                    let preDur = Double(drained.samples.count) / AcousticSpeechDSP.canonicalSampleRate
                    if openSegmentAudioStart != nil {
                        openSegmentAudioStart = activeClipAudioDuration
                        openSegmentWallStartMs = drained.startWallMs
                    }
                    try writer.append(samples: drained.samples)
                    activeClipAudioDuration += preDur
                    totalKeptSec += preDur
                }
            }
            try writer.append(samples: samples)
            activeClipAudioDuration += durationSec
            totalKeptSec += durationSec
        } catch {
            if !failedWrite { onWriteFailure?() }
            failedWrite = true
            finalizeActiveClipIfNeeded(endWallMs: lastFrameWallMs)
        }
    }

    private func closeOpenSegmentIfNeeded(endWallMs: Int64) {
        guard let startAudio = openSegmentAudioStart else { return }
        let endAudio = activeClipAudioDuration
        if endAudio > startAudio + 0.02 {
            let seg = WatchAudioSegment(
                audioStart: (startAudio * 1000.0).rounded() / 1000.0,
                audioEnd: (endAudio * 1000.0).rounded() / 1000.0,
                wallStartMs: openSegmentWallStartMs,
                wallEndMs: max(openSegmentWallStartMs + 20, endWallMs),
                peakSpeechScore: (openSegmentPeakScore * 1000.0).rounded() / 1000.0
            )
            activeSegments.append(seg)
        }
        openSegmentAudioStart = nil
        openSegmentPeakScore = 0
    }

    private func finalizeActiveClipIfNeeded(endWallMs: Int64) {
        guard let writer = activeWriter, let clipURL = activeClipURL else {
            resetActiveClipState()
            return
        }
        closeOpenSegmentIfNeeded(endWallMs: endWallMs)

        // Discard tiny false-trigger clips that never accumulated enough confirmed speech!
        if activeClipConfirmedSpeechSec < config.minConfirmedSpeechSeconds {
            writer.discard()
            totalKeptSec = max(0, totalKeptSec - activeClipAudioDuration)
            totalRejectedNoiseSec += activeClipAudioDuration
            resetActiveClipState()
            return
        }

        do {
            let actualDuration = try writer.finalize()
            let segments = activeSegments.isEmpty
                ? [
                    WatchAudioSegment(
                        audioStart: 0,
                        audioEnd: actualDuration,
                        wallStartMs: activeClipStartWallMs,
                        wallEndMs: max(activeClipStartWallMs + Int64((actualDuration * 1000).rounded()), endWallMs),
                        peakSpeechScore: max(0.5, openSegmentPeakScore)
                    ),
                ]
                : activeSegments

            let stats = WatchFilterStats(
                mode: "all_clear_speech",
                sensitivity: config.sensitivity.rawValue,
                sampleRate: Int(AcousticSpeechDSP.canonicalSampleRate),
                codec: "aac",
                monitoredDurationSec: max(actualDuration, activeClipMonitoredSec),
                keptDurationSec: actualDuration,
                rejectedSilenceSec: activeClipRejectedSilenceSec,
                rejectedNoiseSec: activeClipRejectedNoiseSec,
                interruptionCount: interruptionCount - reportedInterruptions,
                routeChangeCount: routeChangeCount - reportedRoutes
            )
            let clipEndWallMs = segments.last?.wallEndMs
                ?? max(activeClipStartWallMs + Int64((actualDuration * 1000).rounded()), endWallMs)
            let manifest = WatchAudioManifest(
                sessionId: sessionId,
                clipIndex: clipIndex,
                audioFile: clipURL.lastPathComponent,
                startedAtMs: activeClipStartWallMs,
                endedAtMs: clipEndWallMs,
                audioDurationSec: actualDuration,
                segments: segments,
                filter: stats
            )
            let manifestURL = WatchSyncContract.sidecarURL(forAudioURL: clipURL)
            let manifestData = try WatchSyncJSON.encoder().encode(manifest)
            try manifestData.write(to: manifestURL, options: .atomic)

            reportedInterruptions = interruptionCount
            reportedRoutes = routeChangeCount
            failedWrite = false
            clipsFinalized += 1
            let finalized = FinalizedWatchClip(
                audioURL: clipURL,
                manifestURL: manifestURL,
                manifest: manifest
            )
            resetActiveClipState()
            onClipFinalized?(finalized)
        } catch {
            if !failedWrite { onWriteFailure?() }
            failedWrite = true
            totalKeptSec = max(0, totalKeptSec - activeClipAudioDuration)
            // A sidecar write can fail after AAC was successfully closed.
            // Keep the valid audio for cold-start recovery.
            if !AACClipWriter.isValidM4AContainer(at: clipURL) { writer.discard() }
            resetActiveClipState()
        }
    }

    private func recordRejected(durationSec: Double, isNoise: Bool) {
        if isNoise {
            totalRejectedNoiseSec += durationSec
            activeClipRejectedNoiseSec += durationSec
        } else {
            totalRejectedSilenceSec += durationSec
            activeClipRejectedSilenceSec += durationSec
        }
    }

    private func resetActiveClipState() {
        activeWriter = nil
        activeClipURL = nil
        activeClipStartWallMs = 0
        activeClipAudioDuration = 0
        activeClipConfirmedSpeechSec = 0
        activeClipMonitoredSec = 0
        activeClipRejectedSilenceSec = 0
        activeClipRejectedNoiseSec = 0
        activeSegments.removeAll(keepingCapacity: true)
        openSegmentAudioStart = nil
        openSegmentWallStartMs = 0
        openSegmentPeakScore = 0
    }

    private func emitSnapshot() {
        onSnapshotChanged?(snapshot())
    }
}
