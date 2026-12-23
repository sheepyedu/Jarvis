import Foundation

struct FirstDreamReviewPlan: Codable, Sendable {
    typealias Object = [String: Any]
    struct Pair: Codable, Sendable {
        let left: String
        let right: String
        let clue: String
    }
    var written: [String]
    var protected: Set<String>
    var candidates: [Pair]
    var batches: Int
    var next: [String]
    var review: Bool
    static let names = ["memory_save", "memory_review", "memory_decide"]
    static var decisionList: Object {
        let text: Object = ["type": "string", "minLength": 1]
        let pair: Object = [
            "type": "object",
            "properties": [
                "left": text, "right": text,
                "action": ["type": "string", "enum": ["merge", "separate", "uncertain"]] as Object,
                "reason": ["type": "string", "minLength": 1, "maxLength": 380] as Object, "body": text,
            ] as Object,
            "required": ["left", "right", "action", "reason"], "additionalProperties": false,
        ]
        return [
            "type": "array", "items": pair,
            "description":
                "merge keeps left and absorbs a new right. Include combined body. Otherwise choose separate or uncertain.",
        ]
    }
    static var decideTool: Object {
        [
            "name": "memory_decide",
            "annotations": [
                "readOnlyHint": false, "idempotentHint": true, "destructiveHint": false, "openWorldHint": false,
            ],
            "description":
                "Save review decisions for the current page. Correct only fix rows. The same pair can be revised. Merges are applied after dream_complete.",
            "inputSchema": [
                "type": "object", "properties": ["decisions": decisionList], "required": ["decisions"],
                "additionalProperties": false,
            ] as Object,
        ]
    }

    @MainActor static func make(_ writer: FirstBatchWriter, pass: DreamPass, review: Bool) -> Self {
        let valid = writer.unchanged
        let created = Set(writer.items.map { FirstBatchReceipt.key($0.id) })
        let protected = created.subtracting(valid).union(
            pass.records.compactMap { key, row in
                row.pinned || row.isFrozen || row.dreamManaged != true ? key : nil
            })
        let order = writer.items.compactMap { item -> String? in
            let id = FirstBatchReceipt.key(item.id)
            if review && (pass.records[id] == nil || pass.records[id]?.isFrozen == true) { return nil }
            return id
        }
        var pairs = [Pair]()
        if review {
            let rows = pass.records.filter { !$0.value.isFrozen }
            let titles = rows.mapValues { ([$0.title] + ($0.formerNames ?? [])).prefix(8).map(MemoryMatch.Key.init) }
            let refs = rows.mapValues { Set($0.evidenceIDs) }
            let bodies = rows.mapValues { TaskSync.actionKey(String($0.body.prefix(512))) }
            let byKey = rows.keys.sorted()
            for left in order {
                guard let a = rows[left] else { continue }
                for right in byKey where left != right && (!created.contains(right) || left < right) {
                    let b = rows[right]!
                    guard a.category == b.category, a.isPrivate == b.isPrivate else { continue }
                    let exact = bodies[left]!.count >= 20 && bodies[left] == bodies[right] && a.body == b.body
                    let alias = titles[left]!.contains { x in titles[right]!.contains { x.score($0) >= 75 } }
                    let shared = refs[left]!.intersection(refs[right]!).count
                    guard exact || alias || shared >= 2 else { continue }
                    pairs.append(
                        Pair(
                            left: left, right: right,
                            clue: exact ? "matching body" : alias ? "similar title or alias" : "shared evidence"))
                }
            }
        }
        return Self(
            written: order, protected: protected, candidates: pairs, batches: writer.batches.count,
            next: Array(writer.batches.map(\.next).filter { !$0.isEmpty }.suffix(5)), review: review)
    }

    static var saveTool: Object {
        let str: Object = ["type": "string", "minLength": 1]
        let row=JarvisMCP.action("memory_create")
        return [
            "name": "memory_save",
            "annotations": [
                "readOnlyHint": false, "idempotentHint": true, "destructiveHint": false, "openWorldHint": false,
            ],
            "description":
                "Write one batch of new memories now. Use event IDs you have read. Check each result; only retry rows marked fix. next is an optional short open question for the next batch.",
            "inputSchema": [
                "type": "object", "required": ["items"], "additionalProperties": false,
                "properties": [
                    "items": ["type": "array", "minItems": 1, "items": row] as Object, "next": str,
                ],
            ] as Object,
        ]
    }
    static var reviewTool: Object {
        [
            "name": "memory_review",
            "description":
                "Read the saved batches, current memory cards and possible duplicates. Continue with next_offset. To see only possible duplicates use view=pairs. IDs remain stable across both passes.",
            "annotations": ["readOnlyHint": true],
            "inputSchema": [
                "type": "object", "additionalProperties": false,
                "properties": [
                    "view": ["type": "string", "enum": ["cards", "pairs"]] as Object,
                    "offset": ["type": "integer", "minimum": 0] as Object,
                ],
            ] as Object,
        ]
    }

    func page(_ args: Object, corpus: [DreamRow], decisions: FirstDreamDecisions = .init()) throws -> Object {
        guard Set(args.keys).isSubset(of: ["view", "offset"]), args["offset"] == nil || args["offset"] is Int,
            args["view"] == nil || ["pairs", "cards"].contains(args["view"] as? String ?? "")
        else {
            throw DreamInspector.Rejection("Use view=cards or pairs and optional integer offset.")
        }
        let offset = args["offset"] as? Int ?? 0
        guard offset >= 0, offset <= 1_000_000 else { throw DreamInspector.Rejection("Use offset from next_offset.") }
        let byID = Dictionary(uniqueKeysWithValues: corpus.filter { $0.collection == "memory" }.map { ($0.id, $0) })
        func pair(_ p: Pair) -> Object {
            let left = written.contains(p.right) ? p.left : p.right
            let right = left == p.left ? p.right : p.left
            var item: Object = [
                "left": left, "right": right, "titles": [byID[left]?.label ?? "", byID[right]?.label ?? ""],
                "clue": p.clue,
            ]
            item["decision"] = decisions.rows[FirstDreamDecisions.key(left, right)]?["action"]
            if protected.contains(left) || protected.contains(right) || byID[left]?.source == "people"
                || byID[right]?.paired == true
            {
                item["keep_separate"] = true
            }
            return item
        }
        var response: Object = [
            "decided": decisions.rows.count, "batches": batches, "written": written.count,
            "pair_count": candidates.count, "next_questions": next,
        ]
        if args["view"] as? String == "pairs" {
            let slice = candidates.dropFirst(offset).prefix(24)
            response["pairs"] = slice.map(pair)
            if offset + slice.count < candidates.count { response["next_offset"] = offset + slice.count }
        } else {
            let cards = written.compactMap { byID[$0] }
            let result = try DreamHarness.search(
                cards, ["name": "memory_lookup", "arguments": ["offset": offset, "limit": 12]])
            let rows = result["items"] as? [Object] ?? []
            let ids = Set(rows.compactMap { $0["id"] as? String })
            response["items"] = rows
            response["next_offset"] = result["next_offset"]
            response["protected"] = Array(protected.intersection(ids))
            response["pairs"] = Array(candidates.lazy.filter { ids.contains($0.left) }.prefix(24)).map(pair)
        }
        return response
    }

    // Translate one decision per pair into the existing graph transaction format.
    func resolve(_ original: Object, inspected: Set<String>, corpus: [DreamRow], partial: Bool = false) throws
        -> Object
    {
        var result = original
        let ids = Set(corpus.filter { $0.collection == "memory" }.map(\.id))
        if !review { return original }
        guard let decisions = (result.removeValue(forKey: "decisions") ?? [] as [Object]) as? [Object] else {
            throw DreamInspector.Rejection("decisions must be an array of {left,right,action,reason,body?}.")
        }
        var verdicts = result["identityReview"] as? [Object] ?? []
        var merges = result["merges"] as? [Object] ?? []
        for (i, d) in decisions.enumerated() {
            guard let keep = d["left"] as? String, let other = d["right"] as? String, keep != other,
                ids.contains(keep), ids.contains(other),
                let reason = d["reason"] as? String, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                reason.count <= 380,
                let action = d["action"] as? String, ["merge", "separate", "uncertain"].contains(action)
            else {
                throw DreamInspector.Rejection(
                    "decisions[\(i)]: use valid left/right card IDs, action and a short reason.")
            }
            if action == "merge" {
                guard let body = d["body"] as? String, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    throw DreamInspector.Rejection(
                        "decisions[\(i)].body: supply the combined facts for the left card.")
                }
                if let index = merges.firstIndex(where: { $0["keep"] as? String == keep }) {
                    let members = merges[index]["from"] as? [String] ?? []
                    guard merges[index]["body"] as? String == body else {
                        throw DreamInspector.Rejection(
                            "Use the same complete combined body for all decisions keeping \(keep).")
                    }
                    merges[index]["from"] = Array(Set(members + [other])).sorted()
                } else {
                    merges.append(["keep": keep, "from": [other], "body": body, "reason": reason])
                }
            }
            verdicts.append([
                "left": keep, "right": other,
                "verdict": action == "merge" ? "same" : action == "uncertain" ? "conflict" : "separate",
                "reason": reason,
            ])
        }
        let missing = Set(written).subtracting(inspected).intersection(ids)
        if !partial, let index = written.firstIndex(where: missing.contains) {
            throw DreamInspector.Rejection(
                "Read \(missing.count) remaining cards. Use memory_review(offset=\(index)); if \(written[index]) is long, continue via memory_lookup(id,text_offset)."
            )
        }
        if !merges.isEmpty {
            let memory = Dictionary(
                uniqueKeysWithValues: corpus.filter { $0.collection == "memory" }.map { ($0.id, $0) })
            for group in merges {
                guard let keep = group["keep"] as? String, let card = memory[keep], card.source != "people",
                    let other = group["from"] as? [String],
                    other.allSatisfy({ memory[$0]?.source == card.source && memory[$0]?.paired != true })
                else {
                    throw DreamInspector.Rejection("Keep people, different categories and linked reminders separate.")
                }
            }
            do { _ = try DreamReduction.parse(["merges": merges], ids: ids) } catch {
                throw DreamInspector.Rejection(
                    "Use disjoint merges with one survivor per group and combined body up to 15000 characters.")
            }
        }
        for merge in merges {
            guard let keep = merge["keep"] as? String, let removed = merge["from"] as? [String] else {
                throw DreamInspector.Rejection("Check merge IDs.")
            }
            for id in removed {
                guard inspected.contains(keep), inspected.contains(id) else {
                    throw DreamInspector.Rejection("Read \(keep) and \(id) with memory_lookup before merging.")
                }
                guard written.contains(id), !protected.contains(id), !protected.contains(keep) else {
                    throw DreamInspector.Rejection(
                        "Keep existing or user-modified cards. Only a new, unchanged duplicate can be absorbed. Use uncertain if needed."
                    )
                }
            }
        }
        if !merges.isEmpty { result["merges"] = merges }
        if !verdicts.isEmpty { result["identityReview"] = verdicts }
        return result
    }
}

/// Decisions are tentative and editable until the host verifies the live graph.
/// The temporary file is scoped to one review fingerprint, including all revisions.
struct FirstDreamDecisions {
    typealias Object = [String: Any]
    var rows = [String: Object]()
    static func key(_ a: String, _ b: String) -> String { [a, b].sorted().joined(separator: "/") }
    var list: [Object] { rows.keys.sorted().compactMap { rows[$0] } }
    mutating func save(
        _ input: [Object], plan: FirstDreamReviewPlan, inspector: DreamInspector, corpus: [DreamRow], file: URL
    ) throws -> Object {
        guard !input.isEmpty else { throw DreamInspector.Rejection("Supply one or more decisions.") }
        var results = [Object]()
        var next = self
        for (i, entry) in input.enumerated() {
            do {
                guard let a = entry["left"] as? String, let b = entry["right"] as? String,
                    Set(entry.keys).isSubset(of: ["left", "right", "action", "reason", "body"])
                else {
                    throw DreamInspector.Rejection("Use left, right, action, reason and optional body.")
                }
                var trial = next
                trial.rows[Self.key(a, b)] = entry
                let resolved = try plan.resolve(
                    ["decisions": trial.list], inspected: inspector.inspected, corpus: corpus, partial: true)
                let encoded = try JSONSerialization.data(withJSONObject: resolved)
                guard encoded.count < 400_000 else {
                    throw DreamInspector.Rejection(
                        "Pending decisions near capacity. Finish the review or shorten long combined bodies.")
                }
                next = trial
                results.append(["index": i, "status": "staged"])
            } catch let error as DreamInspector.Rejection {
                results.append(["index": i, "status": "fix", "error": error.message])
            }
        }
        try JSONSerialization.data(withJSONObject: next.rows).write(to: file, options: .atomic)
        self = next
        return ["results": results, "decided": rows.count, "committed": false]
    }
}
