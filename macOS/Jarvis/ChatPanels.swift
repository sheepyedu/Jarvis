import SwiftUI

extension HomeComposer {
    func presentCommand(_ id: String) -> Bool {
        switch id {
        case "model", "speed", "effort": panel = .models
        case "usage", "login": panel = .usage
        case "attach": chooseFiles(false)
        case "tools", "mcp": panel = .mcp
        case "skills": panel = .skills
        case "help": panel = .help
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
    func chatDialogs(_ work: HomeComposer, editor: Binding<String>) -> some View {
        modifier(ChatDialogs(work: work, editor: editor))
    }
    func chatDrop(_ work: HomeComposer) -> some View { modifier(ChatDropZone(work: work)) }
}

private struct ChatDialogs: ViewModifier {
    @EnvironmentObject var app: JarvisStore
    @ObservedObject var work: HomeComposer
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
            case .usage: WorkLoginView(agent: work.agent, selectedModel: work.options.model, selectedName: work.currentModel?.name)
            default: ChatToolSheet(work: work, editor: $editor, panel: panel)
            }
        }.task(id: work.agent.rawValue + "|" + (work.folder?.path ?? "")) {
            let agent = work.agent, folder = work.folder
            let skills = await ChatCommand.skills(agent, folder: folder)
            guard !Task.isCancelled, work.agent == agent, work.folder == folder else { return }
            work.installedSkills = skills
        }
    }
}

private struct ChatToolSheet: View {
    @ObservedObject var work: HomeComposer
    @Binding var editor: String
    let panel: ChatPanel
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) var dismiss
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
                    case .context:
                        Text(work.modelName).deskFont(.headline)
                        Text(work.folder?.path ?? "—").textSelection(.enabled)
                        Text(t("本次附件", "Attachments") + " · \(work.files.count)")
                        ForEach(work.files, id: \.self) { url in Text(verbatim: url.lastPathComponent) }
                        Text(t("最多使用 8 条近期消息，遵循本次权限。", "Up to 8 recent messages within this scope."))
                    case .mcp:
                        Toggle(t("首页允许 Jarvis 记忆工具", "Enable Jarvis memory tools"),
                               isOn: $work.toolsEnabled
                        )
                        .toggleStyle(.switch).disabled(app.pending != nil)
                        Text((work.toolsEnabled ? app.homeAccess : .selected).title(app.english)).font(.headline)
                        if work.toolsEnabled && app.homeAccess != .selected {
                            let tools: [HomeTool] =
                                [.catalog, .search, .get, .links, .desk, .database]
                                + (app.homeAccess == .full
                                    ? [
                                        .memoryCreate, .memoryEdit, .memoryMerge, .memoryDelete, .todoCreate,
                                        .todoEdit, .reviewGenerate, .reviewStatus, .dreamFirst, .dreamStatus,
                                        .fileSearch, .evidenceSearch, .agentSpawn, .agentStatus,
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
                            Text(t("当前客户端尚未发现本地技能。", "No local skills found for this provider."))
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
    }
}
