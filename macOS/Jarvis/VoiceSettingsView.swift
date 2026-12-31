import SwiftUI

struct VoiceSettingsView: View {
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce
    @ObservedObject private var settings = VoiceSettings.shared
    @State private var wantsLocal = false
    @State private var confirmRemoval = false
    @State private var refreshingVoices = false
    @State private var detailEngine: VoiceEngineKind?
    @State private var retryDownload = false

    private var showLocalPanel: Bool {
        settings.engine == .local || wantsLocal || settings.installing
    }

    var body: some View {
        ScrollViewReader { proxy in
            DeskScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    engines(proxy)
                    if showLocalPanel {
                        installer
                            .id("voice.install")
                            .transition(reduce ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                    options
                    devices
                }
                .padding(.horizontal, 2).padding(.vertical, 3)
                .animation(reduce ? nil : .smooth(duration: 0.25), value: showLocalPanel)
            }
            .deskScrollGutters(16)
            #if JARVIS_VOICE_CHECKS
            .frame(height: showLocalPanel ? 712 : 476) // Full scroll content for the offscreen settings capture.
            #else
            .frame(maxHeight: .infinity)
            #endif
        }
        .onAppear {
            settings.refreshDevices()
            if settings.installing || settings.installError != nil {
                retryDownload = !settings.installStage.isEmpty
            } else if settings.engine == .local {
                checkEnvironment()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            settings.refreshDevices()
        }
        .onChange(of: settings.localReady) { _, ready in
            if ready && wantsLocal {
                settings.engine = .local
                wantsLocal = false
            }
        }
    }

    private func engines(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(app.t("语音方案", "Voice engine")).deskFont(.headline)
            HStack(alignment: .top, spacing: 10) {
                engineCard(.codex) {
                    withAnimation(reduce ? nil : .smooth(duration: 0.25)) {
                        wantsLocal = false
                        settings.engine = .codex
                    }
                }
                engineCard(.local) {
                    withAnimation(reduce ? nil : .smooth(duration: 0.25)) {
                        wantsLocal = !settings.localReady
                        if settings.localReady {
                            settings.engine = .local
                        }
                    }
                    if !settings.installing && !settings.checkingLocal {
                        checkEnvironment()
                    }
                    DispatchQueue.main.async {
                        withAnimation(reduce ? nil : .smooth(duration: 0.28)) {
                            proxy.scrollTo("voice.install", anchor: .top)
                        }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private func engineCard(_ engine: VoiceEngineKind, select: @escaping () -> Void) -> some View {
        let selected = settings.engine == engine
        let title = engine.title(app.english)
        let badge = engine.recommended ? app.t("推荐", "Recommended")
            : settings.localReady ? app.t("已就绪", "Ready") : app.t("开源离线", "Open-source local")
        let tint = engine.recommended ? app.accent : settings.localReady ? Color.green : Color.secondary
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return Button(action: select) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(deskIcon: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selected ? app.accent : Color.secondary.opacity(0.5))
                        .accessibilityHidden(true)
                    Text(title).deskFont(.headline)
                }.padding(.trailing, 26)
                Text(badge).deskFont(.caption.weight(.semibold))
                    .foregroundStyle(tint).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(tint.opacity(0.10), in: Capsule())
                Text(engine.summary(app.english)).deskFont(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background((selected ? app.accent : Color.primary).opacity(selected ? 0.065 : 0.025), in: shape)
            .overlay(shape.strokeBorder(selected ? app.accent : Color.primary.opacity(0.12),
                                        lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .deskButtonCursors(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            ToolGlyph("info.circle", app.t("了解\(title)", "About \(title)")) { detailEngine = engine }
                .deskPopover(isPresented: Binding(
                    get: { detailEngine == engine },
                    set: { if !$0 && detailEngine == engine { detailEngine = nil } }
                )) { Self.engineDetails(engine, app: app) }
                .padding(6)
        }
        .animation(reduce ? nil : .smooth(duration: 0.2), value: selected)
    }

    static func engineDetails(_ engine: VoiceEngineKind, app: JarvisStore) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(engine.title(app.english)).deskFont(.title3.weight(.semibold))
            Text(engine.stackDetail(app.english)).deskFont(.callout).foregroundStyle(.secondary)
                .deskSelectableText()
            Divider()
            Text(engine.recommended ? app.t("为什么推荐", "Why we recommend it") : app.t("主要优势", "Advantages"))
                .deskFont(.headline)
            ForEach(engine.advantages(app.english), id: \.self) { advantage in
                Label(advantage, deskIcon: "checkmark.circle")
                    .labelStyle(.titleAndIcon).tint(app.accent)
            }
            if engine == .local {
                Text(app.t("约 373 MB，支持多种推理后端。离线处理仅限语音识别与合成。",
                           "About 373 MB. Works with multiple backends. Only speech recognition and synthesis run offline."))
                    .deskFont(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(18).frame(width: 315)
    }

    private func panel<Content: View>(highlight: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: 10, content: content)
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background((highlight ? app.accent : Color.primary).opacity(highlight ? 0.055 : 0.023), in: shape)
            .overlay(shape.strokeBorder(highlight ? app.accent : Color.primary.opacity(0.085),
                                        lineWidth: highlight ? 1.5 : 1))
    }

    private var installer: some View {
        panel(highlight: wantsLocal) {
            #if JARVIS_SANDBOX
            Text(app.t("测试环境使用模拟语音事件，无需安装本地模型，也不会打开麦克风。",
                       "This test world uses simulated voice events. No models are installed and no microphone is opened."))
                .deskFont(.callout).foregroundStyle(.secondary)
            #else
            HStack {
                Text(app.t("本地环境与模型", "Local runtime and models")).deskFont(.headline)
                Spacer(minLength: 4)
                Link(destination: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases")!) {
                    Label("k2-fsa/sherpa-onnx", deskIcon: "arrow.up.right.square")
                }
                .deskFont(.caption).help(app.t("查看 GitHub 发布版本", "View releases on GitHub"))
            }
            if !settings.localReady {
                Text(app.t("开源语音模型约 373 MB，运行环境另计。", "Open-source speech models take about 373 MB, plus the runtime."))
                    .deskFont(.caption).foregroundStyle(.secondary)
            }
            if wantsLocal {
                Text(app.t("安装完成后将启用本地语音。", "Local voice will be selected after installation."))
                    .deskFont(.callout).foregroundStyle(.secondary)
            }
            checklist
            Divider()
            installActions
            #endif
        }
    }

    private func sizeLabel(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000
        return mb.formatted(.number.precision(.fractionLength(0...2))) + " MB"
    }

    private func componentName(_ id: String, fallback: String) -> String {
        switch id {
        case "runtime": return app.t("Python / ONNX 运行时", "Python / ONNX runtime")
        case "silero": return "Silero VAD"
        case "zipformer": return app.t("Zipformer 双语流式识别", "Zipformer bilingual streaming ASR")
        case "melo": return app.t("MeloTTS 中英合成", "MeloTTS Chinese / English speech")
        default: return fallback
        }
    }

    private var checklist: some View {
        VStack(spacing: 7) {
            if settings.checkingLocal {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(app.t("正在检查环境…", "Checking environment…")).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(settings.localComponents) { item in
                HStack(spacing: 8) {
                    Image(deskIcon: item.ready ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(item.ready ? Color.green : Color.secondary)
                    Text(componentName(item.id, fallback: app.t(item.titleZh, item.titleEn)))
                    Spacer(minLength: 4)
                    Text(item.ready ? app.t("已安装", "Installed")
                         : settings.installing && settings.installStage == item.id ? app.t("安装中", "Installing")
                         : app.t("缺失", "Missing"))
                        .foregroundStyle(.secondary)
                    Text(verbatim: sizeLabel(item.sizeBytes)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 68, alignment: .trailing)
                }
                .deskFont(.callout).accessibilityElement(children: .combine)
            }
        }
    }

    private var installDetail: String {
        let step = componentName(settings.installStage, fallback: app.t("正在安装…", "Installing…"))
        let message = settings.installMessage
        return message.contains(".") || message.contains(" · ") ? step + " · " + message : step
    }

    private func checkEnvironment() {
        retryDownload = false
        Task { await settings.refreshLocalStatus() }
    }

    private func install() {
        retryDownload = true
        settings.startLocalInstall()
    }

    @ViewBuilder private var installActions: some View {
        if settings.installing {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        let detail = installDetail
                        Text(verbatim: detail).lineLimit(1).truncationMode(.middle).help(detail)
                        Spacer(minLength: 4)
                        Text(settings.installProgress, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                    }.deskFont(.caption).foregroundStyle(.secondary)
                    ProgressView(value: settings.installProgress).progressViewStyle(.linear)
                        .accessibilityLabel(app.t("安装进度", "Installation progress"))
                }
                Button(app.t("取消", "Cancel")) { settings.cancelLocalInstall() }.buttonStyle(QuietPill(compact: true))
            }
        } else {
            if let error = settings.installError {
                HStack {
                    Image(deskIcon: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(verbatim: error).deskFont(.callout).deskSelectableText()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 2)
                    Button(app.t("重试", "Retry"), action: retryDownload ? install : checkEnvironment)
                        .buttonStyle(QuietPill(compact: true))
                }
                .padding(9).background(.orange.opacity(0.09), in: .rect(cornerRadius: 10))
            }
            HStack {
                Button(app.t("检查环境", "Check Environment"), action: checkEnvironment)
                    .buttonStyle(QuietPill(compact: true))
                Spacer(minLength: 4)
                if !settings.localReady {
                    Button(action: install) {
                        Label(app.t("一键下载安装", "Download & Install"), deskIcon: "arrow.down.circle")
                            .deskFont(.callout.weight(.medium)).foregroundStyle(.primary)
                            .padding(.horizontal, 12).frame(height: 30)
                            .background {
                                Capsule().fill(app.accent.opacity(0.18))
                                    .glassEffect(.regular.tint(app.accent.opacity(0.14)).interactive(), in: Capsule())
                            }.contentShape(Capsule())
                    }.deskButtonCursors(.plain)
                }
            }
            .disabled(settings.checkingLocal)
            if settings.localTotalBytes > 0 {
                HStack {
                    Button(app.t("清理本地模型", "Remove Models"), role: .destructive) { confirmRemoval = true }
                        .deskButtonCursors(.borderless).foregroundStyle(.red)
                    Spacer(minLength: 4)
                    let size = sizeLabel(settings.localTotalBytes)
                    Text(app.t("可释放 \(size)", "Reclaim \(size)")).deskFont(.caption).foregroundStyle(.secondary)
                }
                .disabled(settings.checkingLocal)
                .deskAlert(app.t("清理本地语音模型？", "Remove local voice models?"),
                           isPresented: $confirmRemoval) {
                    DeskAlertButton(app.t("清理", "Remove"), role: .destructive) {
                        retryDownload = false
                        Task { await settings.uninstallLocalModels() }
                    }
                    DeskAlertButton(app.t("取消", "Cancel"), role: .cancel) {}
                } message: {
                    Text(app.t("运行环境和模型都会移除，下次使用时需要重新下载。",
                               "The local runtime and models will be removed. You’ll need to download them again to use local voice."))
                }
            }
        }
    }

    private func optionLabel(_ title: String) -> some View {
        Text(title)
            #if JARVIS_VOICE_CHECKS
            .preference(key: VoiceOptionLabels.self, value: [title])
            #endif
    }

    @ViewBuilder private var options: some View {
        if settings.engine == .codex && !wantsLocal {
            codexOptions
        } else if settings.engine == .local || (showLocalPanel && settings.localReady) {
            localOptions
        }
    }

    private var codexOptions: some View {
        panel {
            HStack {
                optionLabel(app.t("Codex 语音设置", "Codex voice options")).deskFont(.headline)
                Spacer()
                if refreshingVoices {
                    ProgressView().controlSize(.small).frame(width: 30, height: 30)
                } else {
                    ToolGlyph("arrow.clockwise", app.t("刷新音色", "Refresh voices")) {
                        refreshingVoices = true
                        Task {
                            await settings.refreshCodexVoices()
                            refreshingVoices = false
                        }
                    }
                }
            }
            HStack {
                optionLabel(app.t("Codex 音色", "Voice"))
                Spacer()
                DeskPicker(app.t("Codex 音色", "Voice"), selection: $settings.codexVoice) {
                    if !settings.availableCodexVoices.contains(settings.codexVoice) {
                        Text(verbatim: settings.codexVoice).tag(settings.codexVoice)
                    }
                    ForEach(settings.availableCodexVoices, id: \.self) { name in
                        Text(verbatim: name).tag(name)
                    }
                }.labelsHidden().frame(width: 255, alignment: .trailing)
            }
            HStack {
                optionLabel(app.t("后脑推理模型", "Backing model"))
                Spacer()
                DeskPicker(app.t("后脑推理模型", "Backing model"), selection: $settings.codexBackingModel) {
                    Text(app.t("gpt-6.3-astra · 默认", "gpt-6.3-astra · Default")).tag("gpt-6.3-astra")
                    Text(app.t("gpt-6.2-sol · 低延迟", "gpt-6.2-sol · Low latency")).tag("gpt-6.2-sol")
                    Text(app.t("跟随首页模型", "Use Home model")).tag(settings.codexBackingModel == "home" ? "home" : "")
                }.labelsHidden().frame(width: 255, alignment: .trailing)
            }
        }
    }

    private var localOptions: some View {
        panel {
            optionLabel(app.t("本地语音设置", "Local voice options")).deskFont(.headline)
            HStack {
                optionLabel(app.t("Melo 语速", "Melo speed"))
                Spacer()
                Slider(value: $settings.meloSpeed, in: 0.85...1.25, step: 0.05)
                    .frame(width: 190).accessibilityLabel(app.t("Melo 语速", "Melo speed"))
                Text(verbatim: String(format: "%.2f×", settings.meloSpeed)).monospacedDigit()
                    .frame(width: 54, alignment: .trailing)
            }
        }
    }

    private func devicePicker(_ title: String, selection: Binding<String>, input: Bool) -> some View {
        let devices = input ? settings.inputDevices : settings.outputDevices
        let uid = selection.wrappedValue
        let system = app.t("跟随系统默认", "System default")
        let label = uid.isEmpty ? system :
            (devices.first { $0.id == uid }?.name ?? app.t("设备未连接", "Device disconnected"))
        return HStack {
            Text(title)
            Spacer()
            // Bind only explicit user actions. A device-list reorder or a disappearing
            // Bluetooth endpoint must never write a different device into preferences.
            DeskMenu(indicator: true) {
                DeskMenuAction { selection.wrappedValue = "" } label: {
                    if uid.isEmpty { Label(system, deskIcon: "checkmark") }
                    else { Text(system) }
                }
                ForEach(devices.filter { !$0.id.isEmpty }) { device in
                    DeskMenuAction {
                        let current = input ? settings.inputDevices : settings.outputDevices
                        if current.contains(where: { $0.id == device.id }) { selection.wrappedValue = device.id }
                    } label: {
                        if uid == device.id { Label(device.name, deskIcon: "checkmark") }
                        else { Text(verbatim: device.name) }
                    }
                }
            } label: {
                Text(verbatim: label).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: 285, alignment: .trailing)
            .accessibilityLabel(title).accessibilityValue(label)
        }
    }

    private var devices: some View {
        panel {
            HStack {
                Text(app.t("音频设备", "Audio devices")).deskFont(.headline)
                Spacer()
                ToolGlyph("arrow.clockwise", app.t("刷新设备", "Refresh devices")) { settings.refreshDevices() }
            }
            devicePicker(app.t("麦克风", "Microphone"), selection: $settings.inputDeviceUID, input: true)
            devicePicker(app.t("扬声器", "Speaker"), selection: $settings.outputDeviceUID, input: false)
            permission
            Divider()
            if settings.selectedDeviceMissing {
                Label(app.t("所选设备未连接。请重新连接或选择其他设备，Jarvis 不会自动改用其他麦克风或扬声器。",
                            "Selected device disconnected. Reconnect it or choose another. Jarvis won’t switch to a different microphone or speaker automatically."),
                      deskIcon: "exclamationmark.triangle")
                    .deskFont(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Label(app.t("设备支持时使用 macOS 回声消除，其他情况下使用软件过滤。分开使用麦克风和扬声器可能影响插话识别，建议使用耳机。",
                        "Jarvis uses macOS echo cancellation when available and software filtering otherwise. Separate input and output devices can affect interruptions. Headphones are recommended."),
                  deskIcon: "waveform.badge.mic")
                .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var permission: some View {
        let granted = settings.micPermission == .authorized
        let request = settings.micPermission == .notDetermined
        let title = granted ? app.t("麦克风已授权", "Microphone allowed")
            : request ? app.t("麦克风未授权", "Permission needed") : app.t("麦克风访问受限", "Microphone blocked")
        return HStack {
            Label(title, deskIcon: granted ? "checkmark.circle.fill" : "mic.slash.fill")
                .deskFont(.caption.weight(.medium))
                .padding(.vertical, 4).padding(.horizontal, 8)
                .background((granted ? Color.green : Color.orange).opacity(0.12), in: Capsule())
            Spacer(minLength: 4)
            #if JARVIS_SANDBOX
            SandboxPermissionToggle(key: "microphone", title: app.t("虚拟麦克风", "Virtual microphone"))
            #else
            if !granted {
                Button(request ? app.t("请求麦克风权限", "Request microphone access") : app.t("打开系统设置", "Open System Settings")) {
                    if request { Task { _ = await settings.requestMicPermission() } }
                    else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(QuietPill(compact: true)).controlSize(.small)
            }
            #endif
        }
    }
}
