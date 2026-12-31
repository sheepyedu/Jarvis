import SwiftUI

private enum PreferenceCategory: CaseIterable, Identifiable {
    case general, account, voice, mobile, watch, remote, updates
    var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .account: "person.crop.circle"
        case .voice: "waveform"
        case .mobile: "iphone"
        case .watch: "applewatch"
        case .remote: "server.rack"
        case .updates: "arrow.down.circle"
        }
    }

    func title(_ english: Bool) -> String {
        switch self {
        case .general: english ? "General" : "常用"
        case .account: english ? "Profile & Account" : "个人与账户"
        case .voice: english ? "Voice" : "语音"
        case .mobile: english ? "Mobile" : "手机端"
        case .watch: "Apple Watch"
        case .remote: english ? "Remote Servers" : "远程服务器"
        case .updates: english ? "Software Update" : "软件更新"
        }
    }

    // Search by setting without creating the corresponding device or service view.
    private var keywords: String {
        switch self {
        case .general: "通用 外观 主题 跟随系统 浅色 深色 对话字号 聊天字号 字体大小 中文字体 英文字体 苹方 小米 MiSans vivo Sans PingFang SF Pro 界面语言 简体中文 系统权限 日历 通知 本机数据文件夹 appearance theme system dark light chat font size Chinese English language permissions folder"
        case .account: "个人空间 账号 头像 用户名 登录 智能体接入 额度 GitHub Codex MemoraX avatar login agent usage"
        case .voice: "音色 麦克风 语速 设备 本地 引擎 Melo microphone audio speed engine"
        case .mobile: "手机 配对 扫码 推送 证书 设备 局域网 iPhone pairing relay"
        case .watch: "手表 待办同步 私密 录音 容器 Pulse iCloud sync"
        case .remote: "远程 主机 导入 连接 SSH config host"
        case .updates: "自动下载 安装 版本 检查更新 download version"
        }
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [title(false), title(true), keywords].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

struct PreferencePane: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @Environment(\.financeAccount) private var finance
    @Environment(\.colorScheme) private var scheme
    @AppStorage(ChatTypography.key) private var chatFontSize = ChatTypography.defaultSize
    @AppStorage(DeskTypeface.chineseKey) private var chineseFont = DeskFontFamily.system
    @AppStorage(DeskTypeface.englishKey) private var englishFont = DeskFontFamily.system
    @State private var confirmingLogout = false
    @State private var account = false
    @State private var ai = false
    @State private var page: PreferenceCategory
    @State private var query = ""
    @FocusState private var searching: Bool

    init(updates: Bool = false) {
        #if JARVIS_VOICE_CHECKS
        _page = State(initialValue: .voice)
        #else
        _page = State(initialValue: updates ? .updates : RemoteHostStore.shared.openSettings ? .remote : .general)
        #endif
    }

    private var results: [PreferenceCategory] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return PreferenceCategory.allCases.filter { $0.matches(term) }
    }

    private func select(_ destination: PreferenceCategory) {
        searching = false
        query = ""
        page = destination
    }

    var body: some View {
        Group {
            #if JARVIS_VOICE_CHECKS
            detail(compact: true).padding(12).frame(width: 570)
            #else
            GeometryReader { bounds in
                let compact = bounds.size.width < 710
                let detailShape = DeskSurfaceStyle.outline(inset: 7)
                HStack(spacing: 0) {
                    if !compact {
                        sidebar.deskMeasure("设置侧栏", .region)
                    }
                    detail(compact: compact)
                        .background(DeskPalette.content(scheme), in: detailShape)
                        .overlay {
                            detailShape.strokeBorder(.primary.opacity(0.075)).allowsHitTesting(false)
                        }
                        .deskMeasure("设置内容区", .region)
                        .padding([.top, .bottom, .trailing], 7)
                        .padding(.leading, compact ? 7 : 6)
                }
            }
            .sheetBounds(width: 820, height: 598)
            .background(DeskPalette.shell(scheme))
            #endif
        }
        .onExitCommand {
            if searching && !query.isEmpty { query = "" } else { dismiss() }
        }
        .onAppear { RemoteHostStore.shared.openSettings = false }
        .deskSheet(isPresented: $ai, onDismiss: { Task { await app.loadAccount() } }) {
            ConnectorAIView().environmentObject(app)
        }
        .deskSheet(isPresented: $account, onDismiss: { Task { await app.loadAccount() } }) {
            WorkLoginView(agent: .codex)
        }
    }

    private var sidebar: some View {
        DeskPanelSidebar(title: app.t("偏好设置", "Preferences"), width: app.english ? 190 : RailLayout.panelWidth) {
            HStack(spacing: 7) {
                Image(deskIcon: "magnifyingglass").foregroundStyle(.secondary).deskTextCursor()
                TextField(app.t("搜索设置", "Search settings"), text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let first = results.first { select(first) } }
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: {
                        Image(deskIcon: "xmark.circle.fill").foregroundStyle(.secondary)
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(DeskActionStyle(subdued: true)).accessibilityLabel(app.t("清除搜索", "Clear search"))
                }
            }
            .padding(.leading, 10).padding(.trailing, query.isEmpty ? 10 : 4)
            .frame(height: 32)
            .background(.black.opacity(scheme == .dark ? 0.16 : 0.045), in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(searching ? Color.blue : Color.primary.opacity(0.06), lineWidth: searching ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle()).onTapGesture { searching = true }
            .deskSearchRegion(avoidsInitialFocus: true)
            .deskMeasure("设置搜索框", .control)
            .padding(.bottom, 6)
            DeskScrollView {
                let entries = results
                VStack(spacing: RailLayout.panelSpacing) {
                    ForEach(entries) { entry in
                        if query.isEmpty && (entry == .mobile || entry == .updates) {
                            Divider().padding(.vertical, 6)
                        }
                        DeskPanelSidebarRow(title: entry.title(app.english), icon: entry.symbol, selected: entry == page) {
                            select(entry)
                        }
                        .accessibilityIdentifier("preferences.\(entry)")
                        .deskMeasure("设置导航项", .control)
                    }
                    if entries.isEmpty {
                        Text(app.t("未找到设置项", "No settings found"))
                            .deskFont(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 16)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .deskScrollGutters(RailLayout.inset)
        }
    }

    private func detail(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if compact {
                    DeskMenu(indicator: true) {
                        ForEach(PreferenceCategory.allCases) { entry in
                            DeskMenuChoice(entry.title(app.english), selected: page == entry) { select(entry) }
                        }
                    } label: {
                        Text(page.title(app.english)).lineLimit(1)
                    }
                    .fixedSize().accessibilityLabel(app.t("设置页面", "Settings page"))
                    .accessibilityValue(page.title(app.english))
                } else {
                    Text(page.title(app.english)).deskFont(.system(size: 15, weight: .semibold))
                        .deskMeasure("设置分区标题", .label)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(deskIcon: "xmark").font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(DeskActionStyle(subdued: true))
                .accessibilityLabel(app.t("关闭", "Close"))
            }
            .padding(.leading, 18).padding(.trailing, 11).frame(height: 52)
            pageContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var pageContent: some View {
        // Voice, mobile and remote own their scroll views, including their focus and scroll targets.
        switch page {
        case .voice: VoiceSettingsView().padding(.horizontal, 16).padding(.bottom, 14)
        case .mobile: MobileSettingsView().padding(.horizontal, 16).padding(.bottom, 14)
        case .remote: RemoteSettingsView().padding(.horizontal, 16).padding(.bottom, 14)
        default:
            DeskScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch page {
                    case .general: general
                    case .account: accountSettings
                    case .watch: WatchSyncSettingsCard()
                    case .updates: UpdateControls(inSettings: true).sheetInset(16)
                    default: EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.bottom, 18)
            }
            .scrollBounceBehavior(.basedOnSize)
            .id(page)
        }
    }

    private func typefacePicker(chinese: Bool, selection: Binding<DeskFontFamily>) -> some View {
        let title = chinese ? app.t("中文字体", "Chinese font") : app.t("英文字体", "English font")
        let current = selection.wrappedValue.isInstalled ? selection.wrappedValue : .system
        let displayed = current.title(chinese: chinese, englishUI: app.english)
        return HStack {
            Text(title)
            Spacer(minLength: 4)
            DeskMenu(indicator: true) {
                ForEach(DeskFontFamily.allCases, id: \.self) { family in
                    let name = family.title(chinese: chinese, englishUI: app.english)
                    let installed = family.isInstalled
                    DeskMenuChoice(installed ? name : name + app.t("（未安装）", " (not installed)"),
                                   selected: current == family) {
                        selection.wrappedValue = family
                    }.disabled(!installed)
                }
            } label: { Text(verbatim: displayed) }
            .fixedSize().accessibilityLabel(title).accessibilityValue(displayed)
            .accessibilityIdentifier(chinese ? "preferences.chineseFont" : "preferences.englishFont")
        }
    }

    private var general: some View {
        Group {
            VStack(alignment: .leading, spacing: 14) {
                Text(app.t("外观", "Appearance")).deskFont(.headline)
                HStack(spacing: 12) {
                    ForEach(Appearance.allCases, id: \.self) { theme in
                        ThemeChoice(theme: theme, selection: $app.theme, english: app.english)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(app.t("主题", "Theme"))
                Divider()
                HStack(spacing: 14) {
                    HStack {
                        Text(app.t("界面语言", "Language"))
                        Spacer(minLength: 4)
                        DeskMenu(indicator: true) {
                            DeskMenuChoice(app.t("简体中文", "Simplified Chinese"), selected: !app.english) {
                                app.english = false
                            }
                            DeskMenuChoice("English", selected: app.english) { app.english = true }
                        } label: {
                            Text(app.t("简体中文", "English"))
                        }
                        .fixedSize().accessibilityLabel(app.t("界面语言", "Language"))
                        .accessibilityValue(app.t("简体中文", "English"))
                    }
                    Divider().frame(height: 18)
                    HStack {
                        Text(app.t("对话字号", "Chat font size"))
                        Spacer(minLength: 4)
                        DeskMenu(indicator: true) {
                            ForEach(ChatTypography.sizes, id: \.self) { size in
                                DeskMenuChoice(String(size), selected: chatFontSize == size) { chatFontSize = size }
                            }
                        } label: {
                            Text(verbatim: String(chatFontSize)).monospacedDigit()
                        }
                        .fixedSize().accessibilityIdentifier("preferences.chatFontSize")
                        .accessibilityLabel(app.t("对话字号", "Chat font size"))
                        .accessibilityValue(String(chatFontSize))
                        .deskMeasure("对话字号菜单", .control)
                    }
                }
                Divider()
                HStack(spacing: 14) {
                    typefacePicker(chinese: true, selection: $chineseFont)
                    Divider().frame(height: 18)
                    typefacePicker(chinese: false, selection: $englishFont)
                }
            }
            .sheetInset(16)
            .deskMeasure("外观设置卡片", .region)
            VStack(alignment: .leading, spacing: 12) {
                Text(app.t("本机", "This Mac")).deskFont(.headline)
                SettingsPermissionRow()
                HStack {
                    Button(app.t("本机数据文件夹", "Local data folder"), deskIcon: "folder") {
                        NSWorkspace.shared.open(ConnectorBridge.home)
                    }.deskButtonCursors(.borderless)
                    Spacer()
                    Button { select(.updates) } label: {
                        HStack(spacing: 5) {
                            Text("Jarvis  ·  " + UpdateControls.version)
                            Image(deskIcon: "chevron.right").imageScale(.small)
                        }.deskFont(.callout).foregroundStyle(.secondary)
                    }.deskButtonCursors(.plain).help(app.t("软件更新", "Software Update"))
                }
            }.sheetInset(16)
        }
    }

    private var accountSettings: some View {
        Group {
            IdentityCard()
            if let finance {
                VStack(alignment: .leading, spacing: 10) {
                    if let email = finance.email {
                        Text(app.t("MemoraX 账号", "MemoraX account")).deskFont(.headline)
                        Text(verbatim: email).foregroundStyle(.secondary).deskSelectableText()
                            .lineLimit(2).truncationMode(.middle).accessibilityIdentifier("finance.email")
                        Button(app.t("退出登录", "Sign out"), role: .destructive) { confirmingLogout = true }
                            .deskButtonCursors(.bordered).foregroundStyle(.red).accessibilityIdentifier("finance.logout")
                            .deskAlert(app.t("退出 Jarvis？", "Sign out of Jarvis?"), isPresented: $confirmingLogout) {
                                DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
                                DeskAlertButton(app.t("退出登录", "Sign out"), role: .destructive) { finance.logout() }
                            } message: {
                                Text(FinanceAccount.logoutNotice(app.english))
                            }
                    } else {
                        Label(app.t("游客模式", "Guest mode"), deskIcon: "person.crop.circle").deskFont(.headline)
                        Text(app.t("游客与登录账号共用本机数据。", "Guests and signed-in accounts share data on this Mac."))
                            .foregroundStyle(.secondary)
                        HStack {
                            if let signIn = finance.signIn {
                                Button(app.t("登录 MemoraX", "Sign in to MemoraX")) { signIn() }
                                    .deskButtonCursors(.borderedProminent).accessibilityIdentifier("finance.signIn")
                            }
                            Button(app.t("退出游客模式", "Exit guest mode")) { finance.logout() }
                                .deskButtonCursors(.bordered).accessibilityIdentifier("finance.exitGuest")
                        }
                    }
                }.sheetInset()
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        WorkBadge(agent: .codex, size: 18)
                        Text("Codex").deskFont(.headline)
                    }
                    Text(app.codexSetupStatus).foregroundStyle(.secondary)
                }
                Spacer()
                Button(app.t("智能体接入", "Agent setup")) { ai = true }.deskButtonCursors(.bordered)
                Button(app.t("账户与额度", "Account & usage")) { account = true }.deskButtonCursors(.bordered)
            }.sheetInset()
        }
    }
}

private struct ThemeChoice: View {
    let theme: Appearance
    @Binding var selection: Appearance
    let english: Bool
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let selected = selection == theme
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button {
            if !selected { selection = theme }
        } label: {
            VStack(spacing: 7) {
                preview
                    .aspectRatio(1.7, contentMode: .fit)
                    .frame(maxWidth: 150)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(.primary.opacity(hovered ? 0.35 : 0.12), lineWidth: 1)
                    }
                Text(theme.label(english))
                    .deskFont(.system(size: 12, weight: selected ? .medium : .regular))
                    .lineLimit(1).minimumScaleFactor(0.8)
                ZStack {
                    if selected {
                        Circle().fill(.blue)
                        Image(deskIcon: "checkmark").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Circle().strokeBorder(.primary.opacity(hovered ? 0.46 : 0.24), lineWidth: 1.25)
                    }
                }
                .frame(width: 17, height: 17)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(.primary.opacity(hovered ? 0.04 : 0), in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .deskButtonCursors(.plain)
        .onHover { hovered = $0 }
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityLabel(theme.label(english))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("preferences.theme.\(theme.rawValue)")
        .deskMeasure("主题选项", .control)
    }

    // Draw the same miniature in both palettes so the two halves of System line up.
    private var preview: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 136, y: size.height / 80)
            func window(dark: Bool) {
                let ink: Color = dark ? .white : .black
                func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat,
                           _ color: Color, radius: CGFloat = 2) {
                    let bounds = CGRect(x: x, y: y, width: width, height: height)
                    context.fill(Path(roundedRect: bounds, cornerRadius: radius, style: .continuous),
                                 with: .color(color))
                }
                let scheme: ColorScheme = dark ? .dark : .light
                block(0, 0, 136, 80, DeskPalette.shell(scheme), radius: 0)
                block(37, 4, 95, 72, DeskPalette.content(scheme), radius: 6)
                for x in [6, 11, 16] { block(CGFloat(x), 7, 3, 3, ink.opacity(0.32)) }
                block(5, 18, 27, 10, ink.opacity(0.10), radius: 3)
                for y in [22, 34, 46] {
                    block(8, CGFloat(y), 3, 3, ink.opacity(0.26))
                    block(14, CGFloat(y), 14, 3, ink.opacity(0.18))
                }
                block(46, 14, 32, 5, ink.opacity(0.47))
                block(46, 28, 69, 3, ink.opacity(0.18))
                block(46, 36, 56, 3, ink.opacity(0.18))
                block(46, 44, 63, 3, ink.opacity(0.18))
                block(46, 56, 77, 12, ink.opacity(0.075), radius: 4)
                block(114, 59, 6, 6, ink.opacity(0.30), radius: 3)
            }
            window(dark: theme == .dark)
            if theme == .system {
                context.clip(to: Path(CGRect(x: 68, y: 0, width: 68, height: 80)))
                window(dark: true)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct IdentityCard: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var profile = GitHubIdentity.shared
    private var display: String {
        app.userName.isEmpty ? app.t("个人空间", "Personal space") : app.userName
    }
    private var source: String {
        if let login = profile.login { return "GitHub  ·  @" + login }
        switch profile.status {
        case .loading: return app.t("正在读取 GitHub 资料…", "Loading GitHub profile…")
        case .unavailable: return app.t("检查网络和 gh 登录后刷新", "Check your network and gh sign-in")
        default: return app.t("使用 GitHub 头像和用户名", "Use GitHub photo and username")
        }
    }
    private var note: String? {
        switch profile.status {
        case .partial: return app.t("头像暂不可用，稍后可刷新。", "Avatar unavailable. Refresh to retry.")
        case .stale: return app.t("刷新失败，已保留之前的资料。", "Refresh failed. Previous profile retained.")
        case .sessionOnly: return app.t("无法保存资料，当前仅在本次运行中生效。", "Could not save the profile for the next launch.")
        case .removalFailed: return app.t("已停用，无法删除本机缓存。", "Disabled. Local cache could not be removed.")
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                IdentityAvatar(size: 45)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: display).deskFont(.system(size: 16, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(display)
                    Text(verbatim: source).deskFont(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(source)
                }
                Spacer(minLength: 1)
                if profile.enabled {
                    if profile.status == .loading {
                        ProgressView().controlSize(.small).frame(width: 30, height: 30)
                    } else if profile.status == .unavailable || profile.status == .partial || profile.status == .stale {
                        Button(app.t("重试", "Retry")) { Task { await profile.refresh() } }
                    } else {
                        ToolGlyph("arrow.clockwise", app.t("刷新本机 GitHub 资料", "Refresh GitHub profile")) {
                            Task { await profile.refresh() }
                        }
                    }
                }
                Toggle(
                    app.t("使用 GitHub 头像和用户名", "Use GitHub avatar and username"),
                    isOn: Binding(
                        get: { profile.enabled },
                        set: { value in
                            if value { Task { await profile.refresh() } } else { profile.disconnect() }
                        })
                )
                .toggleStyle(.switch).controlSize(.small).fixedSize()
                .help(
                    app.t(
                        "关闭后移除本机资料，保留 GitHub 登录和连接器",
                        "Turning off removes the local profile and keeps GitHub sign-in and connector settings."))
            }
            if let note {
                Text(note).deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(14)
            .background(
                LinearGradient(
                    colors: [.indigo.opacity(0.105), .primary.opacity(0.025), .cyan.opacity(0.05)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 19)
            )
            .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(.primary.opacity(0.08)))
    }
}

struct QuickSearch: View {
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var memory: MemoryStore
    @Environment(\.dismiss) var dismiss
    @FocusState var focus: Bool
    @State var query = ""
    private var matches: [MemoryRecord] {
        let visible = memory.records.filter { !$0.isPrivate && !$0.isFrozen }
        if query.isEmpty { return Array(visible.sorted { $0.updated > $1.updated }.prefix(5)) }
        return visible.filter { match($0.searchText(app.english)) }
    }
    func match(_ s: String) -> Bool { query.isEmpty || s.localizedCaseInsensitiveContains(query) }
    var body: some View {
        let matches = self.matches
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack {
                    Image(deskIcon: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(app.t("搜索页面、对话、待办与记忆", "Search pages, chats, to-dos and memories"), text: $query)
                        .textFieldStyle(.plain).deskFont(.title3).focused($focus)
                    if !query.isEmpty {
                        Button { query = ""; focus = true } label: {
                            Image(deskIcon: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.deskButtonCursors(.plain).accessibilityLabel(app.t("清除搜索", "Clear search"))
                    }
                }.deskSearchRegion()
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.sheetInset(10)
            DeskScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if query.isEmpty {
                        Text(app.t("功能入口", "Shortcuts")).deskFont(.headline).padding(.leading, 10)
                    }
                    ForEach(SidebarLink.core) { link in
                        if match(link.name(true) + link.name(false) + (link == .page(.jarvis) ? "Jarvis" : "")) {
                            result(link.symbol, link.name(app.english), app.t("页面", "Page")) { app.navigate(link) }
                        }
                    }
                    ForEach(MemoryCategory.allCases) { type in
                        if match(type.name(true) + type.name(false) + (type == .people ? "人脉Network" : "")) {
                            result(type.icon, type.name(app.english), app.t("记忆", "Memory")) {
                                app.navigate(.topic(type))
                            }
                        }
                    }
                    if match("资料 Materials") {
                        result("folder", app.t("资料", "Materials"), app.t("记忆", "Memory")) { app.openMaterials() }
                    }
                    if match("编辑侧边栏Edit sidebar") {
                        result("sidebar.left", app.t("编辑侧边栏", "Edit sidebar"), app.t("设置", "Settings")) {
                            app.searchDestination = .sidebar
                        }
                    }
                    if query.isEmpty {
                        Divider()
                        Text(app.t("最近记忆", "Recent memories")).deskFont(.headline).padding(.leading, 10)
                        if matches.isEmpty { Text(app.t("暂无记忆", "No recent memories")).foregroundStyle(.secondary).padding(10) }
                    } else {
                        ForEach((app.recentChats + app.archivedChats).filter { chat in
                            match(chat.title) || chat.entries.contains { match($0.text) }
                        }) { chat in
                            result(chat.archived ? "archivebox" : chat.pinned ? "pin.fill" : "bubble.left", chat.title,
                                   chat.archived ? app.t("已归档", "Archived") : app.t("聊天", "Chat")) { app.openChat(chat.id) }
                        }
                        ForEach(app.desk.todos.filter { match($0.text) }) { item in
                            result("checkmark.circle", item.text, app.t("待办", "To-do")) {
                                app.searchDestination = .todo(item.id)
                            }
                        }
                    }
                    ForEach(matches) { r in
                        result(r.category.icon, r.title, r.category.name(app.english)) { app.searchDestination = .memory(r.id) }
                    }
                    if !query.isEmpty {
                        result("sparkles", app.t("问 Jarvis · ", "Ask Jarvis · ") + query, "Jarvis") { app.ask(query) }
                    }
                }
            }.deskScrollGutters(16)
        }.padding(16).sheetBounds(width: 575, height: 440).sheetTint(app.accent).onAppear { focus = true }
    }
    private func result(_ icon: String, _ title: String, _ category: String, action: @escaping () -> Void)
        -> some View
    {
        Button {
            action()
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(deskIcon: icon).foregroundStyle(app.accent).frame(width: 20)
                Text(title).lineLimit(1)
                Spacer()
                Text(category).deskFont(.caption).foregroundStyle(.secondary)
            }.padding(10).background(.primary.opacity(0.037), in: RoundedRectangle(cornerRadius: 10))
        }.deskButtonCursors(.plain)
    }
}
