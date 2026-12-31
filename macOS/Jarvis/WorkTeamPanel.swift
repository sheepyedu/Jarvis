import SwiftUI

/// A queued message uses the same stamp and identifier as the eventual transcript row.
/// The user's editable message queue lives in the composer and is never mixed into this one.
struct WorkWaitingPeerRows: View {
    @ObservedObject var work: WorkSession
    var body: some View {
        ForEach(work.inbox) { item in
            WorkPeerMessage(stamp: item.stamp, text: item.text, waiting: true) {
                work.discard(item)
            }.id(item.id)
        }
    }
}

struct WorkPeerMessage: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var tabs = WorkTabs.shared
    let stamp: WorkPeerStamp
    let text: String
    var waiting = false
    var discard: (() -> Void)?
    @State private var expanded = false
    private var sender: WorkSession? { tabs.target(.native(stamp.sender)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Button {
                    if let chat = sender?.homeThread { app.openChat(chat) }
                } label: {
                    HStack(spacing: 7) {
                        WorkBadge(agent: stamp.provider, size: 17)
                        Text(stamp.provider.title).fontWeight(.semibold)
                        Text(verbatim: stamp.title).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                        if sender != nil { Image(deskIcon: "arrow.up.right").font(.caption2) }
                    }
                }.buttonStyle(.plain).disabled(sender == nil)
                    .help(sender == nil ? app.t("来源会话已关闭", "Source session closed") : app.t("打开来源会话", "Open sender"))
                Spacer(minLength: 6)
                Label(waiting ? app.t("排队中", "Queued") : app.t("智能体消息", "Agent message"),
                      deskIcon: waiting ? "clock" : "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(.indigo).fixedSize()
                if let discard {
                    Button(action: discard) { Image(deskIcon: "xmark.circle").frame(width:22,height:22) }
                        .buttonStyle(DeskActionStyle(subdued: true)).help(app.t("取消排队", "Cancel queued message"))
                }
            }.deskFont(.callout)
            Text(verbatim: text).textSelection(.enabled).lineLimit(expanded ? nil : 4)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if text.count > 90 || text.filter({$0 == "\n"}).count > 2 {
                Button(expanded ? app.t("收起", "Show less") : app.t("展开消息", "Show message")) {
                    expanded.toggle()
                }.buttonStyle(.link).deskFont(.caption)
            }
        }.padding(.horizontal, 13).padding(.vertical, 10)
            .background(.indigo.opacity(0.055), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.indigo.opacity(0.17)))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The route and text alone cannot identify an edit. Users can switch
/// A → B → A or retype the same text while a delivery is in flight.
struct TeamMessageDraft<Route: Equatable> {
    struct Attempt {
        let id = UUID()
        let target: Route
        let revision: UInt64
        let body: String
    }
    private(set) var destination: Route?
    private(set) var receipt = ""
    private var request: UUID?
    private var revision: UInt64 = 0
    var message = "" {
        didSet {
            if message != oldValue { revision &+= 1; receipt = "" }
        }
    }
    var canSend: Bool {
        destination != nil && request == nil && message.utf8.count <= 8192 &&
            !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    mutating func select(_ route: Route?) {
        request = nil
        destination = route
        message = ""
        receipt = ""
    }
    mutating func begin(to route: Route) -> Attempt? {
        guard destination == route, canSend else { return nil }
        let attempt = Attempt(target: route, revision: revision, body: message)
        request = attempt.id
        return attempt
    }
    mutating func finish(_ attempt: Attempt, status: String, clear: Bool) {
        guard request == attempt.id, destination == attempt.target else { return }
        request = nil
        guard revision == attempt.revision else { return }
        if clear { message = "" }
        receipt = status
    }
    mutating func disconnected(_ status: String) {
        request = nil
        receipt = status
    }
}

struct WorkTeamPanel: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @ObservedObject var work: WorkSession
    @ObservedObject private var tabs = WorkTabs.shared
    @Binding var draft: String
    @State private var outbox = TeamMessageDraft<WorkRoute>()
    @State private var showOrca = false
    @State private var native = false
    @State private var board = false
    @State private var addingRemote = false
    @State private var editingMember: UUID?
    @State private var editedName = ""
    @State private var renaming = false
    @State private var newName = ""
    @State private var editingOther: WorkPeerGroup?
    @State private var otherName = ""
    @State private var collapsed = Set<UUID>()
    @State private var refreshGroups = UUID()
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var members: [WorkSession] { work.localGroup }
    private var others: [WorkSession] { tabs.participants.filter { member in member !== work && work.links[member.route] == nil &&
        (member.homeThread == nil || (member.memoryApp === app && app.desk.chats.contains(where: { chat in chat.id == member.homeThread && !chat.archived && app.effectiveHomeAccess == .full }))) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                SheetHeading(t("多智能体", "Multi-agent"), "person.2", tone: .indigo)
                Spacer()
                Button(t("桌面会话", "Desktop chats")) { native = true }
                Button("Orca") { showOrca = true }
                DeskPanelClose(t("关闭", "Close"),
                               shortcut: outbox.destination == nil && !renaming ? .defaultAction : .cancelAction) { dismiss() }
            }
            Text(t("连接后，组内智能体可以互相发消息、查看工作进展、共同编辑各自的公告板。新消息会直接进入对话，忙碌时排队。请只加入你信任的会话。", "Group members can message each other, check progress and edit each other's boards. Messages appear in chat and wait their turn when busy. Only add trusted sessions."))
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DeskScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    groupCard
                    if !others.isEmpty {
                        Text(t("其他会话", "Other chats")).deskFont(.headline)
                        ForEach(otherGroups, id: \.id) { group in
                            otherCard(group, others.filter { $0.peerGroup?.id == group.id })
                        }
                        ForEach(others.filter { $0.peerGroup == nil }, id: \.tab) { other in local(other) }
                    }
                    ForEach(work.links.keys.filter(\.external).sorted { $0.id < $1.id }) { route in
                        HStack {
                            Label(work.links[route] ?? "Orca", deskIcon: "arrow.up.forward.app").lineLimit(1)
                            Text("Orca · " + t("无记忆","No memory")).deskFont(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button(t("发消息", "Message")) { outbox.select(route) }
                            Button(t("断开", "Unlink")) { work.unlink(route) }
                        }
                    }
                }.padding(2)
            }
            if let destination = outbox.destination {
                Divider()
                HStack {
                    Text(t("发给", "To")).foregroundStyle(.secondary)
                    Text(work.links[destination] ?? t("会话已断开", "Chat disconnected")).fontWeight(.medium).lineLimit(1)
                    Spacer()
                    Button { outbox.select(nil) } label: { Image(deskIcon: "xmark").frame(width:22,height:22) }
                        .buttonStyle(DeskActionStyle(subdued: true)).accessibilityLabel(t("关闭", "Close"))
                }
                HStack {
                    TextField(t("把任务发给这个会话", "Send a task to this chat"), text: $outbox.message, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...4)
                        .chatReturn {send(to:destination)}
                    Button(t("发送", "Send")) { send(to: destination) }
                        .disabled(!outbox.canSend || work.sending || work.links[destination] == nil)
                }
            }
            if !outbox.receipt.isEmpty { Text(outbox.receipt).deskFont(.callout).foregroundStyle(.secondary) }
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 650, height: 500).onExitCommand {dismiss()}
            .onChange(of: work.links) { _, links in
                if let route = outbox.destination, links[route] == nil { outbox.disconnected(unavailable) }
            }
            .onChange(of: work.route) { _, _ in outbox.select(nil) }
            .deskAlert(
                t("重命名协作组", "Rename group"),
                isPresented: Binding(get: { editingOther != nil }, set: { if !$0 { editingOther = nil } }),
                presenting: editingOther, input: (t("组名", "Group name"), $otherName)
            ) { group in
                DeskAlertButton(t("取消","Cancel"),role:.cancel) {}
                DeskAlertButton(t("保存","Save"), isDefault: true) {
                    var changed = group
                    changed.name = String(otherName.trimmingCharacters(in:.whitespacesAndNewlines).prefix(56))
                    WorkHistory.shared.rename(changed,in:app)
                    refreshGroups = UUID()
                }
            }
            .deskSheet(isPresented:$addingRemote) { RemoteTeamMemberSheet(work:work) }
            .deskSheet(isPresented: $native) { NativeTargetPicker() }
            .deskSheet(isPresented: $showOrca) { WorkOrcaPanel(work: work) }
            .deskSheet(isPresented: $board) { SharedWorkspacePanel(work: work) }
    }
    private var otherGroups: [WorkPeerGroup] {
        var seen = Set<UUID>()
        return others.compactMap(\.peerGroup).filter { seen.insert($0.id).inserted }
    }
    private func otherCard(_ group:WorkPeerGroup, _ chats:[WorkSession]) -> some View {
        let folded = collapsed.contains(group.id)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Button {
                    if folded { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
                } label: {
                    HStack {
                        Image(deskIcon:folded ? "chevron.right":"chevron.down").font(.caption)
                        Image(deskIcon:"person.2.fill").foregroundStyle(app.accent)
                        Text(group.title(app.english)).deskFont(.headline).lineLimit(1)
                        Text(String(chats.count)).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
                Button { editingOther=group; otherName=group.name } label:{Image(deskIcon:"pencil").frame(width:22,height:22)}
                    .buttonStyle(DeskActionStyle(subdued: true)).help(t("重命名协作组","Rename group"))
                Spacer()
                if let first = chats.first, !work.groupConflict(with:first) {
                    Button(t("合并组","Merge group")) { work.connect(first) }.buttonStyle(.deskPrimary)
                } else { Text(t("协作授权或公告板不同","Separate board or permissions")).deskFont(.caption) }
            }
            if !folded {
                ForEach(chats,id:\.tab) { member in Divider(); local(member,grouped:true) }
            }
        }.padding(14).background(.indigo.opacity(0.045),in:.rect(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).stroke(.indigo.opacity(0.16)))
            .id(group.id.uuidString+refreshGroups.uuidString)
    }
    private var groupCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Image(deskIcon: "person.2.fill").foregroundStyle(.indigo)
                if renaming {
                    TextField(t("组名", "Group name"), text: $newName).textFieldStyle(.roundedBorder)
                        .onSubmit { rename() }
                    Button(t("保存", "Save")) { rename() }
                } else {
                    Text(work.peerGroup?.title(app.english) ?? t("当前会话", "Current chat")).deskFont(.headline).lineLimit(1)
                    if let group = work.peerGroup {
                        Text("\(members.count)").monospacedDigit().foregroundStyle(.secondary)
                        Button {
                            newName = group.name
                            renaming = true
                        } label: { Image(deskIcon: "pencil").frame(width:22,height:22) }
                            .buttonStyle(DeskActionStyle(subdued: true))
                            .help(t("重命名协作组", "Rename group"))
                    }
                }
                Spacer()
                Button(t("公告板", "Bulletin board")) { board = true }
                if work.peerGroup != nil {
                    Button(t("退出组", "Leave group")) { work.leaveGroup(); outbox.select(nil) }
                }
            }
            ForEach(members, id: \.tab) { member in
                Divider()
                local(member)
            }
            if let group = work.peerGroup, let team = group.runtimeID, let owner = group.owner {
                BoundTeamRows(work:work,team:team,owner:owner).id(team)
            }
            Divider()
            DeskMenu(indicator: true) {
                ForEach(WorkAgent.allCases) { provider in
                    DeskMenuAction(provider.title) {
                        let child = tabs.add(from: work)
                        if child.surface == .desktop { child.surface = .chat }
                        if child.agent != provider { child.update(agent: provider, directory: work.folder) }
                        child.changeMemory(work.memoryScope)
                        if work.remoteServerID != nil { child.folder = app.projectRoot }
                        guard work.connect(child) else {
                            child.error = t("无法加入当前协作组。", "Could not join this group.")
                            return
                        }
                        dismiss()
                    }
                }
            } label: {
                Label(t("新建对话并加入", "New chat in group"), deskIcon: "plus.circle")
            }.fixedSize().disabled(tabs.other.count >= 24)
            Button { addingRemote = true } label: {
                Label(t("添加远程成员","Add remote member"),deskIcon:"server.rack")
            }.disabled(tabs.other.count >= 24 || !work.canCollaborate)
            if work.boardSyncIssue {
                Text(t("公告板暂时无法同步。点「公告板」重新连接。", "Board sync interrupted. Open the board to retry."))
                    .foregroundStyle(.orange).deskFont(.caption)
            }
        }.padding(14).background(.indigo.opacity(0.05), in: .rect(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.indigo.opacity(0.3)))
    }
    private func local(_ other: WorkSession, grouped: Bool = false) -> some View {
        HStack(spacing: 10) {
            WorkBadge(agent: other.agent, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if editingMember == other.address {
                        TextField(t("成员名称","Display name"),text:$editedName).frame(maxWidth:130)
                            .onSubmit { other.renameMember(editedName); editingMember = nil }
                        Button { other.renameMember(editedName); editingMember = nil } label: { Image(deskIcon:"checkmark").frame(width:22,height:22) }
                            .buttonStyle(DeskActionStyle(subdued: true)).accessibilityLabel(t("保存", "Save"))
                    } else {
                        Text(other.displayName.isEmpty ? other.agent.title : other.displayName).fontWeight(.medium).lineLimit(1)
                        Button { editingMember = other.address; editedName = other.teamName } label: { Image(deskIcon:"pencil").frame(width:22,height:22) }
                            .buttonStyle(DeskActionStyle(subdued: true)).accessibilityLabel(t("重命名成员", "Rename member"))
                    }
                    Text(other.hostLabel).lineLimit(1).deskFont(.caption).foregroundStyle(.indigo)
                    Text(other.memoryScope.mode == .off ? t("无记忆","No memory") : other.memoryScope.mode.title(app.english) + t("记忆"," memory"))
                        .deskFont(.caption).foregroundStyle(.secondary)
                    Text(other === work ? t("当前", "Current") : other.active ? t("忙碌", "Busy") : t("空闲", "Idle"))
                        .deskFont(.caption).foregroundStyle(.secondary)
                    if !grouped, let group = other.peerGroup, group.id != work.peerGroup?.id {
                        Text(group.title(app.english) + " · " + String(other.localGroup.count))
                            .deskFont(.caption).lineLimit(1).foregroundStyle(.indigo)
                    }
                }
                let title = other.homeThread.flatMap { id in app.desk.chats.first { $0.id == id }?.title }
                Text(verbatim: title.map { "Jarvis · " + $0 } ?? other.tabTitle)
                    .lineLimit(1).truncationMode(.middle).deskFont(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            WorkCopy(text: other.route.id, title: t("复制会话 ID", "Copy session ID"))
            if !grouped && other !== work {
                if work.links[other.route] != nil {
                    if let report = other.latest?.primary?.report {
                        Button(t("引用", "Quote")) {
                            draft += "\n[\(other.agent.title)]\n" + report
                            dismiss()
                        }
                    }
                    Button(t("发消息", "Message")) { outbox.select(other.route) }
                    Button(t("移出", "Remove")) { work.unlink(other.route) }
                } else if work.groupConflict(with: other) {
                    Text(t("请检查协作权限和组成员资格", "Check collaboration access and membership"))
                        .deskFont(.caption).foregroundStyle(.secondary)
                } else {
                    Button(other.localGroup.count > 1 ? t("合并组", "Merge group") : t("加入", "Add")) {
                        work.connect(other)
                    }.buttonStyle(.deskPrimary)
                }
            }
        }
    }
    private func rename() {
        work.renameGroup(newName)
        if let group = work.peerGroup { WorkHistory.shared.rename(group,in:app) }
        renaming = false
    }
    private var unavailable: String {
        t("目标会话已不可用，请检查连接。", "Chat unavailable. Check the connection.")
    }
    private func send(to destination: WorkRoute) {
        guard !work.sending, let attempt = outbox.begin(to: destination) else { return }
        let source = work.route
        guard work.links[destination] != nil else {
            outbox.finish(attempt, status: unavailable, clear: false)
            return
        }
        if let local = tabs.target(destination) {
            let answer = local.receive(attempt.body, from: source)
            if answer.hasPrefix("running") || answer.hasPrefix("queued") {
                let status = answer.hasPrefix("running") ? t("已送达，正在处理。", "Delivered and running.") :
                    t("已送达，当前一轮结束后自动处理。", "Delivered. Will run after the current turn.")
                outbox.finish(attempt, status: status, clear: true)
            } else {
                let status = t("发送失败，请检查两边的协作工具、工作目录和记忆范围。", "Check both chats' tools, working folders and memory scopes.")
                outbox.finish(attempt, status: status, clear: false)
            }
        } else if destination.external {
            Task { @MainActor in
                guard work.route == source, work.links[destination] != nil else {
                    outbox.finish(attempt, status: unavailable, clear: false)
                    return
                }
                do {
                    let result = try await work.post(attempt.body, to: destination)
                    guard work.route == source, work.links[destination] != nil, result.route == destination else {
                        outbox.finish(attempt, status: unavailable, clear: false)
                        return
                    }
                    outbox.finish(attempt, status: result.label(app.english), clear: true)
                } catch {
                    let status = t("请核对目标会话的实际接收情况。", "Delivery uncertain. Check the destination.")
                    outbox.finish(attempt, status: status, clear: false)
                }
            }
        } else {
            outbox.finish(attempt, status: unavailable, clear: false)
        }
    }
}

/// Native clients retain their own execution and consent. Their board actor
/// never impersonates a Work process or a sender with local memory.
private struct BoundTeamRows: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var work: WorkSession
    let team:String
    let owner:UUID
    struct Proxy: Identifiable {
        let id:String, name:String, kind:String, target:String, provider:WorkAgent
    }
    @State private var rows = [Proxy]()
    @State private var editing = ""
    @State private var name = ""
    @State private var problem = ""
    private func update(_ op:String = "team.show", member:String? = nil) async {
        guard work.peerGroup?.runtimeID == team, work.peerGroup?.owner == owner else { return }
        let authority = JarvisNode(id:owner,remote:"")
        var fields:JarvisNode.Object = ["team":team]
        if let member { fields["member"] = member }
        if op == "team.member.rename" { fields["display_name"] = name }
        do {
            let result = try await authority.call(op,fields,host:true)
            rows = (result["members"] as? [JarvisNode.Object] ?? []).compactMap { row in
                guard let target = row["target_id"] as? String, let id = row["id"] as? String,
                      let label = row["display_name"] as? String, let provider = WorkAgent(rawValue:row["provider"] as? String ?? "") else { return nil }
                return Proxy(id:id,name:label,kind:row["kind"] as? String ?? "desktop",target:target,provider:provider)
            }
            editing = ""; problem = ""
        } catch { problem = error.localizedDescription }
    }
    var body: some View {
        VStack(spacing:8) {
            ForEach(rows) { row in
                Divider()
                HStack {
                    WorkBadge(agent:row.provider,size:22)
                    if editing == row.id {
                        TextField(app.t("成员名称","Display name"),text:$name)
                            .onSubmit { Task { await update("team.member.rename",member:row.id) } }
                        Button(app.t("保存","Save")) { Task { await update("team.member.rename",member:row.id) } }
                    } else {
                        Text(row.name).lineLimit(1)
                        Button { editing = row.id; name = row.name } label: { Image(deskIcon:"pencil").frame(width:22,height:22) }
                            .buttonStyle(DeskActionStyle(subdued: true)).accessibilityLabel(app.t("重命名成员", "Rename member"))
                    }
                    Text((row.kind == "orca" ? "Orca" : "Desktop") + app.t(" · 无记忆"," · No memory"))
                        .foregroundStyle(.secondary).deskFont(.caption)
                    Spacer()
                    WorkCopy(text:row.id,title:app.t("复制成员 ID","Copy member ID"))
                    Button(app.t("移出","Remove")) { Task { await update("team.member.remove",member:row.id) } }
                }.help(app.t("原生客户端只接收明确派发的材料，不自动同步公告板。","Native chats receive only explicit deliveries. Board sync is unavailable."))
            }
            if !problem.isEmpty { Text(problem).deskFont(.caption).foregroundStyle(.orange) }
        }.task { await update() }
    }
}
