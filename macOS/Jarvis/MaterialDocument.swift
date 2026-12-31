import AppKit
import PDFKit
import zlib
import libxml2

/// Extract from the verified copy in memory. No Office automation, formula
/// evaluation, linked resources, HTML rendering or files unpacked to disk.
enum MaterialDocument {
    enum Problem: Error { case unsupported, malformed, tooLarge, noText }

    static let extensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "html", "htm", "xml", "yaml", "yml", "log",
        "docx", "xlsx", "pptx", "pdf", "rtf", "eml"
    ]

    static func read(_ data: Data, ext: String) throws -> String {
        guard extensions.contains(ext) else { throw Problem.unsupported }
        guard data.count <= 128 << 20 else { throw Problem.tooLarge }
        let body: String
        switch ext {
        case "eml":
            body = try mailBody(data)
        case "pdf":
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else { throw Problem.noText }
            var pages = [String]()
            var any = false
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation()
                // PDFKit can emit zero glyphs inside otherwise valid text. Strip them
                // before line screening so they cannot split a sensitive marker.
                let text = pdf.page(at: index)?.string?.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { any = true }
                pages.append("[Page \(index + 1)]\n" + (text.isEmpty ? "[no extractable text]" : text))
            }
            guard any else { throw Problem.noText }
            body = pages.joined(separator: "\n")
        case "htm", "html":
            guard let raw = String(data: data, encoding: .utf8), !raw.contains("<!ENTITY"),
                  !raw.contains("\0") else { throw Problem.malformed }
            body = try visibleHTML(data)
        case "rtf":
            guard let value = NSAttributedString(rtf: data, documentAttributes: nil) else { throw Problem.malformed }
            body = value.string
        case "docx", "xlsx", "pptx":
            body = try OfficeParts(data).text(ext)
        default:
            let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
            guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { throw Problem.malformed }
            body = text
        }
        guard !body.contains("\0"), let safe = MaterialDream.excerpt(body) else { throw Problem.noText }
        return safe
    }

    // A clipped export may end mid-tag or mid-attribute. Recover display text
    // with the system HTML parser; never resolve resources or load a web view.
    private static func visibleHTML(_ data: Data) throws -> String {
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NONET.rawValue |
            HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
        guard let doc = data.withUnsafeBytes({ bytes in
            htmlReadMemory(bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count), nil, "UTF-8", Int32(options))
        }) else { throw Problem.malformed }
        defer { xmlFreeDoc(doc) }
        let hidden: Set<String> = ["head", "script", "style", "noscript", "template", "iframe", "object"]
        let blocks: Set<String> = ["p", "br", "hr", "div", "section", "article", "blockquote", "pre",
                                   "tr", "li", "table", "h1", "h2", "h3", "h4", "h5", "h6"]
        var output = ""
        func newline() {
            if !output.isEmpty && !output.hasSuffix("\n") { output.append("\n") }
        }
        func visit(_ start: xmlNodePtr?, depth: Int) throws {
            guard depth <= 256 else { throw Problem.tooLarge }
            var node = start
            while let current = node {
                try Task.checkCancellation()
                let item = current.pointee
                node = item.next
                if item.type == XML_TEXT_NODE, let content = item.content {
                    output += String(cString: content)
                } else if item.type == XML_ELEMENT_NODE, let name = item.name {
                    let tag = String(cString: name).lowercased()
                    if hidden.contains(tag) { continue }
                    let block = blocks.contains(tag)
                    if block { newline() }
                    try visit(item.children, depth: depth + 1)
                    if block { newline() }
                    if tag == "td" || tag == "th" { output.append("\t") }
                }
            }
        }
        try visit(xmlDocGetRootElement(doc), depth: 0)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Never use Mail, render remote HTML, or treat headers and attachments as evidence.
    // Bound recursion and consume only a displayable body, not every MIME alternative.
    private static func mailBody(_ data: Data, depth: Int = 0) throws -> String {
        guard depth < 6, data.count <= 16 << 20,
              let raw = String(data: data, encoding: .utf8) else { throw Problem.unsupported }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard let gap = text.range(of: "\n\n"), text[..<gap.lowerBound].utf8.count <= 65536 else { throw Problem.malformed }
        let header = text[..<gap.lowerBound].replacingOccurrences(of: #"\n[ \t]+"#, with: " ", options: .regularExpression)
        func field(_ name: String) -> String? {
            header.split(separator: "\n").first { $0.lowercased().hasPrefix(name + ":") }?
                .dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let type = field("content-type") ?? "text/plain"
        guard field("content-disposition")?.lowercased().hasPrefix("attachment") != true else { throw Problem.noText }
        let body = String(text[gap.upperBound...])
        if type.lowercased().hasPrefix("multipart/") {
            guard let match = type.firstMatch(of: #/(?i)boundary\s*=\s*("[^"]+"|[^;\s]+)/#) else { throw Problem.malformed }
            let token = "--" + match.1.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard token.utf8.count <= 76 else { throw Problem.malformed }
            var start: String.Index?
            for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
                if line == token || line == token + "--" {
                    if let start {
                        let part = Data(body[start..<line.startIndex].utf8)
                        if let value = try? mailBody(part, depth: depth + 1), !value.isEmpty { return value }
                    }
                    if line.hasSuffix("--") || line.endIndex == body.endIndex { break }
                    start = body.index(after: line.endIndex)
                }
            }
            throw Problem.noText
        }
        let mime = type.lowercased().split(separator: ";").first?.trimmingCharacters(in: .whitespaces)
        guard mime == "text/plain" || mime == "text/html" else { throw Problem.unsupported }
        let decoded: String
        switch field("content-transfer-encoding")?.lowercased() {
        case "base64":
            guard let bytes = Data(base64Encoded: body.filter { !$0.isWhitespace }),
                  let value = String(data: bytes, encoding: .utf8) else { throw Problem.malformed }
            decoded = value
        case "quoted-printable":
            let bytes = Array(body.replacingOccurrences(of: "=\n", with: "").utf8)
            var output = Data(), i = 0
            while i < bytes.count {
                if bytes[i] == 61 {
                    guard i + 2 < bytes.count,
                          let byte = UInt8(String(decoding: bytes[i+1...i+2], as: UTF8.self), radix: 16)
                    else { throw Problem.malformed }
                    output.append(byte)
                    i += 3
                } else { output.append(bytes[i]); i += 1 }
            }
            guard let value = String(data: output, encoding: .utf8) else { throw Problem.unsupported }
            decoded = value
        case nil, "7bit", "8bit": decoded = body
        default: throw Problem.unsupported
        }
        return mime == "text/html" ? try read(Data(decoded.utf8), ext: "html") : decoded
    }
}

/// Read only known OOXML members. The central directory defines an upper
/// bound on expanded bytes, also enforced by the inflater for each member.
private struct OfficeParts {
    private let bytes: Data
    private var members = [String: Int]()
    private typealias Problem = MaterialDocument.Problem

    init(_ data: Data) throws {
        bytes = data
        guard data.count >= 22, let end = stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1)
            .first(where: { data.word($0, 4) == 0x06054b50 && $0 + 22 + data.word($0 + 20) == data.count })
        else { throw Problem.malformed }
        var offset = data.word(end + 16, 4)
        let count = data.word(end + 10)
        guard count <= 8192, data.word(end + 4, 4) == 0, offset + data.word(end + 12, 4) == end
        else { throw Problem.malformed }
        var expanded = 0
        for _ in 0..<count {
            guard offset + 46 <= end, data.word(offset, 4) == 0x02014b50 else { throw Problem.malformed }
            let length = data.word(offset + 28)
            let next = offset + 46 + length + data.word(offset + 30) + data.word(offset + 32)
            guard next <= end, let name = String(data: data[offset + 46..<offset + 46 + length], encoding: .utf8),
                  members[name] == nil else { throw Problem.malformed }
            expanded += data.word(offset + 24, 4)
            guard expanded <= 64 << 20 else { throw Problem.tooLarge }
            members[name] = offset
            offset = next
        }
    }

    private func xml(_ name: String) throws -> XMLElement {
        try Task.checkCancellation()
        guard let entry = members[name] else { throw Problem.malformed }
        let local = bytes.word(entry + 42, 4)
        let packed = bytes.word(entry + 20, 4), size = bytes.word(entry + 24, 4)
        guard local + 30 <= bytes.count, bytes.word(local, 4) == 0x04034b50,
              bytes.word(entry + 8) & 1 == 0, size > 0, size <= 32 << 20 else { throw Problem.malformed }
        let start = local + 30 + bytes.word(local + 26) + bytes.word(local + 28)
        guard start + packed <= bytes.count else { throw Problem.malformed }
        let payload: Data
        switch bytes.word(entry + 10) {
        case 0:
            guard size == packed else { throw Problem.malformed }
            payload = bytes.subdata(in: start..<start + packed)
        case 8:
            var result = Data(count: size)
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw Problem.malformed }
            defer { inflateEnd(&stream) }
            let code = bytes.withUnsafeBytes { source in
                result.withUnsafeMutableBytes { target -> Int32 in
                    stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress! + start)
                    stream.avail_in = uInt(packed)
                    stream.next_out = target.bindMemory(to: Bytef.self).baseAddress!
                    stream.avail_out = uInt(size)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard code == Z_STREAM_END, stream.total_out == size, stream.total_in == packed else { throw Problem.malformed }
            payload = result
        default: throw Problem.unsupported
        }
        let checksum = payload.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(size)) }
        guard checksum == bytes.word(entry + 16, 4), let text = String(data: payload, encoding: .utf8),
              !text.contains("\0"), !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"),
              let root = try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]).rootElement()
        else { throw Problem.malformed }
        return root
    }

    func text(_ ext: String) throws -> String {
        var lines = [String]()
        var hasText = false
        if ext == "xlsx" {
            let strings = members["xl/sharedStrings.xml"] == nil ? [] :
                try xml("xl/sharedStrings.xml").nodes("si").map { try $0.fragments() }
            let links = try xml("xl/_rels/workbook.xml.rels").nodes("Relationship")
            for sheet in try xml("xl/workbook.xml").nodes("sheet") {
                guard let id = sheet.attr("r:id"), let link = links.first(where: { $0.attr("Id") == id }),
                      link.attr("TargetMode") != "External", let target = link.attr("Target")
                else { throw Problem.malformed }
                let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
                guard !path.contains("..") else { throw Problem.unsupported }
                let name = sheet.attr("name") ?? path
                // A workbook can mix data sheets and chart-only sheets. No
                // external references, formula evaluation or chart rendering.
                if path.hasPrefix("xl/chartsheets/"), link.attr("Type")?.hasSuffix("/chartsheet") == true,
                   members[path] != nil {
                    lines.append("[\(name)] [chart sheet]")
                    continue
                }
                guard path.hasPrefix("xl/worksheets/") else { throw Problem.unsupported }
                let rows = try xml(path).nodes("row")
                var populated = false
                for row in rows {
                    try Task.checkCancellation()
                    var cells = [String]()
                    // OOXML row/cell/value are immediate children. Avoid rebuilding
                    // a descendant XPath query for every cell of a large sheet.
                    for case let cell as XMLElement in row.children ?? [] where cell.localName == "c" {
                        let kind = cell.attr("t")
                        let children = cell.children ?? []
                        let raw = children.first { $0.localName == "v" }?.stringValue ?? ""
                        let value: String
                        if kind == "s" {
                            guard let index = Int(raw), strings.indices.contains(index) else { throw Problem.malformed }
                            value = strings[index]
                        } else if kind == "inlineStr" { value = try cell.fragments() }
                        else if kind == "b" { value = raw == "1" ? "TRUE" : "FALSE" }
                        else if raw.isEmpty, let formula = children.first(where: { $0.localName == "f" }) {
                            value = "[uncalculated: \(formula.stringValue ?? "")]"
                        } else { value = raw }
                        if !value.isEmpty { cells.append((cell.attr("r") ?? "?") + "=" + value) }
                    }
                    if !cells.isEmpty {
                        lines.append("[\(name)] " + cells.joined(separator: "\t"))
                        populated = true
                        hasText = true
                    }
                }
                if !populated { lines.append("[\(name)] [no extractable text]") }
            }
        } else {
            let slides = ext == "pptx"
            let parts = members.keys.filter {
                $0.range(of: slides ? #"^ppt/slides/slide[0-9]+\.xml$"# :
                    #"^word/(document|footnotes|endnotes|header[0-9]+|footer[0-9]+)\.xml$"#, options: .regularExpression) != nil
            }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            for part in parts {
                let paragraphs = try xml(part).nodes("p").map { try $0.fragments() }.filter { !$0.isEmpty }
                if !paragraphs.isEmpty { hasText = true }
                if slides || part != "word/document.xml" { lines.append("[\((part as NSString).lastPathComponent)]") }
                if paragraphs.isEmpty { lines.append("[no extractable text]") }
                lines += paragraphs
            }
        }
        guard hasText else { throw Problem.noText }
        return lines.joined(separator: "\n")
    }
}

private extension Data {
    func word(_ start: Int, _ count: Int = 2) -> Int {
        var result = 0
        for i in 0..<count { result |= Int(self[start + i]) << (8 * i) }
        return result
    }
}

private extension XMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }
    func nodes(_ tag: String) throws -> [XMLElement] {
        try nodes(forXPath: ".//*[local-name()='\(tag)']").compactMap { $0 as? XMLElement }
    }
    func fragments() throws -> String {
        try nodes(forXPath: ".//*[local-name()='t' or local-name()='br' or local-name()='tab']").map {
            switch $0.localName {
            case "br": return "\n"
            case "tab": return "\t"
            default: return $0.stringValue ?? ""
            }
        }.joined()
    }
}
