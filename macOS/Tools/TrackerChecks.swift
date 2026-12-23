import Foundation
import SQLite3
import SwiftUI

/// Test the real scheduler and disk writes in a separate profile. All inputs and replies are synthetic.
@main enum VerifyTracker {
    static func verifyMail(_ folder: URL) throws {
        let host = "imap.example.org"
        precondition(IMAPSetup.accepts(host: host, user: "reader@example.org", password: "opaque"))
        precondition(IMAPSetup.accepts(host: host, user: "reader", password: "app secret"))
        for invalid in ["https://imap.example.org", "imap.example.org:993", "-server.example", "imap..org"] {
            precondition(!IMAPSetup.accepts(host: invalid, user: "reader", password: "app secret"))
        }
        precondition(!IMAPSetup.accepts(host: host, user: "reader\n", password: "opaque"))
        precondition(!IMAPSetup.accepts(host: host, user: "reader", password: "x\ry"))
        let decoder = JSONDecoder()
        let oldOnly = try decoder.decode(
            TrackingPolicy.self, from: Data(#"{"enabled":true,"sources":["ncepu"]}"#.utf8))
        precondition(!oldOnly.enabled && oldOnly.sources.isEmpty)
        let oldBoth = try decoder.decode(
            TrackingPolicy.self, from: Data(#"{"enabled":true,"sources":["imap","ncepu"]}"#.utf8))
        precondition(oldBoth.enabled && oldBoth.sources == ["imap"])
        precondition(TrackingPolicy.name("ncepu", false) == "历史邮件")
        precondition(!TrackingPolicy.ids.contains("ncepu"))
        precondition(TrackingPolicy.ids.filter { $0 == "imap" }.count == 1)
        let root = folder.appendingPathComponent("mail/Library/Application Support/Jarvis")
        let storage = root.appendingPathComponent("connectors")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_768_118_400)
        let stamp = ISO8601DateFormatter().string(from: now)
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        precondition(sqlite3_open(storage.appendingPathComponent("records.sqlite3").path, &db) == SQLITE_OK)
        let sql = """
            CREATE TABLE state(source TEXT, last_ok TEXT, last_error TEXT);
            CREATE TABLE records(source TEXT, id TEXT, stamp TEXT, payload TEXT);
            INSERT INTO state VALUES ('imap:default','\(stamp)',NULL), ('ncepu:default','\(stamp)',NULL),
                ('imap:other','\(stamp)',NULL);
            INSERT INTO records VALUES
                ('imap:default','1:7','\(stamp)','{"title":"Review","body":"Read the report","meta":{"from_matches_account":false}}'),
                ('ncepu:default','1:7','\(stamp)','{"title":"HISTORICAL"}'),
                ('imap:other','1:7','\(stamp)','{"title":"UNSELECTED"}');
            """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let rows = ConnectorBridge.inspect(root: root, credential: { $0 == "imap" })
        precondition(rows.filter { $0.id == "imap" }.count == 1 && !rows.contains { $0.id == "ncepu" })
        let mail = rows.filter { $0.id == "imap" }
        let updates = ConnectorBridge.updates(mail, now: now, root: root)
        precondition(updates.count == 1 && updates[0].zh.contains("1 封 IMAP 邮件"))
        func tracked(_ policy: TrackingPolicy) -> [TodoFact] {
            TodoInputs.read(sources: policy.sources, connectors: mail, todos: [], chats: [], now: now, root: root)
        }
        precondition(tracked(oldOnly).isEmpty)
        let facts = tracked(oldBoth)
        precondition(facts.count == 1 && facts[0].text == "Review Read the report" && facts[0].mine == false)
        print("IMAP passed: input validation, old proof label, consent isolation, single count and profile scope.")
    }

    @MainActor static func waitFor(_ tracker: TodoTracker) async throws {
        for _ in 0..<150 {
            if !tracker.running { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.executableRuntimeMismatch)
    }
    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "JarvisAutomationTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try verifyMail(folder)
        let app = JarvisStore(dataFolder: folder)
        let memory = MemoryStore(folder: folder)
        var calls = 0
        var hold = false
        let tracker = TodoTracker { prompt in
            calls += 1
            precondition(!prompt.contains("DO_NOT_SEND"))
            if hold { try await Task.sleep(for: .seconds(2)) }
            if prompt.contains("已经校对文件") {
                return """
                    {"todos":[],"completed":[{"title":"文件已校对","evidence":[{"ref":2,"summary":"文件已校对完毕。","quote":"已经校对文件"}]}]}
                    """
            }
            return """
                {"todos":[{"title":"核对清单","reason":"明天送印前需要确认","evidence":[{"ref":1,"summary":"我答应核对清单。","quote":"明天核对清单"}]}],"completed":[]}
                """
        }
        app.desk.chats = [
            ChatLog(entries: [
                Entry(user: true, text: "我答应了明天核对清单。"),
                Entry(user: false, text: "好的"), Entry(user: true, text: "DO_NOT_SEND"),
            ])
        ]
        precondition(memory.add(title: "DO_NOT_SEND", body: "excluded", category: .tasks))
        tracker.scan(app: app, memory: memory)
        try await waitFor(tracker)
        precondition(calls == 1 && app.desk.todos.count == 1 && app.desk.todos[0].proofs?.first?.appID == "jarvis")
        tracker.scan(app: app, memory: memory, force: true)
        try await waitFor(tracker)
        precondition(calls == 1)
        var done = JournalTodo(text: "已经校对文件", finished: Date())
        app.persist(done)
        tracker.scan(app: app, memory: memory, force: true)
        try await waitFor(tracker)
        precondition(calls == 2 && app.tracking.results.count == 1)
        done.finished = nil
        app.persist(done)
        precondition(app.tracking.results.isEmpty)
        hold = true
        done.finished = Date()
        app.persist(done)
        tracker.scan(app: app, memory: memory, force: true)
        try await Task.sleep(for: .milliseconds(110))
        precondition(tracker.running && calls == 3)
        tracker.configure(TrackingPolicy(enabled: false), app: app, memory: memory)
        try await Task.sleep(for: .milliseconds(150))
        precondition(!tracker.running && app.tracking.results.isEmpty)
        let restored = JarvisStore(dataFolder: folder)
        precondition(!restored.tracking.policy.enabled && restored.desk.todos.count == 2)
        tracker.scan(app: restored, memory: memory, force: true)
        precondition(!tracker.running && calls == 3)
        print(
            "Tracker passed: scope, failed-turn exclusion, insert, unchanged skip, highlights, undo, cancellation and restart."
        )
    }
}
