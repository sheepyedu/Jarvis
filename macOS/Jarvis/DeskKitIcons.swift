import SwiftUI

/// Index the actual controls, including icons that only appear in the reader
/// or folder picker. One drawing may have several searchable semantic names.
struct KitIcons: View {
    @EnvironmentObject private var app: JarvisStore
    @State private var library = Library.kubai
    @State private var query = ""
    @State private var selected: String?

    private enum Library { case kubai, retained, filled }

    private struct Glyph: Identifiable {
        let id: String
        let symbol: String?
        let folder: Bool
        let reader: Bool
        let keywords: String
    }

    private static let kubai = glyphs(DeskSymbols.kubai, includeExtras: true)
    private static let retained = glyphs(DeskSymbols.retained.mapValues(\.asset))
    private static let filled = glyphs(DeskSymbols.filled.merging(
        DeskSymbols.kubai.filter { $0.value.hasSuffix("-filled") }, uniquingKeysWith: { _, kubai in kubai }
    ))

    private static func glyphs(_ source: [String: String], includeExtras: Bool = false) -> [Glyph] {
        let groups = Dictionary(grouping: source, by: \.value)
        let reader = Set(includeExtras ? ReaderIcon.allCases.map(\.rawValue) : [])
        let folders = Dictionary(uniqueKeysWithValues: (includeExtras ? FolderIconGrid.icons : []).map {
            ($0.key, $0.cn + " " + $0.en)
        })
        let ids = Set(groups.keys).union(reader).union(folders.keys)
        return ids.sorted().map { id in
            let keys = groups[id, default: []].map(\.key).sorted()
            let symbol = keys.min { $0.count < $1.count }
            var terms = keys + [id]
            if let name = folders[id] { terms += [name, "文件夹 folder"] }
            if reader.contains(id) { terms.append("阅读区 对话 reader webkit") }
            if id == "copy" { terms.append("复制消息 copy message") }
            if id == "bookmark" { terms.append("加入记忆 保存为记忆 保存到记忆 save to memory") }
            if id == "book-ai" { terms.append("选择记忆 记忆详情 attach memory memory details") }
            if keys.contains(DeskMode.tasks.icon) { terms.append("待办任务 创建待办 转为待办 tasks create to-do") }
            if keys.contains("plus.bubble") { terms.append("文件夹中新建对话 new chat in folder") }
            if keys.contains("pin") { terms.append("图钉 置顶 pin") }
            if keys.contains("pin.slash") { terms.append("取消置顶 unpin") }
            if keys.contains("pin.fill") { terms.append("侧边栏 已置顶 实心 sidebar pinned filled") }
            if let symbol, let info = DeskSymbols.retained[symbol] { terms += [info.zh, info.en] }
            for link in SidebarLink.core where keys.contains(link.symbol) {
                terms += [link.name(false), link.name(true), "侧边栏 sidebar"]
                if link == .page(.connectors) { terms.append("扩展 插件 plugin extension") }
            }
            return Glyph(id: id, symbol: symbol, folder: folders[id] != nil, reader: reader.contains(id),
                         keywords: terms.joined(separator: " "))
        }
    }

    private var items: [Glyph] {
        switch library {
        case .kubai: Self.kubai
        case .retained: Self.retained
        case .filled: Self.filled
        }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? items : items.filter { $0.keywords.localizedCaseInsensitiveContains(term) }
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { tabs; Spacer(); search.frame(minWidth: 120, maxWidth: 200) }
                VStack(alignment: .leading, spacing: 10) { tabs; search }
            }
            if matches.isEmpty {
                Text(app.t("没有匹配的图标", "No matching icons"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else if library == .retained {
                retainedList(matches)
            } else if let item = matches.first(where: { $0.id == selected }) ?? matches.first {
                HStack(spacing: 14) {
                    icon(item, size: 26).frame(width: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.id).deskFont(.headline)
                        Text(verbatim: example(item)).font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }.deskSelectableText()
                    Spacer(minLength: 0)
                    if item.reader { Text(app.t("阅读区", "Reader")).deskFont(.caption).foregroundStyle(.secondary) }
                    if item.folder { Text(app.t("文件夹", "Folder")).deskFont(.caption).foregroundStyle(.secondary) }
                }.sheetInset()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                    ForEach(matches) { glyph in
                        Button { selected = glyph.id } label: {
                            VStack(spacing: 8) {
                                icon(glyph, size: 19)
                                Text(verbatim: glyph.id).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 62)
                            .railSurface(selected: item.id == glyph.id)
                        }
                        .buttonStyle(.plain).deskHandCursor().deskTooltip(glyph.id)
                        .accessibilityIdentifier("kit.icon." + glyph.id)
                        .accessibilityAddTraits(item.id == glyph.id ? .isSelected : [])
                    }
                }
            }
        }
        .onChange(of: library) { _, _ in
            selected = nil
            query = ""
        }
    }

    private var tabs: some View {
        DeskPageTabs(app.t("图标来源", "Icon set"), selection: $library, [
            .init(.kubai, "Kubai  \(Self.kubai.count)"),
            .init(.retained, app.t("保留项", "Retained") + "  \(Self.retained.count)"),
            .init(.filled, app.t("实心", "Filled") + "  \(Self.filled.count)")
        ])
    }

    private var search: some View {
        TextField(app.t("搜索图标", "Search icons"), text: $query)
            .textFieldStyle(.roundedBorder).deskSearchRegion()
    }

    private func retainedList(_ matches: [Glyph]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(app.t("这些图标沿用 Tabler，以保留角标含义或品牌特征。",
                       "These Tabler icons preserve specific badges or brand details."))
                .deskFont(.callout).foregroundStyle(.secondary).padding(.bottom, 10)
            ForEach(matches) { glyph in
                if let symbol = glyph.symbol, let info = DeskSymbols.retained[symbol] {
                    Divider()
                    HStack(spacing: 10) {
                        icon(glyph, size: 16).frame(width: 26)
                        Text(app.t(info.zh, info.en))
                        Spacer()
                        Text(verbatim: info.asset).font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary).deskSelectableText()
                    }
                    .frame(minHeight: 38)
                    .accessibilityIdentifier("kit.retained." + glyph.id)
                }
            }
        }.sheetInset()
    }

    private func example(_ glyph: Glyph) -> String {
        if let symbol = glyph.symbol { return "Image(deskIcon: \"\(symbol)\")" }
        if glyph.folder { return "FolderGlyph(name: \"\(glyph.id)\")" }
        return "ReaderIcon(rawValue: \"\(glyph.id)\")"
    }

    @ViewBuilder private func icon(_ glyph: Glyph, size: CGFloat) -> some View {
        if let symbol = glyph.symbol {
            Image(deskIcon: symbol).font(.system(size: size))
        } else if glyph.folder {
            FolderGlyph(name: glyph.id, size: size)
        } else {
            Image("kubai-symbol-" + glyph.id).font(.system(size: size))
        }
    }
}
