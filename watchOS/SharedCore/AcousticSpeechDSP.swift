import Accelerate
import Foundation

// MARK: - Zero-Allocation Circular Pre-Roll Buffer

/// Pre-allocated circular buffer holding the most recent `capacity` Float32 PCM samples
/// along with the wall-clock timestamp of the most recently written sample.
public final class PreRollRingBuffer {
    public let capacity: Int
    public let sampleRate: Double
    private var storage: [Float]
    private var writeCursor: Int = 0
    private var filledCount: Int = 0
    private var latestEndMs: Int64 = 0

    public init(seconds: Double, sampleRate: Double = 16_000) {
        self.sampleRate = sampleRate
        self.capacity = max(1, Int((seconds * sampleRate).rounded()))
        self.storage = [Float](repeating: 0, count: self.capacity)
    }

    public var count: Int { filledCount }

    public func reset() {
        writeCursor = 0
        filledCount = 0
        latestEndMs = 0
    }

    public func append(_ samples: UnsafeBufferPointer<Float>, endWallMs: Int64) {
        guard !samples.isEmpty else { return }
        latestEndMs = endWallMs
        let n = samples.count
        if n >= capacity {
            let start = n - capacity
            storage.withUnsafeMutableBufferPointer { dst in
                for i in 0..<capacity {
                    dst[i] = samples[start + i]
                }
            }
            writeCursor = 0
            filledCount = capacity
            return
        }
        let firstPart = min(n, capacity - writeCursor)
        storage.withUnsafeMutableBufferPointer { dst in
            for i in 0..<firstPart {
                dst[writeCursor + i] = samples[i]
            }
            let remaining = n - firstPart
            if remaining > 0 {
                for i in 0..<remaining {
                    dst[i] = samples[firstPart + i]
                }
            }
        }
        writeCursor = (writeCursor + n) % capacity
        filledCount = min(capacity, filledCount + n)
    }

    public func append(_ samples: [Float], endWallMs: Int64) {
        samples.withUnsafeBufferPointer { append($0, endWallMs: endWallMs) }
    }

    /// Drains all buffered samples in chronological order along with the computed
    /// wall-clock start timestamp in milliseconds.
    public func drain() -> (samples: [Float], startWallMs: Int64) {
        guard filledCount > 0 else { return ([], latestEndMs) }
        var out = [Float](repeating: 0, count: filledCount)
        let startIdx = (writeCursor - filledCount + capacity) % capacity
        let firstPart = min(filledCount, capacity - startIdx)
        out.withUnsafeMutableBufferPointer { dst in
            for i in 0..<firstPart {
                dst[i] = storage[startIdx + i]
            }
            let remaining = filledCount - firstPart
            if remaining > 0 {
                for i in 0..<remaining {
                    dst[firstPart + i] = storage[i]
                }
            }
        }
        let durationMs = Int64((Double(filledCount) / sampleRate * 1000.0).rounded())
        let startMs = latestEndMs - durationMs
        reset()
        return (out, startMs)
    }
}

// MARK: - Stage 1 Low-Power Acoustic Speech Front-End (vDSP)

public struct AcousticFrameMetrics: Equatable, Sendable {
    public let rmsDBFS: Float
    public let noiseFloorDBFS: Float
    public let snrDB: Float
    /// Ratio of power in human speech band (300..3400 Hz) to total power above 80 Hz.
    public let speechBandRatio: Float
    /// Ratio of high-frequency hiss/transient power (4000..7800 Hz) to total power.
    public let highBandRatio: Float
    /// Wiener spectral flatness in [0, 1]. Pure noise -> ~0.7..1.0; voiced speech -> ~0.05..0.38.
    public let spectralFlatness: Float
    /// Short-term syllabic modulation index (0 = steady hum/fan, >0.15 = fluctuating speech).
    public let modulationIndex: Float
    /// 3-second rolling dynamic range (P90 - P10 dB). Near-field speech > 12 dB; distant mall/cafe babble ~ 4-10 dB.
    public let envelopeDynamicRangeDB: Float
    /// Local crest above recent 20th-percentile floor (rmsDBFS - P20_3s).
    public let localCrestDB: Float
    /// Combined Stage-1 speech likelihood in [0, 1].
    public let speechLikelihood: Float
    /// Whether this frame passes Stage-1 acoustic speech gating.
    public let isSpeechCandidate: Bool
    /// Whether this frame looks like non-speech noise (high energy but unvoiced/flat/steady/non-speech band).
    public let isNoiseLike: Bool
}

/// Low-power DSP front-end for 16 kHz mono Float32 frames (320 samples / 20 ms).
/// Filters out sub-80Hz wrist thumps/wind rumble, tracks ambient noise floor,
/// computes FFT band ratios, spectral flatness, and syllabic modulation.
public final class AcousticSpeechDSP {
    public static let canonicalSampleRate: Double = 16_000
    public static let frameSize: Int = 320 // 20 ms @ 16 kHz
    private static let fftSize: Int = 512
    private static let log2n: vDSP_Length = 9

    private var sensitivity: WatchSpeechSensitivity
    private let fftSetup: FFTSetup?
    private let hannWindow: [Float]

    // 2nd-order Butterworth high-pass filter @ 80 Hz, fs = 16 kHz (Direct Form II Transposed)
    private let hpB0: Float
    private let hpB1: Float
    private let hpB2: Float
    private let hpA1: Float
    private let hpA2: Float
    private var hpZ1: Float = 0
    private var hpZ2: Float = 0

    // Adaptive ambient noise floor & syllabic modulation history
    private var noiseFloorDB: Float = -62.0
    private var initializedFloor = false
    private var rmsHistory = [Float](repeating: 0, count: 24) // 480 ms window
    private var historyIndex = 0
    private var historyFilled = 0
    private var dbHistory = [Float](repeating: -70, count: 150) // 3.0 s window for near-field dynamic range
    private var dbHistoryIndex = 0
    private var dbHistoryFilled = 0

    // Reusable scratch buffers (zero per-frame heap allocation)
    private var filtered = [Float](repeating: 0, count: frameSize)
    private var padded = [Float](repeating: 0, count: fftSize)
    private var realBuf = [Float](repeating: 0, count: fftSize / 2)
    private var imagBuf = [Float](repeating: 0, count: fftSize / 2)
    private var magnitudes = [Float](repeating: 0, count: fftSize / 2)

    public init(sensitivity: WatchSpeechSensitivity = .standard) {
        self.sensitivity = sensitivity
        self.fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))

        var window = [Float](repeating: 0, count: Self.frameSize)
        vDSP_hann_window(&window, vDSP_Length(Self.frameSize), Int32(vDSP_HANN_NORM))
        self.hannWindow = window

        // Compute 2nd-order Butterworth HPF coefficients at fc = 80 Hz, fs = 16000 Hz
        let fc = 80.0
        let fs = Self.canonicalSampleRate
        let k = tan(.pi * fc / fs)
        let norm = 1.0 / (1.0 + sqrt(2.0) * k + k * k)
        self.hpB0 = Float(norm)
        self.hpB1 = Float(-2.0 * norm)
        self.hpB2 = Float(norm)
        self.hpA1 = Float(2.0 * (k * k - 1.0) * norm)
        self.hpA2 = Float((1.0 - sqrt(2.0) * k + k * k) * norm)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

    public func updateSensitivity(_ newSensitivity: WatchSpeechSensitivity) {
        sensitivity = newSensitivity
    }

    public func reset() {
        hpZ1 = 0
        hpZ2 = 0
        noiseFloorDB = -62.0
        initializedFloor = false
        rmsHistory = [Float](repeating: 0, count: rmsHistory.count)
        historyIndex = 0
        historyFilled = 0
        dbHistory = [Float](repeating: -70, count: dbHistory.count)
        dbHistoryIndex = 0
        dbHistoryFilled = 0
    }

    /// Processes exactly 320 samples (20 ms @ 16 kHz) and returns acoustic metrics.
    /// Also outputs the 80Hz-high-passed frame into `cleanedOut` if desired.
    public func analyze(frame: UnsafeBufferPointer<Float>) -> AcousticFrameMetrics {
        let count = min(frame.count, Self.frameSize)
        guard count > 0 else {
            return AcousticFrameMetrics(
                rmsDBFS: -96, noiseFloorDBFS: noiseFloorDB, snrDB: 0,
                speechBandRatio: 0, highBandRatio: 0, spectralFlatness: 1,
                modulationIndex: 0, envelopeDynamicRangeDB: 0, localCrestDB: 0,
                speechLikelihood: 0,
                isSpeechCandidate: false, isNoiseLike: false
            )
        }

        // 1. High-pass filter @ 80 Hz to remove wind / wrist-rub / DC drift
        var z1 = hpZ1
        var z2 = hpZ2
        for i in 0..<count {
            let x = frame[i]
            let y = hpB0 * x + z1
            z1 = hpB1 * x - hpA1 * y + z2
            z2 = hpB2 * x - hpA2 * y
            filtered[i] = y
        }
        if count < Self.frameSize {
            for i in count..<Self.frameSize { filtered[i] = 0 }
        }
        hpZ1 = z1
        hpZ2 = z2

        // 2. RMS in dBFS
        var rms: Float = 0
        vDSP_rmsqv(filtered, 1, &rms, vDSP_Length(Self.frameSize))
        let rmsDB = 20.0 * log10(max(rms, 1e-6))

        // Track short-term syllabic modulation (480 ms) & 3-second dynamic range (P90 - P10)
        rmsHistory[historyIndex] = rms
        historyIndex = (historyIndex + 1) % rmsHistory.count
        historyFilled = min(rmsHistory.count, historyFilled + 1)
        let modulation = computeModulation()

        dbHistory[dbHistoryIndex] = rmsDB
        dbHistoryIndex = (dbHistoryIndex + 1) % dbHistory.count
        dbHistoryFilled = min(dbHistory.count, dbHistoryFilled + 1)
        let (envelopeDynDB, localCrestDB) = computeEnvelopeStats(currentDB: rmsDB)

        // 3. Spectral features via 512-pt real FFT (bin resolution = 16000 / 512 = 31.25 Hz)
        let (speechRatio, highRatio, flatness) = computeSpectrumFeatures()

        // 4. Adaptive noise floor tracking
        if !initializedFloor {
            noiseFloorDB = min(-38.0, max(-72.0, rmsDB))
            initializedFloor = true
        }
        let snrDB = rmsDB - noiseFloorDB

        // Update noise floor quickly downward, very slowly upward during non-speech-like steady frames
        if rmsDB < noiseFloorDB {
            noiseFloorDB = noiseFloorDB * 0.88 + rmsDB * 0.12
        } else if snrDB < sensitivity.snrThresholdDB || flatness > 0.62 || speechRatio < 0.38 {
            // Track slow ambient rise (e.g. walking from quiet office into cafe)
            let riseRate: Float = flatness > 0.62 ? 0.018 : 0.008
            noiseFloorDB = min(-26.0, noiseFloorDB * (1.0 - riseRate) + rmsDB * riseRate)
        }
        noiseFloorDB = max(-76.0, min(-24.0, noiseFloorDB))

        // 5. Speech likelihood fusion
        let snrNorm = clamp01((snrDB - (sensitivity.snrThresholdDB - 2.0)) / 10.0)
        let bandNorm = clamp01((speechRatio - 0.35) / 0.40)
        let harmonicNorm = clamp01((0.68 - flatness) / 0.45)
        let highPenalty = clamp01(1.0 - max(0, highRatio - 0.30) * 2.2)
        // Stationary flat hum/fan with near-zero modulation gets penalized if flatness is moderate
        let modBonus: Float = modulation > 0.14 ? 1.0 : (flatness < 0.25 ? 0.92 : 0.72)

        let likelihood = clamp01(
            (snrNorm * 0.38 + bandNorm * 0.30 + harmonicNorm * 0.32) * highPenalty * modBonus
        )

        let aboveMinFloor = rmsDB >= sensitivity.minRMSdBFS
        let aboveSNR = snrDB >= sensitivity.snrThresholdDB
        let isSpeechCandidate = aboveMinFloor
            && aboveSNR
            && speechRatio >= 0.44
            && flatness <= 0.60
            && highRatio <= 0.45
            && likelihood >= 0.42

        let isNoiseLike = aboveMinFloor && aboveSNR && !isSpeechCandidate

        return AcousticFrameMetrics(
            rmsDBFS: rmsDB,
            noiseFloorDBFS: noiseFloorDB,
            snrDB: snrDB,
            speechBandRatio: speechRatio,
            highBandRatio: highRatio,
            spectralFlatness: flatness,
            modulationIndex: modulation,
            envelopeDynamicRangeDB: envelopeDynDB,
            localCrestDB: localCrestDB,
            speechLikelihood: likelihood,
            isSpeechCandidate: isSpeechCandidate,
            isNoiseLike: isNoiseLike
        )
    }

    private func computeEnvelopeStats(currentDB: Float) -> (dynamicRangeDB: Float, localCrestDB: Float) {
        guard dbHistoryFilled >= 15 else { return (16.0, max(0, currentDB - noiseFloorDB)) }
        let slice = Array(dbHistory[0..<dbHistoryFilled]).sorted()
        let n = slice.count
        let p10 = slice[min(n - 1, Int(Double(n) * 0.10))]
        let p20 = slice[min(n - 1, Int(Double(n) * 0.20))]
        let p90 = slice[min(n - 1, Int(Double(n) * 0.90))]
        return (max(0, p90 - p10), max(0, currentDB - p20))
    }

    public func analyze(frame: [Float]) -> AcousticFrameMetrics {
        frame.withUnsafeBufferPointer { analyze(frame: $0) }
    }

    private func computeModulation() -> Float {
        guard historyFilled >= 6 else { return 0.2 }
        var sum: Float = 0
        for i in 0..<historyFilled { sum += rmsHistory[i] }
        let mean = sum / Float(historyFilled)
        guard mean > 1e-5 else { return 0 }
        var variance: Float = 0
        for i in 0..<historyFilled {
            let d = rmsHistory[i] - mean
            variance += d * d
        }
        let std = sqrt(variance / Float(historyFilled))
        return min(2.0, std / mean)
    }

    private func computeSpectrumFeatures() -> (speechRatio: Float, highRatio: Float, flatness: Float) {
        guard let fftSetup else { return (0.5, 0, 0.5) }
        // Apply Hann window into zero-padded 512-sample buffer
        vDSP_vmul(filtered, 1, hannWindow, 1, &padded, 1, vDSP_Length(Self.frameSize))
        for i in Self.frameSize..<Self.fftSize { padded[i] = 0 }

        let half = Self.fftSize / 2
        realBuf.withUnsafeMutableBufferPointer { realPtr in
            imagBuf.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                padded.withUnsafeBufferPointer { padPtr in
                    padPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }

        // Bin frequency = bin * 31.25 Hz
        // 80 Hz -> bin 3, 300 Hz -> bin 10, 3400 Hz -> bin 109, 4000 Hz -> bin 128, 7800 Hz -> bin 250
        var totalPower: Float = 1e-12
        var speechPower: Float = 0
        var highPower: Float = 0
        var logSum: Double = 0
        var arithSum: Double = 0
        var flatnessBins = 0

        for bin in 3..<min(250, half) {
            let p = max(magnitudes[bin], 1e-12)
            totalPower += p
            if bin >= 10 && bin <= 109 {
                speechPower += p
                logSum += log(Double(p))
                arithSum += Double(p)
                flatnessBins += 1
            } else if bin >= 128 {
                highPower += p
            }
        }

        let speechRatio = speechPower / totalPower
        let highRatio = highPower / totalPower
        let flatness: Float
        if flatnessBins > 0 && arithSum > 1e-12 {
            let geomMean = exp(logSum / Double(flatnessBins))
            let arithMean = arithSum / Double(flatnessBins)
            flatness = clamp01(Float(geomMean / arithMean))
        } else {
            flatness = 1.0
        }
        return (speechRatio, highRatio, flatness)
    }

    private func clamp01(_ v: Float) -> Float {
        min(1, max(0, v))
    }
}
