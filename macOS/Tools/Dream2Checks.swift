import AppKit
import Foundation
import SQLite3

#if !JARVIS_ASSISTANT_FIXTURE || !JARVIS_MEMORY_TEST
#error("Run check-dream2.sh with the isolated mock CLI")
#endif

@main @MainActor enum Dream2Checks {
    typealias Object = [String: Any]
    static let now = Date(timeIntervalSince1970: 1_700_000_000)
    struct Failure: Error { let check: String }
    static func expect(_ ok: Bool, _ check: String) throws {
        if !ok { throw Failure(check: check) }
    }

    static func main() async {
        DreamHarness.runIfRequested()
        do {
            if CommandLine.arguments.dropFirst().first == "--frozen" { try FrozenReadback.run(); return }
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("Dream2Checks-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            try expect(WorkBridge.resolve("codex")?.hasSuffix("/mock-assistant") == true, "fixture CLI required")
            try relatedMemories()
            try taskPairLookups()
            try archiveSuggestions()
            try await localOrganizing(root)
            try deadlines(root)
            try progressLabels()
            try schedule()
            try await deferredPeriodEnd(root)
            try deltaTools()
            try deltaOverviewGroups()
            try await materialFormats(root)
            try await materialDelivery(root)
            try await materialCorrection(root)
            try await materialLifecycle(root)
            try await materialBoundaries(root)
            try await materialChallenges(root)
            try coverage()
            try inspection()
            try await edits(root)
            try await unrestrictedReductions(root)
            try await backgroundPartialUnavailable(root)
            try await coalesceAndCrossDay(root)
            try await notifications(root)
            try manifest(root)
            try await tickets(root)
            try flowRouting(root)
            try projectClassification(root)
            print("PASS Dreaming 2.0 offline regression suite")
        } catch {
            print("FAIL Dreaming 2.0", error)
            exit(1)
        }
    }

    static func relatedMemories() throws {
        var source = MemoryRecord(title: "Task", body: "", category: .tasks)
        let incoming = MemoryRecord(title: "Incoming", body: "", category: .projects, links: [source.id])
        let outgoing = MemoryRecord(title: "Outgoing", body: "", category: .projects)
        let unrelated = MemoryRecord(title: "Other", body: "", category: .projects)
        let projects = [incoming, unrelated, outgoing]
        try expect(source.related(in: projects) == [incoming], "reverse link with no outgoing links")
        source.links = [outgoing.id, UUID(), outgoing.id, incoming.id]
        try expect(source.related(in: projects) == [incoming, outgoing], "preserve scope and order across duplicate links")
        try expect(source.related(in: []).isEmpty, "no visible candidates")
    }

    static func taskPairLookups() throws {
        let muted = MemoryRecord(title: "Muted", body: "", category: .tasks)
        let done = MemoryRecord(title: "Completed", body: "", category: .tasks, state: 4)
        let other = MemoryRecord(title: "Other", body: "", category: .tasks)
        var todo = JournalTodo(text: "Shared")
        let second = JournalTodo(text: "Second")
        let pairs = [
            TaskPair(muted, todo: todo.id, fromTodo: false, muted: true),
            TaskPair(done, todo: todo.id, fromTodo: false),
            TaskPair(other, todo: todo.id, fromTodo: false),
            TaskPair(done, todo: second.id, fromTodo: false),
        ]
        let index = DreamTaskPairIndex(pairs)
        try expect(index.pairedTaskIDs == [muted.id, done.id, other.id], "keep even muted tasks")
        try expect(index.taskID(for: todo) == done.id, "first unmuted pair includes completed tasks")
        todo.privateTaskID = UUID()
        try expect(index.taskID(for: todo) == todo.privateTaskID, "private task takes precedence")
        let direct = JournalTodo(id: done.id, text: "Direct")
        for todos in [["t1": todo, "t2": second], ["t1": todo, "t2": second, "t3": direct]] {
            let origins = index.origins(in: todos)
            for row in [muted, done, other] {
                let paired = pairs.first { $0.task == row.id && $0.muted != true }?.todo
                let expected = todos.first { $0.value.id == paired || $0.value.id == row.id }?.key
                try expect(origins[row.id] == expected, "first matching todo in catalog order")
            }
        }
    }

    static func archiveSuggestions() throws {
        let proposal = TodoCompletionProposal(signature: "review", at: now, reason: "Delivered", sources: [])
        var desk = PersonalDesk()
        var task = MemoryRecord(title: "Follow up", body: "", category: .tasks, isPrivate: true, state: 3)
        let direct = MemoryRecord(title: "Direct", body: "", category: .projects, state: 2,
                                  links: [task.id], finishProposal: proposal)
        let reverse = MemoryRecord(title: "Reverse", body: "", category: .projects, finishProposal: proposal)
        let independent = MemoryRecord(title: "Independent", body: "", category: .projects, finishProposal: proposal)
        var rows = [direct, reverse, independent]
        let shown = ArchiveSuggestion.pending(rows, desk)
        try expect(shown.count == 3, "projects initially eligible")

        // A private task linked after opening the sheet blocks both projects on revalidation.
        task.links = [reverse.id]
        rows.append(task)
        do {
            try ArchiveSuggestion.resolve(shown, complete: true, rows: &rows, desk: &desk, at: now)
            throw Failure(check: "stale project suggestion accepted")
        } catch DreamTransaction.Failure.conflict {}
        try expect(ArchiveSuggestion.pending(rows, desk).map(\.id) == [.project(independent.id)], "both link directions")
        var stale = rows
        try expect(TaskSync.clearObsoleteSuggestions(&stale) &&
            stale.filter { $0.finishProposal != nil }.map(\.id) == [independent.id], "same rule when clearing proposals")

        // The undo view has the original edges. A project merge can put the
        // project-to-task edge on a different card in the committed graph.
        var undoView = [direct, reverse, independent]
        undoView[0].links = []
        try expect(TaskSync.clearObsoleteSuggestions(&undoView, openWorkIn: rows) &&
            undoView.filter { $0.finishProposal != nil }.map(\.id) == [independent.id] &&
            undoView.allSatisfy { $0.links.isEmpty }, "final graph invalidates both directions without copying links")

        rows[3].frozenAt = now
        try expect(ArchiveSuggestion.pending(rows, desk) == shown && !TaskSync.clearObsoleteSuggestions(&rows),
                   "frozen tasks do not block projects")
        rows[3].frozenAt = nil
        rows[3].state = 4
        try expect(ArchiveSuggestion.pending(rows, desk) == shown && !TaskSync.clearObsoleteSuggestions(&rows),
                   "completed tasks do not block projects")
    }

    static func projectClassification(_ root: URL) throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("types/desktop"))
        let folder = root.appendingPathComponent("types/memory")
        let memory = MemoryStore(folder: folder)
        let legacy = MemoryRecord(title: "Investment club", body: "Book review", category: .projects, state: 1)
        let decoded = try JSONDecoder().decode(MemoryRecord.self, from: JSONEncoder().encode(legacy))
        let investments = TopicRefinement(projectType: .investment)
        let other = TopicRefinement(projectType: .unclassified)
        try expect(other.matches(decoded) && !investments.matches(decoded), "no classification by keyword")
        try expect(investments.applying(to: decoded).state == 1, "type independent of progress")
        let args: Object = ["category": "projects", "title": "Orion", "body": "Invested in Orion", "projectType": "investment"]
        try AssistantEdits.validateCreation(name: "memory_create", args: args)
        for invalid in [["category": "knowledge"], ["projectType": "unknown"]] {
            let malformed = args.merging(invalid) { _, new in new }
            try expect((try? AssistantEdits.validateCreation(name: "memory_create", args: malformed)) == nil, "invalid type")
        }
        _ = try AssistantEdits.apply(name: "memory_create", args: args, app: app, memories: memory, dreaming: true)
        guard var row = memory.records.first else { throw Failure(check: "missing project") }
        try expect(investments.matches(row) && !other.matches(row), "structured investment type")
        row.selectProjectType(.unclassified)
        memory.save(row)
        let reopened = MemoryStore(folder: folder)
        guard let saved = reopened.records.first else { throw Failure(check: "missing saved project") }
        _ = try AssistantEdits.apply(name: "memory_update", args: [
            "id": saved.id.uuidString, "expectedRevision": AssistantEdits.revision(saved),
            "projectType": "investment", "appendBody": "New evidence"
        ], app: app, memories: reopened, dreaming: true)
        try expect(reopened.records.first.map {
            other.matches($0) && $0.projectTypeManual == true && $0.body.contains("New evidence")
        } == true, "manual correction survives reload and Dreaming update")
        print("PASS project filters, legacy records, structured types and manual precedence")
    }

    static func flowRouting(_ root: URL) throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("flow/desktop"))
        let memory = MemoryStore(folder: root.appendingPathComponent("flow/memory"))
        app.assistantLibrary = memory
        let person = MemoryRecord(title: "Lookup", body: "Notes", category: .people)
        memory.save(person)
        app.draft = "draft"
        app.searchDestination = .memory(person.id)
        app.finishSearch()
        try expect(app.searchMemoryID == person.id && app.memoryCategory == .people && app.draft == "draft", "memory search navigation")
        app.section = .jarvis
        var hidden = person
        hidden.isPrivate = true
        memory.save(hidden)
        app.searchDestination = .memory(person.id)
        app.finishSearch()
        try expect(app.section == .jarvis && app.searchMemoryID == nil, "private memory not opened")
        for agent in WorkAgent.allCases {
            let ids = Set(ChatCommand.palette(home: true, agent: agent).map(\.id))
            try expect(ids.isDisjoint(with: ["work", "agents", "board"]), "no Work command")
        }
        let names = AssistantChannel.definitions.compactMap { $0["name"] as? String }
        try expect(!names.contains { $0.hasPrefix("work_") } && names.contains("dream_status"), "no Work tools")
        app.draft = "/work keep private"
        app.send(records: [])
        try expect(app.pending == nil && app.draft == "/work keep private" && app.chatInput.error != nil, "retired command stays local")
        print("PASS search routing, privacy and retired Work commands and tools")
    }

    static func localOrganizing(_ root: URL) async throws {
        let base = root.appendingPathComponent("on-device")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let folder = base.appendingPathComponent("memory")
        let store = MemoryStore(folder: folder)
        var clock = Date()
        var calls = 0
        let runtime = DreamRuntime(engine: DreamingEngine(clock: { clock }, sources: { [] }, replay: true,
            sourceRoot: base, answer: { _ in
                calls += 1
                return #"{"summary":"Obsidian","edits":[]}"#
            }))
        guard let category = store.createProjectCategory(name: "Obsidian", keywords: ["wrong"]) else {
            throw Failure(check: "category creation")
        }
        let project = MemoryRecord(title: "Pinecone", body: "Telescope", category: .projects, state: 2)
        var locked = MemoryRecord(title: "Locked", body: "Telescope", category: .projects, state: 3)
        locked.selectProjectCategory(ProjectCategory.unclassifiedID)
        try expect(store.save(project) && store.save(locked), "local work queued")
        guard let edited = store.createProjectCategory(name: "Sky", keywords: [" Telescope ", "telescope"], editing: category) else {
            throw Failure(check: "edit rules")
        }
        try expect(edited.id == category.id && edited.keywords == ["Telescope"] && edited.createdAt == category.createdAt &&
            store.createProjectCategory(name: "Old", keywords: [], editing: category) == nil, "stable rules and stale edit rejected")
        let repair = PendingMemoryChange(title: "Await confirmation", actionKind: .repairNeeded, sourceRef: "test")
        store.enqueuePendingChange(repair)
        try expect(runtime.setInterval(0, app: app), "set manual only")
        clock = clock.addingTimeInterval(86400)
        runtime.tick(app: app, memories: store)
        try expect((try DreamHistory.read(app.home)).manualOnly == true && runtime.nextTrigger == nil &&
            !runtime.canStart(at: clock, manual: false) && !store.localWork.isEmpty, "manual-only survives relaunch")
        runtime.triggerImmediateOrganize(app: app, memories: store)
        let active = store.records.first { $0.id == project.id }
        try expect(active?.resolvedProjectCategoryID == edited.id && active?.state == 2 &&
            store.records.first(where: { $0.id == locked.id })?.resolvedProjectCategoryID == ProjectCategory.unclassifiedID &&
            store.pendingChanges == [repair] && runtime.history.cursor == nil && calls == 0 && app.notify?.title.contains("1") == true,
            "unconfigured manual, no fake connector checkpoint, repair retained")
        try expect(MemoryCategory.projects.states.map { $0.0 } == ["规划中","进行中","遇阻","已完成","已归档"] &&
            InvestmentStage.allCases.count == 9, "stage and state indices")
        try expect(runtime.setInterval(1, app: app), "reenable interval")
        var note = TopicActions.draft(.knowledge, linkedTo: project)
        note.title = "Mosaic"
        let person = MemoryRecord(title: "Rae", body: "Optics", category: .people)
        try expect(store.save(note) && store.save(person) && store.addLink(between: project.id, and: person.id), "links")
        let index = TopicIndex(store.records)
        let filter = TopicRefinement(project: .project(project.id))
        try expect(filter.includes(note, index: index) && filter.includes(person, index: index) &&
            !TopicRefinement(project: .independent).includes(note, index: index), "linked knowledge and people both directions")
        runtime.tick(app: app, memories: store)
        try expect(!store.localWork.isEmpty, "not due yet")
        clock = clock.addingTimeInterval(62)
        runtime.tick(app: app, memories: store)
        try expect(MemoryStore(folder: folder).pendingChanges == [repair] && calls == 0 &&
            store.usageStats.organizeCount == 2, "automatic offline and durable, no model")
        guard let live = store.records.first(where: { $0.id == project.id }) else { throw Failure(check: "live project") }
        try expect(store.archive(live) && !store.archive(live) && !store.save(live), "archive rejects stale editors")
        guard let archived = store.allRecords.first(where: { $0.id == live.id && $0.isFrozen }) else {
            throw Failure(check: "archived row")
        }
        try expect(!store.records.contains { $0.links.contains(project.id) } &&
            LocalMemorySummary.render(store.allRecords, label: "local")?.contains("Pinecone") != true, "archive hides and invalidates summary")
        try store.restoreArchived(archived, app: app)
        try expect(!store.permanentlyRemoveArchived(archived) && store.localWork.contains { $0.recordID == project.id }
            && TopicIndex(store.records)[note].contains { $0.id == project.id }, "restore links, reject stale purge")
        try expect(store.archive(store.records.first { $0.id == project.id }!) &&
            store.permanentlyRemoveArchived(store.allRecords.first { $0.id == project.id }!) &&
            !store.allRecords.contains { $0.id == project.id || $0.links.contains(project.id) }, "archive purge unlinks")
        let reminder = JournalTodo(text: "Mint standalone")
        app.persist(reminder)
        try DreamTransaction.syncTasks(app: app, library: store, at: clock)
        guard let mirror = store.records.first(where: { $0.id == reminder.id }) else { throw Failure(check: "mirror") }
        try expect(store.archive(mirror, app: app), "stored archive")
        try DreamTransaction.syncTasks(app: app, library: store, at: clock)
        try expect(!store.records.contains { $0.title == reminder.text }, "dormant pair does not recreate a task")
        let frozen = store.allRecords.first { $0.id == reminder.id }!
        try DreamTransaction.deleteArchived(frozen, app: app, library: store)
        try DreamTransaction.syncTasks(app: app, library: store, at: clock)
        try expect(!store.allRecords.contains { $0.title == reminder.text } && app.desk.todos.contains { $0.id == reminder.id },
                   "permanent removal keeps native reminder without recreating its mirror")
        app.discardTodo(reminder)
        // An initialized V4 scan distinguishes mirrored edits from new evidence.
        let day = Calendar.current.startOfDay(for: Date())
        clock = day.addingTimeInterval(12 * 3600)
        var history = DreamHistory()
        history.initialStart = day
        history.cursor = clock.addingTimeInterval(-3600)
        history.nextDaily = day
        history.deltaModeEnabled = true
        try history.save(app.home)
        app.homeAccess = .full
        try expect(store.add(title: "Third", body: "On device"), "queued initialized")
        app.desk.activity = [JarvisChange(target: note.id, area: "memory", action: "edit", details: [], viaAssistant: false)]
        app.desk.activity?[0].at = clock.addingTimeInterval(-120)
        try await runtime.advance(to: clock, app: app, library: store, manual: true)
        try expect(calls == 0 && store.localWork.isEmpty && runtime.history.cursor == history.cursor, "no empty delta")
        app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "Obsidian", time: clock.addingTimeInterval(-60))])]
        try expect(store.add(title: "Fourth", body: "Mixed"), "queued mixed")
        try await runtime.advance(to: clock, app: app, library: store, manual: true)
        try expect(calls > 0 && runtime.history.entries.contains { $0.stage == .increment }, "new evidence still runs V4")
        // Interrupt the three changed files in the local transaction. The
        // desktop can remain untouched and no revocation cleanup should run.
        for fileIndex in [0, 2, 3] {
            let area = root.appendingPathComponent("local-interrupt-\(fileIndex)")
            let desk = JarvisStore(dataFolder: area.appendingPathComponent("desktop"))
            let memory = area.appendingPathComponent("memory")
            let lib = MemoryStore(folder: memory)
            let service = DreamRuntime(engine: DreamingEngine(clock: { clock }, sources: { [] }, replay: true))
            guard let match = lib.createProjectCategory(name: "Scope", keywords: ["Telescope"]), lib.save(project)
            else { throw Failure(check: "local interrupt fixture") }
            let tickets = area.appendingPathComponent("dreaming/tickets")
            try FileManager.default.createDirectory(at: tickets, withIntermediateDirectories: true)
            DreamTransaction.interruptAfterFile = fileIndex
            service.triggerImmediateOrganize(app: desk, memories: lib)
            DreamTransaction.interruptAfterFile = nil
            try expect(DreamTransaction.hasPending(home: desk.home), "local interruption \(fileIndex)")
            try DreamTransaction.recover(home: desk.home)
            let recovered = MemoryStore(folder: memory)
            try expect(recovered.pendingChanges.isEmpty && recovered.records.first?.resolvedProjectCategoryID == match.id &&
                recovered.usageStats.organizeCount == 1 && FileManager.default.fileExists(atPath: tickets.path),
                "recover classifications and edits without revocation cleanup")
        }
        print("PASS local-only automatic and manual work, mixed V4, stable categories, links, archive and purge")
    }

    static func deadlines(_ root: URL) throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("settings/desktop"))
        let runtime = DreamRuntime(engine: DreamingEngine(clock: { now }, sources: { [] }, replay: true))
        for (minutes, deadline) in [(15, 5), (30, 6), (60, 8), (120, 10), (240, 15), (360, 20)] {
            try expect(runtime.setInterval(minutes, app: app), "set interval \(minutes)")
            try expect(runtime.history.effectiveSoftDeadlineMinutes == deadline, "default \(minutes)")
            try expect(runtime.setSoftDeadline(17, app: app), "override \(minutes)")
            let saved = try DreamHistory.read(app.home)
            try expect(saved.softDeadlineMinutes == 17 && saved.softDeadlineSeconds == 1020, "saved override")
            try expect(runtime.setSoftDeadline(nil, app: app), "clear override")
            let cleared = try DreamHistory.read(app.home)
            try expect(cleared.softDeadlineMinutes == nil && cleared.effectiveSoftDeadlineMinutes == deadline
                && runtime.history.effectiveSoftDeadlineMinutes == deadline, "reset \(minutes)")
        }
        print("PASS interval defaults, persisted override and reset")
    }

    static func progressLabels() throws {
        var status = DreamLiveStatus(track: .eveningPublish, stage: "daily", activeDay: now)
        for english in [false, true] {
            let date = now.formatted(.dateTime.month(.abbreviated).day()
                .locale(Locale(identifier: english ? "en_US" : "zh_CN")))
            let prefix = english ? "Evening review · Daily synthesis" : "晚间复盘 · 每日整理"
            try expect(status.summaryText(english) == prefix + " · " + date, "concise daily status")
        }
        status.todayFirstReviewDelivered = true
        status.revisingReview = true
        status.backlogCount = 2
        try expect(status.summaryText(false).hasSuffix("今日首版日报已交付 · 正在修订日报 · 待补 2 项")
            && status.summaryText(true).hasSuffix("Today’s first review delivered · Revising review · 2 queued"),
            "review and backlog remain visible")
        var initial = DreamingEngine.FirstProgress(total: 15, processed: 5, pages: 1, created: 3, missing: [],
            distribution: .init(recent: 10, earlier: 5, recentThrough: 2, pageCount: 3, days: 30))
        try expect(initial.detail(false) == "正在整理近期资料"
            && initial.detail(true) == "Organizing recent activity", "first pass without batch counter")
        initial.pages = 2
        try expect(initial.detail(false) == "正在整理更早的资料", "earlier history")
        initial.pages = 3
        try expect(initial.detail(true) == "Finishing", "first pass finish")
        initial.missing = ["example"]
        try expect(initial.detail(false) == "等待资料来源恢复", "waiting for unavailable sources")
        let discovery = FirstDreamProgress(written: 7, batches: 2)
        try expect(discovery.counts(false).hasSuffix("已写入 7 条")
            && discovery.counts(true).hasSuffix("7 saved"), "discovery shows written records only")
        print("PASS concise Chinese and English Dreaming progress")
    }

    static func schedule() throws {
        typealias Policy = DreamSchedulerPolicy
        let limit = now.addingTimeInterval(-48 * 3600)
        let recent = limit.addingTimeInterval(60)
        try expect(!Policy.isLongOffline(cursor: recent, now: now), "47h59m")
        try expect(Policy.isLongOffline(cursor: limit, now: now), "48h")
        try expect(Policy.priorityWindowStart(cursor: recent, now: now) == recent
            && Policy.priorityWindowStart(cursor: .distantPast, now: now) == limit, "priority window")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let evening = calendar.startOfDay(for: now).addingTimeInterval(21 * 3600 + 1800)
        let noon = evening.addingTimeInterval(-9.5 * 3600)
        func item(_ age: Double) -> DreamDeferredItem {
            DreamDeferredItem(id: String(age), kind: .bulkLate, day: noon, enqueuedAt: noon.addingTimeInterval(-age))
        }
        let fresh = item(60), old = item(86400)
        func pick(_ queue: [DreamDeferredItem], _ ago: [Double] = [], idle: Bool = true, at: Date? = nil) -> String? {
            let clock = at ?? noon
            return Policy.shouldRunBackground(queue: queue, recentRuns: ago.map { clock.addingTimeInterval(-$0) },
                now: clock, userIdle: idle, eveningWindow: Policy.isEveningWindow(clock, calendar: calendar))?.id
        }
        try expect(pick([]) == nil && pick([fresh]) == fresh.id, "empty and idle queues")
        try expect(pick([fresh], at: evening.addingTimeInterval(-1)) == fresh.id
            && pick([old], at: evening) == nil && pick([old], at: evening.addingTimeInterval(1800)) == nil,
            "21:30 evening priority")
        try expect(pick([old], [10799]) == nil && pick([fresh], [10800]) == fresh.id, "three-hour cooldown")
        try expect(pick([old], [10800, 21600, 32400, 86399]) == nil
            && pick([fresh], [10800, 21600, 32400, 86400]) == fresh.id, "rolling 24-hour quota")
        try expect(pick([fresh, item(86399)], idle: false) == nil && pick([fresh, old], idle: false) == old.id,
                   "idle gate and 24-hour promotion")
        func yields(_ clock: Date, increment: Double? = nil, manual: Bool = false, user: Bool = false) -> Bool {
            Policy.shouldYieldBackground(now: clock, nextIncrement: increment.map { clock.addingTimeInterval($0) },
                manualPending: manual, userReturned: user, calendar: calendar)
        }
        try expect(!yields(noon, increment: 301) && yields(noon, increment: 300)
            && yields(noon, user: true) && yields(noon, manual: true)
            && yields(evening.addingTimeInterval(-300)) && yields(evening), "background yield conditions")
        for minutes in 1...5 {
            let interval = Double(minutes * 60)
            func shortYield(_ clock: Date, _ delay: TimeInterval) -> Bool {
                Policy.shouldYieldBackground(now: clock, nextIncrement: clock.addingTimeInterval(delay),
                    manualPending: false, userReturned: false, interval: interval, calendar: calendar)
            }
            try expect(!shortYield(noon, interval) && shortYield(noon, 0)
                && shortYield(evening.addingTimeInterval(-300), interval), "short interval and evening priority")
        }
        print("PASS 48-hour clamp and background eligibility, quota, starvation and yield")
    }

    static func deferredPeriodEnd(_ root: URL) async throws {
        let cal = Calendar.current
        let day = cal.date(from: DateComponents(year: 2026, month: 5, day: 31))! // Sunday and month end
        let monday = cal.date(byAdding: .day, value: 1, to: day)!
        let morning = monday.addingTimeInterval(9 * 3600)
        for hasEarlier in [true, false] {
            let base = root.appendingPathComponent("period-end-\(hasEarlier)")
            let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
            let library = MemoryStore(folder: base.appendingPathComponent("memory"))
            app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "Sunday", time: day.addingTimeInterval(3600))])]
            var history = DreamHistory()
            history.deltaModeEnabled = true
            history.initialStart = cal.date(byAdding: .day, value: -14, to: day)
            history.cursor = morning
            history.nextDaily = day
            history.intervalMinutes = 1
            history.manualAnchor = morning
            if hasEarlier {
                history.entries = [DreamEntry(stage: .increment, start: day.addingTimeInterval(-3600),
                    end: day, replay: true, sources: ["jarvis": 1])]
            }
            history.backgroundQueue = [DreamDeferredItem(id: "bulkLate/" + DreamHistory.stamp(day),
                kind: .bulkLate, day: day, enqueuedAt: morning.addingTimeInterval(-90_000),
                sources: ["jarvis"], nextAttemptAt: morning.addingTimeInterval(60))]
            try history.save(app.home)
            var clock = morning
            let engine = DreamingEngine(book: BriefingStore { _ in "# Daily" }, clock: { clock },
                sources: { [] }, replay: true, sourceRoot: base, answer: { _ in #"{"summary":"ok","edits":[]}"# })
            let runtime = DreamRuntime(engine: engine)
            for tick in 0...2 {
                clock = morning.addingTimeInterval(Double(tick * 60))
                try await runtime.advance(to: clock, app: app, library: library)
                let state = try DreamHistory.read(app.home)
                for stage in [DreamStage.weekly, .monthly] {
                    let count = state.entries.filter { $0.stage == stage && $0.end == monday }.count
                    try expect(count == (hasEarlier || tick > 0 ? 1 : 0), "period closed exactly once")
                }
                try expect(state.backgroundQueue?.count == (tick == 0 ? 1 : 0), "one-minute recovery")
            }
        }
        print("PASS deferred Sunday and month end, late-only evidence, idempotence and one-minute recovery")
    }

    static func row(_ i: Int) -> DreamEvidence {
        DreamEvidence(ref: DreamInputs.reference("notes", "fixture-\(i)"), source: "notes",
            date: now.addingTimeInterval(Double(i) - 2000), title: "Fixture", text: "Note \(i)", mine: true)
    }

    // Use an independent read-only connection to verify durable tables, including rows omitted by MCP.
    static func scalar(_ file: URL, _ query: String) throws -> Int {
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_type(statement, 0) == SQLITE_INTEGER
        else { throw Failure(check: query) }
        let value = Int(sqlite3_column_int64(statement, 0))
        try expect(sqlite3_step(statement) == SQLITE_DONE, "duplicate rows for \(query)")
        return value
    }

    static func materialFormats(_ root: URL) async throws {
        let store = MaterialStore(root: root.appendingPathComponent("format-copies"))
        let head = String(repeating: "甲", count: 800)
        let tail = String(repeating: "乙", count: 799) + "🚀"
        try expect(MaterialDream.excerpt(head + tail) == head + tail, "1600 Unicode characters")
        let expected = head + "中间内容" + tail
        try expect(MaterialDream.excerpt(head + "中" + tail) == head + "中" + tail, "1601 characters retain middle")
        for ext in ["txt", "md", "markdown", "csv", "tsv", "json"] {
            let url = root.appendingPathComponent("report." + ext)
            try Data((head + "中间内容" + tail).utf8).write(to: url)
            _ = try await store.upload(url)
            try FileManager.default.removeItem(at: url)
        }
        let b64 = Data("Safe observation\npassword=example\nperson@example.org".utf8).base64EncodedString()
        let msg = "Subject: Omitted\r\nContent-Transfer-Encoding: base64\r\n\r\n" + b64
        let body = try MaterialDocument.read(Data(msg.utf8), ext: "eml")
        try expect(body.contains("Safe observation") && body.contains("[redacted]") &&
            !body.contains("example") && !body.contains("Omitted"), "mail body before redaction")
        let mime = "Content-Type: multipart/mixed;\n boundary=\"fixture\"\n\n--fixture\nContent-Disposition: attachment\n\nOmitted\n--fixture\nContent-Type: text/plain\nContent-Transfer-Encoding: quoted-printable\n\nReady=20to=\n=20ship\n--fixture--"
        let part = try MaterialDocument.read(Data(mime.utf8), ext: "eml")
        try expect(part.contains("Ready to ship") && !part.contains("Omitted"), "folded MIME, skipped attachments")
        let html = "<html><body><p>Only visible</p><script>HiddenActive()</script><p>正文</p></body></html>"
        let extracted = try MaterialDocument.read(Data(html.utf8), ext: "html")
        try expect(extracted.contains("Only visible") && extracted.contains("正文") && !extracted.contains("HiddenActive"),
                   "HTML text without embedded script")
        let clipped = "<html><body><p>safe</p><p>pass<b>word</b>=omitted</p><div>recover</div><a href=\"bad"
        let recovered = try MaterialDocument.read(Data(clipped.utf8), ext: "html")
        try expect(recovered.contains("recover") && recovered.contains("[redacted]") && !recovered.contains("omitted"),
                   "recover clipped HTML without splitting inline sensitive text")
        let doc = NSAttributedString(string: "Project Orion")
        let docx = try doc.data(from: NSRange(location: 0, length: doc.length),
                                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        func save(_ data: Data, _ format: String, _ name: String) async throws {
            _ = try await store.importFeishu(data: data, title: name, format: format, account: "test",
                kind: format == "docx" ? "document" : "meeting", sourceID: name, revision: "1")
        }
        try await save(docx, "docx", "Orion")
        try await save(Data("Approved".utf8), "md", "Summary")
        for blank in [false, true] {
            var box = CGRect(x: 0, y: 0, width: 320, height: 240)
            let data = NSMutableData()
            let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
            context.beginPDFPage(nil)
            if !blank {
                context.textPosition = CGPoint(x: 10, y: 120)
                CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Meeting notes",
                    attributes: [.font: NSFont.systemFont(ofSize: 14)])), context)
            }
            context.endPDFPage()
            context.closePDF()
            try await save(data as Data, "pdf", blank ? "Blank" : "Minutes")
        }
        let rows = try await MaterialDream.pending(in: store, before: .distantFuture, history: DreamHistory())
        try expect(rows.count == 9 && rows.filter { $0.text == expected }.count == 6,
                   "only eligible formats with text enter Dreaming: \(rows.map(\.title))")
        try expect(rows.contains { $0.text.contains("Project Orion") } && rows.contains { $0.text == "Approved" }
            && rows.contains { $0.text.contains("[Page 1]\nMeeting notes") }, "Feishu DOCX, Markdown and PDF")
        let row = rows.first { $0.title == "report.txt" }!
        let index = try DreamDeltaIndex.build(rows: [row], deltas: [
            .init(ref: row.ref, source: row.source, occurred: row.date, discovered: row.date,
                  changeKind: .new, isLate: false, signature: DreamStamp.signature(row), revision: nil)
        ], end: row.date.addingTimeInterval(1), coverage: [])
        defer { index.cleanUp() }
        let output = try DreamDeltaReader.query(file: index.file, method: "evidence_get", args: ["id": "e1"])
        let first = (output["items"] as? [Object])?.first
        try expect(first?["text"] as? String == expected && first?["next_text_offset"] == nil, "model sees full tail")
        print("PASS material formats, offline copies, blank PDF, Unicode excerpt and model readback")
    }

    static func materialDelivery(_ root: URL) async throws {
        let base = root.appendingPathComponent("deliver")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let store = app.materials.store
        let memory = base.appendingPathComponent("memory")
        let library = MemoryStore(folder: memory)
        let url = root.appendingPathComponent("project.md")
        func upload(_ text: String) async throws -> MaterialRecord {
            try Data(text.utf8).write(to: url)
            return try await store.upload(url).record
        }
        let original = try await upload("Proposal")
        let current = try await upload("Orion ships in May")
        let ref = MaterialDream.reference(current)
        app.account = WorkAccount(signedIn: true)
        try expect(MaterialDream.reference(original) != ref, "different references for different revisions")
        let day = Calendar.current.startOfDay(for: current.updatedAt.addingTimeInterval(10 * 86400))
        var clock = day.addingTimeInterval(10 * 3600)
        var history = DreamHistory()
        history.deltaModeEnabled = true
        history.initialStart = original.updatedAt.addingTimeInterval(-3600)
        history.cursor = original.updatedAt
        history.nextDaily = day
        try history.save(app.home)
        var calls = 0
        var replaceInFlight = false
        var simulateFailure = true
        let engine = DreamingEngine(book: BriefingStore { _ in "# Review\n\n## Summary\nOK" },
            clock: { clock }, sources: { [] }, replay: true, sourceRoot: base, answer: { prompt in
                if simulateFailure { throw Failure(check: "mock model unavailable") }
                calls += 1
                try expect(prompt.contains("materials"), "material-only delta")
                if replaceInFlight { _ = try await upload("Revised to June") }
                if calls == 1 {
                    return #"{"summary":"Release","edits":[{"tool":"memory_create","arguments":{"category":"knowledge","title":"Orion release","body":"Orion ships in May"},"evidence":["e1"]}]}"#
                }
                return #"{"summary":"No new card","edits":[]}"#
            })
        let runtime = DreamRuntime(engine: engine)
        func study(_ record: MaterialRecord) async throws {
            let approval = MaterialApproval([record], history: try DreamHistory.read(app.home), app: app)
            try await runtime.study(approval, app: app, library: library)
        }
        // Scheduled, ordinary manual and restarted passes are never study consent.
        try await runtime.advance(to: clock, app: app, library: library)
        try expect(calls == 0 && (try DreamHistory.read(app.home)).seen[ref] == nil, "no automatic material upload")
        let moved = base.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: current.fileURL, to: moved)
        do { try await study(current); throw Failure(check: "missing copy accepted") }
        catch MaterialDocument.Problem.noText {}
        try expect(MaterialProcessing.status(current, runtime: runtime) == .unreadable, "unreadable version")
        try FileManager.default.moveItem(at: moved, to: current.fileURL)
        clock = day.addingTimeInterval(12 * 3600)
        do {
            try await study(current)
            throw Failure(check: "expected the model failure to propagate")
        } catch let failure as Failure where failure.check == "mock model unavailable" {}
        try expect(MaterialProcessing.status(current, runtime: runtime) == .failed && runtime.history.seen[ref] == nil,
                   "model failure is visible without consuming the document")
        simulateFailure = false
        clock = day.addingTimeInterval(14 * 3600)
        let blankURL = root.appendingPathComponent("blank.txt")
        try Data("  \n\t  ".utf8).write(to: blankURL)
        let blank = try await store.upload(blankURL).record
        do {
            _ = try await app.materials.prepareApproval([blank, original, current], app: app)
            throw Failure(check: "J05 stale selection must not be silently filtered")
        } catch MaterialStore.Failure.changedDuringRead {}
        let empty = try await app.materials.prepareApproval([blank], app: app)
        try expect(empty == nil && app.materials.notice.contains("blank.txt") && calls == 0,
                   "J05 all blank files stay local, without a consent sheet")
        guard let approval = try await app.materials.prepareApproval([blank, current], app: app) else {
            throw Failure(check: "J05 mixed batch rejected")
        }
        try expect(approval.files == [current] && approval.skipped == [blank], "J05 exact filtered consent")
        try await runtime.study(approval, app: app, library: library)
        let saved = try DreamHistory.read(app.home)
        try expect(saved.seen[MaterialDream.reference(blank)] == nil && calls == 1,
                   "J05 only the readable version reached the model")
        print("PASS J05 blank and mixed preflight, exact one-time analysis")
        try expect(MaterialProcessing.status(current, runtime: runtime) == .done && runtime.failedMaterials[ref] == nil,
                   "processed version clears transient failure")
        let cards = MemoryStore(folder: memory).records
        try expect(calls == 1 && saved.seen[ref]?.at == current.updatedAt, "confirmed after long offline period")
        try expect(cards.count == 1 && cards.first?.body == "Orion ships in May" && cards.first?.source.contains(ref) == true,
                   "persisted card and citation")
        let cited = try await TimelineEvent.evidence(ref, history: saved, app: app)
        let interrupted = try DreamManifest.sync(home: app.home, at: clock, rows: [cited], seen: [:])
        try expect(interrupted.pending == 1, "interrupted manifest")
        try expect(cited.text == "Orion ships in May", "local citation shows current copy")
        _ = try await upload("Orion ships in May")
        clock = day.addingTimeInterval(16 * 3600)
        try await DreamRuntime(engine: engine).advance(to: clock, app: app, library: library)
        try expect(calls == 1 && (try DreamManifest.totals(home: app.home)).pending == 0,
                   "repair stale counter without repeating a committed upload")
        let updated = try await upload("Under review")
        replaceInFlight = true
        clock = day.addingTimeInterval(18 * 3600)
        do {
            try await study(updated)
            throw Failure(check: "stale draft committed")
        } catch is CancellationError {}
        try expect(try DreamHistory.read(app.home).seen[ref]?.at == current.updatedAt, "stale draft discarded")
        let stale = try await DreamingEngine.evidence(["ref": ref], app: app)
        try expect((stale["items"] as? [Object])?.isEmpty == true, "no stale alias to replacement revision")
        replaceInFlight = false
        clock = day.addingTimeInterval(22 * 3600)
        try await runtime.advance(to: clock, app: app, library: library)
        let final = try DreamHistory.read(app.home)
        let pending = try await MaterialDream.pending(in: store, before: clock, history: final)
        try expect(calls == 2 && pending.count == 1 && library.records.count == 1, "evening cannot re-use approval")
        print("PASS explicit material study, revision isolation, offline retry, dedup and evening no-send")
    }

    static func deltaTools() throws {
        let rows = (0..<6).map(row)
        func item(_ i: Int, _ kind: DreamDeltaIndex.ChangeKind, late: Bool = false) -> DreamDeltaIndex.DeltaItem {
            let r = rows[i]
            return .init(ref: r.ref, source: r.source, occurred: r.date, discovered: now,
                         changeKind: kind, isLate: late, signature: DreamStamp.signature(r), revision: nil)
        }
        let index = try DreamDeltaIndex.build(rows: rows, deltas: [
            item(0, .context), item(1, .new), item(2, .updated, late: true), item(5, .deleted)
        ], end: now, coverage: [])
        defer { index.cleanUp() }
        func query(_ name: String, _ args: Object) throws -> Object {
            try DreamDeltaReader.query(file: index.file, method: name, args: args)
        }
        func items(_ page: Object) throws -> [Object] {
            guard let list = page["items"] as? [Object] else { throw Failure(check: "missing MCP items") }
            return list
        }
        for (scope, expected) in [("delta", 2), ("all", 5)] {
            let groups = try items(query("timeline_overview", ["scope": scope, "group_by": "source"]))
            try expect(groups.count == 1 && groups[0]["count"] as? Int == expected
                && groups[0]["delta_count"] as? Int == 2 && groups[0]["late_count"] as? Int == 1, "overview \(scope)")
        }
        let late = try items(query("timeline_search", ["is_late": true]))
        try expect(late.count == 1 && late[0]["ref"] as? String == rows[2].ref
            && late[0]["change_kind"] as? String == "updated", "late updated event")
        let context = try items(query("timeline_context", ["id": "e3", "radius": 2]))
        try expect(context.compactMap { $0["ref"] as? String } == rows.prefix(5).map(\.ref)
            && context[0]["is_delta"] as? Bool == false && context[1]["change_kind"] as? String == "new",
            "context and ordering")
        let page = try query("evidence_get", ["ids": ["e2", rows[2].ref, rows[5].ref]])
        try expect(try items(page).compactMap { $0["ref"] as? String } == [rows[1].ref, rows[2].ref]
            && page["unavailable"] as? [String] == [rows[5].ref], "batched evidence with tombstone")
        try expect(try scalar(index.file, "SELECT count(*) FROM deleted_delta WHERE ref='\(rows[5].ref)'") == 1
            && index.row(rows[5].ref) == nil, "deleted_delta storage")
        print("PASS delta overview, search, context, evidence and tombstone exclusion")
    }

    static func deltaOverviewGroups() throws {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        // The same storage bucket spans multiple days, sources and topics.
        let events: [(String, String?)] = [
            ("mail", "a"), ("notes", nil), ("notes", "b"),
            ("mail", "a"), ("notes", "b"), ("notes", "b"), ("mail", "a"),
        ]
        let rows = events.enumerated().map { i, event in
            let (source, directKey) = event
            let date = (i < 3 ? yesterday : today).addingTimeInterval(Double(i + 1) * 60)
            return DreamEvidence(ref: DreamInputs.reference(source, "overview-\(i)"), source: source,
                date: date, title: source, text: "Event \(i)", mine: false, directKey: directKey)
        }
        let end = today.addingTimeInterval(3600)
        let deltas = rows.dropLast().map { row in
            DreamDeltaIndex.DeltaItem(ref: row.ref, source: row.source, occurred: row.date, discovered: end,
                changeKind: .new, isLate: false, signature: DreamStamp.signature(row), revision: nil)
        }
        let index = try DreamDeltaIndex.build(rows: rows, deltas: deltas, end: end, coverage: [])
        defer { index.cleanUp() }
        func check(_ args: Object, _ field: String, _ expected: [(String, Int)], next: Int? = nil) throws {
            let page = try DreamDeltaReader.query(file: index.file, method: "timeline_overview", args: args)
            guard let groups = page["items"] as? [Object], groups.count == expected.count,
                  page["next_offset"] as? Int == next else { throw Failure(check: "overview page \(args)") }
            for (group, (key, count)) in zip(groups, expected) {
                try expect(group[field] as? String == key && group["count"] as? Int == count,
                    "overview \(args) expected \(key) with \(count) events")
            }
        }
        try check([:], "day", [(DreamHistory.stamp(yesterday), 3), (DreamHistory.stamp(today), 3)])
        try check(["group_by": "source"], "source", [("mail", 2), ("notes", 4)])
        try check(["group_by": "conversation"], "topic", [("g3", 3), ("g1", 2), ("g2", 1)])
        try check(["group_by": "people"], "topic", [("g3", 3), ("g1", 2)])
        try check(["scope": "all", "group_by": "source", "order": "volume", "limit": 1],
            "source", [("notes", 4)], next: 1)
        try check(["scope": "all", "group_by": "source", "order": "volume", "limit": 1, "offset": 1],
            "source", [("mail", 3)])
        print("PASS delta overview groups, direct threads and pagination")
    }

    static func coverage() throws {
        let start = now.addingTimeInterval(-3600)
        func summary(_ batch: DreamInputBatch, previous: DailyReviewCoverage? = nil) -> [SourceCoverageSnapshot] {
            DreamCoverageBuilder.summarize(sources: ["notes"], batch: batch, start: start, end: now,
                                           previous: previous?.sources)
        }
        let prior = summary(.init(rows: (0..<51).map(row)))
        try expect(prior.count == 1 && prior[0].count == 51 && prior[0].status == .complete, "complete source")
        let previous = DailyReviewCoverage(sources: ["notes": prior[0]], sections: [], asOf: now)
        let missing = summary(.init(rows: [row(0)], unavailable: ["notes"]), previous: previous)
        let empty = summary(.init(), previous: previous)
        try expect(missing[0].status == .unavailable && empty[0].status == .empty
            && empty[0].note == "sudden_drop_from_51", "coverage classification")
        for current in [missing, empty] {
            try expect(DreamCoverageBuilder.hasDegradation(current: current, previous: previous) == ["notes"],
                       "source degradation")
        }
        try expect(DreamCoverageBuilder.hasDegradation(current: prior, previous: previous).isEmpty, "stable source")
        print("PASS unavailable source and closed-window drop from 51 to zero")
    }

    static func inspection() throws {
        var cards = (1...260).map { DreamRow(id: "m\($0)", collection: "memory", label: "Card\($0)",
                                           body: "unchanged", source: "projects", version: "v1") }
        cards[0].citations = ["delta"]
        cards[1].source = "tasks"
        cards[1].due = now
        cards[2] = DreamRow(id: "m3", collection: "memory", label: "甲乙丙丁戊己庚辛壬癸子",
                            body: "unchanged", source: "projects", version: "v1")
        var inspector = DreamInspector(stage: .daily, corpus: cards, deltaMode: true, deltaRefs: ["delta"])
        try expect(inspector.required == ["m1", "m2"], "focus among 260 cards")
        inspector.observe("memory_lookup", args: [:], result: ["items": [["id": "m1"], ["id": "m2"]]])
        inspector.observe("timeline_search", args: [:], result: ["items": [["id": "e1", "ref": "delta"]]])
        try inspector.validate([:], corpus: cards)
        let versions = inspector.receipt.versions ?? [:]
        try expect(versions == ["m1": "v1", "m2": "v1"], "cache only inspected versions")
        func required(_ rows: [DreamRow]) -> Set<String> {
            DreamInspector(stage: .daily, corpus: rows, deltaMode: true, deltaRefs: ["delta"],
                           verifiedCardVersions: versions).required
        }
        try expect(required(cards) == ["m1"], "skip verified task, always inspect directly affected card")
        cards[1].version = "v2"
        try expect(required(cards) == ["m1", "m2"], "invalidate changed task version")
        let title = "甲乙丙丁戊己天地玄黄宇"
        try expect(MemoryMatch.Key(title).score(.init(cards[2].label)) == 75, "duplicate threshold fixture")
        let args: Object = ["edits": [["tool": "memory_create", "arguments": ["category": "projects", "title": title]]]]
        do {
            try inspector.validate(args, corpus: cards)
            throw Failure(check: "unread duplicate creation accepted")
        } catch let rejection as DreamInspector.Rejection {
            try expect(rejection.message.contains("m3"), "duplicate rejection identifies existing match")
        }
        inspector.observe("memory_lookup", args: [:], result: ["items": [["id": "m3"]]])
        try inspector.validate(args, corpus: cards)
        print("PASS delta focus, version cache invalidation and duplicate threshold 75")
    }

    static func edits(_ root: URL) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("edits/desktop"))
        let folder = root.appendingPathComponent("edits/memory")
        let library = MemoryStore(folder: folder)
        let old = now.addingTimeInterval(-7200)
        let manual = MemoryRecord(title: "Manual", body: "old", category: .knowledge, updated: old)
        var pinned = MemoryRecord(title: "Pinned", body: "old", category: .knowledge, updated: old)
        pinned.pinned = true
        pinned.dreamManaged = true
        try expect(library.commitConsolidation([manual, pinned]), "seed manual and pinned records")
        let event = row(1)
        let index = try DreamDeltaIndex.build(rows: [event], deltas: [
            .init(ref: event.ref, source: event.source, occurred: event.date, discovered: now, changeKind: .new,
                  isLate: false, signature: DreamStamp.signature(event), revision: nil)
        ], end: now, coverage: [])
        defer { index.cleanUp() }
        for merge in [false, true] {
            let response = merge
                ? #"{"summary":"merge","edits":[],"merges":[{"keep":"m1","from":["m2"],"body":"combined","reason":"same subject"}]}"#
                : #"{"summary":"update","edits":[],"patches":[{"id":"m1","body":"updated manual","evidence":["e1"]},{"id":"m2","body":"updated pinned","evidence":["e1"]}]}"#
            let pass = DreamPass(app, library, stage: .increment, start: old, end: now, replay: true,
                rows: [event], history: try DreamHistory.read(app.home), answer: { _ in response },
                deltaIndex: index, allowed: { true })
            let draft = try await pass.prepare()
            let (_, entry, _) = try pass.install(draft, all: [event], unavailable: [])
            let saved = MemoryStore(folder: folder).allRecords
            if merge {
                try expect(saved.count == 1 && saved[0].body == "combined" && saved[0].pinned
                    && entry.mergedIDs?.count == 1, "manual/pinned merge retains pin")
            } else {
                try expect(saved.first { $0.id == manual.id }?.body == "updated manual"
                    && saved.first { $0.id == pinned.id }?.body == "updated pinned", "manual/pinned updates")
            }
        }
        print("PASS DreamPass persisted manual and pinned updates and merge")
    }

    static func unrestrictedReductions(_ root: URL) async throws {
        // Bug #1 regression: Dreaming 2.0 must NEVER silently block merges/deletions due to
        // status/archive, privacy (upgrade to private), people, active_dependents, or taskPairs.
        let app = JarvisStore(dataFolder: root.appendingPathComponent("unrestricted/desktop"))
        let folder = root.appendingPathComponent("unrestricted/memory")
        let library = MemoryStore(folder: folder)
        let old = now.addingTimeInterval(-3600)
        var projActive = MemoryRecord(title: "Project Alpha", body: "active", category: .projects, updated: old)
        projActive.state = 1
        var projArchived = MemoryRecord(title: "Project Alpha Old", body: "archived", category: .projects, updated: old)
        projArchived.state = 4
        var taskPrivate = MemoryRecord(title: "Private Task", body: "secret", category: .tasks, updated: old)
        taskPrivate.isPrivate = true
        taskPrivate.state = 1
        var taskOrdinary = MemoryRecord(title: "Ordinary Task", body: "public", category: .tasks, updated: old)
        taskOrdinary.isPrivate = false
        taskOrdinary.state = 1
        let personA = MemoryRecord(title: "Alice", body: "a", category: .people, updated: old)
        let personB = MemoryRecord(title: "Alice Zhang", body: "b", category: .people, updated: old)
        var deleteTarget = MemoryRecord(title: "Stale Dependency", body: "old dep", category: .tasks, updated: old)
        deleteTarget.state = 1
        var activeDependent = MemoryRecord(title: "Active Dependent", body: "links to dep", category: .tasks, updated: old)
        activeDependent.state = 1
        activeDependent.links = [deleteTarget.id]
        let todoForMerged = JournalTodo(text: "Merged todo", created: old)
        let todoForDeleted = JournalTodo(text: "Deleted todo", created: old)
        app.desk.todos = [todoForMerged, todoForDeleted]
        app.desk.taskPairs = [
            TaskPair(taskPrivate, todo: todoForMerged.id, fromTodo: false),
            TaskPair(deleteTarget, todo: todoForDeleted.id, fromTodo: false),
        ]
        try expect(library.commitConsolidation([
            projActive, projArchived, taskPrivate, taskOrdinary, personA, personB, deleteTarget, activeDependent
        ]), "seed unrestricted records")
        let event = row(10)
        let index = try DreamDeltaIndex.build(rows: [event], deltas: [
            .init(ref: event.ref, source: event.source, occurred: event.date, discovered: now, changeKind: .new,
                  isLate: false, signature: DreamStamp.signature(event), revision: nil)
        ], end: now, coverage: [])
        defer { index.cleanUp() }
        let pass = DreamPass(app, library, stage: .increment, start: old, end: now, replay: true,
            rows: [event], history: try DreamHistory.read(app.home), answer: { _ in "" },
            deltaIndex: index, allowed: { true })
        func key(for id: UUID) throws -> String {
            guard let found = pass.records.first(where: { $0.value.id == id })?.key else {
                throw Failure(check: "missing compact key")
            }
            return found
        }
        let kProjActive = try key(for: projActive.id), kProjArchived = try key(for: projArchived.id)
        let kTaskPrivate = try key(for: taskPrivate.id), kTaskOrdinary = try key(for: taskOrdinary.id)
        let kPersonA = try key(for: personA.id), kPersonB = try key(for: personB.id)
        let kDeleteTarget = try key(for: deleteTarget.id)
        let payload = """
        {"summary":"unrestricted cleanup","edits":[],
         "merges":[
           {"keep":"\(kProjActive)","from":["\(kProjArchived)"],"body":"merged project","reason":"active+archived"},
           {"keep":"\(kTaskOrdinary)","from":["\(kTaskPrivate)"],"body":"merged task","reason":"private+ordinary"},
           {"keep":"\(kPersonA)","from":["\(kPersonB)"],"body":"merged person","reason":"duplicate person"}
         ],
         "deletions":[{"id":"\(kDeleteTarget)","reason":"obsolete even with active dependent and pair"}]}
        """
        let runPass = DreamPass(app, library, stage: .increment, start: old, end: now, replay: true,
            rows: [event], history: try DreamHistory.read(app.home), answer: { _ in payload },
            deltaIndex: index, allowed: { true })
        let draft = try await runPass.prepare()
        let (_, entry, _) = try runPass.install(draft, all: [event], unavailable: [])
        let saved = MemoryStore(folder: folder).allRecords
        try expect(entry.reductionBlocks == nil, "no silent reduction blocks")
        try expect(entry.mergedIDs?.count == 3 && entry.deletedIDs?.count == 1, "all 3 merges and 1 deletion committed")
        try expect(saved.count == 4, "4 surviving cards")
        let mergedTask = saved.first { $0.id == taskOrdinary.id }
        try expect(mergedTask?.isPrivate == true, "private+ordinary merge upgrades survivor to private")
        let survivingDependent = saved.first { $0.id == activeDependent.id }
        try expect(survivingDependent?.links.contains(deleteTarget.id) == false, "deleted link cleaned")
        let pairs = app.desk.taskPairs ?? []
        try expect(pairs.count == 1 && pairs[0].todo == todoForMerged.id && pairs[0].task == taskOrdinary.id,
                   "taskPairs redirected merged task and detached deleted task")

        // Structural validation: cross-category merges must still be rejected loudly at dream_complete time!
        let crossRows = [
            DreamRow(id: "m1", collection: "memory", label: "Proj", body: "p", source: "projects", version: "v1"),
            DreamRow(id: "m2", collection: "memory", label: "Task", body: "t", source: "tasks", version: "v1"),
        ]
        var inspector = DreamInspector(stage: .increment, corpus: crossRows, deltaMode: true, deltaRefs: ["delta"])
        inspector.observe("memory_lookup", args: [:], result: ["items": [["id": "m1"], ["id": "m2"]]])
        inspector.observe("timeline_search", args: [:], result: ["items": [["id": "e1", "ref": "delta"]]])
        do {
            try inspector.validate([
                "merges": [["keep": "m1", "from": ["m2"], "body": "bad", "reason": "cross category"]]
            ], corpus: crossRows)
            throw Failure(check: "cross-category merge should be rejected in validate")
        } catch let rejection as DreamInspector.Rejection {
            try expect(rejection.message.contains("different categories"), "cross-category error is explicit")
        }
        print("PASS unrestricted delta merges/deletions, privacy upgrade, taskPairs and cross-category guard")
    }

    static func backgroundPartialUnavailable(_ root: URL) async throws {
        // Bug #2 regression: partial unavailability in bulkLate must NOT deadlock available sources;
        // it digests available sources, dequeues bulkLate, and splits ONLY missing sources into sourceRecovery.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let today = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 9, minute: 0))!
        let oldDay = cal.date(byAdding: .day, value: -3, to: cal.startOfDay(for: today))!
        let oldEventTime = oldDay.addingTimeInterval(10 * 3600)
        let base = root.appendingPathComponent("bg-partial")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: base.appendingPathComponent("memory"))
        app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "Old day real work", time: oldEventTime)])]
        // Create an unreadable/corrupted gmail database so `gmail` is reported in batch.unavailable.
        let gmailDir = base.appendingPathComponent("gmail")
        try FileManager.default.createDirectory(at: gmailDir, withIntermediateDirectories: true)
        try Data("not-a-sqlite-db".utf8).write(to: gmailDir.appendingPathComponent("events.sqlite3"))

        var history = DreamHistory()
        history.deltaModeEnabled = true
        history.initialStart = cal.date(byAdding: .day, value: -14, to: today)!
        history.cursor = today
        history.nextDaily = cal.startOfDay(for: today)
        history.backgroundQueue = [
            DreamDeferredItem(id: "bulkLate/" + DreamHistory.stamp(oldDay), kind: .bulkLate, day: oldDay,
                enqueuedAt: today.addingTimeInterval(-90_000), sources: ["jarvis", "gmail"], eventCount: 1)
        ]
        try history.save(app.home)

        var stages = [DreamStage]()
        var activeSources: Set<String> = ["gmail"]
        var clock = today
        let book = BriefingStore { _ in "# Old Day Brief\n\n## Summary\nDigested available sources." }
        let engine = DreamingEngine(book: book, clock: { clock }, sources: { activeSources }, replay: true,
            sourceRoot: base, answer: { _ in
                stages.append(DreamStage(rawValue: "daily")!)
                return #"{"summary":"digested available","edits":[]}"#
            })
        let runtime = DreamRuntime(engine: engine)
        try await runtime.advance(to: clock, app: app, library: library)
        let afterPartial = try DreamHistory.read(app.home)
        try expect(stages.count == 1, "bulkLate digested available jarvis rows despite gmail unavailable")
        try expect(afterPartial.has(.daily, day: oldDay) && afterPartial.has(.review, day: oldDay),
                   "oldDay daily and review completed")
        let queue1 = afterPartial.backgroundQueue ?? []
        try expect(queue1.count == 1 && queue1[0].kind == .sourceRecovery && queue1[0].sources == ["gmail"],
                   "bulkLate dequeued and split narrow sourceRecovery only for gmail")

        // Next background wake (4h later) while gmail is STILL corrupt: sourceRecovery must back off.
        clock = today.addingTimeInterval(4 * 3600)
        var q = afterPartial
        q.cursor = clock
        q.backgroundQueue?[0].enqueuedAt = clock.addingTimeInterval(-90_000)
        try q.save(app.home)
        try await runtime.advance(to: clock, app: app, library: library)
        let afterRetry = try DreamHistory.read(app.home)
        try expect(afterRetry.backgroundQueue?.count == 1 && afterRetry.backgroundQueue?[0].retryCount == 1
            && afterRetry.backgroundQueue?[0].lastError == "source_unavailable",
                   "dedicated sourceRecovery waits and backs off when its source is unavailable")

        // Once gmail recovers (or is disabled), sourceRecovery clears cleanly!
        activeSources = []
        clock = today.addingTimeInterval(8 * 3600)
        var q2 = afterRetry
        q2.cursor = clock
        q2.backgroundQueue?[0].nextAttemptAt = nil
        try q2.save(app.home)
        try await runtime.advance(to: clock, app: app, library: library)
        let afterRecovered = try DreamHistory.read(app.home)
        try expect((afterRecovered.backgroundQueue ?? []).isEmpty, "sourceRecovery cleared once source available")
        print("PASS background bulkLate partial-unavailable digestion and narrow sourceRecovery split")
    }

    static func coalesceAndCrossDay(_ root: URL) async throws {
        // Issue #4 regression:
        // (A) 22:00 evening run coalesces unprocessed 18:00-22:00 directly into a single daily + review (no increment).
        // (B) 02:00 cross-day run with yesterday already having daily+review runs 1 increment + review revision (no daily).
        // (C) 02:00 cross-day run when yesterday had NO daily still runs daily + review for yesterday.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let day1 = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 0, minute: 0))!
        let t18 = day1.addingTimeInterval(18 * 3600)
        let t19 = day1.addingTimeInterval(19 * 3600)
        let t22 = day1.addingTimeInterval(22 * 3600)
        let t23 = day1.addingTimeInterval(23 * 3600)
        let day2_01 = day1.addingTimeInterval(25 * 3600)
        let day2_02 = day1.addingTimeInterval(26 * 3600)

        let base = root.appendingPathComponent("coalesce")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: base.appendingPathComponent("memory"))
        app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "Evening work item", time: t19)])]
        var history = DreamHistory()
        history.deltaModeEnabled = true
        history.initialStart = cal.date(byAdding: .day, value: -7, to: day1)!
        history.cursor = t18
        history.nextDaily = day1
        try history.save(app.home)

        var clock = t22
        var reviewPrompts = [String]()
        var calledStages = [DreamStage]()
        let book = BriefingStore { prompt in
            reviewPrompts.append(prompt)
            return "# Review \(reviewPrompts.count)\n\n## Summary\nRecorded."
        }
        var runtimeRef: DreamRuntime?
        let engine = DreamingEngine(book: book, clock: { clock }, sources: { [] }, replay: true,
            sourceRoot: base, answer: { _ in
                let st = DreamStage(rawValue: runtimeRef?.running ?? "") ?? .increment
                calledStages.append(st)
                if st == .increment {
                    return #"{"summary":"cross day","edits":[],"moments":[{"title":"Late Night Ship","detail":"Shipped at 23:00","evidence":["e1"]}]}"#
                }
                return #"{"summary":"evening consolidated","edits":[]}"#
            })
        let runtime = DreamRuntime(engine: engine)
        runtimeRef = runtime

        // (A) 22:00 evening: 1 daily + 1 review, ZERO increment!
        try await runtime.advance(to: t22, app: app, library: library)
        let after22 = try DreamHistory.read(app.home)
        try expect(calledStages == [.daily], "22:00 coalesced increment into single daily pass: \(calledStages)")
        try expect(after22.cursor == t22 && after22.has(.daily, day: day1) && after22.has(.review, day: day1),
                   "22:00 advanced cursor and published daily+review")
        try expect(reviewPrompts.count == 1, "first edition review written")

        // (B) 02:00 next day: add 23:00 (day1 tail) + 01:00 (day2). Should run 1 increment + 1 review revision, ZERO daily!
        calledStages.removeAll()
        app.desk.chats[0].entries.append(Entry(user: true, text: "Late night release at 23:00", time: t23))
        app.desk.chats[0].entries.append(Entry(user: true, text: "Early morning follow-up", time: day2_01))
        clock = day2_02
        try await runtime.advance(to: day2_02, app: app, library: library)
        let after02 = try DreamHistory.read(app.home)
        try expect(calledStages == [.increment], "02:00 cross-day skipped redundant zero-delta daily: \(calledStages)")
        try expect(after02.cursor == day2_02 && after02.nextDaily == cal.date(byAdding: .day, value: 1, to: day1)!,
                   "02:00 advanced cursor and nextDaily")
        try expect(reviewPrompts.count == 2 && reviewPrompts[1].contains("Late Night Ship"),
                   "day1 review revised with cross-day increment moment")

        // (C) Missed yesterday (no daily yet) waking at 02:00 MUST still run daily + review for yesterday!
        let missedBase = root.appendingPathComponent("missed-day")
        let missedApp = JarvisStore(dataFolder: missedBase.appendingPathComponent("desktop"))
        let missedLib = MemoryStore(folder: missedBase.appendingPathComponent("memory"))
        missedApp.desk.chats = [ChatLog(entries: [Entry(user: true, text: "Missed day work", time: t19)])]
        var missedHistory = DreamHistory()
        missedHistory.deltaModeEnabled = true
        missedHistory.initialStart = cal.date(byAdding: .day, value: -7, to: day1)!
        missedHistory.cursor = t18
        missedHistory.nextDaily = day1
        try missedHistory.save(missedApp.home)
        var missedStages = [DreamStage]()
        var missedReviews = 0
        var missedRuntimeRef: DreamRuntime?
        let missedEngine = DreamingEngine(book: BriefingStore { _ in missedReviews += 1; return "# Missed Brief" },
            clock: { day2_02 }, sources: { [] }, replay: true, sourceRoot: missedBase, answer: { _ in
                missedStages.append(DreamStage(rawValue: missedRuntimeRef?.running ?? "") ?? .increment)
                return #"{"summary":"ok","edits":[]}"#
            })
        let missedRuntime = DreamRuntime(engine: missedEngine)
        missedRuntimeRef = missedRuntime
        try await missedRuntime.advance(to: day2_02, app: missedApp, library: missedLib)
        let afterMissed = try DreamHistory.read(missedApp.home)
        try expect(missedStages == [.increment, .daily] && missedReviews == 1 && afterMissed.has(.review, day: day1),
                   "missed day without prior daily still runs daily and review: \(missedStages)")
        print("PASS 22:00 evening coalesce, 02:00 cross-day dedup with moment revision, and missed-day fallback")
    }

    static func notifications(_ root: URL) async throws {
        // Verify Dreaming notification improvements:
        // 1. Daytime delivers even when user stepped away (active == false).
        // 2. Nighttime delivers live when user is actively working (active == true) with banner presentation.
        // 3. Nighttime when asleep (active == false) records quietHours and catches up once after 08:00.
        // 4. Relaxed frequency: 30-min spacing, up to 12/day, no 4-hour quiet freeze.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let suite = "local.jarvis.dream2.notif." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var sent = [String]()
        let client = DreamNotifications.Client(
            install: { _ in }, access: { .allowed }, request: { true },
            send: { sent.append($0.identifier) }, activate: {})
        let service = DreamNotifications(client: client, defaults: defaults, calendar: cal)
        let app = JarvisStore(dataFolder: root.appendingPathComponent("notif/desktop"))
        app.homeAccess = .full
        service.attach(app: app)

        // (1) Daytime away (active == false) MUST deliver instead of dropping as .inactive
        let daytimeTodo = JournalTodo(text: "白天离开5分钟的紧急待办", priority: true)
        app.desk.todos = [daytimeTodo]
        let dayDigest = DreamAttention.collect(at: at(27, 12, 6), created: [daytimeTodo.id], notes: [], todos: [daytimeTodo])!
        await service.notifyAttention(dayDigest, app: app, now: at(27, 12, 6), lastInteraction: nil, activity: { _ in false })
        try expect(sent.count == 1 && service.lastCheck?.reason == .sent, "daytime away delivers without inactive drop")

        // (2) Nighttime while actively working (active == true) MUST deliver + allow banner
        let nightWorkMsg = DreamMessage(at: at(27, 23, 15), kind: "suggestion", title: "深夜工作建议", text: "记得提交构建", refs: [], replay: false)
        let nightWorkDigest = DreamAttention.collect(at: at(27, 23, 15), created: [], notes: [nightWorkMsg.id], todos: [])!
        await service.notifyAttention(nightWorkDigest, app: app, now: at(27, 23, 15), lastInteraction: at(27, 23, 10),
                                      messages: [nightWorkMsg], activity: { _ in true })
        try expect(sent.count == 2 && service.presentation(token: sent[1], now: at(27, 23, 15)).contains(.banner),
                   "nighttime active working delivers with banner")

        // (3) Nighttime while asleep (active == false) stays quiet, then catches up once after 08:00
        let sleepMsg = DreamMessage(at: at(28, 1, 30), kind: "suggestion", title: "凌晨提醒", text: "早上确认接口", refs: [], replay: false)
        let sleepDigest = DreamAttention.collect(at: at(28, 1, 30), created: [], notes: [sleepMsg.id], todos: [])!
        await service.notifyAttention(sleepDigest, app: app, now: at(28, 1, 30), lastInteraction: nil,
                                      messages: [sleepMsg], activity: { _ in false })
        try expect(sent.count == 2 && service.lastCheck?.reason == .quietHours, "nighttime asleep stays quiet")

        var history = DreamHistory()
        history.attention = [nightWorkDigest, sleepDigest]
        try expect(history.pendingNighttimeAttention(at: at(28, 7, 55), calendar: cal, delivered: service.deliveredMessageIDs) == nil,
                   "no catch-up before 08:00")
        let catchUp = history.pendingNighttimeAttention(at: at(28, 8, 5), calendar: cal, delivered: service.deliveredMessageIDs)
        try expect(catchUp?.id == sleepDigest.id && catchUp?.notes == [sleepMsg.id],
                   "morning catch-up picks only undelivered overnight digest")
        await service.notifyAttention(catchUp!, app: app, now: at(28, 8, 5), lastInteraction: nil,
                                      messages: [sleepMsg], activity: { _ in false })
        try expect(sent.count == 3, "morning catch-up delivered after 08:00")
        try expect(history.pendingNighttimeAttention(at: at(28, 8, 6), calendar: cal, delivered: service.deliveredMessageIDs) == nil,
                   "morning catch-up fires only once")

        // A late, already-delivered digest must not suppress an earlier missed one.
        let earlyTodo = JournalTodo(text: "Earlier task", priority: true)
        let early = DreamAttention.collect(at: at(27, 22, 5), created: [earlyTodo.id], notes: [], todos: [earlyTodo])!
        var split = DreamHistory()
        split.attention = [early, nightWorkDigest]
        let mixed = split.pendingNighttimeAttention(at: at(28, 15), calendar: cal, delivered: service.deliveredMessageIDs)
        try expect(mixed?.id == early.id && mixed?.created == [earlyTodo.id], "late wake, earlier missed but newer delivered")
        try expect(split.pendingNighttimeAttention(at: at(29, 8), calendar: cal, delivered: []) == nil, "no stale previous night")

        let isolatedName = "local.jarvis.merge." + UUID().uuidString
        let isolated = UserDefaults(suiteName: isolatedName)!
        defer { isolated.removePersistentDomain(forName: isolatedName) }
        var tokens: [String] = []
        var failOnce = true
        let probe = DreamNotifications.Client(install: { _ in }, access: { .allowed }, request: { true },
            send: { request in
                if failOnce { failOnce = false; throw Failure(check: "injected failure") }
                tokens.append(request.identifier)
            }, activate: {})
        let local = DreamNotifications(client: probe, defaults: isolated, calendar: cal)
        app.desk.todos = [earlyTodo]
        split.attention = [early, sleepDigest]
        let merged = split.pendingNighttimeAttention(at: at(28, 8), calendar: cal, delivered: [])!
        for i in 0...1 {
            await local.notifyAttention(merged, app: app, now: at(28, 8), lastInteraction: nil, messages: [sleepMsg])
            if i == 0 { try expect(local.deliveredMessageIDs.isEmpty, "submission failure cannot consume merged IDs") }
        }
        let restored = DreamNotifications(client: probe, defaults: isolated, calendar: cal)
        restored.attach(app: app)
        try expect(tokens.count == 1 && restored.deliveredMessageIDs == Set([early.id, sleepDigest.id]), "persist all IDs")
        restored.open(token: tokens[0])
        try expect(app.dreamMessageID == early.id && app.dreamFeaturedTodo == earlyTodo.id, "tap opens the card containing the featured task")
        split.attention?[1].read = at(28, 8, 1)
        try expect(split.pendingNighttimeAttention(at: at(28, 9), calendar: cal, delivered: restored.deliveredMessageIDs) == nil,
                   "reading newest card does not resend older cards")

        let freshTodo = JournalTodo(text: "Daytime task", priority: true)
        app.desk.todos.append(freshTodo)
        let fresh = DreamAttention.collect(at: at(28, 8, 1), created: [freshTodo.id], notes: [], todos: [freshTodo])!
        split.attention?.append(fresh)
        await restored.notifyAttention(fresh, app: app, now: at(28, 8, 1), lastInteraction: nil)
        let later = DreamNotifications(client: probe, defaults: isolated, calendar: cal)
        later.pruneDeferred(split.attention ?? [], at: at(28, 8, 30))
        try expect(!later.canCatchUp(at: at(28, 8, 29)) && later.canCatchUp(at: at(28, 8, 30)), "spacing after catch-up")
        let delayed = split.pendingNighttimeAttention(at: at(28, 8, 30), calendar: cal,
            delivered: later.deliveredMessageIDs, deferred: later.deferredDaytimeIDs)
        try expect(delayed?.id == fresh.id, "daytime event retained across restart during cooldown")
        await later.notifyAttention(delayed!, app: app, now: at(28, 8, 30), lastInteraction: nil)
        try expect(tokens.count == 2 && later.deferredDaytimeIDs.isEmpty, "send deferred event just once")

        let library = MemoryStore(folder: root.appendingPathComponent("notif/frozen"))
        let frozen = MemoryRecord(title: "Frozen", body: "fixture", category: .tasks, frozenAt: at(28, 8))
        try expect(library.commitConsolidation([frozen]) && library.records.isEmpty && library.allRecords.contains { $0.id == frozen.id }, "frozen fixture")
        app.assistantLibrary = library
        let secret = JournalTodo(text: "Suppressed frozen mirror", priority: true)
        app.desk.todos = [secret]
        app.desk.taskPairs = [TaskPair(frozen, todo: secret.id, fromTodo: false)]
        let privateNote = DreamMessage(at: at(28, 9), kind: "suggestion", title: "hidden", text: "hidden", todo: secret.id, refs: [], replay: false)
        let secretDigest = DreamAttention.collect(at: at(28, 9), created: [secret.id], notes: [privateNote.id], todos: [secret])!
        await later.notifyAttention(secretDigest, app: app, now: at(28, 9), lastInteraction: nil, messages: [privateNote])
        try expect(tokens.count == 2 && later.lastCheck?.reason == .nothingNew, "frozen task and suggestion hidden")
        try expect(BriefingStore.Failure.from(ModelInputHooks.Blocked()).dreamReason == "hook_blocked", "distinguish local block from model errors")
        print("PASS mixed overnight delivery, late wake, restart, click routing, submission rollback, daytime retry, frozen task privacy")

        // (4) Relaxed frequency: 30-min spacing, no 4-hour freeze, up to 12/day
        for i in 1..<12 {
            let t = at(28, 8, 5).addingTimeInterval(Double(i) * 1800)
            let todo = JournalTodo(text: "第 \(i + 1) 条提醒", priority: true)
            app.desk.todos.append(todo)
            let d = DreamAttention.collect(at: t, created: [todo.id], notes: [], todos: [todo])!
            await service.notifyAttention(d, app: app, now: t, lastInteraction: nil, activity: { _ in false })
        }
        try expect(sent.count == 14, "all 12 alerts on day 28 delivered (2 prior + 12 today = 14)")
        let thirteenthTodo = JournalTodo(text: "第 13 条应被限流", priority: true)
        app.desk.todos.append(thirteenthTodo)
        let thirteenth = DreamAttention.collect(at: at(28, 16, 0), created: [thirteenthTodo.id], notes: [], todos: [thirteenthTodo])!
        await service.notifyAttention(thirteenth, app: app, now: at(28, 16, 0), lastInteraction: nil, activity: { _ in false })
        try expect(sent.count == 14 && service.lastCheck?.reason == .limited, "13th daily alert capped at 12/day")
        print("PASS daytime away delivery, nighttime active vs asleep catch-up, and 12/day 30m frequency")
    }

    static func manifest(_ root: URL) throws {
        let home = root.appendingPathComponent("manifest/desktop")
        let rows = (0..<1674).map(row)
        var history = DreamHistory()
        let first = try DreamManifest.sync(home: home, at: now, rows: rows, seen: [:], phase: "start")
        for row in rows.dropLast(50) { history.seen[row.ref] = history.stamp(for: row) }
        let last = try DreamManifest.sync(home: home, at: now, rows: rows, seen: history.seen, phase: "end")
        let file = DreamManifest.path(home)
        try expect(first.pending == 1674 && last.pending == 50, "scan counts")
        try expect(try scalar(file, "SELECT pending FROM scans") == 1674, "legacy start retained")
        for (phase, count) in [("start", 1674), ("end", 50)] {
            try expect(try scalar(file, "SELECT pending FROM scan_phases WHERE phase='\(phase)'") == count,
                       "stored \(phase)")
        }
        print("PASS manifest preserves both phases at identical timestamp")
    }

    static func tickets(_ root: URL) async throws {
        let event = row(4)
        let index = try DreamDeltaIndex.build(rows: [event], deltas: [
            .init(ref: event.ref, source: event.source, occurred: event.date, discovered: now, changeKind: .new,
                  isLate: false, signature: DreamStamp.signature(event), revision: nil)
        ], end: now, coverage: [])
        defer { index.cleanUp() }
        for stage in [DreamStage.increment, .daily, .late] {
            let ticket = DreamCompletion(home: root.appendingPathComponent("tickets/desktop"), kind: .organize,
                                         identity: stage.rawValue)
            let trace = try await ticket.perform("VALID_SUBMISSION", corpus: [], stage: stage, deltaMode: true,
                softDeadlineSeconds: 300, deltaRefs: [event.ref], deltaIndex: index, allowed: { true }) {
                _, trace in trace
            }
            let state = try ticket.read()
            try expect(trace.audit?.readEvents == [event.ref], "real delta MCP event read for \(stage.rawValue)")
            try expect(trace.tools.contains("dream_complete") && state.accepted != nil && state.outcomes?.count == 1
                && state.outcomes?.first?.number == 1 && state.outcomes?.first?.result == "accepted"
                && state.outcomes?.first?.receiptStatus == "accepted", "non-initial ticket \(stage.rawValue)")
        }
        print("PASS mock CLI and real MCP completion outcomes for increment, daily and late")
    }
}
