import JarvisMobileCore
import SwiftUI

extension MobileAccessLevel {
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    func name(_ en: Bool, agent: MobileWorkAgent? = nil) -> String {
        if self == .readOnly && (agent == .antigravity || agent == .claude) {
            return en ? "Plan mode" : "规划模式"
        }
        return switch self {
        case .readOnly: en ? "Read only" : "只读"
        case .workspaceWrite: en ? "Workspace write" : "工作区写入"
        case .fullAccess: en ? "Full access" : "完全访问"
        }
    }
}
extension MobileWorkSession {
    var waiting: Bool { !gates.isEmpty || !questions.isEmpty || status == "waiting" }
    var ink: Color { waiting ? .orange : live ? .blue : status == "failed" ? .red : .teal }
    func label(_ en: Bool) -> String {
        if waiting { return en ? "Needs input" : "待确认" }
        if live { return en ? "Running" : "运行中" }
        if status == "failed" { return en ? "Failed" : "失败" }
        if status == "stopped" { return en ? "Stopped" : "已停止" }
        return en ? "Completed" : "已完成"
    }
}
struct MobileWorkView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var filter: Int?
    private var sessions: [MobileWorkSession] { app.data.workSessions.filter { !$0.archived } }
    private func match(_ row: MobileWorkSession, _ n: Int) -> Bool {
        switch n {
        case 0: row.live && !row.waiting
        case 1: row.waiting
        default: !row.live && !row.waiting && !["failed", "stopped"].contains(row.status)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            PageTitle(title: "Work") {
                Button {
                    app.panel = .launch
                } label: {
                    Label(app.t("发起 Work", "New Work"), systemImage: "plus")
                }.actionStyle().tourTarget(5).accessibilityLabel(app.t("发起 Work", "New Work")).accessibilityIdentifier("work.new")
            }
            ScrollPage {
                HStack(spacing: 4) {
                    metric(0, app.t("运行中", "Running"), .blue)
                    metric(1, app.t("待确认", "Needs input"), .orange).tourTarget(8)
                    metric(2, app.t("已完成", "Completed"), .teal)
                }.tile(padding: 7)
                let rows = sessions.filter { row in filter.map { match(row, $0) } ?? true }.sorted { $0.waiting && !$1.waiting }
                if rows.isEmpty {
                    if filter != nil {
                        Button(app.t("没有符合条件的会话 · 查看全部", "No matches · Show all")) { filter = nil }
                            .frame(maxWidth: .infinity, minHeight: 48)
                    } else { EmptyHint(app.t("暂无会话，点右上角发起 Work。", "Tap New Work to start a session.")) }
                }
                ForEach(rows) { row in
                    Button {
                        app.selectedWork = row.id
                        app.panel = .work
                    } label: {
                        WorkSummary(row: row)
                    }.buttonStyle(.plain).accessibilityLabel(row.title.isEmpty ? row.agent.title : row.title)
                        .accessibilityValue(row.label(app.english)).accessibilityIdentifier("work.session." + row.id)
                }
            }.refreshable { await app.synchronize() }
        }
    }
    private func metric(_ n: Int, _ title: String, _ color: Color) -> some View {
        Button {
            withAnimation(.glide) { filter = filter == n ? nil : n }
        } label: {
            VStack(spacing: 6) {
                Text("\(sessions.filter { match($0,n) }.count)").font(
                    .system(.title2, design: .rounded, weight: .semibold)
                ).foregroundStyle(color)
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(filter == n ? color.opacity(0.1) : .clear, in: .rect(cornerRadius: 15)).contentShape(
                    Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityValue(String(sessions.filter { match($0,n) }.count))
            .accessibilityAddTraits(filter == n ? .isSelected : []).accessibilityIdentifier("work.filter.\(n)")
    }
}

private struct WorkSummary: View {
    @Environment(MobileAppStore.self) private var app
    let row: MobileWorkSession
    @State private var preview = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                BriefingGlyph(symbol: row.isRemote ? "network" : "terminal", color: row.ink)
                Text(row.agent.title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(row.label(app.english)).pill(row.ink)
            }
            Text(row.title.isEmpty ? row.agent.title : row.title).font(.headline).multilineTextAlignment(.leading).lineLimit(2)
            if !preview.isEmpty || !row.liveText.isEmpty {
                Text(preview.isEmpty ? row.liveText : preview).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).lineLimit(2)
            }
            HStack(spacing: 9) {
                Label(row.access.name(app.english, agent: row.agent), systemImage: "lock.shield")
                if row.isRemote { Label(row.hostName ?? row.remoteHost ?? "SSH", systemImage: "network") }
                Spacer(minLength: 1)
                if row.live, let started = row.startedAt {
                    Text(started, style: .timer).monospacedDigit().fixedSize()
                } else if let date = row.updated {
                    Text(date, style: .time)
                }
            }.font(.caption).foregroundStyle(.secondary)
        }.tile()
            .task(id: row.live) {
                guard let link = app.live else { return }
                repeat {
                    if let b = try? await link.request(
                        op: "work.stream",
                        body: ["session_id": .string(row.id), "direction": "hydrate", "seq": 0, "limit": 1]
                    ).body {
                        let text = b["live_text"]?.string ?? ""
                        let snippet = text.isEmpty ? b["lines"]?.array?.last?["text"]?.string ?? "" : text
                        preview = String(snippet.suffix(120))
                    }
                    if !row.live { return }
                    try? await Task.sleep(for: .seconds(4))
                } while !Task.isCancelled
            }
    }
}

struct WorkDetail: View {
    @Environment(MobileAppStore.self) private var app
    @State private var local: MobileWorkSession?
    @State private var steer = ""
    @State private var loading = false
    @State private var answers = [String: String]()
    var body: some View {
        VStack(spacing: 6) {
            SheetHeader(app.activeWork?.agent.title ?? "Work")
            if let row = app.activeWork {
                let stream = local ?? row
                ScrollViewReader { reader in
                    ScrollPage {
                        HStack {
                            Text(row.title).font(.title3.bold())
                            Spacer()
                            Text(row.label(app.english)).pill(row.ink)
                        }
                        Label(row.cwd, systemImage: row.isRemote ? "network" : "folder").font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        if stream.hasOlder {
                            Button(app.t("加载更早的输出", "Load older output")) { Task { await fetch(.older) } }.hitArea()
                        }
                        ForEach(stream.lines) { line in
                            if line.mine {
                                Text(line.text).padding(13).background(
                                    app.accent.opacity(0.1), in: .rect(cornerRadius: 16)
                                )
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            } else {
                                Text(line.text).font(.system(.subheadline, design: .monospaced)).lineSpacing(5)
                                    .textSelection(.enabled)
                            }
                        }
                        if !stream.liveText.isEmpty {
                            HStack(alignment: .top) {
                                Image(systemName: "terminal").foregroundStyle(app.accent)
                                Text(stream.liveText).font(.subheadline).textSelection(.enabled)
                            }.tile()
                        }
                        ForEach(row.gates + row.questions) { gate in gateCard(gate, row) }
                        Color.clear.frame(height: 1).id("end")
                    }.onChange(of: stream.lines.last?.id) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                }
                if row.live || row.waiting {
                    HStack {
                        GlyphButton("stop.circle.fill", app.t("停止", "Stop")) {
                            app.submit("work.stop", ["session_id": .string(row.id)], risk: true)
                        }.foregroundStyle(.red)
                        TextField(app.t("补充引导", "Steer this task"), text: $steer, axis: .vertical).lineLimit(1...4)
                        GlyphButton("arrow.up.circle.fill", app.t("发送", "Send")) {
                            if app.submit(
                                "work.steer", ["session_id": .string(row.id), "text": .string(steer.clean)], risk: true)
                                != nil
                            {
                                steer = ""
                            }
                        }.disabled(steer.clean.isEmpty).foregroundStyle(app.accent)
                    }.padding(6).glass().padding(.horizontal, 16).padding(.bottom, 8)
                }
            } else {
                EmptyHint(app.t("找不到此会话。", "Session unavailable."))
            }
        }.task(id: app.selectedWork) {
            guard !app.demo else { return }
            await fetch(.hydrate)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1100))
                if !Task.isCancelled, app.online { await fetch(local == nil ? .hydrate : .after) }
            }
        }
    }
    private func fetch(_ direction: MobileWorkSession.StreamDirection) async {
        guard !loading, let row = app.activeWork, let link = app.live else { return }
        loading = true
        defer { loading = false }
        var current = local ?? row
        let seq = direction == .older ? current.lines.first?.seq : current.lines.last?.seq
        let body: MobileBody = [
            "session_id": .string(row.id), "direction": .string(direction.rawValue), "seq": .int(seq ?? 0), "limit": 60,
        ]
        if let res = try? await link.request(op: "work.stream", body: body),
            let page = try? JSONValue.object(res.body).decode(MobileWorkStreamPage.self), !Task.isCancelled
        {
            try? current.apply(page, direction: direction)
            local = current
        }
    }
    private func gateCard(_ gate: MobileWorkGate, _ row: MobileWorkSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(app.t("需要你的决定", "Your decision"), systemImage: "hand.raised.fill").foregroundStyle(.orange).font(
                .subheadline.bold())
            Text(gate.question).font(.headline)
            ActionRow {
                ForEach(gate.choices.indices, id: \.self) { i in
                    let choice = gate.choices[i]
                    let kind = GateChoice(choice)
                    let title = kind.label(choice, english: app.english)
                    Button {
                        answer(choice, gate, row)
                    } label: {
                        Label(title, systemImage: kind == .allow ? "checkmark" : kind.isNegative ? "xmark" : "arrow.turn.down.right")
                    }
                    .actionStyle(kind == .allow ? .approve : kind.isNegative ? .decline : .standard)
                    .accessibilityLabel(title).accessibilityHint(gate.question)
                    .accessibilityIdentifier("work.choice.\(gate.id).\(i)")
                }
            }
            if gate.allowsText || gate.choices.isEmpty {
                HStack {
                    TextField(
                        app.t("输入回答", "Your answer"),
                        text: Binding(get: { answers[gate.id] ?? "" }, set: { answers[gate.id] = $0 })
                    ).field()
                    GlyphButton("arrow.up", app.t("回答", "Answer")) { answer(answers[gate.id] ?? "", gate, row) }
                        .disabled((answers[gate.id] ?? "").clean.isEmpty)
                }
            }
        }.tile().disabled(app.queue.pending.contains { $0.body["gate_id"]?.string == gate.id })
    }
    private func answer(_ choice: String, _ gate: MobileWorkGate, _ row: MobileWorkSession) {
        app.submit(
            "work.answer_gate",
            ["session_id": .string(row.id), "gate_id": .string(gate.id), "choice": .string(choice)], risk: true)
    }
}

/// Only the presentation is localized. The Mac receives the original choice string.
enum GateChoice {
    case allow, deny, destructive, other

    var isNegative: Bool { self == .deny || self == .destructive }

    init(_ value: String) {
        switch value.clean.lowercased() {
        case "approved", "approve", "allow", "允许", "批准", "同意": self = .allow
        case "denied", "deny", "reject", "rejected", "decline", "拒绝", "不允许", "驳回": self = .deny
        case "no", "cancel", "delete", "remove", "abort", "stop", "否", "取消", "删除", "移除", "终止", "停止":
            self = .destructive
        default: self = .other
        }
    }

    func label(_ value: String, english: Bool) -> String {
        switch self {
        case .allow: english ? "Allow" : "允许"
        case .deny: english ? "Deny" : "拒绝"
        case .destructive, .other: value
        }
    }
}
