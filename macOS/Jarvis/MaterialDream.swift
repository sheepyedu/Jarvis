import AppKit
import PDFKit

/// Only scheduled delta passes and local citation lookups read imported copies.
/// The collection is independent of connector lookback and the initial sync.
enum MaterialDream {
    static let source = "materials"

    static func reference(_ file: MaterialStore.DreamFile) -> String {
        DreamInputs.reference(source, file.record.id.uuidString)
    }

    static func pending(in store: MaterialStore, before end: Date, history: DreamHistory) async throws -> [DreamEvidence] {
        try await scan(in: store, before: end, history: history).rows
    }

    static func supports(_ record: MaterialRecord) -> Bool {
        ["txt", "md", "markdown", "csv", "tsv", "docx", "pdf"].contains(record.fileURL.pathExtension.lowercased())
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
            let body: String?
            switch ext {
            case "docx":
                body = try? NSAttributedString(data: data, options: [
                    .documentType: NSAttributedString.DocumentType.officeOpenXML
                ], documentAttributes: nil).string
            case "pdf":
                guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else { return nil }
                body = pdf.string
            default:
                body = String(data: data, encoding: .utf8)
            }
            guard let body, !body.contains("\0"), let text = excerpt(body) else { return nil }
            return DreamEvidence(ref: reference(file), source: source, date: file.changedAt,
                                 title: MemoryTools.excerpt(String(file.record.name.prefix(200))), text: text, mine: nil)
        }
    }

    static func excerpt(_ body: String) -> String? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = text.prefix(1601).count > 1600
        let sample = clipped ? String(text.prefix(800)) + " [中间省略] " + String(text.suffix(800)) : text
        let safe = MemoryTools.excerpt(sample)
        guard !safe.isEmpty, safe != "[redacted]" else { return nil }
        return clipped ? safe + " [节选]" : safe
    }
}
