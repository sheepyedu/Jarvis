import CryptoKit
import XCTest

@testable import JarvisMobileCore

extension SymmetricKey {
    fileprivate var hex: String { withUnsafeBytes { Data($0).hex } }
}

/// Expected bytes were generated independently with Node's crypto module.
struct Handshake {
    let client: MobileIdentity
    let mac: MobileIdentity
    let psk: SymmetricKey
    let ce: MobileCrypto.EphemeralKey
    let se: MobileCrypto.EphemeralKey
    let hello: ClientHello
    let reply: ServerHello
    let keys: SessionKeys
    let peerKeys: SessionKeys
    let phone: E2EESessionCipher
    let host: E2EESessionCipher

    init(pair: Bool = true, serverSeed: Int = 192, sid: String = Fixture.sid) throws {
        client = try .init(signingKey: Fixture.bytes(96), agreementKey: Fixture.bytes(128))
        mac = try .init(signingKey: Fixture.bytes(32), agreementKey: Fixture.bytes(64))
        psk = try MobileCrypto.pairPSK(pairSecret: Fixture.bytes(0), macIK: mac.ik, macPK: mac.pk)
        ce = try .init(rawRepresentation: Fixture.bytes(160))
        se = try .init(rawRepresentation: Fixture.bytes(serverSeed))
        hello = try MobileCrypto.makeClientHello(
            identity: client, ephemeral: ce, deviceID: Fixture.id,
            deviceName: "iPhone", macIK: mac.ik, pairPSK: pair ? psk : nil,
            nonce: Fixture.bytes(224, 16), ts: 1_798_369_000)
        reply = try MobileCrypto.makeServerHello(
            client: hello, identity: mac, ephemeral: se,
            serverNonce: Fixture.bytes(240, 16), sessionID: sid)
        keys = try MobileCrypto.sessionKeys(
            identity: client, ephemeral: ce, client: hello, server: reply, role: .client)
        peerKeys = try MobileCrypto.sessionKeys(
            identity: mac, ephemeral: se, client: hello, server: reply, role: .server)
        phone = E2EESessionCipher(keys: keys, role: .client)
        host = E2EESessionCipher(keys: peerKeys, role: .server)
    }

    var auth: MobileCrypto.ClientAuthentication {
        .registered(deviceID: Fixture.id, ik: client.ik, pk: client.pk, revoked: false)
    }
    func verify(_ candidate: ClientHello, _ auth: MobileCrypto.ClientAuthentication? = nil) throws {
        try MobileCrypto.verifyClientHello(
            candidate, macIK: mac.ik, authentication: auth ?? .pairing(psk: psk), now: Fixture.now)
    }
    func verify(_ candidate: ServerHello) throws {
        try MobileCrypto.verifyServerHello(candidate, client: hello, macIK: mac.ik, macPK: mac.pk)
    }
}

final class CryptoTests: XCTestCase {
    func testPairingPSKVector() throws {
        XCTAssertEqual(try Handshake().psk.hex, "e026ef2fd4cb03f56b48977fe6504fbb3ff0b8ac8b161de30f7ea7c3cbfa59db")
    }
    func testRouteVectors() throws {
        let h = try Handshake()
        XCTAssertEqual(
            MobileCrypto.hostRoutingID(macIK: h.mac.ik),
            "c55d8b9bd18d1abf6ab5881390ee852c147ced1d07b7a404f74fd4a4e8fdd9ea")
        XCTAssertEqual(
            MobileCrypto.deviceRoutingID(macIK: h.mac.ik, clientIK: h.client.ik),
            "85facb8557bba3b0c8d1bf100e6e21357a94453f2c79ca8069fe3de3ca3a56de")
    }
    func testPushKeyVectorAndAgreement() throws {
        let h = try Handshake()
        let key = try MobileCrypto.pushKey(
            staticKey: h.client.agreement, peerPK: h.mac.pk, macIK: h.mac.ik, clientIK: h.client.ik)
        XCTAssertEqual(key.hex, "bd1549e8a19895c23aa88426972115c31b349bcb60fc55cf5bf77312390f63e8")
        XCTAssertEqual(
            key,
            try MobileCrypto.pushKey(
                staticKey: h.mac.agreement, peerPK: h.client.pk, macIK: h.mac.ik, clientIK: h.client.ik))
    }
    func testRejectLowOrderPeer() throws {
        let h = try Handshake()
        XCTAssertThrowsError(
            try MobileCrypto.pushKey(
                staticKey: h.client.agreement, peerPK: Data(count: 32), macIK: h.mac.ik, clientIK: h.client.ik))
    }
    func testPairingProof() throws {
        let h = try Handshake()
        XCTAssertEqual(h.hello.pairProof, "jKRRGVHricf3geEtN3J1R0J0SKNXUuMI1FHOZ69Nyis")
        XCTAssertNil(h.hello.sig)
        try h.verify(h.hello)
    }
    func testReauthenticationSignature() throws {
        let h = try Handshake(pair: false)
        // CryptoKit may randomize Ed25519 signatures. Verify both implementations' transcripts.
        var node = h.hello
        node.sig = "z3pUAxbbuizNwXlkJ6K2eS7YMumynaf3LMhd-zDcPfeaiePIdKuvcsDTKkDMZsNctrVh2K9yoqzGL--kkOXLDA"
        try h.verify(node, h.auth)
        XCTAssertNil(h.hello.pairProof)
        try h.verify(h.hello, h.auth)
    }
    func testServerSignature() throws {
        let h = try Handshake()
        var node = h.reply
        node.serverSig = "QhpVsh6Ym0ngdY1HDcS5J59B4gKKdPeLiD7uJUUwyXfoNqRKtmavxsGAIS4IyNh0-hQgEARQcaYYUMMuLRs-Dw"
        try h.verify(node)
        try h.verify(h.reply)
    }
    func testNoSecretOnWire() throws {
        let h = try Handshake()
        let body = try MobileJSON.body(h.hello)
        XCTAssertEqual(
            Set(body.keys),
            ["t", "v", "device_id", "device_name", "client_ik", "client_pk", "client_eph", "nonce", "ts", "pair_proof"])
        XCTAssertFalse(String(describing: body).contains(Base64URL.encode(Fixture.bytes(0))))
    }
    func testPairWrongPSK() throws {
        let h = try Handshake()
        XCTAssertThrowsError(try h.verify(h.hello, .pairing(psk: h.keys.c2s)))
    }
    func testPairWithBothProofs() throws {
        let h = try Handshake()
        var candidate = h.hello
        candidate.sig = try Handshake(pair: false).hello.sig
        XCTAssertThrowsError(try h.verify(candidate))
    }
    func testPairTimestampBinding() throws {
        let h = try Handshake()
        var candidate = h.hello
        candidate.ts += 1
        XCTAssertThrowsError(try h.verify(candidate))
    }
    func testTimeSkew() throws {
        let h = try Handshake()
        XCTAssertThrowsError(
            try MobileCrypto.verifyClientHello(
                h.hello, macIK: h.mac.ik,
                authentication: .pairing(psk: h.psk), now: Fixture.now.addingTimeInterval(121)))
    }
    func testRevoked() throws {
        let h = try Handshake(pair: false)
        XCTAssertThrowsError(
            try h.verify(h.hello, .registered(deviceID: Fixture.id, ik: h.client.ik, pk: h.client.pk, revoked: true))
        ) {
            XCTAssertEqual($0 as? MobileProtocolError, .revoked)
        }
    }
    func testReauthRegistryBinding() throws {
        let h = try Handshake(pair: false)
        var candidate = h.hello
        candidate.clientPK = Base64URL.encode(h.mac.pk)
        XCTAssertThrowsError(try h.verify(candidate, h.auth))
    }
    func testReauthNonceBinding() throws {
        let h = try Handshake(pair: false)
        var candidate = h.hello
        candidate.nonce = h.reply.serverNonce
        XCTAssertThrowsError(try h.verify(candidate, h.auth))
    }
    func testServerPinIdentity() throws {
        let h = try Handshake()
        var candidate = h.reply
        candidate.macIK = h.hello.clientIK
        XCTAssertThrowsError(try h.verify(candidate))
    }
    func testServerPinStatic() throws {
        let h = try Handshake()
        var candidate = h.reply
        candidate.macPK = h.hello.clientPK
        XCTAssertThrowsError(try h.verify(candidate))
    }
    func testServerBindsEphemeral() throws {
        let h = try Handshake()
        var candidate = h.reply
        candidate.macEph = h.hello.clientEph
        XCTAssertThrowsError(try h.verify(candidate))
    }
    func testServerBindsNonce() throws {
        let h = try Handshake()
        var candidate = h.reply
        candidate.serverNonce = h.hello.nonce
        XCTAssertThrowsError(try h.verify(candidate))
    }
    func testSessionKeyVectors() throws {
        let h = try Handshake()
        XCTAssertEqual(h.keys.c2s.hex, "3e68ca082d5440d27f888b8628e0de4b4d306cbb16b7ba2da8f1f81d64cf2bfb")
        XCTAssertEqual(h.keys.s2c.hex, "c4bc39d94243233a489de48a93009e9d60901696e0db7ac7f9b9d54f332a60b3")
        XCTAssertEqual(h.keys.c2s, h.peerKeys.c2s)
        XCTAssertEqual(h.keys.s2c, h.peerKeys.s2c)
    }
    func testForwardSecrecy() throws {
        let a = try Handshake()
        let b = try Handshake(serverSeed: 191)
        XCTAssertNotEqual(a.keys.c2s, b.keys.c2s)
        XCTAssertNotEqual(a.keys.s2c, b.keys.s2c)
        XCTAssertThrowsError(try a.host.decrypt(b.phone.encrypt(Data())))
    }
    func testSessionIDChangesKeys() throws {
        let a = try Handshake()
        let b = try Handshake(sid: Fixture.id)
        XCTAssertNotEqual(a.keys.c2s, b.keys.c2s)
    }
    func testDirectionalCiphertextVectors() throws {
        let h = try Handshake()
        let clear = Data(#"{"kind":"ping"}"#.utf8)
        let up = try h.phone.encrypt(clear)
        let down = try h.host.encrypt(clear)
        XCTAssertEqual(up.ct, "faHbgwCdr5XOMipyJx22oezCB1vlgJpPamiVoplxGQ==")
        XCTAssertEqual(down.ct, "zrzrSn5g08gSYmlNwQeSn02yc4dtT1+1EPzlf2CoZQ==")
        XCTAssertEqual(try h.phone.decrypt(down), clear)
        XCTAssertEqual(try h.host.decrypt(up), clear)
    }
    func testZeroLengthPlaintext() throws {
        let h = try Handshake()
        XCTAssertEqual(try h.phone.decrypt(h.host.encrypt(Data())), Data())
    }
    func testMonotonic() throws {
        let h = try Handshake()
        for seq in 1...100 { XCTAssertEqual(try h.phone.encrypt(Data()).seq, UInt64(seq)) }
    }
    func testReplay() throws {
        let h = try Handshake()
        let frame = try h.phone.encrypt(Data())
        _ = try h.host.decrypt(frame)
        XCTAssertThrowsError(try h.host.decrypt(frame))
    }
    func testZeroSequenceRejected() throws {
        let h = try Handshake()
        var f = try h.phone.encrypt(Data())
        f.seq = 0
        XCTAssertThrowsError(try h.host.decrypt(f)) { XCTAssertEqual($0 as? MobileProtocolError, .replay) }
    }
    func testTamperedTagDoesNotConsumeSeq() throws {
        let h = try Handshake()
        let f = try h.phone.encrypt(Fixture.bytes(0))
        var tampered = f
        var bytes = try XCTUnwrap(Data(base64Encoded: f.ct))
        bytes[bytes.count - 1] ^= 1
        tampered.ct = bytes.base64EncodedString()
        XCTAssertThrowsError(try h.host.decrypt(tampered))
        XCTAssertEqual(try h.host.decrypt(f), Fixture.bytes(0))
    }
    func testForgedFutureDoesNotEvict() throws {
        let h = try Handshake()
        let f = try h.phone.encrypt(Data())
        var bad = f
        bad.seq = UInt64.max
        XCTAssertThrowsError(try h.host.decrypt(bad))
        XCTAssertNoThrow(try h.host.decrypt(f))
    }
    func testOutOfWindow() throws {
        let h = try Handshake()
        let frames = try (0...64).map { _ in try h.phone.encrypt(Data()) }
        _ = try h.host.decrypt(frames[64])
        XCTAssertThrowsError(try h.host.decrypt(frames[0]))
    }
    func testAll64SlotsReorderedAndDeduplicated() throws {
        let h = try Handshake()
        let frames = try (0..<64).map { _ in try h.phone.encrypt(Data()) }
        for f in frames.reversed() { XCTAssertNoThrow(try h.host.decrypt(f)) }
        for f in frames { XCTAssertThrowsError(try h.host.decrypt(f)) }
    }
    func testDirectionReflection() throws {
        let h = try Handshake()
        XCTAssertThrowsError(try h.phone.decrypt(h.phone.encrypt(Data())))
    }
    func testSessionBinding() throws {
        let h = try Handshake()
        var frame = try h.phone.encrypt(Data())
        frame.sid = Fixture.id
        XCTAssertThrowsError(try h.host.decrypt(frame))
    }
}

final class PushTests: XCTestCase {
    private let key = SymmetricKey(data: Fixture.bytes(70))
    private let payload = MobileNotificationPayload(
        kind: .workQuestion, title: "有问题", body: "确认授权？", route: "work/secret")
    private func encrypt() throws -> String {
        try EncryptedPushCodec.encrypt(payload: payload, pushKey: key, deviceID: Fixture.id)
    }
    func testNodePushCiphertext() throws {
        let fixture =
            "DA0ODxAREhMUFRYX1Tc6BaJxiKrDOsDTffsC7bg8o2b0Co6x8iagWcFXNQS5-u2aY4vXsNwvzqlXzMYQiac01WzA84vQuwh3cVAhAauYF2IWcJx4E_p_sSTRUNAWCY6m55MDVjLnS7FlVQ6sJK3dnmS7DRcHLLifcIbyxYbqmN4rSRMw-1l7f5enak9yWrSOMd0DlNDq6KLwdplNanxOgzI564YXKjGmXdEYc4Zg70alP_Gfl2UA4rDT5TuK-vuICHlQxLH6InCd1uz1W9aVLhPdH65ilGkB"
        let h = try Handshake()
        let pushKey = try MobileCrypto.pushKey(
            staticKey: h.client.agreement, peerPK: h.mac.pk, macIK: h.mac.ik, clientIK: h.client.ik)
        let decoded = try EncryptedPushCodec.decrypt(enc: fixture, pushKey: pushKey, deviceID: Fixture.id)
        XCTAssertEqual(decoded.kind, .workDone)
        XCTAssertEqual(decoded.route, "work/example")
        XCTAssertEqual(decoded.body, "测试已通过")
        XCTAssertEqual(decoded.at, "2026-12-27T19:00:00Z")
    }
    func testRoundTrip() throws {
        let enc = try encrypt()
        XCTAssertLessThan(enc.utf8.count, 3000)
        XCTAssertFalse(enc.contains("secret"))
        XCTAssertEqual(try EncryptedPushCodec.decrypt(enc: enc, pushKey: key, deviceID: Fixture.id), payload)
    }
    func testWireNames() throws { XCTAssertEqual(try MobileJSON.body(payload)["kind"], "work_question") }
    func testRandomIV() throws { XCTAssertNotEqual(try encrypt(), try encrypt()) }
    func testWrongDevice() throws {
        let enc = try encrypt()
        XCTAssertThrowsError(try EncryptedPushCodec.decrypt(enc: enc, pushKey: key, deviceID: Fixture.sid))
    }
    func testWrongKey() throws {
        let enc = try encrypt()
        XCTAssertThrowsError(
            try EncryptedPushCodec.decrypt(enc: enc, pushKey: .init(data: Fixture.bytes(0)), deviceID: Fixture.id))
    }
    func testWrongKeyLength() {
        XCTAssertThrowsError(
            try EncryptedPushCodec.encrypt(payload: payload, pushKey: .init(size: .bits128), deviceID: Fixture.id))
    }
    func testTamper() throws {
        var bytes = try Base64URL.decode(encrypt())
        bytes[0] ^= 1
        XCTAssertThrowsError(
            try EncryptedPushCodec.decrypt(enc: Base64URL.encode(bytes), pushKey: key, deviceID: Fixture.id))
    }
    func testOversizeDecode() {
        XCTAssertThrowsError(
            try EncryptedPushCodec.decrypt(enc: String(repeating: "A", count: 3001), pushKey: key, deviceID: Fixture.id)
        )
    }
    func testOversizeEncode() {
        var large = payload
        large.body = String(repeating: "字", count: 800)
        XCTAssertThrowsError(try EncryptedPushCodec.encrypt(payload: large, pushKey: key, deviceID: Fixture.id)) {
            XCTAssertEqual($0 as? MobileProtocolError, .payloadTooLarge)
        }
    }
}
