import Foundation

private func checkWeChatGuideVersions(latest: WeChatPackage) throws {
    let legacy: [(String?, String)] = [
        ("../output/0.993/Jarvis-WeChat.zip", PreviousWeChatPackageIndex.sha256),
        ("../output/0.994/Jarvis-WeChat.zip", Released994WeChatPackageIndex.sha256),
        (ProcessInfo.processInfo.environment["JARVIS_WECHAT_PACKAGE_62658610"], GuidePack62658610Index.sha256),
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
    at test: URL, archive: URL = URL(fileURLWithPath: "../connectors/packages/Jarvis-WeChat.zip")
) throws {
    let root = test.appendingPathComponent("local-fixtures")
    let zh = "在 Jarvis 中打开 Jarvis Weather"
    let en = "Open Jarvis Weather in Jarvis"
    precondition(ExtraSource.catalogGuide(zh, agent: en, english: false) == "在奇异点中打开 Jarvis Weather")
    precondition(ExtraSource.catalogGuide(zh, agent: en, english: true) == "Open Jarvis Weather in Oddot")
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
