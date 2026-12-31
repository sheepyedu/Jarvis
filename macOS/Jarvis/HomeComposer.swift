import AppKit
import Combine
import SwiftUI

@MainActor final class HomeComposer: ObservableObject {
    private static let preferredAgentKey = "jarvis.home.agent.v1"
    let defaults: UserDefaults
    @Published var address = UUID()
    @Published private var preferredAgent: WorkAgent
    var agent: WorkAgent {
        get { configuration?.agent ?? preferredAgent }
        set {
            guard !configurationLocked else { return }
            preferredAgent = newValue
            defaults.set(newValue.rawValue, forKey: Self.preferredAgentKey)
        }
    }
    @Published var choices: [WorkAgent: WorkOptions] = [:]
    var options: WorkOptions {
        get {
            if let configuration { return configuration.options }
            if choices[agent] == nil, agent == .codex, ConnectorAI.enabled,
                let name = UserDefaults.standard.string(forKey: "jarvis.assistant.model"), WorkOptions.valid(name)
            {
                return .init(model: name, effort: "high", tier: "")
            }
            return choices[agent] ?? WorkOptions.load(agent, defaults, home: true)
        }
        set {
            guard !configurationLocked else { return }
            choices[agent] = newValue
            defaults.set(
                try? JSONEncoder().encode(newValue),
                forKey: "jarvis.home.options." + agent.rawValue)
        }
    }
    @Published private(set) var configuration: ConversationConfiguration?
    var configurationLocked: Bool { configuration != nil }
    func bindConfiguration(_ value: ConversationConfiguration?) {
        let old = agent
        if confirmedClaudeModel != nil { confirmedClaudeModel = nil }
        let next = value?.isValid(remote: false) == true ? value : nil
        if configuration != next { configuration = next }
        if old != agent { installedSkills = [] }
        if panel == .models { panel = nil }
    }
    @Published var folder: URL?
    // Keep unfinished drops with the draft that received them, even while
    // another conversation uses the shared editor.
    @MainActor @Observable final class DraftFiles {
        var files = [URL]()
        var pendingTransfers = 0
        var preparing = false
        var error: String?
        @ObservationIgnored var tail: Task<Void, Never>?
        var discarded = false

        func attach(_ urls: [URL]) {
            for input in urls where input.isFileURL {
                // A pasted directory may arrive without a trailing slash.
                let url = !input.hasDirectoryPath && (try? input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                    ? input.appendingPathComponent("", isDirectory: true) : input
                guard !files.contains(url) else { continue }
                guard files.count < 32 else {
                    error = JarvisLanguage.text("最多 32 个附件", "32 attachments maximum")
                    break
                }
                files.append(url)
            }
        }
    }
    @Published var attachments = DraftFiles()
    var files: [URL] {
        get { attachments.files }
        set { attachments.files = newValue }
    }
    var temporaryFiles: Set<URL> = []
    var pendingTransfers: Int { attachments.pendingTransfers + (attachments.preparing ? 1 : 0) }
    var unsettled: Bool { pendingTransfers > 0 || !files.isEmpty }
    @Published var panel: ChatPanel?
    @Published var installedSkills: [ChatCommand] = []
    @Published var providerCatalog: [ChatCommand] = []
    var providerCatalogAgent: WorkAgent?
    var providerFolder: URL?
    @Published private(set) var confirmedClaudeModel: String?
    func applyCatalog(_ driver: WorkRPC) {
        if driver.agent == .claude, agent == .claude, configurationLocked, driver.options == options,
            let actual = driver.confirmedClaudeModel, actual != confirmedClaudeModel
        {
            confirmedClaudeModel = actual
        }
        let commands = driver.providerCommands
        guard driver.agent == agent, !commands.isEmpty else { return }
        providerFolder = folder
        providerCatalogAgent = agent
        if providerCatalog != commands { providerCatalog = commands }
    }
    @Published var catalogs: [WorkAgent: [WorkModel]] = [:]
    var catalogScopes: [WorkAgent: WorkCatalogScope] = [:]
    var catalogRefresh: UUID?
    @Published var catalogFailure: WorkCatalogFailure?
    var catalogProblem: Bool { catalogFailure != nil }
    @Published var loadingModels = false
    @Published var toolsEnabled = true
    var error: String? {
        get { attachments.error }
        set { attachments.error = newValue }
    }
    @Published var focusRequest = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.preferredAgent = defaults.string(forKey: Self.preferredAgentKey)
            .flatMap(WorkAgent.init(rawValue:)) ?? .codex
    }

    func requestFocus() { focusRequest += 1 }

    func attach(_ urls: [URL]) { attachments.attach(urls) }

    func removeFiles(_ items: [URL]? = nil, cleanup: Bool = true) {
        for url in items ?? files {
            files.removeAll { $0 == url }
            if cleanup, temporaryFiles.remove(url) != nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func imageInputIssue(_ items: [URL], english: Bool) -> String? {
        guard agent == .codex, items.contains(where: WorkFiles.inlineImage) else { return nil }
        // A custom Responses endpoint can reuse a CLI model name with different capabilities.
        if ConnectorAI.enabled || WorkDiscovery.shared.accounts[agent]?.inheritedAPI == true {
            return nil
        }
        guard currentModel?.explicitlyTextOnly == true else { return nil }
        return english
            ? "This model does not accept images. Remove the images or choose a vision model. Your draft was kept."
            : "当前模型不支持图片输入。请移除图片或选择支持图片的模型，草稿已保留。"
    }

    func chooseFiles(_ folders: Bool) {
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { intake(panel.urls) }
    }

    func chooseFolder(_ title: String, editor: Binding<String>? = nil) {
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = title
        if panel.runModal() == .OK, let url = panel.url, folder != url {
            folder = url
            requestFocus()
        }
    }
}
