import Foundation

@MainActor enum ConsolidationChecks {
    static func run(root: URL) async throws {
        typealias Object = [String: Any]
        let date = Date()
        let old = date.addingTimeInterval(-70 * 86400)
        func memory(_ title: String, _ category: MemoryCategory, state: Int = 0) -> MemoryRecord {
            var r = MemoryRecord(
                title: title, body: title, category: category, updated: old, state: state, occurred: old)
            r.dreamManaged = true
            return r
        }
        do {
            var kept=memory("current",.tasks,state:1)
            let old=memory("prior",.tasks,state:1)
            var mirror=memory("frozen mirror",.tasks,state:1)
            mirror.frozenAt=date
            mirror.reminderArchivedInto=old.id
            var records=[kept,old,mirror]
            try MemoryConsolidation.remove([old.id],keeping:kept.id,body:"verified",rows:&records,automatic:true,now:date)
            precondition(records.last?.reminderArchivedInto == kept.id)
            kept.reminderArchivedInto=UUID()
            var desk=PersonalDesk()
            records=[kept]
            _=TaskSync.reconcile(&records,&desk,at:date)
            precondition(records[0].reminderArchivedInto==nil && !records[0].isFrozen)
        }
        for stage in [DreamStage.increment, .late, .daily, .weekly, .monthly] {
            let folder = root.appendingPathComponent("condense-" + stage.rawValue)
            let app = JarvisStore(dataFolder: folder.appendingPathComponent("desktop"))
            let lib = MemoryStore(folder: folder.appendingPathComponent("memory"))
            var one = memory("New goal", .projects, state: 1)
            var two = memory("Old alias", .projects, state: 1)
            let stale = memory("discarded background", .knowledge)
            let task = memory("promise", .tasks, state: 1)
            var link = memory("linked", .knowledge)
            var pinned = memory("pinned", .knowledge)
            pinned.pinned = true
            two.pinned=true
            one.dreamManaged=nil
            var manual = memory("manual", .knowledge)
            manual.dreamManaged = nil
            let recent = MemoryRecord(
                title: "recent", body: "new", category: .knowledge, updated: date.addingTimeInterval(-10),
                dreamManaged: true)
            let key1 = String(repeating: "a", count: 24)
            let key2 = String(repeating: "b", count: 24)
            one.source = "Dreaming · browser#" + key1
            two.source = "Dreaming · github#" + key2
            one.links = [two.id]
            two.links = [one.id, task.id]
            link.links = [two.id, one.id, stale.id]
            one.isPrivate = true
            two.isPrivate = true
            precondition(one.dormantProject(at: date))
            precondition(lib.commitConsolidation([one, two, stale, task, link, pinned, manual, recent]))
            let start = date.addingTimeInterval(-86400)
            let model = DreamPass(
                app, lib, stage: stage, start: start, end: date, replay: true, rows: [DreamEvidence(ref: "ev", source: "github", date: date.addingTimeInterval(-3), title: "update", text: "task", mine: true)], history: DreamHistory(),
                answer: { prompt in
                    precondition(prompt.contains("merges") && prompt.contains("deletions"))
                    return """
                        {"summary":"Condensed","edits":[],"patches":[{"id":"m4","importance":2,"taskDomain":"life","evidence":["e1"]}],
                         "identityReview":[{"left":"m1","right":"m2","verdict":"same","reason":"same project"}],"merges":[{"keep":"m1","from":["m2"],"body":"one updated goal","reason":"same project"}],
                         "deletions":[{"id":"m3","reason":"expired"},{"id":"m4","reason":"not safe"},{"id":"m6","reason":"pinned"},{"id":"m7","reason":"manual"},{"id":"m8","reason":"recent"}]}
                        """
                }, allowed: { true })
            let draft = try await model.prepare()
            let (_, entry, _) = try model.install(draft, all: [], unavailable: [])
            precondition(
                entry.mergedIDs == [two.id.uuidString] && Set(entry.deletedIDs ?? []) == Set([stale.id.uuidString,pinned.id.uuidString,manual.id.uuidString])
                    && entry.preserved == 2)
            let restored = MemoryStore(folder: folder.appendingPathComponent("memory"))
            let rows = Dictionary(uniqueKeysWithValues: restored.records.map { ($0.id, $0) })
            precondition(rows.count == 4 && rows[one.id]?.pinned == true && rows[one.id]?.body == "one updated goal")
            precondition(rows[link.id]?.links == [one.id] && rows[one.id]?.links == [task.id])
            precondition(rows[one.id]?.isPrivate == true && Set(rows[one.id]!.evidenceIDs) == [key1, key2])
            precondition(rows[task.id]?.importance == 2 && rows[task.id]?.taskDomain == "life")
            precondition(rows[pinned.id] == nil && rows[manual.id] == nil && rows[recent.id] == recent)
            precondition(rows[one.id]?.activityDate == old)
            let current = rows[one.id]!
            do {
                _ = try AssistantEdits.apply(
                    name: "memory_delete",
                    args: [
                        "id": current.id.uuidString,
                        "expectedRevision": AssistantEdits.revision(one), "reason": "outdated",
                    ], app: app, memories: restored)
                preconditionFailure("conflict")
            } catch AssistantEdits.Failure.stale {}
            precondition(entry.reductionReasons?[two.id.uuidString] == "same project")
            try DreamGraphBackup.restore(entry.id,app:app,library:lib)
            precondition(lib.allRecords.count == 8 && lib.allRecords.contains(two) && lib.allRecords.contains(stale))
            precondition(lib.allRecords.first { $0.id==link.id }?.links == link.links)
            do {
                try DreamGraphBackup.restore(entry.id,app:app,library:lib)
                preconditionFailure("No double rollback")
            } catch AssistantEdits.Failure.stale {}
            let dup: [String: Any] = [
                "deletions": [["id": "m1", "reason": "first"], ["id": "m1", "reason": "second"]]
            ]
            do {
                _ = try DreamReduction.parse(dup, ids: ["m1"])
                preconditionFailure("double deletion")
            } catch DreamCompletion.Problem.invalid_receipt {}
        }
        do {
            let base=root.appendingPathComponent("completion")
            let app=JarvisStore(dataFolder:base.appendingPathComponent("desktop"))
            let store=MemoryStore(folder:base.appendingPathComponent("memory"))
            let project=memory("Review sprint",.projects,state:1)
            precondition(store.commitConsolidation([project]))
            let ev=DreamEvidence(ref:"sample",source:"notes",date:date.addingTimeInterval(-40),title:"Release",text:"Delivered build and started follow-up.",mine:true)
            let pass=DreamPass(app,store,stage:.increment,start:old,end:date,replay:true,rows:[ev],history:DreamHistory(),
                answer:{ _ in #"{"edits":[],"patches":[{"id":"m1","read":true,"state":3,"completionReason":"Build delivered","evidence":["e1"]}]}"# },allowed:{true})
            let packet=try await pass.prepare()
            _=try pass.install(packet,all:[ev],unavailable:[])
            guard let updated=store.records.first else {preconditionFailure()}
            precondition(updated.state==1 && updated.reviewedByAgent != nil && updated.finishProposal?.reason=="Build delivered")
            store.chooseTopicState(3,for:updated)
            precondition(store.records.first?.state==3 && store.records.first?.finishProposal==nil)
            print("PASS project completion is a proposal until confirmed")
        }
        let isolated = root.appendingPathComponent("limits")
        let app = JarvisStore(dataFolder: isolated.appendingPathComponent("desktop"))
        let store = MemoryStore(folder: isolated.appendingPathComponent("memory"))
        let open = memory("active obligation", .tasks, state: 1)
        var priority = memory("important", .knowledge)
        priority.importance = 2
        precondition(store.commitConsolidation([open, priority]))
        let weekly = DreamPass(
            app, store, stage: .weekly, start: old, end: date, replay: true, rows: [], history: DreamHistory(),
            answer: { _ in
                #"{"edits":[],"patches":[{"id":"m1","state":4,"isPrivate":true},{"id":"m2","importance":0}],"deletions":[{"id":"m1","reason":"aged"},{"id":"m2","reason":"aged"}]}"#
            }, allowed: { true })
        let response = try await weekly.prepare()
        let (_, result, _) = try weekly.install(response, all: [], unavailable: [])
        precondition(
            result.preserved == 2 && store.records.count == 2
                && store.records.contains { $0.id == open.id && $0.isPrivate && $0.state == 1 })
        let refused = DreamPass(
            app, store, stage: .monthly, start: old, end: date, replay: true, rows: [], history: DreamHistory(),
            answer: { _ in throw WorkIssue.contentRestricted }, allowed: { true })
        let disposition = try await refused.prepare()
        precondition(disposition.entry.synthesisDeclined == true && disposition.entry.held == nil)
        let chunk = DreamRow(
            id: "m1", collection: "memory", label: "long", body: String(repeating: "甲", count: 5400) + "结论")
        let tail = try DreamHarness.search(
            [chunk], ["name": "memory_lookup", "arguments": ["id": "m1", "text_offset": 5400]])
        precondition((tail["items"] as? [Object])?.first?["text"] as? String == "结论")
        var human = MemoryRecord(title: "main", body: "manual", category: .knowledge, source: "manual")
        let original = human.id
        var extra = memory("auto", .knowledge)
        let citation = String(repeating: "c", count: 24)
        extra.source = "Dreaming · codex#" + citation
        var all = [human, extra]
        try MemoryConsolidation.remove(
            [extra.id], keeping: original, body: "combined", rows: &all, automatic: false, now: date)
        human = all[0]
        precondition(human.evidenceIDs == [citation] && human.originNotes?.contains("manual") == true)
        var frozen = memory("frozen reference", .knowledge)
        frozen.frozenAt = old
        precondition(store.commitConsolidation([frozen]))
        let late = DreamPass(app, store, stage: .late, start: old, end: date, replay: false,
            rows: [DreamEvidence(ref: "reopen", source: "github", date: date.addingTimeInterval(-5), title: "new evidence", text: "reopened", mine: true)],
            history: DreamHistory(), answer: { brief in
                precondition(!brief.contains("frozen reference"))
                return #"{"edits":[],"patches":[{"id":"m1","frozen":false,"body":"current","memoryDomain":"work","evidence":["e1"]}]}"#
            }, allowed: { true })
        precondition(late.records["m1"]?.isFrozen == true)
        let reactivation = try await late.prepare()
        let (_, renewed, _) = try late.install(reactivation, all: [], unavailable: [])
        precondition(renewed.reactivatedIDs == [frozen.id.uuidString] && store.records.first?.memoryDomain == "work")
        try await acrossPages(root: root)
        print(
            "PASS: first-pass synthesis, daily/weekly/monthly merge, expiry, classification, manual and pinned cards, revisions and graph integrity."
        )
    }
    static func acrossPages(root: URL) async throws {
        let folder = root.appendingPathComponent("initial-coherence")
        let desktop = folder.appendingPathComponent("desktop")
        let app = JarvisStore(dataFolder: desktop)
        let lib = MemoryStore(folder: folder.appendingPathComponent("memory"))
        let now = Date()
        let day = Calendar.current.startOfDay(for: now).addingTimeInterval(-86400 * 4)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        let desk = PersonalDesk()
        try JSONEncoder().encode(desk).write(to: desktop.appendingPathComponent("desk-v1.json"))
        let outside = MemoryRecord(
            title: "EARLIER_PRIVATE", body: "prior", category: .knowledge,
            updated: day.addingTimeInterval(-86400 * 50), dreamManaged: true)
        precondition(lib.commitConsolidation([outside]))
        var count = 0
        let engine = DreamingEngine(pageBytes: 1, clock: { now }, sources: { [] }, initialDays: 30) { prompt in
            count += 1
            precondition(!prompt.contains("EARLIER_PRIVATE"))
            if prompt.contains("首次追溯的全局收尾") {
                precondition(prompt.contains("目标 1") && prompt.contains("目标 2"))
                return
                    #"{"summary":"both delivered","edits":[],"identityReview":[{"left":"m1","right":"m2","verdict":"same","reason":"same project"}],"merges":[{"keep":"m1","from":["m2"],"body":"Combined","reason":"one result"}]}"#
            }
            let input =
                try JSONSerialization.jsonObject(with: Data(prompt.split(separator: "\n").last!.utf8))
                as! [String: Any]
            let ref = input["ref"] as! String
            return """
                {"summary":"trial","edits":[{"tool":"memory_create","arguments":{"category":"projects","title":"目标 \(count)","body":"trial","state":1},"evidence":["\(ref)"]}]}
                """
        }
        app.desk.chats = [
            ChatLog(entries: [
                Entry(user: true, text: "early", time: day),
                Entry(user: true, text: "late", time: day.addingTimeInterval(86400)),
            ])
        ]
        _ = try engine.command("dream_first", args: [:], app: app, memories: lib)
        await engine.job?.value
        let ledger = try DreamHistory.read(desktop)
        precondition(
            count == 3 && ledger.seen.count == 2 && ledger.cursor == now && lib.records.count == 2
                && lib.records.contains(outside))
        precondition(ledger.entries.last?.mergedIDs?.count == 1 && lib.records.contains { $0.evidenceIDs.count == 2 })
        _ = try engine.command("dream_first", args: [:], app: app, memories: lib)
        precondition(engine.job == nil && count == 3)
        let file = folder.appendingPathComponent("dreaming/initial-v1.json")
        var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        saved["status"] = "running"
        saved["created"] = ["stale": "stale", "wrong": "wrong"]
        saved["todos"] = 999
        try JSONSerialization.data(withJSONObject: saved).write(to: file)
        let resumed = DreamingEngine(pageBytes: 1, clock: { now }, sources: { [] }, initialDays: 30) { _ in
            preconditionFailure("synthesis must not be repeated")
        }
        _ = try resumed.command("dream_first", args: [:], app: app, memories: lib)
        await resumed.job?.value
        let status = try resumed.command("dream_status", args: [:], app: app, memories: lib)
        precondition(status["created_memories"] as? Int == 1 && status["created_todos"] as? Int == 0)
    }
}
