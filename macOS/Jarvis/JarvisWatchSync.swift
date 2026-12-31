import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - macOS <-> watchOS iCloud Drive Sync Models (Matches watchOS/SharedCore/WatchSyncModels.swift)

struct WatchSyncedTodoItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let dueAt: Date?
    let priority: Bool
    let createdAt: Date
    let finishedAt: Date?
    let domain: String?
    let sourceLabel: String?
    let hasCompletionProposal: Bool
}

struct WatchSyncedTodoSnapshot: Codable, Equatable, Sendable {
    let version: Int
    let updatedAt: Date
    let sourceHost: String
    let includesPrivate: Bool
    let completedTodayCount: Int
    let openCount: Int
    let todayOrOverdueCount: Int
    let items: [WatchSyncedTodoItem]
    let acknowledgedActionIds: [UUID]
}

struct WatchSyncedTodoAction: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let todoId: UUID
    let completed: Bool
    let actedAt: Date
    let deviceId: String
    // ISO 8601 in v1 is second-granular. Keep it for older clients.
    var actedAtMs: Int64? = nil

    var timestamp: Date {
        guard let ms = actedAtMs else { return actedAt }
        let precise = Date(timeIntervalSince1970: Double(ms) / 1000)
        return abs(precise.timeIntervalSince(actedAt)) < 1.001 ? precise : actedAt
    }
}

struct WatchSyncedAudioFilterStats: Codable, Equatable, Sendable {
    let mode: String?
    let sensitivity: String?
    let sampleRate: Int?
    let codec: String?
    let monitoredDurationSec: Double?
    let keptDurationSec: Double?
    let rejectedSilenceSec: Double?
    let rejectedNoiseSec: Double?
    let interruptionCount: Int?
    let routeChangeCount: Int?
}

struct WatchSyncedAudioManifest: Codable, Equatable, Sendable {
    let version: Int
    let source: String?
    let sessionId: String?
    let clipIndex: Int?
    let audioFile: String?
    let startedAtMs: Int64
    let endedAtMs: Int64
    let audioDurationSec: Double
    let filter: WatchSyncedAudioFilterStats?
}

struct WatchSyncConfig: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var containerID: String = "iCloud.com.jarvis.pulse"
    var customDocumentsPath: String? = nil
    var includePrivateTodos: Bool = false
}

struct WatchRecordingStats: Equatable, Sendable {
    var clipCount: Int = 0
    var monitoredSeconds: Double = 0
    var keptSeconds: Double = 0
    var interruptionRecoveries: Int = 0

    var savedPercent: Int {
        guard monitoredSeconds > 1 else { return 0 }
        return Int((max(0, min(1, 1.0 - keptSeconds / monitoredSeconds)) * 100.0).rounded())
    }
}

private struct WatchAppliedOpsLedger: Codable {
    var ids: [UUID] = []
    // Optional for v1 ledgers. Keep ordering metadata only, never task contents.
    var latest: [String: WatchOperationStamp]? = nil
}

private struct WatchOperationStamp: Codable, Comparable {
    let milliseconds: Int64
    let id: UUID
    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.milliseconds != rhs.milliseconds { return lhs.milliseconds < rhs.milliseconds }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

// MARK: - Mac-Side Apple Watch iCloud Bridge

/// Bridges macOS Jarvis with the standalone Apple Watch app via a shared iCloud Drive container
/// (`~/Library/Mobile Documents/iCloud~com~jarvis~watch/Documents` by default).
///
/// Works seamlessly even with non-sandboxed / ad-hoc signed macOS Jarvis builds because macOS
/// CloudDocs syncs `~/Library/Mobile Documents/<container>/Documents` automatically.
@MainActor
final class JarvisWatchSync: ObservableObject {
    static let shared = JarvisWatchSync()

    @Published var config: WatchSyncConfig {
        didSet { saveConfig() }
    }
    @Published private(set) var lastSyncAt: Date?
    @Published private(set) var lastExportedOpenCount: Int = 0
    @Published private(set) var lastExportedTodayCount: Int = 0
    @Published private(set) var appliedActionsCount: Int = 0
    @Published private(set) var recordingStats = WatchRecordingStats()
    @Published private(set) var containerAvailable: Bool = false
    @Published private(set) var lastError: String?

    let stateRoot: URL
    private let fileManager: FileManager
    private let homeURL: URL
    private var ledger: WatchAppliedOpsLedger
    private var lastPayloadFingerprint: Data?
    private var deskObserver: AnyCancellable?
    private var memoryObserver: AnyCancellable?
    private var debouncedExportTask: Task<Void, Never>?

    init(
        stateRoot: URL = ConnectorBridge.home.appendingPathComponent("watch", isDirectory: true),
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) {
        self.stateRoot = stateRoot
        self.homeURL = homeURL
        self.fileManager = fileManager
        self.config = Self.loadConfig(from: stateRoot, fileManager: fileManager)
        self.ledger = Self.loadAppliedOps(from: stateRoot, fileManager: fileManager)
        refreshAvailability()
    }

    var documentsURL: URL {
        if let custom = config.customDocumentsPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           custom.hasPrefix("/"), !custom.utf8.contains(0) {
            let chosen = URL(fileURLWithPath: custom, isDirectory: true).standardizedFileURL
            if chosen.path != "/" && chosen.path != homeURL.standardizedFileURL.path {
                return chosen
            }
        }
        let tildeName = config.containerID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".", with: "~")
        let safeFolder = tildeName.isEmpty ? "iCloud~com~jarvis~pulse" : tildeName
        return homeURL
            .appendingPathComponent("Library/Mobile Documents", isDirectory: true)
            .appendingPathComponent(safeFolder, isDirectory: true)
            .appendingPathComponent("Documents", isDirectory: true)
            .standardizedFileURL
    }

    var recordingsURL: URL {
        documentsURL.appendingPathComponent("Recordings", isDirectory: true)
    }

    var todosDirectoryURL: URL {
        documentsURL.appendingPathComponent("Todos", isDirectory: true)
    }

    var todoSnapshotURL: URL {
        todosDirectoryURL.appendingPathComponent("snapshot-v1.json")
    }

    var todoActionsURL: URL {
        todosDirectoryURL.appendingPathComponent("actions", isDirectory: true)
    }

    /// Binds live observers so Mac Todo edits immediately propagate to Apple Watch via iCloud.
    func bind(app: JarvisStore, memories: MemoryStore) {
        guard deskObserver == nil else { return }
        deskObserver = app.$desk
            .dropFirst()
            .sink { [weak self, weak app, weak memories] _ in
                guard let self, let app, let memories else { return }
                self.scheduleDebouncedSync(app: app, memories: memories)
            }
        memoryObserver = memories.$memoryIndex
            .dropFirst()
            .sink { [weak self, weak app, weak memories] _ in
                guard let self, let app, let memories else { return }
                self.scheduleDebouncedSync(app: app, memories: memories)
            }
        tick(app: app, memories: memories)
    }

    func tick(app: JarvisStore, memories: MemoryStore) {
        guard config.enabled else { return }
        syncNow(app: app, memories: memories, forceExport: false)
    }

    /// Runs a full bidirectional sync cycle:
    /// 1. Ingests append-only Watch todo completion actions (`Todos/actions/*.json`).
    /// 2. Exports an atomic `Todos/snapshot-v1.json` for Watch & Complications.
    /// 3. Refreshes Watch speech-clip statistics from `Recordings/**/*.jarvis-audio.json`.
    @discardableResult
    func syncNow(app: JarvisStore, memories: MemoryStore, forceExport: Bool = true) -> Int {
        refreshAvailability()
        guard config.enabled else { return 0 }
        // Only write to iCloud Drive if either custom folder is configured or iCloud Mobile Documents exists.
        guard containerAvailable || config.customDocumentsPath != nil else { return 0 }

        lastError = nil
        let applied = ingestWatchTodoActions(app: app, memories: memories)
        exportTodosSnapshot(app: app, memories: memories, force: forceExport || applied > 0)
        recordingStats = scanRecordingStats()
        lastSyncAt = Date()
        return applied
    }

    func refreshAvailability() {
        if let custom = config.customDocumentsPath, !custom.isEmpty {
            var isDir: ObjCBool = false
            containerAvailable = fileManager.fileExists(atPath: custom, isDirectory: &isDir) && isDir.boolValue
            return
        }
        let mobileDocs = homeURL.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        var isDir: ObjCBool = false
        containerAvailable = fileManager.fileExists(atPath: mobileDocs.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - 1. Ingest Append-Only Watch Actions

    @discardableResult
    func ingestWatchTodoActions(app: JarvisStore, memories: MemoryStore) -> Int {
        let dir = todoActionsURL
        guard let entries = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else { return 0 }

        var actions: [(url: URL, action: WatchSyncedTodoAction)] = []
        let decoder = Self.makeDecoder()
        var knownSet = Set(ledger.ids)

        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                let target = entry.deletingLastPathComponent().appendingPathComponent(
                    String(name.dropFirst().dropLast(".icloud".count))
                )
                try? fileManager.startDownloadingUbiquitousItem(at: target)
                continue
            }
            guard entry.pathExtension.lowercased() == "json",
                  let vals = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  vals.isRegularFile == true, vals.isSymbolicLink != true,
                  let data = coordinatedRead(at: entry),
                  data.count <= 32_768,
                  let decoded = try? decoder.decode(WatchSyncedTodoAction.self, from: data)
            else { continue }

            actions.append((entry, decoded))
        }

        // Stable ordering within one delivery and across delayed iCloud batches.
        actions.sort {
            if $0.action.timestamp != $1.action.timestamp { return $0.action.timestamp < $1.action.timestamp }
            return $0.action.id.uuidString < $1.action.id.uuidString
        }
        var appliedNow = 0
        var receipts = [UUID]()
        var files = [URL]()
        var latest = ledger.latest ?? [:]
        var failed = Set<UUID>()
        var touched = Set<UUID>()
        let now = Date()

        for (fileURL, action) in actions {
            guard !failed.contains(action.id) else { continue }
            let key = action.todoId.uuidString
            // A watch clock set ahead must not block later legitimate changes.
            let at = min(action.timestamp, now)
            let stamp = WatchOperationStamp(milliseconds: Int64((at.timeIntervalSince1970 * 1000).rounded()), id: action.id)
            if knownSet.insert(action.id).inserted, latest[key].map({ $0 < stamp }) ?? true {
                let visible = TaskSync.visible(memories.records, app.desk, at: now, finished: false)
                    + TaskSync.visible(memories.records, app.desk, at: now, finished: true)
                if var target = app.desk.todos.first(where: { $0.id == action.todoId })
                    ?? visible.first(where: { $0.id == action.todoId }),
                    target.privateTaskID == nil || config.includePrivateTodos {
                    if (target.finished != nil) != action.completed {
                        if action.completed { target.resolveProposal(completed: true, at: at) }
                        else { target.finished = nil }
                        guard app.persist(target) else {
                            failed.insert(action.id)
                            lastError = app.t("待办保存失败，将自动重试。", "Could not save to-do. Will retry.")
                            continue
                        }
                        app.syncTasks()
                    }
                    latest[key] = stamp
                    appliedNow += 1
                }
            }
            // Also refresh an old receipt that fell outside the snapshot tail.
            if touched.insert(action.id).inserted { receipts.append(action.id) }
            files.append(fileURL)
        }

        if !receipts.isEmpty {
            let ids = Array((ledger.ids.filter { !touched.contains($0) } + receipts).suffix(10_000))
            let retained = Set(ids)
            let saved = WatchAppliedOpsLedger(ids: ids, latest: latest.filter { retained.contains($0.value.id) })
            do {
                try saveAppliedOps(saved)
                ledger = saved
                files.forEach { coordinatedRemove(at: $0) }
                appliedActionsCount += appliedNow
            } catch {
                lastError = error.localizedDescription
                // Keep the actions available for retry. Never issue an uncommitted receipt.
                return 0
            }
        }

        return appliedNow
    }

    // MARK: - 2. Export Atomic Snapshot for Apple Watch

    func exportTodosSnapshot(app: JarvisStore, memories: MemoryStore, force: Bool = false) {
        let now = Date()
        let cal = Calendar.current
        let includePrivate = config.includePrivateTodos

        let rawOpen = TaskSync.visible(memories.records, app.desk, at: now, finished: false)
        let rawFinished = TaskSync.visible(memories.records, app.desk, at: now, finished: true)

        let open = rawOpen.filter { includePrivate || $0.privateTaskID == nil }
        let finished = rawFinished.filter { includePrivate || $0.privateTaskID == nil }
        let completedToday = finished.filter { $0.finished.map { cal.isDate($0, inSameDayAs: now) } ?? false }.count
        let todayCount = open.filter { todo in
            todo.due.map { cal.isDate($0, inSameDayAs: now) || $0 < now } ?? false
        }.count

        // Include up to 80 open todos + 10 most recent completed today (so Watch can show/undo recent checks)
        let recentCompleted = finished
            .filter { $0.finished.map { cal.isDate($0, inSameDayAs: now) } ?? false }
            .prefix(10)

        let mappedItems: [WatchSyncedTodoItem] = (Array(open.prefix(80)) + Array(recentCompleted)).map { todo in
            WatchSyncedTodoItem(
                id: todo.id,
                title: String(todo.displayAction.prefix(240)),
                dueAt: todo.due,
                priority: todo.priority,
                createdAt: todo.created,
                finishedAt: todo.finished,
                domain: todo.taskDomain,
                sourceLabel: todo.insight?.source,
                hasCompletionProposal: todo.proposedCompletion != nil
            )
        }

        let ackedTail = Array(ledger.ids.suffix(512))
        #if WATCH_SHARED_INTEROP
        let sourceHost = "Test Mac"
        #else
        let sourceHost = Host.current().localizedName ?? "Mac"
        #endif
        let fingerprintPayload = WatchSyncedTodoSnapshot(
            version: 1,
            updatedAt: Date(timeIntervalSince1970: 0),
            sourceHost: sourceHost,
            includesPrivate: includePrivate,
            completedTodayCount: completedToday,
            openCount: open.count,
            todayOrOverdueCount: todayCount,
            items: mappedItems,
            acknowledgedActionIds: ackedTail
        )

        let encoder = Self.makeEncoder()
        if !force,
           let fp = try? encoder.encode(fingerprintPayload),
           fp == lastPayloadFingerprint,
           fileManager.fileExists(atPath: todoSnapshotURL.path) {
            lastExportedOpenCount = open.count
            lastExportedTodayCount = todayCount
            return
        }

        let liveSnapshot = WatchSyncedTodoSnapshot(
            version: 1,
            updatedAt: now,
            sourceHost: sourceHost,
            includesPrivate: includePrivate,
            completedTodayCount: completedToday,
            openCount: open.count,
            todayOrOverdueCount: todayCount,
            items: mappedItems,
            acknowledgedActionIds: ackedTail
        )

        do {
            try fileManager.createDirectory(at: todosDirectoryURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: todoActionsURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: recordingsURL, withIntermediateDirectories: true)
            let data = try encoder.encode(liveSnapshot)
            try coordinatedWrite(data: data, to: todoSnapshotURL)
            lastPayloadFingerprint = try? encoder.encode(fingerprintPayload)
            lastExportedOpenCount = open.count
            lastExportedTodayCount = todayCount
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - 3. Scan Watch Speech Clip Manifests

    func scanRecordingStats() -> WatchRecordingStats {
        var stats = WatchRecordingStats()
        let root = recordingsURL
        guard fileManager.fileExists(atPath: root.path),
              let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
              )
        else { return stats }

        let decoder = Self.makeDecoder()
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasSuffix(".jarvis-audio.json"),
                  let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  vals.isRegularFile == true, vals.isSymbolicLink != true,
                  let data = try? Data(contentsOf: url),
                  data.count <= 2_000_000,
                  let manifest = try? decoder.decode(WatchSyncedAudioManifest.self, from: data)
            else { continue }

            let monitored = manifest.filter?.monitoredDurationSec ?? manifest.audioDurationSec
            let interruptions = manifest.filter?.interruptionCount ?? 0
            let routes = manifest.filter?.routeChangeCount ?? 0
            guard manifest.version == 1, manifest.audioDurationSec > 0, manifest.audioDurationSec <= 86_400,
                  monitored >= 0, monitored <= 31_536_000,
                  (0...100_000).contains(interruptions), (0...100_000).contains(routes) else { continue }
            stats.clipCount += 1
            stats.keptSeconds += manifest.audioDurationSec
            stats.monitoredSeconds += monitored
            stats.interruptionRecoveries += interruptions + routes
        }
        return stats
    }

    // MARK: - Persistence & Coordinated I/O

    private func scheduleDebouncedSync(app: JarvisStore, memories: MemoryStore) {
        debouncedExportTask?.cancel()
        debouncedExportTask = Task { [weak self, weak app, weak memories] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, let self, let app, let memories else { return }
            self.tick(app: app, memories: memories)
        }
    }

    private func coordinatedRead(at url: URL) -> Data? {
        var out: Data?
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: url,
            options: .withoutChanges,
            error: &coordError
        ) { actual in
            out = try? Data(contentsOf: actual)
        }
        return out
    }

    private func coordinatedWrite(data: Data, to url: URL) throws {
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: url,
            options: .forReplacing,
            error: &coordError
        ) { actual in
            do {
                try data.write(to: actual, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }

    private func coordinatedRemove(at url: URL) {
        var coordError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: url,
            options: .forDeleting,
            error: &coordError
        ) { actual in
            try? fileManager.removeItem(at: actual)
        }
    }

    private func saveConfig() {
        try? fileManager.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        let url = stateRoot.appendingPathComponent("config-v1.json")
        if let data = try? Self.makeEncoder().encode(config) {
            try? data.write(to: url, options: .atomic)
            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        refreshAvailability()
    }

    private func saveAppliedOps(_ next: WatchAppliedOpsLedger) throws {
        try fileManager.createDirectory(at: stateRoot, withIntermediateDirectories: true)
        let url = stateRoot.appendingPathComponent("applied-ops-v1.json")
        try Self.makeEncoder().encode(next).write(to: url, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func loadConfig(from root: URL, fileManager: FileManager) -> WatchSyncConfig {
        let url = root.appendingPathComponent("config-v1.json")
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let cfg = try? makeDecoder().decode(WatchSyncConfig.self, from: data)
        else { return WatchSyncConfig() }
        return cfg
    }

    private static func loadAppliedOps(from root: URL, fileManager: FileManager) -> WatchAppliedOpsLedger {
        let url = root.appendingPathComponent("applied-ops-v1.json")
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let ledger = try? makeDecoder().decode(WatchAppliedOpsLedger.self, from: data)
        else { return WatchAppliedOpsLedger() }
        return ledger
    }

    private static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

// MARK: - Settings UI Card (Preferences -> General)

struct WatchSyncSettingsCard: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memories: MemoryStore
    @ObservedObject private var watch = JarvisWatchSync.shared
    var inConnectorPanel: Bool = false
    @State private var editingContainer = false
    @State private var containerDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(deskIcon: "applewatch.radiowaves.left.and.right")
                    .font(.headline)
                    .foregroundStyle(app.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.t("Jarvis Pulse · Apple Watch 同步", "Jarvis Pulse · Apple Watch Sync"))
                        .deskFont(.headline)
                    Text(
                        watch.containerAvailable
                            ? app.t(
                                "已连接 iCloud Drive 共享容器 · 双向待办同步 · 自动接收端侧过滤后的交流录音",
                                "iCloud Drive container ready · 2-way to-dos · speech-filtered dialogue clips"
                            )
                            : app.t(
                                "未检测到 iCloud Drive 容器，请检查 Apple 账号 iCloud 云盘或手动指定目录",
                                "iCloud Drive container not found. Check iCloud Drive sign-in or choose a folder."
                            )
                    )
                    .deskFont(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $watch.config.enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(app.accent)
            }

            if watch.config.enabled {
                Divider()

                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            app.t(
                                "待办快照：未完成 \(watch.lastExportedOpenCount) · 今日 \(watch.lastExportedTodayCount)",
                                "To-do snapshot: \(watch.lastExportedOpenCount) open · \(watch.lastExportedTodayCount) today"
                            )
                        )
                        .deskFont(.caption)
                        if watch.recordingStats.clipCount > 0 {
                            let keptMin = Int((watch.recordingStats.keptSeconds / 60.0).rounded())
                            let monMin = Int((watch.recordingStats.monitoredSeconds / 60.0).rounded())
                            Text(
                                app.t(
                                    "Pulse 人声交流片段：\(watch.recordingStats.clipCount) 段 · 监听 \(monMin)m → 仅保留 \(keptMin)m（过滤噪音 \(watch.recordingStats.savedPercent)%）",
                                    "Pulse dialogue clips: \(watch.recordingStats.clipCount) · \(monMin)m → \(keptMin)m (-\(watch.recordingStats.savedPercent)% noise)"
                                )
                            )
                            .deskFont(.caption)
                            .foregroundStyle(.teal)
                        }
                        Text(verbatim: (watch.documentsURL.path as NSString).abbreviatingWithTildeInPath)
                            .deskFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    Spacer()
                }

                Toggle(
                    app.t("同步私密待办到 Jarvis Pulse 手表端", "Include private to-dos on Jarvis Pulse"),
                    isOn: $watch.config.includePrivateTodos
                )
                .toggleStyle(.checkbox)
                .deskFont(.caption)
                .onChange(of: watch.config.includePrivateTodos) { _, _ in
                    watch.syncNow(app: app, memories: memories, forceExport: true)
                }

                HStack(spacing: 8) {
                    Button(app.t("立即同步待办", "Sync to-dos now")) {
                        let applied = watch.syncNow(app: app, memories: memories, forceExport: true)
                        if applied > 0 {
                            app.flash(app.t("已同步待办并处理 \(applied) 条手表操作", "Synced to-dos and applied \(applied) watch updates"))
                        } else {
                            app.flash(app.t("已更新 Jarvis Pulse 待办快照", "Updated Jarvis Pulse to-do snapshot"))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(app.t("容器设置", "Container")) {
                        containerDraft = watch.config.containerID
                        editingContainer = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(app.t("在访达中打开", "Show in Finder")) {
                        try? FileManager.default.createDirectory(at: watch.documentsURL, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([watch.documentsURL])
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let err = watch.lastError {
                    Text(err)
                        .deskFont(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(inConnectorPanel ? 14 : 0)
        .background(inConnectorPanel ? AnyShapeStyle(.quaternary.opacity(0.44)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 16))
        .modifier(ConditionalSheetInset(active: !inConnectorPanel))
        .deskAlert(app.t("设置 Jarvis Pulse iCloud 容器", "Jarvis Pulse iCloud Container"), isPresented: $editingContainer, input: ("iCloud.com.jarvis.pulse", $containerDraft)) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("保存", "Save"), isDefault: true) {
                let trimmed = containerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    watch.config.containerID = trimmed
                    watch.config.customDocumentsPath = nil
                    watch.syncNow(app: app, memories: memories, forceExport: true)
                }
            }
        } message: {
            Text(app.t(
                "需与 Xcode 中为 Jarvis Pulse 手表端配置的 iCloud 容器标识一致（默认 iCloud.com.jarvis.pulse）。",
                "Match the iCloud container identifier configured for Jarvis Pulse in Xcode (default: iCloud.com.jarvis.pulse)."
            ))
        }
    }
}

private struct ConditionalSheetInset: ViewModifier {
    let active: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content.sheetInset()
        } else {
            content
        }
    }
}
