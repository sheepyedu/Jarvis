import CryptoKit
import Darwin
import Foundation

struct MaterialRecord: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let kind: String
    let updatedAt: Date
    let size: Int64
    let fileURL: URL
    var dreamChangedAt: Date? = nil
    var version: String = ""
    var priorVersions: [String] = []
}

enum MaterialOutcome: Sendable { case added, updated, skipped }

struct MaterialResult: Sendable {
    let record: MaterialRecord
    let outcome: MaterialOutcome
}

/// Manual imports only. The index maps a source fingerprint to one immutable
/// copy. Its atomic replacement is the commit point for both adds and updates.
actor MaterialStore {
    private struct Entry: Codable {
        let id: UUID
        let folder: UUID
        let name, kind: String
        let updatedAt: Date
        let size: Int64
        let revision, digest: Data
        // Missing on pre-Dreaming entries. Restoring a copy is not a new version.
        let dreamChangedAt: Date?
        var priorVersions: [String]? = nil

        var version: String {
            // Restoring identical bytes preserves a grant. Re-exporting changed
            // content or reverting to an earlier revision always gets a new one.
            let instant = (dreamChangedAt ?? updatedAt).timeIntervalSinceReferenceDate.bitPattern
            return "\(instant)." + digest.base64EncodedString()
        }

        static func previewName(_ name: String) -> String {
            name.hasPrefix(".") ? "_" + name.dropFirst() : name
        }

        func record(in root: URL) -> MaterialRecord {
            let url = root.appendingPathComponent(folder.uuidString, isDirectory: true)
                .appendingPathComponent(Self.previewName(name), isDirectory: false)
            return MaterialRecord(id: id, name: name, kind: kind, updatedAt: updatedAt, size: size, fileURL: url,
                                  dreamChangedAt: dreamChangedAt, version: version, priorVersions: priorVersions ?? [])
        }
    }

    private typealias Index = [String: Entry]

    static func validIndex(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Index.self, from: data)) != nil
    }
    private struct ImportIntent: Codable {
        let folder: UUID
        let name: String
        let oldFolder: UUID?
        let oldName: String?
    }
    private let intentFile = ".import-v1.json"
    private let indexFile = "index-v1.json"
    private let root: URL
    private let readFlags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
    private let createFlags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
    enum Failure: Error {
        case invalidSource, storage, changedDuringRead

        func message(english: Bool) -> String {
            switch self {
            case .invalidSource:
                return english ? "Choose a readable regular file." : "请选择可以读取的普通文件。"
            case .storage:
                return english ? "Check storage space and access to the library." : "请检查剩余磁盘空间和资料目录权限。"
            case .changedDuringRead:
                return english ? "The file changed during import. Try again." : "文件在导入过程中发生变化，请重试。"
            }
        }
    }

    init(root: URL) { self.root = root }

    func list() throws -> [MaterialRecord] {
        try withIndex { dir, index in
            index.values.filter { available($0, in: dir) }
                .map { $0.record(in: root) }.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    struct DreamFile: Sendable {
        let record: MaterialRecord
        let changedAt: Date
        fileprivate let digest: Data
    }

    func dreamFiles() throws -> [DreamFile] {
        try withIndex { _, index in
            index.values.compactMap { entry in
                guard let date = entry.dreamChangedAt else { return nil }
                return DreamFile(record: entry.record(in: root), changedAt: date, digest: entry.digest)
            }
        }
    }

    /// Snapshot only the selected versions under one index lock. Inspection
    /// runs outside both the lock and the store actor, one verified copy at a time.
    /// This does not grant access for a subsequent model pass.
    nonisolated func preflight(_ records: [MaterialRecord],
                               skip: (MaterialRecord, Data) throws -> Bool) throws -> [MaterialRecord] {
        let files = try withIndex { _, index in
            let byID = Dictionary(uniqueKeysWithValues: index.values.map { ($0.id, $0) })
            return try records.map { record in
                guard let entry = byID[record.id], let date = entry.dreamChangedAt,
                      entry.record(in: root) == record else { throw Failure.changedDuringRead }
                return DreamFile(record: record, changedAt: date, digest: entry.digest)
            }
        }
        return try files.compactMap { file in
            try Task.checkCancellation()
            return try skip(file.record, readDreamCopy(file)) ? file.record : nil
        }
    }

    // Read the indexed immutable copy through a single descriptor. Do not hold
    // the index lock while reading, parsing or waiting for a Dreaming pass.
    func dreamData(_ file: DreamFile) throws -> Data {
        let record = file.record
        try withIndex { _, index in
            guard index.values.contains(where: { $0.id == record.id && $0.digest == file.digest && $0.record(in: root) == record })
            else { throw Failure.changedDuringRead }
        }
        return try readDreamCopy(file)
    }

    nonisolated private func readDreamCopy(_ file: DreamFile) throws -> Data {
        let record = file.record
        guard record.size > 0, record.size <= 128 * 1024 * 1024 else { throw Failure.invalidSource }
        let fd = open(physicalPath(record.fileURL), readFlags | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Failure.storage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size == record.size, let data = try handle.read(upToCount: Int(record.size)),
              data.count == record.size, fingerprint(data) == file.digest else { throw Failure.changedDuringRead }
        return data
    }

    func upload(_ url: URL) throws -> MaterialResult {
        guard url.isFileURL, url.host?.isEmpty != false, !url.path.utf8.contains(0),
              validName(url.lastPathComponent) else { throw Failure.invalidSource }
        let path = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        let key = fingerprint(Data(path.utf8)).base64EncodedString()
        return try save(key: key, name: url.lastPathComponent, kind: "local", revision: nil) { output in
            let fd = open(physicalPath(url), readFlags | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw Failure.invalidSource }
            let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? source.close() }
            return try stream(source, to: output)
        }
    }

    func importFeishu(data: Data, title: String, format: String, account: String,
                      kind: String, sourceID: String, revision: String) throws -> MaterialResult {
        let ext = format.lowercased()
        guard ["document", "meeting"].contains(kind), ["docx", "pdf", "md"].contains(ext),
              !data.isEmpty, !account.isEmpty, !sourceID.isEmpty, !revision.isEmpty else { throw Failure.invalidSource }
        let identity = try JSONEncoder().encode([account, kind, sourceID])
        let key = fingerprint(identity).base64EncodedString()
        let separators = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        var stem = title.components(separatedBy: separators).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if stem.lowercased().hasSuffix("." + ext) { stem.removeLast(ext.count + 1) }
        let name = (stem.isEmpty ? kind : String(stem.unicodeScalars.prefix(60))) + "." + ext
        return try save(key: key, name: name, kind: kind, revision: fingerprint(Data(revision.utf8))) { output in
            try output.write(contentsOf: data)
            return (Int64(data.count), fingerprint(data))
        }
    }

    private func save(key: String, name: String, kind: String, revision: Data?,
                      write: (FileHandle) throws -> (Int64, Data)) throws -> MaterialResult {
        try withIndex { dir, current in
            let old = current[key]
            // A fresh DOCX/PDF export can differ byte-for-byte at the same source revision.
            if let old, let revision, old.revision == revision, available(old, in: dir, verify: true) {
                return MaterialResult(record: old.record(in: root), outcome: .skipped)
            }
            let folder = UUID()
            let intent = ImportIntent(folder: folder, name: name, oldFolder: old?.folder, oldName: old?.name)
            try replace(JSONEncoder().encode(intent), at: intentFile, in: dir)
            var committed = false
            defer { if !committed { try? finishImport(intent, committed: false, in: dir) } }
            guard mkdirat(dir, folder.uuidString, 0o700) == 0 else { throw Failure.storage }
            let copy = openat(dir, folder.uuidString, readFlags | O_DIRECTORY | O_NOFOLLOW)
            guard copy >= 0 else { throw Failure.storage }
            defer { close(copy) }
            let fd = openat(copy, Entry.previewName(name), createFlags, 0o600)
            guard fd >= 0 else { throw Failure.storage }
            let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let (size, digest) = try write(output)
            if let old, revision == nil, old.digest == digest, available(old, in: dir, verify: true) {
                return MaterialResult(record: old.record(in: root), outcome: .skipped)
            }
            try output.synchronize()
            try output.close()
            let now = Date()
            let changedAt = old?.revision == (revision ?? digest) ? old?.dreamChangedAt : now
            var entry = Entry(id: old?.id ?? UUID(), folder: folder, name: name, kind: kind,
                              updatedAt: now, size: size, revision: revision ?? digest, digest: digest,
                              dreamChangedAt: changedAt)
            if let old {
                var previous = old.priorVersions ?? []
                if old.version != entry.version { previous.append(old.version) }
                entry.priorVersions = previous.isEmpty ? nil : previous
            }
            var next = current
            next[key] = entry
            try Task.checkCancellation()
            try replace(JSONEncoder().encode(next), at: indexFile, in: dir)
            committed = true
            try finishImport(intent, committed: true, in: dir)
            return MaterialResult(record: entry.record(in: root), outcome: old == nil ? .added : .updated)
        }
    }

    nonisolated private func fingerprint(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    private func stream(_ input: FileHandle, to output: FileHandle?) throws -> (Int64, Data) {
        var before = stat(), after = stat()
        guard fstat(input.fileDescriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw Failure.invalidSource
        }
        var hash = SHA256()
        var size: Int64 = 0
        while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            try output?.write(contentsOf: data)
            hash.update(data: data)
            size += Int64(data.count)
        }
        guard fstat(input.fileDescriptor, &after) == 0, before.st_size == size, after.st_size == size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw Failure.changedDuringRead }
        return (size, Data(hash.finalize()))
    }

    private func available(_ entry: Entry, in dir: Int32, verify: Bool = false) -> Bool {
        let fd = openat(dir, entry.folder.uuidString + "/" + Entry.previewName(entry.name), readFlags | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size == entry.size else { return false }
        return !verify || (try? stream(file, to: nil).1) == entry.digest
    }

    // The index rename is the import commit point. A crash on either side
    // leaves exactly one marked directory to discard. Never guess from names
    // or delete an unmarked copy when an index is missing.
    nonisolated private func finishImport(_ intent: ImportIntent, committed: Bool, in dir: Int32) throws {
        let folder = committed ? intent.oldFolder : intent.folder
        let name = committed ? intent.oldName : intent.name
        if let folder, let name {
            guard validName(name) else { throw Failure.storage }
            let copy = openat(dir, folder.uuidString, readFlags | O_DIRECTORY | O_NOFOLLOW)
            if copy >= 0 {
                defer { close(copy) }
                guard unlinkat(copy, Entry.previewName(name), 0) == 0 || errno == ENOENT,
                      unlinkat(dir, folder.uuidString, AT_REMOVEDIR) == 0 else { throw Failure.storage }
            } else if errno != ENOENT { throw Failure.storage }
        }
        guard unlinkat(dir, intentFile, 0) == 0 else { throw Failure.storage }
    }

    nonisolated private func resumeImport(_ index: Index, in dir: Int32) throws {
        let fd = openat(dir, intentFile, readFlags | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT { return }
        guard fd >= 0 else { throw Failure.storage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size <= 4096, let data = try file.readToEnd() else { throw Failure.storage }
        let intent = try JSONDecoder().decode(ImportIntent.self, from: data)
        let live = Set(index.values.map(\.folder))
        let committed = live.contains(intent.folder)
        if let old = intent.oldFolder, live.contains(old) == committed { throw Failure.storage }
        try finishImport(intent, committed: committed, in: dir)
    }

    nonisolated private func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    // macOS aliases these system directories to /private. Keep O_NOFOLLOW_ANY
    // for every user-controlled component, including the parent of a source.
    nonisolated private func physicalPath(_ url: URL) -> String {
        let path = url.path
        if path == "/var" || path == "/tmp" || path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            return "/private" + path
        }
        return path
    }

    nonisolated private func openDirectory(_ url: URL) throws -> Int32 {
        let flags = readFlags | O_DIRECTORY | O_NOFOLLOW_ANY
        let dir = open(physicalPath(url), flags)
        if dir >= 0 { return dir }
        guard errno == ENOENT, validName(url.lastPathComponent) else { throw Failure.storage }
        let parent = try openDirectory(url.deletingLastPathComponent())
        defer { close(parent) }
        guard mkdirat(parent, url.lastPathComponent, 0o700) == 0 || errno == EEXIST else { throw Failure.storage }
        let created = openat(parent, url.lastPathComponent, flags)
        guard created >= 0 else { throw Failure.storage }
        return created
    }

    // Keep the material directory locked from snapshot through publication.
    // DreamTransaction exchanges this exact index together with the desk.
    nonisolated func retiring<T>(_ record: MaterialRecord, body: (UUID, Data) throws -> T) throws -> T {
        try withIndex { _, index in
            guard let pair = index.first(where: { $0.value.id == record.id }),
                  pair.value.record(in: root) == record else { throw Failure.changedDuringRead }
            var next = index
            next.removeValue(forKey: pair.key)
            return try body(pair.value.folder, JSONEncoder().encode(next))
        }
    }

    /// Check content as well as index identity immediately before installing
    /// a model draft. A modified or missing copy cannot vouch for a citation.
    func verify(_ records: [MaterialRecord]) throws -> Bool {
        try withIndex { dir, index in
            let selected = Set(records)
            let entries = index.values.filter { selected.contains($0.record(in: root)) }
            return entries.count == selected.count && entries.allSatisfy { available($0, in: dir, verify: true) }
        }
    }

    nonisolated func current(_ records: [MaterialRecord]) -> Bool {
        (try? withIndex { _, index in
            let live = Set(index.values.map { $0.record(in: root) })
            return records.allSatisfy(live.contains)
        }) == true
    }

    nonisolated private func withIndex<T>(_ body: (Int32, Index) throws -> T) throws -> T {
        guard root.isFileURL, root.host?.isEmpty != false, !root.path.utf8.contains(0) else { throw Failure.storage }
        let dir = try openDirectory(root)
        defer { close(dir) }
        // Separate windows/processes may construct distinct actors for the same root.
        guard flock(dir, LOCK_EX) == 0 else { throw Failure.storage }
        try Task.checkCancellation()
        // An interrupted multi-file commit must be rolled forward before
        // this actor can return either the old or new index.
        var journal = stat()
        guard fstatat(dir, "../dreaming/transaction-v1.json", &journal, AT_SYMLINK_NOFOLLOW) != 0,
              errno == ENOENT else { throw Failure.storage }
        guard unlinkat(dir, ".material-staging", 0) == 0 || errno == ENOENT else { throw Failure.storage }
        let fd = openat(dir, indexFile, readFlags | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT {
            // Never turn a lost index into an empty library and overwrite
            // the only remaining clues to previously imported versions.
            try resumeImport([:], in: dir)
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            guard !names.contains(where: { UUID(uuidString: $0) != nil }) else { throw Failure.storage }
            return try body(dir, [:])
        }
        var info = stat()
        guard fd >= 0 else { throw Failure.storage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              let data = try file.readToEnd() else { throw Failure.storage }
        let index = try JSONDecoder().decode(Index.self, from: data)
        guard index.values.allSatisfy({ validName($0.name) }),
              Set(index.values.map(\.id)).count == index.count,
              Set(index.values.map(\.folder)).count == index.count else { throw Failure.storage }
        try resumeImport(index, in: dir)
        return try body(dir, index)
    }

    private func replace(_ data: Data, at target: String, in dir: Int32) throws {
        let tmp = ".material-staging"
        guard unlinkat(dir, tmp, 0) == 0 || errno == ENOENT else { throw Failure.storage }
        let fd = openat(dir, tmp, createFlags, 0o600)
        guard fd >= 0 else { throw Failure.storage }
        defer { unlinkat(dir, tmp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard renameat(dir, tmp, dir, target) == 0 else { throw Failure.storage }
    }
}
