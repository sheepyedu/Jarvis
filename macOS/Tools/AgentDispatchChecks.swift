import Foundation

/// Hermetic tests for AgentChain, AgentHub, security/memory boundaries, persistence,
/// restart recovery, retired tool rejection, and legacy desk/schedule migration.
@main @MainActor enum AgentDispatchChecks {
    struct CheckFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    static func require(_ ok: Bool, _ label: String) throws {
        guard ok else { throw CheckFailure(message: "FAIL: " + label) }
    }

    static func wait(_ label: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<300 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckFailure(message: "TIMEOUT: " + label)
    }

    static func main() async {
        MemoryTools.runIfRequested()
        do {
            let fm = FileManager.default
            let home = CommandLine.arguments.dropFirst().first.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            } ?? fm.temporaryDirectory.appendingPathComponent("JarvisAgentDispatch-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let root = home.appendingPathComponent("checks-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }

            try checkRetiredTools(root: root)
            try checkReplyClassificationAndPaging(root: root)
            try await checkConcurrentAndIdempotency(root: root)
            try await checkActiveReceipts(root: root)
            try await checkSecurityAndMemoryBoundaries(home: home, root: root)
            try await checkLiveChannels(home: home, root: root)
            try await checkCancellationAndAbandon(root: root)
            try await checkPersistenceAndRestartRecovery(root: root)
            try await checkLegacyMigration(root: root)
            try checkSSHSecurity(root: root)
            print("PASS all AgentDispatchChecks")
        } catch {
            fputs("FAIL AgentDispatchChecks: \(error)\n", stderr)
            exit(1)
        }
    }

    // MARK: - 1. Retired Tools, Retired Commands & Tool Schemas

    static func checkRetiredTools(root: URL) throws {
        let retired = [
            "work_send", "work_status", "work_team",
            "work_document", "work_targets", "work_desktop_new",
        ]
        for name in retired {
            var rejected = false
            do {
                try AssistantChannel.validate(name, ["task": "should fail"])
            } catch MemoryTools.Issue.invalidArguments {
                rejected = true
            }
            try require(rejected, "retired tool rejected: \(name)")
        }
        let names = Set(AssistantChannel.definitions.compactMap { $0["name"] as? String })
        try require(names.contains("agent_spawn") && names.contains("agent_status"), "agent tools declared")
        try require(!names.contains { $0.hasPrefix("work_") }, "zero work_* tools in AssistantChannel.definitions")

        let callbackNames = Set(AssistantChannel.agentCallbackDefinitions.compactMap { $0["name"] as? String })
        try require(callbackNames == ["agent_spawn", "agent_status"], "callback definitions exact")
        if let spawnSchema = AssistantChannel.agentCallbackDefinitions.first(where: { $0["name"] as? String == "agent_spawn" })?["inputSchema"] as? [String: Any],
            let props = spawnSchema["properties"] as? [String: Any]
        {
            try require(props["follow_up_agents"] == nil, "callback agent_spawn omits follow_up_agents")
        } else {
            throw CheckFailure(message: "missing callback agent_spawn schema")
        }
        let finalNames = Set(AssistantChannel.agentFinalDefinitions.compactMap { $0["name"] as? String })
        try require(finalNames == ["agent_status"], "final callback exposes only agent_status")

        try AssistantChannel.validate("agent_spawn", ["task": "Research portfolio risk", "request_id": "r1"])
        try AssistantChannel.validate("agent_status", [:])
        try require(HomeTool(rawValue: "agent_spawn") == .agentSpawn && HomeTool(rawValue: "agent_status") == .agentStatus, "HomeTool cases")
        try require(!HomeTool.agentSpawn.label(false).isEmpty && !HomeTool.agentSpawn.label(true).isEmpty, "HomeTool bilingual labels")

        // All retired slash commands stay local and never forward drafts to providers.
        let requiredRetired: Set<String> = [
            "work", "agents", "agent", "team", "subagents", "board",
            "bulletin", "orca", "terminal", "desktop", "raw", "diff",
        ]
        try require(requiredRetired.isSubset(of: ChatCommand.retired), "ChatCommand.retired contains all retired commands")
        let retiredStore = JarvisStore(dataFolder: root.appendingPathComponent("retired-cmd/desktop", isDirectory: true))
        for command in requiredRetired {
            let text = "/\(command) keep draft intact"
            retiredStore.draft = text
            retiredStore.chatInput.error = nil
            try require(
                retiredStore.rejectRetiredCommand()
                    && retiredStore.draft == text
                    && retiredStore.chatInput.error != nil,
                "rejectRetiredCommand blocks /\(command) while preserving draft")
        }
        print("PASS retired work_* tools & slash commands rejected, agent_spawn/agent_status schemas verified")
    }

    // MARK: - 2. Reply Classification, Paging & Failure Codes

    static func checkReplyClassificationAndPaging(root: URL) throws {
        let desk = root.appendingPathComponent("classify/desktop", isDirectory: true)
        let workspace = root.appendingPathComponent("classify/workspace", isDirectory: true)
        func makeLaunch(task: String) -> AgentLaunch {
            var launch = AgentLaunch(
                id: UUID(),
                parent: UUID(),
                chat: UUID(),
                profile: StableDigest.profileID(desk),
                question: UUID(),
                round: 1,
                request: "req-classify",
                signature: StableDigest.hash(["sig", task]),
                provider: WorkAgent.codex.rawValue,
                directory: workspace,
                level: WorkAccess.full.rawValue,
                text: task,
                memoryScope: .standard
            )
            launch.status = .succeeded
            return launch
        }

        var needsInput = makeLaunch(task: "Analyze Q3 earnings")
        needsInput.classifyReply("  [NEEDS_INPUT] Please specify the ticker symbol.  ")
        try require(
            needsInput.status == .failed && needsInput.failure == "needs_input"
                && needsInput.result == "Please specify the ticker symbol.",
            "[NEEDS_INPUT] classified as needs_input")

        var unsentDraft = makeLaunch(task: "Analyze Q3 earnings")
        unsentDraft.classifyReply("I prepared an unsent task draft for you; it has not been executed yet.")
        try require(unsentDraft.status == .failed && unsentDraft.failure == "draft_only", "unsent draft classified as draft_only")

        var explicitDraft = makeLaunch(task: "Please draft a memo for the investment committee")
        let draftReply = "Here is an unsent task draft for your review (not yet sent)."
        explicitDraft.result = draftReply
        explicitDraft.classifyReply(draftReply)
        try require(explicitDraft.status == .succeeded && explicitDraft.failure == nil, "explicit draft request stays succeeded")

        var paged = makeLaunch(task: "Long output")
        paged.result = String(repeating: "A", count: 2500)
        paged.classifyReply(paged.result!)
        try require(paged.status == .succeeded && paged.failure == nil, "normal reply stays succeeded")
        let p0 = paged.page(offset: 0)
        let p1 = paged.page(offset: 2000)
        try require(
            (p0["result"] as? String)?.count == 2000 && p0["next_offset"] as? Int == 2000
                && (p1["result"] as? String)?.count == 500 && p1["next_offset"] == nil,
            "AgentLaunch.page paginates at 2000 scalars")

        try require(AgentHub.failureCode(CancellationError()) == "cancelled", "CancellationError code")
        try require(AgentHub.failureCode(WorkIssue.notInstalled) == "not_installed", "notInstalled code")
        try require(AgentHub.failureCode(WorkIssue.timeout) == "timeout", "timeout code")
        try require(AgentHub.failureCode(WorkIssue.authorization) == "authorization", "authorization code")
        try require(AgentHub.failureCode(WorkIssue.contentRestricted) == "content_restricted", "contentRestricted code")
        print("PASS reply classification (needs_input / draft_only), paging and failure codes")
    }

    // MARK: - Helper to build an isolated store + active chat

    private static func makeFixture(_ base: URL) throws -> (JarvisStore, MemoryStore, URL, URL, ChatLog, Entry) {
        let fm = FileManager.default
        let storeRoot = base.appendingPathComponent("store", isDirectory: true)
        let desk = storeRoot.appendingPathComponent("desktop", isDirectory: true)
        let memDir = storeRoot.appendingPathComponent("memory", isDirectory: true)
        let workspace = base.appendingPathComponent("project", isDirectory: true)
        for dir in [desk, memDir, workspace] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let suite = "jarvis.agent.dispatch." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let app = JarvisStore(dataFolder: desk, sidebarDefaults: defaults)
        let memory = MemoryStore(folder: memDir)
        app.assistantLibrary = memory
        app.homeAccess = .full
        app.account = WorkAccount(signedIn: true)
        app.chatInput.folder = workspace
        app.chatInput.agent = .codex
        let question = Entry(user: true, text: "Parallel investment research")
        let chat = ChatLog(entries: [question])
        app.desk.chats = [chat]
        app.openChat(chat.id)
        app.homeRuns[chat.id] = .init()
        return (app, memory, storeRoot, workspace, chat, question)
    }

    // MARK: - 3. Concurrent Spawning (max 3), 4th Blocked & Idempotency

    static func checkConcurrentAndIdempotency(root: URL) async throws {
        let (app, _, _, workspace, chat, question) = try makeFixture(root.appendingPathComponent("concurrent"))
        defer { app.agentHub.executor = nil; app.homeRuns.removeAll() }

        final class GateBox {
            var waiters: [CheckedContinuation<Void, Error>] = []
            var peak = 0
            var active = 0
            func releaseAll() {
                let all = waiters
                waiters.removeAll()
                for c in all { c.resume() }
            }
        }
        let gate = GateBox()
        app.agentHub.executor = { prompt, agent, _, _, _, emit in
            gate.active += 1
            gate.peak = max(gate.peak, gate.active)
            emit("working on \(agent.rawValue)")
            defer { gate.active -= 1 }
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                gate.waiters.append(c)
            }
            let tail = prompt.components(separatedBy: "\nAssignment:\n").last ?? prompt
            return ("DONE:" + tail, nil)
        }

        let chain = AgentChain(chat: chat.id, question: question.id, app: app)
        app.homeRuns[chat.id]?.chain = chain
        defer { app.homeRuns[chat.id]?.chain = nil }
        try require(chain.accepts(app), "chain accepts active full-access chat")

        let args1: [String: Any] = [
            "task": "Task One", "directory": workspace.path, "request_id": "req-1", "memory_scope": "off",
        ]
        let args2: [String: Any] = [
            "task": "Task Two", "directory": workspace.path, "request_id": "req-2", "memory_scope": "off",
        ]
        let args3: [String: Any] = [
            "task": "Task Three", "directory": workspace.path, "request_id": "req-3", "memory_scope": "off",
        ]
        let r1 = try chain.invoke("agent_spawn", arguments: args1, app: app)
        let r2 = try chain.invoke("agent_spawn", arguments: args2, app: app)
        let r3 = try chain.invoke("agent_spawn", arguments: args3, app: app)
        guard let id1 = r1["id"] as? String, let id2 = r2["id"] as? String, let id3 = r3["id"] as? String else {
            throw CheckFailure(message: "missing launch IDs: \(r1), \(r2), \(r3)")
        }
        try require(
            Set([id1, id2, id3]).count == 3
                && [r1, r2, r3].allSatisfy { $0["status"] as? String == "running" },
            "3 agents spawned in parallel")
        try require(
            chain.hasAgents && chain.totalSpawned == 3
                && app.agentHub.busy && app.agentHub.activeRuns(for: chat.id).count == 3,
            "hub tracks 3 active runs")

        // Idempotent replay with same request_id + same args returns same launch.
        let replay = try chain.invoke("agent_spawn", arguments: args1, app: app)
        try require(
            replay["id"] as? String == id1 && replay["replayed"] as? Bool == true
                && replay["error"] == nil && chain.totalSpawned == 3,
            "idempotent request_id replay returns same launch")

        // Same request_id with different args returns request_id_conflict.
        let conflict = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "Different Task", "directory": workspace.path, "request_id": "req-1", "memory_scope": "off"],
            app: app)
        try require(conflict["error"] as? String == "request_id_conflict", "conflicting request_id rejected")

        // 4th concurrent spawn is blocked.
        let fourth = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "Task Four", "directory": workspace.path, "request_id": "req-4", "memory_scope": "off"],
            app: app)
        try require(
            fourth["error"] as? String == "parallel_limit" && fourth["id"] == nil
                && chain.totalSpawned == 3 && app.agentHub.activeRuns(for: chat.id).count == 3,
            "4th concurrent spawn blocked with parallel_limit")

        // Status lookup works while running.
        let status1 = try chain.invoke("agent_status", arguments: ["id": id1], app: app)
        try require(status1["id"] as? String == id1 && status1["status"] as? String == "running", "agent_status running")

        try await wait("all 3 executors active") { gate.waiters.count == 3 }
        try require(gate.peak == 3, "true concurrent execution reached 3")
        guard let uuid1 = UUID(uuidString: id1), let uuid2 = UUID(uuidString: id2), let uuid3 = UUID(uuidString: id3) else {
            throw CheckFailure(message: "invalid launch UUIDs")
        }
        try await wait("AgentHub.live.text populated") { app.agentHub.live.text[uuid1] == "working on codex" }
        try require(
            Set(app.activeDisplayAgentRuns(for: chat.id).map(\.id)) == [uuid1, uuid2, uuid3],
            "activeDisplayAgentRuns exposes all 3 live runs")
        gate.releaseAll()

        let json = try await chain.collect()
        guard let json,
            let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
        else {
            throw CheckFailure(message: "collect returned invalid JSON")
        }
        let results = Set(rows.compactMap { $0["result"] as? String })
        try require(
            rows.count == 3
                && rows.allSatisfy { $0["status"] as? String == "succeeded" }
                && results == ["DONE:Task One", "DONE:Task Two", "DONE:Task Three"]
                && chain.round == 2 && !app.agentHub.busy,
            "collect returned all 3 results and advanced round")
        // Completed runs stay visible in activeDisplayAgentRuns until consumed via takeUnattachedReceipts().
        try require(
            Set(app.activeDisplayAgentRuns(for: chat.id).map(\.id)) == [uuid1, uuid2, uuid3],
            "activeDisplayAgentRuns retains completed runs before receipt attachment")
        let firstTake = chain.takeUnattachedReceipts()
        let secondTake = chain.takeUnattachedReceipts()
        try require(
            Set(firstTake) == [uuid1, uuid2, uuid3] && firstTake.count == 3 && secondTake.isEmpty,
            "takeUnattachedReceipts returns each ticket once with zero duplicates")
        try require(app.activeDisplayAgentRuns(for: chat.id).isEmpty, "activeDisplayAgentRuns clears once receipts attach")
        print("PASS 3 concurrent spawns, 4th blocked, request_id replay/conflict, live stream, receipts and collect")
    }

    static func checkActiveReceipts(root: URL) async throws {
        let (app, _, _, _, chat, question) = try makeFixture(root.appendingPathComponent("active-receipts"))
        defer { app.cancelAllChats() }
        app.agentHub.executor = { _, _, _, _, _, _ in ("Done", nil) }
        let first = AgentChain(chat: chat.id, question: question.id, app: app)
        app.homeRuns[chat.id]?.chain = first
        let args = ["task": "A", "request_id": "original", "memory_scope": "off"]
        let result = try first.invoke("agent_spawn", arguments: args, app: app)
        guard let id = (result["id"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw CheckFailure(message: "missing active receipt")
        }
        try await wait("A completed") { !app.agentHub.busy }

        // A's child is done, but A may still retry or collect it. Fill the
        // shared history with real completed turns in a different chat.
        let other = ChatLog()
        app.desk.chats.append(other)
        func runOther(_ n: Int) async throws {
            let row = Entry(user: true, text: "B \(n)")
            app.desk.chats[1].entries.append(row)
            let chain = AgentChain(chat: other.id, question: row.id, app: app)
            app.homeRuns[other.id] = .init()
            app.homeRuns[other.id]?.chain = chain
            defer { chain.abandon(); app.homeRuns[other.id] = nil }
            _ = try chain.invoke("agent_spawn", arguments: ["task": row.text, "memory_scope": "off"], app: app)
            let reply = try await chain.collect()
            try require(reply?.contains("Done") == true, "B completed")
        }
        for n in 1...64 { try await runOther(n) }
        let reloaded = JarvisStore(dataFolder: app.home)
        try require(reloaded.agentHub.runs(ids: [id]).first?.result == "Done", "A receipt survives history pressure")
        let retry = try first.invoke("agent_spawn", arguments: args, app: app)
        try require(retry["id"] as? String == id.uuidString && retry["replayed"] as? Bool == true
                    && first.totalSpawned == 1, "A reuses the original result")
        _ = try await first.collect()
        try require(first.takeUnattachedReceipts() == [id], "A receives its original task once")
        first.abandon()
        try await runOther(65)
        try require(app.agentHub.launches.count == 64 && app.agentHub.runs(ids: [id]).isEmpty
                    && app.desk.agentRuns?.count == 64, "normal history eviction resumes after A finishes")
        print("PASS in-flight requests retain receipts across other chats and release them on completion")
    }

    // MARK: - 4. Security Boundaries, WorkMemoryGrant & Follow-up Round Bounds

    static func checkSecurityAndMemoryBoundaries(home: URL, root: URL) async throws {
        let fm = FileManager.default
        let base = root.appendingPathComponent("security")
        let (app, library, storeRoot, workspace, chat, question) = try makeFixture(base)
        defer { app.agentHub.executor = nil; app.homeRuns.removeAll() }

        // Ensure sensitive directories exist inside the isolated HOME so the test exercises
        // the denied-directory fence rather than a missing-folder check.
        let libraryDir = home.appendingPathComponent("Library", isDirectory: true)
        let keychains = home.appendingPathComponent("Library/Keychains", isDirectory: true)
        let mailDir = home.appendingPathComponent("Library/Mail", isDirectory: true)
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let sshDir = home.appendingPathComponent(".ssh", isDirectory: true)
        let storeWorkspace = storeRoot.appendingPathComponent("Workspace", isDirectory: true)
        let hiddenChild = workspace.appendingPathComponent(".hidden", isDirectory: true)
        let subA = workspace.appendingPathComponent("subA", isDirectory: true)
        let subB = workspace.appendingPathComponent("subB", isDirectory: true)
        for dir in [libraryDir, keychains, mailDir, appSupport, sshDir, storeWorkspace, hiddenChild, subA, subB] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // WorkSourceScope rolling window & key-order-independent fingerprint checks.
        let day = Calendar.current.startOfDay(for: Date())
        let iso = ISO8601DateFormatter()
        func window(_ delay: Int, _ skip: [String], _ custom: Bool = false) -> [String: Any] {
            let start = Calendar.current.date(byAdding: .day, value: custom ? -3 : -6, to: day)!
            return WorkSourceScope.dreamOptions(
                ["start": iso.string(from: start), "end": iso.string(from: day.addingTimeInterval(Double(delay))), "exclude": skip],
                source: "usage")
        }
        let initialWindow = window(50, ["A"])
        try require(NSDictionary(dictionary: initialWindow).isEqual(to: window(900, ["A"])), "rolling window stable")
        try require(!NSDictionary(dictionary: initialWindow).isEqual(to: window(900, ["B"])), "exclusion change distinct")
        try require(!NSDictionary(dictionary: initialWindow).isEqual(to: window(900, ["A"], true)), "custom range distinct")

        let feishuDir = storeRoot.appendingPathComponent("feishu", isDirectory: true)
        try fm.createDirectory(at: feishuDir, withIntermediateDirectories: true)
        let scopeFile = feishuDir.appendingPathComponent("settings.json")
        try Data(#"{"user":"sample-only","include":["first"]}"#.utf8).write(to: scopeFile)
        let snap1 = WorkSourceScope.snapshot(["feishu"], root: storeRoot)["feishu"]
        try Data(#"{"include":["first"],"user":"sample-only"}"#.utf8).write(to: scopeFile)
        try require(snap1?.count == 1 && snap1 == WorkSourceScope.snapshot(["feishu"], root: storeRoot)["feishu"], "key-order independent snapshot")
        try require(snap1?.account.contains("sample-only") == false, "account hashed in snapshot")
        try Data(#"{"user":"sample-only","include":["changed"]}"#.utf8).write(to: scopeFile)
        try require(snap1 != WorkSourceScope.snapshot(["feishu"], root: storeRoot)["feishu"], "same-count value change detected")

        // Memory scope & grant checks: private, frozen, life, mixed, disabled, revocation.
        func sample(_ text: String, _ domain: String?, _ category: MemoryCategory = .knowledge) -> MemoryRecord {
            MemoryRecord(title: text, body: text, category: category, memoryDomain: domain)
        }
        let workRec = sample("engineering-thesis", "work")
        let lifeRec = sample("weekend-hobby", "life")
        let mixedRec = sample("mixed-notes", "mixed", .people)
        var privateRec = sample("top-secret-private", "work")
        privateRec.isPrivate = true
        var frozenRec = sample("archived-frozen", "work")
        frozenRec.frozenAt = Date()
        let unclassified = sample("unclassified-note", nil)
        var disabled = sample("disabled-source", "work")
        disabled.evidenceTrail = ["disabled#" + String(repeating: "a", count: 24)]
        try require(
            library.commitConsolidation([workRec, lifeRec, mixedRec, unclassified, frozenRec, privateRec, disabled]),
            "seed test memory library")

        let owner = UUID()
        let turn = UUID()
        let workGrant = WorkMemoryGrant(app, scope: .standard, owner: owner, turn: turn)
        let workHits = await workGrant.search("", "", "", owner: owner, turn: turn)
        try require(
            workHits.contains("engineering-thesis")
                && !["mixed-notes", "weekend-hobby", "top-secret-private", "archived-frozen", "unclassified-note", "disabled-source"]
                    .contains(where: workHits.contains),
            "work grant returns only active non-private work records")

        let combinedGrant = WorkMemoryGrant(app, scope: .init(mode: .combined), owner: owner, turn: turn)
        let combinedHits = await combinedGrant.search("", "", "", owner: owner, turn: turn)
        try require(
            combinedHits.contains("engineering-thesis") && combinedHits.contains("weekend-hobby")
                && combinedHits.contains("mixed-notes")
                && !combinedHits.contains("top-secret-private") && !combinedHits.contains("archived-frozen"),
            "combined grant blocks private and frozen memories")

        let offGrant = WorkMemoryGrant(app, scope: .init(mode: .off), owner: owner, turn: turn)
        try require(
            await offGrant.search("", "engineering", "", owner: owner, turn: turn) == "Memory access unavailable in this grant",
            "off grant denies search")
        let wrongOwner = await workGrant.search("", "", "", owner: UUID(), turn: turn)
        let wrongTurn = await workGrant.search("", "", "", owner: owner, turn: UUID())
        try require(
            !wrongOwner.contains("engineering-thesis") && !wrongTurn.contains("engineering-thesis"),
            "wrong owner or turn rejected")

        let selA = WorkMemoryScope(mode: .selected, sources: ["first", "second"])
        let selB = WorkMemoryScope(mode: .selected, sources: ["second", "third"])
        try require(selA.bounded(by: selB) == .init(mode: .selected, sources: ["second"]), "selected intersection")
        try require(selA.bounded(by: .standard).mode == .off, "disjoint selected bounded by work is off")
        try require(WorkMemoryScope(mode: .combined).bounded(by: .standard).mode == .work, "combined bounded by work is work")

        app.homeAccess = .selected
        let revokedHits = await workGrant.search("", "", "", owner: owner, turn: turn)
        try require(!revokedHits.contains("engineering-thesis"), "revoked homeAccess blocks grant")
        try require(!app.hasPendingChats, "narrowing homeAccess cancels active pending turn")
        app.homeAccess = .full
        app.homeRuns[chat.id] = .init()

        // Verify Seatbelt isolation blocks direct read of memory/library-v1.json.
        let libPath = storeRoot.appendingPathComponent("memory/library-v1.json")
        try require(fm.isReadableFile(atPath: libPath.path), "library fixture exists")
        let sb = Process()
        sb.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        sb.arguments = [
            "-D", "JARVIS_STORE=" + WorkChildIsolation.canonical(storeRoot),
            "-p", WorkChildIsolation.profile, "/bin/cat", libPath.path,
        ]
        sb.standardOutput = FileHandle.nullDevice
        sb.standardError = FileHandle.nullDevice
        try sb.run()
        sb.waitUntilExit()
        try require(sb.terminationStatus != 0, "WorkChildIsolation blocks direct store read")

        // Denied directories & follow-up round bounds through AgentChain.
        var capturedGrantHits: String?
        app.agentHub.executor = { _, _, _, _, grant, _ in
            if let grant {
                capturedGrantHits = await grant.search("", "", "", owner: grant.owner, turn: grant.turn)
            }
            return ("BOUNDED_OK", nil)
        }
        let chain = AgentChain(chat: chat.id, question: question.id, app: app)

        for badDir in [
            "/",
            "/etc",
            libraryDir.path,
            keychains.path,
            mailDir.path,
            appSupport.path,
            sshDir.path,
            hiddenChild.path,
            app.home.path,
            storeRoot.appendingPathComponent("memory").path,
            base.appendingPathComponent("does-not-exist").path,
        ] {
            try require(
                !AgentChain.isPermittedDirectory(URL(fileURLWithPath: badDir, isDirectory: true), homeRoot: app.home),
                "isPermittedDirectory rejects: \(badDir)")
            let denied = try chain.invoke(
                "agent_spawn",
                arguments: ["task": "Probe denied directory", "directory": badDir, "memory_scope": "off"],
                app: app)
            try require(denied["error"] as? String == "invalid_directory", "denied directory rejected: \(badDir)")
        }
        try require(
            AgentChain.isPermittedDirectory(storeWorkspace, homeRoot: app.home)
                && AgentChain.isPermittedDirectory(workspace, homeRoot: app.home),
            "canonical <store>/Workspace and temp workspace are permitted")

        // Round 1 in subA with codex + work memory scope + workspace access.
        let round1 = try chain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Round 1 research",
                "agent": "codex",
                "directory": subA.path,
                "access": "workspace",
                "memory_scope": "work",
                "request_id": "sec-r1",
            ],
            app: app)
        try require(round1["status"] as? String == "running", "round 1 spawn accepted")
        let r1JSON = try await chain.collect()
        try require(r1JSON != nil && chain.round == 2, "round 1 collected")
        try require(
            capturedGrantHits?.contains("engineering-thesis") == true
                && capturedGrantHits?.contains("top-secret-private") == false
                && capturedGrantHits?.contains("archived-frozen") == false,
            "spawned agent grant never leaks private or frozen memory")

        // Round 2: cannot escalate memory scope (work -> combined).
        let escalateMemory = try chain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Escalate memory",
                "agent": "codex",
                "directory": subA.path,
                "access": "workspace",
                "memory_scope": "combined",
                "request_id": "sec-r2-mem",
            ],
            app: app)
        try require(escalateMemory["error"] as? String == "outside_memory_grant", "round 2 memory escalation blocked")

        // Round 2: cannot escalate access (workspace -> full).
        let escalateAccess = try chain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Escalate access",
                "agent": "codex",
                "directory": subA.path,
                "access": "full",
                "memory_scope": "work",
                "request_id": "sec-r2-access",
            ],
            app: app)
        try require(escalateAccess["error"] as? String == "outside_access_grant", "round 2 access escalation blocked")

        // Round 2: cannot widen directory to parent or sibling.
        for widerDir in [workspace.path, subB.path] {
            let widen = try chain.invoke(
                "agent_spawn",
                arguments: [
                    "task": "Widen directory",
                    "agent": "codex",
                    "directory": widerDir,
                    "access": "workspace",
                    "memory_scope": "work",
                    "request_id": "sec-r2-dir-\(URL(fileURLWithPath: widerDir).lastPathComponent)",
                ],
                app: app)
            try require(widen["error"] as? String == "outside_initial_plan", "round 2 directory widening blocked: \(widerDir)")
        }

        // Round 2: cannot switch to unapproved provider.
        let unapprovedProvider = try chain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Switch provider",
                "agent": "claude",
                "directory": subA.path,
                "access": "restricted",
                "memory_scope": "off",
                "request_id": "sec-r2-provider",
            ],
            app: app)
        try require(unapprovedProvider["error"] as? String == "outside_initial_plan", "round 2 unapproved provider blocked")

        // Round 2: valid narrowed follow-up succeeds.
        let validFollowUp = try chain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Narrowed follow-up",
                "agent": "codex",
                "directory": subA.path,
                "access": "restricted",
                "memory_scope": "off",
                "request_id": "sec-r2-ok",
            ],
            app: app)
        try require(validFollowUp["status"] as? String == "running", "valid round 2 narrowed follow-up accepted")
        let r2JSON = try await chain.collect()
        guard let r2JSON,
            let r2Rows = try JSONSerialization.jsonObject(with: Data(r2JSON.utf8)) as? [[String: Any]]
        else { throw CheckFailure(message: "missing round 2 JSON") }
        try require(
            r2Rows.count == 2
                && r2Rows.contains { $0["earlier_round"] as? Bool == false && $0["round"] as? Int == 2 }
                && r2Rows.contains { $0["earlier_round"] as? Bool == true && $0["round"] as? Int == 1 },
            "round 2 collect includes current and earlier rounds")

        // Paired Round 2+ bounds: mixing Agent 1's access (.full) with Agent 2's memory (.combined) must be blocked.
        let pairedChain = AgentChain(chat: chat.id, question: question.id, app: app)
        let pair1 = try pairedChain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Full access without memory",
                "agent": "codex",
                "directory": subA.path,
                "access": "full",
                "memory_scope": "off",
                "request_id": "pair-1",
            ],
            app: app)
        let pair2 = try pairedChain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Restricted access with combined memory",
                "agent": "codex",
                "directory": subA.path,
                "access": "restricted",
                "memory_scope": "combined",
                "request_id": "pair-2",
            ],
            app: app)
        try require(pair1["status"] as? String == "running" && pair2["status"] as? String == "running", "paired round 1 spawns")
        _ = try await pairedChain.collect()
        let mixedCombo = try pairedChain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Illegal cross-product full + combined",
                "agent": "codex",
                "directory": subA.path,
                "access": "full",
                "memory_scope": "combined",
                "request_id": "pair-mix",
            ],
            app: app)
        let mixedError = mixedCombo["error"] as? String ?? ""
        try require(
            mixedError == "outside_initial_plan" || mixedError == "outside_memory_grant" || mixedError == "outside_access_grant",
            "paired round 2 rejects cross-product (full + combined): \(mixedCombo)")
        let validPair1 = try pairedChain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Valid narrowed from pair-1",
                "agent": "codex",
                "directory": subA.path,
                "access": "workspace",
                "memory_scope": "off",
                "request_id": "pair-ok-1",
            ],
            app: app)
        let validPair2 = try pairedChain.invoke(
            "agent_spawn",
            arguments: [
                "task": "Valid narrowed from pair-2",
                "agent": "codex",
                "directory": subA.path,
                "access": "restricted",
                "memory_scope": "work",
                "request_id": "pair-ok-2",
            ],
            app: app)
        try require(
            validPair1["status"] as? String == "running" && validPair2["status"] as? String == "running",
            "paired round 2 accepts valid narrowed bounds from each round-1 grant")
        _ = try await pairedChain.collect()
        print("PASS denied directories, WorkMemoryGrant isolation, Seatbelt check, and paired round-2 bounds")
    }

    // MARK: - 4b. Live AgentMemoryChannel MCP Stdio & Live AssistantChannel.serve

    static func checkLiveChannels(home: URL, root: URL) async throws {
        let fm = FileManager.default
        let base = root.appendingPathComponent("live-channels")
        let (app, library, storeRoot, workspace, chat, question) = try makeFixture(base)
        defer { app.agentHub.executor = nil; app.homeRuns.removeAll() }

        let workRec = MemoryRecord(title: "live-work-memo", body: "Alpha thesis Q4", category: .knowledge, memoryDomain: "work")
        var privateRec = MemoryRecord(title: "live-private-secret", body: "Private LP note", category: .knowledge, memoryDomain: "work")
        privateRec.isPrivate = true
        var frozenRec = MemoryRecord(title: "live-frozen-memo", body: "Old archived thesis", category: .knowledge, memoryDomain: "work")
        frozenRec.frozenAt = Date()
        let lifeRec = MemoryRecord(title: "live-life-note", body: "Weekend dinner", category: .knowledge, memoryDomain: "life")
        try require(library.commitConsolidation([workRec, privateRec, frozenRec, lifeRec]), "seed live channel memory")

        let grant = WorkMemoryGrant(app, scope: .standard, owner: chat.id, turn: UUID())
        let memChannel = AgentMemoryChannel(root: storeRoot, id: UUID())
        try memChannel.open()
        defer { memChannel.close() }
        let memServer = Task { @MainActor in
            await memChannel.serve(grant: grant) { !Task.isCancelled }
        }
        defer { memServer.cancel() }

        // Malformed .request files must be deleted cleanly by AgentMemoryChannel.serve.
        let malformed = memChannel.directory.appendingPathComponent(UUID().uuidString + ".request")
        try Data("{not-valid-json".utf8).write(to: malformed, options: .atomic)
        try await wait("malformed AgentMemoryChannel request deleted") { !fm.fileExists(atPath: malformed.path) }

        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let tmpDir = fm.temporaryDirectory
        let runMCP: @Sendable ([String], Data) throws -> (Int32, Data) = { extraArgs, payload in
            let proc = Process()
            proc.executableURL = executable
            proc.arguments = ["--memory-mcp"] + extraArgs + ["--memory-root=" + storeRoot.path]
            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            proc.standardInput = stdinPipe
            proc.standardOutput = stdoutPipe
            proc.standardError = FileHandle.nullDevice
            proc.environment = [
                "HOME": home.path,
                "CFFIXED_USER_HOME": home.path,
                "TMPDIR": tmpDir.path,
            ]
            try proc.run()
            if !payload.isEmpty { stdinPipe.fileHandleForWriting.write(payload) }
            try? stdinPipe.fileHandleForWriting.close()
            let out = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, out)
        }

        let rpcRequests: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
            [
                "jsonrpc": "2.0", "id": 3, "method": "tools/call",
                "params": ["name": "agent_memory_search", "arguments": ["target": "", "query": "", "offset": ""]],
            ],
        ]
        var rpcPayload = Data()
        for req in rpcRequests {
            rpcPayload.append(try JSONSerialization.data(withJSONObject: req))
            rpcPayload.append(10)
        }
        let encodedPayload = rpcPayload
        let (status, outData) = try await Task.detached {
            try runMCP(["--agent-memory-channel=" + memChannel.id.uuidString], encodedPayload)
        }.value
        let replies = String(decoding: outData, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        try require(status == 0 && replies.count == 3, "AgentMemoryChannel stdio MCP exited cleanly with 3 replies")
        let listedTools = ((replies[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]])?
            .compactMap { $0["name"] as? String } ?? []
        try require(listedTools == ["agent_memory_search"], "agent memory channel exposes ONLY agent_memory_search")
        let callResult = replies[2]["result"] as? [String: Any]
        let callText = ((callResult?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        try require(
            callResult?["isError"] as? Bool == false
                && callText.contains("live-work-memo")
                && !callText.contains("live-private-secret")
                && !callText.contains("live-frozen-memo")
                && !callText.contains("live-life-note"),
            "agent_memory_search returns active work memory and excludes private/frozen/life")

        // Invalid flag combinations must exit with EX_USAGE (64).
        for badFlags in [
            ["--agent-memory-channel=" + memChannel.id.uuidString, "--include-private"],
            ["--agent-memory-channel=" + memChannel.id.uuidString, "--sources=feishu"],
            ["--agent-final"],
        ] {
            let (code, _) = try await Task.detached { try runMCP(badFlags, Data()) }.value
            try require(code == 64, "invalid MCP flag combo exits 64: \(badFlags)")
        }

        // Live AssistantChannel.serve with active AgentChain: round-1 spawn/status works, round-2 blocks non-agent tools.
        app.agentHub.executor = { _, _, _, _, _, _ in ("CHANNEL_OK", nil) }
        let chain = AgentChain(chat: chat.id, question: question.id, app: app)
        let channel = AssistantChannel(root: storeRoot, id: UUID())
        try channel.open()
        defer { channel.close() }
        let server = Task { @MainActor in
            await channel.serve(app: app, memories: library, chain: chain) { !Task.isCancelled }
        }
        defer { server.cancel() }

        let spawned = try await Task.detached {
            try channel.call("agent_spawn", [
                "task": "Live channel spawn",
                "directory": workspace.path,
                "request_id": "chan-1",
                "memory_scope": "off",
            ])
        }.value
        guard let runID = spawned["id"] as? String, spawned["status"] as? String == "running" else {
            throw CheckFailure(message: "live AssistantChannel agent_spawn failed: \(spawned)")
        }
        let checked = try await Task.detached {
            try channel.call("agent_status", ["id": runID])
        }.value
        try require(checked["id"] as? String == runID, "live AssistantChannel agent_status returned ticket")

        _ = try await chain.collect()
        try require(chain.round == 2, "live chain advanced to round 2")
        let blockedTodo = try await Task.detached {
            try channel.call("todo_create", ["text": "Must not run in callback"])
        }.value
        let blockedSearch = try await Task.detached {
            try channel.call("file_search", ["directory": workspace.path, "query": "a"])
        }.value
        try require(
            blockedTodo["error"] as? String == "outside_agent_callback"
                && blockedSearch["error"] as? String == "outside_agent_callback",
            "AssistantChannel.serve rejects non-agent tools during callback rounds")
        print("PASS live AgentMemoryChannel MCP stdio, invalid flag exits (64), and AssistantChannel.serve round-2 fence")
    }

    // MARK: - 5. Cancellation & Chain Abandon

    static func checkCancellationAndAbandon(root: URL) async throws {
        let (app, _, _, workspace, chat, question) = try makeFixture(root.appendingPathComponent("cancel"))
        defer { app.agentHub.executor = nil; app.homeRuns.removeAll() }

        app.agentHub.executor = { _, _, _, _, _, _ in
            try await Task.sleep(for: .seconds(30))
            return ("SHOULD_NOT_FINISH", nil)
        }
        let chain = AgentChain(chat: chat.id, question: question.id, app: app)
        let a = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "Slow A", "directory": workspace.path, "request_id": "c-1", "memory_scope": "off"],
            app: app)
        let b = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "Slow B", "directory": workspace.path, "request_id": "c-2", "memory_scope": "off"],
            app: app)
        guard let idA = (a["id"] as? String).flatMap(UUID.init(uuidString:)),
            let idB = (b["id"] as? String).flatMap(UUID.init(uuidString:))
        else { throw CheckFailure(message: "missing cancel IDs") }

        app.agentHub.cancel(id: idA)
        try await wait("agent A cancelled") {
            app.agentHub.runs(ids: [idA]).first?.status == .cancelled
        }
        try require(app.agentHub.runs(ids: [idB]).first?.status == .running, "agent B still running after cancel(idA)")
        try require(chain.cancelled, "chain records cancellation")

        chain.abandon()
        try await wait("agent B cancelled by abandon") {
            !app.agentHub.busy && app.agentHub.runs(ids: [idB]).first?.status == .cancelled
        }
        try require(!chain.accepts(app), "abandoned chain no longer accepts requests")
        let afterAbandon = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "Late spawn", "directory": workspace.path, "request_id": "c-3", "memory_scope": "off"],
            app: app)
        try require(afterAbandon["error"] as? String == "request_inactive", "spawn blocked after abandon")
        print("PASS cancel(id:) and chain.abandon() cleanly cancel active agents")
    }

    // MARK: - 6. Persistence to desk.agentRuns & Restart Recovery

    static func checkPersistenceAndRestartRecovery(root: URL) async throws {
        let base = root.appendingPathComponent("persist")
        let (app, _, _, workspace, chat, question) = try makeFixture(base)
        defer { app.agentHub.executor = nil; app.homeRuns.removeAll() }

        app.agentHub.executor = { prompt, _, _, _, _, _ in
            let body = prompt.components(separatedBy: "\nAssignment:\n").last ?? prompt
            return ("RESULT:" + body, nil)
        }
        let chain = AgentChain(chat: chat.id, question: question.id, app: app)
        let r1 = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "First pass", "directory": workspace.path, "request_id": "p-1", "memory_scope": "off"],
            app: app)
        guard let id1 = (r1["id"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw CheckFailure(message: "missing p-1 id")
        }
        _ = try await chain.collect()

        let r2 = try chain.invoke(
            "agent_spawn",
            arguments: ["task": "Second pass", "directory": workspace.path, "request_id": "p-2", "memory_scope": "off"],
            app: app)
        guard let id2 = (r2["id"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw CheckFailure(message: "missing p-2 id")
        }
        _ = try await chain.collect()

        try require(
            Set(app.desk.agentRuns?.map(\.id) ?? []) == [id1, id2],
            "both multi-round runs persisted to desk.agentRuns")

        // Authorization failure marks denyContinuation and keeps receipt available via takeAllUnattachedReceipts().
        app.agentHub.executor = { _, _, _, _, _, _ in throw WorkIssue.authorization }
        let denyChain = AgentChain(chat: chat.id, question: question.id, app: app)
        let deniedSpawn = try denyChain.invoke(
            "agent_spawn",
            arguments: ["task": "Unauthorized provider call", "directory": workspace.path, "request_id": "p-auth", "memory_scope": "off"],
            app: app)
        guard let authID = (deniedSpawn["id"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw CheckFailure(message: "missing p-auth id")
        }
        _ = try await denyChain.collect()
        try require(
            denyChain.denyContinuation
                && denyChain.takeAllUnattachedReceipts() == [authID]
                && denyChain.takeAllUnattachedReceipts().isEmpty,
            "authorization failure sets denyContinuation and exposes unattached receipt once")

        // Reload fresh JarvisStore -> restores completed runs.
        let reopened = JarvisStore(dataFolder: app.home)
        try require(
            !reopened.storageProblem
                && Set(reopened.agentHub.runs(for: chat.id).map(\.id)) == [id1, id2, authID]
                && reopened.agentHub.runs(ids: [id1, id2]).allSatisfy { $0.status == .succeeded },
            "fresh JarvisStore restores completed agent runs")

        // Simulate crash while an agent was still `.running` on disk.
        let stuck = AgentLaunch(
            id: UUID(),
            parent: UUID(),
            chat: chat.id,
            profile: StableDigest.profileID(app.home),
            question: question.id,
            round: 1,
            request: "stuck-before-crash",
            signature: StableDigest.hash(["stuck"]),
            provider: WorkAgent.codex.rawValue,
            directory: workspace,
            level: WorkAccess.full.rawValue,
            text: "In-flight when process terminated",
            status: .running,
            memoryScope: .init(mode: .off)
        )
        var desk = app.desk
        desk.agentRuns = (desk.agentRuns ?? []) + [stuck]
        let deskFile = app.home.appendingPathComponent("desk-v1.json")
        try JSONEncoder().encode(desk).write(to: deskFile, options: .atomic)

        let recovered = JarvisStore(dataFolder: app.home)
        let recoveredStuck = recovered.agentHub.runs(ids: [stuck.id]).first
        try require(
            !recovered.storageProblem
                && !recovered.agentHub.busy
                && recoveredStuck?.status == .failed
                && recoveredStuck?.failure == "unconfirmed_after_restart",
            "running agent on disk recovers as failed/unconfirmed_after_restart")

        // Deleting the chat clears its persisted and live agent runs.
        recovered.removeChat(chat.id)
        try require(
            recovered.agentHub.runs(for: chat.id).isEmpty
                && (recovered.desk.agentRuns ?? []).filter { $0.chat == chat.id }.isEmpty,
            "removeChat cleans up agentRuns and AgentHub")
        print("PASS multi-round persistence to desk.agentRuns, restart recovery and removeChat cleanup")
    }

    // MARK: - 7. Legacy desk-v1.json & todo-schedules-v1.json Migration

    static func checkLegacyMigration(root: URL) async throws {
        let fm = FileManager.default
        let deskDir = root.appendingPathComponent("legacy/desktop", isDirectory: true)
        try fm.createDirectory(at: deskDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let chatID = UUID()
        let entryID = UUID()
        let folderID = UUID()
        let legacyWorkMemberID = UUID()
        let legacyReceiptID = UUID()
        let todoID = UUID()

        let legacyDeskJSON: [String: Any] = [
            "chats": [
                [
                    "id": chatID.uuidString,
                    "customTitle": "Legacy Investment Memo",
                    "peerGroup": ["id": UUID().uuidString, "name": "Old Multi-Agent Group"],
                    "entries": [
                        [
                            "id": entryID.uuidString,
                            "user": false,
                            "text": "Historical analysis reply",
                            "time": 0,
                            "contextCount": 1,
                            "peer": ["name": "Worker A", "agent": "codex"],
                            "workReceipts": [legacyReceiptID.uuidString],
                        ] as [String: Any]
                    ],
                ] as [String: Any]
            ],
            "chatFolders": [
                [
                    "id": folderID.uuidString,
                    "name": "Legacy Folder",
                    "members": [
                        ["home": ["_0": chatID.uuidString]],
                        ["work": ["_0": legacyWorkMemberID.uuidString]],
                    ],
                ] as [String: Any]
            ],
            "dispatchReceipts": [
                [
                    "id": legacyReceiptID.uuidString,
                    "provider": "codex",
                    "text": "Retired work launch",
                ]
            ],
            "dispatchTitles": [
                legacyReceiptID.uuidString: "Retired Dispatch Title"
            ],
            "todos": [
                [
                    "id": todoID.uuidString,
                    "text": "Preserved legacy to-do",
                    "priority": true,
                    "created": 0,
                ] as [String: Any]
            ],
            "notes": [:] as [String: String],
        ]
        let deskData = try JSONSerialization.data(withJSONObject: legacyDeskJSON)
        try deskData.write(to: deskDir.appendingPathComponent("desk-v1.json"), options: .atomic)

        let store = JarvisStore(dataFolder: deskDir)
        try require(!store.storageProblem, "legacy desk-v1.json decodes without storageProblem")
        try require(
            store.desk.chats.count == 1
                && store.desk.chats[0].id == chatID
                && store.desk.chats[0].customTitle == "Legacy Investment Memo"
                && store.desk.chats[0].entries.first?.text == "Historical analysis reply",
            "legacy chat and entry decoded cleanly")
        try require(store.desk.todos.first?.id == todoID && store.desk.todos.first?.text == "Preserved legacy to-do", "legacy todo preserved")
        let members = store.desk.chatFolders?.first?.members ?? []
        try require(
            members.contains(.home(chatID)) && members.contains(.work(legacyWorkMemberID)),
            "ChatFolder.Member.work decoded without loss")

        // Round-trip save must keep legacy .work folder membership intact.
        store.persist(JournalTodo(text: "Post-migration to-do"))
        let reloaded = JarvisStore(dataFolder: deskDir)
        try require(
            reloaded.desk.chatFolders?.first?.members.contains(.work(legacyWorkMemberID)) == true,
            "ChatFolder.Member.work survives subsequent saves")

        // Legacy todo-schedules-v1.json with both a Home schedule and a legacy TodoSchedule.work.
        let past = Date().addingTimeInterval(-600).timeIntervalSinceReferenceDate
        let homeJobID = UUID()
        let legacyWorkJobID = UUID()
        let schedulesJSON: [[String: Any]] = [
            [
                "id": homeJobID.uuidString,
                "prompt": "Run home morning brief",
                "date": past,
                "frequency": "once",
                "enabled": true,
                "web": false,
                "todos": false,
                "running": false,
                "failed": false,
            ],
            [
                "id": legacyWorkJobID.uuidString,
                "prompt": "Legacy work timer must never run",
                "date": past,
                "frequency": "daily",
                "work": [
                    "agent": "codex",
                    "directory": "/tmp",
                    "access": "full",
                    "memoryScope": ["mode": "work", "sources": []],
                ] as [String: Any],
                "enabled": true,
                "web": false,
                "todos": false,
                "running": false,
                "failed": false,
            ],
        ]
        try JSONSerialization.data(withJSONObject: schedulesJSON)
            .write(to: deskDir.appendingPathComponent("todo-schedules-v1.json"), options: .atomic)

        let planner = TodoPlanner(home: deskDir)
        try require(!planner.issue && planner.jobs.count == 2, "legacy todo-schedules-v1.json decodes cleanly")
        guard let legacyJob = planner.jobs.first(where: { $0.id == legacyWorkJobID }) else {
            throw CheckFailure(message: "missing decoded legacy work schedule")
        }
        try require(legacyJob.work != nil, "legacy TodoSchedule.work retained as opaque LegacyWorkTimer")
        try require(!planner.save(legacyJob), "TodoPlanner refuses saving/arming a legacy work schedule")

        var executed: [String] = []
        planner.executor = { prompt, _ in
            executed.append(prompt)
            return "Morning brief complete"
        }
        await planner.tick(store, now: Date(), notify: false)
        try require(
            executed.count == 1 && executed[0].contains("Run home morning brief")
                && !executed.contains { $0.contains("Legacy work timer") },
            "legacy TodoSchedule.work never executes while Home schedule runs normally")

        // Re-saving todo-schedules-v1.json after adding a Home schedule preserves legacy work JSON verbatim (downgrade safety).
        let added = TodoSchedule(prompt: "Keep legacy payload intact", date: Date().addingTimeInterval(3600))
        try require(planner.save(added), "saving new Home schedule succeeds")
        let rawSchedules = try JSONSerialization.jsonObject(
            with: Data(contentsOf: deskDir.appendingPathComponent("todo-schedules-v1.json"))
        ) as? [[String: Any]]
        let savedLegacy = rawSchedules?.first { $0["id"] as? String == legacyWorkJobID.uuidString }
        let savedWork = savedLegacy?["work"] as? [String: Any]
        let savedScope = savedWork?["memoryScope"] as? [String: Any]
        try require(
            savedWork?["agent"] as? String == "codex"
                && savedWork?["directory"] as? String == "/tmp"
                && savedWork?["access"] as? String == "full"
                && savedScope?["mode"] as? String == "work"
                && (savedScope?["sources"] as? [String])?.isEmpty == true,
            "LegacyWorkTimer preserves original JSON keys/values verbatim across re-saves")
        print("PASS legacy desk-v1.json and todo-schedules-v1.json migration (lossless decode, downgrade-safe work timer)")
    }

    // MARK: - 8. SSH Config Importer, Host Key Pinning & RemoteHostStore Security

    static func checkSSHSecurity(root: URL) throws {
        let fm = FileManager.default
        let sshRoot = root.appendingPathComponent("ssh-security", isDirectory: true)
        try fm.createDirectory(at: sshRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let config = """
            Host gpu gpu-alt
              HostName = gpu.example
              User worker
              Port 2202
              IdentityFile "~/.ssh/test key"
              ProxyJump bastion
            Host *.example
              HostName never
            Match user root
              Port 22
            Host staging
              HostName staging.internal # test
            """
        let profiles = SSHConfigImporter.parse(config)
        func digest(_ byte: UInt8) -> String {
            "SHA256:" + Data(repeating: byte, count: 32).base64EncodedString().dropLast()
        }
        let clientKey = digest(11), serverKey = digest(255)
        let keyLine = "debug1: Server host key: ssh-ed25519 \(serverKey)"
        let localLine = "debug1: loaded pubkey from file: ED25519 \(clientKey)"
        for eol in ["\r\n", "\n", "\r"] {
            let log = [localLine, keyLine, "debug1: Offering public key: ED25519 \(clientKey)", ""].joined(separator: eol)
            try require(SSHHostKeyLog.fingerprint(in: log) == serverKey, "SSHHostKeyLog extracts server fingerprint")
            try require(SSHHostKeyLog.fingerprint(in: localLine + eol + "banner " + keyLine) == nil, "banner-prefixed key rejected")
            try require(
                SSHHostKeyLog.fingerprint(in: keyLine + eol + "debug1: Server host key: ssh-ed25519 \(clientKey)") == nil,
                "conflicting server fingerprints rejected")
        }
        try require(SSHHostKeyLog.fingerprint(in: String(keyLine.dropLast())) == nil, "truncated fingerprint rejected")
        try require(SSHHostKeyLog.fingerprint(in: keyLine + "debug1:") == nil, "trailing garbage rejected")

        try require(profiles.map(\.label) == ["gpu", "gpu-alt", "staging"], "SSHConfigImporter skips wildcards and Match")
        var host = profiles[0]
        try require(
            host.valid && host.port == 2202 && host.username == "worker" && host.hostname == "gpu.example"
                && host.identityFile == "~/.ssh/test key" && host.proxyJump == "bastion"
                && !host.sshEnabled && !host.syncRemoteCodex,
            "SSHConfigImporter parses fields and defaults sshEnabled to false")

        let store = RemoteHostStore(root: sshRoot)
        host.sshEnabled = true
        let migration = sshRoot.appendingPathComponent("legacy-profile", isDirectory: true)
        let sockets = migration.appendingPathComponent("sockets", isDirectory: true)
        try fm.createDirectory(at: sockets, withIntermediateDirectories: true)
        let keys = sockets.appendingPathComponent(host.id + ".known_hosts")
        let record = "gpu ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f\n"
        var broken = host
        broken.hostKeyFingerprint = clientKey + "\r\ndebug1:"
        broken.runtimeHostID = "stable-host"
        broken.serverInstanceID = "server"
        broken.lastVerifiedAt = Date()
        try require(RemoteHostStore(root: migration).save(broken), "save legacy CRLF pin fixture")
        func recovered() -> String? { RemoteHostStore(root: migration).profile(broken.id)?.hostKeyFingerprint }
        try require(recovered() == broken.hostKeyFingerprint, "no recovery without known_hosts file")
        try record.write(to: keys, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keys.path)
        try require(
            recovered() == "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA",
            "0o600 single-line known_hosts recovers paired pin")
        var valid = broken
        valid.hostKeyFingerprint = serverKey
        try require(SSHHostKeyLog.recoveredPin(for: valid, root: migration) == nil, "already-valid pin not overwritten")
        valid = broken
        valid.serverInstanceID = nil
        try require(SSHHostKeyLog.recoveredPin(for: valid, root: migration) == nil, "unpaired profile not recovered")
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: keys.path)
        try require(recovered() == broken.hostKeyFingerprint, "world-readable known_hosts rejected")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keys.path)
        try (record + record).write(to: keys, atomically: true, encoding: .utf8)
        try require(recovered() == broken.hostKeyFingerprint, "multi-line known_hosts rejected")

        host.hostKeyFingerprint = serverKey
        host.serverInstanceID = "daemonA"
        try require(store.save(host), "RemoteHostStore saves hosts-v1.json")
        let file = sshRoot.appendingPathComponent("hosts-v1.json")
        let attrs = try fm.attributesOfItem(atPath: file.path)
        try require((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "hosts-v1.json has 0o600 mode")
        try host.verify(fingerprint: host.hostKeyFingerprint!, instance: "daemonA")
        var badKey = false
        do { try host.verify(fingerprint: "SHA256:zyxwvutsrqponmlkjihgf") } catch RemoteFailure.untrusted { badKey = true }
        var badInstance = false
        do { try host.verify(fingerprint: host.hostKeyFingerprint!, instance: "daemonB") } catch RemoteFailure.untrusted { badInstance = true }
        try require(badKey && badInstance, "verify rejects changed SSH fingerprint and daemon instance")
        host.label = "GPU"
        try require(store.save(host) && RemoteHostStore(root: sshRoot).profiles.first?.id == host.id, "UUID preserved on update")
        print("PASS SSH config importer, host key log parsing, pin recovery, 0o600 store and pin verification")
    }
}
