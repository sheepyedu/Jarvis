import SwiftUI

// Install inside each transcript and its composer. Readers
// and file previews use the same Markdown renderer without the chat override.
private enum ChatFontSizeKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var chatFontSize: CGFloat? {
        get { self[ChatFontSizeKey.self] }
        set { self[ChatFontSizeKey.self] = newValue }
    }
}

struct ChatTypography: ViewModifier {
    static let key = "jarvis.chat.fontSize"
    static let defaultSize = 14
    static let sizes = 12...16
    static let leading: CGFloat = 1.5
    static let paragraphLeading: CGFloat = 1.75

    static func paragraphSpacing(at points: CGFloat) -> CGFloat {
        points * (paragraphLeading - leading)
    }

    @AppStorage(ChatTypography.key) private var size = ChatTypography.defaultSize
    var input = false

    func body(content: Content) -> some View {
        let points = CGFloat(Self.sizes.contains(size) ? size : Self.defaultSize)
        if input {
            content.deskFont(.system(size: points)).environment(\.chatFontSize, points)
        } else {
            content.deskTypography().environment(\.chatFontSize, points)
        }
    }
}

extension View {
    func transcriptLeading(_ size: CGFloat?, fallback: CGFloat = 4) -> some View {
        lineHeight(size.map { .exact(points: $0 * ChatTypography.leading) })
            .lineSpacing(size == nil ? fallback : 0)
    }
}

struct TranscriptProse: View {
    let value: AttributedString
    let size: CGFloat?
    var fallback: CGFloat = 4
    var secondary = false

    var body: some View {
        if let size {
            TranscriptText(content: .plain(value, secondary: secondary), points: size)
        } else {
            Text(value).lineSpacing(fallback).textSelection(.enabled)
        }
    }
}

struct TranscriptPlainText: View {
    let text: String
    var secondary = false
    @Environment(\.chatFontSize) private var size

    var body: some View {
        let points = size ?? CGFloat(ChatTypography.defaultSize)
        TranscriptProse(value: AttributedString(text), size: points, secondary: secondary)
            .font(.system(size: points))
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension AttributedString {
    // WorkMarkdown assigns a font only to inline code. Keep the shared parsed
    // value intact when the user changes size or opens the same text elsewhere.
    func sizingInlineCode(_ points: CGFloat?) -> AttributedString {
        guard let points else { return self }
        var result = self
        for run in runs where run.font != nil {
            result[run.range].font = .system(size: points, design: .monospaced)
        }
        return result
    }
}

private struct TranscriptQuoteKey: EnvironmentKey {
    static let defaultValue: ((WorkMarkdown.Snippet) -> Void)? = nil
}

extension EnvironmentValues {
    var transcriptQuote: ((WorkMarkdown.Snippet) -> Void)? {
        get { self[TranscriptQuoteKey.self] }
        set { self[TranscriptQuoteKey.self] = newValue }
    }
}

struct TranscriptUserText: View {
    let text: String
    var body: some View {
        let message = TranscriptQuote.Draft(text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(message.references.enumerated()), id: \.offset) { _, reference in
                TranscriptReference(reference: reference)
            }
            if !message.text.isEmpty { TranscriptPlainText(text: message.text) }
        }
    }
}

private struct TranscriptReference: View {
    let reference: TranscriptQuote.Reference
    @State private var expanded = false
    var body: some View {
        Button { expanded.toggle() } label: {
            Label {
                Text(verbatim: reference.header).lineLimit(1)
            } icon: {
                Image(deskIcon: expanded ? "chevron.down" : "arrowshape.turn.up.left")
            }
        }.buttonStyle(.plain).deskFont(.caption.weight(.medium))
        TranscriptPlainText(text: reference.markdown, secondary: true)
            .lineLimit(expanded ? nil : 2)
            .padding(.leading, 9)
            .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.38)).frame(width: 3).allowsHitTesting(false) }
    }
}

struct TranscriptFiles: View {
    let source: String
    let root: URL
    let english: Bool
    @State private var files: [TranscriptFile] = []
    @State private var downloadable = Set<String>()
    @Environment(\.chatProjectRoots) private var projects
    private struct Key: Equatable { let source: String; let root:URL; let projects:[URL] }

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(files.filter { $0.media && !source.contains("![") }) { item in
                ChatMediaCard(file:item,root:item.base(root,projects:projects),english:english)
            }
            if !files.isEmpty {
                DeskScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing:9) {
                        ForEach(files) { item in
                            let base=item.base(root,projects:projects)
                            HStack(spacing:11) {
                                Button {
                                    ChatPreviewWindows.shared.show(item,in:base,en:english)
                                } label:{
                                    Label((item.path as NSString).lastPathComponent+item.location,deskIcon:item.icon)
                                        .lineLimit(1).truncationMode(.middle).frame(maxWidth:280)
                                }.help(item.path)
                                if downloadable.contains(item.id) { FileActions(file:item,root:base,en:english) }
                            }
                            .buttonStyle(.plain).deskFont(.callout).foregroundStyle(.tint)
                            .padding(.horizontal,10).padding(.vertical,7)
                            .background(.primary.opacity(0.05),in:.rect(cornerRadius:8))
                            .deskContextMenu {
                                DeskMenuAction(english ? "Show in Finder" : "在访达中显示", deskIcon: "folder") {
                                    if let url=item.resolve(in:base) {NSWorkspace.shared.activateFileViewerSelecting([url])}
                                }
                                DeskMenuAction(english ? "Copy path" : "复制路径", deskIcon: "doc.on.doc") {
                                    if let url=item.resolve(in:base) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url.path,forType:.string)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .task(id:Key(source:source,root:root,projects:projects)) {
            files=[]
            let matches=await Task.detached(priority:.utility) { [source,root,projects] in
                var unique=Set<URL>(),visible=[TranscriptFile](),regular=Set<String>()
                for candidate in TranscriptFile.candidates(in:source) {
                    let folder=candidate.base(root,projects:projects)
                    guard let file=candidate.resolve(in:folder),unique.insert(file).inserted else{continue}
                    visible.append(candidate)
                    if candidate.regular(in:folder) != nil {regular.insert(candidate.id)}
                }
                return (visible,regular)
            }.value
            guard !Task.isCancelled else{return}
            (files,downloadable)=matches
        }
    }

}
