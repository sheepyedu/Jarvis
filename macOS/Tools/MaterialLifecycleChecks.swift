import Foundation
import SQLite3

extension Dream2Checks {
    static func materialCorrection(_ root: URL) async throws {
        let base = root.appendingPathComponent("correction")
        let home = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
        let app = JarvisStore(dataFolder: home), library = MemoryStore(folder: folder)
        let runtime = DreamRuntime(engine: DreamingEngine(sources: { [] }, replay: true, sourceRoot: base))
        app.account = WorkAccount(signedIn: true)
        func upload(_ name: String, _ text: String) async throws -> MaterialRecord {
            let url = root.appendingPathComponent("V4_WIRE_" + name + ".txt")
            try Data(text.utf8).write(to: url)
            return try await app.materials.store.upload(url).record
        }
        func review(_ file: MaterialRecord) async throws -> MaterialApproval {
            await app.materials.reload(english: false)
            guard let request = try await app.materials.prepareApproval([file], app: app, memories: library) else {
                throw Failure(check: "missing material consent")
            }
            return request
        }
        let original = try await upload("register", """
            PROJECT 澈岸传感项目 CA-347 上期 8 本期 13 已付款 0
            PROJECT 澈川仓配 CC-682 上期 12 本期 15
            """)
        try await runtime.study(review(original), app: app, library: library)
        let prior = library.records.first { $0.title == "澈岸传感项目" }!
        let other = library.records.first { $0.title == "澈川仓配" }!
        let amendment = try await upload("correction", """
            澈岸传感 复核说明
            \(String(repeating: "核对走访信息。", count: 200))
            AMEND 澈岸传感 CA-922 去重更正 13→11 其他口径不变
            """)
        let unrelated = try await upload("other", "not in this review")
        let context = String(repeating: "核对走访信息。", count: 72)
        let correction = "复核 CA-922，去重后本期 13→11。"
        let path = root.appendingPathComponent("preview.txt")
        var priorPreview: MaterialRecord?
        for (text, encoding) in [(context + correction + context, String.Encoding.utf16),
                                 (context + correction + context, .utf8), (correction + context + context, .utf16)] {
            try text.write(to: path, atomically: true, encoding: encoding)
            let record = try await app.materials.store.upload(path).record
            let preview = await MaterialDream.preview(record, store: app.materials.store)
            try expect(preview?.text == text && preview?.ref == MaterialDream.reference(record), "J88 whole amendment review")
            if let old = priorPreview {
                try expect(await MaterialDream.preview(old, store: app.materials.store) == nil, "reject stale review version")
            }
            priorPreview = record
        }
        let single = try await review(amendment)
        try expect(single.files == [amendment] && single.comparisons.count == 2 && single.originals(for: prior.id) == [original]
                   && single.excerpts[amendment.id]?.contains("CA-922 去重更正 13→11") == true,
                   "J88 new version only, descriptive title can select exact original, long amendment shows correction")
        let noChange = try await runtime.study(single, app: app, library: library)
        try expect(noChange.updated.isEmpty && library.records.contains(prior), "one file cannot update out-of-scope card")
        let request = try await review(amendment)
        request.compare(with: prior.id)
        try expect(request.files == [amendment, original], "joint consent does not include neighbors")
        let receipt = try await runtime.study(request, app: app, library: library)
        let saved = MemoryStore(folder: folder)
        guard let corrected = saved.records.first(where: { $0.id == prior.id }) else { throw Failure(check: "J88 ID changed") }
        let ref = MaterialDream.reference(amendment)
        try expect(receipt.updated.contains(prior.id.uuidString) && saved.records.count == 2 && saved.records.contains(other)
                   && corrected.body.contains("13→11") && corrected.body.contains("已付款 0")
                   && corrected.evidenceQuotes?.contains(where: { $0.ref == ref && $0.quote.contains("CA-922") }) == true
                   && !corrected.sourceReferences.contains(MaterialDream.reference(unrelated)), "J88 scoped durable amendment and literal quote")
        let results = try await DreamingEngine.evidence(["query": "CA-922", "ranked": true], app: app)
        try expect((results["items"] as? [Object])?.first?["ref"] as? String == ref, "J88 full-access readback")
        app.homeAccess = .memory
        let client = HomeChat(access: .memory, sources: [], directory: base)
        try expect(request.reviewIDs(receipt) == [prior.id, other.id], "J88 comparison partner offered without a second title match")
        let attached = app.chatAttachments(in: saved.records, ids: [prior.id, other.id])
        let prompt = try client.prompt(question: "更新简报", history: [Entry(user: false, text: "原合计 28")],
                                       attachments: attached, english: false)
        let values = try attached.map { row -> (Int, Int) in
            let parts = row.body.split(separator: " ")
            guard let a = parts.firstIndex(of: "上期"), let b = parts.firstIndex(of: "本期"),
                  let old = Int(parts[a+1]), let new = Int(parts[b+1]) else { throw Failure(check: "J88 missing baseline") }
            return (old, new)
        }
        let sum = values.reduce(0) { $0 + $1.1 }
        try expect(prompt.contains("CA-922") && prompt.contains("CC-682") && prompt.contains("原合计 28")
                   && sum == 26 && sum - values.reduce(0) { $0 + $1.0 } == 6, "J88 corrected inputs in original read-only chat")
        app.homeAccess = .full
        _ = try await runtime.revoke(amendment, app: app, library: library)
        try expect(!MemoryStore(folder: folder).records.contains { $0.id == prior.id }, "J88 revoke removes derived project")
        print("PASS J88 isolated then joint review, real MCP patch, restart, citations, read-only attachments 26/+6, revocation")
    }

    static func materialBoundaries(_ root: URL) async throws {
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let store = MaterialStore(root: root.appendingPathComponent("office"))
        for name in ["report.xlsx", "deck.pptx", "blocked.docx"] {
            _ = try await store.upload(fixtures.appendingPathComponent(name))
        }
        let scan = try await MaterialDream.scan(in: store, before: .distantFuture, history: DreamHistory())
        guard scan.rows.count == 2, scan.unreadable.count == 1,
              let sheet = scan.rows.first(where: { $0.title == "report.xlsx" })?.text,
              let slides = scan.rows.first(where: { $0.title == "deck.pptx" })?.text else {
            throw Failure(check: "Office import failed")
        }
        for part in ["[现金流] A1=Fund🪙\tB1=账面", "A7=0\tB7=39", "C8=FALSE", "[uncalculated: SUM(A:A)]", "[Chart] [chart sheet]", "[Empty] [no extractable text]"] {
            try expect(sheet.contains(part), "sheet labels, types, formulas and empty sheets: \(part)")
        }
        let pages = slides.split(separator: "\n").filter { !$0.hasPrefix("[slide") }
        try expect(pages == ["Slide 1", "[no extractable text]", "Slide 10"], "numeric slide order, empty page")
        try expect(MaterialDream.excerpt("password: hidden\r\nA\t1\r\nB\t2") == "[redacted]\nA\t1\nB\t2",
                   "line redaction preserves table and coordinates")
        let wide = DreamEvidence(ref: "wide", source: MaterialDream.source, date: now, title: "wide",
                                 text: String(repeating: "👩‍👩‍👧‍👧", count: 8000), mine: nil)
        let widePage = try MaterialDream.window(wide, query: "", offset: 0, size: 8000)!
        try expect(try JSONSerialization.data(withJSONObject: widePage).count < 60_000 &&
                   widePage["next_text_offset"] != nil, "Home continuation respects serialized byte limit")
        var inputs = [DreamEvidence]()
        func add(_ key: String, _ text: String) {
            inputs.append(DreamEvidence(ref: DreamInputs.reference("materials", key), source: "materials",
                date: now.addingTimeInterval(Double(inputs.count)), title: "same.txt", text: text, mine: nil))
        }
        var handle: OpaquePointer?
        guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let db = handle else { throw Failure(check: "quote db") }
        defer { sqlite3_close(db) }
        try MaterialSegments.create(db)
        add("draft", "NOVA-95844 green gold 33 units green amber extra context")
        add("final", "NOVA-95844 green green gold 33 units")
        for row in inputs { try MaterialSegments.add(row, to: db) }
        let exact = try MaterialSegments.rank(["“NOVA-95844 green green gold 33 units”"], db: db, count: 5)
        try expect(exact.count == 1 && exact.first?.ref == inputs[1].ref, "quoted order, repetition, ID and number")
        inputs.removeAll()
        // The oldest of 129 large documents has a tail-only match. Same size,
        // prefix, suffix and midpoint across the corpus, differing at one amount.
        let padding = String(repeating: "条款普通。", count: 13000)
        for i in 0..<129 {
            add("report-\(i)", padding + (i == 0 ? "FirstOnly718" : "OtherCopy512") + String(repeating: "补充", count: 85))
        }
        let k = inputs.count
        let million = String(repeating: "字", count: 1_000_017) + "BeyondMillion915"
        add("million", million)
        let stamp = now.addingTimeInterval(2000)
        let deltas = inputs.map { row in
            DreamDeltaIndex.DeltaItem(ref: row.ref, source: row.source, occurred: row.date, discovered: stamp,
                                       changeKind: .new, isLate: false, signature: DreamStamp.signature(row), revision: nil)
        }
        let index = try DreamDeltaIndex.build(rows: inputs, deltas: deltas, end: stamp, coverage: [])
        defer { index.cleanUp() }
        func query(_ name: String, _ args: Object) throws -> [Object] {
            try DreamDeltaReader.query(file: index.file, method: name, args: args)["items"] as? [Object] ?? []
        }
        let tail = try query("timeline_search", ["query": "FirstOnly718", "limit": 1])
        try expect(tail.first?["ref"] as? String == inputs[0].ref && (tail.first?["text"] as? String)?.contains("FirstOnly718") == true,
                   "oldest exact tail / 129")
        let beyond = try query("evidence_get", ["id": "e\(k + 1)", "text_offset": 1_000_017])
        try expect(beyond.first?["text"] as? String == "BeyondMillion915", "read after million-character boundary")
        let many = try query("evidence_get", ["ids": (1...8).map { "e" + String($0) }])
        try expect(many.reduce(0) { $0 + (($1["text"] as? String)?.count ?? 0) } <= 32_000, "shared 32K budget")
        try expect(Set(many.compactMap { $0["topic"] as? String }).count == many.count, "same name does not imply same source")
        let partial = [inputs[0].ref: [[0, 8000]]]
        var inspector = DreamInspector(stage: .increment, corpus: [], deltaMode: true, deltaRefs: [inputs[0].ref], priorCoverage: partial)
        try expect(inspector.receipt.exposedRanges == nil, "prior coverage not evidence")
        let page = try query("evidence_get", ["id": "e1", "text_offset": 8000])
        inspector.observe("evidence_get", args: ["id": "e1", "text_offset": 8000], result: ["items": page])
        try expect(inspector.receipt.exposedRanges?[inputs[0].ref]?.first?.first == 8000, "read only new span")
        let app = JarvisStore(dataFolder: root.appendingPathComponent("boundary/desktop"))
        let library = MemoryStore(folder: root.appendingPathComponent("boundary/memory"))
        let pass = DreamPass(app, library, stage: .increment, start: now, end: stamp, replay: false, rows: inputs,
                             history: DreamHistory(), materialScope: Set(inputs.map(\.ref)), deltaIndex: index, allowed: { true })
        for payload: Object in [
            ["body": "[e1:L1]"],
            ["evidenceQuotes": [["ref": "e1", "quote": "FirstOnly718"]]],
            ["evidenceQuotes": [["ref": "e1", "quote": "fabrication"]]],
            ["evidenceQuotes": [["ref": "e2", "quote": "条款普通"]]]
        ] {
            do {
                try pass.verifyMaterialCitations(payload, evidence: ["e1"], index: index, ranges: partial)
                throw Failure(check: "unread line or fabricated quote accepted")
            } catch DreamCompletion.Problem.invalid_receipt {}
        }
        try pass.verifyMaterialCitations(["evidenceQuotes": [["ref": "e1", "quote": "条款普通"]]],
                                         evidence: ["e1"], index: index, ranges: partial)
        print("PASS Office structure, sheet cached zeros, blocked DTD, oldest tail 1/129, 1,000,017 offset, 32K batch, citation rejection 4/4")
    }

    static func materialChallenges(_ root: URL) async throws {
        let base = root.appendingPathComponent("material-challenges")
        let home = base.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: home)
        let library = MemoryStore(folder: base.appendingPathComponent("memory"))
        let runtime = DreamRuntime(engine: DreamingEngine(sources: { [] }, replay: true, sourceRoot: base))
        let store = app.materials.store
        app.account = WorkAccount(signedIn: true)
        func upload(_ name: String, _ text: String) async throws -> MaterialRecord {
            let url = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            return try await store.upload(url).record
        }
        func confirm(_ files: [MaterialRecord]) throws -> MaterialApproval {
            MaterialApproval(files, history: try DreamHistory.read(home), app: app)
        }
        // A new batch of bilingual documents, one final clause per version,
        // no queries, offsets or expected numbers passed to the writer.
        var sources = [MaterialRecord]()
        var expected = [String]()
        for i in 0..<8 {
            let label = ["Aurora", "Birch", "Cedar", "Delta", "Emerald", "Flint", "Ginkgo", "Harbor"][i]
            let id = "LOT-\(4316 + i)"
            let answer = i.isMultiple(of: 2) ? "\(label) \(id) 终版应退款 \(800 + i) 欧元" :
                                               "\(label) \(id) final refund EUR \(800 + i)"
            let line = String(repeating: "context · 暂行\n", count: 70 * (i+1))
            let text = "DRAFT \(id) charge 65 EUR void\n" + line + "\nFINAL " + answer + "\n" + line
            sources.append(try await upload("V4_WIRE_Q\(i).md", text))
            expected.append(answer)
        }
        try await runtime.study(confirm(sources), app: app, library: library)
        let persisted = MemoryStore(folder: base.appendingPathComponent("memory"))
        try expect(persisted.allRecords.count == expected.count, "all blind final records persisted")
        for i in sources.indices {
            let ref = MaterialDream.reference(sources[i])
            let expectedText = expected[i]
            guard let record = persisted.allRecords.first(where: { $0.body == expectedText }) else {
                throw Failure(check: "incorrect final statement")
            }
            try expect(record.evidenceIDs.contains(ref) && record.evidenceQuotes?.first?.quote == "FINAL " + expectedText,
                       "exact source and literal quote")
            let question = "Which direction applies to LOT-\(4316 + i) in the final settlement?"
            let result = try await DreamingEngine.evidence(["query": question, "ranked": true], app: app)
            let first = (result["items"] as? [Object])?.first
            try expect(first?["ref"] as? String == ref && (first?["text"] as? String)?.contains(expectedText) == true,
                       "ranked Home answer window")
        }
        let absent = try await DreamingEngine.evidence(["query": "is there any refund for LOT-9811?", "ranked": true], app: app)
        try expect((absent["items"] as? [Object])?.isEmpty == true, "unseen identifier cannot borrow a neighboring amount")
        print("PASS blind wire, 8/8 bilingual final facts, verified quotes and Home rank-1 windows, no adjacent-ID substitution")

        let part = try await upload("V4_WIRE_PARTIAL.txt", String(repeating: "数据段\n", count: 4200) + "FINAL Coral 85 CNY")
        let key = MaterialDream.reference(part)
        var history = try DreamHistory.read(home)
        history.enqueueRepair([key])
        try history.save(home)
        var covered = 0
        for attempt in 0..<3 {
            try await runtime.study(confirm([part]), app: app, library: library)
            let intervals = runtime.history.coveredIntervals(for: key)
            try expect(intervals.count == 1 && intervals[0][0] == 0 && intervals[0][1] > covered, "strictly novel coverage")
            covered = intervals[0][1]
            try expect(runtime.history.repairQueue?.contains(key) == (attempt < 2), "partial repair cannot clear queue")
        }
        try expect(covered == 16818 && library.allRecords.contains { $0.body == "Coral 85 CNY" }, "third pass reads the final fact")
        print("PASS 3 approval waves: new coverage every time, no automatic resubmission, repair cleared only after full read")

        let old = try await upload("during.txt", "NeverCommit811")
        var started = false
        let waiting = DreamRuntime(engine: DreamingEngine(sources: { [] }, replay: true, sourceRoot: base, answer: { _ in
            started = true
            try await Task.sleep(for: .seconds(30))
            return #"{"summary":"invalid","edits":[]}"#
        }))
        let request = try confirm([old])
        let pending = Task { try await waiting.study(request, app: app, library: library) }
        for _ in 0..<500 where !started { try await Task.sleep(for: .milliseconds(10)) }
        try expect(started, "in-flight model run")
        _ = try await waiting.revoke(old, app: app, library: library)
        do { _ = try await pending.value; throw Failure(check: "in-flight write succeeded") }
        catch is CancellationError {}
        try noSentinel("NeverCommit811", in: base)
        try expect(try await store.list().count == 9, "only the selected file removed")
        let login = try confirm([part])
        DreamCompletion.loginConfirmed()
        do { try await waiting.study(login, app: app, library: library); throw Failure(check: "login switch did not invalidate consent") }
        catch MemoryTools.Issue.unavailable {}
        print("PASS in-flight cancellation, stale login approval and no stale commit")
    }

    static func checkMaterialDesk(_ root: URL) throws {
        let home = root.appendingPathComponent("material-desk/desktop")
        let app = JarvisStore(dataFolder: home)
        let refs = (0..<12).map { DreamInputs.reference("materials", "chat-\($0)") }
        let primary = ChatLog(materialRefs: Set(refs.prefix(10)))
        let other = ChatLog(materialRefs: Set(refs.suffix(2)))
        app.desk.chats = [primary, other]
        let file = home.appendingPathComponent("desk-v1.json")
        let original = try Data(contentsOf: file)
        for _ in 0..<12 {
            try expect(AssistantEdits.matchesSavedDesk(app), "unchanged multi-source chat refused after JSON reload")
        }
        // A different assignment of the same refs across two chats must still
        // fail the writer check, even if the union of their refs is unchanged.
        var replaced = app.desk
        replaced.chats[0].materialRefs?.remove(refs[0])
        replaced.chats[1].materialRefs?.insert(refs[0])
        try JSONEncoder().encode(replaced).write(to: file, options: .atomic)
        try expect(!AssistantEdits.matchesSavedDesk(app), "external source reassignment was ignored")
        try original.write(to: file, options: .atomic)

        let members = Set(app.desk.chats.map { ChatFolder.Member.home($0.id) } + (0..<8).map { _ in .work(UUID()) })
        app.desk.chatFolders = [ChatFolder(name: "Synthetic", members: members)]
        for _ in 0..<12 {
            try expect(AssistantEdits.matchesSavedDesk(app), "unchanged chat folder refused after JSON reload")
        }
        var external = app.desk
        external.chatFolders?[0].members.remove(.home(primary.id))
        try JSONEncoder().encode(external).write(to: file, options: .atomic)
        try expect(!AssistantEdits.matchesSavedDesk(app), "external folder edit was ignored")
        print("PASS multi-source Home and folder order, external ref and member edits still conflict")
    }

    static func materialLifecycle(_ root: URL) async throws {
        try checkMaterialDesk(root)
        let fm = FileManager.default
        let base = root.appendingPathComponent("material-lifecycle")
        let home = base.appendingPathComponent("desktop")
        let memory = base.appendingPathComponent("memory")
        let app = JarvisStore(dataFolder: home)
        let library = MemoryStore(folder: memory)
        app.account = WorkAccount(signedIn: true)
        func upload(_ name: String, _ text: String) async throws -> MaterialRecord {
            let file = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            let result = try await app.materials.store.upload(file)
            try fm.removeItem(at: file)
            return result.record
        }
        let secret = "FalconPrivate907"
        let survivor = "MercuryValue480"
        let a = try await upload("V4_WIRE_FIRST_ONLY.\(secret).txt", "FINAL \(secret) 73.22 USD\n")
        let b = try await upload("V4_WIRE_SURVIVOR.txt", survivor + "\r\n" +
            String(repeating: "报价表 e\u{301} 🌿\r\n", count: 1800) + "FINAL Solstice 46.50 CNY\n" +
            String(repeating: "final schedule\n", count: 780))
        let c = try await upload("V4_WIRE_ISOLATED.txt", "FINAL IndependentCluster 560 CHF")
        let keys = [a,b,c].map { MaterialDream.reference($0) }
        let fileA = try await app.materials.store.dreamFiles().first { $0.record == a }!
        let engine = DreamingEngine(sources: { [] }, replay: true, sourceRoot: base)
        let runtime = DreamRuntime(engine: engine)
        let log = URL(fileURLWithPath: WorkBridge.resolve("codex")!).deletingLastPathComponent()
            .appendingPathComponent("material-wire.log")
        defer { try? fm.removeItem(at: log) }
        func wire() throws -> String { try String(contentsOf: log, encoding: .utf8) }
        func request(_ items: [MaterialRecord]) throws -> MaterialApproval {
            MaterialApproval(items, history: try DreamHistory.read(home), app: app)
        }
        func lookup(_ args: Object) async throws -> [Object] {
            try await DreamingEngine.evidence(args, app: app)["items"] as? [Object] ?? []
        }
        try expect(try await lookup(["query": "Solstice"]).isEmpty, "upload alone does not enable Home readback")
        let consent = try request([a,b])
        try await runtime.study(consent, app: app, library: library)
        try expect(library.allRecords.count == 1 && library.allRecords[0].title == secret, "verified wire write")
        try expect(library.allRecords[0].evidenceQuotes?.first?.ref == keys[0], "wire quote points to real source")
        let generic = MemoryTools(root: base, includePrivate: true, sources: [])
        let search = generic.invoke(["name": "memory_search", "arguments": ["query": secret]])
        try expect((search["items"] as? [Object])?.isEmpty == true && library.modelRecords.isEmpty,
                   "studied material stays out of untracked search and automatic Home prompts")
        try expect(runtime.history.entries.last?.summary == "" && runtime.history.entries.last?.moments.isEmpty == true,
                   "material summary cannot feed a later scheduled report")
        let pending = PendingMemoryChange(recordID: library.allRecords[0].id, title: secret,
                                          actionKind: .contentEdited, afterSummary: secret)
        library.enqueuePendingChange(pending)
        let unrelatedPass = DreamPass(app, library, stage: .increment, start: .distantPast, end: Date(),
                                 replay: false, rows: [], history: runtime.history, allowed: { true })
        try expect(unrelatedPass.records.isEmpty && !unrelatedPass.capturedPendingIDs.contains(pending.id),
                   "pending card edits cannot reintroduce a material into an unrelated prompt")
        try expect(runtime.history.seen[keys[0]] != nil && runtime.history.seen[keys[1]] == nil, "preview is not a read")
        try expect(!(try wire()).contains("IndependentCluster"), "unselected material absent from model wire")
        do {
            try await runtime.study(consent, app: app, library: library)
            throw Failure(check: "approval reused")
        } catch MemoryTools.Issue.unavailable {}
        try await runtime.study(request([b]), app: app, library: library)
        let restored = MemoryStore(folder: memory)
        try expect(restored.allRecords.contains { $0.body.contains("46.50 CNY") }, "middle fact persisted after restart")
        let matches = try await lookup(["query": "Solstice"])
        try expect(matches.count == 1 && matches[0]["ref"] as? String == keys[1]
                   && (matches[0]["text"] as? String)?.contains("46.50 CNY") == true, "Home keyword centered readback")
        let row = try await TimelineEvent.evidence(keys[1], history: runtime.history, app: app)
        var offset = 0, assembled = "", pages = 0
        while true {
            let page = try await lookup(["ref": "materials#" + keys[1], "text_offset": offset])
            guard let item = page.first, let body = item["text"] as? String else { throw Failure(check: "missing Home page") }
            try expect(item["covered_start"] as? Int == offset && body.count <= 8000, "bounded Home window")
            assembled += body
            pages += 1
            guard let next = item["next_text_offset"] as? Int else { break }
            try expect(next == assembled.count, "no duplicate page")
            offset = next
        }
        try expect(pages > 2 && assembled == row.text && assembled.contains("🌿"), "Home and Timeline including CRLF and emoji")
        try expect(try await lookup(["query": "no-such-literal-8912"]).isEmpty, "absent needle")
        try await runtime.study(request([c]), app: app, library: library)
        let independent = library.allRecords.first { $0.title == "IndependentCluster" }
        try expect(independent != nil, "independent card")
        let old = try request([b])
        let before = try DreamHistory.read(home)
        let historyBytes = try Data(contentsOf: DreamHistory.file(home))
        let local = LocalMemorySummary.render(library.records, label: "local")
        try expect(try local?.contains(secret) == true && Data(contentsOf: DreamHistory.file(home)) == historyBytes,
                   "view-only material fallback")
        let neighbor = MemoryRecord(title: "Local link", body: "", category: .knowledge)
        guard let original = library.records.first(where: { $0.title == secret }),
              library.save(neighbor),
              library.addLink(between: neighbor.id, and: original.id),
              library.removeLink(between: neighbor.id, and: original.id),
              library.addLink(between: neighbor.id, and: original.id),
              let card = library.records.first(where: { $0.title == secret })
        else { throw Failure(check: "studied card links") }
        let queue = library.pendingChanges.filter { $0.recordID == neighbor.id }
        try expect(!String(decoding: try JSONEncoder().encode(queue), as: UTF8.self).contains(secret),
                   "link edits cannot copy material titles into an ordinary prompt")
        try expect(library.archive(card, app: app) && LocalMemorySummary.render(library.records, label: "local")?.contains(secret) != true,
                   "archive hides a locally summarized material")
        // Stress a repair whose surviving source was previously read end to end.
        let removed = try await runtime.revoke(a, app: app, library: library)
        try expect(removed.enqueuedRepairs == [keys[1]] && runtime.history.coveredIntervals(for: keys[1]).isEmpty,
                   "source#ref canonicalized, stale coverage reset")
        let repeated = try await runtime.revoke(a, app: app, library: library)
        try expect(repeated.scrubbedRecords == 0, "revoke retry is idempotent")
        try expect(!fm.fileExists(atPath: a.fileURL.path) && !library.allRecords.contains { $0.title == secret },
                   "removed local copy and card")
        try expect(library.allRecords.contains { $0 == independent }, "independent card byte-equivalent")
        try expect(library.allRecords.contains { $0.title == "Solstice" } &&
                   !library.modelRecords.contains { $0.title == "Solstice" }, "pending recheck hidden in automatic model context")
        try expect(try await lookup(["ref": keys[0]]).isEmpty, "no Home lookup for revoked ref")
        try expect(try await lookup(["ref": keys[1]]).isEmpty, "repair held from Home")
        do { _ = try await app.materials.store.dreamData(fileA); throw Failure(check: "stale file readable") }
        catch MaterialStore.Failure.changedDuringRead {}
        do { try before.save(home); throw Failure(check: "stale history restored") }
        catch DreamTransaction.Failure.conflict {}
        do { try await runtime.study(old, app: app, library: library); throw Failure(check: "stale approval") }
        catch MemoryTools.Issue.unavailable {}
        try noSentinel(secret, in: base)
        try Data().write(to: log)
        let observed = log.deletingLastPathComponent().appendingPathComponent("observe-materials")
        try Data().write(to: observed)
        defer { try? fm.removeItem(at: observed) }
        let restarted = DreamRuntime(engine: engine)
        let tomorrow = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400)
        var current = try DreamHistory.read(home)
        current.initialStart = tomorrow
        current.nextDaily = tomorrow
        current.cursor = tomorrow
        current.deltaModeEnabled = true
        try current.save(home)
        for hour in [10,12,14] {
            try await restarted.advance(to: tomorrow.addingTimeInterval(Double(hour * 3600)), app: app, library: library,
                                        manual: hour == 12)
        }
        try expect(try wire().isEmpty && restarted.history.repairQueue == [keys[1]], "no scheduled or manual resubmission")
        let ordinary = DreamEvidence(ref: DreamInputs.reference("notes", "independent"), source: "notes",
            date: tomorrow.addingTimeInterval(10), title: "OrdinaryNote", text: "ordinary-input-canary", mine: true)
        _ = try await restarted.processDelta(.increment, from: tomorrow, to: tomorrow.addingTimeInterval(20),
            contextRows: [], deltaRows: [ordinary], lateRows: [], coverage: [], sources: [], app: app, library: library)
        let output = try String(contentsOf: observed, encoding: .utf8)
        try expect(output.contains("OrdinaryNote") && !output.contains(survivor) && !output.contains(secret) &&
                   !output.contains("repair_queue") && !output.contains(keys[1]) &&
                   restarted.history.repairQueue == [keys[1]], "ordinary unrelated model request remains scoped")
        let approved = try request([b])
        try await restarted.study(approved, app: app, library: library)
        let repairWire = try wire()
        try expect(repairWire.contains(survivor) && repairWire.contains("46.50 CNY")
                   && !repairWire.contains(secret) && !repairWire.contains("IndependentCluster"), "only authorized repair source")
        try expect(restarted.history.repairQueue?.isEmpty == true, "re-read and successful commit clear repair")
        try expect(try await lookup(["query": "Solstice"]).count == 1, "Home access restored after confirmed reread")
        try noSentinel(secret, in: base)
        print("PASS real Swift MCP, blind fixture writes, quote binding, Home pages=\(pages), stale grants, restart, two ticks and manual zero-send, scoped repair")
        for step in 0...4 { try await interruptedRevoke(root, after: step) }
        print("PASS interrupt after each of five file exchanges, signed out / no Full Access, UTF-8 and UTF-16 byte probe")
    }

    private static func noSentinel(_ marker: String, in root: URL) throws {
        let patterns = [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian].map { marker.data(using: $0)! }
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw Failure(check: "cannot scan profile")
        }
        for case let url as URL in files {
            try expect(!url.lastPathComponent.contains(marker), "sentinel in filename")
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                let bytes = try Data(contentsOf: url)
                try expect(patterns.allSatisfy { bytes.range(of: $0) == nil }, "sentinel in \(url.lastPathComponent)")
            }
        }
    }

    private static func interruptedRevoke(_ root: URL, after step: Int) async throws {
        let fm = FileManager.default
        let base = root.appendingPathComponent("revoke-\(step)")
        let home = base.appendingPathComponent("desktop")
        let memory = base.appendingPathComponent("memory")
        let app = JarvisStore(dataFolder: home)
        let library = MemoryStore(folder: memory)
        let marker = "PrivateMarker887\(step)"
        let source = root.appendingPathComponent(marker + ".txt")
        try Data(marker.utf8).write(to: source)
        let file = try await app.materials.store.upload(source).record
        let ref = MaterialDream.reference(file)
        let other = DreamInputs.reference("materials", "remaining")
        let unrelated = MemoryRecord(title: "independent", body: "local", category: .knowledge)
        var row = MemoryRecord(title: marker, body: marker, category: .projects)
        row.formerNames = [marker]
        row.sector = marker
        row.evidenceTrail = ["materials#" + ref]
        row.exposedSources = [other, "materials#" + other]
        row.frozenAt = Date()
        var derived = MemoryRecord(title: marker, body: marker, category: .knowledge)
        derived.derivedFrom = [row.id.uuidString]
        try expect(library.commitConsolidation([row, unrelated, derived]), "revoke fixture")
        library.enqueuePendingChange(PendingMemoryChange(recordID: derived.id, title: marker, actionKind: .created, afterSummary: marker))
        let proof = TodoProof(id: ref, appID: "materials", date: Date(), summary: marker, excerpt: marker, mine: nil)
        app.desk.todos = [JournalTodo(text: marker, proofs: [proof])]
        try expect(TaskSync.mirror(app.desk.todos[0], id: UUID()).sourceReferences.contains(ref),
                   "a later task mirror retains the import dependency")
        let bound = ChatLog(materialRefs: [ref, other], customTitle: marker)
        let separate = ChatLog(customTitle: "Independent conversation")
        let legacy = ChatFolder.Member.work(UUID())
        app.desk.chats = [bound, separate]
        app.desk.chatFolders = [ChatFolder(name: "Saved", members: [.home(bound.id), .home(separate.id), legacy])]
        let tools = MemoryTools(root: base, includePrivate: true, sources: [])
        let found = tools.invoke(["name": "desktop_search", "arguments": ["kind": "todos", "query": marker]])
        try expect((found["items"] as? [Object])?.isEmpty == true, "unscoped tools cannot recover a material todo")
        var h = DreamHistory()
        h.seen[other] = DreamStamp(at: Date(), signature: "ok", source: "materials")
        var entry = DreamEntry(stage: .daily, start: Date(), end: Date())
        entry.summary = marker
        entry.graphBackup = DreamGraphBackup(before: [row], after: [])
        h.entries = [entry]
        h.messages = [DreamMessage(at: Date(), kind: "suggestion", title: marker, text: marker, refs: [ref], replay: false)]
        try h.save(home)
        for name in ["desktop/briefings-v1/summary.json", "desktop/memory-chat-v1.json", "dreaming/tickets/pending.progress"] {
            let path = base.appendingPathComponent(name)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: path)
        }
        let dirID = UUID()
        let orphan = DreamHarness.folder(dirID)
        _ = try MaterialScratch.remember(dirID, kind: .harness, home: home)
        try fm.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: orphan.appendingPathComponent("corpus.json"))
        app.homeAccess = .memory
        let runtime = DreamRuntime(engine: DreamingEngine(sources: { [] }))
        DreamTransaction.interruptAfterFile = step
        do {
            _ = try await runtime.revoke(file, app: app, library: library)
            throw Failure(check: "missing interruption at file \(step)")
        } catch DreamTransaction.Failure.storage {}
        DreamTransaction.interruptAfterFile = nil
        try expect(DreamTransaction.hasPending(home: home), "journal retained")
        do { _ = try await app.materials.store.list(); throw Failure(check: "read during interrupted revoke") }
        catch MaterialStore.Failure.storage {}
        try DreamTransaction.recover(home: home)
        try DreamTransaction.recover(home: home)
        let reloaded = JarvisStore(dataFolder: home)
        let after = try DreamHistory.read(home)
        try expect(try await reloaded.materials.store.list().isEmpty, "material index restored")
        try expect(after.repairQueue == [other] && after.revokedRefs?.contains(ref) == true, "tombstone and repair persisted")
        try expect(reloaded.desk.todos.isEmpty && reloaded.desk.chats.map(\.id) == [separate.id], "desk artifacts purged")
        try expect(reloaded.desk.chatFolders?.first?.members == [.home(separate.id), legacy],
                   "only the removed Home chat leaves its folder")
        let recoveredLibrary = MemoryStore(folder: memory)
        try expect(recoveredLibrary.allRecords == [unrelated], "unrelated card preserved")
        try expect(!recoveredLibrary.save(row), "stale editor may not restore a revoked card")
        try expect(!fm.fileExists(atPath: orphan.path), "interrupted MCP snapshot purged")
        try expect(fm.fileExists(atPath: source.path), "original outside library untouched")
        try noSentinel(marker, in: base)
    }
}
