import AppKit
import CryptoKit
import Darwin
import Foundation
import JarvisMobileCore

private struct Provision: Decodable { let relay, token: String }
private enum CheckError: Error { case input, assertion, timeout, localSocket }
private struct QueueRead: Decodable {
    struct Item: Decodable { let device_id, enc: String }
    let ok: Bool
    let items: [Item]
}
private final class DirectOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// Own an unused, non-listening IPv4 port for the full duration of the fallback
// check. No service is stopped, no proxy is started and no real token is used.
private final class ClosedLoopback {
    private var fd: Int32 = -1
    let url: URL
    init() throws {
        let handle = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard handle >= 0 else { throw CheckError.localSocket }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(handle, $0, length) == 0 && getsockname(handle, $0, &length) == 0
            }
        }
        guard bound, let target = URL(string: "wss://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/jarvis-relay/") else {
            Darwin.close(handle)
            throw CheckError.localSocket
        }
        fd = handle
        url = target
    }
    deinit { if fd >= 0 { Darwin.close(fd) } }
}

@MainActor @main private struct RelayPublicChecks {
    private struct Result: Encodable {
        let stage: String
        let passed: Bool
        let durationMs: Int
        let failure: String?
        let urlError: Int?
    }
    private static var stage = "isolated-home"
    private static var started = ProcessInfo.processInfo.systemUptime
    private static let output = FileHandle(fileDescriptor: 3, closeOnDealloc: false)
    private static func report(_ error: Error? = nil) {
        let duration = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        let row = Result(stage: stage, passed: error == nil, durationMs: duration,
                         failure: error.map { String(describing: type(of: $0)) },
                         urlError: (error as? URLError)?.code.rawValue)
        if let bytes = try? JSONEncoder().encode(row) { output.write(bytes + Data([10])) }
    }
    private static func begin(_ label: String) {
        stage = label
        started = ProcessInfo.processInfo.systemUptime
    }
    private static func require(_ ok: Bool) throws { if !ok { throw CheckError.assertion } }
    private static func wait(_ condition: () async -> Bool) async throws {
        let until = ProcessInfo.processInfo.systemUptime + 20
        while ProcessInfo.processInfo.systemUptime < until {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw CheckError.timeout
    }
    static func main() async {
        DispatchQueue.global().asyncAfter(deadline: .now() + 165) {
            FileHandle(fileDescriptor: 3, closeOnDealloc: false).write(
                Data("{\"stage\":\"deadline\",\"passed\":false,\"durationMs\":165000}\n".utf8))
            exit(2)
        }
        do {
            guard let isolated = ProcessInfo.processInfo.environment["HOME"],
                  isolated.hasPrefix("/private/tmp/JarvisRelayPublic."),
                  isolated == ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] else { throw CheckError.input }
            // Foundation may normalize /private/tmp to /tmp on macOS.
            let home = URL(fileURLWithPath: isolated, isDirectory: true)
            try require(home.lastPathComponent == "home" && home.pathComponents.count == 5
                        && home.resolvingSymlinksInPath().path ==
                           FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path)
            report()
            begin("provision")
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard input.count <= 4096, let config = try? JSONDecoder().decode(Provision.self, from: input),
                  let endpoint = MobileCrypto.endpoint(config.relay), endpoint.scheme?.lowercased() == "https",
                  (32...256).contains(config.token.utf8.count),
                  config.token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw CheckError.input }
            report()
            try await run(home: home, config: config)
        } catch {
            // Never report localized descriptions, requests, response bodies,
            // NSError userInfo, URL query strings or device identities.
            report(error)
            exit(1)
        }
    }

    private static func snapshot(_ client: RelayTransportClient, expected: Set<String>) async throws {
        let engine = JarvisMobileCore.SyncOutboxEngine(transport: client)
        try await engine.rehydrate()
        try require(engine.snapshot.todos.count == expected.count && Set(engine.snapshot.todos.map(\.text)) == expected)
    }
    private static func run(home: URL, config: Provision) async throws {
        let backend = MobileTestBackend()
        let gateway = MobileGateway(root: home, backend: backend, loopback: true)
        defer { gateway.stop() }
        begin("public-host-and-loopback-ready")
        try gateway.store.configure(relayURL: config.relay, accessToken: config.token)
        try gateway.store.setEnabled(true)
        try await wait { gateway.relayConnected && gateway.port != nil }
        try require(gateway.lanURL.hasPrefix("ws://127.0.0.1:"))
        report()

        let identityA = MobileIdentity(), identityB = MobileIdentity()
        let idA = UUID().uuidString, idB = UUID().uuidString
        func pair(_ id: String, _ identity: MobileIdentity, lan: String) async throws -> RelayTransportClient {
            let qr = try gateway.store.pairing(lan: lan, name: "Relay fixture", refresh: true)
            let invitation = try JarvisMobileCore.PairingURI(qr.link)
            try require(invitation.relay?.absoluteString == config.relay && (invitation.lan == nil) == lan.isEmpty)
            try require(!qr.link.contains(config.token))
            try await wait { gateway.pairingRelayReady }
            let client = RelayTransportClient(pairing: invitation, identity: identity, deviceID: id,
                                              relayToken: config.token, autoReconnect: false, requestTimeout: .seconds(12))
            try await client.connect()
            try require(await client.state == .connectedRelay)
            try require(gateway.online.contains(id) && gateway.store.invitation == nil)
            return client
        }
        begin("dual-endpoints-selected-public-relay")
        let a = try await pair(idA, identityA, lan: gateway.lanURL)
        report()
        begin("relay-only-second-pairing")
        let b = try await pair(idB, identityB, lan: "")
        try require(gateway.online == Set([idA, idB]))
        report()

        begin("two-writers-and-cross-device-snapshots")
        let opA = UUID().uuidString, opB = UUID().uuidString
        let todoA = "Relay-A-" + UUID().uuidString, todoB = "Relay-B-" + UUID().uuidString
        let resultA = try await a.request(op: "todo.create", body: ["text": .string(todoA)], opId: opA)
        try await snapshot(b, expected: [todoA])
        let resultB = try await b.request(op: "todo.create", body: ["text": .string(todoB)], opId: opB)
        let expected: Set<String> = [todoA, todoB]
        try require(resultA.body["todo_id"]?.string != nil && resultB.body["todo_id"]?.string != nil
                    && resultA.body["todo_id"] != resultB.body["todo_id"])
        try require(Set(backend.desk.todos.map(\.text)) == expected && backend.desk.todos.count == 2)
        try await snapshot(a, expected: expected)
        report()

        begin("both-reauthenticate-in-host-room")
        let firstA = await a.sessionID, firstB = await b.sessionID
        await a.disconnect()
        await b.disconnect()
        try await wait { gateway.online.isEmpty }
        try await a.connect()
        try await b.connect()
        try require(await a.state == .connectedRelay)
        try require(await b.state == .connectedRelay)
        let nextA = await a.sessionID, nextB = await b.sessionID
        try require(firstA != nil && firstB != nil && nextA != nil && nextB != nil && nextA != firstA
                    && nextB != firstB && nextA != nextB && gateway.online == Set([idA,idB]))
        try await snapshot(a, expected: expected)
        try await snapshot(b, expected: expected)
        report()

        begin("deduplicated-retry-after-reconnect")
        let replay = try await a.request(op: "todo.create", body: ["text": .string(todoA)], opId: opA)
        try require(replay.body["deduped"]?.bool == true && replay.body["todo_id"] == resultA.body["todo_id"]
                    && backend.desk.todos.count == 2)
        report()

        let network = URLSessionConfiguration.ephemeral
        network.urlCache = nil
        network.httpCookieStorage = nil
        network.urlCredentialStorage = nil
        let session = URLSession(configuration: network, delegate: DirectOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func drain(_ id: String, _ identity: MobileIdentity) async throws -> [QueueRead.Item] {
            let route = JarvisMobileCore.MobileCrypto.deviceRoutingID(macIK: gateway.store.macIK, clientIK: identity.ik)
            guard let base = URL(string: config.relay), var parts = URLComponents(
                url: base.appending(path: "v1/push/pending"), resolvingAgainstBaseURL: false)
            else { throw CheckError.input }
            parts.queryItems = [.init(name: "rid", value: route), .init(name: "device_id", value: id)]
            guard let url = parts.url else { throw CheckError.input }
            var req = URLRequest(url: url, timeoutInterval: 12)
            req.setValue("Bearer " + config.token, forHTTPHeaderField: "Authorization")
            let (bytes,response) = try await session.data(for: req)
            try require((response as? HTTPURLResponse)?.statusCode == 200 && bytes.count < 524288)
            let result = try JSONDecoder().decode(QueueRead.self, from: bytes)
            try require(result.ok)
            return result.items
        }
        begin("mac-queued-encrypted-notification")
        let notice = MobileNotificationPayload(kind: "sync_alert", title: "Fixture",
                                              body: "Synthetic " + UUID().uuidString, route: "settings")
        let response = try await gateway.push.post(notice, deviceID: idA)
        try require(response.mobileString("delivered") == "queued")
        report()
        begin("isolated-drain-decrypt-and-empty-repoll")
        try require(try await drain(idB, identityB).isEmpty)
        let items = try await drain(idA, identityA)
        guard items.count == 1, let item = items.first, item.device_id == idA else { throw CheckError.assertion }
        let key = try await a.pushKey()
        let payload = try EncryptedPushCodec.decrypt(enc: item.enc, pushKey: key, deviceID: idA)
        try require(payload.id == notice.id && payload.kind == .syncAlert && payload.title == notice.title
                    && payload.route == notice.route && payload.body == notice.body && payload.at == notice.at
                    && payload.badge == notice.badge && payload.silent == notice.silent)
        try require(try await drain(idA, identityA).isEmpty)
        report()

        begin("same-sessions-after-42s-heartbeat-window")
        try await Task.sleep(for: .seconds(42))
        for client in [a,b] {
            let pong = try await client.request(.init(kind: .ping, op: "ping"))
            try require(pong.kind == .pong)
            try require(await client.state == .connectedRelay)
        }
        try require(await a.sessionID == nextA)
        try require(await b.sessionID == nextB)
        report()

        begin("revoke-one-keep-other-online")
        try gateway.store.revoke(deviceID: idB)
        try await wait { await b.state == .revoked }
        try require(gateway.store.device(idB) == nil && gateway.online == Set([idA]))
        do {
            try await b.connect()
            throw CheckError.assertion
        } catch MobileProtocolError.revoked {}
        try await snapshot(a, expected: expected)
        try require(await a.state == .connectedRelay)
        report()
        await b.disconnect()
        await a.disconnect()
        try await wait { gateway.online.isEmpty }

        begin("closed-local-relay-falls-back-to-lan")
        let local = try ClosedLoopback()
        defer { withExtendedLifetime(local) {} }
        let host = JarvisMobileCore.MobileHost(relay: local.url, lan: URL(string: gateway.lanURL),
                                                ik: gateway.store.macIK, pk: gateway.store.macPK)
        let fallback = RelayTransportClient(host: host, identity: identityA, deviceID: idA,
                                            relayToken: nil, autoReconnect: false, requestTimeout: .seconds(10))
        try await fallback.connect()
        try require(await fallback.state == .connectedLAN)
        try await snapshot(fallback, expected: expected)
        await fallback.disconnect()
        report()
        begin("clean-shutdown")
        try gateway.store.setEnabled(false)
        try require(gateway.port == nil && !gateway.relayConnected && gateway.online.isEmpty)
        report()
    }
}
