import Foundation

@main enum MaterialStoreChecks {
    static func check(_ condition: Bool, line: UInt = #line) {
        precondition(condition, "Failed at line \(line)")
    }

    static func mustFail(_ action: () async throws -> Void) async {
        do { try await action(); preconditionFailure("Unexpected success") }
        catch {}
    }

    static func main() async throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("Materials")
        let store = MaterialStore(root: root)
        let other = MaterialStore(root: root)
        check(try await store.list().isEmpty)

        let a = tmp.appendingPathComponent("private-source-a/report.txt")
        let b = tmp.appendingPathComponent("private-source-b/report.txt")
        var bytes = Data(repeating: 1, count: 1024 * 1024 + 4)
        for url in [a, b] {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: false)
            try bytes.write(to: url)
        }
        let first = try await store.upload(a)
        check(first.outcome == .added && first.record.name == "report.txt")
        check(first.record.size == Int64(bytes.count) && first.record.kind == "local")
        let alias = a.deletingLastPathComponent().appendingPathComponent("./report.txt")
        let same = try await other.upload(alias)
        check(same.outcome == .skipped && same.record == first.record)
        let index = root.appendingPathComponent("index-v1.json")
        var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: [String: Any]]
        legacy[legacy.keys.first!]!.removeValue(forKey: "dreamChangedAt")
        try JSONSerialization.data(withJSONObject: legacy).write(to: index)
        check(try await other.dreamFiles().isEmpty)
        check(try await store.upload(a).outcome == .skipped)
        try fm.removeItem(at: first.record.fileURL)
        let legacyRepair = try await store.upload(a)
        check(try await store.dreamFiles().isEmpty)
        print("PASS no Dreaming backfill on upgrade, identical upload or copy repair")
        let separate = try await store.upload(b)
        check(separate.outcome == .added && separate.record.id != first.record.id)
        try fm.removeItem(at: b)
        check(try Data(contentsOf: separate.record.fileURL) == bytes)

        bytes[bytes.count - 1] = 2
        try bytes.write(to: a)
        check(try Data(contentsOf: legacyRepair.record.fileURL) != bytes)
        let changed = try await other.upload(a)
        check(changed.outcome == .updated && changed.record.id == first.record.id)
        check(changed.record.fileURL != first.record.fileURL && !fm.fileExists(atPath: first.record.fileURL.path))
        check(try Data(contentsOf: changed.record.fileURL) == bytes)
        try fm.removeItem(at: changed.record.fileURL)
        let repaired = try await store.upload(a)
        check(repaired.outcome == .updated && repaired.record.id == first.record.id)
        try Data(repeating: 0, count: bytes.count).write(to: repaired.record.fileURL)
        let restored = try await store.upload(a)
        check(restored.outcome == .updated && restored.record.id == first.record.id)
        check(try Data(contentsOf: restored.record.fileURL) == bytes)

        let file = try await other.dreamFiles().first { $0.record.id == first.record.id }!
        check(file.changedAt == changed.record.updatedAt && file.record == restored.record)
        check(try await other.dreamData(file) == bytes)
        // Simulate a concurrent index replacement during inspection. The next
        // copy comes from the same snapshot, but that snapshot cannot grant consent.
        do {
            let selected = [file.record, separate.record]
            let saved = try Data(contentsOf: index)
            defer { try? saved.write(to: index, options: .atomic) }
            var inspected = [UUID]()
            let skipped = try store.preflight(selected) { record, data in
                let dir = open(root.path, O_RDONLY | O_DIRECTORY)
                check(dir >= 0 && flock(dir, LOCK_EX | LOCK_NB) == 0)
                defer { close(dir) }
                if inspected.isEmpty { try Data("{}".utf8).write(to: index, options: .atomic) }
                inspected.append(record.id)
                check(data.count == record.size)
                return record.id == separate.record.id
            }
            check(inspected == selected.map(\.id) && skipped == [separate.record])
            check(!store.current(selected))
            await mustFail { _ = try await other.dreamData(file) }
        }
        await mustFail { _ = try store.preflight([file.record, changed.record]) { _, _ in preconditionFailure() } }
        try Data(repeating: 0, count: bytes.count).write(to: file.record.fileURL)
        await mustFail { _ = try store.preflight([file.record]) { _, _ in preconditionFailure() } }
        try bytes.write(to: file.record.fileURL)
        check(try await other.dreamData(file) == bytes)
        print("PASS J05 one unlocked batch snapshot, stale versions, digest checks and fresh post-consent validation")
        let hidden = tmp.appendingPathComponent(".env.txt")
        try Data().write(to: hidden)
        let empty = try await store.upload(hidden)
        check(empty.record.size == 0 && empty.record.name == ".env.txt")
        check(!empty.record.fileURL.lastPathComponent.hasPrefix(".") && empty.record.fileURL.pathExtension == "txt")
        print("PASS manual offline copies, path identity, streamed content updates, repairs and hidden files")

        try fm.removeItem(at: a)
        try fm.createSymbolicLink(at: a, withDestinationURL: hidden)
        await mustFail { _ = try await store.upload(a) }
        await mustFail { _ = try await store.upload(tmp) }
        check(try await other.list().contains(restored.record))
        check(try Data(contentsOf: restored.record.fileURL) == bytes)
        let link = tmp.appendingPathComponent("folder-link")
        try fm.createSymbolicLink(at: link, withDestinationURL: tmp)
        await mustFail { _ = try await store.upload(link.appendingPathComponent(".env.txt")) }
        let unsafeRoot = MaterialStore(root: link.appendingPathComponent("unsafe"))
        await mustFail { _ = try await unsafeRoot.upload(hidden) }
        check(!fm.fileExists(atPath: tmp.appendingPathComponent("unsafe").path))
        try fm.removeItem(at: empty.record.fileURL)
        try fm.createSymbolicLink(at: empty.record.fileURL, withDestinationURL: hidden)
        check(try await !store.list().contains(empty.record))
        let safe = try await store.upload(hidden)
        check(safe.outcome == .updated && fm.fileExists(atPath: hidden.path))
        print("PASS rejected links, failed imports preserve previous copies")

        func feishu(_ payload: String, revision: String = "r1", account: String = "secret-account",
                    kind: String = "document", format: String = "docx") async throws -> MaterialResult {
            try await store.importFeishu(data: Data(payload.utf8), title: "../../report.docx", format: format,
                                         account: account, kind: kind, sourceID: "secret-id", revision: revision)
        }
        let doc = try await feishu("first")
        check(doc.outcome == .added && doc.record.name.hasSuffix(".docx"))
        check(!doc.record.name.contains("/") && !doc.record.name.hasPrefix("."))
        check(doc.record.fileURL.deletingLastPathComponent().deletingLastPathComponent().path == root.path)
        let duplicate = try await feishu("different export")
        check(duplicate.outcome == .skipped && duplicate.record == doc.record)
        check(try Data(contentsOf: doc.record.fileURL) == Data("first".utf8))
        let next = try await feishu("next", revision: "r2", format: "pdf")
        check(next.outcome == .updated && next.record.id == doc.record.id && next.record.name.hasSuffix(".pdf"))
        await mustFail { _ = try await feishu("", revision: "r3") }
        check(try await other.list().contains(next.record))
        try fm.removeItem(at: next.record.fileURL)
        check(try await feishu("repair", revision: "r2").outcome == .updated)
        check(try await store.dreamFiles().first { $0.record.id == next.record.id }?.changedAt == next.record.updatedAt)
        check(try await feishu("another", account: "another").outcome == .added)
        check(try await feishu("notes", kind: "meeting", format: "md").outcome == .added)
        let metadata = try String(contentsOf: index, encoding: .utf8)
        for secret in ["private-source", "secret-account", "secret-id", tmp.lastPathComponent] {
            check(!metadata.contains(secret))
        }
        print("PASS Feishu account and kind isolation, revision skipping, format changes and metadata privacy")

        try bytes.write(to: b)
        async let one = store.upload(b)
        async let two = other.upload(b)
        let pair = try await [one, two]
        check(pair.filter { $0.outcome == .updated }.count == 1 && pair[0].record == pair[1].record)
        check(pair[0].record.id == separate.record.id)
        let fresh = tmp.appendingPathComponent("new.pdf")
        try bytes.write(to: fresh)
        async let three = store.upload(fresh)
        async let four = other.upload(fresh)
        let race = try await [three, four]
        check(race.filter { $0.outcome == .added }.count == 1 && race[0].record == race[1].record)
        let records = try await MaterialStore(root: root).list()
        check(records.count == 7 && records.first == race[0].record)
        check(try fm.contentsOfDirectory(atPath: root.path).count == records.count + 1)
        // Make renameat fail after the new payload and temporary index have been written.
        try Data("changed".utf8).write(to: fresh)
        if chflags(index.path, UInt32(UF_IMMUTABLE)) == 0 {
            await mustFail { _ = try await store.upload(fresh) }
            check(chflags(index.path, 0) == 0)
            check(try await other.list() == records)
            check(try Data(contentsOf: race[0].record.fileURL) == bytes)
            check(try fm.contentsOfDirectory(atPath: root.path).count == records.count + 1)
            print("PASS failed atomic index replacement preserves records and cleans staging")
        } else {
            print("SKIP filesystem does not support setting the immutable flag")
        }
        let marker = root.appendingPathComponent(".import-v1.json")
        for committed in [false, true] {
            let losing = UUID()
            let live = race[0].record.fileURL.deletingLastPathComponent().lastPathComponent
            let temp = root.appendingPathComponent(losing.uuidString)
            try fm.createDirectory(at: temp, withIntermediateDirectories: false)
            try bytes.write(to: temp.appendingPathComponent("new.pdf"))
            let intent = ["folder": committed ? live : losing.uuidString, "oldFolder": committed ? losing.uuidString : live,
                          "name": "new.pdf", "oldName": "new.pdf"]
            try JSONEncoder().encode(intent).write(to: marker)
            check(try await other.list() == records)
            check(!fm.fileExists(atPath: marker.path) && !fm.fileExists(atPath: temp.path))
            check(try Data(contentsOf: race[0].record.fileURL) == bytes)
        }
        print("PASS interrupted import replay on both sides of the index rename")
        let intact = try Data(contentsOf: index)
        try fm.removeItem(at: index)
        await mustFail { _ = try await store.upload(fresh) }
        check(!fm.fileExists(atPath: index.path))
        try intact.write(to: index)
        check(try await store.verify([race[0].record]))
        try Data("malformed".utf8).write(to: index)
        await mustFail { _ = try await store.upload(fresh) }
        check(try String(contentsOf: index, encoding: .utf8) == "malformed")
        check(try Data(contentsOf: race[0].record.fileURL) == bytes)
        print("PASS concurrent imports, reload, no staging leftovers and fail-closed index reads")
    }
}
