import SwiftUI

/// A single presentation owner per composer. Compact and full layouts never compete for the same popover.
extension WorkSession {
    var availableModels: [WorkModel] { catalogs[agent] ?? WorkModel.defaults(agent) }
    var currentModel: WorkModel? { availableModels.first { $0.id == options.model } }
    var modelName: String {
        if homeEditor, !configurationLocked, agent == .codex, ConnectorAI.enabled, choices[agent] == nil,
            let value = UserDefaults.standard.string(forKey: "jarvis.assistant.model")
        {
            return value
        }
        guard !options.model.isEmpty else { return agent.title }
        return currentModel?.name ?? options.model
    }
    func choose(_ model: WorkModel) {
        let old = options
        let value = WorkOptions(
            model: model.id,
            effort: agent != .antigravity && model.efforts.contains(old.effort) ? old.effort : model.normal,
            tier: model.tiers.contains(where: { $0.id == old.tier }) ? old.tier : "")
        options = value
    }
    func refreshModels(_ provider: WorkAgent) async {
        if provider != .claude { loadingModels = true }
        defer { if !Task.isCancelled { loadingModels = false } }
        do {
            let result = try await WorkModel.catalog(provider)
            guard !Task.isCancelled, provider == agent else { return }
            catalogs[provider] = result
            catalogProblem = false
        } catch { if !Task.isCancelled && agent == provider { catalogProblem = true } }
    }
    func pickEngine(_ provider: WorkAgent, editor: Binding<String>) {
        guard !configurationLocked, agent != provider, !active, !sending, pendingTransfers == 0 else { return }
        if homeEditor {
            agent = provider
            installedSkills = []
            error = nil
        } else {
            update(agent: provider, directory: folder, editor: editor)
        }
        account = nil
    }
}
func effortName(_ level: String, _ en: Bool) -> String {
    if en { return level.isEmpty ? "Default" : level.capitalized }
    return [
        "": "默认", "none": "无", "low": "低", "medium": "中", "high": "高", "xhigh": "极高", "max": "最大", "ultra": "Ultra",
        "persistent": "持续",
    ][level] ?? level
}
struct WorkModelMenu: View {
    @ObservedObject var work: WorkSession
    let en: Bool
    var compact = false
    private var modelLabel: some View {
        let title = work.modelName
        let effort = work.options.effort
        let embedded = !effort.isEmpty && title.lowercased().contains("(" + effort.lowercased() + ")")
        return HStack(spacing: 5) {
            WorkBadge(agent: work.agent, size: 17)
            Text(verbatim: title).font(.system(size: 13, weight: .medium))
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            if !effort.isEmpty && !embedded {
                Text(effortName(effort, en)).foregroundStyle(.secondary).fixedSize()
            }
            if work.configurationLocked && !work.options.tier.isEmpty {
                Image(systemName: "bolt.fill").foregroundStyle(.orange)
            }
            Image(systemName: work.configurationLocked ? "lock.fill" : "chevron.down").font(.caption2)
                .foregroundStyle(.secondary)
        }.padding(.horizontal, 6).frame(minHeight: 30).contentShape(Rectangle())
    }
    private var modelButton: some View {
        let detail = [work.agent.title, work.modelName, effortName(work.options.effort, en)].joined(separator: " · ")
        let change = en ? "Provider, model and effort" : "切换客户端、模型与思考强度"
        let lock = en ? "View locked settings" : "查看已锁定的配置"
        let hint = work.configurationLocked ? (en ? "New chat to switch" : "新建对话可更换配置") : change
        return Button {
            work.panel = .models
        } label: {
            modelLabel
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.models")
        .accessibilityLabel(work.configurationLocked ? lock : change)
        .accessibilityValue(detail).help(detail + "\n" + hint)
    }
    var body: some View {
        let pick = work.options
        let selectedTier = work.currentModel?.tiers.first { $0.id == pick.tier }
        let fast =
            selectedTier.map { $0.id == "priority" || $0.id == "fast" || $0.name.lowercased() == "fast" } ?? false
        return HStack(spacing: 4) {
            modelButton
            if work.agent == .codex && !work.configurationLocked {
                let tiers = work.currentModel?.tiers ?? []
                let title = selectedTier?.name ?? (pick.tier.isEmpty ? (en ? "Standard" : "标准") : pick.tier)
                let icon = Image(systemName: fast ? "bolt.fill" : "gauge.with.dots.needle.50percent")
                    .foregroundStyle(fast ? Color.orange : Color.secondary).frame(width: 26, height: 28).contentShape(
                        Rectangle())
                Group {
                    if let only = tiers.first, tiers.count == 1, ["fast", "priority"].contains(only.id.lowercased()) {
                        Button {
                            work.options.tier = fast ? "" : only.id
                        } label: {
                            icon
                        }
                        .buttonStyle(.plain)
                        .help(
                            fast
                                ? (en ? "Switch to standard" : "恢复标准速度")
                                : (en ? "Use Fast · May use more quota" : "开启快速模式，可能消耗更多用量"))
                    } else if !tiers.isEmpty {
                        Menu {
                            Button {
                                work.options.tier = ""
                            } label: {
                                Label(en ? "Standard" : "标准", systemImage: pick.tier.isEmpty ? "checkmark" : "circle")
                            }
                            ForEach(tiers) { tier in
                                Button {
                                    work.options.tier = tier.id
                                } label: {
                                    Label(tier.name, systemImage: pick.tier == tier.id ? "checkmark" : "circle")
                                }
                            }
                        } label: {
                            icon
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(title)
                    } else {
                        Button {
                            work.panel = .models
                        } label: {
                            icon
                        }.buttonStyle(.plain).help(en ? "Choose model and speed" : "选择模型和速度")
                    }
                }.accessibilityIdentifier("chat.speed").accessibilityLabel(en ? "Speed" : "速度").accessibilityValue(
                    title)
            }
        }.font(.system(size: 13)).disabled(work.active || work.sending || work.pendingTransfers > 0)
    }
}

struct ChatModelPicker: View {
    @ObservedObject var work: WorkSession
    @Binding var editor: String
    let en: Bool
    @State private var query = ""
    @State private var refresh = 0
    private func t(_ cn: String, _ us: String) -> String { en ? us : cn }
    private var listed: [WorkModel] {
        work.availableModels.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || $0.id.localizedCaseInsensitiveContains(query)
        }
    }
    private func chip(_ title: String, _ on: Bool, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: on ? .semibold : .regular)).fixedSize()
                .padding(.horizontal, 9).frame(height: 27)
                .background(on ? Color.indigo.opacity(0.17) : .primary.opacity(0.045), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.indigo.opacity(0.28) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier(id).accessibilityValue(on ? "1" : "0")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(t("聊天模型", "Chat model")).font(.headline)
                Spacer()
                if work.loadingModels { ProgressView().controlSize(.mini) }
                Button {
                    refresh += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.buttonStyle(.borderless).help(t("刷新模型", "Refresh models"))
                Button(t("完成", "Done")) { work.panel = nil }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 5) {
                ForEach(WorkAgent.allCases) { a in
                    Button {
                        work.pickEngine(a, editor: $editor)
                        query = ""
                    } label: {
                        HStack(spacing: 4) {
                            WorkBadge(agent: a, size: 16)
                            Text(a.title).font(.system(size: 12, weight: .medium)).fixedSize()
                        }.padding(.horizontal, 9).frame(height: 31)
                            .background(
                                work.agent == a ? Color.indigo.opacity(0.15) : .primary.opacity(0.04),
                                in: .rect(cornerRadius: 8)
                            )
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("chat.engine." + a.rawValue)
                        .accessibilityValue(work.agent == a ? "1" : "0")
                }
            }
            if work.homeEditor {
                Text(
                    t(
                        "发送第一条消息后将锁定客户端和模型配置。新建对话可以重新选择。",
                        "Provider and model settings are fixed after the first message. Start a new chat to change them."
                    )
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField(t("搜索模型或输入完整模型 ID", "Search or enter a model ID"), text: $query)
                .textFieldStyle(.roundedBorder).accessibilityIdentifier("chat.model.search")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(listed) { model in
                        let selected = work.options.model == model.id
                        Button {
                            work.choose(model)
                        } label: {
                            HStack {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(
                                    selected ? Color.indigo : Color.secondary)
                                Text(verbatim: model.id.isEmpty ? t("客户端默认", "CLI default") : model.name)
                                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                                Spacer()
                                if model.images {
                                    Image(systemName: "photo").font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.horizontal, 9).frame(minHeight: 29)
                                .background(
                                    selected ? Color.primary.opacity(0.055) : .clear, in: .rect(cornerRadius: 7)
                                ).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("chat.model." + model.id).help(model.id)
                    }
                    if WorkOptions.valid(query) && !work.availableModels.contains(where: { $0.id == query }) {
                        Button(t("使用模型 ", "Use model ") + query) {
                            work.options = .init(model: query, effort: "", tier: "")
                            query = ""
                        }
                        .buttonStyle(.borderless).padding(6)
                    }
                }
            }.frame(height: min(156, CGFloat(max(1, work.availableModels.count)) * 31)).scrollBounceBehavior(
                .basedOnSize)
            if work.catalogProblem {
                Text(t("无法刷新在线列表，可重试或输入模型 ID。", "Refresh failed. Retry or enter an ID.")).foregroundStyle(.orange)
                    .font(.caption)
            }
            let levels = work.currentModel?.efforts ?? WorkModel.defaults(work.agent)[0].efforts
            if !levels.isEmpty {
                Divider()
                Text(t("思考强度", "Reasoning effort")).font(.subheadline.weight(.semibold))
                let choices = (work.agent == .codex ? [] : [""]) + levels
                ForEach(Array(stride(from: 0, to: choices.count, by: 5)), id: \.self) { start in
                    HStack(spacing: 5) {
                        ForEach(choices.dropFirst(start).prefix(5), id: \.self) { effort in
                            chip(effortName(effort, en), work.options.effort == effort, "chat.effort." + effort) {
                                if work.agent == .antigravity, let current = work.currentModel,
                                    !current.normal.isEmpty, !effort.isEmpty,
                                    let variant = work.availableModels.first(where: {
                                        $0.id == String(current.id.dropLast(current.normal.count)) + effort
                                    })
                                {
                                    work.choose(variant)
                                } else {
                                    work.options.effort = effort
                                }
                            }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(t("速度", "Speed")).font(.subheadline.weight(.semibold))
                if work.agent == .codex {
                    chip(t("标准", "Standard"), work.options.tier.isEmpty, "chat.tier.default") {
                        work.options.tier = ""
                    }
                    ForEach(work.currentModel?.tiers ?? []) { tier in
                        chip(tier.name, work.options.tier == tier.id, "chat.tier." + tier.id) {
                            work.options.tier = tier.id
                        }.help(tier.detail)
                    }
                } else {
                    Text(t("由客户端和模型决定", "Provider managed")).foregroundStyle(.secondary).font(.caption)
                }
            }
            if ["fast", "priority"].contains(work.options.tier.lowercased()) {
                Text(t("加速模式可能消耗更多用量。", "Higher speeds can use more quota.")).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text(verbatim: work.modelName).fixedSize(horizontal: false, vertical: true).font(.caption)
                    .foregroundStyle(
                        .secondary)
                Spacer()
                Button(t("账号与用量", "Account & usage")) { work.panel = .usage }.buttonStyle(.borderless)
            }
        }.padding(16).frame(width: 410).background(Color(nsColor: .windowBackgroundColor))
            .task(id: work.agent.rawValue + String(refresh)) { await work.refreshModels(work.agent) }
    }
}
