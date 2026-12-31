import SwiftUI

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
        let enabled = voice || ready
        let fill = Color.primary.opacity(enabled ? (hovering ? 0.80 : 0.94) : 0.09)
        let symbolColor = enabled ? Color(white: dark ? 0.12 : 1) : Color.primary.opacity(0.45)
        Button(action: voice ? onToggleVoice : onSend) {
            Image(deskIcon: symbol)
                .font(.system(size: voice && active ? 14 : 17, weight: .semibold))
                .contentTransition(reduce ? .identity : .symbolEffect(.replace))
                .foregroundStyle(symbolColor)
                .frame(width: 34, height: 34)
                .background(fill, in: Circle())
                .contentShape(Circle())
                .scaleEffect(!reduce && enabled && hovering ? 1.04 : 1)
        }
        .buttonStyle(.plain).deskHandCursor().disabled(!enabled)
        .accessibilityLabel(title).help(title)
        .onHover { hovering = $0 }
        .animation(reduce ? nil : .smooth(duration: 0.16), value: symbol)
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
                Image(deskIcon: "waveform").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .symbolEffect(.variableColor.iterative, isActive: !reduce)
                    .accessibilityLabel(app.t("正在转写", "Transcribing"))
                TranscriptUserText(text: text)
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
        transition(reduce ? .identity : .opacity.animation(.easeOut(duration: 0.16)))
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

    private var symbol: String {
        if failed { return "exclamationmark.triangle.fill" }
        if voice.phase == .speaking { return "speaker.wave.2.fill" }
        if voice.muted { return "mic.slash.fill" }
        if voice.phase == .thinking || voice.phase == .connecting { return "ellipsis" }
        return "waveform"
    }

    private var indicator: some View {
        let ink = failed || (voice.muted && voice.phase != .speaking) ? Color.orange : Color.primary
        return Image(deskIcon: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(ink)
            .frame(width: 28, height: 28)
            .background(ink.opacity(0.07), in: Circle())
            .accessibilityHidden(true)
    }

    private var readout: some View {
        HStack(spacing: 9) {
            indicator
            Text(verbatim: status).deskFont(.system(size: 12.5, weight: .medium))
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
                    Image(deskIcon: "arrow.clockwise").frame(width: 30, height: 30)
                        .background(.primary.opacity(0.06), in: Circle())
                }.help(app.t("重试", "Retry")).accessibilityLabel(app.t("重试", "Retry"))
            } else {
                Button(action: { voice.toggleMute() }) {
                    Image(deskIcon: voice.muted ? "mic.slash.fill" : "mic.fill")
                        .contentTransition(reduce ? .identity : .symbolEffect(.replace))
                        .foregroundStyle(voice.muted ? Color.orange : Color.primary)
                        .frame(width: 30, height: 30)
                        .background(.primary.opacity(0.06), in: Circle())
                }
                .accessibilityLabel(mute).help(mute).disabled(failed)
            }
            if voice.phase == .speaking {
                Button(action: { voice.bargeIn() }) {
                    Image(deskIcon: "hand.raised.fill").frame(width: 36, height: 30)
                        .background(.primary.opacity(0.06), in: Capsule())
                }
                .accessibilityLabel(interrupt).help(interrupt)
                .transition(reduce ? .identity : .scale.combined(with: .opacity))
            }
            Button(action: close) {
                Image(deskIcon: failed ? "xmark" : "phone.down.fill").foregroundStyle(.red)
                    .frame(width: 40, height: 30)
                    .background(.red.opacity(0.12), in: Capsule())
            }.accessibilityLabel(end).help(end)
        }
        .buttonStyle(DeskActionStyle()).deskFont(.system(size: 14, weight: .semibold)).fixedSize()
        .animation(reduce ? nil : .smooth(duration: 0.2), value: voice.phase == .speaking)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let dark = scheme == .dark
        HStack(spacing: 12) {
            readout
            VoiceLevelMeter(level: level)
                .frame(minWidth: 20, maxWidth: .infinity).frame(height: 28)
            controls
        }
        .padding(.leading, 16).padding(.trailing, 12).frame(height: 58)
        .background(dark ? Color(white: 0.17) : Color.white, in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 1).allowsHitTesting(false))
    }
}

/// Respond only to the microphone or playing audio. Idle states need no animation clock.
private struct VoiceLevelMeter: View {
    let level: Double
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var strength: Double {
        guard level.isFinite else { return 0 }
        let gated = max(0, level - 0.0045)
        return min(1, pow(gated / 0.10, 0.58))
    }

    var body: some View {
        GeometryReader { bounds in
            let count = max(3, min(35, Int(bounds.size.width / 5)))
            let step = min(6, bounds.size.width / CGFloat(count))
            let value = strength
            HStack(spacing: max(0, step - 2)) {
                ForEach(0..<count, id: \.self) { index in
                    let distance = abs(2 * Double(index) / Double(count - 1) - 1)
                    let amount = min(1, max(0, (value - distance) * Double(count)))
                    Capsule()
                        .fill(.primary.opacity(0.15 + 0.64 * amount))
                        .frame(width: 2, height: 6 + 12 * (1 - distance))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduce ? nil : .linear(duration: 0.085), value: value)
        }
        .accessibilityHidden(true)
    }
}
