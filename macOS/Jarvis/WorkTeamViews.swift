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
        case .running: Aizuri.lake
        case .done: Aizuri.jade
        case .failed: Aizuri.warning
        default: Aizuri.caption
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
                        Image(systemName: folded ? "chevron.right" : "chevron.down").font(.caption2)
                        Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Aizuri.accent)
                        Text(en ? "Agents" : "智能体协作").fontWeight(.semibold)
                        if active > 0 {
                            let count = "\(active)/\(journal.children.count)"
                            Text(en ? "\(count) running" : "\(count) 进行中").monospacedDigit().foregroundStyle(Aizuri.accent)
                        } else {
                            Text("\(journal.children.count)").monospacedDigit().foregroundStyle(Aizuri.secondary)
                        }
                    }
                }.buttonStyle(.plain)
                Spacer()
                if let tokens = journal.tokens {
                    Text("\(tokens.formatted()) tokens").monospacedDigit().foregroundStyle(Aizuri.secondary)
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
                                Image(systemName: "arrow.turn.down.right").foregroundStyle(Aizuri.caption)
                            }
                            Image(systemName: member.phase.icon).foregroundStyle(member.phase.tint)
                            Text(verbatim: member.title).fontWeight(.medium).lineLimit(1).frame(
                                maxWidth: 145, alignment: .leading)
                            Text(verbatim: member.note).foregroundStyle(Aizuri.secondary).lineLimit(1).frame(
                                maxWidth: .infinity, alignment: .leading)
                            Text(member.phase.title(en)).font(.caption.weight(.medium)).foregroundStyle(member.phase.tint)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(member.phase.tint.opacity(0.10), in: .rect(cornerRadius: 4))
                            Image(systemName: "chevron.right").foregroundStyle(Aizuri.caption).font(.caption)
                        }.frame(height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.font(.callout).padding(13).printSurface(Aizuri.field)
            .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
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
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let currentID = journal.memberID(selection ?? initial)
        let current = journal.members.first { $0.id == currentID } ?? journal.primary
        VStack(spacing: 0) {
            HStack {
                Label(en ? "Activity" : "执行记录", systemImage: "point.3.connected.trianglepath.dotted").font(
                    .title3.weight(.semibold))
                Spacer()
                Button(en ? "Done" : "完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(journal.members) { member in
                            Button {
                                selection = member.id
                                draft = ""
                                notice = ""
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: member.phase.icon).foregroundStyle(member.phase.tint)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: member.title).fontWeight(.medium).lineLimit(1)
                                        Text(
                                            member.id == journal.root
                                                ? (en ? "Lead" : "主智能体") : member.phase.title(en)
                                        )
                                        .font(.caption).foregroundStyle(Aizuri.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }.padding(10).background(
                                    member.id == current?.id ? Aizuri.selected : Aizuri.field,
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
        }.frame(width: 786, height: 530).sheetTint(Aizuri.accent)
    }
    private func detail(_ item: WorkJournal.Member) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: item.title).font(.headline).lineLimit(1)
                Text(verbatim: item.model).font(.caption).foregroundStyle(Aizuri.secondary).lineLimit(1)
                Spacer()
                if let finish = item.finished {
                    Text("\(Int(max(0,finish.timeIntervalSince(item.started))))s").foregroundStyle(Aizuri.secondary)
                } else {
                    Text(item.started, style: .timer).monospacedDigit().foregroundStyle(Aizuri.secondary).fixedSize()
                }
                WorkCopy(text: item.id, title: en ? "Copy ID" : "复制智能体 ID")
            }
            if let parent = journal.members.first(where: { $0.id == item.parent }) {
                Button {
                    selection = parent.id
                    draft = ""
                    notice = ""
                } label: {
                    Label(parent.title, systemImage: "arrow.turn.left.up").font(.callout)
                }.buttonStyle(.borderless)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !item.task.isEmpty {
                        Text(verbatim: item.task).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .printSurface(Aizuri.well, radius: 8)
                    }
                    ForEach(item.entries) { entry in
                        if entry.body != item.result || entry.label != "Message" {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: entry.phase.icon).foregroundStyle(entry.phase.tint)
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
                                        Text(entry.time, style: .time).font(.caption).foregroundStyle(Aizuri.caption)
                                    }
                                    if entry.label == "Message" && !entry.body.isEmpty {
                                        if entry.phase == .running {
                                            StreamText(text: entry.body, english: en).equatable()
                                        } else {
                                            WorkReply(source: entry.body, english: en).equatable()
                                        }
                                    } else if !entry.body.isEmpty {
                                        Text(verbatim: entry.body).font(
                                            entry.label == "Shell" ? .system(.caption, design: .monospaced) : .callout
                                        ).foregroundStyle(Aizuri.secondary)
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
                    TextField(en ? "Message this agent" : "向此智能体补充信息", text: $draft).insetField().chatReturn(enabled:!draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) {send(item,driver)}
                    Button(en ? "Send" : "发送") { send(item, driver) }.disabled(draft.isEmpty)
                    Button(en ? "Stop" : "停止", role: .destructive) {
                        if !driver.control(item.id, body: "", stop: true) { notice = en ? "Turn ended" : "当前轮已结束" }
                    }
                }
                if !notice.isEmpty { Text(notice).foregroundStyle(Aizuri.secondary).font(.caption) }
            }
        }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
