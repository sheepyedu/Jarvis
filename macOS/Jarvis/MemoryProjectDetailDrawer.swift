import SwiftUI

/// Slide-over / inspector `记忆详情` drawer for projects (PDF img-017) with inline metadata pickers,
/// structured sections (记忆综述/项目背景/产品技术/市场竞争/关注问题 + `+ 建待办`),
/// collapsible `来源与依据` & `变更记录`, grouped `关联记忆` + `+ 添加关联`,
/// `删除记忆`, and `加入对话问 Jarvis`.
struct MemoryProjectDetailDrawer: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var runtime = DreamRuntime.shared

    let initial: MemoryRecord
    let preview: Bool
    var onOpenLinked: ((MemoryRecord) -> Void)? = nil
    var onClose: () -> Void

    @State private var editingRecord: MemoryRecord? = nil
    @State private var quickTodoDraft: ProjectQuickTodoDraft? = nil
    @State private var showingSectorPopover = false
    @State private var showingEvidenceSheet = false
    @State private var showingLinkPicker = false
    @State private var sourcesExpanded = false
    @State private var changesExpanded = false
    @State private var confirmDelete = false

    private var library: [MemoryRecord] {
        preview ? MemoryPreview.records(app.english) : store.records
    }

    private var liveRow: MemoryRecord? {
        library.first(where: { $0.id == initial.id })
    }

    var body: some View {
        Group {
            if let row = liveRow {
                drawerContent(row)
            } else {
                VStack(spacing: 14) {
                    drawerTopBar
                    Spacer()
                    ContentUnavailableView {
                        Label(
                            app.t("这条项目记忆已不存在", "This project memory is no longer available"),
                            deskIcon: "archivebox"
                        )
                    } actions: {
                        Button(app.t("关闭", "Close")) { onClose() }
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if !preview {
                store.recordView(initial.id)
            }
        }
        .onChange(of: initial.id) { _, newID in
            if !preview {
                store.recordView(newID)
            }
            sourcesExpanded = false
            changesExpanded = false
        }
    }

    // MARK: - Top Chrome

    private var drawerTopBar: some View {
        HStack {
            Text(app.t("记忆详情", "Memory Details"))
                .deskFont(.system(size: 16, weight: .semibold))
            Spacer()
            DeskPanelClose(app.t("关闭详情", "Close details")) {
                if showingSectorPopover {
                    showingSectorPopover = false
                } else {
                    onClose()
                }
            }
        }
        .padding(.leading, DeskSurfaceStyle.contentInset)
        .padding([.vertical, .trailing], DeskSurfaceStyle.closeInset)
    }

    // MARK: - Main Drawer Body

    private func drawerContent(_ row: MemoryRecord) -> some View {
        let linked = row.related(in: library)
        let people = linked.filter { $0.category == .people }
        let knowledge = linked.filter { $0.category == .knowledge }
        let tasks = linked.filter { $0.category == .tasks }.sorted(by: TaskOrder.before)
        let others = linked.filter { $0.category == .projects || $0.category == .life }

        return VStack(spacing: 0) {
            drawerTopBar
            Divider()

            DeskScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Header tags + edit button
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(deskIcon: "folder")
                                .deskFont(.system(size: 11.5, weight: .medium))
                            Text(app.t("项目", "Project"))
                                .deskFont(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(MemoryPalette.project)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(MemoryPalette.project.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                        if !preview && store.isPendingDream(row.id) {
                            Text(app.t("待整理", "Pending"))
                                .deskFont(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(MemoryPalette.task)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(MemoryPalette.task.opacity(0.11), in: .rect(cornerRadius: 6))
                        }

                        if preview {
                            MemoryChip(title: app.t("示例", "Sample"), color: .orange)
                        }

                        Spacer()

                        if !preview {
                            Button {
                                editingRecord = row
                            } label: {
                                Label(app.t("编辑", "Edit"), deskIcon: "pencil")
                            }
                            .buttonStyle(QuietPill(compact: true))
                        }
                    }

                    // Title block
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.title)
                            .deskFont(.system(size: 21, weight: .semibold))
                            .lineSpacing(4).foregroundStyle(MemoryPalette.ink)
                            .deskSelectableText()

                        Text(
                            app.t("创建于 ", "Created ")
                                + formatCreatedAt(row.effectiveCreatedAt)
                        )
                        .deskFont(.system(size: 12).monospacedDigit())
                        .foregroundStyle(MemoryPalette.muted)
                    }

                    // Structured metadata grid
                    metadataGrid(row)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MemoryPalette.soft, in: .rect(cornerRadius: 11))

                    // Structured content sections
                    structuredSections(row)

                    Divider().opacity(0.6)

                    // Provenance & Audit collapsible rows
                    VStack(spacing: 0) {
                        sourcesDisclosure(row)
                        Divider().opacity(0.6)
                        changeHistoryDisclosure(row)
                    }

                    Divider().opacity(0.6)

                    // Linked memories grouped section
                    linkedMemoriesSection(
                        row: row,
                        total: linked.count,
                        people: people,
                        knowledge: knowledge,
                        tasks: tasks,
                        others: others
                    )
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }

            Divider()

            // Footer action bar
            HStack {
                if !preview {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Label(app.t("移入归档库", "Archive"), deskIcon: "archivebox")
                    }
                    .buttonStyle(QuietPill(compact: true))
                }

                Spacer()

                let blockedPrivate = row.isPrivate && app.effectiveHomeAccess != .full
                let chatDisabled = preview || blockedPrivate
                Button {
                    guard !chatDisabled else { return }
                    let wasChosen = app.chosen.contains(row.id)
                    app.openTopicChat(row)
                    if !wasChosen && app.chosen.contains(row.id) {
                        store.recordChatAttach(row.id)
                    }
                    onClose()
                } label: {
                    HStack(spacing: 6) {
                        Image(deskIcon: "bubble.left.and.text.bubble.right")
                            .deskFont(.system(size: 13, weight: .medium))
                        Text(app.t("加入对话问 Jarvis", "Ask Jarvis in Chat"))
                            .deskFont(.system(size: 13, weight: .semibold))
                    }
                }
                .buttonStyle(.deskPrimary)
                .disabled(chatDisabled)
                .help(
                    blockedPrivate
                        ? app.t("私密项目需开启完全访问后才能附加到对话", "Enable Full Access to attach private projects to chat")
                        : app.t("带此项目进入对话", "Discuss this project with Jarvis")
                )
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .deskSheet(item: $editingRecord) { record in
            MemoryEditor(initial: record, fixedTopic: true, editingExisting: true) { _ in }
        }
        .deskSheet(item: $quickTodoDraft) { draft in
            ProjectQuickTodoSheet(project: row, draft: draft)
        }
        .deskSheet(isPresented: $showingEvidenceSheet) {
            TimelineEvidence(event: TimelineEvent(memory: row), history: runtime.history)
        }
        .deskSheet(isPresented: $showingLinkPicker) {
            MemoryLinkPickerSheet(source: row)
        }
        .deskAlert(
            app.t("将项目「\(row.title)」移入归档库？", "Archive project “\(row.title)”?"),
            isPresented: $confirmDelete
        ) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("移入归档库", "Archive"), role: .destructive) {
                if store.archive(row, app: app) {
                    app.flash(app.t("已移入归档库", "Moved to Archive"))
                    onClose()
                } else {
                    app.flash(app.t("无法归档此项目，请稍后重试。", "Could not archive this project. Please try again."))
                }
            }
        } message: {
            Text(
                app.t(
                    "关联会保留。可在归档库中恢复或彻底删除。原始资料不受影响。",
                    "Links are kept. Restore or permanently delete it in Archive. Source files are unchanged."
                )
            )
        }
    }

    // MARK: - Metadata Grid

    private func metadataGrid(_ row: MemoryRecord) -> some View {
        let currentCategory =
            store.projectCategories.first(where: { $0.id == row.resolvedProjectCategoryID })
            ?? ProjectCategory.builtIn.last!
        let existingSectors: [String] = {
            var set = Set<String>()
            for rec in store.records {
                if let s = rec.resolvedSector { set.insert(s) }
            }
            for s in (runtime.history.sectorOverviews?.keys ?? [:].keys) { set.insert(s) }
            for s in store.assets.customSectors.keys { set.insert(s) }
            return set.sorted()
        }()

        return Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 11) {
            // 项目分类
            GridRow {
                Text(app.t("项目分类", "Category"))
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 68, alignment: .leading)

                if preview {
                    Text(currentCategory.displayName(app.english))
                        .deskFont(.system(size: 13.5, weight: .medium))
                } else {
                    DeskMenu {
                        ForEach(store.projectCategories) { cat in
                            DeskMenuChoice(cat.displayName(app.english), selected: cat.id == currentCategory.id) {
                                var updated = row
                                updated.selectProjectCategory(cat.id, manual: true)
                                store.save(updated)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(currentCategory.displayName(app.english))
                                .deskFont(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Image(deskIcon: "chevron.up.chevron.down")
                                .deskFont(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .fixedSize()
                }
            }

            // 行业赛道
            GridRow {
                Text(app.t("行业赛道", "Sector"))
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)

                if preview {
                    Text(row.resolvedSector ?? app.t("未设置", "Unset"))
                        .deskFont(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(row.resolvedSector == nil ? .secondary : .primary)
                } else {
                    Button {
                        showingSectorPopover = true
                    } label: {
                        HStack(spacing: 4) {
                            if let sector = row.resolvedSector {
                                Text(sector)
                                    .deskFont(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(.primary)
                            } else {
                                Image(deskIcon: "plus")
                                    .deskFont(.system(size: 11, weight: .medium))
                                Text(app.t("设置行业赛道", "Set sector"))
                                    .deskFont(.system(size: 13, weight: .medium))
                            }
                        }
                        .foregroundStyle(row.resolvedSector == nil ? .blue : .primary)
                    }
                    .buttonStyle(DeskActionStyle())
                    .deskPopover(isPresented: $showingSectorPopover, arrowEdge: .bottom) {
                        SectorEditPopover(
                            initialSector: row.resolvedSector ?? "",
                            suggestions: existingSectors
                        ) { newSector in
                            var updated = row
                            updated.selectSector(newSector, manual: true)
                            store.save(updated)
                            showingSectorPopover = false
                        }
                    }
                }
            }

            // 项目状态
            GridRow {
                Text(app.t("项目状态", "Status"))
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)

                ProjectStatusPillMenu(row: row, preview: preview)
            }

            // 投资阶段
            GridRow {
                Text(app.t("投资阶段", "Stage"))
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)

                if preview {
                    if let stage = row.investmentStage {
                        stagePill(stage)
                    } else {
                        Text(app.t("未设置", "Unset"))
                            .deskFont(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    DeskMenu {
                        ForEach(InvestmentStage.allCases) { stage in
                            DeskMenuChoice(stage.label(app.english), selected: row.investmentStage == stage) {
                                var updated = row
                                updated.investmentStage = stage
                                store.save(updated)
                            }
                        }
                        if row.investmentStage != nil {
                            DeskMenuSeparator()
                            DeskMenuAction(app.t("清除阶段", "Clear stage")) {
                                var updated = row
                                updated.investmentStage = nil
                                store.save(updated)
                            }
                        }
                    } label: {
                        if let stage = row.investmentStage {
                            stagePill(stage)
                        } else {
                            HStack(spacing: 3) {
                                Image(deskIcon: "plus")
                                    .deskFont(.system(size: 10.5, weight: .medium))
                                Text(app.t("设置阶段", "Set stage"))
                                    .deskFont(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(
                                row.resolvedProjectCategoryID == ProjectCategory.investmentID
                                    ? Color.blue
                                    : Color.secondary
                            )
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func stagePill(_ stage: InvestmentStage) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(stage.color)
                .frame(width: 6, height: 6)
            Text(stage.label(app.english))
                .deskFont(.system(size: 12.5, weight: .medium))
                .foregroundStyle(stage.color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(stage.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: - Structured Content Sections

    @ViewBuilder
    private func structuredSections(_ row: MemoryRecord) -> some View {
        let profile = row.projectProfile
        let hasProfile = profile != nil && profile?.isEmpty == false

        let summaryText = trimmed(profile?.summary) ?? (hasProfile ? nil : trimmed(row.readingBody))
        let backgroundText = trimmed(profile?.background)
        let productTechText = trimmed(profile?.productTech)
        let marketText = trimmed(profile?.marketCompetition)
        let questions = (profile?.keyQuestions ?? []).filter {
            !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        VStack(alignment: .leading, spacing: 18) {
            if let summaryText {
                sectionBlock(title: app.t("记忆综述", "Summary")) {
                    Text(summaryText)
                        .deskFont(.system(size: 14))
                        .foregroundStyle(MemoryPalette.ink.opacity(0.85))
                        .lineSpacing(5.5)
                        .deskSelectableText()
                }
            }

            if let backgroundText {
                sectionBlock(
                    title: app.t("项目背景", "Background"),
                    trailingActionTitle: preview ? nil : app.t("建待办", "Add To-do"),
                    onTrailingAction: {
                        quickTodoDraft = ProjectQuickTodoDraft(
                            title: app.t("跟进 \(row.title)：", "Follow up on \(row.title): ")
                                + String(backgroundText.prefix(60)),
                            notes: backgroundText,
                            questionID: nil
                        )
                    }
                ) {
                    Text(backgroundText)
                        .deskFont(.system(size: 14))
                        .foregroundStyle(MemoryPalette.ink.opacity(0.85))
                        .lineSpacing(5.5)
                        .deskSelectableText()
                }
            }

            if let productTechText {
                sectionBlock(title: app.t("产品技术", "Product & Tech")) {
                    Text(productTechText)
                        .deskFont(.system(size: 14))
                        .foregroundStyle(MemoryPalette.ink.opacity(0.85))
                        .lineSpacing(5.5)
                        .deskSelectableText()
                }
            }

            if let marketText {
                sectionBlock(title: app.t("市场竞争", "Market & Competition")) {
                    Text(marketText)
                        .deskFont(.system(size: 14))
                        .foregroundStyle(MemoryPalette.ink.opacity(0.85))
                        .lineSpacing(5.5)
                        .deskSelectableText()
                }
            }

            if !questions.isEmpty {
                sectionBlock(
                    title: app.t("关注问题", "Key Questions"),
                    trailingActionTitle: preview ? nil : app.t("建待办", "Add To-do"),
                    onTrailingAction: {
                        let firstOpen = questions.first { $0.linkedTodoID == nil } ?? questions.first
                        let promptTitle = firstOpen?.suggestedAction ?? firstOpen?.question ?? row.title
                        quickTodoDraft = ProjectQuickTodoDraft(
                            title: promptTitle,
                            notes: firstOpen?.question ?? "",
                            questionID: firstOpen?.id
                        )
                    }
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(questions) { item in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.question)
                                        .deskFont(.system(size: 13.5))
                                        .foregroundStyle(.primary.opacity(0.88))
                                        .lineSpacing(3.5)
                                        .deskSelectableText()
                                    if let action = trimmed(item.suggestedAction) {
                                        Text(action)
                                            .deskFont(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if let todoID = item.linkedTodoID,
                                   let linkedTask = resolvedLinkedTask(for: todoID) {
                                    Button {
                                        onOpenLinked?(linkedTask)
                                    } label: {
                                        Label(app.t("已建待办", "To-do added"), deskIcon: "checkmark.circle.fill")
                                            .deskFont(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(.green)
                                    }
                                    .buttonStyle(DeskActionStyle())
                                } else if !preview {
                                    Button {
                                        quickTodoDraft = ProjectQuickTodoDraft(
                                            title: item.suggestedAction ?? item.question,
                                            notes: item.question,
                                            questionID: item.id
                                        )
                                    } label: {
                                        HStack(spacing: 2) {
                                            Image(deskIcon: "plus")
                                                .deskFont(.system(size: 10, weight: .medium))
                                            Text(app.t("待办", "To-do"))
                                                .deskFont(.system(size: 11.5, weight: .medium))
                                        }
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                                    }
                                    .buttonStyle(DeskActionStyle())
                                    .help(app.t("将此问题转为待办", "Create a to-do for this question"))
                                }
                            }
                        }
                    }
                }
            }

            // Show extra manual notes if a profile exists and body has additional non-duplicate detail
            if hasProfile,
               let bodyText = trimmed(row.readingBody),
               bodyText != summaryText,
               bodyText != backgroundText {
                sectionBlock(title: app.t("补充笔记", "Additional Notes")) {
                    WorkReply(source: bodyText, english: app.english).equatable().id(bodyText)
                }
            }
        }
    }

    private func sectionBlock<Content: View>(
        title: String,
        trailingActionTitle: String? = nil,
        onTrailingAction: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                    .deskFont(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if let actionTitle = trailingActionTitle, let action = onTrailingAction {
                    Button(action: action) {
                        HStack(spacing: 3) {
                            Image(deskIcon: "plus")
                                .deskFont(.system(size: 10.5, weight: .medium))
                            Text(actionTitle)
                                .deskFont(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(DeskActionStyle())
                }
            }
            content()
        }
    }

    // MARK: - Provenance & Audit Disclosures

    private func sourcesDisclosure(_ row: MemoryRecord) -> some View {
        let quotes = row.evidenceQuotes ?? []
        let summaryLabel: String = {
            if !quotes.isEmpty {
                let firstSrc = MemoryStore.sourceDisplayName(quotes[0].source, english: app.english)
                return quotes.count == 1
                    ? firstSrc
                    : app.t("\(firstSrc) 等 \(quotes.count) 条", "\(firstSrc) +\(quotes.count - 1)")
            }
            if !row.source.isEmpty {
                return MemoryStore.sourceDisplayName(row.source, english: app.english)
            }
            return app.t("手动记录", "Manual")
        }()

        return DisclosureGroup(isExpanded: $sourcesExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                if quotes.isEmpty {
                    Text(
                        row.source.isEmpty
                            ? app.t("手动记录，暂无原文引用。", "Manual entry with no verbatim quotes yet.")
                            : row.readingSource(app.english)
                    )
                    .deskFont(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .deskSelectableText()
                } else {
                    ForEach(quotes) { quote in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(MemoryStore.sourceDisplayName(quote.source, english: app.english))
                                    .deskFont(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.1), in: Capsule())

                                Text(quote.title)
                                    .deskFont(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if let loc = trimmed(quote.location) {
                                    Text("· " + loc)
                                        .deskFont(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Text(quote.quote)
                                .deskFont(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .lineSpacing(3)
                                .deskSelectableText()
                                .padding(.leading, 8)
                                .overlay(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(Color.primary.opacity(0.15))
                                        .frame(width: 2.5)
                                }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(MemoryPalette.soft)
                        )
                    }
                }

                if !row.evidenceIDs.isEmpty {
                    Button {
                        showingEvidenceSheet = true
                    } label: {
                        Label(
                            app.t("查看原始事件记录", "View original source records"),
                            deskIcon: "doc.text.magnifyingglass"
                        )
                        .deskFont(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(DeskActionStyle())
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 10)
        } label: {
            HStack(spacing: 8) {
                Image(deskIcon: "quote.opening")
                    .deskFont(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(app.t("来源与依据", "Sources & Evidence"))
                    .deskFont(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(summaryLabel)
                    .deskFont(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
    }

    private func changeHistoryDisclosure(_ row: MemoryRecord) -> some View {
        let entries = (row.changeLog ?? []).sorted { $0.at > $1.at }
        return DisclosureGroup(isExpanded: $changesExpanded) {
            VStack(alignment: .leading, spacing: 9) {
                if entries.isEmpty {
                    Text(app.t("暂无变更记录。", "No change history yet."))
                        .deskFont(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(entry.kind.label(app.english))
                                    .deskFont(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.07), in: Capsule())

                                Text(entry.actor.label(app.english))
                                    .deskFont(.system(size: 11, weight: .medium))
                                    .foregroundStyle(entry.actor == .user ? .blue : .purple)

                                Spacer()

                                Text(entry.at, format: .dateTime.month().day().hour().minute())
                                    .deskFont(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }

                            Text(entry.summary)
                                .deskFont(.system(size: 12.5))
                                .foregroundStyle(.secondary)

                            if entry.before != nil || entry.after != nil {
                                HStack(spacing: 4) {
                                    if let before = trimmed(entry.before) {
                                        Text(before)
                                            .strikethrough()
                                            .foregroundStyle(.tertiary)
                                    }
                                    if entry.before != nil && entry.after != nil {
                                        Image(deskIcon: "arrow.right")
                                            .deskFont(.system(size: 9))
                                            .foregroundStyle(.tertiary)
                                    }
                                    if let after = trimmed(entry.after) {
                                        Text(after)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .deskFont(.system(size: 11.5))
                                .lineLimit(2)
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(scheme == .dark ? 0.045 : 0.025))
                        )
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 10)
        } label: {
            HStack(spacing: 8) {
                Image(deskIcon: "clock.arrow.circlepath")
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(app.t("变更记录", "Change History"))
                    .deskFont(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(app.t("\(entries.count) 次", "\(entries.count)"))
                    .deskFont(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
    }

    // MARK: - Linked Memories Grouped Section

    private func linkedMemoriesSection(
        row: MemoryRecord,
        total: Int,
        people: [MemoryRecord],
        knowledge: [MemoryRecord],
        tasks: [MemoryRecord],
        others: [MemoryRecord]
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                HStack(spacing: 6) {
                    Text(app.t("关联记忆", "Linked Memories"))
                        .deskFont(.system(size: 14.5, weight: .semibold))
                    Text("\(total)")
                        .deskFont(.system(size: 13).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !preview {
                    Button {
                        showingLinkPicker = true
                    } label: {
                        Label(app.t("添加关联", "Add Link"), deskIcon: "plus")
                    }
                    .buttonStyle(QuietPill(compact: true))
                }
            }

            if total == 0 {
                Text(app.t("暂无关联记忆。", "No linked memories yet."))
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                if !people.isEmpty {
                    linkedGroup(title: app.t("人物关系", "People")) {
                        ForEach(people) { person in
                            linkedPersonRow(project: row, person: person)
                        }
                    }
                }

                if !knowledge.isEmpty {
                    linkedGroup(title: app.t("相关知识", "Related Knowledge")) {
                        ForEach(knowledge) { item in
                            linkedKnowledgeRow(project: row, item: item)
                        }
                    }
                }

                if !tasks.isEmpty {
                    linkedGroup(title: app.t("相关待办", "Related To-dos")) {
                        ForEach(tasks) { task in
                            linkedTaskRow(project: row, task: task)
                        }
                    }
                }

                if !others.isEmpty {
                    linkedGroup(title: app.t("其他关联", "Other Linked")) {
                        ForEach(others) { other in
                            linkedOtherRow(project: row, other: other)
                        }
                    }
                }
            }
        }
    }

    private func linkedGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .deskFont(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                content()
            }
        }
    }

    private func linkedPersonRow(project: MemoryRecord, person: MemoryRecord) -> some View {
        HStack(spacing: 10) {
            Button {
                onOpenLinked?(person)
            } label: {
                HStack(spacing: 10) {
                    MemoryAvatar(row: person, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.title)
                            .deskFont(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        let role = [person.topicField(1), person.topicField(0)]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                        if !role.isEmpty {
                            Text(role)
                                .deskFont(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)

            unlinkButton(project: project, target: person)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MemoryPalette.soft)
        )
    }

    private func linkedKnowledgeRow(project: MemoryRecord, item: MemoryRecord) -> some View {
        HStack(spacing: 10) {
            Button {
                onOpenLinked?(item)
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.green.opacity(0.12))
                        .frame(width: 30, height: 30)
                        .overlay {
                            Image(deskIcon: "doc.text")
                                .deskFont(.system(size: 13, weight: .medium))
                                .foregroundStyle(.green)
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .deskFont(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            if let kind = item.resolvedEpistemicKind {
                                Text(kind.label(app.english))
                                    .deskFont(.system(size: 11, weight: .medium))
                                    .foregroundStyle(kind.color)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(kind.color.opacity(0.11), in: Capsule())
                            }
                            Text(MemoryStore.sourceDisplayName(item.source, english: app.english))
                                .deskFont(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)

            unlinkButton(project: project, target: item)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MemoryPalette.soft)
        )
    }

    private func linkedTaskRow(project: MemoryRecord, task: MemoryRecord) -> some View {
        let closed = task.state >= 4
        return HStack(spacing: 9) {
            Button {
                guard !preview else { return }
                store.chooseTopicState(closed ? 1 : 4, for: task)
            } label: {
                Image(deskIcon: closed ? "checkmark.circle.fill" : "circle")
                    .deskFont(.system(size: 16))
                    .foregroundStyle(closed ? .green : .secondary)
            }
            .deskButtonCursors(.plain)
            .disabled(preview)

            Button {
                onOpenLinked?(task)
            } label: {
                HStack(spacing: 6) {
                    Text(task.title)
                        .deskFont(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(closed ? .secondary : .primary)
                        .strikethrough(closed)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(task.topicStatus(app.english))
                        .deskFont(.system(size: 11, weight: .medium))
                        .foregroundStyle(task.topicInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(task.topicInk.opacity(0.11), in: Capsule())
                }
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)

            unlinkButton(project: project, target: task)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MemoryPalette.soft)
        )
    }

    private func linkedOtherRow(project: MemoryRecord, other: MemoryRecord) -> some View {
        HStack(spacing: 10) {
            Button {
                onOpenLinked?(other)
            } label: {
                HStack(spacing: 10) {
                    MemoryAvatar(row: other, size: 28)
                    Text(other.title)
                        .deskFont(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)

            unlinkButton(project: project, target: other)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(MemoryPalette.soft)
        )
    }

    @ViewBuilder
    private func unlinkButton(project: MemoryRecord, target: MemoryRecord) -> some View {
        if !preview {
            Button {
                if !store.removeLink(between: project.id, and: target.id) {
                    app.flash(app.t("无法解除关联，请稍后重试。", "Could not remove link. Please try again."))
                }
            } label: {
                Image(deskIcon: "xmark")
                    .deskFont(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(DeskActionStyle(subdued: true))
            .help(app.t("解除关联", "Unlink"))
            .accessibilityLabel(app.t("解除与 \(target.title) 的关联", "Unlink \(target.title)"))
        }
    }

    // MARK: - Helpers

    private func resolvedLinkedTask(for linkedID: UUID) -> MemoryRecord? {
        if let direct = library.first(where: { $0.id == linkedID }) {
            return direct
        }
        if let pairedTaskID = app.desk.taskPairs?.first(where: { $0.todo == linkedID && $0.muted != true })?.task {
            return library.first(where: { $0.id == pairedTaskID })
        }
        return nil
    }

    private func trimmed(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private func formatCreatedAt(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}

// MARK: - Inline Sector Edit Popover

private struct SectorEditPopover: View {
    @EnvironmentObject private var app: JarvisStore
    let initialSector: String
    let suggestions: [String]
    let onSave: (String?) -> Void

    @State private var text: String
    @FocusState private var focused: Bool

    init(initialSector: String, suggestions: [String], onSave: @escaping (String?) -> Void) {
        self.initialSector = initialSector
        self.suggestions = suggestions
        self.onSave = onSave
        _text = State(initialValue: initialSector)
    }

    private var cleaned: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isBroad: Bool {
        !cleaned.isEmpty && DreamV4Guards.isBroadUmbrellaSector(cleaned)
    }

    private var matchingSuggestions: [String] {
        if cleaned.isEmpty { return Array(suggestions.prefix(8)) }
        return suggestions.filter { $0.localizedCaseInsensitiveContains(cleaned) && $0 != cleaned }.prefix(6).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(app.t("设置行业赛道", "Set Industry Sector"))
                .deskFont(.system(size: 13.5, weight: .semibold))

            TextField(app.t("例如 工业机器人、企业 AI 应用", "e.g. Industrial Robotics, Enterprise AI Apps"), text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    if !isBroad { onSave(cleaned.isEmpty ? nil : cleaned) }
                }

            if isBroad {
                Text(
                    app.t(
                        "请填写更细分的行业赛道，避免 AI、科技、消费、医疗等宽泛大类。",
                        "Use a specific sub-sector instead of broad categories like AI, Tech, Consumer, or Healthcare."
                    )
                )
                .deskFont(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !matchingSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.t("已有细分赛道", "Existing Sectors"))
                        .deskFont(.caption)
                        .foregroundStyle(.secondary)
                    DeskScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(matchingSuggestions, id: \.self) { suggestion in
                                Button(suggestion) {
                                    text = suggestion
                                }
                                .buttonStyle(QuietPill(compact: true))
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            HStack {
                if !initialSector.isEmpty {
                    Button(app.t("清除", "Clear")) {
                        onSave(nil)
                    }
                    .buttonStyle(DeskActionStyle())
                    .deskFont(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(app.t("保存", "Save")) {
                    onSave(cleaned.isEmpty ? nil : cleaned)
                }
                .buttonStyle(.deskPrimary)
                .controlSize(.small)
                .disabled(isBroad)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { focused = true }
    }
}

// MARK: - Quick Todo Creation Sheet (`+ 建待办`)

private struct ProjectQuickTodoDraft: Identifiable {
    let id = UUID()
    let title: String
    let notes: String
    let questionID: String?
}

private struct ProjectQuickTodoSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.deskDismiss) private var dismiss

    let project: MemoryRecord
    let draft: ProjectQuickTodoDraft

    @State private var title: String
    @State private var notes: String
    @State private var dueEnabled = false
    @State private var dueDate = Date().addingTimeInterval(24 * 3600)
    @State private var important = false
    @State private var failed = false
    @FocusState private var titleFocused: Bool

    init(project: MemoryRecord, draft: ProjectQuickTodoDraft) {
        self.project = project
        self.draft = draft
        _title = State(initialValue: draft.title)
        _notes = State(initialValue: draft.notes)
    }

    private var cleanedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.t("新建项目待办", "New Project To-do"))
                    .deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                DeskPanelClose(app.t("关闭", "Close")) { dismiss() }
            }

            HStack(spacing: 6) {
                Image(deskIcon: "folder.fill")
                    .deskFont(.caption)
                    .foregroundStyle(.blue)
                Text(app.t("关联项目：\(project.title)", "Linked project: \(project.title)"))
                    .deskFont(.caption)
                    .foregroundStyle(.secondary)
            }

            TextField(app.t("待办事项内容", "What needs to be done?"), text: $title, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
                .focused($titleFocused)

            HStack(spacing: 14) {
                Toggle(app.t("设置截止时间", "Set deadline"), isOn: $dueEnabled)
                if dueEnabled {
                    DatePicker(app.t("截止时间", "Due"), selection: $dueDate)
                        .labelsHidden()
                }
                Spacer()
                Toggle(app.t("重要", "Important"), isOn: $important)
            }

            if failed {
                Text(app.t("无法创建待办，请检查权限。", "Could not create to-do. Check file permissions."))
                    .deskFont(.caption)
                    .foregroundStyle(.red)
            }

            Spacer(minLength: 4)

            HStack {
                Spacer()
                Button(app.t("取消", "Cancel")) {
                    dismiss()
                }
                .buttonStyle(QuietPill(compact: true))
                .controlSize(.large)

                Button(app.t("创建待办", "Create To-do")) {
                    createTodo()
                }
                .buttonStyle(.deskPrimary)
                .controlSize(.large)
                .disabled(cleanedTitle.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DeskSurfaceStyle.contentInset)
        .sheetBounds(width: 440, height: 275)
        .onAppear { titleFocused = true }
    }

    private func createTodo() {
        guard !cleanedTitle.isEmpty else { return }
        let due: Date? = dueEnabled ? dueDate : nil
        let taskRecord = MemoryRecord(
            title: cleanedTitle,
            body: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            category: .tasks,
            source: project.title,
            isPrivate: project.isPrivate,
            state: 1,
            links: [project.id],
            importance: important ? 2 : 1,
            taskDomain: "work",
            deadline: due
        )
        guard store.save(taskRecord, assigning: .project(project.id)) else {
            failed = true
            return
        }

        let linkedID: UUID
        if !project.isPrivate {
            var todo = JournalTodo(
                text: cleanedTitle,
                due: due,
                priority: important,
                taskDomain: "work"
            )
            todo.proofs = [
                TodoProof(
                    id: TodoDiscovery.hash(todo.id.uuidString),
                    appID: "manual",
                    date: todo.created,
                    summary: String(todo.text.prefix(180)),
                    excerpt: "",
                    mine: true
                )
            ]
            let savedTask = store.records.first(where: { $0.id == taskRecord.id }) ?? taskRecord
            let pair = TaskPair(savedTask, todo: todo.id, fromTodo: true)
            var nextDesk = app.desk
            nextDesk.todos.insert(todo, at: 0)
            var pairs = nextDesk.taskPairs ?? []
            pairs.removeAll { $0.task == savedTask.id || $0.todo == todo.id }
            pairs.append(pair)
            nextDesk.taskPairs = pairs
            app.desk = nextDesk
            linkedID = todo.id
        } else {
            linkedID = taskRecord.id
        }

        if let qid = draft.questionID,
           var liveProject = store.records.first(where: { $0.id == project.id }),
           var profile = liveProject.projectProfile,
           var questions = profile.keyQuestions,
           let idx = questions.firstIndex(where: { $0.id == qid }) {
            questions[idx].linkedTodoID = linkedID
            profile.keyQuestions = questions
            liveProject.projectProfile = profile
            _ = store.save(liveProject)
        }

        dismiss()
    }
}

// MARK: - Searchable Link Memory Picker Sheet (Shared by Project Drawer & MemoryDetail)

struct MemoryLinkPickerSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @Environment(\.deskDismiss) private var dismiss

    let source: MemoryRecord
    @State private var linkedDraft: MemoryRecord?

    @State private var query = ""

    private var currentLinkedIDs: Set<UUID> {
        let live = store.records.first(where: { $0.id == source.id }) ?? source
        return Set(live.related(in: store.records).map(\.id))
    }

    private var unlinkedCandidates: [MemoryRecord] {
        let linked = currentLinkedIDs
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.records.filter { candidate in
            candidate.id != source.id
                && !linked.contains(candidate.id)
                && (needle.isEmpty || candidate.searchText(app.english).localizedCaseInsensitiveContains(needle))
        }
    }

    private let categoryOrder: [MemoryCategory] = [.people, .knowledge, .tasks, .projects, .life]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.t("添加关联记忆", "Link a memory"))
                    .deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                DeskMenu(indicator: true) {
                    ForEach(categoryOrder) { type in
                        DeskMenuAction {
                            linkedDraft = TopicActions.draft(type, linkedTo: source)
                        } label: {
                            Label(type.name(app.english), deskIcon: type.icon)
                        }
                    }
                } label: {
                    Label(app.t("新建并关联", "Create and link"), deskIcon: "plus")
                }
                .fixedSize()
                DeskPanelClose(app.t("关闭", "Close")) { dismiss() }
            }

            MemorySearch(text: $query, hint: app.t("按标题或内容搜索记忆", "Search memories by title or content"), focusOnAppear: true)

            if unlinkedCandidates.isEmpty {
                Spacer()
                ContentUnavailableView(
                    app.t("没有可关联的记忆", "No available memories to link"),
                    deskIcon: "link"
                )
                Spacer()
            } else {
                DeskScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(categoryOrder) { cat in
                            let group = unlinkedCandidates.filter { $0.category == cat }
                            if !group.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 5) {
                                        Image(deskIcon: cat.icon)
                                            .deskFont(.caption)
                                            .foregroundStyle(cat.color)
                                        Text(cat.name(app.english))
                                            .deskFont(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    ForEach(group) { candidate in
                                        Button {
                                            if !store.addLink(between: source.id, and: candidate.id) {
                                                app.flash(app.t("无法添加关联，请稍后重试。", "Could not add link. Please try again."))
                                            }
                                        } label: {
                                            HStack(spacing: 10) {
                                                MemoryAvatar(row: candidate, size: 28)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    HStack(spacing: 4) {
                                                        Text(candidate.title)
                                                            .deskFont(.system(size: 13.5, weight: .medium))
                                                            .foregroundStyle(.primary)
                                                            .lineLimit(1)
                                                        if candidate.isPrivate {
                                                            Image(deskIcon: "lock.fill")
                                                                .deskFont(.system(size: 10))
                                                                .foregroundStyle(.secondary)
                                                        }
                                                    }
                                                    if !candidate.previewText.isEmpty {
                                                        Text(candidate.previewText)
                                                            .deskFont(.system(size: 11.5))
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                Spacer()
                                                Image(deskIcon: "plus.circle")
                                                    .foregroundStyle(app.accent)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .background(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .fill(Color.primary.opacity(0.035))
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .deskButtonCursors(.plain)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(DeskSurfaceStyle.contentInset)
        .sheetBounds(width: 460, height: 470)
        .deskSheet(item: $linkedDraft) { record in
            MemoryEditor(initial: record, fixedTopic: true) { _ in
                app.flash(app.t("已新建并关联", "Created and linked"))
            }
        }
    }
}
