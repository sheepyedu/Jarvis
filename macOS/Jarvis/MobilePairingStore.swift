import AppKit
import Combine
import CoreImage
import CryptoKit
import Darwin
import Foundation

/// Use a directory descriptor for reads, staging and replacement. Never follow a
/// symlink or accept a key file previously readable by another user.
struct MobileFiles {
    let folder: URL
    init(root: URL) { folder = root.appendingPathComponent("mobile", isDirectory: true) }

    private func directory() throws -> Int32 {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid(), fchmod(fd, 0o700) == 0
        else { if fd >= 0 { close(fd) }; throw MobileError.storage }
        return fd
    }

    func read(_ name: String, limit: Int = 32 << 20) throws -> Data? {
        let dir = try directory()
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd == -1 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw MobileError.storage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o777 == 0o600, info.st_size <= limit,
              let bytes = try file.read(upToCount: limit + 1), bytes.count == info.st_size
        else { throw MobileError.storage }
        return bytes
    }

    func save(_ data: Data, as name: String) throws {
        let dir = try directory()
        defer { close(dir) }
        let tmp = "." + UUID().uuidString
        let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MobileError.storage }
        defer { unlinkat(dir, tmp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fchmod(fd, 0o600) == 0 else { throw MobileError.storage }
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard renameat(dir, tmp, dir, name) == 0 else { throw MobileError.storage }
    }
}

enum MobileAccess: String, Codable, CaseIterable {
    case restricted, workspace, full
    var wire: String { ["readOnly", "workspaceWrite", "fullAccess"][rank] }
    var rank: Int { self == .full ? 2 : self == .workspace ? 1 : 0 }
    init?(wire: String) {
        switch wire {
        case "readOnly", "restricted", "read_only", "read-only", "readonly": self = .restricted
        case "workspaceWrite", "workspace", "workspace_write", "workspace-write": self = .workspace
        case "fullAccess", "full", "full_access", "full-access": self = .full
        default: return nil
        }
    }
}

struct MobilePairedDevice: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    let clientIK, clientPK: Data
    var pushKey: Data
    let pairedAt: Date
    var lastSeenAt: Date
    var maxAccess: MobileAccess = .restricted
    var allowPrivateMemory = false
    var revoked = false
}

struct MobileAPNsConfig: Codable, Equatable {
    var keyPath = "", keyID = "", teamID = "", bundleID = "local.jarvis.mobile"
    var useSandbox = true
    var complete: Bool {
        keyPath.hasSuffix(".p8") && keyPath.hasPrefix("/") && FileManager.default.isReadableFile(atPath: keyPath)
            && !keyID.isEmpty && !teamID.isEmpty && !bundleID.isEmpty
    }
}

struct MobileHandshake {
    let hello: MobileJSON
    let deviceID: String
    var cipher: MobileCipher
}

@MainActor final class MobilePairingStore: ObservableObject {
    private struct State: Codable {
        var enabled = false
        var relayURL = "", accessToken = ""
        var apns = MobileAPNsConfig()
        var devices: [MobilePairedDevice] = []
        var signing = MobileCrypto.Signing().rawRepresentation
        var agreement = MobileCrypto.Agreement().rawRepresentation
    }

    private let files: MobileFiles
    private let filename = "pairing-v1.json"
    private struct RelayProvision: Decodable { let relay: String; let token: String }
    @Published private var state = State()
    @Published private(set) var storageError = false
    @Published private(set) var invitation: MobilePairingURI?
    @Published private(set) var qrImage: NSImage?
    private var nonces = [Data: Date]()
    var onRevoke: ((String) -> Void)?
    var onPolicyChanged: ((String) -> Void)?
    var onConfigurationChanged: (() -> Void)?
    var onInvitationChanged: (() -> Void)?

    var enabled: Bool { state.enabled && !storageError }
    var relayURL: String { state.relayURL }
    var accessToken: String { state.accessToken }
    var apns: MobileAPNsConfig { state.apns }
    var devices: [MobilePairedDevice] { state.devices }
    var macIK: Data { signing.publicKey.rawRepresentation }
    var macPK: Data { agreement.publicKey.rawRepresentation }
    var hostRID: String { MobileCrypto.hostID(macIK) }
    private var signing = MobileCrypto.Signing()
    private var agreement = MobileCrypto.Agreement()

    init(root: URL = ConnectorBridge.home) {
        files = MobileFiles(root: root)
        do {
            if let data = try files.read(filename, limit: 2 << 20) {
                let saved = try JSONDecoder().decode(State.self, from: data)
                guard Set(saved.devices.map { $0.id.lowercased() }).count == saved.devices.count,
                      saved.devices.allSatisfy({ UUID(uuidString: $0.id) != nil && $0.clientIK.count == 32 &&
                          $0.clientPK.count == 32 && $0.pushKey.count == ($0.revoked ? 0 : 32) }),
                      saved.relayURL.isEmpty || MobileCrypto.endpoint(saved.relayURL) != nil else { throw MobileError.storage }
                signing = try MobileCrypto.Signing(rawRepresentation: saved.signing)
                agreement = try MobileCrypto.Agreement(rawRepresentation: saved.agreement)
                state = saved
            } else {
                state.signing = signing.rawRepresentation
                state.agreement = agreement.rawRepresentation
                // Optional owner-only provisioning for a new profile. Never replace
                // an existing endpoint, import keys into a QR, or enable access here.
                if let data = try files.read("relay-default-v1.json", limit: 8192) {
                    let setup = try JSONDecoder().decode(RelayProvision.self, from: data)
                    guard setup.relay.utf8.count <= 1024,
                          let url = MobileCrypto.endpoint(setup.relay),
                          ["https", "wss"].contains(url.scheme?.lowercased() ?? ""),
                          setup.token.utf8.count <= 2048,
                          setup.token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw MobileError.storage }
                    state.relayURL = setup.relay
                    state.accessToken = setup.token
                }
                try save(state)
            }
        } catch { storageError = true }
    }

    private func save(_ value: State) throws {
        guard !storageError else { throw MobileError.storage }
        do {
            let data = try JSONEncoder().encode(value)
            guard data.count <= 2 << 20 else { throw MobileError.storage }
            try files.save(data, as: filename)
            state = value
        } catch {
            storageError = true
            onConfigurationChanged?()
            throw MobileError.storage
        }
    }

    func setEnabled(_ value: Bool) throws {
        guard value != enabled else { return }
        var next = state
        next.enabled = value
        try save(next)
        clearInvitation()
        onConfigurationChanged?()
    }

    func configure(relayURL: String, accessToken: String) throws {
        let url = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.utf8.count <= 1024, url.isEmpty || MobileCrypto.endpoint(url) != nil,
              accessToken.utf8.count <= 2048, accessToken.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw MobileError.malformed }
        guard state.relayURL != url || state.accessToken != accessToken else { return }
        var next = state
        next.relayURL = url
        next.accessToken = accessToken
        try save(next)
        clearInvitation()
        onConfigurationChanged?()
    }

    func configure(apns: MobileAPNsConfig) throws {
        var next = state
        next.apns = apns
        try save(next)
    }
    func device(_ id: String) -> MobilePairedDevice? {
        devices.first { $0.id == id && !$0.revoked }
    }
    func policy(deviceID: String, maxAccess: MobileAccess, allowPrivateMemory: Bool) throws {
        var next = state
        guard let i = next.devices.firstIndex(where: { $0.id == deviceID && !$0.revoked }) else { throw MobileError.revoked }
        next.devices[i].maxAccess = maxAccess
        next.devices[i].allowPrivateMemory = allowPrivateMemory
        try save(next)
        onPolicyChanged?(deviceID)
    }
    func seen(_ id: String, now: Date = Date(), force: Bool = false) {
        var next = state
        guard let i = next.devices.firstIndex(where: { $0.id == id && !$0.revoked }),
              force || now.timeIntervalSince(next.devices[i].lastSeenAt) > 60 else { return }
        next.devices[i].lastSeenAt = now
        try? save(next)
    }
    func revoke(deviceID: String) throws {
        var next = state
        guard let i = next.devices.firstIndex(where: { $0.id == deviceID && !$0.revoked }) else { return }
        next.devices[i].revoked = true
        next.devices[i].pushKey = Data()
        next.devices[i].allowPrivateMemory = false
        try save(next)
        onRevoke?(deviceID)
    }

    func cancelPairing() {
        guard invitation != nil else { return }
        clearInvitation()
    }

    private func clearInvitation() {
        invitation = nil
        qrImage = nil
        onInvitationChanged?()
    }

    @discardableResult func pairing(lan: String, name: String = Host.current().localizedName ?? "Mac",
                                    refresh: Bool = false, now: Date = Date()) throws -> MobilePairingURI {
        guard enabled, !relayURL.isEmpty || !lan.isEmpty else { throw MobileError.unavailable }
        if !refresh, let invitation, invitation.expires > Int64(now.timeIntervalSince1970),
           invitation.lan == lan, invitation.relay == relayURL { return invitation }
        let display = String(name.components(separatedBy: .controlCharacters).joined().prefix(64))
        let value = MobilePairingURI(relay: relayURL, lan: lan, macPK: macPK, macIK: macIK,
                                     code: MobileCrypto.random(32), expires: Int64(now.timeIntervalSince1970) + 600,
                                     name: display.isEmpty ? "Mac" : display)
        _ = try MobilePairingURI.parse(value.link, now: now)
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { throw MobileError.unavailable }
        filter.setValue(Data(value.link.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { throw MobileError.oversized }
        let area = image.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: area)
        let enlarged = image.composited(over: white).transformed(by: .init(scaleX: 8, y: 8))
        guard let bitmap = CIContext().createCGImage(enlarged, from: enlarged.extent) else { throw MobileError.unavailable }
        qrImage = NSImage(cgImage: bitmap, size: enlarged.extent.size)
        invitation = value
        onInvitationChanged?()
        return value
    }

    /// Pairing, authorization and installation run in one actor turn. No other
    /// socket can spend the same invitation or replace a registered identity.
    func authenticate(_ hello: MobileJSON, room: String? = nil, now: Date = Date()) throws -> MobileHandshake {
        guard enabled, hello.mobileString("t") == "hello", hello.mobileInt("v") == 1,
              let id = hello.mobileString("device_id"), let uuid = UUID(uuidString: id),
              let ts = hello.mobileInt("ts"), ts > 0, abs(now.timeIntervalSince1970 - Double(ts)) <= 120
        else { throw MobileError.unauthenticated }
        let ik = try MobileCrypto.decode(hello.mobileString("client_ik"), length: 32)
        let pk = try MobileCrypto.decode(hello.mobileString("client_pk"), length: 32)
        let eph = try MobileCrypto.decode(hello.mobileString("client_eph"), length: 32)
        let nonce = try MobileCrypto.decode(hello.mobileString("nonce"), length: 16)
        let identity = try Curve25519.Signing.PublicKey(rawRepresentation: ik)
        let stamp = MobileCrypto.be(UInt64(ts))
        let known = devices.first { UUID(uuidString: $0.id) == uuid }
        guard known?.revoked != true else { throw MobileError.revoked }
        nonces = nonces.filter { $0.value > now }
        guard nonces[ik + nonce] == nil, nonces.count < 4096 else { throw MobileError.replay }
        if let proof = hello.mobileString("pair_proof") {
            guard known == nil, hello["sig"] == nil, let invitation,
                  invitation.expires > Int64(now.timeIntervalSince1970),
                  room == nil || room == invitation.rid || room == hostRID,
                  !devices.contains(where: { !$0.revoked && $0.clientIK == ik }) else { throw MobileError.unauthenticated }
            let psk = MobileCrypto.pairPSK(invitation.code, macIK: macIK, macPK: macPK)
            let tag = try MobileCrypto.decode(proof, length: 32)
            guard HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: ik + pk + eph + nonce + stamp,
                                                        using: SymmetricKey(data: psk)) else { throw MobileError.unauthenticated }
        } else {
            let sig = try MobileCrypto.decode(hello.mobileString("sig"), length: 64)
            let signed = MobileCrypto.bytes("jarvis-reauth-v1:") + macIK + eph + nonce + stamp
            guard let known, known.id == id, known.clientIK == ik, known.clientPK == pk,
                  room == nil || room == hostRID || room == MobileCrypto.deviceID(macIK, ik),
                  identity.isValidSignature(sig, for: signed) else { throw MobileError.unauthenticated }
        }

        let ephemeral = MobileCrypto.Agreement()
        let pub = ephemeral.publicKey.rawRepresentation, serverNonce = MobileCrypto.random(16)
        let sid = UUID().uuidString.lowercased()
        let shared = try MobileCrypto.agree(agreement, pk)
        let keys = try MobileCrypto.sessionKeys(ephemeral: MobileCrypto.agree(ephemeral, eph), persistent: shared,
                                                nonce: nonce, serverNonce: serverNonce, sid: sid)
        let signed = MobileCrypto.bytes("jarvis-srv-hello-v1:") + ik + eph + pub + nonce + serverNonce
        let signature = try signing.signature(for: signed)
        let reply: MobileJSON = ["t": "server_hello", "v": 1, "mac_ik": MobileCrypto.encode(macIK),
            "mac_pk": MobileCrypto.encode(macPK), "mac_eph": MobileCrypto.encode(pub),
            "server_nonce": MobileCrypto.encode(serverNonce), "session_id": sid, "server_sig": MobileCrypto.encode(signature)]
        let cipher = try MobileCipher(sid: sid, keys: keys, server: true)
        if known == nil {
            let name = (hello.mobileString("device_name") ?? "iPhone").components(separatedBy: .controlCharacters).joined()
            var next = state
            next.devices.append(MobilePairedDevice(id: id, name: name.isEmpty ? "iPhone" : String(name.prefix(64)),
                clientIK: ik, clientPK: pk, pushKey: MobileCrypto.pushKey(shared, macIK: macIK, clientIK: ik),
                pairedAt: now, lastSeenAt: now))
            try save(next)
            clearInvitation()
        } else { seen(id, now: now, force: true) }
        guard enabled else { throw MobileError.storage }
        nonces[ik + nonce] = now.addingTimeInterval(241)
        return MobileHandshake(hello: reply, deviceID: id, cipher: cipher)
    }
}
