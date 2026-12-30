import SwiftUI

struct DeskHome: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        ZStack {
            switch app.firstRunning ? .chat : app.mode {
            case .chat: Conversation()
            case .tasks: TodoDesk()
            case .review: DailyReview()
            case .dream: DreamDesk()
            }
        }.animation(reduce ? nil : .easeOut(duration: 0.12), value: app.mode)
    }
}

extension JarvisStore {
    // A session can reserve an empty log, or delay creating it until the first final transcript.
    var hasConversationContent: Bool {
        if activeChat?.entries.isEmpty == false { return true }
        guard voice.active, voice.activeChatID == chatID else { return false }
        return !voice.liveUserTranscript.isEmpty
            || !voice.liveAssistantText.isEmpty || voice.liveChat != nil
    }
}

struct Conversation: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) var reduce
    private struct ContextRoute: Identifiable {
        let id = UUID()
        let updates: Bool
        var source: String? = nil
    }
    @State private var picker: ContextRoute?
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var stream = AuroraStream()
    private var lights: [ConnectorUpdate] { hub.homeOrbit }
    private var dreamLights: [ConnectorUpdate] {
        let authorized = Set(app.firstDream?.confirmedIDs ?? [])
        return lights.filter { authorized.contains($0.id) }
    }
    private func inspectUpdates(_ id: String?) {
        picker = ContextRoute(updates: true, source: id)
    }
    @State private var routing = false
    @State private var schedule:TodoSchedule?
    @State private var teamSheet: HomeTeamSheet?
    private func showTeam(_ board: Bool) {
        guard scope == .full else {
            app.flash(app.t("协作需要完全访问权限。","Collaboration requires full access."))
            return
        }
        let endpoint = app.collaborationEndpoint(app.chatID ?? input.address)
        let work = WorkSession.shared
        if work.memoryApp == nil { work.memoryApp = app }
        if work.folder == nil { work.folder = app.projectRoot }
        teamSheet = HomeTeamSheet(work:endpoint,board:board)
    }
    @State private var nearPrompt = false
    @State private var showScope = false
    @Environment(\.controlActiveState) private var activity
    @State private var focus = false
    var input: WorkSession { app.chatInput }
    var scope: HomeAccess { app.effectiveHomeAccess }
    private var isLanding: Bool { !app.hasConversationContent || app.firstRunning }
    var attached: [MemoryRecord] {
        app.chatAttachments(in: memory.records)
    }
    private var composerPrompt: String {
        if routing { return app.t("描述任务，发送后交给 Work 执行…", "Describe a task to run in Work…") }
        if busy && app.chatID == app.pending {
            return app.t("回车排队，纯文本可在支持时引导当前轮…","Return to queue. Steer with text when available…")
        }
        if app.chosen.count == 1, let row = attached.first {
            if row.category == .projects {
                return app.t("想让 Jarvis 为这个项目做什么？", "What should Jarvis do for this project?")
            }
            if row.category == .tasks {
                return app.t("想让 Jarvis 如何处理这项任务？", "How should Jarvis help with this task?")
            }
        }
        return app.t("问问 Jarvis，@ 引用文件，/ 使用命令", "Ask Jarvis, @ files, / commands")
    }
    var busy: Bool { app.pending != nil && !(app.voice.active && app.pending == app.voice.activeChatID) }
    private var busyHere: Bool { app.pending != nil && app.pending == app.chatID && !app.voice.active }
    private var hasDraft: Bool {
        !app.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !input.files.isEmpty
    }
    private var voiceVisible: Bool { app.voice.active || app.voice.phase != .idle }
    private var voiceHere: Bool { app.voice.active && app.voice.activeChatID == app.chatID }
    private func toggleVoice() {
        if isLanding && !app.composing { begin() }
        app.voice.toggle(app: app, memory: memory)
    }
    var ready: Bool {
        input.pendingTransfers == 0
            && (!app.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !input.files.isEmpty)
            && (routing || !busy || app.canQueue)
    }
    var body: some View {
        Group {
            if isLanding {
                landing
                    .padding(.horizontal, -28).padding(.top, -66).padding(.bottom, -20)
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    history
                    if let chat=app.chatID {
                        HomeRunBar(planner:app.planner,chat:chat,goal:(app.pending==chat ? app.liveGoal:nil) ?? app.activeChat?.entries.last(where:{$0.goal != nil})?.goal,control:{ action in
                            if app.pending==chat {
                                if app.guideDriver?.controlGoal(clear:action=="clear") != true {app.flash(app.t("目标状态已变化，请重试。","Goal state changed. Try again."))}
                            } else {
                                let draft=app.draft
                                app.draft="/goal "+action
                                app.send(records:memory.records)
                                app.draft=draft
                            }
                        },edit:{schedule=$0}).padding(.bottom,6)
                    }
                    composer.tourTarget(.chat).zIndex(5)
                    Text(
                        app.t("最多带入 8 条近期消息。", "Up to 8 recent messages. ") + scope.detail(app.english)
                    )
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 9)
                }.frame(maxWidth: 760, maxHeight: .infinity).padding(.horizontal, 12)
                    .transition(.opacity)
            }
        }
        .sheet(item:$schedule) {job in ScheduleEditor(planner:app.planner,job:job)}
        .sheet(item: $teamSheet) { sheet in
            if sheet.board { SharedWorkspacePanel(work:sheet.work) }
            else { WorkTeamPanel(work:sheet.work,draft:$app.draft) }
        }
        .task(id: app.chatID) {
            guard let chat = app.chatID, scope == .full else { return }
            _ = app.collaborationEndpoint(chat)
        }
        .chatDrop(input)
        .chatDialogs(input, editor: $app.draft)
        .onChange(of: input.files) { _, files in if !files.isEmpty && isLanding { app.composing = true } }
        .animation(reduce ? nil : .easeOut(duration: 0.22), value: isLanding)
        .sheet(
            item: $picker,
            onDismiss: {
                if app.composing || !isLanding { focus = true }
            }
        ) { route in ContextPicker(source: route.source, updates: route.updates) }
        .onChange(of: app.chatID) { _, _ in routing = false }
        .onChange(of: app.draft) { previous, newValue in
            if previous.isEmpty && !newValue.isEmpty {
                if isLanding { app.composing = true }
                focus = true
            }
        }
    }

    private func begin() {
        stream.bookCenter = nil
        app.composing = true
        nearPrompt = false
    }

    private func fold() {
        if voiceVisible { app.voice.stop() }
        focus = false
        app.composing = false
        nearPrompt = false
    }

    private var landing: some View {
        GeometryReader { bounds in
            let size = bounds.size
            let wide = min(715, size.width - 92)
            let narrow = min(328, size.width * 0.39)
            let dreaming = app.firstRunning
            let expanded = (app.composing || voiceVisible) && !dreaming
            // Match the center and radius of Aurora's focused ring in the Metal backdrop.
            let ringY = size.height / 2 - min(152, size.height * 0.207)
            let radius = min(60, size.height * 0.077)
            ZStack {
                AuroraBackdrop(stream: stream, editing: expanded, count: app.draft.count, dreaming: dreaming, dismiss: fold)
                    .allowsHitTesting(!dreaming)
                    .frame(width: size.width, height: size.height)
                if !dreaming {
                if voiceVisible {
                    VoiceLandingEmblem(voice: app.voice)
                        .frame(width: radius, height: radius)
                        .position(x: size.width / 2, y: ringY)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                VStack(spacing: 0) {
                    if voiceVisible {
                        // Yield space to a growing text draft or attachments in a short window.
                        Color.clear.frame(maxHeight: ringY + radius * 1.65).allowsHitTesting(false)
                        VStack(spacing: 6) {
                            welcome
                            Text(voiceSubtitle)
                                .font(.system(size: 15, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .contentTransition(reduce ? .identity : .opacity)
                        }
                        .padding(.bottom, 24).allowsHitTesting(false)
                        .transition(.opacity)
                    } else if !expanded {
                        welcome
                            .padding(.bottom, 25)
                            .transition(.opacity.combined(with: .scale(scale: 0.93)))
                    }
                    ZStack {
                        if expanded {
                            composer
                                .task(id: activity) {
                                    // The AppKit field editor enters the window on the next layout pass.
                                    // Request focus after it exists, including when a background window is activated.
                                    try? await Task.sleep(for: .milliseconds(38))
                                    guard !Task.isCancelled, app.composing, picker == nil, !app.showLogin,
                                        !app.showSettings, !app.showSearch, app.mode == .chat,
                                        app.section == .jarvis, app.editTodo == nil
                                    else { return }
                                    focus = true
                                }
                                .onExitCommand(perform: fold)
                                .transition(.opacity)
                        } else {
                            idlePrompt.background(ChatLandingKeys(app: app)).transition(.opacity)
                        }
                    }.frame(width: expanded ? wide : narrow).tourTarget(.chat).zIndex(5)
                    if expanded && !voiceVisible {
                        suggestions.padding(.top, 18)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }
                .zIndex(expanded ? 5 : 0)
                .frame(height: voiceVisible ? size.height - 20 : nil, alignment: .top)
                .offset(y: voiceVisible ? 0 : expanded ? min(99, size.height * 0.136) : size.height * 0.012)
                .animation(reduce ? nil : .spring(duration: 0.6, bounce: 0.07), value: expanded)
                .animation(reduce ? nil : .smooth(duration: 0.32), value: voiceVisible)
                }
                let fallback = CGPoint(
                    x: (size.width - wide) / 2 + 74,
                    y: size.height / 2 + min(99, size.height * 0.136) + 4)
                UpdateCloud(
                    stream: stream, items: dreaming ? dreamLights : lights, size: size, seat: fallback,
                    editing: expanded, dreaming: dreaming
                ) { id in
                    inspectUpdates(id)
                }.zIndex(4)
                if dreaming {
                    FirstDreamStatus().frame(maxHeight:.infinity,alignment:.bottom)
                        .padding(.bottom,16).zIndex(6)
                }
            }.frame(width: size.width, height: size.height)
                .coordinateSpace(name: "conversationCanvas")
                .clipped()
        }
    }

    private var voiceSubtitle: String {
        switch app.voice.phase {
        case .idle, .connecting: return app.t("准备开始语音对话", "Getting ready for voice chat")
        case .listening:
            return app.voice.muted ? app.t("麦克风已静音", "Microphone muted")
                : app.t("Jarvis 正在聆听", "Jarvis is listening")
        case .thinking: return app.t("Jarvis 正在思考", "Jarvis is thinking")
        case .speaking: return app.t("Jarvis 正在回答", "Jarvis is speaking")
        case .interrupted: return app.t("请继续", "Go ahead")
        case .error: return app.t("可以重试，或用文字继续", "Try again or continue by typing")
        }
    }

    private var welcome: some View {
        TimelineView(.everyMinute) { ctx in
            let hour = Calendar.current.component(.hour, from: ctx.date)
            let greet =
                hour < 6
                ? app.t("夜深了", "Hello")
                : hour < 12
                    ? app.t("早上好", "Good morning")
                    : hour < 18 ? app.t("下午好", "Good afternoon") : app.t("晚上好", "Good evening")
            let name = app.userName
            let greeting = greet + (name.isEmpty ? "" : (app.english ? ", " : "，") + name)
            Text(greeting)
                .font(.system(size: 34, weight: .medium, design: .rounded))
                .tracking(app.english ? -0.92 : 1.35)
                .foregroundStyle(
                    LinearGradient(
                        colors: scheme == .dark
                            ? [.white, Color(red: 0.85, green: 0.84, blue: 1)]
                            : [Color(red: 0.20, green: 0.23, blue: 0.28), Color(red: 0.32, green: 0.37, blue: 0.44)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .lineLimit(1).minimumScaleFactor(0.68).frame(maxWidth: 410)
                .shadow(color: .black.opacity(scheme == .dark ? 0.12 : 0), radius: 8, y: 3)
        }.allowsHitTesting(false)
    }

    private var idlePrompt: some View {
        let dark = scheme == .dark
        let hint = app.t("问问 Jarvis…", "Ask Jarvis…")
        return HStack(spacing: 10) {
            Button(action: begin) {
                HStack(spacing: 11) {
                    Image(systemName: app.draft.isEmpty ? "sparkles" : "square.and.pencil")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    dark
                                        ? Color(red: 0.75, green: 0.93, blue: 1)
                                        : Color(red: 0.31, green: 0.63, blue: 0.80),
                                    dark
                                        ? Color(red: 0.78, green: 0.65, blue: 1)
                                        : Color(red: 0.37, green: 0.52, blue: 0.75),
                                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                        .symbolEffect(.bounce, value: nearPrompt)
                    Text(app.draft.isEmpty ? hint : app.draft)
                        .font(.system(size: 15.5, weight: .regular))
                        .foregroundStyle(.primary.opacity(app.draft.isEmpty ? 0.68 : 0.94))
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text("⌘ L")
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.primary.opacity(0.065), in: .rect(cornerRadius: 7))
                }
                .padding(.leading, 19).frame(height: 54).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(app.t("展开输入框", "Expand composer"))
            .keyboardShortcut(app.section != .jarvis || app.activeChat == nil ? nil : KeyboardShortcut("l", modifiers: .command))
            .accessibilityValue(app.draft.isEmpty ? hint : app.draft)
            VoiceIdleQuickPill(onToggleVoice: toggleVoice)
                .disabled(busyHere).padding(.trailing, 10)
        }
        .background {
            Capsule().fill(dark ? Color(white: 0.145).opacity(0.81) : Color.white.opacity(0.80))
                .glassEffect(.regular.interactive(), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(dark ? 0.36 : 0.94), .primary.opacity(0.075),
                                dark
                                    ? .purple.opacity(nearPrompt ? 0.47 : 0.14)
                                    : Color(red: 0.52, green: 0.68, blue: 0.82).opacity(nearPrompt ? 0.40 : 0.22),
                            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        }
        .contentShape(Capsule())
        .shadow(
            color: dark
                ? .indigo.opacity(nearPrompt ? 0.28 : 0.09)
                : Color(red: 0.39, green: 0.53, blue: 0.66).opacity(nearPrompt ? 0.18 : 0.08),
            radius: nearPrompt ? 25 : 17, y: 6
        )
        .shadow(color: .black.opacity(dark ? 0.14 : 0.04), radius: 7, y: 2)
        .scaleEffect(nearPrompt && !reduce ? 1.026 : 1)
        .onHover { nearPrompt = $0 }
        .animation(reduce ? nil : .smooth(duration: 0.23), value: nearPrompt)
    }

    private var suggestions: some View {
        HStack(spacing: 10) {
            quick("checkmark.circle", app.t("添加待办", "Add a to-do")) { app.tasks(app.draft) }
            quick("sun.horizon", app.t("回顾今天", "Review today")) { app.mode = .review }
            quick("arrow.up.forward.square", app.t("交给 Work", "Hand off to Work")) {
                if ready {
                    handoff()
                } else {
                    routing = true
                    focus = true
                }
            }
        }
    }
    private func quick(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                Text(label).font(.system(size: 13, weight: .medium))
            }
        }.buttonStyle(QuietPill())
    }

    @ViewBuilder var tokens: some View {
        if !app.chosen.isEmpty && !routing {
            let available = attached
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(app.chosen, id: \.self) { id in
                        let row = available.first { $0.id == id }
                        let unavailable =
                            memory.records.contains { $0.id == id && $0.isPrivate }
                            ? app.t("私密条目需完全访问", "Private item requires full access")
                            : app.t("记忆已不可用", "Memory unavailable")
                        Button {
                            app.chosen.removeAll { $0 == id }
                        } label: {
                            HStack {
                                Image(systemName: row?.category.icon ?? "exclamationmark.triangle")
                                if row?.isPrivate == true { Image(systemName: "lock.fill") }
                                Text(verbatim: row?.title ?? unavailable).lineLimit(1).frame(maxWidth: 184)
                                Image(systemName: "xmark")
                            }
                            .font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
                            .background((row == nil ? Color.orange : app.accent).opacity(0.12), in: Capsule())
                        }.buttonStyle(.plain).help(row.map(JarvisStore.context) ?? unavailable)
                            .accessibilityLabel(
                                app.t("移除附件", "Remove attachment") + " · " + (row?.title ?? unavailable)
                            )
                            .accessibilityIdentifier("chat.memory." + id.uuidString)
                    }
                }
            }
        }
    }
    var actions: some View {
        let appCount = lights.count
        return HStack(spacing: 9) {
            if routing {
                Label(app.t("交给 Work", "Send to Work"), systemImage: "terminal")
                    .font(.callout).foregroundStyle(app.accent)
                ToolGlyph("xmark.circle", app.t("回到问答", "Back to chat")) { routing = false }
            } else {
                Menu {
                    Button(app.t("添加文件或图片…", "Add files or images…"), systemImage: "paperclip") {
                        input.chooseFiles(false)
                    }
                    Button(app.t("添加文件夹…", "Add folder…"), systemImage: "folder") { input.chooseFiles(true) }
                    Button(app.t("命令与工具", "Commands and tools"), systemImage: "command") {
                        if app.draft.isEmpty {
                            app.draft = "/"
                            input.requestFocus()
                        } else {
                            input.panel = .help
                        }
                    }
                    Divider()
                    Button(app.t("选择记忆", "Attach memories"), systemImage: "square.stack.3d.up") {
                        picker = ContextRoute(updates: false)
                    }
                    Button(app.t("转为待办", "Create a to-do"), systemImage: "checkmark.circle") { app.tasks(app.draft) }
                    Button(app.t("转交 Work", "Hand off to Work"), systemImage: "terminal") {
                        routing = true
                        focus = true
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 16, weight: .medium)).frame(width: 30, height: 30)
                        .background(.primary.opacity(0.05), in: Circle())
                }.menuStyle(.borderlessButton).tint(.primary).menuIndicator(.hidden).fixedSize().help(
                    app.t("更多操作", "More actions"))
                Button {
                    picker = ContextRoute(updates: appCount > 0 && app.chosen.isEmpty && app.draft.isEmpty)
                } label: {
                    HStack(spacing: 5) {
                        GatheringBook(animate: isLanding && app.composing && appCount > 0)
                            .onGeometryChange(for: CGPoint.self) { proxy in
                                let r = proxy.frame(in: .named("conversationCanvas"))
                                return CGPoint(x: r.midX, y: r.midY)
                            } action: { point in
                                if isLanding && app.composing && !routing { stream.bookCenter = point }
                            }
                        Text(
                            app.chosen.isEmpty
                                ? app.t("记忆", "Memory")
                                : app.t("已选 \(app.chosen.count) 条", "\(app.chosen.count) selected")
                        )
                        .font(.system(size: 13, weight: .medium))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(app.chosen.isEmpty ? Color.primary.opacity(0.77) : app.accent)
                    .help(app.t("选择记忆或查看最近同步的摘要", "Attach memories or see recent sync summaries"))
            }
            if !routing && scope == .full {
                HomeTeamButtons(chat:app.chatID ?? input.address,show:showTeam)
            }
            Spacer(minLength: 1)
            if !routing {
                Button {
                    showScope = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: scope.symbol)
                        Text(scope.title(app.english))
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 6).frame(height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(app.t("首页问答权限", "Chat access"))
                .accessibilityValue(scope.title(app.english))
                .help(scope.detail(app.english))
                .disabled(busy)
                .popover(isPresented: $showScope, arrowEdge: .bottom) {
                    HomeAccessPicker()
                }
                WorkModelMenu(work: input, en: app.english, compact: true)
                    .disabled(busyHere)
            }
            if busy && !routing && app.pending == app.chatID {
                if ready {
                    Button { submit() } label: {
                        Label(app.t("排队","Queue"),systemImage:"text.append")
                    }.buttonStyle(.borderless)
                }
                Button {
                    app.cancel()
                } label: {
                    Image(systemName: "stop.fill").frame(width: 34, height: 34).background(
                        .primary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain).help(app.t("停止", "Stop"))
            } else {
                VoiceComposerActionButton(ready: ready, routing: routing, busy: busyHere || input.pendingTransfers > 0,
                                          active: app.voice.active, hasDraft: hasDraft, onSend: submit, onToggleVoice: toggleVoice)
            }
        }
    }
    var composer: some View {
        VStack(spacing: 4) {
            if voiceVisible {
                VoiceRibbonBar(voice: app.voice, onRetry: toggleVoice)
                    .padding(.horizontal, 6)
                    .voiceRibbonTransition(reduce: reduce)
            }
            editor
        }
        .animation(reduce ? nil : .spring(duration: 0.42, bounce: 0.12), value: voiceVisible)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !routing && !app.upNext.isEmpty { HomeQueue() }
            tokens
            if let error = input.error {
                HStack {
                    Text(verbatim: error).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button {
                        input.error = nil
                    } label: {
                        Image(systemName: "xmark")
                    }.buttonStyle(.plain)
                }
            }
            WorkEditor(
                work: input, text: $app.draft, focused: $focus, en: app.english, submit: submit, alternate: submit,
                prompt: composerPrompt
            )
            .environment(\.homeEditorParked, app.section != .jarvis).id(input.address).padding(.horizontal, 6).padding(.trailing, isLanding ? 27 : 0).zIndex(6)
            actions
        }.padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 14)
            .overlay(alignment: .topTrailing) {
                if isLanding {
                    ToolGlyph("chevron.down", app.t("收起输入框 · Esc", "Collapse composer · Esc"), action: fold)
                        .foregroundStyle(.secondary).padding(.trailing, 9).padding(.top, 8)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(scheme == .dark ? Color(white: 0.195).opacity(0.94) : Color.white.opacity(0.93))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .allowsHitTesting(false)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(
                    Color.primary.opacity(focus ? 0.19 : 0.095), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(focus ? 0.06 : 0.028), radius: 24, y: 5)
            .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
            .animation(.easeInOut(duration: 0.18), value: focus)
            .padding(.horizontal, 6).padding(.top, 6)
            .onTapGesture { if !isLanding || app.composing || voiceVisible { focus = true } }
    }
    private func handoff() {
        if app.submitToWork() { routing = false }
    }
    func submit() {
        if !routing, busy, app.pending == app.chatID,
            app.draft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "/stop"
        {
            app.draft = ""
            app.cancel()
            return
        }
        guard ready else { return }
        if routing {
            handoff()
            return
        }
        // A typed turn takes over the same log. Voice has no text queue to drain.
        if voiceVisible { app.voice.stop() }
        if busy { app.enqueueHome(); return }
        let raw = app.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let (name, rest) = ChatCommand.parts(raw), input.catalog.contains(where: { $0.id == name && !$0.skill }) {
            app.draft = ""
            if input.presentCommand(name) || app.commandNavigation(name, rest) { return }
            switch name {
            case "timer", "schedule":
                if name=="schedule",input.agent == .antigravity {app.draft=raw;break}
                var job=WorkTimerTarget.draft(rest,for:nil)
                job.homeChat=app.chatID
                schedule=job
                return
            case "goal":
                app.draft=rest.isEmpty ? "/goal ":raw
                if rest.isEmpty {input.requestFocus();return}
            case "new", "clear":
                app.openChat()
                app.composing = true
                return
            case "fork", "side", "btw":
                if name != "fork" && rest.isEmpty {
                    app.draft = "/" + name + " "
                    input.requestFocus()
                    return
                }
                let fork = ChatLog(
                    entries: app.activeChat?.entries ?? [], configuration: app.activeChat?.boundConfiguration)
                if !fork.entries.isEmpty {
                    app.desk.chats.insert(fork, at: 0)
                    app.chatID = fork.id
                }
                if rest.isEmpty {
                    app.composing = true
                    input.requestFocus()
                    return
                }
                app.draft = rest
            case "permissions":
                showScope = true
                return
            case "folder":
                input.chooseFolder(app.t("选择目录", "Choose folder"), editor: $app.draft)
                return
            case "mention":
                app.draft = "@" + rest
                input.requestFocus()
                return
            case "copy":
                app.copyReply(app.activeChat?.entries.last(where: { !$0.user })?.text)
                return
            case "memory":
                picker = ContextRoute(updates: false)
                return
            case "review":
                app.mode = .review
                return
            case "agents", "board":
                showTeam(name == "board")
                return
            case "work":
                app.draft = rest
                if rest.isEmpty && input.files.isEmpty {
                    routing = true
                    input.requestFocus()
                } else {
                    handoff()
                }
                return
            case "stop":
                app.cancel()
                return
            case "plan" where rest.isEmpty:
                app.draft = "/plan "
                input.requestFocus()
                return
            default: app.draft = ChatCommand.task(name, argument: rest, english: app.english) ?? raw
            }
        }
        app.send(records: memory.records)
    }
    @Environment(\.scenePhase) private var transcriptPhase
    @Environment(\.homeTranscripts) private var transcripts
    @ViewBuilder var history: some View {
        let log = app.activeChat
        let transcript = HomeTranscript(chat: app.chatID)
        if let transcripts, let log, log.archivedAt == nil {
            HomeTranscriptHost(chat: log.id, pool: transcripts, app: app, visible: app.section == .jarvis, traits: .init(scheme: scheme, locale: app.locale, phase: transcriptPhase, activity: activity), content: AnyView(
                transcript.environmentObject(app).environmentObject(memory)
                    .environment(\.colorScheme, scheme).environment(\.locale,app.locale)
                    .environment(\.scenePhase,transcriptPhase).environment(\.controlActiveState,activity)
            ))
        } else { transcript }
    }
}

private struct HomeReceiptTail: View {
    @EnvironmentObject private var app: JarvisStore
    let chat: UUID?
    var body: some View {
        let front = app.section == .jarvis && app.mode == .chat && app.chatID == chat && !app.firstRunning
        Color.clear.frame(height:1).replyTail(front ? chat.map { .home($0) } : nil) { [weak store = app] in
            guard let store else { return false }
            return store.chatID == chat && store.section == .jarvis && store.mode == .chat && !store.firstRunning
        }
    }
}

private struct HomeTranscript: View {
    @EnvironmentObject private var app: JarvisStore
    let chat: UUID?
    private var voiceHere: Bool { app.voice.active && app.chatID == chat && app.voice.activeChatID == chat }
    @State private var window = TranscriptWindow()
    @State private var paging=false
    @State private var visibleHeight: CGFloat = 640
    var body: some View {
        let entries = app.desk.chats.first { $0.id == chat }?.entries ?? []
        let projects=WorkHistory.shared.chatProjects
        let waiting = app.pending != nil && app.pending == chat && app.chatID == chat &&
            app.section == .jarvis && app.mode == .chat && !app.firstRunning && !voiceHere
        let showLive = waiting || voiceHere
        let liveFrame = voiceHere ? app.voice.liveChat : (waiting ? app.liveChat : nil)
        let transcript = voiceHere ? app.voice.liveUserTranscript : ""
        let revision = entries.count &* 100000 &+ (showLive ? liveFrame?.version ?? 0 : 0)
            &+ transcript.hashValue
        let offset = window.homeStart(entries, in: chat, viewport:visibleHeight)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if offset > 0 {
                        OlderMessages(offset:offset,en:app.english,autoLoad:paging) {
                            window.show(offset-TranscriptWindow.batch,in:chat)
                            let row=TranscriptFind.Row.message(entries[offset].id)
                            DispatchQueue.main.async {proxy.scrollTo(row,anchor:.top)}
                        }
                    }
                    ForEach(entries[offset...]) { item in
                        ChatEntryView(item: item,quote:{ text in
                            guard app.chatID == chat, app.activeChat?.entries.contains(where:{$0.id == item.id}) == true else { return }
                            let author = item.user ? app.t("我","You") : "Jarvis"
                            app.draft = TranscriptQuote.draft(app.draft,replyingTo:text,by:author,english:app.english)
                            app.composing = true
                            app.chatInput.requestFocus()
                        }).findRow(.message(item.id))
                            .environment(\.chatProjectRoots,item.scope == HomeAccess.full.rawValue ? projects : [])
                    }
                    HomeIncomingMessages(chat:chat)
                    if !transcript.isEmpty {
                        VoiceLiveUserBubble(text: transcript)
                    }
                    if showLive {
                        if let frame = liveFrame {
                            ChatLiveReply(frame: frame, en: app.english, voice: voiceHere).findRow(.live)
                                .environment(\.chatProjectRoots,entries.last?.scope == HomeAccess.full.rawValue ? projects : [])
                            if !voiceHere, let team = app.liveTeam {
                                WorkRunGroup(journal:team,en:app.english,driver:app.guideDriver)
                            }
                        } else if voiceHere, !app.voice.liveAssistantText.isEmpty {
                            StreamText(text: app.voice.liveAssistantText, english: app.english).equatable().findRow(.live)
                        } else if waiting, let since = app.waitingForWork {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(app.t("已派发，正在等待 Work 返回结果…","Dispatched. Waiting for Work to return results…"))
                                Text(since,style:.timer).monospacedDigit()
                            }.foregroundStyle(.secondary)
                        } else if waiting {
                            HStack {
                                Prism(moving: true, engaged: true).frame(width: 28, height: 28)
                                Text(
                                    app.runningTool.map { $0.label(app.english) + "…" } ?? app.t("正在思考…", "Thinking…")
                                )
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    HomeReceiptTail(chat:chat).id("end")
                }.padding(14).environment(\.chatMediaRoot,app.transcriptFolder)
            }.scrollIndicators(.hidden)
                .onScrollGeometryChange(for: CGSize.self) { g in
                    .init(width:g.contentSize.height, height:g.containerSize.height)
                } action: { _, sizes in
                    if sizes.height > 0, abs(visibleHeight - sizes.height) > 24 { visibleHeight = sizes.height }
                    // Fill a taller window even when an estimate for wrapped text overshoots.
                    if offset > 0, sizes.width > 0, sizes.width < sizes.height + 44, !paging, app.chatID == chat {
                        window.show(offset - TranscriptWindow.batch, in: chat)
                    }
                }
                .onScrollPhaseChange { _,phase in
                    paging = phase == .interacting || phase == .decelerating
                    if paging && window.session != chat { window.show(offset,in:chat) }
                }
                .modifier(
                    WorkScrollFollow(
                        proxy: proxy, target: "end",
                        revision: revision, en: app.english,
                        destination: chat.map(ReplyDestination.home),
                        prepareJump: { id in
                            if let index = entries.firstIndex(where:{$0.id == id}), index < offset {
                                window.show(index-2,in:chat)
                            }
                        }))
                .modifier(TranscriptFindPanel(scope:.home(chat),english:app.english,
                    returnFocus:{ if app.chatID == chat { app.chatInput.requestFocus() } }, sources:{
                        var rows = entries.map { TranscriptFind.Source(.message($0.id),$0.text) }
                        if showLive, let frame=liveFrame, !frame.text.isEmpty {
                            rows.append(.init(.live,frame.text))
                        }
                        return rows
                    }))
        }.id(chat)
    }
}

private struct FoldableMessage: View {
    let item: Entry
    let english: Bool
    @Environment(\.findHighlight) private var match
    @State private var expanded = false
    @State private var clipped = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            TranscriptUserText(text: item.text)
                .lineLimit(expanded || match == .message(item.id) ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
            if clipped && match != .message(item.id) {
                Button(expanded ? (english ? "Collapse" : "收起") : (english ? "Expand" : "展开")) {
                    expanded.toggle()
                }.font(.callout).buttonStyle(.link)
            }
        }
        .background {
            GeometryReader { width in
                Text(verbatim: item.text).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                    .frame(width: width.size.width, alignment: .leading)
                    .overlay {
                        GeometryReader { five in
                            Text(verbatim: item.text).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                .frame(width: width.size.width, alignment: .leading)
                                .onGeometryChange(for: Bool.self) { $0.size.height > five.size.height + 0.5 } action: { clipped = $0 }
                        }
                    }
            }.hidden().accessibilityHidden(true)
        }
        .font(.system(size: 15))
    }
}

struct ChatEntryView: View {
    let item: Entry
    var quote: ((String) -> Void)? = nil
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    var body: some View {
        VStack(alignment: item.user ? .trailing : .leading, spacing: 7) {
            if let peer = item.peer {
                Label(peer.provider.title + " · " + peer.title,systemImage:"person.2")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !item.user {
                HStack {
                    Prism().frame(width: 25, height: 25)
                    Text("Jarvis").font(.headline)
                    if let provider = item.provider.flatMap(WorkAgent.init(rawValue:)) {
                        Text(
                            verbatim: provider.title
                                + (item.model?.isEmpty == false ? " · " + (item.model ?? "") : "")
                        ).foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            if item.user {
                if let labels = item.attachments, !labels.isEmpty {
                    Label(labels.joined(separator: "  ·  "), systemImage: "paperclip").lineLimit(2).font(.caption)
                        .foregroundStyle(.secondary)
                }
                FoldableMessage(item: item, english: app.english).id(item.id)
                    .padding(.vertical, 11).padding(.horizontal, 16)
                    .background(.primary.opacity(0.067), in: RoundedRectangle(cornerRadius: 17))
                    .frame(maxWidth: 580, alignment: .trailing)
            } else {
                if let value = item.activity { ChatActivityView(value: value, en: app.english, replyText:item.text).id(value.id) }
                if let team = item.team {
                    WorkRunGroup(journal:team,en:app.english,driver:nil)
                }
                WorkReply(source: item.text, english: app.english).equatable().id(item.id)
                    .environment(\.transcriptQuote,quote)
                    .environment(\.chatMediaRoot,app.transcriptFolder)
                if let folder=app.transcriptFolder, item.text.contains("](") || item.text.contains("`") || item.text.contains("/") {
                    TranscriptFiles(source:item.text,root:folder,english:app.english)
                }
            }
            if let issue = item.failure {
                if let activity = item.activity, !activity.steps.isEmpty {
                    ChatActivityView(value: activity, en: app.english)
                }
                HStack(spacing:10) {
                    Label(issue.message(app.english),systemImage:"exclamationmark.circle")
                        .fixedSize(horizontal:false,vertical:true)
                    Button(app.t("重新编辑", "Edit again")) {
                        app.draft = app.draft.isEmpty ? item.text : app.draft + "\n" + item.text
                        app.composing = true
                        app.chatInput.requestFocus()
                    }
                    if issue == .authorization {
                        Button(app.t("账户", "Account")) { app.chatInput.panel = .usage }
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
            if item.activity == nil, let tools = item.tools, !tools.isEmpty {
                let labels = tools.compactMap(HomeTool.init(rawValue:)).map { $0.label(app.english) }
                Label(labels.joined(separator: " · "), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if item.replaySample == true {
                    Text(app.t("回放验收", "Replay test")).font(.caption).foregroundStyle(.indigo)
                }
                Text(item.time, style: .time).foregroundStyle(.tertiary).font(.caption)
                if item.voice == true {
                    Image(systemName: "waveform").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(app.t("语音消息", "Voice message"))
                }
                if item.interrupted == true {
                    Text(app.t("已打断", "Interrupted")).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.primary.opacity(0.06), in: Capsule())
                }
                if item.contextCount > 0 {
                    Label(String(item.contextCount), systemImage: "square.stack.3d.up").font(.caption)
                        .foregroundStyle(.secondary)
                }
                ToolGlyph("doc.on.doc", app.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.text, forType: .string)
                    app.flash(app.t("已复制", "Copied"))
                }
                if let quote {
                    ToolGlyph("arrowshape.turn.up.left", app.t("引用到草稿","Quote in draft")) { quote(item.text) }
                }
                ToolGlyph("arrow.triangle.branch",app.t("从这里创建分支","Fork from here")) {app.branchChat(at:item.id)}
                ToolGlyph("bookmark", app.t("保存为记忆", "Save to memory")) {
                    if memory.add(title: String(item.text.prefix(46)), body: item.text) {
                        app.flash(app.t("已存入知识记忆", "Saved to Knowledge"))
                    } else {
                        app.flash(app.t("无法保存", "Could not save"))
                    }
                }
                ToolGlyph("checkmark.circle", app.t("创建待办", "Create a to-do")) { app.tasks(item.text, origin: item) }
                ToolGlyph("arrow.up.forward.square", app.t("交给 Work", "Hand off to Work")) { app.handoff(item.text) }
            }
        }.frame(maxWidth: .infinity, alignment: item.user ? .trailing : .leading)
    }
}

struct ContextPicker: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    @Environment(\.dismiss) var dismiss
    @State var search = ""
    @State var picks: [UUID] = []
    @ObservedObject private var hub = ConnectorHub.shared
    let source: String?
    @State private var updates: Bool
    init(source: String? = nil, updates: Bool = false) {
        self.source = source
        _updates = State(initialValue: updates)
    }
    private func append(_ item: ConnectorUpdate) {
        guard item.hasDigest else { return }
        let text = [item.name(app.english), item.moment(app.english), item.summary(app.english)].joined(
            separator: " · ")
        app.composing = true
        app.draft += (app.draft.isEmpty ? "" : "\n") + text
        app.chosen = picks
        dismiss()
    }
    var rows: [MemoryRecord] {
        let filtered = memory.records.filter { !$0.isPrivate }
        if !search.isEmpty {
            return filtered.filter { $0.searchText(app.english).localizedCaseInsensitiveContains(search) }
        }
        let matched = memory.matching(app.draft)
        return matched + filtered.filter { !matched.contains($0) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                BookLeaves(turn: 1)
                Text(app.t("记忆", "Memory")).font(.title2.bold())
                Spacer()
                Picker("", selection: $updates) {
                    Text(app.t("选择记忆", "Attach")).tag(false)
                    Text(app.t("已接入", "Apps") + "  \(hub.homeOrbit.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 226)
            }
            if updates {
                RecentUpdateList(first: source, english: app.english, use: append)
            } else {
                Text(
                    app.t(
                        "可手动附加最多 5 条非私密预览。", "Attach up to five non-private excerpts. ")
                        + (app.chatInput.toolsEnabled ? app.homeAccess : .selected).detail(app.english)
                ).foregroundStyle(.secondary)
                TextField(app.t("搜索记忆", "Search memories"), text: $search).textFieldStyle(.roundedBorder)
                if rows.isEmpty {
                    ContentUnavailableView(
                        app.t("没有可选记忆", "No matching memories"), systemImage: "square.stack.3d.up",
                        description: Text(app.t("在记忆板块添加一条非私密记忆。", "Add a non-private memory in Memory.")))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(rows) { r in
                                Button {
                                    if picks.contains(r.id) {
                                        picks.removeAll { $0 == r.id }
                                    } else if picks.count < 5 {
                                        picks.append(r.id)
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        Image(systemName: picks.contains(r.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(app.accent)
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(r.category.name(app.english)).font(.caption).foregroundStyle(
                                                .secondary)
                                            Text(JarvisStore.context(r)).lineLimit(picks.contains(r.id) ? nil : 3)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer()
                                    }.padding(12).background(
                                        .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            HStack {
                Button(app.t("管理记忆", "Manage memories")) {
                    app.navigate(.page(.memory))
                    dismiss()
                }
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("完成", "Done") + (picks.isEmpty ? "" : " (\(picks.count))")) {
                    app.chosen = picks
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).sheetBounds(width: 540, height: 490).sheetTint(app.accent).onAppear { picks = app.chosen }
    }
}

private struct HomeAccessPicker: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(app.t("首页问答权限", "Chat access")).font(.headline).padding(.leading, 10).padding(.vertical, 6)
            ForEach(HomeAccess.allCases, id: \.self) { mode in
                Button {
                    app.homeAccess = mode
                    app.chatInput.toolsEnabled = true
                    dismiss()
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: mode.symbol).frame(width: 18, height: 19)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mode.title(app.english)).fontWeight(.medium)
                            Text(mode.detail(app.english)).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 1)
                        if mode == (app.chatInput.toolsEnabled ? app.homeAccess : .selected) {
                            Image(systemName: "checkmark")
                        } else {
                            Color.clear.frame(width: 12, height: 12)
                        }
                    }.padding(10)
                        .background(
                            .primary.opacity(
                                mode == (app.chatInput.toolsEnabled ? app.homeAccess : .selected) ? 0.065 : 0),
                            in: .rect(cornerRadius: 12)
                        )
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider().padding(.vertical, 3)
            Text(
                app.t(
                    "检索结果会发给你选择的服务。设置将保留，Work 和后台追踪权限独立。",
                    "Retrieved text goes to the selected provider. This choice persists separately from Work and tracking."
                )
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
        }.padding(12).frame(width: 352)
    }
}

/// Neutral shortcuts, independent of the system control tint.
struct QuietPill: ButtonStyle {
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        Content(label: configuration.label, pressed: configuration.isPressed, compact: compact)
    }
    private struct Content: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduce
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            label.padding(.horizontal, compact ? 11 : 15)
                .frame(height: compact ? 30 : 34)
                .foregroundStyle(Color.primary.opacity(hovering ? 1 : 0.86))
                .opacity(enabled ? 1 : 0.50)
                .background(
                    .primary.opacity(pressed ? 0.12 : hovering ? 0.075 : (scheme == .dark ? 0.025 : 0.009)),
                    in: Capsule()
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(
                        .primary.opacity(hovering ? 0.20 : 0.115))
                )
                .contentShape(Capsule())
                .scaleEffect(pressed && !reduce ? 0.972 : 1)
                .offset(y: hovering && !pressed && !reduce ? -1 : 0)
                .onHover { hovering = $0 }
                .animation(.smooth(duration: 0.18), value: hovering)
                .animation(.smooth(duration: 0.14), value: pressed)
        }
    }
}
