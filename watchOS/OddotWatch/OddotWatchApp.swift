import AppIntents
import SwiftUI

@main
struct OddotWatchApp: App {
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

struct StartOddotRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Oddot Speech Recording"
    static var description = IntentDescription("Start listening and record only clear human speech to iCloud for Oddot.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchAppModel.shared.selectedTab = 0
        WatchAppModel.shared.startRecording()
        return .result()
    }
}

struct StopOddotRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop Oddot Recording"
    static var description = IntentDescription("Stop recording and sync the speech clip to iCloud.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchAppModel.shared.stopRecording()
        return .result()
    }
}

struct ToggleOddotRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Oddot Recording"
    static var description = IntentDescription("Start or stop Oddot speech-filtered recording on Apple Watch.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchAppModel.shared.selectedTab = 0
        WatchAppModel.shared.toggleRecording()
        return .result()
    }
}

struct OddotWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleOddotRecordingIntent(),
            phrases: [
                "Toggle recording in \(.applicationName)",

            ],
            shortTitle: "Oddot Record",
            systemImageName: "waveform"
        )
        AppShortcut(
            intent: StartOddotRecordingIntent(),
            phrases: ["Start recording with \(.applicationName)"],
            shortTitle: "Start recording",
            systemImageName: "mic"
        )
        AppShortcut(
            intent: StopOddotRecordingIntent(),
            phrases: ["Stop recording in \(.applicationName)"],
            shortTitle: "Stop recording",
            systemImageName: "stop.circle"
        )
    }
}
