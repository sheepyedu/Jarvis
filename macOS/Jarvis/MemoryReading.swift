import SwiftUI

struct KnowledgeShelf: View {
    @EnvironmentObject private var app: JarvisStore
    let rows: [MemoryRecord]
    let index: TopicIndex
    let actions: TopicActions
    private let accent = MemoryPalette.knowledge

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 14, alignment: .top)], spacing: 14) {
            ForEach(rows) { row in
                note(row, links: index[row])
            }
        }.frame(maxWidth: .infinity)
    }

    private func note(_ row: MemoryRecord, links: [MemoryRecord]) -> some View {
        let evidence = row.topicField(1) ?? row.topicField(3)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                TopicStateMenu(row: row, preview: actions.preview)
                TopicRankBadge(rank: row.topicRank)
                TopicFlags(row: row)
                Spacer()
                Text(row.formattedDate(app.english)).deskFont(.system(size: 12).monospacedDigit()).foregroundStyle(MemoryPalette.muted)
            }
            Button {
                actions.open(row)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.title).deskFont(.system(size: 16, weight: .semibold)).lineLimit(2).help(row.title)
                    if !row.body.isEmpty {
                        Text(row.readingBody).deskFont(.system(size: 13.5)).foregroundStyle(MemoryPalette.muted)
                            .lineLimit(4).lineSpacing(4)
                    } else if let scope = row.topicField(0) {
                        Text(scope).lineLimit(2)
                    }
                    if let evidence {
                        HStack(spacing: 9) {
                            RoundedRectangle(cornerRadius: 2).fill(accent.opacity(0.65)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(
                                    row.topicField(1) == nil ? app.t("取舍原因", "Rationale") : app.t("证据与反例", "Evidence")
                                )
                                .deskFont(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Text(evidence).lineLimit(2).lineSpacing(2)
                            }
                        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.deskButtonCursors(.plain)
            if !row.source.isEmpty || !links.isEmpty {
                Spacer(minLength: 2)
                Divider()
                HStack {
                    if !row.source.isEmpty {
                        Label(row.readingSource(app.english), deskIcon: "bookmark").lineLimit(1).truncationMode(
                            .middle
                        )
                        .help(row.readingSource(app.english))
                    }
                    Spacer()
                    if !links.isEmpty {
                        DeskMenu(indicator: true) {
                            ForEach(links) { linked in
                                DeskMenuAction {
                                    actions.open(linked)
                                } label: {
                                    linked.category.artworkLabel(linked.title)
                                }
                            }
                        } label: {
                            Label(app.t("关联 \(links.count)", "\(links.count) linked"), deskIcon: "link")
                        }.fixedSize()
                    }
                }.deskFont(.callout).foregroundStyle(.secondary)
            }
        }.padding(16).frame(maxHeight: .infinity, alignment: .top).modifier(TopicSurface(color: accent))
    }
}
