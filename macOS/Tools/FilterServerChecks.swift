import Darwin
import Foundation

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private func check(_ ok: Bool, _ message: String, line: Int = #line) throws {
    if !ok { throw Failure("line \(line): \(message)") }
}

private struct Reply: Sendable {
    let http: HTTPURLResponse
    let data: Data
    var status: Int { http.statusCode }
    subscript(_ header: String) -> String { http.value(forHTTPHeaderField: header) ?? "" }
}

private struct Client: Sendable {
    let port: Int
    let session: URLSession
    let token: String
    let internalToken: String

    func request(_ path: String, _ headers: [String: String] = [:], token: String? = nil,
                 body: Data? = nil) async throws -> Reply {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)" + path)!)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        let secret = token ?? self.token
        if !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
        if body != nil { request.setValue("application/x-ndjson", forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure("HTTP response") }
        try check(http.value(forHTTPHeaderField: "Cache-Control") == "no-store", "no-store \(http.statusCode)")
        return Reply(http: http, data: data)
    }

    // URLSession owns Host, so send the exact test headers over a loopback socket.
    func raw(_ host: String, extra: String = "") throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure("socket") }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try check(connected == 0, "connect")
        let bytes = Array("GET /v1/filter/batches/next HTTP/1.1\r\nHost: \(host)\r\nAuthorization: Bearer \(token)\r\n\(extra)\r\n".utf8)
        try check(write(fd, bytes, bytes.count) == bytes.count, "socket write")
        var buffer = [UInt8](repeating: 0, count: 4096)
        var response = Data()
        while response.range(of: Data("\r\n\r\n".utf8)) == nil {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { throw Failure("socket read") }
            response.append(contentsOf: buffer.prefix(n))
        }
        let text = String(decoding: response, as: UTF8.self)
        try check(text.contains("Cache-Control: no-store"), "socket no-store")
        return Int(text.split(separator: " ")[1]) ?? -1
    }

    func submit(_ body: Data, scope: String = "scope-a", source: String = "gmail", count: Int = 2) async throws -> Reply {
        try await request("/internal/filter/submit", [
            "X-Source": source, "X-Scope": scope, "X-Policy": "p1", "X-Count": String(count),
        ], token: internalToken, body: body)
    }

    func next(_ wait: Int = 1500) async throws -> Reply {
        try await request("/v1/filter/batches/next?wait_ms=\(wait)")
    }

    func result(_ lease: Reply, _ mask: String, _ body: Data, policy: String = "p1", key: String? = nil) async throws -> Reply {
        try await request("/v1/filter/batches/\(lease["X-Batch"])/result", [
            "X-Lease": key ?? lease["X-Lease"], "X-Policy": policy, "X-Keep": mask,
        ], body: body)
    }
}

@main
struct FilterServerChecks {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let manager = ConnectorFilterManager(root: root)
        let dir = root.appendingPathComponent("filter")
        try check(!manager.storageError && !manager.config.enabled, "initial setup")
        for file in ["config-v1.json", "internal.token", "client.token"] {
            let attr = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(file).path)
            try check(attr[.posixPermissions] as? Int == 0o600, "0600 \(file)")
        }
        let old = manager.clientToken
        manager.rotateToken()
        let secret = try String(contentsOf: dir.appendingPathComponent("internal.token"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try check(old != manager.clientToken && manager.clientToken != secret, "token rotation")
        manager.bumpPolicyVersion()
        try check(try ConnectorFilterConfig.load(root: root).policyVersion == "p2", "policy rotation")
        print("PASS private configuration, credentials and policy bump")

        var config = ConnectorFilterConfig()
        config.enabled = true
        config.port = 0
        config.timeoutSeconds = 2
        config.enabledSources = ["gmail"]
        let server = ConnectorFilterServer(config: config, clientToken: manager.clientToken, internalToken: secret)
        let port = try await server.start()
        defer { server.stop() }
        try check(port > 0, "ephemeral port")
        let sockets = Process(), output = Pipe()
        sockets.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        sockets.arguments = ["-nP", "-a", "-p", String(getpid()), "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"]
        sockets.standardOutput = output
        try sockets.run()
        let binding = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        sockets.waitUntilExit()
        let listeners = binding.split(separator: "\n").filter { $0.hasPrefix("n") }
        try check(listeners == ["n127.0.0.1:\(port)"], "listener must be bound only to IPv4 loopback: \(binding)")
        print("PASS kernel listener bound exclusively to 127.0.0.1")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = Client(port: port, session: session, token: manager.clientToken, internalToken: secret)
        let first = Data("{\"id\":\"a\",\"rev\":1,\"text\":\"公开\"}\n".utf8)
        let second = Data("{\"id\":\"b\",\"rev\":1,\"text\":\"PRIVATE-CANARY\"}\n".utf8)
        let both = first + second, empty = Data()
        let next = "/v1/filter/batches/next"
        let test = await server.runLoopbackSelfTest()
        try check(test.success && !test.external && test.status == 200 && server.clientLastSeen == nil,
                  "isolated self-test HTTP \(test.status)")
        print("PASS isolated HTTP self-test (\(test.latencyMS) ms)")
        for token in ["", old, secret, "invalid", manager.clientToken + "x"] {
            try check(try await client.request(next, token: token).status == 401, "Bearer")
        }
        try check(try await client.request("/internal/filter/submit", body: both).status == 401, "public token isolation")
        try check(try await client.submit(both, source: "notion").status == 403, "source scope")
        print("PASS authentication, token separation and source authorization")
        try check(try client.raw("rebind.invalid:\(port)") == 403, "Host")
        try check(try client.raw("localhost:1") == 403, "port")
        try check(try client.raw("localhost:\(port)", extra: "Origin:\r\n") == 403, "empty Origin")
        try check(try client.raw("localhost:\(port)", extra: "oRiGiN: null\r\n") == 403, "Origin")
        try check(try client.raw("localhost:\(port)", extra: "Host: localhost:\(port)\r\n") == 403, "duplicate Host")
        try check(try client.raw("localhost:\(port)") == 204, "localhost")
        print("PASS Host and Origin via raw TCP")
        try check(try await client.request(next).status == 204, "empty queue")
        try check(try await client.next(50).status == 204, "long poll expiry")
        print("PASS empty queue and bounded long poll")

        async let poll = client.next()
        try await Task.sleep(for: .milliseconds(50))
        async let submitted = client.submit(both)
        let lease = try await poll
        try check(lease.status == 200 && lease.data == both && lease["X-Source"] == "gmail" &&
                  lease["X-Scope"] == "scope-a" && lease["X-Count"] == "2" && lease["X-Policy"] == "p1" &&
                  !lease["X-Batch"].isEmpty && !lease["X-Lease"].isEmpty &&
                  lease["Content-Type"] == "application/x-ndjson; charset=utf-8", "lease \(lease.status)")
        try check(try await client.result(lease, "10", first, policy: "p0").status == 409, "stale policy")
        try check(try await client.result(lease, "10", first, key: "old").status == 409, "wrong lease")
        print("PASS lease and policy conflicts")
        let duplicate = Data("{\"id\":\"a\",\"id\":\"a\"}\n".utf8)
        let nested = Data("{\"id\":\"a\",\"payload\":{\"x\":1,\"\\u0078\":2}}\n".utf8)
        let invalid = [("10", empty), ("10", first.dropLast()), ("10", second), ("11", second + first),
                       ("11", first + first), ("10", duplicate), ("01", Data([0xff, 10])), ("1", first),
                       ("1x", first), ("00", first), ("11", first), ("10", Data("{\"id\":\"a\",\"text\":\"changed\"}\n".utf8))]
        for (index, pair) in invalid.enumerated() {
            try check(try await client.result(lease, pair.0, pair.1).status == 422, "subset case \(index)")
        }
        for raw in [duplicate, nested, first + first, first.dropLast()] {
            try check(try await client.submit(raw, count: raw == first + first ? 2 : 1).status == 422, "input JSONL")
        }
        print("PASS malformed masks, missing, truncated, forged, reordered, duplicate and mutated records")
        try check(try await client.result(lease, "10", first).status == 200, "result")
        let reply = try await submitted
        try check(reply.status == 200 && reply.data == first && reply["X-Keep"] == "10" &&
                  reply["X-Batch"] == lease["X-Batch"] && reply["X-Policy"] == "p1", "bridge result")
        print("PASS concurrent submit, long-poll wake and exact kept subset")
        let replay = try await client.result(lease, "10", first)
        let json = try JSONSerialization.jsonObject(with: replay.data) as? [String: Bool]
        try check(replay.status == 200 && json?["replayed"] == true, "replay")
        try check(try await client.result(lease, "00", empty).status == 409, "conflicting replay")
        try check(try await client.result(lease, "10", second).status == 409, "body replay")
        print("PASS idempotence and conflicting replays")

        async let drop = client.submit(both)
        let a = try await client.next()
        async let queued = client.submit(both)
        try check(try await client.next(100).status == 204, "exclusive scope lease")
        async let independent = client.submit(both, scope: "scope-b")
        let b = try await client.next()
        try check(b["X-Scope"] == "scope-b", "independent scope")
        try check(try await client.result(b, "11", both).status == 200, "independent result")
        try check(try await independent.data == both, "all kept")
        try check(try await client.result(a, "00", empty).status == 200, "drop-all")
        let dropped = try await drop
        try check(dropped.status == 200 && dropped.data.isEmpty && dropped["X-Keep"] == "00", "explicit empty")
        let c = try await client.next()
        try check(c["X-Scope"] == "scope-a", "release next")
        try check(try await client.result(c, "01", second).status == 200, "keep second")
        try check(try await queued.data == second, "second returned")
        try check(server.stats["gmail"]?.received == 8 && server.stats["gmail"]?.kept == 4 &&
                  server.stats["gmail"]?.dropped == 4, "sanitized counters")
        print("PASS explicit drop-all, per-scope lease serialization and counters")

        async let live = server.runLoopbackSelfTest()
        let sample = try await client.next()
        try check(sample["X-Source"] == "self-test", "synthetic lease")
        try check(try await client.result(sample, "00", empty).status == 200, "external self-test")
        let external = await live
        try check(external.success && external.external && server.stats["gmail"]?.received == 8, "self-test metrics")
        print("PASS external HTTP self-test")
        async let expiring = client.submit(both)
        let late = try await client.next()
        async let untouched = client.submit(both, scope: "no-client")
        try check(try await expiring.status == 504, "lease timeout")
        try check(try await untouched.status == 504, "no client timeout")
        try check(try await client.result(late, "10", first).status == 409, "expired lease")
        try check(try await client.next(0).status == 204, "expired queue")
        print("PASS fail-closed 504 with and without lease, stale results rejected")

        server.stop()
        manager.update { $0 = config; $0.port = port }
        defer { manager.stop() }
        for _ in 0..<100 where !manager.listening && !manager.listenerError {
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(manager.listening, "restart on configured port")
        try check(try await client.next(0).status == 204, "configured port HTTP")
        manager.rotateToken()
        for _ in 0..<100 where !manager.listening && !manager.listenerError {
            try await Task.sleep(for: .milliseconds(20))
        }
        try check(manager.listening, "restart after live rotation")
        try check(try await client.next(0).status == 401, "old token expired")
        try check(try await client.request(next, token: manager.clientToken).status == 204, "new token")
        manager.update { $0.enabled = false }
        try check(!manager.listening, "disable")
        print("PASS fixed port, restart, live token revocation and shutdown")

        let registry = JarvisHookRegistry()
        let point = JarvisHookPoint.connectorBeforeStore
        try check(!registry.hasHandlers(point), "empty hook")
        await registry.register(point: point, id: "sync") { var p = $0; p.source += "a"; return p }
        await registry.register(point: point, id: "async") { p in
            await Task.yield()
            var value = p
            value.source += "b"
            return value
        }
        try check(try await registry.run(point: point, payload: .init()).source == "ab", "hook order")
        await registry.unregister(point: point, id: "sync")
        await registry.unregister(point: point, id: "async")
        try check(!registry.hasHandlers(point), "hook removal")
        print("PASS synchronous and asynchronous hooks")
        try await checkObserverQueue()
    }
}

private actor QueueTrace {
    private(set) var values: [String] = []
    func append(_ value: String) { values.append(value) }
}

/// Use a suspended receiver to put deterministic pressure on its own mailbox.
private func checkObserverQueue() async throws {
    let registry = JarvisHookRegistry(capacity: 1)
    let slow = QueueTrace(), fast = QueueTrace()
    let (block, release) = AsyncStream<Void>.makeStream()
    defer { release.finish() }
    let p = JarvisHookPoint.chatStarted
    await registry.register(point: p, id: "slow") { message in
        await slow.append(message.source)
        for await _ in block { break }
        return message
    }
    await registry.register(point: p, id: "fast") { message in
        try check(message.body.isEmpty, "unexpected observer body")
        await fast.append(message.source)
        if message.source == "three" { throw Failure("synthetic") }
        return message
    }
    func send(_ text: String) {
        registry.notify(point: p, payload: .init(source: text, body: Data("DO NOT OBSERVE".utf8)))
    }
    func wait(_ ready: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure("queue timeout")
    }

    send("disabled")
    try check(!registry.hasHandlers(p) && registry.counts.isEmpty, "default disabled")
    registry.setTesting([p])
    send("one")
    try await wait { await slow.values == ["one"] }
    try await wait { await fast.values == ["one"] }
    send("two")
    try await wait { await fast.values.count == 2 }
    send("three")
    try await wait { registry.counts[p]?.failures == 1 }
    try check(await fast.values == ["one", "two", "three"], "isolated observer")
    try check(registry.counts[p] == .init(hits: 3, failures: 1, dropped: 1), "bounded observer metrics")
    let token = registry.testID(for: p)
    registry.setTesting([])
    release.finish()
    send("disabled again")
    registry.setTesting([p])
    try check(registry.testID(for: p) != token, "test generation")
    registry.recordFailure(p, test: token)
    send("new test")
    try await wait { await slow.values.last == "new test" }
    try check(await slow.values == ["one", "new test"], "stale delivery after stop")
    try check(registry.counts[p]?.failures == 1, "stale failure")
    registry.setTesting([])
    registry.clearCounts()
    try check(registry.counts.isEmpty && !registry.hasHandlers(p), "test shutdown")
    print("PASS gated metadata, FIFO isolation, overflow, failure counters and stale queue shutdown")
}
