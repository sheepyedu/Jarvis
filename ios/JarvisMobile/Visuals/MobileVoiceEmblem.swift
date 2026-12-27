import SwiftUI

enum VoiceAurora {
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
    let voice: VoiceController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var symbol: String {
        if voice.failed { return "exclamationmark" }
        return voice.muted ? "mic.slash.fill" : "waveform"
    }

    private var energy: Double {
        guard !reduce else { return 0 }
        let level: Double = voice.pipeline.phase == .speaking ? voice.aiLevel : (voice.muted ? 0 : voice.micLevel)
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

    @Environment(MobileAppStore.self) private var app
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
        let halo = voice
        let glow = Color(red: 0.69, green: 0.90, blue: 1)
        let sendFill = dark ? Color(red: 0.15, green: 0.25, blue: 0.36) : ink
        let fill = voice ? ink : ready ? sendFill : Color.primary.opacity(0.09)
        let sendColor = ready ? (dark ? glow : Color.white) : Color.primary.opacity(0.45)
        Button(action: voice ? onToggleVoice : onSend) {
            Image(systemName: symbol)
                .font(.system(size: voice && active ? 14 : 17, weight: .semibold))
                .contentTransition(reduce ? .identity : .symbolEffect(.replace))
                .foregroundStyle(voice ? (dark ? glow : Color.white) : sendColor)
                .frame(width: 44, height: 44)
                .background(fill, in: Circle())
                .overlay {
                    Circle().strokeBorder(VoiceAurora.gradient(scheme), lineWidth: active ? 2.2 : 1)
                        .opacity(halo ? 1 : 0)
                }
                .background {
                    Circle().fill(VoiceAurora.gradient(scheme)).blur(radius: 6)
                        .opacity(halo ? 0.46 : 0)
                }
                .contentShape(Circle())
                .scaleEffect(!reduce && voice && hovering ? 1.06 : 1)
        }
        .buttonStyle(.plain).disabled(!ready && !voice)
        .accessibilityLabel(title).accessibilityIdentifier(voice ? "chat.voice" : "chat.send").help(title)
        .onHover { hovering = $0 }
        .animation(reduce ? nil : .spring(duration: 0.30, bounce: 0.18), value: symbol)
        .animation(reduce ? nil : .smooth(duration: 0.18), value: hovering)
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

struct VoiceWaves: View {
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
