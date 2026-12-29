import Darwin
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
    var domain: String?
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
        domain = row.taskDomain
    }

    func ownsMirror(_ row: MemoryRecord) -> Bool {
        // Older pairs carried no provenance. Keep ambiguous matches, including
        // mirrors with a different ID, rather than deleting an independent task.
        fromTodo && (createdTask ?? (task == todo && row.isTodoMirror))
    }
}

extension MemoryRecord {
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

/// Numbers belong to reminder UUIDs, never to a position, task pair or action
/// group. Keep reservations when a reminder disappears (including temporary
/// loss of eligibility) so that neither deletion nor a restart recycles a number.
struct TodoNumbers: Codable {
    private var active: [String: Int] = [:]
    private var reserved: [String: Int] = [:]

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        active = try values.decode([String: Int].self, forKey: .active)
        reserved = try values.decode([String: Int].self, forKey: .reserved)
        let count = active.count + reserved.count
        let numbers = Set(active.values).union(reserved.values)
        guard numbers.count == count, numbers.allSatisfy({ $0 > 0 && $0 <= count }),
              Set(active.keys).isDisjoint(with: reserved.keys),
              active.keys.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
              reserved.keys.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 })
        else { throw DecodingError.dataCorruptedError(forKey: .active, in: values, debugDescription: "Invalid to-do numbers") }
    }

    func number(_ id: UUID) -> Int? { active[id.uuidString] }
    func isReserved(_ id: UUID) -> Bool { reserved[id.uuidString] != nil }

    func updated(for todos: [JournalTodo]) -> Self? {
        guard active.count != todos.count || todos.contains(where: { number($0.id) == nil || $0.privateTaskID != nil })
        else { return nil }
        let live = Set(todos.lazy.filter { $0.privateTaskID == nil }.map { $0.id.uuidString })
        var next = self
        for id in active.keys where !live.contains(id) {
            next.reserved[id] = next.active.removeValue(forKey: id)
        }
        // Old files and batches can have identical creation times. Resolve ties
        // deterministically, independent of filtering, priority and display order.
        let additions = todos.filter { $0.privateTaskID == nil && number($0.id) == nil }
        for item in additions.sorted(by: {
            $0.created == $1.created ? $0.id.uuidString < $1.id.uuidString : $0.created < $1.created
        }) {
            let key = item.id.uuidString
            if next.active[key] == nil {
                next.active[key] = next.reserved.removeValue(forKey: key) ?? (next.active.count + next.reserved.count + 1)
            }
        }
        return next.active == active ? nil : next
    }
}

extension PersonalDesk {
    func todoNumber(_ id: UUID) -> Int? { todoNumbers?.number(id) }
    func todoReference(_ id: UUID) -> String? { todoNumber(id).map { "#\($0)" } }
    func todoReference(_ item: JournalTodo) -> String? { item.privateTaskID == nil ? todoReference(item.id) : nil }
    func updatedTodoNumbers() -> TodoNumbers? { (todoNumbers ?? TodoNumbers()).updated(for: todos) }
    @discardableResult mutating func assignTodoNumbers() -> Bool {
        guard let numbers = updatedTodoNumbers() else { return false }
        todoNumbers = numbers
        return true
    }

    /// Check the actual bindings again, including the interval between a
    /// privacy/freeze change and the next TaskSync transaction. A combined
    /// action can affect all its members, so a restricted member locks it.
    func chatTodos(in records: [MemoryRecord]) -> [JournalTodo] {
        guard Set(todos.map(\.id)).count == todos.count,
              Set(records.map(\.id)).count == records.count else { return [] }
        let tasks = Set(records.lazy.filter { $0.category == .tasks && !$0.isPrivate && !$0.isFrozen }.map(\.id))
        var blocked = Set(records.lazy.filter { $0.isPrivate || $0.isFrozen }.map(\.id))
        var paired = Set<UUID>()
        var owners = [UUID: UUID]()
        for pair in taskPairs ?? [] {
            if !paired.insert(pair.todo).inserted || pair.muted == true || !tasks.contains(pair.task) {
                blocked.insert(pair.todo)
            }
            if let other = owners.updateValue(pair.todo, forKey: pair.task) {
                blocked.insert(pair.todo)
                blocked.insert(other)
            }
        }
        func restricted(_ item: JournalTodo) -> Bool { item.privateTaskID != nil || blocked.contains(item.id) }
        let groups = Set(todos.filter(restricted).compactMap(\.actionGroup))
        return todos.filter { !restricted($0) && $0.actionGroup.map(groups.contains) != true }
    }

    mutating func removePlanReferences(to ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for i in todos.indices {
            if let target = todos[i].plan?.sameAs, ids.contains(target) {
                todos[i].plan?.sameAs = nil
            }
        }
    }
}

/// Home interprets only labelled references. A bare #N is accepted by an
/// explicitly scoped to-do lookup, never inferred from a PR or issue number.
enum TodoReference {
    private static let label = try! NSRegularExpression(
        pattern: #"(?i)(?:待办(?:事项)?|(?<![a-z0-9_])to[- ]?dos?)\s*#\s*([0-9]+)(?![a-z0-9_]|[./-][0-9])"#)
    private static let localLabel = try! NSRegularExpression(
        pattern: #"(?i)(?:^|待办(?:事项)?|(?<![a-z0-9_])to[- ]?dos?)\s*#\s*p\s*([0-9]+)(?![a-z0-9_]|[./-][0-9])"#)
    private static let localToken = try! NSRegularExpression(
        pattern: #"(?i)#\s*p\s*([0-9]+)(?![a-z0-9_]|[./-][0-9])"#)

    static func mentions(in text: String, scoped: Bool = false) -> [Int] {
        guard text.contains("#") || text.contains("＃") else { return [] }
        let value = text.folding(options: .widthInsensitive, locale: nil)
        return numbers(in: scoped && value.first == "#" ? "待办" + value : value, matching: label)
    }

    static func privateMentions(in text: String, scoped: Bool = false) -> [Int] {
        guard text.contains("#") || text.contains("＃") else { return [] }
        return numbers(in: text.folding(options: .widthInsensitive, locale: nil),
                       matching: scoped ? localToken : localLabel)
    }

    private static func numbers(in value: String, matching pattern: NSRegularExpression) -> [Int] {
        var result = [Int]()
        var seen = Set<Int>()
        for match in pattern.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let range = Range(match.range(at: 1), in: value) else { continue }
            // An impossible number must remain a failed exact lookup, never
            // fall through to a substring search or a new to-do.
            let digits = value[range]
            let number = digits.first == "0" ? 0 : Int(digits) ?? 0
            if seen.insert(number).inserted { result.append(number) }
        }
        return result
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
            && (a.taskDomain == b.taskDomain || a.taskDomain == nil || b.taskDomain == nil)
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
        let existingGroups = Set(current.compactMap(\.actionGroup))
        func join(_ set:[Int]) {
            guard set.count > 1, Set(set.compactMap({ current[$0].taskDomain })).count < 2,
                  Set(set.compactMap({ current[$0].due })).count < 2,
                  Set(set.flatMap(project)).count < 2 else { return }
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
                linked[current[$0].id].flatMap { taskIndex[$0] }.map { !rows[$0].isTodoMirror } == true }) {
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
            if members.count < 2 || Set(members.compactMap { desk.todos[$0].taskDomain }).count > 1 ||
                Set(members.compactMap { desk.todos[$0].due }).count > 1 || Set(members.flatMap(project)).count > 1 {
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
                    id: TodoDiscovery.hash(row.id.uuidString), appID: "oddot", date: row.updated, summary: "Task",
                    excerpt: "", mine: nil)
            ])
    }
    static func mirror(_ todo: JournalTodo, id: UUID) -> MemoryRecord {
        var row = MemoryRecord(
            id: id, title: todo.text, body: "", category: .tasks, updated: todo.created, source: "Oddot · To-do",
            state: todo.finished == nil ? 1 : 4)
        row.importance = todo.priority ? 2 : 1
        row.taskDomain = todo.taskDomain
        row.deadline = todo.due
        row.dreamManaged = todo.dreamManaged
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
            // A stale group from a former public reminder must never join
            // this local projection to a public action or another task.
            value.actionGroup = nil
            value.text = row.title
            value.priority = row.importance == 2
            value.due = row.taskDeadline
            value.finished = finished ? (value.finished ?? row.updated) : nil
            value.taskDomain = row.taskDomain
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
            guard row.category == .tasks, row.isTodoMirror, !row.isPrivate,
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
                if rows[i].isTodoMirror {return i}
                guard let pair,pair.fromTodo, let sibling = index[pair.task],
                      rows[sibling].isTodoMirror,actionKey(rows[i].title) == actionKey(item.text)
                else {return nil}
                return i
            }
            let linked = pair.flatMap { index[$0.task] }
            guard let i = primary ?? linked, rows[i].isPrivate, rows[i].category == .tasks,
                  !rows[i].isFrozen, rows[i].reminderArchivedInto == nil else { continue }
            if let j = linked,j != i {
                guard pair?.fromTodo == true,rows[j].isTodoMirror,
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
                saved.suggestCompletion(at:date,reason:"",evidence:[item.id.uuidString + String(date.timeIntervalSince1970)],sources:["oddot"])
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

    /// A pending project cannot be accepted after new work was linked.
    /// Drop the outdated suggestion even if the user closes that work later.
    static func clearObsoleteSuggestions(_ rows: inout [MemoryRecord]) -> Bool {
        guard rows.contains(where: { $0.finishProposal != nil }) else { return false }
        let open = rows.filter { $0.category == .tasks && !$0.isFrozen && $0.state < 4 }
        let tasks = Set(open.map(\.id)), parents = Set(open.flatMap(\.links))
        var changed = false
        for i in rows.indices where !rows[i].isFrozen && rows[i].finishProposal != nil {
            let row = rows[i]
            if (row.category == .tasks && row.state >= 4)
                || (row.category == .projects && (row.state >= 3 || parents.contains(row.id) || !tasks.isDisjoint(with: row.links))) {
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
            if todo.taskDomain != pair.domain { row.taskDomain = todo.taskDomain }
            if row != rows[ri] {
                row.updated = now
                if todo.dreamManaged != true { row.dreamManaged = nil }
                rows[ri] = row
                changed = true
            }
            todo.taskDomain = row.taskDomain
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
            guard !todo.text.isEmpty else { continue }
            let match = candidates[actionKey(todo.text)] ?? []
            if match.count == 1, counts[actionKey(todo.text)]?.count == 1, let j = match.first,
                !usedRows.contains(rows[j].id), (rows[j].state >= 4) == (todo.finished != nil),
                rows[j].taskDomain == nil || todo.taskDomain == nil || rows[j].taskDomain == todo.taskDomain,
                rows[j].taskDeadline == nil || todo.due == nil || rows[j].taskDeadline == todo.due
            {
                if todo.priority { rows[j].importance = 2 }
                if rows[j].taskDeadline == nil { rows[j].deadline = todo.due }
                todo.priority = rows[j].importance == 2
                todo.due = rows[j].taskDeadline
                if rows[j].taskDomain == nil { rows[j].taskDomain = todo.taskDomain }
                todo.taskDomain = rows[j].taskDomain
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
            item.taskDomain = row.taskDomain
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
        changed = desk.assignTodoNumbers() || changed
        return clearObsoleteSuggestions(&rows) || changed
    }
}

/// Only the live library binds this index. The position of an opaque identity
/// is its local number forever, even after deletion, hiding or freezing.
private struct PrivateTodoLedger {
    private struct Archive: Codable {
        let keys: [String]
        let checksum: String
        init(_ keys: [String]) {
            self.keys = keys
            checksum = TodoDiscovery.hash(keys.joined())
        }
    }
    private var issued = [String]()

    mutating func resolve(_ ids: [UUID], file: URL, writable: Bool) throws -> [UUID: Int] {
        // Pin both directories. Neither an ancestor symlink nor a redirected
        // ledger can make this code read or replace a file outside Memory.
        let folder = file.deletingLastPathComponent()
        let parent = open(folder.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard parent >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(parent) }
        if writable, mkdirat(parent, folder.lastPathComponent, 0o700) != 0, errno != EEXIST {
            throw CocoaError(.fileWriteNoPermission)
        }
        let dir = openat(parent, folder.lastPathComponent, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if dir == -1 && errno == ENOENT && !writable { return [:] }
        guard dir >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileReadNoPermission) }
        let name = file.lastPathComponent
        var keys = try Self.read(dir, name)
        let storedCount = keys.count
        // Don't start over after a failed read, an external rollback or a
        // missing file in a running profile.
        guard keys.starts(with: issued) else { throw CocoaError(.fileReadCorruptFile) }
        var index = [String: Int]()
        for (offset, key) in keys.enumerated() {
            guard key.utf8.count == 64, index.updateValue(offset + 1, forKey: key) == nil
            else { throw CocoaError(.fileReadCorruptFile) }
        }
        var result = [UUID: Int]()
        for id in ids {
            let token = TodoDiscovery.hash("oddot.private.todo." + id.uuidString)
            if index[token] == nil && writable {
                keys.append(token)
                index[token] = keys.count
            }
            result[id] = index[token]
        }
        if keys.count > storedCount {
            let bytes = try JSONEncoder().encode(Archive(keys))
            try Self.write(bytes, dir, name)
        }
        issued = keys
        return result
    }

    private static func read(_ dir: Int32, _ name: String) throws -> [String] {
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd == -1 && errno == ENOENT { return [] }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o777 == 0o600, info.st_size <= 64 << 20,
              let bytes = try handle.readToEnd(), bytes.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        let archive = try JSONDecoder().decode(Archive.self, from: bytes)
        guard !archive.keys.isEmpty, archive.checksum == TodoDiscovery.hash(archive.keys.joined())
        else { throw CocoaError(.fileReadCorruptFile) }
        return archive.keys
    }

    private static func write(_ bytes: Data, _ dir: Int32, _ name: String) throws {
        let temp = "." + UUID().uuidString
        let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { unlinkat(dir, temp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        guard renameat(dir, temp, dir, name) == 0, fsync(dir) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

@MainActor extension OddotStore {
    func bindTaskSync(_ memory: MemoryStore) {
        guard taskObserver == nil else { return }
        memory.onActivity = { [weak self] changes in
            guard let self, !self.syncingTasks, !changes.isEmpty else { return }
            self.desk.record(changes)
        }
        var ledger = PrivateTodoLedger()
        taskObserver = memory.$memoryIndex.sink { [weak self, weak memory] index in
            guard let self, let memory else { return }
            self.queueTaskSync()
            // Reserve future deadlines too: crossing midnight can make a
            // reminder visible without another memory edit or a view write.
            let tasks = index.active.filter {
                $0.category == .tasks && $0.isPrivate && ($0.privateReminder != nil ||
                    ($0.state < 4 && ($0.importance == 2 || $0.taskDeadline != nil)))
            }
            let cached = self.privateTodoNumbers
            guard tasks.count != cached.count || tasks.contains(where: { cached[$0.id] == nil }) else { return }
            let live = Set(tasks.map(\.id))
            var next = cached.filter { live.contains($0.key) }
            let additions = tasks.filter { cached[$0.id] == nil }.sorted {
                $0.updated == $1.updated ? $0.id.uuidString < $1.id.uuidString : $0.updated < $1.updated
            }
            if !additions.isEmpty {
                // This publication follows a committed load/save, including
                // DreamTransaction.adopt while the library is still read-only.
                // Only the standalone display index is writable here.
                let writable = !memory.error && !self.storageProblem && !DreamTransaction.hasPending(home: self.home)
                do {
                    let assigned = try ledger.resolve(additions.map(\.id), file: memory.privateTodoNumbersFile, writable: writable)
                    next.merge(assigned, uniquingKeysWith: { old, _ in old })
                } catch {
                    self.flash(self.t("无法读取或保存本机待办编号。", "Couldn't read or save local to-do numbers."))
                }
            }
            if next != cached { self.privateTodoNumbers = next }
        }
        queueTaskSync()
    }
    func queueTaskSync() {
        guard taskObserver != nil, !taskSyncPending, !syncingTasks else { return }
        taskSyncPending = true
        Task { @MainActor [weak self] in
            guard let self, self.taskSyncPending else { return }
            self.taskSyncPending = false
            self.syncTasks()
        }
    }
    func syncTasks(at now: Date = Date()) {
        guard !memoryReadOnly, let store = assistantLibrary, !syncingTasks, !store.error, !storageProblem else { return }
        syncingTasks = true
        defer { syncingTasks = false }
        do {
            try DreamTransaction.syncTasks(app: self, library: store, at: now)
            // Saving a checkbox also enqueues an observer callback. This
            // synchronous reconciliation already covered all pending edits.
            taskSyncPending = false
        } catch {
            flash(t("任务同步暂未完成，将自动重试", "Task sync pending. Will retry automatically."))
        }
    }
}
