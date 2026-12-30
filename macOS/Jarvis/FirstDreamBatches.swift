import Foundation

/// Durable per-item acknowledgements live in the same transaction as the cards.
/// Evidence bodies and search terms are never copied to this journal.
struct FirstBatchReceipt: Codable, Sendable {
    struct Item: Codable, Sendable {
        let token: String
        let id: UUID
        let revision: String
        let refs: [String]
    }
    let run: String
    let items: [Item]
    let next: String
    let saved: Date
    static func key(_ id: UUID) -> String { "m" + DreamInputs.reference("first-memory", id.uuidString) }
    static func todo(_ id: UUID) -> String { "t" + DreamInputs.reference("first-todo", id.uuidString) }
}

@MainActor final class FirstBatchWriter {
    typealias Object = [String: Any]
    let app: JarvisStore
    let library: MemoryStore
    let run: String
    let timeline: FirstDreamIndex
    let allowed: () -> Bool
    private(set) var batches: [FirstBatchReceipt]
    init(
        app: JarvisStore, library: MemoryStore, run: String, timeline: FirstDreamIndex, history: DreamHistory,
        allowed: @escaping () -> Bool
    ) {
        self.app = app
        self.library = library
        self.run = run
        self.timeline = timeline
        self.allowed = allowed
        batches = (history.firstBatches ?? []).filter { $0.run == run }
    }
    var items: [FirstBatchReceipt.Item] { batches.flatMap(\.items) }
    var ids: Set<UUID> { Set(items.map(\.id)) }
    var unchanged: Set<String> {
        let revisions = Dictionary(
            uniqueKeysWithValues: library.allRecords.map { ($0.id, AssistantEdits.revision($0)) })
        return Set(items.filter { revisions[$0.id] == $0.revision }.map { FirstBatchReceipt.key($0.id) })
    }
    var catalog: [DreamRow] {
        let written = ids
        return library.allRecords.filter { written.contains($0.id) && !$0.isFrozen }.map { record in
            DreamRow(
                id: FirstBatchReceipt.key(record.id), collection: "memory", label: record.title,
                body: record.body, at: record.activityDate, source: record.category.rawValue,
                citations: record.evidenceIDs.filter { timeline.offsets[$0] != nil })
        }.sorted { $0.id < $1.id }
    }
    static func normalized(_ input: Object) -> Object {
        var value = input
        for key in input.keys where input[key] is NSNull { value[key] = nil }
        if let fields = value["fields"] as? [String: String] {
            value["fields"] = fields.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return value
    }
    static func validate(_ args: Object) throws {
        func bad(_ key: String) throws -> Never { throw DreamInspector.Rejection(key) }
        guard let category = (args["category"] as? String).flatMap(MemoryCategory.init(rawValue:)) else {
            try bad("category: people, projects, tasks, knowledge or life")
        }
        for (field, limit) in [("title", 300), ("body", 15000)] {
            guard let s = args[field] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                s.unicodeScalars.count <= limit
            else { try bad("\(field): provide nonempty text up to \(limit) characters") }
        }
        if args["state"] != nil, !category.states.indices.contains(args["state"] as? Int ?? -1) {
            try bad("state: use a valid zero-based \(category.rawValue) state or omit it")
        }
        if args["importance"] != nil && ![MemoryCategory.tasks, .knowledge].contains(category) {
            try bad("importance: tasks or knowledge only")
        }
        if args["taskDomain"] != nil && category != .tasks { try bad("taskDomain: tasks only") }
        if args["projectType"] != nil && category != .projects { try bad("projectType: projects only") }
        if args["peopleGroup"] != nil && category != .people { try bad("peopleGroup: people only") }
        if args["due"] != nil && category != .tasks { try bad("due: tasks only") }
        let optional = Set([
            "state", "fields", "isPrivate", "importance", "taskDomain", "memoryDomain", "peopleGroup", "projectType", "due",
        ])
        if let key = Set(args.keys).subtracting(optional.union(["category", "title", "body"])).sorted().first {
            try bad("unexpected field \(String(key.prefix(40))); omit it")
        }
        do { try AssistantEdits.validateCreation(name: "memory_create", args: args) } catch {
            let base = args.filter { !optional.contains($0.key) }
            for key in args.keys.sorted() where optional.contains(key) {
                var test = base
                test[key] = args[key]
                if (try? AssistantEdits.validateCreation(name: "memory_create", args: test)) == nil {
                    try bad("\(key): invalid format for \(category.rawValue); correct it or omit it")
                }
            }
            try bad("invalid field combination; supply category, title, body and evidence")
        }
    }
    /// One transaction per model-selected batch. Validation failures are local to
    /// a row. Storage, scope and revision failures roll the whole transaction back.
    func write(_ input: [Object], read: Set<String>, next: String = "") throws -> Object {
        try Task.checkCancellation()
        guard allowed(), app.homeAccess == .full else { throw MemoryTools.Issue.unavailable }
        guard !input.isEmpty else { throw DreamInspector.Rejection("items: supply a nonempty array") }
        var results = [Object]()
        var work = [(Int, String, Object, [DreamEvidence])]()
        for (i, var args) in input.enumerated() {
            do {
                guard let keys = args.removeValue(forKey: "evidence") as? [String], !keys.isEmpty
                else {
                    throw DreamInspector.Rejection("evidence_missing: provide an array of verified event IDs")
                }
                let rows = try keys.enumerated().map { index, key -> DreamEvidence in
                    guard let row = timeline.row(key) else {
                        throw DreamInspector.Rejection("evidence_unknown[\(index)]: replace this ID with an event from this timeline.")
                    }
                    guard read.contains(row.ref) else {
                        throw DreamInspector.Rejection("evidence_unread[\(index)]: read \(row.ref) with evidence_get, including text continuations, then retry this item only.")
                    }
                    return row
                }
                args = Self.normalized(args)
                try Self.validate(args)
                let token = DreamCompletion.digest(
                    try DreamHarness.data(
                        [
                            args["category"] as! String, TaskSync.actionKey(args["title"] as! String),
                        ] + Array(Set(rows.map(\.ref))).sorted()))
                args["source"] = DreamPass.provenance(rows)
                args["occurred"] = rows[0].date.formatted(.iso8601)
                if rows.contains(where: { JarvisMCP.restricted($0.source) }) {
                    args["isPrivate"] = true
                }
                work.append((i, token, args, rows))
            } catch let issue as DreamInspector.Rejection {
                results.append(["index": i, "status": "fix", "error": issue.message])
            }
        }
        if !work.isEmpty {
            let saved = try DreamTransaction.commit(app: app, library: library) {
                desk, store -> [FirstBatchReceipt] in
                var history = try DreamHistory.read(desk.home)
                let prior = (history.firstBatches ?? []).filter { $0.run == run }
                var known = Dictionary(
                    prior.flatMap(\.items).map { ($0.token, $0.id) }, uniquingKeysWith: { a, _ in a })
                var created = [FirstBatchReceipt.Item]()
                for (i, token, args, rows) in work {
                    try Task.checkCancellation()
                    if let id = known[token] {
                        let exists = store.allRecords.contains { $0.id == id }
                        results.append([
                            "index": i, "status": exists ? "already_saved" : "removed_by_user",
                            "id": FirstBatchReceipt.key(id),
                        ])
                        continue
                    }
                    let title = args["title"] as! String
                    let category = args["category"] as! String
                    let key = TaskSync.actionKey(title)
                    let matches = store.allRecords.filter {
                        $0.category.rawValue == category
                            && ([$0.title] + ($0.formerNames ?? [])).contains { TaskSync.actionKey($0) == key }
                    }
                    if !matches.isEmpty {
                        results.append([
                            "index": i, "status": "title_exists", "ids": matches.map { FirstBatchReceipt.key($0.id) },
                        ])
                        continue
                    }
                    do {
                        let response = try AssistantEdits.apply(
                            name: "memory_create", args: args, app: desk, memories: store, dreaming: true,
                            eventTime: rows[0].date)
                        guard let id = (response["id"] as? String).flatMap(UUID.init(uuidString:)),
                            let revision = response["revision"] as? String, response["changed"] as? Bool == true
                        else {
                            throw AssistantEdits.Failure.storage
                        }
                        known[token] = id
                        created.append(.init(token: token, id: id, revision: revision, refs: rows.map(\.ref)))
                        results.append(["index": i, "status": "saved", "id": FirstBatchReceipt.key(id)])
                    } catch let failure as AssistantEdits.Failure where failure == .invalid || failure == .duplicate {
                        results.append(["index": i, "status": "fix", "error": failure.rawValue])
                    }
                }
                guard allowed(), app.homeAccess == .full else { throw MemoryTools.Issue.unavailable }
                var log = history.firstBatches ?? []
                if !created.isEmpty {
                    log.append(
                        .init(
                            run: run, items: created, next: String(MemoryTools.excerpt(next).prefix(300)),
                            saved: Date()))
                    history.firstBatches = log
                }
                try history.save(desk.home)
                return log.filter { $0.run == run }
            }
            batches = saved
        }
        results.sort { ($0["index"] as! Int) < ($1["index"] as! Int) }
        return [
            "results": results, "saved": results.filter { $0["status"] as? String == "saved" }.count,
            "written": ids.count, "batches": batches.count,
        ]
    }

    /// The MCP child has no profile path or generic edit permission. Only the host
    /// can apply an authenticated-in-context request to the active profile.
    func handle(_ dir: URL) {
        let input = dir.appendingPathComponent("batch-request.json")
        guard FileManager.default.fileExists(atPath: input.path) else { return }
        let owned = dir.appendingPathComponent("batch-processing.json")
        guard rename(input.path, owned.path) == 0 else { return }
        defer { try? FileManager.default.removeItem(at: owned) }
        var reply: Object = [:]
        var requestID = ""
        do {
            let data = try LocalConnector.read(owned, max: 540000)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? Object,
                let id = obj["id"] as? String, UUID(uuidString: id) != nil,
                let rows = obj["items"] as? [Object]
            else { throw MemoryTools.Issue.invalidArguments }
            requestID = id
            let audit = try JSONDecoder().decode(
                DreamAudit.self,
                from: LocalConnector.read(dir.appendingPathComponent("audit.json"), max: 8 * 1024 * 1024))
            reply = try write(rows, read: Set(audit.readEvents), next: obj["next"] as? String ?? "")
            let changed = Set((reply["results"] as? [Object] ?? []).compactMap { $0["id"] as? String })
            reply["rows"] = try JSONSerialization.jsonObject(
                with: DreamHarness.data(catalog.filter { changed.contains($0.id) }))
        } catch {
            reply = ["error": "Batch not acknowledged. Check permissions or storage, then retry the same items."]
        }
        guard !requestID.isEmpty else { return }
        let file = dir.appendingPathComponent(requestID + ".reply")
        if let data = try? JSONSerialization.data(withJSONObject: reply) {
            try? data.write(to: file, options: .atomic)
        }
    }
}
