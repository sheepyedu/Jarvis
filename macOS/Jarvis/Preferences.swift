import SwiftUI

struct PreferencePane: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.financeAccount) private var finance
    @State private var confirmingLogout = false
    @State var account = false
    #if JARVIS_VOICE_CHECKS
    @State private var page = 1
    #else
    @State private var page = RemoteHostStore.shared.openSettings ? 2 : 0
    #endif
    @State var ai = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SheetHeading(app.t("设置", "Settings"),
                             ["gearshape", "waveform", "server.rack", "iphone", "arrow.down.circle"][page],
                             tone: app.accent)
                Spacer()
                Button(app.t("完成", "Done")) { dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            Picker(app.t("设置页面", "Settings page"), selection: $page) {
                Text(app.t("通用", "General")).tag(0)
                Text(app.t("语音", "Voice")).tag(1)
                Text(app.t("远程服务器", "Remote Servers")).tag(2)
                Text(app.t("手机端", "Mobile")).tag(3)
                Text(app.t("软件更新", "Software Update")).tag(4)
            }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity)
            if page == 1 {
                VoiceSettingsView()
            } else if page == 2 {
                RemoteSettingsView()
            } else if page == 3 {
                MobileSettingsView()
            } else {
                ScrollView {
                    Group {
                        if page == 4 { UpdateControls(inSettings: true) }
                        else { general }
                    }.padding(3).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        #if JARVIS_VOICE_CHECKS
        .padding(12).frame(width: 570)
        #else
        .padding(20).sheetBounds(width: app.english ? 644 : 578, height: 712)
        #endif
        .sheetTint(app.accent)
        .onExitCommand { dismiss() }
            .onAppear { RemoteHostStore.shared.openSettings = false }
            .sheet(isPresented: $ai, onDismiss: { Task { await app.loadAccount() } }) {
                ConnectorAIView().environmentObject(app)
            }
            .sheet(isPresented: $account, onDismiss: { Task { await app.loadAccount() } }) {
                WorkLoginView(agent: .codex)
            }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let finance {
                VStack(alignment: .leading, spacing: 10) {
                    if let email = finance.email {
                        Text(app.t("MemoraX 账号", "MemoraX account")).font(.headline)
                        Text(verbatim: email).foregroundStyle(.secondary).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle).accessibilityIdentifier("finance.email")
                        Button(app.t("退出登录", "Sign out"), role: .destructive) { confirmingLogout = true }
                            .buttonStyle(.bordered).foregroundStyle(.red).accessibilityIdentifier("finance.logout")
                            .alert(app.t("退出 Jarvis？", "Sign out of Jarvis?"), isPresented: $confirmingLogout) {
                                Button(app.t("取消", "Cancel"), role: .cancel) {}
                                Button(app.t("退出登录", "Sign out"), role: .destructive) { finance.logout() }
                            } message: {
                                Text(FinanceAccount.logoutNotice(app.english))
                            }
                    } else {
                        Label(app.t("游客模式", "Guest mode"), systemImage: "person.crop.circle").font(.headline)
                        Text(app.t("游客与登录账号共用本机数据。", "Guests and signed-in accounts share data on this Mac."))
                            .foregroundStyle(.secondary)
                        HStack {
                            if let signIn = finance.signIn {
                                Button(app.t("登录 MemoraX", "Sign in to MemoraX")) { signIn() }
                                    .buttonStyle(.borderedProminent).accessibilityIdentifier("finance.signIn")
                            }
                            Button(app.t("退出游客模式", "Exit guest mode")) { finance.logout() }
                                .buttonStyle(.bordered).accessibilityIdentifier("finance.exitGuest")
                        }
                    }
                }.sheetInset()
            }
            SettingsPermissionRow()
            IdentityCard()
            VStack(alignment: .leading, spacing: 12) {
                Text(app.t("外观", "Appearance")).font(.headline)
                HStack(spacing: 15) {
                    ForEach(Appearance.allCases, id: \.self) { theme in
                        let selected = theme == app.theme
                        Button {
                            app.theme = theme
                        } label: {
                            VStack(spacing: 7) {
                                ZStack {
                                    HStack(spacing: 0) {
                                        Rectangle().fill(theme == .dark ? Color(white: 0.16) : .white)
                                        Rectangle().fill(theme == .light ? .white : Color(white: 0.16))
                                    }
                                    HStack(spacing: 10) {
                                        RoundedRectangle(cornerRadius: 6).fill(app.accent.opacity(0.30)).frame(
                                            width: 32)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Capsule().fill(app.accent).frame(width: 30, height: 5)
                                            ForEach(0..<3, id: \.self) { _ in
                                                Capsule().fill(.gray.opacity(0.32)).frame(height: 4)
                                            }
                                        }
                                    }.padding(9)
                                }.frame(height: 72).clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12).strokeBorder(
                                            selected ? app.accent : Color.gray.opacity(0.25),
                                            lineWidth: selected ? 2 : 1))
                                Text(theme.label(app.english)).foregroundStyle(selected ? app.accent : Color.primary)
                            }
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }.sheetInset()
            VStack(spacing: 12) {
                HStack(spacing: 11) {
                    Text(app.t("强调色", "Accent color"))
                    Spacer()
                    Text(app.tone.label(app.english)).font(.caption).foregroundStyle(.secondary)
                    ForEach(Tone.allCases, id: \.self) { choice in
                        Button {
                            app.tone = choice
                        } label: {
                            Circle().fill(
                                choice == .system
                                    ? AnyShapeStyle(
                                        AngularGradient(
                                            colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)
                                    ) : AnyShapeStyle(choice.color)
                            )
                            .frame(width: 22, height: 22)
                            .overlay {
                                if choice == app.tone {
                                    Image(systemName: "checkmark").foregroundStyle(.white).font(.caption.weight(.bold))
                                        .shadow(radius: 1)
                                }
                            }
                        }.buttonStyle(.plain).help(choice.label(app.english)).accessibilityLabel(
                            choice.label(app.english)).accessibilityAddTraits(choice == app.tone ? .isSelected : [])
                    }
                }
                Divider()
                HStack {
                    Text(app.t("界面语言", "Language"))
                    Spacer()
                    Picker(app.t("界面语言", "Language"), selection: $app.english) {
                        Text(app.t("简体中文","Simplified Chinese")).tag(false)
                        Text("English").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: app.english ? 262 : 212)
                }
            }.sheetInset()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        WorkBadge(agent: .codex, size: 18)
                        Text("Codex").font(.headline)
                    }
                    Text(
                        ConnectorAI.enabled
                            ? "Responses API"
                            : app.account?.signedIn == true
                                ? app.t("已复用本机登录", "Using local sign-in")
                                : app.t("使用自己的订阅", "Use your own subscription")
                    ).foregroundStyle(.secondary)
                }
                Spacer()
                Button(app.t("智能体接入", "Agent setup")) { ai = true }.buttonStyle(.bordered)
                Button(app.t("账户与额度", "Account & usage")) { account = true }.buttonStyle(.bordered)
            }.sheetInset()
            WatchSyncSettingsCard()
            HStack {
                Button {
                    page = 4
                } label: {
                    HStack(spacing: 5) {
                        Text("Jarvis  ·  " + UpdateControls.version)
                        Image(systemName: "chevron.right").imageScale(.small)
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help(app.t("软件更新", "Software Update"))
                Spacer()
                Button(app.t("本机数据文件夹", "Local data folder"), systemImage: "folder") {
                    NSWorkspace.shared.open(ConnectorBridge.home)
                }.buttonStyle(.link)
            }
        }
    }
}

private struct IdentityCard: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var profile = GitHubIdentity.shared
    private var hasName: Bool { !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
                    Text(verbatim: display).font(.system(size: 16, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(display)
                    Text(verbatim: source).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(source)
                }
                Spacer(minLength: 1)
                if profile.enabled {
                    if profile.status == .loading {
                        ProgressView().controlSize(.small).frame(width: 30, height: 30)
                    } else {
                        ToolGlyph("arrow.clockwise", app.t("刷新本机 GitHub 资料", "Refresh GitHub profile")) {
                            Task { await profile.refresh() }
                        }
                    }
                }
                Toggle(
                    app.t("使用 GitHub 资料", "Use GitHub profile"),
                    isOn: Binding(
                        get: { profile.enabled },
                        set: { value in
                            if value { Task { await profile.refresh() } } else { profile.disconnect() }
                        })
                )
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .help(
                    app.t(
                        "关闭后移除本机资料，保留 GitHub 登录和连接器",
                        "Turning off removes the local profile and keeps GitHub sign-in and connector settings."))
            }
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text(app.t("自定义称呼", "Display name")).foregroundStyle(.secondary).font(.callout)
                Spacer()
                TextField(profile.login ?? app.t("使用系统名称", "System name"), text: $app.name)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(app.t("自定义称呼", "Display name"))
                    .padding(.horizontal, 10).padding(.trailing, hasName ? 20 : 0)
                    .frame(width: 218, height: 28)
                    .background(.background.opacity(0.62), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.075)))
                    .overlay(alignment: .trailing) {
                        if hasName {
                            Button {
                                app.name = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary).padding(.trailing, 8)
                            .accessibilityLabel(app.t("恢复自动称呼", "Restore automatic name"))
                            .help(app.t("恢复自动称呼", "Restore automatic name"))
                        }
                    }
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
    func match(_ s: String) -> Bool { query.isEmpty || s.localizedCaseInsensitiveContains(query) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(app.t("搜索页面、对话、待办与记忆", "Search pages, chats, to-dos and memories"), text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focus)
                if !query.isEmpty {
                    Button { query = ""; focus = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel(app.t("清除搜索", "Clear search"))
                }
                Button(app.t("取消", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.sheetInset(10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(SectionID.allCases) { s in
                        if match(s.title(true) + s.title(false)) {
                            result(s.icon, s.title(app.english), app.t("页面", "Page")) { app.navigate(.page(s)) }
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
                    ForEach(
                        (app.recentChats + (query.isEmpty ? [] : app.archivedChats)).filter { chat in
                            query.isEmpty || match(chat.title) || chat.entries.contains { match($0.text) }
                        }
                    ) { chat in
                        result(
                            chat.archived ? "archivebox" : chat.pinned ? "pin.fill" : "bubble.left", chat.title,
                            chat.archived ? app.t("已归档", "Archived") : app.t("聊天", "Chat")
                        ) { app.openChat(chat.id) }
                    }
                    ForEach(app.desk.todos.filter { match($0.text) }) { item in
                        result("checkmark.circle", item.text, app.t("待办", "To-do")) {
                            app.searchDestination = .todo(item.id)
                        }
                    }
                    ForEach(memory.records.filter { !$0.isPrivate && !$0.isFrozen && match($0.searchText(app.english)) }) { r in
                        result(r.category.icon, r.title, r.category.name(app.english)) { app.searchDestination = .memory(r.id) }
                    }
                    if !query.isEmpty {
                        result("sparkles", app.t("问 Jarvis · ", "Ask Jarvis · ") + query, "Jarvis") { app.ask(query) }
                    }
                }
            }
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
                Image(systemName: icon).foregroundStyle(app.accent).frame(width: 20)
                Text(title).lineLimit(1)
                Spacer()
                Text(category).font(.caption).foregroundStyle(.secondary)
            }.padding(10).background(.primary.opacity(0.037), in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
    }
}
