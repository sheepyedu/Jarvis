import Foundation
import SQLite3

/// Exercises the real timeline reader, stores and scheduler with isolated
/// profiles. All model calls are injected and replay mode suppresses alerts.
@MainActor
enum RuntimeChecks {
    private enum FixtureError: Error { case interrupted, unexpectedlySucceeded }

    // A Sunday and the last day of the month. Use local dates, as the scheduler does.
    private static func time(_ hour: Int, _ minute: Int = 0, days: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let day = cal.date(from: DateComponents(year: 2026, month: 5, day: 31, hour: hour, minute: minute))!
        return cal.date(byAdding: .day, value: days, to: day)!
    }

    private struct Call {
        let stage: DreamStage
        let rows: [DreamEvidence]
        let prompt: String
    }

    @MainActor private final class Profile {
        let app: JarvisStore
        let library: MemoryStore
        let root: URL
        var now: Date
        var calls: [Call] = []
        var reviews: [String] = []
        var sources = Set<String>()
        var failReview = false
        var revokeDuringReview = false
        var respond: (Call) throws -> String = { _ in #"{"edits":[]}"# }
        private(set) var runtime: DreamRuntime!
        private(set) var book: BriefingStore!

        init(root: URL, cursor: Date) throws {
            self.root = root
            now = cursor
            app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
            library = MemoryStore(folder: root.appendingPathComponent("memory"))
            var history = DreamHistory()
            history.cursor = cursor
            history.initialStart = time(0, days: -42)
            history.nextDaily = Calendar.current.startOfDay(for: cursor)
            try history.save(app.home)
            restart()
        }

        func restart() {
            book = BriefingStore { [unowned self] prompt in
                self.reviews.append(prompt)
                if self.revokeDuringReview { self.app.homeAccess = .memory }
                if self.failReview { throw FixtureError.interrupted }
                return "REVIEW_\(self.reviews.count)"
            }
            let engine = DreamingEngine(
                book: book, clock: { [unowned self] in self.now },
                sources: { [unowned self] in self.sources }, replay: true, sourceRoot: root,
                answer: { [unowned self] prompt in
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    let rows = prompt.split(separator: "\n").compactMap {
                        try? decoder.decode(DreamEvidence.self, from: Data($0.utf8))
                    }
                    let stage = DreamStage(rawValue: self.runtime.running!)!
                    let call = Call(stage: stage, rows: rows, prompt: prompt)
                    self.calls.append(call)
                    return try self.respond(call)
                })
            runtime = DreamRuntime(engine: engine)
        }

        @discardableResult
        func advance(_ target: Date) async throws -> DreamHistory {
            now = target
            try await runtime.advance(to: target, app: app, library: library)
            return try DreamHistory.read(app.home)
        }

        func expectBlocked(_ target: Date) async throws {
            do {
                try await advance(target)
                throw FixtureError.unexpectedlySucceeded
            } catch MemoryTools.Issue.unavailable {}
        }
    }

    static func run(root: URL) async throws {
        let base = root.appendingPathComponent("runtime-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try await retrySchedule(base.appendingPathComponent("retry-schedule"))
        for age in [0, 1] {
            for mixed in [true, false] {
                try await offlineDay(base.appendingPathComponent("offline-\(age)-\(mixed)"), age: age, mixed: mixed)
            }
        }
        print("PASS mixed and recording-only interruption today and yesterday, offline review, restored and stable")
        try await promptBudget(base.appendingPathComponent("prompt-budget"))
        try await sunday(base.appendingPathComponent("sunday"))
        try await intervals(base.appendingPathComponent("intervals"))
        try await increments(base.appendingPathComponent("increment"))
        try await recovery(base.appendingPathComponent("recovery"))
        try await revertedNote(base.appendingPathComponent("reverted-note"))
        for age in [1, 7, 9] {
            try await interruptedRecording(base.appendingPathComponent("recording-\(age)"), age: age)
        }
        try await interruptedRecording(base.appendingPathComponent("deleted-recording"), age: 9, change: .deleted)
        try await interruptedRecording(base.appendingPathComponent("new-recording"), age: 7, change: .added)
        try await interruptedRecording(base.appendingPathComponent("other-correction"), age: 3, change: .note)
        try await interruptedRecording(base.appendingPathComponent("legacy-note"), age: 3, change: .legacyNote)
        try await interruptedRecording(base.appendingPathComponent("failed-review"), age: 9, change: .review)
        print("PASS: Reverted notes and interrupted recording days across the seven-day lookback.")
        try await reviewPermission(base.appendingPathComponent("review-permission"))
        try await futureData(base.appendingPathComponent("future"))
        try await consolidation(base.appendingPathComponent("calendar"))
        try await fullDay(base.appendingPathComponent("full-day"), declineBatch: false)
        try await fullDay(base.appendingPathComponent("partial-day"), declineBatch: true)
        print("PASS: 12 periods including merged backlog, complete and partially declined days, disclosure and restart idempotence.")
        print(
            "PASS: Dreaming runtime, two-hour boundaries, proactive questions, late corrections, daily/weekly/monthly, retry and scope."
        )
    }

    private static func revertedNote(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(20))
        let day = String(Int(time(0).timeIntervalSince1970))
        var expected = [String]()
        for (i, note) in ["GO", "CANCEL", "GO", "GO", "CANCEL", "GO"].enumerated() {
            if expected.last != note { expected.append(note) }
            p.app.desk.notes[day] = note
            p.restart()
            let before = try DreamHistory.read(p.app.home)
            let input = try DreamInputs.read(root: root, sources: [], start: time(0), end: p.now)
            func ticket(_ state: DreamHistory) -> String {
                DreamPass(p.app, p.library, stage: .late, start: time(0), end: before.cursor!, replay: true,
                          rows: input.rows, history: state, allowed: { true }).ticket.key
            }
            let key = ticket(before)
            let history = try await p.advance(time(22, i * 5))
            precondition(input.rows.count == 1 && input.rows[0].text == note && !history.isNew(input.rows[0]))
            precondition(ticket(history) == key && history.entries.last { $0.stage == .late }?.pageKey == key)
            precondition(history.pendingCount == 0 && p.reviews.count == expected.count)
            for stage in [DreamStage.late, .daily] {
                let entries = history.entries.filter { $0.stage == stage }
                precondition(p.calls.filter { $0.stage == stage }.flatMap(\.rows).map(\.text) == expected)
                precondition(Set(entries.compactMap(\.pageKey)).count == expected.count)
            }
        }
    }

    private enum RecordingChange { case unchanged, deleted, added, note, legacyNote, review }

    private static func interruptedRecording(_ root: URL, age: Int, change: RecordingChange = .unchanged) async throws {
        let p = try Profile(root: root, cursor: time(8))
        let source = "just-press-record"
        p.sources = [source]
        let folder = root.appendingPathComponent(source)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("events.sqlite3")
        if change == .added {
            let first = try await p.advance(time(8))
            precondition(!first.scanMissing.contains(source))
        }
        if age == 7 {
            p.app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "CHAT", time: time(11, days: -age))])]
        }
        let day = time(0, days: -age)
        func ms(_ hour: Int) -> Int { Int(time(hour, days: -age).timeIntervalSince1970 * 1000) }
        func execute(_ sql: String) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(file.path, &db) == SQLITE_OK,
                sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw MemoryTools.Issue.unavailable }
        }
        // On day seven the second line falls exactly on the ordinary scan boundary.
        try execute("""
            CREATE TABLE recordings(id TEXT PRIMARY KEY,done INTEGER,basis TEXT);
            CREATE TABLE lines(id TEXT PRIMARY KEY,recording TEXT,ts INTEGER,start REAL,speaker TEXT,kind TEXT,body TEXT);
            INSERT INTO recordings VALUES ('r',1,'filename');
            INSERT INTO lines VALUES ('a','r',\(ms(1)),0,'我','闲聊','EARLY'),('b','r',\(ms(8)),1,'我','闲聊','BOUNDARY');
            """)
        if change == .review {
            try await retryRecordingReview(p, day: day)
            return
        }
        p.respond = { call in
            if call.stage == .daily { throw FixtureError.interrupted }
            return #"{"edits":[]}"#
        }
        do {
            try await p.advance(time(8, 5))
            throw FixtureError.unexpectedlySucceeded
        } catch FixtureError.interrupted {}
        let partial = try DreamHistory.read(p.app.home)
        precondition(partial.entries.map(\.stage) == [.late] && partial.pendingDays == [day])
        precondition(partial.recordingRevision == "1.1" && partial.cursor == time(8))
        if change == .deleted {
            try execute("DELETE FROM lines")
            p.restart()
            let removed = try await p.advance(time(10))
            precondition(removed.pendingDays?.isEmpty == true && removed.entries.map(\.stage) == [.late])
            precondition(removed.pendingCount == 0 && p.reviews.isEmpty)
            return
        }
        p.respond = { _ in #"{"edits":[]}"# }
        if change == .note || change == .legacyNote {
            try await correctWhileDisabled(p, day: day, legacy: change == .legacyNote)
            return
        }
        if change == .added {
            // A missing database blocks recovery, unlike an empty first sync.
            let backup = folder.appendingPathComponent("backup")
            try FileManager.default.moveItem(at: file, to: backup)
            p.restart()
            let missing = try await p.advance(time(14))
            precondition(missing.pendingDays == [day] && missing.scanMissing.contains(source))
            precondition(missing.entries.map(\.stage) == [.late, .daily, .review])
            precondition(p.calls.last?.rows.map(\.text) == ["CHAT"] && p.reviews.count == 1)
            try FileManager.default.moveItem(at: backup, to: file)
            try execute("""
                INSERT INTO recordings VALUES ('s',1,'filename');
                INSERT INTO lines VALUES ('c','s',\(ms(12)),0,'我','闲聊','NEW');
                """)
        } else if age >= 7 {
            // Same recording revision. An unrelated older day must stay outside the scan.
            let other = Int(time(1, days: -8).timeIntervalSince1970 * 1000)
            try execute("INSERT INTO lines VALUES ('c','r',\(other),2,'我','闲聊','OUTSIDE')")
            // Simulate a restart with the pre-refresh manifest from an earlier build.
            if age == 9 {
                var legacy = partial
                legacy.pendingRecordings = nil
                try legacy.save(p.app.home)
            }
            let stale = try DreamManifest.sync(home: p.app.home, at: p.now, rows: p.calls[0].rows, seen: [:])
            precondition(stale.pending == p.calls[0].rows.count)
            let paused = folder.appendingPathComponent("paused")
            if age == 7 { try Data().write(to: paused) } else { p.sources = [] }
            p.restart()
            let unavailable = try await p.advance(time(14))
            precondition(unavailable.pendingDays == [day])
            if age == 7 {
                // The chat was committed with the recording. It must not be
                // blocked while the recording is paused.
                precondition(unavailable.entries.map(\.stage) == [.late, .daily, .review])
                precondition(p.calls.last?.rows.map(\.text) == ["CHAT"] && p.reviews.count == 1)
                // The chat at 11:00 has now fallen outside the ordinary lookback.
                precondition(unavailable.cursor == time(14) && unavailable.scanMissing.contains(source))
                try FileManager.default.removeItem(at: paused)
                p.app.desk.chats[0].entries.append(Entry(user: true, text: "UNSEEN", time: time(9, days: -age)))
            } else {
                precondition(unavailable.entries.map(\.stage) == [.late] && p.reviews.isEmpty)
            }
            p.sources = [source]
        }
        p.restart()
        let done = try await p.advance(time(16))
        let mixed = age == 7
        var stages: [DreamStage] = [.late]
        if mixed { stages += [.daily, .review] }
        if change == .added { stages.append(.late) }
        stages += [.daily, .review]
        precondition(done.entries.map(\.stage) == stages && done.scanMissing.isEmpty,
                     "age=\(age) change=\(change) unexpected stages \(done.entries.map(\.stage))")
        precondition(done.entries[0].id == partial.entries[0].id && done.entries[stages.count - 2].start == day)
        let original = age == 7 ? ["EARLY", "BOUNDARY", "CHAT"] : ["EARLY", "BOUNDARY"]
        let expected = change == .added ? original + ["NEW"] : original
        precondition(done.pendingDays?.isEmpty == true && done.pendingCount == 0 && done.seen.count == expected.count)
        let totals = try DreamManifest.totals(home: p.app.home)
        precondition(totals.pending == 0 && totals.stored == expected.count)
        p.restart()
        let stable = try await p.advance(time(18))
        precondition(stable.entries.map(\.id) == done.entries.map(\.id) && p.reviews.count == (mixed ? 2 : 1))
        var retries: [DreamStage] = mixed ? [.daily] : []
        var retryRows: [[String]] = mixed ? [["CHAT"]] : []
        if change == .added { retries.append(.late); retryRows.append(["NEW"]) }
        retries.append(.daily)
        retryRows.append(expected)
        precondition(p.calls.map(\.stage) == [.late, .daily] + retries)
        precondition(p.calls.map { $0.rows.map(\.text) } == [original, original] + retryRows)
    }

    private static func retryRecordingReview(_ p: Profile, day: Date) async throws {
        p.app.desk.notes[String(Int(day.timeIntervalSince1970))] = "PRIOR_NOTE"
        let input = try DreamInputs.read(root: p.root, sources: [], start: day, end: time(8))
        var history = try DreamHistory.read(p.app.home)
        history.log(DreamEntry(stage: .initial, start: day, end: time(8)), rows: input.rows)
        try history.save(p.app.home)
        p.failReview = true
        do {
            try await p.advance(time(10))
            throw FixtureError.unexpectedlySucceeded
        } catch DreamRuntime.RuntimeError.failed("review_failed") {}
        let partial = try DreamHistory.read(p.app.home)
        precondition(partial.entries.map(\.stage) == [.initial, .late, .daily] && partial.pendingDays == [day])
        p.failReview = false
        p.restart()
        let done = try await p.advance(time(12))
        precondition(done.entries.map(\.stage) == [.initial, .late, .daily, .review])
        precondition(done.entries[2].id == partial.entries[2].id && done.pendingDays?.isEmpty == true)
        precondition(p.calls.map(\.stage) == [.late, .daily] && p.reviews.count == 2)
        precondition(p.calls[1].rows.map(\.text) == ["PRIOR_NOTE", "EARLY", "BOUNDARY"])
    }

    private static func correctWhileDisabled(_ p: Profile, day: Date, legacy: Bool) async throws {
        let key = String(Int(day.timeIntervalSince1970))
        p.sources = []
        p.app.desk.notes[key] = "NOTE"
        p.restart()
        let note = try await p.advance(time(10))
        precondition(note.entries.map(\.stage) == [.late, .late, .daily, .review] && note.pendingDays == [day])
        precondition(p.calls.last?.rows.map(\.text) == ["NOTE"] && p.reviews.count == 1)
        p.restart()
        let retry = try await p.advance(time(12))
        precondition(retry.entries.map(\.id) == note.entries.map(\.id) && retry.pendingDays == [day])
        p.sources = ["just-press-record"]
        p.restart()
        let restored = try await p.advance(time(14))
        precondition(restored.entries.dropFirst(note.entries.count).map(\.stage) == [.daily, .review])
        precondition(p.calls.last?.rows.map(\.text) == ["NOTE", "EARLY", "BOUNDARY"] && p.reviews.count == 2)
        precondition(restored.pendingDays?.isEmpty == true && restored.pendingCount == 0)

        // A past recording alone must not hold up an unrelated note on restart.
        p.sources = []
        p.app.desk.notes[key] = "REVISED"
        p.respond = { call in
            if call.stage == .daily { throw FixtureError.interrupted }
            return #"{"edits":[]}"#
        }
        do {
            try await p.advance(time(16))
            throw FixtureError.unexpectedlySucceeded
        } catch FixtureError.interrupted {}
        if legacy {
            var old = try DreamHistory.read(p.app.home)
            old.pendingRecordings = nil
            try old.save(p.app.home)
        }
        p.respond = { _ in #"{"edits":[]}"# }
        p.restart()
        let revised = try await p.advance(time(18))
        precondition(revised.entries.dropFirst(restored.entries.count).map(\.stage) == [.late, .daily, .review])
        precondition(revised.pendingDays?.isEmpty == true && p.calls.last?.rows.map(\.text) == ["REVISED"])
    }

    private static func retrySchedule(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(8))
        p.app.homeAccess = .full
        let account = WorkAccount(signedIn: true, limits: [
            WorkLimit(id: "primary", remaining: 0, minutes: 300, reset: time(10))])
        p.app.account = account
        p.runtime.recordFailure("quota_exhausted", app: p.app)
        p.restart()
        p.runtime.load(p.app)
        precondition(p.runtime.history.retry?.next == time(10).addingTimeInterval(5))
        precondition(!p.runtime.canStart(at: time(9), manual: false))
        precondition(p.runtime.canStart(at: time(9), manual: true))
        precondition(p.runtime.canStart(at: time(10, 1), manual: false))
        p.runtime.recordFailure("cli_unavailable", app: p.app)
        precondition(p.runtime.history.retry?.next == time(8, 1))
        p.runtime.recordFailure("cli_unavailable", app: p.app)
        precondition(p.runtime.history.retry?.next == time(8, 2))
        p.runtime.setPaused(true, app: p.app)
        try await p.expectBlocked(time(9))
        p.runtime.setPaused(false, app: p.app)
        let restored = try await p.advance(time(10, 1))
        precondition(restored.lastError == nil && restored.retry == nil && p.runtime.issue == nil)
        p.restart()
        p.runtime.load(p.app)
        precondition(p.runtime.issue == nil && p.runtime.history.retry == nil)
        print("PASS durable quota deadline, manual resume, startup backoff, pause and clearance after restart")
    }

    private static func offlineDay(_ root: URL, age: Int, mixed: Bool) async throws {
        let p = try Profile(root: root, cursor: time(8))
        p.app.homeAccess = .full
        let day = time(0, days: -age)
        let source = "just-press-record"
        p.sources = [source]
        let dir = root.appendingPathComponent(source)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("events.sqlite3")
        let off = dir.appendingPathComponent("offline")
        let ts = Int(time(1, days: -age).timeIntervalSince1970 * 1000)
        var db: OpaquePointer?
        precondition(sqlite3_open(file.path, &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE recordings(id TEXT PRIMARY KEY,done INTEGER,basis TEXT);
            CREATE TABLE lines(id TEXT PRIMARY KEY,recording TEXT,ts INTEGER,start REAL,speaker TEXT,kind TEXT,body TEXT);
            INSERT INTO recordings VALUES ('r',1,'filename');
            INSERT INTO lines VALUES ('a','r',\(ts),0,'A','test','REC');
            """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        if mixed { p.app.desk.notes[String(Int(day.timeIntervalSince1970))] = "NOTE" }
        p.respond = { call in
            if call.stage == .daily { throw FixtureError.interrupted }
            return #"{"edits":[]}"#
        }
        do {
            try await p.advance(age == 0 ? time(21, 31) : time(8, 5))
            throw FixtureError.unexpectedlySucceeded
        } catch FixtureError.interrupted {}
        let late = p.calls[0].rows
        if mixed {
            for page in [late, Array(late.reversed())] {
                var split = DreamHistory()
                page.forEach { split.enqueueLate([$0]) }
                precondition(split.pendingRecordings?[day] == .otherChanges)
            }
        }
        try FileManager.default.moveItem(at: file, to: off)
        p.respond = { _ in #"{"edits":[]}"# }
        p.restart()
        let missing = try await p.advance(age == 0 ? time(22, 5) : time(10))
        precondition(missing.pendingDays == [day] && p.reviews.count == (mixed ? 1 : 0))
        if mixed { precondition(p.calls.last?.rows.map(\.text) == ["NOTE"]) }
        p.restart()
        let repeated = try await p.advance(age == 0 ? time(22, 10) : time(12))
        precondition(repeated.entries.map(\.id) == missing.entries.map(\.id))
        try FileManager.default.moveItem(at: off, to: file)
        p.restart()
        let restored = try await p.advance(age == 0 ? time(22, 20) : time(14))
        precondition(restored.pendingDays?.isEmpty == true && restored.pendingRecordings?.isEmpty == true)
        precondition(p.calls.last?.rows.map(\.text) == (mixed ? ["NOTE", "REC"] : ["REC"]))
        precondition(p.reviews.count == (mixed ? 2 : 1))
        p.restart()
        let stable = try await p.advance(age == 0 ? time(22, 30) : time(16))
        precondition(stable.entries.map(\.id) == restored.entries.map(\.id))
    }

    // Exercise the real page assembler and scheduler, including crash recovery.
    private static func promptBudget(_ root:URL) async throws {
        let p = try Profile(root:root,cursor:time(8))
        let moment = time(7)
        let text = String(repeating:"中文资料",count:227)
        let items = (0..<108).map { i in
            Entry(user:true,text:"消息\(i) " + text,time:time(8).addingTimeInterval(Double(i+1)))
        }
        p.app.desk.chats = [ChatLog(entries:items)]
        let title = String(repeating:"长期记忆",count:22)
        let cards:[MemoryRecord] = (0..<1000).map { i in
            MemoryRecord(title:"\(i) " + title,body:text,category:i < 155 ? .projects:.knowledge,updated:moment,occurred:moment)
        }
        precondition(p.library.commitConsolidation(cards))
        let batch = try DreamInputs.joined(root:root,sources:[],start:time(8),end:time(10),project:p.app.evidenceProject)
        let raw = try DreamingEngine.pages(batch.rows,limit:320000)
        precondition(raw.count == 1 && raw[0].count == 108)
        for count in [0,240,450,600,680,700,800,1000] {
            let probe = try Profile(root:root.appendingPathComponent("scale-\(count)"),cursor:time(8))
            if count > 0 { precondition(probe.library.commitConsolidation(Array(cards.prefix(count)))) }
            probe.app.desk.chats = [ChatLog(entries:items)]
            let done = try await probe.advance(time(10))
            precondition(done.cursor == time(10) && done.seen.count == 108)
            let sizes = probe.calls.map { $0.prompt.utf8.count }
            precondition(!sizes.isEmpty && sizes.allSatisfy { $0 <= DreamPromptBudget.pageTarget })
            precondition(probe.calls.flatMap(\.rows).map(\.ref) == raw[0].map(\.ref))
            if count == 0 { precondition(sizes.count == 1) }
            if count == 1000 { precondition(sizes.count > 1) }
            print("PASS scale cards=\(count) rows=108 bytes=\(sizes)")
        }
        var attempts = 0
        p.respond = { call in
            precondition(call.prompt.utf8.count <= DreamPromptBudget.pageTarget)
            precondition(call.prompt.contains("memory_lookup") && call.prompt.contains("长期关系"))
            attempts += 1
            if attempts == 2 {throw FixtureError.interrupted}
            return #"{"edits":[]}"#
        }
        do {
            try await p.advance(time(10))
            throw FixtureError.unexpectedlySucceeded
        } catch FixtureError.interrupted {}
        let partial = try DreamHistory.read(p.app.home)
        precondition(partial.cursor == time(8) && partial.entries.last?.finalPage == false)
        precondition(partial.entries.last?.splitAncestors?.isEmpty == false)
        precondition(partial.seen.count > 0 && partial.seen.count < 108)
        let delivered = p.calls[0].rows
        p.calls = []
        p.restart()
        let final = try await p.advance(time(10))
        let combined = delivered + p.calls.flatMap(\.rows)
        precondition(final.seen.count == 108 && final.cursor == time(10) && final.entries.last?.finalPage == true)
        precondition(combined.map(\.ref) == batch.rows.map(\.ref))
        precondition(final.entries.reduce(0){$0+$1.count} == 108)
        let again = try await p.advance(time(10))
        precondition(again.entries.count == final.entries.count)
        print("PASS real prompt budget: 1,000 cards, 108 long events split; interruption and retry, complete ordered coverage, no duplicate")
    }
    private static func sunday(_ root:URL) async throws {
        let p = try Profile(root:root,cursor:time(20))
        let week = ReportWeek(sunday:time(0))
        let key = BriefingKey(.weekly,day:time(0),home:p.app.home)
        var requests = [String]()
        var fail = false
        func subscribe() {
            p.runtime.engine.weeklyAnswer = { prompt in
                requests.append(prompt)
                if fail { throw FixtureError.interrupted }
                return "weekly-\(requests.count)"
            }
        }
        func seed(_ days:Int,_ content:String) throws {
            let one = BriefingKey(.review,day:time(0,days:days),home:p.app.home)
            try FileManager.default.createDirectory(at:one.url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONEncoder().encode(BriefingPage(body:content)).write(to:one.url,options:.atomic)
        }
        for day in -6 ... -1 {try seed(day,"weekday \(day)")}
        subscribe()
        try await p.advance(time(21,59))
        precondition(requests.isEmpty)
        try await p.advance(time(22))
        precondition(requests.count == 1 && requests[0].contains("weekday -6") && requests[0].contains("weekday -1"))
        precondition(p.book.pages[key]?.body == "weekly-1" && p.reviews.isEmpty)
        let original = try Data(contentsOf:key.url)
        p.restart();subscribe()
        try await p.advance(time(2,days:1))
        precondition(requests.count == 1)
        // A Sunday event arrives after the scheduler has already closed Sunday.
        p.app.desk.chats = [ChatLog(entries:[Entry(user:true,text:"late evidence",time:time(19))])]
        fail = true
        do {
            try await p.advance(time(2,10,days:1))
            throw FixtureError.unexpectedlySucceeded
        } catch DreamRuntime.RuntimeError.failed {}
        let intact = try Data(contentsOf:key.url)
        precondition(intact == original && requests.count == 2 && requests.last!.contains("REVIEW_1"))
        fail = false
        p.restart();subscribe()
        try await p.advance(time(2,20,days:1))
        precondition(p.book.pages[key]?.body == "weekly-3")
        try await p.advance(time(2,30,days:1))
        precondition(requests.count == 3)
        // Reconcile a missing previous Sunday after an older app advanced to Monday.
        try FileManager.default.removeItem(at:key.url)
        p.restart();subscribe()
        try await p.advance(time(3,days:1))
        precondition(requests.count == 4 && p.book.pages[key]?.body == "weekly-4")
        try JSONEncoder().encode(BriefingPage(body:"manual")).write(to:key.url,options:.atomic)
        p.restart();subscribe()
        try await p.advance(time(4,days:1))
        precondition(p.book.pages[key]?.body == "manual" && requests.count == 4)
        let empty = try Profile(root:root.appendingPathComponent("empty"),cursor:time(20))
        empty.runtime.engine.weeklyAnswer = { _ in preconditionFailure("empty week") }
        try await empty.advance(time(2,days:1))
        precondition(ReportWeek.history(home:empty.app.home).isEmpty && ReportWeek.history(home:p.app.home) == [week])
        print("PASS Sunday off, late revision, failed replacement keeps original, Monday retry, no duplicates, manual and empty weeks")
    }

    /// Resume at noon after the sixth two-hour window. That window contains both a
    /// chat and a user-created todo, which would otherwise reappear as model context.
    private static func fullDay(_ root: URL, declineBatch: Bool) async throws {
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            hour == 24 ? time(0, days: -1) : time(hour, minute, days: -2)
        }
        let p = try Profile(root: root, cursor: at(0))
        let markers = (0..<12).map { "WINDOW_\($0)_EVENT" }
        let entries = markers.enumerated().map { i, text in
            Entry(user: true, text: text, time: at(i * 2))
        }
        let todo = "BATCH_TODO"
        p.app.desk.chats = [ChatLog(entries: entries)]
        p.app.desk.todos = [JournalTodo(text: todo, created: at(10, 1))]
        let batch = [markers[5], todo]
        p.respond = { call in
            if declineBatch && call.stage == .increment && call.rows.map(\.text) == batch {
                throw WorkIssue.contentRestricted
            }
            return #"{"edits":[],"summary":"SYNTHETIC"}"#
        }

        for hour in stride(from:2,to:12,by:2) { _ = try await p.advance(at(hour)) }
        let noon = try await p.advance(at(12))
        precondition(noon.cursor == at(12) && noon.entries.count == 6 && p.calls.count == 6)
        precondition((noon.entries.last?.held ?? 0) == (declineBatch ? batch.count : 0))
        precondition(p.calls.last?.rows.map(\.text) == batch)
        let firstHeld = declineBatch ? Set(p.calls[5].rows.map(\.ref)) : Set<String>()
        precondition((noon.heldRefs ?? []) == firstHeld)
        p.restart()

        // Completing the same todo creates a separate source event. Its text must stay
        // local if the creation event was declined, even after a restart.
        p.app.desk.todos[0].finished = at(16, 5)
        let all = try DreamInputs.read(root: root, sources: [], start: at(0), end: at(24)).rows
        let held = Set(all.filter { declineBatch && batch.contains($0.text) }.map(\.ref))
        precondition(all.count == 14 && held.count == (declineBatch ? 3 : 0))
        for hour in stride(from:14,to:22,by:2) { _ = try await p.advance(at(hour)) }
        let closed = try await p.advance(at(24))
        let windows = closed.entries.filter { $0.stage == .increment }
        precondition(windows.count == 11 && p.calls.count == 12 && p.reviews.count == 1)
        for (i, receipt) in windows.enumerated() {
            let from = at(i * 2)
            let to = i == 10 ? at(24) : at((i + 1) * 2)
            let events = all.filter { (from..<to).contains($0.date) }
            let expected = events.filter { i == 5 || !held.contains($0.ref) }
            precondition(receipt.start == from && receipt.end == to && receipt.count == events.count)
            precondition((receipt.held ?? 0) == events.filter { held.contains($0.ref) }.count)
            precondition(p.calls[i].stage == .increment && p.calls[i].rows.map(\.ref) == expected.map(\.ref))
        }
        precondition(closed.cursor == at(24) && closed.nextDaily == at(24))
        precondition(closed.seen.count == all.count && closed.pendingCount == 0 && (closed.heldRefs ?? []) == held)
        precondition(closed.entries.map(\.stage) == Array(repeating: .increment, count: 11) + [.daily, .review])
        let daily = closed.entries[11]
        let visible = all.filter { !held.contains($0.ref) }
        precondition(daily.count == all.count && (daily.held ?? 0) == held.count)
        precondition(p.calls[11].stage == .daily && p.calls[11].rows.map(\.ref) == visible.map(\.ref))
        let review = p.reviews[0]
        precondition(visible.allSatisfy { review.contains($0.text) })
        if declineBatch {
            let later = p.calls.dropFirst(6).map(\.prompt) + p.reviews
            for prompt in later {
                precondition(
                    batch.allSatisfy { !prompt.contains($0) }, "Rejected content re-entered the model context")
            }
            let notice =
                "Partial day. Explicitly disclose that \(held.count) events were not available for model review."
            precondition(p.calls[11].prompt.contains(notice) && review.contains(notice))
        } else {
            precondition(!p.calls[11].prompt.contains("Partial day.") && !review.contains("Partial day."))
        }
        // Held events remain indexed locally. A second scan never sends them or revises a saved page.
        p.restart()
        let repeated = try await p.advance(at(24))
        precondition(repeated.entries.map(\.id) == closed.entries.map(\.id))
        precondition(repeated.dailyRevisions == closed.dailyRevisions && (repeated.heldRefs ?? []) == held)
        precondition(p.calls.count == 12 && p.reviews.count == 1 && p.app.desk.todos.first?.text == todo)
    }

    private static func intervals(_ root:URL) async throws {
        for n in DreamHistory.intervals + [37] {
            let p=try Profile(root:root.appendingPathComponent("test-\(n)"),cursor:time(0))
            precondition(p.runtime.setInterval(n,app:p.app))
            p.restart()
            let start=time(0), end=start.addingTimeInterval(TimeInterval(60*n))
            let initial=try DreamHistory.read(p.app.home)
            precondition(initial.minutes==n && initial.nextTrigger==end)
            let empty=try await p.advance(end)
            precondition(empty.cursor==end && p.calls.isEmpty && empty.entries.isEmpty)
            p.app.desk.chats=[ChatLog(entries:[Entry(user:true,text:"NEW",time:end.addingTimeInterval(10))])]
            let next=end.addingTimeInterval(TimeInterval(60*n))
            _=try await p.advance(next.addingTimeInterval(-1))
            precondition(p.calls.isEmpty)
            _=try await p.advance(next)
            _=try await p.advance(next.addingTimeInterval(TimeInterval(60*n)))
            precondition(p.calls.count==1)
        }
        let missed = try Profile(root:root.appendingPathComponent("missed"),cursor:time(12,days:-1))
        missed.app.desk.chats = [ChatLog(entries:(0..<12).map {
            Entry(user:true,text:"missed-\($0)",time:time(12,days:-1).addingTimeInterval(Double($0)*7200))
        })]
        missed.respond = { _ in #"{"edits":[],"summary":"Merged"}"# }
        let resumed = try await missed.advance(time(12))
        let increments = missed.calls.filter { $0.stage == .increment }
        precondition(increments.count == 1 && increments[0].rows.count == 12 && resumed.cursor == time(12))
        missed.restart()
        _ = try await missed.advance(time(12))
        precondition(missed.calls.filter { $0.stage == .increment }.count == 1)
        let silent=try Profile(root:root.appendingPathComponent("empty"),cursor:time(0))
        _=try await silent.advance(time(0,days:1))
        precondition(silent.reviews.isEmpty && silent.calls.isEmpty)
        print("PASS six intervals and custom minutes, restart, no early run, no empty day or repeated window")
    }

    private static func increments(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(8))
        let overdue = JournalTodo(text: "OVERDUE_FIXTURE", due: time(10, days: -10), created: time(9, days: -14))
        let later = JournalTodo(text: "FUTURE_COMPLETION", created: time(8, days: -15), finished: time(23, 59))
        p.app.desk.todos = [overdue, later]
        p.app.desk.chats = [
            ChatLog(entries: [
                Entry(user: true, text: "START_EVENT", time: time(8)),
                Entry(user: false, text: "IGNORED_REPLY", time: time(9)),
                Entry(user: true, text: "LAST_EVENT", time: time(9, 59)),
                Entry(user: true, text: "BOUNDARY_EVENT", time: time(10)),
                Entry(user: true, text: "FUTURE_EVENT", time: time(23)),
            ])
        ]
        p.respond = { call in
            precondition(!call.prompt.contains("IGNORED_REPLY") && !call.prompt.contains("FUTURE_EVENT"))
            precondition(
                call.prompt.contains("FUTURE_COMPLETION")
                    && !call.prompt.contains(later.finished!.formatted(.iso8601)))
            if call.stage == .late {
                precondition(call.rows.count == 1)
                return #"{"edits":[],"moments":[{"title":"Correction","detail":"Revisit","evidence":["e1"]}]}"#
            }
            precondition(call.stage == .increment)
            switch call.rows.map(\.text) {
            case ["START_EVENT", "LAST_EVENT"]:
                return """
                    {"edits":[
                      {"tool":"memory_create","arguments":{"category":"projects","title":"Arc","body":"First"},"evidence":["e1"]},
                      {"tool":"memory_create","arguments":{"category":"people","title":"Sim","body":"Owner"},"evidence":["e2"]}
                    ],"moments":[{"title":"Accepted","detail":"Test","evidence":["e2"]}],"relations":[["Arc","Sim"]]}
                    """
            case ["BOUNDARY_EVENT"]:
                return
                    #"{"edits":[{"tool":"memory_create","arguments":{"category":"projects","title":"Arc","body":"Second"},"evidence":["e1"]}]}"#
            case ["CHECK_UPDATE"],["SECOND_UPDATE"]:
                precondition(call.prompt.contains("OVERDUE_FIXTURE"))
                return
                    #"{"edits":[],"message":{"kind":"question","title":"Still open?","text":"Should I keep this task?","todo":"t1","evidence":[]}}"#
            default: preconditionFailure("Wrong increment boundary")
            }
        }
        let early = try await p.advance(time(9, 59))
        precondition(early.cursor == time(8) && p.calls.isEmpty)
        let first = try await p.advance(time(10))
        precondition(first.cursor == time(10) && first.seen.count == 2 && first.entries.count == 1)
        let receipt = first.entries[0]
        precondition(receipt.start == time(8) && receipt.end == time(10) && receipt.linked == 1)
        precondition(receipt.moments.first?.at == time(9, 59) && receipt.inserted.count == 2)
        let second = try await p.advance(time(12))
        precondition(second.seen.count == 3 && second.entries.count == 2 && second.entries.last?.updated.count == 1)
        let project = p.library.records.first { $0.title == "Arc" }!
        precondition(project.body.contains("Second") && project.links.count == 1 && project.dreamManaged == true)
        p.app.desk.chats.append(ChatLog(entries:[Entry(user:true,text:"CHECK_UPDATE",time:time(13)),Entry(user:true,text:"SECOND_UPDATE",time:time(15))]))
        let third = try await p.advance(time(14))
        precondition(third.entries.last?.count == 1 && third.messages.count == 1)
        let note = third.messages[0]
        precondition(note.todo == overdue.id && note.kind == "question" && note.replay && note.refs.isEmpty)
        p.runtime.resolve(note.id, response: "KEEP_OPEN", app: p.app)
        p.restart()
        let fourth = try await p.advance(time(16))
        precondition(fourth.messages.count == 1 && fourth.messages.first?.response == "KEEP_OPEN")
        precondition(p.calls.last!.prompt.contains("KEEP_OPEN") && p.app.desk.todos.first?.finished == nil)
        let unchanged = try await p.advance(time(16))
        precondition(p.calls.count == 4 && unchanged.entries.count == fourth.entries.count)
        p.app.desk.chats[0].entries.append(Entry(user: true, text: "LATE", time: time(8, 25)))
        let late = try await p.advance(time(16, 10))
        precondition(late.entries.last?.stage == .late && late.cursor == time(16))
        precondition(late.entries.last?.moments.first?.at == time(8, 25) && late.seen.count == 6)
        let lateRef = p.calls.last!.rows[0].ref
        p.app.desk.chats[0].entries[5].text = "LATE_CORRECTION"
        let amended = try await p.advance(time(16, 20))
        precondition(amended.seen.count == 6 && amended.entries.count == late.entries.count + 1)
        precondition(p.calls.last?.rows.first?.ref == lateRef && p.calls.last?.rows.first?.text == "LATE_CORRECTION")
        let stable = try await p.advance(time(16, 40))
        precondition(stable.entries.count == amended.entries.count && stable.cursor == time(16))
    }

    private static func recovery(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(8))
        p.app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "RETRY_EVENT", time: time(9))])]
        p.app.homeAccess = .memory
        try await p.expectBlocked(time(10))
        p.app.homeAccess = .full
        p.runtime.setPaused(true, app: p.app)
        p.restart()
        try await p.expectBlocked(time(10))
        p.runtime.setPaused(false, app: p.app)
        precondition(p.calls.isEmpty)
        let good = #"{"edits":[{"tool":"todo_create","arguments":{"text":"Retry task"},"evidence":["e1"]}]}"#
        p.respond = { [weak p] _ in
            p?.app.homeAccess = .memory
            return good
        }
        try await p.expectBlocked(time(10))
        p.app.homeAccess = .full
        p.respond = { [weak p] _ in
            p?.sources = ["changed"]
            return good
        }
        try await p.expectBlocked(time(10))
        p.sources.removeAll()
        p.respond = { _ in
            """
            {"edits":[{"tool":"todo_create","arguments":{"text":"Must not persist"},"evidence":["e1"]},
             {"tool":"memory_create","arguments":{"category":"tasks","title":"Invalid","state":6,"body":"Oops"},"evidence":["e1"]}]}
            """
        }
        do {
            try await p.advance(time(10))
            throw FixtureError.unexpectedlySucceeded
        } catch AssistantEdits.Failure.invalid {}
        p.respond = { _ in throw FixtureError.interrupted }
        do {
            try await p.advance(time(10))
            throw FixtureError.unexpectedlySucceeded
        } catch FixtureError.interrupted {}
        let interrupted = try DreamHistory.read(p.app.home)
        precondition(interrupted.cursor == time(8) && interrupted.entries.isEmpty && interrupted.seen.isEmpty)
        precondition(p.app.desk.todos.isEmpty && p.library.allRecords.isEmpty)
        p.restart()
        p.respond = { _ in good }
        let recovered = try await p.advance(time(10))
        precondition(recovered.cursor == time(10) && recovered.entries.count == 1 && recovered.seen.count == 1)
        precondition(p.app.desk.todos.count == 1 && p.app.desk.todos.first?.created == time(9))
        let stable = try await p.advance(time(10, 20))
        precondition(stable.entries.count == 1 && p.app.desk.todos.count == 1)
    }

    private static func futureData(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(8))
        var history = try DreamHistory.read(p.app.home)
        history.messages = [
            DreamMessage(
                at: time(23), kind: "suggestion", title: "Later", text: "FUTURE_MESSAGE", refs: [], replay: true),
            DreamMessage(
                at: time(7), kind: "question", title: "Earlier", text: "PRIOR_MESSAGE", refs: [],
                replay: true, resolved: time(23), response: "FUTURE_REPLY"),
        ]
        try history.save(p.app.home)
        let future = MemoryRecord(
            title: "FutureTarget", body: "Future details", category: .people, occurred: time(23))
        precondition(p.library.save(future))
        p.app.desk.chats = [ChatLog(entries: [Entry(user: true, text: "CURRENT_EVENT", time: time(9))])]
        let later = JournalTodo(
            text: "Later completion", created: time(8, days: -30), finished: time(23), dreamManaged: true)
        p.app.desk.todos = [later]
        p.respond = { call in
            precondition(call.prompt.contains("PRIOR_MESSAGE") && !call.prompt.contains("FUTURE_MESSAGE"))
            precondition(!call.prompt.contains("FUTURE_REPLY") && !call.prompt.contains("FutureTarget"))
            // An unsolicited title must not link an item outside the visible corpus.
            // The historical answer also cannot undo a later completion.
            return """
                {"edits":[{"tool":"memory_create","arguments":{"category":"projects","title":"Current","body":"Current details"},"evidence":["e1"]}],
                 "relations":[["Current","FutureTarget"]],"patches":[{"id":"t1","done":false,"evidence":["e1"]}]}
                """
        }
        let outcome = try await p.advance(time(10))
        precondition(outcome.entries.count == 1 && outcome.entries[0].linked == 0)
        precondition(p.library.allRecords.first(where: { $0.title == "Current" })?.links.isEmpty == true)
        precondition(p.app.desk.todos.first.map(AssistantEdits.revision) == AssistantEdits.revision(later))
    }

    private static func reviewPermission(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(20))
        p.app.desk.chats=[ChatLog(entries:[Entry(user:true,text:"Review evidence",time:time(21))])]
        p.revokeDuringReview = true
        try await p.expectBlocked(time(22))
        let key = BriefingKey(.review, day: time(0), home: p.app.home)
        let state = try DreamHistory.read(p.app.home)
        precondition(p.reviews.count == 1 && !state.has(.review, day: time(0)))
        precondition(p.book.pages[key] == nil && !FileManager.default.fileExists(atPath: key.url.path))
        p.app.homeAccess = .full
        p.revokeDuringReview = false
        let resumed = try await p.advance(time(22))
        precondition(resumed.has(.review, day: time(0)) && p.book.pages[key]?.body == "REVIEW_2")
    }

    private static func consolidation(_ root: URL) async throws {
        let p = try Profile(root: root, cursor: time(20))
        // The source already contains a full historical day. Playback must
        // respect the live reporting horizon, even though later rows exist.
        p.app.desk.chats = [
            ChatLog(entries: [
                Entry(user: true, text: "EVENING", time: time(20, 30)),
                Entry(user: true, text: "TAIL_2150", time: time(21, 50)),
                Entry(user: true, text: "BOUNDARY_2200", time: time(22)),
                Entry(user: true, text: "FUTURE_2330", time: time(23, 30)),
            ])
        ]
        _ = try AssistantEdits.apply(
            name: "memory_create",
            args: ["category": "knowledge", "title": "ARCHIVE_CANDIDATE", "occurred": "2026-04-10"],
            app: p.app, memories: p.library, dreaming: true)
        p.respond = { call in
            switch call.stage {
            case .daily: return #"{"edits":[],"summary":"DAILY_SUMMARY"}"#
            case .weekly:
                precondition(call.prompt.contains("ARCHIVE_CANDIDATE"))
                return #"{"edits":[],"patches":[{"id":"m1","frozen":true}]}"#
            case .monthly:
                precondition(!call.prompt.contains("ARCHIVE_CANDIDATE"))
                return #"{"edits":[],"summary":"MONTHLY_SUMMARY"}"#
            default: return #"{"edits":[]}"#
            }
        }
        let before = try await p.advance(time(21, 29))
        precondition(before.entries.isEmpty && p.reviews.isEmpty)
        let daily = try await p.advance(time(21, 30))
        precondition(daily.entries.map(\.stage) == [.increment, .daily] && p.reviews.isEmpty)
        p.failReview = true
        do {
            try await p.advance(time(22))
            throw FixtureError.unexpectedlySucceeded
        } catch DreamRuntime.RuntimeError.failed("review_failed") {}
        let failed = try DreamHistory.read(p.app.home)
        precondition(!failed.has(.review, day: time(0)) && failed.dailyRevisions.isEmpty)
        p.failReview = false
        p.restart()
        let reviewed = try await p.advance(time(22))
        precondition(reviewed.entries.last?.stage == .review && p.reviews.last!.contains("DAILY_SUMMARY"))
        precondition(reviewed.dailyRevisions.count == 1 && p.reviews.count == 2)
        precondition(reviewed.entries.last?.end == time(22))
        precondition(
            p.reviews.allSatisfy {
                $0.contains("TAIL_2150") && !$0.contains("BOUNDARY_2200") && !$0.contains("FUTURE_2330")
            })
        p.app.desk.chats[0].entries.append(Entry(user: true, text: "DELAYED_AT_NIGHT", time: time(20, 45)))
        let corrected = try await p.advance(time(22, 10))
        precondition(corrected.entries.suffix(3).map(\.stage) == [.late, .daily, .review])
        precondition(p.reviews.count == 3 && p.reviews.last!.contains("DELAYED_AT_NIGHT"))
        precondition(p.reviews.last!.contains("BOUNDARY_2200") && !p.reviews.last!.contains("FUTURE_2330"))
        let tomorrow = time(0, days: 1)
        let next = try await p.advance(tomorrow)
        precondition(next.cursor == tomorrow && next.nextDaily == tomorrow)
        precondition(p.reviews.last!.contains("FUTURE_2330"))
        let periods = next.entries.filter { $0.stage == .weekly || $0.stage == .monthly }
        precondition(periods.map(\.stage) == [.weekly, .monthly] && periods.allSatisfy { $0.end == tomorrow })
        precondition(periods[0].start == time(0, days: -6) && periods[1].start == time(0, days: -30))
        precondition(periods[0].frozen == 1 && p.library.memoryIndex.frozenCount == 1)
        let counts = (p.calls.count, p.reviews.count)
        p.restart()
        let retry = try await p.advance(tomorrow)
        precondition(retry.entries.map(\.id) == next.entries.map(\.id) && counts == (p.calls.count, p.reviews.count))
        // A delayed recording from yesterday is discovered after midnight.
        // Reopen that day's automatic review without repeating weekly or monthly work.
        p.app.desk.chats[0].entries.append(Entry(user: true, text: "ARRIVED_TOMORROW", time: time(18, 30)))
        let repaired = try await p.advance(time(0, 20, days: 1))
        let revision = repaired.entries.dropFirst(next.entries.count)
        precondition(revision.map(\.stage) == [.late, .daily, .review])
        precondition(revision.last?.start == time(0) && revision.last?.end == tomorrow && repaired.cursor == tomorrow)
        precondition(p.reviews.last!.contains("ARRIVED_TOMORROW"))
        let repeated = try await p.advance(time(0, 40, days: 1))
        precondition(repeated.entries.map(\.id) == repaired.entries.map(\.id))
    }
}
