import Foundation

public enum SyncError: Error, Equatable, Sendable {
    case invalidMutation, unknownItem, invalidReceipt, invalidDelta, inconsistentSnapshot
}

public enum ConflictChoice: Sendable { case keepMobile, useMac }

public struct OutboxMutation: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case queued
        case needsConfirmation = "needs_confirm"
        case conflicted
    }
    public var id: String { opId }
    public internal(set) var opId: String
    public let op: String
    public internal(set) var body: MobileBody
    public internal(set) var baseRev: Int?
    public internal(set) var queuedAt: Date
    public let highRisk: Bool
    public internal(set) var isPrivate: Bool
    public internal(set) var status: Status = .queued
    public internal(set) var attempts = 0
    public internal(set) var confirmed = false

    var entity: String { String(op.prefix(while: { $0 != "." })) }
    var entityID: String? { body[entity + "_id"]?.string ?? body["id"]?.string }
    // A create has no server ID yet. The optimistic row is keyed by its operation ID.
    var localID: String? {
        if let entityID { return entityID }
        if op == "chat.send" && body["new_chat"] == true || op == "todo.create" || op == "memory.create" {
            return opId
        }
        return nil
    }
    var referencedIDs: [String] {
        if op == "memory.organize" { return body["ids"]?.array?.compactMap(\.string) ?? [] }
        return localID.map { [$0] } ?? []
    }
    func depends(on creator: OutboxMutation) -> Bool {
        creator.entityID == nil && creator.localID == creator.id && creator.entity == entity
            && creator.id != id && referencedIDs.contains(creator.id)
    }
    var patch: MobileBody {
        if let patch = body["patch"]?.object { return patch }
        return body.filter { !["todo_id", "memory_id", "id", "op_id", "base_rev", "confirmed"].contains($0.key) }
    }
    var envelope: MobileEnvelope {
        var payload = body
        if confirmed { payload["confirmed"] = true }
        return .init(
            op: op, opId: opId, baseRev: baseRev, ts: Int64(queuedAt.timeIntervalSince1970 * 1000), body: payload)
    }

    static func sensitive(_ value: JSONValue) -> Bool {
        switch value {
        case .array(let a): return a.contains(where: sensitive)
        case .object(let object):
            return object.contains { key, child in
                let field = key.replacingOccurrences(of: "_", with: "").lowercased()
                if ["isprivate", "private", "nevercache", "includeprivate"].contains(field), child.bool != false {
                    return true
                }
                if ["privatereminder", "privatetaskid"].contains(field), child != .null { return true }
                return sensitive(child)
            }
        default: return false
        }
    }

    static func risky(_ op: String, _ body: MobileBody) -> Bool {
        if op == "work.launch" { return true }
        guard op == "chat.send" else { return false }
        let levels = ["full", "fullaccess", "workspacewrite", "workspace"]
        let scope = [body["access"], body["scope"], body["scope"]?["access"]]
        return scope.contains { value in
            guard let value = value?.string else { return false }
            return levels.contains(value.lowercased().filter { $0.isLetter })
        } || body["side_effect_tools"]?.bool == true || !(body["tools"]?.array ?? []).isEmpty
    }
}

extension SyncSnapshot {
    var publicView: Self {
        var copy = self
        copy.memories.removeAll { $0.isPrivate }
        copy.todos.removeAll { $0.privateTaskID != nil }
        return copy
    }

    func version(entity: String, id: String) throws -> MobileBody? {
        if entity == "todo", let item = todos.first(where: { $0.id == id }) { return try MobileJSON.body(item) }
        if entity == "memory", let item = memories.first(where: { $0.id == id }) { return try MobileJSON.body(item) }
        return nil
    }

    /// Apply a mutation on a clean projection. A receipt may supply only the new
    /// revision and the permanent ID, including for server-assigned create IDs.
    mutating func project(_ item: OutboxMutation, receipt: MobileBody = [:]) throws {
        let id = receipt[item.entity + "_id"]?.string ?? receipt["id"]?.string ?? item.entityID ?? item.opId
        let patch = item.patch
        let rev = receipt["rev"]?.int
        let at = item.queuedAt
        switch item.op {
        case "todo.create", "todo.update", "todo.resolve_proposal":
            var row = todos.first { $0.id == id }
            if row == nil && item.op == "todo.create" {
                guard let text = patch["text"]?.string else { throw SyncError.invalidMutation }
                row = .init(id: id, text: text, created: at)
            }
            guard var value = row, rev == nil || (rev ?? 0) > value.rev else { return }
            if let text = patch["text"]?.string { value.text = text }
            if let due = patch["due"] { value.due = try Self.date(due) }
            if let priority = patch["priority"]?.bool { value.priority = priority }
            if let finished = patch["finished"] {
                if let flag = finished.bool {
                    value.finished = flag ? (value.finished ?? at) : nil
                } else {
                    value.finished = try Self.date(finished)
                }
            }
            if item.op == "todo.resolve_proposal" {
                value.proposedCompletion = nil
                if patch["accept"]?.bool == true { value.finished = at }
            }
            if let rev {
                value.rev = rev
                for field in patch.keys { value.fieldRevs[field] = rev }
            }
            todos.upsert(value)
        case "todo.delete": todos.removeAll { $0.id == id }
        case "memory.create", "memory.update":
            var row = memories.first { $0.id == id }
            if row == nil && item.op == "memory.create" {
                guard let title = patch["title"]?.string else { throw SyncError.invalidMutation }
                row = .init(id: id, title: title, category: .knowledge, updated: at)
            }
            guard var value = row, rev == nil || (rev ?? 0) > value.rev else { return }
            if let title = patch["title"]?.string { value.title = title }
            if let body = patch["body"]?.string { value.body = body }
            if let category = patch["category"]?.string.flatMap(MobileMemoryCategory.init) { value.category = category }
            if let group = patch["people_group"]?.string.flatMap(MobilePeopleGroup.init) { value.peopleGroup = group }
            if let isPrivate = patch["is_private"]?.bool { value.isPrivate = isPrivate }
            if let fields = patch["fields"] { value.fields = try fields.decode([String: String].self) }
            if let state = patch["state"]?.int { value.state = state }
            // Old queued intents must retain the exact payload of their original op_id.
            if patch["category"] == "life" { value.migrateLegacyLife() }
            if value.category == .tasks, let domain = patch["task_domain"]?.string {
                if value.memoryDomain == nil { value.memoryDomain = patch["memory_domain"]?.string }
                value.migrateTaskScope(domain)
            }
            if let pinned = patch["pinned"]?.bool { value.pinned = pinned }
            value.updated = at
            if let rev {
                value.rev = rev
                for field in patch.keys { value.fieldRevs[field] = rev }
            }
            if value.isPrivate || receipt["never_cache"]?.bool == true {
                memories.removeAll { $0.id == id }
            } else {
                memories.upsert(value)
            }
        case "memory.organize":
            let ids = item.body["ids"]?.array?.compactMap(\.string) ?? []
            switch item.body["action"]?.string {
            case "freeze", "archive": memories.removeAll { ids.contains($0.id) }
            case "pin", "unpin":
                for index in memories.indices where ids.contains(memories[index].id) {
                    memories[index].pinned = item.body["action"] == "pin"
                }
            case "merge":
                if let first = ids.first, let index = memories.firstIndex(where: { $0.id == first }) {
                    let rows = memories.filter { ids.contains($0.id) }
                    memories[index].body = rows.map { $0.body.isEmpty ? $0.title : $0.body }.joined(separator: "\n\n")
                    memories.removeAll { $0.id != first && ids.contains($0.id) }
                }
            default: break
            }
        case "chat.send", "chat.steer":
            guard let text = item.body["text"]?.string else { return }
            var chat = chats.first(where: { $0.id == id }) ?? MobileChat(id: id)
            chat.entries.upsert(.init(id: item.opId, user: true, text: text, time: at), prepend: false)
            chat.updated = at
            chat.preview = text
            chat.running = true
            chats.upsert(chat)
        case "chat.stop":
            if let i = chats.firstIndex(where: { $0.id == id }) { chats[i].running = false }
        case "dream.action":
            if let itemID = item.body["item_id"]?.string {
                dreamDigest?.questions.removeAll { $0.id == itemID }
                dreamDigest?.proposals.removeAll { $0.id == itemID }
            }
        default: break
        }
    }

    private static func date(_ value: JSONValue) throws -> Date? {
        if value == .null { return nil }
        if let s = value.string, s.count == 10 { return try Date(s, strategy: .iso8601.year().month().day()) }
        return try value.decode(Date.self)
    }

    mutating func applyServer(_ op: String, _ body: MobileBody) throws {
        let entity = String(op.prefix(while: { $0 != "." }))
        let key = entity == "work" ? "session_id" : entity + "_id"
        var row = body[entity]?.object ?? body
        if row["id"] == nil { row["id"] = row[key] ?? body[key] }
        let value = JSONValue.object(row)
        let id = row["id"]?.string
        switch op {
        case "todo.delete": todos.removeAll { $0.id == id }
        case "memory.delete": memories.removeAll { $0.id == id }
        case "chat.delete": chats.removeAll { $0.id == id }
        case "work.delete": workSessions.removeAll { $0.id == id }
        case "todo.create", "todo.update", "todo.upsert":
            let todo = try value.decode(MobileTodo.self)
            if todo.privateTaskID != nil {
                todos.removeAll { $0.id == todo.id }
            } else if !todos.contains(where: { $0.id == todo.id && $0.rev > todo.rev }) {
                todos.upsert(todo)
            }
        case "memory.create", "memory.update", "memory.upsert":
            if row["is_private"]?.bool == true || row["never_cache"]?.bool == true {
                memories.removeAll { $0.id == id }
            } else {
                let memory = try value.decode(MobileMemory.self)
                if !memories.contains(where: { $0.id == memory.id && $0.rev > memory.rev }) { memories.upsert(memory) }
            }
        case "chat.update", "chat.create":
            var chat = try value.decode(MobileChat.self)
            if row["entries"] == nil { chat.entries = chats.first { $0.id == id }?.entries ?? [] }
            chats.upsert(chat)
        case "chat.delta", "chat.done":
            if let i = chats.firstIndex(where: { $0.id == id }) {
                chats[i].running = op != "chat.done"
                if let text = row["text"]?.string {
                    let prefix = row["reset"]?.bool == true ? "" : chats[i].preview ?? ""
                    chats[i].preview = prefix + text
                }
            }
        case "work.update", "work.create":
            var work = try value.decode(MobileWorkSession.self)
            if row["lines"] == nil, let previous = workSessions.first(where: { $0.id == id }) {
                work.lines = previous.lines
                work.liveText = previous.liveText
                work.hasOlder = previous.hasOlder
            }
            workSessions.upsert(work)
        case "dream.status", "dream.update": dreamDigest = try value.decode(MobileDreamDigest.self)
        case "review.update": dailyReview = try value.decode(MobileDailyReview.self)
        case "preferences.update": preferences = try value.decode(MobilePreferences.self)
        default: break
        }
    }
}

extension Array where Element: Identifiable {
    fileprivate mutating func upsert(_ value: Element, prepend: Bool = true) {
        if let i = firstIndex(where: { $0.id == value.id }) {
            self[i] = value
        } else if prepend {
            insert(value, at: 0)
        } else {
            append(value)
        }
    }
}
