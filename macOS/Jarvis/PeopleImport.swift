import CryptoKit
import SQLite3
import SwiftUI

/// Recent activity exists only while browsing People. Never merge these counts into
/// a memory record or treat the lifetime count saved at import as recent activity.
enum PeopleActivity: Equatable {
    case cached(Int)
    case chat(Int)
    case baseline(Int)
    case sample(Int)
    case manual(Int)
    case unknown

    var score: Double? {
        switch self {
        case .manual(let score): return min(1, max(0, Double(score) / 100))
        case .chat(let n), .baseline(let n), .cached(let n), .sample(let n):
            return 1 - pow(1 + Double(max(0, n)) / 9, -0.58)
        case .unknown: return nil
        }
    }

    func label(_ en: Bool) -> String {
        switch self {
        case .manual(let value): return en ? "Manual · \(value)" : "手动 · \(value)"
        case .chat(let n), .baseline(let n), .cached(let n), .sample(let n):
            return en ? "\(n) \(n == 1 ? "msg" : "msgs")" : "\(n) 条"
        case .unknown: return en ? "No data" : "暂无统计"
        }
    }

    func basis(_ en: Bool) -> String {
        switch self {
        case .manual: return en ? "Manual position, closer at 100" : "手动设置，100 为最近"
        case .cached: return en ? "30 days of cached Feishu messages" : "本机飞书缓存中近 30 天的私聊消息"
        case .baseline: return en ? "30-day count at memory import" : "记忆导入时统计的近 30 天私聊消息"
        case .chat: return en ? "30 days of WeChat snapshot messages" : "微信快照中近 30 天的私聊消息"
        case .sample: return en ? "Fictional message count over 30 days" : "虚构的近 30 天消息数"
        case .unknown: return en ? "Recent activity unavailable" : "暂无近期联系数据"
        }
    }
}

private enum PeopleCountsKey: EnvironmentKey {
    static let defaultValue: [String: Int] = [:]
}
extension EnvironmentValues {
    var peopleCounts: [String: Int] {
        get { self[PeopleCountsKey.self] }
        set { self[PeopleCountsKey.self] = newValue }
    }
}

extension MemoryRecord {
    /// Both curated baseline contacts and people discovered by a later pass
    /// may have WeChat provenance. Never infer a binding from an arbitrary name.
    var usesWeChatFrequency: Bool {
        guard category == .people else { return false }
        if ([source] + (originNotes ?? [])).contains(where: { $0.hasPrefix("Dreaming-001 · P-W") }) { return true }
        let hasReference = (evidenceTrail ?? []).contains { $0.wholeMatch(of: #/wechat#[0-9a-f]{24}/#) != nil }
        return hasReference || (source.hasPrefix("Dreaming · ") && source.contains(#/wechat#[0-9a-f]{24}/#))
    }
    func activity(_ counts: [String: Int], sample: Bool = false) -> PeopleActivity {
        if sample, let interactions { return .sample(interactions) }
        if let heatOverride { return .manual(min(100, max(0, heatOverride))) }
        if let contactKey, let n = counts[contactKey] { return .cached(n) }
        if usesWeChatFrequency, let n = counts[id.uuidString] { return .chat(n) }
        // Other imports can contain lifetime totals. Only this snapshot explicitly measured a 30-day window.
        if let n = interactions,
            ([source] + (originNotes ?? [])).contains(where: { $0.hasPrefix("Dreaming-001 · P-") })
        {
            return .baseline(n)
        }
        return .unknown
    }
}

enum PeopleReader {
    static func key(_ chat: String, source: String = "feishu") -> String {
        SHA256.hash(data: Data((source + ":" + chat).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func withCache<T>(root: URL, _ work: (OpaquePointer) throws -> T) throws -> T {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("settings.json").path),
            !FileManager.default.fileExists(atPath: root.appendingPathComponent("paused").path)
        else { throw CocoaError(.fileReadNoPermission) }
        let path = root.appendingPathComponent("messages.sqlite3").path
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            throw CocoaError(.fileReadUnknown)
        }
        sqlite3_busy_timeout(db, 1800)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try work(db)
    }

    /// The imported identifier is one-way. Match it against active direct chat
    /// IDs before counting, so unselected contacts never get an activity query.
    static func recent(
        keys: Set<String>, now: Date = Date(), root: URL = ConnectorBridge.home.appendingPathComponent("feishu"),
        source: String = "feishu"
    ) throws -> [String: Int] {
        guard !keys.isEmpty else { return [:] }
        return try withCache(root: root) { db in
            let chats = """
                SELECT id FROM chats
                WHERE mode='p2p' AND active=1 AND synced>0 AND COALESCE(error,'')=''
                """
            let recent = """
                SELECT COUNT(*) FROM messages
                WHERE chat=?1 AND ts>=?2 AND ts<=?3 AND deleted=0 AND kind!='system'
                """
            var names: OpaquePointer?
            var count: OpaquePointer?
            defer {
                sqlite3_finalize(names)
                sqlite3_finalize(count)
            }
            guard sqlite3_prepare_v2(db, chats, -1, &names, nil) == SQLITE_OK,
                sqlite3_prepare_v2(db, recent, -1, &count, nil) == SQLITE_OK
            else { throw CocoaError(.fileReadCorruptFile) }
            let end = Int64(now.timeIntervalSince1970 * 1000)
            sqlite3_bind_int64(count, 2, end - 30 * 86_400_000)
            sqlite3_bind_int64(count, 3, end)
            var counts: [String: Int] = [:]
            while true {
                try Task.checkCancellation()
                switch sqlite3_step(names) {
                case SQLITE_ROW:
                    guard let id = sqlite3_column_text(names, 0) else { continue }
                    let digest = key(String(cString: id), source: source)
                    guard keys.contains(digest) else { continue }
                    sqlite3_reset(count)
                    guard sqlite3_bind_value(count, 1, sqlite3_column_value(names, 0)) == SQLITE_OK,
                        sqlite3_step(count) == SQLITE_ROW
                    else { throw CocoaError(.fileReadUnknown) }
                    counts[digest] = Int(sqlite3_column_int64(count, 0))
                    if counts.count == keys.count { return counts }
                case SQLITE_DONE: return counts
                default: throw CocoaError(.fileReadUnknown)
                }
            }
        }
    }

    /// Only conversation metadata and aggregate counts. No message body columns.
    static func read(root: URL = ConnectorBridge.home.appendingPathComponent("feishu"), source: String = "feishu") throws -> [MemoryRecord] {
        try withCache(root: root) { db in
            let sql = """
                SELECT c.id, c.name, COUNT(m.id), MAX(m.ts)
                FROM chats c JOIN messages m ON c.id=m.chat
                WHERE c.mode='p2p' AND c.active=1 AND m.deleted=0 AND m.kind!='system'
                AND c.name IS NOT NULL AND TRIM(c.name) <> ''
                GROUP BY c.id,c.name ORDER BY MAX(m.ts) DESC
                """
            var query: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK else {
                throw CocoaError(.fileReadCorruptFile)
            }
            defer { sqlite3_finalize(query) }
            var results: [MemoryRecord] = []
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW:
                    let chat = String(cString: sqlite3_column_text(query, 0))
                    let title = String(cString: sqlite3_column_text(query, 1))
                    let count = Int(sqlite3_column_int64(query, 2))
                    let date = Date(timeIntervalSince1970: sqlite3_column_double(query, 3) / 1000)
                    let key = key(chat, source: source)
                    results.append(
                        MemoryRecord(
                            title: title, body: "", category: .people, source: "Feishu", isPrivate: true,
                            occurred: date, contactKey: key, interactions: count))
                case SQLITE_DONE: return results
                default: throw CocoaError(.fileReadUnknown)
                }
            }
        }
    }
}

struct PeopleImport: View {
    var group: PeopleGroup = .friends
    @EnvironmentObject var app: JarvisStore
    @EnvironmentObject var store: MemoryStore
    @ObservedObject private var hub = ConnectorHub.shared
    @Environment(\.deskDismiss) private var dismiss
    @State private var rows: [MemoryRecord] = []
    @State private var query = ""
    @State private var selected = Set<UUID>()
    @State private var loaded = false
    @State private var failed = false
    @State private var selectedSource = "feishu"
    private var accounts: [ConnectorInfo] { hub.items.filter { $0.provider == "feishu" && $0.enabled } }
    private var sourceID: String? { accounts.first { $0.id == selectedSource }?.id ?? accounts.first?.id }
    private var enabled: Bool { sourceID != nil }
    private var known: Set<String> { Set(store.records.compactMap(\.contactKey)) }
    private var available: [MemoryRecord] {
        let hidden = store.memoryIndex.frozenContactKeys
        return rows.filter { !hidden.contains($0.contactKey ?? "") }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(app.t("从飞书导入人物", "Import from Feishu")).deskFont(.title2.bold())
            Text(
                app.t(
                    "仅导入私聊名称、总条数与最后时间，默认私密。飞书启用时，人脉图会从本机缓存统计已选私聊近 30 天的消息数，不读正文。",
                    "Import direct chat names, totals and last activity as private records. With Feishu enabled, People counts the last 30 days of cached messages for selected chats without reading content."
                )
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Label(
                app.t("导入分组", "Import group") + " · " + group.name(app.english),
                deskIcon: group == .family ? "house" : "person.2"
            )
            .deskFont(.callout.weight(.medium))
            if accounts.count > 1 {
                DeskPicker(app.t("飞书账号", "Feishu account"), selection: Binding(
                    get: { sourceID ?? "" }, set: { selectedSource = $0 }
                )) {
                    ForEach(accounts) { item in Text(item.title(app.english)).tag(item.id) }
                }
            }
            if !enabled {
                ContentUnavailableView(
                    app.t("请先在连接器中启用飞书", "Enable Feishu in Connectors first"), deskIcon: SectionID.connectors.icon)
            } else if failed {
                ContentUnavailableView(
                    app.t("无法读取联系人", "Unable to read contacts"),
                    deskIcon: "person.crop.circle.badge.exclamationmark")
            } else if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if available.isEmpty {
                ContentUnavailableView(app.t("没有可导入的私聊", "No direct chats available"), deskIcon: "person.2")
            } else {
                MemorySearch(text: $query, hint: app.t("搜索姓名", "Search names"))
                DeskScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(
                            available.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
                        ) {
                            row in
                            let imported = known.contains(row.contactKey ?? "")
                            Toggle(
                                isOn: Binding(
                                    get: { imported || selected.contains(row.id) },
                                    set: { on in
                                        if on { selected.insert(row.id) } else { selected.remove(row.id) }
                                    })
                            ) {
                                HStack {
                                    MemoryAvatar(row: row, size: 34, tint: PeopleInk.graphite)
                                    Text(row.title).lineLimit(1)
                                    Spacer()
                                    if imported {
                                        Text(app.t("已导入", "Imported"))
                                    } else {
                                        Label(String(row.interactions ?? 0), deskIcon: "bubble.left")
                                    }
                                    Text(row.formattedDate(app.english)).foregroundStyle(.secondary)
                                }
                            }.disabled(imported)
                        }
                    }.padding(6)
                }.deskSheetScroll()
            }
            HStack {
                Spacer()
                Button(app.t("取消", "Cancel")) { dismiss() }.buttonStyle(QuietPill(compact: true)).keyboardShortcut(.cancelAction)
                Button(app.t("导入 \(selected.count) 人", "Import \(selected.count)")) {
                    guard enabled else { return }
                    let contacts = available.filter { selected.contains($0.id) }.map { item in
                        var member = item
                        member.peopleGroup = group
                        return member
                    }
                    if store.insertContacts(contacts) { dismiss() }
                }.buttonStyle(QuietPill()).disabled(selected.isEmpty || !enabled)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).frame(width: 505, height: 510)
            .task(id: sourceID) {
                selected.removeAll()
                rows = []
                loaded = false
                failed = false
                guard let id = sourceID else { return }
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        guard ConnectorAccount(id)?.readable(ConnectorBridge.home) != false else { throw CocoaError(.fileReadNoPermission) }
                        return try PeopleReader.read(root: ConnectorBridge.home.appendingPathComponent(ConnectorAccount.folder(id)), source: id)
                    }.value
                    guard id == sourceID, !Task.isCancelled else { return }
                    rows = result
                    failed = false
                } catch {
                    guard id == sourceID, !Task.isCancelled else { return }
                    failed = true
                }
                loaded = true
            }
    }
}
