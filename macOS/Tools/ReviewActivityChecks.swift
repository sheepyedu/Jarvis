import AppKit
import SQLite3
import SwiftUI

/// Synthetic data only. Both file locations and preferences are private to the test.
@main @MainActor enum ReviewActivityChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ReviewFixtures-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let sources = Set(ReviewActivitySelection.ids).subtracting(["wechat"]).subtracting(ExtraSource.ids)
        precondition(ReviewActivitySelection.ids.contains("wechat"))
        precondition(sources == Set(ConnectorInfo.catalog.map(\.id)))
        var checkAll=ReviewActivitySelection("")
        let visibleItems=ConnectorInfo.catalog + ExtraSource.native.map{$0.item(root)}
        precondition(!checkAll.allSelected(in:visibleItems))
        checkAll.selectAll(true,in:visibleItems)
        precondition(checkAll.allSelected(in:visibleItems) && checkAll.sources==Set(visibleItems.map(\.id)))
        precondition(checkAll.readable(in:visibleItems).isEmpty)
        checkAll.selectAll(false,in:visibleItems)
        precondition(checkAll.sources.isEmpty)
        let original = ReviewActivitySelection(ReviewActivitySelection.standard)
        precondition(original.sources == ["messages", "whatsapp", "browser", "github"])
        let defaults = UserDefaults(suiteName: "review-test-" + root.lastPathComponent)!
        defer { defaults.removePersistentDomain(forName: "review-test-" + root.lastPathComponent) }
        let key = ReviewActivitySelection.key
        func read() -> ReviewActivitySelection {
            ReviewActivitySelection(defaults.string(forKey: key) ?? ReviewActivitySelection.standard)
        }
        precondition(read() == original)
        defaults.set("", forKey: key)
        precondition(read().sources.isEmpty)
        defaults.set("calendar,github,calendar,local-demo,wechat", forKey: key)
        precondition(read().stored == "github,wechat,calendar")
        let choices = ReviewActivitySelection(ReviewActivitySelection.ids.joined(separator: ","))
        var items = ConnectorInfo.catalog
        for i in items.indices {
            items[i].connected = items[i].id != "claude"
            items[i].paused = items[i].id == "feishu"
            items[i].selected = items[i].id != "browser"
            items[i].issue = items[i].id == "gmail"
            if items[i].id == "orca" { items[i].timing.orcaLink = true }
        }
        precondition(choices.enabled(in: items) == sources.subtracting(["claude", "feishu", "browser"]))
        precondition(choices.readable(in: items) == sources.subtracting(["claude", "feishu", "browser", "gmail"]))
        precondition(original.readable(in: items) == ["messages", "whatsapp", "github"])
        print("PASS: old default, empty and saved choices, unsupported IDs, independent connector scope and issues.")

        func file(_ path: String) throws -> URL {
            let value = root.appendingPathComponent(path)
            try fm.createDirectory(at: value.deletingLastPathComponent(), withIntermediateDirectories: true)
            return value
        }
        func sql(_ path: String, _ script: String) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open(try file(path + ".sqlite3").path, &db) == SQLITE_OK,
                sqlite3_exec(db, script, nil, nil, nil) == SQLITE_OK
            else { throw CocoaError(.fileWriteUnknown) }
        }
        let start = 1_797_523_200_000  // 2026-12-18 00:00 UTC+8
        let stop = start + 86_400_000
        let noon = start + 43_200_000
        var china = Calendar(identifier: .gregorian)
        china.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day = Date(timeIntervalSince1970: Double(start) / 1000)
        precondition(china.component(.hour, from: day) == 0)
        func load(_ allowed: Set<String>, date: Date? = nil, calendar: Calendar? = nil) -> [DaySignal] {
            DaySignal.load(date: date ?? day, enabled: allowed, root: root, calendar: calendar ?? china)
        }
        precondition(load(sources).isEmpty)
        let stamp = ISO8601DateFormatter().string(from: day.addingTimeInterval(43200))
        var shared = """
            CREATE TABLE state(source TEXT PRIMARY KEY,last_ok TEXT,last_error TEXT);
            CREATE TABLE records(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id));
            """
        for id in ["gmail", "imap", "eml", "calendar", "usage", "notion", "zoom-local", "tencent-report"] {
            shared += """
                INSERT INTO state VALUES ('\(id):default','\(stamp)',NULL);
                INSERT INTO records VALUES
                    ('\(id):default','1','\(stamp)','{"title":"PRIVATE-TITLE","body":"SECRET-BODY"}'),
                    ('\(id):default','2','\(stamp)','{"meta":{"private":true}}'),
                    ('\(id):default','3','\(stamp)','{"meta":{"time_basis":"file_mtime"}}'),
                    ('\(id):default','4','not-a-time','{}'),
                    ('\(id):default','5','\(stamp)','invalid');
                """
        }
        try sql("connectors/records", shared)
        try sql(
            "browser/visits",
            """
            CREATE TABLE progress(profile,error);
            CREATE TABLE visits(profile,id,ts,host,title,remote);
            INSERT INTO progress VALUES ('p',NULL),('q','error');
            INSERT INTO visits VALUES ('p',0,\(start-1),'SECRET',NULL,0),('p',1,\(noon),'SECRET',NULL,0),
            ('p',2,\(noon),'SECRET',NULL,1),('q',3,\(noon),'SECRET',NULL,0),('p',4,\(stop),'SECRET',NULL,0);
            """)
        for id in ["messages", "whatsapp"] {
            try sql(
                id + "/events",
                """
                CREATE TABLE events(chat_id,id,chat,ts,mine,body,attachment,kind);
                INSERT INTO events VALUES
                    ('x','1','SECRET',\(noon),1,'SECRET',0,'text'),
                    ('x','2','SECRET',\(noon),0,'SECRET',0,'text'),
                    ('x','3','SECRET',\(noon),1,'SECRET',1,'text'),
                    ('x','4','SECRET',\(noon),1,'SECRET',0,'reaction');
                """)
        }
        try sql(
            "feishu/messages",
            """
            CREATE TABLE messages(id,ts,mine,chat,sender,kind,deleted,text);
            CREATE TABLE chats(id,name,active,error);
            CREATE TABLE account(uid);
            INSERT INTO account VALUES('me');
            INSERT INTO chats VALUES('a','SECRET',1,NULL),('b','SECRET',0,NULL);
            INSERT INTO messages VALUES
                ('a',\(noon),1,'a','me','post',0,'SECRET'),
                ('b',\(noon),1,'b','me','text',0,'SECRET'),
                ('c',\(noon),1,'a','me','text',1,'SECRET'),
                ('d',\(noon),1,'a','other','text',0,'SECRET'),
                ('e',\(noon),0,'a','other','text',0,'SECRET');
            """)
        try sql(
            "github/events",
            """
            CREATE TABLE events(repo,id,ts,mine,title,body);
            CREATE TABLE repos(id,name,active,error);
            INSERT INTO repos VALUES('a','SECRET',1,NULL),('b','SECRET',0,NULL);
            INSERT INTO events VALUES ('a','e',\(noon),1,'SECRET','SECRET'),('a','f',\(noon),0,'SECRET','SECRET'),
                 ('b','g',\(noon),1,'SECRET','SECRET');
            """)
        try sql(
            "codex/refs",
            """
            CREATE TABLE threads(id,host,cwd,updated,subagent,history);
            INSERT INTO threads VALUES
                ('a','local','/SECRET',\(noon),0,'SECRET'),('b','server','/SECRET',\(noon),0,'SECRET'),
                ('c','local','/SECRET',\(noon),1,'SECRET');
            """)
        try sql(
            "local_agents/refs",
            """
            CREATE TABLE refs(kind,id,project,updated,ready);
            INSERT INTO refs VALUES
                ('orca','a','/SECRET',\(noon),1),('claude','b','/SECRET',\(noon),1),
                ('antigravity','c','/SECRET',\(noon),1),('orca','d','/SECRET',\(noon),0);
            """)
        let x = try file("x/settings.json")
        try Data(#"{"account":"me","kinds":["post","like"]}"#.utf8).write(to: x)
        try sql(
            "x/events",
            """
            CREATE TABLE events(account,kind,id,published,source,first_seen,author,body);
            INSERT INTO events VALUES
                ('me','like',1,NULL,'extension',\(noon),'other','SECRET'),
                ('me','like',2,\(noon),'archive',\(noon),'other','SECRET'),
                ('me','history',3,NULL,'extension',\(noon),'other','SECRET'),
                ('other','post',4,\(noon),'archive',NULL,'other','SECRET'),
                ('me','post',5,\(noon),'archive',NULL,'other','SECRET');
            """)
        try sql("just-press-record/events", """
            CREATE TABLE recordings(id,done,basis);
            CREATE TABLE lines(id,recording,ts,start,speaker,kind,body);
            INSERT INTO recordings VALUES ('a',1,'filename'),('b',0,'filename');
            INSERT INTO lines VALUES ('1','a',\(noon),0,'我','闲聊','SECRET'),('2','b',\(noon),0,'我','闲聊','SECRET');
            """)
        // Exercise pre-migration and versioned Notion databases separately.
        precondition(load(["notion"]).first?.count == 1)
        let previous = ISO8601DateFormatter().string(from:day.addingTimeInterval(3600))
        try sql("connectors/records","""
            CREATE TABLE notion_edits(source TEXT,id TEXT,stamp TEXT,payload TEXT,PRIMARY KEY(source,id,stamp));
            INSERT INTO notion_edits VALUES
                ('notion:default','1','\(previous)','{}'),
                ('notion:default','1','\(stamp)','{}'),
                ('notion:default','2','\(previous)','{}'),
                ('notion:default','gone','\(previous)','{}'),
                ('notion:default','5','\(previous)','{}');
            """)
        let revisions=load(["notion"])
        precondition(revisions.first?.count==2 && revisions.first?.hours[1]==1 && revisions.first?.hours[12]==1)
        try sql("connectors/records","DELETE FROM notion_edits")
        for source in ExtraSource.all {
            try sql(source.id+"/snapshot","CREATE TABLE events(id,ts,mine,title,body); INSERT INTO events VALUES('a',\(noon),0,'Hello','Secret'),('b',\(noon),1,'Hi','Text')")
            precondition(load([source.id]).first?.count==2,source.id)
        }
        print("PASS: Notion historical revisions, current scope, private, invalid and duplicate exclusions, eight additional sources.")
        let rows = load(sources)
        precondition(rows.map(\.id) == ReviewActivitySelection.ids.filter { sources.contains($0) }, "\(rows.map(\.id))")
        precondition(rows.allSatisfy { signal in
            let count = ["messages","whatsapp","feishu"].contains(signal.id) ? 2 : 1
            return signal.count == count && signal.hours.count == 24 && signal.hours[12] == count
        })
        for en in [false, true] {
            let summary = rows.map { $0.summary(en) }.joined(separator: "\n")
            precondition(!summary.contains("SECRET") && !summary.contains("PRIVATE-TITLE"))
            precondition(Set(rows.map { $0.title(en) }).count == rows.count)
        }
        precondition(load([]).isEmpty && load(["wechat", "custom"]).isEmpty)
        precondition(load(["browser", "messages"]).map(\.id) == ["browser", "messages"])
        precondition(load(sources, date: day.addingTimeInterval(3 * 86400)).allSatisfy { $0.count == 0 })
        try Data().write(to: file("local_agents/paused"))
        precondition(load(["claude", "antigravity", "orca"]).isEmpty)
        try Data("{}".utf8).write(to: x)
        precondition(load(["x"]).isEmpty)
        try sql("connectors/records", "UPDATE state SET last_error='error' WHERE source='gmail:default'")
        precondition(load(["gmail"]).isEmpty)
        print(
            "PASS: 19 real SQLite schema projections, exact counts, scope, pauses, dates, unavailable cache and count-only summaries."
        )

        try sql(
            "browser/visits",
            """
            INSERT INTO visits VALUES ('p',6,\(start),'SECRET',NULL,0),('p',7,\(stop-1),'SECRET',NULL,0);
            """)
        let web = load(["browser"])[0]
        precondition(web.count == 3 && web.hours[0] == 1 && web.hours[12] == 1 && web.hours[23] == 1)
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        for epoch in ["2026-11-01T05:30:00Z", "2026-11-01T06:30:00Z", "2026-03-08T06:59:00Z", "2026-03-08T07:01:00Z"]
        {
            let date = ISO8601DateFormatter().date(from: epoch)!
            try sql(
                "browser/visits",
                "INSERT INTO visits VALUES('p',8,\(Int(date.timeIntervalSince1970*1000)),'SECRET',NULL,0)")
        }
        let fall = load(
            ["browser"], date: ISO8601DateFormatter().date(from: "2026-11-01T19:00:00Z")!, calendar: newYork)[0]
        let spring = load(
            ["browser"], date: ISO8601DateFormatter().date(from: "2026-03-08T19:00:00Z")!, calendar: newYork)[0]
        precondition(fall.hours[1] == 2 && spring.hours[1] == 1 && spring.hours[2] == 0 && spring.hours[3] == 1)
        print("PASS: inclusive midnight, exclusive next midnight, local time zone, 23-hour and 25-hour days.")
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try await render(root: root, out: out, items: items, rows: rows)
    }

    static func render(root: URL, out: URL, items: [ConnectorInfo], rows: [DaySignal]) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 530), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        var count = 0
        func sample<V: View>(_ view: V, _ width: CGFloat, _ name: String, _ dark: Bool) async throws {
            let content = view.frame(width: width).padding(12).background(DeskBackground())
                .environmentObject(app)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.locale, app.locale)
            let host = NSHostingView(rootView: content)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            try await Task.sleep(for: .milliseconds(120))
            let height = ceil(host.fittingSize.height)
            let size = NSSize(width: width + 24, height: height)
            precondition(host.fittingSize.width == size.width && (130...900).contains(height), name)
            window.setContentSize(size)
            host.frame = NSRect(origin: .zero, size: size)
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                host.cacheDisplay(in: host.bounds, to: rep)
            }
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
            count += 1
        }
        for en in [false, true] {
            app.english = en
            for dark in [false, true] {
                let tag = (en ? "en" : "zh") + (dark ? "-dark" : "-light")
                try await sample(
                    ReviewSourcesSheet(
                        items: items, initial: ReviewActivitySelection(ReviewActivitySelection.standard)
                    ) { _ in preconditionFailure() }, 676, "sources-" + tag, dark)
                let series = rows.enumerated().map { i, signal in
                    DaySignal(id: signal.id, hours: (0..<24).map { h in h > 7 && h < 22 ? (h * 7 + i * 3) % 13 : 0 })
                }
                try await sample(
                    DailyRhythm(signals: series, loading: false, hasSelection: true, unavailable: []) {}, 700,
                    "chart-" + tag, dark)
                try await sample(
                    DailyRhythm(signals: [], loading: false, hasSelection: false, unavailable: []) {}, 700,
                    "empty-" + tag, dark)
            }
        }
        print(
            "PASS: \(count) isolated selector, chart and empty-state renders in English/Chinese and both appearances."
        )
    }
}
