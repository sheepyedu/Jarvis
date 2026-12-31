import Foundation
import SwiftUI

/// Daily counts are derived locally, when the Claude connector is authorized.
/// No prompts, completions, tokens of authentication or transcripts are retained.
enum ClaudeConsumption {
    struct Entry: Decodable {
        struct Message: Decodable {
            let id: String?
            let usage: [String: Int]?
            enum Keys: String, CodingKey { case id, usage }
            struct Field: CodingKey {
                var stringValue: String
                var intValue: Int? { nil }
                init?(intValue: Int) { return nil }
                init?(stringValue: String) { self.stringValue = stringValue }
            }
            init(from decoder: Decoder) throws {
                let root = try decoder.container(keyedBy: Keys.self)
                id = try? root.decode(String.self, forKey: .id)
                var values: [String: Int] = [:]
                if let usage = try? root.nestedContainer(keyedBy: Field.self, forKey: .usage) {
                    for key in [
                        "input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens",
                    ] {
                        if let field = Field(stringValue: key),
                            let count = try? usage.decode(Int.self, forKey: field), count >= 0, count <= 100_000_000
                        {
                            values[key] = count
                        }
                    }
                }
                usage = values.isEmpty ? nil : values
            }
        }
        let type: String
        let timestamp: String
        let message: Message?
    }

    struct Report: Sendable {
        var day: Date
        var values: [String: Int]
        var partial: Bool
        var total: Int { values.values.reduce(0, +) }
    }
    static func totals(root: URL, now: Date) -> Int? { report(root: root, now: now)?.total }
    static func report(root: URL, now: Date) -> Report? {
        let fm = FileManager.default
        let start = Calendar.current.startOfDay(for: now)
        var partial = false
        guard fm.isReadableFile(atPath: root.path),
            let walker = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    partial = true
                    return true
                })
        else { return nil }
        let plain = ISO8601DateFormatter()
        let precise = ISO8601DateFormatter()
        precise.formatOptions.insert(.withFractionalSeconds)
        let codec = JSONDecoder()
        var counts = [String: [String: Int]]()
        func consume(_ bytes: Data) {
            guard !bytes.isEmpty else { return }
            guard let event = try? codec.decode(Entry.self, from: bytes) else {
                partial = true
                return
            }
            guard event.type == "assistant" else { return }
            guard let at = precise.date(from: event.timestamp) ?? plain.date(from: event.timestamp) else {
                partial = true
                return
            }
            guard at >= start, at <= now else { return }
            guard let msg = event.message, let id = msg.id, !id.isEmpty, let usage = msg.usage else {
                partial = true
                return
            }
            counts[id, default: [:]].merge(usage, uniquingKeysWith: max)
        }
        for case let file as URL in walker {
            if Task.isCancelled { return nil }
            guard file.pathExtension == "jsonl",
                let attrs = try? file.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
                ]),
                attrs.isSymbolicLink != true, attrs.isRegularFile == true,
                (attrs.contentModificationDate ?? .distantPast) >= start
            else { continue }
            guard let handle = try? FileHandle(forReadingFrom: file) else {
                partial = true
                continue
            }
            defer { try? handle.close() }
            var remainder = Data()
            var skipping = false
            while !Task.isCancelled {
                let block: Data
                do {
                    guard let bytes = try handle.read(upToCount: 131072), !bytes.isEmpty else { break }
                    block = bytes
                } catch {
                    partial = true
                    skipping = true
                    break
                }
                for byteRange in block.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
                    if byteRange.offset > 0 {
                        if !skipping { consume(remainder) } else { partial = true }
                        remainder.removeAll(keepingCapacity: true)
                        skipping = false
                    }
                    if !skipping && remainder.count + byteRange.element.count <= 4_000_000 {
                        remainder.append(byteRange.element)
                    } else {
                        skipping = true
                    }
                }
            }
            if !skipping { consume(remainder) } else { partial = true }
        }
        guard !Task.isCancelled, !partial || !counts.isEmpty else { return nil }
        var total = [String: Int]()
        for values in counts.values { total.merge(values, uniquingKeysWith: +) }
        return Report(day: start, values: total, partial: partial)
    }
}

extension WorkLimit {
    // A provider can repeat a window id in several model groups.
    static func heading(_ rows:[WorkLimit], at index:Int) -> String? {
        guard rows.indices.contains(index), let group=rows[index].group, !group.isEmpty,
              index == 0 || rows[index-1].group != group else { return nil }
        return group
    }
}

struct AgentUsageRow: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var meter = WorkDiscovery.shared
    @AppStorage("jarvis.claude.usageOnly") private var countOnly = false
    let agent: WorkAgent
    let account: WorkAccount
    private func caption(_ limit: WorkLimit) -> String {
        let window: String
        switch limit.minutes {
        case 10080: window = app.t("周", "Week")
        case 300: window = app.t("5 小时", "5 hours")
        case 1440: window = app.t("每天", "Daily")
        default: window = limit.minutes == 0 ? limit.id + app.t(" · 周期未提供", " · Period unavailable") : "\(limit.minutes) min"
        }
        if agent == .antigravity && limit.group?.isEmpty != false && window != limit.id {
            return limit.id + " · " + window
        }
        return window
    }
    var body: some View {
        let limits =
            account.limits.filter { ($0.reset ?? .distantFuture) > Date() }
            + (agent == .claude ? meter.claudeLimits.filter { ($0.reset ?? .distantFuture) > Date() } : [])
        VStack(alignment: .leading, spacing: 7) {
            ForEach(limits.indices,id:\.self) { index in
                let bucket=limits[index]
                if let heading=WorkLimit.heading(limits,at:index) {
                    Text(verbatim:heading).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
                }
                HStack(spacing: 9) {
                    Text(verbatim:caption(bucket)).fixedSize(horizontal:false,vertical:true).frame(maxWidth:164, alignment: .leading)
                    ProgressView(value: bucket.remaining).tint(bucket.remaining < 0.15 ? .orange : app.accent)
                    Text(bucket.remaining, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                    if let date = bucket.reset {
                        Text(
                            app.t("重置 ", "Resets ")
                                + date.formatted(
                                    Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale))
                        )
                        .lineLimit(1).foregroundStyle(.secondary)
                    }
                }
            }
            if let credit = account.credits {
                Text(app.t("剩余额度 ", "Credits left ") + credit).monospacedDigit()
            } else if account.unlimited {
                Text(app.t("不限额度", "Unlimited credits"))
            }
            if agent == .claude {
                if let report = meter.consumption, Calendar.current.isDateInToday(report.day),
                    WorkDiscovery.countUsage
                {
                    DisclosureGroup {
                        HStack(spacing: 12) {
                            Text(app.t("输入 ", "Input ") + (report.values["input_tokens"] ?? 0).formatted())
                            Text(app.t("输出 ", "Output ") + (report.values["output_tokens"] ?? 0).formatted())
                            Text(
                                app.t("缓存读 ", "Cache read ")
                                    + (report.values["cache_read_input_tokens"] ?? 0).formatted())
                            Text(
                                app.t("缓存写 ", "Cache write ")
                                    + (report.values["cache_creation_input_tokens"] ?? 0).formatted())
                        }.monospacedDigit()
                    } label: {
                        Text(
                            app.t("本机今日用量 ", "Local usage today ") + report.total.formatted() + " tokens"
                                + app.t("（含缓存）", " (including cache)")
                        ).monospacedDigit()
                    }
                    if report.partial {
                        Text(app.t("部分记录无法读取", "Some records could not be read")).foregroundStyle(.orange)
                    }
                } else if !meter.checking {
                    Text(app.t("本机今日用量不可用", "Local usage unavailable today")).foregroundStyle(.secondary)
                }
                if !WorkMemoryGrant.enabled.contains("claude") {
                    Toggle(
                        app.t("仅读取本机 Claude 用量，不同步聊天", "Read local Claude usage without syncing chats"),
                        isOn: $countOnly
                    ).toggleStyle(.checkbox).onChange(of: countOnly) { _, _ in Task { await meter.refresh() } }
                }
            }
            if limits.isEmpty && !account.unlimited && account.credits == nil {
                Text(app.t("客户端未返回剩余额度", "Remaining quota not reported by the client")).foregroundStyle(.secondary)
            }
        }.deskFont(.caption).padding(.leading, 25).frame(maxWidth: .infinity, alignment: .leading)
    }
}
