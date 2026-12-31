import Foundation
import SQLite3

/// Private, disposable snapshot for one daily run. Only opaque group numbers
/// cross the tool boundary. A tombstone never carries an old title or body.
struct DreamDeltaIndex: Sendable {
    enum ChangeKind: String, Codable, Sendable { case context, new, updated, deleted }

    struct DeltaItem: Codable, Sendable {
        let ref: String
        let source: String
        let occurred: Date
        let discovered: Date
        let changeKind: ChangeKind
        let isLate: Bool
        let signature: String
        let revision: Int?
    }

    static let filename = "delta-timeline.sqlite3"
    let file: URL
    let digest: String
    let rows: [DreamEvidence]
    let deltas: [DeltaItem]
    let overview: String
    let offsets: [String: Int]
    let deltaRefs: Set<String>
    let sourceCount: Int
    let materialHome: URL?
    let marker: URL?

    // Resolve the macOS temporary directory alias, never the final component.
    fileprivate static func physicalPath(_ file: URL) throws -> String {
        guard file.lastPathComponent == filename, let dir = realpath(file.deletingLastPathComponent().path, nil)
        else { throw MemoryTools.Issue.unavailable }
        defer { free(dir) }
        #if JARVIS_SANDBOX
        guard SandboxRuntime.ownsIndexDirectory(String(cString: dir), prefix: "Jarvis-DeltaIndex-")
        else { throw MemoryTools.Issue.unavailable }
        #endif
        return String(cString: dir) + "/" + filename
    }

    static func directory(_ id: UUID) -> URL {
        #if JARVIS_SANDBOX
        let base = SandboxRuntime.scratchDirectory
        #else
        let base = DreamHarness.scratch
        #endif
        return base.appendingPathComponent("Jarvis-DeltaIndex-" + id.uuidString)
    }

    static func build(rows input: [DreamEvidence], deltas: [DeltaItem], end: Date,
                      coverage: [SourceCoverageSnapshot], materialHome: URL? = nil) throws -> Self {
        try Task.checkCancellation()
        let fm = FileManager.default
        let id = UUID()
        let dir = directory(id)
        let marker = try MaterialScratch.remember(id, kind: .index, home: materialHome)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { MaterialScratch.remove(dir, marker: marker) } }
        let url = dir.appendingPathComponent(filename)
        let unavailable = MemoryTools.Issue.unavailable
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw unavailable }

        var changes = [String: DeltaItem]()
        for item in deltas where item.occurred < end {
            if let old = changes[item.ref], old.discovered > item.discovered { continue }
            changes[item.ref] = item
        }
        // Session and connector projections may refer to the same event. Prefer
        // the session version with its conversation identity, and index it once.
        var live = [String: DreamEvidence]()
        for row in input where row.date < end && changes[row.ref]?.changeKind != .deleted {
            if live[row.ref]?.sessionRef == nil { live[row.ref] = row }
        }
        let rows = live.values.sorted { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date }
        let entries = changes.values.filter { $0.changeKind == .deleted || live[$0.ref] != nil }
            .sorted { $0.occurred == $1.occurred ? $0.ref < $1.ref : $0.occurred < $1.occurred }
        live.removeAll()
        var offsets = [String: Int]()
        offsets.reserveCapacity(rows.count)
        var groups = [String: Int](), byTopic = [Int: Int]()
        var sources = Set<String>()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        let classification = DreamV4Index.classifySources(rows)
        var previewsByRef = [String: String]()
        previewsByRef.reserveCapacity(rows.count)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(try physicalPath(url), &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
            == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            throw unavailable
        }
        do {
            defer { sqlite3_close(db) }
            func exec(_ sql: String) throws {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw unavailable }
            }
            func prepare(_ sql: String) throws -> OpaquePointer {
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement
                else { throw unavailable }
                return statement
            }
            func bind(_ s: OpaquePointer, _ index: Int32, _ value: String) throws {
                let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                guard sqlite3_bind_text(s, index, value, Int32(value.utf8.count), copy) == SQLITE_OK
                else { throw unavailable }
            }
            try exec("""
                PRAGMA secure_delete=ON;
                PRAGMA temp_store=MEMORY;
                PRAGMA journal_mode=OFF;
                PRAGMA synchronous=OFF;
                BEGIN;
                CREATE TABLE event(n INTEGER PRIMARY KEY,ref TEXT UNIQUE NOT NULL,ts REAL NOT NULL,
                    day TEXT NOT NULL,source TEXT NOT NULL,topic INTEGER NOT NULL,kind TEXT NOT NULL,
                    is_delta INTEGER NOT NULL,change_kind TEXT NOT NULL,is_late INTEGER NOT NULL,
                    discovered_ts REAL,mine INTEGER,label TEXT,body TEXT,preview TEXT,
                    bucket TEXT NOT NULL,dup_group TEXT NOT NULL,dup_count INTEGER NOT NULL);
                CREATE VIRTUAL TABLE event_fts USING fts5(ref UNINDEXED, title, tokens);
                CREATE TABLE deleted_delta(ref TEXT PRIMARY KEY,source TEXT NOT NULL,day TEXT NOT NULL,
                    discovered_ts REAL NOT NULL);
                """)
            try MaterialSegments.create(db)
            let stmt = try prepare("INSERT INTO event VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
            defer { sqlite3_finalize(stmt) }
            let ftsStmt = try prepare("INSERT INTO event_fts VALUES(?,?,?)")
            defer { sqlite3_finalize(ftsStmt) }
            var until = Date.distantPast, day = ""
            for (i, row) in rows.enumerated() {
                try Task.checkCancellation()
                if day.isEmpty || row.date >= until {
                    day = formatter.string(from: row.date)
                    until = calendar.dateInterval(of: .day, for: row.date)?.end ?? row.date
                }
                let item = changes[row.ref]
                guard item == nil || item?.source == row.source else { throw unavailable }
                let change = item?.changeKind ?? .context
                let kind = row.directKey != nil ? "direct" : row.sessionRef != nil ? "session" : "label"
                let key = row.source == MaterialDream.source ? row.ref : row.source + "\0" + kind + "\0" + (row.directKey ?? row.sessionRef ?? row.title)
                let topic = groups[key] ?? (groups.count + 1)
                groups[key] = topic
                if change != .context { byTopic[topic, default: 0] += 1 }
                sources.insert(row.source)
                offsets[row.ref] = i
                let preview = DreamV4Index.smartPreview(text: row.text, source: row.source, title: row.title)
                previewsByRef[row.ref] = preview
                let bucket = classification.bucketByRef[row.ref] ?? "compact"
                let dupGroup = classification.dupGroupByRef[row.ref] ?? ""
                let dupCount = classification.dupCountByRef[row.ref] ?? 1
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, Int64(i + 1))
                try bind(stmt, 2, row.ref)
                sqlite3_bind_double(stmt, 3, row.date.timeIntervalSince1970)
                try bind(stmt, 4, day)
                try bind(stmt, 5, row.source)
                sqlite3_bind_int64(stmt, 6, Int64(topic))
                try bind(stmt, 7, kind)
                sqlite3_bind_int(stmt, 8, change == .context ? 0 : 1)
                try bind(stmt, 9, change.rawValue)
                sqlite3_bind_int(stmt, 10, item?.isLate == true ? 1 : 0)
                if let item { sqlite3_bind_double(stmt, 11, item.discovered.timeIntervalSince1970) }
                else { sqlite3_bind_null(stmt, 11) }
                if let mine = row.mine { sqlite3_bind_int(stmt, 12, mine ? 1 : 0) }
                else { sqlite3_bind_null(stmt, 12) }
                try bind(stmt, 13, row.title)
                try bind(stmt, 14, row.text)
                try bind(stmt, 15, preview)
                try bind(stmt, 16, bucket)
                try bind(stmt, 17, dupGroup)
                sqlite3_bind_int64(stmt, 18, Int64(dupCount))
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw unavailable }

                if row.source == MaterialDream.source { try MaterialSegments.add(row, to: db) }
                let headText = row.text.count > DreamV4Index.indexTextCap
                    ? String(row.text.prefix(DreamV4Index.indexTextCap)) : row.text
                let ftsTokens = DreamV4Index.tokenizeFTS(row.title + "\n" + headText)
                sqlite3_reset(ftsStmt)
                try bind(ftsStmt, 1, row.ref)
                try bind(ftsStmt, 2, row.title)
                try bind(ftsStmt, 3, ftsTokens)
                guard sqlite3_step(ftsStmt) == SQLITE_DONE else { throw unavailable }
            }
            let removed = try prepare("INSERT INTO deleted_delta VALUES(?,?,?,?)")
            defer { sqlite3_finalize(removed) }
            for item in entries where item.changeKind == .deleted {
                try Task.checkCancellation()
                sqlite3_reset(removed)
                try bind(removed, 1, item.ref)
                try bind(removed, 2, item.source)
                try bind(removed, 3, formatter.string(from: item.occurred))
                sqlite3_bind_double(removed, 4, item.discovered.timeIntervalSince1970)
                guard sqlite3_step(removed) == SQLITE_DONE else { throw unavailable }
            }
            try exec("""
                CREATE INDEX chronological ON event(day,n);
                CREATE INDEX by_topic ON event(topic,n);
                CREATE INDEX by_source ON event(source,n);
                CREATE INDEX by_delta ON event(is_delta,n);
                CREATE INDEX by_late ON event(is_late,n);
                CREATE INDEX by_bucket ON event(bucket,n);
                COMMIT;
                """)
        }
        try Task.checkCancellation()
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        let digest = DreamCompletion.digest(try Data(contentsOf: url, options: .mappedIfSafe))
        var kinds = [ChangeKind: Int](), byDay = [String: Int](), bySource = [String: Int]()
        var deltaRefs = Set<String>(), late = 0
        for item in entries where item.changeKind != .context {
            deltaRefs.insert(item.ref)
            kinds[item.changeKind, default: 0] += 1
            if item.isLate { late += 1 }
            byDay[formatter.string(from: item.occurred), default: 0] += 1
            bySource[item.source, default: 0] += 1
        }
        let top = byTopic.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(12).map { "g\($0.key)=\($0.value)" }
        let adaptiveSection: String = {
            let deltaLiveRows = rows.enumerated().filter { deltaRefs.contains($0.element.ref) }
            if !deltaLiveRows.isEmpty && deltaLiveRows.count <= 60 {
                var listing = ["全部变更资料清单（共 \(deltaLiveRows.count) 条，建议按 6 篇/批并行调用 evidence_get(ids=[...]) 通读）："]
                var batchIDs = [String](), batches = [[String]]()
                for (idx, row) in deltaLiveRows {
                    let eid = "e\(idx + 1)"
                    batchIDs.append(eid)
                    if batchIDs.count == 6 { batches.append(batchIDs); batchIDs = [] }
                    let dDay = formatter.string(from: row.date)
                    let prev = String((previewsByRef[row.ref] ?? "").prefix(76))
                    let dc = classification.dupCountByRef[row.ref] ?? 1
                    let dupNote = dc >= 2 ? " [dup×\(dc)]" : ""
                    listing.append("\(eid) | \(row.ref) | \(dDay) | \(row.source) | \(row.text.count)c\(dupNote) | \(String(row.title.prefix(64))) | \(prev)")
                }
                if !batchIDs.isEmpty { batches.append(batchIDs) }
                let batchText = batches.enumerated().map { "批\($0.offset + 1): [\($0.element.joined(separator: ","))]" }.joined(separator: " ; ")
                listing.append("建议并行阅读批次：\(batchText)")
                return "\n" + listing.joined(separator: "\n")
            } else if deltaLiveRows.count > 60 {
                let bc = classification.bucketCounts
                var lines = [
                    "大库分桶（用 source_catalog(bucket=...) 分页浏览）：structured=\(bc["structured", default: 0])，compact=\(bc["compact", default: 0])，large(>12K)=\(bc["large", default: 0])，dup_reps=\(bc["dup_reps", default: 0])（已折叠重复副本 \(bc["dup_copy", default: 0]) 条）。"
                ]
                if !classification.dupRepRefs.isEmpty {
                    let repLines = classification.dupRepRefs.prefix(6).compactMap { ref -> String? in
                        guard let idx = offsets[ref] else { return nil }
                        let row = rows[idx]
                        let dc = classification.dupCountByRef[ref] ?? 2
                        let prev = String((previewsByRef[ref] ?? "").prefix(64))
                        return "e\(idx + 1)(\(ref), ×\(dc)副本) \(String(row.title.prefix(48))): \(prev)"
                    }
                    if !repLines.isEmpty {
                        lines.append("高频重复簇代表（copies 不增加可信度，警惕重复通稿）：\n" + repLines.joined(separator: "\n"))
                    }
                }
                let structRows = deltaLiveRows.reversed().filter { classification.bucketByRef[$0.element.ref] == "structured" }.prefix(10)
                if !structRows.isEmpty {
                    let sLines = structRows.map { idx, row in
                        let prev = String((previewsByRef[row.ref] ?? "").prefix(72))
                        return "e\(idx + 1)(\(row.ref), \(row.source), \(row.text.count)c) \(String(row.title.prefix(48))): \(prev)"
                    }
                    lines.append("最新结构化表格/台账/日志样本（优先核查）：\n" + sLines.joined(separator: "\n"))
                }
                let compactRows = deltaLiveRows.reversed().filter { classification.bucketByRef[$0.element.ref] == "compact" }.prefix(8)
                if !compactRows.isEmpty {
                    let cLines = compactRows.map { idx, row in
                        let prev = String((previewsByRef[row.ref] ?? "").prefix(72))
                        return "e\(idx + 1)(\(row.ref), \(row.source), \(row.text.count)c) \(String(row.title.prefix(48))): \(prev)"
                    }
                    lines.append("最新精简纪要/邮件/笔记样本：\n" + cLines.joined(separator: "\n"))
                }
                return "\n" + lines.joined(separator: "\n")
            }
            return ""
        }()
        let overview = """
            索引 \(rows.count) 条可读事件，截止 \(end.formatted(.iso8601)) 前，时区 \(calendar.timeZone.identifier)。
            变化 \(deltaRefs.count) 条，new=\(kinds[.new, default: 0])，updated=\(kinds[.updated, default: 0])，deleted=\(kinds[.deleted, default: 0])，is_late=\(late)。删除仅计数，无正文。
            按发生日 \(try DreamHarness.json(byDay))
            按来源 \(try DreamHarness.json(bySource))
            变化最多的会话 \(top.joined(separator: "、"))
            \(DreamCoverageBuilder.formatForPrompt(coverage))\(adaptiveSection)
            """
        complete = true
        return Self(file: url, digest: digest, rows: rows, deltas: entries, overview: overview,
                    offsets: offsets, deltaRefs: deltaRefs, sourceCount: sources.count, materialHome: materialHome, marker: marker)
    }

    func row(_ key: String) -> DreamEvidence? {
        if let i = offsets[key] { return rows[i] }
        guard key.first == "e", let n = Int(key.dropFirst()), n > 0, n <= rows.count, key == "e\(n)" else {
            return nil
        }
        return rows[n - 1]
    }

    func cleanUp() { MaterialScratch.remove(file.deletingLastPathComponent(), marker: marker) }
}


/// Fixed read-only SQL templates. Only validated selectors determine SQL shape.
enum DreamDeltaReader {
    typealias Object = [String: Any]
    static let toolNames = [
        "timeline_overview", "timeline_search", "timeline_context", "evidence_get", "anomaly_scan", "linked_sources", "source_catalog",
    ]

    static func tools() -> [Object] {
        let text: Object = ["type": "string", "minLength": 1, "maxLength": 160]
        let longText: Object = ["type": "string", "minLength": 1, "maxLength": 2000]
        let list: Object = ["type": "array", "items": text, "minItems": 1]
        let longList: Object = ["type": "array", "items": longText, "minItems": 1]
        let page: Object = ["type": "integer", "minimum": 0]
        let limit: Object = ["type": "integer", "minimum": 1]
        let boolean: Object = ["type": "boolean"]
        func options(_ values: [String]) -> Object { ["type": "string", "enum": values] }
        func tool(_ name: String, _ description: String, _ fields: Object, _ required: [String] = []) -> Object {
            let schema: Object = ["type": "object", "properties": fields, "required": required,
                                  "additionalProperties": false]
            return ["name": name, "description": description, "inputSchema": schema,
                    "annotations": ["readOnlyHint": true, "openWorldHint": false]]
        }
        let filters: Object = [
            "scope": options(["delta", "all"]), "source": text, "day": text, "from": text, "to": text,
            "is_late": boolean, "direction": options(["mine", "other"]), "offset": page, "limit": limit,
        ]
        var overview = filters
        overview["group_by"] = options(["day", "source", "conversation", "people"])
        overview["order"] = options(["oldest", "newest", "volume"])
        var search = filters
        search["order"] = options(["oldest", "newest"])
        search["topic"] = text
        search["topics"] = list
        search["query"] = text
        search["queries"] = list
        search["change_kind"] = options(["new", "updated", "context"])
        search["sample"] = boolean
        search["text_offset"] = page
        search["id"] = text
        let context: Object = ["id": text, "scope": options(["topic", "all"]),
                               "radius": ["type": "integer", "minimum": 1, "maximum": 12] as Object]
        var get = context
        get["ids"] = list
        get["offset"] = page
        get["limit"] = limit
        get["text_offset"] = page
        get["start_line"] = ["type": "integer", "minimum": 1] as Object
        get["max_chars"] = ["type": "integer", "minimum": 400, "maximum": DreamV4Index.maxEvidenceWindowChars] as Object
        get["numbered"] = boolean
        let anomaly: Object = [
            "id": text,
            "ids": list,
            "scope": options(["delta", "all"]),
            "max_windows": ["type": "integer", "minimum": 1, "maximum": 8] as Object,
            "limit": ["type": "integer", "minimum": 1, "maximum": 12] as Object,
        ]
        let linked: Object = [
            "queries": longList,
            "memory_ids": list,
            "exclude_ids": list,
            "limit": ["type": "integer", "minimum": 1, "maximum": 8] as Object,
        ]
        let catalog: Object = [
            "bucket": options(["all", "compact", "structured", "large", "dup_reps"]),
            "source": text,
            "scope": options(["delta", "all"]),
            "offset": page,
            "limit": ["type": "integer", "minimum": 1, "maximum": 48] as Object,
        ]
        return [
            tool("timeline_overview",
                 "Group live changes (default) or all events by local day, source, conversation or direct thread (people). Dates are inclusive YYYY-MM-DD. Labels do not verify identity.", overview),
            tool("timeline_search",
                 "Search live changes by default using FTS5 BM25 (exact numeric/percent/CJK) + substring + >64K tail scan. Collapses near-duplicate copies and returns compact matched-line snippets (with match_line) for keyword searches; follow up with evidence_get(id, start_line=match_line) for full context. Use scope=all to include context.", search),
            tool("timeline_context",
                 "Read chronological neighbors of an event ID or ref. Defaults to the same topic, radius 4. Use scope=all across sources.", context, ["id"]),
            tool("evidence_get",
                 "Read one id or a list of ids in order. Supports text_offset, 1-based start_line, max_chars (400..12000), and numbered=true. Returns start_line, end_line, covered_start, covered_end, total_chars, and optional table_hints. For a single id, radius or scope includes neighbors.", get),
            tool("anomaly_scan",
                 "Scan long (>12K) documents for interior language-agnostic anomalies (surprisal, script-switch, density, rare-term burst). Open hits via evidence_get(id, start_line=...).", anomaly),
            tool("linked_sources",
                 "Find unread events with highest distinctive-term IDF affinity to queries or memory_ids. Returns exact match_line and match_offset.", linked),
            tool("source_catalog",
                 "Page through compact source metadata and smart previews by bucket (all, compact, structured, large, dup_reps). Collapses near-duplicate copies. Open chosen IDs with evidence_get before citing.", catalog),
        ]
    }

    private static let columns = "n,ref,ts,day,source,topic,kind,is_delta,change_kind,is_late,label,body,mine,preview,bucket,dup_group,dup_count"
    private static let invalid = MemoryTools.Issue.invalidArguments

    private static func string(_ s: OpaquePointer, _ i: Int32) -> String {
        guard let bytes = sqlite3_column_text(s, i) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(s, i))), as: UTF8.self)
    }

    private static func number(_ s: OpaquePointer, _ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }

    private static func valid(_ value: String) -> Bool {
        (1...160).contains(value.count) && !value.utf8.contains(0)
    }

    private static func validLong(_ value: String) -> Bool {
        (1...2000).contains(value.count) && !value.utf8.contains(0)
    }

    private static func reference(_ id: String) -> (String, String) {
        if id.first == "e", let n = Int(id.dropFirst()), n > 0, id == "e\(n)" { return ("n=?", String(n)) }
        return ("ref=?", id)
    }

    private static func topic(_ value: String) throws -> Int {
        guard value.first == "g", let n = Int(value.dropFirst()), n > 0, value == "g\(n)" else { throw invalid }
        return n
    }

    private static func event(
        _ s: OpaquePointer,
        offset: Int = 0,
        startLine: Int? = nil,
        maxChars: Int? = nil,
        numbered: Bool = false,
        includePreview: Bool = false,
        includeTableHints: Bool = true
    ) throws -> Object {
        let body = string(s, 11)
        guard offset <= body.count else { throw invalid }
        let source = string(s, 4)
        let pageSize = maxChars ?? DreamV4Index.defaultEvidenceWindowChars
        let slice = DreamV4Index.readWindow(
            text: body,
            offset: offset,
            startLine: startLine,
            maxChars: pageSize,
            includeTableHints: includeTableHints
        )
        var result: Object = [
            "id": "e\(number(s, 0))", "ref": string(s, 1),
            "date": Date(timeIntervalSince1970: sqlite3_column_double(s, 2)).formatted(.iso8601),
            "day": string(s, 3), "source": source, "topic": "g\(number(s, 5))", "kind": string(s, 6),
            "is_delta": number(s, 7) == 1, "change_kind": string(s, 8), "is_late": number(s, 9) == 1,
            "title": string(s, 10), "text": slice.text,
            "start_line": slice.startLine, "end_line": slice.endLine,
            "covered_start": slice.startOffset, "covered_end": slice.endOffset,
            "total_chars": slice.totalChars,
        ]
        if let next = slice.nextOffset { result["next_text_offset"] = next }
        if !slice.tableHints.isEmpty { result["table_hints"] = slice.tableHints }
        if numbered { result["numbered_text"] = slice.numberedText }
        if includePreview { result["preview"] = string(s, 13) }
        if sqlite3_column_type(s, 12) != SQLITE_NULL { result["mine"] = number(s, 12) == 1 }
        return result
    }

    static func lookupMeta(file: URL, id: String) -> (ref: String, totalChars: Int)? {
        guard valid(id), !file.hasDirectoryPath,
              (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        else { return nil }
        return try? MemoryTools.withReadOnlyDatabase(path: DreamDeltaIndex.physicalPath(file)) { db in
            let (condition, value) = reference(id)
            var ptr: OpaquePointer?
            defer { sqlite3_finalize(ptr) }
            guard sqlite3_prepare_v2(db, "SELECT ref, body FROM event WHERE \(condition)", -1, &ptr, nil) == SQLITE_OK,
                  let s = ptr, sqlite3_stmt_readonly(s) == 1
            else { return nil }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(s, 1, value, -1, copy) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW else {
                return nil
            }
            return (ref: string(s, 0), totalChars: string(s, 1).count)
        }
    }

    private struct Reader {
        let db: OpaquePointer
        let args: Object

        func run(_ sql: String, _ bindings: [String], _ visit: (OpaquePointer) throws -> Void) throws {
            var ptr: OpaquePointer?
            defer { sqlite3_finalize(ptr) }
            guard sqlite3_prepare_v2(db, sql, -1, &ptr, nil) == SQLITE_OK, let s = ptr,
                sqlite3_stmt_readonly(s) == 1, Int(sqlite3_bind_parameter_count(s)) == bindings.count
            else { throw MemoryTools.Issue.unavailable }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (i, value) in bindings.enumerated() {
                guard sqlite3_bind_text(s, Int32(i + 1), value, -1, copy) == SQLITE_OK else { throw invalid }
            }
            while true {
                try Task.checkCancellation()
                switch sqlite3_step(s) {
                case SQLITE_DONE: return
                case SQLITE_ROW: try visit(s)
                default: throw MemoryTools.Issue.unavailable
                }
            }
        }

        func integer(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) throws -> Int {
            guard let raw = args[key] else { return fallback }
            guard let n = raw as? Int, CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(), range.contains(n)
            else { throw invalid }
            return n
        }

        func optionalInteger(_ key: String, _ range: ClosedRange<Int>) throws -> Int? {
            guard let raw = args[key] else { return nil }
            guard let n = raw as? Int, CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(), range.contains(n)
            else { throw invalid }
            return n
        }

        func flag(_ key: String) throws -> Bool? {
            guard let raw = args[key] else { return nil }
            guard let value = raw as? Bool, CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID() else { throw invalid }
            return value
        }

        func evidence(context: Bool) throws -> Object {
            let fields: Set<String> = context
                ? ["id", "scope", "radius", "text_offset", "start_line", "max_chars", "numbered"]
                : ["id", "ids", "text_offset", "offset", "limit", "start_line", "max_chars", "numbered"]
            guard Set(args.keys).isSubset(of: fields) else { throw invalid }
            let ids: [String]
            var next: Int?
            if let id = args["id"] as? String, args["ids"] == nil {
                ids = [id]
            } else if !context && args["ids"] != nil {
                (ids, next) = try JarvisMCP.evidencePage(args)
            } else { throw invalid }
            let position = try integer("text_offset", 0, 0...Int(Int32.max))
            let startLine = try optionalInteger("start_line", 1...Int(Int32.max))
            guard startLine == nil || (position == 0 && args["ids"] == nil) else { throw invalid }
            let maxChars = try optionalInteger("max_chars", 400...DreamV4Index.maxEvidenceWindowChars)
            let numbered = try flag("numbered") ?? false
            let radius = try integer("radius", 4, 1...12)
            guard let scope = (args["scope"] ?? "topic") as? String, ["topic", "all"].contains(scope)
            else { throw invalid }
            var items = [Object](), missing = [String]()
            // Apply max-min fair budget allocation for multi-ID batches exceeding 32K chars
            // Imported originals participate in the same budget as every other event.
            var fairCaps = [String: Int]()
            if !context && args["ids"] != nil && ids.count > 1 {
                var pageIDs = [String]()
                var requested = [Int]()
                for id in ids where valid(id) {
                    let (condition, value) = reference(id)
                    try run("SELECT body FROM event WHERE \(condition)", [value]) { s in
                        let bodyLen = string(s, 0).count
                        let desired = min(bodyLen, maxChars ?? DreamV4Index.defaultEvidenceWindowChars)
                        pageIDs.append(id)
                        requested.append(desired)
                    }
                }
                let batchCap = 32_000
                if requested.reduce(0, +) > batchCap {
                    let allocated = DreamV4Index.fairBudgetAllocate(lengths: requested, totalCap: batchCap)
                    for (id, cap) in zip(pageIDs, allocated) {
                        fairCaps[id] = max(400, cap)
                    }
                }
            }
            for id in ids {
                guard valid(id) else { throw invalid }
                let (condition, value) = reference(id)
                let itemMaxChars = context ? min(maxChars ?? DreamV4Index.defaultEvidenceWindowChars, 32_000 / (2 * radius + 1)) : fairCaps[id] ?? maxChars
                var anchor: Object?
                var n = 0, group = 0
                try run("SELECT \(columns) FROM event WHERE \(condition)", [value]) { s in
                    anchor = try event(s, offset: position, startLine: startLine, maxChars: itemMaxChars, numbered: numbered)
                    n = number(s, 0)
                    group = number(s, 5)
                }
                guard let anchor else { missing.append(id); continue }
                if !context { items.append(anchor); continue }
                let filter = scope == "topic" ? "topic=? AND " : ""
                let params = (scope == "topic" ? [String(group)] : []) + [String(n), String(radius)]
                try run("SELECT \(columns) FROM event WHERE \(filter)n<? ORDER BY n DESC LIMIT ?", params) {
                    items.append(try event($0, maxChars: itemMaxChars, numbered: numbered))
                }
                items.reverse()
                items.append(anchor)
                try run("SELECT \(columns) FROM event WHERE \(filter)n>? ORDER BY n LIMIT ?", params) {
                    items.append(try event($0, maxChars: itemMaxChars, numbered: numbered))
                }
            }
            var reply: Object = ["items": items, "unavailable": missing]
            reply["next_offset"] = next
            return reply
        }

        func anomalyScan() throws -> Object {
            let allowed: Set<String> = ["id", "ids", "scope", "max_windows", "limit"]
            guard Set(args.keys).isSubset(of: allowed) else { throw invalid }
            guard !(args["id"] != nil && args["ids"] != nil) else { throw invalid }
            let maxWindows = try integer("max_windows", 4, 1...8)
            let limit = try integer("limit", 8, 1...12)
            guard let scope = (args["scope"] ?? "all") as? String, ["delta", "all"].contains(scope)
            else { throw invalid }

            var candidates = [(n: Int, ref: String, title: String, body: String)]()
            if let single = args["id"] as? String {
                guard valid(single) else { throw invalid }
                let (condition, value) = reference(single)
                try run("SELECT n,ref,label,body FROM event WHERE \(condition)", [value]) { s in
                    candidates.append((number(s, 0), string(s, 1), string(s, 2), string(s, 3)))
                }
            } else if let rawIDs = args["ids"] {
                guard let idList = rawIDs as? [String], !idList.isEmpty, idList.count <= 48, idList.allSatisfy(valid)
                else { throw invalid }
                for id in idList {
                    let (condition, value) = reference(id)
                    try run("SELECT n,ref,label,body FROM event WHERE \(condition)", [value]) { s in
                        candidates.append((number(s, 0), string(s, 1), string(s, 2), string(s, 3)))
                    }
                }
            } else {
                let scopeFilter = scope == "delta" ? "is_delta=1 AND " : ""
                let sql = """
                    SELECT n,ref,label,body FROM event
                    WHERE \(scopeFilter)length(body) > \(DreamV4Index.anomalyMinChars)
                    ORDER BY length(body) DESC, n ASC LIMIT 24
                    """
                try run(sql, []) { s in
                    candidates.append((number(s, 0), string(s, 1), string(s, 2), string(s, 3)))
                }
            }

            var windows = [DreamV4Index.AnomalyWindow]()
            for c in candidates {
                windows.append(contentsOf: DreamV4Index.detectAnomalies(
                    text: c.body, docID: "e\(c.n)", ref: c.ref, title: c.title, maxWindows: maxWindows
                ))
            }
            windows.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.docID != rhs.docID { return lhs.docID < rhs.docID }
                return lhs.offset < rhs.offset
            }
            let items: [Object] = windows.prefix(limit).map { w in
                [
                    "id": w.docID, "ref": w.ref, "title": w.title, "score": w.score,
                    "offset": w.offset, "start_line": w.startLine, "end_line": w.endLine,
                    "snippet": w.snippet, "signals": w.signals,
                ]
            }
            return ["items": items]
        }

        func sourceCatalog() throws -> Object {
            let allowed: Set<String> = ["bucket", "source", "scope", "offset", "limit"]
            guard Set(args.keys).isSubset(of: allowed) else { throw invalid }
            let bucket = (args["bucket"] as? String) ?? "all"
            guard ["all", "compact", "structured", "large", "dup_reps"].contains(bucket) else { throw invalid }
            guard let scope = (args["scope"] ?? "delta") as? String, ["delta", "all"].contains(scope) else { throw invalid }
            let offset = try integer("offset", 0, 0...Int(Int32.max))
            let limit = min(48, try integer("limit", 24, 1...48))
            var conds = [String](), vals = [String]()
            if scope == "delta" { conds.append("is_delta=1") }
            if bucket == "all" {
                conds.append("bucket!='dup_copy'")
            } else {
                conds.append("bucket=?")
                vals.append(bucket)
            }
            if let src = args["source"] as? String {
                guard valid(src) else { throw invalid }
                conds.append("source=?")
                vals.append(src)
            }
            let whereClause = conds.isEmpty ? "" : " WHERE " + conds.joined(separator: " AND ")
            let orderSql = bucket == "dup_reps" ? "dup_count DESC, n DESC" : "n DESC"
            let sql = """
                SELECT n,ref,day,source,label,length(body),preview,bucket,dup_count
                FROM event\(whereClause) ORDER BY \(orderSql) LIMIT ? OFFSET ?
                """
            var rowsOut = [Object]()
            try run(sql, vals + [String(limit + 1), String(offset)]) { s in
                var item: Object = [
                    "id": "e\(number(s, 0))",
                    "ref": string(s, 1),
                    "day": string(s, 2),
                    "source": string(s, 3),
                    "title": string(s, 4),
                    "total_chars": number(s, 5),
                    "preview": string(s, 6),
                    "bucket": string(s, 7),
                ]
                let dc = number(s, 8)
                if dc >= 2 { item["dup_count"] = dc }
                rowsOut.append(item)
            }
            var reply: Object = ["items": Array(rowsOut.prefix(limit)), "bucket": bucket]
            if rowsOut.count > limit { reply["next_offset"] = offset + limit }
            return reply
        }

        func linkedSources() throws -> Object {
            let allowed: Set<String> = ["queries", "memory_ids", "exclude_ids", "limit"]
            guard Set(args.keys).isSubset(of: allowed) else { throw invalid }
            let limit = try integer("limit", 5, 1...8)
            var queries = [String]()
            if let rawQ = args["queries"] {
                guard let qList = rawQ as? [String], !qList.isEmpty, qList.count <= 32, qList.allSatisfy(validLong)
                else { throw invalid }
                queries = qList
            }
            if let rawM = args["memory_ids"] {
                guard let mList = rawM as? [String], !mList.isEmpty, mList.count <= 32, mList.allSatisfy(valid)
                else { throw invalid }
            }
            guard !queries.isEmpty || args["memory_ids"] != nil else { throw invalid }
            var excludeSet = Set<String>()
            if let rawEx = args["exclude_ids"] {
                guard let exList = rawEx as? [String], exList.count <= 512, exList.allSatisfy(valid) else { throw invalid }
                excludeSet = Set(exList)
            }
            guard !queries.isEmpty else { return ["items": [Object]()] }

            var docs = [(id: String, ref: String, title: String, text: String)]()
            try run("SELECT n,ref,label,body FROM event ORDER BY n ASC", []) { s in
                docs.append((id: "e\(number(s, 0))", ref: string(s, 1), title: string(s, 2), text: string(s, 3)))
            }
            let hits = DreamV4Index.linkedSources(memoryTexts: queries, docs: docs, excludeRefs: excludeSet, limit: limit)
            let items: [Object] = hits.map { h in
                [
                    "id": h.docID, "ref": h.ref, "title": h.title,
                    "match_line": h.matchLine, "match_offset": h.matchOffset,
                    "score": h.score, "preview": h.preview,
                ]
            }
            return ["items": items]
        }

        func timeline(summary: Bool) throws -> Object {
            let offset = try integer("offset", 0, 0...Int(Int32.max))
            let limit = min(48, try integer("limit", 12, 1...Int.max))
            let position = try integer("text_offset", 0, 0...Int(Int32.max))
            let sample = try flag("sample") ?? false
            guard position == 0 || (args["id"] != nil && offset == 0),
                !sample || (position == 0 && offset == 0),
                let scope = (args["scope"] ?? "delta") as? String, ["delta", "all"].contains(scope)
            else { throw invalid }
            var terms = [String](), values = [String]()
            var baseTerms = [String](), baseValues = [String]()
            var activeQueries = [String]()
            if scope == "delta" {
                terms.append("is_delta=1")
                baseTerms.append("is_delta=1")
            }
            if let late = try flag("is_late") {
                terms.append("is_late=?")
                values.append(late ? "1" : "0")
                baseTerms.append("is_late=?")
                baseValues.append(late ? "1" : "0")
            }
            let common: Set<String> = ["source", "day", "from", "to", "direction", "order", "is_late",
                                       "scope", "offset", "limit"]
            let extra: Set<String> = summary ? ["group_by"]
                : ["query", "queries", "topic", "topics", "id", "change_kind", "sample", "text_offset"]
            guard Set(args.keys).isSubset(of: common.union(extra)) else { throw invalid }
            for key in args.keys.sorted() {
                switch key {
                case "scope", "is_late", "offset", "limit", "text_offset", "sample": continue
                case "topics", "queries":
                    guard let list = args[key] as? [String], !list.isEmpty, list.allSatisfy(valid) else { throw invalid }
                    if key == "topics" {
                        let encoded = try DreamHarness.json(list.map(topic))
                        terms.append("topic IN (SELECT value FROM json_each(?))")
                        values.append(encoded)
                        baseTerms.append("topic IN (SELECT value FROM json_each(?))")
                        baseValues.append(encoded)
                    } else {
                        activeQueries.append(contentsOf: list)
                        let ftsParts = list.map(DreamV4Index.ftsQuery).filter { !$0.isEmpty }
                        let encoded = try DreamHarness.json(list)
                        if !ftsParts.isEmpty {
                            let ftsExpr = ftsParts.map { "(\($0))" }.joined(separator: " OR ")
                            terms.append("""
                                (EXISTS (SELECT 1 FROM json_each(?) AS word
                                WHERE instr(lower(label),lower(word.value))>0 OR instr(lower(body),lower(word.value))>0)
                                OR ref IN (SELECT ref FROM event_fts WHERE event_fts MATCH ?))
                                """)
                            values += [encoded, ftsExpr]
                        } else {
                            terms.append("""
                                EXISTS (SELECT 1 FROM json_each(?) AS word
                                WHERE instr(lower(label),lower(word.value))>0 OR instr(lower(body),lower(word.value))>0)
                                """)
                            values.append(encoded)
                        }
                    }
                    continue
                default: break
                }
                guard let value = args[key] as? String, valid(value) else { throw invalid }
                switch key {
                case "day", "from", "to":
                    guard value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil else { throw invalid }
                    let clause = key == "from" ? "day>=?" : key == "to" ? "day<=?" : "day=?"
                    terms.append(clause); values.append(value)
                    baseTerms.append(clause); baseValues.append(value)
                case "source":
                    terms.append("source=?"); values.append(value)
                    baseTerms.append("source=?"); baseValues.append(value)
                case "id":
                    let (condition, parameter) = reference(value)
                    terms.append(condition); values.append(parameter)
                    baseTerms.append(condition); baseValues.append(parameter)
                case "topic":
                    let t = String(try topic(value))
                    terms.append("topic=?"); values.append(t)
                    baseTerms.append("topic=?"); baseValues.append(t)
                case "query":
                    activeQueries.append(value)
                    let ftsExpr = DreamV4Index.ftsQuery(value)
                    if !ftsExpr.isEmpty {
                        terms.append("(instr(lower(label),lower(?))>0 OR instr(lower(body),lower(?))>0 OR ref IN (SELECT ref FROM event_fts WHERE event_fts MATCH ?))")
                        values += [value, value, ftsExpr]
                    } else {
                        terms.append("(instr(lower(label),lower(?))>0 OR instr(lower(body),lower(?))>0)")
                        values += [value, value]
                    }
                case "change_kind":
                    guard ["new", "updated", "context"].contains(value) else { throw invalid }
                    terms.append("change_kind=?"); values.append(value)
                    baseTerms.append("change_kind=?"); baseValues.append(value)
                case "direction":
                    guard ["mine", "other"].contains(value) else { throw invalid }
                    let clause = value == "mine" ? "mine=1" : "mine=0"
                    terms.append(clause)
                    baseTerms.append(clause)
                case "order":
                    guard ["newest", "oldest"].contains(value) || (summary && value == "volume") else { throw invalid }
                case "group_by": break
                default: throw invalid
                }
            }
            let mode = args["group_by"] as? String ?? "day"
            if mode == "people" {
                terms.append("kind='direct'")
                baseTerms.append("kind='direct'")
            }
            let filter = terms.isEmpty ? "" : " WHERE " + terms.joined(separator: " AND ")
            let order = args["order"] as? String
            let page = values + [String(limit + 1), String(offset)]
            var items = [Object]()
            if summary {
                let groupColumn: String
                switch mode {
                case "day": groupColumn = "day"
                case "source": groupColumn = "source"
                case "conversation", "people": groupColumn = "topic"
                default: throw invalid
                }
                let sort: String
                if order == "newest" { sort = "last_n DESC" }
                else if order == "volume" || (order == nil && groupColumn == "topic") { sort = "total DESC,last_n DESC" }
                else { sort = "first_n" }
                // Qualify the grouping key so SQLite cannot resolve it to the storage column event.bucket.
                let sql = """
                    SELECT event.\(groupColumn),count(*) AS total,sum(is_delta),sum(is_late),sum(mine=1),sum(mine=0),
                        count(DISTINCT day),min(n) AS first_n,max(n) AS last_n
                    FROM event\(filter) GROUP BY event.\(groupColumn)
                    ORDER BY \(sort),event.\(groupColumn) LIMIT ? OFFSET ?
                    """
                try run(sql, page) { s in
                    var group: Object = [
                        "count": number(s, 1), "delta_count": number(s, 2), "late_count": number(s, 3),
                        "mine": number(s, 4), "other": number(s, 5), "active_days": number(s, 6),
                        "first_id": "e\(number(s, 7))", "last_id": "e\(number(s, 8))",
                    ]
                    if groupColumn == "topic" {
                        group["topic"] = "g\(number(s, 0))"
                        try run("SELECT source,kind,label,day FROM event WHERE n=?", [String(number(s, 8))]) { row in
                            group["source"] = string(row, 0)
                            group["kind"] = string(row, 1)
                            group["label"] = string(row, 2)
                            group["last_day"] = string(row, 3)
                        }
                    } else { group[mode] = string(s, 0) }
                    items.append(group)
                }
            } else if sample {
                var matches = [Int]()
                let sort = order == "newest" ? "DESC" : "ASC"
                try run("SELECT n FROM event\(filter) ORDER BY n \(sort)", values) { matches.append(number($0, 0)) }
                let size = min(limit, matches.count)
                for i in 0..<size {
                    let n = matches[i * (matches.count - 1) / max(1, size - 1)]
                    try run("SELECT \(columns) FROM event WHERE n=?", [String(n)]) {
                        items.append(try event($0, includePreview: true))
                    }
                }
                return ["items": items, "matches": matches.count, "sampled": true]
            } else if !activeQueries.isEmpty && order == nil && position == 0 && args["id"] == nil {
                // For an approved materials pass, rank complete text in
                // overlapping passages. Never cut a candidate list by date.
                var imported = false
                try run("SELECT 1 FROM event WHERE source=? LIMIT 1", [MaterialDream.source]) { _ in imported = true }
                if imported {
                    var eligible = Set<String>()
                    let whereClause = baseTerms.isEmpty ? "" : " WHERE " + baseTerms.joined(separator: " AND ")
                    try run("SELECT ref FROM event" + whereClause, baseValues) { eligible.insert(string($0, 0)) }
                    let ranked = try MaterialSegments.rank(activeQueries, db: db, eligible: eligible, count: offset + limit + 1)
                    // Without indexed terms (e.g. punctuation or a lone
                    // ideograph) retain literal substring lookup below.
                    if !ranked.isEmpty || activeQueries.contains(where: MaterialSegments.hasIdentifier) {
                        for match in ranked.dropFirst(offset).prefix(limit) {
                            try run("SELECT \(columns) FROM event WHERE ref=?", [match.ref]) { s in
                                var item = try event(s, offset: match.windowStart, maxChars: MaterialSegments.Hit.windowSize)
                                item["match_offset"] = match.start
                                item["match_line"] = item["start_line"]
                                items.append(item)
                            }
                        }
                        var reply: Object = ["items": items]
                        if ranked.count > offset + limit { reply["next_offset"] = offset + limit }
                        return reply
                    }
                }
                // Relevance-ranked, duplicate-collapsed, compact matched-line search!
                var bm25ByRef = [String: Double]()
                let scoped = baseTerms.isEmpty ? "" : " AND ref IN (SELECT ref FROM event WHERE " + baseTerms.joined(separator: " AND ") + ")"
                let ftsParts = activeQueries.map(DreamV4Index.ftsQuery).filter { !$0.isEmpty }
                if !ftsParts.isEmpty {
                    let ftsExpr = ftsParts.map { "(\($0))" }.joined(separator: " OR ")
                    try? run("SELECT ref, bm25(event_fts) FROM event_fts WHERE event_fts MATCH ? \(scoped) ORDER BY bm25(event_fts) LIMIT 160", [ftsExpr] + baseValues) { s in
                        let r = string(s, 0)
                        let sc = max(0.01, -sqlite3_column_double(s, 1)) + 4.0 // strict AND tier bonus
                        bm25ByRef[r] = max(bm25ByRef[r] ?? 0, sc)
                    }
                }
                // Supplement with relaxed OR BM25 for multi-word natural-language queries when strict hits are sparse
                if bm25ByRef.count < max(limit * 3, 24) {
                    let relaxedParts = activeQueries.map(DreamV4Index.ftsQueryRelaxed).filter { !$0.isEmpty }
                    if !relaxedParts.isEmpty {
                        let relaxedExpr = relaxedParts.map { "(\($0))" }.joined(separator: " OR ")
                        try? run("SELECT ref, bm25(event_fts) FROM event_fts WHERE event_fts MATCH ? \(scoped) ORDER BY bm25(event_fts) LIMIT 120", [relaxedExpr] + baseValues) { s in
                            let r = string(s, 0)
                            let sc = max(0.01, -sqlite3_column_double(s, 1))
                            bm25ByRef[r] = max(bm25ByRef[r] ?? 0, sc)
                        }
                    }
                }
                let candLimit = min(200, max((offset + limit) * 6, 96))
                struct Candidate {
                    let n: Int
                    let dupGroup: String
                    let dupCount: Int
                    let score: Double
                    let row: Object
                }
                var candidates = [Candidate]()
                var matchedIDs = Set<Int>()

                func buildCompactHit(_ s: OpaquePointer, tailHit: (line: Int, offset: Int, score: Double, snippet: String)? = nil) -> Candidate {
                    let n = number(s, 0)
                    let ref = string(s, 1)
                    let title = string(s, 10)
                    let body = string(s, 11)
                    let dupGroup = string(s, 15)
                    let dupCount = number(s, 16)
                    let bm25 = bm25ByRef[ref] ?? 0.0
                    let snipMax = body.count <= 1600 ? max(400, body.count) : 1200
                    let matched: DreamV4Index.MatchedSnippet
                    if let tailHit {
                        let sl = DreamV4Index.readWindow(text: body, offset: max(0, tailHit.offset - 300), maxChars: 1200, includeTableHints: true)
                        matched = DreamV4Index.MatchedSnippet(slice: sl, matchLine: tailHit.line, matchOffset: tailHit.offset, matchScore: tailHit.score + 4.0)
                    } else {
                        matched = DreamV4Index.matchedSnippet(text: body, queries: activeQueries, maxChars: snipMax)
                    }
                    let titleLower = title.lowercased()
                    var titleBoost = 0.0
                    for q in activeQueries where titleLower.contains(q.lowercased()) { titleBoost += 5.0 }
                    let totalScore = matched.matchScore + titleBoost + min(8.0, bm25)

                    let sl = matched.slice
                    var obj: Object = [
                        "id": "e\(n)", "ref": ref,
                        "date": Date(timeIntervalSince1970: sqlite3_column_double(s, 2)).formatted(.iso8601),
                        "day": string(s, 3), "source": string(s, 4), "topic": "g\(number(s, 5))", "kind": string(s, 6),
                        "is_delta": number(s, 7) == 1, "change_kind": string(s, 8), "is_late": number(s, 9) == 1,
                        "title": title, "text": sl.text,
                        "start_line": sl.startLine, "end_line": sl.endLine,
                        "covered_start": sl.startOffset, "covered_end": sl.endOffset,
                        "total_chars": sl.totalChars,
                        "match_line": matched.matchLine, "match_offset": matched.matchOffset,
                        "preview": string(s, 13),
                    ]
                    if let next = sl.nextOffset { obj["next_text_offset"] = next }
                    if !sl.tableHints.isEmpty { obj["table_hints"] = sl.tableHints }
                    if dupCount >= 2 { obj["dup_badge"] = "[\(dupCount) near-dup copies]" }
                    if let tailHit { obj["tail_snippet"] = tailHit.snippet }
                    if sqlite3_column_type(s, 12) != SQLITE_NULL { obj["mine"] = number(s, 12) == 1 }
                    return Candidate(n: n, dupGroup: dupGroup, dupCount: dupCount, score: totalScore, row: obj)
                }

                // 1. Pull top BM25-ranked refs first (so relevant hits in 2,476-doc vaults are NEVER cut off by chronological LIMIT!)
                if !bm25ByRef.isEmpty {
                    let topRefs = bm25ByRef.sorted { $0.value > $1.value }.prefix(candLimit).map(\.key)
                    let encodedRefs = try DreamHarness.json(topRefs)
                    var refTerms = baseTerms
                    refTerms.append("ref IN (SELECT value FROM json_each(?))")
                    let refFilter = " WHERE " + refTerms.joined(separator: " AND ")
                    try run("SELECT \(columns) FROM event\(refFilter)", baseValues + [encodedRefs]) { s in
                        let n = number(s, 0)
                        if matchedIDs.insert(n).inserted {
                            let body = string(s, 11)
                            let th = body.count > DreamV4Index.indexTextCap
                                ? DreamV4Index.scanTail(text: body, queries: activeQueries, limit: 1).first : nil
                            candidates.append(buildCompactHit(s, tailHit: th))
                        }
                    }
                }
                // 2. Supplement with direct substring hits (catches exact symbols/substrings missed by FTS)
                if candidates.count < candLimit {
                    let remLimit = candLimit - candidates.count
                    try run("SELECT \(columns) FROM event\(filter) ORDER BY n DESC LIMIT ?", values + [String(remLimit)]) { s in
                        let n = number(s, 0)
                        if matchedIDs.insert(n).inserted {
                            let body = string(s, 11)
                            let th = body.count > DreamV4Index.indexTextCap
                                ? DreamV4Index.scanTail(text: body, queries: activeQueries, limit: 1).first : nil
                            candidates.append(buildCompactHit(s, tailHit: th))
                        }
                    }
                }
                // 3. Always include >64K tail-only hits!
                var tailConds = baseTerms
                tailConds.append("length(body) > \(DreamV4Index.indexTextCap)")
                let tailFilter = " WHERE " + tailConds.joined(separator: " AND ")
                try run("SELECT \(columns) FROM event\(tailFilter) ORDER BY n DESC LIMIT 128", baseValues) { s in
                    let n = number(s, 0)
                    guard !matchedIDs.contains(n) else { return }
                    let body = string(s, 11)
                    if let hit = DreamV4Index.scanTail(text: body, queries: activeQueries, limit: 1).first {
                        matchedIDs.insert(n)
                        candidates.append(buildCompactHit(s, tailHit: hit))
                    }
                }
                // 4. Sort by relevance score descending and collapse duplicate clusters
                candidates.sort { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.n > rhs.n
                }
                var seenDup = Set<String>()
                var deduped = [Object]()
                for c in candidates {
                    if !c.dupGroup.isEmpty && !seenDup.insert(c.dupGroup).inserted { continue }
                    deduped.append(c.row)
                }
                let sliced = Array(deduped.dropFirst(min(offset, deduped.count)))
                items = Array(sliced.prefix(limit + 1))
            } else {
                let sort = order == "newest" ? "DESC" : "ASC"
                var matchedIDs = Set<Int>()
                try run("SELECT \(columns) FROM event\(filter) ORDER BY n \(sort) LIMIT ? OFFSET ?", page) { s in
                    let n = number(s, 0)
                    matchedIDs.insert(n)
                    var rowObj = try event(s, offset: position, includePreview: true)
                    if !activeQueries.isEmpty {
                        let body = string(s, 11)
                        if body.count > DreamV4Index.indexTextCap,
                           let hit = DreamV4Index.scanTail(text: body, queries: activeQueries, limit: 1).first {
                            rowObj["match_line"] = hit.line
                            rowObj["match_offset"] = hit.offset
                            rowObj["tail_snippet"] = hit.snippet
                        }
                    }
                    items.append(rowObj)
                }
                // Tail scan for >64K docs whose match only occurs past indexTextCap (e.g. NFKC/signed decimals in tail).
                // Only append when items.count < limit so tail hits are never dropped off prefix(limit) with a broken next_offset.
                if !activeQueries.isEmpty && offset == 0 && items.count < limit {
                    var tailConds = baseTerms
                    tailConds.append("length(body) > \(DreamV4Index.indexTextCap)")
                    let tailFilter = " WHERE " + tailConds.joined(separator: " AND ")
                    try run("SELECT \(columns) FROM event\(tailFilter) ORDER BY n \(sort) LIMIT 128", baseValues) { s in
                        let n = number(s, 0)
                        guard !matchedIDs.contains(n), items.count < limit else { return }
                        let body = string(s, 11)
                        if let hit = DreamV4Index.scanTail(text: body, queries: activeQueries, limit: 1).first {
                            var rowObj = try event(s, offset: position, includePreview: true)
                            rowObj["match_line"] = hit.line
                            rowObj["match_offset"] = hit.offset
                            rowObj["tail_snippet"] = hit.snippet
                            matchedIDs.insert(n)
                            items.append(rowObj)
                        }
                    }
                }
            }
            var reply: Object = ["items": Array(items.prefix(limit))]
            if items.count > limit { reply["next_offset"] = offset + limit }
            return reply
        }
    }

    static func query(file: URL, method: String, args input: Object) throws -> Object {
        guard toolNames.contains(method), !file.hasDirectoryPath,
            try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw invalid }
        let args = method == "evidence_get" ? try JarvisMCP.evidenceArguments(input) : input
        // Shared opener sets SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW,
        // trusted_schema=OFF, query_only=ON and temp_store=MEMORY.
        return try MemoryTools.withReadOnlyDatabase(path: DreamDeltaIndex.physicalPath(file)) { db in
            let reader = Reader(db: db, args: args)
            switch method {
            case "timeline_context":
                guard args["text_offset"] == nil else { throw invalid }
                return try reader.evidence(context: true)
            case "evidence_get":
                return try reader.evidence(context: args["radius"] != nil || args["scope"] != nil)
            case "timeline_overview": return try reader.timeline(summary: true)
            case "timeline_search": return try reader.timeline(summary: false)
            case "anomaly_scan": return try reader.anomalyScan()
            case "linked_sources": return try reader.linkedSources()
            case "source_catalog": return try reader.sourceCatalog()
            default: throw invalid
            }
        }
    }
}
