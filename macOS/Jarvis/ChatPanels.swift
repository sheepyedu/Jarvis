import SwiftUI
import UniformTypeIdentifiers

extension WorkSession {
    func transfer(to other: WorkSession) {
        guard other !== self else { return }
        other.attach(files)
        let accepted = files.filter { other.files.contains($0) }
        other.temporaryFiles.formUnion(temporaryFiles.intersection(accepted))
        temporaryFiles.subtract(accepted)
        removeFiles(accepted, cleanup: false)
    }
    func presentCommand(_ id: String) -> Bool {
        switch id {
        case "model", "speed", "effort": panel = .models
        case "usage", "login": panel = .usage
        case "attach": chooseFiles(false)
        case "tools", "mcp": panel = .mcp
        case "skills": panel = .skills
        case "help": panel = .help
        case "diff": panel = .diff
        case "resume": panel = .resume
        case "context": panel = .context
        default: return false
        }
        return true
    }
}

extension JarvisStore {
    func copyReply(_ text: String?) {
        guard let text, !text.isEmpty else {
            flash(t("暂无回答", "No reply yet"))
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash(t("已复制回答", "Reply copied"))
    }
}
extension View {
    func chatDialogs(_ work: WorkSession, editor: Binding<String>) -> some View {
        modifier(ChatDialogs(work: work, editor: editor))
    }
    func chatDrop(_ work: WorkSession) -> some View { modifier(ChatDropZone(work: work)) }
}

private struct ChatDialogs: ViewModifier {
    @EnvironmentObject var app: JarvisStore
    @ObservedObject var work: WorkSession
    @Binding var editor: String
    func body(content: Content) -> some View {
        content.sheet(item: $work.panel, onDismiss: { work.requestFocus() }) { panel in
            switch panel {
            case .models:
                if work.configurationLocked {
                    ConversationSettingsDetail(work: work, en: app.english)
                } else {
                    ChatModelPicker(work: work, editor: $editor, en: app.english)
                }
            case .usage: WorkLoginView(agent: work.agent, selectedModel:work.options.model, selectedName:work.currentModel?.name)
            default: ChatToolSheet(work: work, editor: $editor, panel: panel)
            }
        }.task(id: work.agent.rawValue + "|" + (work.folder?.path ?? "")) {
            // A remote marker is not a directory on this Mac. Remote commands come from the live provider.
            guard work.remoteServerID == nil else { work.installedSkills=[]; return }
            let agent=work.agent, folder=work.folder
            let skills = await ChatCommand.skills(agent, folder: folder)
            guard !Task.isCancelled, work.remoteServerID == nil, work.agent == agent, work.folder == folder else { return }
            work.installedSkills = skills
        }
    }
}

private struct ChatToolSheet: View {
    @ObservedObject var work: WorkSession
    @Binding var editor: String
    let panel: ChatPanel
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) var dismiss
    @State private var openingTicket: UUID?
    @ObservedObject private var history = WorkHistory.shared
    @State private var changes = ""
    @State private var query = ""
    func t(_ cn: String, _ us: String) -> String { app.t(cn, us) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("/" + panel.rawValue).font(.system(.title3, design: .monospaced, weight: .semibold))
                    .foregroundStyle(Aizuri.ink)
                Text(work.agent.title).foregroundStyle(.secondary)
                Spacer()
                Button(t("完成", "Done")) { dismiss() }.buttonStyle(ConnectorPrimary()).keyboardShortcut(.defaultAction).onExitCommand { dismiss() }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    switch panel {
                    case .permissions:
                        ForEach(WorkAccess.options(for: work.agent)) { level in
                            Button {
                                work.access = level
                                dismiss()
                            } label: {
                                Label(
                                    level.label(work.agent, english: app.english),
                                    systemImage: level == work.access ? "checkmark.circle.fill" : "circle")
                            }.buttonStyle(.plain).disabled(work.active)
                        }
                    case .context:
                        Text(work.modelName).font(.headline)
                        Text(work.folder?.path ?? "—").textSelection(.enabled)
                        Text(t("本次附件", "Attachments") + " · \(work.files.count)")
                        ForEach(work.files, id: \.self) { url in Text(verbatim: url.lastPathComponent) }
                        if work.homeEditor {
                            Text(t("最多使用 8 条近期消息，遵循本次权限。", "Up to 8 recent messages within this scope."))
                        } else {
                            Text(t("最近 5 轮，最多 16,000 字符。", "Up to 16,000 characters from 5 turns."))
                            if let used = work.latest?.tokens { Text("\(used.formatted()) tokens") }
                        }
                    case .mcp:
                        Toggle(
                            work.homeEditor
                                ? t("首页允许 Jarvis 记忆工具", "Enable Jarvis memory tools")
                                : t("允许会话协作工具", "Enable collaboration tools"), isOn: $work.toolsEnabled
                        )
                        .toggleStyle(.switch).disabled(work.active || (work.homeEditor && app.pending != nil))
                        if work.homeEditor {
                            Text((work.toolsEnabled ? app.homeAccess : .selected).title(app.english)).font(.headline)
                            if work.toolsEnabled && app.homeAccess != .selected {
                                let tools: [HomeTool] =
                                    [.catalog, .search, .get, .links, .desk, .database]
                                    + (app.homeAccess == .full
                                        ? [
                                            .memoryCreate, .memoryEdit, .memoryMerge, .memoryDelete, .todoCreate,
                                            .todoEdit, .reviewGenerate, .reviewStatus, .dreamFirst, .dreamStatus,
                                            .workSend, .workStatus, .fileSearch, .evidenceSearch,
                                        ] : [])
                                ForEach(tools, id: \.rawValue) { item in
                                    LabeledContent(item.label(app.english), value: item.rawValue).font(.callout)
                                }
                            } else {
                                Text(
                                    t(
                                        "仅使用本轮问题、近期对话和手动选择的附件。",
                                        "Only recent messages and your attachments are included."))
                            }
                        } else {
                            Text("jarvis_team · list / read / send / wait").font(.caption.monospaced())
                            Text("doc_list · doc_read · doc_update · doc_ack").font(.caption.monospaced())
                            Text(work.sharing ? t("组内会话可以查看公告板上的协作记录。","Group members can open shared boards.") : t("打开公告板或连接会话后即可共享。","Open a board or link chats to start sharing.")).font(
                                .system(.callout, design: .monospaced))
                            Text(
                                t(
                                    "使用 /agents 互联会话。此开关只控制 Jarvis 的协作工具，不修改外部客户端设置。",
                                    "Link sessions with /agents. This setting only controls Jarvis collaboration."))
                        }
                    case .diff:
                        HStack {
                            Text(t("工作区差异","Workspace diff")).font(.headline)
                            Spacer()
                            WorkCopy(text:changes,title:t("复制当前差异预览","Copy diff preview"))
                        }
                        PagedCode(source:changes,language:"diff",english:app.english,textSize:12,wrapped:true)
                    case .resume:
                        TextField(t("搜索会话", "Find chats"), text: $query).insetField()
                        if work.homeEditor {
                            ForEach(
                                app.recentChats.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
                            ) { chat in
                                Button {
                                    app.openChat(chat.id)
                                    dismiss()
                                } label: {
                                    Label(
                                        chat.title,
                                        systemImage: app.inputDrafts[chat.id] != nil ? "pencil" : "bubble.left"
                                    ).lineLimit(2)
                                }.buttonStyle(.plain)
                            }
                        } else {
                            let active = Set(WorkTabs.shared.all.map(\.address))
                            ForEach(
                                WorkTabs.shared.visible.filter {
                                    query.isEmpty || $0.tabTitle.localizedStandardContains(query)
                                }, id: \.tab
                            ) { entry in
                                Button {
                                    WorkTabs.shared.selected = entry === WorkSession.shared ? nil : entry.tab
                                    dismiss()
                                } label: {
                                    Label(
                                        entry.agent.title + " · " + entry.tabTitle,
                                        systemImage: entry === work ? "checkmark.circle" : "bubble.left"
                                    ).lineLimit(1)
                                }.buttonStyle(.plain)
                            }
                            let recent = WorkHistory.shared.rows.filter {
                                !active.contains($0.id) && $0.archived != true &&
                                (query.isEmpty || $0.title.localizedStandardContains(query))
                            }
                            if !recent.isEmpty {
                                Divider()
                                Text(t("最近对话", "Recent chats")).font(.headline)
                                ForEach(recent) { item in
                                    Button {
                                        openingTicket = history.openFromUI(item.id, in: app) { ok in
                                            if ok { dismiss() }
                                            else { app.flash(t("无法打开此会话，请重试。", "Couldn’t open this chat. Try again.")) }
                                        }
                                    } label: {
                                        HStack {
                                            if history.opening == item.id {
                                                ProgressView().controlSize(.mini)
                                            } else { WorkBadge(agent:item.agent, size:16) }
                                            Text(item.agent.title).foregroundStyle(.secondary)
                                            Text(item.title).lineLimit(1)
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    case .skills, .help:
                        if panel == .help {
                            Text(
                                t(
                                    "Return 发送，Shift + Return 换行，↑↓ 选择，Tab 补全，Esc 收起。",
                                    "Return sends, Shift + Return adds a line, ↑↓ selects, Tab completes, Esc closes."
                                ))
                        }
                        if panel == .skills && work.skillCatalog.isEmpty {
                            Text(work.remoteServerID == nil
                                 ? t("当前客户端尚未发现本地技能。", "No local skills found for this provider.")
                                 : t("远端客户端尚未报告可用技能。", "The remote client has not reported any skills yet."))
                        }
                        ForEach(panel == .skills ? work.skillCatalog : work.catalog) { item in
                            Button {
                                editor =
                                    ((item.skill && work.agent == .codex) ? "$" : "/") + item.id
                                    + (item.hint.isEmpty ? "" : " ")
                                dismiss()
                            } label: {
                                HStack {
                                    Text("/" + item.id).font(.system(.callout, design: .monospaced)).foregroundStyle(Aizuri.accent)
                                    Spacer()
                                    Text(app.english ? item.en : item.zh).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    default: EmptyView()
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).printSurface(Aizuri.field)
            }
        }.padding(20).sheetBounds(width: 484, height: 420).sheetTint(Aizuri.accent)
            .onDisappear { if let openingTicket { history.cancelOpen(openingTicket) } }
            .task {
            guard panel == .diff, let folder = work.folder else { return }
            guard work.remoteServerID == nil else {
                changes = t("远端差异请在该主机的终端中查看。","View this remote diff in the host's terminal.")
                return
            }
            changes = await WorkspaceDiff.read(folder, english: app.english)
        }
    }
}

enum WorkspaceDiff {
    static func read(_ folder: URL, english: Bool) async -> String {
        await Task.detached(priority: .utility) {
            let task = Process()
            let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            task.currentDirectoryURL = folder
            task.arguments = [
                "-c", "core.fsmonitor=false", "diff", "--no-ext-diff", "--no-textconv", "--no-color", "HEAD", "--",
            ]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            task.standardInput = FileHandle.nullDevice
            do {
                try task.run()
                var data = Data()
                while true {
                    let chunk = pipe.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    if data.count < 160000 { data.append(chunk) }
                }
                task.waitUntilExit()
                guard task.terminationStatus == 0 else { throw WorkIssue.failed }
                if data.isEmpty { return english ? "No tracked changes." : "已跟踪文件没有变更。" }
                return String(decoding: data.prefix(160000), as: UTF8.self) + (data.count > 160000
                    ? (english ? "\n… Preview limited to 160,000 bytes." : "\n… 仅预览前 160,000 字节。") : "")
            } catch { return english ? "Git diff unavailable." : "无法读取 Git 差异，请确认工作目录有提交记录。" }
        }.value
    }
}
