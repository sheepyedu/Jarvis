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
    var voice = false
    var replyText: String? = nil

    // Some providers echo their final answer in the last progress event.
    // Only coalesce adjacent, finished, identical text in the presentation.
    nonisolated static func displayed(_ activity: ChatActivity, reply: String?) -> [ChatActivity.Step] {
        guard activity.ended != nil, activity.phase == .done, let reply,
              let last = activity.steps.last, last.kind == .update, last.state == .done,
              last.generatedImage == nil, !last.id.hasPrefix("image:"),
              !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              last.text.trimmingCharacters(in: .whitespacesAndNewlines) ==
                  reply.trimmingCharacters(in: .whitespacesAndNewlines) else { return activity.steps }
        return Array(activity.steps.dropLast())
    }

    struct Segment: Identifiable {
        let id: String
        var steps: [ChatActivity.Step]
        var progress: Bool { steps.first?.kind == .update }
    }
    nonisolated static func segments(_ steps: [ChatActivity.Step]) -> [Segment] {
        var groups = [Segment]()
        for step in steps {
            if step.kind == .update && step.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {continue}
            if step.kind != .update && groups.last?.progress == false {
                groups[groups.count - 1].steps.append(step)
            } else {
                groups.append(Segment(id:step.id,steps:[step]))
            }
        }
        return groups
    }

    var body: some View {
        let steps = Self.displayed(value,reply:replyText)
        let groups = Self.segments(steps)
        VStack(alignment: .leading, spacing: 12) {
            if groups.isEmpty {
                if value.steps.isEmpty || !steps.isEmpty {
                    ActivityDetails(value:value,en:en,writing:writing,steps:steps,compact:false)
                }
            } else {
                ForEach(groups) { segment in
                    if segment.progress, let update=segment.steps.first {
                        if update.id.hasPrefix("image:") {
                            GeneratedImageRow(step:update,en:en)
                        } else {
                            StreamText(text:update.text,compact:true,english:en)
                                .equatable()
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .accessibilityIdentifier("chat.progress")
                        }
                    } else {
                        ActivityDetails(value:value,en:en,writing:writing,steps:segment.steps,compact:true,voice:voice)
                    }
                }
                if value.ended == nil && groups.last?.progress == true {
                    ActivityDetails(value:value,en:en,writing:writing,steps:[],compact:false)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// Shared labels and grouping state for the native and WebKit readers.
struct ActivitySummary {
    let value: ChatActivity
    let en: Bool
    var writing = false
    let steps: [ChatActivity.Step]
    let compact: Bool
    var voice = false
    var primary: Bool { (!compact && value.steps.isEmpty) || steps.first?.id == value.steps.first?.id }
    var running: Bool { value.ended == nil && (!compact || value.steps.last?.id == steps.last?.id) }
    var title: String {
        if compact {
            let tools = steps.filter { $0.kind == .tool }
            let failed = tools.filter { $0.state == .failed }.count
            let count = tools.count
            if count == 0 {return en ? "Activity" : "执行记录"}
            let label = en ? "\(count) tool call\(count == 1 ? "" : "s")" : "已调用 \(count) 次工具"
            let prefix = voice && primary ? (en ? "Thinking & activity · " : "思考与执行 · ") : ""
            return prefix + label + (failed == 0 ? "" : (en ? " · \(failed) failed" : " · \(failed) 个失败"))
        }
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
    func label(_ step: ChatActivity.Step) -> String {
        switch step.kind {
        case .summary: return en ? "Reasoning summary" : "思考摘要"
        case .plan: return en ? "Plan" : "计划"
        case .update: return en ? "Progress" : "进展"
        case .tool:
            return HomeTool(rawValue: step.text)?.label(en)
                ?? (step.text == "tool" ? (en ? "Tool" : "调用工具") : step.text)
        }
    }
    func seconds(_ end: Date) -> String {
        let t = max(0, Int(end.timeIntervalSince(value.started)))
        if t == 0 { return en ? "<1s" : "不到 1 秒" }
        if t < 60 { return en ? "\(t)s" : "\(t) 秒" }
        return en ? "\(t/60)m \(t%60)s" : "\(t/60) 分 \(t%60) 秒"
    }
    func detail(_ detail: String, for step: ChatActivity.Step) -> String {
        guard step.kind == .tool, detail.range(of: #"^\d+ ms$"#, options: .regularExpression) != nil else { return detail }
        let note = en ? "Only duration was recorded." : "此条旧记录仅保存了耗时。"
        return "\(step.text)\n\(detail)\n\(note)"
    }
}

private struct ActivityDetails: View {
    let value: ChatActivity
    let en: Bool
    var writing = false
    let steps: [ChatActivity.Step]
    let compact: Bool
    var voice = false
    @State private var groupOpen = false
    @State private var timelineHeight:CGFloat = 260
    @ObservedObject private var disclosure = ChatDisclosure.shared
    private var summary: ActivitySummary {
        ActivitySummary(value: value, en: en, writing: writing, steps: steps, compact: compact, voice: voice)
    }
    private var expanded: Bool { summary.primary ? disclosure.open.contains(value.id) : groupOpen }
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var timeline: some View {
        let running = summary.running
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(steps) { step in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Image(
                            deskIcon: step.kind == .tool
                                ? step.state.icon
                                : step.kind == .plan
                                    ? "list.bullet" : step.kind == .summary ? "sparkle" : "text.bubble"
                        )
                        .frame(width: 16).foregroundStyle(step.kind == .tool ? step.state.tint : Color.secondary)
                        Text(summary.label(step)).fontWeight(.medium)
                        if step.kind == .tool {
                            Text(step.state.title(en)).deskFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let detail=step.detail {
                        ToolActivityDetail(text: summary.detail(detail, for: step), en: en)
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
                    Image(deskIcon: "text.alignleft").frame(width: 16)
                    Text(en ? "First text after " + summary.seconds(first) : summary.seconds(first) + "后开始返回正文")
                }.foregroundStyle(.secondary)
            }
            if steps.isEmpty {
                Text(
                    running && !writing
                        ? (en ? "Waiting for a public update from the provider…" : "正在等待客户端返回进展…")
                        : (en ? "The provider returned no public summary for this turn." : "本轮客户端未返回公开摘要。")
                )
                .foregroundStyle(.secondary)
            }
        }.deskFont(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        let running = summary.running
        return VStack(alignment: .leading, spacing: 7) {
            Button {
                withAnimation(reduced ? nil : .easeInOut(duration: 0.14)) {
                    if summary.primary { disclosure.toggle(value.id) } else { groupOpen.toggle() }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(deskIcon: running ? "sparkles" : compact ? "terminal" : "clock.arrow.circlepath").foregroundStyle(
                        running ? Color.indigo : .secondary)
                    Text(summary.title).fontWeight(.medium)
                    if compact && !running { EmptyView() } else if let ended = value.ended {
                        Text(summary.seconds(ended)).monospacedDigit().foregroundStyle(.tertiary)
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(summary.seconds(tick.date)).monospacedDigit().foregroundStyle(.tertiary)
                        }
                    }
                    if !compact && !value.steps.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(en ? "\(value.steps.count) steps" : "\(value.steps.count) 步").foregroundStyle(.secondary)
                    }
                    Image(deskIcon: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(
                        .degrees(expanded ? 90 : 0))
                }.deskFont(.callout).foregroundStyle(.secondary).padding(.vertical, 4).contentShape(Rectangle())
            }.deskButtonCursors(.plain).accessibilityIdentifier("chat.activity")
                .accessibilityValue(expanded ? (en ? "Expanded" : "已展开") : (en ? "Collapsed" : "已收起"))
            if running && !writing {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let elapsed = Int(tick.date.timeIntervalSince(value.lastSignal ?? value.started))
                    if value.retry != nil || elapsed >= 20 {
                        Text(value.retry != nil
                            ? (en ? "The client will retry. No need to resend." : "客户端会自动重试，无需重复发送。")
                            : (en ? "No new progress for \(elapsed)s. Waiting for the client." : "已有 \(elapsed) 秒没有新进展，正在等待客户端响应。"))
                            .deskFont(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if expanded {
                DeskScrollView {
                    timeline.onGeometryChange(for:CGFloat.self) { geometry in
                        min(260,max(1,ceil(geometry.size.height)))
                    } action: { timelineHeight = $0 }
                }.frame(height:timelineHeight,alignment:.topLeading)
                    .scrollBounceBehavior(.basedOnSize)
                    .background(.primary.opacity(0.034), in: .rect(cornerRadius: 13))
            }
        }
    }
}

struct ChatLiveReply: View {
    let frame: ChatFrame
    let en: Bool
    var voice = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChatActivityView(value: frame.activity, en: en, writing: !frame.text.isEmpty, voice: voice, replyText:frame.text).id(frame.activity.id)
            if !frame.text.isEmpty { StreamText(text: frame.text, english: en).equatable() }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain).accessibilityLabel("Jarvis")
    }
}
