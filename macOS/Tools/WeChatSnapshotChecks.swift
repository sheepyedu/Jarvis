import CryptoKit
import Foundation
import SQLite3

/// A standalone fixture for the already-exported SQLite format. No external
/// reader, account, platform installation or real profile is involved.
@MainActor enum WeChatSnapshotChecks {
    static func checkExport(root: URL) async throws {
        let source = ExtraSource.info("wechat-export")!
        let file = root.appendingPathComponent("sample.csv")
        let csv = """
            chat,chat_id,timestamp,text
            Studio,wxid_a,1750000000,one
            Studio,team@chatroom,1750000001,two
            """
        try Data(csv.utf8).write(to: file)
        let options = try ExtraSource.wechatConversations(path: file.path)
        precondition(options.map(\.id) == ["id:wxid_a", "id:team@chatroom"] && source.receipt(root) == nil)
        let refresh = SourceRefresh()
        let initial = try JSONDecoder().decode(ExtraSource.Receipt.self,
            from: Data(#"{"scope":"old.csv","count":7,"date":1}"#.utf8))
        precondition(initial.wechatScope == nil)
        let allow = WeChatImportScope(mode: .allow, peers: ["id:team@chatroom"])
        let first = await refresh.refresh(source, root: root, selection: file.path, wechatScope: allow)
        precondition(first && source.receipt(root)?.count == 1 && source.receipt(root)?.wechatScope == allow)
        try Data((csv + "\nNew,wxid_b,1750000002,three\nRenamed,team@chatroom,1750000003,four").utf8).write(to: file)
        let timed = await refresh.refresh(source, root: root)
        precondition(timed && source.receipt(root)?.count == 2 && source.receipt(root)?.wechatScope == allow)
        let app = OddotStore(dataFolder: root.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        let clock = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 12, hour: 10))!
        var ledger = DreamHistory()
        ledger.initialStart = clock.addingTimeInterval(-3600)
        ledger.cursor = clock
        ledger.deltaModeEnabled = true
        try ledger.save(app.home)
        var calls = 0
        let engine = DreamingEngine(clock: { clock }, sources: { [source.id] }, sourceRoot: root, answer: { _ in
            calls += 1
            return #"{"summary":"ok","edits":[]}"#
        })
        let runtime = DreamRuntime(engine: engine)
        let imported = DreamImports([source.item(root)])
        try await runtime.advance(to: clock, app: app, library: memory, imports: imported)
        precondition(calls == 1 && runtime.history.seen.values.filter { $0.source == source.id }.count == 2)
        precondition(runtime.history.pendingCount == 0 && imported.changes(since: runtime.history).isEmpty)
        try await runtime.advance(to: clock, app: app, library: memory, manual: true, imports: imported)
        precondition(calls == 1 && runtime.history.cursor == clock)
        let empty = WeChatImportScope(mode: .allow)
        let cleared = await refresh.refresh(source, root: root, selection: file.path, wechatScope: empty)
        precondition(cleared && source.receipt(root)?.count == 0)
        try Data("bad".utf8).write(to: file)
        let failed = await refresh.refresh(source, root: root, selection: file.path, wechatScope: .init())
        precondition(!failed && source.receipt(root)?.wechatScope == empty)
        precondition(DreamImports([source.item(root)]).revisions.isEmpty)
        try Data(csv.utf8).write(to: file)
        let resumed = await refresh.refresh(source, root: root)
        precondition(resumed && source.receipt(root)?.count == 0)
        print("PASS WeChat export list, manual and scheduled scope, rename, empty cache and failed change")
    }

    static func run(root: URL, hub: ConnectorHub) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("wechat/snapshot")
        func seed(_ path: String, _ sql: String) throws {
            let url = folder.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
            defer { sqlite3_close(db) }
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        func table(_ name: String) -> String {
            "Msg_" + Insecure.MD5.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let ts = Int(Date().timeIntervalSince1970) - 1000
        let d = Date(timeIntervalSince1970: Double(ts))
        try seed(
            "contact/contact.db",
            """
            CREATE TABLE contact(username,remark,nick_name,delete_flag,verify_flag);
            INSERT INTO contact VALUES ('p1','Ada','same',0,0),('p2','Bea','same',0,0),
                ('room@chatroom','Studio','',0,0),('gh_news','Official','',0,1);
            """)
        let create = ["p1", "p2", "room@chatroom", "gh_news"].map {
            "CREATE TABLE \(table($0))(local_id,server_id,create_time,real_sender_id,message_content,local_type);"
        }.joined()
        try seed(
            "message/message_0.db",
            """
            CREATE TABLE Name2Id(user_name,is_session);
            INSERT INTO Name2Id VALUES ('p1',1),('p2',1),('room@chatroom',1),('gh_news',1),('owner',0);
            \(create)
            INSERT INTO \(table("p1")) VALUES (1,111,\(ts),1,'exhibition',1),(2,112,\(ts+1),5,'confirmed',1),
                (3,113,\(ts+2),1,'FORBIDDEN_IMAGE',3),(4,114,\(ts+10),1,'outside window',1);
            INSERT INTO \(table("p2")) VALUES (5,115,\(ts+3),5,'second chat',1),(6,116,\(ts+4),2,'验证码 000000',1);
            INSERT INTO \(table("room@chatroom")) VALUES (7,117,\(ts+5),1,'p1:'||char(10)||'group note',1);
            INSERT INTO \(table("gh_news")) VALUES (8,118,\(ts+6),4,'FORBIDDEN',1);
            """)
        func window() throws -> [DreamEvidence] {
            let data = try DreamInputs.read(root: root, sources: ["wechat"], start: d, end: d.addingTimeInterval(10))
            return data.rows.filter { $0.source == "wechat" }
        }
        let selection = ReviewActivitySelection("wechat")
        precondition(selection.readable(in: hub.items).isEmpty)
        precondition(DaySignal.load(date: d, enabled: ["wechat"], root: root).isEmpty)
        let off = try window()
        let hits = try WeChatSnapshot.searchLocal("exhibition", root: root)
        precondition(off.isEmpty && hits.count == 1 && !WeChatSnapshot.permitted(root))
        try hub.setWeChatDreaming(true)
        try await wait(hub)
        var imported = hub.items.first { $0.id == "wechat" }!
        imported.selected = true
        imported.connected = true
        precondition(selection.readable(in: [imported]) == ["wechat"])
        imported.paused = true
        precondition(selection.readable(in: [imported]).isEmpty)
        var cal = Calendar(identifier: .gregorian)
        let offset = 12 * 3600 - (ts % 86400)
        cal.timeZone = TimeZone(secondsFromGMT: offset)!
        let chart = DaySignal.load(date: d, enabled: ["wechat"], root: root, calendar: cal)
        precondition(chart.count == 1 && chart[0].count == 6 && chart[0].hours[12] == 6)
        precondition(!chart[0].summary(false).contains("confirmed"))
        precondition(tryHours(root, cal, d.addingTimeInterval(1), d.addingTimeInterval(3)) == 1)
        let rows = try window()
        precondition(rows[0].directKey == rows[1].directKey && rows[0].directKey != nil)
        precondition(rows[0].directKey != rows[2].directKey && rows[4].directKey == nil)
        precondition(rows.count == 5 && rows.first?.mine == false && rows[1].mine == true)
        precondition(rows[3].text == "[redacted]" && rows[4].text == "group note")
        precondition(rows.allSatisfy { !$0.text.contains("FORBIDDEN") })
        let again = try window()
        precondition(rows.map(\.ref) == again.map(\.ref))
        let recent = try WeChatSnapshot.recent(
            root: root, names: ["one": "Ada", "two": "same", "three": "Studio"], at: Date())
        precondition(recent == ["one": 4])
        let normalized = try WeChatSnapshot.recent(root: root, names: ["solo": " A.da 🌟 "], at: Date())
        precondition(normalized == ["solo": 4])
        let ambiguous = try WeChatSnapshot.recent(root: root, names: ["one": "Ada", "two": "A DA"], at: Date())
        precondition(ambiguous.isEmpty)
        let partial = try WeChatSnapshot.recent(root: root, names: ["one": "Ad"], at: Date())
        precondition(partial.isEmpty)
        let request: MemoryTools.Object = [
            "name": "database_search", "arguments": ["source": "wechat", "query": "exhibition"],
        ]
        let reader = MemoryTools(root: root, includePrivate: true, sources: ["wechat"])
        let scoped = reader.invoke([
            "name": "database_search", "arguments": ["source": "wechat", "chat": "Ada", "chat_type": "direct"],
        ])
        let scopedRows = scoped["items"] as? [MemoryTools.Object] ?? []
        precondition(
            scopedRows.count == 3 && scopedRows.allSatisfy { ($0["title"] as? String)?.hasPrefix("单聊") == true })
        let result = reader.invoke(request)
        precondition((result["items"] as? [MemoryTools.Object])?.first?["ref"] as? String == rows[0].ref)
        precondition(
            MemoryTools(root: root, includePrivate: false, sources: ["wechat"]).invoke(request)["error"] != nil)
        let chats = try WeChatSnapshot.conversations(root: root)
        precondition(Set(chats.map(\.id)) == ["p1", "p2", "room@chatroom"])
        precondition(chats.filter { $0.kind == .group }.map(\.name) == ["Studio"])
        let allow = WeChatImportScope(mode: .allow, peers: ["p2", "room@chatroom"])
        try hub.setWeChatScope(allow)
        try await wait(hub)
        let saved = try WeChatImportScope.load(root)
        precondition(saved == allow && hub.items.first { $0.id == "wechat" }?.wechatScope == allow)
        let included = try window()
        let blockedHits = try WeChatSnapshot.searchLocal("exhibition", root: root)
        let counts = try WeChatSnapshot.recent(root: root, names: ["1": "Ada", "2": "Bea"], at: Date())
        let latest = try WeChatSnapshot.latestText(root)
        precondition(included.map(\.ref) == rows.dropFirst(2).map(\.ref))
        precondition(blockedHits.isEmpty && counts == ["2": 2] && latest == d.addingTimeInterval(5))
        precondition((reader.invoke(request)["items"] as? [MemoryTools.Object])?.isEmpty == true)
        precondition(tryHours(root, cal, d, d.addingTimeInterval(20)) == 3)
        try WeChatImportScope(mode: .deny, group: false, peers: ["p2"]).save(root)
        let blocked = try window()
        precondition(blocked.map(\.ref) == rows.prefix(2).map(\.ref))
        try WeChatImportScope(direct: false).save(root)
        let group = try window()
        precondition(group.count == 1 && group.first?.text == "group note")
        try WeChatImportScope(mode: .allow).save(root)
        let empty = try window()
        let selectable = try WeChatSnapshot.conversations(root: root)
        precondition(empty.isEmpty && selectable.count == 3)
        try Data("{}".utf8).write(to: WeChatImportScope.file(root))
        precondition(!WeChatSnapshot.permitted(root))
        precondition((try? WeChatSnapshot.searchLocal("exhibition", root: root)) == nil)
        try hub.setWeChatScope(.init())
        try await wait(hub)
        let restored = try window()
        precondition(restored.count == rows.count)
        print("PASS WeChat conversation list, allow/block rules, types, empty scope, invalid rules and filtered reads")

        // The newest text and last_ok are unchanged. Only a historical import
        // inside the selected conversation may wake the scheduler.
        try hub.setWeChatScope(WeChatImportScope(mode: .allow, peers: ["p1"]))
        try await wait(hub)
        let before = DreamImports(hub.items)
        let historical = ts - 365 * 86400
        try seed("message/message_0.db", "INSERT INTO \(table("p2")) VALUES (10,210,\(historical),2,'excluded',1)")
        await hub.refreshAndWait()
        precondition(DreamImports(hub.items).revisions == before.revisions)
        try seed("message/message_0.db", "INSERT INTO \(table("p1")) VALUES (11,211,\(historical),1,'archive',1)")
        await hub.refreshAndWait()
        let after = DreamImports(hub.items)
        precondition(after.revisions != before.revisions && after.wechatTables?.count == 1)
        try await checkDreamImports(root: root, hub: hub, date: d, historical: historical, add: { id in
            try seed("message/message_0.db",
                "INSERT INTO \(table("p1")) VALUES (\(id),\(id+200),\(historical-id),1,'new archive',1)")
        })
        try hub.setWeChatScope(.init())
        try await wait(hub)
        try hub.setWeChatDreaming(false)
        try await wait(hub)
        precondition(reader.invoke(request)["error"] != nil && DreamImports(hub.items).revisions["wechat"] == nil)
        try hub.setWeChatDreaming(true)
        try await wait(hub)
        hub.setSelected("wechat", false)
        precondition(DaySignal.load(date: d, enabled: ["wechat"], root: root).isEmpty)
        precondition(!WeChatSnapshot.permitted(root) && reader.invoke(request)["error"] != nil)
        hub.setSelected("wechat", true)
        print(
            "PASS WeChat package, independent AI scope, direction, time bounds, deduplication, privacy, frequency and revocation"
        )
    }
    static func checkDreamImports(root: URL, hub: ConnectorHub, date: Date, historical: Int,
                                  add: @escaping (Int) throws -> Void) async throws {
        let base = root.appendingPathComponent("check-imports")
        let app = OddotStore(dataFolder: base.appendingPathComponent("desktop"))
        let library = MemoryStore(folder: base.appendingPathComponent("memory"))
        app.account = WorkAccount(signedIn: true)
        let now = Calendar.current.startOfDay(for: date).addingTimeInterval(36 * 3600)
        var clock = now
        let later = OddotStore(dataFolder: base.appendingPathComponent("later/desktop"))
        later.account = WorkAccount(signedIn: true)
        let deferred = DreamingEngine(clock: { clock }, sources: { ["wechat"] }, answer: { _ in
            preconditionFailure("Deferred setup must never call the model")
        })
        later.prepareFirstDream(engine: deferred)
        precondition(later.chooseFirstDream(nil, engine: deferred))
        let waiting = DreamRuntime(engine: deferred, hub: hub)
        waiting.tick(app: later, memories: library)
        precondition(!waiting.busy && !later.memoryReadOnly)
        waiting.runNow(app: later, memories: library)
        precondition(later.firstPanel == .sources && !waiting.busy)
        let todo = JournalTodo(text: "before")
        precondition(app.persist(todo))
        precondition(library.add(title: "before", body: "local"))
        let record = library.records[0]
        var selected = Set<String>()
        var imported = 0
        var cancel = false
        var runtime: DreamRuntime!
        let book = BriefingStore { _ in "Synthetic review" }
        let engine = DreamingEngine(book: book, clock: { clock }, sources: { selected }, initialDays: 7,
            answer: { prompt in
                precondition(app.memoryReadOnly && library.dreamWriting && app.dreamSafeAccess == .memory)
                precondition(!library.save(record) && !library.remove(record.id) && !library.error)
                precondition(!app.persist(JournalTodo(text: "blocked")))
                app.discardTodo(todo)
                precondition(app.desk.todos.contains { $0.id == todo.id })
                app.navigate(.page(.memory))
                precondition(app.section == .memory && library.matching("before").count == 1)
                app.navigate(.page(.work))
                precondition(app.section == .work)
                if prompt.contains("· late ·") {
                    imported += 1
                    if imported == 1 {
                        // Two arrivals while the model works become one follow-up.
                        for id in [12, 13] {
                            try add(id)
                            await hub.refreshAndWait()
                            runtime.tick(app: app, memories: library)
                        }
                    }
                    if cancel { runtime.setPaused(true, app: app) }
                }
                return #"{"summary":"ok","edits":[]}"#
            })
        func settle() async throws {
            for _ in 0..<500 where runtime.busy { try await Task.sleep(for: .milliseconds(20)) }
            precondition(!runtime.busy && !app.memoryReadOnly && !library.dreamWriting,
                         "stage \(runtime.running ?? "-") calls \(imported) issue \(runtime.issue ?? "-")")
        }
        // Finish a first run without WeChat, then authorize its existing snapshot.
        _ = try engine.command("dream_first", args: [:], app: app, memories: library)
        await engine.job?.value
        precondition(engine.failure == nil && !app.memoryReadOnly)
        var history = try DreamHistory.read(app.home)
        precondition(history.cursor == clock)
        history.deltaModeEnabled = true
        history.initialStart = clock.addingTimeInterval(-3600)
        try history.save(app.home)
        engine.sourceRoot = root
        selected = ["wechat"]
        runtime = DreamRuntime(engine: engine, hub: hub)
        clock.addTimeInterval(1)
        runtime.tick(app: app, memories: library)
        try await settle()
        let organized = runtime.history.seen.values.filter { $0.source == "wechat" }
        precondition(organized.count == 6 && imported == 2 && runtime.issue == nil,
                     "records \(organized.count) calls \(imported) issue \(runtime.issue ?? "-")")
        precondition(organized.filter { $0.at.timeIntervalSince1970 <= Double(historical) }.count == 3)
        precondition(runtime.history.manualAnchor == nil && runtime.history.cursor == clock)
        precondition(runtime.history.initialStart == history.initialStart && app.section == .work)
        precondition(DreamImports(hub.items).changes(since: runtime.history).isEmpty)
        // A fresh runtime recovers receipts without spending another model call.
        runtime = DreamRuntime(engine: engine, hub: hub)
        runtime.tick(app: app, memories: library)
        try await settle()
        runtime.runNow(app: app, memories: library)
        try await settle()
        precondition(imported == 2 && runtime.history.manualAnchor == clock)
        let anchor = runtime.history.manualAnchor
        clock.addTimeInterval(1)
        try add(14)
        await hub.refreshAndWait()
        app.homeAccess = .memory
        runtime.tick(app: app, memories: library)
        precondition(!runtime.busy)
        app.homeAccess = .full
        cancel = true
        runtime.tick(app: app, memories: library)
        try await settle()
        precondition(runtime.history.manualAnchor == anchor)
        precondition(runtime.paused && imported == 3 && !DreamImports(hub.items).changes(since: runtime.history).isEmpty)
        runtime.tick(app: app, memories: library)
        precondition(!runtime.busy)
        cancel = false
        runtime.runNow(app: app, memories: library)
        try await settle()
        precondition(imported == 4 && !runtime.paused && runtime.history.seen.values.filter { $0.source == "wechat" }.count == 7)
        precondition(library.save(record) && app.persist(todo) && app.dreamSafeAccess == .full)
        print("PASS Dreaming backfills old scoped WeChat records, coalesces arrivals, respects pause, unlocks writes and deduplicates on restart")
    }

    static func tryHours(_ root: URL, _ calendar: Calendar, _ from: Date, _ until: Date) -> Int? {
        try? WeChatSnapshot.messageHours(root: root, day: DateInterval(start: from, end: until), calendar: calendar).reduce(0,+)
    }
    static func wait(_ hub: ConnectorHub) async throws {
        for _ in 0..<200 where hub.refreshing { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!hub.refreshing)
    }
}
