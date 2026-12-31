import AppKit
import SwiftUI

@main struct JarvisDesktop {
    @MainActor static func main() {
        #if JARVIS_SANDBOX
        SandboxRuntime.requireIsolatedHome()
        #endif
        // A child spawned by Codex must not open a second window or start any sync work.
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
                DeskScrollView([.horizontal,.vertical]) {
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
    @StateObject private var session = FinanceSession()
    @StateObject private var services = DesktopServices()
    @StateObject private var demo = DemoSession()
    @Environment(\.scenePhase) private var phase

    private func reveal() {
        #if JARVIS_SANDBOX
        if SandboxRuntime.headless { return }
        #endif
        openWindow(id: "desk")
    }

    private func command(_ action: (JarvisStore) -> Void) {
        guard !(NSApp.keyWindow is DeskPanelWindow), NSApp.keyWindow?.presentedDeskPanel == nil else { return }
        session.openDesktop(reveal: reveal) {
            if let desk = demo.desk(app) { action(desk) }
        }
    }

    var body: some Scene {
        Window("MemoraX Work", id: "desk") {
            FinanceLoginWindow(session: session) {
                DesktopWorkspace(demo: demo)
                    .modifier(DeskWindowBounds())
                    #if JARVIS_SANDBOX
                    .overlay(alignment: .bottomTrailing) {
                        if case .personal = demo.state { SandboxHUDView().environmentObject(app) }
                    }
                    .defaultAppStorage(UserDefaults.standard)
                    #endif
            }
            .environmentObject(app).environmentObject(memories)
            .deskTypography()
            .environment(\.locale, app.locale)
            .preferredColorScheme(app.theme.scheme)
            .onAppear {
                services.start(app: app, memories: memories, session: session, demo: demo, reveal: reveal)
                #if JARVIS_SANDBOX
                if SandboxRuntime.headless { return }
                #endif
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
            }
            .onChange(of: session.state) { old, next in
                guard old == .waiting else { return }
                switch next {
                case .verifying, .signedIn, .failed:
                    reveal()
                    NSApp.activate(ignoringOtherApps: true)
                default: break
                }
            }
            .onChange(of: phase) { _, value in
                if value == .active {
                    session.checkDeadline()
                    if case .personal = demo.state { ConnectorHub.shared.refresh() }
                }
            }
            #if !JARVIS_SANDBOX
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
            #endif
        }
        .defaultSize(width: DeskWindowBounds.preferred.width, height: DeskWindowBounds.preferred.height)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            let app = demo.desk(self.app) ?? self.app
            CommandGroup(replacing: .newItem) {
                Button(app.t("新对话", "New chat")) { command { app in if !app.firstRunning {app.startNewChat()} } }.keyboardShortcut("n")
                Button(app.t("添加待办", "New to-do")) { command { app in if !app.firstRunning {app.tasks()} } }.keyboardShortcut(
                    "t", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button(app.t("设置…", "Settings…")) { command { app in if !app.firstRunning {app.showSettings = true} } }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu(app.t("前往", "Go")) {
                #if JARVIS_SANDBOX
                Button("Sandbox HUD") { command { if !$0.isDemo { SandboxRuntime.shared.hudVisible.toggle() } } }
                    .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                #endif
                Button(app.t("展开输入框", "Expand composer")) {
                    command { $0.composing = true }
                }.keyboardShortcut("l", modifiers: .command)
                    .disabled(app.isDemo || session.state.hasDesktopAccess && (app.section != .jarvis || app.mode != .chat || app.activeChat != nil || app.composing))
                Button(app.t("全局搜索", "Search everywhere")) {
                    if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
                    // The search field lives in a child panel. Only closing the
                    // current search may bypass the desktop's modal guard.
                    guard let app = demo.desk(self.app) else { return }
                    if app.showSearch {
                        app.showSearch = false
                    } else {
                        command { app in if !app.firstRunning { app.showSearch = true } }
                    }
                }.keyboardShortcut(QuickSearch.shortcut)
                Button(app.t("在对话中查找", "Find in conversation")) {
                    command { app in
                        let target = TranscriptFind.Scope.home(app.chatID)
                        NotificationCenter.default.post(name: TranscriptFind.request, object: target)
                    }
                }.keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(app.firstRunning || app.section != .jarvis || app.mode != .chat || app.chatID == nil)
                Button(app.t("显示或隐藏侧边栏", "Toggle sidebar")) { command { $0.collapsed.toggle() } }.keyboardShortcut(
                    "s", modifiers: [.command, .control])
                Button(app.t("编辑侧边栏…", "Edit sidebar…")) { command { $0.editSidebar = true } }
                Divider()
                ForEach(Array(app.sidebar.visible.prefix(9).enumerated()), id: \.offset) { i, s in
                    Button(s.name(app.english)) { command { app in if !app.firstRunning {app.navigate(s)} } }.keyboardShortcut(
                        KeyEquivalent(Character(String(i + 1))))
                }
            }
        }
    }
}

struct DeskBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        DeskPalette.shell(scheme).ignoresSafeArea()
    }
}

// The landing canvas reaches the inside edge of this same panel.
enum DeskInsets {
    static let outer: CGFloat = 8
    static let side: CGFloat = 20
    static let header: CGFloat = 52
    static let chatHeader: CGFloat = 40
    // Reserve the window controls before the toggle when the rail is hidden.
    static let trafficGap: CGFloat = 84
    static let bottom: CGFloat = 14
    static let rail: Double = 220
}

/// Slide a full-width rail off the window. The panel and the toolbar
/// follow the same edge, even when the user reverses a transition midway.
struct DeskSplitLayout: Layout {
    var expansion: CGFloat
    let railWidth: CGFloat
    let headerHeight: CGFloat

    var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let progress = min(1, max(0, expansion))
        let edge = railWidth * progress
        let inset = DeskInsets.outer * progress
        subviews[0].place(at: CGPoint(x: bounds.minX + edge, y: bounds.minY), anchor: .topTrailing,
                          proposal: .init(width: railWidth, height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX + edge, y: bounds.minY + inset), anchor: .topLeading,
                          proposal: .init(width: max(0, bounds.width - edge - inset),
                                          height: max(0, bounds.height - 2 * inset)))

        let toolbar = subviews[2]
        let size = toolbar.sizeThatFits(.unspecified)
        // Right-align the whole group in the rail and clear the traffic lights
        // when collapsed. Both endpoints use the same measured buttons.
        let openX = railWidth - DeskInsets.outer - RailLayout.headingTrailing - size.width
        let openY = RailLayout.headingTop + RailLayout.headingHeight / 2
        let closedX = DeskInsets.side + DeskInsets.trafficGap
        let closedY = headerHeight / 2
        toolbar.place(at: CGPoint(x: bounds.minX + closedX + (openX - closedX) * progress,
                                  y: bounds.minY + closedY + (openY - closedY) * progress),
                      anchor: .leading, proposal: .init(size))

        // Move the title with the toolbar. No separate animated spacer that
        // can fall a frame behind the panel when the direction changes.
        let leading = (DeskInsets.trafficGap + size.width + 12) * (1 - progress)
        subviews[3].place(at: CGPoint(x: bounds.minX + edge + leading, y: bounds.minY + inset),
                          anchor: .topLeading,
                          proposal: .init(width: max(0, bounds.width - edge - leading - inset),
                                          height: headerHeight))
    }
}

struct DeskSurface: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.colorScheme) private var scheme
    @AppStorage("jarvis.sidebar.width") private var railWidth = DeskInsets.rail
    @State private var dragBase:Double?
    @State private var hasBoard = false
    @State private var recentThread: UUID?
    @State private var transcripts = HomeTranscriptPool()
    private func railLimit(_ width:CGFloat)->CGFloat { max(204,min(420,width-661)) }

    var body: some View {
        // Let the window propose the available rectangle. Crossfading pages may
        // otherwise add their ideal heights to the NSHostingView minimum.
        GeometryReader { bounds in
            let collapsed = app.collapsed
            let expansion: CGFloat = collapsed ? 0 : 1
            let currentWidth = min(max(204, railWidth), railLimit(bounds.size.width))
            let panel = DeskSurfaceStyle.outline(radius: DeskSurfaceStyle.windowRadius * expansion)
            let chat = app.section == .jarvis && app.mode == .chat && !app.firstRunning && app.hasConversationContent
            // The memory controls occupy the same row as the shared title.
            // Sidebar motion changes the available width, never the row height.
            let memoryHeader = app.section == .memory && !app.firstRunning && app.focusedTopic == nil
            let headerHeight = chat ? DeskInsets.chatHeader : DeskInsets.header
            ZStack {
                DeskBackground()
                DeskSplitLayout(expansion: expansion, railWidth: currentWidth, headerHeight: headerHeight) {
                    Rail(externalToolbar: true)
                        .disabled(app.firstRunning)
                        .frame(width: currentWidth)
                        .deskMeasure("侧边栏", .region)
                        .deskMeasureVisible(expansion > 0)
                        .overlay(alignment: .trailing) {
                            Color.clear.frame(width: DeskInsets.outer).contentShape(Rectangle())
                                .pointerStyle(.columnResize)
                                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                                    .onChanged { item in
                                        let limit = railLimit(bounds.size.width)
                                        if dragBase == nil { dragBase = min(railWidth, limit) }
                                        railWidth = min(limit, max(204, (dragBase ?? railWidth) + item.translation.width))
                                    }.onEnded { _ in dragBase = nil })
                                .onTapGesture(count: 2) { railWidth = DeskInsets.rail }
                                .accessibilityIdentifier("rail.resize")
                                .help(app.t("拖动调整宽度，双击还原", "Drag to resize. Double-click to reset."))
                        }
                        .allowsHitTesting(!app.firstRunning && !collapsed)
                        .accessibilityHidden(collapsed)
                    VStack(spacing: 0) {
                        Color.clear.frame(height: memoryHeader ? 0 : headerHeight).allowsHitTesting(false).accessibilityHidden(true)
                        // Contain the outgoing and incoming pages in one layout slot during a crossfade.
                        ZStack {
                            let memoryVisible = !app.firstRunning && app.section == .memory
                            // A recent visual board may stay warm only while the user
                            // reads a chat. Never keep it through onboarding or switching
                            // to another section. Shortcuts keep their own layout.
                            let retainBoard = hasBoard && app.section == .jarvis && !app.firstRunning
                                && app.mode == .chat && app.chatID != nil
                                && (app.memoryCategory == .people || app.memoryCategory == .projects)
                            if memoryVisible || retainBoard {
                                MemoryView(active: memoryVisible)
                                    .deskMeasureVisible(memoryVisible)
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
                            if !app.isDemo && (showHome || keepHome) {
                                DreamHomeGate().environment(\.homeTranscripts, transcripts)
                                    .padding(.bottom, app.firstRunning || app.mode == .chat ? DeskInsets.bottom : 0)
                                    .deskMeasureVisible(showHome)
                                    .opacity(showHome ? 1 : 0)
                                    .allowsHitTesting(showHome)
                                    .accessibilityHidden(!showHome)
                            }
                            switch app.firstRunning ? .jarvis : app.section {
                            case .jarvis where app.isDemo && app.mode == .tasks:
                                TodoDesk()
                            case .jarvis where app.isDemo, .connectors where app.isDemo:
                                ContentUnavailableView(
                                    app.t("演示版仅在本机运行", "Demo mode works offline"), deskIcon: "testtube.2",
                                    description: Text(app.t("你可以体验记忆、资料和待办。退出演示版后即可使用对话和连接器。",
                                                            "Explore memories, materials and to-dos. Exit the demo to use chat and connectors.")))
                            case .jarvis, .memory: EmptyView()
                            case .connectors:
                                VStack(spacing: 12) {
                                    if app.firstDream.map({ $0.stage != .authorized }) == true {
                                        DreamPickHeader(onHome: { app.returnToFirstDream() })
                                    }
                                    ConnectorsView().tint(app.accent)
                                        .modifier(MaterialAuthorization(library: app.materials))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, DeskInsets.side)
                        // The split layout supplies each intermediate viewport. Avoid
                        // also animating the rows and hosted AppKit views inside it.
                        .transaction(value: collapsed) { $0.animation = nil }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .background(DeskPalette.content(scheme))
                    .deskMeasure("正文面板", .region)
                    .clipShape(panel)
                    .overlay {
                        panel.strokeBorder(.primary.opacity(0.075), lineWidth: 0.75)
                            .opacity(expansion).allowsHitTesting(false)
                    }
                    RailToolbar().disabled(app.firstRunning).allowsHitTesting(!app.firstRunning)
                    TopBar().disabled(app.firstRunning).allowsHitTesting(!app.firstRunning && !memoryHeader)
                        .frame(height: headerHeight)
                        .deskMeasure(chat ? "对话顶栏" : "顶部栏", .region)
                }
                .animation(reduced ? nil : .smooth(duration: 0.27), value: collapsed)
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
        .tint(app.accent)
        .buttonStyle(QuietPill(compact: true))
        .modifier(TourLayer(app, space:app.tourSpace, ready:app.firstDream != nil))
        .overlay(alignment: .bottomTrailing) { DeskToasts() }
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: app.section)
    }
}

struct RootDesk: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memories: MemoryStore

    var body: some View {
        DeskSurface()
        .overlay(alignment: .top) {
            if app.storageProblem {
                Text(app.t("本地数据读写失败，请检查磁盘权限", "Local storage unavailable. Check file permissions.")).foregroundStyle(
                    .red
                ).padding(6)
            }
        }
        .overlay { if !app.isDemo { AgentQuestionOverlay() } }
        .deskSheet(item:$app.firstPanel) { page in FirstDreamPanel(stage:page) }
        .deskAlert(app.t("MemoraX Work 准备就绪","MemoraX Work is ready"),isPresented:$app.firstReady) {
            DeskAlertButton(app.t("回到首页","Go to Home")) { app.mode = .chat; app.section = .jarvis }
            DeskAlertButton(app.t("查看记忆","View memories")) { app.navigate(.page(.memory)) }
        } message:{Text(app.t("首次整理完成。现在可以查看项目、任务和待办，或直接开始聊天。","Your first Dream is complete. Explore your projects and tasks or start a chat."))}
        .deskSheet(isPresented: $app.editSidebar) { SidebarEditor(layout: app.sidebar) }
        .deskSheet(isPresented: $app.showSettings, fitsOwner: true) {
            if app.isDemo {
                VStack(alignment: .leading, spacing: 16) {
                    SheetHeading(app.t("设置", "Settings"), "gearshape", tone: app.accent)
                    DemoToggle()
                    HStack {
                        Spacer()
                        Button(app.t("完成", "Done")) { app.showSettings = false }.keyboardShortcut(.defaultAction)
                    }
                }.padding(20).frame(width: 440)
            } else {
                PreferencePane()
            }
        }
        .deskSheet(isPresented: $app.showLogin, onDismiss: { Task { await app.loadAccount() } }) {
            WorkLoginView(agent: .codex)
        }
        .deskSheet(isPresented: $app.showSearch, fitsOwner: true, onDismiss: { app.finishSearch() }) { QuickSearch() }
        .deskSheet(item: $app.editTodo) { item in TodoEditor(item: item) }
        .deskPanelHost()
        #if !JARVIS_SANDBOX
        .task { if !app.isDemo { await GitHubIdentity.shared.bootstrap() } }
        #endif
        .onChange(of: app.firstRunning) { _, active in
            if !app.isDemo && !active { DreamNotifications.shared.resumeQueuedNavigation() }
        }
    }
}

struct TopBar: View {
    @EnvironmentObject var app: JarvisStore
    var body: some View {
        ZStack {
            HStack(spacing: 12) {
                if let type = app.focusedTopic {
                    DeskBarButton("chevron.left", app.t("返回全部记忆", "Back to all memories")) {
                        app.navigate(.page(.memory))
                    }
                    HStack(spacing: 8) {
                        type.artwork.frame(width: 28, height: 28)
                        Text(type.name(app.english)).deskFont(.system(size: 18, weight: .semibold))
                            .deskMeasure("栏目标题", .label)
                    }
                } else if app.section == .jarvis && app.mode == .dream {
                    DeskBarButton("chevron.left", app.t("返回记忆总览", "Back to memory overview")) {
                        app.navigate(.page(.memory))
                    }
                    Text(app.t("记忆 · 整理", "Memory · Dreaming")).deskFont(.headline)
                        .deskMeasure("栏目标题", .label)
                } else if app.section == .jarvis && app.mode != .chat {
                    Text(app.mode.name(app.english)).deskFont(.system(size: 18, weight: .semibold))
                        .deskMeasure("栏目标题", .label)
                } else if app.section == .jarvis, let folderID = app.draftFolderID,
                          let folder = app.desk.chatFolders?.first(where: { $0.id == folderID }) {
                    Label { Text(verbatim: folder.name) } icon: { FolderGlyph(name: folder.symbol) }
                        .deskFont(.headline).lineLimit(1)
                        .deskMeasure("文件夹标题", .label)
                } else if app.section != .jarvis {
                    Text(app.showingMaterials ? app.t("资料库", "Materials") : app.section.title(app.english))
                        .deskFont(.system(size: 18, weight: .semibold))
                        .lineLimit(1).accessibilityAddTraits(.isHeader)
                        .deskMeasure("栏目标题", .label)
                }
                Spacer()
                if app.collapsed && app.needsFirstDream && (app.section != .memory || app.focusedTopic != nil) {
                    FirstDreamButton(compact:true)
                }
                if app.section == .jarvis {
                    if app.mode == .tasks {
                        DeskBarButton("plus", app.t("添加待办", "Add to-do"), keys: ["⇧", "⌘", "T"]) {
                            app.tasks()
                        }.tourTarget(.addTodo)
                            #if JARVIS_TODO_WINDOW_TEST
                            .windowTarget("add")
                            #endif
                    }
                }
            }
        }.padding(.horizontal, DeskInsets.side).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RecoveryDesktop: App {
    var body: some Scene {
        Window("MemoraX Work", id: "recovery") {
            ContentUnavailableView(
                JarvisLanguage.text("需要核对本地资料", "Review your local data"), deskIcon: "externaldrive.badge.exclamationmark",
                description: Text(JarvisLanguage.text("上次保存未完成，且本地版本存在冲突。已保留两份资料并停止写入，请先核对本机备份。", "The last save was interrupted. Both versions have been kept. Check your local backup before you make more changes."))
            )
            .frame(width: 460, height: 260)
        }
    }
}
