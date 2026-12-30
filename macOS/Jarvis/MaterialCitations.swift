import Foundation

extension DreamPass {
    /// The MCP child has only the lines it returned. Before accepting its
    /// receipt, compare each quotation and inline line span to the immutable
    /// original and this attempt's actual half-open Character ranges.
    func verifyMaterialCitations(_ args: Object, evidence: [String], index: DreamDeltaIndex,
                                 ranges: [String: [[Int]]]) throws {
        let invalid = DreamCompletion.Problem.invalid_receipt
        let quotes = args["evidenceQuotes"] as? [Object] ?? []
        var texts = [String: String]()
        var exposed = [String: [[Int]]]()
        func bind(_ key: String) throws -> DreamEvidence {
            guard let row = index.row(key), materialScope.contains(row.ref),
                  let spans = ranges[row.ref], !spans.isEmpty else { throw invalid }
            texts[key] = row.text
            exposed[key] = spans
            return row
        }
        for id in evidence { _ = try bind(id) }
        for quote in quotes {
            guard let key = quote["ref"] as? String ?? evidence.first,
                  let literal = quote["quote"] as? String, !literal.isEmpty else { throw invalid }
            let row = try bind(key)
            var allowed = DreamHistory.mergeIntervals(exposed[key] ?? [])
            if let location = quote["location"] as? String, location.hasPrefix("L") {
                guard let lines = DreamV4Guards.parseLineSpec(location) else { throw invalid }
                let starts = DreamV4Index.lineOffsets(in: row.text)
                let windows = try lines.map { lo, hi -> [Int] in
                    guard lo >= 1, hi >= lo, hi < starts.count else { throw invalid }
                    return [starts[lo - 1], starts[hi]]
                }
                allowed = allowed.flatMap { span in
                    windows.map { [max($0[0], span[0]), min($0[1], span[1])] }
                }
            }
            guard allowed.contains(where: { span in
                guard span[0] < span[1], span[1] <= row.text.count else { return false }
                let start = row.text.index(row.text.startIndex, offsetBy: span[0])
                let end = row.text.index(start, offsetBy: span[1] - span[0])
                return row.text.range(of: literal, options: .literal, range: start..<end) != nil
            }) else { throw invalid }
        }
        let fields = ["body", "appendBody", "detail", "summary", "text"].compactMap { args[$0] as? String }
        let body = fields.joined(separator: "\n")
        for (key, _) in DreamV4Guards.parseCitationSpans(body) { _ = try bind(key) }
        if DreamV4Guards.verifyExposedCitations(body: body, evidenceQuotes: quotes,
            exposedRanges: exposed, docTexts: texts) != nil { throw invalid }
    }
}
