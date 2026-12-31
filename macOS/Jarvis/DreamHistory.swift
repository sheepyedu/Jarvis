import Combine
import CryptoKit
import Foundation

enum DreamStage: String, Codable, CaseIterable {
    case initial, increment, late, daily, weekly, monthly, review, audit
    func label(_ en: Bool) -> String {
        switch self {
        case .initial: return en ? "First pass" : "首次整理"
        case .increment: return en ? "Incremental update" : "增量整理"
        case .late: return en ? "Late arrivals" : "迟到补录"
        case .daily: return en ? "Daily synthesis" : "每日整理"
        case .weekly: return en ? "Week in review" : "每周整理"
        case .monthly: return en ? "Monthly synthesis" : "每月整理"
        case .review: return en ? "Daily review" : "每日复盘"
        case .audit: return en ? "Evidence review" : "证据校正"
        }
    }
    var consolidates: Bool { [.daily, .weekly, .monthly].contains(self) }
}

struct DreamMoment: Identifiable, Codable {
    var id = UUID()
    let at: Date
    let title: String
    let detail: String
    let refs: [String]
    var sources: [String]
}

struct DreamMessage: Identifiable, Codable {
    var id = UUID().uuidString
    var at: Date
    var kind: String
    var title: String
    var text: String
    var todo: UUID?
    var refs: [String]
    var replay: Bool
    var resolved: Date?
    var response: String?
}

struct IdentityReview: Codable, Sendable {
    let left: UUID
    let right: UUID
    let verdict: String
    let reason: String
}

struct DreamEntry: Identifiable, Codable {
    var discovery:FirstDreamProgress?
    var draftTrace:DreamTrace?
    var beforeSize: DreamSize?
    var afterSize: DreamSize?
    var decisions: [DreamDecision]?
    var identityReviews: [IdentityReview]? = nil
    var id = UUID()
    var stage: DreamStage
    let start, end: Date
    var saved = Date()
    var replay = false
    var sources = [String: Int]()
    var unavailable = [String]()
    var clipped = 0
    var moments = [DreamMoment]()
    var summary = ""
    var inserted = [String]()
    var updated = [String]()
    var frozen = 0
    var synthesisDeclined: Bool?
    var mergedIDs: [String]?
    var mergedInto: [String:String]?
    var deletedIDs: [String]?
    var reductionBlocks: [String:String]?
    var reductionReasons: [String: String]?
    var graphBackup: DreamGraphBackup?
    var restoredAt: Date?
    var reactivatedIDs: [String]?
    var addedTodos = 0
    var newTodoIDs: [UUID]?
    var messageID: String?
    var changedTodos = 0
    var preserved = 0
    var linked = 0
    var trace = DreamTrace()
    var checked = [String]()
    var auditKey: String?
    var held: Int?
    // Earlier single-page receipts predate these optional fields.
    var finalPage: Bool?
    var pageIndex: Int?
    var pageCount: Int?
    var pageKey: String?
    // Reconstruct a split day after interruption even if memory size has changed.
    var splitAncestors: [String]?
    var count: Int { sources.values.reduce(0, +) }
}

struct DreamStamp: Codable {
    var at: Date
    var signature: String
    var source: String? = nil
    // Absent for the first version and checkpoints written before revision tracking.
    var revision: Int?
    static func signature(_ r: DreamEvidence) -> String {
        let content = "\(r.date.timeIntervalSince1970)\u{0}\(r.title)\u{0}\(r.text)\u{0}\(String(describing:r.mine))"
        return DreamInputs.hex(SHA256.hash(data:Data(content.utf8)).prefix(10))
    }
}
struct DreamHistory: Codable {
    var firstBatches:[FirstBatchReceipt]?
    var entries = [DreamEntry]()
    var messages = [DreamMessage]()
    var seen = [String: DreamStamp]()
    var cursor: Date?
    var manualAnchor: Date?
    var manualOnly: Bool?
    var lastLocalOrganize: Date?
    var intervalMinutes: Int?
    var softDeadlineMinutes: Int?
    var verifiedCards: [String: String]?
    var reviewCoverage: [String: DailyReviewCoverage]?
    var backgroundQueue: [DreamDeferredItem]?
    var backgroundRuns: [Date]?
    var lastScanStartPending: Int?
    var lastScanEndPending: Int?
    var deltaModeEnabled: Bool?
    var usesDeltaMode: Bool { deltaModeEnabled ?? true }
    var attentionCursor: UUID?
    var attention: [DreamAttention]?
    var initialStart: Date?
    var recordingRevision:String?
    var lastScan: Date?
    var scanCounts = [String: Int]()
    var scanMissing = [String]()
    var dailyRevisions = [String: UUID]()
    var nextDaily: Date?
    var pendingDays: Set<Date>?
    // A day can receive another correction while its recording is unavailable.
    // Keep the recording obligation across the independent daily/review pass.
    enum RecordingWork: String, Codable { case waiting, otherChanges }
    var pendingRecordings: [Date: RecordingWork]?

    mutating func enqueueLate(_ rows: [DreamEvidence]) {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.date) }
        if pendingRecordings == nil { pendingRecordings = [:] }
        for (day, events) in groups {
            let outstanding = pendingRecordings?[day]
            let hasRecording = outstanding != nil || events.contains { $0.source == "just-press-record" }
            if hasRecording {
                // A note may precede, follow or share a page with the recording.
                let separate = outstanding == .otherChanges ||
                    (outstanding == nil && pendingDays?.contains(day) == true) ||
                    events.contains { $0.source != "just-press-record" }
                pendingRecordings?[day] = separate ? .otherChanges : .waiting
            }
        }
        pendingDays = (pendingDays ?? []).union(groups.keys)
    }

    mutating func finishDay(_ day: Date, deferringRecording: Bool) {
        if deferringRecording {
            pendingRecordings?[day] = .waiting
        } else {
            pendingDays?.remove(day)
            pendingRecordings?.removeValue(forKey: day)
        }
    }
    var pendingWeeks: Set<Date>?
    var heldRefs: Set<String>?
    mutating func hold(_ rows: [DreamEvidence]) {
        heldRefs = (heldRefs ?? []).union(rows.map(\.ref))
    }
    func held(_ row: DreamEvidence) -> Bool {
        guard let refs = heldRefs else { return false }
        return refs.contains(row.ref) || row.pairedRef.map(refs.contains) == true
    }
    func excludesTodo(_ id: UUID) -> Bool {
        guard let refs = heldRefs, !refs.isEmpty else { return false }
        return refs.contains(DreamInputs.reference("todos", id.uuidString))
            || refs.contains(DreamInputs.reference("todos", id.uuidString + ":done"))
    }
    var feedback = [String: String]()
    var lastError: String?
    var retry: DreamRetry?
    var pendingCount: Int?
    var indexedCount: Int?
    /// Multi-wave covered character spans per source ref: ref -> [[start, end], ...].
    var coveredSpans: [String: [[Int]]]? = nil
    /// Surviving co-exposed source refs queued for collateral repair after source revocation (V4.0 repair_queue).
    var repairQueue: [String]? = nil
    // Only opaque version-bound references survive revocation. A provider
    // refusal (heldRefs) is neither a tombstone nor permission to retry.
    var revokedRefs: Set<String>? = nil
    var materialLengths: [String: Int]? = nil

    static func bare(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.wholeMatch(of: #/(?:[a-z0-9-]+#)?[0-9a-f]{24}/#) != nil else { return nil }
        return String(value.suffix(24))
    }

    var blockedRefs: Set<String> {
        (heldRefs ?? []).union(suspendedRefs ?? []).union(revokedRefs ?? []).union(repairQueue ?? [])
    }

    /// Imported content stays outside generic model inputs, even after
    /// study. A deliberate lookup uses blocksRead plus the bound revision.
    var materialSources: Set<String> {
        var refs = Set(materialLengths?.keys.map { $0 } ?? [])
        for (ref, stamp) in seen where stamp.source == MaterialDream.source { refs.insert(ref) }
        return refs
    }

    var automaticExclusions: Set<String> { blockedRefs.union(materialSources) }

    func blocksRead(_ ref: String) -> Bool {
        revokedRefs?.contains(ref) == true || heldRefs?.contains(ref) == true ||
            isSuspended(ref) || repairQueue?.contains(ref) == true
    }
    /// Temporarily suspended source refs (reversible hide, V4.0 suspend_source).
    var suspendedRefs: Set<String>? = nil
    /// Daily digests ("今日综述") keyed by local "yyyy-MM-dd".
    var dailyDigests: [String: DailyMemoryDigest]? = nil
    /// Weekly digests ("周报历史") keyed by Monday "yyyy-MM-dd".
    var weeklyDigests: [String: WeeklyMemoryDigest]? = nil
    /// Fine-grained industry sub-sector syntheses ("行业综述") keyed by sector name.
    var sectorOverviews: [String: IndustrySector]? = nil
    /// Monotonic mutation counter for Dreaming V4.0 runtime guard checks.
    var mutationVersion: Int? = nil

    enum CodingKeys: String, CodingKey {
        case firstBatches, entries, messages, seen, cursor, manualAnchor, manualOnly, lastLocalOrganize
        case intervalMinutes, softDeadlineMinutes, verifiedCards, reviewCoverage
        case backgroundQueue, backgroundRuns, lastScanStartPending, lastScanEndPending
        case deltaModeEnabled, attentionCursor, attention, initialStart
        case recordingRevision, lastScan, scanCounts, scanMissing, dailyRevisions
        case nextDaily, pendingDays, pendingRecordings, pendingWeeks, heldRefs
        case feedback, lastError, retry, pendingCount, indexedCount
        case coveredSpans, repairQueue, suspendedRefs, dailyDigests, weeklyDigests
        case sectorOverviews, mutationVersion, revokedRefs, materialLengths
    }

    static func mergeIntervals(_ spans: [[Int]]) -> [[Int]] {
        let valid: [(Int, Int)] = spans.compactMap { span in
            guard span.count == 2 else { return nil }
            let start = max(0, span[0])
            let end = span[1]
            guard end > start else { return nil }
            return (start, end)
        }
        guard !valid.isEmpty else { return [] }
        let sorted = valid.sorted { lhs, rhs in
            lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 < rhs.0
        }
        var merged: [[Int]] = [[sorted[0].0, sorted[0].1]]
        for (start, end) in sorted.dropFirst() {
            let lastIndex = merged.count - 1
            if start <= merged[lastIndex][1] {
                if end > merged[lastIndex][1] {
                    merged[lastIndex][1] = end
                }
            } else {
                merged.append([start, end])
            }
        }
        return merged
    }

    static func firstUncoveredOffset(spans: [[Int]], totalLength: Int) -> Int? {
        guard totalLength > 0 else { return nil }
        let merged = mergeIntervals(spans)
        var cursor = 0
        for interval in merged {
            let start = interval[0]
            let end = interval[1]
            if start > cursor {
                return cursor < totalLength ? cursor : nil
            }
            if end > cursor {
                cursor = end
            }
            if cursor >= totalLength {
                return nil
            }
        }
        return cursor < totalLength ? cursor : nil
    }

    mutating func recordCoverage(ref: String, spans: [[Int]]) {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let merged = Self.mergeIntervals((coveredSpans?[trimmed] ?? []) + spans)
        guard !merged.isEmpty else { return }
        if coveredSpans == nil { coveredSpans = [:] }
        coveredSpans?[trimmed] = merged
    }

    func coveredIntervals(for ref: String) -> [[Int]] {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return Self.mergeIntervals(coveredSpans?[trimmed] ?? [])
    }

    @discardableResult
    mutating func bumpMutationVersion() -> Int {
        let next = (mutationVersion ?? 0) + 1
        mutationVersion = next
        return next
    }

    mutating func enqueueRepair(_ refs: [String]) {
        var queue = repairQueue ?? []
        var existing = Set(queue)
        var changed = false
        for raw in refs {
            let ref = Self.bare(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ref.isEmpty, existing.insert(ref).inserted else { continue }
            queue.append(ref)
            changed = true
        }
        if changed || (repairQueue == nil && !queue.isEmpty) {
            repairQueue = queue
        }
    }

    mutating func clearRepair(_ refs: Set<String>) {
        let normalized = Set(refs.map { Self.bare($0) ?? $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard !normalized.isEmpty, var queue = repairQueue else { return }
        queue.removeAll { normalized.contains($0) }
        repairQueue = queue
    }

    mutating func setSuspended(_ ref: String, suspended: Bool) {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if suspended {
            if suspendedRefs == nil { suspendedRefs = [] }
            suspendedRefs?.insert(trimmed)
        } else {
            suspendedRefs?.remove(trimmed)
        }
    }

    func isSuspended(_ ref: String) -> Bool {
        let trimmed = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return suspendedRefs?.contains(trimmed) == true
    }

    mutating func upsertDailyDigest(_ digest: DailyMemoryDigest) {
        let key = digest.day.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var copy = digest
        copy.day = key
        if dailyDigests == nil { dailyDigests = [:] }
        dailyDigests?[key] = copy
    }

    mutating func upsertWeeklyDigest(_ digest: WeeklyMemoryDigest) {
        let key = digest.weekStart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var copy = digest
        copy.weekStart = key
        if weeklyDigests == nil { weeklyDigests = [:] }
        weeklyDigests?[key] = copy
    }

    mutating func upsertSectorOverview(_ sector: IndustrySector) {
        let key = sector.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var copy = sector
        copy.name = key
        if sectorOverviews == nil { sectorOverviews = [:] }
        sectorOverviews?[key] = copy
    }
    static func file(_ home: URL) -> URL {
        home.deletingLastPathComponent().appendingPathComponent("dreaming/history-v1.json")
    }
    static func read(_ home: URL) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file(home))) } catch let e
            as CocoaError where e.code == .fileReadNoSuchFile
        { return Self() }
    }
    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
    func save(_ home: URL) throws {
        guard !DreamTransaction.hasPending(home: home) else { throw DreamTransaction.Failure.pending }
        // A suspended task must never overwrite a newer local revocation.
        let saved = try Self.read(home)
        guard (saved.mutationVersion ?? 0) <= (mutationVersion ?? 0),
              (saved.revokedRefs ?? []).isSubset(of: revokedRefs ?? []) else { throw DreamTransaction.Failure.conflict }
        let url = Self.file(home)
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = dir.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        let bytes = try JSONEncoder().encode(self)
        guard fm.createFile(atPath: tmp.path, contents: bytes, attributes: [.posixPermissions: 0o600]),
            try Data(contentsOf: tmp) == bytes, rename(tmp.path, url.path) == 0
        else { throw MemoryTools.Issue.unavailable }
    }
    // A return to a previous value is a new revision. Derive it from the last
    // commit so a retry before installation gets exactly the same ticket.
    func stamp(for row: DreamEvidence) -> DreamStamp {
        let signature = DreamStamp.signature(row)
        let previous = seen[row.ref]
        var revision = previous?.revision
        if let previous, previous.signature != signature { revision = (revision ?? 0) + 1 }
        return DreamStamp(at: row.date, signature: signature, source: row.source, revision: revision)
    }
    mutating func log(_ receipt: DreamEntry, rows: [DreamEvidence]) {
        entries.append(receipt)
        for row in rows {
            seen[row.ref] = stamp(for: row)
        }
        lastError = nil
    }
    func isNew(_ row: DreamEvidence) -> Bool {
        seen[row.ref]?.signature != DreamStamp.signature(row)
    }
    func has(_ stage: DreamStage, day: Date) -> Bool {
        guard
            let last = entries.last(where: {
                $0.stage == stage && Calendar.current.isDate($0.start, inSameDayAs: day)
            })
        else { return false }
        return last.finalPage != false
    }
}

extension DreamHistory {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        firstBatches = try c.decodeIfPresent([FirstBatchReceipt].self, forKey: .firstBatches)
        entries = try c.decodeIfPresent([DreamEntry].self, forKey: .entries) ?? []
        messages = try c.decodeIfPresent([DreamMessage].self, forKey: .messages) ?? []
        seen = try c.decodeIfPresent([String: DreamStamp].self, forKey: .seen) ?? [:]
        cursor = try c.decodeIfPresent(Date.self, forKey: .cursor)
        manualOnly = try c.decodeIfPresent(Bool.self, forKey: .manualOnly)
        lastLocalOrganize = try c.decodeIfPresent(Date.self, forKey: .lastLocalOrganize)
        manualAnchor = try c.decodeIfPresent(Date.self, forKey: .manualAnchor)
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes)
        softDeadlineMinutes = try c.decodeIfPresent(Int.self, forKey: .softDeadlineMinutes)
        verifiedCards = try c.decodeIfPresent([String: String].self, forKey: .verifiedCards)
        reviewCoverage = try c.decodeIfPresent([String: DailyReviewCoverage].self, forKey: .reviewCoverage)
        backgroundQueue = try c.decodeIfPresent([DreamDeferredItem].self, forKey: .backgroundQueue)
        backgroundRuns = try c.decodeIfPresent([Date].self, forKey: .backgroundRuns)
        lastScanStartPending = try c.decodeIfPresent(Int.self, forKey: .lastScanStartPending)
        lastScanEndPending = try c.decodeIfPresent(Int.self, forKey: .lastScanEndPending)
        deltaModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .deltaModeEnabled)
        attentionCursor = try c.decodeIfPresent(UUID.self, forKey: .attentionCursor)
        attention = try c.decodeIfPresent([DreamAttention].self, forKey: .attention)
        initialStart = try c.decodeIfPresent(Date.self, forKey: .initialStart)
        recordingRevision = try c.decodeIfPresent(String.self, forKey: .recordingRevision)
        lastScan = try c.decodeIfPresent(Date.self, forKey: .lastScan)
        scanCounts = try c.decodeIfPresent([String: Int].self, forKey: .scanCounts) ?? [:]
        scanMissing = try c.decodeIfPresent([String].self, forKey: .scanMissing) ?? []
        dailyRevisions = try c.decodeIfPresent([String: UUID].self, forKey: .dailyRevisions) ?? [:]
        nextDaily = try c.decodeIfPresent(Date.self, forKey: .nextDaily)
        pendingDays = try c.decodeIfPresent(Set<Date>.self, forKey: .pendingDays)
        pendingRecordings = try c.decodeIfPresent([Date: RecordingWork].self, forKey: .pendingRecordings)
        pendingWeeks = try c.decodeIfPresent(Set<Date>.self, forKey: .pendingWeeks)
        heldRefs = try c.decodeIfPresent(Set<String>.self, forKey: .heldRefs)
        feedback = try c.decodeIfPresent([String: String].self, forKey: .feedback) ?? [:]
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        retry = try c.decodeIfPresent(DreamRetry.self, forKey: .retry)
        pendingCount = try c.decodeIfPresent(Int.self, forKey: .pendingCount)
        indexedCount = try c.decodeIfPresent(Int.self, forKey: .indexedCount)
        coveredSpans = try c.decodeIfPresent([String: [[Int]]].self, forKey: .coveredSpans)
        repairQueue = try c.decodeIfPresent([String].self, forKey: .repairQueue)?.map { Self.bare($0) ?? $0 }
        revokedRefs = try c.decodeIfPresent(Set<String>.self, forKey: .revokedRefs)
        materialLengths = try c.decodeIfPresent([String: Int].self, forKey: .materialLengths)
        suspendedRefs = try c.decodeIfPresent(Set<String>.self, forKey: .suspendedRefs)
        dailyDigests = try c.decodeIfPresent([String: DailyMemoryDigest].self, forKey: .dailyDigests)
        weeklyDigests = try c.decodeIfPresent([String: WeeklyMemoryDigest].self, forKey: .weeklyDigests)
        sectorOverviews = try c.decodeIfPresent([String: IndustrySector].self, forKey: .sectorOverviews)
        mutationVersion = try c.decodeIfPresent(Int.self, forKey: .mutationVersion)
    }
}

extension DreamInputs {
    /// Merge evidence, keeping the original occurrence and the source cursor separate.
    static func joined(root: URL, sources: Set<String>, start: Date, end: Date, project: URL, sessionRoot: URL? = nil)
        throws -> DreamInputBatch
    {
        var value = try read(root: root, sources: sources, start: start, end: end, project: project)
        if !sources.isDisjoint(with: ["codex", "claude", "orca", "antigravity"]) {
            let extra = try userMessages(
                root: sessionRoot ?? root, sources: sources, start: start, end: end, refs: nil)
            value.rows += extra.rows
            value.rows.sort { $0.date == $1.date ? $0.ref < $1.ref : $0.date < $1.date }
            value.undated.merge(extra.undated, uniquingKeysWith: +)
            value.unavailable = Array(Set(value.unavailable + extra.unavailable)).sorted()
            value.clipped += extra.clipped
        }
        return value
    }
}

/// A replay receipt is local to the profile. Source text is resolved on demand.
struct DreamShowcase: Codable {
    var day: Date
    var updated = Date()
    var initial: Int
    var following: Int
    var windows: Int
    var categories: [String: Int]
    var todos: Int
    var moments: Int
    var links: Int
    var chatID: UUID?
    var recallID: UUID?
    var workChatID: UUID?
    var workID: String?
    var workReply: String?
    var proactiveExample: String?
    var heldCount: Int?
    var verifiedRefs: Int = 0
    var failedRefs: Int = 0
    var errors: [String] = []
    static func file(_ home: URL) -> URL {
        DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("replay-v1.json")
    }
    static func load(_ home: URL) -> Self? {
        guard let data = try? Data(contentsOf: file(home)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    func save(_ home: URL) throws {
        let dest = Self.file(home)
        try JSONEncoder().encode(self).write(to: dest, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
    }
}
