import Foundation

@MainActor enum WorkScopeChecks {
    static func run(root: URL) async throws {
        let day=Calendar.current.startOfDay(for:Date())
        let f=ISO8601DateFormatter()
        func view(_ delay:Int,_ skip:[String],_ custom:Bool=false)->[String:Any] {
            let start=Calendar.current.date(byAdding:.day,value:custom ? -3:-6,to:day)!
            return WorkSourceScope.dreamOptions(["start":f.string(from:start),"end":f.string(from:day.addingTimeInterval(Double(delay))),"exclude":skip],source:"usage")
        }
        let initialWindow=view(50,["A"])
        precondition(NSDictionary(dictionary:initialWindow).isEqual(to:view(900,["A"])))
        precondition(!NSDictionary(dictionary:initialWindow).isEqual(to:view(900,["B"])))
        precondition(!NSDictionary(dictionary:initialWindow).isEqual(to:view(900,["A"],true)))
        print("PASS rolling window is stable, exclusion and custom range changes remain distinct")
        let base = root.appendingPathComponent("grants")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: base.appendingPathComponent("memory"))
        app.assistantLibrary = library
        app.homeAccess = .full
        func sample(_ text: String, _ domain: String?, _ category: MemoryCategory = .knowledge) -> MemoryRecord {
            MemoryRecord(title: text, body: text, category: category, memoryDomain: domain)
        }
        let baseConfig = base.appendingPathComponent("feishu")
        try FileManager.default.createDirectory(at: baseConfig, withIntermediateDirectories: true)
        let scopeFile = baseConfig.appendingPathComponent("settings.json")
        try Data(#"{"user":"sample-only","include":["first"]}"#.utf8).write(to: scopeFile)
        let initial = WorkSourceScope.snapshot(["feishu"], root: base)["feishu"]
        try Data(#"{"include":["first"],"user":"sample-only"}"#.utf8).write(to: scopeFile)
        precondition(initial?.count == 1 && initial == WorkSourceScope.snapshot(["feishu"], root: base)["feishu"])
        precondition(initial?.account.contains("sample-only") == false)
        try Data(#"{"user":"sample-only","include":["changed"]}"#.utf8).write(to: scopeFile)
        precondition(initial != WorkSourceScope.snapshot(["feishu"], root: base)["feishu"])
        print("PASS connector scope fingerprint independent of key order and sensitive to same-count changes")
        let work = sample("engineering", "work")
        let other = sample("hobby", "life")
        let both = sample("mixed-notes", "mixed", .people)
        var locked = sample("secret", "work")
        locked.isPrivate = true
        var cold = sample("cold", "work")
        cold.frozenAt = Date()
        let unknown = sample("unclassified", nil)
        var disabled = sample("disabled", "work")
        disabled.evidenceTrail = ["disabled#" + String(repeating: "a", count: 24)]
        precondition(library.commitConsolidation([work, other, both, unknown, cold, locked, disabled]))
        let id = UUID()
        let turn = UUID()
        let grant = WorkMemoryGrant(app, scope: .standard, owner: id, turn: turn)
        let items = await grant.search("", "", "", owner: id, turn: turn)
        precondition(
            items.contains("engineering")
                && !["mixed-notes", "hobby", "secret", "cold", "unclassified", "disabled"].contains(
                    where: items.contains)
        )
        let closed = WorkMemoryGrant(app, scope: .init(mode: .off), owner: id, turn: turn)
        for requested in ["", "knowledge", "projects", "tasks", "todo", "people", "feishu"] {
            for term in ["", "engineering", "scope-sample"] {
                let denied = await closed.search(requested, term, "", owner: id, turn: turn)
                precondition(denied == "Memory access unavailable in this grant")
            }
        }
        let bothSources = WorkMemoryScope(mode: .selected, sources: ["first", "second"])
        let end = WorkMemoryScope(mode: .selected, sources: ["second", "third"])
        precondition(bothSources.bounded(by: end) == .init(mode: .selected, sources: ["second"]))
        precondition(bothSources.bounded(by: .standard).mode == .off)
        precondition(WorkMemoryScope(mode: .combined).bounded(by: .standard).mode == .work)
        print("PASS 21 explicit off-mode tool queries denied and paired grant intersection checked")
        let broad = WorkMemoryGrant(app, scope: .init(mode: .combined), owner: id, turn: turn)
        let life = await broad.search("", "", "", owner: id, turn: turn)
        precondition(life.contains("hobby") && life.contains("mixed-notes") && !life.contains("secret"))
        for (session, t) in [(id, UUID()), (UUID(), turn)] {
            let bad = await grant.search("", "", "", owner: session, turn: t)
            precondition(!bad.contains("engineering"))
        }
        app.homeAccess = .selected
        let revoked = await grant.search("", "", "", owner: id, turn: turn)
        precondition(!revoked.contains("engineering"))
        let narrow = WorkMemoryScope(mode: .selected, sources: ["github"])
        precondition(!narrow.permits(work, enabled: ["github"]))
        precondition(
            WorkMemoryScope(
                arguments: ["memory_scope": "selected", "memory_sources": ["gmail"]], enabled: ["github"]) == nil)
        precondition(!narrow.contains(.standard) && !narrow.contains(.init(mode: .combined)))
        precondition(!WorkMemoryScope.standard.contains(.init(mode: .combined)))
        precondition(NativeDestinations.verified("arbitrary answer", token: "proof") == nil)
        precondition(NativeDestinations.verified("report\nproof", token: "proof") == "report")
        let session = WorkSession()
        session.folder = base
        let before = session.address
        precondition(session.memoryScope == .standard)
        precondition(session.enqueue("queued", english: true))
        session.changeMemory(.init(mode: .off))
        session.nextCard()
        precondition(session.address != before && session.queuePaused && session.followUps.count == 1)
        session.discardCard(session.followUps[0])
        session.reset()
        precondition(session.memoryScope == .standard)
        let path = base.appendingPathComponent("memory/library-v1.json")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        proc.arguments = [
            "-D", "JARVIS_STORE=" + WorkChildIsolation.canonical(base), "-p", WorkChildIsolation.profile, "/bin/cat",
            path.path,
        ]
        proc.standardError = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        precondition(FileManager.default.isReadableFile(atPath: path.path))
        try proc.run()
        proc.waitUntilExit()
        precondition(proc.terminationStatus != 0)
        print(
            "PASS Work scope, mixed facts, protected rows, connector allowlist, session/turn revocation, sandbox, queued scope and receipt attribution."
        )
    }
}
