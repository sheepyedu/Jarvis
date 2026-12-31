import AVFoundation
import CryptoKit
import JarvisMobileCore
import Network
import SwiftUI

@MainActor @Observable private final class NearbyMacs {
    var names = [String]()
    var blocked = false
    private var browser: NWBrowser?
    func start() {
        guard browser == nil else { return }
        let service = NWBrowser(for: .bonjour(type: "_jarvis-mobile._tcp", domain: nil), using: .tcp)
        service.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }
            Task { @MainActor in self?.names = Array(Set(names)).sorted() }
        }
        service.stateUpdateHandler = { [weak self] state in
            if case .waiting = state { Task { @MainActor in self?.blocked = true } }
        }
        browser = service
        service.start(queue: .main)
    }
    func stop() {
        browser?.cancel()
        browser = nil
    }
}

struct PairingView: View {
    @Environment(MobileAppStore.self) private var app
    @State private var nearby = NearbyMacs()
    @State private var showLocal = false
    @State private var camera = false
    @State private var blocked = false
    @State private var manual = false
    @State private var link = ""
    @State private var token = ""
    @State private var selected = ""
    private var candidate: PairingURI? { app.invitation }

    var body: some View {
        ScrollView {
            VStack(spacing: 17) {
                if app.onboarding != nil { Text(app.t("连接你的 Mac", "Connect your Mac")).font(.title.bold()) }
                Text(
                    app.t(
                        "在 Mac 上打开 MemoraX Work 的手机连接，\n扫码或粘贴配对码，默认通过远程中继连接。",
                        "Enable mobile access in MemoraX Work on Mac. Scan the QR or paste the link. Remote relay is preferred.")
                )
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(4)
                if let candidate {
                    confirm(candidate)
                } else {
                    scan
                    manualEntry
                    if !app.demo && !app.macs.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(app.t("已配对的 Mac", "Paired Macs")).font(.headline)
                            ForEach(app.macs) { record in
                                Button { Task { await app.resume(record) } } label: {
                                    Label(record.host.name, systemImage: "checkmark.shield").hitArea()
                                }
                            }
                        }.tile()
                    }
                    DisclosureGroup(app.t("局域网备用连接", "Local network fallback"), isExpanded: $showLocal) {
                        discovered.padding(.top, 12)
                    }.font(.subheadline).tile()
                }
                if candidate == nil && !app.pairingError.isEmpty { Text(app.pairingError).foregroundStyle(.red).font(.footnote) }
                if app.onboarding != nil && !app.pairingBusy && candidate == nil && !app.demo {
                    Button(app.t("体验演示", "Try a demo")) {
                        app.useDemo()
                        app.onboarding = 2
                    }.hitArea()
                }
            }.padding(.horizontal, 22).padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(app.pairingBusy)
        .onChange(of: showLocal) { _, expanded in
            if expanded && !app.demo && candidate == nil { nearby.start() } else { nearby.stop() }
        }
        .onChange(of: candidate, initial: true) { _, value in
            token = ""
            guard let value else { return }
            camera = false
            showLocal = false
            nearby.stop()
            #if DEBUG && targetEnvironment(simulator)
            token = MobileAppStore.consumeTestToken(for: value.relay)
            #endif
        }
        .onDisappear {
            nearby.stop()
            app.invitation = nil
            app.pairingError = ""
            token = ""
            link = ""
        }
    }
    private var scan: some View {
        Button {
            Task { await requestCamera() }
        } label: {
            ZStack {
                LinearGradient(
                    colors: [.indigo.opacity(0.12), .cyan.opacity(0.08)], startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                if camera {
                    Scanner { value in
                        camera = false
                        app.parse(value)
                    }
                } else {
                    VStack(spacing: 13) {
                        Image(systemName: "qrcode.viewfinder").font(.system(size: 74, weight: .light)).foregroundStyle(
                            app.accent)
                        #if targetEnvironment(simulator)
                            Text(app.t("模拟器 · 请粘贴配对码", "Simulator · Paste a pairing link")).font(
                                .subheadline.weight(.medium))
                        #else
                            Text(
                                blocked
                                    ? app.t("请允许相机访问或粘贴配对码", "Allow camera access or paste a link")
                                    : app.t("扫描二维码", "Scan QR code")
                            ).font(.headline)
                        #endif
                    }
                }
            }.frame(height: 218).clipShape(.rect(cornerRadius: 26))
        }.buttonStyle(.plain).accessibilityIdentifier("pairing.scan")
    }
    private func requestCamera() async {
        #if targetEnvironment(simulator)
            manual = true
        #else
            camera = await AVCaptureDevice.requestAccess(for: .video) && AVCaptureDevice.default(for: .video) != nil
            blocked = !camera
        #endif
    }
    private var manualEntry: some View {
        VStack(spacing: 9) {
            Button {
                if let text = UIPasteboard.general.string { app.parse(text) } else { manual = true }
            } label: {
                Label(app.t("粘贴配对码", "Paste pairing link"), systemImage: "doc.on.clipboard")
            }.actionStyle().accessibilityLabel(app.t("粘贴配对码", "Paste pairing link")).accessibilityIdentifier("pairing.paste")
            DisclosureGroup(app.t("手动输入", "Enter manually"), isExpanded: $manual) {
                HStack {
                    SecureField("jarvis://pair?…", text: $link).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().field()
                    GlyphButton("arrow.right", app.t("继续", "Continue")) {
                        app.parse(link)
                        link = ""
                    }
                }.padding(.top, 8)
            }.font(.subheadline).frame(minHeight: 44)
        }
    }
    private var discovered: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(app.t("附近的 Mac", "Nearby Macs"), systemImage: "dot.radiowaves.left.and.right").font(.headline)
            if app.demo {
                Button {
                    app.useDemo()
                    app.onboarding = 2
                } label: {
                    HStack {
                        Image(systemName: "desktopcomputer")
                        Text("Mac Studio")
                        Spacer()
                        Text(app.t("演示", "Demo")).pill(.teal)
                    }.hitArea()
                }
            } else {
                ForEach(nearby.names, id: \.self) { name in
                    Button {
                        selected = name
                        Task { await requestCamera() }
                    } label: {
                        HStack {
                            Label(name, systemImage: "desktopcomputer")
                            Spacer()
                            Image(systemName: "qrcode.viewfinder")
                        }.hitArea()
                    }
                }
                if !selected.isEmpty {
                    Text(app.t("请扫描 \(selected) 上的配对码。", "Scan the code on \(selected).")).font(.footnote)
                }
                if nearby.names.isEmpty {
                    Text(
                        nearby.blocked
                            ? app.t("请在系统设置允许本地网络访问。", "Allow local network access in Settings.")
                            : app.t("正在查找同一网络下的设备…", "Searching your local network…")
                    ).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
    private func confirm(_ uri: PairingURI) -> some View {
        let fingerprint = SHA256.hash(data: uri.ik).prefix(12).map { String(format: "%02X", $0) }.joined(separator: " ")
        return VStack(alignment: .leading, spacing: 15) {
            Label(uri.name, systemImage: "desktopcomputer").font(.title2.bold())
            Text(
                app.t(
                    "核对 Mac 的身份指纹，只连接你信任的电脑。", "Verify this Mac’s identity fingerprint. Connect only to a trusted Mac.")
            ).font(.subheadline)
            Text(fingerprint).font(.footnote.monospaced()).foregroundStyle(.secondary)
            if let endpoint = uri.relay {
                Label(app.t("远程中继", "Remote relay"), systemImage: "cloud").font(.subheadline.bold())
                Text(endpoint.absoluteString).font(.caption.monospaced())
                SecureField(app.t("中继令牌（可选）", "Relay token (optional)"), text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().field()
                    .accessibilityIdentifier("pairing.relayToken")
                if uri.lan != nil {
                    Text(app.t("中继不可用时尝试局域网直连。", "If the relay is unavailable, try a local connection."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Label(app.t("此配对码仅支持局域网，请连接同一网络。", "Local-only code. Join the same network as your Mac."),
                      systemImage: "wifi").font(.footnote).foregroundStyle(.secondary)
            }
            if !app.pairingError.isEmpty {
                Text(app.pairingError).foregroundStyle(.red).font(.footnote).accessibilityIdentifier("pairing.error")
            }
            Button {
                Task { await app.pair(uri, token: token) }
            } label: {
                Label(app.pairingBusy ? app.t("正在验证…", "Verifying…") : app.t("确认并连接", "Trust and connect"),
                      systemImage: app.pairingBusy ? "clock" : "checkmark.shield")
            }.actionStyle(.approve).accessibilityIdentifier("pairing.confirm")
            Button(app.t("重新扫描", "Scan again")) {
                app.invitation = nil
                app.pairingError = ""
                token = ""
            }.hitArea()
        }.tile().disabled(app.pairingBusy)
    }
}

private struct Scanner: UIViewRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(found: found) }
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.session = context.coordinator.session
        view.preview.videoGravity = .resizeAspectFill
        context.coordinator.start()
        return view
    }
    func updateUIView(_ uiView: Preview, context: Context) {}
    static func dismantleUIView(_ uiView: Preview, coordinator: Coordinator) { coordinator.stop() }
    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession()
        let queue = DispatchQueue(label: "local.jarvis.mobile.qr")
        var found: ((String) -> Void)?
        init(found: @escaping (String) -> Void) { self.found = found }
        func start() {
            queue.async { [self] in
                guard let device = AVCaptureDevice.default(for: .video),
                    let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input)
                else { return }
                session.addInput(input)
                let output = AVCaptureMetadataOutput()
                guard session.canAddOutput(output) else { return }
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
                session.startRunning()
            }
        }
        func metadataOutput(
            _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            if let value = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue {
                found?(value)
                found = nil
            }
        }
        func stop() { queue.async { [session] in session.stopRunning() } }
    }
}
