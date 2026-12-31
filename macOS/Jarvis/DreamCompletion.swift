import CryptoKit
import Darwin
import Foundation
import os

/// The model must explicitly submit the job. An ordinary final chat message cannot advance a cursor.
struct DreamCompletion {
    typealias Object = [String: Any]
    enum Kind: String, Codable { case organize, report }
    enum Problem: String, Error {
        case missing_receipt, invalid_receipt, attempt_limit, task_changed, conflicting_receipt, busy, provider_failed
    }
    struct Contract: Codable {
        let key: String
        let attempt: Int
        let kind: Kind
        var stage: DreamStage? = nil
        var indexed:Bool?
        var inherited:[String:String]?
        var total:Int?
        var sources:Int?
        var prior:DreamAudit?
        var previousIDs:[String:String]?
        var plan:FirstDreamReviewPlan?
        var deltaMode: Bool? = nil
        var softDeadlineSeconds: Int? = nil
        var deltaRefs: [String]? = nil
        var verifiedCardVersions: [String: String]? = nil
        var priorCoverage: [String: [[Int]]]? = nil
        var repairQueue: [String]? = nil
        var existingSectors: [String]? = nil
        var customCategories: [ProjectCategory]? = nil
    }
    struct Receipt: Codable {
        let key: String
        let attempt: Int
        let digest: String
        let text: String
    }
    struct Ticket: Codable {
        var used: Int = 0
        var issue: String?
        var authorizationVersion: String?
        var accepted: String?
        var acceptedAt: Date?
        var context: String?
        var pending: Receipt?
        struct Attempt: Codable, Sendable {
            let number:Int
            let step:String
            let result:String
            let seconds:Double
            var startedAt: Date? = nil
            var exitCode: Int32? = nil
            var receiptStatus: String? = nil
            var softNudges: Int? = nil
        }
        var outcomes:[Attempt]?
        var interruptions:Int?
        var pendingTrace:DreamTrace?
        var through: Date?
    }
    static let limit = 3
    static let name = "dream_complete"
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    let key: String
    let home: URL
    let kind: Kind
    init(home: URL, kind: Kind, identity: String) {
        self.home = home
        self.kind = kind
        key = Self.digest(Data((kind.rawValue + "\n" + identity).utf8))
    }
    var file: URL {
        DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("tickets/" + key + ".json")
    }
    func read() throws -> Ticket {
        do { return try JSONDecoder().decode(Ticket.self, from: Data(contentsOf: file)) } catch let e as CocoaError
            where e.code == .fileReadNoSuchFile
        { return Ticket() }
    }
    /// Only inspect the newest ticket, and decode no model text or private evidence for the UI.
    static func latestAttempt(home: URL, issue: String) -> Ticket.Attempt? {
        struct Diagnostics: Decodable {
            let issue: String?
            let outcomes: [Ticket.Attempt]?
        }
        let folder = DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("tickets")
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        else { return nil }
        var latest: (file: URL, modified: Date)?
        for file in files where file.pathExtension == "json" {
            guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink == false, let date = info.contentModificationDate,
                  date > (latest?.modified ?? .distantPast) else { continue }
            latest = (file, date)
        }
        guard let latest, let data = try? LocalConnector.read(latest.file, max: 8 * 1024 * 1024),
              let ticket = try? JSONDecoder().decode(Diagnostics.self, from: data),
              let attempt = ticket.outcomes?.last, attempt.result != "accepted", ticket.issue == attempt.result,
              issue == ticket.issue || issue == "attempt_limit" || issue == "review_failed" else { return nil }
        return attempt
    }
    func save(_ ticket: Ticket) throws {
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        guard
            fm.createFile(
                atPath: tmp.path, contents: try JSONEncoder().encode(ticket), attributes: [.posixPermissions: 0o600]),
            rename(tmp.path, file.path) == 0
        else { throw MemoryTools.Issue.unavailable }
    }
    // A separate inode is essential. Each successful save replaces the JSON file.
    func lockTicket() throws -> Int32 {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(file.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MemoryTools.Issue.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Problem.busy
        }
        return fd
    }
    private static let loginKey = "jarvis.dream.loginGeneration.v1"
    static var generationForScope:String { UserDefaults.standard.string(forKey:loginKey) ?? "" }
    static func loginConfirmed() {
        UserDefaults.standard.set(UUID().uuidString, forKey: loginKey)
    }
    var carryFile:URL {file.deletingPathExtension().appendingPathExtension("progress")}
    func clearPending() throws {
        let fd = try lockTicket()
        defer { close(fd) }
        var state = try read()
        try? FileManager.default.removeItem(at:carryFile)
        guard state.pending != nil else { return }
        state.pendingTrace = nil
        state.pending = nil
        try save(state)
    }

    static func definition(_ c: Contract) -> Object {
        let edits = JarvisMCP.list(JarvisMCP.editItem())
        let patches = JarvisMCP.list(JarvisMCP.patchItem(c.stage))
        let summary: Object = ["type": "string", "minLength": 1, "maxLength": 5000]
        func list(_ props:Object, _ required:[String], _ description:String)->Object {
            let item:Object=["type":"object","properties":props,"required":required,"additionalProperties":false]
            return ["type":"array","items":item,"description":description]
        }
        let string:Object=["type":"string","minLength":1]
        let sources:Object=["type":"array","minItems":1,"items":string,"uniqueItems":true]
        let moments=list(["title":string,"detail":string,"evidence":JarvisMCP.evidence],["title","evidence"],"Notable timeline events.")
        let planItems=list(["id":string,"action":["type":"string","minLength":1,"maxLength":200] as Object,
            "importance":["type":"integer","minimum":0,"maximum":2] as Object,
            "progress":["type":"integer","minimum":0,"maximum":100] as Object,"sameAs":string],
            ["id","action","importance","progress"],"Plan open to-dos, each ID at most once.")
        let deletions=list(["id":string,"reason":string],["id","reason"],"Verified obsolete cards only.")
        let merges=list(["keep":string,"from":sources,"body":string,"reason":string],
                        ["keep","from","body","reason"], "Keep one existing ID and absorb the other memory IDs. A same review alone has no merge effect.")
        let verdict:Object=["type":"string","enum":["same","separate","conflict"]]
        let reviews=list(["left":string,"right":string,"verdict":verdict,"reason":string,"deferredReason":string],
                         ["left","right","verdict","reason"], "For identical projects or tasks also send merges. If unsafe, state a specific deferredReason.")
        let dailyKeyEvents = list(
            [
                "title": string,
                "detail": string,
                "projectTitle": string,
                "epistemicKind": ["type": "string", "enum": MemoryEpistemicKind.allCases.map(\.rawValue)] as Object,
                "evidence": JarvisMCP.evidence,
            ],
            ["title", "detail"],
            "Structured key events for today's overview."
        )
        let dailyDigest: Object = [
            "type": ["object", "null"],
            "additionalProperties": false,
            "properties": [
                "summary": ["type": "string", "minLength": 1, "maxLength": DreamV4Guards.maxDailyDigestChars] as Object,
                "highlightedProjects": ["type": "array", "items": string] as Object,
                "keyEvents": dailyKeyEvents,
            ] as Object,
            "required": ["summary"],
            "description": "Concise daily overview <= 300 chars; omit absent sections, never pad.",
        ]
        let sectorOverviews = list(
            [
                "sector": ["type": "string", "minLength": 1, "maxLength": 80] as Object,
                "overview": ["type": "string", "minLength": 1, "maxLength": DreamV4Guards.maxSectorOverviewChars] as Object,
                "evidence": JarvisMCP.evidence,
            ],
            ["sector", "overview"],
            "Fine-grained industry sub-sector syntheses (<= 200 chars each, never broad umbrellas)."
        )
        let weeklyDigest: Object = [
            "type": ["object", "null"],
            "additionalProperties": false,
            "properties": [
                "weekStart": string,
                "weekEnd": string,
                "summary": ["type": "string", "minLength": 1, "maxLength": DreamV4Guards.maxWeeklyDigestChars] as Object,
                "followUps": ["type": "array", "items": string] as Object,
                "newMemoryCount": ["type": "integer", "minimum": 0] as Object,
            ] as Object,
            "required": ["weekStart", "weekEnd", "summary"],
            "description": "Concise weekly synthesis <= 300 chars with follow-up items.",
        ]
        var fields: Object =
            c.kind == .report
            ? ["body": summary]
            : [
                "summary": summary, "edits": edits, "patches": patches, "moments": moments, "merges": merges,
                "deletions": deletions, "todoPlan": planItems, "identityReview": reviews,
                "message": ["type":["object","null"],"additionalProperties":false,
                    "properties":["title":string,"text":string,"kind":["type":"string","enum":["question","suggestion"]] as Object,
                                  "todo":string,"evidence":JarvisMCP.evidence] as Object,"required":["title","text","kind"]] as Object,
                "relations": ["type": "array", "items": ["type": "array", "items": ["type": "string"]] as Object]
                    as Object,
                "dailyDigest": dailyDigest,
                "sectorOverviews": sectorOverviews,
                "weeklyDigest": weeklyDigest,
            ]
        if let plan=c.plan {
            fields=["summary":summary,"moments":moments,"relations":fields["relations"]!,"patches":patches]
            if plan.review {
                fields["edits"]=edits
                fields["decisions"]=FirstDreamReviewPlan.decisionList
            }
        } else if c.indexed==true {
            fields["coverage_note"]=["type":"string","description":"Explain evidence gaps when very few proposals are supported."]
        }
        return [
            "name": name,
            "description":
                c.kind == .report ? "Submit the final report in body." : "Submit summary after verification. Already staged operations are included. Correct invalid fields if rejected.",
            "inputSchema": [
                "type": "object", "properties": fields,
                "required": c.kind == .report ? ["body"] : (c.plan == nil && !JarvisMCP.supported(c) ? ["summary","edits"]:["summary"]), "additionalProperties": false,
            ] as Object,
            "annotations": [
                "readOnlyHint": false, "idempotentHint": true, "destructiveHint": false, "openWorldHint": false,
            ],
        ]
    }
    static func validate(_ args: Object, kind: Kind, corpus: [DreamRow]) throws {
        let invalid = Problem.invalid_receipt
        guard let text = args[kind == .report ? "body" : "summary"] as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 5000
        else { throw invalid }
        if kind == .report {
            guard args.count == 1 else { throw invalid }
            return
        }
        guard
            Set(args.keys).isSubset(of: [
                "summary", "moments", "edits", "patches", "relations", "message", "merges", "deletions", "todoPlan",
                "identityReview", "dailyDigest", "sectorOverviews", "weeklyDigest",
            ]),
            let edits = args["edits"] as? [Object]
        else { throw invalid }
        _ = try DreamReduction.parse(args, ids: Set(corpus.filter { $0.collection == "memory" }.map(\.id)))
        let events = Set(corpus.filter { $0.collection == "event" }.flatMap { [$0.id, $0.ref ?? $0.id] })
        let ids = Set(corpus.filter { $0.collection != "event" }.map(\.id))
        func check(_ item: Object, _ required: Bool) throws {
            if let raw=item["evidence"], !(raw is [String]) {throw invalid}
            let refs = item["evidence"] as? [String] ?? []
            guard !required || !refs.isEmpty, Set(refs).isSubset(of: events) else { throw invalid }
        }
        for edit in edits {
            guard let name = edit["tool"] as? String, ["memory_create", "todo_create"].contains(name),
                edit["arguments"] is Object
            else { throw invalid }
            try check(edit, true)
        }
        if let rows = args["moments"] {
            guard let list = rows as? [Object] else { throw invalid }
            for m in list { try check(m, true) }
        }
        if let patches = args["patches"] {
            guard let list = patches as? [Object] else { throw invalid }
            for p in list {
                guard let id = p["id"] as? String, ids.contains(id) else { throw invalid }
                try check(p, false)
            }
        }
        if let raw = args["todoPlan"] {
            let tasks = Set(corpus.filter { $0.collection == "todo" }.map(\.id))
            guard let plans = raw as? [Object],plans.count <= tasks.count else { throw invalid }
            var used = Set<String>()
            for plan in plans {
                guard let id = plan["id"] as? String, tasks.contains(id), used.insert(id).inserted,
                      let text = plan["action"] as? String, !text.isEmpty,text.count <= 200,
                      let rank = plan["importance"] as? Int,(0...2).contains(rank),
                      let progress = plan["progress"] as? Int,(0...100).contains(progress) else { throw invalid }
                if let other = plan["sameAs"] as? String,other != "" && (id == other || !tasks.contains(other)) { throw invalid }
            }
        }
        if let raw = args["identityReview"] {
            guard let reviews = raw as? [Object] else { throw invalid }
            for review in reviews {
                guard let a = review["left"] as? String,let b = review["right"] as? String,
                      a != b,ids.contains(a),ids.contains(b),let why = review["reason"] as? String,
                      !why.isEmpty, why.count <= 380,["same","conflict","separate"].contains(review["verdict"] as? String ?? "") else { throw invalid }
            }
        }
        if let links = args["relations"] {
            guard let pairs = links as? [[String]], pairs.allSatisfy({ $0.count == 2 }) else { throw invalid }
        }
        if let message = args["message"], !(message is NSNull) {
            guard let msg = message as? Object else { throw invalid }
            try check(msg, false)
        }
        if let rawDaily = args["dailyDigest"], !(rawDaily is NSNull) {
            guard let daily = rawDaily as? Object,
                  Set(daily.keys).isSubset(of: ["summary", "highlightedProjects", "keyEvents"]),
                  let summary = daily["summary"] as? String
            else { throw invalid }
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= DreamV4Guards.maxDailyDigestChars else { throw invalid }
            if let hp = daily["highlightedProjects"], !(hp is [String]) { throw invalid }
            if let rawEvents = daily["keyEvents"] {
                guard let keyEvents = rawEvents as? [Object] else { throw invalid }
                for ev in keyEvents {
                    guard Set(ev.keys).isSubset(of: ["title", "detail", "projectTitle", "epistemicKind", "evidence"]),
                          let t = ev["title"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          let d = ev["detail"] as? String, !d.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { throw invalid }
                    if let pt = ev["projectTitle"], !(pt is String) { throw invalid }
                    if let ek = ev["epistemicKind"] {
                        guard let str = ek as? String, MemoryEpistemicKind.parse(str) != nil else { throw invalid }
                    }
                    if ev["evidence"] != nil { try check(ev, false) }
                }
            }
        }
        if let rawSectors = args["sectorOverviews"] {
            guard let overviews = rawSectors as? [Object] else { throw invalid }
            for item in overviews {
                guard Set(item.keys).isSubset(of: ["sector", "overview", "evidence"]),
                      let sector = item["sector"] as? String,
                      let overview = item["overview"] as? String
                else { throw invalid }
                let trimmedSector = sector.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedOverview = overview.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedSector.isEmpty, !DreamV4Guards.isBroadUmbrellaSector(trimmedSector),
                      !trimmedOverview.isEmpty, trimmedOverview.count <= DreamV4Guards.maxSectorOverviewChars
                else { throw invalid }
                if item["evidence"] != nil { try check(item, false) }
            }
        }
        if let rawWeekly = args["weeklyDigest"], !(rawWeekly is NSNull) {
            guard let weekly = rawWeekly as? Object,
                  Set(weekly.keys).isSubset(of: ["weekStart", "weekEnd", "summary", "followUps", "newMemoryCount"]),
                  let weekStart = weekly["weekStart"] as? String,
                  let weekEnd = weekly["weekEnd"] as? String,
                  let summary = weekly["summary"] as? String
            else { throw invalid }
            let dayFmt = DateFormatter()
            dayFmt.locale = Locale(identifier: "en_US_POSIX")
            dayFmt.calendar = Calendar(identifier: .gregorian)
            dayFmt.timeZone = .current
            dayFmt.dateFormat = "yyyy-MM-dd"
            dayFmt.isLenient = false
            guard weekStart.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil,
                  weekEnd.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil,
                  let dStart = dayFmt.date(from: weekStart), dayFmt.string(from: dStart) == weekStart,
                  let dEnd = dayFmt.date(from: weekEnd), dayFmt.string(from: dEnd) == weekEnd,
                  dStart <= dEnd
            else { throw invalid }
            let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= DreamV4Guards.maxWeeklyDigestChars else { throw invalid }
            if let followUps = weekly["followUps"], !(followUps is [String]) { throw invalid }
            if let rawCount = weekly["newMemoryCount"] {
                guard let n = rawCount as? Int, CFGetTypeID(rawCount as CFTypeRef) != CFBooleanGetTypeID(), n >= 0
                else { throw invalid }
            }
        }
    }
    /// Field-level diagnostic validator invoked during live MCP submission before `validate`.
    /// Surfaces exact key/index errors as `DreamInspector.Rejection` instead of opaque `invalid_receipt`.
    static func explainValidation(_ args: Object, kind: Kind, corpus: [DreamRow]) throws {
        typealias Reject = DreamInspector.Rejection
        let keyName = kind == .report ? "body" : "summary"
        guard let text = args[keyName] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Reject("\(keyName): provide a non-empty \(keyName) (1–5000 chars).")
        }
        guard text.count <= 5000 else {
            throw Reject("\(keyName): exceeds 5000 chars (got \(text.count)). Shorten concisely.")
        }
        if kind == .report {
            let extra = Set(args.keys).subtracting(["body"]).sorted()
            if !extra.isEmpty { throw Reject("body: unsupported extra keys \(extra.joined(separator: ", ")).") }
            return
        }
        let allowedTop: Set<String> = [
            "summary", "moments", "edits", "patches", "relations", "message", "merges", "deletions", "todoPlan",
            "identityReview", "dailyDigest", "sectorOverviews", "weeklyDigest",
        ]
        let extraTop = Set(args.keys).subtracting(allowedTop).sorted()
        if !extraTop.isEmpty {
            throw Reject("dream_complete: unsupported top-level key(s): \(extraTop.joined(separator: ", ")).")
        }
        if let rawDaily = args["dailyDigest"], !(rawDaily is NSNull) {
            guard let daily = rawDaily as? Object else { throw Reject("dailyDigest: must be an object or null.") }
            let extraDaily = Set(daily.keys).subtracting(["summary", "highlightedProjects", "keyEvents"]).sorted()
            if !extraDaily.isEmpty {
                throw Reject("dailyDigest: unsupported key(s) \(extraDaily.joined(separator: ", ")). Allowed: summary, highlightedProjects, keyEvents.")
            }
            guard let s = daily["summary"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Reject("dailyDigest.summary: required non-empty string (<= \(DreamV4Guards.maxDailyDigestChars) chars).")
            }
            if s.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxDailyDigestChars {
                throw Reject("dailyDigest.summary: exceeds \(DreamV4Guards.maxDailyDigestChars) chars (got \(s.trimmingCharacters(in: .whitespacesAndNewlines).count)).")
            }
            if let hp = daily["highlightedProjects"], !(hp is [String]) {
                throw Reject("dailyDigest.highlightedProjects: must be an array of project title strings.")
            }
            if let rawEvents = daily["keyEvents"] {
                guard let keyEvents = rawEvents as? [Object] else {
                    throw Reject("dailyDigest.keyEvents: must be an array of objects.")
                }
                for (i, ev) in keyEvents.enumerated() {
                    let extraEv = Set(ev.keys).subtracting(["title", "detail", "projectTitle", "epistemicKind", "evidence"]).sorted()
                    if !extraEv.isEmpty {
                        throw Reject("dailyDigest.keyEvents[\(i)]: unsupported key(s) \(extraEv.joined(separator: ", ")). Allowed: title, detail, projectTitle, epistemicKind, evidence.")
                    }
                    if (ev["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw Reject("dailyDigest.keyEvents[\(i)].title: required non-empty string.")
                    }
                    if (ev["detail"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        throw Reject("dailyDigest.keyEvents[\(i)].detail: required non-empty string.")
                    }
                    if let ek = ev["epistemicKind"], !(ek is String && MemoryEpistemicKind.parse(ek as! String) != nil) {
                        throw Reject("dailyDigest.keyEvents[\(i)].epistemicKind: must be fact, inference, preference, or opinion.")
                    }
                }
            }
        }
        if let rawSectors = args["sectorOverviews"] {
            guard let overviews = rawSectors as? [Object] else {
                throw Reject("sectorOverviews: must be an array of {sector, overview, evidence?}.")
            }
            for (i, item) in overviews.enumerated() {
                let extraSec = Set(item.keys).subtracting(["sector", "overview", "evidence"]).sorted()
                if !extraSec.isEmpty {
                    throw Reject("sectorOverviews[\(i)]: unsupported key(s) \(extraSec.joined(separator: ", ")). Allowed: sector, overview, evidence.")
                }
                guard let sec = item["sector"] as? String, !sec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Reject("sectorOverviews[\(i)].sector: required non-empty sub-sector string.")
                }
                if DreamV4Guards.isBroadUmbrellaSector(sec) {
                    throw Reject("sectorOverviews[\(i)].sector: '\(sec)' is too broad; use a fine-grained sub-sector.")
                }
                guard let ov = item["overview"] as? String, !ov.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Reject("sectorOverviews[\(i)].overview: required non-empty string (<= \(DreamV4Guards.maxSectorOverviewChars) chars).")
                }
                if ov.trimmingCharacters(in: .whitespacesAndNewlines).count > DreamV4Guards.maxSectorOverviewChars {
                    throw Reject("sectorOverviews[\(i)].overview: exceeds \(DreamV4Guards.maxSectorOverviewChars) chars (got \(ov.trimmingCharacters(in: .whitespacesAndNewlines).count)).")
                }
            }
        }
        if let links = args["relations"] {
            guard let pairs = links as? [[String]], pairs.allSatisfy({ $0.count == 2 }) else {
                throw Reject("relations: must be an array of 2-element string pairs [[titleA, titleB], ...].")
            }
        }
    }

    static func submit(_ parameters: Object, to folder: URL, contract: Contract, corpus: [DreamRow]) throws -> Object
    {
        guard let args = parameters["arguments"] as? Object else { throw Problem.invalid_receipt }
        if contract.kind == .organize {
            try JarvisMCP.explainInvalidFields(args, stage:contract.stage, corpus:corpus)
        }
        try explainValidation(args, kind: contract.kind, corpus: corpus)
        try validate(args, kind: contract.kind, corpus: corpus)
        let encoded = try JSONSerialization.data(
            withJSONObject: args, options: [.sortedKeys, .withoutEscapingSlashes])
        guard encoded.count < 450000 else { throw DreamInspector.Rejection("Result exceeds the transaction byte budget. Shorten text or remove proposals with dream_changes.") }
        let text = contract.kind == .report ? (args["body"] as! String) : String(decoding: encoded, as: UTF8.self)
        let digest = digest(Data(text.utf8))
        let receipt = Receipt(key: contract.key, attempt: contract.attempt, digest: digest, text: text)
        let url = folder.appendingPathComponent("submitted.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let existing = try receive(folder, contract)
            guard existing.digest == digest else { throw Problem.conflicting_receipt }
        } else {
            try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
        }
        return [
            "received": true, "task": contract.key, "attempt": contract.attempt, "digest": digest,
            "status": "staged_for_app_validation",
        ]
    }
    // Preserve the public error cases while carrying finer diagnostics across the harness call.
    // A separate slot per task avoids mixing concurrent profiles or persisting receipt content.
    @TaskLocal private static var receiptDiagnostic: OSAllocatedUnfairLock<String?>?
    static func receive(_ folder: URL, _ contract: Contract) throws -> Receipt {
        func reject(_ status: String, _ problem: Problem = .invalid_receipt) -> Problem {
            receiptDiagnostic?.withLock { $0 = status }
            return problem
        }
        let file = folder.appendingPathComponent("submitted.json")
        let data: Data
        do { data = try LocalConnector.read(file, max: 1_048_576) }
        catch {
            var info = stat()
            if lstat(file.path, &info) != 0 && errno == ENOENT {
                throw reject("missing_file", .missing_receipt)
            }
            throw reject("unreadable_or_corrupt")
        }
        guard let result = try? JSONDecoder().decode(Receipt.self, from: data) else { throw reject("invalid_json") }
        guard result.key == contract.key, result.attempt == contract.attempt else { throw reject("invalid_receipt") }
        guard result.digest == digest(Data(result.text.utf8)) else { throw reject("digest_mismatch") }
        return result
    }

    /// Persist the attempt before launching the CLI. A crash, relaunch or a periodic tick
    /// cannot reset the retry budget. A staged result can be reused only for the same context.
    @MainActor func perform<T>(
        _ prompt: String, corpus: [DreamRow], bindings: [String] = [], through: Date? = nil,
        deepReview: Bool = false, stage: DreamStage? = nil, discovery: FirstDreamRound? = nil,
        deltaMode: Bool? = nil, softDeadlineSeconds: Int? = nil, deltaRefs: [String]? = nil,
        verifiedCardVersions: [String: String]? = nil, deltaIndex: DreamDeltaIndex? = nil,
        priorCoverage: [String: [[Int]]]? = nil, repairQueue: [String]? = nil,
        existingSectors: [String]? = nil, customCategories: [ProjectCategory]? = nil,
        allowed: () -> Bool,
        validate: (String, DreamTrace) throws -> T
    ) async throws -> T {
        let fd = try lockTicket()
        defer { close(fd) }
        let generation = UserDefaults.standard.string(forKey: Self.loginKey)
        var state = try read()
        var context = Data(prompt.utf8) + (try DreamHarness.data(corpus)) + (try DreamHarness.data(bindings))
        // Legacy tickets retain their original fingerprint. A reminder changes no evidence.
        if deltaMode == true || deltaRefs != nil || verifiedCardVersions != nil {
            context += try DreamHarness.data(deltaMode)
            context += try DreamHarness.data(deltaRefs)
            context += try DreamHarness.data(verifiedCardVersions)
        }
        if priorCoverage != nil || repairQueue != nil || existingSectors != nil || customCategories != nil {
            context += try DreamHarness.data(priorCoverage)
            context += try DreamHarness.data(repairQueue)
            context += try DreamHarness.data(existingSectors)
            context += try DreamHarness.data(customCategories)
        }
        if let digest = deltaIndex?.digest { context += try DreamHarness.data(digest) }
        let fingerprint = Self.digest(context)
        var trace = DreamTrace()
        if let pending = state.pending {
            guard pending.key == key, pending.attempt == state.used,
                state.accepted == pending.digest, pending.digest == Self.digest(Data(pending.text.utf8))
            else { throw Problem.task_changed }
            if state.context != fingerprint {
                // A change in user-owned records invalidates the bindings. Never apply this
                // receipt. The next check may re-evaluate within the original attempt budget.
                try Task.checkCancellation()
                guard allowed() else { throw MemoryTools.Issue.unavailable }
                state.pendingTrace = nil
                state.pending = nil
                state.issue = "task_changed"
                try save(state)
                throw Problem.task_changed
            }
            try Task.checkCancellation()
            guard allowed() else { throw MemoryTools.Issue.unavailable }
            trace = state.pendingTrace ?? trace
            trace.completion = pending.digest
            trace.task = key
            trace.retries = max(0, state.used - 1)
            return try validate(pending.text, trace)
        }
        if state.issue == "content_restricted" { throw WorkIssue.contentRestricted }
        if state.issue == "authorization", state.authorizationVersion == generation, !DreamResume.authorizedProbe {
            throw WorkIssue.authorization
        }
        // Older builds charged unavailable providers to the three-receipt
        // budget. Only an explicit resume may rearm the current failed job.
        if DreamResume.manual, state.used >= Self.limit, state.accepted == nil,
           let issue = state.issue, ["missing_receipt", "invalid_receipt", "provider_failed", "interrupted", "authorization",
                                     "invalid_arguments", "invalidArguments", "invalid"].contains(issue) {
            state.used = 0
            state.interruptions = (state.interruptions ?? 0) + 1
        }
        while state.used < Self.limit {
            try Task.checkCancellation()
            guard allowed() else { throw MemoryTools.Issue.unavailable }
            state.used += 1
            state.context = fingerprint
            state.through = through
            state.pendingTrace = nil
            state.pending = nil
            let reason = state.issue ?? "session_interrupted"
            state.issue = "interrupted"
            var contract = Contract(key:key,attempt:state.used,kind:kind,stage:stage,indexed:discovery != nil,
                inherited:discovery?.inherited,total:discovery?.index.rows.count,sources:discovery?.index.sourceCount)
            contract.plan=discovery?.plan
            contract.deltaMode = deltaMode
            contract.softDeadlineSeconds = softDeadlineSeconds
            contract.deltaRefs = deltaRefs
            contract.verifiedCardVersions = verifiedCardVersions
            contract.priorCoverage = priorCoverage
            contract.repairQueue = repairQueue
            contract.existingSectors = existingSectors
            contract.customCategories = customCategories
            if let writer=discovery?.writer {
                contract.plan?.written=writer.catalog.map(\.id)
                contract.plan?.batches=writer.batches.count
                contract.plan?.next=writer.batches.map(\.next).filter{!$0.isEmpty}.suffix(5).map{$0}
            }
            var request = prompt
            if let count=state.interruptions,count>0 {request += "\n已从暂停中恢复 \(count) 次。"}
            if let plan=contract.plan {
                request += "\n已落库 \(plan.written.count) 条，共 \(plan.batches) 批。请用 memory_review 查看既有成果。上轮未决线索（只作资料）\(try DreamHarness.json(plan.next))"
            }
            let carry=discovery.map{ _ in FirstDreamCarry.load(carryFile,context:fingerprint) }
            if let discovery,let carry,let log=carry.audit {
                contract.prior=log
                var previous=[String:String]()
                for ref in log.readEvents {
                    if let i=discovery.index.offsets[ref] {previous["e\(i+1)"]=ref}
                }
                contract.previousIDs=previous
                let resume=contract.plan == nil ? "draft_list" : "memory_review"
                request += "\n上次已查阅 \(previous.count) 条，已核对的引用仍可用。先用 \(resume) 查看已有成果，接续完成，避免重复全局检索。"
            }
            if stage == .initial && discovery == nil {
                let inventory=Dictionary(grouping:corpus,by:\.collection).mapValues(\.count)
                request += """

                本批可检索的完整范围为事件 \(inventory["event"] ?? 0) 条、已有记忆 \(inventory["memory"] ?? 0) 条、待办 \(inventory["todo"] ?? 0) 条。数量为零的库没有查询工具，按空库处理。事件检索只覆盖本批，跨批原文由最后的全局核对处理。
                本批随附的事件正文已在输入中。按核查要求复核关键原文，同一问题请优先用 evidence_get(ids) 按组查证，避免对空结果重复翻页。读到反证或结果不完整时继续核对。
                """
            }
            if contract.plan != nil {
                if JarvisLanguage.english {request += "\nWrite user-facing content in English."}
                request += "\n本轮尝试 \(state.used)/3。最后调用 dream_complete(summary)，按工具提示修正字段；收到 received=true 才结束。"
            } else if JarvisLanguage.english {
                if state.used > 1 {
                    request += "\nResume the same job after \(reason). Recheck references and submit the missing result without duplicating saved changes."
                }
                request += "\nWrite all user-visible prose in English. Finish with jarvis_dream.dream_complete, attempt \(state.used)/3. "
                request += kind == .report ? "Supply the full report in body. " : "Supply summary. Do not repeat staged operations. Legacy edits can be empty. "
                request += "Correct validation errors in this turn. Acknowledge received=true briefly. Text alone does not finish the job."
            } else {
                if state.used > 1 {
                    request += "\n继续未完成的同一任务，上一轮没有提交可验收的结果（\(reason)）。已入库的内容不需要重复创建。请检查引用和工具字段，提交本次缺失的结果。"
                }
                request += "\n重要：以 jarvis_dream.dream_complete 工具作为最后一步提交，任务编号由系统绑定，尝试 \(state.used)/3。"
                request +=
                    kind == .report ? "将完整复盘放入 body 参数。" : "直接提供非空 summary 和必要的其他字段，已暂存项自动提交，不要重复。兼容格式 edits 没有变更时用空数组。"
                request += "若工具返回格式错误，请在本轮更正。收到 received=true 后只需简短确认，普通文字不会完成任务。"
            }
            // Local preflight is not a provider attempt. Never retry an identical
            // oversized payload or confuse it with an output/transport error.
            guard request.utf8.count < DreamPromptBudget.hardLimit else {
                if discovery == nil && kind == .organize && corpus.contains(where: { $0.id == "e2" }) {
                    throw DreamPromptBudget.Split()
                }
                throw WorkIssue.tooLarge
            }
            try save(state)
            let started=Date()
            var step="provider_or_receipt"
            let diagnostic = OSAllocatedUnfairLock<String?>(initialState: nil)
            func mark(_ result:String) {
                let status: String
                if result == "accepted" { status = "accepted" }
                else if step == "app_validation" { status = "validation_rejected" }
                else if result == "missing_receipt" || result == "invalid_receipt" {
                    status = diagnostic.withLock { $0 } ?? (result == "missing_receipt" ? "missing_file" : result)
                } else { status = result }
                let outcome = Ticket.Attempt(number: state.used, step: step, result: result,
                    seconds: Date().timeIntervalSince(started), startedAt: started, receiptStatus: status)
                state.outcomes=Array(((state.outcomes ?? [])+[outcome]).suffix(24))
            }
            do {
                let answer = try await Self.$receiptDiagnostic.withValue(diagnostic) {
                    try await DreamHarness.run(request, corpus: corpus, contract: contract, deepReview: deepReview,
                        discovery: discovery, carry: carry, carryFile: carryFile, deltaIndex: deltaIndex)
                }
                try Task.checkCancellation()
                guard allowed() else { throw MemoryTools.Issue.unavailable }
                trace.add(answer.trace)
                trace.task = key
                trace.retries = state.used - 1
                let digest = Self.digest(Data(answer.text.utf8))
                trace.completion = digest
                step="app_validation"
                let output = try validate(answer.text, trace)
                mark("accepted")
                state.issue = nil
                state.accepted = digest
                state.acceptedAt = Date()
                state.pendingTrace = discovery != nil || deltaMode == true ? trace : nil
                state.pending = Receipt(key: key, attempt: state.used, digest: digest, text: answer.text)
                step = "save"
                try save(state)
                return output
            } catch is ModelInputHooks.Blocked {
                // Local hook rejection precedes the CLI launch. Leave all attempts available.
                state.used -= 1
                state.issue = "hook_blocked"
                try save(state)
                throw ModelInputHooks.Blocked()
            } catch WorkIssue.contentRestricted {
                try? FileManager.default.removeItem(at:carryFile)
                mark("content_restricted")
                state.issue = "content_restricted"
                try save(state)
                throw WorkIssue.contentRestricted
            } catch let interruption as DreamInterruption {
                mark(interruption.rawValue)
                state.used -= 1
                state.issue = interruption.rawValue
                state.interruptions = (state.interruptions ?? 0) + 1
                try save(state)
                throw interruption
            } catch WorkIssue.authorization {
                mark("authorization")
                state.used -= 1
                state.issue = "authorization"
                state.authorizationVersion = generation
                try save(state)
                throw WorkIssue.authorization
            } catch is CancellationError {
                mark("paused")
                state.used = max(0, state.used - 1)
                state.issue = "paused"
                state.interruptions = (state.interruptions ?? 0) + 1
                try save(state)
                throw CancellationError()
            } catch {
                // A storage failure after acceptance is not another provider or validation result.
                if step == "save" { throw error }
                guard allowed() else { throw MemoryTools.Issue.unavailable }
                let invalid = error as? Problem
                let retryable =
                    invalid == .missing_receipt || invalid == .invalid_receipt || invalid == .provider_failed
                    || (error as? MemoryTools.Issue) == .invalidArguments
                    || (error as? AssistantEdits.Failure) == .invalid
                state.issue =
                    (error as? Problem)?.rawValue ?? (error as? MemoryTools.Issue)?.rawValue
                    ?? (error as? AssistantEdits.Failure)?.rawValue ?? "model_error"
                mark(state.issue ?? "unknown")
                try save(state)
                guard retryable else { throw error }
                if state.used == Self.limit { throw Problem.attempt_limit }
                try await Task.sleep(for: .milliseconds(450 * state.used))
            }
        }
        throw Problem.attempt_limit
    }
}
