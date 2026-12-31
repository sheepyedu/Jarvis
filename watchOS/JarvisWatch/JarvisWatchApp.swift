import AppIntents
import SwiftUI

@main
struct JarvisWatchApp: App {
    @StateObject private var model = WatchAppModel.shared

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environmentObject(model)
                .onOpenURL { url in
                    model.handleDeepLink(url)
                }
        }
    }
}

// MARK: - Action Button & Siri AppIntents

struct StartJarvisRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Start MemoraX Work Speech Recording"
    static var description = IntentDescription("Start listening and record only clear human speech to iCloud for MemoraX Work.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchAppModel.shared.selectedTab = 0
        WatchAppModel.shared.startRecording()
        return .result()
    }
}

struct StopJarvisRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop MemoraX Work Recording"
    static var description = IntentDescription("Stop recording and sync the speech clip to iCloud.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchAppModel.shared.stopRecording()
        return .result()
    }
}

struct ToggleJarvisRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle MemoraX Work Recording"
    static var description = IntentDescription("Start or stop MemoraX Work speech-filtered recording on Apple Watch.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchAppModel.shared.selectedTab = 0
        WatchAppModel.shared.toggleRecording()
        return .result()
    }
}

struct JarvisWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleJarvisRecordingIntent(),
            phrases: [
                "Toggle recording in \(.applicationName)",

            ],
            shortTitle: "MemoraX Work Record",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: StartJarvisRecordingIntent(),
            phrases: ["Start recording with \(.applicationName)"],
            shortTitle: "Start recording",
            systemImageName: "mic"
        )
        AppShortcut(
            intent: StopJarvisRecordingIntent(),
            phrases: ["Stop recording in \(.applicationName)"],
            shortTitle: "Stop recording",
            systemImageName: "stop.circle"
        )
    }
}
