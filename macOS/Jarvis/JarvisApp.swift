import AppKit
import SwiftUI

@main struct JarvisDesktop {
    @MainActor static func main() {
        #if JARVIS_SANDBOX
        SandboxRuntime.requireIsolatedHome()
        #endif
        // A child spawned by Codex must not open a second window or start any sync work.
        JarvisRuntimeCLI.runIfRequested()
        WorkPeerMCP.runIfRequested()
        ConnectorRuntime.runIfRequested()
        AppUpdater.runIfRequested()
        DreamHarness.runIfRequested()
        MemoryTools.runIfRequested()
        do { try DreamTransaction.recover(home: ConnectorBridge.home.appendingPathComponent("desktop")) } catch {
            RecoveryDesktop.main()
            return
        }
        DreamNotifications.shared.install()
        DesktopUI.main()
    }
}

/// Keep native controls and point sizes on a narrow display. A remote desktop
/// may be narrower than the full two-pane design even with no other windows.
/// The regular layout does not pay for an extra scroll view.
struct DeskWindowBounds: ViewModifier {
    static var available: CGSize {
        #if JARVIS_SANDBOX
        if SandboxRuntime.headless { return CGSize(width: 1210, height: 780) }
        #endif
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        return CGSize(width: max(400,visible.width-24),height:max(360,visible.height-42))
    }
    static var preferred: CGSize {
        let size=available
        return CGSize(width:min(1210,size.width),height:min(780,size.height))
    }
    @ViewBuilder func body(content: Content) -> some View {
        let size=Self.available
        if size.width >= 1020 && size.height >= 670 {
            content.frame(minWidth:1020,minHeight:670)
        } else {
            GeometryReader { proxy in
                ScrollView([.horizontal,.vertical]) {
                    content.frame(width:max(1020,proxy.size.width),height:max(670,proxy.size.height))
                }.scrollBounceBehavior(.basedOnSize)
            }.frame(minWidth:min(1020,size.width),minHeight:min(670,size.height))
        }
    }
}

private struct DesktopUI: App {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var app = JarvisStore()
    @StateObject private var memories = MemoryStore()
    @State private var mobileBound = false

    var body: some Scene {
        Window("Jarvis", id: "desk") {
            RootDesk()
                .environmentObject(app).environmentObject(memories)
                .environment(\.locale, app.locale)
                .preferredColorScheme(app.theme.scheme)
                .modifier(DeskWindowBounds())
                #if JARVIS_SANDBOX
                .overlay(alignment: .bottomTrailing) { SandboxHUDView().environmentObject(app) }
                .defaultAppStorage(UserDefaults.standard)
                #endif
                .onAppear {
                    app.assistantLibrary = memories
                    app.bindTaskSync(memories)
                    HookMemoryObservation.shared.bind(memories)
                    if let week = ReportWeek.history(home: app.home).first { app.offerReport(week, at: Date()) }
                    app.prepareFirstDream()
                    if app.dreamDay == nil, let receipt = DreamShowcase.load(app.home),
                        !UserDefaults.standard.bool(forKey: "jarvis.replay.opened." + DreamHistory.stamp(receipt.day))
                    {
                        app.dreamDay = receipt.day
                        app.mode = .dream
                        UserDefaults.standard.set(
                            true, forKey: "jarvis.replay.opened." + DreamHistory.stamp(receipt.day))
                    }
                    DreamNotifications.shared.attach(app: app) { [openWindow] in
                        #if JARVIS_SANDBOX
                        if SandboxRuntime.headless { return }
                        #endif
                        // SwiftUI Window (not WindowGroup) reveals the original scene or
                        // recreates it if the last window was closed while Jarvis stayed alive.
                        openWindow(id: "desk")
                    }
                    #if JARVIS_SANDBOX
                    SandboxRuntime.shared.attach(app: app, memories: memories)
                    #else
                    AppUpdater.shared.start(app: app)
                    #endif
                    #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                        _ = ConnectorFilterManager.shared
                        #if !JARVIS_SANDBOX
                        RemoteRuntimeClient.shared.restoreOnLaunch()
                        SharedDirectory.shared.resume()
                        WorkRecovery.shared.start(app)
                        DreamClock.shared.bind(app: app, memories: memories)
                        JarvisWatchSync.shared.bind(app: app, memories: memories)
                        // Reopening the desk must not restart active phone sessions.
                        if !mobileBound {
                            MobileGateway.shared.bind(app: app, memories: memories)
                            mobileBound = true
                        }
                        #endif
                    #endif
                    #if JARVIS_SANDBOX
                    if SandboxRuntime.headless { return }
                    #endif
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: DeskWindowBounds.preferred.width, height: DeskWindowBounds.preferred.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(app.t("新对话", "New chat")) { if !app.firstRunning {app.openChat()} }.keyboardShortcut("n")
                Button(app.t("添加待办", "New to-do")) { if !app.firstRunning {app.tasks()} }.keyboardShortcut(
                    "t", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button(app.t("设置…", "Settings…")) { if !app.firstRunning {app.showSettings = true} }.keyboardShortcut(",")
            }
            CommandMenu(app.t("前往", "Go")) {
                #if JARVIS_SANDBOX
                Button("Sandbox HUD") { SandboxRuntime.shared.hudVisible.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                #endif
                Button(app.t("展开输入框", "Expand composer")) {
                    app.composing = true
                }.keyboardShortcut("l", modifiers: .command)
                    .disabled(app.section != .jarvis || app.mode != .chat || app.activeChat != nil || app.composing)
                Button(app.t("搜索", "Search")) { if !app.firstRunning {app.showSearch = true} }.keyboardShortcut("k")
                Button(app.t("显示或隐藏侧边栏", "Toggle sidebar")) { app.collapsed.toggle() }.keyboardShortcut(
                    "s", modifiers: [.command, .control])
                Button(app.t("编辑侧边栏…", "Edit sidebar…")) { app.editSidebar = true }
                Divider()
                ForEach(Array(app.sidebar.visible.enumerated()), id: \.offset) { i, s in
                    Button(s.name(app.english)) { if !app.firstRunning {app.navigate(s)} }.keyboardShortcut(
                        KeyEquivalent(Character(String(i + 1))))
                }
            }
        }
    }
}

struct DeskBackground: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Color(white: dark ? 0.149 : 0.994)
            if !opaque {
                // A neutral working surface. Only the far edges pick up a trace of the selected accent.
                LinearGradient(
                    colors: [Color.white.opacity(dark ? 0.017 : 0.45), .clear], startPoint: .top, endPoint: .bottom)
                RadialGradient(
                    colors: [app.accent.opacity(app.tone == .system ? 0.012 : 0.043), .clear],
                    center: .bottomTrailing, startRadius: 5, endRadius: 510)
            }
        }.ignoresSafeArea().animation(.easeInOut(duration: 0.38), value: app.tone)
    }
}

struct DeskSurface: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) var reduced
    @AppStorage("jarvis.sidebar.width") private var railWidth=230.0
    @State private var dragBase:Double?
    @State private var hasBoard = false
    @State private var recentThread: UUID?
    @State private var transcripts = HomeTranscriptPool()
    private func railLimit(_ width:CGFloat)->CGFloat { max(204,min(420,width-661)) }

    var body: some View {
        // Let the window propose the available rectangle. Crossfading pages may
        // otherwise add their ideal heights to the NSHostingView minimum.
        GeometryReader { bounds in
            ZStack {
                DeskBackground()
                HStack(spacing: 0) {
                    let currentWidth = min(max(204,railWidth),railLimit(bounds.size.width))
                    Rail().disabled(app.firstRunning || app.collapsed)
                            .allowsHitTesting(!app.firstRunning && !app.collapsed)
                            .accessibilityHidden(app.collapsed)
                            .frame(width: currentWidth).zIndex(3)
                            .overlay(alignment:.trailing) {
                                Color.clear.frame(width:8).contentShape(Rectangle())
                                    .onHover { if $0 {NSCursor.resizeLeftRight.push()} else {NSCursor.pop()} }
                                    .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                                        .onChanged { item in
                                            let limit=railLimit(bounds.size.width)
                                            if dragBase == nil {dragBase=min(railWidth,limit)}
                                            railWidth=min(limit,max(204,(dragBase ?? railWidth)+item.translation.width))
                                        }.onEnded { _ in dragBase=nil })
                                    .onTapGesture(count:2){ railWidth=230 }
                                    .accessibilityIdentifier("rail.resize")
                                    .help(app.t("拖动调整宽度，双击还原","Drag to resize. Double-click to reset."))
                            }
                            .allowsHitTesting(!app.firstRunning && !app.collapsed)
                            .frame(width: app.collapsed ? 0 : currentWidth, alignment: .trailing)
                            .opacity(app.collapsed ? 0 : 1)
                    VStack(spacing: 0) {
                        TopBar().disabled(app.firstRunning).allowsHitTesting(!app.firstRunning).frame(height: 66).zIndex(2)
                        // Contain the outgoing and incoming pages in one layout slot during a crossfade.
                        ZStack {
                            let memoryVisible = !app.firstRunning && app.section == .memory
                            // A recent visual board may stay warm only while the user
                            // reads a chat. Never keep it through onboarding, Work,
                            // or switching to another section. Shortcuts keep their own layout.
                            let retainBoard = hasBoard && app.section == .jarvis && !app.firstRunning
                                && app.mode == .chat && app.chatID != nil
                                && (app.memoryCategory == .people || app.memoryCategory == .projects)
                            if memoryVisible || retainBoard {
                                MemoryView(active: memoryVisible)
                                    .opacity(memoryVisible ? 1 : 0)
                                    .allowsHitTesting(memoryVisible)
                                    .accessibilityHidden(!memoryVisible)
                            }
                            // Keep just the last foreground conversation while visiting the
                            // two frequent visual boards. It must not accept commands, focus
                            // or receipt acknowledgements while hidden.
                            let showHome = app.firstRunning || app.section == .jarvis
                            let keepHome = memoryVisible && recentThread != nil && recentThread == app.chatID
                                && app.mode == .chat
                                && (app.memoryCategory == .people || app.memoryCategory == .projects)
                            if showHome || keepHome {
                                DreamHomeGate().environment(\.homeTranscripts, transcripts)
                                    .opacity(showHome ? 1 : 0)
                                    .allowsHitTesting(showHome)
                                    .accessibilityHidden(!showHome)
                            }
                            switch app.firstRunning ? .jarvis : app.section {
                            case .jarvis, .memory: EmptyView()
                            case .connectors:
                                VStack(spacing: 12) {
                                    if app.firstDream.map({ $0.stage != .authorized }) == true {
                                        DreamPickHeader(onHome: { app.returnToFirstDream() })
                                    }
                                    ConnectorsView().tint(app.accent)
                                        .modifier(MaterialAuthorization(library: app.materials))
                                }
                            case .materials: MaterialsView(library: app.materials)
                            case .work: WorkView()
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 28).padding(.bottom, 20)
                    }
                }
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
        .onChange(of: app.section == .memory || (app.section == .jarvis && app.mode == .chat && app.chatID != nil),initial:true) { _, eligible in
            if !eligible { hasBoard = false }
        }
        .onChange(of: app.section == .memory && (app.memoryCategory == .people || app.memoryCategory == .projects),initial:true) { _, show in
            if show { hasBoard = true }
        }
        .onChange(of: app.section == .jarvis && app.mode == .chat && !app.firstRunning ? app.chatID : nil, initial:true) { _, current in
            if let current { recentThread = current }
            else if app.section != .memory { recentThread = nil }
        }
        .onChange(of: app.section) { _, next in
            if next != .memory && next != .jarvis { recentThread = nil }
        }
        .onReceive(app.$desk) { _ in
            // @Published emits in willSet. Only examine committed data.
            DispatchQueue.main.async { transcripts.prune(app) }
        }
        .onChange(of: app.homeAccess) { _,_ in transcripts.clear() }
        .onChange(of: app.chatID) { _,id in if id == nil { transcripts.clear() } }
        .modifier(TourLayer(app, space:app.tourSpace, ready:app.firstDream != nil))
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: app.section)
        .animation(reduced ? nil : .smooth(duration: 0.24), value: app.collapsed)
    }
}

struct RootDesk: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memories: MemoryStore
    @Environment(\.scenePhase) var phase
    @ObservedObject private var hub = ConnectorHub.shared

    var body: some View {
        DeskSurface()
        .overlay(alignment: .bottom) {
            if let msg = app.notify {
                Text(msg).font(.callout.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 10)
                    .glassEffect(.regular).padding(.bottom, 28).transition(.opacity).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if app.storageProblem {
                Text(app.t("本地数据读写失败，请检查磁盘权限", "Local storage unavailable. Check file permissions.")).foregroundStyle(
                    .red
                ).padding(6)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let week = app.weeklyPopup, !app.reportArchive { WeeklyPopup(week: week) }
        }
        .overlay { AgentQuestionOverlay() }
        .sheet(item:$app.firstPanel) { page in FirstDreamPanel(stage:page) }
        .alert(app.t("Jarvis 准备就绪","Jarvis is ready"),isPresented:$app.firstReady) {
            Button(app.t("回到首页","Go to Home")) { app.mode = .chat; app.section = .jarvis }
            Button(app.t("查看记忆","View memories")) { app.navigate(.page(.memory)) }
        } message:{Text(app.t("首次整理完成。现在可以查看项目、任务和待办，或直接开始聊天。","Your first Dream is complete. Explore your projects and tasks or start a chat."))}
        .sheet(isPresented: $app.editSidebar) { SidebarEditor(layout: app.sidebar) }
        .sheet(isPresented: $app.showSettings) { PreferencePane() }
        .sheet(isPresented: $app.showLogin, onDismiss: { Task { await app.loadAccount() } }) {
            WorkLoginView(agent: .codex)
        }
        .sheet(isPresented: $app.showSearch, onDismiss: { app.finishSearch() }) { QuickSearch() }
        .sheet(item: $app.editTodo) { item in TodoEditor(item: item) }
        .confirmationDialog(
            app.t("Work 已有草稿", "Work has an existing draft"),
            isPresented: Binding(get: { app.workApproval != nil }, set: { if !$0 { app.workApproval = nil } }),
            titleVisibility: .visible
        ) {
            Button(app.t("追加到草稿", "Append to draft")) {
                app.workDraft += "\n" + (app.workApproval ?? "")
                app.section = .work
            }
            Button(app.t("替换草稿", "Replace draft"), role: .destructive) {
                app.workDraft = app.workApproval ?? ""
                app.section = .work
            }
            Button(app.t("取消", "Cancel"), role: .cancel) {}
        }
        #if !JARVIS_SANDBOX
        .task { await GitHubIdentity.shared.bootstrap() }
        #endif
        .task {
            let status=SystemPermissionStatus.shared
            await status.refresh()
            if CommandLine.arguments.contains("--verify-installation"),let access=status.snapshot {
                // Optional local installation smoke check. Never requests access or prints account details.
                let report=["notifications":access.notifications,"disk":access.disk == .readable,
                            "calendar":access.calendar,"accessibility":access.accessibility]
                if let data=try? JSONEncoder().encode(report) {FileHandle.standardOutput.write(data+Data([10]))}
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await SystemPermissionStatus.shared.refresh() }
        }
        // In the E2E build only explicit test actions may start work. An idle
        // world must not race the virtual clock, launch SSH or run native sync.
        #if !JARVIS_SANDBOX
        .task {
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                while !Task.isCancelled {
                    await Task.detached(priority: .utility) { ConnectorRuntime.upgradeSchedule() }.value
                    if !app.storageProblem {
                        RecordingSync.shared.tick(hub: hub, app: app)
                        RecordingSync.pulse.tick(hub: hub, app: app)
                        JarvisWatchSync.shared.tick(app: app, memories: memories)
                        await AdditionalRefresh.shared.tick(hub: hub, app: app)
                        DreamSync.shared.tick(app: app, hub: hub)
                    }
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            #endif
        }
        .onChange(of: app.account?.signedIn) { _, ready in
            if ready == true && app.firstDream?.stage == .authorized && app.assistantLibrary != nil {
                DreamRuntime.shared.tick(app: app, memories: memories)
            }
        }
        .onChange(of: app.homeAccess) { _, access in
            if access == .full && app.firstDream?.stage == .authorized && app.assistantLibrary != nil {
                DreamRuntime.shared.tick(app: app, memories: memories)
            }
        }
        .onChange(of: hub.lastRefresh) { _, _ in
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                if app.assistantLibrary != nil {
                    DreamRuntime.shared.tick(app: app, memories: memories)
                    DreamSync.shared.tick(app: app, hub: hub)
                }
            #endif
        }
        .task {
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                while !Task.isCancelled {
                    await app.planner.tick(app)
                    do { try await Task.sleep(for:.seconds(15)) } catch {return}
                }
            #endif
        }
        .task {
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                while !Task.isCancelled {
                    app.planner.tickWork(app)
                    do { try await Task.sleep(for:.seconds(5)) } catch {return}
                }
            #endif
        }
        #endif
        .task {
            WorkHistory.shared.load(app.home)
            #if !JARVIS_SANDBOX
            WorkHistory.shared.importDispatches(WorkSession.shared.launches, in: app)
            for chat in app.desk.chats where chat.peerGroup != nil && !chat.archived {
                _ = app.collaborationEndpoint(chat.id)
            }
            WorkDiscovery.shared.start()
            #endif
            hub.refresh()
            // An empty connector picker needs no provider login or quota requests.
            if app.firstDream?.stage != .selecting {
                await app.loadAccount()
            }
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST && !JARVIS_SANDBOX
                if app.assistantLibrary != nil {
                    DreamRuntime.shared.tick(app: app, memories: memories)
                    DreamSync.shared.tick(app: app, hub: hub)
                }
            #endif
        }
        .onChange(of: app.firstRunning) { _, active in
            if !active { DreamNotifications.shared.resumeQueuedNavigation() }
        }
        .onChange(of: phase) { _, new in if new == .active { hub.refresh() } }
    }
}

private struct GlyphPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduce && configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.70 : 1)
            .animation(reduce ? nil : .snappy(duration:0.16,extraBounce:0.05),value:configuration.isPressed)
    }
}

struct ToolGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let icon: String
    let hint: String
    var action: () -> Void
    @State private var over = false
    init(_ icon: String, _ hint: String, action: @escaping () -> Void) {
        self.icon = icon
        self.hint = hint
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(width: 30, height: 30).background(
                .primary.opacity(over ? 0.07 : 0), in: Circle()
            ).contentShape(Circle())
        }
        .buttonStyle(GlyphPress()).foregroundStyle(over ? .primary : .secondary)
        .animation(reduce ? nil : .easeOut(duration:0.11),value:over)
        .onHover { over = $0 }.accessibilityLabel(hint).help(hint)
    }
}

struct TopBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var settingsHint: String {
        let label = app.t("外观与设置", "Appearance & settings")
        guard let status = permissions.snapshot, permissions.needsReview else { return label }
        return label + " · " + status.summary(app.english)
    }
    @EnvironmentObject var app: JarvisStore
    @Namespace var current
    @ObservedObject private var permissions = SystemPermissionStatus.shared
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            HStack(spacing: 12) {
                if app.collapsed {
                    // The traffic lights keep the first 112 pt of the title bar.
                    ToolGlyph("sidebar.left", app.t("显示侧边栏", "Show sidebar")) { app.collapsed = false }
                        .padding(.leading, 84)
                }
                if app.collapsed && app.needsFirstDream { FirstDreamButton(compact:true) }
                if let type = app.focusedTopic {
                    ToolGlyph("chevron.left", app.t("返回全部记忆", "Back to all memories")) {
                        app.navigate(.page(.memory))
                    }
                    HStack(spacing: 8) {
                        MemoryMotif(type: type).frame(width: 28, height: 28).accessibilityHidden(true)
                        Text(type.name(app.english)).font(.system(size: 18, weight: .semibold))
                    }
                } else if app.section != .jarvis {
                    Text(app.section.title(app.english)).font(.system(size: 18, weight: .semibold))
                }
                Spacer()
                if app.section == .jarvis {
                    if app.mode == .tasks {
                        ToolGlyph("plus", app.t("添加待办", "Add to-do")) { app.tasks() }.tourTarget(.addTodo)
                            #if JARVIS_TODO_WINDOW_TEST
                            .windowTarget("add")
                            #endif
                    } else {
                        Button {
                            app.openChat()
                        } label: {
                            Label(app.t("新对话", "New chat"), systemImage: "square.and.pencil")
                                .font(.system(size: 13, weight: .medium)).fixedSize()
                        }.buttonStyle(QuietPill(compact: true))
                            .accessibilityIdentifier("home.newChat")
                            .help(app.t("新对话  ⌘N", "New chat  ⌘N"))
                    }
                }
                ToolGlyph("gearshape", settingsHint) { app.showSettings = true }
                    .overlay(alignment: .topTrailing) { SettingsPermissionBadge() }
            }
            if app.section == .jarvis {
                HStack(spacing: 2) {
                    ForEach(DeskMode.allCases) { mode in
                        Button {
                            app.mode = mode
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: mode.icon)
                                Text(mode.name(app.english))
                            }
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(mode == app.mode ? .primary : .secondary)
                            .padding(.horizontal, app.english ? 10 : 13).frame(height: 30)
                            .background {
                                if mode == app.mode {
                                    Capsule().fill(
                                        scheme == .dark ? Color.white.opacity(0.13) : Color.white.opacity(0.95)
                                    )
                                    .shadow(color: .black.opacity(0.09), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "mode", in: current)
                                }
                            }.contentShape(Capsule())
                        }.buttonStyle(.plain)
                        .accessibilityLabel(mode.name(app.english))
                        .accessibilityAddTraits(mode == app.mode ? .isSelected : [])
                        .accessibilityRemoveTraits(mode == app.mode ? [] : .isSelected)
                        .tourTarget(.todos, when:mode == .tasks)
                    }
                }.padding(3)
                    .background {
                        if app.mode == .chat && app.activeChat == nil {
                            Capsule().fill(.regularMaterial)
                                .overlay(Capsule().fill(.primary.opacity(0.022)))
                        } else {
                            Capsule().fill(.primary.opacity(scheme == .dark ? 0.05 : 0.045))
                        }
                    }
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.045)))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.23, extraBounce: 0.025), value: app.mode)
            }
        }.padding(.horizontal, 28).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RecoveryDesktop: App {
    var body: some Scene {
        Window("Jarvis", id: "recovery") {
            ContentUnavailableView(
                JarvisLanguage.text("需要核对本地资料", "Review your local data"), systemImage: "externaldrive.badge.exclamationmark",
                description: Text(JarvisLanguage.text("上次保存未完成，且本地版本存在冲突。已保留两份资料并停止写入，请先核对本机备份。", "The last save was interrupted. Both versions have been kept. Check your local backup before you make more changes."))
            )
            .frame(width: 460, height: 260)
        }
    }
}
