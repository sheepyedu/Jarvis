import SwiftUI

/// Optional stored values from older libraries stay visibly unassigned.
enum TopicRank: Int, CaseIterable {
    case important = 2
    case normal = 1
    case low = 0
    case unassigned = -1

    var stored: Int? { self == .unassigned ? nil : rawValue }
    var color: Color {
        switch self {
        case .important: .red
        case .normal: .blue
        case .low: .teal
        case .unassigned: .secondary
        }
    }
    var icon: String {
        switch self {
        case .important: "flag.fill"
        case .normal: "equal"
        case .low: "arrow.down"
        case .unassigned: "minus.circle"
        }
    }
    func label(_ en: Bool) -> String {
        switch self {
        case .important: en ? "High" : "重要"
        case .normal: en ? "Normal" : "普通"
        case .low: en ? "Low" : "较低"
        case .unassigned: en ? "Unrated" : "未分级"
        }
    }
}

enum TopicArea: String, CaseIterable {
    case work, life, unassigned

    var stored: String? { self == .unassigned ? nil : rawValue }
    var icon: String {
        switch self {
        case .work: "briefcase.fill"
        case .life: "house.fill"
        case .unassigned: "tray"
        }
    }
    func label(_ en: Bool) -> String {
        switch self {
        case .work: en ? "Work" : "工作"
        case .life: en ? "Life" : "生活"
        case .unassigned: en ? "Unsorted" : "待分类"
        }
    }
}

extension MemoryRecord {
    var topicRank: TopicRank { importance.flatMap(TopicRank.init(rawValue:)) ?? .unassigned }
    var topicArea: TopicArea { taskDomain.flatMap(TopicArea.init(rawValue:)) ?? .unassigned }
    var topicFilterState: Int { isDormantProject ? 4 : state }

    var projectSymbol: String {
        if isDormantProject { return "pause.circle.fill" }
        switch state {
        case 1: return "play.circle.fill"
        case 2: return "exclamationmark.triangle.fill"
        case 3: return "checkmark.seal.fill"
        case 4: return "archivebox.fill"
        default: return "calendar.badge.clock"
        }
    }
    func topicStatus(_ en: Bool) -> String {
        if isDormantProject { return en ? "On hold" : "已搁置" }
        return stateName(en)
    }
}

/// Independent of state, search, and privacy. nil is "all", distinct from unset metadata.
struct TopicRefinement: Equatable {
    var rank: TopicRank?
    var area: TopicArea?
    var project: TaskMembership = .unchanged
    var projectType: ProjectType?
    var active: Bool { projectType != nil || rank != nil || area != nil || project != .unchanged }
    func includes(_ task: MemoryRecord, index: TopicIndex?) -> Bool {
        guard [.tasks, .knowledge, .people].contains(task.category), let index else { return true }
        switch project {
        case .unchanged: return true
        case .independent: return !index[task].contains { $0.category == .projects }
        case .project(let id): return index[task].contains { $0.id == id && $0.category == .projects }
        }
    }
    func matches(_ row: MemoryRecord) -> Bool {
        if row.category == .projects, let projectType { return row.resolvedProjectType == projectType }
        guard row.category == .tasks || row.category == .knowledge else { return true }
        return (rank == nil || row.topicRank == rank)
            && (area == nil || row.category != .tasks || row.topicArea == area)
    }
    func applying(to row: MemoryRecord) -> MemoryRecord {
        var result = row
        if let projectType { result.selectProjectType(projectType) }
        if let rank, row.category == .tasks || row.category == .knowledge { result.importance = rank.stored }
        if let area, row.category == .tasks { result.taskDomain = area.stored }
        return result
    }
}

enum TopicOrder {
    case priority, recent, title

    func precedes(_ lhs: MemoryRecord, _ rhs: MemoryRecord) -> Bool {
        if self == .priority && lhs.category == .tasks && rhs.category == .tasks { return TaskOrder.before(lhs, rhs) }
        if lhs.pinned != rhs.pinned { return lhs.pinned }
        if self == .priority, lhs.topicRank != rhs.topicRank {
            return lhs.topicRank.rawValue > rhs.topicRank.rawValue
        }
        if self == .title { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
        return lhs.updated > rhs.updated
    }
}

struct ProjectTypeBadge: View {
    @EnvironmentObject private var app: JarvisStore
    let row: MemoryRecord

    var body: some View {
        MemoryChip(title: row.resolvedProjectType.label(app.english),
                   color: row.resolvedProjectType == .investment ? .blue : .secondary)
            .fixedSize()
    }
}

struct TopicRankBadge: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    let rank: TopicRank

    var body: some View {
        let ink =
            scheme == .dark
            ? rank.color.mix(with: .white, by: 0.28) : rank.color.mix(with: .black, by: 0.32)
        MemoryChip(title: rank.label(app.english), color: ink, icon: rank.icon)
            .fixedSize().accessibilityLabel(app.t("重要程度", "Importance") + " · " + rank.label(app.english))
    }
}

struct TopicDomainLabel: View {
    @EnvironmentObject private var app: JarvisStore
    let area: TopicArea

    var body: some View {
        Label(area.label(app.english), deskIcon: area.icon)
            .font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
            .help(area.label(app.english)).accessibilityLabel(area.label(app.english))
    }
}

struct TopicClassificationEditor: View {
    @EnvironmentObject private var app: JarvisStore
    @Binding var row: MemoryRecord

    var body: some View {
        Grid(alignment: .leading, verticalSpacing: 10) {
            GridRow {
                Text(app.t("重要程度", "Importance"))
                Picker(app.t("重要程度", "Importance"), selection: $row.importance) {
                    ForEach(TopicRank.allCases, id: \.self) { rank in
                        Text(rank.label(app.english)).tag(rank.stored)
                    }
                }.labelsHidden().pickerStyle(.segmented)
            }
            if row.category == .tasks {
                GridRow {
                    Text(app.t("任务类型", "Area"))
                    Picker(app.t("任务类型", "Area"), selection: $row.taskDomain) {
                        ForEach(TopicArea.allCases, id: \.self) { area in
                            Label(area.label(app.english), deskIcon: area.icon).tag(area.stored)
                        }
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
        }
        .deskFont(.callout)
    }
}

struct TopicRefinementBar: View {
    @EnvironmentObject private var app: JarvisStore
    let type: MemoryCategory
    @Binding var selection: TopicRefinement

    var projects: [MemoryRecord] = []
    var count: Int = 0
    private var importance: String { app.t("重要程度", "Importance") }
    private var area: String { app.t("任务类型", "Area") }
    private var project: String { type == .tasks ? app.t("项目归属", "Project") : app.t("关联项目", "Linked project") }
    private var independent: String { type == .tasks ? app.t("独立任务", "Standalone") : app.t("未关联项目", "No linked project") }
    private var all: String { app.t("全部", "All") }
    private var projectName: String {
        switch selection.project {
        case .unchanged: return project
        case .independent: return independent
        case .project(let id): return projects.first { $0.id == id }?.title ?? project
        }
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 11) {
                ranks
                if type == .tasks {
                    Divider().frame(height: 16)
                    areas
                    Divider().frame(height: 16)
                }
                projectMenu
            }.fixedSize()
            HStack(spacing: 9) {
                DeskMenu(indicator: true) { rankOptions } label: {
                    Label(selection.rank?.label(app.english) ?? importance, deskIcon: "flag")
                }
                if type == .tasks {
                    DeskMenu(indicator: true) { areaOptions } label: {
                        Label(selection.area?.label(app.english) ?? area, deskIcon: "square.grid.2x2")
                    }
                }
                projectMenu
                if selection.active { clear }
            }.fixedSize()
            DeskMenu(indicator: true) {
                DeskMenu(importance) { rankOptions }
                if type == .tasks {
                    DeskMenu(area) { areaOptions }
                }
                DeskMenu(project) { projectOptions }
                if selection.active {
                    DeskMenuSeparator()
                    DeskMenuAction(app.t("清除筛选", "Clear filters")) { selection = TopicRefinement() }
                }
            } label: {
                Label(app.t("筛选", "Filters") + "  \(count)", deskIcon: "line.3.horizontal.decrease.circle")
            }.fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
        .onChange(of: projects.map(\.id)) { _, ids in
            if case .project(let id) = selection.project, !ids.contains(id) { selection.project = .unchanged }
        }
    }
    private var clear: some View {
        Button { selection = TopicRefinement() } label: { Image(deskIcon: "xmark.circle") }
            .deskBarControl(side: 24).help(app.t("清除筛选", "Clear filters"))
    }
    private var ranks: some View {
        HStack(spacing: 1) {
            Text(importance).deskFont(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.trailing, 5)
            option(all, nil, selected: selection.rank == nil, tint: type.memoryTint) { selection.rank = nil }
            ForEach(TopicRank.allCases, id: \.self) { rank in
                option(rank.label(app.english), rank.icon, selected: selection.rank == rank, tint: rank.color) {
                    selection.rank = selection.rank == rank ? nil : rank
                }
            }
        }.accessibilityElement(children: .contain).accessibilityLabel(importance)
    }
    private var areas: some View {
        HStack(spacing: 1) {
            Text(area).deskFont(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.trailing, 5)
            option(all, nil, selected: selection.area == nil, tint: type.memoryTint) { selection.area = nil }
            ForEach(TopicArea.allCases, id: \.self) { item in
                option(item.label(app.english), item.icon, selected: selection.area == item,
                       tint: item == .life ? .pink : .indigo) {
                    selection.area = selection.area == item ? nil : item
                }.accessibilityIdentifier("tasks." + item.rawValue)
            }
        }
    }
    private var projectMenu: some View {
        DeskMenu(indicator: true) { projectOptions } label: {
            MemoryCategory.projects.artworkLabel(projectName).lineLimit(1).truncationMode(.tail)
        }.frame(maxWidth: 195).accessibilityIdentifier(type.rawValue + ".byProject").help(projectName)
    }
    @ViewBuilder private var rankOptions: some View {
        DeskMenuChoice(all, selected: selection.rank == nil) { selection.rank = nil }
        ForEach(TopicRank.allCases, id: \.self) { value in
            DeskMenuChoice(value.label(app.english), icon: value.icon, selected: selection.rank == value) {
                selection.rank = value
            }
        }
    }
    @ViewBuilder private var areaOptions: some View {
        DeskMenuChoice(all, selected: selection.area == nil) { selection.area = nil }
        ForEach(TopicArea.allCases, id: \.self) { value in
            DeskMenuChoice(value.label(app.english), icon: value.icon, selected: selection.area == value) {
                selection.area = value
            }
        }
    }
    @ViewBuilder private var projectOptions: some View {
        DeskMenuChoice(type == .tasks ? app.t("全部项目与独立任务", "All projects and standalone tasks") : all,
                       selected: selection.project == .unchanged) { selection.project = .unchanged }
        DeskMenuChoice(independent,
                       selected: selection.project == .independent) { selection.project = .independent }
        ForEach(projects) { parent in
            DeskMenuChoice(parent.title, selected: selection.project == .project(parent.id)) {
                selection.project = .project(parent.id)
            }
        }
    }

    private func option(
        _ title: String, _ icon: String?, selected: Bool, tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(deskIcon: icon).font(.caption.weight(.semibold)).foregroundStyle(tint) }
                Text(title).lineLimit(1).deskFont(.callout.weight(selected ? .semibold : .regular))
            }
            .padding(.horizontal, 10).frame(height: 27)
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .background(tint.opacity(selected ? 0.11 : 0), in: .rect(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(DeskActionStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
