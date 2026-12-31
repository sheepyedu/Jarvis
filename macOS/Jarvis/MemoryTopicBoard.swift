import SwiftUI

/// The four topic views work from the same visible snapshot, including reverse links.
/// No category view writes its own cache or estimates progress from free-form notes.
struct TopicIndex {
    private var related: [UUID: [MemoryRecord]] = [:]

    init(_ records: [MemoryRecord]) {
        let valid = Set(records.map(\.id))
        var neighbors: [UUID: Set<UUID>] = [:]
        for row in records {
            for id in row.links where id != row.id && valid.contains(id) {
                neighbors[id, default: []].insert(row.id)
                neighbors[row.id, default: []].insert(id)
            }
        }
        for row in records {
            for id in neighbors[row.id] ?? [] { related[id, default: []].append(row) }
        }
    }

    subscript(_ row: MemoryRecord) -> [MemoryRecord] { related[row.id] ?? [] }

    static func progress(_ links: [MemoryRecord]) -> (done: Int, total: Int) {
        let tasks = links.filter { $0.category == .tasks && $0.state != 5 }
        return (tasks.filter { $0.state == 4 }.count, tasks.count)
    }

    static func lane(_ row: MemoryRecord) -> Int {
        switch row.state {
        case 2, 3: 1
        case 4, 5: 2
        default: 0
        }
    }
}

struct TopicActions {
    let preview: Bool
    let open: (MemoryRecord) -> Void
    let add: (MemoryRecord) -> Void

    static func draft(_ type: MemoryCategory, state: Int? = nil, linkedTo origin: MemoryRecord? = nil) -> MemoryRecord
    {
        MemoryRecord(
            title: "", body: "", category: type, isPrivate: type == .life || origin?.isPrivate == true,
            state: state ?? (type == .tasks ? 1 : 0), links: origin.map { [$0.id] } ?? [],
            occurred: type == .life ? Date() : nil)
    }
}

extension MemoryRecord {
    static func remember(_ draft: String) -> Self {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = text.prefix(while: { !$0.isNewline }).prefix(46)
        return MemoryRecord(title: String(title), body: text, category: .knowledge, pinned: true)
    }

    var topicInk: Color {
        switch (category, topicFilterState) {
        case (.projects, 0): .indigo
        case (.projects, 1): MemoryPalette.project
        case (.projects, 2): MemoryPalette.task
        case (.tasks, 3): MemoryPalette.person
        case (.projects, 3), (.tasks, 4): MemoryPalette.knowledge
        case (.projects, 4), (.tasks, 5): .secondary
        case (.tasks, 2): MemoryPalette.project
        default: category.memoryTint
        }
    }

    func topicField(_ key: Int) -> String? {
        guard let text = fields[String(key)]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }
}

extension MemoryStore {
    /// A menu can remain open while the assistant updates a different field.
    /// Re-read the visible row so an old card never restores a removed record.
    func chooseTopicState(_ state: Int, for row: MemoryRecord) {
        guard row.category.states.indices.contains(state),
            var current = records.first(where: { $0.id == row.id && $0.category == row.category }),
            current.state != state || current.isDormantProject
        else { return }
        current.state = state
        save(current)
    }
}

struct TopicStateMenu: View {
    @EnvironmentObject private var store: MemoryStore
    @EnvironmentObject private var app: JarvisStore
    let row: MemoryRecord
    var preview = false

    var body: some View {
        HStack(spacing: 5) {
            if row.category == .projects {
                Image(systemName: row.projectSymbol).foregroundStyle(row.topicInk)
            } else {
                Circle().fill(row.topicInk).frame(width: 6, height: 6)
            }
            if preview {
                Text(row.topicStatus(app.english)).lineLimit(1)
            } else {
                choices
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.horizontal, 9).frame(height: 23)
        .background(row.topicInk.opacity(0.11), in: .rect(cornerRadius: 6))
        .fixedSize()
    }

    private var choices: some View {
        Menu {
            if row.isDormantProject {
                Button(app.t("恢复跟进", "Resume tracking")) {
                    store.chooseTopicState(1, for: row)
                }
                Divider()
            }
            ForEach(row.category.states.indices, id: \.self) { index in
                let title = row.category.states[index]
                Button {
                    store.chooseTopicState(index, for: row)
                } label: {
                    if !row.isDormantProject && row.state == index {
                        Label(app.t(title.0, title.1), systemImage: "checkmark")
                    } else {
                        Text(app.t(title.0, title.1))
                    }
                }
            }
        } label: {
            Text(row.topicStatus(app.english))
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .help(
            row.isDormantProject
                ? app.t("45 天没有活动，已自动搁置。可在此恢复跟进。", "On hold after 45 days of inactivity. Resume here.")
                : app.t("更改状态", "Change status")
        )
        .accessibilityLabel(app.t("更改状态", "Change status"))
        .accessibilityValue(row.topicStatus(app.english))
    }
}

struct MemoryTopicBoard: View {
    @EnvironmentObject private var app: JarvisStore
    let type: MemoryCategory
    let items: [MemoryRecord]
    let results: [MemoryRecord]
    let library: [MemoryRecord]
    @Binding var state: Int?
    let actions: TopicActions
    var compact = false
    var searching = false
    var highlighted: UUID? = nil
    var membership: TaskMembership = .unchanged

    private var selectedProject: MemoryRecord? {
        guard case .project(let id) = membership else { return nil }
        return library.first { $0.category == .projects && $0.id == id }
    }

    @ViewBuilder var body: some View {
        switch type {
        case .projects:
            ProjectShelf(
                rows: items, index: TopicIndex(library), actions: actions, compact: compact,
                revealClosed: state == 3 || state == 4 || searching
            )
            .id(state)
        case .tasks:
            let rows = TaskSync.taskRows(items, desk: app.desk, highlight: highlighted)
            if rows.isEmpty {
                ContentUnavailableView(app.t("暂无匹配任务", "No matching tasks"), systemImage: "tray")
            } else {
                TaskBoard(
                    sections: TaskSections(rows, focused: state != nil || searching), index: TopicIndex(library),
                    actions: actions, filtered: state != nil, compact: compact, project: selectedProject,
                    highlighted: highlighted
                ).id(highlighted)
            }
        case .knowledge:
            KnowledgeShelf(rows: items, index: TopicIndex(library), actions: actions)
        case .life:
            LifeJournal(rows: items, actions: actions)
        case .people:
            EmptyView()
        }
    }
}

/// Pin and privacy indicators are shared by the topic cards.
struct TopicFlags: View {
    @EnvironmentObject private var app: JarvisStore
    let row: MemoryRecord
    var body: some View {
        Group {
            if row.isPrivate {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityLabel(app.t("私密", "Private"))
            }
            if row.pinned {
                Image(systemName: "pin.fill").foregroundStyle(row.topicInk).rotationEffect(.degrees(30))
                    .accessibilityLabel(app.t("置顶", "Pinned"))
            }
        }.font(.system(size: 11))
    }
}

/// This action only prepares a Home draft. The user still chooses what to ask and when to send it.
struct TopicChatButton: View {
    @EnvironmentObject private var app: JarvisStore
    @State private var hovered = false
    let row: MemoryRecord
    let preview: Bool

    var body: some View {
        let blockedPrivate = row.isPrivate && app.effectiveHomeAccess != .full
        let disabled = preview || blockedPrivate || app.isDemo
        let label =
            row.category == .projects
            ? app.t("带此项目与 Jarvis 对话", "Discuss this project with Jarvis")
            : app.t("带此任务与 Jarvis 对话", "Discuss this task with Jarvis")
        Button {
            let wasChosen = app.chosen.contains(row.id)
            app.openTopicChat(row)
            if !preview && !wasChosen && app.chosen.contains(row.id) {
                app.assistantLibrary?.recordChatAttach(row.id)
            }
        } label: {
            Image(systemName: "paperplane.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovered ? Color.white : (disabled ? Color.secondary : app.accent))
                .frame(width: 25, height: 25)
                .background((disabled ? Color.secondary : app.accent).opacity(hovered ? 1 : 0.11), in: Circle())
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabled)
        .onHover { hovered = $0 && !disabled }
        .help(
            preview
                ? app.t("示例资料不能发送", "Sample data cannot be sent")
                : blockedPrivate
                    ? app.t("私密内容需开启完全访问后才能附加到对话", "Enable Full Access to attach private items to chat")
                    : label
        )
        .accessibilityLabel(label + " · " + row.title)
        .accessibilityIdentifier("topic.chat." + row.id.uuidString)
    }
}

struct TopicSurface: ViewModifier {
    let color: Color
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content
            .modifier(MemoryPanel(selected: hovered, color: color.opacity(0.56)))
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.14), value: hovered)
    }
}

/// Project status is chosen independently of the completion rate of its linked tasks.
enum ProjectProgress {
    case notStarted, started, halfway, complete

    init(done: Int, total: Int) {
        if done == 0 || total == 0 {
            self = .notStarted
        } else if done >= total {
            self = .complete
        } else if Double(done) / Double(total) >= 0.5 {
            self = .halfway
        } else {
            self = .started
        }
    }

    var tint: Color {
        switch self {
        case .notStarted: .secondary
        case .started: .blue
        case .halfway: .teal
        case .complete: .green
        }
    }
    var symbol: String {
        switch self {
        case .notStarted: "circle.dotted"
        case .started: "circle.lefthalf.filled"
        case .halfway: "arrow.up.right"
        case .complete: "checkmark"
        }
    }
}

struct ProjectSections {
    static let limit = 10
    let active: [MemoryRecord]
    let inactive: [MemoryRecord]

    init(_ rows: [MemoryRecord]) {
        let groups = Dictionary(grouping: rows, by: { $0.topicFilterState >= 3 })
        active = groups[false] ?? []
        inactive = groups[true] ?? []
    }

    static func page(_ rows: [MemoryRecord], expanded: Bool) -> ArraySlice<MemoryRecord> {
        rows.prefix(expanded ? rows.count : limit)
    }
}

private struct ProjectShelf: View {
    @EnvironmentObject private var app: JarvisStore
    let rows: [MemoryRecord]
    let index: TopicIndex
    let actions: TopicActions
    let compact: Bool
    let revealClosed: Bool
    @State private var expanded = false
    @State private var revealInactive = false
    @State private var expandInactive = false

    var body: some View {
        let sections = ProjectSections(rows)
        VStack(alignment: .leading, spacing: 12) {
            if !sections.active.isEmpty {
                let visible = ProjectSections.page(sections.active, expanded: expanded)
                if compact {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(visible) { row in
                            MemoryTile(
                                item: row, grid: false, links: index[row].count, focused: true,
                                topicPreview: actions.preview
                            ) {
                                actions.open(row)
                            }
                        }
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 312), spacing: 14)], spacing: 14) {
                        ForEach(visible) { row in
                            ProjectCard(row: row, links: index[row], actions: actions)
                        }
                    }
                }
                more(sections.active.count, expanded: $expanded)
            }
            if !sections.inactive.isEmpty {
                let explicit = revealClosed && sections.active.isEmpty
                let title = app.t("已结束与搁置", "Closed & inactive")
                if !explicit {
                    Button {
                        revealInactive.toggle()
                        expandInactive = false
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "archivebox").foregroundStyle(.secondary)
                            Text(title).font(.headline)
                            Text(String(sections.inactive.count)).monospacedDigit().foregroundStyle(.secondary)
                            Spacer()
                            Text(app.t(revealInactive ? "收起" : "展开", revealInactive ? "Collapse" : "Show"))
                                .font(.callout).foregroundStyle(.secondary)
                            Image(systemName: revealInactive ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).frame(height: 42)
                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 13))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if revealInactive || explicit {
                    LazyVStack(spacing: 0) {
                        ForEach(ProjectSections.page(sections.inactive, expanded: expandInactive)) { row in
                            if row.id != sections.inactive.first?.id { Divider() }
                            HStack(spacing: 10) {
                                Button {
                                    actions.open(row)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(row.title).font(.body.weight(.medium)).lineLimit(1)
                                        ProjectTypeBadge(row: row)
                                        TopicFlags(row: row)
                                        Spacer(minLength: 4)
                                        Text(row.activityDate, format: .dateTime.year().month().day())
                                            .font(.caption).foregroundStyle(.secondary)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                TopicStateMenu(row: row, preview: actions.preview)
                                TopicChatButton(row: row, preview: actions.preview)
                            }.padding(.vertical, 10)
                        }
                    }.padding(.horizontal, 15).modifier(MemoryPanel(radius: 15))
                    more(sections.inactive.count, expanded: $expandInactive)
                }
            }
        }
        .onChange(of: revealClosed) { _, _ in
            expanded = false
            revealInactive = false
            expandInactive = false
        }
    }

    @ViewBuilder private func more(_ count: Int, expanded: Binding<Bool>) -> some View {
        if count > ProjectSections.limit {
            let amount = count - ProjectSections.limit
            let open = expanded.wrappedValue
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                Label(
                    open
                        ? app.t("收起项目", "Show fewer projects")
                        : app.t("展开其余 \(amount) 个项目", "Show \(amount) more projects"),
                    systemImage: open ? "chevron.up" : "chevron.down"
                )
                .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain).foregroundStyle(app.accent)
            .padding(.vertical, 5).frame(maxWidth: .infinity)
        }
    }
}

private struct ProjectCard: View {
    @EnvironmentObject private var app: JarvisStore
    let row: MemoryRecord
    let links: [MemoryRecord]
    let actions: TopicActions
    private var color: Color { row.topicInk }

    var body: some View {
        let tasks = TopicIndex.progress(links)
        let people = links.filter { $0.category == .people }
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                TopicStateMenu(row: row, preview: actions.preview)
                TopicFlags(row: row)
                Spacer()
                if !actions.preview {
                    Button {
                        actions.add(TopicActions.draft(.tasks, linkedTo: row))
                    } label: {
                        Label(app.t("添加任务", "Add task"), systemImage: "plus")
                            .font(.callout).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
            }
            Button {
                actions.open(row)
            } label: {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 13) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(row.title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                                ProjectTypeBadge(row: row)
                            }
                            Text(row.topicField(0) ?? row.readingBody).foregroundStyle(.secondary)
                                .lineSpacing(3).lineLimit(2, reservesSpace: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if tasks.total > 0 {
                            let progress = Double(tasks.done) / Double(tasks.total)
                            let fill = ProjectProgress(done: tasks.done, total: tasks.total)
                            ZStack {
                                Circle().stroke(fill.tint.opacity(0.16), lineWidth: 5)
                                Circle().trim(from: 0, to: progress)
                                    .stroke(fill.tint.gradient, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                VStack(spacing: 2) {
                                    Image(systemName: fill.symbol).font(.caption.weight(.semibold)).foregroundStyle(
                                        fill.tint)
                                    Text("\(tasks.done)/\(tasks.total)").monospacedDigit()
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .lineLimit(1).minimumScaleFactor(0.55)
                                }.padding(5)
                            }
                            .frame(width: 53, height: 53)
                            .help(app.t("关联任务完成数，已排除取消项", "Completed linked tasks, excluding cancellations"))
                        } else {
                            Image(systemName: row.projectSymbol).font(.title2)
                                .foregroundStyle(color.gradient).frame(width: 51, height: 51)
                                .background(color.opacity(0.09), in: Circle())
                        }
                    }
                    let milestone = row.topicField(3) ?? row.topicField(2)
                    HStack(spacing: 7) {
                        Image(systemName: milestone == nil ? "calendar" : "arrow.right.circle.fill")
                            .foregroundStyle(color)
                        if let milestone {
                            Text(milestone).lineLimit(1)
                        } else {
                            Text(app.t("更新于", "Updated"))
                            Text(row.updated, format: .dateTime.year().month().day())
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.callout).padding(.horizontal, 10).frame(height: 32)
                    .background(color.opacity(0.075), in: RoundedRectangle(cornerRadius: 9))
                }
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            HStack(spacing: 7) {
                HStack(spacing: -4) {
                    ForEach(people.prefix(4)) { person in
                        Button {
                            actions.open(person)
                        } label: {
                            MemoryAvatar(row: person, size: 24)
                                .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                        }.buttonStyle(.plain).help(person.title).accessibilityLabel(person.title)
                    }
                    if people.count > 4 { Text("+\(people.count - 4)").padding(.leading, 10) }
                }
                if people.isEmpty, let owner = row.topicField(1) {
                    Text(owner).lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    actions.open(row)
                } label: {
                    HStack(spacing: 5) {
                        if !links.isEmpty { Label(String(links.count), systemImage: "link") }
                        Text(app.t("详情", "Details"))
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                }.buttonStyle(.plain).fixedSize()
                TopicChatButton(row: row, preview: actions.preview)
            }.font(.callout).foregroundStyle(.secondary).frame(height: 28)
        }
        .padding(16)
        .background(
            LinearGradient(colors: [color.opacity(0.065), .clear], startPoint: .topLeading, endPoint: .center),
            in: RoundedRectangle(cornerRadius: 17)
        )
        .modifier(TopicSurface(color: color))
    }
}

/// The collapsed limit follows the longer open lane, not the lifetime number
/// of completed tasks. Explicit closed-only searches can still browse a first page.
struct TaskSections {
    let lanes: [[MemoryRecord]]
    let limit: Int
    var extra: Int { max(0, lanes[2].count - limit) }
    init(_ rows: [MemoryRecord], focused: Bool) {
        var result = [[MemoryRecord]](repeating: [], count: 3)
        for row in rows { result[TopicIndex.lane(row)].append(row) }
        lanes = result
        let open = max(result[0].count, result[1].count)
        limit = open == 0 && focused ? 10 : open
    }
    func length(_ column: Int, expanded: Bool) -> Int {
        column == 2 && !expanded ? min(limit, lanes[2].count) : lanes[column].count
    }
}

struct TaskBoard: View {
    @EnvironmentObject private var app: JarvisStore
    let sections: TaskSections
    let index: TopicIndex
    let actions: TopicActions
    let filtered: Bool
    let compact: Bool
    let project: MemoryRecord?
    let highlighted: UUID?
    @State private var expanded = false
    private var revealing: Bool {
        expanded || (highlighted != nil && sections.lanes[2].contains { $0.id == highlighted })
    }
    @State private var stacked = false
    private var colors: [Color] { [MemoryPalette.task, MemoryPalette.project, MemoryPalette.knowledge] }
    private func heading(_ lane: Int) -> some View {
        let titles = [app.t("待开始", "Backlog"), app.t("推进中", "In progress"), app.t("已结束", "Closed")]
        let items = sections.lanes[lane]
        return HStack(spacing: 7) {
            Circle().fill(colors[lane]).frame(width: 8, height: 8)
            Text(titles[lane]).font(.headline)
            Text(String(items.count)).font(.memoryNumber(12)).foregroundStyle(MemoryPalette.muted)
            Spacer(minLength: 1)
            if !actions.preview && lane < 2 {
                Button {
                    let state = filtered ? items.first?.state : lane + 1
                    actions.add(TopicActions.draft(.tasks, state: state, linkedTo: project))
                } label: {
                    Image(systemName: "plus").frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).help(app.t("添加任务", "Add task"))
            } else if lane == 2 && expanded && sections.extra > 0 {
                Button {
                    expanded = false
                } label: {
                    Label(app.t("收起", "Collapse"), systemImage: "chevron.up")
                }
                .buttonStyle(.plain).font(.callout).foregroundStyle(app.accent)
            }
        }.padding(.horizontal, 5).frame(height: 26)
    }
    private var more: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack {
                Text(
                    expanded
                        ? app.t("收起已结束", "Collapse closed")
                        : app.t("展开其余 \(sections.extra) 项", "Show \(sections.extra) more"))
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
            }.font(.callout.weight(.medium)).frame(maxWidth: .infinity).frame(height: 32)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary)
    }
    @ViewBuilder private func card(_ row: MemoryRecord) -> some View {
        let projects = index[row].filter { $0.category == .projects }
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 4) {
                    TaskProjectLabel(projects: projects, open: actions.open)
                    MemoryTile(
                        item: row, grid: false, links: index[row].count, focused: true, topicPreview: actions.preview
                    ) { actions.open(row) }
                }.padding(.horizontal, 8)
            } else {
                TaskCard(row: row, projects: projects, actions: actions)
            }
        }.overlay(
            RoundedRectangle(cornerRadius: 14).strokeBorder(
                app.accent.opacity(row.id == highlighted ? 0.85 : 0), lineWidth: 2
            ).allowsHitTesting(false)
        )
        .id(row.id)
    }
    private var columns: [Int] { (0...2).filter { !filtered || !sections.lanes[$0].isEmpty } }
    var body: some View {
        let lanes = columns
        let heights = (0...2).map { sections.length($0, expanded: revealing) }
        Group {
            if compact {
                LazyVStack(alignment:.leading,spacing:8) {
                    ForEach(lanes,id:\.self) { lane in
                        heading(lane)
                        ForEach(sections.lanes[lane].prefix(heights[lane])) { row in card(row) }
                    }
                    if sections.extra>0 {more}
                }
            } else {
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                     : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
                layout {
                    ForEach(lanes, id: \.self) { lane in
                        LazyVStack(alignment: .leading, spacing: 9) {
                            heading(lane)
                            if sections.lanes[lane].isEmpty {
                                Text(app.t("暂无任务","No tasks")).font(.callout).foregroundStyle(.secondary)
                                    .frame(maxWidth:.infinity,minHeight:48)
                            }
                            ForEach(sections.lanes[lane].prefix(heights[lane])) { row in card(row) }
                            if lane==2 && sections.extra>0 {more}
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .top)
                        .background(stacked ? MemoryPalette.soft : .clear, in: .rect(cornerRadius: 14))
                    }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < CGFloat(lanes.count) * 236 } action: { stacked = $0 }
        .background {
            if !compact && !stacked {
                HStack(spacing: 12) {
                    ForEach(lanes, id: \.self) { lane in
                        RoundedRectangle(cornerRadius: 14).fill(MemoryPalette.soft)
                    }
                }
            }
        }
        .onChange(of: sections.lanes[2].map(\.id)) { _, _ in expanded = false }
    }
}

private struct TaskCard: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    let row: MemoryRecord
    let projects: [MemoryRecord]
    let actions: TopicActions
    @State private var hovered = false

    var body: some View {
        let closed = row.state == 4 || row.state == 5
        let paired = app.desk.taskPairs?.first(where:{ $0.task == row.id })?.todo
        let task = row.privateReminder ?? app.desk.todos.first(where:{ $0.id == paired })
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    TaskProjectLabel(projects: projects, open: actions.open)
                    Spacer(minLength: 1)
                    TopicRankBadge(rank: row.topicRank)
                }
                VStack(alignment: .leading, spacing: 6) {
                    TaskProjectLabel(projects: projects, open: actions.open)
                    TopicRankBadge(rank: row.topicRank)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Button {
                    store.chooseTopicState(closed ? 1 : 4, for: row)
                } label: {
                    Image(systemName: closed ? (row.state == 4 ? "checkmark.circle.fill" : "xmark.circle") : "circle")
                        .font(.system(size: 17)).foregroundStyle(closed ? row.topicInk : .secondary)
                        .frame(width: 18, height: 19)
                }
                .buttonStyle(.plain).disabled(actions.preview)
                .help(closed ? app.t("重新打开", "Reopen") : app.t("标记完成", "Mark complete"))
                .accessibilityLabel(closed ? app.t("重新打开", "Reopen") : app.t("标记完成", "Mark complete"))
                Button {
                    actions.open(row)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(task?.plan?.action ?? row.title).font(.system(size: 14, weight: .semibold)).lineLimit(3)
                            .strikethrough(closed).foregroundStyle(closed ? .secondary : .primary)
                        if !closed && !row.body.isEmpty {
                            Text(verbatim: String(row.readingBody.prefix(220))).font(.callout).foregroundStyle(
                                .secondary
                            ).lineLimit(3).lineSpacing(2)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if !closed, let owner = row.topicField(1) { attribute(owner, "person") }
            if !closed, let due = row.taskDeadline {
                attribute(
                    due.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)),
                    "calendar")
            } else if !closed, let date = row.topicField(3) {
                attribute(date, "calendar")
            }
            if let reason = row.topicField(closed ? 5 : 4) {
                attribute(reason, closed ? "checkmark.seal" : "hourglass")
            }
            HStack(spacing: 6) {
                TopicStateMenu(row: row, preview: actions.preview)
                Spacer(minLength: 2)
                TopicFlags(row: row)
                TopicChatButton(row: row, preview: actions.preview)
            }
        }.padding(13)
            .background(MemoryPalette.paper, in: .rect(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11)
                .strokeBorder(hovered ? MemoryPalette.project.opacity(0.52) : MemoryPalette.line)
                .allowsHitTesting(false))
            .onHover { hovered = $0 }
    }

    private func attribute(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).font(.caption).lineLimit(2).foregroundStyle(.secondary)
    }
}
