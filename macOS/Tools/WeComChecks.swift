import Foundation

#if !JARVIS_MEMORY_TEST
#error("Use the isolated check-wecom.sh fixture")
#endif

/// Synthetic vendor responses are supplied only in the disposable test host.
@main @MainActor private enum WeComChecks {
    static func main() async throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["WECOM_TEST_ROOT"]!, isDirectory: true)
        let source = ExtraSource.info("wecom")!
        precondition(source.installed(root) && !source.thirdParty && !source.item(root).connected)
        let auth = WeComConnection.directory(root)
        try files.createDirectory(at: auth, withIntermediateDirectories: true)
        let credential = auth.appendingPathComponent("credentials.enc")
        let clock = ISO8601DateFormatter().date(from:"2026-12-24T13:55:00Z")!
        func read() throws -> DreamInputBatch {
            try DreamInputs.read(root:root, sources:["wecom"], start: clock, end:clock.addingTimeInterval(600))
        }
        func sync(_ selection: String? = nil) async -> Bool {
            await SourceRefresh.shared.refresh(source, root: root, selection: selection)
        }
        let first = await sync("todo")
        precondition(!first && SourceRefresh.shared.errors["wecom"] == "wecom_auth")
        try Data("fixture".utf8).write(to:credential)
        precondition(WeComConnection.hasBinding(root))
        do {
            try await SourceRefresh.shared.authorizeWeCom(root:root) { _ in preconditionFailure("QR replacement") }
            preconditionFailure("Existing authorization must block a new QR")
        } catch let error as ExtraSource.Failure {precondition(error.code=="wecom_disconnect")}
        precondition(!SourceRefresh.shared.active.contains("wecom") && WeComConnection.configured(root))
        precondition(WeComConnection.retainedScope("todo,meeting",english:false).contains("待办、会议"))
        precondition(WeComConnection.retainedScope("todo,meeting",english:true).contains("To-dos, Meetings"))
        let connected = await sync("todo")
        precondition(connected && source.item(root).connected && source.receipt(root)?.count == 1)
        let batch = try read()
        precondition(batch.rows.count==1 && batch.rows.first?.text.contains("fixture detail") == true)
        precondition(batch.rows.first?.source=="wecom" && batch.rows.first?.mine==nil)
        let fresh = await sync()
        let update = try read()
        precondition(fresh && batch.rows.first?.ref == update.rows.first?.ref && update.rows.count == 1)
        let previous = try Data(contentsOf:source.file(root,"snapshot.sqlite3"))
        let denied = await sync("meeting")
        let retained = try Data(contentsOf:source.file(root,"snapshot.sqlite3"))
        let failure = try read()
        precondition(!denied && retained == previous && source.receipt(root)?.scope == "todo")
        precondition(failure.unavailable.contains("wecom") && failure.rows.isEmpty)
        let recovered = await sync()
        precondition(recovered && !source.item(root).issue)
        try WeComConnection.forget(root)
        precondition(!files.fileExists(atPath:credential.path))
        precondition(WeComConnection.hasBinding(root))
        for filename in ["receipt.json","snapshot.sqlite3"] {try files.removeItem(at:source.file(root,filename))}
        precondition(!WeComConnection.hasBinding(root))
        print("PASS WeCom existing authorization rejected, exclusive lock released, retained scope notice in both languages, partial state requires disconnect")
        print("PASS WeCom isolated host: missing authorization, scope sync, Dreaming, stable refresh, failed scope rollback, stale-read guard, recovery and disconnect")
    }
}
