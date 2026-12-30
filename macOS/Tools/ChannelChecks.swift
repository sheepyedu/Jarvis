import Darwin
import Foundation

/// Exercise the same executable and stdio protocol as Home, without starting a model or using user data.
@MainActor
enum ChannelChecks {
    typealias Object = [String: Any]
    private struct Failure: Error { let reason: String }

    @MainActor private final class Client {
        let process = Process()
        let input = Pipe(), output = Pipe()
        var sequence = 0

        init(root: URL, channel: UUID?, full: Bool) throws {
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            var flags = ["--memory-mcp", "--memory-root=" + root.path]
            if let channel { flags.append("--assistant-channel=" + channel.uuidString) }
            if full { flags.append("--include-private") }
            process.arguments = flags
            process.standardInput = input
            process.standardOutput = output
            try process.run()
        }

        func stop() {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
        }

        // Never block the main actor while the child is waiting for AssistantChannel.serve.
        func rpc(_ method: String, _ params: Object = [:]) async throws -> Object {
            sequence += 1
            let request: Object = ["id": sequence, "jsonrpc": "2.0", "method": method, "params": params]
            var bytes = try JSONSerialization.data(withJSONObject: request)
            bytes.append(10)
            try input.fileHandleForWriting.write(contentsOf: bytes)
            let stream = output.fileHandleForReading
            var descriptor = pollfd(fd: stream.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let deadline = ContinuousClock.now + .seconds(12)
            var response = Data()
            while ContinuousClock.now < deadline {
                if poll(&descriptor, 1, 0) <= 0 {
                    try await Task.sleep(for: .milliseconds(10))
                    continue
                }
                let chunk = stream.availableData
                guard !chunk.isEmpty else { throw Failure(reason: "MCP child closed stdout during " + method) }
                response.append(chunk)
                guard response.last == 10 else { continue }
                guard let envelope = try JSONSerialization.jsonObject(with: response) as? Object,
                    envelope["jsonrpc"] as? String == "2.0", envelope["id"] as? Int == sequence,
                    let result = envelope["result"] as? Object
                else { throw Failure(reason: "Invalid MCP response to " + method) }
                return result
            }
            throw Failure(reason: "MCP timed out during " + method)
        }

        func tools() async throws -> Set<String> {
            _ = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": Object(),
                "clientInfo": ["name": "channel-check", "version": "1"]])
            try input.fileHandleForWriting.write(contentsOf: Data(
                "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n".utf8))
            let result = try await rpc("tools/list")
            guard let list = result["tools"] as? [Object] else { throw Failure(reason: "Missing tools/list") }
            return Set(list.compactMap { $0["name"] as? String })
        }

        @discardableResult
        func call(_ name: String, _ args: Object, error: String? = nil) async throws -> Object {
            let response = try await rpc("tools/call", ["name": name, "arguments": args])
            guard let content = response["content"] as? [Object], let text = content.first?["text"] as? String,
                let body = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object,
                body["error"] as? String == error, response["isError"] as? Bool == (error != nil)
            else { throw Failure(reason: "Unexpected tool response for " + name + ": " + String(describing: response)) }
            return body
        }
    }

    static func run(root: URL) async throws {
        let fm = FileManager.default
        let suite = "jarvis.channel.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let base = root.appendingPathComponent(suite, isDirectory: true)
        // A build root can be hidden. file_search intentionally skips hidden directories.
        let files = fm.temporaryDirectory.appendingPathComponent(suite + " files", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: files)
            try? fm.removeItem(at: base)
        }
        for folder in [base, files] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"), sidebarDefaults: defaults)
        let memories = MemoryStore(folder: base.appendingPathComponent("memory"))
        app.homeAccess = .full
        let turn = AssistantChannel(root: base, id: UUID())
        try turn.open()
        let server = Task { await turn.serve(app: app, memories: memories) { true } }
        defer { server.cancel(); turn.close() }

        let privileged = Set(AssistantChannel.definitions.compactMap { $0["name"] as? String })
        let client = try Client(root: base, channel: turn.id, full: true)
        defer { client.stop() }
        let tools = try await client.tools()
        precondition(tools.isSuperset(of: privileged) && tools.contains("memory_search"))
        precondition(privileged.isSuperset(of: ["memory_create", "todo_update", "file_search", "dream_first", "agent_spawn", "agent_status"]))
        precondition(!tools.contains { $0.hasPrefix("work_") })
        try await client.call("work_send", ["task": "retired"], error: "invalid_arguments")

        // Nested fields, booleans and long bodies must bypass the read-only argument parser.
        let body = String(repeating: "样例内容", count: 100)
        let record = try await client.call("memory_create", [
            "category": "people", "title": "虚构联系人", "body": body, "fields": ["0": "设计师"], "isPrivate": true,
        ])
        let id = record["id"] as! String
        let read = try await client.call("memory_get", ["id": id])
        precondition((read["text"] as? String)?.contains(body) == true && read["private"] as? Bool == true)
        let update: Object = ["id": id, "expectedRevision": read["revision"]!, "appendBody": "第二次会面"]
        try await client.call("memory_update", update)
        try await client.call("memory_update", update, error: "revision_conflict")
        let hits = try await client.call("memory_search", ["query": "第二次会面"])
        precondition((hits["items"] as? [Object])?.first?["id"] as? String == id)
        precondition(memories.records.count == 1 && memories.records.first?.body == body + "\n\n第二次会面")

        let todo = try await client.call("todo_create", ["text": "联调样例待办", "priority": true])
        let query: Object = ["kind": "todos", "query": "联调样例"]
        let open = try await client.call("desktop_search", query)
        let item = (open["items"] as! [Object])[0]
        precondition(item["id"] as? String == todo["id"] as? String && item["priority"] as? Bool == true)
        try await client.call("todo_update", ["id": item["id"]!, "expectedRevision": item["revision"]!, "done": true])
        let done = try await client.call("desktop_search", query)
        precondition((done["items"] as? [Object])?.first?["done"] as? Bool == false)
        guard let pending = app.desk.todos.first, pending.finished == nil, pending.proposedCompletion != nil else { throw WorkIssue.failed }
        app.resolveCompletion(pending,completed:true)
        precondition(app.desk.todos.count == 1 && app.desk.todos.first?.finished != nil && app.desk.todos.first?.proposedCompletion == nil)

        let name = "样例文件.md"
        let fixture = files.appendingPathComponent(name)
        try Data("测试正文片段".utf8).write(to: fixture)
        try fm.createSymbolicLink(at: files.appendingPathComponent("跳过链接.md"), withDestinationURL: fixture)
        let search: Object = ["directory": files.path, "query": "正文片段", "content": true]
        let result = try await client.call("file_search", search)
        let rows = result["items"] as! [Object]
        precondition(rows.count == 1 && (rows[0]["path"] as? String)?.hasSuffix(name) == true)
        precondition(rows[0]["excerpt"] as? String == "测试正文片段")

        app.homeAccess = .memory
        try await client.call("todo_create", ["text": "权限已收回"], error: "source_unavailable")
        try await client.call("file_search", search, error: "source_unavailable")
        app.homeAccess = .full
        for full in [false, true] {
            // Neither a channel UUID alone nor private read scope alone enables actions.
            let reader = try Client(root: base, channel: full ? nil : turn.id, full: full)
            defer { reader.stop() }
            let names = try await reader.tools()
            precondition(names.isDisjoint(with: privileged) && names.contains("memory_get"))
            try await reader.call("todo_create", ["text": "只读请求"], error: "invalid_arguments")
            try await reader.call("memory_get", ["id": id], error: full ? nil : "not_found")
        }
        precondition(app.desk.todos.count == 1)
        print("Home MCP passed: stdio child, live memory and todo edits, file search, revocation and read-only scope.")
    }
}
