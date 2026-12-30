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

        static func previewName(_ name: String) -> String {
            name.hasPrefix(".") ? "_" + name.dropFirst() : name
        }

        func record(in root: URL) -> MaterialRecord {
            let url = root.appendingPathComponent(folder.uuidString, isDirectory: true)
                .appendingPathComponent(Self.previewName(name), isDirectory: false)
            return MaterialRecord(id: id, name: name, kind: kind, updatedAt: updatedAt, size: size, fileURL: url, dreamChangedAt: dreamChangedAt)
        }
    }

    private typealias Index = [String: Entry]
    private let indexFile = "index-v1.json"
    nonisolated let root: URL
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

    // Removing the revision from the authoritative index is the durable
    // revocation. An interrupted cleanup is replayed before the next list.
    func withdraw(_ record: MaterialRecord) throws {
        try withIndex { dir, current in
            guard let pair = current.first(where: { $0.value.id == record.id }) else { return }
            guard pair.value.record(in: root).fileURL == record.fileURL else { throw Failure.changedDuringRead }
            var next = current
            next[pair.key] = nil
            try replaceIndex(next, in: dir)
            try reap(next, in: dir)
        }
    }

    // The model input pipe holds a shared lease only while writing its bytes.
    // A withdrawal during a hook, startup or a previous wave wins before the
    // next write. A model response never blocks the directory lock.
    nonisolated static func lease(_ root: URL, fingerprint: String) throws -> FileHandle {
        let dir = open(Self.physicalPath(root), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { throw Failure.storage }
        let handle = FileHandle(fileDescriptor: dir, closeOnDealloc: true)
        do {
            guard flock(dir, LOCK_SH) == 0 else { throw Failure.storage }
            let fd = openat(dir, "index-v1.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw Failure.storage }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            guard let data = try file.readToEnd(),
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == fingerprint
            else { throw Failure.changedDuringRead }
            return handle
        } catch {
            try? handle.close()
            throw error
        }
    }

    private func reap(_ index: Index, in dir: Int32) throws {
        let occupied = Set(index.values.map { $0.folder.uuidString })
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) {
            if name.hasPrefix("."), UUID(uuidString: String(name.dropFirst())) != nil {
                guard unlinkat(dir, name, 0) == 0 else { throw Failure.storage }
            } else if UUID(uuidString: name) != nil && !occupied.contains(name) {
                let child = openat(dir, name, readFlags | O_DIRECTORY | O_NOFOLLOW)
                guard child >= 0 else { throw Failure.storage }
                defer { close(child) }
                let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(name).path)
                guard files.count <= 1 else { throw Failure.storage }
                for file in files {
                    guard validName(file), unlinkat(child, file, 0) == 0 else { throw Failure.storage }
                }
                guard unlinkat(dir, name, AT_REMOVEDIR) == 0 else { throw Failure.storage }
            }
        }
    }

    func upload(_ url: URL) throws -> MaterialResult {
        guard url.isFileURL, url.host?.isEmpty != false, !url.path.utf8.contains(0),
              validName(url.lastPathComponent) else { throw Failure.invalidSource }
        let path = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        let key = fingerprint(Data(path.utf8)).base64EncodedString()
        return try save(key: key, name: url.lastPathComponent, kind: "local", revision: nil) { output in
            let fd = open(Self.physicalPath(url), readFlags | O_NOFOLLOW_ANY)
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
            guard mkdirat(dir, folder.uuidString, 0o700) == 0 else { throw Failure.storage }
            var committed = false
            defer { if !committed { discard(folder, name: name, in: dir) } }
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
            let entry = Entry(id: old?.id ?? UUID(), folder: folder, name: name, kind: kind,
                              updatedAt: now, size: size, revision: revision ?? digest, digest: digest,
                              dreamChangedAt: changedAt)
            var next = current
            next[key] = entry
            try Task.checkCancellation()
            try replaceIndex(next, in: dir)
            committed = true
            if let old { discard(old.folder, name: old.name, in: dir) }
            return MaterialResult(record: entry.record(in: root), outcome: old == nil ? .added : .updated)
        }
    }

    private func fingerprint(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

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

    private func discard(_ folder: UUID, name: String, in dir: Int32) {
        let copy = openat(dir, folder.uuidString, readFlags | O_DIRECTORY | O_NOFOLLOW)
        guard copy >= 0 else { return }
        defer { close(copy) }
        unlinkat(copy, Entry.previewName(name), 0)
        unlinkat(dir, folder.uuidString, AT_REMOVEDIR)
    }

    private func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    // macOS aliases these system directories to /private. Keep O_NOFOLLOW_ANY
    // for every user-controlled component, including the parent of a source.
    private static func physicalPath(_ url: URL) -> String {
        let path = url.path
        if path == "/var" || path == "/tmp" || path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            return "/private" + path
        }
        return path
    }

    private func openDirectory(_ url: URL) throws -> Int32 {
        let flags = readFlags | O_DIRECTORY | O_NOFOLLOW_ANY
        let dir = open(Self.physicalPath(url), flags)
        if dir >= 0 { return dir }
        guard errno == ENOENT, validName(url.lastPathComponent) else { throw Failure.storage }
        let parent = try openDirectory(url.deletingLastPathComponent())
        defer { close(parent) }
        guard mkdirat(parent, url.lastPathComponent, 0o700) == 0 || errno == EEXIST else { throw Failure.storage }
        let created = openat(parent, url.lastPathComponent, flags)
        guard created >= 0 else { throw Failure.storage }
        return created
    }

    private func withIndex<T>(_ body: (Int32, Index) throws -> T) throws -> T {
        guard root.isFileURL, root.host?.isEmpty != false, !root.path.utf8.contains(0) else { throw Failure.storage }
        let dir = try openDirectory(root)
        defer { close(dir) }
        // Separate windows/processes may construct distinct actors for the same root.
        guard flock(dir, LOCK_EX) == 0 else { throw Failure.storage }
        try Task.checkCancellation()
        let fd = openat(dir, indexFile, readFlags | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT {
            // Never treat a lost index as an instruction to delete a library.
            let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            guard !names.contains(where: { UUID(uuidString: $0) != nil || $0 == ".reading" })
            else { throw Failure.storage }
            try replaceIndex([:], in: dir)
            return try body(dir, [:])
        }
        var info = stat()
        guard fd >= 0 else { throw Failure.storage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              let data = try file.readToEnd() else { throw Failure.storage }
        let index = try JSONDecoder().decode(Index.self, from: data)
        guard index.values.allSatisfy({ validName($0.name) }) else { throw Failure.storage }
        try reap(index, in: dir)
        return try body(dir, index)
    }

    private func replaceIndex(_ index: Index, in dir: Int32) throws {
        let tmp = "." + UUID().uuidString
        let fd = openat(dir, tmp, createFlags, 0o600)
        guard fd >= 0 else { throw Failure.storage }
        defer { unlinkat(dir, tmp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: JSONEncoder().encode(index))
        try file.synchronize()
        try file.close()
        guard renameat(dir, tmp, dir, indexFile) == 0 else { throw Failure.storage }
    }
}
