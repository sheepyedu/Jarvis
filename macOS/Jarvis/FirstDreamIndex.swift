import Foundation
import SQLite3

/// One immutable, scoped event store per initialization. Its directory is private to this
/// process. Both model runs get a read-only view. Bodies never enter the durable manifest.
struct FirstDreamIndex: Sendable {
    let file: URL
    let digest: String
    let rows: [DreamEvidence]
    let recent: Int
    let boundary: Date
    let end: Date
    let overview: String
    let sourceCount:Int
    let offsets: [String: Int]
    private let topicByRow:[Int]

    /// A compact map for the second pass. No titles or private conversation keys.
    /// Counts are hints about gaps. They never determine how many cards to write.
    func coverage(read:Set<String>,cited:Set<String>)throws->String {
        struct Group {
            var source:String
            var read=0, cited=0, recent=0, total=0, mine=0
        }
        var topics=[Int:Group]()
        var sources=[String:[Int]]()
        for (i,row) in rows.enumerated() {
            if i.isMultiple(of:2048) {try Task.checkCancellation()}
            let topic=topicByRow[i]
            var g=topics[topic] ?? Group(source:row.source)
            let seen=read.contains(row.ref), used=cited.contains(row.ref)
            g.total+=1
            if row.mine==true {g.mine+=1}
            if row.date>=boundary {g.recent+=1}
            if seen {g.read+=1}
            if used {g.cited+=1}
            topics[topic]=g
            let n=row.date>=boundary ? 3:0
            if sources[row.source]==nil {sources[row.source]=[0,0,0,0,0,0]}
            sources[row.source]![n]+=1
            if seen {sources[row.source]![n+1]+=1}
            if used {sources[row.source]![n+2]+=1}
        }
        let leads=topics.filter{$0.value.cited==0}.sorted{a,b in
            let x=a.value,y=b.value
            if x.read != y.read {return x.read>y.read}
            if x.mine != y.mine {return x.mine>y.mine}
            if x.total != y.total {return x.total>y.total}
            return a.key<b.key
        }
        // Keep a mix of already investigated and untouched threads.
        let sample=Array(leads.lazy.filter{$0.value.read>0}.prefix(8))+Array(leads.lazy.filter{$0.value.read==0}.prefix(8))
        let preview=sample.map{ id,g in ["g\(id)",g.source,String(g.total),String(g.read),String(g.recent)]}
        return """
        分来源核对线索。每行依次为早期的总数、已查、批次引用数，近30天的总数、已查、批次引用数。
        \(try DreamHarness.json(sources))
        以下是尚无批次直接引用的部分分组，依次为 topic、来源、总数、已查、近期数量。可以用 topic 配合 sample=true 快速核实。没有引用也可能只是日常噪声，按内容决定是否补正。
        \(try DreamHarness.json(preview))
        """
    }
    static let filename = "first-timeline.sqlite3"
    static let unavailable = DreamManifest.Problem.unavailable

    // Foundation may shorten /private/var to /var. Resolve the directory
    // only, leaving the final component protected by SQLITE_OPEN_NOFOLLOW.
    static func physicalPath(_ file: URL) throws -> String {
        guard file.lastPathComponent == filename, let root = realpath(file.deletingLastPathComponent().path, nil)
        else { throw unavailable }
        defer { free(root) }
        #if JARVIS_SANDBOX
        guard SandboxRuntime.ownsIndexDirectory(String(cString: root), prefix: "Jarvis-FirstIndex-")
        else { throw unavailable }
        #endif
        return String(cString: root) + "/" + filename
    }

    static func build(_ input: [DreamEvidence], boundary: Date, end: Date) throws -> Self {
        let fm = FileManager.default
        #if JARVIS_SANDBOX
        let dir = SandboxRuntime.scratchDirectory.appendingPathComponent(
            "Jarvis-FirstIndex-" + UUID().uuidString)
        #else
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            "Jarvis-FirstIndex-" + UUID().uuidString)
        #endif
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? fm.removeItem(at: dir) } }
        let url = dir.appendingPathComponent(filename)
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw unavailable
        }
        var topicByRow=[Int]()
        let ordered = input.filter { $0.date < end }
        let rows =
            zip(ordered, ordered.dropFirst()).contains { a, b in
                a.date > b.date || (a.date == b.date && a.ref > b.ref)
            } ? ordered.sorted { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date } : ordered
        var recent = 0
        var offsets = [String: Int]()
        offsets.reserveCapacity(rows.count)
        var groups = [String: Int]()
        var bySource = [String: Int]()
        var byMonth = [String: Int]()
        var db: OpaquePointer?
        guard
            sqlite3_open_v2(try physicalPath(url), &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
                == SQLITE_OK,
            let connection = db
        else {
            sqlite3_close(db)
            throw unavailable
        }
        do {
            defer { sqlite3_close(connection) }
            func exec(_ sql: String) throws {
                guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw unavailable }
            }
            try exec(
                """
                PRAGMA temp_store=MEMORY;
                PRAGMA journal_mode=OFF;
                PRAGMA synchronous=OFF;
                BEGIN;
                CREATE TABLE event(n INTEGER PRIMARY KEY,ref TEXT UNIQUE NOT NULL,ts REAL NOT NULL,
                    day TEXT NOT NULL,source TEXT NOT NULL,topic INTEGER NOT NULL,kind TEXT NOT NULL,
                    recent INTEGER NOT NULL,mine INTEGER,label TEXT,body TEXT);
                """)
            var ptr: OpaquePointer?
            guard
                sqlite3_prepare_v2(connection, "INSERT INTO event VALUES(?,?,?,?,?,?,?,?,?,?,?)", -1, &ptr, nil)
                    == SQLITE_OK,
                let stmt = ptr
            else { throw unavailable }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            func bind(_ i: Int32, _ value: String) throws {
                guard sqlite3_bind_text(stmt, i, value, Int32(value.utf8.count), transient) == SQLITE_OK else {
                    throw unavailable
                }
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = cal
            f.timeZone = cal.timeZone
            f.dateFormat = "yyyy-MM-dd"
            var until = Date.distantPast
            var day = ""
            var month = ""
            for (i, row) in rows.enumerated() {
                try Task.checkCancellation()
                if row.date >= until {
                    day = f.string(from: row.date)
                    month = String(day.prefix(7))
                    until = cal.dateInterval(of: .day, for: row.date)?.end ?? row.date
                }
                let kind = row.directKey != nil ? "direct" : row.sessionRef != nil ? "session" : "label"
                let identity = row.directKey ?? row.sessionRef ?? row.title
                let key = row.source + "\0" + kind + "\0" + identity
                let topic = groups[key] ?? (groups.count + 1)
                groups[key] = topic
                topicByRow.append(topic)
                let current = row.date >= boundary
                if current { recent += 1 }
                offsets[row.ref] = i
                bySource[row.source, default: 0] += 1
                byMonth[month, default: 0] += 1
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, Int64(i + 1))
                try bind(2, row.ref)
                sqlite3_bind_double(stmt, 3, row.date.timeIntervalSince1970)
                try bind(4, day)
                try bind(5, row.source)
                sqlite3_bind_int64(stmt, 6, Int64(topic))
                try bind(7, kind)
                sqlite3_bind_int(stmt, 8, current ? 1 : 0)
                if let mine = row.mine { sqlite3_bind_int(stmt, 9, mine ? 1 : 0) } else { sqlite3_bind_null(stmt, 9) }
                try bind(10, row.title)
                try bind(11, row.text)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw unavailable }
            }
            try exec(
                """
                CREATE INDEX chronological ON event(day,n);
                CREATE INDEX by_topic ON event(topic,n);
                CREATE INDEX by_source ON event(source,n);
                CREATE INDEX by_period ON event(recent,n);
                CREATE INDEX by_kind ON event(kind,topic,n);
                COMMIT;
                """)
        }
        try Task.checkCancellation()
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        let digest = DreamCompletion.digest(try Data(contentsOf: url, options: .mappedIfSafe))
        let months = byMonth.keys.sorted().suffix(60).map { [$0, String(byMonth[$0]!)] }
        let overview = """
            \(rows.count) 条事件，\(groups.count) 个来源内分组。日期以 \(TimeZone.current.identifier) 为准。
            近 30 天从 \(boundary.formatted(.iso8601)) 起共 \(recent) 条，更早 \(rows.count-recent) 条，截止 \(end.formatted(.iso8601)) 前。
            各来源 \(try DreamHarness.json(bySource))
            月份与数量（最近最多 60 个有记录月份）\(try DreamHarness.json(months))
            """
        complete = true
        return Self(
            file: url, digest: digest, rows: rows, recent: recent, boundary: boundary, end: end, overview: overview,
            sourceCount:bySource.count, offsets: offsets,topicByRow:topicByRow)
    }
    func cleanUp() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    func row(_ key: String) -> DreamEvidence? {
        if let i = offsets[key] { return rows[i] }
        guard key.hasPrefix("e"), let n = Int(key.dropFirst()), n > 0, n <= rows.count, key == "e\(n)" else {
            return nil
        }
        return rows[n - 1]
    }
}

/// Bounded SQL templates only. User text and model-supplied filters are bound parameters.
enum FirstDreamReader {
    typealias Object = [String: Any]
    static let names = ["timeline_overview", "timeline_context", "draft_read"]
    static func tools(revising: Bool) -> [Object] {
        let str: Object = ["type": "string", "maxLength": 160]
        let page: Object = ["type": "integer", "minimum": 0]
        let filters: Object = [
            "source": str, "topic": str, "query": str, "day": str, "from": str, "to": str,
            "period": ["type":"string", "enum": ["recent", "earlier", "all"]] as Object, "direction": ["type":"string", "enum": ["mine", "other"]] as Object,
            "order": ["type":"string", "enum": ["oldest", "newest", "volume"]] as Object, "offset": page,
            "limit": ["type": "integer", "minimum": 1] as Object,
        ]
        func tool(_ name: String, _ desc: String, _ fields: Object, _ required: [String] = []) -> Object {
            [
                "name": name, "description": desc, "annotations": ["readOnlyHint": true, "openWorldHint": false],
                "inputSchema": [
                    "type": "object", "properties": fields, "required": required, "additionalProperties": false,
                ] as Object,
            ]
        }
        var overview = filters
        overview["group_by"] = ["type":"string", "enum": ["month", "day", "source", "conversation", "people"]] as Object
        var search = filters
        search["id"] = str
        search["queries"]=["type":"array","items":str,"minItems":1] as Object
        search["topics"]=["type":"array","items":str,"minItems":1] as Object
        search["sample"]=["type":"boolean","description":"Spread results evenly over matching history, including the earliest and latest matches."]
        search["text_offset"] = page
        var all = [
            tool(
                "timeline_overview",
                "Group the entire authorized timeline by month, day, source, conversation or people (direct threads only). Includes recent, outgoing, incoming and active day counts. Labels are leads, not verified identities. Local YYYY-MM-DD dates, inclusive. Use topic to follow a group.",
                overview),
            tool(
                "timeline_search",
                "Search by text, topic, source, direction or local dates. Use queries for alternate terms, topics for several conversations, sample=true for a chronological cross-section. Default oldest first. recent marks the last 30 days. Use next_offset for more.",
                search),
            tool(
                "timeline_context",
                "Read chronological neighbors around one event. Defaults to its own topic. Set scope=all to compare across sources.",
                [
                    "id": str, "scope": ["type":"string", "enum": ["topic", "all"]] as Object,
                    "radius": ["type": "integer", "minimum": 1, "maximum": 12] as Object,
                ], ["id"]),
        ]
        if revising {
            all.append(
                tool(
                    "draft_read",
                    "Read the first draft, by character offset. Continue at next_offset. The draft has not been applied.",
                    ["offset": page]))
        }
        return all
    }

    static func query(file: URL, method: String, args input: Object) throws -> Object {
        let a = method == "evidence_get" ? try JarvisMCP.evidenceArguments(input) : input
        let invalid = MemoryTools.Issue.invalidArguments
        guard !file.hasDirectoryPath, try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
        else { throw invalid }
        return try MemoryTools.withReadOnlyDatabase(path: FirstDreamIndex.physicalPath(file)) { db in
            func run(_ sql: String, _ binds: [String], _ visit: (OpaquePointer) throws -> Void) throws {
                var ptr: OpaquePointer?
                defer { sqlite3_finalize(ptr) }
                guard sqlite3_prepare_v2(db, sql, -1, &ptr, nil) == SQLITE_OK, let s = ptr,
                    sqlite3_stmt_readonly(s) == 1,
                    Int(sqlite3_bind_parameter_count(s)) == binds.count
                else { throw FirstDreamIndex.unavailable }
                for (i, value) in binds.enumerated() {
                    guard
                        sqlite3_bind_text(
                            s, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                            == SQLITE_OK
                    else { throw invalid }
                }
                while true {
                    let code = sqlite3_step(s)
                    if code == SQLITE_DONE { return }
                    guard code == SQLITE_ROW else { throw FirstDreamIndex.unavailable }
                    try visit(s)
                }
            }
            func string(_ s: OpaquePointer, _ n: Int32) -> String {
                guard let bytes = sqlite3_column_text(s, n) else { return "" }
                return String(
                    decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(s, n))), as: UTF8.self
                )
            }
            func number(_ s: OpaquePointer, _ n: Int32) -> Int { Int(sqlite3_column_int64(s, n)) }
            func integer(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) throws -> Int {
                guard let raw = a[key] else { return fallback }
                guard let n = raw as? Int, range.contains(n) else { throw invalid }
                return n
            }
            func reference(_ id: String) -> (String, String) {
                if id.first == "e", let n = Int(id.dropFirst()), n > 0, id == "e\(n)" { return ("n=?", String(n)) }
                return ("ref=?", id)
            }
            func event(_ s: OpaquePointer, offset: Int = 0) throws -> Object {
                let body = string(s, 9)
                guard offset <= body.count else { throw invalid }
                var obj: Object = [
                    "id": "e\(number(s,0))", "ref": string(s, 1),
                    "date": Date(timeIntervalSince1970: sqlite3_column_double(s, 2)).formatted(.iso8601),
                    "day": string(s, 3), "source": string(s, 4), "topic": "g\(number(s,5))", "kind": string(s, 6),
                    "recent": number(s, 7) == 1, "title": string(s, 8),
                    "text": String(body.dropFirst(offset).prefix(1500)),
                ]
                if body.count > offset + 1500 { obj["next_text_offset"] = offset + 1500 }
                if sqlite3_column_type(s, 10) != SQLITE_NULL { obj["mine"] = number(s, 10) == 1 }
                return obj
            }
            let columns = "n,ref,ts,day,source,topic,kind,recent,label,body,mine"
            var items = [Object]()
            if method == "evidence_get" || method == "timeline_context" {
                guard
                    Set(a.keys).isSubset(
                        of: method == "timeline_context" ? ["id", "scope", "radius"] : ["id", "ids", "text_offset", "offset", "limit"])
                else { throw invalid }
                let ids: [String]
                var next:Int?
                if let id = a["id"] as? String, a["ids"] == nil, a["offset"] == nil {
                    ids = [id]
                } else if a["ids"] != nil, method == "evidence_get" {
                    let page = try JarvisMCP.evidencePage(a)
                    ids = page.ids; next = page.next
                } else {
                    throw invalid
                }
                
                let pos = try integer("text_offset", 0, 0...1_000_000)
                var missing = [String]()
                for id in ids {
                    guard id.count <= 160, !id.isEmpty else { throw invalid }
                    let (whereID, key) = reference(id)
                    var anchor: Object?
                    try run("SELECT \(columns) FROM event WHERE " + whereID, [key]) {
                        anchor = try event($0, offset: pos)
                    }
                    guard let anchor else {
                        missing.append(id)
                        continue
                    }
                    if method == "evidence_get" {
                        items.append(anchor)
                        continue
                    }
                    let radius = try integer("radius", 4, 1...12)
                    let scope = a["scope"] as? String ?? "topic"
                    guard ["topic", "all"].contains(scope), let target = anchor["id"] as? String,
                        let topic = anchor["topic"] as? String
                    else { throw invalid }
                    let conditions = scope == "topic" ? "topic=? AND " : ""
                    let parameters =
                        (scope == "topic" ? [String(topic.dropFirst())] : []) + [String(target.dropFirst())]
                    try run(
                        "SELECT \(columns) FROM event WHERE \(conditions)n<? ORDER BY n DESC LIMIT \(radius)",
                        parameters
                    ) { items.append(try event($0)) }
                    items.reverse()
                    items.append(anchor)
                    try run(
                        "SELECT \(columns) FROM event WHERE \(conditions)n>? ORDER BY n LIMIT \(radius)", parameters
                    ) { items.append(try event($0)) }
                }
                var response:Object=["items":items,"unavailable":missing]
                response["next_offset"]=next
                return response
            }
            let summary = method == "timeline_overview"
            guard summary || method == "timeline_search" else { throw invalid }
            let offset = try integer("offset", 0, 0...Int(Int32.max))
            let limit = min(48, try integer("limit", 12, 1...Int.max))
            let position = try integer("text_offset", 0, 0...1_000_000)
            guard position == 0 || (a["id"] != nil && offset == 0) else { throw invalid }
            var terms = [String]()
            var values = [String]()
            if summary && (a["queries"] != nil || a["topics"] != nil || a["sample"] != nil) {throw invalid}
            if let raw=a["queries"] {
                guard let keywords=raw as? [String], !keywords.isEmpty,
                      keywords.allSatisfy({(1...160).contains($0.count) && !$0.utf8.contains(0)}) else{throw invalid}
                // One bound JSON value avoids SQLite expression depth / bind limits.
                // Filter before ordering and sampling, so a match is emitted only once.
                terms.append("EXISTS (SELECT 1 FROM json_each(?) AS word WHERE instr(lower(label),lower(word.value))>0 OR instr(lower(body),lower(word.value))>0)")
                values.append(try DreamHarness.json(keywords))
            }
            if let raw=a["topics"] {
                guard let topics=raw as? [String],!topics.isEmpty else{throw invalid}
                let keys=try topics.map { topic -> Int in
                    guard topic.first=="g",let id=Int(topic.dropFirst()),id>0 else{throw invalid}
                    return id
                }
                terms.append("topic IN (SELECT value FROM json_each(?))")
                values.append(try DreamHarness.json(keys))
            }
            for key in a.keys.sorted() where !["limit", "offset", "text_offset","topics","queries","sample"].contains(key) {
                guard let v = a[key] as? String, v.count <= 160, !v.utf8.contains(0) else { throw invalid }
                switch key {
                case "from", "to", "day":
                    guard v.range(of: #"^\d{4}-\d\d-\d\d$"#, options: .regularExpression) != nil else {
                        throw invalid
                    }
                    terms.append(key == "from" ? "day>=?" : key == "to" ? "day<=?" : "day=?")
                    values.append(v)
                case "source":
                    terms.append("source=?")
                    values.append(v)
                case "topic":
                    guard v.first == "g", let n = Int(v.dropFirst()), n > 0 else { throw invalid }
                    terms.append("topic=?")
                    values.append(String(n))
                case "id" where !summary:
                    let pair = reference(v)
                    terms.append(pair.0)
                    values.append(pair.1)
                case "query":
                    terms.append("(instr(lower(label),lower(?))>0 OR instr(lower(body),lower(?))>0)")
                    values += [v, v]
                case "direction":
                    guard ["mine", "other"].contains(v) else { throw invalid }
                    terms.append(v == "mine" ? "mine=1" : "mine=0")
                case "period":
                    guard ["all", "recent", "earlier"].contains(v) else { throw invalid }
                    if v != "all" { terms.append(v == "recent" ? "recent=1" : "recent=0") }
                case "group_by" where summary: break
                case "order": guard ["newest", "oldest", "volume"].contains(v) else { throw invalid }
                default: throw invalid
                }
            }
            let order = a["order"] as? String
            let suffix = " LIMIT \(limit+1) OFFSET \(offset)"
            if summary {
                let mode = a["group_by"] as? String ?? "month"
                let column: String
                switch mode {
                case "month": column = "substr(day,1,7)"
                case "day", "source": column = mode
                case "people":
                    column = "topic"
                    terms.append("kind='direct'")
                case "conversation": column = "topic"
                default: throw invalid
                }
                let sort =
                    order == "newest"
                    ? "last_n DESC"
                    : order == "volume" || (order == nil && column == "topic") ? "total DESC,last_n DESC" : "first_n"
                let filter = terms.isEmpty ? "" : " WHERE " + terms.joined(separator: " AND ")
                let sql = """
                    SELECT \(column) AS bucket,count(*) AS total,sum(recent),sum(mine=1),sum(mine=0),
                        count(DISTINCT day),min(n) AS first_n,max(n) AS last_n
                    FROM event\(filter) GROUP BY bucket ORDER BY \(sort),bucket\(suffix)
                    """
                try run(sql, values) { s in
                    var obj: Object = [
                        "count": number(s, 1), "recent": number(s, 2), "mine": number(s, 3), "other": number(s, 4),
                        "active_days": number(s, 5), "first_id": "e\(number(s,6))", "last_id": "e\(number(s,7))",
                    ]
                    if column == "topic" {
                        obj["topic"] = "g\(number(s,0))"
                        try run("SELECT source,kind,label,day FROM event WHERE n=?", [String(number(s, 7))]) { row in
                            obj["source"] = string(row, 0)
                            obj["kind"] = string(row, 1)
                            obj["label"] = string(row, 2)
                            obj["last_day"] = string(row, 3)
                        }
                    } else {
                        obj[mode] = string(s, 0)
                    }
                    items.append(obj)
                }
            } else {
                let filter = terms.isEmpty ? "" : " WHERE " + terms.joined(separator: " AND ")
                if a["sample"] as? Bool == true {
                    guard offset==0,position==0 else{throw invalid}
                    var matches=[Int]()
                    try run("SELECT n FROM event\(filter) ORDER BY n",values){matches.append(number($0,0))}
                    let size=min(limit,matches.count)
                    if size>0 {
                        var sample=(0..<size).map{matches[$0*(matches.count-1)/max(1,size-1)]}
                        if order=="newest" {sample.reverse()}
                        for id in sample {
                            try run("SELECT \(columns) FROM event WHERE n=?",[String(id)]){items.append(try event($0))}
                        }
                    }
                    return ["items":items,"matches":matches.count,"sampled":true]
                }
                try run(
                    "SELECT \(columns) FROM event\(filter) ORDER BY n \(order=="newest" ? "DESC":"ASC")\(suffix)",
                    values
                ) {
                    items.append(try event($0, offset: position))
                }
            }
            var reply: Object = ["items": Array(items.prefix(limit))]
            if items.count > limit { reply["next_offset"] = offset + limit }
            return reply
        }
    }
}
