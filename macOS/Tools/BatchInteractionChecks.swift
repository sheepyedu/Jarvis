import AppKit
import MetalKit
import SwiftUI

/// Run only with check-next-batch.sh. Nothing targets the installed profile.
@main @MainActor enum BatchInteractionChecks {
    static func main() async throws {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        guard home.path.contains("JarvisInteractions"),
            ProcessInfo.processInfo.environment["JARVIS_WORK_FIXTURE"] != nil
        else { throw CocoaError(.fileWriteNoPermission) }
        NSApplication.shared.setActivationPolicy(.accessory)
        let root = home.appendingPathComponent("Library/Application Support/Jarvis")
        let workspace = root.appendingPathComponent("Workspace")
        let desktop = root.appendingPathComponent("desktop")
        for dir in [workspace, desktop] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let app = JarvisStore(dataFolder: desktop)
        app.english = false
        app.homeAccess = .full
        app.chatInput.toolsEnabled = true
        WorkHistory.shared.load(desktop)
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        func render<V: View>(_ body: V, _ size: NSSize, _ file: String) async throws {
            let frame = NSRect(origin: .zero, size: size)
            let view = NSHostingView(
                rootView: body.frame(width: size.width, height: size.height)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environmentObject(app).environmentObject(memory).environment(\.colorScheme, .dark))
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = nil
            window.setContentSize(size)
            view.frame = frame
            window.contentView = view
            try await Task.sleep(for: .milliseconds(file=="directory" ? 6800 : 260))
            view.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
            let rep = view.bitmapImageRepForCachingDisplay(in: frame)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: frame, to: rep) }
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(file + ".png"))
        }

        let packages=URL(fileURLWithPath: ProcessInfo.processInfo.environment["PACKAGES"]!)
        for source in ExtraSource.native {
            precondition(!source.item(root).thirdParty && source.installed(root))
        }
        for source in ExtraSource.downloads {
            let file = packages.appendingPathComponent(source.id+".json")
            guard case .local(let row)=try LocalConnector.parse(file) else { fatalError() }
            precondition(row.info.thirdParty && !source.installed(root))
            let bytes=try Data(contentsOf:file)
            let kit = home.appendingPathComponent("kit/" + source.id)
            try FileManager.default.createDirectory(at:kit,withIntermediateDirectories:true)
            let json = kit.appendingPathComponent("connector.json")
            try bytes.write(to:json)
            try FileManager.default.copyItem(at:packages.appendingPathComponent(source.id+".sig"),to:kit.appendingPathComponent("connector.sig"))
            let signature = ExchangePackage.sidecar(for:json,data:bytes)
            precondition(signature != nil && ExchangePackage.trusted(bytes,for:source,signature:signature))
            precondition(ExchangePackage.sidecar(for:json,data:bytes+Data([32])) == nil)
            for other in ExtraSource.downloads where other.id != source.id {
                precondition(!ExchangePackage.trusted(bytes,for:other,signature:signature))
            }
            try ExchangePackage.install(bytes,source:source,root:root,signature:signature)
            precondition(source.installed(root) && source.item(root).thirdParty)
            precondition(!source.item(root).connected && !source.guide(root,en:false).isEmpty)
            do {try ExchangePackage.install(bytes+Data([32]),source:source,root:root);fatalError()} catch LocalConnector.Problem.mismatch {}
        }
        try await render(HStack(spacing:14) {
            ForEach(ExtraSource.native) { source in ConnectorTile(item:source.item(root),open:{}) }
        }.padding(16),CGSize(width:860,height:200),"apple-sources")
        if ProcessInfo.processInfo.environment["CHECK_CATALOG_RENDER"]=="1" {
            try await render(ConnectorImport(open:{_ in}),CGSize(width:898,height:940),"directory")
        }
        if ProcessInfo.processInfo.environment["CHECK_EXCHANGE_HTTPS"]=="1" {
            UserDefaults.standard.set(true,forKey:ExchangePackage.retryKey)
            defer{UserDefaults.standard.removeObject(forKey:ExchangePackage.retryKey)}
            let index=try await ExchangePackage.request("index.json")
            let entries=try JSONDecoder().decode([ExchangePackage].self,from:index)
            precondition(entries.allSatisfy(\.valid) && entries.filter{$0.builtin != nil}.count==5)
            try await withThrowingTaskGroup(of:Void.self){ group in
            for revision in entries where revision.builtin != nil {
                group.addTask {
                let bytes=try await ExchangePackage.request("packages/"+revision.id+".json")
                precondition(revision.sha256==ExchangePackage.digest(bytes) && ExchangePackage.trusted(bytes,for:revision.builtin!,signature:revision.signature))
                }
            }
            try await group.waitForAll()
            }
            try await render(ConnectorImport(open:{_ in}),CGSize(width:898,height:920),"directory")
            let cloudRoot=home.appendingPathComponent("directory-install")
            let isolatedHub=ConnectorHub(defaults:UserDefaults(suiteName:"test."+UUID().uuidString)!,root:cloudRoot)
            let installed=try await entries.first{$0.id=="linear"}!.download(isolatedHub)
            precondition(installed.thirdParty && !installed.connected && isolatedHub.items.contains{$0.id=="linear" && $0.thirdParty})
            print("PASS Swift HTTPS verified five directory manifests and installed a disconnected third-party entry")
        }
        let file=root.appendingPathComponent("example.csv")
        let wx=ExtraSource.info("wechat-export")!
        let example="id,chat,timestamp,direction,text\n1,Sample,1750000000,received,hello\n"
        try Data(example.utf8).write(to:file)
        try await wx.sync(root,scope:file.path,secret:"",interactive:false)
        precondition(wx.receipt(root)?.count == 1)
        try Data((example+"2,Sample,1750000002,sent,reply\n").utf8).write(to:file)
        try await wx.sync(root,scope:file.path,secret:"",interactive:false)
        precondition(wx.receipt(root)?.count==2)
        try Data("bad".utf8).write(to:file)
        do {try await wx.sync(root,scope:file.path,secret:"",interactive:false);fatalError()} catch is ExtraSource.Failure {}
        let installed=ConnectorBridge.inspect(root:root,credential:{_ in false})
        let connected=installed.first{$0.id==wx.id}!
        precondition(connected.thirdParty && connected.timed && connected.appRefreshable && connected.intervalMinutes==20)
        precondition(wx.receipt(root)?.count==2)
        let signals=DaySignal.load(date:Date(timeIntervalSince1970:1750000000),enabled:[wx.id],root:root)
        precondition(signals.first?.count==2)
        print("PASS isolated plaintext export, update, failed sync preserved existing snapshot, review and 20 minute default")
        let key="community-"+String(repeating:"b",count:24)
        let raw=["format":"jarvis.connector.v1","name":"School","scope":"Calendar","guide":"Read","agent":"Read","id":"hub-"+key]
        let path=root.appendingPathComponent("test.json")
        try JSONEncoder().encode(raw).write(to:path)
        guard case .local(let row)=try LocalConnector.parse(path) else {fatalError()}
        try row.save(root:root,adding:true)
        let stored=LocalConnector.list(root:root).first!
        precondition(stored.info.thirdParty && ExchangePackage.shareURL(for:stored.id) != nil)
        var changed=raw
        changed["thirdParty"]="false"
        try JSONEncoder().encode(changed).write(to:path)
        do {_=try LocalConnector.parse(path);fatalError()} catch LocalConnector.Problem.invalid {}
        precondition(ConnectorInfo.wechat.thirdParty)
        print("PASS origin independent of title and manifest, reload, 5 pinned packages, 3 native sources")
        precondition(WorkSession.badgeUnread(["userUnread":1,"unread":0]) == 0)
        precondition(WorkSession.badgeUnread(["userUnread":0,"unread":1]) == 0)
        precondition(WorkSession.badgeUnread(["userUnread":3,"unread":1]) == 1)
        let planner=app.planner
        let now=Date()
        planner.executor={_,_ in #"{"answer":"已拟好","action":"schedule","prompt":"今日人工智能新闻","when":"2030-01-10 09:00","frequency":"daily","web":true}"#}
        planner.input="每天九点给我人工智能新闻"
        await planner.chat(app,includeTasks:false)
        var daily=planner.draft!
        planner.draft=nil
        precondition(planner.jobs.isEmpty && daily.web && daily.frequency == .daily)
        daily.date=now.addingTimeInterval(-86400*3)
        precondition(planner.save(daily))
        let once=TodoSchedule(prompt:"今日待办",date:now.addingTimeInterval(-300),frequency:.once,todos:true)
        precondition(planner.save(once))
        var calls=0
        planner.executor={_,_ in calls+=1; return "示例简报已生成"}
        await planner.tick(app,now:now,notify:false)
        await planner.tick(app,now:now,notify:false)
        precondition(calls==2 && planner.jobs.first{$0.id==once.id}?.enabled==false)
        precondition(planner.jobs.first{$0.id==daily.id}!.date>now)
        let restarted=TodoPlanner(home:desktop)
        precondition(restarted.jobs.count==2)
        precondition(restarted.history.selectedChat?.turns.first?.question=="每天九点给我人工智能新闻")
        let savedThread=restarted.history.selected!
        restarted.input="暂存上一段草稿"
        restarted.openChat(nil)
        precondition(restarted.input.isEmpty)
        restarted.executor={request,_ in
            precondition(!request.contains("每天九点给我人工智能新闻"))
            return #"{"answer":"这是另一段对话","action":"chat"}"#
        }
        restarted.input="检查清单"
        await restarted.chat(app,includeTasks:false)
        precondition(restarted.history.threads.count==2)
        restarted.removeChat()
        restarted.openChat(savedThread)
        precondition(restarted.input=="暂存上一段草稿")
        precondition(restarted.history.threads.count==1 && restarted.jobs.count==2)
        let disk=TodoPlanner(home:desktop)
        precondition(disk.history.selected==savedThread && disk.jobs.count==2 && !disk.historyIssue)
        disk.executor={_,_ in
            try? await Task.sleep(for:.milliseconds(80))
            return #"{"answer":"迟到回答","action":"todo","prompt":"不应写入"}"#
        }
        disk.input="停止测试"
        disk.submitChat(app)
        try await Task.sleep(for:.milliseconds(15))
        disk.stopChat()
        try await Task.sleep(for:.milliseconds(100))
        precondition(disk.input=="停止测试" && disk.proposed==nil && disk.history.selectedChat?.turns.count==1)
        print("PASS separate chats, local restart, deleting a thread keeps schedules, cancelled response ignored")
        restarted.executor={_,_ in fatalError()}
        await restarted.tick(app,now:now,notify:false)
        planner.expanded=false
        planner.showScheduled=true
        try await render(TodoDesk(),CGSize(width:1080,height:740),"schedules")
        planner.expanded=true
        try await render(TodoDesk(),CGSize(width:1000,height:776),"todo-chat")
        try await render(TodoAssistantPanel(planner:planner),CGSize(width:655,height:425),"todo-chat-narrow")
        try await render(TodoChatCard(planner:planner,large:true),CGSize(width:810,height:565),"todo-large")
        var choices=ConnectorInfo.catalog+ExtraSource.all.map{$0.item(root)}
        for i in choices.indices {choices[i].connected=true}
        precondition(Set(choices.filter{$0.id.hasPrefix("apple-")}.map(\.id)) == ["apple-reminders","apple-weather","apple-notes"])
        try await render(ReviewSourcesSheet(items:choices,initial:ReviewActivitySelection(ReviewActivitySelection.standard)){ _ in },CGSize(width:676,height:524),"review-all")
        var all=ReviewActivitySelection("")
        all.selectAll(true,in:choices)
        try await render(ReviewSourcesSheet(items:choices,initial:all){ _ in },CGSize(width:676,height:524),"review-selected")
        print("PASS scheduled draft, confirmation, recurrence, missed days, once, reload")
        let tabs=WorkTabs.shared
        let ep=app.collaborationEndpoint(UUID())
        let workers=["资料收集","撰写报告","复核引用","展览计划"].map { name in
            let w=WorkSession(defaults:ep.defaults,execute:{_,_,_,_,_ in "ok"})
            w.memoryApp=app
            w.update(agent:.codex,directory:workspace)
            w.lines=[WorkLine(mine:true,text:name)]
            return w
        }
        tabs.other=workers
        let a=workers[0],b=workers[1],c=workers[2],d=workers[3]
        tabs.separate(b,near:a,side:.trailing)
        tabs.separate(c,near:b,side:.trailing)
        tabs.separate(d,near:a,side:.trailing)
        precondition(tabs.panes.map(\.tab)==[a.tab,b.tab,c.tab])
        try await render(WorkPaneDeck(tabs:tabs),CGSize(width:1260,height:600),"split")
        func splitView(_ view:NSView)->NSSplitView? {
            if let split=view as? NSSplitView,split.arrangedSubviews.count==3 {return split}
            for child in view.subviews {if let found=splitView(child) {return found}}
            return nil
        }
        if let split=splitView(window.contentView!) {
            let before=split.arrangedSubviews[0].frame.width
            split.setPosition(before+35,ofDividerAt:0)
            split.layoutSubtreeIfNeeded()
            precondition(abs(split.arrangedSubviews[0].frame.width-before)>10)
            print("PASS native NSSplitView resizes with the first divider")
        }
        tabs.separate(a,near:c,side:.bottom)
        precondition(tabs.split.vertical && tabs.panes.map(\.tab)==[b.tab,c.tab,a.tab])
        try await render(WorkPaneDeck(tabs:tabs),CGSize(width:874,height:940),"vertical")
        tabs.removePane(a)
        tabs.removePane(b)
        precondition(tabs.current===c && tabs.panes.count==1)
        let group=WorkPeerGroup(name:"展览协作")
        a.peerGroup=group;b.peerGroup=group;c.peerGroup=group
        try await render(WorkTeamPanel(work:d,draft:.constant("")),CGSize(width:680,height:680),"team")
        try await render(ExtraSourcePanel(source:ExtraSource.downloads[0]),CGSize(width:760,height:720),"source")
        print("PASS badge, split orientation, pane size controls and survivor, grouped panel snapshots")
    }
}
