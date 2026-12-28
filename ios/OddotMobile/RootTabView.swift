import OddotMobileCore
import SwiftUI

struct RootTabView: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var inherited
    @State private var keyboard = false
    @State private var memoryRoot = UUID()

    var body: some View {
        @Bindable var app = app
        ZStack {
            Color.paper.ignoresSafeArea()
            if let stage = app.onboarding {
                OnboardingFlowView(stage: stage)
            } else {
                navigation
                    // Retain each tab's scroll position while this Mac is selected.
                    .id(app.mac?.id ?? (app.demo ? "demo" : "unpaired"))
            }
        }
        .overlay(alignment: .top) { ToastView() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboard = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboard = false
        }
        .sheet(item: $app.panel) { item in
            Group {
                switch item {
                case .history: ChatHistory()
                case .voice: MobileVoiceSheet()
                case .work: WorkDetail()
                case .launch: WorkLaunchSheet()
                case .guides: MobileGuidesView()
                case .lessons: TourLibrary()
                case .conflict: SyncConflictSheet()
                case .held: HeldActionSheet()
                case .diagnostics: DiagnosticsView()
                case .people: PeopleView()
                case .pairing:
                    VStack(spacing: 0) {
                        SheetHeader(app.t("连接 Mac", "Connect Mac")).disabled(app.pairingBusy)
                        PairingView()
                    }
                case .connection: RelayConfiguration()
                case .hosts: MacChooser()
                }
            }
            .overlay(alignment: .top) { ToastView(inPanel: true) }
            .oddotSheet()
        }
        .alert(
            app.pushPreview?.title ?? app.t("奇异点", "Oddot"),
            isPresented: Binding(
                get: { app.pushPreview != nil && scene == .active }, set: { if !$0 { app.pushPreview = nil } })
        ) {
            Button(app.t("查看", "View")) { if let path = app.pushPreview?.route { app.navigate(path) } }
            Button(app.t("关闭", "Close"), role: .cancel) {}
        } message: {
            Text(app.pushPreview?.body ?? "")
        }
        .environment(\.colorScheme, app.appearance.scheme ?? inherited)
        .preferredColorScheme(app.appearance.scheme)
    }

    private var activeTab: Binding<AppTab> {
        Binding(get: { app.tab }, set: { destination in
            if destination == app.tab {
                guard destination == .memory, app.panel == nil else { return }
                // Recreate only the memory navigation subtree. A normal tab switch
                // keeps its category, search, pushed details and scroll position.
                if app.tour != nil { app.finishLesson() }
                memoryRoot = UUID()
                return
            }
            // Native tab selection is a user visit. Deep links update app.tab directly.
            if app.tour != nil { app.finishLesson() }
            app.visit(destination)
        })
    }

    @ViewBuilder private var navigation: some View {
        let tabs = TabView(selection: activeTab) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Tab(tab.name(app.english), systemImage: tab.icon, value: tab) {
                    page(tab)
                }
                .accessibilityIdentifier("tab." + tab.rawValue)
            }
        }
        if #available(iOS 26.0, *) {
            tabs.tabBarMinimizeBehavior(app.tour == nil ? .onScrollDown : .never)
        } else {
            tabs
        }
    }

    private func page(_ tab: AppTab) -> some View {
        VStack(spacing: 0) {
            CalmConnectionBanner()
            Group {
                switch tab {
                case .oddot: HomeDeskView()
                case .work: MobileWorkView()
                case .memory: MobileMemoryView().id(memoryRoot)
                case .settings: MobileSettingsView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color.paper.ignoresSafeArea())
        .accessibilityHidden(app.tour != nil)
        // Read anchors inside the selected tab's hosting controller, before the
        // native bar applies its own bottom safe area or keyboard transition.
        .overlayPreferenceValue(TourTarget.self) { targets in
            if app.tab == tab, let step = app.tour, app.panel == nil {
                FirstUseTourOverlay(step: step, targets: targets)
            }
        }
        .toolbarVisibility(keyboard && app.panel == nil ? .hidden : .automatic, for: .tabBar)
    }
}

private struct ToastView: View {
    @Environment(MobileAppStore.self) private var app
    var inPanel = false
    var body: some View {
        if let text = app.message, inPanel == (app.panel != nil) {
            Text(text).font(.subheadline.weight(.medium)).padding().glass(17).padding(.horizontal, 18)
                .padding(.top, 8).onTapGesture { app.message = nil }
        }
    }
}

struct CalmConnectionBanner: View {
    @Environment(MobileAppStore.self) private var app
    @ViewBuilder var body: some View {
        if !app.conflicts.isEmpty {
            banner(
                "arrow.triangle.branch",
                app.t("有 \(app.conflicts.count) 项同步冲突待确认", "Review \(app.conflicts.count) sync conflicts"), .blue,
                .conflict)
        } else if !app.held.isEmpty {
            banner(
                "pause.circle", app.t("\(app.held.count) 项操作等待确认", "\(app.held.count) actions on hold"), .orange, .held)
        } else if app.queue.showingPreview {
            let status = app.online ? app.t("同步中", "Syncing") : app.t("等待连接", "Waiting for Mac")
            banner("clock.arrow.circlepath",
                   app.t("上次同步的预览 · ", "Last synced preview · ") + status,
                   .secondary, .diagnostics)
        } else if app.degraded {
            if app.online {
                // CalmStatusReveal holds the banner briefly to avoid layout jumps.
                banner("checkmark.circle", app.t("已重新连接 Mac", "Reconnected to Mac"), .teal, .diagnostics)
            } else if app.offline || app.state == .disconnected || app.state == .revoked {
                banner("wifi.slash", app.t("Mac 离线 · 查看待同步内容", "Mac offline · View outbox"), .red, .diagnostics)
            } else {
                banner(
                    "antenna.radiowaves.left.and.right.slash",
                    app.t(
                        app.queue.pending.isEmpty ? "正在重新连接 Mac" : "弱网重连中 · \(app.queue.pending.count) 项待同步",
                        app.queue.pending.isEmpty ? "Reconnecting to Mac" : "Reconnecting · \(app.queue.pending.count) queued"
                    ), .orange, .diagnostics)
            }
        } else if app.online, let failure = app.lastFailure {
            banner("arrow.clockwise", failure, .orange, .diagnostics)
        }
    }
    private func banner(_ icon: String, _ text: String, _ color: Color, _ panel: Panel) -> some View {
        Button {
            app.panel = panel
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(color)
                Text(text).font(.subheadline.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 15).frame(minHeight: 44).background(color.opacity(0.12), in: .rect(cornerRadius: 15))
        }.buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 4)
            .accessibilityLabel(text).accessibilityIdentifier("banner." + panel.rawValue)
    }
}
