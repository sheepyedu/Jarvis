import Foundation

// Reply behavior adapted from stablyai/orca, composer/reply/native-chat-reply-quote.ts
// (MIT, see Resources/Orca-LICENSE.txt). Keep the quote editable with the local draft.
enum TranscriptQuote {
    static let limit = 500

    struct Parts: Equatable {
        let header: String
        let excerpt: String
        let rest: String
    }

    static func split(_ message: String) -> Parts? {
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
        return Parts(header:heading, excerpt:lines.joined(separator:"\n"), rest:String(body))
    }

    static func draft(_ current: String, replyingTo text: String, by author: String, english: Bool) -> String {
        let own = split(text)?.rest ?? text
        let raw = (own.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? text : own)
            .replacingOccurrences(of:"\r\n", with:"\n").replacingOccurrences(of:"\r", with:"\n")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard !raw.isEmpty else { return current }
        let label = author.components(separatedBy:.newlines).joined(separator:" ").prefix(64)
        let head = english ? "> Replying to \(label):" : "> 回复 \(label)："
        let clip = raw.prefix(limit + 1)
        let excerpt = clip.count > limit ? String(clip.prefix(limit - 1)) + "…" : raw
        let lines = excerpt.components(separatedBy:.newlines).map { $0.isEmpty ? ">" : "> " + $0 }
        return head + "\n" + lines.joined(separator:"\n") + "\n\n" + current
    }
}

/// References stay inert in Markdown. Only file metadata is checked. System
/// handlers never receive a URL supplied by an assistant for a local file.
struct TranscriptFile: Equatable, Identifiable, Sendable {
    let path: String
    let location: String
    var attachment: Entry.Attachment? = nil
    var id: String { path + location }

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
        guard base.pathComponents.count > 2, base.path != manager.homeDirectoryForCurrentUser.standardizedFileURL.path,
              (try? manager.attributesOfItem(atPath:base.path)[.type] as? FileAttributeType) == .typeDirectory,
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
