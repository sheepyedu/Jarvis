import SwiftUI

/// A small index of actions. The original record supplies its display name at read time.
/// No prompts, replies, previous values, file paths or bodies are copied into the index.
struct JarvisChange: Codable, Identifiable, Equatable {
    var id = UUID()
    var at = Date()
    let target: UUID
    let area: String
    let action: String
    var details: [String] = []
    var viaAssistant = false

    static func memoryChanges(_ old: [MemoryRecord], _ new: [MemoryRecord], assistant: Bool) -> [Self] {
        let prior = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        let current = Set(new.map(\.id))
        var changes = [Self]()
        for row in new {
            let previous = prior[row.id]
            guard previous != row, !row.isFrozen else { continue }
            var fields = [String]()
            if let before = previous {
                if row.title != before.title { fields.append("标题") }
                if row.body != before.body || row.fields != before.fields { fields.append("内容") }
                if row.state != before.state { fields.append("状态") }
                if row.taskDeadline != before.taskDeadline { fields.append("截止时间") }
                if row.importance != before.importance { fields.append("重要程度") }
                if row.links != before.links { fields.append("关联") }
                if row.pinned != before.pinned { fields.append(row.pinned ? "固定" : "取消固定") }
                if row.category != before.category || row.taskDomain != before.taskDomain
                    || row.peopleGroup != before.peopleGroup || row.resolvedProjectType != before.resolvedProjectType
                {
                    fields.append("分类")
                }
                if row.isPrivate != before.isPrivate { fields.append("可见范围") }
                if row.photo != before.photo { fields.append("头像") }
                if row.source != before.source || row.occurred != before.occurred { fields.append("来源或时间") }
                if fields.isEmpty { continue }
            }
            changes.append(
                Self(
                    target: row.id, area: "memory",
                    action: (previous == nil ? "新增" : "修改") + row.category.name(false), details: fields,
                    viaAssistant: assistant))
        }
        for row in old where !current.contains(row.id) {
            changes.append(
                Self(target: row.id, area: "memory", action: "移除" + row.category.name(false), viaAssistant: assistant)
            )
        }
        return changes
    }
}

extension PersonalDesk {
    mutating func record(_ changes: [JarvisChange]) {
        guard !changes.isEmpty else { return }
        activity = Array(((activity ?? []) + changes).suffix(6000))
    }
    mutating func trackTodo(_ item: JournalTodo, assistant: Bool) {
        var fields = [String]()
        let old = todos.first { $0.id == item.id }
        if let old {
            if old.text != item.text { fields.append("标题") }
            if old.due != item.due { fields.append("截止时间") }
            if old.priority != item.priority { fields.append("重要程度") }
            if old.taskDomain != item.taskDomain { fields.append("分类") }
            if old.finished != nil && item.finished == nil { fields.append("重新打开") }
            // Completions already have their own timestamp in the to-do source.
            if fields.isEmpty { return }
        } else if !assistant {
            return
        }
        record([
            JarvisChange(
                target: item.id, area: "todo", action: old == nil ? "新增待办" : "修改待办", details: fields,
                viaAssistant: assistant)
        ])
    }
}

enum JarvisActivityConnector {
    static let source = "jarvis"
    static func matches(_ query: String) -> Bool {
        "MemoraX Work 自身活动 对话 消息 个人记忆 待办 变更 操作 self activity chat memory edits changes tasks".localizedStandardContains(
            query)
    }
    static func read(root: URL, start: Date, end: Date) throws -> [DreamEvidence] {
        let local = try DreamInputs.read(root: root, sources: [], start: start, end: end)
        guard !local.unavailable.contains(source) else { throw MemoryTools.Issue.unavailable }
        return local.rows.filter { [source, "todos", "notes"].contains($0.source) }
    }
}

struct JarvisActivityCard: View {
    @EnvironmentObject private var app: JarvisStore
    @State private var open = false
    private func t(_ cn: String, _ en: String) -> String { app.t(cn, en) }
    var body: some View {
        Button {
            open = true
        } label: {
            HStack(spacing: 13) {
                WorkAppIcon().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("MemoraX Work 自身活动", "MemoraX Work activity")).deskFont(.headline)
                    Text(t("本机对话、记忆和待办变更，随整理自动读取。", "Reads local chats, memory and to-do changes during each pass."))
                        .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 5)
                Text(t("最近活动", "Recent activity")).deskFont(.callout)
                Image(deskIcon: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(15)
            .deskCard(16, lightFill: Color.indigo.opacity(0.045), lightBorder: Color.clear)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("connector.activity")
            .deskSheet(isPresented: $open) { JarvisActivityHistory() }
    }
}

struct JarvisActivityHistory: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @State private var events: [DreamEvidence]?
    @State private var problem = false
    @State private var query = ""
    private func t(_ cn: String, _ en: String) -> String { app.t(cn, en) }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                WorkAppIcon().frame(width: 29, height: 29)
                Text(t("MemoraX Work · 最近 7 天", "MemoraX Work · Last 7 days")).deskFont(.title2.bold())
                Spacer()
                DeskPanelClose(t("关闭", "Close"), shortcut: .defaultAction) { dismiss() }
            }
            Text(
                t(
                    "仅在本机读取已保存的记录。回复只作对话背景，修改记录从启用此版本起保留。",
                    "Reads saved records locally. Replies provide context only. Change history starts with this version."
                )
            )
            .foregroundStyle(.secondary).deskFont(.callout)
            TextField(t("搜索对话与修改", "Search chats and changes"), text: $query).textFieldStyle(.roundedBorder)
                .deskSearchRegion()
            if let events {
                let shown = events.filter {
                    query.isEmpty || $0.displayTitle(app.english).localizedStandardContains(query)
                        || $0.displayDetail(app.english).localizedStandardContains(query)
                }
                if shown.isEmpty {
                    ContentUnavailableView(
                        query.isEmpty ? t("最近 7 天暂无活动", "No activity in the last 7 days") : t("暂无匹配活动", "No matching activity"),
                        deskIcon: query.isEmpty ? "clock" : "magnifyingglass"
                    )
                    .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.center)
                } else {
                    DeskScrollView {
                        LazyVStack(alignment: .leading, spacing: 13) {
                            ForEach(shown, id: \.ref) { event in
                                HStack(alignment: .top, spacing: 12) {
                                    Image(deskIcon: event.mine == true ? "person.crop.circle" : "sparkles")
                                        .foregroundStyle(.indigo).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(verbatim: event.displayTitle(app.english)).deskFont(.headline).lineLimit(1)
                                            Spacer()
                                            Text(event.date, format: .dateTime.month().day().hour().minute()).deskFont(
                                                .caption
                                            ).foregroundStyle(.secondary)
                                        }
                                        Text(verbatim: event.displayDetail(app.english)).lineLimit(4).textSelection(.enabled)
                                    }
                                }
                                Divider()
                            }
                        }.padding(.trailing, 8)
                    }.deskSheetScroll(.top)
                }
            } else if problem {
                ContentUnavailableView(t("记录暂时无法读取", "Activity unavailable"), deskIcon: "exclamationmark.triangle")
                    .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.center)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 650, height: 515)
            .task {
                let root = app.home.deletingLastPathComponent()
                let end = Date()
                let start = Calendar.current.date(byAdding: .day, value: -7, to: end)!
                do {
                    events = try await Task.detached(priority: .utility) {
                        try JarvisActivityConnector.read(root: root, start: start, end: end).sorted {
                            $0.date > $1.date
                        }
                    }.value
                } catch { problem = true }
            }
    }
}
