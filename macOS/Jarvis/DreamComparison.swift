import Foundation
import SwiftUI

/// Read-only artifacts produced by the replay. These do not participate in
/// Dreaming or mutate the active memory library.
struct DreamComparisonData: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let category: String
        let title: String
        let body: String
        let isPrivate: Bool

        enum CodingKeys: String, CodingKey {
            case category, title, body
            case isPrivate = "private"
        }
    }
    struct Run: Decodable, Sendable {
        let days: Int
        let events: Int
        let links: Int
        let held: Int
        let pages: Int
        let todos: [String]
        let records: [Entry]
        let start: String?
        let endExclusive: String?

        func period(english: Bool) -> String? {
            let parser = ISO8601DateFormatter()
            func date(_ value: String) -> Date? {
                parser.formatOptions = [.withInternetDateTime]
                if let result = parser.date(from: value) { return result }
                parser.formatOptions.insert(.withFractionalSeconds)
                return parser.date(from: value)
            }
            guard let start, let endExclusive, let a = date(start), let b = date(endExclusive), a < b else {
                return nil
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: english ? "en_US" : "zh_CN")
            formatter.timeZone = .current
            let end = b.addingTimeInterval(-0.001)
            let sameYear = Calendar.current.isDate(a, equalTo: end, toGranularity: .year)
            formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
            return formatter.string(from: a) + " – " + formatter.string(from: end)
        }

        func count(_ category: MemoryCategory?) -> Int {
            guard let category else { return todos.count }
            return records.lazy.filter { $0.category == category.rawValue }.count
        }

        func rows(_ category: MemoryCategory?, query: String) -> [Entry] {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if let category {
                return records.filter {
                    $0.category == category.rawValue
                        && (term.isEmpty || $0.title.localizedCaseInsensitiveContains(term)
                            || $0.body.localizedCaseInsensitiveContains(term))
                }
            }
            return todos.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) }
                .map { Entry(category: "todo", title: $0, body: "", isPrivate: false) }
        }
    }

    let short: Run
    let long: Run

    static func file(home: URL, day: Date) -> URL {
        DreamShowcase.file(home).deletingLastPathComponent()
            .appendingPathComponent("replay-" + DreamHistory.stamp(day) + "-compare.json")
    }
    static func read(_ file: URL) throws -> Self {
        let payload = try LocalConnector.read(file, max: 8 * 1024 * 1024)
        let data = try JSONDecoder().decode(Self.self, from: payload)
        guard data.short.days == 7, data.long.days == 30 else { throw CocoaError(.fileReadCorruptFile) }
        for run in [data.short, data.long] {
            guard run.events >= 0, run.links >= 0, run.pages >= 0, (0...run.events).contains(run.held),
                run.records.allSatisfy({ MemoryCategory(rawValue: $0.category) != nil })
            else { throw CocoaError(.fileReadCorruptFile) }
        }
        return data
    }
}

struct DreamComparison: View {
    let home: URL
    let day: Date
    let english: Bool
    @Environment(\.deskDismiss) private var dismiss
    @State private var data: DreamComparisonData?
    @State private var failed = false
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private var url: URL { DreamComparisonData.file(home: home, day: day) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(deskIcon: "rectangle.split.2x1").font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 40, height: 40)
                    .background(
                        LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("首次追溯对比", "First review comparison"))
                        .deskFont(.system(size: 21, weight: .semibold, design: .rounded)).accessibilityAddTraits(
                            .isHeader)
                    Text(t("回放验收", "Replay") + "  ·  " + DreamHistory.stamp(day))
                        .deskFont(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Label(t("本机只读快照", "Read-only local snapshot"), deskIcon: "lock")
                    .deskFont(.callout).foregroundStyle(.secondary)
                Button(t("完成", "Done")) { dismiss() }
                    .buttonStyle(QuietPill(compact: true)).keyboardShortcut(.defaultAction)
            }
            if let data {
                DreamComparisonPanel(data: data, english: english)
            } else if failed {
                ContentUnavailableView(
                    t("无法读取对比快照", "Comparison unavailable"), deskIcon: "doc.questionmark",
                    description: Text(t("请检查该日的回放文件是否完整。", "Check the replay file for this date."))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(22).frame(width: 824, height: 566).sheetTint(.indigo)
        .task(id: url) {
            let file = url
            data = nil
            failed = false
            let snapshot = await Task.detached(priority: .userInitiated) {
                try? DreamComparisonData.read(file)
            }.value
            guard !Task.isCancelled else { return }
            data = snapshot
            failed = snapshot == nil
        }
    }
}

struct DreamComparisonPanel: View {
    let data: DreamComparisonData
    let english: Bool
    @State var length = 30
    @State var category: MemoryCategory? = .people
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme
    private let shortInk = Color.blue
    private let longInk = Color.indigo
    private var ink: Color { length == 7 ? shortInk : longInk }
    private var run: DreamComparisonData.Run { length == 7 ? data.short : data.long }
    private func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    private func days(_ value: Int) -> String { english ? "\(value) days" : "\(value) 天" }
    private func title(_ type: MemoryCategory?) -> String { type?.name(english) ?? t("待办", "To-dos") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                summary(data.short, color: shortInk)
                summary(data.long, color: longInk)
            }
            HStack(alignment: .top, spacing: 18) {
                categories
                Divider()
                records
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Text(
                t(
                    "未整理的事件只在本地建了索引。实际用量请查看 Codex 账户。",
                    "Unprocessed events remain indexed locally. Check Codex for actual usage."
                )
            ).deskFont(.caption).foregroundStyle(.secondary)
        }
    }

    private func summary(_ report: DreamComparisonData.Run, color: Color) -> some View {
        let selected = length == report.days
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button {
            length = report.days
        } label: {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 9) {
                    Image(deskIcon: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .medium)).foregroundStyle(selected ? color : Color.secondary)
                        .accessibilityHidden(true)
                    Text(days(report.days)).deskFont(.system(size: 17, weight: .semibold, design: .rounded))
                    Spacer(minLength: 2)
                    if let period = report.period(english: english) {
                        Text(verbatim: period).deskFont(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                HStack(spacing: 2) {
                    metric(report.events, t("事件", "Events"))
                    metric(report.records.count, t("记忆", "Memories"))
                    metric(report.links, t("关联", "Links"))
                    metric(report.todos.count, t("待办", "To-dos"))
                    metric(report.held, t("未整理", "Held"), alert: report.held > 0)
                }
            }
            .padding(14)
            .background(
                LinearGradient(
                    colors: [color.opacity(selected ? 0.15 : 0.06), color.opacity(selected ? 0.045 : 0.012)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), in: shape
            )
            .overlay(
                shape.strokeBorder(
                    selected ? color.opacity(0.82) : .primary.opacity(0.1), lineWidth: selected ? 1.4 : 1)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("comparison.days.\(report.days)")
    }

    private func metric(_ n: Int, _ label: String, alert: Bool = false) -> some View {
        VStack(spacing: 3) {
            Text(verbatim: String(n)).deskFont(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.68)
                .foregroundStyle(alert ? (scheme == .dark ? Color.orange : Color.brown) : Color.primary)
            Text(label).deskFont(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity)
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(t("分类", "Category"))
                Spacer()
                Text(days(7)).frame(width: 44)
                Text(days(30)).frame(width: 46)
            }.deskFont(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 28)
            ForEach(MemoryCategory.allCases) { type in group(type) }
            Divider().padding(.vertical, 3)
            group(nil)
        }.frame(width: 218)
    }

    private func group(_ type: MemoryCategory?) -> some View {
        let selected = category == type
        return Button {
            category = type
            query = ""
        } label: {
            HStack(spacing: 4) {
                Image(deskIcon: type?.icon ?? "checklist").foregroundStyle(type?.color ?? .secondary)
                    .frame(width: 18).padding(.trailing, 3)
                Text(title(type)).lineLimit(1).fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
                Text("\(data.short.count(type))").frame(width: 44)
                    .foregroundStyle(length == 7 ? .primary : .secondary)
                Text("\(data.long.count(type))").frame(width: 46)
                    .foregroundStyle(length == 30 ? .primary : .secondary)
            }
            .monospacedDigit().padding(.horizontal, 10).frame(height: 36)
            .background(ink.opacity(selected ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var records: some View {
        let rows = run.rows(category, query: query)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text(title(category)).deskFont(.headline)
                Text(days(length) + "  ·  " + String(rows.count)).deskFont(.callout).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 7) {
                    Image(deskIcon: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(t("搜索本类内容", "Search this category"), text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(deskIcon: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(t("清空搜索", "Clear search"))
                    }
                }.padding(.horizontal, 11).frame(width: 205, height: 30).background(
                    .primary.opacity(0.055), in: Capsule())
                    .deskSearchRegion()
            }
            if rows.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? t("该范围内暂无记录", "No records in this range") : t("未找到匹配项", "No matches"),
                    deskIcon: query.isEmpty ? "tray" : "magnifyingglass")
            } else {
                DeskScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(rows.indices, id: \.self) { index in
                            entry(rows[index])
                        }
                    }.padding(.trailing, 3)
                }.deskScrollGutters(18)
                .id("\(length)-\(category?.rawValue ?? "todo")-\(query)")
            }
        }
    }

    private func entry(_ row: DreamComparisonData.Entry) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if row.isPrivate {
                    Image(deskIcon: "lock.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(t("私密", "Private"))
                }
                Text(verbatim: row.title).deskFont(.system(size: 14, weight: .semibold))
            }
            if !row.body.isEmpty {
                Text(verbatim: row.body).lineSpacing(3).foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}
