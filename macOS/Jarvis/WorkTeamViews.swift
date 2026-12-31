import SwiftUI

extension WorkJournal.Phase {
    var icon: String {
        switch self {
        case .running: "circle.dotted"
        case .done: "checkmark.circle.fill"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.circle"
        case .unknown: "questionmark.circle"
        }
    }
    var tint: Color {
        switch self {
        case .running: .indigo
        case .done: .green
        case .failed: .orange
        default: .secondary
        }
    }
    func title(_ en: Bool) -> String {
        switch self {
        case .running: en ? "Running" : "进行中"
        case .done: en ? "Completed" : "已完成"
        case .stopped: en ? "Stopped" : "已停止"
        case .failed: en ? "Failed" : "失败"
        case .unknown: en ? "Unconfirmed" : "未确认"
        }
    }
}

struct WorkRunGroup: View {
    let journal: WorkJournal
    let en: Bool
    let driver: WorkRPC?
    @State private var folded = false
    @State private var selected: String?
    private var active: Int { journal.children.filter { $0.phase == .running }.count }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    folded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        DeskDisclosureChevron(expanded: !folded).font(.caption2)
                        Image(deskIcon: "point.3.connected.trianglepath.dotted").foregroundStyle(.indigo)
                        Text(en ? "Agents" : "智能体协作").fontWeight(.semibold)
                        if active > 0 {
                            let count = "\(active)/\(journal.children.count)"
                            Text(en ? "\(count) running" : "\(count) 进行中").monospacedDigit().foregroundStyle(.indigo)
                        } else {
                            Text("\(journal.children.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(DeskTextLinkStyle(tint: .primary))
                Spacer()
                if let tokens = journal.tokens {
                    Text("\(tokens.formatted()) tokens").monospacedDigit().foregroundStyle(.secondary)
                }
                Button(en ? "Activity" : "执行记录") { selected = journal.root }.buttonStyle(.borderless)
            }
            DeskDisclosureBody(expanded: !folded) {
                if journal.children.count > 5 {
                    Button(en ? "All \(journal.children.count) agents" : "查看全部 \(journal.children.count) 个智能体") {
                        selected = journal.root
                    }.buttonStyle(.borderless)
                }
                ForEach(journal.children.prefix(5)) { member in
                    Button {
                        selected = member.id
                    } label: {
                        HStack(spacing: 10) {
                            if member.parent != journal.root {
                                Image(deskIcon: "arrow.turn.down.right").foregroundStyle(.tertiary)
                            }
                            Image(deskIcon: member.phase.icon).foregroundStyle(member.phase.tint)
                            Text(verbatim: member.title).fontWeight(.medium).lineLimit(1).frame(
                                maxWidth: 145, alignment: .leading)
                            Text(verbatim: member.note).foregroundStyle(.secondary).lineLimit(1).frame(
                                maxWidth: .infinity, alignment: .leading)
                            Text(member.phase.title(en)).foregroundStyle(member.phase.tint)
                            Image(deskIcon: "chevron.right").foregroundStyle(.tertiary).font(.caption)
                        }.frame(height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.deskFont(.callout).padding(13).background(.primary.opacity(0.032), in: .rect(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.075)))
            .deskSheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
                WorkRunPanel(journal: journal, initial: selected ?? journal.root, en: en, driver: driver)
            }
    }
}

struct WorkRunPanel: View {
    let journal: WorkJournal
    let initial: String
    let en: Bool
    let driver: WorkRPC?
    @State private var selection: String?
    @State private var draft = ""
    @State private var notice = ""
    @Environment(\.deskDismiss) private var dismiss
    var body: some View {
        let currentID = journal.memberID(selection ?? initial)
        let current = journal.members.first { $0.id == currentID } ?? journal.primary
        VStack(spacing: 0) {
            HStack {
                Label(en ? "Activity" : "执行记录", deskIcon: "point.3.connected.trianglepath.dotted").deskFont(
                    .title3.weight(.semibold))
                Spacer()
                DeskPanelClose(en ? "Close" : "关闭") { dismiss() }
            }.padding(DeskSurfaceStyle.titledInsets())
            Divider()
            HStack(spacing: 0) {
                DeskScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(journal.members) { member in
                            Button {
                                selection = member.id
                                draft = ""
                                notice = ""
                            } label: {
                                HStack(spacing: 8) {
                                    Image(deskIcon: member.phase.icon).foregroundStyle(member.phase.tint)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: member.title).fontWeight(.medium).lineLimit(1)
                                        Text(
                                            member.id == journal.root
                                                ? (en ? "Lead" : "主智能体") : member.phase.title(en)
                                        )
                                        .deskFont(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(10).background(
                                    member.id == current?.id ? Color.indigo.opacity(0.12) : .clear,
                                    in: .rect(cornerRadius: 10)
                                )
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(10)
                }.frame(width: 184)
                Divider()
                if let member = current { detail(member).id(member.id) }
            }
        }.frame(width: 786, height: 530)
    }
    private func detail(_ item: WorkJournal.Member) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: item.title).deskFont(.headline).lineLimit(1)
                Text(verbatim: item.model).deskFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let finish = item.finished {
                    Text("\(Int(max(0,finish.timeIntervalSince(item.started))))s").foregroundStyle(.secondary)
                } else {
                    Text(item.started, style: .timer).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                WorkCopy(text: item.id, title: en ? "Copy ID" : "复制智能体 ID")
            }
            if let parent = journal.members.first(where: { $0.id == item.parent }) {
                Button {
                    selection = parent.id
                    draft = ""
                    notice = ""
                } label: {
                    Label(parent.title, deskIcon: "arrow.turn.left.up").deskFont(.callout)
                }.buttonStyle(.borderless)
            }
            Divider()
            DeskScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !item.task.isEmpty {
                        Text(verbatim: item.task).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.indigo.opacity(0.07), in: .rect(cornerRadius: 12))
                    }
                    ForEach(item.entries) { entry in
                        if entry.body != item.result || entry.label != "Message" {
                            HStack(alignment: .top, spacing: 10) {
                                Image(deskIcon: entry.phase.icon).foregroundStyle(entry.phase.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(
                                            verbatim: en
                                                ? entry.label
                                                : ([
                                                    "Shell": "命令", "Message": "消息", "Files": "文件", "Tool": "工具",
                                                    "Plan": "计划", "Search": "搜索",
                                                ][entry.label] ?? entry.label)
                                        ).fontWeight(.medium)
                                        Spacer()
                                        Text(entry.time, style: .time).deskFont(.caption).foregroundStyle(.tertiary)
                                    }
                                    if entry.label == "Message" && !entry.body.isEmpty {
                                        if entry.phase == .running {
                                            StreamText(text: entry.body, english: en).equatable()
                                        } else {
                                            WorkReply(source: entry.body, english: en).equatable()
                                        }
                                    } else if !entry.body.isEmpty {
                                        Text(verbatim: entry.body).deskFont(
                                            entry.label == "Shell" ? .system(.caption, design: .monospaced) : .callout
                                        ).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    if !item.result.isEmpty {
                        Divider()
                        WorkReply(source: item.result, english: en).equatable().id(item.result)
                    }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10)
            }
            if item.phase == .running, item.turn != nil, let driver {
                HStack {
                    TextField(en ? "Message this agent" : "向此智能体补充信息", text: $draft).chatReturn(enabled:!draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) {send(item,driver)}
                    Button(en ? "Send" : "发送") { send(item, driver) }.disabled(draft.isEmpty)
                    Button(en ? "Stop" : "停止", role: .destructive) {
                        if !driver.control(item.id, body: "", stop: true) { notice = en ? "Turn ended" : "当前轮已结束" }
                    }
                }
                if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).deskFont(.caption) }
            }
        }.padding(DeskSurfaceStyle.contentInset).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private func send(_ item: WorkJournal.Member, _ driver: WorkRPC) {
        guard !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        if driver.control(item.id, body: draft) {
            draft = ""
            notice = en ? "Submitted, see receipt above" : "已提交，请查看上方回执"
        } else {
            notice = en ? "Turn ended" : "当前轮已结束"
        }
    }
}

extension AgentLaunch {
    var statusIcon: String {
        switch status {
        case .running: "circle.dotted"
        case .succeeded: "checkmark.circle.fill"
        case .cancelled: "stop.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
    var statusTint: Color {
        switch status {
        case .running: .indigo
        case .succeeded: .green
        case .cancelled: .secondary
        case .failed: .orange
        }
    }
    func statusTitle(_ en: Bool) -> String {
        switch status {
        case .running: return en ? "Running" : "执行中"
        case .succeeded: return en ? "Completed" : "已完成"
        case .cancelled: return en ? "Stopped" : "已停止"
        case .failed:
            switch failure {
            case "draft_only": return en ? "Draft only · not started" : "仅生成草稿，未执行"
            case "needs_input": return en ? "Needs input" : "待补充信息"
            case "authorization": return en ? "Sign in required" : "请检查登录"
            case "content_restricted": return en ? "Request declined" : "请求未被接受"
            case "timeout": return en ? "Timed out" : "已超时"
            case "not_installed": return en ? "CLI missing" : "未安装 CLI"
            case "too_large": return en ? "Size limit exceeded" : "超出大小限制"
            case "unconfirmed_after_restart": return en ? "Interrupted by restart" : "重启前未完成"
            case "launch_failed": return en ? "Could not start client" : "无法启动客户端"
            case "no_answer": return en ? "No response returned" : "未返回结果"
            case "quota": return en ? "Usage limit reached" : "已达用量上限"
            case "connection_failed": return en ? "Connection failed" : "连接失败"
            case "invalid_directory": return en ? "Directory unavailable" : "目录不可用"
            case "model_unavailable": return en ? "Model unavailable" : "模型不可用"
            case "hook_blocked": return en ? "Blocked by privacy filter" : "已被隐私过滤拦截"
            case "provider_failed": return en ? "Provider error" : "服务执行失败"
            default: return en ? "Failed" : "执行失败"
            }
        }
    }
    var summaryLine: String {
        // The full assignment remains available in AgentRunDetailPanel.
        String(text.prefix(220)).replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var elapsedText: String? {
        guard let finished else { return nil }
        let seconds = Int(max(0, finished.timeIntervalSince(started)))
        if seconds < 60 { return "\(seconds)s" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }
    var displayDirectory: String {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let path = directory.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }
}

extension AgentLiveStream {
    func preview(for id: UUID) -> String? {
        if let note = journals[id]?.children.last?.note
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !note.isEmpty
        {
            return String(note.prefix(180))
        }
        guard let raw = text[id] else { return nil }
        for line in raw.suffix(512).split(whereSeparator: \.isNewline).reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return String(trimmed.prefix(180)) }
        }
        return nil
    }
}

private struct AgentLiveSubtitle: View {
    let id: UUID
    @ObservedObject var live: AgentLiveStream

    var body: some View {
        if let preview = live.preview(for: id) {
            Text(verbatim: preview)
                .deskFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct AgentRunGroup: View {
    let runs: [AgentLaunch]
    let hub: AgentHub
    let en: Bool
    var waiting: Bool = false
    let onInspect: (AgentLaunch) -> Void
    @State private var folded = false

    private var displayRuns: [AgentLaunch] {
        var seen = Set<UUID>()
        var ordered: [AgentLaunch] = []
        ordered.reserveCapacity(runs.count)
        for item in runs where seen.insert(item.id).inserted {
            ordered.append(hub.launches.first(where: { $0.id == item.id }) ?? item)
        }
        return ordered
    }
    private var activeCount: Int {
        displayRuns.filter { $0.status == .running }.count
    }

    var body: some View {
        let items = displayRuns
        let running = activeCount
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    folded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        DeskDisclosureChevron(expanded: !folded).deskFont(.caption2)
                        Image(deskIcon: "sparkles.rectangle.stack").foregroundStyle(.indigo)
                        Text(en ? "Background agents" : "后台智能体").fontWeight(.semibold)
                        if running > 0 {
                            let count = "\(running)/\(items.count)"
                            Text(en ? "\(count) running" : "\(count) 执行中")
                                .monospacedDigit().foregroundStyle(.indigo)
                        } else if !items.isEmpty {
                            Text("\(items.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(DeskTextLinkStyle(tint: .primary))
                Spacer()
                if running > 0 || waiting {
                    HStack(spacing: 6) {
                        if waiting && running == 0 {
                            Text(en ? "Summarizing results…" : "正在汇总结果…")
                                .deskFont(.caption).foregroundStyle(.secondary)
                        }
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            DeskDisclosureBody(expanded: !folded) {
                if items.isEmpty && waiting {
                    Text(en ? "Waiting for background agents to report back…" : "正在等待后台智能体回报结果…")
                        .deskFont(.caption).foregroundStyle(.secondary)
                }
                ForEach(items) { run in
                    HStack(spacing: 8) {
                        Button {
                            onInspect(run)
                        } label: {
                            HStack(spacing: 8) {
                                Image(deskIcon: run.statusIcon)
                                    .foregroundStyle(run.statusTint)
                                    .frame(width: 16)
                                HStack(spacing: 4) {
                                    if let agent = run.agent {
                                        WorkBadge(agent: agent, size: 13)
                                    }
                                    Text(verbatim: run.agent?.title ?? run.provider)
                                        .deskFont(.caption.weight(.medium))
                                }
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(.primary.opacity(0.06), in: Capsule())
                                .fixedSize()
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: run.summaryLine)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if run.status == .running {
                                        AgentLiveSubtitle(id: run.id, live: hub.live)
                                    }
                                }
                                if run.status == .failed || run.status == .cancelled {
                                    Text(run.statusTitle(en))
                                        .deskFont(.caption)
                                        .foregroundStyle(run.statusTint)
                                        .fixedSize()
                                }
                                if run.status == .running {
                                    Text(run.started, style: .timer)
                                        .deskFont(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                                } else if let elapsed = run.elapsedText {
                                    Text(elapsed)
                                        .deskFont(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                                }
                                Image(deskIcon: "chevron.right")
                                    .foregroundStyle(.tertiary).deskFont(.caption)
                            }
                            .frame(minHeight: 26)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).deskHandCursor()
                        if run.status == .running {
                            Button {
                                hub.cancel(id: run.id)
                            } label: {
                                Image(deskIcon: "stop.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(DeskActionStyle(subdued: true))
                            .deskTooltip(en ? "Stop agent" : "停止智能体")
                            .accessibilityLabel(en ? "Stop agent" : "停止智能体")
                        }
                    }
                }
            }
        }
        .deskFont(.callout)
        .padding(13)
        .background(.primary.opacity(0.032), in: .rect(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.075)))
    }
}

struct AgentRunDetailPanel: View {
    let run: AgentLaunch
    @ObservedObject var hub: AgentHub
    @ObservedObject var live: AgentLiveStream
    let en: Bool
    @Environment(\.deskDismiss) private var dismiss

    init(run: AgentLaunch, hub: AgentHub, en: Bool) {
        self.run = run
        self._hub = ObservedObject(wrappedValue: hub)
        self._live = ObservedObject(wrappedValue: hub.live)
        self.en = en
    }

    private var current: AgentLaunch {
        hub.launches.first(where: { $0.id == run.id }) ?? run
    }
    private var liveJournal: WorkJournal? {
        live.journals[current.id] ?? current.journal
    }
    private var accessLabel: String {
        WorkAccess(rawValue: current.level).map { $0.label(current.agent ?? .codex, english: en) } ?? current.level
    }
    private var memoryLabel: String {
        guard let scope = current.memoryScope, scope.mode != .off else {
            return en ? "Off" : "不使用记忆"
        }
        let base = scope.mode.title(en)
        if scope.mode == .selected && !scope.sources.isEmpty {
            return base + " · " + scope.sources.sorted().joined(separator: ", ")
        }
        return base
    }

    var body: some View {
        let item = current
        let journal = liveJournal
        let liveOutput = live.text[item.id] ?? ""
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let agent = item.agent {
                    WorkBadge(agent: agent, size: 22)
                } else {
                    Image(deskIcon: "sparkles.rectangle.stack").foregroundStyle(.indigo)
                }
                Text(en ? "Background agent" : "后台智能体").deskFont(.title3.weight(.semibold))
                Text(verbatim: item.agent?.title ?? item.provider)
                    .deskFont(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.primary.opacity(0.06), in: Capsule())
                Label(item.statusTitle(en), deskIcon: item.statusIcon)
                    .deskFont(.callout.weight(.medium))
                    .foregroundStyle(item.statusTint)
                Spacer()
                if item.status == .running {
                    Text(item.started, style: .timer)
                        .deskFont(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                } else if let elapsed = item.elapsedText {
                    Text(elapsed).deskFont(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                WorkCopy(text: item.id.uuidString, title: en ? "Copy agent ID" : "复制智能体 ID")
                if item.status == .running {
                    Button(en ? "Stop" : "停止", role: .destructive) {
                        hub.cancel(id: item.id)
                    }.buttonStyle(QuietPill())
                }
                DeskPanelClose(en ? "Close" : "关闭") { dismiss() }
            }.padding(DeskSurfaceStyle.titledInsets())
            Divider()
            DeskScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    metadataCard(item, journal: journal)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(en ? "Assignment" : "任务说明")
                            .deskFont(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(verbatim: item.text)
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.indigo.opacity(0.07), in: .rect(cornerRadius: 12))
                    }
                    if item.status == .failed || item.status == .cancelled {
                        HStack(alignment: .top, spacing: 8) {
                            Image(deskIcon: item.statusIcon).foregroundStyle(item.statusTint)
                            Text(item.statusTitle(en)).fontWeight(.medium)
                            Spacer(minLength: 0)
                        }
                        .padding(11)
                        .background(item.statusTint.opacity(0.10), in: .rect(cornerRadius: 11))
                    }
                    if let activity = journal?.activity, !activity.steps.isEmpty {
                        ChatActivityView(
                            value: activity, en: en, writing: item.status == .running, replyText: item.result)
                    }
                    if let journal, !journal.children.isEmpty {
                        WorkRunGroup(journal: journal, en: en, driver: nil)
                    }
                    if item.status == .running {
                        if !liveOutput.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(en ? "Live output" : "实时输出")
                                    .deskFont(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                StreamText(text: liveOutput, english: en).equatable()
                                    .textSelection(.enabled)
                            }
                        } else {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(en ? "Working in background…" : "正在后台执行…")
                                    .foregroundStyle(.secondary)
                            }.padding(.top, 4)
                        }
                    } else if let result = item.result, !result.isEmpty {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(en ? "Result" : "执行结果")
                                    .deskFont(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                WorkCopy(text: result, title: en ? "Copy result" : "复制结果")
                            }
                            WorkReply(source: result, english: en).equatable().id(result)
                            if item.truncated {
                                Text(en ? "Output was truncated to the display limit." : "输出结果较长，已截断显示。")
                                    .deskFont(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text(en ? "No text output returned." : "未返回文本结果")
                            .deskFont(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                }
                .padding(DeskSurfaceStyle.contentInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheetBounds(width: 720, height: 520)
    }

    private func metadataCard(_ item: AgentLaunch, journal: WorkJournal?) -> some View {
        let model = journal?.primary?.model ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                LabeledContent(en ? "Provider" : "客户端", value: item.agent?.title ?? item.provider)
                if !model.isEmpty {
                    LabeledContent(en ? "Model" : "模型", value: model)
                }
                LabeledContent(en ? "Access" : "权限", value: accessLabel)
            }
            HStack(spacing: 14) {
                LabeledContent(en ? "Memory" : "记忆范围", value: memoryLabel)
                LabeledContent(en ? "Folder" : "目录") {
                    Text(verbatim: item.displayDirectory)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(item.directory.path)
                }
            }
        }
        .deskFont(.caption)
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.035), in: .rect(cornerRadius: 11))
    }
}
