import Foundation

@MainActor enum TransactionChecks {
    private enum Probe: Error { case abort }
    private static func update(_ app: OddotStore, _ library: MemoryStore, _ marker: String) throws -> String {
        let row = try AssistantEdits.apply(
            name: "memory_create",
            args: ["title": "Memory " + marker, "body": "Private synthetic text", "category": "life"],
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
        let app = OddotStore(dataFolder: home)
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
        #if ODDOT_MEMORY_TEST
            // Interrupt after each of the three atomic installs. Simulate both
            // first creation and replacement of already existing documents.
            for i in 0...2 {
                let directory = base.appendingPathComponent("crash-" + String(i))
                let liveHome = directory.appendingPathComponent("desktop")
                let folder = directory.appendingPathComponent("memory")
                let journal = directory.appendingPathComponent("dreaming/transaction-v1.json")
                let liveApp = OddotStore(dataFolder: liveHome)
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
                var fields = try JSONSerialization.jsonObject(with: manifest) as! [String: Any]
                precondition(fields["version"] as? Int == 1)
                if i == 0 {
                    // Never recover only part of a full Dreaming transaction.
                    fields["version"] = 2
                    for key in ["before", "after"] { fields[key] = Array((fields[key] as! [Any]).prefix(2)) }
                    try JSONSerialization.data(withJSONObject: fields).write(to: journal, options: .atomic)
                    try reject(.damaged) { try DreamTransaction.recover(home: liveHome) }
                    try manifest.write(to: journal, options: .atomic)
                }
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
                let freshApp = OddotStore(dataFolder: liveHome)
                let freshLibrary = MemoryStore(folder: folder)
                let restored = try DreamHistory.read(liveHome)
                let count = i == 0 ? 1 : 2
                precondition(freshApp.desk.todos.count == count && freshLibrary.allRecords.count == count)
                precondition(restored.feedback.count == count && restored.feedback["next"] == "applied")
                precondition(!fm.fileExists(atPath: journal.path))
            }
            try taskMirrors(base.appendingPathComponent("mirrors"))
            for i in 0...1 { try interruptedTasks(base.appendingPathComponent("tasks-\(i)"), after: i) }
            print("PASS task transactions, history isolation, private mirrors, interrupted sync and batch recovery")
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

    #if ODDOT_MEMORY_TEST
        private static func reject(_ reason: DreamTransaction.Failure, _ work: () throws -> Void) throws {
            do {
                try work()
                preconditionFailure("Expected transaction failure: \(reason)")
            } catch let failure as DreamTransaction.Failure where failure == reason {}
        }

        private static func taskMirrors(_ base: URL) throws {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            let app = OddotStore(dataFolder: base.appendingPathComponent("desktop"))
            let library = MemoryStore(folder: base.appendingPathComponent("memory"))
            app.assistantLibrary = library
            app.homeAccess = .selected
            let todo = JournalTodo(text: "Public", created: now)
            precondition(app.persist(todo))
            try DreamTransaction.syncTasks(app: app, library: library, at: now)
            let file = DreamHistory.file(app.home)
            // First sync still initializes a valid ledger when none exists.
            let bytes = try Data(contentsOf: file)
            let version = DreamHistory.FileVersion(file)
            let hidden = MemoryRecord(title: "Local only", body: "", category: .tasks, isPrivate: true, importance: 2)
            precondition(library.save(hidden))
            for done in [true, false] {
                for id in [todo.id, hidden.id] {
                    var item = TaskSync.visible(library.records, app.desk, at: now, finished: !done).first { $0.id == id }!
                    item.finished = done ? now : nil
                    precondition(app.persist(item))
                    app.syncTasks(at: now)
                    precondition(library.allRecords.contains { $0.id == id && ($0.state == 4) == done })
                    precondition(app.desk.todos.map(\.id) == [todo.id] && app.desk.taskPairs?.first?.done == done)
                    precondition(library.matchesSavedLibrary() && AssistantEdits.matchesSavedDesk(app))
                }
            }
            let unchanged = try Data(contentsOf: file)
            precondition(unchanged == bytes && version != nil && DreamHistory.FileVersion(file) == version)

            // Recovery of an old private mirror genuinely depends on graph
            // receipts. A broken ledger must not mark that repair complete.
            app.desk.taskPrivacyRepair = nil
            try Data("broken".utf8).write(to: file, options: .atomic)
            try reject(.damaged) { try DreamTransaction.syncTasks(app: app, library: library, at: now) }
            precondition(app.desk.taskPrivacyRepair == nil && app.desk.todos.count == 1)
            var prior = TaskSync.mirror(todo, id: todo.id)
            prior.isPrivate = true
            var history = DreamHistory()
            history.entries = [DreamEntry(stage: .daily, start: now.addingTimeInterval(-3600), end: now,
                mergedIDs: [todo.id.uuidString], graphBackup: DreamGraphBackup(before: [prior], after: []))]
            try history.save(app.home)
            try DreamTransaction.syncTasks(app: app, library: library, at: now)
            precondition(app.desk.taskPrivacyRepair == 1 && app.desk.todos.isEmpty)
            precondition(library.allRecords.contains { $0.id == todo.id && $0.isPrivate })
        }

        private static func interruptedTasks(_ base: URL, after index: Int) throws {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            let fm = FileManager.default
            let home = base.appendingPathComponent("desktop")
            let folder = base.appendingPathComponent("memory")
            let app = OddotStore(dataFolder: home)
            let library = MemoryStore(folder: folder)
            let file = DreamHistory.file(home)
            let journal = file.deletingLastPathComponent().appendingPathComponent("transaction-v1.json")
            var history = DreamHistory()
            history.feedback["other"] = "preserve"
            try history.save(home)
            let bytes = try Data(contentsOf: file)
            let version = DreamHistory.FileVersion(file)
            for name in ["First", "Second"] {
                var item = JournalTodo(text: name, created: now)
                item.suggestCompletion(at: now, reason: "Done", evidence: [name], sources: ["oddot"])
                precondition(app.persist(item))
            }
            let batch = index == 1
            if batch { try DreamTransaction.syncTasks(app: app, library: library, at: now) }
            let selection = ArchiveSuggestion.pending(library.records, app.desk)
            precondition(selection.count == 2)
            DreamTransaction.interruptAfterFile = index
            defer { DreamTransaction.interruptAfterFile = nil }
            try reject(.storage) {
                if batch {
                    try DreamTransaction.reviewArchive(selection, complete: true, app: app, library: library, at: now)
                } else {
                    try DreamTransaction.syncTasks(app: app, library: library, at: now)
                }
            }
            DreamTransaction.interruptAfterFile = nil
            let manifest = try Data(contentsOf: journal)
            let fields = try JSONSerialization.jsonObject(with: manifest) as! [String: Any]
            precondition(fields["version"] as? Int == 2 && (fields["before"] as? [Any])?.count == 2
                && (fields["after"] as? [Any])?.count == 2)
            let shadow = journal.deletingLastPathComponent().appendingPathComponent(".transaction-" + (fields["ticket"] as! String))
            precondition(!fm.fileExists(atPath: shadow.appendingPathComponent("dreaming").path))
            try reject(.pending) { try DreamHistory().save(home) }
            try reject(.pending) { try DreamTransaction.commit(app: app, library: library) { _, _ in } }
            try reject(.pending) { try DreamTransaction.reviewArchive(selection, complete: true, app: app, library: library) }
            if !batch {
                let desk = home.appendingPathComponent("desk-v1.json")
                let saved = try Data(contentsOf: desk)
                for patch: [String: Any] in [["version": 1], ["version": 3], ["before": []],
                    ["after": [NSNull(), NSNull()]], ["after": [NSNull(), NSNull(), NSNull()]]] {
                    let damaged = fields.merging(patch, uniquingKeysWith: { _, new in new })
                    try JSONSerialization.data(withJSONObject: damaged).write(to: journal, options: .atomic)
                    try reject(.damaged) { try DreamTransaction.recover(home: home) }
                    precondition(DreamTransaction.hasPending(home: home))
                }
                try manifest.write(to: journal, options: .atomic)
                var external = app.desk
                external.notes["other"] = "independent edit"
                let changed = try JSONEncoder().encode(external)
                try changed.write(to: desk, options: .atomic)
                try reject(.conflict) { try DreamTransaction.recover(home: home) }
                let retained = try Data(contentsOf: desk)
                precondition(retained == changed && DreamTransaction.hasPending(home: home))
                try saved.write(to: desk, options: .atomic)
            }
            try DreamTransaction.recover(home: home)
            try DreamTransaction.recover(home: home)
            let reopened = OddotStore(dataFolder: home)
            let restored = MemoryStore(folder: folder)
            precondition(reopened.desk.todos.count == 2 && reopened.desk.taskPairs?.count == 2)
            precondition(reopened.desk.todos.allSatisfy { ($0.finished != nil) == batch })
            precondition(restored.records.count == 2 && restored.records.allSatisfy { ($0.state == 4) == batch })
            let unchanged = try Data(contentsOf: file)
            precondition(unchanged == bytes && DreamHistory.FileVersion(file) == version)
            precondition(!DreamTransaction.hasPending(home: home) && !fm.fileExists(atPath: shadow.path))
        }
    #endif
}
