import Foundation

/// A confirmed scope is saved only after two separate user actions.
struct DreamSetup: Codable, Equatable {
    static let defaultDays = 30
    enum Stage: String, Codable { case selecting, deferred, authorized }
    var stage: Stage = .selecting
    var days: Int?
    var chosenAt: Date?
    var confirmedIDs: [String]?
    var runID: UUID?
    var accountStamp: String?
    var completedNotice: Bool?
    var scopeRevision:String?
    static func fingerprint(_ ids:Set<String>, root:URL) -> String {
        var data = Data()
        let scopes = WorkSourceScope.snapshot(ids,root:root,dreaming:true)
        for id in ids.sorted() {
            if let stamp=scopes[id]?.signature {data.append(Data(stamp.utf8))}
            data.append(Data(id.utf8))
            if let scope = WeChatImportScope.dreamScope(id, root: root) { data.append(Data(scope.utf8)) }
            for name in ["settings.json","selection.json","binding.json"] {
                let url = root.appendingPathComponent(id).appendingPathComponent(name)
                if let bytes = try? LocalConnector.read(url,max:2_097_152) {
                    data.append(Data(DreamCompletion.digest(bytes).utf8))
                }
            }
        }
        return DreamCompletion.digest(data)
    }

    static func span(_ count: Int) -> TimeInterval { Double(count) * 86400 }
    static func days(from start: Date, to end: Date) -> Int? {
        [7, 30].first { abs(end.timeIntervalSince(start) - span($0)) < 0.001 }
    }
    static func file(_ home: URL) -> URL {
        DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("setup-v1.json")
    }
    static func load(_ home: URL) throws -> Self {
        let url = Self.file(home)
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let value = try JSONDecoder().decode(Self.self, from: LocalConnector.read(url, max: 8192))
        guard
            value.stage == .authorized
                ? ([7, 30].contains(value.days ?? 0) && value.chosenAt != nil) : value.days == nil
        else { throw MemoryTools.Issue.invalidArguments }
        return value
    }
    static func save(days: Int?, home: URL, selected:Set<String>? = nil, account:String? = nil) throws {
        if let days, days != defaultDays { throw MemoryTools.Issue.invalidArguments }
        let value = Self(stage: days == nil ? .deferred : .authorized, days: days, chosenAt: Date(),
            confirmedIDs:selected?.sorted(),runID:selected == nil ? nil : UUID(),accountStamp:account,
            scopeRevision:selected.map { fingerprint($0,root:home.deletingLastPathComponent()) })
        try value.store(home)
    }
    func store(_ home:URL) throws {
        let value = self
        let url = Self.file(home)
        let folder = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temporary) }
        let data = try JSONEncoder().encode(value)
        guard fm.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
            try Data(contentsOf: temporary) == data, rename(temporary.path, url.path) == 0
        else { throw MemoryTools.Issue.unavailable }
    }
}

@MainActor extension OddotStore {
    /// Only the desktop hosts onboarding. MCP helpers and transaction snapshots do not navigate.
    func prepareFirstDream(engine configured: DreamingEngine? = nil) {
        let engine = configured ?? DreamingEngine.shared
        guard firstDream == nil else { return }
        do {
            let state = try engine.selection(home)
            firstDream = state
            if state.runID != nil, state.completedNotice != true,
               let existing = try? DreamHistory.read(home), existing.cursor != nil {
                finishFirstNotice()
            }
            if state.stage == .selecting || (state.stage == .deferred && tour.pending(.connectors) != nil) {
                navigate(.page(.connectors))
                if state.stage == .selecting && tour.pending(.connectors) == nil && !tour.ended(.connectors) {
                    initialPermissionOffer = true
                    firstPanel = .permissions
                }
                offerDream = false
            }
        } catch { flash(t("无法读取首次追溯设置，已暂停首次整理。", "Couldn't read first-pass settings. Initialization is on hold.")) }
    }
    func finishFirstNotice() {
        firstRunning=false
        guard var setup=firstDream, setup.runID != nil, setup.completedNotice != true else{return}
        setup.completedNotice=true
        do {try setup.store(home)} catch {return}
        firstDream=setup
        if section == .oddot && mode == .chat && chatID == nil && !composing && !voice.active {
            firstReady = true
        } else {
            flash(t("首次整理已完成，可以查看记忆了。", "First Dream complete. Your memories are ready."))
        }
        #if !ODDOT_MEMORY_TEST && !ODDOT_PREVIEW && !ODDOT_ASSISTANT_FIXTURE
        Task { await DreamNotifications.shared.notifyReady(self) }
        #endif
    }
    var needsFirstDream:Bool { firstDream.map { $0.stage != .authorized } == true }
    var dreamAccountStamp:String {
        let plan = account?.plan ?? ""
        return DreamCompletion.digest(Data((plan + "|" + String(ConnectorAI.enabled) + "|" + String(DreamCompletion.generationForScope)).utf8))
    }
    func returnToFirstDream() {
        guard needsFirstDream else {return}
        firstPanel = .sources
    }
    func confirmFirstScope(_ ids:Set<String>,engine:DreamingEngine?=nil) -> Bool {
        guard needsFirstDream, pending == nil, homeAccess == .full, !ids.isEmpty else {return false}
        let current = (engine ?? .shared).loadSources()
        guard current == ids else {return false}
        firstSelection=ids
        firstSignature=DreamSetup.fingerprint(ids,root:home.deletingLastPathComponent())
        firstAccount=dreamAccountStamp
        firstPanel = .confirm
        return true
    }
    func openFirstProgress() {
        section = .oddot
        mode = .chat
        firstPanel = nil
        firstRunning = true
    }
    @discardableResult
    func chooseFirstDream(_ days: Int?, engine configured: DreamingEngine? = nil) -> Bool {
        let engine = configured ?? DreamingEngine.shared
        do {
            let current = try engine.selection(home)
            guard current.stage != .authorized, engine.job == nil else {
                firstDream = current
                offerDream = false
                return false
            }
            if days != nil {
                guard firstPanel == .confirm, !firstSelection.isEmpty, engine.loadSources() == firstSelection,
                      firstAccount == dreamAccountStamp, homeAccess == .full, pending == nil,
                      firstSignature == DreamSetup.fingerprint(firstSelection,root:home.deletingLastPathComponent())
                else {firstPanel = .sources;return false}
            }
            try DreamSetup.save(days: days, home: home, selected:days == nil ? nil : firstSelection,account:days == nil ? nil : firstAccount)
            firstSelection.removeAll()
            firstPanel = nil
            firstDream = try engine.selection(home)
            offerDream = false
            if days != nil { openFirstProgress() }
            return true
        } catch {
            flash(t("未能保存首次追溯设置，尚未开始。", "Couldn't save the history range. No pass started."))
            return false
        }
    }
}
