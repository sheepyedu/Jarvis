import CryptoKit
import Darwin
import Foundation

/// Offline publisher only. Never include this source or its executable in MemoraX Work.app.
#if !RELEASE_FEED_CHECK
    @main
#endif
enum ReleasePublisher {
    enum Failure: String, Error {
        case arguments, location, keyMissing, keyMismatch, filePermissions, writeFailed
        case invalidApp, personalData, packageFailed, invalidNotes, buildAlreadyPublished
    }
    static let fm = FileManager.default
    static let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    static let keyDirectory = support.appendingPathComponent("Jarvis-Publisher")
    static let keyFile = keyDirectory.appendingPathComponent("ed25519-private.key")

    static func main() {
        umask(0o077)
        let args = CommandLine.arguments
        do {
            guard args.count >= 3 else { throw Failure.arguments }
            let resource = URL(fileURLWithPath: args[1])
            #if INITIALIZE_KEY
                guard args.count == 3, args[2] == "init" else { throw Failure.arguments }
                try initialize(resource)
                print("MemoraX Work update signing key is ready. Only the public verification key is bundled.")
            #else
                if args.count == 4 && args[2] == "check" {
                    // Validate a release without opening the signing key or touching the feed.
                    let bytes = try ReleaseFeed.read(resource, limit: 128)
                    guard let key = Data(base64Encoded: String(decoding:bytes,as:UTF8.self)
                        .trimmingCharacters(in:.whitespacesAndNewlines)) else { throw Failure.keyMismatch }
                    let app = URL(fileURLWithPath:args[3]).resolvingSymlinksInPath()
                    let result = try inspect(app, resources:resource.deletingLastPathComponent(), key:key)
                    print("PASS offline release check", result.version, result.build)
                    return
                }
                guard (4...5).contains(args.count), args[2] == "publish" else { throw Failure.arguments }
                try publish(
                    app: URL(fileURLWithPath: args[3]), resource: resource,
                    notes: args.count == 5 ? URL(fileURLWithPath: args[4]) : nil)
            #endif
        } catch {
            let code = (error as? Failure)?.rawValue ?? "validationFailed"
            FileHandle.standardError.write(Data(("MemoraX Work publisher: " + code + "\n").utf8))
            exit(1)
        }
    }

    static func directory(_ url: URL, create: Bool) throws {
        if create && mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw Failure.location }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
            info.st_uid == getuid(), (info.st_mode & 0o777) == 0o700,
            url.resolvingSymlinksInPath().path == url.path
        else { throw Failure.filePermissions }
    }

    static func loadKey() throws -> Curve25519.Signing.PrivateKey {
        try directory(keyDirectory, create: false)
        let fd = open(keyFile.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.keyMissing }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
            info.st_uid == getuid(), (info.st_mode & 0o777) == 0o600, info.st_size == 32,
            let bytes = try handle.read(upToCount: 33), bytes.count == 32
        else { throw Failure.filePermissions }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
    }

    static func publicBytes(_ key: Curve25519.Signing.PrivateKey) -> Data {
        Data((key.publicKey.rawRepresentation.base64EncodedString() + "\n").utf8)
    }

    static func initialize(_ resource: URL) throws {
        try directory(keyDirectory, create: true)
        let dir = open(keyDirectory.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard dir >= 0 else { throw Failure.location }
        defer { close(dir) }
        guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw Failure.location }
        if !fm.fileExists(atPath: keyFile.path) {
            // Never silently rotate an existing public identity.
            guard !fm.fileExists(atPath: resource.path) else { throw Failure.keyMissing }
            let fresh = Curve25519.Signing.PrivateKey()
            let tmp = keyDirectory.appendingPathComponent(UUID().uuidString)
            let output = open(tmp.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard output >= 0 else { throw Failure.writeFailed }
            defer { unlink(tmp.path) }
            let handle = FileHandle(fileDescriptor: output, closeOnDealloc: true)
            try handle.write(contentsOf: fresh.rawRepresentation)
            try handle.synchronize()
            try handle.close()
            guard link(tmp.path, keyFile.path) == 0 else { throw Failure.writeFailed }
        }
        let expected = publicBytes(try loadKey())
        if fm.fileExists(atPath: resource.path) {
            guard try Data(contentsOf: resource) == expected else { throw Failure.keyMismatch }
        } else {
            try expected.write(to: resource, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: resource.path)
        }
    }
}

#if !INITIALIZE_KEY
    extension ReleasePublisher {
        static func command(_ binary: String, _ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = args
            p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "COPYFILE_DISABLE": "1"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationReason == .exit, p.terminationStatus == 0 else { throw Failure.packageFailed }
        }

        /// Reject unexpected resources instead of copying the working folder or user data.
        static func inspect(_ app: URL, resources: URL, key: Data) throws -> (build: Int, version: String) {
            guard app.lastPathComponent == "MemoraX Work.app", app.path == app.resolvingSymlinksInPath().path,
                fm.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/MemoraX Work").path)
            else { throw Failure.invalidApp }
            let identity = try ReleaseFeed.identity(app)
            guard identity.key == key else { throw Failure.keyMismatch }
            var unreadable = false
            guard
                let listing = fm.enumerator(
                    at: app,
                    includingPropertiesForKeys: [
                        .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey,
                    ],
                    errorHandler: { _, _ in
                        unreadable = true
                        return false
                    })
            else { throw Failure.invalidApp }
            let fixed: Set<String> = [
                "Contents/Info.plist", "Contents/PkgInfo", "Contents/MacOS/MemoraX Work",
                "Contents/_CodeSignature/CodeResources",
            ]
            // Keep the embedded helpers explicit. A new file under an approved
            // directory must not ship implicitly, even when the app is signed.
            let bundledFiles = Set([
                "JarvisDSH/terminal.py",
                "JarvisRemote/deploy.py", "JarvisRemote/jarvis_remote_daemon.py",
                "JarvisVoice/codex_webrtc.py", "JarvisVoice/local_voice.py",
                "JarvisVoice/setup_codex_rt.py", "JarvisVoice/setup_local_voice.py",
                "Math/DOMPurify-LICENSE.txt", "Math/KaTeX-LICENSE.txt", "Math/Pele-LICENSE.txt",
                "Math/diagram.js", "Math/katex.min.js",
                "Highlight/LICENSE", "Highlight/README.md", "Highlight/highlight.min.js", "Highlight/worker.js",
                "Kubai-LICENSE.txt", "Tabler-LICENSE.txt",
                "JarvisRelay/.dockerignore", "JarvisRelay/Caddyfile", "JarvisRelay/Dockerfile",
                "JarvisRelay/apns.mjs", "JarvisRelay/apple.mjs", "JarvisRelay/deploy-ssh.sh",
                "JarvisRelay/docker-compose.yml", "JarvisRelay/install-linux.sh",
                "JarvisRelay/jarvis-relay-https.service", "JarvisRelay/jarvis-relay.service",
                "JarvisRelay/memory.mjs", "JarvisRelay/protocol.mjs", "JarvisRelay/push.mjs",
                "JarvisRelay/routing.mjs", "JarvisRelay/server.mjs", "JarvisRelay/websocket.mjs",
            ].map { "Contents/Resources/" + $0 })
            let directories: Set<String> = [
                "Contents", "Contents/MacOS", "Contents/_CodeSignature", "Contents/Resources",
                "Contents/Resources/Guides", "Contents/Resources/JarvisID",
                "Contents/Resources/SourceGuides", "Contents/Resources/GuideImages",
                "Contents/Resources/Highlight",
                "Contents/Resources/en.lproj", "Contents/Resources/zh-Hans.lproj",
                "Contents/Resources/JarvisDSH", "Contents/Resources/JarvisRemote",
                "Contents/Resources/JarvisVoice", "Contents/Resources/JarvisRelay", "Contents/Resources/Math",
            ]
            var total = 0
            let prefix = app.resolvingSymlinksInPath().path + "/"
            for case let url as URL in listing {
                let meta = try url.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey,
                ])
                guard meta.isSymbolicLink != true else { throw Failure.personalData }
                let fullPath = url.resolvingSymlinksInPath().path
                guard fullPath.hasPrefix(prefix) else { throw Failure.personalData }
                let relative = String(fullPath.dropFirst(prefix.count))
                if meta.isDirectory == true {
                    guard
                        directories.contains(relative)
                            || relative == "Contents/Resources/Connector"
                            || relative.hasPrefix("Contents/Resources/Connector/")
                            || relative.wholeMatch(of: #/Contents\/Resources\/(?:Guides|SourceGuides|GuideImages)\/[a-z0-9-]+/#) != nil
                    else { throw Failure.personalData }
                    continue
                }
                guard meta.isRegularFile == true, let size = meta.fileSize, size <= 512 * 1024 * 1024 - total else {
                    throw Failure.invalidApp
                }
                total += size
                if fixed.contains(relative) { continue }
                let original: URL
                if relative == "Contents/Resources/Assets.car" {
                    // The launcher compiles the catalog alongside this one-use publisher.
                    original = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
                        .deletingLastPathComponent().appendingPathComponent("Assets.car")
                } else if relative.hasPrefix("Contents/Resources/Connector/") {
                    original = resources.deletingLastPathComponent().appendingPathComponent(".build/Connector")
                        .appendingPathComponent(String(relative.dropFirst("Contents/Resources/Connector/".count)))
                } else if relative == "Contents/Resources/wechat_local.py" {
                    original = resources.deletingLastPathComponent().deletingLastPathComponent()
                        .appendingPathComponent("connectors/jarvis_connectors/wechat_local.py")
                } else if bundledFiles.contains(relative)
                    || relative == "Contents/Resources/MemoraXWork.icns"
                    || relative == "Contents/Resources/JarvisID/connector_sources.py"
                    || relative.wholeMatch(of: #/Contents\/Resources\/SourceGuides\/[a-z0-9-]+\/(?:en|zh-Hans)-human\.md/#) != nil
                    || relative.wholeMatch(of: #/Contents\/Resources\/GuideImages\/[a-z0-9-]+\/(?:[a-z0-9-]+\.png|(?:en|zh-Hans)\.svg)/#) != nil
                    || relative == "Contents/Resources/UpdatePublicKey.txt"
                    || relative == "Contents/Resources/Zstandard-License.txt"
                    || relative == "Contents/Resources/Orca-LICENSE.txt"
                    || relative == "Contents/Resources/QuickStart-en.html"
                    || relative == "Contents/Resources/en.lproj/InfoPlist.strings"
                    || relative == "Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
                    || relative.wholeMatch(
                        of: #/Contents\/Resources\/Guides\/[a-z0-9-]+\/(?:en|zh-Hans)-(?:agent|human)\.md/#) != nil
                {
                    original = resources.appendingPathComponent(
                        String(relative.dropFirst("Contents/Resources/".count)))
                } else {
                    throw Failure.personalData
                }
                guard original.resolvingSymlinksInPath().path == original.path,
                    fm.contentsEqual(atPath: url.path, andPath: original.path)
                else { throw Failure.personalData }
            }
            guard !unreadable else { throw Failure.invalidApp }
            try command("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
            return (identity.build, identity.version)
        }

        static func publish(app: URL, resource: URL, notes: URL?) throws {
            let signing = try loadKey()
            guard try ReleaseFeed.read(resource, limit: 128) == publicBytes(signing) else {
                throw Failure.keyMismatch
            }
            let key = signing.publicKey.rawRepresentation
            let resources = resource.deletingLastPathComponent()
            let identity = try inspect(app, resources: resources, key: key)
            let installed = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/MemoraX Work.app")
            if fm.fileExists(atPath:installed.path) {
                if try !ReleaseFeed.checkContinuity(current:installed,candidate:app) {
                    print("The installed build uses a hash-bound local signature. macOS may request permissions again.")
                }
            }
            if ProcessInfo.processInfo.environment["JARVIS_REQUIRE_STABLE_IDENTITY"] == "1" {
                let (_,rule) = try ReleaseFeed.designated(app)
                guard rule.contains("anchor apple generic"),rule.contains("certificate leaf[subject.OU]"),
                      rule.contains("1.2.840.113635.100.6.1.13") else {throw Failure.invalidApp}
            }
            var message = ""
            if let notes {
                guard notes.pathExtension == "txt", !notes.path.hasPrefix(keyDirectory.path + "/"),
                    let text = String(data: try ReleaseFeed.read(notes, limit: ReleaseFeed.maxNotes), encoding: .utf8)
                else { throw Failure.invalidNotes }
                message = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // Web publishing must not also publish to the developer's live local channel.
            var manifest = ReleaseFeed.localManifest
            if let staging = ProcessInfo.processInfo.environment["JARVIS_RELEASE_STAGE"] {
                guard staging.hasPrefix("/"), !staging.contains("/../") else { throw Failure.location }
                let base = URL(fileURLWithPath: staging, isDirectory: true)
                try directory(base, create: false)
                manifest = base.appendingPathComponent("stable/manifest.json")
            }
            let stable = manifest.deletingLastPathComponent()
            try directory(stable.deletingLastPathComponent(), create: true)
            try directory(stable, create: true)
            let lock = open(stable.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard lock >= 0 else { throw Failure.location }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.location }
            if fm.fileExists(atPath: manifest.path) {
                let old = try ReleaseFeed.authenticate(
                    ReleaseFeed.read(manifest, limit: ReleaseFeed.maxManifest), key: key)
                guard identity.build > old.build else { throw Failure.buildAlreadyPublished }
            }
            let temp = stable.appendingPathComponent(UUID().uuidString)
            guard mkdir(temp.path, 0o700) == 0 else { throw Failure.location }
            defer { try? fm.removeItem(at: temp) }
            let staging = temp.appendingPathComponent("MemoraX Work.app")
            let name = "Jarvis-\(identity.build).zip"
            let package = temp.appendingPathComponent(name)
            let target = stable.appendingPathComponent(name)
            guard !fm.fileExists(atPath: target.path) else { throw Failure.buildAlreadyPublished }
            let options = ["--norsrc", "--noextattr", "--noacl"]
            try command("/usr/bin/ditto", options + [app.path, staging.path])
            let staged = try inspect(staging, resources: resources, key: key)
            guard staged == identity else { throw Failure.invalidApp }
            try command("/usr/bin/ditto", ["-c", "-k", "--keepParent"] + options + [staging.path, package.path])
            let hashed = try ReleaseFeed.digest(package)
            let record = ReleaseFeed.Record(
                bundleID: ReleaseFeed.bundleID, build: identity.build, version: identity.version,
                notes: message, bytes: hashed.bytes, sha256: hashed.sha256, archive: name)
            let payload = try ReleaseFeed.encode(record)
            let signature = try signing.signature(for: ReleaseFeed.context + payload)
            let envelope = try ReleaseFeed.encode(ReleaseFeed.Envelope(payload: payload, signature: signature))
            let offer = try ReleaseFeed.authenticate(envelope, key: key)
            try ReleaseFeed.verifyArchive(package, offer: offer)
            let tmp = temp.appendingPathComponent("manifest.json")
            try envelope.write(to: tmp, options: .withoutOverwriting)
            guard link(package.path, target.path) == 0 else { throw Failure.writeFailed }
            guard rename(tmp.path, manifest.path) == 0 else {
                unlink(target.path)
                throw Failure.writeFailed
            }
            print("Local stable build \(identity.build) ready (\(hashed.bytes) bytes).")
        }
    }
#endif
