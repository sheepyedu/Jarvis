import CryptoKit
import Foundation

/// Offline fixtures only. Never opens the actual release directory, private key or app.
@main enum FeedCheck {
    enum Problem: Error { case failed(String) }
    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Problem.failed(message) }
    }
    static func reject(_ label: String, _ test: () throws -> Void) throws {
        do { try test() } catch { return }
        throw Problem.failed("accepted " + label)
    }
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("MemoraX Work.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        let stable = root.appendingPathComponent("stable")
        let cache = root.appendingPathComponent("cache")
        let manifest = stable.appendingPathComponent("manifest.json")
        let zip = stable.appendingPathComponent("Jarvis-21.zip")
        let publicFile = resources.appendingPathComponent("UpdatePublicKey.txt")
        let key = Curve25519.Signing.PrivateKey()
        let publicKey = key.publicKey.rawRepresentation
        let other = Curve25519.Signing.PrivateKey()
        for folder in [resources, stable, app.appendingPathComponent("Contents/MacOS")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let info: [String: String] = [
            "CFBundleVersion": "20", "CFBundleShortVersionString": "0.2.0",
            "CFBundleExecutable": "MemoraX Work", "CFBundleIdentifier": ReleaseFeed.bundleID, "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(
            to: app.appendingPathComponent("Contents/Info.plist"))
        try ReleasePublisher.publicBytes(key).write(to: publicFile)
        for name in ["JarvisDSH/terminal.py", "JarvisRemote/deploy.py", "JarvisVoice/local_voice.py",
                     "Math/diagram.js", "JarvisRelay/server.mjs"] {
            let file = resources.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: file)
        }
        try fm.copyItem(
            at: URL(fileURLWithPath: CommandLine.arguments[0]),
            to: app.appendingPathComponent("Contents/MacOS/MemoraX Work"))
        try ReleasePublisher.command("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        _ = try ReleasePublisher.inspect(app, resources: resources, key: publicKey)
        try ReleasePublisher.command(
            "/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noacl", app.path, zip.path])
        let expanded = root.appendingPathComponent("expanded")
        try ReleasePublisher.command("/usr/bin/ditto", ["-x", "-k", zip.path, expanded.path])
        try expect(try fm.contentsOfDirectory(atPath: expanded.path) == ["MemoraX Work.app"], "zip root")
        _ = try ReleasePublisher.inspect(
            expanded.appendingPathComponent("MemoraX Work.app"), resources: resources, key: publicKey)
        let extracted = expanded.appendingPathComponent("MemoraX Work.app")
        let helpers = extracted.appendingPathComponent("Contents/Resources/JarvisRemote")
        for name in ["unlisted.py", "deploy.py"] {
            let file = helpers.appendingPathComponent(name)
            try Data("unexpected".utf8).write(to: file)
            do {
                _ = try ReleasePublisher.inspect(extracted, resources: resources, key: publicKey)
                throw Problem.failed("accepted unexpected helper content")
            } catch ReleasePublisher.Failure.personalData {}
            try fm.removeItem(at: file)
        }
        let unknown = resources.appendingPathComponent("private.sqlite3")
        try Data([1]).write(to: unknown)
        try reject("private file") { _ = try ReleasePublisher.inspect(app, resources: resources, key: publicKey) }
        try fm.removeItem(at: unknown)
        let hashed = try ReleaseFeed.digest(zip)
        let record = ReleaseFeed.Record(
            bundleID: ReleaseFeed.bundleID, build: 21, version: "0.2.1", notes: "更新说明\n本地测试",
            bytes: hashed.bytes, sha256: hashed.sha256, archive: "Jarvis-21.zip")
        func sign(_ item: ReleaseFeed.Record, using signing: Curve25519.Signing.PrivateKey) throws -> Data {
            let data = try ReleaseFeed.encode(item)
            let sig = try signing.signature(for: ReleaseFeed.context + data)
            return try ReleaseFeed.encode(ReleaseFeed.Envelope(payload: data, signature: sig))
        }
        let signed = try sign(record, using: key)
        let missing = try await ReleaseFeed.check(at: manifest, installedApp: app)
        try expect(missing == nil, "unpublished local feed")
        try signed.write(to: manifest)
        guard let offer = try await ReleaseFeed.check(at: manifest, installedApp: app) else {
            throw Problem.failed("missing offer")
        }
        let download = try await ReleaseFeed.download(offer, from: manifest, installedApp: app, cache: cache)
        try ReleaseFeed.verifyArchive(download, offer: offer)
        let recovered = try ReleaseFeed.read(
            download.deletingLastPathComponent().appendingPathComponent("manifest.json"), limit: 65536)
        try expect(try ReleaseFeed.verify(manifest: recovered, installedApp: app) == offer, "installer verification")
        let wrong = try sign(record, using: other)
        try reject("untrusted key") { _ = try ReleaseFeed.verify(manifest: wrong, installedApp: app) }
        var damaged = signed
        damaged[damaged.count / 2] ^= 1
        try reject("corrupt signature") { _ = try ReleaseFeed.verify(manifest: damaged, installedApp: app) }
        var old = record
        for build in [19, 20] {
            old.build = build
            old.archive = "Jarvis-\(build).zip"
            try expect(
                try ReleaseFeed.verify(manifest: sign(old, using: key), installedApp: app) == nil, "build rollback")
        }
        let cases: [(inout ReleaseFeed.Record) -> Void] = [
            { $0.archive = "../Jarvis-21.zip" }, { $0.archive = "https://other.invalid/Jarvis-21.zip" },
            { $0.archive = "%2e%2e/Jarvis-21.zip" }, { $0.bundleID = "invalid" }, { $0.channel = "untrusted" },
            { $0.bytes = 0 }, { $0.bytes = ReleaseFeed.maxBytes + 1 },
            { $0.notes = String(repeating: "x", count: 8193) },
            { $0.version = "0.1\n" }, { $0.sha256 = "1234" },
        ]
        for edit in cases {
            var malformed = record
            edit(&malformed)
            let bad = try sign(malformed, using: key)
            try reject("malformed signed offer") { _ = try ReleaseFeed.verify(manifest: bad, installedApp: app) }
        }
        for endpoint in [
            "http://host.invalid/manifest.json", "https://user@host.invalid/manifest.json",
            "https://host.invalid/../manifest.json", "https://host.invalid/x/%2e%2e/manifest.json",
            "file:///tmp/manifest.json", "https://host.invalid/manifest.json?t=1",
        ] {
            try reject("endpoint") { _ = try ReleaseFeed.endpoint(endpoint) }
        }
        try expect(
            try ReleaseFeed.endpoint(nil).absoluteString == "https://syhy.work/jarvis/stable/manifest.json",
            "public default")
        try expect(try ReleaseFeed.endpoint("local") == ReleaseFeed.localManifest, "explicit developer feed")
        try expect(
            ReleaseFeed.mayRetryDirect(ReleaseFeed.publishedManifest, enabled: true), "official timeout fallback")
        try expect(
            !ReleaseFeed.mayRetryDirect(ReleaseFeed.publishedManifest, enabled: false), "respect network choice")
        let publicZip = ReleaseFeed.publishedManifest.deletingLastPathComponent().appendingPathComponent(
            "Jarvis-46.zip")
        try expect(ReleaseFeed.mayRetryDirect(publicZip, enabled: true), "official ZIP timeout")
        for bad in [
            "https://syhy.work.other.org/jarvis/stable/Jarvis-46.zip",
            "https://syhy.work/jarvis/stable/Jarvis-46.zip?extra=1", "https://syhy.work/custom/manifest.json",
        ] {
            try expect(
                !ReleaseFeed.mayRetryDirect(URL(string: bad)!, enabled: true), "no fallback outside public route")
        }
        let remote = try ReleaseFeed.endpoint("https://updates.invalid/stable/manifest.json")
        do {
            _ = try await ReleaseFeed.download(offer, from: remote, installedApp: app, cache: cache)
            throw Problem.failed("mismatched feed")
        } catch ReleaseFeed.Failure.invalidSource {}
        let sink = try FileHandle(forWritingTo: zip)
        try sink.write(contentsOf: Data([255]))
        try sink.close()
        do {
            _ = try await ReleaseFeed.download(offer, from: manifest, installedApp: app, cache: cache)
            throw Problem.failed("corrupt package")
        } catch ReleaseFeed.Failure.digestMismatch {}
        try expect(try fm.contentsOfDirectory(atPath: cache.path).count == 1, "invalid package cleanup")
        try Data([1]).write(to: zip)
        try reject("short package") { try ReleaseFeed.verifyArchive(zip, offer: offer) }
        try fm.removeItem(at: zip)
        try fm.createSymbolicLink(at: zip, withDestinationURL: download)
        try reject("redirected local file") { try ReleaseFeed.verifyArchive(zip, offer: offer) }
        print(
            "PASS: local zip, app signature, key pinning, signed envelope, update path, build monotonicity, size, digest, cache cleanup."
        )
    }
}
