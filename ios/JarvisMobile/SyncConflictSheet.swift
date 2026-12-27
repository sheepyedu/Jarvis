import JarvisMobileCore
import SwiftUI

struct SyncConflictSheet: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(app.t("解决同步冲突", "Resolve sync conflict"))
            if let conflict = app.conflicts.first {
                ScrollPage {
                    HStack(spacing: 12) {
                        BriefingGlyph(symbol: "arrow.triangle.branch", color: .blue)
                        Text(
                            app.t(
                                "两台设备都改了同一个字段。请选择想保留的版本。",
                                "Both devices edited the same field. Choose which version to keep.")
                        )
                        .font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical, 12)
                    ForEach(conflict.conflictingFields, id: \.self) { field in
                        Text(name(field)).font(.headline)
                        HStack(alignment: .top, spacing: 10) {
                            version("Mac", "desktopcomputer", conflict.serverVersion[field], false)
                            version("iPhone", "iphone", conflict.clientPatch[field], true)
                        }
                    }
                    Label(
                        app.t("其他字段会自动合并。", "Other fields will merge automatically."), systemImage: "checkmark.circle"
                    )
                    .font(.footnote).foregroundStyle(.secondary)
                    ActionRow {
                        Button {
                            resolve(conflict, .useMac)
                        } label: {
                            Label(app.t("采用电脑版本", "Use Mac version"), systemImage: "desktopcomputer")
                        }.actionStyle(.alternate).accessibilityIdentifier("sync.useMac")
                        Button {
                            resolve(conflict, .keepMobile)
                        } label: {
                            Label(app.t("保留手机修改", "Keep iPhone changes"), systemImage: "iphone")
                        }.actionStyle().accessibilityIdentifier("sync.keepMobile")
                    }.frame(maxWidth: .infinity).padding(.top, 6)
                }
            } else {
                EmptyHint(app.t("所有冲突都已处理", "All conflicts resolved"))
            }
        }
    }
    private func name(_ key: String) -> String {
        if app.english { return key.capitalized }
        return [
            "text": "事项内容", "priority": "优先级", "due": "截止时间", "finished": "完成状态", "title": "标题", "body": "记忆内容",
            "state": "状态", "fields": "详细信息",
        ][key] ?? key
    }
    private func version(_ name: String, _ icon: String, _ value: JSONValue?, _ mobile: Bool) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(name, systemImage: icon).font(.headline).foregroundStyle(mobile ? app.accent : .secondary)
            Divider()
            Text(display(value)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
        }.tile(padding: 15)
    }
    private func display(_ value: JSONValue?) -> String {
        guard let value, value != .null else { return app.t("未设置", "Not set") }
        if let b = value.bool { return b ? app.t("是", "Yes") : app.t("否", "No") }
        if let text = value.string { return text }
        if let bytes = try? MobileJSON.encoder().encode(value) { return String(decoding: bytes, as: UTF8.self) }
        return "—"
    }
    private func resolve(_ conflict: MobileSyncConflict, _ choice: ConflictChoice) {
        do {
            try app.queue.resolveConflict(id: conflict.id, choice: choice)
            if app.conflicts.isEmpty { dismiss() }
            Task { await app.drain() }
        } catch { app.notify(app.t("请刷新后重试。", "Refresh and try again.")) }
    }
}

private extension OutboxMutation {
    func presentation(_ en: Bool) -> (title: String, icon: String) {
        switch op {
        case "work.launch": (en ? "Launch Work" : "发起 Work 任务", "terminal")
        case "work.steer": (en ? "Guide Work" : "补充 Work 引导", "arrow.turn.up.right")
        case "work.stop": (en ? "Stop Work" : "停止 Work 任务", "stop.circle")
        case "work.answer_gate": (en ? "Reply to Work" : "回复 Work 请求", "hand.raised")
        case "chat.send": (en ? "Send Chat" : "发送对话", "bubble.left")
        case "chat.steer": (en ? "Add guidance" : "补充对话引导", "text.bubble")
        case "chat.stop": (en ? "Stop reply" : "停止回复", "stop.circle")
        case "dream.trigger": (en ? "Start Dreaming" : "开始整理记忆", "moon.stars")
        case "dream.action": (en ? "Review suggestion" : "处理整理建议", "sparkles")
        case "todo.create": (en ? "Add to-do" : "添加待办", "checkmark.circle")
        case "todo.update": (en ? "Edit to-do" : "修改待办", "checkmark.circle")
        case "todo.resolve_proposal": (en ? "Review to-do" : "确认待办状态", "checkmark.circle")
        case "todo.delete": (en ? "Delete to-do" : "删除待办", "trash")
        case "memory.create": (en ? "Add memory" : "添加记忆", "square.stack.3d.up")
        case "memory.update": (en ? "Edit memory" : "修改记忆", "square.stack.3d.up")
        case "memory.organize": (en ? "Organize memory" : "整理记忆", "square.stack.3d.up")
        default: (en ? "Pending action" : "待处理操作", "clock")
        }
    }
}

private struct DiscardAction: ViewModifier {
    @Environment(MobileAppStore.self) private var app
    @Binding var item: OutboxMutation?
    func body(content: Content) -> some View {
        content.confirmationDialog(
            app.t("丢弃此操作？", "Discard this action?"),
            isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } }),
            titleVisibility: .visible, presenting: item
        ) { row in
            let count = app.queue.dependentCount(id: row.id)
            Button(count > 0 ? app.t("丢弃这 \(count + 1) 项操作", "Discard all \(count + 1) actions")
                  : app.t("丢弃", "Discard"), role: .destructive) {
                do {
                    try app.discard(row, includingDependents: count > 0)
                    if app.panel == .held && app.held.isEmpty { app.panel = nil }
                    Task { await app.drain() }
                } catch { app.notify(app.t("操作正在同步，请稍后重试。", "Sync in progress. Try again shortly.")) }
            }
        } message: { row in
            let count = app.queue.dependentCount(id: row.id)
            if count > 0 {
                Text(app.t("依赖这条草稿的 \(count) 项后续操作也将被丢弃。", "\(count) dependent actions will also be discarded."))
            } else {
                Text(app.t("从发件箱移除后不会再发送。已送达的操作无法撤回。", "Stops retries. Actions already received by the Mac cannot be recalled."))
            }
        }
    }
}

struct HeldActionSheet: View {
    @State private var deleting: OutboxMutation?
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack {
            SheetHeader(app.t("确认延迟操作", "Confirm delayed action"))
            ScrollPage {
                Image(systemName: "clock.badge.exclamationmark").font(.system(size: 38)).foregroundStyle(.orange)
                    .padding(.top, 16)
                Text(app.t("现在还要执行吗？", "Still want to run this?")).font(.title.bold())
                Text(
                    app.t(
                        "这些操作已暂停。请确认仍需执行，再允许手机发送或重试。",
                        "Check these paused actions before allowing the phone to send or retry them.")
                )
                .lineSpacing(5).foregroundStyle(.secondary)
                ForEach(app.held) { item in
                    let action = item.presentation(app.english)
                    VStack(alignment: .leading, spacing: 12) {
                        Label(action.title, systemImage: action.icon).font(.headline)
                        Text(item.queuedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                        if !item.isPrivate {
                            if let text = item.body["prompt"]?.string ?? item.body["text"]?.string {
                                Text(text)
                            } else if let choice = item.body["choice"]?.string {
                                Text(GateChoice(choice).label(choice, english: app.english))
                            }
                            if let cwd = item.body["cwd"]?.string {
                                Label(cwd, systemImage: "folder").font(.footnote.monospaced()).foregroundStyle(
                                    .secondary)
                            }
                        }
                        ActionRow {
                            Button {
                                confirm(item)
                            } label: {
                                Label(app.t("确认发送", "Send now"), systemImage: "paperplane")
                            }.actionStyle(.approve).accessibilityIdentifier("held.send." + item.id)
                            Button(role: .destructive) {
                                deleting = item
                            } label: {
                                Label(app.t("丢弃草稿", "Discard draft"), systemImage: "trash")
                            }.actionStyle(.decline).accessibilityIdentifier("held.discard." + item.id)
                        }
                    }.tile()
                }
                if app.held.isEmpty { EmptyHint(app.t("没有需要确认的草稿", "No drafts need confirmation")) }
            }
        }.modifier(DiscardAction(item: $deleting))
    }
    private func confirm(_ item: OutboxMutation) {
        do {
            try app.queue.confirm(id: item.id)
            if app.held.isEmpty { dismiss() }
            Task { await app.drain() }
        } catch { app.notify(app.t("请刷新后重试。", "Refresh and try again.")) }
    }
}

struct DiagnosticsView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var deleting: OutboxMutation?
    var body: some View {
        VStack {
            SheetHeader(app.t("发件箱与诊断", "Outbox & diagnostics"))
            ScrollPage {
                VStack(spacing: 16) {
                    LabeledContent(app.t("设备", "Device"), value: app.hostName)
                    LabeledContent(app.t("同步游标", "Sync cursor"), value: "\(app.queue.cursor)")
                    LabeledContent("RTT", value: app.rtt.map { "\($0) ms" } ?? "—")
                    LabeledContent(app.t("队列", "Pending"), value: "\(app.queue.pending.count)")
                    if let problem = app.lastFailure { Text(problem).font(.footnote).foregroundStyle(.orange) }
                    Button {
                        Task { await app.synchronize() }
                    } label: {
                        Label(app.t("重新同步", "Sync again"), systemImage: "arrow.clockwise")
                    }.actionStyle()
                }.tile()
                ForEach(app.queue.pending) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.presentation(app.english).title).font(.headline)
                            Text(item.queuedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if item.status != .queued && !item.isPrivate {
                            Button(app.t("查看", "Review")) { app.panel = item.status == .conflicted ? .conflict : .held }
                                .hitArea()
                        }
                        GlyphButton("trash", app.t("丢弃", "Discard")) { deleting = item }.foregroundStyle(.red)
                    }.tile()
                }
            }
        }.modifier(DiscardAction(item: $deleting))
    }
}
