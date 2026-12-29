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

    /// Explicit opt-in only. Requires local Accessibility. Uses the existing idle
    /// conversation window and sends a synthetic marker without any memory or files.
    static func guided(_ provider:WorkAgent, seeded:Bool = false) async throws {
        let tab = WorkDesktopSession()
        tab.agent = provider
        await tab.reload()
        if seeded {
            // Require a dedicated, pre-seeded transcript. Never dispatch by title alone.
            guard provider == .codex, tab.targets.count == 1, let option = tab.targets.first,
                  let route = option.desktop, let conversation = route.anchor?.conversation,
                  DesktopRoute.walk(conversation,limit:3400).contains(where: {
                      DesktopRoute.string($0,"AXRole") == "AXStaticText" &&
                      DesktopRoute.string($0,"AXValue") == "QA_LOCAL_7318"
                  }) else { throw WorkIssue.authorization }
            tab.selected = option.id
        } else {
            await tab.create()
        }
        guard let target = tab.target,seeded || target.desktop?.firstTurn != nil else {throw WorkIssue.authorization}
        print(seeded ? "PASS matched QA transcript" : "PASS created native",provider.rawValue); fflush(stdout)
        defer {tab.cancel()}
        tab.draft = "Oddot QA. No tools or files. Write 24 sentences of ten words each in English on separate lines. Accept a follow-up immediately if one arrives."
        tab.send()
        for _ in 0..<80 where !tab.accepted && tab.busy { try await Task.sleep(for:.milliseconds(150)) }
        guard tab.accepted, tab.canGuide else {throw WorkIssue.noAnswer}
        tab.draft = "No tools. Reply only with ODDOT_QUEUE_OK and the required marker."
        tab.send()
        guard tab.enqueued.count == 1 else {throw WorkIssue.failed}
        try await Task.sleep(for:.seconds(2))
        guard tab.canGuide else {throw WorkIssue.noAnswer}
        tab.draft = "No tools. Change the previous request. Finish immediately. Reply only with ODDOT_GUIDE_OK and the new required marker."
        tab.send(now:true)
        for _ in 0..<180 where tab.busy || tab.guiding != nil {
            try await Task.sleep(for:.milliseconds(600))
            if tab.issue { print("Issue, pending cards",tab.cards.count); fflush(stdout); throw WorkIssue.noAnswer }
        }
        let turns = tab.turns[target.id] ?? []
        print("returned",turns.count,"guides",turns.first?.guidance.count ?? 0,"native queue",turns.first?.nativeQueue ?? false,"callbacks",turns.compactMap(\.reply).map{$0.count})
        fflush(stdout)
        guard turns.count == 2,turns[0].reply?.contains("ODDOT_GUIDE_OK") == true,
              turns[1].reply?.contains("ODDOT_QUEUE_OK") == true,tab.cards.isEmpty,
              turns[0].guidance.count == 1 else {throw WorkIssue.noAnswer}
        print("PASS native guide result, queued turn sequentially returned and first-turn binding kept")
    }
    static func singleWindow(root: URL, provider:WorkAgent = .codex) async throws {
        let suite = "oddot.desktop.synthetic." + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let app = OddotStore(dataFolder:root.appendingPathComponent("desktop"),sidebarDefaults:prefs)
        app.homeAccess = .full
        let origin = ChatLog(entries:[Entry(user:true,text:"Synthetic Codex desktop window test")])
        app.desk.chats = [origin]
        app.chatID = origin.id
        app.pending = origin.id
        let store = MemoryStore(folder:root.appendingPathComponent("memory"))
        let session = WorkSession(defaults:prefs)
        let work = WorkChain(chat:origin.id,question:origin.entries[0].id,app:app,session:session)
        let channel = AssistantChannel(root:root,id:UUID())
        try channel.open()
        let server = Task { await channel.serve(app:app,memories:store,work:work) { true } }
        defer { server.cancel(); channel.close() }
        let client = try Client(root:root,channel:channel.id,full:true)
        defer { client.stop() }
        let names = try await client.tools()
        guard names.contains("work_desktop_new") else { throw WorkIssue.authorization }
        let info = try await client.call("work_targets",[:])
        guard (info["native"] as? Object)?["accessibility"] as? Bool == true else { throw WorkIssue.authorization }
        let new = try await client.call("work_desktop_new",["provider":provider.rawValue])
        print("creation",new["status"] ?? "-",new["error"] ?? "-")
        fflush(stdout)
        let retry = try await client.call("work_desktop_new",["provider":provider.rawValue])
        guard let id = (new["target"] as? [String:String])?["id"],retry["replayed"] as? Bool == true,
              (retry["target"] as? [String:String])?["id"] == id else { throw WorkIssue.failed }
        let args: Object = ["target_id":id,"task":"Oddot synthetic desktop integration. No tools. Reply J54_NATIVE_OK followed by the requested marker on its own line.","request_id":"j53-new"]
        let sent = try await client.call("work_send",args)
        let again = try await client.call("work_send",args)
        guard sent["memory_scope"] as? String == "off",again["replayed"] as? Bool == true,
              let receipt = try await work.collect(),receipt.contains("J54_NATIVE_OK"),session.launches.count == 1,
              session.launches.first?.result?.contains("J54_NATIVE_OK") == true else { throw WorkIssue.noAnswer }
        let disk = OddotStore(dataFolder:root.appendingPathComponent("desktop"),sidebarDefaults:prefs)
        let restored = WorkSession(defaults:prefs)
        restored.restoreDispatches(from:disk)
        restored.restoreDispatches(from:disk)
        guard restored.launches.count == 1, restored.launches.first?.status == .succeeded else {throw WorkIssue.failed}
        print("PASS full Home stdio MCP -> native \(provider.rawValue) conversation in one window -> send -> matched result in original WorkChain; replay, memory off")
    }
    static func run(root: URL) async throws {
        let fm = FileManager.default
        let suite = "oddot.channel.check." + UUID().uuidString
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
        let app = OddotStore(dataFolder: base.appendingPathComponent("desktop"), sidebarDefaults: defaults)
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
        precondition(privileged.isSuperset(of: ["memory_create", "todo_update", "file_search", "work_send", "dream_first"]))

        let unbound = try await client.call("work_send", ["task":"No work without a bound origin"],error:"request_inactive")
        precondition(unbound["status"] as? String=="blocked")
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
        guard let reference = todo["reference"] as? String, reference == item["reference"] as? String else { throw WorkIssue.failed }
        let lookup = try await client.call("desktop_search", ["kind": "todos", "query": reference])
        let exact = (lookup["items"] as! [Object])[0]
        precondition(exact["id"] as? String == todo["id"] as? String)
        let receipt = try await client.call("todo_update", ["id": exact["id"]!, "expectedRevision": exact["revision"]!, "done": true])
        precondition(receipt["completion"] as? String == "pending_user_confirmation" && receipt["reference"] as? String == reference)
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
