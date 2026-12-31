import Foundation

/// Legacy commands stay local even if a provider is already signed in.
@MainActor enum DispatchChecks {
    static func run(root: URL) async throws {
        let app = JarvisStore(dataFolder: root.appendingPathComponent("retired-dispatch"))
        app.account = WorkAccount(signedIn: true)
        let commands: Set<String> = ["work", "agents", "board", "terminal", "orca", "desktop", "review", "recap"]
        for agent in WorkAgent.allCases {
            let ids = Set(ChatCommand.palette(home: true, agent: agent).map(\.id))
            precondition(ids.isDisjoint(with: commands) && ids.isSuperset(of: ["timer", "resume"]))
        }
        for command in commands {
            let original = "/\(command) keep this text on the Mac"
            app.draft = original
            app.send(records: [])
            precondition(app.draft == original && app.pending == nil && app.chatInput.error != nil)
        }
        precondition(app.desk.agentRuns?.isEmpty != false && app.agentHub.launches.isEmpty)
        print("PASS retired commands do not dispatch or forward text")
    }
}
