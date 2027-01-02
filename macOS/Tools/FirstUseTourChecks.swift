import SQLite3
import AppKit
import SwiftUI

@MainActor private final class TourLayoutFixture: ObservableObject {
    @Published var primary: CGFloat?
    var fields = 0
    weak var draft: NSTextField?
    var placements: [(TourStep, CGRect)] = []
}

private struct TourDraftField: NSViewRepresentable {
    let fixture: TourLayoutFixture
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        fixture.fields += 1
        fixture.draft = field
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {}
}

private struct MovingTourTargets: View {
    @ObservedObject var fixture: TourLayoutFixture
    var body: some View {
        ZStack {
            TourDraftField(fixture: fixture).frame(width: 160, height: 30)
                .tourTarget(.memoryOverview).position(x: 150, y: 84)
            if let x = fixture.primary {
                Color.indigo.frame(width: 140, height: 28)
                    .tourTarget(.memoryEdit).position(x: x, y: 92)
            }
        }
    }
}

/// Runs offscreen in an empty home. No provider, TCC grant or real source is used.
@main @MainActor enum FirstUseTourChecks {
    static func log(_ text: String) {
        FileHandle.standardOutput.write(Data((text+"\n").utf8))
    }
    static func checkMovingTargets(in window: NSWindow, desktop: URL) async throws {
        let suite = "jarvis.tour.geometry." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = JarvisStore(dataFolder: desktop, sidebarDefaults: defaults)
        let fixture = TourLayoutFixture()
        app.tour.placementProbe = { step, rect, _ in fixture.placements.append((step, rect)) }
        let host = NSHostingView(rootView: MovingTourTargets(fixture: fixture)
            .frame(width: 960, height: 640)
            .modifier(TourLayer(app, space: .memory, ready: false))
            .environmentObject(app))
        window.setContentSize(NSSize(width: 960, height: 640))
        window.contentView = host
        defer { window.contentView = nil }
        func settle() async throws {
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(35))
            }
        }
        func check(_ x: CGFloat, step: TourStep = .memoryEdit) async throws {
            try await settle()
            guard let last = fixture.placements.last, last.0 == step, abs(last.1.midX - x) < 1 else {
                preconditionFailure("Expected \(step) near \(x), got \(String(describing: fixture.placements.last))")
            }
        }
        try await settle()
        precondition(fixture.placements.isEmpty && fixture.fields == 1)
        let draft = fixture.draft!
        draft.stringValue = "preserve draft"
        app.tour.begin(.memory)
        try await check(150, step: .memoryOverview)
        app.tour.move(.memoryEdit)
        try await check(150) // Same physical control, now a fallback.
        fixture.primary = 620
        try await check(620)
        fixture.primary = 700
        try await check(700)
        fixture.primary = 1200
        try await check(150) // Offscreen primary
        fixture.primary = 550
        try await check(550)
        fixture.primary = nil
        try await check(150) // Primary unmounted
        app.showSearch = true
        try await settle()
        fixture.placements.removeAll()
        fixture.primary = 530
        try await settle()
        precondition(fixture.placements.isEmpty)
        app.showSearch = false
        try await check(530)
        app.tour.end(skipped: true)
        try await settle()
        fixture.placements.removeAll()
        fixture.primary = 680
        try await settle()
        precondition(fixture.placements.isEmpty && fixture.fields == 1)
        precondition(fixture.draft === draft && draft.stringValue == "preserve draft")
        log("PASS active-only measurements, live relocation, offscreen and unmounted fallback, resume, native draft identity")
    }
    static func main() async throws {
        let fm=FileManager.default
        let root=fm.homeDirectoryForCurrentUser
        precondition(root.path.contains("JarvisTourCheck"))
        NSApplication.shared.setActivationPolicy(.accessory)
        let out=URL(fileURLWithPath:CommandLine.arguments[1])
        try fm.createDirectory(at:out,withIntermediateDirectories:true)
        let profile=root.appendingPathComponent("Library/Application Support/Jarvis")
        let desktop=profile.appendingPathComponent("desktop")
        try fm.createDirectory(at:desktop,withIntermediateDirectories:true)
        let suite = "jarvis.tour.tests." + UUID().uuidString
        let setup=UserDefaults(suiteName:suite)!
        defer { setup.removePersistentDomain(forName:suite) }
        let flow=TourFlow(defaults:setup)
        var own = ConnectorInfo.syncSettings
        own.connected = true
        var codex = ConnectorInfo.catalog.first { $0.id == "codex" }!
        precondition(!flow.needsConnectorTour([own,codex],refreshed:false,scanning:false))
        precondition(!flow.needsConnectorTour([own,codex],refreshed:true,scanning:true))
        precondition(flow.needsConnectorTour([own,codex],refreshed:true,scanning:false))
        codex.connected = true
        codex.paused = true
        precondition(!flow.needsConnectorTour([own,codex],refreshed:true,scanning:false))
        flow.begin(.connectors)
        flow.leave(.connectors)
        precondition(flow.pending(.connectors) == nil)
        let pendingKey="jarvis.tour.connectors.v1"
        setup.set("shown",forKey:pendingKey)
        precondition(flow.pending(.connectors) == .available)
        precondition(flow.needsConnectorTour([own,codex],refreshed:true,scanning:false))
        let app=JarvisStore(dataFolder:desktop,sidebarDefaults:setup)
        app.prepareFirstDream()
        precondition(app.section == .connectors && app.firstPanel == nil)
        precondition(TourSpace(rawValue: "work") == nil)
        precondition(TourSpace.connectors.steps.count == 7 && TourSpace.connectors.steps.last == .connected)
        precondition(TourStep(rawValue: "daily") == nil && TourStep.weekly.space == .memory)
        setup.set("memoryChat", forKey: "jarvis.tour.memory.v1")
        precondition(flow.pending(.memory) == .memoryOverview)
        setup.removeObject(forKey: "jarvis.tour.memory.v1")
        for oldStep in ["daily", "weekly"] {
            setup.set(oldStep, forKey: "jarvis.tour.jarvis.v1")
            precondition(flow.pending(.jarvis) == .dream)
        }
        setup.removeObject(forKey: "jarvis.tour.jarvis.v1")
        let segments = ConnectorGroup.allCases
        precondition(segments == [.active, .connected, .available, .imports])
        let picker = CGRect(x: 20, y: 5, width: 100 * segments.count, height: 28)
        let selected = TourStep.available.focusRect(picker)
        precondition(selected == CGRect(x: 20 + 100 * segments.firstIndex(of: .available)!, y: 5, width: 100, height: 28))
        for space in TourSpace.allCases {
            for expected in space.steps {
                let active = TourFlow(defaults:UserDefaults(suiteName:suite)!)
                precondition(active.begin(space)==expected)
                active.displayed(expected)
                active.leave(space)
                let resumed = TourFlow(defaults:UserDefaults(suiteName:suite)!)
                precondition(resumed.begin(space)==expected)
                if expected != space.steps.last {
                    resumed.end(skipped:false)
                    precondition(!resumed.ended(space))
                }
                resumed.advance(from:expected,in:app,navigate:{_ in})
            }
            precondition(TourFlow(defaults:setup).begin(space) == nil)
        }
        setup.set("manual",forKey:pendingKey)
        flow.begin(.connectors)
        precondition(flow.step == .manual)
        flow.end(skipped:true)
        let skipped=TourFlow(defaults:UserDefaults(suiteName:suite)!)
        precondition(skipped.begin(.connectors) == nil && skipped.ended(.connectors))
        precondition(!skipped.needsConnectorTour([own],refreshed:true,scanning:false))
        log("PASS every step resumed, old shown migrated, completed and skipped suppressed, paused Codex, startup after permission handoff")
        precondition(TourSpace.allCases.flatMap(\.steps).count == Set(TourStep.allCases).count)
        precondition(Set(TourSpace.allCases.flatMap(\.steps)) == Set(TourStep.allCases))
        for en in [true,false] {
            precondition(FirstDreamHelp.estimate(en).contains(en ? "weekly GPT Pro 100":"GPT Pro 100 周额度"))
        }
        log("PASS pending until visible, once after restart, skip, independent sections and bilingual weekly copy")
        SystemPermissionStatus.shared = SystemPermissionStatus(probe:{
            .init(notifications:false,disk:.denied,calendar:false,accessibility:false)
        })
        let library=MemoryStore(folder:profile.appendingPathComponent("memory"))
        let hub=ConnectorHub.shared
        await hub.refreshAndWait()
        let window=NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        let sheet=NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        sheet.isReleasedWhenClosed=false
        try await checkMovingTargets(in: window, desktop: desktop)
        var errors=0
        let settings:[(String,Int,Int,Bool,Bool)]=[("zh",1260,798,false,true),("compact",1020,670,false,false),("en",1080,700,true,true)]
        for (label,w,h,en,dark) in settings {
            if CommandLine.arguments.count>2 && CommandLine.arguments[2] != label { continue }
            let name = "jarvis.tour.tests." + label + "." + UUID().uuidString
            let defaults=UserDefaults(suiteName:name)!
            defer { defaults.removePersistentDomain(forName:name) }
            let app=JarvisStore(dataFolder:desktop,sidebarDefaults:defaults)
            app.assistantLibrary=library
            app.english=en
            app.account=WorkAccount(signedIn:true)
            app.firstDream=DreamSetup(stage:.deferred)
            app.homeAccess = .full
            let flow=app.tour
            var frames=[TourStep:(CGRect,CGRect)]()
            flow.placementProbe={ step,rect,card in frames[step]=(rect,card) }
            let big=NSSize(width:w,height:h)
            let panel=NSSize(width:720,height:660)
            var host:NSView!
            let style=NSAppearance(named:dark ? .darkAqua:.aqua)!
            func mount<V:View>(_ content:V, _ size:CGSize, in window:NSWindow) {
                window.contentView=nil
                window.appearance=style
                let view=NSHostingView(rootView: content.frame(width:size.width,height:size.height)
                    .background(Color(nsColor:.windowBackgroundColor))
                    .environmentObject(app).environmentObject(library)
                    .environment(\.locale,app.locale).environment(\.colorScheme,dark ? .dark:.light)
                    .environment(\.controlActiveState,.active))
                window.setContentSize(size)
                view.frame=CGRect(origin:.zero,size:size)
                window.contentView=view
                host=view
            }
            func captureExtra<V:View>(_ extra:V,_ size:CGSize,_ suffix:String) async throws {
                mount(extra,size,in:sheet)
                try await Task.sleep(for:.milliseconds(450))
                host.layoutSubtreeIfNeeded()
                let frame=host.bounds
                let rep=host.bitmapImageRepForCachingDisplay(in:frame)!
                style.performAsCurrentDrawingAppearance {host.cacheDisplay(in:frame,to:rep)}
                try rep.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(label+"-"+suffix+".png"))
                sheet.contentView=nil
            }
            app.firstPanel = .permissions
            try await captureExtra(FirstDreamPanel(stage:.permissions,applicationURL:URL(fileURLWithPath:"/Applications/MemoraX Work.app")),
                                   CGSize(width:562,height:645),"permissions")
            app.firstPanel = nil
            try await captureExtra(JarvisActivityHistory(),CGSize(width:650,height:515),"activity")
            for space in TourSpace.allCases {
                app.section = space == .connectors ? .connectors : (space == .memory ? .memory : .jarvis)
                app.mode = .chat
                if space == .connectors {
                    app.firstPanel = .permissions
                    mount(DeskSurface(),big,in:window)
                    try await Task.sleep(for:.milliseconds(480))
                    precondition(flow.step == nil && flow.pending(.connectors) == nil)
                    app.firstPanel = nil
                } else { mount(DeskSurface(),big,in:window) }
                for step in space.steps {
                    if step == .connect {
                        mount(ConnectorPanel(id:"codex").modifier(TourLayer(app,space:.connectors,inPanel:true)),panel,in:sheet)
                    }
                    for _ in 0..<27 where frames[step] == nil { try await Task.sleep(for:.milliseconds(65)) }
                    try await Task.sleep(for:.milliseconds(400))
                    host.layoutSubtreeIfNeeded()
                    let frame=host.bounds
                    if let (rect,card)=frames[step],flow.step==step, frame.contains(card),!card.intersects(rect) {
                        log("OK \(label) \(step.rawValue) target \(rect.integral) card \(card.integral)")
                    } else {
                        log("FAIL \(label) \(step.rawValue) flow \(String(describing: flow.step)) bounds \(frame) placement \(String(describing: frames[step]))")
                        errors += 1
                    }
                    precondition(!window.isVisible && !sheet.isVisible)
                    let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(frame.width)*2,pixelsHigh:Int(frame.height)*2,
                        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                        bytesPerRow:0,bitsPerPixel:0)!
                    image.size=frame.size
                    style.performAsCurrentDrawingAppearance {host.cacheDisplay(in:frame,to:image)}
                    try image.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(label+"-"+step.rawValue+".png"))
                    flow.advance(from:step,in:app,navigate:{_ in})
                }
                if !flow.ended(space) || flow.step != nil {errors += 1;log("FAIL completion "+space.rawValue)}
                window.contentView=nil
                sheet.contentView=nil
                host=nil
                try await Task.sleep(for:.milliseconds(120))
            }
            let later=TourFlow(defaults:UserDefaults(suiteName:name)!)
            for space in TourSpace.allCases {
                later.begin(space)
                if later.step != nil {errors += 1;log("FAIL relaunched "+space.rawValue)}
            }
            // Verify the final step against the actual local success marker in a disposable home.
            let dbfile=profile.appendingPathComponent("codex/refs.sqlite3")
            try fm.createDirectory(at:dbfile.deletingLastPathComponent(),withIntermediateDirectories:true)
            var db:OpaquePointer?
            precondition(sqlite3_open(dbfile.path,&db)==SQLITE_OK)
            precondition(sqlite3_exec(db,"""
                CREATE TABLE runs(host TEXT, at TEXT);
                CREATE TABLE threads(host TEXT,id TEXT,history TEXT,subagent INTEGER,cwd TEXT);
                INSERT INTO runs VALUES('local','2026-12-23T12:00:00Z');
                INSERT INTO threads VALUES('local','demo','test',0,'project');
                """,nil,nil,nil)==SQLITE_OK)
            sqlite3_close(db)
            await hub.refreshAndWait()
            precondition(hub.items.first(where:{$0.id=="codex"})?.connected == true)
            defaults.set("connected",forKey:pendingKey)
            app.section = .connectors
            flow.begin(.connectors)
            try await captureExtra(ConnectorPanel(id:"codex").modifier(TourLayer(app,space:.connectors,inPanel:true)),panel,"synced")
            flow.end(skipped:false)
            try fm.removeItem(at:dbfile)
            await hub.refreshAndWait()
            precondition(hub.items.first(where:{$0.id=="codex"})?.connected == false)
            precondition(app.desk.todos.isEmpty && app.desk.chats.isEmpty && app.planner.jobs.isEmpty)
            precondition(hub.busyID == nil && app.draft.isEmpty)
        }
        if errors > 0 { log("FAIL \(errors)");exit(1) }
        log("PASS measured placements, completion, relaunch, navigation only")
    }
}
