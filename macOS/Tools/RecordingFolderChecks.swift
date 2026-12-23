import CryptoKit
import SwiftUI
import SQLite3

/// Run only from check-recording-folders.sh with an empty disposable HOME.
/// All screenshots are of offscreen views backed by generated metadata.
@main @MainActor enum RecordingFolderChecks {
    static func checkMeetingGrants() {
        var db: OpaquePointer?
        precondition(sqlite3_open(":memory:", &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let seed = """
        CREATE TABLE records(source TEXT,id TEXT,payload TEXT);
        WITH providers(name) AS (VALUES ('zoom-local:default'),('tencent-meeting:default'),
                                         ('zoom:default'),('tencent-report:default')),
             kinds(id,kind) AS (VALUES ('invite-a','calendar_invite'),('usage-b','app_usage'),('file-c','recording'))
        INSERT INTO records SELECT name,id,json_object('meta',json_object('kind',kind)) FROM providers,kinds;
        """
        precondition(sqlite3_exec(db,seed,nil,nil,nil) == SQLITE_OK)
        for grants: Set<String> in [[],["calendar"],["usage"],["calendar","usage"]] {
            let clause = MemoryTools.meetingFilter("tencent-meeting",allowed:grants)
            precondition(clause == MemoryTools.meetingFilter("zoom",allowed:grants))
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT COUNT(*) FROM records r WHERE 1" + clause
            precondition(sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK)
            precondition(sqlite3_step(stmt) == SQLITE_ROW)
            precondition(Int(sqlite3_column_int(stmt,0)) == 8 + 2*grants.count)
        }
        print("PASS local meeting projections follow live grants and preserve independent rows")
    }
    static func main() async throws {
        checkMeetingGrants()
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        precondition(home.path == ProcessInfo.processInfo.environment["JARVIS_TEST_RECORDING_HOME"])
        precondition(!fm.fileExists(atPath: ConnectorBridge.home.path))
        func makeFolder(_ url: URL) throws {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        func file(_ folder: URL, _ path: String) throws -> URL {
            let url = folder.appendingPathComponent(path)
            try makeFolder(url.deletingLastPathComponent())
            try Data("synthetic".utf8).write(to: url)
            return url
        }
        let id = "just-press-record"
        let jpr = RecordingFolder(id, saved: nil)!
        let tencent = RecordingFolder("tencent-meeting", saved: nil)!
        let zoom = RecordingFolder("zoom", saved: nil)!
        precondition(!jpr.custom && jpr.scan().unreadable)
        precondition(RecordingFolder(id, saved: "/") == nil)
        precondition(RecordingFolder(id, saved: home.path) == nil)
        precondition(RecordingFolder(id, saved: "relative") == nil)
        precondition(RecordingFolder("other", saved: nil) == nil)
        let bad = try file(jpr.url, "2026-12-19/19-01-07.m4a")
        let key = SHA256.hash(data: Data(bad.path.utf8)).map { String(format: "%02x", $0) }.joined()
        _ = try file(jpr.url, "2026.12.20/.clip.wav.icloud")
        _ = try file(jpr.url, "voice.M4A")
        _ = try file(jpr.url, "other/hidden.m4a")
        _ = try file(jpr.url, "2026-12-19/nested/skip.m4a")
        _ = try file(jpr.url, "notes.txt")
        _ = try file(tencent.url, "session/recording.mp4")
        _ = try file(tencent.url, "session/transcript.txt")
        _ = try file(zoom.url, "meeting/transcript.vtt")
        _ = try file(zoom.url, "meeting/chat.txt")
        _ = try file(zoom.url, "meeting/audio_only.m4a")
        _ = try file(zoom.url, "private.txt")
        let link = jpr.url.appendingPathComponent("2026-12-18")
        try fm.createSymbolicLink(at: link, withDestinationURL: zoom.url)
        try fm.createSymbolicLink(at: jpr.url.appendingPathComponent("link.m4a"), withDestinationURL: bad)
        let inventory = jpr.scan(skips: [key])
        precondition(inventory.found == 3 && inventory.skipped.map(\.path) == [bad.path])
        precondition(RecordingFolder(id, saved: link.path)!.scan().unreadable)
        precondition(tencent.scan().found == 1 && zoom.scan().found == 3)
        let override = home.appendingPathComponent("My Records")
        let custom = RecordingFolder(id, saved: override.path)!
        precondition(custom.custom && custom.scan().unreadable && custom.scan().found == 0)
        _ = try file(override, "another.caf")
        precondition(custom.scan().found == 1)
        let root = ConnectorBridge.home.appendingPathComponent(id)
        let settings = root.appendingPathComponent("settings.json")
        let status = root.appendingPathComponent("status.json")
        try makeFolder(root)
        func write(_ value: [String: Any], _ to: URL) throws {
            try JSONSerialization.data(withJSONObject: value).write(to: to, options: .atomic)
        }
        func inspect() -> ConnectorInfo { ConnectorBridge.inspect().first { $0.id == id }! }
        precondition(inspect().recordingLocation == jpr)
        try write(["folder": override.path], settings)
        precondition(inspect().recordingLocation == custom)
        try fm.removeItem(at: override)
        precondition(inspect().recordingLocation?.scan().unreadable == true)
        try write([:], settings)
        precondition(inspect().recordingLocation == nil)
        try fm.removeItem(at: settings)
        var local = ConnectorInfo.catalog.first { $0.id == "zoom" }!
        local.zoomLocalCalendar = true
        local.zoomLocalActivity = true
        precondition(local.localZoomArguments(zoom.url.path) ==
            ["zoom", "sync", "--local", "--folder", zoom.url.path, "--calendar", "--usage"])
        local.timing.file = override.path
        precondition(local.recordingLocation?.custom == true && local.recordingLocation?.readable == false)
        print("PASS default locations, inventory, symlinks, custom and unavailable bindings, Zoom options")
        NSApp = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let app = JarvisStore(dataFolder: home.appendingPathComponent("test-desktop"))
        app.english = false
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try makeFolder(folder)
        func capture(_ source: String, _ name: String) async throws {
            let size = NSSize(width: 720, height: 660)
            let rect = NSRect(origin: .zero, size: size)
            let win = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: .darkAqua)
            let content = ConnectorPanel(id: source).environmentObject(app)
                .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
            let view = NSHostingView(rootView: content)
            win.contentView = view
            view.frame = rect
            try await Task.sleep(for: .milliseconds(360))
            view.layoutSubtreeIfNeeded()
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 1320,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            win.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: rep) }
            try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
            win.close()
        }
        try await capture(id, "recordings-first")
        try await capture("tencent-meeting", "tencent-default")
        try await capture("zoom", "zoom-default")
        let now = Int(Date().timeIntervalSince1970)
        try write(["folder": jpr.url.path], settings)
        try write(["time": now, "last_partial": now, "completed": 2, "lines": 42,
                   "incomplete": 1, "incomplete_files": [key], "errors": [String: Int]()], status)
        let item = inspect()
        precondition(item.connected && !item.issue && item.skippedRecordings == 1 && item.lastSync != nil)
        let hub = ConnectorHub.shared
        hub.refresh()
        for _ in 0..<80 where hub.lastRefresh == nil {try await Task.sleep(for: .milliseconds(25))}
        precondition(hub.items.first(where: { $0.id == id })?.skippedRecordings == 1)
        try await capture(id, "recordings-partial")
        try write(["errors": ["icloud_unavailable": 1]], status)
        precondition(inspect().issue)
        print("PASS native initial and partial connected states, genuine connection error, four offline panels")
    }
}
