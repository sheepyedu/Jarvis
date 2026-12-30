import AppKit
import SwiftUI
import PDFKit
import AVFoundation

@main @MainActor enum WorkChatChecks {
    static func wait(_ condition:()->Bool) async throws {
        for _ in 0..<600 {
            if condition(){return}
            try await Task.sleep(for:.milliseconds(20))
        }
        throw WorkIssue.timeout
    }
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm=FileManager.default,home=FileManager.default.homeDirectoryForCurrentUser
        if CommandLine.arguments.contains("--loopback-questions") {
            try await QuestionChecks.loopback(home)
            return
        }
        if CommandLine.arguments.contains("--loopback-home") {
            var client=HomeChat(access:.full,sources:[],directory:home)
            client.fixture=home
            client.goalScope="loopback"
            let planner=TodoPlanner(home:home.appendingPathComponent("jarvis-test"))
            client.scheduleSave={job in planner.save(job)}
            var bridge=try ChatHost(client)
            bridge.provider="local_test"
            let driver=WorkRPC(access:.full,folder:home,prompt:"Set up a Goal. LOOPBACK_CONTEXT")
            driver.host=bridge
            driver.intentGoalScope=client.goalScope
            driver.inputDestination = .home(UUID())
            let confirm=Task { @MainActor in
                let inbox=AgentQuestions.shared
                try await wait{!inbox.queue.isEmpty}
                let item=inbox.queue[0]
                precondition(item.questions.first?.id=="save")
                inbox.update(item.id,"save","保存",choice:true)
                await inbox.submit(item.id)
            }
            _=try await WorkBridge.invoke("codex",WorkRPC.arguments,at:home,timeout:32,driver:driver)
            try await confirm.value
            let result=try driver.result()
            precondition(driver.savedSchedules.count==1 && planner.jobs.first?.id==driver.savedSchedules.first)
            precondition(result=="INPUT_OK" && driver.snapshot.goal?.status=="complete")
            print("PASS installed app-server → Home durable thread → create_goal → confirmed jarvis_schedule → update_goal → completed answer")
            return
        }
        if CommandLine.arguments.contains("--loopback-goal") {
            let driver=WorkRPC(folder:home,prompt:"/goal GOAL_TEST")
            driver.goalRequest=GoalRequest(objective:"Verify GOAL_TEST and mark goal complete.",scope:"test",history:"Synthetic history: LOOPBACK_CONTEXT",english:true)
            driver.inputDestination=ReplyDestination(kind:.work,id:UUID())
            _=try await WorkBridge.invoke("codex",WorkRPC.arguments,at:home,timeout:32,driver:driver)
            let text=try driver.result()
            precondition(text=="INPUT_OK" && driver.snapshot.goal?.status=="complete")
            let clear=WorkRPC(folder:home,prompt:"/goal clear")
            clear.goalRequest=GoalRequest(objective:"clear",scope:"test",prior:driver.snapshot.goal,clear:true,english:true)
            clear.inputDestination=driver.inputDestination
            _=try await WorkBridge.invoke("codex",WorkRPC.arguments,at:home,timeout:20,driver:clear)
            _=try clear.result()
            precondition(clear.snapshot.goal?.status=="cleared")
            print("PASS installed app-server → WorkRPC → context → update_goal → completed answer → resume and clear")
            return
        }
        precondition(home.path.contains("JarvisBench"))
        let root=home.appendingPathComponent("fixture")
        let output=URL(fileURLWithPath:CommandLine.arguments[1])
        let folder=home.appendingPathComponent("workspace")
        for dir in [root,output,folder] {try fm.createDirectory(at:dir,withIntermediateDirectories:true)}
        try await QuestionChecks.run(root:root)
        try await NotificationChecks.run(root:root)
        let app=JarvisStore(dataFolder:root.appendingPathComponent("desktop"))
        let library=MemoryStore(folder:root.appendingPathComponent("memory"))
        app.assistantLibrary=library
        app.firstDream=DreamSetup(stage:.deferred)
        app.homeAccess = .selected
        app.english=false
        app.account=WorkAccount(signedIn:true)
        let chat=ChatLog(entries:[Entry(user:true,text:"选择格式")])
        app.desk.chats=[chat]
        app.section = .memory
        WorkHistory.shared.load(app.home)
        let destination=ReplyDestination.home(chat.id)
        let rpc=WorkRPC(folder:folder,prompt:"ASYNC_CASE_22")
        rpc.inputDestination=destination
        let request=Task {
            _=try await WorkBridge.invoke("codex",WorkRPC.arguments,at:folder,timeout:20,driver:rpc)
            return try rpc.result()
        }
        let inbox=AgentQuestions.shared
        try await wait{!inbox.queue.isEmpty}
        let question=inbox.queue[0]
        inbox.update(question.id,question.questions[0].id,"文档",choice:true)
        await inbox.submit(question.id,returningTo:app)
        await inbox.submit(question.id,returningTo:app)
        let actual=try await request.value
        precondition(app.chatID==chat.id && app.section == .jarvis && app.mode == .chat)
        precondition(actual=="中文答复🍀" && inbox.queue.isEmpty)
        print("PASS #22 async choice, one response, origin restored, byte-fragmented UTF8 + delta-only result")

        let work=WorkSession.shared
        work.memoryApp=app
        work.update(agent:.codex,directory:folder)
        work.access = .restricted
        work.account=app.account
        precondition(work.startGoal("GOAL_PAUSE",english:false))
        try await wait{work.currentGoal?.status=="active" || !work.active}
        precondition(work.currentGoal?.status=="active")
        precondition(work.startGoal("pause",english:false))
        try await wait{!work.active}
        precondition(work.currentGoal?.status=="paused")
        precondition(work.startGoal("resume",english:false))
        try await wait{!work.active}
        precondition(work.currentGoal?.status=="complete" && work.currentGoal?.tokensUsed==42)
        precondition(work.lines.last?.text=="目标已完成")
        print("PASS #21 native goal launch, pause, resume on same thread, multiple turns, complete + usage")
        precondition(work.startGoal("clear",english:false))
        try await wait{!work.active}
        precondition(work.currentGoal==nil)
        let isolated=folder.appendingPathComponent("HomeRunFixture")
        try fm.createDirectory(at:isolated,withIntermediateDirectories:true)
        var homeClient=HomeChat(access:.full,sources:[],directory:isolated)
        homeClient.fixture=root
        homeClient.goalRequest=GoalRequest(objective:"HOME_GOAL",scope:"local",history:"fixture",english:false)
        homeClient.onDriver={ driver in driver.inputDestination = .home(chat.id) }
        let goalRun=try await homeClient.run("HOME_GOAL",stream:ChatStream(),progress:{_ in})
        precondition(goalRun.goal?.status=="complete" && goalRun.text=="目标已完成")
        homeClient.goalRequest=nil
        precondition(GoalRequest.requested("请设置一个 Goal，我来测试一下。") && !GoalRequest.requested("Goal 是什么？"))
        homeClient.goalScope="local"
        homeClient.scheduleSave={task in app.planner.save(task)}
        let both=Task { [homeClient] in try await homeClient.run("HOME_BOTH",stream:ChatStream(),progress:{_ in}) }
        try await wait{!inbox.queue.isEmpty}
        let save=inbox.queue[0]
        precondition(save.questions[0].id=="save" && save.questions[0].title.contains("定时测试"))
        inbox.update(save.id,"save","保存",choice:true)
        await inbox.submit(save.id)
        let receipt=try await both.value
        precondition(receipt.schedules?.count==1 && receipt.goal?.status=="complete")
        let savedID=receipt.schedules!.first!
        let planner=TodoPlanner(home:app.home)
        var fired=0
        planner.executor={text,_ in precondition(text.contains("定时测试"));fired+=1;return "已执行"}
        let future=Date().addingTimeInterval(125)
        await planner.tick(app,now:future,notify:false)
        await planner.tick(app,now:future,notify:false)
        precondition(fired==1 && TodoPlanner(home:app.home).jobs.first(where:{$0.id==savedID})?.result=="已执行")
        precondition(HomeSchedule.decode(["minutes":true,"prompt":"x"])==nil)
        precondition(HomeSchedule.decode(["minutes":1,"at":"x","prompt":"x"])==nil)
        var limited=HomeChat(access:.memory,sources:[],directory:isolated)
        limited.fixture=root
        limited.goalScope=homeClient.goalScope
        limited.scheduleSave=homeClient.scheduleSave
        let scoped=try ChatHost(limited)
        precondition(scoped.scheduleSave==nil && !scoped.goalMode)
        precondition(app.planner.commit(app.planner.jobs.filter{$0.id != savedID}))
        print("PASS Home Goal, combined goal + confirmed local schedule, restart, single trigger, no scoped grants")
        let pdf=PDFDocument()
        pdf.insert(PDFPage(),at:0)
        let file=folder.appendingPathComponent("分析 报告.pdf")
        precondition(pdf.write(to:file))
        let item=TranscriptFile.candidates(in:"[PDF](./分析%20报告.pdf)")[0]
        let copy=folder.appendingPathComponent("copy.pdf")
        try Data("old".utf8).write(to:copy)
        try item.export(in:folder,to:copy)
        precondition(PDFDocument(url:copy)?.pageCount==1)
        try fm.removeItem(at:file)
        try fm.createSymbolicLink(at:file,withDestinationURL:copy)
        precondition(item.regular(in:folder)==nil && TranscriptFile.parse("../test.pdf")==nil)
        print("PASS PDF export, replacement, traversal and swapped symlink rejection")

        let png=folder.appendingPathComponent("figure.png")
        let poster=NSImage(size:NSSize(width:320,height:140),flipped:false) { rect in
            NSColor.systemIndigo.setFill()
            NSBezierPath(roundedRect:rect,xRadius:16,yRadius:16).fill()
            NSColor.white.setFill()
            for i in 0..<6 {
                NSBezierPath(roundedRect:NSRect(x:40+i*42,y:24,width:22,height:30+i*12),xRadius:5,yRadius:5).fill()
            }
            return true
        }
        try NSBitmapImageRep(data:poster.tiffRepresentation!)!.representation(using:.png,properties:[:])!.write(to:png)
        precondition(ChatThumbnail.image(png,limit:100)?.width==100)
        let asset="![趋势](figure.png)"
        guard case .prose(let paragraph,_) = WorkMarkdown(asset).blocks.first?.content else {preconditionFailure("media")}
        precondition(paragraph.runs.first?[ChatImageSource.self]=="figure.png")
        let localName="城市网络流量预测实验指导书.docx"
        let word=folder.appendingPathComponent(localName)
        try NSAttributedString(string:"Jarvis · 文件预览测试").data(from:NSRange(location:0,length:("Jarvis · 文件预览测试" as NSString).length),documentAttributes:[.documentType:NSAttributedString.DocumentType.officeOpenXML]).write(to:word)
        let wordLink="文件：[\(localName)](<\(word.path)>) （约 2.54 MB）"
        guard case .prose(let rich,_) = WorkMarkdown(wordLink).blocks.first?.content,
              let token=rich.runs.compactMap({$0[ChatFileSource.self]}).first,
              let doc=TranscriptFile.parse(token),doc.office,doc.regular(in:folder)?.path==word.path else{preconditionFailure("Word inline")}
        let md=folder.appendingPathComponent("README.md")
        try ("# 实验指导书\n\n"+wordLink+"\n\n"+asset).write(to:md,atomically:true,encoding:.utf8)
        for name in ["README.md","copy.pdf",localName] {
            guard let win=ChatPreviewWindows.shared.show(TranscriptFile.parse(name)!,in:folder,en:false,present:false) else{preconditionFailure("preview")}
            let screenWidth = (win.screen ?? NSScreen.main)?.visibleFrame.width ?? 1280
            let initialWidth = win.contentView!.frame.width
            let expected = max(480, min(1120, screenWidth * 0.86))
            print("preview initial width",initialWidth,"screen",screenWidth)
            precondition(win.styleMask.contains(.resizable) && abs(initialWidth - expected) < 2)
            if expected > 662 { precondition(initialWidth > 660) }
            win.setContentSize(.init(width:801,height:567))
            try await Task.sleep(for:.milliseconds(350))
            precondition(win.contentView!.frame.size == CGSize(width:801,height:567))
            if name=="README.md",let view=win.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                view.cacheDisplay(in:view.bounds,to:bitmap)
                try bitmap.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("preview.png"))
            }
            win.close()
        }
        print("PASS Word link, three resizable preview windows")
        let isolatedClick=NSWindow(contentRect:CGRect(x:30,y:30,width:480,height:60),styleMask:.borderless,backing:.buffered,defer:false)
        isolatedClick.isReleasedWhenClosed=false
        isolatedClick.alphaValue=0
        let clickHost=NSHostingView(rootView:WorkReply(source:"文件：[查看生成的实验报告 PDF](copy.pdf)",english:false)
            .environment(\.chatMediaRoot,folder).frame(width:480,height:60,alignment:.leading))
        isolatedClick.contentView=clickHost
        isolatedClick.orderBack(nil)
        try await Task.sleep(for:.milliseconds(200))
        clickHost.layoutSubtreeIfNeeded()
        for type:NSEvent.EventType in [.leftMouseDown,.leftMouseUp] {
            let event=NSEvent.mouseEvent(with:type,location:NSPoint(x:102,y:30),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:isolatedClick.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            isolatedClick.sendEvent(event)
        }
        try await Task.sleep(for:.milliseconds(330))
        guard let opened=NSApp.windows.first(where:{$0.representedURL?.path==copy.path}) else{preconditionFailure("inline link click did not open PDF")}
        opened.close()
        isolatedClick.close()
        print("PASS mouse click on inline filename opens matching PDF")
        var live=StreamingMarkdown()
        live.update(asset+"\n\n正在生成下一段")
        guard case .prose(let chunk,_) = live.blocks.first?.content else {preconditionFailure()}
        precondition(chunk.runs.first?[ChatImageSource.self]=="figure.png")
        if let path=ProcessInfo.processInfo.environment["JARVIS_ATTACHMENT_FIXTURE"] {
            let urls=try JSONDecoder().decode([String].self,from:Data(contentsOf:URL(fileURLWithPath:path)))
            var checked=Set<URL>()
            for raw in urls {
                guard let original=TranscriptFile.parse(String(raw.dropFirst().dropLast())),original.image || original.ext=="pdf" else{continue}
                let example=(original.image ? "!":"")+"[附件]("+raw+")\n\n下一段"
                live.update(example)
                guard case .prose(let parsed,_) = live.blocks[0].content,let run=parsed.runs.first,
                      let actual=run[ChatImageSource.self] ?? run[ChatFileSource.self],
                      let candidate=TranscriptFile.parse(actual),candidate==original else{preconditionFailure("real link parse")}
                let project=URL(fileURLWithPath:original.path).deletingLastPathComponent().deletingLastPathComponent()
                let base=candidate.base(folder,projects:[project])
                guard let file=candidate.regular(in:base),candidate.resolve(in:folder)==nil else{preconditionFailure("cross-project scope")}
                if !checked.insert(file).inserted {continue}
                if candidate.image {
                    let thumbnail=await ThumbnailJobs.shared.load(candidate,in:base)
                    precondition(thumbnail != nil)
                } else {precondition((PDFDocument(url:file)?.pageCount ?? 0)>0)}
            }
            print("PASS archived streaming attachments validated",checked.count)
            precondition(checked.count==8)
        }
        var demo="### 结果预览\n\n"+wordLink+"\n\n"+asset+"\n\n[下载 PDF](copy.pdf)"
        if let movie=ProcessInfo.processInfo.environment["JARVIS_SAMPLE_VIDEO"] {
            let destination=folder.appendingPathComponent("demo.mp4")
            try fm.copyItem(at:URL(fileURLWithPath:movie),to:destination)
            let frame=await ChatThumbnail.poster(destination)
            let playable=try await ChatThumbnail.asset(destination).load(.isPlayable)
            precondition(frame != nil && playable)
            demo+="\n\n![视频](demo.mp4)"
            print("PASS video poster and AVFoundation playback capability")
        }
        let mediaHost=NSHostingView(rootView:WorkBubble(row:WorkLine(mine:false,text:demo),agent:.codex,folder:folder)
            .padding(18).frame(width:515).fixedSize(horizontal:false,vertical:true)
            .background(Color(nsColor:.windowBackgroundColor)).environmentObject(app).environmentObject(library))
        let mediaWindow=NSWindow(contentRect:.zero,styleMask:.borderless,backing:.buffered,defer:false)
        mediaWindow.contentView=mediaHost
        for _ in 0..<4 {
            mediaHost.layoutSubtreeIfNeeded()
            mediaWindow.setContentSize(mediaHost.fittingSize)
            try await Task.sleep(for:.milliseconds(160))
        }
        let capture=mediaHost.bitmapImageRepForCachingDisplay(in:mediaHost.bounds)!
        mediaHost.cacheDisplay(in:mediaHost.bounds,to:capture)
        try capture.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("media.png"))
        mediaWindow.contentView=nil
        print("PASS image downsampling and rich media reply")
        var frame=ChatFrame()
        frame.activity.steps=[
            .init(id:"cmd1",kind:.tool,text:"Read",state:.done),
            .init(id:"cmd2",kind:.tool,text:"Read",state:.done),
            .init(id:"p",kind:.update,text:"已核对两份实验记录，正在整理报告和配图。",state:.done),
            .init(id:"cmd3",kind:.tool,text:"Write",state:.done)]
        frame.text="### 实验结果\n\n"+wordLink+"\n\n[查看 PDF 报告](copy.pdf)\n\n"+asset+"\n\n正在核对附录…"
        let liveView=NSHostingView(rootView:ChatLiveReply(frame:frame,en:false).padding(24)
            .frame(width:650).fixedSize(horizontal:false,vertical:true)
            .background(Color(nsColor:.windowBackgroundColor)).environment(\.chatMediaRoot,folder))
        mediaWindow.contentView=liveView
        for _ in 0..<5 {
            liveView.layoutSubtreeIfNeeded()
            mediaWindow.setContentSize(liveView.fittingSize)
            try await Task.sleep(for:.milliseconds(120))
        }
        let drawing=liveView.bitmapImageRepForCachingDisplay(in:liveView.bounds)!
        liveView.cacheDisplay(in:liveView.bounds,to:drawing)
        try drawing.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("live-files.png"))
        mediaWindow.contentView=nil
    }
}
