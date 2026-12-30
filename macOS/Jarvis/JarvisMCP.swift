import CoreFoundation
import Foundation

/// One field vocabulary for Home, the memory editor and Dreaming. Scope is chosen
/// by the host, never by a model argument. Dreaming uses snapshot IDs and evidence.
enum JarvisMCP {
    typealias Object = [String: Any]
    // Home, background agents, and Dreaming build *authorized* definitions before serializing.
    // Never combine capabilities from unrelated endpoints.
    enum Transport { case mcp, dynamic }
    static func publish(_ tools: [Object], as transport: Transport = .mcp) -> [Object] {
        tools.compactMap { original -> Object? in
            guard let name = original["name"] as? String, let schema = original["inputSchema"] as? Object,
                let description = original["description"] as? String
            else { return nil }
            switch transport {
            case .mcp:
                var tool = original
                tool["type"] = nil
                return tool
            case .dynamic:
                return ["type": "function", "name": name, "inputSchema": schema, "description": description]
            }
        }
    }
    static let privacy =
        "isPrivate defaults to false, independent of memoryDomain. Keep ordinary work progress, tasks, meetings, technical plans, colleagues and partners non-private, even in personal chats or notes. Mark only friends or family, personal or sensitive matters, private conversations, explicitly confidential nonpublic facts, purely personal life or protected sources private. The authorized audio service can read and edit them. Never save passwords or tokens. Set memoryDomain by the facts."
    static let guidance =
        "isPrivate 控制访问范围，独立于 memoryDomain，默认 false。常规工作信息（项目进度、任务、会议、技术方案、一般协作）及工作上的同事与合作方均设为 false，即使来自个人对话或笔记。仅以下情况设为 true：私交朋友与家人、个人隐私（健康、财务、情感、敏感身份、私人私密谈话）、明确未公开的保密信息、纯私人生活记录，以及程序指定的受保护来源。已获完整记忆授权的录音服务可以查询和更新私密卡。不保存密码或令牌，另按事实归属填写 memoryDomain（work、life、mixed）。人物标题只写完整姓名或已知称呼，班级、单位、身份和角色放进字段，不擅自补全未知姓名。"
    static func restricted(_ source: String) -> Bool { source == "wechat" || source == "wechat-export" }
    static let writes = ["memory_create", "memory_update", "todo_create", "todo_update"]
    static let id: Object = ["type": "string", "minLength": 1, "description": "Use the ID returned by this session."]
    static let evidence: Object = [
        "type": "array", "items": id,
        "description": "Event IDs or refs from this window. Check evidence before citing.",
    ]
    static func shape(_ p: Object, _ need: [String]) -> Object {
        ["type": "object", "properties": p, "required": need, "additionalProperties": false]
    }
    static func list(_ item: Object) -> Object { ["type": "array", "items": item] }
    static func local(_ name: String, _ description: String, _ schema: Object, read: Bool = false) -> Object {
        [
            "name": name, "description": description, "inputSchema": schema,
            "annotations": [
                "readOnlyHint": read, "destructiveHint": false, "openWorldHint": false, "idempotentHint": true,
            ],
        ]
    }
    static func action(_ name: String, requireEvidence: Bool = true) -> Object {
        let original = AssistantEdits.definitions.first { $0["name"] as? String == name }?["inputSchema"] as? Object
        var fields = original?["properties"] as? Object ?? [:]
        let update = name.hasSuffix("_update")
        let memory = name.hasPrefix("memory")
        let accepted: Set<String>
        switch name {
        case "memory_create":
            accepted = [
                "title", "category", "body", "fields", "peopleGroup", "projectType", "projectCategoryID",
                "sector", "investmentStage", "epistemicKind", "derivedFrom", "evidenceQuotes", "projectProfile",
                "state", "importance", "taskDomain", "memoryDomain", "due", "isPrivate",
            ]
        case "memory_update":
            accepted = [
                "body", "appendBody", "fields", "peopleGroup", "projectType", "projectCategoryID",
                "sector", "investmentStage", "epistemicKind", "derivedFrom", "evidenceQuotes", "projectProfile",
                "state", "importance", "taskDomain", "memoryDomain", "due", "isPrivate", "frozen",
            ]
        case "todo_create": accepted = ["text", "priority", "taskDomain", "due"]
        default: accepted = ["text", "priority", "taskDomain", "due", "done"]
        }
        fields = fields.filter { accepted.contains($0.key) }
        if memory {
            fields["body"] = ["type": "string", "minLength": 1, "maxLength": update ? 32000 : 15000] as Object
        }
        var required = update ? ["id"] : (memory ? ["category", "title", "body"] : ["text"])
        if update {
            fields["id"] = id
            fields["done"] =
                ["type": "boolean", "enum": [true], "description": "Propose completion for user confirmation."]
                as Object
            fields["completionReason"] = ["type": "string", "minLength": 1, "maxLength": 240] as Object
            if memory {
                fields["read"] = ["type": "boolean", "enum": [true]] as Object
                fields["frozen"] =
                    ["type": "boolean", "enum": [false], "description": "Restore only with new evidence."] as Object
                fields["isPrivate"] =
                    ["type": "boolean", "enum": [true], "description": "Protect. Cannot unmark private records."]
                    as Object
            }
        }
        fields["evidence"] = evidence
        if !update || requireEvidence { required.append("evidence") }
        return shape(fields, required)
    }
    static func supported(_ contract: DreamCompletion.Contract) -> Bool {
        contract.kind == .organize && contract.stage != nil
            && (contract.indexed != true || contract.plan?.review == true)
    }
    static func needsEvidence(_ stage: DreamStage?) -> Bool { stage != .audit && stage?.consolidates != true }
    static func actions(_ contract: DreamCompletion.Contract, corpus: [DreamRow]) -> [Object] {
        if contract.plan?.review == false {
            return [
                local(
                    "memory_create",
                    "Save one memory immediately. Equivalent to one memory_save item. Check its receipt.",
                    action("memory_create"))
            ]
        }
        guard supported(contract) else { return [] }
        var result = [Object]()
        for name in writes {
            if name.hasSuffix("_update")
                && !corpus.contains(where: { $0.collection == (name == "todo_update" ? "todo" : "memory") })
            {
                continue
            }
            let purpose = [
                "memory_create": "Propose one new card (people, projects, tasks, knowledge or life).",
                "memory_update": "Propose changes to an existing memory. Use body or appendBody.",
                "todo_create": "Propose one new action for the user.",
                "todo_update": "Propose a change to a to-do. Completion requires user confirmation.",
            ][name]!
            result.append(
                local(
                    name,
                    purpose
                        + " Staged until dream_complete. Repeating the same target replaces its proposal. Do not repeat it in the final response.",
                    action(name, requireEvidence: needsEvidence(contract.stage))))
        }
        var batch: Object = ["discard": id]
        for tool in result {
            if let key = tool["name"] as? String, let schema = tool["inputSchema"] as? Object {
                batch[key] = list(schema)
            }
        }
        result.append(
            local(
                "dream_changes",
                "Batch many operations, e.g. memory_update:[{id,appendBody,evidence},…]. Same flat arguments as each tool. Only retry fix rows. Call with no arguments to inspect, or discard a pending key. Changes apply only at dream_complete.",
                shape(batch, [])))
        return result
    }
    // This is also used by the compatibility form in dream_complete.
    static func editItem() -> Object {
        let options = ["memory_create", "todo_create"].map { name -> Object in
            var args = action(name)
            var fields = args["properties"] as! Object
            fields["evidence"] = nil
            args["properties"] = fields
            args["required"] = (args["required"] as! [String]).filter { $0 != "evidence" }
            return shape(
                ["tool": ["type": "string", "enum": [name]] as Object, "arguments": args, "evidence": evidence],
                ["tool", "arguments", "evidence"])
        }
        return ["anyOf": options]
    }
    static func patchItem(_ stage: DreamStage?) -> Object {
        ["anyOf": ["memory_update", "todo_update"].map { action($0, requireEvidence: needsEvidence(stage)) }]
    }
    static func explainInvalidFields(_ args: Object, stage: DreamStage?, corpus: [DreamRow]) throws {
        let records = Set(corpus.filter { $0.collection != "event" }.map(\.id))
        let evidence = Set(corpus.filter { $0.collection == "event" }.flatMap { [$0.id, $0.ref ?? $0.id] })
        for field in ["patches", "edits", "moments"] {
            guard let raw = args[field] else { continue }
            guard let rows = raw as? [Object] else {
                throw DreamInspector.Rejection("\(field): expected an array of objects.")
            }
            for (n, item) in rows.enumerated() {
                let key = "\(field)[\(n)]"
                if field == "patches", !records.contains(item["id"] as? String ?? "") {
                    throw DreamInspector.Rejection("\(key).id: use an existing memory or to-do ID.")
                }
                if field == "moments" && (item["title"] as? String ?? "").isEmpty {
                    throw DreamInspector.Rejection("\(key).title: provide a short event title.")
                }
                if field == "edits",
                    !(item["arguments"] is Object
                        && ["memory_create", "todo_create"].contains(item["tool"] as? String ?? ""))
                {
                    throw DreamInspector.Rejection(
                        "\(key): use tool, arguments, evidence or call memory_create / todo_create directly.")
                }
                if field == "patches" && !needsEvidence(stage) && item["evidence"] == nil { continue }
                guard let refs = item["evidence"] as? [String], !refs.isEmpty, Set(refs).isSubset(of: evidence) else {
                    throw DreamInspector.Rejection(
                        "\(key).evidence: use available event IDs. Complete long evidence with evidence_get.")
                }
            }
        }
    }
    /// Accept the whole selection. Page the response, retaining the input ID order.
    // Optional arguments from dynamic clients can be null. Accept zero as the
    // initial offset for a single record, never discard a request for a later page.
    static func evidenceArguments(_ input: Object) throws -> Object {
        var a = input.filter { !($0.value is NSNull) }
        if let list = a["ids"] as? [String], list.isEmpty, a["id"] != nil { a["ids"] = nil }
        if a["ids"] != nil {
            guard a["id"] == nil else { throw DreamInspector.Rejection("ids: use either id or ids, not both.") }
            return a
        }
        guard let id = a["id"] as? String, !id.isEmpty, id.count <= 160 else {
            throw DreamInspector.Rejection("id: supply a single event id or an ids array.")
        }
        for key in ["offset", "limit", "text_offset"] {
            guard let raw = a[key] else { continue }
            guard let n = raw as? Int, CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),
                key == "offset" ? n == 0 : (key == "limit" ? n > 0 : (0...Int(Int32.max)).contains(n))
            else { throw DreamInspector.Rejection("\(key): for a single id omit offset and use next_text_offset as text_offset.") }
            if key != "text_offset" { a[key] = nil }
        }
        if let rawLine = a["start_line"] {
            guard let n = rawLine as? Int, CFGetTypeID(rawLine as CFTypeRef) != CFBooleanGetTypeID(), n >= 1 else {
                throw DreamInspector.Rejection("start_line: use a 1-based positive line number.")
            }
        }
        if let rawCap = a["max_chars"] {
            guard let n = rawCap as? Int, CFGetTypeID(rawCap as CFTypeRef) != CFBooleanGetTypeID(),
                  (400...DreamV4Index.maxEvidenceWindowChars).contains(n)
            else {
                throw DreamInspector.Rejection("max_chars: use an integer between 400 and \(DreamV4Index.maxEvidenceWindowChars).")
            }
        }
        if let rawNum = a["numbered"] {
            guard rawNum is Bool, CFGetTypeID(rawNum as CFTypeRef) == CFBooleanGetTypeID() else {
                throw DreamInspector.Rejection("numbered: use a boolean.")
            }
        }
        return a
    }

    static func evidencePage(_ args: Object) throws -> (ids: [String], next: Int?) {
        let args = args.filter { !($0.value is NSNull) }
        guard let ids = args["ids"] as? [String], !ids.isEmpty,
            ids.allSatisfy({ !$0.isEmpty && $0.count <= 160 })
        else {
            throw DreamInspector.Rejection("ids: supply a nonempty list of event IDs or refs.")
        }
        if let field = Set(args.keys).subtracting(["ids", "offset", "limit", "text_offset", "max_chars", "numbered"]).sorted().first {
            throw DreamInspector.Rejection("ids: omit \(field) when reading a list. Use id for an individual event.")
        }
        func number(_ field: String, _ fallback: Int) throws -> Int {
            guard let raw = args[field] else { return fallback }
            guard let n = raw as? Int, CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID() else {
                throw DreamInspector.Rejection("\(field): use an integer.")
            }
            return n
        }
        let offset = try number("offset", 0)
        let limit = try number("limit", 48)
        guard limit > 0 else { throw DreamInspector.Rejection("limit: use a positive page size.") }
        guard try number("text_offset", 0) == 0 else {
            throw DreamInspector.Rejection("Continue a long result with id and text_offset.")
        }
        guard (0...ids.count).contains(offset) else {
            throw DreamInspector.Rejection("offset: use next_offset from the previous page.")
        }
        let end = min(ids.count, offset + min(limit, 48))
        return (Array(ids[offset..<end]), end < ids.count ? end : nil)
    }
}

/// An individual Dreaming process plans against an immutable snapshot. The
/// only lasting mutation for a normal window is the host's checked transaction.
struct DreamActions {
    typealias Object = JarvisMCP.Object
    private var entries = [(key: String, name: String, value: Object)]()
    private func key(_ name: String, _ args: Object) -> String {
        let target =
            name.hasSuffix("_update")
            ? [args["id"] as? String ?? ""]
            : [args["category"] as? String ?? "", (args["title"] ?? args["text"]) as? String ?? ""]
        return DreamCompletion.digest((try? JSONEncoder().encode([name] + target)) ?? Data())
    }
    @MainActor mutating func call(
        _ name: String, args: Object, contract: DreamCompletion.Contract, corpus: [DreamRow]
    ) throws -> Object {
        typealias Reject = DreamInspector.Rejection
        guard JarvisMCP.supported(contract) else { throw Reject("Operation unavailable in this stage.") }
        guard name == "dream_changes" || JarvisMCP.writes.contains(name) else {
            throw Reject("Unknown proposal type.")
        }
        if name == "dream_changes" {
            if args.isEmpty || (args.count == 1 && args["discard"] is String) {
                if let k = args["discard"] as? String { entries.removeAll { $0.key == k } }
                return ["pending": entries.map { ["key": $0.key, "tool": $0.name, "arguments": $0.value] as Object }]
            }
            guard Set(args.keys).isSubset(of: JarvisMCP.writes), args.values.allSatisfy({ $0 is [Any] }) else {
                throw Reject(
                    "Use an array per operation, e.g. memory_update: [{id, appendBody, evidence}]. Use discard separately."
                )
            }
            var results = [Object]()
            var failures = 0
            for operation in JarvisMCP.writes {
                guard let rows = args[operation] as? [Any] else { continue }
                for (index, raw) in rows.enumerated() {
                    var row: Object = ["tool": operation, "index": index]
                    do {
                        guard let input = raw as? Object else { throw Reject("Expected fields of one proposal.") }
                        let accepted = try call(operation, args: input, contract: contract, corpus: corpus)
                        row["key"] = accepted["key"]
                        row["status"] = "staged"
                    } catch let issue as Reject {
                        failures += 1
                        row["status"] = "fix"
                        row["error"] = issue.message
                    }
                    results.append(row)
                }
            }
            return ["results": results, "needs_fix": failures, "pending": entries.count]
        }
        let schema = JarvisMCP.action(name, requireEvidence: JarvisMCP.needsEvidence(contract.stage))
        let fields = schema["properties"] as! Object
        // Normalize harmless empty optional entries before field validation so fast models aren't blocked by blanks.
        var normalizedArgs = args
        if var fdict = normalizedArgs["fields"] as? [String: Any] {
            for (k, v) in fdict {
                if let s = v as? String, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fdict.removeValue(forKey: k)
                }
            }
            normalizedArgs["fields"] = fdict.isEmpty ? nil : fdict
        }
        if let arr = normalizedArgs["derivedFrom"] as? [Any], arr.isEmpty { normalizedArgs["derivedFrom"] = nil }
        if let arr = normalizedArgs["evidenceQuotes"] as? [Any], arr.isEmpty { normalizedArgs["evidenceQuotes"] = nil }
        if let profile = normalizedArgs["projectProfile"] as? Object, profile.isEmpty { normalizedArgs["projectProfile"] = nil }
        let args = normalizedArgs

        for key in schema["required"] as! [String] where args[key] == nil {
            throw Reject("\(name).\(key): field required.")
        }
        for (field, value) in args {
            guard let spec = fields[field] as? Object else {
                throw Reject("\(name).\(field): unsupported field. Allowed keys: \(fields.keys.sorted().joined(separator: ", ")).")
            }
            if field == "evidence" { continue }
            do { try AssistantEdits.validate([field: value], JarvisMCP.shape([field: spec], [])) } catch {
                if field == "fields" {
                    throw Reject("\(name).fields: must be an object with string keys \"0\"..\"5\" and non-empty string values (<=4000 chars). Omit unknown keys.")
                }
                if field == "evidenceQuotes" {
                    throw Reject("\(name).evidenceQuotes: each item requires {source, title, quote (<=400 chars)} with optional location/ref/id only.")
                }
                if field == "projectProfile" {
                    throw Reject("\(name).projectProfile: allowed keys are summary (<=200 chars), background (<=4000), productTech (<=100 chars), marketCompetition (<=4000), keyQuestions ([{question, suggestedAction?, source?}]).")
                }
                if field == "investmentStage" {
                    throw Reject("\(name).investmentStage: must be one of \(InvestmentStage.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                if field == "epistemicKind" {
                    throw Reject("\(name).epistemicKind: must be one of fact, inference, preference, opinion.")
                }
                throw Reject("\(name).\(field): invalid type, length or value. Check tools/list.")
            }
        }
        let evidence = args["evidence"] as? [String] ?? []
        let known = Set(corpus.filter { $0.collection == "event" }.flatMap { [$0.id, $0.ref ?? $0.id] })
        let needs =
            !name.hasSuffix("_update") || JarvisMCP.needsEvidence(contract.stage) || args["done"] != nil
            || args["frozen"] != nil
        guard args["evidence"] == nil || args["evidence"] is [String], !needs || !evidence.isEmpty,
            Set(evidence).isSubset(of: known)
        else { throw Reject("\(name).evidence: use verified event IDs from this run.") }
        if name.hasSuffix("_update") {
            let collection = name == "todo_update" ? "todo" : "memory"
            guard let id = args["id"] as? String,
                let row = corpus.first(where: { $0.id == id && $0.collection == collection })
            else {
                throw Reject("\(name).id: read a valid \(collection) ID in this window.")
            }
            guard !Set(args.keys).isSubset(of: ["id", "evidence", "completionReason"]),
                args["body"] == nil || args["appendBody"] == nil
            else { throw Reject("\(name): supply changes, use body or appendBody, never both.") }
            if args["isPrivate"] as? Bool == false || args["frozen"] as? Bool == true
                || args["read"] as? Bool == false || args["done"] as? Bool == false
            {
                throw Reject("Review can only protect, restore, acknowledge or propose completion.")
            }
            if row.frozen == true && args["frozen"] as? Bool != false {
                throw Reject("This record is frozen. Only restore with evidence.")
            }
            if name == "memory_update" {
                let domain = row.source ?? ""
                if args["importance"] != nil && !["tasks", "knowledge"].contains(domain) {
                    throw Reject("importance: tasks or knowledge only.")
                }
                if args["projectType"] != nil && domain != "projects" { throw Reject("projectType: projects only.") }
                if args["projectCategoryID"] != nil && domain != "projects" {
                    throw Reject("projectCategoryID: projects only.")
                }
                if args["investmentStage"] != nil && domain != "projects" {
                    throw Reject("investmentStage: projects only.")
                }
                if args["projectProfile"] != nil && domain != "projects" {
                    throw Reject("projectProfile: projects only.")
                }
                if args["sector"] != nil && !["projects", "knowledge"].contains(domain) {
                    throw Reject("sector: projects or knowledge only.")
                }
                if let sector = args["sector"] as? String,
                   !sector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    _ = try DreamV4Guards.validateSubSector(sector, existingSectors: contract.existingSectors ?? [])
                }
                if let ek = args["epistemicKind"] as? String, MemoryEpistemicKind.parse(ek) == .fact, evidence.isEmpty {
                    throw Reject("epistemicKind: fact requires verified evidence IDs.")
                }
                if let profile = args["projectProfile"] as? Object {
                    if let summary = profile["summary"] as? String,
                       summary.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxProjectSummaryChars {
                        throw Reject("projectProfile.summary: exceeds \(DreamV4Guards.maxProjectSummaryChars) characters.")
                    }
                    if let tech = profile["productTech"] as? String,
                       tech.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxProductTechChars {
                        throw Reject("projectProfile.productTech: exceeds \(DreamV4Guards.maxProductTechChars) characters.")
                    }
                }
                if args["peopleGroup"] != nil && domain != "people" { throw Reject("peopleGroup: people only.") }
                if (args["due"] != nil || args["taskDomain"] != nil) && domain != "tasks" {
                    throw Reject("due / taskDomain: tasks only.")
                }
                if let state = args["state"] as? Int, let category = MemoryCategory(rawValue: domain),
                    !category.states.indices.contains(state)
                {
                    throw Reject("state: check the zero-based category index.")
                }
            }
            if args["done"] != nil && (args["completionReason"] as? String ?? "").isEmpty {
                throw Reject("completionReason: explain the delivery evidence.")
            }
            if args["done"] != nil && collection == "memory" && !["tasks", "projects"].contains(row.source ?? "") {
                throw Reject("done: only projects, tasks and to-dos.")
            }
        } else {
            var value = args
            value["evidence"] = nil
            if name == "memory_create" {
                let domain = value["category"] as? String ?? ""
                if (value["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw Reject("memory_create.title: supply a non-empty title.")
                }
                if (value["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw Reject("memory_create.body: supply a factual description.")
                }
                if value["importance"] != nil && !["tasks", "knowledge"].contains(domain) {
                    throw Reject("memory_create.importance: tasks or knowledge only; omit importance for \(domain).")
                }
                if value["peopleGroup"] != nil && domain != "people" {
                    throw Reject("memory_create.peopleGroup: people only; omit for \(domain).")
                }
                if value["projectType"] != nil && domain != "projects" {
                    throw Reject("memory_create.projectType: projects only; omit for \(domain).")
                }
                if value["projectCategoryID"] != nil && domain != "projects" {
                    throw Reject("memory_create.projectCategoryID: projects only; omit for \(domain).")
                }
                if value["investmentStage"] != nil && domain != "projects" {
                    throw Reject("memory_create.investmentStage: projects only; omit for \(domain).")
                }
                if value["projectProfile"] != nil && domain != "projects" {
                    throw Reject("memory_create.projectProfile: projects only; omit for \(domain).")
                }
                if (value["due"] != nil || value["taskDomain"] != nil) && domain != "tasks" {
                    throw Reject("memory_create.due/taskDomain: tasks only; omit for \(domain).")
                }
                if value["due"] != nil && (value["fields"] as? [String: String])?["3"] != nil {
                    throw Reject("memory_create.due: do not set both due and fields[\"3\"].")
                }
                if value["sector"] != nil && !["projects", "knowledge"].contains(domain) {
                    throw Reject("memory_create.sector: projects or knowledge only; omit for \(domain).")
                }
                if let state = value["state"] as? Int, let cat = MemoryCategory(rawValue: domain),
                   !cat.states.indices.contains(state) {
                    throw Reject("memory_create.state: must be 0...\(cat.states.count - 1) for \(domain).")
                }
                if let sector = value["sector"] as? String,
                   !sector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    _ = try DreamV4Guards.validateSubSector(sector, existingSectors: contract.existingSectors ?? [])
                }
                if let ek = value["epistemicKind"] as? String, MemoryEpistemicKind.parse(ek) == .fact, evidence.isEmpty {
                    throw Reject("epistemicKind: fact requires verified evidence IDs.")
                }
                if let profile = value["projectProfile"] as? Object {
                    if let summary = profile["summary"] as? String,
                       summary.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxProjectSummaryChars {
                        throw Reject("projectProfile.summary: exceeds \(DreamV4Guards.maxProjectSummaryChars) characters.")
                    }
                    if let tech = profile["productTech"] as? String,
                       tech.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxProductTechChars {
                        throw Reject("projectProfile.productTech: exceeds \(DreamV4Guards.maxProductTechChars) characters.")
                    }
                }
            }
            do { try AssistantEdits.validateCreation(name: name, args: value) } catch {
                throw Reject("\(name): validation failed (\(error)). Check category-specific fields, ISO dates (YYYY-MM-DD), and non-empty text.")
            }
        }
        let id = key(name, args)
        entries.removeAll { $0.key == id }
        entries.append((id, name, args))
        return [
            "status": "staged", "key": id, "pending": entries.count,
            "next": "Finish with dream_complete. Do not resubmit this entry.",
        ]
    }
    func combine(_ input: Object) throws -> Object {
        var result = input
        var edits = [Object]()
        var patches = [Object]()
        if let raw = input["edits"], !(raw is [Object]) {
            throw DreamInspector.Rejection("edits: expected an array of new proposals.")
        }
        if let raw = input["patches"], !(raw is [Object]) {
            throw DreamInspector.Rejection("patches: expected an array with record IDs.")
        }
        for item in entries {
            if item.name.hasSuffix("_update") {
                patches.append(item.value)
            } else {
                var args = item.value
                let refs = args.removeValue(forKey: "evidence")!
                edits.append(["tool": item.name, "arguments": args, "evidence": refs])
            }
        }
        let stagedCreateKeys = Set(entries.filter { $0.name.hasSuffix("_create") }.map(\.key))
        for row in input["edits"] as? [Object] ?? [] {
            if let n = row["tool"] as? String, let a = row["arguments"] as? Object,
                stagedCreateKeys.contains(key(n, a))
            {
                edits.removeAll {
                    ($0["tool"] as? String) == n && key(n, $0["arguments"] as? Object ?? [:]) == key(n, a)
                }
            }
            edits.append(row)
        }
        for row in input["patches"] as? [Object] ?? [] {
            if let id = row["id"] as? String, entries.contains(where: { $0.value["id"] as? String == id }) {
                patches.removeAll { $0["id"] as? String == id }
            }
            patches.append(row)
        }
        result["edits"] = edits
        if !patches.isEmpty { result["patches"] = patches }
        return result
    }
}
