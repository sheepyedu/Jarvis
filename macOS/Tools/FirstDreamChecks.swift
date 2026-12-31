import Foundation

enum FirstDreamChecks {
    static func index(count: Int) throws {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let edge = end.addingTimeInterval(-30 * 86400)
        let start = Date()
        func event(_ i: Int, _ date: Date) -> DreamEvidence {
            DreamEvidence(
                ref: "synthetic-\(i)", source: i % 2 == 0 ? "messages" : "jarvis", date: date, title: "同名",
                text: i == 0 ? "早期承诺" : i == count - 1 ? "交付完成" : String(repeating: "普通记录。", count: 16),
                mine: i % 2 == 1, directKey: i % 2 == 0 ? "private-account-\(i%4)" : nil)
        }
        var rows = [event(count, end), event(count - 1, end.addingTimeInterval(-1)), event(count - 2, edge)]
        for i in 0..<(count - 2) { rows.append(event(i, edge.addingTimeInterval(-Double(count - 2 - i) * 120))) }
        let before = Date()
        let store = try FirstDreamIndex.build(rows, boundary: edge, end: end)
        let built = Date()
        defer { store.cleanUp() }
        precondition(store.rows.count == count && store.recent == 2 && store.row("e1")?.ref == "synthetic-0")
        precondition(store.row("e0") == nil && store.row("synthetic-\(count)") == nil)
        typealias Object = [String: Any]
        func items(_ method: String, _ args: Object) throws -> [Object] {
            try FirstDreamReader.query(file: store.file, method: method, args: args)["items"] as! [Object]
        }
        let persons = try items("timeline_overview", ["group_by": "people"])
        precondition(persons.count == 2 && !String(describing: persons).contains("private-account"))
        let early = try items("timeline_search", ["query": "承诺", "direction": "other", "period": "earlier"])
        let recent = try items("timeline_search", ["period": "recent"])
        let near = try items("timeline_context", ["id": "e1", "radius": 1])
        let single = try items("evidence_get", ["id":"e1","offset":0,"ids":NSNull(),"limit":1])
        precondition(single.count == 1)
        precondition((try? items("evidence_get", ["id":"e1","offset":1])) == nil)
        precondition(DreamHarness.issueField("memory_update.id: read a valid ID") == "id")
        precondition(DreamHarness.issueField("memory_update.PRIVATE: unsupported field.") == "unsupported_field")
        let batch = try items("evidence_get", ["ids": ["e1", "synthetic-\(count-1)"]])
        let expanded = try items("timeline_search",["queries":Array(repeating:"unmatched",count:9)+["承诺"],"period":"earlier","limit":100])
        let evidence = try items("evidence_get",["ids":(1...16).map{"e\($0)"},"limit":100])
        let acrossTopics = try items("timeline_search",["topics":(1...18).map{"g\($0)"},"limit":100])
        precondition(expanded.count == 1 && evidence.count == 16 && !acrossTopics.isEmpty)
        precondition(early.count == 1 && early[0]["recent"] as? Bool == false)
        precondition(recent.count == 2 && recent.last?["text"] as? String == "交付完成")
        precondition(near.count == 2 && near[1]["id"] as? String == "e5" && batch.count == 2)
        let bad = try items("timeline_search", ["query": "' OR 1=1 --"])
        precondition(bad.isEmpty)
        let sample = try items("timeline_search", ["queries":["承诺","交付","普通"], "sample":true, "limit":4])
        precondition(sample.count==4 && sample.first?["id"] as? String=="e1" && sample.last?["id"] as? String=="e\(count)")
        if count < 100 {
            let duplicate = try FirstDreamIndex.build(Array(rows.reversed()), boundary: edge, end: end)
            defer { duplicate.cleanUp() }
            precondition(duplicate.digest == store.digest)
        }
        let size = try store.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        print(
            "PASS: first index \(count) events, \(size) bytes; generated \(before.timeIntervalSince(start))s; indexed \(built.timeIntervalSince(before))s; ten queries \(Date().timeIntervalSince(built))s"
        )
    }

    @MainActor static func staging(_ root:URL)throws {
        typealias Object=[String:Any]
        let folder=root.appendingPathComponent("draft-staging")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let contract=DreamCompletion.Contract(key:"test",attempt:1,kind:.organize,stage:.initial,indexed:true,total:112310,sources:18)
        var staging=try FirstDreamStaging(folder:folder,contract:contract)
        let edits:[Object]=(0..<119).map { i in
            let cat=MemoryCategory.allCases[i % MemoryCategory.allCases.count].rawValue
            let args:Object=["category":cat,"title":"Entry \(i)","body":"Grounded fact \(i)"]
            return ["tool":"memory_create","arguments":args,"evidence":["e\(i+1)"]]
        }
        let refs=Set((1...119).map{"e\($0)"})
        let small=try staging.accept(["summary":"test","edits":Array(edits.prefix(5))],allowed:refs,final:true)
        precondition((small["edits"] as? [Object])?.count==5)
        var invalid=edits[5]
        invalid["arguments"]=["category":"knowledge","title":"ill formed","state":99,"body":"test"]
        do {
            _=try staging.accept(["edits":Array(edits.dropFirst(5))+[invalid]],allowed:refs,final:false)
            preconditionFailure("Invalid proposal accepted")
        } catch let r as DreamInspector.Rejection {precondition(r.message.contains("Saved 114"))}
        let resumed=try FirstDreamStaging(folder:folder,contract:contract)
        var copy=resumed
        let final=try copy.accept(["summary":"ready","edits":[]],allowed:refs,final:true)
        precondition((final["edits"] as? [Object])?.count==119)
        print("PASS: no count quotas, 119 grounded proposals across all categories retained after one invalid field and restart")
    }

    @MainActor static func batches(_ root:URL)throws {
        typealias Object=[String:Any]
        let dir=root.appendingPathComponent("live-writes")
        let home=dir.appendingPathComponent("desktop")
        let app=JarvisStore(dataFolder:home)
        let library=MemoryStore(folder:dir.appendingPathComponent("memory"))
        app.assistantLibrary=library
        let end=Date()
        let events=(1...120).map{i in DreamEvidence(ref:"receipt-\(i)",source:"jarvis",
            date:end.addingTimeInterval(Double(i-150)),title:"Test",text:"Evidence \(i)",mine:true)}
        let timeline=try FirstDreamIndex.build(events,boundary:end.addingTimeInterval(-100),end:end)
        defer{timeline.cleanUp()}
        var authorized=true
        let writer=FirstBatchWriter(app:app,library:library,run:"fixture",timeline:timeline,history:DreamHistory(),allowed:{authorized})
        let facts:[Object]=(1...120).map{i in
            ["category":MemoryCategory.allCases[i % MemoryCategory.allCases.count].rawValue,"title":"Record \(i)","body":"Fact \(i)","evidence":["e\(i)"]]
        }
        let read=Set(events.map(\.ref))
        var unknown = facts[0]
        unknown["evidence"] = ["bogus"]
        var absent = facts[0]
        absent["evidence"] = []
        let rejected = try writer.write([facts[0],unknown,absent], read: [])
        let fixes = rejected["results"] as! [Object]
        precondition(fixes.map { DreamHarness.issueField($0["error"] as? String) } ==
                     ["evidence_unread","evidence_unknown","evidence_missing"])
        precondition(library.allRecords.isEmpty)
        for i in stride(from:0,to:120,by:20) {
            let rows=Array(facts[i..<(i+20)])
            let ack=try writer.write(rows,read:read)
            precondition(ack["saved"] as? Int==20)
        }
        let history=try DreamHistory.read(home)
        precondition(history.firstBatches?.count==6 && history.cursor==nil && history.seen.isEmpty)
        let replay=FirstBatchWriter(app:app,library:library,run:"fixture",timeline:timeline,history:history,allowed:{authorized})
        precondition(replay.unchanged.count==120 && Set(library.allRecords.map(\.category)) == Set(MemoryCategory.allCases))
        var row=library.allRecords.first{$0.category == .people}!
        let ix=Int(row.title.split(separator:" ").last!)!-1
        row.body="My correction"
        precondition(library.save(row))
        let changed=FirstBatchReceipt.key(row.id)
        precondition(!replay.unchanged.contains(changed))
        let pass=DreamPass(app,library,stage:.initial,start:end.addingTimeInterval(-200),end:end,
            replay:false,rows:[],history:history,indexed:true,answer:nil,allowed:{true})
        let plan=FirstDreamReviewPlan.make(replay,pass:pass,review:true)
        precondition(plan.protected.contains(changed))
        let catalog=replay.catalog
        let missing=Set(plan.written).subtracting([changed])
        do {
            _=try plan.resolve([:],inspected:missing,corpus:catalog)
            preconditionFailure("A card was skipped")
        } catch let e as DreamInspector.Rejection {precondition(e.message.contains("offset="))}
        _=try plan.resolve([:],inspected:Set(plan.written),corpus:catalog)
        let another=catalog.first{$0.source=="people" && $0.id != changed}!.id
        do {
            _=try plan.resolve(["decisions":[["left":another,"right":changed,"action":"merge",
                "body":"one person","reason":"similar title"]]],inspected:Set(plan.written),corpus:catalog)
            preconditionFailure("Unsafe person merge")
        } catch is DreamInspector.Rejection {}
        func result(_ input:Object)throws->String {
            let ack=try replay.write([input],read:read)
            return (ack["results"] as! [Object])[0]["status"] as! String
        }
        var sameName=facts[ix]
        sameName["evidence"]=["e1","e2"]
        let hit=try result(sameName)
        precondition(hit=="title_exists" && library.allRecords.count==120)
        precondition(library.remove(row.id))
        let deleted=try result(facts[ix])
        precondition(deleted=="removed_by_user" && library.allRecords.count==119)
        authorized=false
        do {_=try replay.write([facts[0]],read:read);preconditionFailure("Scope revoked")}
        catch MemoryTools.Issue.unavailable {}
        print("PASS: 120 live cards across 6 batches, relaunch, partial review, same name, manual correction, removal, scope revoked")
    }

    static func addHistory(home: URL, end: Date) throws {
        struct Event: Encodable {
            let id = UUID()
            let user = true
            let text = "一起核对项目背景、时间和交付日期。"
            let time: Date
        }
        let rows = (1...184673).map { i in
            let age = i <= 138829 ? 31 * 86400 + i * 30 : 100 + (i - 138829) * 30
            return Event(time: end.addingTimeInterval(-Double(age)))
        }
        try JSONEncoder().encode(["fixture": rows]).write(to: home.appendingPathComponent("memory-chat-v1.json"))
    }

    @MainActor static func run(_ root: URL, scale: Bool = false) async throws {
        try index(count: 16)
        try staging(root)
        try batches(root)
        var recorder=ConnectorInfo("just-press-record","录音","Recording","","")
        recorder.connected=true
        recorder.issue=true
        precondition(!FirstDreamReadiness.needsSync(recorder))
        let display=FirstDreamActivity(home:root)
        let file=root.appendingPathComponent("retry-audit.json")
        let previous=DreamAudit(calls:["timeline_search":200],readEvents:(0..<4096).map{String($0)})
        display.begin(file,attempt:2,prior:previous)
        let screen=FirstDreamProgress(phase:.exploring,indexed:110000,recent:46000)
        precondition(display.addingLiveCounts(to:screen).retrieved==4096)
        var inspector=DreamInspector(stage:.initial,corpus:[])
        inspector.restore(previous)
        inspector.observe("timeline_search",args:[:],result:["items":(0..<9).map{["id":"e\($0)","ref":"new\($0)"]}])
        try DreamHarness.data(inspector.receipt).write(to:file)
        let shown=display.addingLiveCounts(to:screen)
        precondition(shown.retrieved==4105 && shown.attempt==2 && shown.thisAttempt==9 && shown.queries==201)
        precondition(FirstDreamStaging.sparse(indexed:112310,sources:18,changes:5))
        print("PASS: JPR readiness, 4096 + 9 cumulative retrievals, retry label and anomalously sparse run detection")
        let dir = root.appendingPathComponent("first-discovery")
        let home = dir.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: home)
        let library = MemoryStore(folder: dir.appendingPathComponent("memory"))
        app.assistantLibrary = library
        let end = Date()
        app.desk.chats = [
            ChatLog(entries: [
                Entry(user: true, text: "FIRST_OLD_SOURCE", time: end.addingTimeInterval(-80 * 86400)),
                Entry(user: true, text: "FIRST_NEW_SOURCE", time: end.addingTimeInterval(-60)),
                Entry(user: true, text: "NEVER_INCLUDED", time: end),
            ])
        ]
        if scale { try addHistory(home: home, end: end) }
        try DreamSetup.save(days: 30, home: home, selected: ["jarvis"], account: app.dreamAccountStamp)
        let engine = DreamingEngine(pageBytes: 32, clock: { end }, sources: { ["jarvis"] })
        func invoke() async throws {
            _ = try engine.command("dream_first", args: [:], app: app, memories: library)
            await engine.job?.value
            if let problem = engine.failure {
                print("First Dream failure", problem)
                throw MemoryTools.Issue.unavailable
            }
        }
        if !scale {
            let runtime = DreamRuntime(engine: engine)
            _ = try engine.command("dream_first", args: [:], app: app, memories: library)
            var reachedReview = false
            for _ in 0..<500 {
                if let live = try engine.firstProgress(home)?.discovery, live.phase == .reviewing, live.retrieved == 2, (live.queries ?? 0)>7
                {
                    reachedReview = true
                    break
                }
                if engine.job == nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard reachedReview else {
                print("Missing live review counters", engine.failure ?? "-")
                throw MemoryTools.Issue.unavailable
            }
            runtime.setPaused(true, app: app)
            await engine.job?.value
            let stopped = try DreamHistory.read(home)
            precondition(library.allRecords.count==2 && stopped.cursor == nil && stopped.entries.isEmpty)
            precondition(stopped.firstBatches?.count==2)
            let status = try engine.command("dream_first", args: [:], app: app, memories: library)
            precondition(status["status"] as? String == "paused" && engine.job == nil)
            runtime.setPaused(false, app: app)
        }
        let started = Date()
        try await invoke()
        let elapsed = Date().timeIntervalSince(started)
        let history = try DreamHistory.read(home)
        let saved = history.entries.last
        precondition(
            history.cursor == end && history.entries.count == 1 && history.seen.count == (scale ? 184675 : 2))
        precondition(saved?.discovery?.retrieved == 2 && saved?.discovery?.recent == (scale ? 45845 : 1))
        precondition(
            saved?.draftTrace?.audit?.calls["timeline_overview"] == 1 && (saved?.trace.audit?.calls["memory_review"] ?? 0) >= 1)
        if !scale {
            precondition(saved?.draftTrace?.retries == 0 && saved?.trace.retries == 0)
            precondition(saved?.trace.tools.filter { $0 == "timeline_search" }.count == 17)
            print(
                "PASS: live counts, pause retains confirmed batches, draft reused, large tool transcript compacted"
            )
        }
        precondition(
            library.allRecords.map(\.title) == ["FINAL_ONLY"] && library.allRecords[0].evidenceIDs.count == 2)
        precondition(saved?.draftTrace?.audit?.rejected.contains("memory_save[2].importance")==true)
        precondition(saved?.draftTrace?.audit?.rejected.contains("dream_complete.moments")==true)
        precondition(saved?.mergedIDs?.count==1 && saved?.graphBackup != nil && saved?.discovery?.batches==2 && saved?.inserted.count==1 && saved?.discovery?.pendingPairs==0)
        try await invoke()
        let next = try DreamHistory.read(home)
        precondition(next.entries.count == 1 && next.pendingCount == 0)
        if !scale {
            let repair=DreamingEngine(clock:{end},sources:{["jarvis"]},answer:{_ in
                #"{"summary":"supplement","edits":[{"tool":"memory_create","arguments":{"title":"Missing context","body":"early context","category":"projects"},"evidence":["e1"]}]}"#
            })
            let activeFile=dir.appendingPathComponent("dreaming/initial-v1.json")
            let oldState=try Data(contentsOf:activeFile)
            try await repair.supplement(saved!,app:app,library:library,scope:["jarvis"])
            let renewed=try DreamHistory.read(home)
            let newState=try Data(contentsOf:activeFile)
            precondition(oldState==newState && renewed.cursor==next.cursor && renewed.nextDaily==next.nextDaily && renewed.seen.count==next.seen.count)
            precondition(renewed.entries.count==2 && Set(library.allRecords.map(\.title))==["FINAL_ONLY","Missing context"])
            print("PASS: explicit supplement preserves the original run, prior memories, cursor, stamps and daily schedule")
        }
        if scale {
            print(
                "PASS: synthetic first pass, \(history.seen.count) indexed, \(saved?.discovery?.recent ?? 0) recent, fixture model + real storage in \(elapsed)s"
            )
        }
        print(
            "PASS: MCP live inserts, mixed validity, retries, cross-batch duplicate review, reversible merge and no repeated commit"
        )
    }
}
