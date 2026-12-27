import JarvisMobileCore
import SwiftUI

@main struct JarvisMobileApp: App {
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var delegate
    @State private var app = MobileAppStore(arguments: CommandLine.arguments)
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(app)
                .environment(\.locale, Locale(identifier: app.english ? "en_US" : "zh_Hans_CN"))
                .preferredColorScheme(app.appearance.scheme)
                .tint(app.accent)
                .task {
                    delegate.app = app
                    if let info = delegate.deferredInfo {
                        app.receivePush(info)
                        delegate.deferredInfo = nil
                    }
                    await app.start()
                    if !app.demo,
                        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                            == .authorized
                    {
                        UIApplication.shared.registerForRemoteNotifications()
                    }
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(15))
                        guard phase == .active, app.online, !app.demo else { continue }
                        // Encrypted events normally update the UI immediately.
                        // Periodically reconcile the cursor to repair a dropped tail.
                        await app.synchronize(periodic: true)
                    }
                }
                .onOpenURL { url in
                    guard url.scheme == "jarvis", url.host == "pair" else { return }
                    if app.onboarding != nil { app.onboarding = 1 } else { app.panel = .pairing }
                    app.parse(url.absoluteString)
                }
                .onChange(of: phase) { _, new in
                    if new == .active, app.mac != nil { Task { await app.synchronize() } }
                    if new == .background, !app.demo {
                        let engine = app.queue
                        Task { await engine.flushPreview() }
                    }
                    if new == .background, app.panel == .voice {
                        app.voice?.stop()
                        app.panel = nil
                    }
                }
        }
    }
}
