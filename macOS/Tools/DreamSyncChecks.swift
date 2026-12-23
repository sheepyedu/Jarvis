import Foundation
import CryptoKit
import SQLite3

/// A stand-alone command. All paths are temporary, and both launchd and execution
/// are injected fakes. No account, data source, provider process, or app is opened.
@main enum DreamSyncChecks {
    enum Failure: Error { case failed(String) }

    static func main() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("JarvisSync-" + UUID().uuidString)
        let root = home.appendingPathComponent("Library/Application Support/Jarvis")
        try fm.createDirectory(at: root.appendingPathComponent("connectors"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }

        func check(_ ok: Bool, _ note: String) throws {
            guard ok else { throw Failure.failed(note) }
        }
        func fixture(_ sql: String) throws {
            let file = root.appendingPathComponent("connectors/records.sqlite3")
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(file.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
            else { throw Failure.failed("fixture") }
        }
        func touch(_ file: URL, executable: Bool = false) throws {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
            if executable { try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path) }
        }
        let worker = DreamSyncRun(root: root, home: home)
        let initial = Date(timeIntervalSince1970: 1_797_652_800)
        let now = initial.addingTimeInterval(1200)
        let items = ConnectorInfo.catalog.map { item in
            var v = item
            v.connected = true
            v.lastSync = initial
            if v.id == "zoom" {
                v.zoomDays = 7
                v.zoomChat = true
            }
            return v
        }
        // An interval is not permission. Unconnected and paused sources never start.
        for item in ConnectorInfo.catalog + [ConnectorInfo.wechat] {
            let expected = item.id == "x" ? 0 : 20
            try check(item.intervalMinutes == expected && item.syncInterval == Double(expected*60) && !item.timed, "Unbound default \(item.id)")
            var off = item
            off.connected = true
            off.selected = false
            try check(!off.timed, "Disabled \(item.id)")
            off.selected = true
            off.paused = true
            try check(!off.timed, "Paused \(item.id)")
            off.paused = false
            off.timing.minutes = 0
            try check(!off.timed && off.intervalMinutes == 0, "Manual \(item.id)")
        }
        let browser = items.first { $0.id == "browser" }!
        try check(!browser.appRefreshDue(now.addingTimeInterval(-1), previous:nil), "No early local read")
        try check(browser.appRefreshDue(now, previous:nil), "New local default")
        try check(!browser.appRefreshDue(now, previous:now.addingTimeInterval(-1)), "Do not retry on wake")
        var owned = browser
        owned.scheduled = true
        try check(!owned.appRefreshable, "Never duplicate launchd jobs")
        var guarded = items.first { $0.id == "orca" }!
        try check(!guarded.timed, "Orca requires explicit permission")
        guarded.timing.orcaLink = true
        try check(guarded.appRefreshable, "Selected Orca uses app timer")
        var event = items.first { $0.id == "x" }!
        try check(!event.timed && !event.appRefreshable, "X uses manual archives")
        event.timing.minutes = -1
        try check(!event.timed && event.intervalMinutes == 0 && event.timing.minutes == -1, "Legacy rule retained but not offered for ZIP")
        var eml = items.first { $0.id == "eml" }!
        try check(!eml.timed && eml.needsSyncLocation, "Never infer a mail file")
        eml.timing.file = root.appendingPathComponent("chosen.eml").path
        try check(eml.appRefreshDue(now, previous:nil), "Bound mail default")
        for name in ["zoom","tencent-meeting"] {
            var meeting = items.first { $0.id == name }!
            try check(!meeting.appRefreshable, "No local access from a report or cloud sync")
            meeting.localMeetingSync = initial
            meeting.localMeetingAccount = "unrecognized"
            try check(!meeting.appRefreshable, "Unknown custom binding")
            let prefix = name == "zoom" ? "zoom-local:" : "tencent-local:"
            let folder = RecordingFolder.standard(name)!
            meeting.localMeetingAccount = SHA256.hash(data: Data((prefix + folder.path).utf8)).map { String(format:"%02x",$0) }.joined()
            try check(meeting.appRefreshDue(now, previous:nil), "Verified default folder")
            meeting.timing.file = root.appendingPathComponent("custom").path
            try check(meeting.recordingLocation?.custom == true && meeting.appRefreshable, "Retain custom path")
        }
        let prefs = root.appendingPathComponent(ConnectorTiming.path)
        try fm.createDirectory(at:prefs.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(#"{"browser":{"minutes":0},"github":{"enabled":false},"messages":{"minutes":37},"x":{"minutes":-1},"usage":{"enabled":true}}"#.utf8).write(to:prefs)
        let restored = try ConnectorTiming.load(root)
        try check(restored["browser"]?.minutes == 0 && restored["github"]?.enabled == false &&
                  restored["messages"]?.minutes == 37 && restored["x"]?.minutes == -1 &&
                  restored["usage"]?.minutes == nil, "Sparse legacy settings")
        try fm.removeItem(at:prefs)
        print("PASS: defaults, manual and disabled, per-source eligibility, dual Zoom, report-only Tencent, EML and old sparse settings")
        let eligible = items.filter(DreamSyncRun.candidate)
        try check(Set(eligible.map(\.id)) == ["gmail", "imap", "notion", "calendar", "zoom"], "Allowed jobs")
        var schema = """
            CREATE TABLE state(source TEXT PRIMARY KEY,account TEXT,last_ok TEXT,last_error TEXT,window INTEGER);
            CREATE TABLE snapshot_options(source TEXT PRIMARY KEY,options TEXT);
            INSERT INTO snapshot_options VALUES('zoom:default','{"days":7,"chat":true}'),
                ('calendar:default','{"include":["chosen"]}');
            """
        for item in eligible {
            schema += "INSERT INTO state VALUES('\(item.id):default','account-test','2026-12-19T04:00:00Z',NULL,30);"
        }
        try fixture(schema)
        let calendar = eligible.first { $0.id == "calendar" }!
        let gmail = eligible.first { $0.id == "gmail" }!
        let zoom = eligible.first { $0.id == "zoom" }!
        try check(try worker.due(calendar, at: now)?.arguments == ["calendar", "sync"], "Calendar uses embedded reader")
        for item in eligible {
            try check(try worker.due(item, at: now.addingTimeInterval(-1)) == nil, "Too soon")
            try check(try worker.due(item, at: now) != nil, "Boundary \(item.id)")
        }
        try check(
            try worker.due(zoom, at: now)?.arguments == ["zoom", "sync", "--days", "7", "--chat"], "Zoom options")
        var manual = gmail
        manual.timing.minutes=0
        try check(!DreamSyncRun.candidate(manual),"manual sources must never become due")
        var custom=gmail
        custom.timing.minutes=37
        try check(try worker.due(custom,at:initial.addingTimeInterval(2219))==nil,"custom early")
        try check(try worker.due(custom,at:initial.addingTimeInterval(2220)) != nil,"custom due")
        var changed = zoom
        changed.zoomChat = false
        try check(try worker.due(changed, at: now) == nil, "Changed account or options")
        changed.zoomDays = nil
        try check(!DreamSyncRun.candidate(changed), "Local-only Zoom")
        for key in [\ConnectorInfo.paused, \.scheduled, \.legacySchedule] {
            var item = gmail
            item[keyPath: key] = true
            try check(!DreamSyncRun.candidate(item), "Busy or disabled")
        }
        for key in [\ConnectorInfo.connected, \.selected] {
            var item = gmail
            item[keyPath: key] = false
            try check(!DreamSyncRun.candidate(item), "Scope")
        }
        let pause = root.appendingPathComponent("gmail/paused")
        try touch(pause)
        try check(try worker.due(gmail, at: now) == nil, "Pause marker")
        try fm.removeItem(at: pause)
        let plist = home.appendingPathComponent("Library/LaunchAgents/local.jarvis.gmail.sync.plist")
        try touch(plist)
        try check(try worker.due(gmail, at: now) == nil, "Registered schedule")
        try fm.removeItem(at: plist)
        try fixture("UPDATE state SET last_error='account_changed' WHERE source='gmail:default';")
        try check(try worker.due(gmail, at: now) == nil, "Failed account binding")
        try fixture("UPDATE state SET last_error='ReadTimeout' WHERE source='gmail:default';")
        var retry = gmail
        retry.issue = true
        try check(try worker.due(retry, at: now) != nil, "Transient provider error")
        for code in ["SSLEOFError","ConnectionResetError","ConnectionAbortedError","BrokenPipeError","gaierror",
                     "SSLCertVerificationError","SSLError","imap_login_rejected","account_changed","not_connected"] {
            let transient = ["SSLEOFError","ConnectionResetError","ConnectionAbortedError","BrokenPipeError","gaierror"].contains(code)
            try fixture("UPDATE state SET last_error='\(code)' WHERE source IN ('gmail:default','imap:default');")
            for var item in eligible where item.id == "gmail" || item.id == "imap" {
                item.issue = true
                let action = try worker.due(item, at: now)
                try check((action != nil) == transient, "Mail retry policy \(item.id), \(code)")
                try check(try worker.due(item, at: initial.addingTimeInterval(10)) == nil, "Respect cadence")
                item.timing.minutes = 0
                try check(try worker.due(item, at: now) == nil, "No automatic retry for manual accounts")
            }
        }
        try fixture("UPDATE state SET last_error=NULL WHERE source IN ('gmail:default','imap:default');")
        print("PASS legacy TLS EOF and interrupted mail retry, certificate and login failures stay blocked")
        try fixture("UPDATE state SET account=NULL WHERE source='imap:default';")
        let run: @Sendable (Date) async throws -> [String: Bool] = { date in
            try await worker.refresh(
                items: items + [gmail], now: { date }, permitted: { $0 != "calendar" },
                scheduled: { $0 == "notion" },
                execute: { action, _ in
                    try? await Task.sleep(for: .milliseconds(50))
                    return action.id == "gmail" ? .ok : .transport
                })
        }
        async let a = run(now)
        async let b = run(now)
        let results = try await [a, b]
        try check(
            results.filter(\.isEmpty).count == 1 && results.contains(["gmail": true, "zoom": false]),
            "No duplicate concurrent scheduler")
        try check(try await run(now.addingTimeInterval(1199)).isEmpty, "Retry throttling after restart")
        try check(try await run(now.addingTimeInterval(1200)) == ["gmail": true, "zoom": false], "New interval")
        let journalURL = root.appendingPathComponent("dreaming/sync-v1.json")
        let journal = try String(contentsOf: journalURL, encoding: .utf8)
        try check(
            journal.contains("transport") && !journal.contains("account-test") && !journal.contains("chosen"),
            "Only sanitized error category in status file")
        let legacy = """
            {"gmail":{"started":\(now.timeIntervalSinceReferenceDate),"success":true},
             "zoom":{"started":\(now.timeIntervalSinceReferenceDate),"success":false}}
            """
        try Data(legacy.utf8).write(to: journalURL)
        let action = DreamSyncRun.Action(id: "gmail", arguments: ["sync", "gmail"])
        try check(worker.resolveRuntime() == nil, "No desktop fallback")
        try check(
            await DreamSyncRun.launch(action, runtime: nil, permitted: { _ in true }) == .missingRuntime,
            "No runtime must fail closed")
        try check(try await run(now).isEmpty, "No legacy runtime fallback")
        try check(ConnectorRuntime.resolve(home:home) == nil, "Cannot substitute an external executable")
        print("PASS: sync scope, concurrency, options, retry interval, signed bundle, no legacy interpreter and error privacy.")
    }
}
