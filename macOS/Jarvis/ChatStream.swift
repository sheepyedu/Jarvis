import Foundation

/// Save user-facing summaries, commentary, plans and filtered execution metadata.
/// The text in progress stays in memory and is never used as conversation history.
struct ChatActivity: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case summary, update, plan, tool }
    struct Step: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let kind: Kind
        var text: String
        var state: WorkJournal.Phase
        var detail: String? = nil
        var generatedImage:String? = nil
    }
    var id = UUID()
    var started = Date()
    var ended: Date?
    var firstTextAt: Date?
    // Never retain free-form error payloads, server headers or prompts.
    enum Retry: String, Codable, Sendable { case overload, rateLimit, transport }
    var retry: Retry?
    var retries: Int?
    var lastSignal: Date?
    var steps: [Step] = []
    var phase: WorkJournal.Phase = .running
    var completedTools: [String] {
        var seen = Set<String>()
        return steps.filter {
            $0.kind == .tool && $0.state == .done && HomeTool(rawValue: $0.text) != nil
                && seen.insert($0.text).inserted
        }.map(\.text)
    }
    mutating func finish(_ value: WorkJournal.Phase) {
        guard ended == nil else { return }
        phase = value
        ended = Date()
        retry = nil
        for i in steps.indices where steps[i].state == .running {
            steps[i].state = value == .done && steps[i].kind == .tool ? .unknown : value
        }
    }
}

struct ChatFrame: Equatable, Sendable {
    var activity = ChatActivity()
    var text = "" {
        didSet {
            if !text.isEmpty && activity.firstTextAt == nil { activity.firstTextAt = Date() }
        }
    }
    var version = 0
}

/// A turn-local accumulator. Only the UI clock takes snapshots, independent of the token rate.
final class ChatStream: @unchecked Sendable {
    typealias Obj = WorkBridge.Dict
    private let lock = NSLock()
    private var frame = ChatFrame()
    private var messageID = ""
    private var comments = Set<String>()
    private var completed = Set<String>()
    private var claudeID = ""
    private var claudeBlocks = [Int: String]()
    private var openedTools = [String: String]()
    private var pendingClaude = ""
    private var progress: (@Sendable (HomeTool) -> Void)?
    var snapshot: ChatFrame { lock.withLock { frame } }
    func isCommentary(_ id: String) -> Bool { lock.withLock { comments.contains(id) } }

    func completedSegment(_ text:String) {
        lock.withLock { record("goal-"+UUID().uuidString,.update,text,.done) }
    }
    func nextSegment() {
        lock.withLock {
            if !frame.text.isEmpty,frame.activity.steps.last?.text != frame.text {
                record("prior:"+UUID().uuidString,.update,frame.text,.done)
            }
            frame.text = ""
            messageID = ""
            comments.removeAll()
            completed.removeAll()
            claudeID = ""
            pendingClaude = ""
            claudeBlocks.removeAll()
            frame.version += 1
        }
    }
    func observe(_ report: @escaping @Sendable (HomeTool) -> Void) { lock.withLock { progress = report } }
    func finish(_ state: WorkJournal.Phase = .done) -> ChatActivity {
        lock.withLock {
            frame.activity.finish(state)
            return frame.activity
        }
    }
    @MainActor func watch(additionalVersion: @escaping @MainActor () -> Int = { 0 }, _ update: @escaping @MainActor (ChatFrame) -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            var seen = -1, priorVersion = -1
            while !Task.isCancelled {
                let next = snapshot
                let revision = additionalVersion()
                if next.version != seen || revision != priorVersion {
                    priorVersion = revision
                    seen = next.version
                    update(next)
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }
    // An unphased message becomes progress once another message or a tool
    // starts. A late "completed" for that item can then only update its own row.
    private func promote(_ key:String) {
        guard !frame.text.isEmpty else{return}
        if !messageID.isEmpty {comments.insert(messageID)}
        record("u:"+key,.update,frame.text,.done)
        frame.text=""
        messageID=""
        frame.version+=1
    }
    private func record(
        _ id: String, _ kind: ChatActivity.Kind, _ text: String, _ state: WorkJournal.Phase, append: Bool = false
    ) {
        guard !text.isEmpty || kind == .tool else { return }
        if let i = frame.activity.steps.lastIndex(where: { $0.id == id }) {
            guard frame.activity.steps[i].state == .running || !append && state != .running else { return }
            if !text.isEmpty {
                if kind == .update {
                    if append {frame.activity.steps[i].text += text}
                    else if !frame.activity.steps[i].text.hasPrefix(text) {frame.activity.steps[i].text=text}
                } else {
                    let previous=append ? frame.activity.steps[i].text : ""
                    frame.activity.steps[i].text=String((previous+text).prefix(8192))
                }
            }
            frame.activity.steps[i].state = state
        } else {
            frame.activity.steps.append(.init(id: id, kind: kind, text: kind == .update ? text : String(text.prefix(8192)), state: state))
            if frame.activity.steps.count > 64 {
                let i = frame.activity.steps.count - 65
                if frame.activity.steps[i].kind == .tool {frame.activity.steps[i].detail=nil}
            }
        }
        frame.version += 1
    }
    private func tool(_ id: String, _ raw: String, _ state: WorkJournal.Phase, _ payload:Obj = [:]) {
        let name = raw.components(separatedBy: "__").last ?? raw
        let label =
            HomeTool(rawValue: name)?.rawValue
            ?? (["Read", "Edit", "Write", "Bash", "Glob", "Grep", "Agent", "Task", "WebSearch", "WebFetch"].contains(
                name) ? name : ToolPresentation.title(name) ?? "tool")
        let key = "t:" + id
        let previous=openedTools[id]
        let actual = previous == "tool" && !raw.isEmpty ? label : previous ?? label
        openedTools[id] = actual
        if state == .running, let value = HomeTool(rawValue: actual) { progress?(value) }
        record(key, .tool, actual, state == .done && ToolPresentation.toolFailed(payload) ? .failed : state)
        let kind=payload["kind"] as? String ?? payload["type"] as? String ?? actual
        if let detail=ToolPresentation.details(payload,kind:kind=="tool_result" ? actual : kind,tool:actual),
           let i=frame.activity.steps.lastIndex(where:{$0.id==key}) {
            let prior=frame.activity.steps[i].detail ?? ""
            if HomeTool(rawValue:actual) != nil, detail.hasPrefix(actual) {
                var lines = prior.isEmpty ? [] : prior.components(separatedBy:"\n")
                for line in detail.components(separatedBy:"\n") where !lines.contains(line) { lines.append(line) }
                frame.activity.steps[i].detail = String(lines.joined(separator:"\n").prefix(7168))
            } else {
                frame.activity.steps[i].detail = prior.isEmpty || detail.hasPrefix(prior) ? detail : String((prior+"\n"+detail).prefix(7168))
            }
        }
    }
    func codex(_ method: String, _ p: Obj) {
        lock.withLock {
            if method == "turn/started" { frame.version += 1 }
            if method == "error", p["willRetry"] as? Bool == true {
                let cause = p["error"] as? Obj
                let info = cause?["codexErrorInfo"] as? String
                let msg = (cause?["message"] as? String ?? "").lowercased()
                if info == "serverOverloaded" || msg.contains("overloaded") || msg.contains("high demand") {
                    frame.activity.retry = .overload
                } else if info == "rateLimitExceeded" {
                    frame.activity.retry = .rateLimit
                } else {
                    frame.activity.retry = .transport
                }
                frame.activity.retries = (frame.activity.retries ?? 0) + 1
                frame.activity.lastSignal = Date()
                frame.version += 1
                return
            }
            if method.hasPrefix("item/") || method == "turn/completed" {
                if frame.activity.retry != nil { frame.activity.retry = nil; frame.version += 1 }
                frame.activity.lastSignal = Date()
            }
            let item = p["item"] as? Obj ?? [:]
            let id = p["itemId"] as? String ?? item["id"] as? String ?? "message"
            let delta = p["delta"] as? String ?? ""
            switch method {
            case "item/agentMessage/delta":
                guard !completed.contains(id) else { return }
                if comments.contains(id) {
                    record("u:" + id, .update, delta, .running, append: true)
                } else {
                    if messageID != id {
                        promote(messageID)
                        messageID = id
                    }
                    frame.text += delta
                    frame.version += 1
                }
            case "item/reasoning/summaryTextDelta":
                guard !completed.contains(id) else { return }
                record(
                    "s:" + id + ":" + String(p["summaryIndex"] as? Int ?? 0), .summary, delta, .running, append: true)
            case "item/plan/delta":
                record("p:" + id, .plan, delta, .running, append: true)
            case "item/started", "item/completed", "item/updated":
                let ended = method == "item/completed"
                let parsed = WorkJournal.Phase.parse(item["status"] as? String ?? "")
                let state: WorkJournal.Phase = parsed == .unknown ? (ended ? .done : .running) : parsed
                let kind = item["type"] as? String ?? ""
                if ["mcpToolCall","dynamicToolCall","mcp_tool_call","commandExecution","command_execution","fileChange","file_change","webSearch","web_search"].contains(kind),
                   openedTools[id]==nil,!messageID.isEmpty {promote(messageID)}
                switch kind {
                case "agentMessage", "agent_message":
                    if !comments.contains(id),!messageID.isEmpty,messageID != id,!completed.contains(id) {promote(messageID)}
                    if item["phase"] as? String == "commentary" {
                        if messageID==id {promote(id)}
                        comments.insert(id)
                    }
                    guard ended else { return }
                    completed.insert(id)
                    let text = item["text"] as? String ?? ""
                    if comments.contains(id) {
                        record("u:" + id, .update, text, .done)
                        if messageID == id {
                            frame.text = ""
                            frame.version += 1
                        }
                    } else if !text.isEmpty {
                        messageID = id
                        if !frame.text.hasPrefix(text) {frame.text=text}
                        frame.version += 1
                    }
                case "imageGeneration":
                    let key="image:"+id
                    if !messageID.isEmpty,!frame.activity.steps.contains(where:{$0.id==key}) {promote(messageID)}
                    record(key,.update,"Image",state)
                    if let path=item["savedPath"] as? String,path.utf8.count<=8192,
                       state != .failed,let index=frame.activity.steps.lastIndex(where:{$0.id==key}) {
                        frame.activity.steps[index].generatedImage=path
                    }
                case "reasoning":
                    guard ended else { return }
                    completed.insert(id)
                    for (index, summary) in (item["summary"] as? [String] ?? []).enumerated() {
                        record("s:" + id + ":" + String(index), .summary, summary, .done)
                    }
                case "plan": record("p:" + id, .plan, item["text"] as? String ?? "", state)
                case "mcpToolCall", "dynamicToolCall", "mcp_tool_call": tool(id, item["tool"] as? String ?? "", state,item)
                case "commandExecution", "command_execution": tool(id, HomeTool.command.rawValue, state,item)
                case "fileChange", "file_change": tool(id, HomeTool.file.rawValue, state,item)
                case "webSearch", "web_search": tool(id, HomeTool.web.rawValue, state,item)
                default: break
                }
            default: break
            }
        }
    }
    func claude(_ obj: Obj) {
        lock.withLock {
            guard obj["parent_tool_use_id"] as? String == nil, obj["subagent_id"] as? String == nil,
                obj["agent_id"] as? String == nil
            else { return }
            let type = obj["type"] as? String
            if type == "stream_event", let event = obj["event"] as? Obj {
                let index = event["index"] as? Int ?? 0
                switch event["type"] as? String {
                case "message_start":
                    claudeID = (event["message"] as? Obj)?["id"] as? String ?? UUID().uuidString
                    claudeBlocks.removeAll()
                case "content_block_start":
                    if let block = event["content_block"] as? Obj, block["type"] as? String == "tool_use",
                        let id = block["id"] as? String
                    {
                        promote(claudeID)
                        pendingClaude=""
                        claudeBlocks.removeAll()
                        tool(id, block["name"] as? String ?? "", .running,block)
                    }
                case "content_block_delta":
                    guard let delta = event["delta"] as? Obj, delta["type"] as? String == "text_delta",
                        let piece = delta["text"] as? String
                    else { return }
                    if messageID != claudeID {
                        messageID = claudeID
                        frame.text = ""
                    }
                    let single = claudeBlocks.isEmpty || (claudeBlocks.count == 1 && claudeBlocks[index] != nil)
                    claudeBlocks[index, default: ""] += piece
                    if single {
                        frame.text += piece
                    } else {
                        frame.text = claudeBlocks.keys.sorted().compactMap { claudeBlocks[$0] }.joined(
                            separator: "\n")
                    }
                    frame.version += 1
                default: break
                }
            } else if let msg = obj["message"] as? Obj, let blocks = msg["content"] as? [Obj] {
                let message = msg["id"] as? String ?? claudeID
                for block in blocks {
                    switch block["type"] as? String {
                    case "text" where type == "assistant":
                        if let text = block["text"] as? String, !text.isEmpty {
                            if claudeBlocks.isEmpty || messageID != message {
                                frame.text = text
                                messageID = message
                                frame.version += 1
                            }
                            pendingClaude = frame.text
                        }
                    case "tool_use" where type == "assistant":
                        if !pendingClaude.isEmpty {
                            record("u:" + message, .update, pendingClaude, .done)
                            pendingClaude = ""
                            frame.text = ""
                            frame.version += 1
                        }
                        tool(block["id"] as? String ?? message, block["name"] as? String ?? "", .running,block)
                    case "tool_result":
                        if let id = block["tool_use_id"] as? String {
                            tool(id, "", block["is_error"] as? Bool == true ? .failed : .done,block)
                        }
                    default: break
                    }
                }
            }
        }
    }
    func acp(_ event: Obj) {
        lock.withLock {
            switch event["sessionUpdate"] as? String {
            case "agent_message_chunk":
                if let content = event["content"] as? Obj, let text = content["text"] as? String {
                    frame.text += text
                    frame.version += 1
                }
            case "tool_call", "tool_call_update":
                guard let id = event["toolCallId"] as? String else { return }
                if openedTools[id]==nil {promote("acp:"+id)}
                let args = event["rawInput"] as? Obj ?? event["args"] as? Obj
                let name = args?["ToolName"] as? String ?? event["title"] as? String ?? event["kind"] as? String ?? ""
                var payload = event
                if let input = args?["Arguments"] { payload["input"] = input }
                if let output = event["rawOutput"] { payload["result"] = output }
                tool(id, name, .parse(event["status"] as? String ?? "running"), payload)
            default: break
            }
        }
    }
}
