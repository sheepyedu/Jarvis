import CryptoKit
import Foundation

/// Stable SHA-256 helpers shared across Dreaming, Connectors, Home Goals, and Agent runs.
enum StableDigest {
    static func hash(_ fields: [String]) -> String {
        SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func profileID(_ home: URL) -> String {
        hash([home.standardizedFileURL.path])
    }

    static func remoteMarker(_ id: String, _ path: String) -> URL {
        URL(fileURLWithPath: "/.jarvis-remote/" + id + "/" + hash([path]), isDirectory: true)
    }
}
