import SwiftUI

/// Only the visible tail is initially mounted. Older messages keep their
/// stable IDs when prepended, and Find continues to search the entire log.
struct TranscriptWindow {
    private(set) var first: Int?
    var session: UUID?
    static let batch = 12
    func start<Row>(_ rows: [Row], in id: UUID?, text: KeyPath<Row,String>) -> Int {
        if session == id, let first, first < rows.count { return first }
        var offset = rows.count, size = 0
        while offset > 0 && rows.count-offset < Self.batch {
            let next = rows[offset-1][keyPath: text].utf8.count
            if rows.count-offset >= 2 && size+next > 7000 { break }
            offset -= 1
            size += next
        }
        return offset
    }
    /// Window by estimated display height as well as byte count. A table or a
    /// paragraph with many lines can fill the screen with very few bytes.
    func homeStart(_ rows: [Entry], in id: UUID?, viewport: CGFloat) -> Int {
        let lower = start(rows, in: id, text: \.text)
        if session == id, first != nil { return lower }
        var remaining = max(520, viewport) + 90
        var i = rows.count
        while i > lower && (remaining > 0 || rows.count - i < 2) {
            i -= 1
            let text = rows[i].text
            let breaks = text.utf8.prefix(4096).reduce(0) { $1 == 10 ? $0 + 1 : $0 }
            remaining -= CGFloat(100 + min(32,breaks) * 21 + (rows[i].user ? 0 : 28))
        }
        return i
    }
    mutating func show(_ start:Int, in id:UUID?) {
        first = max(0,start)
        session = id
    }
}

struct OlderMessages: View {
    let offset: Int
    let en: Bool
    @State private var visible = false
    var autoLoad:Bool = false
    let load: () -> Void
    @Environment(\.findJump) private var jump
    var body: some View {
        Button(action:load) {
            Label(en ? "Load earlier messages (\(offset))" : "加载更早的消息（\(offset)）",deskIcon:"chevron.up")
                .deskFont(.callout)
        }.buttonStyle(.borderless).frame(maxWidth:.infinity)
         .accessibilityIdentifier("chat.history.earlier")
         .onScrollVisibilityChange(threshold:0.5) { shown in
            if autoLoad && shown && !visible && jump == nil { load() }
            visible = shown
         }
    }
}

private enum MeasureTranscriptBlocks: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var measureTranscriptBlocks: Bool {
        get { self[MeasureTranscriptBlocks.self] }
        set { self[MeasureTranscriptBlocks.self] = newValue }
    }
}

/// A paged conversation needs the actual height of each answer, including
/// its Markdown blocks. Standalone document readers can still load lazily.
struct TranscriptStack<Content:View>:View {
    let count:Int
    let spacing:CGFloat
    @ViewBuilder var content:()->Content
    @Environment(\.measureTranscriptBlocks) private var measured
    var body:some View {
        if measured || count<=TranscriptWindow.batch {VStack(alignment:.leading,spacing:spacing,content:content)}
        else { LazyVStack(alignment:.leading,spacing:spacing,content:content) }
    }
}

extension Notification.Name {
    static let revealJarvisReply = Notification.Name("Jarvis.RevealReplyTail")
}
