import AppKit
import ApplicationServices
import Foundation

/// Headless entry points precede all normal desktop initialization. A request via
/// stdin is a command from the owner of this macOS account, not an MCP capability.
enum JarvisRuntimeCLI {
    static let orcaOperations = [
        "agent": [
            "hooks prepare-codex", "hooks status", "hooks off", "hooks on", "launch", "installed",
            "models", "list", "show", "read", "send", "wait",
        ],
        "bot": ["list", "chats"],
        "orchestration": [
            "run-create", "run-use", "run-current", "run-list", "run-show", "send", "check", "reply",
            "inbox", "task-create", "task-list", "task-update", "worker-start", "worker-show",
            "worker-read", "worker-stop", "approve", "deny", "worker-abandon", "worker-release",
            "worker-keep-open", "worker-list", "dispatch", "request-show", "dispatch-show", "brief",
            "ask", "gate-create", "gate-resolve", "gate-list", "reset",
        ],
    ]
    static func validBotRead(_ args: [String]) -> Bool {
        guard args.count >= 2, args[0] == "bot", ["list", "chats"].contains(args[1]) else { return false }
        var seen = Set<String>()
        var i = 2
        while i < args.count {
            let flag = args[i]
            guard seen.insert(flag).inserted else { return false }
            switch flag {
            case "--json": break
            case "--all" where args[1] == "chats": break
            case "--bot" where args[1] == "chats", "--environment":
                i += 1
                guard i < args.count, !args[i].isEmpty, !args[i].hasPrefix("-") else { return false }
            default: return false
            }
            i += 1
        }
        return true
    }
    static func finish(_ value: [String: Any], code: Int32 = 0) -> Never {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
            try? FileHandle.standardOutput.write(contentsOf: data + Data([10]))
        }
        exit(code)
    }
    @MainActor static func runIfRequested() {
        let flags = Array(CommandLine.arguments.dropFirst())
        guard flags.first == "--jarvis-id" else { return }
        if flags == ["--jarvis-id", "native-status"] {
            let allowed = AXIsProcessTrusted()
            let apps = WorkAgent.allCases.map { provider -> [String: Any] in
                let bundle = provider.applicationIdentifier
                return [
                    "provider": provider.rawValue,
                    "installed": NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil,
                    "running": !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty,
                    "eligible_windows": allowed ? DesktopRoute.scan(provider).count : 0,
                ]
            }
            finish(["accessibility": allowed, "providers": apps, "orca_enabled": OrcaConsent.allowed])
        }
        if flags.dropFirst().first == "worker" {
            guard let script = Bundle.main.resourceURL?.appendingPathComponent("JarvisID/worker.py"),
                FileManager.default.fileExists(atPath: script.path),
                !flags.contains(where: { $0.hasPrefix("--store") })
            else { finish(["error": "invalid_worker"], code: 64) }
            let process = Process()
            process.executableURL = ConnectorRuntime.resources.appendingPathComponent("python/bin/python3.12")
            process.arguments =
                [
                    "-I", "-B", "-S", script.path, "--store",
                    ConnectorBridge.home.appendingPathComponent("runtime-v1").path,
                ] + Array(flags.dropFirst(2))
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = WorkBridge.paths.joined(separator: ":")
            process.environment = env
            do {
                try process.run()
                process.waitUntilExit()
                exit(process.terminationStatus)
            } catch { finish(["error": "worker_unavailable"], code: 69) }
        }
        if flags == ["--jarvis-id", "capabilities"] {
            finish([
                "version": 1, "provider": "jarvis", "orca_enabled": OrcaConsent.allowed,
                "orca_contract": orcaOperations, "memory": false,
            ])
        }
        if flags.dropFirst().first == "orca" {
            let args = Array(flags.dropFirst(2))
            guard OrcaConsent.allowed else { finish(["error": "orca_disconnected"], code: 77) }
            guard args.count >= 2, let ops = orcaOperations[args[0]],
                ops.contains(args[1] == "hooks" ? args.dropFirst().prefix(2).joined(separator: " ") : args[1]),
                !args.contains(where: { $0.hasPrefix("--pairing-code") }),
                // Do not turn the read-only bot listing into "chats open" or
                // forward mutations through a nested subcommand.
                (args[0] != "bot" || validBotRead(args)),
                let binary = WorkBridge.resolve("orca")
            else { finish(["error": "unsupported_operation"], code: 64) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = args + (args.contains("--json") ? [] : ["--json"])
            process.standardInput = FileHandle.standardInput
            process.standardOutput = FileHandle.standardOutput
            process.standardError = FileHandle.standardError
            var env = ProcessInfo.processInfo.environment
            for key in ["ORCA_ENVIRONMENT", "ORCA_PAIRING_CODE"] { env.removeValue(forKey: key) }
            env["PATH"] = WorkBridge.childPath(for:binary)
            process.environment = env
            do {
                try process.run()
                process.waitUntilExit()
                exit(process.terminationStatus)
            } catch { finish(["error": "orca_unavailable"], code: 69) }
        }
        if flags == ["--jarvis-id", "self-check"] {
            do {
                #if JARVIS_SANDBOX
                let root = SandboxRuntime.scratchDirectory.appendingPathComponent(UUID().uuidString)
                #else
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                #endif
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: root) }
                let id = WorkRoute.native(UUID()).session
                func call(_ op: String, _ args: [String: Any]) throws -> [String: Any] {
                    let input = try JSONSerialization.data(
                        withJSONObject: [
                            "op": op, "actor": id, "args": args, "version": 1,
                            "request": UUID().uuidString, "host": true,
                        ] as [String: Any])
                    let raw = try JarvisNode.run(input, fixture: root)
                    guard let result = WorkBridge.dict(raw)?["result"] as? [String: Any] else {
                        throw WorkIssue.failed
                    }
                    return result
                }
                _ = try call("session.register", ["device": "offline"])
                let created = try call("doc.create", ["title": "Offline test"])
                let doc = created["id"] as? String ?? ""
                _ = try call("doc.update", ["doc": doc, "section": "Status", "body": "done"])
                let read = try call("doc.read", ["doc": doc])
                guard read["through"] as? Int == 1 else { throw WorkIssue.failed }
                let ack = try call("doc.ack", ["doc": doc, "through": 1])
                guard ack["seen"] as? Int == 1 else { throw WorkIssue.failed }
            } catch { finish(["ok": false, "error": "runtime_self_check"], code: 70) }
            finish(["ok": true, "version": 1, "profile": "temporary", "network": false])
        }
        guard flags.count == 1 else { finish(["error": "invalid_argument"], code: 64) }
        do {
            let data = try FileHandle.standardInput.readToEnd() ?? Data()
            guard data.count < 4_000_000, var object = WorkBridge.dict(data) else { throw WorkIssue.failed }
            object["host"] = true
            object["version"] = 1
            let result = try JarvisNode.run(JSONSerialization.data(withJSONObject: object))
            guard let response = WorkBridge.dict(result) else { throw WorkIssue.failed }
            finish(response, code: response["ok"] as? Bool == true ? 0 : 1)
        } catch { finish(["error": "runtime_unavailable"], code: 69) }
    }
}
