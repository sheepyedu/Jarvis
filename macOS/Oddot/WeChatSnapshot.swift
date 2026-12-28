import CryptoKit
import Foundation
import SQLite3

#if ODDOT_ZSTD
    @_silgen_name("ZSTD_decompress") private func unpackZstd(
        _ output: UnsafeMutableRawPointer?, _ capacity: Int,
        _ input: UnsafeRawPointer?, _ length: Int
    ) -> Int
#endif

/// Read only the reader's existing plaintext export. No process, network, key store
/// or chat application's live container is needed for any operation here.
enum WeChatSnapshot {
    typealias ErrorCode = MemoryTools.Issue
    static func marker(_ root: URL) -> URL { root.appendingPathComponent("wechat/dreaming-v1") }
    static func permitted(_ root: URL) -> Bool {
        guard let grant = try? LocalConnector.read(marker(root), max: 128),
            (try? WeChatImportScope.load(root)) != nil,
            let package = try? WeChatPackage(WeChatPackage.path(root)),
            grant == Data(package.digest.utf8),
            !FileManager.default.fileExists(atPath: root.appendingPathComponent("wechat/paused").path)
        else { return false }
        return true
    }
    static func configure(_ root: URL, enabled: Bool) throws {
        let url = marker(root)
        let fm = FileManager.default
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == url.deletingLastPathComponent().path,
            url.resolvingSymlinksInPath().path == url.path
        else { throw ErrorCode.unavailable }
        if !enabled {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            return
        }
        let package = try WeChatPackage(WeChatPackage.path(root))
        let source = try directory(root)
        guard !source.files.isEmpty else { throw ErrorCode.unavailable }
        let data = Data(package.digest.utf8)
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func directory(_ root: URL) throws -> (contacts: URL, files: [URL]) {
        let base: URL
        if root.path == ConnectorBridge.home.path {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let envDir = ProcessInfo.processInfo.environment["ODDOT_WECHAT_DECRYPTED_DIR"]
                .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let candidates = [
                envDir,
                home.appendingPathComponent(".local/share/oddot-wechat-bridge/decrypted"),
                home.appendingPathComponent(".local/share/wechat-mcp/decrypted"),
            ].compactMap { $0 }
            base = candidates.first {
                FileManager.default.fileExists(atPath: $0.appendingPathComponent("message").path)
            } ?? home.appendingPathComponent(".local/share/oddot-wechat-bridge/decrypted")
        } else {
            // Never read the logged-in user's files when executing a sandboxed replay.
            // Canonicalize the profile itself (/var is an OS alias for /private/var).
            // SQLite still rejects symlinks below this profile, including snapshot files.
            guard let path = realpath(root.path, nil) else { throw ErrorCode.unavailable }
            defer { free(path) }
            base = URL(fileURLWithPath: String(cString: path), isDirectory: true).appendingPathComponent(
                "wechat/snapshot")
        }
        let messages = base.appendingPathComponent("message")
        func literal(_ url: URL) -> Bool {
            guard let path = realpath(url.path, nil) else { return false }
            defer { free(path) }
            return String(cString: path) == url.path
        }
        guard literal(messages) else { throw ErrorCode.unavailable }
        let files = try FileManager.default.contentsOfDirectory(at: messages, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.wholeMatch(of: #/message_[0-9]+\.db/#) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let contact = base.appendingPathComponent("contact/contact.db")
        guard !files.isEmpty, files.count <= 128 else { throw ErrorCode.unavailable }
        for f in files + [contact] {
            let info = try f.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                literal(f)
            else { throw ErrorCode.unavailable }
        }
        return (contact, files)
    }

    private static func scan(
        _ db: OpaquePointer, _ sql: String, _ times: [Int64] = [], each: (OpaquePointer) throws -> Void
    ) throws {
        var q: OpaquePointer?
        defer { sqlite3_finalize(q) }
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK, let s = q, sqlite3_stmt_readonly(s) == 1 else {
            throw ErrorCode.unavailable
        }
        for (i, t) in times.enumerated() {
            guard sqlite3_bind_int64(s, Int32(i + 1), t) == SQLITE_OK else { throw ErrorCode.unavailable }
        }
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(s) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try each(s)
            default: throw ErrorCode.unavailable
            }
        }
    }
    private static func text(_ s: OpaquePointer, _ i: Int32) -> String {
        guard let p = sqlite3_column_text(s, i) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(s, i))), as: UTF8.self)
    }
    private static func content(_ s: OpaquePointer) throws -> String {
        let n = Int(sqlite3_column_bytes(s, 4))
        guard n > 0, n <= 4 * 1024 * 1024 else { return "" }
        if sqlite3_column_type(s, 4) == SQLITE_TEXT { return text(s, 4) }
        guard let bytes = sqlite3_column_blob(s, 4) else { return "" }
        if n >= 4, bytes.loadUnaligned(as: UInt32.self) == 0xFD2F_B528 {
            #if ODDOT_ZSTD
                var output = [UInt8](repeating: 0, count: 1024 * 1024)
                let length = output.withUnsafeMutableBytes { unpackZstd($0.baseAddress, $0.count, bytes, n) }
                guard length >= 0 && length <= output.count else { throw ErrorCode.unavailable }
                return String(decoding: output.prefix(length), as: UTF8.self)
            #else
                throw ErrorCode.unavailable
            #endif
        }
        return String(bytes: UnsafeRawBufferPointer(start: bytes, count: n), encoding: .utf8) ?? ""
    }
    private struct Directory {
        var names = [String: String]()
        var groups = Set<String>()
        var aliases = [String: Set<String>]()
        func display(_ id: String) -> String {
            if id == "filehelper" { return "文件传输助手" }
            return names[id] ?? (id.hasSuffix("@chatroom") ? "微信群聊" : "微信联系人")
        }
    }
    private static func names(_ url: URL) throws -> Directory {
        try MemoryTools.withReadOnlyDatabase(path: url.path) { db in
            var people = Directory()
            try scan(db, "SELECT username,remark,nick_name FROM contact WHERE delete_flag=0 AND verify_flag=0") { s in
                let id = text(s, 0)
                guard !id.isEmpty, !id.hasPrefix("gh_") else { return }
                let labels = [text(s, 1), text(s, 2)].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0 != id && !$0.hasPrefix("wxid_") && !$0.contains("@chatroom") }
                if let value = labels.first { people.names[id] = String(value.prefix(100)) }
                if id.hasSuffix("@chatroom") {
                    people.groups.insert(id)
                } else {
                    for label in labels { people.aliases[label, default: []].insert(id) }
                }
            }
            return people
        }
    }
    private static func table(_ peer: String) -> String {
        // A table naming convention in the existing export, never an authentication decision.
        "Msg_" + Insecure.MD5.hash(data: Data(peer.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func tables(_ db: OpaquePointer, people: Directory, scope: WeChatImportScope) throws -> [String: String] {
        var names = Set<String>()
        try scan(db, "SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Msg_*'") { s in
            let name = text(s, 0)
            if name.wholeMatch(of: #/Msg_[a-f0-9]{32}/#) != nil { names.insert(name) }
        }
        var result = [String: String]()
        try scan(db, "SELECT user_name FROM Name2Id WHERE is_session=1") { s in
            let peer = text(s, 0)
            let group = peer.hasSuffix("@chatroom")
            guard !peer.isEmpty, !peer.hasPrefix("gh_"),
                  group || people.names[peer] != nil || peer == "filehelper",
                  scope.includes(peer, kind: group ? .group : .direct) else { return }
            let key = table(peer)
            if names.contains(key) { result[peer] = key }
        }
        return result
    }

    /// Let the user change an existing selection without reading message bodies
    /// or requiring the separate Dreaming grant.
    static func conversations(root: URL) throws -> [WeChatConversation] {
        _ = try WeChatPackage(WeChatPackage.path(root))
        let dir = try directory(root)
        let people = try names(dir.contacts)
        var ids = Set<String>()
        for file in dir.files {
            try MemoryTools.withReadOnlyDatabase(path: file.path) { db in
                ids.formUnion(try tables(db, people: people, scope: .init()).keys)
            }
        }
        return ids.map { WeChatConversation(id: $0, name: people.display($0),
                                            kind: $0.hasSuffix("@chatroom") ? .group : .direct) }
    }

    /// A stable account is the one sender common to different private conversations.
    /// Until confirmed, unknown senders are never asserted to be the owner.
    private static func owner(_ db: OpaquePointer, _ conversations: [String: String], _ people: Directory) throws
        -> String?
    {
        var counts = [String: Int]()
        for peer in conversations.keys.sorted() where !peer.contains("@") && people.names[peer] != nil {
            guard let table = conversations[peer] else { continue }
            try scan(
                db,
                "SELECT DISTINCT n.user_name FROM \(table) m JOIN Name2Id n ON n.rowid=m.real_sender_id WHERE m.local_type=1"
            ) { s in
                let sender = text(s, 0)
                if sender != peer && !sender.isEmpty { counts[sender, default: 0] += 1 }
            }
            if counts.count > 1 { return nil }
            if let first = counts.first, first.value >= 4 { return first.key }
        }
        return counts.count == 1 && (counts.first?.value ?? 0) >= 2 ? counts.first?.key : nil
    }

    struct Message {
        let key: String, title: String, body: String, date: Date, mine: Bool?
        let chat: String, sender: String
    }
    static func read(
        root: URL, start: Date, end: Date, matching query: String? = nil, chat: String = "", chatType: String? = nil,
        changedTables: Set<String>? = nil, consume: (Message) throws -> Void
    ) throws {
        guard permitted(root) else { throw ErrorCode.unavailable }
        try scanMessages(
            root: root, start: start, end: end, matching: query, chat: chat, chatType: chatType,
            changedTables: changedTables, consume: consume)
        guard permitted(root) else { throw ErrorCode.unavailable }
    }

    /// Local search in the imported connector never triggers upstream refresh. A
    /// search does not grant AI access, and its results never enter a transcript.
    static func searchLocal(_ term: String, root: URL) throws -> [WeChatQuery.Hit] {
        guard WeChatQuery.keyword(term) != nil, (try? WeChatPackage(WeChatPackage.path(root))) != nil
        else { throw WeChatQuery.Failure.unavailable }
        var selected = [Message]()
        try scanMessages(root: root, start: Date(timeIntervalSince1970: 0), end: Date(), matching: term) { item in
            guard item.body.localizedCaseInsensitiveContains(term) else { return }
            selected.append(item)
            selected.sort { $0.date == $1.date ? $0.key < $1.key : $0.date > $1.date }
            if selected.count > 10 { selected.removeLast() }
        }
        return selected.map { item in
            let found = item.body.range(of: term, options: .caseInsensitive)
            let begin =
                found.flatMap { item.body.index($0.lowerBound, offsetBy: -50, limitedBy: item.body.startIndex) }
                ?? item.body.startIndex
            return WeChatQuery.Hit(
                time: Int(item.date.timeIntervalSince1970), chat: MemoryTools.excerpt(item.chat),
                sender: MemoryTools.excerpt(item.sender),
                body: MemoryTools.excerpt(String(item.body[begin...].prefix(240))), mine: item.mine)
        }
    }
    private static func scanMessages(
        root: URL, start: Date, end: Date, matching query: String?, chat: String = "", chatType: String? = nil,
        changedTables: Set<String>? = nil, consume: (Message) throws -> Void
    ) throws {
        guard start < end else { throw ErrorCode.unavailable }
        let scope = try WeChatImportScope.load(root)
        let dir = try directory(root)
        let people = try names(dir.contacts)
        let bounds = [Int64(ceil(start.timeIntervalSince1970)), Int64(ceil(end.timeIntervalSince1970))]
        var ids = Set<String>()
        for file in dir.files {
            try MemoryTools.withReadOnlyDatabase(path: file.path) { db in
                let keys = try tables(db, people: people, scope: scope)
                let mine = try owner(db, keys, people)
                for (peer, t) in keys {
                    if let changedTables, !changedTables.contains(tableKey(file, t)) { continue }
                    let group = peer.hasSuffix("@chatroom")
                    if let chatType, (chatType == "group") != group { continue }
                    let label = people.display(peer)
                    if !chat.isEmpty && !label.localizedCaseInsensitiveContains(chat)
                        && people.aliases[chat]?.contains(peer) != true
                    {
                        continue
                    }
                    let sql = """
                        SELECT m.local_id,m.server_id,m.create_time,n.user_name,m.message_content
                        FROM \(t) m LEFT JOIN Name2Id n ON m.real_sender_id=n.rowid
                        WHERE m.local_type=1 AND m.create_time>=?1 AND m.create_time<?2
                        """
                    try scan(db, sql, bounds) { s in
                        let sender = text(s, 3)
                        let fromMe: Bool? =
                            sender.isEmpty ? nil : (mine.map { $0 == sender } ?? (sender == peer ? false : nil))
                        var body = try content(s)
                        if group, let range = body.range(of: ":\n"), body[..<range.lowerBound] == sender[...] {
                            body = String(body[range.upperBound...])
                        }
                        let title =
                            (group ? "群聊 · " : "单聊 · ") + label + " · "
                            + (fromMe == true ? "我" : people.display(sender))
                        if let query, !query.isEmpty, !title.localizedCaseInsensitiveContains(query),
                            !body.localizedCaseInsensitiveContains(query)
                        {
                            return
                        }
                        guard !body.isEmpty else { return }
                        let sid = sqlite3_column_int64(s, 1)
                        let key =
                            t + ":"
                            + (sid != 0 ? "s\(sid)" : file.lastPathComponent + ":l\(sqlite3_column_int64(s,0))")
                        guard ids.insert(key).inserted else { return }
                        let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(s, 2)))
                        try consume(
                            Message(
                                key: key, title: title, body: body, date: date, mine: fromMe, chat: label,
                                sender: fromMe == true ? "我" : people.display(sender)))
                    }
                }
            }
        }
        guard try WeChatImportScope.load(root) == scope else { throw ErrorCode.unavailable }
    }

    /// Count text metadata from the authorized chats only.
    static func messageHours(root: URL, day: DateInterval, calendar: Calendar) throws -> [Int] {
        guard permitted(root) else { throw ErrorCode.unavailable }
        let scope = try WeChatImportScope.load(root)
        let dir = try directory(root)
        let people = try names(dir.contacts)
        let bounds = [Int64(ceil(day.start.timeIntervalSince1970)), Int64(ceil(day.end.timeIntervalSince1970))]
        var seen = Set<String>()
        var totals = Array(repeating: 0, count: 24)
        for file in dir.files {
            try Task.checkCancellation()
            try MemoryTools.withReadOnlyDatabase(path: file.path) { db in
                for t in try tables(db, people: people, scope: scope).values {
                    let sql = """
                        SELECT m.local_id,m.server_id,m.create_time
                        FROM \(t) m
                        WHERE m.local_type=1 AND m.create_time>=?1 AND m.create_time<?2
                        """
                    try scan(db, sql, bounds) { s in
                        let server = sqlite3_column_int64(s, 1)
                        let key = t + ":" + (server != 0 ? "s\(server)" : file.lastPathComponent + ":l\(sqlite3_column_int64(s,0))")
                        guard seen.insert(key).inserted else { return }
                        let stamp = Date(timeIntervalSince1970: Double(sqlite3_column_int64(s, 2)))
                        let hour = calendar.component(.hour, from: stamp)
                        if totals.indices.contains(hour) { totals[hour] += 1 }
                    }
                }
            }
        }
        guard permitted(root), try WeChatImportScope.load(root) == scope else { throw ErrorCode.unavailable }
        return totals
    }

    // A newly imported chat can be years older than the newest message.
    // Fold the scoped table counts into the existing metadata scan, so a
    // regular refresh need not decode the entire message archive again.
    struct Inventory: Sendable {
        var latest: Date?
        var tables: [String: String]
        let revision: String
    }

    private static func tableKey(_ file: URL, _ table: String) -> String {
        DreamInputs.reference("wechat-table", file.lastPathComponent + "/" + table)
    }

    static func latestText(_ root: URL) throws -> Date? { try inventory(root).latest }

    static func inventory(_ root: URL) throws -> Inventory {
        guard permitted(root) else { throw ErrorCode.unavailable }
        let scope = try WeChatImportScope.load(root)
        let dir = try directory(root)
        let people = try names(dir.contacts)
        var last: Int64 = 0
        var versions = [String: String]()
        let until = Int64(Date().timeIntervalSince1970) + 1
        for file in dir.files {
            try MemoryTools.withReadOnlyDatabase(path: file.path) { db in
                for t in try tables(db, people: people, scope: scope).values {
                    try scan(
                        db, "SELECT MAX(create_time),COUNT(*),MAX(local_id),MIN(create_time) FROM \(t) WHERE local_type=1 AND create_time<?1",
                        [until]
                    ) { s in
                        last = max(last, sqlite3_column_int64(s, 0))
                        let metadata = (0...3).map { String(sqlite3_column_int64(s, Int32($0))) }
                        versions[tableKey(file, t)] = DreamInputs.reference("wechat-version", metadata.joined(separator: "/"))
                    }
                }
            }
        }
        guard permitted(root), try WeChatImportScope.load(root) == scope else { throw ErrorCode.unavailable }
        let stamps = versions.keys.sorted().map { $0 + versions[$0]! }.joined()
        return Inventory(latest: last > 0 ? Date(timeIntervalSince1970: Double(last)) : nil,
                         tables: versions, revision: DreamInputs.reference("wechat-import", stamps))
    }
    // A display name may contain decorative punctuation, emoji and spaces.
    // Require full normalized equality on both sides, never a substring match.
    static func identityLabel(_ value: String) -> String {
        let plain = value.precomposedStringWithCompatibilityMapping.lowercased()
        let label = String(plain.filter { $0.isNumber || $0.isLetter })
        return label.count >= 2 ? label : plain
    }
    static func recent(root: URL, names requests: [String: String], at now: Date) throws -> [String: Int] {
        guard permitted(root) else { throw ErrorCode.unavailable }
        let scope = try WeChatImportScope.load(root)
        let dir = try directory(root)
        let book = try names(dir.contacts)
        var selected = [String: String]()
        var aliases = [String: Set<String>]()
        for (label, ids) in book.aliases {
            let key = identityLabel(label)
            if !key.isEmpty { aliases[key, default: []].formUnion(ids) }
        }
        let requested = Dictionary(grouping: requests.keys, by: { identityLabel(requests[$0] ?? "") })
        for (key, ids) in requested where ids.count == 1 {
            if let peers = aliases[key], peers.count == 1, let peer = peers.first { selected[ids[0]] = peer }
        }
        let assignments = Dictionary(grouping: selected.keys, by: { selected[$0] ?? "" })
        selected = selected.filter { assignments[$0.value]?.count == 1 }
        var counts = [String: Int]()
        let period = [Int64(ceil(now.timeIntervalSince1970 - 30 * 86400)), Int64(ceil(now.timeIntervalSince1970))]
        for file in dir.files {
            try MemoryTools.withReadOnlyDatabase(path: file.path) { db in
                let valid = try tables(db, people: book, scope: scope)
                for (id, peer) in selected {
                    guard let t = valid[peer] else { continue }
                    try scan(
                        db,
                        "SELECT COUNT(*) FROM \(t) WHERE create_time>=?1 AND create_time<?2 AND local_type NOT IN (10000,10002)",
                        period
                    ) { s in
                        counts[id, default: 0] += Int(sqlite3_column_int64(s, 0))
                    }
                }
            }
        }
        guard permitted(root), try WeChatImportScope.load(root) == scope else { throw ErrorCode.unavailable }
        return counts
    }
}

extension MemoryTools {
    func wechatSearch(_ args: Arguments) throws -> Object {
        let from = args.day?.start ?? Date(timeIntervalSince1970: 0)
        let to = args.day?.end ?? Date()
        let budget = args.offset + args.limit + 1
        guard budget <= 100_100 else { throw Issue.invalidArguments }
        var hits = [WeChatSnapshot.Message]()
        func newest(_ a: WeChatSnapshot.Message, _ b: WeChatSnapshot.Message) -> Bool {
            a.date == b.date ? a.key < b.key : a.date > b.date
        }
        let chat = (args.values["chat"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        try WeChatSnapshot.read(
            root: root, start: from, end: to, matching: args.query, chat: chat,
            chatType: args.values["chat_type"] as? String
        ) { row in
            hits.append(row)
            if hits.count >= max(budget * 2, 512) {
                hits.sort(by: newest)
                hits.removeSubrange(budget...)
            }
        }
        let values: [Object] = hits.sorted(by: newest).dropFirst(args.offset).prefix(args.limit + 1).map { row in
            let match = row.body.range(of: args.query, options: .caseInsensitive)
            let offset =
                match.flatMap { row.body.index($0.lowerBound, offsetBy: -48, limitedBy: row.body.startIndex) }
                ?? row.body.startIndex
            var value: Object = [
                "ref": DreamInputs.reference("wechat", row.key),
                "date": Self.iso(row.date), "title": Self.excerpt(row.title),
                "excerpt": Self.excerpt(String(row.body[offset...].prefix(280))),
            ]
            value["mine"] = row.mine
            return value
        }
        var result = args.page(values)
        result["source"] = "wechat"
        result["cached"] = true
        return result
    }
}
