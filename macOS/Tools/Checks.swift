import Foundation
import SwiftUI

@MainActor func checkDesk(_ app: JarvisStore, _ library: MemoryStore) throws {
    let file = app.home.appendingPathComponent("desk-v1.json")
    let perms = try FileManager.default.attributesOfItem(atPath: file.path)
    precondition(perms[.posixPermissions] as? Int == 0o600)
    let backup = app.desk.todos[0]
    var item = backup
    item.finished = Date()
    app.persist(item)
    let after = JarvisStore(dataFolder: app.home)
    precondition(after.desk.todos.count == 1 && after.desk.todos[0].finished != nil)
    precondition(library.add(title: "Project Orion", body: "Orion status", category: .projects))
    precondition(library.save(MemoryRecord(title: "Orion private", body: "Hidden", category: .knowledge, isPrivate: true)))
    let matches = library.matching("Orion")
    precondition(matches.count == 1 && matches[0].title == "Project Orion")
    app.ask("Plan Orion", memoryID: matches[0].id)
    precondition(
        app.composing && app.mode == .chat && app.section == .jarvis && app.chosen == [matches[0].id]
            && app.pending == nil)
    let data = Data("unreadable-test".utf8)
    try data.write(to: file)
    let broken = JarvisStore(dataFolder: app.home)
    precondition(broken.storageProblem)
    broken.persist(item)
    let following = try Data(contentsOf: file)
    precondition(data == following)
    let account = try JSONSerialization.data(withJSONObject: [
        "id": 2, "result": ["account": ["type": "chatgpt", "planType": "pro"]],
    ])
    precondition(WorkBridge.codexAccount(account).signedIn == true)
    for (agent, raw) in [
        (WorkAgent.codex, #"{"type":"item.completed","item":{"type":"agent_message","text":"OK"}}"#),
        (.claude, #"{"result":"OK"}"#), (.antigravity, #"{"response":"OK"}"#),
    ] {
        let result = try WorkBridge.response(Data(raw.utf8), agent: agent)
        precondition(result == "OK")
    }
    checkWorkAccess()
    precondition(ConnectorInfo.catalog.count == 19)
    for en in [false, true] {
        let sample = MemoryPreview.records(en)
        precondition(sample.filter { $0.category == .people }.count == 8)
        precondition(sample.filter { $0.category == .people && $0.circle == .friends }.count == 5)
        precondition(sample.filter { $0.category == .people && $0.circle == .family }.count == 3)
        precondition(Set(sample.map(\.id)).count == sample.count)
        precondition(!library.records.contains(where: { entry in sample.contains(where: { $0.id == entry.id }) }))
    }
}

@MainActor func checkWorkAccess() {
    let suite = "local.jarvis.access.check." + UUID().uuidString
    let scratch = UserDefaults(suiteName: suite)!
    defer { scratch.removePersistentDomain(forName: suite) }
    let composer = HomeComposer(defaults: scratch)
    for agent in WorkAgent.allCases {
        composer.agent = agent
        let args = WorkBridge.arguments(agent, access: .full)
        let safe = WorkBridge.arguments(agent, access: .restricted)
        let assistant = WorkBridge.arguments(agent, access: .full, assistant: true)
        let marker: String
        switch agent {
        case .codex:
            marker = "danger-full-access"
            precondition(args.contains("approval_policy=\"never\"") && safe.contains("read-only"))
            precondition(assistant.contains("read-only") && assistant.contains("--ignore-user-config"))
            precondition(WorkBridge.arguments(.codex, access: .workspace).contains("workspace-write"))
        case .dsh:
            marker = "danger-full-access"
            precondition(safe.contains("read-only") && assistant.contains("read-only"))
        case .antigravity:
            marker = "--dangerously-skip-permissions"
            precondition(args.contains("auto") && !args.contains("--sandbox") && safe.contains("--sandbox"))
            precondition(agent.label(false) == "Antigravity")
        case .claude:
            marker = "bypassPermissions"
            precondition(!args.contains("--tools") && safe.contains("Read,Grep,Glob,AskUserQuestion"))
        }
        precondition(args.contains(marker) && !safe.contains(marker) && !assistant.contains(marker))
        precondition(
            agent.loginArguments.allSatisfy { $0 != marker } && WorkAccess.full.flags(for: agent).contains(marker))
    }
    composer.agent = .claude
    let savedOptions = WorkOptions(model: "sonnet", effort: "medium", tier: "")
    composer.options = savedOptions
    precondition(scratch.string(forKey: "jarvis.home.agent.v1") == WorkAgent.claude.rawValue)
    let reloaded = HomeComposer(defaults: scratch)
    precondition(reloaded.agent == .claude && reloaded.options == savedOptions)
    let locked = ConversationConfiguration(.antigravity, WorkOptions(model: "gemini-4-neon-high", effort: "high", tier: ""))
    reloaded.bindConfiguration(locked)
    precondition(reloaded.configurationLocked && reloaded.agent == .antigravity && reloaded.options == locked.options)
    reloaded.agent = .codex
    reloaded.options = .standard(.codex)
    reloaded.pickEngine(.codex, editor: .constant(""))
    precondition(reloaded.agent == .antigravity && reloaded.options == locked.options)
    reloaded.bindConfiguration(nil)
    precondition(!reloaded.configurationLocked && reloaded.agent == .claude && reloaded.options == savedOptions)
    print("Provider access, isolation and HomeComposer persistence + lock checks passed for all providers")
}
