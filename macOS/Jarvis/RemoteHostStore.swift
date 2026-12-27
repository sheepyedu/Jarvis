import Foundation
import Combine
import CryptoKit
import SwiftUI

enum RemoteConnectionPhase: String, Codable, Sendable {
    case idle, connecting, connected, reconnecting, failed, authRequired, hostKeyChanged, serverReplaced
}

struct RemoteHostRuntimeState: Equatable, Sendable {
    var phase: RemoteConnectionPhase = .idle
    var attempt: Int = 0
    var nextRetryAt: Date? = nil
    var downSince: Date? = nil
    var lastConnectedAt: Date? = nil
    var connectingSlow: Bool = false
    var message: String = ""
    var capabilities: Set<String> = []
    var deferredUpgrade: Bool = false
}

struct ChatRemoteContext: Equatable, Hashable, Sendable {
    let serverID: String
    let serverInstanceID: String
    let workspacePath: String
}

private struct ChatRemoteContextKey: EnvironmentKey { static let defaultValue: ChatRemoteContext? = nil }
extension EnvironmentValues {
    var chatRemoteContext: ChatRemoteContext? {
        get { self[ChatRemoteContextKey.self] }
        set { self[ChatRemoteContextKey.self] = newValue }
    }
}

struct SshReconnectLadder: Sendable {
    static let activeBackoffSeconds: [Double] = [1, 2, 5, 5, 10, 10, 10, 30, 30]
    static let idleBackoffSeconds: [Double] = [60, 120, 300]
    static let statusProbeSeconds: [Double] = [3, 6, 12, 30, 60]
    static let stableConnectionSeconds: Double = 60
    static let connectTimeoutSeconds: Double = 30
    static let uiSlowConnectSeconds: Double = 20
    static let deployTimeoutSeconds: Double = 180
    static let wakeProbeDelaysSeconds: [Double] = [8, 17]

    static func delay(attempt: Int, idle: Bool = false, jitterFraction: Double = Double.random(in: 0...0.2)) -> Double {
        let ladder = idle ? idleBackoffSeconds : activeBackoffSeconds
        return ladder[min(max(attempt, 0), ladder.count - 1)] * (1 + min(max(0, jitterFraction), 0.2))
    }
    static func isClockJump(elapsed: Double, expectedHeartbeat: Double) -> Bool {
        elapsed > expectedHeartbeat * 1.5
    }
    static func classifyError(_ message: String) -> RemoteConnectionPhase {
        let text = message.lowercased()
        if ["host key changed", "host key has changed", "remote host identification has changed",
            "host key verification failed", "主机指纹", "主机密钥"].contains(where: text.contains) { return .hostKeyChanged }
        if ["auth failure", "permission denied", "authentication failed", "配对凭据", "unauthorized",
            "identity_refused"].contains(where: text.contains) { return .authRequired }
        if ["server replaced", "host_reinstalled", "host_identity_changed", "identity_mismatch",
            "incumbent_identity_changed", "服务实例已更换", "服务身份"].contains(where: text.contains) { return .serverReplaced }
        return .reconnecting
    }
    static func shouldGiveUp(failedHandshakes: Int) -> Bool { failedHandshakes >= activeBackoffSeconds.count }
    static func isRetryable(_ phase: RemoteConnectionPhase) -> Bool {
        ![.authRequired, .hostKeyChanged, .serverReplaced].contains(phase)
    }
}

struct CalmStatusReveal: Equatable, Sendable {
    let revealDelay: TimeInterval
    let minVisible: TimeInterval
    let healthyHold: TimeInterval
    private(set) var visible: Bool = false
    private(set) var downSince: Date? = nil
    private(set) var shownAt: Date? = nil
    private(set) var healthySince: Date? = nil

    init(revealDelay: TimeInterval, minVisible: TimeInterval = 2.0, healthyHold: TimeInterval = 1.0) {
        self.revealDelay = revealDelay
        self.minVisible = minVisible
        self.healthyHold = healthyHold
    }
    @discardableResult mutating func update(isDown: Bool, now: Date = Date()) -> Bool {
        if isDown {
            healthySince = nil
            if downSince == nil { downSince = now }
            if !visible, now.timeIntervalSince(downSince ?? now) >= revealDelay {
                visible = true
                shownAt = now
            }
        } else {
            if visible && healthySince == nil { healthySince = now }
            if !visible || (now.timeIntervalSince(shownAt ?? now) >= minVisible &&
                            now.timeIntervalSince(healthySince ?? now) >= healthyHold) {
                visible = false
                downSince = nil
                shownAt = nil
                healthySince = nil
            }
        }
        return visible
    }
}


enum RemoteHostContact: String, Codable, Sendable { case live, unverifiable, refused, retired, offline }
enum RemoteLivenessVerdict: String, Codable, Sendable { case live, exited, unverifiable }
struct RemoteAgentStatus: Codable, Hashable, Sendable {
    var installed: Bool
    var version: String?
    var login: String?
    var path: String?
}

struct RemoteServerProfile: Identifiable, Codable, Hashable, Sendable {
    let id: String
    var label = "", sshAlias = "", hostname = "", port = 22, username = "", identityFile = "", proxyJump = ""
    var defaultWorkDir = "~", codexDataDir = "~/.codex"
    var hostKeyFingerprint: String?
    var sshEnabled = true, syncRemoteCodex = false
    var allowWorkChat = true, allowWorkTerminal = true, allowCollaboration = true
    var contact: RemoteHostContact = .offline
    var lastVerifiedAt: Date?
    var daemonVersion: String?
    var detectedAgents: [WorkAgent: RemoteAgentStatus] = [:]
    var serverInstanceID: String?
    var resolvedCodexHome: String?
    var daemonPort: Int?
    var runtimeHostID: String?
    var destination: String { sshAlias.isEmpty ? hostname : sshAlias }
    var endpoint: String { (username.isEmpty ? "" : username + "@") + hostname + ":" + String(port) }
    var connectionKey: [String] { [id, hostname, username, sshAlias, String(port), identityFile, proxyJump] }
    var valid: Bool {
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil && !value.contains("\n")
        }
        return UUID(uuidString:id) != nil && !label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            && (1...65535).contains(port) && matches(hostname, #"^[A-Za-z0-9_:][A-Za-z0-9_.:%-]*$"#)
            && (sshAlias.isEmpty || matches(sshAlias, #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#))
            && (username.isEmpty || matches(username, #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#))
            && !proxyJump.contains(",-") && (proxyJump.isEmpty || matches(proxyJump, #"^[A-Za-z0-9_\[][A-Za-z0-9_:.\[\]@,-]*$"#))
            && [identityFile, defaultWorkDir, codexDataDir].allSatisfy { $0.rangeOfCharacter(from:.controlCharacters) == nil }
            && Self.validPath(defaultWorkDir) && Self.validPath(codexDataDir)
    }
    static func validPath(_ value: String) -> Bool {
        (value == "~" || value.hasPrefix("~/") || value.hasPrefix("/")) &&
            value.utf8.count <= 4096 && value.rangeOfCharacter(from:.controlCharacters) == nil
    }
    func verify(fingerprint: String, instance: String? = nil) throws {
        guard fingerprint.hasPrefix("SHA256:"), fingerprint.count > 16,
              hostKeyFingerprint == nil || hostKeyFingerprint == fingerprint else {
            throw RemoteFailure.untrusted("SSH 主机指纹已改变，连接已暂停。请核实新主机后重新添加。")
        }
        if let instance, instance.isEmpty || (serverInstanceID != nil && serverInstanceID != instance) {
            throw RemoteFailure.untrusted("远端服务身份不匹配，已暂停投递。")
        }
    }
    var target: [String: Any] {
        ["id": id, "label": label, "online": contact == .live, "status": contact.rawValue,
         "agents": WorkAgent.allCases.filter { detectedAgents[$0]?.installed == true }.map(\.rawValue),
         "defaultWorkDir": defaultWorkDir, "allowWorkChat": sshEnabled && allowWorkChat,
         "allowCollaboration": sshEnabled && allowCollaboration, "memory_scope": "off"]
    }
}

enum RemoteFailure: LocalizedError {
    case untrusted(String), service(String), disconnected(String)
    var errorDescription: String? {
        switch self { case .untrusted(let text), .service(let text), .disconnected(let text): return text }
    }
}

enum SSHHostKeyLog {
    private static func isFingerprint(_ value: String) -> Bool {
        guard value.hasPrefix("SHA256:") else { return false }
        let digest = String(value.dropFirst("SHA256:".count))
        guard digest.utf8.count == 43, let bytes = Data(base64Encoded: digest + "=") else { return false }
        return bytes.count == 32 && bytes.base64EncodedString() == digest + "="
    }

    /// OpenSSH writes CRLF on macOS. The client's own key can appear before and
    /// after the negotiated host key, so never search the whole log for a hash.
    static func fingerprint(in log: String) -> String? {
        let prefix = "debug1: Server host key:"
        var pin: String?
        for line in log.split(whereSeparator: \.isNewline) where line.hasPrefix(prefix) {
            let fields = line.dropFirst(prefix.count).split(whereSeparator: \.isWhitespace)
            guard fields.count == 2 else { return nil }
            let value = String(fields[1])
            guard isFingerprint(value), pin == nil || pin == value else { return nil }
            pin = value
        }
        return pin
    }

    /// Build 67 could save a client key followed by CRLF and "debug1:".
    /// Recover only a previously paired host's own, unambiguous OpenSSH record.
    /// Never infer a replacement from network input or drop to first-use trust.
    static func recoveredPin(for host: RemoteServerProfile, root: URL) -> String? {
        let suffix = "\r\ndebug1:"
        guard let saved = host.hostKeyFingerprint, saved.hasSuffix(suffix),
              isFingerprint(String(saved.dropLast(suffix.count))),
              host.lastVerifiedAt != nil, host.runtimeHostID?.isEmpty == false,
              host.serverInstanceID?.isEmpty == false, UUID(uuidString: host.id) != nil else { return nil }
        let url = root.appendingPathComponent("sockets").appendingPathComponent(host.id + ".known_hosts")
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue, mode & 0o022 == 0,
              let size = (attrs[.size] as? NSNumber)?.intValue, size <= 16384,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.count == 1 else { return nil }
        let fields = lines[0].split(whereSeparator: \.isWhitespace)
        guard fields.count == 3, !fields[0].hasPrefix("@"),
              let key = Data(base64Encoded: String(fields[2])), key.count > 4 else { return nil }
        let length = key.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length == fields[1].utf8.count, length + 4 < key.count,
              key.dropFirst(4).prefix(length).elementsEqual(fields[1].utf8) else { return nil }
        return "SHA256:" + Data(SHA256.hash(data: key)).base64EncodedString().dropLast()
    }
}

enum SSHConfigImporter {
    // OpenSSH uses the first matching value. Only literal Host stanzas create
    // suggestions. Never evaluate Match exec, Include, ProxyCommand or a shell.
    static func parse(_ input: String) -> [RemoteServerProfile] {
        var hosts = [String](), values = [String: [String:String]](), active = [String]()
        for line in input.split(whereSeparator: \.isNewline) {
            var fields = [String](), value = "", quote: Character?, escape = false
            for ch in line {
                if escape { value.append(ch); escape = false; continue }
                if ch == "\\" { escape = true; continue }
                if let delimiter = quote {
                    if ch == delimiter { quote = nil } else { value.append(ch) }
                } else if ch == "#" { break }
                else if ch == "\"" || ch == "'" { quote = ch }
                else if ch.isWhitespace || (ch == "=" && fields.count <= 1 && (fields.isEmpty || value.isEmpty)) {
                    if !value.isEmpty { fields.append(value); value = "" }
                } else { value.append(ch) }
            }
            if !value.isEmpty { fields.append(value) }
            guard let key = fields.first?.lowercased() else { continue }
            if key == "match" { active = []; continue }
            if key == "host" {
                active = fields.dropFirst().filter { $0.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"#,options:.regularExpression) != nil }
                for name in active where values[name] == nil { hosts.append(name); values[name] = [:] }
            } else if fields.count > 1 && ["hostname","user","port","identityfile","proxyjump"].contains(key) {
                for name in active where values[name]?[key] == nil { values[name]?[key] = fields[1] }
            }
        }
        return hosts.map { name in
            let row = values[name] ?? [:]
            var host = RemoteServerProfile(id: UUID().uuidString)
            // Parsing unselected suggestions grants no access. The editor enables SSH on import.
            host.sshEnabled = false
            host.label = name; host.sshAlias = name; host.hostname = row["hostname"] ?? name
            host.username = row["user"] ?? ""; host.port = Int(row["port"] ?? "22") ?? 0
            host.identityFile = row["identityfile"] ?? ""; host.proxyJump = row["proxyjump"] ?? ""
            return host
        }
    }
}

@MainActor final class RemoteHostStore: ObservableObject {
    static let shared = RemoteHostStore()
    nonisolated static var root: URL {
        #if JARVIS_WORK_TEST && JARVIS_ASSISTANT_FIXTURE
        if let path = ProcessInfo.processInfo.environment["JARVIS_WORK_FIXTURE"] {
            return URL(fileURLWithPath:path).appendingPathComponent("test-hosts",isDirectory:true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Jarvis/remote",isDirectory:true)
    }
    @Published private(set) var profiles: [RemoteServerProfile] = []
    @Published var runtimeStates: [String: RemoteHostRuntimeState] = [:]
    func runtimeState(_ id: String?) -> RemoteHostRuntimeState {
        id.flatMap { runtimeStates[$0] } ?? RemoteHostRuntimeState()
    }
    func setRuntimeState(_ id: String, _ state: RemoteHostRuntimeState) {
        if runtimeStates[id] != state { runtimeStates[id] = state }
    }
    @Published var problem: String?
    @Published var openSettings = false
    @Published var addOnOpen = false
    private let file: URL
    private var readable = true
    init(root: URL = RemoteHostStore.root) {
        file = root.appendingPathComponent("hosts-v1.json")
        guard FileManager.default.fileExists(atPath:file.path) else { return }
        do {
            var saved = try JSONDecoder().decode([RemoteServerProfile].self,from:Data(contentsOf:file))
            guard saved.allSatisfy(\.valid), Set(saved.map(\.id)).count == saved.count else { throw CocoaError(.fileReadCorruptFile) }
            for i in saved.indices {
                if let pin = SSHHostKeyLog.recoveredPin(for: saved[i], root: root) {
                    saved[i].hostKeyFingerprint = pin
                }
                if saved[i].contact == .live { saved[i].contact = .unverifiable }
                saved[i].allowWorkChat = true
                saved[i].allowWorkTerminal = true
                saved[i].allowCollaboration = true
            }
            profiles = saved
        } catch { readable = false; problem = error.localizedDescription }
    }
    func profile(_ id: String?) -> RemoteServerProfile? { profiles.first { $0.id == id } }
    @discardableResult func save(_ host: RemoteServerProfile) -> Bool {
        guard host.valid else { problem = "请检查主机名、端口及绝对目录。"; return false }
        var next = profiles
        if let i = next.firstIndex(where:{ $0.id == host.id }) {
            guard next[i].connectionKey == host.connectionKey || next[i].hostKeyFingerprint == nil else {
                problem = "已验证的服务器地址不能替换，请添加新服务器。"; return false
            }
            next[i] = host
        } else { next.append(host) }
        return persist(next)
    }
    func remove(_ id: String) {
        if persist(profiles.filter { $0.id != id }) { RemoteRuntimeClient.shared.disconnect(id) }
    }
    private func persist(_ next: [RemoteServerProfile]) -> Bool {
        guard readable else { return false }
        do {
            let fm = FileManager.default, dir = file.deletingLastPathComponent()
            try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:dir.path)
            let tmp = dir.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at:tmp) }
            guard fm.createFile(atPath:tmp.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw CocoaError(.fileWriteUnknown) }
            let handle = try FileHandle(forWritingTo:tmp)
            do { try handle.write(contentsOf:JSONEncoder().encode(next)); try handle.synchronize(); try handle.close() }
            catch { try? handle.close(); throw error }
            guard rename(tmp.path,file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            profiles = next; problem = nil
            return true
        } catch { problem = error.localizedDescription; return false }
    }
}
