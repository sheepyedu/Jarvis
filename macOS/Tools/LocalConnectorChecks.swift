import Foundation

@MainActor func checkConnectorMarkets(at root: URL, catalog: URL) async throws {
    let current = ConnectorMarket.oddot
    let previous = ConnectorMarket.legacy
    let old = ProfileMigration.previousName
    let suite = "local.oddot.market-checks." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let hub = ConnectorHub(defaults: defaults, root: root)
    for market in ConnectorMarket.allCases {
        let expected = market == current ? "oddot" : old.lowercased()
        for path in ["index.json", "packages/linear.json"] {
            let url = try market.endpoint(path, submitting: false)
            precondition(url.absoluteString == "https://syhy.work/\(expected)-connectors/" + path)
            precondition((try? market.endpoint(path, submitting: true)) == nil)
        }
        for path in ["share", "../index.json", "packages/../../linear.json", "packages/linear.json?x=1", "https://example.org"] {
            precondition((try? market.endpoint(path, submitting: false)) == nil)
        }
    }
    precondition((try? previous.endpoint("share", submitting: true)) == nil)
    precondition((try? current.endpoint("share", submitting: true))?.lastPathComponent == "share")

    // An immutable published revision, including whitespace. No signing secrets or network dependency.
    let file = URL(fileURLWithPath: "Tools/Fixtures/legacy-linear.json")
    let data = try Data(contentsOf: file)
    let signature = "Gs4A2QNObP60BC5ay5fIkChchf+qnYe9ZtRjED4JctmU65rHSdIacNjPAktYC1QHo7Uj7cXi+e+Z1/Ah1Os+CA=="
    let source = ExtraSource.info("linear")!
    let pkg = try LocalConnector.package(data, use: .catalog)
    let entry = ExchangePackage(id: source.id, name: pkg.name, scope: pkg.scope, sha256: ExchangePackage.digest(data), signature: signature)
    let index = try ExchangePackage.index(JSONEncoder().encode([entry]))
    precondition(index.count == 1 && index[0].kitURL(in: previous) == nil)
    precondition((try? ExchangePackage.index(JSONEncoder().encode([entry, entry]))) == nil)
    var advertised = entry
    advertised.hasKit = true
    precondition(advertised.kitURL(in: previous) == previous.base.appendingPathComponent("packages/linear.zip"))
    advertised.hasKit = false
    precondition(advertised.kitURL(in: current) == nil)
    precondition((try? LocalConnector.parse(file)) == nil)
    precondition(!ExchangePackage.trusted(data, for: source, signature: signature))
    precondition(!ExchangePackage.trusted(data, for: source, signature: signature, market: current))
    precondition(!ExchangePackage.trusted(data, for: source, signature: nil, market: previous))
    precondition(!ExchangePackage.trusted(data, for: ExtraSource.info("slack")!, signature: signature, market: previous))
    precondition(!ExchangePackage.trusted(data + Data([32]), for: source, signature: signature, market: previous))
    let fresh = try Data(contentsOf: catalog.appendingPathComponent("linear.json"))
    precondition(!ExchangePackage.trusted(fresh, for: source, signature: nil, market: previous))
    let wrongHash = ExchangePackage(id: entry.id, name: pkg.name, scope: pkg.scope, sha256: ExchangePackage.digest(fresh), signature: signature)
    do {
        _ = try await wrongHash.importDefinition(data, into: hub, from: previous)
        preconditionFailure("a valid signature cannot replace the selected index digest")
    } catch LocalConnector.Problem.mismatch {}
    precondition(!source.installed(root))
    let item = try await entry.importDefinition(data, into: hub, from: previous)
    precondition(item.thirdParty && !item.connected && source.installed(root))
    let saved = try Data(contentsOf: source.file(root, "definition.json"))
    precondition(saved == data)
    defaults.set(current.rawValue, forKey: ConnectorMarket.preference)
    let reopened = ConnectorHub(defaults: defaults, root: root)
    await reopened.refreshAndWait()
    precondition(reopened.items.filter { $0.id == source.id && !$0.connected }.count == 1)
    for english in [false, true] {
        let text = source.guide(root, en: english)
        precondition(!text.contains(old) && text.contains(english ? "Oddot" : "奇异点"))
    }
    try Data("bad".utf8).write(to: source.file(root, "definition.sig"))
    precondition(!source.installed(root))

    // Community templates do not acquire a reader, records or a path by switching markets.
    let key = "community-" + String(repeating: "a", count: 24)
    let fields = ["format": previous.format, "id": "hub-" + key, "name": "Desk sample", "scope": "Local", "guide": "Guide", "agent": "Review"]
    let template = try JSONEncoder().encode(fields)
    let row = ExchangePackage(id: key, name: "Desk sample", scope: "Local", sha256: ExchangePackage.digest(template))
    let community = try await row.importDefinition(template, into: hub, from: previous)
    precondition(community.local != nil && community.local?.sourcePath == nil && !community.connected)
    do {
        _ = try await row.importDefinition(template, into: hub, from: current)
        preconditionFailure("a legacy template cannot cross into the current catalog")
    } catch LocalConnector.Problem.mismatch {}
    var invalid: [String: Any] = fields
    invalid["records"] = []
    let withRecords = try JSONSerialization.data(withJSONObject: invalid)
    precondition((try? LocalConnector.package(withRecords, use: .catalog)) == nil)
    print("PASS two catalog origins, read-only legacy access, signed imports, persisted verification and data-free templates")
}

private func checkWeChatGuideVersions(latest: WeChatPackage) throws {
    let legacy: [(String?, String)] = [
        ("../output/0.993/Oddot-WeChat.zip", PreviousWeChatPackageIndex.sha256),
        ("../output/0.994/Oddot-WeChat.zip", Released994WeChatPackageIndex.sha256),
        (ProcessInfo.processInfo.environment["ODDOT_WECHAT_PACKAGE_62658610"], GuidePack62658610Index.sha256),
    ]
    precondition(!WeChatPackage.approved(nil) && !WeChatPackage.approved(String(repeating: "0", count: 64)))
    precondition(WeChatPackage.approved(latest.digest))
    precondition(Set(legacy.map { $0.1 } + [latest.digest]).count == 4)
    for (path, digest) in legacy {
        precondition(WeChatPackage.approved(digest))
        guard let path, FileManager.default.fileExists(atPath: path) else { continue }
        let url = URL(fileURLWithPath: path)
        guard case .wechat(let package) = try LocalConnector.parse(url) else { preconditionFailure() }
        precondition(package.digest == digest)
        for name in ["zh-Hans-human.md", "zh-Hans-agent.md", "en-human.md", "en-agent.md"] {
            let doc = package.guide(name) ?? ""
            precondition(doc.hasPrefix("# ") && doc.hasSuffix("\n"))
            precondition(doc.contains(name.hasPrefix("en-") ? "## Permissions" : "## 需要的权限"))
        }
        print("WeChat guide compatibility passed", digest.prefix(8))
    }
    for name in ["zh-Hans-human.md", "en-human.md"] {
        let doc = latest.guide(name) ?? ""
        precondition(doc.contains("permission_denied") && doc.contains("example.chatlab.json"))
        precondition(doc.contains(name.hasPrefix("en-") ? "Start First Dream" : "开始首次 Dream"))
    }
}

@MainActor func checkLocalConnectors(
    at test: URL, archive: URL = URL(fileURLWithPath: "../connectors/packages/Oddot-WeChat.zip")
) throws {
    let root = test.appendingPathComponent("local-fixtures")
    let zh = "在 Oddot 中打开 Oddot Weather"
    let en = "Open Oddot Weather in Oddot"
    precondition(ExtraSource.catalogGuide(zh, agent: en, english: false) == "在奇异点中打开 Oddot Weather")
    precondition(ExtraSource.catalogGuide(zh, agent: en, english: true) == "Open Oddot Weather in Oddot")
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let pkg = root.appendingPathComponent("connector.json")
    let guide = root.appendingPathComponent("guide.md")
    func put(_ text: String, _ path: URL) throws { try text.write(to: path, atomically: true, encoding: .utf8) }
    try put(ConnectorImport.templateJSON, pkg)
    let now = Date()
    guard case .local(let card) = try LocalConnector.parse(pkg, now: now) else { preconditionFailure() }
    let entries = try card.records(at: pkg)
    precondition(card.info.enabled && card.count == 1 && entries.first?.title == "示例 · Sample")
    try card.save(root: root, adding: true)
    precondition((try? card.save(root: root, adding: true)) == nil)
    let restored = LocalConnector.list(root: root)
    precondition(restored.count == 1 && restored[0].id == card.id)
    let saved = root.appendingPathComponent("desktop/imports/" + card.id + ".json")
    let mode = try fm.attributesOfItem(atPath: saved.path)[.posixPermissions] as? Int
    let receipt = try String(contentsOf: saved, encoding: .utf8)
    precondition(mode == 0o600 && !receipt.contains("Replace this with a note"))
    let updates = ConnectorBridge.updates(restored.map(\.info), now: now.addingTimeInterval(1), root: root)
    precondition(updates.count == 1 && !updates[0].zh.contains("书摘"))
    try put(#"{"records":[{"title":"New","summary":"SECRET_LOCAL_DATA"}]}"#, pkg)
    let new = try card.records(at: pkg)
    precondition(new.first?.title == "New")
    for sample in [
        ConnectorImport.templateJSON.replacingOccurrences(of: "reading-log", with: "../../foo"),
        ConnectorImport.templateJSON.replacingOccurrences(of: "reading-log", with: "other-app"),
        ConnectorImport.templateJSON.replacingOccurrences(
            of: "\"records\":", with: "\"command\":\"file\", \"records\":"),
        #"{"records":[{"title":" ","summary": "Incomplete"}]}"#, "{}",
    ] {
        try put(sample, pkg)
        precondition((try? card.records(at: pkg)) == nil)
    }
    try put("# WeChat\n\nA different guide", guide)
    guard case .local(let collision) = try LocalConnector.parse(guide) else { preconditionFailure() }
    precondition((try? collision.save(root: root, adding: true)) == nil)
    try put("# Paper notes\n\nOnly a guide", guide)
    guard case .local(let draft) = try LocalConnector.parse(guide) else { preconditionFailure() }
    precondition(!draft.info.connected && draft.info.lastSync == nil)
    try put("# Notes\n\ntoken=abcdefghijklm", guide)
    precondition((try? LocalConnector.parse(guide)) == nil)
    try put(String(repeating: "a", count: 140000), guide)
    precondition((try? LocalConnector.parse(guide)) == nil)
    try put("# local-wx-reader\n\nwechat_core_health wx_mcp_stdio.sh", guide)
    guard case .local = try LocalConnector.parse(guide) else { preconditionFailure() }
    try put(#"{"mcpServers":{"local-wx-reader":{"command":"ignore-me"}}}"#, pkg)
    precondition((try? LocalConnector.parse(pkg)) == nil)
    let package = try WeChatPackage(archive)
    try checkWeChatGuideVersions(latest: package)
    try package.install(root: root)
    try card.forget(root: root)
    precondition(fm.fileExists(atPath: pkg.path) && LocalConnector.list(root: root).isEmpty)
    let wx = root.appendingPathComponent("wechat")
    try fm.createDirectory(at: wx, withIntermediateDirectories: true)
    let stamp = Int(now.timeIntervalSince1970)
    for ok in [true, false] {
        try put(
            #"{"ok":\#(ok),"last_ok":\#(stamp),"sessions":17,"messages":45}"#,
            wx.appendingPathComponent("status.json"))
        let hidden = ConnectorBridge.inspect(root: root, credential: { _ in false })
        precondition(!hidden.contains { $0.id == "wechat" })
        let src = ConnectorBridge.inspect(root: root, includeWeChat: true, credential: { _ in false }).first {
            $0.id == "wechat"
        }!
        let signal = ConnectorBridge.updates([src], now: now, root: root)
        precondition(src.enabled && !src.scheduled && src.issue == !ok && src.lastSync != nil)
        precondition(ok ? signal.first?.zh.contains("17") == true : signal.isEmpty)
    }
    print(
        "Import passed: receipt, privacy, refresh, invalid data, duplicate, limits, guides, removal and WeChat state")
}
