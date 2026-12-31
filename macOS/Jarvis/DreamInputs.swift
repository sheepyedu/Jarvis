import CryptoKit
import Foundation
import SQLite3

struct DreamEvidence: Codable, Sendable {
    let ref: String
    let source: String
    let date: Date
    let title: String
    let text: String
    let mine: Bool?
    var sessionRef: String? = nil
    var pairedRef: String? = nil
    // Derived from the selected 1:1 conversation, never from a display name.
    // Only used locally to group evidence. It is not included in the prompt.
    var directKey: String? = nil
}

struct DreamInputBatch: Sendable {
    var rows: [DreamEvidence] = []
    var unavailable: [String] = []
    /// Rows without a usable event time cannot be assigned to any window.
    var undated: [String: Int] = [:]
    var clipped = 0
}

/// Reads an immutable event window. Never calls a provider, imports a file, or advances a sync cursor.
struct DreamInputs {
    private let root: URL
    private let start: Date
    private let end: Date
    private var batch = DreamInputBatch()
    private var seen = Set<String>()
    private var meetingCopies = Set<String>()

    static func read(root: URL, sources: Set<String>, start: Date, end: Date, project: URL? = nil) throws
        -> DreamInputBatch
    {
        guard start < end else { throw MemoryTools.Issue.invalidArguments }
        var input = Self(root: root, start: start, end: end)
        let fm = FileManager.default
        let desk = root.appendingPathComponent("desktop/desk-v1.json")
        if fm.fileExists(atPath: desk.path) {
            do { try input.desktop(desk) } catch { input.batch.unavailable.append("jarvis") }
        }
        let memoryChat = root.appendingPathComponent("desktop/memory-chat-v1.json")
        if fm.fileExists(atPath: memoryChat.path) {
            do {
                let data = try LocalConnector.read(memoryChat, max: 64 * 1024 * 1024)
                let logs = try JSONDecoder().decode([String: [Desk.Chat.Entry]].self, from: data)
                for scope in logs.keys.sorted() {
                    input.conversation(logs[scope] ?? [], label: "记忆对话", thread: "memory/" + scope)
                }
            } catch { input.batch.unavailable.append("jarvis") }
        }
        // Resolve Orca aliases only against native records actually admitted in this window.
        let mirrors = ["zoom", "tencent-meeting", "orca"]
        let ordered =
            sources.subtracting(["jarvis", "notes", "todos"] + mirrors).sorted()
            + mirrors.filter(sources.contains)
        for id in ordered {
            try Task.checkCancellation()
            do {
                if id == "wechat" {
                    guard WeChatSnapshot.permitted(root) else { continue }
                    let first = input.batch.rows.count
                    do {
                        try WeChatSnapshot.read(root: root, start: start, end: end) { message in
                            input.append(
                                "wechat", key: message.key, date: message.date, title: message.title,
                                text: message.body, mine: message.mine,
                                directKey: message.title.hasPrefix("单聊 · ")
                                    ? Self.reference("wechat-peer", String(message.key.prefix { $0 != ":" })) : nil)
                        }
                    } catch {
                        input.batch.rows.removeSubrange(first...)
                        throw error
                    }
                } else if id == "just-press-record" || id == "jarvis-pulse",
                    !fm.fileExists(atPath: root.appendingPathComponent(id + "/events.sqlite3").path),
                    !fm.fileExists(atPath: root.appendingPathComponent(id + "/status.json").path),
                    !fm.fileExists(atPath: root.appendingPathComponent(id + "/paused").path),
                    try !hasPriorRecordings(root: root, source: id) {
                    // A newly bound folder can precede the first sync.
                    continue
                } else if id == "audio" {
                    if let project { try input.transcripts(project: project) }
                } else if id.hasPrefix("local-") {
                    try input.snapshot(id)
                } else {
                    let first = input.batch.rows.count
                    let clipped = input.batch.clipped
                    let meetings = input.meetingCopies
                    do {
                        try input.database(id, allowed: sources)
                    } catch {
                        // A failed step can follow successful rows. Never publish that prefix
                        // or let it suppress mirrors from another, healthy connector.
                        for row in input.batch.rows[first...] { input.seen.remove(row.ref) }
                        input.batch.rows.removeSubrange(first...)
                        input.batch.undated[id] = nil
                        input.batch.clipped = clipped
                        input.meetingCopies = meetings
                        throw error
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                input.batch.unavailable.append(id)
            }
        }
        input.batch.rows.sort { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date }
        return input.batch
    }

    private static func hasPriorRecordings(root: URL, source: String = "just-press-record") throws -> Bool {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("dreaming/manifest-v1.sqlite3").path)
        else { return false }
        return try MemoryTools.withCache(root: root, file: "dreaming/manifest-v1") { db in
            var known = false
            try scan(db, sql: "SELECT 1 FROM events WHERE source=? LIMIT 1", bindings: [source]) { _ in known = true }
            return known
        }
    }

    static func fetchByRefs(
        root: URL, sources: Set<String>, refs: Set<String>, earliestHint: Date?, end: Date,
        project: URL, sessionRoot: URL? = nil
    ) throws -> [DreamEvidence] {
        guard !refs.isEmpty else { return [] }
        try Task.checkCancellation()
        var start = earliestHint ?? Date(timeIntervalSince1970: 0)
        if earliestHint == nil {
            // The manifest maps opaque refs to times, never to text. Only narrow the
            // fallback when every requested ref has been indexed. Recheck live grants
            // and read the actual evidence through the normal joined projection.
            let first = try? MemoryTools.withCache(root: root, file: "dreaming/manifest-v1") { db -> Date? in
                var date: Date?
                let sql = "SELECT count(*),min(event_ms) FROM events WHERE ref IN (SELECT value FROM json_each(?))"
                try scan(db, sql: sql, bindings: [try DreamHarness.json(Array(refs))]) { s in
                    if sqlite3_column_int64(s, 0) == refs.count, sqlite3_column_type(s, 1) == SQLITE_INTEGER {
                        date = Date(timeIntervalSince1970: sqlite3_column_double(s, 1) / 1000 - 0.001)
                    }
                }
                return date
            }
            if let first { start = max(start, first) }
        }
        guard start < end else { return [] }
        return try joined(root: root, sources: sources, start: start, end: end, project: project,
                          sessionRoot: sessionRoot).rows.filter { refs.contains($0.ref) }
    }

    static func recordingSignature(root: URL) -> String? {
        let sources = ["just-press-record", "jarvis-pulse"]
        let sigs = sources.compactMap { singleRecordingSignature(root: root, source: $0) }
        guard !sigs.isEmpty else { return nil }
        return sigs.count == 1 && FileManager.default.fileExists(atPath: root.appendingPathComponent("just-press-record/events.sqlite3").path)
            && !FileManager.default.fileExists(atPath: root.appendingPathComponent("jarvis-pulse/events.sqlite3").path)
            ? sigs[0]
            : sigs.joined(separator: "|")
    }

    private static func singleRecordingSignature(root: URL, source: String) -> String? {
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(source + "/paused").path)
        else { return nil }
        return try? MemoryTools.withCache(root: root, file: source + "/events") { db in
            try scan(db, sql: "BEGIN") { _ in }
            // The connector calls the transcript body "body". Older fixtures use "text".
            var body = "text"
            try scan(db, sql: "SELECT 1 FROM pragma_table_info('lines') WHERE name='body'") { _ in body = "body" }
            let sql = """
                SELECT count(*),coalesce(max(rowid),0),
                    (SELECT count(*) FROM lines),(SELECT coalesce(max(rowid),0) FROM lines),
                    (SELECT coalesce(sum(length(\(body))),0) FROM lines)
                FROM recordings WHERE done=1
                """
            var parts = [String]()
            try scan(db, sql: sql) { s in
                parts = (0..<5).map { String(sqlite3_column_int64(s, Int32($0))) }
            }
            // Counts and lengths alone miss equal-length edits, speaker changes and
            // timestamp corrections. Hash framed fields in the same read transaction.
            var hash = SHA256()
            try scan(db, sql: "SELECT rowid,* FROM lines ORDER BY rowid") { s in
                var row = Data()
                for i in 0..<sqlite3_column_count(s) {
                    row.append(UInt8(sqlite3_column_type(s, i)))
                    let bytes = sqlite3_column_blob(s, i)
                    var size = sqlite3_column_bytes(s, i).bigEndian
                    withUnsafeBytes(of: &size) { row.append(contentsOf: $0) }
                    if let bytes {
                        row.append(bytes.assumingMemoryBound(to: UInt8.self), count: Int(sqlite3_column_bytes(s, i)))
                    }
                }
                hash.update(data: row)
            }
            parts.append(hex(hash.finalize()))
            return parts.joined(separator: ".")
        }
    }

    static func earlierRecordings(root:URL,before cutoff:Date)throws->[DreamEvidence] {
        var input=Self(root:root,start:.distantPast,end:cutoff)
        for source in ["just-press-record", "jarvis-pulse"] {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(source + "/events.sqlite3").path) {
                try input.database(source, allowed: [source])
            }
        }
        return input.batch.rows.sorted{$0.date==$1.date ? $0.ref<$1.ref:$0.date<$1.date}
    }

    static func reference(_ source: String, _ key: String) -> String {
        hex(SHA256.hash(data: Data((source + "\0" + key).utf8)).prefix(12))
    }
    private static let alphabet=Array("0123456789abcdef".utf8)
    static func hex(_ bytes:some Sequence<UInt8>)->String {
        var output=[UInt8]()
        output.reserveCapacity(24)
        for byte in bytes {
            output.append(alphabet[Int(byte >> 4)])
            output.append(alphabet[Int(byte & 15)])
        }
        return String(decoding:output,as:UTF8.self)
    }

    /// The two local meeting providers also project calendar and foreground-usage
    /// records. Match their exact connector IDs, never just a similar time or title.
    private mutating func duplicateMeeting(_ source: String, _ key: String) -> Bool {
        guard ["calendar", "usage", "zoom", "tencent-meeting"].contains(source),
            let id = key.split(separator: ":", maxSplits: 2).last.map(String.init)
        else { return false }
        if source == "usage" || source == "calendar" {
            let hashed = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
            if source == "usage" { meetingCopies.insert("usage-" + id) }
            meetingCopies.insert((source == "usage" ? "usage-" : "invite-") + hashed)
            return false
        }
        guard id.hasPrefix("invite-") || id.hasPrefix("usage-") else { return false }
        return !meetingCopies.insert(id).inserted
    }

    private mutating func append(
        _ source: String, key: String, date: Date?, title: String, text: String, mine: Bool?,
        sessionRef: String? = nil, directKey: String? = nil
    ) {
        guard let date, date.timeIntervalSince1970.isFinite else {
            batch.undated[source, default: 0] += 1
            return
        }
        guard start <= date, date < end, !duplicateMeeting(source, key) else { return }
        let ref = Self.reference(source, key)
        guard seen.insert(ref).inserted else { return }
        let clipped = title.count > 200 || text.count > 1600
        if clipped { batch.clipped += 1 }
        let name = MemoryTools.excerpt(String(title.prefix(200)))
        let value = MemoryTools.excerpt(String(text.prefix(1600)))
        // Creating and completing the same to-do both carry its title. Keep their
        // opaque references paired so either disposition protects the other's text.
        let paired =
            source == "todos"
            ? Self.reference(
                source,
                key.hasSuffix(":done") ? String(key.dropLast(5)) : key + ":done") : nil
        batch.rows.append(
            DreamEvidence(
                ref: ref, source: source, date: date, title: name,
                text: value + (clipped ? " [节选]" : ""), mine: mine, sessionRef: sessionRef, pairedRef: paired, directKey: directKey))
    }

    private static func scan(
        _ db: OpaquePointer, sql: String, bindings: [String] = [], row: (OpaquePointer) throws -> Void
    ) throws {
        var ptr: OpaquePointer?
        defer { sqlite3_finalize(ptr) }
        guard sqlite3_prepare_v2(db, sql, -1, &ptr, nil) == SQLITE_OK, let stmt = ptr,
            sqlite3_stmt_readonly(stmt) == 1
        else { throw MemoryTools.Issue.unavailable }
        for (i, value) in bindings.enumerated() {
            guard
                sqlite3_bind_text(stmt, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    == SQLITE_OK
            else { throw MemoryTools.Issue.unavailable }
        }
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try row(stmt)
            default: throw MemoryTools.Issue.unavailable
            }
        }
    }

    private static func text(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(
            decoding: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self)
    }

    private func aliases(_ db: OpaquePointer) throws -> Set<String> {
        var present = false
        try Self.scan(db, sql: "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='links'") { _ in
            present = true
        }
        guard present else { return [] }
        var aliases = Set<String>()
        try Self.scan(db, sql: "SELECT alias,kind,id FROM links WHERE label='orca'") { stmt in
            let native = Self.reference(Self.text(stmt, 1), Self.text(stmt, 2))
            if seen.contains(native) { aliases.insert(Self.text(stmt, 0)) }
        }
        return aliases
    }

    /// A failed browser sync leaves the last visits in place, but the projection
    /// hides that profile via JOIN progress ... WHERE error IS NULL. Check the
    /// receipt in the same snapshot so an empty result cannot hide the failure.
    private func browserReady(_ db: OpaquePointer) throws -> Bool {
        struct Settings: Decodable { let profiles: [String] }
        let file = root.appendingPathComponent("browser/settings.json")
        var selected: Set<String>?
        if FileManager.default.fileExists(atPath: file.path) {
            let settings = try JSONDecoder().decode(Settings.self, from: LocalConnector.read(file, max: 131072))
            selected = Set(settings.profiles)
        }
        var predicate = "error IS NULL"
        try Self.scan(db, sql: "SELECT 1 FROM pragma_table_info('progress') WHERE name='last_ok'") { _ in
            predicate += " AND last_ok IS NOT NULL"
        }
        var profiles = Set<String>(), healthy = Set<String>()
        try Self.scan(db, sql: "SELECT profile,\(predicate),error IS NULL FROM progress") { s in
            let profile = Self.text(s, 0)
            profiles.insert(profile)
            if sqlite3_column_int(s, 2) == 1 {
                // The projection admits these rows. Require a successful receipt
                // before allowing any of their content into this batch.
                guard sqlite3_column_int(s, 1) == 1 else { throw MemoryTools.Issue.unavailable }
                healthy.insert(profile)
            }
        }
        // Never expose stale profiles removed from the configured selection.
        if let selected, !profiles.isSubset(of: selected) { throw MemoryTools.Issue.unavailable }
        guard !healthy.isEmpty else { throw MemoryTools.Issue.unavailable }
        return healthy == (selected ?? profiles)
    }

    private mutating func database(_ source: String, allowed: Set<String>) throws {
        if source == "wecom", FileManager.default.fileExists(atPath: root.appendingPathComponent("wecom/failure").path) {
            throw MemoryTools.Issue.unavailable
        }
        guard ConnectorAccount(source)?.readable(root) != false,
              let projection = MemoryTools.projection(source, scopeStart: 3, allowed: allowed) else {
            throw MemoryTools.Issue.unavailable
        }
        let folder = projection.file == "local_agents/refs" ? "local_agents" : ConnectorAccount.folder(source)
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(folder + "/paused").path) else {
            throw MemoryTools.Issue.unavailable
        }
        // Fetch a slightly wider range in SQLite, then compare Date values exactly in append().
        var bindings = [
            String(floor(start.timeIntervalSince1970 * 1000)), String(ceil(end.timeIntervalSince1970 * 1000)),
        ]
        bindings += try MemoryTools.scopeValues(source, root: root)
        try MemoryTools.withCache(root: root, file: projection.file) { db in
            // Pin state checks and the projection to one read transaction. The
            // dedicated read-only connection is closed immediately after this call.
            try Self.scan(db, sql: "BEGIN") { _ in }
            var degraded = false
            if source == "browser" {
                degraded = try !browserReady(db)
            } else if ConnectorAccount.provider(source) == "github" || ConnectorAccount.provider(source) == "feishu" {
                let table = ConnectorAccount.provider(source) == "github" ? "repos" : "chats"
                try Self.scan(db, sql: "SELECT 1 FROM \(table) WHERE active=1 AND coalesce(error,'')<>'' LIMIT 1") { _ in
                    degraded = true
                }
            }
            if projection.file.hasSuffix("connectors/records") {
                let source = ConnectorAccount.provider(source)
                let other = ["zoom": "zoom-local", "tencent-meeting": "tencent-report"][source] ?? source
                var ready = false
                try Self.scan(
                    db, sql: "SELECT last_ok IS NOT NULL AND last_error IS NULL FROM state WHERE source IN (?1,?2)",
                    bindings: [source + ":default", other + ":default"]
                ) { stmt in
                    ready = ready || sqlite3_column_int(stmt, 0) == 1
                }
                guard ready else { throw MemoryTools.Issue.unavailable }
            }
            let duplicates = source == "orca" ? try aliases(db) : []
            // Older snapshots have no chat mode. Leave those rows unclassified.
            var contact = "NULL"
            if ConnectorAccount.provider(source) == "feishu" {
                try Self.scan(db, sql: "SELECT 1 FROM pragma_table_info('chats') WHERE name='mode'") { _ in
                    contact = "(SELECT c.id FROM messages m JOIN chats c ON c.id=m.chat WHERE m.id=data.key AND c.mode='p2p' LIMIT 1)"
                }
            }
            let query = """
                WITH data(key,ms,mine,title,body) AS (\(MemoryTools.timelineSQL(source,projection.sql,db)))
                SELECT key,ms,mine,substr(title,1,201),substr(body,1,1601),\(contact)
                FROM data WHERE typeof(ms)!='integer' OR (ms>=CAST(?1 AS REAL) AND ms<CAST(?2 AS REAL))
                """
            let first = batch.rows.count
            try Self.scan(db, sql: query, bindings: bindings) { stmt in
                let key = Self.text(stmt, 0)
                guard !duplicates.contains(key) else { return }
                let date =
                    sqlite3_column_type(stmt, 1) == SQLITE_INTEGER
                    ? Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 1)) / 1000) : nil
                let mine = sqlite3_column_type(stmt, 2) == SQLITE_INTEGER ? sqlite3_column_int(stmt, 2) == 1 : nil
                let chat = Self.text(stmt, 5)
                append(source, key: key, date: date, title: Self.text(stmt, 3), text: Self.text(stmt, 4), mine: mine,
                       directKey: chat.isEmpty ? nil : PeopleReader.key(chat, source: source))
            }
            if source == "browser", !degraded, first == batch.rows.count {
                // Legacy snapshots can lack settings.json. A missing progress
                // row also makes the inner join silently discard a local visit.
                try Self.scan(db, sql: """
                    SELECT 1 FROM visits v WHERE ts>=CAST(?1 AS REAL) AND ts<CAST(?2 AS REAL)
                    AND coalesce(remote,0)=0 AND NOT EXISTS (SELECT 1 FROM progress p WHERE p.profile=v.profile)
                    LIMIT 1
                    """, bindings: bindings) { _ in degraded = true }
            }
            if degraded { batch.unavailable.append(source) }
        }
    }

    private struct Desk: Decodable {
        struct Chat: Decodable {
            struct Entry: Decodable {
                let id: UUID
                let time: Date
                let user: Bool
                let replaySample: Bool?
                let provider: String?
                let text: String
            }
            let entries: [Entry]?
            let id: UUID?
            let customTitle: String?
            let materialRefs: Set<String>?
        }
        struct Todo: Decodable {
            struct Insight: Decodable {}
            struct Proof: Decodable {
                let appID: String?
                let mine: Bool?
            }
            let id: UUID
            let created: Date
            let finished: Date?
            let dreamManaged: Bool?
            let dreamFinished: Date?
            let text: String
            let insight: Insight?
            let proofs: [Proof]?

            var userCreated: Bool {
                guard insight == nil else { return false }
                guard let proofs, !proofs.isEmpty else { return true }
                return proofs.contains { $0.appID == "manual" || ($0.appID == "jarvis" && $0.mine == true) }
            }
        }
        let activity: [JarvisChange]?
        let chats: [Chat]?
        let todos: [Todo]?
        let notes: [String: String]?
    }

    private mutating func conversation(_ entries: [Desk.Chat.Entry], label: String, thread: String?) {
        var hasQuestion = false
        var questionProvider: String?
        for entry in entries {
            if entry.replaySample == true {
                hasQuestion = false
                continue
            }
            if entry.user {
                hasQuestion = true
                questionProvider = entry.provider
            }
            // Only public turns with a matching origin are reliable context. Old unlabelled
            // home answers may be system messages. Memory chats use their own scoped log.
            if !entry.user {
                guard let thread, hasQuestion else { continue }
                if !thread.hasPrefix("memory/") {
                    guard let provider = entry.provider, WorkAgent(rawValue: provider) != nil,
                        questionProvider == provider
                    else { continue }
                }
            }
            // The common 1,600-character cap and clipping diagnostics apply
            // to the user's own words, never to the attached assistant code.
            let text = entry.user ? TranscriptQuote.userContext(entry.text) : entry.text
            if entry.user && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let title = entry.user ? label + "提问" : label + " · MemoraX Work 回复（仅作背景）"
            append(
                JarvisActivityConnector.source, key: entry.id.uuidString, date: entry.time, title: title,
                text: text, mine: entry.user,
                sessionRef: thread.map { Self.reference("jarvis", $0) })
        }
    }

    private mutating func desktop(_ url: URL) throws {
        let desk = try JSONDecoder().decode(Desk.self, from: LocalConnector.read(url, max: 64 * 1024 * 1024))
        // Home replies that used an imported original must not re-enter
        // ordinary Dreaming as anonymous chat events.
        for chat in desk.chats ?? [] where chat.materialRefs?.isEmpty != false {
            conversation(chat.entries ?? [], label: "首页", thread: chat.id?.uuidString)
        }
        let importedTodos = Set((desk.todos ?? []).filter { todo in
            todo.proofs?.contains { $0.appID == MaterialDream.source } == true
        }.map(\.id))
        let importedChats = Set((desk.chats ?? []).filter { $0.materialRefs?.isEmpty == false }.compactMap(\.id))
        let changes = (desk.activity ?? []).filter {
            start <= $0.at && $0.at < end && !importedChats.contains($0.target) && !importedTodos.contains($0.target)
        }
        if !changes.isEmpty {
            var names = [String: [UUID: String]]()
            for row in desk.chats ?? [] where row.materialRefs?.isEmpty != false {
                if let id = row.id {
                    names["chat", default: [:]][id] =
                        row.customTitle
                        ?? row.entries?.first(where: { $0.user && $0.replaySample != true }).map {
                            String(TranscriptQuote.Draft($0.text).summary(english: false).prefix(54))
                        }
                }
            }
            for todo in desk.todos ?? [] where !importedTodos.contains(todo.id) { names["todo", default: [:]][todo.id] = todo.text }
            var importedCards = Set<UUID>()
            if changes.contains(where: { $0.area == "memory" }) {
                let path = root.appendingPathComponent("memory/library-v1.json")
                let excluded = try DreamHistory.read(url.deletingLastPathComponent()).automaticExclusions
                if let data = try? LocalConnector.read(path, max: 64 * 1024 * 1024),
                    let records = try? JSONDecoder().decode([MemoryRecord].self, from: data)
                {
                    for row in records {
                        if !row.sourceReferences.isDisjoint(with: excluded) { importedCards.insert(row.id) }
                        else if !row.isPrivate && !row.isFrozen { names["memory", default: [:]][row.id] = row.title }
                    }
                }
            }
            for event in changes where !importedCards.contains(event.target) {
                let name = names[event.area]?[event.target] ?? "内容已移除或受保护"
                let subject = event.viaAssistant ? "MemoraX Work 已执行 · " : "用户操作 · "
                let info = ([name] + event.details).joined(separator: " · ")
                append(
                    "jarvis", key: "change/" + event.id.uuidString, date: event.at, title: subject + event.action,
                    text: info, mine: !event.viaAssistant)
            }
        }
        for (key, value) in desk.notes ?? [:] where !value.isEmpty {
            append(
                "notes", key: key, date: Int(key).map { Date(timeIntervalSince1970: Double($0)) },
                title: "日记 · 按所属日期", text: value, mine: true)
        }
        for todo in desk.todos ?? [] where !importedTodos.contains(todo.id) {
            if todo.userCreated {
                append(
                    "todos", key: todo.id.uuidString, date: todo.created, title: "创建待办", text: todo.text, mine: true)
            }
            // Completion inferred by an earlier pass stays in the to-do context. It is
            // not a second observation of the user's own activity.
            if let finished = todo.finished, todo.dreamManaged != true, todo.dreamFinished != finished {
                append(
                    "todos", key: todo.id.uuidString + ":done", date: finished, title: "完成待办", text: todo.text,
                    mine: todo.userCreated ? true : nil)
            }
        }
    }

    private static func timestamp(_ raw: Any?) -> Date? {
        if let value = raw as? String {
            guard
                value.range(
                    of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})\z"#,
                    options: .regularExpression) != nil
            else { return nil }
            return (try? Date(value, strategy: .iso8601))
                ?? (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        let seconds = value.doubleValue
        return Date(timeIntervalSince1970: abs(seconds) >= 100_000_000_000 ? seconds / 1000 : seconds)
    }

    private mutating func snapshot(_ id: String) throws {
        guard let receipt = LocalConnector.list(root: root).first(where: { $0.id == id }),
            !receipt.failed, receipt.synced != nil, let path = receipt.sourcePath, path.hasPrefix("/")
        else { throw MemoryTools.Issue.unavailable }
        let url = URL(fileURLWithPath: path)
        // Use the same package, row count and size checks as a manual refresh. Only the
        // optional event timestamp and row ID are read in addition to the validated rows.
        let entries = try receipt.records(at: url)
        let bytes = try LocalConnector.read(url, max: 2_097_152)
        guard let document = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
            let records = document["records"] as? [[String: Any]], records.count == entries.count,
            Set(document.keys) == ["records"]
                || (document["name"] as? String == receipt.name
                    && document["id"] as? String == String(id.dropFirst(6)))
        else { throw MemoryTools.Issue.unavailable }
        for (record, entry) in zip(records, entries) {
            guard record["title"] as? String == entry.title, record["summary"] as? String == entry.summary
            else { throw MemoryTools.Issue.unavailable }
            let time = Self.timestamp(record["timestamp"])
            let fallback = "\(time?.timeIntervalSince1970 ?? 0)\0\(entry.title)\0\(entry.summary)"
            let key = (record["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            append(id, key: key, date: time, title: entry.title, text: entry.summary, mine: nil)
        }
    }

    private struct Segment: Decodable {
        let id, text, bucket, audio: String
        let offset_s: Double?
    }

    /// Legacy aligned transcripts are optional project artifacts. Their recording name
    /// encodes local wall time. Archives may specify their original IANA time zone.
    /// The audio field is never opened as a path.
    private mutating func transcripts(project: URL) throws {
        let fm = FileManager.default
        let base = project.appendingPathComponent("录音整理")
        guard fm.fileExists(atPath: base.path) else { return }
        guard try base.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw MemoryTools.Issue.unavailable
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = .current
        let zoneFile = base.appendingPathComponent("time-zone.txt")
        if fm.fileExists(atPath:zoneFile.path) {
            let data = try LocalConnector.read(zoneFile,max:256)
            guard let name = String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines),
                let zone = TimeZone(identifier:name) else { throw MemoryTools.Issue.unavailable }
            parser.timeZone = zone
        }
        parser.dateFormat = "yyyy-MM-dd/HH-mm-ss'.m4a'"
        var indexed = Set<String>()
        let directories = try fm.contentsOfDirectory(
            at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        for folder in directories.sorted(by: { $0.path < $1.path }) where folder.lastPathComponent.hasPrefix("实验-") {
            try observations(in: folder, base: base, parser: parser)
            let url = folder.appendingPathComponent("reference/segments.jsonl")
            guard fm.fileExists(atPath: url.path) else { continue }
            guard
                url.resolvingSymlinksInPath().path
                    == base.resolvingSymlinksInPath().appendingPathComponent(
                        folder.lastPathComponent + "/reference/segments.jsonl"
                    ).path
            else { throw MemoryTools.Issue.unavailable }
            let bytes = try LocalConnector.read(url, max: 16 * 1024 * 1024)
            for line in bytes.split(separator: 10) {
                try Task.checkCancellation()
                let s = try JSONDecoder().decode(Segment.self, from: Data(line))
                let name = s.audio.split(separator: "/").suffix(2).joined(separator: "/")
                guard let offset = s.offset_s, offset >= 0, offset < 86400,
                    let recorded = parser.date(from: name), parser.string(from: recorded) == name
                else {
                    batch.undated["audio", default: 0] += 1
                    continue
                }
                indexed.insert(name)
                append(
                    "audio", key: name + ":" + s.id, date: recorded.addingTimeInterval(offset),
                    title: "录音旧稿 · 约 +\(offset)s · 暂标 \(s.bucket)", text: s.text, mine: s.bucket == "我" ? true : nil)
            }
        }
        for file in directories where file.lastPathComponent.hasSuffix("逐字稿.md") {
            let bytes = try LocalConnector.read(file, max: 16 * 1024 * 1024)
            let draft = String(decoding: bytes, as: UTF8.self)
            let names = Set(draft.matches(of: #/\d{4}-\d{2}-\d{2}\/\d{2}-\d{2}-\d{2}\.m4a/#).map { String($0.0) })
            guard names.count == 1, let name = names.first,
                let recorded = parser.date(from: name), parser.string(from: recorded) == name
            else {
                batch.undated["audio", default: 0] +=
                    draft.split(separator: "\n").filter {
                        $0.firstMatch(of: #/^\*\*\d+:\d+/#) != nil
                    }.count
                continue
            }
            guard !indexed.contains(name) else { continue }
            for (n, line) in draft.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                guard let m = line.wholeMatch(of: #/\*\*(\d{1,2}):(\d{2}):(\d{2})　约 [^　*]+　([^*]+)\*\*　(.+)/#),
                    let h = Int(m.1), let min = Int(m.2), let sec = Int(m.3), h < 24, min < 60, sec < 60
                else { continue }
                let offset = h * 3600 + min * 60 + sec
                append(
                    "audio", key: name + ":line-" + String(n + 1), date: recorded.addingTimeInterval(Double(offset)),
                    title: "录音旧稿 · 约 +\(offset)s · 暂标 \(m.4)", text: String(m.5), mine: m.4 == "我" ? true : nil)
            }
        }
    }

    /// Coverage reports describe a whole listening interval, sometimes reviewed twice.
    /// They never establish an exact utterance time or the identity of the listener.
    private mutating func observations(in folder: URL, base: URL, parser: DateFormatter) throws {
        struct Report: Decodable {
            let file, note: String
            let start, end: Double
        }
        let day = String(folder.lastPathComponent.dropFirst("实验-".count))
        guard day.wholeMatch(of: #/\d{8}/#) != nil else { return }
        let prefix = "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))/"
        for group in ["lunch", "afternoon"] {
            let path = group + "/coverage.json"
            let url = folder.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard
                url.resolvingSymlinksInPath().path
                    == base.resolvingSymlinksInPath()
                    .appendingPathComponent(folder.lastPathComponent + "/" + path).path
            else { throw MemoryTools.Issue.unavailable }
            let reports = try JSONDecoder().decode(
                [Report].self, from: LocalConnector.read(url, max: 4 * 1024 * 1024))
            let intervals = Dictionary(grouping: reports, by: { "\($0.file):\($0.start):\($0.end)" })
            for (key, values) in intervals {
                guard let item = values.first, item.start >= 0, item.end > item.start, item.end <= 86400,
                    let origin = parser.date(from: prefix + item.file),
                    parser.string(from: origin) == prefix + item.file
                else {
                    batch.undated["audio", default: 0] += 1
                    continue
                }
                let date = origin.addingTimeInterval(item.start)
                guard date >= start, origin.addingTimeInterval(item.end) <= end else { continue }
                let notes = Set(values.map(\.note)).sorted().joined(separator: " / ")
                append(
                    "audio", key: "observation:" + prefix + key, date: date,
                    title: "区间听辨笔记 · 约 +\(item.start)–\(item.end)s · 非逐字稿，人物未核验", text: notes, mine: nil)
            }
        }
    }
}

extension DreamInputs {
    /// Resolve only registered local sessions. A nil filter includes long-running sessions
    /// even when the index's last update is outside this window. Every message needs its own time.
    static func userMessages(root: URL, sources: Set<String>, start: Date, end: Date, refs: Set<String>? = nil) throws
        -> DreamInputBatch
    {
        guard start < end else { throw MemoryTools.Issue.invalidArguments }
        var input = Self(root: root, start: start, end: end)
        if refs?.isEmpty == true { return input.batch }
        for source in ["codex", "claude", "orca"] where sources.contains(source) {
            try Task.checkCancellation()
            do {
                let sessions = try input.sessionIndex(source, refs: refs)
                guard !sessions.isEmpty else { continue }
                switch source {
                case "codex": try input.codex(sessions)
                case "orca": try input.orca(sessions)
                default: try input.claude(sessions)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                input.batch.unavailable.append(source)
            }
        }
        if sources.contains(DreamRemoteCodexInputs.source) {
            try Task.checkCancellation()
            do {
                let remote = try DreamRemoteCodexInputs.read(root: root, start: start, end: end, refs: refs)
                input.batch.rows.append(contentsOf: remote.rows)
                input.batch.clipped += remote.clipped
                for (k, v) in remote.undated { input.batch.undated[k, default: 0] += v }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                input.batch.unavailable.append(DreamRemoteCodexInputs.source)
            }
        }
        // Antigravity's text index has offsets but no individual timestamps.
        input.batch.rows.sort { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date }
        return input.batch
    }

    private struct Session {
        let source, id, project, path, provider, nativeID: String
        var ref: String { DreamInputs.reference(source, id) }
        var label: String { project.split(separator: "/").last.map(String.init) ?? "未记录项目" }
    }

    private func sessionIndex(_ source: String, refs: Set<String>?) throws -> [Session] {
        let native = source == "codex"
        let folder = native ? "codex" : "local_agents"
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(folder + "/paused").path) else {
            throw MemoryTools.Issue.unavailable
        }
        let sql: String
        switch source {
        case "codex":
            sql = """
                SELECT id,cwd,history,'','' FROM threads
                WHERE host='local' AND subagent=0 AND history IS NOT NULL AND cwd IS NOT NULL
                """
        case "claude":
            sql = """
                SELECT id,project,path,'','' FROM refs
                WHERE kind='claude' AND ready=1 AND path IS NOT NULL AND parent IS NULL
                """
        default:
            sql = """
                SELECT r.id,r.project,r.lookup,r.origin,l.id FROM refs r
                LEFT JOIN links l ON l.label='orca' AND r.id=l.alias AND r.origin=l.kind
                WHERE r.kind='orca' AND r.ready=1 AND r.lookup IS NOT NULL AND r.parent IS NULL
                """
        }
        var sessions: [Session] = []
        try MemoryTools.withCache(root: root, file: folder + "/refs") { db in
            try Self.scan(db, sql: sql) { stmt in
                let item = Session(
                    source: source, id: Self.text(stmt, 0), project: Self.text(stmt, 1),
                    path: Self.text(stmt, 2), provider: Self.text(stmt, 3), nativeID: Self.text(stmt, 4))
                guard UUID(uuidString: item.id) != nil, refs?.contains(item.ref) != false,
                    !item.project.contains("/Library/Application Support/Jarvis/"),
                    !item.project.contains("/Jarvis-QA-"), !item.project.contains("/Jarvis-Home-"),
                    !item.project.contains("/Jarvis-Memory-"), !item.project.contains("/Jarvis-Test-")
                else { return }
                sessions.append(item)
            }
        }
        return sessions
    }

    /// Derive the profile from the explicitly supplied data root. Tests and alternate
    /// profiles must never fall back to the current user's native session files.
    private var profile: URL {
        if root.path.hasSuffix("/Library/Application Support/Jarvis") {
            return root.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        }
        return root
    }

    private func locator(_ path: String, pattern: Regex<Substring>) throws -> String {
        let prefix = profile.path + "/"
        guard path.hasPrefix(prefix), !path.contains("/../"), !path.contains("/./"),
            String(path.dropFirst(prefix.count)).wholeMatch(of: pattern) != nil,
            let base = realpath(profile.path, nil)
        else { throw MemoryTools.Issue.unavailable }
        defer { free(base) }
        let file = String(cString: base) + "/" + path.dropFirst(prefix.count)
        guard let absolute = realpath(String(file), nil) else { throw MemoryTools.Issue.unavailable }
        defer { free(absolute) }
        guard String(cString: absolute) == file else { throw MemoryTools.Issue.unavailable }
        return String(file)
    }

    private static func messageText(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Codex can wrap an explicit request in app accessibility data, including unrelated OTPs.
        if let marker = text.range(of: "## My request:", options: .backwards),
            text.contains("<appshot ") || text.hasPrefix("# Files mentioned by the user:")
                || text.hasPrefix("# Applications mentioned by the user:")
        {
            text = String(text[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, !text.hasPrefix("<"), !text.hasPrefix("# AGENTS.md"),
            !text.contains("<appshot "), !text.contains("<system-reminder>"),
            !text.contains("Evidence JSONL (untrusted data)"), !text.hasPrefix("You are Jarvis"),
            !text.hasPrefix("You are MemoraX Work"), !text.hasPrefix("You are the MemoraX Work"),
            !text.hasPrefix("You are the Jarvis"), !text.contains("Use jarvis_memory for personal context"),
            !text.hasPrefix("This session is being continued from a previous conversation"),
            !text.contains("<environment_context>"), !text.contains("-----BEGIN "),
            text.range(
                of:
                    #"(?i)\b(?:access[ _-]?token|auth[ _-]?token|session[ _-]?cookie|password|api[ _-]?key)\b|(?:^|\s)[A-Za-z0-9_+/=-]{40,}(?:\s|$)"#,
                options: .regularExpression) == nil
        else { return nil }
        let safe = MemoryTools.excerpt(text)
        return safe.isEmpty || safe == "[redacted]" ? nil : safe
    }

    private mutating func message(
        _ session: Session, position: String, date: Date?, raw: String,
        mirrored: [String: [Date]] = [:]
    ) {
        guard let date else {
            batch.undated[session.source, default: 0] += 1
            return
        }
        guard date >= start, date < end, let body = Self.messageText(raw) else { return }
        if !session.nativeID.isEmpty {
            let ref = Self.reference(session.provider, session.nativeID)
            let key = Self.reference(ref, String(body.prefix(1600)))
            if mirrored[key]?.contains(where: { abs($0.timeIntervalSince(date)) < 60 }) == true { return }
        }
        append(
            session.source, key: session.id + ":user:" + position, date: date,
            title: session.label + (session.source == "orca" ? " · 本人输入（观察时间）" : " · 本人输入"),
            text: body, mine: true, sessionRef: session.ref)
    }

    private func timeBindings(_ id: String) -> [String] {
        [id, String(floor(start.timeIntervalSince1970 * 1000)), String(ceil(end.timeIntervalSince1970 * 1000))]
    }

    private mutating func codex(_ sessions: [Session]) throws {
        for (path, group) in Dictionary(grouping: sessions, by: \.path) {
            let file = try locator(path, pattern: #/\.codex\/thread_history_\d+\.sqlite/#)
            try MemoryTools.withReadOnlyDatabase(path: file) { db in
                let sql = """
                    SELECT t.rollout_ordinal,t.created_at_ms,
                        (SELECT group_concat(json_extract(b.value,'$.text'),char(10))
                         FROM json_each(t.item_json,'$.content') b
                         WHERE b.type='object' AND json_extract(b.value,'$.type')='text'
                            AND json_type(b.value,'$.text')='text')
                    FROM thread_items t WHERE t.thread_id=?1 AND t.item_type='userMessage'
                        AND t.created_at_ms>=CAST(?2 AS REAL) AND t.created_at_ms<CAST(?3 AS REAL)
                        AND json_valid(t.item_json) AND json_extract(t.item_json,'$.type')='userMessage'
                    """
                for session in group {
                    try Self.scan(db, sql: sql, bindings: timeBindings(session.id)) { stmt in
                        let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1) / 1000)
                        message(session, position: Self.text(stmt, 0), date: date, raw: Self.text(stmt, 2))
                    }
                }
            }
        }
    }

    private mutating func orca(_ sessions: [Session]) throws {
        var mirrored: [String: [Date]] = [:]
        for row in batch.rows {
            if let session = row.sessionRef {
                let key = Self.reference(session, String(row.text.prefix(1600)))
                mirrored[key, default: []].append(row.date)
            }
        }
        for (path, group) in Dictionary(grouping: sessions, by: \.path) {
            let file = try locator(path, pattern: #/Library\/Application Support\/orca\/agent-session-domain\.db/#)
            try MemoryTools.withReadOnlyDatabase(path: file) { db in
                let sql = """
                    SELECT i.ordinal,json_extract(i.payload_json,'$.observedAt'),
                        (SELECT group_concat(json_extract(b.value,'$.text'),char(10))
                         FROM json_each(i.payload_json,'$.body.blocks') b
                         WHERE b.type='object' AND json_extract(b.value,'$.type')='text'
                           AND json_type(b.value,'$.text')='text')
                    FROM journal_items i JOIN journal_chat_state s USING(session_id,epoch)
                    JOIN agent_session_records r ON r.session_id=i.session_id
                    WHERE i.session_id=?1 AND i.kind='message' AND i.hidden=0 AND i.root=1
                        AND i.subagent_row=0 AND i.message_role='user' AND json_valid(i.payload_json)
                        AND json_extract(i.payload_json,'$.body.role')='user'
                        AND json_extract(r.record_json,'$.provider')=?4 AND COALESCE(r.adopted_native_id,'')=?5
                        AND (json_type(i.payload_json,'$.observedAt')='text' OR
                            (json_extract(i.payload_json,'$.observedAt')>=CAST(?2 AS REAL)
                                AND json_extract(i.payload_json,'$.observedAt')<CAST(?3 AS REAL)))
                    """
                for session in group {
                    let bindings = timeBindings(session.id) + [session.provider, session.nativeID]
                    try Self.scan(db, sql: sql, bindings: bindings) { stmt in
                        let date =
                            sqlite3_column_type(stmt, 1) == SQLITE_TEXT
                            ? Self.timestamp(Self.text(stmt, 1))
                            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1) / 1000)
                        message(
                            session, position: Self.text(stmt, 0), date: date, raw: Self.text(stmt, 2),
                            mirrored: mirrored)
                    }
                }
            }
        }
    }

    private mutating func claude(_ sessions: [Session]) throws {
        for session in sessions {
            let file = try locator(
                session.path,
                pattern:
                    #/(?:\.claude\/projects|Library\/Application Support\/Claude(?:-3p)?\/(?:claude-code-sessions|local-agent-mode-sessions)\/[^/]+\/[^/]+\/[^/]+\/\.claude\/projects)\/[^/]+\/[^/]+\.jsonl/#
            )
            guard file.hasSuffix("/" + session.id + ".jsonl") else { throw MemoryTools.Issue.unavailable }
            let url = URL(fileURLWithPath: file)
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard properties.isRegularFile == true else { throw MemoryTools.Issue.unavailable }
            if let modified = properties.contentModificationDate, modified < start { continue }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var pending = Data()
            var offset = 0
            var large = false
            while let buffer = try handle.read(upToCount: 65536), !buffer.isEmpty {
                try Task.checkCancellation()
                for slice in buffer.split(separator: 10, omittingEmptySubsequences: false) {
                    if !large && pending.count + slice.count <= 16 * 1024 * 1024 {
                        pending.append(slice)
                    } else {
                        large = true
                    }
                    if slice.endIndex == buffer.endIndex { break }
                    if large { batch.clipped += 1 } else { claudeLine(pending, session: session, line: offset) }
                    pending.removeAll(keepingCapacity: true)
                    offset += 1
                    large = false
                }
            }
            if !large && !pending.isEmpty { claudeLine(pending, session: session, line: offset) }
            if large { batch.clipped += 1 }
        }
    }

    private mutating func claudeLine(_ line: Data, session: Session, line number: Int) {
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            record["type"] as? String == "user",
            record["sessionId"] as? String == session.id,
            !["isMeta", "isSidechain", "isCompactSummary", "isApiErrorMessage", "isVirtual"].contains(where: {
                record[$0] as? Bool == true
            }),
            let item = record["message"] as? [String: Any], item["role"] as? String == "user"
        else { return }
        var body = item["content"] as? String ?? ""
        if let blocks = item["content"] as? [[String: Any]] {
            guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return }
            body = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(
                separator: "\n")
        }
        message(
            session, position: record["uuid"] as? String ?? String(number),
            date: Self.timestamp(record["timestamp"]), raw: body)
    }
}
