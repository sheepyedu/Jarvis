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
        case navigation, components, layout, icons, foundations
        var label: (String, String, String) {
            switch self {
            case .navigation: ("导航", "Navigation", "sidebar.left")
            case .components: ("组件", "Components", "square.stack.3d.up")
            case .layout: ("布局", "Layout", "rectangle.split.2x1")
            case .icons: ("图标库", "Icons", "square.grid.2x2")
            case .foundations: ("基础", "Foundations", "circle.lefthalf.filled")
            }
        }
    }

    var body: some View {
        GeometryReader { frame in
            HStack(spacing: 0) {
                if frame.size.width >= 660 {
                    DeskPanelSidebar(title: "UI Kit") {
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
                        if frame.size.width < 660 {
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
                        ToolGlyph("xmark", app.t("关闭", "Close")) { dismiss() }
                    }
                    .padding(.leading, 20).padding(.trailing, 12).frame(height: 52)
                    DeskScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            switch page {
                            case .navigation: navigation
                            case .components: components
                            case .layout: layout
                            case .icons: KitIcons()
                            case .foundations: foundations
                            }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 20)
                    }.id(page)
                }
                .background(DeskPalette.content(scheme), in: .rect(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
                .padding(6)
            }
        }
        .background(DeskPalette.shell(scheme))
        .sheetBounds(width: 820, height: 590)
        .onExitCommand { dismiss() }
    }

    private func group(_ title: String, _ source: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).deskFont(.headline).layoutPriority(1)
                Spacer()
                Text(verbatim: source).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing).deskSelectableText()
            }
            VStack(alignment: .leading, spacing: 12, content: content).sheetInset()
        }
    }

    @ViewBuilder private var navigation: some View {
        group(app.t("侧边栏", "Sidebar"), "SidebarLink · railSurface") {
            HStack(spacing: 18) {
                VStack(spacing: 1) {
                    ForEach(SidebarLink.defaultVisible) { link in
                        DeskPanelSidebarRow(title: link.name(app.english), icon: link.symbol, selected: destination == link) {
                            destination = link
                        }
                    }
                }.padding(RailLayout.inset).frame(width: 166)
                    .background(DeskPalette.shell(scheme), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 10) {
                    Label(destination.name(app.english), deskIcon: destination.symbol).deskFont(.headline)
                    Text(verbatim: destination.symbol).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary).deskSelectableText()
                    Divider()
                    metric(app.t("行高", "Row height"), RailLayout.row)
                    metric(app.t("图文间距", "Icon gap"), RailLayout.gap)
                    metric(app.t("水平内边距", "Inset"), RailLayout.inset)
                }
            }
        }
        group(app.t("分页标签", "Page tabs"), "deskPageTabs") {
            Picker(app.t("筛选", "Filter"), selection: $tab) {
                Text(app.t("未完成", "Open")).tag(0)
                Text(app.t("已完成", "Done")).tag(1)
                Text(app.t("定时任务", "Scheduled")).tag(2)
            }.labelsHidden().deskPageTabs().controlSize(.large).fixedSize()
        }
        group(app.t("工具栏", "Toolbar"), "DeskBarGroup · DeskBarButton") {
            HStack {
                DeskBarGroup {
                    DeskBarButton("list.bullet", app.t("列表", "List"), selected: !grid) { grid = false }
                    DeskBarButton("square.grid.2x2", app.t("网格", "Grid"), selected: grid) { grid = true }
                }
                Spacer()
                Text(grid ? app.t("网格视图", "Grid view") : app.t("列表视图", "List view")).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var components: some View {
        let pin = pinned ? app.t("取消置顶", "Unpin") : app.t("置顶", "Pin")
        group(app.t("轻反馈按钮", "Action buttons"), "DeskActionStyle · ToolGlyph") {
            HStack(spacing: 14) {
                ToolGlyph(pinned ? "pin.fill" : "pin", pin) { pinned.toggle() }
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
        }
        group(app.t("胶囊选择按钮", "Capsule pickers"), "DeskCapsuleStyle") {
            KitCapsulePickers(en: app.english)
            Divider()
            HStack(spacing: 16) {
                metric(app.t("水平内边距", "Side inset"), DeskCapsuleStyle.horizontalInset)
                Divider()
                metric(app.t("最小高度", "Min height"), DeskCapsuleStyle.minHeight)
                Divider()
                metric(app.t("图文间距", "Icon gap"), DeskCapsuleStyle.spacing)
            }.fixedSize(horizontal: false, vertical: true)
        }
        group(app.t("提示与快捷键", "Hints & shortcuts"), "DeskTooltipLabel · DeskKeycaps") {
            HStack {
                DeskTooltipLabel(title: app.t("全局搜索", "Search everywhere"), keys: ["⌘", "F"])
                Spacer()
                Text(app.t("设置", "Settings"))
                DeskKeycaps(keys: ["⌘", ","])
            }
        }
        group(app.t("浮窗预览", "Panel previews"), "DeskPanelCard") {
            preview(app.t("新建文件夹", "New folder"), "ChatFolderEditor", "folder") { folder = true }
                .deskSheet(isPresented: $folder) { ChatFolderEditor(folder: nil) { _, _ in true } }
            Divider()
            preview(app.t("全部快捷键", "All keyboard shortcuts"), "DeskShortcuts", "keyboard") { shortcuts = true }
                .deskSheet(isPresented: $shortcuts) { DeskShortcuts() }
            Divider()
            preview(app.t("操作确认", "Confirmation"), "deskAlert", "checkmark.circle") { alert = true }
                .deskAlert(app.t("关闭预览？", "Close this preview?"), isPresented: $alert) {
                    DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
                    DeskAlertButton(app.t("关闭", "Close"), isDefault: true) {}
                }
            Divider()
            preview(app.t("锚点浮窗", "Anchored popover"), "deskPopover", "rectangle.on.rectangle") { popover = true }
                .deskPopover(isPresented: $popover) {
                    SheetHeading(app.t("浮窗标题", "Panel title"), "info.circle", detail: "SheetHeading")
                        .padding(18)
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

    private func metric(_ name: String, _ number: CGFloat) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: "\(Int(number)) pt").monospacedDigit()
        }.deskFont(.callout)
    }

    @ViewBuilder private var layout: some View {
        group(app.t("窗口分区", "Window regions"), "DeskSplitLayout · DeskInsets") {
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
        group(app.t("下拉菜单", "Menus"), "DeskMenuMetrics") {
            metric(app.t("默认宽度", "Default width"), DeskMenuMetrics.width)
            metric(app.t("内边距", "Inset"), DeskMenuMetrics.inset)
            metric(app.t("子菜单重叠", "Submenu overlap"), DeskMenuMetrics.overlap)
        }
    }

    @ViewBuilder private var foundations: some View {
        group(app.t("文字层级", "Type scale"), "DeskTypeface · deskFont") {
            Text(app.t("常规页标题", "Page heading")).deskFont(.system(size: 18, weight: .semibold))
            Text(app.t("浮窗标题", "Panel title")).deskFont(.system(size: 16, weight: .semibold))
            Text(app.t("正文与操作标签", "Body and action labels")).deskFont(.body)
            Text(app.t("注释与辅助信息", "Captions and supporting text")).deskFont(.caption).foregroundStyle(.secondary)
            Divider()
            Text(faces.chinese.title(chinese: true, englishUI: app.english) + "  ·  " +
                 faces.english.title(chinese: false, englishUI: app.english)).foregroundStyle(.secondary)
        }
        group(app.t("语义颜色", "Semantic colors"), "Color · DeskPalette") {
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

private struct KitIcons: View {
    @EnvironmentObject private var app: JarvisStore
    @State private var folders = false
    @State private var query = ""
    @State private var selected: String?

    /// A Tabler glyph can be shared by several semantic keys. Search all keys
    /// but show only one tile per asset, using the shortest key in the example.
    private struct Glyph: Identifiable {
        let id: String
        let key: String
        let keywords: String
    }

    private static let tabler: [Glyph] = {
        let groups = Dictionary(grouping: Image.deskTablerIcons, by: \.value)
        return groups.keys.sorted().compactMap { id in
            let keys = groups[id, default: []].map(\.key).sorted()
            guard let key = keys.min(by: { $0.count < $1.count }) else { return nil }
            return Glyph(id: id, key: key, keywords: keys.joined(separator: " "))
        }
    }()

    private static let kubai = FolderIconGrid.icons.map {
        Glyph(id: $0.key, key: $0.key, keywords: $0.cn + " " + $0.en)
    }

    var body: some View {
        let library = folders ? Self.kubai : Self.tabler
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? library : library.filter {
            $0.id.localizedCaseInsensitiveContains(term) || $0.keywords.localizedCaseInsensitiveContains(term)
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker(app.t("图标来源", "Source"), selection: $folders) {
                    Text(verbatim: "Tabler  \(Self.tabler.count)").tag(false)
                    Text(verbatim: "Kubai  \(Self.kubai.count)").tag(true)
                }.deskPageTabs().labelsHidden().fixedSize()
                Spacer()
                TextField(app.t("搜索图标", "Search icons"), text: $query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                    .deskSearchRegion()
            }
            if let item = matches.first(where: { $0.id == selected }) ?? matches.first {
                HStack(spacing: 14) {
                    icon(item, size: 26).frame(width: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.id).deskFont(.headline)
                        Text(verbatim: folders ? "FolderGlyph(name: \"\(item.key)\")" : "Image(deskIcon: \"\(item.key)\")")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }.deskSelectableText()
                }.sheetInset()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                    ForEach(matches) { glyph in
                        Button { selected = glyph.id } label: {
                            VStack(spacing: 8) {
                                icon(glyph, size: 19)
                                Text(verbatim: glyph.id).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 62)
                            .railSurface(selected: item.id == glyph.id)
                        }
                        .buttonStyle(.plain).deskHandCursor().deskTooltip(glyph.id)
                        .accessibilityAddTraits(item.id == glyph.id ? .isSelected : [])
                    }
                }
            } else {
                Text(app.t("没有匹配的图标", "No matching icons"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .onChange(of: folders) { _, _ in
            selected = nil
            query = ""
        }
    }

    @ViewBuilder private func icon(_ glyph: Glyph, size: CGFloat) -> some View {
        if folders {
            FolderGlyph(name: glyph.key, size: size)
        } else {
            Image(deskIcon: glyph.key).font(.system(size: size))
        }
    }
}
