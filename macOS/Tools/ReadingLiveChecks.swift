import AppKit

/// Opt-in only. No arguments for documents, prompts, source libraries or test caches.
@main @MainActor enum ReadingLiveChecks {
    struct Failure: Error { let line: UInt }
    static func check(_ condition: Bool, _ line: UInt = #line) throws {
        if !condition { throw Failure(line: line) }
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        try check(CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--live-synthetic")
        let runtime = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = MaterialLibrary(root: root.appendingPathComponent("Materials"), runtime: runtime)
        let files = [
            "航标试点-初稿.txt": "合成案例 · 航标试点 HB-762。6 月 4 日的初稿建议向每个站点收取 580 元。尚未批准。",
            "航标试点-决议.txt": "合成案例 · 航标试点 HB-762。6 月 9 日终版取代初稿，不再收费，改为向每个站点退款 370 元。仅限东岸 12 个站点，西岸不参加。"
        ]
        let urls = try files.keys.sorted().map { name in
            let url = root.appendingPathComponent(name)
            try Data(files[name]!.utf8).write(to: url, options: .withoutOverwriting)
            return url
        }
        await library.upload(urls, english: false)
        try check(library.failures.isEmpty && library.records.count == files.count)
        let host = library.reader
        let project: ReadingHost.Created = try await host.run(.init(command: "create", name: "航标合成测试"))
        let start: ReadingHost.Book = try await host.run(.init(command: "show", project: project.id))
        let revisions = Dictionary(uniqueKeysWithValues: library.records.map {
            ($0.id.uuidString, $0.fileURL.deletingLastPathComponent().lastPathComponent)
        })
        let added: ReadingHost.Book = try await host.run(.init(command: "add", project: project.id,
                                                             epoch: start.epoch, selection: revisions))
        try check(added.calls == 0 && added.notes.isEmpty && added.sources.count == 2)
        for row in added.sources {
            try check(files[row.title]?.unicodeScalars.count == row.size && row.covered == 0)
        }
        print("Sending only two synthetic texts via \(JarvisModel.options[1]).")
        var turns = [ReadingHost.Progress]()
        let study: ReadingHost.Book = try await host.run(.init(command: "study", project: project.id,
            epoch: added.epoch, confirmed: added.sources)) { turn in
                turns.append(turn)
                print("\(turn.calls) \(turn.role) cumulative input \(turn.charged)")
            }
        let book: ReadingHost.Book = try await host.run(.init(command: "show", project: project.id))
        try check(book.runs == 1 && !book.notes.isEmpty && book.epoch == study.epoch)
        try check((1...48).contains(book.calls) && turns.map(\.calls) == Array(1...book.calls))
        try check(turns.last?.charged == book.charged && (1...355_000).contains(book.charged))
        try check(turns.contains { $0.role == "write" })
        var cited = Set<String>(), spans = 0
        for note in book.notes {
            print("\(note.title) · \(note.text)")
            try check(!note.spans.isEmpty)
            for span in note.spans {
                let result: ReadingHost.Excerpts = try await host.run(.init(command: "inspect",
                    project: project.id, epoch: book.epoch, span: span))
                try check(result.items.count == 1)
                let hit = result.items[0]
                try check([hit.source, hit.start, hit.end] == span)
                guard let text = files[hit.title] else { throw Failure(line: #line) }
                let original = Array(text.unicodeScalars)
                try check(hit.start >= 0 && hit.end <= original.count && hit.start < hit.end)
                try check(Array(hit.text.unicodeScalars) == Array(original[hit.start..<hit.end]))
                print("  \(hit.title) · \(hit.location) · \(hit.start)–\(hit.end)")
                cited.insert(hit.title)
                spans += 1
            }
        }
        let notes = book.notes.map { $0.title + $0.text }.joined()
        try check(notes.contains("370") && notes.contains("退") && notes.contains("东岸") && notes.contains("12"))
        try check(cited == Set(files.keys) && book.sources.allSatisfy { $0.size == $0.covered })
        let results: ReadingHost.Excerpts = try await host.run(.init(command: "inspect", project: project.id,
                                                                      epoch: book.epoch, term: "退款"))
        try check(results.items.contains { $0.text.contains("退款 370 元") })
        print("PASS \(book.notes.count) notes, \(spans) exact citations, \(cited.count) files and offline lookup")
    }
}
