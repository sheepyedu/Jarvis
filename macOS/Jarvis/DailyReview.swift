import SwiftUI

struct DailyReview: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var date = Date()
    @State private var signals: [DaySignal] = []
    @AppStorage(ReviewActivitySelection.key) private var selected = ReviewActivitySelection.standard
    @State private var loadedKey: Scope?
    @State private var tick = 0
    @State private var followToday = true
    private var calendar: Calendar { .current }
    private var key: String { String(Int(calendar.startOfDay(for: date).timeIntervalSince1970)) }
    private struct Scope: Equatable {
        let day: Date
        let zone: TimeZone
        let enabled, readable: Set<String>
        let preferences: String
        let tick: Int
    }
    private struct Request: Equatable {
        let scope: Scope
        let lastRefresh: Date?
    }
    private var selection: ReviewActivitySelection { ReviewActivitySelection(selected) }
    private var scope: Scope {
        Scope(
            day: calendar.startOfDay(for: date), zone: calendar.timeZone,
            enabled: selection.enabled(in: hub.items), readable: selection.readable(in: hub.items),
            preferences: selected, tick: tick)
    }
    private var query: Request { Request(scope: scope, lastRefresh: hub.lastRefresh) }
    private var loaded: Bool { loadedKey == scope }
    private var unavailable: [String] {
        let absent = scope.enabled.subtracting(signals.map(\.id))
        return ReviewActivitySelection.ids.filter(absent.contains).map { DaySignal.title($0, english: app.english) }
    }
    private var dayLabel: String {
        date.formatted(Date.FormatStyle().year().month().day().weekday(.wide).locale(app.locale))
    }
    private var notes: Binding<String> {
        let noteDay = key
        return Binding(get: { app.desk.notes[noteDay] ?? "" }, set: { app.desk.notes[noteDay] = $0 })
    }
    private var done: [JournalTodo] {
        app.desk.todos.filter { $0.finished.map { calendar.isDate($0, inSameDayAs: date) } ?? false }
    }
    private var newCount: Int {
        memory.records.filter { !$0.isPrivate && calendar.isDate($0.updated, inSameDayAs: date) }.count
    }
    private var summary: String {
        let tasks = done.map { "✓ " + $0.text }
        let stats = signals.map { $0.summary(app.english) }
        return
            ([dayLabel] + stats + [app.t("已完成待办", "Completed to-dos") + " · \(done.count)"] + tasks + [
                app.t("新增或更新的记忆", "Memories updated") + " · \(newCount)", notes.wrappedValue,
            ]).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            dateBar.briefingColumn()
            BriefingDesk(kind: .review, day: date, facts: loaded ? summary : "", ready: loaded) {
                DeskScrollView {
                    VStack(spacing: 14) {
                        DailyRhythm(
                            signals: loaded ? signals : [], loading: !loaded,
                            hasSelection: !selection.sources.isEmpty, unavailable: loaded ? unavailable : []
                        ) {
                            tick += 1
                            hub.refresh()
                        }
                        .deskMeasure("当天活动", .region)
                        HStack(alignment: .top, spacing: 14) {
                            progress.deskMeasure("完成情况", .region)
                            journal.deskMeasure("今日手记", .region)
                        }
                    }.padding(.horizontal, 4).padding(.vertical, 3).briefingColumn()
                }.deskScrollGutters()
            }
        }
        .padding(.top, 10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .deskSheet(isPresented: $app.reportArchive) { WeeklyHistory() }
        .deskSheet(isPresented: $app.showReviewSources) {
            ReviewSourcesSheet(items: hub.items, initial: selection) { selected = $0.stored }
        }
        .task(id: query) {
            let request = query
            let root = app.home.deletingLastPathComponent()
            let cal = calendar
            let job = Task.detached(priority: .utility) {
                DaySignal.load(date: request.scope.day, enabled: request.scope.readable, root: root, calendar: cal)
            }
            let rows = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled, request == query else { return }
            signals = rows
            loadedKey = request.scope
        }
        .onAppear {
            if let target = app.reviewDay {
                date = target
                app.reviewDay = nil
            }
        }
        .onChange(of: date) { _, day in followToday = calendar.isDateInToday(day) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if followToday { date = Date() }
        }
    }

    private var dateBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(dayLabel).deskFont(.system(size: 23, weight: .semibold, design: .rounded)).lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(app.t("本地时间 · 仅汇总已启用的来源", "Local time · Enabled sources only"))
                    .deskFont(.callout).foregroundStyle(.secondary)
            }
            BriefingDusk().frame(minWidth: 12, maxWidth: .infinity).layoutPriority(-1)
            Button {
                app.reportSelection = nil
                app.reportArchive = true
            } label: {
                Label(app.t("周报历史", "Weekly reports"), deskIcon: "calendar.badge.clock").fixedSize()
            }
            .buttonStyle(QuietPill(compact: true)).accessibilityIdentifier("review.week.history").tourTarget(.weekly)
                .deskMeasure("周报历史", .control)
            DeskBarGroup {
                DeskBarButton("chevron.left", app.t("前一天", "Previous day")) {
                    date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
                }
                Button(app.t("今天", "Today")) { date = Date() }
                    .deskButtonCursors(.plain).padding(.horizontal, 7)
                DeskBarButton("chevron.right", app.t("后一天", "Next day")) {
                    date = min(Date(), calendar.date(byAdding: .day, value: 1, to: date) ?? date)
                }.disabled(calendar.isDateInToday(date))
            }
            DatePicker(app.t("选择日期", "Choose date"), selection: $date, in: ...Date(), displayedComponents: .date)
                .labelsHidden().datePickerStyle(.compact)
        }
        .padding(.horizontal, 20)
        .frame(height: 88)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .modifier(BriefingSurface())
        .deskMeasure("复盘日期栏", .region)
        .padding(.horizontal, 4)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                BriefingGlyph(symbol: DeskMode.tasks.icon, color: .teal)
                Text(app.t("完成的待办", "Completed")).deskFont(.headline)
                Spacer()
                Text("\(done.count)").deskFont(.system(size: 19, weight: .medium, design: .rounded))
            }
            if done.isEmpty {
                Text(app.t("这一天还没有完成记录", "No completed tasks on this date")).foregroundStyle(.secondary)
                    .padding(.vertical, 5)
            }
            ForEach(done) { todo in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(deskIcon: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.teal)
                    Text(todo.text).lineLimit(2)
                }
            }
            Divider()
            HStack {
                Label(app.t("更新记忆", "Memories updated"), deskIcon: SectionID.memory.icon).foregroundStyle(
                    .secondary)
                Spacer()
                Text("\(newCount)").deskFont(.system(size: 15, weight: .medium, design: .rounded))
            }
        }.padding(18).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .modifier(BriefingSurface())
    }

    private var journal: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                BriefingGlyph(symbol: "pencil.line", color: .purple)
                Text(app.t("今日手记", "Daily notes")).deskFont(.headline)
                Spacer()
                if !notes.wrappedValue.isEmpty {
                    Text(app.t("本地手记", "On this Mac")).deskFont(.caption).foregroundStyle(.secondary)
                }
            }
            TextField(app.t("今天有什么值得记住？", "What stood out today?"), text: notes, axis: .vertical)
                .lineLimit(4...10).textFieldStyle(.desk)
                .overlay {
                    if notes.wrappedValue.isEmpty {
                        VStack(spacing: 16) {
                            Spacer()
                            ForEach(0..<3, id: \.self) { _ in Divider().opacity(0.45) }
                        }.padding(10).allowsHitTesting(false)
                    }
                }
        }.padding(18).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .modifier(BriefingSurface())
    }
}

struct DailyRhythm: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    let signals: [DaySignal]
    var loading: Bool
    let hasSelection: Bool
    let unavailable: [String]
    let reload: () -> Void
    @State private var hoverHour: Int?
    private static let palette: [Color] = [.blue, .teal, .green, .purple, .indigo, .orange, .pink, .cyan]
    private var emptyLabel: String {
        if loading { return app.t("正在读取活动…", "Loading activity…") }
        if !hasSelection { return app.t("点击「选择来源」添加小时统计。", "Choose Sources to add hourly totals.") }
        if !unavailable.isEmpty { return app.t("所选来源的缓存暂不可用。", "The selected sources are unavailable.") }
        return app.t("请在连接器中启用所选来源，或选择其他来源。", "Enable selected connectors or choose other sources.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Image(deskIcon: "chart.bar.xaxis").font(.system(size: 18, weight: .medium)).foregroundStyle(
                    .indigo)
                Text(app.t("活动分布", "Activity by hour")).deskFont(.system(size: 16, weight: .semibold))
                Spacer()
                if !signals.isEmpty {
                    Text(hoverHour.map { String(format: "%02d:00", $0) } ?? app.t("全天", "All day"))
                        .deskFont(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                ReviewSourcesButton(inReview: true)
                DeskBarButton("arrow.clockwise", app.t("重读缓存", "Reload cache"), action: reload)
            }
            if signals.isEmpty {
                Text(emptyLabel)
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 126)
            } else {
                VStack(spacing: 7) {
                    ForEach(signals) { row in rowView(row) }
                    HStack(spacing: 0) {
                        ForEach([0, 6, 12, 18, 23], id: \.self) { hour in
                            if hour != 0 { Spacer(minLength: 0) }
                            Text(String(format: "%02d:00", hour))
                        }
                    }.deskFont(.caption).monospacedDigit().foregroundStyle(.secondary).padding(.leading, 153).padding(
                        .trailing, 52)
                }
            }
            if !unavailable.isEmpty {
                Text(app.t("暂不可用 · ", "Unavailable · ") + unavailable.joined(separator: ", "))
                    .deskFont(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if !signals.isEmpty && signals.allSatisfy({ $0.count == 0 }) {
                Text(app.t("所选来源在这一天没有匹配的记录。", "No matching records for these sources on this day."))
                    .deskFont(.callout).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 20).padding(.vertical, 16).modifier(BriefingSurface())
    }

    private func rowView(_ row: DaySignal) -> some View {
        let peak = max(1, row.hours.max() ?? 0)
        let tint = Self.palette[(ReviewActivitySelection.ids.firstIndex(of: row.id) ?? 0) % Self.palette.count]
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                ConnectorLogo(id: row.id, size: 17)
                Text(row.title(app.english)).deskFont(.callout).lineLimit(1).minimumScaleFactor(0.85)
            }.frame(width: 145, alignment: .leading).help(DaySignal.basis(row.id, english: app.english))
            HStack(spacing: 4) {
                ForEach(row.hours.indices, id: \.self) { h in
                    let count = row.hours[h]
                    let fill: Color = count == 0
                        ? Color.primary.opacity(scheme == .dark ? 0.065 : 0.045)
                        : tint.opacity(0.21 + 0.79 * sqrt(Double(count) / Double(peak)))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(fill)
                        .frame(height: 20)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4).strokeBorder(tint.opacity(hoverHour == h ? 0.85 : 0))
                        )
                        .onHover { over in hoverHour = over ? h : nil }
                        .help(row.title(app.english) + String(format: " · %02d:00 · %d", h, count))
                        .accessibilityLabel(row.title(app.english) + String(format: " · %02d:00 · %d", h, count))
                }
            }
            Text(String(hoverHour.map { row.hours[$0] } ?? row.count)).deskFont(
                .system(size: 13, weight: .medium, design: .rounded)
            )
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(width: 44, alignment: .trailing)
        }
    }
}
