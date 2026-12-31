import Foundation

extension MaterialDream {
    /// A reference binds the logical import, revision, bytes and parser version.
    /// Re-read the verified copy on demand, never a saved model excerpt.
    static func approved(_ file: MaterialStore.DreamFile, history: DreamHistory) -> Bool {
        let ref = reference(file)
        return history.seen[ref]?.source == source && history.seen[ref]?.at == file.changedAt
            && !history.blocksRead(ref)
    }

    static func window(_ row: DreamEvidence, query: String, offset: Int?, size: Int) throws -> [String: Any]? {
        let found = query.isEmpty ? nil : row.text.range(of: query, options: [.caseInsensitive, .widthInsensitive])
        guard query.isEmpty || found != nil || row.title.localizedCaseInsensitiveContains(query) else { return nil }
        let match = found.map { row.text.distance(from: row.text.startIndex, to: $0.lowerBound) }
        let start = offset ?? max(0, (match ?? 0) - size / 4)
        guard start >= 0, start <= row.text.count else { throw MemoryTools.Issue.invalidArguments }
        let slice = DreamV4Index.readWindow(text: row.text, offset: start, maxChars: size)
        var item: [String: Any] = [
            "ref": row.ref, "source": row.source, "date": row.date.formatted(.iso8601),
            "title": row.title, "text": slice.text, "covered_start": start, "covered_end": slice.endOffset,
            "start_line": slice.startLine, "end_line": slice.endLine, "total_chars": slice.totalChars,
        ]
        item["next_text_offset"] = slice.nextOffset
        item["match_offset"] = match
        if !slice.tableHints.isEmpty { item["table_hints"] = slice.tableHints }
        // A composed character can be many UTF-8 bytes. Stay under Home's
        // 64 KiB envelope, retaining a continuation instead of losing text.
        if try JSONSerialization.data(withJSONObject: item).count > 58_000 {
            guard size > 1 else { throw MemoryTools.Issue.unavailable }
            return try window(row, query: query, offset: offset, size: max(1, size / 2))
        }
        return item
    }

    @MainActor static func search(app: JarvisStore, ref: String?, day: String?, query: String, offset: Int,
                                  position: Int?, ranked: Bool = false, history: DreamHistory) async throws -> [[String: Any]] {
        guard app.homeAccess == .full, !DreamTransaction.hasPending(home: app.home) else {
            throw MemoryTools.Issue.unavailable
        }
        let store = app.materials.store
        if let ref, history.blocksRead(ref) { return [] }
        let files = try await store.dreamFiles().filter { file in
            approved(file, history: history) && (ref == nil || ref == reference(file))
                && (day == nil || day == DreamHistory.stamp(file.changedAt))
        }.sorted { a, b in
            a.changedAt == b.changedAt ? reference(a) < reference(b) : a.changedAt > b.changedAt
        }
        var candidates = files
        var starts = [String: Int]()
        if ranked && ref == nil && !query.isEmpty {
            let windows = try await app.materials.search.search(query, store: store, files: files, history: history,
                                                               count: offset + 7)
            let lookup = Dictionary(uniqueKeysWithValues: files.map { (reference($0), $0) })
            candidates = windows.compactMap { lookup[$0.ref] }
            starts = Dictionary(uniqueKeysWithValues: windows.map { ($0.ref, $0.windowStart) })
        }
        var hits = [[String: Any]]()
        var used = [MaterialRecord]()
        for file in candidates {
            try Task.checkCancellation()
            let key = reference(file)
            guard let row = await evidence(file, store: store),
                  DreamStamp.signature(row) == history.seen[key]?.signature else { continue }
            let start = starts[key]
            let match = try await Task.detached(priority: .userInitiated) {
                try window(row, query: start == nil ? query : "", offset: start ?? position,
                           size: start == nil ? (ref == nil ? 1200 : 8000) : MaterialSegments.Hit.windowSize)
            }.value
            if let match {
                used.append(file.record)
                hits.append(match)
                if hits.count > offset + 6 { break }
            }
        }
        let current = try DreamHistory.read(app.home)
        guard app.homeAccess == .full, current.mutationVersion == history.mutationVersion,
              used.allSatisfy({ !current.blocksRead(reference($0)) }),
              store.current(used) else { throw MemoryTools.Issue.unavailable }
        return hits
    }
}
