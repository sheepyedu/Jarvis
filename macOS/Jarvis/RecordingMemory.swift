import Foundation
import SQLite3

/// The recording connector can query this profile's memory and propose creates
/// or updates. It never receives the Home command channel or Work permissions.
@MainActor final class RecordingMemory {
    typealias Object = [String: Any]
    private let app: JarvisStore
    private let sourceID: String
    private let root: URL
    private let service: MemoryTools
    private let consent: Data
    private let grant: String
    private static let reads: Set<String> = ["memory_catalog", "memory_search", "memory_get", "memory_related"]
    private static let writes = ["memory_create", "memory_update"]

    init(app: JarvisStore, sourceID: String = RecordingSync.id) throws {
        self.app = app
        self.sourceID = sourceID
        let profile = app.home.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = profile.appendingPathComponent(sourceID)
        self.root = root
        service = MemoryTools(root: profile, includePrivate: true, sources: [], memoryOnly: true)
        let bytes = try LocalConnector.read(root.appendingPathComponent("settings.json"), max: 64 * 1024)
        guard let settings = try JSONSerialization.jsonObject(with: bytes) as? Object,
            settings["memoryAccess"] as? String == "full"
        else { throw MemoryTools.Issue.unavailable }
        consent = bytes
        grant = settings["memoryGrant"] as? String ?? ""
    }

    private var active: Bool {
        guard !app.storageProblem, let library = app.assistantLibrary, !library.error,
            (try? LocalConnector.read(root.appendingPathComponent("settings.json"), max: 64 * 1024)) == consent
        else { return false }
        for key in ["disabled", "paused"]
        where FileManager.default.fileExists(atPath: root.appendingPathComponent(key).path) { return false }
        return true
    }

    private static func schema(_ name: String) -> Object {
        var schema = JarvisMCP.action(name, requireEvidence: false)
        var fields = schema["properties"] as! Object
        for key in ["evidence", "done", "completionReason", "read"] { fields[key] = nil }
        fields["quote"] =
            [
                "type": "string", "minLength": 1, "maxLength": 500,
                "description": "One short, exact, contiguous phrase from a single new transcript line. Keep the same wording and number format in the final transcript.",
            ] as Object
        schema["properties"] = fields
        schema["required"] = ((schema["required"] as! [String]).filter { $0 != "evidence" }) + ["quote"]
        return schema
    }
    private var definitions: [Object] {
        let writes = Self.writes.map { name in
            JarvisMCP.local(
                name,
                name == "memory_create"
                    ? "Add a verified fact. Look for a matching card first. Staged until this clip is transcribed."
                    : "Call memory_get first. Submit a patch by id. Retrying the same card replaces its pending patch for this clip. Do not unmark private cards.",
                Self.schema(name))
        }
        return JarvisMCP.publish(service.definitions + writes, as: .dynamic)
    }

    /// Verification and commit both run on the same actor as the editor and
    /// Dreaming. A version captured while listening is checked again at commit.
    private func validate(_ name: String, _ input: Object, library: MemoryStore) throws {
        guard Self.writes.contains(name) else { throw AssistantEdits.Failure.invalid }
        if name == "memory_create" {
            guard
                Set(input.keys).isSubset(
                    of: Set((Self.schema(name)["properties"] as! Object).keys).subtracting(["quote"])),
                let body = input["body"] as? String, !body.isEmpty, body.count <= 15000
            else { throw AssistantEdits.Failure.invalid }
            try AssistantEdits.validateCreation(name: name, args: input)
            return
        }
        var args = input
        guard let revision = args.removeValue(forKey: "expectedRevision") as? String, !revision.isEmpty,
            let raw = args["id"] as? String, let id = UUID(uuidString: raw),
            let row = library.allRecords.first(where: { $0.id == id })
        else { throw AssistantEdits.Failure.missing }
        guard AssistantEdits.revision(row) == revision else { throw AssistantEdits.Failure.stale }
        guard args.count > 1, args["quote"] == nil, args["body"] == nil || args["appendBody"] == nil else {
            throw AssistantEdits.Failure.invalid
        }
        var schema = Self.schema(name)
        schema["required"] = ["id"]
        try AssistantEdits.validate(args, schema)
        guard args["frozen"] as? Bool != true, !row.isFrozen || args["frozen"] as? Bool == false,
            !row.isPrivate || args["isPrivate"] as? Bool != false
        else { throw AssistantEdits.Failure.protected }
        if let state = args["state"] as? Int,
            row.category == .tasks && row.state < 4 && state >= 4
                || row.category == .projects && row.state < 3 && state >= 3
        {
            throw AssistantEdits.Failure.protected
        }
    }

    // Resolve the write from the same committed SQLite row as the transcript.
    // The model cannot supply a path, choose a different source or invent a timestamp.
    private func pending(_ token: UUID) throws -> (String, Object, String, Date?) {
        // Canonicalize only the trusted profile root at initialization. Keep SQLite NOFOLLOW for all descendants.
        return try MemoryTools.withCache(root: service.root, file: sourceID + "/events") { db in
            var statement: OpaquePointer?
            let sql = "SELECT q.change,l.id,l.ts FROM memory_queue q JOIN lines l ON q.line=l.id WHERE q.token=?"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw MemoryTools.Issue.unavailable
            }
            defer { sqlite3_finalize(statement) }
            guard
                sqlite3_bind_text(
                    statement, 1, token.uuidString.lowercased(), -1,
                    unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                sqlite3_step(statement) == SQLITE_ROW, let blob = sqlite3_column_blob(statement, 0),
                let raw = sqlite3_column_text(statement, 1)
            else { throw MemoryTools.Issue.unavailable }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(statement, 0)))
            guard let item = try JSONSerialization.jsonObject(with: data) as? Object,
                let name = item["name"] as? String, let args = item["args"] as? Object
            else { throw AssistantEdits.Failure.invalid }
            guard (item["grant"] as? String ?? "") == grant else { throw AssistantEdits.Failure.protected }
            let ref = DreamInputs.reference(RecordingSync.id, String(cString: raw))
            let date =
                sqlite3_column_type(statement, 2) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 2)) / 1000)
            return (name, args, ref, date)
        }
    }
    private func commit(_ token: UUID, library: MemoryStore) throws -> Object {
        let (name, fields, ref, date) = try pending(token)
        let target = name == "memory_create" ? token : (fields["id"] as? String).flatMap(UUID.init(uuidString:))
        if let target, let row = library.allRecords.first(where: { $0.id == target }), row.evidenceIDs.contains(ref) {
            return ["ok": true, "changed": false, "id": target.uuidString]
        }
        try validate(name, fields, library: library)
        var args = fields
        if name == "memory_create" {
            args["id"] = token.uuidString
            args["occurred"] = date?.formatted(.iso8601)
        }
        args["source"] =
            "Dreaming · " + (date?.formatted(.iso8601) ?? "Just Press Record") + " · " + RecordingSync.id + "#" + ref
        return try AssistantEdits.apply(
            name: name, args: args, app: app, memories: library, dreaming: true, eventTime: date, recording: true)
    }

    func handle(_ message: Object) -> Object {
        guard active, let library = app.assistantLibrary else { return ["error": "access_revoked"] }
        let name = message["name"] as? String ?? ""
        var args = message["args"] as? Object ?? [:]
        do {
            switch message["op"] as? String {
            case "tools": return ["tools": definitions, "guidance": JarvisMCP.guidance]
            case "read":
                guard Self.reads.contains(name) else { throw AssistantEdits.Failure.invalid }
                if args["includeFrozen"] == nil { args["includeFrozen"] = true }
                return service.invoke(["name": name, "arguments": args])
            case "validate":
                try validate(name, args, library: library)
                return ["ok": true]
            case "commit":
                guard let raw = message["token"] as? String, let id = UUID(uuidString: raw) else {
                    throw AssistantEdits.Failure.invalid
                }
                return try commit(id, library: library)
            default: throw AssistantEdits.Failure.invalid
            }
        } catch let error as AssistantEdits.Failure {
            return ["error": error.rawValue]
        } catch { return ["error": "memory_offline"] }
    }

    // Reading an audio request can suspend across a MainActor hop. Register for
    // termination before launch so a fast exit cannot be missed on a different run loop.
    nonisolated static func runProcess(
        _ process: Process, exchange: () async throws -> Void = {}
    ) async -> Bool {
        let (statuses, continuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { child in
            continuation.yield(child.terminationStatus)
            continuation.finish()
        }
        defer {
            process.terminationHandler = nil
            continuation.finish()
        }
        do {
            try process.run()
            try await exchange()
            for await status in statuses { return status == 0 }
        } catch {
            if process.isRunning { process.terminate() }
        }
        return false
    }

    /// The connector and the app communicate via private pipes. Only requests
    /// with the audio envelope receive a response. The final CLI status is separate.
    nonisolated func run(_ process: Process) async -> Bool {
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        defer { try? reader.close() }
        return await Self.runProcess(process) {
            defer { try? writer.close() }
            var buffer = Data()
            while true {
                let part = reader.availableData
                if part.isEmpty { break }
                buffer.append(part)
                guard buffer.count < 2 * 1024 * 1024 else { throw MemoryTools.Issue.tooLarge }
                while let index = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<index])
                    buffer.removeSubrange(...index)
                    guard let obj = try JSONSerialization.jsonObject(with: line) as? Object,
                        let request = obj["jarvis_audio"] as? Object
                    else { continue }
                    let result = await handle(request)
                    var data = try JSONSerialization.data(withJSONObject: result)
                    data.append(10)
                    try writer.write(contentsOf: data)
                }
            }
        }
    }
}
