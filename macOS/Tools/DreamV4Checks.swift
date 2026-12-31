import AppKit
import Foundation
import SQLite3

#if !JARVIS_ASSISTANT_FIXTURE || !JARVIS_MEMORY_TEST
#error("Run check-dream-v4.sh with the isolated mock CLI")
#endif

@main @MainActor enum DreamV4Checks {
    typealias Object = [String: Any]
    static let now = Date(timeIntervalSince1970: 1_760_000_000)

    struct Failure: Error, CustomStringConvertible {
        let check: String
        var description: String { check }
    }

    static func expect(_ ok: Bool, _ check: String) throws {
        if !ok { throw Failure(check: check) }
    }

    static func main() async {
        DreamHarness.runIfRequested()
        do {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("DreamV4Checks-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }

            try gateAExposureAndEpistemic(root)
            try gateBSchemaBudgetsAndMultiWave(root)
            try gateCUserSovereigntyPendingAndMatching(root)
            try gateDBackwardCompatLinksAndAnalytics(root)
            try gateEDeepDiscoveryRevocationAndPerformance(root)
            try gateFSearchRankingBucketsAndDiagnostics(root)
            try projectRegressions(root)
            try existingProjectRelations(root)
            try projectMergeUndo(root)
            try taskSyncUndo(root)
            try materialTaskUndo(root)
            try materialTaskScope(root)
            try reusedTaskRelations(root)
            try redirectedPairUndo(root)
            try projectIdentifierCollisions(root)
            try relationIdentity(root)
            try projectEvidence(root)
            print("PASS Dreaming V4.0 & Investor Memory Asset Verification Suite (Gates A–F)")
        } catch {
            print("FAIL Dreaming V4.0:", error)
            exit(1)
        }
    }

    static func projectRegressions(_ root: URL) throws {
        let base = root.appendingPathComponent("project-regressions")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let folder = base.appendingPathComponent("memory")
        let memory = MemoryStore(folder: folder)
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        let ref = DreamInputs.reference("materials", "minutes")
        let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                             replay: false, rows: [], history: DreamHistory(), materialScope: [ref], allowed: { true })
        let entry = DreamEntry(stage: .increment, start: pass.start, end: now, replay: false)
        let draft = DreamPass.Draft(entry: entry, response: [
            "relations": [["岚栖机器人", "核查样机"], ["确认交付", "岩序装备"]],
        ], creates: [
            ("todo_create", ["text": "核查样机"], now),
            ("memory_create", ["category": "projects", "title": "岚栖机器人", "body": "复核中",
                               "projectProfile": ["summary": "样机复核阶段", "productTech": "试点 6 家"]], now),
            ("memory_create", ["category": "projects", "title": "岩序装备", "body": "待交付"], now),
            ("memory_create", ["category": "projects", "title": "内部项目", "body": "私密", "isPrivate": true], now),
            ("memory_create", ["category": "projects", "title": "AI", "body": "独立项目"], now),
            ("todo_create", ["text": "确认交付"], now),
            ("todo_create", ["text": "复核岩序装备合同"], now),
            ("todo_create", ["text": "比较岩序装备与岚栖机器人"], now),
            ("todo_create", ["text": "检查内部项目准备情况"], now),
            ("todo_create", ["text": "Check MAIL delivery"], now),
        ], index: [:])
        let (_, receipt, _) = try pass.install(draft, all: [], unavailable: [])
        let rows = MemoryStore(folder: folder).records
        let index = TopicIndex(rows)
        guard var project = rows.first(where: { $0.title == "岚栖机器人" }),
              let second = rows.first(where: { $0.title == "岩序装备" }) else { throw Failure(check: "J62 projects") }
        try expect(receipt.addedTodos == 6 && receipt.linked == 3 && app.desk.taskPairs?.count == 6 &&
            index[project].map(\.title) == ["核查样机"] &&
            Set(index[second].map(\.title)) == ["确认交付", "复核岩序装备合同"] &&
            rows.filter { $0.category == .tasks }.allSatisfy { $0.exposedSources == [ref] },
            "J62 both relation orders, unique fallback, ambiguity and material provenance survive reload")
        project.projectProfile?.productTech = "试点 7 家"
        try expect(memory.save(project), "J45 save")
        let reloaded = MemoryStore(folder: folder)
        let log = reloaded.records.first(where: { $0.id == project.id })?.changeLog?.last
        let change = reloaded.pendingChanges.first
        try expect(log?.summary == "更新产品技术" && log?.before == "产品技术 · 试点 6 家" &&
            log?.after == "产品技术 · 试点 7 家" && change?.beforeSummary == log?.before &&
            change?.afterSummary == log?.after, "J45 actual field in both history and pending changes")
        project = reloaded.records.first { $0.id == project.id }!
        project.projectProfile?.marketCompetition = "新增方案"
        try expect(reloaded.save(project) && reloaded.pendingChanges.first?.beforeSummary == "市场竞争 · 未设置" &&
                   reloaded.pendingChanges.first?.afterSummary == "市场竞争 · 新增方案", "J45 consecutive edits stay paired by field")
        project = reloaded.records.first { $0.id == project.id }!
        project.projectProfile?.background = "新增背景"
        project.projectProfile?.marketCompetition = nil
        try expect(reloaded.save(project) && reloaded.pendingChanges.first?.afterSummary == "项目背景 · 新增背景 / 市场竞争 · 未设置",
                   "J45 multiple profile changes and clearing a value")
        let unclassified = try JSONDecoder().decode(DailyKeyEvent.self, from: Data(#"{"title":"预计下月量产，仍待确认"}"#.utf8))
        let fact = try JSONDecoder().decode(DailyKeyEvent.self, from: Data(#"{"title":"已确认","epistemicKind":"fact"}"#.utf8))
        try expect(unclassified.epistemicKind == nil && fact.epistemicKind == .fact, "J52 absent and explicit event kinds")
        var prediction = MemoryRecord(title: "未确认预测", body: "预计下月量产，仍待确认", category: .knowledge, updated: now)
        let local = MemoryOverviewView.recentMemories([prediction])
        try expect(local.count == 1 && local[0].resolvedEpistemicKind == nil, "J52 unlabeled recent memory")
        prediction.epistemicKind = .inference
        let explicit = MemoryOverviewView.recentMemories([prediction])
        try expect(explicit.first?.resolvedEpistemicKind == .inference, "J52 retain an explicit user label")
        print("PASS J45 project profile changes, J52 optional event kinds, J62 transactional project links")
    }

    static func existingProjectRelations(_ root: URL) throws {
        let base = root.appendingPathComponent("existing-projects")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let folder = base.appendingPathComponent("memory")
        let memory = MemoryStore(folder: folder)
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        let names = ["未修改", "仅核对", "反向核对", "修改正文", "建议完成", "并发修改", "私密", "冻结", "同名项目", "同名项目", "未关联"]
        var projects = names.map { MemoryRecord(title: $0, body: "原文", category: .projects, updated: now) }
        projects[6].isPrivate = true
        projects[7].frozenAt = now
        try expect(memory.commitConsolidation(projects), "J62 seed existing projects")
        let old = JournalTodo(text: "已有待办")
        app.desk.todos = [old]
        let event = DreamEvidence(ref: DreamInputs.reference("notes", "review"), source: "notes",
                                  date: now.addingTimeInterval(-1), title: "项目核对", text: "交付复核", mine: true)
        let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                             replay: false, rows: [event], history: DreamHistory(), allowed: { true })
        func key(_ i: Int) -> String { pass.records.first { $0.value.id == projects[i].id }!.key }
        let patches: [Object] = [
            ["id": key(1), "read": true], ["id": key(2), "read": true],
            ["id": key(3), "read": true, "body": "已修改"], ["id": key(4), "done": true],
            ["id": key(5), "read": true, "body": "不应覆盖"],
            ["id": key(8), "read": true], ["id": key(9), "read": true], ["id": key(10), "done": true],
        ].map { $0.merging(["evidence": ["e1"]]) { value, _ in value } }
        let tasks = ["复核票据", "核查存货", "确认回款", "访谈采购", "跟进交付", "查验签字", "核对封存", "联系卖方", "核验同名", "核验编号"]
        var relations = zip(names, tasks).map { [$0, $1] }
        relations[2].reverse()
        relations[9][0] = key(9)
        relations.append([names[0], old.text])
        let ambiguous = "跟进同名项目合同"
        let edits: [Object] = (tasks + [ambiguous]).map {
            ["tool": "todo_create", "arguments": ["text": $0], "evidence": ["e1"]]
        }
        let response: Object = ["summary": "项目复核", "edits": edits, "relations": relations, "patches": patches]
        let receipt = try installProjectResponse(response, in: pass) {
            projects[5].body = "用户编辑"
            try expect(memory.commitConsolidation(projects), "J62 edit while pass in flight")
        }
        let rows = MemoryStore(folder: folder).allRecords
        for i in tasks.indices {
            let task = rows.first { $0.category == .tasks && $0.title == tasks[i] }
            let expected = i < 5 || i == 9 ? [projects[i].id] : []
            try expect(task?.links == expected, "J62 persisted links for \(names[i])")
        }
        for i in 1...4 {
            let row = rows.first { $0.id == projects[i].id }
            try expect(row?.reviewedByAgent == event.date && row?.finishProposal == nil,
                       "J62 preserve review and clear obsolete completion for \(names[i])")
        }
        try expect(receipt.linked == 6 && rows.first { $0.id == projects[3].id }?.body == "已修改"
            && rows.first { $0.id == projects[5].id } == projects[5], "J62 revision ownership")
        try expect(rows.first { $0.id == projects[10].id }?.finishProposal != nil
            && rows.first { $0.title == old.text }?.links == [] && rows.first { $0.title == ambiguous }?.links == [],
            "J62 retain unrelated proposal, skip pre-existing to-do and ambiguous same-source names")
        print("PASS J62 unchanged, review-only in both orders, body, finish proposal, concurrent edits, privacy, freeze and duplicate names")
    }

    // Use the same evidence and short identifiers for validation, parsing and commit.
    static func installProjectResponse(_ response: Object, in pass: DreamPass,
                                       beforeInstall: () throws -> Void = {}) throws -> DreamEntry {
        var corpus = pass.records.map { key, row in
            DreamRow(id: key, collection: "memory", label: row.title, body: row.body)
        }
        corpus += pass.todos.map { key, todo in
            DreamRow(id: key, collection: "todo", label: todo.text, body: "")
        }
        var index = [String: DreamEvidence]()
        for (offset, event) in pass.rows.enumerated() {
            let key = "e\(offset + 1)"
            index[key] = event
            corpus.append(DreamRow(id: key, collection: "event", label: event.title, body: event.text, ref: event.ref))
        }
        try DreamCompletion.validate(response, kind: .organize, corpus: corpus)
        let json = try JSONSerialization.data(withJSONObject: response)
        let draft = try pass.parse(String(decoding: json, as: UTF8.self), index: index)
        try beforeInstall()
        return try pass.install(draft, all: pass.rows, unavailable: []).1
    }

    static func projectMergeUndo(_ root: URL) throws {
        for scenario in ["existing", "proposed", "no-proposal", "no-link", "user-edit"] {
            let base = root.appendingPathComponent("merge-undo-" + scenario)
            let desktop = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
            let app = JarvisStore(dataFolder: desktop), memory = MemoryStore(folder: folder)
            app.assistantLibrary = memory
            app.bindTaskSync(memory)
            let k1 = MemoryRecord(title: "K1", body: "原始记录", category: .knowledge, updated: now)
            let k2 = MemoryRecord(title: "K2", body: "补充记录", category: .knowledge, updated: now)
            var project = MemoryRecord(title: "P", body: "交付复核", category: .projects, updated: now, links: [k1.id])
            if scenario != "proposed" && scenario != "no-proposal" {
                project.finishProposal = TodoCompletionProposal(signature: "previous", at: now, reason: "试点结束", sources: ["notes"])
            }
            try expect(memory.commitConsolidation([project, k1, k2]), "J62 seed undo graph")
            let event = DreamEvidence(ref: DreamInputs.reference("notes", scenario), source: "notes",
                date: now.addingTimeInterval(-5), title: "交付纪要", text: "试点结束，还要复核交付。", mine: true)
            let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                replay: false, rows: [event], history: DreamHistory(), allowed: { true })
            func key(_ row: MemoryRecord) -> String { pass.records.first { $0.value.id == row.id }!.key }
            let linked = scenario != "no-link"
            var response: Object = [
                "summary": "归并交付记录",
                "edits": [["tool": "todo_create", "arguments": ["text": "复核交付"], "evidence": ["e1"]]],
                "merges": [["keep": key(k2), "from": [key(k1)], "body": "交付记录", "reason": "同一事项"]],
                "relations": linked ? [["P", "复核交付"]] : [],
            ]
            if scenario == "proposed" {
                response["patches"] = [["id": key(project), "done": true, "evidence": ["e1"]]]
            }
            let receipt = try installProjectResponse(response, in: pass)
            let saved = MemoryStore(folder: folder)
            let disk = JarvisStore(dataFolder: desktop)
            guard var live = saved.allRecords.first(where: { $0.id == project.id }),
                  let task = saved.allRecords.first(where: { $0.category == .tasks }),
                  let backup = try DreamHistory.read(desktop).entries.first(where: { $0.id == receipt.id })?.graphBackup
            else { throw Failure(check: "J62 missing graph backup or task") }
            try expect(live.links == [k2.id] && task.links == (linked ? [project.id] : [])
                && (live.finishProposal == nil) == linked && !saved.allRecords.contains(k1), "J62 merged state \(scenario)")
            if scenario == "proposed" { try expect(live.reviewedByAgent == event.date, "J62 in-pass proposal") }
            try expect(backup.expected[project.id.uuidString] == AssistantEdits.revision(live),
                       "J62 backup must match final persisted project \(scenario)")
            if scenario == "user-edit" {
                live.body = "用户随后修改"
                try expect(saved.save(live), "J62 save post-commit user edit")
                do {
                    try DreamGraphBackup.restore(receipt.id, app: disk, library: saved)
                    throw Failure(check: "J62 undo overwrote user edit")
                } catch AssistantEdits.Failure.stale {}
                let unchanged = MemoryStore(folder: folder).allRecords
                try expect(unchanged.first { $0.id == project.id }?.body == live.body && !unchanged.contains(k1)
                    && unchanged.contains(task), "J62 preserve conflicting user edit")
                continue
            }
            try DreamGraphBackup.restore(receipt.id, app: disk, library: saved)
            let restored = MemoryStore(folder: folder).allRecords
            let current = restored.first { $0.id == project.id }
            try expect(restored.contains(k1) && restored.contains(k2) && restored.contains(task)
                && current?.links == [k1.id] && (current?.finishProposal == nil) == linked
                && JarvisStore(dataFolder: desktop).desk.todos.map(\.text) == ["复核交付"], "J62 undo \(scenario)")
        }
        print("PASS J62 immediate merge undo preserves the new task, drops obsolete proposals and rejects user edits")
    }

    static func taskSyncUndo(_ root: URL) throws {
        for scenario in ["private", "private-no-link", "title", "title-no-link", "priority", "due", "clear",
                         "combined", "reuse", "reuse-no-link", "unchanged", "user-edit"] {
            try taskSyncUndo(root, scenario: scenario)
        }
        print("PASS J62 task privacy, paired edits, reused task, conflict and independent values across undo and resync")
    }

    static func taskSyncUndo(_ root: URL, scenario: String) throws {
        let base = root.appendingPathComponent("sync-undo-" + scenario)
        let desktop = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
        let app = JarvisStore(dataFolder: desktop), memory = MemoryStore(folder: folder)
        let old = now.addingTimeInterval(-600)
        let k1 = MemoryRecord(title: "K1", body: "原始依据", category: .knowledge, updated: old)
        let k2 = MemoryRecord(title: "K2", body: "复核依据", category: .knowledge, updated: old)
        let linked = !scenario.hasSuffix("-no-link"), clear = scenario == "clear"
        let task = MemoryRecord(title: "周一发货", body: "核对出库单", category: .tasks, updated: old,
                                state: 1, links: linked ? [k1.id] : [], dreamManaged: true,
                                importance: clear ? 2 : 1, deadline: clear ? now : nil)
        try expect(memory.commitConsolidation([task, k1, k2]), "J62 seed task graph")
        let original = JournalTodo(text: task.title, due: task.deadline, priority: clear, created: old, dreamManaged: true)
        let reuse = scenario.hasPrefix("reuse"), privacy = scenario.hasPrefix("private")
        if !reuse {
            app.desk.todos = [original]
            app.desk.taskPairs = [TaskPair(task, todo: original.id, fromTodo: true)]
        }
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        let event = DreamEvidence(ref: DreamInputs.reference("notes", scenario), source: "notes",
            date: now.addingTimeInterval(-5), title: "发货确认", text: "发货安排已更新", mine: true)
        let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                             replay: false, rows: [event], history: DreamHistory(), allowed: { true })
        func key(_ row: MemoryRecord) -> String { pass.records.first { $0.value.id == row.id }!.key }
        let title = scenario.hasPrefix("title") || ["combined", "user-edit"].contains(scenario) ? "周五发货" : task.title
        let important = reuse || ["priority", "combined"].contains(scenario)
        let due = reuse || ["due", "combined"].contains(scenario) ? now.addingTimeInterval(86400) : nil
        var fields: Object = [:]
        if title != task.title || reuse { fields["text"] = title }
        if important { fields["priority"] = true }
        if let due { fields["due"] = due.formatted(.iso8601) }
        if clear { fields["priority"] = false; fields["due"] = "" }
        let edits: [Object] = reuse ? [["tool": "todo_create", "arguments": fields, "evidence": ["e1"]]] : []
        var patches = [Object]()
        if !reuse && scenario != "unchanged" {
            if privacy { fields["isPrivate"] = true }
            fields["id"] = privacy ? key(task) : pass.todos.first { $0.value.id == original.id }!.key
            fields["evidence"] = ["e1"]
            patches.append(fields)
        }
        if scenario == "combined" {
            // Domains belong to the memory card, independently of shared reminder fields.
            patches.append(["id": key(task), "memoryDomain": "work", "evidence": ["e1"]])
        }
        let response: Object = [
            "summary": "更新发货安排", "edits": edits, "patches": patches,
            "merges": [["keep": key(k2), "from": [key(k1)], "body": "归并发货依据", "reason": "同一事项"]],
        ]
        let receipt = try installProjectResponse(response, in: pass)
        var synchronized: MemoryRecord?
        var reminder: JournalTodo?
        func verify(_ phase: String, merged: Bool) throws {
            let rows = MemoryStore(folder: folder).allRecords
            let desk = JarvisStore(dataFolder: desktop).desk
            let visible = TaskSync.visible(rows, desk, at: now, finished: false)
            let context = "J62 \(scenario) \(phase)"
            guard let row = rows.first(where: { $0.id == task.id }), rows.filter({ $0.category == .tasks }).count == 1,
                  let todo = visible.first, visible.count == 1 else { throw Failure(check: context + " unique task and reminder") }
            let edges = linked ? [merged ? k2.id : k1.id] : []
            try expect(row.links == edges && rows.contains(k1) != merged, context + " knowledge edge")
            try expect(row.title == title && todo.text == title && (row.importance == 2) == important
                && todo.priority == important && row.taskDeadline == due && todo.due == due, context + " shared fields")
            if privacy {
                try expect(row.isPrivate && row.privateReminder?.id == original.id && todo.privateTaskID == task.id
                    && desk.todos.isEmpty && (desk.taskPairs ?? []).isEmpty, context + " private projection only")
            } else {
                try expect(!row.isPrivate && desk.todos.count == 1 && desk.taskPairs?.count == 1
                    && desk.taskPairs?.first?.task == task.id && desk.taskPairs?.first?.todo == todo.id
                    && (!reuse || desk.taskPairs?.first?.createdTask == false), context + " persistent pairing")
            }
            if scenario == "combined" {
                try expect(row.memoryDomain == "work", context + " memory domain")
            }
            if var expected = synchronized {
                expected.links = edges
                try expect(row == expected && todo == reminder, context + " only knowledge link changed")
            } else {
                synchronized = row
                reminder = todo
            }
        }
        try verify("committed", merged: true)
        let disk = JarvisStore(dataFolder: desktop), saved = MemoryStore(folder: folder)
        if scenario == "user-edit" {
            var edited = synchronized!
            edited.body = "用户修改了出库单"
            try expect(saved.save(edited), "J62 user edit")
            do {
                try DreamGraphBackup.restore(receipt.id, app: disk, library: saved)
                throw Failure(check: "J62 undo overwrote edited task")
            } catch AssistantEdits.Failure.stale {}
            let untouched = MemoryStore(folder: folder).allRecords
            try expect(untouched.first(where: { $0.id == task.id })?.body == edited.body && !untouched.contains(k1),
                       "J62 conflict is atomic")
            return
        }
        try DreamGraphBackup.restore(receipt.id, app: disk, library: saved)
        try verify("restored", merged: false)
        try DreamTransaction.syncTasks(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), at: now)
        try verify("resynced", merged: false)
    }

    static func materialTaskUndo(_ root: URL) throws {
        let base = root.appendingPathComponent("material-task-undo")
        let desktop = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
        let app = JarvisStore(dataFolder: desktop), memory = MemoryStore(folder: folder)
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        let ref = DreamInputs.reference("materials", "approved-minutes")
        let event = DreamEvidence(ref: ref, source: "materials", date: now.addingTimeInterval(-5),
                                  title: "交割纪要", text: "跟进原项目交割资料", mine: nil)
        var history = DreamHistory()
        history.materialLengths = [ref: event.text.count]
        try history.save(desktop)
        let proposal = TodoCompletionProposal(signature: "done", at: now, reason: "曾预计交割", sources: ["materials"])
        var a = MemoryRecord(title: "原项目", body: "交割", category: .projects, updated: now, finishProposal: proposal)
        a.exposedSources = [ref]
        var b = a
        b.id = UUID()
        b.title = "新项目"
        try expect(memory.commitConsolidation([a, b]), "J62 seed approved projects")
        let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                             replay: false, rows: [event], history: history, materialScope: [ref], allowed: { true })
        let source = pass.records.first { $0.value.id == a.id }!.key
        let keep = pass.records.first { $0.value.id == b.id }!.key
        let response: Object = [
            "summary": "归并项目别名", "edits": [["tool": "todo_create", "arguments": ["text": "核对交割资料"], "evidence": ["e1"]]],
            "relations": [[a.title, "核对交割资料"]],
            "identityReview": [["left": source, "right": keep, "verdict": "same", "reason": "同一项目"]],
            "merges": [["keep": keep, "from": [source], "body": "交割", "reason": "同一项目"]],
        ]
        let receipt = try installProjectResponse(response, in: pass)
        func verify(merged: Bool) throws {
            let rows = MemoryStore(folder: folder).allRecords
            let desk = JarvisStore(dataFolder: desktop).desk
            guard let mirror = rows.first(where: { $0.category == .tasks }), let todo = desk.todos.first else {
                throw Failure(check: "J62 lost material task")
            }
            try expect(rows.count == (merged ? 2 : 3) && rows.allSatisfy { $0.finishProposal == nil }
                && mirror.links == [merged ? b.id : a.id] && mirror.exposedSources == [ref]
                && desk.todos.count == 1 && desk.taskPairs?.first?.task == mirror.id
                && todo.proofs?.filter { $0.appID == "materials" }.map(\.id) == [ref],
                "J62 project link, obsolete proposals and approved material exposure, merged=\(merged)")
        }
        try verify(merged: true)
        try DreamGraphBackup.restore(receipt.id, app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder))
        try verify(merged: false)
        try DreamTransaction.syncTasks(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), at: now)
        try verify(merged: false)
        print("PASS J62 approved task proof, original project and invalidated proposals survive merge undo")
    }

    static func materialTaskScope(_ root: URL) throws {
        for scenario in ["link", "both", "reverse", "unchanged"] {
            let base = root.appendingPathComponent("task-scope-" + scenario)
            let desktop = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
            let app = JarvisStore(dataFolder: desktop), memory = MemoryStore(folder: folder)
            app.assistantLibrary = memory
            app.bindTaskSync(memory)
            let old = now.addingTimeInterval(-300)
            let a = DreamInputs.reference("materials", "order"), b = DreamInputs.reference("materials", "deadline")
            let original = DreamEvidence(ref: a, source: "materials", date: old, title: "订单", text: "到货验收", mine: nil)
            let update = DreamEvidence(ref: b, source: "materials", date: now.addingTimeInterval(-1),
                title: "补充", text: "到货验收归到入库项目，明天到期，优先处理。", mine: nil)
            var history = DreamHistory()
            history.materialLengths = [a: original.text.count]
            try history.save(desktop)
            var project = MemoryRecord(title: "入库项目", body: "准备", category: .projects, updated: old)
            var k1 = MemoryRecord(title: "入库单", body: "凭证", category: .knowledge, updated: old)
            var k2 = MemoryRecord(title: "签收单", body: "凭证", category: .knowledge, updated: old)
            var task = MemoryRecord(title: "到货验收", body: "原始任务", category: .tasks, updated: old,
                                    state: 1, links: [k1.id], importance: 1)
            project.exposedSources = [a]
            k1.exposedSources = [a]
            k2.exposedSources = [a]
            task.exposedSources = [a]
            try expect(memory.commitConsolidation([project, k1, k2, task]), "J62 material scope fixtures")
            let pass = DreamPass(app, memory, stage: .increment, start: old, end: now, replay: false,
                rows: [original, update], history: history, materialScope: [a, b], allowed: { true })
            func key(_ row: MemoryRecord) -> String { pass.records.first { $0.value.id == row.id }!.key }
            let link = scenario != "unchanged"
            let attributes = scenario == "both" || scenario == "reverse"
            let due = now.addingTimeInterval(86400)
            var args: Object = ["text": task.title]
            if attributes { args["due"] = due.formatted(.iso8601); args["priority"] = true }
            let edge = scenario == "reverse" ? [project.title, task.title] : [task.title, project.title]
            let response: Object = ["summary": "补充", "edits": [
                ["tool": "todo_create", "arguments": args, "evidence": ["e2"]]],
                "relations": link ? [edge] : [],
                "merges": [["keep": key(k2), "from": [key(k1)], "body": "凭证", "reason": "同一张单"]]]
            let receipt = try installProjectResponse(response, in: pass)
            func check(_ merged: Bool) throws {
                let disk = JarvisStore(dataFolder: desktop), saved = MemoryStore(folder: folder)
                let rows = saved.allRecords
                guard let pair = disk.desk.taskPairs?.first, let todo = disk.desk.todos.first,
                      let row = rows.first(where: { $0.id == pair.task }) else { throw Failure(check: scenario) }
                let edges = [merged ? k2.id : k1.id] + (link ? [project.id] : [])
                try expect(disk.desk.todos.count == 1 && disk.desk.taskPairs?.count == 1 && pair.todo == todo.id
                    && row.id == task.id && pair.createdTask == false && Set(row.links) == Set(edges)
                    && row.taskDeadline == (attributes ? due : nil) && (row.importance == 2) == attributes
                    && Set(todo.dreamRefs).isSuperset(of: [a, b]), "J62 scope identity and values \(scenario)")
                let narrowed = DreamPass(disk, saved, stage: .increment, start: old, end: now, replay: false,
                    rows: [original], history: try DreamHistory.read(desktop), materialScope: [a], allowed: { true })
                try expect(row.sourceReferences.contains(b) == link
                    && narrowed.records.values.contains { $0.id == row.id } == !link,
                    "J62 narrow material access \(scenario)")
            }
            try check(true)
            try DreamGraphBackup.restore(receipt.id, app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder))
            try check(false)
            try DreamTransaction.syncTasks(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), at: now)
            try check(false)
            _ = try DreamTransaction.revoke(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), refs: [b])
            try DreamTransaction.syncTasks(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), at: now)
            let retained = MemoryStore(folder: folder).allRecords.filter { $0.category == .tasks }
            try expect(retained == (!link ? [task] : [])
                && JarvisStore(dataFolder: desktop).desk.todos.isEmpty, "J62 revoke only material-derived work \(scenario)")
        }
        print("PASS J62 reused task material sources, narrowed access and revocation")
    }

    static func reusedTaskRelations(_ root: URL) throws {
        for reverse in [false, true] {
            let base = root.appendingPathComponent("reuse-relations-\(reverse)")
            let desktop = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
            let app = JarvisStore(dataFolder: desktop), memory = MemoryStore(folder: folder)
            app.assistantLibrary = memory
            app.bindTaskSync(memory)
            let task = MemoryRecord(title: "验收新样品", body: "抽样", category: .tasks, updated: now, state: 1)
            let knowledge = MemoryRecord(title: "验收标准", body: "按批核验", category: .knowledge, updated: now)
            let project = MemoryRecord(title: "试点", body: "交付", category: .projects, updated: now)
            try expect(memory.commitConsolidation([task, knowledge, project]), "J62 existing task")
            let ev = DreamEvidence(ref: DreamInputs.reference("notes", "trial"), source: "notes",
                date: now.addingTimeInterval(-5), title: "试点", text: "试点按验收标准验收新样品", mine: true)
            let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                replay: false, rows: [ev], history: DreamHistory(), allowed: { true })
            let edge = reverse ? [knowledge.title, task.title] : [task.title, knowledge.title]
            let response: Object = ["summary": "收货", "relations": [edge, [task.title, project.title], edge],
                "edits": [["tool": "todo_create", "arguments": ["text": task.title], "evidence": ["e1"]]]]
            let entry = try installProjectResponse(response, in: pass)
            for step in 0...2 {
                if step > 0 {
                    try DreamTransaction.syncTasks(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), at: now)
                }
                let rows = MemoryStore(folder: folder).allRecords, desk = JarvisStore(dataFolder: desktop).desk
                try expect(entry.linked == 2 && desk.todos.count == 1 && desk.taskPairs?.map(\.task) == [task.id]
                    && rows.first { $0.id == knowledge.id }?.links == (reverse ? [task.id] : [])
                    && rows.first { $0.id == task.id }?.links == (reverse ? [project.id] : [knowledge.id, project.id])
                    && rows.first { $0.id == project.id }?.links == [], "J62 preserve both ordinary and project relations")
            }
        }
        print("PASS J62 existing task retains directed knowledge and project links without duplicates")
    }

    static func redirectedPairUndo(_ root: URL) throws {
        for variant in ["private", "public", "native-delete", "generated-delete", "reminder-edit"] {
            for syncFirst in [false, true] {
                try redirectedPairUndo(root, variant: variant, syncFirst: syncFirst)
            }
        }
        print("PASS J62 public/private pair redirection, native/generated deletion, concurrent reminder edits and automatic resync")
    }

    static func redirectedPairUndo(_ root: URL, variant: String, syncFirst: Bool) throws {
        let context = "J62 \(variant) syncFirst=\(syncFirst)"
        let base = root.appendingPathComponent("task-pair-\(variant)-\(syncFirst)")
        let desktop = base.appendingPathComponent("desktop"), folder = base.appendingPathComponent("memory")
        let app = JarvisStore(dataFolder: desktop), memory = MemoryStore(folder: folder)
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        let old = now.addingTimeInterval(-600)
        let deleting = variant.hasSuffix("-delete"), generated = variant == "generated-delete"
        let source = MemoryRecord(title: "周一发货", body: "一号单", category: .tasks, updated: old,
                                  state: 1, importance: generated ? 2 : 1)
        let keep = MemoryRecord(title: "复核发货", body: "二号单", category: .tasks, updated: old,
                                isPrivate: variant == "private", state: 1)
        var todo = generated ? TaskSync.project(source, as: source.id) : JournalTodo(text: source.title, created: old)
        todo.dreamManaged = true
        try expect(memory.commitConsolidation([source, keep]), "J62 pair fixture")
        app.desk.todos = [todo]
        app.desk.taskPairs = [TaskPair(source, todo: todo.id, fromTodo: !generated)]
        let ev = DreamEvidence(ref: DreamInputs.reference("notes", "shipment"), source: "notes",
            date: now.addingTimeInterval(-5), title: "发货时间", text: "周五发货", mine: true)
        let index = try DreamDeltaIndex.build(rows: [ev], deltas: [
            .init(ref: ev.ref, source: ev.source, occurred: ev.date, discovered: now, changeKind: .new,
                  isLate: false, signature: DreamStamp.signature(ev), revision: nil)
        ], end: now, coverage: [])
        defer { index.cleanUp() }
        let pass = DreamPass(app, memory, stage: .increment, start: old, end: now, replay: false,
                             rows: [ev], history: DreamHistory(), deltaIndex: index, allowed: { true })
        let target = pass.records.first { $0.value.id == keep.id }!.key
        let from = pass.records.first { $0.value.id == source.id }!.key
        var response: Object = [
            "summary": "发货改期", "edits": [],
            "patches": [["id": "t1", "text": "周五发货", "evidence": ["e1"]]],
        ]
        if deleting {
            response["deletions"] = [["id": from, "reason": "停止跟进"]]
        } else {
            response["merges"] = [["keep": target, "from": [from], "body": "合并发货", "reason": "相同订单"]]
        }
        let receipt = try installProjectResponse(response, in: pass)
        func sync() throws {
            try DreamTransaction.syncTasks(app: JarvisStore(dataFolder: desktop), library: MemoryStore(folder: folder), at: now)
        }
        for step in 0...(syncFirst ? 1 : 0) {
            if step > 0 { try sync() }
            let rows = MemoryStore(folder: folder).allRecords
            let desk = JarvisStore(dataFolder: desktop).desk
            try expect(rows.map(\.id) == [keep.id], context + " removed card not recreated")
            if deleting {
                try expect((desk.taskPairs ?? []).isEmpty && desk.todos.map(\.id) == (generated ? [] : [todo.id]),
                           context + " reminder ownership after deletion")
            } else if keep.isPrivate {
                try expect(rows.first?.privateReminder?.id == todo.id && desk.todos.isEmpty && (desk.taskPairs ?? []).isEmpty
                    && TaskSync.visible(rows, desk, at: now, finished: false).count == 1, context + " private projection")
            } else {
                try expect(desk.taskPairs?.map(\.task) == [keep.id] && desk.todos.map(\.id) == [todo.id], context + " redirected pair")
            }
        }
        let disk = JarvisStore(dataFolder: desktop)
        if variant == "reminder-edit" {
            disk.desk.todos[0].text = "用户已改期"
            let paths = ["desktop/desk-v1.json", "memory/library-v1.json", "dreaming/history-v1.json"]
            func bytes() throws -> [Data] { try paths.map { try Data(contentsOf: base.appendingPathComponent($0)) } }
            let before = try bytes()
            do {
                try DreamGraphBackup.restore(receipt.id, app: disk, library: MemoryStore(folder: folder))
                throw Failure(check: context + " conflicting reminder overwritten")
            } catch AssistantEdits.Failure.stale {}
            try expect(try bytes() == before, context + " partial write")
            return
        }
        try DreamGraphBackup.restore(receipt.id, app: disk, library: MemoryStore(folder: folder))
        for step in 0...2 {
            if step > 0 { try sync() }
            let rows = MemoryStore(folder: folder).allRecords
            let desk = JarvisStore(dataFolder: desktop).desk
            try expect(rows.contains(keep) && rows.first { $0.id == source.id }?.title == "周五发货"
                && desk.todos.map(\.text) == ["周五发货"] && desk.todos.first?.id == todo.id
                && desk.taskPairs?.map(\.task) == [source.id] && desk.taskPairs?.first?.fromTodo == !generated
                && desk.todos.first?.suppressMemoryMirror != true, context + " original pair and independent edit")
        }
    }

    static func projectIdentifierCollisions(_ root: URL) throws {
        for title in ["m1", "M1", "m2", "甲公司"] {
            let base = root.appendingPathComponent("identifier-" + UUID().uuidString)
            let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
            let folder = base.appendingPathComponent("memory")
            let memory = MemoryStore(folder: folder)
            app.assistantLibrary = memory
            app.bindTaskSync(memory)
            let original = MemoryRecord(title: "原有项目", body: "试点", category: .projects, updated: now)
            try expect(memory.commitConsolidation([original]), "J62 seed short ID")
            let event = DreamEvidence(ref: DreamInputs.reference("notes", title), source: "notes",
                date: now.addingTimeInterval(-5), title: "报价纪要", text: "\(title) 确认报价", mine: true)
            let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                replay: false, rows: [event], history: DreamHistory(), allowed: { true })
            try expect(pass.records["m1"]?.id == original.id, "J62 short ID")
            let edits: [Object] = [
                ["tool": "memory_create", "arguments": ["category": "projects", "title": title, "body": "报价"], "evidence": ["e1"]],
                ["tool": "todo_create", "arguments": ["text": "确认报价"], "evidence": ["e1"]],
            ]
            let response: Object = ["summary": "报价", "edits": edits, "relations": [[title, "确认报价"]]]
            let receipt = try installProjectResponse(response, in: pass)
            let rows = MemoryStore(folder: folder).allRecords
            guard let created = rows.first(where: { $0.title == title }),
                  let task = rows.first(where: { $0.category == .tasks }) else { throw Failure(check: "J62 missing quotation") }
            let expected = title == "m1" ? [] : [created.id]
            try expect(task.links == expected && receipt.linked == expected.count, "J62 title vs short ID \(title)")
        }
        print("PASS J62 exact short-ID collision rejected, noncolliding titles remain linkable")
    }

    static func relationIdentity(_ root: URL) throws {
        for scenario in ["rename", "body", "distinct", "id", "same-id", "knowledge", "reverse", "ordinary",
                         "knowledge-renamed", "compare-body", "compare-rename"] {
            let base = root.appendingPathComponent("relation-" + scenario)
            let folder = base.appendingPathComponent("memory")
            let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
            let memory = MemoryStore(folder: folder)
            app.assistantLibrary = memory
            app.bindTaskSync(memory)
            let a = MemoryRecord(title: scenario == "same-id" ? "m1" : "甲公司", body: "报价", category: .projects, updated: now)
            var b = MemoryRecord(title: ["body", "rename"].contains(scenario) ? "m1" : "乙公司",
                                 body: "预算", category: .projects, updated: now)
            let duplicate = ["knowledge", "reverse", "knowledge-renamed"].contains(scenario)
            var other = MemoryRecord(title: duplicate ? "确认报价" : "旧知识", body: "旧模板", category: .knowledge, updated: now)
            try expect(memory.commitConsolidation([a, b, other]), "J62 seed transaction identity")
            let event = DreamEvidence(ref: DreamInputs.reference("notes", scenario), source: "notes",
                date: now.addingTimeInterval(-1), title: "报价核对", text: "核对公司报价", mine: true)
            let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
                replay: false, rows: [event], history: DreamHistory(), allowed: { true })
            try expect(pass.records["m1"]?.id == a.id, "J62 fixture short ID")
            let token = duplicate || scenario == "ordinary" ? a.title : scenario == "distinct" ? b.title : "m1"
            let relation = scenario == "reverse" ? ["确认报价", token] : [token, "确认报价"]
            let response: Object = ["summary": "报价", "relations": [relation],
                "edits": [["tool": "todo_create", "arguments": ["text": "确认报价"], "evidence": ["e1"]]]]
            let comparing: Object = ["summary": "比较项目", "relations": [], "edits": [
                ["tool": "memory_create", "arguments": ["category": "projects", "title": "岚栖机器人", "body": "报价"], "evidence": ["e1"]],
                ["tool": "todo_create", "arguments": ["text": "比较岚栖机器人与【乙公司】"], "evidence": ["e1"]]
            ]]
            let receipt = try installProjectResponse(scenario.hasPrefix("compare-") ? comparing : response, in: pass) {
                if scenario == "knowledge-renamed" {
                    other.title = "旧名称已弃用"
                    try expect(memory.save(other), "J62 release pending title")
                }
                if ["body", "rename", "distinct", "compare-body", "compare-rename"].contains(scenario) {
                    if scenario.hasSuffix("body") { b.body += "有变更" } else { b.title += "新名称" }
                    try expect(memory.save(b), "J62 concurrent edit")
                }
            }
            let rows = MemoryStore(folder: folder).allRecords
            let task = rows.first { $0.category == .tasks }
            let expected = ["id", "same-id", "ordinary", "knowledge-renamed"].contains(scenario) ? [a.id] : []
            try expect(task?.links == expected && receipt.linked == expected.count
                && rows.filter { $0.category != .tasks }.allSatisfy { $0.links.isEmpty },
                "J62 ambiguous endpoint must not create an edge in either direction: \(scenario)")
        }
        print("PASS J62 preserve endpoint identity across concurrent edits and pending reminder name collisions")
    }

    static func projectEvidence(_ root: URL) throws {
        let base = root.appendingPathComponent("project-evidence")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let folder = base.appendingPathComponent("memory")
        let memory = MemoryStore(folder: folder)
        app.assistantLibrary = memory
        app.bindTaskSync(memory)
        let minutes = DreamEvidence(ref: DreamInputs.reference("materials", "minutes"), source: "materials",
            date: now.addingTimeInterval(-10), title: "B+ 公司纪要", text: "岚栖机器人复核样机，岩序装备确认回款，另有理想项目。", mine: nil)
        let other = DreamEvidence(ref: DreamInputs.reference("materials", "battery"), source: "materials",
            date: now.addingTimeInterval(-5), title: "电池测试", text: "确认电池的理想工作温度。", mine: nil)
        let input = [minutes, other]
        let pass = DreamPass(app, memory, stage: .increment, start: now.addingTimeInterval(-60), end: now,
            replay: false, rows: input, history: DreamHistory(), materialScope: Set(input.map(\.ref)), allowed: { true })
        func project(_ title: String) -> Object {
            ["tool": "memory_create", "arguments": ["category": "projects", "title": title, "body": "初筛"],
             "evidence": ["e1"]]
        }
        func task(_ text: String, _ key: String = "e1") -> Object {
            ["tool": "todo_create", "arguments": ["text": text], "evidence": [key]]
        }
        let edits = [
            project("岚栖机器人"), project("岩序装备"), project("理想"), project("小鹏"), project("理想汽车"),
            project("P"), project("甲"),
            task("复核岚栖机器人样机"), task("跟进岩序装备回款"), task("确认电池的理想工作温度", "e2"),
            task("复核电池的理想工作温度"), task("确认电池工作温度", "e2"), task("联系岚栖"),
            task("复核岩序装备参数", "e2"), task("比较岚栖机器人与岩序装备"), task("【理想】复核报价"),
            task("比较岚栖机器人与理想"), task("对比小鹏和岚栖机器人"), task("比较岚栖机器人与【理想】"),
            task("核对理想汽车合同"), task("比较理想汽车与理想"),
            task("比较【P】与岚栖机器人"), task("比较【甲】与岚栖机器人"),
        ]
        let response: Object = ["summary": "B+ 纪要", "edits": edits, "relations": []]
        let receipt = try installProjectResponse(response, in: pass)
        let rows = MemoryStore(folder: folder).allRecords
        let projects = Dictionary(uniqueKeysWithValues: rows.filter { $0.category == .projects }.map { ($0.title, $0.id) })
        let expected = ["复核岚栖机器人样机": "岚栖机器人", "跟进岩序装备回款": "岩序装备",
                        "【理想】复核报价": "理想", "核对理想汽车合同": "理想汽车"]
        let tasks = rows.filter { $0.category == .tasks }
        try expect(tasks.count == 16 && receipt.linked == expected.count, "J62 one project per minutes follow-up")
        for row in tasks {
            let links = expected[row.title].flatMap { projects[$0] }.map { [$0] } ?? []
            try expect(row.links == links, "J62 source-specific persisted links for \(row.title)")
        }
        print("PASS J62 same minutes, different sources in one batch, ordinary words, short and ambiguous names")
    }

    // MARK: - Gate A: Exposure Verification & Epistemic Integrity

    static func gateAExposureAndEpistemic(_ root: URL) throws {
        let base = root.appendingPathComponent("gate-a")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: base.appendingPathComponent("memory"))

        // Build a 260-line document where line 205 holds a secret metric well past the first window.
        var lines: [String] = []
        for i in 1...260 {
            if i == 205 {
                lines.append("Line 205: Q4 gross margin dropped to -14.3% after warranty write-downs.")
            } else {
                lines.append("Line \(i): standard quarterly operational commentary for factory deployment tracking.")
            }
        }
        let docText = lines.joined(separator: "\n")
        let ref1 = DreamInputs.reference("materials", "gate-a-doc-1")
        let ref2 = DreamInputs.reference("notes", "gate-a-doc-2")
        let ev1 = DreamEvidence(
            ref: ref1, source: "materials", date: now.addingTimeInterval(-600),
            title: "星原科技 Q4 财务核查.md", text: docText, mine: true
        )
        let ev2 = DreamEvidence(
            ref: ref2, source: "notes", date: now.addingTimeInterval(-300),
            title: "会议纪要", text: "Baseline discussion about deployment schedule.", mine: true
        )

        let index = try DreamDeltaIndex.build(
            rows: [ev1, ev2],
            deltas: [
                .init(ref: ev1.ref, source: ev1.source, occurred: ev1.date, discovered: now,
                      changeKind: .new, isLate: false, signature: DreamStamp.signature(ev1), revision: nil),
                .init(ref: ev2.ref, source: ev2.source, occurred: ev2.date, discovered: now,
                      changeKind: .new, isLate: false, signature: DreamStamp.signature(ev2), revision: nil),
            ],
            end: now,
            coverage: []
        )
        defer { index.cleanUp() }

        // 1. Partial evidence_get exposes ONLY [covered_start, covered_end] (first ~1500 chars, lines 1..~20)
        let page1 = try DreamDeltaReader.query(
            file: index.file,
            method: "evidence_get",
            args: ["id": "e1", "text_offset": 0, "max_chars": 1500]
        )
        guard let item1 = (page1["items"] as? [Object])?.first,
              let coveredStart = item1["covered_start"] as? Int,
              let coveredEnd = item1["covered_end"] as? Int,
              let startLine1 = item1["start_line"] as? Int,
              let endLine1 = item1["end_line"] as? Int
        else {
            throw Failure(check: "Gate A: evidence_get must return covered_start/covered_end/start_line/end_line")
        }
        try expect(coveredStart == 0 && coveredEnd > 0 && coveredEnd < docText.count, "Gate A: partial exposure bounds")
        try expect(startLine1 == 1 && endLine1 <= 30, "Gate A: first page stops within lines 1..30 (got \(endLine1))")
        try expect(item1["next_text_offset"] != nil, "Gate A: partial read returns next_text_offset")

        // 2. Inline citation span parsing
        let parsed = DreamV4Guards.parseCitationSpans("毛利下滑 [\(ref1):L200-L210]，基线说明 [\(ref1):L1-L5]")
        try expect(parsed.count == 2, "Gate A: parseCitationSpans finds both inline refs")
        try expect(parsed[0].ref == ref1 && parsed[0].spans?.first?.0 == 200 && parsed[0].spans?.first?.1 == 210,
                   "Gate A: parsed unread span L200-L210")

        // 3. Citing unread line spans [ref:L200-L210] is REJECTED with exact start_line and offset
        var exposed: [String: [[Int]]] = [ref1: [[coveredStart, coveredEnd]]]
        let docTexts: [String: String] = [ref1: docText, ref2: ev2.text]
        guard let rejected = DreamV4Guards.verifyExposedCitations(
            body: "Q4 毛利率骤降至 -14.3% [\(ref1):L200-L210]",
            evidenceQuotes: nil,
            exposedRanges: exposed,
            docTexts: docTexts
        ) else {
            throw Failure(check: "Gate A: citing unread span [ref:L200-L210] must be rejected")
        }
        let starts = DreamV4Index.lineOffsets(in: docText)
        let expectedLine200Offset = starts[199]
        try expect(rejected.ref == ref1, "Gate A: rejection names unexposed ref")
        try expect(rejected.missingLine == 200, "Gate A: rejection returns exact missing start_line=200 (got \(rejected.missingLine))")
        try expect(rejected.missingOffset == expectedLine200Offset,
                   "Gate A: rejection returns exact missing offset \(expectedLine200Offset) (got \(rejected.missingOffset))")

        // Citing an ALREADY exposed span [ref:L1-L5] is ACCEPTED
        try expect(
            DreamV4Guards.verifyExposedCitations(
                body: "季度运营综述 [\(ref1):L1-L5]",
                evidenceQuotes: nil,
                exposedRanges: exposed,
                docTexts: docTexts
            ) == nil,
            "Gate A: citing exposed span L1-L5 is accepted"
        )

        // Reading lines 200..210 via start_line expands exposure and unblocks the citation
        let page2 = try DreamDeltaReader.query(
            file: index.file,
            method: "evidence_get",
            args: ["id": "e1", "start_line": 200, "max_chars": 1500]
        )
        guard let item2 = (page2["items"] as? [Object])?.first,
              let coveredStart2 = item2["covered_start"] as? Int,
              let coveredEnd2 = item2["covered_end"] as? Int,
              let startLine2 = item2["start_line"] as? Int,
              let endLine2 = item2["end_line"] as? Int
        else {
            throw Failure(check: "Gate A: start_line evidence_get must return coverage bounds")
        }
        try expect(startLine2 <= 200 && endLine2 >= 210, "Gate A: start_line=200 covers L200-L210")
        exposed[ref1] = DreamHistory.mergeIntervals([[coveredStart, coveredEnd], [coveredStart2, coveredEnd2]])
        try expect(
            DreamV4Guards.verifyExposedCitations(
                body: "Q4 毛利率骤降至 -14.3% [\(ref1):L200-L210]",
                evidenceQuotes: nil,
                exposedRanges: exposed,
                docTexts: docTexts
            ) == nil,
            "Gate A: citation accepted once L200-L210 is exposed"
        )

        // 4. DreamInspector deltaMode enforcement after observing ONLY partial e1 (lines 1..endLine1)
        let corpusWithBody = [
            DreamRow(id: "e1", collection: "event", label: ev1.title, body: ev1.text, ref: ev1.ref),
            DreamRow(id: "e2", collection: "event", label: ev2.title, body: ev2.text, ref: ev2.ref),
        ]
        var inspector = DreamInspector(stage: .daily, corpus: corpusWithBody, deltaMode: true, deltaRefs: [ev1.ref, ev2.ref])
        inspector.observe("evidence_get", args: ["id": "e1", "text_offset": 0, "max_chars": 1500], result: page1)
        inspector.observe("evidence_get", args: ["id": "e2"], result: [
            "items": [[
                "id": "e2", "ref": ev2.ref, "text": ev2.text,
                "covered_start": 0, "covered_end": ev2.text.count,
                "start_line": 1, "end_line": 1,
            ]]
        ])

        // 4a. Partial e1 observed -> citing unread [e1:L200-L210] MUST be rejected with exact start_line=200 & offset
        let unreadSpanArgs: Object = [
            "summary": "check partial span",
            "edits": [[
                "tool": "memory_create",
                "arguments": [
                    "category": "knowledge",
                    "title": "未读区间引用",
                    "body": "毛利率下滑至 -14.3% [e1:L200-L210]",
                    "epistemicKind": "fact",
                ],
                "evidence": ["e1"],
            ]],
        ]
        var rejectedPartialMsg = ""
        do {
            try inspector.validate(unreadSpanArgs, corpus: corpusWithBody)
            throw Failure(check: "Gate A: DreamInspector must reject [e1:L200-L210] when only lines 1..\(endLine1) were observed")
        } catch let rej as DreamInspector.Rejection {
            rejectedPartialMsg = rej.message
        }
        try expect(rejectedPartialMsg.contains("200") && rejectedPartialMsg.contains(String(expectedLine200Offset)),
                   "Gate A: DreamInspector partial rejection includes exact line=200 and offset=\(expectedLine200Offset) (got: \(rejectedPartialMsg))")

        // 4b. DeltaMode (corpus without event body, as in SQLite delta runs): evidenceQuotes citing L999-L1005 MUST be rejected
        var deltaInspector = DreamInspector(stage: .daily, corpus: [], deltaMode: true, deltaRefs: [ev1.ref])
        deltaInspector.observe("evidence_get", args: ["id": "e1", "text_offset": 0, "max_chars": 1500], result: page1)
        let unreadQuoteArgs: Object = [
            "summary": "check quote span in deltaMode",
            "edits": [[
                "tool": "memory_create",
                "arguments": [
                    "category": "knowledge",
                    "title": "越界引用测试",
                    "body": "引用越界原文",
                    "epistemicKind": "fact",
                    "evidenceQuotes": [[
                        "source": "materials",
                        "title": "星原科技 Q4 财务核查.md",
                        "location": "L999-L1005",
                        "quote": "不存在的尾部内容",
                        "ref": ev1.ref,
                    ]],
                ],
                "evidence": ["e1"],
            ]],
        ]
        var rejectedQuoteDelta = false
        do {
            try deltaInspector.validate(unreadQuoteArgs, corpus: [])
        } catch is DreamInspector.Rejection {
            rejectedQuoteDelta = true
        }
        try expect(rejectedQuoteDelta, "Gate A: deltaMode DreamInspector rejects evidenceQuotes citing unread L999-L1005")

        // 4c. epistemicKind == "fact" with evidence: [] MUST be rejected
        let emptyEvidenceFactArgs: Object = [
            "summary": "check empty evidence fact",
            "edits": [[
                "tool": "memory_create",
                "arguments": [
                    "category": "knowledge",
                    "title": "无证据事实",
                    "body": "声称某项指标增长 50%",
                    "epistemicKind": "fact",
                ],
                "evidence": [String](),
            ]],
        ]
        var rejectedEmptyFact = false
        do {
            try inspector.validate(emptyEvidenceFactArgs, corpus: corpusWithBody)
        } catch is DreamInspector.Rejection {
            rejectedEmptyFact = true
        }
        try expect(rejectedEmptyFact, "Gate A: epistemicKind=fact with empty evidence must be rejected")

        // 4d. epistemicKind == "inference" with derivedFrom is ACCEPTED by DreamInspector
        let inferenceInspectArgs: Object = [
            "summary": "check inference accepted",
            "edits": [[
                "tool": "memory_create",
                "arguments": [
                    "category": "knowledge",
                    "title": "排期风险推断",
                    "body": "结合基线排期讨论，推测下一季度交付需重点核对样机进度。",
                    "epistemicKind": "inference",
                    "derivedFrom": ["fact-base-1"],
                ],
                "evidence": ["e2"],
            ]],
        ]
        try inspector.validate(inferenceInspectArgs, corpus: corpusWithBody)

        // 5. Epistemic enum parsing & persistence (inference never masquerades as fact)
        for (raw, expected) in [
            ("fact", MemoryEpistemicKind.fact), ("事实", .fact),
            ("inference", .inference), ("推断", .inference),
            ("preference", .preference), ("偏好", .preference),
            ("opinion", .opinion), ("观点", .opinion),
        ] {
            try expect(MemoryEpistemicKind.parse(raw) == expected, "Gate A: epistemic parse \(raw)")
        }

        _ = try AssistantEdits.apply(
            name: "memory_create",
            args: [
                "category": "knowledge",
                "title": "Q4 退货率上升",
                "body": "财务文件显示 Q4 质保退货增加。",
                "epistemicKind": "fact",
                "evidenceQuotes": [[
                    "source": "materials",
                    "title": "星原科技 Q4 财务核查.md",
                    "location": "L205",
                    "quote": "Q4 gross margin dropped to -14.3% after warranty write-downs.",
                    "ref": ref1,
                ]],
            ],
            app: app,
            memories: memory,
            dreaming: true
        )
        guard let baseFact = memory.records.first else {
            throw Failure(check: "Gate A: missing created base fact")
        }
        try expect(baseFact.epistemicKind == .fact && baseFact.resolvedEpistemicKind == .fact, "Gate A: base fact persisted")

        _ = try AssistantEdits.apply(
            name: "memory_create",
            args: [
                "category": "knowledge",
                "title": "产线良率承压推断",
                "body": "结合退货率上升与毛利率骤降，推断近期交付批次存在良率波动风险。",
                "epistemicKind": "inference",
                "derivedFrom": [baseFact.id.uuidString],
            ],
            app: app,
            memories: memory,
            dreaming: true
        )
        guard let inferenceCard = memory.records.first(where: { $0.title == "产线良率承压推断" }) else {
            throw Failure(check: "Gate A: inference card must be persisted")
        }
        try expect(inferenceCard.epistemicKind == .inference && inferenceCard.resolvedEpistemicKind == .inference,
                   "Gate A: inference never masquerades as fact")
        try expect(inferenceCard.resolvedEpistemicKind != .fact, "Gate A: inference distinct from fact")
        try expect(inferenceCard.derivedFrom == [baseFact.id.uuidString], "Gate A: derivedFrom preserved")
        print("PASS Gate A: exposure verification, partial delta rejection, exact line/offset & epistemic integrity")
    }

    // MARK: - Gate B: PDF Schema, Char Budgets, Fine-Grained Sub-Sector & Multi-Wave Coverage

    static func gateBSchemaBudgetsAndMultiWave(_ root: URL) throws {
        // 1. Broad umbrella & composite umbrella sectors rejected; fine-grained sub-sectors accepted
        let broadSectors = ["AI", "科技", "先进制造", "企业服务与AI", "医疗", "消费", "AI + 医疗", "人工智能行业"]
        for broad in broadSectors {
            try expect(DreamV4Guards.isBroadUmbrellaSector(broad), "Gate B: broad umbrella rejected: \(broad)")
            try expect((try? DreamV4Guards.validateSubSector(broad)) == nil,
                       "Gate B: validateSubSector rejects \(broad)")
            let createArgs: Object = ["category": "projects", "title": "测试项目", "sector": broad]
            try expect((try? AssistantEdits.validateCreation(name: "memory_create", args: createArgs)) == nil,
                       "Gate B: AssistantEdits rejects broad sector \(broad)")
        }

        let fineSectors = ["工业机器人", "企业 AI 应用", "固态电池隔膜", "手术机器人"]
        for fine in fineSectors {
            try expect(!DreamV4Guards.isBroadUmbrellaSector(fine), "Gate B: sub-sector accepted: \(fine)")
            try expect((try? DreamV4Guards.validateSubSector(fine)) == fine,
                       "Gate B: validateSubSector accepts \(fine)")
        }

        // 2. All 9 InvestmentStage values round-trip via parse and JSON Codable
        try expect(InvestmentStage.allCases.count == 9, "Gate B: exactly 9 investment stages")
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for stage in InvestmentStage.allCases {
            try expect(InvestmentStage.parse(stage.rawValue) == stage, "Gate B: parse rawValue \(stage.rawValue)")
            try expect(InvestmentStage.parse(stage.label(false)) == stage, "Gate B: parse zh label \(stage.label(false))")
            try expect(InvestmentStage.parse(stage.label(true)) == stage, "Gate B: parse en label \(stage.label(true))")
            let roundTrip = try decoder.decode(InvestmentStage.self, from: encoder.encode(stage))
            try expect(roundTrip == stage, "Gate B: Codable round-trip \(stage.rawValue)")
        }

        // 3. Char budget limits
        try expect(DreamV4Guards.maxDailyDigestChars == 300, "Gate B: dailyDigest <= 300")
        try expect(DreamV4Guards.maxWeeklyDigestChars == 300, "Gate B: weeklyDigest <= 300")
        try expect(DreamV4Guards.maxSectorOverviewChars == 200, "Gate B: sectorOverview <= 200")
        try expect(DreamV4Guards.maxProjectSummaryChars == 200, "Gate B: projectProfile.summary <= 200")
        try expect(DreamV4Guards.maxProductTechChars == 100, "Gate B: productTech <= 100")

        let longText = String(repeating: "测", count: 450)
        for limit in [
            DreamV4Guards.maxDailyDigestChars,
            DreamV4Guards.maxWeeklyDigestChars,
            DreamV4Guards.maxSectorOverviewChars,
            DreamV4Guards.maxProjectSummaryChars,
            DreamV4Guards.maxProductTechChars,
        ] {
            let clamped = DreamV4Guards.clamp(longText, maxChars: limit)
            try expect(!clamped.isEmpty && clamped.count <= limit, "Gate B: clamp enforces <= \(limit)")
        }
        try expect(DreamV4Guards.clamp("简短描述", maxChars: 100) == "简短描述", "Gate B: short text unchanged")

        // 4. DreamCompletion.validate checks dailyDigest, sectorOverviews, and weeklyDigest
        let sampleCorpus = [
            DreamRow(id: "e1", collection: "event", label: "BP", body: "工业机器人行业交付情况", ref: "materials#1234567890abcdef12345678")
        ]
        // dailyDigest > 300 chars rejected
        let overDaily: Object = [
            "summary": "ok",
            "edits": [Object](),
            "dailyDigest": ["summary": String(repeating: "日", count: 301)],
        ]
        try expect((try? DreamCompletion.validate(overDaily, kind: .organize, corpus: sampleCorpus)) == nil,
                   "Gate B: DreamCompletion.validate rejects dailyDigest > 300 chars")
        // dailyDigest <= 300 chars accepted
        let validDaily: Object = [
            "summary": "ok",
            "edits": [Object](),
            "dailyDigest": [
                "summary": String(repeating: "日", count: 200),
                "highlightedProjects": ["星原科技"],
                "keyEvents": [[
                    "title": "首批样机已交付",
                    "detail": "汽车工厂首条产线完成安装。",
                    "projectTitle": "星原科技",
                    "epistemicKind": "fact",
                    "evidence": ["e1"],
                ]],
            ],
        ]
        try DreamCompletion.validate(validDaily, kind: .organize, corpus: sampleCorpus)

        // sectorOverviews broad umbrella rejected; fine sub-sector accepted
        let broadSectorPayload: Object = [
            "summary": "ok",
            "edits": [Object](),
            "sectorOverviews": [[
                "sector": "AI",
                "overview": "宽泛大类综述不应被接受。",
                "evidence": ["e1"],
            ]],
        ]
        try expect((try? DreamCompletion.validate(broadSectorPayload, kind: .organize, corpus: sampleCorpus)) == nil,
                   "Gate B: DreamCompletion.validate rejects broad umbrella in sectorOverviews")

        let overSectorPayload: Object = [
            "summary": "ok",
            "edits": [Object](),
            "sectorOverviews": [[
                "sector": "工业机器人",
                "overview": String(repeating: "机", count: 201),
                "evidence": ["e1"],
            ]],
        ]
        try expect((try? DreamCompletion.validate(overSectorPayload, kind: .organize, corpus: sampleCorpus)) == nil,
                   "Gate B: DreamCompletion.validate rejects sectorOverview > 200 chars")

        let validSectorAndWeekly: Object = [
            "summary": "ok",
            "edits": [Object](),
            "sectorOverviews": [[
                "sector": "工业机器人",
                "overview": "精密装配与柔性分拣的核心差异在于现场调试人天和验收周期。",
                "evidence": ["e1"],
            ]],
            "weeklyDigest": [
                "weekStart": "2026-12-21",
                "weekEnd": "2026-12-27",
                "summary": "本周推进了工业机器人三家项目访谈与样本对比。",
                "followUps": ["核对星原科技调试人天"],
                "newMemoryCount": 12,
            ],
        ]
        try DreamCompletion.validate(validSectorAndWeekly, kind: .organize, corpus: sampleCorpus)

        let overWeekly: Object = [
            "summary": "ok",
            "edits": [Object](),
            "weeklyDigest": [
                "weekStart": "2026-12-21",
                "weekEnd": "2026-12-27",
                "summary": String(repeating: "周", count: 301),
            ],
        ]
        try expect((try? DreamCompletion.validate(overWeekly, kind: .organize, corpus: sampleCorpus)) == nil,
                   "Gate B: DreamCompletion.validate rejects weeklyDigest > 300 chars")

        // 5. Multi-wave coverage merges intervals cleanly and advances strictly forward
        let merged = DreamHistory.mergeIntervals([[0, 500], [400, 900], [1200, 1500], [900, 1200]])
        try expect(merged == [[0, 1500]], "Gate B: mergeIntervals coalesces overlapping and touching spans")

        var history = DreamHistory()
        let ref = DreamInputs.reference("materials", "multi-wave-bp")
        let totalLength = 10_000

        let wave0Offset = DreamHistory.firstUncoveredOffset(spans: history.coveredIntervals(for: ref), totalLength: totalLength)
        try expect(wave0Offset == 0, "Gate B: wave 0 starts at offset 0")

        history.recordCoverage(ref: ref, spans: [[0, 4000]])
        let wave1Offset = DreamHistory.firstUncoveredOffset(spans: history.coveredIntervals(for: ref), totalLength: totalLength)
        try expect(wave1Offset == 4000, "Gate B: wave 1 advances to 4000")

        history.recordCoverage(ref: ref, spans: [[4000, 8000]])
        let wave2Offset = DreamHistory.firstUncoveredOffset(spans: history.coveredIntervals(for: ref), totalLength: totalLength)
        try expect(history.coveredIntervals(for: ref) == [[0, 8000]], "Gate B: wave 2 merges contiguous span")
        try expect(wave2Offset == 8000, "Gate B: wave 2 advances strictly forward to 8000")

        history.recordCoverage(ref: ref, spans: [[8000, 10_000]])
        let wave3Offset = DreamHistory.firstUncoveredOffset(spans: history.coveredIntervals(for: ref), totalLength: totalLength)
        try expect(history.coveredIntervals(for: ref) == [[0, 10_000]], "Gate B: wave 3 reaches full coverage")
        try expect(wave3Offset == nil, "Gate B: no uncovered offset remains after full coverage")

        let home = root.appendingPathComponent("gate-b/desktop")
        try history.save(home)
        let reloaded = try DreamHistory.read(home)
        try expect(reloaded.coveredIntervals(for: ref) == [[0, 10_000]], "Gate B: coveredSpans persists across reload")
        print("PASS Gate B: sub-sector guards, 9 stages, DreamCompletion digests, char budgets & multi-wave coverage")
    }

    // MARK: - Gate C: User Sovereignty L1, Pending Queue & Custom Category Matching

    static func gateCUserSovereigntyPendingAndMatching(_ root: URL) throws {
        let base = root.appendingPathComponent("gate-c")
        let app = JarvisStore(dataFolder: base.appendingPathComponent("desktop"))
        let folder = base.appendingPathComponent("memory")
        let memory = MemoryStore(folder: folder)

        // Seed project via Dreaming
        _ = try AssistantEdits.apply(
            name: "memory_create",
            args: [
                "category": "projects",
                "title": "星原科技",
                "body": "汽车零部件柔性分拣设备初版摘要",
                "projectCategoryID": ProjectCategory.investmentID,
                "sector": "工业机器人",
                "investmentStage": InvestmentStage.projectResearch.rawValue,
                "projectProfile": [
                    "summary": "柔性分拣设备初版综述",
                    "productTech": "六轴视觉分拣控制器",
                ],
            ],
            app: app,
            memories: memory,
            dreaming: true
        )
        guard var project = memory.records.first else {
            throw Failure(check: "Gate C: missing seeded project")
        }
        try expect(!memory.isPendingDream(project.id), "Gate C: dreaming create does not enqueue user pending change")

        // User creates custom categories and manually edits category, sector, stage, body, and projectProfile
        guard let toolsCat = memory.createProjectCategory(name: "投研工具", keywords: ["投研", "模板"]),
              let interviewCat = memory.createProjectCategory(name: "访谈体系", keywords: ["访谈", "提纲"])
        else {
            throw Failure(check: "Gate C: failed to create custom project categories")
        }

        let userBody = "用户手动修订：重点核实汽车工厂现场调试人天与验收周期。"
        project.selectProjectCategory(toolsCat.id, manual: true)
        project.selectSector("柔性分拣机器人", manual: true)
        project.investmentStage = .icMeeting
        project.body = userBody
        project.projectProfile = ProjectMemoryProfile(
            summary: "用户手写项目综述",
            background: "用户手写背景",
            productTech: "用户手写产品技术",
            marketCompetition: nil,
            keyQuestions: nil
        )
        try expect(memory.save(project), "Gate C: save manual user edits")

        guard let saved = memory.records.first(where: { $0.id == project.id }) else {
            throw Failure(check: "Gate C: missing saved project")
        }
        try expect(saved.isProjectCategoryLocked, "Gate C: manual category lock set")
        try expect(saved.sectorManual == true, "Gate C: manual sector lock set")
        try expect(saved.changeLog?.contains(where: { $0.actor == .user }) == true, "Gate C: user changeLog recorded")
        try expect(memory.isPendingDream(saved.id), "Gate C: manual edit enqueues PendingMemoryChange")
        try expect(!memory.pendingChanges.isEmpty, "Gate C: pendingChanges non-empty")

        // Subsequent Dreaming update attempting destructive overwrite of ALL user-locked fields
        _ = try AssistantEdits.apply(
            name: "memory_update",
            args: [
                "id": saved.id.uuidString,
                "expectedRevision": AssistantEdits.revision(saved),
                "projectCategoryID": ProjectCategory.investmentID,
                "sector": "仓储机器人",
                "body": "AI 试图覆盖用户手写正文",
                "investmentStage": InvestmentStage.dueDiligence.rawValue,
                "projectProfile": [
                    "summary": "AI 试图覆盖用户综述",
                    "productTech": "AI 试图覆盖技术描述",
                ],
            ],
            app: app,
            memories: memory,
            dreaming: true
        )
        guard let afterDream = memory.records.first(where: { $0.id == saved.id }) else {
            throw Failure(check: "Gate C: project missing after dreaming update")
        }
        try expect(afterDream.resolvedProjectCategoryID == toolsCat.id, "Gate C: user-locked category preserved")
        try expect(afterDream.resolvedSector == "柔性分拣机器人", "Gate C: user-locked sector preserved")
        try expect(afterDream.investmentStage == .icMeeting, "Gate C: user-locked investmentStage preserved")
        try expect(afterDream.body == userBody, "Gate C: user-locked body blocks destructive overwrite")
        try expect(afterDream.projectProfile?.summary == "用户手写项目综述"
                   && afterDream.projectProfile?.productTech == "用户手写产品技术",
                   "Gate C: user-locked projectProfile preserved")

        // Non-destructive appendBody MUST succeed even when "body" is user-locked
        let appendedEvidence = "补充新访谈证据：首批产线已完成客户验收。"
        _ = try AssistantEdits.apply(
            name: "memory_update",
            args: [
                "id": afterDream.id.uuidString,
                "expectedRevision": AssistantEdits.revision(afterDream),
                "appendBody": appendedEvidence,
            ],
            app: app,
            memories: memory,
            dreaming: true
        )
        guard let afterAppend = memory.records.first(where: { $0.id == saved.id }) else {
            throw Failure(check: "Gate C: project missing after appendBody")
        }
        try expect(afterAppend.body.contains(userBody) && afterAppend.body.contains(appendedEvidence),
                   "Gate C: appendBody non-destructively appends onto user-locked body")

        // Verify ProjectKeyQuestion.linkedTodoID survives Dreaming refresh of projectProfile.keyQuestions
        let linkedTodoID = UUID()
        let qID = "q-margin-check"
        var unlockedProject = MemoryRecord(
            title: "云帆智能",
            body: "精密装配机器人",
            category: .projects
        )
        unlockedProject.selectProjectCategory(ProjectCategory.investmentID, manual: false)
        unlockedProject.selectSector("工业机器人", manual: false)
        unlockedProject.projectProfile = ProjectMemoryProfile(
            summary: "精密装配工作站",
            background: nil,
            productTech: nil,
            marketCompetition: nil,
            keyQuestions: [
                ProjectKeyQuestion(
                    id: qID,
                    question: "核实两家试点续费合同回款节点",
                    suggestedAction: "向创始人确认签约时间",
                    source: "feishu",
                    linkedTodoID: linkedTodoID
                )
            ]
        )
        // Persist via dreaming path so projectProfile is NOT locked, allowing Dreaming to refresh keyQuestions
        memory.editingThroughAssistant = true
        let seededUnlocked = memory.saveCompleteRecord(unlockedProject)
        memory.editingThroughAssistant = false
        try expect(seededUnlocked, "Gate C: seed unlocked project with linkedTodoID")

        guard let liveUnlocked = memory.records.first(where: { $0.id == unlockedProject.id }) else {
            throw Failure(check: "Gate C: missing unlocked project")
        }
        _ = try AssistantEdits.apply(
            name: "memory_update",
            args: [
                "id": liveUnlocked.id.uuidString,
                "expectedRevision": AssistantEdits.revision(liveUnlocked),
                "projectProfile": [
                    "summary": "精密装配工作站（已有 6 家试点）",
                    "keyQuestions": [[
                        "id": qID,
                        "question": "核实两家试点续费合同回款节点",
                        "suggestedAction": "本周电话复核",
                    ]],
                ],
            ],
            app: app,
            memories: memory,
            dreaming: true
        )
        guard let refreshed = memory.records.first(where: { $0.id == unlockedProject.id }) else {
            throw Failure(check: "Gate C: missing refreshed unlocked project")
        }
        try expect(refreshed.projectProfile?.keyQuestions?.first(where: { $0.id == qID })?.linkedTodoID == linkedTodoID,
                   "Gate C: ProjectKeyQuestion.linkedTodoID survives Dreaming projectProfile update")

        memory.clearPendingChanges(processedRecordIDs: [saved.id])
        try expect(!memory.isPendingDream(saved.id), "Gate C: processed pending change cleared")

        // Custom project category keyword matching (unambiguous vs conflict vs manual lock)
        let matchOne = MemoryRecord(title: "投研笔记模板", body: "标准化访客记录", category: .projects)
        let conflictTwo = MemoryRecord(title: "投研访谈模板", body: "包含投研模板与访谈提纲", category: .projects)
        let matchNone = MemoryRecord(title: "办公采购清单", body: "行政采购", category: .projects)
        var manualUnclassified = MemoryRecord(title: "投研手册模板", body: "保持未分类", category: .projects)
        manualUnclassified.selectProjectCategory(ProjectCategory.unclassifiedID, manual: true)

        try expect(memory.matchCustomProjectCategory(for: matchOne) == toolsCat.id,
                   "Gate C: unambiguous 1-category keyword match assigns category")
        try expect(memory.matchCustomProjectCategory(for: conflictTwo) == nil,
                   "Gate C: 2-category conflict returns nil (leaves unclassified)")
        try expect(memory.matchCustomProjectCategory(for: matchNone) == nil,
                   "Gate C: zero match returns nil")
        try expect(memory.matchCustomProjectCategory(for: manualUnclassified) == nil,
                   "Gate C: manual unclassified lock blocks auto-reclassification")
        _ = interviewCat

        // Fair budget allocation
        let alloc = DreamV4Index.fairBudgetAllocate(lengths: [120, 180, 5000, 5000], totalCap: 1100)
        try expect(alloc.count == 4, "Gate C: allocation count matches input")
        try expect(alloc[0] == 120 && alloc[1] == 180, "Gate C: small docs keep full length")
        try expect(alloc[2] == 400 && alloc[3] == 400, "Gate C: large docs share remaining budget fairly")
        try expect(alloc.reduce(0, +) <= 1100, "Gate C: total allocation respects totalCap")

        // CRLF-safe windowing never splits \r\n and keeps exact line numbers
        let crlfLines = (1...80).map { "Row \($0): payload-value-\($0)" }
        let crlfText = crlfLines.joined(separator: "\r\n") + "\r\n"
        let starts = DreamV4Index.lineOffsets(in: crlfText)
        var reconstructed = ""
        var cursor: Int? = 0
        var prevEndLine = 0
        var steps = 0
        while let offset = cursor {
            steps += 1
            try expect(steps <= 100, "Gate C: CRLF windowing terminates cleanly")
            let slice = DreamV4Index.readWindow(text: crlfText, offset: offset, maxChars: 137, includeTableHints: false)
            try expect(!slice.text.hasPrefix("\n"), "Gate C: CRLF slice never starts with lone LF")
            try expect(!slice.text.hasSuffix("\r"), "Gate C: CRLF slice never ends with lone CR")
            let expectedStartLine = DreamV4Index.lineNumber(forOffset: slice.startOffset, lineStarts: starts)
            try expect(slice.startLine == expectedStartLine, "Gate C: CRLF startLine matches offset")
            if prevEndLine > 0 {
                try expect(slice.startLine >= prevEndLine, "Gate C: line numbers advance monotonically without drift")
            }
            reconstructed += slice.text
            prevEndLine = slice.endLine
            cursor = slice.nextOffset
        }
        try expect(reconstructed == crlfText, "Gate C: CRLF slices reconstruct exact source text")
        print("PASS Gate C: user sovereignty L1 (stage/profile/appendBody/linkedTodoID), pending queue, category match, fair budget & CRLF")
    }

    // MARK: - Gate D: Cross-Domain Generalization & Legacy JSON Backward Compatibility

    static func gateDBackwardCompatLinksAndAnalytics(_ root: URL) throws {
        // 1. Decode legacy v1 MemoryRecord & DreamHistory JSON missing ALL new optional fields (including omitted "feedback")
        let legacyRecordJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "title": "旧版项目卡片",
          "body": "仅包含 v1 字段的历史记录",
          "category": "projects",
          "updated": 750000000,
          "source": "feishu",
          "isPrivate": false,
          "state": 1,
          "fields": {},
          "links": [],
          "pinned": false
        }
        """
        let legacyRecord = try JSONDecoder().decode(MemoryRecord.self, from: Data(legacyRecordJSON.utf8))
        try expect(legacyRecord.title == "旧版项目卡片", "Gate D: legacy record decoded")
        try expect(legacyRecord.effectiveCreatedAt == legacyRecord.updated, "Gate D: effectiveCreatedAt falls back to updated")
        try expect(legacyRecord.resolvedProjectCategoryID == ProjectCategory.unclassifiedID,
                   "Gate D: legacy project defaults to unclassified category")
        try expect(legacyRecord.resolvedSector == nil && legacyRecord.investmentStage == nil
                   && legacyRecord.changeLog == nil && legacyRecord.evidenceQuotes == nil,
                   "Gate D: new optional fields default to nil")

        // Keep legacyHistoryJSON WITHOUT "feedback" to verify resilient DreamHistory.init(from:)
        let legacyHistoryJSON = """
        {
          "entries": [],
          "messages": [],
          "seen": {},
          "scanCounts": {},
          "scanMissing": [],
          "dailyRevisions": {}
        }
        """
        let legacyHistory = try JSONDecoder().decode(DreamHistory.self, from: Data(legacyHistoryJSON.utf8))
        try expect(legacyHistory.feedback.isEmpty, "Gate D: legacy DreamHistory defaults omitted feedback to empty")
        try expect(legacyHistory.coveredSpans == nil && legacyHistory.repairQueue == nil
                   && legacyHistory.dailyDigests == nil && legacyHistory.weeklyDigests == nil
                   && legacyHistory.sectorOverviews == nil && legacyHistory.mutationVersion == nil,
                   "Gate D: legacy DreamHistory decodes cleanly with nil V4 fields")

        // 2. Bidirectional links, deterministic analytics & restart persistence
        let folder = root.appendingPathComponent("gate-d/memory")
        let memory = MemoryStore(folder: folder)

        guard let customCat = memory.createProjectCategory(name: "行业工具", keywords: ["工具"]) else {
            throw Failure(check: "Gate D: create custom category")
        }

        var p1 = MemoryRecord(title: "星原科技", body: "柔性分拣机器人", category: .projects, source: "feishu")
        p1.selectProjectCategory(ProjectCategory.investmentID, manual: true)
        p1.selectSector("工业机器人", manual: true)
        p1.investmentStage = .dueDiligence
        p1.projectProfile = ProjectMemoryProfile(
            summary: "柔性分拣综述", background: "汽车零部件背景", productTech: "视觉控制器",
            marketCompetition: nil, keyQuestions: nil
        )
        p1.createdAt = now.addingTimeInterval(-3600)

        var p2 = MemoryRecord(title: "云帆智能", body: "精密装配工作站", category: .projects, source: "materials")
        p2.selectProjectCategory(customCat.id, manual: true)
        p2.selectSector("工业机器人", manual: true)
        p2.createdAt = now.addingTimeInterval(-2 * 86400)

        var k1 = MemoryRecord(title: "样机验收反馈", body: "首批样机已交付", category: .knowledge, source: "feishu")
        k1.epistemicKind = .fact
        k1.createdAt = now.addingTimeInterval(-1800)

        var k2 = MemoryRecord(title: "续费意向记录", body: "两家试点表达续费意向", category: .knowledge, source: "materials")
        k2.epistemicKind = .inference
        k2.createdAt = now.addingTimeInterval(-86400)

        var u1 = MemoryRecord(title: "许岚", body: "澄川资本合伙人", category: .people, source: "feishu")
        u1.createdAt = now.addingTimeInterval(-3 * 86400)

        for rec in [p1, p2, k1, k2, u1] {
            try expect(memory.save(rec), "Gate D: seed \(rec.title)")
        }

        // Bidirectional links
        try expect(memory.addLink(between: p1.id, and: k1.id), "Gate D: addLink p1-k1")
        try expect(memory.addLink(between: p1.id, and: u1.id), "Gate D: addLink p1-u1")
        try expect(memory.addLink(between: p2.id, and: k2.id), "Gate D: addLink p2-k2")

        let liveP1 = memory.records.first { $0.id == p1.id }!
        let liveK1 = memory.records.first { $0.id == k1.id }!
        try expect(liveP1.links.contains(k1.id) && liveK1.links.contains(p1.id), "Gate D: link is bidirectional")

        let byProject = memory.linkedCountsByProject()
        try expect(byProject.count == 2 && byProject[0].project.id == p1.id && byProject[0].count == 2
                   && byProject[1].project.id == p2.id && byProject[1].count == 1,
                   "Gate D: linkedCountsByProject ranks projects accurately")

        try expect(memory.removeLink(between: p1.id, and: u1.id), "Gate D: removeLink p1-u1")
        let afterUnlinkP1 = memory.records.first { $0.id == p1.id }!
        let afterUnlinkU1 = memory.records.first { $0.id == u1.id }!
        try expect(!afterUnlinkP1.links.contains(u1.id) && !afterUnlinkU1.links.contains(p1.id),
                   "Gate D: removeLink removes both directions")

        // Deterministic 7-day counts
        let sevenDay = memory.sevenDayNewCounts(endingOn: now)
        try expect(sevenDay.count == 7, "Gate D: sevenDayNewCounts returns exactly 7 days")
        try expect(sevenDay.reduce(0) { $0 + $1.count } >= 5, "Gate D: sevenDayNewCounts totals seeded records")

        // Source distribution
        let dist = memory.sourceDistribution(english: false)
        try expect(!dist.isEmpty && dist[0].count >= dist.last!.count, "Gate D: sourceDistribution sorted descending")
        try expect(!MemoryStore.sourceDisplayName("feishu", english: false).isEmpty, "Gate D: sourceDisplayName non-empty")

        // Usage metrics: recordView, mostViewedMemories, recordChatAttach
        memory.recordView(p1.id)
        memory.recordView(p1.id)
        memory.recordView(p1.id)
        memory.recordView(k1.id)
        memory.recordChatAttach(p1.id)

        let topViewed = memory.mostViewedMemories(limit: 5)
        try expect(memory.usageStats.detailViews == 4 && memory.usageStats.chatAttachments == 1,
                   "Gate D: detailViews and chatAttachments tracked")
        try expect(topViewed.count >= 2 && topViewed[0].record.id == p1.id && topViewed[0].views == 3
                   && topViewed[1].record.id == k1.id && topViewed[1].views == 1,
                   "Gate D: mostViewedMemories sorted descending")

        // 3. Reload a fresh MemoryStore from disk and verify assets-v1.json & V4 record fields persist across restarts
        let reloaded = MemoryStore(folder: folder)
        try expect(reloaded.usageStats.detailViews == 4 && reloaded.usageStats.chatAttachments == 1,
                   "Gate D: usageStats persists in assets-v1.json across restart")
        try expect(reloaded.projectCategories.contains(where: { $0.id == customCat.id && $0.name == "行业工具" }),
                   "Gate D: custom projectCategories persist across restart")
        try expect(!reloaded.pendingChanges.isEmpty, "Gate D: pendingChanges persist across restart")
        guard let reloadedP1 = reloaded.records.first(where: { $0.id == p1.id }),
              let reloadedK1 = reloaded.records.first(where: { $0.id == k1.id })
        else {
            throw Failure(check: "Gate D: seeded records missing after reload")
        }
        try expect(reloadedP1.resolvedSector == "工业机器人"
                   && reloadedP1.investmentStage == .dueDiligence
                   && reloadedP1.projectProfile?.summary == "柔性分拣综述"
                   && reloadedP1.links.contains(k1.id)
                   && reloadedK1.epistemicKind == .fact
                   && !(reloadedP1.changeLog ?? []).isEmpty,
                   "Gate D: V4 MemoryRecord fields survive disk restart")
        print("PASS Gate D: legacy JSON backward compat, bidirectional links, deterministic analytics & restart persistence")
    }

    // MARK: - Gate E: V4.0 Deep Discovery, Physical Revocation & Performance

    static func gateEDeepDiscoveryRevocationAndPerformance(_ root: URL) throws {
        // 1. 5-signal anomaly_scan across ALL 4 2x2 language pairs (zh_zh, zh_en, en_zh, en_en)
        let zhFiller = "本周例会同步各条产线的常规排班与物料采购进度，整体按既定节奏推进，未出现额外变更事项。\n"
        let enFiller = "Weekly operations standup covered routine shift planning and standard vendor logistics with no changes noted.\n"
        let zhNeedle = "【财务异常核查】Q4 应收账款逾期率飙升至 38.7%，毛利率骤降 -14.3%，存在 1,250 万元坏账核销风险（SKU-9921 / 88.4%）。\n"
        let enNeedle = "[AUDIT ALERT] Q4 receivables delinquency surged to 38.7%, gross margin plunged -14.3%, exposing $12.5M write-off risk (SKU-9921 / 88.4%).\n"

        let pairs: [(name: String, filler: String, needle: String)] = [
            ("zh_zh", zhFiller, zhNeedle),
            ("zh_en", zhFiller, enNeedle),
            ("en_zh", enFiller, zhNeedle),
            ("en_en", enFiller, enNeedle),
        ]

        for pair in pairs {
            let prefixCount = max(160, (DreamV4Index.anomalyMinChars / max(1, pair.filler.count)) + 20)
            let prefixText = String(repeating: pair.filler, count: prefixCount)
            let suffixText = String(repeating: pair.filler, count: prefixCount / 2)
            let fullDoc = prefixText + pair.needle + suffixText
            try expect(fullDoc.count > DreamV4Index.anomalyMinChars, "Gate E: \(pair.name) doc exceeds anomalyMinChars")

            let needleStart = prefixText.count
            let needleEnd = needleStart + pair.needle.count
            let windows = DreamV4Index.detectAnomalies(
                text: fullDoc,
                docID: "e1",
                ref: "materials#\(pair.name)",
                title: "Report \(pair.name)",
                maxWindows: 6
            )
            try expect(!windows.isEmpty, "Gate E: anomaly_scan returned windows for \(pair.name)")
            let hit = windows.contains { w in
                w.snippet.contains("38.7%") || w.snippet.contains("-14.3%")
                    || (w.offset <= needleEnd && w.offset + max(800, w.snippet.count) >= needleStart)
            }
            try expect(hit, "Gate E: anomaly_scan detected injected anomaly in \(pair.name)")
        }

        // 2. scanTail finds financial metrics buried past 64K chars with exact 1-based line numbers
        let tailFillerLine = "Routine manufacturing throughput log entry with nominal sensor readings and unchanged baseline status.\n"
        let linesBeforeTail = (DreamV4Index.indexTextCap / tailFillerLine.count) + 30
        let targetLineNumber = linesBeforeTail + 1
        let tailNeedleLine = "Q4 EBITDA margin reached 27.4% with recurring ARR $18.6M across six automotive plants.\n"
        let hugeDoc = String(repeating: tailFillerLine, count: linesBeforeTail) + tailNeedleLine + String(repeating: tailFillerLine, count: 20)
        try expect(hugeDoc.count > DreamV4Index.indexTextCap + 2000, "Gate E: hugeDoc exceeds 64K indexTextCap")

        let tailHits = DreamV4Index.scanTail(text: hugeDoc, queries: ["EBITDA", "27.4%", "18.6M"], limit: 4)
        try expect(!tailHits.isEmpty, "Gate E: scanTail returned hits past 64K")
        try expect(tailHits[0].line == targetLineNumber,
                   "Gate E: scanTail returned exact 1-based line \(tailHits[0].line) == \(targetLineNumber)")
        try expect(tailHits[0].offset >= DreamV4Index.indexTextCap, "Gate E: scanTail hit offset past 64K")
        try expect(tailHits[0].snippet.contains("27.4%"), "Gate E: scanTail snippet contains target metric")

        // 3. tokenizeFTS exact signed decimals, percentages & years (2026, -14.3%, 35%, 0.42) in DreamDeltaIndex
        let ftsSample = "2026 年毛利率变动 -14.3%，复购渗透率 35%，风险系数 0.42"
        let tokenized = DreamV4Index.tokenizeFTS(ftsSample)
        try expect(!tokenized.isEmpty, "Gate E: tokenizeFTS produces tokens")
        for token in ["2026", "-14.3%", "35%", "0.42"] {
            let q = DreamV4Index.ftsQuery(token)
            try expect(!q.isEmpty, "Gate E: ftsQuery returns non-empty query for \(token)")
        }

        let numEv = DreamEvidence(
            ref: DreamInputs.reference("materials", "num-target"),
            source: "materials",
            date: now.addingTimeInterval(-500),
            title: "财务指标表",
            text: ftsSample,
            mine: true
        )
        let distractorEv = DreamEvidence(
            ref: DreamInputs.reference("materials", "num-distractor"),
            source: "materials",
            date: now.addingTimeInterval(-400),
            title: "常规报告",
            text: "2025 年毛利率变动 +14.3%，复购渗透率 53%，风险系数 0.84",
            mine: true
        )
        let anomalyDoc = String(repeating: zhFiller, count: 280) + zhNeedle + String(repeating: zhFiller, count: 120)
        let anomalyEv = DreamEvidence(
            ref: DreamInputs.reference("materials", "anomaly-doc"),
            source: "materials",
            date: now.addingTimeInterval(-300),
            title: "长文审计底稿",
            text: anomalyDoc,
            mine: true
        )
        // Unread high-IDF target doc for linked_sources
        let deepLines = (1...64).map { "Generic corporate update paragraph \($0) without project specific terms." }
            + ["星原科技 柔性分拣设备 谐波减速器寿命测试结果：连续运行 12000 小时零故障。"]
            + (66...80).map { "Closing boilerplate paragraph \($0)." }
        let linkedTargetEv = DreamEvidence(
            ref: DreamInputs.reference("materials", "unread-harmonic"),
            source: "materials",
            date: now.addingTimeInterval(-200),
            title: "供应链寿命测试报告",
            text: deepLines.joined(separator: "\n"),
            mine: true
        )

        let deltaIndex = try DreamDeltaIndex.build(
            rows: [numEv, distractorEv, anomalyEv, linkedTargetEv],
            deltas: [numEv, distractorEv, anomalyEv, linkedTargetEv].map { ev in
                .init(ref: ev.ref, source: ev.source, occurred: ev.date, discovered: now,
                      changeKind: .new, isLate: false, signature: DreamStamp.signature(ev), revision: nil)
            },
            end: now,
            coverage: []
        )
        defer { deltaIndex.cleanUp() }

        // Verify -14.3% matches target and excludes or outranks +14.3% distractor
        let negRes = try DreamDeltaReader.query(
            file: deltaIndex.file,
            method: "timeline_search",
            args: ["query": "-14.3%", "scope": "all"]
        )
        let negHits = (negRes["items"] as? [Object]) ?? []
        let negRefs = negHits.compactMap { $0["ref"] as? String }
        try expect(negRefs.contains(numEv.ref), "Gate E: timeline_search matches exact signed percent -14.3%")
        if let targetIdx = negRefs.firstIndex(of: numEv.ref),
           let distractorIdx = negRefs.firstIndex(of: distractorEv.ref) {
            try expect(targetIdx < distractorIdx, "Gate E: -14.3% outranks +14.3% distractor")
        }

        for queryStr in ["35%", "0.42"] {
            let res = try DreamDeltaReader.query(
                file: deltaIndex.file,
                method: "timeline_search",
                args: ["query": queryStr, "scope": "all"]
            )
            let hits = (res["items"] as? [Object]) ?? []
            try expect(hits.contains { ($0["ref"] as? String) == numEv.ref },
                       "Gate E: timeline_search matches exact numeric/percent query \(queryStr)")
        }

        // Verify anomaly_scan MCP tool via DreamDeltaReader
        let mcpAnomalies = try DreamDeltaReader.query(
            file: deltaIndex.file,
            method: "anomaly_scan",
            args: ["id": anomalyEv.ref, "max_windows": 4]
        )
        let mcpAnomalyItems = (mcpAnomalies["items"] as? [Object]) ?? []
        try expect(!mcpAnomalyItems.isEmpty, "Gate E: DreamDeltaReader anomaly_scan returns items")

        // 4. linkedSources returns exact non-zero matchLine (@L65) and matchOffset for high-IDF unread docs
        let linkedHits = DreamV4Index.linkedSources(
            memoryTexts: ["星原科技正在评估柔性分拣设备的谐波减速器寿命表现"],
            docs: [
                (id: "e1", ref: numEv.ref, title: numEv.title, text: numEv.text),
                (id: "e2", ref: distractorEv.ref, title: distractorEv.title, text: distractorEv.text),
                (id: "e4", ref: linkedTargetEv.ref, title: linkedTargetEv.title, text: linkedTargetEv.text),
            ],
            excludeRefs: [numEv.ref],
            limit: 5
        )
        try expect(!linkedHits.isEmpty, "Gate E: linkedSources finds high-IDF unread doc")
        try expect(linkedHits[0].ref == linkedTargetEv.ref, "Gate E: top linkedSource is unread target doc")
        try expect(linkedHits[0].matchLine == 65, "Gate E: linkedSource returns exact matchLine=65 (got \(linkedHits[0].matchLine))")
        try expect(linkedHits[0].matchOffset > 0, "Gate E: linkedSource returns non-zero matchOffset")
        try expect(!linkedHits.contains { $0.ref == numEv.ref }, "Gate E: linkedSources respects excludeRefs")

        let mcpLinked = try DreamDeltaReader.query(
            file: deltaIndex.file,
            method: "linked_sources",
            args: ["queries": ["星原科技 谐波减速器"], "exclude_ids": [numEv.ref], "limit": 5]
        )
        let mcpLinkedItems = (mcpLinked["items"] as? [Object]) ?? []
        try expect(mcpLinkedItems.contains { ($0["ref"] as? String) == linkedTargetEv.ref && ($0["match_line"] as? Int ?? 0) == 65 },
                   "Gate E: DreamDeltaReader linked_sources returns exact match_line")

        // 5. smartPreview & renderTableHints clean [Sheet] A1= coords and skip JSONL tool/debug noise
        let jsonlNoise = """
        {"type":"tool_use","name":"bash","input":{"cmd":"ls"}}
        {"type":"tool_result","debug":"verbose_trace_payload_0001","status":"ok"}
        {"role":"user","content":"核对星原科技首批样机在长春工厂的现场调试成本。"}
        """
        let cleanJsonl = DreamV4Index.smartPreview(text: jsonlNoise, source: "codex", title: "session.jsonl", maxLen: 180)
        try expect(!cleanJsonl.contains("verbose_trace_payload_0001") && cleanJsonl.contains("星原科技"),
                   "Gate E: smartPreview skips JSONL tool/debug noise and surfaces real text")

        let sheetText = """
        [财务汇总] A1=公司名称\tB1=毛利率\tC1=当前阶段
        [财务汇总] A2=星原科技\tB2=42.5%\tC2=尽职调查
        [财务汇总] A3=云帆智能\tB3=38.0%\tC3=项目调研
        """
        let cleanSheet = DreamV4Index.smartPreview(text: sheetText, source: "materials", title: "pipeline.xlsx", maxLen: 180)
        try expect(!cleanSheet.contains("A1=") && cleanSheet.contains("星原科技"),
                   "Gate E: smartPreview cleans [Sheet] A1= coordinate noise")
        let hints = DreamV4Index.renderTableHints(fullText: sheetText, startOffset: 0, endOffset: sheetText.count)
        let joinedHints = hints.joined(separator: "\n")
        try expect(!hints.isEmpty && joinedHints.contains("星原科技") && joinedHints.contains("42.5%"),
                   "Gate E: renderTableHints maps spreadsheet headers to row values")

        // 6. Physical revocation (DreamRevocation.revokeSource) & suspension (suspendSource)
        let revBase = root.appendingPathComponent("gate-e-revoke")
        let revApp = JarvisStore(dataFolder: revBase.appendingPathComponent("desktop"))
        let revMemory = MemoryStore(folder: revBase.appendingPathComponent("memory"))
        let revokedRef = DreamInputs.reference("feishu", "secret-revoked-doc")
        let bareRevokedHex = String(revokedRef.split(separator: "#").last ?? Substring(revokedRef))
        let survivingRef = DreamInputs.reference("materials", "surviving-coexposed-doc")
        let unrelatedRef = DreamInputs.reference("notes", "unrelated-doc")

        var derived = MemoryRecord(
            title: "星原科技保密估值",
            body: "引用了被撤权文档 [\(revokedRef):L1-L3] 与留存资料 [\(survivingRef):L1-L2]。",
            category: .knowledge,
            source: "Dreaming · \(revokedRef), \(survivingRef)"
        )
        derived.evidenceTrail = [revokedRef, bareRevokedHex, survivingRef]
        derived.exposedSources = [revokedRef, survivingRef]
        derived.originNotes = ["早先来源：\(revokedRef)", "会议摘要"]
        derived.evidenceQuotes = [
            MemoryEvidenceQuote(
                id: "q-revoked", source: "feishu", title: "保密文件.pdf", location: "第 2 页",
                quote: "机密条款内容", ref: revokedRef, at: now
            ),
            MemoryEvidenceQuote(
                id: "q-surviving", source: "materials", title: "公开BP.pdf", location: "第 1 页",
                quote: "公开产品介绍", ref: survivingRef, at: now
            ),
        ]
        var unrelated = MemoryRecord(
            title: "无关记忆",
            body: "保留完好的独立记录内容",
            category: .knowledge,
            source: "Dreaming · \(unrelatedRef)"
        )
        unrelated.evidenceTrail = [unrelatedRef]
        unrelated.exposedSources = [unrelatedRef]
        try expect(revMemory.save(derived) && revMemory.save(unrelated), "Gate E: seed revocation records")

        var revHistory = DreamHistory()
        revHistory.seen[revokedRef] = DreamStamp(at: now, signature: "sig-rev", source: "feishu", revision: nil)
        revHistory.seen[survivingRef] = DreamStamp(at: now, signature: "sig-surv", source: "materials", revision: nil)
        revHistory.recordCoverage(ref: revokedRef, spans: [[0, 1200]])
        revHistory.mutationVersion = 1

        try revHistory.save(revApp.home)
        let normCache = DreamNormalizationCache()
        _ = normCache.normalized("confidential secret payload", forKey: revokedRef)
        _ = normCache.linkTerms("confidential secret payload", forKey: revokedRef)

        let outcome = try DreamRevocation.revokeSource(
            ref: revokedRef,
            app: revApp,
            library: revMemory,
            history: &revHistory,
            cache: normCache
        )
        try expect(outcome.scrubbedRecords >= 1, "Gate E: revokeSource scrubbed derived records")
        try expect(outcome.enqueuedRepairs.contains(survivingRef), "Gate E: co-exposed surviving ref returned for repair")
        try expect(!outcome.enqueuedRepairs.contains(revokedRef) && !outcome.enqueuedRepairs.contains(bareRevokedHex),
                   "Gate E: revokeSource never self-enqueues revoked ref or its bare 24-char suffix")
        try expect(revHistory.repairQueue?.contains(survivingRef) == true, "Gate E: surviving ref enqueued in repairQueue")
        try expect(revHistory.repairQueue?.contains(bareRevokedHex) != true && revHistory.repairQueue?.contains(revokedRef) != true,
                   "Gate E: repairQueue excludes revoked ref and bare suffix")
        try expect(revHistory.seen[revokedRef] == nil && revHistory.coveredSpans?[revokedRef] == nil,
                   "Gate E: revoked ref removed from history seen & coveredSpans")
        try expect((revHistory.mutationVersion ?? 0) > 1, "Gate E: mutationVersion bumped on revocation")

        // Verify derived record was physically scrubbed (body, originNotes, quotes, trails) while unrelated stayed intact
        guard !revMemory.allRecords.contains(where: { $0.id == derived.id }),
              let intactUnrelated = revMemory.allRecords.first(where: { $0.id == unrelated.id })
        else { throw Failure(check: "Gate E: remove whole derived records, including titles") }
        try expect(intactUnrelated.body == "保留完好的独立记录内容" && intactUnrelated.evidenceTrail == [unrelatedRef],
                   "Gate E: unrelated record left completely intact")
        for rec in revMemory.allRecords {
            try expect(rec.evidenceTrail?.contains(revokedRef) != true, "Gate E: revoked ref scrubbed from evidenceTrail")
            try expect(rec.exposedSources?.contains(revokedRef) != true, "Gate E: revoked ref scrubbed from exposedSources")
            try expect(!rec.source.contains(revokedRef), "Gate E: revoked ref scrubbed from source")
            try expect(rec.evidenceQuotes?.contains(where: { $0.ref == revokedRef }) != true,
                       "Gate E: revoked quote physically removed")
        }
        // Verify DreamNormalizationCache was physically purged for revokedRef
        try expect(normCache.normalized("fresh replacement text", forKey: revokedRef) == "fresh replacement text",
                   "Gate E: DreamNormalizationCache physically purged revokedRef")

        // Suspend & restore source
        let versionBeforeSuspend = revHistory.mutationVersion ?? 0
        let versionAfterSuspend = DreamRevocation.suspendSource(ref: survivingRef, suspended: true, history: &revHistory)
        try expect(revHistory.isSuspended(survivingRef) && versionAfterSuspend > versionBeforeSuspend,
                   "Gate E: suspendSource marks suspended and bumps version")
        _ = DreamRevocation.suspendSource(ref: survivingRef, suspended: false, history: &revHistory)
        try expect(!revHistory.isSuspended(survivingRef), "Gate E: suspendSource restores source cleanly")

        // 7. WeeklyMemoryDigest.markdown generates clean exportable Markdown omitting empty sections
        let fullWeekly = WeeklyMemoryDigest(
            weekStart: "2026-12-21",
            weekEnd: "2026-12-27",
            generatedAt: now,
            summary: "本周重点跟进了工业机器人赛道三家项目，确认星原科技首批样机已交付。",
            followUps: ["核实星原科技现场调试成本", "确认云帆智能两家试点续费合同"],
            newMemoryCount: 14
        )
        let fullMd = fullWeekly.markdown(false)
        try expect(fullMd.contains("2026-12-21") && fullMd.contains("2026-12-27")
                   && fullMd.contains("星原科技") && fullMd.contains("核实星原科技现场调试成本"),
                   "Gate E: WeeklyMemoryDigest.markdown renders summary and follow-ups")

        let minimalWeekly = WeeklyMemoryDigest(
            weekStart: "2026-12-14",
            weekEnd: "2026-12-20",
            generatedAt: now,
            summary: "本周完成了企业 AI 应用初筛整理。",
            followUps: [],
            newMemoryCount: 5
        )
        let minimalMd = minimalWeekly.markdown(false)
        try expect(minimalMd.contains("2026-12-14") && minimalMd.contains("企业 AI 应用")
                   && !minimalMd.contains("跟进事项"),
                   "Gate E: WeeklyMemoryDigest.markdown omits empty follow-ups section")
        print("PASS Gate E: 2x2 anomaly_scan, >64K scanTail, FTS numbers/years, linked_sources, smartPreview, tableHints, revocation & weekly markdown")
    }

    // MARK: - Gate F (PR #50): Relevance-Ranked Compact Search, Source Buckets & Field-Level Diagnostics

    static func gateFSearchRankingBucketsAndDiagnostics(_ root: URL) throws {
        // 1. Near-duplicate collapsing + source_catalog bucketing + BM25 compact matchedSnippet
        var rows = [DreamEvidence]()
        var deltas = [DreamDeltaIndex.DeltaItem]()
        // 5 near-duplicate press releases (oldest timestamps!)
        let prBody = String(repeating: "公司对外宣传口径：高速增长、两周交付、零事故、毛利极高。", count: 8)
        for i in 1...5 {
            let ev = DreamEvidence(
                ref: "pr_\(i)", source: "web", date: now.addingTimeInterval(Double(-10000 + i * 10)),
                title: "重复通稿_\(i).md", text: prBody, mine: nil
            )
            rows.append(ev)
            deltas.append(.init(ref: ev.ref, source: ev.source, occurred: ev.date, discovered: now,
                                changeKind: .new, isLate: false, signature: DreamStamp.signature(ev), revision: nil))
        }
        // 1 deep-buried audited ledger (newest timestamp, >4K chars, target metric near line 85)
        var ledgerLines = ["## Sheet: audited_v2", "项目 | 毛利率 | 交付周期"]
        for i in 1...90 {
            if i == 85 {
                ledgerLines.append("星原光电 | -14.3% | 4个月（财务核验真实底稿）")
            } else {
                ledgerLines.append("常规记录_\(i) | 42.0% | 1个月")
            }
        }
        let ledgerEv = DreamEvidence(
            ref: "ledger_1", source: "sheets", date: now.addingTimeInterval(-60),
            title: "财务核验台账.xlsx", text: ledgerLines.joined(separator: "\n"), mine: nil
        )
        rows.append(ledgerEv)
        deltas.append(.init(ref: ledgerEv.ref, source: ledgerEv.source, occurred: ledgerEv.date, discovered: now,
                            changeKind: .new, isLate: false, signature: DreamStamp.signature(ledgerEv), revision: nil))

        let idx = try DreamDeltaIndex.build(rows: rows, deltas: deltas, end: now, coverage: [])
        defer { idx.cleanUp() }

        // Overview should include adaptive listing & batch suggestions for <= 60 docs
        try expect(idx.overview.contains("全部变更资料清单") && idx.overview.contains("建议并行阅读批次"),
                   "Gate F: overview emits adaptive listing and batch suggestions for <=60 docs")

        // source_catalog(bucket="dup_reps") returns 1 rep with dup_count=5; bucket="structured" returns ledger_1
        let dupCatalog = try DreamDeltaReader.query(file: idx.file, method: "source_catalog", args: ["bucket": "dup_reps"])
        let dupItems = dupCatalog["items"] as? [Object] ?? []
        try expect(dupItems.count == 1 && (dupItems[0]["dup_count"] as? Int) == 5,
                   "Gate F: source_catalog(dup_reps) collapses 5 near-duplicate copies into 1 rep")
        let structCatalog = try DreamDeltaReader.query(file: idx.file, method: "source_catalog", args: ["bucket": "structured"])
        let structRefs = (structCatalog["items"] as? [Object] ?? []).compactMap { $0["ref"] as? String }
        try expect(structRefs == ["ledger_1"], "Gate F: source_catalog(structured) identifies spreadsheet ledger")

        // timeline_search ranks ledger_1 with compact matchedSnippet centered on line 87 (NOT truncated head!)
        let searchRes = try DreamDeltaReader.query(
            file: idx.file, method: "timeline_search", args: ["queries": ["星原光电 财务核验 真实底稿"], "limit": 5]
        )
        let hits = searchRes["items"] as? [Object] ?? []
        guard let topHit = hits.first else { throw Failure(check: "Gate F: timeline_search returned no hits") }
        try expect(topHit["ref"] as? String == "ledger_1", "Gate F: relaxed multi-word BM25 ranks audited ledger first")
        let hitText = topHit["text"] as? String ?? ""
        try expect(hitText.contains("-14.3%") && hitText.count <= 1400,
                   "Gate F: timeline_search returns compact matched-line snippet containing deep-buried -14.3% (len=\(hitText.count))")
        try expect((topHit["match_line"] as? Int ?? 0) >= 80,
                   "Gate F: timeline_search reports exact deep match_line (got \(topHit["match_line"] ?? 0))")

        // 2. Field-level diagnostic messages on DreamActions and DreamCompletion.explainValidation
        var actions = DreamActions()
        var contract = DreamCompletion.Contract(key: "gate-f", attempt: 1, kind: .organize, stage: .daily)
        contract.deltaMode = true
        let corpus = [DreamRow(id: "e1", collection: "event", label: "Doc", body: "body", ref: "ledger_1")]
        do {
            _ = try actions.call("memory_create", args: [
                "category": "projects", "title": "星原光电", "body": "事实内容",
                "importance": 2, "evidence": ["e1"],
            ], contract: contract, corpus: corpus)
            throw Failure(check: "Gate F: importance on projects must reject")
        } catch let rej as DreamInspector.Rejection {
            try expect(rej.message.contains("importance") && rej.message.contains("tasks or knowledge"),
                       "Gate F: DreamActions pinpoints exact failing field 'importance' (got: \(rej.message))")
        }
        // Empty string inside fields is cleanly stripped instead of blocking creation
        let staged = try actions.call("memory_create", args: [
            "category": "projects", "title": "星原光电", "body": "事实内容",
            "fields": ["0": "核验财务", "1": ""], "evidence": ["e1"],
        ], contract: contract, corpus: corpus)
        try expect(staged["status"] as? String == "staged",
                   "Gate F: empty placeholder values inside fields are safely stripped on memory_create")

        do {
            try DreamCompletion.explainValidation([
                "summary": "ok",
                "edits": [] as [Object],
                "dailyDigest": ["summary": "ok", "badExtraKey": true] as Object,
            ], kind: .organize, corpus: corpus)
            throw Failure(check: "Gate F: explainValidation must reject unknown dailyDigest key")
        } catch let rej as DreamInspector.Rejection {
            try expect(rej.message.contains("dailyDigest") && rej.message.contains("badExtraKey"),
                       "Gate F: explainValidation names exact offending key (got: \(rej.message))")
        }
        print("PASS Gate F: BM25 compact matched-line search, source_catalog buckets, near-dup collapsing & exact field diagnostics")
    }
}
