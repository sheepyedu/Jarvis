import CryptoKit
import Foundation

public enum MobileProtocolError: Error, Equatable, Sendable {
    case malformedURI, invalidEndpoint, unsupportedVersion, expired, invalidRoutingID
    case invalidEncoding, invalidLength, invalidHello, untrustedPeer, invalidProof, revoked
    case invalidFrame, replay, sequenceExhausted, payloadTooLarge
}

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Round-trip validation also rejects nonzero trailing pad bits.
    public static func decode(_ text: String, length: Int? = nil) throws -> Data {
        let remainder = text.utf8.count % 4
        guard remainder != 1,
            text.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            })
        else { throw MobileProtocolError.invalidEncoding }
        let padded =
            text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - remainder) % 4)
        guard let data = Data(base64Encoded: padded), encode(data) == text else {
            throw MobileProtocolError.invalidEncoding
        }
        if let length, data.count != length { throw MobileProtocolError.invalidLength }
        return data
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init(utf8 string: String) { self.init(string.utf8) }
    init(bigEndian value: UInt64) {
        self = Swift.withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

/// Short-lived credentials. Never persist a URI or log its contents.
public struct PairingURI: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let relay: URL?
    public let lan: URL?
    public let rid: String
    public let pk: Data
    public let ik: Data
    public let code: Data
    public let exp: Int64
    public let name: String
    public var description: String { "PairingURI(<redacted>)" }
    public var debugDescription: String { description }

    public static func routingID(from pairSecret: Data) -> String {
        Data(SHA256.hash(data: Data(utf8: "jarvis-route-v1:") + pairSecret)).hex
    }

    public static func isValidRoutingID(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validateEndpoint(_ url: URL, lan: Bool) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = parts.scheme?.lowercased(), (lan ? ["ws", "wss"] : ["wss", "https"]).contains(scheme),
            let host = parts.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
            parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
            (1...65535).contains(parts.port ?? 443)
        else { throw MobileProtocolError.invalidEndpoint }
    }

    public init(
        relay: URL? = nil, lan: URL? = nil, rid: String? = nil, pk: Data, ik: Data,
        code: Data, exp: Int64, name: String = "Mac", now: Date = Date()
    ) throws {
        guard relay != nil || lan != nil else { throw MobileProtocolError.invalidEndpoint }
        if let relay { try Self.validateEndpoint(relay, lan: false) }
        if let lan { try Self.validateEndpoint(lan, lan: true) }
        guard [pk, ik, code].allSatisfy({ $0.count == 32 }) else { throw MobileProtocolError.invalidLength }
        guard Double(exp) > now.timeIntervalSince1970 else { throw MobileProtocolError.expired }
        guard name.count <= 64, name.utf8.count <= 256,
            !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw MobileProtocolError.malformedURI }
        let computed = Self.routingID(from: code)
        if let rid {
            guard Self.isValidRoutingID(rid), rid == computed else { throw MobileProtocolError.invalidRoutingID }
        }
        self.relay = relay
        self.lan = lan
        self.rid = computed
        self.pk = pk
        self.ik = ik
        self.code = code
        self.exp = exp
        self.name = name.isEmpty ? "Mac" : name
    }

    public init(_ string: String, now: Date = Date()) throws {
        guard string.utf8.count <= 8192,
            let parts = URLComponents(string: string, encodingInvalidCharacters: false),
            parts.scheme == "jarvis", parts.host == "pair", parts.path.isEmpty,
            parts.port == nil, parts.fragment == nil, parts.user == nil, parts.password == nil,
            let items = parts.queryItems
        else { throw MobileProtocolError.malformedURI }
        let allowed = Set(["v", "relay", "lan", "rid", "pk", "ik", "code", "exp", "name"])
        var fields = [String: String]()
        for item in items {
            guard allowed.contains(item.name), fields[item.name] == nil, let value = item.value else {
                throw MobileProtocolError.malformedURI
            }
            fields[item.name] = value
        }
        guard fields["v"] == "1" else { throw MobileProtocolError.unsupportedVersion }
        guard let rid = fields["rid"], let pk = fields["pk"], let ik = fields["ik"],
            let code = fields["code"], let expiry = fields["exp"], let exp = Int64(expiry),
            String(exp) == expiry
        else { throw MobileProtocolError.malformedURI }
        func endpoint(_ key: String) throws -> URL? {
            guard let value = fields[key], !value.isEmpty else { return nil }
            guard let url = URL(string: value, encodingInvalidCharacters: false) else {
                throw MobileProtocolError.invalidEndpoint
            }
            return url
        }
        try self.init(
            relay: endpoint("relay"), lan: endpoint("lan"), rid: rid,
            pk: Base64URL.decode(pk, length: 32), ik: Base64URL.decode(ik, length: 32),
            code: Base64URL.decode(code, length: 32), exp: exp, name: fields["name"] ?? "Mac", now: now)
    }

    public static func decode(_ string: String, now: Date = Date()) throws -> Self { try Self(string, now: now) }

    public func encode() -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var fields = [("v", "1")]
        if let relay { fields.append(("relay", relay.absoluteString)) }
        if let lan { fields.append(("lan", lan.absoluteString)) }
        fields += [
            ("rid", rid), ("pk", Base64URL.encode(pk)), ("ik", Base64URL.encode(ik)),
            ("code", Base64URL.encode(code)), ("exp", String(exp)), ("name", name),
        ]
        return "jarvis://pair?"
            + fields.map { key, value in
                key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }.joined(separator: "&")
    }
}
