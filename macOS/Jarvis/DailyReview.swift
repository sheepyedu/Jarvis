import SwiftUI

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
