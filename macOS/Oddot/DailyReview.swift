import SwiftUI

struct DailyReview: View {
    @EnvironmentObject private var app: OddotStore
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
    private var query: Request {
        let cal = calendar
        let selection = ReviewActivitySelection(selected)
        let scope = Scope(
            day: cal.startOfDay(for: date), zone: cal.timeZone,
            enabled: selection.enabled(in: hub.items), readable: selection.readable(in: hub.items),
            preferences: selected, tick: tick)
        return Request(scope: scope, lastRefresh: hub.lastRefresh)
    }
    private func unavailable(in scope: Scope) -> [String] {
        let absent = scope.enabled.subtracting(signals.map(\.id))
        return ReviewActivitySelection.ids.filter(absent.contains).map { DaySignal.title($0, english: app.english) }
    }
    private var dayLabel: String {
        date.formatted(Date.FormatStyle().year().month().day().weekday(.wide).locale(app.locale))
    }
    private var notes: Binding<String> {
        let noteDay = key
        return Binding(get: { app.desk.notes[noteDay] ?? "" }, set: { if !app.memoryReadOnly { app.desk.notes[noteDay] = $0 } })
    }
    private func summary(done: [JournalTodo], newCount: Int) -> String {
        let tasks = done.map { "✓ " + $0.text }
        let stats = signals.map { $0.summary(app.english) }
        return
            ([dayLabel] + stats + [app.t("已完成待办", "Completed to-dos") + " · \(done.count)"] + tasks + [
                app.t("新增或更新的记忆", "Memories updated") + " · \(newCount)", notes.wrappedValue,
            ]).joined(separator: "\n")
    }

    var body: some View {
        // Share a single day's results between the dashboard and its preview.
        // The upper bound excludes midnight on the next local calendar day.
        let request = query
        let loaded = loadedKey == request.scope
        let cal = calendar
        let interval = cal.dateInterval(of: .day, for: date)
        let inDay: (Date) -> Bool = { stamp in
            guard let interval else { return cal.isDate(stamp, inSameDayAs: date) }
            return interval.start <= stamp && stamp < interval.end
        }
        let done = app.desk.todos.filter { $0.finished.map(inDay) ?? false }
        let newCount = memory.records.count { !$0.isPrivate && inDay($0.updated) }
        VStack(alignment: .leading, spacing: 16) {
            dateBar
            BriefingDesk(kind: .review, day: date, facts: loaded ? summary(done: done, newCount: newCount) : "", ready: loaded) {
                ScrollView {
                    VStack(spacing: 14) {
                        DailyRhythm(
                            signals: loaded ? signals : [], loading: !loaded,
                            hasSelection: !ReviewActivitySelection(selected).sources.isEmpty,
                            unavailable: loaded ? unavailable(in: request.scope) : []
                        ) {
                            tick += 1
                            hub.refresh()
                        }
                        HStack(alignment: .top, spacing: 14) {
                            progress(done: done, newCount: newCount)
                            journal
                        }
                    }.padding(.horizontal, 4).padding(.vertical, 3)
                }.scrollIndicators(.hidden)
            }
        }
        .padding(.top, 10).frame(maxWidth: 895, maxHeight: .infinity, alignment: .top)
        .sheet(isPresented: $app.reportArchive) { WeeklyHistory() }
        .task(id: request) {
            let root = app.home.deletingLastPathComponent()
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
                Text(dayLabel).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(app.t("本地时间 · 仅汇总已启用的来源", "Local time · Enabled sources only"))
                    .font(.callout).foregroundStyle(Aizuri.secondary)
            }
            BriefingDusk().frame(minWidth: 12, maxWidth: .infinity).layoutPriority(-1)
            Button {
                app.reportSelection = nil
                app.reportArchive = true
            } label: {
                Label(app.t("周报历史", "Weekly reports"), systemImage: "calendar.badge.clock").fixedSize()
            }
            .buttonStyle(QuietPill(compact: true)).accessibilityIdentifier("review.week.history").tourTarget(.weekly)
            HStack(spacing: 2) {
                ToolGlyph("chevron.left", app.t("前一天", "Previous day")) {
                    date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
                }
                Button(app.t("今天", "Today")) { date = Date() }
                    .buttonStyle(.plain).padding(.horizontal, 7)
                ToolGlyph("chevron.right", app.t("后一天", "Next day")) {
                    date = min(Date(), calendar.date(byAdding: .day, value: 1, to: date) ?? date)
                }.disabled(calendar.isDateInToday(date))
            }.padding(3).background(Aizuri.well, in: .rect(cornerRadius: 7))
            DatePicker(app.t("选择日期", "Choose date"), selection: $date, in: ...Date(), displayedComponents: .date)
                .labelsHidden().datePickerStyle(.compact)
        }
        .padding(.horizontal, 20)
        .frame(height: 88)
        .clipShape(RoundedRectangle(cornerRadius: Aizuri.radius, style: .continuous))
        .modifier(BriefingSurface())
        .padding(.horizontal, 4)
    }

    private func progress(done: [JournalTodo], newCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                BriefingGlyph(symbol: "checkmark.circle", color: Aizuri.jade)
                Text(app.t("完成的待办", "Completed")).font(.headline)
                Spacer()
                Text("\(done.count)").font(.system(size: 19, weight: .medium))
            }
            if done.isEmpty {
                Text(app.t("这一天还没有完成记录", "No completed tasks on this date")).foregroundStyle(Aizuri.secondary)
                    .padding(.vertical, 5)
            }
            ForEach(done) { todo in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Aizuri.jade)
                    if let ref = app.desk.todoReference(todo) {
                        TodoReferenceButton(reference: ref)
                    }
                    Text(todo.text).lineLimit(2)
                }
            }
            Divider()
            HStack {
                Label(app.t("更新记忆", "Memories updated"), systemImage: "square.stack.3d.up").foregroundStyle(
                    .secondary)
                Spacer()
                Text("\(newCount)").font(.system(size: 15, weight: .medium))
            }
        }.padding(18).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .modifier(BriefingSurface())
    }

    private var journal: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                BriefingGlyph(symbol: "pencil.line", color: Aizuri.slate)
                Text(app.t("今日手记", "Daily notes")).font(.headline)
                Spacer()
                if !notes.wrappedValue.isEmpty {
                    Text(app.t("本地手记", "On this Mac")).font(.caption).foregroundStyle(Aizuri.secondary)
                }
            }
            TextField(app.t("今天有什么值得记住？", "What stood out today?"), text: notes, axis: .vertical)
                .lineLimit(4...10).textFieldStyle(.plain).disabled(app.memoryReadOnly)
                .background {
                    if notes.wrappedValue.isEmpty {
                        VStack(spacing: 16) {
                            Spacer()
                            ForEach(0..<3, id: \.self) { _ in Divider().opacity(0.45) }
                        }.allowsHitTesting(false)
                    }
                }
        }.padding(18).frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .modifier(BriefingSurface())
    }
}

struct DailyRhythm: View {
    @EnvironmentObject private var app: OddotStore
    @Environment(\.colorScheme) private var scheme
    let signals: [DaySignal]
    var loading: Bool
    let hasSelection: Bool
    let unavailable: [String]
    let reload: () -> Void
    @State private var hoverHour: Int?
    @Environment(\.colorSchemeContrast) private var contrast

    private var emptyLabel: String {
        if loading { return app.t("正在读取活动…", "Loading activity…") }
        if !hasSelection { return app.t("点击「选择来源」添加小时统计。", "Choose Sources to add hourly totals.") }
        if !unavailable.isEmpty { return app.t("所选来源的缓存暂不可用。", "The selected sources are unavailable.") }
        return app.t("请在连接器中启用所选来源，或选择其他来源。", "Enable selected connectors or choose other sources.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis").font(.system(size: 18, weight: .medium)).foregroundStyle(
                    Aizuri.accent)
                Text(app.t("活动分布", "Activity by hour")).font(.system(size: 16, weight: .semibold))
                Spacer()
                if !signals.isEmpty {
                    Text(hoverHour.map { String(format: "%02d:00", $0) } ?? app.t("全天", "All day"))
                        .font(.callout).monospacedDigit().foregroundStyle(Aizuri.secondary)
                }
                ReviewSourcesButton(inReview: true)
                ToolGlyph("arrow.clockwise", app.t("重读缓存", "Reload cache"), action: reload)
            }
            if signals.isEmpty {
                Text(emptyLabel)
                    .foregroundStyle(Aizuri.secondary).frame(maxWidth: .infinity, minHeight: 126)
            } else {
                VStack(spacing: 7) {
                    ForEach(signals) { row in rowView(row) }
                    GeometryReader { bounds in
                        // Match the centers of the 24 tiles, including the 3 pt gutters.
                        let pitch = (bounds.size.width + 3) / 24
                        ForEach([0, 6, 12, 18, 23], id: \.self) { hour in
                            Text(String(format: "%02d:00", hour)).fixedSize()
                                .position(x: (CGFloat(hour) + 0.5) * pitch - 1.5, y: bounds.size.height / 2)
                        }
                    }
                    .frame(height: 15).font(.caption).monospacedDigit().foregroundStyle(Aizuri.secondary)
                    .padding(.leading, 153).padding(.trailing, 52)
                }
            }
            if !unavailable.isEmpty {
                Text(app.t("暂不可用 · ", "Unavailable · ") + unavailable.joined(separator: ", "))
                    .font(.caption).foregroundStyle(Aizuri.warning).fixedSize(horizontal: false, vertical: true)
            }
            if !signals.isEmpty && signals.allSatisfy({ $0.count == 0 }) {
                Text(app.t("所选来源在这一天没有匹配的记录。", "No matching records for these sources on this day."))
                    .font(.callout).foregroundStyle(Aizuri.secondary)
            }
        }.padding(.horizontal, 20).padding(.vertical, 16).modifier(BriefingSurface())
    }

    private func rowView(_ row: DaySignal) -> some View {
        let peak = max(1, row.hours.max() ?? 0)
        let crest = row.hours.firstIndex(of: peak)
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                ConnectorLogo(id: row.id, size: 17)
                Text(row.title(app.english)).font(.callout).lineLimit(1).minimumScaleFactor(0.85)
            }.frame(width: 145, alignment: .leading).help(DaySignal.basis(row.id, english: app.english))
            HStack(spacing: 3) {
                ForEach(row.hours.indices, id: \.self) { h in
                    let count = row.hours[h]
                    let tile = RoundedRectangle(cornerRadius: 2)
                    tile.fill(Aizuri.heat(count, peak: peak, dark: scheme == .dark))
                        .frame(height: 20)
                        .overlay {
                            if h == crest {
                                Circle().fill(Aizuri.seal).frame(width: 6, height: 6)
                                    .background(Circle().fill(Aizuri.daylight).padding(-1.5))
                                    .accessibilityHidden(true)
                            }
                            if hoverHour == h || contrast == .increased {
                                tile.strokeBorder(Aizuri.ink, lineWidth: hoverHour == h ? 2 : 0.75)
                            }
                        }
                        .onHover { over in hoverHour = over ? h : nil }
                        .help(row.title(app.english) + String(format: " · %02d:00 · %d", h, count))
                        .accessibilityLabel(row.title(app.english) + String(format: " · %02d:00 · %d", h, count))
                }
            }
            Text(String(hoverHour.map { row.hours[$0] } ?? row.count)).font(
                .system(size: 13, weight: .medium)
            )
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(width: 44, alignment: .trailing)
        }
    }
}
