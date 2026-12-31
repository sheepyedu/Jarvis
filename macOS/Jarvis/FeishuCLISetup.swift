import AppKit
import SwiftUI
import Darwin

/// The CLI owns credentials. Only display metadata, an identity stamp and an
/// ephemeral browser link cross the private setup pipe.
struct FeishuCLIStatus: Decodable {
    let state: String
    let version, name, profile, appID, stamp: String?
    let profiles, missing, chatMissing: [String]?
    let bound: Bool?
}

private struct FeishuCLIEvent: Decodable {
    let page, phase, error: String?
    let feishu: FeishuCLIStatus?
}

struct FeishuCLISetup: View {
    @EnvironmentObject private var app: JarvisStore
    let instance: String
    let purpose: String
    let expectedAccount: String
    let usesToken: Bool
    let legacy: Bool
    let connected: () -> Void
    let loadChats: () -> Void
    let resetSelection: () -> Void
    @State private var info: FeishuCLIStatus?
    @State private var error = ""
    @State private var page: URL?
    @State private var phase = ""
    @State private var task: Task<Void, Never>?
    @State private var process: Process?
    @State private var confirmDisconnect = false

    private func t(_ zh: String, _ en: String) -> String { app.t(zh, en) }
    private var connectorSetup: Bool { purpose == "account" }
    private var console: URL {
        let base = URL(string: "https://open.feishu.cn/app")!
        guard let id = info?.appID, id.range(of: #"^cli_[a-zA-Z0-9]+$"#, options: .regularExpression) != nil else { return base }
        return base.appendingPathComponent(id).appendingPathComponent("auth")
    }
    private var hasBinding: Bool {
        let home = ConnectorBridge.home.appendingPathComponent(ConnectorAccount.folder(instance))
        return !usesToken && FileManager.default.fileExists(atPath: home.appendingPathComponent("global-cli.json").path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let info, let version = info.version {
                Label("lark-cli  \(version)", deskIcon: "terminal").font(.callout.monospaced())
                if let profiles = info.profiles, profiles.count > 1 {
                    DeskPicker(t("配置", "Profile"), selection: Binding(get: { info.profile ?? "" }, set: {
                        resetSelection()
                        start("status", profile: $0)
                    })) {
                        ForEach(profiles, id: \.self) { Text(verbatim: $0).tag($0) }
                    }.disabled(task != nil)
                }
                if let name = info.name, !name.isEmpty {
                    Label(name, deskIcon: "person.crop.circle").deskFont(.headline)
                }
                if let profile = info.profile, !profile.isEmpty {
                    Text(verbatim: profile).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(progressLabel)
                    Spacer()
                    if let page {
                        Button(t("重新打开", "Reopen")) { NSWorkspace.shared.open(page) }
                    }
                    Button(t("取消", "Cancel")) { cancel() }
                }.deskActionGroup()
            } else {
                if !error.isEmpty {
                    Text(failure).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if ["install_cli_first","cli_incompatible","cli_install_failed"].contains(error) {
                        Text(t("从 GitHub 下载飞书官方 CLI，经校验后仅安装到本应用目录。无需 npm。首次配置会打开浏览器，登录后请核对账号。",
                               "Download and verify the official CLI from GitHub for this app only. No npm required. First-time setup opens your browser. Verify the account after sign-in."))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(t("安装并连接飞书", "Install and connect Feishu")) { start("install") }
                                .buttonStyle(.deskPrimary)
                            Link(t("查看官方安装说明", "Installation guide"), destination: URL(string: "https://github.com/larksuite/cli")!)
                        }.deskActionGroup()
                    } else if ["missing_scope","invalid_scope"].contains(error) {
                        Link(t("打开飞书开放平台", "Open Feishu Console"), destination: console)
                    }
                }
                if let info, info.state != "disconnected" {
                    details(info)
                }
                HStack {
                    if let info, ["ready","connected","login","permission","setup"].contains(info.state) {
                        Button(buttonLabel(info.state)) { start("connect", profile: info.profile) }
                            .buttonStyle(.deskPrimary)
                    }
                    Button(t("重新检测", "Check again")) { start("status") }
                    if legacy && !hasBinding && !usesToken {
                        Button(t("沿用原 CLI 配置", "Use previous CLI")) {
                            if connectorSetup { loadChats() } else { connected() }
                        }
                    }
                    Spacer()
                    if connectorSetup && hasBinding {
                        Button(t("断开连接", "Disconnect")) { confirmDisconnect = true }.deskButtonCursors(.link)
                    }
                }.deskActionGroup()
                if connectorSetup, let info, ["ready", "connected"].contains(info.state) {
                    Divider()
                    HStack {
                        Text(t("聊天同步（可选）", "Chat sync (optional)")).deskFont(.headline)
                        Spacer()
                        Button(t("选择同步会话", "Choose chats to sync")) {
                            start("connect", profile: info.profile, forChats: true)
                        }
                    }
                    if let missing = info.chatMissing, !missing.isEmpty {
                        Text(t("选择会话时需要补充以下权限。", "Choosing chats will request these additional permissions."))
                        Text(verbatim: missing.joined(separator: "  ")).font(.caption.monospaced()).deskSelectableText()
                    }
                }
            }
        }
        .onAppear { start("status") }
        .onDisappear { cancel() }
        .deskAlert(t("断开飞书 CLI 连接？", "Disconnect Feishu CLI?"), isPresented: $confirmDisconnect) {
            DeskAlertButton(t("取消", "Cancel"), role: .cancel) {}
            DeskAlertButton(t("断开", "Disconnect"), role: .destructive) { start("disconnect") }
        } message: {
            Text(t("仅解除 MemoraX Work 的绑定，保留本机资料和全局 CLI 登录。", "Only unlink MemoraX Work. Local files and the global CLI session will be kept."))
        }
    }

    @ViewBuilder private func details(_ info: FeishuCLIStatus) -> some View {
        if info.state == "changed" {
            Text(t("账号已变更，请切回原飞书账号或另建连接。", "Account changed. Restore the original account or add another connection."))
        } else {
            if info.state == "setup" {
                Text(t("请在飞书页面创建应用，然后继续登录。", "Create an app on the Feishu website, then sign in."))
            } else if info.state == "login" {
                Text(t("请在浏览器中登录飞书。", "Sign in to Feishu in your browser."))
            } else if info.bound == true {
                Label(t("已连接", "Connected"), deskIcon: "checkmark.circle").foregroundStyle(.secondary)
            }
            if connectorSetup && ["ready", "connected"].contains(info.state) {
                Text(t("完成配置后可在「记忆 → 资料」导入文档和会议纪要。已有的聊天同步设置会保留。",
                       "Finish setup to import documents and meeting notes in Memory → Materials. Existing chat sync settings stay unchanged."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let missing = info.missing, !missing.isEmpty {
                Text(t("本次操作需要以下权限。授权会更新该全局配置，并一并申请已有权限。",
                       "This action needs the permissions below. Authorization updates this CLI profile and requests its existing permissions too."))
                Text(verbatim: missing.joined(separator: "  ")).font(.caption.monospaced()).deskSelectableText()
            }
            if info.appID != nil && error.isEmpty && (info.state == "permission" || !connectorSetup) {
                Link(t("在飞书开放平台检查应用权限", "Check app permissions in Feishu"), destination: console)
                    .deskFont(.callout)
            }
            if usesToken {
                Text(t("确认后此连接将改用 CLI，原凭据保留在本机。", "Confirming switches this connection to CLI and keeps the saved credentials."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func buttonLabel(_ state: String) -> String {
        switch state {
        case "setup": return t("配置并连接飞书", "Set up Feishu")
        case "login": return t("登录飞书", "Sign in to Feishu")
        case "permission": return t("补充授权并继续", "Grant access and continue")
        default: return connectorSetup ? t("完成配置", "Finish setup") : t("确认账号并继续导入", "Confirm and resume import")
        }
    }

    private var progressLabel: String {
        switch phase {
        case "install": return t("正在下载并校验飞书 CLI…", "Downloading and verifying Feishu CLI…")
        case "setup": return t("请在浏览器配置飞书应用", "Set up the app in your browser")
        case "login": return t("等待飞书授权", "Waiting for authorization")
        default: return t("正在检查飞书连接…", "Checking Feishu…")
        }
    }

    private var failure: String {
        switch error {
        case "install_cli_first": return t("未找到飞书 CLI。", "Feishu CLI was not found.")
        case "cli_incompatible": return t("当前飞书 CLI 版本不兼容。", "This Feishu CLI version is incompatible.")
        case "cli_install_failed": return t("未能下载、校验或安装。请检查网络与可用空间后重试，也可手动安装后重新检测。",
                                           "Installation or verification failed. Check network and disk space, or install manually and check again.")
        case "missing_scope", "invalid_scope": return t("权限不足。请确认飞书应用已开通并发布所需权限，再重新授权。", "Enable and publish the requested permissions in Feishu, then authorize again.")
        case "account_changed": return t("飞书账号已变更。请切回原账号，再重新检测。", "Restore the original account and check again.")
        case "sync_busy": return t("另一项授权正在进行，请稍后重试。", "Another authorization is in progress. Retry shortly.")
        case "timeout": return t("授权超时，请重试。", "Authorization timed out. Retry.")
        case "cancelled": return t("已取消，可重新连接。", "Cancelled. You can reconnect.")
        case "disconnected": return t("已断开 MemoraX Work 连接。", "MemoraX Work disconnected.")
        default: return t("未能完成连接，请检查飞书授权和网络后重试。", "Check Feishu access and your network, then retry.")
        }
    }

    private func cancel() {
        task?.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
        task = nil
        page = nil
        error = "cancelled"
    }

    private func start(_ action: String, profile: String? = nil, forChats: Bool = false) {
        guard task == nil else { return }
        error = ""
        phase = action == "install" ? "install" : ""
        page = nil
        let request = SetupRequest(source: instance, operation: "feishu_cli_" + action,
            account: expectedAccount, purpose: forChats ? "chat" : purpose, profile: profile, stamp: info?.stamp)
        if action == "status" || action == "install" { info = nil }
        task = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    task = nil
                    process = nil
                    page = nil
                }
            }
            guard !Task.isCancelled else { return }
            guard let url = Bundle.main.executableURL, ConnectorRuntime.installed else {
                error = "runtime"
                return
            }
            let child = Process()
            let input = Pipe(), output = Pipe()
            child.executableURL = url
            child.arguments = ConnectorAccount.arguments(instance, "--setup")
            child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            do {
                let data = try JSONEncoder().encode(request.wireRequest())
                try child.run()
                process = child
                try writer.write(contentsOf: data)
                try writer.close()
                for try await line in output.fileHandleForReading.bytes.lines {
                    try Task.checkCancellation()
                    let event = try JSONDecoder().decode(FeishuCLIEvent.self, from: Data(line.utf8))
                    if let link = event.page, let target = URL(string: link), target.scheme == "https" {
                        page = target
                        phase = event.phase ?? ""
                        NSWorkspace.shared.open(target)
                    } else if let status = event.feishu {
                        info = status
                        if status.state == "connected" {
                            ConnectorHub.shared.refresh()
                            if forChats { loadChats() } else { connected() }
                        } else if status.state == "disconnected" {
                            resetSelection()
                            ConnectorHub.shared.refresh()
                            error = "disconnected"
                        }
                        return
                    } else {
                        error = event.error ?? "runtime"
                        return
                    }
                }
                if !Task.isCancelled { self.error = "runtime" }
            } catch {
                if child.isRunning { child.terminate() }
                if !Task.isCancelled { self.error = "runtime" }
            }
        }
    }
}
