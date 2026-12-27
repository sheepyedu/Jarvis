import CryptoKit
import Foundation

/// A disposable, per-pairing index. Never a source of truth or a substitute for
/// the durable queue. Only the app holding this pairing's Keychain identity can
/// open it. Normal key rotation and re-pairing make old ciphertext unusable.
public struct MobilePreviewCache: Sendable {
    public let url: URL
    private let key: SymmetricKey
    private static let limit = 2 * 1024 * 1024
    private static let lifetime: TimeInterval = 7 * 24 * 3600

    public init(url: URL, deviceID: String, macIK: Data, identity: MobileIdentity) {
        self.url = url
        key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: identity.agreement.rawRepresentation),
            salt: macIK, info: Data(("jarvis-mobile-preview-v1/" + deviceID).utf8),
            outputByteCount: 32)
    }

    struct Preview: Codable, Sendable {
        let saved: Date
        var index: SyncSnapshot
    }

    // Use an allowlist. No full conversations, attachments, origins, photos,
    // approval payloads, private reminders, reports, transcripts or permissions.
    static func index(_ source: SyncSnapshot) -> SyncSnapshot {
        let chats = source.chats.prefix(80).map { row in
            MobileChat(id: row.id, title: String((row.customTitle ?? row.title).prefix(120)),
                       pinnedAt: row.pinnedAt, archivedAt: row.archivedAt, updated: row.updated,
                       entryCount: row.entryCount)
        }
        let todos = source.todos.lazy.filter {
            $0.privateTaskID == nil && $0.text.utf8.count <= 4096
        }.prefix(256).map { row in
            MobileTodo(id: row.id, text: row.text, due: row.due, priority: row.priority,
                       created: row.created, finished: row.finished, rev: row.rev)
        }
        let memories = source.memories.lazy.filter {
            !$0.isPrivate && !$0.isFrozen && $0.privateReminder == nil
        }.prefix(512).map { row in
            MobileMemory(id: row.id, title: String(row.title.prefix(120)), category: row.category,
                         updated: row.updated, state: row.state, pinned: row.pinned,
                         interactions: row.interactions, peopleGroup: row.peopleGroup,
                         heatOverride: row.heatOverride, lastActivity: row.lastActivity, rev: row.rev)
        }
        let work = source.workSessions.prefix(64).map { row in
            MobileWorkSession(id: row.id, agent: row.agent, title: String(row.title.prefix(120)),
                              access: row.access, isRemote: row.isRemote, status: row.status,
                              startedAt: row.startedAt, updated: row.updated, archived: row.archived)
        }
        return .init(chats: chats, todos: Array(todos), memories: Array(memories), workSessions: work)
    }

    func encode(_ source: SyncSnapshot, now: Date = Date()) throws -> Data {
        let value = Preview(saved: now, index: Self.index(source))
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= Self.limit - 28,
              let sealed = try AES.GCM.seal(bytes, using: key).combined else { throw SyncError.inconsistentSnapshot }
        return sealed
    }

    func load(now: Date = Date()) -> Preview? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.limit,
              let data = try? Data(contentsOf: url),
              let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key),
              let decoded = try? JSONDecoder().decode(Preview.self, from: plain),
              (0...Self.lifetime).contains(now.timeIntervalSince(decoded.saved)) else { return nil }
        return decoded
    }

    func save(_ bytes: Data) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: url, options: .atomic)
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}
