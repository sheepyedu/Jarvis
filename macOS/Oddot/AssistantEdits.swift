import CoreFoundation
import CryptoKit
import Foundation

/// Shared by the full-access home session and Dreaming. Only the app's main actor
/// may apply edits. JSON-RPC handlers must not independently rewrite the stores.
@MainActor
enum AssistantEdits {
    typealias Object = [String: Any]
    enum Failure: String, Error, CustomStringConvertible {
        case invalid = "invalid_arguments"
        case missing = "record_not_found"
        case duplicate = "duplicate_record"
        case stale = "revision_conflict"
        case badLink = "invalid_memory_link"
        case storage = "storage_error"
        case protected = "protected_record"
        var description: String { rawValue }
    }

    nonisolated static var definitions: [Object] {
        func text(_ size: Int, _ description: String = "") -> Object {
            ["type": "string", "maxLength": size, "description": description]
        }
        func tool(_ name: String, _ detail: String, _ fields: Object, _ required: [String]) -> Object {
            let schema: Object = [
                "type": "object", "properties": fields, "required": required, "additionalProperties": false,
            ]
            return [
                "name": name, "description": detail, "inputSchema": schema,
                "annotations": [
                    "readOnlyHint": false, "destructiveHint": !name.hasSuffix("_create"),
                    "openWorldHint": false,
                ],
            ]
        }
        let id = text(36, "UUID. For creation, optionally supply a stable new UUID for retries.")
        let revision = text(64, "Exact current revision from a fresh read. Re-read before resolving conflicts.")
        let date = text(40, "ISO 8601 with a timezone or a local YYYY-MM-DD. Empty string clears the date.")
        let bool: Object = ["type": "boolean"]
        let ids: Object = ["type": "array", "items": id, "uniqueItems": true, "maxItems": 256]
        let labels = MemoryCategory.allCases.map { category in
            category.rawValue + ": " + category.states.map { $0.1 }.joined(separator: ", ")
        }.joined(separator: "; ")
        let fieldNames = Dictionary(uniqueKeysWithValues: (0..<6).map { (String($0), text(4000)) })
        var memory: Object = [
            "id": id, "title": text(300), "body": text(32000),
            "source": text(1024, "Evidence locator or provenance."),
            "category": ["type": "string", "enum": MemoryCategory.allCases.map(\.rawValue)],
            "state": [
                "type": "integer", "minimum": 0, "maximum": 6, "description": "Zero-based by category. " + labels,
            ],
            "fields": [
                "type": "object", "additionalProperties": false, "properties": fieldNames,
                "description":
                    "Patch by zero-based field index from memory_catalog. Empty text clears just that field.",
            ],
            "isPrivate": ["type":"boolean","default":false,"description":OddotMCP.privacy] as Object, "pinned": bool, "occurred": date, "links": ids,
            "importance": [
                "type": "integer", "minimum": 0, "maximum": 2,
                "description": "Knowledge or tasks only. 0 low, 1 normal, 2 important.",
            ],
            "taskDomain": ["type": "string", "enum": ["work", "life"], "description": "Tasks only."],
            "memoryDomain": ["type": "string", "enum": ["work", "life", "mixed"], "description": "Information scope across all memory categories."],
            "due": date,
            "peopleGroup": ["type": "string", "enum": ["friends", "family"]],
            "heatOverride": [
                "type": "integer", "minimum": -1, "maximum": 100,
                "description": "People only. -1 restores automatic placement.",
            ],
        ]
        var todo: Object = [
            "id": id, "text": text(1600), "due": date, "priority": bool, "done": bool,
            "taskDomain": ["type": "string", "enum": ["work", "life"]],
            "source": text(512, "Source summary for the task history. Existing evidence is retained."),
        ]
        let makeMemory = tool(
            "memory_create",
            "Create a memory. Use people for a person or projects for a project. Check for existing records first. Use existing UUIDs for links.",
            memory, ["category", "title"])
        let makeTodo = tool(
            "todo_create", "Add a desktop to-do. Provide due only with evidence. Default is open.",
            todo, ["text"])
        memory["isPrivate"] = ["type":"boolean","description":"Omit to keep the current access setting. " + OddotMCP.privacy] as Object
        memory["expectedRevision"] = revision
        memory["frozen"] = [
            "type": "boolean",
            "description":
                "true hides a record from normal views. Read with includeFrozen=true and set false to restore. Omit to preserve its current state.",
        ]
        memory["appendBody"] = text(16000, "Add a paragraph without replacing body. Mutually exclusive with body.")
        memory["addLinks"] = ids
        memory["removeLinks"] = ids
        todo["expectedRevision"] = revision
        return [
            makeMemory,
            tool(
                "memory_merge",
                "Combine two active memories of the same category. Keep id, remove sourceID, redirect links and retain citations. Read both immediately before use. Provide the complete concise merged body.",
                [
                    "id": id, "expectedRevision": revision, "sourceID": id, "sourceRevision": revision,
                    "body": text(32000), "reason": text(500),
                ],
                ["id", "expectedRevision", "sourceID", "sourceRevision", "body", "reason"]),
            tool(
                "memory_delete",
                "Remove an active memory and its links. Never deletes source data. Only for explicitly requested deletion or confirmed obsolete material in an authorized cleanup.",
                ["id": id, "expectedRevision": revision, "reason": text(500)],
                ["id", "expectedRevision", "reason"]),
            tool(
                "memory_update",
                "Edit one memory by ID from memory_get. Category is immutable. Omitted fields stay unchanged. Use addLinks/removeLinks for explicit changes. Replacing links preserves hidden relationships.",
                memory, ["id", "expectedRevision"]),
            makeTodo,
            tool(
                "todo_update",
                "Patch a to-do by UUID and fresh revision from desktop_search. Look up a numbered to-do with kind=todos and query=#N first. true for done proposes completion pending explicit user confirmation. false reopens it. Omitted fields stay unchanged.",
                todo, ["id", "expectedRevision"]),
        ]
    }

    // Tokens survive relaunch and identify the exact persisted version, including
    // changes to metadata made outside the assistant, without exposing that metadata.
    nonisolated static func revision(_ row: MemoryRecord) -> String { digest(row) }
    nonisolated static func revision(_ row: JournalTodo) -> String { digest(row) }

    nonisolated private static func digest<T: Encodable>(_ row: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(row) else { return "" }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func receipt(_ id: UUID, _ revision: String, created: Bool, changed: Bool) -> Object {
        ["ok": true, "id": id.uuidString, "revision": revision, "changed": changed, "created": created]
    }

    private static func normalized(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func deadline(_ raw: String) throws -> Date? {
        guard let stamp = try date(raw) else { return nil }
        if raw.count == 10 {
            return Calendar.current.date(byAdding: .day, value: 1, to: stamp)?.addingTimeInterval(-1)
        }
        return stamp
    }
    private static func date(_ raw: String) throws -> Date? {
        if raw.isEmpty { return nil }
        // ISO8601DateFormatter normalizes some impossible dates and offsets.
        // Check the calendar day before translating a zoned timestamp to UTC.
        let day = String(raw.prefix(10))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = raw == day ? .current : TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let dayValue = formatter.date(from: day), formatter.string(from: dayValue) == day else {
            throw Failure.invalid
        }
        if day == raw { return dayValue }
        let d = ISO8601DateFormatter()
        if raw.contains(".") { d.formatOptions.insert(.withFractionalSeconds) }
        guard
            raw.range(
                of:
                    #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?(?:Z|[+-](?:(?:0[0-9]|1[0-3]):[0-5][0-9]|14:00))\z"#,
                options: .regularExpression) != nil,
            let value = d.date(from: raw)
        else { throw Failure.invalid }
        return value
    }

    // Enforce the same shapes on internal calls as on MCP, including JSON
    // NSNumber/Bool distinctions that Swift's conditional cast alone can miss.
    static func validate(_ input: Object, _ schema: Object) throws {
        guard let fields = schema["properties"] as? Object,
            (schema["required"] as? [String] ?? []).allSatisfy({ input[$0] != nil })
        else { throw Failure.invalid }
        for (key, value) in input {
            guard let rule = fields[key] as? Object else { throw Failure.invalid }
            switch rule["type"] as? String {
            case "string":
                guard let s = value as? String, s.unicodeScalars.count <= (rule["maxLength"] as? Int ?? 200),
                    !s.utf8.contains(0), (rule["enum"] as? [String])?.contains(s) ?? true
                else { throw Failure.invalid }
            case "integer":
                guard let n = value as? Int, CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID(),
                    let low = rule["minimum"] as? Int, let high = rule["maximum"] as? Int,
                    (low...high).contains(n)
                else { throw Failure.invalid }
            case "boolean":
                guard value is Bool, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else {
                    throw Failure.invalid
                }
            case "object":
                guard let sub = value as? Object else { throw Failure.invalid }
                try validate(sub, rule)
            case "array":
                guard let links = value as? [String], links.count <= 256,
                    Set(links.compactMap(UUID.init(uuidString:))).count == links.count
                else { throw Failure.badLink }
            default: throw Failure.invalid
            }
        }
    }

    private static func validateRequest(_ name: String, _ args: Object) throws -> UUID? {
        guard let tool = definitions.first(where: { $0["name"] as? String == name }),
            let schema = tool["inputSchema"] as? Object
        else { throw Failure.invalid }
        try validate(args, schema)
        let id = (args["id"] as? String).flatMap(UUID.init(uuidString:))
        if args["id"] != nil && id == nil { throw Failure.invalid }
        if name.hasSuffix("_update") && Set(args.keys).isSubset(of: ["id", "expectedRevision", "category"]) {
            throw Failure.invalid
        }
        return id
    }

    /// Dreaming preflights the entire response before applying its first edit.
    /// Identifiers, relations and completion are outside the proposal protocol.
    // A source produced from verified event IDs can exceed the single field
    // budget. Only the compact display value is bounded. retainCitations parses
    // the complete host-generated string before saving the card.
    private static func checkedFields(_ args:Object,generated:Bool)->Object {
        guard generated,let source=args["source"] as? String,source.hasPrefix("Dreaming · "),source.count>500 else{return args}
        var fields=args
        fields["source"]=String(source.prefix(500))
        return fields
    }
    static func validateCreation(name: String, args: Object) throws {
        guard name == "memory_create" || name == "todo_create",
            Set(args.keys).isDisjoint(with: ["id", "links", "done"])
        else { throw Failure.invalid }
        _ = try validateRequest(name, checkedFields(args,generated:true))
        // Blank fields in a later page must not silently erase a previous
        // page's details when two proposals are merged into one memory.
        let fields = (args["fields"] as? [String: String]) ?? [:]
        let supplied = ["body", "source", "due", "occurred"].compactMap { args[$0] as? String }
        guard (supplied + fields.values).allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw Failure.invalid }
        if name == "memory_create" {
            _ = try memoryDraft(nil, nil, args)
        } else {
            _ = try todoDraft(nil, nil, args)
        }
    }

    static func apply(
        name: String, args: Object, app: OddotStore, memories: MemoryStore,
        dreaming: Bool = false, eventTime: Date? = nil, cleanup: Bool = false, recording: Bool = false
    ) throws -> Object {
        guard !app.memoryReadOnly, !memories.dreamWriting else { throw Failure.protected }
        let id = try validateRequest(name, checkedFields(args,generated:dreaming))
        // Memory chat's routine-cleanup grant is narrower than a Dreaming pass
        // or a user's explicit one-turn edit. Validate both sides of a merge.
        if cleanup && !dreaming && name.hasPrefix("memory_") {
            var affected = Set([id].compactMap { $0 })
            if name == "memory_merge", let other = (args["sourceID"] as? String).flatMap(UUID.init(uuidString:)) {
                affected.insert(other)
            }
            guard !memories.allRecords.contains(where: {
                affected.contains($0.id) && ($0.isFrozen || $0.pinned || $0.dreamManaged != true)
            }) else { throw Failure.protected }
        }
        let prior = memories.editingThroughAssistant
        memories.editingThroughAssistant = true
        defer { memories.editingThroughAssistant = prior }
        if name == "memory_delete" || name == "memory_merge" {
            guard !dreaming, let id, let expected = args["expectedRevision"] as? String,
                let reason = args["reason"] as? String,
                !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Failure.invalid }
            return try combine(name, args, id, expected, memories, automatic: cleanup)
        }
        let create = name.hasSuffix("_create")
        if name == "memory_update",let id,let state = args["state"] as? Int,state >= 4,
           let row = memories.records.first(where:{ $0.id == id && $0.category == .tasks && $0.state < 4 }) {
            guard let rev = args["expectedRevision"] as? String, rev == revision(row),memories.matchesSavedLibrary() else {throw Failure.stale}
            if let pair = app.desk.taskPairs?.first(where:{ $0.task == id && $0.muted != true }),
               var item = app.desk.todos.first(where:{$0.id == pair.todo && $0.finished == nil}) {
                guard matchesSavedDesk(app) else {throw Failure.stale}
                let changed = item.suggestCompletion(at:Date(),reason:"",evidence:[rev],sources:["oddot"])
                if changed && !app.persistAssistantTodo(item) {throw Failure.storage}
                var result = receipt(id,rev,created:false,changed:changed)
                result["completion"] = "pending_user_confirmation"
                return result
            }
            if row.isPrivate && (row.privateReminder != nil || TaskSync.qualifies(row,at:Date())) {
                var updated = row
                var item = row.privateReminder ?? TaskSync.project(row,as:id)
                let changed = item.suggestCompletion(at:Date(),reason:"",evidence:[rev],sources:["oddot"])
                if changed {
                    updated.privateReminder = item
                    guard memories.commitConsolidation(memories.allRecords.map{$0.id == id ? updated : $0}) else {throw Failure.storage}
                }
                var result = receipt(id,revision(updated),created:false,changed:changed)
                result["completion"] = "pending_user_confirmation"
                return result
            }
        }
        if name.hasPrefix("memory_") {
            return try editMemory(create, id, args, memories, dreaming || cleanup, eventTime, recording)
        }
        return try editTodo(create, id, args, app, memories, dreaming, dreaming ? eventTime : nil)
    }

    private static func memoryDraft(_ old: MemoryRecord?, _ id: UUID?, _ args: Object) throws -> MemoryRecord {
        let requested = (args["category"] as? String).flatMap(MemoryCategory.init(rawValue:))
        guard let category = requested ?? old?.category, old == nil || old?.category == category else {
            throw Failure.invalid
        }
        let title = ((args["title"] as? String) ?? old?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Failure.invalid }
        var item =
            old
            ?? MemoryRecord(
                id: id ?? UUID(), title: title, body: "", category: category,
                source: "Oddot", isPrivate: false)
        item.title = title
        if let source = args["source"] as? String { item.source = source }
        if let body = args["body"] as? String { item.body = body.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let append = args["appendBody"] as? String {
            let text = append.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, args["body"] == nil else { throw Failure.invalid }
            if item.body != text && !item.body.hasSuffix("\n\n" + text) {
                item.body += (item.body.isEmpty ? "" : "\n\n") + text
            }
        }
        if let state = args["state"] as? Int {
            guard category.states.indices.contains(state) else { throw Failure.invalid }
            item.state = state
        }
        if let value = args["isPrivate"] as? Bool { item.isPrivate = value }
        if let value = args["pinned"] as? Bool { item.pinned = value }
        if let importance = args["importance"] as? Int {
            guard category == .tasks || category == .knowledge else { throw Failure.invalid }
            item.importance = importance
        }
        if let domain = args["taskDomain"] as? String {
            guard category == .tasks else { throw Failure.invalid }
            item.taskDomain = domain
        }
        if let domain = args["memoryDomain"] as? String {
            item.memoryDomain = domain
        }
        if let frozen = args["frozen"] as? Bool {
            item.frozenAt = frozen ? (item.frozenAt ?? Date()) : nil
            if !frozen {item.reminderArchivedInto=nil}
        }
        if let due = args["due"] as? String {
            guard category == .tasks, (args["fields"] as? [String: String])?["3"] == nil else {
                throw Failure.invalid
            }
            item.setDeadline(try deadline(due))
        }
        if let stamp = args["occurred"] as? String { item.occurred = try date(stamp) }
        if let group = args["peopleGroup"] as? String {
            guard category == .people else { throw Failure.invalid }
            item.peopleGroup = PeopleGroup(rawValue: group)
        }
        if let heat = args["heatOverride"] as? Int {
            guard category == .people else { throw Failure.invalid }
            item.heatOverride = heat < 0 ? nil : heat
        }
        for (key, value) in (args["fields"] as? [String: String]) ?? [:] {
            guard let i = Int(key), category.prompts.indices.contains(i) else { throw Failure.invalid }
            if category == .tasks && key == "3" && TaskOrder.parse(value) != nil { item.deadline = nil }
            item.fields[key] = value.isEmpty ? nil : value
        }
        if args["links"] != nil && (args["addLinks"] != nil || args["removeLinks"] != nil) { throw Failure.badLink }
        func links(_ key: String) -> [UUID] {
            (args[key] as? [String] ?? []).compactMap(UUID.init(uuidString:))
        }
        if args["links"] != nil { item.links = links("links") }
        let add = links("addLinks")
        let remove = Set(links("removeLinks"))
        guard remove.isSubset(of: item.links), remove.isDisjoint(with: add) else { throw Failure.badLink }
        item.links.removeAll { remove.contains($0) }
        for value in add where !item.links.contains(value) { item.links.append(value) }
        return item
    }

    private static func editMemory(
        _ create: Bool, _ id: UUID?, _ args: Object, _ store: MemoryStore, _ dreaming: Bool, _ at: Date?, _ recording: Bool
    ) throws -> Object {
        guard !store.error else { throw Failure.storage }
        guard store.matchesSavedLibrary() else { throw Failure.stale }
        let old = store.allRecords.first { $0.id == id }
        if create && old?.isFrozen == true { throw Failure.duplicate }
        if !create {
            guard let old else { throw Failure.missing }
            guard let rev = args["expectedRevision"] as? String, !rev.isEmpty, rev == revision(old) else {
                throw Failure.stale
            }
            if dreaming
                && ((old.isFrozen && (args["frozen"] as? Bool != false || args["source"] == nil)) || (old.isPrivate && args["isPrivate"] as? Bool == false))
            {
                throw Failure.protected
            }
        }
        var item = try memoryDraft(old, id, args)
        if dreaming, let at, args["source"] != nil {
            item.lastActivity = max(old?.activityDate ?? .distantPast, at)
        }
        if dreaming { item.retainCitations(from: old) }
        if recording {
            // Show the actual producer in the memory inspector. Preserve the
            // original source of a manually created record when adding audio.
            if let old, old.dreamManaged != true, !old.source.isEmpty,
               !old.source.hasPrefix("Just Press Record · "), !(item.originNotes ?? []).contains(old.source) {
                item.originNotes = (item.originNotes ?? []) + [old.source]
            }
            item.source = item.source.replacingOccurrences(
                of: "Dreaming · ", with: "Just Press Record · ", options: .anchored)
        }
        if args["links"] != nil, let old {
            item.links = store.memoryIndex.mergingVisibleLinks(item.links, previous: old.links)
        }
        let valid = Set(store.allRecords.map(\.id)).subtracting([item.id])
        guard Set(item.links).isSubset(of: valid) else { throw Failure.badLink }
        if dreaming
            && !Set(item.links).symmetricDifference(old?.links ?? []).isDisjoint(with: store.memoryIndex.frozenIDs)
        {
            throw Failure.protected
        }
        if let old, item == old { return receipt(old.id, revision(old), created: false, changed: false) }
        if create && old != nil { throw Failure.duplicate }
        item.dreamManaged = recording && old != nil ? old?.dreamManaged : (dreaming ? true : nil)
        if old == nil || old?.title != item.title {
            let duplicates = store.allRecords.filter {
                $0.id != item.id && $0.category == item.category && normalized($0.title) == normalized(item.title)
            }
            if let row = duplicates.first {
                if create && id == nil && duplicates.count == 1 && !row.isFrozen {
                    var copy = item
                    copy.id = row.id
                    copy.updated = row.updated
                    if copy == row { return receipt(row.id, revision(row), created: false, changed: false) }
                }
                throw Failure.duplicate
            }
        }
        guard store.saveCompleteRecord(item), let saved = store.allRecords.first(where: { $0.id == item.id }) else {
            throw Failure.storage
        }
        return receipt(saved.id, revision(saved), created: old == nil, changed: true)
    }

    /// The desk file contains chats and tracking data alongside tasks. A user edit
    /// in another process must not be overwritten by an unrelated to-do mutation.
    static func matchesSavedDesk(_ app: OddotStore) -> Bool {
        let file = app.home.appendingPathComponent("desk-v1.json")
        let data: PersonalDesk
        do {
            data = try JSONDecoder().decode(PersonalDesk.self, from: Data(contentsOf: file, options: .mappedIfSafe))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { data = PersonalDesk() } catch {
            return false
        }
        var previous = data
        var current = app.desk
        guard previous.tracking?.policy.sources == current.tracking?.policy.sources,
              previous.dispatchTitles == current.dispatchTitles else { return false }
        // UUID-keyed dictionaries encode as unordered arrays, even with sortedKeys.
        previous.dispatchTitles = nil
        current.dispatchTitles = nil
        // Set is unordered. Compare its members above, then canonicalize dictionaries for the rest.
        previous.tracking?.policy.sources = []
        current.tracking?.policy.sources = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do { return try encoder.encode(previous) == encoder.encode(current) } catch { return false }
    }

    private static func todoDraft(_ old: JournalTodo?, _ id: UUID?, _ args: Object, eventTime: Date? = nil) throws
        -> JournalTodo
    {
        let text = ((args["text"] as? String) ?? old?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.invalid }
        var item = old ?? JournalTodo(id: id ?? UUID(), text: text, created: eventTime ?? Date())
        item.text = text
        if let priority = args["priority"] as? Bool { item.priority = priority }
        if let due = args["due"] as? String { item.due = try deadline(due) }
        if let domain = args["taskDomain"] as? String { item.taskDomain = domain }
        if let done = args["done"] as? Bool { item.finished = done ? (item.finished ?? eventTime ?? Date()) : nil }
        if let source = args["source"] as? String {
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
            let key = TodoDiscovery.hash(item.id.uuidString + "/" + source)
            if item.proofs?.contains(where: { $0.id == key }) != true {
                let proof = TodoProof(
                    id: key, appID: "oddot", date: eventTime ?? Date(), summary: source, excerpt: "", mine: nil)
                item.proofs = (item.proofs ?? []) + [proof]
            }
        } else if old == nil {
            item.proofs = [
                TodoProof(
                    id: TodoDiscovery.hash(item.id.uuidString), appID: "oddot", date: item.created,
                    summary: String(text.prefix(180)), excerpt: "", mine: nil)
            ]
        }
        return item
    }

    private static func editTodo(
        _ create: Bool, _ id: UUID?, _ args: Object, _ app: OddotStore, _ memories: MemoryStore,
        _ dreaming: Bool, _ eventTime: Date?
    ) throws -> Object {
        guard !app.storageProblem, Set(app.desk.todos.map(\.id)).count == app.desk.todos.count else {
            throw Failure.storage
        }
        guard matchesSavedDesk(app) else { throw Failure.stale }
        let old = app.desk.todos.first { $0.id == id }
        if create, let id, app.desk.todoNumbers?.isReserved(id) == true { throw Failure.duplicate }
        func checkAccess(_ item: JournalTodo) throws {
            guard !dreaming else { return }
            guard memories.matchesSavedLibrary() else { throw Failure.stale }
            guard !memories.error, app.desk.chatTodos(in: memories.allRecords).contains(where: { $0.id == item.id })
            else { throw Failure.protected }
        }
        func todoReceipt(_ item: JournalTodo, created: Bool = false, changed: Bool = false) -> Object {
            var result = receipt(item.id, revision(item), created: created, changed: changed)
            result["reference"] = app.desk.todoReference(item)
            if item.proposedCompletion != nil { result["completion"] = "pending_user_confirmation" }
            return result
        }
        if let old { try checkAccess(old) }
        if !create {
            guard let old else { throw Failure.missing }
            guard let rev = args["expectedRevision"] as? String, !rev.isEmpty, rev == revision(old) else {
                throw Failure.stale
            }
            if dreaming && old.dreamManaged != true { throw Failure.protected }
        }
        var item = try todoDraft(old, id, args, eventTime: eventTime)
        if let old, old.finished == nil, item.finished != nil {
            item.finished = nil
            let source = (args["source"] as? String) ?? ""
            item.suggestCompletion(at:eventTime ?? Date(), reason:source,
                evidence:[source.isEmpty ? item.id.uuidString : source], sources:["oddot"])
        } else if args["done"] as? Bool == false {
            item.resolveProposal(completed:false)
        }
        if old == nil || old?.text != item.text {
            let matches = app.desk.todos.filter { $0.id != item.id && normalized($0.text) == normalized(item.text) }
            if let row = matches.first {
                if create && id == nil && matches.count == 1 && row.text == item.text,
                    row.priority == item.priority && row.due == item.due
                        && (item.taskDomain == nil || row.taskDomain == item.taskDomain)
                        && (row.finished == nil) == (item.finished == nil),
                    args["source"] == nil
                        || row.proofs?.contains(where: { $0.summary == args["source"] as? String }) == true
                {
                    try checkAccess(row)
                    return todoReceipt(row)
                }
                throw Failure.duplicate
            }
        }
        if let old {
            if revision(item) == revision(old) {
                return todoReceipt(old)
            }
            guard !create else { throw Failure.duplicate }
        }
        item.trackCompletion(previous: old, automatic: dreaming)
        item.dreamManaged = dreaming ? true : nil
        guard app.persistAssistantTodo(item) else { throw Failure.storage }
        let saved = app.desk.todos.first(where: { $0.id == item.id }) ?? item
        return todoReceipt(saved, created: old == nil, changed: true)
    }
}
