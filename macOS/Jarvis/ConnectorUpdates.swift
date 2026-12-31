import Foundation

/// A local digest or a status-only marker. No record text, titles, URLs, chat names,
/// session IDs or file paths enter these values.
struct ConnectorUpdate: Identifiable, Equatable, Sendable {
    enum State: Sendable { case activity, quiet, waiting, disabled, paused, issue }
    let id: String
    let date: Date?
    let zhName: String
    let enName: String
    let zh: String
    let en: String
    let state: State
    var hasDigest: Bool { state == .activity }
    var isMuted: Bool { state == .disabled || state == .paused }

    init(_ item: ConnectorInfo, at date: Date?, _ zh: String, _ en: String, state: State = .activity) {
        self.id = item.id
        self.date = date
        self.state = state
        zhName = item.zh
        enName = item.en
        self.zh = zh
        self.en = en
    }
    func name(_ english: Bool) -> String { english ? enName : zhName }
    func summary(_ english: Bool) -> String { english ? en : zh }
    func moment(_ english: Bool) -> String {
        guard let date else { return english ? "Connected" : "已连接" }
        let stamp = date.formatted(
            Date.FormatStyle().month(.abbreviated).day().hour().minute()
                .locale(Locale(identifier: english ? "en_US" : "zh_CN")))
        return (english ? "Synced " : "同步于 ") + stamp
    }
    static let window: TimeInterval = 24 * 3600
}

extension ConnectorHub {
    /// Project the actual apps, not the grouped helper card or only today's updates.
    /// No I/O here. The hub refreshes the two snapshots outside the animation loop.
    var homeOrbit: [ConnectorUpdate] { ConnectorUpdate.orbit(items, recent: recent) }
}

extension ConnectorUpdate {
    private static let rank = Dictionary(
        ConnectorInfo.catalog.enumerated().map { ($0.element.id, $0.offset) },
        uniquingKeysWith: min)

    static func orbit(_ items: [ConnectorInfo], recent: [Self], now: Date = Date()) -> [Self] {
        // Keep a slot for each connected source, even if paused or never synced.
        // In case of duplicate metadata, a blocked row must win over a stale enabled one.
        var connected = [String: ConnectorInfo](minimumCapacity: items.count)
        for item in items where item.connected {
            if var row = connected[item.id] {
                row.selected = row.selected && item.selected
                row.paused = row.paused || item.paused
                row.issue = row.issue || item.issue || row.lastSync != item.lastSync
                connected[item.id] = row
            } else {
                connected[item.id] = item
            }
        }
        let since = now.addingTimeInterval(-window)
        var digests = [String: Self](minimumCapacity: recent.count)
        for update in recent where update.hasDigest {
            // Refreshing receipts and computing summaries are asynchronous. Never put
            // the previous receipt's summary on a source that changed in between.
            guard let item = connected[update.id], item.enabled, !item.issue,
                let date = update.date, date == item.lastSync, date >= since, date <= now
            else { continue }
            digests[update.id] = update
        }
        return connected.values.map { item -> Self in
            if !item.selected {
                return Self(item, at: nil, "未在 MemoraX Work 中启用。", "Off in MemoraX Work.", state: .disabled)
            }
            if item.paused {
                return Self(item, at: nil, "同步已暂停。", "Sync is paused.", state: .paused)
            }
            let validDate = item.lastSync.flatMap { $0.timeIntervalSince1970 > 0 && $0 <= now ? $0 : nil }
            if item.issue || (item.lastSync != nil && validDate == nil) {
                return Self(
                    item, at: validDate, "请在连接器中检查同步状态。", "Check sync status in Connectors.", state: .issue)
            }
            guard let validDate else {
                return Self(item, at: nil, "等待首次同步。", "Waiting for the first sync.", state: .waiting)
            }
            if let digest = digests[item.id] { return digest }
            return Self(
                item, at: validDate, "近 24 小时暂无可显示的摘要。",
                "No summary available for the past 24 hours.", state: .quiet)
        }.sorted {
            // Imported sources have no built-in rank. Use IDs to prevent a time,
            // language or file-order change from moving icons around the ring.
            (rank[$0.id] ?? Int.max, $0.id) < (rank[$1.id] ?? Int.max, $1.id)
        }
    }
}

extension ConnectorBridge {
    /// Called off the main actor on the same cadence as the local connector status check.
    static func updates(_ items: [ConnectorInfo], now: Date = Date(), root: URL = home) -> [ConnectorUpdate] {
        let since = now.addingTimeInterval(-ConnectorUpdate.window)
        let a = Int64(since.timeIntervalSince1970 * 1000)
        let b = Int64(now.timeIntervalSince1970 * 1000)
        let window = "BETWEEN \(a) AND \(b)"
        var output: [ConnectorUpdate] = []
        for item in items {
            guard item.enabled, !item.issue, let date = item.lastSync, date >= since, date <= now else { continue }
            let slot = ConnectorAccount(item.id)
            guard slot?.safe(root) != false else { continue }
            let profile = slot?.directory(root) ?? root
            func totals(_ file: String, _ sql: String) -> [Int]? {
                guard let result = rows(profile.appendingPathComponent(file + ".sqlite3"), sql).first else { return nil }
                return result.map { Int($0) ?? 0 }
            }
            func add(_ zh: String, _ en: String) {
                output.append(ConnectorUpdate(item, at: date, zh, en))
            }
            func statusInt(_ key: String) -> Int {
                let state = statusFile(profile.appendingPathComponent(item.provider + "/status.json"))
                guard let t = timestamp(state["last_ok"] ?? state["time"]), abs(date.timeIntervalSince(t)) < 1 else {
                    return 0
                }
                return max(0, state[key] as? Int ?? 0)
            }
            if let count = item.local?.count {
                add("本机快照含 \(count) 条记录。", "Local snapshot · \(count) records.")
                continue
            }
            switch item.provider {
            case "wechat":
                let n = statusInt("sessions")
                if n > 0 {
                    add("已刷新本机微信快照，共 \(n) 个会话。", "Local WeChat snapshot · \(n) chats.")
                } else {
                    add("已刷新本机微信快照。", "Local WeChat snapshot refreshed.")
                }
            case "feishu":
                let n = statusInt("new")
                if n > 0 {
                    add("本次同步净增 \(n) 条消息。", "Latest sync · net increase of \(n) messages.")
                } else if let data = totals(
                    "feishu/messages",
                    "SELECT COUNT(*),COUNT(DISTINCT m.chat) FROM messages m JOIN chats c ON m.chat=c.id WHERE c.active=1 AND m.deleted=0 AND m.kind!='system' AND m.ts \(window)"
                ), data[0] > 0 {
                    add(
                        "近 24 小时，\(data[1]) 个会话有 \(data[0]) 条消息。",
                        "Last 24h · \(data[0]) messages across \(data[1]) chats.")
                }
            case "just-press-record", "jarvis-pulse":
                let completed = statusInt("completed"), lines = statusInt("lines")
                if completed > 0 {
                    add("已听取 \(completed) 份录音，保留 \(lines) 句对话。", "Processed \(completed) recordings · \(lines) utterances.")
                }
            case "messages", "whatsapp":
                let n = statusInt("changed_or_new")
                if n > 0 {
                    add("本次同步新增或更新了 \(n) 条消息。", "Latest sync · \(n) new or updated messages.")
                } else if let data = totals(
                    item.provider + "/events", "SELECT COUNT(*),SUM(mine=1) FROM events WHERE ts \(window)"), data[0] > 0
                {
                    add(
                        "近 24 小时共 \(data[0]) 条消息，其中我发出 \(data[1]) 条。",
                        "Last 24h · \(data[0]) messages, \(data[1]) from me.")
                }
            case "browser":
                if let data = totals(
                    "browser/visits",
                    "SELECT COUNT(*),COUNT(DISTINCT host), SUM(kind IN ('paper','research')), SUM(kind IN ('code','docs')) FROM visits WHERE ts \(window)"
                ),
                    data[0] > 0
                {
                    if data[2] + data[3] > 0 {
                        add(
                            "近 24 小时访问 \(data[1]) 个站点，研究与论文 \(data[2]) 次，代码与文档 \(data[3]) 次。",
                            "Last 24h · \(data[1]) sites, \(data[2]) research visits and \(data[3]) code or docs visits."
                        )
                    } else {
                        add(
                            "近 24 小时访问了 \(data[1]) 个站点，共 \(data[0]) 条记录。",
                            "Last 24h · \(data[0]) visits across \(data[1]) sites.")
                    }
                }
            case "github":
                let n = statusInt("changed_or_new")
                if n > 0 {
                    add("本次同步有 \(n) 条新增或变更的仓库动态。", "Latest sync · \(n) new or changed repository events.")
                } else if let data = totals(
                    "github/events",
                    "SELECT COUNT(*),COUNT(DISTINCT repo) FROM events e JOIN repos r ON e.repo=r.id WHERE r.active=1 AND e.ts \(window)"
                ), data[0] > 0 {
                    add(
                        "近 24 小时，\(data[1]) 个仓库有 \(data[0]) 条动态。",
                        "Last 24h · \(data[0]) events in \(data[1]) repositories.")
                }
            case "codex":
                if let data = totals(
                    "codex/refs", "SELECT COUNT(*) FROM threads WHERE host='local' AND updated \(window)"),
                    data[0] > 0
                {
                    add("近 24 小时有 \(data[0]) 个本地对话线程更新。", "Last 24h · \(data[0]) local conversation threads updated.")
                }
            case "codex-remote":
                if let activity = try? DreamRemoteCodexInputs.activity(
                    root: root, since: now.addingTimeInterval(-86_400), now: now),
                    activity.messages > 0
                {
                    add(
                        "近 24 小时同步 \(activity.threads) 个远端线程、\(activity.messages) 条已过滤消息。",
                        "Last 24h · \(activity.messages) filtered messages across \(activity.threads) remote threads.")
                }
            case "orca", "claude", "antigravity":
                if let data = totals(
                    "local_agents/refs", "SELECT COUNT(*) FROM refs WHERE kind='\(item.id)' AND updated \(window)"),
                    data[0] > 0
                {
                    add("近 24 小时有 \(data[0]) 条本机工作记录更新。", "Last 24h · \(data[0]) local work records updated.")
                }
            case "x":
                let cfg = statusFile(root.appendingPathComponent("x/settings.json"))
                if let count = cfg["archive_count"] as? Int, let saved = timestamp(cfg["archive_at"]),
                   abs(saved.timeIntervalSince(date)) < 1 {
                    add("最近一次导入 X 存档，读取 \(count) 条记录。", "Latest X archive · \(count) records read.")
                } else if let data = totals(
                    "x/events",
                    "SELECT SUM(n),SUM(CASE WHEN category='bookmark' THEN n ELSE 0 END) FROM observations WHERE at=\(Int64((date.timeIntervalSince1970 * 1000).rounded()))"
                ), data[0] > 0 {
                    add(
                        "最近一次回传包含 \(data[0]) 条记录，书签 \(data[1]) 条。",
                        "Latest batch · \(data[0]) records including \(data[1]) bookmarks.")
                }
            default:
                // Snapshot stores replace their contents atomically; counts are never deltas.
                let types: [String: (String, String, String)] = [
                    "gmail": ("'gmail:default'", "封邮件", "emails"),
                    "imap": ("'imap:default'", "封 IMAP 邮件", "IMAP messages"),
                    "eml": ("'eml:default'", "封本地邮件", "imported emails"),
                    "notion": ("'notion:default'", "条共享内容", "shared items"),
                    "usage": ("'usage:default'", "条应用使用记录", "app activity records"),
                    "calendar": ("'calendar:default'", "条日程记录", "calendar entries"),
                    "zoom": ("'zoom:default','zoom-local:default'", "条会议相关记录", "meeting records"),
                    "tencent-meeting": (
                        "'tencent-meeting:default','tencent-report:default'", "条会议相关记录", "meeting records"
                    ),
                ]
                guard let (keys, unit, label) = types[item.provider] else { continue }
                let from =
                    " FROM records r JOIN state s USING(source) WHERE source IN (\(keys)) AND s.last_error IS NULL AND strftime('%s',s.last_ok)+0 BETWEEN \(a/1000) AND \(b/1000)"
                    + MemoryTools.meetingFilter(item.id, allowed: Set(items.filter { $0.enabled && !$0.issue }.map(\.id)))
                let field: String
                switch item.provider {
                case "gmail", "imap", "eml":
                    field =
                        "SUM(CASE WHEN json_valid(payload) THEN COALESCE(json_array_length(payload,'$.meta.attachments'),0)>0 ELSE 0 END)"
                case "calendar":
                    field =
                        "SUM(CASE WHEN json_valid(payload) THEN json_extract(payload,'$.meta.recurring')=1 ELSE 0 END)"
                case "usage":
                    field =
                        "COUNT(DISTINCT CASE WHEN json_valid(payload) THEN json_extract(payload,'$.meta.bundle_id') END)"
                default: field = "0"
                }
                let counts =
                    totals("connectors/records", "SELECT COUNT(*), " + field + from)
                    ?? totals("connectors/records", "SELECT COUNT(*),0" + from)
                guard let data = counts, data[0] > 0 else { continue }
                if data[1] > 0 && item.id == "calendar" {
                    add(
                        "快照含 \(data[0]) 条日程，其中 \(data[1]) 条为重复日程。",
                        "Snapshot · \(data[0]) events, \(data[1]) recurring.")
                } else if data[1] > 0 && item.id == "usage" {
                    add(
                        "快照覆盖 \(data[1]) 款应用，共 \(data[0]) 条前台使用记录。",
                        "Snapshot · \(data[0]) foreground sessions across \(data[1]) apps.")
                } else if data[1] > 0 {
                    add(
                        "快照含 \(data[0]) \(unit)，其中 \(data[1]) 封带有附件。",
                        "Snapshot · \(data[0]) \(label), \(data[1]) with attachments.")
                } else {
                    add("最近同步的快照含 \(data[0]) \(unit)。", "Latest snapshot · \(data[0]) \(label).")
                }
            }
        }
        return output.sorted {
            $0.date == $1.date ? $0.id < $1.id : ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
    }
}
