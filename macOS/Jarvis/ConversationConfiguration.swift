import SwiftUI

/// A conversation owns its inference settings. Access can always be revoked separately.
struct ConversationConfiguration: Codable, Equatable {
    let provider: String
    let options: WorkOptions
    init(_ agent: WorkAgent, _ options: WorkOptions) {
        self.provider = agent.rawValue
        self.options = options
    }
    var agent: WorkAgent? { WorkAgent(rawValue: provider) }
    var valid: Bool { isValid(remote:false) }
    func isValid(remote:Bool) -> Bool {
        guard let agent else { return false }
        return [options.model, options.effort, options.tier].allSatisfy { $0.isEmpty || WorkOptions.valid($0) }
            && (agent == .codex ? remote || !options.model.isEmpty : options.tier.isEmpty)
    }
}
extension ChatLog {
    var boundConfiguration: ConversationConfiguration? {
        guard !entries.isEmpty else { return nil }
        if let configuration, configuration.valid { return configuration }
        // Older logs only carry the provider and model on each turn. Keep the original route.
        let entry = entries.first { $0.provider.flatMap(WorkAgent.init(rawValue:)) != nil }
        let agent = entry?.provider.flatMap(WorkAgent.init(rawValue:)) ?? .codex
        var fallback = WorkOptions.standard(agent)
        if let model = entry?.model, WorkOptions.valid(model) {
            if model != fallback.model { fallback.effort = "" }
            fallback.model = model
            if agent == .antigravity,
                let level = ["low", "medium", "high", "xhigh", "max"].first(where: { model.hasSuffix("-" + $0) })
            {
                fallback.effort = level
            }
        }
        return ConversationConfiguration(agent, fallback)
    }
}

struct ConversationSettingsDetail: View {
    @ObservedObject var work: HomeComposer
    let en: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(en ? "Conversation settings" : "本次对话配置", deskIcon: "lock.fill").deskFont(.headline)
                Spacer()
                DeskPanelClose(en ? "Close" : "关闭") { work.panel = nil }
            }
            Divider()
            HStack(spacing: 8) {
                WorkBadge(agent: work.agent, size: 20)
                Text(work.agent.title).fontWeight(.medium)
            }
            Text(verbatim: work.modelName).deskFont(.title3.weight(.semibold)).fixedSize(
                horizontal: false, vertical: true
            ).textSelection(.enabled)
            if !work.options.model.isEmpty && work.modelName != work.options.model {
                Text(verbatim: work.options.model).font(.system(.callout, design: .monospaced)).foregroundStyle(
                    .secondary
                ).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            LabeledContent(en ? "Effort" : "思考强度", value: effortName(work.options.effort, en))
            LabeledContent(
                en ? "Speed" : "速度",
                value: work.options.tier.isEmpty
                    ? (work.agent == .codex ? (en ? "Standard" : "标准") : (en ? "Provider default" : "客户端默认"))
                    : work.options.tier)
            Divider()
            Text(
                en
                    ? "These settings are fixed after the first message. Start a new chat to choose another configuration."
                    : "首条消息发出后，此对话的客户端、模型、思考强度和速度已锁定。新建对话可以重新选择。"
            )
            .deskFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(DeskSurfaceStyle.titledInsets()).frame(width: 390)
    }
}
