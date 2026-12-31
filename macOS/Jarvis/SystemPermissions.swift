import ApplicationServices
import EventKit
import SwiftUI

/// A snapshot of macOS access, independent of Dream's onboarding and the
/// user's in-app notification preference. Never persist a successful check.
struct SystemPermissionSnapshot: Equatable {
    enum Item: CaseIterable {
        case notifications, disk, calendar, accessibility
        func title(_ en: Bool) -> String {
            switch self {
            case .notifications: en ? "Notifications" : "通知"
            case .disk: en ? "Full Disk Access" : "完全磁盘访问权限"
            case .calendar: en ? "Calendars" : "日历"
            case .accessibility: en ? "Accessibility" : "辅助功能"
            }
        }
    }
    let notifications: Bool
    let disk: DiskProbe
    let calendar: Bool
    let accessibility: Bool

    var pending: [Item] {
        Item.allCases.filter {
            switch $0 {
            case .notifications: !notifications
            case .disk: disk != .readable
            case .calendar: !calendar
            case .accessibility: !accessibility
            }
        }
    }
    func summary(_ en: Bool) -> String {
        let count = pending.count
        return en ? (count == 1 ? "1 permission to review" : "\(count) permissions to review") : "\(count) 项权限待检查"
    }
}

@MainActor final class SystemPermissionStatus: ObservableObject {
    typealias Probe = @MainActor () async -> SystemPermissionSnapshot
    #if JARVIS_MEMORY_TEST
    static var shared = SystemPermissionStatus()
    #else
    static let shared = SystemPermissionStatus()
    #endif
    @Published private(set) var snapshot: SystemPermissionSnapshot?
    @Published private(set) var checked: Date?
    @Published private(set) var checking = false
    private let probe: Probe?
    private var revision = 0

    init(probe: Probe? = nil) {
        self.probe = probe
    }

    var needsReview: Bool { snapshot?.pending.isEmpty == false }
    var complete: Bool { snapshot?.pending.isEmpty == true }

    func refresh() async {
        #if JARVIS_SANDBOX
        if SandboxRuntime.enabled {
            await DreamNotifications.shared.refresh()
            snapshot = SandboxRuntime.shared.permissionSnapshot()
            checked = SandboxRuntime.shared.now()
            return
        }
        #endif
        // A system alert may return while an earlier status request is still in flight.
        revision += 1
        let request = revision
        checking = true
        defer { if revision == request { checking = false } }
        let current: SystemPermissionSnapshot
        if let probe {
            current = await probe()
        } else {
            #if JARVIS_MEMORY_TEST || JARVIS_PREVIEW || JARVIS_ASSISTANT_FIXTURE
                return
            #else
                let alerts = DreamNotifications.shared
                await alerts.refresh()
                guard request == revision else { return }
                current = .init(notifications: alerts.access == .allowed, disk: DiskProbe.check(),
                                calendar: EKEventStore.authorizationStatus(for: .event) == .fullAccess,
                                accessibility: AXIsProcessTrusted())
            #endif
        }
        guard request == revision else { return }
        if current != snapshot { snapshot = current }
        checked = Date()
    }
}

struct SettingsPermissionRow: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var status = SystemPermissionStatus.shared
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 10) {
                Image(deskIcon: status.needsReview ? "exclamationmark.shield.fill" :
                      (status.complete ? "checkmark.shield" : "shield"))
                    .deskFont(.title3).foregroundStyle(status.needsReview ? Color.orange : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.t("系统权限", "System permissions")).deskFont(.headline)
                    if let state = status.snapshot, status.needsReview {
                        Text(state.pending.map { $0.title(app.english) }.joined(separator: " · "))
                            .deskFont(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                if let state = status.snapshot {
                    Text(status.needsReview
                         ? app.t("\(state.pending.count) 项待检查", "\(state.pending.count) to review")
                         : app.t("已全部开启", "All allowed"))
                        .deskFont(.callout.weight(.medium)).fixedSize()
                        .foregroundStyle(status.needsReview ? Color.orange : Color.secondary)
                } else {
                    Text(app.t("检查权限", "Check permissions")).foregroundStyle(.secondary)
                }
                Image(deskIcon: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(status.needsReview ? Color.orange.opacity(0.10) : Color.secondary.opacity(0.06),
                        in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
        .accessibilityIdentifier("settings.permissions")
        .deskSheet(isPresented: $showing) {
            SystemPermissionsSheet(status: status)
        }
        .task { await status.refresh() }
    }
}

struct SystemPermissionsSheet: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @ObservedObject var status = SystemPermissionStatus.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SheetHeading(app.t("系统权限", "System permissions"), "lock.shield", tone: app.accent)
                Spacer()
                DeskPanelClose(app.t("关闭", "Close"), shortcut: .defaultAction) { dismiss() }
            }
            PermissionChecklist(status: status, scrollGutters: DeskSurfaceStyle.contentInset + 2)
                .padding(2).frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 562, height: 546)
    }
}

struct SettingsPermissionBadge: View {
    @ObservedObject var status = SystemPermissionStatus.shared
    var body: some View {
        if status.needsReview {
            Image(deskIcon: "exclamationmark.circle.fill").font(.system(size: 12, weight: .bold))
                .symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}


/// Shared by the onboarding sheet and General settings. This view never
/// changes the first Dream state, selected connectors or notification opt-out.
struct PermissionChecklist: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject var status = SystemPermissionStatus.shared
    @ObservedObject private var notices = DreamNotifications.shared
    var applicationURL = Bundle.main.bundleURL
    var scrollGutters: CGFloat = 0
    @State private var prompted = false
    private var disk: DiskProbe { status.snapshot?.disk ?? .unknown }
    private var trusted: Bool { status.snapshot?.accessibility == true }
    private func t(_ a: String, _ b: String) -> String { app.t(a, b) }
    private func refresh() async { await status.refresh() }
    private func system(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
    private func permission(
        _ symbol: String, _ title: String, _ info: String, _ button: String,
        emphasize phrases:[String] = [], _ action: @escaping () -> Void
    ) -> some View {
        var explanation = AttributedString(info)
        for phrase in phrases {
            if let range = explanation.range(of:phrase) {
                explanation[range].font = .callout.bold()
            }
        }
        return HStack(spacing: 13) {
            Image(deskIcon: symbol).foregroundStyle(app.accent).font(.title3).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).deskFont(.body.bold()).fixedSize(horizontal:false,vertical:true)
                Text(explanation).deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            #if JARVIS_SANDBOX
            // The HUD lives behind this modal. Bind the virtual permission here too.
            let key = ["bell": "notifications", "externaldrive": "disk"][symbol] ?? symbol
            SandboxPermissionToggle(key: key, title: title)
            #else
            Button(button, action: action).buttonStyle(QuietPill(compact: true)).fixedSize()
            #endif
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            title
            ViewThatFits(in:.vertical) {
                rows.fixedSize(horizontal:false,vertical:true)
                DeskScrollView { rows.padding(.trailing,6) }
                    .deskSheetScroll(inset: scrollGutters)
                    .scrollBounceBehavior(.basedOnSize)
            }.frame(maxHeight:435)
            VStack(alignment:.leading, spacing:3) {
                Text(t("如果系统要求退出，请重新打开 MemoraX Work。你可以随时回到这里检查权限。",
                       "If macOS asks you to quit, reopen MemoraX Work. To review access later, go to"))
                Text(t("MemoraX Work 设置 → 通用 → 系统权限","MemoraX Work Settings → General → System permissions"))
                    .bold().foregroundStyle(.primary)
            }.deskFont(.callout).fixedSize(horizontal:false,vertical:true)
        }
            .task {
                // Only while the checklist is visible. Some permission changes
                // take effect without a foreground transition.
                await refresh()
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if NSApp.isActive && !status.checking { await refresh() }
                }
            }
    }
    private var title: some View {
        HStack {
            Text(t("检查系统权限", "Review macOS permissions")).deskFont(.title2.bold())
            Spacer()
            if let checked = status.checked { Text(checked, format:.dateTime.hour().minute().second()).monospacedDigit().deskFont(.caption).foregroundStyle(.secondary) }
            Button { Task { await refresh() } } label: {
                Label(t("刷新检查","Recheck"), deskIcon:"arrow.clockwise")
            }.disabled(status.checking).accessibilityIdentifier("setup.permissions.refresh")
        }
    }
    private func route(_ label:String) -> some View {
        Label(label,deskIcon:"gearshape.fill")
            .deskFont(.system(size:13,weight:.bold)).foregroundStyle(.primary)
            .fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,10).padding(.vertical,8)
            .background(app.accent.opacity(0.10),in:RoundedRectangle(cornerRadius:9))
    }
    private var rows: some View {
        VStack(alignment:.leading,spacing:7) {
            #if JARVIS_SANDBOX
            Text(t("开关只会更改当前测试环境的虚拟权限，不会更改 macOS 设置。",
                   "These switches control virtual permissions for this test world only. macOS settings stay unchanged."))
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            #else
            Text(t("只需开启你要使用的功能。点右侧按钮，或按下方路径在 Mac 上设置。",
                   "Enable only what you need. Use the buttons or follow these paths on your Mac."))
                .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            #endif
            route(t("系统设置 → 通知 → MemoraX Work","System Settings → Notifications → MemoraX Work"))
        permission(
            "bell", t("允许通知", "Allow Notifications"), notices.optedOut && status.snapshot?.notifications == true
                ? t("系统已允许，MemoraX Work 的提醒已关闭。", "Allowed by macOS. Alerts are muted in MemoraX Work.")
                : t("整理就绪、聊天完成或需要你回答时提醒。", "Get alerts for completed work and questions."),
            status.snapshot?.notifications == true
                ? (notices.optedOut ? t("开启提醒", "Unmute") : t("已允许", "Allowed"))
                : t("检查并开启", "Review")
        ) {
            if notices.access == .denied || (notices.access == .allowed && !notices.optedOut) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            } else {
                Task { await notices.requestFromSettings(); await refresh() }
            }
        }
        route(t("系统设置 → 隐私与安全性","System Settings → Privacy & Security"))
        #if !JARVIS_SANDBOX
        if applicationURL.pathExtension == "app" {
            HStack(spacing:10) {
                HStack(spacing:6) {
                    WorkAppIcon().frame(width:26,height:26)
                    Text("MemoraX Work.app").fontWeight(.semibold)
                    Image(deskIcon:"hand.draw").foregroundStyle(.secondary)
                }.padding(7).background(.background,in:RoundedRectangle(cornerRadius:10))
                    .fixedSize().contentShape(Rectangle()).onDrag { NSItemProvider(object:applicationURL as NSURL) }
                    .accessibilityIdentifier("setup.permissions.drag")
                    .help(applicationURL.path)
                Text(t("在「完全磁盘访问权限」或「辅助功能」里若找不到 MemoraX Work，拖入左侧图标或点 ＋ 添加。",
                       "In Full Disk Access or Accessibility, drag this icon into the list or click + if MemoraX Work is missing."))
                    .deskFont(.callout).fixedSize(horizontal:false,vertical:true)
                Button { NSWorkspace.shared.activateFileViewerSelecting([applicationURL]) } label:{
                    Image(deskIcon:"folder")
                }.deskBarControl(side: 24).help(t("在访达中显示当前安装","Show this installation in Finder"))
            }
        }
        #endif
        permission(
            "externaldrive", SystemPermissionSnapshot.Item.disk.title(app.english),
            t("部分本地来源需要此权限。开启后，MemoraX Work 可访问整个磁盘。",
              "Enable MemoraX Work only if a source needs protected files. This grants access to the entire disk."),
            disk == .readable ? t("已可读", "Readable") : t("打开设置", "Open Settings"),
            emphasize:[t("MemoraX Work 可访问整个磁盘","access to the entire disk")]
        ) { system("AllFiles") }
        Divider()
        permission(
            "calendar", SystemPermissionSnapshot.Item.calendar.title(app.english),
            t("要读取所选日程，请为 MemoraX Work 选择「完全访问」。仅允许添加日程无法读取。",
              "Select Full Access for MemoraX Work to read events. Add Events Only cannot read them."),
            status.snapshot?.calendar == true ? t("已允许", "Allowed") : t("日历授权", "Review access"),
            emphasize:app.english ? ["Full Access","Add Events Only"] : ["「完全访问」"]
        ) {
            Task {
                if [.notDetermined,.writeOnly].contains(EKEventStore.authorizationStatus(for: .event)) {
                    let store = EKEventStore()
                    _ = try? await store.requestFullAccessToEvents()
                } else {
                    system("Calendars")
                }
                await refresh()
            }
        }
        Divider()
        permission(
            "accessibility", t("辅助功能", "Accessibility"),
            t(
                "仅在使用 Desktop 控制其他应用时开启。普通同步可跳过。",
                "Enable MemoraX Work for Desktop control of other apps. You can skip this for normal sync."),
            trusted ? t("已允许", "Allowed") : (prompted ? t("系统设置","Settings") : t("请求授权","Request access")), emphasize:["Desktop"]
        ) {
            if trusted || prompted { system("Accessibility") }
            else {
                prompted = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                Task { await refresh() }
            }
        }
        #if !JARVIS_SANDBOX
        Text(applicationURL.pathExtension == "app" ? applicationURL.path : "MemoraX Work.app")
            .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            .foregroundStyle(.secondary).deskSelectableText().help(applicationURL.path)
        #endif
        }
    }
}
