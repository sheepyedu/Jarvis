import Foundation

extension MemoryRecord {
    var sourceReferences: Set<String> {
        var refs = Set(evidenceIDs)
        refs.formUnion((exposedSources ?? []).compactMap(DreamHistory.bare))
        refs.formUnion((evidenceQuotes ?? []).compactMap(\.ref).compactMap(DreamHistory.bare))
        refs.formUnion((derivedFrom ?? []).compactMap(DreamHistory.bare))
        refs.formUnion(privateReminder?.dreamRefs ?? [])
        refs.formUnion(source.matches(of: #/\b[0-9a-f]{24}\b/#).map { String($0.0) })
        return refs
    }

    /// Individual, stable source locators. Keep the short primary label readable even
    /// after hundreds of updates. Never trim a locator halfway through an identifier.
    mutating func retainCitations(from previous: MemoryRecord? = nil, recovery: [MemoryRecord] = []) {
        guard
            source.contains("Dreaming · ") || previous?.dreamManaged == true || dreamManaged == true
                || recovery.contains(where: { !$0.evidenceIDs.isEmpty })
        else { return }
        var encountered = Set<String>()
        var tokens = [String]()
        let inputs = recovery + [previous].compactMap { $0 } + [self]
        for row in inputs {
            let lines = (row.source + "\n" + row.body).components(separatedBy: "\n")
            for line in (row.evidenceTrail ?? []) + lines
            where line.contains("Dreaming · ") || line.contains("#") || line.count == 24 {
                for found in line.matches(of: #/(?:(?:[a-z0-9-]+)#)?\b[0-9a-f]{24}\b/#) {
                    let key = String(found.0.suffix(24))
                    if encountered.insert(key).inserted { tokens.append(String(found.0)) }
                }
            }
        }
        guard !tokens.isEmpty else { return }
        evidenceTrail = tokens
        let shown = Array(tokens.prefix(6)).joined(separator: ", ")
        let stamp = occurred?.formatted(.iso8601)
        let prefix = stamp.map { "Dreaming · " + $0 + " · " } ?? "Dreaming · "
        source = prefix + shown
        body = readingBody
    }
}

extension JournalTodo {
    static func provenanceRefs(_ source: String) -> [String] {
        guard source.hasPrefix("Dreaming · ") else { return [] }
        return source.matches(of: #/\b[0-9a-f]{24}\b/#).map { String($0.0) }
    }

    /// TodoFact uses the full digest. The timeline uses the first 12 bytes of
    /// the same source/key digest. A synthetic task mirror has a different key
    /// and must resolve through its explicit task link instead.
    var dreamRefs: [String] {
        var refs = [DreamInputs.reference("todos", id.uuidString)]
        if let finished, dreamManaged != true, dreamFinished != finished {
            refs.append(DreamInputs.reference("todos", id.uuidString + ":done"))
        }
        for proof in proofs ?? [] {
            if proof.appID == "jarvis" {
                refs += Self.provenanceRefs(proof.summary)
            } else if proof.id.wholeMatch(of: #/[0-9a-f]{64}|[0-9a-f]{24}/#) != nil {
                refs.append(String(proof.id.prefix(24)))
            }
        }
        return refs
    }
}
