import Foundation

public enum MobileTransportError: Error, Equatable, Sendable {
    case offline, timeout, hostOffline, duplicateRequest, malformedResponse
    case rpc(String)
    case closed
}

public protocol MobileTransportProtocol: Sendable {
    func connect() async throws
    func disconnect() async
    func request(_ envelope: MobileEnvelope) async throws -> MobileEnvelope
    func send(_ envelope: MobileEnvelope) async throws
    func events() async -> AsyncStream<MobileEnvelope>
}

extension MobileTransportProtocol {
    public func request(op: String, body: MobileBody = [:], opId: String? = nil, baseRev: Int? = nil) async throws
        -> MobileEnvelope
    {
        try await request(.init(op: op, opId: opId, baseRev: baseRev, body: body))
    }
}

public enum MobileConnectionState: Equatable, Sendable {
    case disconnected, connecting, connectedLAN, connectedRelay, reconnecting, revoked
}

public struct ReconnectLadder: Sendable {
    public static let intervals: [TimeInterval] = [1, 2, 5, 5, 10, 10, 10, 30, 30]
    public private(set) var attempt = 0
    private var connectedAt: TimeInterval?

    public init() {}
    public mutating func connected(at now: TimeInterval) { connectedAt = now }
    public mutating func reset() {
        attempt = 0
        connectedAt = nil
    }

    public mutating func nextDelay(now: TimeInterval, jitter: Double = .random(in: 0...1)) -> TimeInterval {
        if let connectedAt, now - connectedAt >= 60 { attempt = 0 }
        connectedAt = nil
        let interval = Self.intervals[attempt]
        attempt = min(attempt + 1, Self.intervals.count - 1)
        return interval * (1 + 0.2 * min(1, max(0, jitter)))
    }
}

/// Call on path changes and from a UI timer, using monotonic seconds.
public struct CalmStatusReveal: Sendable {
    public private(set) var isVisible = false
    private var unhealthySince: TimeInterval?
    private var visibleSince: TimeInterval?
    private var healthySince: TimeInterval?
    public init() {}

    @discardableResult
    public mutating func update(healthy: Bool, now: TimeInterval) -> Bool {
        if healthy {
            unhealthySince = nil
            healthySince = healthySince ?? now
            if let visibleSince, let healthySince, now - visibleSince >= 2, now - healthySince >= 1 {
                self.visibleSince = nil
                isVisible = false
            }
        } else {
            healthySince = nil
            unhealthySince = unhealthySince ?? now
            if let unhealthySince, !isVisible, now - unhealthySince >= 2 {
                visibleSince = now
                isVisible = true
            }
        }
        return isVisible
    }
}

struct EventHub<Element: Sendable> {
    var subscribers = [UUID: AsyncStream<Element>.Continuation]()
    mutating func subscribe(initial: Element? = nil, onClose: @escaping @Sendable (UUID) async -> Void) -> AsyncStream<
        Element
    > {
        let (stream, continuation) = AsyncStream<Element>.makeStream(bufferingPolicy: .bufferingNewest(512))
        let id = UUID()
        subscribers[id] = continuation
        if let initial { continuation.yield(initial) }
        continuation.onTermination = { _ in Task { await onClose(id) } }
        return stream
    }
    func yield(_ event: Element) { for c in subscribers.values { c.yield(event) } }
    mutating func finish() {
        for c in subscribers.values { c.finish() }
        subscribers.removeAll()
    }
}

/// A paired in-process endpoint. Every message traverses the real v1 encrypted
/// frame and envelope codecs, including injected downstream voice events.
public actor LoopbackTransport: MobileTransportProtocol {
    public typealias Handler = @Sendable (MobileEnvelope) throws -> MobileEnvelope
    private let handler: Handler
    private let client: E2EESessionCipher
    private let host: E2EESessionCipher
    private var hub = EventHub<MobileEnvelope>()
    private var receipts = [String: MobileEnvelope]()
    private var droppedReplies = 0
    public private(set) var isConnected = false
    public private(set) var isRevoked = false
    public private(set) var requests = [MobileEnvelope]()
    public private(set) var executions = [MobileEnvelope]()
    public private(set) var sentFrames = [EncryptedFrame]()

    public init(keys: SessionKeys, handler: @escaping Handler = { $0.response(body: $0.body) }) {
        client = .init(keys: keys, role: .client)
        host = .init(keys: keys, role: .server)
        self.handler = handler
    }

    public init(handler: @escaping Handler = { $0.response(body: $0.body) }) {
        let keys = SessionKeys(c2s: .init(size: .bits256), s2c: .init(size: .bits256), sessionID: UUID().uuidString)
        self.init(keys: keys, handler: handler)
    }

    public func connect() throws {
        guard !isRevoked else { throw MobileProtocolError.revoked }
        isConnected = true
    }
    public func disconnect() { isConnected = false }
    public func dropNextReplies(_ count: Int) { droppedReplies = max(0, count) }
    public func events() -> AsyncStream<MobileEnvelope> {
        hub.subscribe { [weak self] id in await self?.unsubscribe(id) }
    }
    private func unsubscribe(_ id: UUID) { hub.subscribers[id] = nil }

    private func transmit(_ value: MobileEnvelope, fromClient: Bool) throws -> MobileEnvelope {
        guard isConnected else { throw MobileTransportError.offline }
        let sender = fromClient ? client : host
        let receiver = fromClient ? host : client
        let frame = try sender.encrypt(MobileJSON.encoder().encode(value))
        sentFrames.append(frame)
        return try MobileJSON.decoder().decode(MobileEnvelope.self, from: receiver.decrypt(frame))
    }

    public func request(_ envelope: MobileEnvelope) throws -> MobileEnvelope {
        let input = try transmit(envelope, fromClient: true)
        requests.append(input)
        var response: MobileEnvelope
        if let opId = input.opId, var existing = receipts[opId] {
            guard existing.op == input.op else { throw MobileTransportError.rpc("invalid_op_id") }
            existing.body["deduped"] = true
            existing.id = input.id
            response = existing
        } else {
            response = try handler(input)
            executions.append(input)
            if let opId = input.opId, response.body["conflict"]?.bool != true,
                response.body["needs_confirm"]?.bool != true, response.body["ok"]?.bool != false
            {
                receipts[opId] = response
            }
        }
        let received = try transmit(response, fromClient: false)
        if droppedReplies > 0 {
            droppedReplies -= 1
            throw MobileTransportError.timeout
        }
        return received
    }

    public func send(_ envelope: MobileEnvelope) throws {
        requests.append(try transmit(envelope, fromClient: true))
    }

    public func emit(_ envelope: MobileEnvelope) throws {
        hub.yield(try transmit(envelope, fromClient: false))
        if envelope.op == "device.revoke_notice" {
            isRevoked = true
            disconnect()
            hub.finish()
        }
    }
}
