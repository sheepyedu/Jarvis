import AppKit
import SwiftUI

// Pass a local, isolated chat fixture only. The output never contains its text.
@main @MainActor enum ChatPageBench {
    static func main() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        precondition(home.path.contains("JarvisBench"))
        let url = URL(fileURLWithPath:CommandLine.arguments[1])
        let sample = try JSONDecoder().decode(ChatLog.self,from:Data(contentsOf:url))
        let base = home.appendingPathComponent("Library/Application Support/Jarvis")
        let desk = base.appendingPathComponent("desktop")
        try fm.createDirectory(at:desk,withIntermediateDirectories:true)
        NSApplication.shared.setActivationPolicy(.accessory)
        SystemPermissionStatus.shared = SystemPermissionStatus(probe:{
            .init(notifications:false,disk:.denied,calendar:false,accessibility:false)
        })
        let library=MemoryStore(folder:base.appendingPathComponent("memory"))
        let app=JarvisStore(dataFolder:desk)
        app.assistantLibrary=library
        app.english=false
        app.account=WorkAccount(signedIn:true)
        app.firstDream=DreamSetup(stage:.deferred)
        app.homeAccess = .selected
        for space in TourSpace.allCases { _ = app.tour.begin(space); app.tour.end(skipped:true) }
        let long=ChatLog(entries:(0..<12).flatMap { _ in sample.entries.map { row in
            Entry(user:row.user,text:row.text,activity:row.activity)
        }})
        app.desk.chats=[sample,long]
        let work=WorkSession.shared
        // Keep external catalog discovery and PTY startup out of the UI benchmark.
        work.desktop.opening=true
        work.desktop.agent=nil
        work.folder=home
        work.lines=sample.entries.map { WorkLine(mine:$0.user,text:$0.text) }
        app.openChat(nil)
        let size=CGSize(width:1260,height:798)
        let window=NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.appearance=NSAppearance(named:.darkAqua)
        let host=NSHostingView(rootView:DeskSurface().frame(width:size.width,height:size.height)
            .environmentObject(app).environmentObject(library)
            .environment(\.colorScheme,.dark).environment(\.controlActiveState,.active))
        window.setContentSize(size)
        host.frame=CGRect(origin:.zero,size:size)
        window.contentView=host
        func measure(_ cycle:Int,_ key:String,_ change:()->Void) async throws {
            let start=CACurrentMediaTime()
            change()
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            await Task.yield()
            try await Task.sleep(for:.milliseconds(1))
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            let dt=(CACurrentMediaTime()-start)*1000
            var maxStall=0.0
            let deadline=CACurrentMediaTime()+0.40
            while CACurrentMediaTime()<deadline {
                let last=CACurrentMediaTime()
                try await Task.sleep(for:.milliseconds(8))
                host.layoutSubtreeIfNeeded()
                CATransaction.flush()
                maxStall=max(maxStall,(CACurrentMediaTime()-last)*1000-8)
            }
            if key.hasPrefix("chat-") || key=="work" {
                func inspect(_ v:NSView) {
                    if let s=v as? NSScrollView,s.bounds.width>490,s.bounds.height>240,let doc=s.documentView {
                        let gap=doc.isFlipped ? doc.bounds.height-s.documentVisibleRect.maxY : s.documentVisibleRect.minY
                        FileHandle.standardError.write(Data("tail \(cycle) \(key) \(Int(gap)) px of \(Int(doc.bounds.height))\n".utf8))
                    }
                    for child in v.subviews {inspect(child)}
                }
                inspect(host)
            }
            var info = rusage()
            getrusage(RUSAGE_SELF,&info)
            print(String(format:"%d,%@,%.2f,%.2f,%.1f",cycle,key,dt,maxStall,Double(info.ru_maxrss)/1048576))
            fflush(stdout)
        }
        print("cycle,page,route_layout_ms,max_extra_main_ms,peak_rss_mib")
        for cycle in 1...3 {
            try await measure(cycle,"home"){ app.openChat(nil) }
            try await measure(cycle,"chat-\(sample.entries.count)"){ app.openChat(sample.id) }
            try await measure(cycle,"todos"){ app.mode = .tasks }
            try await measure(cycle,"review"){ app.mode = .review }
            try await measure(cycle,"dream"){ app.mode = .dream }
            try await measure(cycle,"memory"){ app.navigate(.page(.memory)) }
            for category in MemoryCategory.allCases {
                try await measure(cycle,"memory-"+category.rawValue){ app.navigate(.topic(category)) }
            }
            try await measure(cycle,"connectors"){ app.section = .connectors }
            try await measure(cycle,"work"){ app.section = .work; work.surface = .chat }
            try await measure(cycle,"terminal"){ work.surface = .cli }
            try await measure(cycle,"desktop"){ work.surface = .desktop }
            try await measure(cycle,"chat-\(long.entries.count)"){ app.openChat(long.id) }
        }
        window.contentView=nil
    }
}
