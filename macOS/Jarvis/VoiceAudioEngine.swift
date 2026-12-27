import AVFoundation
import Accelerate
import AudioToolbox
import CoreAudio
import Foundation

/// Graph mutations and completion accounting share one serial queue. The tap never
/// waits for that queue (in particular while removeTap or engine.stop is running).
final class VoiceAudioEngine: @unchecked Sendable {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private struct Configuration {
        var inputRate, outputRate: Double
        var inputDevice, outputDevice: AudioDeviceID?
    }

    // AVAudioEngine shares one HAL unit between input and output. Selecting an
    // input-only device on it also reroutes playback (zero channels), and can
    // deadlock VoiceIO during disposal. Use an independent capture session for
    // split routes. Never change the system-wide input/output defaults.
    private final class SeparateInput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        private let receive: (AVAudioPCMBuffer) -> Void

        init(device: AudioDeviceID?, queue: DispatchQueue, receive: @escaping (AVAudioPCMBuffer) -> Void) throws {
            self.receive = receive
            super.init()
            var mic: AVCaptureDevice?
            if let device {
                var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                    mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
                var uid: Unmanaged<CFString>?
                var size = UInt32(MemoryLayout.size(ofValue: uid))
                if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr,
                   let uid { mic = AVCaptureDevice(uniqueID: uid.takeRetainedValue() as String) }
            } else {
                mic = AVCaptureDevice.default(for: .audio)
            }
            guard let mic else { throw Failure("No microphone") }
            let input = try AVCaptureDeviceInput(device: mic)
            guard session.canAddInput(input) else { throw Failure("Cannot open microphone") }
            session.addInput(input)
            guard session.canAddOutput(output) else { throw Failure("Cannot capture microphone") }
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: queue)
        }

        func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard let description = sample.formatDescription, sample.numSamples > 0 else { return }
            let format = AVAudioFormat(cmAudioFormatDescription: description)
            let frames = AVAudioFrameCount(sample.numSamples)
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            pcm.frameLength = frames
            if CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                           into: pcm.mutableAudioBufferList) == noErr {
                receive(pcm)
            }
        }
    }

    private final class Graph {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let render: AVAudioFormat
        let duplex: VoiceDuplexFilter
        var lastFlush = DispatchTime(uptimeNanoseconds: 0)
        var observer: NSObjectProtocol?
        var separate: SeparateInput?
        var tapped = false
        var pending = 0
        var generation: UInt64 = 0

        init(outputRate: Double, inputRate: Double = 24_000, processing: Bool = false) throws {
            duplex = VoiceDuplexFilter(inputRate: inputRate, outputRate: outputRate, processing: processing)
            guard let format = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 1)
            else { throw Failure("Invalid playback format") }
            render = format
            engine.attach(player)
        }

        func connect() {
            engine.connect(player, to: engine.mainMixerNode, format: render)
        }

        func flush() {
            generation &+= 1
            pending = 0
            duplex.finish()
            player.stop()
            player.reset()
            lastFlush = .now()
        }

        func close() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if tapped {
                if separate == nil { engine.inputNode.removeTap(onBus: 0) }
                player.removeTap(onBus: 0)
                tapped = false
            }
            separate?.output.setSampleBufferDelegate(nil, queue: nil)
            separate?.session.stopRunning()
            separate = nil
            flush()
            engine.stop()
        }
    }

    private let queue = DispatchQueue(label: "jarvis.voice.audio", qos: .userInitiated)
    private let key = DispatchSpecificKey<Bool>()
    private var graph: Graph?
    private var config: Configuration?
    private var muted = false
    private var recovery: DispatchWorkItem?

    init() { queue.setSpecific(key: key, value: true) }
    deinit { recovery?.cancel(); graph?.close() }

    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: key) == true { return try body() }
        return try queue.sync(execute: body)
    }

    private var capture: (@Sendable (Data, Float) -> Void)?
    private var playback: (@Sendable (Float) -> Void)?
    private var drained: (@Sendable () -> Void)?
    private var failure: (@Sendable (String) -> Void)?
    var onCapturePCM: (@Sendable (Data, Float) -> Void)? {
        get { sync { capture } } set { sync { capture = newValue } }
    }
    var onPlaybackLevel: (@Sendable (Float) -> Void)? {
        get { sync { playback } } set { sync { playback = newValue } }
    }
    var onPlaybackDrained: (@Sendable () -> Void)? {
        get { sync { drained } } set { sync { drained = newValue } }
    }
    var onError: (@Sendable (String) -> Void)? {
        get { sync { failure } } set { sync { failure = newValue } }
    }

    func start(inputRate: Double, outputRate: Double = 24_000,
               inputDevice: AudioDeviceID?, outputDevice: AudioDeviceID?) throws {
        try sync {
            guard (8_000...192_000).contains(inputRate), (8_000...192_000).contains(outputRate)
            else { throw Failure("Invalid voice sample rate") }
            stop()
            let settings = Configuration(inputRate: inputRate, outputRate: outputRate,
                                         inputDevice: inputDevice, outputDevice: outputDevice)
            try open(settings)
            config = settings
        }
    }

    func startAsync(inputRate: Double, outputRate: Double = 24_000,
                    inputDevice: AudioDeviceID?, outputDevice: AudioDeviceID?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                continuation.resume(with: Result {
                    try start(inputRate: inputRate, outputRate: outputRate,
                              inputDevice: inputDevice, outputDevice: outputDevice)
                })
            }
        }
    }

    // Keep UI cancellation and device controls responsive even when HAL is still opening a route.
    func stopAsync() { queue.async { [self] in stop() } }
    func muteAsync(_ muted: Bool) { queue.async { [self] in setMuted(muted) } }
    func flushAsync() { queue.async { [self] in flushPlayback() } }
    // Keep the configuration during brief Bluetooth profile changes. Stop
    // both directions before another device can become the system route.
    func suspendForRouteChange() {
        queue.async { [self] in
            recovery?.cancel()
            let wasPlaying = (graph?.pending ?? 0) > 0
            graph?.close()
            graph = nil
            if wasPlaying { playback?(0); drained?() }
        }
    }

    func reconfigureAsync(inputDevice: AudioDeviceID?, outputDevice: AudioDeviceID?) {
        queue.async { [self] in
            do { try reconfigureDevices(inputDevice: inputDevice, outputDevice: outputDevice) }
            catch { failure?(error.localizedDescription) }
        }
    }

    func setMuted(_ muted: Bool) { sync { self.muted = muted } }

    func stop() {
        sync {
            recovery?.cancel()
            recovery = nil
            config = nil
            graph?.close()
            graph = nil
        }
    }

    func reconfigureDevices(inputDevice: AudioDeviceID?, outputDevice: AudioDeviceID?) throws {
        try sync {
            guard var settings = config else { return }
            settings.inputDevice = inputDevice
            settings.outputDevice = outputDevice
            recovery?.cancel()
            let wasPlaying = (graph?.pending ?? 0) > 0
            graph?.close()
            graph = nil
            config = settings
            try open(settings)
            if wasPlaying { playback?(0); drained?() }
        }
    }

    private static func validDevice(_ device: AudioDeviceID?, scope: AudioObjectPropertyScope) -> AudioDeviceID? {
        guard let device, device != kAudioObjectUnknown, alive(device) else { return nil }
        var property = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return nil }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, storage) == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.contains { $0.mNumberChannels > 0 } ? device : nil
    }

    private static func select(_ device: AudioDeviceID?, on node: AVAudioIONode) throws {
        guard var id = device, id != kAudioObjectUnknown else { return }
        guard let unit = node.audioUnit else { throw Failure("Audio device unavailable") }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &id,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw Failure("Cannot select audio device (\(status))") }
    }

    private static func isSystemPair(_ settings: Configuration) -> Bool {
        func matches(_ selected: AudioDeviceID?, _ selector: AudioObjectPropertySelector) -> Bool {
            guard let selected else { return true }
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var current: AudioDeviceID = 0, size = UInt32(MemoryLayout<AudioDeviceID>.size)
            return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size,
                                              &current) == noErr && current == selected
        }
        return matches(settings.inputDevice, kAudioHardwarePropertyDefaultInputDevice)
            && matches(settings.outputDevice, kAudioHardwarePropertyDefaultOutputDevice)
    }

    private func open(_ settings: Configuration) throws {
        // VoiceIO supports the system pair (even across different devices)
        // or a single explicitly selected duplex device. Keep the requested
        // IDs so any subsequent default change rebinds the original route.
        if settings.inputDevice != settings.outputDevice && !Self.isSystemPair(settings) {
            return try openGraph(settings, processing: false)
        }
        do { return try openGraph(settings, processing: true) }
        catch {
            // Switching to Bluetooth HFP can briefly publish a route with a zero sample rate.
            Thread.sleep(forTimeInterval: 0.2)
            do { return try openGraph(settings, processing: true) }
            catch { try openGraph(settings, processing: false) }
        }
    }

    private func openGraph(_ settings: Configuration, processing: Bool) throws {
        // Missing explicit IDs must never be silently converted to "follow system".
        guard Self.validDevice(settings.inputDevice, scope: kAudioDevicePropertyScopeInput) == settings.inputDevice,
              Self.validDevice(settings.outputDevice, scope: kAudioDevicePropertyScopeOutput) == settings.outputDevice else {
            throw Failure("Selected audio device unavailable")
        }
        let next = try Graph(outputRate: settings.outputRate, inputRate: settings.inputRate, processing: processing)
        let engine = next.engine
        let sharedDefaults = processing && settings.inputDevice != settings.outputDevice
        if sharedDefaults && !Self.isSystemPair(settings) { throw Failure("Audio route changed") }
        do {
            if processing {
                let input = engine.inputNode, output = engine.outputNode
                try input.setVoiceProcessingEnabled(true)
                try output.setVoiceProcessingEnabled(true)
                if !sharedDefaults {
                    try Self.select(settings.inputDevice, on: input)
                    try Self.select(settings.outputDevice, on: output)
                }
                let format = input.outputFormat(forBus: 0)
                let destination = output.outputFormat(forBus: 0)
                guard format.channelCount > 0, format.sampleRate > 0,
                      destination.channelCount > 0, destination.sampleRate > 0,
                      input.isVoiceProcessingEnabled, output.isVoiceProcessingEnabled
                else { throw Failure("Voice processing route is not ready") }
                input.volume = 0
                input.isVoiceProcessingAGCEnabled = true
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    .init(enableAdvancedDucking: true, duckingLevel: .mid)
                let converter = try Self.converter(from: format, rate: settings.inputRate)
                next.connect()
                input.installTap(onBus: 0, bufferSize: UInt32(format.sampleRate / 50), format: format) {
                    [weak self, weak next] buffer, _ in
                    guard let copy = Self.copyBuffer(buffer) else { return }
                    self?.queue.async { [weak self, weak next] in
                        guard let self, let next, self.graph === next, !self.muted else { return }
                        self.forward(copy, using: converter, on: next)
                    }
                }
            } else {
                let output = engine.outputNode
                try Self.select(settings.outputDevice, on: output)
                let destination = output.outputFormat(forBus: 0)
                guard destination.channelCount > 0, destination.sampleRate > 0 else { throw Failure("No speaker output") }
                var converter: AVAudioConverter?
                next.separate = try SeparateInput(device: settings.inputDevice, queue: queue) { [weak self, weak next] pcm in
                    guard let self, let next, self.graph === next, !self.muted else { return }
                    do {
                        if converter?.inputFormat != pcm.format {
                            converter = try Self.converter(from: pcm.format, rate: settings.inputRate)
                        }
                        if let converter { self.forward(pcm, using: converter, on: next) }
                    } catch { self.failure?(error.localizedDescription) }
                }
                next.connect()
            }
            next.player.installTap(onBus: 0, bufferSize: UInt32(settings.outputRate / 50), format: nil) {
                [weak self, weak next] buffer, _ in
                guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
                let tapped = DispatchTime.now()
                let level = Self.rms(samples, count: Int(buffer.frameLength))
                self?.queue.async { [weak self, weak next] in
                    guard let self, let next, self.graph === next, tapped > next.lastFlush, next.pending > 0 else { return }
                    self.playback?(level)
                }
            }
            next.tapped = true
            engine.prepare()
            try engine.start()
            if sharedDefaults && !Self.isSystemPair(settings) { throw Failure("Audio route changed") }
            next.player.play()
            if let session = next.separate?.session {
                session.startRunning()
                guard session.isRunning else { throw Failure("Microphone failed to start") }
            }
            graph = next
            next.observer = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self, weak next] _ in
                self?.queue.async { [weak self, weak next] in
                    guard let self, let next, self.graph === next else { return }
                    self.recover(after: next)
                }
            }
        } catch {
            next.close()
            throw error
        }
    }

    private func forward(_ pcm: AVAudioPCMBuffer, using converter: AVAudioConverter, on graph: Graph) {
        do {
            let (data, level) = try Self.convert(pcm, using: converter, duplex: graph.duplex, playing: graph.pending > 0)
            guard !data.isEmpty else { return }
            capture?(data, level)
        } catch { failure?(error.localizedDescription) }
    }

    // Rebuild the converter and both taps after a hardware format change. A
    // disconnected explicit device must not fall back to the system route.
    private func recover(after old: Graph) {
        recovery?.cancel()
        let work = DispatchWorkItem { [weak self, weak old] in
            guard let self, let old, self.graph === old, let settings = self.config else { return }
            let wasPlaying = old.pending > 0
            old.close()
            self.graph = nil
            do {
                try self.open(settings)
                if wasPlaying { self.playback?(0); self.drained?() }
            } catch { self.failure?(error.localizedDescription) }
        }
        recovery = work
        queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    private static func alive(_ id: AudioDeviceID?) -> Bool {
        guard let id else { return true }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    func enqueuePlayback(pcm24kMono16 data: Data) {
        queue.async { [weak self] in
            guard let self, let graph = self.graph, !data.isEmpty else { return }
            do { try self.schedule(data, on: graph) }
            catch { self.failure?(error.localizedDescription) }
        }
    }

    private func schedule(_ data: Data, on current: Graph) throws {
        let buffer = try Self.decode(data, format: current.render)
        let generation = current.generation
        let count = Int(buffer.frameLength)
        if let samples = buffer.floatChannelData?[0] { current.duplex.enqueue(.init(start: samples, count: count)) }
        current.pending += 1
        current.player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self, weak current] _ in
            self?.queue.async { [weak self, weak current] in
                guard let self, let current, self.graph === current,
                      current.generation == generation, current.pending > 0 else { return }
                current.pending -= 1
                current.duplex.played(count)
                if current.pending == 0 { self.playback?(0); self.drained?() }
            }
        }
    }

    func flushPlayback() {
        sync {
            guard let graph else { return }
            graph.flush()
            if graph.engine.isRunning { graph.player.play() }
            playback?(0)
        }
    }

    private static func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { return nil }
        copy.frameLength = buffer.frameLength
        let src = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in src.indices {
            guard let from = src[i].mData, let to = dst[i].mData,
                  src[i].mDataByteSize <= dst[i].mDataByteSize else { return nil }
            memcpy(to, from, Int(src[i].mDataByteSize))
        }
        return copy
    }

    private static func converter(from format: AVAudioFormat, rate: Double) throws -> AVAudioConverter {
        guard let wire = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                       channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: wire)
        else { throw Failure("Unsupported microphone format") }
        // VoiceProcessing can expose a three-channel microphone with silent auxiliary channels.
        converter.channelMap = [0]
        return converter
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter,
                                duplex: VoiceDuplexFilter? = nil, playing: Bool = false) throws -> (Data, Float) {
        let format = converter.outputFormat
        let frames = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames) + 64),
              let samples = out.int16ChannelData?[0] else { throw Failure("Capture allocation failed") }
        var sent = false, error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            if sent { state.pointee = .noDataNow; return nil }
            sent = true
            state.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard status != .error else { throw Failure("Capture conversion failed") }
        let count = Int(out.frameLength)
        duplex?.process(.init(start: samples, count: count), playing: playing)
        var sum: Float = 0
        for i in 0..<count {
            let sample = Float(samples[i]) / 32768
            sum += sample * sample
        }
        return (Data(bytes: samples, count: count * 2), sqrt(sum / Float(max(1, count))))
    }

    private static func rms(_ samples: UnsafePointer<Float>, count: Int) -> Float {
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        return min(1, sqrt(sum / Float(max(count, 1))))
    }

    private static func decode(_ data: Data, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard !data.isEmpty, data.count.isMultiple(of: 2), let count = UInt32(exactly: data.count / 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let samples = buffer.floatChannelData?[0] else { throw Failure("Invalid mono PCM16 buffer") }
        buffer.frameLength = count
        data.withUnsafeBytes { bytes in
            for i in 0..<Int(count) {
                let value = bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)
                samples[i] = Float(Int16(littleEndian: value)) / 32768
            }
        }
        return buffer
    }

    static func selfCheck() -> (ok: Bool, details: String) {
        do {
            let audio = VoiceAudioEngine()
            let graph = try Graph(outputRate: 24_000)
            graph.connect()
            try graph.engine.enableManualRenderingMode(.offline, format: graph.render, maximumFrameCount: 4096)
            guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_3_0_A) else { throw Failure("Test layout unavailable") }
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: layout)
            guard let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
                  let channels = source.floatChannelData else { throw Failure("Test format unavailable") }
            source.frameLength = 4096
            for i in 0..<4096 {
                channels[0][i] = 0.5 * sin(2 * Float.pi * 440 * Float(i) / 48_000)
                channels[1][i] = 0
                channels[2][i] = -channels[0][i]
            }
            var details: [String] = []
            for rate in [16_000.0, 24_000.0] {
                let (data, level) = try convert(source, using: converter(from: format, rate: rate))
                let decoded = try decode(data, format: graph.render)
                guard abs(Int(decoded.frameLength) - Int(rate * 4096 / 48000)) < 64,
                      abs(level - 0.35355) < 0.01, let samples = decoded.floatChannelData?[0],
                      abs(level - rms(samples, count: Int(decoded.frameLength))) < 0.001
                else { throw Failure("Invalid converted samples at \(rate) Hz, RMS \(level)") }
                details.append("\(Int(rate)) Hz \(decoded.frameLength) frames RMS \(level)")
                try audio.sync { try audio.schedule(data, on: graph) }
            }
            guard graph.pending == 2 else { throw Failure("Playback scheduling failed") }
            graph.flush()
            guard graph.pending == 0, graph.generation == 1 else { throw Failure("Playback reset failed") }
            return (true, details.joined(separator: ", ") + ", queue reset, microphone unopened")
        } catch { return (false, error.localizedDescription) }
    }
}

/// The separate AVCaptureSession has no VoiceProcessing echo canceller. A user
/// speaking over a reply must still reach WebRTC or the local recognizer. Match
/// the mono render PCM to the microphone clock. Only *output* is retained.
/// All calls run on the graph's serial queue, never on the hardware tap.
final class VoiceDuplexFilter {
    private let enabled: Bool
    private let local: Bool
    private let window, packet, tail: Int   // capture-clock frames
    private static let lead = 4_800         // render clock: 200 ms at 24 kHz
    private var renderPhase = 0
    private var previous: Float = 0
    private var ahead = [Float]()
    private var reference = [Float]()
    private var scheduled = 0
    private var tailRemaining = 0
    private var expiry: DispatchTime?
    private var samplesAdded = 0
    private var expected: Int?
    private var lastGain: Float = 0
    private var squares = [Float]()
    private var dots = [Float]()
    private var powers = [Float]()
    private var scores = [Float]()

    init(inputRate: Double, outputRate: Double, processing: Bool) {
        local = inputRate == 16_000
        enabled = !processing && (local || inputRate == 24_000) && outputRate == 24_000
        let rate = local ? 16_000 : 24_000
        window = rate * 3 / 4
        packet = rate / 50
        tail = rate * 35 / 100
        if enabled {
            reference.reserveCapacity(window)
            squares = [Float](repeating: 0, count: window)
            dots = squares
            powers = squares
            scores = squares
        }
    }

    private func expireIfNeeded() {
        if let expiry, expiry <= .now() || tailRemaining <= 0 {
            reference.removeAll(keepingCapacity: true)
            samplesAdded = 0
            expected = nil
            self.expiry = nil
        }
    }

    private func appendRender(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        if !local { appendReference(samples); return }
        // 24 kHz speaker -> 16 kHz microphone. Positions are 0, 1.5, 3, 4.5...
        // Carry the interpolation phase across arbitrary render packet sizes.
        var converted = [Float]()
        converted.reserveCapacity(samples.count * 2 / 3 + 1)
        for sample in samples {
            switch renderPhase {
            case 0: converted.append(sample)
            case 1: previous = sample
            default: converted.append((previous + sample) * 0.5)
            }
            renderPhase = (renderPhase + 1) % 3
        }
        converted.withUnsafeBufferPointer { appendReference($0) }
    }

    private func appendReference(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        if reference.isEmpty { reference.append(contentsOf: repeatElement(0, count: packet)) }
        let recent = samples.suffix(window)
        let overflow = reference.count + recent.count - window
        if overflow > 0 { reference.removeFirst(overflow) }
        reference.append(contentsOf: recent)
        samplesAdded += samples.count
    }

    func enqueue(_ samples: UnsafeBufferPointer<Float>) {
        guard enabled, !samples.isEmpty else { return }
        expireIfNeeded()
        expiry = nil
        // Packets can arrive in a burst. Keep the search window at the playback
        // cursor so a queued sentence cannot displace the audible one.
        let early = min(samples.count, max(0, Self.lead - scheduled))
        appendRender(.init(rebasing: samples.prefix(early)))
        // Local synthesis can enqueue a whole sentence at once. Keep a bounded
        // render backlog (under 3 MiB) rather than dropping it after two seconds.
        let limit = (local ? 30 : 2) * 24_000
        ahead.append(contentsOf: samples.dropFirst(early).prefix(limit - ahead.count))
        scheduled += samples.count
    }

    func played(_ count: Int) {
        guard enabled else { return }
        let ready = min(ahead.count, count)
        if ready > 0 {
            ahead.withUnsafeBufferPointer { appendRender(.init(rebasing: $0.prefix(ready))) }
            ahead.removeFirst(ready)
        }
        scheduled = max(0, scheduled - count)
        if scheduled == 0 { finish() }
    }

    /// Do not match against the whole unsounded queue after a flush. A small
    /// amount may already be in the device or on its way back through the room.
    func finish() {
        guard enabled else { return }
        if scheduled > 0 {
            let unused = max(0, min(Self.lead, scheduled) - 2_400)
            let drop = min(reference.count, local ? unused * 2 / 3 : unused)
            reference.removeLast(drop)
            samplesAdded -= drop
        }
        ahead.removeAll(keepingCapacity: true)
        renderPhase = 0
        previous = 0
        scheduled = 0
        tailRemaining = tail
        expiry = .now() + .milliseconds(350)
    }

    /// Estimate a second path up to 80 ms behind the locked direct sound.
    /// Only its power orthogonal to the first path counts as additional echo.
    /// Reuses the main search buffers once their winning delay has been read.
    private func reflectedPower(_ mic: [Float], frames: vDSP_Length, direct: Int, residual: Float) -> Float {
        let start = max(0, direct - 4 * packet)
        let paths = vDSP_Length(direct - start)
        guard paths > 0 else { return 0 }
        reference.withUnsafeBufferPointer { source in
            vDSP_conv(source.baseAddress! + start, 1, mic, 1, &dots, 1, paths, frames)
        }
        vDSP_vsq(dots, 1, &scores, 1, paths)
        powers.withUnsafeBufferPointer { p in
            vDSP_vdiv(p.baseAddress! + start, 1, scores, 1, &scores, 1, paths)
        }
        var score: Float = 0
        var shift: vDSP_Length = 0
        vDSP_maxvi(scores, 1, &score, &shift, paths)
        guard score > residual * 0.32 else { return 0 }
        var covariance: Float = 0
        let second = start + Int(shift)
        reference.withUnsafeBufferPointer { source in
            vDSP_dotpr(source.baseAddress! + direct, 1, source.baseAddress! + second, 1, &covariance, frames)
        }
        let overlap = covariance * covariance / (powers[direct] * powers[second])
        return min(residual, score / max(0.1, 1 - overlap))
    }

    func process(_ samples: UnsafeMutableBufferPointer<Int16>, playing: Bool) {
        guard enabled, !samples.isEmpty else { return }
        expireIfNeeded()
        guard !reference.isEmpty else { return }
        if !playing { tailRemaining -= samples.count }
        let packets = (samples.count + packet - 1) / packet
        let length = (samples.count + packets - 1) / packets
        let frames = vDSP_Length(reference.count)
        vDSP_vsq(reference, 1, &squares, 1, frames)
        var mic = [Float](repeating: 0, count: length)
        for offset in stride(from: 0, to: samples.count, by: length) {
            let count = min(length, samples.count - offset)
            let prediction = expected
            expected = prediction.map { $0 + count }
            guard count >= 48, reference.count >= count else { continue }
            let n = vDSP_Length(count)
            let input = samples.baseAddress! + offset
            vDSP_vflt16(input, 1, &mic, 1, n)
            var scale = Float(1.0 / 32768.0)
            vDSP_vsmul(mic, 1, &scale, &mic, 1, n)
            var energy: Float = 0
            vDSP_svesq(mic, 1, &energy, n)
            guard energy > Float(count) * 0.000001 else { continue }

            // Positive filter stride gives cross-correlation. Normalize by
            // each candidate's power so device volume and polarity may differ.
            let shifts = frames - n + 1
            vDSP_conv(reference, 1, mic, 1, &dots, 1, shifts, n)
            vDSP_vswsum(squares, 1, &powers, 1, shifts, n)
            var floor = energy / 4
            vDSP_vthr(powers, 1, &floor, &powers, 1, shifts)
            vDSP_vsq(dots, 1, &scores, 1, shifts)
            vDSP_vdiv(powers, 1, scores, 1, &scores, 1, shifts)
            var score: Float = 0
            var shift: vDSP_Length = 0
            vDSP_maxvi(scores, 1, &score, &shift, shifts)
            // A reflected copy may win a single packet by a narrow margin.
            // Prefer the established speaker path to an unrelated vowel.
            if let prediction, count > packet / 2 {
                let aligned = prediction - (samplesAdded - reference.count)
                let a = max(0, aligned - 3)
                let b = min(Int(shifts), aligned + 4)
                if a < b {
                    var previous = a
                    for i in a..<b where scores[i] > scores[previous] { previous = i }
                    if scores[previous] >= 0.65 * energy, scores[previous] >= 0.85 * score,
                       dots[previous] * lastGain < 0 {
                        shift = vDSP_Length(previous)
                        score = scores[previous]
                    }
                }
            }
            // In local double-talk, a newly arriving voice can be louder
            // than the direct echo. Keep subtracting only if the delay,
            // polarity and gain still match the previously established path.
            if local, let prediction, count > packet / 2, score < 0.52 * energy {
                let aligned = prediction - (samplesAdded - reference.count)
                if aligned >= 0, aligned < Int(shifts), scores[aligned] >= 0.08 * energy {
                    let direct = -dots[aligned] / powers[aligned]
                    if abs(direct - lastGain) < abs(lastGain) * 0.35 {
                        shift = vDSP_Length(aligned)
                        score = scores[aligned]
                    }
                }
            }
            let fraction = score / energy
            let strong = fraction > (count < packet / 2 ? 0.68 : 0.52)
            guard strong || (local && fraction >= 0.08) else { continue }
            let index = Int(shift)
            let position = samplesAdded - reference.count + index
            var gain = -dots[index] / powers[index]
            guard gain.isFinite else { continue }
            let aligned = prediction.map { abs(position - $0) <= 5 } == true
            let consistent = aligned && gain * lastGain > 0
            let stable = consistent && abs(gain - lastGain) < abs(lastGain) * 0.35
            guard strong || stable else { continue }
            // Similar vowels can have high correlation for a single packet.
            // Require a stable delay for weaker matches, and a stable polarity
            // and gain to subtract echo during double-talk.
            if fraction > (count <= packet / 2 ? 0.90 : 0.80) || (strong && consistent) {
                expected = position + count
                lastGain = gain
            }
            guard fraction > 0.967 || aligned else { continue }
            reference.withUnsafeBufferPointer { source in
                vDSP_vsma(source.baseAddress! + index, 1, &gain, mic, 1, &mic, 1, n)
            }
            // Silence echo-only frames. Preserve simultaneous speech at its
            // original timestamp. If the gain is uncertain, leave it untouched.
            var remaining: Float = 0
            vDSP_svesq(mic, 1, &remaining, n)
            if aligned, remaining > energy * 0.05, remaining < energy * 0.42 {
                remaining -= reflectedPower(mic, frames: n, direct: index, residual: remaining)
            }
            if remaining <= max(energy * 0.08, Float(count) * 0.000025) {
                input.update(repeating: 0, count: count)
            } else if stable {
                scale = 32768
                vDSP_vsmul(mic, 1, &scale, &mic, 1, n)
                vDSP_vfixr16(mic, 1, input, 1, n)
            }
        }
    }
}
