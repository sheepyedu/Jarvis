import Foundation

/// Only markup written by the reader is interpreted. Chat, tool and file
/// strings always enter as escaped text or quoted attributes.
enum ReaderHTML {
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    static func icon(_ glyph: ReaderIcon) -> String {
        #"<svg aria-hidden="true" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2">\#(glyph.reference)</svg>"#
    }

    // 45 SVG units at 30 pt keep the glyph at 16 pt and the corner at 8 pt.
    // Scale the background and strokes together, never the hit area.
    static func actionIcon(_ glyph: ReaderIcon) -> String {
        #"""
        <svg aria-hidden="true" width="30" height="30" viewBox="-10.5 -10.5 45 45" fill="none" stroke="currentColor" stroke-linecap="round" stroke-linejoin="round" stroke-width="2">
        <g class="press-face"><rect x="-10.5" y="-10.5" width="45" height="45" rx="12" stroke="none"/>\#(glyph.paths)</g></svg>
        """#
    }

    static func button(_ action: String, _ title: String, _ glyph: ReaderIcon? = nil, value: String = "", footer: Bool = false) -> String {
        let label = escape(title)
        let hint = footer ? "data-tooltip" : #"title="\#(label)""#
        let style = glyph == nil ? "" : #" class="reader-action""#
        let content = glyph.map(actionIcon) ?? label
        return #"<button type="button"\#(style) data-action="\#(action)" data-value="\#(escape(value))" aria-label="\#(label)" \#(hint)>\#(content)</button>"#
    }

    static func quotedMarkdown(_ source: String, en: Bool) -> String {
        let html = ReaderMarkdown.render(WorkMarkdown(source).blocks, en: en, streaming: false, quoted: true)
        return #"<section class="markdown">\#(html)</section>"#
    }

    static func user(_ text: String, en: Bool) -> String {
        let draft = TranscriptQuote.Draft(text)
        var quoted = ""
        for reference in draft.references {
            let excerpt = reference.language == nil ? "<div>\(escape(reference.markdown))</div>"
                : quotedMarkdown(reference.markdown, en: en)
            quoted += #"<details class="quoted"><summary>\#(escape(reference.header))</summary>\#(excerpt)</details>"#
        }
        return #"<div class="bubble" data-key="bubble">\#(quoted)<div class="message-plain">\#(escape(draft.text))</div><button class="fold" hidden></button></div>"#
    }

    static func footer(_ entry: ReaderRow, time: String, en: Bool) -> String {
        var html = ""
        if entry.replay { html += en ? "Replay test " : "回放验收 " }
        html += "<time>\(escape(time))</time>"
        if entry.voice == true { html += icon(.audioLines) }
        if entry.interrupted { html += en ? "Interrupted" : "已打断" }
        if entry.context > 0 { html += icon(.bookAI) + String(entry.context) }
        html += button("message", en ? "Copy message" : "复制消息", .copy, footer: true)
        html += button("memory", en ? "Save to memory" : "保存为记忆", .bookmark, footer: true)
        html += button("task", en ? "Create a to-do" : "创建待办", .circleCheck, footer: true)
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
            chips += #"<div class="chip"><button data-action="file" data-value="\#(escape(path))">\#(icon(.paperclip))<span>\#(name)</span></button>"#
            if file.regular(in: folder) != nil {
                chips += button("save", en ? "Save as…" : "另存为…", .download, value: path)
            }
            chips += button("reveal", en ? "Show in Finder" : "在访达中显示", .folder, value: path)
            chips += button("path", en ? "Copy path" : "复制路径", .copy, value: path) + "</div>"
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
    var agents = [ReaderAgent]()
    var summarizing = false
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
        attachments = entry.attachments
        tools = entry.tools
        failure = entry.failure
        time = entry.time
        context = entry.contextCount
        replay = entry.replaySample == true
        interrupted = entry.interrupted == true
        fold = !user && team == nil && entry.goal == nil && failure == nil &&
            entry.agentReceipts?.isEmpty != false && entry.scheduleReceipts?.isEmpty != false
    }

    func html(en: Bool, root: URL?, projects: [URL], parser: inout StreamingMarkdown,
              clock: DateFormatter, incremental: Bool = false) -> String {
        var body = ""
        if user {
            if let attachments, !attachments.isEmpty {
                body += #"<div class="files sent-files">"#
                for (index, name) in attachments.enumerated() {
                    let label = ReaderHTML.escape(name)
                    let hint = (en ? "Preview attachment" : "预览附件") + " · " + label
                    body += #"<div class="chip"><button type="button" data-action="attachment" data-value="\#(index)" aria-label="\#(hint)" title="\#(hint)">\#(ReaderHTML.icon(.paperclip))<span>\#(label)</span></button></div>"#
                }
                body += "</div>"
            }
            body += ReaderHTML.user(text, en: en)
        }
        if let activity, !user || failure != nil {
            body += ReaderActivity.render(activity, en: en, writing: live && !text.isEmpty, voice: voice, reply: user ? nil : text)
        }
        if let team, !live { body += ReaderActivity.team(team, en: en) }
        if !agents.isEmpty || summarizing {
            body += ReaderActivity.agents(agents, en: en, summarizing: summarizing)
        }
        if waiting {
            body += #"<div class="meta working" role="status">\#(ReaderHTML.icon(.loader))\#(ReaderHTML.escape(text))</div>"#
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

/// Kubai Icons 0.39.1, svg-line. MIT, see Resources/Kubai-LICENSE.txt.
/// Raw values are the asset names shared with the native icon gallery.
enum ReaderIcon: String, CaseIterable {
    case copy
    case bookmark
    case circleCheck = "circle-check"
    case reply
    case check
    case sliders
    case arrowDown = "arrow-down"
    case audioLines = "audio-lines"
    case bookAI = "book-ai"
    case download
    case folder
    case paperclip
    case squareTerminal = "square-terminal"
    case history
    case sparkles
    case list
    case messageSquare = "message-square"
    case image
    case users
    case cornerDownRight = "corner-down-right"
    case chevronRight = "chevron-right"
    case circleAlert = "circle-alert"
    case circleStop = "circle-stop"
    case loader
    case circleHelp = "circle-help"
    case plus
    case minus
    case chevronLeft = "chevron-left"

    // Mount masks and reusable paths once, outside the changing transcript.
    // Each source SVG uses local mask IDs. Prefix them to prevent collisions.
    static let definitions: String = {
        let groups = allCases.filter { $0 != .loader }.map { #"<g id="kubai-\#($0.rawValue)">\#($0.paths)</g>"# }.joined()
        return #"""
        <svg aria-hidden="true" width="0" height="0" style="position:absolute;pointer-events:none"><defs>
        <mask id="kubai-copy-mask-0" maskUnits="userSpaceOnUse" x="-6" y="-6" width="36" height="36"><rect x="-6" y="-6" width="36" height="36" fill="#fff"/><path d="M9 13.5C9 11.643 9 10.464 9.732 9.732C10.464 9 11.643 9 13.5 9L16.5 9C18.357 9 19.536 9 20.268 9.732C21 10.464 21 11.643 21 13.5L21 16.5C21 18.357 21 19.536 20.268 20.268C19.536 21 18.357 21 16.5 21L13.5 21C11.643 21 10.464 21 9.732 20.268C9 19.536 9 18.357 9 16.5Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/></mask>
        <mask id="kubai-sliders-mask-0" maskUnits="userSpaceOnUse" x="-6" y="-6" width="36" height="36"><rect x="-6" y="-6" width="36" height="36" fill="#fff"/><path d="M13.5 6A3 3 0 1 1 19.5 6A3 3 0 1 1 13.5 6Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/><path d="M4.5 18A3 3 0 1 1 10.5 18A3 3 0 1 1 4.5 18Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/></mask>
        <mask id="kubai-sliders-mask-2" maskUnits="userSpaceOnUse" x="-6" y="-6" width="36" height="36"><rect x="-6" y="-6" width="36" height="36" fill="#fff"/><path d="M4.5 18A3 3 0 1 1 10.5 18A3 3 0 1 1 4.5 18Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/></mask>
        <mask id="kubai-users-mask-0" maskUnits="userSpaceOnUse" x="-6" y="-6" width="36" height="36"><rect x="-6" y="-6" width="36" height="36" fill="#fff"/><path d="M4.9 7.75A3.5999999999999996 3.5999999999999996 0 1 1 12.1 7.75A3.5999999999999996 3.5999999999999996 0 1 1 4.9 7.75Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/><path d="M2 18.913C2 16.752 3.752 15 5.913 15L11.087 15C13.248 15 15 16.752 15 18.913L15 18.913C15 19.513 14.513 20 13.913 20L3.087 20C2.487 20 2 19.513 2 18.913Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/></mask>
        <mask id="kubai-users-mask-2" maskUnits="userSpaceOnUse" x="-6" y="-6" width="36" height="36"><rect x="-6" y="-6" width="36" height="36" fill="#fff"/><path d="M2 18.913C2 16.752 3.752 15 5.913 15L11.087 15C13.248 15 15 16.752 15 18.913L15 18.913C15 19.513 14.513 20 13.913 20L3.087 20C2.487 20 2 19.513 2 18.913Z" fill="#000" stroke="#000" stroke-width="5.5" stroke-linejoin="round"/></mask>
        \#(groups)
        </defs></svg>
        """#
    }()

    // Keep animated strokes in the visible SVG so WebKit can style each one
    // separately and stop animating when the last waiting row disappears.
    var reference: String { self == .loader ? paths : ##"<use href="#kubai-\##(rawValue)"/>"## }

    private static let loaderStrokes: String = {
        let paths = [
            "M12 6.25V2", "M16.066 7.934L19.071 4.929", "M17.75 12H22", "M16.066 16.066L19.071 19.071",
            "M12 17.75V22", "M7.934 16.066L4.929 19.071", "M6.25 12H2", "M7.934 7.934L4.929 4.929"
        ]
        return paths.enumerated().map { index, path in
            #"<path class="kubai-loader-stroke" d="\#(path)" style="animation-delay:\#((index - paths.count) * 90)ms"/>"#
        }.joined()
    }()

    // Inherit the SVG's rounded stroke and tint. Solid accents have no stroke.
    fileprivate var paths: String {
        switch self {
        case .copy:
            ##"<g mask="url(#kubai-copy-mask-0)"><path d="M3 7.5C3 5.643 3 4.464 3.732 3.732C4.464 3 5.643 3 7.5 3L10.5 3C12.357 3 13.536 3 14.268 3.732C15 4.464 15 5.643 15 7.5L15 10.5C15 12.357 15 13.536 14.268 14.268C13.536 15 12.357 15 10.5 15L7.5 15C5.643 15 4.464 15 3.732 14.268C3 13.536 3 12.357 3 10.5Z"/></g><path d="M9 13.5C9 11.643 9 10.464 9.732 9.732C10.464 9 11.643 9 13.5 9L16.5 9C18.357 9 19.536 9 20.268 9.732C21 10.464 21 11.643 21 13.5L21 16.5C21 18.357 21 19.536 20.268 20.268C19.536 21 18.357 21 16.5 21L13.5 21C11.643 21 10.464 21 9.732 20.268C9 19.536 9 18.357 9 16.5Z"/>"##
        case .bookmark:
            ##"<path d="M5 6.95C5 4.907 5 3.611 5.805 2.805C6.611 2 7.907 2 9.95 2L14.05 2C16.093 2 17.389 2 18.195 2.805C19 3.611 19 4.907 19 6.95L19 19.583C19 20.415 19 21.121 18.561 21.561C18.121 22 17.415 22 16.583 22L16.583 22C16.417 22 16.256 22 16.124 21.943C15.992 21.887 15.881 21.771 15.767 21.65L12 17.7L8.233 21.65C8.119 21.771 8.008 21.887 7.876 21.943C7.744 22 7.583 22 7.417 22L7.417 22C6.585 22 5.879 22 5.439 21.561C5 21.121 5 20.415 5 19.583Z"/>"##
        case .circleCheck:
            ##"<path d="M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12Z"/><path d="M7.2 12.4L10.57 15.77L16.79 8.94"/>"##
        case .reply:
            ##"<path d="M3 9L15 9C16.591 9 18.117 9.632 19.243 10.757C20.368 11.883 21 13.409 21 15L21 21"/><path d="M9 3L3 9L9 15"/>"##
        case .check:
            ##"<path d="M2.991 11.784L9.316 18.11L20.991 5.29"/>"##
        case .sliders:
            ##"<g mask="url(#kubai-sliders-mask-0)"><path d="M3 6L21 6"/></g><g mask="url(#kubai-sliders-mask-0)"><path d="M3 18L21 18"/></g><g mask="url(#kubai-sliders-mask-2)"><path d="M13.5 6A3 3 0 1 1 19.5 6A3 3 0 1 1 13.5 6Z"/></g><path d="M4.5 18A3 3 0 1 1 10.5 18A3 3 0 1 1 4.5 18Z"/>"##
        case .arrowDown:
            ##"<path d="M12 3.3L12 19.3M19.5 11.8L12 19.3L4.5 11.8"/>"##
        case .audioLines:
            ##"<path d="M4 8L4 16"/><path d="M8 5L8 19"/><path d="M12 3L12 21"/><path d="M16 7L16 17"/><path d="M20 9L20 15"/>"##
        case .bookAI:
            ##"<path d="M20 14.8C20 17.772 20 19.657 18.828 20.828C17.657 22 15.772 22 12.8 22L8.5 22C6.643 22 5.464 22 4.732 21.268C4 20.536 4 19.357 4 17.5L4 7.4C4 5.171 4 3.757 4.879 2.879C5.757 2 7.171 2 9.4 2L12.8 2"/><path d="M20 17L6.5 17C5.119 17 4 18.119 4 19.5L4 19.5"/><path d="M17.009 3.376C17.418 2.433 17.606 2 18 2C18.394 2 18.582 2.433 18.991 3.376L19.372 4.254C19.418 4.362 19.452 4.44 19.506 4.494C19.56 4.548 19.638 4.582 19.746 4.628L20.624 5.009C21.567 5.418 22 5.606 22 6C22 6.394 21.567 6.582 20.624 6.991L19.746 7.372C19.638 7.418 19.56 7.452 19.506 7.506C19.452 7.56 19.418 7.638 19.372 7.746L18.991 8.624C18.582 9.567 18.394 10 18 10C17.606 10 17.418 9.567 17.009 8.624L16.628 7.746C16.582 7.638 16.548 7.56 16.494 7.506C16.44 7.452 16.362 7.418 16.254 7.372L15.376 6.991C14.433 6.582 14 6.394 14 6C14 5.606 14.433 5.418 15.376 5.009L16.254 4.628C16.362 4.582 16.44 4.548 16.494 4.494C16.548 4.44 16.582 4.362 16.628 4.254Z"/>"##
        case .download:
            ##"<path d="M3 14L3 15C3 16.591 3.632 18.117 4.757 19.243C5.883 20.368 7.409 21 9 21L15 21C16.591 21 18.117 20.368 19.243 19.243C20.368 18.117 21 16.591 21 15L21 14"/><path d="M12 3L12 16.2"/><path d="M6.5 10.7L12 16.2L17.5 10.7"/>"##
        case .folder:
            ##"<path d="M2 6.06C2 4.797 2 3.996 2.498 3.498C2.996 3 3.797 3 5.06 3L7.602 3C8.138 3 8.521 3 8.829 3.148C9.137 3.296 9.376 3.595 9.711 4.013L10.76 5.324C10.983 5.603 11.142 5.803 11.347 5.901C11.553 6 11.808 6 12.165 6L17.05 6C19.093 6 20.389 6 21.195 6.805C22 7.611 22 8.907 22 10.95L22 15.15C22 17.565 22 19.096 21.048 20.048C20.096 21 18.565 21 16.15 21L7.85 21C5.435 21 3.904 21 2.952 20.048C2 19.096 2 17.565 2 15.15Z"/><path d="M6.75 10L17.25 10"/>"##
        case .paperclip:
            ##"<path d="M14 8.5V15A2 2 0 0 1 10 15V6.5A4.5 4.5 0 0 1 19 6.5V15A7 7 0 0 1 5 15V6"/>"##
        case .squareTerminal:
            ##"<path d="M3 10.2C3 7.228 3 5.343 4.172 4.172C5.343 3 7.228 3 10.2 3L13.8 3C16.772 3 18.657 3 19.828 4.172C21 5.343 21 7.228 21 10.2L21 13.8C21 16.772 21 18.657 19.828 19.828C18.657 21 16.772 21 13.8 21L10.2 21C7.228 21 5.343 21 4.172 19.828C3 18.657 3 16.772 3 13.8Z"/><path d="M7 8L11 12L7 16"/><path d="M13.5 16L17 16"/>"##
        case .history:
            ##"<path d="M4.281 10.865A8.25 8.25 0 1 1 6.416 18.834"/><path d="M2.93 7.26L4.281 10.865L7.886 9.514"/><path d="M12 13L12 8.75"/><path d="M12 13L15.825 13"/>"##
        case .sparkles:
            ##"<path d="M9.344 7.244C9.986 5.021 10.223 4.2 10.9 4.2C11.577 4.2 11.814 5.021 12.456 7.244L13.282 10.103C13.339 10.3 13.379 10.439 13.47 10.53C13.561 10.621 13.7 10.661 13.897 10.718L16.756 11.544C18.979 12.186 19.8 12.423 19.8 13.1C19.8 13.777 18.979 14.014 16.756 14.656L13.897 15.482C13.7 15.539 13.561 15.579 13.47 15.67C13.379 15.761 13.339 15.9 13.282 16.097L12.456 18.956C11.814 21.179 11.577 22 10.9 22C10.223 22 9.986 21.179 9.344 18.956L8.518 16.097C8.461 15.9 8.421 15.761 8.33 15.67C8.239 15.579 8.1 15.539 7.903 15.482L5.044 14.656C2.821 14.014 2 13.777 2 13.1C2 12.423 2.821 12.186 5.044 11.544L7.903 10.718C8.1 10.661 8.239 10.621 8.33 10.53C8.421 10.439 8.461 10.3 8.518 10.103Z"/><path d="M19.098 2.104C19.347 1.307 19.442 1 19.7 1C19.958 1 20.053 1.307 20.302 2.104L20.624 3.139C20.647 3.214 20.663 3.267 20.698 3.302C20.733 3.337 20.786 3.353 20.861 3.376L21.896 3.698C22.693 3.947 23 4.042 23 4.3C23 4.558 22.693 4.653 21.896 4.902L20.861 5.224C20.786 5.247 20.733 5.263 20.698 5.298C20.663 5.333 20.647 5.386 20.624 5.461L20.302 6.496C20.053 7.293 19.958 7.6 19.7 7.6C19.442 7.6 19.347 7.293 19.098 6.496L18.776 5.461C18.753 5.386 18.737 5.333 18.702 5.298C18.667 5.263 18.614 5.247 18.539 5.224L17.504 4.902C16.707 4.653 16.4 4.558 16.4 4.3C16.4 4.042 16.707 3.947 17.504 3.698L18.539 3.376C18.614 3.353 18.667 3.337 18.702 3.302C18.737 3.267 18.753 3.214 18.776 3.139Z" fill="currentColor" stroke="none"/>"##
        case .list:
            ##"<path d="M2.24 4A1.76 1.76 0 1 1 5.76 4A1.76 1.76 0 1 1 2.24 4Z" fill="currentColor" stroke="none"/><path d="M2.24 12A1.76 1.76 0 1 1 5.76 12A1.76 1.76 0 1 1 2.24 12Z" fill="currentColor" stroke="none"/><path d="M2.24 20A1.76 1.76 0 1 1 5.76 20A1.76 1.76 0 1 1 2.24 20Z" fill="currentColor" stroke="none"/><path d="M11 4L21 4"/><path d="M11 12L21 12"/><path d="M11 20L21 20"/>"##
        case .messageSquare:
            ##"<path d="M2 11.2C2 8.228 2 6.343 3.172 5.172C4.343 4 6.228 4 9.2 4L14.8 4C17.772 4 19.657 4 20.828 5.172C22 6.343 22 8.228 22 11.2L22 12.8C22 15.772 22 17.657 20.828 18.828C19.657 20 17.772 20 14.8 20L2 20Z"/><path d="M5.54 12A1.46 1.46 0 1 1 8.46 12A1.46 1.46 0 1 1 5.54 12Z" fill="currentColor" stroke="none"/><path d="M10.54 12A1.46 1.46 0 1 1 13.46 12A1.46 1.46 0 1 1 10.54 12Z" fill="currentColor" stroke="none"/><path d="M15.54 12A1.46 1.46 0 1 1 18.46 12A1.46 1.46 0 1 1 15.54 12Z" fill="currentColor" stroke="none"/>"##
        case .image:
            ##"<path d="M2 9.85C2 7.435 2 5.904 2.952 4.952C3.904 4 5.435 4 7.85 4L16.15 4C18.565 4 20.096 4 21.048 4.952C22 5.904 22 7.435 22 9.85L22 14.15C22 16.565 22 18.096 21.048 19.048C20.096 20 18.565 20 16.15 20L7.85 20C5.435 20 3.904 20 2.952 19.048C2 18.096 2 16.565 2 14.15Z"/><path d="M6.589 20A12.8 12.8 0 0 1 22 13.641"/><path d="M5.6 9.44A1.84 1.84 0 1 1 9.28 9.44A1.84 1.84 0 1 1 5.6 9.44Z" fill="currentColor" stroke="none"/>"##
        case .users:
            ##"<g mask="url(#kubai-users-mask-0)"><path d="M14.25 7.25A3 3 0 1 1 20.25 7.25A3 3 0 1 1 14.25 7.25Z"/></g><g mask="url(#kubai-users-mask-0)"><path d="M15 18.5C15 16.567 16.567 15 18.5 15L18.5 15C20.433 15 22 16.567 22 18.5L22 18.684C22 18.684 22 19.268 21.634 19.634C21.268 20 20.684 20 20.684 20L16.316 20C16.316 20 15.732 20 15.366 19.634C15 19.268 15 18.684 15 18.684Z"/></g><g mask="url(#kubai-users-mask-2)"><path d="M4.9 7.75A3.5999999999999996 3.5999999999999996 0 1 1 12.1 7.75A3.5999999999999996 3.5999999999999996 0 1 1 4.9 7.75Z"/></g><path d="M2 18.913C2 16.752 3.752 15 5.913 15L11.087 15C13.248 15 15 16.752 15 18.913L15 18.913C15 19.513 14.513 20 13.913 20L3.087 20C2.487 20 2 19.513 2 18.913Z"/>"##
        case .cornerDownRight:
            ##"<path d="M3 3L3 9.5C3 10.959 3.579 12.358 4.611 13.389C5.642 14.421 7.041 15 8.5 15L21 15M15.5 9.5L21 15L15.5 20.5"/>"##
        case .chevronRight:
            ##"<path d="M8 20L16 12L8 4"/>"##
        case .circleAlert:
            ##"<path d="M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12Z"/><path d="M12 6.25L12 12.75"/><path d="M10.4 17A1.6 1.6 0 1 1 13.6 17A1.6 1.6 0 1 1 10.4 17Z" fill="currentColor" stroke="none"/>"##
        case .circleStop:
            ##"<path d="M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12Z"/><path d="M5 8.15C5 6.85 5 6.025 5.513 5.513C6.025 5 6.85 5 8.15 5L15.85 5C17.15 5 17.975 5 18.487 5.513C19 6.025 19 6.85 19 8.15L19 15.85C19 17.15 19 17.975 18.487 18.487C17.975 19 17.15 19 15.85 19L8.15 19C6.85 19 6.025 19 5.513 18.487C5 17.975 5 17.15 5 15.85Z" fill="none" stroke="currentColor" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" transform="translate(12 12) scale(0.5) translate(-12 -12)"/>"##
        case .loader:
            Self.loaderStrokes
        case .circleHelp:
            ##"<path d="M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12Z"/><path d="M9.344 8.138A2.75 2.75 0 1 1 12 11.6V13.3"/><path d="M10.4 17.4A1.6 1.6 0 1 1 13.6 17.4A1.6 1.6 0 1 1 10.4 17.4Z" fill="currentColor" stroke="none"/>"##
        case .plus:
            ##"<path d="M12 3L12 21M3 12L21 12"/>"##
        case .minus:
            ##"<path d="M3 12L21 12"/>"##
        case .chevronLeft:
            ##"<path d="M16 4L8 12L16 20"/>"##
        }
    }
}
