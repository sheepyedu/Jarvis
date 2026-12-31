import Foundation
import SQLite3

/// Full-document BM25 over overlapping chunks. Offsets are Swift Characters,
/// not SQLite code points. Only refs, offsets and terms go into this index.
/// Dreaming uses its disposable job database. Home uses an in-memory database.
enum MaterialSegments {
    struct Hit: Sendable {
        let ref: String
        let start: Int
        let end: Int

        // Leave room for a header immediately before the matched segment
        // and a conclusion after it, even when a newline shortens the page.
        var windowStart: Int { max(0, start - 256) }
        static let windowSize = 3200
    }
    private static let width = 1024
    private static let step = 864

    static func create(_ db: OpaquePointer) throws {
        let sql = "CREATE VIRTUAL TABLE material_segments USING fts5(ref UNINDEXED, lo UNINDEXED, hi UNINDEXED, title, tokens)"
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw MemoryTools.Issue.unavailable }
    }

    static func add(_ row: DreamEvidence, to db: OpaquePointer) throws {
        // A large document contains thousands of overlapping chunks. Flush
        // FTS once per document rather than committing every individual chunk.
        let ownsTransaction = sqlite3_get_autocommit(db) != 0
        if ownsTransaction, sqlite3_exec(db, "BEGIN", nil, nil, nil) != SQLITE_OK { throw MemoryTools.Issue.unavailable }
        var stmt: OpaquePointer?
        defer {
            sqlite3_finalize(stmt)
            if ownsTransaction && sqlite3_get_autocommit(db) == 0 { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        }
        guard sqlite3_prepare_v2(db, "INSERT INTO material_segments VALUES(?,?,?,?,?)", -1, &stmt, nil) == SQLITE_OK
        else { throw MemoryTools.Issue.unavailable }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var cursor = row.text.startIndex, offset = 0
        let title = DreamV4Index.tokenizeFTS(row.title)
        while cursor < row.text.endIndex {
            try Task.checkCancellation()
            let end = row.text.index(cursor, offsetBy: width, limitedBy: row.text.endIndex) ?? row.text.endIndex
            let piece = row.text[cursor..<end]
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, row.ref, -1, copy)
            sqlite3_bind_int64(stmt, 2, Int64(offset))
            sqlite3_bind_int64(stmt, 3, Int64(offset + piece.count))
            sqlite3_bind_text(stmt, 4, title, -1, copy)
            sqlite3_bind_text(stmt, 5, DreamV4Index.tokenizeFTS(String(piece)), -1, copy)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw MemoryTools.Issue.unavailable }
            if end == row.text.endIndex { break }
            cursor = row.text.index(cursor, offsetBy: step)
            offset += step
        }
        if ownsTransaction, sqlite3_exec(db, "COMMIT", nil, nil, nil) != SQLITE_OK { throw MemoryTools.Issue.unavailable }
    }

    private static func identifiers(_ query: String) -> [String] {
        query.matches(of: #/[a-zA-Z0-9][a-zA-Z0-9_-]{4,}/#).compactMap { match -> String? in
            let token = match.0
            guard token.contains(where: \.isLetter), token.filter(\.isNumber).count >= 2 else { return nil }
            return "\"" + token.lowercased() + "\""
        }
    }

    static func hasIdentifier(_ query: String) -> Bool { !identifiers(query).isEmpty }

    /// Treat an ID as a filter. Its frequency and the numeric tokens it
    /// generates must not drown out the rest of the user's question.
    private static func byIdentifier(_ ids: [String], query: String, db: OpaquePointer,
                                     eligible: Set<String>?, count: Int) throws -> [Hit] {
        let expression = ids.joined(separator: " OR ")
        let context = Set(DreamV4Index.ftsTerms(query)).subtracting(ids.flatMap(DreamV4Index.ftsTerms))
        let sql = "SELECT ref,lo,hi,title,tokens,rowid FROM material_segments WHERE material_segments MATCH ?"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw MemoryTools.Issue.unavailable }
        sqlite3_bind_text(stmt, 1, expression, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        struct Match {
            let hit: Hit
            let score: (Int, Int, Int64)
        }
        var best = [String: Match]()
        while true {
            try Task.checkCancellation()
            let code = sqlite3_step(stmt)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW, let raw = sqlite3_column_text(stmt, 0),
                  let title = sqlite3_column_text(stmt, 3), let tokens = sqlite3_column_text(stmt, 4)
            else { throw MemoryTools.Issue.unavailable }
            let ref = String(cString: raw)
            guard eligible?.contains(ref) != false else { continue }
            // Prefer distinct query terms, then a context with more distinct
            // words over a short or repetitive mention. Keep source order on ties.
            let text = String(cString: title) + " " + String(cString: tokens)
            let words = Set(text.split(separator: " ").map(String.init))
            let score = (context.intersection(words).count, words.count, -sqlite3_column_int64(stmt, 5))
            if let prior = best[ref], prior.score >= score { continue }
            let hit = Hit(ref: ref, start: Int(sqlite3_column_int64(stmt, 1)), end: Int(sqlite3_column_int64(stmt, 2)))
            best[ref] = Match(hit: hit, score: score)
        }
        return best.values.sorted { $0.score > $1.score }.prefix(count).map(\.hit)
    }

    static func rank(_ queries: [String], db: OpaquePointer, eligible: Set<String>? = nil,
                     count: Int) throws -> [Hit] {
        guard count > 0 else { return [] }
        var result = [Hit]()
        var seen = Set<String>()
        func appendHits(_ expr: String) throws {
            let sql = """
                SELECT ref,lo,hi FROM material_segments WHERE material_segments MATCH ?
                ORDER BY bm25(material_segments,0,0,0,2,1), rowid
                """
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw MemoryTools.Issue.unavailable }
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, expr, -1, copy)
            while true {
                try Task.checkCancellation()
                let code = sqlite3_step(stmt)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW, let raw = sqlite3_column_text(stmt, 0) else { throw MemoryTools.Issue.unavailable }
                let ref = String(cString: raw)
                guard eligible?.contains(ref) != false, seen.insert(ref).inserted else { continue }
                result.append(Hit(ref: ref, start: Int(sqlite3_column_int64(stmt, 1)), end: Int(sqlite3_column_int64(stmt, 2))))
                if result.count == count { return }
            }
        }
        if queries.count == 1, let query = queries.first {
            // Preserve repetition and order for an explicitly quoted passage.
            // Value aliases are indexed after the entire chunk, never inline.
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if (5...122).contains(trimmed.count),
               let first = trimmed.first, let last = trimmed.last,
               ["“”", "「」", "『』", "\"\""].contains(String([first, last])) {
                let literal = String(trimmed.dropFirst().dropLast())
                let terms = DreamV4Index.tokenizeFTS(literal, includeValueAliases: false)
                if terms.contains(" ") {
                    try appendHits("tokens : \"" + terms + "\"")
                    if !result.isEmpty { return result }
                }
            }
            let ids = identifiers(query)
            if !ids.isEmpty { return try byIdentifier(ids, query: query, db: db, eligible: eligible, count: count) }
        }
        let strict = queries.map(DreamV4Index.ftsQuery).filter { !$0.isEmpty }
        let relaxed = queries.map(DreamV4Index.ftsQueryRelaxed).filter { !$0.isEmpty }
        let quoted = queries.flatMap { query in
            query.matches(of: #/[“「『"]([^”」』"\n]{3,120})[”」』"]/#).compactMap { match -> String? in
                let terms = DreamV4Index.ftsTerms(String(match.1))
                return terms.isEmpty ? nil : "\"" + terms.joined(separator: " ") + "\""
            }
        }
        let stages = [quoted, strict, relaxed]
        for parts in stages where !parts.isEmpty {
            let expr = parts.map { "(\($0))" }.joined(separator: " OR ")
            try appendHits(expr)
            if result.count == count { return result }
        }
        return result
    }
}

/// Reuse tokenization only while the exact same revisions remain eligible.
/// No persisted second copy. Original bytes are checked again for every hit.
actor MaterialSearch {
    private final class Index {
        let db: OpaquePointer
        init() throws {
            var handle: OpaquePointer?
            guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let handle else {
                sqlite3_close(handle)
                throw MemoryTools.Issue.unavailable
            }
            db = handle
            guard sqlite3_exec(db, "PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK else {
                throw MemoryTools.Issue.unavailable
            }
            try MaterialSegments.create(db)
        }
        deinit { sqlite3_close(db) }
    }

    private var index: Index?
    private var versions = Set<String>()
    private var generation = 0

    func clear() {
        index = nil
        versions = []
        generation += 1
    }

    func search(_ query: String, store: MaterialStore, files: [MaterialStore.DreamFile],
                history: DreamHistory, count: Int) async throws -> [MaterialSegments.Hit] {
        let refs = Set(files.map(MaterialDream.reference))
        if refs != versions || index == nil {
            let epoch = generation
            let fresh = try Index()
            for file in files {
                try Task.checkCancellation()
                guard generation == epoch else { throw CancellationError() }
                guard let row = await MaterialDream.evidence(file, store: store),
                      DreamStamp.signature(row) == history.seen[row.ref]?.signature else { continue }
                try MaterialSegments.add(row, to: fresh.db)
            }
            guard generation == epoch else { throw CancellationError() }
            versions = refs
            index = fresh
        }
        guard let index else { throw MemoryTools.Issue.unavailable }
        return try MaterialSegments.rank([query], db: index.db, eligible: refs, count: count)
    }
}
