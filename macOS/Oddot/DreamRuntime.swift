import AppKit
import Combine
import Foundation

extension DreamEntry {
    var affectsReview: Bool {
        !inserted.isEmpty || !updated.isEmpty || !moments.isEmpty || addedTodos + changedTodos > 0
            || linked > 0 || mergedIDs?.isEmpty == false || deletedIDs?.isEmpty == false
    }
}

/// Capture only successful, enabled inputs. A hub refresh is not itself a new
/// import. Compare immutable receipts with the last completed scan so changes
/// survive a pause, an active job, a failed pass or relaunch.
struct DreamImports: Sendable {
    static let archives: Set<String> = ["wechat", "wechat-export", "eml", "x"]
    var revisions = [String: String]()
    var wechatTables: [String: String]?

    init(_ items: [ConnectorInfo] = []) {
        for item in items where item.dreamEnabled && !item.issue && item.local == nil && item.id != "oddot" {
            guard let synced = item.lastSync else { continue }
            if item.id == "wechat" {
                guard let inventory = item.wechatInventory else { continue }
                revisions[item.id] = inventory.revision
                wechatTables = inventory.tables
            } else {
                revisions[item.id] = String(synced.timeIntervalSinceReferenceDate)
            }
        }
    }

    func changes(since history: DreamHistory) -> Set<String> {
        Set(revisions.keys.filter { revisions[$0] != history.importRevisions?[$0] })
    }

    func record(in history: inout DreamHistory, missing: [String]) {
        var saved = history.importRevisions ?? [:]
        for (id, revision) in revisions where !missing.contains(id) {
            saved[id] = revision
            if id == "wechat" { history.wechatTables = wechatTables }
        }
        history.importRevisions = saved
    }
}

@MainActor final class DreamRuntime: ObservableObject {
    static let shared = DreamRuntime(engine: .shared)
    let engine: DreamingEngine
    @Published private(set) var history = DreamHistory() {
        didSet {
            historyRevision &+= 1
            loadedSource = nil
        }
    }
    private(set) var historyRevision: UInt64 = 0
    private enum HistorySource: Equatable {
        case missing, file(DreamHistory.FileVersion)
    }
    private var loadedSource: HistorySource?
    private var pendingRead: (version: DreamHistory.FileVersion, job: Task<DreamHistory, Error>)?
    private var starting = false
    @Published private(set) var running: String?
    @Published private(set) var liveStatus: DreamLiveStatus?
    private var usesDelta: Bool {
        history.deltaModeEnabled == true || (history.usesDeltaMode && !engine.replay && engine.answer == nil)
    }
    private func backgroundCandidate(at now: Date) -> DreamDeferredItem? {
        guard usesDelta, let queue = history.backgroundQueue, !queue.isEmpty,
              !DreamSchedulerPolicy.shouldYieldBackground(now: now, nextIncrement: history.nextTrigger,
                  manualPending: manualRequest != nil, userReturned: false, interval: history.period) else { return nil }
        return DreamSchedulerPolicy.shouldRunBackground(queue: queue, recentRuns: history.backgroundRuns ?? [],
            now: now, userIdle: !DreamActivity.active(at: now, lastInteraction: nil),
            eveningWindow: DreamSchedulerPolicy.isEveningWindow(now))
    }
    private func show(_ stage: String, on day: Date?, track: DreamTrack? = nil, revising: Bool = false) {
        running = stage
        liveStatus?.stage = stage
        liveStatus?.activeDay = day
        if let track { liveStatus?.track = track }
        liveStatus?.revisingReview = revising
        liveStatus?.backlogCount = history.backgroundQueue?.count ?? 0
    }
    @Published private(set) var issue: String?
    @Published private(set) var paused = false
    private var task: Task<Void, Never>?
    var busy: Bool { task != nil || running != nil || engine.job != nil }
    #if ODDOT_SANDBOX
    // A scheduled tick queues its task before it publishes a visible stage.
    var sandboxTickActive: Bool { busy }
    #endif
    @Published private(set) var manualRequest: Date?
    var nextTrigger: Date? { history.retry?.next ?? manualRequest?.addingTimeInterval(history.period) ?? history.nextTrigger }
    @discardableResult func markRead(_ id: String, app: OddotStore, dismiss: Bool = false) -> Bool {
        do {
            var current = try DreamHistory.read(app.home)
            guard let i = current.attention?.firstIndex(where: { $0.id == id }) else { return true }
            if current.attention?[i].read == nil { current.attention?[i].read = engine.clock() }
            if dismiss { current.attention?[i].dismissedAt = engine.clock() }
            try current.save(app.home)
            history = current
            return true
        } catch { issue = "storage_error"; return false }
    }
    private var lastTick = Date.distantPast
    private var lastCatchUp = Date.distantPast
    private var lastSweep = Date.distantPast
    private var profile: URL?
    private var cal: Calendar { .current }
    private let hub: ConnectorHub
    private var lastRequestedImports = [String: String]()
    private var activeChatScopes = [String: String]()

    private func chatScopes(_ sources: Set<String>, root: URL) -> [String: String] {
        var scopes = [String: String]()
        for id in sources.intersection(["wechat", "wechat-export"]) {
            scopes[id] = WeChatImportScope.dreamScope(id, root: root)
        }
        return scopes
    }

    private func stillAuthorized(_ sources: Set<String>, app: OddotStore) -> Bool {
        guard !paused, app.homeAccess == .full, sources == engine.loadSources() else { return false }
        guard !activeChatScopes.isEmpty else { return true }
        let root = engine.sourceRoot ?? app.home.deletingLastPathComponent()
        return (!sources.contains("wechat") || WeChatSnapshot.permitted(root))
            && chatScopes(sources, root: root) == activeChatScopes
    }

    init(engine: DreamingEngine, hub: ConnectorHub? = nil) {
        self.engine = engine
        self.hub = hub ?? .shared
    }

    func runNow(app: OddotStore, memories: MemoryStore) {
        if app.needsFirstDream { app.returnToFirstDream(); return }
        guard app.homeAccess == .full else {
            app.flash(app.t("请先在首页允许完全访问。", "Allow Full Access on Home first."))
            return
        }
        if app.pending != nil {
            app.flash(app.t("请等待当前回答结束。", "Wait for the current reply."))
            return
        }
        if paused { setPaused(false, app: app) }
        if hub.lastRefresh == nil || hub.refreshing {
            Task {
                await hub.refreshAndWait()
                tick(app: app, memories: memories, manual: true)
            }
        } else {
            tick(app: app, memories: memories, manual: true)
        }
    }

    nonisolated static func boundary(_ now: Date, calendar: Calendar = .current) -> Date {
        let hour = calendar.component(.hour, from: now)
        return calendar.date(bySettingHour: hour - hour % 2, minute: 0, second: 0, of: now) ?? now
    }
    func load(_ app: OddotStore) {
        do {
            let version = DreamHistory.FileVersion(DreamHistory.file(app.home))
            let value = try DreamHistory.read(app.home)
            install(value, version: version, app: app)
        } catch { failedToLoad(app) }
    }
    private func install(_ value: DreamHistory, version: DreamHistory.FileVersion?, app: OddotStore) {
        let source = version.map(HistorySource.file)
            ?? (FileManager.default.fileExists(atPath: DreamHistory.file(app.home).path) ? nil : .missing)
        if source == nil || source != loadedSource || profile != app.home {
            history = value
            loadedSource = source
        }
        profile = app.home
        updatePauseState(app)
        let code = history.retry?.code ?? history.lastError
        if issue != code { issue = code }
    }
    private func failedToLoad(_ app: OddotStore) {
        // Keep a last-known-good value only within its original profile.
        if profile != app.home {
            history = DreamHistory()
            profile = app.home
        }
        updatePauseState(app)
        if issue != "history_unreadable" { issue = "history_unreadable" }
    }
    private func updatePauseState(_ app: OddotStore) {
        let stopped = FileManager.default.fileExists(atPath: pauseURL(app).path)
        if paused != stopped { paused = stopped }
    }

    /// A view coming back on screen must never replace the scheduler's working
    /// copy, or wait for a large cold ledger to decode on the main actor.
    func refreshForDisplay(_ app: OddotStore) async {
        guard !Task.isCancelled, !busy else { return }
        let home = app.home
        let url = DreamHistory.file(home)
        let version = DreamHistory.FileVersion(url)
        let revision = historyRevision
        if let version, loadedSource == .file(version), profile == home {
            install(history, version: version, app: app)
            return
        }
        // Switching away and back during a cold read should join the same job.
        let job: Task<DreamHistory, Error>
        if let pendingRead, pendingRead.version == version {
            job = pendingRead.job
        } else {
            job = Task.detached(priority: .userInitiated) { try DreamHistory.read(home) }
            if let version { pendingRead = (version, job) }
        }
        let result = await job.result
        if pendingRead?.job == job { pendingRead = nil }
        guard !Task.isCancelled, !busy, revision == historyRevision, home == app.home,
              version == DreamHistory.FileVersion(url) else { return }
        switch result {
        case .success(let value): install(value, version: version, app: app)
        case .failure: failedToLoad(app)
        }
    }
    private func pauseURL(_ app: OddotStore) -> URL {
        DreamHistory.file(app.home).deletingLastPathComponent().appendingPathComponent("paused")
    }
    @discardableResult func setInterval(_ minutes:Int,app:OddotStore)->Bool {
        guard (1...1440).contains(minutes),task==nil,running==nil,engine.job==nil else{return false}
        do {
            var current=try DreamHistory.read(app.home)
            current.intervalMinutes=minutes
            current.manualAnchor=engine.clock()
            try current.save(app.home)
            history=current
            lastTick = .distantPast
            return true
        } catch {issue="storage_error";return false}
    }
    func setPaused(_ value: Bool, app: OddotStore) {
        do {
            let file = pauseURL(app)
            if value {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try Data().write(to: file, options: .atomic)
                task?.cancel()
                engine.job?.cancel()
            } else if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            paused = value
            lastTick = .distantPast
        } catch { issue = "storage_error" }
    }

    @Published private(set) var supplementing=false
    func supplement(_ original:DreamEntry,scope:Set<String>,app:OddotStore,library:MemoryStore) {
        guard !paused,task==nil,engine.job==nil,app.account?.signedIn==true,app.homeAccess == .full else {
            app.flash(app.t("请确认已登录、允许完全访问，并等待当前整理结束。","Sign in, allow Full Access and wait for the current run to finish."))
            return
        }
        supplementing=true
        running="initial"
        task=Task {
            defer {
                task = nil
                supplementing = false
                running = nil
                load(app)
                if !DreamImports(hub.items).changes(since: history).isEmpty { tick(app: app, memories: library) }
            }
            do {
                try await engine.supplement(original,app:app,library:library,scope:scope)
                app.flash(app.t("已补充整理，请在运行记录中核对结果。","Supplement complete. Check Run history."))
            } catch is CancellationError {
            } catch {
                app.flash(app.t("补充整理未完成。请检查来源和账号，已有记忆仍保留。","Supplement incomplete. Check sources and account. Existing memories were retained."))
            }
        }
    }

    /// Called on activation, after connector refresh and by the application's minute clock.
    func tick(app: OddotStore, memories: MemoryStore, manual: Bool = false) {
        // Login, connector refresh and the window can all request the first
        // automatic check together. Re-evaluate current permissions and imports
        // after the background read, leaving explicit user actions synchronous.
        if !manual, profile == nil, self === Self.shared, !busy,
           DreamHistory.FileVersion(DreamHistory.file(app.home)) != nil {
            guard !starting else { return }
            starting = true
            Task {
                await refreshForDisplay(app)
                starting = false
                if profile == app.home, issue != "history_unreadable" { tick(app: app, memories: memories) }
            }
            return
        }
        if profile != app.home || issue == "history_unreadable"
            || paused != FileManager.default.fileExists(atPath: pauseURL(app).path) {
            load(app)
            lastTick = .distantPast
        }
        guard issue != "history_unreadable" else { return }
        let now = engine.clock()
        // Delivery uses saved local references. It needs no login, sync or model quota.
        if profile == app.home, !paused, engine === DreamingEngine.shared, !engine.replay,
           app.homeAccess == .full,
           DreamNotifications.shared.canCatchUp(at: now), now.timeIntervalSince(lastCatchUp) >= 50 || now < lastCatchUp {
            lastCatchUp = now
            Task { [weak self] in await self?.deliverPendingNighttimeAttention(at: now, app: app) }
        }
        guard profile == app.home, !paused, task == nil, engine.job == nil, app.homeAccess == .full,
              app.pending == nil, hub.lastRefresh != nil, !hub.refreshing, !app.storageProblem, !memories.error
        else { return }
        if let setup = app.firstDream, setup.stage != .authorized { return }
        let imports = DreamImports(hub.items)
        let changed = imports.changes(since: history)
        let newImport = changed.contains { imports.revisions[$0] != lastRequestedImports[$0] }
        guard canStart(at: now, manual: manual, newImport: newImport) else { return }
        if history.cursor == nil {
            do {
                guard try engine.selection(app.home).stage == .authorized else { return }
            } catch {
                issue = "checkpoint_unavailable"
                return
            }
        }
        lastRequestedImports = imports.revisions
        lastTick = now
        let wasInitialized = history.cursor != nil
        let recovering = history.retry != nil || history.lastError != nil
        // Keep the original schedule and cursor when resuming a failed run.
        let requested = manual && wasInitialized && !recovering ? now : nil
        manualRequest = requested
        if manual || newImport { running = wasInitialized ? "scan" : "initial" }
        task = Task {
            await DreamResume.$manual.withValue(manual && recovering) {
                await self.runTick(app: app, memories: memories, imports: imports, newImport: newImport, manual: manual, requested: requested,
                                   wasInitialized: wasInitialized, recovering: recovering)
            }
        }
    }

    func canStart(at now: Date, manual: Bool, newImport: Bool = false) -> Bool {
        if manual { return true }
        if let wait = history.retry { return now >= wait.next }
        if newImport && lastTick <= now { return true }
        return now.timeIntervalSince(lastTick) > 50 || (history.nextTrigger.map { $0 <= now && lastTick < $0 } ?? false)
    }

    func recordFailure(_ code: String, app: OddotStore) {
        do {
            var current = try DreamHistory.read(app.home)
            current.lastError = code
            current.retry = DreamRetry.scheduled(code, previous: current.retry, now: engine.clock(), account: app.account)
            try current.save(app.home)
            history = current
            issue = code
            if current.retry == nil { lastTick = engine.clock().addingTimeInterval(550) }
            if current.retry?.count == 2 {
                let hint = DreamInterruption(rawValue: code)?.message(app.english)
                    ?? BriefingStore.Failure.authorization.text(app.english)
                app.flash("Dreaming · " + hint + app.t(" 已保留进度，将自动重试。", " Progress saved. Oddot will retry."))
            }
        } catch { issue = "storage_error" }
    }

    private func runTick(app: OddotStore, memories: MemoryStore, imports: DreamImports, newImport: Bool,
                         manual: Bool, requested: Date?,
                         wasInitialized: Bool, recovering: Bool) async {
        defer {
            running = nil
            manualRequest = nil
            task = nil
            load(app)
            if !wasInitialized && app.firstRunning && history.cursor == nil { app.firstRunning = false }
            // A refresh may have finished while the model was running. Coalesce
            // all such arrivals into one follow-up using the latest receipts.
            if !paused, DreamImports(hub.items).revisions != imports.revisions {
                tick(app: app, memories: memories)
            }
        }
        // At login the app may start before Codex. Probe again on the
        // minute clock, even when the first account snapshot was nil.
        if app.account?.signedIn != true || history.retry != nil || issue == "authorization" {
            await app.loadAccount()
        }
        guard !Task.isCancelled, !paused, app.homeAccess == .full, app.pending == nil else { return }
        guard app.account?.signedIn == true else {
            let unavailable = app.account?.signedIn == nil || WorkBridge.resolve("codex") == nil
            recordFailure(unavailable ? DreamInterruption.startup.rawValue : "authorization", app: app)
            return
        }
        if !manual, history.retry?.code == DreamInterruption.quota.rawValue,
           let account = app.account, !account.unlimited, !account.apiLogin,
           account.limits.contains(where: { $0.remaining == 0 && ($0.reset ?? .distantPast) > engine.clock() }) {
            recordFailure(DreamInterruption.quota.rawValue, app: app)
            return
        }
        await DreamResume.$authorizedProbe.withValue(true) {
            await self.runReady(app: app, memories: memories, imports: imports, newImport: newImport,
                                manual: manual, requested: requested,
                                wasInitialized: wasInitialized, recovering: recovering)
        }
    }
    private func runReady(app: OddotStore, memories: MemoryStore, imports: DreamImports, newImport: Bool,
                          manual: Bool, requested: Date?,
                          wasInitialized: Bool, recovering: Bool) async {
        do {
            var freshFullPass = false
            if !wasInitialized {
                freshFullPass = app.firstDream?.runID != nil && (try? engine.firstProgress(app.home)) == nil
                running = "initial"
                if engine === DreamingEngine.shared, app.firstDream?.runID != nil, manual || newImport || engine.clock() >= engine.retryAfter {
                    app.firstRunning = true
                }
            }
            if manual || newImport || history.retry != nil {
                _ = try engine.command("dream_first", args: [:], app: app, memories: memories)
            } else {
                engine.startIfReady(app: app, memories: memories)
            }
            await engine.job?.value
            try Task.checkCancellation()
            let result = try engine.command("dream_status", args: [:], app: app, memories: memories)
            guard result["status"] as? String == "completed" else {
                if let code = result["error"] as? String { throw RuntimeError.failed(code) }
                return
            }
            load(app)
            guard issue != "history_unreadable" else { return }
            if history.cursor == nil, let raw = result["end_exclusive"] as? String,
                let end = ISO8601DateFormatter().date(from: raw)
            {
                history.cursor = end
                history.nextDaily = cal.startOfDay(for: end)
                guard let days = result["days"] as? Int, [7, 30].contains(days) else {
                    throw RuntimeError.failed("invalid_initial_window")
                }
                history.initialStart = end.addingTimeInterval(-DreamSetup.span(days))
                try history.save(app.home)
            }
            if freshFullPass && history.cursor != nil {
                // A fresh first pass already indexed the complete authorized history.
                // A resumed checkpoint has a fixed, possibly much older, upper bound.
                imports.record(in: &history, missing: result["unavailable"] as? [String] ?? [])
                try history.save(app.home)
            }
            if !wasInitialized && history.cursor != nil && engine === DreamingEngine.shared {
                app.finishFirstNotice()
            }
            // A first pass chooses its end *after* this tick began. Never advance to an
            // earlier instant or synthesize a seconds-long extra pass on completion.
            let now = requested ?? engine.clock()
            let due = history.cursor.map { $0 < history.cutoff(at: now) } ?? false
            let minutes = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
            let scheduled =
                minutes >= 1290 && !history.has(.daily, day: now)
                || minutes >= 1320 && !history.has(.review, day: now)
            let crossedDay = (history.nextDaily.map { $0 < cal.startOfDay(for: now) } ?? false)
                && !(usesDelta && DreamSchedulerPolicy.isEveningWindow(now))
            let scheduledCheck = scheduled && (!cal.isDate(lastSweep,inSameDayAs:now) ||
                cal.component(.hour,from:lastSweep)*60+cal.component(.minute,from:lastSweep)<(minutes>=1320 ? 1320:1290))
            guard (manual && wasInitialized) || !imports.changes(since: history).isEmpty
                || due || scheduledCheck || crossedDay || recovering || history.lastError != nil
                || backgroundCandidate(at: now) != nil else { return }
            let entriesBefore = history.entries.count
            try await advance(to: now, app: app, library: memories, manual: requested != nil, imports: imports,
                              retryManual: manual && recovering && wasInitialized)
            lastSweep = now
            if manual && wasInitialized && engine === DreamingEngine.shared {
                if !history.scanMissing.isEmpty {
                    app.flash(app.t("部分来源暂时无法读取，请在整理记录中查看。", "Some sources were unavailable. Check Dreaming history."))
                } else if history.entries.count == entriesBefore {
                    app.flash(app.t("检查完成，没有需要补充整理的新资料。", "Check complete. No new records to organize."))
                } else {
                    app.flash(app.t("整理完成，可在 Dreaming 查看结果。", "Pass complete. View results in Dreaming."))
                }
            }
        } catch is CancellationError {} catch {
            let code: String
            switch error {
            case is ModelInputHooks.Blocked: code = "hook_blocked"
            case WorkIssue.authorization: code = "authorization"
            case let interruption as DreamInterruption: code = interruption.rawValue
            case let problem as RuntimeError: code = problem.code
            case let problem as DreamCompletion.Problem: code = problem.rawValue
            case let problem as MemoryTools.Issue:
                // A new source can change the authorized set mid-pass. The
                // captured work has stopped, let the follow-up use the new set.
                if problem == .unavailable && DreamImports(hub.items).revisions != imports.revisions { return }
                code = problem.rawValue
            default: code = "model_or_storage_error"
            }
            recordFailure(code, app: app)
        }
    }
    enum RuntimeError: Error {
        case failed(String)
        var code: String {
            switch self {
            case .failed(let code): return code
            }
        }
    }
    func advance(to now: Date, app: OddotStore, library: MemoryStore, manual: Bool = false,
                 imports: DreamImports = DreamImports(), retryManual: Bool = false) async throws {
        load(app)
        guard issue != "history_unreadable", !paused, app.homeAccess == .full,
            let initial = history.initialStart, let prior = history.cursor,
            now >= prior, !app.storageProblem, !library.error
        else { throw MemoryTools.Issue.unavailable }
        let lock = open(
            DreamHistory.file(app.home).deletingLastPathComponent().appendingPathComponent("initial.lock").path,
            O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw RuntimeError.failed("cannot_lock") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RuntimeError.failed("already_running") }
        try app.beginDreamWrites(library)
        defer { app.endDreamWrites(library) }
        let root = engine.sourceRoot ?? app.home.deletingLastPathComponent()
        let sources = engine.loadSources()
        let project = app.evidenceProject
        let sessionRoot = engine.sessionRoot
        activeChatScopes = chatScopes(sources, root: root)
        defer { activeChatScopes = [:] }
        let changed = imports.changes(since: history).intersection(sources)
        let archiveSources = DreamImports.archives.intersection(manual || retryManual ? sources : changed)
        let throughNow = manual || !changed.isEmpty
        let lookback = max(initial, prior.addingTimeInterval(-7 * 86400))
        if manual {
            var persisted = try DreamHistory.read(app.home)
            guard persisted.cursor == prior else { throw RuntimeError.failed("cursor_changed") }
            persisted.manualAnchor = now
            try persisted.save(app.home)
            history = persisted
        }
        guard now > lookback else { return }
        let today = cal.startOfDay(for: now)
        let evening = usesDelta && DreamSchedulerPolicy.isEveningWindow(now)
        liveStatus = DreamLiveStatus(track: evening ? .eveningPublish : .increment,
            stage: "scan", activeDay: today,
            todayFirstReviewDelivered: history.has(.review, day: today), backlogCount: history.backgroundQueue?.count ?? 0)
        defer { liveStatus = nil }
        running = "scan"
        let priorRecording=history.recordingRevision
        let recordingID = "just-press-record"
        // Old checkpoints only tracked the day. A recording stamp alone
        // doesn't mean the outstanding work was caused by a recording.
        var recordingWork = history.pendingRecordings ?? [:]
        if history.pendingRecordings == nil, let pending = history.pendingDays, !pending.isEmpty {
            let recorded = history.seen.values.lazy.filter { $0.source == recordingID }.map {
                Calendar.current.startOfDay(for: $0.at)
            }
            for day in pending.intersection(recorded) {
                let next = cal.date(byAdding: .day, value: 1, to: day)!
                let changes = history.entries.reversed().prefix {
                    !($0.stage == .daily && $0.start == day && $0.finalPage != false)
                }.filter { $0.stage == .late && $0.start < next && $0.end > day }
                guard changes.contains(where: { $0.sources[recordingID] != nil }) else { continue }
                let other = changes.contains { $0.sources.keys.contains { $0 != recordingID } }
                recordingWork[day] = other ? .otherChanges : .waiting
            }
        }
        let deltaScan = usesDelta
        let replayRevision = engine.replay && !deltaScan
        let recordingDays = Set(recordingWork.keys)
        let seen = history.seen
        let (batch, recordingRevision, deferredDays) = try await Task.detached(priority: .utility) {
            var batch=try DreamInputs.joined(
                root: root, sources: sources, start: lookback, end: now, project: project, sessionRoot: sessionRoot)
            let calendar = Calendar.current
            let file = root.appendingPathComponent(recordingID + "/events.sqlite3")
            guard sources.contains(recordingID), !batch.unavailable.contains(recordingID) else {
                return (batch, priorRecording, recordingDays)
            }
            guard FileManager.default.fileExists(atPath: file.path) else {
                // An empty first sync is normal, but a missing database now
                // prevents recovery if we already committed a recording day.
                if !recordingDays.isEmpty { batch.unavailable.append(recordingID) }
                return (batch, priorRecording, recordingDays)
            }
            // A first sync can finish recordings months behind the ordinary seven-day lookback.
            // Preserve the original recording-level watermark for chronological replays.
            let revision = DreamInputs.recordingSignature(root: root).map { signature in
                replayRevision ? signature.split(separator: ".").prefix(2).joined(separator: ".") : signature
            }
            do {
                let changed = revision != nil && revision != priorRecording
                var earlier = [DreamEvidence]()
                var days = recordingDays.filter { !deltaScan && $0 < lookback }
                if changed {
                    earlier = try DreamInputs.earlierRecordings(root: root, before: lookback)
                    // Deferred days fetch their own context when selected. Avoid scanning
                    // every missed recording day before the priority run.
                    if deltaScan {
                        batch.rows.insert(contentsOf: earlier, at: 0)
                        return (batch, revision ?? priorRecording, [])
                    }
                    // The first daily pass and a retry after a failed review
                    // must see the same previously committed context.
                    let firstDay = calendar.startOfDay(for: initial)
                    for row in earlier where row.date >= firstDay && seen[row.ref]?.signature != DreamStamp.signature(row) {
                        days.insert(calendar.startOfDay(for: row.date))
                    }
                }
                var inputs = [Date: Set<String>]()
                if let first = days.min() {
                    for stamp in seen.values where stamp.at >= max(first, initial) && stamp.at < lookback {
                        let day = calendar.startOfDay(for: stamp.at)
                        if days.contains(day), let source = stamp.source, source != recordingID {
                            inputs[day, default: []].insert(source)
                        }
                    }
                }
                for day in days.sorted() {
                    if changed && inputs[day] == nil { continue }
                    let next = calendar.date(byAdding: .day, value: 1, to: day)!
                    var scope = sources.intersection(inputs[day] ?? [])
                    if !changed { scope.insert(recordingID) }
                    let extra = try DreamInputs.joined(
                        root: root, sources: scope,
                        start: day, end: min(next, lookback), project: project, sessionRoot: sessionRoot)
                    batch.unavailable = Array(Set(batch.unavailable + extra.unavailable)).sorted()
                    earlier += extra.rows.filter {
                        $0.source == recordingID || ($0.date >= initial && seen[$0.ref]?.signature == DreamStamp.signature($0))
                    }
                }
                if changed && !inputs.isEmpty {
                    earlier.sort { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date }
                }
                batch.rows.insert(contentsOf: earlier, at: 0)
                return (batch, revision ?? priorRecording, batch.unavailable.contains(recordingID) ? recordingDays : [])
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                batch.unavailable.append(recordingID)
            }
            return (batch, priorRecording, recordingDays)
        }.value
        try check(app, sources)
        history = try DreamHistory.read(app.home)
        guard history.cursor == prior else { throw RuntimeError.failed("cursor_changed") }
        let home = app.home
        func syncManifest(_ rows: [DreamEvidence], phase: String) async throws {
            let committed = history.seen
            let totals = try await Task.detached(priority: .utility) {
                try DreamManifest.sync(home: home, at: now, rows: rows, seen: committed, phase: phase)
            }.value
            history = try DreamHistory.read(home)
            history.indexedCount = totals.stored
            history.pendingCount = totals.pending
            if phase == "start" { history.lastScanStartPending = totals.pending }
            if phase == "end" { history.lastScanEndPending = totals.pending }
        }
        try await syncManifest(batch.rows, phase: "start")
        history.pendingRecordings = recordingWork
        if history.attentionCursor == nil { history.attentionCursor = history.entries.last?.id ?? UUID() }
        history.lastScan = now
        history.scanCounts = Dictionary(grouping: batch.rows.filter { $0.date >= prior }, by: \.source).mapValues(
            \.count)
        history.scanMissing = batch.unavailable
        try history.save(app.home)
        let longOffline = usesDelta && DreamSchedulerPolicy.isLongOffline(cursor: prior, now: now)
        // Only the imported sources can cross the normal 7-day lookback or
        // initial boundary. Keep this separate from the daily scheduler: a
        // multi-year chat archive should not generate a report for every day.
        if !archiveSources.isEmpty {
            let boundary = longOffline ? DreamSchedulerPolicy.priorityWindowStart(cursor: prior, now: now)
                : evening ? max(today, prior) : prior
            try await catchUpImports(archiveSources, before: boundary, now: now, root: root,
                                     tables: manual || retryManual ? nil : imports.wechatTables, sources: sources,
                                     app: app, library: library)
        }
        var endRows = batch.rows
        if usesDelta {
            let coverage = DreamCoverageBuilder.summarize(sources: sources.union(["oddot", "todos", "notes"]),
                batch: batch, start: lookback, end: now, previous: nil)
            try await advanceDelta(now: now, prior: prior, initial: initial, manual: throughNow, longOffline: longOffline,
                evening: evening, batch: batch, coverage: coverage, deferredDays: deferredDays,
                sources: sources, app: app, library: library)
            history.recordingRevision = recordingRevision
            try history.save(home)
        } else {
            try await advanceLegacy(now: now, prior: prior, initial: initial, manual: throughNow, lookback: lookback,
                batch: batch, recordingRevision: recordingRevision, priorRecording: priorRecording,
                deferredDays: deferredDays, sources: sources, app: app, library: library,
                syncManifest: { try await syncManifest($0, phase: $1) })
        }
        // Reconcile after the daily loop, once per affected week. Include the
        // last due Sunday even when an older build already advanced past it.
        let latestSunday = ReportWeek.lastDue(at:now).sunday
        var weeks = history.pendingWeeks ?? []
        if latestSunday >= cal.startOfDay(for:initial) { weeks.insert(latestSunday) }
        for sunday in weeks.sorted() where !usesDelta || (!(longOffline || evening) || sunday == today) {
            try check(app,sources)
            try await engine.makeWeek(ReportWeek(sunday:sunday),app:app,history:history,
                through:now,injected:engine.weeklyAnswer)
            try check(app,sources)
            if history.pendingWeeks?.remove(sunday) != nil { try history.save(home) }
        }
        if usesDelta && !longOffline && !manual, let item = backgroundCandidate(at: engine.clock()) {
            let extra = try await digestBackground(item, now: now, root: root, sources: sources, app: app, library: library)
            endRows += extra
        }
        try await syncManifest(endRows, phase: "end")
        try check(app, sources)
        imports.record(in: &history, missing: history.scanMissing)
        history.lastError = nil
        history.retry = nil
        issue = nil
        let deliveredAt = engine.clock()
        let digest = history.recordAttention(todos: app.desk.todos, now: deliveredAt, replay: engine.replay)
        try history.save(home)
        if let digest, !engine.replay, abs(deliveredAt.timeIntervalSince(now)) < 14400,
            engine === DreamingEngine.shared
        {
            let last = DreamActivity.lastInteraction(batch.rows, at: deliveredAt)
            await DreamNotifications.shared.notifyAttention(
                digest, app: app, now: deliveredAt, lastInteraction: last,
                messages: history.messages.filter { digest.notes.contains($0.id) },
                stillUnread: { [weak self] id in
                    guard let self, self.profile == app.home else { return false }
                    return self.history.messages.contains { $0.id == id && $0.resolved == nil && !$0.replay }
                })
        }
    }

    private func catchUpImports(_ archives: Set<String>, before end: Date, now: Date, root: URL,
                                tables: [String: String]?, sources: Set<String>,
                                app: OddotStore, library: MemoryStore) async throws {
        let checkpoint = history
        let worker = Task.detached(priority: .utility) {
            let changedTables = tables.map { versions in
                Set(versions.keys.filter { versions[$0] != checkpoint.wechatTables?[$0] })
            }
            let input = try DreamInputs.read(root: root, sources: archives, start: .distantPast, end: end,
                                             importHistory: checkpoint, changedWeChatTables: changedTables)
            try Task.checkCancellation()
            let coverage = DreamCoverageBuilder.summarize(sources: archives, batch: input,
                start: input.rows.first?.date ?? end, end: end, previous: nil)
            return (input, coverage)
        }
        let (input, coverage) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                     onCancel: { worker.cancel() })
        try check(app, sources)
        if !input.unavailable.isEmpty {
            history.scanMissing = Set(history.scanMissing + input.unavailable).sorted()
            try history.save(app.home)
        }
        guard let first = input.rows.first else { return }
        try await processDelta(.late, from: first.date, to: end, contextRows: [],
            deltaRows: [], lateRows: input.rows, coverage: coverage, sources: sources,
            app: app, library: library, archive: true)
        let seen = history.seen, home = app.home
        _ = try await Task.detached(priority: .utility) {
            try DreamManifest.sync(home: home, at: now, rows: input.rows, seen: seen, phase: "import")
        }.value
        try check(app, sources)
    }

    private func deliverPendingNighttimeAttention(at now: Date, app: OddotStore) async {
        guard profile == app.home, !paused, !engine.replay, engine === DreamingEngine.shared,
              app.homeAccess == .full, DreamNotifications.shared.canCatchUp(at: now) else { return }
        DreamNotifications.shared.pruneDeferred(history.attention ?? [], at: now)
        guard let catchUp = history.pendingNighttimeAttention(
            at: now, calendar: cal, delivered: DreamNotifications.shared.deliveredMessageIDs,
            deferred: DreamNotifications.shared.deferredDaytimeIDs) else { return }
        await DreamNotifications.shared.notifyAttention(
            catchUp, app: app, now: now, lastInteraction: nil,
            messages: history.messages.filter { catchUp.notes.contains($0.id) },
            stillUnread: { [weak self] id in
                guard let self, self.profile == app.home else { return false }
                return self.history.messages.contains { $0.id == id && $0.resolved == nil && !$0.replay }
            })
    }

    private func historicalEvidence(excluding available: Set<String>, through end: Date, sources: Set<String>,
        app: OddotStore, library: MemoryStore) async throws -> [DreamEvidence] {
        let todoRefs = app.desk.todos.flatMap(\.dreamRefs) + library.allRecords.compactMap(\.privateReminder).flatMap(\.dreamRefs)
        let refs = Set(library.allRecords.flatMap(\.evidenceIDs)).union(todoRefs).subtracting(available)
        guard !refs.isEmpty else { return [] }
        let root = engine.sourceRoot ?? app.home.deletingLastPathComponent()
        let project = app.evidenceProject, sessionRoot = engine.sessionRoot
        let known = refs.compactMap { history.seen[$0]?.at }
        let earliest = known.count == refs.count ? known.min() : (known + [history.initialStart].compactMap { $0 }).min()
        return try await Task.detached(priority: .utility) {
            try DreamInputs.fetchByRefs(root: root, sources: sources, refs: refs, earliestHint: earliest,
                                        end: end, project: project, sessionRoot: sessionRoot)
        }.value
    }

    @discardableResult
    func processDelta(_ stage: DreamStage, from start: Date, to end: Date, contextRows: [DreamEvidence],
        deltaRows: [DreamEvidence], lateRows: [DreamEvidence], coverage: [SourceCoverageSnapshot],
        sources: Set<String>, app: OddotStore, library: MemoryStore, archive: Bool = false) async throws -> DreamEntry {
        try check(app, sources)
        show(stage.rawValue, on: cal.startOfDay(for: start))
        let extra = try await historicalEvidence(excluding: Set(contextRows.map(\.ref)), through: end,
                                                 sources: sources, app: app, library: library)
        let snapshot = history
        let build = Task.detached(priority: .utility) {
            let late = archive ? [] : Set(lateRows.map(\.ref))
            var changes = [DreamDeltaIndex.DeltaItem]()
            var seen = Set<String>()
            let page = archive ? lateRows : (deltaRows + lateRows).filter {
                $0.date >= start && $0.date < end && seen.insert($0.ref).inserted
            }
            for row in page where !snapshot.held(row) {
                try Task.checkCancellation()
                let stamp = snapshot.stamp(for: row)
                changes.append(.init(ref: row.ref, source: row.source, occurred: row.date,
                    discovered: max(end, snapshot.cursor ?? end),
                    changeKind: snapshot.seen[row.ref] == nil ? .new : .updated,
                    isLate: archive || late.contains(row.ref), signature: stamp.signature, revision: stamp.revision))
            }
            // The archive reader already de-duplicated and filtered these rows.
            // Bind revisions to the ticket off the main thread, including reverts.
            let archiveKey = archive ? DreamCompletion.digest(Data(changes.map {
                $0.ref + "=" + $0.signature + ":" + String($0.revision ?? 0)
            }.joined(separator: ",").utf8)) : nil
            let eligible = (contextRows + extra + page).filter { !snapshot.held($0) }
            return (try DreamDeltaIndex.build(rows: eligible, deltas: changes, end: end, coverage: coverage), page, archiveKey)
        }
        let (index, page, archiveKey) = try await withTaskCancellationHandler(operation: { try await build.value },
                                                                  onCancel: { build.cancel() })
        defer { index.cleanUp() }
        try check(app, sources)
        var pass = DreamPass(app, library, stage: stage, start: start, end: end, replay: engine.replay,
            rows: page, history: history, answer: engine.answer, deltaIndex: index, archiveKey: archiveKey) {
                self.stillAuthorized(sources, app: app)
            }
        pass.sourceCoverage = coverage
        let key = pass.ticket.key
        if let receipt = history.entries.last(where: { $0.pageKey == key || $0.trace.task == key }) { return receipt }
        if OddotHookRegistry.shared.hasHandlers(.dreamBeforePass) {
            _ = try await OddotHookRegistry.shared.run(point: .dreamBeforePass,
                payload: .init(source: "dream", scope: stage.rawValue))
            try Task.checkCancellation()
            try check(app, sources)
        }
        var draft = try await pass.prepare()
        try check(app, sources)
        draft.entry.pageKey = key
        draft.entry.pageIndex = 0
        draft.entry.pageCount = 1
        draft.entry.finalPage = true
        if stage.consolidates {
            draft.entry.sources = Dictionary(grouping: index.rows.filter { $0.date >= start }, by: \.source).mapValues(\.count)
        }
        let advancesCursor = stage == .increment || (stage == .daily && end > (history.cursor ?? .distantPast))
        let (current, receipt, _) = try pass.install(draft, all: page, unavailable: history.scanMissing,
                                                   finalWindow: advancesCursor, archive: archive)
        history = current
        return receipt
    }

    private func enqueue(_ day: Date, kind: DreamDeferredItem.Kind, events: [DreamEvidence], now: Date) {
        var queue = history.backgroundQueue ?? []
        let sources = Set(events.map(\.source))
        if let i = queue.firstIndex(where: { $0.day == day && $0.kind == kind }) {
            queue[i].eventCount = max(events.count, queue[i].eventCount)
            queue[i].sources = sources.union(queue[i].sources).sorted()
        } else {
            queue.append(DreamDeferredItem(id: kind.rawValue + "/" + DreamHistory.stamp(day),
                kind: kind, day: day, enqueuedAt: now, sources: sources.sorted(), eventCount: events.count))
        }
        history.backgroundQueue = queue
        liveStatus?.backlogCount = queue.count
    }

    private func advanceDelta(now: Date, prior: Date, initial: Date, manual: Bool, longOffline: Bool,
        evening: Bool, batch: DreamInputBatch, coverage: [SourceCoverageSnapshot], deferredDays: Set<Date>,
        sources: Set<String>, app: OddotStore, library: MemoryStore) async throws {
        let today = cal.startOfDay(for: now)
        let floor = now.addingTimeInterval(-DreamSchedulerPolicy.longOfflineThreshold)
        let priority = longOffline ? DreamSchedulerPolicy.priorityWindowStart(cursor: prior, now: now) : prior
        let firstEditionDue = evening && (!history.has(.daily, day: today)
            || (cal.component(.hour, from: now) >= 22 && !history.has(.review, day: today)))
        let cutoff = manual || longOffline || evening ? now : max(prior, history.cutoff(at: now))
        let fresh = batch.rows.filter { $0.date < cutoff && history.isNew($0) }
        let anchor = evening && !longOffline ? max(today, priority) : priority
        let start = firstEditionDue && !longOffline ? min(anchor, fresh.first { $0.date >= today }?.date ?? anchor) : anchor
        let arrivals = Dictionary(grouping: fresh.filter { $0.date < start }) { cal.startOfDay(for: $0.date) }
        let queued = Set((history.backgroundQueue ?? []).map(\.day))
        let bulk = arrivals.filter { $0.key < today }.values.reduce(0) { $0 + $1.count } > 100
        var immediate = [Date: [DreamEvidence]]()
        for (day, events) in arrivals {
            if longOffline {
                // Offline >= 48h: focus only on the recent 48h; older missed history remains searchable context, never forced catch-up.
                continue
            }
            if day < today && (evening || queued.contains(day) || bulk
                || events.contains(where: { $0.date < floor })) {
                enqueue(day, kind: .bulkLate, events: events, now: now)
            } else {
                immediate[day] = events
            }
        }
        // Persist the handoff before committing the cursor, even on an interrupted wake.
        if longOffline {
            let cutoffDay = cal.startOfDay(for: priority)
            history.nextDaily = max(history.nextDaily ?? cal.startOfDay(for: prior), cutoffDay)
            history.pendingDays = history.pendingDays?.filter { $0 >= cutoffDay }
        }
        try history.save(app.home)
        // Coalesce evening increment directly into today's first daily pass so 21:30/22:00
        // never runs an increment followed immediately by a zero-delta daily pass.
        let coalesceEveningDaily = evening && !longOffline && !history.has(.daily, day: today)
        let eveningFresh = coalesceEveningDaily ? fresh.filter { $0.date >= start } : []
        if start < cutoff && !coalesceEveningDaily {
            let increment = fresh.filter { $0.date >= start }
            if !increment.isEmpty {
                let late = increment.filter { $0.date < prior }
                try await processDelta(.increment, from: start, to: cutoff, contextRows: batch.rows,
                    deltaRows: increment, lateRows: late, coverage: coverage, sources: sources, app: app, library: library)
            }
            try check(app, sources)
            history.cursor = cutoff
            try history.save(app.home)
        }
        for day in immediate.keys.sorted() {
            let end = min(now, cal.date(byAdding: .day, value: 1, to: day)!)
            try await processDelta(.late, from: day, to: end, contextRows: batch.rows,
                deltaRows: [], lateRows: immediate[day]!, coverage: coverage, sources: sources, app: app, library: library)
        }

        // The evening and first wake after a long absence never walk missed days.
        let onlyToday = evening || longOffline
        let nextDaily = history.nextDaily ?? cal.startOfDay(for: prior)
        var days = Set([today])
        if !onlyToday {
            let earliest = max(nextDaily, cal.startOfDay(for: floor))
            var day = earliest
            while day < today {
                days.insert(day)
                day = cal.date(byAdding: .day, value: 1, to: day)!
            }
            for day in history.pendingDays ?? [] where day < today {
                if day < cal.startOfDay(for: floor) {
                    if history.backgroundQueue?.contains(where: { $0.day == day }) != true {
                        enqueue(day, kind: .reviewCorrection, events: [], now: now)
                    }
                } else { days.insert(day) }
            }
            try history.save(app.home)
        }
        let deferred = Set((history.backgroundQueue ?? []).map(\.day)).subtracting([today])
        for day in days.sorted() {
            try check(app, sources)
            if deferred.contains(day) {
                // A delayed daily review must not suppress a whole week or month.
                if day >= nextDaily {
                    try await closePeriods(day, initial: initial, rows: batch.rows, coverage: coverage,
                                           sources: sources, app: app, library: library)
                }
                continue
            }
            let tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
            let end = min(now, tomorrow)
            let unavailable = deferredDays.contains(day)
            let pending = history.pendingDays?.contains(day) == true &&
                (!unavailable || history.pendingRecordings?[day] == .otherChanges)
            let daily = history.entries.last { $0.stage == .daily && $0.start == day }
            let rows = batch.rows.filter { day <= $0.date && $0.date < end }
            let lastReview = history.entries.last { $0.stage == .review && $0.start == day }
            let tail = day < today && day >= nextDaily && daily.map { pass in
                let through = max(pass.end, lastReview?.end ?? pass.end)
                let lateRefs = Set((arrivals[day] ?? []).map(\.ref))
                return rows.contains { $0.date >= through && !lateRefs.contains($0.ref) }
            } == true
            // If yesterday's late-evening tail was ALREADY processed by today's cross-day increment
            // (no unprocessed rows remain for `day`), revise its review directly without re-running
            // a redundant zero-delta daily pass!
            let tailUnprocessed = tail && rows.contains { history.isNew($0) }
            let unpublished = daily.map { $0.saved > (lastReview?.saved ?? .distantPast) } ?? false
            let needsDaily = (daily == nil || daily?.finalPage == false) && (!rows.isEmpty || pending || (day == today && !eveningFresh.isEmpty))
            if now >= cal.date(bySettingHour: 21, minute: 30, second: 0, of: day)!,
               needsDaily || tailUnprocessed, !unavailable || !rows.isEmpty {
                let dayDeltas = (day == today && coalesceEveningDaily) ? eveningFresh : []
                let dayLate = (day == today && coalesceEveningDaily) ? eveningFresh.filter { $0.date < prior } : []
                try await processDelta(.daily, from: day, to: end, contextRows: batch.rows,
                    deltaRows: dayDeltas, lateRows: dayLate, coverage: coverage, sources: sources, app: app, library: library)
            }
            if day == today && coalesceEveningDaily && history.cursor != cutoff {
                try check(app, sources)
                history.cursor = cutoff
                try history.save(app.home)
            }
            if now >= cal.date(bySettingHour: 22, minute: 0, second: 0, of: day)!,
               history.has(.daily, day: day), unpublished || pending || tail || needsDaily {
                try await writeReview(day, app, library, sources, through: now)
                history.finishDay(day, deferringRecording: unavailable)
                let week = ReportWeek.containing(day)
                if week.deadline <= now { history.pendingWeeks = (history.pendingWeeks ?? []).union([week.sunday]) }
                try history.save(app.home)
            }
            if day < today && day >= nextDaily {
                try await closePeriods(day, initial: initial, rows: batch.rows, coverage: coverage,
                                       sources: sources, app: app, library: library)
            }
        }
        if !onlyToday && nextDaily < today {
            history.nextDaily = today
            try history.save(app.home)
        }
    }

    private func closePeriods(_ day: Date, initial: Date, rows: [DreamEvidence], coverage: [SourceCoverageSnapshot],
                              sources: Set<String>, app: OddotStore, library: MemoryStore) async throws {
        let tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
        guard tomorrow > initial else { return }
        for stage in [DreamStage.weekly, .monthly] {
            let due = stage == .weekly ? cal.component(.weekday, from: day) == 1 : cal.component(.day, from: tomorrow) == 1
            guard due, !history.entries.contains(where: { $0.stage == stage && $0.end == tomorrow }) else { continue }
            let period = stage == .weekly ? cal.date(byAdding: .day, value: -7, to: tomorrow)!
                : cal.dateInterval(of: .month, for: day)!.start
            guard history.entries.contains(where: { [.increment, .late, .daily].contains($0.stage)
                && $0.count > 0 && $0.end > period && $0.start < tomorrow }) else { continue }
            try await processDelta(stage, from: max(initial, period), to: tomorrow, contextRows: rows,
                deltaRows: [], lateRows: [], coverage: coverage, sources: sources, app: app, library: library)
        }
    }

    // Process one calendar day. Re-read it under current grants so a deferred item can
    // outlive the scan lookback without persisting its text or widening a later scan.
    private func digestBackground(_ item: DreamDeferredItem, now: Date, root: URL, sources: Set<String>,
        app: OddotStore, library: MemoryStore) async throws -> [DreamEvidence] {
        let began = engine.clock()
        let active = DreamActivity.active(at: began, lastInteraction: nil)
        let day = item.day
        let end = min(now, cal.date(byAdding: .day, value: 1, to: day)!)
        let project = app.evidenceProject, sessionRoot = engine.sessionRoot
        show("scan", on: day, track: .background)
        var observed = [DreamEvidence]()
        var failure: String?
        do {
            let batch = try await Task.detached(priority: .utility) {
                try DreamInputs.joined(root: root, sources: sources, start: day, end: end,
                                       project: project, sessionRoot: sessionRoot)
            }.value
            try check(app, sources)
            let clock = engine.clock()
            guard !DreamSchedulerPolicy.shouldYieldBackground(now: clock, nextIncrement: history.nextTrigger,
                manualPending: manualRequest != nil,
                userReturned: !active && DreamActivity.active(at: clock, lastInteraction: nil),
                interval: history.period) else { return [] }
            observed = batch.rows
            let unavailable = Set(batch.unavailable)
            let targetSources = Set(item.sources)
            let missingTargets = targetSources.intersection(unavailable)
            let recordingBlocked = (item.kind == .recordingGap || history.pendingRecordings?[day] != nil)
                && unavailable.contains("just-press-record")
            // Dedicated single-source recovery/recording items wait for their missing source.
            // Multi-source bulkLate items NEVER deadlock when 99% of sources are available:
            // digest available sources immediately and split only the missing sources into sourceRecovery.
            if item.kind == .recordingGap || item.kind == .sourceRecovery {
                if recordingBlocked || !missingTargets.isEmpty {
                    throw MemoryTools.Issue.unavailable
                }
            } else if !missingTargets.isEmpty && missingTargets.count == targetSources.count && batch.rows.isEmpty {
                throw MemoryTools.Issue.unavailable
            }
            let coverage = DreamCoverageBuilder.summarize(sources: sources.union(["oddot", "todos", "notes"]),
                batch: batch, start: day, end: end, previous: history.reviewCoverage?[DreamHistory.stamp(day)]?.sources)
            let late = batch.rows.filter { history.isNew($0) }
            let hasDaily = history.has(.daily, day: day)
            if !late.isEmpty || (!hasDaily && !batch.rows.isEmpty) || item.kind == .maintenance {
                try await processDelta(hasDaily ? .late : .daily, from: day, to: end, contextRows: batch.rows,
                    deltaRows: [], lateRows: late, coverage: coverage, sources: sources, app: app, library: library)
            }
            // A deferred Sunday or month end may supply the period's first evidence.
            if day < cal.startOfDay(for: now), let initial = history.initialStart {
                try await closePeriods(day, initial: initial, rows: batch.rows, coverage: coverage,
                                       sources: sources, app: app, library: library)
            }
            if history.has(.daily, day: day) && (!history.has(.review, day: day) || history.pendingDays?.contains(day) == true
                || item.kind == .reviewCorrection) {
                try await writeReview(day, app, library, sources, through: now)
                let week = ReportWeek.containing(day)
                if week.deadline <= now { history.pendingWeeks = (history.pendingWeeks ?? []).union([week.sunday]) }
            }
            history.finishDay(day, deferringRecording: recordingBlocked)
            if !missingTargets.isEmpty && item.kind != .sourceRecovery && item.kind != .recordingGap {
                var queue = history.backgroundQueue ?? []
                let recoveryID = DreamDeferredItem.Kind.sourceRecovery.rawValue + "/" + DreamHistory.stamp(day)
                if let idx = queue.firstIndex(where: { $0.id == recoveryID }) {
                    queue[idx].sources = Set(queue[idx].sources).union(missingTargets).sorted()
                } else {
                    queue.append(DreamDeferredItem(
                        id: recoveryID, kind: .sourceRecovery, day: day, enqueuedAt: now,
                        sources: missingTargets.sorted(), eventCount: 0))
                }
                history.backgroundQueue = queue
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try check(app, sources)
            history = try DreamHistory.read(app.home)
            switch error {
            case is ModelInputHooks.Blocked: failure = "hook_blocked"
            case let interruption as DreamInterruption: failure = interruption.rawValue
            case WorkIssue.authorization: failure = "authorization"
            default:
                failure = (error as? DreamCompletion.Problem)?.rawValue ?? (error as? RuntimeError)?.code
                    ?? (error as? MemoryTools.Issue)?.rawValue ?? "background_failed"
            }
        }
        let finished = engine.clock()
        history.backgroundRuns = (history.backgroundRuns ?? []).filter { finished.timeIntervalSince($0) < 86400 } + [finished]
        if let failure {
            var retry = item
            retry.retryCount += 1
            retry.lastError = failure
            retry.nextAttemptAt = finished.addingTimeInterval(min(86400, 900 * pow(2, Double(min(7, retry.retryCount - 1)))))
            if let i = history.backgroundQueue?.firstIndex(where: { $0.id == item.id }) {
                history.backgroundQueue?[i] = retry
            }
        } else {
            history.backgroundQueue?.removeAll { $0.id == item.id }
        }
        try history.save(app.home)
        return observed
    }

    private func advanceLegacy(now: Date, prior: Date, initial: Date, manual: Bool, lookback: Date,
        batch: DreamInputBatch, recordingRevision: String?, priorRecording: String?, deferredDays: Set<Date>,
        sources: Set<String>, app: OddotStore, library: MemoryStore,
        syncManifest: ([DreamEvidence], String) async throws -> Void) async throws {
        let home = app.home
        let recentContacts = batch.rows.filter { $0.directKey != nil && !history.held($0) }
        let late = batch.rows.filter { $0.date < prior && history.isNew($0) }
        if !late.isEmpty {
            try await process(
                .late, from: late[0].date, to: prior, rows: late, sources: sources, app: app, library: library, contacts: recentContacts)
        }
        // Once the last pending day is dequeued these older rows can fall
        // outside every subsequent scan, even if the final refresh is interrupted.
        let older = late.prefix { $0.date < lookback }
        if !older.isEmpty { try await syncManifest(Array(older), "interim") }
        if recordingRevision != priorRecording || !older.isEmpty {
            history.recordingRevision = recordingRevision
            try history.save(home)
        }
        // A delayed recording can belong to a day already closed, even after relaunch.
        let completedBefore = history.nextDaily ?? cal.startOfDay(for: prior)
        for old in (history.pendingDays ?? []).sorted() where old < completedBefore {
            let next = cal.date(byAdding: .day, value: 1, to: old)!
            let rows = batch.rows.filter { $0.date >= old && $0.date < next }
            let lastDaily = history.entries.last { $0.stage == .daily && $0.start == old }
            // Retain a recording day across a temporary outage. A successful
            // read with no remaining lines, however, can mean a deletion.
            let deferred = deferredDays.contains(old)
            if deferred && history.pendingRecordings?[old] != .otherChanges { continue }
            if !rows.isEmpty || lastDaily != nil {
                if history.pendingRecordings?[old] != nil || lastDaily?.finalPage == false
                    || history.entries.contains(where: {
                        $0.stage == .late && $0.saved > (lastDaily?.saved ?? .distantPast) && $0.start < next
                            && $0.end > old
                    })
                {
                    try await process(
                        .daily, from: old, to: next, rows: rows, sources: sources, app: app, library: library, contacts: recentContacts)
                }
                try await writeReview(old, app, library, sources, through: now)
            }
            let week = ReportWeek.containing(old)
            if week.deadline <= now {
                history.pendingWeeks = (history.pendingWeeks ?? []).union([week.sunday])
            }
            history.finishDay(old, deferringRecording: deferred)
            try history.save(app.home)
        }
        // A wake-up owns a single contiguous, half-open incremental window.
        // process() retains its size-based pagination and atomic final cursor.
        let boundary = manual ? now : history.cutoff(at: now)
        let todayTrim = cal.date(bySettingHour:21,minute:30,second:0,of:now)!
        let cutoff = min(now,max(boundary,now >= todayTrim ? todayTrim : .distantPast))
        if prior < cutoff {
            let rows = batch.rows.filter { $0.date >= prior && $0.date < cutoff && history.isNew($0) }
            if !rows.isEmpty {
                try await process(.increment,from:prior,to:cutoff,rows:rows,sources:sources,
                                  app:app,library:library,contacts:recentContacts)
            }
            try check(app,sources)
            history.cursor = cutoff
            try history.save(app.home)
        }
        var day = history.nextDaily ?? cal.startOfDay(for: prior)
        while day <= now {
            try check(app, sources)
            let tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
            let trim = cal.date(bySettingHour: 21, minute: 30, second: 0, of: day)!
            let review = cal.date(bySettingHour: 22, minute: 0, second: 0, of: day)!
            let deferred = deferredDays.contains(day)
            let changes = history.pendingDays?.contains(day) == true &&
                (!deferred || history.pendingRecordings?[day] == .otherChanges)
            let latestDaily=history.entries.last{$0.stage == .daily && $0.start==day}
            let dailyHasData=batch.rows.contains{$0.date>=day && $0.date<tomorrow} ||
                history.entries.contains{($0.stage == .increment || $0.stage == .late) && $0.count>0 && $0.end>day && $0.start<tomorrow}
            let revised = latestDaily.map{ pass in
                now>=tomorrow && batch.rows.contains{$0.date>=pass.end && $0.date<tomorrow}
            } ?? false
            if now>=trim && (changes || revised || (dailyHasData && (latestDaily==nil || latestDaily?.finalPage==false))) {
                let end = min(now, tomorrow)
                let rows = batch.rows.filter { $0.date >= day && $0.date < end }
                // A temporary outage is not a deletion. Never publish an empty
                // day in place of the recording or consume its recovery marker.
                if !deferred || !rows.isEmpty {
                    try await process(
                        .daily, from: day, to: end, rows: rows, sources: sources, app: app, library: library, contacts: recentContacts)
                    history.finishDay(day, deferringRecording: deferred)
                    try history.save(app.home)
                }
            }
            if now >= review, history.has(.daily, day: day),
               !deferred || history.entries.last(where: { $0.stage == .daily && $0.start == day })?.finalPage != false {
                try await writeReview(day, app, library, sources, through: now)
            }
            if let week = ReportWeek.due(day, at:now) {
                history.pendingWeeks = (history.pendingWeeks ?? []).union([week.sunday])
                try history.save(home)
            }
            if now < tomorrow { break }
            for stage in [DreamStage.weekly, .monthly] {
                let due =
                    stage == .weekly
                    ? cal.component(.weekday, from: day) == 1 : cal.component(.day, from: tomorrow) == 1
                guard due, !history.entries.contains(where: { $0.stage == stage && $0.end == tomorrow }) else {
                    continue
                }
                let start =
                    stage == .weekly
                    ? cal.date(byAdding: .day, value: -7, to: tomorrow)!
                    : cal.dateInterval(of: .month, for: day)!.start
                guard history.entries.contains(where:{($0.stage == .increment || $0.stage == .late || $0.stage == .daily) &&
                    $0.count>0 && $0.end>start && $0.start<tomorrow}) else{continue}
                try await process(
                    stage, from: max(initial, start), to: tomorrow, rows: [], sources: sources, app: app,
                    library: library)
            }
            day = tomorrow
            history.nextDaily = day
            try history.save(app.home)
        }
    }

    private func check(_ app: OddotStore, _ sources: Set<String>) throws {
        try Task.checkCancellation()
        guard stillAuthorized(sources, app: app) else {
            throw MemoryTools.Issue.unavailable
        }
    }
    func process(
        _ stage: DreamStage, from start: Date, to end: Date, rows: [DreamEvidence], sources: Set<String>,
        app: OddotStore, library: MemoryStore, contacts: [DreamEvidence] = []
    ) async throws {
        show(stage.rawValue, on: cal.startOfDay(for: start))
        var pages = try DreamingEngine.pages(rows, limit: min(engine.pageBytes, 320000))
        if pages.isEmpty { pages = [[]] }
        let evidence = try await historicalEvidence(excluding: Set(rows.map(\.ref)), through: end,
                                                     sources: sources, app: app, library: library)
        let priorSplits = Set(history.entries.filter { $0.stage == stage && $0.start == start }
            .flatMap { $0.splitAncestors ?? [] })
        var ancestors = Array(repeating: [String](), count:pages.count)
        var pageIndex = 0
        while pageIndex < pages.count {
            let page = pages[pageIndex]
            try check(app, sources)
            var model = DreamPass(
                app, library, stage: stage, start: start, end: end, replay: engine.replay, rows: page,
                history: history, answer: engine.answer
            ) {
                self.stillAuthorized(sources, app: app)
            }
            model.lookupOnly=evidence
            let currentPeers = Set(model.rows.compactMap(\.directKey))
            if !currentPeers.isEmpty {
                let earliest = max(history.initialStart ?? .distantPast, end.addingTimeInterval(-7 * 86400))
                model.lookupOnly += contacts.filter {
                    $0.date >= earliest && $0.date < end && currentPeers.contains($0.directKey ?? "")
                }
            }
            if stage == .daily, pages.count > 1, pageIndex + 1 == pages.count {
                model.lookupOnly += rows
            }
            // Held-only pages have an empty model payload but still own distinct local receipts.
            let pageKey =
                model.omitted == 0
                ? model.ticket.key
                : DreamCompletion.digest(
                    Data(
                        (model.ticket.key + "/"
                            + page.map { $0.ref + DreamStamp.signature($0) }.joined(separator: ",")).utf8))
            if history.entries.contains(where: {
                $0.pageKey == pageKey || ($0.pageKey == nil && $0.trace.task == pageKey)
            }) {
                // Late evidence can insert a new page ahead of a previously committed suffix.
                // Only mark the round complete once we've checked every page through that suffix.
                if pageIndex + 1 == pages.count,
                    let latest = history.entries.lastIndex(where: { $0.stage == stage && $0.start == start }),
                    history.entries[latest].finalPage == false
                {
                    history.entries[latest].finalPage = true
                    try history.save(app.home)
                }
                pageIndex += 1
                continue
            }
            var draft: DreamPass.Draft
            do {
                if priorSplits.contains(pageKey), page.count > 1 { throw DreamPromptBudget.Split() }
                draft = try await model.prepare()
            } catch is DreamPromptBudget.Split where page.count > 1 {
                // Only split before the provider has seen the page. Preserve order,
                // atomic receipts and final-window ownership; never split a refusal.
                let halves = DreamingEngine.halves(page)
                let path = ancestors[pageIndex] + [pageKey]
                pages.replaceSubrange(pageIndex...pageIndex, with:halves)
                ancestors.replaceSubrange(pageIndex...pageIndex, with:[path,path])
                continue
            }
            try check(app, sources)
            draft.entry.pageKey = pageKey
            if !ancestors[pageIndex].isEmpty { draft.entry.splitAncestors = ancestors[pageIndex] }
            draft.entry.pageIndex = pageIndex
            draft.entry.pageCount = pages.count
            draft.entry.finalPage = pageIndex + 1 == pages.count
            let (current, _, _) = try model.install(
                draft, all: page, unavailable: history.scanMissing, finalWindow: pageIndex + 1 == pages.count)
            history = current
            pageIndex += 1
        }
    }

    private func writeReview(
        _ day: Date, _ app: OddotStore, _ library: MemoryStore, _ sources: Set<String>, through: Date
    ) async throws {
        let ceiling = min(through, cal.date(byAdding: .day, value: 1, to: day)!)
        let stamp = DreamHistory.stamp(day)
        let key = BriefingKey(.review, day: day, home: app.home)
        let book = engine.book
        book.load(key)
        let saved = book.pages[key]
        let current = history.entries.last { $0.stage == .daily && $0.start == day }
        guard let current, current.finalPage != false else { throw RuntimeError.failed("daily_incomplete") }
        // The page itself proves whether an interrupted save was automatic.
        // Manual pages never carry this marker, so their contents always win.
        if let saved, history.dailyRevisions[stamp] != saved.id {
            guard let end = saved.autoThrough, end > day, end <= cal.date(byAdding: .day, value: 1, to: day)! else {
                return
            }
            try recordReview(saved, key: key, day: day, through: end, app: app)
        }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
        let latestChange = usesDelta ? history.entries.last {
            (($0.stage == .late || $0.stage == .increment) && $0.start < tomorrow && $0.end > day && $0.affectsReview)
        }?.saved : nil
        if let saved, saved.generated >= max(current.saved, latestChange ?? .distantPast) { return }
        if saved == nil && history.dailyRevisions[stamp] != nil { return }
        guard book.running[key] == nil else { throw RuntimeError.failed("review_busy") }
        show("review", on: day, revising: saved != nil)
        let params: [String: Any] = ["day": stamp, "replace": saved != nil]
        _ = try engine.command("review_generate", args: params, app: app, memories: library, through: ceiling)
        while true {
            let report = try engine.command("review_status", args: ["day": stamp], app: app, memories: library)
            if report["status"] as? String != "running" {
                if report["status"] as? String == "saved", report["unchanged"] as? Bool == true { return }
                guard report["status"] as? String == "saved", let page = book.pages[key], page.id != saved?.id else {
                    throw RuntimeError.failed(report["reason"] as? String ?? "review_failed")
                }
                try recordReview(page, key: key, day: day, through: ceiling, app: app)
                return
            }
            try check(app, sources)
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private func recordReview(_ page: BriefingPage, key: BriefingKey, day: Date, through: Date, app: OddotStore)
        throws
    {
        history = try DreamHistory.read(app.home)
        let stamp = DreamHistory.stamp(day)
        guard history.dailyRevisions[stamp] != page.id else { return }
        history.dailyRevisions[stamp] = page.id
        if let coverage = page.coverage {
            if history.reviewCoverage == nil { history.reviewCoverage = [:] }
            history.reviewCoverage?[stamp] = coverage
        }
        if cal.isDate(day, inSameDayAs: history.lastScan ?? engine.clock()) {
            liveStatus?.todayFirstReviewDelivered = true
        }
        var entry = DreamEntry(stage: .review, start: day, end: through, replay: engine.replay)
        #if ODDOT_SANDBOX
        entry.saved = engine.clock()
        #endif
        entry.summary = String(page.body.prefix(400))
        entry.trace = page.autoTrace ?? engine.reviewTraces[key] ?? DreamTrace()
        history.log(entry, rows: [])
        try history.save(app.home)
    }

    func resolve(_ id: String, response: String?, app: OddotStore) {
        do {
            var current = try DreamHistory.read(app.home)
            guard let i = current.messages.firstIndex(where: { $0.id == id }) else { return }
            current.messages[i].resolved = engine.clock()
            current.messages[i].response = response.map { String($0.prefix(1500)) }
            try current.save(app.home)
            history = current
        } catch { issue = "storage_error" }
    }
}

/// Keep the minute timer alive when a view is replaced or the window is hidden.
/// Apps that were suspended reconcile missed windows from the durable cursor.
@MainActor final class DreamClock {
    static let shared = DreamClock()
    private var loop: Task<Void, Never>?
    private var imports: AnyCancellable?
    func bind(app: OddotStore, memories: MemoryStore) {
        guard loop == nil else { return }
        // Stay subscribed even if the main window is closed. Receive on the
        // next turn, after the hub has published the final coherent snapshot.
        imports = ConnectorHub.shared.$lastRefresh.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak app, weak memories] _ in
                guard let app, let memories else { return }
                DreamRuntime.shared.tick(app: app, memories: memories)
            }
        loop = Task { [weak app, weak memories] in
            let hub = ConnectorHub.shared
            var ticks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
                guard let app, let memories else { break }
                ticks += 1
                app.queueTaskSync()
                DreamRuntime.shared.tick(app: app, memories: memories)
                DreamSync.shared.tick(app: app, hub: hub)
                if ticks.isMultiple(of: 5) || NSApplication.shared.isActive {
                    hub.refresh()
                }
            }
            loop = nil
        }
    }
}
