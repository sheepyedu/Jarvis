import Foundation

/// Run the native Work chat flow with an injected provider. No CLI or network calls.
@MainActor enum DispatchChecks {
    static func run(root: URL) async throws {
        try await workflow(root: root)
        #if JARVIS_ASSISTANT_FIXTURE
            try await nativeLoop(root: root)
        #endif
        let fm = FileManager.default
        let suite = "jarvis.work.dispatch.tests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        let area = root.appendingPathComponent(suite, isDirectory: true).standardizedFileURL
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: area)
        }
        let a = area.appendingPathComponent("A 项目", isDirectory: true)
        let b = area.appendingPathComponent("B", isDirectory: true)
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        let app = JarvisStore(dataFolder: area.appendingPathComponent("desk"), sidebarDefaults: prefs)
        app.homeAccess = .full
        var captured: [(String, WorkAgent, String, WorkAccess)] = []
        let answer = String(repeating: "🪐", count: 2000) + "结束"
        let work = WorkSession(defaults: prefs) { prompt, provider, directory, level, event in
            captured.append((prompt, provider, directory.path, level))
            event(#"{"type":"turn.started"}"#)
            if prompt.hasSuffix("模拟超时") { throw WorkIssue.timeout }
            if prompt.hasSuffix("模拟忙") { try await Task.sleep(for: .seconds(15)) }
            return prompt.hasSuffix("整理清单") ? answer : "测试完成"
        }
        work.update(agent: .claude, directory: b)
        work.access = .restricted
        work.update(agent: .codex, directory: a)
        work.access = .workspace
        let origin = ChatLog(entries: [Entry(user: true, text: "synthetic")])
        app.desk.chats = [origin]
        app.pending = origin.id
        func makePlan() -> WorkChain {
            WorkChain(chat: origin.id, question: origin.entries[0].id, app: app, session: work)
        }
        var api = makePlan()
        func call(_ name: String, _ values: [String: Any]) throws -> [String: Any] {
            let result: [String: Any]
            do { result = try api.invoke(name, arguments: values, app: app) } catch MemoryTools.Issue.invalidArguments
            { return ["status": "blocked", "error": "invalid_arguments"] }
            precondition(JSONSerialization.isValidJSONObject(result))
            return result
        }
        func status(_ id: String? = nil, _ offset: Int = 0) throws -> [String: Any] {
            var args: [String: Any] = ["offset": offset]
            if let id { args["id"] = id }
            return try call("work_status", args)
        }
        func waitForWork() async throws {
            for _ in 0..<200 {
                if work.workers.isEmpty { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            preconditionFailure("Synthetic Work provider did not finish")
        }
        func rejects(_ code: String, _ args: [String: Any], name: String = "work_send") throws {
            let failed = try call(name, args)
            precondition(
                failed["status"] as? String == "blocked" && failed["error"] as? String == code,
                "Expected \(code), got \(failed)")
        }

        let first: [String: Any] = ["task": "整理清单", "request_id": "dispatch-1"]
        let absent = try status()
        precondition(absent["status"] as? String == "not_found")
        for access in [HomeAccess.selected, .memory] {
            app.homeAccess = access
            try rejects("request_inactive", first)
            try rejects("request_inactive", [:], name: "work_status")
        }
        app.homeAccess = .full
        try rejects("request_inactive", first)
        app.pending = origin.id
        api = makePlan()
        try rejects("invalid_arguments", ["task": "计划", "agent": "unknown"])
        try rejects("invalid_arguments", ["task": "计划", "access": "full"])
        try rejects("invalid_task", ["task": "\n "])
        try rejects("invalid_directory", ["task": "计划", "directory": "relative"])
        try rejects("invalid_directory", ["task": "计划", "directory": area.appendingPathComponent("missing").path])
        try rejects("invalid_arguments", ["offset": true], name: "work_status")
        try rejects("invalid_arguments", ["offset": -1], name: "work_status")
        try rejects("invalid_id", ["id": "invalid"], name: "work_status")
        app.workDraft = "没有发送的草稿"
        let different: [String: Any] = ["task": "另一个目录", "agent": "claude", "directory": b.path]
        precondition(captured.isEmpty && work.lines.isEmpty)
        let receipt = try call("work_send", first)
        let id = receipt["id"] as! String
        precondition(!work.workers.isEmpty && receipt["status"] as? String == "running")
        precondition(receipt["access"] as? String == "workspace" && receipt["agent"] as? String == "codex")
        precondition(work.lines.isEmpty && work.launches.first?.text == "整理清单" && app.workDraft == "没有发送的草稿")
        precondition(app.section == .jarvis)
        let replay = try call("work_send", first)
        precondition(replay["id"] as? String == id && replay["replayed"] as? Bool == true)
        try rejects("request_id_conflict", ["task": "更改", "request_id": "dispatch-1"])
        try await waitForWork()
        precondition(
            captured.count == 1 && captured[0] == ("整理清单", .codex, a.resolvingSymlinksInPath().path, .workspace))
        precondition(work.lines.isEmpty && work.launches.last?.result == answer)
        let page = try status(id)
        precondition(page["status"] as? String == "succeeded" && page["next_offset"] as? Int == 2000)
        let tail = try status(id, 2000)
        precondition(tail["result"] as? String == "结束" && tail["next_offset"] == nil)

        app.workApproval = "等待确认"
        let changed = try call("work_send", different)
        try await waitForWork()
        precondition(changed["agent"] as? String == "claude" && changed["access"] as? String == "restricted")
        precondition(captured[1] == ("另一个目录", .claude, b.resolvingSymlinksInPath().path, .restricted))
        let old = try status(id, 2000)
        precondition(old["result"] as? String == "结束")
        let again = try call("work_send", first)
        precondition(again["id"] as? String == id && work.agent == .codex && captured.count == 2)
        precondition(app.workDraft == "没有发送的草稿" && app.workApproval == "等待确认")
        _ = try call("work_send", ["task": "接着做", "directory": a.path])
        try await waitForWork()
        precondition(!captured.last!.0.contains("整理清单") && !captured.last!.0.contains("另一个目录"))
        work.forgetChat(origin.id, home: app.home)
        api = makePlan()
        let cleared = try status(id)
        precondition(cleared["status"] as? String == "not_found" && cleared["result"] == nil)
        _ = try call("work_send", ["task": "模拟超时", "agent": "antigravity"])
        try await waitForWork()
        let failed = try status()
        precondition(failed["status"] as? String == "failed" && failed["error"] as? String == "timeout")
        precondition(work.agent == .codex && captured.last!.1 == .antigravity)
        let slow = try call("work_send", ["task": "模拟忙"])
        work.cancelLaunch(UUID(uuidString: slow["id"] as! String)!)
        let cancelled = try status(slow["id"] as? String)
        precondition(cancelled["status"] as? String == "cancelled")
        try rejects("workflow_stopped", ["task": "stopped"])
        api = makePlan()
        _ = try call("work_send", ["task": "取消后另一条"])
        try await waitForWork()
        let current = try status()
        precondition(current["status"] as? String == "succeeded" && current["result"] as? String == "测试完成")
        precondition(!captured.last!.0.contains("模拟忙"))
        print(
            "Work dispatch passed: chat, provider access, drafts, directory, replay, pagination, timeout, cancellation and reset."
        )
    }
}

extension DispatchChecks {
    private static func workflow(root: URL) async throws {
        typealias Object = [String: Any]
        #if JARVIS_MEMORY_TEST
            for access in HomeAccess.allCases {
                for round in 0...4 {
                    for closed in [false, true] {
                        for hasChannel in [true, false] {
                            var client = HomeChat(access: access, sources: ["gmail"], directory: root)
                            client.fixture = root
                            client.channelID = hasChannel ? UUID() : nil
                            client.workRound = round
                            client.workFeedback = "[]"
                            client.workClosed = closed
                            let args = try client.arguments()
                            let settings = args.filter { $0.contains(".approval_mode=") }
                            let expected = access == .full && hasChannel && (1...2).contains(round) && !closed
                            precondition((settings.count == 1) == expected)
                            precondition(
                                args.contains("read-only") && !args.contains("danger-full-access")
                                    && args.contains("features.shell_tool=false")
                                    && !args.joined().contains("--sources=gmail"))
                        }
                    }
                }
            }
        #endif
        let suite = "work-coordination-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let area = root.appendingPathComponent(suite)
        let home = area.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: home, sidebarDefaults: prefs)
        let origin = ChatLog(entries: [Entry(user: true, text: "Multi-agent request")])
        let other = ChatLog(entries: [Entry(user: true, text: "Other chat")])
        app.desk.chats = [origin, other]
        app.pending = origin.id
        app.chatID = other.id
        app.workDraft = "DO NOT MOVE"
        var starts = [String]()
        var inFlight = 0
        var peak = 0
        let session = WorkSession(defaults: prefs) { body, agent, dir, access, _ in
            starts.append(body)
            precondition(!body.contains("UNRELATED CONTEXT"))
            precondition(access == (agent == .codex ? .workspace : .restricted))
            inFlight += 1
            peak = max(peak, inFlight)
            defer { inFlight -= 1 }
            if body.contains("SLOW") { try await Task.sleep(for: .seconds(5)) }
            if body.contains("REFUSED") { throw WorkIssue.contentRestricted }
            if body.contains("AUTH") { throw WorkIssue.authorization }
            try await Task.sleep(for: .milliseconds(50))
            return body == "x" ? String(repeating: "🪐", count: 2002) : "ok " + body
        }
        for agent in WorkAgent.allCases {
            session.update(agent: agent, directory: area)
            session.access = agent == .codex ? .workspace : .restricted
        }
        // The dispatch must leave the selected provider alone, regardless of enum order.
        session.update(agent: .claude, directory: area)
        precondition(session.agent == .claude)
        session.lines = [WorkLine(mine: true, text: "UNRELATED CONTEXT")]
        func create() -> WorkChain {
            WorkChain(chat: origin.id, question: origin.entries[0].id, app: app, session: session)
        }
        let chain = create()
        func send(_ task: String, _ agent: WorkAgent, extra: Object = [:]) throws -> Object {
            try chain.invoke(
                "work_send", arguments: ["task": task, "agent": agent.rawValue].merging(extra) { _, r in r }, app: app
            )
        }
        func recheck(_ response: Object, _ key: String) {
            precondition(response["error"] as? String == key, "Expected " + key)
        }
        let a = try send("x", .codex, extra: ["request_id": "first"])
        let b = try send("x", .codex, extra: ["request_id": "first"])
        precondition(a["id"] as? String == b["id"] as? String && b["replayed"] as? Bool == true)
        recheck(try send("mismatch", .codex, extra: ["request_id": "first"]), "request_id_conflict")
        _ = try send("y", .claude)
        _ = try send("z", .antigravity)
        recheck(try send("extra", .codex), "parallel_limit")
        precondition(session.workers.count == 3 && app.workDraft == "DO NOT MOVE" && session.agent == .claude)
        do {
            _ = try session.updateSnapshot()
            preconditionFailure()
        } catch {}
        let batch = try await chain.collect()
        precondition(batch?.contains("next_offset") == true && peak == 3 && starts.count == 3)
        precondition(session.workers.isEmpty && session.lines.count == 1)
        let tail = try chain.invoke("work_status", arguments: ["id": a["id"]!, "offset": 2000], app: app)
        precondition(tail["result"] as? String == "🪐🪐")
        recheck(try send("invalid", .codex, extra: ["directory": root.path]), "outside_initial_plan")
        recheck(try send("badPlan", .codex, extra: ["follow_up_agents": ["claude"]]), "outside_initial_plan")
        _ = try send("r2", .codex)
        _ = try await chain.collect()
        _ = try send("r3", .claude)
        _ = try await chain.collect()
        recheck(try send("r4", .codex), "round_limit")
        let snapshot = try session.updateSnapshot()
        let next = WorkSession(defaults: prefs)
        try next.resumeUpdate(
            JSONDecoder().decode(WorkSession.UpdateSnapshot.self, from: JSONEncoder().encode(snapshot)))
        precondition(next.launches.count == 5 && next.workers.isEmpty && next.lines[0].text == "UNRELATED CONTEXT")
        let api = WorkChain(chat: origin.id, question: origin.entries[0].id, app: app, session: next)
        let prior = try api.invoke("work_status", arguments: ["id": a["id"]!], app: app)
        precondition(prior["status"] as? String == "succeeded")
        app.pending = other.id
        let hidden = try WorkChain(chat: other.id, question: other.entries[0].id, app: app, session: next).invoke(
            "work_status", arguments: ["id": a["id"]!], app: app)
        precondition(hidden["status"] as? String == "not_found")
        app.pending = origin.id
        let limited = create()
        _ = try limited.invoke("work_send", arguments: ["task": "only codex"], app: app)
        _ = try await limited.collect()
        recheck(
            try limited.invoke("work_send", arguments: ["task": "switch", "agent": "claude"], app: app),
            "outside_initial_plan")
        let observed = create()
        let immediate = try observed.invoke("work_send", arguments: ["task": "finished"], app: app)
        while !session.workers.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        _ = try observed.invoke("work_status", arguments: ["id": immediate["id"]!], app: app)
        let duplicate = try await observed.collect()
        precondition(duplicate == nil)
        for marker in ["REFUSED", "AUTH"] {
            let stopped = create()
            _ = try stopped.invoke("work_send", arguments: ["task": marker], app: app)
            _ = try await stopped.collect()
            precondition(stopped.denyContinuation)
            recheck(try stopped.invoke("work_send", arguments: ["task": "unpermitted"], app: app), "workflow_stopped")
        }
        let revocable = create()
        _ = try revocable.invoke("work_send", arguments: ["task": "SLOW"], app: app)
        session.access = .full
        do {
            _ = try await revocable.collect()
            preconditionFailure()
        } catch is CancellationError {}
        precondition(session.workers.isEmpty && session.launches.last?.status == .cancelled)
        recheck(try revocable.invoke("work_status", arguments: [:], app: app), "request_inactive")
        for (provider, body, issue) in [
            (WorkAgent.claude, #"{"is_error":true,"result":"Authentication failed"}"#, WorkIssue.authorization),
            (.antigravity, #"{"status":"FAILED","response":"access denied"}"#, .authorization),
            (.claude, #"{"subtype":"error_max_turns","result":"truncated"}"#, .failed),
            (.antigravity, #"{"status":"REFUSED"}"#, .contentRestricted),
        ] {
            do {
                _ = try WorkBridge.response(Data(body.utf8), agent: provider)
                preconditionFailure()
            } catch let error as WorkIssue { precondition(error == issue) }
        }
        print(
            "PASS: 3 parallel workers, chat scoping, completion delivery, no double wakeups, request replay, authority and round caps, cancellation, update handoff."
        )
    }
    #if JARVIS_ASSISTANT_FIXTURE
        private static func nativeLoop(root: URL) async throws {
            let area = root.appendingPathComponent("native-loop")
            let home = area.appendingPathComponent("desktop")
            let app = JarvisStore(dataFolder: home)
            let library = MemoryStore(folder: area.appendingPathComponent("memory"))
            app.assistantLibrary = library
            let work = WorkSession.shared
            work.update(agent: .codex, directory: area)
            let hooks = JarvisHookRegistry.shared
            hooks.setTesting([.chatStarted, .chatFinished, .chatBeforeSend])
            defer { hooks.setTesting([]); hooks.clearCounts() }
            for question in [
                "FLOW_TEST", "FLOW_TEST_NO_REPLY", "FLOW_TEST_FAIL", "FLOW_TEST_CANCEL", "FLOW_TEST_CANCEL_REVOKE",
                "FLOW_TEST_CANCEL_DELETE",
            ] {
                hooks.clearCounts()
                app.openChat()
                app.draft = question
                app.homeAccess = .full
                app.send(records: [])
                let id = app.pending!
                app.openChat()
                app.draft = "UNSENT"
                if question.contains("CANCEL") {
                    for _ in 0..<400 where work.workers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
                    precondition(!work.workers.isEmpty)
                    if question.hasSuffix("REVOKE") {
                        app.homeAccess = .memory
                    } else if question.hasSuffix("DELETE") {
                        app.removeChat(id)
                    } else {
                        work.cancelLaunch(work.launches.last!.id)
                    }
                }
                for _ in 0..<700 where app.pending != nil { try await Task.sleep(for: .milliseconds(25)) }
                precondition(
                    app.pending == nil && app.chatID == nil && app.failed == nil && app.draft == "UNSENT", question)
                precondition(work.workers.isEmpty && app.desk.todos.isEmpty)
                let result = app.desk.chats.first(where: { $0.id == id })
                if question.hasSuffix("DELETE") {
                    precondition(result == nil && work.launches.allSatisfy { $0.chat != id })
                    continue
                }
                if question.hasSuffix("REVOKE") {
                    precondition(
                        work.launches.last?.status == .cancelled && result?.entries.last?.text != "CANCEL_ACK")
                    continue
                }
                let marker =
                    question.hasSuffix("FAIL")
                    ? "ERROR_ACK" : question.hasSuffix("CANCEL") ? "CANCEL_ACK" : "CHAIN_DONE"
                precondition(result?.entries.last?.text == marker, question)
                precondition(result?.entries.filter { $0.user }.count == 1)
                if marker == "CHAIN_DONE" {
                    // The two callbacks have distinct model turns under one Home request.
                    let counts = hooks.counts
                    precondition(counts[.chatStarted]?.hits == 1 && counts[.chatFinished]?.hits == 1)
                    precondition((counts[.chatBeforeSend]?.hits ?? 0) >= 3)
                    let jobs = work.launches.filter { $0.chat == id }
                    precondition(jobs.map(\.provider) == ["codex", "claude", "antigravity"])
                    precondition(jobs.map(\.round) == [1, 1, 2])
                    precondition(result?.entries.last?.tools?.contains("work_send") == true)
                }
            }
            print(
                "PASS: Home -> parallel Codex + Claude -> callback -> Antigravity -> Home via real stdio and synthetic CLIs. Missing message, failure, cancel, revoke, deletion and navigation."
            )
        }
    #endif
}
