import AppKit
import Security

/// Launch only the separate, fixed-purpose refresh app. It never receives a keyword or file path.
/// The status receipt must be replaced by this run, even if both syncs fall in the same second.
enum WeChatRefresh {
    static let helper = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Applications/Jarvis WeChat.app")
    static var installed: Bool { FileManager.default.fileExists(atPath: helper.path) }
    static let identifier = "local.jarvis.wechat.reader"
    @MainActor private static var running = false

    private static func valid() -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard helper.resolvingSymlinksInPath().path == helper.path,
            SecStaticCodeCreateWithPath(helper as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString("identifier \"\(identifier)\"" as CFString, [], &requirement)
                == errSecSuccess,
            let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private static func stamp(_ path: URL) -> String? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: path.path),
            let number = values[.systemFileNumber] as? NSNumber,
            let date = values[.modificationDate] as? Date
        else { return nil }
        return number.stringValue + "-" + String(date.timeIntervalSinceReferenceDate)
    }

    @MainActor static func sync() async throws {
        guard !running else { throw WeChatQuery.Failure.busy }
        running = true
        defer { running = false }
        guard await Task.detached(priority: .userInitiated, operation: { valid() }).value else {
            throw WeChatQuery.Failure.unsafe_reader
        }
        try Task.checkCancellation()
        let status = ConnectorBridge.home.appendingPathComponent("wechat/status.json")
        let previous = stamp(status)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        let start = Date()
        let instance = try await NSWorkspace.shared.openApplication(at: helper, configuration: config)
        let deadline = ContinuousClock.now + .seconds(75)
        while !instance.isTerminated {
            guard ContinuousClock.now < deadline else { throw WeChatQuery.Failure.timeout }
            try await Task.sleep(for: .milliseconds(110))
        }
        try Task.checkCancellation()
        let data = ConnectorBridge.statusFile(status)
        guard let current = stamp(status), current != previous else { throw WeChatQuery.Failure.unavailable }
        guard data["ok"] as? Bool == true,
            let sync = ConnectorBridge.timestamp(data["last_ok"]), sync >= start.addingTimeInterval(-1)
        else {
            throw WeChatQuery.Failure(rawValue: data["error"] as? String ?? "") ?? .sync_failed
        }
    }
}
