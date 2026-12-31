import SwiftUI

extension WorkAgent {
    func label(_: Bool) -> String { title }
}

/// Some versions of Codex are distributed as ChatGPT.app. Prefer their Codex artwork,
/// without copying any installed brand assets into the Jarvis bundle.
@MainActor enum WorkArtwork {
    private static let locations: [WorkAgent: URL] = {
        var result: [WorkAgent: URL] = [:]
        for agent in WorkAgent.allCases {
            let names: [String]
            switch agent {
            case .codex: names = ["Codex", "ChatGPT"]
            case .antigravity: names = ["Antigravity"]
            case .claude: names = ["Claude"]
            case .dsh: names = ["DeepSeek Harness"]
            }
            let paths = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
                .flatMap { dir in names.map { dir.appendingPathComponent($0 + ".app") } }
            let system = NSWorkspace.shared.urlForApplication(withBundleIdentifier: agent.applicationIdentifier)
            result[agent] = (paths + [system].compactMap { $0 }).first {
                Bundle(url: $0)?.bundleIdentifier == agent.applicationIdentifier
            }
        }
        return result
    }()

    static func source(_ agent: WorkAgent, dark: Bool) -> URL? {
        guard let app = locations[agent] else { return nil }
        if agent != .codex { return app }
        let light = "icon-codex-light.png"
        let night = "icon-codex-dark-color.png"
        for resource in dark ? [night, light] : [light, night] {
            let path = app.appendingPathComponent("Contents/Resources/" + resource)
            if FileManager.default.isReadableFile(atPath: path.path) { return path }
        }
        // On a renamed client with no separate Codex artwork, avoid substituting the ChatGPT logo.
        return app.lastPathComponent == "Codex.app" ? app : nil
    }

    private static var cache: [URL: NSImage] = [:]
    static func image(_ agent: WorkAgent, dark: Bool) -> NSImage? {
        guard let path = source(agent, dark: dark) else { return nil }
        if let old = cache[path] { return old }
        let image =
            path.pathExtension == "app" ? NSWorkspace.shared.icon(forFile: path.path) : NSImage(contentsOf: path)
        guard let image, image.isValid, let small = image.copy() as? NSImage else { return nil }
        small.size = NSSize(width: 18, height: 18)
        small.isTemplate = false
        cache[path] = small
        return small
    }
}

struct WorkBadge: View {
    let agent: WorkAgent
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let image = WorkArtwork.image(agent, dark: scheme == .dark) {
                Image(nsImage: image).renderingMode(.original).resizable().interpolation(.high)
            } else if agent == .codex {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                        .fill(scheme == .dark ? Color(white: 0.23) : .white)
                    Image(systemName: "seal.fill").resizable().scaledToFit()
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.72, green: 0.70, blue: 0.98),
                                    Color(red: 0.32, green: 0.47, blue: 0.93),
                                ], startPoint: .top, endPoint: .bottom)
                        )
                        .padding(size * 0.09)
                    Image(systemName: "chevron.right.forwardslash.chevron.left").font(
                        .system(size: size * 0.27, weight: .bold)
                    ).foregroundStyle(.white)
                }.padding(size * 0.08)
            } else {
                Image(systemName: agent == .dsh ? "water.waves" : agent == .claude ? "sunburst.fill" : "triangle.fill")
                    .font(.system(size: size * 0.43, weight: .semibold))
                    .foregroundStyle(.white).frame(width: size * 0.85, height: size * 0.85)
                    .background(
                        (agent == .dsh ? Color.blue : agent == .claude ? Color.orange : Color.teal).gradient,
                        in: RoundedRectangle(cornerRadius: size * 0.2))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

@MainActor
enum WorkTerminal {
    static func open(
        _ agent: WorkAgent, directory: URL, login: Bool, access: WorkAccess = .restricted, options: WorkOptions? = nil
    ) throws {
        if agent == .dsh && login {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier:agent.applicationIdentifier) else { throw WorkIssue.notInstalled }
            NSWorkspace.shared.openApplication(at:app,configuration:.init())
            return
        }
        guard let binary = WorkBridge.resolve(agent.command) else { throw WorkIssue.notInstalled }
        #if JARVIS_SANDBOX
        let folder = SandboxRuntime.scratchDirectory.appendingPathComponent("Jarvis-" + UUID().uuidString)
        #else
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Jarvis-" + UUID().uuidString)
        #endif
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(agent.title + ".command")
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let args = login ? agent.loginArguments : access.flags(for: agent) + (options?.flags(agent) ?? [])
        let command = agent == .dsh ? try DSHRuntime.terminal(binary,access,options ?? .standard(agent)) : ([binary]+args)
        let script = """
            #!/bin/zsh -f
            export PATH=\(quoted(WorkBridge.childPath(for:binary)))
            cd -- \(quoted(directory.path)) || exit 1
            exec \(command.map(quoted).joined(separator:" "))
            """
        guard
            FileManager.default.createFile(
                atPath: url.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700])
        else { throw WorkIssue.launch }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: .init()) { _, error in
            DispatchQueue.global().asyncAfter(deadline: .now() + (error == nil ? 20 : 0)) {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
}

struct WorkLoginView: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    let agent: WorkAgent
    var selectedModel: String = ""
    var selectedName: String? = nil
    @State private var snapshot: WorkAccount?
    @State private var busy = false
    @State private var message = false
    @State private var didOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                WorkBadge(agent: agent, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(agent.title).deskFont(.title2.bold())
                    Text(app.t("本机 CLI · 订阅用量，不含现金余额", "Local CLI · Plan usage, excluding cash balance")).deskFont(.callout).foregroundStyle(
                        .secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button {
                    dismiss()
                } label: {
                    Image(deskIcon: "xmark").frame(width: 19, height: 21)
                }
                .deskButtonCursors(.glass).buttonBorderShape(.circle).keyboardShortcut(.cancelAction)
                .accessibilityLabel(app.t("关闭", "Close"))
            }
            HStack {
                Label(
                    status, deskIcon: snapshot?.signedIn == true ? "checkmark.circle.fill" : "person.crop.circle"
                )
                .foregroundStyle(snapshot?.signedIn == true ? Color.green : Color.secondary)
                Spacer()
                if agent == .dsh, let channel = DSHRuntime.channel(for:selectedModel,name:selectedName ?? snapshot?.plan,english:app.english) {
                    Text(channel).fontWeight(.semibold).lineLimit(2)
                } else if let plan = snapshot?.plan { Text(plan).fontWeight(.semibold) }
            }
            Divider()
            if let account = snapshot {
                let limits=account.limits.filter { ($0.reset ?? .distantFuture) > Date() }
                if !limits.isEmpty {
                    DeskScrollView {
                        LazyVStack(alignment:.leading,spacing:12) {
                            ForEach(limits.indices,id:\.self) { index in
                                let item=limits[index]
                                if let heading=WorkLimit.heading(limits,at:index) {
                                    Text(verbatim:heading).deskFont(.headline).fixedSize(horizontal:false,vertical:true)
                                }
                                VStack(spacing: 7) {
                                    HStack {
                                        Text(verbatim:window(item)).fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
                                        Spacer()
                                        Text(item.remaining, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                                            .foregroundStyle(app.accent)
                                    }
                                    ProgressView(value: item.remaining).tint(app.accent)
                                    if let reset = item.reset {
                                        HStack {
                                            Text(app.t("重置", "Resets"))
                                            Text(reset, format: .dateTime.month().day().hour().minute())
                                            Spacer()
                                        }.deskFont(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }.padding(.trailing,8)
                    }.deskScrollGutters(26).frame(maxHeight:300).scrollBounceBehavior(.basedOnSize)
                }
                if account.credits != nil || account.unlimited {
                    LabeledContent(
                        app.t("可用积分", "Credits"),
                        value: account.unlimited ? app.t("不限", "Unlimited") : account.credits ?? "—")
                } else if limits.isEmpty {
                    Text(
                        app.t(
                            "CLI 未提供可用额度，可在官方客户端查看。",
                            "The CLI returned no usage data. Check the provider app for details.")
                    )
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(
                agent == .dsh ? app.t("模型来自本机 DSH 的 ACP 配置。请在 DeepSeek Harness 中管理订阅或 API 密钥。此处仅展示渠道，登录状态与额度请在官方客户端核对。", "Uses your local DSH profile. Manage your subscription or API keys in DeepSeek Harness. Provider settings do not verify authentication.") : didOpen
                    ? app.t("请在终端或浏览器中完成授权，然后刷新状态。", "Finish signing in via Terminal or your browser, then refresh.")
                    : app.t(
                        "沿用本机 CLI 配置。Claude Code 会读取你在本机设置的 API 地址和模型。选择登录后，请在终端完成授权。",
                        "Uses your local CLI settings, including the API endpoint and model configured for Claude Code. Sign-in opens in Terminal."
                    )
            )
            .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if message {
                Text(app.t("找不到所选 CLI 或无法打开终端。", "CLI unavailable or Terminal could not open.")).foregroundStyle(.red)
            }
            HStack {
                Button {
                    Task { await refresh() }
                } label: {
                    Label(app.t("刷新", "Refresh"), deskIcon: "arrow.clockwise")
                }.disabled(busy).deskButtonCursors(.glass)
                Spacer()
                Button(agent == .dsh ? app.t("打开 DSH", "Open DSH") : snapshot?.signedIn == true ? app.t("重新登录", "Sign in again") : app.t("登录", "Sign in")) {
                    do {
                        try WorkTerminal.open(agent, directory: WorkBridge.home, login: true)
                        didOpen = true
                    } catch { message = true }
                }.deskButtonCursors(.glassProminent).tint(app.accent)
                    .disabled(WorkBridge.resolve(agent.command) == nil)
            }
        }.padding(26).frame(width: 420).sheetTint(.indigo)
            .task { await refresh() }
    }
    private var status: String {
        if WorkBridge.resolve(agent.command) == nil { return app.t("未安装 CLI", "CLI not installed") }
        if agent == .dsh && snapshot?.plan != nil {return app.t("本机 DSH 配置","Local DSH profile")}
        switch snapshot?.signedIn {
        case true: return app.t("已登录", "Signed in")
        case false: return app.t("未登录", "Signed out")
        default: return busy ? app.t("正在检查", "Checking") : app.t("状态未知", "Unknown status")
        }
    }
    private func window(_ item: WorkLimit) -> String {
        let prefix =
            agent == .antigravity && item.group?.isEmpty != false ? item.id + " · " : ""
        switch item.minutes {
        case 10080: return prefix + app.t("每周剩余", "Weekly remaining")
        case 1440: return prefix + app.t("每日剩余", "Daily remaining")
        case 300: return prefix + app.t("5 小时剩余", "5-hour remaining")
        case let minutes where minutes > 0:
            return prefix + app.t("\(minutes) 分钟剩余", "\(minutes)-minute remaining")
        default: return item.id + app.t(" · 周期未提供", " · Period unavailable")
        }
    }
    private func refresh() async {
        busy = true
        let value = await WorkBridge.account(agent)
        WorkDiscovery.shared.adopt(value,agent)
        guard !Task.isCancelled else { return }
        snapshot = value
        if agent == .codex {
            app.account = value
            if didOpen && value.signedIn == true {
                DreamCompletion.loginConfirmed()
                didOpen = false
            }
        }
        busy = false
    }
}
