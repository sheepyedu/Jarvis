import Foundation
import SwiftUI

/// Convert Foundation's block tree into bounded native rows. Links only become clickable
/// after validation. Markdown never starts a browser, decodes a file or requests an image.
struct WorkMarkdown {
    enum Marker: Equatable {
        case bullet
        case ordinal(Int)
        case task(Bool)
        case continuation
    }
    enum Callout: String, CaseIterable {
        case note, tip, important, warning, caution
        var icon: String {
            switch self {
            case .note: return "info.circle"
            case .tip: return "lightbulb"
            case .important: return "exclamationmark.bubble"
            case .warning: return "exclamationmark.triangle"
            case .caution: return "exclamationmark.octagon"
            }
        }
        var color: Color {
            switch self {
            case .note: return .blue
            case .tip: return .green
            case .important: return .indigo
            case .warning: return .orange
            case .caution: return .red
            }
        }
        func title(_ en: Bool) -> String {
            if en { return rawValue.capitalized }
            switch self {
            case .note: return "说明"
            case .tip: return "建议"
            case .important: return "重要"
            case .warning: return "警告"
            case .caution: return "注意"
            }
        }
    }
    struct Nest: Equatable {
        var depth = 0
        var marker: Marker?
        var quote = false
        var callout: Callout?
    }
    struct Snippet: Equatable {
        let language: String
        let code: String
        var closed = true
        var html: Bool { ["html", "htm", "text/html"].contains(language) }
        var supportsPreview: Bool { html && closed && code.utf8.count <= WorkMarkdown.maximumBytes }
    }
    struct Table: Equatable {
        typealias Alignment = PresentationIntent.TableColumn.Alignment
        var alignments: [Alignment]
        var rows: [[AttributedString]] = []
    }
    enum Content: Equatable {
        case prose(AttributedString, level: Int)
        case rule
        case snippet(Snippet)
        case table(Table)
        case literal(String)
    }
    struct Block: Identifiable, Equatable {
        let id: Int
        var nest: Nest
        var content: Content
    }

    static let maximumBytes = 262144
    static let maximumBlocks = 1200
    let blocks: [Block]

    /// Show a final deliverable immediately. Several examples, quoted markup and
    /// snippets in lists still open on source, with an explicit preview action.
    var previewID: Int? {
        guard let last = blocks.last, !last.nest.quote, last.nest.marker == nil,
            case .snippet(let snippet) = last.content, snippet.supportsPreview,
            !blocks.dropLast().contains(where: { block in
                if case .snippet(let other) = block.content { return other.html }
                return false
            })
        else { return nil }
        return last.id
    }

    init(_ source: String) {
        if source.utf8.count <= Self.maximumBytes, let result = Self.parse(source) {
            blocks = result
        } else {
            // Keep all source, including unexpectedly large or malformed responses.
            blocks = [Block(id: 0, nest: Nest(), content: .literal(source))]
        }
    }

    static func permitted(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { return false }
        return true
    }

    private static let webLinks = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
    private static func linkPlainURLs(_ string:String, in text:inout AttributedString) {
        guard string.utf8.count <= 32_768, string.contains("://"), let webLinks else { return }
        let range = NSRange(string.startIndex...,in:string)
        for match in webLinks.matches(in:string,range:range).prefix(64) {
            guard let raw = Range(match.range,in:string),
                  let target = URL(string:String(string[raw])), permitted(target),
                  let indices = Range(match.range,in:text) else { continue }
            text[indices].link = target
        }
    }

    private struct Group {
        let intent: PresentationIntent?
        let position: AttributedString.MarkdownSourcePosition?
        var body = AttributedString()
        var html = false
    }
    private static func groups(_ text: AttributedString) -> [Group]? {
        var result = [Group]()
        var current: Group?
        for run in text.runs {
            let intent = run.presentationIntent
            let style = run.inlinePresentationIntent ?? []
            let isHTML = style.contains(.blockHTML)
            if current == nil || current?.intent != intent || current?.html != isHTML {
                if let current { result.append(current) }
                guard result.count < 8192 else { return nil }
                current = Group(intent: intent, position: run.markdownSourcePosition, html: isHTML)
            }
            let value = String(text[run.range].characters)
            var part = AttributedString(value)
            if isHTML {
                // Keep raw HTML for an explicit preview. Do not treat tags as inline Markdown.
            } else if style.contains(.lineBreak) || style.contains(.softBreak)
                || (style.contains(.inlineHTML)
                    && ["<br>", "<br/>", "<br />"].contains(value.lowercased()))
            {
                part = AttributedString("\n")
            } else if run.imageURL != nil {
                let alt = value.replacingOccurrences(of: "\u{fffc}", with: "")
                part = AttributedString("▧ " + (alt.isEmpty ? "Image" : alt))
                part.foregroundColor = Color.secondary
            } else {
                if style.contains(.code) || style.contains(.inlineHTML) {
                    part.font = Font.system(size: 13, design: .monospaced)
                    part.foregroundColor = Color.primary
                    part.backgroundColor = Color.indigo.opacity(0.08)
                }
                if style.contains(.strikethrough) { part.strikethroughStyle = .init(pattern: .solid) }
                part.inlinePresentationIntent = style.intersection([.emphasized, .stronglyEmphasized])
                if let link = run.link {
                    if permitted(link) { part.link = link }
                } else if !style.contains(.code), !style.contains(.inlineHTML) {
                    linkPlainURLs(value,in:&part)
                }
            }
            current?.body.append(part)
        }
        if let current { result.append(current) }
        return result
    }

    private static func nesting(
        _ intent: PresentationIntent?, body: inout AttributedString, seen: inout Set<Int>
    ) -> Nest {
        var nest = Nest()
        var ordinal: Int?
        var ordered = false
        var itemID: Int?
        for item in intent?.components ?? [] {
            switch item.kind {
            case .listItem(let index):
                nest.depth += 1
                if itemID == nil {
                    itemID = item.identity
                    ordinal = index
                }
            case .orderedList:
                if nest.depth == 1 { ordered = true }
            case .blockQuote: nest.quote = true
            default: break
            }
        }
        if nest.quote && intent?.components.first?.kind == .paragraph {
            let line = String(body.characters.prefix(14).prefix(while: { $0 != "\n" })).lowercased()
            if let tag = Callout.allCases.first(where: { "[!" + $0.rawValue + "]" == line }) {
                nest.callout = tag
                let first = body.characters.dropFirst(line.count + 1).startIndex
                body = AttributedString(body[first...])
            }
        }
        guard let itemID else { return nest }
        if !seen.insert(itemID).inserted {
            nest.marker = .continuation
        } else {
            let prefix = String(body.characters.prefix(4)).lowercased()
            if prefix == "[x] " || prefix == "[ ] ", intent?.components.first?.kind == .paragraph {
                nest.marker = .task(prefix == "[x] ")
                body = AttributedString(body[body.characters.dropFirst(4).startIndex...])
            } else {
                nest.marker = ordered ? .ordinal(ordinal ?? 1) : .bullet
            }
        }
        return nest
    }

    private static func htmlDocument(_ clean: String) -> Bool {
        let head = clean.prefix(64).lowercased()
        let root = head.dropFirst().prefix { $0.isLetter || $0.isNumber }
        return head.hasPrefix("<!doctype html")
            || (head.hasPrefix("<")
                && [
                    "html", "body", "main", "details", "b", "strong", "i", "pre", "span", "div", "p", "style",
                    "table", "svg", "section", "article", "header", "footer", "ul", "ol", "h1", "h2", "h3",
                    "form", "button", "figure", "h4", "h5", "h6", "aside", "blockquote", "em", "summary",
                ].contains(String(root))
                && clean.suffix(32).lowercased().hasSuffix("</" + root + ">"))
    }

    private static func parse(_ source: String) -> [Block]? {
        let clean = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return [] }
        if htmlDocument(clean) {
            return [Block(id: 0, nest: Nest(), content: .snippet(.init(language: "html", code: source)))]
        }
        // CommonMark can split a full document at blank lines and leave the
        // doctype as a separate paragraph. Keep a trailing raw document intact.
        if clean.suffix(7).lowercased() == "</html>",
            let start = clean.range(
                of: #"(?im)^ {0,3}<(?:!doctype\s+html\b|html\b)"#, options: .regularExpression),
            start.lowerBound > clean.startIndex
        {
            let intro = String(clean[..<start.lowerBound])
            if !intro.contains("```"), !intro.contains("~~~"),
                var result = parseMarkdown(intro), result.count < maximumBlocks
            {
                let tail = String(clean[start.lowerBound...])
                result.append(
                    Block(id: result.count, nest: Nest(), content: .snippet(.init(language: "html", code: tail))))
                return result
            }
        }
        return parseMarkdown(source)
    }

    private static func parseMarkdown(_ source: String) -> [Block]? {
        var opts = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible)
        opts.appliesSourcePositionAttributes = true
        guard let value = try? AttributedString(markdown: source, options: opts),
            let runs = groups(value), !runs.isEmpty
        else { return nil }

        // Like Orca's chat previews, keep partial fenced output on source.
        // Foundation also reports code blocks when their closing fence is absent.
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        func closed(_ position: AttributedString.MarkdownSourcePosition?) -> Bool {
            guard let position, lines.indices.contains(position.startLine - 1),
                lines.indices.contains(position.endLine - 1)
            else { return false }
            let start = lines[position.startLine - 1].drop { $0 != "`" && $0 != "~" }
            guard let marker = start.first else { return true }
            let length = start.prefix { $0 == marker }.count
            guard length >= 3 else { return true }
            let end = lines[position.endLine - 1].drop { $0 == ">" || $0.isWhitespace }
            let count = end.prefix { $0 == marker }.count
            return position.endLine > position.startLine && count >= length
                && end.dropFirst(count).allSatisfy(\.isWhitespace)
        }
        var seen = Set<Int>()
        var blocks = [Block]()
        var tableID: Int?
        var table = Table(alignments: [])
        var tableNest = Nest()
        func push(_ content: Content, _ nest: Nest) {
            blocks.append(Block(id: blocks.count, nest: nest, content: content))
        }
        func flushTable() {
            if tableID != nil { push(.table(table), tableNest) }
            tableID = nil
        }
        for var group in runs {
            guard blocks.count < maximumBlocks else { return nil }
            let items = group.intent?.components ?? []
            let nest = nesting(group.intent, body: &group.body, seen: &seen)
            if items.count >= 3, case .tableCell(let col) = items[0].kind,
                case .table(let columns) = items[2].kind
            {
                if tableID != items[2].identity {
                    flushTable()
                    tableID = items[2].identity
                    tableNest = nest
                    table = Table(alignments: columns.map(\.alignment))
                }
                let row: Int
                if case .tableRow(let index) = items[1].kind { row = index } else { row = 0 }
                guard columns.indices.contains(col), row >= 0, row < 512, columns.count <= 64,
                    (row + 1) * columns.count <= 4096
                else { return nil }
                while table.rows.count <= row {
                    table.rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                table.rows[row][col] = group.body
                continue
            }
            flushTable()
            if group.html {
                push(.snippet(.init(language: "html", code: String(group.body.characters))), nest)
                continue
            }
            switch items.first?.kind {
            case .codeBlock(let tag):
                let name =
                    tag?.split(whereSeparator: { $0.isWhitespace }).first.map {
                        String($0.prefix(32)).lowercased()
                    } ?? ""
                let code = String(group.body.characters)
                let inferHTML = name.isEmpty && htmlDocument(code.trimmingCharacters(in: .whitespacesAndNewlines))
                let language = inferHTML ? "html" : name
                push(.snippet(.init(language: language, code: code, closed: closed(group.position))), nest)
            case .header(let level): push(.prose(group.body, level: level), nest)
            case .thematicBreak: push(.rule, nest)
            default: push(.prose(group.body, level: 0), nest)
            }
        }
        flushTable()
        return blocks
    }
}
