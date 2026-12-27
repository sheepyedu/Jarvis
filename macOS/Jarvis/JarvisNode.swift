import CryptoKit
import Foundation

/// The host selects a session and transport. Neither value can be supplied by an MCP caller.
struct JarvisNode: Hashable, Sendable, Codable {
    typealias Object = [String: Any]
    let id: UUID
    let remote: String
    var actorID: String { WorkRoute.native(id).session }
    enum Failure: Error, LocalizedError {
        case service(String)
        var errorDescription: String? {
            switch self {
            case .service(let message): return message
            }
        }
    }
    static var device: String {
        let key = "jarvis.runtime.device"
        if let value = UserDefaults.standard.string(forKey: key) { return value }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
    static func run(_ input: Data, fixture: URL? = nil) throws -> Data {
        let process = Process()
        let pipe = Pipe()
        let out = Pipe()
        #if JARVIS_WORK_TEST && JARVIS_ASSISTANT_FIXTURE
            guard let directory = ProcessInfo.processInfo.environment["JARVIS_WORK_FIXTURE"] else {
                throw Failure.service("no_fixture")
            }
            let script = URL(fileURLWithPath: directory).appendingPathComponent("runtime.py")
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            let root: URL? = URL(fileURLWithPath: directory).appendingPathComponent("private")
        #else
            guard let script = Bundle.main.resourceURL?.appendingPathComponent("JarvisID/runtime.py"),
                FileManager.default.fileExists(atPath: script.path)
            else { throw Failure.service("runtime_unavailable") }
            process.executableURL = ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12")
            let root = fixture
        #endif
        process.arguments = ["-I", "-S", "-B", script.path] + (root.map { ["--store", $0.path] } ?? [])
        process.environment = ["HOME": WorkBridge.home.path, "PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
        process.standardError = FileHandle.nullDevice
        process.standardInput = pipe
        process.standardOutput = out
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try pipe.fileHandleForWriting.write(contentsOf: input)
        try pipe.fileHandleForWriting.close()
        let bytes = try out.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, bytes.count < 4_000_000 else {
            throw Failure.service("unknown_outcome")
        }
        return bytes
    }
    func call(
        _ op: String, _ args: Object = [:], request: String = UUID().uuidString,
        host: Bool = false
    ) async throws -> Object {
        let packet: Object = [
            "version": 1, "actor": actorID, "op": op, "args": args, "host": host,
            "remote": remote, "request": request,
        ]
        let input = try JSONSerialization.data(withJSONObject: packet)
        guard input.count <= 3_500_000 else { throw Failure.service("input_too_large") }
        let data = try await Task.detached(priority: .utility) {
            try Self.run(input)
        }.value
        guard let result = WorkBridge.dict(data) else { throw Failure.service("unknown_outcome") }
        guard result["ok"] as? Bool == true, let obj = result["result"] as? Object else {
            throw Failure.service(op + " · " + (result["error"] as? String ?? "unknown_outcome"))
        }
        return obj
    }
    func register(provider: String, title: String, host: String = "local", kind: String = "local_work",
                  memory: String = "work") async throws {
        _ = try await call(
            "session.register",
            [
                "device": Self.device, "provider": provider, "host": host, "kind": kind, "memory_scope": memory,
                "title": String(title.prefix(150)),
                "capabilities": ["mail", "docs", "attachments", "dispatch", "reply"],
            ], host: true)
    }
    func publish(_ original: URL, doc: String) async throws -> Object {
        let url = original.resolvingSymlinksInPath()
        let safeRoot = WorkChildIsolation.canonical(ConnectorBridge.home) + "/"
        let canonical = WorkChildIsolation.canonical(url)
        guard !canonical.hasPrefix(safeRoot),
            try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw Failure.service("protected_file") }
        if remote.isEmpty { return try await call("attachment.add", ["doc": doc, "path": canonical], host: true) }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let upload = UUID().uuidString
        var sha = SHA256()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let bytes = try input.read(upToCount: 262144) ?? Data()
            let end = bytes.isEmpty
            sha.update(data: bytes)
            var args: Object = [
                "doc": doc, "upload": upload, "name": url.lastPathComponent, "offset": offset,
                "data": bytes.base64EncodedString(), "final": end,
            ]
            if end { args["sha256"] = sha.finalize().map { String(format: "%02x", $0) }.joined() }
            let receipt = try await call("attachment.chunk", args, request: upload + "-" + String(offset), host: true)
            if end { return receipt }
            offset += bytes.count
            guard receipt["next"] as? Int == offset else { throw Failure.service("invalid_offset") }
        }
    }
    func download(doc: String, file: String, to url: URL) async throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        guard
            FileManager.default.createFile(
                atPath: staging.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw Failure.service("write_failed") }
        defer { try? FileManager.default.removeItem(at: staging) }
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }
        var offset = 0
        var hash = SHA256()
        var expected: String?
        while true {
            try Task.checkCancellation()
            let chunk = try await call("attachment.read", ["doc": doc, "id": file, "offset": offset], host: true)
            guard let size = chunk["size"] as? Int, let signature = chunk["sha256"] as? String,
                let content = chunk["chunk"] as? String, let bytes = Data(base64Encoded: content),
                offset + bytes.count == chunk["next"] as? Int, size >= offset + bytes.count,
                expected == nil || expected == signature
            else { throw Failure.service("invalid_chunk") }
            expected = signature
            try handle.write(contentsOf: bytes)
            hash.update(data: bytes)
            offset += bytes.count
            if offset == size { break }
            guard !bytes.isEmpty else { throw Failure.service("missing_chunk") }
        }
        guard expected == hash.finalize().map({ String(format: "%02x", $0) }).joined() else {
            throw Failure.service("digest_mismatch")
        }
        try handle.synchronize()
        try handle.close()
        try FileManager.default.moveItem(at: staging, to: url)
    }
}

@MainActor extension WorkSession {
    var node: JarvisNode { JarvisNode(id: address, remote: collaborationHost) }
    var collaborationKey: String { "jarvis.runtime.host." + address.uuidString }
    var collaborationHost: String { defaults.string(forKey: collaborationKey) ?? "" }
    var sharing: Bool { managedDocument != nil || defaults.object(forKey: collaborationKey) != nil }
    func prepareCollaboration(_ item: WorkLaunch) async throws -> String {
        let owner = JarvisNode(id: item.chat, remote: "")
        try await owner.register(provider: "jarvis", title: "Home · " + String(item.chat.uuidString.prefix(8)))
        try await node.register(
            provider: item.provider, title: item.provider + " · " + String(item.id.uuidString.prefix(8)))
        try Task.checkCancellation()
        let key = WorkLaunch.digest([item.profile, item.parent.uuidString, memoryScope.signature])
        let sheet = try await owner.call(
            "doc.create",
            ["title": "Work · " + String(item.parent.uuidString.prefix(8)) + " · " + memoryScope.mode.rawValue],
            request: "shared-" + key, host: true)
        guard let id = sheet["id"] as? String else { throw WorkIssue.failed }
        _ = try await owner.call(
            "doc.member", ["doc": id, "member": node.actorID, "role": "write", "same_scope": true],
            request: "member-" + item.id.uuidString, host: true)
        return id
    }
    var savedParticipants: [String: String] {
        defaults.dictionary(forKey: "jarvis.runtime.participants") as? [String: String] ?? [:]
    }
    func startSharing(_ remote: String) async throws {
        guard
            remote.isEmpty
                || remote.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$"#, options: .regularExpression) != nil
        else { throw JarvisNode.Failure.service("invalid_host") }
        let node = JarvisNode(id: address, remote: remote)
        try await node.register(
            provider: agent.rawValue, title: teamName, host:executionHost, kind:teamKind, memory:memoryScope.mode.rawValue)
        guard address == node.id else { throw JarvisNode.Failure.service("target_changed") }
        defaults.set(remote, forKey: collaborationKey)
        var peers = savedParticipants
        peers[address.uuidString] = agent.rawValue + " · " + (remote.isEmpty ? "Mac" : remote)
        defaults.set(peers, forKey: "jarvis.runtime.participants")
        sharingEnabled = true
    }
    func stopSharing() async throws {
        let prior = node
        _ = try await prior.call("session.revoke", host: true)
        SharedDirectory.shared.stopAll(prior)
        defaults.removeObject(forKey: "jarvis.runtime.host." + prior.id.uuidString)
        var peers = savedParticipants
        peers[prior.id.uuidString] = nil
        defaults.set(peers, forKey: "jarvis.runtime.participants")
        if address == prior.id {
            disconnect()
            address = UUID()
            sharingEnabled = false
            documentUnread = 0
            agentUnread = 0
        }
    }
    static func badgeUnread(_ document: JarvisNode.Object) -> Int {
        let ai = document["unread"] as? Int ?? 0
        return min(ai,document["userUnread"] as? Int ?? ai)
    }
    func unreadSummary() async -> String {
        let ticket = UUID()
        boardRefresh = ticket
        let endpoint = node
        guard sharing else {
            documentUnread = 0
            agentUnread = 0
            return ""
        }
        let limit: JarvisNode.Object = active ? (incomingAttempt.map { ["assignment": $0.id] } ?? [:]) : [:]
        guard let result = try? await endpoint.call("doc.list", limit, host: true), endpoint == node, sharing, ticket == boardRefresh,
            let docs = result["items"] as? [JarvisNode.Object]
        else { return "" }
        var updates = [String]()
        var total = 0
        for doc in docs {
            if let count = doc["unread"] as? Int, count > 0, let id = doc["id"] as? String {
                total += count
                updates.append(id + "@" + String(doc["rev"] as? Int ?? 0))
            }
        }
        agentUnread = total
        documentUnread = docs.reduce(0) { $0 + Self.badgeUnread($1) }
        return updates.prefix(12).joined(separator: ", ")
    }

    /// For dynamic tools and MCP. Native owner actions (membership, approval,
    /// local file grants and choosing SSH hosts) are intentionally absent here.
    func collaborate(_ action: String, _ target: String, _ message: String, _ request: String) async -> String {
        guard sharing, active, toolsEnabled else { return "Collaboration not enabled" }
        let endpoint = node
        let remoteTeam = remoteServerID == nil && !restrictedPeerTurn ? nil : peerGroup?.runtimeID
        if remoteServerID != nil || restrictedPeerTurn {
            guard canCollaborate, remoteTeam != nil, action.hasPrefix("doc_") else { return "Not shared" }
        }
        let simple = [
            "doc_list": "doc.list", "doc_read": "doc.read", "doc_ack": "doc.ack",
            "doc_update": "doc.update",
        ]
        var op = simple[action] ?? ""
        var args = message.isEmpty ? [:] : WorkBridge.dict(Data(message.utf8)) ?? ["body": message]
        if action == "runtime" {
            op = target
            let allowed: Set<String> = [
                "session.list", "session.show", "session.read", "run.list", "run.show",
                "run.current", "run.use", "task.list", "task.update", "worker.show", "worker.read",
                "worker.list", "worker.children", "dispatch.show", "brief", "gate.list", "inbox", "check", "reply",
                "ask", "send",
                "worker.prompt", "request.show", "task.create", "gate.create", "dispatch", "worker.start",
            ]
            guard allowed.contains(op) else { return "Unsupported or owner-only operation" }
            if incomingGrant != nil {
                guard let attempt = incomingAttempt else { return "No parent assignment" }
                args["run"] = attempt.run
                switch op {
                case "task.create", "worker.start", "dispatch": args["parent"] = attempt.id
                case "task.update":
                    guard args["note"] != nil else { return "Use a progress note" }
                    args["task"] = attempt.task
                    args["dispatch"] = attempt.id
                case "worker.prompt", "worker.children", "worker.show": args["dispatch"] = attempt.id
                default: return "Not available to a dispatched turn"
                }
            }
            if ["dispatch", "worker.start"].contains(op) {
                let ceiling = incomingGrant ?? memoryScope
                guard let scope = WorkMemoryScope(arguments: args, enabled: WorkMemoryGrant.enabled),
                    ceiling.contains(scope)
                else { return "Outside this task's memory grant" }
                args.merge(scope.packet) { _, new in new }
            }
        } else if simple[action] != nil {
            if let remoteTeam {
                args = args.filter { ["section","body","base","append","after","through"].contains($0.key) }
                args["team"] = remoteTeam
            }
            if let attempt = incomingAttempt { args["assignment"] = attempt.id }
            if op != "doc.list" { args["doc"] = target }
            if op == "doc.read" {
                args["pageBytes"] = 12000
            }
        } else {
            return "Unknown operation"
        }
        let mutations: Set<String> = [
            "doc.update", "doc.ack", "task.update", "check", "reply", "ask", "send",
            "task.create", "gate.create", "dispatch", "worker.start", "worker.prompt", "run.use",
        ]
        if mutations.contains(op), request.isEmpty { return "Provide a stable request ID" }
        do {
            let value = try await endpoint.call(op, args, request: request.isEmpty ? UUID().uuidString : request)
            guard active, node == endpoint, sharing, toolsEnabled, canCollaborate,
                  remoteTeam == nil || remoteTeam == peerGroup?.runtimeID, !Task.isCancelled else { return "expired" }
            if op == "doc.ack" || op == "doc.update" { _ = await unreadSummary() }
            return WorkMemoryGrant.encode(value)
        } catch { return "Runtime: " + error.localizedDescription }
    }
}
