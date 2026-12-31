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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    folded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(deskIcon: folded ? "chevron.right" : "chevron.down").font(.caption2)
                        Image(deskIcon: "point.3.connected.trianglepath.dotted").foregroundStyle(.indigo)
                        Text(en ? "Agents" : "智能体协作").fontWeight(.semibold)
                        if active > 0 {
                            let count = "\(active)/\(journal.children.count)"
                            Text(en ? "\(count) running" : "\(count) 进行中").monospacedDigit().foregroundStyle(.indigo)
                        } else {
                            Text("\(journal.children.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }.buttonStyle(.plain)
                Spacer()
                if let tokens = journal.tokens {
                    Text("\(tokens.formatted()) tokens").monospacedDigit().foregroundStyle(.secondary)
                }
                Button(en ? "Activity" : "执行记录") { selected = journal.root }.buttonStyle(.borderless)
            }
            if !folded {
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
            }.padding(DeskSurfaceStyle.contentInset)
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
