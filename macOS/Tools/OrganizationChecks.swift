import AppKit
import SwiftUI
import UserNotifications

// Offscreen tests use an isolated home, synthetic data and mock processes only.
@main @MainActor enum OrganizationChecks {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        app.run()
    }
    enum Check: Error { case failed(String) }
    static func check(_ ok: Bool, _ title: String) throws {
        guard ok else { throw Check.failed(title) }
        print("PASS", title)
        fflush(stdout)
    }
    static func wait(_ ms: Int = 140) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    static func capture(_ w: NSWindow, _ url: URL) throws {
        guard let v = w.contentView else { throw Check.failed("window") }
        v.layoutSubtreeIfNeeded()
        let box = v.bounds
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(box.width), pixelsHigh: Int(box.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
        rep.size = box.size
        w.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: box, to: rep) }
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
    static func run() async throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).resolvingSymlinksInPath()
        let home = folder.appendingPathComponent("desktop")
        let app = OddotStore(dataFolder: home)
        let memory = MemoryStore(folder: folder.appendingPathComponent("memory"))
        app.english = false
        app.assistantLibrary = memory
        app.account = WorkAccount(signedIn: true)
        app.homeAccess = .selected
        let cal = Calendar.current
        func time(_ h: Int, _ m: Int = 0, _ offset: Int = 0) -> Date {
            let d = cal.date(from: DateComponents(year: 2026, month: 5, day: 31, hour: h, minute: m))!
            return cal.date(byAdding: .day, value: offset, to: d)!
        }
        var now = time(10)
        OrbitChecks.checkRibbon()
        OrbitChecks.checkTargets()
        checkPeopleProjects()
        try linkedContext(in: folder.appendingPathComponent("linked-context"), at: now)
        try workDraft(in: folder.appendingPathComponent("todo-work"))
        try taskLinks(in: folder.appendingPathComponent("task-links"), at: now)
        let project = MemoryRecord(title: "桌面体验升级", body: "整理功能，完成体验评审和验收。", category: .projects, state: 1)
        func task(_ title: String, _ domain: String, _ state: Int, _ priority: Int, _ deadline: Date? = nil)
            -> MemoryRecord
        {
            MemoryRecord(
                title: title, body: "", category: .tasks, state: state, importance: priority, taskDomain: domain,
                deadline: deadline)
        }
        let first = task("确认发布范围", "work", 1, 2, time(14))
        let future = task("完成季度规划", "work", 2, 1, time(9, 0, 1))
        let closed = task("交付更新说明", "work", 4, 1)
        let personal = task("取回修好的相机", "life", 1, 1, time(18))
        let standalone = JournalTodo(text: "预约周末徒步", created: now, taskDomain: "life")
        try check(
            memory.save(project) && memory.save(first, assigning: .project(project.id))
                && memory.save(future, assigning: .project(project.id))
                && memory.save(closed, assigning: .project(project.id)) && memory.save(personal),
            "project and child creation")
        func sync() throws { try DreamTransaction.syncTasks(app: app, library: memory, at: now) }
        func row(_ id: UUID) -> MemoryRecord { memory.allRecords.first { $0.id == id }! }
        app.persist(standalone)
        try sync()
        try check(
            app.desk.todos.count == 3 && row(standalone.id).links.isEmpty
                && !app.desk.todos.contains { $0.id == future.id },
            "local sync, selected access, important, today, standalone, future")
        let saved = app.desk.taskPairs
        try sync()
        try check(
            app.desk.taskPairs == saved && row(project.id).related(in: memory.records).count == 3,
            "idempotent reload and reverse edges")
        var edit = app.desk.todos.first { $0.id == first.id }!
        edit.text = "确定发布范围"
        edit.finished = now
        edit.due = time(16)
        app.persist(edit)
        try sync()
        var reopened = row(first.id)
        try check(
            reopened.state == 4 && reopened.title == edit.text && reopened.taskDeadline == time(16)
                && reopened.links == [project.id], "edit and complete from to-do without unlinking project")
        reopened.state = 2
        reopened.title = "确认发布清单"
        reopened.deadline = time(15)
        try check(memory.save(reopened), "reopen task")
        try sync()
        try check(
            app.desk.todos.contains {
                $0.id == first.id && $0.finished == nil && $0.text == reopened.title && $0.due == time(15)
            }, "reopened task returns to to-dos")
        var later = row(personal.id)
        later.deadline = time(17, 0, 1)
        memory.save(later)
        try sync()
        try check(
            !app.desk.todos.contains { $0.id == personal.id },
            "moving a deadline out of today removes only its generated reminder")
        now = time(0, 1, 1)
        try sync()
        try check(app.desk.todos.count == 4, "new day promotes tasks without new edits")
        now = time(10)
        memory.save(personal)
        try sync()
        let temp = JournalTodo(text: "临时事项")
        app.persist(temp)
        try sync()
        app.discardTodo(temp)
        try sync()
        try check(!memory.records.contains { $0.id == temp.id }, "delete plain mirror")
        let loaded = OddotStore(dataFolder: home)
        try check(
            loaded.desk.taskPairs == app.desk.taskPairs && loaded.desk.todos.count == 3, "reopen with relationships")
        let sorted = app.desk.todos.sorted(by: TaskOrder.before)
        try check(
            sorted.map(\.id) == [first.id, personal.id, standalone.id]
                && TaskOrder.parse("2026-05-31 17:20") == time(17, 20), "priority, deadline and legacy date")
        app.navigate(.topic(.tasks))
        func render<V: View>(_ view: V, _ name: String, _ height: Int = 780, _ width: Int = 920) async throws {
            let box = NSRect(x: 0, y: 0, width: width, height: height)
            let w = NSWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(
                rootView: view.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity).background(
                    Color(nsColor: .windowBackgroundColor)
                ).environmentObject(app).environmentObject(memory).environment(\.locale, app.locale))
            w.setContentSize(box.size)
            try await wait(410)
            try capture(w, out.appendingPathComponent(name + ".png"))
            w.close()
        }
        try await render(MemoryView(), "tasks", 1110)
        try await render(SharingGuide(),"sharing-guide",625,535)
        try await render(SharedWorkspacePanel(work:WorkSession.shared),"sharing",644,876)
        try await render(DreamIntervalPicker().padding(20),"interval",122,440)
        try await render(TodoDesk(),"todos-unified",780,970)
        let sampleMoments = (0...5).map { DreamMoment(at:time(10+$0),title:String($0),detail:"moment-\($0)",refs:[],sources:[]) }
        var sampleHistory = DreamHistory()
        sampleHistory.entries = [DreamEntry(stage:.increment,start:time(9),end:time(16),moments:sampleMoments)]
        let newest = TimelineEvent.summaries(sampleHistory,day:time(10))
        try check(newest.prefix(4).map(\.title) == ["5","4","3","2"] && newest.last?.title=="0","overview and timeline newest first")
        let snapshot = DreamDaySummary(history:sampleHistory,day:time(10))
        try check(snapshot.digest == "moment-5","fallback digest uses the newest moment")
        try await render(MemoryDetail(initial: row(project.id), preview: false), "project", 710, 760)
        app.openChat()
        try check(app.mode == .chat && app.section == .oddot && app.chatID == nil, "new home chat")
        app.homeAccess = .full
        var history = DreamHistory()
        history.initialStart = time(0, 0, -30)
        history.nextDaily = time(0)
        history.cursor = now
        try history.save(home)
        var reports = 0
        var weeks = 0
        func runtime() -> DreamRuntime {
            let book = BriefingStore { _ in
                reports += 1
                return "日报 · 发布评审已完成。"
            }
            let engine = DreamingEngine(
                book: book, clock: { now }, sources: { [] }, replay: true, sourceRoot: folder,
                answer: { _ in #"{"edits":[]}"# })
            engine.weeklyAnswer = { prompt in
                weeks += 1
                try check(prompt.contains("日报 · 发布评审"), "weekly includes Sunday daily")
                return
                    "桌面版完成发布前评审，下一步是验证升级流程。\n\n## 本周成果\n- 完成界面评审\n- 交付更新说明\n\n## 未完成承诺与风险\n- 发布清单待确认\n\n## 下周优先事项\n- 完成升级流程验证"
            }
            return DreamRuntime(engine: engine)
        }
        func advance(_ date: Date, manual: Bool = false) async throws -> DreamHistory {
            now = date
            let runner = runtime()
            try await runner.advance(to: now, app: app, library: memory, manual: manual)
            return try DreamHistory.read(home)
        }
        let clicked = try await advance(time(10, 37), manual: true)
        try check(
            clicked.nextTrigger == time(12, 37) && clicked.cursor == time(10, 37),
            "immediate manual run and two hour reset")
        let early = try await advance(time(12))
        let due = try await advance(time(12, 37))
        try check(early.cursor == clicked.cursor && due.cursor == time(12, 37), "timer survives restart")
        _ = try await advance(time(21, 59))
        try check(reports == 0 && weeks == 0, "no early report")
        let finished = try await advance(time(22))
        try check(reports == 1 && weeks == 1, "Sunday at 22:00 daily and weekly")
        _ = try await advance(time(22, 10))
        let week = ReportWeek(sunday: time(0))
        try check(
            reports == 1 && weeks == 1 && ReportWeek.history(home: home) == [week],
            "restart without duplicate delivery")
        let older = ReportWeek(sunday: time(0, 0, -7))
        let priorKey = BriefingKey(.review,day:older.monday,home:home)
        try JSONEncoder().encode(BriefingPage(body:"上周一记录")).write(to:priorKey.url,options:.atomic)
        try await runtime().engine.makeWeek(
            older, app: app, history: finished, through: time(22), injected: { _ in "此前一周的成果。" })
        try check(ReportWeek.history(home: home) == [week, older], "historical archive newest first")
        app.offerReport(week, at: now)
        try check(app.weeklyPopup == week, "in-app weekly popup")
        app.showReport(week)
        try check(app.reportSelection == week && app.reportArchive && app.mode == .review, "popup opens correct week")
        app.offerReport(week, at: now)
        try check(app.weeklyPopup == nil, "acknowledged popup stays dismissed")
        try await render(WeeklyHistory(), "weekly", 590, 870)
        try await render(DreamDesk(), "dream", 820)
        let suite = "oddot.org." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var sent = [UNNotificationRequest]()
        let client = DreamNotifications.Client(
            install: { _ in }, access: { .allowed }, request: { false }, send: { sent.append($0) }, activate: {})
        func service() -> DreamNotifications { DreamNotifications(client: client, defaults: defaults, calendar: cal) }
        let alerts = service()
        alerts.attach(app: app)
        alerts.setDetails(false)
        func deliver(_ item: JournalTodo, _ date: Date, _ active: Bool) async throws -> DreamAttention {
            app.persist(item)
            let digest = DreamAttention.collect(at: date, created: [item.id], notes: [], todos: [item])!
            await alerts.notifyAttention(digest, app: app, now: date, lastInteraction: nil, activity: { _ in active })
            return digest
        }
        let important = JournalTodo(text: "重要事项", priority: true)
        _ = try await deliver(important, time(23), false)
        _ = try await deliver(standalone, time(9), true)
        try check(sent.isEmpty, "nighttime inactive and low importance stay quiet")
        let firstAlert = try await deliver(important, time(10), false)
        _ = try await deliver(important, time(11), true)
        try check(
            sent.count == 1 && !sent[0].content.body.contains(important.text), "daytime away delivery, deduplication and lock screen privacy"
        )
        _ = try await deliver(JournalTodo(text: "即将到期", due: time(12)), time(11), true)
        _ = try await deliver(JournalTodo(text: "第三条", priority: true), time(14), true)
        try check(sent.count == 3, "relaxed frequency allows subsequent alerts without four-hour freeze")
        let cold = service()
        cold.open(token: sent[0].identifier)
        cold.attach(app: app)
        try check(app.mode == .dream && app.dreamMessageID == firstAlert.id, "cold launch to matching digest")
        let input = app.chatInput
        let model = WorkOptions(model: "gemini-4-neon-high", effort: "high", tier: "")
        let config = ConversationConfiguration(.antigravity, model)
        input.catalogs[.antigravity] = [WorkModel(id: model.model, name: "Gemini 4 Neon (High)", normal: "high")]
        let log = ChatLog(
            entries: [
                Entry(user: true, text: "今天需要优先完成哪些事？", provider: "antigravity", model: model.model),
                Entry(user: false, text: "先确认发布清单，再预约周末徒步。", provider: "antigravity", model: model.model),
            ], configuration: config)
        app.desk.chats.insert(log, at: 0)
        app.openChat(log.id)
        input.pickEngine(.codex, editor: .constant(""))
        input.agent = .claude
        input.options = .standard(.claude)
        input.options.tier = "fast"
        input.choose(WorkModel(id: "test", name: "Test"))
        try check(
            input.agent == .antigravity && input.options == model && input.modelName == "Gemini 4 Neon (High)",
            "all selection paths locked after first message")
        try check(
            input.presentCommand("model") && input.panel == .models && input.configurationLocked,
            "slash command routes to read-only settings")
        input.panel = nil
        try await render(Conversation(), "locked", 500, 792)
        try await render(ConversationSettingsDetail(work: input, en: false), "details", 380, 490)
        app.openChat()
        input.pickEngine(.claude, editor: .constant(""))
        try check(!input.configurationLocked && input.agent == .claude, "unlock new chat")
        app.openChat(log.id)
        try check(input.configuration == config, "opening an existing conversation restores its settings")
        let read = OddotStore(dataFolder: home)
        read.openChat(log.id)
        try check(read.chatInput.configuration == config, "reload conversation after restart")
        let legacy = ChatLog(entries: [
            Entry(user: true, text: "A", provider: "codex", model: "old-model"),
            Entry(user: true, text: "B", provider: "antigravity", model: "b"),
        ])
        try check(
            legacy.boundConfiguration?.agent == .codex && legacy.boundConfiguration?.options.model == "old-model",
            "mixed legacy conversation retains original provider")
        let worker = WorkSession(defaults: defaults, execute: { _, _, _, _, _ in "ok" })
        worker.update(agent: .antigravity, directory: folder)
        worker.options = model
        try check(worker.submit("demo", english: false, attachments: []), "start synthetic Work conversation")
        for _ in 0..<30 where worker.active { try await wait(20) }
        worker.pickEngine(.claude, editor: .constant(""))
        worker.options = .standard(.codex)
        let restored = WorkSession(defaults: defaults)
        try restored.resumeUpdate(worker.updateSnapshot())
        try check(worker.configuration == config && restored.configuration == config, "Work lock and update restore")
        worker.reset()
        try check(!worker.configurationLocked, "Work reset releases lock")
        let events = [
            DreamEvidence(ref: "1", source: "browser", date: time(8), title: "", text: "", mine: true),
            DreamEvidence(ref: "2", source: "claude", date: time(10), title: "", text: "", mine: false),
        ]
        try check(
            DreamActivity.lastInteraction(events, at: time(10)) == nil, "stale visits and agent-only activity ignored"
        )
        try check(
            DreamActivity.lastInteraction(
                events + [
                    DreamEvidence(ref: "3", source: "orca", date: time(9, 51), title: "", text: "", mine: true)
                ], at: time(10)) == time(9, 51), "recent agent input")
        let hidden = MemoryRecord(
            title: "本地私密提醒", body: "", category: .tasks, isPrivate: true, importance: 2, taskDomain: "life")
        memory.save(hidden)
        try sync()
        var privateItem = TaskSync.visible(memory.records, app.desk, at: now, finished: false).first {
            $0.privateTaskID == hidden.id
        }!
        privateItem.finished = now
        app.persist(privateItem)
        try check(
            row(hidden.id).state == 4 && !app.desk.todos.contains { $0.id == hidden.id },
            "private reminders stay out of public storage")
        _ = try AssistantEdits.apply(
            name: "memory_create",
            args: ["category": "tasks", "title": "整理材料", "due": "2026-05-31", "taskDomain": "work"], app: app,
            memories: memory)
        _ = try AssistantEdits.apply(
            name: "todo_create", args: ["text": "修剪花草", "taskDomain": "life", "priority": true], app: app,
            memories: memory)
        try sync()
        try check(
            app.desk.todos.contains { $0.text == "整理材料" && $0.due == time(0, 0, 1).addingTimeInterval(-1) }
                && memory.records.contains { $0.title == "修剪花草" && $0.taskDomain == "life" && $0.importance == 2 },
            "AI tools preserve due date, domain and priority in both directions")
        let simulated = OddotStore(dataFolder: folder.appendingPathComponent("other/desktop"))
        let local = MemoryStore(folder: folder.appendingPathComponent("other/memory"))
        simulated.assistantLibrary = local
        simulated.bindTaskSync(local)
        simulated.persist(JournalTodo(text: "自动映射"))
        try await wait()
        try check(
            local.records.count == 1 && simulated.desk.taskPairs?.count == 1, "observable to-do change reaches tasks")
        var auto = local.records.first!
        auto.state = 4
        local.save(auto)
        try await wait()
        try check(simulated.desk.todos.first?.finished != nil, "observable task change reaches to-dos")
        do {
        var opened = simulated.desk.todos[0]
        opened.finished = nil
        simulated.persist(opened)
        simulated.syncTasks(at:now)
        try check(local.records[0].state < 4,"reopen reverses the task checkmark")
        let task = local.records[0]
        let request:[String:Any] = ["id":task.id.uuidString,"expectedRevision":AssistantEdits.revision(task),"state":4]
        let receipt = try AssistantEdits.apply(name:"memory_update",args:request,app:simulated,memories:local)
        let suggested = simulated.desk.todos[0]
        try check(receipt["completion"] as? String == "pending_user_confirmation" && suggested.proposedCompletion != nil &&
                  suggested.finished == nil && local.records[0].state < 4,"agent cannot bypass confirmation through task API")
        simulated.resolveCompletion(suggested,completed:true)
        try check(local.records[0].state == 4 && simulated.desk.todos[0].finished != nil,"confirmed completion updates linked task immediately")
        var first = JournalTodo(text:"核实地点")
        first.dreamManaged = true
        var second = JournalTodo(text:"确认集合地点")
        second.plan = TodoPlan(action:"问组织方在哪儿集合。",importance:2,progress:50,sameAs:first.id)
        var sample = PersonalDesk()
        sample.todos = [first,second]
        var sampleRows = [MemoryRecord]()
        _ = TaskSync.reconcile(&sampleRows,&sample,at:now)
        try check(TaskSync.visible(sampleRows,sample,at:now,finished:false).count == 1 &&
                  TaskSync.taskRows(sampleRows,desk:sample,highlight:nil).count == 1,"same action appears once on both screens")
        sample.todos[0].finished = now
        _ = TaskSync.reconcile(&sampleRows,&sample,at:now)
        try check(sampleRows.allSatisfy{$0.state == 4} && sample.todos.allSatisfy{$0.finished != nil},"grouped task closure propagates")
        }
        let another = ChatLog(entries: [Entry(user: true, text: "整理一下日程")])
        app.desk.chats.insert(another, at: 0)
        app.togglePin(log.id)
        app.renameChat(log.id, to: "  周末工作安排  ")
        try check(app.recentChats.first?.title == "周末工作安排" && app.recentChats.first?.pinned == true, "pin and rename")
        app.draft = "待补充"
        app.archiveChat(log.id, true)
        try check(
            app.chatID == nil && !app.recentChats.contains { $0.id == log.id } && app.archivedChats.count == 1,
            "archive removes active chat from recent list")
        let loadedArchive = OddotStore(dataFolder: home)
        try check(loadedArchive.archivedChats.first?.title == "周末工作安排", "archive survives relaunch")
        app.archiveChat(log.id, false)
        app.openChat(log.id)
        try check(app.chatInput.configuration == config && app.draft == "待补充", "unarchive restores draft and model")
        app.togglePin(log.id)
        try await render(ChatLibraryView(delete: .constant(nil)), "chats", 250, 282)
        try await render(OddotActivityCard(), "self", 140, 680)
        let memoryChat = [Entry(user: true, text: "查一下今天的修改"), Entry(user: false, text: "已为你整理修改记录。")]
        try JSONEncoder().encode(["full": memoryChat]).write(to: home.appendingPathComponent("memory-chat-v1.json"))
        try await render(OddotActivityHistory(), "history", 570, 700)
        let interval = Date().addingTimeInterval(-1800)..<Date().addingTimeInterval(1)
        let eventsHere = try OddotActivityConnector.read(
            root: folder, start: interval.lowerBound, end: interval.upperBound)
        try check(
            eventsHere.contains { $0.text == "查一下今天的修改" && $0.mine == true }
                && eventsHere.contains { $0.mine == false && $0.text.contains("先确认发布清单") },
            "read questions and public replies with separate attribution")
        try check(
            eventsHere.contains { $0.title.contains("归档对话") } && eventsHere.filter { $0.text == "整理一下日程" }.count == 1,
            "chat actions tracked without duplicating turns")
        let edits = try OddotActivityConnector.read(
            root: folder.appendingPathComponent("other"), start: interval.lowerBound, end: interval.upperBound)
        try check(
            edits.contains { $0.title.contains("修改任务") && $0.text.contains("状态") }
                && !edits.contains { $0.title.contains("新增任务") }, "manual task edit logged, sync mirror omitted")
        let found = try await DreamingEngine.evidence(
            ["day": DreamHistory.stamp(Date()), "query": "查一下今天的修改"], app: app, selection: [])
        try check(
            (found["items"] as? [[String: Any]])?.count == 1,
            "full-access assistant recalls Oddot records without any external source")
        app.removeChat(log.id)
        let afterDelete = try OddotActivityConnector.read(
            root: folder, start: interval.lowerBound, end: interval.upperBound)
        try check(
            !afterDelete.contains { $0.text.contains("先确认发布清单") || $0.text.contains("周末工作安排") },
            "deleted chat content not retained in index")
        print("PASS organization")
    }
}

// Task link checks use separate stores so each restart reads the actual synchronized files.
extension OrganizationChecks {
    static func linkedContext(in folder: URL, at now: Date) throws {
        let app = OddotStore(dataFolder: folder.appendingPathComponent("desktop"))
        let person = MemoryRecord(title: "Dana", body: "Private notes", category: .people)
        let first = MemoryRecord(title: "Exhibition", body: "", category: .projects)
        let second = MemoryRecord(title: "Book", body: "", category: .projects, links: [person.id])
        let task = MemoryRecord(title: "Review the proof", body: "Other notes", category: .tasks,
                                links: [first.id, person.id], importance: 2, deadline: now)
        let rows = [first, second, person, task]
        let raw = JournalTodo(text: "Dana 明天看 Exhibition，订好 Bookcase。")
        let plain = TodoInspectionIndex(desk: app.desk, records: rows).inspect(raw)
        try check(plain.mentions.map(\.id) == [.record(person.id), .record(first.id)] &&
                  !plain.hasLinks && plain.workText(english: true, options: TodoWorkOptions(links: true), at: now) ==
                    plain.workText(english: true, options: TodoWorkOptions(), at: now),
                  "local name highlights respect word boundaries and never add guessed links to Work")
        var duplicate = person
        duplicate.id = UUID()
        var archived = first
        archived.frozenAt = now
        let ambiguous = TodoInspectionIndex(desk: app.desk, records: [person, duplicate, archived]).inspect(raw)
        try check(ambiguous.mentions.isEmpty, "skip ambiguous names and frozen records")
        let index = PeopleProjectIndex(rows, query: "", english: true)
        let comparison = index.comparison([first.id, second.id])
        try check(comparison.regions[[0, 1]]?.map(\.id) == [person.id],
                  "person shared through direct and task links")
        let group = UUID()
        let item = JournalTodo(text: task.title, due: now, actionGroup: group)
        let sibling = JournalTodo(text: "Proof", actionGroup: group)
        let done = JournalTodo(text: "Review the previous proof", finished: now, actionGroup: group)
        app.desk.todos = [item, sibling, done]
        app.desk.taskPairs = [TaskPair(task, todo: item.id, fromTodo: true)]
        app.inspectTodo(sibling.id)
        try check(app.todoInspectionID == item.id && app.editTodo == nil && app.mode == .tasks,
                  "a grouped search result opens the visible action in the correct list")
        let action = TaskSync.visible(rows, app.desk, at: now, finished: false)[0]
        let inspection = TodoInspectionIndex(desk: app.desk, records: rows).inspect(action)
        let options = TodoWorkOptions(links: true)
        let text = inspection.workText(english: true, options: options, at: now) ?? ""
        try check(text.contains(person.title) && text.contains(first.title) && !text.contains(second.title) &&
                  !text.contains(person.body) && !text.contains(task.body),
                  "the Work draft includes only the selected task's direct context")
        var hidden = task
        hidden.isPrivate = true
        let updated = [first, second, person, hidden]
        try check(PeopleProjectIndex(updated, query: "", english: true)
                    .comparison([first.id, second.id]).regions[[0, 1]] == nil &&
                  !TodoInspection.validates(text, item: action, desk: app.desk, records: updated,
                                            english: true, options: options, at: now),
                  "a privacy change removes the project intersection and invalidates an open preview")
    }

    static func workDraft(in folder: URL) throws {
        let app = OddotStore(dataFolder: folder.appendingPathComponent("desktop"))
        let tabs = WorkTabs.shared
        let original = (tabs.other, tabs.selected)
        defer { tabs.other = original.0; tabs.selected = original.1 }
        let existing = WorkSession()
        existing.surface = .cli
        existing.toolsEnabled = false
        existing.draft = "Old text"
        let attachment = folder.appendingPathComponent("unrelated.txt")
        existing.attach([attachment])
        tabs.other = [existing]
        tabs.selected = existing.tab
        app.workDraft = "Main draft"
        let preview = "Check the print run\nDue Friday · City Fragments"
        try check(!app.stageTodoInWork("  \n") && tabs.current === existing && app.section == .oddot,
                  "empty Work preview leaves the active tab alone")
        try check(app.stageTodoInWork(preview) && app.section == .work, "open reviewed to-do in Work")
        let draft = tabs.current
        try check(draft !== existing && draft !== WorkSession.shared && draft.draft == preview &&
                  draft.surface == .chat && draft.folder == app.projectRoot && draft.remoteServerID == nil &&
                  draft.memoryScope.mode == .off && !draft.toolsEnabled && draft.files.isEmpty &&
                  draft.lines.isEmpty && draft.links.isEmpty && !draft.active && draft.launches.isEmpty &&
                  existing.draft == "Old text" && existing.files == [attachment] && app.workDraft == "Main draft",
                  "exact unsent local preview, no inherited attachments, history, peers or memory")
        app.section = .oddot
        while tabs.other.count < 24 { tabs.other.append(WorkSession()) }
        try check(!app.stageTodoInWork(preview) && tabs.other.count == 24 && tabs.current === draft &&
                  app.section == .oddot && app.notify != nil, "tab limit keeps the preview and all drafts intact")
    }

    static func taskLinks(in folder: URL, at now: Date) throws {
        func stores(_ name: String) -> (OddotStore, MemoryStore) {
            let root = folder.appendingPathComponent(name)
            let app = OddotStore(dataFolder: root.appendingPathComponent("desktop"))
            let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
            app.assistantLibrary = memory
            return (app, memory)
        }
        let task = MemoryRecord(title: "提交季度预算", body: "", category: .tasks, source: "原始来源",
                                state: 2, importance: 1, taskDomain: "work", deadline: now.addingTimeInterval(86400))
        let (app, memory) = stores("delete")
        try check(memory.save(task), "create an independent task")
        let reminder = JournalTodo(text: task.title)
        app.persist(reminder)
        try DreamTransaction.syncTasks(app: app, library: memory, at: now)
        let (loaded, library) = stores("delete")
        try DreamTransaction.syncTasks(app: loaded, library: library, at: now)
        try check(loaded.desk.taskPairs?.first?.task == task.id && loaded.desk.todos.first?.id == reminder.id,
                  "a matched manual reminder survives restart even when the task is not due")
        loaded.discardTodo(reminder)
        try DreamTransaction.syncTasks(app: loaded, library: library, at: now)
        let (again, saved) = stores("delete")
        try check(again.desk.todos.isEmpty && again.desk.taskPairs?.first?.muted == true &&
                  saved.allRecords.first?.id == task.id && saved.allRecords.first?.state == 2 &&
                  saved.allRecords.first?.source == task.source && saved.allRecords.first?.deadline == task.deadline,
                  "deleting the reminder preserves the independent task and its metadata on disk")

        // Legacy pairs predate the optional createdTask field.
        let mirror = JournalTodo(text: "临时事项")
        var rows = [task, TaskSync.mirror(mirror, id: mirror.id)]
        var desk = PersonalDesk()
        desk.taskPairs = try zip(rows, [reminder, mirror]).map { row, item in
            let data = try JSONEncoder().encode(TaskPair(row, todo: item.id, fromTodo: true))
            var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            old["createdTask"] = nil
            return try JSONDecoder().decode(TaskPair.self, from: JSONSerialization.data(withJSONObject: old))
        }
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(rows == [task], "legacy deletion only removes the identifiable blank mirror")

        let unrelated = MemoryRecord(id: mirror.id, title: "已有笔记", body: "", category: .knowledge)
        rows = [unrelated]
        desk = PersonalDesk(todos: [mirror])
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(rows.count == 2 && !TaskSync.reconcile(&rows, &desk, at: now),
                  "a new mirror with a different ID has a stable binding")
        desk.todos = []
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(rows == [unrelated], "only the generated mirror is deleted after an ID collision")

        rows = [task]
        rows[0].importance = 2
        desk = PersonalDesk()
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        desk.todos[0].finished = now
        desk.todos[0].priority = false
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        desk.todos[0].finished = nil
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(desk.todos.first?.id == task.id, "reopening keeps a reminder even after lowering priority")
        desk.todos = []
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(rows.first?.id == task.id, "a reopened reminder does not own the underlying task")

        for shared in [false, true] {
            var a = MemoryRecord(title: "提交预算表", body: "甲", category: .tasks, state: 1, importance: 2)
            let b = MemoryRecord(title: a.title, body: "乙", category: .tasks, state: 1, importance: 2)
            let project = MemoryRecord(title: "项目", body: "", category: .projects, links: [b.id])
            let other = MemoryRecord(title: "其他项目", body: "", category: .projects, links: [a.id])
            if shared { a.links = [project.id] }
            rows = [a, b]
            desk = PersonalDesk()
            _ = TaskSync.reconcile(&rows, &desk, at: now)
            rows += shared ? [project] : [project, other]
            _ = TaskSync.reconcile(&rows, &desk, at: now)
            try check(TaskSync.visible(rows, desk, at: now, finished: false).count == (shared ? 1 : 2),
                      "existing groups respect links from either side, shared project: \(shared)")
            desk.todos[0].finished = now
            _ = TaskSync.reconcile(&rows, &desk, at: now)
            try check(rows.filter { $0.state == 4 }.count == (shared ? 2 : 1),
                      "completion stays within a project, shared project: \(shared)")
        }

        var planned = JournalTodo(text: "提交预算。")
        planned.plan = TodoPlan(action: "发送预算表", importance: 1, progress: 80, sameAs: nil)
        planned.suggestCompletion(at: now, reason: "已交付", evidence: ["记录"], sources: ["oddot"])
        var related = JournalTodo(text: "转交预算单")
        related.plan = TodoPlan(action: "转交预算", importance: 1, progress: 80, sameAs: planned.id)
        rows = [MemoryRecord(title: "提交预算", body: "", category: .tasks, state: 1)]
        desk = PersonalDesk(todos: [planned, related])
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(rows.count == 2 && desk.todos[0].plan == planned.plan &&
                  desk.todos[0].proposedCompletion != nil && desk.todos[1].plan?.sameAs == planned.id,
                  "matching a title with different punctuation preserves planning and pending completion")

        let promoted = MemoryRecord(title: "提交报告", body: "", category: .tasks, state: 1, importance: 2)
        rows = [promoted]
        desk = PersonalDesk()
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        var report = JournalTodo(text: "发送报告")
        report.plan = TodoPlan(action: "发送报告", importance: 1, progress: 50, sameAs: promoted.id)
        desk.todos.append(report)
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(TaskSync.actionRows(desk.todos).count == 1, "plan can refer to a generated reminder")
        rows[0].importance = 1
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(desk.todos.map(\.id) == [report.id] && desk.todos[0].plan?.sameAs == nil,
                  "a removed reminder leaves no incoming plan reference")
        rows[0].title = "缴纳电费"
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        rows[0].importance = 2
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(TaskSync.actionRows(desk.todos).count == 2, "a returning task does not inherit the old group")
        desk.todos[0].finished = now
        _ = TaskSync.reconcile(&rows, &desk, at: now)
        try check(rows.filter { $0.state == 4 }.map(\.id) == [report.id], "only the original action completes")

        for (editTask, dueOnly) in [(false, false), (true, false), (false, true), (true, true)] {
            let name = (editTask ? "task" : "todo") + (dueOnly ? "-due" : "-rename")
            let (app, memory) = stores(name)
            var target = JournalTodo(text: "核实明天的集合地点")
            target.plan = TodoPlan(action: "确认明天在哪儿集合。", importance: 2, progress: 50, sameAs: nil)
            var peer = JournalTodo(text: "确认集合地点")
            peer.plan = TodoPlan(action: "问组织方在哪儿集合。", importance: 2, progress: 50, sameAs: target.id)
            app.persist(target)
            app.persist(peer)
            try DreamTransaction.syncTasks(app: app, library: memory, at: now)
            try check(TaskSync.actionRows(app.desk.todos).count == 1, "explicit same action is grouped")
            func edit(title: String, due: Date?) throws {
                if editTask {
                    var row = memory.records.first { $0.id == target.id }!
                    row.title = title
                    row.deadline = due
                    try check(memory.save(row), "edit the referenced task: \(name)")
                } else {
                    var item = app.desk.todos.first { $0.id == target.id }!
                    item.text = title
                    item.due = due
                    app.persist(item)
                }
            }
            let punctuated = target.text + "。"
            try edit(title: punctuated, due: nil)
            try DreamTransaction.syncTasks(app: app, library: memory, at: now)
            try check(TaskSync.actionRows(app.desk.todos).count == 1, "punctuation preserves the same action: \(name)")
            let title = dueOnly ? punctuated : "缴纳电费"
            let deadline = dueOnly ? now.addingTimeInterval(86400) : nil
            try edit(title: title, due: deadline)
            let (loaded, library) = stores(name)
            try DreamTransaction.syncTasks(app: loaded, library: library, at: now)
            var checkmark = loaded.desk.todos.first { $0.id == peer.id }!
            try check(TaskSync.actionRows(loaded.desk.todos).count == 2 && checkmark.plan?.sameAs == nil &&
                      checkmark.displayAction == peer.displayAction, "edit removes only the stale reference: \(name)")
            checkmark.finished = now
            loaded.persist(checkmark)
            try DreamTransaction.syncTasks(app: loaded, library: library, at: now)
            let (_, saved) = stores(name)
            try check(saved.records.filter { $0.state == 4 }.map(\.id) == [peer.id] &&
                      saved.records.contains { $0.id == target.id && $0.title == title && $0.deadline == deadline && $0.state == 1 },
                      "checking the original action leaves the edited task open: \(name)")
        }

        let (group, tasks) = stores("split")
        func sync() throws { try DreamTransaction.syncTasks(app: group, library: tasks, at: now) }
        for i in 1...3 {
            let id = UUID(uuidString: "00000000-0000-4000-8000-00000000000\(i)")!
            try check(tasks.save(MemoryRecord(id: id, title: "核对地点", body: "", category: .tasks,
                                              state: 1, importance: 2)), "create group member \(i)")
            try sync()
        }
        var leaving = group.desk.todos.first { $0.actionGroup == $0.id }!
        leaving.text = "缴纳电费并索取收据"
        group.persist(leaving)
        try sync()
        let (split, remaining) = stores("split")
        try check(TaskSync.visible(remaining.records, split.desk, at: now, finished: false).count == 2 &&
                  TaskSync.taskRows(remaining.records, desk: split.desk, highlight: nil).count == 2,
                  "both lists show the remaining group and its former representative after restart")
        try check(tasks.save(MemoryRecord(title: leaving.text, body: "", category: .tasks, state: 1, importance: 2)),
                  "create another task for the new action")
        try sync()
        var member = group.desk.todos.first { $0.id == leaving.id }!
        member.finished = now
        group.persist(member)
        try sync()
        try check(tasks.records.filter { $0.state == 4 }.map(\.title) == [leaving.text, leaving.text],
                  "the former representative can join a new group without closing its old group")
    }
}
