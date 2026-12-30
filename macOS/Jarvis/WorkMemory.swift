import Foundation

/// Saved with a conversation or background agent. A grant is minted separately for each run.
struct WorkMemoryScope: Codable, Hashable, Sendable {
    enum Mode: String, CaseIterable, Codable, Sendable {
        case work, combined, selected, off
        func title(_ en: Bool) -> String {
            switch self {
            case .work: return en ? "Work memories" : "工作记忆"
            case .combined: return en ? "All non-private" : "工作与生活（非私密）"
            case .selected: return en ? "Selected connectors" : "指定连接器"
            case .off: return en ? "Off" : "不使用记忆"
            }
        }
        var symbol: String {
            switch self {
            case .work: "briefcase"
            case .combined: "rectangle.stack.person.crop"
            case .selected: "switch.2"
            case .off: "eye.slash"
            }
        }
    }
    var mode: Mode = .work
    var sources: Set<String> = []
    static let standard = Self()
    var signature: String { ([mode.rawValue] + sources.sorted()).joined(separator: ",") }
    func contains(_ other: Self) -> Bool {
        if other.mode == .off { return true }
        if mode == .combined && other.mode == .work { return true }
        return other.mode == mode && other.sources.isSubset(of: sources)
    }
    init(mode: Mode = .work, sources: Set<String> = []) {
        self.mode = mode
        self.sources = mode == .selected ? sources : []
    }
    init?(arguments: [String: Any], enabled: Set<String>) {
        guard let mode = Mode(rawValue: arguments["memory_scope"] as? String ?? "work") else { return nil }
        let ids = arguments["memory_sources"] as? [String] ?? []
        guard arguments["memory_sources"] == nil || arguments["memory_sources"] is [String],
            Set(ids).isSubset(of: enabled), Set(ids).count == ids.count,
            mode == .selected ? !ids.isEmpty : arguments["memory_sources"] == nil
        else { return nil }
        self.init(mode: mode, sources: Set(ids))
    }

    var packet: [String: Any] {
        var out: [String: Any] = ["memory_scope": mode.rawValue]
        if mode == .selected { out["memory_sources"] = sources.sorted() }
        return out
    }

    func bounded(by limit: Self) -> Self {
        if limit.contains(self) { return self }
        if contains(limit) { return limit }
        if mode == .selected && limit.mode == .selected {
            let common = sources.intersection(limit.sources)
            if !common.isEmpty { return .init(mode: .selected, sources: common) }
        }
        return .init(mode: .off)
    }

    func permits(_ record: MemoryRecord, enabled: Set<String>) -> Bool {
        guard !record.isFrozen, !record.isPrivate, mode != .off else { return false }
        let references = record.evidenceTrail ?? []
        let ids = Set(
            references.compactMap { raw -> String? in
                let parts = raw.split(separator: "#")
                guard parts.count == 2, parts[1].count == 24, parts[1].allSatisfy(\.isHexDigit) else { return nil }
                return String(parts[0])
            })
        guard ids.isSubset(of: enabled.union(["jarvis"])) else { return false }
        switch mode {
        case .work:
            return record.memoryDomain != "mixed" && record.memoryDomain != "life" && record.taskDomain != "life"
                && record.category != .life && (record.memoryDomain == "work" || record.taskDomain == "work")
        case .combined: return true
        case .selected:
            // Free-form source labels are not authority. Only original connector rows
            // are returned in this mode, never cross-source conclusions.
            return false
        case .off: return false
        }
    }
}

@MainActor final class WorkMemoryGrant {
    static var enabled: Set<String> {
        Set(ConnectorHub.shared.items.filter(\.dreamEnabled).map(\.id))
    }
    weak var app: JarvisStore?
    let scope: WorkMemoryScope
    let issuedSources: Set<String>
    private let selection: [String: WorkSourceScope]
    let sourceKey: String
    private func validSelection(_ app: JarvisStore) -> Bool {
        let active = Self.enabled
        let selected = scope.mode == .selected ? scope.sources.intersection(active) : active
        return issuedSources == selected
            && selection == WorkSourceScope.snapshot(selected, root: app.home.deletingLastPathComponent())
    }
    let owner: UUID
    let turn: UUID
    let expiry = ContinuousClock.now + .seconds(86400)
    init(_ app: JarvisStore, scope: WorkMemoryScope, owner: UUID, turn: UUID) {
        self.app = app
        self.scope = scope
        self.owner = owner
        self.turn = turn
        let allowed = scope.mode == .off ? Set<String>() : Self.enabled
        issuedSources = scope.mode == .selected ? scope.sources.intersection(allowed) : allowed
        selection = WorkSourceScope.snapshot(issuedSources, root: app.home.deletingLastPathComponent())
        let settings = selection.map { $0.key + "=" + $0.value.signature }.sorted()
        sourceKey = StableDigest.hash(
            [scope.signature, StableDigest.profileID(app.home), app.effectiveHomeAccess.rawValue] + settings)
    }
    func search(
        _ target: String, _ query: String, _ offset: String,
        owner: UUID, turn: UUID
    ) async -> String {
        let denied = "Memory access unavailable in this grant"
        guard let app, app.effectiveHomeAccess != .selected, !app.storageProblem,
            owner == self.owner, turn == self.turn,
            expiry > .now, scope.mode != .off, query.utf8.count <= 512,
            let skip = Int(offset.isEmpty ? "0" : offset), (0...100000).contains(skip)
        else { return denied }
        guard validSelection(app) else { return denied }
        let allowed = issuedSources.intersection(Set(selection.keys))
        let result: [String: Any]
        if scope.mode == .selected {
            let candidates = scope.sources.intersection(allowed)
            if target.isEmpty { return "Allowed sources: " + candidates.sorted().joined(separator: ", ") }
            guard candidates.contains(target), app.effectiveHomeAccess == .full, !query.isEmpty else { return denied }
            let root = app.home.deletingLastPathComponent()
            let text = await Task.detached {
                let tool = MemoryTools(root: root, includePrivate: target == "wechat", sources: [target])
                let data = tool.invoke([
                    "name": "database_search",
                    "arguments": [
                        "source": target, "query": query, "offset": skip, "limit": 6,
                    ] as [String: Any],
                ])
                return Self.encode(data)
            }.value
            guard validSelection(app), expiry > .now, app.effectiveHomeAccess == .full,
                !app.storageProblem, !Task.isCancelled
            else { return denied }
            return text
        }
        guard let store = app.assistantLibrary, !store.error else { return denied }
        var rows = [[String: Any]]()
        func add(_ kind: String, _ title: String, _ body: String) {
            guard target.isEmpty || target == kind,
                query.isEmpty || title.localizedCaseInsensitiveContains(query)
                    || body.localizedCaseInsensitiveContains(query)
            else { return }
            rows.append(["category": kind, "title": String(title.prefix(200)), "text": String(body.prefix(2800))])
        }
        for record in store.modelRecords where scope.permits(record, enabled: allowed) {
            add(
                record.category.rawValue, record.title,
                record.readingBody + "\n"
                    + record.fields.keys.sorted().compactMap { record.fields[$0] }.joined(separator: "\n"))
        }
        for todo in app.desk.todos
        where todo.privateTaskID == nil && (scope.mode == .combined || todo.taskDomain == "work") {
            add("todos", todo.text, todo.finished == nil ? "open" : "completed")
        }
        result = [
            "items": Array(rows.dropFirst(skip).prefix(6)),
            "next_offset": skip + 6 < rows.count ? String(skip + 6) : "",
        ]
        return Self.encode(result)
    }
    nonisolated static func encode(_ result: [String: Any]) -> String {
        guard let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
            bytes.count < 88000
        else { return "Narrow the query" }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Minimal per-turn 0o700 file channel for read-only background-agent memory queries.
/// No HTTP listener or daemon. Only the live app enforces and answers the grant.
struct AgentMemoryChannel: Sendable {
    typealias Object = [String: Any]
    let directory: URL
    let id: UUID

    init(root: URL, id: UUID) {
        self.id = id
        directory = root.appendingPathComponent("desktop/agent-memory/" + id.uuidString, isDirectory: true)
    }

    /// Unique per-turn server name so Claude/ACP permission matching binds strictly to this turn.
    var serverName: String {
        "jarvis_agent_memory_" + id.uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    }
    var claudeTool: String { "mcp__\(serverName)__agent_memory_search" }

    func acpServer(executable: String, extraArgs: [String] = []) -> Object {
        [
            "name": serverName,
            "command": executable,
            "args": ["--memory-mcp", "--agent-memory-channel=" + id.uuidString] + extraArgs,
            "env": [],
        ]
    }

    func acpPermission(_ packet: Object, session: String) -> String? {
        Self.matchACPPermission(packet, session: session, server: serverName, allowedTools: ["agent_memory_search"])
    }

    /// Strict fail-closed matcher for ACP `session/request_permission` packets from Antigravity
    /// (`call_mcp_tool`) and DSH (`mcp__<server>__<tool>` or explicit `server`/`tool` fields).
    static func matchACPPermission(
        _ packet: Object, session: String, server: String, allowedTools: Set<String>
    ) -> String? {
        guard !session.isEmpty, !server.isEmpty, !allowedTools.isEmpty,
            packet["sessionId"] as? String == session,
            let call = packet["toolCall"] as? Object,
            let key = call["toolCallId"] as? String, !key.isEmpty,
            call["status"] == nil || call["status"] as? String == "pending",
            let options = packet["options"] as? [Object],
            let option = options.first(where: { $0["kind"] as? String == "allow_once" }),
            let optionID = option["optionId"] as? String, !optionID.isEmpty
        else { return nil }

        // Shape 1: Antigravity `call_mcp_tool` wrapper with ServerName/ToolName and mirrored rawInput.
        if call["name"] as? String == "call_mcp_tool" {
            guard let fields = call["args"] as? Object,
                fields["ServerName"] as? String == server,
                let toolName = fields["ToolName"] as? String, allowedTools.contains(toolName),
                let raw = call["rawInput"] as? Object,
                NSDictionary(dictionary: fields).isEqual(to: raw)
            else { return nil }
            return optionID
        }

        // Shape 2: DSH / generic ACP MCP permission payloads. Reject non-MCP mutating kinds up front.
        let forbiddenKinds: Set<String> = ["execute", "edit", "delete", "move", "write"]
        if let kind = (call["kind"] as? String)?.lowercased(), forbiddenKinds.contains(kind) {
            return nil
        }
        let prefixed = Set(allowedTools.map { "mcp__\(server)__\($0)" })
        let directName = (call["name"] as? String) ?? (call["tool"] as? String)
        if let directName, prefixed.contains(directName) {
            return optionID
        }
        if directName == nil, let title = call["title"] as? String, prefixed.contains(title) {
            return optionID
        }
        let rawInput = call["rawInput"] as? Object
        let serverField = (call["server"] as? String)
            ?? (call["serverName"] as? String)
            ?? (rawInput?["server"] as? String)
            ?? (rawInput?["ServerName"] as? String)
        let toolField = (call["tool"] as? String)
            ?? (call["toolName"] as? String)
            ?? (call["name"] as? String)
            ?? (rawInput?["tool"] as? String)
            ?? (rawInput?["ToolName"] as? String)
        if serverField == server, let toolField, allowedTools.contains(toolField) {
            return optionID
        }
        return nil
    }

    func open() throws {
        try FileManager.default.createDirectory(
            at: directory.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
    }

    func close() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Called by the stdio child process, never on the application's main actor.
    func call(target: String, query: String, offset: String) throws -> String {
        guard !target.utf8.contains(0), target.utf8.count <= 256,
            !query.utf8.contains(0), query.utf8.count <= 512,
            !offset.utf8.contains(0), offset.utf8.count <= 32,
            offset.isEmpty || (Int(offset).map { (0...100000).contains($0) } ?? false)
        else { throw MemoryTools.Issue.invalidArguments }
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw MemoryTools.Issue.unavailable
        }
        let base = directory.appendingPathComponent(UUID().uuidString)
        let input = base.appendingPathExtension("request")
        let output = base.appendingPathExtension("reply")
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }
        let payload: Object = ["target": target, "query": query, "offset": offset]
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard data.count <= 16384 else { throw MemoryTools.Issue.invalidArguments }
        try data.write(to: input, options: .atomic)
        let deadline = ContinuousClock.now + .seconds(35)
        while ContinuousClock.now < deadline {
            if let bytes = try? LocalConnector.read(output, max: 131072),
                let text = String(data: bytes, encoding: .utf8)
            {
                return text
            }
            guard FileManager.default.fileExists(atPath: directory.path) else {
                throw MemoryTools.Issue.unavailable
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        throw MemoryTools.Issue.timeout
    }

    @MainActor func serve(
        grant: WorkMemoryGrant, hooks: ModelInputHooks? = nil,
        active: @escaping @MainActor () -> Bool
    ) async {
        while !Task.isCancelled && active() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { break }
            for file in names where file.hasSuffix(".request") {
                guard !Task.isCancelled, active() else { return }
                guard UUID(uuidString: String(file.dropLast(8))) != nil else { continue }
                let input = directory.appendingPathComponent(file)
                let reply = input.deletingPathExtension().appendingPathExtension("reply")
                let bytes = try? LocalConnector.read(input, max: 16384)
                guard (try? FileManager.default.removeItem(at: input)) != nil else { continue }
                guard let bytes,
                    let object = try? JSONSerialization.jsonObject(with: bytes) as? Object,
                    let target = object["target"] as? String,
                    let query = object["query"] as? String,
                    let offset = object["offset"] as? String
                else { continue }
                var text = await grant.search(target, query, offset, owner: grant.owner, turn: grant.turn)
                if let hooks {
                    do { text = try await hooks.apply(text, field: .toolResult) }
                    catch { text = "Memory access blocked by policy" }
                }
                guard !Task.isCancelled, active() else { return }
                let bytesOut = Data(text.utf8)
                let payload = bytesOut.count <= 96000 ? bytesOut : Data("Narrow the query".utf8)
                try? payload.write(to: reply, options: .atomic)
            }
            try? await Task.sleep(for: .milliseconds(90))
        }
    }
}
