import JarvisMobileCore
import SwiftUI

struct MobileReviewView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var date = Date()
    @State private var report: MobileDailyReview?
    @State private var failed = false
    private struct Query: Equatable { let day: Date; let online: Bool }
    private var page: MobileDailyReview? {
        if Calendar.current.isDateInToday(date) { return app.data.dailyReview ?? report }
        return report
    }
    private var hours: [Double] {
        let source = page?.hourlyActivity ?? []
        var totals = [Double](repeating: 0, count: 24)
        for (i, item) in source.enumerated() {
            if let counts = item["hours"]?.array {
                for (index, count) in counts.prefix(24).enumerated() { totals[index] += count.double ?? 0 }
            } else if i < 24 {
                totals[i] += item.double ?? 0
            }
        }
        return totals
    }
    var body: some View {
        ScrollPage {
            VStack(spacing: 0) {
                HStack {
                    GlyphButton("chevron.left", app.t("前一天", "Previous day"), floating: true) { change(-1) }
                    Spacer()
                    DatePicker(app.t("复盘日期", "Review date"), selection: $date, in: ...Date(), displayedComponents: .date).labelsHidden()
                    Spacer()
                    GlyphButton("chevron.right", app.t("后一天", "Next day"), floating: true) { change(1) }
                        .disabled(Calendar.current.isDateInToday(date))
                }
                BriefingDusk().frame(height: 116).clipShape(.rect(cornerRadius: 18))
            }.tourTarget(3)
            if failed {
                Text(app.t("暂时无法读取这一天的复盘。", "Couldn’t load the report for this day.")).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text(app.t("活动分布", "Activity")).font(.headline)
                    Spacer()
                    BriefingThreads().frame(width: 100, height: 30)
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                    .init(color: .black, location: 0.82), .init(color: .clear, location: 1),
                                ], startPoint: .leading, endPoint: .trailing)
                        }
                }
                chart
                HStack {
                    ForEach(["00", "06", "12", "18", "24"], id: \.self) { value in
                        Text(value)
                        if value != "24" { Spacer() }
                    }
                }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Label(app.t("完成待办", "Completed"), systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    Text("\(page?.completedTodos.count ?? 0)").bold()
                    Spacer()
                    Label(app.t("更新记忆", "Memories"), systemImage: "square.stack.3d.up").foregroundStyle(.secondary)
                    Text("\(app.data.memories.filter { Calendar.current.isDate($0.updated,inSameDayAs:date) }.count)")
                        .bold()
                }.font(.subheadline)
            }.tile()
            card(app.t("今日复盘", "Daily report"), "sun.horizon", .orange, page?.dailySummary)
            card(app.t("本周回顾", "Weekly report"), "calendar", .indigo, page?.weeklySummary)
            if let completed = page?.completedTodos, !completed.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text(app.t("已完成", "Completed")).font(.headline)
                    ForEach(completed) { todo in
                        Label(todo.text, systemImage: "checkmark.circle.fill").font(.subheadline)
                    }
                }.tile()
            }
        }.task(id: Query(day: date, online: app.online)) {
            report = nil
            failed = false
            guard app.online, let link = app.transport,
                  !Calendar.current.isDateInToday(date) || (!app.demo && app.data.dailyReview == nil) else { return }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            do {
                let reply = try await link.request(op: "review.get", body: ["date_iso": .string(f.string(from: date))])
                if !Task.isCancelled { report = try JSONValue.object(reply.body).decode(MobileDailyReview.self) }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
    private var chart: some View {
        let values = hours
        let largest = max(1, values.max() ?? 0)
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(values.indices, id: \.self) { hour in
                let value = values[hour]
                Capsule().fill(
                    LinearGradient(
                        colors: [app.accent.opacity(0.9), .indigo.opacity(0.46)], startPoint: .top, endPoint: .bottom)
                )
                .frame(height: max(3, 78 * value / largest)).opacity(value > 0 ? 1 : 0.25)
                .accessibilityLabel("\(hour) h · \(Int(value))")
            }
        }.frame(height: 78, alignment: .bottom)
    }
    private func card(_ title: String, _ icon: String, _ tint: Color, _ text: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BriefingGlyph(symbol: icon, color: tint)
                Text(title).font(.headline)
            }
            if let text, !text.isEmpty {
                RichReply(text: text).font(.subheadline)
            } else {
                Text(app.t("还没有生成报告。", "No report yet.")).foregroundStyle(.secondary)
            }
        }.tile()
    }
    private func change(_ n: Int) {
        date = min(Date(), Calendar.current.date(byAdding: .day, value: n, to: date) ?? Date())
    }
}
