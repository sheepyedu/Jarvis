import Foundation
import CryptoKit
import JarvisMobileCore
@testable import DeskTwin

typealias Wire = [String: Any]
typealias CoreJSON = JarvisMobileCore.MobileJSON
typealias Native = DeskTwin.MobileCrypto
typealias PhoneCrypto = JarvisMobileCore.MobileCrypto

struct Fault: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}
func require(_ ok: Bool, _ label: String = "unexpected result",
             file: StaticString = #fileID, line: UInt = #line) throws {
    if !ok { throw Fault("\(file):\(line) \(label)") }
}
func need<T>(_ value: T?, _ what: String = "missing field",
             file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else { throw Fault("\(file):\(line) \(what)") }
    return value
}
func uid() -> String { UUID().uuidString }
func uptime() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
func sleepMS(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
func wire<T: Encodable>(_ x: T) throws -> Wire { try Native.json(CoreJSON.encoder().encode(x)) }
func decode<T: Decodable>(_ x: Wire, _ type: T.Type) throws -> T {
    try CoreJSON.decoder().decode(type, from: x.mobileData())
}
func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

@MainActor func waitUntil(_ label: String, ms: Int = 4000, _ condition: () async throws -> Bool) async throws {
    let start = uptime()
    while try await !condition() {
        if uptime() - start >= Double(ms) { throw Fault("timeout waiting for " + label) }
        try await sleepMS(5)
    }
}

@MainActor final class Evidence {
    static let shared = Evidence()
    let home = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var root: URL { home.deletingLastPathComponent() }
    var out: URL { root.appendingPathComponent("output/mobile-e2e") }
    var scratch: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["LAB_HOME"]!) }
    let start = uptime()
    let run = uid()
    var rows: [Wire] = []
    var voice: [Wire] = []
    var stats: [String: Int] = [:]
    var timings: [String: [Double]] = [:]
    var audit: Wire = [:]
    var checked = Set<String>()
    var secrets = Set<String>()
    var errors = [String]()
    var counts = [String:Int]()
    var active = "setup"
    func tag(_ type: String) -> String {
        let value = "JRVS_\(type)_\(run)"
        secrets.insert(value)
        checked.insert(type)
        return value
    }
    func add(_ name: String, _ n: Int = 1) { stats[name, default: 0] += n }
    func measure(_ name: String, _ ms: Double) { timings[name, default: []].append(ms) }

    // One row is one fully verified user intent or workflow. Retransmissions,
    // checks, packets, HTTP polling, and individual assertions never add rows.
    @discardableResult
    func test<T>(_ suite: String, _ group: String, _ label: String,
                 _ action: @MainActor () async throws -> T) async throws -> T {
        active = suite
        let then = uptime()
        var row: Wire = ["suite": suite, "group": group, "label": label]
        defer {
            row["elapsed_ms"] = uptime() - then
            counts[suite, default: 0] += 1
            row["id"] = suite + String(format: "%03d", counts[suite]!)
            rows.append(row)
            if counts[suite]! % 10 == 0 || counts[suite] == 1 {
                print("  \(suite) \(counts[suite]!) · \(group)"); fflush(stdout)
            }
        }
        do {
            let result = try await action()
            row["pass"] = true
            return result
        } catch {
            row["pass"] = false
            row["error"] = String(describing: error)
            throw error
        }
    }
    func problem(_ error: Error) {
        let msg = "\(active) · \(error)"
        errors.append(msg)
        print("FAIL \(msg)"); fflush(stdout)
    }
    func checkDisk(_ url: URL) throws {
        let raw = try Data(contentsOf: url)
        add("outbox_reads")
        let sentinel = tag("private")
        try require(raw.range(of: Data(sentinel.utf8)) == nil, "private plaintext on mobile outbox")
        let q = try JSONDecoder().decode([OutboxMutation].self, from: raw)
        try require(q.allSatisfy { !$0.isPrivate }, "private queued record on disk")
    }
    func scan() throws {
        var hits = 0, sinks = [Wire]()
        for name in ["relay.log", "storage.bin", "pending.ndjson"] {
            let data = try Data(contentsOf: out.appendingPathComponent(name))
            try require(!data.isEmpty, "empty audit input \(name)")
            let n = secrets.reduce(0) { total, token in
                total + (data.range(of: Data(token.utf8)) == nil ? 0 : 1)
            }
            hits += n
            sinks.append(["path":name,"bytes":data.count,"hits":n,"sha256":Native.digest(data)])
        }
        audit = ["hits":hits,"sinks":sinks,"canary_types":checked.sorted(),"markers":secrets.count,
                 "outbox_reads":stats["outbox_reads"] ?? 0]
        try require(hits == 0, "relay canary detected")
        try require(checked.isSuperset(of: ["chat","private","todo","work","push","token"]), "incomplete canary injection")
    }
    func save() throws {
        let record: Wire = ["started_run":run,"recorded_at":Date().formatted(.iso8601),
            "elapsed_ms":uptime()-start,"operations":rows,"voice":voice,"timings":timings,
            "counters":stats, "privacy":audit, "errors":errors]
        try record.mobileData().write(to: out.appendingPathComponent("measurements.json"), options:.atomic)
    }
}
@MainActor var ev: Evidence { Evidence.shared }

@MainActor final class RelayLab {
    private var child: Process?
    private var pipe: Pipe?
    private(set) var relay = 0, proxy = 0
    private let http = URLSession(configuration: .ephemeral)
    var base: String { "http://127.0.0.1:\(relay)" }
    func socket(_ rid: String, role: String = "host") -> URL {
        URL(string: "ws://127.0.0.1:\(relay)/v1/ws?role=\(role)&rid=\(rid)")!
    }
    func phoneURL(_ rid: String) -> URL { URL(string: "ws://127.0.0.1:\(proxy)/\(rid)")! }

    func start() async throws {
        let ready = ev.scratch.appendingPathComponent(uid())
        let process = Process()
        let input = Pipe()
        process.standardInput = input
        pipe = input
        let file = try FileHandle(forWritingTo: ev.out.appendingPathComponent("relay.log"))
        try file.seekToEnd()
        process.standardOutput = file
        process.standardError = file
        process.executableURL = URL(fileURLWithPath: try need(ProcessInfo.processInfo.environment["LAB_NODE"]))
        process.arguments = ["relay-lab.mjs",ev.out.path,ready.path,String(relay),String(proxy)]
        process.environment = ["APNS_MODE":"queue","HOME":ev.scratch.path,"PATH":"/usr/bin:/bin"]
        try process.run()
        child = process
        try file.close()
        try await waitUntil("Node listener") {
            try require(process.isRunning, "Node exited during startup, see relay.log")
            return FileManager.default.fileExists(atPath: ready.path)
        }
        let ports = try Native.json(Data(contentsOf:ready))
        relay = try need(ports["relay"] as? Int)
        proxy = try need(ports["proxy"] as? Int)
        let health = try await request(base + "/health")
        try require(health.mobileString("apnsMode") == "queue" && health.mobileString("service") == "jarvis-relay")
        ev.add("relay_starts")
    }
    func stop() async throws {
        guard let process = child else { return }
        try pipe?.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        do {
            try await waitUntil("Node shutdown", ms: 6000) { !process.isRunning }
        } catch {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw error
        }
        child = nil
        pipe = nil
        try require(process.terminationStatus == 0,"relay failed to shut down")
    }
    func request(_ url: String, post: Wire? = nil, status: Int = 200) async throws -> Wire {
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: 6)
        if let post {
            req.httpMethod = "POST"
            req.httpBody = try post.mobileData()
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let (raw,response) = try await http.data(for: req)
        let actual = (response as? HTTPURLResponse)?.statusCode
        try require(actual == status,"HTTP \(actual ?? 0), expected \(status)")
        if url.contains("/push/pending?") {
            let file = try FileHandle(forWritingTo: ev.out.appendingPathComponent("pending.ndjson"))
            try file.seekToEnd()
            try file.write(contentsOf: raw + Data([10]))
            try file.close()
            ev.add("pending_drains")
        }
        return try Native.json(raw)
    }
    @discardableResult func fault(_ rid: String, _ args: String) async throws -> Wire {
        try await request("http://127.0.0.1:\(proxy)/\(rid)?\(args)", post: [:])
    }
    func pending(_ rid: String, _ id: String) async throws -> [Wire] {
        let result = try await request(base + "/v1/push/pending?rid=\(rid)&device_id=\(id)")
        return try need(result["items"] as? [Wire])
    }
}
