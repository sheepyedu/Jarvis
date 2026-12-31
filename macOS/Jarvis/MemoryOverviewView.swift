import CryptoKit
import SwiftUI

// Keep each card (including the live chat editor) mounted across the column
// breakpoint. A width proposal can change on every frame of a sidebar slide.
private struct OverviewSecondaryColumn: LayoutValueKey {
    static let defaultValue = false
}

private struct OverviewColumns: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 780, origin: nil, subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = arrange(width: bounds.width, origin: bounds.origin, subviews: subviews)
    }

    private func arrange(width: CGFloat, origin: CGPoint?, subviews: Subviews) -> CGSize {
        let wide = width >= 780
        let secondary = wide ? min(354, max(294, width * 0.38)) : 0
        let primary = wide ? width - secondary - 24 : width
        let gap: CGFloat = wide ? 20 : 18
        var left: CGFloat = 0
        var right: CGFloat = 0
        for view in subviews {
            let trailing = wide && view[OverviewSecondaryColumn.self]
            let proposal = ProposedViewSize(width: trailing ? secondary : primary, height: nil)
            let height = view.sizeThatFits(proposal).height
            if let origin {
                let point = CGPoint(x: origin.x + (trailing ? width - secondary : 0),
                                    y: origin.y + (trailing ? right : left))
                view.place(at: point, anchor: .topLeading, proposal: proposal)
            }
            if trailing { right += height + gap } else { left += height + gap }
        }
        return CGSize(width: width, height: max(0, max(left, right) - gap))
    }
}

/// Main `记忆-总览` dashboard:
/// - Full-width `今日综述` card with inline clickable project links, `待整理的变更` sheet,
///   `整理设置` modal, and `✨ 立即整理` trigger.
/// - Responsive two-column layout (`最近记忆` on left; `记忆统计` + `重点待办` on right).
struct MemoryOverviewView: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @EnvironmentObject private var runtime: DreamRuntime
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let records: [MemoryRecord]
    let preview: Bool
    let onOpenRecord: (MemoryRecord) -> Void
    let onJumpToTodos: () -> Void
    let onJumpToProjects: () -> Void
    let onOpenAllRecent: () -> Void
    var privateOnly: Bool = false
    var onSelectCategory: ((MemoryCategory) -> Void)? = nil
    var onOpenFullStats: (() -> Void)? = nil
    var onOpenWeeklyHistory: (() -> Void)? = nil

    @State private var showPendingChanges = false
    @State private var completingTodos: [String: PriorityTodoItem] = [:]
    @State private var fadingTodos: Set<String> = []
    @State private var showOrganizeSettings = false
    @State private var confirmOrganize = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let daily = runtime.history.dailyDigests?[DreamHistory.stamp(now)]
            let needsHistory = daily.map {
                $0.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ?? true
            let fallback = needsHistory ? DreamDaySummary(history: runtime.history, day: now) : nil
            let index = TopicIndex(records)
            VStack(alignment: .leading, spacing: 18) {
                todayOverviewCard(now: now, dailyDigest: daily, daySummary: fallback)
                OverviewColumns {
                    if !preview && !app.isDemo {
                        MemoryChat().deskMeasure("记忆对话框", .region)
                    }
                    MemoryStatsCard(
                        records: records, preview: preview, now: now,
                        onOpenFullStats: { onOpenFullStats?() },
                        onSelectCategory: { category in
                            if let onSelectCategory {
                                onSelectCategory(category)
                            } else if category == .projects {
                                onJumpToProjects()
                            } else if category == .tasks {
                                onJumpToTodos()
                            } else {
                                app.filterLibrary(category)
                            }
                        }
                    )
                    .layoutValue(key: OverviewSecondaryColumn.self, value: true)
                    priorityTodosCard(now: now, index: index)
                        .layoutValue(key: OverviewSecondaryColumn.self, value: true)
                    recentMemoriesSection(now: now, topicIndex: index)
                }
            }
        }
        .deskAlert(app.t("立即整理记忆？", "Organize memories now?"), isPresented: $confirmOrganize) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("立即整理", "Organize Now")) {
                runtime.triggerImmediateOrganize(app: app, memories: store)
            }
        } message: {
            Text(app.t("仅有本地变更时，按分类规则在本机整理。有新来源事件时，使用模型整理已授权内容。导入资料与撤权后的重整仍需另行确认。",
                       "Local edits alone use on-device rules. New source events use the model with authorized content. Imported files and repairs require separate confirmation."))
        }
        .deskSheet(isPresented: $showOrganizeSettings) {
            OrganizeSettingsSheet()
                .environmentObject(app)
        }
    }

    // MARK: - 1. Today Overview Card (`今日综述`)

    private func todayOverviewCard(now: Date, dailyDigest: DailyMemoryDigest?, daySummary: DreamDaySummary?) -> some View {
        let summaryText = resolvedDigestSummary(dailyDigest: dailyDigest, daySummary: daySummary, now: now)
        let highlighted = dailyDigest?.highlightedProjects ?? []
        let pendingItems = mergedPendingItems()

        return VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                Image(deskIcon: "moon.stars")
                    .deskFont(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(MemoryPalette.project)
                Text(app.t("今日综述", "Today's Overview"))
                    .deskFont(.system(size: 18, weight: .semibold))
                Text(formattedTodayDate(now))
                    .deskFont(.system(size: 12).monospacedDigit())
                    .foregroundStyle(MemoryPalette.muted)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    onOpenWeeklyHistory?()
                } label: {
                    Label(app.t("周报历史", "Weekly Reports"), deskIcon: "calendar")
                        .deskFont(.system(size: 12.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(DeskTextLinkStyle())
                .accessibilityIdentifier("memory.weeklyHistory")
                .tourTarget(.weekly)
            }

            // Digest Body with inline clickable project links
            Text(linkedSummaryText(summaryText, highlighted: highlighted))
                .deskFont(.system(size: 14.5))
                .foregroundStyle(MemoryPalette.ink)
                .tint(MemoryPalette.link)
                .lineSpacing(6)
                .fixedSize(horizontal: false, vertical: true)
                .deskSelectableText()
                .environment(
                    \.openURL,
                    OpenURLAction { url in
                        guard url.scheme == "jarvis-memory",
                              url.host == "project",
                              let id = UUID(uuidString: url.lastPathComponent),
                              let project = records.first(where: { $0.id == id })
                        else { return .systemAction }
                        onOpenRecord(project)
                        return .handled
                    }
                )

            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    pendingStatusPill(count: pendingItems.count)
                    Spacer(minLength: 8)
                    organizeActionCluster(now: now, compact: false)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        pendingStatusPill(count: pendingItems.count)
                        Spacer(minLength: 4)
                    }
                    HStack {
                        Spacer(minLength: 0)
                        organizeActionCluster(now: now, compact: true)
                    }
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .deskCard(16, lightFill: MemoryPalette.soft)
        .deskSheet(isPresented: $showPendingChanges, fitsOwner: true) {
            pendingChangesSheet(items: pendingItems, now: now)
        }
    }

    private func pendingStatusPill(count: Int) -> some View {
        let hasPending = count > 0
        let accent = hasPending ? MemoryPalette.task : MemoryPalette.knowledge

        return Button {
            showPendingChanges = true
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                Text(
                    hasPending
                        ? app.t("待整理 \(count) 项", "\(count) pending")
                        : app.t("已整理完成", "Up to date")
                )
                .deskFont(.system(size: 12.5, weight: .medium))
                .monospacedDigit()
                Image(deskIcon: "chevron.right")
                    .deskFont(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 11)
            .frame(minHeight: DeskActionStyle.iconSide)
        }
        .buttonStyle(DeskTextLinkStyle(tint: accent))
        .background(accent.opacity(0.11), in: DeskActionStyle.iconShape)
        .accessibilityIdentifier("memory.pendingChanges")
    }

    @ViewBuilder private func organizeActionCluster(now: Date, compact: Bool) -> some View {
        if app.isDemo {
            Button(app.t("在本机整理", "Organize locally")) {
                runtime.triggerImmediateOrganize(app: app, memories: store)
            }
            .buttonStyle(.deskPrimary)
            .disabled(store.localWork.isEmpty)
        } else {
            organizeControls(now: now, compact: compact)
        }
    }

    private func organizeControls(now: Date, compact: Bool) -> some View {
        let isRunning = runtime.running != nil
        let nextText = runtime.nextAutoOrganizeText(english: app.english, now: now)

        return HStack(spacing: 10) {
            Text(
                compact
                    ? nextText
                    : app.t("下次自动整理 · ", "Next organize · ") + nextText
            )
            .deskFont(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            ToolGlyph("gearshape", app.t("整理设置", "Organize settings")) {
                showOrganizeSettings = true
            }

            Button {
                confirmOrganize = true
            } label: {
                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView()
                            .controlSize(.small)
                            .foregroundStyle(MemoryPalette.paper)
                    } else {
                        Image(deskIcon: "sparkles")
                            .deskFont(.system(size: 12, weight: .semibold))
                    }
                    Text(
                        isRunning
                            ? app.t("整理中…", "Organizing…")
                            : app.t("立即整理", "Organize Now")
                    )
                    .deskFont(.system(size: 12.5, weight: .semibold))
                }
            }
            .buttonStyle(.deskPrimary)
            .disabled(isRunning || preview)
            .help(
                preview
                    ? app.t("示例模式下无法触发整理", "Organizing is unavailable in preview mode")
                    : app.t("立即执行增量记忆整理", "Run incremental memory organizing now")
            )
        }.deskActionGroup()
    }

    private func pendingChangesSheet(items: [PendingMemoryChange], now: Date) -> some View {
        let lastText = runtime.lastOrganizedText(english: app.english, now: now)
        let review = items.contains { $0.actionKind == .repairNeeded }
        let changes = LazyVStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text(app.t("当前没有待处理的手动变更或待复核来源。", "No pending edits or items waiting for review."))
                    .deskFont(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            }
            ForEach(items) { item in
                pendingChangeRow(item, now: now)
                if item.id != items.last?.id { Divider() }
            }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(items.isEmpty ? app.t("已整理完成", "Up to date") : app.t("待整理的变更", "Pending Changes"))
                    .deskFont(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if !items.isEmpty {
                    Text("\(items.count)").deskFont(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                DeskPanelClose(app.t("关闭", "Close")) { showPendingChanges = false }
            }
            Text(app.t("上次整理 · \(lastText)", "Last organized · \(lastText)"))
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .vertical) {
                if items.count <= 3 {
                    changes.fixedSize(horizontal: false, vertical: true)
                }
                DeskScrollView { changes }
                    .deskSheetScroll(review ? .vertical : .top)
                    .frame(idealHeight: 420, maxHeight: 420)
            }
            if review {
                HStack {
                    Text(app.t("自动整理不会发送待重整的资料。", "Automatic runs skip materials awaiting recheck."))
                        .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button {
                        showPendingChanges = false
                        app.materials.filter = MaterialFilter()
                        app.openMaterials()
                    } label: {
                        Label(app.t("前往资料库核对重整范围", "Review rechecks in Materials"), deskIcon: "folder")
                    }
                    .buttonStyle(.deskPrimary)
                    .fixedSize()
                    .accessibilityIdentifier("memory.reviewRechecks")
                }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
            }
        }
        .padding(DeskSurfaceStyle.titledInsets())
        .frame(minWidth: 0, idealWidth: 620, maxWidth: 620, maxHeight: 570, alignment: .topLeading)
        .accessibilityIdentifier("memory.pendingSheet")
    }

    private func pendingChangeRow(_ item: PendingMemoryChange, now: Date) -> some View {
        let hasDiff = [item.beforeSummary, item.afterSummary, item.sourceRef].contains { $0?.isEmpty == false }
        let targetRecord = item.recordID.flatMap { id in records.first(where: { $0.id == id }) }

        let heading = HStack(spacing: 10) {
            if item.actionKind != .repairNeeded, let category = item.category {
                category.artwork.frame(width: 18, height: 18)
            } else {
                Image(deskIcon: item.actionKind == .repairNeeded ? "exclamationmark.triangle" : "doc.text")
                    .deskFont(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
            }

            Text(item.title)
                .deskFont(.system(size: 13.5, weight: .medium))
                .lineLimit(2)

            Spacer(minLength: 8)

            Text(item.actionKind.label(app.english))
                .deskFont(.system(size: 11.5, weight: .medium))
                .foregroundStyle(item.actionKind.tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    item.actionKind.tint.opacity(scheme == .dark ? 0.16 : 0.10),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )

            Text(formattedShortTimestamp(item.at, now: now))
                .deskFont(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit().fixedSize()
        }

        return VStack(alignment: .leading, spacing: 8) {
            if let targetRecord {
                Button {
                    showPendingChanges = false
                    onOpenRecord(targetRecord)
                } label: {
                    HStack(spacing: 8) {
                        heading
                        Image(deskIcon: "arrow.up.right").deskFont(.callout)
                    }
                }
                .buttonStyle(DeskTextLinkStyle(tint: .primary))
                .help(app.t("打开此记忆", "Open memory"))
                .accessibilityIdentifier("memory.pending.open.\(targetRecord.id.uuidString)")
            } else {
                heading
            }
            if hasDiff {
                Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 6) {
                    pendingField(app.t("变更前", "Before"), item.beforeSummary)
                    pendingField(app.t("变更后", "After"), item.afterSummary)
                    pendingField(app.t("来源", "Source"), item.sourceRef)
                }
                .deskFont(.callout)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .deskCard(10)
                .padding(.leading, 28)
            }
        }
        .padding(.vertical, 10)
    }

    @ViewBuilder private func pendingField(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(title).foregroundStyle(.secondary).fixedSize()
                Text(verbatim: value).fixedSize(horizontal: false, vertical: true).deskSelectableText()
            }
        }
    }

    // MARK: - 2. Recent Memories Section (`最近记忆`)

    static func recentMemories(_ records: [MemoryRecord]) -> [MemoryRecord] {
        Array(
            records.sorted { lhs, rhs in
                if lhs.effectiveCreatedAt != rhs.effectiveCreatedAt {
                    return lhs.effectiveCreatedAt > rhs.effectiveCreatedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .prefix(10)
        )
    }

    private func recentMemoriesSection(now: Date, topicIndex: TopicIndex) -> some View {
        let recent = Self.recentMemories(records)
        let grouped = groupedByDay(recent)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(app.t("最近记忆", "Recent Memories"))
                    .deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                Button(action: onOpenAllRecent) {
                    HStack(spacing: 3) {
                        Text(app.t("查看全部", "View all"))
                        Image(deskIcon: "chevron.right")
                            .deskFont(.system(size: 10.5, weight: .semibold))
                    }
                    .deskFont(.callout)
                }
                .buttonStyle(DeskTextLinkStyle())
            }
            .padding(.horizontal, 2)

            if recent.isEmpty {
                VStack(spacing: 6) {
                    Image(deskIcon: "clock.arrow.circlepath")
                        .deskFont(.system(size: 18))
                        .foregroundStyle(.tertiary)
                    Text(app.t("还没有记录任何记忆", "No memories yet"))
                        .deskFont(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 96)
                .deskCard(14, lightFill: Color.white.opacity(0.65), lightBorder: Color.primary.opacity(0.06))
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(grouped, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(formattedDayHeader(group.day, now: now))
                                .deskFont(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 6)

                            ForEach(Array(group.rows.enumerated()), id: \.element.id) { idx, row in
                                recentTimelineRow(
                                    row: row,
                                    linkedProjects: topicIndex[row].filter { $0.category == .projects },
                                    isLastInGroup: idx == group.rows.count - 1
                                )
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .deskCard(16, lightFill: Color.white)
            }
        }
    }

    private func recentTimelineRow(row: MemoryRecord, linkedProjects: [MemoryRecord], isLastInGroup: Bool) -> some View {
        let dotColor = row.category.memoryTint
        let isPending = !preview && store.isPendingDream(row.id)
        let sourceName = MemoryStore.sourceDisplayName(row.source, english: app.english)
        let projectNames = linkedProjects.map(\.title).joined(separator: app.english ? ", " : "、")

        return Button {
            onOpenRecord(row)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                // Time label
                Text(row.effectiveCreatedAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .deskFont(.memoryNumber(12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .leading)
                    .padding(.top, 2)

                // Vertical timeline dot + connector
                VStack(spacing: 0) {
                    Circle()
                        .fill(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(dotColor, lineWidth: 2.2))
                        .padding(.top, 5)
                    if !isLastInGroup {
                        Rectangle()
                            .fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.09))
                            .frame(width: 1.5)
                            .frame(minHeight: 28, maxHeight: .infinity)
                            .padding(.top, 4)
                    }
                }
                .frame(width: 12)

                // Content
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Text(row.title)
                            .deskFont(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if isPending {
                            pendingInlineTag
                        }
                    }

                    HStack(spacing: 6) {
                        categoryTimelineBadge(row.category)

                        if !sourceName.isEmpty {
                            Text("·").foregroundStyle(.tertiary)
                            Text(sourceName)
                                .deskFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if !projectNames.isEmpty {
                            Text("·").foregroundStyle(.tertiary)
                            Text(projectNames)
                                .deskFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if let epistemic = row.resolvedEpistemicKind {
                            Text("·").foregroundStyle(.tertiary)
                            Text(epistemic.label(app.english))
                                .deskFont(.caption.weight(.medium))
                                .foregroundStyle(epistemicColor(epistemic))
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, isLastInGroup ? 4 : 14)
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
    }

    // MARK: - 3. Priority To-dos Card (`重点待办`)

    private func priorityTodosCard(now: Date, index: TopicIndex) -> some View {
        let items = topPriorityTodos(topicIndex: index)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.t("重点待办", "Priority To-dos"))
                    .deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                Button(action: onJumpToTodos) {
                    HStack(spacing: 3) {
                        Text(app.t("查看全部", "View all"))
                        Image(deskIcon: "chevron.right")
                            .deskFont(.system(size: 10.5, weight: .semibold))
                    }
                    .deskFont(.callout)
                }
                .buttonStyle(DeskTextLinkStyle())
            }

            if items.isEmpty {
                VStack(spacing: 6) {
                    Image(deskIcon: DeskMode.tasks.icon)
                        .deskFont(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text(app.t("暂无未完成待办", "No open tasks"))
                        .deskFont(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 82)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        VStack(spacing: 0) {
                            priorityTodoRow(item, now: now)
                            if item.id != items.last?.id {
                                Divider().opacity(0.55)
                            }
                        }
                        .allowsHitTesting(completingTodos[item.id] == nil)
                        .accessibilityHidden(completingTodos[item.id] != nil)
                        .opacity(fadingTodos.contains(item.id) ? 0 : 1)
                        .transition(reduceMotion ? .identity : .asymmetric(
                            insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.14)),
                            removal: .identity
                        ))
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .deskCard(16, lightFill: Color.white)
    }

    private func priorityTodoRow(_ item: PriorityTodoItem, now: Date) -> some View {
        let priorityTint: Color = {
            switch item.priorityLevel {
            case 2: return .red
            case 1: return Color(red: 0.72, green: 0.50, blue: 0.18)
            default: return .secondary
            }
        }()
        let priorityLabel: String = {
            switch item.priorityLevel {
            case 2: return app.t("高优先级", "High")
            case 1: return app.t("中优先级", "Medium")
            default: return app.t("低优先级", "Low")
            }
        }()

        let checked = completingTodos[item.id] != nil
        return HStack(alignment: .top, spacing: 10) {
            Button {
                finishPriorityTodo(item)
            } label: {
                let box = RoundedRectangle(cornerRadius: 4, style: .continuous)
                ZStack {
                    box.strokeBorder(Color.primary.opacity(0.32), lineWidth: 1.4)
                    box.fill(app.accent).opacity(checked ? 1 : 0)
                    Path { path in
                        path.move(to: CGPoint(x: 3.5, y: 8.2))
                        path.addLine(to: CGPoint(x: 6.7, y: 11.3))
                        path.addLine(to: CGPoint(x: 12.6, y: 4.9))
                    }
                    .trim(from: 0, to: checked ? 1 : 0)
                    .stroke(.white, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18).delay(0.06), value: checked)
                }
                .frame(width: 16, height: 16)
                .padding(.top, 2)
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)
            .disabled(preview)
            .accessibilityLabel(app.t("标记完成", "Mark complete"))
            .accessibilityIdentifier("memory.priority.complete.\(item.id)")

            Button {
                if let record = item.record {
                    onOpenRecord(record)
                } else {
                    if app.isDemo { onJumpToTodos() }
                    else { app.navigate(.todos) }
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .deskFont(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 5) {
                        HStack(spacing: 3) {
                            Image(deskIcon: "flag")
                                .deskFont(.system(size: 10))
                            Text(priorityLabel)
                        }
                        .foregroundStyle(priorityTint)

                        if let due = item.due {
                            Text("·").foregroundStyle(.tertiary)
                            let overdue = due < now && !Calendar.current.isDate(due, inSameDayAs: now)
                            Text(formattedDue(due))
                                .foregroundStyle(overdue ? Color.red : Color.secondary)
                        }

                        if !item.linkedProjectNames.isEmpty {
                            Text("·").foregroundStyle(.tertiary)
                            Text(item.linkedProjectNames.joined(separator: app.english ? ", " : "、"))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .deskFont(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .deskButtonCursors(.plain)
        }
        .padding(.vertical, 11)
    }

    private func finishPriorityTodo(_ item: PriorityTodoItem) {
        // Save immediately, even if the user leaves the page during the check.
        // Only the visible row stays in its old position until it has faded.
        let id = item.id
        guard !preview, completingTodos[id] == nil else { return }
        guard !reduceMotion else {
            _ = completeTodo(item)
            return
        }
        withAnimation(.easeOut(duration: 0.16), completionCriteria: .removed) {
            completingTodos[id] = item
        } completion: {
            guard completingTodos[id] != nil else { return }
            withAnimation(.easeIn(duration: 0.16).delay(0.10)) {
                _ = fadingTodos.insert(id)
            } completion: {
                withAnimation(.smooth(duration: 0.25)) {
                    completingTodos[id] = nil
                    fadingTodos.remove(id)
                }
            }
        }
        // Register the row before the store publishes the updated list.
        if !completeTodo(item) { completingTodos[id] = nil }
    }

    private func completeTodo(_ item: PriorityTodoItem) -> Bool {
        let now = Date()
        if let record = item.record {
            if record.isPrivate {
                guard var live = store.records.first(where: { $0.id == record.id && $0.category == .tasks }) else { return false }
                live.state = 4
                if var reminder = live.privateReminder {
                    reminder.finished = now
                    reminder.resolveProposal(completed: true, at: now)
                    live.privateReminder = reminder
                }
                return store.save(live)
            } else {
                store.chooseTopicState(4, for: record)
                guard store.records.contains(where: { $0.id == record.id && $0.state == 4 }) else { return false }
                let pairedTodoIDs = Set(
                    (app.desk.taskPairs ?? [])
                        .filter { $0.muted != true && $0.task == record.id }
                        .map(\.todo)
                )
                for todo in app.desk.todos where pairedTodoIDs.contains(todo.id) && todo.finished == nil {
                    var completed = todo
                    completed.finished = now
                    _ = app.persist(completed)
                }
                return true
            }
        } else if var todo = item.deskTodo {
            todo.finished = now
            return app.persist(todo)
        }
        return false
    }

    private static func deterministicUUID(seed: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(seed.utf8)))
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // MARK: - Data Assembly Helpers

    private func mergedPendingItems() -> [PendingMemoryChange] {
        guard !preview else { return [] }
        var items = store.pendingChanges
        let existingRefs = Set(items.compactMap(\.sourceRef))
        let stableRepairTime = runtime.lastOrganizedDate ?? runtime.history.lastScan ?? .distantPast
        for ref in runtime.history.repairQueue ?? [] where !existingRefs.contains(ref) {
            items.append(
                PendingMemoryChange(
                    id: Self.deterministicUUID(seed: "repair:\(ref)"),
                    recordID: nil,
                    title: app.t("来源待复核 · \(ref)", "Review source · \(ref)"),
                    category: nil,
                    actionKind: .repairNeeded,
                    at: stableRepairTime,
                    beforeSummary: nil,
                    afterSummary: app.t("请在资料库确认发送后重整。", "Confirm a new pass in Materials to recheck this source."),
                    sourceRef: ref
                )
            )
        }
        return items.sorted { $0.at == $1.at ? $0.id.uuidString < $1.id.uuidString : $0.at > $1.at }
    }

    private func resolvedDigestSummary(dailyDigest: DailyMemoryDigest?, daySummary: DreamDaySummary?, now: Date) -> String {
        if let text = dailyDigest?.summary.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return String(text.prefix(300))
        }
        if let text = daySummary?.digest?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return String(text.prefix(300))
        }
        let recent = records.filter { Calendar.current.isDate(max($0.effectiveCreatedAt, $0.updated), inSameDayAs: now) }
        let label = recent.isEmpty ? app.t("最近记忆 · 本机摘要", "Recent memories · On this Mac")
                                   : app.t("今日记忆 · 本机摘要", "Today · On this Mac")
        return LocalMemorySummary.render(recent.isEmpty ? records : recent, label: label)
            ?? app.t("今天暂无记忆。新建记忆或同步来源后，可在这里查看摘要。", "No memories yet. Add a memory or sync a source to see a summary.")
    }

    private func linkedSummaryText(_ summary: String, highlighted: [String]) -> AttributedString {
        var attributed = AttributedString(summary)
        let projects = records.filter { $0.category == .projects }
        guard !projects.isEmpty, !summary.isEmpty else { return attributed }

        let highlightedSet = Set(highlighted.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let ordered = projects
            .map { (project: $0, title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { $0.title.count >= 2 }
            .sorted { lhs, rhs in
                // Longest-match-first so "星原科技" always wins over "星原".
                if lhs.title.count != rhs.title.count { return lhs.title.count > rhs.title.count }
                let lHi = highlightedSet.contains(lhs.title)
                let rHi = highlightedSet.contains(rhs.title)
                if lHi != rHi { return lHi }
                return lhs.project.id.uuidString < rhs.project.id.uuidString
            }

        var claimed: [Range<String.Index>] = []
        let linkTint = MemoryPalette.link

        func isASCIIAlphaNum(_ ch: Character) -> Bool {
            ch.isASCII && (ch.isLetter || ch.isNumber)
        }

        for entry in ordered {
            let title = entry.title
            let project = entry.project
            let pureASCII = title.unicodeScalars.allSatisfy(\.isASCII)
            var cursor = summary.startIndex
            while cursor < summary.endIndex,
                  let found = summary.range(of: title, options: [], range: cursor..<summary.endIndex)
            {
                cursor = found.upperBound
                if pureASCII {
                    if found.lowerBound > summary.startIndex {
                        let prev = summary[summary.index(before: found.lowerBound)]
                        if isASCIIAlphaNum(prev) { continue }
                    }
                    if found.upperBound < summary.endIndex {
                        let next = summary[found.upperBound]
                        if isASCIIAlphaNum(next) { continue }
                    }
                }
                if claimed.contains(where: { $0.overlaps(found) }) { continue }
                if let attrRange = Range(found, in: attributed),
                   let url = URL(string: "jarvis-memory://project/\(project.id.uuidString)")
                {
                    attributed[attrRange].link = url
                    attributed[attrRange].foregroundColor = linkTint
                    attributed[attrRange].font = .system(size: 13.5, weight: .medium)
                    claimed.append(found)
                }
            }
        }
        return attributed
    }

    private func topPriorityTodos(topicIndex: TopicIndex) -> [PriorityTodoItem] {
        var items: [PriorityTodoItem] = []

        // 1. Active .tasks memory records with state < 4
        let allTasks = records.filter { $0.category == .tasks }
        let allTaskIDs = Set(allTasks.map(\.id))
        let activeTasks = allTasks.filter { $0.state < 4 }

        let native = Dictionary((app.desk.taskPairs ?? []).filter { $0.fromTodo && $0.muted != true }
            .map { ($0.task, $0) }, uniquingKeysWith: { first, _ in first })
        for task in activeTasks {
            let nativeReminder = !preview && !privateOnly && native[task.id]?.ownsMirror(task) == true
                ? app.desk.todos.first { $0.id == native[task.id]?.todo && $0.privateTaskID == nil } : nil
            let projectNames = topicIndex[task]
                .filter { $0.category == .projects }
                .map(\.title)
            let priority = task.importance ?? 1
            items.append(
                PriorityTodoItem(
                    id: "mem-" + task.id.uuidString,
                    title: task.title,
                    priorityLevel: min(2, max(0, priority)),
                    due: task.taskDeadline,
                    updatedAt: task.updated,
                    linkedProjectNames: projectNames,
                    record: nativeReminder == nil ? task : nil,
                    deskTodo: nativeReminder
                )
            )
        }

        // 2. Uncompleted app.desk.todos deduplicated via taskPairs against ALL task records (open & closed)
        if !preview && !privateOnly {
            let storeTaskIDs = Set(store.records.filter { $0.category == .tasks }.map(\.id)).union(allTaskIDs)
            let pairedTodoIDs: Set<UUID> = Set(
                (app.desk.taskPairs ?? [])
                    .filter { $0.muted != true && storeTaskIDs.contains($0.task) }
                    .map(\.todo)
            )
            for todo in app.desk.todos where todo.finished == nil && todo.privateTaskID == nil {
                if pairedTodoIDs.contains(todo.id) || storeTaskIDs.contains(todo.id) { continue }
                items.append(
                    PriorityTodoItem(
                        id: "todo-" + todo.id.uuidString,
                        title: todo.displayAction,
                        priorityLevel: todo.priority ? 2 : 1,
                        due: todo.due,
                        updatedAt: todo.created,
                        linkedProjectNames: [],
                        record: nil,
                        deskTodo: todo
                    )
                )
            }
        }

        for row in completingTodos.values where !items.contains(where: { $0.id == row.id }) {
            items.append(row)
        }
        return Array(
            items.sorted { lhs, rhs in
                if lhs.priorityLevel != rhs.priorityLevel { return lhs.priorityLevel > rhs.priorityLevel }
                let lDue = lhs.due ?? .distantFuture
                let rDue = rhs.due ?? .distantFuture
                if lDue != rDue { return lDue < rDue }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.id < rhs.id
            }
            .prefix(3)
        )
    }

    // MARK: - Badges & Formatting Helpers

    private var pendingInlineTag: some View {
        let tint = MemoryPalette.task
        return Text(app.t("待整理", "Pending"))
            .deskFont(.system(size: 10.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(scheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func categoryTimelineBadge(_ category: MemoryCategory) -> some View {
        let tint = category.memoryTint
        let label = category == .tasks ? app.t("待办任务", "Tasks") : category.name(app.english)
        return HStack(spacing: 4) {
            category.artwork.frame(width: 14, height: 14)
            Text(label)
                .deskFont(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(tint.opacity(scheme == .dark ? 0.18 : 0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func epistemicColor(_ kind: MemoryEpistemicKind) -> Color {
        let base: Color = {
            switch kind {
            case .fact: return Color(red: 0.22, green: 0.48, blue: 0.84)
            case .inference: return Color(red: 0.82, green: 0.52, blue: 0.14)
            case .preference: return Color(red: 0.56, green: 0.38, blue: 0.78)
            case .opinion: return Color(red: 0.14, green: 0.58, blue: 0.56)
            }
        }()
        return scheme == .dark ? base.mix(with: .white, by: 0.22) : base
    }

    private func groupedByDay(_ rows: [MemoryRecord]) -> [(day: Date, rows: [MemoryRecord])] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: rows) { cal.startOfDay(for: $0.effectiveCreatedAt) }
        return grouped.keys.sorted(by: >).map { day in
            (day: day, rows: grouped[day] ?? [])
        }
    }

    private func formattedTodayDate(_ date: Date) -> String {
        if app.english {
            return date.formatted(Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day().locale(app.locale))
        }
        let monthDay = date.formatted(Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN")))
        let weekday = date.formatted(Date.FormatStyle().weekday(.abbreviated).locale(Locale(identifier: "zh_CN")))
        return "\(monthDay) · \(weekday)"
    }

    private func formattedDayHeader(_ day: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(day, inSameDayAs: now) { return app.t("今天", "Today") }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           cal.isDate(day, inSameDayAs: yesterday)
        {
            return app.t("昨天", "Yesterday")
        }
        if app.english {
            return day.formatted(Date.FormatStyle().month(.abbreviated).day().locale(app.locale))
        }
        return day.formatted(Date.FormatStyle().month().day().locale(Locale(identifier: "zh_CN")))
    }

    private func formattedShortTimestamp(_ date: Date, now: Date) -> String {
        if date == .distantPast {
            return app.t("待复核", "Pending")
        }
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) {
            return app.t("今天 ", "Today ") + time
        }
        let monthDay = date.formatted(Date.FormatStyle().month(.twoDigits).day(.twoDigits).locale(app.locale))
        return "\(monthDay) \(time)"
    }

    private func formattedDue(_ date: Date) -> String {
        if app.english {
            return "Due " + date.formatted(Date.FormatStyle().month(.abbreviated).day().locale(app.locale))
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM/dd"
        return "\(f.string(from: date))到期"
    }
}

private struct PriorityTodoItem: Identifiable {
    let id: String
    let title: String
    let priorityLevel: Int
    let due: Date?
    let updatedAt: Date
    let linkedProjectNames: [String]
    let record: MemoryRecord?
    let deskTodo: JournalTodo?
}

// MARK: - Organize Settings Modal (`整理设置`)

private struct OrganizeSettingsSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var runtime: DreamRuntime
    @Environment(\.deskDismiss) private var dismiss

    @Environment(\.colorScheme) private var scheme
    private static let presets = [0, 60, 120, 240, 360, 720, 1440]

    @State private var selectedMinutes: Int = 120
    @State private var saveError = false

    private var options: [Int] {
        var list = Self.presets
        if !list.contains(selectedMinutes) {
            list.append(selectedMinutes)
            list.sort()
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(app.t("整理设置", "Organize Settings"))
                    .deskFont(.system(size: 17, weight: .semibold))
                Spacer()
                DeskPanelClose(app.t("关闭", "Close")) { dismiss() }
            }

            Text(
                app.t(
                    "整理会合并本次变更，并参考你的分类和关联，重新归类未分类项目。项目状态始终由你填写。",
                    "Organizing merges pending edits and reclassifies unclassified projects using your categories and links. Project status is always preserved."
                )
            )
            .deskFont(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 7) {
                Text(app.t("自动整理周期", "Auto-organize interval"))
                    .deskFont(.system(size: 13, weight: .medium))

                DeskMenu(indicator: true) {
                    ForEach(options, id: \.self) { minutes in
                        DeskMenuChoice(intervalOptionLabel(minutes), selected: selectedMinutes == minutes) {
                            selectedMinutes = minutes
                        }
                    }
                } label: {
                    Text(intervalOptionLabel(selectedMinutes))
                }
                .accessibilityLabel(app.t("自动整理周期", "Auto-organize interval"))
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(app.t("上次整理 ·", "Last organized ·"))
                        .foregroundStyle(.secondary)
                    Text(formattedLastOrganized())
                        .foregroundStyle(.primary.opacity(0.86))
                }
                HStack(spacing: 6) {
                    Text(app.t("下次自动整理 ·", "Next auto-organize ·"))
                        .foregroundStyle(.secondary)
                    Text(selectedMinutes == 0 ? app.t("仅手动整理", "Manual only") : runtime.nextAutoOrganizeText(english: app.english))
                        .foregroundStyle(.primary.opacity(0.86))
                }
            }
            .deskFont(.callout)
            .monospacedDigit()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.primary.opacity(scheme == .dark ? 0.06 : 0.04),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )

            Text(
                selectedMinutes == 0
                    ? app.t("自动整理已关闭。仍可手动整理，导入资料须另行确认。", "Automatic organizing is off. Manual runs remain available. Imported files require separate approval.")
                    : app.t(
                    "应用运行时会按周期自动检查并整理新增记忆，设置保存在本机。",
                    "MemoraX Work automatically checks for new memories on this schedule while running. Settings are saved locally."
                )
            )
            .deskFont(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if saveError {
                Text(
                    app.t(
                        "当前正在整理或暂时无法保存设置，请稍后重试。",
                        "Busy organizing or unable to save settings right now. Please try again shortly."
                    )
                )
                .deskFont(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Spacer()
                Button(app.t("取消", "Cancel")) {
                    dismiss()
                }
                .buttonStyle(QuietPill(compact: true))

                Button {
                    if runtime.setInterval(selectedMinutes, app: app) {
                        saveError = false
                        app.flash(app.t("已保存整理周期设置", "Saved auto-organize interval"))
                        dismiss()
                    } else {
                        saveError = true
                    }
                } label: {
                    Text(app.t("保存设置", "Save Settings"))
                }
                .buttonStyle(.deskPrimary)
                .disabled(runtime.running != nil)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }
        .padding(DeskSurfaceStyle.titledInsets())
        .frame(width: 440)
        .frame(minHeight: 356)
        .onAppear {
            selectedMinutes = runtime.history.manualOnly == true ? 0 : runtime.history.minutes
        }
    }

    private func intervalOptionLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return app.t("仅手动整理（关闭自动整理）", "Manual only (turn off auto-organize)")
        case 60: return app.t("每 1 小时", "Every 1 hour")
        case 120: return app.t("每 2 小时（默认）", "Every 2 hours (Default)")
        case 240: return app.t("每 4 小时", "Every 4 hours")
        case 360: return app.t("每 6 小时", "Every 6 hours")
        case 720: return app.t("每 12 小时", "Every 12 hours")
        case 1440: return app.t("每 24 小时", "Every 24 hours")
        default:
            return DreamHistory(intervalMinutes: minutes).intervalLabel(app.english)
        }
    }

    private func formattedLastOrganized() -> String {
        if let date = runtime.lastOrganizedDate {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.string(from: date)
        }
        return runtime.lastOrganizedText(english: app.english)
    }
}

/// Render from the visible cards on every view update. No disk or prompt cache.
enum LocalMemorySummary {
    static func render(_ records: [MemoryRecord], label: String) -> String? {
        let current = records.filter { !$0.isFrozen && $0.source != "[revoked]" }.sorted { $0.updated > $1.updated }
        guard !current.isEmpty else { return nil }
        let lines = current.prefix(3).map { row -> String in
            let title = String(row.title.prefix(32))
            let source = row.category == .projects ? row.displayProjectSummary : row.previewText
            let detail = source.prefix(120).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !detail.isEmpty, detail != row.title else { return title }
            return title + " · " + detail.prefix(62) + (detail.count > 62 ? "…" : "")
        }
        return label + "\n" + lines.joined(separator: "\n")
    }
}
