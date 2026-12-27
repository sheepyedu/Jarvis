import Foundation
import SQLite3

/// The connector's own switches remain authoritative. This preference only narrows
/// the activity chart and the hourly totals in the manual briefing preview.
struct ReviewActivitySelection: Equatable, Sendable {
    static let key = "jarvis.review.sources.v1"
    static let standard = "browser,messages,whatsapp,github"
    static let ids = [
        "browser", "messages", "whatsapp", "github", "feishu", "wechat", "x",
        "gmail", "imap", "eml", "calendar", "notion", "usage",
        "zoom", "tencent-meeting", "codex", "claude", "antigravity", "orca", "jarvis-pulse", "just-press-record",
    ] + ExtraSource.all.map(\.id)
    var sources: Set<String>

    init(_ stored: String) {
        sources = Set(stored.split(separator: ",").map(String.init)).filter { Self.ids.contains($0) || ConnectorAccount($0) != nil }
    }

    func allSelected(in items:[ConnectorInfo])->Bool {
        let ids=Set(items.map(\.id)).filter { Self.ids.contains($0) || ConnectorAccount($0) != nil }
        return !ids.isEmpty && ids.isSubset(of:sources)
    }

    mutating func selectAll(_ value:Bool, in items:[ConnectorInfo]) {
        let ids=Set(items.map(\.id)).filter { Self.ids.contains($0) || ConnectorAccount($0) != nil }
        if value {sources.formUnion(ids)} else {sources.subtract(ids)}
    }

    static func ordered(_ selected: Set<String>) -> [String] {
        ids.filter(selected.contains) + selected.filter { ConnectorAccount($0) != nil }.sorted()
    }
    var stored: String { Self.ordered(sources).joined(separator: ",") }

    func enabled(in items: [ConnectorInfo]) -> Set<String> {
        Set(items.filter { item in
            item.enabled && (item.id != "wechat" || (item.wechatPackage != nil && item.wechatDreaming))
        }.map(\.id)).intersection(sources).filter { Self.ids.contains($0) || ConnectorAccount($0) != nil }
    }

    func readable(in items: [ConnectorInfo]) -> Set<String> {
        enabled(in: items).subtracting(items.filter(\.issue).map(\.id))
    }
}

struct DaySignal: Identifiable, Sendable, Equatable {
    let id: String
    let hours: [Int]
    var count: Int { hours.reduce(0, +) }

    func title(_ english: Bool) -> String { Self.title(id, english: english) }

    static func title(_ id: String, english en: Bool) -> String {
        if let info = ConnectorAccount(id)?.info { return info.title(en) }
        if id=="wechat-export" {return en ? "WeChat export":"微信收发 · 导出"}
        if let provider = ExtraSource.info(id) { return en ? provider.en:provider.zh }
        return switch id {
        case "browser": en ? "Web visits" : "浏览器访问"
        case "jarvis-pulse": en ? "Jarvis Pulse dialogue" : "Jarvis Pulse 对话"
        case "just-press-record": en ? "Recorded dialogue" : "录音对话"
        case "messages": en ? "Messages" : "信息收发"
        case "whatsapp": en ? "WhatsApp" : "WhatsApp收发"
        case "wechat": en ? "WeChat" : "微信收发"
        case "github": en ? "My GitHub events" : "我的 GitHub 动态"
        case "feishu": en ? "Feishu" : "飞书收发"
        case "x": en ? "X activity" : "X 动态"
        case "gmail": en ? "Gmail messages" : "Gmail 邮件"
        case "imap": en ? "IMAP messages" : "其他邮箱邮件"
        case "eml": en ? "Mail files" : "本地邮件"
        case "calendar": en ? "Calendar starts" : "日程开始"
        case "notion": en ? "Notion pages" : "Notion 页面"
        case "usage": en ? "App sessions" : "应用前台时段"
        case "zoom": en ? "Zoom records" : "Zoom 记录"
        case "tencent-meeting": en ? "Tencent Meeting" : "腾讯会议记录"
        case "codex": en ? "Codex updates" : "Codex 会话更新"
        case "claude": en ? "Claude updates" : "Claude 会话更新"
        case "antigravity": en ? "Antigravity updates" : "Antigravity 会话更新"
        case "orca": en ? "Orca updates" : "Orca 会话更新"
        default: id
        }
    }

    static func basis(_ id: String, english en: Bool) -> String {
        let id = ConnectorAccount.provider(id)
        if id=="wechat-export" {return en ? "Sent and received text in the selected export":"导出文件中收发的文字消息"}
        if let provider = ExtraSource.info(id) { return en ? provider.english:provider.scope }
        return switch id {
        case "browser": en ? "Visits on this Mac" : "本机浏览记录"
        case "jarvis-pulse": en ? "Timestamped utterances from Jarvis Pulse speech clips" : "Jarvis Pulse 人声交流片段中的带时间对话句数"
        case "just-press-record": en ? "Timestamped utterances from completed recordings" : "已完成录音中的带时间对话句数"
        case "messages", "whatsapp": en ? "Sent and received text messages" : "收发的文字消息"
        case "wechat": en ? "Sent and received private and group texts" : "私聊和群聊中收发的文字消息"
        case "github": en ? "Your actions in active repositories" : "本人在已启用仓库的活动"
        case "feishu": en ? "Sent and received text and rich text" : "收发的文字和富文本"
        case "x": en ? "Post time or first observation" : "发布时间或扩展首次观察时间"
        case "gmail", "imap", "eml": en ? "Message date, both directions" : "按邮件时间，含收发"
        case "calendar": en ? "Scheduled start, not attendance" : "计划开始时间，无法确认出席"
        case "notion": en ? "Edits observed at sync time" : "每次同步可见的页面更新"
        case "usage": en ? "Start of a foreground interval" : "每段前台使用的开始时间"
        case "zoom", "tencent-meeting": en ? "Timestamped records, not attendance" : "有时间的会议记录，无法确认出席"
        case "codex", "claude", "antigravity", "orca": en ? "Latest update per indexed session" : "每个会话索引的最后更新时间"
        default: ""
        }
    }

    func summary(_ english: Bool) -> String {
        let active = hours.enumerated().compactMap { hour, n in
            n == 0 ? nil : String(format: "%02d:00 × %d", hour, n)
        }.joined(separator: ", ")
        return title(english) + " · \(count) · " + Self.basis(id, english: english)
            + (active.isEmpty ? "" : " (\(active))")
    }

    static func load(
        date: Date, enabled: Set<String>, root: URL = ConnectorBridge.home, calendar: Calendar = .current
    ) -> [DaySignal] {
        guard let interval = calendar.dateInterval(of: .day, for: date) else { return [] }
        var output: [DaySignal] = []
        for id in ReviewActivitySelection.ordered(enabled) {
            if Task.isCancelled { return [] }
            guard let item = try? load(id, root: root, day: interval, calendar: calendar, allowed: enabled) else { continue }
            output.append(item)
        }
        return output
    }

    private static func load(_ id: String, root: URL, day: DateInterval, calendar: Calendar, allowed: Set<String>) throws -> DaySignal {
        if id == "wechat" {
            return DaySignal(id: id, hours: try WeChatSnapshot.messageHours(root: root, day: day, calendar: calendar))
        }
        guard ConnectorAccount(id)?.readable(root) != false, let projection = MemoryTools.projection(id, scopeStart: 3, allowed: allowed) else { throw MemoryTools.Issue.unavailable }
        let directory = projection.file == "local_agents/refs" ? "local_agents" : ConnectorAccount.folder(id)
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(directory + "/paused").path)
        else { throw MemoryTools.Issue.unavailable }
        let bindings = try MemoryTools.scopeValues(id, root: root)
        return try MemoryTools.withCache(root: root, file: projection.file) { database in
            // For a disconnected or expired source, do not report a misleading zero.
            if projection.file.hasSuffix("connectors/records") {
                let id = ConnectorAccount.provider(id)
                let alternate = ["zoom": "zoom-local", "tencent-meeting": "tencent-report"][id] ?? id
                let query = """
                    SELECT 1 FROM state
                    WHERE source IN ('\(id):default','\(alternate):default')
                      AND last_error IS NULL AND last_ok IS NOT NULL LIMIT 1
                    """
                var state: OpaquePointer?
                defer { sqlite3_finalize(state) }
                guard sqlite3_prepare_v2(database, query, -1, &state, nil) == SQLITE_OK,
                    sqlite3_step(state) == SQLITE_ROW
                else { throw MemoryTools.Issue.unavailable }
            }
            let mine = ConnectorAccount.provider(id) == "github" ? " AND mine = 1" : ""
            // The existing fixed projections enforce source/account scope, private flags,
            // deleted messages, disabled repositories and trusted event dates. Only the
            // timestamp is returned to Swift. No message, session file or URL is opened.
            let sql = """
                WITH scoped(k, ms, mine, title, body) AS (\(MemoryTools.timelineSQL(id, projection.sql, database)))
                SELECT ms FROM scoped WHERE ms >= ?1 AND ms < ?2 \(mine)
                """
            var handle: OpaquePointer?
            defer { sqlite3_finalize(handle) }
            guard sqlite3_prepare_v2(database, sql, -1, &handle, nil) == SQLITE_OK, let statement = handle,
                sqlite3_stmt_readonly(statement) == 1,
                sqlite3_bind_int64(statement, 1, Int64(day.start.timeIntervalSince1970 * 1000)) == SQLITE_OK,
                sqlite3_bind_int64(statement, 2, Int64(day.end.timeIntervalSince1970 * 1000)) == SQLITE_OK
            else { throw MemoryTools.Issue.unavailable }
            for (index, value) in bindings.enumerated() {
                guard
                    sqlite3_bind_text(
                        statement, Int32(index + 3), value, -1,
                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
                else {
                    throw MemoryTools.Issue.unavailable
                }
            }
            var counts = [Int](repeating: 0, count: 24)
            while true {
                try Task.checkCancellation()
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER else { continue }
                    let stamp = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)) / 1000)
                    let hour = calendar.component(.hour, from: stamp)
                    if counts.indices.contains(hour) { counts[hour] += 1 }
                case SQLITE_DONE: return DaySignal(id: id, hours: counts)
                default: throw MemoryTools.Issue.unavailable
                }
            }
        }
    }
}
