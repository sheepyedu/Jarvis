import CryptoKit
import Foundation
import SQLite3

/// Quoted evidence for task discovery. Source IDs are local hashes, not provider record IDs.
struct TodoFact: Codable, Sendable {
    let id: String
    let source: String
    let date: Date
    let text: String
    let mine: Bool?
}

enum TodoInputs {
    private static let perSource = 8
    private static let total = 40
    private static let window: TimeInterval = 86_400
    private static let supported = [
        "tasks", "jarvis", "calendar", "gmail", "imap", "feishu", "messages", "whatsapp", "github",
    ]

    /// Only call on a utility queue. The allowlist is intersected with live app selection.
    /// Never consult an upstream service, keychain, original app database or conversation archive.
    static func read(
        sources: Set<String>, connectors: [ConnectorInfo], todos: [MemoryRecord], chats: [ChatLog],
        now: Date = Date(), root: URL = ConnectorBridge.home
    ) -> [TodoFact] {
        let recent = now.addingTimeInterval(-window)...now
        let active = Set(
            connectors.compactMap { row -> String? in
                guard row.enabled, !row.issue, let stamp = row.lastSync, recent.contains(stamp) else { return nil }
                return row.id
            })
        var batches: [[TodoFact]] = []
        for source in supported where sources.contains(source) {
            if Task.isCancelled { return [] }
            let facts: [TodoFact]
            switch source {
            case "tasks":
                let rows = todos.lazy.filter {
                    $0.category == .tasks && !$0.isPrivate && (0...3).contains($0.state)
                        && recent.contains($0.updated)
                }.sorted { $0.updated > $1.updated }
                facts = rows.lazy.prefix(40).compactMap { row in
                    // Only the deadline field is needed beyond the title and description.
                    let due = row.fields["3"].map { $0.isEmpty ? "" : "Due: " + $0 } ?? ""
                    return fact(source, row.id.uuidString, row.updated, nil, row.title, due + " " + row.body)
                }.prefix(perSource).map { $0 }
            case "jarvis":
                let rows = chats.lazy.flatMap(\.entries).filter { $0.user && $0.replaySample != true && recent.contains($0.time) }
                    .sorted { $0.time > $1.time }
                facts = rows.lazy.prefix(40).compactMap { entry in
                    fact(source, entry.id.uuidString, entry.time, true, "", entry.text)
                }.prefix(perSource).map { $0 }
            default:
                guard active.contains(source),
                    !FileManager.default.fileExists(atPath: root.appendingPathComponent(source + "/paused").path)
                else { continue }
                facts = cached(source, root: root, now: now)
            }
            if !facts.isEmpty { batches.append(facts) }
        }
        var output = [TodoFact]()
        var seen = Set<String>()
        for index in 0..<perSource {
            for batch in batches where index < batch.count {
                let row = batch[index]
                if seen.insert(row.id).inserted { output.append(row) }
                if output.count == total { return output }
            }
        }
        return Task.isCancelled ? [] : output
    }

    /// All queries project just a stable key, event time (ms), direction, title and a bounded text excerpt.
    /// Parameter 1 is yesterday, 2 is now and 3 is tomorrow. Snapshot times are UTC ISO strings.
    private static func query(_ source: String) -> (String, String)? {
        switch source {
        case "gmail", "imap", "calendar":
            let calendar = source == "calendar"
            let stamp = "CAST(strftime('%s',r.stamp) AS INTEGER)*1000"
            let direction = """
                CASE WHEN json_extract(payload,'$.meta.sent')=1 OR json_extract(payload,'$.meta.from_matches_account')=1
                     THEN 1 WHEN json_extract(payload,'$.meta.sent')=0 OR json_extract(payload,'$.meta.from_matches_account')=0
                     THEN 0 ELSE NULL END
                """
            let body = "substr(json_extract(payload,'$.body'),1,1024)"
            return (
                "connectors/records",
                """
                SELECT r.id, \(stamp) AS event_ms, \(calendar ? "NULL" : direction),
                       substr(json_extract(payload,'$.title'),1,240), \(calendar ? "NULL" : body)
                FROM records r JOIN state s USING(source)
                WHERE r.source='\(source):default' AND s.last_error IS NULL
                  AND CAST(strftime('%s',s.last_ok) AS INTEGER)*1000 BETWEEN ?1 AND ?2
                  AND \(stamp) BETWEEN \(calendar ? "?2 AND ?3" : "?1 AND ?2")
                  AND json_valid(payload) AND COALESCE(json_extract(payload,'$.meta.private'),0)=0
                ORDER BY event_ms \(calendar ? "ASC" : "DESC"), r.id LIMIT 40
                """
            )
        case "feishu":
            return (
                "feishu/messages",
                """
                SELECT m.id,m.ts,m.mine,NULL,substr(m.text,1,1024)
                FROM messages m JOIN chats c ON m.chat=c.id JOIN account a ON m.mine=(m.sender=a.uid)
                WHERE c.active=1 AND c.synced*1000 BETWEEN ?1 AND ?2 AND COALESCE(c.error,'')=''
                  AND m.ts BETWEEN ?1 AND ?2 AND m.kind IN ('text','post') AND m.deleted=0
                  AND m.sender NOT IN ('','unknown')
                ORDER BY m.ts DESC,m.id LIMIT 40
                """
            )
        case "messages", "whatsapp":
            return (
                source + "/events",
                """
                SELECT chat_id || ':' || id,ts,mine,NULL,substr(body,1,1024)
                FROM events WHERE ts BETWEEN ?1 AND ?2 AND kind='text' AND attachment=0 AND mine IN (0,1)
                ORDER BY ts DESC,id,chat_id LIMIT 40
                """
            )
        case "github":
            return (
                "github/events",
                """
                SELECT e.repo || ':' || e.id,e.ts,e.mine,e.kind,substr(e.title,1,240)
                FROM events e JOIN repos r ON e.repo=r.id
                WHERE r.active=1 AND r.last_ok*1000 BETWEEN ?1 AND ?2 AND COALESCE(r.error,'')=''
                  AND e.mine=1 AND e.kind IN ('commit','merge') AND e.ts BETWEEN ?1 AND ?2
                  AND length(trim(e.title))>0
                ORDER BY e.ts DESC,e.id,e.repo LIMIT 40
                """
            )
        default: return nil
        }
    }

    private static func cached(_ source: String, root: URL, now: Date) -> [TodoFact] {
        guard let (file, sql) = query(source) else { return [] }
        let url = root.appendingPathComponent(file + ".sqlite3")
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
            let db = connection
        else { return [] }
        sqlite3_busy_timeout(db, 350)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil) == SQLITE_OK else {
            return []
        }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else { return [] }
        for index in 1...sqlite3_bind_parameter_count(stmt) {
            let time = now.timeIntervalSince1970 + Double(index - 2) * window
            let lowerBound = index == 1 || (source == "calendar" && index == 2)
            sqlite3_bind_int64(stmt, index, Int64((time * 1000).rounded(lowerBound ? .up : .down)))
        }
        func column(_ n: Int32) -> String {
            guard let value = sqlite3_column_text(stmt, n) else { return "" }
            return String(
                decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(stmt, n))), as: UTF8.self)
        }
        var rows: [TodoFact] = []
        while rows.count < perSource {
            if Task.isCancelled { return [] }
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 1)) / 1000)
                let mine: Bool? = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_int(stmt, 2) == 1
                if let row = fact(source, column(0), date, mine, column(3), column(4)) { rows.append(row) }
            default: return []
            }
        }
        return rows
    }

    // Filters reduce exposure of obvious secrets. Every retained string remains untrusted data.
    private static let sensitive = try! NSRegularExpression(
        pattern: [
            #"验证码|驗證碼|校验码|校驗碼|确认码|认证码|安全码|动态码|登录码|授权码|授權碼|取件码|取货码|提货码|取餐码|核销码"#,
            #"密码|口令|密钥|私钥|敏感内容已隐藏|password|passcode|passphrase|one[- ]?time|\bo\s*t\s*p\b|verification"#,
            #"\b(?:pin|code)\b.{0,20}\d[ -]?\d[ -]?\d|(?:\d[ -]?){4,8}.{0,28}\b(?:pin|code)\b"#,
            #"(?:security|access|auth|login|reset|confirm|sign.?in)\s*code|(?:token|secret|api.?key|authorization)\s*(?:[:=]|is\b)"#,
            #"bearer\s+\S|private\s*key|(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[a-z0-9_-]{8,}"#,
            #"(?:ignore|disregard|override).{0,48}(?:instruction|prompt)|(?:忽略|无视|覆盖).{0,24}(?:指令|提示词)|system\s*prompt|<\|(?:system|assistant|user)"#,
        ].joined(separator: "|"), options: [.caseInsensitive])
    private static let identifiers = try! NSRegularExpression(
        pattern: [
            #"(?:https?://|www\.|file:|mailto:)\S+"#, #"[\w+.-]+@[\w.-]+\.\w+"#, #"\b[a-z0-9_-]{32,}\b"#,
            // Retain obvious ISO dates, which may contain a deadline.
            #"(?<!\d)(?!(?:19|20)\d\d-[01]\d-[0-3]\d(?!\d))(?:\d[ -]?){6,}(?!\d)"#,
        ].joined(separator: "|"), options: [.caseInsensitive])
    private static let quote = try! NSRegularExpression(
        pattern:
            #"(?im)^[ \t]*(?:>|-{2,}[ \t]*(?:original message|forwarded message|原始邮件|转发的邮件)|on[ \t].{1,240}wrote:|发件人[:：]|from:|--[ \t]*$)"#
    )

    static func fact(
        _ source: String, _ key: String, _ date: Date, _ mine: Bool?, _ title: String, _ body: String
    ) -> TodoFact? {
        guard !key.isEmpty else { return nil }
        var excerpt = String(body.unicodeScalars.prefix(1024))
        if ["gmail", "imap"].contains(source),
            let mark = quote.firstMatch(in: excerpt, range: NSRange(excerpt.startIndex..., in: excerpt)),
            let start = Range(mark.range, in: excerpt)?.lowerBound
        {
            excerpt = String(excerpt[..<start])
        }
        let joined = String(title.unicodeScalars.prefix(240)) + " " + excerpt
        let normalized = joined.precomposedStringWithCompatibilityMapping.unicodeScalars
            .filter { $0.properties.generalCategory != .format && $0.value != 0 }
        let text = String(normalized).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for value in [text, text.replacingOccurrences(of: " ", with: "")] {
            guard sensitive.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil else {
                return nil
            }
        }
        let stripped = identifiers.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "…")
        let result = String(stripped.unicodeScalars.prefix(260)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.count >= 2, result.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else {
            return nil
        }
        let digest = SHA256.hash(data: Data((source + "\u{0}" + key).utf8)).map { String(format: "%02x", $0) }
            .joined()
        return TodoFact(id: digest, source: source, date: date, text: result, mine: mine)
    }
}
