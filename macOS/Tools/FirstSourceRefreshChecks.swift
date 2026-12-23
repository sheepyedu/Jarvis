import Foundation
import SQLite3

@main struct FirstSourceRefreshChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(home.resolvingSymlinksInPath().path == fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path)
        let root = home.appendingPathComponent("Library/Application Support/Jarvis")
        let hub = ConnectorHub(defaults: UserDefaults(suiteName: UUID().uuidString)!, root: root)
        func save(_ file: String, _ contents: String) throws {
            let path = root.appendingPathComponent(file)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: path, options: .atomic)
        }
        func seed(_ file: String, _ sql: String) throws {
            let path = root.appendingPathComponent(file)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            precondition(sqlite3_open(path.path, &db) == SQLITE_OK)
            precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        var permissionsAllowed = false
        var loginAvailable = false
        var permissionChecks = 0
        var accountChecks = 0
        var signedIn = false
        let permissions = SystemPermissionStatus {
            permissionChecks += 1
            return .init(notifications: false, disk: permissionsAllowed ? .readable : .denied,
                         calendar: false, accessibility: false)
        }
        func recheck() async {
            await FirstDreamReadiness.refresh(permissions: permissions, hub: hub) {
                accountChecks += 1
                signedIn = loginAvailable
            }
            precondition(!hub.refreshing && hub.lastRefresh != nil)
        }
        func item(_ id: String) -> ConnectorInfo { hub.items.first { $0.id == id }! }
        func ready(checked: Bool = true) -> Bool {
            let selected = hub.items.filter { $0.dreamEnabled && $0.local == nil }
            return FirstDreamReadiness.canContinue(selected, hub: hub, checked: checked, signedIn: signedIn)
        }
        await recheck()
        precondition(!ready() && !signedIn && permissions.snapshot?.disk == .denied)
        loginAvailable = true
        permissionsAllowed = true
        await recheck()
        precondition(signedIn && permissions.snapshot?.disk == .readable && permissionChecks == 2 && accountChecks == 2)
        precondition(!ready(), "An empty selection must never start Dream")
        try save("messages/settings.json", "{}")
        await recheck()
        precondition(!ready() && item("messages").connected && item("messages").lastSync == nil)
        let success = #"{"last_attempt":15,"last_ok":15,"error":null}"#
        let failure = #"{"last_attempt":15,"last_ok":15,"error":"local_permission","errors":[]}"#
        try save("messages/status.json", success)
        await recheck()
        precondition(ready() && !ready(checked: false))
        loginAvailable = false
        await recheck()
        precondition(!ready() && !signedIn && accountChecks == 5 && permissionChecks == 5)
        loginAvailable = true
        print("PASS checked and unchecked states, cached sign-in in both directions, optional permissions, empty and unsynced selection")

        try save("whatsapp/settings.json", "{}")
        try save("whatsapp/status.json", success)
        try save("jarvis/background.json", """
            {"time":21,"sources":{"messages":{"ok":false,"error":"local_permission","at":15},
                                  "whatsapp":{"ok":false,"error":"local_permission","at":15}}}
            """)
        await recheck()
        precondition(ready() && !item("messages").issue && !item("whatsapp").issue)
        try save("messages/status.json", failure)
        await recheck()
        precondition(!ready() && item("messages").issue && !item("whatsapp").issue)
        precondition(hub.errorSettingsURL(for: "messages")?.absoluteString.hasSuffix("Privacy_AllFiles") == true)
        try save("messages/status.json", #"{"last_ok":15}"#)
        await recheck()
        precondition(!ready() && item("messages").issue, "last_ok alone cannot prove a successful retry")
        try save("messages/status.json", success)
        try save("jarvis/background.json", #"{"time":16,"sources":{"whatsapp":{"ok":false,"error":"source_changed"}}}"#)
        await recheck()
        precondition(!ready() && item("whatsapp").readFailure == .binding && !item("messages").issue)
        hub.setSelected("whatsapp", false)
        precondition(ready())
        hub.setSelected("whatsapp", true)
        precondition(!ready())
        try save("whatsapp/status.json", #"{"last_attempt":17,"last_ok":17,"error":null}"#)
        await recheck()
        precondition(ready())
        print("PASS tied, newer, older and incomplete receipts, retained last_ok with an error, independent opt-out and retry")

        let records = "connectors/records.sqlite3"
        try seed(records, """
            CREATE TABLE state(source TEXT,last_ok INTEGER,last_error TEXT,account TEXT);
            INSERT INTO state VALUES('usage:default',20,'usage_permission',NULL);
            """)
        let visits = "browser/visits.sqlite3"
        try save("browser/settings.json", #"{"profiles":["safari:One","chrome:Two"]}"#)
        try seed(visits, """
            CREATE TABLE progress(profile TEXT,last_ok INTEGER,last_attempt INTEGER,error TEXT);
            INSERT INTO progress VALUES('safari:One',21,21,NULL),('chrome:Two',18,21,'history_permission');
            """)
        await recheck()
        precondition(!ready() && item("browser").issue && item("usage").issue)
        precondition(item("browser").readFailure == .access && item("usage").readFailure == .access)
        try seed(records, "UPDATE state SET last_ok=22,last_error=NULL")
        await recheck()
        precondition(!ready() && item("browser").issue && !item("usage").issue)
        try seed(visits, "UPDATE progress SET last_ok=22,last_attempt=22,error=NULL")
        hub.refresh()
        precondition(!ready() && hub.refreshing)
        await recheck()
        precondition(ready())
        print("PASS one failed browser profile still blocks after App Usage recovers, concurrent refresh, successful retry")

        for id in ["messages", "whatsapp"] {
            let examples: [String:ConnectorReadFailure] = [
                "local_permission": .access, id + "_missing": .missing, id + "_unavailable": .unavailable,
                "unsupported_store": .schema, "unknown_store": .schema, "source_changed": .binding,
                "wrong_profile": .binding, "sync_busy": .busy
            ]
            for (code, expected) in examples {
                let data = Data("{\"error\":\"\(code)\"}".utf8)
                precondition(ConnectorReadFailure.receipt(data, for: id) == expected)
                precondition(ConnectorReadFailure.receipt(data, for: "gmail") == nil)
            }
        }
        precondition(ConnectorReadFailure.receipt(Data(#"{"error":"unknown_failure"}"#.utf8), for: "messages") == nil)
        print("PASS typed sync diagnostics and rejection of unrelated or unknown errors")
    }
}
