import Darwin
import Foundation
import SQLite3

// Operates only on private, already verified staging copies. Resolve the parent
// (macOS aliases /var), but let SQLite reject a symlink at the file itself.
private struct ImportDatabase {
    let db: OpaquePointer

    static func path(_ file: URL) throws -> String {
        guard let parent = realpath(file.deletingLastPathComponent().path, nil) else {
            throw ProfileMigration.Issue.unsafe
        }
        defer { free(parent) }
        return String(cString: parent) + "/" + file.lastPathComponent
    }

    static func update(_ file: URL, _ body: (Self) throws -> Void) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(try path(file), &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let handle else { throw ProfileMigration.Issue.invalidData }
        let store = Self(db: handle)
        try store.execute("PRAGMA trusted_schema=OFF")
        try store.execute("BEGIN IMMEDIATE")
        try body(store)
        try store.execute("COMMIT")
    }

    func execute(_ sql: String, _ values: [String] = [], row: ((String) throws -> Void)? = nil) throws {
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
            throw ProfileMigration.Issue.invalidData
        }
        for (offset, value) in values.enumerated() {
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(query, Int32(offset + 1), value, -1, copy) == SQLITE_OK else {
                throw ProfileMigration.Issue.invalidData
            }
        }
        while true {
            let result = sqlite3_step(query)
            if result == SQLITE_DONE { return }
            guard result == SQLITE_ROW, let row, let text = sqlite3_column_text(query, 0) else {
                throw ProfileMigration.Issue.invalidData
            }
            try row(String(cString: text))
        }
    }
}

extension ProfileMigration {
    // Keep the original iCloud source and transcript text intact. A queued
    // memory change belongs to the previous recording permission.
    func migrateRecordings(_ id: String, in stage: URL) throws {
        let folder = Self.sourceID(id)
        let file = stage.appendingPathComponent(folder + "/events.sqlite3")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try ImportDatabase.update(file) { store in
            let old = source.appendingPathComponent(id + "/originals").path + "/"
            let new = destination.appendingPathComponent(folder + "/originals").path + "/"
            try store.execute("""
                UPDATE recordings SET archive = ?2 || substr(archive,length(?1)+1)
                WHERE substr(archive,1,length(?1)) = ?1
                """, [old, new])
            if sqlite3_table_column_metadata(store.db, "main", "memory_queue", "token", nil, nil, nil, nil, nil) == SQLITE_OK {
                try store.execute("DELETE FROM memory_queue")
            }
        }
    }

    // Build a new, owner-only board store, never an upgraded runtime. Device
    // identities, requests, peers, queues and old sharing roles stay behind.
    func migrateBoards(in stage: URL) throws {
        let fm = FileManager.default
        let folder = stage.appendingPathComponent("runtime-v1")
        let file = folder.appendingPathComponent("runtime.sqlite3")
        guard fm.fileExists(atPath: file.path) else { return }
        let prior = stage.appendingPathComponent(".boards-source")
        try fm.moveItem(at: folder, to: prior)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Issue.invalidData
        }
        try ImportDatabase.update(file) { store in
            let input = try ImportDatabase.path(prior.appendingPathComponent("runtime.sqlite3"))
            try store.execute("ATTACH DATABASE ? AS prior", [input])
            try store.execute("CREATE TABLE items(kind TEXT, id TEXT PRIMARY KEY, scope TEXT, value TEXT NOT NULL)")
            try store.execute("""
                CREATE TABLE revisions(doc TEXT, rev INTEGER, section TEXT, author TEXT,
                    body TEXT, stamp INTEGER, PRIMARY KEY(doc,rev))
                """)
            let oldPrefix = Self.previousName.lowercased() + "_session_id:"
            func migratedActor(_ actor: String) -> String? {
                guard actor.hasPrefix(oldPrefix), let id = UUID(uuidString: String(actor.dropFirst(oldPrefix.count))) else { return nil }
                return WorkRoute.native(id).session
            }
            func save(_ kind: String, _ value: [String: Any], scope: String = "") throws {
                guard let id = value["id"] as? String else { throw Issue.invalidData }
                let json = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
                try store.execute("INSERT INTO items VALUES (?, ?, NULLIF(?, ''), ?)",
                                  [kind, id, scope, String(decoding: json, as: UTF8.self)])
            }
            try store.execute("""
                SELECT d.value FROM prior.items d JOIN prior.items s ON s.id=json_extract(d.value,'$.owner')
                WHERE d.kind='doc' AND s.kind='session' AND NOT coalesce(json_extract(s.value,'$.revoked'),0)
                AND json_extract(s.value,'$.kind') IN ('local_work','home')
                ORDER BY d.rowid
                """) { raw in
                guard let doc = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      let id = doc["id"] as? String, let title = doc["title"] as? String,
                      let rev = doc["rev"] as? Int, let former = doc["owner"] as? String,
                      (doc["roles"] as? [String: String])?[former] == "owner",
                      let owner = migratedActor(former) else { throw Issue.invalidData }
                try save("doc", ["id": id, "title": title, "rev": rev, "owner": owner, "roles": [owner: "owner"]])
            }
            try store.execute("""
                INSERT INTO revisions
                SELECT r.doc, r.rev, r.section,
                    CASE WHEN substr(r.author,1,length(?1))=?1 THEN ?2 || substr(r.author,length(?1)+1) ELSE r.author END,
                    r.body, r.stamp
                FROM prior.revisions r JOIN items d ON d.kind='doc' AND d.id=r.doc
                """, [oldPrefix, "oddot_session_id:"])
            try store.execute("""
                SELECT a.value FROM prior.items a JOIN items d ON d.id=a.scope AND d.kind='doc'
                WHERE a.kind='attachment' ORDER BY a.rowid
                """) { raw in
                guard var ref = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      let doc = ref["doc"] as? String, let path = ref["path"] as? String,
                      let author = ref["author"] as? String else { throw Issue.invalidData }
                ref["author"] = migratedActor(author) ?? author
                if path.hasPrefix(source.path + "/") {
                    let relative = String(path.dropFirst(source.path.count + 1))
                    guard !relative.split(separator: "/").contains("..") else { throw Issue.unsafe }
                    let staged = stage.appendingPathComponent(relative)
                    if relative.hasPrefix("runtime-v1/attachments/") {
                        let name = staged.lastPathComponent
                        guard relative == "runtime-v1/attachments/" + name, name == ref["sha256"] as? String else {
                            throw Issue.invalidData
                        }
                        let copy = prior.appendingPathComponent("attachments/" + name)
                        if fm.fileExists(atPath: copy.path) {
                            try fm.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
                            try fm.moveItem(at: copy, to: staged)
                        }
                    }
                    ref["path"] = destination.appendingPathComponent(relative).path
                    // Never turn a changed or missing file into a valid attachment.
                    // External references keep their old fingerprints, without opening them.
                    let original = Self.fingerprint(URL(fileURLWithPath: path))
                    if let original, ref["fingerprint"] as? [Int64] == original,
                       let copied = Self.fingerprint(staged) {
                        ref["fingerprint"] = copied
                    } else { ref["fingerprint"] = [Int64]() }
                }
                try save("attachment", ref, scope: doc)
            }
        }
        try fm.removeItem(at: prior)
    }

    private static func fingerprint(_ url: URL) -> [Int64]? {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        return [Int64(s.st_dev), Int64(bitPattern: s.st_ino), s.st_size,
                Int64(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(s.st_mtimespec.tv_nsec)]
    }
}
