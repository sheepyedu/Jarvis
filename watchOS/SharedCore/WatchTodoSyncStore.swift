import Foundation

/// Resolves the shared iCloud Drive container documents root on watchOS or macOS,
/// with graceful local fallback for simulators, offline capture, and unit tests.
public enum WatchContainerResolver {
    public struct Resolution: Equatable, Sendable {
        public let documentsURL: URL
        public let isUbiquitous: Bool
        public let containerID: String

        public init(documentsURL: URL, isUbiquitous: Bool, containerID: String) {
            self.documentsURL = documentsURL
            self.isUbiquitous = isUbiquitous
            self.containerID = containerID
        }
    }

    public static func offlineDocuments(fileManager: FileManager = .default) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return support.appendingPathComponent("JarvisWatchOfflineMirror/Documents", isDirectory: true)
    }

    /// Resolves the active container root.
    /// - On watchOS (signed with paid Team + iCloud Drive entitlement): uses
    ///   `FileManager.default.url(forUbiquityContainerIdentifier:)`.
    /// - When `overrideDocumentsURL` is supplied (tests / Mac custom folder): uses it directly.
    /// - On Simulator or unsigned dev builds: falls back to an app-local mirror directory
    ///   so recording & todo flows remain fully functional offline and promote automatically
    ///   once iCloud is signed in.
    public static func resolve(
        containerID: String = WatchSyncContract.defaultContainerID,
        overrideDocumentsURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> Resolution {
        if let overrideDocumentsURL {
            return Resolution(
                documentsURL: overrideDocumentsURL.standardizedFileURL,
                isUbiquitous: false,
                containerID: containerID
            )
        }
        #if os(watchOS)
        if let ubiquity = fileManager.url(forUbiquityContainerIdentifier: containerID) {
            let docs = ubiquity.appendingPathComponent("Documents", isDirectory: true)
            return Resolution(documentsURL: docs, isUbiquitous: true, containerID: containerID)
        }
        // Never silently substitute a different iCloud container.
        let fallback = offlineDocuments(fileManager: fileManager)
        return Resolution(documentsURL: fallback, isUbiquitous: false, containerID: containerID)
        #else
        let cloudDocs = WatchSyncContract.macOSDocumentsURL(containerID: containerID)
        let mobileRoot = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents", isDirectory: true)
        let hasCloudDocs = fileManager.fileExists(atPath: mobileRoot.path)
        return Resolution(documentsURL: cloudDocs, isUbiquitous: hasCloudDocs, containerID: containerID)
        #endif
    }
}

/// Coalesce bursts of iCloud events, including those arriving during a read.
/// Owned by the main actor. Only one read may be in flight at a time.
struct WatchRefreshGate {
    private(set) var busy = false
    private var dirty = false

    mutating func request() -> Bool {
        if busy { dirty = true; return false }
        busy = true
        return true
    }

    /// Returns true if the current reader should make another pass.
    mutating func finish() -> Bool {
        busy = dirty
        dirty = false
        return busy
    }
}

// MARK: - Conflict-Free Todo Sync Engine (Shared Logic)

/// Pure-Swift conflict-free Todo sync manager used on Apple Watch (and testable on macOS).
/// Reads Mac's atomic `Todos/snapshot-v1.json`, overlays local optimistic Watch actions,
/// writes append-only `Todos/actions/<uuid>.json`, and reconciles once Mac acknowledges them.
public final class WatchTodoSyncEngine {
    public struct State: Equatable, Sendable {
        public let snapshot: WatchTodoSnapshot?
        public let pendingActions: [WatchTodoAction]
        public let mergedItems: [WatchTodoItem]
        public let openItems: [WatchTodoItem]
        public let todayOrOverdueItems: [WatchTodoItem]
        public let completedTodayCount: Int
        public let lastSyncedAt: Date?

        public static let empty = State(
            snapshot: nil,
            pendingActions: [],
            mergedItems: [],
            openItems: [],
            todayOrOverdueItems: [],
            completedTodayCount: 0,
            lastSyncedAt: nil
        )
    }

    private var documentsURL: URL
    private let localCacheDirectory: URL
    private let deviceId: String
    private let fileManager: FileManager

    private var currentSnapshot: WatchTodoSnapshot?
    private var pendingActions: [WatchTodoAction] = []

    public init(
        documentsURL: URL,
        localCacheDirectory: URL,
        deviceId: String,
        fileManager: FileManager = .default
    ) {
        self.documentsURL = documentsURL
        self.localCacheDirectory = localCacheDirectory
        self.deviceId = deviceId
        self.fileManager = fileManager
        loadLocalCache()
    }

    private var cachedSnapshotURL: URL {
        localCacheDirectory.appendingPathComponent("cached-snapshot-v1.json")
    }

    private var cachedPendingActionsURL: URL {
        localCacheDirectory.appendingPathComponent("pending-actions-v1.json")
    }

    public func useDocuments(at url: URL) {
        documentsURL = url
    }

    private static func validSnapshot(_ data: Data) -> WatchTodoSnapshot? {
        guard data.count <= 2_000_000,
              let snapshot = try? WatchSyncJSON.decoder().decode(WatchTodoSnapshot.self, from: data),
              snapshot.version == WatchSyncContract.schemaVersion,
              snapshot.completedTodayCount >= 0, snapshot.completedTodayCount <= 1_000_000,
              Set(snapshot.items.map(\.id)).count == snapshot.items.count else { return nil }
        return snapshot
    }

    /// Reads the latest snapshot from iCloud Drive (triggering download if evicted),
    /// flushes any offline pending actions to iCloud Drive, and returns the merged state.
    @discardableResult
    public func refresh(now: Date = Date(), calendar: Calendar = .current) -> State {
        let snapshotURL = WatchSyncContract.todoSnapshotURL(in: documentsURL)
        triggerDownloadIfNeeded(at: snapshotURL)

        if let decoded = Self.readSnapshot(at: snapshotURL),
           decoded != currentSnapshot,
           currentSnapshot.map({ $0.updatedAt <= decoded.updatedAt }) ?? true {
            currentSnapshot = decoded
            reconcileAcknowledgedActions(with: decoded)
            saveLocalCache()
        }

        flushPendingActionsToContainer()
        return buildState(now: now, calendar: calendar)
    }

    /// Optimistically toggles completion of a todo on Apple Watch and persists an
    /// append-only action file to `Todos/actions/<action-id>.json` for Mac MemoraX Work.
    @discardableResult
    public func toggleCompletion(
        todoId: UUID,
        completed: Bool,
        at now: Date = Date(),
        calendar: Calendar = .current
    ) -> (action: WatchTodoAction, state: State) {
        if let latest = pendingActions.last(where: { $0.todoId == todoId }), latest.completed == completed {
            writeActionToContainer(latest)
            return (latest, buildState(now: now, calendar: calendar))
        }
        let effective = max(now, pendingActions.last?.timestamp.addingTimeInterval(0.001) ?? now)
        let action = WatchTodoAction(
            id: UUID(),
            todoId: todoId,
            completed: completed,
            actedAt: effective,
            deviceId: deviceId
        )
        // Replace any older un-acknowledged local action for the same todo in the UI overlay,
        // while still flushing the latest intent file to iCloud.
        pendingActions.append(action)
        saveLocalCache()
        writeActionToContainer(action)
        return (action, buildState(now: now, calendar: calendar))
    }

    public func currentState(now: Date = Date(), calendar: Calendar = .current) -> State {
        buildState(now: now, calendar: calendar)
    }

    // MARK: - Internal

    private func reconcileAcknowledgedActions(with snapshot: WatchTodoSnapshot) {
        let acked = Set(snapshot.acknowledgedActionIds)
        // An ACK for a newer intent also retires superseded local intents. A newer
        // snapshot alone is not an ACK, even after multiple days offline.
        let acknowledgedTodos = Set(pendingActions.filter { acked.contains($0.id) }.map(\.todoId))
        var finished = Set<UUID>()
        pendingActions = pendingActions.reversed().filter { action in
            if acknowledgedTodos.contains(action.todoId), acked.contains(action.id) {
                finished.insert(action.todoId)
            }
            return !finished.contains(action.todoId)
        }.reversed()
    }

    private func flushPendingActionsToContainer() {
        for action in pendingActions {
            writeActionToContainer(action)
        }
    }

    private func writeActionToContainer(_ action: WatchTodoAction) {
        let actionsDir = WatchSyncContract.todoActionsURL(in: documentsURL)
        try? fileManager.createDirectory(at: actionsDir, withIntermediateDirectories: true)
        let target = actionsDir.appendingPathComponent("\(action.id.uuidString).json")
        guard !fileManager.fileExists(atPath: target.path),
              let data = try? WatchSyncJSON.encoder().encode(action) else { return }
        coordinatedWrite(data: data, to: target)
    }

    private func buildState(now: Date, calendar: Calendar) -> State {
        guard let snapshot = currentSnapshot else {
            return .empty
        }
        // Latest pending action per todo wins for optimistic UI
        var latestByTodo: [UUID: WatchTodoAction] = [:]
        for action in pendingActions {
            if let existing = latestByTodo[action.todoId] {
                if action.timestamp >= existing.timestamp {
                    latestByTodo[action.todoId] = action
                }
            } else {
                latestByTodo[action.todoId] = action
            }
        }

        var deltaCompletedToday = 0
        let merged: [WatchTodoItem] = snapshot.items.map { item in
            guard let pending = latestByTodo[item.id] else { return item }
            let wasCompleted = item.isCompleted
            if pending.completed && !wasCompleted {
                if calendar.isDate(pending.timestamp, inSameDayAs: now) { deltaCompletedToday += 1 }
                return WatchTodoItem(
                    id: item.id,
                    title: item.title,
                    dueAt: item.dueAt,
                    priority: item.priority,
                    createdAt: item.createdAt,
                    finishedAt: pending.timestamp,
                    domain: item.domain,
                    sourceLabel: item.sourceLabel,
                    hasCompletionProposal: false
                )
            } else if !pending.completed && wasCompleted {
                if let fin = item.finishedAt, calendar.isDate(fin, inSameDayAs: now) {
                    deltaCompletedToday -= 1
                }
                return WatchTodoItem(
                    id: item.id,
                    title: item.title,
                    dueAt: item.dueAt,
                    priority: item.priority,
                    createdAt: item.createdAt,
                    finishedAt: nil,
                    domain: item.domain,
                    sourceLabel: item.sourceLabel,
                    hasCompletionProposal: item.hasCompletionProposal
                )
            }
            return item
        }

        let open = merged.filter { !$0.isCompleted }
        let today = open.filter { $0.isDueTodayOrOverdue(now: now, calendar: calendar) }
        let baseline = calendar.isDate(snapshot.updatedAt, inSameDayAs: now)
            ? snapshot.completedTodayCount
            : snapshot.items.filter { $0.finishedAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false }.count
        let doneToday = max(0, baseline + deltaCompletedToday)

        return State(
            snapshot: snapshot,
            pendingActions: pendingActions,
            mergedItems: merged,
            openItems: open,
            todayOrOverdueItems: today,
            completedTodayCount: doneToday,
            lastSyncedAt: snapshot.updatedAt
        )
    }

    private func triggerDownloadIfNeeded(at url: URL) {
        if !fileManager.fileExists(atPath: url.path) {
            let stub = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
            if fileManager.fileExists(atPath: stub.path) {
                try? fileManager.startDownloadingUbiquitousItem(at: url)
            }
        } else {
            try? fileManager.startDownloadingUbiquitousItem(at: url)
        }
    }

    /// The widget and main app must agree on which Mac snapshots are valid.
    /// Keep iCloud coordination outside the UI actor and bound the allocation.
    static func readSnapshot(at url: URL) -> WatchTodoSnapshot? {
        var result: WatchTodoSnapshot?
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { actualURL in
            guard let handle = try? FileHandle(forReadingFrom: actualURL) else { return }
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 2_000_001) {
                result = validSnapshot(data)
            }
        }
        return result
    }

    private func coordinatedWrite(data: Data, to url: URL) {
        var error: NSError?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { actualURL in
            try? data.write(to: actualURL, options: .atomic)
        }
    }

    private func loadLocalCache() {
        if let data = try? Data(contentsOf: cachedSnapshotURL),
           let decoded = Self.validSnapshot(data) {
            currentSnapshot = decoded
        }
        if let data = try? Data(contentsOf: cachedPendingActionsURL),
           let decoded = try? WatchSyncJSON.decoder().decode([WatchTodoAction].self, from: data) {
            pendingActions = decoded
            // A terminated process may have saved the snapshot, but not yet
            // the pruned queue. Honor its ACKs before the first offline frame.
            if let currentSnapshot {
                reconcileAcknowledgedActions(with: currentSnapshot)
                if pendingActions != decoded { saveLocalCache() }
            }
        }
    }

    private func saveLocalCache() {
        try? fileManager.createDirectory(at: localCacheDirectory, withIntermediateDirectories: true)
        if let snapshot = currentSnapshot,
           let data = try? WatchSyncJSON.encoder().encode(snapshot) {
            try? data.write(to: cachedSnapshotURL, options: .atomic)
        }
        if let data = try? WatchSyncJSON.encoder().encode(pendingActions) {
            try? data.write(to: cachedPendingActionsURL, options: .atomic)
        }
    }
}
