import CryptoKit
import Foundation

struct DreamRow: Codable, Sendable {
    let id: String
    let collection: String
    let label: String
    let body: String
    var at: Date?
    var source: String?
    var ref: String?
    var mine: Bool?
    var citations:[String]? = nil
    var frozen:Bool? = nil
    var archivedInto:String? = nil
    var paired:Bool? = nil
    // Optional metadata for delta review. Never infer a version from a positional ID.
    var version: String? = nil
    var due: Date? = nil
    var isOpen: Bool? = nil
    var aliases: [String]? = nil
}

struct DreamTrace: Codable, Sendable {
    var tools: [String] = []
    var tokensIn = 0
    var tokensOut = 0
    var retries = 0
    var task: String?
    var completion: String?
    var audit: DreamAudit?
    var elapsed: Double?
    var cachedTokens: Int?
    var effort: String?
    var providerOutcome: String?
    var receiptOutcome: String?
    mutating func add(_ other: Self) {
        addCosts(of:other)
        audit = other.audit ?? audit
        effort = other.effort ?? effort
        providerOutcome = other.providerOutcome ?? providerOutcome
        receiptOutcome = other.receiptOutcome ?? receiptOutcome
    }
    mutating func addCosts(of other:Self) {
        tools += other.tools
        tokensIn += other.tokensIn
        tokensOut += other.tokensOut
        retries += other.retries
        if let value = other.elapsed {elapsed = (elapsed ?? 0) + value}
        if let value = other.cachedTokens {cachedTokens = (cachedTokens ?? 0) + value}
    }
}

/// A per-inference, read-only corpus, limited to the horizon of this particular pass.
/// The MCP child cannot add a directory, request a SQL statement or advance the clock.
enum DreamHarness {
    typealias Object = [String: Any]
    struct Reply {
        let text: String
        var trace = DreamTrace()
    }

    static func data<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try data(value), as: UTF8.self)
    }
    // Foundation can ignore an explicitly isolated TMPDIR on macOS. Use
    // the same absolute base in the desktop and its stdio child.
    static var scratch: URL {
        if let path = ProcessInfo.processInfo.environment["TMPDIR"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        }
        return FileManager.default.temporaryDirectory
    }

    static func folder(_ id: UUID) -> URL {
        #if JARVIS_SANDBOX
        SandboxRuntime.scratchDirectory.appendingPathComponent(
            "Jarvis-Dream-" + id.uuidString, isDirectory: true)
        #else
        scratch.appendingPathComponent(
            "Jarvis-Dream-" + id.uuidString, isDirectory: true)
        #endif
    }

    private static let stagedName = "staged-actions.json"

    // The host owns the pointer. The MCP child can only write in its private job directory.
    // A host crash leaves the last atomic snapshot there. On normal exit the host packs
    // that snapshot into the ticket's existing .progress file before removing the directory.
    private struct DeltaProgress: Codable {
        let context: String
        var directory: UUID?
        var snapshot: Data?

        func read() -> Data? {
            if let directory,
               let bytes = try? LocalConnector.read(folder(directory).appendingPathComponent(stagedName),
                                                     max: 16 * 1024 * 1024) { return bytes }
            return snapshot
        }
    }

    private static func resumeDelta(_ url: URL, id: UUID, contract: DreamCompletion.Contract,
                                    corpus: Data, index: DreamDeltaIndex) throws -> DeltaProgress {
        let context = DreamCompletion.digest(try data([
            contract.key, contract.stage?.rawValue ?? "", DreamCompletion.digest(corpus),
            index.digest,
            DreamCompletion.digest(try data((contract.deltaRefs ?? []).sorted()))
        ]))
        if let bytes = try? LocalConnector.read(url, max: 24 * 1024 * 1024),
           let prior = try? JSONDecoder().decode(DeltaProgress.self, from: bytes), prior.context == context,
           let staged = prior.read() {
            try staged.write(to: folder(id).appendingPathComponent(stagedName), options: .atomic)
        }
        let marker = DeltaProgress(context: context, directory: id)
        try data(marker).write(to: url, options: .atomic)
        return marker
    }

    private static func references(_ exposed: [String: String], read: Set<String>) -> [DreamRow] {
        exposed.compactMap { key, ref in
            read.contains(ref) ? DreamRow(id: key, collection: "event", label: "", body: "", ref: ref) : nil
        }
    }

    @MainActor private static func saveActions(_ changes: DreamActions, contract: DreamCompletion.Contract,
                                              audit: DreamAudit, exposed: [String: String], to url: URL) throws {
        var copy = changes
        var state = try copy.call("dream_changes", args: [:], contract: contract, corpus: [])
        var compact = audit
        compact.steps = nil
        var read = Set(compact.readEvents)
        if let batch = compact.batchExposedRefs { read.formUnion(batch) }
        if let ranges = compact.exposedRanges { read.formUnion(ranges.keys) }
        state["audit"] = try JSONSerialization.jsonObject(with: data(compact))
        state["exposed"] = exposed.filter { read.contains($0.value) }
        state["key"] = contract.key
        let bytes = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        guard bytes.count <= 16 * 1024 * 1024 else { throw DreamInspector.Rejection("Stage too large. Submit or discard pending changes.") }
        try bytes.write(to: url, options: .atomic)
    }

    @MainActor private static func restoreActions(_ url: URL, contract: DreamCompletion.Contract, corpus: [DreamRow],
                                                 changes: inout DreamActions, inspector: inout DreamInspector,
                                                 exposed: inout [String: String]) throws {
        let bytes = try LocalConnector.read(url, max: 16 * 1024 * 1024)
        guard let state = try JSONSerialization.jsonObject(with: bytes) as? Object,
              state["key"] as? String == contract.key, let audit = state["audit"] as? Object,
              let ids = state["exposed"] as? [String: String], let pending = state["pending"] as? [Object]
        else { throw DreamCompletion.Problem.invalid_receipt }
        let log = try JSONDecoder().decode(DreamAudit.self, from: JSONSerialization.data(withJSONObject: audit))
        var authorized = Set(log.readEvents)
        if let batch = log.batchExposedRefs { authorized.formUnion(batch) }
        if let ranges = log.exposedRanges { authorized.formUnion(ranges.keys) }
        let snapshot = corpus + references(ids, read: authorized)
        for item in pending {
            guard let name = item["tool"] as? String, JarvisMCP.writes.contains(name),
                  let args = item["arguments"] as? Object else { throw DreamCompletion.Problem.invalid_receipt }
            _ = try changes.call(name, args: args, contract: contract, corpus: snapshot)
        }
        inspector.restore(log)
        exposed = ids
    }

    @MainActor static func runIfRequested() {
        guard CommandLine.arguments.dropFirst().first == "--dream-mcp" else { return }
        guard CommandLine.arguments.count == 3, let id = UUID(uuidString: CommandLine.arguments[2]) else { exit(64) }
        let path = folder(id)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path.path),
            attributes[.type] as? FileAttributeType == .typeDirectory,
            (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
            (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
            let file = try? LocalConnector.read(path.appendingPathComponent("corpus.json"), max: 128 * 1024 * 1024)
        else { exit(66) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var corpus = try? decoder.decode([DreamRow].self, from: file) else { exit(65) }
        let contract = (try? Data(contentsOf: path.appendingPathComponent("contract.json"))).flatMap {
            try? JSONDecoder().decode(DreamCompletion.Contract.self, from: $0)
        }
        var plan=contract?.plan
        let indexed = contract?.indexed == true
        let delta = contract?.deltaMode == true
        let started = ContinuousClock.now
        func deadlineNotice() -> String? {
            guard delta, let seconds = contract?.softDeadlineSeconds, seconds >= 0,
                  started.duration(to: .now) >= .seconds(seconds) else { return nil }
            return "已达到软截止时间（\(seconds / 60) 分钟），请尽快完成当前核对、整理重复与合并，并调用 dream_complete 提交本轮结果。"
        }
        if delta {
            guard !indexed, plan == nil, contract?.kind == .organize, contract?.stage != nil else { exit(65) }
            // Only evidence read from the delta index may authorize a mutation.
            corpus.removeAll { $0.collection == "event" }
        }
        let revising = contract?.inherited != nil
        var exposed = contract?.inherited ?? [:]
        exposed.merge(contract?.previousIDs ?? [:]){_,b in b}
        var staging: FirstDreamStaging?
        if indexed {
            guard let loaded=try? FirstDreamStaging(folder:path,contract:contract) else{exit(65)}
            staging=loaded
        }
        var availableTools = (contract?.kind == .report && corpus.isEmpty) ? [] : definitions(stage:contract?.stage,corpus:corpus)
        if delta {
            availableTools.removeAll { DreamDeltaReader.toolNames.contains($0["name"] as? String ?? "") }
            availableTools += DreamDeltaReader.tools()
        }
        if indexed {
            availableTools.removeAll { $0["name"] as? String == "timeline_search" }
            availableTools += FirstDreamReader.tools(revising:revising) + FirstDreamStaging.tools
        }
        if let plan {
            availableTools.removeAll {["draft_save","draft_list","timeline_context","draft_read","evidence_get"].contains($0["name"] as? String ?? "")}
            availableTools.append(FirstDreamReviewPlan.reviewTool)
            availableTools.append(plan.review ? FirstDreamReviewPlan.decideTool : FirstDreamReviewPlan.saveTool)
            let str:Object=["type":"string"]
            let fields:Object=["id":str,"ids":["type":"array","items":str,"minItems":1] as Object,"limit":["type":"integer","minimum":1] as Object,"offset":["type":"integer","minimum":0] as Object,
                "text_offset":["type":"integer","minimum":0],"radius":["type":"integer","minimum":1,"maximum":12],
                "scope":["type":"string","enum":["topic","all"]] as Object]
            availableTools.append(["name":"evidence_get",
                "annotations":["readOnlyHint":true,"destructiveHint":false,"openWorldHint":false],
                "description":"Read one event by id or a list of ids. For next_offset repeat the ids with offset. For neighbors use id + radius and optional scope=all. For long text continue with id + text_offset.",
                "inputSchema":["type":"object","properties":fields,"additionalProperties":false] as Object])
            if revising,let file=try? LocalConnector.read(path.appendingPathComponent("draft.json"),max:1_048_576),file.count>80_000 {
                availableTools+=FirstDreamReader.tools(revising:true).filter{$0["name"] as? String=="draft_read"}
            }
        }
        var changes=DreamActions()
        if let contract { availableTools += JarvisMCP.actions(contract,corpus:corpus) }
        let capabilities=Set(availableTools.compactMap{$0["name"] as? String})
        let decisionFile=path.appendingPathComponent("decisions.json")
        var decisions=FirstDreamDecisions()
        if plan?.review==true,FileManager.default.fileExists(atPath:decisionFile.path) {
            guard let bytes=try? LocalConnector.read(decisionFile,max:1_048_576),
                  let stored=try? JSONSerialization.jsonObject(with:bytes) as? [String:Object] else{exit(65)}
            decisions.rows=stored
        }
        let required=Set(plan?.review==true ? plan!.written:[])
        var inspector = DreamInspector(stage: contract?.stage, corpus: corpus, reviewIDs: required,
            deltaMode: delta, deltaRefs: Set(contract?.deltaRefs ?? []),
            verifiedCardVersions: contract?.verifiedCardVersions ?? [:],
            priorCoverage: contract?.priorCoverage ?? [:],
            existingSectors: contract?.existingSectors ?? [])
        var waveCovered: [String: [[Int]]] = contract?.priorCoverage ?? [:]
        let stagedURL = path.appendingPathComponent(stagedName)
        if delta, let contract {
            exposed = [:]
            if FileManager.default.fileExists(atPath: stagedURL.path) {
                do {
                    try restoreActions(stagedURL, contract: contract, corpus: corpus,
                                       changes: &changes, inspector: &inspector, exposed: &exposed)
                    if let restoredRanges = inspector.receipt.exposedRanges {
                        for (ref, spans) in restoredRanges {
                            waveCovered[ref] = DreamHistory.mergeIntervals((waveCovered[ref] ?? []) + spans)
                        }
                    }
                } catch { exit(65) }
            }
        } else if let prior=contract?.prior {inspector.restore(prior)}
        while let line = readLine() {
            autoreleasepool {
                let requestBytes=Data(line.utf8)
                let request=try? JSONSerialization.jsonObject(with:requestBytes) as? Object
                if requestBytes.count>=524288 || request==nil {
                    let detail = request==nil ? "Invalid JSON." : "Request exceeds 512 KiB. Split the batch into smaller calls."
                    let message:Object=["jsonrpc":"2.0","id":request?["id"] ?? NSNull(),
                        "error":["code":request==nil ? -32700:-32602,"message":detail] as Object]
                    if var data=try? JSONSerialization.data(withJSONObject:message) {
                        data.append(10)
                        try? FileHandle.standardOutput.write(contentsOf:data)
                    }
                    return
                }
                guard let request,let key=request["id"],let method=request["method"] as? String else{return}
                let p = request["params"] as? Object ?? [:]
                var reply: Object = ["id": key, "jsonrpc": "2.0"]
                switch method {
                case "initialize":
                    let version = p["protocolVersion"] as? String ?? ""
                    reply["result"] =
                        [
                            "protocolVersion": ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"].contains(
                                version) ? version : "2025-11-25",
                            "capabilities": ["tools": ["listChanged": false]],
                            "serverInfo": ["name": "jarvis_dream", "version": "1.0"],
                        ] as Object
                case "ping": reply["result"] = Object()
                case "tools/list":
                    reply["result"] = [
                        "tools": JarvisMCP.publish(availableTools + (contract.map { [DreamCompletion.definition($0)] } ?? []))
                    ]
                case "tools/call":
                    do {
                        var value: Object
                        let name=p["name"] as? String ?? ""
                        let directSave=name=="memory_create" && plan?.review==false
                        if (JarvisMCP.writes.contains(name) || name=="dream_changes") && !directSave {
                            guard let contract,capabilities.contains(name),let args=p["arguments"] as? Object else {
                                throw DreamInspector.Rejection("Tool unavailable in this stage. Check tools/list.")
                            }
                            var snapshot=corpus
                            if indexed || delta {
                                let rec = inspector.receipt
                                var read = Set(rec.readEvents)
                                if let batch = rec.batchExposedRefs { read.formUnion(batch) }
                                if let ranges = rec.exposedRanges { read.formUnion(ranges.keys) }
                                if indexed { read.formUnion(contract.inherited?.values.map { $0 } ?? []) }
                                snapshot += references(exposed, read: read)
                            }
                            guard !FileManager.default.fileExists(atPath:path.appendingPathComponent("submitted.json").path) else {
                                throw DreamInspector.Rejection("This turn was already submitted. No further changes are accepted.")
                            }
                            var next = changes
                            value = try next.call(name, args: args, contract: contract, corpus: snapshot)
                            if delta && (name != "dream_changes" || !args.isEmpty) {
                                try saveActions(next, contract: contract, audit: inspector.receipt, exposed: exposed, to: stagedURL)
                            }
                            changes = next
                        } else if let active=plan,name=="memory_decide",active.review {
                            guard let action=p["arguments"] as? Object,let entries=action["decisions"] as? [Object] else{
                                throw DreamInspector.Rejection("Use decisions with left, right, action and reason. Include body for merge.")
                            }
                            value=try decisions.save(entries,plan:active,inspector:inspector,corpus:corpus,file:decisionFile)
                            try data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                        } else if let active=plan,name=="memory_review" {
                            value=try active.page(p["arguments"] as? Object ?? [:],corpus:corpus,decisions:decisions)
                            inspector.observe(name,args:p["arguments"] as? Object ?? [:],result:value)
                            try data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                        } else if let active=plan,!active.review,(name=="memory_save" || directSave) {
                            var input=p["arguments"] as? Object ?? [:]
                            if directSave {input=["items":[input]]}
                            guard let raw=input["items"] as? [Any],!raw.isEmpty else{
                                throw DreamInspector.Rejection("items: send an array of {category,title,body,evidence}.")
                            }
                            try data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                            let items=raw.map{$0 as? Object ?? [:]}
                            let token=UUID().uuidString
                            let request:Object=["id":token,"items":items,"next":input["next"] as? String ?? ""]
                            let target=path.appendingPathComponent("batch-request.json")
                            let replyFile=path.appendingPathComponent(token+".reply")
                            defer{try? FileManager.default.removeItem(at:replyFile)}
                            guard !FileManager.default.fileExists(atPath:target.path) else{throw DreamInspector.Rejection("A batch is still being saved. Check memory_review before retrying.")}
                            try JSONSerialization.data(withJSONObject:request).write(to:target,options:.atomic)
                            let deadline=Date().addingTimeInterval(75)
                            while !FileManager.default.fileExists(atPath:replyFile.path) && Date()<deadline {
                                Thread.sleep(forTimeInterval:0.04)
                            }
                            guard let bytes=try? LocalConnector.read(replyFile,max:8*1024*1024),
                                  var result=try JSONSerialization.jsonObject(with:bytes) as? Object else {
                                throw DreamInspector.Rejection("No acknowledgment. Retry the same batch; identical writes are idempotent.")
                            }
                            if let issue=result["error"] as? String {throw DreamInspector.Rejection(issue)}
                            if let raw=result.removeValue(forKey:"rows") {
                                let rows=try decoder.decode([DreamRow].self,from:JSONSerialization.data(withJSONObject:raw))
                                for row in rows {
                                    corpus.removeAll{$0.id==row.id}
                                    corpus.append(row)
                                    if plan?.written.contains(row.id)==false {plan?.written.append(row.id)}
                                }
                            }
                            plan?.batches=result["batches"] as? Int ?? active.batches
                            if let note=input["next"] as? String,!note.isEmpty,(result["saved"] as? Int ?? 0)>0 {
                                plan?.next=Array((active.next+[String(note.prefix(300))]).suffix(5))
                            }
                            value=result
                        } else if indexed && plan==nil && name=="draft_list" {
                            value=try staging!.list(p["arguments"] as? Object ?? [:])
                        } else if indexed && plan==nil && name=="draft_save" {
                            let refs=Set(inspector.receipt.readEvents).union(contract?.inherited?.values.map{$0} ?? [])
                            let keys=refs.union(exposed.compactMap{refs.contains($0.value) ? $0.key:nil})
                            value=try staging!.accept(p["arguments"] as? Object ?? [:],allowed:keys,final:false)
                        } else if let contract, name == DreamCompletion.name {
                            var submission=p
                            if JarvisMCP.supported(contract),let input=p["arguments"] as? Object {
                                // Report indices in the caller's own list, before appending staged changes.
                                if !indexed && !delta {try JarvisMCP.explainInvalidFields(input,stage:contract.stage,corpus:corpus)}
                                submission["arguments"]=try changes.combine(input)
                            }
                            if indexed {
                                let refs=Set(inspector.receipt.readEvents).union(contract.inherited?.values.map{$0} ?? [])
                                let keys=refs.union(exposed.compactMap{refs.contains($0.value) ? $0.key:nil})
                                var args=submission["arguments"] as? Object ?? [:]
                                if plan != nil && args["edits"]==nil {args["edits"]=[] as [Object]}
                                if let plan {
                                    guard let summary=args["summary"] as? String, !summary.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                                          summary.count<=5000 else{throw DreamInspector.Rejection("summary: give a short handoff (1–5000 characters).")}
                                    if args["merges"] != nil || args["identityReview"] != nil || args["deletions"] != nil {
                                        throw DreamInspector.Rejection("Use memory_decide during review. No raw merge or deletion commands.")
                                    }
                                    if plan.review {
                                        if let raw=args.removeValue(forKey:"decisions") {
                                            guard let actions=raw as? [Object] else {throw DreamInspector.Rejection("decisions must be a list.")}
                                            if !actions.isEmpty {
                                                let result=try decisions.save(actions,plan:plan,inspector:inspector,corpus:corpus,file:decisionFile)
                                                if let error=(result["results"] as? [Object])?.first(where:{$0["error"] != nil}) {
                                                    throw DreamInspector.Rejection("Other decisions saved. Fix entry \(error["index"] ?? "") via memory_decide. \(error["error"] ?? "")")
                                                }
                                            }
                                        }
                                        args["decisions"]=decisions.list
                                    } else if args["decisions"] != nil {throw DreamInspector.Rejection("Use decisions during review only.")}
                                }
                                args=try staging!.accept(args,allowed:keys,final:true)
                                if let plan {args=try plan.resolve(args,inspected:inspector.inspected,corpus:corpus)}
                                submission["arguments"]=args
                            }
                            if contract.stage != nil {
                                let reviewingSaved=plan?.review==true && !(plan?.written.isEmpty ?? true) && !inspector.inspected.isEmpty
                                if indexed && inspector.receipt.readEvents.isEmpty && !reviewingSaved {
                                    throw DreamInspector.Rejection("Verify timeline evidence with timeline_search or evidence_get before submitting.")
                                }
                                if let args=submission["arguments"] as? Object,plan != nil {
                                    for (i,item) in (args["moments"] as? [Object] ?? []).enumerated() {
                                        guard let title=item["title"] as? String,!title.isEmpty,
                                              let refs=item["evidence"] as? [String],!refs.isEmpty else{
                                            throw DreamInspector.Rejection("moments[\(i)] needs a title and verified evidence IDs.")
                                        }
                                    }
                                }
                                try inspector.validate(submission["arguments"] as? Object ?? [:],corpus:corpus)
                                try data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                            }
                            let rec = inspector.receipt
                            var fetched = Set(rec.readEvents)
                            if let batch = rec.batchExposedRefs { fetched.formUnion(batch) }
                            if let ranges = rec.exposedRanges { fetched.formUnion(ranges.keys) }
                            if !delta { fetched.formUnion(contract.inherited?.values.map { $0 } ?? []) }
                            value = try DreamCompletion.submit(submission, to: path, contract: contract,
                                corpus: corpus + references(exposed, read: fetched))
                        } else {
                            let args = (p["arguments"] as? Object ?? [:]).filter { !($0.value is NSNull) }
                            var effectiveArgs = args
                            let method = name=="evidence_get" && indexed && (args["radius"] != nil || args["scope"] != nil) ? "timeline_context":name
                            if delta && DreamDeltaReader.toolNames.contains(method) {
                                let file = path.resolvingSymlinksInPath().appendingPathComponent(DreamDeltaIndex.filename)
                                if method == "evidence_get",
                                   effectiveArgs["text_offset"] == nil,
                                   effectiveArgs["start_line"] == nil,
                                   effectiveArgs["ids"] == nil,
                                   let targetID = effectiveArgs["id"] as? String,
                                   let meta = DreamDeltaReader.lookupMeta(file: file, id: targetID),
                                   let prior = waveCovered[meta.ref], !prior.isEmpty,
                                   let gap = DreamHistory.firstUncoveredOffset(spans: prior, totalLength: meta.totalChars),
                                   gap > 0 {
                                    effectiveArgs["text_offset"] = gap
                                }
                                if method == "linked_sources", let memIDs = effectiveArgs["memory_ids"] as? [String], !memIDs.isEmpty {
                                    let memMap = Dictionary(uniqueKeysWithValues: corpus.filter { $0.collection != "event" }.map { ($0.id, $0) })
                                    let resolvedTexts = memIDs.compactMap { mid -> String? in
                                        guard let row = memMap[mid] else { return nil }
                                        return String((row.label + "\n" + row.body).prefix(1800))
                                    }
                                    let existingQueries = effectiveArgs["queries"] as? [String] ?? []
                                    let mergedQueries = existingQueries + resolvedTexts
                                    if !mergedQueries.isEmpty {
                                        effectiveArgs["queries"] = Array(mergedQueries.prefix(32))
                                    }
                                }
                                value = try DreamDeltaReader.query(file: file, method: method, args: effectiveArgs)
                                if !["timeline_overview", "anomaly_scan", "linked_sources", "source_catalog"].contains(method) {
                                    for row in value["items"] as? [Object] ?? [] {
                                        if let id = row["id"] as? String, let ref = row["ref"] as? String {
                                            exposed[id] = ref
                                            if let cs = row["covered_start"] as? Int, let ce = row["covered_end"] as? Int, ce > cs {
                                                waveCovered[ref] = DreamHistory.mergeIntervals((waveCovered[ref] ?? []) + [[cs, ce]])
                                            }
                                        }
                                    }
                                }
                            } else if indexed && ["timeline_search","timeline_context","timeline_overview","evidence_get"].contains(method) {
                                let file = path.resolvingSymlinksInPath().appendingPathComponent(FirstDreamIndex.filename)
                                value = try FirstDreamReader.query(file:file,method:method,args:args)
                                for row in value["items"] as? [Object] ?? [] {
                                    if let id=row["id"] as? String,let ref=row["ref"] as? String { exposed[id]=ref }
                                }
                            } else if indexed && revising && method=="draft_read" {
                                let bytes = try LocalConnector.read(path.appendingPathComponent("draft.json"),max:1_048_576)
                                let text = String(decoding:bytes,as:UTF8.self)
                                let offset = args["offset"] as? Int ?? 0
                                guard Set(args.keys).isSubset(of:["offset"]), (0...text.count).contains(offset) else {
                                    throw MemoryTools.Issue.invalidArguments
                                }
                                var slice:Object=["text":String(text.dropFirst(offset).prefix(8000))]
                                if text.count > offset+8000 {slice["next_offset"]=offset+8000}
                                value=slice
                            } else {
                                value = try search(corpus, p)
                            }
                            inspector.observe(p["name"] as? String ?? "", args: effectiveArgs, result: value)
                            if (indexed || delta) && name=="timeline_search",let last=inspector.lastStep {
                                if last.returned==0 {
                                    value["hint"]="No matches. Try fewer filters or queries with synonyms. Use timeline_overview for valid sources and topics."
                                } else if (last.priorResults ?? 0)==last.returned {
                                    value["hint"]="All returned events already read. Reuse their ids directly. Try another topic, sample=true or next_offset if you need new evidence."
                                }
                            }
                            if indexed,let hint=staging?.reminder(after:inspector.queryCount,plan:plan) {value["next_step"]=hint}
                            if contract?.stage != nil {
                                try? data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                            }
                        }
                        if let rows=value["results"] as? [Object],["memory_save","memory_decide","memory_create","dream_changes"].contains(name) {
                            for row in rows where row["status"] as? String=="fix" {
                                let op = (row["tool"] as? String).flatMap { JarvisMCP.writes.contains($0) ? "." + $0 : nil } ?? ""
                                let index = (row["index"] as? Int).map { "[\($0)]" } ?? ""
                                inspector.reject(name + op + index + "." + Self.issueField(row["error"] as? String))
                            }
                            try data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                        }
                        if let notice = deadlineNotice() { value["soft_deadline_notice"] = notice }
                        guard JSONSerialization.isValidJSONObject(value) else {throw DreamInspector.Rejection("Unable to encode this page. Request a smaller result.")}
                        let encoded = try JSONSerialization.data(withJSONObject: value)
                        reply["result"] =
                            [
                                "content": [["type": "text", "text": String(decoding: encoded, as: UTF8.self)]],
                                "isError": false,
                            ] as Object
                    } catch {
                        let detail=(error as? DreamInspector.Rejection)?.message
                        let method=p["name"] as? String ?? ""
                        let safe=capabilities.contains(method) || method==DreamCompletion.name ? method:"unknown"
                        // Only log the operation and error family. A rejection can include private text.
                        let reason = (error as? DreamCompletion.Problem)?.rawValue ?? Self.issueField(detail)
                        inspector.reject(safe + "." + reason)
                        if contract?.stage != nil {
                            try? data(inspector.receipt).write(to:path.appendingPathComponent("audit.json"),options:.atomic)
                        }
                        var message = detail ?? Self.tip(safe, args:p["arguments"] as? Object ?? [:], live:plan != nil)
                        if let notice = deadlineNotice() {
                            message = (try? json(["error": message, "soft_deadline_notice": notice])) ?? message
                        }
                        reply["result"] = ["content": [["type": "text", "text": message]], "isError": true] as Object
                    }
                default: reply["error"] = ["code": -32601, "message": "Method not found"] as Object
                }
                guard var bytes = try? JSONSerialization.data(withJSONObject: reply) else { return }
                bytes.append(10)
                try? FileHandle.standardOutput.write(contentsOf: bytes)
            }
        }
        exit(0)
    }

    static let names = ["timeline_search", "memory_lookup", "todo_lookup", "evidence_get"]
    // A page operates on an immutable snapshot. No item created by dream_complete
    // becomes searchable in that page, so requesting an empty collection cannot help.
    // Never persist model text, query terms or unexpected field names in diagnostics.
    static func issueField(_ message:String?)->String {
        guard var detail = message else { return "invalid_arguments" }
        if let op = JarvisMCP.writes.first(where: { detail.hasPrefix($0 + ".") }) {
            detail.removeFirst(op.count + 1)
        }
        let valid = ["title","body","appendBody","category","evidence","state","fields","isPrivate","due",
                     "importance","taskDomain","memoryDomain","peopleGroup","projectType","projectCategoryID",
                     "sector","investmentStage","epistemicKind","derivedFrom","evidenceQuotes","projectProfile",
                     "dailyDigest","sectorOverviews","weeklyDigest","summary","decisions","items",
                     "moments","edits","patches","id","ids","read","frozen","done","text","completionReason",
                     "offset","limit","text_offset","start_line","max_chars","links","evidence_missing",
                     "evidence_unknown","evidence_unread"]
        if let field = valid.first(where: { detail.hasPrefix($0+":") || detail.hasPrefix($0+"[") }) { return field }
        if detail.hasPrefix("Review can only") { return "protected_change" }
        if detail.hasPrefix("This record is frozen") { return "frozen_record" }
        if detail.hasPrefix("Use an array") { return "batch_shape" }
        if detail.hasPrefix("Expected fields") { return "row_shape" }
        if detail.hasPrefix("due / taskDomain") { return "task_fields" }
        if detail.contains("unsupported field.") { return "unsupported_field" }
        return "needs_correction"
    }
    static func tip(_ tool:String,args:Object,live:Bool)->String {
        switch tool {
        case "evidence_get":
            return "Use id for one event, or ids for multiple events, following next_offset with the same ids. For a continuation use id and text_offset or 1-based start_line. For neighbors use id and radius (1–12)."
        case "anomaly_scan":
            return "Pass optional id or ids (or omit to scan top >12K docs), scope=delta|all, max_windows (1-8), limit (1-12)."
        case "linked_sources":
            return "Pass queries (text phrases) and/or memory_ids, optional exclude_ids, limit (1-8)."
        case "source_catalog":
            return "Pass optional bucket (all|compact|structured|large|dup_reps), source, offset (>=0), limit (1-48). Then inspect relevant IDs with evidence_get."
        case "timeline_search","timeline_overview":
            if args["sample"] as? Bool==true {return "Sample spans the selection. Omit offset and text_offset, or turn off sample for pagination."}
            return "Use a positive limit, offset ≥ 0 and YYYY-MM-DD dates. Use a group ID such as g1 for topic. Use timeline_search for multiple queries."
        case "memory_lookup","todo_lookup":
            return "Use query or id. Continue a long card with id and text_offset. For pages use next_offset as offset."
        case "dream_complete" where live:
            return "Use summary only to finish. Check references for optional edits, moments and patches. Commit decisions via memory_decide in review."
        default:
            return "Check tools/list for available names and fields. Omit unspecified optional fields."
        }
    }
    static func definitions(stage:DreamStage?,corpus:[DreamRow])->[Object] {
        guard stage == .initial else{return definitions}
        let memory=corpus.contains{$0.collection=="memory"}
        let todo=corpus.contains{$0.collection=="todo"}
        return definitions.filter {
            switch $0["name"] as? String {
            case "memory_lookup":return memory
            case "todo_lookup":return todo
            default:return true
            }
        }
    }
    static var definitions: [Object] {
        zip(
            names,
            [
                "Find events or AI-session user messages by literal query, source or local day; ordered oldest first.",
                "Recall all authorized memories including frozen records by query, category or ID. Search for [frozen] to find dormant evidence.",
                "Find existing to-dos and their completion status.",
                "Read original sources. Pass one event id or ref in id, or pass ids and follow next_offset with the same list. Use an individual id for long continuations.",
            ]
        ).map { name, desc in
            let str = ["type": "string", "maxLength": 160] as Object
            var fields: Object = [
                "id": str, "source": str, "query": str, "day": str,
                "limit": ["type":"integer","minimum":1] as Object,
                "offset": ["type": "integer", "minimum": 0] as Object,
                "text_offset": [
                    "type": "integer", "minimum": 0,
                    "description": "With id only. Continue a long result at next_text_offset.",
                ] as Object,
            ]
            if name=="timeline_search" {fields["queries"]=["type":"array","items":str,"minItems":1] as Object}
            if name=="evidence_get" {
                fields["source"]=nil; fields["query"]=nil; fields["day"]=nil
                fields["ids"]=["type":"array","items":str,"minItems":1] as Object
            }
            return [
                "name": name, "description": desc,
                "annotations": ["readOnlyHint": true, "openWorldHint": false, "destructiveHint": false],
                "inputSchema": [
                    "type": "object", "properties": fields, "additionalProperties": false,
                    "required": [String](),
                ] as Object,
            ]
        }
    }
    static func search(_ rows: [DreamRow], _ p: Object) throws -> Object {
        guard let name = p["name"] as? String, let k = names.firstIndex(of: name) else {
            throw MemoryTools.Issue.invalidArguments
        }
        var a = p["arguments"] as? Object ?? [:]
        if k == 3 { a = try JarvisMCP.evidenceArguments(a) }
        if k==3,a["ids"] != nil {
            let page=try JarvisMCP.evidencePage(a)
            let wanted=Set(page.ids)
            var byKey=[String:DreamRow]()
            for row in rows where row.collection=="event" {
                if wanted.contains(row.id) { byKey[row.id]=row }
                if let key=row.ref,wanted.contains(key) { byKey[key]=row }
            }
            var items=[Object](),missing=[String]()
            for ref in page.ids {
                guard let row=byKey[ref] else {missing.append(ref);continue}
                let result=try search([row],["name":name,"arguments":["id":ref]])
                if let match=(result["items"] as? [Object])?.first {items.append(match)}
                else {missing.append(ref)}
            }
            var value:Object=["items":items,"unavailable":missing]
            value["next_offset"]=page.next
            return value
        }
        var words=[String]()
        if k==0,let raw=a.removeValue(forKey:"queries") {
            guard let terms=raw as? [String],!terms.isEmpty,terms.allSatisfy({!$0.isEmpty && $0.count<=160}) else {throw MemoryTools.Issue.invalidArguments}
            words=terms
        }
        let offset = a["offset"] as? Int ?? 0
        let position = a["text_offset"] as? Int ?? 0
        let limit = min(48,a["limit"] as? Int ?? 8)
        guard limit>0, a["limit"] == nil || a["limit"] is Int, a["offset"] == nil || a["offset"] is Int, offset >= 0, offset <= 1_000_000, position >= 0, position <= 1_000_000,
            a["text_offset"] == nil || (a["text_offset"] is Int && a["id"] is String && offset == 0),
            a.keys.allSatisfy({ ["offset", "limit", "source", "query", "day", "id", "text_offset"].contains($0) }),
            a.filter({ $0.key != "offset" && $0.key != "limit" && $0.key != "text_offset" }).allSatisfy({
                ($0.value as? String)?.count ?? 999 < 161
            }),
            k != 3 || a["id"] as? String != nil
        else { throw MemoryTools.Issue.invalidArguments }
        let q = a["query"] as? String ?? ""
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .current
        var out = [Object]()
        var skipped = 0
        for row in rows where row.collection == ["event", "memory", "todo", "event"][k] {
            if let key = a["id"] as? String, row.id != key && row.ref != key { continue }
            if let source = a["source"] as? String, row.source != source { continue }
            if let stamp = a["day"] as? String, row.at.map({ f.string(from: $0) }) != stamp { continue }
            guard
                q.isEmpty
                    || [row.id, row.label, row.body].contains(where: { $0.localizedCaseInsensitiveContains(q) })
                    || ((k==1 || k==2) && MemoryMatch.Key(q).score(.init(row.label))>=75)
            else { continue }
            if !words.isEmpty && !words.contains(where:{row.label.localizedCaseInsensitiveContains($0) || row.body.localizedCaseInsensitiveContains($0)}) {continue}
            if skipped < offset {
                skipped += 1
                continue
            }
            if out.count == limit { return ["items": out, "next_offset": offset + limit] }
            let text = String(row.body.dropFirst(position).prefix(k == 0 ? 1200 : 5400))
            var value: Object = ["id": row.id, "title": row.label, "text": text]
            if position + text.count < row.body.count { value["next_text_offset"] = position + text.count }
            value["date"] = row.at?.formatted(.iso8601)
            value["source"] = row.source
            value["ref"] = row.ref
            value["mine"] = row.mine
            value["citations"] = row.citations
            value["archivedInto"] = row.archivedInto
            value["keepWithTodo"] = row.paired
            value["frozen"] = row.frozen
            out.append(value)
        }
        return ["items": out]
    }

    static func run(_ prompt: String, corpus: [DreamRow], contract: DreamCompletion.Contract? = nil,
                    deepReview: Bool = false, discovery: FirstDreamRound? = nil, carry: FirstDreamCarry? = nil,
                    carryFile: URL? = nil, deltaIndex: DreamDeltaIndex? = nil) async throws
        -> Reply
    {
        guard prompt.utf8.count < DreamPromptBudget.hardLimit, let binary = Bundle.main.executableURL else { throw WorkIssue.tooLarge }
        let delta = contract?.deltaMode == true
        guard delta == (deltaIndex != nil), !delta || (discovery == nil && contract?.indexed != true
            && contract?.plan == nil && contract?.kind == .organize && contract?.stage != nil)
        else { throw DreamCompletion.Problem.task_changed }
        let outgoing: String
        if let hooks = ModelInputHooks(.dream, .codex) {
            do { outgoing = try await hooks.apply(prompt, limit: DreamPromptBudget.hardLimit - 1) }
            catch WorkIssue.tooLarge { throw ModelInputHooks.Blocked() }
        } else { outgoing = prompt }
        let prompt = outgoing
        let id = UUID()
        let fm = FileManager.default
        let dir = folder(id)
        try Task.checkCancellation()
        let marker = try MaterialScratch.remember(id, kind: .harness, home: deltaIndex?.materialHome)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { MaterialScratch.remove(dir, marker: marker) }
        var progress: DeltaProgress?
        defer {
            if let progress, let carryFile, let snapshot = progress.read() {
                let saved = DeltaProgress(context: progress.context, snapshot: snapshot)
                try? data(saved).write(to: carryFile, options: .atomic)
            } else if !delta, let carry, let carryFile { carry.capture(from: dir, to: carryFile) }
        }
        if let stage=carry?.stage {try stage.write(to:dir.appendingPathComponent("staged.json"),options:.atomic)}
        if let decisions=carry?.decisions {try decisions.write(to:dir.appendingPathComponent("decisions.json"),options:.atomic)}
        if let log=carry?.audit {try data(log).write(to:dir.appendingPathComponent("audit.json"),options:.atomic)}
        let started = Date()
        func makeTrace()->DreamTrace {
            var trace=DreamTrace()
            trace.audit=(try? Data(contentsOf:dir.appendingPathComponent("audit.json"))).flatMap{try? JSONDecoder().decode(DreamAudit.self,from:$0)}
            trace.elapsed=Date().timeIntervalSince(started)
            trace.effort=deepReview ? "xhigh":nil
            return trace
        }
        if let discovery {
            try fm.linkItem(at:discovery.index.file,to:dir.appendingPathComponent(FirstDreamIndex.filename))
            if let draft=discovery.draft {
                guard fm.createFile(atPath:dir.appendingPathComponent("draft.json").path,contents:Data(draft.utf8),
                                    attributes:[.posixPermissions:0o400]) else {throw MemoryTools.Issue.unavailable}
            }
        }
        var inventory = delta ? corpus.filter { $0.collection != "event" } : corpus
        if let writer=discovery?.writer {inventory+=await writer.catalog}
        let bytes = try data(inventory)
        if let deltaIndex, let contract {
            let file = dir.appendingPathComponent(DreamDeltaIndex.filename)
            let properties = try deltaIndex.file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else { throw MemoryTools.Issue.unavailable }
            try fm.copyItem(at: deltaIndex.file, to: file)
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
            if let carryFile {
                progress = try resumeDelta(carryFile, id: id, contract: contract, corpus: bytes, index: deltaIndex)
            }
        }
        guard bytes.count <= 128 * 1024 * 1024,
            fm.createFile(
                atPath: dir.appendingPathComponent("corpus.json").path, contents: bytes,
                attributes: [.posixPermissions: 0o600])
        else { throw WorkIssue.tooLarge }
        if let contract {
            try JSONEncoder().encode(contract).write(
                to: dir.appendingPathComponent("contract.json"), options: .atomic)
        }
        var args = WorkBridge.arguments(.codex, access: .restricted, assistant: true)
        args.removeLast()
        if deepReview,let i = args.firstIndex(where:{$0.hasPrefix("model_reasoning_effort=")}) {
            args[i] = "model_reasoning_effort=\"xhigh\""
        }
        args += [
            "-c", "mcp_servers.jarvis_dream.command=" + (try json(binary.path)),
            "-c", "mcp_servers.jarvis_dream.args=" + (try json(["--dream-mcp", id.uuidString])),
            "-c", "mcp_servers.jarvis_dream.required=true", "-",
        ]
        let watcher:Task<Void,Never>?=discovery?.writer.map{ writer in
            Task { @MainActor in
                while !Task.isCancelled {
                    if fm.fileExists(atPath:dir.appendingPathComponent("batch-request.json").path) {writer.handle(dir)}
                    do {try await Task.sleep(for:.milliseconds(100))}catch{return}
                }
            }
        }
        defer {watcher?.cancel()}
        let payload: Data
        do {
            if let activity=discovery?.activity {await activity.begin(dir.appendingPathComponent("audit.json"),attempt:contract?.attempt ?? 1,prior:carry?.audit)}
            // Delta deadlines are advisory. Explicit cancellation still stops the child.
            let timeout: Double? = delta ? nil : (discovery == nil ? 780 : 2400)
            try Task.checkCancellation()
            payload = try await withTaskCancellationHandler(operation:{try await WorkBridge.invoke("codex", args, at: dir, input: prompt + "\n",
                timeout:timeout,assistantProvider:true,compactToolLog:delta || discovery != nil)},onCancel:{watcher?.cancel()})
        } catch WorkIssue.contentRestricted { throw WorkIssue.contentRestricted } catch WorkIssue.authorization {
            throw WorkIssue.authorization
        } catch {
            try Task.checkCancellation()
            if let contract, fm.fileExists(atPath: dir.appendingPathComponent("submitted.json").path) {
                let receipt = try DreamCompletion.receive(dir, contract)
                var saved=makeTrace()
                saved.providerOutcome = (error as? WorkIssue) == .failed ? "provider_failed" : "interrupted"
                saved.receiptOutcome = "recovered"
                saved.tools=[DreamCompletion.name]
                return Reply(text:receipt.text,trace:saved)
            }
            if let issue = error as? WorkIssue {
                if issue == .launch || issue == .notInstalled { throw DreamInterruption.startup }
                if issue == .timeout { throw DreamInterruption.offline }
            }
            if contract != nil, let issue = error as? WorkIssue {
                if issue == .failed { throw DreamCompletion.Problem.provider_failed }
                if issue == .noAnswer { throw DreamCompletion.Problem.missing_receipt }
            }
            throw error
        }
        try Task.checkCancellation()
        if WorkBridge.flagsRestrictedContent(payload) { throw WorkIssue.contentRestricted }
        if WorkBridge.needsLogin(payload) { throw WorkIssue.authorization }
        var trace = makeTrace()
        for line in payload.split(separator: 10) {
            guard let event = WorkBridge.dict(Data(line)) else { continue }
            if event["type"] as? String == "item.completed", let item = event["item"] as? Object,
                let tool = item["tool"] as? String, names.contains(tool) || DreamDeltaReader.toolNames.contains(tool) || JarvisMCP.writes.contains(tool) || tool=="dream_changes" || FirstDreamReader.names.contains(tool) || FirstDreamStaging.names.contains(tool) || FirstDreamReviewPlan.names.contains(tool) || tool == DreamCompletion.name,
                item["status"] as? String != "failed"
            {
                trace.tools.append(tool)
            }
            if let usage = event["usage"] as? Object {
                if let cached = usage["cached_input_tokens"] as? Int {trace.cachedTokens=(trace.cachedTokens ?? 0)+cached}
                trace.tokensIn += usage["input_tokens"] as? Int ?? 0
                trace.tokensOut += usage["output_tokens"] as? Int ?? 0
            }
        }
        if let contract {
            do {
                let receipt = try DreamCompletion.receive(dir, contract)
                trace.providerOutcome = "completed"
                trace.receiptOutcome = "verified"
                return Reply(text: receipt.text, trace: trace)
            } catch DreamCompletion.Problem.missing_receipt {
                if let cause = DreamInterruption.detect(payload) { throw cause }
                throw DreamCompletion.Problem.missing_receipt
            }
        }
        return Reply(text: try WorkBridge.response(payload, agent: .codex, finalOnly: true), trace: trace)
    }
}
