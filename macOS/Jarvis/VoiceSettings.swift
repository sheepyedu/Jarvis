import AVFoundation
import Combine
import CoreAudio
import Foundation

enum VoiceEngineKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case codex, local
    var id: Self { self }
    func title(_ en: Bool) -> String {
        switch self {
        case .codex: return en ? "Native Codex" : "原生 Codex"
        case .local: return en ? "Local Pulse" : "本地极速流"
        }
    }
    var recommended: Bool { self == .codex }

    func summary(_ en: Bool) -> String {
        switch self {
        case .codex: return en ? "Talk naturally and interrupt a spoken reply." : "自然对话，支持在播报时插话。"
        case .local: return en ? "Offline speech recognition and synthesis on your Mac." : "在 Mac 上离线识别和合成语音。"
        }
    }

    func stackDetail(_ en: Bool) -> String {
        switch self {
        case .codex: return "Codex Realtime v3 · WebRTC · macOS AVAudioEngine VoiceProcessing AEC"
        case .local:
            return "Silero VAD · X-ASR 160 ms Streaming Zipformer int8 · MeloTTS · sherpa-onnx / ONNX Runtime (CPU)"
        }
    }

    func advantages(_ en: Bool) -> [String] {
        switch self {
        case .codex:
            return en ? ["Uses your Codex sign-in", "No speech models to download",
                         "Full-duplex audio with echo cancellation", "Multiple realtime voices"]
                : ["复用本机 Codex 登录", "无需下载语音模型", "全双工通话，支持回声消除", "可切换多种实时音色"]
        case .local:
            return en ? ["Chinese and English speech on device", "Streaming recognition as you speak",
                         "Adjustable speaking speed", "Open-source models running on CPU"]
                : ["本机识别和合成中英文语音", "边说边识别", "支持调节语速", "开源模型，使用 CPU 运行"]
        }
    }
    func subtitle(_ en: Bool) -> String {
        switch self {
        case .codex:
            return en ? "Full-duplex WebRTC with echo cancellation using your Codex sign-in."
                : "使用本机 Codex 登录，支持 WebRTC 全双工通话和回声消除。"
        case .local:
            return en ? "Download once for offline Chinese and English speech recognition and synthesis."
                : "下载后可在本机离线识别和合成中英文语音。"
        }
    }
}

enum VoiceCallPhase: Equatable, Sendable {
    case idle, connecting, listening, thinking, speaking, interrupted, error(String)
}

enum VoiceMicPermission: Equatable, Sendable {
    case authorized, notDetermined, denied, restricted
    #if JARVIS_SANDBOX
    @MainActor
    #endif
    fileprivate static var current: Self {
        #if JARVIS_SANDBOX
        if SandboxRuntime.enabled { return SandboxRuntime.shared.micPermission }
        #endif
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .restricted
        }
    }
}

struct VoiceAudioDevice: Identifiable, Hashable, Sendable {
    let id: String
    let deviceID: AudioDeviceID
    let name: String
    let isDefault: Bool
}

struct VoiceLocalComponentStatus: Identifiable, Equatable, Sendable, Decodable {
    let id: String
    let titleZh, titleEn: String
    let ready: Bool
    let sizeBytes: Int64
    let sourceURL: String

    enum CodingKeys: String, CodingKey {
        case id, ready
        case titleZh = "title_zh", titleEn = "title_en", sizeBytes = "size_bytes", sourceURL = "source_url"
    }
}

private enum VoiceHardware {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let changes = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                          kAudioHardwarePropertyDefaultOutputDevice]

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func all() -> [AudioDeviceID] {
        var property = address(kAudioHardwarePropertyDevices)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &bytes) == noErr, bytes > 0 else { return [] }
        let stride = MemoryLayout<AudioDeviceID>.stride
        var ids = [AudioDeviceID](repeating: 0, count: Int(bytes) / stride)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &bytes, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(bytes) / stride))
    }

    static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var bytes = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func hasChannels(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var streams = address(kAudioDevicePropertyStreams, scope)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0 else { return false }
        var property = address(kAudioDevicePropertyStreamConfiguration, scope)
        guard AudioObjectGetPropertyDataSize(id, &property, 0, nil, &bytes) == noErr,
              bytes >= MemoryLayout<AudioBufferList>.size else { return false }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, memory) == noErr else { return false }
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
            .contains { $0.mNumberChannels > 0 }
    }

    static func devices(_ ids: [AudioDeviceID], input: Bool) -> [VoiceAudioDevice] {
        var property = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var current: AudioDeviceID = 0
        var bytes = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(system, &property, 0, nil, &bytes, &current)
        let scope = input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        let devices = ids.compactMap { id -> VoiceAudioDevice? in
            guard hasChannels(id, scope: scope),
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty,
                  let name = string(id, kAudioObjectPropertyName),
                  !name.hasPrefix("CADefaultDeviceAggregate-") else { return nil }
            return VoiceAudioDevice(id: uid, deviceID: id, name: name, isDefault: id == current)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let label = JarvisLanguage.text("跟随系统默认", "System Default")
        return [VoiceAudioDevice(id: "", deviceID: 0, name: label, isDefault: true)] + devices
    }
}

// The shared CLI locator is called resolve(_:) in this version of WorkBridge.
private extension WorkBridge {
    static func binary(_ agent: WorkAgent) -> String? { resolve(agent.command) }
}

@MainActor
final class VoiceSettings: ObservableObject {
    #if JARVIS_VOICE_CHECKS
    // macOS can share a CLI's standard defaults via cfprefsd even across temporary homes.
    static let checksSuite = "JarvisVoice.checks." + UUID().uuidString
    #endif
    static let shared: VoiceSettings = {
        #if JARVIS_VOICE_CHECKS
        let settings = VoiceSettings(defaults: UserDefaults(suiteName: checksSuite)!)
        #else
        let settings = VoiceSettings()
        #endif
        if settings.engine == .local {
            Task { await settings.refreshLocalStatus() }
        }
        return settings
    }()
    private let defaults: UserDefaults
    private var listener: AudioObjectPropertyListenerBlock?
    private var localProcess: Process?
    private var cancelRequested = false

    private enum Key {
        static let engine = "jarvis.voice.engine.v1"
        static let voice = "jarvis.voice.codexVoice.v1"
        static let model = "jarvis.voice.codexModel.v1"
        static let input = "jarvis.voice.inputUID.v1"
        static let output = "jarvis.voice.outputUID.v1"
        static let speed = "jarvis.voice.meloSpeed.v1"
    }

    @Published var engine: VoiceEngineKind { didSet { defaults.set(engine.rawValue, forKey: Key.engine) } }
    @Published var codexVoice: String { didSet { defaults.set(codexVoice, forKey: Key.voice) } }
    @Published var codexBackingModel: String { didSet { defaults.set(codexBackingModel, forKey: Key.model) } }
    @Published var inputDeviceUID: String { didSet { defaults.set(inputDeviceUID, forKey: Key.input) } }
    @Published var outputDeviceUID: String { didSet { defaults.set(outputDeviceUID, forKey: Key.output) } }
    @Published var meloSpeed: Double {
        didSet {
            let value = Self.speed(meloSpeed)
            if value != meloSpeed { meloSpeed = value }
            defaults.set(value, forKey: Key.speed)
        }
    }

    @Published var inputDevices: [VoiceAudioDevice] = []
    @Published var outputDevices: [VoiceAudioDevice] = []
    @Published private(set) var devicesLoaded = false
    // Publish a single revision only after both input and output have been enumerated.
    @Published private(set) var hardwareRevision: UInt64 = 0
    var selectedDeviceMissing: Bool {
        (!inputDeviceUID.isEmpty && resolveInputDeviceID() == nil)
            || (!outputDeviceUID.isEmpty && resolveOutputDeviceID() == nil)
    }
    @Published var micPermission: VoiceMicPermission = .current
    // thread/realtime/listVoices returns separate v1, v2 and v3 catalogs.
    @Published var availableCodexVoices = [
        "arbor", "aube", "breeze", "bubbie", "cove", "ember", "haetsal", "hanul", "himari",
        "juniper", "leher", "maple", "marin", "miko", "neer", "porto", "rindo", "rio",
        "rivage", "selva", "sol", "sonna", "spruce", "tinta", "vale", "viola",
    ]
    @Published var localReady = false
    @Published var localTotalBytes: Int64 = 0
    @Published var localComponents: [VoiceLocalComponentStatus] = []
    @Published var installing = false
    @Published var installProgress: Double = 0
    @Published var installStage = ""
    @Published var installMessage = ""
    @Published var installError: String?
    @Published var checkingLocal = false

    private static func speed(_ value: Double) -> Double { value.isFinite ? min(1.35, max(0.8, value)) : 1 }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        engine = defaults.string(forKey: Key.engine).flatMap(VoiceEngineKind.init(rawValue:)) ?? .codex
        codexVoice = defaults.string(forKey: Key.voice) ?? "marin"
        codexBackingModel = defaults.string(forKey: Key.model) ?? "gpt-6.3-astra"
        inputDeviceUID = defaults.string(forKey: Key.input) ?? ""
        outputDeviceUID = defaults.string(forKey: Key.output) ?? ""
        meloSpeed = Self.speed(defaults.object(forKey: Key.speed) as? Double ?? 1)
        #if JARVIS_SANDBOX
        // Fixture playback has neither a CoreAudio listener nor a real model.
        localReady = true
        #else
        let handler: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshDevices() }
        }
        listener = handler
        for selector in VoiceHardware.changes {
            var property = VoiceHardware.address(selector)
            AudioObjectAddPropertyListenerBlock(VoiceHardware.system, &property, .main, handler)
        }
        #endif
        refreshDevices()
    }

    deinit {
        if let listener {
            for selector in VoiceHardware.changes {
                var property = VoiceHardware.address(selector)
                AudioObjectRemovePropertyListenerBlock(VoiceHardware.system, &property, .main, listener)
            }
        }
    }

    func refreshDevices() {
        #if JARVIS_SANDBOX
        applyDevices(inputs: [.init(id:"fixture-mic",deviceID:1,name:"Sandbox Microphone",isDefault:true)],
                     outputs: [.init(id:"fixture-out",deviceID:2,name:"Sandbox Speaker",isDefault:true)])
        #else
        let ids = VoiceHardware.all()
        applyDevices(inputs: VoiceHardware.devices(ids, input: true),
                     outputs: VoiceHardware.devices(ids, input: false))
        #endif
        let permission = VoiceMicPermission.current
        if micPermission != permission { micPermission = permission }
    }

    func applyDevices(inputs: [VoiceAudioDevice], outputs: [VoiceAudioDevice]) {
        guard !devicesLoaded || inputDevices != inputs || outputDevices != outputs else { return }
        if inputDevices != inputs { inputDevices = inputs }
        if outputDevices != outputs { outputDevices = outputs }
        if !devicesLoaded { devicesLoaded = true }
        hardwareRevision &+= 1
    }

    #if JARVIS_SANDBOX
    func refreshMicPermission() { micPermission = .current }
    #endif

    func requestMicPermission() async -> Bool {
        #if JARVIS_SANDBOX
        if SandboxRuntime.enabled {
            refreshMicPermission()
            return micPermission == .authorized
        }
        #endif
        if VoiceMicPermission.current == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        micPermission = .current
        return micPermission == .authorized
    }

    func resolveInputDeviceID() -> AudioDeviceID? {
        inputDevices.first { !$0.id.isEmpty && $0.id == inputDeviceUID }?.deviceID
    }

    func resolveOutputDeviceID() -> AudioDeviceID? {
        outputDevices.first { !$0.id.isEmpty && $0.id == outputDeviceUID }?.deviceID
    }

    func refreshCodexVoices() async {
        guard let binary = WorkBridge.binary(.codex) else { return }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["app-server", "--listen", "stdio://"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = WorkBridge.childPath(for: binary)
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        func send(_ line: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }
        do {
            try process.run()
            let timeout = Task {
                try await Task.sleep(for: .seconds(10))
                if process.isRunning { process.terminate() }
            }
            defer {
                timeout.cancel()
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
            }
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"jarvis_voice","version":"1.02"},"capabilities":{"experimentalApi":true}}}"#)
            for try await line in output.fileHandleForReading.bytes.lines {
                guard let reply = WorkBridge.dict(Data(line.utf8)), let id = reply["id"] as? Int else { continue }
                guard let result = reply["result"] as? [String: Any] else { return }
                if id == 1 {
                    try send(#"{"method":"initialized","params":{}}"#)
                    try send(#"{"id":2,"method":"thread/realtime/listVoices","params":{}}"#)
                } else if id == 2 {
                    if let catalog = result["voices"] as? [String: Any],
                       let voices = catalog["v3"] as? [String], !voices.isEmpty {
                        availableCodexVoices = Array(Set(voices)).sorted()
                    }
                    return
                }
            }
        } catch { return } // Retain the last known v3 catalog when the CLI is unavailable.
    }

    nonisolated static var voiceSupportRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Jarvis/voice", isDirectory: true)
    }

    nonisolated static var bundledScriptsDir: URL? {
        let bundle = Bundle.main.bundleURL
        let resources = bundle.appendingPathComponent("Contents/Resources/JarvisVoice")
        let fm = FileManager.default
        func exists(_ dir: URL) -> Bool {
            fm.isReadableFile(atPath: dir.appendingPathComponent("setup_local_voice.py").path)
        }
        if exists(resources) { return resources }
        guard bundle.pathExtension != "app" else { return nil }
        if let override = ProcessInfo.processInfo.environment["JARVIS_VOICE_RESOURCES"] {
            let folder = URL(fileURLWithPath: override, isDirectory: true)
            if exists(folder) { return folder }
        }
        var roots = [URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true), bundle]
        #if DEBUG
        roots.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent())
        #endif
        for root in roots {
            for relative in ["JarvisVoice", "Resources/JarvisVoice", "../Resources/JarvisVoice",
                             "macOS/Resources/JarvisVoice", "../macOS/Resources/JarvisVoice"] {
                let folder = root.appendingPathComponent(relative).standardizedFileURL
                if exists(folder) { return folder }
            }
        }
        return nil
    }

    nonisolated static func resolvePython312() -> URL? {
        let candidates = [ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/python3.12"),
                          URL(fileURLWithPath: "/usr/local/bin/python3.12"),
                          URL(fileURLWithPath: "/usr/bin/python3")]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private var localCheck: Task<Void, Never>?

    func refreshLocalStatus() async {
        // A cold-start call and Settings.shared may request the same scan concurrently.
        if let localCheck { await localCheck.value; return }
        guard !installing, !checkingLocal else { return }
        checkingLocal = true
        let check = Task { await runLocal("--check") }
        localCheck = check
        await check.value
        localCheck = nil
        checkingLocal = false
    }

    func startLocalInstall() {
        guard !installing, !checkingLocal else { return }
        installing = true
        cancelRequested = false
        installProgress = 0
        installError = nil
        installStage = "runtime"
        installMessage = ""
        Task {
            defer { installing = false }
            if !cancelRequested { await runLocal("--install") }
        }
    }

    func cancelLocalInstall() {
        guard installing else { return }
        cancelRequested = true
        if let localProcess, localProcess.isRunning { localProcess.terminate() }
    }

    func uninstallLocalModels() async {
        guard !installing, !checkingLocal else { return }
        checkingLocal = true
        defer { checkingLocal = false }
        await runLocal("--uninstall")
        if engine == .local && !localReady { engine = .codex }
    }

    private struct Event: Decodable {
        let type: String
        let stage, message, error: String?
        let percent: Double?
        let ok, ready: Bool?
        let total_bytes: Int64?
        let components: [VoiceLocalComponentStatus]?
    }

    private func runLocal(_ action: String) async {
        #if JARVIS_SANDBOX
        if SandboxRuntime.enabled {
            if action != "--check" {
                installError = JarvisLanguage.text("测试环境已停用语音模型安装。", "Model installation is disabled in this test world.")
            }
            return
        }
        #endif
        installError = nil
        guard let python = Self.resolvePython312(), let dir = Self.bundledScriptsDir else {
            installError = JarvisLanguage.text("找不到本地语音安装程序或 Python。", "Voice installer or Python missing.")
            return
        }
        let process = Process(), output = Pipe()
        process.executableURL = python
        process.arguments = ["-IBu", dir.appendingPathComponent("setup_local_voice.py").path, action,
                             "--root", Self.voiceSupportRoot.appendingPathComponent("local").path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ([env["PATH"] ?? "/usr/bin:/bin"] + WorkBridge.paths).joined(separator: ":")
        process.environment = env
        localProcess = process
        defer { localProcess = nil }
        let decoder = JSONDecoder()
        var result: Event?
        do {
            try process.run()
            for try await line in output.fileHandleForReading.bytes.lines {
                let event = try decoder.decode(Event.self, from: Data(line.utf8))
                if event.type == "progress" {
                    installStage = event.stage ?? ""
                    installMessage = event.message ?? ""
                    installProgress = min(1, max(installProgress, event.percent ?? 0))
                } else if event.type == "result" {
                    result = event
                    localComponents = event.components ?? []
                    localTotalBytes = event.total_bytes ?? 0
                    localReady = event.ready == true
                }
            }
            if action == "--install" && cancelRequested {
                installProgress = 0
                installStage = ""
                installMessage = ""
            } else if result?.ok != true {
                installError = result?.error ?? JarvisLanguage.text("本地语音进程意外退出。", "Voice installer exited unexpectedly.")
            } else if action == "--install" {
                installProgress = 1
            } else if action == "--uninstall" {
                installProgress = 0
                installStage = ""
                installMessage = ""
            }
        } catch {
            if process.isRunning { process.terminate() }
            if !(action == "--install" && cancelRequested) { installError = error.localizedDescription }
        }
    }
}
