import Combine
import Foundation
import SQLite3
import Synchronization

/// The original source keeps its ID, database and Keychain bindings. Additional IDs
/// are stable across restarts and never depend on email addresses or display names.
struct ConnectorAccount: Hashable, Sendable {
    static let providers = Set(["notion", "feishu", "github", "gmail"])
    let provider: String
    let number: Int
    let id: String

    init?(_ id: String) {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "account", Self.providers.contains(String(parts[1])),
              let n = Int(parts[2]), (2...999_999_999).contains(n), String(n) == parts[2] else { return nil }
        self.id = id
        provider = String(parts[1])
        number = n
    }

    var batch: Bool { provider == "github" || provider == "feishu" }
    var relative: String { "Accounts/" + id }
    func directory(_ root: URL) -> URL { root.appendingPathComponent(relative) }
    static func provider(_ id: String) -> String { Self(id)?.provider ?? id }
    static func folder(_ id: String) -> String {
        guard let slot = Self(id) else { return id }
        return slot.relative + "/" + slot.provider
    }
    static func arguments(_ id: String, _ mode: String) -> [String] {
        ["--connector"] + (Self(id) == nil ? [] : ["--account", id]) + [mode]
    }
    static func guide(_ value: String, source: String) -> String {
        guard let slot = Self(source) else { return value }
        return value.replacingOccurrences(of: "--connector --cli", with: "--connector --account \(source) --cli")
            .replacingOccurrences(of: "- id · `\(slot.provider)`", with: "- id · `\(source)`")
    }
    func label(_ item: ConnectorInfo, adding: Bool) -> ConnectorInfo {
        var result = item
        result.id = id
        result.zh = adding ? (provider == "feishu" ? "其他飞书账号" : "其他 \(item.zh) 账号") : "\(item.zh) · 账号 \(number)"
        result.en = adding ? "Another \(item.en) account" : "\(item.en) · Account \(number)"
        return result
    }
    var info: ConnectorInfo? {
        ConnectorInfo.catalog.first { $0.id == provider }.map { label($0, adding: false) }
    }
    func readable(_ root: URL) -> Bool {
        guard safe(root), let rules = try? ConnectorTiming.load(root), rules[id]?.enabled != false else { return false }
        let dir = directory(root)
        let folder = dir.appendingPathComponent(provider)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.appendingPathComponent("paused").path) else { return false }
        if provider == "github" || provider == "feishu" {
            guard fm.fileExists(atPath: folder.appendingPathComponent("settings.json").path) else { return false }
            if !fm.fileExists(atPath: folder.appendingPathComponent("use-token").path) {
                return provider != "feishu" || !fm.fileExists(atPath: folder.appendingPathComponent("cli-disconnected").path)
            }
        }
        return ConnectorBridge.binding(dir, provider, legacy: false)
    }
    func safe(_ root: URL) -> Bool {
        let dir = directory(root)
        let paths = [root.appendingPathComponent("Accounts"), dir, dir.appendingPathComponent(provider),
                     dir.appendingPathComponent("connectors"), dir.appendingPathComponent("connectors/connections")]
        let files = ["connectors/records.sqlite3", "connectors/connections/" + provider + ":default.ref",
                     provider + "/settings.json", provider + "/status.json", provider + "/messages.sqlite3",
                     provider + "/global-cli.json", provider + "/cli-disconnected",
                     provider + "/events.sqlite3"].map { dir.appendingPathComponent($0) }
        return (paths + files).allSatisfy { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }
    }
}

/// The library state is metadata, never an assertion that a live provider token is still valid.
struct ConnectorInfo: Identifiable, Sendable {
    fileprivate(set) var id: String
    fileprivate(set) var zh, en: String
    var provider: String { ConnectorAccount.provider(id) }
    var zhScope, enScope: String
    var local: LocalConnector?
    var connected = false
    var awaitingSelection = false
    // A global CLI binding can import files before a chat range exists.
    var feishuImportOnly = false
    var paused = false
    var issue = false
    var backgroundFailure:String?
    var readFailure: ConnectorReadFailure?
    var selected = true
    var scheduled = false
    var timing = ConnectorTiming()
    var legacySchedule = false
    var lastSync: Date?
    var codexIndex: (threads: Int, history: Int)?

    func codexSummary(_ english: Bool) -> String? {
        guard let count = codexIndex else { return nil }
        if count.threads == 0 {
            return english
                ? "No threads in the local index. Check Codex history and filters, then sync again."
                : "本机索引没有会话。请检查 Codex 本机历史和过滤规则，再次同步。"
        }
        let summary = english
            ? "\(count.threads) indexed · \(count.history) main threads with local text history"
            : "已索引 \(count.threads) 条会话，其中 \(count.history) 条主会话有本机正文索引"
        return summary + (english
            ? ". Sync stores references only. Dreaming processes authorized history separately."
            : "。同步只保存索引，记忆整理另按授权读取。")
    }

    struct RemoteCodexStatus: Sendable {
        let lastSync: Date?
        let failed: Bool
    }
    var remoteCodexServers: [String: RemoteCodexStatus] = [:]
    var wechatPackage: WeChatPackage?
    var wechatCounts: (chats: Int, messages: Int)?
    var wechatError: String?
    var wechatLatest: Date?
    var wechatDreaming = false
    var dreamEnabled: Bool { enabled && (id != "wechat" || (wechatDreaming && wechatPackage != nil && !issue)) }
    var skippedRecordings=0
    var recordingInterrupted = false
    var recordingRunning = false
    var localMeetingSync: Date?
    var localMeetingAccount: String?
    var zoomLocalCalendar = false
    var zoomLocalActivity = false
    var zoomDays: Int?
    var zoomChat = false
    var tencentActivity = false
    var tencentCalendar = false
    var enabled: Bool { connected && !feishuImportOnly && selected && !paused && (id != "orca" || timing.orcaLink == true) }
    func title(_ english: Bool) -> String { english ? en : zh }
    func scope(_ english: Bool) -> String { english ? enScope : zhScope }
    init(_ id: String, _ zh: String, _ en: String, _ zhScope: String, _ enScope: String) {
        self.id = id
        self.zh = zh
        self.en = en
        self.zhScope = zhScope
        self.enScope = enScope
    }

    // Source IDs remain stable for tracking, app activity and the user's individual switches.
    static let managedSources = Set(catalog.map(\.id))
    // Internal destination for shared schedule and permissions, never a data source.
    static let syncSettings = ConnectorInfo(
        "jarvis", "同步与权限", "Sync & permissions",
        "仅同步你选择的来源", "Sync only the sources you choose")
    static var helper: URL { Bundle.main.bundleURL }
    static var helperInstalled: Bool { ConnectorRuntime.installed }

    static let wechat = ConnectorInfo("wechat", "微信", "WeChat", "已导入 · 本机只读", "Imported · Local read only")
    static let catalog: [Self] = [
        .init("feishu", "飞书", "Feishu", "私聊与群聊", "Direct & group messages"),
        .init("notion", "Notion", "Notion", "共享页面", "Shared pages"),
        .init("gmail", "Gmail", "Gmail", "邮件 · 只读", "Mail · Read only"),
        .init("calendar", "日历", "Calendar", "日程与邀请", "Events & invitations"),
        .init("github", "GitHub", "GitHub", "仓库与评审", "Repositories & reviews"),
        .init("jarvis-pulse", "MemoraX Work · Apple Watch 同步", "MemoraX Work · Apple Watch Sync", "Apple Watch 交流录音与待办 · iCloud", "Apple Watch dialogue audio & to-dos · iCloud"),
        .init("just-press-record", "Just Press Record", "Just Press Record", "iCloud 录音与逐字稿", "iCloud recordings & transcripts"),
        .init("whatsapp", "WhatsApp", "WhatsApp", "本机聊天", "Local chats"),
        .init("messages", "信息", "Messages", "iMessage、短信与 RCS", "iMessage, SMS & RCS"),
        .init("browser", "浏览器", "Browsers", "Safari、Chrome、Edge 与 Brave", "Safari, Chrome, Edge & Brave"),
        .init("x", "X", "X", "ZIP 存档 · 帖子、回复、点赞与书签", "ZIP · Posts, replies, likes & bookmarks"),
        .init("zoom", "Zoom", "Zoom", "排期与会议资料", "Schedule & meeting files"),
        .init("tencent-meeting", "腾讯会议", "Tencent Meeting", "录制与参会报表", "Recordings & reports"),
        .init("usage", "应用使用", "App Usage", "前台使用时段", "Foreground intervals"),
        .init("codex", "Codex", "Codex", "本机线程索引", "Local thread index"),
        .init("codex-remote", "远程 Codex", "Remote Codex", "远端对话文本与文件引用", "Remote transcripts & file references"),
        .init("claude", "Claude", "Claude", "桌面与代码会话", "Desktop & Code sessions"),
        .init("antigravity", "Antigravity", "Antigravity", "本地工作记录", "Local work sessions"),
        .init("orca", "Orca", "Orca", "多智能体会话", "Agent sessions"),
        .init("imap", "其他邮箱", "Other Mail", "IMAP · TLS", "IMAP over TLS"),
        .init("eml", "本地邮件", "Mail Files", "导入 EML 文件", "Import EML files"),
    ]
}

/// Normalize both legacy {"errors":{"paused":1}} and new checkpoint receipts.
/// A credential or decoder error in the same receipt must remain visible.
struct RecordingReceipt {
    let problems: [String]
    let interrupted: Bool
    let running: Bool
    let skipped: Int

    init(_ info: [String: Any], folder: URL) {
        var codes = Set((info["errors"] as? [String: Any] ?? [:]).keys)
        codes.formUnion(info["errors"] as? [String] ?? [])
        if let code = info["error"] as? String, !code.isEmpty { codes.insert(code) }
        let legacyPause = codes.remove("paused") != nil
        let paused = legacyPause || info["paused"] as? Bool == true
        if info["ok"] as? Bool == false && !paused && codes.isEmpty { codes.insert("unknown") }
        problems = codes.sorted()
        let claimed = info["running"] as? Bool == true
        running = claimed && Self.hasWriter(folder)
        interrupted = paused || (claimed && !running)
        skipped = info["incomplete"] as? Int ?? 0
    }

    // A crash can leave running=true. The worker owns an exclusive flock until it exits.
    private static func hasWriter(_ folder: URL) -> Bool {
        let fd = open(folder.appendingPathComponent("sync.lock").path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }
}

enum ConnectorBridge {
    private static let file = FileManager.default
    static let home = file.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Jarvis")
    private static let agentSources: Set<String> = ["orca", "antigravity", "claude"]

    static func rows(_ path: URL, _ query: String) -> [[String]] {
        guard file.fileExists(atPath: path.path) else { return [] }
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { if let db { sqlite3_close(db) } }
        guard rc == SQLITE_OK, let db else { return [] }
        sqlite3_busy_timeout(db, 500)
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var result: [[String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            result.append(
                (0..<sqlite3_column_count(stmt)).map { c in
                    guard let ptr = sqlite3_column_text(stmt, c) else { return "" }
                    return String(cString: ptr)
                })
        }
        return result
    }

    static func statusFile(_ path: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: path), data.count < 2_000_000 else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    // Receipt scans can run concurrently. Keep the non-Sendable formatters behind one lock.
    private static let iso8601 = Mutex({
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return (fractional: fractional, standard: standard)
    }())

    static func timestamp(_ value: Any?) -> Date? {
        if let s = value as? String {
            if let epoch = Double(s) { return timestamp(epoch as NSNumber) }
            return iso8601.withLock { $0.fractional.date(from: s) ?? $0.standard.date(from: s) }
        }
        guard let num = (value as? NSNumber)?.doubleValue, num > 0 else { return nil }
        return Date(timeIntervalSince1970: num > 10_000_000_000 ? num / 1000 : num)
    }

    private static func errors(_ info: [String: Any]) -> Bool {
        if (info["error"] as? String)?.isEmpty == false || info["ok"] as? Bool == false { return true }
        if let a = info["errors"] as? [Any] { return !a.isEmpty }
        if let d = info["errors"] as? [String: Any] { return !d.isEmpty }
        return false
    }

    /// The catalog is a local metadata projection. It must not consult Keychain,
    /// start security(1), read a token, or wake an external provider.
    static func binding(_ root:URL, _ id:String, legacy:Bool) -> Bool {
        let file=root.appendingPathComponent("connectors/connections/\(id):default.ref")
        guard FileManager.default.fileExists(atPath:file.path) else {return legacy}
        guard let data=try? LocalConnector.read(file,max:64),data.count==32 else{return false}
        return data.allSatisfy{(48...57).contains($0) || (97...102).contains($0)}
    }

    static func unifiedSchedule(_ file: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: file),
            let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            job["Label"] as? String == "local.jarvis.connector.sync",
            let argv = job["ProgramArguments"] as? [String]
        else { return [] }
        // Match the exact prior bundle beside this installation so an existing
        // authorized schedule can move to the renamed executable once.
        let app = ConnectorInfo.helper
        let prior = app.deletingLastPathComponent().appendingPathComponent("Jarvis.app")
        let prefixes = [(app, ReleaseFeed.executablePath), (prior, "Contents/MacOS/Jarvis")].flatMap { bundle, path in
            let executable = bundle.appendingPathComponent(path).path
            return [[executable, "--connector", "timed"], [executable, "--connector", "batch"],
                    ["/usr/bin/open", "-ngjW", bundle.path, "--args", "--connector", "batch"]]
        }
        guard let prefix = prefixes.first(where: { argv.starts(with: $0) }) else { return [] }
        return Set(argv.dropFirst(prefix.count)).filter {
            ConnectorInfo.managedSources.contains($0) || $0 == "local_agents" || ConnectorAccount($0)?.batch == true
        }
    }

    static func inspect(root: URL = home, includeWeChat: Bool = false, credential: ((String) -> Bool)? = nil,
                        providerOnly: String? = nil, unlockedProviders: Set<String> = [])
        -> [ConnectorInfo]
    {
        let shared = rows(
            root.appendingPathComponent("connectors/records.sqlite3"),
            "SELECT source, last_ok, CASE WHEN source IN ('usage:default','calendar:default','tencent-meeting:default','zoom-local:default','gmail:default','imap:default') THEN substr(last_error,1,64) END, last_error IS NOT NULL FROM state WHERE source LIKE '%:default'")
        let options = rows(
            root.appendingPathComponent("connectors/records.sqlite3"),
            "SELECT source, options FROM snapshot_options WHERE source IN ('zoom:default', 'zoom-local:default', 'tencent-meeting:default')"
        )
        let meetingAccounts = rows(
            root.appendingPathComponent("connectors/records.sqlite3"),
            "SELECT source,account FROM state WHERE source IN ('zoom-local:default','tencent-meeting:default') AND last_ok IS NOT NULL")
        let local = rows(root.appendingPathComponent("local_agents/refs.sqlite3"), "SELECT kind, at FROM checked")
        let agents = root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "LaunchAgents")
        let unified = unifiedSchedule(agents.appendingPathComponent("local.jarvis.connector.sync.plist"))
        var catalog = ConnectorInfo.catalog.filter { providerOnly == nil || $0.id == providerOnly }
        if includeWeChat, let package = try? WeChatPackage(WeChatPackage.path(root)) {
            var wx = ConnectorInfo.wechat
            wx.wechatPackage = package
            catalog.append(wx)
        }
        let batch=statusFile(root.appendingPathComponent("jarvis/background.json"))
        let previous=(try? LocalConnector.read(root.appendingPathComponent("dreaming/sync-v1.json"),max:65536)).flatMap{try? JSONDecoder().decode([String:DreamSyncRun.Attempt].self,from:$0)}
        let rules = try? ConnectorTiming.load(root)
        let builtin = catalog.map { item in
            var item = item
            let id = item.id
            item.timing = rules?[id] ?? ConnectorTiming(enabled:rules != nil)
            item.selected = item.timing.enabled && (id != "orca" || item.timing.orcaLink == true)
            let dir = agentSources.contains(id) ? "local_agents" : id
            var browserAttempt: Date?
            var successfulChatAttempt: Date?
            let base = root.appendingPathComponent(dir)
            func exists(_ part: String) -> Bool { file.fileExists(atPath: base.appendingPathComponent(part).path) }
            item.paused = exists("paused")
            item.legacySchedule = file.fileExists(
                atPath: agents.appendingPathComponent("local.jarvis.\(dir).sync.plist").path)
            item.scheduled = !item.paused && (item.legacySchedule || unified.contains(dir) || unified.contains(id))
            switch id {
            case "just-press-record", "jarvis-pulse":
                let status = statusFile(base.appendingPathComponent("status.json"))
                item.connected = exists("settings.json")
                let receipt = RecordingReceipt(status, folder: base)
                item.lastSync = timestamp(status["last_ok"])
                if let partial = timestamp(status["last_partial"]) {
                    item.lastSync = max(item.lastSync ?? .distantPast, partial)
                }
                item.skippedRecordings = receipt.skipped
                item.recordingInterrupted = receipt.interrupted
                item.recordingRunning = receipt.running
                item.issue = !receipt.problems.isEmpty
                item.scheduled = item.connected
            case "codex":
                let marks = rows(base.appendingPathComponent("refs.sqlite3"), """
                    SELECT r.at, count(t.id), count(t.history) FILTER (WHERE t.subagent=0 AND t.cwd IS NOT NULL)
                    FROM runs r LEFT JOIN threads t ON t.host=r.host WHERE r.host='local' GROUP BY r.host
                    """)
                if let row = marks.first, let date = timestamp(row[0]),
                   let threads = Int(row[1]), let history = Int(row[2]) {
                    item.lastSync = date
                    item.connected = true
                    item.codexIndex = (threads, history)
                }
                let background = statusFile(base.appendingPathComponent("background.json"))
                let started = (background["started"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1e9) }
                item.issue = errors(background) && (started ?? .distantFuture) >= (item.lastSync ?? .distantPast)
            case "codex-remote":
                // Derive both the card and each row from the same read. Compare dates, not ISO strings.
                let servers = rows(
                    base.appendingPathComponent("store.sqlite3"),
                    "SELECT server_id, last_ok, COALESCE(last_error, '') != '' FROM servers WHERE enabled=1"
                )
                for row in servers {
                    item.remoteCodexServers[row[0]] = .init(lastSync: timestamp(row[1]), failed: row[2] == "1")
                }
                let count = item.remoteCodexServers.count
                item.connected = count > 0
                item.lastSync = item.remoteCodexServers.values.compactMap(\.lastSync).max()
                item.issue = item.remoteCodexServers.values.contains(where: \.failed)
                if count > 0 {
                    item.zhScope = "已绑定 \(count) 台服务器 · 纯文本与文件引用"
                    item.enScope = "\(count) server\(count == 1 ? "" : "s") · Text & file references"
                }
            case "claude", "antigravity", "orca":
                item.lastSync = timestamp(local.first { $0.first == id }?.last)
                item.connected = item.lastSync != nil
                if item.legacySchedule || unified.contains(dir) {
                    item.issue = errors(statusFile(base.appendingPathComponent("background.json")))
                }
            case "messages", "whatsapp", "feishu", "github", "browser":
                item.connected = exists("settings.json")
                if ["feishu","github"].contains(id) && exists("use-token") {
                    item.connected = item.connected && binding(root,id,legacy:providerOnly == nil)
                }
                if id == "feishu" && !exists("use-token") {
                    if exists("cli-disconnected") { item.connected = false }
                    else if !item.connected && exists("global-cli.json") {
                        let binding = statusFile(base.appendingPathComponent("global-cli.json"))
                        guard ["app", "user", "profile"].allSatisfy({ (binding[$0] as? String)?.isEmpty == false }) else {
                            return item
                        }
                        item.connected = true
                        item.feishuImportOnly = true
                        item.zhScope = "资料导入 · 未开启聊天同步"
                        item.enScope = "Imports only · Chat sync off"
                        item.scheduled = false
                        return item
                    }
                }
                guard item.connected else { return item }
                let st = statusFile(base.appendingPathComponent(id == "browser" ? "background.json" : "status.json"))
                item.issue = errors(st)
                if item.issue {
                    let nested = (st["errors"] as? [String:String])?.values.first
                    item.readFailure = ConnectorReadFailure.classify(st["error"] as? String ?? nested, for: id)
                }
                if id == "messages" || id == "whatsapp" {
                    item.lastSync = timestamp(st["last_ok"])
                    // Both chat readers atomically rewrite status.json on success AND
                    // failure. A retained last_ok alone cannot disprove a failed retry.
                    if !item.issue, let last = item.lastSync, timestamp(st["last_attempt"]) == last {
                        successfulChatAttempt = last
                    }
                } else if !item.issue {
                    item.lastSync = timestamp(st["time"])
                }
                if id == "browser" {
                    // Manual setup and background refresh share the same per-profile receipt.
                    // A newer successful read supersedes a stale failure from launchd.
                    let file = base.appendingPathComponent("visits.sqlite3")
                    let progress = rows(file, "SELECT MIN(last_ok), MAX(last_attempt), MAX(error IS NOT NULL) FROM progress").first
                    browserAttempt = timestamp(st["time"])
                    item.lastSync = timestamp(progress?.first) ?? item.lastSync
                    var codes = Array((st["errors"] as? [String:String] ?? [:]).values)
                    if let progress, let attempted = timestamp(progress[1]), attempted >= (browserAttempt ?? .distantPast) {
                        browserAttempt = attempted
                        item.issue = progress[2] == "1"
                        if item.issue {
                            codes = rows(file, "SELECT DISTINCT substr(error,1,64) FROM progress WHERE error IS NOT NULL LIMIT 64")
                                .compactMap(\.first)
                        }
                    }
                    item.readFailure = item.issue ? ConnectorReadFailure.browserIssue(codes) : nil
                }
            case "x":
                let cfg = statusFile(base.appendingPathComponent("settings.json"))
                let db = base.appendingPathComponent("events.sqlite3")
                let imported = timestamp(cfg["archive_at"])
                let legacy = timestamp(rows(db, "SELECT MAX(last_seen) FROM events").first?.first)
                item.lastSync=imported ?? legacy
                item.connected=cfg["account"] != nil && item.lastSync != nil && exists("events.sqlite3")
                if let count=cfg["archive_count"] as? Int {
                    item.zhScope="X 存档 · 上次读取 \(count) 条"
                    item.enScope="X archive · \(count) items read"
                }
            case "wechat":
                let st = statusFile(base.appendingPathComponent("status.json"))
                item.lastSync = timestamp(st["last_ok"])
                item.connected = item.lastSync != nil
                item.issue = errors(st)
                item.wechatError = st["error"] as? String
                item.wechatDreaming = WeChatSnapshot.permitted(root)
                if item.wechatDreaming { item.wechatLatest = try? WeChatSnapshot.latestText(root) }
                if let chats = st["sessions"] as? Int, let messages = st["messages"] as? Int, chats >= 0,
                    messages >= 0
                {
                    item.wechatCounts = (chats, messages)
                }
                item.scheduled = false
            default:
                let ids =
                    id == "zoom" ? ["zoom", "zoom-local"] : id == "tencent-meeting" ? [id, "tencent-report"] : [id]
                for key in ids {
                    let state = shared.first { $0[0] == key + ":default" }
                    let date = state.flatMap { timestamp($0[1]) }
                    if key == "zoom-local" || key == "tencent-meeting" {
                        item.localMeetingSync = date
                        item.localMeetingAccount = meetingAccounts.first { $0.first == key + ":default" }?.last
                    }
                    let gated = ["notion", "gmail", "imap", "zoom"].contains(key)
                    let configured = gated ? (credential?(key) ?? binding(root,key,legacy:providerOnly == nil && date != nil)) : date != nil
                    item.connected = item.connected || configured
                    if configured, let selected = options.first(where: { $0[0] == key + ":default" }),
                        let object = (try? JSONSerialization.jsonObject(with: Data(selected[1].utf8)))
                            as? [String: Any]
                    {
                        if key == "zoom", let days = object["days"] as? Int, (1...30).contains(days) {
                            item.zoomDays = days
                            item.zoomChat = object["chat"] as? Bool ?? false
                        } else if key == "zoom-local" {
                            item.zoomLocalCalendar = object["calendar"] as? Bool ?? false
                            item.zoomLocalActivity = object["usage"] as? Bool ?? false
                        } else if key == "tencent-meeting", let selection = object["selection"] as? [String: Any] {
                            item.tencentActivity = selection["usage"] as? Bool ?? false
                            item.tencentCalendar = selection["calendar"] as? Bool ?? false
                        }
                    }
                    if let date { item.lastSync = max(item.lastSync ?? .distantPast, date) }
                    if let state, state.last == "1" {
                        item.issue = true
                        item.readFailure = ConnectorReadFailure.classify(state[2], for: id) ?? item.readFailure
                    }
                }
            }
            if item.connected {
                if item.intervalMinutes>0, let entries=batch["sources"] as? [String:[String:Any]],let entry=entries[id] ?? entries[dir],
                    let when=timestamp(entry["at"] ?? batch["time"]),when >= (item.lastSync ?? .distantPast),
                    // A same-second successful read supersedes a retained launchd error.
                    when != successfulChatAttempt, entry["ok"] as? Bool == false {
                    if id == "browser" {
                        if when > (browserAttempt ?? .distantPast) {
                            item.issue = true
                            item.readFailure = ConnectorReadFailure.classify(entry["error"] as? String, for:id)
                                ?? item.readFailure ?? .unavailable
                        }
                    } else {
                        item.backgroundFailure = "sync"
                        item.readFailure = ConnectorReadFailure.classify(entry["error"] as? String, for:id) ?? item.readFailure
                    }
                } else if item.intervalMinutes>0,!item.scheduled,let attempted=previous?[id],attempted.success==false,let outcome=attempted.failure,
                    outcome != .cancelled, attempted.started >= (item.lastSync ?? .distantPast) {
                    item.backgroundFailure=outcome.rawValue
                }
                if item.backgroundFailure != nil {item.issue=true}
            }
            return item
        }
        if providerOnly != nil { return builtin }
        let accounts = accountItems(root: root, primary: builtin, rules: rules, previous: previous,
                                    scheduled: unified, batch: batch, unlockedProviders: unlockedProviders)
        let additional = ExtraSource.all.filter { $0.installed(root) }.map { source in
            var item = source.item(root)
            item.timing = rules?[item.id] ?? ConnectorTiming(enabled:rules != nil)
            item.selected = item.timing.enabled
            return item
        }
        return builtin + accounts + additional + LocalConnector.list(root: root).map { connector in
            var item = connector.info
            item.timing = rules?[item.id] ?? ConnectorTiming(enabled: rules != nil)
            item.selected = item.timing.enabled
            return item
        }
    }

    // A draft does not create files. After disconnect, keep the cache isolated and
    // never allocate its old ID to an unrelated login. Existing accounts remain
    // manageable even when the original account is unavailable.
    private static func accountItems(root: URL, primary: [ConnectorInfo], rules: [String: ConnectorTiming]?,
                                     previous: [String: DreamSyncRun.Attempt]?,
                                     scheduled: Set<String>, batch: [String: Any], unlockedProviders: Set<String>) -> [ConnectorInfo] {
        let parent = root.appendingPathComponent("Accounts")
        guard (try? parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return [] }
        let names = (try? file.contentsOfDirectory(atPath: parent.path)) ?? []
        let slots = names.compactMap(ConnectorAccount.init).sorted { $0.number < $1.number }
        var result: [ConnectorInfo] = []
        for base in primary where ConnectorAccount.providers.contains(base.id) {
            var next = 2
            // Successful sync is an onboarding milestone. It does not grant access
            // to any other account and is independent of subsequent health checks.
            var unlocked = unlockedProviders.contains(base.id) || base.lastSync != nil
            for slot in slots where slot.provider == base.id {
                let dir = slot.directory(root)
                next = slot.number + 1
                guard slot.safe(root), var item = inspect(root: dir, providerOnly: base.id).first else { continue }
                let receipt = dir.appendingPathComponent("connectors/connections/\(base.id):default.ref")
                let retained = file.fileExists(atPath: receipt.path)
                    || file.fileExists(atPath: dir.appendingPathComponent(base.id + "/settings.json").path)
                    || file.fileExists(atPath: dir.appendingPathComponent("connectors/records.sqlite3").path)
                // An interrupted range picker can be resumed with its own credentials.
                if !item.connected && !item.awaitingSelection && !binding(dir, base.id, legacy: false) {
                    if !retained { next = slot.number }
                    continue
                }
                unlocked = unlocked || item.lastSync != nil
                item = slot.label(item, adding: false)
                if !item.connected {
                    // Each saved authorization has its own resumable range picker.
                    item.awaitingSelection = true
                    item.zhScope = base.id == "feishu" ? "继续设置 · 选择会话" : "继续设置 · 选择仓库"
                    item.enScope = base.id == "feishu" ? "Resume · Choose chats" : "Resume · Choose repositories"
                }
                item.timing = rules?[slot.id] ?? ConnectorTiming(enabled: rules != nil)
                item.selected = item.timing.enabled
                item.legacySchedule = false
                if item.feishuImportOnly {
                    result.append(item)
                    continue
                }
                item.scheduled = slot.batch && scheduled.contains(slot.id) && !item.paused
                if item.connected, item.intervalMinutes > 0, item.scheduled,
                   let entries = batch["sources"] as? [String: [String: Any]],
                   let entry = entries[slot.id], entry["ok"] as? Bool == false,
                   let when = timestamp(entry["at"]), when > (item.lastSync ?? .distantPast) {
                    item.backgroundFailure = "sync"
                    item.issue = true
                } else if item.connected, item.intervalMinutes > 0, !item.scheduled, let attempt = previous?[slot.id],
                   attempt.success == false, let failure = attempt.failure, failure != .cancelled,
                   attempt.started >= (item.lastSync ?? .distantPast) {
                    item.backgroundFailure = failure.rawValue
                    item.issue = true
                }
                result.append(item)
            }
            // Prior versions overwrote the last successful social receipt on
            // failure. A previously synced chat or repository also proves setup.
            if !unlocked && (base.id == "feishu" || base.id == "github") {
                let feishu = base.id == "feishu"
                let db = root.appendingPathComponent(feishu ? "feishu/messages.sqlite3" : "github/events.sqlite3")
                let sql = feishu ? "SELECT 1 FROM chats WHERE synced > 0 LIMIT 1"
                                 : "SELECT 1 FROM repos WHERE last_ok > 0 LIMIT 1"
                unlocked = !rows(db, sql).isEmpty
            }
            guard unlocked,
                  let slot = ConnectorAccount("account-\(base.id)-\(next)"),
                  let template = ConnectorInfo.catalog.first(where: { $0.id == base.id }) else { continue }
            var add = slot.label(template, adding: true)
            add.timing = rules?[slot.id] ?? ConnectorTiming(enabled: rules != nil)
            add.selected = add.timing.enabled
            result.append(add)
        }
        return result
    }
}

@MainActor
final class ConnectorHub: ObservableObject {
    static let shared = ConnectorHub(defaults: .standard, root: ConnectorBridge.home)
    @Published private(set) var items = ConnectorInfo.catalog
    var members: [ConnectorInfo] {
        items.filter { ConnectorInfo.managedSources.contains($0.provider) }
    }
    private let packageKey = "jarvis.connector.wechat.package.v1"
    private var showsWeChat: Bool { WeChatPackage.approved(defaults.string(forKey: packageKey)) }
    private var packageRevision = 0

    func importWeChat(_ package: WeChatPackage) throws {
        guard !items.contains(where: { $0.id == "wechat" }) else { throw LocalConnector.Problem.duplicate }
        try WeChatSnapshot.configure(root, enabled: false)
        try package.install(root: root)
        packageRevision += 1
        var wx = ConnectorInfo.wechat
        wx.wechatPackage = package
        wx.timing = rules["wechat"] ?? ConnectorTiming()
        wx.selected = false
        items.append(wx)
        setSelected("wechat", false)
        defaults.set(package.digest, forKey: packageKey)
        refresh()
    }

    func setWeChatDreaming(_ enabled: Bool) throws {
        guard let i = items.firstIndex(where: { $0.id == "wechat" && $0.wechatPackage != nil }),
            !enabled || (items[i].enabled && !items[i].issue && showsWeChat)
        else { throw LocalConnector.Problem.invalid }
        try WeChatSnapshot.configure(root, enabled: enabled)
        packageRevision += 1
        items[i].wechatDreaming = enabled
        if !enabled { items[i].wechatLatest = nil }
        refresh()
    }

    func removeWeChat() throws {
        guard busyID != "wechat" else { throw LocalConnector.Problem.invalid }
        try WeChatSnapshot.configure(root, enabled: false)
        let path = WeChatPackage.path(root)
        if FileManager.default.fileExists(atPath: path.path) {
            let attrs = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attrs.isRegularFile == true && attrs.isSymbolicLink != true else {
                throw LocalConnector.Problem.invalid
            }
            try FileManager.default.removeItem(at: path)
        }
        packageRevision += 1
        defaults.removeObject(forKey: packageKey)
        setSelected("wechat", false)
        items.removeAll { $0.id == "wechat" }
    }
    @Published private(set) var recent: [ConnectorUpdate] = []
    private var revision = 0
    @Published private(set) var refreshing = false
    @Published private(set) var busyID: String?
    @Published private(set) var busyRemoteServerID: String?
    @Published private(set) var lastRefresh: Date?
    @Published var notice: String?
    private(set) var noticeID: String?
    private(set) var lastReadFailure: ConnectorReadFailure?
    private var rules = [String:ConnectorTiming]()
    private let preference = "jarvis.connector.disabled.v1"
    private let unlockedKey = "jarvis.connector.unlockedProviders.v1"
    private var disabled = Set<String>()
    private let defaults: UserDefaults
    let root: URL
    init(defaults: UserDefaults, root: URL) {
        self.defaults = defaults
        self.root = root
        disabled = Set(defaults.stringArray(forKey: preference) ?? [])
        do {
            rules = try ConnectorTiming.load(root)
            let missing = disabled.filter{rules[$0] == nil}
            for id in missing {rules[id] = ConnectorTiming(enabled:false)}
            if !missing.isEmpty {try ConnectorTiming.save(rules,root:root)}
            for (id,rule) in rules {
                if rule.enabled {disabled.remove(id)} else {disabled.insert(id)}
            }
            defaults.set(disabled.sorted(),forKey:preference)
        } catch {
            disabled.formUnion(ConnectorInfo.managedSources)
            notice = JarvisLanguage.text("同步设置损坏，已暂停", "Invalid schedule")
        }
    }

    func noticeIssue(_ id:String,english:Bool) {
        noticeID = id
        lastReadFailure = nil
        // Keep the persisted local receipt visible after the next refresh.
        notice = ConnectorReadFailure.supports(id) ? nil :
            (english ? "Refresh failed. Check scope and permissions." : "刷新失败，请检查来源范围与授权。")
    }

    func failureHint(for item: ConnectorInfo, english: Bool) -> String? {
        guard item.issue, !item.paused, item.selected, busyID != item.id,
              ConnectorReadFailure.supports(item.id) else { return nil }
        var failure = item.readFailure
        if ConnectorReadFailure.isMail(item.id), failure == nil {
            failure = item.backgroundFailure == "transport" ? .mailNetwork : .mailOther
        }
        return (failure ?? .unknown).hint(item.title(english), english: english, browser: item.id == "browser")
    }

    func errorSettingsURL(for id: String) -> URL? {
        guard busyID != id, let item = items.first(where: { $0.id == id }), item.selected, !item.paused else { return nil }
        if noticeID == id, notice != nil { return lastReadFailure?.settingsURL }
        return item.issue ? item.readFailure?.settingsURL : nil
    }

    @discardableResult func setTiming(_ id:String,_ rule:ConnectorTiming)->Bool {
        guard let i=items.firstIndex(where:{$0.id==id}),id != "jarvis" else {return false}
        if let n=rule.minutes, !(0...10080).contains(n) && !(id=="x" && n == -1) {return false}
        do {
            var changes=try ConnectorTiming.load(root)
            changes[id]=rule
            try ConnectorTiming.save(changes,root:root)
            rules=changes
            items[i].timing=rule
            return true
        } catch {noticeID=id; notice=JarvisLanguage.text("无法保存同步设置", "Could not save sync preferences");return false}
    }
    func markManual(_ id:String) {
        guard let item=items.first(where:{$0.id==id}),item.selected else{return}
        var rule=item.timing
        rule.manualAt=Int(Date().timeIntervalSince1970)
        _ = setTiming(id,rule)
    }

    func setSelected(_ id: String, _ selected: Bool) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if id == "just-press-record" || id == "jarvis-pulse" {
            let gate = root.appendingPathComponent(id + "/disabled")
            do {
                if !selected {
                    try FileManager.default.createDirectory(at: gate.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data().write(to: gate, options: .atomic)
                } else if FileManager.default.fileExists(atPath: gate.path) {
                    try FileManager.default.removeItem(at: gate)
                }
            } catch { notice = JarvisLanguage.text("无法更改录音授权", "Could not update recording access"); return }
        }
        if !selected && id == "wechat" {
            do { try WeChatSnapshot.configure(root, enabled: false) } catch {
                notice = JarvisLanguage.text("无法保存微信授权设置", "Could not update WeChat access")
                return
            }
            packageRevision += 1
            items[i].wechatDreaming = false
        }
        var rule=items[i].timing
        if id == "orca" { rule.orcaLink = selected }
        rule.enabled=selected
        if !selected {rule.manualAt=nil}
        guard setTiming(id,rule) else {return}
        if selected { disabled.remove(id) } else { disabled.insert(id) }
        defaults.set(disabled.sorted(), forKey: preference)
        items[i].selected = selected
        updateDigests()
    }

    private func updateDigests() {
        let sources = items.filter { $0.enabled && !$0.issue }
        let allowed = Set(sources.map(\.id))
        recent.removeAll { !allowed.contains($0.id) }
        revision += 1
        let request = revision
        let root = self.root
        Task {
            let updates = await Task.detached(priority: .utility) { ConnectorBridge.updates(sources, root: root) }
                .value
            if revision == request, updates != recent { recent = updates }
        }
    }

    // A background status read may have started before this edit. Re-read just the
    // small receipts when merging its result, so a removed card cannot reappear.
    func updateLocal(_ item: LocalConnector, adding: Bool = false, remove: Bool = false) throws {
        if remove {
            try item.forget(root: root)
            rules.removeValue(forKey:item.id)
            try ConnectorTiming.save(rules,root:root)
            disabled.remove(item.id)
            defaults.set(disabled.sorted(), forKey: preference)
            items.removeAll { $0.id == item.id }
        } else {
            try item.save(root: root, adding: adding)
            var row = item.info
            row.timing = rules[item.id] ?? ConnectorTiming()
            row.selected = !disabled.contains(item.id)
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index] = row
            } else {
                items.append(row)
            }
        }
        updateDigests()
        if refreshing { localChanged = true }
    }

    private var localChanged = false
    private var refreshJob: Task<Void, Never>?
    private var reloadPending = false

    func refreshAndWait() async {
        refresh()
        await refreshJob?.value
    }

    func refresh() {
        // Setup, a manual sync and app activation can all finish during the same
        // scan. Coalesce them into one more read, without publishing a stale scan.
        guard !refreshing else { reloadPending = true; return }
        refreshing = true
        refreshJob = Task {
            repeat {
                reloadPending = false
                await reloadReceipts()
            } while reloadPending
            refreshJob = nil
            refreshing = false
        }
    }

    private func reloadReceipts() async {
        let snapshot = packageRevision
        let include = showsWeChat
        let root = self.root
        let unlocked = Set(defaults.stringArray(forKey: unlockedKey) ?? []).intersection(ConnectorAccount.providers)
        var next = await Task.detached(priority: .utility) {
            return ConnectorBridge.inspect(root: root, includeWeChat: include, unlockedProviders: unlocked)
        }.value
        guard snapshot == packageRevision, !reloadPending else {
            reloadPending = true
            return
        }
        // Only the blank add-account card signals eligibility. An unfinished
        // authorization alone must never count as a successful first sync.
        let discovered = next.compactMap { item -> String? in
            guard !item.connected, !item.awaitingSelection else { return nil }
            return ConnectorAccount(item.id)?.provider
        }
        let updated = unlocked.union(discovered)
        if updated != unlocked { defaults.set(updated.sorted(), forKey: unlockedKey) }
        if localChanged {
            next = next.filter { $0.local == nil } + items.filter { $0.local != nil }
            localChanged = false
        }
        for i in next.indices {
            next[i].timing = rules[next[i].id] ?? next[i].timing
            next[i].selected = !disabled.contains(next[i].id) && next[i].timing.enabled && (next[i].id != "orca" || next[i].timing.orcaLink == true)
            if next[i].id != "codex-remote" && next[i].issue && next[i].lastSync == nil && next[i].connected {
                next[i].lastSync = items.first(where: { $0.id == next[i].id })?.lastSync
            }
        }
        if lastReadFailure != nil, let id = noticeID,
           let updated = next.first(where: { $0.id == id }), !updated.issue,
           let success = updated.lastSync,
           success > (items.first(where: { $0.id == id })?.lastSync ?? .distantPast) {
            lastReadFailure = nil
            notice = nil
        }
        items = next
        updateDigests()
        lastRefresh = Date()
    }
}

/// This form covers one TLS inbox. Profiles and non-default ports are CLI options.
enum IMAPSetup {
    static func accepts(host: String, user: String, password: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2,
            labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.utf8.allSatisfy { byte in
                        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                            || byte == 45
                    }
            })
        else { return false }
        guard !user.isEmpty, user.trimmingCharacters(in: .whitespaces) == user,
            !password.trimmingCharacters(in: .whitespaces).isEmpty
        else { return false }
        return [user, password].allSatisfy { value in
            value.utf8.allSatisfy { (32...126).contains($0) }
        }
    }
}

// Only typed outcomes cross the process boundary. Never present stderr, SQL,
// account identifiers, or paths from the source to the user.
enum ConnectorReadFailure: Equatable, Sendable {
    case access, unavailable, missing, busy, schema, damaged, calendar, binding, cache, storage, unknown
    case mailNetwork, mailLogin, mailCertificate, mailOther
    case codexMissing, codexUnavailable, missingRuntime

    static func isMail(_ id: String) -> Bool {
        ["gmail", "imap"].contains(ConnectorAccount.provider(id))
    }
    static func supports(_ id: String) -> Bool { id == "codex" || localSources.contains(id) || isMail(id) }
    static let localSources: Set<String> = ["usage","calendar","messages","browser","whatsapp","tencent-meeting","zoom"]

    static func browserIssue(_ codes: [String]) -> Self {
        let failures = codes.compactMap { classify($0, for:"browser") }
        return [Self.access, .busy, .schema, .damaged, .storage, .unavailable]
            .first(where: failures.contains) ?? .unavailable
    }

    static func classify(_ raw: String?, for id: String) -> Self? {
        guard let raw else { return nil }
        if id == "codex" {
            return raw == "no_source" ? .codexMissing : .codexUnavailable
        }
        if isMail(id) {
            switch raw {
            case "SSLEOFError", "ConnectionError", "ConnectionResetError", "ConnectionAbortedError", "BrokenPipeError",
                 "TimeoutError", "ReadTimeout", "ConnectTimeout", "Timeout", "TransportError", "gaierror":
                return .mailNetwork
            case "imap_login_rejected", "RefreshError", "http_401", "scope_or_refresh_token": return .mailLogin
            case "SSLCertVerificationError", "CertificateError": return .mailCertificate
            case "imap_failed": return .mailOther
            case "account_changed": return .binding
            default: return nil
            }
        }
        guard localSources.contains(id) else { return nil }
        switch raw {
        case "usage_busy","busy_journal","history_changing","sync_busy","already_running","local_cache_busy",
             "snapshot_too_large","deserialize_unavailable": return .busy
        case "history_permission","local_permission": return .access
        case "invalid_history","invalid_snapshot": return .damaged
        case "profile_failure" where id == "browser": return nil
        case "usage_permission","PermissionError": return id == "calendar" ? .calendar : .access
        case "usage_missing","messages_missing","whatsapp_missing","FileNotFoundError","folder_unavailable",
             "zoom_folder_unavailable": return .missing
        case "usage_schema","unsupported_schema","unsupported_store","unknown_store": return .schema
        case "usage_damaged": return .damaged
        case "calendar_denied","calendar_write_only","calendar_restricted","calendar_not_determined": return .calendar
        case "usage_db_unavailable","local_db_unavailable","history_unavailable","OperationalError",
             "messages_unavailable","whatsapp_unavailable":
            return id == "calendar" ? .unknown : .unavailable
        case "not_bound","bind_first","account_changed","source_changed","wrong_profile","missing_scope",
             "profile_failure": return .binding
        case "local_cache_unavailable": return .cache
        case "local_cache_full": return .storage
        default: return nil
        }
    }

    static func receipt(_ data: Data, for id: String) -> Self? {
        guard !data.isEmpty, data.count <= 4096,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String:Any]
        else { return nil }
        return classify(object["error"] as? String, for:id)
    }

    var settingsURL: URL? {
        let pane: String
        switch self {
        case .calendar: pane = "Calendars"
        case .access, .unavailable: pane = "AllFiles"
        default: return nil
        }
        return URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane)
    }
    func hint(_ name: String, english: Bool, browser: Bool = false) -> String {
        if browser && self == .busy {
            return english ? "Browser history is busy. Quit the selected browser and use Sync now. Your selection is saved."
                : "浏览器正在使用历史记录。请完全退出对应浏览器，再点「立即同步」。原选择已保留。"
        }
        if browser && self == .unavailable {
            return english ? "Check that the selected browser profile still has local history. If it does, check Full Disk Access for MemoraX Work, reopen MemoraX Work and use Sync now."
                : "请确认所选浏览器配置仍有本机历史记录。若记录存在，请检查 MemoraX Work 的完全磁盘访问，重新打开 MemoraX Work 后点「立即同步」。"
        }
        let detail: (String,String)
        switch self {
        case .missingRuntime:
            detail = ("此应用缺少内置连接器。请使用完整安装包，无需更改系统权限。",
                      "The bundled connector is missing. Use a complete installation. No system permission changes are needed.")
        case .codexMissing:
            detail = ("未找到本机 Codex 会话库。请先在这台 Mac 上完成一次对话，再回来同步。",
                      "No local Codex history found. Finish a conversation on this Mac, then sync again.")
        case .codexUnavailable:
            detail = ("本次同步未完成。请确认本机 Codex 能打开历史会话，稍后重试。无需开启辅助功能或重启。",
                      "Sync failed. Check that local Codex history opens and try again. No Accessibility access or restart is needed.")
        case .mailNetwork:
            detail = ("邮箱连接中断。请检查网络后重试。已启用定时同步的邮箱会按计划重试。",
                      "Mail connection interrupted. Check your network and retry. Scheduled sync will retry at the next interval.")
        case .mailLogin:
            detail = ("邮箱拒绝登录。请在「设置连接」中核对账号及应用专用密码，或重新授权。",
                      "Sign-in was rejected. Check the account and app password in Set up, or authorize again.")
        case .mailCertificate:
            detail = ("无法验证邮箱服务器证书。已停止连接，请检查服务器地址、网络和系统时间。",
                      "The mail server certificate could not be verified. Connection stopped. Check the server address, network and system clock.")
        case .mailOther:
            detail = ("邮箱同步未完成。请检查连接和邮箱设置后重试。",
                      "Mail sync did not finish. Check the connection and mailbox settings, then retry.")
        case .access:
            detail = ("系统拒绝读取。请在「完全磁盘访问」中开启当前安装的 MemoraX Work，退出并重新打开 MemoraX Work 后点「立即同步」。",
                      "Access was denied. Enable this copy of MemoraX Work in Full Disk Access, quit and reopen MemoraX Work, then use Sync now.")
        case .unavailable:
            detail = ("本机数据库暂时打不开。请先点「立即同步」重试。若仍失败，请检查「完全磁盘访问」中当前的 MemoraX Work，重新打开应用后再试。",
                      "The local database could not be opened. Try Sync now. If this continues, check Full Disk Access for this copy of MemoraX Work and reopen the app.")
        case .calendar:
            detail = ("请在「隐私与安全性 → 日历」中给 MemoraX Work 完全访问权限，返回后点「立即同步」。",
                      "Give MemoraX Work Full Access in Privacy & Security → Calendars, then use Sync now.")
        case .busy:
            detail = ("数据库正在使用中，请稍后点「立即同步」重试。","The database is busy. Wait a moment and use Sync now.")
        case .missing:
            detail = ("请确认这台 Mac 上已有对应的本机记录或录制目录，再点「立即同步」。",
                      "Check that the history or recording folder exists on this Mac, then use Sync now.")
        case .schema, .damaged:
            detail = ("当前版本无法读取本机数据库格式。请检查软件更新，保留原数据库以便排查。",
                      "MemoraX Work cannot read this database format. Check for updates and keep the original database intact.")
        case .binding:
            detail = ("请在「设置连接」中核对账号和所选范围，再点「立即同步」。",
                      "Check the account and selected sources in Set up, then use Sync now.")
        case .cache:
            detail = ("MemoraX Work 的本地缓存暂时无法写入。请检查本机数据文件夹的读写权限，稍后再试。",
                      "MemoraX Work could not write its cache. Check access to the local data folder and try again.")
        case .storage:
            detail = ("请先腾出磁盘空间，再点「立即同步」。","Free some disk space, then use Sync now.")
        case .unknown:
            detail = ("请核对本机来源和授权，稍后点「立即同步」重试。","Check the local source and permissions, then use Sync now.")
        }
        return name + " · " + (english ? detail.1 : detail.0)
    }
}

/// Only these user-initiated operations are allowed. Never execute Markdown or a shell.
enum ConnectorAction: Sendable {
    case refresh([String])
    case remoteCodex(RemoteServerProfile, probe: Bool)
    case scheduled(String)
    case checkArchive(URL)
    case eml(URL)
    case imap(host: String, user: String, password: String)

    func run(project: URL, diagnose id: String? = nil, onFailure: ((ConnectorReadFailure) -> Void)? = nil) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let task = Process()
        task.currentDirectoryURL = home
        guard let runtime = ConnectorRuntime.resolve(home: home) else {
            onFailure?(.missingRuntime)
            return false
        }
        task.executableURL = runtime.executable
        var environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "LC_ALL": "en_US.UTF-8", "GH_PROMPT_DISABLED": "1",
        ]
        if let tmp = ProcessInfo.processInfo.environment["TMPDIR"] { environment["TMPDIR"] = tmp }
        if let fixed = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] { environment["CFFIXED_USER_HOME"] = fixed }
        task.environment = environment
        let diagnostic = id.map { ConnectorReadFailure.supports($0) } == true ? Pipe() : nil
        if let diagnostic { task.standardError = diagnostic } else { task.standardError = FileHandle.nullDevice }
        task.standardOutput = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        var input: Data?
        switch self {
        case .remoteCodex(let profile, let probe):
            // A failed registration must never run against an older binding for this ID.
            let register = ConnectorAction.refresh(RemoteCodexSyncBridge.registerArgs(for: profile))
            guard register.run(project: project, diagnose: "codex-remote") else { return false }
            task.arguments = ["--connector", "--cli", "codex-remote", probe ? "probe" : "sync", "--server-id", profile.id]
        case .scheduled(let id):
            guard ConnectorTiming.batch.contains(id) else {return false}
            task.arguments = ["--connector","timed",id]
        case .refresh(let args):
            if args == ["wechat", "sync"] {
                guard WeChatQuery.configure(task, operation: "sync") else { return false }
            } else {
                task.arguments = ConnectorAccount.arguments(id ?? "", "--cli") + args
            }
        case .eml(let file):
            task.arguments = ["--connector", "--cli", "sync", "eml", "--path", file.path, "--limit", "1"]
        case .checkArchive(let file):
            task.arguments = ["--connector", "--cli", "wechat", "probe", file.path]
        case .imap(let host, let user, let password):
            guard IMAPSetup.accepts(host: host, user: user, password: password) else { return false }
            input = try? JSONEncoder().encode([host, user, password])
            guard let input, input.count < 8192 else { return false }
            task.arguments = ["--connector", "--imap-setup"]
        }
        let pipe = Pipe()
        if input != nil { task.standardInput = pipe }
        do {
            try task.run()
            if let input {
                try pipe.fileHandleForWriting.write(contentsOf: input)
                try pipe.fileHandleForWriting.close()
            }
            let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + (task.arguments?.contains("migrate") == true ? 960 : 330), execute: timeout)
            // Drain while running to avoid blocking a child on a full pipe.
            var receipt = Data()
            if let diagnostic {
                while true {
                    let chunk = diagnostic.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    if receipt.count <= 4096 { receipt.append(chunk.prefix(4097 - receipt.count)) }
                }
            }
            task.waitUntilExit()
            timeout.cancel()
            if task.terminationStatus != 0, let id, let error = ConnectorReadFailure.receipt(receipt, for:id) {
                onFailure?(error)
            }
            return task.terminationStatus == 0
        } catch {
            if task.isRunning { task.terminate() }
            return false
        }
    }
}

extension ConnectorHub {
    func perform(_ action: ConnectorAction, id: String, project: URL, english: Bool) {
        guard busyID == nil else { return }
        if id == "wechat" {
            guard showsWeChat, items.contains(where: { $0.id == id && $0.selected }) else { return }
        }
        if case .remoteCodex(let profile, _) = action { busyRemoteServerID = profile.id }
        busyID = id
        notice = nil
        noticeID = id
        lastReadFailure = nil
        Task {
            let ok: Bool
            if id == "wechat", case .refresh(let args) = action, args == ["wechat", "sync"], WeChatRefresh.installed {
                do {
                    try await WeChatRefresh.sync()
                    ok = true
                } catch {
                    ok = false
                }
            } else {
                let result = await Task.detached(priority: .userInitiated) { () -> (Bool, ConnectorReadFailure?) in
                    var error: ConnectorReadFailure?
                    let success = action.run(project: project, diagnose:id) { error = $0 }
                    return (success, error)
                }.value
                ok = result.0
                lastReadFailure = result.1
            }
            // Both single-server and bulk commands must publish the new SQLite snapshot before completion.
            let codex = id == "codex" || id == "codex-remote"
            if codex { await refreshAndWait() }
            if ok {
                if case .refresh(let args) = action, id != "jarvis" {
                    if ["zoom","tencent-meeting"].contains(id), let index = args.firstIndex(of:"--folder"),
                       args.indices.contains(index+1), var policy = items.first(where:{$0.id == id})?.timing {
                        policy.file = args[index+1]
                        setTiming(id, policy)
                    }
                    markManual(id)
                }
                if case .eml(let url)=action,let current=items.first(where:{$0.id==id}) {
                    var policy=current.timing
                    policy.file=url.path
                    setTiming(id,policy)
                }
                if id == "jarvis" {
                    notice =
                        english
                        ? "Migration complete. Check each source’s last sync."
                        : "已迁移。请核对各来源上次同步时间。"
                } else if case .checkArchive = action {
                    notice = english ? "Readable archive. No data was imported." : "归档可读。本次仅检查，未导入内容。"
                } else if id == "wechat" {
                    notice = english ? "WeChat snapshot refreshed on this Mac." : "已刷新本机微信快照。"
                } else if id == "codex" {
                    notice = items.first { $0.id == id }?.codexSummary(english)
                        ?? (english ? "Could not verify the local index. Refresh and retry." : "未能确认本机索引，请刷新后重试。")
                } else if case .remoteCodex(let profile, true) = action {
                    notice = english ? "Probe succeeded: \(profile.label)" : "目录探测通过：\(profile.label)"
                } else if id == "codex-remote" {
                    let servers = items.first(where: { $0.id == id })?.remoteCodexServers ?? [:]
                    // sync-all can exit successfully even if one or more servers failed.
                    let results: [ConnectorInfo.RemoteCodexStatus]
                    if case .remoteCodex(let profile, _) = action {
                        results = [servers[profile.id]].compactMap { $0 }
                    } else {
                        results = Array(servers.values)
                    }
                    if results.isEmpty {
                        notice = english ? "No enabled servers found." : "未找到已启用的服务器。"
                    } else if results.contains(where: { $0.failed || $0.lastSync == nil }) {
                        notice = english ? "Sync incomplete. Check server status above." : "同步未全部完成，请检查上方服务器状态。"
                    } else {
                        notice = english ? "Sync finished. Status updated above." : "同步已完成，上方已更新同步状态。"
                    }
                } else {
                    notice = english ? "Sync finished. Status updated above." : "同步已完成，上方已更新同步状态。"
                }
            } else if id == "codex" {
                lastReadFailure = lastReadFailure ?? .codexUnavailable
                notice = lastReadFailure?.hint("Codex", english: english)
            } else if id == "codex-remote" {
                notice = english ? "Check SSH access, Codex path and filter status." : "操作未完成，请检查 SSH 连接、Codex 目录和过滤器状态。"
            } else if ConnectorReadFailure.supports(id),
                      let source = items.first(where: { $0.id == id }) {
                lastReadFailure = lastReadFailure ?? source.readFailure ?? (ConnectorReadFailure.isMail(id) ? .mailOther : .unknown)
                notice = lastReadFailure?.hint(source.title(english), english:english, browser:id == "browser")
            } else {
                notice =
                    english
                    ? "Could not complete this action. Check the local connector, source and permissions."
                    : "未能完成操作，请检查本机连接器、数据来源和权限。"
            }
            busyRemoteServerID = nil
            busyID = nil
            if !codex { refresh() }
        }
    }
}
