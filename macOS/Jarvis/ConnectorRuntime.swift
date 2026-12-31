import AppKit
import Darwin
import Foundation

/// No other app, interpreter path, environment activation or user-specific install root.
struct ConnectorRuntime: Sendable {
    let base: URL
    let executable: URL
    let version: String

    static var resources: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Connector") }
    static var installed: Bool {
        #if JARVIS_SANDBOX
        false
        #else
        FileManager.default.isExecutableFile(atPath: resources.appendingPathComponent("python/bin/python3.12").path)
        #endif
    }
    static func resolve(home: URL) -> Self? {
        // A local build may use a different product name. Only ever relaunch
        // this bundle's own executable, never a sibling installation or PATH.
        guard installed,
            home.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
            let binary = Bundle.main.executableURL,
            binary.lastPathComponent == Bundle.main.infoDictionary?["CFBundleExecutable"] as? String,
            binary.resolvingSymlinksInPath().deletingLastPathComponent().path ==
                Bundle.main.bundleURL.resolvingSymlinksInPath().appendingPathComponent("Contents/MacOS").path,
            let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        else { return nil }
        return Self(base: resources, executable: binary, version: version)
    }

    // Only a previously enabled, exactly recognized LaunchAgent may be upgraded.
    static func upgradeSchedule() {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.jarvis.connector.sync.plist")
        guard installed, let binary = Bundle.main.executableURL,
            !ConnectorBridge.unifiedSchedule(file).isEmpty,
            let data = try? Data(contentsOf: file),
            let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let arguments = job["ProgramArguments"] as? [String],
            !arguments.starts(with: [binary.path, "--connector", "timed"]) else { return }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--connector","--cli","jarvis","upgrade-schedule"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run(); process.waitUntilExit() } catch { return }
    }

    @MainActor static func runIfRequested() {
        let flags = CommandLine.arguments.dropFirst()
        guard flags.first == "--connector" else { return }
        #if JARVIS_SANDBOX
        // No native event, credential, recording or LaunchAgent actions in a test world.
        if SandboxRuntime.enabled { exit(78) }
        #endif
        let args = Array(flags.dropFirst())
        guard !args.isEmpty else { exit(64) }
        let resources = Self.resources
        // A one-minute launchd tick should not import the Python runtime when nothing is due.
        if args.first == "timed", args.count>1,
           !ConnectorTiming.anyDue(Array(args.dropFirst()),root:ConnectorBridge.home,at:Date()) {
            let receipt:[String:Any]=["ok":true,"sources":[String:Any](),"time":Int(Date().timeIntervalSince1970)]
            if let data=try? JSONSerialization.data(withJSONObject:receipt) { FileHandle.standardOutput.write(data) }
            exit(0)
        }
        if args.first == "recording-media" { RecordingMedia.start(Array(args.dropFirst())) }
        if args.first == "eventkit" {
            CalendarReader.start(Array(args.dropFirst()))
            exit(0)
        }
        if args.first == "foreground" {
            let data: [String: Any] = [
                "bundle_id": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
                "sampled_at": ISO8601DateFormatter().string(from: Date()),
            ]
            guard let bytes = try? JSONSerialization.data(withJSONObject: data) else { exit(70) }
            FileHandle.standardOutput.write(bytes)
            exit(0)
        }
        let python = resources.appendingPathComponent("python/bin/python3.12")
        let runner = resources.appendingPathComponent("run.py")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { exit(78) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let argv = [python.path, "-I", "-S", "-B", runner.path] + args
        var environment = [
            "HOME": home, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "LC_ALL": "en_US.UTF-8", "GH_PROMPT_DISABLED": "1",
            "PYTHON_KEYRING_BACKEND": "keyring.backends.macOS.Keyring",
            "TMPDIR": NSTemporaryDirectory(),
        ]
        // Keep the runtime PATH fixed. Only the Feishu resolver searches user paths.
        environment["JARVIS_FEISHU_PATH"] = ProcessInfo.processInfo.environment["PATH"]
        if isatty(STDIN_FILENO) == 1 { environment["TERM"] = "xterm-256color" }
        umask(0o077)
        // Keep the signed launcher alive for TCC attribution. Propagate cancellation.
        let child = Process()
        child.executableURL = python
        child.arguments = Array(argv.dropFirst())
        child.environment = environment
        child.standardInput = FileHandle.standardInput
        child.standardOutput = FileHandle.standardOutput
        child.standardError = FileHandle.standardError
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        signal(SIGTERM, SIG_IGN)
        stop.setEventHandler { if child.isRunning { child.terminate() } }
        stop.resume()
        do {
            try child.run()
            child.waitUntilExit()
            exit(child.terminationStatus)
        } catch { exit(78) }

    }
}
