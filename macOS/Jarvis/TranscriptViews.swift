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
                }.buttonStyle(.plain).font(.caption.weight(.medium))
                Text(verbatim:reply.excerpt)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(expanded ? nil : 2)
                    .textSelection(.enabled).padding(.leading,9)
                    .overlay(alignment:.leading) { Capsule().fill(.secondary.opacity(0.38)).frame(width:3) }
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
    @State private var missing = false
    private struct Key: Equatable { let source: String; let root: URL }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if !files.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing:7) {
                        ForEach(files) { item in
                            Button { perform(item,copy:false) } label: {
                                Label {
                                    Text(verbatim:(item.path as NSString).lastPathComponent + item.location)
                                        .lineLimit(1).truncationMode(.middle)
                                } icon: { Image(systemName:"folder") }
                                .padding(.horizontal,9).padding(.vertical,5)
                                .background(.primary.opacity(0.05),in:.rect(cornerRadius:7))
                            }.buttonStyle(.plain).font(.callout).foregroundStyle(.tint)
                                .help((english ? "Show in Finder" : "在访达中显示") + "\n" + item.path)
                                .contextMenu {
                                    Button(english ? "Show in Finder" : "在访达中显示") { perform(item,copy:false) }
                                    Button(english ? "Copy path" : "复制路径") { perform(item,copy:true) }
                                }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            if missing {
                Text(english ? "File moved or outside this workspace." : "文件已移动或超出了当前工作目录。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id:Key(source:source,root:root)) {
            files = []
            missing = false
            let matches = await Task.detached(priority:.utility) { [source, root] in
                var unique = Set<URL>()
                var visible = [TranscriptFile]()
                for candidate in TranscriptFile.candidates(in:source) {
                    guard let file = candidate.resolve(in:root), unique.insert(file).inserted else { continue }
                    visible.append(candidate)
                    if visible.count == 12 { break }
                }
                return visible
            }.value
            guard !Task.isCancelled else { return }
            files = matches
        }
    }

    private func perform(_ file:TranscriptFile, copy:Bool) {
        guard let valid = file.resolve(in:root) else { missing = true; return }
        if copy {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(valid.path,forType:.string)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([valid])
        }
    }
}
