import Foundation

/// The app owns checkpoint storage. The ephemeral MCP process sees a copy only.
/// A checkpoint is never applied to the real library, even after a crash.
struct FirstDreamCarry:Codable {
    var context:String
    var audit:DreamAudit?
    var stage:Data?
    var decisions:Data?
    static func load(_ url:URL, context:String)->Self {
        guard let data=try? LocalConnector.read(url,max:16*1024*1024),
              let prior=try? JSONDecoder().decode(Self.self,from:data),prior.context==context else{return Self(context:context)}
        return prior
    }
    func capture(from folder:URL, to url:URL) {
        var next=self
        if let bytes=try? LocalConnector.read(folder.appendingPathComponent("audit.json"),max:8*1024*1024),
           var log=try? JSONDecoder().decode(DreamAudit.self,from:bytes) {
            // Keep counts and citations across attempts, not query bodies or repeated step lists.
            log.steps=nil
            next.audit=log
        }
        if let bytes=try? LocalConnector.read(folder.appendingPathComponent("staged.json"),max:1_048_576) {next.stage=bytes}
        if let bytes=try? LocalConnector.read(folder.appendingPathComponent("decisions.json"),max:1_048_576) {next.decisions=bytes}
        guard let data=try? JSONEncoder().encode(next) else{return}
        let tmp=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        if FileManager.default.createFile(atPath:tmp.path,contents:data,attributes:[.posixPermissions:0o600]) {
            _=rename(tmp.path,url.path)
        }
    }
}

/// Upsert small batches as soon as a topic is understood. The review inherits
/// the first draft, including unchanged entries. Only dream_complete can seal it.
@MainActor struct FirstDreamStaging {
    typealias Object=[String:Any]
    let folder:URL
    let indexed:Int
    let sources:Int
    private var records=[String:Object]()
    private var serial=0
    private var url:URL {folder.appendingPathComponent("staged.json")}
    nonisolated static let names=["draft_save","draft_list"]
    static var tools:[Object] {
        [
            ["name":"draft_save","description":"Save grounded edits now. Nothing goes to the live library. Same category and exact title (or same todo text) updates the staged proposal. Fix only rejected items. Discard specific proposal IDs to retract or rename them.",
             "inputSchema":["type":"object","additionalProperties":false,"properties":[
                "edits":["type":"array","items":["type":"object"]] as Object,
                "discard":["type":"array","items":["type":"string"]] as Object
             ]] as Object],
            ["name":"draft_list","description":"List staged proposal IDs, titles, evidence and content. Follow next_offset.",
             "annotations":["readOnlyHint":true],
             "inputSchema":["type":"object","additionalProperties":false,"properties":["offset":["type":"integer","minimum":0] as Object]] as Object]
        ]
    }
    init(folder:URL,contract:DreamCompletion.Contract?)throws {
        self.folder=folder
        indexed=contract?.total ?? 0
        sources=contract?.sources ?? 0
        if FileManager.default.fileExists(atPath:url.path) {
            let bytes=try LocalConnector.read(url,max:1_048_576)
            guard let obj=try JSONSerialization.jsonObject(with:bytes) as? Object,
                  let items=obj["records"] as? [String:Object],let n=obj["serial"] as? Int else {throw DreamCompletion.Problem.invalid_receipt}
            records=items
            serial=n
        } else if contract?.inherited != nil {
            let bytes=try LocalConnector.read(folder.appendingPathComponent("draft.json"),max:1_048_576)
            guard let draft=try JSONSerialization.jsonObject(with:bytes) as? Object,let edits=draft["edits"] as? [Object] else {throw DreamCompletion.Problem.invalid_receipt}
            for edit in edits { serial+=1; records["c\(serial)"]=edit }
        }
    }
    func reminder(after count:Int,plan:FirstDreamReviewPlan?=nil)->String? {
        guard count>0 && count.isMultiple(of:20) else{return nil}
        if let plan {
            if plan.review {return "Review saved memories with memory_review. Check conflicting evidence and report unresolved issues. No need to repeat exploration."}
            return "Already written: \(plan.written.count). Use memory_save to preserve new findings before further searches. Continue where evidence is still missing."
        }
        if records.isEmpty {return "No proposals saved yet. Save grounded work now with draft_save before exploring further. Use sample=true to inspect a broad time range."}
        return "Saved proposals: \(records.count). Check draft_list for gaps. Save new findings as you go. Finish once remaining searches no longer change the result."
    }
    private var keys:[String] {records.keys.sorted{Int($0.dropFirst())! < Int($1.dropFirst())!}}
    private func identity(_ edit:Object)->[String] {
        let args=edit["arguments"] as? Object ?? [:]
        return [edit["tool"] as? String ?? "",args["category"] as? String ?? "",
                ((args["title"] ?? args["text"]) as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)]
    }
    func list(_ args:Object)throws->Object {
        let offset=args["offset"] as? Int ?? 0
        guard offset>=0,offset<=records.count else{throw DreamInspector.Rejection("Invalid draft_list offset.")}
        let slice=keys.dropFirst(offset).prefix(12)
        var result:Object=["count":records.count,"items":slice.map{["proposal":$0,"edit":records[$0]!] as Object}]
        if offset+slice.count<records.count {result["next_offset"]=offset+slice.count}
        return result
    }

    mutating func accept(_ args:Object,allowed:Set<String>,final:Bool) throws -> Object {
        let discard=args["discard"] as? [String] ?? []
        guard !final || discard.isEmpty,discard.allSatisfy({records[$0] != nil}),
              let edits=(args["edits"] ?? (final ? NSNull() as Any : [] as [Object])) as? [Object]
        else {throw DreamInspector.Rejection("Supply edits as an array. Use draft_list to check IDs before discarding.")}
        if final,let patches=args["patches"] as? [Object] {
            for (i,item) in patches.enumerated() {
                guard let refs=item["evidence"] as? [String], !refs.isEmpty,refs.allSatisfy(allowed.contains) else {
                    throw DreamInspector.Rejection("patches[\(i)] needs fully retrieved evidence IDs.")
                }
            }
        }
        var next=records
        var n=serial
        var errors=[String]()
        var accepted=[String]()
        for key in discard {next.removeValue(forKey:key)}
        var lookup=[[String]:String]()
        for (key,edit) in next {lookup[identity(edit)]=key}
        for (i,edit) in edits.enumerated() {
            let label="edits[\(i)]"
            guard let refs=edit["evidence"] as? [String],!refs.isEmpty,refs.allSatisfy(allowed.contains) else {
                errors.append("\(label): use fully read event IDs. Read missing IDs or long continuations via evidence_get.")
                continue
            }
            guard let name=edit["tool"] as? String,let input=edit["arguments"] as? Object,
                  ["memory_create","todo_create"].contains(name),
                  Set(input.keys).isDisjoint(with:["source","occurred","id","links","done","frozen","pinned"]) else {
                errors.append("\(label): require tool=memory_create or todo_create and arguments. Do not set source/occurred/id/links/done/frozen/pinned.")
                continue
            }
            if name=="memory_create",!(1...15000).contains((input["body"] as? String ?? "").unicodeScalars.count) {
                errors.append("\(label): memory body must contain 1-15000 characters.")
                continue
            }
            do {try AssistantEdits.validateCreation(name:name,args:input)}
            catch {
                errors.append("\(label): invalid arguments. For memory use category,title,body. For todo use text. Omit uncertain fields. Check state/fields indices, importance only on tasks/knowledge and taskDomain only on tasks/todos.")
                continue
            }
            let identity=identity(edit)
            let key:String
            if let prior=lookup[identity] {key=prior}
            else {n+=1;key="c\(n)";lookup[identity]=key}
            next[key]=edit
            accepted.append(key)
        }
        let data=try JSONSerialization.data(withJSONObject:["records":next,"serial":n] as Object,options:.sortedKeys)
        guard data.count<445_000 else {throw DreamInspector.Rejection("Draft too large. Condense long bodies before saving. Previous proposals unchanged.")}
        try data.write(to:url,options:.atomic)
        records=next
        serial=n
        if !errors.isEmpty {
            throw DreamInspector.Rejection("Saved \(accepted.count) valid proposals, total \(records.count). Correct only the \(errors.count) rows below in edits. Use edits=[] to keep valid proposals. "+errors.prefix(8).joined(separator:" "))
        }
        if !final {return ["saved":accepted,"count":next.count,"committed":false]}
        var result=args
        let proposals=keys.compactMap{records[$0]}
        result["edits"]=proposals
        // Legacy coverage notes are accepted, never demanded as a quota override.
        result.removeValue(forKey:"coverage_note")
        return result
    }
    nonisolated static func sparse(indexed:Int,sources:Int,changes:Int)->Bool {
        indexed>=10_000 && sources>=3 && changes<10
    }
}
