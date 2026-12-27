import CryptoKit
import Foundation
import Network

/// The only host metadata needed for reauthentication. Persist it alongside the
/// corresponding Keychain identity, never the QR, PSK or ephemeral keys.
public struct MobileHost: Codable, Sendable, Equatable {
    public let relay: URL?
    public let lan: URL?
    public let ik: Data
    public let pk: Data
    public let name: String

    public init(_ uri: PairingURI) {
        relay = uri.relay
        lan = uri.lan
        ik = uri.ik
        pk = uri.pk
        name = uri.name
    }

    public init(relay: URL?, lan: URL?, ik: Data, pk: Data, name: String = "Mac") {
        self.relay = relay
        self.lan = lan
        self.ik = ik
        self.pk = pk
        self.name = name
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

public actor RelayTransportClient: MobileTransportProtocol {
    public let host: MobileHost
    public let deviceID: String
    public let deviceName: String
    private let identity: MobileIdentity
    private let relayToken: String?
    private let session: URLSession
    private var invitation: PairingURI?
    private var pairWasSent = false
    private let autoReconnect: Bool
    private let requestTimeout: Duration
    private var monitor: NWPathMonitor?
    private var path: NWInterface.InterfaceType?
    private var socket: URLSessionWebSocketTask?
    private var cipher: E2EESessionCipher?
    private var generation = UUID()
    private var retry = ReconnectLadder()
    private var reconnectTask: Task<Void, Never>?
    private var connecting: Task<Void, Error>?
    private var listener: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var pending: [String: Pending] = [:]
    private var missedHostProbes = 0
    private var hub = EventHub<MobileEnvelope>()
    private var states = EventHub<MobileConnectionState>()
    public private(set) var state: MobileConnectionState = .disconnected
    public var sessionID: String? { cipher?.sessionID }
    public var isPaired: Bool { invitation == nil && state != .revoked }

    private struct Pending {
        let hostProbe: Bool
        var token: UUID
        var op: String
        var reply: CheckedContinuation<MobileEnvelope, Error>
        var timeout: Task<Void, Never>
    }

    public init(
        pairing: PairingURI, identity: MobileIdentity, deviceID: String, deviceName: String = "iPhone",
        relayToken: String? = nil, autoReconnect: Bool = true, requestTimeout: Duration = .seconds(50)
    ) {
        self.init(
            host: .init(pairing), invitation: pairing, identity: identity, deviceID: deviceID, deviceName: deviceName,
            relayToken: relayToken, autoReconnect: autoReconnect, requestTimeout: requestTimeout)
    }

    public init(
        host: MobileHost, identity: MobileIdentity, deviceID: String, deviceName: String = "iPhone",
        relayToken: String? = nil, autoReconnect: Bool = true, requestTimeout: Duration = .seconds(50)
    ) {
        self.init(
            host: host, invitation: nil, identity: identity, deviceID: deviceID, deviceName: deviceName,
            relayToken: relayToken, autoReconnect: autoReconnect, requestTimeout: requestTimeout)
    }

    private init(
        host: MobileHost, invitation: PairingURI?, identity: MobileIdentity, deviceID: String,
        deviceName: String, relayToken: String?, autoReconnect: Bool, requestTimeout: Duration
    ) {
        self.host = host
        self.invitation = invitation
        self.identity = identity
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.relayToken = relayToken
        self.autoReconnect = autoReconnect
        self.requestTimeout = requestTimeout
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        listener?.cancel()
        heartbeat?.cancel()
        reconnectTask?.cancel()
        connecting?.cancel()
        monitor?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        for call in pending.values {
            call.timeout.cancel()
            call.reply.resume(throwing: MobileTransportError.closed)
        }
        hub.finish()
        states.finish()
    }

    public func pushKey() throws -> SymmetricKey {
        guard isPaired else { throw MobileProtocolError.untrustedPeer }
        return try MobileCrypto.pushKey(
            staticKey: identity.agreement, peerPK: host.pk, macIK: host.ik, clientIK: identity.ik)
    }

    /// Invoke only after a successful local biometric evaluation.
    public func unlockPrivate(attestedAt date: Date) async throws -> MobileEnvelope {
        guard let sessionID else { throw MobileTransportError.offline }
        let ts = Int(date.timeIntervalSince1970 * 1000)
        guard ts > 0 else { throw MobileProtocolError.invalidProof }
        let data = Data(utf8: "jarvis-private-v1:" + sessionID + ":") + Data(bigEndian: UInt64(ts))
        let signature = try identity.signing.signature(for: data)
        return try await request(
            op: "memory.unlock_private",
            body: [
                "biometric_attestation_ts": .int(ts), "challenge_sig": .string(Base64URL.encode(signature)),
            ])
    }

    public func events() -> AsyncStream<MobileEnvelope> {
        hub.subscribe { [weak self] id in await self?.unsubscribe(id) }
    }
    public func connectionStates() -> AsyncStream<MobileConnectionState> {
        states.subscribe(initial: state) { [weak self] id in await self?.unsubscribe(id) }
    }
    private func unsubscribe(_ id: UUID) {
        hub.subscribers[id] = nil
        states.subscribers[id] = nil
    }
    private func transition(_ value: MobileConnectionState) {
        guard state != value else { return }
        state = value
        states.yield(value)
    }

    public static func relayURL(base: URL, routingID: String) throws -> URL {
        try PairingURI.validateEndpoint(base, lan: false)
        guard PairingURI.isValidRoutingID(routingID) else { throw MobileProtocolError.invalidRoutingID }
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw MobileProtocolError.invalidEndpoint
        }
        parts.scheme = "wss"
        let prefix = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.path = (prefix.isEmpty ? "" : "/" + prefix) + "/v1/ws"
        parts.queryItems = [.init(name: "role", value: "client"), .init(name: "rid", value: routingID)]
        guard let url = parts.url else { throw MobileProtocolError.invalidEndpoint }
        return url
    }

    public func connect() async throws {
        guard state != .revoked else { throw MobileProtocolError.revoked }
        if cipher != nil { return }
        if let connecting { return try await connecting.value }
        guard host.relay != nil || host.lan != nil, host.ik.count == 32, host.pk.count == 32,
            UUID(uuidString: deviceID) != nil
        else { throw MobileProtocolError.invalidEndpoint }
        if let lan = host.lan { try PairingURI.validateEndpoint(lan, lan: true) }
        if let relay = host.relay { try PairingURI.validateEndpoint(relay, lan: false) }
        if let invitation, Double(invitation.exp) <= Date().timeIntervalSince1970 {
            transition(.disconnected)
            throw MobileProtocolError.expired
        }
        if autoReconnect && monitor == nil { observeNetwork() }
        reconnectTask?.cancel()
        reconnectTask = nil
        if state != .reconnecting { transition(.connecting) }
        let epoch = UUID()
        generation = epoch
        let task = Task { try await open(epoch: epoch) }
        connecting = task
        do {
            try await task.value
            guard generation == epoch else { throw MobileTransportError.closed }
            connecting = nil
        } catch {
            if generation == epoch {
                connecting = nil
                if error as? MobileProtocolError == .expired { transition(.disconnected) } else { retryLater() }
            }
            throw error
        }
    }

    private func open(epoch: UUID) async throws {
        var failure: Error = MobileTransportError.offline
        // Try a single pinned path at a time. Racing two initial handshakes
        // can consume the same one-use invitation twice.
        for lan in [false, true] {
            guard let base = lan ? host.lan : host.relay else { continue }
            // A transport may fail after Mac consumed the one-time code but
            // before server_hello reached the phone. Probe the pinned registry
            // with a fresh signature first on the next connection.
            let attempts: [PairingURI?] = pairWasSent && invitation != nil ? [nil, invitation] : [invitation]
            for pairing in attempts {
                try Task.checkCancellation()
                guard generation == epoch else { throw MobileTransportError.closed }
                let rid = pairing?.rid ?? MobileCrypto.hostRoutingID(macIK: host.ik)
                let url = try lan ? base : Self.relayURL(base: base, routingID: rid)
                var req = URLRequest(url: url)
                if !lan, let relayToken, !relayToken.isEmpty {
                    req.setValue("Bearer " + relayToken, forHTTPHeaderField: "Authorization")
                }
                let ws = session.webSocketTask(with: req)
                socket = ws
                ws.maximumMessageSize = 512 * 1024
                ws.resume()
                do {
                    let channel = try await handshake(
                        ws, invitation: pairing, timeout: !lan && host.lan != nil ? .seconds(8) : .seconds(15))
                    guard generation == epoch, socket === ws else { throw MobileTransportError.closed }
                    cipher = channel
                    missedHostProbes = 0
                    invitation = nil
                    retry.connected(at: ProcessInfo.processInfo.systemUptime)
                    transition(lan ? .connectedLAN : .connectedRelay)
                    listen(ws, epoch: epoch)
                    return
                } catch {
                    ws.cancel(with: .goingAway, reason: nil)
                    if socket === ws { socket = nil }
                    failure = error
                }
            }
        }
        throw failure
    }

    private func handshake(_ ws: URLSessionWebSocketTask, invitation: PairingURI?, timeout: Duration) async throws
        -> E2EESessionCipher
    {
        let watchdog = Task {
            try await Task.sleep(for: timeout)
            ws.cancel(with: .goingAway, reason: nil)
        }
        defer { watchdog.cancel() }
        let ephemeral = MobileCrypto.EphemeralKey()
        var psk: SymmetricKey?
        if let invitation {
            guard Double(invitation.exp) > Date().timeIntervalSince1970 else { throw MobileProtocolError.expired }
            psk = try MobileCrypto.pairPSK(pairSecret: invitation.code, macIK: host.ik, macPK: host.pk)
        }
        let hello = try MobileCrypto.makeClientHello(
            identity: identity, ephemeral: ephemeral, deviceID: deviceID,
            deviceName: deviceName, macIK: host.ik, pairPSK: psk)
        try await Self.write(hello, to: ws)
        if invitation != nil && socket === ws { pairWasSent = true }
        let server = try await Self.read(ServerHello.self, from: ws)
        try MobileCrypto.verifyServerHello(server, client: hello, macIK: host.ik, macPK: host.pk)
        let keys = try MobileCrypto.sessionKeys(
            identity: identity, ephemeral: ephemeral, client: hello,
            server: server, role: .client)
        return E2EESessionCipher(keys: keys, role: .client)
    }

    private struct Status: Decodable {
        var t: String?
        var host_online: Bool?
    }
    private struct Wrapped<T: Decodable>: Decodable { var frame: T }

    // The relay accepts raw frames and supplies its own authenticated cid.
    private static func write<T: Encodable>(_ value: T, to ws: URLSessionWebSocketTask) async throws {
        let bytes = try MobileJSON.encoder().encode(value)
        guard bytes.count <= 512 * 1024 else { throw MobileProtocolError.payloadTooLarge }
        try await ws.send(.string(String(decoding: bytes, as: UTF8.self)))
    }

    private static func read<T: Decodable>(_ type: T.Type, from ws: URLSessionWebSocketTask) async throws -> T {
        let decoder = MobileJSON.decoder()
        while true {
            let data: Data
            switch try await ws.receive() {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: throw MobileProtocolError.invalidFrame
            }
            let status = try decoder.decode(Status.self, from: data)
            if status.t == "relay_status" {
                guard status.host_online != false else { throw MobileTransportError.hostOffline }
                continue
            }
            if status.t == nil { return try decoder.decode(Wrapped<T>.self, from: data).frame }
            return try decoder.decode(type, from: data)
        }
    }

    private func listen(_ ws: URLSessionWebSocketTask, epoch: UUID) {
        listener = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let frame = try await Self.read(EncryptedFrame.self, from: ws)
                    try await self?.receive(frame, epoch: epoch)
                }
            } catch { await self?.lost(epoch) }
        }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                ws.sendPing { [weak self] error in
                    if error != nil { Task { await self?.lost(epoch) } }
                }
            }
        }
    }

    private func receive(_ frame: EncryptedFrame, epoch: UUID) async throws {
        guard generation == epoch, let cipher else { return }
        let message: MobileEnvelope
        do {
            message = try MobileJSON.decoder().decode(MobileEnvelope.self, from: cipher.decrypt(frame))
        } catch MobileProtocolError.replay { return }
        missedHostProbes = 0
        if message.op == "device.revoke_notice" {
            hub.yield(message)
            close(revoked: true)
        } else if message.kind == .res || message.kind == .pong {
            guard let call = pending.removeValue(forKey: message.id) else { return }
            call.timeout.cancel()
            if message.op != call.op {
                call.reply.resume(throwing: MobileTransportError.malformedResponse)
            } else if message.body["ok"]?.bool == false || message.body["error"]?.string != nil {
                call.reply.resume(throwing: MobileTransportError.rpc(message.body["error"]?.string ?? "failed"))
            } else {
                call.reply.resume(returning: message)
            }
        } else if message.kind == .ping {
            try await send(message.response(body: message.body))
        } else {
            hub.yield(message)
        }
    }

    public func send(_ envelope: MobileEnvelope) async throws {
        guard let socket, let cipher else { throw MobileTransportError.offline }
        let epoch = generation
        let frame = try cipher.encrypt(MobileJSON.encoder().encode(envelope))
        do { try await Self.write(frame, to: socket) } catch MobileProtocolError.payloadTooLarge {
            throw MobileProtocolError.payloadTooLarge
        } catch {
            lost(epoch)
            throw error
        }
    }

    public func request(_ envelope: MobileEnvelope) async throws -> MobileEnvelope {
        guard cipher != nil else { throw MobileTransportError.offline }
        let id = envelope.id
        guard pending[id] == nil else { throw MobileTransportError.duplicateRequest }
        let token = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { reply in
                let timeout = Task { [weak self, requestTimeout] in
                    do { try await Task.sleep(for: requestTimeout) } catch { return }
                    await self?.fail(id, token, MobileTransportError.timeout)
                }
                pending[id] = Pending(hostProbe: envelope.kind == .ping, token: token, op: envelope.op, reply: reply, timeout: timeout)
                Task {
                    guard pending[id]?.token == token else { return }
                    do { try await send(envelope) } catch { fail(id, token, error) }
                }
            }
        } onCancel: {
            Task { await self.fail(id, token, CancellationError()) }
        }
    }

    private func fail(_ id: String, _ token: UUID, _ error: Error) {
        guard pending[id]?.token == token, let call = pending.removeValue(forKey: id) else { return }
        call.timeout.cancel()
        call.reply.resume(throwing: error)
        // Transport pongs only prove the relay is reachable. Two missed
        // encrypted probes without intervening host traffic mean we need
        // a fresh channel. Do not replay timed-out business requests here.
        if call.hostProbe, case MobileTransportError.timeout = error, cipher != nil {
            missedHostProbes += 1
            if missedHostProbes >= 2 { lost(generation) }
        }
    }

    public func disconnect() { close(revoked: state == .revoked) }
    private func close(revoked: Bool) {
        reconnectTask?.cancel()
        reconnectTask = nil
        monitor?.cancel()
        monitor = nil
        path = nil
        teardown(revoked ? MobileProtocolError.revoked : MobileTransportError.closed)
        transition(revoked ? .revoked : .disconnected)
        if revoked {
            hub.finish()
            states.finish()
        }
    }

    private func teardown(_ error: Error) {
        generation = UUID()
        listener?.cancel()
        listener = nil
        heartbeat?.cancel()
        heartbeat = nil
        connecting?.cancel()
        connecting = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        cipher = nil
        for call in pending.values {
            call.timeout.cancel()
            call.reply.resume(throwing: error)
        }
        pending.removeAll()
    }

    private func lost(_ epoch: UUID) {
        guard epoch == generation else { return }
        let failover = state == .connectedLAN && host.relay != nil
        teardown(MobileTransportError.offline)
        retryLater(immediate: failover)
    }

    private func retryLater(immediate: Bool = false) {
        guard autoReconnect else {
            transition(.disconnected)
            return
        }
        transition(.reconnecting)
        reconnectTask?.cancel()
        let delay = immediate ? 0 : retry.nextDelay(now: ProcessInfo.processInfo.systemUptime)
        let epoch = generation
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.retryIfCurrent(epoch)
        }
    }

    private func retryIfCurrent(_ epoch: UUID) async {
        guard epoch == generation, state == .reconnecting else { return }
        try? await connect()
    }

    private func observeNetwork() {
        let observer = NWPathMonitor()
        monitor = observer
        observer.pathUpdateHandler = { [weak self] path in
            let interface = path.availableInterfaces.first { path.usesInterfaceType($0.type) }?.type
            if path.status == .satisfied { Task { await self?.networkRestored(interface) } }
        }
        observer.start(queue: DispatchQueue(label: "local.jarvis.mobile.path"))
    }
    private func networkRestored(_ interface: NWInterface.InterfaceType?) {
        let previous = path
        path = interface
        guard monitor != nil, previous != nil, previous != interface, connecting == nil else { return }
        teardown(MobileTransportError.offline)
        retryLater(immediate: true)
    }
}
