import LocalAuthentication
import Security
import SwiftUI

/// A single atomic Keychain record binds the key to the endpoint. Never reuse a key after editing the host.
struct ConnectorAI: Codable, Sendable {
    var url: String
    var model: String
    var key: String
    static let enabledKey = "jarvis.assistant.useResponses.v1"
    static var enabled: Bool {
        #if JARVIS_MEMORY_TEST || JARVIS_PREVIEW || JARVIS_SANDBOX
            return false
        #else
            return UserDefaults.standard.bool(forKey: enabledKey)
        #endif
    }
    // Only an existing configured profile can claim the legacy account. A fresh
    // installation must never update or delete a frozen profile's API key.
    private static let accountKey = "jarvis.assistant.keychainAccount"
    static func account(in defaults: UserDefaults) -> String? {
        if let id = defaults.string(forKey: accountKey), UUID(uuidString: id) != nil { return id }
        return defaults.bool(forKey: enabledKey) && defaults.string(forKey: "jarvis.assistant.url") != nil ? "default" : nil
    }
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.jarvis.assistant.responses", kSecAttrAccount as String: account,
        ]
    }
    var valid: Bool {
        guard let components = URLComponents(string: url), components.scheme == "https", let host = components.host,
            !host.isEmpty, components.user == nil, components.password == nil, components.query == nil,
            components.fragment == nil, components.url != nil
        else { return false }
        return url.range(
            of: #"^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$"#, options: .regularExpression) != nil
            && model.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_./:-]{0,127}$"#, options: .regularExpression) != nil
            && !key.isEmpty && key.utf8.count < 4096 && key.utf8.allSatisfy { (33...126).contains($0) }
    }
    private static func silentQuery(_ account: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var q = query(account)
        q[kSecUseAuthenticationContext as String] = context
        return q
    }
    func save() throws {
        #if JARVIS_SANDBOX
        throw WorkIssue.authorization
        #else
        guard valid else { throw WorkIssue.authorization }
        let account = Self.account(in: .standard) ?? UUID().uuidString
        let changes = [kSecValueData as String: try JSONEncoder().encode(self)]
        var status = SecItemUpdate(Self.silentQuery(account) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.query(account).merging(changes) { _, v in v } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WorkIssue.authorization }
        if account != "default" { UserDefaults.standard.set(account, forKey: Self.accountKey) }
        UserDefaults.standard.set(url, forKey: "jarvis.assistant.url")
        UserDefaults.standard.set(model, forKey: "jarvis.assistant.model")
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        #endif
    }
    static func remove() throws {
        #if JARVIS_SANDBOX
        throw WorkIssue.authorization
        #else
        if let account = account(in: .standard) {
            let status = SecItemDelete(silentQuery(account) as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw WorkIssue.authorization }
        }
        UserDefaults.standard.removeObject(forKey: accountKey)
        UserDefaults.standard.set(false, forKey: enabledKey)
        UserDefaults.standard.removeObject(forKey: "jarvis.assistant.url")
        UserDefaults.standard.removeObject(forKey: "jarvis.assistant.model")
        #endif
    }
    static func read() throws -> Self {
        #if JARVIS_SANDBOX
        throw WorkIssue.authorization
        #else
        guard let account = account(in: .standard) else { throw WorkIssue.authorization }
        var q = silentQuery(account)
        q[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess, let bytes = data as? Data,
            let c = try? JSONDecoder().decode(Self.self, from: bytes), c.valid
        else { throw WorkIssue.authorization }
        return c
        #endif
    }
    func route(_ args: [String]) throws -> [String] {
        guard valid else { throw WorkIssue.authorization }
        var values = args
        let provider = [
            "model_provider=\"jarvis_api\"", "model_providers.jarvis_api.name=\"MemoraX Work API\"",
            "model_providers.jarvis_api.base_url=\"\(url)\"", "model_providers.jarvis_api.wire_api=\"responses\"",
            "model_providers.jarvis_api.env_key=\"JARVIS_RESPONSES_KEY\"",
            "shell_environment_policy.exclude=[\"JARVIS_RESPONSES_KEY\"]",
        ]
        if args == WorkRPC.arguments { return args + provider.flatMap { ["-c", $0] } }
        guard args.first == "exec", args.last == "-", args.contains("--ignore-user-config"),
            let i = args.firstIndex(of: "--model"), i + 1 < args.count
        else { throw WorkIssue.authorization }
        values[i + 1] = model
        values.insert(contentsOf: provider.flatMap { ["-c", $0] }, at: values.count - 1)
        return values
    }
}

extension JarvisStore {
    var codexSetupStatus: String {
        guard WorkBridge.resolve("codex") != nil else {
            return t("缺少 Codex CLI · 可继续查看本地资料", "Codex CLI missing · Local materials available")
        }
        if ConnectorAI.enabled { return t("已配置 Responses API", "Responses API configured") }
        if account?.inheritedAPI == true { return t("检测到 API Key · 待验证", "API key detected · Untested") }
        if account?.signedIn == true { return t("已登录 · 可开始对话", "Signed in · Ready to chat") }
        return t("请登录 Codex 或配置 API", "Sign in to Codex or configure the API")
    }
}

struct ConnectorAIView: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.deskDismiss) var dismiss
    @State var url = "https://api.openai.com/v1"
    @State var model = "gpt-6.3-astra"
    @State var key = ""
    @State var status = ""
    @State var approved = false
    @State var tested = false
    @State var busy = false
    @State var remove = false
    @AppStorage(WorkBridge.codexFallbackKey) private var fallbackCLI = ""
    private func chooseCLI() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.showsHiddenFiles = true
        panel.message = t("请选择可信的 codex 可执行文件。它将处理请求和 API 凭据。","Choose a trusted codex executable. It will handle requests and API credentials.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.lastPathComponent == "codex", WorkBridge.executable(url.path) else {
            status = t("请选择名为 codex 的可执行文件。","Select an executable named codex.")
            return
        }
        fallbackCLI = url.path
    }
    var config: ConnectorAI { ConnectorAI(url: url, model: model, key: key) }
    func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    func test() {
        #if JARVIS_SANDBOX
        if SandboxRuntime.enabled {
            status = t("测试环境不访问外部 API 或系统钥匙串。", "External API and system Keychain access are disabled in this test world.")
            return
        }
        #endif
        let candidate = config
        busy = true
        tested = false
        status = t("正在检查 CLI 与模型…", "Testing CLI and model…")
        Task {
            defer { busy = false }
            do {
                let args = WorkBridge.arguments(.codex, access: .restricted, assistant: true)
                #if JARVIS_SANDBOX
                let temp = SandboxRuntime.scratchDirectory.appendingPathComponent(UUID().uuidString)
                #else
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                #endif
                try FileManager.default.createDirectory(
                    at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: temp) }
                let data = try await WorkBridge.invoke(
                    "codex", args, at: temp, input: "Reply with the single word OK. Do not use tools.\n", timeout: 90,
                    providerTest: candidate)
                let reply = try WorkBridge.response(data, agent: .codex, finalOnly: true)
                guard reply.trimmingCharacters(in: .whitespacesAndNewlines) == "OK" else { throw WorkIssue.failed }
                tested = true
                status = t("模型已回复。此测试不验证工具调用或音频。", "Model replied. Tools and audio were not tested.")
            } catch {
                status = t(
                    "测试未通过。检查 CLI、地址、密钥、模型权限及 Responses 流式支持。",
                    "Check CLI, endpoint, credentials, model and streaming Responses support.")
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SheetHeading(t("智能体接入","Agent setup"), "sparkles", tone: .indigo)
                Spacer()
                DeskPanelClose(t("关闭", "Close")) { dismiss() }
            }
            DeskScrollView {
            VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("Dreaming",deskIcon:"moon.stars")
                Spacer()
                WorkBadge(agent:.codex,size:19)
                Text("Codex").fontWeight(.medium)
            }
            Divider()
            WorkDiscoveryRows()
            Divider()
            Text(t("首页与 Dreaming","Home & Dreaming")).deskFont(.headline)
            Text(app.codexSetupStatus).foregroundStyle(.secondary)
            Text(
                t(
                    "两种方式均需 Codex CLI。模型调用和接入测试可能产生费用，请向服务商确认试用期限、额度及计费规则。",
                    "Both modes require Codex CLI. Model calls and tests may incur charges. Check trial terms, quota and pricing with your provider.")
            ).deskFont(.callout).foregroundStyle(.secondary)
            Divider()
            if WorkBridge.resolve("codex") == nil || !fallbackCLI.isEmpty {
                VStack(alignment:.leading, spacing:6) {
                    if WorkBridge.resolve("codex") == nil {
                        Text(t("未找到 Codex CLI。请先安装，或选择本机已有的可执行文件。仅填写 API Key 无法运行首页和 Dreaming。",
                               "Codex CLI wasn’t found. Install it or select a local executable. Home and Dreaming need it even with an API key."))
                            .fixedSize(horizontal:false, vertical:true).foregroundStyle(.orange)
                    }
                    HStack {
                        Button(t("选择 Codex CLI…","Choose Codex CLI…")) { chooseCLI() }
                        if !fallbackCLI.isEmpty {
                            Text(fallbackCLI).deskFont(.caption).lineLimit(1).truncationMode(.middle).help(fallbackCLI)
                            Button(t("恢复自动查找","Use automatic discovery")) { fallbackCLI = "" }
                        }
                    }.deskActionGroup()
                }.onChange(of:fallbackCLI) { _,_ in
                    tested = false; approved = false; status = ""
                    Task { await WorkDiscovery.shared.refresh() }
                }
            }
            Text(t("可选 · Responses API", "Optional · Responses API")).deskFont(.headline)
            Grid(alignment: .leading, verticalSpacing: 9) {
                GridRow {
                    Text("Base URL")
                    TextField("https://api.openai.com/v1", text: $url)
                }
                GridRow {
                    Text("Model ID")
                    TextField("Model ID", text: $model)
                }
                GridRow {
                    Text("API Key")
                    SecureField(t("更改时须重新填写", "Required for changes"), text: $key)
                }
            }.textFieldStyle(.roundedBorder)
            Text(
                t(
                    "测试会向所填地址发送一条简短请求，可能计费。启用后，首页和自动整理会将所需的个人资料与工具结果发给该服务商。密钥保存在本机钥匙串。",
                    "Testing sends a short request and may incur charges. Once enabled, Home and automated reviews send relevant personal data and tool results to this provider. Key stored in Keychain."
                )
            ).deskFont(.callout).fixedSize(horizontal: false, vertical: true)
            Toggle(t("我已核对服务地址并同意上述数据使用", "I verified this endpoint and agree to this use"), isOn: $approved)
            if !status.isEmpty { Text(status).deskFont(.callout) }
            HStack {
                if ConnectorAI.enabled { Button(t("恢复本机登录", "Use local login")) { remove = true } }
                Spacer()
                Button(t("测试连接", "Test")) { test() }.disabled(
                    !approved || !config.valid || WorkBridge.resolve("codex") == nil)
                Button(t("保存并启用", "Enable")) {
                    do {
                        try config.save()
                        key = ""
                        dismiss()
                    } catch { status = t("钥匙串写入失败", "Keychain write failed") }
                }.buttonStyle(.deskPrimary).disabled(!tested || !approved)
            }.deskActionGroup()
            }.padding(.trailing,8)
            }.deskSheetScroll(.top)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 590, height: 598).disabled(busy).interactiveDismissDisabled(busy)
            .onChange(of: [url, model, key]) { _, _ in
                tested = false
                approved = false
                status = ""
            }
            .onAppear {
                if ConnectorAI.enabled {
                    url = UserDefaults.standard.string(forKey: "jarvis.assistant.url") ?? ""
                    model = UserDefaults.standard.string(forKey: "jarvis.assistant.model") ?? ""
                }
            }
            .deskAlert(t("删除 API 配置并恢复本机登录？", "Delete profile and use local login?"), isPresented: $remove) {
                DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
                DeskAlertButton(t("恢复", "Restore"), role: .destructive) {
                    do {
                        try ConnectorAI.remove()
                        dismiss()
                    } catch { status = t("已停用，钥匙串清除失败", "Disabled. Keychain deletion failed.") }
                }
            }
    }
}
