import CryptoKit
import Darwin
import Foundation

/// A synchronous main-actor transaction. Paths are fixed by the intent version, never caller supplied.
/// The immutable intent is published after the staged files have reached disk.
/// Recovery rolls forward and never invokes the model or repeats the edit body.
@MainActor
enum DreamTransaction {
    enum Failure: String, Error {
        case conflict, damaged, pending, busy, storage, unauthorized
    }

    private static let files = ["memory/library-v1.json", "desktop/desk-v1.json", "dreaming/history-v1.json"]
    private static func pathsForCommit(includingAssets: Bool, material: Bool) -> [String] {
        files + (includingAssets ? ["memory/assets-v1.json"] : []) + (material ? ["Materials/index-v1.json"] : [])
    }

    private struct Intent: Codable {
        let version: Int
        let ticket: UUID
        let before: [String?]
        let after: [String?]
        var materialFolder: UUID?
        var purgeReports: Bool?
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
        // A crash between retiring the intent and removing its old files
        // may leave an unreferenced shadow. Sweep under the same writer lock.
        let journal = home.deletingLastPathComponent().appendingPathComponent("dreaming")
        guard FileManager.default.fileExists(atPath: journal.path) || hasPending(home: home) else { return }
        let paths = try Paths(home: home)
        try locked(paths) {
            if let bytes = try read(paths.intent, limit: 4096) {
                guard bytes.count <= 4096, let intent = try? JSONDecoder().decode(Intent.self, from: bytes),
                      ((intent.version == 1 || intent.version == 3) && intent.materialFolder == nil && intent.purgeReports == nil) || intent.version == 2
                else { throw Failure.damaged }
                try finish(paths, intent)
            }
            try MaterialScratch.recover(home: home, revoking: false)
            for name in try FileManager.default.contentsOfDirectory(atPath: paths.journal.path)
            where name.hasPrefix(".transaction-") && UUID(uuidString: String(name.dropFirst(13))) != nil {
                let orphan = paths.journal.appendingPathComponent(name)
                if try ownedDirectory(orphan) { try FileManager.default.removeItem(at: orphan) }
            }
        }
    }

    static func commit<T>(
        app: JarvisStore, library: MemoryStore,
        body: (JarvisStore, MemoryStore) throws -> T
    ) throws -> T {
        try commitLocal(app: app, library: library, requiresModelAccess: true, body: body)
    }

    /// This local-only entry point exposes no edit closure or user-controlled file paths.
    static func syncTasks(app: JarvisStore, library: MemoryStore, at now: Date) throws {
        guard Set(app.desk.todos.map(\.id)).count == app.desk.todos.count else { throw Failure.damaged }
        var rows = library.allRecords
        var desk = app.desk
        var migrate = false
        if desk.taskPrivacyRepair == nil, !desk.todos.isEmpty,let history = try? DreamHistory.read(app.home) {
            _ = TaskSync.recoverMirrorPrivacy(&rows,desk:desk,history:history)
            desk.taskPrivacyRepair = 1
            migrate = true
        }
        guard TaskSync.reconcile(&rows, &desk, at: now) || migrate else { return }
        try commitLocal(app: app, library: library, requiresModelAccess: false) { shadow, store in
            if rows != store.allRecords && !store.commitConsolidation(rows) { throw Failure.storage }
            shadow.desk = desk
            if !FileManager.default.fileExists(atPath: DreamHistory.file(shadow.home).path) {
                try DreamHistory().save(shadow.home)
            }
        }
    }

    static func reviewArchive(_ entries: [ArchiveSuggestion], complete: Bool,
                              app: JarvisStore, library: MemoryStore, at now: Date = Date()) throws {
        guard Set(app.desk.todos.map(\.id)).count == app.desk.todos.count else { throw Failure.damaged }
        try commitLocal(app: app, library: library, requiresModelAccess: false) { shadow, store in
            var rows = store.allRecords
            var desk = shadow.desk
            try ArchiveSuggestion.resolve(entries, complete: complete, rows: &rows, desk: &desk, at: now)
            if rows != store.allRecords && !store.commitConsolidation(rows) { throw Failure.storage }
            shadow.desk = desk
            if !FileManager.default.fileExists(atPath: DreamHistory.file(shadow.home).path) {
                try DreamHistory().save(shadow.home)
            }
        }
    }

    /// Model access may already be disabled. The disk snapshot, not a view
    /// model's cached copy, is authoritative for the local-only operation.
    static func revoke(app: JarvisStore, library: MemoryStore, refs: Set<String>,
                       material: (UUID, Data)? = nil) throws -> DreamRevocation.Result {
        try commitLocal(app: app, library: library, requiresModelAccess: false, revoking: true,
                        material: material) { shadow, store in
            try DreamRevocation.scrub(refs, app: shadow, library: store)
        }
    }

    // v3 includes assets but has no revocation side effects (v2 only).
    // Changes to queue, classifications and source cursor publish together.
    static func editLibrary<T>(app: JarvisStore, library: MemoryStore,
                               body: (JarvisStore, MemoryStore) throws -> T) throws -> T {
        try commitLocal(app: app, library: library, requiresModelAccess: false, editingAssets: true) { shadow, store in
            let value = try body(shadow, store)
            if !FileManager.default.fileExists(atPath: DreamHistory.file(shadow.home).path) {
                try DreamHistory().save(shadow.home)
            }
            return value
        }
    }

    static func deleteArchived(_ expected: MemoryRecord, app: JarvisStore, library: MemoryStore) throws {
        try editLibrary(app: app, library: library) { shadow, store in
            guard store.permanentlyRemoveArchived(expected) else { throw Failure.conflict }
            if expected.category == .tasks {
                var desk = shadow.desk
                let native = Set((desk.taskPairs ?? []).filter { $0.task == expected.id && $0.fromTodo }.map(\.todo))
                for i in desk.todos.indices where native.contains(desk.todos[i].id) {
                    desk.todos[i].suppressMemoryMirror = true
                }
                let generated = Set((desk.taskPairs ?? []).filter { $0.task == expected.id && !$0.fromTodo }.map(\.todo))
                desk.todos.removeAll { generated.contains($0.id) }
                desk.removePlanReferences(to: generated)
                desk.taskPairs?.removeAll { $0.task == expected.id }
                shadow.desk = desk
            }
        }
    }

    private static func commitLocal<T>(
        app: JarvisStore, library: MemoryStore, requiresModelAccess: Bool,
        revoking: Bool = false, editingAssets: Bool = false, material: (UUID, Data)? = nil,
        body: (JarvisStore, MemoryStore) throws -> T
    ) throws -> T {
        let paths = try Paths(home: app.home)
        let files = pathsForCommit(includingAssets: revoking || editingAssets, material: material != nil)
        guard !requiresModelAccess || app.homeAccess == .full else { throw Failure.unauthorized }
        guard library.references(paths.root.appendingPathComponent(files[0])) else { throw Failure.conflict }
        return try locked(paths) {
            guard !hasPending(home: app.home) else { throw Failure.pending }
            guard !app.storageProblem, !library.error else { throw Failure.damaged }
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
            let stagedApp = JarvisStore(dataFolder: desk)
            let stagedLibrary = MemoryStore(folder: shadow.appendingPathComponent("memory"))
            guard !stagedApp.storageProblem, !stagedLibrary.error, (try? DreamHistory.read(desk)) != nil else {
                throw Failure.damaged
            }
            if let (_, data) = material {
                let index = shadow.appendingPathComponent("Materials/index-v1.json")
                guard unlink(index.path) == 0 else { throw Failure.storage }
                try write(data, to: index)
            }
            let value = try body(stagedApp, stagedLibrary)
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
            guard after[2] != nil else { throw Failure.damaged }
            guard library.matchesSavedLibrary(), AssistantEdits.matchesSavedDesk(app),
                try fingerprints(paths.root, files) == before
            else { throw Failure.conflict }
            let intent = Intent(version: revoking ? 2 : (editingAssets ? 3 : 1), ticket: ticket, before: before, after: after,
                                materialFolder: material?.0, purgeReports: (value as? DreamRevocation.Result)?.purgeReports)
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
            if revoking || editingAssets {
                library.adoptAssets(stagedLibrary.assets)
                if intent.purgeReports == true {
                    app.loadedMemoryChat?.invalidateForRevocation()
                    BriefingStore.shared.invalidateForRevocation(home: app.home)
                }
            }
            return value
        }
    }

    #if JARVIS_MEMORY_TEST
        /// Allows a fixture to model abrupt interruption after a durable file exchange.
        static var interruptAfterFile: Int?
    #endif

    private static func finish(_ paths: Paths, _ intent: Intent) throws {
        let files = pathsForCommit(includingAssets: intent.version == 2 || intent.version == 3, material: intent.materialFolder != nil)
        guard intent.before.count == files.count, intent.after.count == files.count else { throw Failure.damaged }
        let shadow = paths.copy(intent.ticket)
        guard try ownedDirectory(shadow) else { throw Failure.damaged }
        var pending = [Int]()
        // First examine every pair. Even an unrelated conflict in the last
        // document prevents us from touching the first two during recovery.
        for (i, relative) in files.enumerated() {
            let old = intent.before[i]
            let new = intent.after[i]
            let live = try read(paths.root.appendingPathComponent(relative))
            let staged = try read(shadow.appendingPathComponent(relative))
            let current = live.map(digest)
            let copy = staged.map(digest)
            guard new != nil || (old == nil && i != 2) else { throw Failure.damaged }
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
            #if JARVIS_MEMORY_TEST
                if interruptAfterFile == i { throw Failure.storage }
            #endif
        }
        guard try fingerprints(paths.root, files) == intent.after else { throw Failure.conflict }
        if intent.version == 2 {
            try MaterialScratch.recover(home: paths.root.appendingPathComponent("desktop"), revoking: true)
            // Idempotent cleanup runs while the durable journal still blocks
            // readers. Any failed unlink is retried at the next launch.
            var purge = ["dreaming/tickets", "dreaming/manifest-v1.sqlite3",
                         "dreaming/manifest-v1.sqlite3-wal", "dreaming/manifest-v1.sqlite3-shm",
                         "dreaming/manifest-v1.sqlite3-journal"]
            if let folder = intent.materialFolder { purge.append("Materials/" + folder.uuidString) }
            if intent.purgeReports == true {
                purge += ["desktop/briefings-v1", "desktop/memory-chat-v1.json"]
            }
            for relative in purge {
                let url = paths.root.appendingPathComponent(relative)
                var info = stat()
                if lstat(url.path, &info) != 0 {
                    guard errno == ENOENT else { throw Failure.storage }
                    continue
                }
                guard url.resolvingSymlinksInPath().path == url.path else { throw Failure.conflict }
                try FileManager.default.removeItem(at: url)
                try syncDirectory(url.deletingLastPathComponent())
            }
        }
        guard unlink(paths.intent.path) == 0 else { throw Failure.storage }
        try syncDirectory(paths.journal)
        try FileManager.default.removeItem(at: shadow)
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
        case 3:
            guard (try? decoder.decode(MemoryAssetsSnapshot.self, from: data)) != nil else { throw Failure.damaged }
        case 4:
            guard MaterialStore.validIndex(data) else { throw Failure.damaged }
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
