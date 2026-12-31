import CryptoKit
import Foundation
import SQLite3

/// Only use connector-owned SQLite snapshots. No rollout, remote file, SSH key,
/// project directory or native Codex log is ever opened on the Mac.
enum DreamRemoteCodexInputs {
    static let source = "codex-remote"
    static let file = "codex-remote/store"

    // This projection deliberately requires withStore's connection-local function.
    // A plain SQLite handle cannot accidentally bypass current-policy approval.
    private static let visible = """
        FROM messages m
        JOIN servers s ON s.server_id=m.server_id
        JOIN bindings b ON b.server_id=m.server_id
        JOIN threads t ON t.server_id=m.server_id AND t.id=m.thread_id
        WHERE s.enabled=1 AND s.last_ok IS NOT NULL AND t.subagent=0
          AND m.role IN ('user','assistant') AND typeof(m.text)='text' AND length(m.text)>0
          AND jarvis_remote_approved(m.server_id,b.epoch,b.identity,s.resolved_dir,
              m.thread_id,m.ordinal,m.role,m.at_ms,m.text,m.content_hash)=1
        """
    private static let session = "hex(m.server_id)||':'||hex(m.thread_id)"
    private static let fields = """
        \(session)||':'||m.ordinal,m.at_ms,m.role='user',
        CASE WHEN m.role='user' THEN 'Remote Codex · User' ELSE 'Remote Codex · Assistant' END,m.text
        """
    static let projection = (file: file, sql: "SELECT \(fields) \(visible)")

    // Mirrors filter_gate.encode(): one compact, sorted, UTF-8 JSON value per line.
    // Scope hashes include the binding epoch and resolved remote root as opaque strings.
    private final class Approval {
        let root: String
        let policy: String
        var lookup: OpaquePointer?

        init(root: URL, policy: String, decisions: OpaquePointer?) throws {
            self.root = root.path
            self.policy = policy
            guard let decisions else { return }
            let sql = """
                SELECT keep FROM decisions WHERE scope=?1 AND policy=?2 AND record_id=?3 AND content_hash=?4
                """
            guard sqlite3_prepare_v2(decisions, sql, -1, &lookup, nil) == SQLITE_OK,
                sqlite3_stmt_readonly(lookup) == 1 else { throw MemoryTools.Issue.unavailable }
        }

        deinit { sqlite3_finalize(lookup) }

        private func digest(_ values: [Any]) throws -> String {
            var bytes = Data()
            for value in values {
                bytes.append(try JSONSerialization.data(withJSONObject: value, options: [
                    .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed,
                ]))
                bytes.append(10)
            }
            return DreamInputs.hex(SHA256.hash(data: bytes))
        }

        func allows(_ args: UnsafeMutablePointer<OpaquePointer?>) throws -> Bool {
            guard let lookup else { return true }
            func string(_ i: Int) throws -> String {
                guard sqlite3_value_type(args[i]) == SQLITE_TEXT, let bytes = sqlite3_value_text(args[i]),
                    let value = String(bytes: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_value_bytes(args[i]))),
                                       encoding: .utf8)
                else { throw MemoryTools.Issue.unavailable }
                return value
            }
            let server = try string(0), thread = try string(4), revision = try string(9)
            guard sqlite3_value_type(args[5]) == SQLITE_INTEGER else { return false }
            let ordinal = sqlite3_value_int64(args[5]), id = "\(thread)/\(ordinal)"
            let binding = [server, try string(1), try string(2), try string(3)]
            let scope = try digest([root, source, binding, "message"])
            let stamp: Any = sqlite3_value_type(args[7]) == SQLITE_NULL ? NSNull() : sqlite3_value_int64(args[7]) as Any
            let payload: [String: Any] = [
                "server_id": server, "thread_id": thread, "ordinal": ordinal, "role": try string(6),
                "at_ms": stamp, "text": try string(8), "content_hash": revision,
            ]
            let hash = try digest([[
                "source": source, "id": id, "rev": revision, "record_type": "message", "payload": payload,
            ] as [String: Any]])
            defer { sqlite3_reset(lookup) }
            for (i, value) in [scope, policy, id, hash].enumerated() {
                guard sqlite3_bind_text(lookup, Int32(i + 1), value, -1,
                                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
                else { throw MemoryTools.Issue.unavailable }
            }
            switch sqlite3_step(lookup) {
            case SQLITE_ROW: return sqlite3_column_int(lookup, 0) == 1
            case SQLITE_DONE: return false
            default: throw MemoryTools.Issue.unavailable
            }
        }
    }

    static func withStore<T>(root: URL, body: (OpaquePointer) throws -> T) throws -> T {
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent("codex-remote/paused").path),
            let resolved = realpath(root.path, nil) else { throw MemoryTools.Issue.unavailable }
        defer { free(resolved) }
        let base = String(cString: resolved)
        let config = try ConnectorFilterConfig.load(root: root)
        func read(_ decisions: OpaquePointer?) throws -> T {
            let check = try Approval(root: root, policy: config.policyVersion, decisions: decisions)
            // The shared opener requires SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW,
            // PRAGMA query_only=ON, trusted_schema=OFF and temp_store=MEMORY.
            return try MemoryTools.withReadOnlyDatabase(path: base + "/" + file + ".sqlite3") { db in
                let flags = SQLITE_UTF8 | SQLITE_DIRECTONLY
                let registered = sqlite3_create_function_v2(
                    db, "jarvis_remote_approved", 10, flags, Unmanaged.passRetained(check).toOpaque(),
                    { context, _, args in
                        guard let args, let pointer = sqlite3_user_data(context) else {
                            sqlite3_result_error(context, "unavailable", -1)
                            return
                        }
                        do {
                            let gate = Unmanaged<Approval>.fromOpaque(pointer).takeUnretainedValue()
                            sqlite3_result_int(context, try gate.allows(args) ? 1 : 0)
                        } catch { sqlite3_result_error(context, "unavailable", -1) }
                    }, nil, nil, { pointer in
                        if let pointer { Unmanaged<Approval>.fromOpaque(pointer).release() }
                    })
                guard registered == SQLITE_OK else { throw MemoryTools.Issue.unavailable }
                let result = try body(db)
                guard try ConnectorFilterConfig.load(root: root) == config else { throw MemoryTools.Issue.unavailable }
                return result
            }
        }
        if config.enabled && config.enabledSources.contains(source) {
            return try MemoryTools.withReadOnlyDatabase(path: base + "/filter/decisions-v1.sqlite3", body: read)
        }
        return try read(nil)
    }

    private static func scan(root: URL, sql: String, start: Date, end: Date, row: (OpaquePointer) throws -> Void) throws {
        guard start < end else { throw MemoryTools.Issue.invalidArguments }
        try withStore(root: root) { db in
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement,
                sqlite3_stmt_readonly(stmt) == 1,
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970 * 1000) == SQLITE_OK,
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970 * 1000) == SQLITE_OK
            else { throw MemoryTools.Issue.unavailable }
            while true {
                try Task.checkCancellation()
                switch sqlite3_step(stmt) {
                case SQLITE_ROW: try row(stmt)
                case SQLITE_DONE: return
                default: throw MemoryTools.Issue.unavailable
                }
            }
        }
    }

    static func activity(root: URL, since: Date, now: Date) throws -> (messages: Int, threads: Int) {
        var totals = (0, 0)
        let sql = """
            SELECT count(*),count(DISTINCT \(session)) \(visible)
            AND typeof(m.at_ms)='integer' AND m.at_ms BETWEEN ?1 AND ?2
            """
        try scan(root: root, sql: sql, start: since, end: now) { stmt in
            totals = (Int(sqlite3_column_int64(stmt, 0)), Int(sqlite3_column_int64(stmt, 1)))
        }
        return totals
    }

    /// Keep assistant replies searchable as context, but only dated user turns are evidence.
    static func read(root: URL, start: Date, end: Date, refs: Set<String>? = nil) throws -> DreamInputBatch {
        var batch = DreamInputBatch()
        let sql = """
            SELECT \(fields),\(session) \(visible) AND m.role='user'
            AND (typeof(m.at_ms)!='integer' OR (m.at_ms>=?1 AND m.at_ms<?2)) ORDER BY m.at_ms,1
            """
        try scan(root: root, sql: sql, start: start, end: end) { stmt in
            func text(_ index: Int32) -> String {
                guard let bytes = sqlite3_column_text(stmt, index) else { return "" }
                return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self)
            }
            let sessionRef = DreamInputs.reference(source, text(5)), ref = DreamInputs.reference(source, text(0))
            if let refs, !refs.contains(sessionRef) && !refs.contains(ref) { return }
            guard sqlite3_column_type(stmt, 1) == SQLITE_INTEGER else {
                batch.undated[source, default: 0] += 1
                return
            }
            guard let body = userText(text(4)) else { return }
            let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1) / 1000)
            let clipped = body.count > 1600
            if clipped { batch.clipped += 1 }
            batch.rows.append(DreamEvidence(ref: ref, source: source, date: date,
                title: JarvisLanguage.text("远程 Codex · 本人输入", "Remote Codex · Your input"),
                text: String(body.prefix(1600)) + (clipped ? " [节选]" : ""), mine: true, sessionRef: sessionRef))
        }
        return batch
    }

    // Keep the same exclusions as DreamInputs.messageText, which is file-private.
    private static func userText(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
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
            text.range(of: #"(?i)\b(?:access[ _-]?token|auth[ _-]?token|session[ _-]?cookie|password|api[ _-]?key)\b|(?:^|\s)[A-Za-z0-9_+/=-]{40,}(?:\s|$)"#,
                       options: .regularExpression) == nil
        else { return nil }
        let safe = MemoryTools.excerpt(text)
        return safe.isEmpty || safe == "[redacted]" ? nil : safe
    }
}
