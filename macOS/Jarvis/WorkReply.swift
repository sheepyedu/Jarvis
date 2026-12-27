import SwiftUI

/// Only successful console responses reach this component. Process events,
/// commands and user text remain verbatim.
struct WorkConsoleReply: View {
    let source: String
    let english: Bool
    @State private var original = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Label(english ? "Reply" : "答复", systemImage: "text.bubble").font(.callout.weight(.medium))
                Spacer()
                Picker(english ? "Reply format" : "显示方式", selection: $original) {
                    Text(english ? "Rendered" : "渲染").tag(false)
                    Text(english ? "Source" : "原文").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: english ? 156 : 116)
                WorkCopy(text: source, title: english ? "Copy response" : "复制答复")
            }
            if original {
                Text(verbatim: source).font(.system(size: 13, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else {
                WorkReply(source: source, english: english).equatable().id(source)
            }
        }
        .padding(14)
        .background(.primary.opacity(0.035), in: .rect(cornerRadius: 14))
    }
}

/// Remains equatable so a streaming indicator or composer edit does not parse the
/// same answer again. No shared cache of potentially sensitive responses.
struct WorkReply: View, Equatable {
    let source: String
    let english: Bool
    var numberedSections = false
    @State private var destination: URL?
    @State private var largeDocument: WorkMarkdown?
    @State private var preparedSource:String?
    private var backgroundParse:Bool {source.utf8.count>8192 && source.utf8.count<=WorkMarkdown.maximumBytes}

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.english == rhs.english && lhs.source == rhs.source && lhs.numberedSections == rhs.numberedSections
    }

    var body: some View {
        Group {
            if !backgroundParse {render(WorkMarkdown(source))}
            else if let largeDocument,preparedSource==source {render(largeDocument)}
            else {
                ProgressView(english ? "Formatting reply…" : "正在排版…").controlSize(.small)
                    .task(id:source) {
                        let snapshot=source
                        let document=await Task.detached(priority:.userInitiated){WorkMarkdown(snapshot)}.value
                        guard !Task.isCancelled else{return}
                        largeDocument=document
                        preparedSource=snapshot
                    }
            }
        }
    }
    private func render(_ document:WorkMarkdown)->some View {
        let preview = document.previewID
        return Group {
            if numberedSections {
                BriefingArticle(document: document, english: english)
            } else {
                TranscriptStack(count:document.blocks.count,spacing:9) {
                    ForEach(document.blocks) { block in
                        WorkParagraph(block: block, english: english, preview: preview == block.id)
                    }
                }
            }
        }
        .lineLimit(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(
            \.openURL,
            OpenURLAction { url in
                guard WorkMarkdown.permitted(url) else { return .discarded }
                destination = url
                return .handled
            }
        )
        .alert(
            english ? "Open an external link?" : "在浏览器打开链接？",
            isPresented: Binding(
                get: { destination != nil }, set: { if !$0 { destination = nil } }), presenting: destination
        ) { url in
            Button(english ? "Cancel" : "取消", role: .cancel) {}
            Button(english ? "Copy link" : "复制链接") {
                guard WorkMarkdown.permitted(url) else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString,forType:.string)
            }
            Button(english ? "Open" : "打开") {
                guard WorkMarkdown.permitted(url) else { return }
                NSWorkspace.shared.open(url)
            }
        } message: { url in
            Text(verbatim: url.absoluteString)
        }
    }
}

struct WorkParagraph: View, Equatable {
    let block: WorkMarkdown.Block
    let english: Bool
    let preview: Bool
    var streaming = false

    @ViewBuilder private var marker: some View {
        switch block.nest.marker {
        case .task(let done):
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(
                    done ? Color.green : Color.secondary
                )
                .accessibilityLabel(done ? (english ? "Done" : "完成") : (english ? "Open" : "未完成"))
        case .ordinal(let n):
            Text("\(n).").font(.system(size: 14, weight: .medium)).monospacedDigit().foregroundStyle(
                .secondary)
        case .bullet:
            Text(block.nest.depth > 1 ? "◦" : "•").font(.system(size: 15, weight: .bold)).foregroundStyle(
                .secondary
            )
            .accessibilityHidden(true)
        case .continuation: Color.clear.frame(width: 1, height: 1)
        case nil: EmptyView()
        }
    }

    private func heading(_ level: Int) -> Font {
        switch level {
        case 1: return .system(size: 22, weight: .bold, design: .rounded)
        case 2: return .system(size: 18, weight: .semibold, design: .rounded)
        case 3: return .system(size: 16, weight: .semibold)
        default: return .system(size: 14, weight: .semibold)
        }
    }

    @ViewBuilder private var bodyBlock: some View {
        switch block.content {
        case .prose(let value, let level):
            if value.runs.contains(where:{$0[ChatImageSource.self] != nil || $0[ChatFileSource.self] != nil}) {
                ChatRichParagraph(value:value,english:english)
            } else if InlineMath.contains(value) {
                FormulaParagraph(value:value,size:level > 0 ? 18 : 14)
            } else if level > 0 {
                Text(value).font(heading(level)).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            } else {
                Text(value).font(.system(size: 14)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        case .rule: Rectangle().fill(.primary.opacity(0.14)).frame(height: 1).padding(.vertical, 5)
        case .snippet(let snippet):
            WorkCodePanel(snippet: snippet, english: english, showPreview: preview, streaming: streaming)
        case .table(let table): WorkTable(table: table)
        case .literal(let value): WorkSourcePages(source: value, english: english)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            if block.nest.marker != nil {
                marker.frame(minWidth: 18, alignment: .trailing).padding(.top, 1)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let tag = block.nest.callout {
                    Label {
                        Text(tag.title(english)).font(.callout.weight(.semibold))
                    } icon: {
                        Image(systemName: tag.icon).foregroundStyle(tag.color)
                    }
                }
                bodyBlock.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, CGFloat(min(7, max(0, block.nest.depth - 1))) * 21)
        .padding(.horizontal, block.nest.quote ? 13 : 0)
        .padding(.vertical, block.nest.quote ? 10 : 0)
        .background {
            if block.nest.quote {
                RoundedRectangle(cornerRadius: 8).fill((block.nest.callout?.color ?? .indigo).opacity(0.06))
                    .overlay(alignment: .leading) {
                        Capsule().fill((block.nest.callout?.color ?? .indigo).opacity(0.74)).frame(width: 3)
                    }
            }
        }
        .padding(.top, topSpace)
    }
    private var topSpace: CGFloat {
        if case .prose(_, let level) = block.content, level > 0, block.id > 0 { return 7 }
        return 0
    }
}

private struct WorkTable: View {
    let table: WorkMarkdown.Table
    @State private var width: CGFloat = 0
    @State private var selectedPage = 0
    private var stride: Int { max(8, min(60, 240 / max(1, table.alignments.count))) }
    private var pages: Int { max(1, (table.rows.count - 1 + stride - 1) / stride) }
    private var page: Int { min(selectedPage, pages - 1) }
    private var visibleRows: [Int] {
        guard !table.rows.isEmpty else { return [] }
        let start = 1 + page * stride
        return [0] + Array(start..<min(table.rows.count, start + stride))
    }
    private func alignment(_ column: Int) -> TextAlignment {
        switch table.alignments[column] {
        case .right: return .trailing
        case .center: return .center
        default: return .leading
        }
    }
    private func widths() -> [CGFloat] {
        let minimum: CGFloat = 92
        let preferred = table.alignments.indices.map { col in
            let count =
                table.rows.prefix(36).map { row in
                    String(row[col].characters.prefix(48)).unicodeScalars.reduce(0) {
                        $0 + ($1.value < 128 ? 1 : 2)
                    }
                }.max() ?? 0
            return min(292, max(minimum, CGFloat(count) * 7.4 + 28))
        }
        let sum = preferred.reduce(0, +)
        let floorTotal = minimum * CGFloat(preferred.count)
        if sum < width {
            let extra = (width - sum) / CGFloat(max(1, preferred.count))
            return preferred.map { $0 + extra }
        }
        let fraction = max(0, (width - floorTotal) / max(1, sum - floorTotal))
        return preferred.map { minimum + ($0 - minimum) * fraction }
    }
    var body: some View {
        let sizes = widths()
        let round = RoundedRectangle(cornerRadius: 12, style: .continuous)
        // Most tables already fit. A nested NSScrollView per table doubles
        // layout and event tracking even when it can never scroll.
        let needsScroll = width == 0 ? sizes.count > 3 : 92 * CGFloat(sizes.count) > width
        Group {
            if needsScroll {
                ScrollView(.horizontal) { rows(sizes) }
            } else {
                rows(sizes).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width = $0 }
        .clipShape(round).overlay(round.strokeBorder(.primary.opacity(0.12)))
        if pages > 1 {
            HStack(spacing: 12) {
                Button(JarvisLanguage.english ? "Previous rows" : "上一组") { selectedPage = page - 1 }.disabled(page == 0)
                Text("\(page+1) / \(pages)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Button(JarvisLanguage.english ? "Next rows" : "下一组") { selectedPage = page + 1 }.disabled(page+1 >= pages)
            }.frame(maxWidth:.infinity,alignment:.trailing)
        }
    }

    private func rows(_ sizes: [CGFloat]) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visibleRows, id: \.self) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(table.alignments.indices, id: \.self) { col in
                            let a = alignment(col)
                            Group {
                                if table.rows[row][col].runs.contains(where:{$0[ChatImageSource.self] != nil || $0[ChatFileSource.self] != nil}) {
                                    ChatRichParagraph(value:table.rows[row][col],english:JarvisLanguage.english)
                                } else if InlineMath.contains(table.rows[row][col]) {
                                    FormulaParagraph(value:table.rows[row][col],size:13)
                                } else {
                                    Text(table.rows[row][col])
                                }
                            }.font(
                                .system(size: 13, weight: row == 0 ? .semibold : .regular)
                            )
                            .monospacedDigit().lineSpacing(3).textSelection(.enabled)
                            .multilineTextAlignment(a)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .frame(
                                width: sizes[col],
                                alignment: a == .center ? .center : (a == .trailing ? .trailing : .leading))
                        }
                    }
                    .background(.primary.opacity(row == 0 ? 0.065 : (row.isMultiple(of: 2) ? 0.022 : 0)))
                    if row < table.rows.count - 1 { Divider().opacity(0.6) }
                }
            }
    }
}

/// Constrain pathological inputs without cutting off the text available to the user.
private struct WorkSourcePages: View {
    let source: String
    let english: Bool
    @State private var page = 0
    var body: some View {
        let start =
            source.index(source.startIndex, offsetBy: page * 8192, limitedBy: source.endIndex)
            ?? source.startIndex
        let end = source.index(start, offsetBy: 8192, limitedBy: source.endIndex) ?? source.endIndex
        VStack(alignment: .leading, spacing: 8) {
            if page > 0 || end < source.endIndex {
                HStack {
                    Text(english ? "Plain text · page \(page+1)" : "原文 · 第 \(page+1) 页").foregroundStyle(
                        .secondary)
                    Spacer()
                    Button(english ? "Previous" : "上一页") { page -= 1 }.disabled(page == 0)
                    Button(english ? "Next" : "下一页") { page += 1 }.disabled(end == source.endIndex)
                }
            }
            Text(verbatim: String(source[start..<end])).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.onChange(of: source) { _, _ in page = 0 }
    }
}
