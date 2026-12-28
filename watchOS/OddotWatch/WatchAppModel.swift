import Combine
import Foundation
import WatchKit
import WidgetKit

/// Serialize all mutable sync state and blocking file coordination off the UI thread.
private actor WatchSyncWorker {
    private let engine: WatchTodoSyncEngine
    init(engine: WatchTodoSyncEngine) { self.engine = engine }

    func refresh(container: String) -> (WatchContainerResolver.Resolution, WatchTodoSyncEngine.State) {
        let resolution = WatchContainerResolver.resolve(containerID: container)
        engine.useDocuments(at: resolution.documentsURL)
        return (resolution, engine.refresh())
    }

    func toggle(id: UUID, completed: Bool) -> WatchTodoSyncEngine.State {
        let current = engine.currentState()
        guard current.mergedItems.contains(where: { $0.id == id && $0.isCompleted != completed }) else { return current }
        return engine.toggleCompletion(todoId: id, completed: completed).state
    }
}

/// Central Watch app state coordinating resilient speech recording, iCloud Todo sync,
/// touch-lock protection, deep links, and WidgetKit complication refresh.
@MainActor
public final class WatchAppModel: ObservableObject {
    public static let shared = WatchAppModel()

    private static let configDefaultsKey = "oddot.watch.recorder.config.v1"
    private static let deviceIDKey = "oddot.watch.device.id.v1"
    public static let widgetSnapshotDefaultsKey = "oddot.watch.widget.snapshot.v1"
    public static let widgetRecordingActiveKey = "oddot.watch.widget.recording.v1"

    @Published public var selectedTab: Int = 0
    @Published public var isRecording: Bool = false
    @Published public private(set) var isStarting = false
    @Published public private(set) var isStopping = false
    @Published public private(set) var isRefreshing = false
    @Published public var showsGuide = !UserDefaults.standard.bool(forKey: "oddot.watch.guide.v1")
    @Published public var lastToggledID: UUID?
    private var refreshGate = WatchRefreshGate()
    private var refreshingClips = false
    private var needsClipUpdate = false
    private var cloudObservers: [NSObjectProtocol] = []
    private var lastWidgetState: WatchTodoSyncEngine.State?
    private var lastWidgetRecording: Bool?

    @Published public var isScreenLocked: Bool = false
    @Published public var errorMessage: String?
    @Published public var recorderSnapshot = SpeechGateSnapshot(
        activity: .idle,
        levelNormalized: 0,
        monitoredSeconds: 0,
        keptSeconds: 0,
        rejectedSilenceSeconds: 0,
        rejectedNoiseSeconds: 0,
        clipsFinalized: 0,
        interruptionCount: 0,
        routeChangeCount: 0,
        lastClassifierLabel: ""
    )
    @Published public var todoState: WatchTodoSyncEngine.State = .empty
    @Published public var recentClips: [WatchStoredClip] = []
    @Published public var isCloudConnected: Bool = false
    @Published public var activeContainerID: String = WatchSyncContract.defaultContainerID
    @Published public var config: WatchRecorderConfig {
        didSet {
            saveConfig()
            recorder.updateConfig(config)
        }
    }

    private let recorder: WatchAudioRecorder
    private let syncWorker: WatchSyncWorker
    private let deviceId: String
    private var metadataQuery: NSMetadataQuery?
    private var refreshTimer: Timer?
    #if DEBUG && targetEnvironment(simulator)
    private var isDebugPreview = false
    #endif

    public var isEnglish: Bool {
        let code = Locale.current.language.languageCode?.identifier ?? "zh"
        return !code.hasPrefix("zh")
    }

    public func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    private init() {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: Self.deviceIDKey), !existing.isEmpty {
            self.deviceId = existing
        } else {
            let fresh = UUID().uuidString
            defaults.set(fresh, forKey: Self.deviceIDKey)
            self.deviceId = fresh
        }

        let loadedConfig: WatchRecorderConfig
        if let raw = defaults.data(forKey: Self.configDefaultsKey),
           let decoded = try? WatchSyncJSON.decoder().decode(WatchRecorderConfig.self, from: raw) {
            loadedConfig = decoded
        } else {
            loadedConfig = WatchRecorderConfig()
        }
        self.config = loadedConfig

        self.activeContainerID = loadedConfig.containerID

        // Pending intents must survive cache eviction and application upgrades.
        let cacheDir = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("OddotWatchSync", isDirectory: true)
        if let legacy = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OddotWatchSync"), !FileManager.default.fileExists(atPath: cacheDir.path) {
            try? FileManager.default.createDirectory(at: cacheDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: legacy, to: cacheDir)
        }
        // The local snapshot and pending actions are already decoded at this
        // point. Show them before iCloud can block on a document download.
        let startup = WatchTodoSyncEngine(documentsURL: WatchContainerResolver.offlineDocuments(),
                                          localCacheDirectory: cacheDir, deviceId: deviceId)
        self.todoState = startup.currentState()
        self.syncWorker = WatchSyncWorker(engine: startup)
        self.recorder = WatchAudioRecorder(config: loadedConfig)

        recorder.onSnapshot = { [weak self] snap in
            Task { @MainActor in
                guard let self else { return }
                self.recorderSnapshot = snap
                if snap.activity == .idle && self.isRecording {
                    self.isRecording = false
                    self.publishWidgetState()
                }
            }
        }

        recorder.onClipPublished = { [weak self] _ in
            Task { @MainActor in
                self?.refreshClips()
            }
        }

        recorder.onError = { [weak self] msg in
            Task { @MainActor in
                self?.errorMessage = msg
            }
        }

        #if DEBUG && targetEnvironment(simulator)
        applyDebugPreviewIfRequested()
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--check-route"), args.indices.contains(i + 1),
           let url = URL(string: args[i+1]), WatchRoute(url) == .todos {
            handleDeepLink(url)
        }
        #endif
        refreshAll()
        startPeriodicRefresh()
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Populates realistic synthetic Watch UI states ONLY when launched with
    /// `--ui-preview-state <idle|filtering|capturing|locked|todos|settings>` in Simulator.
    private func applyDebugPreviewIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let flagIdx = args.firstIndex(of: "--ui-preview-state"), flagIdx + 1 < args.count else {
            return
        }
        isDebugPreview = true
        showsGuide = false
        let mode = args[flagIdx + 1].lowercased()
        let now = Date()
        isCloudConnected = true
        activeContainerID = WatchSyncContract.defaultContainerID
        let demoTodos: [WatchTodoItem] = [
            WatchTodoItem(id: UUID(), title: t("评审奇异点 Pulse 商场与高噪音频样本", "Review Oddot Pulse recordings in noisy settings"), dueAt: now.addingTimeInterval(-1800), priority: true, createdAt: now.addingTimeInterval(-7200), sourceLabel: "飞书"),
            WatchTodoItem(id: UUID(), title: "确认 Apple Watch 真机签名并安装", dueAt: now.addingTimeInterval(3600), priority: true, createdAt: now.addingTimeInterval(-3600), sourceLabel: "Oddot"),
            WatchTodoItem(id: UUID(), title: "整理下周项目评审日程", dueAt: now.addingTimeInterval(86400 * 2), priority: false, createdAt: now.addingTimeInterval(-10800), sourceLabel: "日历"),
        ]
        let demoSnap = WatchTodoSnapshot(
            updatedAt: now.addingTimeInterval(-120),
            sourceHost: "MacBook Pro",
            includesPrivate: false,
            completedTodayCount: 2,
            openCount: demoTodos.count,
            todayOrOverdueCount: 2,
            items: demoTodos
        )
        todoState = WatchTodoSyncEngine.State(
            snapshot: demoSnap,
            pendingActions: [],
            mergedItems: demoTodos,
            openItems: demoTodos,
            todayOrOverdueItems: Array(demoTodos.prefix(2)),
            completedTodayCount: 2,
            lastSyncedAt: demoSnap.updatedAt
        )
        recentClips = [
            WatchStoredClip(id: "c1", audioURL: URL(fileURLWithPath: "/tmp/18-02-23.m4a"), startedAt: now.addingTimeInterval(-900), durationSec: 75.8, monitoredSec: 390.0, isUploadedToCloud: true, isUploadingToCloud: false, isLocalPending: false),
            WatchStoredClip(id: "c2", audioURL: URL(fileURLWithPath: "/tmp/15-00-44.m4a"), startedAt: now.addingTimeInterval(-4200), durationSec: 75.1, monitoredSec: 420.0, isUploadedToCloud: true, isUploadingToCloud: false, isLocalPending: false),
            WatchStoredClip(id: "c3", audioURL: URL(fileURLWithPath: "/tmp/12-30-44.m4a"), startedAt: now.addingTimeInterval(-8400), durationSec: 68.1, monitoredSec: 460.0, isUploadedToCloud: true, isUploadingToCloud: false, isLocalPending: false),
        ]
        switch mode {
        case "guide", "guide2", "guide3": showsGuide = true
        case "offline":
            isCloudConnected = false
            todoState = .empty
            selectedTab = 1
        case "denied":
            isCloudConnected = false
            errorMessage = microphoneHelp
        case "idle":
            selectedTab = 0
            isRecording = false
            isScreenLocked = false
        case "filtering":
            selectedTab = 0
            isRecording = true
            isScreenLocked = false
            recorderSnapshot = SpeechGateSnapshot(
                activity: .filteringNoise, levelNormalized: 0.28,
                monitoredSeconds: 1458, keptSeconds: 222,
                rejectedSilenceSeconds: 760, rejectedNoiseSeconds: 476,
                clipsFinalized: 2, interruptionCount: 1, routeChangeCount: 2,
                lastClassifierLabel: "chatter"
            )
        case "capturing":
            selectedTab = 0
            isRecording = true
            isScreenLocked = false
            recorderSnapshot = SpeechGateSnapshot(
                activity: .capturingSpeech, levelNormalized: 0.82,
                monitoredSeconds: 1580, keptSeconds: 312,
                rejectedSilenceSeconds: 780, rejectedNoiseSeconds: 488,
                clipsFinalized: 2, interruptionCount: 1, routeChangeCount: 2,
                lastClassifierLabel: "speech"
            )
        case "locked":
            selectedTab = 0
            isRecording = true
            isScreenLocked = true
            recorderSnapshot = SpeechGateSnapshot(
                activity: .capturingSpeech, levelNormalized: 0.64,
                monitoredSeconds: 1620, keptSeconds: 344,
                rejectedSilenceSeconds: 788, rejectedNoiseSeconds: 488,
                clipsFinalized: 2, interruptionCount: 1, routeChangeCount: 2,
                lastClassifierLabel: "speech"
            )
        case "todos":
            selectedTab = 1
        case "settings":
            selectedTab = 2
            recorderSnapshot = SpeechGateSnapshot(
                activity: .idle, levelNormalized: 0,
                monitoredSeconds: 1620, keptSeconds: 344,
                rejectedSilenceSeconds: 788, rejectedNoiseSeconds: 488,
                clipsFinalized: 3, interruptionCount: 1, routeChangeCount: 2,
                lastClassifierLabel: "speech"
            )
        default:
            break
        }
    }
    #endif

    // MARK: - Recording Actions

    public func toggleRecording() {
        guard !isScreenLocked else { return }
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    public func startRecording() {
        showsGuide = false
        guard !isRecording, !isStarting, !isStopping else { return }
        isStarting = true
        errorMessage = nil
        WKInterfaceDevice.current().play(.start)
        recorder.requestPermissionAndStart { [weak self] result in
            Task { @MainActor in
                guard let self, self.isStarting, !self.isStopping else { return }
                self.isStarting = false
                switch result {
                case .success:
                    self.isRecording = true
                    self.publishWidgetState()
                case .failure(let error):
                    self.isRecording = false
                    if case .microphoneDenied = error as? WatchAudioRecorder.RecorderError {
                        self.errorMessage = self.microphoneHelp
                    } else {
                        self.errorMessage = self.t("麦克风暂不可用，请重试。", "Microphone unavailable. Try again.")
                    }
                    WKInterfaceDevice.current().play(.failure)
                    self.publishWidgetState()
                }
            }
        }
    }

    public func stopRecording() {
        guard !isStopping, isRecording || isStarting else { return }
        isStopping = true
        isStarting = false
        isScreenLocked = false
        WKInterfaceDevice.current().play(.stop)
        recorder.stop { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isRecording = false
                self.isStopping = false
                self.refreshClips()
                self.publishWidgetState()
            }
        }
    }

    private var microphoneHelp: String {
        t("请在手表的“设置 → 隐私与安全性 → 麦克风”中允许奇异点 Pulse 录音。",
          "Allow Oddot Pulse in Settings → Privacy & Security → Microphone on Apple Watch.")
    }

    public func finishGuide() {
        UserDefaults.standard.set(true, forKey: "oddot.watch.guide.v1")
        showsGuide = false
    }

    public func toggleTodo(_ item: WatchTodoItem) {
        let completed = !item.isCompleted
        WKInterfaceDevice.current().play(completed ? .success : .click)
        Task {
            todoState = await syncWorker.toggle(id: item.id, completed: completed)
            lastToggledID = completed ? item.id : nil
            publishWidgetState()
        }
    }

    public func refreshAll() {
        #if DEBUG && targetEnvironment(simulator)
        if isDebugPreview { return }
        #endif
        guard refreshGate.request() else { return }
        isRefreshing = true
        Task {
            repeat {
                let (resolution, updated) = await syncWorker.refresh(container: config.containerID)
                isCloudConnected = resolution.isUbiquitous
                activeContainerID = resolution.containerID
                if todoState != updated { todoState = updated }
                startCloudMetadataObserver()
                publishWidgetState()
            } while refreshGate.finish()
            isRefreshing = false
            recorder.flushPendingUploads()
            refreshClips()
            #if DEBUG && targetEnvironment(simulator)
            let args = ProcessInfo.processInfo.arguments
            if let idx = args.firstIndex(of: "--check-complete"), args.indices.contains(idx + 1),
               !isCloudConnected, let item = todoState.openItems.first(where: {
                   $0.id.uuidString == args[idx + 1] && $0.title == "测试待办 · 联调 72"
               }) {
                toggleTodo(item)
            }
            #endif
        }
    }

    public func refreshClips() {
        guard !refreshingClips else { needsClipUpdate = true; return }
        refreshingClips = true
        recorder.loadRecentClips { [weak self] clips in
            Task { @MainActor in
                guard let self else { return }
                self.recentClips = clips
                self.refreshingClips = false
                if self.needsClipUpdate {
                    self.needsClipUpdate = false
                    self.refreshClips()
                }
            }
        }
    }

    public func handleDeepLink(_ url: URL) {
        guard let route = WatchRoute(url) else { return }
        showsGuide = route == .guide
        switch route {
        case .record: selectedTab = 0
        case .start: selectedTab = 0; startRecording()
        case .stop: selectedTab = 0; stopRecording()
        case .toggle: selectedTab = 0; toggleRecording()
        case .todos: selectedTab = 1; refreshAll()
        case .settings: selectedTab = 2
        case .guide: break
        }
    }

    // MARK: - iCloud Live Change Observer & Widget Mirroring

    private func startCloudMetadataObserver() {
        guard isCloudConnected else {
            metadataQuery?.stop()
            metadataQuery = nil
            cloudObservers.forEach(NotificationCenter.default.removeObserver)
            cloudObservers.removeAll()
            return
        }
        guard metadataQuery == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(
            format: "%K ENDSWITH %@ OR %K ENDSWITH %@",
            NSMetadataItemFSNameKey,
            WatchSyncContract.todoSnapshotFilename,
            NSMetadataItemFSNameKey,
            ".m4a"
        )
        cloudObservers.append(NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAll() }
        })
        cloudObservers.append(NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: query,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAll() }
        })
        if query.start() {
            metadataQuery = query
        } else {
            // Reattempt on activation or on the next periodic refresh.
            cloudObservers.forEach(NotificationCenter.default.removeObserver)
            cloudObservers.removeAll()
        }
    }

    private func startPeriodicRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshAll()
            }
        }
    }

    private func saveConfig() {
        if let data = try? WatchSyncJSON.encoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
        }
    }

    private func publishWidgetState() {
        guard lastWidgetRecording != isRecording || lastWidgetState != todoState else { return }
        lastWidgetRecording = isRecording
        lastWidgetState = todoState
        // The extension reads its own coordinated iCloud snapshot, not this
        // process's UserDefaults. Remove redundant legacy copies of task text.
        UserDefaults.standard.removeObject(forKey: Self.widgetSnapshotDefaultsKey)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
