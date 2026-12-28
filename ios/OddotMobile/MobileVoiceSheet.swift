import OddotMobileCore
import SwiftUI

struct MobileVoiceSheet: View {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("voice.engine") private var engine = "codex"
    @State private var call: VoiceController?
    private func phase(_ voice: VoiceController) -> String {
        if voice.failed { return app.t("连接失败", "Connection failed") }
        let p = voice.pipeline
        if p.quality == .highLatency && p.phase == .thinking {
            return app.t("网络较慢 · 等待电脑回复", "Slow network · Waiting for Mac")
        }
        switch p.phase {
        case .listening: return voice.muted ? app.t("已静音", "Muted") : app.t("聆听中", "Listening")
        case .thinking: return app.t("思考中", "Thinking")
        case .speaking: return app.t("播报中", "Speaking")
        case .reconnecting: return app.t("重连中", "Reconnecting")
        case .ended: return app.t("已结束", "Ended")
        case .connecting: return app.t("连接中", "Connecting")
        }
    }
    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(app.t("全双工语音", "Duplex voice")).font(.headline)
                Spacer()
                if let call { quality(call.pipeline) }
            }.padding(.horizontal, 21).padding(.top, 25)
            if let call {
                let level = call.pipeline.phase == .speaking ? call.aiLevel : call.muted ? 0 : call.micLevel
                ZStack {
                    MobileAuroraView()
                        .mask {
                            GeometryReader { proxy in
                                // Inscribe the fade in the actual drawable. The last 32% follows
                                // a smoothstep curve, reaching zero before every straight edge.
                                let radius = min(proxy.size.width, proxy.size.height) / 2
                                RadialGradient(
                                    stops: [
                                        .init(color: .white, location: 0),
                                        .init(color: .white.opacity(0.844), location: 0.25),
                                        .init(color: .white.opacity(0.5), location: 0.5),
                                        .init(color: .white.opacity(0.156), location: 0.75),
                                        .init(color: .clear, location: 1),
                                    ], center: .center, startRadius: 0.68 * radius, endRadius: radius)
                            }
                        }
                        .scaleEffect(reduce ? 1 : 1 + min(0.09, level))
                    VoiceLandingEmblem(voice: call).frame(width: 86, height: 86).allowsHitTesting(false)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 344, maxHeight: 344)
                .padding(.horizontal, 18).padding(.vertical, 8)
                HStack(spacing: 6) {
                    Image(systemName: "iphone")
                    Image(systemName: "arrow.left.arrow.right")
                    if app.state == .connectedRelay || app.route == "home-voice-high-latency" {
                        Label(app.t("中继", "Relay"), systemImage: "cloud")
                        Image(systemName: "arrow.left.arrow.right")
                    }
                    Label("Mac", systemImage: "desktopcomputer")
                    Text("·")
                    Text(app.t("抖动", "Jitter") + " \(Int(call.pipeline.jitterMs)) ms")
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.bottom, 6)
                Text(phase(call)).font(.headline).padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.secondary.opacity(0.08), in: Capsule())
                VoiceWaves(level: level, breathing: call.pipeline.phase == .thinking, paused: call.failed).frame(
                    width: 166, height: 40)
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                .init(color: .black, location: 0.88), .init(color: .clear, location: 1),
                            ], startPoint: .leading, endPoint: .trailing)
                    }
                if call.failed {
                    Text(call.failureText).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 21)
                }
                transcript(call)
                HStack(spacing: 44) {
                    control(
                        call.muted ? "mic.slash.fill" : "mic.fill",
                        call.muted ? app.t("取消静音", "Unmute") : app.t("静音", "Mute")
                    ) {
                        call.muted.toggle()
                        haptic()
                    }
                    control("phone.down.fill", app.t("挂断", "End"), .red) {
                        call.stop()
                        dismiss()
                    }
                    control("hand.raised.fill", app.t("打断", "Interrupt")) { call.interrupt() }
                }.padding(.vertical, 9)
                Text(app.t("挂断后，已发任务继续在电脑完成。", "Submitted tasks continue on Mac after you hang up."))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                    .padding(.bottom, 12)
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
        }.task {
            guard let link = app.transport else { return }
            let voice = VoiceController(app: app, link: link, engine: VoiceEngine(rawValue: engine) ?? .codex)
            call = voice
            app.voice = voice
            await voice.start()
        }.onDisappear {
            call?.stop()
            app.voice = nil
        }
    }
    private func transcript(_ voice: VoiceController) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    ForEach(voice.pipeline.transcripts) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(line.role == .user ? app.t("你", "You") : app.t("奇异点", "Oddot")).font(.caption.bold())
                                .foregroundStyle(line.role == .user ? Color.secondary : app.accent)
                            Text(line.text).lineSpacing(4).opacity(line.isFinal ? 1 : 0.7)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding(.horizontal, 26)
            }.onChange(of: voice.pipeline.transcripts.last) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }.frame(minHeight: 90, maxHeight: .infinity)
    }
    private func quality(_ pipe: MobileVoicePipeline) -> some View {
        let text: String =
            switch pipe.quality {
            case .optimal: app.t("良好", "Good")
            case .elevated: app.t("一般", "Fair")
            case .highLatency: app.t("高延迟", "Slow")
            case .reconnecting: app.t("重连中", "Reconnecting")
            }
        return Label("\(text) · RTT \(Int(pipe.rttMs)) ms", systemImage: "cellularbars")
            .pill(pipe.quality == .optimal ? .teal : .orange)
    }
    private func control(_ icon: String, _ title: String, _ color: Color? = nil, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.title2).foregroundStyle(color == nil ? Color.primary : .white)
                    .frame(width: 62, height: 62).glassDisc(color)
                Text(title).font(.caption.weight(.medium))
            }
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityIdentifier("voice." + icon)
    }
}
