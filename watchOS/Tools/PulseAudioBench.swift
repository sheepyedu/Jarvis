import AVFoundation
import Foundation

/// Runs the exact MemoraX Work on-watch SpeechGateEngine + real Apple SoundAnalysis (.version1)
/// + AcousticSpeechDSP against any 16 kHz mono WAV/PCM audio file, producing time-named `.m4a`
/// dialogue clips, `.jarvis-audio.json` sidecars, and a JSON evaluation report.
struct BenchClipReport: Codable {
    let relativePath: String
    let sidecarPath: String
    let startedAtIso: String
    let offsetStartSec: Double
    let offsetEndSec: Double
    let audioDurationSec: Double
    let segmentCount: Int
    let validM4A: Bool
}

struct BenchResult: Codable {
    let inputPath: String
    let sensitivity: String
    let soundAnalysisAvailable: Bool
    let inputDurationSec: Double
    let monitoredSec: Double
    let keptSec: Double
    let rejectedSilenceSec: Double
    let rejectedNoiseSec: Double
    let savedPercent: Double
    let clipCount: Int
    let topLabels: [String: Int]
    let clips: [BenchClipReport]
}

private final class LabelTracingClassifier: SpeechClassificationProvider {
    private let inner: SoundAnalysisSpeechClassifier
    var labelHistogram: [String: Int] = [:]

    init() {
        self.inner = SoundAnalysisSpeechClassifier(sampleRate: AcousticSpeechDSP.canonicalSampleRate, synchronous: true)
    }

    var isAvailable: Bool { inner.isAvailable }
    var latestScore: SpeechClassificationScore? { inner.latestScore }

    func feed(samples: [Float], samplePosition: AVAudioFramePosition, wallClockMs: Int64) {
        let prevTs = inner.latestScore?.timestampMs
        inner.feed(samples: samples, samplePosition: samplePosition, wallClockMs: wallClockMs)
        if let score = inner.latestScore, score.timestampMs != prevTs, !score.topLabel.isEmpty {
            labelHistogram[score.topLabel, default: 0] += 1
        }
    }

    func reset() {
        inner.reset()
        labelHistogram.removeAll()
    }
}

@main
struct PulseAudioBench {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count >= 2 else {
            fputs("Usage: pulse-audio-bench <input-16k-mono.wav> <output-dir> [--sensitivity low|standard|high] [--start-epoch <sec>] [--gap <sec>]\n", stderr)
            exit(64)
        }
        let inputURL = URL(fileURLWithPath: args[0])
        let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
        var sensitivity: WatchSpeechSensitivity = .standard
        var startEpochSec: Double = 1_766_818_800 // 2026-12-27 15:00:00+08:00
        var gapSec: Double?

        var idx = 2
        while idx < args.count {
            switch args[idx] {
            case "--sensitivity" where idx + 1 < args.count:
                sensitivity = WatchSpeechSensitivity(rawValue: args[idx + 1]) ?? .standard
                idx += 2
            case "--start-epoch" where idx + 1 < args.count:
                startEpochSec = Double(args[idx + 1]) ?? startEpochSec
                idx += 2
            case "--gap" where idx + 1 < args.count:
                gapSec = Double(args[idx + 1])
                idx += 2
            default:
                idx += 1
            }
        }

        do {
            let fm = FileManager.default
            let staging = outDir.appendingPathComponent(".staging", isDirectory: true)
            let recordings = outDir.appendingPathComponent("Recordings", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.createDirectory(at: recordings, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }

            let file = try AVAudioFile(forReading: inputURL)
            let inFormat = file.processingFormat
            let canonical = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: AcousticSpeechDSP.canonicalSampleRate,
                channels: 1,
                interleaved: false
            )!

            var allSamples: [Float] = []
            let chunkFrames: AVAudioFrameCount = 16_000
            let converter = (inFormat.sampleRate == canonical.sampleRate && inFormat.channelCount == 1)
                ? nil : AVAudioConverter(from: inFormat, to: canonical)

            while file.framePosition < file.length {
                let remaining = AVAudioFrameCount(min(Int64(chunkFrames), file.length - file.framePosition))
                guard remaining > 0, let readBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: remaining) else { break }
                try file.read(into: readBuf, frameCount: remaining)
                if readBuf.frameLength == 0 { break }

                if let converter {
                    let ratio = canonical.sampleRate / inFormat.sampleRate
                    let cap = AVAudioFrameCount(max(64, Int(ceil(Double(readBuf.frameLength) * ratio)) + 64))
                    guard let outBuf = AVAudioPCMBuffer(pcmFormat: canonical, frameCapacity: cap) else { break }
                    var consumed = false
                    var err: NSError?
                    _ = converter.convert(to: outBuf, error: &err) { _, status in
                        if consumed { status.pointee = .noDataNow; return nil }
                        consumed = true
                        status.pointee = .haveData
                        return readBuf
                    }
                    if outBuf.frameLength > 0, let ch = outBuf.floatChannelData?[0] {
                        allSamples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
                    }
                } else if let ch = readBuf.floatChannelData?[0] {
                    allSamples.append(contentsOf: UnsafeBufferPointer(start: ch, count: Int(readBuf.frameLength)))
                }
            }

            let inputDuration = Double(allSamples.count) / AcousticSpeechDSP.canonicalSampleRate
            var config = WatchRecorderConfig()
            config.sensitivity = sensitivity
            if let gapSec { config.clipCloseSilenceSeconds = gapSec }

            let tracer = LabelTracingClassifier()
            let engine = SpeechGateEngine(
                config: config,
                stagingDirectory: staging,
                classifier: tracer
            )

            let startMs = Int64((startEpochSec * 1000.0).rounded())
            let iso = ISO8601DateFormatter()
            iso.timeZone = .current
            var clipReports: [BenchClipReport] = []

            engine.onClipFinalized = { finalized in
                let clipStart = Date(timeIntervalSince1970: Double(finalized.manifest.startedAtMs) / 1000.0)
                let dateFolder = WatchSyncContract.dateFolderName(for: clipStart)
                let stemBase = WatchSyncContract.clipStem(for: clipStart)
                let dstDir = recordings.appendingPathComponent(dateFolder, isDirectory: true)
                try? fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

                var stem = stemBase
                var suffix = 1
                while fm.fileExists(atPath: dstDir.appendingPathComponent("\(stem).m4a").path) {
                    stem = "\(stemBase)_\(String(format: "%02d", suffix))"
                    suffix += 1
                }
                let dstAudio = dstDir.appendingPathComponent("\(stem).m4a")
                let dstSidecar = WatchSyncContract.sidecarURL(forAudioURL: dstAudio)
                try? fm.moveItem(at: finalized.audioURL, to: dstAudio)
                try? fm.moveItem(at: finalized.manifestURL, to: dstSidecar)

                let valid = AACClipWriter.isValidM4AContainer(at: dstAudio)
                let offsetStart = Double(finalized.manifest.startedAtMs - startMs) / 1000.0
                let offsetEnd = Double(finalized.manifest.endedAtMs - startMs) / 1000.0
                clipReports.append(
                    BenchClipReport(
                        relativePath: "Recordings/\(dateFolder)/\(dstAudio.lastPathComponent)",
                        sidecarPath: "Recordings/\(dateFolder)/\(dstSidecar.lastPathComponent)",
                        startedAtIso: iso.string(from: clipStart),
                        offsetStartSec: (offsetStart * 100).rounded() / 100,
                        offsetEndSec: (offsetEnd * 100).rounded() / 100,
                        audioDurationSec: (finalized.manifest.audioDurationSec * 100).rounded() / 100,
                        segmentCount: finalized.manifest.segments.count,
                        validM4A: valid
                    )
                )
            }

            engine.startSession(sessionId: "bench-\(UUID().uuidString.prefix(8))")
            // Feed in 100 ms blocks (1,600 samples) simulating real Apple Watch streaming cadence
            let step = 1_600
            var pos = 0
            while pos < allSamples.count {
                let end = min(allSamples.count, pos + step)
                let chunk = Array(allSamples[pos..<end])
                let elapsedMs = Int64((Double(end) / AcousticSpeechDSP.canonicalSampleRate * 1000.0).rounded())
                engine.process(samples: chunk, endWallMs: startMs + elapsedMs)
                pos = end
            }
            let totalMs = Int64((inputDuration * 1000.0).rounded())
            engine.stopSession(at: startMs + totalMs)

            let snap = engine.snapshot()
            let report = BenchResult(
                inputPath: inputURL.path,
                sensitivity: sensitivity.rawValue,
                soundAnalysisAvailable: tracer.isAvailable,
                inputDurationSec: (inputDuration * 100).rounded() / 100,
                monitoredSec: (snap.monitoredSeconds * 100).rounded() / 100,
                keptSec: (snap.keptSeconds * 100).rounded() / 100,
                rejectedSilenceSec: (snap.rejectedSilenceSeconds * 100).rounded() / 100,
                rejectedNoiseSec: (snap.rejectedNoiseSeconds * 100).rounded() / 100,
                savedPercent: (snap.savedRatio * 10000).rounded() / 100,
                clipCount: clipReports.count,
                topLabels: tracer.labelHistogram,
                clips: clipReports
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([10]))
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            exit(1)
        }
    }
}
