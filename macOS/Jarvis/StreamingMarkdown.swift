import SwiftUI

// Native port of Orca's markdown-top-level-blocks and useMarkdownBlocks
// (stablyai/orca 21ef88b, MIT, Resources/Orca-LICENSE.txt). Keep the
// authored string separate from display-only repairs. No global response cache.
struct StreamingMarkdown {
    struct Piece {
        let start: Int  // UTF-8 offset, independent of Unicode grapheme boundaries
        let original: String
        let blocks: [WorkMarkdown.Block]
    }
    private(set) var pieces = [Piece]()
    private(set) var authored = ""
    private(set) var reused = 0
    private(set) var streamedRows = 0
    private var whole = false
    var blocks: [WorkMarkdown.Block] {
        pieces.flatMap(\.blocks).enumerated().map {
            WorkMarkdown.Block(id: $0.offset, nest: $0.element.nest, content: $0.element.content)
        }
    }
    private struct Fence {
        let marker: Character
        let count: Int
        static func start(_ line: Substring) -> Self? {
            let head = line.drop(while: { $0 == " " })
            guard line.utf8.count - head.utf8.count <= 3, let ch = head.first, ch == "~" || ch == "\u{60}" else {
                return nil
            }
            let count = head.prefix(while: { $0 == ch }).count
            guard count >= 3, ch != "\u{60}" || !head.dropFirst(count).contains(ch) else { return nil }
            return Self(marker: ch, count: count)
        }
        func closes(_ line: Substring) -> Bool {
            let head = line.drop(while: { $0 == " " })
            let n = head.prefix(while: { $0 == marker }).count
            return line.utf8.count - head.utf8.count <= 3 && n >= count
                && head.dropFirst(n).allSatisfy(\.isWhitespace)
        }
    }
    // Conservative cuts. A tight list, table, quote or fenced program stays together.
    // References, indented continuations and raw HTML can affect earlier blocks.
    static func parts(_ text: String) -> [String]? {
        var result = [String]()
        var start = text.startIndex
        var i = start
        var fence: Fence?
        var gap = false
        var justClosed = false
        while i < text.endIndex {
            let end = text[i...].firstIndex(where: \.isNewline) ?? text.endIndex
            let next = end == text.endIndex ? end : text.index(after: end)
            let line = text[i..<end]
            defer { i = next }
            if let active = fence {
                if active.closes(line) {
                    fence = nil
                    justClosed = true
                }
                continue
            }
            if line.allSatisfy(\.isWhitespace) {
                gap = true
                continue
            }
            let head = line.drop(while: { $0.isWhitespace })
            if head.hasPrefix("<") || (head.hasPrefix("[") && line.contains("]:")) || line.contains("\u{FEFF}") {
                return nil
            }
            if gap && (line.first == "\t" || line.hasPrefix("  ")) { return nil }
            let opener = Fence.start(line)
            let heading = head.prefix(while: { $0 == "#" })
            let title = (1...6).contains(heading.count) && head.dropFirst(heading.count).first == " "
            if start < i && (gap || justClosed || title || opener != nil) {
                result.append(String(text[start..<i]))
                guard result.count < WorkMarkdown.maximumBlocks else { return nil }
                start = i
            }
            fence = opener
            gap = false
            justClosed = false
        }
        if start < text.endIndex { result.append(String(text[start...])) }
        return result
    }

    /// Repair only unfinished inline delimiters on the last line. A partial
    /// URL is never turned into a link, and an authored code fence stays open.
    static func display(_ original: String) -> String {
        guard let last = original.last, !last.isNewline else { return original }
        let line = String(original.suffix(4096).reversed().prefix(while: { !$0.isNewline }).reversed())
        guard !line.isEmpty, !line.contains("<"),
            !original.contains("\u{60}\u{60}\u{60}"), !original.contains("~~~")
        else { return original }
        var tail = line
        if let open = tail.range(of: #"\[([^\[\]\n]+)\]\([^)\n]*$"#, options: .regularExpression) {
            let label = String(tail[open].dropFirst().prefix(while: { $0 != "]" }))
            tail.replaceSubrange(open, with: label)
        }
        var open = [String]()
        var i = tail.startIndex
        while i < tail.endIndex {
            let c = tail[i]
            if c == "\\" {
                i = tail.index(after: i)
                if i < tail.endIndex { i = tail.index(after: i) }
                continue
            }
            guard c == "*" || c == "_" || c == "~" || c == "\u{60}" else {
                i = tail.index(after: i)
                continue
            }
            let run = tail[i...].prefix(while: { $0 == c })
            let after = run.endIndex
            defer { i = after }
            if run.count > 3 || (c == "~" && run.count != 2) { continue }
            if open.last == String(run) {
                open.removeLast()
                continue
            }
            if open.last?.first == "\u{60}" || after == tail.endIndex || tail[after].isWhitespace { continue }
            if c == "_" && i != tail.startIndex && tail[tail.index(before: i)].isLetter { continue }
            open.append(String(run))
        }
        let suffix = open.reversed().joined()
        guard !suffix.isEmpty || tail != line else { return original }
        return String(original.dropLast(line.count)) + tail + suffix
    }

    private mutating func parse(_ text: String, at offset: Int, last: Bool, prior: Piece?) -> Piece {
        let shown = last ? Self.display(text) : text
        if let prior, prior.start == offset, text.utf8.starts(with: prior.original.utf8), prior.blocks.count == 1 {
            // Keep completed table rows, re-read the last potentially incomplete row
            // with the original header and separator, including escaped pipes.
            if case .table(var table) = prior.blocks[0].content, table.rows.count > 5,
                let lines = Self.tableLines(prior.original, rows: table.rows.count),
                !shown.contains("]:"), !shown.contains("\r")
            {
                let suffix = shown.dropFirst(lines.dropLast().reduce(0) { $0 + $1.count + 1 })
                if suffix.split(separator: "\n").allSatisfy({ $0.hasPrefix("|") }), !suffix.contains("\n\n") {
                    let reparse = String(lines[0]) + "\n" + String(lines[1]) + "\n" + suffix
                    let parsed = WorkMarkdown(String(reparse)).blocks
                    if parsed.count == 1, case .table(let end) = parsed[0].content, end.rows.count > 1,
                        end.alignments == table.alignments, table.rows.count + end.rows.count - 2 <= 512,
                        (table.rows.count + end.rows.count - 2) * table.alignments.count <= 4096
                    {
                        streamedRows = table.rows.count - 1
                        table.rows.removeLast()
                        table.rows.append(contentsOf: end.rows.dropFirst())
                        return Piece(
                            start: offset, original: text,
                            blocks: [.init(id: 0, nest: prior.blocks[0].nest, content: .table(table))])
                    }
                }
            }
        }
        return Piece(start: offset, original: text, blocks: WorkMarkdown(shown).blocks)
    }

    static func tableLines(_ text: String, rows: Int) -> [Substring]? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let all = lines.last?.isEmpty == true ? Array(lines.dropLast()) : lines
        return all.count == rows + 1 && all.allSatisfy { $0.hasPrefix("|") } ? all : nil
    }

    mutating func update(_ source: String) {
        reused = 0
        streamedRows = 0
        let growing = source.utf8.starts(with: authored.utf8)
        if !growing {
            pieces = []
            whole = false
        }
        let old = pieces
        // Revisit the last two top-level blocks in case syntax spans an old cut.
        let cut = max(0, old.count - 2)
        var offset = old.isEmpty ? 0 : old[cut].start
        let tail = String(decoding: source.utf8.dropFirst(offset), as: UTF8.self)
        authored = source
        guard source.utf8.count <= WorkMarkdown.maximumBytes, !whole, let parts = Self.parts(tail) else {
            whole = true
            pieces = [Piece(start: 0, original: source, blocks: WorkMarkdown(source).blocks)]
            return
        }
        var next = Array(old.prefix(cut))
        reused = cut
        var count = next.reduce(0) { $0 + $1.blocks.count }
        for (index, text) in parts.enumerated() {
            let previous = next.count < old.count ? old[next.count] : nil
            let last = index == parts.count - 1
            let piece: Piece
            if let previous, previous.start == offset, previous.original == text, next.count < old.count - 1 {
                piece = previous
                reused += 1
            } else {
                piece = parse(text, at: offset, last: last, prior: previous)
            }
            next.append(piece)
            offset += text.utf8.count
            count += piece.blocks.count
            if count > WorkMarkdown.maximumBlocks {
                whole = true
                pieces = [Piece(start: 0, original: source, blocks: WorkMarkdown(source).blocks)]
                return
            }
        }
        pieces = next
    }
}

@MainActor private final class LiveDocument: ObservableObject {
    @Published var blocks = [WorkMarkdown.Block]()
    private var parser = StreamingMarkdown()
    private var queued: String?
    private var job: Task<Void, Never>?
    func current(_ text:String)->[WorkMarkdown.Block] {
        if !blocks.isEmpty,text.utf8.starts(with:parser.authored.utf8) {return blocks}
        return text.utf8.count<8192 ? WorkMarkdown(text).blocks : []
    }
    func submit(_ text: String) {
        queued = text
        guard job == nil else { return }
        job = Task {
            defer {
                job = nil
                if let queued { submit(queued) }
            }
            while let source = queued, !Task.isCancelled {
                queued = nil
                let snapshot = parser
                let next = await Task.detached(priority: .userInitiated) { () -> StreamingMarkdown in
                    var copy = snapshot
                    copy.update(source)
                    return copy
                }.value
                guard !Task.isCancelled else { return }
                parser = next
                if queued.map({ $0.utf8.starts(with: source.utf8) }) != false { blocks = next.blocks }
            }
        }
    }
    func stop() {
        queued = nil
        job?.cancel()
    }
}

struct StreamText: View, Equatable {
    let text: String
    var compact = false
    var english = false
    @Environment(\.chatFontSize) private var chatSize
    @StateObject private var document = LiveDocument()
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.compact == rhs.compact && lhs.english == rhs.english
    }
    var body: some View {
        let blocks = document.current(text)
        Group {
            if let chatSize {
                RichReply(blocks: blocks, english: english, points: chatSize,
                          streaming: true, gap: compact ? 6 : 9)
            } else {
                VStack(alignment: .leading, spacing: compact ? 6 : 9) {
                    ForEach(blocks) { block in
                        WorkParagraph(block: block, english: english, preview: false, streaming: true).equatable()
                    }
                }
            }
        }
        .lineLimit(nil).frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
        .onAppear { document.submit(text) }
        .onChange(of: text) { _, source in document.submit(source) }
        .onDisappear { document.stop() }
    }
}
