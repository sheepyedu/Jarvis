import Foundation

/// Exercise the same pinned public key, HTTPS path, stream writer, hash and
/// monotonic build check as the app. No install, app launches or preferences.
@main enum VerifyWebRelease {
    enum Failure: Error { case input, invalid }
    static func main() async {
        do { try await verify() } catch {
            FileHandle.standardError.write(Data(("Verification failed: " + String(describing: error) + "\n").utf8))
            exit(1)
        }
    }
    static func verify() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, ["stage", "online"].contains(args[1]) else { throw Failure.input }
        let base = URL(fileURLWithPath: args[2], isDirectory: true).resolvingSymlinksInPath()
        let resource = URL(fileURLWithPath: args[3]).resolvingSymlinksInPath()
        let keyData = try ReleaseFeed.read(resource, limit: 128)
        guard
            let key = Data(
                base64Encoded: String(decoding: keyData, as: UTF8.self).trimmingCharacters(
                    in: .whitespacesAndNewlines))
        else { throw Failure.input }
        let envelope = try ReleaseFeed.read(
            base.appendingPathComponent("manifest.json"), limit: ReleaseFeed.maxManifest)
        let signed = try ReleaseFeed.authenticate(envelope, key: key)
        let name = "Jarvis-\(signed.build).zip"
        try ReleaseFeed.verifyArchive(base.appendingPathComponent(name), offer: signed)
        if args[1] == "online" {
            let fm = FileManager.default
            let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(
                at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: tmp) }
            let contents = tmp.appendingPathComponent("Contents")
            try fm.createDirectory(
                at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            try keyData.write(to: contents.appendingPathComponent("Resources/UpdatePublicKey.txt"))
            func simulate(_ build: Int) throws {
                let info = [
                    "CFBundleIdentifier": ReleaseFeed.bundleID, "CFBundleExecutable": "MemoraX Work",
                    "CFBundleVersion": String(build), "CFBundleShortVersionString": signed.version,
                ]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(
                    to: contents.appendingPathComponent("Info.plist"))
            }
            let url = try ReleaseFeed.endpoint(nil)
            try simulate(signed.build - 1)
            guard let offered = try await ReleaseFeed.check(at: url, installedApp: tmp), offered == signed else {
                throw Failure.invalid
            }
            let archive = try await ReleaseFeed.download(
                offered, from: url, installedApp: tmp, cache: tmp.appendingPathComponent("cache"))
            try ReleaseFeed.verifyArchive(archive, offer: signed)
            try simulate(signed.build)
            guard try await ReleaseFeed.check(at: url, installedApp: tmp) == nil else { throw Failure.invalid }
            print(
                "PASS HTTPS: previous build sees update, ZIP downloaded and authenticated, current build gets no update."
            )
        }
        print("Verified \(signed.version) build \(signed.build), \(signed.bytes) bytes, SHA-256 \(signed.sha256)")
    }
}
