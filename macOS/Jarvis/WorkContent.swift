import SwiftUI

struct WorkBubble: View {
    @EnvironmentObject private var app: JarvisStore
    let row: WorkLine
    let agent: WorkAgent
    var fromJarvis = false
    var fork:(()->Void)?
    var showFooter=false
    var folder: URL? = nil
    var quote: ((String, String?) -> Void)? = nil
    var body: some View {
        VStack(alignment:row.mine && row.peer == nil ? .trailing:.leading,spacing:6) {
        if let peer = row.peer {
            WorkPeerMessage(stamp: peer, text: row.text)
        } else if row.mine {
            HStack {
                Spacer(minLength: 55)
                VStack(alignment:.trailing,spacing:5) {
                    Label(fromJarvis ? app.t("由 Jarvis 派发","Sent by Jarvis") : app.t("我","You"),
                          deskIcon:fromJarvis ? "sparkles" : "person")
                        .deskFont(.caption).foregroundStyle(fromJarvis ? Color.indigo : .secondary)
                    TranscriptUserText(text:row.text)
                        .padding(.vertical,11).padding(.horizontal,15)
                        .background((fromJarvis ? Color.indigo : app.accent).opacity(0.12),in:.rect(cornerRadius:17))
                }
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                WorkBadge(agent: agent, size: 30)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(agent.title).fontWeight(.semibold)
                        Spacer()
                        if fork==nil && !showFooter {WorkCopy(text: row.text, title: app.t("复制完整回复", "Copy full response"))}
                    }
                    WorkReply(source: row.text, english: app.english).equatable().id(row.id)
                        .environment(\.transcriptQuote, quote.map { action in
                            { snippet in action(snippet.code, snippet.language) }
                        })
                        .environment(\.chatMediaRoot,folder)
                    if let folder, row.text.contains("](") || row.text.contains("`") || row.text.contains("/") {
                        TranscriptFiles(source:row.text,root:folder,english:app.english)
                    }
                }
            }
        }
        if fork != nil || showFooter {
            HStack(spacing:11) {
                WorkCopy(text:row.text,title:app.t("复制","Copy"))
                if let quote {
                    Button { quote(row.text, nil) } label: { Image(deskIcon:"arrowshape.turn.up.left").frame(width:22,height:21) }
                        .buttonStyle(DeskActionStyle(subdued: true))
                        .help(app.t("引用到草稿","Quote in draft"))
                        .accessibilityLabel(app.t("引用到草稿","Quote in draft"))
                }
                if let fork {
                    Button(action:fork){Image(deskIcon:"arrow.triangle.branch").frame(width:22,height:21)}
                        .buttonStyle(DeskActionStyle(subdued: true))
                        .help(app.t("从这里创建分支","Fork from here"))
                        .accessibilityLabel(app.t("从这里创建分支","Fork from here"))
                }
                if let date=row.sentAt {
                    Text(date,format:.dateTime.month().day().hour().minute().locale(app.locale))
                        .monospacedDigit()
                }
            }.deskFont(.caption).foregroundStyle(.secondary).padding(.leading,row.mine && row.peer == nil ? 0:40)
        }
        }
    }
}

struct WorkOrcaPanel: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var work: WorkSession
    @Environment(\.deskDismiss) var dismiss
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var hosts: [WorkHost] = [.local]
    @State private var host = WorkHost.local
    @State private var chats = [WorkOrcaChat]()
    @State private var trees = [WorkOrcaTree]()
    @State private var selected: WorkOrcaChat?
    @State private var history = [WorkLine]()
    @State private var loading = false
    @State private var error = ""
    @State private var launch = false
    @State private var tree = ""
    @State private var query = ""
    @State private var text = ""
    @State private var immediate = false
    @State private var revision = 0
    @State private var confirm = false
    @State private var waiting = false
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var ticket: WorkDelivery? {
        guard let target = selected?.route else { return nil }
        return work.deliveries.last { $0.route == target }
    }
    var body: some View {
        if hub.items.contains(where: { $0.id == "orca" && $0.timing.orcaLink == true && $0.selected && !$0.paused }) {
            connectedPanel
        } else {
            VStack(spacing: 18) {
                Image(deskIcon: "square.stack.3d.up").font(.largeTitle).foregroundStyle(app.accent)
                Text(t("连接 Orca", "Connect Orca")).deskFont(.title2.bold())
                Text(t("在连接器中启用 Orca 后，可查看原生会话并发送任务。不会提供 Jarvis 记忆。", "Enable Orca in Connectors to use its sessions. Jarvis memory is not shared."))
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button(t("完成", "Done")) { dismiss() }.keyboardShortcut(.defaultAction).onExitCommand {dismiss()}
            }.frame(width: 360).padding(30)
        }
    }
    private var connectedPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if selected != nil {
                    Button {
                        selected = nil
                        history = []
                        text = ""
                        immediate = false
                        error = ""
                    } label: {
                        Image(deskIcon: "chevron.left")
                    }.deskBarControl().disabled(work.sending)
                        .accessibilityLabel(t("返回会话列表", "Back to sessions"))
                }
                Text(selected?.title ?? "Orca").deskFont(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                if selected == nil {
                    DeskPicker("", selection: $host) {
                        ForEach(hosts) { endpoint in Text(endpoint.name).tag(endpoint) }
                    }.labelsHidden().frame(maxWidth: 182)
                    DeskPageTabs(t("Orca 会话", "Orca sessions"), selection: $launch, [
                        .init(false, t("会话", "Sessions")),
                        .init(true, t("新建", "New"))
                    ]).layoutPriority(1)
                } else {
                    Label(host.name, deskIcon: "server.rack").foregroundStyle(.secondary)
                }
                Button {
                    revision += 1
                } label: {
                    Image(deskIcon: "arrow.clockwise")
                }.deskBarControl().disabled(loading || work.sending)
                    .accessibilityLabel(t("刷新", "Refresh"))
                DeskPanelClose(t("关闭", "Close")) { dismiss() }
            }
            if !error.isEmpty { Text(error).deskFont(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            if let selected { conversation(selected) } else if launch { launchView } else { browse }
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 732, height: 552)
            .task { if let list = try? await WorkBridge.environments() { hosts = list } }
            .task(id: host.id + "|" + String(launch) + "|" + String(revision) + "|" + (selected?.id ?? "")) {
                loading = true
                error = ""
                defer { if !Task.isCancelled { loading = false } }
                do {
                    if let chat = selected {
                        let lines = try await WorkBridge.history(chat)
                        if !Task.isCancelled { history = lines }
                    } else if launch {
                        trees = []
                        tree = ""
                        let values = try await WorkBridge.trees(host.id)
                        if !Task.isCancelled {
                            trees = values
                            tree = values.first?.id ?? ""
                        }
                    } else {
                        chats = []
                        let values = try await WorkBridge.chats(host.id)
                        if !Task.isCancelled { chats = values }
                    }
                } catch {
                    if !Task.isCancelled {
                        self.error = t(
                            "无法连接所选环境，请检查配对与网络。", "Cannot reach this environment. Check pairing and network.")
                    }
                }
            }.task(id: ticket?.id) {
                guard let current = ticket, current.waiting else { return }
                waiting = true
                defer { waiting = false }
                do {
                    var state = current
                    for _ in 0..<12 where state.waiting {
                        try Task.checkCancellation()
                        state = try await work.check(state)
                        if state.waiting { try await Task.sleep(for: .milliseconds(450)) }
                    }
                    if !Task.isCancelled && !state.waiting { revision += 1 }
                } catch {
                    if !Task.isCancelled {
                        self.error = t("回执暂时不可用，请稍后查询。", "Receipt unavailable. Check again later.")
                    }
                }
            }
    }
    private var browse: some View {
        VStack(alignment: .leading) {
            TextField(t("搜索会话名称、工作目录或会话 ID", "Filter by title, workspace or ID"), text: $query).textFieldStyle(
                .roundedBorder)
                .deskSearchRegion()
            DeskScrollView {
                LazyVStack(spacing: 2) {
                    if !loading && chats.isEmpty {
                        Text(t("暂无可用会话", "No sessions available")).foregroundStyle(.secondary).padding(20)
                    }
                    ForEach(
                        chats.filter {
                            query.isEmpty
                                || ($0.title + " " + $0.workspace + " " + $0.route.id).localizedStandardContains(
                                    query)
                        }
                    ) { chat in
                        Button {
                            selected = chat
                        } label: {
                            HStack(spacing: 11) {
                                WorkBadge(agent: chat.agent, size: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: chat.title).lineLimit(1).fontWeight(.medium)
                                    Text(verbatim: chat.workspace + "  ·  " + chat.agent.title + "  ·  " + chat.kind)
                                        .deskFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if work.links[chat.route] != nil {
                                    Image(deskIcon: "link").foregroundStyle(.indigo)
                                }
                                Text(chat.state).deskFont(.callout).foregroundStyle(.secondary)
                                Image(deskIcon: "chevron.right").foregroundStyle(.tertiary)
                            }.padding(9).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
            }
        }
    }
    private var launchView: some View {
        VStack(spacing: 18) {
            Spacer()
            WorkBadge(agent: work.agent, size: 52)
            Text(work.agent.title + " · " + work.options.model + " " + work.options.effort).deskFont(.headline)
            DeskPicker(t("工作区", "Workspace"), selection: $tree) {
                if trees.isEmpty { Text("—").tag("") }
                ForEach(trees) { Text($0.title).tag($0.id) }
            }.frame(maxWidth: 405)
            Text(t("使用所选机器上的 Orca 账号、权限和速度设置。", "Uses the Orca account, permissions and speed on the selected host."))
                .foregroundStyle(.secondary).deskFont(.callout)
            Button(t("在所选环境启动", "Launch in selected environment")) {
                guard let pick = trees.first(where: { $0.id == tree }) else { return }
                let machine = host.id
                loading = true
                Task {
                    do {
                        try await WorkBridge.launch(
                            pick, agent: work.agent, cli: work.cli, host: machine, options: work.options)
                        dismiss()
                    } catch { self.error = t("未确认启动，请刷新后核对。", "Launch not confirmed. Refresh to check.") }
                    loading = false
                }
            }.buttonStyle(QuietPill(compact: true)).disabled(tree.isEmpty || loading)
            Spacer()
        }.frame(maxWidth: .infinity)
    }
    private func sendMessage(_ route:WorkRoute) {
        guard !work.sending,selected?.route==route,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return}
        let body = text
        let now = immediate
        text = ""
        Task {
            do {
                _ = try await work.post(body, to: route, now: now)
                if selected?.route == route { revision += 1 }
            } catch {
                self.error = t(
                    "未能确认投递，请刷新对话后核对，避免重复发送。", "Delivery unconfirmed. Refresh before retrying.")
            }
        }
    }
    private func conversation(_ chat: WorkOrcaChat) -> some View {
        let route = chat.route
        let linked = work.links[route] != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: route.id).deskFont(.caption).textSelection(.enabled).foregroundStyle(.secondary).lineLimit(
                    1
                ).truncationMode(.middle)
                WorkCopy(text: route.id, title: t("复制完整地址", "Copy address"))
                Spacer()
                if chat.kind == "chat" {
                    Button(linked ? t("断开", "Unlink") : t("连接到 Work", "Link to Work")) {
                        if linked {
                            work.unlink(route)
                        } else { confirm = true }
                    }.deskAlert(
                        t("允许当前 Work 读取会话，并允许首页和 Work 向它派发任务？", "Allow this Work session to read this chat and Home and Work to message it?"),
                        isPresented: $confirm
                    ) {
                        DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
                        DeskAlertButton(t("允许连接", "Allow link")) {
                            let name=host.name + " · " + chat.title
                            let address=work.address
                            Task {
                                do {
                                    try await NativeDestinations.shared.bind(chat,name:name,to:JarvisNode(id:address,remote:""))
                                    if work.address==address { work.links[route]=name }
                                } catch { self.error=error.localizedDescription }
                            }
                        }
                    } message: {
                        Text(
                            t(
                                "对方可能会在所选机器上执行命令。仅连接可信会话。",
                                "This may run commands on the selected host. Link trusted sessions only."))
                    }
                }
            }
            Divider()
            ScrollViewReader { proxy in
                DeskScrollView {
                    LazyVStack(alignment: .leading, spacing: 15) {
                        ForEach(history) { row in WorkBubble(row: row, agent: chat.agent) }
                        Color.clear.frame(height: 1).id("end")
                    }.modifier(ChatTypography()).padding(.trailing, 8)
                }.onChange(of: history.last?.id) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let receipt = ticket {
                HStack {
                    if waiting { ProgressView().controlSize(.mini) }
                    Text(receipt.label(app.english)).foregroundStyle(receipt.success ? Color.green : .secondary)
                    Text(verbatim: receipt.detail).foregroundStyle(.secondary)
                    WorkCopy(text: receipt.id, title: t("复制回执", "Copy request ID"))
                    if receipt.waiting && !waiting {
                        Button(t("查询回执", "Check")) {
                            Task {
                                do {
                                    _ = try await work.check(receipt)
                                    revision += 1
                                } catch { self.error = t("回执不可用", "Receipt unavailable") }
                            }
                        }
                    }
                }.deskFont(.callout)
            }
            if chat.kind == "chat" {
                HStack {
                    TextField(
                        t("发给 \(chat.agent.title) · \(host.name)", "Send to \(chat.agent.title) · \(host.name)"),
                        text: $text, axis: .vertical
                    )
                    .lineLimit(1...4).textFieldStyle(.roundedBorder).modifier(ChatTypography(input: true))
                    .chatReturn {sendMessage(route)}
                    Toggle(t("立即引导", "Steer now"), isOn: $immediate).toggleStyle(.checkbox)
                    Button(t("发送", "Send")) {sendMessage(route)}
                        .disabled(work.sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                Text(t("终端记录只读", "Read-only terminal transcript")).deskFont(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
