import SwiftUI

private enum VoiceAurora {
    static func colors(_ scheme: ColorScheme) -> [Color] {
        scheme == .dark
            ? [Color(red: 13/255, green: 50/255, blue: 1), Color(red: 6/255, green: 219/255, blue: 1),
               Color(red: 116/255, green: 23/255, blue: 1), Color(red: 227/255, green: 47/255, blue: 1)]
            : [Color(red: 79/255, green: 161/255, blue: 204/255),
               Color(red: 94/255, green: 133/255, blue: 191/255),
               Color(red: 126/255, green: 182/255, blue: 217/255)]
    }

    static func gradient(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: colors(scheme), startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// The landing canvas already draws an aurora ring. Put the voice meter inside it.
struct VoiceLandingEmblem: View {
    @ObservedObject var voice: HomeVoiceController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var symbol: String {
        if case .error = voice.phase { return "exclamationmark" }
        return voice.muted ? "mic.slash.fill" : "waveform"
    }

    private var energy: Double {
        guard !reduce else { return 0 }
        let level: Float = voice.phase == .speaking ? voice.aiLevel : (voice.muted ? 0 : voice.micLevel)
        return VoiceWaveMotion.normalize(Double(level))
    }

    var body: some View {
        let dark = scheme == .dark
        let colors = VoiceAurora.colors(scheme)
        Image(systemName: symbol)
            .resizable().scaledToFit().padding(8)
            .foregroundStyle(LinearGradient(colors: dark ? [colors[1], .white, colors[3]] : colors,
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
            .shadow(color: colors[1].opacity(dark ? 0.60 : 0.32), radius: 7)
            .background(Circle().fill(VoiceAurora.gradient(scheme)).opacity(dark ? 0.32 : 0.15).blur(radius: 15))
            .scaleEffect(1 + 0.24 * energy)
            .animation(reduce ? nil : .smooth(duration: 0.15), value: energy)
            .accessibilityHidden(true)
    }
}

/// Replaces only the send slot. The existing queue and stop controls remain in Conversation.
struct VoiceComposerActionButton: View {
    let ready: Bool
    let routing: Bool
    let busy: Bool
    let active: Bool
    var hasDraft: Bool = false
    let onSend: () -> Void
    let onToggleVoice: () -> Void

    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hovering = false

    private var voice: Bool { !ready && !hasDraft && !routing && !busy }
    private var symbol: String {
        if voice { return active ? "stop.fill" : "waveform" }
        return routing ? "arrow.up.right" : "arrow.up"
    }
    private var title: String {
        if !voice { return app.t("发送", "Send") }
        return active ? app.t("结束语音", "End voice chat") : app.t("开始语音", "Start voice chat")
    }

    var body: some View {
        let dark = scheme == .dark
        let ink = Color(red: 0.085, green: 0.10, blue: 0.145)
        let halo = voice && (active || hovering)
        let fill = voice ? (dark ? Color.white : ink) : Color.primary.opacity(ready ? 0.94 : 0.09)
        let sendColor = ready ? Color(white: dark ? 0.14 : 1) : Color.primary.opacity(0.45)
        Button(action: voice ? onToggleVoice : onSend) {
            Image(systemName: symbol)
                .font(.system(size: voice && active ? 14 : 17, weight: .semibold))
                .contentTransition(reduce ? .identity : .symbolEffect(.replace))
                .foregroundStyle(voice ? (dark ? ink : Color.white) : sendColor)
                .frame(width: 34, height: 34)
                .background(fill, in: Circle())
                .overlay {
                    Circle().strokeBorder(VoiceAurora.gradient(scheme), lineWidth: active ? 2.2 : 1)
                        .opacity(halo ? 1 : 0)
                }
                .background {
                    Circle().fill(VoiceAurora.gradient(scheme)).blur(radius: 6)
                        .opacity(halo ? (dark ? 0.75 : 0.46) : 0)
                }
                .contentShape(Circle())
                .scaleEffect(!reduce && voice && hovering ? 1.06 : 1)
        }
        .buttonStyle(.plain).disabled(!ready && !voice)
        .accessibilityLabel(title).help(title)
        .onHover { hovering = $0 }
        .animation(reduce ? nil : .spring(duration: 0.30, bounce: 0.18), value: symbol)
        .animation(reduce ? nil : .smooth(duration: 0.18), value: hovering)
    }
}

/// Place beside the landing prompt's expand button so the two hit targets are independent.
struct VoiceIdleQuickPill: View {
    let onToggleVoice: () -> Void

    var body: some View {
        VoiceComposerActionButton(ready: false, routing: false, busy: false, active: false,
                                  onSend: {}, onToggleVoice: onToggleVoice)
    }
}

struct VoiceLiveUserBubble: View {
    let text: String
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "waveform").font(.callout.weight(.medium)).foregroundStyle(app.accent)
                    .symbolEffect(.variableColor.iterative, isActive: !reduce)
                    .accessibilityLabel(app.t("正在转写", "Transcribing"))
                TranscriptUserText(text: text).font(.system(size: 15))
            }
            .padding(.vertical, 11).padding(.horizontal, 16)
            .background(.primary.opacity(0.067), in: RoundedRectangle(cornerRadius: 17))
            .frame(maxWidth: 580, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

extension View {
    func voiceRibbonTransition(reduce: Bool) -> some View {
        transition(reduce ? .identity : AnyTransition.modifier(
            active: VoiceRibbonReveal(progress: 0), identity: VoiceRibbonReveal(progress: 1)
        ).animation(.spring(duration: 0.42, bounce: 0.12)))
    }
}

/// Only rendered PCM drives the expanding speaker. The mic, transcript and
/// synthesis queue cannot light the arcs before the user actually hears audio.
private struct VoiceSpeaker: View {
    let rms: Float
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let level = VoiceWaveMotion.normalize(Double(rms))
        let strength = reduce ? (level > 0 ? 0.72 : 0) : level
        let colors = VoiceAurora.colors(scheme)
        let ink = scheme == .dark ? colors[1] : colors[0]
        ZStack {
            Circle().fill(VoiceAurora.gradient(scheme).opacity(0.12 + 0.12 * strength))
            Circle().strokeBorder(VoiceAurora.gradient(scheme).opacity(0.45 + 0.42 * strength), lineWidth: 1)
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Color.white : Color.primary)
                .offset(x: -4)
            ForEach(0..<3, id: \.self) { i in
                let wave = min(1, max(0, strength * 2.7 - Double(i) * 0.76))
                SpeakerArc(radius: 4 + CGFloat(i) * 3)
                    .stroke(ink, style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
                    .opacity(0.13 + 0.87 * wave)
                    .scaleEffect(reduce ? 1 : 0.93 + 0.12 * wave)
            }
        }
        .frame(width: 28, height: 28)
        .shadow(color: ink.opacity(0.08 + 0.38 * strength), radius: 3 + strength * 3)
        .animation(reduce ? nil : .smooth(duration: strength > 0.15 ? 0.085 : 0.16), value: strength)
        .accessibilityHidden(true)
    }
    private struct SpeakerArc: Shape {
        let radius: CGFloat
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addArc(center: CGPoint(x: rect.midX - 0.5, y: rect.midY), radius: radius,
                        startAngle: .degrees(-39), endAngle: .degrees(39), clockwise: false)
            return path
        }
    }
}

struct VoiceRibbonBar: View {
    @ObservedObject var voice: HomeVoiceController
    var onClose: (() -> Void)? = nil
    var onRetry: (() -> Void)? = nil
    @EnvironmentObject private var app: JarvisStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var status: String {
        switch voice.phase {
        case .connecting:
            return voice.statusDetail.isEmpty ? app.t("正在连接…", "Connecting…") : voice.statusDetail
        case .listening:
            return voice.muted ? app.t("已静音", "Muted")
                : app.t("聆听中", "Listening")
        case .thinking: return app.t("思考中…", "Thinking…")
        case .speaking: return app.t("正在回答", "Speaking")
        case .interrupted: return app.t("已打断", "Interrupted")
        case .idle: return app.t("语音已结束", "Voice chat ended")
        case .error(let message): return message.isEmpty ? app.t("语音连接失败", "Voice connection failed") : message
        }
    }

    private var failed: Bool {
        if case .error = voice.phase { return true }
        return false
    }

    private func close() {
        if failed {
            voice.phase = .idle
            voice.statusDetail = ""
        } else if let onClose {
            onClose()
        } else {
            voice.stop(app: app)
        }
    }

    private var level: Double {
        if voice.phase == .speaking { return Double(voice.aiLevel) }
        if (voice.phase == .listening || voice.phase == .interrupted) && !voice.muted {
            return Double(voice.micLevel)
        }
        return 0
    }

    @ViewBuilder private var indicator: some View {
        let warning = failed || voice.muted
        let colors = warning ? [.orange, .red] : VoiceAurora.colors(scheme)
        if voice.phase == .speaking {
            VoiceSpeaker(rms: voice.aiLevel)
        } else {
            let icon = failed ? "exclamationmark.triangle.fill" : voice.muted ? "mic.slash.fill"
                : voice.phase == .thinking || voice.phase == .connecting ? "ellipsis" : "waveform"
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(warning ? .orange : colors[1])
                .frame(width: 28, height: 28)
                .background(.linearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .opacity(0.14), in: Circle())
                .accessibilityHidden(true)
        }
    }

    private var readout: some View {
        HStack(spacing: 9) {
            indicator
            Text(verbatim: status).font(.system(size: 12.5, weight: .medium))
                .lineLimit(failed ? 2 : 1).truncationMode(.tail).help(status)
        }
        .frame(maxWidth: failed ? 280 : nil, alignment: .leading)
        .layoutPriority(1)
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        let mute = voice.muted ? app.t("取消静音", "Unmute microphone") : app.t("静音", "Mute microphone")
        let interrupt = app.t("打断回答", "Interrupt response")
        let end = failed ? app.t("关闭", "Close") : app.t("结束语音", "End voice chat")
        return HStack(spacing: 7) {
            if failed, let onRetry {
                Button(action: onRetry) {
                    Image(systemName: "arrow.clockwise").frame(width: 30, height: 30)
                        .background(.primary.opacity(0.06), in: Circle())
                }.help(app.t("重试", "Retry")).accessibilityLabel(app.t("重试", "Retry"))
            } else {
                Button(action: { voice.toggleMute() }) {
                    Image(systemName: voice.muted ? "mic.slash.fill" : "mic.fill")
                        .contentTransition(reduce ? .identity : .symbolEffect(.replace))
                        .foregroundStyle(voice.muted ? Color.orange : Color.primary)
                        .frame(width: 30, height: 30)
                        .background { Circle().fill(.primary.opacity(0.045)).glassEffect(.regular.interactive(), in: Circle()) }
                }
                .accessibilityLabel(mute).help(mute).disabled(failed)
            }
            if voice.phase == .speaking {
                Button(action: { voice.bargeIn() }) {
                    Image(systemName: "hand.raised.fill").frame(width: 36, height: 30)
                        .background { Capsule().fill(.primary.opacity(0.045)).glassEffect(.regular.interactive(), in: Capsule()) }
                }
                .accessibilityLabel(interrupt).help(interrupt)
                .transition(reduce ? .identity : .scale.combined(with: .opacity))
            }
            Button(action: close) {
                Image(systemName: failed ? "xmark" : "phone.down.fill").foregroundStyle(.red)
                    .frame(width: 40, height: 30)
                    .background { Capsule().fill(.red.opacity(0.14)).glassEffect(.regular.interactive(), in: Capsule()) }
            }.accessibilityLabel(end).help(end)
        }
        .buttonStyle(.plain).font(.system(size: 14, weight: .semibold)).fixedSize()
        .animation(reduce ? nil : .smooth(duration: 0.2), value: voice.phase == .speaking)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let dark = scheme == .dark
        HStack(spacing: 12) {
            readout
            VoiceWaves(level: level, breathing: voice.phase == .connecting || voice.phase == .thinking,
                       paused: failed || voice.phase == .idle)
                .frame(minWidth: 20, maxWidth: .infinity).frame(height: 44)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.09),
                                             .init(color: .black, location: 0.91), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            controls
        }
        .padding(.leading, 16).padding(.trailing, 12).frame(height: 58)
        .background {
            shape.fill(dark ? Color(white: 0.17).opacity(0.87) : Color.white.opacity(0.84))
                .glassEffect(.regular, in: shape)
        }
        .overlay(shape.strokeBorder(VoiceAurora.gradient(scheme).opacity(dark ? 0.48 : 0.40), lineWidth: 1))
        .shadow(color: VoiceAurora.colors(scheme)[0].opacity(dark ? 0.14 : 0.08), radius: 10, y: 3)
    }
}

private struct VoiceRibbonReveal: ViewModifier, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let x = 1.6 * progress - 0.3
        content.overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.clear, VoiceAurora.colors(scheme)[1], .white, .clear],
                                             startPoint: .init(x: x - 0.26, y: 0.5),
                                             endPoint: .init(x: x + 0.18, y: 0.5)), lineWidth: 1.6)
                .opacity(max(0, sin(.pi * progress)))
                .allowsHitTesting(false)
        }
        .scaleEffect(x: 0.89 + 0.11 * progress, y: 0.50 + 0.50 * progress, anchor: .bottom)
        .offset(y: 9 * (1 - progress)).opacity(progress)
    }
}

/// Integrate a low-pass filtered meter analytically. Updating speed never jumps the
/// phase, and the 60 Hz clock only invalidates the small canvas, not the chat.
private struct VoiceWaveMotion {
    var date = Date()
    var phase = 0.0
    var level = 0.0
    var target = 0.0

    static func normalize(_ input: Double) -> Double {
        guard input.isFinite else { return 0 }
        let gated = max(0.0, input - 0.0045)
        guard gated > 0 else { return 0 }
        return min(1.0, pow(gated / 0.10, 0.58))
    }

    func sample(at now: Date) -> (phase: Double, level: Double) {
        let seconds = max(0, now.timeIntervalSince(date))
        let tau = target > level ? 0.032 : 0.15
        let decay = exp(-seconds / tau)
        let area = target * seconds + (level - target) * tau * (1 - decay)
        return (phase + seconds * 0.9 + area * 6.2, target + (level - target) * decay)
    }

    mutating func setLevel(_ input: Double, at now: Date) {
        (phase, level) = sample(at: now)
        date = now
        // Audio taps supply linear RMS. Stay nearly flat in a quiet room and surge cleanly with speech.
        target = Self.normalize(input)
    }
}

private struct VoiceWaves: View {
    let level: Double
    let breathing: Bool
    let paused: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var motion = VoiceWaveMotion()

    var body: some View {
        let still = reduce || paused
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: still)) { frame in
            let sample = motion.sample(at: frame.date)
            let phase = still ? 1.1 : sample.phase
            let energy = still ? 0.03 : (breathing ? 0.09 + 0.06 * sin(phase * 1.45) : sample.level)
            Canvas { context, size in
                draw(in: &context, size: size, phase: phase, energy: energy)
            }
        }
        .onChange(of: level, initial: true) { _, input in motion.setLevel(input, at: Date()) }
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, phase: Double, energy: Double) {
        guard size.width > 1, size.height > 1 else { return }
        let paint = GraphicsContext.Shading.linearGradient(
            Gradient(colors: VoiceAurora.colors(scheme)), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        // Leave space for the stroke, its reflection and bloom at loud peaks.
        let amplitude = size.height * (0.028 + energy * 0.335)
        let steps = max(36, Int(size.width / 2))
        let dark = scheme == .dark
        for strand in 0..<3 {
            let offset = Double(strand) * 2 * .pi / 3
            var edge = Path()
            var fold = [CGPoint]()
            fold.reserveCapacity(steps + 1)
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let taper = sin(.pi * u)
                let a = 3.6 * .pi * u - phase + offset
                let b = 5.4 * .pi * u + 0.64 * phase + offset * 0.8
                let wave = 0.72 * sin(a + 0.42 * cos(b)) + 0.28 * sin(b)
                let x = u * size.width
                let y = size.height / 2 + amplitude * taper * wave
                let width = taper * (0.7 + 0.36 * amplitude) * sin(a * 0.66 + 0.7 * phase + offset)
                let point = CGPoint(x: x, y: y)
                if i == 0 { edge.move(to: point) } else { edge.addLine(to: point) }
                fold.append(CGPoint(x: x, y: y + width))
            }
            var veil = edge
            for point in fold.reversed() { veil.addLine(to: point) }
            veil.closeSubpath()
            context.drawLayer { bloom in
                bloom.addFilter(.blur(radius: 1.8 + 2.8 * energy))
                bloom.opacity = (dark ? 0.30 : 0.16) + 0.42 * energy
                bloom.stroke(edge, with: paint, lineWidth: 1.8 + 4.2 * energy)
            }
            context.opacity = 0.14 + 0.28 * energy
            context.fill(veil, with: paint)
            context.opacity = 0.88 + 0.12 * energy
            context.stroke(edge, with: paint, lineWidth: 1.1 + 0.6 * energy)
            context.opacity = dark ? (0.32 + 0.30 * energy) : (0.16 + 0.16 * energy)
            context.stroke(edge, with: .color(.white), lineWidth: 0.45)
            context.opacity = 1
        }
    }
}
