import Foundation
import SQLite3

/// Only canonical text, document ordinal and the unmodified question cross
/// stdin. The Python scorer retains gold offsets and all expected answers.
enum FrozenReadback {
    static func run() throws {
        struct Request: Decodable {
            let documents: Int
            let questions: [String]
        }
        struct Score: Encodable {
            var windows = [[Int]]()
            var milliseconds = 0
        }
        struct Document: Decodable {
            let id: Int
            let title: String
            let body: String
        }
        func next<T: Decodable>() throws -> T {
            guard let line = readLine() else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(T.self, from: Data(line.utf8))
        }

        let request: Request = try next()
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(":memory:", &handle) == SQLITE_OK, let db = handle else { throw MemoryTools.Issue.unavailable }
        try MaterialSegments.create(db)
        var docs = [String: String]()
        for _ in 0..<request.documents {
            try autoreleasepool {
                let doc: Document = try next()
                let key = String(doc.id)
                let row = DreamEvidence(ref: key, source: MaterialDream.source, date: .distantPast,
                                        title: doc.title, text: doc.body, mine: nil)
                try MaterialSegments.add(row, to: db)
                docs[key] = doc.body
            }
        }
        for question in request.questions {
            try autoreleasepool {
                let before = Date()
                var score = Score()
                for hit in try MaterialSegments.rank([String(question.prefix(200))], db: db, count: 5) {
                    guard let body = docs[hit.ref], let id = Int(hit.ref) else { throw MemoryTools.Issue.unavailable }
                    let row = DreamEvidence(ref: hit.ref, source: MaterialDream.source, date: .distantPast,
                                            title: "", text: body, mine: nil)
                    guard let page = try MaterialDream.window(row, query: "", offset: hit.windowStart, size: MaterialSegments.Hit.windowSize),
                          let raw = page["text"] as? String else { throw MemoryTools.Issue.unavailable }
                    let start = body.index(body.startIndex, offsetBy: hit.windowStart)
                    let lo = body.unicodeScalars.distance(from: body.unicodeScalars.startIndex, to: start)
                    let hi = lo + raw.unicodeScalars.count
                    guard raw.utf8.elementsEqual(body[start...].prefix(raw.count).utf8) else { throw MemoryTools.Issue.invalidArguments }
                    score.windows.append([id, lo, hi])
                }
                score.milliseconds = Int(Date().timeIntervalSince(before) * 1000)
                print(String(decoding: try JSONEncoder().encode(score), as: UTF8.self))
            }
        }
    }
}
