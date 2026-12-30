import Foundation

/// An opt-in check of the real Flow transport. JARVIS_MEMORY_TEST sets the
/// memory MCP root. JARVIS_ASSISTANT_FIXTURE must stay off for this target.
@main @MainActor enum MaterialOnlineChecks {
    enum Failure: Error { case isolation, login, importFiles, study, readback, answer, revoke }

    static func main() async {
        DreamHarness.runIfRequested()
        MemoryTools.runIfRequested()
        do { try await run() }
        catch {
            print("FAIL online check", type(of: error), String(describing: error).prefix(120))
            exit(1)
        }
    }

    static func run() async throws {
        let fm = FileManager.default
        let profile = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let base = profile.deletingLastPathComponent()
        guard profile.lastPathComponent == "profile", base.lastPathComponent.hasPrefix("jarvis-online."),
              base.deletingLastPathComponent() == URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath(),
              URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath().path == base.path + "/project"
        else { throw Failure.isolation }
        let root = profile.appendingPathComponent("fixture")
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let memory = MemoryStore(folder: root.appendingPathComponent("memory"))
        let runtime = DreamRuntime(engine: DreamingEngine(sources: { [] }, sourceRoot: root))
        app.english = false
        app.homeAccess = .full
        app.account = await WorkBridge.account(.codex)
        guard app.account?.signedIn == true, app.chatInput.agent == .codex, !ConnectorAI.enabled,
              memory.allRecords.isEmpty, app.desk.chats.isEmpty else { throw Failure.login }
        let draft = """
            澄湾展馆项目 LOT-7318 结算协议 2030-05-02 V1 旧稿
            旧稿结算方向为我方支付服务商 126 欧元。LOT-7318 结算协议的金额为 126 欧元。
            此草案已撤回，款项未付，不得作为付款依据。
            """
        let final = """
            Clearbay Pavilion / LOT-7318 / 2030-05-09 / V2 SIGNED FINAL
            The supplier must refund us EUR 847 by 2030-06-30. This supersedes the withdrawn V1.
            """
        let originals = try [draft, final].enumerated().map { index, text in
            let url = base.appendingPathComponent("note-\(index).md")
            try Data(text.utf8).write(to: url)
            return url
        }
        await app.materials.upload(originals, english: false)
        let records = app.materials.records
        guard records.count == 2, let old = records.first(where: { $0.name == "note-0.md" }),
              let signed = records.first(where: { $0.name == "note-1.md" }) else { throw Failure.importFiles }
        let oldRef = MaterialDream.reference(old), signedRef = MaterialDream.reference(signed)
        let request = MaterialApproval(records, history: try DreamHistory.read(app.home), app: app)
        print("Starting one confirmed pass over two synthetic revisions")
        try await runtime.study(request, app: app, library: memory)
        let persisted = MemoryStore(folder: root.appendingPathComponent("memory"))
        let cards = persisted.allRecords
        let quotes = cards.flatMap { $0.evidenceQuotes ?? [] }
        print("Saved", cards.count, "cards,", quotes.count, "quotes")
        for row in cards { print(row.title, row.body.prefix(420)) }
        guard cards.contains(where: { $0.evidenceIDs.contains(signedRef) && $0.body.contains("847") }),
              quotes.allSatisfy({ !$0.quote.isEmpty && (draft.contains($0.quote) || final.contains($0.quote)) }),
              !quotes.isEmpty || cards.contains(where: { $0.body.contains(":L") }),
              persisted.modelRecords.isEmpty else { throw Failure.study }

        let query = "LOT-7318 结算协议的结算方向和金额"
        let result = try await DreamingEngine.evidence(["query": query, "ranked": true], app: app)
        let refs = (result["items"] as? [[String: Any]])?.compactMap { $0["ref"] as? String } ?? []
        guard refs == [oldRef, signedRef] else { throw Failure.readback }
        print("Ranked passages", refs.map { $0 == oldRef ? "V1" : "V2" })
        app.assistantLibrary = persisted
        app.draft = "请只用首页 evidence_search 查导入的资料，回答\(query)是什么？请用中文说明依据，列出来源文件名和关键原句。只读查询，不用其他工具。"
        app.send(records: persisted.records)
        for _ in 0..<1200 where app.pending != nil { try await Task.sleep(for: .milliseconds(250)) }
        guard app.pending == nil, app.failed == nil, let chat = app.activeChat,
              let entry = chat.entries.last, !entry.user else { throw Failure.answer }
        print("Home", entry.tools ?? [], entry.text)
        guard Set(entry.tools ?? []) == ["evidence_search"],
              chat.materialRefs?.isSuperset(of: [oldRef, signedRef]) == true,
              entry.text.contains("847"), entry.text.contains("退"), entry.text.contains("note-1"),
              entry.text.contains("126"), entry.text.contains("撤") || entry.text.contains("作废"),
              entry.text.contains("refund us EUR 847") else { throw Failure.answer }
        _ = try await runtime.revoke(signed, app: app, library: persisted)
        guard !app.desk.chats.contains(where: { $0.id == chat.id }),
              !fm.fileExists(atPath: signed.fileURL.path), fm.fileExists(atPath: old.fileURL.path),
              !persisted.allRecords.contains(where: { $0.evidenceIDs.contains(signedRef) }),
              originals.allSatisfy({ fm.fileExists(atPath: $0.path) }) else { throw Failure.revoke }
        print("PASS confirmed study, cited card, conflicting revisions, Home evidence_search, local removal")
    }
}
