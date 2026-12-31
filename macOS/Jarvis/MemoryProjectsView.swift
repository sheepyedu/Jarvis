import SwiftUI

/// Main `记忆-项目` view with category filter pills, `新建分类` modal, batch select & move
/// on unclassified projects, fine-grained `行业` grouping, and `行业综述` drill-down.
struct MemoryProjectsView: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var runtime = DreamRuntime.shared

    let items: [MemoryRecord]
    let allLibrary: [MemoryRecord]
    let preview: Bool
    let searching: Bool
    let onOpenProject: (MemoryRecord) -> Void
    let onOpenRecord: (MemoryRecord) -> Void
    let onNewProject: (_ categoryID: String?, _ sector: String?) -> Void

    @State private var selectedCategoryID: String? = nil
    @State private var activeSector: String? = nil
    @State private var selectedIDs: Set<UUID> = []
    @State private var editingCategory: ProjectCategory?
    @State private var showingNewCategory = false
    @State private var createCategoryAndMove = false
    @State private var showingMoveSheet = false
    @State private var editingProject: MemoryRecord? = nil

    private var categories: [ProjectCategory] { store.projectCategories }

    private var isUnclassifiedFilter: Bool {
        selectedCategoryID == ProjectCategory.unclassifiedID
    }

    private var visibleItems: [MemoryRecord] {
        guard let selectedCategoryID else { return items }
        return items.filter { $0.resolvedProjectCategoryID == selectedCategoryID }
    }

    private var selectedVisibleIDs: Set<UUID> {
        let visibleSet = Set(visibleItems.map(\.id))
        return selectedIDs.intersection(visibleSet)
    }

    private var topicIndex: TopicIndex {
        TopicIndex(allLibrary)
    }

    private var groupedBySector: [(sector: String, rows: [MemoryRecord])] {
        let grouped = Dictionary(grouping: visibleItems) { $0.resolvedSector ?? "" }
        let named = grouped
            .filter { !$0.key.isEmpty }
            .sorted { lhs, rhs in
                if lhs.value.count != rhs.value.count {
                    return lhs.value.count > rhs.value.count
                }
                return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
            }
            .map { (sector: $0.key, rows: $0.value) }
        if let unset = grouped[""], !unset.isEmpty {
            return named + [(sector: "", rows: unset)]
        }
        return named
    }

    var body: some View {
        Group {
            if let sector = activeSector {
                sectorDrillDown(sector)
            } else {
                mainProjectsContent
            }
        }
        .onChange(of: selectedCategoryID) { _, next in
            if next != ProjectCategory.unclassifiedID {
                selectedIDs.removeAll()
            }
        }
        .onChange(of: items.map(\.id)) { _, ids in
            let valid = Set(ids)
            selectedIDs = selectedIDs.intersection(valid)
        }
        .onChange(of: categories.map(\.id)) { _, ids in
            if let current = selectedCategoryID, !ids.contains(current) {
                selectedCategoryID = nil
            }
        }
        .onChange(of: preview) { _, _ in
            selectedCategoryID = nil
            activeSector = nil
            selectedIDs.removeAll()
        }
        .sheet(item: $editingCategory) { category in
            NewProjectCategorySheet(editing: category) { _ in
                app.flash(app.t("已更新分类规则", "Category rules updated"))
            }
        }
        .sheet(isPresented: $showingNewCategory, onDismiss: { createCategoryAndMove = false }) {
            NewProjectCategorySheet(
                moveCount: createCategoryAndMove ? selectedVisibleIDs.count : 0
            ) { created in
                if createCategoryAndMove && !selectedVisibleIDs.isEmpty {
                    let moved = selectedVisibleIDs
                    if store.assignProjects(moved, to: created.id, manual: true) {
                        selectedIDs.subtract(moved)
                        selectedCategoryID = created.id
                    }
                }
                createCategoryAndMove = false
            }
        }
        .sheet(isPresented: $showingMoveSheet) {
            MoveProjectsToCategorySheet(
                selectedIDs: selectedVisibleIDs,
                allItems: items,
                onMoved: { targetCategoryID in
                    let moved = selectedVisibleIDs
                    let movedAll = !moved.isEmpty && moved.count == visibleItems.count
                    selectedIDs.subtract(moved)
                    if movedAll {
                        selectedCategoryID = targetCategoryID
                    }
                },
                onRequestNewCategory: {
                    showingMoveSheet = false
                    createCategoryAndMove = true
                    DispatchQueue.main.async {
                        showingNewCategory = true
                    }
                }
            )
        }
        .sheet(item: $editingProject) { project in
            MemoryEditor(initial: project, fixedTopic: true, editingExisting: true) { _ in }
        }
    }

    // MARK: - Main Projects Board

    private var mainProjectsContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            categoryFilterRow

            if isUnclassifiedFilter && !preview && !visibleItems.isEmpty {
                unclassifiedBatchBar
            }

            if visibleItems.isEmpty {
                emptyProjectsState
            } else {
                let index = topicIndex
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(groupedBySector, id: \.sector) { group in
                        sectorSection(sector: group.sector, rows: group.rows, index: index)
                    }
                }
            }
        }
    }

    private var categoryFilterRow: some View {
        HStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    categoryPill(
                        id: nil,
                        title: app.t("全部", "All"),
                        count: items.count,
                        deletable: false
                    )
                    ForEach(categories) { category in
                        let count = items.filter { $0.resolvedProjectCategoryID == category.id }.count
                        categoryPill(
                            id: category.id,
                            title: category.displayName(app.english),
                            count: count,
                            deletable: !category.isSystem && !preview
                        )
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(MemoryPalette.hover)
                )
            }

            Spacer(minLength: 4)

            if !preview {
                if let selected = categories.first(where: { $0.id == selectedCategoryID && !$0.isSystem }) {
                    Button { editingCategory = selected } label: {
                        Label(app.t("编辑分类规则", "Edit category rules"), systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help(app.t("编辑分类规则", "Edit category rules"))
                }
                Button {
                    createCategoryAndMove = false
                    showingNewCategory = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 13, weight: .medium))
                        Text(app.t("新建分类", "New Category"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(MemoryPalette.paper)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(app.t("新建自定义项目分类", "Create a custom project category"))
            }
        }
    }

    private func categoryPill(id: String?, title: String, count: Int, deletable: Bool) -> some View {
        MemorySegment(title: title, count: count, selected: selectedCategoryID == id) {
            selectedCategoryID = id
        }
        .contextMenu {
            if deletable, let categoryID = id {
                Button(app.t("编辑分类规则", "Edit category rules")) {
                    editingCategory = categories.first { $0.id == categoryID }
                }
                Button(role: .destructive) {
                    if store.deleteProjectCategory(categoryID), selectedCategoryID == categoryID {
                        selectedCategoryID = nil
                    }
                } label: {
                    Label(app.t("删除分类", "Delete Category"), systemImage: "trash")
                }
            }
        }
    }

    private var unclassifiedBatchBar: some View {
        let allVisibleIDs = Set(visibleItems.map(\.id))
        let allSelected = !allVisibleIDs.isEmpty && selectedVisibleIDs.count == allVisibleIDs.count
        let hasSelection = !selectedVisibleIDs.isEmpty

        return HStack(spacing: 12) {
            Button {
                if allSelected {
                    selectedIDs.subtract(allVisibleIDs)
                } else {
                    selectedIDs.formUnion(allVisibleIDs)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: allSelected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13, weight: .medium))
                    Text(app.t("全选", "Select All"))
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(MemoryPalette.paper)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Text(app.t("已选 \(selectedVisibleIDs.count) 项", "\(selectedVisibleIDs.count) selected"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button {
                showingMoveSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(app.t("移至分类", "Move to Category"))
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(hasSelection ? Color(nsColor: .windowBackgroundColor) : .secondary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hasSelection ? Color.primary : Color.primary.opacity(0.1))
                )
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)

            Button {
                createCategoryAndMove = true
                showingNewCategory = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                    Text(app.t("新建分类并移入", "New Category & Move"))
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(hasSelection ? .primary : .tertiary)
                .padding(.horizontal, 8)
                .frame(height: 30)
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)

            Spacer()

            if hasSelection {
                Button(app.t("取消选择", "Clear")) {
                    selectedIDs.subtract(allVisibleIDs)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func sectorSection(sector: String, rows: [MemoryRecord], index: TopicIndex) -> some View {
        let isNamed = !sector.isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if isNamed {
                    Button {
                        activeSector = sector
                    } label: {
                        HStack(spacing: 6) {
                            Text(sector)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(app.t("未设置行业", "No sector"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                Text(
                    app.t(
                        "\(rows.count) 个项目",
                        rows.count == 1 ? "1 project" : "\(rows.count) projects"
                    )
                )
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(MemoryPalette.muted)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(MemoryPalette.soft, in: .rect(cornerRadius: 6))
                    .fixedSize()

                Spacer()

                if isNamed {
                    Button {
                        activeSector = sector
                    } label: {
                        HStack(spacing: 4) {
                            Text(app.t("行业综述", "Sector overview")).fixedSize()
                                .font(.system(size: 12.5, weight: .medium))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(MemoryPalette.link)
                        .padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 263), spacing: 14)], spacing: 14) {
                ForEach(rows) { row in
                    ProjectGridCard(
                        row: row,
                        links: index[row],
                        categoryName: categoryLabel(for: row),
                        preview: preview,
                        selectable: isUnclassifiedFilter && !preview,
                        isSelected: selectedIDs.contains(row.id),
                        isPending: !preview && store.isPendingDream(row.id),
                        onToggleSelect: {
                            if selectedIDs.contains(row.id) {
                                selectedIDs.remove(row.id)
                            } else {
                                selectedIDs.insert(row.id)
                            }
                        },
                        onOpen: { onOpenProject(row) },
                        onEdit: {
                            if preview {
                                onOpenProject(row)
                            } else {
                                editingProject = row
                            }
                        }
                    )
                }
            }
        }
    }

    private var emptyProjectsState: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(
                searching
                    ? app.t("没有匹配的项目记忆", "No matching project memories")
                    : app.t("该分类下暂无项目", "No projects in this category")
            )
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
            if !preview && !searching {
                Button {
                    onNewProject(selectedCategoryID, nil)
                } label: {
                    Label(app.t("新建项目", "New Project"), systemImage: "plus")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 210)
    }

    // MARK: - Industry Sector Drill-Down (`← 项目 > [行业名]`)

    private func sectorDrillDown(_ sector: String) -> some View {
        let index = topicIndex
        let projectPool = searching ? items : allLibrary.filter { $0.category == .projects }
        let sectorProjects = projectPool.filter { $0.resolvedSector == sector }
        let projectIDs = Set(sectorProjects.map(\.id))

        let relatedKnowledge: [MemoryRecord] = {
            var seen = Set<UUID>()
            var result: [MemoryRecord] = []
            for record in allLibrary where record.category == .knowledge {
                let sectorMatch = record.resolvedSector == sector
                let linkedMatch = !projectIDs.isDisjoint(with: Set(index[record].map(\.id)))
                if (sectorMatch || linkedMatch) && seen.insert(record.id).inserted {
                    result.append(record)
                }
            }
            return result.sorted { $0.effectiveCreatedAt > $1.effectiveCreatedAt }
        }()

        let sectorOverviewModel =
            runtime.history.sectorOverviews?[sector] ?? store.assets.customSectors[sector]
        let overviewText = sectorOverviewModel?.overview.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let local = overviewText.isEmpty ? LocalMemorySummary.render(sectorProjects + relatedKnowledge,
            label: app.t("本机摘要", "On this Mac")) : nil

        return VStack(alignment: .leading, spacing: 20) {
            // Breadcrumb header
            HStack(spacing: 8) {
                Button {
                    activeSector = nil
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(app.t("项目", "Projects"))
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)

                Text(sector)
                    .font(.system(size: 19, weight: .semibold)).lineLimit(2).help(sector)
                    .foregroundStyle(.primary)

                Spacer()

                Text(
                    app.t(
                        "\(sectorProjects.count) 个项目",
                        sectorProjects.count == 1 ? "1 project" : "\(sectorProjects.count) projects"
                    )
                )
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if !preview {
                    Button {
                        onNewProject(selectedCategoryID, sector)
                    } label: {
                        Label(app.t("新建项目", "New Project"), systemImage: "plus")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(MemoryActionStyle()).fixedSize()
                }
            }

            // Sector overview card (`✨ 行业综述`)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MemoryPalette.project)
                    Text(app.t("行业综述", "Sector Overview"))
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    if let updatedAt = sectorOverviewModel?.updatedAt, !overviewText.isEmpty {
                        Text(updatedAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }

                if overviewText.isEmpty && local == nil {
                    Text(
                        app.t(
                            "暂无行业综述。可先查看下方项目和关联知识。导入资料须在资料库另行确认整理。",
                            "No overview yet. Explore the projects and linked knowledge below. Imported files require separate approval in Materials."
                        )
                    )
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                } else {
                    Text(local ?? overviewText)
                        .font(.system(size: 14.5))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let sources = sectorOverviewModel?.sources, !sources.isEmpty, !overviewText.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(Set(sources)).sorted().prefix(5), id: \.self) { src in
                            Text(MemoryStore.sourceDisplayName(src, english: app.english))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(MemoryPalette.paper, in: .rect(cornerRadius: 6))
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MemoryPalette.soft, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MemoryPalette.line))

            // Section: 关注的项目
            VStack(alignment: .leading, spacing: 12) {
                Text(app.t("关注的项目", "Tracked Projects"))
                    .font(.system(size: 15, weight: .semibold))
                if sectorProjects.isEmpty {
                    Text(app.t("该行业暂无项目。", "No projects in this sector yet."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 263), spacing: 14)], spacing: 14) {
                        ForEach(sectorProjects) { row in
                            ProjectGridCard(
                                row: row,
                                links: index[row],
                                categoryName: categoryLabel(for: row),
                                preview: preview,
                                selectable: false,
                                isSelected: false,
                                isPending: !preview && store.isPendingDream(row.id),
                                onToggleSelect: {},
                                onOpen: { onOpenProject(row) },
                                onEdit: {
                                    if preview {
                                        onOpenProject(row)
                                    } else {
                                        editingProject = row
                                    }
                                }
                            )
                        }
                    }
                }
            }

            // Section: 相关知识
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Text(app.t("相关知识", "Related Knowledge"))
                        .font(.system(size: 15, weight: .semibold))
                    Text("\(relatedKnowledge.count)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if relatedKnowledge.isEmpty {
                    Text(app.t("暂无该行业相关知识记忆。", "No related knowledge memories for this sector yet."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(relatedKnowledge.enumerated()), id: \.element.id) { idx, note in
                            if idx > 0 {
                                Divider().padding(.leading, 56)
                            }
                            SectorKnowledgeRow(
                                record: note,
                                linkedProjects: index[note].filter { projectIDs.contains($0.id) },
                                onOpen: { onOpenRecord(note) }
                            )
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(MemoryPalette.paper)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
    }

    private func categoryLabel(for row: MemoryRecord) -> String {
        let cid = row.resolvedProjectCategoryID
        if let cat = categories.first(where: { $0.id == cid }) {
            return cat.displayName(app.english)
        }
        return row.resolvedProjectType.label(app.english)
    }
}

// MARK: - Project Card

private struct ProjectGridCard: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.colorScheme) private var scheme

    let row: MemoryRecord
    let links: [MemoryRecord]
    let categoryName: String
    let preview: Bool
    let selectable: Bool
    let isSelected: Bool
    let isPending: Bool
    let onToggleSelect: () -> Void
    let onOpen: () -> Void
    let onEdit: () -> Void

    @State private var hovered = false

    private var openTodoCount: Int {
        links.filter { $0.category == .tasks && $0.state < 4 }.count
    }

    private var summaryText: String {
        let text = row.displayProjectSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(spacing: 7) {
                if selectable {
                    Button(action: onToggleSelect) {
                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        isSelected
                            ? app.t("取消选择 \(row.title)", "Deselect \(row.title)")
                            : app.t("选择 \(row.title)", "Select \(row.title)")
                    )
                }

                Image(systemName: "building.2")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MemoryPalette.project)
                    .frame(width: 30, height: 30).background(MemoryPalette.project.opacity(0.10), in: .rect(cornerRadius: 8))

                Button(action: selectable ? onToggleSelect : onOpen) {
                    HStack(spacing: 6) {
                        Text(row.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(MemoryPalette.ink)
                            .lineLimit(2).multilineTextAlignment(.leading)
                            .help(row.title)

                        if isPending {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6.5, height: 6.5)
                                .help(app.t("待整理", "Pending organize"))
                                .accessibilityLabel(app.t("待整理", "Pending organize"))
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 12.5))
                        .foregroundStyle(hovered ? .primary : .secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(app.t("编辑项目", "Edit project"))
                .accessibilityLabel(app.t("编辑 \(row.title)", "Edit \(row.title)"))
            }

            // Summary body (toggles selection in batch mode, otherwise opens project detail drawer)
            Button(action: selectable ? onToggleSelect : onOpen) {
                Text(
                    summaryText.isEmpty
                        ? app.t("暂无项目综述", "No project summary yet")
                        : summaryText
                )
                .font(.system(size: 13))
                .foregroundStyle(summaryText.isEmpty ? .tertiary : .secondary)
                .lineSpacing(3.5)
                .lineLimit(3, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Tags row: adapts cleanly at 734px width without clipping
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    categoryBadge
                    if let stage = row.investmentStage { stageBadge(stage) }
                    ProjectStatusPillMenu(row: row, preview: preview)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        categoryBadge
                        if let stage = row.investmentStage { stageBadge(stage) }
                        Spacer(minLength: 0)
                    }
                    ProjectStatusPillMenu(row: row, preview: preview)
                }
            }

            Divider().opacity(0.55)

            // Footer: Linked count & open todos + quick chat button
            HStack(spacing: 6) {
                Button(action: onOpen) {
                    Text(
                        app.t(
                            "\(links.count) 条关联记忆 · \(openTodoCount) 项待办",
                            "\(links.count) linked · " + (openTodoCount == 1 ? "1 to-do" : "\(openTodoCount) to-dos")
                        )
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                TopicChatButton(row: row, preview: preview)
            }
        }
        .padding(16)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            if isSelected {
                shape.fill(MemoryPalette.project.opacity(0.10))
            } else {
                shape.fill(hovered ? MemoryPalette.soft : MemoryPalette.paper)
            }
        }
        .overlay {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            shape.strokeBorder(
                isSelected
                    ? MemoryPalette.project.opacity(0.72)
                    : hovered ? MemoryPalette.project.opacity(0.42) : MemoryPalette.line,
                lineWidth: isSelected ? 1.25 : 1
            )
            .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
    }

    private var categoryBadge: some View {
        Text(categoryName)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(scheme == .dark ? 0.1 : 0.055))
            )
            .lineLimit(1)
    }

    private func stageBadge(_ stage: InvestmentStage) -> some View {
        Text(stage.label(app.english))
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(stage.color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(stage.color.opacity(0.12))
            )
            .lineLimit(1)
    }
}

// MARK: - Project Status Menu Pill

struct ProjectStatusPillMenu: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore

    let row: MemoryRecord
    let preview: Bool

    private var visibleStates: [Int] {
        [0, 1, 2, 3, 4]
    }

    private var isUnsetAppearance: Bool {
        row.state == 0 && !row.isDormantProject && (row.changeLog?.contains(where: { $0.kind == .statusChanged }) != true)
    }

    var body: some View {
        if preview {
            statusLabel
        } else {
            Menu {
                if row.isDormantProject {
                    Button(app.t("恢复跟进", "Resume tracking")) {
                        store.chooseTopicState(1, for: row)
                    }
                    Divider()
                }
                ForEach(visibleStates, id: \.self) { index in
                    let pair = MemoryCategory.projects.states[index]
                    Button {
                        selectStatus(index)
                    } label: {
                        if !row.isDormantProject && !isUnsetAppearance && row.state == index {
                            Label(app.t(pair.0, pair.1), systemImage: "checkmark")
                        } else {
                            Text(app.t(pair.0, pair.1))
                        }
                    }
                }
            } label: {
                statusLabel
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(app.t("更改项目状态", "Change project status"))
        }
    }

    private func selectStatus(_ index: Int) {
        if index == 0 && isUnsetAppearance {
            guard var current = store.records.first(where: { $0.id == row.id && $0.category == .projects }) else {
                return
            }
            current.state = 0
            current.appendChange(
                MemoryChangeEntry(
                    kind: .statusChanged,
                    actor: .user,
                    summary: app.t("设置项目状态为规划中", "Set project status to Planned"),
                    before: nil,
                    after: app.t("规划中", "Planned")
                )
            )
            _ = store.save(current)
        } else {
            store.chooseTopicState(index, for: row)
        }
    }

    private var statusLabel: some View {
        Group {
            if isUnsetAppearance {
                HStack(spacing: 3) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                    Text(app.t("添加状态", "Add status"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
            } else {
                HStack(spacing: 4) {
                    Circle()
                        .fill(row.topicInk)
                        .frame(width: 5.5, height: 5.5)
                    Text(row.topicStatus(app.english))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(row.topicInk)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(row.topicInk.opacity(0.11), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .lineLimit(1)
    }
}

// MARK: - Sector Knowledge Row (`img-016`)

private struct SectorKnowledgeRow: View {
    @EnvironmentObject private var app: JarvisStore
    let record: MemoryRecord
    let linkedProjects: [MemoryRecord]
    let onOpen: () -> Void
    @State private var hovered = false

    private var formattedTime: String {
        let date = record.effectiveCreatedAt
        let cal = Calendar.current
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.dateFormat = "HH:mm"
        let hm = timeFormatter.string(from: date)
        if cal.isDateInToday(date) {
            return app.t("今天 \(hm)", "Today \(hm)")
        }
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "MM/dd"
        return "\(dayFormatter.string(from: date)) \(hm)"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.green.opacity(0.12))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "doc.text")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.green)
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(record.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !record.readingBody.isEmpty {
                        Text(record.readingBody)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 6) {
                        if let kind = record.resolvedEpistemicKind {
                            Text(kind.label(app.english))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(kind.color)
                            Text("·").foregroundStyle(.tertiary)
                        }

                        if !linkedProjects.isEmpty {
                            let names = linkedProjects.map(\.title).joined(separator: app.t("、", ", "))
                            Text(names)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("·").foregroundStyle(.tertiary)
                        }

                        Text(MemoryStore.sourceDisplayName(record.source, english: app.english))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Text("·").foregroundStyle(.tertiary)

                        Text(formattedTime)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(hovered ? Color.primary.opacity(0.03) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - New Project Category Sheet (`img-013`)

struct NewProjectCategorySheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.dismiss) private var dismiss

    var editing: ProjectCategory?
    var moveCount: Int = 0
    var onCreated: (ProjectCategory) -> Void

    @State private var name = ""
    @State private var keywordsText = ""
    @State private var errorMessage = ""
    @FocusState private var nameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedKeywords: [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        return keywordsText
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var isDuplicateName: Bool {
        guard !trimmedName.isEmpty else { return false }
        let key = trimmedName.lowercased()
        return store.projectCategories.contains {
            $0.id != editing?.id && ($0.name.lowercased() == key || $0.displayName(true).lowercased() == key)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(editing == nil ? app.t("新建项目分类", "New Project Category") : app.t("编辑分类规则", "Edit category rules"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(app.t("关闭", "Close"))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(app.t("分类名称", "Category Name"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(app.t("例如 投研工具", "e.g. Research Tools"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($nameFocused)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(app.t("匹配关键词 · 可选", "Match Keywords · Optional"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField(app.t("用逗号分隔，例如 投研、模板", "Comma-separated, e.g. research, template"), text: $keywordsText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
            }

            Text(
                app.t(
                    "下一次整理会参考关键词和手动归入项目的名称、行业，为未分类项目匹配分类。匹配冲突时保留原样。",
                    "The next organize run will use keywords along with names and sectors of manually assigned projects to classify unclassified projects. Conflicts remain unchanged."
                )
            )
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)

            if isDuplicateName {
                Text(app.t("已存在同名项目分类。", "A category with this name already exists."))
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Spacer(minLength: 4)

            HStack {
                Spacer()
                Button(app.t("取消", "Cancel")) {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    submit()
                } label: {
                    Text(
                        moveCount > 0
                            ? app.t("创建并移入 (\(moveCount))", "Create & Move (\(moveCount))")
                            : (editing == nil ? app.t("创建分类", "Create Category") : app.t("保存规则", "Save rules"))
                    )
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(canSubmit ? Color.primary : Color.primary.opacity(0.25))
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .sheetBounds(width: 440, height: 315)
        .onAppear {
            name = editing?.name ?? ""
            keywordsText = editing?.keywords.joined(separator: ", ") ?? ""
            nameFocused = true
        }
    }

    private var canSubmit: Bool {
        !trimmedName.isEmpty && !isDuplicateName
    }

    private func submit() {
        guard canSubmit else { return }
        if let created = store.createProjectCategory(name: trimmedName, keywords: parsedKeywords, editing: editing) {
            onCreated(created)
            dismiss()
        } else {
            errorMessage = app.t("无法保存分类，请检查名称或文件权限。", "Could not save category. Check name or permissions.")
        }
    }
}

// MARK: - Move Projects To Category Sheet (`img-015`)

struct MoveProjectsToCategorySheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.dismiss) private var dismiss

    let selectedIDs: Set<UUID>
    let allItems: [MemoryRecord]
    let onMoved: (String) -> Void
    let onRequestNewCategory: () -> Void

    @State private var targetCategoryID: String = ProjectCategory.investmentID
    @State private var failed = false

    private var targetCategories: [ProjectCategory] {
        store.projectCategories.filter { $0.id != ProjectCategory.unclassifiedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.t("移至分类", "Move to Category"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(app.t("关闭", "Close"))
            }

            Text(
                app.t(
                    "为已选的 \(selectedIDs.count) 个项目指定分类。",
                    selectedIDs.count == 1
                        ? "Choose a target category for the selected project."
                        : "Choose a target category for the \(selectedIDs.count) selected projects."
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

            Text(app.t("目标分类", "Target Category"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(targetCategories) { category in
                        let isSelected = targetCategoryID == category.id
                        let count = allItems.filter { $0.resolvedProjectCategoryID == category.id }.count
                        Button {
                            targetCategoryID = category.id
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isSelected ? "checkmark" : "folder")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                                    .frame(width: 16)
                                Text(category.displayName(app.english))
                                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                                Spacer()
                                Text(app.t("\(count) 个项目", "\(count)"))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.04))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 160)

            if failed {
                Text(app.t("移动失败，请检查文件权限。", "Could not move projects. Check file permissions."))
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button {
                    onRequestNewCategory()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                        Text(app.t("新建分类", "New Category"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button(app.t("取消", "Cancel")) {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button {
                    if store.assignProjects(selectedIDs, to: targetCategoryID, manual: true) {
                        onMoved(targetCategoryID)
                        dismiss()
                    } else {
                        failed = true
                    }
                } label: {
                    Text(app.t("确认移入", "Confirm Move"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary)
                        )
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty || targetCategories.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .sheetBounds(width: 430, height: 320)
        .onAppear {
            if !targetCategories.contains(where: { $0.id == targetCategoryID }),
               let first = targetCategories.first {
                targetCategoryID = first.id
            }
        }
    }
}
