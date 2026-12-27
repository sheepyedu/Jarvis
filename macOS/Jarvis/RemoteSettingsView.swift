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
                    Label(app.t("添加服务器","Add server"),systemImage:"plus")
                }.buttonStyle(ConnectorPrimary())
            }
            if let issue = store.problem ?? (problem.isEmpty ? nil : problem) {
                Text(issue).font(.caption).foregroundStyle(Aizuri.danger).textSelection(.enabled)
            }
            ScrollView {
                LazyVStack(spacing:12) {
                    if store.profiles.isEmpty {
                        ContentUnavailableView(app.t("还未添加服务器","No remote servers"),systemImage:"server.rack",
                            description:Text(app.t("选择 SSH 配置或手动添加。连接不会传输本机登录凭据或记忆。",
                                                   "Import an SSH host or add one manually. Local logins and memory stay on this Mac.")))
                            .frame(height:280).frame(maxWidth: .infinity).printSurface(Aizuri.field)
                    }
                    ForEach(store.profiles) { host in
                        RemoteServerCard(host:host,edit:{ editor = host })
                    }
                }.padding(2)
            }.frame(maxHeight:.infinity)
        }
        .onAppear {
            if store.addOnOpen { store.addOnOpen = false; editor = .init(id:UUID().uuidString) }
        }
        .sheet(item:$editor) { host in RemoteProfileEditor(host:host) }
        .sheet(isPresented:$importing, onDismiss: {
            guard let next = importedHost else { return }
            importedHost = nil
            editor = next
        }) {
            VStack(alignment:.leading,spacing:12) {
                SheetHeading(app.t("选择 SSH 主机","Select an SSH host"), "server.rack", tone: Aizuri.accent)
                if candidates.isEmpty { Text(app.t("未找到具体主机别名。","No literal aliases found.")) }
                List(candidates) { item in
                    Button {
                        var selected = item
                        selected.sshEnabled = true
                        importedHost = selected
                        importing = false
                    } label: {
                        HStack { Text(item.label); Spacer(); Text(item.endpoint).foregroundStyle(Aizuri.secondary) }
                    }.buttonStyle(.plain)
                }
                Button(app.t("取消","Cancel")) { importing = false }.keyboardShortcut(.cancelAction)
            }.padding(20).sheetBounds(width: 478, height: 378).sheetTint(Aizuri.accent)
        }
    }
}

struct RemoteProfileEditor: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.dismiss) private var dismiss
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

    private func field(_ label: String, text: Binding<String>, prompt: Text = Text("")) -> some View {
        LabeledContent {
            TextField(label, text: text, prompt: prompt).labelsHidden().insetField()
        } label: {
            Text(verbatim: label).font(.callout).foregroundStyle(Aizuri.secondary)
        }
    }

    private var pinned: Bool { host.hostKeyFingerprint != nil }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            SheetHeading(app.t("远程服务器", "Remote server"), "server.rack", tone: Aizuri.accent,
                         detail: app.t("仅保存密钥文件路径。主机身份由 SSH 核验。",
                                       "Only the key path is saved. SSH verifies the host."))
            ScrollView {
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
                        field(app.t("工作目录", "Workspace"), text: $host.defaultWorkDir)
                        field("CODEX_HOME", text: $host.codexDataDir)
                    }.formStyle(.columns).sheetInset()
                    Toggle(isOn: $host.sshEnabled) {
                        HStack {
                            Label(app.t("允许通过 SSH 连接此服务器","Allow SSH connections to this host"), systemImage: "network")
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
            }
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
                        current.defaultWorkDir = host.defaultWorkDir
                        current.codexDataDir = host.codexDataDir
                        current.sshEnabled = host.sshEnabled
                        edited = current
                    }
                    if RemoteHostStore.shared.save(edited) {
                        if !edited.sshEnabled { RemoteRuntimeClient.shared.disconnect(edited.id) }
                        dismiss()
                    } else { failed = true }
                }.buttonStyle(SheetPrimary()).disabled(!host.valid).keyboardShortcut(.defaultAction)
            }.sheetControls()
        }.padding(22).sheetBounds(width: 522, height: 558).sheetTint(Aizuri.accent)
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
        if stopped { return Aizuri.danger }
        if state.phase == .reconnecting || state.phase == .connecting { return Aizuri.warning }
        return host.contact == .live ? Aizuri.jade : Aizuri.secondary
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
                    Label(reason,systemImage:"exclamationmark.triangle.fill").fontWeight(.medium)
                    if !state.message.isEmpty { Text(state.message).textSelection(.enabled) }
                }
                Spacer()
                Button(app.t("重新连接","Reconnect"),action:test).disabled(!host.sshEnabled || busy)
            }.font(.caption).foregroundStyle(Aizuri.danger).padding(10)
                .background(Aizuri.danger.opacity(0.08),in:.rect(cornerRadius:6))
        } else if state.phase == .reconnecting {
            HStack {
                Label(app.t("网络波动，正在自动重连（第 \(state.attempt) 次）…","Network interrupted. Reconnecting (attempt \(state.attempt))…"), systemImage:"wifi.exclamationmark")
                Spacer()
                Button(app.t("立即重连","Reconnect now"),action:test).disabled(busy)
            }.font(.caption).foregroundStyle(Aizuri.warning)
        } else if state.connectingSlow {
            Label(app.t("连接较慢，正在后台继续连接…","Connecting slowly. Still trying in the background…"),systemImage:"clock")
                .font(.caption).foregroundStyle(Aizuri.warning)
        } else if !issue.isEmpty {
            Text(issue).foregroundStyle(Aizuri.warning).font(.caption).textSelection(.enabled)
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
                Image(systemName: "server.rack").foregroundStyle(color)
                    .frame(width: 24, height: 24).background(color.opacity(0.12), in: .rect(cornerRadius: 5))
                Text(host.label).font(.headline)
                Text(host.endpoint).font(.callout.monospaced()).foregroundStyle(Aizuri.secondary).lineLimit(1)
                Spacer()
                if busy || state.phase == .connecting { ProgressView().controlSize(.small) }
                Button(action:edit) { Image(systemName:"pencil") }.buttonStyle(.plain).disabled(busy)
                Button(role:.destructive) { removing = true } label: { Image(systemName:"trash") }
                    .buttonStyle(.plain).help(app.t("移除","Remove"))
            }
            if let pin = host.hostKeyFingerprint {
                HStack {
                    Text(pin).font(.caption2.monospaced()).textSelection(.enabled)
                    if let version = host.daemonVersion {
                        Text(version).font(.caption2).padding(.horizontal,7).padding(.vertical,3).background(Aizuri.well, in:.rect(cornerRadius:4))
                    }
                }
            }
            HStack {
                ForEach(WorkAgent.remoteCases) { provider in
                    let status = host.detectedAgents[provider]
                    Text(provider.title + (status?.installed == true ? " ✓" : " ○"))
                        .padding(.horizontal,6).padding(.vertical,3).background(Aizuri.well, in:.rect(cornerRadius:4))
                        .help([status?.version,status?.path,status?.login].compactMap{$0}.joined(separator:" · "))
                }
                Spacer()
                Label(app.t("本机记忆：始终关闭","Local memory always off"),systemImage:"lock.shield")
            }.font(.caption).foregroundStyle(Aizuri.secondary)
            banner
            if !stopped && state.phase != .reconnecting {
                Button(app.t("测试连接","Test connection"),action:test)
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(!host.sshEnabled || busy || state.phase == .connecting)
            }
        }.padding(14).printSurface(Aizuri.field)
        .alert(app.t("确认主机指纹？","Trust this SSH fingerprint?"),isPresented:Binding(get:{fingerprint != nil},set:{if !$0 {fingerprint = nil}}),presenting:fingerprint) { pin in
            Button(app.t("取消","Cancel"),role:.cancel) { client.disconnect(host.id) }
            Button(app.t("确认并连接","Trust and connect")) {
                run { try await client.testConnection(host, confirmed:pin) }
            }
        } message: { pin in Text(host.endpoint + "\n" + pin + "\n~/.jarvis-remote/") }
        .alert(app.t("移除服务器？","Remove server?"),isPresented:$removing) {
            Button(app.t("取消","Cancel"),role:.cancel) {}
            Button(app.t("移除","Remove"),role:.destructive) { RemoteHostStore.shared.remove(host.id) }
        } message:{ Text(app.t("将断开本机连接。远端进程可能仍在运行。","Disconnects this Mac. Remote processes may continue running.")) }
    }
}
