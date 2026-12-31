import Foundation
import SQLite3

/// Identical remote identifiers across independent caches must never alias.
enum MultiAccountChecks {
    enum Failure: Error { case failed(String) }

    static func run(root: URL) throws {
        let fm = FileManager.default
        let base = root.appendingPathComponent("multi/Library/Application Support/Jarvis")
        let now = Date(timeIntervalSince1970: 1_797_652_800)
        let stamp = ISO8601DateFormatter().string(from: now)
        let sec = Int(now.timeIntervalSince1970)
        var checked = 0
        func check(_ condition: Bool, _ message: String) throws {
            guard condition else { throw Failure.failed(message) }
            checked += 1
        }
        func write(_ path: String, _ value: String) throws {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
        }
        func cache(_ name: String, _ sql: String) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            let url = base.appendingPathComponent(name + ".sqlite3")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard sqlite3_open(url.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
            else { throw Failure.failed(name) }
        }
        func list() -> [ConnectorInfo] { ConnectorBridge.inspect(root: base) }
        func item(_ id: String) -> ConnectorInfo? { list().first { $0.id == id } }
        func fixture(_ provider: String, _ n: Int) throws {
            let prefix = n == 1 ? "" : "Accounts/account-\(provider)-\(n)/"
            let token = String(repeating: String(n), count: 32)
            try write(prefix + "connectors/connections/\(provider):default.ref", token)
            let marker = "evidence\(provider)\(n)"
            if provider == "notion" || provider == "gmail" {
                try cache(prefix + "connectors/records", """
                    CREATE TABLE IF NOT EXISTS state(source TEXT PRIMARY KEY,last_ok TEXT,last_error TEXT,account TEXT,window INT);
                    CREATE TABLE IF NOT EXISTS snapshot_options(source TEXT PRIMARY KEY,options TEXT);
                    CREATE TABLE IF NOT EXISTS records(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id));
                    INSERT INTO state VALUES('\(provider):default','\(stamp)',NULL,'account\(n)',20);
                    INSERT INTO records VALUES('\(provider):default','same','\(stamp)','{"title":"Shared","body":"\(marker)","meta":{"sent":true}}');
                    """)
            } else {
                try write(prefix + provider + "/settings.json", #"{"ids":["same"],"uid":"id\#(n)"}"#)
                try write(prefix + provider + "/use-token", "")
                try write(prefix + provider + "/status.json", #"{"ok":true,"time":\#(sec)}"#)
                if provider == "github" {
                    try cache(prefix + "github/events", """
                        CREATE TABLE events(repo,id,ts,mine,title,body);
                        CREATE TABLE repos(id,name,active,error);
                        INSERT INTO repos VALUES('same','Shared',1,NULL);
                        INSERT INTO events VALUES('same','id',\(sec*1000),1,'same','\(marker)');
                        """)
                } else {
                    try cache(prefix + "feishu/messages", """
                        CREATE TABLE messages(id,ts,mine,chat,sender,kind,deleted,text);
                        CREATE TABLE chats(id,name,active,error,mode,synced);
                        CREATE TABLE account(uid);
                        INSERT INTO account VALUES('me');
                        INSERT INTO chats VALUES('same','Shared',1,NULL,'p2p',1);
                        INSERT INTO messages VALUES('same',\(sec*1000),0,'same','them','text',0,'\(marker)');
                        """)
                }
            }
        }
        for bad in ["account-gmail-1","account-gmail-02","account-gmail-2/..","account-x-2","account-notion-+2","account-gmail-1000000000"] {
            try check(ConnectorAccount(bad) == nil && MemoryTools.projection(bad) == nil, "invalid ID")
        }
        try check(list().allSatisfy { $0.id == $0.provider }, "fresh install")
        try write("connectors/connections/notion:default.ref", String(repeating: "a", count: 32))
        try check(item("account-notion-2") == nil, "authorization without sync")
        let providers = ["notion", "feishu", "github", "gmail"]
        var ids = Set<String>()
        for (i, p) in providers.enumerated() {
            let id = "account-\(p)-2"
            try check(item(id) == nil, "premature availability")
            try fixture(p, 1)
            try check(item(id)?.connected == false && item(id)?.en.hasPrefix("Another ") == true, "availability " + p)
            try check(item(id)?.zh.hasPrefix("其他") == true && item(id)?.provider == p, "localized name")
            for next in providers.dropFirst(i + 1) { try check(item("account-\(next)-2") == nil, "unrelated provider") }
            try check(ConnectorAccount.arguments(p, "--setup") == ["--connector","--setup"], "original route")
            try check(ConnectorAccount.arguments(id, "--setup") == ["--connector","--account",id,"--setup"], "profile route")
            try check(SetupRequest(source:id, operation:"inventory").wireRequest().source == p, "setup payload")
            try check(ConnectorAccount.guide("--connector --cli status", source:id) == "--connector --account \(id) --cli status", "command")
            try fixture(p, 2)
            try check(item(id)?.enabled == true && item("account-\(p)-3")?.connected == false, "next account " + p)
            ids.formUnion([p, id])
            let scopes = WorkSourceScope.snapshot([id], root: base)
            try check(scopes.count == 1 && scopes[id] != nil && scopes[id] != WorkSourceScope.snapshot([p], root:base)[p], "grant " + p)
            let tools = MemoryTools(root: base, includePrivate: true, sources: [id])
            try check(tools.allowedDatabases == [id], "MCP grant")
            func search(_ key: String) throws -> String {
                let reply = tools.invoke(["name":"database_search","arguments":["source":key,"query":"evidence"]])
                return String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
            }
            let text = try search(id)
            try check(text.contains("evidence\(p)2") && !text.contains("evidence\(p)1"), "search " + p)
            try check(try !search(p).contains("evidence\(p)1"), "grant cannot expand " + p)
            guard let extra = item(id) else { throw Failure.failed("missing account") }
            if p == "gmail" || p == "notion" {
                let action = try DreamSyncRun(root:base, home:root).due(extra, at:now.addingTimeInterval(1800))
                try check(action?.id == id && action?.arguments == ["sync",p], "cloud routing " + p)
            } else {
                try check(extra.appRefreshDue(now.addingTimeInterval(1800), previous:nil), "scheduled " + p)
            }
        }
        let pending = "Accounts/account-feishu-3/"
        try write(pending + "connectors/connections/feishu:default.ref", String(repeating:"c",count:32))
        try write(pending + "feishu/use-token", "")
        try check(item("account-feishu-3")?.awaitingSelection == true && item("account-feishu-4")?.connected == false, "resume and add independently")
        try write("feishu/status.json", #"{"time":123456,"errors":["sync"]}"#)
        try check(item("account-feishu-3")?.awaitingSelection == true && item("account-feishu-2")?.enabled == true, "failed primary refresh")
        try check(item("account-feishu-4")?.connected == false && item("account-feishu-3")?.zh != item("account-feishu-4")?.zh, "distinct resume and add")
        try write("connectors/connections/feishu:default.ref", "off")
        try check(item("account-feishu-3")?.awaitingSelection == true && item("account-feishu-4")?.connected == false, "primary revoked")
        try write("Accounts/account-feishu-4/connectors/connections/feishu:default.ref", String(repeating:"d",count:32))
        try check(list().filter { $0.provider == "feishu" && $0.awaitingSelection }.count == 2, "independent incomplete authorizations")
        try check(item("account-feishu-5")?.connected == false && item("account-feishu-3")?.enabled == false, "unfinished access never enabled")
        try write("Accounts/account-feishu-4/connectors/connections/feishu:default.ref", "off")
        try write("connectors/connections/feishu:default.ref", String(repeating:"1",count:32))
        try write("feishu/status.json", #"{"time":\#(sec),"errors":[]}"#)
        try check(item("account-feishu-3")?.awaitingSelection == true, "recovered primary")
        try write(pending + "connectors/connections/feishu:default.ref", "off")
        try check(item("account-feishu-3") == nil && item("account-feishu-5")?.connected == false, "retire old slot")
        let all = list()
        try check(Set(all.map(\.id)).count == all.count, "catalog collision")
        let input = try DreamInputs.read(root:base,sources:ids,start:now.addingTimeInterval(-1),end:now.addingTimeInterval(1))
        try check(input.unavailable.isEmpty && input.rows.count == ids.count, "inputs \(input.unavailable)")
        try check(Set(input.rows.map(\.ref)).count == ids.count, "evidence IDs")
        let direct = Set(input.rows.compactMap(\.directKey))
        let contacts = try PeopleReader.read(root: base.appendingPathComponent("Accounts/account-feishu-2/feishu"), source:"account-feishu-2")
        try check(contacts.first?.contactKey == PeopleReader.key("same", source:"account-feishu-2"), "secondary Feishu import")
        try check(direct.count == 2 && direct.contains(PeopleReader.key("same")), "contact IDs")
        var review = ReviewActivitySelection("")
        review.selectAll(true, in: all.filter(\.connected))
        try check(ReviewActivitySelection(review.stored).readable(in:all) == ids, "review prefs")
        let signals = DaySignal.load(date: now, enabled:ids, root:base)
        try check(signals.count == ids.count && signals.allSatisfy { $0.count == 1 }, "review totals")
        try check(Set(ConnectorBridge.updates(all, now:now, root:base).map(\.id)) == ids, "digests")
        try ConnectorTiming.save(["account-gmail-2": ConnectorTiming(enabled:false)], root:base)
        try check(item("account-gmail-2")?.enabled == false && item("gmail")?.enabled == true, "disabled one")
        try check(MemoryTools(root:base,includePrivate:true,sources:ids).allowedDatabases == ids.subtracting(["account-gmail-2"]), "revoke")
        let schedule = ["Label":"local.jarvis.connector.sync",
                        "ProgramArguments":[ConnectorInfo.helper.appendingPathComponent("Contents/MacOS/MemoraX Work").path,
                                            "--connector","timed","account-github-2","account-feishu-2","account-gmail-2"]] as [String: Any]
        let job = root.appendingPathComponent("multi/Library/LaunchAgents/local.jarvis.connector.sync.plist")
        try fm.createDirectory(at:job.deletingLastPathComponent(),withIntermediateDirectories:true)
        try PropertyListSerialization.data(fromPropertyList:schedule,format:.binary,options:0).write(to:job)
        try check(item("github")?.scheduled == false && item("account-github-2")?.scheduled == true, "independent schedule")
        try check(item("account-feishu-2")?.appRefreshable == false && item("account-gmail-2")?.scheduled == false, "no double scheduling")
        try fixture("notion", 3)
        try check(item("account-notion-4")?.connected == false, "fourth")
        try write("Accounts/account-notion-2/connectors/connections/notion:default.ref", "off")
        try check(item("account-notion-2") == nil && item("notion")?.enabled == true, "disconnect extra")
        try check(!MemoryTools(root:base,includePrivate:true,sources:ids).allowedDatabases.contains("account-notion-2"), "revoke live grant")
        try check(WorkSourceScope.snapshot(["account-notion-2"],root:base).isEmpty, "no stale Work scope")
        try write("connectors/connections/notion:default.ref", "off")
        try check(item("account-notion-4")?.connected == false && item("account-notion-3")?.enabled == true, "disconnect primary")
        try fm.createSymbolicLink(at:base.appendingPathComponent("Accounts/account-feishu-8"),withDestinationURL:base)
        try check(item("account-feishu-8") == nil, "symlink")
        print("PASS multi-account \(checked) checks")
    }
}
