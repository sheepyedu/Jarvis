import Foundation

/// Snapshot IDs are the reader's session keys. Exports use namespaced IDs, with
/// an exact title fallback only when the export doesn't provide a session key.
struct WeChatConversation: Identifiable, Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case direct, group, unknown }
    let id: String
    let name: String
    let kind: Kind
}

struct WeChatImportScope: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case all, allow, deny }
    var mode: Mode = .all
    var direct = true
    var group = true
    var peers: Set<String> = []

    func includes(_ id: String, kind: WeChatConversation.Kind) -> Bool {
        switch kind {
        case .direct: guard direct else { return false }
        case .group: guard group else { return false }
        case .unknown: guard direct && group else { return false }
        }
        switch mode {
        case .all: return true
        case .allow: return peers.contains(id)
        case .deny: return !peers.contains(id)
        }
    }

    func summary(_ en: Bool) -> String {
        let types = direct && group ? (en ? "All types" : "所有类型")
            : direct ? (en ? "Direct only" : "仅私聊")
            : group ? (en ? "Groups only" : "仅群聊") : (en ? "None" : "不导入")
        switch mode {
        case .all: return types
        case .allow: return types + (en ? " · Allowlist (\(peers.count))" : " · 白名单 \(peers.count) 个")
        case .deny: return types + (en ? " · Blocklist (\(peers.count))" : " · 黑名单 \(peers.count) 个")
        }
    }

    /// Bind a running pass to the actual chat selection, not sync timestamps.
    static func dreamScope(_ source: String, root: URL) -> String? {
        let scope: Self
        switch source {
        case "wechat":
            guard let current = try? load(root) else { return "unreadable" }
            scope = current
        case "wechat-export":
            guard let receipt = ExtraSource.info(source)?.receipt(root) else { return "unreadable" }
            scope = receipt.wechatScope ?? Self()
        default: return nil
        }
        return WorkLaunch.digest([scope.mode.rawValue, String(scope.direct), String(scope.group)] + scope.peers.sorted())
    }

    static let maxBytes = 4 * 1024 * 1024
    static func file(_ root: URL) -> URL { root.appendingPathComponent("wechat/import-scope.json") }

    /// Only a missing preference means the pre-scope default. Never broaden
    /// access on an unreadable, malformed or symlinked preference.
    static func load(_ root: URL) throws -> Self {
        let url = file(root)
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return Self() }
            throw MemoryTools.Issue.unavailable
        }
        let data = try LocalConnector.read(url, max: maxBytes)
        let scope = try JSONDecoder().decode(Self.self, from: data)
        guard !scope.peers.contains("") else { throw MemoryTools.Issue.unavailable }
        return scope
    }

    func save(_ root: URL) throws {
        let url = Self.file(root)
        let folder = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder.resolvingSymlinksInPath() == folder.standardizedFileURL,
              url.resolvingSymlinksInPath() == url.standardizedFileURL else { throw MemoryTools.Issue.unavailable }
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= Self.maxBytes else { throw LocalConnector.Problem.size }
        let temp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: bytes, attributes: [.posixPermissions: 0o600]),
              rename(temp.path, url.path) == 0 else { throw MemoryTools.Issue.unavailable }
    }
}
