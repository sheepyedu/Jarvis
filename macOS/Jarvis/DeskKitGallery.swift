import SwiftUI

/// These previews share the desktop's controls, but all edits stay in the gallery.
struct DeskKitGallery: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.deskTypeface) private var faces
    @State private var page = Page.navigation
    @State private var destination = SidebarLink.todos
    @State private var tab = 0
    @State private var collapsed = false
    @State private var grid = false
    @State private var pinned = false
    @State private var alert = false
    @State private var shortcuts = false
    @State private var folder = false
    @State private var popover = false

    private enum Page: String, CaseIterable {
        case navigation, components, forms, menus, panels, feedback, layout, icons, foundations
        var label: (String, String, String) {
            switch self {
            case .navigation: ("导航", "Navigation", "sidebar.left")
            case .components: ("组件", "Components", "square.stack.3d.up")
            case .forms: ("输入与表单", "Forms", "square.and.pencil")
            case .menus: ("菜单", "Menus", "list.bullet")
            case .panels: ("浮窗", "Panels", "rectangle.on.rectangle")
            case .feedback: ("数据与反馈", "Data & feedback", "chart.bar")
            case .layout: ("布局", "Layout", "rectangle.split.2x1")
            case .icons: ("图标库", "Icons", "square.grid.2x2")
            case .foundations: ("基础", "Foundations", "circle.lefthalf.filled")
            }
        }
    }

    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.width < 660 || frame.size.height < 440
            let shape = DeskSurfaceStyle.outline(inset: 6)
            HStack(spacing: 0) {
                if !compact {
                    DeskPanelSidebar(title: "UI Kit", width: app.english ? 180 : RailLayout.panelWidth) {
                        ForEach(Page.allCases, id: \.self) { item in
                            let (zh, en, icon) = item.label
                            DeskPanelSidebarRow(title: app.t(zh, en), icon: icon, selected: item == page) { page = item }
                                .accessibilityIdentifier("kit.tab.\(item.rawValue)")
                        }
                        Spacer()
                        Text("Jarvis · macOS").deskFont(.caption).foregroundStyle(.secondary).padding(10)
                    }
                }
                VStack(spacing: 0) {
                    HStack {
                        if compact {
                            DeskMenu("UI Kit") {
                                ForEach(Page.allCases, id: \.self) { item in
                                    let (zh, en, icon) = item.label
                                    DeskMenuChoice(app.t(zh, en), icon: icon, selected: page == item) { page = item }
                                }
                            }
                            Divider().frame(height: 14)
                        }
                        Text(app.t(page.label.0, page.label.1))
                            .deskFont(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        DeskPanelClose(app.t("关闭", "Close"), shortcut: nil) { dismiss() }
                    }
                    .padding(.leading, 20).padding(.trailing, 12).frame(height: 52)
                    DeskScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 20) {
                            switch page {
                            case .navigation: navigation
                            case .components: components
                            case .forms: KitForms()
                            case .menus: KitMenus(stacked: frame.size.width < 550)
                            case .panels: panels
                            case .feedback: KitFeedback()
                            case .layout: layout
                            case .icons: KitIcons()
                            case .foundations: foundations
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], DeskSurfaceStyle.contentInset)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .id(page)
                }
                .background(DeskPalette.content(scheme), in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
                .padding(6)
            }
        }
        .background(DeskPalette.shell(scheme))
        .frame(minWidth: 0, idealWidth: 820, maxWidth: 820, minHeight: 0, idealHeight: 590, maxHeight: 590)
        .onExitCommand { dismiss() }
    }

    @ViewBuilder private var navigation: some View {
        KitGroup(app.t("侧边栏", "Sidebar"), "SidebarLink · railSurface") {
            HStack(spacing: 18) {
                VStack(spacing: 1) {
                    ForEach(SidebarLink.defaultVisible) { link in
                        DeskPanelSidebarRow(title: link.name(app.english), icon: link.symbol, selected: destination == link, rail: true) {
                            destination = link
                        }
                    }
                }.padding(DeskInsets.outer).frame(width: 166)
                    .background(DeskPalette.shell(scheme), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        Text(destination.name(app.english))
                    } icon: {
                        RailGlyph(symbol: destination.symbol)
                    }.deskFont(.headline)
                    Text(verbatim: "Kubai · " + (DeskSymbols.kubai[destination.symbol] ?? destination.symbol)).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary).deskSelectableText()
                    Divider()
                    metric(app.t("行高", "Row height"), RailLayout.row)
                    metric(app.t("图文间距", "Icon gap"), RailLayout.gap)
                    metric(app.t("行内边距", "Row inset"), RailLayout.inset)
                    metric(app.t("侧栏外边距", "Rail margin"), DeskInsets.outer)
                }
            }
        }
        KitGroup(app.t("分页标签", "Page tabs"), "DeskPageTabs") {
            DeskPageTabs(app.t("筛选", "Filter"), selection: $tab, [
                .init(0, app.t("未完成", "Open")),
                .init(1, app.t("已完成", "Done")),
                .init(2, app.t("定时任务", "Scheduled"))
            ])
        }
        KitGroup(app.t("工具栏", "Toolbar"), "DeskBarGroup · ToolGlyph") {
            HStack {
                DeskBarGroup {
                    ToolGlyph("list.bullet", app.t("列表", "List"), selected: !grid) { grid = false }
                        .accessibilityIdentifier("kit.toolbar.list")
                    ToolGlyph("square.grid.2x2", app.t("网格", "Grid"), selected: grid) { grid = true }
                        .accessibilityIdentifier("kit.toolbar.grid")
                }
                Spacer()
                Text(grid ? app.t("网格视图", "Grid view") : app.t("列表视图", "List view")).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var components: some View {
        let pin = pinned ? app.t("取消置顶", "Unpin") : app.t("置顶", "Pin")
        KitGroup(app.t("轻反馈按钮", "Action buttons"), "DeskActionStyle · ToolGlyph") {
            HStack(spacing: 14) {
                ToolGlyph(pinned ? "pin.fill" : "pin", pin, selected: pinned) { pinned.toggle() }
                    .accessibilityIdentifier("kit.iconButton.pin")
                Button { pinned.toggle() } label: {
                    Text(pin).padding(.horizontal, 10).frame(height: ToolGlyph.side)
                }.buttonStyle(DeskActionStyle())
                Divider().frame(height: 16)
                DeskMenu(app.t("更多", "More")) {
                    DeskMenuToggle(app.t("置顶", "Pin"), isOn: $pinned)
                    DeskMenu(app.t("视图", "View")) {
                        DeskMenuChoice(app.t("列表", "List"), selected: !grid) { grid = false }
                        DeskMenuChoice(app.t("网格", "Grid"), selected: grid) { grid = true }
                    }
                }
                Spacer()
                Button(app.t("不可用", "Disabled")) {}.buttonStyle(DeskActionStyle()).disabled(true)
            }
            Divider()
            Text(app.t("单图标按钮", "Icon buttons")).deskFont(.callout.weight(.medium))
            Text(app.t("点击范围和悬停底色使用同一个圆角矩形。按下时图标与底色一起缩放，选中时保留灰底。",
                       "The hit area matches the rounded hover background. The icon and background scale together on press. Selected buttons keep a gray background."))
                .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                metric(app.t("宽高", "Side length"), DeskActionStyle.iconSide)
                Divider()
                metric(app.t("圆角", "Radius"), DeskActionStyle.iconRadius)
                Divider()
                metric(app.t("组内间距", "Group gap"), DeskActionStyle.iconGap)
            }.fixedSize(horizontal: false, vertical: true)
        }
        KitGroup(app.t("胶囊操作按钮", "Capsule actions"), "QuietPill") {
            HStack(spacing: 10) {
                Button { pinned.toggle() } label: {
                    Label(pin, deskIcon: pinned ? "pin.slash" : "pin")
                }
                Button(app.t("不可用", "Disabled")) {}.disabled(true)
                Spacer()
                Button(app.t("新建文件夹", "New folder")) { folder = true }
                    .buttonStyle(.deskPrimary)
                    .deskSheet(isPresented: $folder) { ChatFolderEditor(folder: nil) { _, _ in true } }
            }
            .buttonStyle(QuietPill(compact: true))
            Text(app.t("常规操作用细描边，主要操作用纯色填充。悬停时加深，按下时整体轻微缩放。",
                       "Outlined for standard actions, solid for primary actions. Hover to highlight and press to scale."))
                .deskFont(.caption).foregroundStyle(.secondary)
        }
        KitGroup(app.t("胶囊选择按钮", "Capsule pickers"), "DeskCapsuleStyle") {
            KitCapsulePickers(en: app.english)
            Text(app.t("悬停或展开菜单时显示底色，按下时保持原尺寸。", "Hover or open a menu to highlight it. Pressing keeps its size."))
                .deskFont(.caption).foregroundStyle(.secondary)
            Divider()
            HStack(spacing: 16) {
                metric(app.t("水平内边距", "Side inset"), DeskCapsuleStyle.horizontalInset)
                Divider()
                metric(app.t("最小高度", "Min height"), DeskCapsuleStyle.minHeight)
                Divider()
                metric(app.t("图文间距", "Icon gap"), DeskCapsuleStyle.spacing)
            }.fixedSize(horizontal: false, vertical: true)
        }
        KitGroup(app.t("提示与快捷键", "Hints & shortcuts"), "DeskTooltipLabel · DeskKeycaps") {
            HStack {
                DeskTooltipLabel(title: app.t("全局搜索", "Search everywhere"), keys: ["⌘", "F"])
                Spacer()
                Text(app.t("设置", "Settings"))
                DeskKeycaps(keys: ["⌘", ","])
            }
        }
    }

    @ViewBuilder private var panels: some View {
        KitGroup(app.t("浮窗外观", "Panel surface"), "DeskPanelCard · DeskSurfaceStyle") {
            KitPanelPreview()
            HStack(spacing: 16) {
                metric(app.t("外圆角", "Radius"), DeskSurfaceStyle.radius)
                Divider()
                metric(app.t("内容内边距", "Content inset"), DeskSurfaceStyle.contentInset)
                Divider()
                metric(app.t("关闭按钮边距", "Close inset"), DeskSurfaceStyle.closeInset)
                Divider()
                metric(app.t("投影半径", "Shadow"), DeskSurfaceStyle.shadowRadius)
            }.fixedSize(horizontal: false, vertical: true)
        }
        KitGroup(app.t("打开浮窗", "Open a panel"), "deskSheet · deskAlert · deskPopover", spacing: 6) {
            preview(app.t("新建文件夹", "New folder"), "ChatFolderEditor", "folder") { folder = true }
                .accessibilityIdentifier("kit.panel.folder")
                .deskSheet(isPresented: $folder) { ChatFolderEditor(folder: nil) { _, _ in true } }
            Divider()
            preview(app.t("全部快捷键", "All keyboard shortcuts"), "DeskShortcuts", "keyboard") { shortcuts = true }
                .deskSheet(isPresented: $shortcuts, fitsOwner: true) { DeskShortcuts() }
            Divider()
            preview(app.t("操作确认", "Confirmation"), "deskAlert", "checkmark.circle") { alert = true }
                .accessibilityIdentifier("kit.panel.confirm")
                .deskAlert(app.t("关闭预览？", "Close this preview?"), isPresented: $alert) {
                    DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
                    DeskAlertButton(app.t("关闭", "Close"), isDefault: true) {}
                }
            Divider()
            preview(app.t("锚点浮窗", "Anchored popover"), "deskPopover", "rectangle.on.rectangle") { popover = true }
                .deskPopover(isPresented: $popover) {
                    SheetHeading(app.t("浮窗标题", "Panel title"), "info.circle", detail: "SheetHeading")
                        .padding(DeskSurfaceStyle.contentInset)
                }
            SheetNote(app.t("此处的预览不会创建文件夹或修改设置。", "Previews do not create folders or change settings."))
        }
    }

    private func preview(_ title: String, _ type: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, deskIcon: symbol)
                Spacer()
                Text(verbatim: type).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                Image(deskIcon: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 6).frame(minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(DeskActionStyle())
    }

    @ViewBuilder private var layout: some View {
        KitGroup(app.t("窗口分区", "Window regions"), "DeskSplitLayout · DeskInsets") {
            HStack(spacing: 0) {
                if !collapsed {
                    Text(app.t("侧边栏", "Sidebar")).frame(width: 100)
                }
                VStack(spacing: 0) {
                    HStack {
                        ToolGlyph("sidebar.left", app.t("切换侧边栏", "Toggle sidebar")) { collapsed.toggle() }
                        Spacer()
                        Text(app.t("页头", "Header"))
                    }.padding(.horizontal, DeskInsets.side).frame(height: DeskInsets.header)
                    Divider()
                    Text(app.t("正文", "Content")).frame(maxWidth: .infinity, minHeight: 84)
                    Text(app.t("底部操作区", "Footer")).frame(maxWidth: .infinity, minHeight: 28)
                        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
                        .padding(.horizontal, DeskInsets.side).padding(.bottom, DeskInsets.bottom)
                }
                .background(DeskPalette.content(scheme), in: .rect(cornerRadius: 12))
            }.deskFont(.callout).padding(DeskInsets.outer)
                .background(DeskPalette.shell(scheme), in: .rect(cornerRadius: 15))
            metric(app.t("窗口外边距", "Outer inset"), DeskInsets.outer)
            metric(app.t("正文水平内边距", "Content inset"), DeskInsets.side)
            metric(app.t("对话页头", "Chat header"), DeskInsets.chatHeader)
            metric(app.t("常规页头", "Page header"), DeskInsets.header)
            metric(app.t("底部内边距", "Bottom inset"), DeskInsets.bottom)
        }
    }

    @ViewBuilder private var foundations: some View {
        KitGroup(app.t("文字层级", "Type scale"), "DeskTypeface · deskFont") {
            Text(app.t("常规页标题", "Page heading")).deskFont(.system(size: 18, weight: .semibold))
            Text(app.t("浮窗标题", "Panel title")).deskFont(.system(size: 16, weight: .semibold))
            Text(app.t("正文与操作标签", "Body and action labels")).deskFont(.body)
            Text(app.t("注释与辅助信息", "Captions and supporting text")).deskFont(.caption).foregroundStyle(.secondary)
            Divider()
            Text(faces.chinese.title(chinese: true, englishUI: app.english) + "  ·  " +
                 faces.english.title(chinese: false, englishUI: app.english)).foregroundStyle(.secondary)
        }
        KitGroup(app.t("语义颜色", "Semantic colors"), "Color · DeskPalette") {
            swatch(app.t("主文字", "Main text"), ".primary", .primary)
            swatch(app.t("辅助文字", "Supporting text"), ".secondary", .secondary)
            swatch(app.t("强调色", "Accent"), "app.accent", app.accent)
            swatch(app.t("侧边栏", "Sidebar"), ".shell", DeskPalette.shell(scheme))
            swatch(app.t("内容背景", "Content"), ".content", DeskPalette.content(scheme))
        }
    }

    private func swatch(_ title: String, _ key: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6).fill(color).frame(width: 32, height: 26)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.1)) }
            Text(title)
            Spacer()
            Text(verbatim: key).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                .deskSelectableText()
        }
    }
}

private func metric(_ name: String, _ number: CGFloat) -> some View {
    HStack {
        Text(name).foregroundStyle(.secondary)
        Spacer()
        Text(verbatim: "\(Int(number)) pt").monospacedDigit().fixedSize()
    }.deskFont(.callout)
}

struct KitGroup<Content: View>: View {
    let title: String
    let source: String
    let spacing: CGFloat
    let content: Content

    init(_ title: String, _ source: String, spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.title = title
        self.source = source
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).deskFont(.headline).layoutPriority(1)
                Spacer()
                Text(verbatim: source).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing).deskSelectableText()
            }
            VStack(alignment: .leading, spacing: spacing) { content }.sheetInset()
        }
    }
}

private struct KitMenus: View {
    let stacked: Bool
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @State private var grid = false
    @State private var pinned = true
    @State private var expanded = false
    @State private var rowOpen = false

    @ViewBuilder private var views: some View {
        DeskMenuChoice(app.t("列表", "List"), icon: "list.bullet", selected: !grid) { grid = false }
        DeskMenuChoice(app.t("网格", "Grid"), icon: "square.grid.2x2", selected: grid) { grid = true }
            .accessibilityIdentifier("kit.menu.grid")
    }

    @ViewBuilder private var actions: some View {
        DeskMenuToggle(isOn: $pinned) { Label(app.t("置顶", "Pin"), deskIcon: "pin") }
        DeskMenuAction(app.t("分享", "Share"), deskIcon: "square.and.arrow.up") {}.disabled(true)
        DeskMenuSeparator()
        DeskMenuAction(app.t("重置示例", "Reset example"), deskIcon: "arrow.counterclockwise", role: .destructive) {
            grid = false
            pinned = true
        }
    }

    @ViewBuilder private var options: some View {
        DeskMenu(app.t("视图", "View"), deskIcon: "square.grid.2x2") { views }
        DeskMenuSeparator()
        actions
    }

    var body: some View {
        KitGroup(app.t("下拉菜单面板", "Dropdown panel"), "DeskMenuList · DeskMenuMetrics") {
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 24))
            layout {
                DeskInlineMenu {
                    views
                    DeskMenuSeparator()
                    actions
                }.padding(14).background(DeskPalette.shell(scheme), in: .rect(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 12) {
                    metric(app.t("默认宽度", "Width"), DeskMenuMetrics.width)
                    metric(app.t("菜单项高度", "Row height"), DeskMenuMetrics.rowHeight)
                    metric(app.t("内边距", "Inset"), DeskMenuMetrics.inset)
                    metric(app.t("圆角", "Radius"), DeskMenuMetrics.radius)
                    metric(app.t("子菜单重叠", "Submenu overlap"), DeskMenuMetrics.overlap)
                }
            }
        }
        KitGroup(app.t("菜单触发方式", "Menu triggers"), "deskDropdown · deskRowMenu · deskContextMenu") {
            HStack {
                Text(app.t("按钮与二级菜单", "Button and submenu"))
                Spacer()
                Button { expanded.toggle() } label: {
                    Label(app.t("更多选项", "Options"), deskIcon: "ellipsis")
                        .padding(.horizontal, 10).frame(height: 30)
                }
                .buttonStyle(DeskActionStyle(selected: expanded))
                .accessibilityIdentifier("kit.menu.more")
                .deskDropdown(isPresented: $expanded) { options }
            }
            Divider()
            Button { rowOpen.toggle() } label: {
                HStack {
                    Image(deskIcon: grid ? "square.grid.2x2" : "list.bullet")
                    Text(grid ? app.t("网格视图", "Grid view") : app.t("列表视图", "List view"))
                    Spacer()
                    if pinned { RailGlyph(symbol: "pin.fill", size: 14) }
                    Image(deskIcon: "chevron.down").font(.caption)
                }
                .padding(.horizontal, 10).frame(height: 34).railSurface(selected: rowOpen)
            }
            .buttonStyle(.plain).deskHandCursor()
            .accessibilityIdentifier("kit.menu.row")
            .deskRowMenu(isPresented: $rowOpen) { views }
            .deskContextMenu { options }
            Text(app.t("点击整行展开等宽菜单，右键打开快捷菜单。", "Click the row for a full-width menu, or right-click for more actions."))
                .deskFont(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct KitPanelPreview: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @State private var visible = true
    @State private var showTime = true

    var body: some View {
        ZStack {
            if visible {
                DeskPanelCard {
                    VStack(spacing: 14) {
                        HStack {
                            Text(app.t("显示选项", "Display options")).deskFont(.system(size: 16, weight: .semibold))
                            Spacer()
                            DeskPanelClose(app.t("关闭示例", "Close example"), shortcut: nil) { visible = false }
                        }
                        Divider()
                        Toggle(isOn: $showTime) {
                            HStack {
                                Text(app.t("显示时间", "Show time"))
                                Spacer()
                                if showTime { Text("15:08").monospacedDigit().foregroundStyle(.secondary) }
                            }
                        }.toggleStyle(.switch)
                    }
                    .padding(DeskSurfaceStyle.contentInset)
                    .frame(maxWidth: 360)
                }
            } else {
                Button(app.t("重新打开示例", "Reopen example")) { visible = true }.buttonStyle(QuietPill(compact: true))
            }
        }
        .padding(20).frame(maxWidth: .infinity, minHeight: 170)
        .background {
            DeskPalette.shell(scheme).overlay(.black.opacity(0.14)).clipShape(.rect(cornerRadius: 12))
        }
    }
}

private struct KitCapsulePickers: View {
    let en: Bool
    @State private var access = HomeAccess.full
    @State private var options = WorkOptions.standard(.codex)
    @State private var accessOpen = false
    @State private var modelOpen = false

    var body: some View {
        HStack(spacing: 8) {
            Button { accessOpen.toggle() } label: {
                ChatAccessLabel(scope: access, en: en)
            }
            .buttonStyle(DeskCapsuleStyle(subdued: true, selected: accessOpen))
            .accessibilityIdentifier("kit.access")
            .deskDropdown(isPresented: $accessOpen) {
                ForEach(HomeAccess.allCases, id: \.self) { mode in
                    DeskMenuChoice(mode.title(en), icon: mode.symbol, selected: mode == access) { access = mode }
                }
            }
            if let model = WorkModel.defaults(.codex).first {
                Button { modelOpen.toggle() } label: {
                    ChatModelLabel(agent: .codex, title: model.name, options: options, locked: false, en: en)
                }
                .buttonStyle(DeskCapsuleStyle(selected: modelOpen))
                .accessibilityIdentifier("kit.model")
                .deskDropdown(isPresented: $modelOpen) {
                    ForEach(model.efforts, id: \.self) { effort in
                        DeskMenuChoice(effortName(effort, en), selected: effort == options.effort) { options.effort = effort }
                    }
                }
            }
        }
    }
}
