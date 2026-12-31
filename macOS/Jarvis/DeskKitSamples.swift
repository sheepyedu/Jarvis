import SwiftUI

/// Only the gallery's draft is bound to the editors, never a saved memory.
struct KitForms: View {
    @EnvironmentObject private var app: JarvisStore
    @State private var query = ""
    @State private var draft = MemoryRecord(title: "", body: "", category: .tasks, state: 1)
    @State private var scheduled = false
    @State private var due = Date()

    private var matches: [MemoryCategory] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return MemoryCategory.allCases.filter {
            term.isEmpty || $0.name(false).contains(term) || $0.name(true).localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        KitGroup(app.t("搜索与空状态", "Search and empty results"), "MemorySearch · ContentUnavailableView") {
            MemorySearch(text: $query, hint: app.t("搜索记忆分类", "Search memory categories"))
                .accessibilityIdentifier("kit.forms.search")
            if matches.isEmpty {
                ContentUnavailableView(app.t("没有匹配的分类", "No matching categories"), deskIcon: "magnifyingglass",
                                       description: Text(app.t("试试“任务”或“项目”。", "Try “Tasks” or “Projects”.")))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: app.english ? 116 : 90), spacing: 4)], spacing: 4) {
                    ForEach(matches) { category in
                        Button { draft.category = category } label: {
                            HStack(spacing: DeskDropdownStyle.spacing) {
                                category.artwork.frame(width: 18, height: 18)
                                Text(category.name(app.english))
                            }.deskFont(.callout).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(DeskDropdownStyle(selected: draft.category == category))
                        .accessibilityAddTraits(draft.category == category ? .isSelected : [])
                    }
                }
            }
        }
        KitGroup(app.t("标题与多行输入", "Title and multiline input"), "TextField · SheetNote") {
            TextField(app.t("标题", "Title"), text: $draft.title)
                .textFieldStyle(.plain).deskFont(.system(size: 18, weight: .medium))
            Divider()
            TextField(app.t("记下值得保留的内容…", "What should you remember?"), text: $draft.body, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(4...8)
            Divider()
            HStack {
                if !draft.body.isEmpty && draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SheetNote(app.t("请填写标题。", "Enter a title."), warning: true)
                } else {
                    SheetNote(app.t("示例内容不会保存到记忆。", "This example is not saved to memory."))
                }
                Spacer()
                Button(app.t("清空", "Clear")) {
                    draft.title = ""
                    draft.body = ""
                }.buttonStyle(QuietPill(compact: true)).disabled(draft.title.isEmpty && draft.body.isEmpty)
            }
        }
        KitGroup(app.t("分类与状态", "Category and status"), "DeskPicker · TopicClassificationEditor") {
            DeskPicker(app.t("分类", "Category"), selection: $draft.category) {
                ForEach(MemoryCategory.allCases) { item in
                    item.artworkLabel(item.name(app.english)).tag(item)
                }
            }.onChange(of: draft.category) { draft.state = 0 }
            DeskPicker(app.t("状态", "Status"), selection: $draft.state) {
                ForEach(draft.category.states.indices, id: \.self) { index in
                    let name = draft.category.states[index]
                    Text(app.t(name.0, name.1)).tag(index)
                }
            }
            if draft.category == .tasks || draft.category == .knowledge {
                Divider()
                TopicClassificationEditor(row: $draft)
            }
        }
        KitGroup(app.t("开关与日期", "Switch and date"), "Toggle · DatePicker") {
            Toggle(isOn: $scheduled) {
                HStack {
                    Label(app.t("设置截止时间", "Set a due date"), deskIcon: "calendar")
                    Spacer()
                }
            }.toggleStyle(.switch)
            Divider()
            DatePicker(app.t("截止时间", "Due"), selection: $due)
                .datePickerStyle(.field).disabled(!scheduled)
        }
    }
}

struct KitFeedback: View {
    @EnvironmentObject private var app: JarvisStore
    @State private var grid = false
    @State private var example = MemoryRecord(title: "", body: "", category: .projects, state: 1)
    @State private var done = 3
    @State private var kind = DeskNotice.Kind.success
    @State private var visible = true

    private var project: MemoryRecord {
        var row = example
        row.title = app.t("设计评审", "Design review")
        row.body = app.t("核对浅色和深色界面下的图标与文字。", "Review icons and text in light and dark mode.")
        return row
    }

    var body: some View {
        KitGroup(app.t("列表与卡片", "List and card"), "MemoryTile · MemoryAvatar") {
            HStack {
                DeskBarGroup {
                    DeskBarButton("list.bullet", app.t("列表", "List"), selected: !grid) { grid = false }
                    DeskBarButton("square.grid.2x2", app.t("卡片", "Card"), selected: grid) { grid = true }
                }
                Spacer()
                Text(app.t("点击条目切换置顶", "Click the item to pin or unpin"))
                    .deskFont(.caption).foregroundStyle(.secondary)
            }
            MemoryTile(item: project, grid: grid, links: 3, focused: false) { example.pinned.toggle() }
                .accessibilityHint(example.pinned ? app.t("取消置顶", "Unpin") : app.t("置顶", "Pin"))
        }
        KitGroup(app.t("状态与优先级", "Status and priority"), "MemoryChip · TopicRankBadge") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), alignment: .leading)], spacing: 10) {
                ForEach(MemoryCategory.projects.states.indices, id: \.self) { index in
                    let row = MemoryRecord(title: "", body: "", category: .projects, state: index)
                    MemoryChip(title: row.topicStatus(app.english), color: row.topicInk, icon: row.projectSymbol)
                }
            }
            Divider()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)], spacing: 10) {
                ForEach(TopicRank.allCases, id: \.self) { rank in
                    TopicRankBadge(rank: rank)
                }
            }
        }
        KitGroup(app.t("完成进度", "Completion"), "ProjectProgress · ProgressView") {
            let total = 6
            let progress = ProjectProgress(done: done, total: total)
            Stepper(value: $done, in: 0...total) {
                HStack {
                    Label(app.t("已完成任务", "Tasks completed"), deskIcon: progress.symbol)
                    Spacer()
                    Text(verbatim: "\(done) / \(total)").monospacedDigit()
                }
            }
            ProgressView(value: Double(done), total: Double(total)).tint(progress.tint)
                .accessibilityLabel(app.t("完成进度", "Completion"))
        }
        KitGroup(app.t("即时通知", "Notifications"), "DeskToastCard") {
            DeskPageTabs(app.t("通知类型", "Notification type"), selection: $kind, [
                .init(.info, app.t("提示", "Info")),
                .init(.success, app.t("成功", "Success")),
                .init(.warning, app.t("警告", "Warning"))
            ]).onChange(of: kind) { visible = true }
            ZStack {
                if visible {
                    DeskToastCard(title: notice.title, detail: notice.detail, kind: kind, view: nil) {
                        visible = false
                    }
                } else {
                    Button(app.t("再次显示", "Show again")) { visible = true }.buttonStyle(QuietPill(compact: true))
                }
            }.frame(maxWidth: .infinity, minHeight: 68)
        }
    }

    private var notice: (title: String, detail: String) {
        switch kind {
        case .info: (app.t("正在同步", "Syncing"), app.t("正在读取最新更改。", "Checking for changes."))
        case .success: (app.t("同步完成", "Sync complete"), app.t("已更新 3 条记忆。", "Updated 3 memories."))
        case .warning: (app.t("同步已暂停", "Sync paused"), app.t("请检查网络连接。", "Check your connection."))
        }
    }
}
