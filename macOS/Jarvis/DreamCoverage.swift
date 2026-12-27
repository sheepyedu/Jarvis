import Foundation

enum SourceCoverageStatus: String, Codable, Sendable {
    case complete, empty, partial, unavailable, revoked, deleted
}

struct SourceCoverageSnapshot: Codable, Equatable, Sendable {
    let source: String
    let status: SourceCoverageStatus
    let count: Int
    let windowStart: Date
    let windowEnd: Date
    let note: String?
}

struct BriefingSectionDependency: Codable, Equatable, Sendable {
    let heading: String
    let sources: [String]
    let refs: [String]
    let verifiedAt: Date
}

struct DailyReviewCoverage: Codable, Equatable, Sendable {
    var sources: [String: SourceCoverageSnapshot]
    var sections: [BriefingSectionDependency]
    var asOf: Date
}

enum DreamCoverageBuilder {
    static func summarize(
        sources: Set<String>, batch: DreamInputBatch, start: Date, end: Date,
        previous: [String: SourceCoverageSnapshot]?
    ) -> [SourceCoverageSnapshot] {
        var counts = [String: Int]()
        var excerpts = Set<String>()
        for row in batch.rows where start <= row.date && row.date < end {
            counts[row.source, default: 0] += 1
            if row.text.hasSuffix(" [节选]") { excerpts.insert(row.source) }
        }
        let missing = Set(batch.unavailable)
        // Desktop activity can be included automatically, outside the connector selection.
        let closed = end <= Date()
        return sources.union(counts.keys).union(missing).sorted().map { source in
            let count = counts[source, default: 0]
            let status: SourceCoverageStatus
            var note: String?
            if missing.contains(source) {
                status = .unavailable
            } else if count == 0 {
                status = .empty
            } else if batch.clipped > 0 || excerpts.contains(source) {
                // The clipping counter belongs to the whole batch, not to a single source.
                status = .partial
                note = excerpts.contains(source) ? "truncated" : "batch_clipped_\(batch.clipped)"
            } else {
                status = .complete
            }
            if count == 0, closed, let prior = previous?[source], prior.count > 0,
                prior.windowStart == start, prior.windowEnd == end {
                note = "sudden_drop_from_\(prior.count)"
            }
            return SourceCoverageSnapshot(source: source, status: status, count: count,
                                          windowStart: start, windowEnd: end, note: note)
        }
    }

    static func hasDegradation(current: [SourceCoverageSnapshot], previous: DailyReviewCoverage?) -> [String] {
        guard let previous else { return [] }
        let now = Date()
        var degraded = Set<String>()
        for snapshot in current {
            guard let prior = previous.sources[snapshot.source], prior.status == .complete, prior.count > 0 else {
                continue
            }
            let dropped = snapshot.count == 0 && snapshot.status != .deleted && snapshot.windowEnd <= now
                && snapshot.windowStart == prior.windowStart && snapshot.windowEnd == prior.windowEnd
            if dropped || snapshot.status == .unavailable || snapshot.status == .revoked {
                degraded.insert(snapshot.source)
            }
        }
        return degraded.sorted()
    }

    static func formatForPrompt(_ snapshots: [SourceCoverageSnapshot]) -> String {
        guard !snapshots.isEmpty else { return "来源覆盖未知。" }
        let labels: [(SourceCoverageStatus, String)] = [
            (.complete, "完整"), (.empty, "窗口内无记录"), (.partial, "部分可见"),
            (.unavailable, "暂不可用"), (.revoked, "授权已撤回"), (.deleted, "已删除"),
        ]
        let grouped = Dictionary(grouping: snapshots, by: \.status)
        let summary = labels.compactMap { status, label -> String? in
            guard let group = grouped[status] else { return nil }
            let values = group.sorted { $0.source < $1.source }.map { item in
                let note = item.note.map { "，" + $0 } ?? ""
                return "\(item.source)(\(item.count)\(note))"
            }
            return "\(label) [\(status.rawValue)] " + values.joined(separator: "、")
        }
        return summary.joined(separator: "；") + "。暂缺、截断或骤降不能作为事实消失的证据。"
    }
}
