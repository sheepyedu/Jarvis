import Foundation

/// Pure-Swift MemoraX Dreaming V4.0 discovery, indexing, windowing, and guardrail engine.
enum DreamV4Index {
    static let indexTextCap = 64_000
    static let anomalyMinChars = 12_000
    static let defaultEvidenceWindowChars = 8_000
    static let maxEvidenceWindowChars = 12_000

    struct AnomalyWindow: Codable, Equatable, Sendable {
        let docID: String
        let ref: String
        let title: String
        let score: Double
        let offset: Int
        let startLine: Int
        let endLine: Int
        let snippet: String
        let signals: [String: Double] // surprisal, script, density, lexical
    }

    struct LinkedSourceHit: Codable, Equatable, Sendable {
        let docID: String
        let ref: String
        let title: String
        let matchLine: Int           // 1-based line number of highest-IDF term cluster
        let matchOffset: Int         // exact character offset in doc text
        let score: Double
        let preview: String
    }

    struct TableColumnHint: Codable, Equatable, Sendable {
        let line: Int
        let sheet: String
        let pairs: [(String, String)]

        enum CodingKeys: String, CodingKey { case line, sheet, pairs }

        init(line: Int, sheet: String, pairs: [(String, String)]) {
            self.line = line
            self.sheet = sheet
            self.pairs = pairs
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            line = try c.decode(Int.self, forKey: .line)
            sheet = try c.decode(String.self, forKey: .sheet)
            let raw = try c.decode([[String]].self, forKey: .pairs)
            pairs = raw.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(line, forKey: .line)
            try c.encode(sheet, forKey: .sheet)
            try c.encode(pairs.map { [$0.0, $0.1] }, forKey: .pairs)
        }

        static func == (lhs: TableColumnHint, rhs: TableColumnHint) -> Bool {
            lhs.line == rhs.line && lhs.sheet == rhs.sheet
                && lhs.pairs.count == rhs.pairs.count
                && zip(lhs.pairs, rhs.pairs).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        }

        func formatted() -> String {
            let body = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: " | ")
            return sheet.isEmpty ? "L\(line): \(body)" : "L\(line) [\(sheet)]: \(body)"
        }
    }

    struct WindowSlice: Sendable {
        let text: String             // exact raw slice (CRLF-safe, never splits \r\n)
        let numberedText: String     // L<n>: ... numbered lines for citation accuracy
        let startOffset: Int
        let endOffset: Int           // exclusive char offset
        let startLine: Int           // 1-based inclusive
        let endLine: Int             // 1-based inclusive
        let totalChars: Int
        let nextOffset: Int?
        let tableHints: [String]
    }

    // MARK: - Compiled Regexes (cached once, Swift 5 safe)

    private static let reToken = try! NSRegularExpression(
        pattern: #"[\u3400-\u9fff]+|[a-z0-9][a-z0-9_\-]+|(?<![a-z0-9])[a-z](?![a-z0-9])"#
    )
    private static let reValue = try! NSRegularExpression(
        pattern: #"([+-]?\d+(?:[.,/]\d+)*(?:[a-z]+/\d+(?:\.\d+)?)?[%‰]?)([a-z]*)"#
    )
    private static let reQueryTerm = try! NSRegularExpression(
        pattern: #"[\u3400-\u9fff]{2,}|[a-z0-9][a-z0-9_\-\.%]{1,}"#
    )
    private static let reNumDate = try! NSRegularExpression(
        pattern: #"(?:[$€£¥￥]\s*\d|\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d+(?:[.,/]\d+)*\s*[%‰]|[+-]?\d+(?:\.\d+)+)"#
    )
    private static let reIdent = try! NSRegularExpression(
        pattern: #"(?:[A-Z]{2,}[_-][A-Za-z0-9_-]+|[a-z]+_[a-z0-9_]+|[A-Z][a-z]+[A-Z][A-Za-z0-9]*|https?://\S+)"#
    )
    private static let reStruct = try! NSRegularExpression(
        pattern: #"(?:^#{1,6}\s|\||\t|^[A-Za-z\u4e00-\u9fff][\w\u4e00-\u9fff -]{0,24}:\s)"#,
        options: [.anchorsMatchLines]
    )
    private static let reTokASCII = try! NSRegularExpression(pattern: #"[a-z][a-z0-9_-]{2,}"#)
    private static let reLinkWord = try! NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9_-]{2,}|[\u3400-\u9fff]+"#)
    private static let reAlphaSub = try! NSRegularExpression(pattern: #"[a-z]{4,}"#)
    private static let reSheetHdr = try! NSRegularExpression(pattern: #"^## Sheet:\s*(.+)$"#, options: [.anchorsMatchLines])
    private static let reCellSheet = try! NSRegularExpression(
        pattern: #"^\[([^\]\n]{1,80})\] (?=[A-Z]+[0-9]+=)"#,
        options: [.anchorsMatchLines]
    )
    private static let reCellCoord = try! NSRegularExpression(
        pattern: #"(^|\t)[A-Z]+[0-9]+="#,
        options: [.anchorsMatchLines]
    )
    private static let reCellPair = try! NSRegularExpression(pattern: #"(?:^|\t)([A-Z]+)([0-9]+)=([^\t]*)"#)
    private static let reMdSep = try! NSRegularExpression(
        pattern: #"^\s*\|?[\s:]*-{2,}[\s:]*(?:\|[\s:]*-{2,}[\s:]*)+\|?\s*$"#
    )
    private static let rePlainMsg = try! NSRegularExpression(
        pattern: #"^\s*\[?(\d{4}-\d\d-\d\d(?:[ T]\d\d:\d\d(?::\d\d(?:\.\d+)?)?(?:Z|[+-]\d\d:?\d\d)?)?)\]?\s*[-|]?\s*\[?(user|assistant|agent|human|system)\]?\s*[:|>]\s*(\S.*)"#,
        options: [.caseInsensitive]
    )
    private static let reSpeakerLine = try! NSRegularExpression(
        pattern: #"^\s*([A-Za-z0-9_.\-]{1,24})\s*:\s+(\S.*)$"#
    )
    private static let reWhitespace = try! NSRegularExpression(pattern: #"\s+"#)

    private static let skipLogRoles: Set<String> = [
        "tool", "tool_result", "tool_output", "tool_call", "tool_use", "function", "function_call",
        "stderr", "stdout", "debug", "trace", "metric", "heartbeat", "ping", "session", "meta",
        "status", "healthcheck",
    ]
    private static let messageTypes: Set<String> = [
        "user", "assistant", "agent", "human", "system", "message",
        "user_message", "assistant_message", "agent_message", "chat_message",
    ]
    private static let compactRoles: [String: String] = [
        "user": "U", "human": "U", "user_message": "U",
        "assistant": "A", "agent": "A", "assistant_message": "A", "agent_message": "A",
        "system": "S", "message": "M", "chat_message": "M",
    ]

    // MARK: - Helpers

    @inline(__always)
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3400...0x9FFF).contains(v)
    }

    @inline(__always)
    private static func isLineBreak(_ ch: Character) -> Bool {
        ch == "\n" || ch == "\r\n" || ch == "\r"
    }

    private static func normalizeNFKCLower(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return text.lowercased()
        }
        return text.precomposedStringWithCompatibilityMapping
            .lowercased()
            .replacingOccurrences(of: "−", with: "-")
    }

    private static func hexUTF8(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.utf8.count * 2)
        let digits: [UInt8] = Array("0123456789abcdef".utf8)
        for byte in text.utf8 {
            out.append(Character(UnicodeScalar(digits[Int(byte >> 4)])))
            out.append(Character(UnicodeScalar(digits[Int(byte & 0x0F)])))
        }
        return out
    }

    private static func collapseWhitespace(_ text: String) -> String {
        let ns = text as NSString
        return reWhitespace.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitLinesRaw(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = [String]()
        var current = ""
        for ch in text {
            if isLineBreak(ch) {
                lines.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty || (text.last.map { !isLineBreak($0) } ?? false) {
            lines.append(current)
        }
        return lines
    }

    private static func round4(_ v: Double) -> Double { (v * 10_000.0).rounded() / 10_000.0 }
    private static func round6(_ v: Double) -> Double { (v * 1_000_000.0).rounded() / 1_000_000.0 }

    private static func valueTokens(_ normalizedText: String) -> [String] {
        let ns = normalizedText as NSString
        let matches = reValue.matches(in: normalizedText, range: NSRange(location: 0, length: ns.length))
        var out = [String]()
        out.reserveCapacity(matches.count * 2)
        for m in matches {
            let core = ns.substring(with: m.range(at: 1))
            let unit = ns.substring(with: m.range(at: 2))
            if !unit.isEmpty {
                out.append("num" + hexUTF8(core + unit))
            }
            let isPureDecimal = !core.isEmpty && core.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
            if !unit.isEmpty || !isPureDecimal || core.count == 1 {
                out.append("num" + hexUTF8(core))
            }
        }
        return out
    }

    private static func isExactValueQuery(_ normalizedQuery: String) -> Bool {
        let ns = normalizedQuery as NSString
        guard ns.length > 0,
              let m = reValue.firstMatch(in: normalizedQuery, range: NSRange(location: 0, length: ns.length))
        else { return false }
        return m.range.location == 0 && m.range.length == ns.length
    }

    private static func quoteFTS(_ token: String) -> String {
        "\"" + token.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: - 1. FTS5 Tokenizer & Query Builder

    /// 1. Exact numeric/decimal/percent/ratio + CJK bigram + ASCII FTS5 tokenizer.
    static func tokenizeFTS(_ text: String) -> String {
        let norm = normalizeNFKCLower(text)
        guard !norm.isEmpty else { return "" }
        let ns = norm as NSString
        let matches = reToken.matches(in: norm, range: NSRange(location: 0, length: ns.length))
        var out = [String]()
        out.reserveCapacity(matches.count * 2)
        for m in matches {
            let seg = ns.substring(with: m.range)
            if let first = seg.unicodeScalars.first, isCJK(first) {
                let chars = Array(seg)
                if chars.count > 1 {
                    for i in 0..<(chars.count - 1) {
                        out.append(String([chars[i], chars[i + 1]]))
                    }
                } else {
                    out.append(seg)
                }
            } else {
                out.append(seg)
            }
        }
        out.append(contentsOf: valueTokens(norm))
        return out.joined(separator: " ")
    }

    static func ftsTerms(_ query: String) -> [String] {
        let trimmed = normalizeNFKCLower(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return [] }
        let raw: [String]
        if isExactValueQuery(trimmed) {
            let vt = valueTokens(trimmed)
            raw = vt.isEmpty ? tokenizeFTS(trimmed).split(separator: " ").map(String.init) : vt
        } else {
            raw = tokenizeFTS(trimmed).split(separator: " ").map(String.init)
        }
        var seen = Set<String>()
        var dedup = [String]()
        for tok in raw where !tok.isEmpty && seen.insert(tok).inserted {
            dedup.append(tok)
            if dedup.count >= 20 { break }
        }
        return dedup
    }

    /// Fast query term tokenization matching `tokenizeFTS` (strict AND for short/exact queries).
    static func ftsQuery(_ query: String) -> String {
        let terms = ftsTerms(query)
        guard !terms.isEmpty else { return "" }
        return terms.map(quoteFTS).joined(separator: " ")
    }

    /// Relaxed OR query for multi-term natural-language queries (>2 tokens, non-numeric),
    /// letting SQLite FTS5 BM25 rank documents matching the most query terms first.
    static func ftsQueryRelaxed(_ query: String) -> String {
        let trimmed = normalizeNFKCLower(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !trimmed.isEmpty, !isExactValueQuery(trimmed) else { return "" }
        let terms = ftsTerms(trimmed)
        guard terms.count >= 2 else { return "" }
        return terms.map(quoteFTS).joined(separator: " OR ")
    }

    // MARK: - 2. Content-Type Aware Smart Preview

    private static func packSegments(_ parts: [String], maxLen: Int) -> String {
        guard maxLen > 0 else { return "" }
        var cleaned = [String]()
        for part in parts {
            let norm = collapseWhitespace(part)
            if !norm.isEmpty && !cleaned.contains(norm) {
                cleaned.append(norm)
            }
        }
        guard !cleaned.isEmpty else { return "" }
        if cleaned.count == 1 {
            let p = cleaned[0]
            if p.count <= maxLen { return p }
            return maxLen >= 2 ? String(p.prefix(maxLen - 1)).trimmingCharacters(in: .whitespaces) + "…" : String(p.prefix(maxLen))
        }
        let sep = " | "
        let avail = max(cleaned.count, maxLen - sep.count * (cleaned.count - 1))
        var quotas = [Int: Int]()
        var rem = Set(0..<cleaned.count)
        var left = avail
        while !rem.isEmpty {
            let share = max(1, left / rem.count)
            let fit = rem.filter { cleaned[$0].count <= share }
            if fit.isEmpty {
                for i in rem { quotas[i] = share }
                break
            }
            for i in fit {
                quotas[i] = cleaned[i].count
                left -= cleaned[i].count
            }
            rem.subtract(fit)
        }
        var outParts = [String]()
        for (i, p) in cleaned.enumerated() {
            let q = quotas[i] ?? 1
            if p.count > q {
                if q >= 2 {
                    outParts.append(String(p.prefix(q - 1)).trimmingCharacters(in: .whitespaces) + "…")
                } else {
                    outParts.append(String(p.prefix(q)))
                }
            } else {
                outParts.append(p)
            }
        }
        let joined = outParts.joined(separator: sep)
        if joined.count <= maxLen { return joined }
        return maxLen >= 2
            ? String(joined.prefix(maxLen - 1)).trimmingCharacters(in: .whitespaces) + "…"
            : String(joined.prefix(maxLen))
    }

    private static func cleanCellCoords(_ text: String) -> String {
        let ns1 = text as NSString
        let s1 = reCellSheet.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns1.length), withTemplate: "")
        let ns2 = s1 as NSString
        return reCellCoord.stringByReplacingMatches(in: s1, range: NSRange(location: 0, length: ns2.length), withTemplate: "$1")
    }

    private static func sampleLinesSpread(_ full: String, maxPerRegion: Int = 24) -> [String] {
        let chars = Array(full)
        if chars.count <= 48_000 {
            let lines = splitLinesRaw(full).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if lines.count <= maxPerRegion * 3 { return lines }
            let midStart = max(maxPerRegion, (lines.count - maxPerRegion) / 2)
            return Array(lines.prefix(maxPerRegion))
                + Array(lines[midStart..<min(lines.count, midStart + maxPerRegion)])
                + Array(lines.suffix(maxPerRegion))
        }
        let headStr = String(chars.prefix(16_000))
        let head = Array(splitLinesRaw(headStr).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(maxPerRegion))
        let midPos = max(16_000, (chars.count - 8_000) / 2)
        let midStr = String(chars[midPos..<min(chars.count, midPos + 8_000)])
        var midRaw = splitLinesRaw(midStr)
        if midRaw.count > 2 { midRaw = Array(midRaw.dropFirst().dropLast()) }
        let mid = Array(midRaw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(maxPerRegion))
        let tailStr = String(chars.suffix(16_000))
        var tailRaw = splitLinesRaw(tailStr)
        if tailRaw.count > 1 { tailRaw = Array(tailRaw.dropFirst()) }
        let tail = Array(tailRaw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.suffix(maxPerRegion))
        return head + mid + tail
    }

    private static func compactRole(_ role: String) -> String {
        let trimmed = role.trimmingCharacters(in: .whitespacesAndNewlines)
        return compactRoles[trimmed.lowercased()] ?? String(trimmed.prefix(12))
    }

    private static func extractFirstJSONMessage(_ obj: Any, inheritedRole: String = "", depth: Int = 0) -> (String, String)? {
        guard depth <= 4 else { return nil }
        if let arr = obj as? [Any] {
            for item in arr.prefix(16) {
                if let found = extractFirstJSONMessage(item, inheritedRole: inheritedRole, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }
        guard let dict = obj as? [String: Any] else { return nil }
        var role = inheritedRole
        let namedRole = (dict["role"] as? String ?? "").lowercased()
        let kind = (dict["type"] as? String ?? "").lowercased()
        if messageTypes.contains(namedRole) {
            role = namedRole
        } else if let speaker = (dict["speaker"] ?? dict["sender"]) as? String,
                  !speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            role = String(speaker.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        } else if messageTypes.contains(kind) {
            role = kind
        }
        for key in ["message", "text", "content", "payload", "data", "messages", "events"] {
            guard let val = dict[key] else { continue }
            if !role.isEmpty, let str = val as? String {
                let t = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return (role, t) }
            } else if val is [String: Any] || val is [Any] {
                if let found = extractFirstJSONMessage(val, inheritedRole: role, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    private static func extractLogEntry(_ line: String) -> String? {
        let ln = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ln.isEmpty else { return nil }
        if ln.hasPrefix("{") {
            guard let data = ln.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return nil }
            let nested = (obj["payload"] as? [String: Any]) ?? (obj["data"] as? [String: Any]) ?? [:]
            var roles = Set<String>()
            var types = Set<String>()
            for d in [obj, nested] {
                for k in ["role", "speaker", "sender", "stream", "level"] {
                    if let v = d[k] {
                        roles.insert("\(v)".trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                    }
                }
                if let v = d["type"] {
                    types.insert("\(v)".trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                }
            }
            if !roles.isDisjoint(with: skipLogRoles) || !types.isDisjoint(with: skipLogRoles) {
                return nil
            }
            if obj["stderr"] != nil && !["message", "content", "text", "summary"].contains(where: { obj[$0] != nil }) {
                return nil
            }
            if let (r, body) = extractFirstJSONMessage(obj) {
                return "\(compactRole(r)): \(body)"
            }
            var bits = [String]()
            for k in ["headline", "title", "subject", "topic", "conclusion", "summary", "text", "content", "message", "note"] {
                if let s = obj[k] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty {
                        bits.append("\(k)=\(String(t.prefix(60)))")
                        if bits.count >= 3 { break }
                    }
                }
            }
            return bits.isEmpty ? nil : bits.joined(separator: " | ")
        }
        let ns = ln as NSString
        let range = NSRange(location: 0, length: ns.length)
        if let m = rePlainMsg.firstMatch(in: ln, range: range) {
            let role = ns.substring(with: m.range(at: 2))
            if skipLogRoles.contains(role.lowercased()) { return nil }
            let body = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(compactRole(role)): \(body)"
        }
        if let m = reSpeakerLine.firstMatch(in: ln, range: range) {
            let speaker = ns.substring(with: m.range(at: 1))
            if skipLogRoles.contains(speaker.lowercased()) { return nil }
            let body = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(compactRole(speaker)): \(body)"
        }
        let low = ln.lowercased()
        for prefix in ["[stderr]", "[debug]", "[trace]", "stderr:", "debug:", "trace:", "[heartbeat]", "heartbeat:"] {
            if low.hasPrefix(prefix) { return nil }
        }
        return ln
    }

    /// 2. Content-type aware smart preview (JSONL/chat logs, spreadsheets/tables, long prose head+mid+tail).
    static func smartPreview(text: String, source: String, title: String, maxLen: Int = 180) -> String {
        let full = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !full.isEmpty, maxLen > 0 else { return "" }
        let ext = URL(fileURLWithPath: title).pathExtension.lowercased()
        let headProbe = String(full.prefix(4096))
        let isMultiline = full.contains(where: isLineBreak)
        let probeLines = Array(splitLinesRaw(headProbe).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(16))

        // 1. JSONL / conversational logs
        let hasPlainChat = isMultiline && probeLines.prefix(8).contains { ln in
            let ns = ln as NSString
            return rePlainMsg.firstMatch(in: ln, range: NSRange(location: 0, length: ns.length)) != nil
        }
        let isLogSource = ["codex", "claude", "orca", "antigravity", "jarvis"].contains(source.lowercased())
        let isJsonlOrLog = ext == "jsonl" || ext == "ndjson"
            || (isMultiline && headProbe.hasPrefix("{"))
            || hasPlainChat
            || (isLogSource && isMultiline && probeLines.prefix(8).contains { ln in
                let ns = ln as NSString
                return reSpeakerLine.firstMatch(in: ln, range: NSRange(location: 0, length: ns.length)) != nil
            })
        if isJsonlOrLog {
            let candLines = sampleLinesSpread(full, maxPerRegion: 24)
            let entries = candLines.compactMap(extractLogEntry)
            if !entries.isEmpty {
                let picked: [String]
                if entries.count <= 2 {
                    picked = entries
                } else {
                    picked = [entries[0], entries[(entries.count - 1) / 2], entries[entries.count - 1]]
                }
                return packSegments(picked, maxLen: maxLen)
            }
            let rawPicks = candLines.count >= 2 ? [candLines[0], candLines[candLines.count - 1]] : Array(candLines.prefix(1))
            var bitsOut = [String]()
            for rawLn in rawPicks {
                if let data = rawLn.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    var bits = [String]()
                    for k in ["headline", "title", "subject", "topic", "channel", "date", "type", "role", "text", "content"] {
                        if let v = obj[k], !(v is NSNull) {
                            let s = "\(v)".trimmingCharacters(in: .whitespacesAndNewlines)
                            if !s.isEmpty {
                                bits.append("\(k)=\(String(s.prefix(32)))")
                                if bits.count >= 3 { break }
                            }
                        }
                    }
                    bitsOut.append(bits.isEmpty ? String(rawLn.prefix(maxLen)) : bits.joined(separator: " "))
                } else {
                    bitsOut.append(String(rawLn.prefix(maxLen)))
                }
            }
            return packSegments(bitsOut, maxLen: maxLen)
        }

        // 2. Spreadsheets / Markdown tables
        let headNS = headProbe as NSString
        let hasCellSheet = headProbe.hasPrefix("[") && reCellSheet.firstMatch(in: headProbe, range: NSRange(location: 0, length: headNS.length)) != nil
        let pipeCount = probeLines.filter { ln in ln.filter { $0 == "|" }.count >= 2 }.count
        let isTable = ["xlsx", "xls", "csv", "tsv"].contains(ext)
            || headProbe.contains("## Sheet:")
            || hasCellSheet
            || pipeCount >= 2
        if isTable {
            let fullNS = full as NSString
            var sheets = reSheetHdr.matches(in: full, range: NSRange(location: 0, length: fullNS.length)).map {
                fullNS.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if sheets.isEmpty {
                let capStr = String(full.prefix(64_000))
                let capNS = capStr as NSString
                var seen = Set<String>()
                for m in reCellSheet.matches(in: capStr, range: NSRange(location: 0, length: capNS.length)) {
                    let s = capNS.substring(with: m.range(at: 1))
                    if seen.insert(s).inserted { sheets.append(s) }
                }
            }
            let rawLines = sampleLinesSpread(full, maxPerRegion: 20)
            var sheet2Row = ""
            var seenSheets = 0
            var rows = [String]()
            for ln in rawLines {
                if ln.hasPrefix("## Sheet:") {
                    seenSheets += 1
                    continue
                }
                let cleaned = cleanCellCoords(ln).trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty { continue }
                let cns = cleaned as NSString
                if let sep = reMdSep.firstMatch(in: cleaned, range: NSRange(location: 0, length: cns.length)),
                   sep.range.length == cns.length {
                    continue
                }
                rows.append(cleaned)
                if seenSheets >= 2 && sheet2Row.isEmpty { sheet2Row = cleaned }
            }
            let sheetPrefix = sheets.isEmpty ? "" : "Sheets(\(sheets.prefix(4).joined(separator: ",")))"
            if rows.isEmpty {
                return packSegments([sheetPrefix.isEmpty ? String(full.prefix(maxLen)) : sheetPrefix], maxLen: maxLen)
            }
            let first = sheetPrefix.isEmpty ? rows[0] : "\(sheetPrefix): \(rows[0])"
            let parts: [String]
            if rows.count == 1 {
                parts = [first]
            } else if rows.count == 2 {
                parts = [first, rows[1]]
            } else {
                let midRow = sheet2Row.isEmpty ? rows[rows.count / 2] : sheet2Row
                parts = [first, midRow, rows[rows.count - 1]]
            }
            return packSegments(parts, maxLen: maxLen)
        }

        // 3. Single JSON object
        if ext == "json" || (!isMultiline && headProbe.hasPrefix("{")) {
            let prefix = String(full.prefix(8192))
            if let data = prefix.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                var bits = [String]()
                for k in ["headline", "title", "subject", "topic", "channel", "date", "role", "text", "content", "summary"] {
                    if let s = obj[k] as? String {
                        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty {
                            bits.append("\(k)=\(String(t.prefix(40)))")
                            if bits.count >= 3 { break }
                        }
                    }
                }
                if !bits.isEmpty { return packSegments(bits, maxLen: maxLen) }
            }
        }

        // 4. General prose: verbatim / head+tail / head+mid+tail
        let chars = Array(full)
        if chars.count <= maxLen {
            return packSegments([full], maxLen: maxLen)
        }
        if chars.count <= 2 * maxLen {
            let seg = max(16, (maxLen - 3) / 2)
            let headPart = String(chars.prefix(min(chars.count, seg + 16)))
            var tailNorm = collapseWhitespace(String(chars.suffix(min(chars.count, seg * 2))))
            if tailNorm.count > seg {
                tailNorm = "…" + String(tailNorm.suffix(seg - 1)).trimmingCharacters(in: .whitespaces)
            }
            return packSegments([headPart, tailNorm], maxLen: maxLen)
        }
        let seg = max(16, (maxLen - 6) / 3)
        let headPart = String(chars.prefix(min(chars.count, seg + 16)))
        let midPos = max(seg, (chars.count - seg) / 2)
        let midPart = String(chars[midPos..<min(chars.count, midPos + seg + 16)])
        var tailNorm = collapseWhitespace(String(chars.suffix(min(chars.count, seg * 2))))
        if tailNorm.count > seg {
            tailNorm = "…" + String(tailNorm.suffix(seg - 1)).trimmingCharacters(in: .whitespaces)
        }
        return packSegments([headPart, midPart, tailNorm], maxLen: maxLen)
    }

    // MARK: - 3. Table Column Map Hints

    private static func splitPipeRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func parseCellPairs(_ tail: String) -> [(col: String, rowNum: String, val: String)] {
        let ns = tail as NSString
        return reCellPair.matches(in: tail, range: NSRange(location: 0, length: ns.length)).map { m in
            (
                ns.substring(with: m.range(at: 1)),
                ns.substring(with: m.range(at: 2)),
                ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private static func isMarkdownSep(_ line: String) -> Bool {
        let ns = line as NSString
        guard let m = reMdSep.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return false }
        return m.range.location == 0 && m.range.length == ns.length
    }

    /// 3. Spreadsheet & markdown table column_map hints for a given text window.
    static func renderTableHints(fullText: String, startOffset: Int, endOffset: Int, maxChars: Int = 480) -> [String] {
        guard !fullText.isEmpty, maxChars > 0 else { return [] }
        let chars = Array(fullText)
        let total = chars.count
        let s = min(max(0, startOffset), total)
        let e = min(max(s, endOffset), total)
        guard e > s else { return [] }
        let starts = lineOffsets(in: fullText)
        let firstLine = lineNumber(forOffset: s, lineStarts: starts)
        let spanText = String(chars[s..<e])
        let spanLines = splitLinesRaw(spanText)
        guard !spanLines.isEmpty else { return [] }

        var hints = [String]()
        var used = 0
        func appendHint(_ hint: TableColumnHint) -> Bool {
            guard hints.count < 12, !hint.pairs.isEmpty else { return false }
            var line = hint.formatted()
            if line.count > 150 { line = String(line.prefix(149)) + "…" }
            let cost = line.count + (hints.isEmpty ? 0 : 1)
            if used + cost > maxChars && !hints.isEmpty { return false }
            if used + cost > maxChars { line = String(line.prefix(maxChars)) }
            hints.append(line)
            used += line.count + 1
            return true
        }

        // 1. Cell-coordinate TSV rows: [Sheet] A1=Header\tB1=Header
        var cellHeaders = [String: [String: String]]()
        if s > 0 && spanLines.prefix(8).contains(where: { $0.contains("\t") && $0.contains("] ") }) {
            let prevLines = splitLinesRaw(String(chars[0..<s])).suffix(200)
            for prev in prevLines {
                guard prev.contains("\t"), let idx = prev.range(of: "] ") else { continue }
                let sheet = String(prev[..<idx.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "[ \t"))
                let tail = String(prev[idx.upperBound...])
                let pairs = parseCellPairs(tail)
                if pairs.count >= 2 && cellHeaders[sheet] == nil {
                    var map = [String: String]()
                    for p in pairs { map[p.col] = p.val }
                    cellHeaders[sheet] = map
                }
            }
        }
        for (idx, ln) in spanLines.enumerated() {
            guard ln.contains("\t"), let sep = ln.range(of: "] ") else { continue }
            let sheet = String(ln[..<sep.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "[ \t"))
            let tail = String(ln[sep.upperBound...])
            let pairs = parseCellPairs(tail)
            guard pairs.count >= 2 else { continue }
            if cellHeaders[sheet] == nil {
                var map = [String: String]()
                for p in pairs { map[p.col] = p.val }
                cellHeaders[sheet] = map
            } else if let hdr = cellHeaders[sheet] {
                let kv = pairs.prefix(8).map { p -> (String, String) in
                    let h = hdr[p.col].flatMap { $0.isEmpty ? nil : $0 } ?? p.col
                    return (h, p.val)
                }
                if !appendHint(TableColumnHint(line: firstLine + idx, sheet: sheet, pairs: kv)) { break }
            }
        }
        if !hints.isEmpty { return hints }

        // 2. Markdown pipe tables
        var mdHeaders: [String]? = nil
        if s > 0 && spanLines[0].contains("|") {
            let prevLines = Array(splitLinesRaw(String(chars[0..<s])).suffix(200))
            if prevLines.count >= 2 {
                for j in stride(from: prevLines.count - 1, through: 1, by: -1) {
                    if !prevLines[j].contains("|") { break }
                    if isMarkdownSep(prevLines[j]) && prevLines[j - 1].contains("|") {
                        let cand = splitPipeRow(prevLines[j - 1])
                        if cand.count >= 2 { mdHeaders = cand }
                        break
                    }
                }
            }
        }
        var i = 0
        while i < spanLines.count {
            let ln = spanLines[i]
            if i + 1 < spanLines.count && ln.contains("|") && isMarkdownSep(spanLines[i + 1]) {
                let cand = splitPipeRow(ln)
                if cand.count >= 2 {
                    mdHeaders = cand
                    i += 2
                    continue
                }
            }
            if let hdrs = mdHeaders {
                if !ln.contains("|") || isMarkdownSep(ln) {
                    if ln.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !ln.contains("|") {
                        mdHeaders = nil
                    }
                    i += 1
                    continue
                }
                let vals = splitPipeRow(ln)
                if vals.count >= 2 {
                    let kv = vals.prefix(8).enumerated().map { c, v -> (String, String) in
                        let h = (c < hdrs.count && !hdrs[c].isEmpty) ? hdrs[c] : "C\(c + 1)"
                        return (h, v)
                    }
                    if !appendHint(TableColumnHint(line: firstLine + i, sheet: "", pairs: kv)) { break }
                }
            }
            i += 1
        }
        if !hints.isEmpty { return hints }

        // 3. Sheet-headed tab/pipe tables (## Sheet: <name>)
        var activeSheet = ""
        var sheetHeaders: [String]? = nil
        var sheetDelim = ""
        if s > 0 {
            for prev in splitLinesRaw(String(chars[0..<s])).suffix(200).reversed() {
                if prev.hasPrefix("## Sheet:") {
                    activeSheet = String(prev.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }
        for (idx, ln) in spanLines.enumerated() {
            let stripped = ln.trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped.hasPrefix("## Sheet:") {
                activeSheet = String(stripped.dropFirst(9)).trimmingCharacters(in: .whitespacesAndNewlines)
                sheetHeaders = nil
                sheetDelim = ""
                continue
            }
            guard !activeSheet.isEmpty, !stripped.isEmpty else { continue }
            let delim = stripped.contains("\t") ? "\t" : (stripped.contains("|") ? "|" : "")
            guard !delim.isEmpty else { continue }
            let parts = delim == "\t"
                ? stripped.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                : splitPipeRow(stripped)
            guard parts.count >= 2 else { continue }
            if sheetHeaders == nil {
                sheetHeaders = parts
                sheetDelim = delim
            } else if delim == sheetDelim, let hdrs = sheetHeaders {
                let kv = parts.prefix(8).enumerated().map { c, v -> (String, String) in
                    let h = (c < hdrs.count && !hdrs[c].isEmpty) ? hdrs[c] : "C\(c + 1)"
                    return (h, v)
                }
                if !appendHint(TableColumnHint(line: firstLine + idx, sheet: activeSheet, pairs: kv)) { break }
            }
        }
        return hints
    }

    // MARK: - 4. 5-Signal Language-Agnostic Anomaly Detector

    private static func robustZ(_ vals: [Double], floorScale: Double) -> [Double] {
        let m = vals.count
        guard m > 0 else { return [] }
        let sv = vals.sorted()
        let med = sv[m / 2]
        let mad = vals.map { abs($0 - med) }.sorted()[m / 2]
        let variance = vals.reduce(0.0) { $0 + ($1 - med) * ($1 - med) } / Double(m)
        let std = sqrt(variance)
        let scale = max(mad * 1.4826, std * 0.5, floorScale)
        return vals.map { max(0.0, ($0 - med) / scale) }
    }

    /// 4. 5-signal language-agnostic interior anomaly detector (surprisal + script + structural/numeric density + rare-term TF-IDF + peak suppression).
    static func detectAnomalies(text: String, docID: String, ref: String, title: String, maxWindows: Int = 6) -> [AnomalyWindow] {
        let chars = Array(text)
        let total = chars.count
        guard total > anomalyMinChars, maxWindows > 0 else { return [] }

        let bsize = 128
        let m = (total + bsize - 1) / bsize
        var blocks = [String]()
        blocks.reserveCapacity(m)
        var blens = [Int]()
        blens.reserveCapacity(m)
        for i in stride(from: 0, to: total, by: bsize) {
            let end = min(total, i + bsize)
            blocks.append(String(chars[i..<end]))
            blens.append(end - i)
        }

        // Signal 1: Character surprisal contrast
        var charCounts = [Character: Int]()
        charCounts.reserveCapacity(256)
        for ch in chars { charCounts[ch, default: 0] += 1 }
        let invTotal = 1.0 / Double(total)
        var weights = [Character: Double]()
        weights.reserveCapacity(charCounts.count)
        for (ch, cnt) in charCounts { weights[ch] = -log2(Double(cnt) * invTotal) }

        var pw = [Double](repeating: 0.0, count: m + 1)
        var pn = [Int](repeating: 0, count: m + 1)
        for k in 0..<m {
            let lo = k * bsize
            let hi = min(total, lo + bsize)
            var sumW = 0.0
            for idx in lo..<hi { sumW += weights[chars[idx]] ?? 0.0 }
            pw[k + 1] = pw[k] + sumW
            pn[k + 1] = pn[k] + blens[k]
        }
        let bgRad = max(1, 8192 / bsize)
        var surpC = [Double](repeating: 0.0, count: m)
        for k in 0..<m {
            let ll = max(0, k - 1), hl = min(m, k + 2)
            let lb = max(0, k - bgRad), hb = min(m, k + bgRad + 1)
            let locAvg = (pw[hl] - pw[ll]) / Double(max(1, pn[hl] - pn[ll]))
            let bgAvg = (pw[hb] - pw[lb]) / Double(max(1, pn[hb] - pn[lb]))
            surpC[k] = locAvg - bgAvg
        }

        // Signals 2, 3, 4 per block
        var pcjk = [Int](repeating: 0, count: m + 1)
        var plat = [Int](repeating: 0, count: m + 1)
        var pdig = [Int](repeating: 0, count: m + 1)
        var pnl = [Int](repeating: 0, count: m + 1)
        var pdens = [Double](repeating: 0.0, count: m + 1)
        var btoks = [Set<String>]()
        btoks.reserveCapacity(m)
        var df = [String: Int]()

        for k in 0..<m {
            let blk = blocks[k]
            var cjkCount = 0
            var latCount = 0
            var digCount = 0
            var nlCount = 0
            var cjkRun = [Character]()
            var ts = Set<String>()

            func flushCJK() {
                if cjkRun.count >= 2 {
                    for i in 0..<(cjkRun.count - 1) {
                        ts.insert(String([cjkRun[i], cjkRun[i + 1]]))
                    }
                }
                cjkRun.removeAll(keepingCapacity: true)
            }

            let lo = k * bsize
            let hi = min(total, lo + bsize)
            for idx in lo..<hi {
                let ch = chars[idx]
                if isLineBreak(ch) {
                    nlCount += 1
                    flushCJK()
                } else if let sc = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
                    let v = sc.value
                    if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                        cjkCount += 1
                        cjkRun.append(ch)
                    } else {
                        flushCJK()
                        if (65...90).contains(v) || (97...122).contains(v) {
                            latCount += 1
                        } else if (48...57).contains(v) {
                            digCount += 1
                        }
                    }
                } else {
                    flushCJK()
                }
            }
            flushCJK()

            let ns = blk as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            let numCnt = reNumDate.numberOfMatches(in: blk, range: fullRange)
            let identCnt = reIdent.numberOfMatches(in: blk, range: fullRange)
            let structCnt = reStruct.numberOfMatches(in: blk, range: fullRange)
            let densVal = Double(numCnt) * 1.3 + Double(identCnt) * 1.4 + Double(structCnt) * 1.0

            let lowBlk = blk.lowercased()
            let lowNS = lowBlk as NSString
            for match in reTokASCII.matches(in: lowBlk, range: NSRange(location: 0, length: lowNS.length)) {
                ts.insert(lowNS.substring(with: match.range))
            }
            btoks.append(ts)
            for t in ts { df[t, default: 0] += 1 }

            pcjk[k + 1] = pcjk[k] + cjkCount
            plat[k + 1] = plat[k] + latCount
            pdig[k + 1] = pdig[k] + digCount
            pnl[k + 1] = pnl[k] + nlCount
            pdens[k + 1] = pdens[k] + densVal
        }

        let rareCap = max(3, Int(Double(m) * 0.05))
        var idf = [String: Double]()
        for (t, c) in df where c <= rareCap {
            idf[t] = pow(log((Double(m) + 1.0) / (Double(c) + 1.0)), 1.5)
        }

        var scrC = [Double](repeating: 0.0, count: m)
        var densC = [Double](repeating: 0.0, count: m)
        var lexC = [Double](repeating: 0.0, count: m)
        for k in 0..<m {
            let ll = max(0, k - 1), hl = min(m, k + 2)
            let lb = max(0, k - bgRad), hb = min(m, k + bgRad + 1)
            let ln = Double(max(1, pn[hl] - pn[ll]))
            let bn = Double(max(1, pn[hb] - pn[lb]))
            scrC[k] = abs(Double(pcjk[hl] - pcjk[ll]) / ln - Double(pcjk[hb] - pcjk[lb]) / bn)
                + abs(Double(plat[hl] - plat[ll]) / ln - Double(plat[hb] - plat[lb]) / bn)
                + abs(Double(pdig[hl] - pdig[ll]) / ln - Double(pdig[hb] - pdig[lb]) / bn)
            let nlShift = abs(Double(pnl[hl] - pnl[ll]) / ln - Double(pnl[hb] - pnl[lb]) / bn)
            let locD = (pdens[hl] - pdens[ll]) / ln * 100.0
            let bgD = (pdens[hb] - pdens[lb]) / bn * 100.0
            densC[k] = max(0.0, locD - bgD) + 30.0 * nlShift

            var wt = Set<String>()
            for j in ll..<hl { wt.formUnion(btoks[j]) }
            if !wt.isEmpty {
                let sumIDF = wt.reduce(0.0) { $0 + (idf[$1] ?? 0.0) }
                lexC[k] = sumIDF / sqrt(Double(wt.count))
            }
        }

        let zs = robustZ(surpC.map { max(0.0, $0) }, floorScale: 0.25)
        let zr = robustZ(scrC, floorScale: 0.15)
        let zd = robustZ(densC, floorScale: 0.8)
        let zl = robustZ(lexC, floorScale: 1.5)

        struct Candidate {
            let score: Double
            let center: Int
            let surp: Double
            let script: Double
            let dens: Double
            let lex: Double
        }

        var scored = [Candidate]()
        for k in 0..<m {
            let center = k * bsize + bsize / 2
            guard center >= 256 && center <= total - 256 else { continue }
            let winStart = max(0, center - 192)
            let winEnd = min(total, center + 192)
            let winStr = String(chars[winStart..<winEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard winStr.count >= 32 && Set(winStr).count >= 10 else { continue }
            let peakMax = max(max(zs[k], zr[k]), max(zd[k], zl[k]))
            let comb = zs[k] + zr[k] + 0.85 * zd[k] + zl[k] + 0.5 * peakMax
            if comb >= 2.2 {
                scored.append(Candidate(score: comb, center: center, surp: zs[k], script: zr[k], dens: zd[k], lex: zl[k]))
            }
        }
        scored.sort { $0.score == $1.score ? $0.center < $1.center : $0.score > $1.score }

        var peaks = [Candidate]()
        for item in scored {
            if peaks.allSatisfy({ abs(item.center - $0.center) >= 1024 }) {
                peaks.append(item)
                if peaks.count >= maxWindows { break }
            }
        }
        guard !peaks.isEmpty else { return [] }

        let starts = lineOffsets(in: text)
        let radius = 256
        return peaks.map { p in
            let start = max(0, p.center - radius)
            let end = min(total, p.center + radius)
            let startLine = lineNumber(forOffset: start, lineStarts: starts)
            let endLine = lineNumber(forOffset: max(start, end - 1), lineStarts: starts)
            var snippet = collapseWhitespace(String(chars[start..<end]))
            if snippet.count > 320 {
                snippet = String(snippet.prefix(319)).trimmingCharacters(in: .whitespaces) + "…"
            }
            return AnomalyWindow(
                docID: docID,
                ref: ref,
                title: title,
                score: round4(p.score),
                offset: start,
                startLine: startLine,
                endLine: endLine,
                snippet: snippet,
                signals: [
                    "surprisal": round4(p.surp),
                    "script": round4(p.script),
                    "density": round4(p.dens),
                    "lexical": round4(p.lex),
                ]
            )
        }
    }

    // MARK: - 5. >64K Tail Block Scanner

    private static func queryTerms(_ normalizedQuery: String) -> [String] {
        let ns = normalizedQuery as NSString
        var seen = Set<String>()
        var out = [String]()
        for m in reQueryTerm.matches(in: normalizedQuery, range: NSRange(location: 0, length: ns.length)) {
            let t = ns.substring(with: m.range)
            if seen.insert(t).inserted {
                out.append(t)
                if out.count >= 12 { break }
            }
        }
        return out
    }

    /// 5. >64K tail block scanner with 640-char overlapping blocks & exact 1-based line / offset resolution.
    static func scanTail(text: String, queries: [String], limit: Int = 4) -> [(line: Int, offset: Int, score: Double, snippet: String)] {
        guard limit > 0 else { return [] }
        let chars = Array(text)
        let total = chars.count
        guard total > indexTextCap else { return [] }

        var normalizedQueries = [String]()
        var seenQ = Set<String>()
        for q in queries {
            let nq = normalizeNFKCLower(q.trimmingCharacters(in: .whitespacesAndNewlines))
            if !nq.isEmpty && seenQ.insert(nq).inserted { normalizedQueries.append(nq) }
        }
        guard !normalizedQueries.isEmpty else { return [] }

        var phrases = [String]()
        var seenP = Set<String>()
        var queryValueChecks = [String: Set<String>]()
        for nq in normalizedQueries {
            let isVal = isExactValueQuery(nq)
            if isVal {
                let vt = Set(valueTokens(nq))
                if !vt.isEmpty { queryValueChecks[nq] = vt }
            }
            if nq.count >= 2 && seenP.insert(nq).inserted { phrases.append(nq) }
            if !isVal {
                for t in queryTerms(nq) where t.count >= 2 && seenP.insert(t).inserted {
                    phrases.append(t)
                }
            }
        }
        if phrases.isEmpty {
            phrases = normalizedQueries
        }

        // Scan tail starting 128 chars before indexTextCap in 640-char overlapping blocks (step 512)
        // so phrases straddling the 64K FTS5 boundary or block boundaries are never missed.
        let tailBase = max(0, indexTextCap - 128)
        let tailLen = total - tailBase
        let blockSize = 640
        let blockStep = 512
        var totals = [String: Int]()

        struct BlockHit {
            let blockIndex: Int
            let rawPos: Int
            let found: Set<String>
            let exactFull: Bool
            let allTerms: Bool
        }
        var blockHits = [BlockHit]()
        var blkIdx = 0
        var relStart = 0
        while relStart < tailLen {
            let relEnd = min(tailLen, relStart + blockSize)
            let rawStart = tailBase + relStart
            let rawEnd = tailBase + relEnd
            let rawBlock = String(chars[rawStart..<rawEnd])
            let normBlock = normalizeNFKCLower(rawBlock)
            let sameLen = normBlock.count == rawBlock.count

            var found = Set<String>()
            var bestLocalPos: Int? = nil
            var exactFull = false
            for phrase in phrases {
                if let range = normBlock.range(of: phrase) {
                    if let requiredVToks = queryValueChecks[phrase] {
                        let blockVToks = Set(valueTokens(normBlock))
                        if !requiredVToks.isSubset(of: blockVToks) { continue }
                    }
                    found.insert(phrase)
                    totals[phrase, default: 0] += 1
                    if normalizedQueries.contains(phrase) { exactFull = true }
                    if bestLocalPos == nil {
                        if sameLen {
                            let charDist = normBlock.distance(from: normBlock.startIndex, to: range.lowerBound)
                            bestLocalPos = rawStart + charDist
                        } else {
                            // Length-changing NFKC fallback: resolve exact raw line start inside the block.
                            var lineOff = rawStart
                            var lineStart = rawStart
                            var matchedLineOff: Int? = nil
                            for idx in rawStart..<rawEnd {
                                if isLineBreak(chars[idx]) || idx == rawEnd - 1 {
                                    let segEnd = idx + 1
                                    let segNorm = normalizeNFKCLower(String(chars[lineStart..<segEnd]))
                                    if segNorm.contains(phrase) {
                                        matchedLineOff = lineStart
                                        break
                                    }
                                    lineStart = segEnd
                                }
                                lineOff = idx
                            }
                            _ = lineOff
                            bestLocalPos = matchedLineOff ?? rawStart
                        }
                    }
                }
            }
            if !found.isEmpty, let pos = bestLocalPos {
                let allTerms = normalizedQueries.contains { nq in
                    let qts = queryTerms(nq)
                    return found.contains(nq) || (!qts.isEmpty && qts.allSatisfy { found.contains($0) })
                }
                blockHits.append(BlockHit(blockIndex: blkIdx, rawPos: pos, found: found, exactFull: exactFull, allTerms: allTerms))
            }
            if relEnd >= tailLen { break }
            relStart += blockStep
            blkIdx += 1
        }
        guard !blockHits.isEmpty else { return [] }

        let nBlocks = Double(blockHits.count)
        let scored = blockHits.map { hit -> (tier: Int, score: Double, hit: BlockHit) in
            var idfSum = 0.0
            for w in hit.found {
                let c = Double(max(1, totals[w] ?? 1))
                idfSum += log1p(nBlocks / c) * log1p(Double(w.count))
            }
            if hit.exactFull {
                let maxQLen = normalizedQueries.filter { hit.found.contains($0) }.map(\.count).max() ?? 2
                idfSum += 2.0 * log1p(Double(maxQLen))
            }
            let tier = (hit.exactFull || hit.allTerms) ? 1 : 0
            return (tier, max(0.05, idfSum), hit)
        }.sorted { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier > rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.hit.rawPos < rhs.hit.rawPos
        }

        let starts = lineOffsets(in: text)
        var out = [(line: Int, offset: Int, score: Double, snippet: String)]()
        var acceptedOffsets = [Int]()
        for item in scored {
            let rawPos = item.hit.rawPos
            if acceptedOffsets.contains(where: { abs($0 - rawPos) < 256 }) { continue }
            acceptedOffsets.append(rawPos)
            let lineNum = lineNumber(forOffset: rawPos, lineStarts: starts)
            let snipLo = max(tailBase, rawPos - 80)
            let snipHi = min(total, rawPos + 240)
            var snippet = collapseWhitespace(String(chars[snipLo..<snipHi]))
            if snippet.count > 320 { snippet = String(snippet.prefix(319)) + "…" }
            out.append((line: lineNum, offset: rawPos, score: round4(item.score), snippet: snippet))
            if out.count >= limit { break }
        }
        return out
    }

    // MARK: - 5b. Compact Matched-Line Snippet & Bucket/Duplicate Source Classifier

    struct MatchedSnippet: Sendable {
        let slice: WindowSlice
        let matchLine: Int
        let matchOffset: Int
        let matchScore: Double
    }

    /// Locate the highest-relevance match line across the entire document (head or tail)
    /// and return a CRLF-safe compact window centered around it (<= maxChars).
    static func matchedSnippet(text: String, queries: [String], maxChars: Int = 1200) -> MatchedSnippet {
        let total = text.count
        guard total > 0 else {
            let empty = readWindow(text: text, offset: 0, startLine: 1, maxChars: max(400, maxChars), includeTableHints: false)
            return MatchedSnippet(slice: empty, matchLine: 1, matchOffset: 0, matchScore: 0)
        }
        var phrases = [String]()
        var terms = [String]()
        var seenP = Set<String>(), seenT = Set<String>()
        for raw in queries {
            let q = normalizeNFKCLower(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !q.isEmpty else { continue }
            if seenP.insert(q).inserted { phrases.append(q) }
            let ns = q as NSString
            for m in reQueryTerm.matches(in: q, range: NSRange(location: 0, length: ns.length)) {
                let t = ns.substring(with: m.range)
                if t.count >= 2 && seenT.insert(t).inserted { terms.append(t) }
            }
            if let first = q.unicodeScalars.first, isCJK(first) {
                let cs = Array(q)
                if cs.count >= 2 {
                    for i in 0..<min(cs.count - 1, 16) {
                        let bg = String([cs[i], cs[i + 1]])
                        if seenT.insert(bg).inserted { terms.append(bg) }
                    }
                }
            }
        }
        if total <= maxChars {
            let full = readWindow(text: text, offset: 0, startLine: 1, maxChars: max(400, total), includeTableHints: true)
            let norm = normalizeNFKCLower(text)
            var score = 0.0
            var bestOff = 0
            for p in phrases where norm.contains(p) {
                score += 6.0 + log1p(Double(p.count))
                if bestOff == 0, let r = norm.range(of: p) {
                    bestOff = min(total - 1, norm.distance(from: norm.startIndex, to: r.lowerBound))
                }
            }
            for t in terms.prefix(20) where norm.contains(t) { score += 1.5 }
            let starts = lineOffsets(in: text)
            let ml = lineNumber(forOffset: bestOff, lineStarts: starts)
            return MatchedSnippet(slice: full, matchLine: ml, matchOffset: bestOff, matchScore: round4(score))
        }

        let starts = lineOffsets(in: text)
        let norm = normalizeNFKCLower(text)
        let sameLen = norm.count == total
        var bestPos = 0
        var bestScore = -1.0

        if sameLen {
            // Fast scan by 320-char blocks to find highest phrase + multi-term match position
            var blockScores = [Int: (score: Double, pos: Int)]()
            for p in phrases {
                let w = 6.0 + log1p(Double(p.count))
                var cur = norm.startIndex
                var curOff = 0
                var hits = 0
                while cur < norm.endIndex && hits < 16, let r = norm.range(of: p, range: cur..<norm.endIndex) {
                    let pos = curOff + norm.distance(from: cur, to: r.lowerBound)
                    let bk = pos / 320
                    if let prev = blockScores[bk] {
                        blockScores[bk] = (prev.score + w, prev.pos)
                    } else {
                        blockScores[bk] = (w, pos)
                    }
                    hits += 1
                    let jump = min(total, (bk + 1) * 320)
                    if jump > pos {
                        cur = norm.index(r.lowerBound, offsetBy: jump - pos)
                        curOff = jump
                    } else if r.lowerBound < norm.endIndex {
                        cur = norm.index(after: r.lowerBound)
                        curOff = pos + 1
                    } else { break }
                }
            }
            for t in terms.prefix(16) {
                let w = 1.5 + 0.3 * log1p(Double(t.count))
                var cur = norm.startIndex
                var curOff = 0
                var hits = 0
                while cur < norm.endIndex && hits < 12, let r = norm.range(of: t, range: cur..<norm.endIndex) {
                    let pos = curOff + norm.distance(from: cur, to: r.lowerBound)
                    let bk = pos / 320
                    if let prev = blockScores[bk] {
                        blockScores[bk] = (prev.score + w, prev.pos)
                    } else {
                        blockScores[bk] = (w, pos)
                    }
                    hits += 1
                    let jump = min(total, (bk + 1) * 320)
                    if jump > pos {
                        cur = norm.index(r.lowerBound, offsetBy: jump - pos)
                        curOff = jump
                    } else if r.lowerBound < norm.endIndex {
                        cur = norm.index(after: r.lowerBound)
                        curOff = pos + 1
                    } else { break }
                }
            }
            for (_, v) in blockScores {
                if v.score > bestScore || (v.score == bestScore && v.pos < bestPos) {
                    bestScore = v.score
                    bestPos = v.pos
                }
            }
        } else {
            let chars = Array(text)
            let lineCount = max(1, starts.count - 1)
            for li in 0..<lineCount {
                let lo = starts[li], hi = starts[li + 1]
                let lnNorm = normalizeNFKCLower(String(chars[lo..<hi]))
                var sc = 0.0
                for p in phrases where lnNorm.contains(p) { sc += 6.0 + log1p(Double(p.count)) }
                for t in terms.prefix(16) where lnNorm.contains(t) { sc += 1.5 }
                if sc > bestScore {
                    bestScore = sc
                    bestPos = lo
                }
            }
        }

        let matchLine = lineNumber(forOffset: bestPos, lineStarts: starts)
        // Start a couple of lines before the matched line so headers/context stay visible
        let contextStartLine = max(1, matchLine - 3)
        let slice = readWindow(
            text: text,
            offset: 0,
            startLine: contextStartLine,
            maxChars: max(400, maxChars),
            includeTableHints: true
        )
        return MatchedSnippet(
            slice: slice,
            matchLine: matchLine,
            matchOffset: bestPos,
            matchScore: round4(max(0.0, bestScore))
        )
    }

    struct SourceClassification: Sendable {
        let bucketByRef: [String: String]     // "structured" | "compact" | "large" | "dup_copy"
        let dupGroupByRef: [String: String]   // "" if unique, else "d1".."dK"
        let dupCountByRef: [String: Int]      // 1 if unique, else cluster size
        let dupRepRefs: [String]              // 1 representative ref per near-duplicate cluster
        let bucketCounts: [String: Int]
    }

    static func isStructuredContent(source: String, title: String, text: String) -> Bool {
        let src = source.lowercased()
        let lowerTitle = title.lowercased()
        if src == "sheets" || lowerTitle.hasSuffix(".xlsx") || lowerTitle.hasSuffix(".xls")
            || lowerTitle.hasSuffix(".csv") || lowerTitle.hasSuffix(".tsv")
            || lowerTitle.hasSuffix(".jsonl") || lowerTitle.hasSuffix(".ndjson") {
            return true
        }
        let head = String(text.prefix(2048))
        if head.contains("## Sheet:") { return true }
        let lines = head.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: true)
        if lines.filter({ $0.filter({ $0 == "|" }).count >= 2 }).count >= 3 { return true }
        if lines.count >= 2 && lines.prefix(3).allSatisfy({ $0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }) {
            return true
        }
        return false
    }

    /// Fast O(N) domain-agnostic near-duplicate clustering & bucket classification.
    static func classifySources(_ rows: [DreamEvidence]) -> SourceClassification {
        var bucketByRef = [String: String]()
        var dupGroupByRef = [String: String]()
        var dupCountByRef = [String: Int]()
        bucketByRef.reserveCapacity(rows.count)
        dupGroupByRef.reserveCapacity(rows.count)
        dupCountByRef.reserveCapacity(rows.count)

        // Compute compact content fingerprint (length bucket + normalized head/mid/tail tokens)
        var fpGroups = [String: [String]]()
        var rowByRef = [String: DreamEvidence]()
        for row in rows {
            rowByRef[row.ref] = row
            let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 120 else { continue }
            let chars = Array(trimmed)
            let len = chars.count
            let head = collapseWhitespace(normalizeNFKCLower(String(chars.prefix(180))))
            let midStart = max(0, (len - 120) / 2)
            let mid = collapseWhitespace(normalizeNFKCLower(String(chars[midStart..<min(len, midStart + 120)])))
            let tail = collapseWhitespace(normalizeNFKCLower(String(chars.suffix(120))))
            let fp = "\(len / 200)|\(head.prefix(90))|\(mid.prefix(60))|\(tail.prefix(60))"
            fpGroups[fp, default: []].append(row.ref)
        }

        var dupRepRefs = [String]()
        var clusterIdx = 0
        for (_, members) in fpGroups.sorted(by: { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count > rhs.value.count }
            return (lhs.value.first ?? "") < (rhs.value.first ?? "")
        }) where members.count >= 2 {
            clusterIdx += 1
            let cid = "d\(clusterIdx)"
            let rep = members[0]
            dupRepRefs.append(rep)
            for (idx, ref) in members.enumerated() {
                dupGroupByRef[ref] = cid
                dupCountByRef[ref] = members.count
                if idx > 0 { bucketByRef[ref] = "dup_copy" }
            }
        }

        var counts = [String: Int]()
        for row in rows {
            if dupGroupByRef[row.ref] == nil {
                dupGroupByRef[row.ref] = ""
                dupCountByRef[row.ref] = 1
            }
            if bucketByRef[row.ref] == "dup_copy" {
                counts["dup_copy", default: 0] += 1
                continue
            }
            let b: String
            if dupCountByRef[row.ref, default: 1] >= 2 {
                b = "dup_reps"
            } else if isStructuredContent(source: row.source, title: row.title, text: row.text) {
                b = "structured"
            } else if row.text.count > anomalyMinChars {
                b = "large"
            } else {
                b = "compact"
            }
            bucketByRef[row.ref] = b
            counts[b, default: 0] += 1
        }
        return SourceClassification(
            bucketByRef: bucketByRef,
            dupGroupByRef: dupGroupByRef,
            dupCountByRef: dupCountByRef,
            dupRepRefs: dupRepRefs,
            bucketCounts: counts
        )
    }

    // MARK: - 6. High-IDF Linked Source Discovery

    static func extractLinkTerms(_ text: String) -> Set<String> {
        let norm = text.utf8.allSatisfy({ $0 < 0x80 }) ? text : text.precomposedStringWithCompatibilityMapping
        let ns = norm as NSString
        var out = Set<String>()
        for m in reLinkWord.matches(in: norm, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range)
            if word.utf8.allSatisfy({ $0 < 0x80 }) {
                let low = word.lowercased()
                if low.count >= 3 { out.insert(low) }
                if low.contains("_") || low.contains("-") || low.contains(where: \.isNumber) {
                    let lns = low as NSString
                    for sub in reAlphaSub.matches(in: low, range: NSRange(location: 0, length: lns.length)) {
                        let s = lns.substring(with: sub.range)
                        if s != low { out.insert(s) }
                    }
                }
            } else {
                let chars = Array(word)
                let n = chars.count
                if (2...4).contains(n) { out.insert(word) }
                if n >= 4 {
                    for i in 0...(n - 4) { out.insert(String(chars[i..<(i + 4)])) }
                }
                if n >= 2 {
                    let cap = min(n - 1, 128)
                    for i in 0..<cap { out.insert(String(chars[i..<(i + 2)])) }
                }
            }
        }
        return out
    }

    private static func locateBestMatch(
        text: String,
        terms: Set<String>,
        weight: (String) -> Double
    ) -> (offset: Int, line: Int, preview: String) {
        let ranked = terms.sorted { a, b in
            let wa = weight(a), wb = weight(b)
            if wa != wb { return wa > wb }
            if a.count != b.count { return a.count > b.count }
            return a < b
        }.prefix(10)

        let chars = Array(text)
        let total = chars.count
        let norm = normalizeNFKCLower(text)
        let sameLen = norm.count == total
        var blockHits = [Int: (weight: Double, offset: Int, term: String)]()

        if sameLen {
            for term in ranked {
                let w = weight(term)
                var curIdx = norm.startIndex
                var curPos = 0
                var hits = 0
                while curIdx < norm.endIndex && hits < 12,
                      let found = norm.range(of: term, range: curIdx..<norm.endIndex) {
                    curPos += norm.distance(from: curIdx, to: found.lowerBound)
                    let pos = curPos
                    let bk = pos / 640
                    if let prev = blockHits[bk] {
                        blockHits[bk] = (prev.weight + w, prev.offset, prev.term)
                    } else {
                        blockHits[bk] = (w, pos, term)
                    }
                    hits += 1
                    let nextPos = min(total, (bk + 1) * 640)
                    if nextPos > curPos {
                        curIdx = norm.index(found.lowerBound, offsetBy: nextPos - curPos)
                        curPos = nextPos
                    } else if found.lowerBound < norm.endIndex {
                        curIdx = norm.index(after: found.lowerBound)
                        curPos += 1
                    } else {
                        break
                    }
                }
            }
        } else {
            let starts = lineOffsets(in: text)
            let lineCount = max(1, starts.count - 1)
            for lineIdx in 0..<lineCount {
                let lo = starts[lineIdx]
                let hi = starts[lineIdx + 1]
                guard hi > lo else { continue }
                let nln = normalizeNFKCLower(String(chars[lo..<hi]))
                let bk = lo / 640
                for term in ranked where nln.contains(term) {
                    let w = weight(term)
                    if let prev = blockHits[bk] {
                        blockHits[bk] = (prev.weight + w, prev.offset, prev.term)
                    } else {
                        blockHits[bk] = (w, lo, term)
                    }
                }
            }
        }

        let matchOffset: Int
        if let best = blockHits.values.max(by: { a, b in
            a.weight == b.weight ? a.offset > b.offset : a.weight < b.weight
        }) {
            matchOffset = best.offset
        } else {
            matchOffset = 0
        }

        let starts = lineOffsets(in: text)
        let matchLine = lineNumber(forOffset: matchOffset, lineStarts: starts)
        let snipLo = max(0, matchOffset - 80)
        let snipHi = min(total, matchOffset + 240)
        var preview = collapseWhitespace(String(chars[snipLo..<snipHi]))
        if preview.count > 260 { preview = String(preview.prefix(259)) + "…" }
        return (matchOffset, matchLine, preview)
    }

    /// 6. High-IDF unread linked-source discovery with exact match_line (@L<n>) and match_offset (never blind offset 0).
    static func linkedSources(
        memoryTexts: [String],
        docs: [(id: String, ref: String, title: String, text: String)],
        excludeRefs: Set<String>,
        limit: Int = 5
    ) -> [LinkedSourceHit] {
        guard !memoryTexts.isEmpty, limit > 0, !docs.isEmpty else { return [] }
        var vocab = [String: Int]()
        for text in memoryTexts where !text.isEmpty {
            for t in extractLinkTerms(text) { vocab[t, default: 0] += 1 }
        }
        guard !vocab.isEmpty else { return [] }

        let nonEmpty = docs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else { return [] }
        let nDocs = nonEmpty.count
        let topProbeTerms = vocab.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(32).map(\.key)
        let vocabKeys = Set(vocab.keys)

        var df = [String: Int]()
        var matches = [Int: (hit: Set<String>, termCount: Int)]()
        for (idx, doc) in nonEmpty.enumerated() {
            let chars = Array(doc.text)
            let total = chars.count
            let sample: String
            if total <= 18_000 {
                sample = doc.text
            } else {
                let k = 6_000
                let mid0 = max(k, (total - k) / 2)
                sample = String(chars[0..<k]) + "\n"
                    + String(chars[mid0..<min(total, mid0 + k)]) + "\n"
                    + String(chars[(total - k)..<total])
            }
            let terms = extractLinkTerms(sample)
            var hit = vocabKeys.intersection(terms)
            if total > 18_000 {
                let lowFull = normalizeNFKCLower(doc.text)
                for w in topProbeTerms where !hit.contains(w) && lowFull.contains(w) {
                    hit.insert(w)
                }
            }
            for t in hit { df[t, default: 0] += 1 }
            if !hit.isEmpty && !excludeRefs.contains(doc.ref) && !excludeRefs.contains(doc.id) {
                matches[idx] = (hit, max(1, terms.count))
            }
        }
        guard !matches.isEmpty else { return [] }

        let maxDF = nDocs >= 6 ? max(3, Int(Double(nDocs) * 0.5)) : nDocs
        func weight(_ w: String) -> Double {
            let c = df[w] ?? 0
            guard c > 0 && c <= maxDF else { return 0.0 }
            let idf = log1p(Double(nDocs) / Double(c))
            let tf = min(3.0, log1p(Double(vocab[w] ?? 0)))
            return idf * idf * tf
        }

        var scored = [(idx: Int, score: Double)]()
        for (idx, pair) in matches {
            let rawScore = pair.hit.reduce(0.0) { $0 + weight($1) }
            if rawScore > 0 {
                scored.append((idx, rawScore / Double(pair.termCount)))
            }
        }
        guard !scored.isEmpty else { return [] }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return nonEmpty[lhs.idx].ref < nonEmpty[rhs.idx].ref
        }

        var results = [LinkedSourceHit]()
        var seenRefs = Set<String>()
        for item in scored {
            let doc = nonEmpty[item.idx]
            let found = matches[item.idx]!.hit
            let sig = Set(found.filter { weight($0) > 0 })
            guard !sig.isEmpty, seenRefs.insert(doc.ref).inserted else { continue }
            let located = locateBestMatch(text: doc.text, terms: sig, weight: weight)
            results.append(LinkedSourceHit(
                docID: doc.id,
                ref: doc.ref,
                title: doc.title,
                matchLine: located.line,
                matchOffset: located.offset,
                score: round6(item.score),
                preview: located.preview
            ))
            if results.count >= limit { break }
        }
        return results
    }

    // MARK: - 7. Unified CRLF-Safe Windowing & Fair Budget Allocation

    static func lineOffsets(in text: String) -> [Int] {
        guard !text.isEmpty else { return [0] }
        var starts = [0]
        var idx = 0
        for ch in text {
            idx += 1
            if isLineBreak(ch) {
                starts.append(idx)
            }
        }
        if let last = starts.last, last < idx {
            starts.append(idx)
        }
        return starts
    }

    static func lineNumber(forOffset offset: Int, lineStarts: [Int]) -> Int {
        guard lineStarts.count > 1 else { return 1 }
        let maxLine = lineStarts.count - 1
        var lo = 0
        var hi = lineStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lineStarts[mid] <= offset {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return min(max(1, lo), maxLine)
    }

    /// 7. Unified CRLF-safe window formatter supporting offset OR 1-based startLine.
    static func readWindow(
        text: String,
        offset: Int = 0,
        startLine: Int? = nil,
        maxChars: Int = defaultEvidenceWindowChars,
        includeTableHints: Bool = true
    ) -> WindowSlice {
        let chars = Array(text)
        let total = chars.count
        let starts = lineOffsets(in: text)
        let lineCount = max(1, starts.count - 1)

        let off: Int
        if let sl = startLine {
            let clamped = min(max(1, sl), lineCount)
            off = starts.count > 1 ? starts[clamped - 1] : 0
        } else {
            off = min(max(0, offset), total)
        }

        let cap = max(1, maxChars)
        var end = min(total, off + cap)
        if end < total {
            let searchLo = min(end, off + cap / 2)
            for idx in stride(from: end - 1, through: searchLo, by: -1) {
                if isLineBreak(chars[idx]) {
                    end = idx + 1
                    break
                }
            }
        }

        let rawSlice = off < end ? String(chars[off..<end]) : ""
        let startLineNum = lineNumber(forOffset: off, lineStarts: starts)
        let sliceLines = rawSlice.isEmpty ? [""] : splitLinesRaw(rawSlice)
        let numbered = sliceLines.enumerated().map { idx, ln in
            "L\(startLineNum + idx): \(ln)"
        }.joined(separator: "\n")
        let endLineNum = startLineNum + max(0, sliceLines.count - 1)
        let nextOff: Int? = end < total ? end : nil
        let hints = includeTableHints ? renderTableHints(fullText: text, startOffset: off, endOffset: end) : []

        return WindowSlice(
            text: rawSlice,
            numberedText: numbered,
            startOffset: off,
            endOffset: end,
            startLine: startLineNum,
            endLine: endLineNum,
            totalChars: total,
            nextOffset: nextOff,
            tableHints: hints
        )
    }

    static func fairBudgetAllocate(lengths: [Int], totalCap: Int) -> [Int] {
        guard !lengths.isEmpty else { return [] }
        let clamped = lengths.map { max(0, $0) }
        guard totalCap > 0 else { return Array(repeating: 0, count: clamped.count) }
        let sum = clamped.reduce(0, +)
        if sum <= totalCap { return clamped }

        var alloc = Array(repeating: 0, count: clamped.count)
        var remaining = Set(0..<clamped.count)
        var budget = totalCap
        while !remaining.isEmpty && budget > 0 {
            let share = budget / remaining.count
            let satisfied = remaining.filter { clamped[$0] <= share }
            if satisfied.isEmpty {
                let sortedRem = remaining.sorted()
                let remExtra = budget % sortedRem.count
                for (pos, idx) in sortedRem.enumerated() {
                    alloc[idx] = min(clamped[idx], share + (pos < remExtra ? 1 : 0))
                }
                break
            }
            for idx in satisfied {
                alloc[idx] = clamped[idx]
                budget -= clamped[idx]
            }
            remaining.subtract(satisfied)
        }
        return alloc
    }
}

/// Lazy per-document normalization & term-set cache with fast ASCII path and physical purge on revocation (V4.0 Pitfall #6).
final class DreamNormalizationCache: @unchecked Sendable {
    private let lock = NSLock()
    private var normalizedStore = [String: String]()
    private var linkTermsStore = [String: Set<String>]()

    func normalized(_ text: String, forKey key: String) -> String {
        lock.lock()
        if let hit = normalizedStore[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let computed: String
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            computed = text.lowercased()
        } else {
            computed = text.precomposedStringWithCompatibilityMapping
                .lowercased()
                .replacingOccurrences(of: "−", with: "-")
        }

        lock.lock()
        normalizedStore[key] = computed
        lock.unlock()
        return computed
    }

    func linkTerms(_ text: String, forKey key: String) -> Set<String> {
        lock.lock()
        if let hit = linkTermsStore[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let computed = DreamV4Index.extractLinkTerms(text)

        lock.lock()
        linkTermsStore[key] = computed
        lock.unlock()
        return computed
    }

    func purge(key: String) {
        lock.lock()
        normalizedStore.removeValue(forKey: key)
        linkTermsStore.removeValue(forKey: key)
        lock.unlock()
    }

    func purgeAll() {
        lock.lock()
        normalizedStore.removeAll()
        linkTermsStore.removeAll()
        lock.unlock()
    }
}

/// Hard PDF & V4.0 validators (fine-grained sub-sectors, char budgets, epistemic fact/inference, inline citation spans).
enum DreamV4Guards {
    static let maxDailyDigestChars = 300
    static let maxWeeklyDigestChars = 300
    static let maxSectorOverviewChars = 200
    static let maxProjectSummaryChars = 200
    static let maxProductTechChars = 100

    private static let reCitation = try! NSRegularExpression(pattern: #"\[([^\[\]\n]+):(L[^\]\n]*)\]"#)
    private static let reLineRange = try! NSRegularExpression(pattern: #"^L(\d+)(?:[-–]L?(\d+))?$"#)

    private static let broadUmbrellaSet: Set<String> = [
        "ai", "artificial intelligence", "人工智能", "科技", "硬科技", "先进制造", "先进制造/硬科技", "硬科技/先进制造",
        "企业服务", "企业服务与ai", "企业服务/ai", "企业服务&ai",
        "医疗", "医疗健康", "大健康", "医药", "生物医药",
        "消费", "大消费", "消费品", "新消费",
        "金融", "金融科技", "tmt", "互联网", "移动互联网", "新能源", "制造", "制造业",
        "软件", "硬件", "saas", "technology", "tech", "healthcare", "health",
        "consumer", "finance", "fintech", "manufacturing", "enterprise",
        "enterprise software", "general", "other", "其他", "综合", "未分类",
        "行业", "泛科技", "智能制造",
    ]
    private static let broadSectorSuffixes = [
        "行业", "领域", "赛道", "板块", " sector", " industry", "sector", "industry",
    ]

    private static func normalizeSectorKey(_ name: String) -> String {
        let base = name.precomposedStringWithCompatibilityMapping
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = base.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed
            .replacingOccurrences(of: " / ", with: "/")
            .replacingOccurrences(of: " & ", with: "&")
            .replacingOccurrences(of: " 与 ", with: "与")
    }

    private static func isSingleBroadSector(_ raw: String) -> Bool {
        let key = normalizeSectorKey(raw)
        guard !key.isEmpty else { return false }
        let noSpace = key.replacingOccurrences(of: " ", with: "")
        if broadUmbrellaSet.contains(key) || broadUmbrellaSet.contains(noSpace) { return true }
        for suffix in broadSectorSuffixes where key.hasSuffix(suffix) {
            let stripped = String(key.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            let strippedNoSpace = stripped.replacingOccurrences(of: " ", with: "")
            if !stripped.isEmpty && (broadUmbrellaSet.contains(stripped) || broadUmbrellaSet.contains(strippedNoSpace)) {
                return true
            }
        }
        return false
    }

    /// Rejects broad umbrella sectors ("AI", "科技", "先进制造", "企业服务与AI", "医疗", "消费", etc.).
    static func isBroadUmbrellaSector(_ name: String) -> Bool {
        let key = normalizeSectorKey(name)
        guard !key.isEmpty else { return false }
        if isSingleBroadSector(key) { return true }
        let separators = CharacterSet(charactersIn: "/&+、与和及,，")
        let segments = key.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if segments.count >= 2 && segments.allSatisfy(isSingleBroadSector) { return true }
        return false
    }

    /// Normalizes & validates a sub-sector name; returns "" if empty, throws Rejection if broad umbrella.
    static func validateSubSector(_ name: String, existingSectors: [String] = []) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if isBroadUmbrellaSector(trimmed) {
            throw DreamInspector.Rejection(
                "sector: '\(trimmed)' is too broad an umbrella category. Specify a concrete fine-grained sub-sector (e.g. '工业机器人', 'AI Coding', '具身智能', '合成生物')."
            )
        }
        let targetKey = normalizeSectorKey(trimmed)
        if let canonical = existingSectors.first(where: { normalizeSectorKey($0) == targetKey }) {
            return canonical
        }
        return trimmed
    }

    static func parseLineSpec(_ spec: String) -> [(Int, Int)]? {
        var ranges = [(Int, Int)]()
        for rawPart in spec.split(separator: ",", omittingEmptySubsequences: false) {
            let part = rawPart.trimmingCharacters(in: .whitespaces)
            let ns = part as NSString
            guard !part.isEmpty,
                  let m = reLineRange.firstMatch(in: part, range: NSRange(location: 0, length: ns.length)),
                  m.range.location == 0 && m.range.length == ns.length,
                  let first = Int(ns.substring(with: m.range(at: 1)))
            else { return nil }
            let last: Int
            if m.range(at: 2).location != NSNotFound {
                guard let parsed = Int(ns.substring(with: m.range(at: 2))) else { return nil }
                last = parsed
            } else {
                last = first
            }
            guard first >= 1 && first <= last else { return nil }
            ranges.append((first, last))
        }
        return ranges.isEmpty ? nil : ranges
    }

    /// Parses inline [ref:Lstart-Lend] citations. Returns [(ref, [(startLine, endLine)]?)].
    static func parseCitationSpans(_ text: String) -> [(ref: String, spans: [(Int, Int)]?)] {
        let ns = text as NSString
        return reCitation.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let ref = ns.substring(with: m.range(at: 1))
            let spec = ns.substring(with: m.range(at: 2))
            return (ref: ref, spans: parseLineSpec(spec))
        }
    }

    private static func mergeHalfOpen(_ spans: [[Int]]) -> [(Int, Int)] {
        let cleaned = spans.compactMap { pair -> (Int, Int)? in
            guard pair.count >= 2, pair[0] >= 0, pair[1] > pair[0] else { return nil }
            return (pair[0], pair[1])
        }.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        var merged = [(Int, Int)]()
        for (a, b) in cleaned {
            if let last = merged.last, a <= last.1 {
                merged[merged.count - 1] = (last.0, max(last.1, b))
            } else {
                merged.append((a, b))
            }
        }
        return merged
    }

    private static func gapOffset(_ spans: [(Int, Int)], start: Int, end: Int) -> Int? {
        var cur = start
        for (lo, hi) in spans {
            if lo > cur { break }
            cur = max(cur, hi)
            if cur >= end { return nil }
        }
        return cur < end ? cur : nil
    }

    /// Verifies that all cited line spans and evidenceQuote refs fall within exposed character ranges (Gate A).
    static func verifyExposedCitations(
        body: String,
        evidenceQuotes: [[String: Any]]?,
        exposedRanges: [String: [[Int]]],
        docTexts: [String: String]
    ) -> (ref: String, missingLine: Int, missingOffset: Int)? {
        var citations = parseCitationSpans(body)
        var quoteRefsToVerify = [String]()
        for quote in evidenceQuotes ?? [] {
            guard let rawRef = (quote["ref"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawRef.isEmpty
            else { continue }
            quoteRefsToVerify.append(rawRef)
            if let loc = (quote["location"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !loc.isEmpty {
                if loc.hasPrefix("L") {
                    citations.append((ref: rawRef, spans: parseLineSpec(loc)))
                } else {
                    citations.append(contentsOf: parseCitationSpans(loc))
                }
            }
        }
        // Every quote ref must have non-empty exposed coverage even if location omits "L" (e.g. "第 4 页" or nil).
        for ref in quoteRefsToVerify {
            let merged = mergeHalfOpen(exposedRanges[ref] ?? [])
            if merged.isEmpty {
                return (ref: ref, missingLine: 1, missingOffset: 0)
            }
        }
        guard !citations.isEmpty else { return nil }

        var startsCache = [String: [Int]]()
        for (ref, spans) in citations {
            guard let spans, !spans.isEmpty else {
                return (ref: ref, missingLine: 1, missingOffset: 0)
            }
            let merged = mergeHalfOpen(exposedRanges[ref] ?? [])
            if let docText = docTexts[ref] {
                let starts: [Int]
                if let cached = startsCache[ref] {
                    starts = cached
                } else {
                    starts = DreamV4Index.lineOffsets(in: docText)
                    startsCache[ref] = starts
                }
                let lineCount = max(1, starts.count - 1)
                for (first, last) in spans {
                    if first < 1 || last > lineCount {
                        let safeOff = starts[min(max(0, first - 1), starts.count - 1)]
                        return (ref: ref, missingLine: max(1, first), missingOffset: safeOff)
                    }
                    let lo = starts[first - 1]
                    let hi = starts[last]
                    if let missing = gapOffset(merged, start: lo, end: hi) {
                        let missingLine = DreamV4Index.lineNumber(forOffset: missing, lineStarts: starts)
                        return (ref: ref, missingLine: missingLine, missingOffset: missing)
                    }
                }
            } else if merged.isEmpty {
                return (ref: ref, missingLine: spans[0].0, missingOffset: 0)
            }
        }
        return nil
    }

    /// Truncates gracefully or validates char budgets for generated synthesis fields.
    static func clamp(_ text: String, maxChars: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxChars > 0 else { return "" }
        if trimmed.count <= maxChars { return trimmed }
        if maxChars == 1 { return String(trimmed.prefix(1)) }
        return String(trimmed.prefix(maxChars - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}

/// Physical revocation & suspension coordinator (V4.0 Gate E).
@MainActor enum DreamRevocation {
    /// Physically removes revoked source references from records & history, scrubs derived records'
    /// exposed content/citations, pushes surviving co-exposed refs into history.repairQueue,
    /// bumps mutationVersion, and purges normalization caches.
    private static func bareRef(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = trimmed.lastIndex(of: "#") {
            let tail = String(trimmed[trimmed.index(after: hash)...])
            if !tail.isEmpty { return tail }
        }
        return trimmed
    }

    static func revokeSource(
        ref: String,
        app: JarvisStore,
        library: MemoryStore,
        history: inout DreamHistory,
        cache: DreamNormalizationCache? = nil
    ) throws -> (scrubbedRecords: Int, enqueuedRepairs: [String]) {
        let cleanRef = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRef.isEmpty else { throw MemoryTools.Issue.invalidArguments }
        let cleanBare = bareRef(cleanRef)

        // Pre-check store & transaction health before mutating any state.
        guard !DreamTransaction.hasPending(home: app.home) else { throw DreamTransaction.Failure.pending }
        guard !library.error, library.matchesSavedLibrary() else { throw AssistantEdits.Failure.stale }

        var nextHistory = history
        var revokedAfter = nextHistory.heldRefs ?? []
        revokedAfter.insert(cleanRef)
        if cleanBare != cleanRef { revokedAfter.insert(cleanBare) }
        let revokedBareSet = Set(revokedAfter.map(bareRef))

        func isRevokedOrSame(_ candidate: String) -> Bool {
            let t = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return false }
            let b = bareRef(t)
            return t == cleanRef || t == cleanBare || b == cleanBare
                || revokedAfter.contains(t) || revokedBareSet.contains(b)
        }

        func isSuspendedRef(_ candidate: String) -> Bool {
            let b = bareRef(candidate)
            return nextHistory.isSuspended(candidate) || nextHistory.isSuspended(b)
        }

        var collateral = Set<String>()
        var collateralBareSeen = Set<String>()
        var scrubbedRecords = 0
        var updatedRows = library.allRecords
        let now = Date()

        for i in updatedRows.indices {
            let row = updatedRows[i]
            let evIDs = row.evidenceIDs
            let exposed = row.exposedSources ?? []
            let quoteRefs = (row.evidenceQuotes ?? []).compactMap(\.ref)
            let trailRefs = row.evidenceTrail ?? []
            let allRefs = Set(evIDs).union(exposed).union(quoteRefs).union(trailRefs)
            let matched = allRefs.contains(where: { r in
                let b = bareRef(r)
                return r == cleanRef || r == cleanBare || b == cleanBare
            }) || row.source.contains(cleanRef) || (!cleanBare.isEmpty && row.source.contains(cleanBare))
            guard matched else { continue }

            for other in allRefs {
                let t = other.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, !isRevokedOrSame(t), !isSuspendedRef(t) else { continue }
                let b = bareRef(t)
                if collateralBareSeen.insert(b).inserted {
                    collateral.insert(t)
                }
            }

            var scrubbed = row
            scrubbed.body = ""
            scrubbed.fields = [:]
            scrubbed.evidenceQuotes = nil
            scrubbed.evidenceTrail = nil
            scrubbed.exposedSources = nil
            scrubbed.derivedFrom = nil
            scrubbed.projectProfile = nil
            scrubbed.originNotes = nil
            if let existingLog = scrubbed.changeLog, !existingLog.isEmpty {
                scrubbed.changeLog = existingLog.map { entry in
                    MemoryChangeEntry(
                        id: entry.id,
                        at: entry.at,
                        kind: entry.kind,
                        actor: entry.actor,
                        summary: "[redacted]",
                        before: nil,
                        after: nil,
                        source: nil
                    )
                }
            }
            scrubbed.source = "[revoked]"
            scrubbed.frozenAt = scrubbed.frozenAt ?? now
            scrubbed.appendChange(MemoryChangeEntry(
                at: now,
                kind: .updated,
                actor: .dreaming,
                summary: "Source revoked; derived content physically scrubbed"
            ))
            updatedRows[i] = scrubbed
            scrubbedRecords += 1
        }

        nextHistory.heldRefs = revokedAfter
        nextHistory.seen.removeValue(forKey: cleanRef)
        nextHistory.coveredSpans?.removeValue(forKey: cleanRef)
        nextHistory.suspendedRefs?.remove(cleanRef)
        if cleanBare != cleanRef {
            nextHistory.seen.removeValue(forKey: cleanBare)
            nextHistory.coveredSpans?.removeValue(forKey: cleanBare)
            nextHistory.suspendedRefs?.remove(cleanBare)
        }
        nextHistory.clearRepair(Set([cleanRef, cleanBare]))

        // Scrub revoked ref from dailyDigests & sectorOverviews.
        if var digests = nextHistory.dailyDigests {
            for (day, existingDigest) in digests {
                var digest = existingDigest
                var changed = false
                digest.keyEvents = digest.keyEvents.compactMap { ev in
                    if ev.refs.contains(where: isRevokedOrSame) {
                        changed = true
                        return nil
                    }
                    return ev
                }
                if changed { digests[day] = digest }
            }
            nextHistory.dailyDigests = digests
        }
        if var sectors = nextHistory.sectorOverviews {
            for (name, existingSector) in sectors {
                var sec = existingSector
                let filtered = sec.evidenceRefs.filter { !isRevokedOrSame($0) }
                if filtered.count != sec.evidenceRefs.count {
                    sec.evidenceRefs = filtered
                    sectors[name] = sec
                }
            }
            nextHistory.sectorOverviews = sectors
        }

        let enqueuedRepairs = collateral.sorted()
        if !enqueuedRepairs.isEmpty {
            nextHistory.enqueueRepair(enqueuedRepairs)
        }
        _ = nextHistory.bumpMutationVersion()

        // Persist history FIRST so revocation tombstones & repair queue are durable before UI pending items.
        try nextHistory.save(app.home)

        if scrubbedRecords > 0 {
            let priorEditFlag = library.editingThroughAssistant
            library.editingThroughAssistant = true
            defer { library.editingThroughAssistant = priorEditFlag }
            guard library.commitConsolidation(updatedRows) else {
                try? history.save(app.home)
                throw AssistantEdits.Failure.storage
            }
        }

        history = nextHistory
        if !enqueuedRepairs.isEmpty {
            for repairRef in enqueuedRepairs {
                library.enqueuePendingChange(PendingMemoryChange(
                    recordID: nil,
                    title: "撤权连带待复核",
                    category: nil,
                    actionKind: .repairNeeded,
                    at: now,
                    sourceRef: repairRef
                ))
            }
        }

        cache?.purge(key: cleanRef)
        if cleanBare != cleanRef { cache?.purge(key: cleanBare) }
        return (scrubbedRecords: scrubbedRecords, enqueuedRepairs: enqueuedRepairs)
    }

    /// Reversibly hides or restores a source ref and bumps mutationVersion.
    static func suspendSource(
        ref: String,
        suspended: Bool,
        history: inout DreamHistory
    ) -> Int {
        history.setSuspended(ref, suspended: suspended)
        return history.bumpMutationVersion()
    }
}
