import SwiftUI

/// Owned by the desktop store, so switching panes doesn't cancel a turn or
/// replace the Home composer. Neither tracking nor Dreaming reads this journal.
@MainActor final class MemoryChatSession: ObservableObject {
    private let file: URL
    private var previous: Data?
    @Published private var history = [String: [Entry]]()
    @Published private var edits = [String: String]()
    @Published private(set) var liveChat: ChatFrame?
    @Published private(set) var question: Entry?
    @Published private(set) var tool: HomeTool?
    @Published private(set) var issue: Issue?
    @Published private(set) var readOnly = false
    @Published var expanded = false
    private var job: Task<Void, Never>?

    enum Issue: Equatable { case invalid, unsaved, failed, stopped, unavailable }
    static let starters = [
        ("请帮我对记忆进行整理","Please organize my memories"),
        ("帮我优化记忆内容，保留重要细节。","Refine my memories and keep the important details."),
        ("找找重复的记忆，告诉我哪些适合合并。","Find duplicate memories and suggest which ones to merge."),
        ("回顾最近的工作，看看哪些任务有了新进展。","Review recent work and highlight progress on my tasks."),
        ("检查记忆中的项目归属，标出需要核实的地方。","Check how my memories are grouped and flag anything uncertain."),
        ("梳理近期的决定和承诺，列出还需要跟进的事。","Review recent decisions and commitments and list what needs follow-up.")
    ]
    static func starter(_ english:Bool)->String { english ? starters[0].1 : starters[0].0 }
    static func isSuggestion(_ text:String)->Bool { starters.contains{$0.0==text || $0.1==text} }
    @Published private var suggestion=0
    func refreshSuggestion() {
        guard !busy else{return}
        suggestion=Self.starters.indices.filter{$0 != suggestion}.randomElement() ?? 0
    }
    var busy: Bool { question != nil }
    var hasDraft: Bool {
        issue == .unsaved
            || edits.values.contains {
                !$0.isEmpty && !Self.isSuggestion($0)
            }
    }
    var blocked: Bool { issue == .invalid || issue == .unsaved }
    func scope(_ home: HomeAccess) -> HomeAccess { readOnly && home == .full ? .memory : home }
    func setReadOnly(_ value: Bool) {
        guard !busy else { return }
        readOnly = value
        expanded = false
        if !blocked { issue = nil }
    }
    func entries(_ access: HomeAccess) -> [Entry] { history[access.rawValue] ?? [] }
    func draft(_ access: HomeAccess, english: Bool) -> String {
        edits[access.rawValue] ?? (entries(access).isEmpty ? (english ? Self.starters[suggestion].1:Self.starters[suggestion].0) : "")
    }
    func edit(_ value: String, access: HomeAccess) {
        edits[access.rawValue] = value
        if !blocked { issue = nil }
    }

    init(home: URL) {
        file = home.appendingPathComponent("memory-chat-v1.json")
        reload()
    }
    private static let maxSize = 32 * 1024 * 1024
    private func read() throws -> Data? {
        let fm = FileManager.default
        let parent = file.deletingLastPathComponent()
        guard
            parent.resolvingSymlinksInPath().appendingPathComponent(file.lastPathComponent).path
                == file.resolvingSymlinksInPath().path
        else { throw WorkIssue.failed }
        if !fm.fileExists(atPath: file.path) {
            guard (try? fm.destinationOfSymbolicLink(atPath: file.path)) == nil else { throw WorkIssue.failed }
            return nil
        }
        return try LocalConnector.read(file, max: Self.maxSize)
    }
    func reload() {
        guard !busy, issue != .unsaved else { return }
        do {
            let data = try read()
            let logs = try data.map { try JSONDecoder().decode([String: [Entry]].self, from: $0) } ?? [:]
            for (scope, rows) in logs {
                guard ["full", "memory"].contains(scope), rows.count.isMultiple(of: 2),
                    rows.enumerated().allSatisfy({ $1.scope == scope && $1.user == $0.isMultiple(of: 2) }),
                    Set(rows.map(\.id)).count == rows.count
                else { throw WorkIssue.failed }
            }
            history = logs
            previous = data
            issue = nil
        } catch { issue = .invalid }
    }
    private func save(_ next: [String: [Entry]]) throws {
        let folder = file.deletingLastPathComponent()
        let tmp = folder.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(next)
        guard data.count <= Self.maxSize, try read() == previous else { throw WorkIssue.failed }
        try UpdateInstall.writePrivate(data, to: tmp)
        defer { try? fm.removeItem(at: tmp) }
        guard rename(tmp.path, file.path) == 0 else { throw WorkIssue.failed }
        previous = data
    }
    func retrySave() {
        guard issue == .unsaved else { return }
        do {
            try save(history)
            issue = nil
        } catch { issue = .unsaved }
    }
    func clear(_ access: HomeAccess) {
        guard !busy, !blocked else { return }
        var next = history
        next[access.rawValue] = nil
        do {
            try save(next)
            history = next
            if edits[access.rawValue]?.isEmpty == true { edits[access.rawValue] = nil }
            issue = nil
            expanded = false
        } catch { issue = .invalid }
    }
    func cancel() {
        guard let active = question else { return }
        job?.cancel()
        liveChat = nil
        job = nil
        question = nil
        tool = nil
        if let key = active.scope { edits[key] = active.text }
        issue = .stopped
    }
    /// Manual editing is granted to the confirmed question only, never to a
    /// session, a previous message, or a particular spelling of the default.
    func send(app: JarvisStore, memory: MemoryStore, confirmedEdit: String? = nil) {
        let access = scope(app.homeAccess)
        let text = draft(access, english: app.english).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !blocked, !text.isEmpty, access != .selected else { return }
        if let confirmedEdit {
            guard access == .full, text == confirmedEdit, !Self.isSuggestion(text)
            else { return }
        }
        guard app.account?.signedIn != false else {
            app.showLogin = true
            return
        }
        guard app.assistantLibrary === memory, !memory.error, !app.storageProblem else {
            issue = .unavailable
            return
        }
        let root = app.home.deletingLastPathComponent()
        let channel = access == .full ? AssistantChannel(root: root, id: UUID()) : nil
        var client = HomeChat(access: access, sources: [], directory: app.home)
        client.memoryOnly = true
        let cleanup = access == .full && confirmedEdit == nil
        client.generalCleanup = cleanup
        client.channelID = channel?.id
        #if JARVIS_MEMORY_TEST
            client.fixture = root
        #endif
        let turn = Entry(user: true, text: text, scope: access.rawValue)
        let old = entries(access)
        guard let prompt = try? client.prompt(question: text, history: old, attachments: [], english: app.english)
        else {
            issue = .failed
            return
        }
        question = turn
        issue = nil
        tool = nil
        expanded = true
        job = Task { [weak self, weak app] in
            guard let self, let app, self.question?.id == turn.id, !Task.isCancelled else { return }
            @MainActor func active() -> Bool {
                self.question?.id == turn.id && self.scope(app.homeAccess) == access
                    && app.assistantLibrary === memory
            }
            defer {
                if self.question?.id == turn.id {
                    self.question = nil
                    self.tool = nil
                    self.job = nil
                }
            }
            do {
                try channel?.open()
                let server = Task { @MainActor in
                    if let channel {
                        await channel.serve(
                            app: app, memories: memory, memoryOnly: true, cleanup: cleanup, active: active)
                    }
                }
                defer {
                    server.cancel()
                    channel?.close()
                }
                let stream = ChatStream()
                self.liveChat = stream.snapshot
                let watch = stream.watch { frame in if active() { self.liveChat = frame } }
                defer {
                    watch.cancel()
                    if self.question?.id == turn.id { self.liveChat = nil }
                }
                let reply = try await client.run(prompt, stream: stream) { [weak self] value in
                    Task { @MainActor in
                        if self?.question?.id == turn.id { self?.tool = value }
                    }
                }
                guard !Task.isCancelled, active() else { return }
                let answer = Entry(
                    user: false, text: reply.text, scope: access.rawValue, tools: reply.tools,
                    activity: stream.finish())
                self.history[access.rawValue] = old + [turn, answer]
                self.edits[access.rawValue] = ""
                do { try self.save(self.history) } catch { self.issue = .unsaved }
            } catch {
                guard !Task.isCancelled, active() else { return }
                self.edits[access.rawValue] = text
                self.issue = .failed
            }
        }
    }
}

struct MemoryChat: View {
    @EnvironmentObject private var app: JarvisStore
    var body: some View {
        MemoryChatPanel(session: app.memoryChat, enlarged: false)
    }
}

private struct MemoryChatPanel: View {
    @EnvironmentObject private var app: JarvisStore
    @EnvironmentObject private var memory: MemoryStore
    @Environment(\.deskDismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var session: MemoryChatSession
    let enlarged: Bool
    private var horizontalInset: CGFloat { enlarged ? DeskSurfaceStyle.contentInset : 15 }
    @State private var large = false
    @State private var clear = false
    @State private var remembered: MemoryRecord?
    @State private var confirmingEdit = false
    @State private var pendingEdit = ""
    @FocusState private var focus: Bool
    private var access: HomeAccess { session.scope(app.homeAccess) }
    private var rows: [Entry] { session.entries(access) }
    private var instruction: String {
        draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var draft: Binding<String> {
        Binding(get: { session.draft(access, english: app.english) }, set: { session.edit($0, access: access) })
    }
    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header.tourTarget(.memoryChat, when:!enlarged)
            if enlarged || session.expanded && (!rows.isEmpty || session.busy) {
                transcript
                    .frame(height: enlarged ? nil : 218)
                    .frame(maxHeight: enlarged ? .infinity : nil)
            }
            status
            if access != .selected { composer.id(access).tourTarget(.memoryEdit, when:!enlarged) }
        }
        .onAppear {if !enlarged {session.refreshSuggestion()}}
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, enlarged ? DeskSurfaceStyle.contentInset : 13)
        .background {
            if !enlarged {
                let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
                shape.fill(LinearGradient(
                    colors: [app.accent.opacity(0.07), .purple.opacity(0.035)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .background(Color.white.opacity(scheme == .dark ? 0.035 : 0.69), in: shape)
                    .overlay(shape.stroke(app.accent.opacity(0.12)))
            }
        }
        .deskSheet(isPresented: $large) {
            MemoryChatPanel(session: session, enlarged: true).frame(
                minWidth: 620, idealWidth: 810, minHeight: 420, idealHeight: 565)
        }
        .deskAlert(t("清空本模式的记忆对话？", "Clear this memory chat?"), isPresented: $clear) {
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(t("清空对话", "Clear chat"), role: .destructive) { session.clear(access) }
        } message: {
            Text(
                t(
                    "仅清除本模式的问答记录，已保存的记忆保持不变。",
                    "Only this mode’s chat history is cleared. Your saved memories stay intact."))
        }
        .deskAlert(t("本次允许直接编辑记忆？", "Allow direct edits for this request?"), isPresented: $confirmingEdit) {
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) { pendingEdit = "" }
            DeskAlertButton(t("仅本次允许并发送", "Allow once and send"), role: .destructive) {
                session.send(app: app, memory: memory, confirmedEdit: pendingEdit)
                pendingEdit = ""
            }
        } message: {
            Text(
                verbatim: t(
                    "可修改、合并或删除指定的手动及自动记忆。操作会直接保存。下一次发送自动恢复保护。",
                    "This can change, merge or delete the manual or automatic memories you specify. Changes are saved directly. Protection resumes on the next request."
                ) + "\n\n" + String(pendingEdit.prefix(350)) + (pendingEdit.count > 350 ? "…" : ""))
        }
        .onChange(of: access) { _, _ in
            pendingEdit = ""
            confirmingEdit = false
            clear = false
        }
    }
    private var header: some View {
        HStack(spacing: 9) {
            Image(deskIcon: "sparkles").symbolRenderingMode(.hierarchical).font(
                .system(size: 16, weight: .semibold)
            )
            .foregroundStyle(app.accent)
            Text(t("与 Jarvis 对话", "Ask Jarvis")).deskFont(.system(size: 14, weight: .semibold)).foregroundStyle(
                Color.primary)
            if access != .selected {
                Text(
                    access == .full
                        ? t("含私密记忆 · 默认保护手动记录", "Includes private · Manual entries protected by default")
                        : t("仅检索 · 非私密", "Search · Non-private")
                )
                .deskFont(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if !enlarged, !rows.isEmpty || session.busy {
                Button {
                    session.expanded.toggle()
                } label: {
                    Label(
                        session.expanded ? t("收起", "Collapse") : t("对话记录", "History"),
                        deskIcon: session.expanded ? "chevron.up" : "clock.arrow.circlepath")
                }
                .deskButtonCursors(.plain).deskFont(.callout)
            }
            let hasOptions = app.homeAccess == .full || !rows.isEmpty
            if !enlarged && access != .selected {
                if hasOptions {
                    DeskBarGroup { optionsMenu; expandButton }
                } else {
                    expandButton
                }
            } else if hasOptions {
                optionsMenu
            }
            if enlarged {
                DeskPanelClose(t("关闭", "Close")) { dismiss() }
            }
        }.foregroundStyle(.secondary)
    }
    private var expandButton: some View {
        DeskBarButton("arrow.up.left.and.arrow.down.right", t("放大对话", "Expand chat")) {
            large = true
        }
    }

    private var optionsMenu: some View {
        DeskMenu(bar: true) {
            if app.homeAccess == .full {
                DeskMenuChoice(t("搜索与整理", "Search & organize"), icon: "sparkles", selected: access == .full) {
                    session.setReadOnly(false)
                }.disabled(session.busy)
                DeskMenuChoice(t("只读检索", "Read only"), icon: "magnifyingglass", selected: access == .memory) {
                    session.setReadOnly(true)
                }.disabled(session.busy)
                if access == .full {
                    DeskMenuAction {
                        pendingEdit = instruction
                        confirmingEdit = true
                    } label: {
                        Label(t("本次直接编辑记忆…", "Direct edits for this request…"), deskIcon: "lock.open")
                    }
                    .disabled(
                        session.busy || session.blocked || instruction.isEmpty
                            || MemoryChatSession.isSuggestion(instruction))
                }
            }
            if !rows.isEmpty {
                if app.homeAccess == .full { DeskMenuSeparator() }
                DeskMenuAction(t("清空对话", "Clear chat"), role: .destructive) { clear = true }.disabled(
                    session.busy || session.blocked)
            }
        } label: {
            Image(deskIcon: "ellipsis")
        }
        .deskTooltip(t("对话选项", "Chat options"))
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(t("搜索记忆，或告诉 Jarvis 如何整理…", "Search or organize your memories…"), text: draft, axis: .vertical)
                .textFieldStyle(.plain).modifier(ChatTypography(input: true)).lineLimit(1...5)
                .focused($focus).disabled(session.busy || session.blocked)
                .padding(.vertical, 7)
                .chatReturn(enabled:!session.busy && !session.blocked && !instruction.isEmpty) {submit()}
            if session.busy {
                Button {
                    session.cancel()
                } label: {
                    Image(deskIcon: "stop.fill").frame(width: 30, height: 30)
                        .background(.quaternary, in: DeskActionStyle.iconShape)
                }.buttonStyle(DeskActionStyle()).deskTooltip(t("停止", "Stop"))
            } else {
                if !draft.wrappedValue.isEmpty {
                    Button {
                        draft.wrappedValue = ""
                        focus = true
                    } label: { Image(deskIcon: "xmark") }
                    .deskBarControl()
                    .accessibilityLabel(t("清空输入", "Clear input"))
                    .deskTooltip(t("清空输入", "Clear input"))
                }
                Button {
                    remembered = .remember(instruction)
                } label: {
                    Label(t("记住", "Remember"), deskIcon: "pin")
                }
                .buttonStyle(QuietPill(compact: true))
                .disabled(instruction.isEmpty || MemoryChatSession.isSuggestion(instruction))
                .help(t("将输入内容保存为置顶记忆，确认后生效", "Review and pin this text as a memory"))
                .accessibilityIdentifier("memory.remember")
                .deskSheet(item: $remembered) { item in
                    MemoryEditor(initial: item) { _ in
                        app.flash(t("记忆已保存", "Memory saved"))
                    }
                }
                Button {
                    submit()
                } label: {
                    Image(deskIcon: "arrow.up").font(.system(size: 15, weight: .bold))
                        .frame(width: 30, height: 30).foregroundStyle(.white).background(
                            app.accent.gradient, in: DeskActionStyle.iconShape)
                }.buttonStyle(DeskActionStyle()).disabled(
                    session.blocked || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .deskTooltip(t("发送给 Jarvis", "Ask Jarvis"), keys: ["↩"])
            }
        }
        .padding(.leading, 13).padding(.trailing, 6).padding(.vertical, 5)
        .background(.background.opacity(0.85), in: .rect(cornerRadius: 14))
        .deskSearchRegion()
    }
    private func submit() {
        session.send(app: app, memory: memory)
    }
    @ViewBuilder private var status: some View {
        if access == .selected {
            Text(
                t(
                    "首页设置为「仅所选」，记忆检索已关闭。可在首页输入框下方调整权限。",
                    "Memory access is off. Change Selected only under the Home composer to use memory search.")
            )
            .foregroundStyle(.secondary).deskFont(.callout)
        } else if let issue = session.issue {
            HStack {
                switch issue {
                case .stopped:
                    Text(t("对话已停止。已保存的修改会保留。", "Stopped. Saved edits are retained."))
                case .failed:
                    Text(
                        t(
                            "未收到完整回复。请先查看已保存的修改，再决定是否重新发送。",
                            "Reply interrupted. Check saved edits before sending again."))
                case .unavailable:
                    Text(t("记忆库尚未就绪，请检查本地存储。", "The library is not ready. Check local storage."))
                case .invalid:
                    Text(t("无法读取或保存对话。原文件已保留。", "Cannot read or save chat. The original file was preserved."))
                    Button(t("重新读取", "Reload")) { session.reload() }
                case .unsaved:
                    Text(t("本次回复尚未保存在本机。", "This reply has not been saved locally."))
                    Button(t("重新保存", "Retry save")) { session.retrySave() }
                }
            }.deskFont(.callout).foregroundStyle(.secondary)
        }
    }
    private var transcript: some View {
        ScrollViewReader { proxy in
            DeskScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(rows) { row in
                        if row.user {
                            HStack {
                                Spacer(minLength: 40)
                                TranscriptPlainText(text: row.text).padding(.horizontal, 12).padding(
                                    .vertical, 8
                                )
                                .background(app.accent.opacity(0.11), in: .rect(cornerRadius: 14))
                            }.id(row.id)
                        } else {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text("Jarvis").fontWeight(.semibold)
                                    Spacer()
                                    WorkCopy(text: row.text, title: t("复制完整回复", "Copy full response"))
                                }
                                if let value = row.activity {
                                    ChatActivityView(value: value, en: app.english, replyText:row.text).id(value.id)
                                }
                                WorkReply(source: row.text, english: app.english).equatable().id(row.text)
                                    .environment(\.chatMediaRoot,app.chatInput.folder)
                                if let root=app.chatInput.folder {
                                    TranscriptFiles(source:row.text,root:root,english:app.english)
                                }
                            }.id(row.id)
                        }
                    }
                    if let entry = session.question, entry.scope == access.rawValue {
                        if let frame = session.liveChat {
                            ChatLiveReply(frame: frame, en: app.english).id(entry.id).environment(\.chatMediaRoot,app.chatInput.folder)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    Color.clear.frame(height: 1).id("memory-tail")
                }.modifier(ChatTypography()).padding(.trailing, 8).padding(.vertical, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .deskScrollGutters(horizontalInset)
            .modifier(
                WorkScrollFollow(
                    proxy: proxy, target: "memory-tail",
                    revision: rows.count * 100000 + (session.liveChat?.version ?? 0), en: app.english))
        }
    }
}
