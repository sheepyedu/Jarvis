import AppKit
import SwiftUI

/// Search the same local sources as the desktop. A message match opens its conversation.
struct QuickSearchQuery: Hashable {
    enum Scope: String, CaseIterable {
        case all, chats, todos, memories, pages

        func name(_ en: Bool) -> String {
            switch self {
            case .all: en ? "All types" : "全部类型"
            case .chats: en ? "Chats" : "对话"
            case .todos: en ? "To-dos" : "待办"
            case .memories: en ? "Memory" : "记忆"
            case .pages: en ? "Pages" : "页面"
            }
        }
    }

    struct Row: Identifiable {
        let id: JarvisStore.SearchDestination
        let icon: String
        var memoryCategory: MemoryCategory?
        let title: String
        var detail = ""
        var kind = ""
        var date: Date?
    }

    var text = ""
    var scope = Scope.all
    var words: [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
    var isHome: Bool { scope == .all && words.isEmpty }

    @MainActor func rows(in app: JarvisStore, memories: [MemoryRecord]) -> [Row] {
        let en = app.english
        let words = self.words
        func matches(_ value: String) -> Bool {
            words.allSatisfy { value.localizedCaseInsensitiveContains($0) }
        }
        func excerpt(_ body: String) -> String {
            guard let first = words.first else { return "" }
            return MemoryTools.snippet(body, query: first, size: 110).replacingOccurrences(of: "\n", with: " ")
        }
        func chatRow(_ chat: ChatLog, detail: String = "") -> Row {
            Row(id: .chat(chat.id), icon: chat.archived ? "archivebox" : chat.pinned ? "pin.fill" : "bubble.left",
                title: chat.title.isEmpty ? app.t("新对话", "New chat") : chat.title, detail: detail,
                kind: chat.archived ? app.t("已归档", "Archived") : scope == .all && !words.isEmpty ? Scope.chats.name(en) : "",
                date: chat.entries.last?.time)
        }
        if scope == .all && words.isEmpty {
            if app.isDemo {
                return [
                    Row(id: .link(.page(.memory)), icon: SectionID.memory.icon, title: SectionID.memory.title(en)),
                    Row(id: .materials, icon: "folder", title: app.t("资料", "Materials")),
                    Row(id: .link(.todos), icon: DeskMode.tasks.icon, title: DeskMode.tasks.name(en))
                ]
            }
            let recent = app.desk.chats.filter { !$0.archived }.sorted { $0.lastActive > $1.lastActive }.prefix(5)
            return [
                Row(id: .link(.page(.jarvis)), icon: "square.and.pencil", title: app.t("新聊天", "New chat")),
                Row(id: .importMaterials, icon: "square.and.arrow.up", title: app.t("导入资料", "Import materials"))
            ] + recent.map { chatRow($0) }
        }

        var rows = [Row]()
        if scope == .all || scope == .chats {
            for chat in app.recentChats + app.archivedChats {
                if matches(chat.title) {
                    rows.append(chatRow(chat))
                } else if let entry = chat.entries.last(where: { matches($0.text) }) {
                    rows.append(chatRow(chat, detail: excerpt(entry.text)))
                }
            }
        }
        if scope == .all || scope == .todos {
            for item in app.desk.todos where matches(item.text) {
                rows.append(Row(id: .todo(item.id), icon: DeskMode.tasks.icon, title: item.text,
                                kind: Scope.todos.name(en), date: item.created))
            }
        }
        if scope == .all || scope == .memories {
            for record in memories where !record.isPrivate && !record.isFrozen {
                let titleMatches = matches(record.title)
                guard titleMatches || matches(record.searchText(en)) else { continue }
                rows.append(Row(id: .memory(record.id), icon: record.category.icon, memoryCategory: record.category,
                                title: record.title,
                                detail: titleMatches ? "" : excerpt(record.body),
                                kind: record.category.name(en), date: record.updated))
            }
            if words.isEmpty { rows.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) } }
        }
        // Keep page lookup available without putting the navigation tree on the home screen.
        if scope == .all || scope == .pages {
            for link in SidebarLink.all where link != .page(.jarvis) {
                let aliases = link == .topic(.people) ? " 人脉 Network" : ""
                if matches(link.name(false) + " " + link.name(true) + aliases) {
                    rows.append(Row(id: .link(link), icon: link.symbol, memoryCategory: link.memoryCategory,
                                    title: link.name(en), kind: app.t("页面", "Page")))
                }
            }
            if matches("资料 Materials") {
                rows.append(Row(id: .materials, icon: "folder", title: app.t("资料", "Materials"), kind: app.t("页面", "Page")))
            }
            if matches("编辑侧边栏 Edit sidebar") {
                rows.append(Row(id: .sidebar, icon: "sidebar.left", title: app.t("编辑侧边栏", "Edit sidebar"), kind: app.t("设置", "Settings")))
            }
        }
        guard !words.isEmpty else { return rows }
        // Promote matching titles while preserving source order within each group.
        let phrase = words.joined(separator: " ")
        func rank(_ title: String) -> Int {
            if title.localizedCaseInsensitiveCompare(phrase) == .orderedSame { return 0 }
            if title.range(of: phrase, options: [.caseInsensitive, .anchored]) != nil { return 1 }
            return 2
        }
        var groups = [[Row]](repeating: [], count: 3)
        for row in rows { groups[rank(row.title)].append(row) }
        return groups.flatMap { $0 }
    }
}

struct QuickSearch: View {
    static let shortcut = KeyboardShortcut("k", modifiers: .command)
    static var keyLabel: String { shortcut.key.character.uppercased() }

    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @State private var query = QuickSearchQuery()

    var body: some View {
        // Hover and keyboard selection are local to the panel and never rescan transcripts.
        QuickSearchPanel(query: $query, rows: query.rows(in: app, memories: memory.records), materials: app.materials)
    }
}

private struct QuickSearchPanel: View {
    @Binding var query: QuickSearchQuery
    let rows: [QuickSearchQuery.Row]
    @ObservedObject var materials: MaterialLibrary
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @FocusState private var focus: Bool
    @State private var selection: JarvisStore.SearchDestination?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    RailGlyph(symbol: "magnifyingglass").foregroundStyle(.secondary).frame(width: RailLayout.icon)
                    TextField(app.t("搜索对话、待办、记忆和页面", "Search chats, to-dos, memories and pages"), text: $query.text)
                        .textFieldStyle(.plain).deskFont(.system(size: 17)).focused($focus)
                        .accessibilityIdentifier("search.field")
                        .onSubmit {
                            if let selection { open(selection) }
                            else if !query.words.isEmpty, let first = rows.first { open(first.id) }
                        }
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                            guard key.modifiers.intersection([.shift, .option, .command, .control]).isEmpty,
                                  (NSApp.currentEvent?.window?.firstResponder as? NSTextView)?.hasMarkedText() != true
                            else { return .ignored }
                            move(key.key == .downArrow ? 1 : -1)
                            return .handled
                        }
                    if !query.text.isEmpty {
                        Button { query.text = ""; focus = true } label: {
                            Image(deskIcon: "xmark.circle.fill")
                        }.deskBarControl(side: 24).accessibilityLabel(app.t("清除搜索", "Clear search"))
                            .accessibilityIdentifier("search.clear")
                    }
                }.deskSearchRegion()
                DeskPanelClose(app.t("关闭搜索", "Close search")) { dismiss() }
            }
            .padding(.leading, 20).padding(.trailing, 12).frame(height: DeskSurfaceStyle.titleBarHeight)
            Divider()
            DeskPageTabs(app.t("搜索分类", "Search categories"), selection: Binding(get: { query.scope }, set: {
                query.scope = $0
                focus = true
            }),
                         QuickSearchQuery.Scope.allCases.map {
                             .init($0, $0.name(app.english), identifier: "search.scope." + $0.rawValue)
                         })
                .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            results
        }
        .frame(minWidth: 0, idealWidth: 768, maxWidth: 768, minHeight: 0, idealHeight: 480, maxHeight: 480)
        .onAppear { focus = true }
        .onChange(of: query) { _, _ in selection = nil }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            DeskScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if query.isHome { heading(app.t("快捷操作", "Quick actions")) }
                    ForEach(rows) { row in
                        result(row)
                        if query.isHome && row.id == .importMaterials && rows.count > 2 {
                            heading(app.t("最近对话", "Recent chats")).padding(.top, 10)
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
            .overlay {
                if rows.isEmpty {
                    Text(query.words.isEmpty ? app.t("暂无内容", "Nothing here yet")
                         : app.t("没有匹配项，请换个关键词。", "No matches. Try another keyword."))
                        .foregroundStyle(.secondary)
                }
            }
            .id(query)
            .onChange(of: selection) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(verbatim: title).deskFont(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10).frame(height: 26).accessibilityAddTraits(.isHeader)
    }

    private func result(_ row: QuickSearchQuery.Row) -> some View {
        Button { open(row.id) } label: {
            HStack(spacing: 12) {
                RailItemGlyph(symbol: row.icon, category: row.memoryCategory)
                    .foregroundStyle(.secondary).frame(width: RailLayout.icon)
                VStack(alignment: .leading, spacing: 3) {
                    highlighted(row.title).deskFont(.system(size: 13, weight: .medium))
                    if !row.detail.isEmpty { highlighted(row.detail).deskFont(.callout).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                if let date = row.date {
                    Text(date, format: .dateTime.month(.defaultDigits).day()).monospacedDigit()
                        .deskFont(.callout).foregroundStyle(.secondary).fixedSize()
                }
                if !row.kind.isEmpty { Text(verbatim: row.kind).deskFont(.callout).foregroundStyle(.secondary).fixedSize() }
            }
            .lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SearchRowStyle(selected: selection == row.id, keyboardActive: selection != nil))
        .disabled(!enabled(row.id))
        .accessibilityAddTraits(selection == row.id ? .isSelected : [])
    }

    private func highlighted(_ value: String) -> Text {
        guard !query.words.isEmpty else { return Text(verbatim: value) }
        var text = AttributedString(value)
        for word in query.words {
            if let match = text.range(of: word, options: [.caseInsensitive, .widthInsensitive]) {
                text[match].backgroundColor = Color.yellow.opacity(0.36)
            }
        }
        return Text(text)
    }

    private func enabled(_ id: JarvisStore.SearchDestination) -> Bool {
        id != .importMaterials || materials.progress == nil
    }

    private func open(_ id: JarvisStore.SearchDestination) {
        guard enabled(id), rows.contains(where: { $0.id == id }) else { return }
        app.searchDestination = id
        dismiss()
    }

    private func move(_ step: Int) {
        var index = selection.flatMap { id in rows.firstIndex { $0.id == id } } ?? (step > 0 ? -1 : rows.count)
        repeat { index += step } while rows.indices.contains(index) && !enabled(rows[index].id)
        selection = rows.indices.contains(index) ? rows[index].id : nil
    }
}

private struct SearchRowStyle: ButtonStyle {
    let selected: Bool
    let keyboardActive: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.primary.opacity(configuration.isPressed ? 0.12 : (hovered && enabled && !keyboardActive) || selected ? 0.065 : 0),
                        in: .rect(cornerRadius: 11))
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
            .deskHandCursor()
    }
}
