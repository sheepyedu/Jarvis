import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation

/// The desktop only coordinates. The old executable independently authenticates
/// and stages the package, then waits for an explicit handoff and the old PID.
@MainActor final class AppUpdater: ObservableObject {
    enum State { case idle, checking, current, available, downloading, waiting, installing, failed }
    static let shared = AppUpdater()
    static let interval: TimeInterval = 4 * 3600
    private static let preference = "jarvis.update.automatic.v1"
    private static let blocked = "jarvis.update.failedBuild.v1"
    @Published private(set) var state: State = .idle
    @Published private(set) var offer: ReleaseOffer?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var detail: String?
    @Published private(set) var fraction = 0.0
    private var checkAfter = Date.distantPast
    private var failures = 0
    static func retryDelay(_ failures: Int) -> TimeInterval {
        switch failures {
        case 1: return 300
        case 2: return 900
        case 3: return 3600
        default: return interval
        }
    }
    static func autoInstall(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preference) == nil || defaults.bool(forKey: preference)
    }
    @Published var automatic = AppUpdater.autoInstall(.standard) {
        didSet {
            UserDefaults.standard.set(automatic, forKey: Self.preference)
            if automatic, state == .available, offer?.build != UserDefaults.standard.integer(forKey: Self.blocked) {
                download(automatic: true)
            }
        }
    }
    private weak var app: JarvisStore?
    private weak var demo: DemoSession?
    private var timer: Task<Void, Never>?
    private var operation: Task<Void, Never>?

    static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--install-update" else { return }
        do {
            guard args.count == 6, let ticket = UUID(uuidString: args[2]),
                let cacheID = UUID(uuidString: args[3]), let build = Int(args[4]), build > 0,
                Bundle.main.bundleURL.path == UpdateInstall.target.path,
                let parent = NSRunningApplication(processIdentifier: getppid()),
                parent.bundleURL?.path == UpdateInstall.target.path,
                parent.bundleIdentifier == ReleaseFeed.bundleID
            else { exit(64) }
            let install = UpdateInstall(ticket: ticket, cacheID: cacheID, build: build)
            try install.run(parent: parent.processIdentifier, expectedHash: args[5])
            exit(0)
        } catch { exit(1) }
    }

    func start(app: JarvisStore, demo: DemoSession? = nil) {
        guard timer == nil else { return }
        self.app = app
        self.demo = demo
        #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
            if CommandLine.arguments.dropFirst().first == "--jarvis-update-resume" {
                do { try resume(app) } catch {
                    // Do not acknowledge an incomplete startup. The helper will
                    // restore the previous signed bundle and the same snapshot.
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                    return
                }
            }
            check()
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    // Compare wall time again after system sleep. No request before the deadline.
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    guard let self else { return }
                    if Date() >= self.checkAfter { self.check() }
                }
            }
        #endif
    }

    static func checkFailure(_ error:Error, english:Bool) -> String {
        func t(_ zh:String,_ en:String) -> String {english ? en:zh}
        let reason:String
        switch error {
        case ReleaseFeed.ResponseIssue.http(let status):
            reason = t("更新服务器返回 HTTP \(status)。","The update server returned HTTP \(status).")
        case ReleaseFeed.ResponseIssue.unexpectedResponse:
            reason = t("更新服务器的响应格式不符合要求。","The update server returned an unexpected response.")
        case ReleaseFeed.Failure.invalidSource:
            reason = t("更新地址无效。","The update address is invalid.")
        case ReleaseFeed.Failure.badSignature, ReleaseFeed.Failure.invalidManifest, ReleaseFeed.Failure.sizeLimit:
            reason = t("更新清单未通过校验，已停止本次更新。","The update manifest failed verification. No update was applied.")
        case ReleaseFeed.Failure.invalidApp, ReleaseFeed.Failure.invalidFile:
            reason = t("无法读取本机应用或更新文件。请检查安装位置。","Cannot read this installation or update file. Check the app location.")
        case let e as URLError:
            switch e.code {
            case .timedOut: reason = t("连接更新服务器超时。","The update server timed out.")
            case .notConnectedToInternet, .networkConnectionLost: reason = t("网络已断开，请检查连接。","The network is offline or disconnected.")
            case .cannotFindHost, .dnsLookupFailed: reason = t("无法解析更新服务器地址。","Cannot resolve the update server address.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                reason = t("无法验证更新服务器的安全连接。","Cannot verify the secure connection to the update server.")
            default: reason = t("连接更新服务器失败（\(e.code.rawValue)）。","Cannot reach the update server (\(e.code.rawValue)).")
            }
        default: reason = t("未能完整读取更新清单。","Could not read the complete update manifest.")
        }
        return reason + t(" MemoraX Work 将自动重试。"," MemoraX Work will retry automatically.")
    }

    func check() {
        guard operation == nil, let app else { return }
        state = .checking
        detail = nil
        offer = nil
        operation = Task {
            do {
                let available = try await ReleaseFeed.check()
                lastChecked = Date()
                if available == nil || !automatic { failures = 0 }
                checkAfter = Date().addingTimeInterval(Self.interval)
                offer = available
                state = available == nil ? .current : .available
                operation = nil
                if let available, available.build == UserDefaults.standard.integer(forKey: Self.blocked) {
                    detail = app.t(
                        "此版本上次启动失败。已恢复旧版，可手动重试。", "The previous version was restored. Retry this build manually.")
                } else if automatic && available != nil {
                    download(automatic: true)
                }
            } catch {
                operation = nil
                state = .failed
                failures = min(4, failures + 1)
                checkAfter = Date().addingTimeInterval(Self.retryDelay(failures))
                lastChecked = Date()
                detail = Self.checkFailure(error,english:app.english)
            }
        }
    }

    func download() { download(automatic: false) }

    private func download(automatic requestedAutomatically: Bool) {
        guard let app, let offer, operation == nil else { return }
        guard Bundle.main.bundleURL.path == UpdateInstall.target.path, UpdateInstall.writableLocation else {
            state = .failed
            detail = app.t(
                "请将 MemoraX Work 放进个人应用程序目录 ~/Applications 后重新打开，或在可写的 /Applications 中使用。",
                "Move MemoraX Work to ~/Applications or a writable /Applications folder and reopen it.")
            return
        }
        fraction = 0
        state = .downloading
        detail = nil
        operation = Task { [self] in
            defer { operation = nil }
            do {
                let zip = try await ReleaseFeed.download(
                    offer,
                    progress: { [self] value in
                        Task { @MainActor in
                            guard self.state == .downloading, self.offer?.build == offer.build else { return }
                            self.fraction = max(self.fraction, value)
                        }
                    })
                fraction = 1
                failures = 0
                guard let id = UUID(uuidString: zip.deletingLastPathComponent().lastPathComponent) else {
                    throw UpdateInstall.Failure.invalid
                }
                let install = UpdateInstall(ticket: UUID(), cacheID: id, build: offer.build)
                guard zip.path == install.archive.path else { throw UpdateInstall.Failure.invalid }
                defer { install.discardCache() }
                try await waitForIdle(app, automatic: requestedAutomatically)
                state = .installing
                let child = Process()
                let input = Pipe()
                let output = Pipe()
                child.executableURL = UpdateInstall.executable(UpdateInstall.target)
                child.arguments = [
                    "--install-update", install.ticket.uuidString, id.uuidString, String(offer.build), offer.sha256,
                ]
                child.standardInput = input
                child.standardOutput = output
                child.standardError = FileHandle.nullDevice
                try child.run()
                defer { try? input.fileHandleForWriting.close() }
                let ready = try await Task.detached {
                    try output.fileHandleForReading.read(upToCount: 1)
                }.value
                guard ready == Data([1]), child.isRunning else { throw UpdateInstall.Failure.invalid }
                try await waitForIdle(app, automatic: requestedAutomatically)
                guard child.isRunning else { throw UpdateInstall.Failure.invalid }
                // No await between the final idle check, durable snapshot and termination.
                state = .installing
                let snapshot = try UpdateHandoff.capture(
                    app, ticket: install.ticket, build: offer.build)
                defer { try? FileManager.default.removeItem(at: snapshot) }
                try input.fileHandleForWriting.write(contentsOf: Data((install.ticket.uuidString + "\n").utf8))
                NSApp.terminate(nil)
                // AppKit may defer termination. Keep the snapshot available until
                // either this process exits or the helper abandons the handoff.
                while child.isRunning { try await Task.sleep(for: .milliseconds(250)) }
                throw UpdateInstall.Failure.busy
            } catch is CancellationError {
                state = .available
                detail = nil
            } catch {
                if state == .downloading, requestedAutomatically {
                    failures = min(4, failures + 1)
                    checkAfter = Date().addingTimeInterval(Self.retryDelay(failures))
                }
                state = .failed
                detail = app.t(
                    "未能完成更新，当前版本仍可用。请检查更新包与应用目录后重试。",
                    "Update could not finish. Check the package and application folder, then retry.")
            }
        }
    }

    func closeForUpdate() {
        guard let app, state == .waiting else { return }
        detail = waitingReason(app)
    }

    private func waitForIdle(_ app: JarvisStore, automatic requested: Bool) async throws {
        while true {
            try Task.checkCancellation()
            if requested && !automatic { throw CancellationError() }
            guard let reason = waitingReason(app) else {
                detail = nil
                return
            }
            state = .waiting
            detail = reason
            try await Task.sleep(for: .seconds(2))
        }
    }

    static func hasDraft(_ app: JarvisStore) -> Bool {
        !app.draft.isEmpty || !app.followUps.isEmpty || !app.chatInput.files.isEmpty
            || app.chatInput.pendingTransfers > 0 || !app.inputDrafts.isEmpty
            || !app.unsentChats.isEmpty
            || app.editTodo != nil
            || app.loadedMemoryChat?.hasDraft == true
    }

    func waitingReason(_ app: JarvisStore) -> String? {
        // Only the personal desk can be restored after an update.
        if let demo, demo.desk(app) !== app {
            return app.t("退出演示版后将继续安装。", "Installation will resume after you exit demo mode.")
        }
        if app.storageProblem || app.assistantLibrary?.error == true {
            return app.t("请先解决本地存储错误。", "Resolve the local storage error first.")
        }
        if Self.hasDraft(app)
            || NSApp.windows.contains(where: { window in
                guard window.isVisible, let editor = window.firstResponder as? NSTextView else { return false }
                return editor.isEditable && !editor.string.isEmpty
            })
        {
            return app.t("请先保存或发送正在编辑的内容。", "Save or send your unfinished edits first.")
        }
        if app.showSettings || app.showLogin || app.showSearch || app.editSidebar || NSApp.modalWindow != nil
            || NSApp.windows.contains(where: { $0.attachedSheet != nil || ($0.isVisible && ($0.isSheet || $0 is DeskPanelWindow)) })
        {
            return app.t("请关闭设置和对话框，空闲后会自动安装。", "Close settings and dialogs. Installation will resume automatically.")
        }
        if app.hasPendingChats || app.agentHub.busy || app.voice.active || app.voice.finishingInChat
            || app.voice.agentCallbacks.hasPending
            || app.loadedMemoryChat?.busy == true
            || DreamRuntime.shared.running != nil
            || DreamingEngine.shared.job != nil || !BriefingStore.shared.running.isEmpty
            || app.planner.composing || app.planner.jobs.contains(where: { $0.work == nil && $0.running })
            || !SourceRefresh.shared.active.isEmpty || ConnectorHub.shared.refreshing
            || ConnectorHub.shared.busyID != nil || DreamSync.shared.active || RecordingSync.shared.busy
            || AdditionalRefresh.shared.active
        {
            return app.t("等待当前对话、任务和同步完成。", "Waiting for chats, tasks and sync to finish.")
        }
        return nil
    }

    private func resume(_ app: JarvisStore) throws {
        let args = CommandLine.arguments
        guard args.count == 3, let ticket = UUID(uuidString: args[2]),
            Bundle.main.bundleURL.path == UpdateInstall.target.path,
            !app.storageProblem, app.assistantLibrary?.error == false
        else { throw UpdateInstall.Failure.invalid }
        let build = try UpdateHandoff.restore(app, ticket: ticket)
        let actual = try ReleaseFeed.identity(UpdateInstall.target).build
        UserDefaults.standard.set(actual == build ? 0 : build, forKey: Self.blocked)
        let marker = UpdateInstall.acknowledgement(under: UpdateInstall.applications, ticket: ticket, pid: getpid())
        try UpdateInstall.writePrivate(Data(ticket.uuidString.utf8), to: marker)
    }
}

/// One-use, bounded state handoff. Application data, original sources, connector
/// configurations and credentials are never part of the replaceable bundle.
struct UpdateHandoff: Codable {
    let ticket: UUID
    let build: Int
    let section: String
    let mode: String
    let chat: UUID?
    let chosen: [UUID]
    var dreamDay: Date? = nil

    static func url(_ home: URL, _ ticket: UUID) -> URL {
        home.appendingPathComponent("update-" + ticket.uuidString + ".json")
    }

    @MainActor static func capture(_ app: JarvisStore, ticket: UUID, build: Int) throws -> URL {
        guard !AppUpdater.hasDraft(app), !app.storageProblem, !app.hasPendingChats, !app.agentHub.busy,
              !app.voice.active, !app.voice.finishingInChat, !app.voice.agentCallbacks.hasPending,
              app.loadedMemoryChat?.busy != true
        else {
            throw UpdateInstall.Failure.busy
        }
        let state = UpdateHandoff(
            ticket: ticket, build: build, section: app.section.rawValue,
            mode: app.mode.rawValue, chat: app.chatID, chosen: app.chosen,
            dreamDay: app.dreamDay)
        let bytes = try JSONEncoder().encode(state)
        guard bytes.count <= 128 * 1024 * 1024 else { throw UpdateInstall.Failure.busy }
        try FileManager.default.createDirectory(
            at: app.home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = url(app.home, ticket)
        try UpdateInstall.writePrivate(bytes, to: file)
        return file
    }

    @MainActor static func restore(_ app: JarvisStore, ticket: UUID) throws -> Int {
        let bytes = try ReleaseFeed.read(url(app.home, ticket), limit: 128 * 1024 * 1024)
        let state = try JSONDecoder().decode(Self.self, from: bytes)
        // Older builds may hand off from Review. Rejecting that known route
        // would roll back a successful update before the new app can acknowledge it.
        let retiredReview = state.mode == "review"
        guard state.ticket == ticket, let mode = DeskMode(rawValue: retiredReview ? "chat" : state.mode),
            let section = SectionID(rawValue: state.section == "work" ? "jarvis" : state.section)
        else { throw UpdateInstall.Failure.invalid }
        app.section = retiredReview && section == .jarvis ? .memory : section
        app.mode = mode
        app.dreamDay = state.dreamDay ?? app.dreamDay
        app.chatID = state.chat
        app.chosen = state.chosen
        return state.build
    }
}

/// Installation paths are derived from two UUIDs and a signed numeric build.
/// No caller-provided file path or command is accepted by the helper.
struct UpdateInstall {
    enum Failure: Error { case invalid, busy, notReady, rollbackFailed }
    static var applications: URL {
        if Bundle.main.bundleURL.path == "/Applications/" + ReleaseFeed.appName {
            return URL(fileURLWithPath: "/Applications", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    }
    static var writableLocation: Bool {
        (try? validParent(applications)) == true && (try? ownedDirectory(target)) == true
    }
    static func validParent(_ base: URL) throws -> Bool {
        guard FileManager.default.isWritableFile(atPath: base.path), base.resolvingSymlinksInPath().path == base.path
        else { return false }
        if base.path == "/Applications" {
            var s = stat()
            return lstat(base.path, &s) == 0 && s.st_uid == 0 && (s.st_mode & S_IFMT) == S_IFDIR
                && (s.st_mode & 0o002) == 0
        }
        return try ownedDirectory(base)
    }
    static var target: URL { applications.appendingPathComponent(ReleaseFeed.appName) }
    static func executable(_ app: URL) -> URL { app.appendingPathComponent(ReleaseFeed.executablePath) }
    let ticket: UUID
    let cacheID: UUID
    let build: Int
    var applications = Self.applications
    var cache = ReleaseFeed.cache
    var current: URL { applications.appendingPathComponent(ReleaseFeed.appName) }
    var folder: URL { cache.appendingPathComponent(cacheID.uuidString) }
    var archive: URL { folder.appendingPathComponent("Jarvis-\(build).zip") }
    var stage: URL { Self.staging(under: applications, ticket: ticket) }
    var candidate: URL { stage.appendingPathComponent(ReleaseFeed.appName) }

    static func staging(under base: URL, ticket: UUID) -> URL {
        base.appendingPathComponent(".jarvis-update-" + ticket.uuidString)
    }
    static func acknowledgement(under base: URL, ticket: UUID, pid: pid_t) -> URL {
        staging(under: base, ticket: ticket).appendingPathComponent("ready-" + String(pid))
    }

    static func writePrivate(_ bytes: Data, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        guard try ownedDirectory(parent) else { throw Failure.invalid }
        let fd = open(url.path, O_NOFOLLOW | O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: bytes)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func ownedDirectory(_ url: URL) throws -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path else { return false }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return attrs[.type] as? FileAttributeType == .typeDirectory
            && (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }

    func discardCache() {
        // Do not recursively remove a caller-controlled directory.
        guard (try? Self.ownedDirectory(folder)) == true else { return }
        unlink(archive.path)
        unlink(folder.appendingPathComponent("manifest.json").path)
        rmdir(folder.path)
    }

    private static func tool(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.invalid }
    }

    /// Accept only the single-app ZIP dialect produced by the release publisher.
    /// Inspect central and local paths before ditto can create any filesystem entries.
    static func inspectZip(_ bytes: Data) throws {
        func integer(_ pos: Int, _ length: Int = 2) throws -> Int {
            guard pos >= 0, pos + length <= bytes.count else { throw Failure.invalid }
            var number = 0
            for i in (pos..<(pos + length)).reversed() { number = (number << 8) | Int(bytes[i]) }
            return number
        }
        let end = bytes.count - 22
        guard try integer(end, 4) == 0x0605_4b50, try integer(end + 4, 4) == 0, try integer(end + 20) == 0 else {
            throw Failure.invalid
        }
        let count = try integer(end + 10)
        var offset = try integer(end + 16, 4)
        let start = offset
        guard (1...20000).contains(count), try integer(end + 8) == count,
            try integer(end + 12, 4) + start == end
        else { throw Failure.invalid }
        var seen = Set<String>()
        var total = 0
        for _ in 0..<count {
            guard try integer(offset, 4) == 0x0201_4b50, try integer(offset + 8) & 1 == 0,
                [0, 8].contains(try integer(offset + 10))
            else { throw Failure.invalid }
            let length = try integer(offset + 28)
            let local = try integer(offset + 42, 4)
            let mode = try integer(offset + 40)
            let nameStart = offset + 46
            let dataStart = try local + 30 + length + integer(local + 28)
            total += try integer(offset + 24, 4)
            guard (1...1024).contains(length), nameStart + length <= end, total <= 768 * 1024 * 1024,
                try integer(local, 4) == 0x0403_4b50, try integer(local + 26) == length,
                try integer(local + 6, 4) == integer(offset + 8, 4), try dataStart + integer(offset + 20, 4) <= start,
                bytes[nameStart..<(nameStart + length)] == bytes[(local + 30)..<(local + 30 + length)],
                let name = String(data: bytes[nameStart..<(nameStart + length)], encoding: .utf8),
                name.hasPrefix(ReleaseFeed.appName + "/"), !name.contains("\\"), !name.contains(":"),
                !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                mode & 0o170000 == (name.hasSuffix("/") ? 0o040000 : 0o100000),
                mode & 0o6000 == 0
            else { throw Failure.invalid }
            let trimmed = name.hasSuffix("/") ? String(name.dropLast()) : name
            guard
                !trimmed.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                    $0 == "." || $0 == ".." || $0.isEmpty
                }),
                seen.insert(trimmed.lowercased()).inserted
            else { throw Failure.invalid }
            offset = try nameStart + length + integer(offset + 30) + integer(offset + 32)
        }
        let mainBinary = ReleaseFeed.appName + "/" + ReleaseFeed.executablePath
        guard offset == end, seen.contains(mainBinary.lowercased()) else { throw Failure.invalid }
    }

    /// Re-check the sealed code and hash the binary and resource seal on both sides
    /// of the handoff. A differently re-signed bundle cannot replace the staged one.
    static func seal(_ app: URL) throws -> SHA256.Digest {
        guard try ownedDirectory(app), FileManager.default.isExecutableFile(atPath: executable(app).path) else {
            throw Failure.invalid
        }
        try tool("/usr/bin/codesign", ["--verify", "--strict", "--deep", app.path])
        var hash = SHA256()
        for file in [ReleaseFeed.executablePath, "Contents/_CodeSignature/CodeResources", "Contents/Info.plist"] {
            try ReleaseFeed.stream(app.appendingPathComponent(file), limit: ReleaseFeed.maxBytes) {
                hash.update(data: $0)
            }
        }
        return hash.finalize()
    }

    struct Seals {
        let old: SHA256.Digest
        let new: SHA256.Digest
    }

    func prepare(expectedHash: String) throws -> Seals {
        guard try Self.validParent(applications), try Self.ownedDirectory(folder),
            try Self.ownedDirectory(current)
        else { throw Failure.invalid }
        let old = try Self.seal(current)
        let identity = try ReleaseFeed.identity(current)
        let manifest = try ReleaseFeed.read(
            folder.appendingPathComponent("manifest.json"), limit: ReleaseFeed.maxManifest)
        guard let offer = try ReleaseFeed.verify(manifest: manifest, installedApp: current),
            offer.build == build, offer.sha256 == expectedHash
        else { throw Failure.invalid }
        try ReleaseFeed.verifyArchive(archive, offer: offer)
        guard mkdir(stage.path, 0o700) == 0 else { throw Failure.invalid }
        do {
            let zip = stage.appendingPathComponent("release.zip")
            try FileManager.default.copyItem(at: archive, to: zip)
            try ReleaseFeed.verifyArchive(zip, offer: offer)
            try Self.inspectZip(Data(contentsOf: zip, options: .mappedIfSafe))
            try Self.tool("/usr/bin/ditto", ["-x", "-k", "--norsrc", "--noextattr", "--noacl", zip.path, stage.path])
            try FileManager.default.removeItem(at: zip)
            guard try FileManager.default.contentsOfDirectory(atPath: stage.path) == [ReleaseFeed.appName] else {
                throw Failure.invalid
            }
            let new = try Self.seal(candidate)
            let result = try ReleaseFeed.identity(candidate)
            guard result.build == build, result.version == offer.version, result.key == identity.key else {
                throw Failure.invalid
            }
            _ = try ReleaseFeed.checkContinuity(current:current,candidate:candidate)
            return Seals(old: old, new: new)
        } catch {
            try? FileManager.default.removeItem(at: stage)
            throw error
        }
    }

    /// Atomically exchange two directories on the user's Applications volume.
    /// Until the new app signals readiness, candidate contains the working version.
    func swap(_ expected: Seals) throws {
        guard try Self.seal(current) == expected.old, try Self.seal(candidate) == expected.new,
            renamex_np(current.path, candidate.path, UInt32(RENAME_SWAP)) == 0
        else { throw Failure.invalid }
    }

    func replace(_ expected: Seals, launch: () throws -> Bool) throws -> Bool {
        try swap(expected)
        do {
            if try launch() { return true }
        } catch Failure.notReady { throw Failure.notReady } catch { /* Launch failed before a child could run. */  }
        do { try swap(Seals(old: expected.new, new: expected.old)) } catch { throw Failure.rollbackFailed }
        return false
    }

    func launch() throws -> Bool {
        let child = Process()
        child.executableURL = Self.executable(current)
        child.arguments = ["--jarvis-update-resume", ticket.uuidString]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let marker = Self.acknowledgement(under: applications, ticket: ticket, pid: child.processIdentifier)
        let end = ContinuousClock.now + .seconds(60)
        while child.isRunning {
            if (try? ReleaseFeed.read(marker, limit: 64)) == Data(ticket.uuidString.utf8) { return true }
            if ContinuousClock.now >= end {
                // Never force kill a running application. Keep the backup if
                // the OS declines a graceful close during incomplete startup.
                NSRunningApplication(processIdentifier: child.processIdentifier)?.terminate()
                for _ in 0..<100 where child.isRunning { Thread.sleep(forTimeInterval: 0.1) }
                if child.isRunning { throw Failure.notReady }
                return false
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    func run(parent: pid_t, expectedHash: String) throws {
        let lock = open(applications.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard lock >= 0 else { throw Failure.invalid }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        let sealed = try prepare(expectedHash: expectedHash)
        var preserve = false
        defer {
            if !preserve { try? FileManager.default.removeItem(at: stage) }
            discardCache()
        }
        try FileHandle.standardOutput.write(contentsOf: Data([1]))
        guard readLine() == ticket.uuidString else { throw Failure.invalid }
        let deadline = ContinuousClock.now + .seconds(45)
        while getppid() == parent {
            guard ContinuousClock.now < deadline else { throw Failure.busy }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let resume = UpdateHandoff.url(
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Jarvis/desktop"), ticket)
        guard FileManager.default.fileExists(atPath: resume.path) else { throw Failure.invalid }
        do {
            let installed = try replace(sealed) { try launch() }
            if !installed { guard try launch() else { throw Failure.notReady } }
            try? FileManager.default.removeItem(at: resume)
        } catch Failure.notReady {
            // A launched process may still be alive. Retain the other bundle
            // and the snapshot for manual recovery, never start a second copy.
            preserve = true
            throw Failure.notReady
        } catch {
            preserve = true
            if (try? Self.seal(current)) == sealed.old, (try? launch()) == true {
                try? FileManager.default.removeItem(at: resume)
                preserve = false
            }
            throw error
        }
    }
}
