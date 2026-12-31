import SwiftUI

// In-conversation find query, kept-match and tab-switch behavior.
// Search text and selection live only in this process. Never persist excerpts or transcripts.
struct TranscriptFind {
    static let request = Notification.Name("Jarvis.FindInConversation")
    enum Scope: Hashable { case home(UUID?) }
    enum Row: Hashable, Sendable { case message(UUID), live }
    struct Source: Equatable, Sendable {
        let row: Row
        let text: String
        init(_ row: Row, _ text: String) { self.row = row; self.text = text }
    }
    struct Location: Equatable, Sendable {
        let row: Row
        let ordinal: Int
    }
    struct Match: Equatable, Sendable {
        let location: Location
        let source: Int
        let range: NSRange
    }
    struct Search: Equatable, Sendable {
        let query: String
        let sources: [Source]
        func matches() -> [Match] {
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            var results = [Match]()
            for (index, source) in sources.enumerated() {
                let body = source.text as NSString
                var offset = 0, ordinal = 0
                while offset < body.length {
                    if Task.isCancelled { return [] }
                    let range = body.range(of: query, options: .caseInsensitive,
                                           range: NSRange(location: offset, length: body.length - offset))
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    results.append(.init(location: .init(row: source.row, ordinal: ordinal), source: index, range: range))
                    offset = NSMaxRange(range)
                    ordinal += 1
                }
            }
            return results
        }
    }
    struct Saved {
        var open = false
        var query = ""
        var selected: Location?
    }
    @MainActor enum Memory {
        private static var tabs: [(Scope,Saved)] = []
        static func load(_ key: Scope) -> Saved { tabs.first { $0.0 == key }?.1 ?? Saved() }
        static func save(_ value: Saved, for key: Scope) {
            tabs.removeAll { $0.0 == key }
            if tabs.count >= 32 { tabs.removeFirst() }
            tabs.append((key, value))
        }
    }
    struct Selection {
        var results: [Match] = []
        var current = 0
        var active: Match? { results.indices.contains(current) ? results[current] : nil }
        mutating func load(_ hits: [Match], keeping location: Location?) {
            results = hits
            current = location.flatMap { point in hits.firstIndex { $0.location == point } } ?? 0
        }
        mutating func step(_ amount: Int) {
            guard !results.isEmpty else { return }
            current = (current + results.count + amount % results.count) % results.count
        }
    }
    struct Jump: Equatable {
        let row: Row
        let y: CGFloat
        let id = UUID()
    }
}
private enum FindJumpKey: EnvironmentKey {
    static let defaultValue: TranscriptFind.Jump? = nil
}
private enum FindHighlightKey: EnvironmentKey {
    static let defaultValue: TranscriptFind.Row? = nil
}
extension EnvironmentValues {
    var findJump: TranscriptFind.Jump? {
        get { self[FindJumpKey.self] }
        set { self[FindJumpKey.self] = newValue }
    }
    var findHighlight: TranscriptFind.Row? {
        get { self[FindHighlightKey.self] }
        set { self[FindHighlightKey.self] = newValue }
    }
}
private struct TranscriptFindRow: ViewModifier {
    @Environment(\.findHighlight) private var current
    let row: TranscriptFind.Row
    func body(content: Content) -> some View {
        content.background {
            if row == current {
                RoundedRectangle(cornerRadius: 12).fill(.orange.opacity(0.085))
                    .stroke(.orange.opacity(0.8),lineWidth:1.25).padding(-3)
                    .allowsHitTesting(false)
            }
        }
    }
}
extension View {
    func findRow(_ row: TranscriptFind.Row) -> some View { modifier(TranscriptFindRow(row:row)).id(row) }
}

private struct TranscriptFindKeys: NSViewRepresentable {
    var open: Bool
    var show: () -> Void
    var close: () -> Void
    var step: (Int) -> Void
    final class Surface: NSView {
        var handle: ((NSEvent)->Bool)?
        var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            remove()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isKeyWindow, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil,
                      (window.firstResponder as? NSTextView)?.hasMarkedText() != true,
                      self.handle?(event) == true else { return event }
                return nil
            }
        }
        func remove() { if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil } }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.remove(); view.handle = nil }
    func updateNSView(_ view: Surface, context: Context) {
        view.handle = { event in
            let flags = event.modifierFlags.intersection([.command,.control,.option,.shift])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if flags == [.shift, .command] && key == "f" { show(); return true }
            guard open else { return false }
            if flags.isEmpty && event.keyCode == 53 { close(); return true }
            if key == "g" && (flags == .command || flags == [.command,.shift]) {
                step(flags.contains(.shift) ? -1 : 1)
                return true
            }
            return false
        }
    }
}

struct TranscriptFindPanel: ViewModifier {
    let scope: TranscriptFind.Scope
    let english: Bool
    let returnFocus: () -> Void
    let sources: () -> [TranscriptFind.Source]
    @State private var saved = TranscriptFind.Saved()
    @State private var cursor = TranscriptFind.Selection()
    @State private var displayed = [TranscriptFind.Source]()
    @State private var jump: TranscriptFind.Jump?
    @State private var seek = false
    @FocusState private var focused: Bool
    private var search: TranscriptFind.Search {
        let query = saved.open ? saved.query : ""
        return .init(query:query,sources:query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? [] : sources())
    }
    func body(content: Content) -> some View {
        let request = search
        content.environment(\.findHighlight, saved.open ? cursor.active?.location.row : nil)
            .environment(\.findJump, jump)
            .background {
                TranscriptFindKeys(open:saved.open,show:show,close:close,step:step).frame(width:0,height:0)
            }
            .overlay(alignment:.topTrailing) {
                if saved.open { bar.padding(8) }
            }
            .onReceive(NotificationCenter.default.publisher(for: TranscriptFind.request)) { note in
                if (note.object as? TranscriptFind.Scope) == scope { show() }
            }
            .onAppear { saved = TranscriptFind.Memory.load(scope) }
            .onChange(of: scope) { old, next in
                TranscriptFind.Memory.save(saved, for: old)
                jump = nil
                cursor = TranscriptFind.Selection()
                displayed = []
                saved = TranscriptFind.Memory.load(next)
                seek = saved.open && !saved.query.isEmpty
            }
            .onDisappear { TranscriptFind.Memory.save(saved, for:scope) }
            .task(id: SearchTask(scope: scope, query: request)) {
                let job = Task.detached(priority:.userInitiated) { request.matches() }
                let hits = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
                guard !Task.isCancelled else { return }
                displayed = request.sources
                cursor.load(hits,keeping:saved.selected)
                if seek { seek = false; reveal() }
                else if !request.query.isEmpty { saved.selected = cursor.active?.location }
            }
    }
    private struct SearchTask: Equatable {
        let scope: TranscriptFind.Scope
        let query: TranscriptFind.Search
    }

    private func show() {
        if !saved.open { saved.open = true; seek = !saved.query.isEmpty }
        DispatchQueue.main.async { if saved.open { focused = true } }
    }
    private func close() {
        let hadFocus = focused
        saved.open = false
        focused = false
        seek = false
        if hadFocus { returnFocus() }
    }
    private func step(_ direction: Int) {
        cursor.step(direction)
        reveal()
    }
    private func reveal() {
        saved.selected = cursor.active?.location
        guard let hit = cursor.active, displayed.indices.contains(hit.source) else { return }
        let length = displayed[hit.source].text.utf16.count
        let fraction = length > 1100 ? CGFloat(hit.range.location) / CGFloat(length) : 0.5
        jump = .init(row:hit.location.row,y:min(0.89,max(0.15,fraction)))
    }
    private func excerpt(_ hit: TranscriptFind.Match) -> Text {
        let text = displayed[hit.source].text as NSString
        let start = max(0,hit.range.location-17)
        let end = min(text.length,NSMaxRange(hit.range)+23)
        let context = text.rangeOfComposedCharacterSequences(for:NSRange(location:start,length:end-start))
        let left = text.substring(with:NSRange(location:context.location,length:hit.range.location-context.location))
        let right = text.substring(with:NSRange(location:NSMaxRange(hit.range),length:NSMaxRange(context)-NSMaxRange(hit.range)))
        let match = text.substring(with:hit.range)
        return Text("\(Text(verbatim:left))\(Text(verbatim:match).bold().foregroundColor(.orange))\(Text(verbatim:right))")
    }
    private var bar: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:8) {
                HStack(spacing: 7) {
                    Image(deskIcon:"magnifyingglass").foregroundStyle(.secondary).allowsHitTesting(false)
                    TextField(english ? "Find in chat" : "在对话中查找",text:Binding(
                        get:{saved.query}, set:{ text in
                            guard text != saved.query else {return}
                            saved.query = text
                            saved.selected = nil
                            seek = true
                        }))
                        .textFieldStyle(.plain).focused($focused).focusEffectDisabled()
                        .accessibilityIdentifier("chat.find.query")
                        .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                }
                .deskSearchSurface(focus: $focused)
                Text(cursor.active == nil ? (saved.query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                     ? "0/0" : (english ? "No results" : "无结果")) : "\(cursor.current + 1)/\(cursor.results.count)")
                    .deskFont(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Divider().frame(height:15)
                Button { step(-1) } label: { Image(deskIcon:"chevron.up") }
                    .deskBarControl(side: 24).disabled(cursor.active == nil).help(english ? "Previous · ⇧⌘G" : "上一处 · ⇧⌘G")
                Button { step(1) } label: { Image(deskIcon:"chevron.down") }
                    .deskBarControl(side: 24).disabled(cursor.active == nil).help(english ? "Next · ⌘G" : "下一处 · ⌘G")
                Button(action:close) { Image(deskIcon:"xmark") }.deskBarControl(side: 24).help(english ? "Close · Esc" : "关闭 · Esc")
            }
            .deskSearchRegion()
            if let hit = cursor.active, displayed.indices.contains(hit.source) {
                excerpt(hit).deskFont(.callout).lineLimit(1).truncationMode(.middle)
            }
        }.buttonStyle(.plain).padding(11).frame(maxWidth:350)
            .background(.regularMaterial,in:.rect(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(.quaternary))
            .shadow(color:.black.opacity(0.12),radius:6,y:3)
    }
}
