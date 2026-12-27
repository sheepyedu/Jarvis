import JarvisMobileCore
import SwiftUI

struct MobileSettingsView: View {
    @Environment(MobileAppStore.self) private var app
    @AppStorage("voice.engine") private var engine = "codex"
    @State private var disconnecting = false
    private var status: String { app.channelLabel }
    var body: some View {
        VStack(spacing: 0) {
            PageTitle(title: app.t("设置", "Settings")) {
                if app.online, let date = app.lastSync {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.shield")
                        Text(app.t("最近同步", "Synced"))
                        Text(date, style: .time)
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollPage {
                connection
                VStack(spacing: 5) {
                    DisclosureGroup {
                        notifications.padding(.bottom, 8)
                    } label: {
                        heading("bell.fill", app.t("推送通知", "Notifications"), .orange)
                    }
                    Divider()
                    DisclosureGroup {
                        display.padding(.vertical, 8)
                    } label: {
                        heading("circle.lefthalf.filled", app.t("外观、语言与语音", "Display, language & voice"), .purple)
                    }
                    Divider()
                    link("network", app.t("连接与中继", "Network & relay"), .connection)
                    Divider()
                    link("tray.full", app.t("发件箱与诊断", "Outbox & diagnostics"), .diagnostics)
                }.tile(padding: 14)
                VStack(spacing: 5) {
                    link("sparkles", app.t("重看新手指引", "Replay first-use tips"), .lessons)
                    Divider()
                    link("book", app.t("操作指南", "Guides"), .guides)
                }.tile(padding: 14)
                if !app.demo {
                    Button(app.t("断开连接", "Disconnect"), role: .destructive) { disconnecting = true }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .confirmationDialog(app.t("断开与这台 Mac 的连接？", "Disconnect from this Mac?"),
                            isPresented: $disconnecting, titleVisibility: .visible) {
            Button(app.t("断开", "Disconnect"), role: .destructive) { app.disconnect() }
        } message: {
            Text(app.t("保留配对和发件箱。尚未提交的输入内容会清空。", "Pairing and queued changes are kept. Unsubmitted text will be cleared."))
        }
    }
    private func heading(_ icon: String, _ title: String, _ color: Color) -> some View {
        HStack {
            BriefingGlyph(symbol: icon, color: color)
            Text(title).foregroundStyle(Color.primary)
        }.hitArea()
    }
    private var connection: some View {
        VStack(spacing: 15) {
            HStack(spacing: 14) {
                Image(systemName: "desktopcomputer").font(.system(size: 29, weight: .medium)).foregroundStyle(.indigo)
                    .frame(width: 56, height: 56).background(.indigo.opacity(0.1), in: .rect(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 6) {
                    Text(app.hostName).font(.headline)
                    HStack(spacing: 5) {
                        Circle().fill(app.online ? Color.green : .orange).frame(width: 7, height: 7)
                        Text(status)
                        if let rtt = app.rtt { Text("· RTT \(rtt) ms") }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                GlyphButton("arrow.triangle.2.circlepath", app.t("同步", "Sync")) { Task { await app.synchronize() } }
            }
            Divider()
            Button {
                if app.demo { app.disconnect() } else { app.panel = .hosts }
            } label: {
                HStack {
                    Text(app.demo ? app.t("退出演示，连接 Mac", "Exit demo and connect") : app.t("切换或配对 Mac", "Switch or pair Mac"))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }.font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
            }
        }.tile().tourTarget(7)
    }
    private var notifications: some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 10) {
            if app.demo {
                Text(app.t("演示通知只在本机生成。", "Demo alerts are generated on this device."))
            } else if app.mac?.host.relay == nil {
                Text(app.t("要接收远程通知，请先添加中继。", "Add a relay to receive remote notifications."))
            } else if app.pushRegistered {
                Label(app.t("通知已注册", "Registered for notifications"), systemImage: "checkmark.shield")
            } else {
                Button(app.t("启用推送通知", "Enable notifications")) { Task { await app.authorizePush() } }.hitArea()
                Text(app.t("注册前会在应用中检查加密消息。", "Until registration, updates are checked in the app."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Toggle(app.t("锁屏隐藏通知详情", "Hide lock screen previews"), isOn: $app.hidePreview).frame(minHeight: 44)
            Divider()
            Button {
                app.simulatePush()
            } label: {
                Label(app.t("模拟接收一条加密通知", "Test an encrypted notification"), systemImage: "lock.shield").font(
                    .subheadline
                ).hitArea()
            }
            if !app.demo && app.mac?.host.relay != nil {
                Button(app.t("从 Mac 发送测试通知", "Send test from Mac")) {
                    Task {
                        guard let link = app.live,
                            let response = try? await link.request(op: "push.test", opId: UUID().uuidString)
                        else {
                            app.notify(app.t("请检查中继设置。", "Check relay settings."))
                            return
                        }
                        if response.body["delivered"] == "apns" {
                            app.notify(app.t("Apple 已接收推送", "Accepted by Apple"))
                        } else {
                            await app.checkPush(force: true)
                        }
                    }
                }.font(.subheadline).hitArea()
            }
        }.font(.subheadline)
    }
    private var display: some View {
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 15) {
            Picker(app.t("外观", "Appearance"), selection: $app.appearance) {
                ForEach(Appearance.allCases, id: \.self) { mode in Text(mode.label(app.english)).tag(mode) }
            }.pickerStyle(.segmented)
            HStack {
                ForEach(Tone.allCases, id: \.self) { tone in
                    Button {
                        app.tone = tone
                        haptic()
                    } label: {
                        ZStack {
                            if tone == .system {
                                Circle().fill(
                                    AngularGradient(
                                        colors: [.blue, .purple, .red, .orange, .green, .blue], center: .center))
                            } else {
                                Circle().fill(tone.color)
                            }
                            if app.tone == tone {
                                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                            }
                        }.frame(width: 31, height: 31).hitArea().frame(maxWidth: .infinity)
                    }.accessibilityLabel(tone.label(app.english))
                }
            }
            Picker(app.t("语言", "Language"), selection: $app.english) {
                Text("简体中文").tag(false)
                Text("English").tag(true)
            }.pickerStyle(.segmented)
            HStack {
                Text(app.t("语音引擎", "Voice engine"))
                Spacer()
                Picker(app.t("语音引擎", "Voice engine"), selection: $engine) {
                    Text("Codex · 24 kHz").tag("codex")
                    Text(app.t("本地", "Local") + " · 16 kHz").tag("local")
                }.labelsHidden()
            }
        }
    }
    private func link(_ icon: String, _ title: String, _ panel: Panel) -> some View {
        Button {
            app.panel = panel
        } label: {
            HStack {
                BriefingGlyph(symbol: icon, color: app.accent)
                Text(title)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.hitArea()
        }.buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityIdentifier("settings." + panel.rawValue)
    }
}

struct RelayConfiguration: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var token = ""
    @State private var allowLANFallback = true
    @State private var credentialUnavailable = false
    @State private var previousURL = ""
    @State private var error = false
    var body: some View {
        VStack {
            SheetHeader(app.t("连接与中继", "Network & relay"))
            ScrollPage {
                VStack(alignment: .leading, spacing: 8) {
                    Label(app.channelLabel, systemImage: app.state == .connectedLAN && !app.demo ? "wifi" : "cloud")
                        .font(.headline)
                    Text(address.clean.isEmpty && !app.demo
                         ? app.t("这台 Mac 仅使用局域网。填入 Mac 配置的中继地址即可远程连接。",
                                 "This Mac uses the local network only. Enter its relay URL for remote access.")
                         : app.t("默认使用 Mac 配对码中的远程中继。更换服务器前，请先在 Mac 上配置相同地址。",
                                 "The relay in your Mac’s pairing code is preferred. Configure the same address on your Mac before switching."))
                        .font(.footnote).foregroundStyle(.secondary)
                }.tile()
                if app.mac?.host.lan != nil || app.demo {
                    DisclosureGroup(app.t("局域网备用连接", "Local network fallback")) {
                        if !address.clean.isEmpty || app.demo {
                            Toggle(app.t("中继不可用时尝试直连", "Try direct if relay fails"), isOn: $allowLANFallback)
                                .padding(.top, 10)
                        } else {
                            Text(app.t("当前配对仅支持局域网直连。", "This pairing only supports local access."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.tile()
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(app.t("中继地址", "Relay URL")).font(.headline)
                    TextField("https://relay.example.com", text: Binding(
                        get: { address },
                        set: { value in
                            if value != address { token = "" }
                            address = value
                        }
                    )).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().field()
                    SecureField(app.t("访问令牌（可选）", "Access token (optional)"), text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().field()
                    Text(
                        app.t(
                            "令牌只保存至本机钥匙串。更换地址时请重新输入。",
                            "Tokens stay in Keychain. Re-enter the token after changing the URL.")
                    ).font(.footnote).foregroundStyle(.secondary)
                    if error {
                        Text(app.t("检查 HTTPS / WSS 地址与钥匙串权限。", "Check the HTTPS / WSS URL and Keychain access."))
                            .foregroundStyle(.red).font(.footnote)
                    }
                }.tile()
                Button {
                    app.panel = .guides
                } label: {
                    Label(app.t("查看自托管指南", "Self-hosting guides"), systemImage: "book").hitArea()
                }
                if app.demo {
                    Text(app.t("演示模式不连接外部中继。", "Demo mode never contacts a relay.")).foregroundStyle(.secondary)
                } else {
                    Button {
                        save()
                    } label: {
                        Label(app.t("保存并重连", "Save & reconnect"), systemImage: "arrow.clockwise")
                    }.actionStyle().disabled(credentialUnavailable)
                }
            }
        }.onAppear {
            if let record = app.mac {
                previousURL = record.host.relay?.absoluteString ?? ""
                address = previousURL
                allowLANFallback = record.allowLANFallback
                if record.host.relay != nil {
                    do { token = try RelaySecret.get(record.tokenAccount) ?? "" }
                    catch { credentialUnavailable = true; self.error = true }
                }
            }
        }.onDisappear { token = "" }
    }
    private func save() {
        guard !credentialUnavailable, var record = app.mac, let index = app.macs.firstIndex(where: { $0.id == record.id }) else { return }
        do {
            let old = record
            let relay: URL?
            if address.clean.isEmpty {
                relay = nil
            } else {
                guard let value = URL(string: address.clean, encodingInvalidCharacters: false) else {
                    throw MobileProtocolError.invalidEndpoint
                }
                _ = try RelayTransportClient.relayURL(
                    base: value, routingID: MobileCrypto.hostRoutingID(macIK: record.host.ik))
                relay = value
            }
            guard relay != nil || record.host.lan != nil else { throw MobileProtocolError.invalidEndpoint }
            record.host = .init(
                relay: relay, lan: record.host.lan, ik: record.host.ik, pk: record.host.pk, name: record.host.name)
            record.allowLANFallback = allowLANFallback
            if address.clean != previousURL { record.scopedSecrets = true }
            if relay != nil { try RelaySecret.set(token.clean, id: record.tokenAccount) }
            app.macs[index] = record
            dismiss()
            Task {
                await app.resume(record)
                if app.mac == record, old.tokenAccount != record.tokenAccount {
                    try? RelaySecret.set("", id: old.tokenAccount)
                    try? RelaySecret.set("", id: "register-" + old.tokenAccount)
                } else if app.mac == old, let i = app.macs.firstIndex(where: { $0 == record }) {
                    app.macs[i] = old
                }
            }
        } catch { self.error = true }
    }
}

struct MacChooser: View {
    @Environment(MobileAppStore.self) private var app
    var body: some View {
        VStack {
            SheetHeader(app.t("切换 Mac", "Switch Mac"))
            ScrollPage {
                ForEach(app.macs) { mac in
                    Button {
                        if app.mac?.id == mac.id { app.panel = nil } else { Task { await app.resume(mac) } }
                    } label: {
                        HStack {
                            Label(mac.host.name, systemImage: "desktopcomputer")
                            Spacer()
                            if app.mac?.id == mac.id { Image(systemName: "checkmark") }
                        }.hitArea().tile()
                    }
                }
                Button {
                    app.panel = .pairing
                } label: {
                    Label(app.t("配对新的 Mac", "Pair another Mac"), systemImage: "plus")
                }.actionStyle()
            }
        }
    }
}
