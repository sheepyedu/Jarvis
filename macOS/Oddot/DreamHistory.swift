import Combine
import CryptoKit
import Darwin
import Foundation
import os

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
    // Only successful import revisions and opaque, scope-filtered shard stamps.
    // No chat names, file paths, message text or credentials.
    var importRevisions: [String: String]?
    var wechatTables: [String: String]?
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
    static func file(_ home: URL) -> URL {
        home.deletingLastPathComponent().appendingPathComponent("dreaming/history-v1.json")
    }
    /// The ledger can contain hundreds of thousands of stamps. Keep one decoded
    /// value, shared by the scheduler, status queries and the Dreaming window.
    /// Recheck the file on every read, including after an atomic transaction swap.
    struct FileVersion: Equatable {
        let path: String
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified, modifiedNS, changed, changedNS: Int

        init?(_ url: URL) {
            var s = stat()
            guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
                  access(url.path, R_OK) == 0 else { return nil }
            path = url.path
            device = s.st_dev
            inode = s.st_ino
            size = s.st_size
            modified = s.st_mtimespec.tv_sec
            modifiedNS = s.st_mtimespec.tv_nsec
            changed = s.st_ctimespec.tv_sec
            changedNS = s.st_ctimespec.tv_nsec
        }
    }
    private static let cache = OSAllocatedUnfairLock<(FileVersion, DreamHistory)?>(initialState: nil)

    static func read(_ home: URL) throws -> Self {
        let url = file(home)
        let version = FileVersion(url)
        if let version, let hit = cache.withLock({ $0?.0 == version ? $0?.1 : nil }) { return hit }
        do {
            let decoded = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            if let version, version == FileVersion(url) {
                cache.withLock { $0 = (version, decoded) }
            }
            return decoded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        }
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
        let url = Self.file(home)
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = dir.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        let bytes = try JSONEncoder().encode(self)
        guard fm.createFile(atPath: tmp.path, contents: bytes, attributes: [.posixPermissions: 0o600]),
            try Data(contentsOf: tmp) == bytes
        else { throw MemoryTools.Issue.unavailable }
        let written = FileVersion(tmp)
        guard rename(tmp.path, url.path) == 0 else { throw MemoryTools.Issue.unavailable }
        // Don't associate our value with a concurrent writer's replacement.
        if let written, let installed = FileVersion(url),
           written.device == installed.device, written.inode == installed.inode,
           written.size == installed.size, written.modified == installed.modified,
           written.modifiedNS == installed.modifiedNS {
            Self.cache.withLock { $0 = (installed, self) }
        }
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
