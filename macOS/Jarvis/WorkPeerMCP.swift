import Foundation

/// A private, one-turn stdio bridge for providers without Codex dynamic tools.
/// Only a random channel ID crosses argv. The host rechecks each destination on every call.
struct WorkPeerMCP: Sendable {
    typealias Obj = WorkBridge.Dict
    let id: UUID
    var directory: URL {
        #if JARVIS_SANDBOX
        SandboxRuntime.scratchDirectory.appendingPathComponent(
            "Jarvis-Peer-" + id.uuidString, isDirectory: true)
        #else
        FileManager.default.temporaryDirectory.appendingPathComponent(
            "Jarvis-Peer-" + id.uuidString, isDirectory: true)
        #endif
    }
    var executable: String { Bundle.main.executableURL?.path ?? "" }
    var arguments: [String] { ["--work-peer-mcp", id.uuidString] }
    /// Match only this turn's managed MCP channel, even if a user also configured a server
    /// named jarvis_peer. Only the one Jarvis tool is eligible for automatic routing.
    var name: String { "jarvis_peer_" + id.uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased() }
    var claudeTool: String { "mcp__\(name)__jarvis_team" }
    var acp: Obj { ["name": name, "command": executable, "args": arguments, "env": []] }
    func boardPermission(_ packet: Obj, session: String) -> String? {
        guard !session.isEmpty, packet["sessionId"] as? String == session,
            let call = packet["toolCall"] as? Obj, call["name"] as? String == "call_mcp_tool",
            let key = call["toolCallId"] as? String, !key.isEmpty, call["status"] as? String == "pending",
            let fields = call["args"] as? Obj, fields["ServerName"] as? String == name,
            fields["ToolName"] as? String == "jarvis_team",
            let arguments = fields["Arguments"] as? Obj, arguments["action"] is String,
            let raw = call["rawInput"] as? Obj, NSDictionary(dictionary: fields).isEqual(to: raw),
            let options = packet["options"] as? [Obj],
            let option = options.first(where: { $0["kind"] as? String == "allow_once" }),
            let id = option["optionId"] as? String, !id.isEmpty
        else { return nil }
        return id
    }
    var claude: [String] {
        let descriptor: Obj = ["type": "stdio", "command": executable, "args": arguments]
        let config = ["mcpServers": [name: descriptor]]
        guard let bytes = try? JSONSerialization.data(withJSONObject: config) else { return [] }
        return ["--mcp-config", String(decoding: bytes, as: UTF8.self), "--allowedTools", claudeTool]
    }
    func open() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    func close() { try? FileManager.default.removeItem(at: directory) }
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--work-peer-mcp" else { return }
        guard args.count == 3, let id = UUID(uuidString: args[2]) else { exit(64) }
        let relay = Self(id: id)
        guard FileManager.default.fileExists(atPath: relay.directory.path) else { exit(69) }
        while let line = readLine() {
            guard let result = relay.response(line), let data = try? JSONSerialization.data(withJSONObject: result)
            else { continue }
            do { try FileHandle.standardOutput.write(contentsOf: data + Data([10])) } catch { break }
        }
        exit(0)
    }
    func response(_ line: String) -> Obj? {
        guard line.utf8.count < 96 * 1024, let req = WorkBridge.dict(Data(line.utf8)),
            let method = req["method"] as? String, let key = req["id"]
        else { return nil }
        var out: Obj = ["jsonrpc": "2.0", "id": key]
        switch method {
        case "initialize":
            out["result"] =
                [
                    "protocolVersion": (req["params"] as? Obj)?["protocolVersion"] as? String ?? "2025-03-26",
                    "capabilities": ["tools": Obj()], "serverInfo": ["name": "jarvis_peer", "version": "1.0"],
                ] as Obj
        case "ping": out["result"] = Obj()
        case "tools/list":
            out["result"] = ["tools": JarvisMCP.publish([WorkRPC.teamTool])]
        case "tools/call":
            let params = req["params"] as? Obj
            guard params?["name"] as? String == "jarvis_team", let args = params?["arguments"] as? Obj,
                let data = try? JSONSerialization.data(withJSONObject: args)
            else {
                out["error"] = ["code": -32602, "message": "Expected jarvis_team arguments"] as Obj
                return out
            }
            guard args["action"] is String else {
                out["error"] = ["code": -32602, "message": "Specify a jarvis_team action"] as Obj
                return out
            }
            let input = directory.appendingPathComponent(UUID().uuidString)
            let output = input.appendingPathExtension("reply")
            defer {
                try? FileManager.default.removeItem(at: input)
                try? FileManager.default.removeItem(at: output)
            }
            var text = "unknown outcome; do not resend"
            if (try? data.write(to: input, options: .atomic)) != nil {
                let deadline = ContinuousClock.now + .seconds(36)
                while ContinuousClock.now < deadline, FileManager.default.fileExists(atPath: directory.path) {
                    if let reply = try? LocalConnector.read(output, max: 131072) {
                        text = String(decoding: reply, as: UTF8.self)
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.06)
                }
            }
            out["result"] = ["content": [["type": "text", "text": text]]]
        default: out["error"] = ["code": -32601, "message": "Unknown method"] as Obj
        }
        return out
    }
    @MainActor func serve(_ handler: @escaping WorkRPC.PeerTool) async {
        while !Task.isCancelled, let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in files where UUID(uuidString: name) != nil {
                let url = directory.appendingPathComponent(name)
                guard !Task.isCancelled, let bytes = try? LocalConnector.read(url, max: 98304),
                    let args = WorkBridge.dict(bytes),
                    let action = args["action"] as? String, (try? FileManager.default.removeItem(at: url)) != nil
                else { continue }
                let reply = await handler(
                    action, args["target"] as? String ?? "", args["message"] as? String ?? "",
                    args["request"] as? String ?? "")
                if !Task.isCancelled {
                    try? Data(reply.prefix(28000).utf8).write(
                        to: url.appendingPathExtension("reply"), options: .atomic)
                }
            }
            try? await Task.sleep(for: .milliseconds(160))
        }
    }
}
