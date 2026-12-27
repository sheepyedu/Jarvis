import Foundation
import Network
import XCTest

@testable import JarvisMobileCore

/// No external services. Bind an ephemeral port on IPv4 loopback and speak
/// RFC 6455 using a different networking stack than the URLSession client.
private final class WirePeer: Sendable {
    let listener: NWListener
    let mac = MobileIdentity()
    let secret = MobileCrypto.randomSecret()
    let phone = MobileIdentity()
    let queue = DispatchQueue(label: "local.jarvis.test.wire")

    let losePairingReply: Bool

    init(losePairingReply: Bool = false) throws {
        self.losePairingReply = losePairingReply
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> RelayTransportClient {
        let ready = AsyncThrowingStream<UInt16, Error> { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let port = self?.listener.port { continuation.yield(port.rawValue) }
                    continuation.finish()
                case .failed(let error): continuation.finish(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                Task {
                    defer { connection.cancel() }
                    do { try await self.respond(connection) } catch {
                        // Local disconnects end the responder's receive loop.
                    }
                }
            }
            listener.start(queue: queue)
        }
        var ports = ready.makeAsyncIterator()
        guard let port = try await ports.next(), let url = URL(string: "ws://127.0.0.1:\(port)/") else {
            throw MobileTransportError.offline
        }
        let uri = try PairingURI(
            lan: url, pk: mac.pk, ik: mac.ik, code: secret,
            exp: Int64(Date().timeIntervalSince1970) + 60)
        return RelayTransportClient(
            pairing: uri, identity: phone, deviceID: Fixture.id, autoReconnect: false,
            requestTimeout: .seconds(2))
    }

    private func read<T: Decodable>(_ type: T.Type, _ conn: NWConnection) async throws -> T {
        let bytes: Data = try await withCheckedThrowingContinuation { reply in
            conn.receiveMessage { data, _, _, error in
                if let data {
                    reply.resume(returning: data)
                } else {
                    reply.resume(throwing: error ?? MobileTransportError.closed as Error)
                }
            }
        }
        return try MobileJSON.decoder().decode(type, from: bytes)
    }

    private func write<T: Encodable>(_ value: T, _ conn: NWConnection) async throws {
        let bytes = try MobileJSON.encoder().encode(value)
        let context = NWConnection.ContentContext(
            identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            conn.send(
                content: bytes, contentContext: context, isComplete: true,
                completion: .contentProcessed { error in
                    if let error { reply.resume(throwing: error) } else { reply.resume() }
                })
        }
    }

    private func respond(_ conn: NWConnection) async throws {
        let hello = try await read(ClientHello.self, conn)
        let psk = try MobileCrypto.pairPSK(pairSecret: secret, macIK: mac.ik, macPK: mac.pk)
        try MobileCrypto.verifyClientHello(
            hello, macIK: mac.ik,
            authentication: hello.pairProof != nil
                ? .pairing(psk: psk) : .registered(deviceID: Fixture.id, ik: phone.ik, pk: phone.pk, revoked: false))
        if losePairingReply && hello.pairProof != nil { return }
        let eph = MobileCrypto.EphemeralKey()
        let response = try MobileCrypto.makeServerHello(client: hello, identity: mac, ephemeral: eph)
        let keys = try MobileCrypto.sessionKeys(
            identity: mac, ephemeral: eph, client: hello, server: response, role: .server)
        let cipher = E2EESessionCipher(keys: keys, role: .server)
        try await write(JSONValue.object(["t": "relay_status", "host_online": true, "clients": 1]), conn)
        try await write(response, conn)
        func send(_ msg: MobileEnvelope) async throws {
            try await write(cipher.encrypt(MobileJSON.encoder().encode(msg)), conn)
        }
        var deferred: MobileEnvelope?
        while true {
            let frame = try await read(EncryptedFrame.self, conn)
            let request = try MobileJSON.decoder().decode(MobileEnvelope.self, from: cipher.decrypt(frame))
            switch request.op {
            case "pair.status":
                try await send(request.response(body: ["paired": .bool(hello.pairProof != nil)]))
            case "first", "second":
                if let prior = deferred {
                    try await send(request.response(body: request.body))
                    try await send(prior.response(body: prior.body))
                    deferred = nil
                } else {
                    deferred = request
                }
            case "events":
                try await send(.init(kind: .event, op: "chat.delta", cursor: 42, body: ["text": "stream"]))
                try await send(request.response(body: [:]))
            case "revoke":
                try await send(
                    .init(kind: .event, op: "device.revoke_notice", body: ["device_id": .string(Fixture.id)]))
            case "error":
                try await send(request.response(body: ["ok": false, "error": "unauthorized"]))
            default: try await send(request.response(body: request.body))
            }
        }
    }
}

@MainActor
final class LocalWireTests: XCTestCase {
    func testLANPairThenReauthenticate() async throws {
        let peer = try WirePeer()
        defer { peer.listener.cancel() }
        let client = try await peer.start()
        try await client.connect()
        let state = await client.state
        let firstSession = await client.sessionID
        let first = try await client.request(op: "pair.status")
        XCTAssertEqual(state, .connectedLAN)
        XCTAssertEqual(first.body["paired"], true)
        let key = try await client.pushKey()
        XCTAssertEqual(
            try MobileCrypto.pushKey(
                staticKey: peer.mac.agreement, peerPK: peer.phone.pk,
                macIK: peer.mac.ik, clientIK: peer.phone.ik), key)
        await client.disconnect()
        try await client.connect()
        let secondSession = await client.sessionID
        let second = try await client.request(op: "pair.status")
        XCTAssertNotEqual(firstSession, secondSession)
        XCTAssertEqual(second.body["paired"], false)
        await client.disconnect()
    }

    func testRecoverLostOneTimePairingReply() async throws {
        let peer = try WirePeer(losePairingReply: true)
        defer { peer.listener.cancel() }
        let client = try await peer.start()
        do {
            try await client.connect()
            XCTFail("The first server hello was dropped")
        } catch {}
        try await client.connect()
        let second = try await client.request(op: "pair.status")
        XCTAssertEqual(second.body["paired"], false)
        await client.disconnect()
    }

    func testReverseResponseMultiplexing() async throws {
        let peer = try WirePeer()
        defer { peer.listener.cancel() }
        let client = try await peer.start()
        try await client.connect()
        async let a = client.request(op: "first", body: ["key": 1])
        async let b = client.request(op: "second", body: ["key": 2])
        let values = try await [a, b]
        XCTAssertEqual(values.map(\.op), ["first", "second"])
        XCTAssertEqual(values.compactMap { $0.body["key"]?.int }, [1, 2])
        await client.disconnect()
    }

    func testEncryptedEventAndRemoteError() async throws {
        let peer = try WirePeer()
        defer { peer.listener.cancel() }
        let client = try await peer.start()
        try await client.connect()
        var stream = await client.events().makeAsyncIterator()
        _ = try await client.request(op: "events")
        let event = await stream.next()
        XCTAssertEqual(event?.cursor, 42)
        XCTAssertEqual(event?.body["text"], "stream")
        do {
            _ = try await client.request(op: "error")
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileTransportError, .rpc("unauthorized")) }
        await client.disconnect()
    }

    func testAuthenticatedRevocationFailsOutstandingRequest() async throws {
        let peer = try WirePeer()
        defer { peer.listener.cancel() }
        let client = try await peer.start()
        try await client.connect()
        do {
            _ = try await client.request(op: "revoke")
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileProtocolError, .revoked) }
        let state = await client.state
        XCTAssertEqual(state, .revoked)
        do {
            try await client.connect()
            XCTFail()
        } catch { XCTAssertEqual(error as? MobileProtocolError, .revoked) }
    }
}
