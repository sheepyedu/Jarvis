import Foundation

// Reply behavior adapted from stablyai/orca, composer/reply/native-chat-reply-quote.ts
// (MIT, see Resources/Orca-LICENSE.txt). Keep the existing wire and history format.
enum TranscriptQuote {
    static let limit = 500

    struct Parts: Equatable {
        let header: String
        let excerpt: String
        let rest: String
    }

    static func split(_ message: String) -> Parts? {
        var rest = message[...]
        guard let quote = takeReference(&rest) else { return nil }
        return Parts(header: quote.header, excerpt: quote.markdown, rest: String(rest))
    }

    private static func takeReference(_ message: inout Substring) -> Reference? {
        guard message.hasPrefix("> Replying to ") || message.hasPrefix("> 回复 "),
              let first = message.firstIndex(of: "\n") else { return nil }
        let heading = String(message[..<first].dropFirst(2))
        guard heading.count <= 96, heading.last == ":" || heading.last == "：" else { return nil }
        var body = message[message.index(after:first)...]
        var lines: [String] = []
        while body.hasPrefix("> ") || body.hasPrefix(">\n") || body == ">" {
            let end = body.firstIndex(of:"\n") ?? body.endIndex
            let line = body[..<end]
            lines.append(String(line.dropFirst(min(line.count, 2))))
            body = end == body.endIndex ? "" : body[body.index(after:end)...]
        }
        guard !lines.isEmpty else { return nil }
        if body.first == "\n" { body.removeFirst() }
        message = body
        return Reference(header: heading, markdown: lines.joined(separator: "\n"))
    }

    struct Reference: Identifiable {
        let id = UUID()
        let header: String
        let markdown: String
        let language: String?
        let lineCount: Int
        let prefix: String

        init(header: String, markdown: String) {
            self.header = header
            self.markdown = markdown
            let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? ">" : "> " + $0 }
            prefix = "> " + header + "\n" + lines.joined(separator: "\n") + "\n\n"
            let first = markdown.prefix { $0 != "\n" }
            let fence = first.prefix { $0 == "`" }
            if fence.count >= 3, markdown.hasSuffix("\n" + fence) {
                language = String(first.dropFirst(fence.count))
                lineCount = max(1, lines.count - 2)
            } else {
                language = nil
                lineCount = 0
            }
        }

        /// A response can contain a literal Markdown fence. Enclose it with
        /// a longer fence so the quoted program stays a single code block.
        static func code(_ source: String, language: String, by author: String, english: Bool) -> Self {
            let code = source.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            let tag = language.prefix(40).prefix { $0.isLetter || $0.isNumber || "+-#._/".contains($0) }
            var width = 3, run = 0
            for byte in code.utf8 {
                run = byte == 96 ? run + 1 : 0
                width = max(width, run + 1)
            }
            let fence = String(repeating: "`", count: width)
            let end = code.hasSuffix("\n") ? "" : "\n"
            return Self(header: heading(author, english: english), markdown: fence + tag + "\n" + code + end + fence)
        }

        func label(english: Bool) -> String {
            guard let language else { return english ? "Quote" : "引用" }
            let name = language.isEmpty || ["text", "plaintext"].contains(language.lowercased())
                ? (english ? "Code" : "代码") : language
            return name + " · " + (english ? "\(lineCount) \(lineCount == 1 ? "line" : "lines")" : "\(lineCount) 行")
        }
    }

    /// The native editor binds only to text. Encode references at message
    /// boundaries (send, queue, park), never while measuring or editing text.
    struct Draft {
        var references: [Reference] = []
        var text: String

        init(_ message: String = "") {
            var rest = message[...]
            while let reference = takeReference(&rest) { references.append(reference) }
            text = String(rest)
        }

        var message: String { references.isEmpty ? text : references.map(\.prefix).joined() + text }
        var byteCount: Int { references.reduce(text.utf8.count) { $0 + $1.prefix.utf8.count } }
        var isEmpty: Bool { references.isEmpty && text.isEmpty }
        func summary(english: Bool) -> String {
            text.isEmpty ? references.first?.label(english: english) ?? "" : text
        }

        mutating func append(_ message: String) {
            let other = Draft(message)
            references.append(contentsOf: other.references)
            if !other.text.isEmpty { text += (text.isEmpty ? "" : "\n") + other.text }
        }
    }

    /// Only the body is first-party evidence. In chat history, spend any
    /// remaining space on attributed excerpts without changing the saved turn.
    static func userContext(_ message: String, historyLimit: Int? = nil) -> String {
        let draft = Draft(message)
        guard let historyLimit else { return draft.text }
        var result = String(draft.text.prefix(historyLimit))
        for reference in draft.references {
            let gap = result.isEmpty ? "" : "\n\n"
            let available = historyLimit - result.count - gap.count
            // Never leave a partial author heading or an unlabelled excerpt.
            guard available > reference.header.count + 3 else { break }
            let quote = reference.prefix.dropLast(2)
            let count = min(available, limit)
            result += gap
            if quote.prefix(count + 1).count > count {
                result += quote.prefix(count - 1) + "…"
            } else {
                result += quote
            }
        }
        return result
    }

    private static func heading(_ author: String, english: Bool) -> String {
        let label = author.components(separatedBy: .newlines).joined(separator: " ").prefix(64)
        return english ? "Replying to \(label):" : "回复 \(label)："
    }

    static func draft(_ current: String, replyingTo text: String, by author: String, english: Bool) -> String {
        let own = Draft(text).text
        let raw = (own.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? text : own)
            .replacingOccurrences(of:"\r\n", with:"\n").replacingOccurrences(of:"\r", with:"\n")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard !raw.isEmpty else { return current }
        let clip = raw.prefix(limit + 1)
        let excerpt = clip.count > limit ? String(clip.prefix(limit - 1)) + "…" : raw
        return Reference(header: heading(author, english: english), markdown: excerpt).prefix + current
    }
}

/// References stay inert in Markdown. Only file metadata is checked. System
/// handlers never receive a URL supplied by an assistant for a local file.
struct TranscriptFile: Equatable, Identifiable, Sendable {
    let path: String
    let location: String
    var attachment: Entry.Attachment? = nil
    var id: String { path + location }

    // A user can attach one file directly under their home directory without
    // granting transcript links access to that directory or its other files.
    private(set) var selectedAttachment: URL?
    static func attachment(_ url: URL) -> Self {
        Self(path: url.lastPathComponent, location: "", selectedAttachment: url)
    }

    static func candidates(in source: String) -> [TranscriptFile] {
        guard source.utf8.count <= 262_144 else { return [] }
        var results = [TranscriptFile]()
        var seen = Set<String>()
        // Markdown, inline code and bounded plain paths beginning with / or ./.
        let pattern = #"\]\(\s*(?:<([^>\r\n]{1,2048})>|((?:[^()\r\n]|\([^()\r\n]*\)){1,2048}))\)|(?<!\x60)\x60([^\x60\r\n]{1,2048})\x60(?!\x60)|(?:^|\s)((?:/|\./)[^\s<>\"'()\\\x60\[\]!?，。；]{1,2048})"#
        guard let expression = try? NSRegularExpression(pattern:pattern) else { return [] }
        expression.enumerateMatches(in:source,range:NSRange(source.startIndex...,in:source)) { match, _, stop in
            guard let match else { return }
            for index in 1..<match.numberOfRanges {
                guard let range = Range(match.range(at:index),in:source),
                      let value = parse(String(source[range])), seen.insert(value.id).inserted else { continue }
                results.append(value)
                if results.count >= 40 { stop.pointee = true }
            }
        }
        return results
    }

    static func parse(_ token:String) -> TranscriptFile? {
        var path = token.trimmingCharacters(in:.whitespacesAndNewlines)
        if path.hasPrefix("sandbox:/mnt/data/") {path=String(path.dropFirst("sandbox:/mnt/data/".count))}
        if path.hasPrefix("file:///") {
            guard let url = URL(string:path), url.host?.isEmpty != false, url.query == nil else { return nil }
            path = url.path + (url.fragment.map { "#" + $0 } ?? "")
        } else if let decoded = path.removingPercentEncoding {
            path = decoded
        }
        var location = ""
        if let range = path.range(of:#"(?:#L|:)\d{1,9}(?:(?:-L|:)\d{1,9})?$"#,options:.regularExpression) {
            location = String(path[range])
            path.removeSubrange(range)
        }
        if path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.isEmpty, !path.hasPrefix("//"), !path.hasPrefix("~"),
              !path.contains(where:{ ":?#\\\0".contains($0) || $0.isNewline }),
              path.contains("/") || path.contains("."),
              path.split(separator:"/").allSatisfy({ $0.first != "." }) else { return nil }
        return Self(path:path, location:location)
    }

    // Relative paths stay relative to the message. Never search by filename.
    func base(_ root:URL,projects:[URL]) -> URL {
        guard path.hasPrefix("/"),!path.hasPrefix(root.standardizedFileURL.path+"/") else{return root}
        return projects.first {path.hasPrefix($0.standardizedFileURL.path+"/")} ?? root
    }

    func resolve(in root:URL) -> URL? {
        guard root.isFileURL, root.host?.isEmpty != false else { return nil }
        let base = root.standardizedFileURL
        let manager = FileManager.default
        // A sent file authorizes only the bookmarked original, never its directory.
        // Revalidate it on every preview read, including when its parent is ~.
        if let attachment {
            guard attachment.name == path, let url = attachment.url,
                  url.deletingLastPathComponent().standardizedFileURL == base,
                  (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
                  (try? manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular
            else { return nil }
            return url
        }
        if let selectedAttachment {
            guard selectedAttachment.isFileURL, selectedAttachment.host?.isEmpty != false,
                  selectedAttachment.lastPathComponent == path,
                  selectedAttachment.deletingLastPathComponent().standardizedFileURL.path == base.path else { return nil }
        } else {
            guard base.pathComponents.count > 2,
                  base.path != manager.homeDirectoryForCurrentUser.standardizedFileURL.path else { return nil }
        }
        guard (try? manager.attributesOfItem(atPath:base.path)[.type] as? FileAttributeType) == .typeDirectory,
              (try? base.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }
        let prefix = base.path + "/"
        guard !path.hasPrefix("/") || path.hasPrefix(prefix) else { return nil }
        let relative = path.hasPrefix("/") ? String(path.dropFirst(prefix.count)) : path
        let parts = relative.split(separator:"/")
        guard !parts.isEmpty, parts.count <= 32, parts.allSatisfy({ $0.first != "." }) else { return nil }
        // Reject symlinks (including intermediate path components) before
        // accessing children. Re-resolve when a user clicks to catch late swaps.
        let canonical = base.resolvingSymlinksInPath()
        var next = canonical
        for (index, part) in parts.enumerated() {
            next.appendPathComponent(String(part))
            guard let attrs = try? manager.attributesOfItem(atPath:next.path),
                  let type = attrs[.type] as? FileAttributeType,
                  type == .typeDirectory || (type == .typeRegular && index == parts.count - 1) else { return nil }
        }
        guard next.resolvingSymlinksInPath().path.hasPrefix(canonical.path + "/") else { return nil }
        return next
    }
}
