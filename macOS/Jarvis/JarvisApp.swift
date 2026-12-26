import AppKit
import SwiftUI

@main struct JarvisDesktop {
    @MainActor static func main() {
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

private struct DesktopUI: App {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var app = JarvisStore()
    @StateObject private var memories = MemoryStore()

    var body: some Scene {
        Window("Jarvis", id: "desk") {
            RootDesk()
                .environmentObject(app).environmentObject(memories)
                .environment(\.locale, app.locale)
                .preferredColorScheme(app.theme.scheme)
                .frame(minWidth: 1020, minHeight: 670)
                .onAppear {
                    app.assistantLibrary = memories
                    app.bindTaskSync(memories)
                    app.events = JarvisStore.eventSink(memories)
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
                        // SwiftUI Window (not WindowGroup) reveals the original scene or
                        // recreates it if the last window was closed while Jarvis stayed alive.
                        openWindow(id: "desk")
                    }
                    AppUpdater.shared.start(app: app)
                    #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                        SharedDirectory.shared.resume()
                        WorkRecovery.shared.start(app)
                        DreamClock.shared.bind(app: app, memories: memories)
                    #endif
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1210, height: 780)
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
    private func railLimit(_ width:CGFloat)->CGFloat { max(204,min(420,width-661)) }

    var body: some View {
        // Let the window propose the available rectangle. Crossfading pages may
        // otherwise add their ideal heights to the NSHostingView minimum.
        GeometryReader { bounds in
            ZStack {
                DeskBackground()
                HStack(spacing: 0) {
                    if !app.collapsed {
                        Rail().disabled(app.firstRunning).allowsHitTesting(!app.firstRunning).frame(width: min(max(204,railWidth),railLimit(bounds.size.width))).zIndex(3)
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
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    VStack(spacing: 0) {
                        TopBar().disabled(app.firstRunning).allowsHitTesting(!app.firstRunning).frame(height: 66).zIndex(2)
                        // Contain the outgoing and incoming pages in one layout slot during a crossfade.
                        ZStack {
                            switch app.firstRunning ? .jarvis : app.section {
                            case .jarvis: DreamHomeGate()
                            case .memory: MemoryView()
                            case .connectors:
                                VStack(spacing: 12) {
                                    if app.firstDream.map({ $0.stage != .authorized }) == true {
                                        DreamPickHeader(onHome: { app.returnToFirstDream() })
                                    }
                                    ConnectorsView().tint(app.accent)
                                }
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
        .sheet(isPresented: $app.showSearch) { QuickSearch() }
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
        .task { await GitHubIdentity.shared.bootstrap() }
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
        .task {
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
                while !Task.isCancelled {
                    await Task.detached(priority: .utility) { ConnectorRuntime.upgradeSchedule() }.value
                    if !app.storageProblem {
                        RecordingSync.shared.tick(hub: hub, app: app)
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
        .task {
            WorkHistory.shared.load(app.home)
            WorkHistory.shared.importDispatches(WorkSession.shared.launches, in: app)
            for chat in app.desk.chats where chat.peerGroup != nil && !chat.archived {
                _ = app.collaborationEndpoint(chat.id)
            }
            WorkDiscovery.shared.start()
            hub.refresh()
            // An empty connector picker needs no provider login or quota requests.
            if app.firstDream?.stage != .selecting {
                await app.loadAccount()
            }
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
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

struct ToolGlyph: View {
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
        .buttonStyle(.plain).foregroundStyle(.secondary).onHover { over = $0 }.accessibilityLabel(hint).help(hint)
    }
}

struct TopBar: View {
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
                        .overlay(alignment:.topTrailing) {
                            if mode == .dream && app.homeAccess == .full {
                                DreamUnreadDot().allowsHitTesting(false)
                            }
                        }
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
                    .animation(.snappy(duration: 0.25), value: app.mode)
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
