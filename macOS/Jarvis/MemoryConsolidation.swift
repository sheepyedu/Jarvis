import Foundation

/// Both MCP and Dreaming use the same graph rewrite. Callers bind records to saved
/// revisions. Nothing is published until the new graph is complete.
@MainActor enum MemoryConsolidation {
    typealias Failure = AssistantEdits.Failure
    static func remove(
        _ ids: Set<UUID>, keeping keep: UUID? = nil, body: String? = nil,
        rows: inout [MemoryRecord], automatic: Bool, now: Date, unrestricted: Bool = false
    ) throws {
        let selected = rows.filter { ids.contains($0.id) }
        guard !ids.isEmpty, selected.count == ids.count else { throw Failure.missing }
        func eligible(_ row: MemoryRecord) -> Bool {
            unrestricted || (!row.isFrozen && (automatic || !row.pinned))
        }
        guard selected.allSatisfy(eligible) else { throw Failure.protected }
        var merged: MemoryRecord?
        if let keep {
            guard !ids.contains(keep), var survivor = rows.first(where: { $0.id == keep }),
                let text = body?.trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty, text.unicodeScalars.count <= 32000,
                selected.allSatisfy({ $0.category == survivor.category })
            else { throw Failure.invalid }
            guard eligible(survivor) else { throw Failure.protected }
            let inputs = [survivor] + selected
            // In unrestricted Dreaming 2.0 mode, allow AI to merge duplicates across status,
            // deadline, privacy (upgrading to private if any input is private), domain or people.
            if !unrestricted {
                // Distinct contact bindings or closed/open obligations cannot be coalesced by a timer.
                guard Set(inputs.compactMap(\.contactKey)).count < 2,
                    Set(inputs.compactMap(\.photo)).count < 2,
                    Set(inputs.compactMap(\.taskDomain)).count < 2
                else { throw Failure.protected }
                if automatic {
                    guard Set(inputs.map(\.isPrivate)).count == 1,
                          Set(inputs.compactMap(\.memoryDomain)).count < 2 else { throw Failure.protected }
                    switch survivor.category {
                    case .people: throw Failure.protected
                    case .tasks:
                        let projectIDs = Set(rows.filter { $0.category == .projects }.map(\.id))
                        guard Set(inputs.flatMap(\.links)).intersection(projectIDs).count < 2,
                              Set(inputs.compactMap(\.taskDeadline)).count < 2,
                              inputs.allSatisfy({ ($0.state >= 4) == (survivor.state >= 4) })
                        else { throw Failure.protected }
                    case .projects:
                        guard inputs.allSatisfy({ ($0.state >= 3) == (survivor.state >= 3) })
                        else { throw Failure.protected }
                    default: break
                    }
                }
            }
            if survivor.category == .tasks {
                let reminders = inputs.compactMap(\.privateReminder)
                guard unrestricted || reminders.count < 2 else { throw Failure.protected }
                if var reminder = reminders.first {
                    reminder.id = survivor.id
                    reminder.text = survivor.title
                    survivor.privateReminder = reminder
                }
                survivor.deadline = inputs.compactMap(\.taskDeadline).first
            }
            survivor.pinned = inputs.contains(where:\.pinned)
            let aliases = Set(inputs.flatMap { ($0.formerNames ?? []) + [$0.title] }).subtracting([survivor.title])
            if !aliases.isEmpty { survivor.formerNames = aliases.sorted() }
            survivor.body = text
            survivor.isPrivate = inputs.contains(where: \.isPrivate)
            survivor.importance = inputs.compactMap(\.importance).max()
            survivor.taskDomain = inputs.compactMap(\.taskDomain).first
            survivor.contactKey = inputs.compactMap(\.contactKey).first
            survivor.photo = inputs.compactMap(\.photo).first
            survivor.lastActivity = inputs.map(\.activityDate).max()
            survivor.updated = now
            var notes = [String]()
            for row in inputs {
                for (key, value) in row.fields where survivor.fields[key]?.isEmpty != false {
                    survivor.fields[key] = value
                }
                for note in row.originNotes ?? [] where !notes.contains(note) { notes.append(note) }
                if !row.source.isEmpty && !row.source.hasPrefix("Dreaming · ") && !notes.contains(row.source) {
                    notes.append(row.source)
                }
            }
            let domains = Set(inputs.map { $0.memoryDomain ?? $0.taskDomain ?? "unknown" })
            survivor.memoryDomain = domains.count == 1 ? (survivor.memoryDomain ?? survivor.taskDomain) : "mixed"
            survivor.originNotes = notes.isEmpty ? nil : notes
            survivor.links = inputs.flatMap(\.links)
            survivor.retainCitations(recovery: inputs)
            let exposures = Set(inputs.flatMap { $0.exposedSources ?? [] })
            if !exposures.isEmpty { survivor.exposedSources = exposures.sorted() }
            survivor.dreamManaged = automatic ? true : nil
            merged = survivor
        } else if automatic && !unrestricted {
            guard selected.allSatisfy({ $0.canRetire(at: now) }) else { throw Failure.protected }
        }
        rows = rows.compactMap { old in
            if ids.contains(old.id) { return nil }
            var row = old.id == keep ? (merged ?? old) : old
            if let target=row.reminderArchivedInto, ids.contains(target) {
                row.reminderArchivedInto=row.isFrozen && keep != row.id ? keep:nil
            }
            var seen = Set<UUID>()
            row.links = row.links.compactMap { id -> UUID? in
                guard let target = ids.contains(id) ? keep : id,
                    target != row.id, seen.insert(target).inserted
                else { return nil }
                return target
            }
            return row
        }
    }
}

extension MemoryRecord {
    /// Age makes deletion eligible, never sufficient. Dreaming must also cite a concrete
    /// reason for obsolescence. Dormancy by itself is only a presentation state.
    func canRetire(at now: Date) -> Bool {
        guard !isFrozen, importance != 2,
            let cutoff = Calendar.current.date(byAdding: .day, value: -45, to: now),
            activityDate < cutoff
        else { return false }
        switch category {
        case .people: return false
        case .projects: return state >= 3
        case .tasks: return state >= 4
        case .knowledge: return state != 3 && state != 5
        case .life: return state != 1
        }
    }
}

extension AssistantEdits {
    static func combine(
        _ name: String, _ args: Object, _ id: UUID, _ expected: String, _ store: MemoryStore, automatic: Bool
    ) throws -> Object {
        guard !store.error, store.matchesSavedLibrary() else { throw Failure.stale }
        var rows = store.allRecords
        guard let target = rows.first(where: { $0.id == id }) else { throw Failure.missing }
        guard revision(target) == expected else { throw Failure.stale }
        var source = id
        let merge = name == "memory_merge"
        if merge {
            guard let key = args["sourceID"] as? String, let uuid = UUID(uuidString: key), uuid != id,
                let other = rows.first(where: { $0.id == uuid })
            else { throw Failure.invalid }
            guard revision(other) == args["sourceRevision"] as? String else { throw Failure.stale }
            source = uuid
        }
        try MemoryConsolidation.remove(
            [source], keeping: merge ? id : nil, body: args["body"] as? String,
            rows: &rows, automatic: automatic, now: Date())
        guard store.commitConsolidation(rows) else { throw Failure.storage }
        var receipt: Object = ["ok": true, "changed": true, "id": id.uuidString, "removed": source.uuidString]
        if let saved = rows.first(where: { $0.id == id }) { receipt["revision"] = revision(saved) }
        return receipt
    }
}

/// Compact identifiers are bound to specific records for each model call. No raw UUIDs
/// or references to other profiles may be supplied by material in the prompt.
struct DreamReduction {
    typealias Object = [String: Any]
    let reason: String
    let keep: String?
    let remove: [String]
    let body: String?
    static func parse(_ response: Object, ids: Set<String>) throws -> [Self] {
        let invalid = DreamCompletion.Problem.invalid_receipt
        var result: [Self] = []
        var consumed = Set<String>()
        for key in ["merges", "deletions"] where response[key] != nil {
            guard let groups = response[key] as? [Object] else { throw invalid }
            for group in groups {
                guard let reason = group["reason"] as? String,
                    !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 500
                else { throw invalid }
                let entry: Self
                if key == "merges" {
                    guard let keep = group["keep"] as? String, let from = group["from"] as? [String],
                        let body = group["body"] as? String, !from.isEmpty, body.unicodeScalars.count <= 15000,
                        !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        Set(group.keys) == ["keep", "from", "body", "reason"]
                    else { throw invalid }
                    entry = Self(reason: reason, keep: keep, remove: from, body: body)
                } else {
                    guard let id = group["id"] as? String, Set(group.keys) == ["id", "reason"] else { throw invalid }
                    entry = Self(reason: reason, keep: nil, remove: [id], body: nil)
                }
                for id in entry.remove + [entry.keep].compactMap({ $0 }) {
                    guard ids.contains(id), consumed.insert(id).inserted else { throw invalid }
                }
                result.append(entry)
            }
        }
        return result
    }
}

extension DreamPass {
    var curating: Bool { stage != .review }
    func reduce(_ response: Object, expected: [UUID: String], entry: inout DreamEntry) throws {
        let groups = try DreamReduction.parse(response, ids: Set(records.keys))
        let daily = stage == .daily && curating
        guard !groups.isEmpty || daily else { return }
        guard curating else { throw DreamCompletion.Problem.invalid_receipt }
        guard library.matchesSavedLibrary() else { throw AssistantEdits.Failure.stale }
        var rows = library.allRecords
        let snapshot = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, AssistantEdits.revision($0)) })
        for group in groups {
            let source = Set(group.remove.compactMap { records[$0]?.id })
            let survivor = group.keep.flatMap { records[$0]?.id }
            let touched = source.union([survivor].compactMap { $0 })
            let unsafe = (entry.identityReviews ?? []).contains { pair in
                switch pair.verdict {
                case "conflict": return touched.contains(pair.left) || touched.contains(pair.right)
                case "separate": return touched.contains(pair.left) && touched.contains(pair.right)
                default: return false
                }
            }
            let paired = Set((app.desk.taskPairs ?? []).map(\.task))
            let requiresReview = survivor != nil && records.values.contains {
                touched.contains($0.id) && ($0.category == .tasks || $0.category == .projects)
            }
            let verified = source.allSatisfy { member in
                (entry.identityReviews ?? []).contains { pair in
                    pair.verdict == "same" && ((member == pair.left && survivor == pair.right) ||
                        (member == pair.right && survivor == pair.left))
                }
            }
            let dependencies = survivor == nil && rows.contains {
                !source.contains($0.id) && !source.isDisjoint(with:$0.links) &&
                (($0.category == .tasks && $0.state < 4) || ($0.category == .projects && $0.state < 3))
            }
            let stale = !touched.allSatisfy {snapshot[$0] != nil && snapshot[$0] == expected[$0]}
            func blocked(_ code:String,_ entry:inout DreamEntry) {
                var blocks = entry.reductionBlocks ?? [:]
                for item in source {blocks[item.uuidString]=code}
                entry.reductionBlocks=blocks
                entry.preserved += source.count
            }
            let unrestricted = deltaIndex != nil && discovery?.plan == nil
            if let plan=discovery?.plan {
                // Recheck at the transaction boundary, even for a recovered receipt.
                guard plan.review, survivor != nil, verified,
                      group.remove.allSatisfy(plan.written.contains),
                      !records.contains(where:{ key,row in
                          touched.contains(row.id) && (plan.protected.contains(key) || row.pinned || row.dreamManaged != true)
                      }) else {blocked("protected_initial_record",&entry);continue}
            }
            if !unrestricted {
                if unsafe { blocked("conflicting_identity",&entry);continue }
                if requiresReview && !verified {blocked("missing_identity_review",&entry);continue}
                if !source.isDisjoint(with:paired) {blocked("linked_todo_keep_paired_task",&entry);continue}
                if dependencies {blocked("active_dependents",&entry);continue}
            }
            if stale {blocked("revision_changed",&entry);continue}
            do {
                if !unrestricted {
                    // Protect the original state as well as the post-patch state. A single
                    // model answer must not close or downgrade a task and then purge it.
                    var before = records.values.filter { touched.contains($0.id) }
                    try MemoryConsolidation.remove(
                        source, keeping: survivor, body: group.body,
                        rows: &before, automatic: true, now: end)
                }
                try MemoryConsolidation.remove(
                    source, keeping: survivor, body: group.body,
                    rows: &rows, automatic: true, now: end, unrestricted: unrestricted)
                if unrestricted, var pairs = app.desk.taskPairs, !source.isDisjoint(with: Set(pairs.map(\.task))) {
                    if let survivor {
                        var seenTodos = Set<UUID>()
                        pairs = pairs.compactMap { pair in
                            var updated = pair
                            if source.contains(updated.task) { updated.task = survivor }
                            guard seenTodos.insert(updated.todo).inserted else { return nil }
                            return updated
                        }
                        app.desk.taskPairs = pairs
                    } else {
                        app.desk.detachTasks(source)
                    }
                }
                let removed = source.map(\.uuidString).sorted()
                var reasons = entry.reductionReasons ?? [:]
                for id in removed { reasons[id] = group.reason }
                entry.reductionReasons = reasons
                if let survivor {
                    entry.mergedIDs = (entry.mergedIDs ?? []) + removed
                    for id in removed {
                        if entry.mergedInto == nil {entry.mergedInto=[:]}
                        entry.mergedInto?[id]=survivor.uuidString
                    }
                    entry.updated.append(survivor.uuidString)
                } else {
                    entry.deletedIDs = (entry.deletedIDs ?? []) + removed
                }
                entry.updated.removeAll { removed.contains($0) }
            } catch AssistantEdits.Failure.protected {
                blocked("check_domain_status_archive_or_deadline",&entry)
            } catch AssistantEdits.Failure.invalid {
                blocked("invalid_reduction",&entry)
            }
        }
        if daily {
            let paired = Set((app.desk.taskPairs ?? []).map(\.task))
            let conflicts = Set((entry.identityReviews ?? []).filter { $0.verdict == "conflict" }.flatMap { [$0.left,$0.right] })
            for i in rows.indices {
                let task = rows[i]
                guard task.category == .tasks, task.state >= 4, task.canRetire(at:end),
                      task.updated < start, task.privateReminder?.proposedCompletion == nil,
                      !paired.contains(task.id), !conflicts.contains(task.id),
                      expected[task.id] == AssistantEdits.revision(task) else {continue}
                rows[i].frozenAt = end
                entry.frozen += 1
                var reasons = entry.reductionReasons ?? [:]
                reasons[task.id.uuidString] = app.english ? "Completed task inactive for 45 days" : "已完成且超过 45 天无新进展"
                entry.reductionReasons = reasons
            }
        }
        if rows != library.allRecords {
            guard library.commitConsolidation(rows) else { throw AssistantEdits.Failure.storage }
        }
    }
}


/// Only the subgraph changed by consolidation, after all independent edits and task sync.
/// Never overwrite a user edit made after that transaction.
struct DreamGraphBackup: Codable {
    let original: [MemoryRecord]
    let expected: [String:String]
    // Only reminders/pairs changed by reduction itself. In particular a
    // reminder that became private before reduction never enters this list.
    private struct ReminderChange: Codable {
        let id: UUID
        let original: JournalTodo?
        let pair: TaskPair?
        let expected: String?
        let expectedPair: TaskPair?
    }
    private let reminders: [ReminderChange]?

    init(before:[MemoryRecord],after:[MemoryRecord], beforeDesk: PersonalDesk? = nil, afterDesk: PersonalDesk? = nil) {
        let now=Dictionary(uniqueKeysWithValues:after.map { ($0.id,$0) })
        let prior=Dictionary(uniqueKeysWithValues:before.map { ($0.id,$0) })
        original=before.filter { now[$0.id] != $0 }
        // Includes mirrors generated solely by a graph rewrite.
        expected=Dictionary(uniqueKeysWithValues:after.compactMap { row -> (String,String)? in
            guard prior[row.id] != row else { return nil }
            return (row.id.uuidString,AssistantEdits.revision(row))
        })
        guard let beforeDesk, let afterDesk,
              beforeDesk.todos != afterDesk.todos || beforeDesk.taskPairs != afterDesk.taskPairs
        else { reminders = nil; return }
        let old = Dictionary(uniqueKeysWithValues: beforeDesk.todos.map { ($0.id, $0) })
        let new = Dictionary(uniqueKeysWithValues: afterDesk.todos.map { ($0.id, $0) })
        let pairs = Dictionary((beforeDesk.taskPairs ?? []).map { ($0.todo, $0) }, uniquingKeysWith: { a, _ in a })
        let current = Dictionary((afterDesk.taskPairs ?? []).map { ($0.todo, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(old.keys).union(new.keys).union(pairs.keys).union(current.keys)
        reminders = ids.compactMap { id in
            guard old[id] != new[id] || pairs[id] != current[id] else { return nil }
            return ReminderChange(id: id, original: old[id], pair: pairs[id],
                                  expected: new[id].map(AssistantEdits.revision), expectedPair: current[id])
        }
    }

    private func restoreReminders(in desk: inout PersonalDesk) throws {
        guard let reminders, !reminders.isEmpty else { return }
        let todos = Dictionary(grouping: desk.todos, by: \.id)
        let pairs = Dictionary(grouping: desk.taskPairs ?? [], by: \.todo)
        for change in reminders {
            guard (todos[change.id]?.count ?? 0) <= 1, (pairs[change.id]?.count ?? 0) <= 1,
                  todos[change.id]?.first.map(AssistantEdits.revision) == change.expected,
                  pairs[change.id]?.first == change.expectedPair else { throw AssistantEdits.Failure.stale }
        }
        let affected = Set(reminders.map(\.id))
        desk.todos.removeAll { affected.contains($0.id) }
        desk.todos += reminders.compactMap(\.original)
        desk.taskPairs = (desk.taskPairs ?? []).filter { !affected.contains($0.todo) } + reminders.compactMap(\.pair)
    }

    @MainActor static func restore(_ key:UUID,app:JarvisStore,library:MemoryStore) throws {
        try DreamTransaction.commit(app:app,library:library) { desk,store in
            var history=try DreamHistory.read(desk.home)
            guard let idx=history.entries.firstIndex(where: { $0.id == key }),
                  let backup=history.entries[idx].graphBackup,
                  history.entries[idx].restoredAt==nil else { throw AssistantEdits.Failure.stale }
            var rows=store.allRecords
            let revisions=Dictionary(uniqueKeysWithValues:rows.map { ($0.id.uuidString,AssistantEdits.revision($0)) })
            let prior = Set(backup.original.map(\.id))
            let restoring = prior.union(backup.expected.keys.compactMap(UUID.init(uuidString:)))
            let known = Set(rows.map(\.id)).subtracting(restoring).union(prior)
            guard restoring.allSatisfy({ revisions[$0.uuidString] == backup.expected[$0.uuidString] }),
                  !rows.contains(where: { !restoring.contains($0.id) && !Set($0.links).isSubset(of: known) })
            else { throw AssistantEdits.Failure.stale }
            for row in backup.original {
                guard Set(row.links).isSubset(of:known),
                      !rows.contains(where: { !restoring.contains($0.id) && $0.category==row.category &&
                            $0.title.localizedCaseInsensitiveCompare(row.title) == .orderedSame })
                else { throw AssistantEdits.Failure.stale }
            }
            var view = desk.desk
            try backup.restoreReminders(in: &view)
            rows.removeAll { restoring.contains($0.id) }
            rows.append(contentsOf:backup.original)
            guard store.commitConsolidation(rows) else { throw AssistantEdits.Failure.storage }
            if view != desk.desk { desk.desk = view }
            history.entries[idx].restoredAt=Date()
            history.entries[idx].graphBackup=nil
            try history.save(desk.home)
        }
    }
}
