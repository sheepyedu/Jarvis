import CryptoKit
import Darwin
import Foundation

/// A synchronous main-actor transaction over a fixed set of documents.
/// The immutable intent is published after the staged files have reached disk.
/// Recovery rolls forward and never invokes the model or repeats the edit body.
@MainActor
enum DreamTransaction {
    enum Failure: String, Error {
        case conflict, damaged, pending, busy, storage, unauthorized
    }

    // Keep one lock and one pending filename. An older build will see a
    // pending v2 transaction and refuse to recover or write through it.
    private enum Version: Int, Codable {
        case dreaming = 1, tasks = 2
        var files: [String] {
            let pair = ["memory/library-v1.json", "desktop/desk-v1.json"]
            return self == .dreaming ? pair + ["dreaming/history-v1.json"] : pair
        }
    }
    private struct Intent: Codable {
        let version: Version
        let ticket: UUID
        let before: [String?]
        let after: [String?]

        var valid: Bool {
            let count = version.files.count
            // The history (v1) or desk (v2) must exist after installation.
            return before.count == count && after.count == count && after[count - 1] != nil
        }
    }

    private struct Paths {
        let root: URL
        var journal: URL { root.appendingPathComponent("dreaming") }
        var intent: URL { journal.appendingPathComponent("transaction-v1.json") }
        func copy(_ ticket: UUID) -> URL {
            journal.appendingPathComponent(".transaction-" + ticket.uuidString)
        }

        init(home: URL) throws {
            guard home.isFileURL, home.lastPathComponent == "desktop" else { throw Failure.conflict }
            let base = home.deletingLastPathComponent()
            if let values = try? base.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
                throw Failure.conflict
            }
            root = base.resolvingSymlinksInPath()
        }
    }

    /// Readers in other subsystems may check without acquiring the transaction
    /// lock. An unreadable journal blocks writes until recovery can inspect it.
    nonisolated static func hasPending(home: URL) -> Bool {
        let path = home.deletingLastPathComponent().appendingPathComponent("dreaming/transaction-v1.json")
        var info = stat()
        return lstat(path.path, &info) == 0 || errno != ENOENT
    }

    static func recover(home: URL) throws {
        guard hasPending(home: home) else { return }
        let paths = try Paths(home: home)
        try locked(paths) {
            guard let bytes = try read(paths.intent, limit: 4096) else { return }
            guard bytes.count <= 4096, let intent = try? JSONDecoder().decode(Intent.self, from: bytes), intent.valid
            else { throw Failure.damaged }
            try finish(paths, intent)
        }
    }

    static func commit<T>(
        app: OddotStore, library: MemoryStore,
        body: (OddotStore, MemoryStore) throws -> T
    ) throws -> T {
        try commitLocal(app: app, library: library, edit: .dreaming, body: body)
    }

    /// This local-only entry point exposes no edit closure or user-controlled file paths.
    static func syncTasks(app: OddotStore, library: MemoryStore, at now: Date) throws {
        guard Set(app.desk.todos.map(\.id)).count == app.desk.todos.count else { throw Failure.damaged }
        var rows = library.allRecords
        var desk = app.desk
        let migrate = desk.taskPrivacyRepair == nil && !desk.todos.isEmpty
        guard migrate || TaskSync.reconcile(&rows, &desk, at: now) else { return }
        // Only legacy mirrors can need evidence from history. Read that
        // evidence from the locked, conflict-checked v1 snapshot.
        let needsHistory = migrate && desk.taskPairs?.contains { $0.fromTodo && $0.task == $0.todo } == true
        try commitLocal(app: app, library: library, edit: needsHistory ? .repairPrivacy : .tasks) { shadow, store in
            if migrate {
                if needsHistory {
                    _ = TaskSync.recoverMirrorPrivacy(&rows, desk: desk, history: try DreamHistory.read(shadow.home))
                }
                desk.taskPrivacyRepair = 1
                _ = TaskSync.reconcile(&rows, &desk, at: now)
            }
            if rows != store.allRecords && !store.commitConsolidation(rows) { throw Failure.storage }
            shadow.desk = desk
        }
    }

    static func reviewArchive(_ entries: [ArchiveSuggestion], complete: Bool,
                              app: OddotStore, library: MemoryStore, at now: Date = Date()) throws {
        guard Set(app.desk.todos.map(\.id)).count == app.desk.todos.count else { throw Failure.damaged }
        try commitLocal(app: app, library: library, edit: .tasks) { shadow, store in
            var rows = store.allRecords
            var desk = shadow.desk
            try ArchiveSuggestion.resolve(entries, complete: complete, rows: &rows, desk: &desk, at: now)
            if rows != store.allRecords && !store.commitConsolidation(rows) { throw Failure.storage }
            shadow.desk = desk
        }
    }

    private enum Edit { case dreaming, repairPrivacy, tasks }

    private static func commitLocal<T>(
        app: OddotStore, library: MemoryStore, edit: Edit,
        body: (OddotStore, MemoryStore) throws -> T
    ) throws -> T {
        let requiresModelAccess = edit == .dreaming
        guard requiresModelAccess || !app.memoryReadOnly else { throw Failure.busy }
        let paths = try Paths(home: app.home)
        guard !requiresModelAccess || app.homeAccess == .full else { throw Failure.unauthorized }
        guard library.references(paths.root.appendingPathComponent(Version.tasks.files[0])) else { throw Failure.conflict }
        return try locked(paths) {
            guard !hasPending(home: app.home) else { throw Failure.pending }
            guard !app.storageProblem, !library.error else { throw Failure.damaged }
            // Preserve first-use creation of an empty history in the full
            // transaction. Routine task edits never stage an existing ledger.
            let version: Version = edit == .tasks && FileManager.default.fileExists(atPath: DreamHistory.file(app.home).path)
                ? .tasks : .dreaming
            let files = version.files
            let ticket = UUID()
            let shadow = paths.copy(ticket)
            guard mkdir(shadow.path, 0o700) == 0 else { throw Failure.storage }
            var published = false
            defer { if !published { try? FileManager.default.removeItem(at: shadow) } }
            let before = try files.map { relative -> String? in
                let source = paths.root.appendingPathComponent(relative)
                let copy = shadow.appendingPathComponent(relative)
                try ensureDirectory(copy.deletingLastPathComponent())
                guard let data = try read(source) else { return nil }
                try write(data, to: copy)
                return digest(data)
            }
            guard library.matchesSavedLibrary(), AssistantEdits.matchesSavedDesk(app) else { throw Failure.conflict }
            let desk = shadow.appendingPathComponent("desktop")
            let stagedApp = OddotStore(dataFolder: desk)
            let stagedLibrary = MemoryStore(folder: shadow.appendingPathComponent("memory"))
            guard !stagedApp.storageProblem, !stagedLibrary.error,
                version == .tasks || (try? DreamHistory.read(desk)) != nil else {
                throw Failure.damaged
            }
            let value = try body(stagedApp, stagedLibrary)
            if !requiresModelAccess && version == .dreaming && before[2] == nil {
                try DreamHistory().save(desk)
            }
            try Task.checkCancellation()
            guard !requiresModelAccess || app.homeAccess == .full else { throw Failure.unauthorized }
            guard !stagedApp.storageProblem, !stagedLibrary.error, stagedLibrary.matchesSavedLibrary(),
                AssistantEdits.matchesSavedDesk(stagedApp)
            else { throw Failure.damaged }
            let after = try files.enumerated().map { index, relative -> String? in
                let file = shadow.appendingPathComponent(relative)
                let data = try read(file, sync: true)
                guard data != nil || before[index] == nil else { throw Failure.damaged }
                try validate(index, data)
                try syncDirectory(file.deletingLastPathComponent())
                return data.map(digest)
            }
            let intent = Intent(version: version, ticket: ticket, before: before, after: after)
            guard intent.valid else { throw Failure.damaged }
            guard library.matchesSavedLibrary(), AssistantEdits.matchesSavedDesk(app),
                try fingerprints(paths.root, files) == before
            else { throw Failure.conflict }
            let pending = shadow.appendingPathComponent("intent")
            try write(try JSONEncoder().encode(intent), to: pending)
            try syncDirectory(shadow)
            try syncDirectory(paths.journal)
            guard renamex_np(pending.path, paths.intent.path, UInt32(RENAME_EXCL)) == 0 else { throw Failure.storage }
            published = true
            try syncDirectory(paths.journal)
            try finish(paths, intent)
            if before[0] != after[0] { library.adopt(stagedLibrary.allRecords) }
            if before[1] != after[1] { app.adoptDreamDesk(stagedApp.desk) }
            return value
        }
    }

    #if ODDOT_MEMORY_TEST
        /// Allows a fixture to model abrupt interruption after a durable file exchange.
        static var interruptAfterFile: Int?
    #endif

    private static func finish(_ paths: Paths, _ intent: Intent) throws {
        let files = intent.version.files
        let shadow = paths.copy(intent.ticket)
        guard try ownedDirectory(shadow) else { throw Failure.damaged }
        // A full v1 staging tree must never be discarded as a truncated
        // two-file intent, even if the version field was also damaged.
        if intent.version == .tasks {
            var info = stat()
            guard lstat(shadow.appendingPathComponent("dreaming").path, &info) != 0, errno == ENOENT
            else { throw Failure.damaged }
        }
        var pending = [Int]()
        // Examine every pair before installing any part of the transaction.
        for (i, relative) in files.enumerated() {
            let old = intent.before[i]
            let new = intent.after[i]
            let live = try read(paths.root.appendingPathComponent(relative))
            let staged = try read(shadow.appendingPathComponent(relative))
            let current = live.map(digest)
            let copy = staged.map(digest)
            guard new != nil || old == nil else { throw Failure.damaged }
            if current == new {
                guard copy == old else { throw Failure.damaged }
                try validate(i, live)
            } else if current == old {
                guard copy == new else { throw Failure.damaged }
                try validate(i, staged)
                pending.append(i)
            } else {
                throw Failure.conflict
            }
        }
        for i in pending {
            let live = paths.root.appendingPathComponent(files[i])
            let staged = shadow.appendingPathComponent(files[i])
            try ensureDirectory(live.deletingLastPathComponent())
            guard try read(live).map(digest) == intent.before[i],
                try read(staged).map(digest) == intent.after[i]
            else { throw Failure.conflict }
            let flags = intent.before[i] == nil ? RENAME_EXCL : RENAME_SWAP
            guard renamex_np(staged.path, live.path, UInt32(flags)) == 0 else { throw Failure.storage }
            // A writer racing RENAME_SWAP leaves its version at the staged path.
            // Put that version back only when our just-written bytes are intact.
            if try read(staged).map(digest) != intent.before[i] {
                if flags == RENAME_SWAP, try read(live).map(digest) == intent.after[i] {
                    _ = renamex_np(staged.path, live.path, UInt32(RENAME_SWAP))
                }
                throw Failure.conflict
            }
            try syncDirectory(live.deletingLastPathComponent())
            try syncDirectory(staged.deletingLastPathComponent())
            #if ODDOT_MEMORY_TEST
                if interruptAfterFile == i { throw Failure.storage }
            #endif
        }
        guard try fingerprints(paths.root, files) == intent.after else { throw Failure.conflict }
        guard unlink(paths.intent.path) == 0 else { throw Failure.storage }
        try syncDirectory(paths.journal)
        try? FileManager.default.removeItem(at: shadow)
    }

    private static func validate(_ index: Int, _ data: Data?) throws {
        guard let data else { return }
        let decoder = JSONDecoder()
        switch index {
        case 0:
            guard let rows = try? decoder.decode([MemoryRecord].self, from: data),
                Set(rows.map(\.id)).count == rows.count
            else { throw Failure.damaged }
        case 1:
            guard let desk = try? decoder.decode(PersonalDesk.self, from: data),
                Set(desk.todos.map(\.id)).count == desk.todos.count,
                Set(desk.chats.map(\.id)).count == desk.chats.count
            else { throw Failure.damaged }
        default:
            guard (try? decoder.decode(DreamHistory.self, from: data)) != nil else { throw Failure.damaged }
        }
    }

    private static func fingerprints(_ root: URL, _ files: [String]) throws -> [String?] {
        try files.map { try read(root.appendingPathComponent($0)).map(digest) }
    }
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func locked<T>(_ paths: Paths, _ work: () throws -> T) throws -> T {
        try ensureDirectory(paths.journal)
        let fd = open(paths.journal.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.storage }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        return try work()
    }
    private static func ownedDirectory(_ url: URL) throws -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path else { return false }
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        return a[.type] as? FileAttributeType == .typeDirectory
            && (a[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }
    private static func ensureDirectory(_ url: URL) throws {
        guard url.resolvingSymlinksInPath().path == url.path else { throw Failure.conflict }
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try ownedDirectory(url) else { throw Failure.conflict }
    }
    private static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.storage }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw Failure.storage }
    }
    private static func read(_ file: URL, sync: Bool = false, limit: Int = .max) throws -> Data? {
        guard file.resolvingSymlinksInPath().path == file.path else { throw Failure.conflict }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.storage }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? h.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
            info.st_size > 0, info.st_size <= limit
        else { throw Failure.damaged }
        if sync && fsync(fd) != 0 { throw Failure.storage }
        guard let data = try h.readToEnd(), data.count == info.st_size else { throw Failure.damaged }
        return data
    }
    private static func write(_ data: Data, to file: URL) throws {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.storage }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? h.close() }
        try h.write(contentsOf: data)
        try h.synchronize()
    }
}
