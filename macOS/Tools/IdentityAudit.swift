import Foundation
/// Opt-in independent next-pass audit. No real data writes, notification delivery, or fixture code in the app.
@main @MainActor enum IdentityAudit {
    static func main() async {
        DreamHarness.runIfRequested()
        do { try await run() } catch { print("Audit failed", String(describing:error).prefix(135));exit(1) }
    }
    static func run() async throws {
        guard (3...4).contains(CommandLine.arguments.count),CommandLine.arguments[1] == "--snapshot" else { exit(64) }
        let base = URL(fileURLWithPath:CommandLine.arguments[2]).resolvingSymlinksInPath()
        guard (base.path.hasPrefix("/private/tmp/jarvis-") || base.path.hasPrefix("/tmp/jarvis-")),!FileManager.default.fileExists(atPath:base.appendingPathComponent("result").path) else { throw WorkIssue.authorization }
        let home = base.appendingPathComponent("result/desktop")
        let old = try JSONDecoder().decode([MemoryRecord].self,from:Data(contentsOf:base.appendingPathComponent("records.json")))
        let items = try JSONDecoder().decode(PersonalDesk.self,from:Data(contentsOf:base.appendingPathComponent("desk.json")))
        let app = JarvisStore(dataFolder:home)
        app.homeAccess = .full
        app.english = false
        app.desk = items
        let store = MemoryStore(folder:base.appendingPathComponent("result/memory"))
        app.assistantLibrary = store
        guard store.commitConsolidation(old) else { throw WorkIssue.failed }
        let now = Date()
        var migrated = old,desk = items
        let recovery = base.appendingPathComponent("history.json")
        if FileManager.default.fileExists(atPath:recovery.path) {
            let history = try JSONDecoder().decode(DreamHistory.self,from:Data(contentsOf:recovery))
            print("Restored private mirrors",TaskSync.recoverMirrorPrivacy(&migrated,desk:desk,history:history))
        }
        _ = TaskSync.reconcile(&migrated,&desk,at:now)
        let archived = migrated.filter { $0.reminderArchivedInto != nil }
        let ids = Set(migrated.filter { $0.isPrivate && $0.category == .tasks }.map(\.id))
        let remaining = desk.todos.filter { ids.contains($0.id) }
        guard remaining.isEmpty,archived.allSatisfy({ $0.isFrozen && $0.isPrivate && ids.contains($0.reminderArchivedInto!) }) else {throw WorkIssue.failed}
        var repeated = migrated
        guard !TaskSync.reconcile(&repeated,&desk,at:now), repeated == migrated else { throw WorkIssue.failed }
        print("PASS production-format migration, archived",archived.count,"overlap",remaining.count,"idempotent")
        if CommandLine.arguments.contains("--migration-only") {
            let counts=Dictionary(grouping:migrated.filter{$0.category == .tasks && !$0.isFrozen},by:{$0.title})
            let exact=counts.values.filter{$0.count>1}.count
            print("Remaining exact duplicates",exact)
            guard exact == 0 else {throw WorkIssue.failed}
            return
        }
        if FileManager.default.fileExists(atPath:recovery.path) {
            app.desk = desk
            guard store.commitConsolidation(migrated) else {throw WorkIssue.failed}
        }
        let today = Calendar.current.startOfDay(for:now)
        var events = [DreamEvidence]()
        for item in items.todos {
            for proof in item.proofs ?? [] where proof.date >= today && proof.date < now && proof.appID != "wechat" {
                let e = DreamEvidence(ref:String(TodoDiscovery.hash(proof.id).prefix(24)),source:proof.appID,
                    date:proof.date,title:"待办所依据的记录",text:MemoryTools.excerpt(proof.summary+" "+proof.excerpt),mine:proof.mine)
                if !events.contains(where:{ $0.ref == e.ref }) {events.append(e)}
            }
        }
        var pass = DreamPass(app,store,stage:.daily,start:today,end:now,replay:false,rows:events,
                             history:DreamHistory(),allowed:{true})
        pass.guidance = "本次为隔离的每日归纳验收，检查所有旧任务与项目，优先检查重复、多个标题指代同一事项、阶段和结论混淆。用 memory_lookup、todo_lookup 核对原记录。不要假设目标数量，不要编造未提供的证据。请提交 identityReview 和 todoPlan。"
        print("input",pass.records.count,"tasks + projects,",pass.todos.count,"to-dos,",events.count,"same-day evidence records")
        fflush(stdout)
        let draft = try await pass.prepare()
        try JSONSerialization.data(withJSONObject:draft.response).write(to:base.appendingPathComponent("draft.json"),options:.atomic)
        let map = pass.records.mapValues { $0.id.uuidString }.merging(pass.todos.mapValues { $0.id.uuidString }) { a,_ in a }
        try JSONEncoder().encode(map).write(to:base.appendingPathComponent("map.json"),options:.atomic)
        let (_,receipt,_) = try pass.install(draft,all:events,unavailable:[])
        print("PASS",receipt.trace.tools.joined(separator:","),"reviews",receipt.identityReviews?.count ?? 0,
            "created",receipt.inserted.count,"updated",receipt.updated.count,"merged",receipt.mergedIDs?.count ?? 0)
    }
}
