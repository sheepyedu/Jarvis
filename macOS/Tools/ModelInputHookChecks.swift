import Foundation

/// Only the mock executable may receive these synthetic inputs.
@MainActor enum ModelInputHookChecks {
    static func run(_ root: URL) async throws {
        defer { ModelInputHooks.install([]) }
        let off = ModelInputHooks(.home, .codex)
        let original = try await off.apply("unchanged")
        precondition(original == "unchanged")

        let file = root.appendingPathComponent("hook.txt")
        try Data("ATTACHED_TOKEN".utf8).write(to: file)
        var client = HomeChat(access: .memory, sources: [], directory: root)
        client.fixture = root
        client.files = try WorkFiles([file], .codex)
        let prompt = try client.prompt(question: "HOOK_INPUT", history: [], attachments: [], english: true)
        ModelInputHooks.install([
            { context, value in
                precondition(context.source == .home && context.provider == .codex && !context.hasImages)
                if context.field == .toolResult {
                    precondition(value.contains("categories"))
                    return "HOOK_TOOL_OK"
                }
                precondition(context.field == .prompt && value.contains("ATTACHED_TOKEN"))
                return value.replacingOccurrences(of: "ATTACHED_TOKEN", with: "FIRST_PASS")
            },
            { _, value in value.replacingOccurrences(of: "FIRST_PASS", with: "SECOND_PASS") },
        ])
        let reply = try await client.run(prompt, stream: ChatStream()) { _ in }
        precondition(reply.text == "HOOK_OK")

        for source: ModelInputHooks.Source in [.memory, .workFeedback] {
            var turn = client
            turn.memoryOnly = source == .memory
            turn.workFeedback = source == .workFeedback ? "synthetic receipt" : nil
            ModelInputHooks.install([{ context, _ in
                precondition(context.source == source)
                return nil
            }])
            do {
                _ = try await turn.run(prompt) { _ in }
                preconditionFailure("sent blocked turn")
            } catch is ModelInputHooks.Blocked {}
        }
        ModelInputHooks.install([{ context, _ in
            precondition(context.source == .dream)
            return nil
        }])
        do {
            _ = try await DreamHarness.run("synthetic", corpus: [])
            preconditionFailure("launched blocked Dreaming request")
        } catch is ModelInputHooks.Blocked {}

        ModelInputHooks.install([{ context, _ in
            switch context.field {
            case .goalHistory: return "new history"
            case .goalObjective: return "new objective"
            default: return nil
            }
        }])
        let captured = ModelInputHooks(.home, .codex)
        ModelInputHooks.install([])
        let request = GoalRequest(objective: "old", scope: "scope", history: "prior", english: true)
        let goal = try await captured.prepare(request)
        precondition(goal?.history == "new history" && goal?.objective == "new objective" && goal?.scope == "scope")
        let reset = try await ModelInputHooks(.home, .codex).apply("unchanged")
        precondition(reset == "unchanged")

        for hook: ModelInputHooks.Hook in [{ _, _ in nil }, { _, _ in "" }, { _, _ in throw WorkIssue.launch }] {
            ModelInputHooks.install([hook, { _, _ in preconditionFailure("continued after denial") }])
            do {
                _ = try await client.run(prompt, stream: ChatStream()) { _ in }
                preconditionFailure("sent rejected prompt")
            } catch is ModelInputHooks.Blocked {}
        }
        ModelInputHooks.install([{ _, _ in "你好" }])
        do {
            _ = try await ModelInputHooks(.dream, .codex).apply("a", limit: 5)
            preconditionFailure("accepted oversized UTF-8 output")
        } catch WorkIssue.tooLarge {}
        ModelInputHooks.install([{ context, value in
            precondition(context.source == .assistant)
            try await Task.sleep(for: .seconds(10))
            return value
        }], timeout: .milliseconds(10))
        do {
            _ = try await WorkBridge.ask(prompt: "HOOK_TIMEOUT")
            preconditionFailure("timeout allowed the original prompt")
        } catch is ModelInputHooks.Blocked {}
        print("PASS model input hooks, expanded attachments, tool reply, goals, denial, size and deadline")
    }
}
