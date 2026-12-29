import CryptoKit
import Darwin
import Foundation

// Only this record goes into the Keychain. The short-lived bearer and identity
// display fields never need to survive a process restart.
struct FinanceCredential: Codable {
    enum Phase: String, Codable { case ready, p1Only, p2Pending }
    let ref: String
    let accountID: String
    let sessionID: String
    let sessionExpiresAt: Date
    let scopes: [String]
    let token: String
    let generation: Int
    var phase: Phase = .ready
    var attempts = 0
    var retryAt: Date?
}

// Isolated to FinanceEngine. A second GUI process must not rotate the same
// refresh token. Keep the lock on a stable inode, never on the replaced index.
final class FinanceStorage {
    struct Active: Codable, Equatable {
        let ref: String
        let deadline: Date
    }
    private struct Index: Codable {
        var active: Active?
        var retired = Set<String>()
    }

    let keys: any FinanceKeys
    let directory: URL
    private var lock: Int32 = -1
    private var file: URL { directory.appendingPathComponent("state.json") }
    private var index = Index()
    var active: Active? { index.active }

    init(config: FinanceConfig, keys: any FinanceKeys, root: URL? = nil) {
        self.keys = keys
        let scope = FinanceConfig.origin + "/" + config.clientID
        let name = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let base = root ?? URL.applicationSupportDirectory.appendingPathComponent("local.jarvis.desktop/Finance")
        directory = base.appendingPathComponent(name)
    }

    deinit { if lock >= 0 { close(lock) } }

    func acquire() throws {
        guard lock < 0 else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("writer.lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw FinanceFailure.storage }
        do {
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw FinanceFailure.storage }
            do {
                index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: file))
            } catch CocoaError.fileReadNoSuchFile { index = Index() }
            if let active, index.retired.contains(active.ref) { throw FinanceFailure.storage }
            lock = fd
        } catch {
            close(fd)
            throw FinanceFailure.storage
        }
        collect()
    }

    private func update(_ mutation: (inout Index) -> Void) throws {
        guard lock >= 0 else { throw FinanceFailure.storage }
        var next = index
        mutation(&next)
        do {
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            index = next
        } catch { throw FinanceFailure.storage }
    }

    // Reserve a cleanup-only reference *before* creating the device key.
    func reserve() throws -> String {
        try acquire()
        guard active == nil else { throw FinanceFailure.storage }
        collect()
        let ref = UUID().uuidString
        try update { $0.retired.insert(ref) }
        return ref
    }

    func activate(_ ref: String, deadline: Date) throws {
        guard active == nil, index.retired.contains(ref) else { throw FinanceFailure.storage }
        try update {
            $0.retired.remove(ref)
            $0.active = Active(ref: ref, deadline: deadline)
        }
    }

    func tightenDeadline(_ active: Active, to deadline: Date) throws {
        guard self.active == active else { throw FinanceFailure.expired }
        if deadline < active.deadline {
            try update { $0.active = Active(ref: active.ref, deadline: deadline) }
        }
    }

    func read(_ ref: String) throws -> FinanceCredential {
        guard active?.ref == ref, let data = try keys.read(ref: ref),
              let record = try? JSONDecoder().decode(FinanceCredential.self, from: data),
              record.ref == ref, record.scopes == ["account.me.read"], !record.token.isEmpty
        else { throw FinanceFailure.expired }
        return record
    }

    func save(_ record: FinanceCredential) throws {
        guard active?.ref == record.ref || index.retired.contains(record.ref) else { throw FinanceFailure.storage }
        try keys.put(JSONEncoder().encode(record), ref: record.ref)
    }

    func retire(_ ref: String) throws {
        guard active?.ref == ref else { return }
        do {
            try update {
                $0.active = nil
                $0.retired.insert(ref)
            }
        } catch {
            // A disk full error must not turn a confirmed logout into a
            // recoverable session. Require proof of local deletion instead.
            try keys.remove(ref: ref)
            guard try keys.read(ref: ref) == nil else { throw FinanceFailure.localLogout }
            index.active = nil
            index.retired.insert(ref)
        }
    }

    func collect() {
        var cleared = Set<String>()
        for ref in index.retired where active?.ref != ref {
            do {
                try keys.remove(ref: ref)
                try keys.dropKey(ref: ref)
                cleared.insert(ref)
            } catch { continue } // Locked: keep the tombstone until next launch.
        }
        if !cleared.isEmpty { try? update { $0.retired.subtract(cleared) } }
    }
}
