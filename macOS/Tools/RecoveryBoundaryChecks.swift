import Foundation

/// Simulate two restart boundaries without connecting a model or touching the user's profile.
@MainActor
enum RecoveryBoundaryChecks {
    private enum Fault: Error { case interrupted, unexpectedlySucceeded, missingPage }

    private static func time(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2026, month: 5, day: 29, hour: hour, minute: minute))!
    }

    @MainActor private final class Profile {
        let root: URL
        let pageBytes: Int
        let app: JarvisStore
        let library: MemoryStore
        var runtime: DreamRuntime!
        var reviews = 0
        var daily: [String] = []
        var interruptSecondPage = false

        init(_ root: URL, pageBytes: Int = 320000) throws {
            self.root = root
            self.pageBytes = pageBytes
            app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
            library = MemoryStore(folder: root.appendingPathComponent("memory"))
            var history = DreamHistory()
            history.initialStart = time(0)
            history.cursor = time(20)
            history.nextDaily = time(0)
            try history.save(app.home)
            app.desk.chats = [
                ChatLog(entries: [
                    Entry(user: true, text: "FIRST_EVENT", time: time(20, 1)),
                    Entry(user: true, text: "SECOND_EVENT", time: time(20, 2)),
                ])
            ]
            restart()
        }

        func restart() {
            let book = BriefingStore { [unowned self] _ in
                self.reviews += 1
                return "REVIEW_\(self.reviews)"
            }
            let engine = DreamingEngine(
                book: book, pageBytes: pageBytes, sources: { [] }, replay: true, sourceRoot: root,
                answer: { [unowned self] prompt in
                    if self.runtime.running == DreamStage.daily.rawValue {
                        let decoder = JSONDecoder()
                        decoder.dateDecodingStrategy = .iso8601
                        let events = prompt.split(separator: "\n").compactMap {
                            try? decoder.decode(DreamEvidence.self, from: Data($0.utf8))
                        }
                        self.daily.append(contentsOf: events.map(\.text))
                        if self.interruptSecondPage && self.daily.count == 2 {
                            self.interruptSecondPage = false
                            throw Fault.interrupted
                        }
                    }
                    return #"{"summary":"fixture","edits":[]}"#
                })
            runtime = DreamRuntime(engine: engine)
        }

        func advance(_ now: Date) async throws -> DreamHistory {
            try await runtime.advance(to: now, app: app, library: library)
            return try DreamHistory.read(app.home)
        }
    }

    private static func interruptedDaily(_ root: URL) async throws {
        // A limit below one encoded event forces exactly one event per page.
        let p = try Profile(root, pageBytes: 1)
        p.interruptSecondPage = true
        do {
            _ = try await p.advance(time(21, 30))
            throw Fault.unexpectedlySucceeded
        } catch Fault.interrupted {}
        let partial = try DreamHistory.read(p.app.home)
        let first = partial.entries.filter { $0.stage == .daily }
        precondition(first.count == 1 && first[0].finalPage == false && first[0].pageCount == 2)
        precondition(!partial.has(.daily, day: time(0)) && p.reviews == 0)

        p.restart()
        let done = try await p.advance(time(22))
        let pages = done.entries.filter { $0.stage == .daily }
        precondition(p.daily == ["FIRST_EVENT", "SECOND_EVENT", "SECOND_EVENT"])
        precondition(pages.count == 2 && pages[0].id == first[0].id && pages[1].finalPage == true)
        precondition(pages.compactMap(\.pageIndex) == [0, 1] && pages.map(\.count) == [1, 1])
        precondition(Set(pages.compactMap(\.pageKey)).count == 2)
        precondition(done.has(.daily, day: time(0)) && done.entries.last?.stage == .review && p.reviews == 1)

        // A late event sorts before both committed pages. The reused suffix still closes this round.
        p.app.desk.chats[0].entries.append(Entry(user: true, text: "EARLY_EVENT", time: time(20)))
        p.restart()
        let revised = try await p.advance(time(22, 15))
        precondition(revised.has(.daily, day: time(0)) && p.reviews == 2)
        precondition(p.daily == ["FIRST_EVENT", "SECOND_EVENT", "SECOND_EVENT", "EARLY_EVENT"])
        p.restart()
        let stable = try await p.advance(time(22, 30))
        precondition(stable.has(.daily, day: time(0)) && p.reviews == 2 && p.daily.count == 4)
    }

    private static func interruptedReview(_ root: URL) async throws {
        let p = try Profile(root)
        let key = BriefingKey(.review, day: time(0), home: p.app.home)
        let stamp = DreamHistory.stamp(time(0))
        var before = try await p.advance(time(22))
        guard var page = p.runtime.engine.book.pages[key] else { throw Fault.missingPage }
        precondition(page.autoThrough == time(22) && before.dailyRevisions[stamp] == page.id && p.reviews == 1)
        // The file survived, but the process stopped before committing the review receipt.
        // Inject the trace a real model would have returned alongside the saved page.
        page.autoTrace = DreamTrace(task: "fixture-task", completion: "fixture-receipt")
        try JSONEncoder().encode(page).write(to: key.url, options: .atomic)
        before.entries.removeAll { $0.stage == .review }
        before.dailyRevisions.removeValue(forKey: stamp)
        try before.save(p.app.home)

        p.restart()
        let recovered = try await p.advance(time(22, 10))
        let reviews = recovered.entries.filter { $0.stage == .review }
        precondition(reviews.count == 1 && reviews[0].end == time(22) && reviews[0].summary == page.body)
        precondition(reviews[0].trace.completion == "fixture-receipt")
        precondition(recovered.dailyRevisions[stamp] == page.id && p.reviews == 1)
        p.restart()
        let stable = try await p.advance(time(22, 15))
        precondition(stable.entries.filter { $0.stage == .review }.map(\.id) == [reviews[0].id] && p.reviews == 1)

        p.app.desk.chats[0].entries.append(Entry(user: true, text: "LATE_EVENT", time: time(20, 3)))
        let amended = try await p.advance(time(22, 20))
        precondition(
            amended.dailyRevisions[stamp] != nil && amended.dailyRevisions[stamp] != page.id && p.reviews == 2)

        // A manual page must stay manual even when subsequent events arrive.
        let manual = BriefingPage(body: "MANUAL")
        try JSONEncoder().encode(manual).write(to: key.url, options: .atomic)
        p.restart()
        p.app.desk.chats[0].entries.append(Entry(user: true, text: "LATER_EVENT", time: time(20, 4)))
        let retained = try await p.advance(time(22, 30))
        let onDisk = try JSONDecoder().decode(BriefingPage.self, from: Data(contentsOf: key.url))
        precondition(onDisk.id == manual.id && onDisk.body == manual.body && p.reviews == 2)
        precondition(retained.dailyRevisions[stamp] == amended.dailyRevisions[stamp])
    }

    #if JARVIS_ASSISTANT_FIXTURE && JARVIS_MEMORY_TEST
        /// Use the executable fixture and its MCP child. Leave a valid draft on disk as if
        /// the app quit between receiving dream_complete and installing the transaction.
        private static func pendingDraft(_ stage: DreamStage, _ root: URL, changed: Bool = false) async throws {
            let home = root.appendingPathComponent("desktop")
            let memory = root.appendingPathComponent("memory")
            let cutoff = time(21, 30)
            let start = stage == .initial ? cutoff.addingTimeInterval(-604800) : time(stage == .daily ? 0 : 20)
            // The first pass retains the checkpoint's seven-day window on restart.
            let next = stage == .initial ? cutoff : time(22)
            let evidence = DreamEvidence(
                ref: "fixture-event", source: "jarvis", date: time(20, 1), title: "Fixture",
                text: "CLI_SOURCE", mine: true)
            func pass(_ app: JarvisStore, _ library: MemoryStore, through: Date) throws -> DreamPass {
                DreamPass(
                    app, library, stage: stage, start: start, end: through, replay: true, rows: [evidence],
                    history: try DreamHistory.read(home), answer: nil, allowed: { true })
            }
            if stage == .late {
                // A and B were committed. Leave the draft for the return to A
                // uninstalled and recover it with the same attempt after restart.
                let prior = DreamEvidence(
                    ref: evidence.ref, source: evidence.source, date: evidence.date, title: evidence.title,
                    text: "CANCELLED", mine: true)
                var history = DreamHistory()
                for row in [evidence, prior] {
                    history.log(DreamEntry(stage: stage, start: start, end: cutoff), rows: [row])
                }
                try history.save(home)
            }
            let original = try pass(JarvisStore(dataFolder: home), MemoryStore(folder: memory), through: cutoff)
            let prepared = try await original.prepare()
            let ticket = try original.ticket.read()
            precondition(ticket.used == 1 && ticket.pending != nil && prepared.entry.trace.completion != nil)
            precondition(original.library.records.isEmpty)

            let app = JarvisStore(dataFolder: home)
            let library = MemoryStore(folder: memory)
            app.desk.todos = [JournalTodo(text: "User change", created: changed ? time(21) : time(21, 45))]
            if changed {
                // A changed binding within the original window invalidates the draft.
                do {
                    _ = try await pass(app, library, through: next).prepare()
                    throw Fault.unexpectedlySucceeded
                } catch DreamCompletion.Problem.task_changed {}
                let invalidated = try original.ticket.read()
                precondition(invalidated.pending == nil && invalidated.used == 1 && library.records.isEmpty)
            }
            let resumed = try pass(app, library, through: next)
            precondition(resumed.ticket.key == original.ticket.key)
            let draft = try await resumed.prepare()
            let expectedEnd = changed ? next : cutoff
            let attempts = changed ? 2 : 1
            precondition(draft.entry.end == expectedEnd && draft.entry.trace.retries == attempts - 1)
            if !changed { precondition(draft.entry.trace.completion == prepared.entry.trace.completion) }
            let (history, receipt, _) = try resumed.install(
                draft, all: [evidence], unavailable: [], finalWindow: true)
            let saved = try resumed.ticket.read()
            precondition(receipt.end == expectedEnd && history.entries.count == (stage == .late ? 3 : 1))
            if stage == .late {
                precondition(!history.isNew(evidence) && history.seen[evidence.ref]?.revision == 2)
            }
            precondition(
                saved.used == attempts && saved.pending == nil && saved.accepted == draft.entry.trace.completion)
            precondition(library.records.count == 1 && library.records[0].title == "CLI_SEED")
            precondition(app.desk.todos.map(\.text) == ["User change"])
        }
    #endif

    static func run(root: URL) async throws {
        let area = root.appendingPathComponent("recovery-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: area) }
        try await interruptedDaily(area.appendingPathComponent("daily"))
        try await interruptedReview(area.appendingPathComponent("report"))
        #if JARVIS_ASSISTANT_FIXTURE && JARVIS_MEMORY_TEST
            for stage in [DreamStage.initial, .increment, .daily, .late] {
                try await pendingDraft(stage, area.appendingPathComponent(stage.rawValue + "-pending"))
            }
            try await pendingDraft(.daily, area.appendingPathComponent("changed-binding"), changed: true)
            print("PASS: Sealed first pass, increment, daily and reverted late drafts recover once against their original bindings.")
        #endif
        print("PASS: Partial daily pages, reused suffix, saved review recovery, late revision and manual pages.")
    }
}
