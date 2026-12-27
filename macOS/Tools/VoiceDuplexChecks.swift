// Offline acoustic checks for the 24 kHz realtime and 16 kHz local split routes.
// Process generated microphone buffers, then pipe their actual PCM to DuplexGate.
import AVFoundation
import Foundation

@main enum VoiceDuplexChecks {
    static let rate = 24_000

    static func read(_ file: URL) throws -> [Float] {
        let wav = try AVAudioFile(forReading: file)
        precondition(wav.processingFormat.channelCount == 1 && wav.processingFormat.sampleRate == Double(rate))
        let b = AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: AVAudioFrameCount(wav.length))!
        try wav.read(into: b)
        return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }

    static func wire(_ value: Float) -> Int16 { Int16(clamping: Int((value * 32768).rounded())) }

    static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let far = try read(base.appendingPathComponent("route1_turn1_greeting.wav"))
        let near = try read(base.appendingPathComponent("route1_input_interrupt.wav"))
        precondition(near.count > 4 * rate && far.count > 7 * rate)
        var costs = [Double]()
        var passed = true

        func simulate(_ label: String, delay: Int, echo: Float, user: Float,
                      reflection: Float = 0, filtered: Bool = false, packet: Int = 480,
                      tail: Bool = false, backlog: Int = 0, voice: [Float]? = nil) {
            let processor = VoiceDuplexFilter(inputRate: 24_000, outputRate: 24_000, processing: false)
            var residual = 0.0, source = 0.0, dot = 0.0, reference = 0.0
            var lastInput: Float = 0
            let speech = voice ?? near
            let count = min(speech.count / packet, 4 * rate / packet)
            let end = tail ? (count - 16) * packet : far.count
            var output = Data()
            var firstVoice: Int?, firstHot: Int?
            if backlog > 0 {
                far.prefix(backlog).withUnsafeBufferPointer { processor.enqueue($0) }
            }
            for index in 0..<count {
                let from = index * packet, to = from + packet
                let playing = from < end
                if playing {
                    far[from + backlog ..< to + backlog].withUnsafeBufferPointer { processor.enqueue($0) }
                } else if from == end {
                    processor.finish()
                }
                var chunk = [Int16]()
                var expected = [Float]()
                var wantedEnergy = 0.0
                for i in from..<to {
                    let j = i - delay
                    let direct = j >= 0 && j < end ? far[j] : 0
                    let reflected = j >= 317 && j < end + 317 ? far[j - 317] : 0
                    let room = direct * echo + reflected * reflection
                    let microphone = filtered ? 0.52 * room + 0.48 * lastInput : room
                    lastInput = microphone
                    let wanted = user * speech[i]
                    expected.append(wanted)
                    chunk.append(wire(microphone + wanted))
                    wantedEnergy += Double(wanted * wanted)
                    reference += Double(microphone * microphone)
                }
                let start = DispatchTime.now().uptimeNanoseconds
                chunk.withUnsafeMutableBufferPointer { processor.process($0, playing: playing) }
                costs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                chunk.withUnsafeBytes { output.append(contentsOf: $0) }
                var level = 0.0
                for (original, sample) in zip(expected, chunk) {
                    let x = Double(sample) / 32768, y = Double(original)
                    source += y * y
                    dot += x * y
                    residual += (x - y) * (x - y)
                    level += x * x
                }
                if firstVoice == nil, wantedEnergy > Double(packet) * 0.014 * 0.014 { firstVoice = from }
                if firstHot == nil, level > Double(packet) * 0.014 * 0.014 { firstHot = from }
                if playing { processor.played(packet) }
            }
            let erle = 10 * log10((reference + 1e-8) / (residual + 1e-8))
            let retained = dot / max(1e-8, source)
            if user == 0 {
                print(label, String(format: "echo reduction %.1f dB", erle))
                passed = passed && erle > 18
            } else {
                let delay = max(0, (firstHot ?? rate) - (firstVoice ?? 0)) / 24
                print(label, String(format: "voice projection %.3f, onset loss %d ms", retained, delay))
                passed = passed && retained > 0.86 && delay < 100
            }
            // Printed only to a pipe. The test runner consumes this line without logging PCM.
            print("@PCM", label, packet, user > 0 ? 1 : 0, output.base64EncodedString(), separator: "\t")
        }
        for delay in [0, 727, 3_840, 7_417, 12_097] {
            simulate("pure echo \(delay)", delay: delay, echo: 0.5, user: 0)
        }
        simulate("opposite polarity + tail", delay: 2_337, echo: -0.31, user: 0, tail: true)
        simulate("1 s backlog + flush", delay: 6_720, echo: 0.52, user: 0, tail: true, backlog: rate)
        simulate("headphones", delay: 0, echo: 0, user: 0.40)
        simulate("double talk", delay: 3_840, echo: 0.34, user: 0.6)
        simulate("low voice + echo", delay: 3_840, echo: 0.48, user: 0.24)
        simulate("10 ms input", delay: 727, echo: 0.4, user: 0.56, packet: 240)
        simulate("100 ms input", delay: 727, echo: 0.4, user: 0.42, packet: 2400)
        simulate("filtered speaker", delay: 3_391, echo: 0.42, user: 0, filtered: true)
        simulate("short reflection", delay: 1_177, echo: 0.42, user: 0, reflection: 0.08)
        if CommandLine.arguments.count > 2 {
            let mandarin = try read(URL(fileURLWithPath: CommandLine.arguments[2]))
            simulate("Mandarin speech + echo", delay: 1_177, echo: 0.3, user: 1.0, voice: mandarin)
            simulate("Mandarin over headset", delay: 0, echo: 0, user: 1.0, voice: mandarin)
        }

        for size in [64, 120, 128, 149, 240, 480, 510, 760, 1_344, 2_400] {
            simulate("device callback \(size) samples", delay: 6_100, echo: 0.44, user: 0, packet: size)
        }
        for reflection: Float in [0.05, 0.07, 0.08, 0.10, 0.12, 0.15, 0.18] {
            simulate("filtered speaker + reflection \(reflection)", delay: 727, echo: 0.42, user: 0,
                     reflection: reflection, filtered: true)
        }

        let clean = near.prefix(480).map(wire)
        var input = clean
        let native = VoiceDuplexFilter(inputRate: 24_000, outputRate: 24_000, processing: true)
        input.withUnsafeMutableBufferPointer { native.process($0, playing: true) }
        passed = passed && input == clean
        let local = VoiceDuplexFilter(inputRate: 16_000, outputRate: 24_000, processing: false)
        input.withUnsafeMutableBufferPointer { local.process($0, playing: false) }
        passed = passed && input == clean
        input.withUnsafeMutableBufferPointer { local.process($0, playing: true) }
        passed = passed && input == clean
        // Independent microphone and output clocks, with the render stream
        // split at non-multiples of three to exercise fractional interpolation.
        for samples in [159, 320, 512, 1_600] {
            for lag in [0, 727, 3840, 12097] {
                for strength: Float in [0, 0.5] {
                    let filter = VoiceDuplexFilter(inputRate: 16_000, outputRate: 24_000, processing: false)
                    var source = 0.0, projected = 0.0, echo = 0.0, residual = 0.0
                    var scheduled = 0, rendered = 0
                    func value(_ signal: [Float], _ position: Int) -> Float {
                        guard position >= 0 else { return 0 }
                        let i = position / 2
                        return position % 2 == 0 ? signal[i] : (signal[i] + signal[i+1]) * 0.5
                    }
                    for start in stride(from: 0, to: 64_000 - samples, by: samples) {
                        let end = (start + samples) * 3 / 2
                        // Local TTS can render several seconds faster than wall time.
                        let target = end + 72_000
                        while scheduled < target {
                            let next = min(target, scheduled + 2_399)
                            far[scheduled..<next].withUnsafeBufferPointer { filter.enqueue($0) }
                            scheduled = next
                        }
                        var mic = [Int16]()
                        var wanted = [Float]()
                        for i in start..<start+samples {
                            let x = 0.42 * value(far, i*3 - lag*2)
                            let y = strength * value(near, i*3)
                            echo += Double(x*x)
                            source += Double(y*y)
                            wanted.append(y)
                            mic.append(wire(x+y))
                        }
                        mic.withUnsafeMutableBufferPointer { filter.process($0, playing: true) }
                        filter.played(end-rendered)
                        rendered = end
                        for (sample, user) in zip(mic, wanted) {
                            let v = Double(sample)/32768, y = Double(user)
                            projected += v*y
                            residual += (v-y)*(v-y)
                        }
                    }
                    let erle = 10 * log10((echo + 1e-8)/(residual + 1e-8))
                    let retained = projected/max(1e-8, source)
                    let ok = strength == 0 ? erle > 18 : retained > 0.86
                    print("local 16k", samples, lag, strength, String(format:"%.2f dB, projection %.3f", erle, retained), ok ? "OK" : "FAIL")
                    passed = passed && ok
                }
            }
        }
        let rapid = VoiceDuplexFilter(inputRate: 24_000, outputRate: 24_000, processing: false)
        for _ in 0..<24 {
            near.prefix(480).withUnsafeBufferPointer { rapid.enqueue($0) }
            rapid.finish()
            input = clean
            input.withUnsafeMutableBufferPointer { rapid.process($0, playing: false) }
            passed = passed && input.allSatisfy { $0 == 0 }
        }
        // An old queued reply must not suppress a later utterance after tail expiry.
        Thread.sleep(forTimeInterval: 0.37)
        input = clean
        input.withUnsafeMutableBufferPointer { rapid.process($0, playing: false) }
        passed = passed && input == clean
        let sorted = costs.sorted()
        print("DSP p95 ms", sorted[sorted.count * 95 / 100])
        let test = VoiceAudioEngine.selfCheck()
        print(test.details)
        guard passed && test.ok else {
            print("FAIL acoustic, hardware AEC, local ASR, rapid reset or offline engine check")
            exit(1)
        }
        print("PASS hardware AEC passthrough, local echo and speech, 24 fast flushes, expiry and offline engine")
    }
}
