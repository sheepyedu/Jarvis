import SwiftUI

// The rail supplies the only outer inset. Padding and indentation belong inside
// labels, so the hit areas and hover surfaces end on the same two edges.
enum RailLayout {
    static let inset: CGFloat = 10
    static let headingTop: CGFloat = 32
    static let headingHeight: CGFloat = 42
    static let headingTrailing: CGFloat = 4
    static let icon: CGFloat = 17
    static let gap: CGFloat = 9
    static let row: CGFloat = 31
    static let panelSpacing: CGFloat = 3
    static let panelWidth: CGFloat = 164
}

extension EnvironmentValues {
    @Entry var railRowHovered = false
}

private struct RailSurface: ViewModifier {
    let selected: Bool
    let raised: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    private var fill: Color {
        if scheme == .dark {
            return .white.opacity(selected ? 0.075 : raised ? 0.045 : 0)
        }
        return .white.opacity(selected ? 0.96 : raised ? 0.72 : 0)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: raised ? 10 : 8, style: .continuous)
        content
            .environment(\.railRowHovered, hovered)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                shape.fill(fill)
                    .overlay(shape.fill(.primary.opacity(hovered ? 0.045 : 0)))
                    .overlay(shape.strokeBorder(.primary.opacity(selected ? 0.065 : 0), lineWidth: 0.5))
                    .animation(reduced ? nil : .easeOut(duration: 0.1), value: hovered)
            }
            .onHover { hovered = $0 }
    }
}

extension View {
    func railSurface(selected: Bool = false, raised: Bool = false) -> some View {
        modifier(RailSurface(selected: selected, raised: raised))
    }
}

/// Shared by the settings panel and the UI Kit gallery.
struct DeskPanelSidebar<Content: View>: View {
    let title: String
    var width: CGFloat = RailLayout.panelWidth
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: RailLayout.panelSpacing) {
            Text(title).deskFont(.system(size: 18, weight: .semibold))
                .padding(.leading, RailLayout.inset).frame(height: 52)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(RailLayout.inset).frame(width: width)
    }
}

struct DeskPanelSidebarRow: View {
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: RailLayout.gap) {
                Image(deskIcon: icon).font(.system(size: 14)).frame(width: RailLayout.icon)
                    .foregroundStyle(.primary.opacity(selected ? 0.94 : 0.69))
                Text(title).deskFont(.system(size: 13, weight: selected ? .medium : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, RailLayout.inset).frame(height: RailLayout.row)
            .railSurface(selected: selected)
        }
        .buttonStyle(.plain).deskHandCursor()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RailToggle: View {
    @EnvironmentObject private var app: JarvisStore

    var body: some View {
        let hint = app.collapsed ? app.t("显示侧边栏", "Show sidebar") : app.t("收起侧边栏", "Hide sidebar")
        ToolGlyph("sidebar.left", hint, keys: ["⌃", "⌘", "S"]) { app.collapsed.toggle() }
            .accessibilityIdentifier(app.collapsed ? "rail.expand" : "rail.collapse")
    }
}

/// The split layout moves this single group between the rail and the top bar.
struct RailToolbar: View {
    @EnvironmentObject private var app: JarvisStore

    var body: some View {
        HStack(spacing: 2) {
            RailToggle()
            ToolGlyph("magnifyingglass", app.t("全局搜索", "Search everywhere"), keys: ["⌘", "F"]) {
                app.showSearch = true
            }
            .accessibilityIdentifier(app.collapsed ? "toolbar.search" : "rail.search")
            if !app.firstRunning && (app.section != .jarvis || app.mode != .chat || app.hasConversationContent) {
                ToolGlyph(SidebarLink.page(.jarvis).symbol, app.t("新建对话", "New chat"), keys: ["⌘", "N"]) {
                    app.startNewChat()
                }
                .accessibilityIdentifier("toolbar.newChat")
            }
        }
        .fixedSize()
        .deskMeasure("侧栏工具栏", .region)
    }
}

struct Rail: View {
    var externalToolbar = false
    @EnvironmentObject var app: JarvisStore
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var permissions = SystemPermissionStatus.shared
    @State private var delete: UUID?

    private var heading: some View {
        HStack(spacing: 2) {
            Text("Jarvis").deskFont(.system(size: 17, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .deskMeasure("应用名称", .label)
            Spacer(minLength: 0)
            if !externalToolbar { RailToolbar() }
        }
        .padding(.leading, RailLayout.inset).padding(.trailing, RailLayout.headingTrailing)
        .frame(height: RailLayout.headingHeight)
    }

    private func navigationItem(_ page: SidebarLink) -> some View {
        // An open conversation has its own selection in the library.
        let selected = app.sidebarSelection == page && (page != .page(.jarvis) || app.chatID == nil)
        return Button {
            app.navigate(page)
        } label: {
            HStack(spacing: RailLayout.gap) {
                Image(deskIcon: page.symbol).font(.system(size: 14))
                    .deskMeasure("导航图标", .glyph)
                    .frame(width: RailLayout.icon)
                    .foregroundStyle(page.tint ?? Color.primary.opacity(selected ? 0.94 : 0.69))
                    .accessibilityHidden(true)
                Text(page.name(app.english)).deskFont(.system(size: 13, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .deskMeasure("导航文字", .label)
            }
            .padding(.horizontal, RailLayout.inset).frame(height: RailLayout.row)
            .railSurface(selected: selected)
            .deskMeasure("侧栏导航项", .control)
        }
        .deskButtonCursors(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(page.name(app.english)))
        .accessibilityIdentifier(page == .page(.jarvis) ? "rail.newChat" : "rail." + page.id)
        .tourTarget(.todos, when: page == .todos)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .deskContextMenu {
            DeskMenuAction(app.t("编辑侧边栏…", "Edit sidebar…"), deskIcon: "arrow.up.arrow.down") {
                app.editSidebar = true
            }
            if page != .page(.jarvis) {
                DeskMenuAction(app.t("从侧边栏移除", "Remove from sidebar"), deskIcon: "minus.circle") {
                    app.toggleShortcut(page)
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Leave the native window controls and drag region unobstructed.
            Color.clear.frame(height: RailLayout.headingTop).allowsHitTesting(false).accessibilityHidden(true)
            heading.padding(.bottom, 9)
            if app.needsFirstDream {
                FirstDreamButton(compact: false).padding(.bottom, 8)
            }
            DeskScrollView {
                VStack(spacing: 1) {
                    ForEach(app.sidebar.visible) { page in navigationItem(page) }
                    ChatLibraryView(delete: $delete).padding(.top, 16)
                }.frame(maxWidth: .infinity).padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Keep the eight-point resize handle outside the thumb.
            .contentMargins(.leading, RailLayout.inset, for: .scrollContent)
            .contentMargins(.trailing, RailLayout.inset - 8, for: .scrollContent)
            .padding(.leading, -RailLayout.inset)
            .padding(.trailing, 8 - RailLayout.inset)
            .frame(maxHeight: .infinity)
            RailProfile(
                updateAvailable: updater.state == .available,
                permissionSummary: permissions.needsReview ? permissions.snapshot?.summary(app.english) : nil
            )
            .padding(.top, 8)
        }
        .padding(.horizontal, RailLayout.inset).padding(.bottom, 9)
        .deskAlert(
            app.t("删除这段对话？", "Delete this chat?"),
            isPresented: Binding(get: { delete != nil }, set: { if !$0 { delete = nil } })
        ) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("删除", "Delete"), role: .destructive) { if let delete { app.removeChat(delete) } }
        }
    }
}

struct RailProfile: View {
    let updateAvailable: Bool
    let permissionSummary: String?
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var measurement = DeskMeasurement.shared
    @State private var showingProfileMenu = false
    @State private var showingPermissions = false
    @State private var showingShortcuts = false
    @State private var showingKit = false

    private var debugNote: some View {
        Text(app.t("（调试使用）", "(Debug)"))
            .deskFont(.system(size: 11))
            .foregroundStyle(.tertiary)
            .padding(.leading, 4)
    }

    private var account: String {
        guard let account = app.account, account.signedIn == true else { return app.t("账户设置", "Account") }
        let plan = (account.plan ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail: String
        switch plan.lowercased() {
        case "": detail = app.t("已登录", "Signed in")
        case "responses api": detail = "Responses API"
        default: detail = plan.capitalized
        }
        return "Codex · " + detail
    }

    var body: some View {
        Button {
            showingProfileMenu.toggle()
        } label: {
            HStack(spacing: 9) {
                IdentityAvatar(size: 24).deskMeasure("头像", .glyph)
                Text(app.userName.isEmpty ? app.t("个人空间", "Personal") : app.userName)
                    .deskFont(.system(size: 13, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                    .deskMeasure("个人名称", .label)
                Spacer(minLength: 0)
                if updateAvailable {
                    Image(deskIcon: "arrow.down.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(app.accent)
                        .deskMeasure("可用更新", .glyph)
                        .deskTooltip(app.t("有可用更新", "Update available"))
                }
            }
            .padding(.horizontal, RailLayout.inset)
            .frame(height: 38)
            .railSurface(selected: showingProfileMenu, raised: true)
            .deskMeasure("个人卡片", .control)
        }
        .deskButtonCursors(.plain)
        .accessibilityHint(app.t("打开个人菜单", "Open profile menu"))
        .accessibilityIdentifier("rail.profileMenu")
        .deskRowMenu(isPresented: $showingProfileMenu) {
            DeskMenuAction(account, deskIcon: "person.crop.circle") {
                app.showLogin = true
            }
            .minimumScaleFactor(0.85)
            .accessibilityHint(app.t("账户与额度", "Account & usage"))
            .accessibilityIdentifier("rail.account")
            if let permissionSummary {
                DeskMenuAction { showingPermissions = true } label: {
                    Label(permissionSummary, deskIcon: "exclamationmark.shield")
                        .foregroundStyle(scheme == .dark ? Color.orange : Color(red: 0.72, green: 0.32, blue: 0.02))
                }
                .accessibilityHint(app.t("系统权限", "System permissions"))
                .accessibilityIdentifier("rail.permissions")
            }
            DeskMenuSeparator()
            DeskMenuAction { app.showSettings = true } label: {
                Label(app.t("设置", "Settings"), deskIcon: "gearshape")
                Spacer(minLength: 6)
                DeskKeycaps(keys: ["⌘", ","])
            }
            DeskMenuSeparator()
            DeskMenuAction(app.t("自定义侧边栏", "Customize sidebar"), deskIcon: "arrow.up.arrow.down") {
                app.editSidebar = true
            }
            .accessibilityIdentifier("rail.edit")
            DeskMenuAction(app.t("全部快捷键", "Keyboard shortcuts"), deskIcon: "keyboard") {
                showingShortcuts = true
            }
            .accessibilityIdentifier("rail.shortcuts")
            DeskMenuAction { showingKit = true } label: {
                Label("UI Kit", deskIcon: "square.stack.3d.up")
                debugNote
            }
            .accessibilityIdentifier("rail.uiKit")
            DeskMenuAction { measurement.enabled.toggle() } label: {
                Label(app.t("测量", "Measure"), deskIcon: "square.grid.2x2")
                debugNote
                Spacer(minLength: 6)
                Capsule()
                    .fill(measurement.enabled ? app.accent : Color.secondary.opacity(0.34))
                    .frame(width: 26, height: 16)
                    .overlay(alignment: measurement.enabled ? .trailing : .leading) {
                        Circle().fill(.white).padding(2).frame(width: 16, height: 16)
                    }
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("rail.measure")
            .accessibilityValue(measurement.enabled ? app.t("已开启", "On") : app.t("已关闭", "Off"))
            .accessibilityHint(app.t("按住 Option 查看尺寸和间距", "Hold Option to inspect dimensions and spacing"))
            DeskMenuSeparator()
            DeskMenuAction(app.t("退出登录", "Sign out"), deskIcon: "rectangle.portrait.and.arrow.right") {}
                .disabled(true)
        }
        .deskSheet(isPresented: $showingPermissions) { SystemPermissionsSheet() }
        .deskSheet(isPresented: $showingShortcuts) { DeskShortcuts() }
        .deskSheet(isPresented: $showingKit) { DeskKitGallery() }
    }
}
