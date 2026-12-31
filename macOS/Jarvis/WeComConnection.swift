import AppKit
import SwiftUI

/// The bundled vendor client is the sole owner of its encrypted credentials.
/// A QR session is interactive and never started by a scheduler.
enum WeComConnection {
    static let scopes = [
        ("todo", "待办", "To-dos"), ("calendar", "日程", "Calendar"),
        ("meeting", "会议", "Meetings"), ("docs", "文档索引", "Document index"),
        ("sessions", "机器人会话", "Bot sessions")
    ]
    static func directory(_ root: URL) -> URL {
        root.appendingPathComponent("wecom/authorization", isDirectory: true)
    }
    static func configured(_ root: URL) -> Bool {
        let url = directory(root).appendingPathComponent("credentials.enc")
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true && (values.fileSize ?? 0) > 0
    }
    static func hasBinding(_ root: URL) -> Bool {
        let folder = directory(root).deletingLastPathComponent()
        // Include incomplete bindings so a partial write cannot pair a different
        // organization with a surviving receipt or snapshot.
        return ["authorization/credentials.enc","authorization/bot.enc","authorization/token.enc","receipt.json","snapshot.sqlite3"].contains {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }
    static func retainedScope(_ keys: String, english: Bool) -> String {
        let ids = Set(keys.split(separator: ",").map(String.init))
        let names = scopes.filter {ids.contains($0.0)}.map {english ? $0.2 : $0.1}
            .joined(separator: english ? ", " : "、")
        return english
            ? "Scope changes were not saved. Refreshes still use \(names). Turn off Use in MemoraX Work to pause them."
            : "范围变更未保存。后续同步仍使用「\(names)」。如需暂停，请关闭「用于 MemoraX Work」。"
    }
    static func forget(_ root: URL) throws {
        let folder = directory(root)
        guard (try? folder.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        else { throw ExtraSource.Failure("destination") }
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }
    @MainActor
    static func authorize(root: URL, display: @escaping (NSImage) -> Void) async throws {
        #if JARVIS_SANDBOX
        throw ExtraSource.Failure("sandbox")
        #else
        let fm = FileManager.default
        guard !hasBinding(root) else { throw ExtraSource.Failure("wecom_disconnect") }
        let binary = ConnectorRuntime.resources.appendingPathComponent("wecom/wecom-cli")
        guard fm.isExecutableFile(atPath: binary.path) else { throw ExtraSource.Failure("wecom_missing") }
        let config = directory(root)
        let createdForLogin = !fm.fileExists(atPath: config.path)
        for dir in [config.deletingLastPathComponent(), config] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
            else { throw ExtraSource.Failure("destination") }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        let temp = fm.temporaryDirectory.appendingPathComponent("Jarvis-WeCom-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let proc = Process()
        proc.currentDirectoryURL = temp
        proc.executableURL = binary
        proc.arguments = ["auth", "init", "--noninteractive", "--no-browser", "--output-qrcode", "login.png"]
        proc.environment = ["PATH":"/usr/bin:/bin", "HOME":NSHomeDirectory(), "LC_ALL":"en_US.UTF-8",
                            "WECOM_CLI_CONFIG_DIR":config.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try proc.run()
        let started = ContinuousClock.now
        let file = temp.appendingPathComponent("login.png")
        var displayed = false
        do {
            while proc.isRunning {
                try Task.checkCancellation()
                if !displayed, let data = try? LocalConnector.read(file, max: 1_048_576),
                   !data.isEmpty, let image = NSImage(data: data) {
                    display(image)
                    displayed = true
                    try? fm.removeItem(at: file)
                }
                if ContinuousClock.now - started > .seconds(displayed ? 310 : 45) {
                    throw ExtraSource.Failure("wecom_timeout")
                }
                try await Task.sleep(for: .milliseconds(250))
            }
            try Task.checkCancellation()
            guard proc.terminationStatus == 0, configured(root) else {
                  throw ExtraSource.Failure(displayed ? "wecom_auth" : "network")
            }
        } catch {
            // Hold the refresh lock until the process can no longer publish a
            // credential after the user has dismissed the sheet.
            if proc.isRunning {
                proc.terminate()
                await Task.detached { proc.waitUntilExit() }.value
            }
            if createdForLogin {try? forget(root)}
            throw error
        }
        #endif
    }
}

struct WeComLoginSheet: View {
    let root: URL
    let english: Bool
    let onSuccess: () -> Void
    @Environment(\.deskDismiss) private var dismiss
    @State private var qr: NSImage?
    @State private var status = ""
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                ConnectorLogo(id: "wecom", size: 34)
                Text(english ? "Authorize WeCom" : "企业微信扫码授权").deskFont(.title2.bold())
                Spacer()
                Button(english ? "Cancel" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Group {
                if !status.isEmpty {
                    VStack(spacing: 14) {
                        Image(deskIcon: "exclamationmark.circle").font(.largeTitle).foregroundStyle(.orange)
                        Text(status).multilineTextAlignment(.center)
                        Button(english ? "Try again" : "重新获取") { attempt += 1 }
                    }
                } else if let qr {
                    Image(nsImage: qr).resizable().interpolation(.none).scaledToFit().padding(9)
                        .background(.white, in: .rect(cornerRadius: 12))
                        .accessibilityLabel(english ? "Scan this private QR code with WeCom" : "请使用企业微信扫描此专属二维码")
                } else {
                    ProgressView(english ? "Requesting a QR code…" : "正在获取二维码…")
                }
            }.frame(width: 256, height: 256)
            Text(english
                 ? "Scan with WeCom within five minutes. Verify the organization, bot and permissions on your phone."
                 : "请在 5 分钟内用企业微信扫码，在手机上核对企业、智能机器人和权限范围。")
                .deskFont(.callout).multilineTextAlignment(.center)
            Text(english ? "Keep the QR code private. Never send it to someone else." : "二维码仅供本人使用，请勿转发。")
                .deskFont(.caption).foregroundStyle(.secondary)
        }.padding(DeskSurfaceStyle.contentInset).frame(width: 410)
        .task(id: attempt) {
            qr = nil
            status = ""
            do {
                try await SourceRefresh.shared.authorizeWeCom(root: root) { qr = $0 }
                try Task.checkCancellation()
                onSuccess()
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? ExtraSource.Failure)?.code == "wecom_missing" {
                    status = english ? "The bundled WeCom client is missing. Reinstall MemoraX Work." : "缺少内置企业微信工具，请重新安装 MemoraX Work。"
                } else if (error as? ExtraSource.Failure)?.code == "wecom_disconnect" {
                    status = english ? "Disconnect the existing WeCom account before scanning again." : "请先断开已有的企业微信连接，再重新扫码。"
                } else {
                    status = english ? "Check network access, QR expiration and your organization’s bot policy." : "授权未完成。请检查网络、二维码有效期和企业的机器人使用权限。"
                }
            }
        }
    }
}
