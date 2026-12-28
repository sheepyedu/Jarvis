import SwiftUI

enum TaskMembership: Hashable {
    case unchanged, independent
    case project(UUID)
}
struct TaskDestination: Identifiable {
    let id = UUID()
    let task: UUID
    let sample: Bool
}

struct TaskProjectLabel: View {
    @EnvironmentObject private var app: OddotStore
    let projects: [MemoryRecord]
    let open: (MemoryRecord) -> Void
    var body: some View {
        Group {
            if projects.count > 1 {
                Menu {
                    ForEach(projects) { row in Button(row.title) { open(row) } }
                } label: {
                    Label(app.t("\(projects.count) 个关联项目", "\(projects.count) projects"), systemImage: "folder")
                }
                .menuStyle(.borderlessButton).fixedSize()
            } else if let parent = projects.first {
                Button {
                    open(parent)
                } label: {
                    Label(parent.title, systemImage: "folder.fill").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).foregroundStyle(parent.topicInk).help(parent.title)
            } else {
                Label(app.t("独立任务", "Standalone"), systemImage: "square.dashed").lineLimit(1).foregroundStyle(
                    .secondary)
            }
        }.font(.callout.weight(.medium))
    }
}

struct TaskProjectPicker: View {
    @EnvironmentObject private var app: OddotStore
    @EnvironmentObject private var store: MemoryStore
    let task: MemoryRecord
    @Binding var selection: TaskMembership
    var body: some View {
        let projects = store.records.filter { $0.category == .projects && $0.id != task.id }.sorted(
            by: TopicOrder.recent.precedes)
        let linked = task.related(in: projects)
        let current: TaskMembership =
            linked.count > 1 ? .unchanged : linked.first.map { .project($0.id) } ?? .independent
        Picker(
            app.t("所属项目", "Project"),
            selection: Binding(get: { selection == .unchanged ? current : selection }, set: { selection = $0 })
        ) {
            if linked.count > 1 {
                Text(app.t("保留现有 \(linked.count) 个关联项目", "Keep \(linked.count) linked projects")).tag(
                    TaskMembership.unchanged)
            }
            Label(app.t("独立任务", "Standalone task"), systemImage: "square.dashed").tag(TaskMembership.independent)
            if !projects.isEmpty { Divider() }
            ForEach(projects) { row in
                Label(row.title, systemImage: row.projectSymbol).tag(TaskMembership.project(row.id))
            }
        }.accessibilityIdentifier("task.project")
    }
}

struct ProjectChildren: View {
    @EnvironmentObject private var app: OddotStore
    let project: MemoryRecord
    let tasks: [MemoryRecord]
    let preview: Bool
    let add: () -> Void
    let select: (MemoryRecord) -> Void
    var body: some View {
        let all = tasks.sorted(by: TaskOrder.before)
        let counts = TopicIndex.progress(tasks)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Text(app.t("子任务", "Subtasks")).font(.headline)
                Text("\(tasks.count)").foregroundStyle(Aizuri.secondary).monospacedDigit()
                Spacer()
                if counts.total > 0 {
                    Text(app.t("已完成 \(counts.done)/\(counts.total)", "\(counts.done)/\(counts.total) done")).font(
                        .caption
                    ).foregroundStyle(Aizuri.secondary)
                }
                if !preview {
                    Button(action: add) { Label(app.t("新建子任务", "Add subtask"), systemImage: "plus") }
                        .buttonStyle(.borderless).accessibilityIdentifier("project.addTask")
                }
            }
            if all.isEmpty {
                Text(app.t("暂无子任务", "No subtasks yet")).font(.callout).foregroundStyle(Aizuri.secondary)
            } else {
                ForEach(all) { task in
                    Button {
                        select(task)
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: task.topicArea.icon).foregroundStyle(
                                task.topicArea == .life ? Aizuri.jade : Aizuri.secondary
                            ).frame(width: 17)
                            Text(task.title).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer()
                            MemoryChip(title: task.topicStatus(app.english), color: task.topicInk)
                            Image(systemName: "arrow.up.right").foregroundStyle(Aizuri.caption).font(.caption)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(app.t("在任务中打开", "Open in Tasks")).accessibilityIdentifier(
                        "project.task." + task.id.uuidString)
                }
            }
        }.padding(12).background(project.topicInk.opacity(0.06), in: .rect(cornerRadius: 7))
    }
}

struct TaskAreaBoards: View {
    @EnvironmentObject private var app: OddotStore
    @Environment(\.colorScheme) private var scheme
    let rows: [MemoryRecord]
    let library: [MemoryRecord]
    let actions: TopicActions
    let filtered: Bool
    let searching: Bool
    let compact: Bool
    let highlighted: UUID?
    let filter: TaskMembership
    var body: some View {
        let index = TopicIndex(library)
        let groups = Dictionary(grouping: TaskSync.taskRows(rows, desk: app.desk, highlight: highlighted), by: \.topicArea)
        VStack(alignment: .leading, spacing: 14) {
            if groups.isEmpty {
                ContentUnavailableView(app.t("暂无匹配任务", "No matching tasks"), systemImage: "tray")
            }
            ForEach(TopicArea.allCases, id: \.self) { area in
                if let list = groups[area] {
                    let color: Color = area == .life ? Aizuri.jade : area == .work ? Aizuri.accent : Aizuri.secondary
                    let scoped = TopicActions(
                        preview: actions.preview, open: actions.open,
                        add: { row in
                            var new = row
                            new.taskDomain = area.stored
                            if case .project(let parent) = filter {
                                new.links = [parent]
                                new.isPrivate = library.first(where: { $0.id == parent })?.isPrivate == true
                            }
                            actions.add(new)
                        })
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: area.icon).foregroundStyle(color)
                            Text(area.label(app.english)).font(.system(size: 16, weight: .semibold))
                            Text("\(list.count)").font(.callout).monospacedDigit().foregroundStyle(Aizuri.secondary)
                            Spacer()
                            if !actions.preview && !app.memoryReadOnly {
                                Button {
                                    scoped.add(TopicActions.draft(.tasks))
                                } label: {
                                    Image(systemName: "plus.circle").font(.title3)
                                }
                                .buttonStyle(.plain).foregroundStyle(color).accessibilityLabel(
                                    app.t("新增任务", "New task"))
                            }
                        }.padding(.horizontal, 8)
                        TaskBoard(
                            sections: TaskSections(list, focused: filtered || searching), index: index,
                            actions: scoped, filtered: filtered, compact: compact, area: area,
                            highlighted: highlighted)
                    }.padding(11)
                        .background(
                            color.opacity(area == .life ? (scheme == .dark ? 0.105 : 0.065) : 0.025),
                            in: .rect(cornerRadius: 10)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10).strokeBorder(
                                color.opacity(area == .life ? 0.13 : 0.07)
                            ).allowsHitTesting(false))
                }
            }
        }
    }
}
