import SwiftUI

/// Compact `记忆统计` widget embedded in `MemoryOverviewView`.
struct MemoryStatsCard: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore

    let records: [MemoryRecord]
    var preview: Bool = false
    var now: Date = Date()
    let onOpenFullStats: () -> Void
    let onSelectCategory: (MemoryCategory) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let sevenDays = MemoryStatsMetrics.sevenDayCounts(records: records, store: store, preview: preview, now: now)
        let sevenDayTotal = sevenDays.reduce(0) { $0 + $1.count }

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(app.t("记忆统计", "Memory Stats"))
                    .deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                Button(action: onOpenFullStats) {
                    HStack(spacing: 3) {
                        Text(app.t("完整统计", "Full Stats"))
                        Image(deskIcon: "chevron.right")
                            .deskFont(.system(size: 10.5, weight: .semibold))
                    }
                    .deskFont(.callout)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DeskActionStyle())
            }

            CategoryCountGrid(
                records: records,
                english: app.english,
                onSelect: onSelectCategory
            )

            Divider().opacity(0.6)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(app.t("近 7 天新增记忆", "New in last 7 days"))
                        .deskFont(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(
                        app.t(
                            "共 \(sevenDayTotal) 条",
                            "\(sevenDayTotal) total"
                        )
                    )
                    .deskFont(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }

                SevenDayBarChart(points: sevenDays, english: app.english)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            MemoryPalette.paper,
            in: shape
        )
        .overlay(shape.strokeBorder(MemoryPalette.line))
    }
}

/// Full 4-card statistics dashboard (`总览 > 完整统计`).
struct MemoryFullStatsView: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var store: MemoryStore
    @ObservedObject private var runtime = DreamRuntime.shared
    @Environment(\.colorScheme) private var scheme

    let records: [MemoryRecord]
    let preview: Bool
    let onBack: () -> Void
    let onSelectCategory: (MemoryCategory) -> Void
    let onOpenRecord: (MemoryRecord) -> Void

    @State private var wideGrid = true
    @State private var showAllProjects = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let sevenDays = MemoryStatsMetrics.sevenDayCounts(records: records, store: store, preview: preview, now: now)
            let sevenDayTotal = sevenDays.reduce(0) { $0 + $1.count }
            let sources = MemoryStatsMetrics.sourceDistribution(
                records: records, store: store, preview: preview, english: app.english
            )
            let projectLinks = MemoryStatsMetrics.linkedByProject(records: records, store: store, preview: preview)
            let topViewed = MemoryStatsMetrics.mostViewed(records: records, store: store, preview: preview, limit: 5)
            let organizeTotal = preview ? 0 : max(store.usageStats.organizeCount, runtime.history.entries.count)

            VStack(alignment: .leading, spacing: 16) {
                breadcrumb

                DeskScrollView {
                    let columns = wideGrid
                        ? [GridItem(.flexible(), spacing: 16, alignment: .top), GridItem(.flexible(), spacing: 16, alignment: .top)]
                        : [GridItem(.flexible(), spacing: 16, alignment: .top)]

                    LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                        categoryCard(sevenDays: sevenDays, sevenDayTotal: sevenDayTotal)
                        sourceCard(sources: sources)
                        projectLinksCard(projectLinks: projectLinks)
                        usageAndViewsCard(organizeTotal: organizeTotal, topViewed: topViewed)
                    }
                    .padding(.vertical, 2)
                    .padding(.horizontal, 1)
                }
                .deskScrollGutters()
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 700 } action: { wideGrid = $0 }
    }

    private var breadcrumb: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 5) {
                    Image(deskIcon: "arrow.left")
                        .deskFont(.system(size: 12, weight: .medium))
                    Text(app.t("总览", "Overview"))
                        .deskFont(.system(size: 13.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(DeskActionStyle())

            Image(deskIcon: "chevron.right")
                .deskFont(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)

            Text(app.t("完整统计", "Full Statistics"))
                .deskFont(.system(size: 18, weight: .semibold))

            Spacer()
        }
        .padding(.horizontal, 2)
    }

    private func categoryCard(sevenDays: [(date: Date, label: String, count: Int)], sevenDayTotal: Int) -> some View {
        let lifeCount = records.filter { $0.category == .life }.count
        return statsCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(app.t("分类统计", "By Category"))
                        .deskFont(.system(size: 15.5, weight: .semibold))
                    Spacer()
                    Text(
                        app.t(
                            "共 \(records.count) 条记忆",
                            records.count == 1 ? "1 memory" : "\(records.count) memories"
                        )
                    )
                    .deskFont(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }

                CategoryCountGrid(
                    records: records,
                    english: app.english,
                    onSelect: onSelectCategory
                )

                if lifeCount > 0 {
                    Button {
                        onSelectCategory(.life)
                    } label: {
                        HStack(spacing: 6) {
                            Image(deskIcon: MemoryCategory.life.icon)
                                .deskFont(.caption)
                                .foregroundStyle(MemoryCategory.life.illustrationTint)
                            Text(app.t("生活记忆", "Life"))
                                .deskFont(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(lifeCount)")
                                .deskFont(.caption.weight(.semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(MemoryCategory.life.illustrationTint.opacity(0.10), in: Capsule())
                    }
                    .deskButtonCursors(.plain)
                }

                Divider().opacity(0.6)

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(app.t("近 7 天新增记忆", "New in last 7 days"))
                            .deskFont(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(app.t("共 \(sevenDayTotal) 条", "\(sevenDayTotal) total"))
                            .deskFont(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    SevenDayBarChart(points: sevenDays, english: app.english)
                }
            }
        }
    }

    private func sourceCard(sources: [(name: String, count: Int)]) -> some View {
        let total = max(1, sources.reduce(0) { $0 + $1.count })
        let peak = max(1, sources.map(\.count).max() ?? 1)
        let barColor = Color(red: 0.90, green: 0.62, blue: 0.36)

        return statsCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(app.t("来源分布", "Source Distribution"))
                        .deskFont(.system(size: 15.5, weight: .semibold))
                    Spacer()
                }

                if sources.isEmpty {
                    emptyHint(app.t("暂无来源数据", "No source data yet"))
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(sources.prefix(8).enumerated()), id: \.offset) { _, item in
                            let ratio = Double(item.count) / Double(peak)
                            let pct = Int((Double(item.count) / Double(total) * 100).rounded())
                            HStack(spacing: 10) {
                                Text(item.name)
                                    .deskFont(.system(size: 13))
                                    .foregroundStyle(.primary.opacity(0.85))
                                    .lineLimit(1)
                                    .frame(width: 78, alignment: .leading)

                                HorizontalMetricBar(ratio: ratio, tint: barColor)

                                Text("\(item.count) · \(pct)%")
                                    .deskFont(.memoryNumber(11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 62, alignment: .trailing)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func projectLinksCard(projectLinks: [(project: MemoryRecord, count: Int)]) -> some View {
        let peak = max(1, projectLinks.map(\.count).max() ?? 1)
        let barColor = Color(red: 0.48, green: 0.54, blue: 0.84)
        let limit = showAllProjects ? projectLinks.count : 8
        let visible = Array(projectLinks.prefix(limit))

        return statsCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(app.t("各项目的关联记忆", "Linked Memories by Project"))
                        .deskFont(.system(size: 15.5, weight: .semibold))
                    Spacer()
                    if projectLinks.count > 8 {
                        Button(showAllProjects ? app.t("收起", "Less") : app.t("展开全部", "Show all")) {
                            showAllProjects.toggle()
                        }
                        .buttonStyle(DeskActionStyle())
                        .deskFont(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if visible.isEmpty {
                    emptyHint(app.t("暂无项目关联数据", "No projects with linked memories yet"))
                } else {
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(visible, id: \.project.id) { item in
                            let ratio = item.count == 0 ? 0 : Double(item.count) / Double(peak)
                            Button {
                                onOpenRecord(item.project)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(item.project.title)
                                        .deskFont(.system(size: 13))
                                        .foregroundStyle(
                                            scheme == .dark
                                                ? Color(red: 0.52, green: 0.68, blue: 0.98)
                                                : Color(red: 0.22, green: 0.42, blue: 0.78)
                                        )
                                        .lineLimit(1)
                                        .frame(width: 88, alignment: .leading)

                                    HorizontalMetricBar(ratio: ratio, tint: barColor)

                                    Text("\(item.count)")
                                        .deskFont(.memoryNumber(12))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, alignment: .trailing)
                                }
                                .contentShape(Rectangle())
                            }
                            .deskButtonCursors(.plain)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func usageAndViewsCard(organizeTotal: Int, topViewed: [(record: MemoryRecord, views: Int)]) -> some View {
        let peak = max(1, topViewed.map(\.views).max() ?? 1)
        let barColor = Color(red: 0.90, green: 0.62, blue: 0.36)

        return statsCard {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(app.t("记忆使用情况", "Memory Usage"))
                        .deskFont(.system(size: 15.5, weight: .semibold))

                    HStack(spacing: 12) {
                        kpiTile(
                            title: app.t("详情查看次数", "Detail views"),
                            value: preview ? 0 : store.usageStats.detailViews
                        )
                        kpiTile(
                            title: app.t("加入对话次数", "Added to chat"),
                            value: preview ? 0 : store.usageStats.chatAttachments
                        )
                        kpiTile(
                            title: app.t("已整理次数", "Organized"),
                            value: organizeTotal
                        )
                    }
                }

                Divider().opacity(0.6)

                VStack(alignment: .leading, spacing: 12) {
                    Text(app.t("查看最多的记忆", "Most Viewed Memories"))
                        .deskFont(.system(size: 14.5, weight: .semibold))

                    if topViewed.isEmpty {
                        emptyHint(app.t("暂无查看记录", "No views recorded yet"))
                    } else {
                        VStack(alignment: .leading, spacing: 11) {
                            ForEach(topViewed, id: \.record.id) { item in
                                let ratio = Double(item.views) / Double(peak)
                                Button {
                                    onOpenRecord(item.record)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(item.record.title)
                                            .deskFont(.system(size: 13))
                                            .foregroundStyle(
                                                scheme == .dark
                                                    ? Color(red: 0.52, green: 0.68, blue: 0.98)
                                                    : Color(red: 0.22, green: 0.42, blue: 0.78)
                                            )
                                            .lineLimit(1)
                                            .frame(width: 110, alignment: .leading)

                                        HorizontalMetricBar(ratio: ratio, tint: barColor)

                                        Text("\(item.views)")
                                            .deskFont(.memoryNumber(12))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, alignment: .trailing)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .deskButtonCursors(.plain)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func kpiTile(title: String, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .deskFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text("\(value)")
                .deskFont(.memoryNumber(22, weight: .medium))
                .tracking(-0.65)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text)
            .deskFont(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
    }

    private func statsCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return content()
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
            .background(
                MemoryPalette.paper,
                in: shape
            )
            .overlay(shape.strokeBorder(MemoryPalette.line))
    }
}

// MARK: - Shared Subcomponents & Metrics

private struct CategoryCountGrid: View {
    let records: [MemoryRecord]
    let english: Bool
    let onSelect: (MemoryCategory) -> Void

    private let items: [MemoryCategory] = [.projects, .people, .tasks, .knowledge]

    var body: some View {
        let counts = records.reduce(into: [MemoryCategory: Int]()) { $0[$1.category, default: 0] += 1 }
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            ForEach(items) { category in
                CategoryStatTile(
                    category: category,
                    count: counts[category] ?? 0,
                    english: english
                ) {
                    onSelect(category)
                }
            }
        }
    }
}

private struct CategoryStatTile: View {
    let category: MemoryCategory
    let count: Int
    let english: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    private var iconName: String {
        switch category {
        case .projects: return "folder"
        case .people: return "person.2"
        case .tasks: return "checkmark.circle"
        case .knowledge: return "book.closed"
        case .life: return "leaf"
        }
    }

    private var label: String {
        if category == .tasks { return english ? "Tasks" : "待办任务" }
        return category.name(english)
    }

    var body: some View {
        let displayTint = category.memoryTint
        Button(action: action) {
            HStack(spacing: 10) {
                Image(deskIcon: iconName)
                    .deskFont(.system(size: 14, weight: .medium))
                    .foregroundStyle(displayTint)
                    .frame(width: 34, height: 34)
                    .background(
                        displayTint.opacity(scheme == .dark ? 0.20 : 0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(label)
                        .deskFont(.system(size: 12))
                        .foregroundStyle(MemoryPalette.muted)
                        .lineLimit(1)
                    Text("\(count)")
                        .deskFont(.memoryNumber(21, weight: .medium)).tracking(-0.65)
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .foregroundStyle(.primary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                hovered ? MemoryPalette.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
        .onHover { hovered = $0 }
    }
}

private struct SevenDayBarChart: View {
    @State private var hovered: Date?
    let points: [(date: Date, label: String, count: Int)]
    let english: Bool

    var body: some View {
        let maxCount = max(1, points.map(\.count).max() ?? 1)
        let maxBarHeight: CGFloat = 68

        HStack(alignment: .bottom, spacing: 8) {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                let isToday = index == points.count - 1
                let active = hovered == point.date
                let height: CGFloat = point.count == 0
                    ? 4
                    : max(12, CGFloat(point.count) / CGFloat(maxCount) * maxBarHeight)
                VStack(spacing: 5) {
                    Text("\(point.count)")
                        .deskFont(.memoryNumber(11, weight: isToday || active ? .medium : .regular))
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundStyle(isToday || active ? MemoryPalette.ink : MemoryPalette.muted)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(active ? MemoryPalette.project : isToday ? MemoryPalette.bar : MemoryPalette.past)
                        .frame(maxWidth: 26)
                        .frame(height: height)

                    Text(isToday ? (english ? "Today" : "今天") : point.label)
                        .deskFont(.system(size: 11, weight: isToday ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isToday ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hovered = point.date } else if hovered == point.date { hovered = nil }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(point.date, format: .dateTime.year().month().day()))
                .accessibilityValue(String(point.count))
                .help(point.date.formatted(date: .abbreviated, time: .omitted) + " · " + String(point.count))
            }
        }
        .frame(height: 98, alignment: .bottom)
    }
}

private struct HorizontalMetricBar: View {
    let ratio: Double
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1, max(0, ratio))
            let barWidth = clamped > 0 ? max(8, geo.size.width * clamped) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.06))
                if barWidth > 0 {
                    Capsule()
                        .fill(tint)
                        .frame(width: barWidth)
                }
            }
        }
        .frame(height: 8)
    }
}

@MainActor
private enum MemoryStatsMetrics {
    private static func usesStoreSnapshot(records: [MemoryRecord], store: MemoryStore, preview: Bool) -> Bool {
        !preview && records.count == store.records.count
    }

    static func sevenDayCounts(
        records: [MemoryRecord],
        store: MemoryStore,
        preview: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [(date: Date, label: String, count: Int)] {
        if usesStoreSnapshot(records: records, store: store, preview: preview) {
            return store.sevenDayNewCounts(endingOn: now, calendar: calendar)
        }
        let today = calendar.startOfDay(for: now)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "M/d"
        return (0..<7).reversed().compactMap { offset -> (date: Date, label: String, count: Int)? in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today),
                  let next = calendar.date(byAdding: .day, value: 1, to: day)
            else { return nil }
            let count = records.filter { $0.effectiveCreatedAt >= day && $0.effectiveCreatedAt < next }.count
            return (date: day, label: formatter.string(from: day), count: count)
        }
    }

    static func sourceDistribution(
        records: [MemoryRecord],
        store: MemoryStore,
        preview: Bool,
        english: Bool
    ) -> [(name: String, count: Int)] {
        if usesStoreSnapshot(records: records, store: store, preview: preview) {
            return store.sourceDistribution(english: english)
        }
        var counts: [String: Int] = [:]
        for row in records {
            let label = MemoryStore.sourceDisplayName(row.source, english: english)
            counts[label, default: 0] += 1
        }
        return counts.map { ($0.key, $0.value) }
            .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }

    static func linkedByProject(
        records: [MemoryRecord],
        store: MemoryStore,
        preview: Bool
    ) -> [(project: MemoryRecord, count: Int)] {
        if usesStoreSnapshot(records: records, store: store, preview: preview) {
            return store.linkedCountsByProject()
        }
        let projects = records.filter { $0.category == .projects }
        return projects.map { project in
            (project: project, count: project.related(in: records).count)
        }
        .sorted { $0.count == $1.count ? $0.project.title < $1.project.title : $0.count > $1.count }
    }

    static func mostViewed(
        records: [MemoryRecord],
        store: MemoryStore,
        preview: Bool,
        limit: Int
    ) -> [(record: MemoryRecord, views: Int)] {
        guard !preview else { return [] }
        let allowed = Set(records.map(\.id))
        return store.mostViewedMemories(limit: max(limit, allowed.count))
            .filter { allowed.contains($0.record.id) }
            .prefix(limit)
            .map { $0 }
    }
}
