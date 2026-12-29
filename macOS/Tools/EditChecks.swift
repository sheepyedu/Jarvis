import Darwin
import Foundation

@MainActor
enum EditChecks {
    static func run(root: URL) throws {
        typealias Input = [String: Any]
        let base = root.appendingPathComponent("edits-" + UUID().uuidString)
        let folder = base.appendingPathComponent("memory")
        let desktop = base.appendingPathComponent("desktop")
        let app = OddotStore(dataFolder: desktop)
        let store = MemoryStore(folder: folder)
        let reader = MemoryTools(root: base, includePrivate: true, sources: [])
        defer { try? FileManager.default.removeItem(at: base) }
        let definitions = AssistantEdits.definitions
        precondition(JSONSerialization.isValidJSONObject(definitions))
        precondition(
            Set(definitions.compactMap { $0["name"] as? String }) == [
                "memory_create", "memory_update", "memory_merge", "memory_delete", "todo_create", "todo_update",
            ])
        try AssistantEdits.validateCreation(
            name: "memory_create", args: ["category": "people", "title": "示例", "body": "资料", "peopleGroup": "family"])
        try AssistantEdits.validateCreation(name: "todo_create", args: ["text": "跟进", "due": "2028-02-29"])
        let rejected: [(String, Input)] = [
            ("memory_update", ["category": "projects", "title": "示例"]),
            ("memory_create", ["category": "projects", "title": " "]),
            ("memory_create", ["category": "projects", "title": "示例", "state": 5]),
            ("memory_create", ["category": "projects", "title": "示例", "peopleGroup": "family"]),
            ("memory_create", ["category": "people", "title": "示例", "fields": ["4": "字段越界"]]),
            ("memory_create", ["category": "people", "title": "示例", "fields": ["0": " "]]),
            (
                "memory_create",
                ["category": "people", "title": "示例", "fields": ["0": String(repeating: "字", count: 4001)]]
            ),
            ("memory_create", ["category": "people", "title": "示例", "links": [UUID().uuidString]]),
            ("todo_create", ["text": "跟进", "due": "2027-02-29"]),
            ("todo_create", ["text": "跟进", "done": true]),
            ("todo_create", ["text": "跟进", "id": UUID().uuidString]),
        ]
        for (tool, input) in rejected {
            do {
                try AssistantEdits.validateCreation(name: tool, args: input)
                preconditionFailure("Invalid Dreaming proposal accepted")
            } catch AssistantEdits.Failure.invalid {}
        }
        precondition(store.records.isEmpty && app.desk.todos.isEmpty)
        @discardableResult
        func send(_ name: String, _ params: Input) throws -> Input {
            // Exercise NSNumber and nested dictionaries as received over MCP.
            let received =
                try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: params)) as! Input
            let result = try AssistantEdits.apply(name: name, args: received, app: app, memories: store)
            precondition(result["ok"] as? Bool == true && JSONSerialization.isValidJSONObject(result))
            precondition((result["revision"] as? String)?.count == 64)
            return result
        }
        func checkFailure(_ error: AssistantEdits.Failure, _ name: String, _ params: Input) throws {
            let before = store.records
            let todos = app.desk.todos.map(AssistantEdits.revision)
            do {
                try send(name, params)
                preconditionFailure("Unexpected success: " + name)
            } catch let got as AssistantEdits.Failure {
                precondition(got == error, "Expected \(error) but got \(got)")
            }
            precondition(before == store.records && todos == app.desk.todos.map(AssistantEdits.revision))
        }
        let personID = UUID().uuidString
        let projectID = UUID().uuidString
        let person: Input = [
            "category": "people", "title": "示例伙伴", "peopleGroup": "family", "heatOverride": 76,
            "source": "entry-10", "isPrivate": true, "id": personID, "state": 2,
            "fields": ["0": "同事", "1": "设计组"], "body": "已确认的资料",
        ]
        let initial = try send("memory_create", person)
        precondition(initial["created"] as? Bool == true && initial["id"] as? String == personID)
        let replay = try send("memory_create", person)
        precondition(replay["changed"] as? Bool == false && store.records.count == 1)
        let project = try send(
            "memory_create",
            [
                "id": projectID, "title": "样例展览", "category": "projects",
                "fields": ["0": "开幕", "4": "图册"], "occurred": "2026-12-19T03:12:00+08:00",
                "state": 1, "links": [personID], "pinned": true,
            ])
        let projectRevision = project["revision"] as! String
        let lookup = reader.invoke(["name": "memory_get", "arguments": ["id": projectID]])
        precondition(lookup["revision"] as? String == projectRevision)
        precondition(lookup["links"] as? [String] == [personID])
        let update = try send(
            "memory_update",
            [
                "id": projectID, "expectedRevision": projectRevision,
                "state": 3, "fields": ["0": "", "2": "已开幕"], "appendBody": "验收通过", "removeLinks": [personID],
            ])
        let current = store.records[0]
        precondition(current.fields == ["4": "图册", "2": "已开幕"] && current.state == 3 && current.links.isEmpty)
        precondition(current.pinned && current.occurred != nil && current.body == "验收通过")
        try checkFailure(.stale, "memory_update", ["id": projectID, "state": 0, "expectedRevision": projectRevision])
        try checkFailure(.invalid, "memory_update", ["id": projectID, "title": "覆盖旧标题"])
        try checkFailure(.duplicate, "memory_create", ["title": "样例展览", "category": "projects", "body": "新条目"])
        try checkFailure(.duplicate, "memory_create", ["title": "另一个项目", "category": "projects", "id": projectID])
        try checkFailure(
            .badLink, "memory_update",
            ["id": projectID, "expectedRevision": update["revision"]!, "links": [projectID]])
        try checkFailure(
            .badLink, "memory_create", ["category": "life", "title": "外出", "links": [UUID().uuidString]])
        try checkFailure(.invalid, "memory_create", ["title": "外出", "category": "life", "state": 6])
        try checkFailure(.invalid, "memory_create", ["title": "外出", "category": "life", "fields": ["5": "不存在"]])
        try checkFailure(.invalid, "memory_create", ["title": "外出", "category": "life", "peopleGroup": "family"])
        try checkFailure(.invalid, "memory_create", ["title": "外出", "category": "life", "isPrivate": 1])
        try checkFailure(.invalid, "memory_create", ["title": "外出", "category": "life", "state": false])
        try checkFailure(.invalid, "memory_create", ["title": "   ", "category": "projects"])
        try checkFailure(.invalid, "memory_create", ["title": "外出", "category": "life", "photo": "不可写"])
        try checkFailure(.invalid, "memory_delete", ["id": personID])
        try send(
            "memory_update",
            [
                "expectedRevision": initial["revision"]!, "id": personID, "addLinks": [projectID],
                "heatOverride": -1, "appendBody": "后续资料",
            ])
        precondition(store.records[0].isPrivate && store.records[0].body == "已确认的资料\n\n后续资料")
        precondition(store.records[0].links.first?.uuidString == projectID && store.records[0].heatOverride == nil)
        for kind in ["tasks", "life", "knowledge"] {
            let params: Input = ["category": kind, "title": "示例 " + kind]
            let first = try send("memory_create", params)
            let again = try send("memory_create", params)
            precondition(again["id"] as? String == first["id"] as? String && again["changed"] as? Bool == false)
            precondition(!store.records[0].isPrivate)
        }
        precondition(MemoryStore(folder: folder).records == store.records && store.records.count == 5)
        var tracking = TrackingLedger()
        tracking.policy.sources = Set(TrackingPolicy.ids)
        app.desk.tracking = tracking
        app.desk.notes["1234"] = "保留用户原来的笔记"
        let todoID = UUID().uuidString
        let task: Input = ["text": "订纸", "priority": true, "due": "2026-12-21", "id": todoID, "source": "来源 #12"]
        let created = try send("todo_create", task)
        let result = reader.invoke(["name": "desktop_search", "arguments": ["kind": "todos"]])
        let readBack = (result["items"] as? [Input])?.first
        precondition(readBack?["revision"] as? String == created["revision"] as? String)
        let again = try send("todo_create", task)
        precondition(again["changed"] as? Bool == false && app.desk.todos.count == 1)
        let done = try send(
            "todo_update",
            [
                "id": todoID, "expectedRevision": created["revision"]!, "done": true,
                "source": "交付 #14",
            ])
        precondition(app.desk.todos[0].finished == nil && app.desk.todos[0].proposedCompletion != nil && app.desk.todos[0].proofs?.count == 2)
        precondition(app.desk.todos[0].priority && app.desk.todos[0].due != nil)
        try checkFailure(
            .stale, "todo_update", ["id": todoID, "expectedRevision": created["revision"]!, "done": false])
        let reopened = try send(
            "todo_update",
            [
                "id": todoID, "expectedRevision": done["revision"]!, "done": false,
                "text": "检查数量", "priority": false, "due": "",
            ])
        let saved = OddotStore(dataFolder: desktop).desk.todos[0]
        precondition(saved.finished == nil && saved.due == nil && saved.text == "检查数量" && !saved.priority)
        precondition(AssistantEdits.revision(saved) == reopened["revision"] as? String && saved.proofs?.count == 2)
        precondition(app.desk.notes["1234"] == "保留用户原来的笔记" && app.desk.tracking?.policy == tracking.policy)
        for due in ["2026-02-29", "2026-02-29T14:42:00+08:00", "2026-02-28T07:42:00+08:70"] {
            try checkFailure(.invalid, "todo_create", ["text": "错误日期", "due": due])
        }
        try checkFailure(.invalid, "todo_create", ["text": "错误类型", "priority": 0])
        try checkFailure(
            .missing, "todo_update", ["id": UUID().uuidString, "expectedRevision": "missing", "text": "无"])
        let library = folder.appendingPathComponent("library-v1.json")
        let bad = Data("corrupted".utf8)
        try bad.write(to: library, options: .atomic)
        try checkFailure(.stale, "memory_create", ["category": "life", "title": "不可覆盖外部变更"])
        let corruptStore = MemoryStore(folder: folder)
        let deskFile = desktop.appendingPathComponent("desk-v1.json")
        try bad.write(to: deskFile, options: .atomic)
        try checkFailure(.stale, "todo_create", ["text": "不可覆盖外部变更"])
        let corruptApp = OddotStore(dataFolder: desktop)
        for (tool, input) in [("memory_create", person), ("todo_create", task)] {
            do {
                _ = try AssistantEdits.apply(name: tool, args: input, app: corruptApp, memories: corruptStore)
                preconditionFailure("corrupt file overwritten")
            } catch AssistantEdits.Failure.storage {}
        }
        let a = try Data(contentsOf: library)
        let b = try Data(contentsOf: deskFile)
        precondition(a == bad && b == bad)
        try archiveChecks(root: base.appendingPathComponent("archive"))
        print(
            "Edits passed: five memory types, patches, links, stale writes, replay, completion, reopen and storage failure."
        )
    }

    static func numberedTodos(root: URL) async throws {
        typealias Input = [String: Any]
        let base = root.appendingPathComponent("numbers-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let home = base.appendingPathComponent("desktop")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let file = home.appendingPathComponent("desk-v1.json")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = (1...120).map { n in
            JournalTodo(text: n == 120 ? "Review PR #12" : "Example \(n)", created: start.addingTimeInterval(Double(n)))
        }
        let target = rows[11], other = rows[119]
        try JSONEncoder().encode(PersonalDesk(todos: rows.reversed())).write(to: file)
        let app = OddotStore(dataFolder: home)
        let library = MemoryStore(folder: base.appendingPathComponent("memory"))
        app.assistantLibrary = library
        precondition(AssistantEdits.matchesSavedDesk(app))
        precondition(app.desk.todoReference(target) == "#12" && app.desk.todoReference(other) == "#120")
        let migrated = try JSONDecoder().decode(PersonalDesk.self, from: Data(contentsOf: file))
        precondition(migrated.todoNumber(target.id) == 12 && migrated.todos == rows.reversed())
        app.desk.dispatchTitles = [UUID(): "A", UUID(): "B", UUID(): "C"]
        precondition(AssistantEdits.matchesSavedDesk(app))
        func search(_ query: String, full: Bool = true) -> [Input] {
            let tool = MemoryTools(root: base, includePrivate: full, sources: [])
            let reply = tool.invoke(["name": "desktop_search", "arguments": ["kind": "todos", "query": query]])
            return reply["items"] as! [Input]
        }
        precondition(search("#1").count == 1 && search("#12").count == 1 && search("#999").isEmpty)
        precondition(search("待办 #12").first?["id"] as? String == target.id.uuidString)
        precondition(search("PR #12").first?["id"] as? String == other.id.uuidString)
        precondition(search("#12", full: false).first?["revision"] == nil)
        precondition(search("#12").first?["revision"] as? String == AssistantEdits.revision(target))
        precondition(TodoReference.mentions(in: "PR #12, issue #12, #123").isEmpty)
        precondition(TodoReference.mentions(in: "把待办 #12 改到明天，与 To-do #120 对比") == [12, 120])
        for access in [HomeAccess.full, .memory, .selected] {
            let chat = HomeChat(access: access, sources: [], directory: base)
            let prompt = try chat.prompt(question: "待办 #12 到期了吗", history: [], attachments: [], english: false)
            precondition(prompt.contains("query=\"#12\"") == (access != .selected))
            let pr = try chat.prompt(question: "修订 PR #12", history: [], attachments: [], english: false)
            precondition(!pr.contains("query=\"#12\""))
        }
        let planner = app.planner
        precondition(!planner.context(app).split(separator: "\n").contains { $0.hasPrefix("#12 ") })
        precondition(planner.referencePreview(app, query: "待办 #12 到期了吗")?.contains(target.text) == true)
        planner.executor = { prompt, web in
            precondition(!web && prompt.contains(target.text) && !prompt.contains(other.text))
            return #"{"answer":"预览","action":"reschedule","when":"2030-05-02 11:45"}"#
        }
        planner.input = "把待办 #12 改到明天"
        await planner.chat(app, includeTasks: false)
        guard let change = app.todoChatChange else { preconditionFailure("Missing preview") }
        app.todoChatChange = nil
        precondition(change.id == target.id && app.desk.todos.last { $0.id == target.id }?.due == nil)
        app.homeAccess = .memory
        precondition(!change.save(in: app))
        app.homeAccess = .full
        precondition(change.save(in: app) && !change.save(in: app))
        precondition(app.desk.todos.first?.id == target.id && app.desk.todos.first?.due == change.due)
        do {
            _ = try AssistantChannel.execute("todo_update", args: [
                "id": other.id.uuidString, "expectedRevision": AssistantEdits.revision(other), "done": true,
            ], app: app, memories: library, references: [12])
            preconditionFailure("A different valid ID and revision must not bypass the number")
        } catch AssistantEdits.Failure.missing {}
        planner.executor = { _, _ in preconditionFailure("Unavailable reference sent to model") }
        app.homeAccess = .selected
        planner.input = "待办 #12"
        await planner.chat(app, includeTasks: false)
        app.homeAccess = .full
        planner.input = "待办 #999"
        await planner.chat(app, includeTasks: true)
        planner.executor = { _, _ in
            try? await Task.sleep(for: .milliseconds(50))
            return #"{"answer":"预览","action":"reschedule","when":"2030-05-03"}"#
        }
        planner.input = "待办 #12 改到下周"
        planner.submitChat(app)
        await Task.yield()
        planner.stopChat()
        try await Task.sleep(for: .milliseconds(75))
        precondition(app.todoChatChange == nil && planner.proposed == nil)
        var done = app.desk.todos.first!
        done.finished = start
        precondition(app.persist(done) && search("#12").first?["done"] as? Bool == true)
        done.finished = nil
        precondition(app.persist(done) && app.desk.todoNumber(done.id) == 12)
        app.desk.todos.reverse()
        app.discardTodo(other)
        let restarted = OddotStore(dataFolder: home)
        precondition(AssistantEdits.matchesSavedDesk(restarted) && restarted.desk.todoNumber(target.id) == 12)
        precondition(search("#120").isEmpty && restarted.desk.todoReference(other) == nil)
        let new = JournalTodo(text: "New")
        precondition(restarted.persist(new) && restarted.desk.todoNumber(new.id) == 121)
        let created = try DreamTransaction.commit(app: restarted, library: library) { staged, memory in
            try DreamHistory().save(staged.home)
            return try AssistantEdits.apply(name: "todo_create", args: ["text": "Dream"], app: staged, memories: memory, dreaming: true)
        }
        precondition(created["reference"] as? String == "#122" && search("#122").first?["excerpt"] as? String == "Dream")
        let mirror = MemoryRecord(title: "Mirror", body: "", category: .tasks, importance: 2)
        var synced = PersonalDesk(), records = [mirror]
        precondition(TaskSync.reconcile(&records, &synced, at: start) && synced.todoNumber(mirror.id) == 1)
        records[0].importance = 1
        _ = TaskSync.reconcile(&records, &synced, at: start)
        precondition(synced.todoNumber(mirror.id) == nil)
        records[0].importance = 2
        _ = TaskSync.reconcile(&records, &synced, at: start)
        precondition(synced.todoNumber(mirror.id) == 1)
        var grouped = target, sibling = other
        grouped.actionGroup = sibling.id
        sibling.actionGroup = sibling.id
        let pair = TaskPair(mirror, todo: sibling.id, fromTodo: true)
        var desk = PersonalDesk(todos: [grouped, sibling], taskPairs: [pair])
        desk.assignTodoNumbers()
        precondition(desk.todoNumber(grouped.id) != desk.todoNumber(sibling.id))
        precondition(desk.chatTodos(in: records).count == 2)
        records[0].isPrivate = true
        precondition(desk.chatTodos(in: records).isEmpty)
        records[0].isPrivate = false
        records[0].frozenAt = start
        precondition(desk.chatTodos(in: records).isEmpty && desk.chatTodos(in: []).isEmpty)
        restarted.desk.taskPairs = [TaskPair(records[0], todo: target.id, fromTodo: true)]
        precondition(library.commitConsolidation(records) && search("#12").isEmpty)
        records[0].isPrivate = true
        records[0].frozenAt = nil
        precondition(library.commitConsolidation(records) && search("#12", full: false).isEmpty)
        let current = restarted.desk.todos.first { $0.id == target.id }!
        do {
            _ = try AssistantChannel.execute("todo_update", args: [
                "id": target.id.uuidString, "expectedRevision": AssistantEdits.revision(current), "priority": true,
            ], app: restarted, memories: library, references: [12])
            preconditionFailure("Private binding accepted a numbered edit")
        } catch AssistantEdits.Failure.protected {}
        sibling.privateTaskID = mirror.id
        precondition(desk.todoReference(sibling) == nil)
        let bulk = OddotStore(dataFolder: base.appendingPathComponent("bulk/desktop"))
        bulk.desk.todos = [grouped, other]
        precondition(AssistantEdits.matchesSavedDesk(bulk) && bulk.desk.todoNumber(grouped.id) == 1)
        bulk.desk.todos = [grouped]
        precondition(AssistantEdits.matchesSavedDesk(bulk) && bulk.desk.todoNumber(other.id) == nil)
        for n in [0, 1, 4] {
            let corrupt: Input = ["active": [grouped.id.uuidString: 1, sibling.id.uuidString: n], "reserved": [:]]
            let data = try JSONSerialization.data(withJSONObject: corrupt)
            precondition((try? JSONDecoder().decode(TodoNumbers.self, from: data)) == nil)
        }
        print("PASS numbered to-dos · 120 legacy items, exact search, chat, stale saves, privacy, sync, deletion and Dreaming")
        // Foundation can turn /private/var back into the /var symlink even
        // after resolvingSymlinksInPath(). Use a physical test directory so
        // the production O_NOFOLLOW_ANY policy is exercised unchanged.
        let temp = ProcessInfo.processInfo.environment["TMPDIR"] ?? root.path
        guard let path = realpath(temp, nil) else { throw CocoaError(.fileReadUnknown) }
        defer { free(path) }
        try await privateNumbers(root: URL(fileURLWithPath: String(cString: path), isDirectory: true))
    }

    private static func privateNumbers(root: URL) async throws {
        let fm = FileManager.default, base = root.appendingPathComponent("local-" + UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let home = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
        let app = OddotStore(dataFolder: home), library = MemoryStore(folder: folder)
        let now = Date(), shared = JournalTodo(text: "Public reminder")
        let secret = MemoryRecord(title: "LocalOnly", body: "", category: .tasks,
                                  updated: now.addingTimeInterval(-60), isPrivate: true, importance: 2)
        var finished = MemoryRecord(title: "Private history", body: "", category: .tasks, isPrivate: true, state: 4)
        finished.privateReminder = JournalTodo(text: finished.title, finished: now, actionGroup: shared.id)
        precondition(library.commitConsolidation([finished, secret]) && app.persist(shared))
        app.assistantLibrary = library
        app.bindTaskSync(library)
        precondition(app.todoReference(shared) == "#1", "Unexpected public reference")
        precondition(app.privateTodoNumber(secret.id) == 1, "Missing first private reference")
        precondition(app.localTodoMatches("#1").map(\.id) == [shared.id])
        for query in ["#P1", "待办 #P1", "待办事项 ＃Ｐ１", "to-do #p1", "Todo#P1"] {
            precondition(TodoReference.mentions(in: query, scoped: true).isEmpty)
            precondition(TodoReference.privateMentions(in: query, scoped: true) == [1])
            precondition(app.localTodoMatches(query).map(\.id) == [secret.id])
        }
        precondition(TodoReference.privateMentions(in: "PR #1, #P12abc, #P1.5", scoped: true).isEmpty)
        precondition(app.localTodoMatches("#P12").isEmpty && app.localTodoMatches(secret.title).isEmpty)
        precondition(app.localTodoMatches("#P2").first?.id == finished.id)
        app.searchDestination = .privateTodo(secret.id, number: 1)
        app.finishSearch()
        precondition(app.todoInspectionID == secret.id)
        var item = app.localTodoMatches("#P1")[0]
        precondition(app.todoReference(item) == "#P1" && app.desk.todoReference(item) == nil)
        item.finished = now
        precondition(app.persist(item) && app.localTodoMatches("#P1").first?.finished != nil)
        item.finished = nil
        precondition(app.persist(item) && app.localTodoMatches("#P1").first?.id == secret.id)
        precondition(app.localTodoMatches("#P1").first?.finished == nil)
        app.syncTasks()
        let file = library.privateTodoNumbersFile
        let original = try Data(contentsOf: file)
        let attributes = try fm.attributesOfItem(atPath: file.path)
        precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        precondition(!String(decoding: original, as: UTF8.self).contains(secret.id.uuidString))

        let question = "查看私密待办 #P1"
        app.draft = question
        app.send(records: library.records)
        precondition(app.pending == nil && app.draft == question && app.desk.chats.isEmpty)
        app.sendToOddot(item)
        precondition(app.chatAttachments(in: library.records).map(\.id) == [secret.id])
        app.chatID = UUID()
        app.pending = app.chatID
        app.chosen = [finished.id]
        precondition(!app.enqueueHome() && app.draft == question)
        app.chosen = [secret.id]
        precondition(app.enqueueHome() && app.followUps.first?.memories == [secret.id])
        app.pending = nil
        app.dequeueHome(app.followUps[0])
        let planner = app.planner
        planner.executor = { _, _ in preconditionFailure("A private number reached the model") }
        planner.input = question + " 和待办 #1"
        await planner.chat(app, includeTasks: true)
        precondition(planner.history.selectedChat?.turns.last?.answer.contains("⌘K") == true)
        let restored = TodoPlanner(home: home)
        restored.executor = { prompt, _ in
            precondition(!prompt.contains("#P1") && !prompt.contains(secret.title) && !prompt.contains(secret.id.uuidString))
            return #"{"action":"chat","answer":"OK"}"#
        }
        restored.input = "Ordinary message"
        await restored.chat(app, includeTasks: true)
        for full in [false, true] {
            let tools = MemoryTools(root: base, includePrivate: full, sources: [])
            let result = tools.invoke(["name": "desktop_search", "arguments": ["kind": "todos", "query": "#P1"]])
            precondition((result["items"] as? [MemoryTools.Object])?.isEmpty == true)
        }
        let fresh = OddotStore(dataFolder: home), store = MemoryStore(folder: folder)
        fresh.assistantLibrary = store
        fresh.bindTaskSync(store)
        let reread = try Data(contentsOf: file)
        precondition(reread == original && fresh.privateTodoNumber(secret.id) == 1 && fresh.todoReference(shared) == "#1")
        let imported = MemoryRecord(title: "New local task", body: "", category: .tasks, isPrivate: true, importance: 2)
        try fresh.beginDreamWrites(store)
        try DreamTransaction.commit(app: fresh, library: store) { shadow, memory in
            precondition(memory.commitConsolidation([imported] + memory.allRecords.reversed()))
            try DreamHistory().save(shadow.home)
        }
        precondition(fresh.memoryReadOnly && fresh.privateTodoNumber(imported.id) == 3)
        precondition(store.matchesSavedLibrary() && AssistantEdits.matchesSavedDesk(fresh))
        fresh.endDreamWrites(store)
        var frozen = store.allRecords
        frozen[frozen.firstIndex { $0.id == secret.id }!].frozenAt = now
        precondition(store.commitConsolidation(frozen))
        precondition(fresh.localTodoMatches("#P1").isEmpty && fresh.localTodoMatches(secret.title).isEmpty)
        precondition(store.remove(imported.id))
        let replacement = MemoryRecord(title: imported.title, body: "", category: .tasks, isPrivate: true, importance: 2)
        precondition(store.save(replacement) && fresh.privateTodoNumber(replacement.id) == 4)
        fresh.searchDestination = .privateTodo(imported.id, number: 3)
        fresh.finishSearch()
        precondition(fresh.todoInspectionID == nil && fresh.localTodoMatches("#P3").isEmpty)
        let desktop = String(decoding: try Data(contentsOf: home.appendingPathComponent("desk-v1.json")), as: UTF8.self)
        for row in [secret, finished, imported, replacement] {
            precondition(!desktop.contains(row.id.uuidString) && !desktop.contains(row.title))
        }
        try privateNumberFiles(root: base)
        print("PASS private numbers · first display, search, navigation, completion, restart, import, freeze, deletion and isolation")
    }

    private static func privateNumberFiles(root: URL) throws {
        let fm = FileManager.default, base = root.appendingPathComponent("files")
        let home = base.appendingPathComponent("desktop")
        let memory = MemoryStore(folder: base.appendingPathComponent("memory"))
        let item = MemoryRecord(title: "Local", body: "", category: .tasks, isPrivate: true, importance: 2)
        precondition(memory.save(item))
        let file = memory.privateTodoNumbersFile
        func bind() -> Int? {
            let app = OddotStore(dataFolder: home)
            app.assistantLibrary = memory
            app.bindTaskSync(memory)
            return app.privateTodoNumber(item.id)
        }
        let pending = base.appendingPathComponent("dreaming/transaction-v1.json")
        try fm.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("pending".utf8).write(to: pending)
        precondition(bind() == nil && !fm.fileExists(atPath: file.path))
        try fm.removeItem(at: pending)
        precondition(bind() == 1)
        let backup = file.appendingPathExtension("backup")
        try fm.moveItem(at: file, to: backup)
        try fm.createSymbolicLink(at: file, withDestinationURL: backup)
        precondition(bind() == nil)
        try fm.removeItem(at: file)
        let corrupt = Data("{}".utf8)
        precondition(fm.createFile(atPath: file.path, contents: corrupt, attributes: [.posixPermissions: 0o600]))
        precondition(bind() == nil)
        let untouched = try Data(contentsOf: file)
        precondition(untouched == corrupt)
    }

    private static func archiveChecks(root: URL) throws {
        typealias Input = [String: Any]
        let folder = root.appendingPathComponent("memory")
        let app = OddotStore(dataFolder: root.appendingPathComponent("desktop"))
        let store = MemoryStore(folder: folder)
        let reader = MemoryTools(root: root, includePrivate: true, sources: [])
        let restricted = MemoryTools(root: root, includePrivate: false, sources: [])
        @discardableResult
        func send(_ tool: String, _ args: Input, dream: Bool = false, at: Date? = nil) throws -> Input {
            try AssistantEdits.apply(
                name: tool, args: args, app: app, memories: store, dreaming: dream, eventTime: at)
        }
        func read(_ name: String, _ args: Input, full: Bool = true) -> Input {
            (full ? reader : restricted).invoke(["name": name, "arguments": args])
        }
        func patch(_ row: MemoryRecord, _ fields: Input) -> Input {
            fields.merging(["id": row.id.uuidString, "expectedRevision": AssistantEdits.revision(row)]) { _, v in v }
        }
        func protect(_ tool: String, _ args: Input) throws {
            let old = store.allRecords
            let todos = app.desk.todos.map(AssistantEdits.revision)
            do {
                try send(tool, args, dream: true)
                preconditionFailure("Background change overwrote protected data")
            } catch AssistantEdits.Failure.protected {}
            precondition(old == store.allRecords && todos == app.desk.todos.map(AssistantEdits.revision))
        }
        let contact = MemoryRecord(title: "合成联系人", body: "", category: .people, contactKey: "fake-77")
        precondition(store.insertContacts([contact]))
        try send("memory_update", patch(contact, ["appendBody": "verified"]),dream:true)
        precondition(store.allRecords[0].body.contains("verified"))
        try send("memory_create", ["category": "projects", "title": "置顶", "pinned": true], dream: true)
        try send("memory_update", patch(store.allRecords[0], ["appendBody": "verified"]),dream:true)
        precondition(store.allRecords[0].pinned && store.allRecords[0].body.contains("verified"))
        try send("memory_create", ["category": "life", "title": "个人条目", "isPrivate": true], dream: true)
        try protect("memory_update", patch(store.allRecords[0], ["isPrivate": false]))
        let anchor = store.allRecords[0]
        try send(
            "memory_create",
            ["category": "knowledge", "title": "归档专有词", "body": "ARCHIVE_SECRET", "links": [anchor.id.uuidString]],
            dream: true)
        let archive = store.allRecords[0]
        let id = archive.id.uuidString
        try send("memory_update", patch(anchor, ["addLinks": [id]]), dream: true)
        let frozen = try send("memory_update", patch(archive, ["frozen": true]), dream: true)
        precondition(store.memoryIndex.activeCount == 3 && store.memoryIndex.frozenCount == 1)
        precondition(store.memoryIndex.managedCount == 4 && store.allRecords[0].frozenAt != nil)
        precondition(!store.save(archive) && !store.remove(archive.id))
        precondition(!store.records.contains { $0.id == archive.id || $0.links.contains(archive.id) })
        precondition(store.matching("归档专有词").isEmpty)
        precondition(!AssistantChannel.context(store.records).contains("ARCHIVE_SECRET"))
        precondition((read("memory_catalog", [:])["count"] as? Int) == 3)
        let stats = read("memory_catalog", ["includeFrozen": true])["index"] as? [String: Int]
        precondition(stats?["frozen"] == 1 && stats?["active"] == 3)
        precondition(read("memory_get", ["id": id])["error"] as? String == "not_found")
        precondition(
            read("memory_get", ["id": id, "includeFrozen": true], full: false)["error"] as? String
                == "invalid_arguments")
        precondition(read("memory_search", ["includeFrozen": 1])["error"] as? String == "invalid_arguments")
        for (tool, query) in [
            ("memory_search", ["query": "归档专有词"]), ("memory_related", ["id": anchor.id.uuidString]),
        ] {
            var args: Input = query
            precondition((read(tool, args)["items"] as? [Input])?.isEmpty == true)
            args["includeFrozen"] = true
            let match = (read(tool, args)["items"] as? [Input])?.first
            precondition(match?["id"] as? String == id && match?["frozen"] as? Bool == true)
        }
        let recalled = read("memory_get", ["id": id, "includeFrozen": true])
        precondition(recalled["revision"] as? String == frozen["revision"] as? String && recalled["frozenAt"] != nil)
        precondition(store.memoryIndex.frozenCount == 1)
        try protect("memory_update", patch(store.allRecords[0], ["appendBody": "后台不应召回"]))
        var draft = store.records.first { $0.id == anchor.id }!
        draft.body = "人工备注"
        precondition(store.save(draft))
        let original = store.allRecords[0]
        precondition(original.links == [archive.id] && original.dreamManaged == nil)
        try send("memory_update", patch(original, ["appendBody": "补充"]),dream:true)
        precondition(store.allRecords[0].body.contains("人工备注") && store.allRecords[0].body.contains("补充"))
        let visible = read("memory_get", ["id": anchor.id.uuidString])
        precondition((visible["links"] as? [String]) == [])
        try send(
            "memory_update",
            [
                "id": anchor.id.uuidString, "expectedRevision": visible["revision"]!, "links": [String](),
                "pinned": true,
            ])
        precondition(store.allRecords[0].links == [archive.id])
        try send("memory_update", patch(store.allRecords.first{$0.id==contact.id}!, ["frozen": true]))
        var clone = contact
        clone.id = UUID()
        precondition(store.insertContacts([clone]) && store.allRecords.count == 4)
        precondition(store.memoryIndex.frozenContactKeys == ["fake-77"])
        let restored = MemoryStore(folder: folder)
        precondition(restored.allRecords == store.allRecords && restored.records == store.records)
        precondition(restored.memoryIndex.frozenCount == 2)
        let edit = try send(
            "memory_update", ["id": id, "expectedRevision": recalled["revision"]!, "appendBody": "复核"])
        precondition(store.allRecords[0].isFrozen && store.allRecords[0].body.hasSuffix("复核"))
        do {
            try send("memory_update", ["id": id, "expectedRevision": recalled["revision"]!, "frozen": false])
            preconditionFailure("Stale unfreeze")
        } catch AssistantEdits.Failure.stale {}
        try send("memory_update", ["id": id, "expectedRevision": edit["revision"]!, "frozen": false])
        precondition(store.records[0].id == archive.id && store.records[0].dreamManaged == nil)
        precondition(store.records[0].related(in: store.records).map(\.id) == [anchor.id])
        precondition(store.remove(anchor.id) && !store.allRecords.contains { $0.links.contains(anchor.id) })
        precondition(MemoryStore(folder: folder).memoryIndex.frozenCount == 1)

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(900)
        let task = try send("todo_create", ["text": "稍后回复", "source": "起因"], dream: true, at: start)
        let done = try send(
            "todo_update", ["id": task["id"]!, "expectedRevision": task["revision"]!, "done": true, "source": "凭证"],
            dream: true, at: end)
        let row = app.desk.todos[0]
        precondition(row.created == start && row.finished == nil && row.proposedCompletion?.at == end && row.proofs?.map(\.date) == [start, end])
        precondition(row.dreamManaged == true)
        try send("todo_update", ["id": row.id.uuidString, "expectedRevision": done["revision"]!, "priority": true])
        precondition(app.desk.todos[0].dreamManaged == nil)
        try protect(
            "todo_update",
            ["id": row.id.uuidString, "expectedRevision": AssistantEdits.revision(app.desk.todos[0]), "done": false])
        try send("todo_create", ["text": "手工修改测试"], dream: true)
        var manual = app.desk.todos[0]
        manual.text += "，已核对"
        app.persist(manual)
        precondition(app.desk.todos[0].dreamManaged == nil)
        try protect(
            "todo_update",
            [
                "id": manual.id.uuidString, "expectedRevision": AssistantEdits.revision(app.desk.todos[0]),
                "done": true,
            ])
        print("Frozen memory passed: visibility, explicit recall, links, restart, event times and ownership.")
    }
}
