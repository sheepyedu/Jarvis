import Foundation

@MainActor enum SetupChecks {
    static func run(root: URL) async throws {
        let demo = JarvisStore(dataFolder: root.appendingPathComponent("completion-origin/desktop"))
        let instant = Date()
        var item = JournalTodo(
            text: "Automatic", created: instant.addingTimeInterval(-1800), finished: instant, dreamManaged: true)
        demo.desk.todos = [item]
        precondition(TodoDiscovery.completion(item) == nil)
        item.text = "Updated title"
        demo.persist(item)
        let stored = JarvisStore(dataFolder: demo.home).desk.todos[0]
        precondition(stored.dreamManaged == nil && stored.dreamFinished == instant)
        precondition(TodoDiscovery.completion(stored) == nil)
        item.finished = nil
        demo.persist(item)
        item.finished = instant.addingTimeInterval(600)
        demo.persist(item)
        precondition(TodoDiscovery.completion(demo.desk.todos[0]) != nil)
        print(
            "PASS: automatic completions stay out of fresh evidence across manual edits and relaunch. User re-completion is retained."
        )
        for days in [7, 30] {
            let path = root.appendingPathComponent("welcome-\(days)")
            let home = path.appendingPathComponent("desktop")
            let end = Date(timeIntervalSince1970: 1_797_609_600)
            let app = JarvisStore(dataFolder: home)
            let library = MemoryStore(folder: path.appendingPathComponent("memory"))
            var prompts: [String] = []
            let engine = DreamingEngine(
                clock: { end }, sources: { ["jarvis"] },
                answer: { prompt in
                    prompts.append(prompt)
                    return #"{"summary":"OK","edits":[]}"#
                })
            app.desk.chats = [
                ChatLog(entries: [
                    Entry(user: true, text: "OUTSIDE", time: end.addingTimeInterval(-30 * 86400 - 1)),
                    Entry(user: true, text: "MONTH_EDGE", time: end.addingTimeInterval(-30 * 86400)),
                    Entry(user: true, text: "WEEK_EDGE", time: end.addingTimeInterval(-7 * 86400)),
                    Entry(user: true, text: "RECENT", time: end.addingTimeInterval(-1)),
                    Entry(user: true, text: "EXCLUDED_END", time: end),
                ])
            ]
            app.prepareFirstDream(engine: engine)
            precondition(app.section == .connectors && app.firstPanel == .permissions && !app.offerDream)
            app.returnToFirstDream()
            precondition(app.firstPanel == .sources && !app.firstRunning)
            func run(_ args: [String: Any] = [:]) throws -> [String: Any] {
                try engine.command("dream_first", args: args, app: app, memories: library)
            }
            let untouched = try run()
            precondition(untouched["status"] as? String == "needs_selection" && engine.job == nil)
            do {
                _ = try run(["days": days])
                preconditionFailure("MCP cannot choose for the user")
            } catch MemoryTools.Issue.invalidArguments {}
            precondition(untouched["days"] as? Int == 30 && untouched["choices"] == nil)
            precondition(!app.chooseFirstDream(7, engine: engine))
            precondition(!app.confirmFirstScope([], engine:engine))
            precondition(!app.confirmFirstScope(["wrong"],engine:engine))
            if days == 30 {
                precondition(!app.chooseFirstDream(30,engine:engine))
                precondition(app.confirmFirstScope(["jarvis"],engine:engine))
                precondition(app.firstPanel == .confirm && !app.firstRunning)
                precondition(app.chooseFirstDream(30,engine:engine) && app.firstRunning)
                precondition(app.firstDream?.days == 30 && app.mode == .chat)
            } else {
                precondition(app.chooseFirstDream(nil, engine: engine))
                let deferred = try run()
                precondition(deferred["deferred"] as? Bool == true && prompts.isEmpty)
                let later = JarvisStore(dataFolder: home)
                later.prepareFirstDream(engine: engine)
                precondition(later.firstDream?.stage == .deferred && !later.offerDream && later.section == .jarvis)
                precondition(!later.chooseFirstDream(14, engine: engine))
                let stillDeferred = try DreamSetup.load(home)
                precondition(stillDeferred.stage == .deferred)
                later.returnToFirstDream()
                precondition(later.firstPanel == .sources && !later.firstRunning)
                precondition(!later.chooseFirstDream(7, engine: engine))
                let legacy = DreamSetup(stage: .authorized, days: 7, chosenAt: end)
                try JSONEncoder().encode(legacy).write(to: DreamSetup.file(home), options: .atomic)
            }
            precondition(!app.chooseFirstDream(30, engine: engine))
            _ = try run()
            await engine.job?.value
            let info = try engine.firstProgress(home)
            let count = days == 7 ? 2 : 4
            precondition(info?.processed == count && info?.total == count)
            let prompt = prompts.joined(separator:"\n")
            if days==30 {
                precondition(info?.discovery?.recent==3 && info?.discovery?.indexed==4 && info?.discovery?.phase == .complete)
                precondition(prompts.count==2 && prompts[0].contains("ROUND_DRAFT") && prompts[1].contains("ROUND_REVIEW"))
                precondition(prompts[1].contains("OK") && !prompt.contains("MONTH_EDGE") && !prompt.contains("WEEK_EDGE"))
            } else {
                precondition(info?.distribution?.pageCount==1 && prompts.count==1)
                precondition(prompt.contains("WEEK_EDGE") && prompt.contains("RECENT"))
            }
            precondition(!prompt.contains("EXCLUDED_END") && !prompt.contains("OUTSIDE"))
            let saved = try DreamHistory.read(home)
            precondition(saved.initialStart == end.addingTimeInterval(-Double(days) * 86400 - (days==7 ? 0:1)) && saved.cursor == end)
            // Simulate an earlier app release, which had only the initial checkpoint.
            try FileManager.default.removeItem(at: DreamSetup.file(home))
            let reopened = JarvisStore(dataFolder: home)
            reopened.prepareFirstDream(engine: engine)
            precondition(reopened.firstDream?.days == days && !reopened.offerDream && reopened.section == .jarvis)
            let status = try run()
            precondition(
                status["status"] as? String == "completed" && status["days"] as? Int == days && prompts.count == (days==7 ? 1:2))
            let ref = saved.seen.first(where: { $0.value.at == saved.initialStart })!.key
            let item = try await DreamingEngine.evidence(["ref": ref], app: reopened, selection: [])
            precondition((item["items"] as? [[String: Any]])?.count == 1)
        }
        print(
            "PASS: connector-first navigation, two confirmations, single timeline, two passes without inline history, no 7-day selection, explicit deferral, no MCP override, legacy 7-day recovery, progress, reference lookup and pre-onboarding profiles."
        )
    }
}

extension SetupChecks {
    @MainActor static func changes(_ root:URL)throws {
        typealias Object=[String:Any]
        let home=root.appendingPathComponent("receipt-profile")
        try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
        let destination=ReplyDestination.home(UUID()), ticket=UUID()
        let inbox=ReplyInbox()
        inbox.restore(home)
        precondition(inbox.complete(destination,ticket))
        precondition(!inbox.complete(destination,ticket))
        let next=UUID()
        precondition(inbox.complete(destination,next))
        let copy=ReplyInbox()
        copy.restore(home)
        copy.seen(destination,through:ticket)
        precondition(copy.latest(destination)==next)
        copy.seen(destination,through:next)
        precondition(copy.latest(destination)==nil && !copy.complete(destination,next))
        let desktop=WorkDesktopSession()
        desktop.draft="A"
        desktop.agent = .claude
        precondition(desktop.draft.isEmpty)
        desktop.draft="B"
        desktop.agent = .codex
        precondition(desktop.draft=="A" && desktop.canSend && desktop.targets.isEmpty)
        desktop.composeNew()
        precondition(desktop.draft=="A" && !desktop.opening)
        let full=DreamCompletion.digest(Data("calendar\u{0}event-id".utf8))
        let evidence=TodoProof(id:full,appID:"calendar",date:Date(),summary:"meeting",excerpt:"",mine:nil)
        let todo=JournalTodo(text:"review date",proofs:[evidence])
        precondition(todo.dreamRefs.contains(DreamInputs.reference("calendar","event-id")))
        let usage=root.appendingPathComponent("usage-check")
        try FileManager.default.createDirectory(at:usage,withIntermediateDirectories:true)
        let now=Date()
        let today=ISO8601DateFormatter().string(from:now)
        let yesterday=ISO8601DateFormatter().string(from:now.addingTimeInterval(-86400))
        func tokenRow(_ stamp:String,_ count:Int)->String {
            "{\"type\":\"assistant\",\"timestamp\":\"\(stamp)\",\"message\":{\"id\":\"example\",\"usage\":{\"input_tokens\":2,\"output_tokens\":\(count),\"cache_read_input_tokens\":3,\"cache_creation_input_tokens\":4}}}"
        }
        let lines=[tokenRow(yesterday,99),tokenRow(today,1),tokenRow(today,8)].joined(separator:"\n")
        try Data(lines.utf8).write(to:usage.appendingPathComponent("usage.jsonl"))
        let report=ClaudeConsumption.report(root:usage,now:now)
        precondition(report?.total==17 && report?.partial==false)
        precondition(ClaudeConsumption.totals(root:usage,now:now.addingTimeInterval(86400))==0)
        let a=MemoryMatch.Key("InferMesh 模型服务平台")
        precondition(a.score(.init("InferMesh 模型服务与采购平台"))>=75)
        precondition(a.score(.init("其他模型平台"))==0)
        let rows=[
            DreamRow(id:"m1",collection:"memory",label:"A",body:String(repeating:"sample",count:1000),source:"projects",citations:["ref1"]),
            DreamRow(id:"m2",collection:"memory",label:"B",body:"body",source:"projects"),
            DreamRow(id:"e1",collection:"event",label:"event",body:"source",ref:"ref1"),
            DreamRow(id:"t1",collection:"todo",label:"action",body:"check",source:"todo")]
        let pair:Object=["left":"m1","right":"m2","verdict":"same","reason":"same objective"]
        var result:Object=["summary":"done","edits":[],"identityReview":[pair]]
        var reader=DreamInspector(stage:.daily,corpus:rows)
        func lookup(_ name:String,_ args:Object=[:])throws {
            let page=try DreamHarness.search(rows,["name":name,"arguments":args])
            reader.observe(name,args:args,result:page)
        }
        func reject(_ reason:String)throws {
            do{try reader.validate(result,corpus:rows);preconditionFailure("missing "+reason)}
            catch let e as DreamInspector.Rejection {precondition(e.message.contains(reason))}
        }
        try reject("3 remaining")
        try lookup("memory_lookup",["limit":24])
        try lookup("todo_lookup")
        try reject("1 remaining")
        try lookup("memory_lookup",["id":"m1","text_offset":5400])
        try reject("original sources")
        try lookup("evidence_get",["ids":["ref1","not-available"]])
        try reject("needs merges")
        result["merges"]=[["keep":"m1","from":["m2"],"body":"verified","reason":"verified objective"] as Object]
        try reader.validate(result,corpus:rows)
        precondition(reader.receipt.evidenced==["m1"])
        var archived = rows
        archived[1].frozen=true
        archived[1].archivedInto="m1"
        do {try reader.validate(result,corpus:archived);preconditionFailure("retired copy must not block active records")}
        catch let e as DreamInspector.Rejection {precondition(e.message.contains("frozen"))}
        result["merges"]=[]
        try reader.validate(result,corpus:archived)
        archived[1].frozen=nil
        archived[1].archivedInto=nil
        archived[1].paired=true
        result["merges"]=[["keep":"m1","from":["m2"],"body":"verified","reason":"same objective"] as Object]
        do {try reader.validate(result,corpus:archived);preconditionFailure("retiring a linked task")}
        catch let e as DreamInspector.Rejection {precondition(e.message.contains("linked reminders"))}
        print("PASS: unread dedup and restart, draft separation, fuzzy matches, full reads, sources and merge contract")
    }
}
