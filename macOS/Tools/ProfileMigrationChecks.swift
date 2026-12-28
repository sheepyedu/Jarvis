import Foundation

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
        work.lines = [WorkLine(mine: true, text: note), WorkLine(mine: false, text: "response")]
        work.output = ["saved output"]
        let prompt = Entry(user: true, text: note)
        let chat = ChatLog(entries: [prompt, Entry(user: false, text: "done", workReceipts: [id])],
                           customTitle: note, pinnedAt: Date())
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
                                cli: true, time: Date(), archived: false, fromOddot: true)
        let oldIndex = String(decoding: try json.encode([record]), as: UTF8.self)
            .replacingOccurrences(of: "\"fromOddot\"", with: "\"from" + old + "\"")
        try put(Data(oldIndex.utf8), index.appendingPathComponent("index.json"))
        try put(json.encode(work.updateSnapshot(includeTabs: false)), index.appendingPathComponent(id.uuidString + ".json"))
        try put(Data(note.utf8), project.appendingPathComponent("reference.md"))
        try fm.createSymbolicLink(atPath: project.appendingPathComponent("alias").path, withDestinationPath: "reference.md")
        let pulse = old.lowercased() + "-pulse"
        try put(Data("audio index".utf8), original.appendingPathComponent(pulse + "/events.sqlite3"))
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
        precondition(files["Workspace/A #1/reference.md"] == Data(note.utf8))
        let alias = try fm.destinationOfSymbolicLink(atPath: newProject.appendingPathComponent("alias").path)
        precondition(alias == "reference.md")
        precondition(files["oddot-pulse/events.sqlite3"] == Data("audio index".utf8))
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
        precondition(live.address == id && live.folder?.path == newProject.path && !live.active)
        precondition(live.lines.first?.text == note && live.output == ["saved output"])
        app.desk.notes["new"] = "post-upgrade"
        let repeatRun = try migration.run()
        let untouched = try snapshot(original)
        precondition(!repeatRun && untouched == initial && OddotStore(dataFolder: newHome).desk.notes["new"] == "post-upgrade")
        try failurePaths(folder)
        print("PASS one-way profile migration, Work receipts and paths, default sidebar, no replay, retry and rollback")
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
