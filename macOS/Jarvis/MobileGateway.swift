import Combine
import CryptoKit
import Darwin
import Foundation
import Network

/// Deliberately no cookie jar, URL cache, credentials or redirects on relay requests.
private final class MobileRelayPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.httpMaximumConnectionsPerHost = 32
        return URLSession(configuration: config, delegate: MobileRelayPolicy(), delegateQueue: nil)
    }
    @MainActor static func request(_ store: MobilePairingStore, path: String, rid: String? = nil) throws -> URLRequest {
        guard store.enabled, let url = MobileCrypto.endpoint(store.relayURL),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw MobileError.unavailable }
        let tls = ["wss", "https"].contains(parts.scheme?.lowercased() ?? "")
        parts.scheme = rid == nil ? (tls ? "https" : "http") : (tls ? "wss" : "ws")
        parts.path = String(parts.path.drop(while: { $0 == "/" }))
        parts.path = (parts.path.isEmpty ? "" : "/" + parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) + path
        if let rid { parts.queryItems = [.init(name: "role", value: "host"), .init(name: "rid", value: rid)] }
        guard let endpoint = parts.url else { throw MobileError.malformed }
        var request = URLRequest(url: endpoint)
        if !store.accessToken.isEmpty { request.setValue("Bearer " + store.accessToken, forHTTPHeaderField: "Authorization") }
        return request
    }
}

@MainActor final class MobilePushBridge {
    private let store: MobilePairingStore
    private let session: URLSession
    init(store: MobilePairingStore, session: URLSession? = nil) {
        self.store = store
        self.session = session ?? MobileRelayPolicy.session()
    }
    func notifyMobile(kind: String, title: String, body: String, route: String) {
        guard store.enabled else { return }
        let payload = MobileNotificationPayload(kind: kind, title: title, body: body, route: route)
        for device in store.devices where !device.revoked {
            Task { [weak self] in _ = try? await self?.post(payload, deviceID: device.id) }
        }
    }
    @discardableResult func test(deviceID: String) async throws -> MobileJSON {
        try await post(.init(kind: "sync_alert", title: "Jarvis", body: "加密通知已送达 · Encrypted test", route: "settings"),
                       deviceID: deviceID)
    }
    func post(_ payload: MobileNotificationPayload, deviceID: String) async throws -> MobileJSON {
        guard let device = store.device(deviceID) else { throw MobileError.revoked }
        let enc = try MobileEncryptedPush.encrypt(payload, deviceID: deviceID, pushKey: device.pushKey)
        var request = try MobileRelayPolicy.request(store, path: "/v1/push/send")
        let body: MobileJSON = ["rid": MobileCrypto.deviceID(store.macIK, device.clientIK), "device_id": deviceID,
            "enc": enc, "fallback_title": "Jarvis", "fallback_body": "有新的进展", "sandbox": store.apns.useSandbox]
        request.httpBody = try body.mobileData()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpMethod = "POST"
        let (response, status) = try await session.data(for: request)
        guard (status as? HTTPURLResponse)?.statusCode == 200, response.count <= 8192,
              let answer = try? MobileCrypto.json(response), answer.mobileBool("ok") == true,
              let delivered = answer.mobileString("delivered"), ["queued", "apns", "sent"].contains(delivered)
        else { throw MobileError.unavailable }
        return ["ok": true, "delivered": delivered]
    }
}

@MainActor func notifyMobile(kind: String, title: String, body: String, route: String) {
    MobileGateway.shared.notifyMobile(kind: kind, title: title, body: body, route: route)
}

/// RFC 6455 server over a bare TCP NWConnection. Client frames must be masked.
/// Reassemble continuations before UTF-8 validation, allowing interleaved control frames.
@MainActor private final class MobileWebSocket {
    private let connection: NWConnection
    private var buffer = Data(), fragments = Data()
    private var fragmentType: UInt8?
    private var upgraded = false, closed = false
    private var pendingBytes = 0
    private let limit = 512 * 1024
    var onMessage: ((Data) -> Void)?
    var onClose: (() -> Void)?

    init(_ connection: NWConnection) { self.connection = connection }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: MainActor.assumeIsolated { self?.close() }
            default: break
            }
        }
        connection.start(queue: .main)
        receive()
    }
    func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose?()
        onClose = nil
        onMessage = nil
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, eof, error in
            MainActor.assumeIsolated {
            guard let self, !self.closed else { return }
            do {
                if let data { self.buffer.append(data) }
                if !self.upgraded { try self.upgrade() }
                if self.upgraded {
                    while !self.closed, try self.readFrame() {}
                }
                if eof || error != nil { self.close() }
                else if !self.closed { self.receive() }
            } catch { self.close() }
            }
        }
    }

    private func upgrade() throws {
        guard let split = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            guard buffer.count <= 16384 else { throw MobileError.oversized }
            return
        }
        guard split.lowerBound <= 16384, let head = String(data: buffer[..<split.lowerBound], encoding: .ascii)
        else { throw MobileError.malformed }
        let lines = head.components(separatedBy: "\r\n")
        let request = lines[0].components(separatedBy: " ")
        guard request.count == 3, request[0] == "GET", request[1].hasPrefix("/"), request[2] == "HTTP/1.1" else {
            throw MobileError.malformed
        }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  line.utf8.allSatisfy({ (32...126).contains($0) || $0 == 9 }) else { throw MobileError.malformed }
            let key = String(line[..<colon]).lowercased()
            guard headers[key] == nil, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
            else { throw MobileError.malformed }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let tokens = headers["connection"]?.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard headers["host"]?.isEmpty == false, headers["origin"] == nil, headers["transfer-encoding"] == nil,
              headers["content-length"] == nil || headers["content-length"] == "0",
              headers["upgrade"]?.lowercased() == "websocket", tokens?.contains("upgrade") == true,
              headers["sec-websocket-version"] == "13", let key = headers["sec-websocket-key"],
              Data(base64Encoded: key)?.count == 16 else { throw MobileError.malformed }
        // RFC 6455's fixed handshake digest is unrelated to the E2EE identity.
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated { if error != nil { self?.close() } }
        })
        upgraded = true
        buffer = Data(buffer[split.upperBound...])
    }

    private func readFrame() throws -> Bool {
        guard buffer.count >= 2 else { return false }
        let first = buffer[0], second = buffer[1], opcode = first & 15
        let fin = first & 128 != 0, marker = Int(second & 127)
        guard first & 112 == 0, second & 128 != 0, [0, 1, 2, 8, 9, 10].contains(opcode),
              opcode < 8 || (fin && marker <= 125) else { throw MobileError.malformed }
        let header = marker < 126 ? 2 : marker == 126 ? 4 : 10
        guard buffer.count >= header + 4 else { return false }
        let length = header == 2 ? UInt64(marker) : buffer[2..<header].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard length <= limit, marker != 126 || length >= 126, marker != 127 || length > 65535 else { throw MobileError.oversized }
        let start = header + 4, end = start + Int(length)
        guard buffer.count >= end else { return false }
        var payload = Data(buffer[start..<end])
        let mask = Array(buffer[header..<start])
        payload.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in bytes.indices { bytes[i] ^= mask[i & 3] }
        }
        buffer = Data(buffer.dropFirst(end))
        switch opcode {
        case 8:
            guard payload.count != 1 else { throw MobileError.malformed }
            send(payload, opcode: 8, closing: true)
            return false
        case 9: send(payload, opcode: 10)
        case 10: break
        default:
            guard (opcode == 0) == (fragmentType != nil), fragments.count + payload.count <= limit else { throw MobileError.malformed }
            if opcode != 0 { fragmentType = opcode }
            fragments.append(payload)
            if fin {
                guard fragmentType != 1 || String(data: fragments, encoding: .utf8) != nil else { throw MobileError.malformed }
                let data = fragments
                fragments = Data()
                fragmentType = nil
                onMessage?(data)
            }
        }
        return true
    }

    func send(_ data: Data, opcode: UInt8 = 1, closing: Bool = false) {
        guard upgraded, !closed, data.count <= limit, pendingBytes < 2 << 20 else { close(); return }
        var frame = Data([128 | opcode])
        if data.count < 126 { frame.append(UInt8(data.count)) }
        else if data.count <= 65535 {
            frame.append(126)
            frame.append(contentsOf: MobileCrypto.be(UInt64(data.count)).suffix(2))
        } else {
            frame.append(127)
            frame.append(MobileCrypto.be(UInt64(data.count)))
        }
        frame.append(data)
        pendingBytes += frame.count
        let size = frame.count
        connection.send(content: frame, completion: .contentProcessed { [self] error in
            MainActor.assumeIsolated {
                self.pendingBytes -= size
                if closing || error != nil { self.close() }
            }
        })
    }
}

@MainActor private final class MobileRelayLink {
    let rid: String
    private let session: URLSession
    private let request: URLRequest
    private var task: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var attempt = 0
    private var outstanding = 0
    private var probe: Date?
    private(set) var ready = false
    var onData: ((String, MobileJSON) -> Void)?
    var status: ((Bool, Int?) -> Void)?
    var onEmpty: (() -> Void)?

    init(store: MobilePairingStore, session: URLSession, rid: String) throws {
        self.rid = rid
        self.session = session
        request = try MobileRelayPolicy.request(store, path: "/v1/ws", rid: rid)
    }

    func start() {
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let ws = session.webSocketTask(with: request)
                // Allow room for the routing envelope around a full-size client frame.
                ws.maximumMessageSize = 512 * 1024 + 256
                socket = ws
                ws.resume()
                let began = Date()
                let heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        guard let self, self.socket === ws else { return }
                        if self.probe != nil { ws.cancel(with: .goingAway, reason: nil); return }
                        let time = Date()
                        self.probe = time
                        ws.sendPing { [weak self] error in
                            Task { @MainActor in
                                guard let self, self.socket === ws else { return }
                                self.probe = nil
                                if error != nil { ws.cancel(with: .goingAway, reason: nil); return }
                                self.status?(self.ready, max(0, Int(Date().timeIntervalSince(time) * 1000)))
                            }
                        }
                        try? await Task.sleep(for: .seconds(20))
                    }
                }
                do {
                    while !Task.isCancelled {
                        let message = try await ws.receive()
                        guard socket === ws else { break }
                        let bytes: Data
                        switch message {
                        case .data(let data): bytes = data
                        case .string(let text): bytes = Data(text.utf8)
                        @unknown default: continue
                        }
                        guard let packet = try? MobileCrypto.json(bytes) else { continue }
                        if packet.mobileString("t") == "relay_status" {
                            ready = packet.mobileBool("host_online") == true
                            status?(ready, nil)
                            if packet.mobileInt("clients") == 0 { onEmpty?() }
                        } else if let cid = packet.mobileString("cid"), !cid.isEmpty, cid.utf8.count <= 128, cid != "*",
                                  let frame = packet["frame"] as? MobileJSON { onData?(cid, frame) }
                    }
                } catch {}
                heartbeat.cancel()
                ws.cancel(with: .goingAway, reason: nil)
                if Task.isCancelled { return }
                ready = false
                socket = nil
                probe = nil
                outstanding = 0
                status?(false, nil)
                if Date().timeIntervalSince(began) >= SshReconnectLadder.stableConnectionSeconds { attempt = 0 }
                let delay = SshReconnectLadder.delay(attempt: attempt)
                attempt = min(8, attempt + 1)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }
    func stop() {
        task?.cancel()
        task = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        ready = false
    }
    func send(_ packet: MobileJSON, to cid: String) {
        guard let socket, let bytes = try? (["to": cid, "frame": packet] as MobileJSON).mobileData(),
              bytes.count <= 524288 else { return }
        guard outstanding < 2 << 20 else { socket.cancel(with: .goingAway, reason: nil); return }
        outstanding += bytes.count
        let count = bytes.count
        socket.send(.string(String(decoding: bytes, as: UTF8.self))) { [weak self] error in
            Task { @MainActor in
                guard let self, self.socket === socket else { return }
                self.outstanding -= count
                if error != nil { socket.cancel(with: .goingAway, reason: nil) }
            }
        }
    }
}

@MainActor final class MobileGateway: ObservableObject {
    static let shared = MobileGateway()
    private final class Peer {
        let id = UUID()
        let socket: MobileWebSocket?
        let rid, cid: String?
        var handshake: MobileHandshake?
        var lastActivity = Date()
        var ping: (id: String, time: Date)?
        var lastPing = Date()
        var jobs = 0
        var rateStart = Date()
        var count = 0
        init(socket: MobileWebSocket? = nil, rid: String? = nil, cid: String? = nil) {
            self.socket = socket
            self.rid = rid
            self.cid = cid
        }
    }

    let store: MobilePairingStore
    let sync: MobileSyncCoordinator
    let push: MobilePushBridge
    let voice = MobileVoiceBridge()
    @Published private(set) var port: UInt16?
    @Published private(set) var relayConnected = false
    @Published private(set) var latencyMS: Int?
    @Published private(set) var online = Set<String>()
    @Published private(set) var relayed = Set<String>()
    @Published private(set) var lanError = false
    private var listener: NWListener?
    private var peers = [UUID: Peer]()
    private var relays = [String: MobileRelayLink]()
    private let http = MobileRelayPolicy.session()
    private var monitor: Task<Void, Never>?
    private weak var app: JarvisStore?
    private weak var memories: MemoryStore?
    private weak var work: WorkSession?
    private let loopback: Bool
    private let backend: MobileTestBackend?
    private var nextAttempt = Date.distantPast
    private var lastSync = Date.distantPast

    init(root: URL = ConnectorBridge.home, backend: MobileTestBackend? = nil, loopback: Bool = false) {
        self.backend = backend
        self.loopback = loopback
        store = MobilePairingStore(root: root)
        sync = MobileSyncCoordinator(root: root, backend: backend)
        push = MobilePushBridge(store: store, session: http)
        store.onRevoke = { [weak self] in self?.revoke($0) }
        store.onPolicyChanged = { [weak self] in self?.sync.lock(deviceID: $0) }
        store.onConfigurationChanged = { [weak self] in self?.restart() }
        store.onInvitationChanged = { [weak self] in
            Task { @MainActor in self?.reconcileRelay() }
        }
        sync.onEvent = { [weak self] event in self?.broadcast(event) }
        sync.sendPush = { [weak self] id in
            guard let self else { throw MobileError.unavailable }
            return try await self.push.test(deviceID: id)
        }
        sync.voiceStart = { [weak self] body, device, sid in
            guard let self else { throw MobileError.unavailable }
            return try self.voice.start(body, sid: sid, deviceID: device.id)
        }
        voice.output = { [weak self] sid, op, body in
            guard let self, let peer = self.peers.values.first(where: { $0.handshake?.cipher.sid == sid }) else { return }
            self.send(self.envelope("voice", op, body), peer: peer)
        }
        voice.backgroundDone = { [weak self] id, chat in
            guard let self else { return }
            let payload = MobileNotificationPayload(kind: "chat_reply", title: "Jarvis", body: "回复已就绪 · Reply ready",
                                                    route: "chat/" + chat.uuidString)
            Task { _ = try? await self.push.post(payload, deviceID: id) }
        }
    }

    func bind(app: JarvisStore, memories: MemoryStore, work: WorkSession? = nil) {
        self.app = app
        self.memories = memories
        self.work = work ?? .shared
        restart()
    }
    func start(app: JarvisStore, memories: MemoryStore, work: WorkSession? = nil) {
        bind(app: app, memories: memories, work: work)
    }
    func notifyMobile(kind: String, title: String, body: String, route: String) {
        push.notifyMobile(kind: kind, title: title, body: body, route: route)
    }
    func restart() {
        stop()
        guard store.enabled else { return }
        if let app, let memories, let work {
            sync.bind(app: app, memories: memories, work: work)
            voice.bind(app)
        } else if backend == nil { return }
        startLAN()
        reconcileRelay()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
    func stop() {
        monitor?.cancel()
        monitor = nil
        listener?.cancel()
        listener = nil
        port = nil
        lanError = false
        relayConnected = false
        latencyMS = nil
        for peer in Array(peers.values) { drop(peer) }
        for relay in relays.values { relay.stop() }
        relays.removeAll()
        sync.detach()
        voice.stop()
    }
    var pairingRelayReady: Bool {
        guard let rid = store.invitation?.rid else { return false }
        return relays[rid]?.ready == true
    }
    var lanURL: String {
        guard let port else { return "" }
        if loopback { return "ws://127.0.0.1:\(port)" }
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            defer { freeifaddrs(list) }
            var ptr = list
            while let item = ptr?.pointee {
                ptr = item.ifa_next
                guard let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
                      item.ifa_flags & UInt32(IFF_UP) != 0, String(cString: item.ifa_name).hasPrefix("en") else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    return "ws://\(String(cString: host)):\(port)"
                }
            }
        }
        guard let local = Host.current().name, local.hasSuffix(".local") else { return "" }
        return "ws://\(local):\(port)"
    }

    private func startLAN() {
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            if loopback { parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any) }
            let server = try NWListener(using: parameters, on: loopback ? .any : 47910)
            if !loopback { server.service = .init(name: nil, type: "_jarvis-mobile._tcp") }
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                MainActor.assumeIsolated {
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    self.port = server.port?.rawValue
                    self.lanError = false
                case .failed, .cancelled:
                    self.port = nil
                    self.listener = nil
                    self.lanError = true
                    self.nextAttempt = Date().addingTimeInterval(5)
                    server.cancel()
                default: break
                }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                MainActor.assumeIsolated {
                guard let self, let server, self.listener === server, self.store.enabled, self.peers.count < 48
                else { connection.cancel(); return }
                let socket = MobileWebSocket(connection), peer = Peer(socket: socket)
                self.peers[peer.id] = peer
                socket.onClose = { [weak self, weak peer] in if let peer { self?.drop(peer) } }
                socket.onMessage = { [weak self, weak peer] data in
                    guard let self, let peer else { return }
                    guard let frame = try? MobileCrypto.json(data) else { self.drop(peer); return }
                    self.receive(frame, from: peer)
                }
                socket.start()
                }
            }
            server.start(queue: .main)
        } catch {
            lanError = true
            nextAttempt = Date().addingTimeInterval(5)
        }
    }

    /// The QR room accepts a single pairing. Keep its transport alive while the
    /// authenticated phone uses it. All reconnects use the long-lived host room.
    private func reconcileRelay() {
        guard store.enabled, !store.relayURL.isEmpty, monitor != nil || listener != nil else { return }
        var wanted = Set([store.hostRID])
        if let invite = store.invitation, Double(invite.expires) > Date().timeIntervalSince1970 { wanted.insert(invite.rid) }
        for peer in peers.values where peer.handshake != nil {
            if let rid = peer.rid { wanted.insert(rid) }
        }
        for rid in Array(relays.keys) where !wanted.contains(rid) { relays.removeValue(forKey: rid)?.stop() }
        for rid in wanted where relays[rid] == nil {
            guard let link = try? MobileRelayLink(store: store, session: http, rid: rid) else { continue }
            relays[rid] = link
            link.onData = { [weak self, weak link] cid, frame in
                guard let self, let link, self.relays[rid] === link else { return }
                let match = self.peers.values.first { $0.rid == rid && $0.cid == cid }
                if let match, frame.mobileString("t") == "hello" { self.drop(match) }
                let peer = self.peers.values.first { $0.rid == rid && $0.cid == cid } ?? Peer(rid: rid, cid: cid)
                guard self.peers.count < 48 || self.peers[peer.id] != nil else { return }
                self.peers[peer.id] = peer
                self.receive(frame, from: peer)
            }
            link.onEmpty = { [weak self] in self?.dropRoom(rid) }
            link.status = { [weak self, weak link] ready, latency in
                guard let self, let link, self.relays[rid] === link else { return }
                if self.store.hostRID == rid {
                    self.relayConnected = ready
                    if !ready || latency != nil { self.latencyMS = latency }
                }
                if !ready { self.dropRoom(rid) }
            }
            link.start()
        }
    }

    private func dropRoom(_ rid: String) {
        for peer in peers.values.filter({ $0.rid == rid }) { drop(peer) }
    }
    private func tick() {
        let now = Date()
        if listener == nil && now >= nextAttempt { startLAN() }
        if !online.isEmpty, now.timeIntervalSince(lastSync) >= 0.4 {
            lastSync = now
            try? sync.refresh()
        }
        for peer in Array(peers.values) {
            if now.timeIntervalSince(peer.lastActivity) > (peer.handshake == nil ? 12 : 65) { drop(peer); continue }
            if peer.handshake != nil, now.timeIntervalSince(peer.lastPing) > 15 {
                peer.lastPing = now
                let id = UUID().uuidString
                peer.ping = (id, now)
                send(envelope("ping", "ping", [:], id: id), peer: peer)
            }
        }
        if let invite = store.invitation, Double(invite.expires) <= now.timeIntervalSince1970, relays[invite.rid] != nil {
            reconcileRelay()
        }
    }

    private func drop(_ peer: Peer, drain: Bool = false) {
        guard peers.removeValue(forKey: peer.id) != nil else { return }
        if let auth = peer.handshake {
            sync.disconnect(deviceID: auth.deviceID, sid: auth.cipher.sid)
            voice.disconnect(auth.cipher.sid)
            if !peers.values.contains(where: { $0.handshake?.deviceID == auth.deviceID && $0.rid != nil }) {
                relayed.remove(auth.deviceID)
            }
            if !peers.values.contains(where: { $0.handshake?.deviceID == auth.deviceID }) {
                online.remove(auth.deviceID)
                if store.enabled { store.seen(auth.deviceID, force: true) }
            }
        }
        peer.handshake = nil
        if !drain { peer.socket?.close() }
        if peer.rid != nil {
            Task { [weak self] in
                if drain { try? await Task.sleep(for: .seconds(1)) }
                self?.reconcileRelay()
            }
        }
    }
    private func revoke(_ id: String) {
        sync.lock(deviceID: id)
        for peer in peers.values.filter({ $0.handshake?.deviceID == id }) {
            send(envelope("event", "device.revoke_notice", ["device_id": id]), peer: peer, closing: true)
            drop(peer, drain: true)
        }
    }
    private func envelope(_ kind: String, _ op: String, _ body: MobileJSON, id: String = UUID().uuidString) -> MobileJSON {
        ["kind": kind, "id": id, "op": op, "ts": Int64(Date().timeIntervalSince1970 * 1000), "body": body]
    }

    private func write(_ frame: MobileJSON, peer: Peer, closing: Bool = false) {
        if let socket = peer.socket, let data = try? frame.mobileData() { socket.send(data, closing: closing) }
        else if let rid = peer.rid, let cid = peer.cid { relays[rid]?.send(frame, to: cid) }
    }
    private func send(_ envelope: MobileJSON, peer: Peer, closing: Bool = false) {
        guard peers[peer.id] === peer else { return }
        do {
            guard let frame = try peer.handshake?.cipher.seal(envelope) else { return }
            guard (frame.mobileString("ct")?.utf8.count ?? 0) < 523700 else { throw MobileError.oversized }
            write(frame, peer: peer, closing: closing)
        } catch { drop(peer) }
    }
    private func broadcast(_ event: MobileSyncDelta) {
        var packet = envelope("event", event.op, event.body)
        packet["cursor"] = event.seq
        for peer in Array(peers.values) where peer.handshake != nil { send(packet, peer: peer) }
    }
    private func receive(_ frame: MobileJSON, from peer: Peer) {
        guard peers[peer.id] === peer, store.enabled else { drop(peer); return }
        let now = Date()
        if now.timeIntervalSince(peer.rateStart) >= 1 { peer.rateStart = now; peer.count = 0 }
        peer.count += 1
        guard peer.count <= 240 else { drop(peer); return }
        do {
            if peer.handshake == nil {
                let auth = try store.authenticate(frame, room: peer.rid)
                peer.handshake = auth
                peer.lastActivity = now
                online.insert(auth.deviceID)
                if peer.rid != nil { relayed.insert(auth.deviceID) }
                write(auth.hello, peer: peer)
                return
            }
            guard let request = try peer.handshake?.cipher.open(frame), let auth = peer.handshake,
                  store.device(auth.deviceID) != nil, let kind = request.mobileString("kind"),
                  let op = request.mobileString("op"), let id = request.mobileString("id"), id.utf8.count <= 128,
                  let body = request["body"] as? MobileJSON else { throw MobileError.malformed }
            peer.lastActivity = now
            store.seen(auth.deviceID)
            if kind == "ping" { send(envelope("pong", op, body, id: id), peer: peer); return }
            if kind == "pong" {
                if let ping = peer.ping, ping.id == id {
                    let rtt = max(0, Int(now.timeIntervalSince(ping.time) * 1000))
                    peer.ping = nil
                    latencyMS = rtt
                    voice.measure(sid: auth.cipher.sid, rttMS: rtt)
                }
                return
            }
            if op.hasPrefix("voice."), op != "voice.start" {
                do {
                    let result = try voice.handle(op, body: body, sid: auth.cipher.sid)
                    if kind == "req" { send(envelope("res", op, result, id: id), peer: peer) }
                } catch {
                    if kind == "req" { send(envelope("res", op, ["ok": false, "error": "invalid_voice"], id: id), peer: peer) }
                }
                return
            }
            guard kind == "req" || (kind == "voice" && op == "voice.start"), peer.jobs < 32 else { throw MobileError.busy }
            peer.jobs += 1
            Task { [weak self, weak peer] in
                guard let self, let peer, self.peers[peer.id] === peer, let device = self.store.device(auth.deviceID) else { return }
                defer { peer.jobs -= 1 }
                var result: MobileJSON
                do {
                    result = try await self.sync.handle(request, device: device, sid: auth.cipher.sid)
                    if try result.mobileData().count > 390000 { throw MobileError.oversized }
                } catch { result = ["ok": false, "error": (error as? MobileError)?.rawValue ?? "unavailable"] }
                guard self.peers[peer.id] === peer, self.store.device(auth.deviceID) != nil else { return }
                var reply = self.envelope("res", op, result, id: id)
                reply["op_id"] = request.mobileString("op_id")
                reply["cursor"] = result.mobileInt("sync_cursor") ?? self.sync.syncCursor
                self.send(reply, peer: peer)
            }
        } catch MobileError.replay {
            if peer.handshake == nil { drop(peer) }
        } catch { drop(peer) }
    }
}

/// An ordered, bounded JSON-lines pipe to the same voice engines as the Mac UI.
/// Only the paired phone supplies microphone samples. No Mac audio device is opened.
private final class MobileVoiceProcess: @unchecked Sendable {
    let process = Process()
    private let input = Pipe(), output = Pipe()
    private let writer = DispatchQueue(label: "local.jarvis.mobile.voice")
    private let slots = DispatchSemaphore(value: 64)
    func launch(local: Bool, speed: Double, receive: @escaping @MainActor @Sendable (MobileJSON) -> Void) throws {
        guard let scripts = VoiceSettings.bundledScriptsDir else { throw MobileError.unavailable }
        let root = VoiceSettings.voiceSupportRoot.appendingPathComponent(local ? "local" : "codex-rt")
        let python = root.appendingPathComponent("venv/bin/python")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { throw MobileError.unavailable }
        let script = scripts.appendingPathComponent(local ? "local_voice.py" : "codex_webrtc.py")
        process.executableURL = python
        process.arguments = ["-IBu", script.path] + (local ? ["--models-dir", root.appendingPathComponent("models").path,
                                                                 "--speed", String(speed)] : [])
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY",
             "ALL_PROXY", "SSL_CERT_FILE", "__CF_USER_TEXT_ENCODING"].contains($0.key.uppercased())
        }
        environment["PATH"] = WorkBridge.paths.joined(separator: ":")
        process.environment = environment
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        let reader = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                if pending.count > 4 << 20 { break }
                while let end = pending.firstIndex(of: 10) {
                    let line = Data(pending[..<end])
                    pending.removeSubrange(...end)
                    if let packet = try? MobileCrypto.json(line) { DispatchQueue.main.async { receive(packet) } }
                }
            }
            DispatchQueue.main.async { receive(["type": "closed"]) }
        }
    }
    func send(_ body: MobileJSON) {
        guard let bytes = try? body.mobileData() else { return }
        let audio = body.mobileString("op") == "mic"
        if audio && slots.wait(timeout: .now()) != .success { return }
        writer.async { [self] in
            defer { if audio { slots.signal() } }
            try? input.fileHandleForWriting.write(contentsOf: bytes + Data([10]))
        }
    }
    func stop() {
        send(["op": "stop"])
        writer.async { [self] in try? input.fileHandleForWriting.close() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in
            if process.isRunning { process.terminate() }
        }
    }
}

@MainActor final class MobileVoiceBridge {
    private final class Call {
        let id = UUID().uuidString
        let sid, deviceID, engine: String
        let chat: UUID
        let rate: Int
        var currentTurnID = 1, down = 0
        var up: Int64 = -1
        var rtt = 0, jitter = 0
        var detached = false, submitted = false, ready = false
        var phase = "connecting"
        var process: MobileVoiceProcess?
        var task: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var audio = Data()
        var transcript = [String: String]()
        var utterance = UUID().uuidString
        init(sid: String, deviceID: String, chat: UUID, engine: String, rate: Int) {
            self.sid = sid
            self.deviceID = deviceID
            self.chat = chat
            self.engine = engine
            self.rate = rate
        }
    }
    private weak var app: JarvisStore?
    private var calls = [String: Call]()
    var output: ((String, String, MobileJSON) -> Void)?
    var backgroundDone: ((String, UUID) -> Void)?
    var onAudio: ((String, Int, Data) -> Void)?
    var onCancel: ((String, Int) -> Void)?
    var onHangup: ((String, Bool) -> Void)?
    func bind(_ app: JarvisStore) { self.app = app }

    func start(_ body: MobileJSON, sid: String, deviceID: String) throws -> MobileJSON {
        let engine = body.mobileString("engine") ?? "codex"
        let rate = Int(body.mobileInt("sample_rate") ?? (engine == "local" ? 16000 : 24000))
        guard ["codex", "local"].contains(engine), [16000, 24000].contains(rate),
              ["pcm16", "adpcm"].contains(body.mobileString("codec") ?? "pcm16"),
              calls.count < 8, !calls.values.contains(where: { $0.sid == sid && !$0.detached }) else { throw MobileError.malformed }
        let chat = body.mobileString("chat_id").flatMap(UUID.init(uuidString:)) ?? UUID()
        let call = Call(sid: sid, deviceID: deviceID, chat: chat, engine: engine, rate: rate)
        calls[call.id] = call
        do { try begin(call) } catch { end(call); throw error }
        return ["voice_session_id": call.id, "turn_id": 1, "chat_id": chat.uuidString, "sample_rate": rate,
                "codec": "pcm16", "phase": call.phase]
    }

    private func begin(_ call: Call) throws {
        guard let app else { call.ready = true; call.phase = "listening"; return }
        let local = call.engine == "local"
        let binary = local ? nil : WorkBridge.resolve("codex")
        guard local || binary != nil else { throw MobileError.unavailable }
        let process = MobileVoiceProcess(), turn = call.currentTurnID
        call.process = process
        let settings = VoiceSettings.shared
        try process.launch(local: local, speed: settings.meloSpeed) { [weak self, weak call, weak process] packet in
            guard let self, let call, let process, call.process === process, call.currentTurnID == turn else { return }
            self.consume(packet, id: call.id, turn: turn)
        }
        if let binary {
            let entries = app.desk.chats.first { $0.id == call.chat }?.entries ?? []
            let history = HomeVoiceController.buildHistoryInjection(from: entries, access: .selected)
            let prompt = HomeVoiceController.voicePolicy(.selected)
            let model = settings.codexBackingModel
            let modelName = model.isEmpty || model == "home" ? WorkOptions.load(.codex, .standard, home: true).model : model
            process.send(["op": "start", "binary": binary, "voice": settings.codexVoice, "model": modelName,
                          "allowWeb": false, "tools": [], "prompt": prompt, "instructions": prompt,
                          "history": history.map { ["role": $0.role, "text": $0.text] }])
        }
    }

    func measure(sid: String, rttMS: Int) {
        for call in calls.values where call.sid == sid && !call.detached {
            let sample = min(120000, max(0, rttMS))
            if call.rtt > 0 { call.jitter = (3 * call.jitter + abs(sample - call.rtt)) / 4 }
            call.rtt = sample
            state(call, call.phase)
        }
    }
    private func state(_ call: Call, _ phase: String) {
        call.phase = phase
        _ = deliver("voice.state", id: call.id, turn: call.currentTurnID, body: [
            "phase": phase, "rtt_ms": call.rtt, "jitter_ms": call.jitter, "slow_network": call.rtt > 800])
    }

    /// Final fence is shared by delayed PCM, partial transcription and state callbacks.
    @discardableResult func deliver(_ op: String, id: String, turn: Int, body: MobileJSON) -> Bool {
        guard let call = calls[id], !call.detached, turn == call.currentTurnID else { return false }
        var packet = body
        packet["voice_session_id"] = id
        packet["turn_id"] = turn
        output?(call.sid, op, packet)
        return true
    }

    func handle(_ op: String, body: MobileJSON, sid: String) throws -> MobileJSON {
        guard let id = body.mobileString("voice_session_id"), let call = calls[id], call.sid == sid, !call.detached
        else { throw MobileError.not_found }
        switch op {
        case "voice.barge_in":
            guard let next = body.mobileInt("new_turn_id"), next > call.currentTurnID else { return ["dropped": true] }
            let old = call.currentTurnID
            call.currentTurnID = Int(next)
            call.audio.removeAll()
            call.up = -1
            call.down = 0
            call.submitted = false
            call.ready = false
            call.transcript.removeAll()
            call.utterance = UUID().uuidString
            call.task?.cancel()
            call.process?.send(["op": "cancel", "id": String(old)])
            call.process?.stop()
            call.process = nil
            onCancel?(id, old)
            // Codex RTP carries no per-packet turn ID. A fresh producer prevents
            // any buffered tail from the old media session acquiring a newer ID.
            do { try begin(call) } catch { end(call); throw error }
            state(call, call.ready ? "listening" : "connecting")
        case "voice.audio_up":
            guard body.mobileInt("turn_id") == Int64(call.currentTurnID),
                  let seq = body.mobileInt("seq"), seq > call.up else { return ["dropped": true] }
            guard let text = body.mobileString("pcm_b64"), text.utf8.count <= 128000,
                  let pcm = Data(base64Encoded: text), !pcm.isEmpty, pcm.count % 2 == 0 else { throw MobileError.malformed }
            call.up = seq
            let audio = Self.convert(pcm, from: call.rate, to: call.engine == "local" ? 16000 : 24000)
            onAudio?(id, call.currentTurnID, audio)
            if call.ready { call.process?.send(["op": "mic", "pcm": audio.base64EncodedString()]) }
            else {
                call.audio.append(audio)
                if call.audio.count > 144000 { call.audio = Data(call.audio.suffix(144000)) }
            }
        case "voice.hangup":
            let keep = body.mobileBool("keep_background_turn") == true
            state(call, "ended")
            onHangup?(id, keep)
            if keep && call.submitted { detach(call) } else { end(call) }
        default: throw MobileError.unsupported
        }
        return ["voice_session_id": id, "turn_id": call.currentTurnID, "ok": true]
    }

    private static func convert(_ data: Data, from: Int, to: Int) -> Data {
        guard from != to else { return data }
        let count = data.count / 2
        var result = Data(capacity: count * to / from * 2)
        data.withUnsafeBytes { bytes in
            func sample(_ i: Int) -> Int {
                Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: 2 * min(i, count - 1), as: Int16.self)))
            }
            for i in 0..<(count * to / from) {
                let j = i * from / to, frac = i * from % to
                let value = (sample(j) * (to - frac) + sample(j + 1) * frac) / to
                withUnsafeBytes(of: Int16(value).littleEndian) { result.append(contentsOf: $0) }
            }
        }
        return result
    }

    func consume(_ packet: MobileJSON, id: String, turn: Int) {
        guard let call = calls[id], call.currentTurnID == turn else { return }
        switch packet.mobileString("type") {
        case "ready":
            call.ready = true
            if !call.audio.isEmpty {
                for start in stride(from: 0, to: call.audio.count, by: 12000) {
                    let chunk = call.audio[start..<min(start + 12000, call.audio.count)]
                    call.process?.send(["op": "mic", "pcm": chunk.base64EncodedString()])
                }
                call.audio.removeAll()
            }
            state(call, "listening")
        case "pcm":
            guard !call.detached, let text = packet.mobileString("pcm"), let pcm = Data(base64Encoded: text),
                  !pcm.isEmpty, pcm.count % 2 == 0 else { return }
            if call.phase != "speaking" { state(call, "speaking") }
            let audio = Self.convert(pcm, from: 24000, to: call.rate)
            for start in stride(from: 0, to: audio.count, by: 12000) {
                let chunk = audio[start..<min(start + 12000, audio.count)]
                call.down += 1
                let energy = chunk.withUnsafeBytes { raw in
                    raw.bindMemory(to: Int16.self).reduce(0.0) { $0 + Double($1) * Double($1) }
                }
                deliver("voice.audio_down", id: call.id, turn: turn, body: ["seq": call.down,
                    "ts_ms": Int64(Date().timeIntervalSince1970 * 1000), "pcm_b64": chunk.base64EncodedString(),
                    "rms": sqrt(energy / Double(chunk.count / 2)) / 32768, "sample_rate": call.rate, "codec": "pcm16"])
            }
        case "partial", "final":
            guard !call.detached, let value = packet.mobileString("text"), !value.isEmpty else { return }
            let final = packet.mobileString("type") == "final"
            transcript(call, role: "user", text: value, final: final)
            if final { runLocal(call, question: value) }
        case "rpc":
            guard let method = packet.mobileString("method"), let params = packet["params"] as? MobileJSON else { return }
            if method.hasPrefix("thread/realtime/transcript/"), let role = params.mobileString("role"),
               role == "assistant" || (role == "user" && !call.detached) {
                let final = method.hasSuffix("/done")
                let text = final ? params.mobileString("text") ?? call.transcript[role] ?? "" :
                    (call.transcript[role] ?? "") + (params.mobileString("delta") ?? "")
                transcript(call, role: role, text: text, final: final)
            } else if method == "turn/started" { call.submitted = true; state(call, "thinking") }
            else if method == "item/completed", let item = params["item"] as? MobileJSON,
                    item.mobileString("type") == "agentMessage", let answer = item.mobileString("text"), call.detached {
                transcript(call, role: "assistant", text: answer, final: true)
            }
        case "delegation": call.submitted = true; state(call, "thinking")
        case "finished": state(call, "listening")
        case "error", "closed": state(call, "ended"); end(call)
        default: break
        }
    }
    private func transcript(_ call: Call, role: String, text: String, final: Bool) {
        guard !text.isEmpty else { return }
        if role == "user", call.transcript[role] == nil { call.utterance = UUID().uuidString }
        call.transcript[role] = final ? nil : text
        deliver("voice.transcript", id: call.id, turn: call.currentTurnID, body: [
            "role": role, "text": text, "is_final": final, "dedup_id": call.utterance + "/" + role])
        guard final else { return }
        call.submitted = role == "user"
        if let app, !app.storageProblem {
            let entry = Entry(user: role == "user", text: text, scope: "selected", provider: "codex", voice: true)
            if let i = app.desk.chats.firstIndex(where: { $0.id == call.chat }) { app.desk.chats[i].entries.append(entry) }
            else { app.desk.chats.insert(ChatLog(id: call.chat, entries: [entry]), at: 0) }
        }
        if call.detached, role == "assistant" {
            backgroundDone?(call.deviceID, call.chat)
            end(call)
        }
    }
    private func runLocal(_ call: Call, question: String) {
        guard let app else { return }
        state(call, "thinking")
        let token = call.currentTurnID
        call.task?.cancel()
        call.task = Task { [weak self, weak call] in
            guard let self, let call else { return }
            do {
                var client = HomeChat(access: .selected, sources: [], directory: app.projectRoot)
                client.provider = app.chatInput.agent
                let original = app.chatInput.options
                client.settings = client.provider == .codex
                    ? HomeVoiceController.localOptions(original, model: app.chatInput.currentModel) : original
                client.languageEnglish = app.english
                let history = app.desk.chats.first { $0.id == call.chat }?.entries ?? []
                let prompt = try client.prompt(question: question, history: Array(history.dropLast()), attachments: [], english: app.english)
                let input = HomeVoiceController.localUtterance(prompt, english: client.languageEnglish)
                let answer = try await client.run(HomeVoiceController.voicePolicy(.selected) + "\n" + input) { _ in }
                guard !Task.isCancelled, self.calls[call.id] === call, token == call.currentTurnID else { return }
                self.transcript(call, role: "assistant", text: answer.text, final: true)
                if !call.detached {
                    call.process?.send(["op": "speak", "id": String(token), "text": answer.text])
                    call.process?.send(["op": "finish", "id": String(token)])
                }
            } catch {
                if !Task.isCancelled { self.state(call, "ended"); self.end(call) }
            }
        }
    }
    private func detach(_ call: Call) {
        call.detached = true
        call.audio.removeAll()
        if call.engine == "codex" { call.process?.send(["op": "detach"]) }
        else { call.process?.stop(); call.process = nil }
        call.timeout = Task { [weak self, weak call] in
            try? await Task.sleep(for: .seconds(900))
            if !Task.isCancelled, let call { self?.end(call) }
        }
    }
    private func end(_ call: Call) {
        calls.removeValue(forKey: call.id)
        call.task?.cancel()
        call.timeout?.cancel()
        call.process?.stop()
        call.process = nil
    }
    func disconnect(_ sid: String) {
        for call in calls.values.filter({ $0.sid == sid && !$0.detached }) {
            if call.submitted { detach(call) } else { end(call) }
        }
    }
    func stop() { for call in Array(calls.values) { end(call) }; app = nil }
}


enum MobileRelayDeployment {
    /// Only the installer's validated readiness line can become a saved URL.
    /// Do not display, retain in logs or pass through SSH diagnostics.
    static func readyURL(_ data: Data, host: String) throws -> String {
        let expected = "https://" + host.lowercased()
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).reversed() {
            guard line.hasPrefix("Jarvis Relay ready ("), let url = line.split(separator: " ").last,
                  url.lowercased() == expected, MobileCrypto.endpoint(expected) != nil else { continue }
            return expected
        }
        throw MobileError.unavailable
    }

    static func run(host: RemoteServerProfile, domain: String, token: String, certificate: MobileAPNsConfig? = nil) async throws -> String {
        let domain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard host.valid, host.sshEnabled, ![.refused, .retired].contains(host.contact),
              domain.utf8.count <= 253, domain.contains("."),
              domain.range(of: #"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$"#, options: .regularExpression) != nil,
              !domain.contains(".."), token.range(of: #"^[A-Za-z0-9._~+/=-]{0,2048}\z"#, options: .regularExpression) != nil
        else { throw MobileError.malformed }
        let profile = host
        return try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var candidates = ["relay/server", "JarvisRelay/server", "JarvisRelay", "server"].compactMap {
                Bundle.main.resourceURL?.appendingPathComponent($0)
            }
            if Bundle.main.bundleURL.pathExtension != "app" {
                let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
                candidates.append(cwd.appendingPathComponent("relay/server"))
                candidates.append(cwd.deletingLastPathComponent().appendingPathComponent("relay/server"))
                #if DEBUG
                let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().appendingPathComponent("relay/server")
                candidates.append(source)
                #endif
            }
            guard let resources = candidates.first(where: { fm.isReadableFile(atPath: $0.appendingPathComponent("deploy-ssh.sh").path) })
            else { throw MobileError.unavailable }
            let staging = fm.temporaryDirectory.appendingPathComponent("JarvisRelay-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: staging) }
            let allowed: Set<String> = ["deploy-ssh.sh", "install-linux.sh", "Dockerfile", "docker-compose.yml", "Caddyfile",
                                        ".dockerignore", "jarvis-relay.service", "jarvis-relay-https.service"]
            for path in try fm.contentsOfDirectory(atPath: resources.path) where allowed.contains(path) || path.hasSuffix(".mjs") {
                let file = resources.appendingPathComponent(path)
                guard try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                      try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw MobileError.storage }
                try fm.copyItem(at: file, to: staging.appendingPathComponent(path))
            }
            // The script resolves ssh through PATH. Supply only fixed flags and
            // quoted environment values, so custom identity and bastion settings survive.
            let wrapper = #"""
            #!/bin/bash
            set -eu
            opts=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o PermitLocalCommand=no -o ClearAllForwardings=yes -o "HostName=$MOBILE_SSH_HOST")
            if [[ -n "$MOBILE_SSH_KNOWN" ]]; then opts+=(-o "UserKnownHostsFile=\"$MOBILE_SSH_KNOWN\""); fi
            if [[ -n "$MOBILE_SSH_IDENTITY" ]]; then opts+=(-i "$MOBILE_SSH_IDENTITY"); fi
            if [[ -n "$MOBILE_SSH_JUMP" ]]; then opts+=(-J "$MOBILE_SSH_JUMP"); fi
            exec /usr/bin/ssh "${opts[@]}" "$@"
            """#
            let shim = staging.appendingPathComponent("ssh")
            guard fm.createFile(atPath: shim.path, contents: Data(wrapper.utf8), attributes: [.posixPermissions: 0o700])
            else { throw MobileError.storage }
            var args = ["./deploy-ssh.sh", (profile.username.isEmpty ? "" : profile.username + "@") + profile.destination, domain]
            if let key = certificate {
                guard key.complete, [key.teamID, key.keyID, key.bundleID].allSatisfy({
                    $0.range(of: #"^[A-Za-z0-9.-]{1,255}\z"#, options: .regularExpression) != nil
                }) else { throw MobileError.malformed }
                let file = URL(fileURLWithPath: key.keyPath)
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= 16384 else { throw MobileError.storage }
                let data = try Data(contentsOf: file)
                _ = try P256.Signing.PrivateKey(pemRepresentation: String(decoding: data, as: UTF8.self))
                let dir = staging.appendingPathComponent("secrets")
                try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let config = "APNS_MODE=apns\nAPNS_KEY_ID=\(key.keyID)\nAPNS_TEAM_ID=\(key.teamID)\nAPNS_BUNDLE_ID=\(key.bundleID)\n"
                guard fm.createFile(atPath: dir.appendingPathComponent("AuthKey.p8").path, contents: data,
                                    attributes: [.posixPermissions: 0o600]),
                      fm.createFile(atPath: staging.appendingPathComponent(".env").path, contents: Data(config.utf8),
                                    attributes: [.posixPermissions: 0o600]) else { throw MobileError.storage }
                args.append("--with-key")
            }
            var environment = ProcessInfo.processInfo.environment.filter { ["HOME", "SSH_AUTH_SOCK", "USER", "TMPDIR", "LANG"].contains($0.key) }
            let known = RemoteHostStore.root.appendingPathComponent("sockets/" + profile.id + ".known_hosts")
            environment["MOBILE_SSH_KNOWN"] = profile.hostKeyFingerprint != nil && fm.isReadableFile(atPath: known.path) ? known.path : ""
            environment["MOBILE_SSH_HOST"] = profile.hostname
            environment["MOBILE_SSH_IDENTITY"] = (profile.identityFile as NSString).expandingTildeInPath
            environment["MOBILE_SSH_JUMP"] = profile.proxyJump
            environment["PATH"] = staging.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            environment["SSH_PORT"] = String(profile.port)
            environment["RELAY_ACCESS_TOKEN"] = token
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.environment = environment
            process.currentDirectoryURL = staging
            process.arguments = args
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 480) {
                if process.isRunning { process.terminate() }
            }
            var tail = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
                if tail.count > 8192 { tail = Data(tail.suffix(8192)) }
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw MobileError.unavailable }
            return try readyURL(tail, host: domain)
        }.value
    }
}
