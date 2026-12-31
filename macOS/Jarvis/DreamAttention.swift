import AppKit
import Foundation

/// References only. Titles and completion status come from the current desk.
struct DreamAttention: Codable, Identifiable, Equatable, Sendable {
    var id = "focus-" + UUID().uuidString
    let at: Date
    let created: [UUID]
    let due: [UUID]
    let notes: [String]
    var read: Date?
    var dismissedAt: Date?
    var visible: Bool { dismissedAt == nil && (!created.isEmpty || !due.isEmpty) }
    var replay = false
    // Set only on an in-memory catch-up. The original cards remain in history.
    var coveredIDs: [String]? = nil
    var originByTodo: [UUID: String]? = nil

    static func collect(at now: Date, created: Set<UUID>, notes: [String], todos: [JournalTodo], replay: Bool = false)
        -> Self?
    {
        let open = todos.filter { $0.finished == nil && $0.proposedCompletion == nil }
        let newItems = open.filter { created.contains($0.id) }.sorted {
            if $0.priority != $1.priority { return $0.priority }
            return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture)
        }
        let upcoming = open.filter { row in
            guard let end = row.due else { return false }
            return end >= now && end.timeIntervalSince(now) <= 86400
        }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        guard !newItems.isEmpty || !upcoming.isEmpty || !notes.isEmpty else { return nil }
        return .init(at: now, created: newItems.map(\.id), due: upcoming.map(\.id), notes: notes, replay: replay)
    }
    struct Reminder {
        let task: JournalTodo
        let keys: Set<String>
    }

    /// Rank only fresh reasons for reminding, not all items in the digest.
    /// A priority item that is also due has one card and two deduplication keys.
    func reminders(_ todos: [JournalTodo], at now: Date, excluding seen: Set<String>) -> [Reminder] {
        let new = Set(created)
        let soon = Set(due)
        var found = [Reminder]()
        for task in todos where task.finished == nil && task.privateTaskID == nil && task.proposedCompletion == nil {
            var keys = Set<String>()
            if new.contains(task.id) && task.priority { keys.insert("new-" + task.id.uuidString) }
            if soon.contains(task.id), let end = task.due {
                let remaining = end.timeIntervalSince(now)
                if remaining >= 0 && (remaining <= 7200 || (task.priority && remaining <= 86400)) {
                    keys.insert(
                        (remaining <= 7200 ? "urgent-" : "soon-") + task.id.uuidString + "-"
                            + String(Int(end.timeIntervalSince1970)))
                }
            }
            keys.subtract(seen)
            if !keys.isEmpty { found.append(Reminder(task: task, keys: keys)) }
        }
        return found.sorted { left, right in
            let a = left.task, b = right.task
            if a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
            if a.priority != b.priority { return a.priority }
            return a.id.uuidString < b.id.uuidString
        }
    }
    func importantKeys(_ todos: [JournalTodo], at now: Date) -> Set<String> {
        Set(reminders(todos, at: now, excluding: []).flatMap(\.keys))
    }
}

enum DreamActivity {
    static let freshness: TimeInterval = 15 * 60
    static func recent(_ date: Date?, now: Date) -> Bool {
        guard let date else { return false }
        return date <= now && now.timeIntervalSince(date) <= freshness
    }
    static func lastInteraction(_ rows: [DreamEvidence], at now: Date) -> Date? {
        rows.lazy.filter { row in
            guard recent(row.date, now: now) else { return false }
            switch row.source {
            case "browser", "usage": return true
            case "codex", "claude", "antigravity", "orca", "jarvis", "chat", "chats": return row.mine == true
            default: return false
            }
        }.map(\.date).max()
    }
    /// Only query elapsed time. A foreground process that has simply been left open does not count.
    @MainActor static func active(at now: Date, lastInteraction: Date?) -> Bool {
        #if JARVIS_SANDBOX
        // A host user's clicks are not evidence of activity in a synthetic world.
        return recent(lastInteraction, now: now)
        #else
        guard let front = NSWorkspace.shared.frontmostApplication, front.activationPolicy == .regular,
            front.bundleIdentifier != "com.apple.loginwindow"
        else { return false }
        let idle = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.filter { $0.isFinite && $0 >= 0 }.min()
        if let idle, idle < 5 * 60 { return true }
        return recent(lastInteraction, now: now)
        #endif
    }
}

extension DreamHistory {
    static let intervals = [15,30,60,120,240,360]
    static func defaultSoftDeadlineMinutes(for intervalMinutes: Int) -> Int {
        switch intervalMinutes {
        case ...15: return 5
        case ...30: return 6
        case ...60: return 8
        case ...120: return 10
        case ...240: return 15
        default: return 20
        }
    }
    var effectiveSoftDeadlineMinutes: Int {
        min(120, max(1, softDeadlineMinutes ?? Self.defaultSoftDeadlineMinutes(for: minutes)))
    }
    var softDeadlineSeconds: Int { effectiveSoftDeadlineMinutes * 60 }
    var minutes:Int {min(1440,max(1,intervalMinutes ?? 120))}
    var period: TimeInterval {Double(minutes)*60}
    func intervalLabel(_ english: Bool)->String {
        if manualOnly == true { return english ? "Manual only" : "仅手动整理" }
        if minutes%60==0 {
            let n=minutes/60
            return english ? (n==1 ? "Every hour":"Every \(n) hours") : "每 \(n) 小时"
        }
        return english ? (minutes==1 ? "Every minute":"Every \(minutes) minutes") : "每 \(minutes) 分钟"
    }
    /// Preserve legacy even-hour windows until the user explicitly resets the clock.
    func cutoff(at instant: Date, calendar: Calendar = .current) -> Date {
        if manualAnchor == nil && minutes==120 {return DreamRuntime.boundary(instant,calendar:calendar)}
        let anchor=manualAnchor ?? calendar.startOfDay(for:instant)
        if instant<anchor {return min(cursor ?? instant,instant)}
        return anchor.addingTimeInterval(floor(instant.timeIntervalSince(anchor) / period) * period)
    }
    func following(_ instant: Date, calendar: Calendar = .current) -> Date {
        if let anchor = manualAnchor, instant < anchor {
            return anchor.addingTimeInterval(period)
        }
        return cutoff(at: instant, calendar: calendar).addingTimeInterval(period)
    }
    var nextTrigger: Date? {
        guard manualOnly != true, let cursor else { return nil }
        if let anchor = manualAnchor, cursor < anchor { return anchor.addingTimeInterval(period) }
        return following(cursor)
    }
    mutating func recordAttention(todos: [JournalTodo], now: Date, replay: Bool) -> DreamAttention? {
        let offset = attentionCursor.flatMap { id in entries.lastIndex(where: { $0.id == id }) }.map { $0 + 1 } ?? 0
        let completed = entries.dropFirst(offset).filter {
            [.increment, .daily, .late, .weekly, .monthly].contains($0.stage) && $0.replay == replay
        }
        attentionCursor = entries.last?.id
        guard !completed.isEmpty else { return nil }
        let ids = Set(completed.flatMap { $0.newTodoIDs ?? [] })
        let notes = completed.compactMap(\.messageID)
        guard
            let digest = DreamAttention.collect(
                at: now, created: ids, notes: notes,
                todos: todos.filter { !excludesTodo($0.id) }, replay: replay)
        else { return nil }
        attention = Array(((attention ?? []) + [digest]).suffix(180))
        return digest
    }

    /// Use the previous local evening, including after clock changes or a late wake.
    func pendingNighttimeAttention(at now: Date, calendar: Calendar = .current, delivered: Set<String>,
                                   deferred: Set<String> = []) -> DreamAttention? {
        let today = calendar.startOfDay(for: now)
        guard DreamNotifications.isDaytime(now, calendar: calendar),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let evening = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: yesterday)
        else { return nil }
        let candidates = (attention ?? []).filter { item in
            guard !item.replay, item.read == nil, item.dismissedAt == nil, !delivered.contains(item.id),
                  item.at >= evening, item.at <= now else { return false }
            return !DreamNotifications.isDaytime(item.at, calendar: calendar)
                || (item.at >= today && deferred.contains(item.id))
        }
        guard let latest = candidates.last else { return nil }
        var origin: [UUID: String] = [:]
        var created = [UUID](), seenCreated = Set<UUID>()
        var due = [UUID](), seenDue = Set<UUID>()
        var notes = [String](), seenNotes = Set<String>()
        for item in candidates {
            for id in item.created + item.due { origin[id] = item.id }
            for id in item.created where seenCreated.insert(id).inserted { created.append(id) }
            for id in item.due where seenDue.insert(id).inserted { due.append(id) }
            for id in item.notes where seenNotes.insert(id).inserted { notes.append(id) }
        }
        guard !created.isEmpty || !due.isEmpty || !notes.isEmpty else { return nil }
        return DreamAttention(id: latest.id, at: latest.at, created: created, due: due, notes: notes,
                              coveredIDs: candidates.map(\.id), originByTodo: origin)
    }
}
