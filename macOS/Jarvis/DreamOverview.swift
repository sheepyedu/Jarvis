import SwiftUI

extension DreamRuntime {
    var displayProgress: DreamLiveStatus? {
        let backlog = history.backgroundQueue?.count ?? 0
        let today = engine.clock()
        let stamp = DreamHistory.stamp(today)
        let delivered = history.dailyRevisions[stamp] != nil || history.reviewCoverage?[stamp] != nil
        if var status = liveStatus {
            status.todayFirstReviewDelivered = status.todayFirstReviewDelivered || delivered
            status.backlogCount = history.backgroundQueue?.count ?? status.backlogCount
            return status
        }
        guard running != nil || backlog > 0 else { return nil }
        let review = running == DreamStage.review.rawValue
        let track: DreamTrack = running == nil || running == "background" ? .background :
            (review || running == "eveningPublish" ? .eveningPublish : .increment)
        let revising = review && engine.book.running.keys.contains { $0.kind == .review && engine.book.pages[$0] != nil }
        return DreamLiveStatus(track: track, stage: running ?? "queued",
            todayFirstReviewDelivered: delivered,
            revisingReview: revising, backlogCount: backlog)
    }
}

struct DreamProgressDetails: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var runtime = DreamRuntime.shared
    @State private var attempt: DreamCompletion.Ticket.Attempt?

    private var scanText: String? {
        let start = runtime.history.lastScanStartPending
        let end = runtime.history.lastScanEndPending
        guard start != nil || end != nil else { return nil }
        let first = start.map(String.init) ?? "—"
        let last = end.map(String.init) ?? "—"
        return app.t("扫描待处理（开始 → 结束） \(first) → \(last)", "Pending at scan start → end  \(first) → \(last)")
    }

    private func attemptText(_ row: DreamCompletion.Ticket.Attempt) -> String {
        let value = row.receiptStatus ?? row.result
        let reason: String
        switch value {
        case "missing_file", "missing_receipt": reason = app.t("缺少回执文件", "Missing receipt file")
        case "unreadable_or_corrupt": reason = app.t("回执不可读或已损坏", "Unreadable or corrupt receipt")
        case "invalid_json": reason = app.t("回执格式错误", "Invalid receipt JSON")
        case "invalid_receipt": reason = app.t("回执无效", "Invalid receipt")
        case "digest_mismatch": reason = app.t("回执摘要不匹配", "Receipt digest mismatch")
        case "validation_rejected": reason = app.t("应用校验未通过", "App validation rejected")
        case "provider_failed", "process_failed": reason = app.t("模型进程失败", "Model process failed")
        default: reason = value
        }
        var parts = [app.t("第 \(row.number) 次尝试", "Attempt \(row.number)")]
        if let start = row.startedAt {
            parts.append(start.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(app.locale)))
        }
        let duration = row.seconds.formatted(.number.precision(.fractionLength(0)))
        parts.append(app.t("\(duration) 秒", "\(duration) s"))
        parts.append(reason)
        if let code = row.exitCode { parts.append(app.t("退出码 \(code)", "Exit \(code)")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let progress = runtime.displayProgress
        let issue = runtime.running == nil ? runtime.issue : nil
        if progress != nil || scanText != nil || issue != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let progress {
                    Label(progress.summaryText(app.english), deskIcon: "clock.arrow.circlepath")
                        .deskFont(.callout.weight(.medium))
                    if !progress.todayFirstReviewDelivered && !progress.revisingReview {
                        Text(app.t("今日首版日报尚未交付", "Today’s first review is pending"))
                            .deskFont(.caption).foregroundStyle(.secondary)
                    }
                }
                if let scanText { Text(scanText).deskFont(.caption).foregroundStyle(.secondary) }
                if issue != nil, let attempt {
                    Text(attemptText(attempt)).deskFont(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
            }
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .task(id: [app.home.path, issue ?? ""]) {
                attempt = nil
                guard let issue else { return }
                let home = app.home
                let latest = await Task.detached(priority: .utility) {
                    DreamCompletion.latestAttempt(home: home, issue: issue)
                }.value
                if !Task.isCancelled { attempt = latest }
            }
        }
    }
}

extension DreamHistory {
    var baselineDays: Int? {
        guard let start = initialStart, let end = entries.first(where: { $0.stage == .initial })?.end, end > start
        else { return nil }
        return Int((end.timeIntervalSince(start) / 86400).rounded())
    }
}

/// Derive daily figures from stable event references. A reread, weekly summary
/// or historical extension must not multiply the count for the day it ran.
struct DreamDaySummary {
    let date: Date
    var bins = [Int](repeating: 0, count: 24)
    var sources = Set<String>()
    var events = 0
    var withheld = 0
    let moments: [TimelineEvent]
    let digest: String?
    let review: String?
    let message: DreamMessage?
    let historyDays: Int?
    init(history: DreamHistory, day: Date, calendar: Calendar = .current) {
        date = day
        let interval = calendar.dateInterval(of: .day, for: day)!
        func includes(_ t: Date) -> Bool { t >= interval.start && t < interval.end }
        for (ref, stamp) in history.seen where includes(stamp.at) {
            bins[calendar.component(.hour, from: stamp.at)] += 1
            events += 1
            if let source = stamp.source { sources.insert(source) }
            if history.heldRefs?.contains(ref) == true { withheld += 1 }
        }
        moments = TimelineEvent.summaries(history, day: day, calendar: calendar)
        let runs = history.entries.filter {
            includes($0.end.addingTimeInterval(-0.001)) && $0.auditKey != "history-70-v1"
        }
        let daily = runs.last { $0.stage == .daily && $0.finalPage != false }
        let incremental = runs.last { $0.stage == .increment && $0.count > 0 && $0.held != $0.count }
        digest = (daily ?? incremental)?.summary ?? moments.first?.detail
        review = runs.last { $0.stage == .review }?.summary
        message = history.messages.last { $0.resolved == nil && includes($0.at.addingTimeInterval(-0.001)) }
        historyDays = history.baselineDays
    }
}

/// Hourly local event volume, never an estimate of reading or work duration.
private struct DreamDayBars: View {
    let bins: [Int]
    let english: Bool
    var body: some View {
        let peak = Double(max(1, bins.max() ?? 1))
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(bins.indices, id: \.self) { hour in
                    let count = bins[hour]
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.indigo.opacity(0.86), .blue.opacity(0.48)], startPoint: .top,
                                endPoint: .bottom)
                        )
                        .opacity(count == 0 ? 0.16 : 1)
                        .frame(maxWidth: 8)
                        .frame(height: count == 0 ? 3 : 5 + CGFloat(58 * sqrt(Double(count) / peak)))
                        .help(String(format: "%02d:00  ·  %d", hour, count))
                }
            }.frame(height: 66, alignment: .bottom)
            HStack {
                Text("00")
                Spacer()
                Text("06")
                Spacer()
                Text("12")
                Spacer()
                Text("18")
                Spacer()
                Text("24")
            }
            .deskFont(.system(size: 10, design: .rounded)).monospacedDigit().foregroundStyle(.secondary)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(english ? "Recorded events per hour" : "每小时记录数量")
            .accessibilityValue(
                bins.enumerated().filter { $0.element > 0 }.map {
                    String(format: "%02d:00 %d", $0.offset, $0.element)
                }.joined(separator: ", "))
    }
}

struct DreamOverview: View {
    let snapshot: DreamDaySummary
    let openTimeline: () -> Void
    let openReview: () -> Void
    let reply: (DreamMessage) -> Void
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var library: MemoryStore
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var heading: String {
        Calendar.current.isDateInToday(snapshot.date) ? t("今日脉络", "Today at a glance") : t("当日脉络", "Day at a glance")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DreamProgressDetails()
            summary
            if snapshot.withheld > 0 {
                Label(
                    t(
                        "\(snapshot.withheld) 条记录仅保留本地索引，可在时间线核对。",
                        "\(snapshot.withheld) events were indexed locally only. See Timeline."),
                    deskIcon: "info.circle"
                )
                .deskFont(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            HStack(alignment: .top, spacing: 16) {
                highlights.frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 14) {
                    if let note = snapshot.message {
                        Button {
                            reply(note)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(t("待回应", "For you"), deskIcon: "bubble.left.fill").foregroundStyle(
                                        .indigo)
                                    Spacer()
                                    Image(deskIcon: "chevron.right").foregroundStyle(.tertiary)
                                }.deskFont(.callout.weight(.medium))
                                Text(note.title).deskFont(.headline).lineLimit(2)
                                Text(note.text).deskFont(.callout).lineSpacing(3).foregroundStyle(.secondary).lineLimit(3)
                            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.indigo.opacity(0.073), in: .rect(cornerRadius: 17)).contentShape(
                                    Rectangle())
                        }.buttonStyle(.plain)
                    }
                    libraryLinks
                }.frame(minWidth: 214, idealWidth: 250, maxWidth: 275)
            }
            if let review = snapshot.review {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Label(t("每日复盘", "Daily review"), deskIcon: DeskMode.review.icon).deskFont(.headline)
                        Spacer()
                        Button(t("阅读全文", "Read more"), action: openReview).buttonStyle(.borderless)
                    }
                    Text(review.replacingOccurrences(of: "## ", with: "").replacingOccurrences(of: "**", with: ""))
                        .lineSpacing(4).lineLimit(4).foregroundStyle(.secondary).textSelection(.enabled)
                }.padding(18).modifier(MemoryPanel(radius: 18))
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(heading).deskFont(.system(size: 20, weight: .semibold))
                    let body =
                        snapshot.digest
                        ?? (snapshot.events > 0
                            ? t("资料已收录，可以在时间线查看原始记录。", "Recorded events are available in Timeline.")
                            : t("这一天还没有整理记录。", "No events have been organized for this day."))
                    Text(body).deskFont(.body).foregroundStyle(.primary.opacity(0.84)).lineSpacing(4)
                        .lineLimit(expanded ? nil : 3).fixedSize(horizontal: false, vertical: true).textSelection(
                            .enabled)
                    if body.count > (app.english ? 170 : 65) {
                        Button(expanded ? t("收起", "Less") : t("展开", "Read more")) { expanded.toggle() }.buttonStyle(
                            .borderless
                        ).deskFont(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if snapshot.events > 0 {
                    DreamDayBars(bins: snapshot.bins, english: app.english).frame(width: 200)
                }
            }
            Divider().opacity(0.6)
            HStack(spacing: 22) {
                metric(snapshot.events, t("条记录", "events"))
                metric(snapshot.sources.count, t("个来源", "sources"))
                metric(snapshot.moments.count, t("个节点", "moments"))
                Spacer(minLength: 0)
                Button(action: openTimeline) {
                    Label(t("查看时间线", "Timeline"), deskIcon: "arrow.right").labelStyle(.titleAndIcon)
                }.buttonStyle(QuietPill(compact: true))
            }
        }.padding(20).background {
            let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
            shape.fill(
                LinearGradient(
                    colors: [
                        .indigo.opacity(scheme == .dark ? 0.21 : 0.09), .blue.opacity(0.045), .teal.opacity(0.07),
                    ], startPoint: .leading, endPoint: .bottomTrailing)
            )
            .overlay(shape.strokeBorder(Color.indigo.opacity(0.1)))
        }
    }
    private func metric(_ value: Int, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(value.formatted()).deskFont(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(label).deskFont(.callout).foregroundStyle(.secondary)
        }.lineLimit(1).minimumScaleFactor(0.78)
    }
    private var highlights: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(t("关键节点", "Key moments")).deskFont(.headline)
                Spacer()
                if snapshot.moments.count > 4 {
                    Button(t("查看全部", "See all"), action: openTimeline).buttonStyle(.borderless).deskFont(.callout)
                }
            }
            if snapshot.moments.isEmpty {
                Label(
                    t("暂无关键节点。整理后，最近发生的事会排在最前面。", "No key moments yet. After processing, you’ll see the most recent ones first."),
                    deskIcon: "clock"
                )
                .deskFont(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 85)
            } else {
                ForEach(snapshot.moments.prefix(4)) { moment in
                    Button(action: openTimeline) {
                        HStack(alignment: .top, spacing: 12) {
                            Text(moment.date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                                .deskFont(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.top, 1)
                            Circle().fill(.indigo.opacity(0.8)).frame(width: 7, height: 7).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(moment.title).deskFont(.body.weight(.medium)).lineLimit(2)
                                Text(moment.detail).deskFont(.callout).foregroundStyle(.secondary).lineLimit(2)
                                    .lineSpacing(2)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.padding(18).modifier(MemoryPanel(radius: 18))
    }

    private var libraryLinks: some View {
        VStack(spacing: 9) {
            HStack {
                Text(t("记忆库", "Memory")).deskFont(.headline)
                Spacer()
                if let days = snapshot.historyDays, days > 0 {
                    Text(t("时间线 \(days) 天", "\(days)-day timeline")).deskFont(.caption).foregroundStyle(.secondary)
                }
            }.padding(.bottom, 3)
            ForEach(MemoryCategory.allCases) { category in
                Button {
                    app.navigate(.topic(category))
                } label: {
                    HStack(spacing: 9) {
                        Image(deskIcon: category.icon).foregroundStyle(category.illustrationTint).frame(width: 19)
                        Text(category.name(app.english))
                        Spacer()
                        Text("\(library.records.filter{$0.category==category}.count)").monospacedDigit()
                            .foregroundStyle(.secondary)
                        Image(deskIcon: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }.frame(minHeight: 24).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(17).modifier(MemoryPanel(radius: 18))
    }
}
