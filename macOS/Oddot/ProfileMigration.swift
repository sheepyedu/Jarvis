import AppKit
import Darwin
import Foundation

/// The legacy profile is a read-only rollback copy. Never open its databases for
/// writing, move its files, inherit defaults or revive a job, device or access grant.
struct ProfileMigration {
    static let previousName = "Jarvis"
    private static let previousID = previousName.lowercased()
    private static let marker = ".profile-import-v1"
    private static let fm = FileManager.default
    private typealias Object = [String: Any]

    let source: URL
    let destination: URL
    init(parent: URL) {
        source = parent.appendingPathComponent(Self.previousName, isDirectory: true)
        destination = parent.appendingPathComponent("Oddot", isDirectory: true)
    }

    enum Issue: Error {
        case busy, conflict, unsafe, changed, invalidData
    }

    static func wasImported(_ home: URL) -> Bool {
        fm.fileExists(atPath: home.deletingLastPathComponent().appendingPathComponent(marker).path)
    }

    // Keep memory documents byte-for-byte. Revisions and undo records depend
    // on the original values of system source labels.
    static func sourceLabel(_ value: String) -> String {
        switch value {
        case previousName: return "Oddot"
        case previousName + " · To-do": return "Oddot · To-do"
        default: return value
        }
    }

    static func sourceID(_ value: String) -> String {
        switch value {
        case previousID: return "oddot"
        case previousID + "-pulse": return "oddot-pulse"
        default: return value
        }
    }

    @MainActor static func prepareForLaunch() -> Bool {
        let migration = ProfileMigration(parent: ConnectorBridge.home.deletingLastPathComponent())
        do {
            let imported = try migration.run {
                !NSRunningApplication.runningApplications(
                    withBundleIdentifier: "local." + previousID + ".desktop"
                ).isEmpty
            }
            if imported {
                _ = NSApplication.shared
                let t = OddotLanguage.text
                let alert = NSAlert()
                alert.messageText = t("本机资料已迁入奇异点", "Your local data is ready in Oddot")
                alert.informativeText = t(
                    "旧版资料保留在原处。请核对记忆、聊天和工作记录。偏好和侧边栏使用新版默认设置。请重新确认整理范围、授权连接器、配对设备，并按需启用定时任务。",
                    "The original files are unchanged. Check your memories, chats and Work history. Preferences and the sidebar use new defaults. Review Dreaming access, reauthorize connectors, pair devices and enable schedules as needed.")
                alert.addButton(withTitle: t("继续", "Continue"))
                alert.runModal()
            }
            return true
        } catch {
            _ = NSApplication.shared
            let t = OddotLanguage.text
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = t("本机资料尚未迁入", "Local data has not been imported")
            switch error {
            case Issue.busy, Issue.changed:
                alert.informativeText = t(
                    "旧版仍在运行或资料正在变动。请保存工作，退出旧版并暂停后台同步，然后重新打开奇异点。旧资料未被修改。",
                    "The previous app is running or data changed. Save your work, quit the previous app, pause sync and reopen Oddot. The original files are unchanged.")
            case Issue.conflict:
                alert.informativeText = t(
                    "新旧目录都已有资料，未覆盖任何文件。如需导入，请退出并先备份、移走新版资料目录。也可以只打开已有的新版资料。",
                    "Both profiles contain data. No files were overwritten. To import, quit and back up and move the new profile first. You can also open the existing Oddot profile.")
            default:
                alert.informativeText = t(
                    "无法完整复制或验证资料。旧资料未被修改。请检查磁盘空间、文件权限及旧版存储状态，处理后重新打开奇异点。",
                    "Copy or validation failed. The original files are unchanged. Check free space, file permissions and storage in the previous app, then reopen Oddot.")
            }
            alert.addButton(withTitle: t("退出", "Quit"))
            if case Issue.conflict = error {
                alert.addButton(withTitle: t("仅打开新版资料", "Open existing Oddot data only"))
            }
            return alert.runModal() == .alertSecondButtonReturn
        }
    }

    /// No profile is published until both the read-back and the second source
    /// inventory pass. An interrupted import never looks like a new empty account.
    @MainActor @discardableResult
    func run(isBusy: () -> Bool = { false }) throws -> Bool {
        let fm = Self.fm
        if let existing = try Stamp(destination) {
            guard existing.directory else { throw Issue.unsafe }
            if let done = try Stamp(destination.appendingPathComponent(Self.marker)) {
                guard done.regular else { throw Issue.unsafe }
                return false
            }
        }
        guard let root = try Stamp(source) else { return false }
        guard root.directory, root.uid == geteuid() else { throw Issue.unsafe }
        guard !isBusy() else { throw Issue.busy }
        let before = try inventory()
        guard !before.isEmpty else { return false }
        if let current = try Stamp(destination) {
            guard current.uid == geteuid() else { throw Issue.unsafe }
            guard try fm.contentsOfDirectory(atPath: destination.path).isEmpty else { throw Issue.conflict }
        }
        let stage = destination.deletingLastPathComponent()
            .appendingPathComponent(".oddot-import-" + UUID().uuidString, isDirectory: true)
        guard mkdir(stage.path, 0o700) == 0 else { throw POSIXError(.EIO) }
        defer { try? fm.removeItem(at: stage) }
        for path in before.keys.sorted() {
            let from = source.appendingPathComponent(path)
            let target = stage.appendingPathComponent(mapped(path))
            guard let original = before[path], try Stamp(from) == original else { throw Issue.changed }
            if original.directory {
                guard mkdir(target.path, 0o700) == 0 else { throw Issue.unsafe }
            } else if original.link {
                // A developer workspace can contain relative links (e.g. node_modules).
                // Recreate the link itself, never walk through it or alias the old profile.
                let link = try fm.destinationOfSymbolicLink(atPath: from.path)
                let workspace = source.appendingPathComponent("Workspace").resolvingSymlinksInPath().path
                let resolved = from.deletingLastPathComponent().appendingPathComponent(link)
                    .resolvingSymlinksInPath().standardizedFileURL.path
                guard !link.hasPrefix("/"), resolved.hasPrefix(workspace + "/") else { throw Issue.unsafe }
                try fm.createSymbolicLink(atPath: target.path, withDestinationPath: link)
            } else {
                try fm.copyItem(at: from, to: target)
                guard let copy = try Stamp(target), copy.regular, original.size == copy.size,
                      fm.contentsEqual(atPath: from.path, andPath: target.path) else { throw Issue.changed }
            }
        }
        let home = stage.appendingPathComponent("desktop")
        // Complete a crash-interrupted memory/desk/history change only in the clone.
        try DreamTransaction.recover(home: home)
        try migrateDocuments(in: stage)
        try validate(home)
        guard !isBusy(), try Stamp(source) == root, try inventory() == before else { throw Issue.changed }
        try Data("1\n".utf8).write(to: stage.appendingPathComponent(Self.marker), options: .withoutOverwriting)
        // A helper may have made an empty directory. rmdir cannot remove a
        // non-empty directory, and RENAME_EXCL also protects a concurrent launch.
        if rmdir(destination.path) != 0 && errno != ENOENT { throw Issue.conflict }
        guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw Issue.conflict }
        return true
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let uid: uid_t
        let mode: mode_t
        let size: off_t
        let seconds, nanos: Int
        var directory: Bool { mode & S_IFMT == S_IFDIR }
        var regular: Bool { mode & S_IFMT == S_IFREG }
        var link: Bool { mode & S_IFMT == S_IFLNK }

        init?(_ url: URL) throws {
            var info = stat()
            if lstat(url.path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw Issue.unsafe
            }
            device = info.st_dev
            inode = info.st_ino
            uid = info.st_uid
            mode = info.st_mode
            size = info.st_size
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    private func mapped(_ path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 1)
        return ([Self.sourceID(String(parts[0]))] + parts.dropFirst().map(String.init)).joined(separator: "/")
    }

    /// Keep local history and the data files of known sources. A new install
    /// must not inherit an SSH daemon, pairing keys, helper programs or tokens.
    private func inventory() throws -> [String: Stamp] {
        var result = [String: Stamp]()
        let catalogs = ConnectorInfo.managedSources.union(ExtraSource.ids)
            .union(["connectors", "Accounts", "local_agents", "wechat"])
        func visit(_ folder: URL, _ prefix: String) throws {
            for url in try Self.fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                let name = url.lastPathComponent
                let path = prefix.isEmpty ? name : prefix + "/" + name
                let root = String(path.prefix { $0 != "/" })
                let dataSource = catalogs.contains(Self.sourceID(root))
                switch root {
                case "desktop":
                    if ["desktop/runtime-v1", "desktop/work-handoffs", "desktop/assistant-turns",
                        "desktop/packages"].contains(path) || path.hasPrefix("desktop/update-") { continue }
                case "memory", "Workspace", "Transcripts": break
                case "dreaming":
                    if ["dreaming/tickets", "dreaming/setup-v1.json", "dreaming/paused"].contains(path) { continue }
                case "remote": if path != root && path != "remote/hosts-v1.json" { continue }
                case "watch": if path != root && path != "watch/applied-ops-v1.json" { continue }
                default:
                    guard dataSource, !["authorization", "venv", ".venv", "node_modules",
                        "credentials", "tokens", "gh", "connections"].contains(name) else { continue }
                }
                guard let stamp = try Stamp(url) else { throw Issue.changed }
                if dataSource && !stamp.directory {
                    guard name.range(of: #"\.(sqlite3?|db)(-wal|-journal)?$"#, options: .regularExpression) != nil ||
                          ["paused", "disabled", "receipt.json", "status.json"].contains(name) else { continue }
                }
                if name.hasSuffix(".sqlite3-shm") && root != "Workspace" { continue }
                guard stamp.directory || stamp.regular || (root == "Workspace" && !prefix.isEmpty && stamp.link)
                else { throw Issue.unsafe }
                result[path] = stamp
                if stamp.directory { try visit(url, path) }
            }
        }
        try visit(source, "")
        return result
    }
}

private extension ProfileMigration {
    // Only typed file locations rooted in the former profile are rebased. Never
    // search/replace arbitrary JSON strings (the product name may be user data).
    func rebase(_ url: URL) -> URL {
        guard url.isFileURL, url.host?.isEmpty != false else { return url }
        let path = url.standardizedFileURL.path
        let prefix = source.standardizedFileURL.path
        if path == prefix { return destination }
        guard path.hasPrefix(prefix + "/") else { return url }
        return destination.appendingPathComponent(mapped(String(path.dropFirst(prefix.count + 1))),
                                                  isDirectory: url.hasDirectoryPath)
    }

    private func rebase(_ row: inout Object, key: String) {
        if let raw = row[key] as? String, let url = URL(string: raw) {
            row[key] = rebase(url).absoluteString
        }
    }

    func read<T: Decodable>(_ type: T.Type, at path: URL) throws -> T {
        guard try Stamp(path)?.regular == true else { throw Issue.invalidData }
        return try JSONDecoder().decode(type, from: Data(contentsOf: path))
    }

    // Preserve fields added by newer clients when repairing the few keys whose
    // serialized representations depend on a path or the product identifier.
    func edit<T>(at url: URL, as: T.Type, _ update: (inout T) throws -> Void) throws {
        guard let file = try Stamp(url) else { return }
        guard file.regular, var value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? T else {
            throw Issue.invalidData
        }
        try update(&value)
        let bytes = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        try bytes.write(to: url, options: .atomic)
        try Self.fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func migrateDocuments(in stage: URL) throws {
        let home = stage.appendingPathComponent("desktop")
        let origin = WorkLaunch.profileID(source.appendingPathComponent("desktop"))
        let current = WorkLaunch.profileID(destination.appendingPathComponent("desktop"))
        let desk = home.appendingPathComponent("desk-v1.json")
        if try Stamp(desk) != nil {
            let before = try read(PersonalDesk.self, at: desk)
            if before.dispatchReceipts != nil || before.tracking != nil {
                try edit(at: desk, as: Object.self) { value in
                    if var tracking = value["tracking"] as? Object {
                        // Processed/rejected task IDs are history. Source selection is a preference.
                        tracking["policy"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TrackingPolicy()))
                        value["tracking"] = tracking
                    }
                    guard before.dispatchReceipts != nil else { return }
                    guard var receipts = value["dispatchReceipts"] as? [Object] else { throw Issue.invalidData }
                    for i in receipts.indices where receipts[i]["profile"] as? String == origin {
                        receipts[i]["profile"] = current
                        rebase(&receipts[i], key: "directory")
                    }
                    value["dispatchReceipts"] = receipts
                }
            }
            let after = try read(PersonalDesk.self, at: desk)
            guard before.chats.map(\.id) == after.chats.map(\.id),
                  before.todos == after.todos, before.notes == after.notes, before.taskPairs == after.taskPairs,
                  before.tracking?.processed == after.tracking?.processed,
                  before.tracking?.removed == after.tracking?.removed,
                  before.dispatchReceipts?.map(\.id) == after.dispatchReceipts?.map(\.id) else { throw Issue.invalidData }
        }

        let dream = try DreamHistory.read(home)
        if dream.intervalMinutes != nil || dream.manualAnchor != nil {
            try edit(at: DreamHistory.file(home), as: Object.self) { history in
                history.removeValue(forKey: "manualAnchor")
                history.removeValue(forKey: "intervalMinutes")
            }
        }

        let history = home.appendingPathComponent("work-history-v1")
        let index = history.appendingPathComponent("index.json")
        try edit(at: index, as: [Object].self) { rows in
            for i in rows.indices {
                if let flag = rows[i].removeValue(forKey: "from" + Self.previousName) {
                    rows[i]["fromOddot"] = flag
                }
                rebase(&rows[i], key: "folder")
            }
        }
        if try Stamp(history) != nil {
            var sessions = Set<UUID>()
            for path in try Self.fm.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)
                where path.pathExtension == "json" && path.lastPathComponent != "index.json" {
                guard let id = UUID(uuidString: path.deletingPathExtension().lastPathComponent) else { continue }
                try edit(at: path, as: Object.self) { snapshot in
                    rebase(&snapshot, key: "folder")
                    // Grants are bound to the old identity. Keep transcripts, but
                    // don't reuse hidden model context or a previous execution grant.
                    if var turn = snapshot["current"] as? Object {
                        turn.removeValue(forKey: "grant")
                        turn["context"] = [String]()
                        snapshot["current"] = turn
                    }
                }
                let saved = try read(WorkSession.UpdateSnapshot.self, at: path)
                guard saved.current.address == id, sessions.insert(id).inserted else { throw Issue.invalidData }
            }
            if try Stamp(index) != nil {
                let items = try read([WorkRecent].self, at: index)
                guard Set(items.map(\.id)).count == items.count,
                      items.allSatisfy({ $0.desktop != nil || sessions.contains($0.id) }) else { throw Issue.invalidData }
            } else if !sessions.isEmpty { throw Issue.invalidData }
        }

        // A schedule must be enabled again explicitly after changed permissions.
        let jobs = home.appendingPathComponent("todo-schedules-v1.json")
        try edit(at: jobs, as: [Object].self) { rows in
            for i in rows.indices {
                rows[i]["enabled"] = false
                if rows[i]["running"] as? Bool == true {
                    rows[i]["running"] = false
                    rows[i]["failed"] = true
                }
                if var target = rows[i]["work"] as? Object {
                    rebase(&target, key: "folder")
                    rows[i]["work"] = target
                }
            }
        }
        if try Stamp(jobs) != nil {
            let schedules = try read([TodoSchedule].self, at: jobs)
            guard !schedules.contains(where: { $0.enabled || $0.running }) else { throw Issue.invalidData }
        }
        let hosts = stage.appendingPathComponent("remote/hosts-v1.json")
        try edit(at: hosts, as: [Object].self) { rows in
            for i in rows.indices {
                rows[i]["sshEnabled"] = false
                rows[i]["syncRemoteCodex"] = false
            }
        }
        if try Stamp(hosts) != nil {
            let records = try read([RemoteServerProfile].self, at: hosts)
            guard records.allSatisfy({ $0.valid && !$0.sshEnabled && !$0.syncRemoteCodex }) else { throw Issue.invalidData }
        }
        let imports = home.appendingPathComponent("imports")
        if try Stamp(imports) != nil {
            for url in try Self.fm.contentsOfDirectory(at: imports, includingPropertiesForKeys: nil)
                where url.pathExtension == "json" {
                try edit(at: url, as: Object.self) { row in
                    if let path = row["sourcePath"] as? String, path.hasPrefix("/") {
                        row["sourcePath"] = rebase(URL(fileURLWithPath: path)).path
                    }
                }
            }
        }
    }

    @MainActor func validate(_ home: URL) throws {
        let memory = MemoryStore(folder: home.deletingLastPathComponent().appendingPathComponent("memory"))
        guard !memory.error, memory.matchesSavedLibrary(), !DreamTransaction.hasPending(home: home),
              !MemoryChatSession(home: home).blocked else { throw Issue.invalidData }
        _ = try DreamHistory.read(home)
        _ = try TodoChatHistory.read(home.appendingPathComponent("todo-chat-v1.json"))
        let briefs = home.appendingPathComponent("briefings-v1")
        if try Stamp(briefs) != nil {
            for url in try Self.fm.contentsOfDirectory(at: briefs, includingPropertiesForKeys: nil)
                where url.pathExtension == "json" {
                _ = try read(BriefingPage.self, at: url)
            }
        }
    }
}
