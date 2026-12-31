import SwiftUI

struct RemoteSettingsView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var store = RemoteHostStore.shared
    @State private var editor: RemoteServerProfile?
    @State private var candidates: [RemoteServerProfile] = []
    @State private var importing = false
    @State private var importedHost: RemoteServerProfile?
    @State private var problem = ""
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Button(app.t("导入 ~/.ssh/config", "Import ~/.ssh/config")) {
                    do {
                        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
                        problem = ""
                        candidates = SSHConfigImporter.parse(try String(contentsOf:file,encoding:.utf8))
                        importing = true
                    } catch { problem = error.localizedDescription }
                }
                Spacer()
                Button { editor = .init(id:UUID().uuidString) } label: {
                    Label(app.t("添加服务器","Add server"),deskIcon:"plus")
                }.buttonStyle(.deskPrimary)
            }.deskActionGroup()
            Text(app.t("SSH 服务器用于远程 Codex 同步与手机端中继部署。本机登录凭据与记忆仅留在 Mac 本地。",
                       "SSH hosts are used for Remote Codex sync and Mobile Relay deployment. Local logins and memory stay on this Mac."))
                .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let issue = store.problem ?? (problem.isEmpty ? nil : problem) {
                Text(issue).deskFont(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            DeskScrollView {
                LazyVStack(spacing:12) {
                    if store.profiles.isEmpty {
                        ContentUnavailableView(app.t("还未添加服务器","No remote servers"),deskIcon:"server.rack",
                            description:Text(app.t("导入 ~/.ssh/config 或手动添加 SSH 主机，用于远程 Codex 同步与手机端中继部署。",
                                                   "Import ~/.ssh/config or add an SSH host for Remote Codex sync and Mobile Relay deployment.")))
                            .frame(height:280)
                    }
                    ForEach(store.profiles) { host in
                        RemoteServerCard(host:host,edit:{ editor = host })
                    }
                }.padding(2)
            }.deskSheetScroll(.top, inset: 16).frame(maxHeight:.infinity)
        }
        .onAppear {
            if store.addOnOpen { store.addOnOpen = false; editor = .init(id:UUID().uuidString) }
        }
        .deskSheet(item:$editor) { host in RemoteProfileEditor(host:host) }
        .deskSheet(isPresented:$importing, onDismiss: {
            guard let next = importedHost else { return }
            importedHost = nil
            editor = next
        }) {
            VStack(alignment:.leading,spacing:12) {
                SheetHeading(app.t("选择 SSH 主机","Select an SSH host"), "server.rack", tone: .indigo)
                if candidates.isEmpty { Text(app.t("未找到具体主机别名。","No literal aliases found.")) }
                List(candidates) { item in
                    Button {
                        var selected = item
                        selected.sshEnabled = true
                        importedHost = selected
                        importing = false
                    } label: {
                        HStack { Text(item.label); Spacer(); Text(item.endpoint).foregroundStyle(.secondary) }
                    }.deskButtonCursors(.plain)
                }.deskNativeScrollBar()
                Button(app.t("取消","Cancel")) { importing = false }.keyboardShortcut(.cancelAction)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
            }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 478, height: 378)
        }
    }
}

struct RemoteProfileEditor: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.deskDismiss) private var dismiss
    @State private var host: RemoteServerProfile
    @State private var portText: String
    @State private var failed = false

    init(host: RemoteServerProfile) {
        _host = State(initialValue: host)
        _portText = State(initialValue: String(host.port))
    }

    static func parsedPort(_ text: String) -> Int? {
        guard text.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int(text), (1...65535).contains(port) else { return nil }
        return port
    }

    private var pinned: Bool { host.hostKeyFingerprint != nil }

    private func field(_ label: String, text: Binding<String>, prompt: Text? = nil) -> some View {
        LabeledContent(label) {
            TextField("", text: text, prompt: prompt).labelsHidden().accessibilityLabel(label)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            SheetHeading(app.t("远程服务器", "Remote server"), "server.rack", tone: .indigo,
                         detail: app.t("用于远程 Codex 同步与手机端中继部署。仅保存密钥文件路径，主机身份由 SSH 核验。",
                                       "Used for Remote Codex sync and Mobile Relay deployment. Only the key path is saved; SSH verifies the host."))
            DeskScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Form {
                        field(app.t("显示名称", "Display name"), text: $host.label)
                        Group {
                            field(app.t("SSH 别名", "SSH alias"), text: $host.sshAlias)
                            field(app.t("主机名", "Host name"), text: $host.hostname)
                            field(app.t("端口", "Port"), text: Binding(
                                get: { portText }, set: { portText = $0; host.port = Self.parsedPort($0) ?? 0 }
                            ))
                            field(app.t("用户名", "User"), text: $host.username)
                            field("IdentityFile", text: $host.identityFile, prompt: Text("~/.ssh/id_ed25519"))
                            field("ProxyJump", text: $host.proxyJump)
                        }.disabled(pinned)
                        field("CODEX_HOME", text: $host.codexDataDir)
                    }.formStyle(.columns).textFieldStyle(.desk).sheetInset()
                    Toggle(isOn: $host.sshEnabled) {
                        HStack {
                            Label(app.t("允许通过 SSH 连接此服务器","Allow SSH connections to this host"), deskIcon: "network")
                            Spacer()
                        }
                    }.toggleStyle(.switch).sheetInset(12)
                    if Self.parsedPort(portText) == nil {
                        SheetNote(app.t("端口必须是 1–65535 的整数。", "Enter a port from 1 to 65535."), warning: true)
                    } else if host.label.isEmpty || host.hostname.isEmpty {
                        SheetNote(app.t("请填写显示名称和主机名。", "Enter a display name and host name."))
                    } else if !host.valid {
                        SheetNote(app.t("请检查 SSH 字段，目录需以 ~ 或 / 开头。", "Check the SSH fields and use paths starting with ~ or /."), warning: true)
                    }
                }.padding(2)
            }.deskSheetScroll()
            if failed {
                SheetNote(app.t("未能保存，请检查配置及本地写入权限。", "Couldn’t save. Check the configuration and local write access."), warning: true)
            }
            HStack {
                Spacer()
                Button(app.t("取消","Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(app.t("保存","Save")) {
                    // A launch check may have refreshed identity and agent data while the editor was open.
                    var edited = host
                    if var current = RemoteHostStore.shared.profile(host.id), current.connectionKey == host.connectionKey {
                        current.label = host.label
                        current.codexDataDir = host.codexDataDir
                        current.sshEnabled = host.sshEnabled
                        edited = current
                    }
                    if RemoteHostStore.shared.save(edited) {
                        if !edited.sshEnabled { RemoteRuntimeClient.shared.disconnect(edited.id) }
                        dismiss()
                    } else { failed = true }
                }.buttonStyle(.deskPrimary).disabled(!host.valid).keyboardShortcut(.defaultAction)
            }.deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }.padding(DeskSurfaceStyle.contentInset).sheetBounds(width: 522, height: 558)
            .onChange(of: host) { _, _ in failed = false }
    }
}

private struct RemoteServerCard: View {
    @EnvironmentObject private var app: JarvisStore
    let host: RemoteServerProfile
    let edit: () -> Void
    @State private var busy = false
    @State private var issue = ""
    @ObservedObject private var store = RemoteHostStore.shared
    @State private var removing = false
    @State private var fingerprint: String?
    private let client = RemoteRuntimeClient.shared
    private var state: RemoteHostRuntimeState { store.runtimeState(host.id) }
    private var stopped: Bool {
        state.phase == .failed || !SshReconnectLadder.isRetryable(state.phase) || host.contact == .refused
    }
    private var color: Color {
        if stopped { return .red }
        if state.phase == .reconnecting || state.phase == .connecting { return .orange }
        return host.contact == .live ? .green : .secondary
    }
    private var reason: String {
        switch state.phase {
        case .authRequired: return app.t("登录失败，已停止重连。请检查 SSH 密钥和账号权限。","Sign-in failed. Check SSH keys and account access before reconnecting.")
        case .hostKeyChanged: return app.t("主机指纹已改变，连接已暂停。请核实服务器身份。","The SSH fingerprint changed. Verify the server before reconnecting.")
        case .serverReplaced: return app.t("远端服务身份已改变，已停止连接。请核实服务器。","The service identity changed. Verify the server before reconnecting.")
        default: return app.t("连接已停止。请检查服务器和网络。","Connection stopped. Check the server and your network.")
        }
    }
    @ViewBuilder private var banner: some View {
        if stopped {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Label(reason,deskIcon:"exclamationmark.triangle.fill").fontWeight(.medium)
                    if !state.message.isEmpty { Text(state.message).textSelection(.enabled) }
                }
                Spacer()
                Button(app.t("重新连接","Reconnect"),action:test).disabled(!host.sshEnabled || busy)
            }.deskFont(.caption).foregroundStyle(.red).padding(10)
                .background(.red.opacity(0.08),in:.rect(cornerRadius:9))
        } else if state.phase == .reconnecting {
            HStack {
                Label(app.t("网络波动，正在自动重连（第 \(state.attempt) 次）…","Network interrupted. Reconnecting (attempt \(state.attempt))…"), deskIcon:"wifi.exclamationmark")
                Spacer()
                Button(app.t("立即重连","Reconnect now"),action:test).disabled(busy)
            }.deskFont(.caption).foregroundStyle(.orange)
        } else if state.connectingSlow {
            Label(app.t("连接较慢，正在后台继续连接…","Connecting slowly. Still trying in the background…"),deskIcon:"clock")
                .deskFont(.caption).foregroundStyle(.orange)
        } else if !issue.isEmpty {
            Text(issue).foregroundStyle(.orange).deskFont(.caption).textSelection(.enabled)
        }
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true; issue = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch { issue = error.localizedDescription }
        }
    }
    private func test() {
        run {
            if host.hostKeyFingerprint == nil {
                fingerprint = try await client.probe(host)
            } else { try await client.testConnection(host) }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Circle().fill(color).frame(width:8,height:8)
                Text(host.label).deskFont(.headline)
                Text(host.endpoint).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if busy || state.phase == .connecting { ProgressView().controlSize(.small) }
                Button(action:edit) { Image(deskIcon:"pencil") }.deskBarControl(side: 24).disabled(busy)
                    .accessibilityLabel(app.t("编辑","Edit"))
                Button(role:.destructive) { removing = true } label: { Image(deskIcon:"trash") }
                    .deskBarControl(side: 24).help(app.t("移除","Remove"))
            }
            if let pin = host.hostKeyFingerprint {
                HStack {
                    Text(pin).font(.caption2.monospaced()).textSelection(.enabled)
                    if let version = host.daemonVersion {
                        Text(version).deskFont(.caption2).padding(.horizontal,7).padding(.vertical,3).background(.quaternary,in:Capsule())
                    }
                }
            }
            HStack(spacing: 8) {
                Label(host.resolvedCodexHome ?? host.codexDataDir, deskIcon: "folder")
                    .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                if host.syncRemoteCodex {
                    Text(app.t("远程 Codex", "Remote Codex"))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
            }.deskFont(.caption).foregroundStyle(.secondary)
            banner
            if !stopped && state.phase != .reconnecting {
                Button(app.t("测试连接","Test connection"),action:test)
                    .buttonStyle(.deskPrimary).controlSize(.small)
                    .disabled(!host.sshEnabled || busy || state.phase == .connecting)
            }
        }.padding(14).background(.quaternary.opacity(0.55),in:.rect(cornerRadius:13))
        .deskAlert(app.t("确认主机指纹？","Trust this SSH fingerprint?"),isPresented:Binding(get:{fingerprint != nil},set:{if !$0 {fingerprint = nil}}),presenting:fingerprint) { pin in
            DeskAlertButton(app.t("取消","Cancel"),role:.cancel) { client.disconnect(host.id) }
            DeskAlertButton(app.t("确认并连接","Trust and connect")) {
                run { try await client.testConnection(host, confirmed:pin) }
            }
        } message: { pin in Text(host.endpoint + "\n" + pin + "\n~/.jarvis-remote/") }
        .deskAlert(app.t("移除服务器？","Remove server?"),isPresented:$removing) {
            DeskAlertButton(app.t("取消","Cancel"),role:.cancel) {}
            DeskAlertButton(app.t("移除","Remove"),role:.destructive) { RemoteHostStore.shared.remove(host.id) }
        } message:{ Text(app.t("将断开本机 SSH 连接，不影响远端主机上的文件或已部署的中继服务。","Disconnects this Mac’s SSH session without changing files or deployed relays on the remote host.")) }
    }
}
