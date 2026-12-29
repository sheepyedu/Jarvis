import Combine
import Foundation
import SQLite3

#if !ODDOT_ASSISTANT_FIXTURE || !ODDOT_MEMORY_TEST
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
            let fm = FileManager.default
            let benchmark = CommandLine.arguments.contains("--history-perf")
            let historyOnly = benchmark || CommandLine.arguments.contains("--history-only")
            let project = ProcessInfo.processInfo.environment["ODDOT_PROJECT_ROOT"]
            let parent = historyOnly ? project.map { URL(fileURLWithPath: $0) } : nil
            let root = (parent ?? fm.temporaryDirectory).appendingPathComponent("Dream2Checks-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            try expect(WorkBridge.resolve("codex")?.hasSuffix("/mock-assistant") == true, "fixture CLI required")
            try historyPersistence(root)
            try await historyDisplay(root)
            if benchmark { try await historyPerformance(root) }
            if historyOnly { return }
            try deadlines(root)
            try progressLabels()
            try schedule()
            try await deferredPeriodEnd(root)
            try deltaTools()
            try coverage()
            try inspection()
            try await edits(root)
            try await unrestrictedReductions(root)
            try await backgroundPartialUnavailable(root)
            try await coalesceAndCrossDay(root)
            try await notifications(root)
            try manifest(root)
            try await tickets(root)
            print("PASS Dreaming 2.0 offline regression suite")
        } catch {
            print("FAIL Dreaming 2.0", error)
            exit(1)
        }
    }

    static func historyPersistence(_ root: URL) throws {
        let fm = FileManager.default
        let home = root.appendingPathComponent("history-a/desktop")
        let other = root.appendingPathComponent("history-b/desktop")
        let file = DreamHistory.file(home)
        // V1 predates stamp sources, revisions and optional scheduler state. Use
        // fixed-length records and restore mtime to exercise more than size + date.
        func legacy(_ signature: String) -> Data {
            Data(#"""
                {"entries":[],"messages":[],"seen":{"ref":{"at":123,"signature":"\#(signature)"}},
                 "scanCounts":{},"scanMissing":[],"dailyRevisions":{},"feedback":{}}
                """#.utf8)
        }
        func replace(_ home: URL, _ bytes: Data) throws {
            let url = DreamHistory.file(home)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url, options: .atomic)
            try fm.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        }
        func check(_ home: URL, _ signature: String, _ label: String) throws {
            let value = try DreamHistory.read(home)
            let stamp = value.seen["ref"]
            try expect(value.seen.count == 1 && stamp?.signature == signature && stamp?.source == nil
                && stamp?.revision == nil && value.feedback.isEmpty && value.usesDeltaMode, label)
        }
        try replace(home, legacy("A"))
        for _ in 0..<8 { try check(home, "A", "repeated legacy reads") }
        var draft = try DreamHistory.read(home)
        draft.seen["ref"]?.signature = "Z"
        draft.feedback["edit"] = "local"
        try check(home, "A", "unsaved mutations must remain private")

        let writer = try FileHandle(forWritingTo: file)
        try writer.write(contentsOf: legacy("B"))
        try writer.close()
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        try check(home, "B", "same-size edit in place with restored mtime")
        try replace(home, legacy("C"))
        try check(home, "C", "atomic replacement with matching length and mtime")
        try replace(other, legacy("D"))
        try check(other, "D", "switch profile")
        try check(home, "C", "return to original profile")

        try replace(home, Data(repeating: 0x21, count: legacy("C").count))
        for _ in 0..<2 {
            do {
                _ = try DreamHistory.read(home)
                throw Failure(check: "corruption must not return stale or empty history")
            } catch is DecodingError {}
        }
        try replace(home, legacy("E"))
        try check(home, "E", "read repaired ledger")
        try fm.removeItem(at: file)
        let missing = try DreamHistory.read(home)
        try expect(missing.seen.isEmpty && missing.feedback.isEmpty, "deleted history reads as empty")
        try draft.save(home)
        draft.seen.removeAll()
        let disk = try JSONDecoder().decode(DreamHistory.self, from: Data(contentsOf: file))
        let saved = try DreamHistory.read(home)
        try expect(disk.seen["ref"]?.signature == "Z" && saved.seen["ref"]?.signature == "Z"
            && disk.feedback == saved.feedback && saved.feedback["edit"] == "local", "committed snapshot")
        print("PASS legacy history, value isolation, external edits, profile changes, damage, deletion and save")
    }

    static func switchDuringRefresh(_ runtime: DreamRuntime, _ app: OddotStore) async throws {
        let before = runtime.historyRevision
        let leaving = Task { await runtime.refreshForDisplay(app) }
        let returning = Task {
            leaving.cancel()
            await runtime.refreshForDisplay(app)
        }
        let concurrent = Task { await runtime.refreshForDisplay(app) }
        await leaving.value
        await returning.value
        await concurrent.value
        try expect(runtime.historyRevision == before + 1 && runtime.issue == nil, "one install across overlapping refreshes")
    }

    static func historyDisplay(_ root: URL) async throws {
        let app = OddotStore(dataFolder: root.appendingPathComponent("display/desktop"))
        let file = DreamHistory.file(app.home)
        let runtime = DreamRuntime(engine: DreamingEngine(clock: { now }, sources: { [] }, replay: true))
        try DreamSetup(stage: .authorized, days: 30, chosenAt: now, runID: UUID()).store(app.home)
        var h = DreamHistory()
        let entry = DreamEntry(stage: .increment, start: now.addingTimeInterval(-3600), end: now)
        let message = DreamMessage(at: now, kind: "question", title: "A", text: "A", refs: [], replay: false)
        h.initialStart = entry.start
        h.cursor = now
        h.entries = [entry]
        h.messages = [message]
        let bytes = try JSONEncoder().encode(h)
        try bytes.write(to: file, options: .atomic)
        var changes = 0
        let observer = runtime.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        func expectSilent(_ profile: OddotStore, _ label: String) async throws {
            let previous = changes, version = runtime.historyRevision
            for _ in 0..<3 {
                runtime.load(profile)
                await runtime.refreshForDisplay(profile)
            }
            try expect(changes == previous && runtime.historyRevision == version, label)
        }
        let abandoned = Task { await runtime.refreshForDisplay(app) }
        abandoned.cancel()
        await abandoned.value
        try expect(changes == 0 && runtime.history.cursor == nil, "cancelled display cannot publish history")
        try bytes.write(to: file, options: .atomic)
        try await switchDuringRefresh(runtime, app)
        try expect(changes == 1 && runtime.history.cursor == now, "returning display receives the new ledger")
        let revision = runtime.historyRevision
        try await expectSilent(app, "unchanged history stays silent on reentry")
        let pause = file.deletingLastPathComponent().appendingPathComponent("paused")
        try Data().write(to: pause)
        await runtime.refreshForDisplay(app)
        try expect(runtime.paused && changes == 2 && runtime.historyRevision == revision, "only pause changed")
        try FileManager.default.removeItem(at: pause)
        runtime.load(app)
        try expect(!runtime.paused && changes == 3 && runtime.historyRevision == revision, "only pause cleared")
        app.prepareFirstDream(engine: runtime.engine)
        try expect(try DreamSetup.load(app.home).completedNotice == true, "pending first-pass notice")

        let damaged = Data("invalid".utf8)
        try damaged.write(to: file, options: .atomic)
        await runtime.refreshForDisplay(app)
        try expect(runtime.issue == "history_unreadable" && runtime.historyRevision == revision
            && runtime.history.cursor == now && runtime.history.entries.first?.id == entry.id
            && runtime.history.messages.first?.id == message.id, "keep the last good snapshot of the same profile")
        try await expectSilent(app, "repeated read errors stay silent")
        let library = MemoryStore(folder: root.appendingPathComponent("display/memory"))
        do {
            try await runtime.advance(to: now, app: app, library: library, manual: true)
            throw Failure(check: "must not advance with an unreadable ledger")
        } catch MemoryTools.Issue.unavailable {}
        try expect(try Data(contentsOf: file) == damaged, "never overwrite a damaged ledger")
        h.cursor = now.addingTimeInterval(60)
        try h.save(app.home)
        await runtime.refreshForDisplay(app)
        try expect(runtime.issue == nil && runtime.history.cursor == h.cursor && runtime.historyRevision == revision + 1,
            "display recovers after a committed change")
        let other = OddotStore(dataFolder: root.appendingPathComponent("display-other/desktop"))
        let otherFile = DreamHistory.file(other.home)
        try FileManager.default.createDirectory(at: otherFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try damaged.write(to: otherFile, options: .atomic)
        await runtime.refreshForDisplay(other)
        try expect(runtime.issue == "history_unreadable" && runtime.history.cursor == nil
            && runtime.history.entries.isEmpty && runtime.history.messages.isEmpty, "no history carried into broken profile")
        try await expectSilent(other, "repeated errors after switching profiles stay silent")
        var repaired = DreamHistory()
        repaired.cursor = now.addingTimeInterval(120)
        try repaired.save(other.home)
        runtime.load(other)
        try expect(runtime.issue == nil && runtime.history.cursor == repaired.cursor && runtime.history.messages.isEmpty,
            "load repaired profile without restoring previous messages")
        runtime.load(app)
        try expect(runtime.history.cursor == h.cursor && runtime.history.messages.first?.id == message.id,
            "restore original profile")
        try FileManager.default.removeItem(at: file)
        await runtime.refreshForDisplay(app)
        try expect(runtime.history.cursor == nil && runtime.history.entries.isEmpty && runtime.history.messages.isEmpty
            && runtime.issue == nil, "display clears deleted history")
        try await expectSilent(app, "repeated missing ledger stays silent")
        try h.save(app.home)
        await runtime.refreshForDisplay(app)
        try expect(runtime.history.cursor == h.cursor && runtime.issue == nil, "display recovers after recreation")
        print("PASS display cancellation, concurrent refresh, first notice, silent reloads, damaged profiles and recovery")
    }

    // Tools/check-dream2.sh --history-only runs the small regressions. Use
    // --history-perf to also time a large ledger, replacing it to force misses.
    static func historyPerformance(_ root: URL) async throws {
        let home = root.appendingPathComponent("history-perf/desktop")
        let file = DreamHistory.file(home)
        let day = Calendar.current.startOfDay(for: now)
        let perDay = 8_192
        let count = 70 * perDay
        let entries = 50, messages = 20
        func fixture() -> DreamHistory {
            var h = DreamHistory()
            h.cursor = now
            h.seen.reserveCapacity(count)
            for i in 0..<count {
                let ref = String(format: "%024x", i)
                let seconds = i % perDay * 10 - i / perDay * 86400
                h.seen[ref] = DreamStamp(at: day.addingTimeInterval(Double(seconds) + 0.125),
                    signature: String(ref.suffix(20)), source: i.isMultiple(of: 2) ? "calendar" : "wechat")
                if i == 0 { h.heldRefs = [ref] }
            }
            for i in 0..<entries {
                let start = day.addingTimeInterval(Double(i + 1 - entries) * 86400)
                h.entries.append(DreamEntry(stage: .daily, start: start, end: start.addingTimeInterval(86400),
                    saved: start, summary: "day \(i)"))
            }
            for i in 0..<messages {
                h.messages.append(DreamMessage(at: day.addingTimeInterval(Double(i + 1)), kind: "question",
                    title: "item \(i)", text: "fixture", refs: [], replay: false))
            }
            return h
        }
        func verify(_ h: DreamHistory) throws {
            try expect(h.seen.count == count && h.entries.count == entries && h.messages.count == messages,
                "large ledger shape")
        }
        func elapsed(_ start: UInt64) -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        func measure(_ label: String, _ n: Int, _ run: @MainActor () async throws -> Void) async throws {
            var times = [Double]()
            for _ in 0..<n {
                let start = DispatchTime.now().uptimeNanoseconds
                try await run()
                times.append(elapsed(start))
            }
            times.sort()
            let median = (times[(n - 1) / 2] + times[n / 2]) / 2
            print("PERF \(label) n=\(n)", String(format: "ms total=%.4f median=%.4f min=%.4f max=%.4f",
                times.reduce(0, +), median, times[0], times[n - 1]))
        }
        do {
            let h = fixture()
            try await measure("save", 1) { try h.save(home) }
            try await measure("read.after-save", 1) { try verify(DreamHistory.read(home)) }
        }
        let bytes = try Data(contentsOf: file)
        print("PERF history bytes=\(bytes.count) seen=\(count) entries=\(entries) messages=\(messages) events/day=\(perDay)")
        try await measure("decode", 3) { try verify(JSONDecoder().decode(DreamHistory.self, from: bytes)) }
        try bytes.write(to: file, options: .atomic)
        try await measure("read.first", 1) { try verify(DreamHistory.read(home)) }
        try await measure("read.repeat", 10) { try verify(DreamHistory.read(home)) }

        let app = OddotStore(dataFolder: home)
        let runtime = DreamRuntime(engine: DreamingEngine(clock: { now }, sources: { [] }, replay: true))
        try DreamSetup(stage: .authorized, days: 30, chosenAt: now, runID: UUID(), completedNotice: true).store(home)
        try bytes.write(to: file, options: .atomic)
        try await measure("setup.completed", 1) { app.prepareFirstDream(engine: runtime.engine) }
        try expect(app.firstDream?.completedNotice == true && !app.firstReady, "no repeat first-pass notice")
        try bytes.write(to: file, options: .atomic)
        let start = DispatchTime.now().uptimeNanoseconds
        let pulse = Task { @MainActor in elapsed(start) }
        await runtime.refreshForDisplay(app)
        let first = elapsed(start)
        try verify(runtime.history)
        print(String(format: "PERF display.first ms total=%.4f mainActorProbe=%.4f", first, await pulse.value))
        var changes = 0
        let observer = runtime.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        try await measure("display.repeat", 5) {
            await runtime.refreshForDisplay(app)
            try verify(runtime.history)
        }
        print("PERF display.repeat objectWillChange=\(changes)")
        changes = 0
        try await measure("load.repeat", 5) {
            runtime.load(app)
            try verify(runtime.history)
        }
        print("PERF load.repeat objectWillChange=\(changes)")
        try await measure("day.summary", 11) {
            let s = DreamDaySummary(history: runtime.history, day: day)
            try expect(s.events == perDay && s.bins.reduce(0, +) == perDay && s.withheld == 1
                && s.sources.count == 2 && s.digest == "day \(entries - 1)" && s.message?.title == "item \(messages - 1)",
                "large day summary")
        }
        try bytes.write(to: file, options: .atomic)
        changes = 0
        try await measure("display.concurrent", 1) { try await switchDuringRefresh(runtime, app) }
        try verify(runtime.history)
        try expect(changes == 1, "one publication for concurrent cold reads")
        print("PERF display.concurrent objectWillChange=\(changes)")
    }

    static func deadlines(_ root: URL) throws {
        let app = OddotStore(dataFolder: root.appendingPathComponent("settings/desktop"))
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
            let app = OddotStore(dataFolder: base.appendingPathComponent("desktop"))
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
                    end: day, replay: true, sources: ["oddot": 1])]
            }
            history.backgroundQueue = [DreamDeferredItem(id: "bulkLate/" + DreamHistory.stamp(day),
                kind: .bulkLate, day: day, enqueuedAt: morning.addingTimeInterval(-90_000),
                sources: ["oddot"], nextAttemptAt: morning.addingTimeInterval(60))]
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
        let app = OddotStore(dataFolder: root.appendingPathComponent("edits/desktop"))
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
        let app = OddotStore(dataFolder: root.appendingPathComponent("unrestricted/desktop"))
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
        let app = OddotStore(dataFolder: base.appendingPathComponent("desktop"))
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
                enqueuedAt: today.addingTimeInterval(-90_000), sources: ["oddot", "gmail"], eventCount: 1)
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
        try expect(stages.count == 1, "bulkLate digested available oddot rows despite gmail unavailable")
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
        let app = OddotStore(dataFolder: base.appendingPathComponent("desktop"))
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
        let missedApp = OddotStore(dataFolder: missedBase.appendingPathComponent("desktop"))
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
        let suite = "local.oddot.dream2.notif." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var sent = [String]()
        let client = DreamNotifications.Client(
            install: { _ in }, access: { .allowed }, request: { true },
            send: { sent.append($0.identifier) }, activate: {})
        let service = DreamNotifications(client: client, defaults: defaults, calendar: cal)
        let app = OddotStore(dataFolder: root.appendingPathComponent("notif/desktop"))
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

        let isolatedName = "local.oddot.merge." + UUID().uuidString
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
