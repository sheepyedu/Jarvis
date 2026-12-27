import AppKit
import SwiftUI

// Pass a local, isolated chat fixture only. The output never contains its text.
@main @MainActor enum ChatPageBench {
    static func main() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        precondition(home.path.contains("JarvisBench"))
        let routes = CommandLine.arguments[1] == "--routes"
        let sample: ChatLog
        if routes {
            let question = "把本周的访谈与研发进度整理为三项建议。"
            let message = "### 本周进展\n\n完成了 **四轮访谈**。下周先复查导出与协作流程。\n\n| 方向 | 状态 |\n| --- | --- |\n| 访谈 | 已完成 |\n| 原型 | 评审中 |\n\n1. 确认需求。\n2. 跟进版本。"
            sample = ChatLog(entries:(1...12).flatMap { n in [Entry(user:true,text:"\(n). " + question),Entry(user:false,text:message + "（第 \(n) 次）")] })
        } else {
            let url = URL(fileURLWithPath:CommandLine.arguments[1])
            sample = try JSONDecoder().decode(ChatLog.self,from:Data(contentsOf:url))
        }
        let base = home.appendingPathComponent("Library/Application Support/Jarvis")
        let desk = base.appendingPathComponent("desktop")
        try fm.createDirectory(at:desk,withIntermediateDirectories:true)
        if routes {
            let folder = base.appendingPathComponent("memory")
            try fm.createDirectory(at: folder,withIntermediateDirectories:true)
            let records = (0..<220).map { i -> MemoryRecord in
                var m = MemoryRecord(title: i < 66 ? "同事\(i)" : "评审进度 \(i)", body:"记录测试条目与改版计划。", category: i < 66 ? .people : [.projects,.tasks,.knowledge,.life][i % 4], interactions: max(2,98-i))
                m.id = UUID(uuidString:String(format:"00000000-0000-4000-8000-%012d",i+1))!
                if i < 66 { m.peopleGroup = .friends }
                return m
            }
            try JSONEncoder().encode(records).write(to:folder.appendingPathComponent("library-v1.json"))
        }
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
        // Two visible chats stay at the front; older histories exercise the
        // same sidebar sorting/grouping and click paths with a large index.
        if routes && CommandLine.arguments.contains("--dense") {
            let origin = Date(timeIntervalSince1970:1_700_000_000)
            let history = (2..<2000).map { i -> ChatLog in
                let date=origin.addingTimeInterval(-Double(i * 120))
                var row=ChatLog(entries:[Entry(user:true,text:"记录第 \(i) 次设计回顾。",time:date)])
                row.id=UUID(uuidString:String(format:"00000000-0000-4000-9000-%012d",i))!
                if i.isMultiple(of:11) { row.archivedAt=date }
                if i%320 == 7 && row.archivedAt == nil {row.pinnedAt=date}
                return row
            }
            app.desk.chats=[sample,long]+history
            precondition(app.desk.chats.count==2000)
        } else {
            app.desk.chats=[sample,long]
        }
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
        if routes {
            precondition(library.records.count == 220)
            for cycle in 0...6 {
                try await measure(cycle,"people"){ app.navigate(.topic(.people)) }
                try await measure(cycle,"people-projects"){ app.navigate(.topic(.projects)) }
                try await measure(cycle,"people-return"){ app.navigate(.topic(.people)) }
                try await measure(cycle,"people-chat"){ app.openChat(sample.id) }
                try await measure(cycle,"chat-long"){ app.openChat(long.id) }
                try await measure(cycle,"chat-short"){ app.openChat(sample.id) }
                try await measure(cycle,"button"){ app.collapsed.toggle() }
                try await measure(cycle,"button-return"){ app.collapsed.toggle() }
            }
            window.contentView = nil
            return
        }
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
