import AppKit
import CryptoKit
import SwiftUI

@main @MainActor enum ReadingChecks {
    struct Failed: Error { let line: UInt }
    static func check(_ ok: Bool, _ line: UInt = #line) throws {
        if !ok { throw Failed(line: line) }
    }
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let runtime = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let area = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let wire = area.appendingPathComponent("wire.log")
        let mode = area.appendingPathComponent("mode")
        func sent() throws -> String { try String(contentsOf: wire, encoding: .utf8) }
        func reset(_ kind: String = "normal") throws {
            try Data(kind.utf8).write(to: mode)
            try Data().write(to: wire)
        }
        try check(WorkBridge.resolve("codex")?.hasSuffix("/mock-assistant") == true)
        try reset()
        let root = area.appendingPathComponent("Materials", isDirectory: true)
        let library = MaterialLibrary(root: root, runtime: runtime)
        let host = library.reader
        let samples = try fm.contentsOfDirectory(at: area.appendingPathComponent("Samples"), includingPropertiesForKeys: nil)
        await library.upload(samples, english: true)
        try check(library.records.count == samples.count && library.failures.isEmpty)
        let app = JarvisStore(dataFolder: area)
        let panel = NSHostingView(rootView: ResearchLibrary(library: library).environmentObject(app))
        panel.frame = NSRect(x: 0, y: 0, width: 960, height: 690)
        panel.layoutSubtreeIfNeeded()
        try check(panel.fittingSize.height > 0)
        func create(_ title: String) async throws -> String {
            let made: ReadingHost.Created = try await host.run(.init(command: "create", name: title))
            return made.id
        }
        func attach(_ id: String, _ records: [MaterialRecord]) async throws -> ReadingHost.Book {
            let scope: ReadingHost.Book = try await host.run(.init(command: "show", project: id))
            let selection = Dictionary(uniqueKeysWithValues: records.map {
                ($0.id.uuidString, $0.fileURL.deletingLastPathComponent().lastPathComponent)
            })
            return try await host.run(.init(command: "add", project: id, epoch: scope.epoch, selection: selection))
        }
        func study(_ id: String, _ book: ReadingHost.Book) async throws -> ReadingHost.Book {
            try await host.run(.init(command: "study", project: id, epoch: book.epoch, confirmed: book.sources))
        }
        let formats = try await create("Format sweep")
        let expected = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: area.appendingPathComponent("canonical.json")))
        let initial = try await attach(formats, library.records.filter { expected[$0.name] != nil })
        try check(try sent().isEmpty && initial.sources.count == expected.count)
        var turns: [ReadingHost.Progress] = []
        let read: ReadingHost.Book = try await host.run(.init(command: "study", project: formats,
            epoch: initial.epoch, confirmed: initial.sources)) { turns.append($0) }
        let prompts = try sent().split(separator: "\n").map {
            try JSONDecoder().decode(String.self, from: Data($0.utf8))
        }
        try check(turns.map(\.calls) == [1, 2, 3] && turns.map(\.role) == ["plan", "write", "write"])
        try check(turns.last?.charged == read.charged && prompts.count == turns.count)
        var measured = 0
        for (turn, prompt) in zip(turns, prompts) {
            measured += prompt.unicodeScalars.count
            try check(turn.charged == measured)
        }
        try check(read.calls == 3 && read.notes.count == expected.count && read.charged <= 355_000)
        for note in read.notes {
            let excerpt: ReadingHost.Excerpts = try await host.run(.init(command: "inspect", project: formats,
                                                                        epoch: read.epoch, span: note.spans[0]))
            try check(excerpt.items.count == 1 && excerpt.items[0].text == note.text)
            let hash = SHA256.hash(data: Data(note.text.utf8)).map { String(format: "%02x", $0) }.joined()
            try check(expected[note.title] == hash)
        }
        print("PASS installed parser, 10 canonical format hashes, real WorkBridge, citations and native panel")
        try reset()
        let a = area.appendingPathComponent("Secret_A.md")
        let b = area.appendingPathComponent("Public_B.md")
        let secret = "REMOVED_甲_\(UUID().uuidString)"
        try Data(secret.utf8).write(to: a)
        try Data("SURVIVING_B".utf8).write(to: b)
        await library.upload([a, b], english: false)
        let removed = library.records.first { $0.name == a.lastPathComponent }!
        let survivor = library.records.first { $0.name == b.lastPathComponent }!
        let id = try await create("Pilot")
        let second = try await create("Also attached")
        let ticket = try await attach(id, [removed, survivor])
        _ = try await attach(second, [removed])
        _ = try await study(id, ticket)
        try check(try sent().contains(secret))
        try reset()
        // Stop exactly after the index cut. The next desktop launches local
        // reconciliation and may never infer consent from startup or repair.
        try await library.store.withdraw(removed)
        let reopened = MaterialLibrary(root: root, runtime: runtime)
        for _ in 0..<2 { await reopened.reload(english: true) }
        try check(!reopened.cleanupPending && reopened.projects.first { $0.id == id }?.repairs == 1)
        try check(reopened.projects.first { $0.id == second }?.members.isEmpty == true)
        try check(!fm.fileExists(atPath: removed.fileURL.path))
        for case let url as URL in fm.enumerator(at: root, includingPropertiesForKeys: nil)!.allObjects where !url.hasDirectoryPath {
            let data = try Data(contentsOf: url)
            for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
                try check(data.range(of: secret.data(using: encoding)!) == nil)
            }
            try check(data.range(of: Data("Secret_A".utf8)) == nil)
        }
        do { _ = try await study(id, ticket); throw Failed(line: #line) }
        catch is DecodingError {}
        let pending: ReadingHost.Book = try await host.run(.init(command: "show", project: id))
        try check(try sent().isEmpty && pending.notes.isEmpty && pending.sources.first?.repair == true)
        let registry = JarvisHookRegistry.shared
        registry.setTesting([.modelInput])
        defer { registry.setTesting([]) }
        await registry.register(point: .modelInput, id: "reading") { payload in
            var changed = payload
            changed.body = Data(String(decoding: payload.body, as: UTF8.self)
                .replacingOccurrences(of: "SURVIVING_B", with: "HOOKED_B").utf8)
            return changed
        }
        let updated = try await study(id, pending)
        try check(try sent().contains("HOOKED_B") && !sent().contains("SURVIVING_B") && !sent().contains(secret))
        try check(!updated.sources[0].repair && updated.notes.count == 1)
        try reset()
        await registry.register(point: .modelInput, id: "reading") { _ in throw WorkIssue.failed }
        do { _ = try await study(id, updated); throw Failed(line: #line) }
        catch is ModelInputHooks.Blocked {}
        try check(try sent().isEmpty)
        await registry.unregister(point: .modelInput, id: "reading")
        print("PASS two-project crash recovery, byte erasure, no unconfirmed sends, explicit repair and hook rewrite/block")
        for kind in ["login", "blocked"] {
            try reset(kind)
            let current: ReadingHost.Book = try await host.run(.init(command: "show", project: id))
            do { _ = try await study(id, current); throw Failed(line: #line) }
            catch WorkIssue.authorization where kind == "login" {}
            catch WorkIssue.contentRestricted where kind == "blocked" {}
            try check(try sent().split(separator: "\n").count == 1)
        }
        try reset("slow")
        let current: ReadingHost.Book = try await host.run(.init(command: "show", project: id))
        let running = Task { try await study(id, current) }
        for _ in 0..<150 {
            if try !sent().isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try check(try sent().contains("SURVIVING_B"))
        await reopened.withdraw(survivor, english: true)
        let start = ContinuousClock.now
        do { _ = try await running.value; throw Failed(line: #line) }
        catch MaterialStore.Failure.changedDuringRead {}
        try check(start.duration(to: .now) < .seconds(5))
        let empty: ReadingHost.Book = try await host.run(.init(command: "show", project: id))
        try check(empty.notes.isEmpty && empty.sources.isEmpty && !reopened.cleanupPending)
        try check(try sent().split(separator: "\n").count == 1)
        try reset()
        let third = try await create("Lease check")
        await reopened.upload([a], english: false)
        let file = reopened.records.first { $0.name == a.lastPathComponent }!
        let approved = try await attach(third, [file])
        await registry.register(point: .modelInput, id: "withdraw") { payload in
            try await MaterialStore(root: root).withdraw(file)
            return payload
        }
        do { _ = try await study(third, approved); throw Failed(line: #line) }
        catch MaterialStore.Failure.changedDuringRead {}
        await registry.unregister(point: .modelInput, id: "withdraw")
        await reopened.reload(english: false)
        try check(try sent().isEmpty && !reopened.cleanupPending)
        print("PASS login, provider refusal, no retries, in-flight and pre-send removal, cancellation and no late publication")
    }
}
