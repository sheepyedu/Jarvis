#if JARVIS_SANDBOX
import AppKit
import Darwin
import Network
import SwiftUI
import UserNotifications

private typealias JSONObject = [String: Any]

// cfprefsd maps a normal bundle ID to the login user's preferences, even with
// CFFIXED_USER_HOME set. Keep real UserDefaults and SwiftUI bindings, but scope
// their backing domain to this world. A path under Library/Preferences itself
// can be collapsed back to the shared bundle ID, so mirror a private tmp domain.
final class UserDefaults: Foundation.UserDefaults {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let domain = home.deletingLastPathComponent().appendingPathComponent("tmp/app-defaults").path
    private static let file = home.appendingPathComponent("Library/Preferences/local.jarvis.sandbox.plist")
    private static let world: UserDefaults = {
        let store = UserDefaults(suiteName: domain)!
        let initial = (try? Data(contentsOf: file)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? JSONObject
        } ?? [:]
        store.setPersistentDomain(initial, forName: domain)
        store.shouldMirror = true
        return store
    }()
    override class var standard: UserDefaults { world }
    private let lock = NSLock()
    private var shouldMirror = false

    override func set(_ value: Any?, forKey key: String) {
        super.set(value, forKey: key)
        persist()
    }
    override func removeObject(forKey key: String) {
        super.removeObject(forKey: key)
        persist()
    }
    private func persist() {
        guard shouldMirror else { return }
        lock.withLock {
            do {
                let values = persistentDomain(forName: Self.domain) ?? [:]
                let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
                try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: Self.file, options: .atomic)
            } catch { fputs("Jarvis Sandbox cannot persist world preferences.\n", stderr) }
        }
    }
}

private struct ControlError: LocalizedError {
    let status: Int
    let message: String
    init(_ message: String, _ status: Int = 400) { self.status = status; self.message = message }
    var errorDescription: String? { message }
}

struct SandboxPermissionToggle: View {
    let key, title: String
    @ObservedObject private var runtime = SandboxRuntime.shared

    var body: some View {
        let granted = runtime.permissions[key] == true
        Toggle(title, isOn: Binding(get: { granted },
            set: { value in Task { await runtime.setPermissions([key: value]) } }))
            .labelsHidden().toggleStyle(.switch).fixedSize().accessibilityLabel(title)
            .accessibilityIdentifier("sandbox.sheet.permission." + key)
            // A headless window cannot drive NSSwitch's presentation animation
            // while the screen is locked. Render a fresh control at its final value.
            .id(SandboxRuntime.headless && granted)
    }
}

struct VirtualNotice: Identifiable {
    let id, title, body, at: String
    let userInfo: [String: Any]
    fileprivate var json: JSONObject {
        ["id": id, "title": title, "body": body, "at": at, "userInfo": userInfo]
    }
}

@MainActor final class SandboxRuntime: ObservableObject {
    static let shared = SandboxRuntime()
    private static let env = ProcessInfo.processInfo.environment
    static let enabled = env["JARVIS_SANDBOX"] == "1"
    static let headless = env["JARVIS_SANDBOX_HEADLESS"] == "1"
    static let keys = ["notifications", "disk", "calendar", "accessibility", "microphone"]
    let world = env["JARVIS_SANDBOX_WORLD"] ?? "sandbox"
    @Published private(set) var permissions = Dictionary(uniqueKeysWithValues: keys.map { ($0, true) })
    @Published private(set) var offsetSec: Double = 0
    @Published private(set) var delivered = [VirtualNotice]()
    @Published private(set) var hooks = [[String: String]]()
    @Published var hudVisible = false
    private weak var app: JarvisStore?
    private weak var memories: MemoryStore?
    weak var window: NSWindow?
    private var server: SandboxServer?
    private var dream: DreamRuntime { .shared }
    private var dreamCheckCount = 0
    private var deliveryCount = 0
    static let dismissSheets = Notification.Name("JarvisSandbox.dismissSheets")
    private var lastDreamCheck: Date?
    private var lastDreamStarted = false
    private var lastDreamSkip: String?
    private var captureWindow: NSWindow? {
        var current = window
        while let sheet = current?.attachedSheet { current = sheet }
        return current
    }
    private let iso: ISO8601DateFormatter = {
        let format = ISO8601DateFormatter()
        format.timeZone = .current
        return format
    }()

    // Refuse Finder launches without a world before touching the real desktop or defaults.
    static func requireIsolatedHome() {
        func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        }
        guard enabled, let home = env["HOME"], home.hasPrefix("/"), home != "/",
              let fixed = env["CFFIXED_USER_HOME"], canonical(home) == canonical(fixed),
              canonical(home) == canonical(FileManager.default.homeDirectoryForCurrentUser.path),
              let real = getpwuid(getuid())?.pointee.pw_dir, canonical(home) != canonical(String(cString: real))
        else {
            fputs("Jarvis Sandbox requires an isolated world with HOME and CFFIXED_USER_HOME.\n", stderr)
            exit(64)
        }
        guard let rootPath = env["JARVIS_SANDBOX_ROOT"], rootPath.hasPrefix("/"),
              let name = env["JARVIS_SANDBOX_WORLD"], !name.isEmpty, !name.hasPrefix("."),
              !name.contains("/"), ["sim", "real"].contains(env["JARVIS_SANDBOX_AGENT_MODE"] ?? "sim")
        else { exit(64) }
        let root = URL(fileURLWithPath: canonical(rootPath), isDirectory: true)
        let dir = root.appendingPathComponent(name, isDirectory: true)
        let tmp = dir.appendingPathComponent("tmp", isDirectory: true)
        let expected = dir.appendingPathComponent("home", isDirectory: true)
        let fm = FileManager.default
        func owned(_ url: URL, _ type: FileAttributeType) -> Bool {
            guard let a = try? fm.attributesOfItem(atPath: url.path) else {return false}
            return a[.type] as? FileAttributeType == type && (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
        }
        let meta = dir.appendingPathComponent("world.json")
        guard canonical(home) == expected.path,
              owned(dir,.typeDirectory), owned(expected,.typeDirectory), owned(tmp,.typeDirectory),
              let codex = env["CODEX_HOME"], (codex as NSString).lastPathComponent == ".codex",
              canonical((codex as NSString).deletingLastPathComponent) == expected.path,
              let scratch = env["TMPDIR"], canonical(scratch) == tmp.path,
              let control = env["JARVIS_SANDBOX_CONTROL_FILE"],
              (control as NSString).lastPathComponent == "app-control.json",
              canonical((control as NSString).deletingLastPathComponent) == tmp.path,
              owned(meta,.typeRegular), let data = try? LocalConnector.read(meta,max:262144),
              let info = try? JSONSerialization.jsonObject(with:data) as? JSONObject,
              info["name"] as? String == name, info["preset"] is String
        else {
            fputs("Jarvis Sandbox requires a matching world profile and private temporary directory.\n", stderr)
            exit(64)
        }
        // Protect against symlinks when invoking the binary outside the launcher.
        for child in ["Library", "Library/Preferences", "Library/Application Support",
                      "Library/Application Support/Jarvis", ".codex"] {
            let entry = expected.appendingPathComponent(child)
            if (try? fm.attributesOfItem(atPath:entry.path)) != nil && !owned(entry,.typeDirectory) { exit(64) }
        }
        for file in [expected.appendingPathComponent("Library/Preferences/local.jarvis.sandbox.plist"),
                     tmp.appendingPathComponent("app-defaults.plist"), tmp.appendingPathComponent("app-control.json")] {
            guard let attrs = try? fm.attributesOfItem(atPath:file.path) else { continue }
            guard owned(file,.typeRegular), (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { exit(64) }
        }
        umask(0o077)
    }

    // Darwin can ignore TMPDIR in FileManager. The host and every MCP
    // subprocess must derive the same private directory from the verified home.
    nonisolated static var scratchDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.deletingLastPathComponent()
            .appendingPathComponent("tmp", isDirectory: true).resolvingSymlinksInPath()
    }

    nonisolated static func ownsIndexDirectory(_ path: String, prefix: String) -> Bool {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard folder.deletingLastPathComponent().resolvingSymlinksInPath().path == scratchDirectory.path else { return false }
        return [prefix, "Jarvis-Dream-"].contains { stem in
            let name = folder.lastPathComponent
            return name.hasPrefix(stem) && UUID(uuidString: String(name.dropFirst(stem.count))) != nil
        }
    }

    private init() {
        if let raw = Self.env["JARVIS_SANDBOX_PERMS_JSON"],
           let initial = try? JSONDecoder().decode([String: Bool].self, from: Data(raw.utf8)) {
            permissions.merge(initial.filter { Self.keys.contains($0.key) }) { _, new in new }
        }
        if let raw = Self.env["JARVIS_SANDBOX_CLOCK_OFFSET_SEC"], let value = Double(raw),
           Self.validOffset(value) { offsetSec = value }
    }

    func attach(app: JarvisStore, memories: MemoryStore) {
        self.app = app
        self.memories = memories
        guard server == nil else { return }
        dream.load(app)
        let service = SandboxServer()
        server = service
        Task { [self] in
            let registry = JarvisHookRegistry.shared
            for point in JarvisHookPoint.allCases {
                await registry.register(point: point, id: "sandbox.observer") { [weak self] payload in
                    // Keep model prompts, tool parameters, messages and source documents out of telemetry.
                    await self?.capture(point, source: payload.source, size: payload.body.count)
                    return payload
                }
            }
            HookTestSession.shared.enable(JarvisHookPoint.allCases, true)
            await refreshPermissions()
            do {
                guard let port = UInt16(Self.env["JARVIS_SANDBOX_CONTROL_PORT"] ?? "0") else {
                    throw ControlError("Invalid control port")
                }
                let path = Self.env["JARVIS_SANDBOX_CONTROL_FILE"] ??
                    Self.scratchDirectory.appendingPathComponent("app-control.json").path
                try service.start(port: port, file: URL(fileURLWithPath: path))
            } catch {
                fputs("Jarvis Sandbox control startup failed: \(error.localizedDescription)\n", stderr)
                terminate()
            }
        }
    }

    private func capture(_ point: JarvisHookPoint, source: String, size: Int) {
        if hooks.count >= 200 { hooks.removeFirst() }
        hooks.append(["id": UUID().uuidString, "kind": point.rawValue, "at": iso.string(from: now()),
                      "summary": "\(source.prefix(64)) · \(size) B"])
    }

    func now() -> Date { Date().addingTimeInterval(offsetSec) }
    private static func validOffset(_ seconds: Double) -> Bool {
        guard seconds.isFinite else { return false }
        let date = Date().addingTimeInterval(seconds)
        return date > Date.distantPast && date < Date.distantFuture
    }

    func setOffset(_ seconds: Double) {
        if Self.validOffset(seconds) { offsetSec = seconds }
    }

    func tonight() {
        if let date = Calendar.current.date(bySettingHour: 22, minute: 0, second: 0, of: now()) {
            setOffset(date.timeIntervalSinceNow)
        }
    }

    var micPermission: VoiceMicPermission { permissions["microphone"] == true ? .authorized : .denied }
    func permissionSnapshot() -> SystemPermissionSnapshot {
        .init(notifications: permissions["notifications"] == true, disk: permissions["disk"] == true ? .readable : .denied,
              calendar: permissions["calendar"] == true, accessibility: permissions["accessibility"] == true)
    }

    func setPermissions(_ changes: [String: Bool]) async {
        permissions.merge(changes) { _, new in new }
        await refreshPermissions()
    }

    private func refreshPermissions() async {
        VoiceSettings.shared.refreshMicPermission()
        if micPermission != .authorized { app?.voice.cancel() }
        await SystemPermissionStatus.shared.refresh()
    }

    func notificationClient() -> DreamNotifications.Client {
        .init(install: { _ in },
              access: { self.permissions["notifications"] == true ? .allowed : .denied },
              request: { self.permissions["notifications"] == true },
              send: { request in
                  guard self.permissions["notifications"] == true else { throw CocoaError(.userCancelled) }
                  let content = request.content
                  self.deliveryCount += 1
                  self.delivered.removeAll { $0.id == request.identifier }
                  self.delivered.append(.init(id: request.identifier, title: content.title, body: content.body,
                                              at: self.iso.string(from: self.now()),
                                              userInfo: content.userInfo as? JSONObject ?? [:]))
              },
              activate: {
                  guard !Self.headless else { return }
                  NSApp.activate(ignoringOtherApps: true)
                  self.window?.makeKeyAndOrderFront(nil)
              },
              wallClock: { self.now() },
              remove: { id in self.delivered.removeAll { $0.id == id } })
    }

    @discardableResult func click(id: String) -> Bool {
        guard delivered.contains(where: { $0.id == id }) else { return false }
        DreamNotifications.shared.open(token: id)
        return true
    }

    private func checkNotices(_ app: JarvisStore) async throws {
        let history = try DreamHistory.read(app.home)
        let notices = DreamNotifications.shared
        let date = now()
        await notices.refresh()
        notices.pruneDeferred(history.attention ?? [], at: date)
        let sent = notices.deliveredMessageIDs
        let focus = history.pendingNighttimeAttention(at: date, delivered: sent, deferred: notices.deferredDaytimeIDs)
            ?? history.attention?.last { !$0.replay && $0.at <= date && $0.read == nil &&
                $0.dismissedAt == nil && !sent.contains($0.id) }
            ?? DreamAttention.collect(at: date, created: [], notes: [], todos: app.desk.todos)
        if let focus {
            await notices.notifyAttention(focus, app: app, now: date, lastInteraction: nil, messages: history.messages,
                                          activity: { _ in !Self.headless && NSApp.isActive })
        }
    }

    func startVoice(app: JarvisStore, memories: MemoryStore, engine: VoiceEngineKind) throws {
        guard micPermission == .authorized else { throw ControlError("Microphone denied", 403) }
        guard !app.voice.active else {
            guard app.voice.activeEngine == engine else { throw ControlError("Voice engine mismatch",409) }
            return
        }
        app.voice.manualFixturePlayback = false
        guard app.chatID == nil || app.pending != app.chatID, !app.voice.finishingInChat else {
            throw ControlError("Chat busy", 409)
        }
        // The Home sidebar action creates a fresh chat. Restoring microphone
        // access must resume the selected thread, just like the real control.
        app.section = .jarvis
        app.mode = .chat
        do { try app.voice.openFixture(app: app, memory: memories, engine: engine) }
        catch { app.voice.cancel(); throw error }
    }

    private func checkFields(_ body: JSONObject, keys: Set<String>, booleans: Set<String> = []) throws {
        guard body.keys.allSatisfy(keys.contains) else { throw ControlError("Unknown field") }
        for key in booleans where body[key] != nil {
            guard let number = body[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw ControlError("Expected Boolean " + key)
            }
        }
    }

    private func voiceEvent(_ body: JSONObject, _ app: JarvisStore, _ library: MemoryStore) throws {
        try checkFields(body,keys:["event","action"])
        guard let event = (body["event"] ?? JSONObject()) as? JSONObject,
              let action = body["action"] as? String,
              let engine = event["engine"] == nil ? (app.voice.active ? app.voice.activeEngine : VoiceSettings.shared.engine)
                : (event["engine"] as? String).flatMap(VoiceEngineKind.init(rawValue:)) else {
            throw ControlError("Invalid voice action, event or engine")
        }
        let voice = app.voice
        if action == "start" {
            try checkFields(event,keys:["engine","manualPlayback"],booleans:["manualPlayback"])
            let starting = !voice.active
            try startVoice(app:app,memories:library,engine:engine)
            if starting { voice.manualFixturePlayback = event["manualPlayback"] as? Bool == true }
            return
        }
        if action != "injectFixture" {
            try checkFields(event,keys:[])
            switch action {
            case "stop": voice.stop(app:app)
            case "bargeIn","toggleMute":
                guard voice.active else { throw ControlError("No active call",409) }
                if action == "toggleMute" { voice.toggleMute() } else { voice.bargeIn() }
            default: throw ControlError("Unknown voice action")
            }
            return
        }
        guard let type = event["type"] as? String else { throw ControlError("Missing voice event type") }
        for key in ["id","playback_id"] where event[key] != nil {
            guard let value = event[key] as? String, !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            else { throw ControlError("Expected a non-empty voice event identifier") }
        }
        if let flag = event["interruption"] {
            guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
            else { throw ControlError("Expected Boolean interruption") }
        }
        var packet = event
        switch type {
        case "speech","finishFixturePlayback","drained","finished","error": break
        case "barge","resumed":
            guard engine == .codex else { throw ControlError("Native voice event requires Codex",409) }
        case "partial","final":
            guard engine == .local else { throw ControlError("Local transcript requires Local Pulse",409) }
            guard event["text"] is String else { throw ControlError("Missing transcript") }
            if type == "final" { try requireAgent(.codex) }
        case "rpc":
            // An injected media transcript can never issue a tool request.
            guard engine == .codex,
                  let method = event["method"] as? String,
                  ["thread/realtime/transcript/delta", "thread/realtime/transcript/done"].contains(method),
                  let params = event["params"] as? JSONObject,
                  let role = params["role"] as? String, ["user","assistant"].contains(role),
                  params[method.hasSuffix("/done") ? "text":"delta"] is String
            else { throw ControlError("Expected a native transcript event") }
        case "pcm":
            guard let raw = event["pcm"] as? String, let data = Data(base64Encoded:raw),
                  !data.isEmpty, data.count.isMultiple(of:2) else { throw ControlError("Invalid PCM") }
        default: throw ControlError("Unknown voice event")
        }
        guard micPermission == .authorized else { throw ControlError("Microphone denied",403) }
        guard voice.active, engine == voice.activeEngine else { throw ControlError("No matching active call",409) }
        if engine == .local, type == "pcm" || type == "finished" {
            guard let id = voice.sandboxTurnID else { throw ControlError("No local playback turn",409) }
            if packet["id"] == nil { packet["id"] = id }
        }
        if type == "finishFixturePlayback" || type == "drained" {
            if let id = packet["id"] as? String, id != voice.sandboxTurnID { return }
            voice.finishFixturePlayback()
        } else {
            voice.receiveFixture(packet)
            if type == "finished", !voice.manualFixturePlayback,
               engine == .codex || packet["id"] as? String == voice.sandboxTurnID { voice.finishFixturePlayback() }
        }
    }

    // WorkBridge also searches system-wide installations. Never send a simulated
    // request to an installed provider if the isolated launcher is missing.
    private func requireAgent(_ agent: WorkAgent) throws {
        guard Self.env["JARVIS_SANDBOX_AGENT_MODE"] != "real" else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser.deletingLastPathComponent()
        guard let path = WorkBridge.resolve(agent.command),
              URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(home.standardizedFileURL.path + "/")
        else { throw ControlError("No isolated agent shim for \(agent.command)", 503) }
    }

    private var clockState: JSONObject { ["clockIso": iso.string(from: now()), "clockOffsetSec": offsetSec] }

    private func state(_ app: JarvisStore, _ library: MemoryStore) -> JSONObject {
        let phase: String
        if case .error = app.voice.phase { phase = "error" } else { phase = String(describing: app.voice.phase) }
        var result: JSONObject = [
            "section": app.section.rawValue, "mode": app.mode == .tasks ? "todos" : app.mode.rawValue,
            "chatId": app.chatID?.uuidString as Any? ?? NSNull(), "chatCount": app.desk.chats.count,
            "memoryCount": library.records.count, "pending": app.pending?.uuidString as Any? ?? NSNull(),
            "voicePhase": phase, "voiceActive": app.voice.active, "voiceMuted": app.voice.muted,
            "hasConversationContent": app.hasConversationContent,
            "homeAccess": app.homeAccess.rawValue, "permissions": permissions,
            "hudVisible": hudVisible, "showSettings": app.showSettings
        ]
        result["voiceTurnId"] = app.voice.sandboxTurnID as Any? ?? NSNull()
        result["voiceReplyReady"] = app.voice.sandboxReplyReady
        result["hasSheet"] = window?.attachedSheet != nil
        // A locked login session can report AX trust but hide every window
        // from other processes. Expose the actual AppKit window in that case.
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true, let window {
            result["lockedWindow"] = [
                "pid": ProcessInfo.processInfo.processIdentifier,
                "registered": NSApp.windows.contains(window),
                "role": window.accessibilityRole()?.rawValue ?? "",
                "title": window.accessibilityTitle() ?? window.title
            ] as JSONObject
        }
        result["firstPanel"] = app.firstPanel?.rawValue as Any? ?? NSNull()
        let filter = ConnectorFilterManager.shared
        result["filterPort"] = filter.sandboxListeningPort as Any? ?? NSNull()
        result["filterListenerError"] = filter.listenerError
        result["filterStorageError"] = filter.storageError
        result["storageProblem"] = app.storageProblem
        result["chatEntryCount"] = app.activeChat?.entries.count ?? 0
        result["lastEntryRole"] = app.activeChat?.entries.last.map { $0.user ? "user" : "assistant" } as Any? ?? NSNull()
        result["voiceEngine"] = app.voice.active ? app.voice.activeEngine.rawValue as Any : NSNull()
        result["dreamRunning"] = dream.sandboxTickActive
        result["dreamStage"] = dream.running as Any? ?? NSNull()
        result["dreamIssue"] = dream.issue as Any? ?? NSNull()
        result["dreamPaused"] = dream.paused
        result["dreamLastScan"] = dream.history.lastScan.map { iso.string(from: $0) } as Any? ?? NSNull()
        result["dreamCursor"] = dream.history.cursor.map { iso.string(from: $0) } as Any? ?? NSNull()
        result["dreamCheckCount"] = dreamCheckCount
        result["dreamLastCheckAt"] = lastDreamCheck.map { iso.string(from: $0) } as Any? ?? NSNull()
        result["dreamLastCheckStarted"] = lastDreamStarted
        result["dreamLastCheckSkip"] = lastDreamSkip as Any? ?? NSNull()
        result["dreamInitialStart"] = dream.history.initialStart.map { iso.string(from: $0) } as Any? ?? NSNull()
        result["dreamNextTrigger"] = dream.nextTrigger.map { iso.string(from: $0) } as Any? ?? NSNull()
        result["dreamEntryCount"] = dream.history.entries.count
        result["dreamLastStage"] = dream.history.entries.last?.stage.rawValue as Any? ?? NSNull()
        result["dreamRetryCount"] = dream.history.retry?.count ?? 0
        result["connectorsReady"] = ConnectorHub.shared.lastRefresh != nil && !ConnectorHub.shared.refreshing
        result.merge(clockState) { _, new in new }
        return result
    }

    private func changeClock(_ body: JSONObject) throws {
        guard body.count == 1 else { throw ControlError("Expected one clock change") }
        let offset: Double
        if let raw = body["iso"] as? String {
            let precise = ISO8601DateFormatter()
            precise.formatOptions.insert(.withFractionalSeconds)
            guard let value = iso.date(from: raw) ?? precise.date(from: raw) else { throw ControlError("Invalid ISO date") }
            offset = value.timeIntervalSinceNow
        } else if let reset = body["reset"] as? NSNumber, CFGetTypeID(reset) == CFBooleanGetTypeID(), reset.boolValue {
            offset = 0
        } else if let number = (body["advanceSec"] ?? body["offsetSec"]) as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() {
            offset = number.doubleValue + (body["advanceSec"] == nil ? 0 : offsetSec)
        } else { throw ControlError("Invalid clock change") }
        guard Self.validOffset(offset) else { throw ControlError("Clock out of range") }
        setOffset(offset)
    }

    private func navigate(_ body: JSONObject, _ app: JarvisStore) throws {
        try checkFields(body,keys:["section","mode","newChat","showSettings","hudVisible"],
                        booleans:["newChat","showSettings","hudVisible"])
        guard !body.isEmpty else { throw ControlError("Missing navigation target") }
        let section = (body["section"] as? String).flatMap(SectionID.init(rawValue:))
        let mode = (body["mode"] as? String).flatMap { $0 == "todos" ? DeskMode.tasks : DeskMode(rawValue: $0) }
        guard section != nil || body["section"] == nil, mode != nil || body["mode"] == nil else {
            throw ControlError("Unknown section or mode")
        }
        // Explicit navigation dismisses the initial permission sheet, just
        // as a user must do before interacting with the desk or HUD.
        if app.firstPanel == .permissions { app.firstPanel = nil }
        if body["newChat"] as? Bool == true { app.openChat(restoring: false) }
        if let section { app.navigate(.page(section)) }
        if let mode {
            if mode == .review { app.reviewDay = now() }
            if mode == .dream { app.dreamDay = Calendar.current.startOfDay(for: now()) }
            app.mode = mode
        }
        if let show = body["showSettings"] as? Bool { app.showSettings = show }
        if let show = body["hudVisible"] as? Bool { hudVisible = show }
    }

    fileprivate func terminate() {
        app?.cancel()
        app?.firstPanel = nil
        app?.firstReady = false
        app?.showSettings = false
        app?.showLogin = false
        app?.showSearch = false
        NotificationCenter.default.post(name: Self.dismissSheets, object: nil)
        // AppKit can veto terminate while an onboarding/settings sheet is
        // active. Give SwiftUI a transaction to dismiss it before quitting.
        Task { @MainActor in
            for attempt in 0..<8 {
                try? await Task.sleep(for: .milliseconds(120))
                let parents = NSApp.windows.filter { $0.attachedSheet != nil }
                if parents.isEmpty { break }
                if attempt == 4 {
                    for parent in parents {
                        if let sheet = parent.attachedSheet { parent.endSheet(sheet, returnCode: .cancel) }
                    }
                }
            }
            NSApp.terminate(nil)
        }
    }

    fileprivate func route(_ method: String, _ path: String, _ body: JSONObject) async throws -> Any {
        guard let app, let memories else { throw ControlError("Desktop not ready", 503) }
        if method == "GET" { try checkFields(body,keys:[]) }
        switch (method, path) {
        case ("GET", "/v1/sandbox/health"):
            return ["ok": true, "bundleId": Bundle.main.bundleIdentifier ?? "", "pid": getpid(), "world": world] as JSONObject
        case ("GET", "/v1/sandbox/state"): break
        case ("POST", "/v1/sandbox/permissions"):
            guard !body.isEmpty, body.keys.allSatisfy(Self.keys.contains),
                  let changes = try? JSONDecoder().decode([String: Bool].self, from: JSONSerialization.data(withJSONObject: body))
            else { throw ControlError("Invalid permissions") }
            await setPermissions(changes)
            return ["permissions": permissions]
        case ("POST", "/v1/sandbox/clock"):
            try changeClock(body)
            return clockState
        case ("GET", "/v1/sandbox/notifications"):
            let last = DreamNotifications.shared.lastCheck
            return ["deliveryCount": deliveryCount, "delivered": delivered.map(\.json), "lastCheck": last?.reason.rawValue as Any? ?? NSNull(),
                    "lastCheckAt": last.map { iso.string(from: $0.at) } as Any? ?? NSNull()] as JSONObject
        case ("POST", "/v1/sandbox/notifications/click"):
            try checkFields(body,keys:["id"])
            guard let id = body["id"] as? String, click(id: id) else { throw ControlError("Unknown notification", 404) }
            return ["ok": true]
        case ("POST", "/v1/sandbox/navigate"): try navigate(body, app)
        case ("POST", "/v1/sandbox/chat/send"):
            try checkFields(body,keys:["text","newChat"],booleans:["newChat"])
            guard let text = body["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ControlError("Missing chat text")
            }
            guard app.pending == nil, !app.firstRunning, app.chatInput.pendingTransfers == 0 else {
                throw ControlError("Chat busy", 409)
            }
            try requireAgent(app.chatInput.agent)
            if body["newChat"] as? Bool == true { app.openChat(restoring: false) }
            app.draft = text
            app.send(records: memories.records)
            guard app.pending != nil else { throw ControlError("Chat was not submitted", 409) }
        case ("POST", "/v1/sandbox/chat/cancel"):
            try checkFields(body,keys:[])
            guard let pending = app.pending, app.chatID == pending, !app.voice.active else {
                throw ControlError("No cancellable Home turn in this chat", 409)
            }
            app.cancel()
        case ("POST", "/v1/sandbox/voice/event"): try voiceEvent(body, app, memories)
        case ("POST", "/v1/sandbox/dream/trigger"):
            try checkFields(body,keys:["kind"])
            switch body["kind"] as? String {
            case "check", "scheduledCheck":
                let manual = body["kind"] as? String == "check"
                // The control server can become available before the initial
                // connector scan. Avoid racing the native tick's receipt guard.
                let hub = ConnectorHub.shared
                if hub.lastRefresh == nil || hub.refreshing { await hub.refreshAndWait() }
                let busy = dream.sandboxTickActive
                let check = now()
                dream.tick(app: app, memories: memories, manual: manual)
                lastDreamCheck = check
                dreamCheckCount += 1
                lastDreamStarted = !busy && dream.sandboxTickActive
                if lastDreamStarted { lastDreamSkip = nil }
                else if busy { lastDreamSkip = "busy" }
                else if dream.paused { lastDreamSkip = "paused" }
                else if app.homeAccess != .full { lastDreamSkip = "full_access_required" }
                else if app.pending != nil { lastDreamSkip = "chat_pending" }
                else if hub.lastRefresh == nil || hub.refreshing { lastDreamSkip = "connectors_pending" }
                else if !manual && !dream.canStart(at: check, manual: false) { lastDreamSkip = "not_due" }
                else if dream.history.cursor == nil && dream.issue == nil { lastDreamSkip = "first_authorization_required" }
                else { lastDreamSkip = dream.issue ?? "not_ready" }
                return ["ok": true, "started": lastDreamStarted, "checkCount": dreamCheckCount,
                        "skip": lastDreamSkip as Any? ?? NSNull(), "clockIso": iso.string(from:check)] as JSONObject
            case "noticeCheck": try await checkNotices(app)
            default: throw ControlError("Unknown Dream check")
            }
            return ["ok": true, "clockIso": iso.string(from: now())] as JSONObject
        case ("GET", "/v1/sandbox/hooks"): return hooks
        case ("POST", "/v1/sandbox/screenshot"):
            try checkFields(body,keys:["path"])
            guard let path = body["path"] as? String, path.hasPrefix("/"), !path.utf8.contains(0),
                  (path as NSString).pathExtension.lowercased() == "png" else { throw ControlError("Expected absolute PNG path") }
            return try screenshot(path)
        case ("POST", "/v1/sandbox/quit"):
            try checkFields(body,keys:[])
            return ["ok": true]
        default: throw ControlError("Unknown control endpoint", 404)
        }
        return state(app, memories)
    }

    private func screenshot(_ path: String) throws -> JSONObject {
        let url = URL(fileURLWithPath:path)
        let temp = Self.scratchDirectory
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == temp.resolvingSymlinksInPath().path,
              !url.lastPathComponent.hasPrefix("."), !path.split(separator:"/").contains(".."),
              (try? FileManager.default.attributesOfItem(atPath:path)) == nil
        else { throw ControlError("Use a new PNG file directly under this world's tmp directory",403) }
        guard let captured = captureWindow, let view = captured.contentView else {
            throw ControlError("Window is not ready", 503)
        }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        let width = Int(ceil(bounds.width * 2)), height = Int(ceil(bounds.height * 2))
        guard width > 0, height > 0, width <= 16384, height <= 16384, width * height <= 48_000_000,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw ControlError("Cannot allocate screenshot bitmap", 500) }
        bitmap.size = bounds.size
        view.cacheDisplay(in: bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw ControlError("Cannot encode screenshot", 500)
        }
        try png.write(to:url,options:.withoutOverwriting)
        return ["ok": true, "path": path, "width": width, "height": height, "scale": 2,
                "surface": captured === window ? "main" : "sheet"]
    }
}

/// The listener and each request run on the main queue. One request per connection,
/// bounded reads and an idle deadline keep incomplete clients from pinning the app.
@MainActor private final class SandboxServer {
    private var listener: NWListener?
    private var peers: [UUID: SandboxPeer] = [:]
    private let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    private var manifest: URL?

    func start(port: UInt16, file: URL) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    do {
                        guard let actual = self.listener?.port else { throw ControlError("Missing control port") }
                        let payload: JSONObject = ["port": Int(actual.rawValue), "pid": getpid(), "token": self.token]
                        let data = try JSONSerialization.data(withJSONObject: payload)
                        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true,
                                                                attributes: [.posixPermissions: 0o700])
                        // umask(077) was installed before any SwiftUI work.
                        try data.write(to: file, options: .atomic)
                        self.manifest = file
                    } catch { self.fail(error) }
                case .failed(let error), .waiting(let error): self.fail(error)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self, self.peers.count < 32, let port = self.listener?.port,
                      case .hostPort(.ipv4(let host), _) = connection.endpoint, host == .loopback else {
                    connection.cancel()
                    return
                }
                let id = UUID()
                let peer = SandboxPeer(connection, port: port.rawValue, token: self.token) { [weak self] quit in
                    self?.peers[id] = nil
                    if quit { self?.stop() }
                }
                self.peers[id] = peer
                peer.start()
            }
        }
        listener.start(queue: .main)
    }

    private func fail(_ error: Error) {
        fputs("Jarvis Sandbox control unavailable: \(error.localizedDescription)\n", stderr)
        stop()
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        if let manifest, let data = try? Data(contentsOf: manifest),
           let json = try? JSONSerialization.jsonObject(with: data) as? JSONObject,
           json["pid"] as? Int32 == getpid(), json["token"] as? String == token {
            try? FileManager.default.removeItem(at: manifest)
        }
        SandboxRuntime.shared.terminate()
    }
}

@MainActor private final class SandboxPeer {
    private let connection: NWConnection
    private let port: UInt16
    private let token: String
    private let finish: (Bool) -> Void
    private var buffer = Data()
    private var request: (method: String, path: String, length: Int)?
    private var routed = false
    private static let separator = Data("\r\n\r\n".utf8)

    init(_ connection: NWConnection, port: UInt16, token: String, finish: @escaping (Bool) -> Void) {
        self.connection = connection
        self.port = port
        self.token = token
        self.finish = finish
    }

    func start() {
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !self.routed else { return }
            self.reject(ControlError("Request timed out", 408))
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, eof, error in
            MainActor.assumeIsolated {
                guard let self, !self.routed else { return }
                do {
                    if let data { self.buffer.append(data) }
                    if self.request == nil {
                        if let end = self.buffer.range(of: Self.separator) {
                            guard end.lowerBound <= 16384 else { throw ControlError("Headers too long", 431) }
                            try self.parse(Data(self.buffer[..<end.lowerBound]))
                            self.buffer = Data(self.buffer[end.upperBound...])
                        } else if self.buffer.count > 16384 { throw ControlError("Headers too long", 431) }
                    }
                    guard let request = self.request, self.buffer.count >= request.length else {
                        guard !eof, error == nil else { throw ControlError("Incomplete request") }
                        self.receive()
                        return
                    }
                    guard self.buffer.count == request.length else { throw ControlError("Unexpected trailing data") }
                    var body = JSONObject()
                    if !self.buffer.isEmpty {
                        guard let json = try? JSONSerialization.jsonObject(with: self.buffer) as? JSONObject else {
                            throw ControlError("Expected a JSON object")
                        }
                        body = json
                    }
                    self.routed = true
                    Task { @MainActor in
                        do {
                            let result = try await SandboxRuntime.shared.route(request.method, request.path, body)
                            self.reply(200, result, quit: request.path == "/v1/sandbox/quit")
                        } catch { self.reject(error) }
                    }
                } catch { self.reject(error) }
            }
        }
    }

    private func parse(_ data: Data) throws {
        guard let string = String(data: data, encoding: .ascii) else { throw ControlError("Invalid headers") }
        let lines = string.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else {
            throw ControlError("Invalid request line")
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw ControlError("Invalid header") }
            let name = line[..<colon].lowercased()
            guard headers[name] == nil, name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
            else { throw ControlError("Invalid or duplicate header") }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["origin"] == nil,
              headers["host"] == "127.0.0.1:\(port)" || headers["host"] == "localhost:\(port)" else {
            throw ControlError("Loopback clients only", 403)
        }
        let supplied = Array((headers["authorization"] ?? "").utf8), expected = Array("Bearer \(token)".utf8)
        guard supplied.count == expected.count, supplied.withUnsafeBytes({ a in
            expected.withUnsafeBytes { b in timingsafe_bcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 }
        }) else { throw ControlError("Unauthorized", 401) }
        let lengthString = headers["content-length"] ?? "0"
        guard headers["transfer-encoding"] == nil, headers["content-encoding"] == nil,
              lengthString.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(lengthString)
        else { throw ControlError("Expected a fixed-length request") }
        guard length <= 4_194_304 else { throw ControlError("Request too large", 413) }
        request = (String(parts[0]), String(parts[1]), length)
        if headers["expect"]?.lowercased() == "100-continue" {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }
    }

    private func reject(_ error: Error) {
        let issue = error as? ControlError ?? ControlError("Control operation failed", 500)
        reply(issue.status, ["ok": false, "error": issue.message] as JSONObject)
    }

    private func reply(_ status: Int, _ value: Any, quit: Bool = false) {
        routed = true
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else {
            reject(ControlError("Could not encode response", 500))
            return
        }
        let header = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\n" +
                     "Content-Length: \(data.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + data, completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.connection.cancel()
                self.finish(quit)
            }
        })
    }
}

private struct SandboxWindowProbe: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            SandboxRuntime.shared.window = window
            if SandboxRuntime.headless {
                // Keep the real hosting view mounted, including its display list,
                // without presenting a foreground window or accepting user input.
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                window.hidesOnDeactivate = false
                window.isExcludedFromWindowsMenu = true
                // Hidden captures use a consistent desktop-sized viewport even
                // when the test host is connected through a narrow remote screen.
                DispatchQueue.main.async { [weak window] in
                    window?.setContentSize(NSSize(width: 1210, height: 780))
                }
            }
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}

struct SandboxHUDView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var runtime = SandboxRuntime.shared
    private let mint = Color(red: 0.29, green: 0.89, blue: 0.73)
    private var permissionLabels: [String] {
        [app.t("通知", "Notifications"), app.t("磁盘", "Disk"), app.t("日历", "Calendar"),
         app.t("辅助功能", "Accessibility"), app.t("麦克风", "Microphone")]
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if runtime.hudVisible {
                panel.transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            Button { runtime.hudVisible.toggle() } label: {
                HStack(spacing: 5) {
                    Circle().fill(mint).frame(width: 6, height: 6)
                    Text("SANDBOX").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.8)
                    Image(systemName: runtime.hudVisible ? "chevron.down" : "chevron.up").font(.system(size: 9))
                }
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(Color(white: 0.095).opacity(0.96), in: Capsule())
                .overlay(Capsule().strokeBorder(mint.opacity(0.38)))
            }.buttonStyle(.plain).help("Sandbox HUD  ⌘⌥⇧S").accessibilityIdentifier("sandbox.toggle")
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.16), value: runtime.hudVisible)
        .padding(.trailing, 18).padding(.bottom, 14)
        .background(SandboxWindowProbe().frame(width: 0, height: 0))
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "shippingbox").foregroundStyle(mint)
                Text(runtime.world).lineLimit(1).font(.headline).truncationMode(.middle)
                Spacer()
                Button(app.t("重置", "Reset")) {
                    runtime.setOffset(0)
                    Task { await runtime.setPermissions(Dictionary(uniqueKeysWithValues: SandboxRuntime.keys.map { ($0, true) })) }
                }.help(app.t("还原时间并允许全部虚拟权限", "Restore time and grant all virtual permissions"))
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(runtime.now(), format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second())
                    .font(.system(size: 21, weight: .medium, design: .rounded)).monospacedDigit()
            }
            HStack {
                Button("+1h") { runtime.setOffset(runtime.offsetSec + 3600) }
                Button("22:00") { runtime.tonight() }
                Button(app.t("实时时间", "Real time")) { runtime.setOffset(0) }
            }
            Divider()
            ForEach(Array(SandboxRuntime.keys.enumerated()), id: \.element) { index, key in
                Toggle(permissionLabels[index], isOn: Binding(get: { runtime.permissions[key] == true },
                    set: { value in Task { await runtime.setPermissions([key: value]) } }))
                    .toggleStyle(.switch).tint(mint).accessibilityIdentifier("sandbox.permission." + key)
            }
            Divider()
            HStack {
                Button {
                    if let item = runtime.delivered.last { runtime.click(id: item.id) }
                } label: {
                    Label("\(runtime.delivered.count)", systemImage: "bell")
                }.disabled(runtime.delivered.isEmpty).help(app.t("打开最后一条通知", "Open last notification"))
                Spacer()
                Label("\(runtime.hooks.count) hooks", systemImage: "waveform.path.ecg")
            }.monospacedDigit()
            HStack(spacing: 6) {
                ForEach(SectionID.allCases) { section in
                    Button { app.navigate(.page(section)) } label: {
                        Image(systemName: section.icon).frame(maxWidth: .infinity)
                    }.help(section.title(app.english))
                }
                Button { app.showSettings = true } label: {
                    Image(systemName: "gearshape").frame(maxWidth: .infinity)
                }.help(app.t("设置", "Settings"))
            }
        }
        .buttonStyle(.bordered).controlSize(.small).font(.callout)
        .padding(16).frame(width: 272)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(mint.opacity(0.26)))
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
    }
}
#endif
