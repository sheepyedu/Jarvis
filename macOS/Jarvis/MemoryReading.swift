import SwiftUI

struct KnowledgeShelf: View {
    @EnvironmentObject private var app: JarvisStore
    let rows: [MemoryRecord]
    let index: TopicIndex
    let actions: TopicActions
    private let accent = MemoryPalette.knowledge

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 14, alignment: .top)], spacing: 14) {
            ForEach(rows) { row in
                note(row, links: index[row])
            }
        }.frame(maxWidth: .infinity)
    }

    private func note(_ row: MemoryRecord, links: [MemoryRecord]) -> some View {
        let evidence = row.topicField(1) ?? row.topicField(3)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                TopicStateMenu(row: row, preview: actions.preview)
                TopicRankBadge(rank: row.topicRank)
                TopicFlags(row: row)
                Spacer()
                Text(row.formattedDate(app.english)).font(.system(size: 12).monospacedDigit()).foregroundStyle(MemoryPalette.muted)
            }
            Button {
                actions.open(row)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(row.title).font(.system(size: 16, weight: .semibold)).lineLimit(2).help(row.title)
                    if !row.body.isEmpty {
                        Text(row.readingBody).font(.system(size: 13.5)).foregroundStyle(MemoryPalette.muted)
                            .lineLimit(4).lineSpacing(4)
                    } else if let scope = row.topicField(0) {
                        Text(scope).lineLimit(2)
                    }
                    if let evidence {
                        HStack(spacing: 9) {
                            RoundedRectangle(cornerRadius: 2).fill(accent.opacity(0.65)).frame(width: 3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(
                                    row.topicField(1) == nil ? app.t("取舍原因", "Rationale") : app.t("证据与反例", "Evidence")
                                )
                                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Text(evidence).lineLimit(2).lineSpacing(2)
                            }
                        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !row.source.isEmpty || !links.isEmpty {
                Spacer(minLength: 2)
                Divider()
                HStack {
                    if !row.source.isEmpty {
                        Label(row.readingSource(app.english), systemImage: "bookmark").lineLimit(1).truncationMode(
                            .middle
                        )
                        .help(row.readingSource(app.english))
                    }
                    Spacer()
                    if !links.isEmpty {
                        Menu {
                            ForEach(links) { linked in
                                Button {
                                    actions.open(linked)
                                } label: {
                                    Label(linked.title, systemImage: linked.category.icon)
                                }
                            }
                        } label: {
                            Label(app.t("关联 \(links.count)", "\(links.count) linked"), systemImage: "link")
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
        }.padding(16).frame(maxHeight: .infinity, alignment: .top).modifier(TopicSurface(color: accent))
    }
}

struct LifeDates {
    let days: [Date]
    let months: [Date]
    let entries: [Date: [MemoryRecord]]
    let calendar: Calendar

    static func date(_ row: MemoryRecord) -> Date { row.occurred ?? row.updated }

    init(_ rows: [MemoryRecord], calendar: Calendar) {
        self.calendar = calendar
        let sorted = rows.sorted {
            let a = Self.date($0)
            let b = Self.date($1)
            return a == b ? $0.id.uuidString < $1.id.uuidString : a > b
        }
        entries = Dictionary(grouping: sorted) { calendar.startOfDay(for: Self.date($0)) }
        days = entries.keys.sorted(by: >)
        months = Set(days.compactMap { calendar.dateInterval(of: .month, for: $0)?.start }).sorted()
    }

    func cells(_ month: Date) -> [Date?] {
        guard let dates = calendar.range(of: .day, in: .month, for: month) else { return [] }
        let pad = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let leading = [Date?](repeating: nil, count: pad)
        return leading + dates.map { calendar.date(byAdding: .day, value: $0 - 1, to: month) }
    }
}

struct LifeJournal: View {
    @EnvironmentObject private var app: JarvisStore
    let rows: [MemoryRecord]
    let actions: TopicActions
    @State private var month: Date?
    @State private var day: Date?

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = app.locale
        calendar.firstWeekday = app.english ? 1 : 2
        return calendar
    }
    private let tint = MemoryCategory.life.illustrationTint

    var body: some View {
        let index = LifeDates(rows, calendar: calendar)
        if let current = index.months.last {
            let focus = month.flatMap { index.months.contains($0) ? $0 : nil }
            let active = focus ?? current
            let selected = day.flatMap { index.entries[$0] == nil ? nil : $0 }
            let visible =
                selected.map { [$0] }
                ?? index.days.filter {
                    focus == nil || index.calendar.isDate($0, equalTo: active, toGranularity: .month)
                }
            HStack(alignment: .top, spacing: 19) {
                monthGrid(index, active, selected)
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(visible, id: \.self) { date in
                        HStack(spacing: 9) {
                            Circle().fill(tint).frame(width: 7, height: 7)
                            Text(date, format: .dateTime.year().month().day().weekday())
                                .font(.system(size: 14, weight: .semibold))
                            Divider().frame(height: 12)
                            Text(String(index.entries[date]?.count ?? 0))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }.padding(.top, date == visible.first ? 3 : 11)
                        ForEach(index.entries[date] ?? []) { entry in
                            event(entry).padding(.leading, 15)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.onChange(of: index.days) { _, days in
                if let day, !days.contains(day) { self.day = nil }
                if let month, !index.months.contains(month) { self.month = nil }
            }
        }
    }

    private func monthGrid(_ index: LifeDates, _ active: Date, _ selected: Date?) -> some View {
        let months = index.months
        let position = months.firstIndex(of: active) ?? 0
        let names = calendar.veryShortStandaloneWeekdaySymbols
        let cells = index.cells(active)
        return VStack(spacing: 13) {
            HStack(spacing: 8) {
                Text(active, format: .dateTime.year().month(.wide)).font(.headline)
                Spacer()
                ForEach([-1, 1], id: \.self) { step in
                    let target = position + step
                    Button {
                        guard months.indices.contains(target) else { return }
                        day = nil
                        month = months[target]
                    } label: {
                        Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                            .frame(width: 19, height: 21).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!months.indices.contains(target))
                        .help(
                            step < 0
                                ? app.t("上一个有记录的月份", "Previous month with entries")
                                : app.t("下一个有记录的月份", "Next month with entries"))
                }
            }.padding(.horizontal, 5)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 7), spacing: 4) {
                ForEach(0..<7, id: \.self) { slot in
                    Text(names[(slot + calendar.firstWeekday - 1) % 7]).font(.caption).foregroundStyle(.secondary)
                        .padding(.bottom, 5)
                }
                ForEach(cells.indices, id: \.self) { slot in
                    if let date = cells[slot] {
                        dayCell(date, count: index.entries[date]?.count ?? 0, selected: date == selected)
                    } else {
                        Color.clear.frame(height: 29)
                    }
                }
            }
            Divider()
            HStack {
                Button {
                    day = nil
                    month = nil
                } label: {
                    Label(app.t("全部日期", "All dates"), systemImage: "calendar")
                }.buttonStyle(.plain).disabled(month == nil && day == nil)
                Spacer()
                Text(app.t("\(index.days.count) 天", index.days.count == 1 ? "1 day" : "\(index.days.count) days"))
                    .foregroundStyle(.secondary)
            }.font(.callout).padding(.horizontal, 4)
        }.padding(15).frame(width: 254).modifier(MemoryPanel(radius: 18))
    }

    private func dayCell(_ date: Date, count: Int, selected: Bool) -> some View {
        Button {
            if selected { day = nil } else { day = date }
        } label: {
            VStack(spacing: 2) {
                Text(String(calendar.component(.day, from: date)))
                    .font(.system(size: 12.5, weight: count > 0 ? .semibold : .regular, design: .rounded))
                Circle().fill(tint.opacity(count == 0 ? 0 : 1)).frame(width: 4, height: 4)
            }
            .frame(width: 28, height: 29)
            .background(tint.opacity(selected ? 0.24 : count > 0 ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(count == 0)
            .accessibilityLabel(Text(date, format: .dateTime.year().month().day()))
            .accessibilityValue(app.t("\(count) 条记录", count == 1 ? "1 entry" : "\(count) entries"))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func event(_ row: MemoryRecord) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                TopicStateMenu(row: row, preview: actions.preview)
                TopicFlags(row: row)
                Spacer()
                if row.occurred == nil { Text(app.t("更新于", "Updated")) }
                Text(LifeDates.date(row), format: .dateTime.hour().minute())
            }.font(.callout).foregroundStyle(.secondary)
            Button {
                actions.open(row)
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    Text(row.title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                    if !row.body.isEmpty { Text(row.readingBody).lineLimit(3).lineSpacing(3) }
                    if let setting = row.topicField(2) ?? row.topicField(0) {
                        Label(setting, systemImage: row.topicField(2) == nil ? "leaf" : "mappin.and.ellipse")
                            .font(.callout).lineLimit(1).foregroundStyle(.secondary)
                    }
                    if let frequency = row.topicField(1) {
                        Label(frequency, systemImage: "repeat").font(.callout).lineLimit(1).foregroundStyle(
                            .secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(15).modifier(TopicSurface(color: tint))
    }
}
