import Foundation

/// The assistant fixture uses a private mock executable and synthetic payloads.
@MainActor enum ModelInputHookChecks {
    static func run(_ root: URL) async throws {
        let registry = JarvisHookRegistry.shared
        defer { registry.setTesting([]) }
        func install(_ handler: @escaping JarvisHookRegistry.Handler) async {
            await registry.register(point: .modelInput, id: "input-test", handler: handler)
        }
        await install { _ in preconditionFailure("inactive handler ran") }
        precondition(ModelInputHooks(.home, .codex) == nil)
        await registry.unregister(point: .modelInput, id: "input-test")
        registry.setTesting([.modelInput])
        let changed = try await ModelInputHooks.checkSample()
        precondition(!changed && registry.counts[.modelInput]?.hits == 1)

        let file = root.appendingPathComponent("hook.txt")
        try Data("ATTACHED_TOKEN".utf8).write(to: file)
        var client = HomeChat(access: .memory, sources: [], directory: root)
        client.fixture = root
        client.files = try WorkFiles([file], .codex)
        let prompt = try client.prompt(question: "HOOK_INPUT", history: [], attachments: [], english: true)
        for deny in [false, true] {
            await install { payload in
                precondition(payload.source == "home" && payload.scope == "codex" && payload.metadata["hasImages"] == "false")
                let value = String(decoding: payload.body, as: UTF8.self)
                var out = payload
                if payload.metadata["field"] == "toolResult" {
                    precondition(value.contains("categories"))
                    if deny { throw WorkIssue.launch }
                    out.body = Data("HOOK_TOOL_OK".utf8)
                } else {
                    precondition(payload.metadata["field"] == "prompt" && value.contains("ATTACHED_TOKEN"))
                    out.body = Data(value.replacingOccurrences(of: "ATTACHED_TOKEN", with: "FIRST_PASS").utf8)
                }
                return out
            }
            await registry.register(point: .modelInput, id: "second") { payload in
                var out = payload
                let text = String(decoding: payload.body, as: UTF8.self)
                out.body = Data(text.replacingOccurrences(of: "FIRST_PASS", with: "SECOND_PASS").utf8)
                return out
            }
            let reply = try await client.run(prompt + (deny ? " HOOK_DROP_TOOL" : ""), stream: ChatStream()) { _ in }
            precondition(reply.text == "HOOK_OK")
        }
        await registry.unregister(point: .modelInput, id: "second")
        precondition(registry.counts[.modelInput]?.failures == 1)

        for source in ["memory", "workFeedback"] {
            var turn = client
            turn.memoryOnly = source == "memory"
            turn.workFeedback = source == "workFeedback" ? "synthetic receipt" : nil
            await install { payload in
                precondition(payload.source == source)
                throw WorkIssue.launch
            }
            do {
                _ = try await turn.run(prompt) { _ in }
                preconditionFailure("sent blocked turn")
            } catch is ModelInputHooks.Blocked {}
        }
        await install { payload in
            precondition(payload.source == "dream")
            throw WorkIssue.launch
        }
        let ticket = DreamCompletion(home: root.appendingPathComponent("hook-dream/desktop"), kind: .organize, identity: "hook-test")
        for _ in 0..<4 {
            do {
                _ = try await ticket.perform("synthetic", corpus: [], allowed: { true }) { _, _ in false }
                preconditionFailure("launched blocked Dreaming request")
            } catch is ModelInputHooks.Blocked {}
        }
        let deferred = try ticket.read()
        precondition(deferred.used == 0 && deferred.issue == "hook_blocked" && deferred.pending == nil)

        await install { payload in
            var out = payload
            switch payload.metadata["field"] {
            case "goalHistory": out.body = Data("new history".utf8)
            case "goalObjective": out.body = Data("new objective".utf8)
            default: preconditionFailure("unexpected field")
            }
            return out
        }
        let captured = ModelInputHooks(.home, .codex)!
        await registry.unregister(point: .modelInput, id: "input-test")
        let request = GoalRequest(objective: "old", scope: "scope", history: "prior", english: true)
        let goal = try await captured.prepare(request)
        precondition(goal.history == "new history" && goal.objective == "new objective" && goal.scope == "scope")

        for body in [Data(), Data([0xff]), Data([0])] {
            await install { payload in
                var out = payload
                out.body = body
                return out
            }
            do {
                _ = try await client.run(prompt, stream: ChatStream()) { _ in }
                preconditionFailure("invalid replacement")
            } catch is ModelInputHooks.Blocked {}
        }
        await install { payload in
            var out = payload
            out.body = Data("你好".utf8)
            return out
        }
        do {
            _ = try await ModelInputHooks(.dream, .codex)!.apply("a", limit: 5)
            preconditionFailure("oversized UTF-8 output")
        } catch WorkIssue.tooLarge {}
        await install { payload in
            precondition(payload.source == "remoteWork")
            try await Task.sleep(for: .seconds(10))
            return payload
        }
        do {
            _ = try await ModelInputHooks(.remoteWork, .codex, timeout: .milliseconds(10))!.apply("synthetic")
            preconditionFailure("timeout allowed the original prompt")
        } catch is ModelInputHooks.Blocked {}
        registry.setTesting([])
        precondition(ModelInputHooks(.home, .codex) == nil)
        await registry.unregister(point: .modelInput, id: "input-test")
        let resumed = try await ticket.perform("synthetic", corpus: [], allowed: { true }) { _, trace in trace }
        let receipt = try ticket.read()
        precondition(receipt.used == 1 && receipt.issue == nil && resumed.completion != nil)
        print("PASS four local hook denials preserve all Dreaming attempts, then resume once after switch-off")
        registry.clearCounts()
        print("PASS model hooks, opt-in, attachment expansion, tool reply, goals, rejection, size and deadline")
    }
}
