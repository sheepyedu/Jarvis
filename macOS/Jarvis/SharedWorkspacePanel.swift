import SwiftUI

/// A workspace is owned by an identity, independent from which Work tab is visible.
struct SharedWorkspacePanel: View {
    typealias Object = JarvisNode.Object
    @EnvironmentObject var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @ObservedObject var work: WorkSession
    @ObservedObject private var exports = SharedDirectory.shared
    @State private var showGuide=false
    @ObservedObject private var servers = RemoteHostStore.shared
    @State private var manualDocument = false
    private var automatic: Bool { selectedDoc?["autoBoard"] as? Bool == true }
    private var host: String { work.collaborationHost }
    @State private var busy = false
    private var canMessage:Bool {
        !busy && !run.isEmpty && !(recipient.isEmpty && replying.isEmpty) && !note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    private func postMessage() {
        guard canMessage else{return}
        perform {
            if replying.isEmpty {
                _ = try await endpoint.call(
                    "send",
                    [
                        "run": run, "to": recipient, "kind": "question",
                        "text": note, "attachments": attachment.isEmpty ? [] : [attachment],
                    ])
            } else {
                _ = try await endpoint.call("reply", ["id": replying, "text": note])
                replying = ""
            }
            note = ""
            try await reload()
        }
    }
    @State private var notice = ""
    @State private var page = 0
    @State private var docs: [Object] = []
    @State private var people: [Object] = []
    @State private var mail: [Object] = []
    @State private var runs: [Object] = []
    @State private var tasks: [Object] = []
    @State private var gates: [Object] = []
    @State private var prompts: [WorkerQuestion] = []
    @State private var dependencies: Set<String> = []
    @State private var decision = ""
    private var runOwner: Bool {
        runs.contains { $0["id"] as? String == run && $0["owner"] as? String == endpoint.actorID }
    }
    @State private var selected = ""
    @State private var loadedDocument = ""
    @State private var target = ""
    @State private var recipient = ""
    @State private var run = ""
    @State private var draft = ""
    @State private var note = ""
    @State private var bodyDraft = ""
    @State private var section = ""
    @State private var base = 0
    @State private var through = 0
    @State private var offline = false
    @State private var offerRole = ""
    @State private var shareName = ""
    @State private var shareBody = ""
    @State private var reviewedRevision = 0
    @State private var grantEpoch = -1
    @State private var changes: [Object] = []
    @State private var files: [Object] = []
    @State private var pending: [Object] = []
    @State private var conflict = ""
    @State private var attachment = ""
    @State private var replying = ""
    @State private var confirmStop = false
    @State private var sharingFile: URL?
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var endpoint: JarvisNode { work.node }
    private var selectedDoc: Object? { docs.first { $0["id"] as? String == selected } }
    private var editable: Bool {
        let role = (selectedDoc?["roles"] as? [String: String])?[endpoint.actorID]
        return role == "owner" || role == "write"
    }
    private var isOwner: Bool { selectedDoc?["owner"] as? String == endpoint.actorID }
    private var heads: [Object] {
        var sections = [String: Object]()
        for row in changes { if let k = row["section"] as? String { sections[k] = row } }
        return sections.values.sorted { ($0["rev"] as? Int ?? 0) < ($1["rev"] as? Int ?? 0) }
    }
    private var availableIdentities: [String] {
        let occupied = Set(WorkTabs.shared.all.map { $0.address.uuidString })
        return work.savedParticipants.keys.filter { !occupied.contains($0) }.sorted()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SheetHeading(t("公告板", "Bulletin board"), "rectangle.3.group.bubble.left.fill", tone: app.accent)
                Button { showGuide.toggle() } label:{Image(deskIcon:"info.circle")}
                    .deskBarControl(selected: showGuide).help(t("共享原理、权限与跨设备协作","Sharing, roles and cross-device collaboration"))
                    .deskPopover(isPresented:$showGuide) {
                        VStack(alignment:.leading,spacing:12) {
                            Label(t("组内共享公告板", "Group boards"),deskIcon:"person.2").deskFont(.headline)
                            Text(t("在「多智能体」中加入本机或远程会话。同组成员可以共同读写公告板，也能查看历史和附件。加入前请核对成员。",
                                   "Add local or remote chats in Multi-agent. Members can edit group boards and see their history and attachments. Check who joins."))
                            Text(t("静默保存会记录一个版本。需要对方立即处理时，请给组员发消息。如遇同时编辑，请刷新后核对差异。",
                                   "Saving quietly records a revision. Message a teammate for an immediate response. If edits overlap, refresh and compare the changes."))
                            Text(t("退出后将失去组内共享权限。单独授权的文档仍按各自权限共享。远程成员无法读取本机记忆。",
                                   "Leaving ends group access. Separate documents keep their individual permissions. Remote members cannot read local memory."))
                        }.deskFont(.callout).lineSpacing(3).fixedSize(horizontal:false,vertical:true).padding(20).frame(width:400)
                    }
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if work.sharing {
                    Label(host.isEmpty ? "Mac" : host, deskIcon: host.isEmpty ? "desktopcomputer" : "network")
                        .foregroundStyle(.secondary)
                    Button {
                        perform {
                            if work.boardSyncIssue || docs.isEmpty { try await work.ensureBoard() }
                            try await reload()
                        }
                    } label: {
                        Image(deskIcon: "arrow.clockwise")
                    }.deskBarControl().accessibilityLabel(t("刷新","Refresh"))
                }
                DeskPanelClose(t("关闭", "Close")) { dismiss() }
            }
            if work.sharing {
                DeskPageTabs(t("协作页面", "Workspace pages"), selection: $page, [
                    .init(0, t("公告板", "Boards")),
                    .init(1, t("任务与回执", "Tasks & receipts")),
                    .init(2, t("身份与设备", "Identity & devices"))
                ])
                if page == 0 { documents } else if page == 1 { dispatches } else { settings }
            } else if busy {
                Spacer()
                ProgressView(t("正在打开公告板…", "Opening bulletin board…"))
                Spacer()
            } else {
                settings
            }
            if !notice.isEmpty { Text(notice).deskFont(.callout).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .padding(DeskSurfaceStyle.contentInset).frame(width: 820, height: 605).disabled(busy)
        .onChange(of: work.documentUnread) { _, _ in
            guard work.sharing, !busy, !offline, page == 0 else { return }
            perform { try await reload() }
        }
        .task(id: "\(page)-\(run)-\(endpoint.actorID)-\(endpoint.remote)") {
            prompts = []
            guard page == 1, !run.isEmpty else { return }
            let origin = endpoint, current = run
            while !Task.isCancelled {
                if !busy, runOwner, !offline {
                    do {
                        let rows = try await WorkerQuestion.pending(origin, run: current)
                        guard !Task.isCancelled, origin == endpoint, current == run else { return }
                        if !busy && prompts != rows { prompts = rows }
                    } catch { if !Task.isCancelled { prompts = [] } }
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .onAppear {
            perform {
                try await work.ensureBoard()
                try await reload()
            }
        }
        .deskSheet(isPresented: Binding(get: { !offerRole.isEmpty }, set: { if !$0 { offerRole = "" } })) { shareReview }
        .deskAlert(t("撤销此协作身份？", "Revoke this collaboration identity?"), isPresented: $confirmStop) {
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(t("撤销", "Revoke"), role: .destructive) {
                perform {
                    try await work.stopSharing()
                    dismiss()
                }
            }
        }
        .deskAlert(
            t("向文档成员共享所选文件？", "Share file with document members?"),
            isPresented: Binding(get: { sharingFile != nil }, set: { if !$0 { sharingFile = nil } }),
            presenting: sharingFile
        ) { file in
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(t("共享", "Share")) {
                perform {
                    _ = try await endpoint.publish(file, doc: selected)
                    try await reload()
                }
            }
        } message: { file in
            Text(verbatim: file.lastPathComponent)
        }
    }
    private var shareReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            SheetHeading(t("为成员选择共享范围", "Choose what to share"), "lock.shield", tone: app.accent)
            let name = people.first { $0["id"] as? String == target }?["title"] as? String ?? ""
            let role = offerRole == "read" ? t("只读", "Read only") : t("可编辑", "Can edit")
            Text([name, String(target.suffix(6)), role].joined(separator: " · "))
            Text(
                t(
                    "新副本只包含下面填写的内容，独立记录后续版本。原文档的文件、标题、修订历史和成员信息不会带过去。",
                    "A new copy contains only the text below. Original files, title, revisions and membership stay private."
                )
            ).deskFont(.callout)
            TextField(t("新副本的标题", "New copy title"), text: $shareName).textFieldStyle(.roundedBorder)
            TextEditor(text: $shareBody).deskNativeScrollBar().deskFont(.body).scrollContentBackground(.hidden).sheetInset(10)
                .accessibilityLabel(t("共享内容", "Shared content"))
            HStack {
                Button(t("取消", "Cancel")) { offerRole = "" }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(t("创建并共享副本", "Share new copy")) {
                    let args: Object = [
                        "doc": selected, "member": target, "role": offerRole, "title": shareName,
                        "section": t("交付内容", "Shared material"), "body": shareBody, "through": reviewedRevision,
                    ]
                    offerRole = ""
                    perform {
                        let published = try await endpoint.call("doc.publish", args, host: true)
                        selected = published["id"] as? String ?? ""
                        clearEdit()
                        try await reload()
                    }
                }.buttonStyle(.deskPrimary).disabled(
                    shareName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || shareBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Divider()
            Text(
                t(
                    "仅在对方可查看原文档的全部历史、附件及以后更新时使用下方操作。",
                    "Only use the action below if this member may see all history, attachments and future changes.")
            ).foregroundStyle(.secondary).deskFont(.callout)
            Button(t("授权原文档及全部历史", "Grant access to the original and its history"), role: .destructive) {
                let args: Object = [
                    "doc": selected, "member": target, "role": offerRole, "reviewed_through": reviewedRevision,
                ]
                offerRole = ""
                perform {
                    _ = try await endpoint.call("doc.member", args, host: true)
                    try await reload()
                }
            }
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 490, height: 460)
    }
    private var settings: some View {
        DeskScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(t("当前会话", "This session"), deskIcon: "person.crop.circle").deskFont(.headline)
                Text(endpoint.actorID).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                Label(t("自动跨设备协作", "Automatic cross-device collaboration"), deskIcon:"network").deskFont(.headline)
                Text(t("公告板保存在这台 Mac 上。本机和已连接服务器上的智能体加入同一协作组后，会自动共享组内公告板。只有组员可以访问，无需填写 SSH 别名。",
                       "Boards stay on this Mac. Agents on this Mac and connected servers automatically share their group’s boards. Only group members have access. No SSH alias is needed."))
                    .foregroundStyle(.secondary)
                ForEach(servers.profiles.filter { $0.sshEnabled && $0.contact != .refused }) { server in
                    HStack {
                        Label(server.label,deskIcon:"server.rack")
                        Spacer()
                        if servers.runtimeState(server.id).phase == .reconnecting {
                            Text(t("重连中", "Reconnecting")).foregroundStyle(.orange)
                        } else if server.contact == .live {
                            Text(t("已连接", "Connected")).foregroundStyle(.green)
                        } else {
                            Text(t("未连接", "Offline")).foregroundStyle(.secondary)
                        }
                    }
                }
                if work.peerGroup == nil && !availableIdentities.isEmpty {
                    Divider()
                    Text(t("继续之前的协作身份", "Continue an existing workspace identity")).deskFont(.headline)
                    ForEach(availableIdentities, id: \.self) { key in
                        Button((work.savedParticipants[key] ?? "") + " · " + key.prefix(8)) {
                            guard let id = UUID(uuidString: key), !work.active, work.lines.isEmpty else { return }
                            work.disconnect()
                            work.address = id
                            clearEdit()
                            docs = []; changes = []; files = []; people = []; run = ""; selected = ""
                            perform {
                                try await work.ensureBoard()
                                try await reload()
                                page = 0
                            }
                        }.disabled(work.active || !work.lines.isEmpty)
                    }
                }
                if work.sharing {
                    Text(t("协作节点", "Workspace host") + " · " + (host.isEmpty ? "Mac" : host))
                    Text(
                        t(
                            "组员可以共同读写组内公告板。单独授权的文档按你选择的权限共享。撤销身份会结束此会话的访问。",
                            "Group members can read and edit group boards. Separate documents follow individual grants. Revoking this identity ends its access.")
                    )
                    .foregroundStyle(.secondary)
                    Button(t("撤销当前身份", "Revoke identity"), role: .destructive) { confirmStop = true }
                        .disabled(work.active || work.sending)
                    Divider()
                    Text(t("待同步或冲突", "Pending or conflicted") + " · \(pending.count)").deskFont(.headline)
                    ForEach(pending.indices, id: \.self) { i in
                        let row = pending[i]
                        Text((row["conflict"] as? String) ?? (row["id"] as? String ?? "")).textSelection(.enabled)
                        if let key = row["id"] as? String {
                            Button(t("移除待同步副本", "Discard pending copy"), role: .destructive) {
                                perform {
                                    _ = try await endpoint.call("sync.drop", ["id": key], host: true)
                                    try await reload()
                                }
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }.background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 16))
    }
    private func participant(_ selection: Binding<String>) -> some View {
        DeskPicker(t("参与者", "Participant"), selection: selection) {
            Text(t("仅自己", "Just me")).tag("")
            ForEach(people.indices, id: \.self) { i in
                let row = people[i]
                if let key = row["id"] as? String, key != endpoint.actorID {
                    Text((row["title"] as? String ?? "Work") + " · " + String(key.suffix(6))).tag(key)
                }
            }
        }.labelsHidden()
    }

    private var documents: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label(work.peerGroup?.title(app.english) ?? t("我的公告板", "My boards"), deskIcon: "person.2")
                    .deskFont(.headline).lineLimit(1)
                Text(work.peerGroup == nil ?
                    t("已为当前对话准备好公告板。加入协作组后，成员可以在这里查看和编辑。", "This board is ready. Join a group to share it with the other agents.") :
                    t("组员可以查看和编辑下方的组内公告板。", "Everyone in this group can read and edit its boards."))
                    .foregroundStyle(.secondary).deskFont(.caption).fixedSize(horizontal: false, vertical: true)
                DisclosureGroup(t("单独授权的文档", "Separate documents"), isExpanded: $manualDocument) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(t("文档标题", "Document title"), text: $draft).textFieldStyle(.roundedBorder)
                        participant($target)
                        Button(t("新建文档", "New document")) {
                            perform {
                                let created = try await endpoint.call(
                                    "doc.create", ["title": draft, "members": target.isEmpty ? [] : [target]], host: true)
                                selected = created["id"] as? String ?? ""
                                draft = ""
                                clearEdit()
                                try await reload()
                            }
                        }.disabled(draft.isEmpty || !bodyDraft.isEmpty)
                    }
                }
                Divider()
                DeskScrollView {
                    VStack(alignment: .leading) {
                        ForEach(docs.indices, id: \.self) { i in
                            let doc = docs[i]
                            let key = doc["id"] as? String ?? ""
                            Button {
                                selected = key
                                clearEdit()
                                perform { try await openDocument() }
                            } label: {
                                HStack {
                                    Image(deskIcon: doc["autoBoard"] as? Bool == true ? "rectangle.on.rectangle" : "doc")
                                    VStack(alignment:.leading, spacing:3) {
                                        Text(doc["title"] as? String ?? "").lineLimit(1).truncationMode(.middle)
                                        if let owner = doc["owner"] as? String, doc["autoBoard"] as? Bool == true {
                                            let name = work.localGroup.first(where: { $0.route.id == owner })?.agent.title ?? t("协作组","Group")
                                            Text(name + " · " + String(owner.suffix(6))).deskFont(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    let n = WorkSession.badgeUnread(doc)
                                    if n > 0 {
                                        Text("\(n)").foregroundStyle(app.accent)
                                    }
                                }.padding(9).background(
                                    key == selected ? app.accent.opacity(0.15) : Color.clear,
                                    in: .rect(cornerRadius: 9))
                            }.buttonStyle(.plain).disabled(!bodyDraft.isEmpty)
                        }
                    }
                }.deskScrollGutters(16)
            }.frame(width: 190)
            Divider()
            if let doc = selectedDoc {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(doc["title"] as? String ?? "").font(.headline.monospaced()).lineLimit(1)
                            .truncationMode(.middle).textSelection(.enabled)
                        WorkCopy(text: selected, title: t("复制公告板 ID", "Copy board ID"))
                        Text("v\(through)").foregroundStyle(.secondary)
                        Spacer()
                        if offline { Text(t("离线副本", "Offline")).foregroundStyle(.orange) }
                        Button(t("标为已读", "Mark read")) {
                            perform {
                                _ = try await endpoint.call(
                                    "doc.ack", ["doc": selected, "through": through, "reader": "person"], host: true)
                                try await reload()
                            }
                        }.disabled(offline || through == 0).help(
                            t("仅更新你的已读位置，智能体单独确认。", "Your own read position is independent of the agent’s."))
                    }
                    if automatic {
                        HStack(spacing: 7) {
                            ForEach(work.localGroup.prefix(5), id: \.tab) { member in
                                WorkBadge(agent: member.agent, size: 17).help(member.agent.title)
                            }
                            Text(t("可编辑", "Can edit") + " · " + String((doc["roles"] as? [String: String])?.count ?? 1))
                                .deskFont(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    if isOwner {
                        let exportsForDocument = exports.records(endpoint, doc: selected)
                        HStack {
                            if !exportsForDocument.isEmpty {
                                DeskMenu(t("已共享副本", "Shared copies") + " · " + String(exportsForDocument.count)) {
                                    ForEach(exportsForDocument) { row in
                                        DeskMenu(
                                            String(row.folder.deletingLastPathComponent().lastPathComponent) + " · "
                                                + String(row.id.suffix(6))
                                        ) {
                                            Text(t("已同步版本", "Synced revision") + " " + String(max(0, row.through)))
                                            if let failure = exports.failures[row.id] { Text(failure) }
                                            DeskMenuAction(t("在访达中显示", "Show in Finder")) {
                                                NSWorkspace.shared.activateFileViewerSelecting([row.folder])
                                            }
                                            DeskMenuAction(t("停止共享副本", "Stop exchange"), role: .destructive) {
                                                exports.stop(row.id)
                                            }
                                        }
                                    }
                                }.fixedSize()
                            }
                            Button {
                                let picker = NSOpenPanel()
                                picker.canChooseFiles = false
                                picker.canChooseDirectories = true
                                picker.prompt = t("共享本文档", "Share this document")
                                picker.message = t(
                                    "导出当前文档全文，持续同步。Updates 内提交的 .ready 文件会作为外部进展追加。",
                                    "Export and keep this document in sync. Files submitted through Updates will append external notes."
                                )
                                if picker.runModal() == .OK, let folder = picker.url {
                                    perform { try await exports.share(endpoint, doc: selected, in: folder) }
                                }
                            } label: {
                                Label(
                                    t("共享 Markdown 副本", "Share Markdown copy"), deskIcon: "folder.badge.plus")
                            }
                        }.controlSize(.small)
                    }
                    if isOwner && !automatic && !target.isEmpty {
                        HStack {
                            ForEach(["read", "write", "removed"], id: \.self) { role in
                                Button(
                                    role == "read"
                                        ? t("授权只读", "Allow read")
                                        : role == "write" ? t("授权编辑", "Allow edit") : t("移除成员", "Remove")
                                ) {
                                    if role != "removed" && through > 0
                                        && (doc["roles"] as? [String: String])?[target] == nil
                                    {
                                        shareName = ""
                                        shareBody = ""
                                        reviewedRevision = through
                                        offerRole = role
                                        return
                                    }
                                    perform {
                                        _ = try await endpoint.call(
                                            "doc.member", ["doc": selected, "member": target, "role": role],
                                            host: true)
                                        try await reload()
                                    }
                                }
                            }
                        }.controlSize(.small).disabled(!bodyDraft.isEmpty || offline)
                    }
                    DeskScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if heads.isEmpty && files.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label(t("从第一条进展开始", "Post the first update"), deskIcon: "square.and.pencil")
                                        .deskFont(.headline)
                                    Text(t("在下方写一条分工或约定，点「静默保存」。也可以让智能体把工作结果写在这块公告板上。",
                                           "Add a note or responsibilities below and choose Save quietly. You can also ask an agent to post results here."))
                                        .foregroundStyle(.secondary).deskFont(.callout).fixedSize(horizontal: false, vertical: true)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                    .background(app.accent.opacity(0.05), in: .rect(cornerRadius: 12))
                            }
                            ForEach(heads.indices, id: \.self) { i in
                                let row = heads[i]
                                if let key = row["section"] as? String, !key.hasPrefix("attachment:") {
                                    HStack {
                                        Text(key.components(separatedBy: " · note:").first ?? key).deskFont(.headline)
                                        Text(
                                            "v\(row["rev"] as? Int ?? 0) · "
                                                + String((row["author"] as? String ?? "").suffix(6))
                                        )
                                        .deskFont(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        if editable {
                                            Button(t("编辑", "Edit")) {
                                                base = row["rev"] as? Int ?? 0
                                                section = key
                                                bodyDraft = row["body"] as? String ?? ""
                                            }.disabled(!bodyDraft.isEmpty)
                                        }
                                    }
                                    WorkReply(source: row["body"] as? String ?? "", english: app.english).equatable()
                                }
                            }
                            ForEach(files.indices, id: \.self) { i in
                                Button {
                                    download(files[i])
                                } label: {
                                    Label(files[i]["name"] as? String ?? "", deskIcon: "arrow.down.doc")
                                }.buttonStyle(.link)
                            }
                            DisclosureGroup(t("修订历史", "Revision history") + " · \(changes.count)") {
                                ForEach(changes.indices.reversed().map { $0 }, id: \.self) { i in
                                    let row = changes[i]
                                    let key = row["section"] as? String ?? ""
                                    WorkspaceRevision(
                                        row: row,
                                        previous: changes[..<i].last(where: { $0["section"] as? String == key }),
                                        english: app.english)
                                }
                            }.foregroundStyle(.secondary)
                            if !conflict.isEmpty {
                                Text(t("另一份修改", "Conflicting change")).foregroundStyle(.orange)
                                Text(conflict).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }.deskScrollGutters(16)
                    if editable { editor }
                }
            } else {
                ContentUnavailableView(
                    t("公告板", "Bulletin board"), deskIcon: "doc.on.doc",
                    description: Text(
                        t(
                            "更新会留下未读标记，不会打断正在执行的任务。",
                            "Edits leave an unread indicator without interrupting active tasks.")))
            }
        }
    }
    private var editor: some View {
        VStack(spacing: 8) {
            Divider()
            TextField(t("章节标题，留空追加进展", "Section title, blank to append progress"), text: $section)
                .textFieldStyle(.plain).disabled(base > 0)
            TextField(t("写下约定或进展…", "Add a note or agreement…"), text: $bodyDraft, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            HStack {
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK { sharingFile = panel.url }
                } label: {
                    Label(t("附件", "Attach"), deskIcon: "paperclip")
                }
                Spacer()
                if base > 0 || !bodyDraft.isEmpty { Button(t("取消", "Cancel")) { clearEdit() } }
                Button(t("静默保存", "Save quietly")) {
                    perform {
                        let op: Object = [
                            "doc": selected, "section": section.isEmpty ? t("进展", "Progress") : section,
                            "append": section.isEmpty, "body": bodyDraft, "base": base,
                        ]
                        let answer = try await endpoint.call("doc.update", op, host: true)
                        if answer["status"] as? String == "conflict" {
                            conflict = answer["current"] as? String ?? ""
                            base = answer["head"] as? Int ?? 0
                            notice = t("同一章节已改变，请合并后保存。", "Section changed. Resolve before saving.")
                        } else {
                            if answer["status"] as? String == "pending" { notice = t("待同步", "Queued for sync") }
                            clearEdit()
                        }
                        try await reload()
                    }
                }.buttonStyle(.deskPrimary).disabled(bodyDraft.isEmpty)
            }
        }
    }
    private var dispatches: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                DeskPicker(t("协作", "Run"), selection: $run) {
                    Text(t("新协作", "New run")).tag("")
                    ForEach(runs.indices, id: \.self) { i in
                        Text(runs[i]["objective"] as? String ?? "").tag(runs[i]["id"] as? String ?? "")
                    }
                }.onChange(of: run) { _, id in
                    dependencies = []
                    decision = ""
                    gates = []
                    prompts = []
                    replying = ""
                    if id.isEmpty {
                        tasks = []
                        return
                    }
                    perform {
                        _ = try await endpoint.call("run.use", ["run": id])
                        try await reload()
                    }
                }
                participant($recipient)
            }
            if !recipient.isEmpty, !run.isEmpty {
                HStack {
                    Toggle(
                        t("自动接收此成员的任务", "Accept this sender's tasks"),
                        isOn: Binding(
                            get: { work.authorizedSender == recipient },
                            set: { work.authorizeSender($0 ? recipient : nil) })
                    )
                    .toggleStyle(.switch).controlSize(.small)
                    .disabled(work.active)
                    Spacer()
                    if let selectedRun = runs.first(where: { $0["id"] as? String == run }),
                        selectedRun["owner"] as? String == endpoint.actorID,
                        (selectedRun["members"] as? [String])?.contains(recipient) == true
                    {
                        Button(t("允许首页派发给此成员", "Link to Home")) {
                            guard let member = people.first(where: { $0["id"] as? String == recipient }) else {
                                return
                            }
                            NativeDestinations.shared.bind(
                                endpoint, run: run, recipient: recipient,
                                title: member["title"] as? String ?? "Jarvis",
                                provider: WorkAgent(rawValue: member["provider"] as? String ?? "") ?? .codex)
                            notice = t(
                                "已绑定到首页。执行权限以接收端为准。", "Linked. The receiver controls its execution permissions.")
                        }
                    }
                }
            }
            TextField(t("协作目标、任务或消息", "Objective, task or message"), text: $note, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder)
                .chatReturn(enabled:canMessage) {postMessage()}
            if runOwner {
                HStack {
                    DeskMenu(indicator: true) {
                        ForEach(tasks.indices, id: \.self) { i in
                            let id = tasks[i]["id"] as? String ?? ""
                            DeskMenuToggle(
                                tasks[i]["spec"] as? String ?? "",
                                isOn: Binding(
                                    get: { dependencies.contains(id) },
                                    set: { selected in
                                        if selected { dependencies.insert(id) } else { dependencies.remove(id) }
                                    }))
                        }
                    } label: {
                        Label(
                            t("前置任务", "Depends on") + " · " + String(dependencies.count),
                            deskIcon: "arrow.triangle.branch")
                    }
                    .fixedSize().disabled(tasks.isEmpty)
                    TextField(t("如需确认，填写决策问题", "Optional decision before dispatch"), text: $decision)
                        .textFieldStyle(.roundedBorder)
                    Button(t("创建待分派任务", "Plan task")) {
                        perform {
                            let task = try await endpoint.call(
                                "task.create", ["run": run, "spec": note, "depends": dependencies.sorted()])
                            if !decision.isEmpty {
                                _ = try await endpoint.call(
                                    "gate.create",
                                    ["run": run, "task": task["id"] as? String ?? "", "question": decision])
                            }
                            dependencies = []
                            decision = ""
                            note = ""
                            try await reload()
                        }
                    }.disabled(note.isEmpty)
                }
            }
            HStack {
                if run.isEmpty {
                    Button(t("创建协作", "Create run")) {
                        perform {
                            let row = try await endpoint.call(
                                "run.create", ["objective": note, "members": recipient.isEmpty ? [] : [recipient]],
                                host: true)
                            note = ""
                            run = row["id"] as? String ?? ""
                            try await reload()
                        }
                    }.disabled(note.isEmpty)
                } else {
                    if !recipient.isEmpty {
                        Button(t("加入成员", "Invite")) {
                            perform {
                                _ = try await endpoint.call(
                                    "run.invite", ["run": run, "members": [recipient]], host: true)
                                try await reload()
                            }
                        }
                    }
                    if !files.isEmpty {
                        DeskPicker(t("附件", "File"), selection: $attachment) {
                            Text(t("无附件", "None")).tag("")
                            ForEach(files.indices, id: \.self) { i in
                                Text(files[i]["name"] as? String ?? "").tag(files[i]["id"] as? String ?? "")
                            }
                        }
                    }
                    Spacer()
                    Button(replying.isEmpty ? t("发送消息", "Send") : t("回复", "Reply")) {postMessage()}
                        .disabled(!canMessage)
                    Button(t("派发任务", "Assign")) {
                        perform {
                            let task = try await endpoint.call("task.create", ["run": run, "spec": note])
                            _ = try await endpoint.call(
                                "worker.start",
                                [
                                    "run": run, "task": task["id"] as? String ?? "", "to": recipient,
                                    "attachments": attachment.isEmpty ? [] : [attachment],
                                ].merging(work.memoryScope.packet) { _, new in new })
                            note = ""
                            try await reload()
                        }
                    }.buttonStyle(.deskPrimary).disabled(
                        !runOwner || !dependencies.isEmpty || !decision.isEmpty || note.isEmpty || recipient.isEmpty
                            || !replying.isEmpty)
                }
            }
            Divider()
            DeskScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if runOwner && !offline {
                        ForEach(prompts) { question in
                            WorkerDecisionCard(question: question, english: app.english) { answer in
                                guard question.run == run, question.owner == endpoint, runOwner, !busy else { return }
                                perform {
                                    try await question.decide(allow: answer)
                                    prompts.removeAll { $0.id == question.id }
                                    try await reload()
                                }
                            }
                        }
                    }
                    ForEach(gates.indices, id: \.self) { index in
                        if runOwner && gates[index]["state"] as? String == "pending" {
                            HStack {
                                Label(gates[index]["question"] as? String ?? "", deskIcon: "questionmark.circle")
                                Spacer()
                                ForEach(["approved", "denied"], id: \.self) { answer in
                                    Button(answer == "approved" ? t("通过", "Approve") : t("否决", "Deny")) {
                                        let key = gates[index]["id"] as? String ?? ""
                                        perform {
                                            _ = try await endpoint.call(
                                                "gate.resolve",
                                                [
                                                    "run": run, "id": key,
                                                    "decision": answer,
                                                    "reason": note.isEmpty ? "Owner decision" : note,
                                                ], host: true)
                                            try await reload()
                                        }
                                    }
                                }
                            }.foregroundStyle(.orange)
                        }
                    }
                    ForEach(tasks.indices, id: \.self) { index in workItem(tasks[index]) }
                    ForEach(mail.indices, id: \.self) { i in
                        let msg = mail[i]
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(
                                    (msg["kind"] as? String ?? "") + " · "
                                        + String((msg["from"] as? String ?? "").suffix(8))
                                )
                                .deskFont(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Spacer()
                                if msg["dispatch"] is String, msg["kind"] as? String == "dispatch" {
                                    Button(t("在此会话执行", "Run here")) {
                                        perform {
                                            try await work.receiveDispatch(msg)
                                            dismiss()
                                        }
                                    }.disabled(work.active || work.sending)
                                }
                                Button(t("回复", "Reply")) {
                                    run = msg["run"] as? String ?? ""
                                    replying = msg["id"] as? String ?? ""
                                    recipient = msg["from"] as? String ?? ""
                                }
                            }
                            Text(verbatim: msg["text"] as? String ?? "").textSelection(.enabled)
                            ForEach(msg["attachments"] as? [String] ?? [], id: \.self) { key in
                                Text(key).deskFont(.caption).textSelection(.enabled)
                            }
                        }.padding(12).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
                    }
                }
            }.deskScrollGutters(DeskSurfaceStyle.contentInset)
        }
    }
    private func workItem(_ item: Object) -> some View {
        let key = item["id"] as? String ?? ""
        let state = item["status"] as? String ?? ""
        let dispatch = item["dispatch"] as? String
        let labels = [
            "pending": "等待依赖", "ready": "可派发", "dispatched": "已派发", "blocked": "待决策",
            "completed": "已完成", "cancelled": "已撤销", "abandoned": "已放弃", "failed": "未完成",
        ]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item["spec"] as? String ?? "").lineLimit(2)
                Spacer()
                Text(app.english ? state : (labels[state] ?? state)).foregroundStyle(.secondary)
                if runOwner {
                    if state == "dispatched", let dispatch {
                        Button(t("停止", "Stop"), role: .destructive) {
                            perform {
                                let reply = try await endpoint.call(
                                    "worker.stop", ["run": run, "dispatch": dispatch])
                                if reply["stopConfirmed"] as? Bool != true {
                                    notice = t("已撤销回执权限，进程停止尚未确认。", "Attempt fenced. Process exit not confirmed.")
                                }
                                try await reload()
                            }
                        }
                    } else if state == "ready"
                        || (dispatch != nil && ["cancelled", "abandoned", "failed"].contains(state))
                    {
                        Button(dispatch == nil ? t("派发", "Assign") : t("重试", "Retry")) {
                            perform {
                                var args: Object = [
                                    "run": run, "task": key, "to": recipient,
                                    "attachments": attachment.isEmpty ? [] : [attachment],
                                ]
                                args.merge(work.memoryScope.packet) { _, new in new }
                                if let dispatch { args["retry_of"] = dispatch }
                                _ = try await endpoint.call("worker.start", args)
                                try await reload()
                            }
                        }.disabled(recipient.isEmpty)
                    }
                }
            }.controlSize(.small)
            if let info = item["note"] as? String { Text(info).deskFont(.callout).foregroundStyle(.secondary) }
        }
    }
    private func clearEdit() {
        bodyDraft = ""
        section = ""
        base = 0
        conflict = ""
        attachment = ""
    }
    private func download(_ item: Object) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (item["name"] as? String ?? "File")
        guard panel.runModal() == .OK, let url = panel.url, let key = item["id"] as? String else { return }
        perform { try await endpoint.download(doc: selected, file: key, to: url) }
    }
    private func perform(_ execute: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        notice = ""
        Task { @MainActor in
            defer { busy = false }
            do { try await execute() } catch { notice = error.localizedDescription }
        }
    }
    private func reload() async throws {
        let list = try await endpoint.call("doc.list", host: true)
        offline = list["offline"] as? Bool == true
        docs = (list["items"] as? [Object] ?? []).sorted {
            ($0["autoBoard"] as? Bool == true ? 0 : 1) < ($1["autoBoard"] as? Bool == true ? 0 : 1)
        }
        if selectedDoc == nil {
            selected = docs.first?["id"] as? String ?? ""
            clearEdit()
        }
        if !selected.isEmpty { try await openDocument() }
        if !host.isEmpty { pending = try await endpoint.call("sync.list", host: true)["items"] as? [Object] ?? [] }
        guard !offline else { return }
        people = try await endpoint.call("session.list", host: true)["items"] as? [Object] ?? []
        runs = try await endpoint.call("run.list")["items"] as? [Object] ?? []
        mail = (try await endpoint.call("inbox")["items"] as? [Object] ?? []).reversed()
        if !run.isEmpty {
            tasks = try await endpoint.call("task.list", ["run": run])["items"] as? [Object] ?? []
            gates = try await endpoint.call("gate.list", ["run": run])["items"] as? [Object] ?? []
            prompts = runOwner ? try await WorkerQuestion.pending(endpoint, run: run) : []
        }
        _ = await work.unreadSummary()
    }
    private func openDocument() async throws {
        let epoch = selectedDoc?["grant"] as? Int ?? 0
        if loadedDocument != selected || grantEpoch != epoch {
            grantEpoch = epoch
            loadedDocument = selected
            changes = []
            files = []
            through = 0
            attachment = ""
        }
        var after = through
        if after > 0 && after == selectedDoc?["rev"] as? Int { return }
        repeat {
            let d = try await endpoint.call(
                "doc.read", ["doc": selected, "after": after, "reader": "person"], host: true)
            changes += d["changes"] as? [Object] ?? []
            files = d["attachments"] as? [Object] ?? []
            through = d["through"] as? Int ?? 0
            if through <= after || through >= (d["rev"] as? Int ?? 0) { break }
            after = through
        } while !Task.isCancelled
    }
}

private struct WorkspaceRevision: View {
    let row: [String: Any]
    let previous: [String: Any]?
    let english: Bool
    @State private var expanded = false
    var body: some View {
        let current = row["body"] as? String ?? ""
        let old = previous?["body"] as? String ?? ""
        let section = (row["section"] as? String ?? "").components(separatedBy: " · note:").first ?? ""
        let stamp = Date(timeIntervalSince1970: Double(row["stamp"] as? Int ?? 0) / 1000)
        let author = row["author"] as? String ?? ""
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 5) {
                    if previous != nil {
                        Text(english ? "Before" : "修改前").deskFont(.caption)
                        Text(verbatim: old).textSelection(.enabled).foregroundStyle(.secondary)
                    }
                    Text(english ? "In this revision" : "本版内容").deskFont(.caption)
                    Text(verbatim: current).textSelection(.enabled).foregroundStyle(.primary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(9).background(
                    .quaternary.opacity(0.45), in: .rect(cornerRadius: 8))
            }
        } label: {
            HStack {
                Text("v\(row["rev"] as? Int ?? 0)").monospacedDigit()
                Text(verbatim: section.hasPrefix("attachment:") ? (english ? "Attachment" : "附件") : section)
                    .lineLimit(1)
                Spacer()
                Text(
                    verbatim: (author.hasPrefix("external:") ? (english ? "External · " : "外部 · ") : "")
                        + String(author.suffix(6)))
                Text(stamp, format: .dateTime.month().day().hour().minute())
            }.deskFont(.caption)
        }
    }
}
