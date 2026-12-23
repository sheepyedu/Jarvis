import CryptoKit
import Foundation
import SQLite3

/// A standalone fixture for the already-exported SQLite format. No external
/// reader, account, platform installation or real profile is involved.
@MainActor enum WeChatSnapshotChecks {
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
        try hub.setWeChatDreaming(false)
        try await wait(hub)
        precondition(reader.invoke(request)["error"] != nil)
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
    static func tryHours(_ root: URL, _ calendar: Calendar, _ from: Date, _ until: Date) -> Int? {
        try? WeChatSnapshot.messageHours(root: root, day: DateInterval(start: from, end: until), calendar: calendar).reduce(0,+)
    }
    static func wait(_ hub: ConnectorHub) async throws {
        for _ in 0..<200 where hub.refreshing { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!hub.refreshing)
    }
}
