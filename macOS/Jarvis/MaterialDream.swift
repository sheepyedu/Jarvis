import Foundation

/// Only explicitly selected V4 passes and approved citation lookups read imported copies.
/// The collection is independent of connector lookback and the initial sync.
enum MaterialDream {
    static let source = "materials"

    static func reference(_ file: MaterialStore.DreamFile) -> String {
        reference(file.record)
    }

    static func reference(_ record: MaterialRecord, version: String? = nil) -> String {
        DreamInputs.reference(source, "v2/" + record.id.uuidString + "/" + (version ?? record.version))
    }

    static func references(_ record: MaterialRecord) -> Set<String> {
        Set(record.priorVersions.map { reference(record, version: $0) })
            .union([reference(record), DreamInputs.reference(source, record.id.uuidString)])
    }

    static func pending(in store: MaterialStore, before end: Date, history: DreamHistory) async throws -> [DreamEvidence] {
        try await scan(in: store, before: end, history: history).rows
    }

    static func supports(_ record: MaterialRecord) -> Bool {
        record.size > 0 && record.size <= 128 << 20 && MaterialDocument.extensions.contains(record.fileURL.pathExtension.lowercased())
    }

    /// Run before consent, off the main actor. Only a verified copy with no
    /// extractable text may be skipped. Changed or damaged copies fail closed.
    static func noText(in records: [MaterialRecord], store: MaterialStore) async throws -> [MaterialRecord] {
        try await preflight(records, store: store, previews: false).skipped
    }

    /// The user chooses a project by ID. Build a bounded local preview once
    /// per selected file, independent of the size of the project library.
    static func preflight(_ records: [MaterialRecord], store: MaterialStore, previews: Bool) async throws
        -> (skipped: [MaterialRecord], excerpts: [UUID: String]) {
        var excerpts = [UUID: String]()
        let skipped = try store.preflight(records) { record, data in
            do {
                try autoreleasepool {
                    let text = try MaterialDocument.read(data, ext: record.fileURL.pathExtension.lowercased())
                    if previews {
                        excerpts[record.id] = text.prefix(801).count <= 800 ? text :
                            String(text.prefix(400)) + "\n…\n" + text.suffix(400)
                    }
                }
                return false
            } catch MaterialDocument.Problem.noText {
                return true
            }
        }
        return (skipped, excerpts)
    }

    static func scan(in store: MaterialStore, before end: Date, history: DreamHistory) async throws
        -> (rows: [DreamEvidence], unreadable: [String: Date]) {
        var unreadable = [String: Date]()
        let files = try await store.dreamFiles()
        var rows = [DreamEvidence]()
        for file in files where file.changedAt < end {
            try Task.checkCancellation()
            let ref = reference(file)
            guard history.seen[ref]?.at != file.changedAt, history.heldRefs?.contains(ref) != true,
                  !history.isSuspended(ref), !(history.repairQueue ?? []).contains(ref),
                  supports(file.record) else { continue }
            if let row = await evidence(file, store: store) { rows.append(row) }
            else { unreadable[ref] = file.changedAt }
        }
        return (rows.sorted { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date }, unreadable)
    }

    static func evidence(_ file: MaterialStore.DreamFile, store: MaterialStore) async -> DreamEvidence? {
        let ext = file.record.fileURL.pathExtension.lowercased()
        guard supports(file.record),
              let data = try? await store.dreamData(file) else { return nil }
        return autoreleasepool {
            guard let text = try? MaterialDocument.read(data, ext: ext) else { return nil }
            return DreamEvidence(ref: reference(file), source: source, date: file.changedAt,
                                 title: MemoryTools.excerpt(String(file.record.name.prefix(200))), text: text, mine: nil)
        }
    }

    /// The confirmation sheet must show the same verified and redacted text
    /// that study will use, including non-UTF-8 and structured documents.
    static func preview(_ record: MaterialRecord, store: MaterialStore) async -> DreamEvidence? {
        guard let file = try? await store.dreamFiles().first(where: { $0.record == record }),
              let row = await evidence(file, store: store), !Task.isCancelled, store.current([record]) else { return nil }
        return row
    }

    static func excerpt(_ body: String) -> String? {
        var visible = false
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
            let safe = MemoryTools.materialLine(String(line))
            if safe != "[redacted]" && safe.contains(where: { !$0.isWhitespace }) { visible = true }
            return safe
        }
        return visible ? lines.joined(separator: "\n") : nil
    }
}
