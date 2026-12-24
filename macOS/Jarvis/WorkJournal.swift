import Foundation

// Native Swift port of Orca's collab receiver merge, late child ownership and transcript groups.
// See Resources/Orca-LICENSE.txt and Work.md. Never display hidden reasoning or raw tool payloads.
struct WorkJournal: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case running, done, failed, stopped, unknown
        static func parse(_ s: String?) -> Self {
            switch s?.lowercased() {
            case "completed", "success", "succeeded", "done", "finished": return .done
            case "failed", "errored", "error", "notfound", "failure": return .failed
            case "interrupted", "cancelled", "canceled", "stopped", "shutdown", "killed": return .stopped
            case "inprogress", "running", "started", "pendinginit", "working", "pending": return .running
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

extension String {
    fileprivate var nonempty: String? { isEmpty ? nil : self }
}
