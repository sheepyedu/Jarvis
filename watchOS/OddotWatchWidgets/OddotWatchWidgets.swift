import SwiftUI
import WidgetKit

// MARK: - Complication Timeline Entry

struct OddotWatchWidgetEntry: TimelineEntry {
    let date: Date
    let todayCount: Int
    let openCount: Int
    let doneTodayCount: Int
    let topTodos: [WatchTodoItem]
    var hasSnapshot = true
}

struct OddotWatchWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> OddotWatchWidgetEntry {
        OddotWatchWidgetEntry(
            date: Date(),
            todayCount: 2,
            openCount: 5,
            doneTodayCount: 3,
            topTodos: [
                WatchTodoItem(id: UUID(), title: "确认产品方案评审", dueAt: Date(), priority: true),
                WatchTodoItem(id: UUID(), title: "回复客户邮件", dueAt: Date()),
            ]
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (OddotWatchWidgetEntry) -> Void) {
        DispatchQueue.global(qos: .utility).async { completion(loadEntry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OddotWatchWidgetEntry>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let entry = loadEntry()
            completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(900))))
        }
    }

    private func loadEntry() -> OddotWatchWidgetEntry {
        let now = Date()
        let resolution = WatchContainerResolver.resolve()
        let snapshotURL = WatchSyncContract.todoSnapshotURL(in: resolution.documentsURL)
        if let snapshot = WatchTodoSyncEngine.readSnapshot(at: snapshotURL) {
            let open = snapshot.items.filter { !$0.isCompleted }
            let today = open.filter { $0.isDueTodayOrOverdue(now: now) }
            let preview = today.isEmpty ? Array(open.prefix(3)) : Array(today.prefix(3))
            return OddotWatchWidgetEntry(
                date: now,
                todayCount: today.count,
                openCount: open.count,
                doneTodayCount: snapshot.completedTodayCount,
                topTodos: preview
            )
        }
        return OddotWatchWidgetEntry(
            date: now,
            todayCount: 0,
            openCount: 0,
            doneTodayCount: 0,
            topTodos: [], hasSnapshot: false
        )
    }
}

// MARK: - 1. One-Tap Record Complication (Replaces Just Press Record Watch Face Shortcut)

struct OddotRecordComplicationView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "waveform")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.red)
                }
            case .accessoryCorner:
                Image(systemName: "waveform")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.red)
                    .widgetLabel("Pulse")
            case .accessoryInline:
                Label("Oddot Pulse 录音", systemImage: "waveform")
            default:
                HStack(spacing: 8) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Oddot Pulse")
                            .font(.headline)
                        Text("过滤静音 · 同步 iCloud")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .widgetURL(URL(string: "oddotpulse://record/start"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct OddotRecordComplication: Widget {
    let kind = "OddotRecordComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OddotWatchWidgetProvider()) { _ in
            OddotRecordComplicationView()
        }
        .configurationDisplayName("Oddot Pulse 一键录音")
        .description("轻点直接启动抗打断交流人声过滤录音并同步至 Mac。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular,
        ])
    }
}

// MARK: - 2. Todos Glance Complication (Smart Stack & Watch Face)

struct OddotTodosComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OddotWatchWidgetEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text(entry.hasSnapshot ? "\(entry.todayCount > 0 ? entry.todayCount : entry.openCount)" : "–")
                            .font(.system(.title3, design: .rounded).weight(.bold))
                            .monospacedDigit()
                        Text("待办")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
            case .accessoryCorner:
                Text(entry.hasSnapshot ? "\(entry.todayCount > 0 ? entry.todayCount : entry.openCount)" : "–")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .widgetLabel {
                        Text(entry.todayCount > 0 ? "今日待办" : "未完成待办")
                    }
            case .accessoryInline:
                if let first = entry.topTodos.first {
                    Label(first.title, systemImage: "checkmark.circle")
                } else {
                    Label(entry.hasSnapshot ? "待办已完成" : "等待同步", systemImage: entry.hasSnapshot ? "checkmark.circle.fill" : "icloud")
                }
            default:
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Label("Oddot 待办", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.teal)
                        Spacer()
                        Text(entry.hasSnapshot ? "\(entry.todayCount)/\(entry.openCount)" : "–")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if entry.topTodos.isEmpty {
                        Text(entry.hasSnapshot ? "今日暂无到期事项" : "等待 Mac 同步")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(entry.topTodos.prefix(2)) { item in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(item.isOverdue() ? .red : (item.priority ? .orange : .teal))
                                    .frame(width: 5, height: 5)
                                Text(item.title)
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .privacySensitive()
        .widgetURL(URL(string: "oddotpulse://todos"))
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct OddotTodosComplication: Widget {
    let kind = "OddotTodosComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: OddotWatchWidgetProvider()) { entry in
            OddotTodosComplicationView(entry: entry)
        }
        .configurationDisplayName("Oddot Pulse 待办")
        .description("在表盘和智能叠放中查看今日与未完成待办。")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular,
        ])
    }
}

@main
struct OddotWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        OddotRecordComplication()
        OddotTodosComplication()
    }
}
