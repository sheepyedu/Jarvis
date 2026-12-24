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
            Label(en ? "Load earlier messages (\(offset))" : "加载更早的消息（\(offset)）",systemImage:"chevron.up")
                .font(.callout)
        }.buttonStyle(.borderless).frame(maxWidth:.infinity)
         .accessibilityIdentifier("chat.history.earlier")
         .onScrollVisibilityChange(threshold:0.5) { shown in
            if autoLoad && shown && !visible && jump == nil { load() }
            visible = shown
         }
    }
}

/// Short, bounded tails lay out eagerly so a newly inserted split pane has
/// measured content immediately. Earlier history remains virtualized.
struct TranscriptStack<Content:View>:View {
    let count:Int
    let spacing:CGFloat
    @ViewBuilder var content:()->Content
    var body:some View {
        if count<=TranscriptWindow.batch {VStack(alignment:.leading,spacing:spacing,content:content)}
        else { LazyVStack(alignment:.leading,spacing:spacing,content:content) }
    }
}

extension Notification.Name {
    static let revealJarvisReply = Notification.Name("Jarvis.RevealReplyTail")
}
