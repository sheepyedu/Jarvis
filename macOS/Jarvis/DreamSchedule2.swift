import Foundation

enum DreamWakeReason: String, Codable, Sendable {
    case launch, systemWake, loginReady, permissionRestored, sourceRefresh, jprComplete
    case intervalDue, eveningPrep, eveningPublish, manual, workFinished, backlogAged
}

enum DreamTrack: String, Codable, Sendable {
    case increment, eveningPublish, background
}

struct DreamDeferredItem: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case bulkLate, sourceRecovery, reviewCorrection, maintenance, recordingGap
    }
    var id: String
    var kind: Kind
    var day: Date
    var enqueuedAt: Date
    var sources: [String] = []
    var eventCount: Int = 0
    var retryCount: Int = 0
    var nextAttemptAt: Date?
    var lastError: String?
}

struct DreamLiveStatus: Equatable, Sendable {
    var track: DreamTrack
    var stage: String
    var activeDay: Date?
    var todayFirstReviewDelivered = false
    var revisingReview = false
    var backlogCount = 0

    func summaryText(_ english: Bool) -> String {
        var parts = [String]()
        switch track {
        case .background: parts.append(english ? "Background catch-up" : "后台延时消化")
        case .eveningPublish: parts.append(english ? "Evening review" : "晚间复盘")
        case .increment: break
        }
        // Only display localized stages. Raw progress strings may contain internal execution details.
        if let known = DreamStage(rawValue: stage) {
            parts.append(known.label(english))
        } else if stage == "scan" {
            parts.append(english ? "Checking sources" : "检查来源中")
        } else if stage == "queued" {
            parts.append(english ? "Waiting" : "等待处理")
        } else if parts.isEmpty {
            parts.append(DreamStage.increment.label(english))
        }
        if let activeDay {
            parts.append(activeDay.formatted(.dateTime.month(.abbreviated).day()
                .locale(Locale(identifier: english ? "en_US" : "zh_CN"))))
        }
        if todayFirstReviewDelivered {
            parts.append(english ? "Today’s first review delivered" : "今日首版日报已交付")
        }
        if revisingReview { parts.append(english ? "Revising review" : "正在修订日报") }
        if backlogCount > 0 { parts.append(english ? "\(backlogCount) queued" : "待补 \(backlogCount) 项") }
        return parts.joined(separator: " · ")
    }
}

enum DreamSchedulerPolicy {
    static let longOfflineThreshold: TimeInterval = 48 * 3600
    static let backgroundMinInterval: TimeInterval = 3 * 3600
    static let backgroundMaxPer24h = 4
    static let backgroundStarvationAge: TimeInterval = 24 * 3600
    static let backgroundIdleThreshold: TimeInterval = 5 * 60

    static func isLongOffline(cursor: Date, now: Date) -> Bool {
        now.timeIntervalSince(cursor) >= longOfflineThreshold
    }

    static func priorityWindowStart(cursor: Date, now: Date) -> Date {
        max(cursor, now.addingTimeInterval(-longOfflineThreshold))
    }

    static func isEveningWindow(_ now: Date, calendar: Calendar = .current) -> Bool {
        calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now) >= 21 * 60 + 30
    }

    /// Check before starting the next unit of background work. A promoted item may start
    /// while the user is active, so a return means a new interaction since it started.
    static func shouldYieldBackground(
        now: Date, nextIncrement: Date?, manualPending: Bool, userReturned: Bool,
        leadTime: TimeInterval = 5 * 60, interval: TimeInterval = 7200, calendar: Calendar = .current
    ) -> Bool {
        if manualPending || userReturned || isEveningWindow(now, calendar: calendar) { return true }
        let through = now.addingTimeInterval(max(0, leadTime))
        // A fixed five-minute guard would leave no slot at short intervals.
        // Keep the full evening guard independent of the increment cadence.
        let incrementLead = min(max(0, leadTime), max(0, interval / 4))
        if let nextIncrement, nextIncrement <= now.addingTimeInterval(incrementLead) { return true }
        return isEveningWindow(through, calendar: calendar)
    }

    static func shouldRunBackground(
        queue: [DreamDeferredItem], recentRuns: [Date], now: Date, userIdle: Bool, eveningWindow: Bool
    ) -> DreamDeferredItem? {
        guard !eveningWindow, !queue.isEmpty else { return nil }
        let runs = recentRuns.filter { $0 <= now && now.timeIntervalSince($0) < 24 * 3600 }
        guard runs.count < backgroundMaxPer24h,
              runs.max().map({ now.timeIntervalSince($0) >= backgroundMinInterval }) ?? true else { return nil }
        let eligible = queue.lazy.filter { ($0.nextAttemptAt ?? .distantPast) <= now }
        guard let oldest = eligible.min(by: { $0.enqueuedAt < $1.enqueuedAt }),
              userIdle || now.timeIntervalSince(oldest.enqueuedAt) >= backgroundStarvationAge else { return nil }
        return oldest
    }
}

@MainActor extension DreamRuntime {
    @discardableResult func setSoftDeadline(_ minutes: Int?, app: JarvisStore) -> Bool {
        guard running == nil, engine.job == nil, minutes.map({ (1...120).contains($0) }) ?? true else { return false }
        do {
            var current = try DreamHistory.read(app.home)
            current.softDeadlineMinutes = minutes
            try current.save(app.home)
            load(app)
            return history.softDeadlineMinutes == minutes && issue != "history_unreadable"
        } catch { return false }
    }
}
