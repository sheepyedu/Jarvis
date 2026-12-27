import Combine
import CryptoKit
import Darwin
import Foundation
import Network

struct ConnectorFilterConfig: Codable, Equatable, Sendable {
    static let sources = [
        "gmail", "notion", "feishu", "wecom", "messages", "whatsapp", "browser", "github", "x", "codex",
        "codex-remote", "jarvis-pulse", "just-press-record", "imap", "eml", "calendar", "usage", "zoom",
        "tencent-meeting", "claude", "antigravity", "orca",
    ]
    var enabled = false
    var host = "127.0.0.1"
    var port = 47890
    var policyVersion = "p1"
    var enabledSources: [String] = []
    var timeoutSeconds = 60
    var failClosed = true
    var maxBatchRecords = 256
    var maxBatchBytes = 1_048_576

    enum CodingKeys: String, CodingKey {
        case enabled, host, port
        case policyVersion = "policy_version", enabledSources = "enabled_sources", timeoutSeconds = "timeout_seconds"
        case failClosed = "fail_closed", maxBatchRecords = "max_batch_records", maxBatchBytes = "max_batch_bytes"
    }

    func validated(ephemeral: Bool = false) throws -> Self {
        guard host == "127.0.0.1", failClosed, (1024...65535).contains(port) || (ephemeral && port == 0),
            (1...3600).contains(timeoutSeconds), (1...256).contains(maxBatchRecords),
            (1...1_048_576).contains(maxBatchBytes),
            policyVersion.range(of: #"^[a-zA-Z0-9._-]{1,64}\z"#, options: .regularExpression) != nil,
            enabledSources.allSatisfy({ Self.sources.contains($0) || $0.hasPrefix("local-") })
        else { throw FilterError.configuration }
        return self
    }

    static func load(root: URL) throws -> Self {
        let file = root.appendingPathComponent("filter/config-v1.json")
        guard let data = try FilterFiles.read(file) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data).validated()
    }
}

private enum FilterError: Error { case configuration, unavailable, invalidResponse }

/// Create the replacement with the final permissions before its atomic rename.
private enum FilterFiles {
    static func read(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd == -1 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw FilterError.configuration }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
            info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size <= 65536
        else { throw FilterError.configuration }
        return try handle.read(upToCount: 65537) ?? Data()
    }

    static func save(_ data: Data, to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw FilterError.configuration }
        defer { unlink(tmp.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard rename(tmp.path, url.path) == 0 else { throw FilterError.configuration }
    }

    static func token(_ file: URL, rotate: Bool = false) throws -> String {
        if !rotate, let data = try read(file) {
            let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard value.range(of: #"^[A-Za-z0-9._~-]{32,256}\z"#, options: .regularExpression) != nil
            else { throw FilterError.configuration }
            return value
        }
        let token = secret()
        try save(Data((token + "\n").utf8), to: file)
        return token
    }

    static func secret() -> String {
        var rng = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
    }
}

struct FilterSelfTestResult: Sendable {
    let success: Bool
    let latencyMS: Int
    let external: Bool
    let status: Int
}

struct FilterCounts: Sendable {
    var received = 0
    var kept = 0
    var dropped: Int { received - kept }
    var lastProcessedAt: Date?
}

/// Only counters and timestamps survive a completed batch. Minute buckets cover 24h.
private final class FilterMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var buckets: [Int: [String: FilterCounts]] = [:]
    private var last = FilterCounts()

    func record(source: String, count: Int, kept: Int) {
        lock.lock()
        defer { lock.unlock() }
        let now = Date(), minute = Int(now.timeIntervalSince1970 / 60)
        last = FilterCounts(received: count, kept: kept, lastProcessedAt: now)
        var value = buckets[minute]?[source] ?? FilterCounts()
        value.received += count
        value.kept += kept
        value.lastProcessedAt = now
        buckets[minute, default: [:]][source] = value
        if buckets.count > 1440 { prune(minute) }
    }

    private func prune(_ minute: Int) {
        buckets = buckets.filter { $0.key > minute - 1440 && $0.key <= minute }
        if let time = last.lastProcessedAt, time.timeIntervalSinceNow < -86400 { last = FilterCounts() }
    }

    func snapshot() -> (FilterCounts, [String: FilterCounts]) {
        lock.lock()
        defer { lock.unlock() }
        prune(Int(Date().timeIntervalSince1970 / 60))
        var result: [String: FilterCounts] = [:]
        for values in buckets.values {
            for (source, row) in values {
                var total = result[source] ?? FilterCounts()
                total.received += row.received
                total.kept += row.kept
                total.lastProcessedAt = max(total.lastProcessedAt ?? .distantPast, row.lastProcessedAt ?? .distantPast)
                result[source] = total
            }
        }
        return (last, result)
    }
}

private enum FilterJSONL {
    // JSONSerialization validates the grammar but silently merges duplicate members.
    // Decode key tokens before comparison, including Unicode escapes in nested objects.
    static func uniqueKeys(_ line: Data) -> Bool {
        let bytes = Array(line)
        var keys: [Set<String>] = []
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case 123: keys.append([])
            case 125:
                guard !keys.isEmpty else { return false }
                keys.removeLast()
            case 34:
                let start = index - 1
                while index < bytes.count && bytes[index] != 34 {
                    index += bytes[index] == 92 ? 2 : 1
                }
                guard index < bytes.count else { return false }
                index += 1
                let end = index
                while index < bytes.count && [9, 13, 32].contains(bytes[index]) { index += 1 }
                if index < bytes.count && bytes[index] == 58 {
                    guard !keys.isEmpty,
                        let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<end])),
                        keys[keys.count - 1].insert(key).inserted
                    else { return false }
                }
            default: break
            }
        }
        return keys.isEmpty
    }

    static func count(_ body: Data, limit: Int) -> Int? {
        guard body.last == 10, !body.contains(0), String(data: body, encoding: .utf8) != nil else { return nil }
        var ids = Set<String>()
        var count = 0
        for line in body.dropLast().split(separator: 10, maxSplits: limit, omittingEmptySubsequences: false) {
            count += 1
            guard count <= limit, let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                uniqueKeys(line)
            else { return nil }
            if let id = row["id"] as? String, !ids.insert(id).inserted { return nil }
        }
        return count > 0 ? count : nil
    }

    // Comparing source bytes including LF also rules out duplicate keys, broken UTF-8,
    // lossy number conversions and partial last lines in the returned subset.
    static func subset(_ body: Data, keep: String, count: Int) -> Data? {
        guard keep.utf8.count == count, keep.utf8.allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
        var result = Data()
        var start = body.startIndex
        for bit in keep.utf8 {
            guard let end = body[start...].firstIndex(of: 10) else { return nil }
            if bit == 49 { result.append(body[start...end]) }
            start = end + 1
        }
        return start == body.endIndex ? result : nil
    }
}

/// A serial queue owns all socket and lease state. A pending submission owns the
/// connector's open HTTP response until completion, disconnection or expiry.
final class ConnectorFilterServer: @unchecked Sendable {
    private typealias Headers = [String: String]
    private final class Peer {
        let id = UUID()
        let connection: NWConnection
        var buffer = Data()
        var request: Request?
        var routed = false
        var responding = false
        init(_ connection: NWConnection) { self.connection = connection }
    }
    private struct Request {
        let method, path: String
        let headers: Headers
        let length: Int
    }
    private struct Batch {
        let id, source, scope: String
        let count: Int
        let body: Data
        let submitter: Peer
        let expires: DispatchTime
        var lease: String?
    }
    private struct Receipt {
        let digest: SHA256.Digest
        let expires: DispatchTime
    }

    let config: ConnectorFilterConfig
    private let clientToken, internalToken: String
    private let queue = DispatchQueue(label: "local.jarvis.filter")
    private var listener: NWListener?
    private var opening: CheckedContinuation<Int, Error>?
    private var port = 0
    private var peers: [UUID: Peer] = [:]
    private var waiting: [Peer] = []
    private var pending: [Batch] = []
    private var receipts: [String: Receipt] = [:]
    private var lastSeen: Date?
    fileprivate var metrics = FilterMetrics()
    var clientLastSeen: Date? { queue.sync { lastSeen } }
    var listeningPort: Int? { queue.sync { port == 0 ? nil : port } }
    var stats: [String: FilterCounts] { metrics.snapshot().1 }

    init(config: ConnectorFilterConfig, clientToken: String, internalToken: String) {
        self.config = config
        self.clientToken = clientToken
        self.internalToken = internalToken
    }

    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    _ = try self.config.validated(ephemeral: true)
                    guard self.config.enabled, self.listener == nil, !self.clientToken.isEmpty,
                        !self.internalToken.isEmpty, self.clientToken != self.internalToken,
                        let endpointPort = NWEndpoint.Port(rawValue: UInt16(self.config.port))
                    else { throw FilterError.configuration }
                    let parameters = NWParameters.tcp
                    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
                    let listener = try NWListener(using: parameters)
                    self.opening = continuation
                    self.listener = listener
                    listener.stateUpdateHandler = { [weak self, weak listener] state in
                        guard let self, let listener, self.listener === listener else { return }
                        switch state {
                        case .ready:
                            guard let actual = listener.port else { self.shutdown(); return }
                            self.port = Int(actual.rawValue)
                            self.opening?.resume(returning: self.port)
                            self.opening = nil
                        case .failed, .cancelled, .waiting: self.shutdown()
                        default: break
                        }
                    }
                    listener.newConnectionHandler = { [weak self, weak listener] connection in
                        guard let self, self.listener === listener, self.port > 0, self.peers.count < 96,
                            case .hostPort(.ipv4(let address), _) = connection.endpoint, address == .loopback
                        else { connection.cancel(); return }
                        self.accept(connection)
                    }
                    listener.start(queue: self.queue)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stop() { queue.sync { shutdown() } }

    private func shutdown() {
        opening?.resume(throwing: FilterError.unavailable)
        opening = nil
        listener?.cancel()
        listener = nil
        port = 0
        lastSeen = nil
        waiting.removeAll()
        pending.removeAll()
        receipts.removeAll()
        for peer in peers.values { peer.connection.cancel() }
        peers.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        let peer = Peer(connection)
        peers[peer.id] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .failed, .cancelled: self.close(peer)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(peer)
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak peer] in
            if let peer, !peer.routed { self?.respond(peer, 408) }
        }
    }

    private func close(_ peer: Peer) {
        guard peers.removeValue(forKey: peer.id) != nil else { return }
        peer.connection.cancel()
        waiting.removeAll { $0 === peer }
        if let index = pending.firstIndex(where: { $0.submitter === peer }) {
            pending.remove(at: index)
            distribute()
        }
    }

    private func receive(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak peer] data, _, eof, error in
            guard let self, let peer, !peer.responding else { return }
            if let data { peer.buffer.append(data) }
            if peer.request == nil {
                if let separator = peer.buffer.range(of: Data("\r\n\r\n".utf8)) {
                    guard separator.lowerBound <= 16384 else { self.respond(peer, 431); return }
                    guard let request = self.parse(peer.buffer[..<separator.lowerBound], peer: peer) else { return }
                    peer.request = request
                    peer.buffer = Data(peer.buffer[separator.upperBound...])
                } else if peer.buffer.count > 16384 { self.respond(peer, 431); return }
            }
            if let request = peer.request, peer.buffer.count >= request.length {
                guard peer.buffer.count == request.length else { self.respond(peer, 400); return }
                let body = peer.buffer
                peer.buffer = Data()
                peer.routed = true
                peer.request = nil
                self.route(request, body: body, peer: peer)
                if !peer.responding {
                    peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak peer] _, _, _, _ in
                        if let peer, !peer.responding { self?.close(peer) }
                    }
                }
            } else if eof || error != nil { self.respond(peer, 400) }
            else { self.receive(peer) }
        }
    }

    private func parse(_ raw: Data, peer: Peer) -> Request? {
        func reject(_ code: Int) -> Request? { respond(peer, code); return nil }
        guard let string = String(data: raw, encoding: .ascii) else { return reject(400) }
        let lines = string.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "HTTP/1.1", parts[1].first == "/" else { return reject(400) }
        let path = String(parts[1])
        var headers: Headers = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                line.utf8.allSatisfy({ (32...126).contains($0) || $0 == 9 })
            else { return reject(400) }
            let name = line[..<colon].lowercased()
            guard name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
            else { return reject(400) }
            if name == "origin" || (name == "host" && headers[name] != nil) { return reject(403) }
            guard headers[name] == nil else { return reject(name == "authorization" ? 401 : 400) }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["host"] == "127.0.0.1:\(port)" || headers["host"] == "localhost:\(port)" else { return reject(403) }
        let secret = path == "/internal/filter/submit" ? internalToken : clientToken
        guard let auth = headers["authorization"], Self.matches(auth, "Bearer " + secret) else { return reject(401) }
        guard headers["transfer-encoding"] == nil, headers["content-encoding"] == nil else { return reject(400) }
        let size = headers["content-length"] ?? "0"
        guard size.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(size) else { return reject(400) }
        guard length <= config.maxBatchBytes else { return reject(413) }
        if let expect = headers["expect"] {
            guard expect.lowercased() == "100-continue" else { return reject(417) }
            peer.connection.send(content: Data("HTTP/1.1 100 Continue\r\nCache-Control: no-store\r\n\r\n".utf8),
                                 completion: .contentProcessed { _ in })
        }
        return Request(method: String(parts[0]), path: path, headers: headers, length: length)
    }

    private static func matches(_ actual: String, _ expected: String) -> Bool {
        let left = Array(actual.utf8), right = Array(expected.utf8)
        guard left.count == right.count, !left.isEmpty else { return false }
        return left.withUnsafeBytes { a in
            right.withUnsafeBytes { b in timingsafe_bcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 }
        }
    }

    private func respond(_ peer: Peer, _ status: Int, _ headers: Headers = [:], _ body: Data = Data()) {
        guard !peer.responding, peers[peer.id] != nil else { return }
        peer.responding = true
        let reason = [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 408: "Request Timeout", 409: "Conflict", 413: "Payload Too Large",
                      417: "Expectation Failed", 422: "Unprocessable Entity", 429: "Too Many Requests",
                      431: "Request Header Fields Too Large", 504: "Gateway Timeout"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nCache-Control: no-store\r\nConnection: close\r\n"
        if status != 204 { head += "Content-Length: \(body.count)\r\n" }
        if status == 401 { head += "WWW-Authenticate: Bearer\r\n" }
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        let data = Data((head + "\r\n").utf8) + body
        peer.connection.send(content: data, completion: .contentProcessed { [weak self, weak peer] _ in
            if let peer { self?.close(peer) }
        })
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak peer] in
            if let peer { self?.close(peer) }
        }
    }

    private static let ndjson = "application/x-ndjson; charset=utf-8"
    private static let next = "/v1/filter/batches/next"
    private static let submit = "/internal/filter/submit"
    private static let sample = Data(("""
        {"id":"test-1","rev":1,"text":"public"}
        {"id":"test-2","rev":1,"text":"private"}
        """ + "\n").utf8)

    private func route(_ request: Request, body: Data, peer: Peer) {
        let headers = request.headers
        if request.method == "POST", request.path == Self.submit {
            guard let source = headers["x-source"], let scope = headers["x-scope"],
                !scope.isEmpty, scope.utf8.count <= 512, scope.utf8.allSatisfy({ (32...126).contains($0) })
            else { respond(peer, 422); return }
            let synthetic = source == "self-test" && scope == "jarvis-self-test" && body == Self.sample
            guard synthetic || config.enabledSources.contains(source) else { respond(peer, 403); return }
            guard headers["x-policy"] == config.policyVersion else { respond(peer, 409); return }
            guard pending.count < 32 else { respond(peer, 429); return }
            guard let count = FilterJSONL.count(body, limit: config.maxBatchRecords),
                headers["x-count"] == nil || headers["x-count"] == String(count)
            else { respond(peer, 422); return }
            let id = UUID().uuidString.lowercased()
            let expires = DispatchTime.now() + .seconds(synthetic ? min(8, config.timeoutSeconds) : config.timeoutSeconds)
            pending.append(Batch(id: id, source: source, scope: scope, count: count, body: body,
                                 submitter: peer, expires: expires))
            queue.asyncAfter(deadline: expires) { [weak self] in self?.distribute() }
            distribute()
        } else if request.method == "GET", request.path == Self.next || request.path.hasPrefix(Self.next + "?wait_ms=") {
            let query = request.path == Self.next ? "0" : String(request.path.dropFirst(Self.next.count + 9))
            guard body.isEmpty, query.utf8.allSatisfy({ (48...57).contains($0) }), let wait = Int(query)
            else { respond(peer, 400); return }
            guard waiting.count < 32 else { respond(peer, 429); return }
            lastSeen = Date()
            waiting.append(peer)
            distribute()
            if !peer.responding {
                queue.asyncAfter(deadline: .now() + .milliseconds(min(wait, 30000))) { [weak self, weak peer] in
                    guard let self, let peer, let index = self.waiting.firstIndex(where: { $0 === peer }) else { return }
                    self.waiting.remove(at: index)
                    self.respond(peer, 204)
                }
            }
        } else if request.method == "POST", request.path.hasPrefix("/v1/filter/batches/"), request.path.hasSuffix("/result") {
            let parts = request.path.components(separatedBy: "/")
            guard parts.count == 6 else { respond(peer, 404); return }
            lastSeen = Date()
            complete(parts[4], headers: headers, body: body, peer: peer)
        } else { respond(peer, 404) }
    }

    private func distribute() {
        let now = DispatchTime.now()
        for index in pending.indices.reversed() where pending[index].expires <= now {
            respond(pending.remove(at: index).submitter, 504)
        }
        guard !waiting.isEmpty else { return }
        var busy = Set(pending.compactMap { $0.lease == nil ? nil : $0.scope })
        for index in pending.indices where pending[index].lease == nil {
            guard !waiting.isEmpty else { break }
            guard busy.insert(pending[index].scope).inserted else { continue }
            let lease = FilterFiles.secret()
            pending[index].lease = lease
            let batch = pending[index]
            respond(waiting.removeFirst(), 200, [
                "Content-Type": Self.ndjson, "X-Batch": batch.id, "X-Lease": lease, "X-Policy": config.policyVersion,
                "X-Count": String(batch.count), "X-Source": batch.source, "X-Scope": batch.scope,
            ], batch.body)
        }
    }

    private func complete(_ id: String, headers: Headers, body: Data, peer: Peer) {
        guard let lease = headers["x-lease"], headers["x-policy"] == config.policyVersion
        else { respond(peer, 409); return }
        let keep = headers["x-keep"] ?? ""
        let now = DispatchTime.now()
        let digest = SHA256.hash(data: Data("\(lease)\n\(config.policyVersion)\n\(keep)\n".utf8) + body)
        func accepted(_ replay: Bool) {
            respond(peer, 200, ["Content-Type": "application/json; charset=utf-8"],
                    Data("{\"ok\": true, \"replayed\": \(replay)}".utf8))
        }
        if let previous = receipts[id], previous.expires > now {
            if previous.digest == digest { accepted(true) } else { respond(peer, 409) }
            return
        }
        guard let index = pending.firstIndex(where: { $0.id == id }), let active = pending[index].lease,
            Self.matches(lease, active), pending[index].expires > now
        else { respond(peer, 409); return }
        let batch = pending[index]
        guard FilterJSONL.subset(batch.body, keep: keep, count: batch.count) == body
        else { respond(peer, 422); return }
        guard batch.expires > .now() else { respond(peer, 409); distribute(); return }
        pending.remove(at: index)
        if receipts.count >= 4096 {
            receipts = receipts.filter { $0.value.expires > now }
            if receipts.count >= 4096, let oldest = receipts.min(by: { $0.value.expires < $1.value.expires }) {
                receipts[oldest.key] = nil
            }
        }
        receipts[id] = Receipt(digest: digest, expires: now + 86400)
        if batch.source != "self-test" {
            metrics.record(source: batch.source, count: batch.count, kept: keep.utf8.filter { $0 == 49 }.count)
        }
        respond(batch.submitter, 200, [
            "Content-Type": Self.ndjson, "X-Batch": id, "X-Policy": config.policyVersion, "X-Keep": keep,
        ], body)
        accepted(false)
        distribute()
    }

    // An unpaired test uses its own ephemeral listener. It can never lease a real
    // pending batch, impersonate an active client, or change production counters.
    func runLoopbackSelfTest() async -> FilterSelfTestResult {
        let start = DispatchTime.now()
        let external = (clientLastSeen?.timeIntervalSinceNow ?? -.infinity) > -40
        var status = 0
        func result(_ ok: Bool) -> FilterSelfTestResult {
            FilterSelfTestResult(success: ok, latencyMS: Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000),
                                 external: external, status: status)
        }
        var test = config
        test.port = 0
        test.enabled = true
        test.enabledSources = []
        let server = external ? self : ConnectorFilterServer(
            config: test, clientToken: FilterFiles.secret(), internalToken: FilterFiles.secret())
        defer { if !external { server.stop() } }
        do {
            if !external { _ = try await server.start() }
            guard let port = server.listeningPort else { return result(false) }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.connectionProxyDictionary = [:]
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForRequest = 12
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            @Sendable func http(_ path: String, _ fields: Headers = [:], _ body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
                var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)" + path)!)
                request.httpMethod = body == nil ? "GET" : "POST"
                request.httpBody = body
                let token = path == Self.submit ? server.internalToken : server.clientToken
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                request.setValue(Self.ndjson, forHTTPHeaderField: "Content-Type")
                for (name, value) in fields { request.setValue(value, forHTTPHeaderField: name) }
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { throw FilterError.invalidResponse }
                return (data, response)
            }
            async let submission = http(Self.submit, [
                "X-Source": "self-test", "X-Scope": "jarvis-self-test", "X-Count": "2", "X-Policy": config.policyVersion,
            ], Self.sample)
            var expected: String?
            if !external {
                let (raw, lease) = try await http(Self.next + "?wait_ms=3000")
                status = lease.statusCode
                guard status == 200, raw == Self.sample, let id = lease.value(forHTTPHeaderField: "X-Batch"),
                    let key = lease.value(forHTTPHeaderField: "X-Lease") else { return result(false) }
                expected = id
                let (_, ack) = try await http("/v1/filter/batches/\(id)/result", [
                    "X-Policy": config.policyVersion, "X-Lease": key, "X-Keep": "10",
                ], FilterJSONL.subset(raw, keep: "10", count: 2))
                status = ack.statusCode
                guard status == 200 else { return result(false) }
            }
            let (data, response) = try await submission
            status = response.statusCode
            guard status == 200, let id = response.value(forHTTPHeaderField: "X-Batch"),
                expected == nil || id == expected, response.value(forHTTPHeaderField: "X-Policy") == config.policyVersion,
                let keep = response.value(forHTTPHeaderField: "X-Keep"), external || keep == "10",
                FilterJSONL.subset(Self.sample, keep: keep, count: 2) == data
            else { return result(false) }
            return result(true)
        } catch { return result(false) }
    }
}

@MainActor
final class ConnectorFilterManager: ObservableObject {
    static let shared = ConnectorFilterManager()
    @Published private(set) var config = ConnectorFilterConfig()
    @Published private(set) var clientToken = ""
    @Published private(set) var listening = false
    @Published private(set) var clientLastSeen: Date?
    @Published private(set) var lastBatch = FilterCounts()
    @Published private(set) var stats: [String: FilterCounts] = [:]
    @Published private(set) var storageError = false
    @Published private(set) var listenerError = false
    @Published private(set) var clientConnected = false

    private let root: URL
    private var folder: URL { root.appendingPathComponent("filter") }
    private var internalToken = ""
    private var server: ConnectorFilterServer?
    #if JARVIS_SANDBOX
    // The UI status refreshes once per second. Controls must not reuse a stale port.
    var sandboxListeningPort: Int? {
        guard listening, let actual = server?.listeningPort, actual == config.port else { return nil }
        return actual
    }
    #endif
    private let metrics = FilterMetrics()
    private var monitor: Task<Void, Never>?

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Jarvis")) {
        self.root = root
        reload()
    }

    func reload() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
                chmod(folder.path, 0o700) == 0 else { throw FilterError.configuration }
            let value = try ConnectorFilterConfig.load(root: root)
            clientToken = try FilterFiles.token(folder.appendingPathComponent("client.token"))
            internalToken = try FilterFiles.token(folder.appendingPathComponent("internal.token"))
            guard clientToken != internalToken else { throw FilterError.configuration }
            storageError = false
            if try FilterFiles.read(folder.appendingPathComponent("config-v1.json")) == nil {
                try save(value)
            }
            config = value
            restart()
        } catch { stop(); storageError = true }
    }

    private func save(_ value: ConnectorFilterConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FilterFiles.save(encoder.encode(value.validated()), to: folder.appendingPathComponent("config-v1.json"))
    }

    func update(_ change: (inout ConnectorFilterConfig) -> Void) {
        guard !storageError else { return }
        var value = config
        change(&value)
        guard value != config, (try? value.validated()) != nil else { return }
        do {
            stop()
            try save(value)
            config = value
            restart()
        } catch { storageError = true }
    }

    func bumpPolicyVersion() {
        update {
            let previous = Int($0.policyVersion.dropFirst())
            if $0.policyVersion.first == "p", let previous, previous >= 0, previous < Int.max {
                $0.policyVersion = "p\(previous + 1)"
            } else { $0.policyVersion = "p-" + UUID().uuidString.lowercased() }
        }
    }

    func rotateToken() {
        guard !storageError else { return }
        stop()
        do {
            clientToken = try FilterFiles.token(folder.appendingPathComponent("client.token"), rotate: true)
            restart()
        } catch { storageError = true }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        server?.stop()
        server = nil
        listening = false
        clientLastSeen = nil
        clientConnected = false
        listenerError = false
    }

    func restart() {
        stop()
        guard config.enabled, !storageError else { return }
        #if JARVIS_SANDBOX
        // Do not release a "reserved" TCP port and hope to reclaim it later.
        // Publish the actual port only after NWListener owns its endpoint.
        var binding = config
        binding.port = 0
        let current = ConnectorFilterServer(config: binding, clientToken: clientToken, internalToken: internalToken)
        #else
        let current = ConnectorFilterServer(config: config, clientToken: clientToken, internalToken: internalToken)
        #endif
        current.metrics = metrics
        server = current
        monitor = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                #if JARVIS_SANDBOX
                let bound = try await current.start()
                guard let owner = self, !Task.isCancelled, owner.server === current else {
                    current.stop()
                    return
                }
                var active = owner.config
                active.port = bound
                try owner.save(active)
                let mirror = owner.root.appendingPathComponent("filter-config.json")
                if FileManager.default.fileExists(atPath: mirror.path) {
                    try FilterFiles.save(JSONEncoder().encode(active), to: mirror)
                }
                owner.config = active
                #else
                _ = try await current.start()
                #endif
                while !Task.isCancelled, self?.server === current, current.listeningPort != nil {
                    self?.refresh(current)
                    try await Task.sleep(for: .seconds(1))
                }
            } catch {}
            current.stop()
            if self?.server === current {
                self?.listening = false
                self?.clientConnected = false
                self?.listenerError = true
            }
        }
    }

    private func refresh(_ current: ConnectorFilterServer) {
        listening = true
        clientLastSeen = current.clientLastSeen
        clientConnected = (clientLastSeen?.timeIntervalSinceNow ?? -.infinity) > -40
        (lastBatch, stats) = metrics.snapshot()
    }

    func runLoopbackSelfTest() async -> FilterSelfTestResult {
        if storageError || (config.enabled && server?.listeningPort == nil) {
            return FilterSelfTestResult(success: false, latencyMS: 0, external: false, status: 0)
        }
        let target = server ?? ConnectorFilterServer(config: config, clientToken: clientToken, internalToken: internalToken)
        return await target.runLoopbackSelfTest()
    }
}
