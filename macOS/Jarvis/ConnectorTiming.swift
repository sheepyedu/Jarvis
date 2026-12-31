import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An absent interval follows the product default, including on existing installations.
/// Explicit 0 (manual) and X's -1 (every visit) are durable user choices.
struct ConnectorTiming: Codable, Equatable, Sendable {
    static let defaultMinutes = 20
    var enabled = true
    var minutes: Int?
    var orcaLink: Bool?
    var savedMinutes: Int?
    var manualAt: Int?
    var file: String?
    static let path = "jarvis/timing-v1.json"
    static let cloud = Set(["gmail", "imap", "notion", "calendar", "zoom"])
    static let batch = Set([
        "usage", "messages", "whatsapp", "browser", "feishu", "github", "codex", "codex-remote", "orca", "antigravity", "claude",
    ])
    static func anyDue(_ ids: [String], root: URL, at date: Date) -> Bool {
        let names = ids.flatMap { $0 == "local_agents" ? ["claude", "orca", "antigravity"] : [$0] }
        let file = root.appendingPathComponent("jarvis/attempts-v1.json")
        guard names.allSatisfy({ batch.contains($0) || $0 == "calendar" || ConnectorAccount($0)?.batch == true }), let settings = try? load(root) else { return true }
        var marks = [String: Int]()
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? LocalConnector.read(file, max: 65536),
                let values = try? JSONDecoder().decode([String: Int].self, from: data)
            else { return true }
            marks = values
        }
        let now = Int(date.timeIntervalSince1970)
        return names.contains { id in
            let policy = settings[id] ?? ConnectorTiming()
            if id == "orca", policy.orcaLink != true { return false }
            let n = policy.minutes ?? defaultMinutes
            let last = max(marks[id] ?? 0, policy.manualAt ?? 0)
            return policy.enabled && n > 0 && (last > now + 60 || now - last >= 60 * n)
        }
    }
    static func load(_ root: URL) throws -> [String: Self] {
        let url = root.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let all = try JSONDecoder().decode([String: Self].self, from: LocalConnector.read(url, max: 1_048_576))
        for (id, rule) in all {
            if let saved = rule.savedMinutes, !(1...10080).contains(saved) { throw CocoaError(.fileReadCorruptFile) }
            if let value = rule.minutes, !(0...10080).contains(value) && !(id == "x" && value == -1) {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return all
    }
    static func save(_ all: [String: Self], root: URL) throws {
        let fm = FileManager.default
        let url = root.appendingPathComponent(path)
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let tmp = dir.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        let bytes = try JSONEncoder().encode(all)
        guard bytes.count <= 1_048_576,
            fm.createFile(atPath: tmp.path, contents: bytes, attributes: [.posixPermissions: 0o600]),
            rename(tmp.path, url.path) == 0
        else { throw CocoaError(.fileWriteUnknown) }
    }
}

extension ConnectorTiming {
    // Older CLI writers omitted enabled for a source that had only an interval.
    // Decode an absent key as enabled, while rejecting malformed values.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.contains(.enabled) ? try c.decode(Bool.self, forKey: .enabled) : true
        minutes = c.contains(.minutes) ? try c.decode(Int.self, forKey: .minutes) : nil
        savedMinutes = try c.decodeIfPresent(Int.self, forKey: .savedMinutes)
        orcaLink = try c.decodeIfPresent(Bool.self, forKey: .orcaLink)
        manualAt = try c.decodeIfPresent(Int.self, forKey: .manualAt)
        file = try c.decodeIfPresent(String.self, forKey: .file)
    }
}

extension ConnectorInfo {
    var intervalMinutes: Int { id == "x" ? 0 : timing.minutes ?? ConnectorTiming.defaultMinutes }
    var syncInterval: TimeInterval { Double(max(intervalMinutes, 0)) * 60 }

    // A chart or report imported without its original location is not a folder grant.
    var needsSyncLocation: Bool {
        guard connected else { return false }
        switch id {
        case "eml": return timing.file?.hasPrefix("/") != true
        case "tencent-meeting": return !localMeetingBound
        case "zoom": return zoomDays == nil && !localMeetingBound
        default: return false
        }
    }
    var timed: Bool {
        enabled && timing.enabled && intervalMinutes > 0 && !legacySchedule && !needsSyncLocation
    }
    // The cloud reader owns Zoom's account. A separately bound recording folder can
    // also be refreshed and uses its own successful sync time.
    var appRefreshable: Bool {
        guard timed, !scheduled else { return false }
        if id == "zoom" || id == "tencent-meeting" { return localMeetingBound }
        if ExtraSource.ids.contains(id) { return true }
        if id == "wechat" { return wechatPackage != nil }
        if let local { return local.sourcePath != nil }
        return id == "eml" || ConnectorTiming.batch.contains(provider)
    }
    func appRefreshDue(_ now: Date, previous: Date?) -> Bool {
        guard appRefreshable else { return false }
        let last = (id == "zoom" || id == "tencent-meeting") ? localMeetingSync : lastSync
        let manual = timing.manualAt.map { Date(timeIntervalSince1970: Double($0)) }
        return [last, manual, previous].compactMap { $0 }.allSatisfy {
            let elapsed = now.timeIntervalSince($0)
            return elapsed >= syncInterval || elapsed < -60
        }
    }

    func intervalTitle(_ english: Bool) -> String {
        if id=="x" {return english ? "Import ZIP" : "手动导入 ZIP"}
        let m = intervalMinutes
        if m < 0 { return english ? "On visit" : "浏览触发" }
        if m == 0 { return english ? "On demand" : "按需同步" }
        if m % 1440 == 0 { return english ? "Every \(m/1440)d" : "每 \(m/1440) 天" }
        if m % 60 == 0 { return english ? "Every \(m/60)h" : "每 \(m/60) 小时" }
        return english ? "Every \(m)m" : "每 \(m) 分钟"
    }
}

struct TimingControl: View {
    @EnvironmentObject var app: JarvisStore
    @ObservedObject var hub: ConnectorHub
    let item: ConnectorInfo
    @State private var custom = false
    @State private var input = ""
    private let options = [1, 5, 10, 15, 20, 30, 60, 120, 360, 720, 1440, 10080]
    private func change(_ minutes: Int) {
        guard minutes != item.intervalMinutes || item.timing.minutes == nil || item.needsSyncLocation else { return }
        var rule = item.timing
        if item.id == "eml" && minutes > 0 && rule.file == nil {
            let picker = NSOpenPanel()
            picker.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
            picker.message = app.t(
                "请重新选择原来导入的 EML 文件。不会扩大读取范围。", "Select the original EML file again. No other files will be included.")
            guard picker.runModal() == .OK, let url = picker.url else { return }
            rule.file = url.path
        }
        if item.intervalMinutes > 0 { rule.savedMinutes = item.intervalMinutes }
        rule.minutes = minutes
        if item.id == "x" { rule.manualAt = nil }
        if !hub.setTiming(item.id, rule) { app.flash(app.t("无法保存同步设置", "Could not save sync settings")) }
    }
    private var hint: String {
        if item.legacySchedule {
            return app.t("请先在「同步与权限」迁移旧计划。", "Migrate the legacy schedule in Sync & permissions first.")
        }
        if !item.selected { return app.t("已停用，保留上次设置和本地数据。", "Off. Settings and local data are preserved.") }
        if !item.connected { return app.t("完成连接后生效。", "Applies after connecting.") }
        if item.id=="x" {
            return app.t("需要更新时，在「设置连接」选择最新下载的 X 官方 ZIP 存档即可。", "To update, choose a fresh official X ZIP archive in Set up.")
        }
        if item.intervalMinutes == 0 {
            return app.t("只在你操作时同步。已同步内容仍可用于整理。", "Refresh only when requested. Existing data stays available.")
        }
        if item.needsSyncLocation {
            return item.id == "eml"
                ? app.t("点「导入 EML」重新选取原邮件，随后将按此间隔刷新。","Import the original EML file again to start scheduled refreshes.")
                : app.t("请在「设置连接」中确认录制目录。单独导入的报表保留在本机。","Confirm a recording folder in Set up. Imported reports stay on this Mac.")
        }
        if item.id == "eml" { return app.t("只重新读取同一个 EML 文件。", "Re-reads only the same EML file.") }
        if item.id == "wechat-export" {
            return app.t("Jarvis 运行时按此间隔自动重读所选桥接或导出文件，同步最新消息。", "Automatically re-reads your bridge or export file at this interval while Jarvis runs.")
        }
        if item.id == "wechat" {
            return app.t("按此间隔读取已配置的本地数据。", "Reads the configured local data at this interval.")
        }
        if item.scheduled && item.id != RecordingSync.id {
            return app.t("退出 Jarvis 后仍按此间隔刷新。", "Refreshes at this interval even after quitting Jarvis.")
        }
        return app.t("Jarvis 运行时自动刷新，唤醒后补一次。", "Runs while Jarvis is open. Missed runs are combined after wake.")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Label(app.t("同步方式", "Sync mode"), deskIcon: "clock.arrow.circlepath").deskFont(
                    .callout.weight(.medium))
                Spacer()
                if item.id=="x" {
                    Label(item.intervalTitle(app.english),deskIcon:"archivebox").foregroundStyle(.secondary)
                } else {
                Picker(
                    app.t("同步方式", "Sync mode"),
                    selection: Binding(
                        get: { min(item.intervalMinutes, 1) },
                        set: { n in change(n == 1 ? (item.timing.savedMinutes ?? ConnectorTiming.defaultMinutes) : n) })
                ) {
                    Text(app.t("按需同步", "On demand")).tag(0)
                    Text(app.t("定时同步", "Scheduled")).tag(1)
                }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("sync.mode." + item.id)
                .tourTarget(.manual, .interval, when:item.id == "codex")
                if item.intervalMinutes > 0 {
                    DeskMenu(indicator: true) {
                        ForEach(options, id: \.self) { m in
                            let label = title(m)
                            DeskMenuAction {
                                change(m)
                            } label: {
                                if item.intervalMinutes == m {
                                    Label(label, deskIcon: "checkmark")
                                } else {
                                    Text(label)
                                }
                            }
                        }
                        DeskMenuSeparator()
                        DeskMenuAction(app.t("自定义…", "Custom…")) {
                            input = String(item.intervalMinutes)
                            custom = true
                        }
                    } label: {
                        Text(item.intervalTitle(app.english))
                    }.frame(width: 138).accessibilityIdentifier("sync.interval." + item.id)
                }
                }
            }.disabled(item.legacySchedule)
            Text(hint).deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .deskAlert(app.t("自定义同步间隔", "Custom interval"), isPresented: $custom, input: (app.t("分钟", "Minutes"), $input)) {
            DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(app.t("保存", "Save"), isDefault: true, disabled: !(1...10080).contains(Int(input) ?? 0)) {
                if let m = Int(input), (1...10080).contains(m) { change(m) }
            }
        } message: {
            Text(app.t("请输入 1 至 10,080 之间的整数，单位为分钟。", "Enter a whole number of minutes from 1 to 10,080."))
        }
    }
    private func title(_ m: Int) -> String {
        var copy = item
        copy.timing.minutes = m
        return copy.intervalTitle(app.english)
    }
}

/// Additional jobs never take ownership of a job already registered with launchd.
@MainActor final class AdditionalRefresh {
    static let shared = AdditionalRefresh()
    private(set) var active = false
    func tick(hub: ConnectorHub, app: JarvisStore) async {
        guard !active, !hub.refreshing, hub.lastRefresh != nil, hub.busyID == nil else { return }
        active = true
        defer { active = false }
        let directory = hub.root.appendingPathComponent("jarvis")
        let url = directory.appendingPathComponent("app-attempts-v1.json")
        var attempts = (try? JSONDecoder().decode([String: Date].self, from: Data(contentsOf: url))) ?? [:]
        var changed = false
        for key in hub.items.map(\.id) {
            guard let item = hub.items.first(where: { $0.id == key }),
                item.appRefreshDue(Date(), previous: attempts[key]),
                hub.busyID == nil, !Task.isCancelled
            else { continue }
            if let source = ExtraSource.info(key) {
                _ = await SourceRefresh.shared.refresh(source,root:hub.root)
                changed=true
            } else if let local = item.local, let path = local.sourcePath {
                var row = local
                do {
                    let count = try await Task.detached(priority: .utility) {
                        try local.records(at: URL(fileURLWithPath: path)).count
                    }.value
                    row.synced = Date()
                    row.count = count
                    row.failed = false
                } catch { row.failed = true }
                guard hub.items.contains(where: { $0.id == key && $0.timed && $0.local?.sourcePath == path && $0.lastSync == item.lastSync }) else {
                    continue
                }
                try? hub.updateLocal(row)
            } else if key == "wechat" {
                guard item.wechatPackage != nil else { continue }
                hub.perform(.refresh([key, "sync"]), id: key, project: app.projectRoot, english: app.english)
            } else {
                let action: ConnectorAction
                if let slot = ConnectorAccount(key), ConnectorTiming.batch.contains(slot.provider) {
                    action = .refresh([slot.provider, "sync"])
                } else if ConnectorTiming.batch.contains(key) {
                    guard !DreamSyncRun.managed(key) else { continue }
                    action = .scheduled(key)
                } else if key == "zoom" || key == "tencent-meeting" {
                    guard let folder = item.recordingLocation else { continue }
                    if key == "zoom" {
                        action = .refresh(item.localZoomArguments(folder.url.path))
                    } else {
                        action = .refresh([key, "sync", "--folder", folder.url.path]
                            + (item.tencentCalendar ? ["--calendar"] : [])
                            + (item.tencentActivity ? ["--usage"] : []))
                    }
                } else if key == "eml", let file = item.timing.file {
                    action = .eml(URL(fileURLWithPath: file))
                } else {
                    continue
                }
                let project = app.projectRoot
                let success = await Task.detached(priority: .utility) { action.run(project: project, diagnose: key) }.value
                if !success { hub.noticeIssue(key, english: app.english) }
                changed = true
            }
            attempts[key] = Date()
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? JSONEncoder().encode(attempts).write(to: url, options: .atomic)
        }
        if changed { hub.refresh() }
    }
}
