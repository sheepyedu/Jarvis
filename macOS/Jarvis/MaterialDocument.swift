import AppKit
import PDFKit
import zlib

/// Extract from the verified copy in memory. No Office automation, formula
/// evaluation, linked resources, HTML rendering or files unpacked to disk.
enum MaterialDocument {
    enum Problem: Error { case unsupported, malformed, tooLarge, noText }

    static let extensions: Set<String> = [
        "txt", "md", "markdown", "csv", "tsv", "json", "jsonl", "html", "htm", "xml", "yaml", "yml", "log",
        "docx", "xlsx", "pptx", "pdf", "rtf"
    ]

    static func read(_ data: Data, ext: String) throws -> String {
        guard extensions.contains(ext) else { throw Problem.unsupported }
        guard data.count <= 128 << 20 else { throw Problem.tooLarge }
        let body: String
        switch ext {
        case "pdf":
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else { throw Problem.noText }
            var pages = [String]()
            var any = false
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation()
                let text = pdf.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { any = true }
                pages.append("[Page \(index + 1)]\n" + (text.isEmpty ? "[no extractable text]" : text))
            }
            guard any else { throw Problem.noText }
            body = pages.joined(separator: "\n")
        case "htm", "html":
            guard let raw = String(data: data, encoding: .utf8), !raw.contains("<!ENTITY"),
                  !raw.contains("\0") else { throw Problem.malformed }
            let doc = try XMLDocument(xmlString: raw, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
            let nodes = try doc.nodes(forXPath: "//text()[not(ancestor::script or ancestor::style or ancestor::noscript or ancestor::head)]")
            body = nodes.compactMap(\.stringValue).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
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
                guard path.hasPrefix("xl/worksheets/"), !path.contains("..") else { throw Problem.unsupported }
                let name = sheet.attr("name") ?? path
                let rows = try xml(path).nodes("row")
                var populated = false
                for row in rows {
                    try Task.checkCancellation()
                    var cells = [String]()
                    for cell in try row.nodes("c") {
                        let kind = cell.attr("t")
                        let raw = try cell.nodes("v").first?.stringValue ?? ""
                        let value: String
                        if kind == "s" {
                            guard let index = Int(raw), strings.indices.contains(index) else { throw Problem.malformed }
                            value = strings[index]
                        } else if kind == "inlineStr" { value = try cell.fragments() }
                        else if kind == "b" { value = raw == "1" ? "TRUE" : "FALSE" }
                        else if raw.isEmpty, let formula = try cell.nodes("f").first {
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
