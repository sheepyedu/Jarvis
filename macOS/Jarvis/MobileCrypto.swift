import CryptoKit
import Foundation

typealias MobileJSON = [String: Any]

enum MobileError: String, Error {
    case malformed, expired, unauthenticated, revoked, replay, oversized, storage, unavailable
    case unauthorized, invalid_op_id, not_found, busy, private_locked, invalid_revision, unsupported, invalid_access
}

extension Dictionary where Key == String, Value == Any {
    func mobileString(_ key: String) -> String? { self[key] as? String }
    func mobileInt(_ key: String) -> Int64? {
        guard let number = self[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }
    func mobileBool(_ key: String) -> Bool? {
        guard let number = self[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    func mobileData() throws -> Data {
        guard JSONSerialization.isValidJSONObject(self) else { throw MobileError.malformed }
        return try JSONSerialization.data(withJSONObject: self, options: [.withoutEscapingSlashes, .sortedKeys])
    }
}

enum MobileCrypto {
    typealias Signing = Curve25519.Signing.PrivateKey
    typealias Agreement = Curve25519.KeyAgreement.PrivateKey

    static func bytes(_ string: String) -> Data { Data(string.utf8) }
    static func be(_ n: UInt64) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
    static func random(_ size: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        return Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &rng) })
    }
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func decode(_ text: String?, length: Int? = nil) throws -> Data {
        guard let text, !text.isEmpty, text.utf8.count <= 524288 else { throw MobileError.malformed }
        let padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), length == nil || data.count == length, encode(data) == text
        else { throw MobileError.malformed }
        return data
    }
    static func json(_ data: Data) throws -> MobileJSON {
        guard let object = try JSONSerialization.jsonObject(with: data) as? MobileJSON else { throw MobileError.malformed }
        return object
    }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func routingID(_ code: Data) -> String { digest(bytes("jarvis-route-v1:") + code) }
    static func hostID(_ macIK: Data) -> String { digest(bytes("jarvis-host-route-v1:") + macIK) }
    static func deviceID(_ macIK: Data, _ clientIK: Data) -> String {
        digest(bytes("jarvis-device-route-v1:") + macIK + clientIK)
    }
    static func derive(_ input: Data, salt: Data, info: Data) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input), salt: salt, info: info,
                               outputByteCount: 32).withUnsafeBytes { Data($0) }
    }
    static func pairPSK(_ secret: Data, macIK: Data, macPK: Data) -> Data {
        derive(secret, salt: bytes("jarvis-pair-v1"), info: macIK + macPK)
    }
    static func agree(_ key: Agreement, _ peer: Data) throws -> Data {
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        let result = try key.sharedSecretFromKeyAgreement(with: publicKey).withUnsafeBytes { Data($0) }
        guard result.contains(where: { $0 != 0 }) else { throw MobileError.unauthenticated }
        return result
    }
    static func pushKey(_ shared: Data, macIK: Data, clientIK: Data) -> Data {
        derive(shared, salt: bytes("jarvis-push-v1"), info: macIK + clientIK)
    }
    static func sessionKeys(ephemeral: Data, persistent: Data, nonce: Data, serverNonce: Data, sid: String)
        -> (c2s: Data, s2c: Data)
    {
        let input = ephemeral + persistent, salt = nonce + serverNonce
        return (derive(input, salt: salt, info: bytes("jarvis-c2s-v1:" + sid)),
                derive(input, salt: salt, info: bytes("jarvis-s2c-v1:" + sid)))
    }
    static func endpoint(_ value: String, lan: Bool = false) -> URL? {
        guard let url = URLComponents(string: value), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let scheme = url.scheme?.lowercased(), url.port.map({ (1...65535).contains($0) }) ?? true,
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        let local = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
        guard lan ? ["ws", "wss"].contains(scheme) :
            (["https", "wss"].contains(scheme) || (local && ["http", "ws"].contains(scheme))) else { return nil }
        return url.url
    }
}

struct MobilePairingURI: Equatable {
    let relay: String
    let lan: String
    let macPK, macIK, code: Data
    let expires: Int64
    let name: String
    var rid: String { MobileCrypto.routingID(code) }
    var link: String {
        var result = URLComponents()
        result.scheme = "jarvis"
        result.host = "pair"
        var fields = [("v", "1")]
        if !relay.isEmpty { fields.append(("relay", relay)) }
        if !lan.isEmpty { fields.append(("lan", lan)) }
        fields += [("rid", rid), ("pk", MobileCrypto.encode(macPK)), ("ik", MobileCrypto.encode(macIK)),
                   ("code", MobileCrypto.encode(code)), ("exp", String(expires)), ("name", name)]
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        result.percentEncodedQuery = fields.map { $0.0 + "=" + ($0.1.addingPercentEncoding(withAllowedCharacters: safe) ?? "") }
            .joined(separator: "&")
        return result.string ?? ""
    }
    static func parse(_ link: String, now: Date = Date()) throws -> Self {
        guard link.utf8.count <= 8192, let components = URLComponents(string: link, encodingInvalidCharacters: false),
              components.scheme == "jarvis", components.host == "pair", components.path.isEmpty,
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil
        else { throw MobileError.malformed }
        var fields = [String: String]()
        for item in components.queryItems ?? [] {
            guard ["v", "relay", "lan", "rid", "pk", "ik", "code", "exp", "name"].contains(item.name),
                  let value = item.value, fields[item.name] == nil else { throw MobileError.malformed }
            fields[item.name] = value
        }
        let relay = fields["relay"] ?? "", lan = fields["lan"] ?? ""
        let name = fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
        let code = try MobileCrypto.decode(fields["code"], length: 32)
        guard fields["v"] == "1", let exp = fields["exp"].flatMap(Int64.init),
              fields["rid"] == MobileCrypto.routingID(code), String(exp) == fields["exp"], name.count <= 64,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !relay.isEmpty || !lan.isEmpty, relay.isEmpty || MobileCrypto.endpoint(relay) != nil,
              lan.isEmpty || MobileCrypto.endpoint(lan, lan: true) != nil else { throw MobileError.malformed }
        guard exp > Int64(now.timeIntervalSince1970) else { throw MobileError.expired }
        return try Self(relay: relay, lan: lan, macPK: MobileCrypto.decode(fields["pk"], length: 32),
                        macIK: MobileCrypto.decode(fields["ik"], length: 32), code: code, expires: exp, name: name)
    }
}

/// Each instance belongs to one authenticated transport. Advance the receive
/// window only after authentication, so forged ahead-of-window packets cannot evict good ones.
struct MobileCipher {
    let sid: String
    private let sendKey, receiveKey: SymmetricKey
    private let sendPrefix, receivePrefix: Data
    private var outgoing: UInt64 = 0, highest: UInt64 = 0, seen: UInt64 = 0

    init(sid: String, keys: (c2s: Data, s2c: Data), server: Bool) throws {
        guard keys.c2s.count == 32, keys.s2c.count == 32, UUID(uuidString: sid) != nil else { throw MobileError.malformed }
        self.sid = sid
        sendKey = SymmetricKey(data: server ? keys.s2c : keys.c2s)
        receiveKey = SymmetricKey(data: server ? keys.c2s : keys.s2c)
        sendPrefix = Data((server ? "S2C\0" : "C2S\0").utf8)
        receivePrefix = Data((server ? "C2S\0" : "S2C\0").utf8)
    }
    mutating func seal(_ body: MobileJSON) throws -> MobileJSON {
        guard outgoing < .max else { throw MobileError.expired }
        let seq = outgoing + 1, data = try body.mobileData()
        let suffix = MobileCrypto.be(seq)
        let box = try AES.GCM.seal(data, using: sendKey, nonce: AES.GCM.Nonce(data: sendPrefix + suffix),
                                   authenticating: Data((sid + ":").utf8) + suffix)
        outgoing = seq
        return ["t": "enc", "sid": sid, "seq": seq, "ct": (box.ciphertext + box.tag).base64EncodedString()]
    }
    mutating func open(_ frame: MobileJSON) throws -> MobileJSON {
        guard frame.mobileString("t") == "enc", frame.mobileString("sid") == sid,
              let number = frame["seq"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let seq = UInt64(number.stringValue), seq != 0,
              let ct = frame.mobileString("ct"), ct.utf8.count <= 524288, let raw = Data(base64Encoded: ct),
              raw.count >= 16, raw.base64EncodedString() == ct else { throw MobileError.malformed }
        if seq <= highest {
            guard highest - seq < 64, seen & (1 << (highest - seq)) == 0 else { throw MobileError.replay }
        }
        let suffix = MobileCrypto.be(seq)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: receivePrefix + suffix),
                                        ciphertext: raw.dropLast(16), tag: raw.suffix(16))
        let data = try AES.GCM.open(box, using: receiveKey, authenticating: Data((sid + ":").utf8) + suffix)
        if seq > highest {
            seen = (seq - highest >= 64 ? 0 : seen << (seq - highest)) | 1
            highest = seq
        } else { seen |= 1 << (highest - seq) }
        return try MobileCrypto.json(data)
    }
}

struct MobileNotificationPayload: Codable, Equatable {
    var id = UUID().uuidString
    var kind, title, body, route: String
    var at = Date().formatted(.iso8601)
    var badge = 1
    var silent = false
}

enum MobileEncryptedPush {
    static func encrypt(_ payload: MobileNotificationPayload, deviceID: String, pushKey: Data) throws -> String {
        guard pushKey.count == 32 else { throw MobileError.unauthenticated }
        let box = try AES.GCM.seal(JSONEncoder().encode(payload), using: SymmetricKey(data: pushKey),
                                   authenticating: MobileCrypto.bytes("jarvis-push-v1:" + deviceID))
        guard let data = box.combined else { throw MobileError.malformed }
        let encoded = MobileCrypto.encode(data)
        guard encoded.utf8.count <= 3000 else { throw MobileError.oversized }
        return encoded
    }
    static func decrypt(_ enc: String, deviceID: String, pushKey: Data) throws -> MobileNotificationPayload {
        guard pushKey.count == 32, enc.utf8.count <= 3000 else { throw MobileError.malformed }
        let box = try AES.GCM.SealedBox(combined: MobileCrypto.decode(enc))
        let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: pushKey),
                                         authenticating: MobileCrypto.bytes("jarvis-push-v1:" + deviceID))
        return try JSONDecoder().decode(MobileNotificationPayload.self, from: plaintext)
    }
}
