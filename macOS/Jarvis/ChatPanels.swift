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
        content.deskSheet(item: $work.panel, onDismiss: { work.requestFocus() }) { panel in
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
    @Environment(\.deskDismiss) var dismiss
    @State private var changes = ""
    @State private var query = ""
    func t(_ cn: String, _ us: String) -> String { app.t(cn, us) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("/" + panel.rawValue).deskFont(.title3.weight(.semibold))
                Text(work.agent.title).foregroundStyle(.secondary)
                Spacer()
                DeskPanelClose(t("关闭", "Close"), shortcut: .defaultAction) { dismiss() }
            }
            Divider()
            DeskScrollView {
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
                                    deskIcon: level == work.access ? "checkmark.circle.fill" : "circle")
                            }.buttonStyle(.plain).disabled(work.active)
                        }
                    case .context:
                        Text(work.modelName).deskFont(.headline)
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
                        Toggle(t("首页允许 Jarvis 记忆工具", "Enable Jarvis memory tools"),
                               isOn: $work.toolsEnabled
                        )
                        .toggleStyle(.switch).disabled(work.active || app.pending != nil)
                        Text((work.toolsEnabled ? app.homeAccess : .selected).title(app.english)).deskFont(.headline)
                        if work.toolsEnabled && app.homeAccess != .selected {
                            let tools: [HomeTool] =
                                [.catalog, .search, .get, .links, .desk, .database]
                                + (app.homeAccess == .full
                                    ? [
                                        .memoryCreate, .memoryEdit, .memoryMerge, .memoryDelete, .todoCreate,
                                        .todoEdit, .reviewGenerate, .reviewStatus, .dreamFirst, .dreamStatus,
                                        .fileSearch, .evidenceSearch,
                                    ] : [])
                            ForEach(tools, id: \.rawValue) { item in
                                LabeledContent(item.label(app.english), value: item.rawValue).deskFont(.callout)
                            }
                        } else {
                            Text(
                                t(
                                    "仅使用本轮问题、近期对话和手动选择的附件。",
                                    "Only recent messages and your attachments are included."))
                        }
                    case .diff:
                        HStack {
                            Text(t("工作区差异","Workspace diff")).deskFont(.headline)
                            Spacer()
                            WorkCopy(text:changes,title:t("复制当前差异预览","Copy diff preview"))
                        }
                        PagedCode(source:changes,language:"diff",english:app.english,textSize:12,wrapped:true)
                    case .resume:
                        TextField(t("搜索会话", "Find chats"), text: $query).textFieldStyle(.roundedBorder)
                            .deskSearchRegion()
                        ForEach(
                            app.recentChats.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
                        ) { chat in
                            Button {
                                app.openChat(chat.id)
                                dismiss()
                            } label: {
                                Label(
                                    chat.title,
                                    deskIcon: app.inputDrafts[chat.id] != nil ? "pencil" : "bubble.left"
                                ).lineLimit(2)
                            }.buttonStyle(.plain)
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
                                    Text("/" + item.id).font(.system(.callout, design: .monospaced))
                                    Spacer()
                                    Text(app.english ? item.en : item.zh).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    default: EmptyView()
                    }
                }.padding(.trailing, 10).frame(maxWidth: .infinity, alignment: .leading)
            }.deskScrollGutters(DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 484, height: 420)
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
