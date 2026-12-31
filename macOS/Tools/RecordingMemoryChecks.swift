import Foundation

/// Private fixtures only. No system client or user library is used.
@main @MainActor enum RecordingMemoryChecks {
    static func main() async {
        do { try await verify() } catch {
            print("FAIL recording memory", type(of: error))
            exit(1)
        }
    }
    static func verify() async throws {
        // The child can exit while the bridge is awaiting a memory operation.
        for exitCode in [0, 1] {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", "exit \(exitCode)"]
            let result = await RecordingMemory.runProcess(child) {
                try await Task.sleep(for: .milliseconds(120))
            }
            precondition(result == (exitCode == 0))
        }
        print("PASS process exit before the asynchronous bridge finishes, success and failure")
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let memory = root.appendingPathComponent("memory")
        let store = MemoryStore(folder: memory)
        app.assistantLibrary = store
        app.homeAccess = .selected
        let privateCard = MemoryRecord(title: "试验室海棠", body: "内部代号", category: .projects, isPrivate: true)
        let old = MemoryRecord(title: "冷冻术语", body: "旧资料", category: .knowledge, isPrivate: true, frozenAt: Date())
        let personal = MemoryRecord(title: "生活示例", body: "个人资料", category: .knowledge, isPrivate: true)
        precondition(store.commitConsolidation([privateCard, old, personal]))
        let folder = root.appendingPathComponent(RecordingSync.id)
        let settings = folder.appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"folder":"/example","memoryHints":true}"#.utf8).write(to: settings)
        precondition((try? RecordingMemory(app: app)) == nil)
        let input = root.appendingPathComponent("input")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["folder": input.path, "memoryAccess": "full"]).write(to: settings)
        let service = try RecordingMemory(app: app)
        let tools = service.handle(["op": "tools"])["tools"] as! [[String: Any]]
        let names = Set(tools.compactMap { $0["name"] as? String })
        precondition(
            names == [
                "memory_catalog", "memory_search", "memory_get", "memory_related", "memory_create", "memory_update",
            ])
        precondition(!RecordingSync.hasStarted(root) && RecordingSync.fullMemory(root))
        precondition(service.handle(["op": "read", "name": "database_search"])["error"] != nil)
        let disabled = folder.appendingPathComponent("disabled")
        try Data().write(to: disabled)
        precondition(
            service.handle(["op": "read", "name": "memory_catalog"])["error"] as? String == "access_revoked")
        try FileManager.default.removeItem(at: disabled)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
        proc.arguments = ["-B", CommandLine.arguments[3], root.path]
        let ok = await service.run(proc)
        guard ok else { throw MemoryTools.Issue.unavailable }
        precondition(service.handle(["op": "tools"])["error"] as? String == "access_revoked")
        let rows = store.allRecords
        guard let card = rows.first(where: { $0.id == privateCard.id }),
            let added = rows.first(where: { $0.title == "展览进度" })
        else { throw MemoryTools.Issue.notFound }
        precondition(rows.count == 4 && card.isPrivate && card.body.contains("校样已交"))
        precondition(
            !added.isPrivate && added.memoryDomain == "work" && added.evidenceIDs.count == 1
                && card.evidenceIDs.count == 1)
        precondition(added.source.hasPrefix("Just Press Record · ") && card.source.hasPrefix("Just Press Record · "))
        precondition(rows.contains(old) && rows.contains(personal))
        precondition(card.dreamManaged == privateCard.dreamManaged)
        precondition(MemoryStore(folder: memory).allRecords == rows)
        print(
            "PASS independent recording service: full read, validated update and create, no replay, privacy and revoke"
        )
    }
}
