import AppKit
import Foundation
import os

enum WorkAgent: String, CaseIterable, Identifiable, Sendable, Codable {
    case codex, antigravity, claude
    static let dispatchPreference = "jarvis.work.dispatch.default"
    static func dispatchDefault(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: dispatchPreference).flatMap(Self.init(rawValue:)) ?? .codex
    }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .claude: return "Claude Code"
        }
    }
    var command: String { self == .antigravity ? "agy" : rawValue }
    var loginArguments: [String] {
        switch self {
        case .codex, .antigravity: return ["login"]
        case .claude: return ["auth", "login", "--claudeai"]
        }
    }
    var applicationIdentifier: String {
        switch self {
        case .codex: "com.openai.codex"
        case .claude: "com.anthropic.claudefordesktop"
        case .antigravity: "com.google.antigravity"
        }
    }

}

/// Passed to a single provider process. Never mutates the CLI's or macOS's permission settings.
enum WorkAccess: String, CaseIterable, Identifiable {
    case restricted, workspace, full
    var id: Self { self }

    static func options(for agent: WorkAgent) -> [Self] {
        agent == .codex ? [.restricted, .workspace, .full] : [.restricted, .full]
    }
    func label(_ agent: WorkAgent, english: Bool) -> String {
        switch self {
        case .restricted:
            if agent == .codex { return english ? "Read only" : "只读" }
            return english ? "Plan mode" : "规划模式"
        case .workspace: return english ? "Workspace write" : "工作区写入"
        case .full: return english ? "Full access" : "完全访问"
        }
    }
    var symbol: String {
        switch self {
        case .restricted: return "lock.shield"
        case .workspace: return "pencil"
        case .full: return "lock.open"
        }
    }
    func flags(for agent: WorkAgent, assistant: Bool = false) -> [String] {
        let access: WorkAccess = assistant || !Self.options(for: agent).contains(self) ? .restricted : self
        switch agent {
        case .codex:
            if access == .full { return ["--sandbox", "danger-full-access", "-c", "approval_policy=\"never\""] }
            return ["--sandbox", access == .workspace ? "workspace-write" : "read-only"]
        case .antigravity:
            if access == .full { return ["--mode", "auto", "--dangerously-skip-permissions"] }
            return ["--mode", "plan", "--sandbox"]
        case .claude:
            if access == .full { return ["--permission-mode", "bypassPermissions"] }
            return ["--permission-mode", "plan", "--tools", assistant ? "" : "Read,Grep,Glob,AskUserQuestion"]
        }
    }
}

struct WorkLimit: Identifiable, Sendable {
    let id: String
    let remaining: Double
    let minutes: Int
    let reset: Date?
    var group:String? = nil
}

struct WorkAccount: Sendable {
    var signedIn: Bool?
    var plan: String?
    var credits: String?
    var limits: [WorkLimit] = []
    var unlimited = false
    var preferred: WorkOptions?
    var apiLogin = false
    var inheritedAPI = false
}

enum WorkIssue: Error {
    case notInstalled, launch, failed, tooLarge, timeout, noAnswer, contentRestricted, authorization
}

/// A trusted, in-process policy gets only the outgoing text and read-only context.
/// Capture one chain per turn. Never hold the configuration lock across a callback.
struct ModelInputHooks: Sendable {
    enum Source: Sendable { case home, memory, workFeedback, work, desktop, dream, assistant }
    enum Field: Sendable { case prompt, goalObjective, goalHistory, toolResult }
    struct Context: Sendable {
        let source: Source
        let provider: WorkAgent
        let field: Field
        let hasImages: Bool
    }
    struct Blocked: Error {}
    typealias Hook = @Sendable (Context, String) async throws -> String?
    private struct Chain: Sendable {
        let hooks: [Hook]
        let timeout: Duration
    }
    private static let registered = OSAllocatedUnfairLock(initialState: Chain(hooks: [], timeout: .zero))

    static func install(_ hooks: [Hook], timeout: Duration = .seconds(5)) {
        registered.withLock { $0 = Chain(hooks: hooks, timeout: timeout) }
    }

    private let chain = registered.withLock { $0 }
    private let source: Source
    private let provider: WorkAgent
    private let hasImages: Bool

    init(_ source: Source, _ provider: WorkAgent, hasImages: Bool = false) {
        self.source = source
        self.provider = provider
        self.hasImages = hasImages
    }

    func apply(_ text: String, field: Field = .prompt, limit: Int = 512_000) async throws -> String {
        guard !chain.hooks.isEmpty else { return text }
        guard chain.timeout > .zero else { throw Blocked() }
        let context = Context(source: source, provider: provider, field: field, hasImages: hasImages)
        // The deadline covers the whole chain for this field. Hooks must cooperate with cancellation.
        return try await withThrowingTaskGroup(of: String.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await Task.sleep(for: chain.timeout)
                throw Blocked()
            }
            group.addTask {
                var value = text
                for hook in chain.hooks {
                    try Task.checkCancellation()
                    // Discard potentially sensitive hook errors. Never retry with raw text.
                    let next = try? await hook(context, value)
                    try Task.checkCancellation()
                    guard let next, !next.isEmpty else { throw Blocked() }
                    guard next.utf8.count <= limit else { throw WorkIssue.tooLarge }
                    value = next
                }
                return value
            }
            guard let result = try await group.next() else { throw Blocked() }
            try Task.checkCancellation()
            return result
        }
    }

    // Codex sends these fields independently of the ordinary turn prompt.
    func prepare(_ goal: GoalRequest?) async throws -> GoalRequest? {
        guard !chain.hooks.isEmpty, let goal, goal.prior == nil else { return goal }
        let objective = try await apply(goal.objective, field: .goalObjective)
        let history = goal.history.isEmpty ? "" : try await apply(goal.history, field: .goalHistory)
        return GoalRequest(objective: objective, scope: goal.scope, history: history,
                           clear: goal.clear, english: goal.english)
    }
}

/// Only fixed CLI names resolve here. No user prompts are interpolated in a shell command.
private final class WorkChild: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var reason: Error?
    private var done = false

    func abort(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        guard reason == nil, !done else { return }
        reason = error
        if process.isRunning {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.process.isRunning else { return }
                kill(self.process.processIdentifier, SIGKILL)
            }
        }
    }

    func run(
        _ path: String, _ arguments: [String], tool: String, provider: ConnectorAI?, useEnvironment: Bool,
        directory: URL, input: String,
        rpc: Bool,
        timeout: Double?, driver: WorkRPC?, acceptOrcaStatus: Bool, compactToolLog: Bool, event: (@Sendable (String) -> Void)?
    ) throws -> Data {
        let pipe = Pipe()
        let stdin = Pipe()
        let writer = stdin.fileHandleForWriting
        // A provider can reject its options or exit before consuming a long prompt.
        // Restrict SIGPIPE handling to this stream rather than the whole application.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let reader = pipe.fileHandleForReading
        defer {
            try? writer.close()
            try? reader.close()
        }
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = try provider?.route(arguments) ?? arguments
        process.currentDirectoryURL = directory
        process.standardInput = stdin
        process.standardOutput = pipe
        let dreamErrors = arguments.contains { $0.hasPrefix("mcp_servers.jarvis_dream.command=") } ? DreamErrorPipe() : nil
        if let dreamErrors { process.standardError = dreamErrors.pipe }
        else { process.standardError = FileHandle.nullDevice }
        let env = ProcessInfo.processInfo.environment
        var clean = env.filter {
            [
                "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "TERM", "SHELL", "SSH_AUTH_SOCK",
                "__CF_USER_TEXT_ENCODING",
            ].contains($0.key)
        }
        clean["PATH"] = WorkBridge.childPath(for:path)
        clean["NO_COLOR"] = "1"
        if let provider { clean["JARVIS_RESPONSES_KEY"] = provider.key }
        if provider == nil {
            clean.merge(tool == "claude" ? ClaudeLocal.environment(env) : WorkLoginScope.values(tool, in: env)) { _, scoped in scoped }
            if useEnvironment, tool == "codex", let key = WorkLoginScope.inheritedAPI(env) {
                clean["JARVIS_WORK_API_KEY"] = key.key
            }
            if driver?.useInheritedAPI == true, tool == "codex", let credentials = WorkLoginScope.inheritedAPI(env) {
                clean["JARVIS_WORK_API_KEY"] = credentials.key
                process.arguments = WorkLoginScope.workArgs(arguments, endpoint: credentials)
            }
        }
        if let root = driver?.protectedRoot {
            // File scopes are enforced outside the provider's own execution mode.
            // Deny direct access even for full-access Work. Do not retry unsandboxed.
            let home = WorkChildIsolation.canonical(root)
            guard home != "/", root.lastPathComponent != "", let childArgs = process.arguments else {
                throw WorkIssue.failed
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = WorkChildIsolation.arguments(root:root, directory:directory) + [path] + childArgs
        }
        process.environment = clean
        lock.lock()
        if let reason {
            lock.unlock()
            throw reason
        }
        do { try process.run() } catch {
            lock.unlock()
            throw WorkIssue.launch
        }
        lock.unlock()
        dreamErrors?.drain()
        // Interactive turns, including time spent waiting for input, end on
        // provider completion, explicit cancellation or transport failure.
        if let timeout {
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in self?.abort(WorkIssue.timeout) }
        }
        if let driver, driver.agent == .claude, arguments.contains("--replay-user-messages") {
            driver.openClaude(writer,line:input)
        } else if let driver, driver.agent != .claude {
            driver.open(writer)
        } else if rpc {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            let request: [String: Any] = [
                "id": 1, "method": "initialize",
                "params": [
                    "clientInfo": ["name": "jarvis_mac", "title": "Jarvis", "version": version],
                    "capabilities": [String: String](),
                ] as [String: Any],
            ]
            try writer.write(contentsOf: JSONSerialization.data(withJSONObject: request) + Data([10]))
        } else {
            // Never put the question on the process command line.
            DispatchQueue.global().async {
                try? writer.write(contentsOf: Data(input.utf8))
                try? writer.close()
            }
        }
        var aggregate = Data()
        // A timeline lookup can be large. Its result has already gone to Codex over
        // MCP. The app only needs the CLI event metadata, errors and usage totals.
        func collect(_ line:Data) throws {
            if var envelope=WorkBridge.dict(line), var item=envelope["item"] as? WorkBridge.Dict,
               item["type"] as? String=="mcp_tool_call" {
                item["arguments"]=nil
                item["result"]=nil
                envelope["item"]=item
                aggregate.append(try JSONSerialization.data(withJSONObject:envelope))
            } else {aggregate.append(line)}
            aggregate.append(10)
            guard aggregate.count<=16*1024*1024 else {throw WorkIssue.tooLarge}
        }
        var pending = Data()
        var replies = Set<Int>()
        while true {
            let incoming = reader.availableData
            if incoming.isEmpty { break }
            if driver == nil && !compactToolLog { aggregate.append(incoming) }
            if aggregate.count > 16 * 1024 * 1024 {
                abort(WorkIssue.tooLarge)
                break
            }
            if rpc || event != nil || driver != nil || compactToolLog {
                pending.append(incoming)
                if pending.count > 32 * 1024 * 1024 {
                    abort(WorkIssue.tooLarge)
                    break
                }
                while let end = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<end])
                    pending.removeSubrange(...end)
                    if compactToolLog {try collect(line)}
                    if let driver {
                        if let obj = WorkBridge.dict(line) { driver.accept(obj) }
                    } else if rpc, let json = WorkBridge.dict(line), let id = json["id"] as? Int,
                        !replies.contains(id)
                    {
                        replies.insert(id)
                        if id == 1 {
                            let next = """
                                {"method":"initialized","params":{}}
                                {"id":2,"method":"account/read","params":{"refreshToken":false}}
                                {"id":3,"method":"account/rateLimits/read","params":{}}
                                {"id":4,"method":"config/read","params":{"includeLayers":false}}
                                """
                            try writer.write(contentsOf: Data((next + "\n").utf8))
                        }
                        if replies.isSuperset(of: [2, 3, 4]) { try? writer.close() }
                    } else if let event {
                        event(String(decoding: line, as: UTF8.self))
                    }
                }
            }
        }
        if compactToolLog && !pending.isEmpty {try collect(pending)}
        if let driver, let obj = WorkBridge.dict(pending) {
            driver.accept(obj)
        } else if !pending.isEmpty {
            event?(String(decoding: pending, as: UTF8.self))
        }
        process.waitUntilExit()
        lock.lock()
        done = true
        let resultError = reason
        lock.unlock()
        if let resultError { throw resultError }
        if acceptOrcaStatus, let obj = WorkBridge.dict(aggregate), obj["ok"] as? Bool == true { return aggregate }
        if let driver, process.terminationStatus != 0 { _ = try driver.result() }
        guard process.terminationStatus == 0 else {
            if WorkBridge.flagsRestrictedContent(aggregate) { throw WorkIssue.contentRestricted }
            if WorkBridge.needsLogin(aggregate) { throw WorkIssue.authorization }
            if let dreamErrors {
                if let cause = DreamInterruption.detect(aggregate) { throw cause }
                if let cause = dreamErrors.failure() { throw cause }
            }
            if let record = WorkBridge.dict(aggregate), let failure = WorkBridge.providerFailure(record) {
                throw failure
            }
            #if JARVIS_DIAGNOSTICS
                let issues = aggregate.split(separator: 10).compactMap { WorkBridge.dict(Data($0)) }.filter {
                    ["error", "turn.failed"].contains($0["type"] as? String ?? "")
                }
                let last = issues.last ?? [:]
                let text =
                    (last["message"] as? String) ?? (last["error"] as? [String: Any])?["message"] as? String
                    ?? "unspecified"
                let info = "CLI exit \(process.terminationStatus) · \(String(text.prefix(450)))\n"
                FileHandle.standardError.write(Data(info.utf8))
            #endif
            throw WorkIssue.failed
        }
        return aggregate
    }
}

struct WorkOrcaChat: Identifiable, Sendable {
    let id: String
    let title: String
    let workspace: String
    let agent: WorkAgent
    let state: String
    var environment = "local"
    var kind = "chat"
    var route: WorkRoute { WorkRoute(environment: environment, session: "orca_session_id:" + id) }
}
struct WorkOrcaTree: Identifiable, Sendable {
    let id: String
    let title: String
}
/// Provenance for the initial message. A reply must never replay its assignment.
struct WorkOrigin: Codable, Sendable {
    let id: UUID
    let target: String?
    let paired: Bool
    init(_ launch: WorkLaunch) {
        id = launch.id
        target = launch.targetID
        paired = launch.pairedTarget == true
    }
}

struct WorkLine: Identifiable, Sendable {
    var origin: WorkOrigin? = nil
    var id = UUID()
    var sentAt:Date?=Date()
    let mine: Bool
    let text: String
    var peer: WorkPeerStamp? = nil
}

enum WorkBridge {
    typealias Dict = [String: Any]
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let paths = [
        "/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".local/bin").path, "/usr/bin", "/bin",
        "/usr/sbin", "/sbin",
    ]
    static let codexFallbackKey = "jarvis.cli.codex.fallback"
    static func executable(_ path:String) -> Bool {
        guard path.hasPrefix("/"), !path.contains(":"), !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
            FileManager.default.isExecutableFile(atPath:path) else { return false }
        let url=URL(fileURLWithPath:path).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true
    }

    // GUI launches do not normally inherit the interactive shell's PATH. Only
    // inspect known installation roots. Never evaluate shell startup scripts.
    static func managedCLI(_ name:String, home:URL, environment env:[String:String], selected:String? = nil) -> String? {
        guard ["codex","claude","agy","orca"].contains(name) else {return nil}
        if name == "codex", let selected, (selected as NSString).lastPathComponent == name,
            executable(selected) { return selected }
        let root = home.standardizedFileURL.path + "/"
        func directory(_ key:String, _ suffix:String) -> String? {
            guard let value=env[key], value.hasPrefix(root) else {return nil}
            return value + suffix
        }
        var dirs = [directory("NVM_BIN",""), directory("VOLTA_HOME","/bin"), directory("MISE_DATA_DIR","/shims"),
            directory("NPM_CONFIG_PREFIX","/bin"), directory("npm_config_prefix","/bin")].compactMap { $0 }
        dirs += [".volta/bin",".local/share/mise/shims",".npm-global/bin",".npm/bin",".asdf/shims"].map{root+$0}
        let nvm = directory("NVM_DIR","") ?? (root + ".nvm")
        let versions = nvm + "/versions/node"
        if URL(fileURLWithPath:versions).standardizedFileURL.path.hasPrefix(root),
            let names = try? FileManager.default.contentsOfDirectory(atPath:versions) {
            let installed = names.filter { $0.hasPrefix("v") && $0.dropFirst().allSatisfy { $0.isNumber || $0 == "." } }
                .sorted { $0.compare($1,options:.numeric) == .orderedDescending }
            dirs += installed.map { versions + "/" + $0 + "/bin" }
        }
        for dir in dirs {
            let path = URL(fileURLWithPath:dir).standardizedFileURL.appendingPathComponent(name).path
            guard path.hasPrefix(root), executable(path) else {continue}
            return path
        }
        return nil
    }
    static func childPath(for binary:String) -> String {
        // A version-managed npm launcher may use /usr/bin/env node.
        let dir = (binary as NSString).deletingLastPathComponent
        let useSibling = !paths.contains(dir) && executable(dir + "/node")
        return ((useSibling ? [dir] : []) + paths).joined(separator:":")
    }
    static func resolve(_ name: String) -> String? {
        #if JARVIS_ASSISTANT_FIXTURE
            #if JARVIS_WORK_TEST
                if name == "orca" {
                    return Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("mock-orca")
                        .path
                }
            #endif
            // Never fall through to a real CLI when running the isolated integration suite.
            return ["codex", "agy", "claude"].contains(name)
                ? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("mock-assistant").path
                : nil
        #else
            // Prefer the signed desktop distribution that supports Astra and MCP.
            if name == "codex" {
                for folder in ["/Applications", home.appendingPathComponent("Applications").path] {
                    for binary in ["ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                                   "Codex.app/Contents/Resources/codex"] {
                        let candidate = folder + "/" + binary
                        if executable(candidate) { return candidate }
                    }
                }
            }
            guard ["codex", "agy", "claude", "orca"].contains(name) else { return nil }
            if let path = paths.map({ $0 + "/" + name }).first(where: executable) {return path}
            return managedCLI(name,home:home,environment:ProcessInfo.processInfo.environment,
                selected:UserDefaults.standard.string(forKey:codexFallbackKey))
        #endif
    }
    static func dict(_ data: Data) -> Dict? { (try? JSONSerialization.jsonObject(with: data)) as? Dict }
    static func invoke(
        _ name: String, _ args: [String], at directory: URL = home,
        input: String = "", rpc: Bool = false, timeout: Double? = 20, driver: WorkRPC? = nil,
        acceptOrcaStatus: Bool = false, assistantProvider: Bool = false, userModel: String? = nil,
        useEnvironment: Bool = false, providerTest: ConnectorAI? = nil, compactToolLog:Bool = false,
        event: (@Sendable (String) -> Void)? = nil
    ) async throws -> Data {
        if name == "orca" && !OrcaConsent.allowed { throw WorkIssue.authorization }
        guard let binary = resolve(name) else { throw WorkIssue.notInstalled }
        try Task.checkCancellation()
        let child = WorkChild()
        defer { driver?.closeQuestions() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { promise in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        var endpoint =
                            try providerTest ?? (assistantProvider && ConnectorAI.enabled ? ConnectorAI.read() : nil)
                        if let userModel, WorkOptions.valid(userModel), endpoint != nil {
                            endpoint?.model = userModel
                        }
                        let result = try child.run(
                            binary, args, tool: name,
                            provider: endpoint, useEnvironment: useEnvironment,
                            directory: directory, input: input, rpc: rpc, timeout: timeout, driver: driver,
                            acceptOrcaStatus: acceptOrcaStatus, compactToolLog:compactToolLog, event: event
                        )
                        promise.resume(returning: result)
                    } catch {
                        child.abort(error)
                        promise.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            child.abort(CancellationError())
        }
    }

    static func ask(prompt: String, agent: WorkAgent = .codex, web: Bool = false) async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Jarvis-QA-" + UUID().uuidString)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        return try await execute(prompt: prompt, agent: agent, at: dir, access: .restricted, assistant: true, web:web)
    }

    static func arguments(_ agent: WorkAgent, access: WorkAccess, assistant: Bool = false) -> [String] {
        let flags = access.flags(for: agent, assistant: assistant)
        switch agent {
        case .codex:
            var values = ["exec", "--ephemeral", "--skip-git-repo-check"] + flags + ["--json", "--color", "never"]
            if assistant {
                values +=
                    ["--ignore-user-config", "-c", "features.shell_tool=false", "-c", "web_search=\"disabled\""]
                    + JarvisModel.options
            }
            return values + ["-"]
        case .antigravity:
            return flags + ["--disable-slash-commands", "--output-format", "json", "--print"]
        case .claude:
            return ["--no-session-persistence"] + flags + ["--output-format", "json", "--print"]
        }
    }

    static func execute(
        prompt: String, agent: WorkAgent, at directory: URL, access: WorkAccess, assistant: Bool = false, web:Bool = false,
        event: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        guard !prompt.isEmpty, prompt.utf8.count <= 512_000 else { throw WorkIssue.tooLarge }
        let prompt = try await ModelInputHooks(assistant ? .assistant : .work, agent).apply(prompt)
        var command = arguments(agent, access: access, assistant: assistant)
        if assistant && web && agent == .codex, let i=command.firstIndex(of:"web_search=\"disabled\"") {
            command[i]="web_search=\"live\""
        }
        if agent == .codex && !assistant {
            command.insert(contentsOf: JarvisModel.options, at: command.count - 1)
            #if JARVIS_MEMORY_TEST
                command.insert(
                    contentsOf: [
                        "--ignore-user-config", "-c", "features.shell_tool=false", "-c", "web_search=\"disabled\"",
                    ], at: command.count - 1)
            #endif
        }
        let data = try await invoke(
            agent.command, command, at: directory,
            input: prompt + "\n", timeout: nil, event: event)
        try Task.checkCancellation()
        return try response(data, agent: agent, finalOnly: assistant)
    }

    static func diagnostics(_ data: Data) -> [String] {
        data.split(separator: 10).compactMap { line in
            guard let event = dict(Data(line)), let type = event["type"] as? String else { return nil }
            let kind = (event["item"] as? Dict)?["type"] as? String
            if type.contains("refusal") || kind == "refusal" { return "structured_refusal" }
            guard ["error", "turn.failed", "response.failed"].contains(type) else { return nil }
            return String(decoding: line, as: UTF8.self).lowercased().replacingOccurrences(of: "\\", with: "")
        }
    }
    static func flagsRestrictedContent(_ data: Data) -> Bool {
        let flags = [
            "structured_refusal", "content was flagged", "content_policy_violation", "safety_identifier_blocked",
            "safety_violation", "content_filter", "cybersecurity risk",
        ]
        return diagnostics(data).contains { line in flags.contains(where: line.contains) }
    }
    static func needsLogin(_ data: Data) -> Bool {
        let flags = [
            "unauthorized", "authentication", "invalid_api_key", "login required", "not logged in", "not authorized",
            "access denied", "permission denied", "401 unauthorized", "403 forbidden",
        ]
        return diagnostics(data).contains { line in
            flags.contains(where: line.contains)
                || line.range(
                    of: #""(?:status|status_code|code)"\s*:\s*"?(?:401|403)\b"#, options: .regularExpression) != nil
        }
    }
    // Claude and Antigravity can return a structured failure even on a zero process exit.
    // Inspect only error fields so normal assistant text cannot masquerade as a failure.
    static func providerFailure(_ record: Dict) -> WorkIssue? {
        let status = (record["status"] as? String ?? "").lowercased()
        let subtype = (record["subtype"] as? String ?? "").lowercased()
        let hasError =
            record["is_error"] as? Bool == true || subtype.hasPrefix("error")
            || ((record["error"] as? String)?.isEmpty == false || (record["error"] as? Dict)?.isEmpty == false)
            || ["error", "failed", "failure", "refused", "cancelled", "canceled", "unauthorized"].contains(status)
        guard hasError else { return nil }
        let payload: Dict = ["type": "error", "error": record]
        if let bytes = try? JSONSerialization.data(withJSONObject: payload) {
            if flagsRestrictedContent(bytes) || status == "refused" { return .contentRestricted }
            if needsLogin(bytes) { return .authorization }
        }
        return .failed
    }
    static func response(_ data: Data, agent: WorkAgent, finalOnly: Bool = false) throws -> String {
        var messages: [String] = []
        switch agent {
        case .codex:
            for row in data.split(separator: 10) {
                guard let object = dict(Data(row)) else { continue }
                if ["turn.failed", "response.failed"].contains(object["type"] as? String ?? "") {
                    if flagsRestrictedContent(data) { throw WorkIssue.contentRestricted }
                    throw needsLogin(data) ? WorkIssue.authorization : WorkIssue.failed
                }
                if object["type"] as? String == "item.completed", let item = object["item"] as? Dict,
                    item["type"] as? String == "agent_message", let text = item["text"] as? String
                {
                    messages.append(text)
                }
            }
        case .claude, .antigravity:
            guard let object = dict(data) else { throw WorkIssue.failed }
            if let failure = providerFailure(object) { throw failure }
            let output = object[agent == .claude ? "result" : "response"]
            guard let text = output as? String else { throw WorkIssue.noAnswer }
            messages.append(text)
        }
        let reply = (finalOnly ? Array(messages.suffix(1)) : messages).joined(separator: "\n\n").trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { throw WorkIssue.noAnswer }
        return reply
    }

    static func codexAccount(_ data: Data) -> WorkAccount {
        var account = WorkAccount()
        for line in data.split(separator: 10) {
            guard let object = dict(Data(line)), let result = object["result"] as? Dict else { continue }
            if object["id"] as? Int == 2 {
                let user = result["account"] as? Dict
                account.signedIn = user != nil
                account.apiLogin = (user?["type"] as? String)?.lowercased() == "apikey"
                account.plan = (user?["planType"] as? String ?? user?["type"] as? String)?.capitalized
            }
            if object["id"] as? Int == 4, let config = result["config"] as? Dict,
                let model = config["model"] as? String, WorkOptions.valid(model)
            {
                let effort = config["model_reasoning_effort"] as? String ?? "high"
                let tier = config["service_tier"] as? String ?? ""
                account.preferred = .init(
                    model: model, effort: WorkOptions.valid(effort) ? effort : "high",
                    tier: WorkOptions.valid(tier) && tier != "default" ? tier : "")
            }
            if object["id"] as? Int == 3, let quota = result["rateLimits"] as? Dict {
                let credits = quota["credits"] as? Dict
                account.credits = credits?["balance"] as? String
                account.unlimited = credits?["unlimited"] as? Bool ?? false
                for id in ["primary", "secondary"] {
                    guard let window = quota[id] as? Dict, let percent = window["usedPercent"] as? Double else {
                        continue
                    }
                    let reset = (window["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
                    account.limits.append(
                        WorkLimit(
                            id: id, remaining: min(1, max(0, 1 - percent / 100)),
                            minutes: window["windowDurationMins"] as? Int ?? 0, reset: reset))
                }
            }
        }
        return account
    }

    static func account(_ agent: WorkAgent) async -> WorkAccount {
        guard resolve(agent.command) != nil else { return WorkAccount() }
        do {
            switch agent {
            case .codex:
                let data = try await invoke("codex", ["app-server", "--listen", "stdio://"], rpc: true)
                var status = codexAccount(data)
                if status.signedIn == false,
                    let inherited = WorkLoginScope.inheritedAPI(ProcessInfo.processInfo.environment)
                {
                    status.inheritedAPI = true
                    status.preferred = .init(model: inherited.model, effort: "high", tier: "")
                }
                return status
            case .claude:
                if ClaudeLocal.apiConfigured {return WorkAccount(signedIn:true,plan:"API",apiLogin:true)}
                let data = try await invoke("claude", ["auth", "status", "--json"])
                let object = dict(data)
                return WorkAccount(
                    signedIn: object?["loggedIn"] as? Bool,
                    plan: (object?["subscriptionType"] as? String)?.capitalized,
                    apiLogin: (object?["authMethod"] as? String)?.lowercased().contains("api") == true)
            case .antigravity:
                let data = try await invoke("agy", ["usage", "--json"])
                let object = dict(data)
                var result = WorkAccount(signedIn: (object?["status"] as? String) == "SUCCESS")
                let usage = (object?["command"] as? Dict)?["data"] as? Dict
                let groups = usage?["groups"] as? [Dict] ?? []
                for group in groups {
                    for bucket in group["buckets"] as? [Dict] ?? [] {
                        guard let id = bucket["id"] as? String, let fraction = bucket["remaining_fraction"] as? Double
                        else { continue }
                        let minutes =
                            ["weekly": 10080, "5h": 300, "daily": 1440][bucket["window"] as? String ?? ""] ?? 0
                        let reset = (bucket["reset_time"] as? String).flatMap {
                            ISO8601DateFormatter().date(from: $0)
                        }
                        result.limits.append(
                            WorkLimit(id: id, remaining: max(0, min(1, fraction)), minutes: minutes, reset: reset,group:group["name"] as? String))
                    }
                }
                return result
            }
        } catch {
            if Task.isCancelled { return WorkAccount() }
            if agent == .codex, (try? await invoke("codex", ["login", "status"])) != nil {
                return WorkAccount(signedIn: true)
            }
            if agent == .antigravity, (try? await invoke("agy", ["login", "--status"])) != nil {
                return WorkAccount(signedIn: true)
            }
            return WorkAccount()
        }
    }

    static func orca(_ args: [String], environment: String = "local", wait: Bool = false) async throws -> Dict {
        let data = try await invoke(
            "orca", args + ["--environment", environment, "--json"], timeout: 30, acceptOrcaStatus: wait)
        guard OrcaConsent.allowed,!Task.isCancelled else {throw WorkIssue.authorization}
        guard let response = dict(data), response["ok"] as? Bool == true,
            let result = response["result"] as? Dict
        else { throw WorkIssue.failed }
        return result
    }

    static func chats(_ host: String = "local") async throws -> [WorkOrcaChat] {
        let result = try await orca(["agent", "list"], environment: host)
        return (result["agents"] as? [Dict] ?? []).sorted {
            (($0["updatedAt"] as? NSNumber)?.doubleValue ?? 0) > (($1["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
        }.compactMap { row in
            guard ["chat", "terminal"].contains(row["kind"] as? String ?? ""),
                let id = row["orcaSessionId"] as? String,
                let agent = WorkAgent(rawValue: row["agent"] as? String ?? "")
            else { return nil }
            return WorkOrcaChat(
                id: id, title: row["title"] as? String ?? agent.title, workspace: row["workspace"] as? String ?? "",
                agent: agent, state: row["state"] as? String ?? "", environment: host,
                kind: row["kind"] as? String ?? "chat")
        }
    }

    static func trees(_ host: String = "local") async throws -> [WorkOrcaTree] {
        let result = try await orca(["worktree", "list"], environment: host)
        return (result["worktrees"] as? [Dict] ?? []).compactMap { row in
            guard row["isArchived"] as? Bool != true,
                let id = row["id"] as? String, let name = row["displayName"] as? String
            else { return nil }
            return WorkOrcaTree(id: id, title: name)
        }
    }

    static func history(_ chat: WorkOrcaChat) async throws -> [WorkLine] {
        try await history(chat.route,expectedKind:chat.kind)
    }
    static func history(_ route: WorkRoute,expectedKind:String="chat") async throws -> [WorkLine] {
        guard route.external else { throw WorkIssue.failed }
        let result = try await orca(
            ["agent", "read", route.session, "--limit", "100"], environment: route.environment)
        guard let native=result["orcaSessionId"] as? String, route.session=="orca_session_id:"+native,
              result["kind"] as? String==expectedKind else {throw WorkIssue.authorization}
        return (result["entries"] as? [Dict] ?? []).compactMap { row in
            guard let role = row["role"] as? String, ["user", "assistant"].contains(role),
                let text = row["text"] as? String, !text.isEmpty
            else { return nil }
            return WorkLine(mine: role == "user", text: text)
        }
    }

    /// A new empty chat is addressable by ID before it appears in agent list.
    /// Check the native receipt directly. Never launch twice to compensate for indexing lag.
    static func newChat(_ tree:WorkOrcaTree, agent:WorkAgent, host:String) async throws -> WorkOrcaChat {
        guard OrcaConsent.allowed, let id = try await launch(tree,agent:agent,cli:false,host:host,focus:false),
              !id.isEmpty, id.utf8.count < 200 else {throw WorkIssue.noAnswer}
        let chat = WorkOrcaChat(id:id,title:agent.title,workspace:tree.title,agent:agent,state:"idle",environment:host)
        for _ in 0..<6 {
            guard OrcaConsent.allowed,!Task.isCancelled else {throw WorkIssue.authorization}
            if let data = try? await orca(["agent","read",chat.route.session,"--limit","1"],environment:host),
               data["orcaSessionId"] as? String == id,data["kind"] as? String == "chat",
               data["agent"] as? String == agent.rawValue {
                return chat
            }
            try await Task.sleep(for:.milliseconds(350))
        }
        throw WorkIssue.noAnswer
    }
    @discardableResult static func launch(
        _ tree: WorkOrcaTree, agent: WorkAgent, cli: Bool, host: String = "local", options: WorkOptions? = nil, focus: Bool = true
    ) async throws -> String? {
        var args = [
            "agent", "launch", "--agent", agent.rawValue, "--worktree", "id:" + tree.id, "--surface",
            cli ? "terminal" : "chat",
        ]
        if focus {args.append("--focus")}
        if let options {
            if !options.model.isEmpty { args += ["--model", options.model] }
            if !options.effort.isEmpty { args += ["--effort", options.effort] }
        }
        let result = try await orca(args, environment: host)
        guard let outcome = result["outcome"] as? Dict, outcome["kind"] as? String == "structured" else { return nil }
        return outcome["sessionId"] as? String
    }
}

enum WorkChildIsolation {
    static func canonical(_ root:URL) -> String {
        // Foundation collapses /private/var back to /var when constructing file URLs.
        if let pointer = realpath(root.path, nil) {
            defer { free(pointer) }
            return String(cString:pointer)
        }
        if root.path == "/" { return "/" }
        let parent = canonical(root.deletingLastPathComponent())
        return (parent as NSString).appendingPathComponent(root.lastPathComponent)
    }
    static func arguments(root:URL, directory:URL)->[String] {
        let store = canonical(root)
        let workspace = store + "/Workspace"
        let cwd = canonical(directory)
        var args = ["-D","JARVIS_STORE=" + store]
        var policy = profile
        if store != "/", (cwd == workspace || cwd.hasPrefix(workspace+"/")),
           canonical(root.appendingPathComponent("Workspace")) == workspace {
            args += ["-D","JARVIS_WORKSPACE=" + workspace]
            policy += "\n(allow file-read* file-write* (subpath (param \"JARVIS_WORKSPACE\")))"
        }
        return args + ["-p",policy]
    }
    static let profile = """
            (version 1)
            (allow default)
            (deny file-read* file-write* (subpath (param "JARVIS_STORE")))
            (deny file-read* file-write* (regex #"/Jarvis Backups(/|$)"))
            (deny file-read* file-write* (regex #"/Jarvis-(Dream|Memory|Assistant)-[^/]+(/|$)"))
            """
}
