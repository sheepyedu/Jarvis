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
        guard let front = NSWorkspace.shared.frontmostApplication, front.activationPolicy == .regular,
            front.bundleIdentifier != "com.apple.loginwindow"
        else { return false }
        let idle = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.filter { $0.isFinite && $0 >= 0 }.min()
        if let idle, idle < 5 * 60 { return true }
        return recent(lastInteraction, now: now)
    }
}

extension DreamHistory {
    static let intervals = [15,30,60,120,240,360]
    var minutes:Int {min(1440,max(1,intervalMinutes ?? 120))}
    var period: TimeInterval {Double(minutes)*60}
    func intervalLabel(_ english: Bool)->String {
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
        guard let cursor else { return nil }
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
}
