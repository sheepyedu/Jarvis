import Foundation

// Native Swift port of Orca's collab receiver merge, late child ownership and transcript groups.
// See Resources/Orca-LICENSE.txt. Never display hidden reasoning or raw tool payloads.
struct WorkJournal: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case running, done, failed, stopped, unknown
        static func parse(_ s: String?) -> Self {
            switch s?.lowercased() {
            case "completed", "success", "succeeded", "done", "finished": return .done
            case "failed", "errored", "error", "notfound", "failure": return .failed
            case "interrupted", "cancelled", "canceled", "stopped", "shutdown", "killed": return .stopped
            case "inprogress", "in_progress", "running", "started", "pendinginit", "working", "pending": return .running
            default: return .unknown
            }
        }
    }
    struct Entry: Identifiable, Codable, Equatable, Sendable {
        var id: String
        var label: String
        var body: String
        var phase: Phase
        var time = Date()
    }
    struct Member: Identifiable, Codable, Equatable, Sendable {
        var id: String
        var parent: String?
        var name = ""
        var model = ""
        var task = ""
        var phase: Phase = .running
        var started = Date()
        var finished: Date?
        var entries: [Entry] = []
        var turn: String?
        var result = ""
        var title: String { name.isEmpty ? String(id.prefix(8)) : name }
        var note: String { !result.isEmpty ? result : entries.last?.body.nonempty ?? task }
        mutating func mark(_ value: Phase) {
            if phase == .done && value == .stopped { return }
            if value == .running && phase != .running {
                finished = nil
                result = ""
            }
            if value != .running {
                finished = finished ?? Date()
                turn = nil
            }
            phase = value
        }
        mutating func record(_ label: String, _ body: String, _ state: Phase = .done, id key: String? = nil) {
            let body = label == "Message" ? String(body.prefix(8192)) : ToolPresentation.scrub(body)
            let key = key ?? UUID().uuidString
            if let i = entries.lastIndex(where: { $0.id == key }) {
                if entries[i].phase != .running && state == .running { return }
                entries[i].phase = state
                entries[i].label = label
                if !body.isEmpty { entries[i].body = body }
            } else {
                entries.append(Entry(id: key, label: label, body: body, phase: state))
                if entries.count > 120 { entries.removeFirst(entries.count - 120) }
            }
        }
    }
    var root: String = "main"
    var members: [Member] = []
    var tokens: Int?
    var activity: ChatActivity?
    var goal: WorkGoal?
    private var receivers: [String: [String]] = [:]
    private var prompts: [String: String] = [:]
    private var aliases: [String: String] = [:]
    // Optional for old journals. A launch may carry an array of unnamed
    // workers and its own completion isn't evidence of any worker's result.
    private var agyLaunches: [String: [String]]?
    var children: [Member] { members.filter { $0.id != root } }
    var primary: Member? { members.first { $0.id == root } }
    init(_ name: String, task: String = "", model: String = "") {
        members = [Member(id: root, name: name, model: model, task: String(task.prefix(4096)))]
    }
    mutating func identify(_ id: String) {
        guard !id.isEmpty, root == "main" else { return }
        members[0].id = id
        for i in members.indices where members[i].parent == root { members[i].parent = id }
        root = id
    }
    mutating func finish(_ phase: Phase, result: String? = nil) {
        activity?.finish(phase)
        for i in members.indices {
            if members[i].id == root {
                members[i].mark(phase)
                if let result { members[i].result = String(result.prefix(16384)) }
            } else if members[i].phase == .running {
                members[i].mark(phase == .done ? .unknown : phase)
            }
        }
    }
    mutating func locate(_ id: String, owner: String? = nil) -> Int {
        let index: Int
        if let i = members.firstIndex(where: { $0.id == id }) {
            index = i
        } else {
            index = members.count
            members.append(Member(id: id, parent: root))
        }
        if id != root, let owner, !owner.isEmpty, owner != id {
            var seen = Set([id])
            var next: String? = owner
            while let n = next {
                guard seen.insert(n).inserted else { return index }
                next = members.first(where: { $0.id == n })?.parent
            }
            members[index].parent = owner
        }
        return index
    }
    typealias Obj = WorkBridge.Dict
    private static func agyTemporary(_ key: String, _ slot: Int) -> String {
        "agy:launch:\(slot):\(key)"
    }
    // A detail sheet may still be showing the provisional ID when ACP binds it.
    func memberID(_ selection: String) -> String {
        guard selection.hasPrefix("agy:launch:") else { return selection }
        let fields = selection.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, let slot = Int(fields[2]),
              let ids = agyLaunches?[String(fields[3])], ids.indices.contains(slot) else { return selection }
        return ids[slot]
    }
    /// Only a tool call with exactly one worker may stand in for an agent ID.
    /// Never guess which of multiple parallel launches sent a notification.
    func agyOwner(_ key: String) -> String? {
        guard let ids = agyLaunches?[key], ids.count == 1 else { return nil }
        return ids[0]
    }
    func agyParent(_ key: String) -> String? {
        guard let id = agyLaunches?[key]?.first else { return nil }
        return members.first { $0.id == id }?.parent
    }
    mutating func bindAgy(_ key: String, child: String, slot: Int = 0) {
        guard let ids = agyLaunches?[key], ids.indices.contains(slot),
              ids[slot] == Self.agyTemporary(key, slot), !child.isEmpty, child.utf8.count <= 512,
              child != root, !child.hasPrefix("agy:launch:"),
              let i = members.firstIndex(where: { $0.id == ids[slot] }),
              child != members[i].parent else { return }
        let old = members[i]
        var ancestor = old.parent
        var visited = Set<String>()
        while let id = ancestor {
            guard id != child, visited.insert(id).inserted else { return }
            ancestor = members.first(where: { $0.id == id })?.parent
        }
        if let j = members.firstIndex(where: { $0.id == child }) {
            // The actual worker may have published activity before the call
            // carried its real ID. Preserve both logs and any nested workers.
            members[j].parent = old.parent
            if members[j].name.isEmpty { members[j].name = old.name }
            if members[j].task.isEmpty { members[j].task = old.task }
            members[j].started = min(old.started, members[j].started)
            var seen = Set(members[j].entries.map(\.id))
            let combined = old.entries.filter { seen.insert($0.id).inserted } + members[j].entries
            members[j].entries = Array(combined.sorted { $0.time < $1.time }.suffix(120))
            if members[j].phase == .running && old.phase != .running { members[j].mark(old.phase) }
            members.remove(at: i)
        } else {
            members[i].id = child
        }
        for k in members.indices where members[k].parent == old.id { members[k].parent = child }
        agyLaunches?[key]?[slot] = child
    }
    /// Antigravity ACP sends either one rawInput, or a Subagents array.
    /// Keep display metadata only. No side-channel access to the provider's disk.
    mutating func recordAgyLaunch(_ update: Obj, key: String, owner: String, child: String?, phase: Phase) -> Bool {
        guard !key.isEmpty, key.utf8.count <= 512 else { return false }
        let input = ToolPresentation.object(update["rawInput"] ?? update["args"]) ?? [:]
        let declared = [update["name"], update["title"], input["ToolName"]].contains {
            guard let name = $0 as? String else { return false }
            return name == "invoke_subagent" || name == "Run invoke_subagent"
        }
        guard declared || agyLaunches?[key] != nil ||
            (input["Role"] != nil && input["TypeName"] != nil && input["Prompt"] != nil) else { return false }
        func string(_ raw: Any?) -> String {
            guard let s = raw as? String, !s.isEmpty else { return "" }
            if s.first == "\"", s.utf8.count <= 131072,
               let decoded = try? JSONDecoder().decode(String.self, from: Data(s.utf8)) {
                return ToolPresentation.scrub(decoded)
            }
            return ToolPresentation.scrub(s)
        }
        var rows = input["Subagents"] as? [Obj]
        if let json = input["Subagents"] as? String, json.utf8.count <= 131072 {
            rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [Obj]
        }
        if rows == nil && (!input.isEmpty || agyLaunches?[key] == nil) { rows = [input] }
        if agyLaunches == nil { agyLaunches = [:] }
        if agyLaunches?[key] == nil { agyLaunches?[key] = [] }
        for (slot, row) in (rows ?? []).prefix(64).enumerated() {
            let role = string(row["Role"]), kind = string(row["TypeName"]), prompt = string(row["Prompt"])
            if (agyLaunches?[key]?.count ?? 0) <= slot { agyLaunches?[key]?.append(Self.agyTemporary(key, slot)) }
            guard let id = agyLaunches?[key]?[slot] else { continue }
            let i = locate(id, owner: owner)
            if !role.isEmpty || !kind.isEmpty { members[i].name = String((role.isEmpty ? kind : role).prefix(100)) }
            if members[i].name.isEmpty { members[i].name = "Antigravity" }
            if !prompt.isEmpty { members[i].task = String(prompt.prefix(4096)) }
            if let actual = row["childAgentId"] as? String ?? row["subagentId"] as? String {
                bindAgy(key, child: actual, slot: slot)
            }
        }
        if let child, agyOwner(key) != nil { bindAgy(key, child: child) }
        if phase == .failed || phase == .stopped {
            for id in agyLaunches?[key] ?? [] {
                if let i = members.firstIndex(where: { $0.id == id }), members[i].phase == .running {
                    members[i].mark(phase)
                }
            }
        }
        return true
    }
    mutating func ingest(_ obj: Obj) {
        if let method = obj["method"] as? String, let p = obj["params"] as? Obj {
            codex(method, p)
        } else if let type = obj["type"] as? String {
            if type == "thread.started", let id = obj["thread_id"] as? String {
                identify(id)
            } else if type.hasPrefix("item.") {
                codex(type.replacingOccurrences(of: ".", with: "/"), obj)
            } else {
                stream(type, obj)
            }
        }
    }
    private mutating func codex(_ method: String, _ p: Obj) {
        if method == "thread/started", let thread = p["thread"] as? Obj, let id = thread["id"] as? String {
            let spawn = ((thread["source"] as? Obj)?["subAgent"] as? Obj)?["thread_spawn"] as? Obj
            let parent = thread["parentThreadId"] as? String ?? spawn?["parent_thread_id"] as? String
            if root == "main", parent == nil { identify(id) }
            let i = locate(id, owner: parent)
            if let label = thread["agentNickname"] as? String ?? thread["agentRole"] as? String {
                members[i].name = label
            }
            if let model = thread["model"] as? String { members[i].model = model }
            return
        }
        let actor = p["threadId"] as? String ?? p["thread_id"] as? String ?? root
        if method == "thread/tokenUsage/updated", actor == root {
            tokens = ((p["tokenUsage"] as? Obj)?["total"] as? Obj)?["totalTokens"] as? Int
            return
        }
        if let turn = p["turn"] as? Obj, method == "turn/started" || method == "turn/completed" {
            let i = locate(actor)
            if method == "turn/started" {
                members[i].mark(.running)
                members[i].turn = turn["id"] as? String
            } else if members[i].turn == nil || members[i].turn == turn["id"] as? String {
                members[i].mark(.parse(turn["status"] as? String))
            }
            return
        }
        guard ["item/started", "item/completed", "item/updated"].contains(method), let item = p["item"] as? Obj,
            let type = item["type"] as? String
        else { return }
        let key = item["id"] as? String ?? UUID().uuidString
        let ended = method == "item/completed"
        let phase = Phase.parse(item["status"] as? String)
        let state = phase == .unknown ? (ended ? Phase.done : .running) : phase
        let i = locate(actor)
        func field(_ name: String) -> String { item[name] as? String ?? "" }
        switch type {
        case "collabAgentToolCall", "collab_tool_call":
            let action = field("tool")
            let sender = field("senderThreadId").nonempty ?? field("sender_thread_id").nonempty ?? actor
            let states = item["agentsStates"] as? Obj ?? item["agents_states"] as? Obj ?? [:]
            var ids = receivers[key] ?? []
            let targets = item["receiverThreadIds"] as? [String] ?? item["receiver_thread_ids"] as? [String] ?? []
            for id in targets + states.keys.sorted() where !id.isEmpty && !ids.contains(id) { ids.append(id) }
            receivers[key] = ids
            if !field("prompt").isEmpty { prompts[key] = String(field("prompt").prefix(4096)) }
            let prompt = prompts[key] ?? ""
            let spawn = ["spawnAgent", "spawn_agent"].contains(action)
            let source = locate(sender)
            var names: [String] = []
            for id in ids where id != sender {
                let snapshot = states[id] as? Obj
                if snapshot?["status"] as? String == "notFound" { continue }
                let child = locate(id, owner: spawn ? sender : nil)
                if spawn {
                    if !prompt.isEmpty { members[child].task = prompt }
                    if !field("model").isEmpty { members[child].model = field("model") }
                } else if !prompt.isEmpty {
                    let from = members[source].title
                    members[child].record("← " + from, prompt, state, id: "msg-" + key)
                }
                names.append(members[child].title)
                if !spawn, ended, let status = snapshot?["status"] as? String {
                    let next = Phase.parse(status)
                    if next != .unknown && (next != .running || action == "followupTask" || action == "resumeAgent") {
                        members[child].mark(next)
                    }
                    if let result = snapshot?["message"] as? String, !result.isEmpty {
                        members[child].result = String(result.prefix(16384))
                    }
                }
                if ended && action == "closeAgent" && state == .done { members[child].mark(.stopped) }
            }
            members[source].record(
                action + (names.isEmpty ? "" : " → " + names.joined(separator: ", ")), prompt, state, id: key)
            if ended {
                receivers[key] = nil
                prompts[key] = nil
            }
        case "subAgentActivity":
            guard let id = field("agentThreadId").nonempty, id != root, field("agentPath") != "/root" else { return }
            let kind = field("kind")
            let child = locate(id, owner: kind == "started" ? actor : nil)
            if let name = field("agentPath").split(separator: "/").last { members[child].name = String(name) }
            if !field("model").isEmpty { members[child].model = field("model") }
            if ["completed", "interrupted"].contains(kind) { members[child].mark(.parse(kind)) }
        case "agent_message", "agentMessage", "plan":
            guard ended, !field("text").isEmpty else { return }
            members[i].record(type == "plan" ? "Plan" : "Message", field("text"), state, id: key)
            if type != "plan" && field("phase") != "commentary" {
                members[i].result = String(field("text").prefix(16384))
            }
        case "commandExecution", "command_execution":
            let output = field("aggregatedOutput").nonempty ?? field("aggregated_output")
            members[i].record(
                "Shell", field("command") + (output.isEmpty ? "" : "\n" + String(output.suffix(4000))), state, id: key
            )
        case "fileChange", "file_change":
            members[i].record(
                "Files",
                ToolPresentation.details(item,kind:type) ?? "", state,
                id: key)
        case "mcpToolCall", "mcp_tool_call", "dynamicToolCall":
            members[i].record(field("server").nonempty ?? "Tool", [HomeTool(rawValue:field("tool")) == nil ? field("tool") : nil, ToolPresentation.details(item,kind: type)].compactMap{$0}.joined(separator:"\n"), state == .done && ToolPresentation.toolFailed(item) ? .failed : state, id: key)
        case "webSearch", "web_search": members[i].record("Search", field("query"), state, id: key)
        default: break
        }
    }

    private mutating func stream(_ type: String, _ obj: Obj) {
        // Claude sidechains reference the spawning tool before they announce a task ID.
        let toolID = obj["tool_use_id"] as? String
        let taskID = obj["task_id"] as? String ?? obj["agent_id"] as? String
        if let taskID, let toolID { aliases[taskID] = toolID }
        let raw =
            obj["parent_tool_use_id"] as? String ?? obj["subagent_id"] as? String ?? obj["agent_id"] as? String
            ?? root
        let owner = aliases[raw] ?? raw
        if let kind = obj["subtype"] as? String, kind.hasPrefix("task_"), let id = toolID ?? taskID {
            let i = locate(aliases[id] ?? id, owner: owner)
            if let desc = obj["description"] as? String { members[i].task = String(desc.prefix(4096)) }
            if let text = obj["summary"] as? String {
                members[i].record("Message", text)
                members[i].result = String(text.prefix(16384))
            }
            if let status = obj["status"] as? String { members[i].mark(.parse(status)) }
            return
        }
        let i = locate(owner)
        let msg = obj["message"] as? Obj ?? obj
        if type == "assistant" || type == "user" || type == "message" || type == "tool_use" || type == "tool_result" {
            let blocks = msg["content"] as? [Obj] ?? [obj]
            for block in blocks {
                let kind = block["type"] as? String
                if kind == "tool_use" {
                    let key = block["id"] as? String ?? block["tool_id"] as? String ?? UUID().uuidString
                    let name = block["name"] as? String ?? block["tool_name"] as? String ?? "Tool"
                    let args = block["input"] as? Obj ?? block["parameters"] as? Obj ?? [:]
                    if ["Agent", "Task", "spawn_subagent", "invoke_subagent", "delegate_to_agent"].contains(name) {
                        let j = locate(key, owner: owner)
                        members[j].name = args["subagent_type"] as? String ?? args["description"] as? String ?? name
                        members[j].task = String(
                            (args["prompt"] as? String ?? args["task"] as? String ?? "").prefix(4096))
                        members[j].model = args["model"] as? String ?? ""
                    }
                    members[i].record(
                        name,
                        args["command"] as? String ?? args["file_path"] as? String ?? args["description"] as? String
                            ?? "", .running, id: key)
                } else if kind == "tool_result",
                    let key = block["tool_use_id"] as? String ?? block["tool_id"] as? String
                {
                    let state: Phase = block["is_error"] as? Bool == true ? .failed : .done
                    let text =
                        block["content"] as? String
                        ?? (block["content"] as? [Obj] ?? []).compactMap { $0["text"] as? String }.joined(
                            separator: "\n")
                    if let j = members.firstIndex(where: { $0.id == key }) {
                        members[j].mark(state)
                        if !text.isEmpty { members[j].result = String(text.prefix(16384)) }
                    }
                    if let k = members[i].entries.lastIndex(where: { $0.id == key }) {
                        members[i].entries[k].phase = state
                        let old = members[i].entries[k]
                        if let detail=ToolPresentation.details(block,kind:old.label) {
                            members[i].entries[k].body = String((old.body+"\n"+detail).prefix(8192))
                        }
                    }
                } else if type != "user", let text = block["text"] as? String ?? block["content"] as? String,
                    kind != "thinking"
                {
                    members[i].record("Message", text)
                }
            }
        }
    }
}

extension WorkJournal {
    // The primary task may contain the assembled Home prompt. It is neither
    // a child message nor part of the conversation's execution transcript.
    var homeActivity: WorkJournal? {
        guard !children.isEmpty else { return nil }
        var copy = WorkJournal(primary?.name ?? "MemoraX Work")
        copy.identify(root)
        copy.members[0].phase = primary?.phase ?? .unknown
        copy.members[0].started = primary?.started ?? copy.members[0].started
        copy.members[0].finished = primary?.finished
        copy.members[0].model = primary?.model ?? ""
        for step in activity?.steps ?? [] {
            let title = step.kind == .tool ? step.text : step.kind.rawValue
            copy.members[0].record(title, step.detail ?? step.text, step.state, id: step.id)
        }
        copy.tokens = tokens
        copy.members += children
        return copy
    }
}

extension String {
    fileprivate var nonempty: String? { isEmpty ? nil : self }
}
