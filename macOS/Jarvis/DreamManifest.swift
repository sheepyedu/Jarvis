import Foundation
import SQLite3

/// Durable delivery index. Does not store bodies, provider credentials or new copies of attachments.
/// The history checkpoint is authoritative after a crash between model commit and index refresh.
enum DreamManifest {
    enum Problem: Error { case unavailable, statement, invalid }
    struct Totals: Equatable {
        let stored: Int
        let pending: Int
        let repaired: Int
    }
    static func path(_ home: URL) -> URL {
        DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("manifest-v1.sqlite3")
    }
    private static func open<T>(_ home: URL, create: Bool, _ body: (OpaquePointer) throws -> T) throws -> T {
        let file = path(home)
        let fm = FileManager.default
        let base = file.deletingLastPathComponent()
        guard
            file.resolvingSymlinksInPath().path
                == home.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(
                    "dreaming/manifest-v1.sqlite3"
                ).path
        else { throw Problem.invalid }
        if create {
            try fm.createDirectory(
                at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var ptr: OpaquePointer?
        defer { sqlite3_close(ptr) }
        let flags =
            (create ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_NOFOLLOW
        // Foundation shortens /private/var into /var; SQLite NOFOLLOW rejects that alias.
        guard let full = realpath(home.deletingLastPathComponent().path, nil) else { throw Problem.unavailable }
        defer { free(full) }
        let dbPath = String(cString: full) + "/dreaming/manifest-v1.sqlite3"
        guard sqlite3_open_v2(dbPath, &ptr, flags, nil) == SQLITE_OK, let db = ptr else { throw Problem.unavailable }
        sqlite3_busy_timeout(db, 2000)
        if create { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK
        else { throw Problem.statement }
        return try body(db)
    }
    private static func totals(_ db: OpaquePointer) throws -> Totals {
        var q: OpaquePointer?
        defer { sqlite3_finalize(q) }
        guard
            sqlite3_prepare_v2(
                db, "SELECT COUNT(*), COALESCE(SUM(pending),0), COALESCE(SUM(revisions),0) FROM events", -1, &q, nil)
                == SQLITE_OK,
            sqlite3_step(q) == SQLITE_ROW
        else { throw Problem.statement }
        return Totals(
            stored: Int(sqlite3_column_int64(q, 0)), pending: Int(sqlite3_column_int64(q, 1)),
            repaired: Int(sqlite3_column_int64(q, 2)))
    }
    static func totals(home: URL) throws -> Totals {
        try open(home, create: false) { try totals($0) }
    }
    @discardableResult
    static func sync(home: URL, at now: Date, rows: [DreamEvidence], seen: [String: DreamStamp],
                     phase: String = "start") throws -> Totals {
        try open(home, create: true) { db in
            func run(_ sql: String) throws {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Problem.statement }
            }
            try run(
                """
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS events(
                   ref TEXT PRIMARY KEY, source TEXT NOT NULL, event_ms INTEGER NOT NULL,
                   signature TEXT NOT NULL, first_scan INTEGER NOT NULL, changed_scan INTEGER NOT NULL,
                   pending INTEGER NOT NULL CHECK(pending IN (0,1)), revisions INTEGER NOT NULL DEFAULT 0);
                CREATE INDEX IF NOT EXISTS events_due ON events(pending,event_ms);
                CREATE TABLE IF NOT EXISTS scans(
                   at INTEGER PRIMARY KEY, observed INTEGER, pending INTEGER);
                CREATE TABLE IF NOT EXISTS scan_phases(
                   at INTEGER NOT NULL, phase TEXT NOT NULL, observed INTEGER NOT NULL,
                   pending INTEGER NOT NULL, PRIMARY KEY(at, phase));
                """)
            defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
            var ptr: OpaquePointer?
            defer { sqlite3_finalize(ptr) }
            let sql = """
                INSERT INTO events(ref,source,event_ms,signature,first_scan,changed_scan,pending)
                VALUES(?1,?2,?3,?4,?5,?5,?6)
                ON CONFLICT(ref) DO UPDATE SET signature=excluded.signature,
                   event_ms=excluded.event_ms, pending=excluded.pending,
                   changed_scan=excluded.changed_scan,
                   revisions=events.revisions+(events.signature<>excluded.signature)
                WHERE events.signature<>excluded.signature OR events.pending<>excluded.pending
                """
            guard sqlite3_prepare_v2(db, sql, -1, &ptr, nil) == SQLITE_OK, let stmt = ptr else {
                throw Problem.statement
            }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let ms = Int64(now.timeIntervalSince1970 * 1000)
            for row in rows {
                try Task.checkCancellation()
                let signature = DreamStamp.signature(row)
                let pending = seen[row.ref]?.signature == signature ? 0 : 1
                sqlite3_reset(stmt)
                guard sqlite3_bind_text(stmt, 1, row.ref, -1, copy) == SQLITE_OK,
                    sqlite3_bind_text(stmt, 2, row.source, -1, copy) == SQLITE_OK,
                    sqlite3_bind_int64(stmt, 3, Int64(row.date.timeIntervalSince1970 * 1000)) == SQLITE_OK,
                    sqlite3_bind_text(stmt, 4, signature, -1, copy) == SQLITE_OK,
                    sqlite3_bind_int64(stmt, 5, ms) == SQLITE_OK,
                    sqlite3_bind_int(stmt, 6, Int32(pending)) == SQLITE_OK,
                    sqlite3_step(stmt) == SQLITE_DONE
                else { throw Problem.statement }
            }
            // Imports stop appearing in scans as soon as the history checkpoint
            // commits. Repair the counter after a crash before the "end" sync
            // without re-reading files or acknowledging a newer version.
            if phase == "start" {
                var pending: OpaquePointer?
                defer { sqlite3_finalize(pending) }
                let sql = "SELECT rowid,ref,signature FROM events WHERE pending=1 AND source='materials'"
                guard sqlite3_prepare_v2(db, sql, -1, &pending, nil) == SQLITE_OK else { throw Problem.statement }
                var delivered = [String]()
                while true {
                    let result = sqlite3_step(pending)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW else { throw Problem.statement }
                    let ref = String(cString: sqlite3_column_text(pending, 1))
                    if seen[ref]?.signature == String(cString: sqlite3_column_text(pending, 2)) {
                        delivered.append(String(sqlite3_column_int64(pending, 0)))
                    }
                }
                if !delivered.isEmpty {
                    try run("UPDATE events SET pending=0 WHERE rowid IN (\(delivered.joined(separator: ",")))")
                }
            }
            let report = try totals(db)
            var scan: OpaquePointer?
            defer { sqlite3_finalize(scan) }
            // Legacy callers may sync twice without specifying a phase. Preserve the first snapshot.
            let sqlPhase = phase == "start" ? "INSERT OR IGNORE" : "INSERT OR REPLACE"
            guard sqlite3_prepare_v2(db, "\(sqlPhase) INTO scan_phases VALUES(?1,?2,?3,?4)", -1, &scan, nil) == SQLITE_OK,
                  sqlite3_bind_int64(scan, 1, ms) == SQLITE_OK,
                  sqlite3_bind_text(scan, 2, phase, -1, copy) == SQLITE_OK,
                  sqlite3_bind_int64(scan, 3, Int64(rows.count)) == SQLITE_OK,
                  sqlite3_bind_int64(scan, 4, Int64(report.pending)) == SQLITE_OK,
                  sqlite3_step(scan) == SQLITE_DONE else { throw Problem.statement }
            if phase == "start" {
                try run("INSERT OR IGNORE INTO scans VALUES(\(ms),\(rows.count),\(report.pending))")
            }
            try run("COMMIT;")
            return report
        }
    }
}
