import Foundation

enum JarvisModel {
    static let options = ["--model", "gpt-6.3-astra", "-c", "model_reasoning_effort=\"high\""]
}

/// One profile, one fixed initial window. Only opaque references, revisions and counts
/// are checkpointed. Connector cursors are independent of this job.
@MainActor final class DreamingEngine {
    typealias Object = [String: Any]
    #if JARVIS_SANDBOX
    static let shared = DreamingEngine(clock: { SandboxRuntime.shared.now() })
    #else
    static let shared = DreamingEngine()
    #endif
    let answer: ((String) async throws -> String)?
    var weeklyAnswer: ((String) async throws -> String)?
    let replay: Bool
    var sourceRoot: URL?
    var sessionRoot: URL?
    let clock: () -> Date
    let book: BriefingStore
    let loadSources: () -> Set<String>
    let pageBytes: Int
    let initialDays: Int?
    private(set) var retryAfter = Date.distantPast
    private var reviews = Set<BriefingKey>()
    private var unchangedReviews = [BriefingKey: UUID]()
    var reviewTraces = [BriefingKey: DreamTrace]()
    private(set) var job: Task<Void, Never>?
    private(set) var failure: String?
    private var activity:FirstDreamActivity?

    init(
        book: BriefingStore? = nil, pageBytes: Int = 330_000, clock: @escaping () -> Date = Date.init,
        sources: (() -> Set<String>)? = nil,
        replay: Bool = false, initialDays: Int? = nil, sourceRoot: URL? = nil,
        answer: ((String) async throws -> String)? = nil
    ) {
        self.replay = replay
        self.initialDays = initialDays
        self.sourceRoot = sourceRoot
        self.book = book ?? .shared
        self.pageBytes = pageBytes
        self.clock = clock
        self.answer = answer
        self.loadSources =
            sources ?? {
                Set(ConnectorHub.shared.items.filter{ $0.dreamEnabled && $0.local == nil }.map(\.id)).union(["audio"])
            }
    }

    private struct Checkpoint: Codable {
        var start, end: Date
        var status = "waiting"
        var fullHistoryStart:Date?
        var distribution:FirstDistribution?
        var discovery:FirstDreamProgress?
        var sources = [String]()
        var unavailable = [String]()
        var excluded = [String]()
        var undated = [String: Int]()
        var counts = [String: Int]()
        var clipped = 0
        var seen = Set<String>()
        var created = [String: String]()
        var todos = 0
        var conflicts = 0
        var pages = 0
        var processed = 0
        var report: Object {
            [
                "status": status, "start": start.formatted(.iso8601), "end_exclusive": end.formatted(.iso8601),
                "sources": sources, "unavailable": unavailable, "excluded": excluded, "undated": undated,
                "events": counts, "clipped": clipped, "processed": processed, "pages": pages,
                "created_memories": created.count, "created_todos": todos, "preserved_existing": conflicts,
            ]
        }
        static func load(_ file: URL) throws -> Self? {
            do {
                let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
                guard DreamSetup.days(from: value.start, to: value.end) != nil else {
                    throw MemoryTools.Issue.unavailable
                }
                return value
            } catch let e as CocoaError where e.code == .fileReadNoSuchFile { return nil }
        }
        func save(_ file: URL) throws {
            let fm = FileManager.default
            let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: temp) }
            let data = try JSONEncoder().encode(self)
            guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]),
                try Data(contentsOf: temp) == data, rename(temp.path, file.path) == 0
            else { throw MemoryTools.Issue.unavailable }
        }
    }

    struct FirstDistribution:Codable {
        var recent:Int
        var earlier:Int
        var recentThrough:Int
        var pageCount:Int
        var days:Int
    }
    struct FirstProgress {
        var total, processed, pages, created: Int
        var missing: [String]
        var distribution:FirstDistribution?=nil
        var discovery:FirstDreamProgress?=nil
        func detail(_ en:Bool)->String? {
            if let discovery {return discovery.detail(en)}
            guard let d=distribution,d.pageCount>0 else{return nil}
            if pages>=d.pageCount {
                if !missing.isEmpty {return en ? "Waiting for sources":"等待资料来源恢复"}
                return en ? "Finishing" : "正在核对与汇总"
            }
            return pages < d.recentThrough
                ? (en ? "Organizing recent activity" : "正在整理近期资料")
                : (en ? "Organizing earlier history" : "正在整理更早的资料")
        }
    }
    func firstProgress(_ home: URL, supplement:Bool=false) throws -> FirstProgress? {
        let file = DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent(supplement ? "supplement-v1.json":"initial-v1.json")
        guard let data = try Checkpoint.load(file) else { return nil }
        var coverage=data.discovery
        if let activity,activity.home==home,let saved=coverage {coverage=activity.addingLiveCounts(to:saved)}
        return FirstProgress(
            total: data.counts.values.reduce(0, +), processed: data.processed, pages: data.pages,
            created: data.created.count, missing: data.unavailable,distribution:data.distribution,discovery:coverage)
    }
    // Existing users resume a fixed checkpoint. An empty legacy waiting state is
    // not evidence that a new user has chosen to start.
    func selection(_ home: URL) throws -> DreamSetup {
        let file = DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("initial-v1.json")
        if let saved = try Checkpoint.load(file),
            saved.status != "waiting" || saved.processed > 0 || !saved.seen.isEmpty
        {
            let authorization=try DreamSetup.load(home)
            if authorization.runID != nil || (authorization.stage == .deferred && saved.status != "completed") {return authorization}
            return DreamSetup(
                stage: .authorized, days: DreamSetup.days(from: saved.start, to: saved.end), chosenAt: saved.end)
        }
        if let initialDays {
            guard [7, 30].contains(initialDays) else { throw MemoryTools.Issue.invalidArguments }
            return DreamSetup(stage: .authorized, days: initialDays)
        }
        let choice=try DreamSetup.load(home)
        // On upgrade, a legacy automatic 30-day preference without any progress
        // is not evidence that the person approved a full-history import.
        if choice.stage == .authorized && choice.runID == nil && choice.days == 30 && !replay && answer == nil {
            return DreamSetup()
        }
        return choice
    }
    func startIfReady(app: JarvisStore, memories: MemoryStore) {
        guard app.homeAccess == .full, app.account?.signedIn == true, app.pending == nil,
            ConnectorHub.shared.lastRefresh != nil, !ConnectorHub.shared.refreshing,
            job == nil, clock() >= retryAfter
        else { return }
        do { _ = try command("dream_first", args: [:], app: app, memories: memories) } catch {
            failure = "checkpoint_unavailable"
            retryAfter = clock().addingTimeInterval(1200)
        }
    }

    func command(_ name: String, args: Object, app: JarvisStore, memories: MemoryStore, through: Date? = nil) throws
        -> Object
    {
        guard app.homeAccess == .full else { throw MemoryTools.Issue.unavailable }
        try AssistantChannel.validate(name, args)
        if name == "review_generate" || name == "review_status" {
            return try review(name, args, app, memories, through: through)
        }
        guard ["dream_status", "dream_first"].contains(name) else { throw MemoryTools.Issue.invalidArguments }
        let file = app.home.deletingLastPathComponent().appendingPathComponent("dreaming/initial-v1.json")
        let prior = try Checkpoint.load(file)
        let selectionState = try selection(app.home)
        guard let days = selectionState.days else {
            return [
                "status": "needs_selection", "days": DreamSetup.defaultDays,
                "deferred": selectionState.stage == .deferred,
            ]
        }
        var receipt = prior?.report ?? ["status": "not_started"]
        receipt["days"] = days
        if name == "dream_status", let ledger = try? DreamHistory.read(app.home) {
            if let start = ledger.initialStart {
                receipt["history_start"] = start.formatted(.iso8601)
                if let end = prior?.end {
                    receipt["history_days"] = Int((end.timeIntervalSince(start) / 86400).rounded())
                }
            }
            receipt["held_events"] = ledger.heldRefs?.count ?? 0
            receipt["pending_events"] = ledger.pendingCount
            receipt["indexed_events"] = ledger.indexedCount
            receipt["timeline_cursor"] = ledger.cursor?.formatted(.iso8601)
            receipt["latest_scan"] = ledger.lastScan?.formatted(.iso8601)
            receipt["unread"] = ledger.messages.filter { $0.resolved == nil }.count
            receipt["latest_error"] = ledger.lastError
            receipt["ingestion_issues"] = ledger.scanMissing
            receipt["runs"] = ledger.entries.suffix(16).map { r in
                [
                    "kind": r.stage.rawValue, "start": r.start.formatted(.iso8601), "end": r.end.formatted(.iso8601),
                    "events": r.count, "memory_creates": r.inserted.count, "updates": r.updated.count,
                    "todo_changes": r.addedTodos + r.changedTodos,
                ] as Object
            }
        }
        if let saved=prior?.discovery {
            let plan = activity?.home==app.home ? (activity?.addingLiveCounts(to:saved) ?? saved):saved
            receipt["retrieval_calls"]=plan.queries ?? 0
            receipt["phase"]=plan.phase.rawValue
            receipt["indexed_events"]=plan.indexed
            receipt["recent_events"]=plan.recent
            receipt["retrieved_events"]=plan.retrieved
            receipt["draft_changes"]=plan.proposed
            receipt["batch_saves"]=plan.batches ?? 0
            receipt["written_memories"]=plan.written ?? 0
            receipt["possible_duplicates"]=plan.pairs ?? 0
        }
        if job != nil {
            receipt["status"] = "running"
            return receipt
        }
        if prior?.status == "completed" {
            retryAfter = .distantFuture
            return receipt
        }
        if let failure {
            receipt["error"] = failure
            receipt["status"] = "failed"
        } else if prior?.status == "running" {
            receipt["status"] = "interrupted"
        }
        if name == "dream_status" { return receipt }
        if FileManager.default.fileExists(
            atPath: file.deletingLastPathComponent().appendingPathComponent("paused").path)
        {
            return ["status": "paused"]
        }
        guard !app.storageProblem, !memories.error else { throw MemoryTools.Issue.unavailable }
        failure = nil
        let end = clock()
        let selection = loadSources()
        if let confirmed=selectionState.confirmedIDs {
            guard Set(confirmed)==selection,
                  selectionState.scopeRevision == DreamSetup.fingerprint(selection,root:app.home.deletingLastPathComponent()),
                  selectionState.accountStamp == app.dreamAccountStamp else {
                try DreamSetup.save(days:nil,home:app.home)
                app.firstDream = try DreamSetup.load(app.home)
                app.firstRunning = false
                app.flash(app.t("来源或账号已变化，请重新核对首次 Dream。","Review First Dream again after the account or sources changed."))
                return ["status":"needs_selection"]
            }
        }
        job = Task {
            defer {
                job = nil
                retryAfter = clock().addingTimeInterval(1200)
            }
            do {
                let folder = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let lock = open(
                    folder.appendingPathComponent("initial.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
                guard lock >= 0 else { throw MemoryTools.Issue.unavailable }
                defer { close(lock) }
                guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                    failure = "already_running"
                    return
                }
                var state =
                    try Checkpoint.load(file)
                    ?? Checkpoint(start: end.addingTimeInterval(-DreamSetup.span(days)), end: end)
                guard state.status != "completed" else { return }
                if state.status == "waiting" && state.seen.isEmpty {
                    state = Checkpoint(start: end.addingTimeInterval(-DreamSetup.span(days)), end: end)
                }
                try await organize(&state, file, selection, app, memories)
            } catch is CancellationError {
                failure = nil
            } catch is ModelInputHooks.Blocked {
                failure = "hook_blocked"
            } catch WorkIssue.contentRestricted {
                failure = "content_restricted"
            } catch WorkIssue.authorization {
                failure = "authorization"
            } catch let interruption as DreamInterruption {
                failure = interruption.rawValue
            } catch let e as DreamCompletion.Problem { failure = e.rawValue } catch let e as AssistantEdits.Failure {
                failure = e.rawValue
            } catch let e as MemoryTools.Issue {
                failure = e.rawValue
            } catch { failure = "generation_or_storage_failed" }
        }
        receipt["status"] = "running"
        receipt["error"] = nil
        return receipt
    }

    private func organize(
        _ state: inout Checkpoint, _ file: URL, _ selection: Set<String>, _ app: JarvisStore, _ library: MemoryStore
    ) async throws {
        let root = sourceRoot ?? app.home.deletingLastPathComponent()
        let project = app.evidenceProject
        let sessionRoot = self.sessionRoot
        let setup = try DreamSetup.load(app.home)
        let includeEarlier = !replay && setup.runID != nil && initialDays == nil
        state.distribution=nil
        if includeEarlier {
            state.discovery=FirstDreamProgress()
            state.pages=0
            state.processed=0
        }
        let window = state.start
        let floor = includeEarlier ? Date.distantPast : window
        let end = state.end
        if includeEarlier {
            state.status="running"
            try state.save(file)
            #if !JARVIS_MEMORY_TEST && !JARVIS_ASSISTANT_FIXTURE && !JARVIS_PREVIEW && !JARVIS_SANDBOX
            if self === DreamingEngine.shared && selection.contains(RecordingSync.id) {
                RecordingSync.shared.tick(hub:ConnectorHub.shared,app:app)
            }
            #endif
        }
        let inputs = try await Task.detached(priority: .utility) {
            try DreamInputs.joined(
                root: root, sources: selection, start: floor, end: end, project: project, sessionRoot: sessionRoot)
        }.value
        let start = min(state.fullHistoryStart ?? window,inputs.rows.first?.date ?? window)
        if includeEarlier { state.fullHistoryStart = start }
        func stillEnabled() throws {
            try Task.checkCancellation()
            guard app.homeAccess == .full, loadSources() == selection else { throw MemoryTools.Issue.unavailable }
        }
        try stillEnabled()
        state.excluded = selection.contains("wechat") && !WeChatSnapshot.permitted(root) ? ["wechat"] : []
        state.sources = selection.union(["jarvis", "notes", "todos"]).subtracting(state.excluded).sorted()
        state.unavailable = includeEarlier ? inputs.unavailable.filter{$0 != RecordingSync.id}:inputs.unavailable
        state.clipped = inputs.clipped
        state.undated = inputs.undated
        state.counts = Dictionary(grouping: inputs.rows, by: \.source).mapValues(\.count)
        if inputs.rows.isEmpty && state.seen.isEmpty && state.status != "waiting" {
            state.status = "partial"
            try state.save(file)
            return
        }
        if inputs.rows.isEmpty && state.seen.isEmpty {
            state.status = "waiting"
            try state.save(file)
            return
        }
        state.status = "running"
        try state.save(file)
        let home = app.home
        var history = try DreamHistory.read(home)
        let previous = history.seen
        _ = try await Task.detached(priority: .utility) {
            try DreamManifest.sync(home: home, at: end, rows: inputs.rows, seen: previous)
        }.value
        history.initialStart = start
        if includeEarlier {
            try await initializeTimeline(&state,file,inputs,setup,history,app,library,selection:selection)
            return
        }
        let committedPages = history.entries.filter { $0.stage == .initial && $0.start == start && $0.end == end }
        if committedPages.count > state.pages {
            state.seen.formUnion(history.seen.keys)
            state.pages = committedPages.count
            state.processed = state.seen.count
            state.todos = committedPages.reduce(0) { $0 + $1.addedTodos }
            state.conflicts = committedPages.reduce(0) { $0 + $1.preserved }
            let ids = Set(committedPages.flatMap(\.inserted))
            for item in library.allRecords where ids.contains(item.id.uuidString) {
                state.created[item.id.uuidString] = AssistantEdits.revision(item)
            }
        }
        // Keep exact page boundaries and chronology. Encoding every row on the UI
        // thread would otherwise stall first-run controls for large sources.
        let priorSeen=state.seen, logged=history, limit=pageBytes
        let planned=try await Task.detached(priority:.utility) {
            let rows=inputs.rows.filter {
                !logged.isSuspended($0.ref)
                    && (logged.seen[$0.ref] != nil ? logged.isNew($0) : !priorSeen.contains($0.ref))
                    && $0.date >= start && $0.date < end
            }
            return try Self.pages(rows,limit:limit)
        }.value
        try stillEnabled()
        var pages=planned
        state.distribution=FirstDistribution(recent:inputs.rows.count,earlier:0,
            recentThrough:state.pages+pages.count,pageCount:state.pages+pages.count,
            days:DreamSetup.days(from:window,to:end) ?? DreamSetup.defaultDays)
        try state.save(file)
        var pageIndex = 0
        while pageIndex < pages.count {
            try stillEnabled()
            let page = pages[pageIndex]
            var session = DreamPass(
                app, library, stage: .initial, start: start, end: end, replay: replay, rows: page, history: history,
                answer: answer
            ) {
                self.loadSources() == selection
            }
            session.guidance = DreamPass.firstFocus
            let draft: DreamPass.Draft
            do {
                draft = try await session.prepare()
            } catch is DreamPromptBudget.Split where page.count > 1 {
                pages.replaceSubrange(pageIndex...pageIndex, with:Self.halves(page))
                let count = state.pages + pages.count - pageIndex
                state.distribution=FirstDistribution(recent:inputs.rows.count,earlier:0,
                    recentThrough:count,pageCount:count,days:DreamSetup.days(from:window,to:end) ?? DreamSetup.defaultDays)
                try state.save(file)
                continue
            }
            pageIndex += 1
            try stillEnabled()
            let (committed, receipt, _) = try session.install(draft, all: page, unavailable: inputs.unavailable)
            history = committed
            state.seen.formUnion(page.map(\.ref))
            state.processed = state.seen.count
            state.pages += 1
            for id in receipt.inserted + receipt.updated {
                if let row = library.allRecords.first(where: { $0.id.uuidString == id }) {
                    state.created[id] = AssistantEdits.revision(row)
                }
            }
            state.todos += receipt.addedTodos
            state.conflicts += receipt.preserved
            try state.save(file)
            await Task.yield()
        }
        try stillEnabled()
        if state.unavailable.isEmpty {
            // A page boundary is a transport detail. Reconcile the full initial
            // window once, including earlier requests and their later outcomes.
            let auditKey = "first-synthesis-v1/" + String(end.timeIntervalSince1970)
            if state.pages > 1, inputs.rows.contains(where: { !history.held($0) }),
                !history.entries.contains(where: { $0.auditKey == auditKey })
            {
                var audit = DreamPass(
                    app, library, stage: .audit, start: start, end: end,
                    replay: replay, rows: [], history: history, firstWindow: true, answer: answer
                ) { self.loadSources() == selection }
                audit.guidance = DreamPass.firstFocus + "\n" + """
                    首次追溯的全局收尾。不要逐页重复，先跨页搜索任务后续回执，对同一目标的不同阶段去重。
                    核对谁承诺了什么、谁已收到、什么在等待前置条件。优先更正旧状态和分级。
                    摘要列当前最重要的方向、下一步、需核实和无需再催的事项。避免新增已记录的时间线节点。
                    """
                audit.lookupOnly = inputs.rows.filter { !history.isNew($0) && !history.held($0) && !history.isSuspended($0.ref) }
                var final = try await audit.prepare()
                try stillEnabled()
                final.entry.auditKey = auditKey
                let (result, _, _) = try audit.install(final, all: [], unavailable: [])
                history = result
            }
            if history.entries.contains(where: { $0.auditKey == auditKey }) {
                // Also reconstruct the checkpoint after an exit between the atomic
                // graph commit and saving initial-v1.json.
                let completed = history.entries.filter {
                    ($0.stage == .initial && $0.start == start && $0.end == end) || $0.auditKey == auditKey
                }
                let created = Set(completed.flatMap(\.inserted))
                state.created = Dictionary(
                    uniqueKeysWithValues: library.allRecords.compactMap { row in
                        created.contains(row.id.uuidString) ? (row.id.uuidString, AssistantEdits.revision(row)) : nil
                    })
                state.todos = completed.reduce(0) { $0 + $1.addedTodos }
                state.conflicts = completed.reduce(0) { $0 + $1.preserved }
            }
            state.status = "completed"
            let seen = history.seen
            let report = try await Task.detached(priority: .utility) {
                try DreamManifest.sync(home: home, at: end, rows: inputs.rows, seen: seen)
            }.value
            try stillEnabled()
            history = try DreamHistory.read(home)
            history.pendingCount = report.pending
            history.indexedCount = report.stored
            history.cursor = end
            history.nextDaily = Calendar.current.startOfDay(for: end)
            history.initialStart = start
            try history.save(app.home)
            state.seen.removeAll()
        } else {
            state.status = "partial"
        }
        try state.save(file)
    }

    /// The per-record stamp is an ingestion watermark. Only rows returned by the
    /// read-only tools count as model retrievals, even after a successful commit.
    /// User-initiated re-exploration of an already committed, unusually thin pass.
    /// Keep its receipt, scan stamps and every later incremental cursor intact.
    func supplement(_ original:DreamEntry,app:JarvisStore,library:MemoryStore,scope:Set<String>) async throws {
        let home=app.home, folder=DreamHistory.file(home).deletingLastPathComponent()
        let file=folder.appendingPathComponent("supplement-v1.json")
        let lock=open(folder.appendingPathComponent("initial.lock").path,O_CREAT | O_RDWR | O_NOFOLLOW,0o600)
        guard lock>=0 else{throw DreamCompletion.Problem.busy}
        defer{close(lock)}
        guard flock(lock,LOCK_EX | LOCK_NB)==0, job==nil else{throw DreamCompletion.Problem.busy}
        let history=try DreamHistory.read(home)
        var setup=try DreamSetup.load(home)
        guard setup.runID != nil,setup.stage == .authorized, history.cursor != nil,
              app.homeAccess == .full,!library.error,!app.storageProblem,app.pending==nil,
              history.entries.last(where:{$0.stage == .initial})?.id==original.id,
              !scope.isEmpty,scope==loadSources().intersection(Set(setup.confirmedIDs ?? [])) else{
            throw MemoryTools.Issue.unavailable
        }
        let root=sourceRoot ?? home.deletingLastPathComponent()
        let project=app.evidenceProject, sessions=sessionRoot
        setup.scopeRevision=DreamSetup.fingerprint(scope,root:home.deletingLastPathComponent())
        setup.accountStamp=app.dreamAccountStamp
        var state=Checkpoint(start:original.end.addingTimeInterval(-DreamSetup.span(30)),end:original.end)
        state.status="running"
        state.discovery=FirstDreamProgress()
        try state.save(file)
        let inputs=try await Task.detached(priority:.utility) {
            try DreamInputs.joined(root:root,sources:scope,start:.distantPast,end:original.end,project:project,sessionRoot:sessions)
        }.value
        try Task.checkCancellation()
        guard !inputs.rows.isEmpty else{throw MemoryTools.Issue.unavailable}
        state.fullHistoryStart=min(original.start,inputs.rows.first!.date)
        state.counts=Dictionary(grouping:inputs.rows,by:\.source).mapValues(\.count)
        state.sources=scope.sorted()
        state.unavailable=inputs.unavailable
        state.clipped=inputs.clipped
        state.undated=inputs.undated
        try await initializeTimeline(&state,file,inputs,setup,history,app,library,selection:scope,repairOf:original.id)
    }


    private func initializeTimeline(
        _ state:inout Checkpoint, _ file:URL, _ inputs:DreamInputBatch, _ setup:DreamSetup,
        _ history:DreamHistory, _ app:JarvisStore, _ library:MemoryStore, selection:Set<String>, repairOf:UUID?=nil
    ) async throws {
        guard let id=setup.runID, let start=state.fullHistoryStart else { throw MemoryTools.Issue.unavailable }
        let end=state.end, boundary=end.addingTimeInterval(-DreamSetup.span(30))
        let home=app.home
        let key=repairOf.map{"first-supplement/"+$0.uuidString} ?? ("first-index-v1/"+id.uuidString)
        let consent=Set(setup.confirmedIDs ?? [])
        let authorized = {
            !Task.isCancelled && app.homeAccess == .full && self.loadSources().intersection(consent)==selection
                && setup.accountStamp==app.dreamAccountStamp && (try? DreamSetup.load(home))?.runID==id
                && setup.scopeRevision==DreamSetup.fingerprint(selection,root:home.deletingLastPathComponent())
                && !FileManager.default.fileExists(atPath:file.deletingLastPathComponent().appendingPathComponent("paused").path)
        }
        func check() throws {
            try Task.checkCancellation()
            guard authorized() else {throw MemoryTools.Issue.unavailable}
        }
        try check()
        guard state.unavailable.isEmpty || repairOf != nil else {
            state.status="partial"
            try state.save(file)
            return
        }
        let receipt:DreamEntry
        let committed:DreamHistory
        if let saved=history.entries.last(where:{$0.auditKey==key}) {
            // Recover after an interruption between the transaction and the checkpoint.
            receipt=saved
            committed=history
        } else {
            let worker=Task.detached(priority:.utility) {
                let eligible=inputs.rows.filter{ !history.held($0) && !history.isSuspended($0.ref) }
                return try FirstDreamIndex.build(eligible,boundary:boundary,end:end)
            }
            let timeline=try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
            defer {timeline.cleanUp()}
            try check()
            guard !timeline.rows.isEmpty else {throw WorkIssue.contentRestricted}
            var progress=FirstDreamProgress(phase:.exploring,indexed:timeline.rows.count,recent:timeline.recent)
            state.discovery=progress
            try state.save(file)
            let writer=FirstBatchWriter(app:app,library:library,run:key,timeline:timeline,history:history,allowed:authorized)
            var pass=DreamPass(app,library,stage:.initial,start:start,end:end,replay:false,rows:[],
                               history:history,indexed:true,excluding:writer.ids,answer:answer,allowed:authorized)
            let live=FirstDreamActivity(home:home)
            live.writer=writer
            activity=live
            defer {
                activity=nil
                if state.discovery?.phase != .complete {
                    state.discovery?.written=writer.ids.count
                    state.discovery?.batches=writer.batches.count
                    try? state.save(file)
                }
            }
            var round=FirstDreamRound(index:timeline,run:key,activity:live,writer:writer)
            round.plan=FirstDreamReviewPlan.make(writer,pass:pass,review:false)
            pass.discovery=round
            let firstTicket=pass.ticket
            let draft=try await pass.generate()
            try check()
            let draftRefs=Set(draft.entry.trace.audit?.readEvents ?? [])
            // The legacy edits array is a compatibility path for models that
            // returned a final batch at the end of exploration.
            let fallback=(draft.response["edits"] as? [Object] ?? []).compactMap { edit -> Object? in
                guard edit["tool"] as? String=="memory_create",var args=edit["arguments"] as? Object else{return nil}
                args["evidence"]=edit["evidence"]
                return args
            }
            if !fallback.isEmpty {
                _=try writer.write(fallback,read:answer == nil ? draftRefs:Set(draft.index.values.map(\.ref)))
            }
            try check()
            pass=DreamPass(app,library,stage:.initial,start:start,end:end,replay:false,rows:[],
                           history:try DreamHistory.read(home),indexed:true,answer:answer,allowed:authorized)
            let cited=Set(writer.items.flatMap(\.refs))
            let coverageTask=Task.detached(priority:.utility) {
                try timeline.coverage(read:draftRefs,cited:cited)
            }
            round.coverage=try await withTaskCancellationHandler(operation:{try await coverageTask.value},onCancel:{coverageTask.cancel()})
            round.writer=nil
            round.plan=FirstDreamReviewPlan.make(writer,pass:pass,review:true)
            progress.written=writer.ids.count
            progress.batches=writer.batches.count
            progress.pairs=round.plan?.candidates.count
            live.drafted=draftRefs
            progress.queries=draft.entry.trace.audit?.calls.values.reduce(0,+) ?? 0
            progress.retrieved=draftRefs.count
            progress.phase = .reviewing
            progress.proposed=writer.ids.count + draft.creates.filter{$0.0=="todo_create"}.count + ((draft.response["patches"] as? [Object])?.count ?? 0)
            state.discovery=progress
            try state.save(file)
            var handoff=draft.response
            handoff["edits"]=(draft.response["edits"] as? [Object] ?? []).filter{$0["tool"] as? String=="todo_create"}
            handoff["written"]=writer.ids.count
            handoff["next"]=round.plan?.next ?? []
            let bytes=try JSONSerialization.data(withJSONObject:handoff,options:[.sortedKeys,.withoutEscapingSlashes])
            round.draft=String(decoding:bytes,as:UTF8.self)
            var inherited=[String:String]()
            for row in draft.index.values {
                if let ordinal=timeline.offsets[row.ref] {inherited["e\(ordinal+1)"]=row.ref}
            }
            for item in writer.items {
                for ref in item.refs {
                    if let i=timeline.offsets[ref],draftRefs.contains(ref){inherited["e\(i+1)"]=ref}
                }
            }
            round.inherited=inherited
            pass.discovery=round
            var final=try await pass.generate()
            try check()
            progress.retrieved=draftRefs.union(final.entry.trace.audit?.readEvents ?? []).count
            progress.queries=(progress.queries ?? 0)+(final.entry.trace.audit?.calls.values.reduce(0,+) ?? 0)
            let reviewed=Set((final.response["identityReview"] as? [Object] ?? []).compactMap{row -> String? in
                guard let a=row["left"] as? String,let b=row["right"] as? String else{return nil}
                return FirstDreamDecisions.key(a,b)
            })
            progress.pendingPairs=round.plan?.candidates.filter{!reviewed.contains(FirstDreamDecisions.key($0.left,$0.right))}.count
            progress.phase = .saving
            state.discovery=progress
            try state.save(file)
            progress.phase = .complete
            final.entry.discovery=progress
            final.entry.draftTrace=draft.entry.trace
            let chronological=draft.entry.trace.tools+final.entry.trace.tools
            final.entry.trace.addCosts(of:draft.entry.trace)
            final.entry.trace.tools=chronological
            final.entry.sources=state.counts
            final.entry.auditKey=key
            if repairOf != nil {
                // Never commit a supplement that would erase or silently replace the first run.
                try check()
                (committed,receipt,_) = try pass.install(final,all:[],unavailable:state.unavailable)
            } else {
            let stamps = try await Task.detached(priority:.utility) {
                var stamps=[String:DreamStamp]()
                stamps.reserveCapacity(inputs.rows.count)
                for row in inputs.rows {
                    try Task.checkCancellation()
                    stamps[row.ref]=DreamStamp(at:row.date,signature:DreamStamp.signature(row),source:row.source)
                }
                return stamps
            }.value
            try check()
            (committed,receipt,_) = try pass.install(final,all:inputs.rows,unavailable:[],initialStamps:stamps)
            }
            try? firstTicket.clearPending()
        }
        let changed=Set(receipt.inserted+receipt.updated)
        for item in library.allRecords where changed.contains(item.id.uuidString) {
            state.created[item.id.uuidString]=AssistantEdits.revision(item)
        }
        state.discovery=receipt.discovery
        state.processed=receipt.count
        state.todos=receipt.addedTodos
        state.conflicts=receipt.preserved
        state.seen.removeAll()
        if repairOf != nil {
            state.status="completed"
            try state.save(file)
            return
        }
        let seen=committed.seen
        let report=try await Task.detached(priority:.utility) {
            try DreamManifest.sync(home:home,at:end,rows:inputs.rows,seen:seen)
        }.value
        try check()
        var latest=try DreamHistory.read(home)
        latest.indexedCount=report.stored
        latest.pendingCount=report.pending
        latest.cursor=end
        latest.initialStart=start
        latest.nextDaily=Calendar.current.startOfDay(for:end)
        try latest.save(home)
        state.status="completed"
        try state.save(file)
    }


    nonisolated static func halves(_ page:[DreamEvidence]) -> [[DreamEvidence]] {
        let middle = page.count / 2
        return [Array(page.prefix(middle)), Array(page.dropFirst(middle))]
    }

    nonisolated static func pages(_ rows: [DreamEvidence], limit: Int) throws -> [[DreamEvidence]] {
        var pages = [[DreamEvidence]]()
        var page = [DreamEvidence]()
        var bytes = 0
        let encoder=JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        for row in rows {
            try Task.checkCancellation()
            let n = try encoder.encode(row).count + 1
            if !page.isEmpty, bytes + n > limit {
                pages.append(page)
                page = []
                bytes = 0
            }
            page.append(row)
            bytes += n
        }
        if !page.isEmpty { pages.append(page) }
        return pages
    }

    /// The input sections describe evidence presented to the writer, not an inferred
    /// sentence-by-sentence attribution of the generated Markdown.
    private struct ReviewInput {
        var text: String
        var coverage: DailyReviewCoverage
        var digests: [String]
        var keepPrevious: Bool
    }

    private func reviewInput(day: Date, end: Date, stamp: String, sources: Set<String>,
                             batch: DreamInputBatch?, previous: BriefingPage?, history: DreamHistory,
                             app: JarvisStore, library: MemoryStore) -> ReviewInput {
        let interval = day..<end
        let old = previous?.coverage
        var input = batch ?? DreamInputBatch()
        if batch == nil { input.unavailable = Array(sources.union(["jarvis", "notes", "todos"])).sorted() }
        input.rows.removeAll { history.isSuspended($0.ref) }
        let held = input.rows.filter(history.held).count
        input.rows.removeAll(where: history.held)
        let snapshots = DreamCoverageBuilder.summarize(
            sources: sources.union(["jarvis", "notes", "todos"]), batch: input,
            start: day, end: end, previous: old?.sources)
        var degraded = Set(DreamCoverageBuilder.hasDegradation(current: snapshots, previous: old))
        for item in snapshots {
            if item.status == .unavailable || item.status == .revoked { degraded.insert(item.source) }
            if let before = old?.sources[item.source], before.windowStart == day, before.windowEnd <= end,
               item.count < before.count, item.status != .deleted { degraded.insert(item.source) }
        }
        var coverage = DailyReviewCoverage(sources: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.source, $0) }),
                                           sections: [], asOf: end)
        var header = ["\(stamp) · \(TimeZone.current.identifier) · < \(end.formatted(.iso8601))",
                      DreamCoverageBuilder.formatForPrompt(snapshots)]
        if !degraded.isEmpty { header.append("Unavailable or reduced: " + degraded.sorted().joined(separator: ", ")) }
        if held > 0 {
            header.append("Partial day. Explicitly disclose that \(held) events were not available for model review. Do not infer their contents.")
        }
        if let previous {
            header.append(app.t(
                "以下为旧版自动日报。只根据新确认的事实修订或补充。暂不可用、记录减少或资料受限时，保留原来已确认的事实，严禁因缺源删减。明确更正以新证据为准。",
                "Revise the previous automatic report only for newly confirmed facts. Preserve confirmed facts when a source is unavailable, reduced or partial. Correct only with evidence."))
            header.append(previous.body)
        }
        let known = Set(previous?.reviewFactDigests ?? [])
        var observed = Set<String>()
        func changed(_ value: String) -> Bool {
            let digest = String(DreamCompletion.digest(Data(value.utf8)).prefix(32))
            observed.insert(digest)
            return !known.contains(digest)
        }
        // Avoid dropping later high-value facts when one detail will not fit.
        // Leave framing room for the report prompt, truncation notice and receipt.
        var remaining = DreamPromptBudget.pageTarget - header.joined(separator: "\n").utf8.count - 4096
        var lines = [String]()
        var omitted = 0
        func append(_ line: String) -> Bool {
            let bytes = line.utf8.count + 1
            guard bytes <= remaining else { omitted += 1; return false }
            lines.append(line)
            remaining -= bytes
            return true
        }
        let blockedRefs = history.blockedRefs
        var momentRefs = Set<String>(), momentSources = Set<String>()
        var includedSummaries = Set<String>()
        let receipts = history.entries.reversed().filter {
            $0.end > day && $0.start < end && ($0.end <= end || $0.stage == .increment)
                && $0.stage != .initial && $0.stage != .review && $0.synthesisDeclined != true
        }
        for receipt in receipts {
            for moment in receipt.moments where interval.contains(moment.at)
                && Set(moment.refs).isDisjoint(with: blockedRefs) {
                let line = "\(moment.at.formatted(.iso8601)) \(moment.title) \(moment.detail)"
                _ = changed(line)
                if append(line) {
                    momentRefs.formUnion(moment.refs)
                    momentSources.formUnion(moment.sources)
                }
            }
            if receipt.end <= end, !receipt.summary.isEmpty && receipt.held == nil {
                includedSummaries.insert(receipt.summary.trimmingCharacters(in: .whitespacesAndNewlines))
                _ = append("\(receipt.stage.rawValue) \(receipt.summary)")
            }
        }
        if let dailyDigest = history.dailyDigests?[stamp] {
            let trimmed = dailyDigest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let digestRefs = Set(dailyDigest.keyEvents.flatMap(\.refs))
            if !trimmed.isEmpty && !includedSummaries.contains(trimmed) && digestRefs.isDisjoint(with: blockedRefs) {
                let line = "digest \(trimmed)"
                _ = changed(line)
                _ = append(line)
            }
        }
        if !momentRefs.isEmpty {
            coverage.sections.append(.init(heading: "moments", sources: momentSources.sorted(),
                                           refs: momentRefs.sorted(), verifiedAt: end))
        }
        for row in library.records where interval.contains(row.occurred ?? row.updated) || interval.contains(row.updated) {
            let rowRefs = Set(row.evidenceIDs)
                .union(row.exposedSources ?? [])
                .union((row.evidenceQuotes ?? []).compactMap(\.ref))
            guard rowRefs.isDisjoint(with: blockedRefs) else { continue }
            let line = "\(row.category.rawValue) \(row.title) \(row.body.prefix(1400))"
            _ = changed(line)
            _ = append(line)
        }
        for t in app.desk.todos where !history.excludesTodo(t.id)
            && blockedRefs.isDisjoint(with: t.dreamRefs)
            && t.created < end
            && [t.created, t.finished, t.due].compactMap({ $0 }).contains(where: interval.contains) {
            let line = "Todo \(t.text) created \(t.created.formatted(.iso8601)) finished \(t.finished.flatMap{$0<end ? $0.formatted(.iso8601):nil} ?? "-") due \(t.due?.formatted(.iso8601) ?? "-")"
            _ = changed(line)
            _ = append(line)
        }
        var fresh = [DreamEvidence](), prior = [DreamEvidence]()
        for row in input.rows {
            if changed(row.ref + "/" + DreamStamp.signature(row)) { fresh.append(row) } else { prior.append(row) }
        }
        var included = [String](), usedSources = Set<String>()
        for group in [fresh, prior] {
            for row in group.reversed() {
                if append("\(row.date.formatted(.iso8601)) \(row.source) \(row.title) \(row.text)") {
                    included.append(row.ref)
                    usedSources.insert(row.source)
                }
            }
        }
        if !included.isEmpty {
            coverage.sections.append(.init(heading: "events", sources: usedSources.sorted(), refs: included, verifiedAt: end))
        }
        if omitted > 0 { header.insert("Partial coverage. Disclose truncation. Omitted items: \(omitted).", at: 2) }
        let reduced = !degraded.isEmpty || held > 0 || batch == nil
        let newFacts: Bool
        if let previous, previous.reviewFactDigests == nil {
            // A v1 report has no evidence inventory. Only provably later facts justify replacing it during an outage.
            newFacts = input.rows.contains { $0.date >= (previous.autoThrough ?? end) }
                || snapshots.contains { item in old?.sources[item.source].map { item.count > $0.count } ?? false }
        } else {
            newFacts = !observed.isSubset(of: known)
        }
        return ReviewInput(text: (header + lines).joined(separator: "\n"), coverage: coverage,
            digests: (reduced ? observed.union(known) : observed).sorted(),
            keepPrevious: previous != nil && reduced && !newFacts)
    }

    private func review(_ name: String, _ args: Object, _ app: JarvisStore, _ library: MemoryStore, through: Date?)
        throws -> Object
    {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        let stamp = args["day"] as? String ?? f.string(from: clock())
        guard let day = f.date(from: stamp), f.string(from: day) == stamp,
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)
        else { throw MemoryTools.Issue.invalidArguments }
        let end = min(tomorrow, through ?? tomorrow)
        guard day < end else { throw MemoryTools.Issue.invalidArguments }
        let key = BriefingKey(.review, day: day, home: app.home)
        book.load(key)
        let saved = book.pages[key] != nil
        var response: Object = ["day": stamp, "saved": saved]
        if reviews.contains(key) || book.running[key] != nil {
            response["status"] = "running"
        } else if book.issues[key] == .read {
            response["status"] = "unreadable"
        } else if name == "review_generate" && (!saved || args["replace"] as? Bool == true) {
            let sources = loadSources()
            let root = sourceRoot ?? app.home.deletingLastPathComponent()
            let project = app.evidenceProject
            let sessionRoot = self.sessionRoot
            let prior = book.pages[key]
            let oldPage = prior?.id
            if through != nil, let prior, prior.autoThrough == nil {
                response["status"] = "saved"
                response["unchanged"] = true
                unchangedReviews[key] = prior.id
                return response
            }
            unchangedReviews[key] = nil
            reviews.insert(key)
            Task {
                defer { reviews.remove(key) }
                let batch = try? await Task.detached(priority: .utility) {
                    try DreamInputs.joined(
                        root: root, sources: sources, start: day, end: end, project: project, sessionRoot: sessionRoot
                    )
                }.value
                guard app.homeAccess == .full, loadSources() == sources, book.pages[key]?.id == oldPage else {
                    return
                }
                guard let history = try? DreamHistory.read(app.home) else { return }
                let base = prior?.autoThrough == nil ? nil : prior
                let input = reviewInput(day: day, end: end, stamp: stamp, sources: sources, batch: batch,
                                        previous: base, history: history, app: app, library: library)
                if input.keepPrevious, let oldPage {
                    unchangedReviews[key] = oldPage
                    return
                }
                let firstEdition = prior == nil
                let revisionCount = firstEdition ? 0 : (prior?.revisionCount ?? 0) + 1
                let text = input.text
                let permission: @MainActor () -> Bool = {
                    app.homeAccess == .full && self.loadSources() == sources && self.book.pages[key]?.id == oldPage
                        && (through == nil
                            || !FileManager.default.fileExists(
                                atPath: DreamHistory.file(app.home).deletingLastPathComponent()
                                    .appendingPathComponent("paused").path))
                }
                let prompt = BriefingKind.review.prompt(text, english: app.english)
                guard self.answer == nil else {
                    self.book.start(
                        BriefingRequest(key: key, prompt: prompt), autoThrough: through,
                        coverage: input.coverage, isFirstEdition: firstEdition, revisionCount: revisionCount,
                        reviewFactDigests: input.digests, canSave: permission)
                    return
                }
                let task = DreamCompletion(
                    home: app.home, kind: .report,
                    identity: stamp + "/" + (oldPage?.uuidString ?? "new") + "/"
                        + DreamCompletion.digest(Data(text.utf8)))
                let request = BriefingRequest(
                    key: key,
                    prompt:
                        prompt
                        .replacingOccurrences(of: "不使用工具、不查看文件、不执行任何任务", with: "仅用 dream_complete 提交复盘，不查看文件，不执行其他任务")
                        .replacingOccurrences(
                            of: "Do not use tools, inspect files or carry out tasks.",
                            with: "Only submit via dream_complete. Do not inspect files or carry out other tasks.")
                        + app.t("\n区分规划与实际交付。某个架构决策还在讨论，不等于整个项目没有开发。不能根据请求断言完成，也不要对未观察的部分下定论。",
                                "\nWrite the entire report in English. Distinguish proposals from confirmed outcomes. Do not infer completion from a request or a lack of progress from an ongoing design discussion."))
                self.book.start(
                    request,
                    generate: { input in
                        try await task.perform(input, corpus: [], allowed: permission) { body, trace in
                            self.reviewTraces[key] = trace
                            return body
                        }
                    }, autoThrough: through, autoTrace: { through != nil ? self.reviewTraces[key] : nil },
                    afterSave: { try? task.clearPending() }, coverage: input.coverage,
                    isFirstEdition: firstEdition, revisionCount: revisionCount,
                    reviewFactDigests: input.digests, canSave: permission)
            }
            response["status"] = "running"
        } else if let id = unchangedReviews[key], id == book.pages[key]?.id {
            response["status"] = "saved"
            response["unchanged"] = true
        } else if let issue = book.issues[key] {
            response["status"] = "failed"
            response["issue"] = issue.text(app.english)
            if let reason = issue.dreamReason { response["reason"] = reason }
        } else {
            response["status"] = saved ? "saved" : "not_generated"
        }
        return response
    }
}

/// Resolve an opaque source reference without keeping a second copy of the raw text.
extension DreamingEngine {
    static func evidence(_ args: Object, app: JarvisStore, selection: Set<String>? = nil, localDisplay: Bool = false)
        async throws -> Object
    {
        guard app.homeAccess == .full else { throw MemoryTools.Issue.unavailable }
        let marker = args["ref"] as? String
        let ref = marker?.components(separatedBy: "#").last
        let query = args["query"] as? String ?? ""
        let offset = args["offset"] as? Int ?? 0
        let position = args["text_offset"] as? Int
        guard query.count <= 200, (0...1_000_000).contains(offset),
            position == nil || (ref != nil && offset == 0 && position! >= 0),
            ref == nil || ref?.range(of: #"^[a-f0-9]{24}\z"#, options: .regularExpression) != nil
        else { throw MemoryTools.Issue.invalidArguments }
        let initial = try DreamHistory.read(app.home)
        let material = ref.map { initial.seen[$0]?.source == MaterialDream.source
            || initial.revokedRefs?.contains($0) == true } == true || marker?.hasPrefix("materials#") == true
        let queryOnly = args["day"] == nil && ref == nil && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if material || queryOnly {
            let matches = try await MaterialDream.search(app: app, ref: ref, day: args["day"] as? String,
                query: query, offset: offset, position: position, ranked: args["ranked"] as? Bool == true, history: initial)
            return try evidencePage(matches, offset: offset, batch: DreamInputBatch())
        }
        guard position == nil else { throw MemoryTools.Issue.invalidArguments }
        let root = app.home.deletingLastPathComponent()
        let project = app.evidenceProject
        let start: Date
        let end: Date
        if let stamp = args["day"] as? String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd"
            f.isLenient = false
            guard let day = f.date(from: stamp), f.string(from: day) == stamp,
                let next = Calendar.current.date(byAdding: .day, value: 1, to: day)
            else { throw MemoryTools.Issue.invalidArguments }
            start = day
            end = next
        } else {
            guard ref != nil else { throw MemoryTools.Issue.invalidArguments }
            struct Window: Decodable { let start, end: Date;var fullHistoryStart:Date? }
            let date = try DreamHistory.read(app.home).seen[ref!]?.at
            let state = try JSONDecoder().decode(
                Window.self, from: Data(contentsOf: root.appendingPathComponent("dreaming/initial-v1.json")))
            guard DreamSetup.days(from: state.start, to: state.end) != nil else {
                throw MemoryTools.Issue.unavailable
            }
            if let date {
                start = Calendar.current.startOfDay(for: date)
                end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
            } else {
                start = state.fullHistoryStart ?? state.start
                end = state.end
            }
        }
        let current = selection ?? shared.loadSources()
        let sessions = shared.sessionRoot
        let batch = try await Task.detached(priority: .utility) {
            try DreamInputs.joined(
                root: root, sources: current, start: start, end: end, project: project, sessionRoot: sessions)
        }.value
        guard app.homeAccess == .full, selection != nil || current == shared.loadSources() else {
            throw MemoryTools.Issue.unavailable
        }
        var result = [Object]()
        if ref == nil, let day = args["day"] as? String {
            result = try await MaterialDream.search(app: app, ref: nil, day: day, query: query,
                offset: offset, position: nil, history: initial)
        }
        let history = try DreamHistory.read(app.home)
        for row in batch.rows
        where history.revokedRefs?.contains(row.ref) != true && (localDisplay || (!history.held(row) && !history.blocksRead(row.ref))) && (ref == nil || row.ref == ref)
            && (query.isEmpty || row.title.localizedCaseInsensitiveContains(query)
                || row.text.localizedCaseInsensitiveContains(query))
        {
            var item: Object = [
                "ref": row.ref, "source": row.source, "date": row.date.formatted(.iso8601),
                "title": row.title, "text": row.text,
            ]
            if let mine = row.mine { item["mine"] = mine }
            result.append(item)
            if result.count > offset + 6 { break }
        }
        return try evidencePage(result, offset: offset, batch: batch)
    }

    private static func evidencePage(_ result: [Object], offset: Int, batch: DreamInputBatch) throws -> Object {
        var items = [Object]()
        var bytes = 0
        for item in result.dropFirst(offset).prefix(6) {
            let size = try JSONSerialization.data(withJSONObject: item).count
            if bytes + size > 60_000 {
                guard !items.isEmpty else { throw MemoryTools.Issue.unavailable }
                break
            }
            items.append(item)
            bytes += size
        }
        var response: Object = ["items": items, "unavailable": batch.unavailable,
                                 "undated": batch.undated, "clipped": batch.clipped]
        if result.count > offset + items.count { response["next_offset"] = offset + items.count }
        return response
    }
}
