import CryptoKit
import JarvisMobileCore
import SwiftUI
import Security
import OSLog

enum AppTab: String, CaseIterable {
    case jarvis, work, memory, settings
    var icon: String {
        switch self {
        case .jarvis: "sparkles"
        case .work: "terminal"
        case .memory: "square.stack.3d.up"
        case .settings: "gearshape"
        }
    }
    func name(_ en: Bool) -> String {
        switch self {
        case .jarvis: "Jarvis"
        case .work: "Work"
        case .memory: en ? "Memory" : "记忆"
        case .settings: en ? "Settings" : "设置"
        }
    }
}
enum Panel: String, Identifiable {
    case voice, history, launch, work, guides, lessons, conflict, held, diagnostics, people, pairing, connection, hosts
    var id: String { rawValue }
}

struct SavedMac: Codable, Identifiable, Equatable {
    let id: String
    var host: MobileHost
    // The old preferLAN flag actually controlled whether a LAN endpoint was
    // included at all. Preserve explicit relay-only and LAN-only records.
    var allowLANFallback = true
    var scopedSecrets = true

    init(id: String, host: MobileHost) {
        self.id = id
        self.host = host
    }

    private enum CodingKeys: String, CodingKey {
        case id, host, allowLANFallback, scopedSecrets, preferLAN
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        host = try values.decode(MobileHost.self, forKey: .host)
        allowLANFallback = try values.decodeIfPresent(Bool.self, forKey: .allowLANFallback)
            ?? values.decodeIfPresent(Bool.self, forKey: .preferLAN) ?? true
        scopedSecrets = try values.decodeIfPresent(Bool.self, forKey: .scopedSecrets) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(host, forKey: .host)
        try values.encode(allowLANFallback, forKey: .allowLANFallback)
        try values.encode(scopedSecrets, forKey: .scopedSecrets)
    }

    // Never send a token or push registration proof to a replacement relay.
    var tokenAccount: String {
        guard scopedSecrets, let relay = host.relay else { return id }
        let digest = SHA256.hash(data: Data(relay.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return id + "." + digest
    }
    var url: URL { URL.applicationSupportDirectory.appending(path: "Outbox/" + id + ".json") }
    var previewURL: URL { URL.cachesDirectory.appending(path: "JarvisPreview/" + id + ".bin") }
    var endpoint: MobileHost {
        .init(
            relay: host.relay, lan: allowLANFallback || host.relay == nil ? host.lan : nil,
            ik: host.ik, pk: host.pk, name: host.name)
    }
}

@MainActor @Observable final class MobileAppStore {
    var english: Bool { didSet { saveSetting(english, "english") } }
    var appearance: Appearance { didSet { saveSetting(appearance.rawValue, "appearance") } }
    var tone: Tone { didSet { saveSetting(tone.rawValue, "tone") } }
    var accent: Color { tone.color }
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }
    var onboarding: Int?
    var tab: AppTab = .jarvis
    var desk: DeskMode = .chat
    var panel: Panel?
    var tour: Int?
    var autoHints = true
    var learned: Set<TourArea> = []
    private var savedDrafts: [String: String] = [:]
    var todoDraft = ""
    var workDraft = ""
    @ObservationIgnored private var loadID = UUID()
    var draft = ""
    var selectedChat: String?
    var selectedWork: String?
    var demo = false
    var route = ""
    var invitation: PairingURI?
    var pairingBusy = false
    var pairingError = ""
    var channelLabel: String {
        if demo { return t("演示", "Demo") }
        switch state {
        case .connectedLAN: return t("局域网直连", "Local network")
        case .connectedRelay: return t("远程中继", "Remote relay")
        case .connecting: return t("连接中", "Connecting")
        case .reconnecting: return t("重连中", "Reconnecting")
        default: return t("未连接", "Offline")
        }
    }
    var message: String?
    var review: MobileDailyReview?
    var thread: MobileChat?
    var stream = [String: String]()
    var queue: SyncOutboxEngine = .init()
    var data: SyncSnapshot { queue.snapshot }
    var transport: (any MobileTransportProtocol)?
    var live: RelayTransportClient? { transport as? RelayTransportClient }
    var macs = [SavedMac]()
    var mac: SavedMac?
    var hostName: String { demo ? "Mac Studio" : mac?.host.name ?? t("未连接", "Disconnected") }
    var state: MobileConnectionState = .disconnected
    var online: Bool { state == .connectedLAN || state == .connectedRelay }
    var lastSync: Date?
    var rtt: Int?
    var degraded = false
    var offline = false
    @ObservationIgnored private var offlineSince: TimeInterval?
    var lastFailure: String?
    var hidePreview = true {
        didSet { if !demo { shared?.set(hidePreview, forKey: "hideLockscreenPreview") } }
    }
    var pushRegistered = false
    var pushPreview: MobileNotificationPayload?
    var voice: VoiceController?
    // An authenticated offline notification belongs to exactly one paired computer.
    private var pendingRoute: (deviceID: String, path: String)?
    func routeNotification(_ path: String, deviceID: String) {
        guard deviceID == mac?.id, !demo else { return }
        if online {
            pendingRoute = nil
            navigate(path)
        } else {
            pendingRoute = (deviceID, path)
        }
    }
    func deliverPendingRoute() {
        guard let pending = pendingRoute, online else { return }
        pendingRoute = nil
        if pending.deviceID == mac?.id { navigate(pending.path) }
    }
    var held: [OutboxMutation] { queue.pending.filter { $0.status == .needsConfirmation } }
    var conflicts: [MobileSyncConflict] {
        queue.conflicts.filter { c in !queue.pending.contains { $0.id == c.opId && $0.isPrivate } }
    }
    var activeChat: MobileChat? { data.chats.first { $0.id == selectedChat } }
    var messages: [MobileChatEntry] {
        let saved = thread?.id == selectedChat ? thread?.entries ?? [] : []
        return saved.isEmpty
            ? activeChat?.entries ?? []
            : saved
                + (activeChat?.entries ?? []).filter { row in
                    queue.pending.contains { $0.id == row.id }
                }
    }
    var activeWork: MobileWorkSession? { data.workSessions.first { $0.id == selectedWork } }
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var statesTask: Task<Void, Never>?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var reveal = CalmStatusReveal()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var newsID = UUID()
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private let prefs = UserDefaults.standard
    @ObservationIgnored let keys = MobileKeychain()
    @ObservationIgnored let shared = UserDefaults(suiteName: "group.local.jarvis.mobile")
    @ObservationIgnored var pushToken: Data?
    @ObservationIgnored var polling = false
    @ObservationIgnored var lastPushCheck = Date.distantPast

    init(arguments: [String] = CommandLine.arguments) {
        func value(_ key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let defaults = UserDefaults.standard
        let preview = arguments.contains("--demo") || value("--ui-route") != nil
        english = value("--locale").map { $0 == "en" } ?? (defaults.object(forKey: "english") as? Bool ?? false)
        appearance =
            Appearance(rawValue: value("--color-scheme") ?? defaults.string(forKey: "appearance") ?? "") ?? .system
        tone = Tone(rawValue: defaults.string(forKey: "tone") ?? "") ?? .system
        if preview {
            route = value("--ui-route") ?? "home-aurora"
            useDemo()
            openRoute(route)
        } else {
            if let bytes = defaults.data(forKey: "macs"),
                let list = try? JSONDecoder().decode([SavedMac].self, from: bytes)
            {
                macs = list.filter { UUID(uuidString: $0.id) != nil }
                mac = macs.first { $0.id == defaults.string(forKey: "lastMac") }
            }
            hidePreview = shared?.object(forKey: "hideLockscreenPreview") as? Bool ?? true
            shared?.set(hidePreview, forKey: "hideLockscreenPreview")
            loadHints()
            onboarding = mac == nil ? (macs.isEmpty ? 0 : 1) : nil
            if mac != nil, let index = prefs.object(forKey: "tour") as? Int, index >= 0 { showTour(index) }
        }
    }

    private func saveSetting(_ value: Any, _ key: String) {
        if !demo { prefs.set(value, forKey: key) }
    }
    func notify(_ text: String) {
        let id = UUID()
        newsID = id
        message = text
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            if newsID == id { message = nil }
        }
    }
    func openRoute(_ path: String) {
        switch path {
        case "onboarding-welcome": onboarding = 0
        case "onboarding-pair": onboarding = 1
        case "onboarding-ready": onboarding = 2
        case "tour-home": showTour(0)
        case "tour-voice": showTour(1)
        case "tour-work": showTour(5)
        case "tour-gate": showTour(8)
        case "tour-memory": showTour(6)
        case "tour-todo": showTour(2)
        case "tour-review": showTour(3)
        case "tour-dream": showTour(4)
        case "tour-settings": showTour(7)
        case "tour-library": tab = .settings; panel = .lessons
        case "home-chat": selectedChat = data.chats.first?.id
        case "home-voice-listening", "home-voice-high-latency": panel = .voice
        case "home-todos": desk = .tasks
        case "home-review": desk = .review
        case "home-dream": desk = .dream
        case "work-list", "work-detail", "work-launch":
            tab = .work
            selectedWork = data.workSessions.first?.id
            panel = path == "work-list" ? nil : path == "work-detail" ? .work : .launch
        case "memory-overview", "memory-people":
            tab = .memory
            if path == "memory-people" { panel = .people }
        case "settings", "guides", "diagnostics", "connection":
            tab = .settings
            panel = Panel(rawValue: path)
        case "sync-conflict":
            desk = .tasks
            if let row = data.todos.first {
                _ = try? queue.enqueue(
                    op: "todo.update",
                    body: [
                        "todo_id": .string(row.id),
                        "patch": ["text": .string(t("周五与设计组核对发布清单", "Review the release list with design on Friday"))],
                    ], baseRev: 5)
            }
            panel = .conflict
        case "weak-network-banner", "outbox-held":
            if path == "weak-network-banner" {
                state = .reconnecting
                _ = reveal.update(healthy: false, now: ProcessInfo.processInfo.systemUptime - 3)
                updateHealth()
                for text in [t("整理访谈", "Sort interviews"), t("检查周报", "Check report")] {
                    _ = try? queue.enqueue(op: "todo.create", body: ["text": .string(text)])
                }
            } else {
                tab = .work
                _ = try? queue.enqueue(
                    op: "work.launch",
                    body: [
                        "agent": "codex", "cwd": "~/Projects/Jarvis", "access": "workspaceWrite",
                        "prompt": .string(t("更新项目依赖并运行回归测试", "Update dependencies and run regression tests")),
                    ], now: Date().addingTimeInterval(-1080))
                panel = .held
            }
        default: break
        }
    }

    func useDemo() {
        resetSession()
        demo = true
        autoHints = route.hasPrefix("onboarding-") || route.hasPrefix("tour-") || route.isEmpty
        learned = []
        mac = nil
        let snapshot = DemoDesk.snapshot(english)
        let link = DemoDesk.transport(snapshot)
        transport = link
        queue = SyncOutboxEngine(snapshot: snapshot, transport: link)
        state = .connectedLAN
        lastSync = Date()
        rtt = 36
        if started { Task { await startDemo(link) } }
    }
    private func startDemo(_ link: LoopbackTransport) async {
        try? await link.connect()
        if online { try? await queue.drain() }
    }

    func start() async {
        guard !started else { return }
        started = true
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.updateHealth()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        if let link = transport as? LoopbackTransport {
            await startDemo(link)
        } else if let mac {
            await resume(mac)
        }
    }
    private func updateHealth() {
        let visible = reveal.update(healthy: online || (!demo && mac == nil), now: ProcessInfo.processInfo.systemUptime)
        if degraded != visible { degraded = visible }
        let now = ProcessInfo.processInfo.systemUptime
        if online || mac == nil { offlineSince = nil } else if offlineSince == nil { offlineSince = now }
        let prolonged = now - (offlineSince ?? now) >= 15
        if offline != prolonged { offline = prolonged }
    }

    private func resetSession() {
        session = UUID()
        statesTask?.cancel()
        eventTask?.cancel()
        voice?.stop()
        voice = nil
        if let old = transport { Task { await old.disconnect() } }
        transport = nil
        state = .disconnected
        queue.detach()
        queue = .init()
        draft = ""
        savedDrafts.removeAll()
        workDraft = ""
        todoDraft = ""
        loadID = UUID()
        selectedChat = nil
        selectedWork = nil
        thread = nil
        stream.removeAll()
        review = nil
        lastSync = nil
        rtt = nil
        lastFailure = nil
        pendingRoute = nil
        pushPreview = nil
        pushRegistered = false
        syncing = false
        lastPushCheck = .distantPast
        reveal = .init()
        degraded = false
        offline = false
        offlineSince = nil
        tour = nil
        panel = nil
        desk = .chat
        tab = .jarvis
    }
    private func saveMacs() {
        prefs.set(try? JSONEncoder().encode(macs), forKey: "macs")
        prefs.set(mac?.id, forKey: "lastMac")
    }
    func disconnect() {
        let wasDemo = demo
        resetSession()
        route = ""
        demo = false
        loadHints()
        mac = nil
        onboarding = 1
        if !wasDemo {
            saveMacs()
        } else if let bytes = prefs.data(forKey: "macs") {
            macs = (try? JSONDecoder().decode([SavedMac].self, from: bytes)) ?? []
        }
    }
    func revoke(_ record: SavedMac) {
        if mac?.id == record.id { disconnect() }
        macs.removeAll { $0.id == record.id }
        try? keys.remove(deviceID: record.id)
        for account in Set([record.id, record.tokenAccount]) {
            try? RelaySecret.set("", id: account)
            try? RelaySecret.set("", id: "register-" + account)
        }
        shared?.removeObject(forKey: "unlockedOnly." + record.id)
        try? FileManager.default.removeItem(at: record.url)
        try? FileManager.default.removeItem(at: record.previewURL)
        saveMacs()
        notify(t("此设备的授权已撤销", "Device access revoked"))
    }

    func parse(_ text: String) {
        guard !pairingBusy else { return }
        do {
            invitation = try PairingURI(text.clean)
            pairingError = ""
        } catch {
            invitation = nil
            pairingError = pairingMessage(error, at: .invitation)
        }
    }

    enum PairingStep { case invitation, identity, token, connection, outbox }

    #if DEBUG && targetEnvironment(simulator)
    // This fixed sandbox file is an opt-in simulator fixture. Bind it to one
    // exact relay. Never import credentials from a URL, pasteboard or argument.
    static func consumeTestToken(for relay: URL?) -> String {
        guard CommandLine.arguments.contains("--relay-token-file") else { return "" }
        struct Fixture: Decodable { let relay: String; let token: String }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-relay-token.json")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let relay,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? 0) <= 8192,
              let data = try? Data(contentsOf: url), let fixture = try? JSONDecoder().decode(Fixture.self, from: data),
              fixture.relay == relay.absoluteString,
              !fixture.token.contains(where: { $0.isNewline }) else { return "" }
        return fixture.token.clean
    }
    #endif

    // Never surface server text, URLs, QR contents, credentials or device ids.
    func pairingMessage(_ error: Error, at step: PairingStep) -> String {
        if step == .identity || step == .token {
            let status = (error as? MobileKeychain.Failure)?.status ?? (error as? RelaySecret.Failure)?.status
            let kind = step == .identity ? t("设备身份", "Device identity") : t("中继令牌", "Relay token")
            switch status {
            case errSecMissingEntitlement:
                return t("\(kind)无法访问钥匙串（-34018）。请检查应用签名与权限。", "\(kind) cannot access Keychain (-34018). Check app signing and entitlements.")
            case errSecInteractionNotAllowed, errSecNotAvailable:
                return t("\(kind)暂时不可用。请解锁手机后重试。", "\(kind) unavailable. Unlock your iPhone and retry.")
            case let code?:
                return t("\(kind)钥匙串访问失败（\(code)）。", "\(kind) Keychain error (\(code)).")
            case nil:
                return t("无法读取\(kind)，请重新配对。原有本地数据已保留。", "Could not read \(kind). Pair again. Existing local data is kept.")
            }
        }
        if step == .outbox {
            return t("无法打开本机发件箱。请解锁并检查储存空间后重试。", "Cannot open the local outbox. Unlock the phone and check storage.")
        }
        switch error {
        case MobileProtocolError.expired:
            return t("配对码已过期，请在 Mac 重新生成。", "Pairing code expired. Generate a new one on your Mac.")
        case MobileProtocolError.invalidEndpoint:
            return t("连接地址无效，请检查 Mac 端的中继或直连设置。", "Invalid endpoint. Check the relay or direct connection on your Mac.")
        case MobileProtocolError.invalidProof, MobileProtocolError.untrustedPeer, MobileProtocolError.invalidHello:
            return t("未能验证 Mac 身份。请在 Mac 上重新生成配对码并核对指纹。", "Could not verify your Mac. Generate a new code and check its fingerprint.")
        case MobileProtocolError.revoked:
            return t("Mac 已撤销授权，请重新配对。", "Mac access was revoked. Pair again.")
        case MobileTransportError.hostOffline:
            return t("中继尚未连接到 Mac。请打开 Mac 上的 Jarvis 并启用手机连接。", "The relay cannot reach your Mac. Open Jarvis and enable mobile access.")
        case MobileTransportError.timeout:
            return t("连接超时。请确认 Mac 在线并重新生成配对码。", "Connection timed out. Check that your Mac is online and generate a new code.")
        case let urlError as URLError:
            switch urlError.code {
            case .timedOut:
                return t("网络连接超时。请确认 Mac 在线，检查中继设置。", "Network timeout. Check that your Mac is online and verify relay settings.")
            case .notConnectedToInternet, .networkConnectionLost:
                return t("网络已断开，请恢复连接后重试。", "Network disconnected. Reconnect and retry.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                return t("中继证书验证失败。请检查服务器证书与设备时间。", "Relay certificate verification failed. Check its certificate and your clock.")
            case .userAuthenticationRequired, .badServerResponse:
                return t("服务器拒绝连接，请核对中继地址和访问令牌。", "Server rejected the connection. Verify the relay URL and token.")
            default:
                return t("无法连接服务器（\(urlError.code.rawValue)），请核对地址与网络。", "Cannot reach the server (\(urlError.code.rawValue)). Check the address and network.")
            }
        default:
            return step == .invitation
                ? t("配对码无效，请在 Mac 重新生成。", "Invalid code. Generate a new one on your Mac.")
                : t("未能建立加密连接。请核对 Mac 配对页面和中继设置。", "Could not establish an encrypted connection. Check Mac pairing and relay settings.")
        }
    }

    static func retryablePairingFailure(_ error: Error) -> Bool {
        switch error {
        case MobileTransportError.closed, MobileTransportError.timeout, MobileTransportError.offline:
            return true
        case let url as URLError:
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost].contains(url.code)
        default:
            let failure = error as NSError
            return failure.domain == NSPOSIXErrorDomain &&
                [ECONNRESET, EPIPE, ETIMEDOUT, ENOTCONN].contains(Int32(clamping: failure.code))
        }
    }

    static func establishPairing(expires: Int64, connect: () async throws -> Void) async throws {
        try Task.checkCancellation()
        guard Double(expires) > Date().timeIntervalSince1970 else { throw MobileProtocolError.expired }
        do { try await connect() }
        catch {
            guard !Task.isCancelled, retryablePairingFailure(error) else { throw error }
            try await Task.sleep(for: .milliseconds(350))
            try Task.checkCancellation()
            guard Double(expires) > Date().timeIntervalSince1970 else { throw MobileProtocolError.expired }
            try await connect()
        }
    }

    func pair(_ uri: PairingURI, token: String) async {
        guard !pairingBusy else { return }
        pairingBusy = true
        pairingError = ""
        defer { pairingBusy = false }
        let id = UUID().uuidString
        let identity = MobileIdentity()
        let record = SavedMac(id: id, host: MobileHost(uri))
        let secret = uri.relay == nil ? "" : token.clean
        let link = RelayTransportClient(pairing: uri, identity: identity, deviceID: id, relayToken: secret)
        var step = PairingStep.identity
        var storedIdentity = false
        var storedToken = false
        do {
            try keys.store(identity: identity, deviceID: id)
            storedIdentity = true
            if !secret.isEmpty {
                step = .token
                try RelaySecret.set(secret, id: record.tokenAccount)
                storedToken = true
            }
            step = .connection
            try await Self.establishPairing(expires: uri.exp) {
                do { try await link.connect() }
                catch {
                    // Stop the generic reconnect timer before the one permitted
                    // retry. Reuse this client, identity and Core's pairWasSent.
                    await link.disconnect()
                    throw error
                }
            }
            let pushKey = try await link.pushKey()
            do { try protectPushKey(pushKey, id: id) } catch {
                notify(t("共享钥匙串不可用，通知将隐藏详情。", "Shared Keychain unavailable. Notifications will stay private."))
            }
            if demo, let bytes = prefs.data(forKey: "macs") {
                macs = try JSONDecoder().decode([SavedMac].self, from: bytes)
            }
            macs.append(record)
            saveMacs()
            step = .outbox
            try await activate(record, link, identity: identity)
            guard live === link else { return }
            invitation = nil
            onboarding = 2
        } catch {
            await link.disconnect()
            if !macs.contains(where: { $0.id == id }) {
                if storedIdentity { try? keys.remove(deviceID: id) }
                if storedToken { try? RelaySecret.set("", id: record.tokenAccount) }
            }
            #if DEBUG && targetEnvironment(simulator)
            let code = (error as? MobileKeychain.Failure)?.status ?? (error as? RelaySecret.Failure)?.status
            let reason = Int(code ?? Int32(clamping: (error as NSError).code))
            Logger(subsystem: "local.jarvis.mobile", category: "Pairing").error("Failed step=\(String(describing: step), privacy: .public) code=\(reason, privacy: .public)")
            #endif
            pairingError = pairingMessage(error, at: step)
        }
    }
    func resume(_ record: SavedMac) async {
        var step = PairingStep.identity
        do {
            guard let identity = try keys.identity(deviceID: record.id) else { throw MobileProtocolError.untrustedPeer }
            step = .token
            let token = record.host.relay == nil ? nil : try RelaySecret.get(record.tokenAccount)
            let link = RelayTransportClient(host: record.endpoint, identity: identity, deviceID: record.id, relayToken: token)
            step = .outbox
            try await activate(record, link, identity: identity)
        } catch {
            let reason = pairingMessage(error, at: step)
            if transport == nil { onboarding = 1; pairingError = reason }
            else { notify(reason) }
        }
    }
    private func activate(_ record: SavedMac, _ link: RelayTransportClient, identity: MobileIdentity) async throws {
        let receipts = ReceiptLink(base: link) { [weak self, weak link] local, permanent in
            guard let self, let link, self.live === link else { return }
            if let draft = self.savedDrafts.removeValue(forKey: local) { self.savedDrafts[permanent] = draft }
            if self.selectedChat == local { self.selectedChat = permanent }
        }
        // Restore a paired, protected preview and overlay pending local edits before
        // awaiting the WebSocket. A cache miss never blocks an offline outbox.
        let preview = MobilePreviewCache(url: record.previewURL, deviceID: record.id,
                                         macIK: record.host.ik, identity: identity)
        let engine = try SyncOutboxEngine(fileURL: record.url, transport: receipts, preview: preview)
        let deferred = pendingRoute?.deviceID == record.id ? pendingRoute : nil
        let resumedStep = mac?.id == record.id && deferred == nil ? tour : nil
        resetSession()
        pendingRoute = deferred
        demo = false
        loadHints()
        route = ""
        mac = record
        saveMacs()
        hidePreview = shared?.object(forKey: "hideLockscreenPreview") as? Bool ?? true
        transport = link
        queue = engine
        lastSync = engine.previewSavedAt
        onboarding = nil
        // Set the lesson before awaiting network activity. A later push always wins.
        if let resumedStep { showTour(resumedStep) }
        let epoch = session
        let events = await link.events()
        let states = await link.connectionStates()
        guard session == epoch else { return }
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self, self.session == epoch, !Task.isCancelled else { return }
                if event.op.hasPrefix("voice.") {
                    self.voice?.receive(event)
                    continue
                }
                if event.op == "device.revoke_notice" {
                    self.revoke(record)
                    return
                }
                do {
                    let before = engine.cursor
                    try await engine.receive(event)
                    guard self.session == epoch else { return }
                    self.lastSync = Date()
                    if let cursor = event.cursor, cursor <= before { continue }
                    self.handleChat(event)
                } catch {
                    guard self.session == epoch else { return }
                    do { try await engine.rehydrate() }
                    catch {
                        if self.session == epoch {
                            self.lastFailure = self.t("同步中断，将自动重试", "Sync interrupted. Retrying automatically.")
                        }
                    }
                }
            }
        }
        statesTask = Task { [weak self] in
            for await value in states {
                guard let self, self.session == epoch, !Task.isCancelled else { return }
                self.state = value
                if value == .revoked {
                    self.revoke(record)
                    return
                }
                if self.online {
                    await self.synchronize()
                    if self.session == epoch { await self.voice?.resume() }
                } else {
                    self.voice?.pipeline.connectionLost()
                }
            }
        }
        try? await link.connect()
    }

    func synchronize(periodic: Bool = false) async {
        guard !syncing else { return }
        if demo {
            state = .connectedLAN
            await drain()
            return
        }
        guard let link = live else { return }
        if !online {
            try? await link.connect()
            return
        }
        let epoch = session
        let engine = queue
        syncing = true
        defer { if epoch == session { syncing = false } }
        do {
            let initialCursor = engine.cursor
            try await engine.synchronize()
            guard session == epoch else { return }
            lastSync = Date()
            // A lost final event creates no sequence gap. Re-read the active
            // chat only when reconciliation caught new data, not on every tick.
            let caughtUp = initialCursor != engine.cursor
            if prefs.string(forKey: "tone") == nil { tone = data.preferences.tone }
            if prefs.string(forKey: "appearance") == nil { appearance = data.preferences.appearance }
            if prefs.object(forKey: "english") == nil { english = data.preferences.language.hasPrefix("en") }
            await drain()
            guard session == epoch else { return }
            if let id = mac?.id, shared?.bool(forKey: "unlockedOnly." + id) != true, let key = try? await link.pushKey(),
                session == epoch
            {
                try? protectPushKey(key, id: id)
            }
            deliverPendingRoute()
            if let id = selectedChat, !periodic || caughtUp {
                if activeChat == nil && !queue.pending.contains(where: {
                    $0.id == id || $0.body["chat_id"]?.string == id
                }) {
                    stream[id] = nil
                    chooseChat(nil)
                } else {
                    if activeChat?.running == false { stream[id] = nil }
                    await loadChat(id)
                }
            }
            guard session == epoch else { return }
            await measureRTT()
            guard session == epoch else { return }
            await checkPush()
        } catch { if session == epoch { lastFailure = t("同步中断，将自动重试", "Sync interrupted. Retrying automatically.") } }
    }

    func measureRTT() async {
        guard !demo, let link = live else { return }
        let epoch = session
        let start = ProcessInfo.processInfo.systemUptime
        if (try? await link.request(.init(kind: .ping, op: "ping"))) != nil, session == epoch {
            rtt = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            voice?.pipeline.observeRTT(Double(rtt ?? 0))
        }
    }

    @discardableResult
    func submit(_ op: String, _ body: MobileBody, rev: Int? = nil, risk: Bool = false) -> String? {
        do {
            let id = try queue.enqueue(op: op, body: body, baseRev: rev, highRisk: risk)
            haptic()
            if online { Task { await drain() } }
            return id
        } catch {
            notify(t("无法保存更改，请检查输入和存储空间。", "Change not saved. Check your input and storage."))
            return nil
        }
    }

    func drain() async {
        guard online, !queue.isDraining, !queue.showingPreview else { return }
        let engine = queue
        let epoch = session
        let before = engine.pending
        do {
            try await engine.drain()
            guard session == epoch else { return }
            lastFailure = nil
            lastSync = Date()
            let sent = before.filter { item in !engine.pending.contains { $0.id == item.id } }
            if demo {
                for item in sent { try applyDemo(item) }
            } else {
                if sent.contains(where: { $0.op.hasPrefix("chat.") }), let id = selectedChat { await loadChat(id) }
                if sent.contains(where: { $0.op.hasPrefix("work.") || $0.op.hasPrefix("dream.") }) {
                    try await engine.synchronize()
                }
            }
        } catch {
            guard epoch == session else { return }
            if case MobileTransportError.rpc(let code) = error {
                lastFailure = t("Mac 暂未接受操作", "Mac declined this change") + " · " + code
            } else {
                lastFailure = t("同步暂停，已保留草稿", "Sync paused. Drafts saved.")
            }
        }
    }

    private func applyDemo(_ item: OutboxMutation) throws {
        var snapshot = data
        let body = item.body
        if item.op == "work.launch", let prompt = body["prompt"]?.string {
            snapshot.workSessions.insert(
                .init(
                    agent: MobileWorkAgent(rawValue: body["agent"]?.string ?? "") ?? .codex,
                    title: prompt, cwd: body["cwd"]?.string ?? "",
                    access: MobileAccessLevel(rawValue: body["access"]?.string ?? "") ?? .readOnly,
                    status: "running", live: true, lines: [.init(seq: 1, text: prompt, mine: true, sentAt: Date())],
                    startedAt: Date(), updated: Date(),
                    liveText: t("正在分析任务…", "Analyzing task…")), at: 0)
        } else if let index = snapshot.workSessions.firstIndex(where: { $0.id == body["session_id"]?.string }) {
            var row = snapshot.workSessions[index]
            switch item.op {
            case "work.stop":
                row.live = false
                row.status = "stopped"
                row.gates = []
                row.liveText = t("已停止", "Stopped")
            case "work.answer_gate":
                guard let gate = row.gates.first(where: { $0.id == body["gate_id"]?.string }) else { return }
                row.gates.removeAll { $0.id == gate.id }
                let allowed = body["choice"]?.string == "approve"
                row.live = allowed
                row.status = allowed ? "running" : "stopped"
                row.liveText = allowed
                    ? t("已允许，正在运行回归测试。", "Approved. Running the tests.")
                    : t("已拒绝，未写入或运行测试。", "Denied. No tests were written or run.")
            case "work.steer":
                row.lines.append(
                    .init(seq: row.lines.count + 1, text: body["text"]?.string ?? "", mine: true, sentAt: Date()))
            default: break
            }
            snapshot.workSessions[index] = row
        } else if item.op == "dream.trigger" {
            snapshot.dreamDigest?.at = Date()
            snapshot.dreamDigest?.nextRun = Date().addingTimeInterval(7200)
            notify(t("演示整理已完成", "Demo review complete"))
        } else if item.op == "chat.send" || item.op == "chat.steer" {
            let id = body["chat_id"]?.string ?? item.id
            Task { await previewReply(id) }
            return
        } else {
            return
        }
        try queue.install(snapshot)
    }
    private func previewReply(_ id: String) async {
        let epoch = session
        let reply = t(
            "这是本机演示。连接 Mac 后，我就能根据你授权的资料回答。",
            "This is a local preview. Connect your Mac for replies based on your selected sources.")
        for char in reply {
            try? await Task.sleep(for: .milliseconds(35))
            guard epoch == session, data.chats.contains(where: { $0.id == id && $0.running }) else {
                stream[id] = nil
                return
            }
            stream[id, default: ""].append(char)
        }
        var fresh = data
        if let i = fresh.chats.firstIndex(where: { $0.id == id }) {
            fresh.chats[i].entries.append(.init(user: false, text: reply))
            fresh.chats[i].running = false
            try? queue.install(fresh)
        }
        stream[id] = nil
    }

    static func validWorkFolder(_ path: String) -> Bool {
        // Same path grammar as RemoteServerProfile.validPath on Mac. Empty uses Mac default.
        let value = path.clean
        return value.isEmpty || ((value == "~" || value.hasPrefix("~/") || value.hasPrefix("/")) &&
            value.utf8.count <= 4096 && value.rangeOfCharacter(from: .controlCharacters) == nil)
    }
    func discard(_ item: OutboxMutation, includingDependents: Bool = false) throws {
        try queue.discard(id: item.id, includingDependents: includingDependents)
        if item.op == "chat.send", item.body["new_chat"] == true {
            if item.id == selectedChat {
                selectedChat = nil
                thread = nil
                if draft.isEmpty { draft = savedDrafts.removeValue(forKey: "") ?? "" }
            }
            savedDrafts[item.id] = nil
            stream[item.id] = nil
        }
        lastFailure = nil
    }

    func sendChat() {
        let text = draft.clean
        guard !text.isEmpty else { return }
        if let selectedChat, held.contains(where: { $0.id == selectedChat || $0.body["chat_id"]?.string == selectedChat }) {
            panel = .held
            return
        }
        var body: MobileBody = ["text": .string(text), "scope": "selected", "attachments": []]
        if let id = selectedChat { body["chat_id"] = .string(id) } else { body["new_chat"] = true }
        let op = activeChat?.running == true ? "chat.steer" : "chat.send"
        if let id = submit(op, body, risk: true) {
            selectedChat = selectedChat ?? id
            draft = ""
        }
    }
    func chooseChat(_ id: String?) {
        // A draft belongs to one conversation, including the unsent new-chat composer.
        savedDrafts[selectedChat ?? ""] = draft.isEmpty ? nil : draft
        selectedChat = id
        desk = .chat
        thread = nil
        draft = savedDrafts.removeValue(forKey: id ?? "") ?? ""
        panel = nil
        if let id { Task { await loadChat(id) } }
    }
    private func handleChat(_ event: MobileEnvelope) {
        guard let id = event.body["chat_id"]?.string else { return }
        if event.op == "chat.delete" {
            stream[id] = nil
            if selectedChat == id { chooseChat(nil) }
            return
        }
        if event.op == "chat.delta", event.body["role"]?.string != "user", let text = event.body["text"]?.string {
            if event.body["reset"]?.bool == true { stream[id] = "" }
            stream[id, default: ""] += text
        }
        if event.op == "chat.done" || event.op == "chat.update" {
            if id == selectedChat { Task { await loadChat(id) } }
            if event.op == "chat.done" { stream[id] = nil }
        }
    }
    func loadChat(_ id: String, older: Bool = false) async {
        guard let link = live, selectedChat == id else { return }
        let requestID = UUID()
        loadID = requestID
        var body: MobileBody = ["chat_id": .string(id), "limit": 60]
        if older, let seq = thread?.entries.first?.seq { body["before_seq"] = .int(seq) }
        guard let response = try? await link.request(op: "chat.get", body: body),
            var row = try? JSONValue.object(response.body).decode(MobileChat.self),
            selectedChat == id, live === link, loadID == requestID, row.id == id
        else { return }
        if let current = thread, current.id == id {
            let ids = Set(row.entries.map(\.id))
            if older {
                row.entries += current.entries.filter { !ids.contains($0.id) }
            } else if row.hasMore, let first = row.entries.first?.seq {
                row.entries = current.entries.filter { ($0.seq ?? Int.max) < first && !ids.contains($0.id) } + row.entries
                if row.entries.first?.seq == 1 { row.hasMore = false }
            }
        }
        thread = row
    }
    func navigate(_ route: String) {
        let parts = route.split(separator: "/").map(String.init)
        guard let first = parts.first else { return }
        guard ["chat", "dream", "dreaming", "work", "settings"].contains(first) else { return }
        if tour != nil { finishLesson() }
        panel = nil
        switch first {
        case "chat":
            tab = .jarvis
            desk = .chat
            chooseChat(parts.dropFirst().first)
        case "dream", "dreaming":
            tab = .jarvis
            desk = .dream
        case "work":
            tab = .work
            selectedWork = parts.dropFirst().first
            panel = selectedWork == nil ? nil : .work
        case "settings": tab = .settings
        default: break
        }
    }
}

/// A chat created offline has only its op_id until the Mac returns a permanent chat_id.
/// Follow the exact receipt, even when several chats arrive in the same sync window.
private struct ReceiptLink: MobileTransportProtocol {
    let base: RelayTransportClient
    let assigned: @MainActor @Sendable (String, String) -> Void
    func connect() async throws { try await base.connect() }
    func disconnect() async { await base.disconnect() }
    func events() async -> AsyncStream<MobileEnvelope> { await base.events() }
    func send(_ envelope: MobileEnvelope) async throws { try await base.send(envelope) }
    func request(_ envelope: MobileEnvelope) async throws -> MobileEnvelope {
        let receipt = try await base.request(envelope)
        if envelope.op == "chat.send", envelope.body["new_chat"] == true,
            let id = envelope.opId, let chat = receipt.body["chat_id"]?.string
        {
            await assigned(id, chat)
        }
        return receipt
    }
}
