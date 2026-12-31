import Foundation

/// Keep project notes, links and progress on the task. Only the shared fields are shared.
struct TaskPair: Codable, Equatable {
    var task: UUID
    var todo: UUID
    // A native reminder survives changes in task eligibility. It may be bound
    // to an independent task, so this alone never authorizes deleting the task.
    var fromTodo: Bool
    var createdTask: Bool?
    var titleHash: String
    var important: Bool
    var due: Date?
    var done: Bool
    var muted: Bool?
    init(_ row: MemoryRecord, todo: UUID, fromTodo: Bool, createdTask: Bool = false, muted: Bool = false) {
        task = row.id
        self.todo = todo
        self.fromTodo = fromTodo
        self.createdTask = fromTodo ? createdTask : nil
        self.muted = muted ? true : nil
        titleHash = TodoDiscovery.hash(row.title)
        important = row.importance == 2
        due = row.taskDeadline
        done = row.state >= 4
    }

    func ownsMirror(_ row: MemoryRecord) -> Bool {
        // Older pairs carried no provenance. Keep ambiguous matches, including
        // mirrors with a different ID, rather than deleting an independent task.
        fromTodo && (createdTask ?? (task == todo && row.isTodoSource))
    }
}

extension PersonalDesk {
    /// Detach by identity. A task owns generated reminders, but a native
    /// reminder must outlive its card without immediately creating it again.
    mutating func detachTasks(_ ids: Set<UUID>) {
        let pairs = (taskPairs ?? []).filter { ids.contains($0.task) }
        let native = Set(pairs.filter(\.fromTodo).map(\.todo))
        let generated = Set(pairs.filter { !$0.fromTodo }.map(\.todo))
        for i in todos.indices where native.contains(todos[i].id) { todos[i].suppressMemoryMirror = true }
        todos.removeAll { generated.contains($0.id) }
        removePlanReferences(to: generated)
        taskPairs?.removeAll { ids.contains($0.task) }
    }
}

extension MemoryRecord {
    var isOpenTask: Bool { category == .tasks && !isFrozen && state < 4 }

    var taskDeadline: Date? {
        guard category == .tasks else { return nil }
        if let deadline { return deadline }
        guard let text = topicField(3) else { return nil }
        return TaskOrder.parse(text)
    }
    mutating func setDeadline(_ date: Date?) {
        if let text = topicField(3), TaskOrder.parse(text) != nil { fields["3"] = nil }
        deadline = date
    }
}

enum TaskOrder {
    static func parse(_ text: String) -> Date? {
        if let value = try? Date(text, strategy: .iso8601) { return value }
        let raw = text.replacingOccurrences(of: "/", with: "-")
        guard raw.range(of: #"^\d{4}-\d{1,2}-\d{1,2}( \d{1,2}:\d{2})?$"#, options: .regularExpression) != nil else {
            return nil
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.isLenient = false
        let timed = raw.contains(":")
        f.dateFormat = timed ? "yyyy-M-d H:mm" : "yyyy-M-d"
        guard let value = f.date(from: raw) else { return nil }
        return timed ? value : Calendar.current.date(byAdding: .day, value: 1, to: value)?.addingTimeInterval(-1)
    }
    static func before(_ lhs: JournalTodo, _ rhs: JournalTodo) -> Bool {
        if lhs.priority != rhs.priority { return lhs.priority }
        if lhs.due != rhs.due { return (lhs.due ?? .distantFuture) < (rhs.due ?? .distantFuture) }
        if lhs.created != rhs.created { return lhs.created > rhs.created }
        return lhs.id.uuidString < rhs.id.uuidString
    }
    static func before(_ lhs: MemoryRecord, _ rhs: MemoryRecord) -> Bool {
        if lhs.topicRank != rhs.topicRank { return lhs.topicRank.rawValue > rhs.topicRank.rawValue }
        if lhs.taskDeadline != rhs.taskDeadline {
            return (lhs.taskDeadline ?? .distantFuture) < (rhs.taskDeadline ?? .distantFuture)
        }
        if lhs.updated != rhs.updated { return lhs.updated > rhs.updated }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

struct TodoPlan: Codable,Equatable,Sendable {
    let action:String
    let importance:Int
    let progress:Int
    var sameAs:UUID?
}

extension PersonalDesk {
    mutating func removePlanReferences(to ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for i in todos.indices {
            if let target = todos[i].plan?.sameAs, ids.contains(target) {
                todos[i].plan?.sameAs = nil
            }
        }
    }
}

enum TaskSync {
    static func actionKey(_ value:String) -> String {
        let words = value.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator:\.isWhitespace).joined(separator:" ")
        return words.trimmingCharacters(in:CharacterSet(charactersIn:"。.!！ "))
    }
    static func compatible(_ a:JournalTodo,_ b:JournalTodo) -> Bool {
        a.privateTaskID == nil && b.privateTaskID == nil && a.finished == nil && b.finished == nil
            && (a.due == nil || b.due == nil || a.due == b.due)
    }
    /// A group preserves every original ID and its project, notes and proof links.
    /// Only the user-facing action and completion are shared. Never join by substring.
    static func unify(_ rows:inout [MemoryRecord],_ desk:inout PersonalDesk, previous:[UUID:Bool], at now:Date) -> Bool {
        let current = desk.todos
        var changed = false
        let indices = Dictionary(uniqueKeysWithValues:current.indices.map { (current[$0].id,$0) })
        let taskIndex = Dictionary(uniqueKeysWithValues:rows.indices.map { (rows[$0].id,$0) })
        let linked = Dictionary((desk.taskPairs ?? []).filter { $0.muted != true }.map { ($0.todo,$0.task) },uniquingKeysWith:{ a,_ in a })
        let projects = TopicIndex(rows.filter { $0.category == .projects || $0.category == .tasks })
        func project(_ index:Int) -> Set<UUID> {
            guard let task = linked[current[index].id],let ri = taskIndex[task] else { return [] }
            return Set(projects[rows[ri]].filter { $0.category == .projects }.map(\.id))
        }
        // Completing a group updates every linked memory. Keep incompatible
        // access scopes separate even when titles and dates coincide.
        func scope(_ index: Int) -> String? {
            guard let task = linked[current[index].id], let ri = taskIndex[task] else { return nil }
            return rows[ri].memoryDomain
        }
        func canGroup(_ members: [Int]) -> Bool {
            members.count > 1 && Set(members.compactMap { current[$0].due }).count < 2
                && Set(members.compactMap(scope)).count < 2 && Set(members.flatMap(project)).count < 2
        }
        let existingGroups = Set(current.compactMap(\.actionGroup))
        func join(_ set:[Int]) {
            guard canGroup(set) else { return }
            let groups = Set(set.compactMap { desk.todos[$0].actionGroup })
            guard groups.count < 2 else { return }
            // An exited member's ID can still name its former group.
            let key = groups.first ?? set.map { current[$0].id }.filter { !existingGroups.contains($0) }
                .min(by: { $0.uuidString < $1.uuidString }) ?? UUID()
            for i in set where desk.todos[i].actionGroup != key {
                desk.todos[i].actionGroup = key
                changed = true
            }
        }
        let open = current.indices.filter { current[$0].finished == nil && current[$0].privateTaskID == nil }
        let matches = Dictionary(grouping:open,by:{actionKey(current[$0].text)})
        for (key,items) in matches where !key.isEmpty && items.count > 1 {
            // Independent manual reminders may intentionally share a title.
            if items.contains(where:{ current[$0].dreamManaged == true || current[$0].insight != nil ||
                linked[current[$0].id].flatMap { taskIndex[$0] }.map { !rows[$0].isTodoSource } == true }) {
                join(items)
            }
        }
        for i in open {
            guard let id = current[i].plan?.sameAs, let j = indices[id],i != j,compatible(current[i],current[j]) else { continue }
            let ids = Set([desk.todos[i].actionGroup,desk.todos[j].actionGroup].compactMap{$0})
            join(open.filter { $0 == i || $0 == j || desk.todos[$0].actionGroup.map(ids.contains) == true })
        }
        let grouped = Dictionary(grouping:desk.todos.indices.compactMap { i in desk.todos[i].actionGroup.map { ($0,i) } }, by:{$0.0})
        for entries in grouped.values {
            let members = entries.map(\.1)
            if !canGroup(members) {
                for index in members {desk.todos[index].actionGroup = nil}
                changed = true
                continue
            }
            let updates = members.filter { i in
                let t = desk.todos[i]
                return previous[t.id].map { $0 != (t.finished != nil) } ?? false
            }
            guard let leader = updates.first, Set(updates.map { desk.todos[$0].finished != nil }).count == 1 else { continue }
            let finished = desk.todos[leader].finished
            for i in members where (desk.todos[i].finished != nil) != (finished != nil) {
                desk.todos[i].resolveProposal(completed:false)
                desk.todos[i].finished = finished
                desk.todos[i].dreamManaged = nil
                desk.todos[i].dreamFinished = nil
                changed = true
                let id = desk.todos[i].id
                guard let mid = linked[id], let ri = taskIndex[mid], !rows[ri].isPrivate,!rows[ri].isFrozen else { continue }
                rows[ri].state = finished == nil ? 1 : 4
                rows[ri].dreamManaged = nil
                rows[ri].updated = now
                if let p = desk.taskPairs?.firstIndex(where:{ $0.task == mid }) { desk.taskPairs?[p].done = finished != nil }
            }
        }
        return changed
    }
    static func taskRows(_ rows:[MemoryRecord],desk:PersonalDesk,highlight:UUID?) -> [MemoryRecord] {
        let groupForTodo = Dictionary(desk.todos.compactMap { item in item.actionGroup.map{ (item.id,$0) } },uniquingKeysWith:{a,_ in a})
        guard !groupForTodo.isEmpty else {return rows}
        let grouped = Dictionary((desk.taskPairs ?? []).compactMap { pair in
            pair.muted == true ? nil : groupForTodo[pair.todo].map{(pair.task,$0)}
        },uniquingKeysWith:{a,_ in a})
        var shown = Set<UUID>()
        if let highlight, rows.contains(where:{$0.id==highlight}), let key = grouped[highlight] {shown.insert(key)}
        return rows.filter { row in
            guard let group = grouped[row.id], !row.isPrivate, row.id != highlight else {return true}
            return shown.insert(group).inserted
        }
    }
    static func actionRows(_ items:[JournalTodo]) -> [JournalTodo] {
        enum Key: Hashable { case group(UUID), todo(UUID) }
        let grouped = Dictionary(grouping: items) { $0.actionGroup.map(Key.group) ?? .todo($0.id) }
        return grouped.values.compactMap { values in
            guard var first = values.sorted(by:{ left,right in
                if (left.proposedCompletion != nil) != (right.proposedCompletion != nil) {return left.proposedCompletion != nil}
                if (left.plan != nil) != (right.plan != nil) {return left.plan != nil}
                if left.text.count != right.text.count { return left.text.count > right.text.count }
                return left.id.uuidString < right.id.uuidString
            }).first else {return nil}
            if values.count > 1 {
                var ids = Set<String>()
                first.proofs = values.flatMap { $0.proofs ?? [] }.filter { ids.insert($0.id).inserted }
                first.priority = values.contains(where:\.priority)
                first.due = values.compactMap(\.due).min()
            }
            return first
        }
    }

    static func qualifies(_ task: MemoryRecord, at now: Date) -> Bool {
        guard task.category == .tasks, !task.isFrozen, task.state < 4 else { return false }
        if task.importance == 2 { return true }
        guard let due = task.taskDeadline else { return false }
        return due < now || Calendar.current.isDate(due, inSameDayAs: now)
    }
    static func project(_ row: MemoryRecord, as id: UUID) -> JournalTodo {
        JournalTodo(
            id: id, text: row.title, due: row.taskDeadline, priority: row.importance == 2, created: row.updated,
            finished: row.state >= 4 ? row.updated : nil,
            proofs: [
                TodoProof(
                    id: TodoDiscovery.hash(row.id.uuidString), appID: "jarvis", date: row.updated, summary: "Task",
                    excerpt: "", mine: nil)
            ])
    }
    static func mirror(_ todo: JournalTodo, id: UUID) -> MemoryRecord {
        var row = MemoryRecord(
            id: id, title: todo.text, body: "", category: .tasks, updated: todo.created, source: MemoryRecord.todoSource,
            state: todo.finished == nil ? 1 : 4)
        row.importance = todo.priority ? 2 : 1
        row.deadline = todo.due
        row.dreamManaged = todo.dreamManaged
        let refs = (todo.proofs ?? []).filter { $0.appID == MaterialDream.source }.map(\.id)
        if !refs.isEmpty { row.exposedSources = refs }
        return row
    }
    // Private tasks are projected only for the local UI. No copy in the shareable desk.
    static func visible(_ rows: [MemoryRecord], _ desk: PersonalDesk, at now: Date, finished: Bool) -> [JournalTodo] {
        let byID = Dictionary(uniqueKeysWithValues: rows.filter { $0.category == .tasks }.map { ($0.id, $0) })
        var linked = [UUID: MemoryRecord]()
        for pair in desk.taskPairs ?? [] { linked[pair.todo] = byID[pair.task] }
        var result = desk.todos.filter { ($0.finished != nil) == finished }
        let ids = Set(desk.todos.map(\.id))
        for row in rows where row.category == .tasks && row.isPrivate && !row.isFrozen && !ids.contains(row.id)
            && (row.state >= 4) == finished && (row.privateReminder != nil || qualifies(row,at:now)) {
            var value = row.privateReminder ?? project(row,as:row.id)
            value.id = row.id
            value.privateTaskID = row.id
            value.text = row.title
            value.priority = row.importance == 2
            value.due = row.taskDeadline
            value.finished = finished ? (value.finished ?? row.updated) : nil
            result.append(value)
            linked[row.id] = row
        }
        // Match all ranks and the latest edit time, including low-priority and unclassified tasks.
        return actionRows(result).sorted { a, b in
            if finished && a.finished != b.finished {return (a.finished ?? .distantPast) > (b.finished ?? .distantPast)}
            if (a.proposedCompletion != nil) != (b.proposedCompletion != nil) { return a.proposedCompletion != nil }
            let lhs = linked[a.id]
            let rhs = linked[b.id]
            let left = a.priority ? 2 : a.plan?.importance ?? lhs?.topicRank.rawValue ?? 1
            let right = b.priority ? 2 : b.plan?.importance ?? rhs?.topicRank.rawValue ?? 1
            if left != right { return left > right }
            if (a.plan?.progress ?? 0) != (b.plan?.progress ?? 0) { return (a.plan?.progress ?? 0) > (b.plan?.progress ?? 0) }
            if a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
            let aDate = lhs?.updated ?? a.created
            let bDate = rhs?.updated ?? b.created
            if aDate != bDate { return aDate > bDate }
            return (lhs?.id ?? a.id).uuidString < (rhs?.id ?? b.id).uuidString
        }
    }
    // Old versions could recreate a merged private task as a fresh public
    // mirror. Use its immutable UUID and the original, backed-up revision.
    // Don't infer a survivor from wording or copy the old content into a new task.
    static func recoverMirrorPrivacy(_ rows:inout [MemoryRecord],desk:PersonalDesk,history:DreamHistory) -> Int {
        let eligible = Set((desk.taskPairs ?? []).filter { $0.fromTodo && $0.task == $0.todo }.map(\.task))
        guard !eligible.isEmpty else {return 0}
        var originals = [UUID:MemoryRecord]()
        for entry in history.entries.reversed() where entry.restoredAt == nil {
            guard let backup = entry.graphBackup,let merged = entry.mergedIDs else {continue}
            let removed = Set(merged)
            for prior in backup.original where prior.category == .tasks && prior.isPrivate &&
                eligible.contains(prior.id) && removed.contains(prior.id.uuidString) && backup.expected[prior.id.uuidString] == nil {
                if originals[prior.id] == nil {originals[prior.id] = prior}
            }
        }
        var count = 0
        for i in rows.indices {
            let row = rows[i]
            guard row.category == .tasks, row.isTodoSource, !row.isPrivate,
                  !row.isFrozen,let prior = originals[row.id], actionKey(prior.title) == actionKey(row.title),
                  row.body.isEmpty, row.fields.isEmpty, row.links.isEmpty,
                  desk.todos.contains(where: { $0.id == row.id && actionKey($0.text) == actionKey(row.title) }) else {continue}
            rows[i].isPrivate = true
            count += 1
        }
        return count
    }
    /// Recover the original one-to-one identity when an older sync dropped a
    /// private binding and subsequently manufactured a second, public mirror.
    /// A similar title alone is never sufficient. Never materialize a private
    /// reminder in PersonalDesk, even transiently.
    static func repairPrivateBindings(_ rows:inout [MemoryRecord],_ desk:inout PersonalDesk,at now:Date) -> Bool {
        let index = Dictionary(uniqueKeysWithValues:rows.indices.map { (rows[$0].id,$0) })
        let pairs = Dictionary((desk.taskPairs ?? []).map { ($0.todo,$0) },uniquingKeysWith:{ a,_ in a })
        var repaired = Set<UUID>()
        for item in desk.todos {
            let pair = pairs[item.id]
            let primary:Int? = index[item.id].flatMap { i in
                guard rows[i].category == .tasks, rows[i].isPrivate else {return nil}
                if rows[i].isTodoSource {return i}
                guard let pair,pair.fromTodo, let sibling = index[pair.task],
                      rows[sibling].isTodoSource,actionKey(rows[i].title) == actionKey(item.text)
                else {return nil}
                return i
            }
            let linked = pair.flatMap { index[$0.task] }
            guard let i = primary ?? linked, rows[i].isPrivate, rows[i].category == .tasks,
                  !rows[i].isFrozen, rows[i].reminderArchivedInto == nil else { continue }
            if let j = linked,j != i {
                guard pair?.fromTodo == true,rows[j].isTodoSource,
                      rows[j].category == .tasks,actionKey(rows[j].title) == actionKey(item.text),
                      actionKey(rows[i].title) == actionKey(item.text) else {continue}
                rows[j].isPrivate = true
                rows[j].frozenAt = now
                rows[j].reminderArchivedInto = rows[i].id
            }
            var saved = item
            saved.privateTaskID = nil
            saved.actionGroup = nil
            if let date = item.finished, !item.isDreamCompletion {
                rows[i].state = 4
                rows[i].updated = max(rows[i].updated,date)
            } else if rows[i].state >= 4 {
                saved.finished = item.finished ?? rows[i].updated
            } else if let date = item.finished {
                saved.finished = nil
                saved.suggestCompletion(at:date,reason:"",evidence:[item.id.uuidString + String(date.timeIntervalSince1970)],sources:["jarvis"])
            }
            if rows[i].taskDeadline == nil {rows[i].deadline = item.due}
            if item.priority {rows[i].importance = 2}
            rows[i].privateReminder = saved
            repaired.insert(item.id)
        }
        guard !repaired.isEmpty else { return false }
        desk.todos.removeAll { repaired.contains($0.id) }
        desk.taskPairs = desk.taskPairs?.filter { !repaired.contains($0.todo) }
        return true
    }

    /// Either endpoint can carry the link. Include private tasks even without a reminder.
    struct OpenTaskLinks {
        private var taskIDs = Set<UUID>()
        private var targets = Set<UUID>()

        init(openTasks: some Sequence<MemoryRecord>) {
            for task in openTasks {
                taskIDs.insert(task.id)
                targets.formUnion(task.links)
            }
        }

        func blocksCompletion(of project: MemoryRecord) -> Bool {
            targets.contains(project.id) || !taskIDs.isDisjoint(with: project.links)
        }
    }

    /// A pending project cannot be accepted after new work was linked.
    /// Drop the outdated suggestion even if the user closes that work later.
    static func clearObsoleteSuggestions(_ rows: inout [MemoryRecord], openWorkIn graph: [MemoryRecord]? = nil) -> Bool {
        guard rows.contains(where: { $0.finishProposal != nil }) else { return false }
        // Normally the graph is the collection being edited. When invalidating
        // a pre-merge suggestion, both link directions belong to the final graph.
        lazy var links = OpenTaskLinks(openTasks: (graph ?? rows).lazy.filter(\.isOpenTask))
        lazy var finalProjects = graph.map { records in
            Dictionary(uniqueKeysWithValues: records.lazy.filter { $0.category == .projects }.map { ($0.id, $0) })
        }
        func blocked(_ project: MemoryRecord) -> Bool {
            guard let finalProjects else { return links.blocksCompletion(of: project) }
            guard let current = finalProjects[project.id] else { return false }
            return links.blocksCompletion(of: current)
        }
        var changed = false
        for i in rows.indices where !rows[i].isFrozen && rows[i].finishProposal != nil {
            let row = rows[i]
            if (row.category == .tasks && row.state >= 4)
                || (row.category == .projects && (row.state >= 3 || blocked(row))) {
                rows[i].finishProposal = nil
                changed = true
            }
        }
        return changed
    }

    /// Merge edits field by field. Conflicting simultaneous changes prefer the explicit to-do edit.
    static func reconcile(_ rows: inout [MemoryRecord], _ desk: inout PersonalDesk, at now: Date) -> Bool {
        // A mirror redirect is meaningful only while its owner is archived.
        // Legacy profiles can contain a restored task whose target was later removed.
        let tasks = Set(rows.filter { $0.category == .tasks }.map(\.id))
        var repaired=false
        for i in rows.indices {
            guard let target=rows[i].reminderArchivedInto else { continue }
            if !rows[i].isFrozen || target == rows[i].id || !tasks.contains(target) {
                rows[i].reminderArchivedInto=nil
                repaired=true
            }
        }
        repaired = repairPrivateBindings(&rows,&desk,at:now) || repaired
        let previousStates = Dictionary((desk.taskPairs ?? []).map { ($0.todo,$0.done) },uniquingKeysWith:{ a,_ in a })
        var pairs = [TaskPair]()
        var usedRows = Set<UUID>()
        var usedTodos = Set<UUID>()
        var removedRows = Set<UUID>()
        var removedTodos = Set<UUID>()
        var invalidatedTargets = Set<UUID>()
        var changed = repaired
        let recordIndex = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
        let todoIndex = Dictionary(uniqueKeysWithValues: desk.todos.enumerated().map { ($0.element.id, $0.offset) })
        for pair in desk.taskPairs ?? [] {
            guard let ri = recordIndex[pair.task], rows[ri].category == .tasks else {
                // Removing a task removes its generated reminder. A native to-do survives as a standalone item.
                if !pair.fromTodo { removedTodos.insert(pair.todo) }
                continue
            }
            var row = rows[ri]
            if row.isFrozen || row.isPrivate {
                // Keep a native reminder paired but dormant. Otherwise reconciliation
                // immediately creates another active card for the archived task.
                if row.isFrozen && !row.isPrivate && pair.fromTodo && todoIndex[pair.todo] != nil {
                    pairs.append(pair)
                    usedTodos.insert(pair.todo)
                }
                if !pair.fromTodo { removedTodos.insert(pair.todo) }
                usedRows.insert(row.id)
                continue
            }
            guard let ti = todoIndex[pair.todo] else {
                if pair.ownsMirror(row) && row.body.isEmpty && row.fields.isEmpty && row.links.isEmpty && !row.pinned
                    && !rows.contains(where: { $0.links.contains(row.id) })
                {
                    removedRows.insert(row.id)
                } else if pair.muted != true
                    || (row.taskDeadline == pair.due && (row.importance == 2) == pair.important
                        && (row.state >= 4) == pair.done)
                {
                    pairs.append(TaskPair(row, todo: pair.todo, fromTodo: false, muted: true))
                    usedRows.insert(row.id)
                }
                continue
            }
            var todo = desk.todos[ti]
            let original = todo
            // An exact action match can bind different spellings. Sync the text
            // without invalidating an existing plan for that same action.
            let changedAction = todo.text != row.title && actionKey(todo.text) != actionKey(row.title)
            if TodoDiscovery.hash(todo.text) != pair.titleHash {
                row.title = todo.text
            } else {
                todo.text = row.title
            }
            if todo.priority != pair.important {
                row.importance = todo.priority ? 2 : 1
            } else {
                todo.priority = row.importance == 2
            }
            if todo.due != pair.due { row.setDeadline(todo.due) } else { todo.due = row.taskDeadline }
            if (todo.finished != nil) != pair.done {
                row.state = todo.finished != nil ? 4 : 1
            } else if (row.state >= 4) != pair.done {
                if row.state >= 4 && row.dreamManaged == true && original.finished == nil {
                    todo.suggestCompletion(at:now,reason:"",evidence:[row.id.uuidString + row.source],sources:["tasks"])
                    row.state = 1
                } else {
                    todo.finished = row.state >= 4 ? now : nil
                    todo.resolveProposal(completed:false)
                    todo.trackCompletion(previous: original, automatic: false)
                }
            }
            if row != rows[ri] {
                row.updated = now
                if todo.dreamManaged != true { row.dreamManaged = nil }
                rows[ri] = row
                changed = true
            }
            if changedAction || todo.due != pair.due { invalidatedTargets.insert(todo.id) }
            if changedAction || todo.text != original.text || todo.due != pair.due {
                todo.resolveProposal(completed: false)
                todo.actionGroup = nil
                todo.plan = nil
            }
            if todo != original {
                if row.dreamManaged != true { todo.dreamManaged = nil }
                desk.todos[ti] = todo
                changed = true
            }
            usedRows.insert(row.id)
            usedTodos.insert(todo.id)
            if !pair.fromTodo && todo.finished == nil && !qualifies(row, at: now) && pair.done == false {
                removedTodos.insert(todo.id)
                continue
            }
            pairs.append(
                TaskPair(
                    row, todo: todo.id,
                    fromTodo: pair.fromTodo || (pair.done && todo.finished == nil && !qualifies(row, at: now)),
                    createdTask: pair.ownsMirror(row)))
        }
        if !removedRows.isEmpty {
            rows.removeAll { removedRows.contains($0.id) }
            changed = true
        }
        if !removedTodos.isEmpty {
            desk.todos.removeAll { removedTodos.contains($0.id) }
            changed = true
        }
        // Bind an existing pair only for an exact, unique match with compatible status and dates.
        let candidates = Dictionary(
            grouping: rows.indices.filter {
                rows[$0].category == .tasks && !rows[$0].isPrivate && !rows[$0].isFrozen
                    && !usedRows.contains(rows[$0].id)
            }, by: { actionKey(rows[$0].title) })
        let counts = Dictionary(grouping: desk.todos.filter { !usedTodos.contains($0.id) }, by: {actionKey($0.text)})
        for i in desk.todos.indices where !usedTodos.contains(desk.todos[i].id) {
            var todo = desk.todos[i]
            guard !todo.text.isEmpty, todo.suppressMemoryMirror != true else { continue }
            let match = candidates[actionKey(todo.text)] ?? []
            if match.count == 1, counts[actionKey(todo.text)]?.count == 1, let j = match.first,
                !usedRows.contains(rows[j].id), (rows[j].state >= 4) == (todo.finished != nil),
                rows[j].taskDeadline == nil || todo.due == nil || rows[j].taskDeadline == todo.due
            {
                if todo.priority { rows[j].importance = 2 }
                if rows[j].taskDeadline == nil { rows[j].deadline = todo.due }
                todo.priority = rows[j].importance == 2
                todo.due = rows[j].taskDeadline
                desk.todos[i] = todo
                pairs.append(TaskPair(rows[j], todo: todo.id, fromTodo: true))
                usedRows.insert(rows[j].id)
            } else {
                let item = mirror(todo, id: recordIndex[todo.id] == nil ? todo.id : UUID())
                rows.append(item)
                usedRows.insert(item.id)
                pairs.append(TaskPair(item, todo: todo.id, fromTodo: true, createdTask: true))
            }
            changed = true
        }
        for row in rows where !usedRows.contains(row.id) && !row.isPrivate && qualifies(row, at: now) {
            var item = project(row, as: todoIndex[row.id] == nil ? row.id : UUID())
            // A returning task may have changed while it had no reminder.
            // Never apply references left by a previous use of the same ID.
            invalidatedTargets.insert(item.id)
            item.dreamManaged = row.dreamManaged
            desk.todos.append(item)
            pairs.append(TaskPair(row, todo: item.id, fromTodo: false))
            changed = true
        }
        desk.removePlanReferences(to: invalidatedTargets.union(removedTodos))
        if (desk.taskPairs ?? []) != pairs {
            desk.taskPairs = pairs
            changed = true
        }
        changed = unify(&rows,&desk,previous:previousStates,at:now) || changed
        return clearObsoleteSuggestions(&rows) || changed
    }
}

@MainActor extension JarvisStore {
    func bindTaskSync(_ memory: MemoryStore) {
        guard taskObserver == nil else { return }
        memory.onActivity = { [weak self] changes in
            guard let self, !self.syncingTasks, !changes.isEmpty else { return }
            self.desk.record(changes)
        }
        taskObserver = memory.$memoryIndex.sink { [weak self] _ in self?.queueTaskSync() }
        queueTaskSync()
    }
    func queueTaskSync() {
        guard taskObserver != nil, !taskSyncPending, !syncingTasks else { return }
        taskSyncPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.taskSyncPending = false
            self.syncTasks()
        }
    }
    func syncTasks(at now: Date = Date()) {
        guard let store = assistantLibrary, !syncingTasks, !store.error, !storageProblem else { return }
        syncingTasks = true
        defer { syncingTasks = false }
        do { try DreamTransaction.syncTasks(app: self, library: store, at: now) } catch {
            flash(t("任务同步暂未完成，将自动重试", "Task sync pending. Will retry automatically."))
        }
    }
}
