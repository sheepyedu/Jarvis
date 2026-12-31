import Foundation

// MARK: - Shared iCloud Drive Contract (watchOS <-> macOS MemoraX Work)

public enum WatchSyncContract {
    public static let schemaVersion = 1
    public static let fallbackContainerID = "iCloud.com.jarvis.pulse"
    /// Resolves the configured iCloud Drive container identifier from `Info.plist`
    /// (`NSUbiquitousContainers`) when present, otherwise returns `fallbackContainerID`.
    public static var defaultContainerID: String {
        if let containers = Bundle.main.object(forInfoDictionaryKey: "NSUbiquitousContainers") as? [String: Any],
           let first = containers.keys.sorted().first,
           !first.isEmpty,
           !first.contains("$(") {
            return first
        }
        return fallbackContainerID
    }
    public static let recordingsDirectoryName = "Recordings"
    public static let todosDirectoryName = "Todos"
    public static let todoActionsDirectoryName = "actions"
    public static let todoSnapshotFilename = "snapshot-v1.json"
    public static let sidecarSuffix = ".jarvis-audio.json"

    /// Maps an Apple iCloud container identifier (e.g. `iCloud.com.jarvis.watch`)
    /// to its macOS CloudDocs folder name (`iCloud~com~jarvis~watch`).
    public static func mobileDocumentsFolderName(for containerID: String) -> String {
        containerID.replacingOccurrences(of: ".", with: "~")
    }

    #if os(macOS)
    public static func macOSDocumentsURL(
        containerID: String = defaultContainerID,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        home
            .appendingPathComponent("Library/Mobile Documents", isDirectory: true)
            .appendingPathComponent(mobileDocumentsFolderName(for: containerID), isDirectory: true)
            .appendingPathComponent("Documents", isDirectory: true)
            .standardizedFileURL
    }
    #endif

    public static func recordingsURL(in documentsRoot: URL) -> URL {
        documentsRoot.appendingPathComponent(recordingsDirectoryName, isDirectory: true)
    }

    public static func todosURL(in documentsRoot: URL) -> URL {
        documentsRoot.appendingPathComponent(todosDirectoryName, isDirectory: true)
    }

    public static func todoSnapshotURL(in documentsRoot: URL) -> URL {
        todosURL(in: documentsRoot).appendingPathComponent(todoSnapshotFilename)
    }

    public static func todoActionsURL(in documentsRoot: URL) -> URL {
        todosURL(in: documentsRoot).appendingPathComponent(todoActionsDirectoryName, isDirectory: true)
    }

    public static func sidecarURL(forAudioURL audioURL: URL) -> URL {
        let stem = audioURL.deletingPathExtension().lastPathComponent
        return audioURL.deletingLastPathComponent().appendingPathComponent(stem + sidecarSuffix)
    }

    public static func dateFolderName(for date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    public static func clipStem(for date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH-mm-ss"
        return f.string(from: date)
    }
}

// MARK: - Audio Sidecar Manifest (Exact Timeline Mapping)

public struct WatchAudioSegment: Codable, Equatable, Sendable {
    /// Start offset in seconds inside the saved `.m4a` file.
    public let audioStart: Double
    /// End offset in seconds inside the saved `.m4a` file.
    public let audioEnd: Double
    /// Exact wall-clock start timestamp in Unix milliseconds.
    public let wallStartMs: Int64
    /// Exact wall-clock end timestamp in Unix milliseconds.
    public let wallEndMs: Int64
    /// Highest speech classifier / DSP confidence observed in this segment.
    public let peakSpeechScore: Double

    public init(
        audioStart: Double,
        audioEnd: Double,
        wallStartMs: Int64,
        wallEndMs: Int64,
        peakSpeechScore: Double
    ) {
        self.audioStart = audioStart
        self.audioEnd = audioEnd
        self.wallStartMs = wallStartMs
        self.wallEndMs = wallEndMs
        self.peakSpeechScore = peakSpeechScore
    }
}

public struct WatchFilterStats: Codable, Equatable, Sendable {
    public let mode: String
    public let sensitivity: String
    public let sampleRate: Int
    public let codec: String
    public let monitoredDurationSec: Double
    public let keptDurationSec: Double
    public let rejectedSilenceSec: Double
    public let rejectedNoiseSec: Double
    public let interruptionCount: Int
    public let routeChangeCount: Int

    public var savedRatio: Double {
        guard monitoredDurationSec > 0.1 else { return 0 }
        return max(0, min(1, 1.0 - keptDurationSec / monitoredDurationSec))
    }

    public init(
        mode: String = "all_clear_speech",
        sensitivity: String = "standard",
        sampleRate: Int = 16_000,
        codec: String = "aac",
        monitoredDurationSec: Double,
        keptDurationSec: Double,
        rejectedSilenceSec: Double,
        rejectedNoiseSec: Double,
        interruptionCount: Int = 0,
        routeChangeCount: Int = 0
    ) {
        self.mode = mode
        self.sensitivity = sensitivity
        self.sampleRate = sampleRate
        self.codec = codec
        self.monitoredDurationSec = monitoredDurationSec
        self.keptDurationSec = keptDurationSec
        self.rejectedSilenceSec = rejectedSilenceSec
        self.rejectedNoiseSec = rejectedNoiseSec
        self.interruptionCount = interruptionCount
        self.routeChangeCount = routeChangeCount
    }
}

public struct WatchAudioManifest: Codable, Equatable, Sendable {
    public let version: Int
    public let source: String
    public let sessionId: String
    public let clipIndex: Int
    public let audioFile: String
    public let startedAtMs: Int64
    public let endedAtMs: Int64
    public let timeZoneIdentifier: String
    public let audioDurationSec: Double
    public let segments: [WatchAudioSegment]
    public let filter: WatchFilterStats

    public init(
        version: Int = WatchSyncContract.schemaVersion,
        source: String = "jarvis-watch",
        sessionId: String,
        clipIndex: Int,
        audioFile: String,
        startedAtMs: Int64,
        endedAtMs: Int64,
        timeZoneIdentifier: String = TimeZone.current.identifier,
        audioDurationSec: Double,
        segments: [WatchAudioSegment],
        filter: WatchFilterStats
    ) {
        self.version = version
        self.source = source
        self.sessionId = sessionId
        self.clipIndex = clipIndex
        self.audioFile = audioFile
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.timeZoneIdentifier = timeZoneIdentifier
        self.audioDurationSec = audioDurationSec
        self.segments = segments
        self.filter = filter
    }

    /// Maps an offset in seconds inside the compacted speech-only `.m4a` back to
    /// its exact wall-clock Unix millisecond timestamp using `segments`.
    public func wallClockMs(forAudioOffset offsetSec: Double) -> Int64 {
        let clamped = max(0, offsetSec)
        guard !segments.isEmpty else {
            return startedAtMs + Int64((clamped * 1000.0).rounded())
        }
        for segment in segments {
            if clamped <= segment.audioEnd + 0.001 {
                let delta = max(0, clamped - segment.audioStart)
                let span = max(0.001, segment.audioEnd - segment.audioStart)
                let wallSpan = Double(max(0, segment.wallEndMs - segment.wallStartMs))
                let ratio = min(1.0, delta / span)
                return segment.wallStartMs + Int64((ratio * wallSpan).rounded())
            }
        }
        if let last = segments.last {
            let extra = max(0, clamped - last.audioEnd)
            return last.wallEndMs + Int64((extra * 1000.0).rounded())
        }
        return startedAtMs + Int64((clamped * 1000.0).rounded())
    }
}

// MARK: - Bidirectional Conflict-Free Todo Sync Models

public struct WatchTodoItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let dueAt: Date?
    public let priority: Bool
    public let createdAt: Date
    public let finishedAt: Date?
    public let domain: String?
    public let sourceLabel: String?
    public let hasCompletionProposal: Bool

    public var isCompleted: Bool { finishedAt != nil }

    public func isDueTodayOrOverdue(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard !isCompleted, let dueAt else { return false }
        return calendar.isDate(dueAt, inSameDayAs: now) || dueAt < now
    }

    public func isOverdue(now: Date = Date()) -> Bool {
        guard !isCompleted, let dueAt else { return false }
        return dueAt < now
    }

    public init(
        id: UUID,
        title: String,
        dueAt: Date? = nil,
        priority: Bool = false,
        createdAt: Date = Date(),
        finishedAt: Date? = nil,
        domain: String? = nil,
        sourceLabel: String? = nil,
        hasCompletionProposal: Bool = false
    ) {
        self.id = id
        self.title = title
        self.dueAt = dueAt
        self.priority = priority
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.domain = domain
        self.sourceLabel = sourceLabel
        self.hasCompletionProposal = hasCompletionProposal
    }
}

public struct WatchTodoSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let updatedAt: Date
    public let sourceHost: String
    public let includesPrivate: Bool
    public let completedTodayCount: Int
    public let openCount: Int
    public let todayOrOverdueCount: Int
    public let items: [WatchTodoItem]
    /// Recent action IDs already acknowledged and folded into this snapshot by Mac.
    public let acknowledgedActionIds: [UUID]

    public init(
        version: Int = WatchSyncContract.schemaVersion,
        updatedAt: Date = Date(),
        sourceHost: String = "",
        includesPrivate: Bool = false,
        completedTodayCount: Int,
        openCount: Int,
        todayOrOverdueCount: Int,
        items: [WatchTodoItem],
        acknowledgedActionIds: [UUID] = []
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.sourceHost = sourceHost
        self.includesPrivate = includesPrivate
        self.completedTodayCount = completedTodayCount
        self.openCount = openCount
        self.todayOrOverdueCount = todayOrOverdueCount
        self.items = items
        self.acknowledgedActionIds = acknowledgedActionIds
    }
}

public struct WatchTodoAction: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let todoId: UUID
    public let completed: Bool
    public let actedAt: Date
    public let deviceId: String
    // Preserve subsecond ordering without breaking v1 decoders.
    public let actedAtMs: Int64?
    public var timestamp: Date {
        actedAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? actedAt
    }

    public init(
        id: UUID = UUID(),
        todoId: UUID,
        completed: Bool,
        actedAt: Date = Date(),
        deviceId: String
    ) {
        self.id = id
        self.todoId = todoId
        self.completed = completed
        self.actedAt = actedAt
        self.actedAtMs = Int64((actedAt.timeIntervalSince1970 * 1000).rounded())
        self.deviceId = deviceId
    }
}

// MARK: - Recorder Sensitivity & Tuning

public enum WatchSpeechSensitivity: String, Codable, CaseIterable, Sendable {
    case low
    case standard
    case high

    public var zhLabel: String {
        switch self {
        case .low: return "安静室内"
        case .standard: return "标准（推荐）"
        case .high: return "嘈杂环境"
        }
    }

    public var enLabel: String {
        switch self {
        case .low: return "Quiet room"
        case .standard: return "Standard"
        case .high: return "Noisy environment"
        }
    }

    /// SNR threshold in dB above the adaptive noise floor.
    public var snrThresholdDB: Float {
        switch self {
        case .low: return 5.0
        case .standard: return 6.5
        case .high: return 9.0
        }
    }

    /// Minimum absolute RMS floor in dBFS so whisper-quiet hiss never opens a clip.
    public var minRMSdBFS: Float {
        switch self {
        case .low: return -54.0
        case .standard: return -50.0
        case .high: return -44.0
        }
    }

    /// Minimum `SoundAnalysis` speech probability to confirm real human speech.
    public var mlSpeechThreshold: Double {
        switch self {
        case .low: return 0.36
        case .standard: return 0.48
        case .high: return 0.60
        }
    }
}

public struct WatchRecorderConfig: Codable, Equatable, Sendable {
    public var sensitivity: WatchSpeechSensitivity = .standard
    public var preRollSeconds: Double = 2.5
    /// Short pause kept directly inside the audio stream so natural breath/turn-taking sounds smooth.
    public var hangoverSeconds: Double = 6.0
    /// Conversation episode window: keep the same time-named conversation clip open across pauses/noise
    /// up to 25s (without writing the dead silence/noise!), merging resumed speech into ONE complete
    /// conversation recording instead of splitting every sentence into fragments.
    public var clipCloseSilenceSeconds: Double = 25.0
    public var maxClipDurationSeconds: Double = 600.0
    /// Discard tiny false-trigger clips (< 1.8s confirmed speech) so transient noises never pollute iCloud.
    public var minConfirmedSpeechSeconds: Double = 1.8
    public var minSpeechOnsetSeconds: Double = 0.36
    public var containerID: String = WatchSyncContract.defaultContainerID

    public init() {}
}

public enum WatchSyncJSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Only exact, documented routes may initiate microphone access.
public enum WatchRoute: Equatable {
    case record, start, stop, toggle, todos, settings, guide

    public init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["jarvispulse", "jarviswatch"].contains(scheme),
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        switch (url.host?.lowercased(), url.path.lowercased()) {
        case ("record", ""): self = .record
        case ("record", "/start"): self = .start
        case ("record", "/stop"): self = .stop
        case ("record", "/toggle"): self = .toggle
        case ("todos", ""): self = .todos
        case ("settings", ""): self = .settings
        case ("guide", ""): self = .guide
        default: return nil
        }
    }
}
