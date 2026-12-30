import Foundation
import UserNotifications

@MainActor enum QuestionChecks {
    #if JARVIS_ASSISTANT_FIXTURE
        static func loopback(_ root: URL) async throws {
            let destination = ReplyDestination(kind: .cli, id: UUID())
            let rpc = WorkRPC(folder: root, prompt: "Ask for a format.")
            rpc.inputDestination = destination
            let task = Task {
                _ = try await WorkBridge.invoke("codex", WorkRPC.arguments, at: root, timeout: 25, driver: rpc)
                return try rpc.result()
            }
            let inbox = AgentQuestions.shared
            for _ in 0..<400 where inbox.queue.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
            guard let row = inbox.queue.first, row.destination == destination, row.questions.first?.id == "format"
            else {
                task.cancel()
                throw WorkIssue.noAnswer
            }
            inbox.update(row.id, "format", "PDF")
            await inbox.submit(row.id)
            let reply = try await task.value
            precondition(reply == "INPUT_OK" && inbox.queue.isEmpty)
            print("PASS real app-server → Jarvis WorkRPC → question card state → PDF → INPUT_OK")
        }
    #endif
    static func run(root: URL) async throws {
        #if JARVIS_ASSISTANT_FIXTURE
            let inbox = AgentQuestions.shared
            precondition(inbox.queue.isEmpty)
            let suite = "questions." + UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            var notes = [UNNotificationRequest]()
            var clicks = 0
            let client = DreamNotifications.Client(
                install: { _ in }, access: { .allowed }, request: { false },
                send: { notes.append($0) }, activate: { clicks += 1 })
            let notices = DreamNotifications(client: client, defaults: defaults)
            let app = JarvisStore(dataFolder: root.appendingPathComponent(suite))
            notices.attach(app: app)
            for kind: ReplyDestination.Kind in [.home] {
                let chat = ChatLog(entries: [Entry(user: true, text: "QUESTION")])
                app.desk.chats = [chat]
                let route = ReplyDestination(kind: kind, id: chat.id)
                let driver = WorkRPC(folder: root, prompt: "INTERACTIVE_WIRE_CHECK")
                driver.inputDestination = route
                let task = Task {
                    _ = try await WorkBridge.invoke("codex", WorkRPC.arguments, at: root, timeout: 12, driver: driver)
                    return try driver.result()
                }
                for _ in 0..<250 where inbox.queue.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                try await Task.sleep(for: .milliseconds(100))
                precondition(inbox.queue.count == 1 && inbox.queue[0].destination == route)
                let first = inbox.queue[0]
                precondition(first.questions.count == 2 && first.questions.last?.allowsText == true)
                await notices.question(first.id)
                let token = "input." + first.id.uuidString
                precondition(
                    notes.last?.identifier == token
                        && notices.presentation(token: token, now: Date()).contains(.banner))
                precondition(
                    notes.last?.content.body.contains("Select output") == false
                        && notes.last?.content.userInfo.isEmpty == true)
                inbox.expanded = false
                notices.open(token: token)
                precondition(inbox.expanded && clicks == notes.count)
                inbox.update(first.id, "q1", "not-an-option")
                inbox.update(first.id, "q2", "自主输入 / Sample")
                await inbox.submit(first.id)
                precondition(!inbox.queue.isEmpty)
                inbox.update(first.id, "q1", "PDF")
                await inbox.submit(first.id)
                let replay = await first.respond(["q1": "PDF", "q2": "replay"])
                precondition(!replay)
                for _ in 0..<250 where inbox.queue.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                guard let second = inbox.queue.first, first.id != second.id else {
                    preconditionFailure("no second request")
                }
                await inbox.submit(first.id)
                precondition(inbox.queue.first?.id == second.id)
                inbox.update(second.id, "q1", "Slides")
                inbox.update(second.id, "q2", "example")
                await inbox.submit(second.id)
                let answer = try await task.value
                precondition(
                    answer == "INTERACTIVE_OK" && inbox.queue.isEmpty
                        && notices.presentation(token: token, now: Date()).isEmpty)
            }
            var snapshots = [String]()
            var active = true
            let observer = DesktopObservation(destination: nil, active: { active }, publish: { snapshots.append($0) })
            let marker = WorkLine(mine: true, text: "[Jarvis JVR-q]")
            let words = WorkLine(mine: false, text: "First chunk\nJVR-")
            observer.orca([words], key: "JVR-q")
            observer.orca([marker, words, WorkLine(mine: true, text: "another user"), words], key: "JVR-q")
            precondition(snapshots.isEmpty)
            for _ in 0..<2 { observer.orca([marker, words], key: "JVR-q") }
            observer.orca([marker, WorkLine(mine: false, text: "Second chunk")], key: "JVR-q")
            active = false
            observer.orca([marker, words], key: "JVR-q")
            precondition(snapshots == ["First chunk", "Second chunk"])
            precondition(DiskProbe.check() == .unknown)
            print(
                "PASS: questions in chat via stdio, numeric/string IDs, stale/duplicate/resolved requests, return routing, privacy, Orca partials"
            )
        #endif
    }
}
