import SwiftUI

private struct TranscriptQuoteKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    var transcriptQuote: ((String) -> Void)? {
        get { self[TranscriptQuoteKey.self] }
        set { self[TranscriptQuoteKey.self] = newValue }
    }
}

struct TranscriptUserText: View {
    let text: String
    @State private var expanded = false
    var body: some View {
        if let reply = TranscriptQuote.split(text) {
            VStack(alignment:.leading,spacing:6) {
                Button { expanded.toggle() } label: {
                    Label {
                        Text(verbatim:reply.header).lineLimit(1)
                    } icon: {
                        Image(systemName:expanded ? "chevron.down" : "arrowshape.turn.up.left")
                    }
                }.buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(Aizuri.accent)
                Text(verbatim:reply.excerpt)
                    .font(.callout).foregroundStyle(Aizuri.secondary).lineLimit(expanded ? nil : 2)
                    .textSelection(.enabled).padding(.leading,9)
                    .overlay(alignment:.leading) { Rectangle().fill(Aizuri.accent).frame(width:2) }
                if !reply.rest.isEmpty { Text(verbatim:reply.rest).textSelection(.enabled) }
            }
        } else {
            Text(verbatim:text).textSelection(.enabled)
        }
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
                ScrollView(.horizontal) {
                    HStack(spacing:9) {
                        ForEach(files) { item in
                            let base=item.base(root,projects:projects)
                            HStack(spacing:11) {
                                Button {
                                    ChatPreviewWindows.shared.show(item,in:base,en:english)
                                } label:{
                                    Label((item.path as NSString).lastPathComponent+item.location,systemImage:item.icon)
                                        .lineLimit(1).truncationMode(.middle).frame(maxWidth:280)
                                }.help(item.path)
                                if downloadable.contains(item.id) { FileActions(file:item,root:base,en:english) }
                            }
                            .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(Aizuri.accent)
                            .padding(.horizontal,10).padding(.vertical,7)
                            .printSurface(Aizuri.field, radius: Aizuri.smallRadius)
                            .contextMenu {
                                Button(english ? "Show in Finder":"在访达中显示") {
                                    if let url=item.resolve(in:base) {NSWorkspace.shared.activateFileViewerSelecting([url])}
                                }
                                Button(english ? "Copy path":"复制路径") {
                                    if let url=item.resolve(in:base) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(url.path,forType:.string)
                                    }
                                }
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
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
