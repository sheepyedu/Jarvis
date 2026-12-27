import SwiftUI

/// Only provider-owned login status or narrowly scoped environment variables inherited by this app.
/// No shell startup scripts, credential files, other processes or unrelated Keychain items are scanned.
enum WorkLoginScope {
    static func values(_ tool: String, in env: [String: String]) -> [String: String] {
        var allowed = [String]()
        switch tool {
        case "codex":
            allowed = ["CODEX_HOME"]
        case "claude":
            allowed = ["CLAUDE_CONFIG_DIR", "ANTHROPIC_MODEL"]
            if let endpoint = env["ANTHROPIC_BASE_URL"] {
                guard safeOrigin(endpoint) else { return [:] }
                allowed.append("ANTHROPIC_BASE_URL")
            }
            allowed += ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"]
        case "dsh":
            allowed = ["DEEPSEEK_API_KEY"]
            if env["DSH_HOME"]?.hasPrefix("/") == true {allowed.append("DSH_HOME")}
        case "agy": allowed = ["GEMINI_CLI_HOME"]
        default: break
        }
        return env.filter { allowed.contains($0.key) && !$0.value.isEmpty }
    }
    private static func safeOrigin(_ value: String) -> Bool {
        guard let c = URLComponents(string: value), c.scheme == "https", c.host?.isEmpty == false, c.user == nil,
            c.password == nil, c.query == nil, c.fragment == nil
        else { return false }
        return c.url != nil
    }
    static func inheritedAPI(_ env: [String: String]) -> ConnectorAI? {
        guard let key = env["OPENAI_API_KEY"], !key.isEmpty else { return nil }
        let endpoint = env["OPENAI_BASE_URL"] ?? "https://api.openai.com/v1"
        let value = ConnectorAI(url: endpoint, model: env["OPENAI_MODEL"] ?? "gpt-6.3-astra", key: key)
        return value.valid ? value : nil
    }
    static func workArgs(_ args: [String], endpoint: ConnectorAI) -> [String] {
        let flags = [
            "model_provider=\"jarvis_work\"", "model_providers.jarvis_work.name=\"Jarvis Work\"",
            "model_providers.jarvis_work.base_url=\"\(endpoint.url)\"",
            "model_providers.jarvis_work.wire_api=\"responses\"",
            "model_providers.jarvis_work.env_key=\"JARVIS_WORK_API_KEY\"",
            "shell_environment_policy.exclude=[\"JARVIS_WORK_API_KEY\"]",
        ]
        return args + flags.flatMap { ["-c", $0] }
    }
}

@MainActor final class WorkDiscovery: ObservableObject {
    static let shared = WorkDiscovery()
    @Published private(set) var accounts: [WorkAgent: WorkAccount] = [:]
    @Published private(set) var checking = false
    @Published private(set) var orca = false
    @Published var claudeLimits:[WorkLimit] = []
    @Published var consumption:ClaudeConsumption.Report?
    static var countUsage:Bool { WorkMemoryGrant.enabled.contains("claude") || UserDefaults.standard.bool(forKey:"jarvis.claude.usageOnly") }
    @Published var lastRefresh:Date?
    func receiveClaudeLimit(id:String,remaining:Double,reset:Date) {
        let minutes = id.contains("seven_day") ? 10080 : id.contains("five_hour") ? 300 : 0
        claudeLimits.removeAll { $0.id == id || ($0.reset ?? .distantFuture) < Date() }
        claudeLimits.append(WorkLimit(id:id,remaining:remaining,minutes:minutes,reset:reset))
    }
    private var started = false
    func start() {
        #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST && !JARVIS_ASSISTANT_FIXTURE
            guard !started else { return }
            started = true
            // Discovery is filesystem-only. Do not start every provider's keychain client.
            orca = OrcaConsent.allowed && WorkBridge.resolve("orca") != nil
        #endif
    }
    func refresh() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        consumption=nil
        accounts.removeAll()
        claudeLimits=[]
        if Self.countUsage {
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
            let total = await Task.detached(priority:.utility) { ClaudeConsumption.report(root:root,now:Date()) }.value
            if !Task.isCancelled,Self.countUsage { consumption=total }
        }
        lastRefresh = Date()
        orca = OrcaConsent.allowed && WorkBridge.resolve("orca") != nil
        await withTaskGroup(of: (WorkAgent, WorkAccount).self) { group in
            for agent in WorkAgent.allCases {
                group.addTask { (agent, await WorkBridge.account(agent)) }
            }
            for await (agent, account) in group where !Task.isCancelled {
                adopt(account, agent)
            }
        }
    }
    func adopt(_ account: WorkAccount, _ agent: WorkAgent, defaults: UserDefaults = .standard) {
        accounts[agent] = account
        let key = "jarvis.work.options." + agent.rawValue
        if defaults.object(forKey: key) == nil, let choice = account.preferred {
            defaults.set(try? JSONEncoder().encode(choice), forKey: key)
        }
    }
    func status(_ agent: WorkAgent, en: Bool) -> String {
        guard WorkBridge.resolve(agent.command) != nil else { return en ? "Not installed" : "未安装" }
        guard let account = accounts[agent] else {
            return checking ? (en ? "Checking…" : "正在检测…") : (en ? "Check login" : "检查登录")
        }
        if agent == .dsh, let plan=account.plan { return (en ? "DSH profile · " : "本地配置 · ") + plan }
        if account.inheritedAPI { return en ? "API key available · untested" : "已有 API Key · 待验证" }
        switch account.signedIn {
        case true: return account.apiLogin ? "API Key" : (en ? "Signed in" : "已登录")
        case false: return en ? "Sign in required" : "需要登录"
        default: return en ? "Status unknown" : "状态未知"
        }
    }
}

struct WorkDiscoveryRows: View {
    @EnvironmentObject var app: JarvisStore
    @ObservedObject var discovery = WorkDiscovery.shared
    @State private var login: WorkAgent?
    var body: some View {
        VStack(spacing: 9) {
            HStack {
                Text(app.t("本机智能体 · 剩余额度", "Local agents · Remaining quota")).fontWeight(.semibold)
                if let date = discovery.lastRefresh { Text(date,style:.time).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if discovery.checking { ProgressView().controlSize(.small) }
                Button {
                    Task { await discovery.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.buttonStyle(.borderless).disabled(discovery.checking)
            }
            ForEach(WorkAgent.allCases) { agent in
                let ready = discovery.accounts[agent]?.signedIn == true && WorkBridge.resolve(agent.command) != nil
                HStack {
                    WorkBadge(agent: agent, size: 17)
                    Text(agent.title)
                    Spacer()
                    let status = discovery.status(agent, en: app.english)
                    Button {
                        login = agent
                    } label: {
                        Label(status, systemImage: ready ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(ready ? Aizuri.jade : Aizuri.secondary)
                    }.buttonStyle(.plain)
                }.help(WorkBridge.resolve(agent.command) ?? agent.command)
                if let account = discovery.accounts[agent] {
                    AgentUsageRow(agent:agent,account:account)
                }
                Divider()
            }
            HStack {
                Text("Orca")
                Spacer()
                Text(!OrcaConsent.allowed ? app.t("未连接", "Disconnected") : discovery.orca ? app.t("已找到", "Detected") : app.t("未找到", "Missing")).foregroundStyle(.secondary)
            }
        }.onAppear { discovery.start() }
            .task {
                #if !JARVIS_MEMORY_TEST && !JARVIS_PREVIEW && !JARVIS_ASSISTANT_FIXTURE
                if Date().timeIntervalSince(discovery.lastRefresh ?? .distantPast) > 60 { await discovery.refresh() }
                #endif
            }
            .sheet(item: $login, onDismiss:{ Task { await discovery.refresh() } }) {
                WorkLoginView(agent: $0).environmentObject(app)
            }
    }
}
