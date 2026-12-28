import Foundation
import SQLite3

/// Run under the same temporary HOME and preference sandbox as crash recovery.
@MainActor enum ProfileMigrationChecks {
    private static let fm = FileManager.default
    private static let old = ProfileMigration.previousName
    private static let note = "My text: \(old) / \(old.lowercased()) · 原文保持不变"

    private static func put(_ bytes: Data, _ path: URL) throws {
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: path)
    }

    private static func snapshot(_ root: URL) throws -> [String: Data] {
        var result = [String: Data]()
        for path in try fm.subpathsOfDirectory(atPath: root.path) {
            let file = root.appendingPathComponent(path)
            if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[path] = try Data(contentsOf: file)
            }
        }
        return result
    }

    static func run(root: URL) throws {
        let folder = root.appendingPathComponent("brand import " + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let migration = ProfileMigration(parent: folder)
        let first = try migration.run()
        precondition(!first && !fm.fileExists(atPath: migration.destination.path))

        let original = migration.source
        let home = original.appendingPathComponent("desktop")
        let project = original.appendingPathComponent("Workspace/A #1", isDirectory: true)
        let id = UUID()
        let work = WorkSession()
        work.address = id
        work.folder = project
        let group = WorkPeerGroup(name: "Prior group", runtimeID: "team:" + UUID().uuidString, owner: id)
        work.peerGroup = group
        work.lines = [WorkLine(mine: true, text: note), WorkLine(mine: false, text: "response")]
        work.output = ["saved output"]
        let prompt = Entry(user: true, text: note)
        let stamp = WorkPeerStamp(sender: id, provider: work.agent, title: note, group: group.id)
        let chat = ChatLog(entries: [prompt, Entry(user: false, text: "done", workReceipts: [id], peer: stamp)],
                           peerGroup: group, customTitle: note, pinnedAt: Date())
        let receipt = WorkLaunch(id: id, parent: UUID(), chat: chat.id, profile: WorkLaunch.profileID(home),
            question: prompt.id, round: 1, request: nil, signature: "receipt", provider: work.agent.rawValue,
            directory: project, level: WorkAccess.restricted.rawValue, text: note, finished: Date(),
            status: .succeeded, result: "answer")
        let todo = JournalTodo(text: "Personal reminder", priority: true)
        let person = MemoryRecord(title: note, body: "private", category: .people, isPrivate: true)
        let task = MemoryRecord(id: todo.id, title: todo.text, body: note, category: .tasks,
                                source: old + " · To-do", links: [person.id])
        let rows = [person, task, MemoryRecord(title: "old", body: note, category: .life, frozenAt: Date())]
        let pair = TaskPair(task, todo: todo.id, fromTodo: true, createdTask: true)
        var ledger = TrackingLedger()
        ledger.policy.sources = ["github"]
        ledger.processed = ["seen"]
        ledger.removed = ["declined"]
        let desk = PersonalDesk(dispatchReceipts: [receipt], chats: [chat], todos: [todo],
                                notes: ["sample": note], tracking: ledger, taskPairs: [pair])
        let json = JSONEncoder()
        try put(json.encode(desk), home.appendingPathComponent("desk-v1.json"))
        try put(json.encode(rows), original.appendingPathComponent("memory/library-v1.json"))
        try put(json.encode(["memory": [Entry(user: true, text: note, scope: "memory"),
                                          Entry(user: false, text: "done", scope: "memory")]]),
                home.appendingPathComponent("memory-chat-v1.json"))
        var dreams = DreamHistory()
        dreams.feedback = ["x": note]
        dreams.indexedCount = 12
        dreams.intervalMinutes = 5
        dreams.manualAnchor = Date()
        try dreams.save(home)
        var discussion = TodoChatHistory()
        discussion.add(question: note, answer: "agreed")
        try discussion.write(home.appendingPathComponent("todo-chat-v1.json"))
        let schedule = TodoSchedule(prompt: note, work: WorkTimerTarget(work), running: true)
        try put(json.encode([schedule]), home.appendingPathComponent("todo-schedules-v1.json"))
        let report = BriefingPage(body: note)
        try put(json.encode(report), home.appendingPathComponent("briefings-v1/2026-12-01-day.json"))
        let index = home.appendingPathComponent("work-history-v1")
        let record = WorkRecent(id: id, title: note, agent: work.agent, folder: project,
                                cli: true, time: Date(), archived: false, peerGroup: group, fromOddot: true)
        let oldIndex = String(decoding: try json.encode([record]), as: UTF8.self)
            .replacingOccurrences(of: "\"fromOddot\"", with: "\"from" + old + "\"")
        try put(Data(oldIndex.utf8), index.appendingPathComponent("index.json"))
        try put(json.encode(work.updateSnapshot(includeTabs: false)), index.appendingPathComponent(id.uuidString + ".json"))
        try put(Data(note.utf8), project.appendingPathComponent("reference.md"))
        try fm.createSymbolicLink(atPath: project.appendingPathComponent("alias").path, withDestinationPath: "reference.md")
        try fm.createSymbolicLink(at: project.appendingPathComponent("absolute"), withDestinationURL: project.appendingPathComponent("reference.md"))
        let external = folder.appendingPathComponent("runtime/python")
        try put(Data("not a project file".utf8), external)
        let interpreter = project.appendingPathComponent(".venv/bin/python")
        try fm.createDirectory(at: interpreter.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: interpreter, withDestinationURL: external)
        for id in [RecordingSync.id, old.lowercased() + "-pulse"] {
            try seedRecording(original.appendingPathComponent(id))
        }
        try put(Data("not transferable".utf8), original.appendingPathComponent("mobile/pairing-v1.json"))
        try put(Data("no replay".utf8), home.appendingPathComponent("work-handoffs/job.json"))
        try put(Data("no defaults".utf8), original.appendingPathComponent("preferences.plist"))
        try put(Data("background".utf8), original.appendingPathComponent(old.lowercased() + "/timing-v1.json"))
        try DreamSetup.save(days: 30, home: home, selected: ["gmail"])
        let host = RemoteServerProfile(id: UUID().uuidString, label: "fixture", hostname: "example.invalid",
                                       username: "test", sshEnabled: true, syncRemoteCodex: true)
        try put(json.encode([host]), original.appendingPathComponent("remote/hosts-v1.json"))
        let initial = try snapshot(original)
        let imported = try migration.run()
        precondition(imported)
        let next = migration.destination, newHome = next.appendingPathComponent("desktop")
        let newProject = next.appendingPathComponent("Workspace/A #1", isDirectory: true)
        let files = try snapshot(next)
        let watch = OddotWatchSync(stateRoot: next.appendingPathComponent("watch"), homeURL: folder)
        precondition(!watch.config.enabled && !watch.config.includePrivateTodos)
        precondition(files["Workspace/A #1/reference.md"] == Data(note.utf8))
        let alias = try fm.destinationOfSymbolicLink(atPath: newProject.appendingPathComponent("alias").path)
        precondition(alias == "reference.md")
        let linked = try Data(contentsOf: newProject.appendingPathComponent("absolute"))
        let link = try fm.destinationOfSymbolicLink(atPath: newProject.appendingPathComponent("absolute").path)
        precondition(linked == Data(note.utf8) && !link.hasPrefix("/"))
        precondition(newProject.appendingPathComponent("absolute").resolvingSymlinksInPath()
            == newProject.appendingPathComponent("reference.md").resolvingSymlinksInPath())
        let skipped = try JSONDecoder().decode([String].self, from: files["Workspace-links-skipped.json"]!)
        precondition(skipped == ["Workspace/A #1/.venv/bin/python"])
        precondition(!fm.fileExists(atPath: newProject.appendingPathComponent(".venv/bin/python").path))
        for id in RecordingSync.allIDs {
            precondition(files[id + "/originals/clip.m4a"] == Data("audio".utf8))
            precondition(files[id + "/originals/clip.oddot-audio.json"] == Data("{}".utf8))
            precondition(files[id + "/transcripts/clip.md"] == Data(note.utf8))
            precondition(files[id + "/settings.json"] == nil)
            precondition(files[id + "/disabled"] == nil && files[id + "/paused"] == nil)
            let archive = next.appendingPathComponent(id + "/originals/clip.m4a")
            let db = next.appendingPathComponent(id + "/events.sqlite3")
            precondition(ConnectorBridge.rows(db, "SELECT archive, source, done FROM recordings") == [[archive.path, "iCloud/clip.m4a", "0"]])
            precondition(ConnectorBridge.rows(db, "SELECT COUNT(*) FROM memory_queue") == [["0"]])
        }
        precondition(files["mobile/pairing-v1.json"] == nil && files["desktop/work-handoffs/job.json"] == nil)
        precondition(files["preferences.plist"] == nil && files["oddot/timing-v1.json"] == nil)
        let app = OddotStore(dataFolder: newHome)
        let approval = try DreamingEngine.shared.selection(newHome)
        precondition(approval.stage == .selecting && approval.confirmedIDs == nil)
        let hosts = try JSONDecoder().decode([RemoteServerProfile].self, from: files["remote/hosts-v1.json"]!)
        precondition(hosts[0].id == host.id && !hosts[0].sshEnabled && !hosts[0].syncRemoteCodex)
        let fresh = MemoryStore(folder: next.appendingPathComponent("memory"))
        precondition(!app.storageProblem && !fresh.error && fresh.allRecords == rows && fresh.records.count == 2)
        precondition(fresh.allRecords[1].isTodoMirror && app.desk.taskPairs == [pair] && app.desk.todos == [todo])
        precondition(app.sidebar == SidebarLayout() && app.desk.notes["sample"] == note)
        precondition(app.desk.tracking?.policy == TrackingPolicy())
        precondition(app.desk.tracking?.processed == ledger.processed && app.desk.tracking?.removed == ledger.removed)
        precondition(TimelineEvent.source(old.lowercased(), false) == "奇异点")
        precondition(TrackingPolicy.name(old.lowercased(), true) == "Oddot chat")
        precondition(app.desk.chats.first?.entries.first?.text == note && app.desk.chats.first?.pinnedAt != nil)
        precondition(app.desk.chats.first?.peerGroup == nil && app.desk.chats.first?.entries.last?.peer == stamp)
        precondition(app.memoryChat.entries(.memory).last?.text == "done")
        let planner = TodoPlanner(home: newHome)
        precondition(planner.jobs.count == 1 && !planner.jobs[0].enabled && !planner.jobs[0].running)
        precondition(planner.jobs[0].work?.folder.path == newProject.path)
        let history = try DreamHistory.read(newHome)
        precondition(history.feedback["x"] == note && history.indexedCount == 12)
        precondition(history.manualAnchor == nil && history.intervalMinutes == nil)
        let todoHistory = try TodoChatHistory.read(newHome.appendingPathComponent("todo-chat-v1.json"))
        precondition(todoHistory.selectedChat?.turns.first?.question == note)
        let session = WorkSession()
        session.restoreDispatches(from: app)
        precondition(session.launches.first?.id == id && session.launches.first?.directory.path == newProject.path)
        precondition(session.launches.first?.result == "answer" && session.workers.isEmpty)
        let savedIndex = try JSONDecoder().decode([WorkRecent].self, from: files["desktop/work-history-v1/index.json"]!)
        precondition(savedIndex[0].fromOddot == true && savedIndex[0].folder?.path == newProject.path)
        let saved = try JSONDecoder().decode(WorkSession.UpdateSnapshot.self,
                            from: files["desktop/work-history-v1/" + id.uuidString + ".json"]!)
        let live = WorkSession()
        try live.resumeUpdate(saved)
        precondition(savedIndex[0].peerGroup == nil && live.peerGroup == nil && live.links.isEmpty)
        precondition(live.address == id && live.folder?.path == newProject.path && !live.active)
        precondition(live.lines.first?.text == note && live.output == ["saved output"])
        app.desk.notes["new"] = "post-upgrade"
        let repeatRun = try migration.run()
        let untouched = try snapshot(original)
        precondition(!repeatRun && untouched == initial && OddotStore(dataFolder: newHome).desk.notes["new"] == "post-upgrade")
        try interruptedWork(folder, saved: saved, id: id)
        try localConnector(folder)
        try board(folder, owner: id)
        try failurePaths(folder)
        print("PASS one-way profile migration, Work receipts and paths, default sidebar, no replay, retry and rollback")
    }

    private static func interruptedWork(_ parent: URL, saved: WorkSession.UpdateSnapshot, id: UUID) throws {
        let input = ProfileMigration(parent: parent.appendingPathComponent("interrupted"))
        let work = "desktop/work-history-v1/"
        try put(JSONEncoder().encode(saved), input.source.appendingPathComponent(work + id.uuidString + ".json"))
        let source = input.source.appendingPathComponent("Workspace")
        let checkout = "feature #1/.git"
        let admin = "main/.git/worktrees/feature"
        try put(Data(("gitdir: " + source.path + "/" + admin + "\n").utf8), source.appendingPathComponent(checkout))
        try put(Data((source.path + "/" + checkout + "\n").utf8), source.appendingPathComponent(admin + "/gitdir"))
        let bare = "project.git/worktrees/second/gitdir"
        try put(Data((source.path + "/second/.git\n").utf8), source.appendingPathComponent(bare))
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("feature #1/root").path, withDestinationPath: "..")
        let originals = try snapshot(input.source)
        try input.run()
        let index = input.destination.appendingPathComponent(work + "index.json")
        let rows = try JSONDecoder().decode([WorkRecent].self, from: Data(contentsOf: index))
        precondition(rows.map(\.id) == [id] && rows[0].agent.rawValue == saved.provider)
        let target = input.destination.appendingPathComponent("Workspace")
        let linked = try String(contentsOf: target.appendingPathComponent(checkout), encoding: .utf8)
        let back = try String(contentsOf: target.appendingPathComponent(admin + "/gitdir"), encoding: .utf8)
        precondition(linked == "gitdir: " + target.path + "/" + admin + "\n" && back == target.path + "/" + checkout + "\n")
        let reverse = try String(contentsOf: target.appendingPathComponent(bare), encoding: .utf8)
        precondition(reverse == target.path + "/second/.git\n")
        precondition(target.appendingPathComponent("feature #1/root").resolvingSymlinksInPath().path
            == target.resolvingSymlinksInPath().path)
        let after = try snapshot(input.source)
        precondition(originals == after)
    }

    private static func localConnector(_ parent: URL) throws {
        let input = ProfileMigration(parent: parent.appendingPathComponent("snapshots"))
        let file = "Workspace/records.json"
        let pack: [String: Any] = ["id": "localdata", "name": "Local", "scope": "file", "guide": note, "agent": note,
                                  "format": old.lowercased() + ".connector.v1", "records": [["title": "title", "summary": note]]]
        let data = try JSONSerialization.data(withJSONObject: pack)
        try put(data, input.source.appendingPathComponent(file))
        let binding = LocalConnector(id: "local-localdata", name: "Local", scope: "file", guide: note, agent: note,
                                     sourcePath: input.source.appendingPathComponent(file).path, synced: .distantPast, count: 1)
        try binding.save(root: input.source, adding: true)
        let providers = ["gmail", "imap", "notion", "zoom", "calendar", "eml"]
        let cache = input.source.appendingPathComponent("connectors/records.sqlite3")
        try put(Data(), cache)
        var db: OpaquePointer?
        precondition(sqlite3_open(cache.path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, "CREATE TABLE state(source TEXT, last_ok INTEGER, last_error TEXT)", nil, nil, nil) == SQLITE_OK)
        for id in providers {
            let row = "INSERT INTO state VALUES ('\(id):default', 1700000000, NULL)"
            precondition(sqlite3_exec(db, row, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(db)
        let market = ExtraSource.info("wechat-export")!
        let receipt = ExtraSource.Receipt(scope: parent.appendingPathComponent("export.json").path, count: 1, date: .distantPast)
        try put(JSONEncoder().encode(receipt), market.file(input.source, "receipt.json"))
        try put(Data(), market.file(input.source, "snapshot.sqlite3"))
        try input.run()
        let items = ConnectorBridge.inspect(root: input.destination)
        for id in providers {
            let cached = items.first(where: { $0.id == id })!
            precondition(cached.connected && !cached.selected && !cached.dreamEnabled && !cached.timed)
        }
        let rules = try ConnectorTiming.load(input.destination)
        precondition(market.receipt(input.destination)?.count == 1 && !market.installed(input.destination))
        precondition(rules[market.id]?.enabled == false && rules[market.id]?.minutes == nil)
        let item = items.first(where: { $0.id == binding.id })!
        precondition(!item.selected && !item.appRefreshDue(Date(), previous: nil))
        let rows = try item.local!.records(at: input.destination.appendingPathComponent(file))
        precondition(rows.count == 1 && rows[0].summary == note)
        precondition((try? LocalConnector.package(data)) == nil)
        let other = parent.appendingPathComponent("different.json")
        try put(data, other)
        precondition((try? item.local!.records(at: other)) == nil)
    }

    private static func board(_ parent: URL, owner: UUID) throws {
        let input = ProfileMigration(parent: parent.appendingPathComponent("boards"))
        let relative = "runtime-v1/runtime.sqlite3"
        let url = input.source.appendingPathComponent(relative)
        try put(Data(), url)
        let actor = old.lowercased() + "_session_id:" + owner.uuidString
        let schema = """
            CREATE TABLE items(kind TEXT, id TEXT PRIMARY KEY, scope TEXT, value TEXT NOT NULL);
            CREATE TABLE revisions(doc TEXT, rev INTEGER, section TEXT, author TEXT, body TEXT, stamp INTEGER);
            INSERT INTO items VALUES ('session','\(actor)',NULL,'{"id":"\(actor)","kind":"local_work","device":"previous"}');
            INSERT INTO items VALUES ('doc','doc:1',NULL,'{"id":"doc:1","owner":"\(actor)","title":"QA","rev":1,"roles":{"\(actor)":"owner","peer":"write"}}');
            INSERT INTO items VALUES ('worker','job:1',NULL,'{"state":"active"}');
            INSERT INTO revisions VALUES ('doc:1',1,'Progress','\(actor)','\(old) text',1000);
            """
        var db: OpaquePointer?
        precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
        precondition(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let before = try snapshot(input.source)
        try input.run()
        let migrated = input.destination.appendingPathComponent(relative)
        let actorID = WorkRoute.native(owner).session
        let items = ConnectorBridge.rows(migrated, "SELECT kind, value FROM items")
        precondition(items.count == 1 && items[0][0] == "doc")
        let board = try JSONSerialization.jsonObject(with: Data(items[0][1].utf8)) as! [String: Any]
        precondition(board["owner"] as? String == actorID && board["roles"] as? [String: String] == [actorID: "owner"])
        precondition(ConnectorBridge.rows(migrated, "SELECT author, body FROM revisions") == [[actorID, old + " text"]])
        let after = try snapshot(input.source)
        precondition(before == after)
        print("PASS interrupted Work index, linked checkout, private board ownership, connector consent and local snapshot compatibility")
    }

    private static func seedRecording(_ root: URL) throws {
        let archive = root.appendingPathComponent("originals/clip.m4a")
        try put(Data("audio".utf8), archive)
        try put(Data("{}".utf8), root.appendingPathComponent("originals/clip." + old.lowercased() + "-audio.json"))
        try put(Data(note.utf8), root.appendingPathComponent("transcripts/clip.md"))
        try put(Data("{}".utf8), root.appendingPathComponent("settings.json"))
        try put(Data(), root.appendingPathComponent("disabled"))
        try put(Data(), root.appendingPathComponent("paused"))
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        precondition(sqlite3_open(root.appendingPathComponent("events.sqlite3").path, &db) == SQLITE_OK)
        let schema = """
            CREATE TABLE recordings(id TEXT PRIMARY KEY, source TEXT, archive TEXT, done INTEGER);
            CREATE TABLE memory_queue(token TEXT PRIMARY KEY, line TEXT NOT NULL, change TEXT NOT NULL);
            INSERT INTO memory_queue VALUES ('unconfirmed', 'clip', '{}');
            """
        precondition(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        var insert: OpaquePointer?
        defer { sqlite3_finalize(insert) }
        let sql = "INSERT INTO recordings VALUES ('clip', 'iCloud/clip.m4a', ?, 0)"
        precondition(sqlite3_prepare_v2(db, sql, -1, &insert, nil) == SQLITE_OK)
        precondition(sqlite3_bind_text(insert, 1, archive.path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK)
        precondition(sqlite3_step(insert) == SQLITE_DONE)
    }

    private static func failurePaths(_ root: URL) throws {
        let migration = ProfileMigration(parent: root.appendingPathComponent("failures"))
        let source = migration.source.appendingPathComponent("desktop/desk-v1.json")
        try put(Data("bad JSON".utf8), source)
        do { try migration.run(); preconditionFailure("invalid desk accepted") } catch is DecodingError {}
        let bytes = try JSONEncoder().encode(PersonalDesk())
        try put(bytes, source)
        do { try migration.run { true }; preconditionFailure("running profile copied") } catch ProfileMigration.Issue.busy {}
        var checks = 0
        do {
            try migration.run {
                checks += 1
                if checks == 2 { try? put(Data("changed".utf8), source) }
                return false
            }
            preconditionFailure("source race accepted")
        } catch ProfileMigration.Issue.changed {}
        try put(bytes, source)
        let link = migration.source.appendingPathComponent("memory")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        do { try migration.run(); preconditionFailure("link followed") } catch ProfileMigration.Issue.unsafe {}
        try fm.removeItem(at: link)
        let workspace = migration.source.appendingPathComponent("Workspace")
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let escape = workspace.appendingPathComponent("alias")
        try fm.createSymbolicLink(atPath: escape.path, withDestinationPath: "../desktop/desk-v1.json")
        do { try migration.run(); preconditionFailure("link to original accepted") } catch ProfileMigration.Issue.unsafe {}
        try fm.removeItem(at: escape)
        precondition(!fm.fileExists(atPath: migration.destination.path))
        let other = migration.destination.appendingPathComponent("existing.txt")
        try put(Data("keep".utf8), other)
        do { try migration.run(); preconditionFailure("existing profile replaced") } catch ProfileMigration.Issue.conflict {}
        let retained = try Data(contentsOf: other)
        precondition(retained == Data("keep".utf8))
        try fm.removeItem(at: other)
        let retry = try migration.run()
        precondition(retry)
    }
}
