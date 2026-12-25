import AppKit
import SQLite3
import Combine
import Foundation

@MainActor final class DreamRuntime: ObservableObject {
    static let shared = DreamRuntime(engine: .shared)
    let engine: DreamingEngine
    @Published private(set) var history = DreamHistory()
    @Published private(set) var running: String?
    @Published private(set) var issue: String?
    @Published private(set) var paused = false
    private var task: Task<Void, Never>?
    @Published private(set) var manualRequest: Date?
    var nextTrigger: Date? { history.retry?.next ?? manualRequest?.addingTimeInterval(history.period) ?? history.nextTrigger }
    @discardableResult func markRead(_ id: String, app: JarvisStore, dismiss: Bool = false) -> Bool {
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
    private var lastSweep = Date.distantPast
    private var profile: URL?
    private var cal: Calendar { .current }
    init(engine: DreamingEngine) { self.engine = engine }
    nonisolated static func boundary(_ now: Date, calendar: Calendar = .current) -> Date {
        let hour = calendar.component(.hour, from: now)
        return calendar.date(bySettingHour: hour - hour % 2, minute: 0, second: 0, of: now) ?? now
    }
    func load(_ app: JarvisStore) {
        do {
            history = try DreamHistory.read(app.home)
            profile = app.home
            paused = FileManager.default.fileExists(atPath: pauseURL(app).path)
            issue = history.retry?.code ?? history.lastError
        } catch { issue = "history_unreadable" }
    }
    private func pauseURL(_ app: JarvisStore) -> URL {
        DreamHistory.file(app.home).deletingLastPathComponent().appendingPathComponent("paused")
    }
    @discardableResult func setInterval(_ minutes:Int,app:JarvisStore)->Bool {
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
    func setPaused(_ value: Bool, app: JarvisStore) {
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
    func supplement(_ original:DreamEntry,scope:Set<String>,app:JarvisStore,library:MemoryStore) {
        guard !paused,task==nil,engine.job==nil,app.account?.signedIn==true,app.homeAccess == .full else {
            app.flash(app.t("请确认已登录、允许完全访问，并等待当前整理结束。","Sign in, allow Full Access and wait for the current run to finish."))
            return
        }
        supplementing=true
        running="initial"
        task=Task {
            defer {task=nil;supplementing=false;running=nil;load(app)}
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
    func tick(app: JarvisStore, memories: MemoryStore, manual: Bool = false) {
        if profile != app.home || paused != FileManager.default.fileExists(atPath: pauseURL(app).path) {
            load(app)
            lastTick = .distantPast
        }
        let now = engine.clock()
        guard profile == app.home, !paused, task == nil, engine.job == nil, app.homeAccess == .full,
              app.pending == nil, ConnectorHub.shared.lastRefresh != nil, !ConnectorHub.shared.refreshing,
              canStart(at: now, manual: manual) else { return }
        if history.cursor == nil {
            do {
                guard try engine.selection(app.home).stage == .authorized else { return }
            } catch {
                issue = "checkpoint_unavailable"
                return
            }
        }
        lastTick = now
        let wasInitialized = history.cursor != nil
        let recovering = history.retry != nil || history.lastError != nil
        // Keep the original schedule and cursor when resuming a failed run.
        let requested = manual && wasInitialized && !recovering ? now : nil
        manualRequest = requested
        if manual { running = wasInitialized ? "scan" : "initial" }
        task = Task {
            await DreamResume.$manual.withValue(manual && recovering) {
                await self.runTick(app: app, memories: memories, manual: manual, requested: requested,
                                   wasInitialized: wasInitialized, recovering: recovering)
            }
        }
    }

    func canStart(at now: Date, manual: Bool) -> Bool {
        if manual { return true }
        if let wait = history.retry { return now >= wait.next }
        return now.timeIntervalSince(lastTick) > 50 || (history.nextTrigger.map { $0 <= now && lastTick < $0 } ?? false)
    }

    func recordFailure(_ code: String, app: JarvisStore) {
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
                app.flash("Dreaming · " + hint + app.t(" 已保留进度，将自动重试。", " Progress saved. Jarvis will retry."))
            }
        } catch { issue = "storage_error" }
    }

    private func runTick(app: JarvisStore, memories: MemoryStore, manual: Bool, requested: Date?,
                         wasInitialized: Bool, recovering: Bool) async {
        defer {
            running = nil
            manualRequest = nil
            task = nil
            load(app)
            if !wasInitialized && app.firstRunning && history.cursor == nil {app.firstRunning=false;app.mode = .dream}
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
            await self.runReady(app: app, memories: memories, manual: manual, requested: requested,
                                wasInitialized: wasInitialized, recovering: recovering)
        }
    }
    private func runReady(app: JarvisStore, memories: MemoryStore, manual: Bool, requested: Date?,
                          wasInitialized: Bool, recovering: Bool) async {
        do {
            if !wasInitialized {
                running = "initial"
                if engine === DreamingEngine.shared, app.firstDream?.runID != nil, manual || engine.clock() >= engine.retryAfter {
                    app.openFirstProgress()
                }
            }
            if manual || history.retry != nil {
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
            let crossedDay = history.nextDaily.map{$0 < cal.startOfDay(for:now)} ?? false
            let scheduledCheck = scheduled && (!cal.isDate(lastSweep,inSameDayAs:now) ||
                cal.component(.hour,from:lastSweep)*60+cal.component(.minute,from:lastSweep)<(minutes>=1320 ? 1320:1290))
            guard manual || due || scheduledCheck || crossedDay || recovering || history.lastError != nil else { return }
            try await advance(to: now, app: app, library: memories, manual: requested != nil)
            lastSweep = now
        } catch is CancellationError {} catch {
            let code: String
            switch error {
            case WorkIssue.authorization: code = "authorization"
            case let interruption as DreamInterruption: code = interruption.rawValue
            case let problem as RuntimeError: code = problem.code
            case let problem as DreamCompletion.Problem: code = problem.rawValue
            case let problem as MemoryTools.Issue: code = problem.rawValue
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
    func advance(to now: Date, app: JarvisStore, library: MemoryStore, manual: Bool = false) async throws {
        load(app)
        guard !paused, app.homeAccess == .full, let initial = history.initialStart, let prior = history.cursor,
            now >= prior, !app.storageProblem, !library.error
        else { throw MemoryTools.Issue.unavailable }
        let lock = open(
            DreamHistory.file(app.home).deletingLastPathComponent().appendingPathComponent("initial.lock").path,
            O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw RuntimeError.failed("cannot_lock") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RuntimeError.failed("already_running") }
        let root = engine.sourceRoot ?? app.home.deletingLastPathComponent()
        let sources = engine.loadSources()
        let project = app.evidenceProject
        let sessionRoot = engine.sessionRoot
        let lookback = max(initial, prior.addingTimeInterval(-7 * 86400))
        if manual {
            var persisted = try DreamHistory.read(app.home)
            guard persisted.cursor == prior else { throw RuntimeError.failed("cursor_changed") }
            persisted.manualAnchor = now
            try persisted.save(app.home)
            history = persisted
        }
        guard now > lookback else { return }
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
            let revision = try? MemoryTools.withCache(root: root, file: recordingID + "/events") { db -> String in
                var statement:OpaquePointer?
                defer{sqlite3_finalize(statement)}
                guard sqlite3_prepare_v2(db,"SELECT count(*),max(rowid) FROM recordings WHERE done=1",-1,&statement,nil)==SQLITE_OK,
                    sqlite3_step(statement)==SQLITE_ROW else{throw MemoryTools.Issue.unavailable}
                return String(sqlite3_column_int64(statement,0))+"."+String(sqlite3_column_int64(statement,1))
            }
            do {
                let changed = revision != nil && revision != priorRecording
                var earlier = [DreamEvidence]()
                var days = recordingDays.filter { $0 < lookback }
                if changed {
                    earlier = try DreamInputs.earlierRecordings(root: root, before: lookback)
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
        func syncManifest(_ rows: [DreamEvidence]) async throws {
            let committed = history.seen
            let totals = try await Task.detached(priority: .utility) {
                try DreamManifest.sync(home: home, at: now, rows: rows, seen: committed)
            }.value
            history = try DreamHistory.read(home)
            history.indexedCount = totals.stored
            history.pendingCount = totals.pending
        }
        try await syncManifest(batch.rows)
        history.pendingRecordings = recordingWork
        if history.attentionCursor == nil { history.attentionCursor = history.entries.last?.id ?? UUID() }
        history.lastScan = now
        history.scanCounts = Dictionary(grouping: batch.rows.filter { $0.date >= prior }, by: \.source).mapValues(
            \.count)
        history.scanMissing = batch.unavailable
        try history.save(app.home)
        let recentContacts = batch.rows.filter { $0.directKey != nil && !history.held($0) }
        let late = batch.rows.filter { $0.date < prior && history.isNew($0) }
        if !late.isEmpty {
            try await process(
                .late, from: late[0].date, to: prior, rows: late, sources: sources, app: app, library: library, contacts: recentContacts)
        }
        // Once the last pending day is dequeued these older rows can fall
        // outside every subsequent scan, even if the final refresh is interrupted.
        let older = late.prefix { $0.date < lookback }
        if !older.isEmpty { try await syncManifest(Array(older)) }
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
        // Reconcile after the daily loop, once per affected week. Include the
        // last due Sunday even when an older build already advanced past it.
        let latestSunday = ReportWeek.lastDue(at:now).sunday
        var weeks = history.pendingWeeks ?? []
        if latestSunday >= cal.startOfDay(for:initial) { weeks.insert(latestSunday) }
        for sunday in weeks.sorted() {
            try check(app,sources)
            try await engine.makeWeek(ReportWeek(sunday:sunday),app:app,history:history,
                through:now,injected:engine.weeklyAnswer)
            try check(app,sources)
            if history.pendingWeeks?.remove(sunday) != nil { try history.save(home) }
        }
        if (history.pendingCount ?? 0) > 0 { try await syncManifest(batch.rows) }
        try check(app, sources)
        history.lastError = nil
        history.retry = nil
        issue = nil
        let deliveredAt = engine.clock()
        let digest = history.recordAttention(todos: app.desk.todos, now: deliveredAt, replay: engine.replay)
        try history.save(home)
        if let digest, !engine.replay, abs(deliveredAt.timeIntervalSince(now)) < 7200,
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

    private func check(_ app: JarvisStore, _ sources: Set<String>) throws {
        try Task.checkCancellation()
        guard !paused, app.homeAccess == .full, sources == engine.loadSources() else {
            throw MemoryTools.Issue.unavailable
        }
    }
    func process(
        _ stage: DreamStage, from start: Date, to end: Date, rows: [DreamEvidence], sources: Set<String>,
        app: JarvisStore, library: MemoryStore, contacts: [DreamEvidence] = []
    ) async throws {
        running = stage.rawValue
        var pages = try DreamingEngine.pages(rows, limit: min(engine.pageBytes, 320000))
        if pages.isEmpty { pages = [[]] }
        var evidence = [DreamEvidence]()
        if stage.consolidates || stage == .audit || stage == .increment || stage == .late {
            let todoRefs=app.desk.todos.flatMap(\.dreamRefs)+library.allRecords.compactMap(\.privateReminder).flatMap(\.dreamRefs)
            let refs=Set(library.allRecords.flatMap(\.evidenceIDs)).union(todoRefs)
            if !refs.isEmpty {
                let root=engine.sourceRoot ?? app.home.deletingLastPathComponent()
                let project=app.evidenceProject, sessions=engine.sessionRoot
                evidence=try await Task.detached(priority:.utility) {
                    try DreamInputs.joined(root:root,sources:sources,start:Date(timeIntervalSince1970:0),end:end,
                        project:project,sessionRoot:sessions).rows.filter {refs.contains($0.ref)}
                }.value
            }
        }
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
                !self.paused && self.engine.loadSources() == sources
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
        _ day: Date, _ app: JarvisStore, _ library: MemoryStore, _ sources: Set<String>, through: Date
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
        if let saved, saved.generated >= current.saved { return }
        if saved == nil && history.dailyRevisions[stamp] != nil { return }
        guard book.running[key] == nil else { throw RuntimeError.failed("review_busy") }
        running = "review"
        let params: [String: Any] = ["day": stamp, "replace": saved != nil]
        _ = try engine.command("review_generate", args: params, app: app, memories: library, through: ceiling)
        while true {
            let report = try engine.command("review_status", args: ["day": stamp], app: app, memories: library)
            if report["status"] as? String != "running" {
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

    private func recordReview(_ page: BriefingPage, key: BriefingKey, day: Date, through: Date, app: JarvisStore)
        throws
    {
        history = try DreamHistory.read(app.home)
        let stamp = DreamHistory.stamp(day)
        guard history.dailyRevisions[stamp] != page.id else { return }
        history.dailyRevisions[stamp] = page.id
        var entry = DreamEntry(stage: .review, start: day, end: through, replay: engine.replay)
        entry.summary = String(page.body.prefix(400))
        entry.trace = page.autoTrace ?? engine.reviewTraces[key] ?? DreamTrace()
        history.log(entry, rows: [])
        try history.save(app.home)
    }

    func resolve(_ id: String, response: String?, app: JarvisStore) {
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
    func bind(app: JarvisStore, memories: MemoryStore) {
        guard loop == nil else { return }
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
