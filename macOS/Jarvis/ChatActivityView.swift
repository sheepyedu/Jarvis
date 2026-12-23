import SwiftUI

/// A stable turn id follows a disclosure from the pending view into the saved reply.
/// Only open ids, never personal text, are kept in this short-lived UI cache.
@MainActor final class ChatDisclosure: ObservableObject {
    static let shared = ChatDisclosure()
    @Published private(set) var open = [UUID]()
    func toggle(_ id: UUID) {
        if open.contains(id) { open.removeAll { $0 == id } } else { open = Array((open + [id]).suffix(128)) }
    }
}
struct ChatActivityView: View {
    let value: ChatActivity
    let en: Bool
    var writing = false
    @ObservedObject private var disclosure = ChatDisclosure.shared
    private var expanded: Bool { disclosure.open.contains(value.id) }
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var running: Bool { value.ended == nil }
    private var title: String {
        if running {
            if let reason = value.retry {
                switch reason {
                case .overload: return en ? "Model busy · automatic retry pending" : "模型服务繁忙，等待自动重试"
                case .rateLimit: return en ? "Rate limited · retrying" : "请求受限，等待自动重试"
                case .transport: return en ? "Reconnecting to model" : "正在重新连接模型"
                }
            }
            if writing { return en ? "Writing" : "正在回答" }
            if let tool = value.steps.last(where: { $0.kind == .tool && $0.state == .running }) { return label(tool) }
            return en ? "Working" : "正在处理"
        }
        if value.phase == .stopped { return en ? "Stopped" : "已停止" }
        if value.phase == .failed { return en ? "Interrupted" : "已中断" }
        return en ? "Thinking & activity" : "思考与执行"
    }
    private func label(_ step: ChatActivity.Step) -> String {
        switch step.kind {
        case .summary: return en ? "Reasoning summary" : "思考摘要"
        case .plan: return en ? "Plan" : "计划"
        case .update: return en ? "Progress" : "进展"
        case .tool:
            return HomeTool(rawValue: step.text)?.label(en)
                ?? (step.text == "tool" ? (en ? "Tool" : "调用工具") : step.text)
        }
    }
    private func seconds(_ end: Date) -> String {
        let t = max(0, Int(end.timeIntervalSince(value.started)))
        if t == 0 { return en ? "<1s" : "不到 1 秒" }
        if t < 60 { return en ? "\(t)s" : "\(t) 秒" }
        return en ? "\(t/60)m \(t%60)s" : "\(t/60) 分 \(t%60) 秒"
    }
    private var timeline: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(value.steps) { step in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Image(
                            systemName: step.kind == .tool
                                ? step.state.icon
                                : step.kind == .plan
                                    ? "list.bullet" : step.kind == .summary ? "sparkle" : "text.bubble"
                        )
                        .frame(width: 16).foregroundStyle(step.kind == .tool ? step.state.tint : Color.secondary)
                        Text(label(step)).fontWeight(.medium)
                        if step.kind == .tool {
                            Text(step.state.title(en)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let detail=step.detail {
                        let old = step.kind == .tool && detail.range(of:#"^\d+ ms$"#,options:.regularExpression) != nil
                        let note = en ? "Only duration was recorded." : "此条旧记录仅保存了耗时。"
                        ToolActivityDetail(text:old ? "\(step.text)\n\(detail)\n\(note)" : detail,en:en)
                    }
                    if step.kind != .tool {
                        StreamText(text: step.text, compact: true, english: en).padding(.leading, 23)
                    }
                }
            }
            if let n = value.retries {
                Text(en ? "Automatic retries: \(n)" : "自动重试 \(n) 次").foregroundStyle(.secondary)
            }
            if let first = value.firstTextAt {
                HStack(spacing: 7) {
                    Image(systemName: "text.alignleft").frame(width: 16)
                    Text(en ? "First text after " + seconds(first) : seconds(first) + "后开始返回正文")
                }.foregroundStyle(.secondary)
            }
            if value.steps.isEmpty {
                Text(
                    running && !writing
                        ? (en ? "Waiting for a public update from the provider…" : "正在等待客户端返回进展…")
                        : (en ? "The provider returned no public summary for this turn." : "本轮客户端未返回公开摘要。")
                )
                .foregroundStyle(.secondary)
            }
        }.font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.14)) { disclosure.toggle(value.id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: running ? "sparkles" : "clock.arrow.circlepath").foregroundStyle(
                        running ? Color.indigo : .secondary)
                    Text(title).fontWeight(.medium)
                    if let ended = value.ended {
                        Text(seconds(ended)).monospacedDigit().foregroundStyle(.tertiary)
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(seconds(tick.date)).monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                    if !value.steps.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(en ? "\(value.steps.count) steps" : "\(value.steps.count) 步").foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(
                        .degrees(expanded ? 90 : 0))
                }.font(.callout).foregroundStyle(.secondary).padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("chat.activity")
                .accessibilityValue(expanded ? (en ? "Expanded" : "已展开") : (en ? "Collapsed" : "已收起"))
            if running && !writing {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let elapsed = Int(tick.date.timeIntervalSince(value.lastSignal ?? value.started))
                    if value.retry != nil || elapsed >= 20 {
                        Text(value.retry != nil
                            ? (en ? "The client will retry. No need to resend." : "客户端会自动重试，无需重复发送。")
                            : (en ? "No new progress for \(elapsed)s. Waiting for the client." : "已有 \(elapsed) 秒没有新进展，正在等待客户端响应。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if expanded {
                ViewThatFits(in: .vertical) {
                    timeline.fixedSize(horizontal: false, vertical: true)
                    ScrollView { timeline }
                }.frame(maxHeight: 260, alignment: .topLeading)
                    .background(.primary.opacity(0.034), in: .rect(cornerRadius: 13))
            }
        }
    }
}

struct ChatLiveReply: View {
    let frame: ChatFrame
    let en: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Prism(moving: true, engaged: true).frame(width: 25, height: 25)
                Text("Jarvis").font(.headline)
            }
            ChatActivityView(value: frame.activity, en: en, writing: !frame.text.isEmpty).id(frame.activity.id)
            if !frame.text.isEmpty { StreamText(text: frame.text, english: en).equatable().id(frame.activity.id) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
