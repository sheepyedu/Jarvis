import AVFoundation
import Foundation
import WatchKit

// MARK: - Uploaded Clip Metadata for Watch UI

public struct WatchStoredClip: Identifiable, Equatable, Sendable {
    public let id: String
    public let audioURL: URL
    public let startedAt: Date
    public let durationSec: Double
    public let monitoredSec: Double
    public let isUploadedToCloud: Bool
    public let isUploadingToCloud: Bool
    public let isLocalPending: Bool

    public var savedPercent: Int {
        guard monitoredSec > 1 else { return 0 }
        return Int((max(0, min(1, 1.0 - durationSec / monitoredSec)) * 100.0).rounded())
    }
}

// MARK: - Anti-Interruption Watch Audio Recorder

/// Continuous background speech recorder for Apple Watch engineered to replace Just Press Record.
///
/// Key anti-interruption guarantees:
/// 1. Locks audio input to the Apple Watch built-in microphone (`.record` without `.allowBluetoothHFP`),
///    so AirPods connecting/disconnecting on iPhone/Mac/Watch never hijack or break recording.
/// 2. Calls `setPrefersNoInterruptionsFromSystemAlerts(true)` (watchOS 7.3+) to suppress notification
///    and system alert interruptions.
/// 3. Runs with `UIBackgroundModes = [audio]` so wrist-down, screen-off, and switching to other watch apps
///    never pause capture.
/// 4. Survives mandatory OS interruptions (phone calls, Siri, alarms, `mediaserverd` resets) and any
///    unexpected audio route/format changes by atomically sealing the current speech clip and
///    automatically rebuilding & resuming capture with exponential backoff.
public final class WatchAudioRecorder: NSObject {
    public enum RecorderError: Error, LocalizedError {
        case microphoneDenied
        case sessionActivationFailed(String)
        case engineStartFailed(String)

        public var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return "Microphone permission denied"
            case .sessionActivationFailed(let detail):
                return "Audio session failed: \(detail)"
            case .engineStartFailed(let detail):
                return "Audio engine failed: \(detail)"
            }
        }
    }

    private let processingQueue = DispatchQueue(label: "local.jarvis.watch.audio-pipeline", qos: .userInitiated)
    private let fileManager = FileManager.default
    private let stagingDirectory: URL
    private let pendingUploadDirectory: URL
    private let containerID: String
    private let uploadQueue = DispatchQueue(label: "local.jarvis.watch.upload", qos: .utility)
    private var requestedStart: UUID?

    private var audioEngine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let canonicalFormat: AVAudioFormat
    private let speechGate: SpeechGateEngine
    private let soundClassifier: SoundAnalysisSpeechClassifier

    private var observers: [NSObjectProtocol] = []
    private var recoveryTimer: DispatchSourceTimer?
    private var recoveryAttempt = 0
    private var wantsRecording = false
    private var engineRunning = false

    public var onSnapshot: ((SpeechGateSnapshot) -> Void)?
    public var onClipPublished: ((WatchStoredClip) -> Void)?
    public var onError: ((String) -> Void)?

    public init(config: WatchRecorderConfig = WatchRecorderConfig()) {
        self.containerID = config.containerID
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let base = support.appendingPathComponent("JarvisWatch", isDirectory: true)
        self.stagingDirectory = base.appendingPathComponent("Staging", isDirectory: true)
        self.pendingUploadDirectory = base.appendingPathComponent("PendingUpload", isDirectory: true)
        self.canonicalFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AcousticSpeechDSP.canonicalSampleRate,
            channels: 1,
            interleaved: false
        )!
        self.soundClassifier = SoundAnalysisSpeechClassifier(sampleRate: AcousticSpeechDSP.canonicalSampleRate)
        self.speechGate = SpeechGateEngine(
            config: config,
            stagingDirectory: stagingDirectory,
            classifier: soundClassifier
        )
        super.init()

        try? fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: pendingUploadDirectory, withIntermediateDirectories: true)

        speechGate.onSnapshotChanged = { [weak self] snap in
            self?.onSnapshot?(snap)
        }
        speechGate.onClipFinalized = { [weak self] finalized in
            self?.uploadQueue.async { [weak self] in self?.publishClipToContainer(finalized) }
        }
        speechGate.onWriteFailure = { [weak self] in self?.reportWriteFailure() }
        installSystemObservers()
        uploadQueue.async { [weak self] in self?.recoverOrphanedStagingFiles() }
        flushPendingUploads()
    }

    deinit {
        cancelRecoveryTimer()
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func updateConfig(_ config: WatchRecorderConfig) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.speechGate.updateConfig(config)
        }
    }

    public func requestPermissionAndStart(completion: @escaping (Result<Void, Error>) -> Void) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            let token = UUID()
            self.requestedStart = token
            AVAudioApplication.requestRecordPermission { [weak self] granted in
                guard let self else { return }
                self.processingQueue.async {
                    guard self.requestedStart == token else { return }
                    self.requestedStart = nil
                    guard granted else {
                        completion(.failure(RecorderError.microphoneDenied))
                        return
                    }
                    do {
                        try self.startInternal()
                        completion(.success(()))
                    } catch {
                        // A failed start must not resume by itself on a later route change.
                        self.wantsRecording = false
                        self.cancelRecoveryTimer()
                        self.teardownEngine()
                        self.speechGate.stopSession()
                        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    public func stop(completion: (() -> Void)? = nil) {
        processingQueue.async { [weak self] in
            guard let self else {
                completion?()
                return
            }
            self.requestedStart = nil
            self.wantsRecording = false
            self.cancelRecoveryTimer()
            self.teardownEngine()
            self.speechGate.stopSession()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.flushPendingUploads()
            completion?()
        }
    }

    public func flushPendingUploads() {
        uploadQueue.async { [weak self] in
            self?.flushPendingUploadsLocked()
        }
    }

    public func loadRecentClips(_ completion: @escaping ([WatchStoredClip]) -> Void) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            completion(Array(self.listStoredClips().prefix(30)))
        }
    }

    private func listStoredClips() -> [WatchStoredClip] {
        var results: [WatchStoredClip] = []
        let resolution = WatchContainerResolver.resolve(containerID: containerID, fileManager: fileManager)
        let cloudRecordings = WatchSyncContract.recordingsURL(in: resolution.documentsURL)

        // 1. Local pending uploads not yet moved to iCloud
        if let pendingFiles = try? fileManager.contentsOfDirectory(
            at: pendingUploadDirectory,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for url in pendingFiles where url.pathExtension.lowercased() == "m4a" {
                results.append(makeStoredClip(for: url, isLocalPending: true, isUbiquitousContainer: false))
            }
        }

        // 2. Clips inside the iCloud Drive container (`Recordings/YYYY-MM-DD/*.m4a`)
        let legacy = WatchSyncContract.recordingsURL(in: WatchContainerResolver.offlineDocuments())
        for directory in Set([cloudRecordings, legacy]) {
            if let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .creationDateKey,
                    .ubiquitousItemIsUploadedKey,
                    .ubiquitousItemIsUploadingKey,
                ],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator where url.pathExtension.lowercased() == "m4a" {
                    results.append(
                        makeStoredClip(
                            for: url,
                            isLocalPending: directory == legacy,
                            isUbiquitousContainer: directory != legacy && resolution.isUbiquitous
                        )
                    )
                }
            }
        }
        return results.sorted { $0.startedAt > $1.startedAt }
    }

    // MARK: - Core Session & Engine Lifecycle

    private func startInternal() throws {
        wantsRecording = true
        recoveryAttempt = 0
        cancelRecoveryTimer()
        try configureAndActivateSession()
        speechGate.startSession()
        try startAudioEngine()
    }

    private func configureAndActivateSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            // Deliberately use `.record` with empty options (NO `.allowBluetoothHFP`):
            // locks input to the Apple Watch built-in mic so AirPods switching between
            // iPhone / Mac / Watch never hijacks or breaks our capture route!
            try session.setCategory(.record, mode: .default, options: [])
            // Suppress system alert & notification chimes from interrupting capture (watchOS 7.3+).
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            // watchOS fixes hardware sample rate natively; our AVAudioConverter resamples to 16 kHz mono.
            try session.setActive(true, options: [])
        } catch {
            throw RecorderError.sessionActivationFailed(error.localizedDescription)
        }
    }

    private func startAudioEngine() throws {
        teardownEngine()
        let engine = AVAudioEngine()
        audioEngine = engine
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw RecorderError.engineStartFailed("Invalid hardware input format")
        }

        guard let conv = AVAudioConverter(from: hwFormat, to: canonicalFormat) else {
            throw RecorderError.engineStartFailed("Unsupported microphone format")
        }
        converter = conv

        let bufferFrames = AVAudioFrameCount(max(256, Int((hwFormat.sampleRate * 0.04).rounded())))
        inputNode.installTap(onBus: 0, bufferSize: bufferFrames, format: hwFormat) { [weak self, weak engine] buffer, _ in
            guard let self else { return }
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
            guard let mono16k = self.convertToCanonical16k(buffer: buffer, converter: conv) else { return }
            self.processingQueue.async { [weak self, weak engine] in
                guard let self, self.engineRunning, self.audioEngine === engine else { return }
                self.speechGate.process(samples: mono16k, endWallMs: nowMs)
            }
        }

        engine.prepare()
        do {
            try engine.start()
            engineRunning = true
        } catch {
            teardownEngine()
            throw RecorderError.engineStartFailed(error.localizedDescription)
        }
    }

    private func teardownEngine() {
        if engineRunning || audioEngine.isRunning {
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.stop()
        } else {
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        audioEngine.reset()
        converter = nil
        engineRunning = false
    }

    private func convertToCanonical16k(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter?
    ) -> [Float]? {
        let frameLen = Int(buffer.frameLength)
        guard frameLen > 0 else { return nil }

        // Fast path: already 16 kHz mono Float32
        if buffer.format.sampleRate == canonicalFormat.sampleRate,
           buffer.format.channelCount == 1,
           buffer.format.commonFormat == .pcmFormatFloat32,
           let ch = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: ch, count: frameLen))
        }

        guard let converter else { return nil }
        let ratio = canonicalFormat.sampleRate / buffer.format.sampleRate
        let outCapacity = AVAudioFrameCount(max(64, Int(ceil(Double(frameLen) * ratio)) + 32))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: outCapacity) else {
            return nil
        }

        var consumed = false
        var convError: NSError?
        let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, outBuffer.frameLength > 0, let outCh = outBuffer.floatChannelData?[0] else {
            return nil
        }
        return Array(UnsafeBufferPointer(start: outCh, count: Int(outBuffer.frameLength)))
    }

    // MARK: - Anti-Interruption, Route Change & Media Server Reset Recovery

    private func installSystemObservers() {
        let nc = NotificationCenter.default

        observers.append(
            nc.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: nil
            ) { [weak self] note in
                self?.handleInterruption(note)
            }
        )

        observers.append(
            nc.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: AVAudioSession.sharedInstance(),
                queue: nil
            ) { [weak self] note in
                self?.handleRouteChange(note)
            }
        )

        observers.append(
            nc.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.handleEngineConfigurationChange()
            }
        )

        observers.append(
            nc.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: AVAudioSession.sharedInstance(),
                queue: nil
            ) { [weak self] _ in
                self?.handleMediaServicesReset()
            }
        )
    }

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }

        processingQueue.async { [weak self] in
            guard let self, self.wantsRecording else { return }
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
            switch type {
            case .began:
                // Seal any active speech clip immediately so nothing is corrupted,
                // keep wantsRecording = true, and wait for resumption.
                self.teardownEngine()
                self.speechGate.markInterruptionBegan(at: nowMs)
                // Also arm a gentle fallback watchdog in case an OS alert never posts `.ended`.
                self.scheduleRecoveryAttempt(initialDelay: 2.5)
            case .ended:
                self.recoveryAttempt = 0
                self.scheduleRecoveryAttempt(initialDelay: 0.35)
            @unknown default:
                break
            }
        }
    }

    private func handleRouteChange(_ note: Notification) {
        let rawReason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) ?? .unknown

        processingQueue.async { [weak self] in
            guard let self, self.wantsRecording else { return }
            // Pure playback route changes (e.g. AirPods connecting for iPhone audio) should
            // not interrupt our built-in-mic `.record` session if the engine is still healthy.
            if self.audioEngine.isRunning && (reason == .newDeviceAvailable || reason == .categoryChange) {
                return
            }
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
            self.speechGate.markRouteChanged(at: nowMs)
            self.recoveryAttempt = 0
            self.scheduleRecoveryAttempt(initialDelay: 0.08)
        }
    }

    private func handleEngineConfigurationChange() {
        processingQueue.async { [weak self] in
            guard let self, self.wantsRecording else { return }
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
            self.speechGate.markRouteChanged(at: nowMs)
            self.recoveryAttempt = 0
            self.scheduleRecoveryAttempt(initialDelay: 0.10)
        }
    }

    private func handleMediaServicesReset() {
        processingQueue.async { [weak self] in
            guard let self, self.wantsRecording else { return }
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
            self.teardownEngine()
            self.speechGate.markInterruptionBegan(at: nowMs)
            self.recoveryAttempt = 0
            self.scheduleRecoveryAttempt(initialDelay: 0.6)
        }
    }

    private func scheduleRecoveryAttempt(initialDelay: TimeInterval) {
        cancelRecoveryTimer()
        let timer = DispatchSource.makeTimerSource(queue: processingQueue)
        timer.schedule(deadline: .now() + initialDelay)
        timer.setEventHandler { [weak self] in
            self?.attemptResumeRecording()
        }
        recoveryTimer = timer
        timer.resume()
    }

    private func cancelRecoveryTimer() {
        recoveryTimer?.cancel()
        recoveryTimer = nil
    }

    private func attemptResumeRecording() {
        cancelRecoveryTimer()
        guard wantsRecording else { return }
        do {
            try configureAndActivateSession()
            try startAudioEngine()
            recoveryAttempt = 0
            speechGate.markInterruptionEndedAndResumed()
        } catch {
            // Backoff retry ladder: 0.5s, 1.5s, 3s, 6s, 10s, 15s (keeps retrying while call/Siri active)
            let ladder: [TimeInterval] = [0.5, 1.5, 3.0, 6.0, 10.0, 15.0]
            let delay = ladder[min(recoveryAttempt, ladder.count - 1)]
            recoveryAttempt += 1
            scheduleRecoveryAttempt(initialDelay: delay)
        }
    }

    // MARK: - Atomic iCloud Drive Publishing & Orphan Recovery

    private func reportWriteFailure() {
        let chinese = Locale.current.language.languageCode?.identifier == "zh"
        onError?(chinese ? "录音未能完整保存，请检查手表储存空间。" : "Could not save the full recording. Check Watch storage.")
    }

    private func publishClipToContainer(_ finalized: FinalizedWatchClip) {
        do {
            let pending = try WatchClipTransfer.publish(finalized.audioURL, into: pendingUploadDirectory,
                preferredStem: finalized.audioURL.deletingPathExtension().lastPathComponent)
            onClipPublished?(makeStoredClip(for: pending, isLocalPending: true, isUbiquitousContainer: false))
            flushPendingUploadsLocked()
        } catch {
            // The complete original remains in Staging for recovery.
            reportWriteFailure()
        }
    }

    private func flushPendingUploadsLocked() {
        let resolution = WatchContainerResolver.resolve(containerID: containerID, fileManager: fileManager)
        guard resolution.isUbiquitous else { return }
        // Also promote older app versions' offline mirror after iCloud becomes available.
        let legacy = WatchSyncContract.recordingsURL(in: WatchContainerResolver.offlineDocuments())
        for root in [pendingUploadDirectory, legacy] {
            guard let files = fileManager.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let source as URL in files where source.pathExtension.lowercased() == "m4a" {
                guard let destination = try? WatchClipTransfer.upload(source, to: resolution.documentsURL) else {
                    continue // Keep the original pair; the next refresh retries.
                }
                onClipPublished?(makeStoredClip(for: destination, isLocalPending: false, isUbiquitousContainer: true))
            }
        }
    }

    private func recoverOrphanedStagingFiles() {
        guard let files = try? fileManager.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]) else { return }
        for source in files where source.pathExtension.lowercased() == "m4a" {
            guard AACClipWriter.isValidM4AContainer(at: source) else {
                // Do not upload or destroy a partial file on a transient read failure.
                continue
            }
            do {
                let pending = try WatchClipTransfer.publish(source, into: pendingUploadDirectory,
                    preferredStem: source.deletingPathExtension().lastPathComponent)
                onClipPublished?(makeStoredClip(for: pending, isLocalPending: true, isUbiquitousContainer: false))
            } catch { reportWriteFailure() }
        }
    }

    private func makeStoredClip(
        for audioURL: URL,
        isLocalPending: Bool,
        isUbiquitousContainer: Bool
    ) -> WatchStoredClip {
        let sidecarURL = WatchSyncContract.sidecarURL(forAudioURL: audioURL)
        var startedAt = (try? audioURL.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        var durationSec = 0.0
        var monitoredSec = 0.0
        if let data = try? Data(contentsOf: sidecarURL),
           let manifest = try? WatchSyncJSON.decoder().decode(WatchAudioManifest.self, from: data) {
            startedAt = Date(timeIntervalSince1970: Double(manifest.startedAtMs) / 1000.0)
            if (0...86400).contains(manifest.audioDurationSec) { durationSec = manifest.audioDurationSec }
            monitoredSec = manifest.filter.monitoredDurationSec
        }
        let values = try? audioURL.resourceValues(forKeys: [
            .ubiquitousItemIsUploadedKey,
            .ubiquitousItemIsUploadingKey,
        ])
        let uploaded = isUbiquitousContainer && !isLocalPending && (values?.ubiquitousItemIsUploaded == true)
        let uploading = isUbiquitousContainer && !isLocalPending && (values?.ubiquitousItemIsUploading == true)
        return WatchStoredClip(
            id: audioURL.path,
            audioURL: audioURL,
            startedAt: startedAt,
            durationSec: durationSec,
            monitoredSec: monitoredSec,
            isUploadedToCloud: uploaded,
            isUploadingToCloud: uploading,
            isLocalPending: isLocalPending
        )
    }
}
