import CryptoKit
import Foundation

/// This executable doubles as the synthetic successor. The real Jarvis entry
/// point is omitted, so no live update feed, GUI, models or agents can start.
@main enum UpdaterChecks {
    enum Problem: Error { case failed(String) }
    static let fm = FileManager.default

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Problem.failed(message) }
    }
    static func reject(_ test: () throws -> Void) throws {
        do { try test() } catch { return }
        throw Problem.failed("invalid input accepted")
    }

    static func command(_ tool: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        try expect(process.terminationStatus == 0, tool)
    }

    static func successor() throws {
        let target = Bundle.main.bundleURL
        let parent = target.deletingLastPathComponent()
        guard CommandLine.arguments.count == 3, let id = UUID(uuidString: CommandLine.arguments[2]),
            parent.path.hasPrefix(fm.temporaryDirectory.resolvingSymlinksInPath().path + "/JarvisUpdaterTest-"),
            parent.lastPathComponent == "Applications", target.lastPathComponent == "Jarvis.app",
            Bundle.main.object(forInfoDictionaryKey: "CrashFixture") as? String != "yes"
        else { exit(2) }
        let token = UpdateInstall.acknowledgement(under: parent, ticket: id, pid: getpid())
        try UpdateInstall.writePrivate(Data(id.uuidString.utf8), to: token)
        Thread.sleep(forTimeInterval: 0.6)
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--jarvis-update-resume" {
            try successor()
            return
        }
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            "JarvisUpdaterTest-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        try handoff(root)
        let apps = root.appendingPathComponent("Applications")
        let stable = root.appendingPathComponent("stable")
        let cache = root.appendingPathComponent("cache")
        let old = apps.appendingPathComponent("Jarvis.app")
        let package = stable.appendingPathComponent("Jarvis.app")
        let zip = stable.appendingPathComponent("Jarvis-21.zip")
        let manifest = stable.appendingPathComponent("manifest.json")
        let key = Curve25519.Signing.PrivateKey()
        func bundle(_ url: URL, _ build: Int, keyData: Data, crash: Bool = false) throws {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            try fm.createDirectory(
                at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            try fm.createDirectory(
                at: url.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
            let info = [
                "CFBundleVersion": "\(build)", "CFBundleIdentifier": ReleaseFeed.bundleID,
                "CFBundleShortVersionString": "0.2.\(build)", "CFBundleExecutable": "Jarvis",
                "CFBundlePackageType": "APPL", "CrashFixture": crash ? "yes" : "no",
            ]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: url.appendingPathComponent("Contents/Info.plist"))
            try keyData.base64EncodedData().write(
                to: url.appendingPathComponent("Contents/Resources/UpdatePublicKey.txt"))
            try fm.copyItem(at: Bundle.main.executableURL!, to: UpdateInstall.executable(url))
            try command("/usr/bin/codesign", ["--force", "--sign", "-", url.path])
        }
        try bundle(old, 20, keyData: key.publicKey.rawRepresentation)
        let original = try UpdateInstall.seal(old)

        func transaction() async throws -> (UpdateInstall, String) {
            if fm.fileExists(atPath: zip.path) { try fm.removeItem(at: zip) }
            try command(
                "/usr/bin/ditto",
                ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", package.path, zip.path])
            let digest = try ReleaseFeed.digest(zip)
            let record = ReleaseFeed.Record(
                bundleID: ReleaseFeed.bundleID, build: 21, version: "0.2.21", notes: "Test",
                bytes: digest.bytes, sha256: digest.sha256, archive: "Jarvis-21.zip")
            let payload = try ReleaseFeed.encode(record)
            let envelope = ReleaseFeed.Envelope(
                payload: payload, signature: try key.signature(for: ReleaseFeed.context + payload))
            try ReleaseFeed.encode(envelope).write(to: manifest)
            guard let offer = try await ReleaseFeed.check(at: manifest, installedApp: old) else {
                throw Problem.failed("missing offer")
            }
            let archive = try await ReleaseFeed.download(offer, from: manifest, installedApp: old, cache: cache)
            let id = UUID(uuidString: archive.deletingLastPathComponent().lastPathComponent)!
            let install = UpdateInstall(ticket: UUID(), cacheID: id, build: 21, applications: apps, cache: cache)
            return (install, digest.sha256)
        }
        try bundle(package, 21, keyData: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        let (badKey, hash1) = try await transaction()
        try reject { _ = try badKey.prepare(expectedHash: hash1) }
        try expect(try UpdateInstall.seal(old) == original, "key rotation replaced old")
        try bundle(package, 22, keyData: key.publicKey.rawRepresentation)
        let (badBuild, hash2) = try await transaction()
        try reject { _ = try badBuild.prepare(expectedHash: hash2) }
        try bundle(package, 21, keyData: key.publicKey.rawRepresentation, crash: true)
        let (crash, hash3) = try await transaction()
        let early = try crash.prepare(expectedHash: hash3)
        try expect(try !crash.replace(early) { try crash.launch() }, "crash accepted")
        try expect(try UpdateInstall.seal(old) == original, "failed rollback")
        try expect(try ReleaseFeed.identity(old).build == 20, "wrong recovered build")
        try bundle(package, 21, keyData: key.publicKey.rawRepresentation)
        let (tamper, hash4) = try await transaction()
        let expected = try tamper.prepare(expectedHash: hash4)
        try Data("corrupted".utf8).write(
            to: tamper.candidate.appendingPathComponent("Contents/Resources/UpdatePublicKey.txt"))
        try reject { try tamper.swap(expected) }
        try expect(try UpdateInstall.seal(old) == original, "tamper changed current app")
        let (install, hash5) = try await transaction()
        let sealed = try install.prepare(expectedHash: hash5)
        try expect(try install.replace(sealed) { try install.launch() }, "ready app rejected")
        try expect(try ReleaseFeed.identity(old).build == 21, "new build did not become current")
        try expect(try UpdateInstall.seal(install.candidate) == original, "missing working rollback")
        install.discardCache()
        try expect(!fm.fileExists(atPath: install.folder.path), "cache not removed")
        try reject { try UpdateInstall.inspectZip(Data()) }
        var archive = try Data(contentsOf: zip)
        let path = Data("Jarvis.app/Contents/".utf8)
        while let range = archive.range(of: path) {
            archive.replaceSubrange(range, with: Data("Jarvis.app/../ABCDE/".utf8))
        }
        try reject { try UpdateInstall.inspectZip(archive) }
        let suite = "jarvis.auto." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        try expect(AppUpdater.autoInstall(prefs), "default download setting")
        prefs.set(false, forKey: "jarvis.update.automatic.v1")
        try expect(!AppUpdater.autoInstall(prefs), "honor existing opt-out")
        try expect(
            [1, 2, 3, 4, 5].map { AppUpdater.retryDelay($0) } == [300, 900, 3600, 14400, 14400], "bounded retries")
        try expect(AppUpdater.interval == 14400, "timer interval")
        print(
            "PASS: signed ZIP, key/build rejection, traversal, tampering, atomic exchange, startup token, failure rollback, Work and draft protection."
        )
    }

    @MainActor static func handoff(_ root: URL) throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let suite = "local.jarvis.updater.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let work = WorkSession(defaults: defaults)
        app.section = .work
        app.mode = .dream
        app.chatID = UUID()
        work.lines = [WorkLine(mine: true, text: "Prior fixture")]
        work.update(agent: .claude, directory: root)
        work.output = ["Finished fixture"]
        work.lines = [WorkLine(mine: false, text: "Secondary fixture")]
        let ticket = UUID()
        func capture() throws -> URL { try UpdateHandoff.capture(app, work: work, ticket: ticket, build: 21) }
        app.draft = "not sent"
        try reject { _ = try capture() }
        app.draft = ""
        app.workDraft = "not sent"
        try reject { _ = try capture() }
        app.workDraft = ""
        app.pending = UUID()
        try reject { _ = try capture() }
        app.pending = nil
        work.active = true
        try reject { _ = try capture() }
        work.active = false
        let file = try capture()
        try expect(
            try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600, "snapshot permissions")
        let fresh = JarvisStore(dataFolder: app.home)
        let restored = WorkSession(defaults: defaults)
        try expect(try UpdateHandoff.restore(fresh, work: restored, ticket: ticket) == 21, "snapshot build")
        try expect(fresh.mode == .dream && fresh.section == .work && fresh.chatID == app.chatID, "navigation")
        try expect(
            restored.lines.first?.text == "Secondary fixture" && restored.output == work.output, "active Work context"
        )
        restored.update(agent: .codex, directory: nil)
        try expect(restored.lines.first?.text == "Prior fixture", "other Work context")
        try reject { _ = try UpdateHandoff.restore(fresh, work: restored, ticket: UUID()) }
    }
}
