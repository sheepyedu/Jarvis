import CryptoKit
import Foundation
import Synchronization

/// Retain private material only in Keychain. Do not serialize this with the outbox.
public struct MobileIdentity: Sendable {
    public let signing: Curve25519.Signing.PrivateKey
    public let agreement: Curve25519.KeyAgreement.PrivateKey
    public var ik: Data { signing.publicKey.rawRepresentation }
    public var pk: Data { agreement.publicKey.rawRepresentation }

    public init() {
        signing = .init()
        agreement = .init()
    }

    public init(signingKey: Data, agreementKey: Data) throws {
        signing = try .init(rawRepresentation: signingKey)
        agreement = try .init(rawRepresentation: agreementKey)
    }
}

public struct ClientHello: Codable, Equatable, Sendable {
    public var t = "hello"
    public var v = 1
    public var deviceID: String
    public var deviceName: String
    public var clientIK: String
    public var clientPK: String
    public var clientEph: String
    public var nonce: String
    public var ts: Int64
    public var pairProof: String?
    public var sig: String?

    enum CodingKeys: String, CodingKey {
        case t, v, nonce, ts, sig
        case deviceID = "device_id"
        case deviceName = "device_name"
        case clientIK = "client_ik"
        case clientPK = "client_pk"
        case clientEph = "client_eph"
        case pairProof = "pair_proof"
    }
}

public struct ServerHello: Codable, Equatable, Sendable {
    public var t = "server_hello"
    public var v = 1
    public var macIK: String
    public var macPK: String
    public var macEph: String
    public var serverNonce: String
    public var sessionID: String
    public var serverSig: String

    enum CodingKeys: String, CodingKey {
        case t, v
        case macIK = "mac_ik"
        case macPK = "mac_pk"
        case macEph = "mac_eph"
        case serverNonce = "server_nonce"
        case sessionID = "session_id"
        case serverSig = "server_sig"
    }
}

public struct SessionKeys: Sendable {
    public let c2s: SymmetricKey
    public let s2c: SymmetricKey
    public let sessionID: String
}

public enum MobileCrypto {
    public typealias EphemeralKey = Curve25519.KeyAgreement.PrivateKey

    public enum ClientAuthentication: Sendable {
        case pairing(psk: SymmetricKey)
        case registered(deviceID: String, ik: Data, pk: Data, revoked: Bool)
    }

    public static func randomSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public static func nonce() -> Data {
        SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    public static func pairPSK(pairSecret: Data, macIK: Data, macPK: Data) throws -> SymmetricKey {
        try checkKeys(pairSecret, macIK, macPK)
        return hkdf(pairSecret, salt: Data(utf8: "jarvis-pair-v1"), info: macIK + macPK)
    }

    public static func deviceRoutingID(macIK: Data, clientIK: Data) -> String {
        Data(SHA256.hash(data: Data(utf8: "jarvis-device-route-v1:") + macIK + clientIK)).hex
    }

    public static func hostRoutingID(macIK: Data) -> String {
        Data(SHA256.hash(data: Data(utf8: "jarvis-host-route-v1:") + macIK)).hex
    }

    public static func pushKey(staticKey: EphemeralKey, peerPK: Data, macIK: Data, clientIK: Data) throws
        -> SymmetricKey
    {
        try checkKeys(peerPK, macIK, clientIK)
        return try shared(staticKey, peerPK).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data(utf8: "jarvis-push-v1"), sharedInfo: macIK + clientIK, outputByteCount: 32)
    }

    public static func makeClientHello(
        identity: MobileIdentity, ephemeral: EphemeralKey,
        deviceID: String, deviceName: String, macIK: Data,
        pairPSK: SymmetricKey? = nil, nonce: Data = nonce(),
        ts: Int64 = Int64(Date().timeIntervalSince1970)
    ) throws -> ClientHello {
        try checkKeys(macIK)
        guard nonce.count == 16, UUID(uuidString: deviceID) != nil, ts > 0 else {
            throw MobileProtocolError.invalidHello
        }
        let eph = ephemeral.publicKey.rawRepresentation
        var hello = ClientHello(
            deviceID: deviceID, deviceName: deviceName, clientIK: Base64URL.encode(identity.ik),
            clientPK: Base64URL.encode(identity.pk), clientEph: Base64URL.encode(eph),
            nonce: Base64URL.encode(nonce), ts: ts)
        let suffix = eph + nonce + timestamp(ts)
        if let pairPSK {
            guard pairPSK.bitCount == 256 else { throw MobileProtocolError.invalidLength }
            let proof = HMAC<SHA256>.authenticationCode(for: identity.ik + identity.pk + suffix, using: pairPSK)
            hello.pairProof = Base64URL.encode(Data(proof))
        } else {
            let message = Data(utf8: "jarvis-reauth-v1:") + macIK + suffix
            hello.sig = Base64URL.encode(try identity.signing.signature(for: message))
        }
        return hello
    }

    /// The host must atomically consume the pairing code and check the live registry.
    /// No automatic fallback from a failed reauthentication to an initial pair.
    public static func verifyClientHello(
        _ hello: ClientHello, macIK: Data,
        authentication: ClientAuthentication,
        now: Date = Date(), maximumSkew: TimeInterval = 120
    ) throws {
        try checkKeys(macIK)
        guard hello.t == "hello", hello.v == 1, UUID(uuidString: hello.deviceID) != nil, hello.ts > 0,
            abs(Double(hello.ts) - now.timeIntervalSince1970) <= maximumSkew
        else { throw MobileProtocolError.invalidHello }
        let ik = try Base64URL.decode(hello.clientIK, length: 32)
        let pk = try Base64URL.decode(hello.clientPK, length: 32)
        let eph = try Base64URL.decode(hello.clientEph, length: 32)
        let nonce = try Base64URL.decode(hello.nonce, length: 16)
        let suffix = eph + nonce + timestamp(hello.ts)
        switch authentication {
        case .pairing(let psk):
            guard psk.bitCount == 256, hello.sig == nil, let proof = hello.pairProof,
                try HMAC<SHA256>.isValidAuthenticationCode(
                    Base64URL.decode(proof, length: 32),
                    authenticating: ik + pk + suffix, using: psk)
            else { throw MobileProtocolError.invalidProof }
        case .registered(let deviceID, let registeredIK, let registeredPK, let revoked):
            guard !revoked else { throw MobileProtocolError.revoked }
            guard hello.deviceID == deviceID, ik == registeredIK, pk == registeredPK else {
                throw MobileProtocolError.untrustedPeer
            }
            let key = try Curve25519.Signing.PublicKey(rawRepresentation: registeredIK)
            let message = Data(utf8: "jarvis-reauth-v1:") + macIK + suffix
            guard hello.pairProof == nil, let signature = hello.sig,
                try key.isValidSignature(Base64URL.decode(signature, length: 64), for: message)
            else { throw MobileProtocolError.invalidProof }
        }
    }

    public static func makeServerHello(
        client: ClientHello, identity: MobileIdentity, ephemeral: EphemeralKey,
        serverNonce: Data = nonce(), sessionID: String = UUID().uuidString
    ) throws -> ServerHello {
        guard serverNonce.count == 16, UUID(uuidString: sessionID) != nil else {
            throw MobileProtocolError.invalidHello
        }
        let eph = ephemeral.publicKey.rawRepresentation
        let message = try serverMessage(client, eph, serverNonce)
        return ServerHello(
            macIK: Base64URL.encode(identity.ik), macPK: Base64URL.encode(identity.pk),
            macEph: Base64URL.encode(eph), serverNonce: Base64URL.encode(serverNonce), sessionID: sessionID,
            serverSig: Base64URL.encode(try identity.signing.signature(for: message)))
    }

    public static func verifyServerHello(_ server: ServerHello, client: ClientHello, macIK: Data, macPK: Data) throws {
        guard server.t == "server_hello", server.v == 1, UUID(uuidString: server.sessionID) != nil else {
            throw MobileProtocolError.invalidHello
        }
        guard try Base64URL.decode(server.macIK, length: 32) == macIK,
            try Base64URL.decode(server.macPK, length: 32) == macPK
        else { throw MobileProtocolError.untrustedPeer }
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: macIK)
        let message = try serverMessage(
            client, Base64URL.decode(server.macEph, length: 32),
            Base64URL.decode(server.serverNonce, length: 16))
        guard try key.isValidSignature(Base64URL.decode(server.serverSig, length: 64), for: message) else {
            throw MobileProtocolError.invalidProof
        }
    }

    public static func sessionKeys(
        identity: MobileIdentity, ephemeral: EphemeralKey,
        client: ClientHello, server: ServerHello,
        role: E2EESessionCipher.Role
    ) throws -> SessionKeys {
        let isClient = role == .client
        let ownPK = isClient ? client.clientPK : server.macPK
        let ownEph = isClient ? client.clientEph : server.macEph
        guard UUID(uuidString: server.sessionID) != nil, ownPK == Base64URL.encode(identity.pk),
            ownEph == Base64URL.encode(ephemeral.publicKey.rawRepresentation)
        else { throw MobileProtocolError.invalidHello }
        let peerEph = try Base64URL.decode(isClient ? server.macEph : client.clientEph, length: 32)
        let peerPK = try Base64URL.decode(isClient ? server.macPK : client.clientPK, length: 32)
        let first = try shared(ephemeral, peerEph)
        let second = try shared(identity.agreement, peerPK)
        let ikm = first.withUnsafeBytes { Data($0) } + second.withUnsafeBytes { Data($0) }
        let salt = try Base64URL.decode(client.nonce, length: 16) + Base64URL.decode(server.serverNonce, length: 16)
        let sid = server.sessionID
        return SessionKeys(
            c2s: hkdf(ikm, salt: salt, info: Data(utf8: "jarvis-c2s-v1:" + sid)),
            s2c: hkdf(ikm, salt: salt, info: Data(utf8: "jarvis-s2c-v1:" + sid)), sessionID: sid)
    }

    private static func timestamp(_ ts: Int64) -> Data { Data(bigEndian: UInt64(ts)) }

    private static func serverMessage(_ client: ClientHello, _ ephemeral: Data, _ nonce: Data) throws -> Data {
        var message = Data(utf8: "jarvis-srv-hello-v1:")
        message += try Base64URL.decode(client.clientIK, length: 32)
        message += try Base64URL.decode(client.clientEph, length: 32)
        message += ephemeral
        message += try Base64URL.decode(client.nonce, length: 16)
        message += nonce
        return message
    }

    private static func checkKeys(_ data: Data...) throws {
        guard data.allSatisfy({ $0.count == 32 }) else { throw MobileProtocolError.invalidLength }
    }

    private static func shared(_ key: EphemeralKey, _ peer: Data) throws -> SharedSecret {
        let secret = try key.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
        guard secret.withUnsafeBytes({ $0.reduce(0, |) }) != 0 else { throw MobileProtocolError.untrustedPeer }
        return secret
    }

    private static func hkdf(_ input: Data, salt: Data, info: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input), salt: salt, info: info, outputByteCount: 32)
    }
}

public struct EncryptedFrame: Codable, Equatable, Sendable {
    public var t: String
    public var sid: String
    public var seq: UInt64
    public var ct: String

    public init(t: String = "enc", sid: String, seq: UInt64, ct: String) {
        self.t = t
        self.sid = sid
        self.seq = seq
        self.ct = ct
    }
}

/// Exactly one cipher per endpoint per fresh handshake. Reference semantics prevent
/// inadvertent counter copies. Authentication and window updates are atomic.
public final class E2EESessionCipher: Sendable {
    public enum Role: Sendable { case client, server }
    public let sessionID: String
    private let sendingKey: SymmetricKey
    private let receivingKey: SymmetricKey
    private let outbound: Data
    private let inbound: Data
    private let lastSent = Mutex<UInt64>(0)
    private let received = Mutex(Window())

    private struct Window {
        var highest: UInt64 = 0
        var mask: UInt64 = 0

        mutating func record(_ seq: UInt64) throws {
            guard seq != 0 else { throw MobileProtocolError.replay }
            if seq > highest {
                mask = (mask << (seq - highest)) | 1
                highest = seq
            } else {
                let offset = highest - seq
                guard offset < 64, mask & (1 << offset) == 0 else { throw MobileProtocolError.replay }
                mask |= 1 << offset
            }
        }
    }

    public init(keys: SessionKeys, role: Role) {
        sessionID = keys.sessionID
        sendingKey = role == .client ? keys.c2s : keys.s2c
        receivingKey = role == .client ? keys.s2c : keys.c2s
        outbound = Data(utf8: role == .client ? "C2S\0" : "S2C\0")
        inbound = Data(utf8: role == .client ? "S2C\0" : "C2S\0")
    }

    public func encrypt(_ plaintext: Data) throws -> EncryptedFrame {
        try lastSent.withLock { sent in
            guard sent < UInt64.max else { throw MobileProtocolError.sequenceExhausted }
            sent += 1
            let bytes = Data(bigEndian: sent)
            let box = try AES.GCM.seal(
                plaintext, using: sendingKey, nonce: .init(data: outbound + bytes),
                authenticating: Data(utf8: sessionID + ":") + bytes)
            return EncryptedFrame(sid: sessionID, seq: sent, ct: (box.ciphertext + box.tag).base64EncodedString())
        }
    }

    public func decrypt(_ frame: EncryptedFrame) throws -> Data {
        guard frame.t == "enc", frame.sid == sessionID,
            let decoded = Data(base64Encoded: frame.ct), decoded.count >= 16,
            decoded.base64EncodedString() == frame.ct
        else { throw MobileProtocolError.invalidFrame }
        return try received.withLock { window in
            var candidate = window
            try candidate.record(frame.seq)
            let bytes = Data(bigEndian: frame.seq)
            let box = try AES.GCM.SealedBox(combined: inbound + bytes + decoded)
            let clear = try AES.GCM.open(box, using: receivingKey, authenticating: Data(utf8: sessionID + ":") + bytes)
            window = candidate
            return clear
        }
    }
}

public enum EncryptedPushCodec {
    public static let budget = 3000

    public static func encrypt(payload: MobileNotificationPayload, pushKey: Data, deviceID: String) throws -> String {
        try encrypt(payload: payload, pushKey: SymmetricKey(data: pushKey), deviceID: deviceID)
    }

    public static func decrypt(enc: String, pushKey: Data, deviceID: String) throws -> MobileNotificationPayload {
        try decrypt(enc: enc, pushKey: SymmetricKey(data: pushKey), deviceID: deviceID)
    }

    public static func encrypt(payload: MobileNotificationPayload, pushKey: SymmetricKey, deviceID: String) throws
        -> String
    {
        guard pushKey.bitCount == 256, !deviceID.isEmpty else { throw MobileProtocolError.invalidLength }
        let clear = try MobileJSON.encoder().encode(payload)
        let box = try AES.GCM.seal(clear, using: pushKey, authenticating: Data(utf8: "jarvis-push-v1:" + deviceID))
        guard let bytes = box.combined else { throw MobileProtocolError.invalidFrame }
        let result = Base64URL.encode(bytes)
        guard result.utf8.count < budget else { throw MobileProtocolError.payloadTooLarge }
        return result
    }

    public static func decrypt(enc: String, pushKey: SymmetricKey, deviceID: String) throws -> MobileNotificationPayload
    {
        guard pushKey.bitCount == 256, !deviceID.isEmpty else { throw MobileProtocolError.invalidLength }
        guard enc.utf8.count <= budget else { throw MobileProtocolError.payloadTooLarge }
        let box = try AES.GCM.SealedBox(combined: Base64URL.decode(enc))
        let clear = try AES.GCM.open(box, using: pushKey, authenticating: Data(utf8: "jarvis-push-v1:" + deviceID))
        return try MobileJSON.decoder().decode(MobileNotificationPayload.self, from: clear)
    }
}
