import AppKit
import CryptoKit
import SwiftUI

struct MobileSettingsView: View {
    @EnvironmentObject private var app: JarvisStore
    @ObservedObject private var gateway: MobileGateway
    @ObservedObject private var store: MobilePairingStore
    @ObservedObject private var hosts = RemoteHostStore.shared
    @State private var address = ""
    @State private var token = ""
    @State private var deploying = false
    @State private var selectedHost = ""
    @State private var domain = ""
    @State private var apns = MobileAPNsConfig()
    @State private var feedback = ""
    @State private var error = false
    @State private var testedDevice: String?
    @State private var copied = false
    @State private var includeCertificate = false
    @State private var relayOpen = false
    @State private var expiration = 0
    @State private var addingDevice = false
    @State private var advanced = false
    @State private var revokeID: String?
    @State private var expandedDevice: String?

    init() { self.init(gateway: MobileGateway.shared) }

    init(gateway: MobileGateway) {
        self.gateway = gateway
        self.store = gateway.store
    }

    private var showingInvite: Bool { store.enabled && (addingDevice || activeDevices.isEmpty) }

    private var availableHosts: [RemoteServerProfile] {
        hosts.profiles.filter { $0.valid && $0.sshEnabled && $0.contact != .refused && $0.contact != .retired }
    }
    private var activeDevices: [MobilePairedDevice] { store.devices.filter { !$0.revoked } }
    private var status: String {
        guard store.enabled else { return app.t("优先通过远程中继连接，局域网可备用", "Use the relay first, with LAN as a backup") }
        if !gateway.online.isEmpty {
            return app.t("已连接 ", "Connected · ") + String(gateway.online.count) + app.t(" 台设备", " devices")
        }
        var parts = [String]()
        if !store.relayURL.isEmpty {
            parts.append(gateway.relayConnected ? app.t("远程中继已连接", "Relay connected") : app.t("中继连接中", "Connecting to relay"))
        }
        if gateway.port != nil {
            parts.append(store.relayURL.isEmpty ? app.t("仅局域网", "LAN only") : app.t("局域网备用", "LAN backup"))
        }
        if parts.isEmpty { parts.append(app.t("未连接", "Disconnected")) }
        if let value = gateway.latencyMS, gateway.relayConnected || !gateway.online.isEmpty { parts.append("\(value) ms") }
        return parts.joined(separator: " · ")
    }
    private func message(_ zh: String, _ en: String, failed: Bool = false) {
        feedback = app.t(zh, en)
        error = failed
    }
    private func save(_ action: () throws -> Void) {
        do { try action(); feedback = "" }
        catch { message("未能保存，请检查输入或本机存储权限。", "Check your input and local storage permissions.", failed: true) }
    }
    private func rotate(force: Bool = false) {
        guard showingInvite else { return }
        let lan = gateway.lanURL
        guard !lan.isEmpty || !store.relayURL.isEmpty else { return }
        do {
            let prior = store.invitation?.rid
            let uri = try store.pairing(lan: lan, refresh: force)
            if prior != uri.rid { copied = false }
            expiration = max(0, Int(uri.expires) - Int(Date().timeIntervalSince1970))
        } catch { message("无法生成二维码，请检查连接地址。", "Check the connection address to create a QR code.", failed: true) }
    }
    private func copyInvitation() {
        rotate()
        guard let value = store.invitation else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        copied = board.setString(value.link, forType: .string)
        let change = board.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if board.changeCount == change { board.clearContents() }
            if store.invitation?.rid == value.rid { copied = false }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if store.storageError {
                    Text(app.t("无法安全读取配对资料，手机连接已关闭。请检查本机文件权限。",
                               "Mobile access is off because pairing data could not be read securely. Check file permissions."))
                        .font(.callout).foregroundStyle(Aizuri.danger).fixedSize(horizontal: false, vertical: true)
                }
                if !feedback.isEmpty {
                    Label(feedback, systemImage: error ? "exclamationmark.circle" : "checkmark.circle")
                        .font(.callout).foregroundStyle(error ? Aizuri.danger : app.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if store.enabled {
                    if showingInvite { pairing }
                    if !activeDevices.isEmpty { devices }
                    if gateway.lanError {
                        Label(app.t("局域网暂不可用，正在重试。请检查「本地网络」权限和 Wi-Fi。", "Retrying LAN access. Check Local Network permission and Wi-Fi."), systemImage:"wifi.exclamationmark")
                            .font(.callout).foregroundStyle(Aizuri.warning).fixedSize(horizontal:false,vertical:true)
                    }
                    DisclosureGroup(isExpanded: $advanced) {
                        VStack(spacing: 10) { connection; certificate }.padding(.top, 8)
                    } label: {
                        Label(app.t("远程连接与推送", "Remote access and notifications"), systemImage:"network")
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text(store.relayURL.isEmpty ? app.t("可选", "Optional") : status)
                            .font(.caption).foregroundStyle(Aizuri.secondary)
                    }.sheetInset(12)
                } else if !store.storageError {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(app.t("从 Mac 接着做", "Continue from your Mac"), systemImage: "iphone.and.arrow.forward")
                            .font(.headline)
                        Text(app.t("在手机上继续对话、查看记忆或更新待办。开启后，用手机上的奇异点扫码即可。", "Continue chats, browse memories and update to-dos. Turn on access, then scan with Oddot on your phone."))
                            .foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                        Label(store.relayURL.isEmpty ? app.t("可配置中继，也可仅在本地使用", "Set up a relay or keep it local")
                              : app.t("已配置中继 · ", "Relay · ") + (URLComponents(string: store.relayURL)?.host ?? ""), systemImage:"checkmark.shield")
                            .font(.caption).foregroundStyle(app.accent)
                    }.frame(maxWidth:.infinity, alignment:.leading).sheetInset()
                }
            }.padding(3).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Aizuri.ink).tint(app.accent)
        .onAppear {
            address = store.relayURL
            token = store.accessToken
            apns = store.apns
            selectedHost = availableHosts.first?.id ?? ""
            domain = URLComponents(string: address)?.host ?? ""
            rotate()
        }
        .onChange(of: gateway.port) { _, _ in rotate() }
        .onChange(of: store.enabled) { _, enabled in
            addingDevice = false
            copied = false
            if enabled { rotate() } else { advanced = false; expandedDevice = nil }
        }
        .onChange(of: activeDevices.map(\.id)) { before, after in
            copied = false
            if after.count > before.count {
                addingDevice = false
                message("已配对。可以直接在手机上使用奇异点。", "Paired. Oddot is ready on your phone.")
            } else if after.isEmpty { rotate() }
        }
        .alert(app.t("移除这台设备？", "Remove this device?"), isPresented: Binding(
            get: { revokeID != nil }, set: { if !$0 { revokeID = nil } }
        ), presenting: revokeID) { id in
            Button(app.t("移除", "Remove"), role: .destructive) {
                save { try store.revoke(deviceID: id) }
                expandedDevice = nil
            }
            Button(app.t("取消", "Cancel"), role: .cancel) {}
        } message: { _ in
            Text(app.t("这台设备会立即断开，再次连接需重新扫码。", "This device will disconnect and must pair again."))
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                guard showingInvite else { continue }
                if let value = store.invitation, Double(value.expires) > Date().timeIntervalSince1970 {
                    expiration = max(0, Int(value.expires) - Int(Date().timeIntervalSince1970))
                } else { rotate() }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SheetHeading(app.t("启用手机端连接", "Enable Mobile Companion"), "iphone.gen3", tone: app.accent)
                HStack(spacing: 6) {
                    Circle().fill(store.enabled && (gateway.port != nil || gateway.relayConnected) ? Aizuri.jade : Aizuri.secondary)
                        .frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(verbatim: status).font(.caption).foregroundStyle(Aizuri.secondary)
                }.padding(.leading, 50).accessibilityElement(children: .combine)
            }
            Spacer()
            Toggle(app.t("启用手机端连接", "Enable Mobile Companion"), isOn: Binding(
                get: { store.enabled }, set: { enabled in save { try store.setEnabled(enabled) } }))
                .labelsHidden().toggleStyle(.switch).tint(app.accent).disabled(store.storageError || deploying)
                .accessibilityIdentifier("mobile.enabled")
        }.sheetInset()
    }

    private var pairing: some View {
        HStack(alignment: .center, spacing: 18) {
            Group {
                if let qr = store.qrImage {
                    Image(nsImage: qr).interpolation(.none).resizable().scaledToFit()
                        .accessibilityLabel(app.t("一次性配对二维码", "Single-use pairing QR code"))
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "qrcode.viewfinder").font(.system(size: 35)).foregroundStyle(app.accent)
                        Text(app.t("等待连接地址", "Waiting for address")).foregroundStyle(Aizuri.secondary).font(.caption)
                    }
                }
            }.frame(width: 176, height: 176).padding(6)
                // Keep the code's own white quiet zone intact in both appearances.
                .printSurface(store.qrImage == nil ? Aizuri.well : Aizuri.daylight, edge: Aizuri.outline)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(app.t("扫码配对", "Pair your phone")).font(.headline)
                    Spacer(minLength: 4)
                    AizuriRegister()
                }
                instruction("1", app.t("用手机上的奇异点扫码", "Scan with Oddot on your phone."))
                instruction("2", app.t("核对 Mac 名称和指纹后连接", "Verify the Mac name and fingerprint."))
                Text(verbatim: SHA256.hash(data: store.macIK).prefix(12).map { String(format:"%02X", $0) }.joined(separator:" "))
                    .font(.caption.monospaced()).foregroundStyle(Aizuri.secondary).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true).padding(7)
                    .printSurface(Aizuri.well, radius: Aizuri.smallRadius)
                if store.relayURL.isEmpty {
                    Button(app.t("使用远程中继", "Set up remote relay")) {
                        advanced = true; relayOpen = true
                    }.buttonStyle(.link).tint(app.accent)
                } else if !store.accessToken.isEmpty {
                    Button(app.t("复制中继令牌", "Copy relay token"), systemImage:"key") {
                        let board = NSPasteboard.general
                        board.clearContents()
                        board.setData(Data(), forType:.init("org.nspasteboard.ConcealedType"))
                        board.setData(Data(), forType:.init("org.nspasteboard.TransientType"))
                        if board.setString(store.accessToken, forType:.string) {
                            let stamp = board.changeCount
                            message("令牌已复制，请在手机确认页粘贴。60 秒后自动清除。", "Paste into the confirmation screen. Clipboard clears in 60 seconds.")
                            Task { @MainActor in
                                try? await Task.sleep(for:.seconds(60))
                                if board.changeCount == stamp { board.clearContents() }
                            }
                        }
                    }.buttonStyle(.link).tint(app.accent)
                }
                if store.invitation != nil {
                    Text(app.t("仅可用一次 · ", "One use · ") + String(format: "%d:%02d", expiration / 60, expiration % 60))
                        .font(.caption.monospacedDigit()).foregroundStyle(Aizuri.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { qrButtons }
                    VStack(alignment: .leading, spacing: 6) { qrButtons }
                }.controlSize(.small).buttonStyle(QuietPill(compact: true))
                if !activeDevices.isEmpty {
                    Button(app.t("取消添加", "Cancel pairing")) {
                        addingDevice = false
                        store.cancelPairing()
                        copied = false
                    }.buttonStyle(.link).tint(app.accent).accessibilityIdentifier("mobile.cancelPair")
                }
            }
        }.sheetInset()
    }
    @ViewBuilder private var qrButtons: some View {
        Button(app.t("刷新二维码", "Refresh QR"), systemImage: "arrow.clockwise") { rotate(force: true) }
            .disabled(store.invitation == nil)
        Button(copied ? app.t("已复制", "Copied") : app.t("复制配对链接", "Copy link"), systemImage: copied ? "checkmark" : "link") {
            copyInvitation()
        }.disabled(store.invitation == nil).help(app.t("链接含一次性密钥，请勿转发。", "This link contains a one-time secret. Do not share it."))
    }
    private func instruction(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(number).font(.caption.weight(.semibold)).foregroundStyle(Aizuri.onAction)
                .frame(width: 18, height: 18).background(Aizuri.action, in: Circle())
            Text(verbatim: text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var connection: some View {
        DisclosureGroup(isExpanded: $relayOpen) {
            VStack(alignment: .leading, spacing: 10) {
                Text(app.t("配对和重连时优先使用中继。中继不可达时可回退到局域网。更换地址后需要重新配对。",
                           "Pair and reconnect through the relay first. LAN is a fallback. Pair again after changing the address."))
                    .font(.callout).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("https://relay.example.com", text: $address).insetField()
                    .accessibilityLabel(app.t("中继地址", "Relay URL")).autocorrectionDisabled()
                SecureField(app.t("访问令牌（可选）", "Access token (optional)"), text: $token).insetField()
                HStack {
                    if !store.relayURL.isEmpty {
                        Label(gateway.relayConnected ? app.t("中继已连接", "Relay connected") : app.t("正在连接中继", "Connecting to relay"),
                              systemImage: gateway.relayConnected ? "checkmark.circle" : "arrow.triangle.2.circlepath")
                            .font(.caption).foregroundStyle(Aizuri.secondary)
                    }
                    Spacer()
                    Button(app.t("保存连接", "Save connection")) {
                        save { try store.configure(relayURL: address, accessToken: token) }
                        rotate()
                    }.buttonStyle(SheetPrimary()).disabled(deploying)
                }
                if !availableHosts.isEmpty {
                    Divider()
                    Text(app.t("一键部署到已有 SSH 服务器", "Deploy to an existing SSH server")).font(.headline)
                    Picker(app.t("服务器", "Server"), selection: $selectedHost) {
                        ForEach(availableHosts) { host in Text(verbatim: host.label).tag(host.id) }
                    }
                    TextField(app.t("已解析至服务器的域名", "Domain pointing to this server"), text: $domain).insetField()
                    if store.apns.complete {
                        Toggle(app.t("部署时通过 SSH 上传所选 APNs 私钥到此服务器", "Send the selected APNs key to this host over SSH"),
                               isOn: $includeCertificate).font(.callout)
                    }
                    HStack {
                        Text(app.t("部署 Linux 中继并启用 HTTPS。", "Deploy a Linux relay with HTTPS."))
                            .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if deploying { ProgressView().controlSize(.small) }
                        Button(app.t("一键部署", "Deploy")) { deploy() }
                            .buttonStyle(SheetPrimary())
                            .disabled(deploying || hosts.profile(selectedHost) == nil || domain.isEmpty)
                    }
                }
                Divider()
                DisclosureGroup(app.t("两分钟自托管指南", "Two-minute self-hosting guide")) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Cloudflare Workers").font(.callout.weight(.medium))
                        Text(app.t("在 relay/cloudflare 目录登录 Cloudflare 并部署。复制返回的 workers.dev 地址，粘贴到上方。",
                                   "Sign in and deploy from relay/cloudflare. Paste the returned workers.dev URL above."))
                        Text("npm ci && npx wrangler login && npm run deploy").font(.caption.monospaced()).textSelection(.enabled)
                        Text("Docker").font(.callout.weight(.medium))
                        Text(app.t("把域名解析到 VPS，在 relay/server 复制 .env.example 为 .env，填写 RELAY_DOMAIN 和可选令牌。",
                                   "Point a domain at your VPS. In relay/server copy .env.example to .env and set RELAY_DOMAIN and an optional token."))
                        Text("docker compose up -d --build").font(.caption.monospaced()).textSelection(.enabled)
                        Text(app.t("保存 HTTPS 地址后重新扫码。启用令牌时，手机也需单独填写同一令牌。",
                                   "Save the HTTPS URL and scan again. Enter the same token separately on the phone if enabled."))
                    }.padding(10).printSurface(Aizuri.well, radius: Aizuri.smallRadius)
                        .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.top, 10)
        } label: {
            HStack {
                Label(app.t("连接与自托管", "Connection & self-hosting"), systemImage: "network").font(.headline)
                Spacer()
                Text(store.relayURL.isEmpty ? app.t("仅局域网", "LAN only") : URLComponents(string: store.relayURL)?.host ?? "")
                    .font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(Aizuri.secondary)
            }
        }.padding(12).printSurface()
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(app.t("已配对设备", "Paired devices") + " · \(activeDevices.count)", systemImage: "iphone.and.arrow.forward").font(.headline)
                Spacer()
                if !addingDevice {
                    Button(app.t("添加设备", "Add device"), systemImage:"plus") {
                        feedback = ""
                        addingDevice = true
                        rotate(force: true)
                    }.buttonStyle(QuietPill(compact: true)).accessibilityIdentifier("mobile.add")
                }
            }
            ForEach(activeDevices) { device in
                Divider()
                deviceRow(device)
            }
        }.sheetInset()
    }
    private func deviceRow(_ device: MobilePairedDevice) -> some View {
        let online = gateway.online.contains(device.id)
        return DisclosureGroup(isExpanded: Binding(get: {expandedDevice == device.id},
            set: { expandedDevice = $0 ? device.id : nil })) {
            deviceControls(device).padding(.top, 8)
        } label: {
            HStack {
                Image(systemName: device.name.localizedCaseInsensitiveContains("ipad") ? "ipad" : "iphone").foregroundStyle(app.accent)
                Text(verbatim: device.name).fontWeight(.medium).lineLimit(1)
                Text(online ? (gateway.relayed.contains(device.id) ? app.t("远程中继", "Relay") : app.t("局域网", "LAN")) : app.t("离线", "Offline"))
                    .font(.caption).foregroundStyle(online ? Aizuri.jade : Aizuri.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Aizuri.well, in: Capsule())
                Spacer()
                Text(app.t("最近活跃 ", "Last active ") + device.lastSeenAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(Aizuri.secondary)
            }
        }
    }
    private func deviceControls(_ device: MobilePairedDevice) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker(app.t("Work 最高权限", "Maximum Work access"), selection: Binding(
                get: { device.maxAccess },
                set: { value in save { try store.policy(deviceID: device.id, maxAccess: value, allowPrivateMemory: device.allowPrivateMemory) } })
            ) {
                Text(app.t("只读", "Read only")).tag(MobileAccess.restricted)
                Text(app.t("工作区写入", "Workspace write")).tag(MobileAccess.workspace)
                Text(app.t("完全访问", "Full access")).tag(MobileAccess.full)
            }.pickerStyle(.segmented).tint(app.accent)
            // Older paired clients can still have a grant. Only offer to revoke it.
            if device.allowPrivateMemory {
                Button(app.t("撤销旧版私密记忆权限", "Revoke legacy private memory access"), systemImage: "lock") {
                    save { try store.policy(deviceID: device.id, maxAccess: device.maxAccess, allowPrivateMemory: false) }
                }.buttonStyle(QuietPill(compact: true)).controlSize(.small)
            }
            HStack {
                Button(app.t("发送加密测试通知", "Send encrypted test"), systemImage: "bell.badge") {
                    testedDevice = device.id
                    Task {
                        defer { testedDevice = nil }
                        do {
                            let result = try await gateway.push.test(deviceID: device.id)
                            if result.mobileString("delivered") == "queued" {
                                message("已加入加密离线队列。", "Added to the encrypted queue.")
                            } else { message("已提交至 APNs。", "Submitted to APNs.") }
                        } catch { message("请检查中继地址、访问令牌和推送配置。", "Check the relay, access token and push settings.", failed: true) }
                    }
                }.buttonStyle(QuietPill(compact: true)).disabled(testedDevice != nil || store.relayURL.isEmpty)
                if testedDevice == device.id { ProgressView().controlSize(.small) }
                Spacer()
                Button(role: .destructive) { revokeID = device.id } label: {
                    Label(app.t("移除设备", "Remove device"), systemImage: "xmark.shield").foregroundStyle(Aizuri.danger)
                }.buttonStyle(QuietPill(compact: true))
            }.controlSize(.small)
        }
    }
    private var certificate: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 9) {
                Text(app.t("私钥路径只保存在本机。使用自托管推送时，在中继上配置同一密钥与标识，再切换到 APNs 模式。",
                           "Only the path is saved on this Mac. Configure the key and IDs on your relay before switching it to APNs mode."))
                    .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField(app.t("私钥路径 (.p8)", "Key path (.p8)"), text: $apns.keyPath).insetField()
                    Button(app.t("选择…", "Choose…")) {
                        let panel = NSOpenPanel()
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let path = panel.url?.path, path.hasSuffix(".p8") { apns.keyPath = path }
                    }.buttonStyle(QuietPill(compact: true))
                }
                HStack {
                    TextField("Key ID", text: $apns.keyID).insetField()
                    TextField("Team ID", text: $apns.teamID).insetField()
                }
                TextField("Bundle ID", text: $apns.bundleID).insetField()
                HStack {
                    Toggle(app.t("使用沙盒环境", "Use sandbox"), isOn: $apns.useSandbox)
                    Spacer()
                    Button(app.t("保存配置", "Save settings")) { save { try store.configure(apns: apns) } }
                        .buttonStyle(SheetPrimary())
                }
            }.padding(.top, 9)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(store.apns.complete ? app.t("APNs 证书状态：本机资料已齐", "APNs credentials saved locally")
                                           : app.t("APNs 证书状态：待补齐", "APNs credentials pending"),
                      systemImage: "lock.shield").font(.headline)
                if !store.apns.complete {
                    Text(store.relayURL.isEmpty ? app.t("手机上线后自动同步。配置中继可启用加密离线队列。",
                                                         "Sync resumes when the phone connects. Add a relay to queue encrypted alerts.")
                        : app.t("当前使用加密离线队列，手机上线自动同步。", "Alerts queue encrypted and sync when the phone reconnects."))
                        .font(.caption).foregroundStyle(Aizuri.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(12).printSurface()
    }

    private func deploy() {
        guard let host = hosts.profile(selectedHost), !deploying else { return }
        deploying = true
        message("正在部署中继…", "Deploying relay…")
        Task {
            defer { deploying = false }
            do {
                let access = token
                let result = try await MobileRelayDeployment.run(host: host, domain: domain, token: access,
                    certificate: includeCertificate ? store.apns : nil)
                try store.configure(relayURL: result, accessToken: access)
                token = access
                includeCertificate = false
                address = result
                rotate()
                message("中继已部署，地址已保存。", "Relay deployed. Address saved.")
            } catch {
                message("部署未完成，请检查 SSH 主机、域名和 Docker 环境。", "Check your SSH host, domain and Docker setup.", failed: true)
            }
        }
    }
}
