import Foundation
import PDFKit
import ImageIO
import SQLite3

/// Local-only self retrieval. No model, questions file or saved plaintext index.
@main enum PoolReadback {
    struct Stats {
        var bytes = 0, input = 0, imported = 0, images = 0, noLayer = 0, restricted = 0, failed = 0
        var indexed = 0, chars = 0, redacted = 0, windows = 0
        var first = 0, attempted = 0, top5 = 0, anyHit = 0, midpointHit = 0, repeatedProbe = 0, repeatedFirst = 0
        var parse = 0.0, index = 0.0, read = 0.0
    }
    static func now() -> Double { ProcessInfo.processInfo.systemUptime }
    static func log(_ line: String) { print(line); fflush(stdout) }
    static func main() async {
        do { try await run() }
        catch { log("FAIL offline benchmark"); exit(1) }
    }

    @MainActor static func run() async throws {
        let start = now()
        let fm = FileManager.default
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let scratch = fm.homeDirectoryForCurrentUser
        guard fm.fileExists(atPath: scratch.appendingPathComponent("pool-scratch").path),
              let walker = fm.enumerator(at: input, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { throw CocoaError(.fileReadUnknown) }
        let (paths, stats) = try inventory(walker)
        try await measure(paths, stats, scratch, start)
    }

    static func inventory(_ walker: FileManager.DirectoryEnumerator) throws -> ([URL], [String: Stats]) {
        var stats = [String: Stats]()
        var paths = [URL]()
        for case let path as URL in walker where path.lastPathComponent != ".DS_Store" {
            let props = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard props.isRegularFile == true, props.isSymbolicLink != true else { continue }
            let ext = path.pathExtension.lowercased()
            let type = TranscriptFile.previewExtensions.contains(ext) ? ext : "unknown"
            stats[type, default: Stats()].input += 1
            stats[type, default: Stats()].bytes += props.fileSize ?? 0
            paths.append(path)
        }
        paths.sort { $0.path < $1.path }
        return (paths, stats)
    }

    @MainActor static func measure(_ paths: [URL], _ stats: [String: Stats], _ scratch: URL, _ start: Double) async throws {
        log("input \(paths.count)")
        let library = MaterialLibrary(root: scratch.appendingPathComponent("Materials"))
        await library.upload(paths, english: true)
        let files = try await library.store.dreamFiles().sorted { $0.record.name < $1.record.name }
        log("upload \(files.count) errors \(library.failures.count) seconds \(now()-start)")
        try await Task.detached {
            var handle: OpaquePointer?
            defer { sqlite3_close(handle) }
            guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let db = handle,
                  sqlite3_exec(db, "PRAGMA temp_store=MEMORY", nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            try MaterialSegments.create(db)
            var totals = stats
            var probes = [(ext: String, ref: String, query: String, middle: Int)]()
            var times = [Double]()
            for (n, file) in files.enumerated() {
                let ext = file.record.fileURL.pathExtension.lowercased()
                var s = totals[ext]!
                s.imported += 1
                let before = now()
                if let row = await MaterialDream.evidence(file, store: library.store) {
                    s.parse += now() - before
                    try autoreleasepool {
                        let stamp = now()
                        let prior = sqlite3_total_changes64(db)
                        try MaterialSegments.add(row, to: db)
                        guard sqlite3_total_changes64(db) > prior else { throw CocoaError(.fileWriteUnknown) }
                        s.index += now() - stamp
                        let size = row.text.count
                        s.indexed += 1
                        s.chars += size
                        s.redacted += row.text.split(separator: "\n").filter { $0 == "[redacted]" }.count
                        let pos = size / 2
                        // Fixed middle slice. Exclude partial ASCII words at the edges.
                        let offset = max(0, pos - 32)
                        let readStart = now()
                        guard let page = try MaterialDream.window(row, query: "", offset: offset, size: 3200),
                              let text = page["text"] as? String, !text.isEmpty,
                              let lo = page["covered_start"] as? Int, let hi = page["covered_end"] as? Int,
                              lo == offset, hi == lo + text.count, text.utf8.elementsEqual(row.text.dropFirst(lo).prefix(hi-lo).utf8)
                        else { throw CocoaError(.fileReadCorruptFile) }
                        s.windows += 1
                        s.read += now() - readStart
                        let slice = String(text.prefix(64)).replacingOccurrences(of: "\n", with: " ")
                        let query = slice.replacingOccurrences(of: #"^[a-zA-Z0-9_-]+|[a-zA-Z0-9_-]+$"#, with: "", options: .regularExpression)
                        let value = DreamV4Index.ftsTerms(query).isEmpty ? String(row.text.prefix(64)) : query
                        probes.append((ext, row.ref, "“" + value + "”", pos))
                    }
                } else {
                    s.parse += now() - before
                    let bytes = try await library.store.dreamData(file)
                    autoreleasepool {
                        if ext == "png", let src = CGImageSourceCreateWithData(bytes as CFData, nil),
                           CGImageSourceCreateImageAtIndex(src, 0, nil) != nil { s.images += 1 }
                        else if ext == "pdf", let pdf = PDFDocument(data: bytes), pdf.isLocked || !pdf.allowsCopying {
                            s.restricted += 1
                        } else if ext == "pdf", let pdf = PDFDocument(data: bytes), !pdf.isLocked, pdf.allowsCopying,
                                pdf.pageCount > 0, (0..<pdf.pageCount).allSatisfy({
                                    (pdf.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                }) { s.noLayer += 1 }
                        else {
                            s.failed += 1
                            log("unreadable \(ext) ordinal \(n)")
                        }
                    }
                }
                totals[ext] = s
                if n % 100 == 0 { log("processed \(n) \(Int(now()-start))s") }
            }
            for k in totals.keys.sorted() { log("ingested \(k) \(totals[k]!)") }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "SELECT count(*), count(DISTINCT ref) FROM material_segments", -1, &stmt, nil) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_int(stmt, 1) == probes.count else { throw CocoaError(.fileReadCorruptFile) }
            log("segments \(sqlite3_column_int(stmt,0)) documents \(probes.count) elapsed \(now()-start)")
            sqlite3_reset(stmt)
            let frequency = Dictionary(grouping: probes, by: \.query).mapValues(\.count)
            for (i, probe) in probes.enumerated() {
                let stamp = now()
                let hits = try autoreleasepool { try MaterialSegments.rank([probe.query], db: db, count: 5) }
                times.append(now()-stamp)
                var s = totals[probe.ext]!
                s.attempted += 1
                if !hits.isEmpty { s.anyHit += 1 }
                if hits.first?.ref == probe.ref { s.first += 1 }
                if frequency[probe.query, default: 0] > 1 {
                    s.repeatedProbe += 1
                    if hits.first?.ref == probe.ref { s.repeatedFirst += 1 }
                }
                if let hit = hits.first(where: { $0.ref == probe.ref }) {
                    s.top5 += 1
                    if hit.start <= probe.middle && probe.middle < hit.end { s.midpointHit += 1 }
                }
                totals[probe.ext] = s
                if i % 100 == 0 || i < 5 { log("ranked \(i) \(Int(now()-start))s first \(totals.values.reduce(0) { $0 + $1.first })") }
            }
            for k in totals.keys.sorted() { log("\(k) \(totals[k]!)") }
            times.sort()
            if !times.isEmpty { log("rank seconds p50 \(times[times.count/2]) p95 \(times[times.count*95/100]) max \(times.last!)") }
            log("total seconds \(now()-start)")
            var resource = rusage()
            if getrusage(RUSAGE_SELF, &resource) == 0 { log("peak RSS bytes \(resource.ru_maxrss)") }
            guard !probes.isEmpty, totals.values.allSatisfy({
                $0.input == $0.imported && $0.failed == 0 && $0.windows == $0.indexed &&
                $0.indexed + $0.images + $0.noLayer + $0.restricted == $0.imported && $0.attempted == $0.indexed && $0.anyHit == $0.attempted
            }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }.value
    }
}
