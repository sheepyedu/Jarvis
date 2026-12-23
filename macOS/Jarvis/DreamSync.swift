import Darwin
import EventKit
import Foundation
import SQLite3

/// Optional in-process refresh for previously configured connectors without a scheduler.
/// The normal one-minute app timer calls tick. It never waits for a network request.
@MainActor final class DreamSync {
    static let shared = DreamSync()
    private var job: Task<Void, Never>?
    var active: Bool { job != nil }
    private var lastTick = Date.distantPast

    func tick(app: JarvisStore, hub: ConnectorHub) {
        #if !JARVIS_MEMORY_TEST && !JARVIS_PREVIEW
            let now = Date()
            let root = app.home.deletingLastPathComponent()
            guard root.path == ConnectorBridge.home.path, job == nil,
                !app.storageProblem, now.timeIntervalSince(lastTick) >= 45 || now < lastTick
            else { return }
            lastTick = now
            job = Task {
                defer { job = nil }
                // The same timer can have just issued hub.refresh().
                for _ in 0..<50 where hub.refreshing { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled, hub.lastRefresh != nil, !hub.refreshing, hub.busyID == nil else { return }
                // Sync follows the connector's own enrollment and timing, independently
                // of what the Home model may read. Dreaming enforces its own access check.
                let selected = hub.items.filter(DreamSyncRun.candidate)
                guard !selected.isEmpty else { return }
                let allowed: @Sendable (String) async -> Bool = { id in
                    await MainActor.run {
                        !app.storageProblem && hub.busyID == nil
                            && hub.items.contains { $0.id == id && DreamSyncRun.candidate($0) }
                    }
                }
                let worker = DreamSyncRun(root: root, home: FileManager.default.homeDirectoryForCurrentUser)
                let result = await Task.detached(priority: .utility) {
                    try? await worker.refresh(
                        items: selected, now: { Date() }, permitted: allowed,
                        scheduled: { DreamSyncRun.managed($0) },
                        execute: { action, runtime in
                            // A timer may run before the active app has received its own
                            // calendar grant. Never request permission or dirty a good
                            // snapshot with a background authorization failure.
                            if action.id=="calendar" && EKEventStore.authorizationStatus(for:.event) != .fullAccess {
                                return DreamSyncRun.Outcome.authorization
                            }
                            return await DreamSyncRun.launch(action, runtime: runtime, permitted: allowed)
                        })
                }.value
                if let result, !result.isEmpty, !hub.refreshing { hub.refresh() }
            }
        #endif
    }
}

struct DreamSyncRun: Sendable {
    static let interval: TimeInterval = 20 * 60
    let root: URL
    let home: URL

    struct Action: Equatable, Sendable {
        let id: String
        let arguments: [String]
    }

    struct Attempt: Codable, Sendable {
        let started: Date
        var success: Bool?
        var runtime: String?
        var failure: Outcome?
    }

    enum Outcome: String, Codable, Sendable {
        case ok, missingRuntime, invalidEnvironment, launchFailure, interactionGuard
        case authorization, transport, provider, cancelled, timeout, interrupted
    }

    typealias Runtime = ConnectorRuntime
    func resolveRuntime() -> Runtime? { ConnectorRuntime.resolve(home: home) }

    static func candidate(_ item: ConnectorInfo) -> Bool {
        guard ConnectorTiming.cloud.contains(item.provider),
            item.timed, item.lastSync != nil, !item.scheduled, !item.legacySchedule
        else { return false }
        // A local-only Zoom snapshot is not a cloud grant.
        return item.id != "zoom" || item.zoomDays != nil
    }

    /// Check the actual cloud snapshot independently of any newer local Zoom scan.
    /// Only state, option flags and the existence of an account binding enter the scheduler.
    func due(_ item: ConnectorInfo, at now: Date) throws -> Action? {
        guard Self.candidate(item) else { return nil }
        let fm = FileManager.default
        let id = item.provider
        let slot = ConnectorAccount(item.id)
        let profile = slot?.directory(root) ?? root
        guard slot?.safe(root) != false, !fm.fileExists(atPath: profile.appendingPathComponent(id + "/paused").path),
            !fm.fileExists(
                atPath: home.appendingPathComponent("Library/LaunchAgents/local.jarvis." + item.id + ".sync.plist").path)
        else { return nil }
        return try MemoryTools.withCache(root: profile, file: "connectors/records") { db in
            let sql = """
                SELECT strftime('%s',s.last_ok),s.window,
                    json_extract(o.options,'$.days'), json_extract(o.options,'$.chat'),
                    json_array_length(o.options,'$.include'),s.last_error IS NOT NULL
                FROM state s LEFT JOIN snapshot_options o USING(source)
                WHERE s.source=? AND length(s.account)>0 AND s.last_ok IS NOT NULL
                  AND (s.last_error IS NULL OR s.last_error IN
                    ('ConnectionError','ConnectTimeout','ReadTimeout','Timeout','TimeoutError','TransportError','http_429')
                    OR (s.source IN ('gmail:default','imap:default') AND s.last_error IN
                        ('SSLEOFError','ConnectionResetError','ConnectionAbortedError','BrokenPipeError','gaierror'))
                    OR s.last_error GLOB 'http_5[0-9][0-9]')
                """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement,
                sqlite3_stmt_readonly(stmt) == 1,
                sqlite3_bind_text(stmt, 1, id + ":default", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    == SQLITE_OK,
                sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL,
                sqlite3_column_double(stmt, 0) > 0, !item.issue || item.backgroundFailure != nil || sqlite3_column_int(stmt, 5) == 1,
                now.timeIntervalSince1970 - sqlite3_column_double(stmt, 0) >= item.syncInterval
            else { return nil }
            let window = Int(sqlite3_column_int64(stmt, 1))
            guard (1...10000).contains(window) else { return nil }
            switch id {
            case "gmail", "imap", "notion":
                // The existing connector reuses the profile's own stored window.
                return Action(id: item.id, arguments: ["sync", id])
            case "calendar":
                guard sqlite3_column_int(stmt, 4) > 0 else { return nil }
                return Action(id: id, arguments: ["calendar", "sync"])
            case "zoom":
                let days = Int(sqlite3_column_int(stmt, 2))
                let chat = sqlite3_column_int(stmt, 3) == 1
                guard sqlite3_column_type(stmt, 2) == SQLITE_INTEGER, sqlite3_column_type(stmt, 3) == SQLITE_INTEGER,
                    (1...30).contains(days), days == item.zoomDays, chat == item.zoomChat
                else { return nil }
                return Action(id: id, arguments: ["zoom", "sync", "--days", String(days)] + (chat ? ["--chat"] : []))
            default: return nil
            }
        }
    }

    /// Never load, replace, modify, or manually kick a launchd service.
    static func managed(_ id: String) -> Bool {
        let job = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.jarvis.connector.sync.plist")
        if ConnectorBridge.unifiedSchedule(job).contains(id) { return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["print", "gui/\(getuid())/local.jarvis.\(id).sync"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch { return true }
    }

    // The signed helper validates the command and disables keychain UI for --sync.
    static func launch(_ action: Action, runtime: Runtime?, permitted: @Sendable (String) async -> Bool) async
        -> Outcome
    {
        guard let runtime else { return .missingRuntime }
        guard await permitted(action.id) else { return .cancelled }
        let p = Process()
        p.executableURL = runtime.executable
        p.currentDirectoryURL = runtime.base
        p.arguments = ConnectorAccount.arguments(action.id, "--sync") + action.arguments
        p.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PYTHON_KEYRING_BACKEND": "keyring.backends.macOS.Keyring",
            "GH_PROMPT_DISABLED": "1",
        ]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return .launchFailure }
        let deadline = ContinuousClock.now.advanced(by: .seconds(240))
        while p.isRunning {
            try? await Task.sleep(for: .milliseconds(500))
            let enabled = await permitted(action.id)
            if !enabled || Task.isCancelled || ContinuousClock.now >= deadline {
                if p.isRunning { p.terminate() }
                return !enabled || Task.isCancelled ? .cancelled : .timeout
            }
        }
        guard p.terminationReason == .exit else { return .interrupted }
        switch p.terminationStatus {
        case 0: return .ok
        case 69: return .transport
        case 70: return .provider
        case 78: return .interactionGuard
        case 79: return .authorization
        default: return .invalidEnvironment
        }
    }

    /// A short durable attempt record survives restarts. No message, option, credential
    /// or process output is persisted. The lock also covers the interval before commit.
    func refresh(
        items: [ConnectorInfo], now: @Sendable () -> Date,
        permitted: @Sendable (String) async -> Bool, scheduled: @Sendable (String) -> Bool,
        execute: @Sendable (Action, Runtime?) async -> Outcome
    ) async throws -> [String: Bool] {
        let candidates = items.filter(Self.candidate)
        guard !candidates.isEmpty else { return [:] }
        let directory = root.appendingPathComponent("dreaming")
        let fm = FileManager.default
        try fm.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return [:] }
        let lock = open(
            directory.appendingPathComponent("sync-v1.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { return [:] }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return [:] }
        let file = directory.appendingPathComponent("sync-v1.json")
        var state: [String: Attempt] = [:]
        if fm.fileExists(atPath: file.path) {
            state = try JSONDecoder().decode([String: Attempt].self, from: LocalConnector.read(file, max: 65536))
        }
        func save() throws {
            let tmp = directory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: tmp) }
            guard
                fm.createFile(
                    atPath: tmp.path, contents: try JSONEncoder().encode(state),
                    attributes: [.posixPermissions: 0o600]),
                rename(tmp.path, file.path) == 0
            else { throw MemoryTools.Issue.unavailable }
        }
        var results: [String: Bool] = [:]
        let runtime = resolveRuntime()
        for item in candidates {
            try Task.checkCancellation()
            let id = item.id
            let clock = now()
            if let previous = state[id], clock.timeIntervalSince(previous.started) >= -60, clock.timeIntervalSince(previous.started) < item.syncInterval {
                // A newly installed version may repair a prior failure. Never repeat a
                // success, an interrupted attempt, or a failure from the same version.
                guard previous.success == false, let runtime, previous.runtime != runtime.version else { continue }
            }
            guard await permitted(id), !scheduled(id) else {continue}
            let action:Action
            do {guard let dueAction=try due(item,at:clock) else {continue};action=dueAction}
            catch is CancellationError {throw CancellationError()}
            catch {state[id]=Attempt(started:clock,success:false,runtime:runtime?.version,failure:.invalidEnvironment);try save();results[id]=false;continue}
            state[id] = Attempt(started: clock, runtime: runtime?.version)
            try save()
            let result = await execute(action, runtime)
            results[id] = result == .ok
            state[id]?.success = result == .ok
            state[id]?.failure = result == .ok ? nil : result
            try save()
        }
        return results
    }
}
