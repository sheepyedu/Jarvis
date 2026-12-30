import CryptoKit
import SwiftUI

/// Main `记忆-总览` dashboard:
/// - Full-width `今日综述` card with inline clickable project links, collapsible `待整理的变更` drawer,
///   `整理设置` modal, and `✨ 立即整理` trigger.
/// - Responsive two-column layout (`关键事件` + `最近记忆` on left; `记忆统计` + `重点待办` on right).
struct MemoryOverviewView: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @ObservedObject private var runtime = DreamRuntime.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce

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

    @State private var wideLayout = true
    @State private var showPendingDrawer = false
    @State private var expandedPendingIDs: Set<UUID> = []
    @State private var showOrganizeSettings = false
    @State private var manualOrganizeTriggered = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 18) {
                todayOverviewCard(now: now)

                if wideLayout {
                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 20) {
                            if !preview {
                                MemoryChat()
                            }
                            keyEventsSection(now: now)
                            recentMemoriesSection(now: now)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        VStack(alignment: .leading, spacing: 16) {
                            MemoryStatsCard(
                                records: records,
                                preview: preview,
                                now: now,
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
                            priorityTodosCard(now: now)
                        }
                        .frame(width: 292)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        if !preview {
                            MemoryChat()
                        }
                        keyEventsSection(now: now)
                        MemoryStatsCard(
                            records: records,
                            preview: preview,
                            now: now,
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
                        priorityTodosCard(now: now)
                        recentMemoriesSection(now: now)
                    }
                }
            }
            .padding(.bottom, 12)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 780 } action: { wideLayout = $0 }
        .onChange(of: runtime.running) { oldValue, newValue in
            if oldValue != nil, newValue == nil, manualOrganizeTriggered {
                manualOrganizeTriggered = false
                if runtime.issue == nil {
                    app.flash(app.t("记忆整理已完成", "Memory organizing completed"))
                }
            }
        }
        .sheet(isPresented: $showOrganizeSettings) {
            OrganizeSettingsSheet()
                .environmentObject(app)
        }
    }

    // MARK: - 1. Today Overview Card (`今日综述`)

    private func todayOverviewCard(now: Date) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let todayStamp = DreamHistory.stamp(now)
        let dailyDigest = runtime.history.dailyDigests?[todayStamp]
        let daySummary = DreamDaySummary(history: runtime.history, day: now)
        let summaryText = resolvedDigestSummary(dailyDigest: dailyDigest, daySummary: daySummary, now: now)
        let highlighted = dailyDigest?.highlightedProjects ?? []
        let pendingItems = mergedPendingItems(now: now)

        return VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "moon.stars")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.82))
                Text(app.t("今日综述", "Today's Overview"))
                    .font(.system(size: 16, weight: .semibold))
                Text(formattedTodayDate(now))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    onOpenWeeklyHistory?()
                } label: {
                    Label(app.t("周报历史", "Weekly Reports"), systemImage: "calendar")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Digest Body with inline clickable project links
            Text(linkedSummaryText(summaryText, highlighted: highlighted))
                .font(.system(size: 13.5))
                .foregroundStyle(.primary.opacity(0.88))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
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

            // Bottom Action & Status Strip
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

            // Collapsible Inline Drawer (`待整理的变更`)
            if showPendingDrawer {
                Divider().opacity(0.65)
                pendingChangesDrawer(items: pendingItems, now: now)
                    .transition(reduce ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
            in: shape
        )
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1))
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.14 : 0.025), radius: 5, x: 0, y: 2)
        .animation(reduce ? nil : .smooth(duration: 0.2), value: showPendingDrawer)
    }

    private func pendingStatusPill(count: Int) -> some View {
        let hasPending = count > 0
        let accent: Color = hasPending
            ? Color(red: 0.86, green: 0.50, blue: 0.16)
            : Color(red: 0.18, green: 0.62, blue: 0.44)
        let bgOpacity = scheme == .dark ? 0.18 : 0.11

        return Button {
            showPendingDrawer.toggle()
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
                .font(.system(size: 12.5, weight: .medium))
                .monospacedDigit()
                Image(systemName: showPendingDrawer ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(scheme == .dark ? accent.mix(with: .white, by: 0.2) : accent)
            .padding(.horizontal, 11)
            .frame(height: 28)
            .background(accent.opacity(bgOpacity), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func organizeActionCluster(now: Date, compact: Bool) -> some View {
        let isRunning = runtime.running != nil
        let nextText = runtime.nextAutoOrganizeText(english: app.english, now: now)
        let darkBg = scheme == .dark ? Color.white.opacity(0.92) : Color(red: 0.10, green: 0.11, blue: 0.13)
        let darkFg = scheme == .dark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color.white

        return HStack(spacing: 10) {
            Text(
                compact
                    ? nextText
                    : app.t("下次自动整理 · ", "Next organize · ") + nextText
            )
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Button {
                showOrganizeSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(app.t("整理设置", "Organize settings"))
            .accessibilityLabel(app.t("整理设置", "Organize settings"))

            Button {
                triggerImmediateOrganizeAction()
            } label: {
                HStack(spacing: 6) {
                    if isRunning {
                        ProgressView()
                            .controlSize(.small)
                            .tint(darkFg)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(
                        isRunning
                            ? app.t("整理中…", "Organizing…")
                            : app.t("立即整理", "Organize Now")
                    )
                    .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(darkFg)
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(darkBg.opacity(isRunning || preview ? 0.65 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isRunning || preview)
            .help(
                preview
                    ? app.t("示例模式下无法触发整理", "Organizing is unavailable in preview mode")
                    : app.t("立即执行增量记忆整理", "Run incremental memory organizing now")
            )
        }
    }

    private func pendingChangesDrawer(items: [PendingMemoryChange], now: Date) -> some View {
        let lastText = runtime.lastOrganizedText(english: app.english, now: now)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.t("待整理的变更", "Pending Changes"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Text(
                        app.t(
                            "上次整理于 \(lastText)。下次整理会一起处理以下修改。",
                            "Last organized \(lastText). These edits will be processed in the next run."
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    showPendingDrawer = false
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                        Text(app.t("收起", "Collapse"))
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if items.isEmpty {
                Text(app.t("当前没有待处理的手动变更或待复核来源。", "No pending edits or items waiting for review."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        pendingChangeRow(item, now: now)
                        if item.id != items.last?.id {
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private func pendingChangeRow(_ item: PendingMemoryChange, now: Date) -> some View {
        let expanded = expandedPendingIDs.contains(item.id)
        let hasDiff = item.beforeSummary != nil || item.afterSummary != nil || item.sourceRef != nil
        let targetRecord = item.recordID.flatMap { id in records.first(where: { $0.id == id }) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: pendingIcon(for: item))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                Text(item.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(item.actionKind.label(app.english))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(item.actionKind.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        item.actionKind.tint.opacity(scheme == .dark ? 0.16 : 0.10),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )

                Text(formattedShortTimestamp(item.at, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                if hasDiff {
                    Button {
                        if expanded {
                            expandedPendingIDs.remove(item.id)
                        } else {
                            expandedPendingIDs.insert(item.id)
                        }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(app.t("展开变更详情", "Toggle diff"))
                }

                if let targetRecord {
                    Button {
                        onOpenRecord(targetRecord)
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(app.t("打开此记忆", "Open memory"))
                    .accessibilityLabel(app.t("打开此记忆", "Open memory"))
                }
            }
            .padding(.vertical, 9)

            if expanded && hasDiff {
                VStack(alignment: .leading, spacing: 4) {
                    if let before = item.beforeSummary, !before.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text(app.t("变更前", "Before"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .leading)
                            Text(before)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    if let after = item.afterSummary, !after.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text(app.t("变更后", "After"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.primary.opacity(0.78))
                                .frame(width: 44, alignment: .leading)
                            Text(after)
                                .font(.caption)
                                .foregroundStyle(.primary.opacity(0.86))
                                .lineLimit(3)
                        }
                    }
                    if let sourceRef = item.sourceRef, !sourceRef.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Text(app.t("来源", "Source"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                                .frame(width: 44, alignment: .leading)
                            Text(sourceRef)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.primary.opacity(scheme == .dark ? 0.06 : 0.035),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .padding(.leading, 28)
                .padding(.bottom, 8)
            }
        }
    }

    private func pendingIcon(for item: PendingMemoryChange) -> String {
        if item.actionKind == .repairNeeded { return "exclamationmark.triangle" }
        switch item.category {
        case .projects: return "folder"
        case .people: return "person"
        case .tasks: return "checkmark.circle"
        case .knowledge: return "doc.text"
        case .life: return "leaf"
        case nil: return "doc.text"
        }
    }

    // MARK: - 2. Key Events Section (`关键事件`)

    private func keyEventsSection(now: Date) -> some View {
        let events = resolvedKeyEvents(now: now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(app.t("关键事件", "Key Events"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(app.t("根据记忆提取", "Extracted from memories"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            if events.isEmpty {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                VStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                    Text(app.t("今日暂无提取的关键事件", "No key events extracted today"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 96)
                .background(
                    scheme == .dark ? Color.white.opacity(0.03) : Color.white.opacity(0.65),
                    in: shape
                )
                .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(events) { event in
                        keyEventRow(event, now: now)
                        if event.id != events.last?.id {
                            Divider().opacity(0.55)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .background(
                    scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1)
                )
            }
        }
    }

    private func keyEventRow(_ event: OverviewKeyEvent, now: Date) -> some View {
        let linkedProject = event.projectID.flatMap { id in records.first(where: { $0.id == id }) }
            ?? event.projectTitle.flatMap { name in records.first(where: { $0.category == .projects && $0.title == name }) }
        let linkedRecord = event.recordID.flatMap { id in records.first(where: { $0.id == id }) }
        let isPending = !preview && (event.recordID.map { store.isPendingDream($0) } ?? false)
        let epistemic = event.epistemicKind

        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(formattedShortTimestamp(event.at, now: now))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    if let projectName = linkedProject?.title ?? event.projectTitle, !projectName.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        if let linkedProject {
                            Button {
                                onOpenRecord(linkedProject)
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 10))
                                    Text(projectName)
                                        .lineLimit(1)
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        } else {
                            HStack(spacing: 3) {
                                Image(systemName: "folder")
                                    .font(.system(size: 10))
                                Text(projectName)
                                    .lineLimit(1)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Text("·").foregroundStyle(.tertiary)
                    Text(epistemic.label(app.english))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(epistemicColor(epistemic))

                    if isPending {
                        pendingInlineTag
                    }
                }

                if let target = linkedRecord ?? linkedProject {
                    Button {
                        onOpenRecord(target)
                    } label: {
                        keyEventBody(event)
                    }
                    .buttonStyle(.plain)
                } else {
                    keyEventBody(event)
                }
            }

            if let target = linkedRecord ?? linkedProject {
                Button {
                    onOpenRecord(target)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .help(app.t("查看详情", "Open details"))
                .accessibilityLabel(app.t("查看详情", "Open details"))
            }
        }
        .padding(.vertical, 13)
    }

    private func keyEventBody(_ event: OverviewKeyEvent) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if !event.detail.isEmpty {
                Text(event.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: - 3. Recent Memories Section (`最近记忆`)

    private func recentMemoriesSection(now: Date) -> some View {
        let recent = Array(
            records.sorted { lhs, rhs in
                if lhs.effectiveCreatedAt != rhs.effectiveCreatedAt {
                    return lhs.effectiveCreatedAt > rhs.effectiveCreatedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            .prefix(10)
        )
        let grouped = groupedByDay(recent)
        let topicIndex = TopicIndex(records)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(app.t("最近记忆", "Recent Memories"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button(action: onOpenAllRecent) {
                    HStack(spacing: 3) {
                        Text(app.t("查看全部", "View all"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            if recent.isEmpty {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                    Text(app.t("还没有记录任何记忆", "No memories yet"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 96)
                .background(
                    scheme == .dark ? Color.white.opacity(0.03) : Color.white.opacity(0.65),
                    in: shape
                )
                .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(grouped, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(formattedDayHeader(group.day, now: now))
                                .font(.system(size: 12.5, weight: .medium))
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
                .background(
                    scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1)
                )
            }
        }
    }

    private func recentTimelineRow(row: MemoryRecord, linkedProjects: [MemoryRecord], isLastInGroup: Bool) -> some View {
        let dotColor = timelineColor(for: row.category)
        let isPending = !preview && store.isPendingDream(row.id)
        let sourceName = MemoryStore.sourceDisplayName(row.source, english: app.english)
        let projectNames = linkedProjects.map(\.title).joined(separator: app.english ? ", " : "、")

        return Button {
            onOpenRecord(row)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                // Time label
                Text(row.effectiveCreatedAt, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                    .font(.system(size: 12, design: .rounded))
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
                            .font(.system(size: 14, weight: .semibold))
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
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if !projectNames.isEmpty {
                            Text("·").foregroundStyle(.tertiary)
                            Text(projectNames)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        if let epistemic = row.resolvedEpistemicKind {
                            Text("·").foregroundStyle(.tertiary)
                            Text(epistemic.label(app.english))
                                .font(.caption.weight(.medium))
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
        .buttonStyle(.plain)
    }

    // MARK: - 4. Priority To-dos Card (`重点待办`)

    private func priorityTodosCard(now: Date) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let items = topPriorityTodos()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.t("重点待办", "Priority To-dos"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button(action: onJumpToTodos) {
                    HStack(spacing: 3) {
                        Text(app.t("查看全部", "View all"))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                    Text(app.t("暂无未完成待办", "No open tasks"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 82)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        priorityTodoRow(item, now: now)
                        if item.id != items.last?.id {
                            Divider().opacity(0.55)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            scheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.92),
            in: shape
        )
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1))
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.14 : 0.025), radius: 5, x: 0, y: 2)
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

        return HStack(alignment: .top, spacing: 10) {
            Button {
                completeTodo(item)
            } label: {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.32), lineWidth: 1.4)
                    .frame(width: 16, height: 16)
                    .padding(.top, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(preview)
            .accessibilityLabel(app.t("标记完成", "Mark complete"))

            Button {
                if let record = item.record {
                    onOpenRecord(record)
                } else {
                    onJumpToTodos()
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 5) {
                        HStack(spacing: 3) {
                            Image(systemName: "flag")
                                .font(.system(size: 10))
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
                    .font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 11)
    }

    private func completeTodo(_ item: PriorityTodoItem) {
        guard !preview else { return }
        let now = Date()
        if let record = item.record {
            if record.isPrivate {
                guard var live = store.records.first(where: { $0.id == record.id && $0.category == .tasks }) else { return }
                live.state = 4
                if var reminder = live.privateReminder {
                    reminder.finished = now
                    reminder.resolveProposal(completed: true, at: now)
                    live.privateReminder = reminder
                }
                _ = store.save(live)
            } else {
                store.chooseTopicState(4, for: record)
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
            }
        } else if var todo = item.deskTodo {
            todo.finished = now
            _ = app.persist(todo)
        }
    }

    private func triggerImmediateOrganizeAction() {
        guard !preview else { return }
        if app.pending != nil {
            app.flash(app.t("当前有对话正在进行，请等待完成后再整理。", "Wait for the active chat turn to finish before organizing."))
            return
        }
        let hadNotice = app.notify
        runtime.triggerImmediateOrganize(app: app, memories: store)
        if runtime.running != nil {
            manualOrganizeTriggered = true
        } else if app.notify == hadNotice {
            if runtime.history.cursor == nil {
                app.flash(app.t("请先在 Dreaming 中完成首次授权设置。", "Complete initial Dreaming setup before organizing."))
            } else {
                app.flash(app.t("正在等待连接器同步完成后再整理。", "Waiting for connector sync before organizing."))
            }
        }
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

    private func mergedPendingItems(now: Date) -> [PendingMemoryChange] {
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
                    afterSummary: app.t("相关来源已变更，下次整理将重新校验关联记忆。", "Linked source changed; next organize will verify affected memories."),
                    sourceRef: ref
                )
            )
        }
        return items.sorted { $0.at == $1.at ? $0.id.uuidString < $1.id.uuidString : $0.at > $1.at }
    }

    private func resolvedDigestSummary(dailyDigest: DailyMemoryDigest?, daySummary: DreamDaySummary, now: Date) -> String {
        if let text = dailyDigest?.summary.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return String(text.prefix(300))
        }
        if let text = daySummary.digest?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return String(text.prefix(300))
        }
        let today = Calendar.current.startOfDay(for: now)
        let todayRecords = records.filter { $0.effectiveCreatedAt >= today }
        if !todayRecords.isEmpty {
            let projects = todayRecords.filter { $0.category == .projects }.map(\.title)
            let count = todayRecords.count
            if !projects.isEmpty {
                let names = projects.prefix(3).joined(separator: app.english ? ", " : "、")
                return app.t(
                    "今天新增或更新了 \(count) 条记忆，涉及 \(names) 等项目。点击「立即整理」可生成完整的今日综述与关键事件提取。",
                    "\(count) memories recorded today involving \(names). Click Organize Now to generate a full daily synthesis."
                )
            }
            return app.t(
                "今天新增了 \(count) 条记忆，等待下次自动整理或手动点击「立即整理」生成今日综述。",
                "\(count) memories added today. Run Organize Now or wait for the next scheduled run for a daily summary."
            )
        }
        return app.t(
            "今天还没有生成综述。新增记忆或同步连接器后，点击「立即整理」即可自动提炼今日要点。",
            "No daily summary yet today. Add memories or sync connectors, then click Organize Now to synthesize today's highlights."
        )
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
        let linkTint: Color = scheme == .dark
            ? Color(red: 0.46, green: 0.70, blue: 1.0)
            : Color(red: 0.16, green: 0.44, blue: 0.88)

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

    private func resolvedKeyEvents(now: Date) -> [OverviewKeyEvent] {
        let todayStamp = DreamHistory.stamp(now)
        if let digestEvents = runtime.history.dailyDigests?[todayStamp]?.keyEvents, !digestEvents.isEmpty {
            return digestEvents.prefix(6).map { ev in
                OverviewKeyEvent(
                    id: ev.id,
                    at: ev.at,
                    title: ev.title,
                    detail: ev.detail,
                    projectTitle: ev.projectTitle,
                    projectID: ev.projectID,
                    epistemicKind: ev.epistemicKind,
                    recordID: ev.recordID
                )
            }
        }

        let summary = DreamDaySummary(history: runtime.history, day: now)
        let topicIndex = TopicIndex(records)
        var recordByRef: [String: MemoryRecord] = [:]
        for row in records {
            for ref in row.evidenceIDs where recordByRef[ref] == nil {
                recordByRef[ref] = row
            }
        }

        var results: [OverviewKeyEvent] = []
        var seenTitles = Set<String>()
        var seenRecordIDs = Set<UUID>()

        for moment in summary.moments.prefix(4) {
            let matchedRecord = moment.refs.compactMap { recordByRef[$0] }.first
            let linkedProject: MemoryRecord? = {
                guard let matchedRecord else { return nil }
                if matchedRecord.category == .projects { return matchedRecord }
                return topicIndex[matchedRecord].first(where: { $0.category == .projects })
            }()
            let normTitle = moment.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            seenTitles.insert(normTitle)
            if let matchedRecord { seenRecordIDs.insert(matchedRecord.id) }
            results.append(
                OverviewKeyEvent(
                    id: "moment-" + moment.id,
                    at: moment.date,
                    title: moment.title,
                    detail: moment.detail,
                    projectTitle: linkedProject?.title,
                    projectID: linkedProject?.id,
                    epistemicKind: matchedRecord?.resolvedEpistemicKind ?? .fact,
                    recordID: matchedRecord?.id
                )
            )
        }

        let today = Calendar.current.startOfDay(for: now)
        let highSignal = records
            .filter { row in
                row.category != .people
                    && (row.effectiveCreatedAt >= today || preview)
                    && (!row.previewText.isEmpty || row.importance == 2)
            }
            .sorted { lhs, rhs in
                let lHigh = lhs.importance == 2
                let rHigh = rhs.importance == 2
                if lHigh != rHigh { return lHigh }
                return lhs.effectiveCreatedAt > rhs.effectiveCreatedAt
            }

        for row in highSignal where results.count < 4 {
            let normTitle = row.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seenRecordIDs.contains(row.id) || seenTitles.contains(normTitle) { continue }
            seenRecordIDs.insert(row.id)
            seenTitles.insert(normTitle)
            let linkedProject = row.category == .projects
                ? row
                : topicIndex[row].first(where: { $0.category == .projects })
            results.append(
                OverviewKeyEvent(
                    id: "record-" + row.id.uuidString,
                    at: row.effectiveCreatedAt,
                    title: row.title,
                    detail: row.previewText,
                    projectTitle: linkedProject?.title,
                    projectID: linkedProject?.id,
                    epistemicKind: row.resolvedEpistemicKind ?? .fact,
                    recordID: row.id
                )
            )
        }

        return results.sorted { $0.at > $1.at }
    }

    private func topPriorityTodos() -> [PriorityTodoItem] {
        let topicIndex = TopicIndex(records)
        var items: [PriorityTodoItem] = []

        // 1. Active .tasks memory records with state < 4
        let allTasks = records.filter { $0.category == .tasks }
        let allTaskIDs = Set(allTasks.map(\.id))
        let activeTasks = allTasks.filter { $0.state < 4 }

        for task in activeTasks {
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
                    record: task,
                    deskTodo: nil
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

        return Array(
            items.sorted { lhs, rhs in
                if lhs.priorityLevel != rhs.priorityLevel { return lhs.priorityLevel > rhs.priorityLevel }
                let lDue = lhs.due ?? .distantFuture
                let rDue = rhs.due ?? .distantFuture
                if lDue != rDue { return lDue < rDue }
                return lhs.updatedAt > rhs.updatedAt
            }
            .prefix(3)
        )
    }

    // MARK: - Badges & Formatting Helpers

    private var pendingInlineTag: some View {
        let tint = Color(red: 0.84, green: 0.48, blue: 0.16)
        return Text(app.t("待整理", "Pending"))
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(scheme == .dark ? tint.mix(with: .white, by: 0.22) : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(scheme == .dark ? 0.20 : 0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func categoryTimelineBadge(_ category: MemoryCategory) -> some View {
        let tint = timelineColor(for: category)
        let label = category == .tasks ? app.t("待办任务", "Tasks") : category.name(app.english)
        let icon: String = {
            switch category {
            case .projects: return "folder"
            case .people: return "person.2"
            case .tasks: return "checkmark.circle"
            case .knowledge: return "book.closed"
            case .life: return "leaf"
            }
        }()
        return HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
            Text(label)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(tint.opacity(scheme == .dark ? 0.18 : 0.11), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func timelineColor(for category: MemoryCategory) -> Color {
        let base: Color = {
            switch category {
            case .projects: return Color(red: 0.30, green: 0.48, blue: 0.80)
            case .people: return Color(red: 0.56, green: 0.42, blue: 0.78)
            case .tasks: return Color(red: 0.78, green: 0.48, blue: 0.16)
            case .knowledge: return Color(red: 0.18, green: 0.54, blue: 0.44)
            case .life: return Color(red: 0.18, green: 0.58, blue: 0.58)
            }
        }()
        return scheme == .dark ? base.mix(with: .white, by: 0.24) : base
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

private struct OverviewKeyEvent: Identifiable {
    let id: String
    let at: Date
    let title: String
    let detail: String
    let projectTitle: String?
    let projectID: UUID?
    let epistemicKind: MemoryEpistemicKind
    let recordID: UUID?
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
    @ObservedObject private var runtime = DreamRuntime.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private static let presets = [60, 120, 240, 360, 720, 1440]

    @State private var selectedMinutes: Int = 360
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
        let darkBg = scheme == .dark ? Color.white.opacity(0.92) : Color(red: 0.10, green: 0.11, blue: 0.13)
        let darkFg = scheme == .dark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color.white

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(app.t("整理设置", "Organize Settings"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(app.t("关闭", "Close"))
            }

            Text(
                app.t(
                    "整理会合并本次变更，并参考你的分类和关联，重新归类未分类项目。项目状态始终由你填写。",
                    "Organizing merges pending edits and reclassifies unclassified projects using your categories and links. Project status is always preserved."
                )
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 7) {
                Text(app.t("自动整理周期", "Auto-organize interval"))
                    .font(.system(size: 13, weight: .medium))

                Picker(app.t("自动整理周期", "Auto-organize interval"), selection: $selectedMinutes) {
                    ForEach(options, id: \.self) { minutes in
                        Text(intervalOptionLabel(minutes)).tag(minutes)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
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
                    Text(runtime.nextAutoOrganizeText(english: app.english))
                        .foregroundStyle(.primary.opacity(0.86))
                }
            }
            .font(.callout)
            .monospacedDigit()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.primary.opacity(scheme == .dark ? 0.06 : 0.04),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )

            Text(
                app.t(
                    "应用运行时会按周期自动检查并整理新增记忆，设置保存在本机。",
                    "Jarvis automatically checks for new memories on this schedule while running. Settings are saved locally."
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if saveError {
                Text(
                    app.t(
                        "当前正在整理或暂时无法保存设置，请稍后重试。",
                        "Busy organizing or unable to save settings right now. Please try again shortly."
                    )
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            Spacer(minLength: 0)

            HStack(spacing: 10) {
                Spacer()
                Button(app.t("取消", "Cancel")) {
                    dismiss()
                }
                .buttonStyle(.bordered)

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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(darkFg)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(darkBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(runtime.running != nil)
            }
        }
        .padding(22)
        .frame(width: 440, height: 356)
        .onAppear {
            selectedMinutes = runtime.history.minutes
        }
    }

    private func intervalOptionLabel(_ minutes: Int) -> String {
        switch minutes {
        case 60: return app.t("每 1 小时", "Every 1 hour")
        case 120: return app.t("每 2 小时", "Every 2 hours")
        case 240: return app.t("每 4 小时", "Every 4 hours")
        case 360: return app.t("每 6 小时（默认）", "Every 6 hours (Default)")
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
