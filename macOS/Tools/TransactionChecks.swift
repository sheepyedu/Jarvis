import Foundation

@MainActor enum TransactionChecks {
    private enum Probe: Error { case abort }
    private static func update(_ app: JarvisStore, _ library: MemoryStore, _ marker: String) throws -> String {
        let row = try AssistantEdits.apply(
            name: "memory_create",
            args: ["title": "Memory " + marker, "body": "Private synthetic text", "category": "knowledge"],
            app: app, memories: library, dreaming: true)
        _ = try AssistantEdits.apply(
            name: "todo_create", args: ["text": "Follow up " + marker], app: app, memories: library, dreaming: true)
        var history = try DreamHistory.read(app.home)
        history.feedback[marker] = "applied"
        try history.save(app.home)
        return row["id"] as! String
    }

    static func run(root: URL) throws {
        let base = root.appendingPathComponent("TransactionTest-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let fm = FileManager.default
        let home = base.appendingPathComponent("desktop")
        let memory = base.appendingPathComponent("memory")
        let desk = home.appendingPathComponent("desk-v1.json")
        let store = memory.appendingPathComponent("library-v1.json")
        let log = DreamHistory.file(home)
        let intent = base.appendingPathComponent("dreaming/transaction-v1.json")
        let app = JarvisStore(dataFolder: home)
        let library = MemoryStore(folder: memory)
        try DreamTransaction.recover(home: home)
        do {
            try DreamTransaction.commit(app: app, library: library) { shadow, copy in
                _ = try update(shadow, copy, "cancelled")
                throw Probe.abort
            }
            preconditionFailure("failed body committed")
        } catch Probe.abort {}
        precondition([desk, store, log, intent].allSatisfy { !fm.fileExists(atPath: $0.path) })
        precondition(app.desk.todos.isEmpty && library.allRecords.isEmpty)
        let id = try DreamTransaction.commit(app: app, library: library) { shadow, copy in
            precondition(shadow !== app && copy !== library && shadow.home != home)
            return try update(shadow, copy, "seed")
        }
        precondition(library.allRecords.first?.id.uuidString == id && app.desk.todos.count == 1)
        precondition(library.matchesSavedLibrary() && AssistantEdits.matchesSavedDesk(app))
        let h = try DreamHistory.read(home)
        precondition(h.feedback == ["seed": "applied"])
        let before = try [store, desk, log].map { try Data(contentsOf: $0) }
        app.homeAccess = .memory
        do {
            _ = try DreamTransaction.commit(app: app, library: library) { _, _ in "unexpected" }
            preconditionFailure()
        } catch DreamTransaction.Failure.unauthorized {}
        app.homeAccess = .full
        do {
            _ = try DreamTransaction.commit(app: app, library: library) { staged, copy in
                _ = try update(staged, copy, "revoke")
                app.homeAccess = .memory
            }
            preconditionFailure("revoked body committed")
        } catch DreamTransaction.Failure.unauthorized {}
        app.homeAccess = .full
        do {
            _ = try DreamTransaction.commit(app: app, library: library) { staged, copy in
                _ = try update(staged, copy, "conflict")
                var changed = try DreamHistory.read(home)
                changed.feedback["someoneElse"] = "preserve"
                try changed.save(home)
            }
            preconditionFailure("overwrote another writer")
        } catch DreamTransaction.Failure.conflict {}
        let changed = try DreamHistory.read(home)
        precondition(changed.feedback["someoneElse"] == "preserve")
        try before[2].write(to: log, options: .atomic)
        let rollback = try [store, desk, log].map { try Data(contentsOf: $0) }
        precondition(rollback == before && !fm.fileExists(atPath: intent.path))
        #if JARVIS_MEMORY_TEST
            // Interrupt after each of the three atomic installs. Simulate both
            // first creation and replacement of already existing documents.
            for i in 0...2 {
                let directory = base.appendingPathComponent("crash-" + String(i))
                let liveHome = directory.appendingPathComponent("desktop")
                let folder = directory.appendingPathComponent("memory")
                let journal = directory.appendingPathComponent("dreaming/transaction-v1.json")
                let liveApp = JarvisStore(dataFolder: liveHome)
                let liveLibrary = MemoryStore(folder: folder)
                if i > 0 {
                    _ = try DreamTransaction.commit(app: liveApp, library: liveLibrary) {
                        try update($0, $1, "prior")
                    }
                }
                DreamTransaction.interruptAfterFile = i
                do {
                    _ = try DreamTransaction.commit(app: liveApp, library: liveLibrary) { try update($0, $1, "next") }
                    preconditionFailure("interruption did not occur")
                } catch DreamTransaction.Failure.storage {}
                DreamTransaction.interruptAfterFile = nil
                let manifest = try Data(contentsOf: journal)
                precondition(!String(decoding: manifest, as: UTF8.self).contains("Private synthetic text"))
                let permissions = try fm.attributesOfItem(atPath: journal.path)
                precondition(permissions[.posixPermissions] as? Int == 0o600)
                do {
                    _ = try DreamTransaction.commit(app: liveApp, library: liveLibrary) { _, _ in "unexpected" }
                    preconditionFailure()
                } catch DreamTransaction.Failure.pending {}
                precondition(DreamTransaction.hasPending(home: liveHome))
                let anotherWriter = MemoryStore(folder: folder)
                precondition(!anotherWriter.add(title: "must not write", body: "until recovered"))
                if i == 0 {
                    let liveLog = DreamHistory.file(liveHome)
                    var external = DreamHistory()
                    external.feedback["manual"] = "unchanged"
                    // An independent process that does not use our write guard.
                    try JSONEncoder().encode(external).write(to: liveLog, options: .atomic)
                    do {
                        try DreamTransaction.recover(home: liveHome)
                        preconditionFailure("unexpected overwrite")
                    } catch DreamTransaction.Failure.conflict {}
                    let retained = try DreamHistory.read(liveHome)
                    precondition(retained.feedback == external.feedback && fm.fileExists(atPath: journal.path))
                    precondition(!fm.fileExists(atPath: liveHome.appendingPathComponent("desk-v1.json").path))
                    try fm.removeItem(at: liveLog)
                }
                try DreamTransaction.recover(home: liveHome)
                try DreamTransaction.recover(home: liveHome)
                let freshApp = JarvisStore(dataFolder: liveHome)
                let freshLibrary = MemoryStore(folder: folder)
                let restored = try DreamHistory.read(liveHome)
                let count = i == 0 ? 1 : 2
                precondition(freshApp.desk.todos.count == count && freshLibrary.allRecords.count == count)
                precondition(restored.feedback.count == count && restored.feedback["next"] == "applied")
                precondition(!fm.fileExists(atPath: journal.path))
            }
        #endif
        try Data("broken".utf8).write(to: intent, options: .atomic)
        do {
            try DreamTransaction.recover(home: home)
            preconditionFailure("accepted unreadable intent")
        } catch DreamTransaction.Failure.damaged {}
        precondition(fm.fileExists(atPath: intent.path))
        print(
            "PASS: Dreaming transaction, shadow rollback, conflict preservation, crash recovery, restart and scope.")
    }
}
