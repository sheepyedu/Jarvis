import SwiftUI

/// A single presentation owner per composer. Compact and full layouts never compete for the same popover.
extension HomeComposer {
    var modelScope: WorkCatalogScope {
        WorkCatalogScope(agent: agent, server: nil, instance: nil, directory: folder?.path)
    }
    var availableModels: [WorkModel] {
        if let items = catalogs[agent], catalogScopes[agent].map({ $0 == modelScope }) ?? true { return items }
        return WorkModel.defaults(agent)
    }
    var currentModel: WorkModel? {
        let selected = options.model
        return availableModels.first { $0.id == selected }
    }
    var modelName: String {
        if agent == .dsh, let currentModel { return currentModel.name }
        if agent == .claude, configurationLocked, let actual = confirmedClaudeModel { return actual }
        if !configurationLocked, agent == .codex, ConnectorAI.enabled, choices[agent] == nil,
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
    func refreshModels(_ provider: WorkAgent, load: (@MainActor (WorkCatalogScope) async throws -> [WorkModel])? = nil) async {
        guard provider == agent, !Task.isCancelled else { return }
        let scope = modelScope, ticket = UUID()
        catalogRefresh = ticket
        loadingModels = true
        catalogFailure = nil
        defer {
            if catalogRefresh == ticket { loadingModels = false; catalogRefresh = nil }
        }
        do {
            let result: [WorkModel]
            if let load { result = try await load(scope) }
            else { result = try await WorkModel.catalog(provider, directory: folder) }
            guard !Task.isCancelled, catalogRefresh == ticket, modelScope == scope else { return }
            guard !result.isEmpty else { throw WorkIssue.noAnswer }
            catalogScopes[provider] = scope
            catalogs[provider] = result
        } catch {
            if !Task.isCancelled && catalogRefresh == ticket && modelScope == scope { catalogFailure = WorkCatalogFailure(error) }
        }
    }
    func pickEngine(_ provider: WorkAgent, editor: Binding<String>) {
        guard !configurationLocked, agent != provider, pendingTransfers == 0 else { return }
        agent = provider
        installedSkills = []
        error = nil
    }
}
func effortName(_ level: String, _ en: Bool) -> String {
    if en { return level.isEmpty ? "Default" : level.capitalized }
    return [
        "": "默认", "none": "无", "off": "关闭", "low": "低", "medium": "中", "high": "高", "xhigh": "极高", "max": "最大", "ultra": "Ultra",
        "persistent": "持续",
    ][level] ?? level
}
struct ChatModelLabel: View {
    let agent: WorkAgent
    let title: String
    let options: WorkOptions
    let locked: Bool
    let en: Bool

    var body: some View {
        let effort = options.effort
        let embedded = !effort.isEmpty && title.lowercased().contains("(" + effort.lowercased() + ")")
        return HStack(spacing: DeskCapsuleStyle.spacing) {
            WorkBadge(agent: agent, size: 17)
            Text(verbatim: title).deskFont(.system(size: 13, weight: .medium))
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            if !effort.isEmpty && !embedded {
                Text(effortName(effort, en)).foregroundStyle(.secondary).fixedSize()
            }
            if locked && !options.tier.isEmpty {
                Image(deskIcon: "bolt.fill").foregroundStyle(.orange)
            }
            Image(deskIcon: locked ? "lock.fill" : "chevron.down").font(.caption2)
                .foregroundStyle(.secondary)
        }.deskFont(.system(size: 13))
    }
}

struct WorkModelMenu: View {
    @ObservedObject var work: HomeComposer
    let en: Bool
    var compact = false

    private var modelButton: some View {
        let names = work.modelName == work.agent.title ? [work.agent.title] : [work.agent.title, work.modelName]
        let detail = (names + [effortName(work.options.effort, en)]).joined(separator: " · ")
        let change = en ? "Provider, model and effort" : "切换客户端、模型与思考强度"
        let lock = en ? "View locked settings" : "查看已锁定的配置"
        let hint = work.configurationLocked ? (en ? "New chat to switch" : "新建对话可更换配置") : change
        return Button {
            work.panel = .models
        } label: {
            ChatModelLabel(agent: work.agent, title: work.modelName, options: work.options,
                           locked: work.configurationLocked, en: en)
        }
        .buttonStyle(DeskCapsuleStyle(selected: work.panel == .models))
        .accessibilityIdentifier("chat.models")
        .accessibilityLabel(work.configurationLocked ? lock : change)
        .accessibilityValue(detail).help(detail + "\n" + hint)
    }
    var body: some View {
        modelButton
            .deskFont(.system(size: 13))
            .disabled(work.pendingTransfers > 0)
    }
}

struct ChatModelPicker: View {
    private struct Refresh: Equatable { let scope: WorkCatalogScope; let revision: Int }
    @ObservedObject var work: HomeComposer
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
            Text(title).deskFont(.system(size: 12, weight: on ? .semibold : .regular)).fixedSize()
                .padding(.horizontal, 9).frame(height: 27)
                .background(on ? Color.indigo.opacity(0.17) : .primary.opacity(0.045), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? Color.indigo.opacity(0.28) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).deskHandCursor().accessibilityIdentifier(id).accessibilityValue(on ? "1" : "0")
    }
    var body: some View {
        let currentID = work.options.model
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(t("聊天模型", "Chat model")).deskFont(.headline)
                Spacer()
                if work.loadingModels { ProgressView().controlSize(.mini) }
                DeskBarButton("arrow.clockwise", t("刷新模型", "Refresh models")) {
                    refresh += 1
                }
                DeskPanelClose(t("关闭", "Close")) { work.panel = nil }
            }
            HStack(spacing: 5) {
                ForEach(WorkAgent.allCases) { a in
                    Button {
                        work.pickEngine(a, editor: $editor)
                        query = ""
                    } label: {
                        HStack(spacing: 4) {
                            WorkBadge(agent: a, size: 16)
                            Text(a.title).deskFont(.system(size: 12, weight: .medium)).fixedSize()
                        }.padding(.horizontal, 9).frame(height: 31)
                            .background(
                                work.agent == a ? Color.indigo.opacity(0.15) : .primary.opacity(0.04),
                                in: .rect(cornerRadius: 8)
                            )
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).deskHandCursor().accessibilityIdentifier("chat.engine." + a.rawValue)
                        .accessibilityValue(work.agent == a ? "1" : "0")
                }
            }
            if work.agent == .dsh {
                Text("DeepSeek Harness · " + (work.currentModel?.name ?? work.modelName))
                    .deskFont(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Text(
                t(
                    "发送第一条消息后将锁定客户端和模型配置。新建对话可以重新选择。",
                    "Provider and model settings are fixed after the first message. Start a new chat to change them."
                )
            )
            .deskFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(t("搜索模型或输入完整模型 ID", "Search or enter a model ID"), text: $query)
                .textFieldStyle(.desk).accessibilityIdentifier("chat.model.search")
                .deskSearchRegion()
            DeskScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(listed) { model in
                        let selected = currentID == model.id
                        Button {
                            work.choose(model)
                        } label: {
                            HStack {
                                Image(deskIcon: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(
                                    selected ? Color.indigo : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: model.id.isEmpty ? t("客户端默认", "CLI default") + (work.agent == .dsh ? " · " + model.name : "") : model.name)
                                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                                    if model.dshDesktopChoice {
                                        Label(t("DSH 桌面端首选","DSH Desktop preference"),deskIcon:"desktopcomputer")
                                            .deskFont(.caption).foregroundStyle(.secondary)
                                    }
                                    if !model.detail.isEmpty {
                                        Text(verbatim:model.detail).deskFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer()
                                if model.images {
                                    Image(deskIcon: "photo").font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.horizontal, 9).frame(minHeight: 29)
                                .background(
                                    selected ? Color.primary.opacity(0.055) : .clear, in: .rect(cornerRadius: 7)
                                ).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("chat.model." + model.id).help(model.id)
                    }
                    if work.agent != .dsh && !(work.agent == .claude && work.catalogFailure == .unsupported)
                        && WorkOptions.valid(query) && !work.availableModels.contains(where: { $0.id == query }) {
                        Button(t("使用模型 ", "Use model ") + query) {
                            work.options = .init(model: query, effort: "", tier: "")
                            query = ""
                        }
                        .buttonStyle(.borderless).deskHandCursor().padding(6)
                    }
                }
            }.frame(height: min(156, CGFloat(max(1, work.availableModels.count)) * 31)).scrollBounceBehavior(
                .basedOnSize)
            if let problem = work.catalogFailure {
                Text(problem.text(en) + t("可刷新后重试。", " Try refreshing.")).foregroundStyle(.orange)
                    .deskFont(.caption)
            }
            let levels = work.currentModel?.efforts ?? WorkModel.defaults(work.agent)[0].efforts
            if !levels.isEmpty {
                Divider()
                Text(t("思考强度", "Reasoning effort")).deskFont(.subheadline.weight(.semibold))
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
                Text(t("速度", "Speed")).deskFont(.subheadline.weight(.semibold))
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
                    Text(t("由客户端和模型决定", "Provider managed")).foregroundStyle(.secondary).deskFont(.caption)
                }
            }
            if ["fast", "priority"].contains(work.options.tier.lowercased()) {
                Text(t("加速模式可能消耗更多用量。", "Higher speeds can use more quota.")).deskFont(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text(verbatim: work.modelName).fixedSize(horizontal: false, vertical: true).deskFont(.caption)
                    .foregroundStyle(
                        .secondary)
                Spacer()
                Button(t("账号与用量", "Account & usage")) { work.panel = .usage }.buttonStyle(.borderless)
            }
        }.padding(DeskSurfaceStyle.titledInsets(content: 16)).frame(width: 486).background(Color(nsColor: .windowBackgroundColor))
            .task(id: Refresh(scope: work.modelScope, revision: refresh)) { await work.refreshModels(work.agent) }
    }
}
