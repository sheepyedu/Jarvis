import Foundation

/// A publication is visible to the connector when its audio appears. Keep both
/// source files until that point. Never overwrite a different clip or sidecar.
enum WatchClipTransfer {
    static func publish(_ source: URL, into directory: URL, preferredStem: String,
                        fileManager fm: FileManager = .default) throws -> URL {
        guard AACClipWriter.isValidM4AContainer(at: source) else { throw CocoaError(.fileReadCorruptFile) }
        let original = WatchSyncContract.sidecarURL(forAudioURL: source)
        let metadata: WatchAudioManifest?
        if fm.fileExists(atPath: original.path) {
            metadata = try WatchSyncJSON.decoder().decode(WatchAudioManifest.self, from: Data(contentsOf: original))
        } else {
            // Valid audio recovered after a crash before manifest creation.
            metadata = nil
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for i in 0...999 {
            let stem = i == 0 ? preferredStem : preferredStem + String(format: "_%03d", i)
            let audio = directory.appendingPathComponent(stem + ".m4a")
            guard audio != source else { return source }
            let sidecar = WatchSyncContract.sidecarURL(forAudioURL: audio)
            var failure: Error?
            var collision = false
            var coordination: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(
                writingItemAt: audio, options: [], writingItemAt: sidecar, options: [], error: &coordination
            ) { audioURL, manifestURL in
                do {
                    if fm.fileExists(atPath: audioURL.path) {
                        collision = true
                        return
                    }
                    let hasSidecar = fm.fileExists(atPath: manifestURL.path)
                    if hasSidecar {
                        // Following an interrupted commit only reuse our own prepared sidecar.
                        guard let metadata, let old = try? WatchSyncJSON.decoder()
                            .decode(WatchAudioManifest.self, from: Data(contentsOf: manifestURL)),
                            old.sessionId == metadata.sessionId, old.clipIndex == metadata.clipIndex,
                            old.startedAtMs == metadata.startedAtMs else {
                            collision = true
                            return
                        }
                    }
                    if let old = metadata {
                        let updated = WatchAudioManifest(
                            version: old.version, source: old.source, sessionId: old.sessionId,
                            clipIndex: old.clipIndex, audioFile: audioURL.lastPathComponent,
                            startedAtMs: old.startedAtMs, endedAtMs: old.endedAtMs,
                            timeZoneIdentifier: old.timeZoneIdentifier, audioDurationSec: old.audioDurationSec,
                            segments: old.segments, filter: old.filter
                        )
                        try WatchSyncJSON.encoder().encode(updated).write(to: manifestURL, options: .atomic)
                    }
                    do {
                        try fm.moveItem(at: source, to: audioURL)
                    } catch {
                        if !hasSidecar && metadata != nil { try? fm.removeItem(at: manifestURL) }
                        throw error
                    }
                    if metadata != nil { try? fm.removeItem(at: original) }
                } catch {
                    failure = error
                }
            }
            if let coordination { throw coordination }
            if let failure { throw failure }
            if !collision { return audio }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Include a session identifier so two Watches starting at the same second
    /// do not independently choose an identical name before iCloud converges.
    static func upload(_ source: URL, to documents: URL) throws -> URL {
        let sidecar = WatchSyncContract.sidecarURL(forAudioURL: source)
        let date: Date
        let suffix: String
        let zone: TimeZone
        if FileManager.default.fileExists(atPath: sidecar.path) {
            let manifest = try WatchSyncJSON.decoder().decode(WatchAudioManifest.self, from: Data(contentsOf: sidecar))
            date = Date(timeIntervalSince1970: Double(manifest.startedAtMs) / 1000)
            let token = manifest.sessionId.filter { $0.isLetter || $0.isNumber }.prefix(12)
            suffix = "_\(token)_\(manifest.clipIndex)"
            zone = TimeZone(identifier: manifest.timeZoneIdentifier) ?? .current
        } else {
            date = try source.resourceValues(forKeys: [.creationDateKey]).creationDate ?? Date()
            suffix = "_\(UUID().uuidString.prefix(12))"
            zone = .current
        }
        let day = WatchSyncContract.dateFolderName(for: date, timeZone: zone)
        let folder = WatchSyncContract.recordingsURL(in: documents).appendingPathComponent(day, isDirectory: true)
        return try publish(source, into: folder, preferredStem: WatchSyncContract.clipStem(for: date, timeZone: zone) + suffix)
    }
}
