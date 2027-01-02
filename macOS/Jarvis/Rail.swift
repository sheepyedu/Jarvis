import SwiftUI

// DeskInsets.outer aligns the rail with the main panel. Keep label padding
// inside each row so hover surfaces and hit areas share the same edges.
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
    let profile: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    private var fill: Color {
        if profile {
            return hovered || selected ? .white.opacity(scheme == .dark ? 0.075 : 0.62) : .clear
        }
        return selected ? .white.opacity(scheme == .dark ? 0.075 : 0.96) : .clear
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: profile ? 10 : 8, style: .continuous)
        content
            .environment(\.railRowHovered, hovered)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                shape.fill(fill)
                    .overlay(shape.fill(.primary.opacity(hovered && !profile ? 0.045 : 0)))
                    .overlay(shape.strokeBorder(.primary.opacity(selected && !profile ? 0.065 : 0), lineWidth: 0.5))
                    .animation(reduced ? nil : .easeOut(duration: 0.1), value: hovered || (profile && selected))
            }
            .onHover { hovered = $0 }
    }
}

extension View {
    func railSurface(selected: Bool = false, profile: Bool = false) -> some View {
        modifier(RailSurface(selected: selected, profile: profile))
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
    var rail = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: RailLayout.gap) {
                Group {
                    if rail { RailGlyph(symbol: icon) }
                    else { Image(deskIcon: icon).font(.system(size: 14)) }
                }
                .frame(width: RailLayout.icon)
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
        ToolGlyph("sidebar.left", hint, keys: ["⌃", "⌘", "S"], rail: true) { app.collapsed.toggle() }
            .accessibilityIdentifier(app.collapsed ? "rail.expand" : "rail.collapse")
    }
}

/// The split layout moves this single group between the rail and the top bar.
struct RailToolbar: View {
    @EnvironmentObject private var app: JarvisStore

    var body: some View {
        HStack(spacing: DeskActionStyle.iconGap) {
            RailToggle()
            ToolGlyph("magnifyingglass", app.t("全局搜索", "Search everywhere"), keys: ["⌘", QuickSearch.keyLabel], rail: true) {
                app.showSearch = true
            }
            .accessibilityIdentifier(app.collapsed ? "toolbar.search" : "rail.search")
            if app.collapsed && !app.firstRunning {
                ToolGlyph(SidebarLink.page(.jarvis).symbol, app.t("新建对话", "New chat"), keys: ["⌘", "N"], rail: true) {
                    app.startNewChat()
                }
                .accessibilityIdentifier("toolbar.newChat")
            }
        }
        .fixedSize()
        .deskMeasure("侧栏工具栏", .region)
    }
}

// A partially clipped row can leave just one pixel of its highlight across
// the rail. Soften only the edges with more content, inside the thumb's inset.
private struct RailScrollEdges: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @State private var clipped: Edge.Set = []

    func body(content: Content) -> some View {
        let fade = DeskPalette.shell(scheme).frame(height: 4)
            .mask(LinearGradient(colors: [.black, .clear],
                                 startPoint: UnitPoint(x: 0.5, y: 0.25), endPoint: .bottom))
        content
            .onScrollGeometryChange(for: Edge.Set.self) { geometry in
                var edges: Edge.Set = []
                if geometry.visibleRect.minY > 0 { edges.insert(.top) }
                if geometry.visibleRect.maxY < geometry.contentSize.height { edges.insert(.bottom) }
                return edges
            } action: { _, edges in clipped = edges }
            .overlay {
                VStack(spacing: 0) {
                    if clipped.contains(.top) { fade }
                    Spacer(minLength: 0)
                    if clipped.contains(.bottom) { fade.scaleEffect(y: -1) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

/// Category shortcuts and search results share the same icon column as ordinary navigation.
struct RailItemGlyph: View {
    let symbol: String
    let category: MemoryCategory?

    var body: some View {
        if let category {
            category.artwork.frame(width: RailLayout.icon, height: RailLayout.icon)
        } else {
            RailGlyph(symbol: symbol)
        }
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
            Text("MemoraX Work").deskFont(.system(size: 17, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.8)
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
                RailItemGlyph(symbol: page.symbol, category: page.memoryCategory)
                    .deskMeasure("导航图标", .glyph)
                    .frame(width: RailLayout.icon)
                    .foregroundStyle(Color.primary.opacity(selected ? 0.94 : 0.69))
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
                    if !app.isDemo { ChatLibraryView(delete: $delete).padding(.top, 16) }
                }.frame(maxWidth: .infinity).padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(RailScrollEdges())
            // The trailing margin belongs to the resize handle, outside the thumb.
            .contentMargins(.leading, DeskInsets.outer, for: .scrollContent)
            .padding(.leading, -DeskInsets.outer)
            .frame(maxHeight: .infinity)
            if app.isDemo {
                Button { app.showSettings = true } label: {
                    Label(app.t("设置", "Settings"), deskIcon: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, RailLayout.inset).frame(height: 38)
                }
                .buttonStyle(RailProfileStyle(menuPresented: false))
                .accessibilityIdentifier("rail.demoSettings")
            } else {
                RailProfile(
                    updateAvailable: updater.state == .available,
                    permissionSummary: permissions.needsReview ? permissions.snapshot?.summary(app.english) : nil
                )
                .padding(.top, 8)
            }
        }
        .padding([.horizontal, .bottom], DeskInsets.outer)
        .deskAlert(
            app.t("删除这段对话？", "Delete this chat?"),
            isPresented: Binding(get: { delete != nil }, set: { if !$0 { delete = nil } })
        ) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("删除", "Delete"), role: .destructive) { if let delete { app.removeChat(delete) } }
        }
    }
}

// Keep the same surface while the pointer passes from the card to its menu.
private struct RailProfileStyle: ButtonStyle {
    let menuPresented: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .railSurface(selected: menuPresented || configuration.isPressed, profile: true)
            .deskHandCursor()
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
            .deskMeasure("个人卡片", .control)
        }
        .buttonStyle(RailProfileStyle(menuPresented: showingProfileMenu))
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
        .deskSheet(isPresented: $showingShortcuts, fitsOwner: true) { DeskShortcuts() }
        .deskSheet(isPresented: $showingKit, fitsOwner: true) { DeskKitGallery() }
    }
}
