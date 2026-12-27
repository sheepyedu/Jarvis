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
    static func displayed(_ activity: ChatActivity, reply: String?) -> [ChatActivity.Step] {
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
    static func segments(_ steps: [ChatActivity.Step]) -> [Segment] {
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
    private var primary:Bool { (!compact && value.steps.isEmpty) || steps.first?.id == value.steps.first?.id }
    private var expanded: Bool { primary ? disclosure.open.contains(value.id) : groupOpen }
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var running: Bool { value.ended == nil && (!compact || value.steps.last?.id == steps.last?.id) }
    private var title: String {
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
            ForEach(steps) { step in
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
            if steps.isEmpty {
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
                withAnimation(reduced ? nil : .easeInOut(duration: 0.14)) {
                    if primary { disclosure.toggle(value.id) } else { groupOpen.toggle() }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: running ? "sparkles" : compact ? "terminal" : "clock.arrow.circlepath").foregroundStyle(
                        running ? Aizuri.jade : Aizuri.secondary)
                    Text(title).fontWeight(.medium)
                    if compact && !running { EmptyView() } else if let ended = value.ended {
                        Text(seconds(ended)).monospacedDigit().foregroundStyle(Aizuri.caption)
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            Text(seconds(tick.date)).monospacedDigit().foregroundStyle(Aizuri.caption)
                        }
                    }
                    if !compact && !value.steps.isEmpty {
                        Text("·").foregroundStyle(.tertiary)
                        Text(en ? "\(value.steps.count) steps" : "\(value.steps.count) 步").foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(
                        .degrees(expanded ? 90 : 0))
                }.font(.callout).foregroundStyle(Aizuri.secondary)
                    .padding(.vertical, 5).padding(.horizontal, 8)
                    .background(expanded ? Aizuri.well : Aizuri.field, in: .rect(cornerRadius: 5))
                    .contentShape(Rectangle())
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
                ScrollView {
                    timeline.onGeometryChange(for:CGFloat.self) { geometry in
                        min(260,max(1,ceil(geometry.size.height)))
                    } action: { timelineHeight = $0 }
                }.frame(height:timelineHeight,alignment:.topLeading)
                    .scrollBounceBehavior(.basedOnSize)
                    .printSurface(Aizuri.field, radius: 7)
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
            HStack(spacing: 9) {
                Prism(moving: true, engaged: true).frame(width: 25, height: 25)
                Text(SectionID.jarvis.title(en)).font(.headline)
            }
            ChatActivityView(value: frame.activity, en: en, writing: !frame.text.isEmpty, voice: voice, replyText:frame.text).id(frame.activity.id)
            if !frame.text.isEmpty { StreamText(text: frame.text, english: en).equatable() }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
