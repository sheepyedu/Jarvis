import Foundation

/// Register only the UUID of an import job before any original bytes reach
/// its temporary directories. A crashed job can then be retired without
/// walking the user's temp folder or trusting a serialized filesystem path.
enum MaterialScratch {
    enum Kind: String { case index, harness }

    private static func registry(_ home: URL) -> URL {
        DreamHistory.file(home).deletingLastPathComponent().appendingPathComponent("material-jobs")
    }

    static func remember(_ id: UUID, kind: Kind, home: URL?) throws -> URL? {
        guard let home else { return nil }
        let dir = registry(home)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard dir.resolvingSymlinksInPath().path == dir.path else { throw DreamTransaction.Failure.conflict }
        let file = dir.appendingPathComponent(id.uuidString + "." + kind.rawValue)
        try Data(String(getpid()).utf8).write(to: file, options: .atomic)
        return file
    }

    static func remove(_ dir: URL, marker: URL?) {
        do {
            try FileManager.default.removeItem(at: dir)
            if let marker { try FileManager.default.removeItem(at: marker) }
        } catch {
            // Keep the marker for recovery on the next launch or revoke.
        }
    }

    static func recover(home: URL, revoking: Bool) throws {
        let fm = FileManager.default
        let base = registry(home)
        guard fm.fileExists(atPath: base.path) else { return }
        guard base.resolvingSymlinksInPath().path == base.path else { throw DreamTransaction.Failure.conflict }
        for marker in try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: marker.deletingPathExtension().lastPathComponent),
                  let kind = Kind(rawValue: marker.pathExtension) else { continue }
            guard let pid = Int32(try String(contentsOf: marker, encoding: .utf8)), pid > 0 else {
                throw DreamTransaction.Failure.damaged
            }
            if pid != getpid(), kill(pid, 0) == 0 {
                if revoking { throw DreamTransaction.Failure.busy }
                continue
            }
            let dir = kind == .index ? DreamDeltaIndex.directory(id) : DreamHarness.folder(id)
            if fm.fileExists(atPath: dir.path) {
                let attributes = try fm.attributesOfItem(atPath: dir.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory,
                      (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
                else { throw DreamTransaction.Failure.conflict }
                try fm.removeItem(at: dir)
            }
            try fm.removeItem(at: marker)
        }
    }
}
