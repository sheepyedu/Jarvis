import Foundation

/// Only markup written by the reader is interpreted. Chat, tool and file
/// strings always enter as escaped text or quoted attributes.
enum ReaderHTML {
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    // Inline paths follow the app's Tabler outline icons.
    private static func iconPath(_ name: String) -> String {
        let path: String
        switch name {
        case "copy": path = "M8 10a2 2 0 0 1 2 -2h9a2 2 0 0 1 2 2v9a2 2 0 0 1 -2 2h-9a2 2 0 0 1 -2 -2z M16 8v-3a2 2 0 0 0 -2 -2h-9a2 2 0 0 0 -2 2v9a2 2 0 0 0 2 2h3"
        case "memory": path = "M6 5a2 2 0 0 1 2 -2h8a2 2 0 0 1 2 2v16l-6 -4l-6 4z"
        case "task": path = "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0 M9 12l2 2l4 -4"
        case "quote": path = "M9 14l-4-4 4-4M5 10h11a4 4 0 1 1 0 8h-1"
        case "check": path = "m5 12 5 5 10-10"
        case "options": path = "M4 7h9m4 0h3M4 17h3m4 0h9 M13 7a2 2 0 1 0 4 0a2 2 0 1 0 -4 0 M7 17a2 2 0 1 0 4 0a2 2 0 1 0 -4 0"
        case "down": path = "M12 5v14 M5 12l7 7l7 -7"
        case "voice": path = "M4 10v4M8 6v12M12 3v18M16 8v8M20 10v4"
        case "context": path = "M4 9l8 -4l8 4l-8 4zM4 13l8 4l8 -4M4 17l8 4l8 -4"
        case "save": path = "M4 17v2a1 1 0 0 0 1 1h14a1 1 0 0 0 1 -1v-2 M12 3v12m-5 -5l5 5l5 -5"
        case "folder": path = "M3 7a2 2 0 0 1 2 -2h5l2 2h7a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2z"
        default: path = "M15 7l-8 8a3 3 0 0 0 4 4l9 -9a5 5 0 0 0 -7 -7l-10 10a7 7 0 0 0 10 10l8 -8"
        }
        return path
    }

    static func icon(_ name: String) -> String {
        #"<svg aria-hidden="true" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8"><path d="\#(iconPath(name))"/></svg>"#
    }

    // Keep the 16 pt glyph and its 28 pt background in one SVG coordinate
    // system. Only this group scales, leaving the button's hit area fixed.
    static func actionIcon(_ name: String) -> String {
        #"""
        <svg aria-hidden="true" width="28" height="28" viewBox="-9 -9 42 42" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.8">
        <g class="press-face"><rect x="-9" y="-9" width="42" height="42" rx="12" stroke="none"/><path d="\#(iconPath(name))"/></g></svg>
        """#
    }

    static func button(_ action: String, _ title: String, _ glyph: String? = nil, value: String = "", footer: Bool = false) -> String {
        let label = escape(title)
        let hint = footer ? "data-tooltip" : #"title="\#(label)""#
        let content = glyph.map(footer ? actionIcon : icon) ?? label
        return #"<button type="button" data-action="\#(action)" data-value="\#(escape(value))" aria-label="\#(label)" \#(hint)>\#(content)</button>"#
    }

    static func user(_ text: String, en: Bool) -> String {
        var body = text
        var quoted = ""
        if let reply = TranscriptQuote.split(text) {
            body = reply.rest
            quoted = #"<details class="quoted"><summary>\#(escape(reply.header))</summary><div>\#(escape(reply.excerpt))</div></details>"#
        }
        return #"<div class="bubble" data-key="bubble">\#(quoted)<div class="message-plain">\#(escape(body))</div><button class="fold" hidden></button></div>"#
    }

    static func footer(_ entry: ReaderRow, time: String, en: Bool) -> String {
        var html = ""
        if entry.replay { html += en ? "Replay test " : "回放验收 " }
        html += "<time>\(escape(time))</time>"
        if entry.voice == true { html += icon("voice") }
        if entry.interrupted { html += en ? "Interrupted" : "已打断" }
        if entry.context > 0 { html += icon("context") + String(entry.context) }
        html += button("message", en ? "Copy message" : "复制消息", "copy", footer: true)
        html += button("memory", en ? "Save to memory" : "保存为记忆", "memory", footer: true)
        html += button("task", en ? "Create a to-do" : "创建待办", "task", footer: true)
        return #"<footer data-key="footer">\#(html)</footer>"#
    }

    static func files(_ source: String, root: URL, projects: [URL], en: Bool) -> String {
        guard source.contains("](") || source.contains("\u{60}") || source.contains("/") else { return "" }
        var seen = Set<URL>(), previews = "", chips = ""
        for file in TranscriptFile.candidates(in: source) {
            let folder = file.base(root, projects: projects)
            guard let url = file.resolve(in: folder), seen.insert(url).inserted else { continue }
            let path = file.id
            let name = escape(url.lastPathComponent + file.location)
            if file.media && !source.contains("![") {
                previews += #"<button class="md-image" data-action="image" data-value="\#(escape(path))">\#(name)</button>"#
            }
            chips += #"<div class="chip"><button data-action="file" data-value="\#(escape(path))">\#(icon("attachment"))<span>\#(name)</span></button>"#
            if file.regular(in: folder) != nil {
                chips += button("save", en ? "Save as…" : "另存为…", "save", value: path)
            }
            chips += button("reveal", en ? "Show in Finder" : "在访达中显示", "folder", value: path)
            chips += button("path", en ? "Copy path" : "复制路径", "copy", value: path) + "</div>"
        }
        return chips.isEmpty ? "" : previews + #"<div class="files">\#(chips)</div>"#
    }
}

/// Rows use the turn ID during generation and after persistence. A change to
/// the composer or a token in another row cannot invalidate a finished reply.
struct ReaderRow: Equatable, Sendable {
    let id: String
    var turn: String
    var user = false
    var text = ""
    var activity: ChatActivity?
    var team: WorkJournal?
    var live = false
    var voice = false
    var waiting = false
    var full = false
    var fold = false
    var peer: String?
    var attachments: [String]?
    var tools: [String]?
    var failure: ChatFailure?
    var time: Date?
    var context = 0
    var replay = false
    var interrupted = false

    init(id: String, text: String, user: Bool = false) {
        self.id = id
        turn = id
        self.text = text
        self.user = user
        live = true
    }
    init(_ entry: Entry) {
        id = entry.id.uuidString
        user = entry.user
        turn = !user ? entry.activity?.id.uuidString ?? id : id
        text = entry.text
        activity = entry.activity
        team = entry.team
        voice = entry.voice == true
        full = entry.scope == HomeAccess.full.rawValue
        peer = entry.peer.map { $0.provider.title + " · " + $0.title }
        attachments = entry.attachments
        tools = entry.tools
        failure = entry.failure
        time = entry.time
        context = entry.contextCount
        replay = entry.replaySample == true
        interrupted = entry.interrupted == true
        fold = !user && peer == nil && team == nil && entry.goal == nil && failure == nil &&
            entry.workReceipts?.isEmpty != false && entry.scheduleReceipts?.isEmpty != false
    }

    func html(en: Bool, root: URL?, projects: [URL], parser: inout StreamingMarkdown,
              clock: DateFormatter, incremental: Bool = false) -> String {
        var body = ""
        if let peer { body += "<div class=\"meta\">\(ReaderHTML.escape(peer))</div>" }
        if user {
            if let attachments, !attachments.isEmpty {
                body += "<div class=\"meta\">\(ReaderHTML.icon("attachment")) \(ReaderHTML.escape(attachments.joined(separator: " · ")))</div>"
            }
            body += ReaderHTML.user(text, en: en)
        }
        if let activity, !user || failure != nil {
            body += ReaderActivity.render(activity, en: en, writing: live && !text.isEmpty, voice: voice, reply: user ? nil : text)
        }
        if let team, !live { body += ReaderActivity.team(team, en: en) }
        if waiting {
            body += #"<div class="meta working" role="status">\#(ReaderHTML.escape(text))</div>"#
        } else if !user && !text.isEmpty {
            let blocks: [WorkMarkdown.Block]
            var retained = 0
            if live {
                parser.update(text)
                // Only reuse parser-confirmed pieces from the version currently
                // displayed. Full reparses and turn completion emit all blocks.
                if incremental && parser.pieces.count > 1 {
                    retained = parser.pieces.prefix(parser.reused).reduce(0) { $0 + $1.blocks.count }
                }
                blocks = Array(parser.blocks.dropFirst(retained))
            } else {
                blocks = WorkMarkdown(text).blocks
            }
            let simple = fold && blocks.allSatisfy { block in
                guard case .prose(let value, 0) = block.content else { return false }
                return block.nest == WorkMarkdown.Nest() && value.runs.count <= 1 &&
                       value.runs.first?.link == nil && !InlineMath.contains(value)
            }
            let html = ReaderMarkdown.render(blocks, en: en, streaming: live)
            body += #"<section data-key="answer" data-retained="\#(retained)" class="markdown\#(simple ? " foldable" : "")">\#(html)</section>"#
            if simple { body += #"<button class="fold" hidden></button>"# }
            if let root, !live { body += ReaderHTML.files(text, root: root, projects: full ? projects : [], en: en) }
        }
        if let team, live { body += ReaderActivity.team(team, en: en) }
        if let failure {
            var issue = ReaderHTML.escape(failure.message(en)) + ReaderHTML.button("edit", en ? "Edit again" : "重新编辑")
            if failure == .authorization { issue += ReaderHTML.button("account", en ? "Account" : "账户") }
            body += #"<div class="issue">\#(issue)</div>"#
        }
        if activity == nil, let tools, !tools.isEmpty {
            let titles = tools.compactMap(HomeTool.init(rawValue:)).map { $0.label(en) }.joined(separator: " · ")
            body += #"<div class="meta">\#(ReaderHTML.escape(titles))</div>"#
        }
        if let time { body += ReaderHTML.footer(self, time: clock.string(from: time), en: en) }
        return body
    }
}
