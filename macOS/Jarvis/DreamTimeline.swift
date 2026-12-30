import SwiftUI

/// A moment belongs to the day of the event, even for weekly passes and late arrivals.
struct TimelineEvent: Identifiable {
    let id: String
    let date: Date
    let title: String
    let detail: String
    let sources: [String]
    let refs: [String]
    let raw: DreamEvidence?
    let stage: DreamStage?
    let replay: Bool

    init(_ row: DreamEvidence) {
        id = row.ref
        date = row.date
        title = row.title
        detail = row.text
        sources = [row.source]
        refs = [row.ref]
        raw = row
        stage = nil
        replay = false
    }

    init(_ moment: DreamMoment, in entry: DreamEntry) {
        id = moment.id.uuidString
        date = moment.at
        title = moment.title
        detail = moment.detail
        sources = moment.sources
        refs = moment.refs
        raw = nil
        stage = entry.stage
        replay = entry.replay
    }

    static func summaries(_ history: DreamHistory, day: Date, calendar: Calendar = .current) -> [Self] {
        guard let window = calendar.dateInterval(of: .day, for: day) else { return [] }
        var result: [Self] = []
        var seen = Set<UUID>()
        for entry in history.entries.reversed() {
            for moment in entry.moments
            where moment.at >= window.start && moment.at < window.end && seen.insert(moment.id).inserted {
                result.append(Self(moment, in: entry))
            }
        }
        return result.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    static func source(_ id: String, _ english: Bool) -> String {
        switch id {
        case "wechat": return english ? "WeChat" : "微信"
        case "audio": return english ? "Audio" : "录音"
        case "notes": return english ? "Journal" : "日记"
        case MaterialDream.source: return english ? "Materials" : "资料"
        case "todos": return english ? "To-dos" : "待办"
        case "jarvis": return "Jarvis"
        default:
            if let extra=ExtraSource.info(id) { return english ? extra.en:extra.zh }
            return (ConnectorAccount(id)?.info ?? ConnectorInfo.catalog.first { $0.id == id })?.title(english) ?? id
        }
    }

    @MainActor static func evidence(
        _ ref: String, history: DreamHistory, app: JarvisStore, selection: Set<String>? = nil
    ) async throws -> DreamEvidence {
        if let stamp = history.seen[ref], stamp.source == MaterialDream.source {
            guard app.homeAccess == .full,
                  let file = try await app.materials.store.dreamFiles().first(where: { MaterialDream.reference($0) == ref }),
                  MaterialDream.approved(file, history: history),
                  let row = await MaterialDream.evidence(file, store: app.materials.store),
                  DreamStamp.signature(row) == stamp.signature, app.homeAccess == .full,
                  app.materials.store.current([file.record]),
                  MaterialDream.approved(file, history: try DreamHistory.read(app.home))
            else { throw MemoryTools.Issue.unavailable }
            return row
        }
        var args: [String: Any] = ["ref": ref]
        if let date = history.seen[ref]?.at { args["day"] = DreamHistory.stamp(date) }
        let result = try await DreamingEngine.evidence(args, app: app, selection: selection, localDisplay: true)
        guard let rows = result["items"] as? [[String: Any]],
            let item = rows.first(where: { ($0["ref"] as? String) == ref }),
            let source = item["source"] as? String, let stamp = item["date"] as? String,
            let date = ISO8601DateFormatter().date(from: stamp), let title = item["title"] as? String,
            let text = item["text"] as? String
        else { throw MemoryTools.Issue.notFound }
        return DreamEvidence(
            ref: ref, source: source, date: date, title: title, text: text, mine: item["mine"] as? Bool)
    }
}

struct DreamTimeline: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var hub = ConnectorHub.shared
    let history: DreamHistory
    @Binding var day: Date

    @State private var raw = false
    @State private var query = ""
    @State private var source: String?
    @State private var limit = 30
    @State private var selected: TimelineEvent?
    @State private var reload = 0
    @State private var snapshot: Snapshot?
    @State private var failed: Window?

    init(history: DreamHistory, day: Binding<Date>, raw: Bool = false) {
        self.history = history
        _day = day
        _raw = State(initialValue: raw)
    }

    private struct Window: Equatable {
        let day: Date
        let scope: Set<String>
        let reload: Int
    }
    private struct Snapshot {
        let window: Window
        let rows: [TimelineEvent]
        let unavailable: [String]
    }

    private var start: Date { Calendar.current.startOfDay(for: day) }
    private var scope: Set<String> { Set(hub.items.filter(\.dreamEnabled).map(\.id)).union(["audio"]) }
    private var window: Window? {
        guard raw, app.homeAccess == .full else { return nil }
        return Window(day: start, scope: scope, reload: reload)
    }

    var body: some View {
        let batch = snapshot?.window == window ? snapshot : nil
        let events = raw ? (batch?.rows ?? []) : TimelineEvent.summaries(history, day: day)
        let sources = Set(events.flatMap(\.sources)).sorted()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = events.filter { event in
            if let source, sources.contains(source), !event.sources.contains(source) { return false }
            return term.isEmpty || (event.raw?.displayTitle(app.english) ?? event.title).localizedCaseInsensitiveContains(term)
                || (event.raw?.displayDetail(app.english) ?? event.detail).localizedCaseInsensitiveContains(term)
        }
        VStack(spacing: 11) {
            controls(sources, count: shown.count)
            if let unavailable = batch?.unavailable, !unavailable.isEmpty {
                let missing = unavailable.map { TimelineEvent.source($0, app.english) }.joined(separator: " · ")
                Label(
                    app.t("以下来源暂不可用  \(missing)", "Unavailable sources  \(missing)"),
                    systemImage: "exclamationmark.circle"
                )
                .lineLimit(1).help(missing).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if raw && app.homeAccess != .full {
                notice("lock", app.t("查看原始记录需要完整访问权限", "Full access is needed for source records"))
            } else if raw && failed == window {
                notice("exclamationmark.triangle", app.t("读取失败，请刷新重试", "Could not read this day. Refresh to retry."))
            } else if raw && batch == nil {
                ProgressView(app.t("正在读取当天记录", "Loading this day"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                if events.isEmpty {
                    notice(
                        raw ? "tray" : "calendar",
                        raw
                            ? app.t("这一天没有可读取的记录", "No available records for this day")
                            : app.t("这一天还没有整理出的事件", "No highlights for this day yet"))
                } else {
                    VStack(spacing: 12) {
                        Text(app.t("没有符合条件的事件", "No matching events")).foregroundStyle(.secondary)
                        Button(app.t("清除筛选", "Clear filters")) {
                            query = ""
                            source = nil
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                stream(shown)
            }
        }
        .task(id: window) { await read(window) }
        .onChange(of: start) { _, _ in reset() }
        .onChange(of: raw) { _, _ in reset() }
        .onChange(of: app.homeAccess) { _, _ in reset() }
        .onChange(of: scope) { _, _ in reset() }
        .onChange(of: source) { _, _ in limit = 30 }
        .onChange(of: query) { _, _ in limit = 30 }
        .sheet(item: $selected) { event in
            TimelineEvidence(event: event, history: history)
        }
    }

    private func reset() {
        limit = 30
        selected = nil
        query = ""
        source = nil
    }

    private func controls(_ sources: [String], count: Int) -> some View {
        HStack(spacing: 11) {
            Picker(app.t("时间线", "Timeline"), selection: $raw) {
                Text(app.t("整理事件", "Highlights")).tag(false)
                Text(app.t("原始记录", "Source records")).tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: app.english ? 216 : 166)
            Text(String(count)).monospacedDigit().foregroundStyle(.secondary)
            Spacer(minLength: 0)
            MemorySearch(text: $query, hint: app.t("搜索当天内容", "Search this day"))
                .frame(minWidth: 125, idealWidth: 190, maxWidth: 230)
            Menu {
                Picker(app.t("来源", "Source"), selection: $source) {
                    Text(app.t("全部来源", "All sources")).tag(String?.none)
                    ForEach(sources, id: \.self) { id in
                        Text(TimelineEvent.source(id, app.english)).tag(Optional(id))
                    }
                }
            } label: {
                Text(
                    source.flatMap { sources.contains($0) ? TimelineEvent.source($0, app.english) : nil }
                        ?? app.t("全部来源", "All sources")
                ).lineLimit(1)
            }.menuStyle(.borderlessButton).frame(maxWidth: 132).disabled(sources.isEmpty)
            if raw {
                Button {
                    reload += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).help(app.t("重新读取当天记录", "Reload this day"))
                .disabled(app.homeAccess != .full)
            }
        }
    }

    private func notice(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 30, weight: .light))
            Text(text).font(.headline)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stream(_ events: [TimelineEvent]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 2).id("first")
                    ForEach(events.prefix(limit)) { event in
                        timelineRow(event)
                    }
                    if events.count > limit {
                        Button(app.t("继续查看", "Show more")) { limit += 30 }
                            .buttonStyle(QuietPill(compact: true))
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                }.padding(.trailing, 8)
            }
            .onChange(of: events.first?.id) { _, _ in reader.scrollTo("first", anchor: .top) }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func timelineRow(_ event: TimelineEvent) -> some View {
        let tint = event.raw == nil ? app.accent : MemoryCategory.life.illustrationTint
        let names = event.sources.map { TimelineEvent.source($0, app.english) }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 11) {
            Text(event.date, format: .dateTime.hour().minute())
                .font(.system(size: 13, weight: .medium, design: .rounded)).monospacedDigit()
                .frame(width: app.english ? 76 : 54, alignment: .trailing)
                .padding(.top, 15)
            VStack(spacing: 4) {
                Rectangle().fill(.primary.opacity(0.10)).frame(width: 1, height: 14)
                Circle().fill(tint).frame(width: 7, height: 7)
                    .background(Circle().fill(tint.opacity(0.12)).frame(width: 15, height: 15))
                Rectangle().fill(.primary.opacity(0.10)).frame(width: 1)
            }.frame(width: 16)
            Button {
                selected = event
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 10) {
                        Text(event.title.isEmpty ? names : (event.raw?.displayTitle(app.english) ?? event.title)).font(.headline).lineLimit(2)
                        Spacer(minLength: 4)
                        if event.replay { MemoryChip(title: app.t("回放", "Replay"), color: .orange) }
                        if let stage = event.stage, stage == .late {
                            MemoryChip(title: stage.label(app.english), color: .teal)
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    if !event.detail.isEmpty {
                        Text(event.raw?.displayDetail(app.english) ?? event.detail).lineSpacing(3).lineLimit(3)
                    }
                    HStack(spacing: 7) {
                        if !names.isEmpty { Text(names).lineLimit(1) }
                        if event.raw?.mine == true { Text(app.t("· 我", "· Me")) }
                        Spacer()
                        if !event.refs.isEmpty {
                            Label(
                                app.t("核对来源 \(event.refs.count)", "View sources (\(event.refs.count))"),
                                systemImage: "doc.text.magnifyingglass"
                            ).fixedSize()
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
                .padding(15).modifier(MemoryPanel(radius: 15)).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.bottom, 12)
        }.fixedSize(horizontal: false, vertical: true)
    }

    // Scan at most once for a selected day and active connector set. Filtering and paging stay in memory.
    private func read(_ request: Window?) async {
        failed = nil
        if request == nil || snapshot?.window != request { snapshot = nil }
        guard let request, snapshot == nil,
            let end = Calendar.current.date(byAdding: .day, value: 1, to: request.day)
        else { return }
        let root = app.home.deletingLastPathComponent()
        let project = app.evidenceProject
        let task = Task.detached(priority: .utility) {
            try DreamInputs.joined(root: root, sources: request.scope, start: request.day, end: end, project: project)
        }
        do {
            let batch = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, request == window else { return }
            snapshot = Snapshot(
                window: request, rows: batch.rows.map(TimelineEvent.init), unavailable: batch.unavailable)
        } catch {
            if !Task.isCancelled, request == window { failed = request }
        }
    }
}

struct TimelineEvidence: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
    let event: TimelineEvent
    let history: DreamHistory
    @State private var page = 0
    @State private var cached: [String: DreamEvidence] = [:]
    @State private var failed: String?

    private var ref: String? { event.refs.indices.contains(page) ? event.refs[page] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(app.t("事件与来源", "Event and sources")).font(.title3.weight(.semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.glass).keyboardShortcut(.cancelAction).accessibilityLabel(app.t("关闭", "Close"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if event.raw == nil {
                        Text(event.raw?.displayTitle(app.english) ?? event.title).font(.headline)
                        Text(event.date, format: .dateTime.year().month().day().hour().minute()).foregroundStyle(
                            .secondary)
                        if !event.detail.isEmpty { Text(event.raw?.displayDetail(app.english) ?? event.detail).lineSpacing(4) }
                        Divider()
                    }
                    if let ref {
                        HStack {
                            Label(app.t("原始记录", "Source record"), systemImage: "doc.text.magnifyingglass")
                                .font(.headline)
                            Spacer()
                            if event.refs.count > 1 {
                                Button {
                                    page -= 1
                                } label: {
                                    Image(systemName: "chevron.left")
                                }
                                .disabled(page == 0).accessibilityLabel(app.t("上一条", "Previous"))
                                Text("\(page + 1) / \(event.refs.count)").monospacedDigit()
                                Button {
                                    page += 1
                                } label: {
                                    Image(systemName: "chevron.right")
                                }
                                .disabled(page + 1 == event.refs.count).accessibilityLabel(app.t("下一条", "Next"))
                            }
                        }
                        if app.homeAccess != .full {
                            Text(app.t("查看原始记录需要完整访问权限", "Full access is needed for source records"))
                        } else if let item = event.raw ?? cached[ref] {
                            HStack {
                                MemoryChip(title: TimelineEvent.source(item.source, app.english), color: app.accent)
                                Text(item.date, format: .dateTime.year().month().day().hour().minute().second())
                                if item.mine == true { Text(app.t("· 我", "· Me")) }
                            }.foregroundStyle(.secondary)
                            if !item.title.isEmpty { Text(item.displayTitle(app.english)).fontWeight(.medium) }
                            if item.source == MaterialDream.source {
                                MaterialPages(row: item).id(item.ref)
                            } else if !item.text.isEmpty { Text(item.displayDetail(app.english)).lineSpacing(4) }
                        } else if failed == ref {
                            Text(app.t("未找到原始记录，请检查来源是否仍已连接。", "Record unavailable. Check the source connection."))
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(ref).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
            }
        }
        .padding(22).sheetBounds(width: 540, height: 430).sheetTint(.indigo)
        .task(id: ref) {
            guard let ref, app.homeAccess == .full, event.raw == nil, cached[ref] == nil else { return }
            failed = nil
            do {
                let result = try await TimelineEvent.evidence(ref, history: history, app: app)
                guard !Task.isCancelled, app.homeAccess == .full else { return }
                cached[ref] = result
            } catch {
                if !Task.isCancelled { failed = ref }
            }
        }
    }
}

extension MemoryRecord {
    var readingBody: String {
        guard body.contains("Dreaming · ") else { return body }
        return body.components(separatedBy: "\n").filter { !$0.hasPrefix("Dreaming · ") }.joined(separator: "\n")
    }
    var evidenceIDs: [String] {
        if let evidenceTrail { return evidenceTrail.map { String($0.suffix(24)) } }
        guard source.contains("Dreaming · ") || body.contains("Dreaming · ") else { return [] }
        var ids = Set<String>()
        return (source + "\n" + body).components(separatedBy: "\n")
            .filter { $0.hasPrefix("Dreaming · ") }.flatMap {
                $0.matches(of: #/\b[0-9a-f]{24}\b/#).map { String($0.0) }
            }
            .filter { ids.insert($0).inserted }
    }
    func readingSource(_ english: Bool) -> String {
        let n = evidenceIDs.count
        if n == 0 { return source }
        return english ? "Dreaming · \(n) source records" : "Dreaming · \(n) 条依据"
    }
}
extension TimelineEvent {
    init(memory: MemoryRecord) {
        id = memory.id.uuidString
        date = memory.occurred ?? memory.updated
        title = memory.title
        detail = ""
        sources = []
        refs = memory.evidenceIDs
        raw = nil
        stage = nil
        replay = false
    }
}
