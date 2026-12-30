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
            "isPrivate": ["type":"boolean","default":false,"description":JarvisMCP.privacy] as Object, "pinned": bool, "occurred": date, "links": ids,
            "importance": [
                "type": "integer", "minimum": 0, "maximum": 2,
                "description": "Knowledge or tasks only. 0 low, 1 normal, 2 important.",
            ],
            "taskDomain": ["type": "string", "enum": ["work", "life"], "description": "Tasks only."],
            "memoryDomain": ["type": "string", "enum": ["work", "life", "mixed"], "description": "Information scope across all memory categories."],
            "due": date,
            "peopleGroup": ["type": "string", "enum": ["friends", "family"]],
            "projectType": ["type": "string", "enum": ["investment", "unclassified"],
                            "description": "Projects only. Use investment only with explicit evidence of an investment relationship. Omit if uncertain."],
            "projectCategoryID": text(64, "Projects only. System ('investment', 'unclassified') or custom category ID."),
            "sector": text(80, "Projects or knowledge only. Fine-grained sub-sector (e.g. '工业机器人', 'AI Coding'). Never broad umbrellas like 'AI' or '科技'."),
            "investmentStage": [
                "type": "string", "enum": InvestmentStage.allCases.map(\.rawValue),
                "description": "Projects only. 9 strict investment lifecycle stages.",
            ],
            "epistemicKind": [
                "type": "string", "enum": MemoryEpistemicKind.allCases.map(\.rawValue),
                "description": "Epistemic stratification: fact, inference, preference, or opinion.",
            ],
            "derivedFrom": [
                "type": "array", "items": text(160), "maxItems": 32,
                "description": "Supporting fact/memory IDs or titles for inferences.",
            ],
            "evidenceQuotes": [
                "type": "array", "maxItems": 24,
                "items": [
                    "type": "object", "additionalProperties": false,
                    "properties": [
                        "id": text(64), "source": text(120), "title": text(240),
                        "location": text(120), "quote": text(400), "ref": text(160),
                    ],
                    "required": ["source", "title", "quote"],
                ] as Object,
                "description": "Verbatim provenance excerpts with readable source title and location.",
            ],
            "projectProfile": [
                "type": "object", "additionalProperties": false,
                "properties": [
                    "summary": text(DreamV4Guards.maxProjectSummaryChars, "Project summary <= 200 chars."),
                    "background": text(4000),
                    "productTech": text(DreamV4Guards.maxProductTechChars, "Product/tech <= 100 chars."),
                    "marketCompetition": text(4000),
                    "keyQuestions": [
                        "type": "array", "maxItems": 24,
                        "items": [
                            "type": "object", "additionalProperties": false,
                            "properties": [
                                "id": text(64), "question": text(300),
                                "suggestedAction": text(300), "source": text(160),
                            ],
                            "required": ["question"],
                        ] as Object,
                    ] as Object,
                ] as Object,
                "description": "Projects only. Structured investor sections (omit empty fields).",
            ],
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
        memory["isPrivate"] = ["type":"boolean","description":"Omit to keep the current access setting. " + JarvisMCP.privacy] as Object
        memory["expectedRevision"] = revision
        memory["frozen"] = [
            "type": "boolean",
            "description":
                "true hides a record from normal views. Read with includeFrozen=true and set false to restore. Omit to preserve its current state.",
        ]
        memory["appendBody"] = text(16000, "Add a paragraph without replacing body. Mutually exclusive with body.")
        memory["addLinks"] = ids
        memory["removeLinks"] = ids
        memory["investmentStage"] = [
            "type": "string",
            "enum": InvestmentStage.allCases.map(\.rawValue) + [""],
            "description": "Projects only. 9 strict investment lifecycle stages, or empty string to clear.",
        ] as Object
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
                "Patch a to-do by ID and revision from desktop_search. true for done proposes completion pending explicit user confirmation. false reopens it. Omitted fields stay unchanged.",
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
        func validateString(_ value: Any, rule: Object, key: String) throws {
            guard let s = value as? String,
                s.unicodeScalars.count >= (rule["minLength"] as? Int ?? 0),
                s.unicodeScalars.count <= (rule["maxLength"] as? Int ?? 200),
                !s.utf8.contains(0)
            else { throw Failure.invalid }
            if let allowed = rule["enum"] as? [String], !allowed.contains(s) {
                if key == "investmentStage", InvestmentStage.parse(s) != nil { return }
                if key == "epistemicKind", MemoryEpistemicKind.parse(s) != nil { return }
                throw Failure.invalid
            }
        }
        for (key, value) in input {
            guard let rule = fields[key] as? Object else { throw Failure.invalid }
            switch rule["type"] as? String {
            case "string":
                try validateString(value, rule: rule, key: key)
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
                if ["links", "addLinks", "removeLinks"].contains(key) {
                    guard let links = value as? [String], links.count <= 256,
                        Set(links.compactMap(UUID.init(uuidString:))).count == links.count
                    else { throw Failure.badLink }
                } else {
                    let maxItems = rule["maxItems"] as? Int ?? 256
                    let itemSpec = rule["items"] as? Object
                    switch itemSpec?["type"] as? String {
                    case "string":
                        guard let arr = value as? [String], arr.count <= maxItems else { throw Failure.invalid }
                        for el in arr { try validateString(el, rule: itemSpec!, key: key) }
                    case "object":
                        guard let arr = value as? [Object], arr.count <= maxItems else { throw Failure.invalid }
                        for el in arr { try validate(el, itemSpec!) }
                    default:
                        throw Failure.invalid
                    }
                }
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
            _ = try memoryDraft(nil, nil, args, dreaming: true)
        } else {
            _ = try todoDraft(nil, nil, args)
        }
    }

    static func apply(
        name: String, args: Object, app: JarvisStore, memories: MemoryStore,
        dreaming: Bool = false, eventTime: Date? = nil, cleanup: Bool = false, recording: Bool = false
    ) throws -> Object {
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
                let changed = item.suggestCompletion(at:Date(),reason:"",evidence:[rev],sources:["jarvis"])
                if changed && !app.persistAssistantTodo(item) {throw Failure.storage}
                var result = receipt(id,rev,created:false,changed:changed)
                result["completion"] = "pending_user_confirmation"
                return result
            }
            if row.isPrivate && (row.privateReminder != nil || TaskSync.qualifies(row,at:Date())) {
                var updated = row
                var item = row.privateReminder ?? TaskSync.project(row,as:id)
                let changed = item.suggestCompletion(at:Date(),reason:"",evidence:[rev],sources:["jarvis"])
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
            let refs: Set<String> = dreaming ? [] : app.desk.chats.first { $0.id == app.pending }?.materialRefs ?? []
            return try editMemory(create, id, args, memories, dreaming || cleanup, eventTime, recording, refs)
        }
        return try editTodo(create, id, args, app, dreaming, dreaming ? eventTime : nil)
    }

    private static func memoryDraft(
        _ old: MemoryRecord?, _ id: UUID?, _ args: Object, dreaming: Bool = false
    ) throws -> MemoryRecord {
        let requested = (args["category"] as? String).flatMap(MemoryCategory.init(rawValue:))
        guard let category = requested ?? old?.category, old == nil || old?.category == category else {
            throw Failure.invalid
        }
        let locked = dreaming && old != nil ? Set(old?.userLockedFields ?? []) : Set<String>()
        let rawTitle = ((args["title"] as? String) ?? old?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTitle.isEmpty else { throw Failure.invalid }
        var item =
            old
            ?? MemoryRecord(
                id: id ?? UUID(), title: rawTitle, body: "", category: category,
                source: "Jarvis", isPrivate: false)
        if !locked.contains("title") { item.title = rawTitle }
        if let source = args["source"] as? String { item.source = source }
        if let body = args["body"] as? String {
            if !locked.contains("body") {
                item.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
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
        if let raw = args["projectType"] {
            guard category == .projects, let string = raw as? String, let type = ProjectType(rawValue: string)
            else { throw Failure.invalid }
            if !dreaming || (!item.isProjectCategoryLocked && !locked.contains("projectCategoryID")) {
                item.projectType = type
                item.projectCategoryID = (type == .investment ? ProjectCategory.investmentID : ProjectCategory.unclassifiedID)
                if !dreaming {
                    item.projectTypeManual = true
                    item.projectCategoryManual = true
                }
            }
        }
        if let rawCat = args["projectCategoryID"] as? String {
            guard category == .projects else { throw Failure.invalid }
            let trimmedCat = rawCat.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedCat.isEmpty else { throw Failure.invalid }
            if !dreaming || (!item.isProjectCategoryLocked && !locked.contains("projectCategoryID")) {
                item.selectProjectCategory(trimmedCat, manual: !dreaming)
            }
        }
        if let rawSector = args["sector"] as? String {
            guard category == .projects || category == .knowledge else { throw Failure.invalid }
            let trimmedSector = rawSector.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSector.isEmpty && DreamV4Guards.isBroadUmbrellaSector(trimmedSector) {
                throw Failure.invalid
            }
            if !dreaming || (item.sectorManual != true && !locked.contains("sector")) {
                item.selectSector(trimmedSector.isEmpty ? nil : trimmedSector, manual: !dreaming)
            }
        }
        if let rawStage = args["investmentStage"] as? String {
            guard category == .projects else { throw Failure.invalid }
            let trimmedStage = rawStage.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedStage.isEmpty {
                if !dreaming || !locked.contains("investmentStage") { item.investmentStage = nil }
            } else {
                guard let parsed = InvestmentStage.parse(trimmedStage) else { throw Failure.invalid }
                if !dreaming || !locked.contains("investmentStage") { item.investmentStage = parsed }
            }
        }
        if let rawEpistemic = args["epistemicKind"] as? String {
            guard let parsed = MemoryEpistemicKind.parse(rawEpistemic) else { throw Failure.invalid }
            item.epistemicKind = parsed
        }
        if let rawDerived = args["derivedFrom"] as? [String] {
            let cleaned = rawDerived.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            item.derivedFrom = cleaned.isEmpty ? nil : cleaned
        }
        if let rawQuotes = args["evidenceQuotes"] as? [Object] {
            var parsedQuotes = item.evidenceQuotes ?? []
            var seenKeys = Set(parsedQuotes.map { ($0.ref ?? "") + "|" + ($0.location ?? "") + "|" + $0.quote })
            for q in rawQuotes {
                guard let src = q["source"] as? String,
                      let qTitle = q["title"] as? String,
                      let qText = q["quote"] as? String
                else { throw Failure.invalid }
                let trimmedQuote = DreamV4Guards.clamp(qText, maxChars: 400)
                guard !trimmedQuote.isEmpty else { throw Failure.invalid }
                let loc = (q["location"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let ref = (q["ref"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let dedupKey = (ref ?? "") + "|" + (loc ?? "") + "|" + trimmedQuote
                guard seenKeys.insert(dedupKey).inserted else { continue }
                let qid = (q["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? DreamCompletion.digest(Data(dedupKey.utf8)).prefix(16).description
                parsedQuotes.append(MemoryEvidenceQuote(
                    id: qid,
                    source: src.trimmingCharacters(in: .whitespacesAndNewlines),
                    title: qTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                    location: loc?.isEmpty == true ? nil : loc,
                    quote: trimmedQuote,
                    ref: ref?.isEmpty == true ? nil : ref,
                    at: item.occurred
                ))
            }
            item.evidenceQuotes = parsedQuotes.isEmpty ? nil : parsedQuotes
        }
        if let rawProfile = args["projectProfile"] as? Object {
            guard category == .projects else { throw Failure.invalid }
            if let summary = rawProfile["summary"] as? String,
               summary.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxProjectSummaryChars {
                throw Failure.invalid
            }
            if let tech = rawProfile["productTech"] as? String,
               tech.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxProductTechChars {
                throw Failure.invalid
            }
            if !dreaming || !locked.contains("projectProfile") {
                var profile = item.projectProfile ?? ProjectMemoryProfile()
                if let s = rawProfile["summary"] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.summary = t.isEmpty ? nil : t
                }
                if let s = rawProfile["background"] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.background = t.isEmpty ? nil : t
                }
                if let s = rawProfile["productTech"] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.productTech = t.isEmpty ? nil : t
                }
                if let s = rawProfile["marketCompetition"] as? String {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.marketCompetition = t.isEmpty ? nil : t
                }
                if let rawQuestions = rawProfile["keyQuestions"] as? [Object] {
                    let existingQuestions = item.projectProfile?.keyQuestions ?? []
                    let linkedByID = Dictionary(
                        existingQuestions.compactMap { q -> (String, UUID)? in
                            q.linkedTodoID.map { (q.id, $0) }
                        },
                        uniquingKeysWith: { first, _ in first }
                    )
                    let linkedByText = Dictionary(
                        existingQuestions.compactMap { q -> (String, UUID)? in
                            q.linkedTodoID.map { (normalized(q.question), $0) }
                        },
                        uniquingKeysWith: { first, _ in first }
                    )
                    var qs = [ProjectKeyQuestion]()
                    for q in rawQuestions {
                        guard let text = (q["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !text.isEmpty
                        else { throw Failure.invalid }
                        let qid = (q["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
                        let action = (q["suggestedAction"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let src = (q["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let preservedTodoID = linkedByID[qid] ?? linkedByText[normalized(text)]
                        qs.append(ProjectKeyQuestion(
                            id: qid,
                            question: text,
                            suggestedAction: action?.isEmpty == true ? nil : action,
                            source: src?.isEmpty == true ? nil : src,
                            linkedTodoID: preservedTodoID
                        ))
                    }
                    profile.keyQuestions = qs.isEmpty ? nil : qs
                }
                item.projectProfile = profile.isEmpty ? nil : profile
            }
        }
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
        _ create: Bool, _ id: UUID?, _ args: Object, _ store: MemoryStore, _ dreaming: Bool, _ at: Date?, _ recording: Bool, _ materials: Set<String>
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
        var item = try memoryDraft(old, id, args, dreaming: dreaming)
        if !materials.isEmpty {
            item.exposedSources = materials.union(item.exposedSources ?? []).sorted()
        }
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
                    copy.createdAt = row.createdAt
                    copy.changeLog = row.changeLog
                    if copy == row { return receipt(row.id, revision(row), created: false, changed: false) }
                }
                throw Failure.duplicate
            }
        }
        if old == nil && item.createdAt == nil {
            item.createdAt = at ?? Date()
        }
        if dreaming {
            item.appendChange(MemoryChangeEntry(
                at: Date(),
                kind: old == nil ? .created : .updated,
                actor: .dreaming,
                summary: old == nil ? "Dreaming created memory" : "Dreaming updated memory",
                source: item.source.isEmpty ? nil : String(item.source.prefix(120))
            ))
        }
        guard store.saveCompleteRecord(item), let saved = store.allRecords.first(where: { $0.id == item.id }) else {
            throw Failure.storage
        }
        return receipt(saved.id, revision(saved), created: old == nil, changed: true)
    }

    /// The desk file contains chats and tracking data alongside tasks. A user edit
    /// in another process must not be overwritten by an unrelated to-do mutation.
    static func matchesSavedDesk(_ app: JarvisStore) -> Bool {
        let file = app.home.appendingPathComponent("desk-v1.json")
        let data: PersonalDesk
        do {
            data = try JSONDecoder().decode(PersonalDesk.self, from: Data(contentsOf: file, options: .mappedIfSafe))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { data = PersonalDesk() } catch {
            return false
        }
        var previous = data
        var current = app.desk
        guard previous.tracking?.policy.sources == current.tracking?.policy.sources else { return false }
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
                    id: key, appID: "jarvis", date: eventTime ?? Date(), summary: source, excerpt: "", mine: nil)
                item.proofs = (item.proofs ?? []) + [proof]
            }
        } else if old == nil {
            item.proofs = [
                TodoProof(
                    id: TodoDiscovery.hash(item.id.uuidString), appID: "jarvis", date: item.created,
                    summary: String(text.prefix(180)), excerpt: "", mine: nil)
            ]
        }
        return item
    }

    private static func editTodo(
        _ create: Bool, _ id: UUID?, _ args: Object, _ app: JarvisStore, _ dreaming: Bool, _ eventTime: Date?
    ) throws -> Object {
        guard !app.storageProblem, Set(app.desk.todos.map(\.id)).count == app.desk.todos.count else {
            throw Failure.storage
        }
        guard matchesSavedDesk(app) else { throw Failure.stale }
        let old = app.desk.todos.first { $0.id == id }
        if !create {
            guard let old else { throw Failure.missing }
            guard let rev = args["expectedRevision"] as? String, !rev.isEmpty, rev == revision(old) else {
                throw Failure.stale
            }
            if dreaming && old.dreamManaged != true { throw Failure.protected }
        }
        var item = try todoDraft(old, id, args, eventTime: eventTime)
        if !dreaming, let refs = app.desk.chats.first(where: { $0.id == app.pending })?.materialRefs {
            var proofs = item.proofs ?? []
            for ref in refs where !proofs.contains(where: { $0.id == ref }) {
                proofs.append(TodoProof(id: ref, appID: MaterialDream.source, date: Date(),
                                        summary: "materials#" + ref, excerpt: "", mine: nil))
            }
            item.proofs = proofs
        }
        if let old, old.finished == nil, item.finished != nil {
            item.finished = nil
            let source = (args["source"] as? String) ?? ""
            item.suggestCompletion(at:eventTime ?? Date(), reason:source,
                evidence:[source.isEmpty ? item.id.uuidString : source], sources:["jarvis"])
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
                    return receipt(row.id, revision(row), created: false, changed: false)
                }
                throw Failure.duplicate
            }
        }
        if let old {
            if revision(item) == revision(old) {
                return receipt(old.id, revision(old), created: false, changed: false)
            }
            guard !create else { throw Failure.duplicate }
        }
        item.trackCompletion(previous: old, automatic: dreaming)
        item.dreamManaged = dreaming ? true : nil
        guard app.persistAssistantTodo(item) else { throw Failure.storage }
        let saved = app.desk.todos.first(where: { $0.id == item.id }) ?? item
        var result = receipt(item.id, revision(saved), created: old == nil, changed: true)
        if saved.proposedCompletion != nil { result["completion"] = "pending_user_confirmation" }
        return result
    }
}
