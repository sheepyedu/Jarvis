import SwiftUI

struct DeskHome: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        ZStack {
            switch app.firstRunning ? .chat : app.mode {
            case .chat: Conversation()
            case .tasks: TodoDesk()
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

enum ComposerGeometry {
    static let columnWidth: CGFloat = 760
    static let columnMargin = DeskInsets.side + 12
    static let horizontalInset: CGFloat = 6
    static let topInset: CGFloat = 6
    static let contentInset: CGFloat = 10
    static let radius: CGFloat = 19
    static let promptHeight: CGFloat = 46
    static let voiceInset = (promptHeight - DeskCapsuleStyle.minHeight) / 2
    // Extend the viewport past the curved shoulder, independent of draft height.
    static let overlap = topInset + radius
}

/// Native hit targets keep the gutters clickable beside both WKWebView and NSTextView.
/// Leave the entire composer, including blank space between controls, to its own gestures.
private struct ComposerGutters: NSViewRepresentable {
    private final class Surface: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard window?.firstResponder is WorkTextView else { return nil }
            let margin = max(ComposerGeometry.columnMargin, (bounds.width - ComposerGeometry.columnWidth) / 2)
            let edge = margin + ComposerGeometry.horizontalInset
            let x = convert(point, from: superview).x
            return x < edge || x > bounds.width - edge ? super.hitTest(point) : nil
        }

        override func mouseDown(with event: NSEvent) {
            if let window, window.firstResponder is WorkTextView { window.makeFirstResponder(nil) }
        }
    }

    func makeNSView(context: Context) -> NSView { Surface() }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct Conversation: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) var reduce
    private struct ContextRoute: Identifiable {
        let id = UUID()
        let updates: Bool
    }
    @State private var picker: ContextRoute?
    @State private var schedule:TodoSchedule?
    @State private var nearPrompt = false
    @State private var showScope = false
    @Environment(\.controlActiveState) private var activity
    @State private var focus = false
    var input: HomeComposer { app.chatInput }
    var scope: HomeAccess { app.effectiveHomeAccess }
    private var isLanding: Bool { !app.hasConversationContent || app.firstRunning }
    var attached: [MemoryRecord] {
        app.chatAttachments(in: memory.records)
    }
    private var composerPrompt: String {
        if busy {
            return app.t("回车排队，纯文本可在支持时引导当前轮…","Return to queue. Steer with text when available…")
        }
        if app.chosen.count == 1, let row = attached.first {
            if row.category == .projects {
                return app.t("想让 MemoraX Work 为这个项目做什么？", "What should MemoraX Work do for this project?")
            }
            if row.category == .tasks {
                return app.t("想让 MemoraX Work 如何处理这项任务？", "How should MemoraX Work help with this task?")
            }
        }
        return app.t("问问 MemoraX Work", "Ask MemoraX Work")
    }
    var busy: Bool { app.pending != nil && !voiceHere }
    private var hasDraft: Bool {
        !app.composer.references.isEmpty || !input.files.isEmpty
            || !app.composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var voiceVisible: Bool {
        (app.voice.activeChatID == nil || app.voice.activeChatID == app.chatID)
            && (app.voice.active || app.voice.phase != .idle)
    }
    private var voiceHere: Bool { app.voice.active && app.voice.activeChatID == app.chatID }
    private func toggleVoice() {
        if isLanding && !app.composing { begin() }
        app.voice.toggle(app: app, memory: memory)
    }
    var ready: Bool {
        input.pendingTransfers == 0 && hasDraft && (!busy || app.canQueue)
    }
    var body: some View {
        Group {
            if isLanding {
                landing
                    .padding(.top, -DeskInsets.header).padding(.bottom, -DeskInsets.bottom)
                    .transition(.opacity)
            } else {
                VStack(spacing: -ComposerGeometry.overlap) {
                    history
                        .simultaneousGesture(TapGesture().onEnded { resignComposerFocus() })
                    VStack(spacing: 0) {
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
                            },edit:{schedule=$0})
                            .padding(.bottom, 6)
                            .background(DeskPalette.content(scheme))
                        }
                        composer.tourTarget(.chat).zIndex(5)
                        Text(
                            app.t("最多带入 8 条近期消息。", "Up to 8 recent messages. ") + scope.detail(app.english)
                        )
                        .deskFont(.caption).foregroundStyle(.secondary)
                        .deskMeasure("对话范围提示", .label)
                        .padding(.top, 9)
                    }
                    .conversationColumn()
                    .background {
                        // The overlap and its scrollbar belong to the transcript.
                        ComposerGutters()
                            .padding(.top, ComposerGeometry.overlap)
                            .accessibilityHidden(true)
                    }
                    .zIndex(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            }
        }
        .deskSheet(item:$schedule) {job in ScheduleEditor(planner:app.planner,job:job)}
        // The drop zone defines the hit shape. Include the gutters and the
        // entire scrollbar before compensating for the panel's side padding.
        .chatDrop(input)
        .padding(.horizontal, -DeskInsets.side)
        .chatDialogs(input, editor: $app.composer.text)
        .onChange(of: input.files) { _, files in if !files.isEmpty && isLanding { app.composing = true } }
        .animation(reduce ? nil : .easeOut(duration: 0.22), value: isLanding)
        .deskSheet(
            item: $picker,
            onDismiss: {
                if app.composing || !isLanding { focus = true }
            }
        ) { route in ContextPicker(updates: route.updates) }
        .onChange(of: app.composer.isEmpty) { _, empty in
            if !empty {
                if isLanding { app.composing = true }
                focus = true
            }
        }
    }

    private func begin() {
        app.composing = true
        nearPrompt = false
    }

    @discardableResult
    private func resignComposerFocus() -> Bool {
        // AppKit owns the insertion point and any marked text. Let it finish
        // editing before changing the border or removing the landing editor.
        if let window = NSApp.keyWindow, window.firstResponder is WorkTextView,
            !window.makeFirstResponder(nil) { return false }
        focus = false
        return true
    }

    private func fold() {
        guard resignComposerFocus() else { return }
        if voiceVisible { app.voice.stop() }
        app.composing = false
        nearPrompt = false
    }

    private var landing: some View {
        GeometryReader { bounds in
            let wide = max(0, min(715, bounds.size.width - 92))
            let narrow = min(328, max(284, bounds.size.width * 0.39), max(0, bounds.size.width - 32))
            let editorWidth = max(0, wide - ComposerGeometry.horizontalInset * 2)
            let expanded = app.composing || voiceVisible
            let hoverScale: CGFloat = !expanded && nearPrompt && !reduce ? 1.026 : 1
            ZStack {
                if app.firstRunning {
                    FirstDreamStatus()
                } else {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { if expanded { fold() } }
                        .accessibilityHidden(true)
                    ZStack {
                        if expanded {
                            editor
                                .frame(width: editorWidth)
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
                                .transition(landingControls(compact: false))
                        } else {
                            idlePrompt.frame(width: narrow)
                                .background(ChatLandingKeys(app: app))
                                .transition(landingControls(compact: true))
                        }
                    }
                    // Only the shell spans the full change in width. Keep each
                    // set of controls centered at its own natural layout size.
                    .clipShape(composerShape(compact: !expanded))
                    .background { composerSurface(compact: !expanded) }
                    .scaleEffect(hoverScale)
                    .tourTarget(.chat)
                    // The shell alone defines the center. Anchor the adjacent rows to its
                    // edges without adding them to the size of the centered view.
                    .overlay(alignment: .top) {
                        VStack(spacing: 0) {
                            if voiceVisible || !expanded {
                                VStack(spacing: 6) {
                                    welcome
                                    if voiceVisible {
                                        Text(voiceSubtitle)
                                            .deskFont(.system(size: 15, weight: .medium, design: .rounded))
                                            .foregroundStyle(.secondary)
                                            .contentTransition(reduce ? .identity : .opacity)
                                    }
                                }
                                .padding(.bottom, 24).allowsHitTesting(false)
                                .transition(reduce ? .identity : .asymmetric(
                                    insertion: .opacity.animation(.easeOut(duration: 0.17).delay(0.22)),
                                    removal: .opacity))
                            }
                            if voiceVisible {
                                ribbon.padding(.bottom, ComposerGeometry.topInset + 4)
                            }
                        }
                        .frame(width: wide)
                        .fixedSize(horizontal: false, vertical: true)
                        .alignmentGuide(.top) { $0[.bottom] }
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 0) {
                            if expanded && !voiceVisible {
                                suggestions.padding(.top, 18)
                                    .transition(landingFade(after: 0.28, offset: -6))
                            }
                        }
                        .fixedSize()
                        .alignmentGuide(.bottom) { $0[.top] }
                    }
                    .animation(reduce ? nil : .timingCurve(0.38, 0, 0.20, 1, duration: 0.40), value: expanded)
                    .animation(reduce ? nil : .smooth(duration: 0.20), value: voiceVisible)
                }
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
            .clipped()
        }
    }

    private func landingControls(compact: Bool) -> AnyTransition {
        guard !reduce else { return .identity }
        let arrival = AnyTransition.scale(scale: compact ? 1.035 : 0.94, anchor: .center).combined(with: .opacity)
        let departure = AnyTransition.scale(scale: compact ? 1.065 : 0.88, anchor: .center).combined(with: .opacity)
        return .asymmetric(
            insertion: arrival.animation(.easeOut(duration: 0.16).delay(compact ? 0.22 : 0.25)),
            removal: departure.animation(.easeOut(duration: compact ? 0.15 : 0.13)))
    }

    private func landingFade(after delay: Double, offset: CGFloat = 0) -> AnyTransition {
        guard !reduce else { return .identity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: offset)).animation(.easeOut(duration: 0.19).delay(delay)),
            removal: .opacity.combined(with: .offset(y: offset)).animation(.easeOut(duration: 0.13)))
    }

    private var voiceSubtitle: String {
        switch app.voice.phase {
        case .idle, .connecting: return app.t("准备开始语音对话", "Getting ready for voice chat")
        case .listening:
            return app.voice.muted ? app.t("麦克风已静音", "Microphone muted")
                : app.t("MemoraX Work 正在聆听", "MemoraX Work is listening")
        case .thinking: return app.t("MemoraX Work 正在思考", "MemoraX Work is thinking")
        case .speaking: return app.t("MemoraX Work 正在回答", "MemoraX Work is speaking")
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
                .deskFont(.system(size: 34, weight: .medium, design: .rounded))
                .tracking(app.english ? -0.92 : 1.35)
                .foregroundStyle(.primary)
                .lineLimit(1).minimumScaleFactor(0.68)
                .deskMeasure("首页问候语", .label)
                .frame(maxWidth: 410)
        }.allowsHitTesting(false)
    }

    private var idlePrompt: some View {
        let hint = app.t("问问 MemoraX Work…", "Ask MemoraX Work…")
        let label = app.composer.isEmpty ? hint : app.composer.summary(english: app.english)
        return HStack(spacing: 10) {
            Button(action: begin) {
                HStack(spacing: 8) {
                    Text(verbatim: label)
                        .modifier(ChatTypography(input: true))
                        .foregroundStyle(.primary.opacity(app.composer.isEmpty ? 0.68 : 0.94))
                        .lineLimit(1).truncationMode(.tail)
                        .minimumScaleFactor(app.composer.isEmpty ? 0.88 : 1)
                        .deskMeasure("输入框提示", .label)
                    DeskKeycaps(keys: ["⌘", "L"], style: .shortcut)
                        .deskMeasure("快捷键", .label)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 17).frame(height: ComposerGeometry.promptHeight).contentShape(Rectangle())
            }
            .buttonStyle(.plain).deskHandCursor()
            .accessibilityLabel(app.t("展开输入框", "Expand composer"))
            .keyboardShortcut(app.section != .jarvis || app.activeChat == nil ? nil : KeyboardShortcut("l", modifiers: .command))
            .accessibilityValue(label)
            VoiceIdleQuickPill(onToggleVoice: toggleVoice)
                .deskMeasure("语音输入", .control)
                .disabled(busy).padding(.trailing, ComposerGeometry.voiceInset)
        }
        .contentShape(Capsule())
        .deskMeasure("首页输入框", .control)
        .onHover { inside in
            withAnimation(reduce ? nil : .smooth(duration: 0.23)) { nearPrompt = inside }
        }
    }

    private var suggestions: some View {
        HStack(spacing: 10) {
            quick(DeskMode.tasks.icon, app.t("添加待办", "Add a to-do")) { app.tasks(app.draft) }
        }
    }
    private func quick(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(deskIcon: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                Text(label).deskFont(.system(size: 13, weight: .medium))
            }
        }.buttonStyle(QuietPill())
    }

    var actions: some View {
        HStack(spacing: 9) {
            DeskMenu(circle: true) {
                DeskMenuAction(app.t("添加文件或图片…", "Add files or images…"), deskIcon: "paperclip") {
                    input.chooseFiles(false)
                }
                DeskMenuAction(app.t("添加文件夹…", "Add folder…"), deskIcon: "folder") { input.chooseFiles(true) }
                DeskMenuSeparator()
                DeskMenuAction(app.t("选择记忆", "Attach memories"), deskIcon: SectionID.memory.icon) {
                    picker = ContextRoute(updates: false)
                }
                DeskMenuAction(app.t("已接入的来源", "Connected sources"), deskIcon: "square.grid.2x2") {
                    picker = ContextRoute(updates: true)
                }
                DeskMenuAction(app.t("转为待办", "Create a to-do"), deskIcon: DeskMode.tasks.icon) { app.tasks(app.draft) }
            } label: {
                Image(deskIcon: "plus").font(.system(size: 16, weight: .medium))
            }
            .fixedSize()
            .accessibilityLabel(app.t("更多操作", "More actions"))
            .deskMeasure("添加附件", .control)
            .deskTooltip(app.t("更多操作", "More actions"))
            Spacer(minLength: 1)
            Button {
                showScope = true
            } label: {
                ChatAccessLabel(scope: scope, en: app.english)
            }
            .buttonStyle(DeskCapsuleStyle(subdued: true, selected: showScope))
            .deskMeasure("访问权限", .control)
            .accessibilityLabel(app.t("首页问答权限", "Chat access"))
            .accessibilityValue(scope.title(app.english))
            .help(scope.detail(app.english))
            .disabled(app.hasPendingChats)
            .deskPopover(isPresented: $showScope, arrowEdge: .bottom) {
                HomeAccessPicker()
            }
            WorkModelMenu(work: input, en: app.english, compact: true)
                .deskMeasure("模型选择", .control)
                .disabled(busy)
            if busy, let chat = app.pending {
                if ready {
                    Button { submit() } label: {
                        Label(app.t("排队","Queue"),deskIcon:"text.append")
                            .padding(.horizontal, 6).frame(height: DeskCapsuleStyle.minHeight)
                    }.buttonStyle(DeskActionStyle())
                }
                Button {
                    app.cancel(chat: chat)
                } label: {
                    Image(deskIcon: "stop.fill")
                }
                .buttonStyle(DeskCircleStyle(fill: .primary.opacity(0.12))).deskTooltip(app.t("停止", "Stop"))
                .deskMeasure("停止生成", .control)
            } else {
                VoiceComposerActionButton(ready: ready, routing: false, busy: input.pendingTransfers > 0,
                                          active: app.voice.active, hasDraft: hasDraft, onSend: submit, onToggleVoice: toggleVoice)
                    .deskMeasure(ready ? "发送" : "语音", .control)
            }
        }
    }
    private var ribbon: some View {
        VoiceRibbonBar(voice: app.voice, onRetry: toggleVoice)
            .padding(.horizontal, 6)
            .voiceRibbonTransition(reduce: reduce)
    }

    private func composerShape(compact: Bool) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: compact ? ComposerGeometry.promptHeight / 2 : ComposerGeometry.radius,
                         style: compact ? .circular : .continuous)
    }

    private func composerSurface(compact: Bool) -> some View {
        let shape = composerShape(compact: compact)
        let border = compact ? (nearPrompt ? 0.32 : 0.13) : (focus ? 0.24 : 0.12)
        return shape.fill(scheme == .dark ? DeskPalette.card : Color.white)
            .overlay {
                // Resigning first responder and folding occur in the same transaction.
                // Keep the short focus fade off the shell's position, radius and size.
                shape.strokeBorder(Color.primary)
                    .animation(reduce ? nil : .easeOut(duration: 0.15)) { $0.opacity(border) }
            }
            .allowsHitTesting(false)
    }

    var composer: some View {
        VStack(spacing: 4) {
            if voiceVisible { ribbon }
            editor
                .background { composerSurface(compact: false) }
                .padding(.horizontal, ComposerGeometry.horizontalInset).padding(.top, ComposerGeometry.topInset)
        }
        .animation(reduce ? nil : .spring(duration: 0.42, bounce: 0.12), value: voiceVisible)
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: ComposerGeometry.radius, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            if !app.upNext.isEmpty { HomeQueue() }
            if let error = input.error {
                HStack {
                    Text(verbatim: error).deskFont(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button {
                        input.error = nil
                    } label: {
                        Image(deskIcon: "xmark").frame(width: 24, height: 24)
                    }.buttonStyle(DeskActionStyle(subdued: true))
                        .accessibilityLabel(app.t("关闭", "Close"))
                }
            }
            WorkEditor(
                work: input, text: $app.composer.text, focused: $focus, en: app.english, submit: submit, alternate: submit,
                prompt: composerPrompt, references: $app.composer.references, memoryIDs: app.chosen
            )
            .modifier(ChatTypography(input: true))
            .deskMeasure("文字输入区", .region)
            .environment(\.homeEditorParked, app.section != .jarvis).id(input.address)
            .padding(.trailing, isLanding ? 27 : 0).zIndex(6)
            actions
        }.padding(ComposerGeometry.contentInset)
            .overlay(alignment: .topTrailing) {
                if isLanding {
                    ToolGlyph("chevron.down", app.t("收起输入框", "Collapse composer"), keys: ["Esc"], action: fold)
                        .foregroundStyle(.secondary).padding([.top, .trailing], ComposerGeometry.contentInset)
                }
            }
            .contentShape(shape)
            .onTapGesture { if !isLanding || app.composing || voiceVisible { focus = true } }
            .deskMeasure("对话输入框", .region)
    }
    func submit() {
        let raw = app.commandText
        if busy, raw.lowercased() == "/stop" {
            app.composer.text = ""
            app.cancel()
            return
        }
        guard !app.rejectRetiredCommand(), ready else { return }
        // A typed turn takes over the same log. Voice has no text queue to drain.
        if voiceVisible { app.voice.stop() }
        // Consume local commands before queuing. As with files, keep the
        // reference cards attached until a message actually goes out.
        if let (name, rest) = ChatCommand.parts(raw), input.catalog.contains(where: { $0.id == name && !$0.skill }) {
            app.composer.text = ""
            if input.presentCommand(name) || app.commandNavigation(name, rest) { return }
            switch name {
            case "timer", "schedule":
                if name=="schedule",input.agent == .antigravity {app.composer.text=raw;break}
                var job=TodoSchedule.draft(rest)
                job.homeChat=app.chatID
                schedule=job
                return
            case "goal":
                app.composer.text=rest.isEmpty ? "/goal ":raw
                if rest.isEmpty {input.requestFocus();return}
            case "new", "clear":
                app.openChat(restoring: false)
                app.composing = true
                return
            case "fork", "side", "btw":
                if busy && !rest.isEmpty {
                    app.composer.text = raw
                    input.error = app.t("请等当前任务结束后再发送分支消息。", "Wait for this turn to finish before sending to a branch.")
                    return
                }
                if name != "fork" && rest.isEmpty {
                    app.composer.text = "/" + name + " "
                    input.requestFocus()
                    return
                }
                var copied = app.activeChat?.entries ?? []
                for i in copied.indices {
                    copied[i].id = UUID()
                    copied[i].agentReceipts = nil
                }
                let fork = ChatLog(
                    entries: copied, configuration: app.activeChat?.boundConfiguration)
                if !fork.entries.isEmpty {
                    app.desk.chats.insert(fork, at: 0)
                    app.chatID = fork.id
                }
                if rest.isEmpty {
                    app.composing = true
                    input.requestFocus()
                    return
                }
                app.composer.text = rest
            case "permissions":
                showScope = true
                return
            case "folder":
                input.chooseFolder(app.t("选择目录", "Choose folder"), editor: $app.composer.text)
                return
            case "mention":
                app.composer.text = "@" + rest
                input.requestFocus()
                return
            case "copy":
                app.copyReply(app.activeChat?.entries.last(where: { !$0.user })?.text)
                return
            case "memory":
                picker = ContextRoute(updates: false)
                return
            case "stop":
                app.cancel()
                return
            case "plan" where rest.isEmpty:
                app.composer.text = "/plan "
                input.requestFocus()
                return
            default: app.composer.text = ChatCommand.task(name, argument: rest, english: app.english) ?? raw
            }
        }
        if busy { app.enqueueHome(); return }
        app.send(records: memory.records)
    }
    @Environment(\.scenePhase) private var transcriptPhase
    @Environment(\.deskDimming) private var dimming
    @Environment(\.homeTranscripts) private var transcripts
    @State private var readerFailed = false
    @ViewBuilder var history: some View {
        if readerFailed {
            nativeHistory
        } else {
            ReaderHistory(hub: app.agentHub, failed: $readerFailed)
                .modifier(TranscriptFindPanel(scope: .home(app.chatID), english: app.english,
                    returnFocus: { app.chatInput.requestFocus() }, sources: {
                        var sources = (app.activeChat?.entries ?? []).map { TranscriptFind.Source(.message($0.id), $0.text) }
                        let pending = voiceHere ? app.voice.liveChat : (busy ? app.liveChat : nil)
                        if let frame = pending, !frame.text.isEmpty { sources.append(.init(.live, frame.text)) }
                        return sources
                    }))
        }
    }

    // Keep a readable transcript if the web content process fails to recover.
    @ViewBuilder private var nativeHistory: some View {
        let log = app.activeChat
        let transcript = HomeTranscript(chat: app.chatID)
        if let transcripts, let log, log.archivedAt == nil {
            HomeTranscriptHost(chat: log.id, pool: transcripts, app: app, visible: app.section == .jarvis, traits: .init(scheme: scheme, locale: app.locale, phase: transcriptPhase, activity: activity), content: AnyView(
                transcript.deskMeasurementLayer(embedded: true)
                    .progressViewStyle(DeskProgressStyle())
                    .environmentObject(app).environmentObject(memory)
                    .environment(\.deskDimming, dimming)
                    .environment(\.colorScheme, scheme).environment(\.locale,app.locale)
                    .environment(\.scenePhase,transcriptPhase).environment(\.controlActiveState,activity)
            ))
        } else { transcript.id(app.chatID) }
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

private extension View {
    // Center both the transcript and the draft on one grid. The scroll view
    // itself spans the panel, including the empty space on either side.
    func conversationColumn() -> some View {
        frame(maxWidth: ComposerGeometry.columnWidth)
            .padding(.horizontal, ComposerGeometry.columnMargin).frame(maxWidth: .infinity)
    }
}

struct TranscriptLoading: View {
    let english: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var delayed = false

    var body: some View {
        DeskPalette.content(scheme)
            .overlay {
                if delayed {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(english ? "Loading conversation" : "正在加载对话")
                }
            }
            .task {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                delayed = true
            }
    }
}

private struct HomeActiveAgentSection: View {
    @EnvironmentObject private var app: JarvisStore
    let chat: UUID
    @ObservedObject var hub: AgentHub
    let onInspect: (AgentLaunch) -> Void

    var body: some View {
        let runs = app.activeDisplayAgentRuns(for: chat)
        let waiting = app.isWaitingForAgentSynthesis(chat: chat)
        if !runs.isEmpty || waiting {
            AgentRunGroup(runs: runs, hub: hub, en: app.english, waiting: waiting, onInspect: onInspect)
        }
    }
}

private struct HomeTranscript: View {
    @EnvironmentObject private var app: JarvisStore
    let chat: UUID?
    private var voiceHere: Bool { app.voice.active && app.chatID == chat && app.voice.activeChatID == chat }
    @State private var inspectingAgent: AgentLaunch?
    @State private var window = TranscriptWindow()
    @State private var paging=false
    @State private var visibleHeight: CGFloat = 640
    @State private var formatting = false
    @State private var shortfall: CGFloat?
    @State private var opened = false
    var body: some View {
        let entries = app.desk.chats.first { $0.id == chat }?.entries ?? []
        let projects = [app.transcriptFolder].compactMap { $0 }
        let waiting = chat != nil && app.pending == chat &&
            app.section == .jarvis && app.mode == .chat && !app.firstRunning && !voiceHere
        let showLive = waiting || voiceHere
        let liveFrame = voiceHere ? app.voice.liveChat : (waiting ? app.liveChat : nil)
        let transcript = voiceHere ? app.voice.liveUserTranscript : ""
        let revision = entries.count &* 100000 &+ (showLive ? liveFrame?.version ?? 0 : 0)
            &+ transcript.hashValue
        let offset = window.homeStart(entries, in: chat, viewport:visibleHeight)
        let current = app.chatID == chat && app.section == .jarvis
        let fill = current && !paging && !formatting ? shortfall : nil
        return ScrollViewReader { proxy in
            DeskScrollView {
                // TranscriptWindow already pages the history. Measure the loaded
                // rows together so a long answer does not change the scroll
                // range merely by entering or leaving the viewport.
                VStack(alignment: .leading, spacing: 22) {
                    if offset > 0 {
                        OlderMessages(offset:offset,en:app.english,autoLoad:paging) {
                            window.show(offset-TranscriptWindow.batch,in:chat)
                            let row=TranscriptFind.Row.message(entries[offset].id)
                            DispatchQueue.main.async {proxy.scrollTo(row,anchor:.top)}
                        }
                    }
                    ForEach(entries[offset...]) { item in
                        ChatEntryView(item: item, isLatest: item.id == entries.last?.id, quote: { snippet in
                            guard app.chatID == chat, app.activeChat?.entries.contains(where:{$0.id == item.id}) == true else { return }
                            app.quoteCode(snippet.code, language: snippet.language)
                        }, inspectAgent: { inspectingAgent = $0 }).findRow(.message(item.id))
                            .environment(\.chatProjectRoots,item.scope == HomeAccess.full.rawValue ? projects : [])
                    }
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
                        } else if waiting {
                            HStack {
                                ProgressView().controlSize(.small).accessibilityHidden(true)
                                Text(
                                    app.runningTool.map { $0.label(app.english) + "…" } ?? app.t("正在思考…", "Thinking…")
                                )
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let chat {
                        HomeActiveAgentSection(chat: chat, hub: app.agentHub) { inspectingAgent = $0 }
                    }
                    // The receipt becomes visible only once the reply clears the editor.
                    HomeReceiptTail(chat: chat).padding(.top, ComposerGeometry.overlap).id("end")
                }.padding(14).modifier(ChatTypography()).environment(\.chatMediaRoot,app.transcriptFolder)
                    .environment(\.measureTranscriptBlocks, true)
                    .environment(\.centersTranscriptLoading, !opened && !paging)
                    .conversationColumn()
            }
                .onPreferenceChange(TranscriptFormattingKey.self) { formatting = $0 }
                .onScrollGeometryChange(for: CGSize.self) { g in
                    .init(width:g.contentSize.height, height:g.containerSize.height)
                } action: { _, sizes in
                    guard sizes.width > 0, sizes.height > 0 else { return }
                    if abs(visibleHeight - sizes.height) > 24 { visibleHeight = sizes.height }
                    let missing = max(0, sizes.height + 44 - sizes.width)
                    if shortfall != missing { shortfall = missing }
                }
                // An async Markdown placeholder is not the final height of a reply.
                // Wait for both geometry and formatting, then fill only the visible
                // deficit. Repeat on actual height changes without needing a wheel event.
                .task(id: fill) {
                    guard let fill else { return }
                    await Task.yield()
                    guard !Task.isCancelled, !formatting, !paging, app.chatID == chat,
                          app.section == .jarvis, shortfall == fill else { return }
                    if fill > 0, offset > 0 {
                        let count = min(TranscriptWindow.batch, max(1, Int(ceil(fill / 100))))
                        window.show(offset - count, in: chat)
                    } else {
                        opened = true
                    }
                }
                .onScrollPhaseChange { _,phase in
                    paging = phase == .interacting || phase == .decelerating
                    if paging { opened = true }
                    if paging && window.session != chat { window.show(offset,in:chat) }
                }
                // Keep the jump button above the draft even in a narrow window.
                .padding(.bottom, -ComposerGeometry.overlap)
                .modifier(
                    WorkScrollFollow(
                        proxy: proxy, target: "end",
                        revision: revision, en: app.english,
                        destination: chat.map(ReplyDestination.home),
                        onSeek: {
                            opened = true
                            paging = true
                            if window.session != chat { window.show(offset, in: chat) }
                        },
                        prepareJump: { id in
                            opened = true
                            if let index = entries.firstIndex(where:{$0.id == id}), index < offset {
                                window.show(index-2,in:chat)
                            }
                        }))
                .padding(.bottom, ComposerGeometry.overlap)
                .overlay {
                    if !opened && current && formatting {
                        TranscriptLoading(english: app.english).allowsHitTesting(false)
                    }
                }
                .modifier(TranscriptFindPanel(scope:.home(chat),english:app.english,
                    returnFocus:{ if app.chatID == chat { app.chatInput.requestFocus() } }, sources:{
                        var rows = entries.map { TranscriptFind.Source(.message($0.id),$0.text) }
                        if showLive, let frame=liveFrame, !frame.text.isEmpty {
                            rows.append(.init(.live,frame.text))
                        }
                        return rows
                    }))
        }.id(chat)
        .deskSheet(item: $inspectingAgent) { run in
            AgentRunDetailPanel(run: run, hub: app.agentHub, en: app.english)
        }
    }
}

private struct FoldableMessage: View {
    let item: Entry
    let english: Bool
    @Environment(\.chatFontSize) private var chatSize
    @Environment(\.findHighlight) private var match
    @State private var expanded = false
    @State private var clipped = false

    var body: some View {
        // Use the same paragraph boundaries as the streaming reply, retaining
        // single line breaks and measuring the exact text shown when folded.
        let paragraphs = item.user ? [item.text[...]] :
            item.text.split(separator: #/\R(?:[ \t]*\R)+/#, omittingEmptySubsequences: false)
        let displayed = paragraphs.count > 1 ? paragraphs.joined(separator: "\n") : item.text
        VStack(alignment: item.user ? .trailing : .leading, spacing: 5) {
            Group {
                if item.user { TranscriptUserText(text: item.text) }
                else if paragraphs.count > 1 {
                    RichReply(blocks: paragraphs.enumerated().map { index, text in
                        WorkMarkdown.Block(id: index, nest: .init(), content: .prose(AttributedString(text), level: 0))
                    }, english: english, points: chatSize ?? CGFloat(ChatTypography.defaultSize))
                } else { TranscriptPlainText(text: item.text) }
            }
                .lineLimit(expanded || match == .message(item.id) ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
                .deskMeasure("消息正文", .label)
            if clipped && match != .message(item.id) {
                Button(expanded ? (english ? "Collapse" : "收起") : (english ? "Expand" : "展开")) {
                    expanded.toggle()
                }.deskFont(.callout).buttonStyle(.link)
            }
        }
        .background {
            GeometryReader { width in
                Text(verbatim: displayed).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                    .frame(width: width.size.width, alignment: .leading)
                    .overlay {
                        GeometryReader { five in
                            Text(verbatim: displayed).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                .frame(width: width.size.width, alignment: .leading)
                                .onGeometryChange(for: Bool.self) { $0.size.height > five.size.height + 0.5 } action: { clipped = $0 }
                        }
                    }
            }
            .deskFont(.system(size: chatSize ?? CGFloat(ChatTypography.defaultSize)))
            .transcriptLeading(chatSize)
            .hidden().allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

extension Entry {
    // Live responses use a separate renderer. Preserve rich text and historical task cards.
    var foldableReply: Bool {
        guard !user, team == nil, goal == nil, failure == nil,
              agentReceipts?.isEmpty != false, scheduleReceipts?.isEmpty != false else { return false }
        return text.range(of: #"(?m)^\s*(?:[#>]|[-+*]\s|\d+[.)]\s|---)|^\t|^ {4}|[\x60*|_~\[\]<>]|://|www\."#, options: .regularExpression) == nil
    }
}

// Both transcript renderers pass only an entry and a slot. The local
// bookmark is the sole authority for opening an already-sent file.
struct SentAttachmentPreview: Identifiable {
    let id: URL
    let file: TranscriptFile

    @MainActor init?(_ item: Entry, index: Int, app: JarvisStore) {
        guard item.user else { return nil }
        guard let attachment = item.attachment(at: index), let url = attachment.url else {
            app.flash(app.t("找不到此附件的原件，请重新添加附件。", "Original unavailable. Please attach the file again."))
            return nil
        }
        let file = TranscriptFile(path: attachment.name, location: "", attachment: attachment)
        guard file.previewable else {
            app.flash(app.t("暂不支持预览此格式。", "This file format cannot be previewed."))
            return nil
        }
        guard let original = file.regular(in: url.deletingLastPathComponent()),
              FileManager.default.isReadableFile(atPath: original.path) else {
            app.flash(app.t("无法读取附件，请检查文件位置和读取权限。", "Check the file location and read permissions."))
            return nil
        }
        self.id = original
        self.file = file
    }
}

extension View {
    func sentAttachmentPreview(_ preview: Binding<SentAttachmentPreview?>, english: Bool) -> some View {
        deskSheet(item: preview, fitsOwner: true) { original in
            ChatFilePreview(file: original.file, root: original.id.deletingLastPathComponent(), en: english,
                            materialName: original.file.path, dismiss: { preview.wrappedValue = nil })
                .id(original.id).sheetBounds(width: 980, height: 720)
        }
    }
}

private struct SentAttachments: View {
    let item: Entry
    let labels: [String]
    @EnvironmentObject private var app: JarvisStore
    @State private var preview: SentAttachmentPreview?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ForEach(labels.indices, id: \.self) { index in
                Button { preview = SentAttachmentPreview(item, index: index, app: app) } label: {
                    HStack(spacing: 5) {
                        Image(deskIcon: "paperclip")
                            #if JARVIS_TODO_WINDOW_TEST
                            .windowTarget("clip-\(item.id)-\(index)")
                            #endif
                        Text(verbatim: labels[index]).lineLimit(2).truncationMode(.middle)
                            #if JARVIS_TODO_WINDOW_TEST
                            .windowTarget("name-\(item.id)-\(index)")
                            #endif
                    }.padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(DeskTextLinkStyle()).deskFont(.caption)
                .help(app.t("预览附件", "Preview attachment") + " · " + labels[index])
            }
        }
        .sentAttachmentPreview($preview, english: app.english)
    }
}

struct ChatEntryView: View {
    let item: Entry
    var isLatest = true
    var quote: ((WorkMarkdown.Snippet) -> Void)? = nil
    var inspectAgent: ((AgentLaunch) -> Void)? = nil
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hovered = false
    private enum Action { case copy, memory, task }
    @FocusState private var focusedAction: Action?

    private var showActions: Bool { isLatest || hovered || focusedAction != nil || voiceOver }

    private var author: String {
        if item.user { return app.t("我", "You") }
        guard let provider = item.provider.flatMap(WorkAgent.init(rawValue:)) else { return "MemoraX Work" }
        return ["MemoraX Work", provider.title, item.model ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        VStack(alignment: item.user ? .trailing : .leading, spacing: 7) {
            if item.user {
                if let labels = item.attachments, !labels.isEmpty {
                    SentAttachments(item: item, labels: labels)
                }
                FoldableMessage(item: item, english: app.english).id(item.id)
                    .padding(.vertical, 11).padding(.horizontal, 16)
                    .background(.primary.opacity(0.067), in: RoundedRectangle(cornerRadius: 17))
                    .deskMeasure("用户气泡", .region)
            } else {
                if let value = item.activity { ChatActivityView(value: value, en: app.english, replyText:item.text).id(value.id) }
                if let team = item.team {
                    WorkRunGroup(journal:team,en:app.english,driver:nil)
                }
                if let ids = item.agentReceipts, !ids.isEmpty {
                    let runs = app.agentHub.runs(ids: ids)
                    if !runs.isEmpty {
                        AgentRunGroup(runs: runs, hub: app.agentHub, en: app.english, waiting: false) { run in
                            inspectAgent?(run)
                        }
                    }
                }
                if item.foldableReply {
                    FoldableMessage(item: item, english: app.english).id(item.id)
                } else {
                    WorkReply(source: item.text, english: app.english).equatable().id(item.id)
                        .environment(\.transcriptQuote,quote)
                        .environment(\.chatMediaRoot,app.transcriptFolder)
                }
                if let folder=app.transcriptFolder, item.text.contains("](") || item.text.contains("`") || item.text.contains("/") {
                    TranscriptFiles(source:item.text,root:folder,english:app.english)
                }
            }
            if let issue = item.failure {
                if let activity = item.activity, !activity.steps.isEmpty {
                    ChatActivityView(value: activity, en: app.english)
                }
                HStack(spacing:10) {
                    Label(issue.message(app.english),deskIcon:"exclamationmark.circle")
                        .fixedSize(horizontal:false,vertical:true)
                    Button(app.t("重新编辑", "Edit again")) {
                        app.editAgain(item.text)
                    }
                    if issue == .authorization {
                        Button(app.t("账户", "Account")) { app.chatInput.panel = .usage }
                    }
                }.deskFont(.callout).foregroundStyle(.secondary)
            }
            if item.activity == nil, let tools = item.tools, !tools.isEmpty {
                let labels = tools.compactMap(HomeTool.init(rawValue:)).map { $0.label(app.english) }
                Label(labels.joined(separator: " · "), deskIcon: "checkmark.circle")
                    .deskFont(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                if item.replaySample == true {
                    Text(app.t("回放验收", "Replay test")).deskFont(.caption).foregroundStyle(.indigo)
                }
                Text(item.time, style: .time).foregroundStyle(.tertiary).deskFont(.caption)
                if item.voice == true {
                    Image(deskIcon: "waveform").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(app.t("语音消息", "Voice message"))
                }
                if item.interrupted == true {
                    Text(app.t("已打断", "Interrupted")).deskFont(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.primary.opacity(0.06), in: Capsule())
                }
                if item.contextCount > 0 {
                    Label(String(item.contextCount), deskIcon: SectionID.memory.icon).deskFont(.caption)
                        .foregroundStyle(.secondary)
                }
                ToolGlyph("doc.on.doc", app.t("复制", "Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.text, forType: .string)
                    app.flash(app.t("已复制", "Copied"), kind: .success)
                }
                .focused($focusedAction, equals: .copy)
                ToolGlyph("bookmark", app.t("保存为记忆", "Save to memory")) {
                    if memory.add(title: String(item.text.prefix(46)), body: item.text) {
                        app.flash(app.t("已存入知识记忆", "Saved to Knowledge"), kind: .success, destination: .page(.topic(.knowledge)))
                    } else {
                        app.flash(app.t("无法保存", "Could not save"), kind: .warning)
                    }
                }
                .focused($focusedAction, equals: .memory)
                ToolGlyph(DeskMode.tasks.icon, app.t("创建待办", "Create a to-do")) { app.tasks(item.text, origin: item) }
                    .focused($focusedAction, equals: .task)
            }
            .deskMeasure("消息操作栏", .region)
            .allowsHitTesting(showActions)
            .opacity(showActions ? 1 : 0)
        }
        // Include the footer and the gap above it in the same hover region.
        .frame(maxWidth: item.user ? nil : .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .frame(maxWidth: item.user ? 580 : .infinity, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain).accessibilityLabel(Text(verbatim: author))
    }
}

struct ContextPicker: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    @Environment(\.deskDismiss) var dismiss
    @State var search = ""
    @State var picks: [UUID] = []
    @ObservedObject private var hub = ConnectorHub.shared
    @State private var updates: Bool
    init(updates: Bool = false) {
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
                Image(deskIcon: SectionID.memory.icon).font(.title3).foregroundStyle(.secondary)
                Text(app.t("记忆", "Memory")).deskFont(.title2.bold())
                Spacer()
                DeskPageTabs(app.t("记忆来源", "Memory source"), selection: $updates, [
                    .init(false, app.t("选择记忆", "Attach")),
                    .init(true, app.t("已接入", "Apps") + "  \(hub.homeOrbit.count)")
                ])
            }
            if updates {
                RecentUpdateList(first: nil, english: app.english, use: append)
            } else {
                Text(
                    app.t(
                        "可手动附加最多 5 条非私密预览。", "Attach up to five non-private excerpts. ")
                        + (app.chatInput.toolsEnabled ? app.homeAccess : .selected).detail(app.english)
                ).foregroundStyle(.secondary)
                TextField(app.t("搜索记忆", "Search memories"), text: $search).textFieldStyle(.desk)
                    .deskSearchRegion()
                if rows.isEmpty {
                    ContentUnavailableView(
                        app.t("没有可选记忆", "No matching memories"), deskIcon: SectionID.memory.icon,
                        description: Text(app.t("在记忆板块添加一条非私密记忆。", "Add a non-private memory in Memory.")))
                } else {
                    DeskScrollView {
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
                                        Image(deskIcon: picks.contains(r.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(app.accent)
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(r.category.name(app.english)).deskFont(.caption).foregroundStyle(
                                                .secondary)
                                            Text(JarvisStore.context(r)).lineLimit(picks.contains(r.id) ? nil : 3)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer()
                                    }.padding(12).background(
                                        .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain).deskHandCursor()
                            }
                        }
                    }.deskSheetScroll()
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
        }
        .padding(DeskSurfaceStyle.titledInsets(rowHeight: PageTabStyle.height))
        .sheetBounds(width: 540, height: 680)
        .onAppear { picks = app.chosen }
    }
}

struct ChatAccessLabel: View {
    let scope: HomeAccess
    let en: Bool

    var body: some View {
        HStack(spacing: DeskCapsuleStyle.spacing) {
            Image(deskIcon: scope.symbol)
            Text(scope.title(en)).lineLimit(1)
            Image(deskIcon: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .deskFont(.system(size: 12.5, weight: .medium))
    }
}

private struct HomeAccessPicker: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(app.t("首页问答权限", "Chat access")).deskFont(.headline).padding(.leading, 10).padding(.vertical, 6)
            ForEach(HomeAccess.allCases, id: \.self) { mode in
                Button {
                    app.homeAccess = mode
                    app.chatInput.toolsEnabled = true
                    dismiss()
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(deskIcon: mode.symbol).frame(width: 18, height: 19)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mode.title(app.english)).fontWeight(.medium)
                            Text(mode.detail(app.english)).deskFont(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 1)
                        if mode == (app.chatInput.toolsEnabled ? app.homeAccess : .selected) {
                            Image(deskIcon: "checkmark")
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
                }.buttonStyle(.plain).deskHandCursor()
            }
            Divider().padding(.vertical, 3)
            Text(
                app.t(
                    "检索结果会发给你选择的服务。此设置不影响后台追踪权限。",
                    "Retrieved text goes to the selected provider. This setting is independent of background tracking."
                )
            )
            .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
        }.padding(12).frame(width: 352)
    }
}
