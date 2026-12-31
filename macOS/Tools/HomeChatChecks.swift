import Foundation
import SQLite3

/// Synthetic project, private record, backlink, task and SQLite cache. Never read the user's store.
@main enum HomeChatChecks {
    @MainActor static func main() async throws {
        MemoryTools.runIfRequested()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Jarvis Home " + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let dbDir = root.appendingPathComponent("connectors")
        try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
        let library = root.appendingPathComponent("memory")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        let sample = MemoryRecord(title: "晨光展", body: "约定 8 月 10 日交付", category: .projects, isPrivate: true)
        let linked = MemoryRecord(title: "布展", body: "已定色彩为海盐蓝", category: .tasks, links: [sample.id])
        try JSONEncoder().encode([sample, linked]).write(to: library.appendingPathComponent("library-v1.json"))
        let suite = "jarvis-test-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let desk = root.appendingPathComponent("desktop")
        let store = JarvisStore(dataFolder: desk, sidebarDefaults: prefs)
        precondition(store.homeAccess == .full)
        store.persist(JournalTodo(text: "晨光展需要订白纸"))
        store.homeAccess = .memory
        precondition(JarvisStore(dataFolder: desk, sidebarDefaults: prefs).homeAccess == .memory)
        var db: OpaquePointer?
        let sql = """
            CREATE TABLE records(source TEXT,id TEXT,stamp TEXT,payload TEXT);
            CREATE TABLE state(source TEXT, last_ok TEXT,last_error TEXT);
            INSERT INTO state VALUES('gmail:default','2026-12-19',null);
            INSERT INTO records VALUES('gmail:default','t','2026-12-19','{"title":"晨光展","body":"会场是彩云厅"}');
            """
        guard sqlite3_open(dbDir.appendingPathComponent("records.sqlite3").path, &db) == SQLITE_OK,
            sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
        else { throw CocoaError(.fileWriteUnknown) }
        sqlite3_close(db)
        try checkQuotedHistory(directory: desk)
        let history = [Entry(user: false, text: "fictional-private-marker", scope: "full")]
        for level in HomeAccess.allCases {
            var client = HomeChat(
                access: level, sources: ["gmail", "gmail", "unknown"],
                directory: desk.appendingPathComponent("Workspace"))
            client.fixture = root
            let args = try client.arguments()
            precondition(args.last == "-" && args.contains("--ephemeral") && args.contains("--ignore-user-config"))
            precondition(args.contains("danger-full-access") == (level == .full))
            precondition(args.contains("features.shell_tool=false") == (level != .full))
            precondition(args.contains("read-only") == (level != .full))
            precondition(args.joined().contains("--include-private") == (level == .full))
            precondition(args.joined().contains("--sources=gmail") == (level != .selected))
            precondition(!args.joined().contains("unknown"))
            let question =
                "请按顺序实际使用 memory_catalog、memory_search、memory_get、memory_related、database_search（gmail）、desktop_search（todos）核实虚构的晨光展。禁止使用其他工具，不要操作文件。只回答交付日期、关联任务中的颜色、邮件中的场地和待办要订的物品。"
            let prompt = try client.prompt(question: question, history: history, attachments: [], english: false)
            precondition(prompt.contains("fictional-private-marker") == (level == .full))
            precondition(!prompt.contains("彩云厅") && !prompt.contains("海盐蓝") && !prompt.contains("白纸"))
            guard level == .full && CommandLine.arguments.contains("--live-synthetic") else { continue }
            let result = try await client.run(prompt) { _ in }
            print("Completed", result.tools)
            let required: Set<String> = [
                "memory_catalog", "memory_search", "memory_get", "memory_related", "desktop_search",
                "database_search",
            ]
            guard Set(result.tools) == required, ["10", "海盐蓝", "彩云厅", "白纸"].allSatisfy({ result.text.contains($0) })
            else { throw WorkIssue.noAnswer }
            print("Verified four independent facts across six Codex calls")
        }
        print("Home scope, default, persistence, context boundary and arguments passed")
    }

    private static func checkQuotedHistory(directory: URL) throws {
        let client = HomeChat(access: .full, sources: [], directory: directory)
        let quote = TranscriptQuote.Reference.code(
            String(repeating: "let abc = 1\n", count: 300), language: "swift", by: "MemoraX Work", english: true
        ).prefix
        let body = "下周五我要交付样机"
        let boundary = String(repeating: "字", count: 2_499) + "🧑‍🚀"
        let entries = [
            Entry(user: true, text: quote + quote + body),
            Entry(user: true, text: quote + boundary),
            Entry(user: true, text: quote),
            Entry(user: true, text: "> Ordinary Markdown"),
            Entry(user: false, text: quote + body),
        ]
        let prompt = try client.prompt(question: "继续", history: entries, attachments: [], english: false)
        let marker = "History (JSON): "
        let line = prompt.split(separator: "\n").first { $0.hasPrefix(marker) }!
        let history = try JSONDecoder().decode([[String: String]].self, from: Data(line.dropFirst(marker.count).utf8))
        let texts = history.compactMap { $0["text"] }
        precondition(texts.count == entries.count && texts.allSatisfy { $0.count <= 2_500 })
        precondition(texts[0].hasPrefix(body) && texts[0].contains("> Replying to MemoraX Work:"))
        precondition(texts[1] == boundary && texts[2].hasPrefix("> Replying to MemoraX Work:"))
        precondition(texts[3] == entries[3].text && texts[4] == String(entries[4].text.prefix(2_500)))
        precondition(entries[0].text == quote + quote + body)
        print("PASS quoted history prioritizes user text, attributes excerpts and keeps assistant history verbatim")
    }
}
