import Foundation

@MainActor enum CompletionChecks {
    static func run(root: URL) async throws {
        let fixture=["event","memory","todo"].map { DreamRow(id:$0,collection:$0,label:"",body:"") }
        func offered(_ rows:[DreamRow])->[String] {
            DreamHarness.definitions(stage:.initial,corpus:rows).compactMap{$0["name"] as? String}
        }
        precondition(offered([fixture[0]]) == ["timeline_search","evidence_get"])
        precondition(offered([fixture[0],fixture[1]]) == ["timeline_search","memory_lookup","evidence_get"])
        precondition(offered([fixture[0],fixture[2]]) == ["timeline_search","todo_lookup","evidence_get"])
        precondition(offered(fixture)==DreamHarness.names)
        precondition(DreamHarness.definitions(stage:.audit,corpus:[]).count==4)
        print("PASS initial tool availability follows actual nonempty collections and preserves audit tools")
        let home = root.appendingPathComponent("retries/desktop")
        func call(_ ticket: DreamCompletion, _ prompt: String) async throws -> DreamTrace {
            try await ticket.perform(prompt, corpus: [], allowed: { true }) { text, trace in
                precondition(!text.contains("plain-text"))
                if ticket.kind == .report { precondition(text == "Verified daily report") }
                return trace
            }
        }
        func job(_ identity: String) -> DreamCompletion {
            DreamCompletion(home: home, kind: .organize, identity: identity)
        }
        let large = job("local-preflight")
        do {
            _ = try await call(large,String(repeating:"A",count:DreamPromptBudget.hardLimit-1))
            preconditionFailure("late completion instructions must fit the final budget")
        } catch WorkIssue.tooLarge {}
        let unspent = try large.read()
        precondition(unspent.used == 0)
        print("PASS final completion preflight does not consume any attempt")
        let fixed = job("retry")
        let third = try await call(fixed, "FIRST_MISSING")
        precondition(third.retries == 2 && third.completion != nil && third.tools.contains("dream_complete"))
        let again = try await call(job("retry"), "FIRST_MISSING")
        precondition(again.completion == third.completion)
        do {
            _ = try await fixed.perform("FIRST_MISSING", corpus: [], bindings: ["differentUUID"], allowed: { true }) {
                _, _ in true
            }
            preconditionFailure()
        } catch DreamCompletion.Problem.task_changed {}
        do {
            _ = try await call(job("login"), "LOGIN_NEEDED")
            preconditionFailure()
        } catch WorkIssue.authorization {}
        do {
            _ = try await call(job("login"), "LOGIN_NEEDED")
            preconditionFailure()
        } catch WorkIssue.authorization {}
        let locked = job("concurrent")
        let fd = try locked.lockTicket()
        do {
            _ = try await call(locked, "ALWAYS_MISSING")
            preconditionFailure()
        } catch DreamCompletion.Problem.busy {}
        close(fd)
        let untouched = try locked.read()
        precondition(untouched.used == 0)
        let count = try job("login").read().used
        precondition(count == 0)
        let login = try await DreamResume.$authorizedProbe.withValue(true) {
            try await call(job("login"), "SIGNED_IN_AGAIN")
        }
        precondition(login.completion != nil && login.retries == 0)
        let failures: [(String, DreamInterruption)] = [
            ("NO_QUOTA_FIXTURE", .quota), ("OFFLINE_FIXTURE", .offline), ("BUSY_FIXTURE", .busy)
        ]
        for (trigger, waiting) in failures {
            for _ in 0..<4 {
                do {
                    _ = try await call(job(trigger), trigger)
                    preconditionFailure("Transport failure advanced the pass")
                } catch let cause as DreamInterruption { precondition(cause == waiting) }
                let interrupted = try job(trigger).read()
                precondition(interrupted.used == 0 && interrupted.pending == nil && interrupted.issue == waiting.rawValue)
            }
            let recovered = try await call(job(trigger), "READY_AGAIN")
            let receipt = try job(trigger).read()
            precondition(recovered.completion != nil && receipt.used == 1 && receipt.issue == nil)
            let replay = try await call(job(trigger), "READY_AGAIN")
            precondition(replay.completion == recovered.completion)
        }
        let ordinary = Data(#"{"type":"item.completed","item":{"text":"quota exceeded 429"}}"#.utf8)
        precondition(DreamInterruption.detect(ordinary) == nil)
        print("PASS provider quota, stderr connection failure, zero-exit busy response, login recovery and receipt reuse")
        let attempts = try fixed.read().used
        precondition(attempts == 3)
        for _ in 0..<2 {
            do {
                _ = try await call(job("stop"), "ALWAYS_MISSING")
                preconditionFailure("Missing receipt accepted")
            } catch DreamCompletion.Problem.attempt_limit {}
            let count = try job("stop").read().used
            precondition(count == 3)
        }
        let resumed = try await DreamResume.$manual.withValue(true) {
            try await call(job("stop"), "VALID_SUBMISSION")
        }
        precondition(resumed.completion != nil)
        let crash = try await call(job("crash"), "AFTER_RECEIPT_EXIT")
        precondition(crash.retries == 0 && crash.completion != nil)
        for _ in 0..<2 {
            do {
                _ = try await call(job("refusal"), "REJECTED_BY_PROVIDER")
                preconditionFailure()
            } catch WorkIssue.contentRestricted {}
            let used = try job("refusal").read().used
            precondition(used == 1)
        }
        _ = try await call(DreamCompletion(home: home, kind: .report, identity: "report"), "REPORT_TEST")
        print(
            "PASS: explicit MCP completion, absent/invalid signal, limit across restart, post-submit exit, provider refusal and report"
        )
    }
}
