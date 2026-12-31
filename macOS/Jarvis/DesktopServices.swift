import AppKit
import Combine

/// Owned by the App, independently of the desk window and its current contents.
/// Rebinding MobileGateway restarts its connections, so never bind on login.
@MainActor final class DesktopServices: ObservableObject {
    private var started = false
    private var subscriptions = Set<AnyCancellable>()
    private var jobs = [Task<Void, Never>]()

    deinit { jobs.forEach { $0.cancel() } }

    func start<Model: FinanceLoginModel>(
        app: JarvisStore, memories: MemoryStore, session: Model, reveal: @escaping () -> Void
    ) {
        guard !started else {
            session.checkDeadline()
            return
        }
        started = true
        let canNavigate = { [weak session] in
            session?.checkDeadline()
            return session?.state.hasDesktopAccess == true
        }
        ChatPreviewWindows.shared.canPresent = canNavigate
        session.states.map(\.hasDesktopAccess).removeDuplicates().dropFirst()
            .sink { unlocked in
                if !unlocked { Self.lockDesktop(app) }
            }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
            .receive(on: DispatchQueue.main)
            .sink { _ in session.checkDeadline() }.store(in: &subscriptions)

        observePermissions()
        app.assistantLibrary = memories
        app.bindTaskSync(memories)
        HookMemoryObservation.shared.bind(memories)
        DreamNotifications.shared.attach(app: app, canNavigate: canNavigate, reveal: reveal)
        #if JARVIS_SANDBOX
        SandboxRuntime.shared.attach(app: app, memories: memories)
        #else
        AppUpdater.shared.start(app: app)
        #endif
        #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST
        _ = ConnectorFilterManager.shared
        #if !JARVIS_SANDBOX
        if RemoteHostStore.shared.profiles.contains(where: \.sshEnabled) {
            RemoteRuntimeClient.shared.restoreOnLaunch()
        }
        DreamClock.shared.bind(app: app, memories: memories)
        JarvisWatchSync.shared.bind(app: app, memories: memories)
        MobileGateway.shared.bind(app: app, memories: memories)
        startPolling(app: app, memories: memories, hub: .shared)
        #endif
        #endif
        session.restore()
        jobs.append(Task {
            let hub = ConnectorHub.shared
            hub.refresh()
            // Check saved onboarding status without navigating or displaying any panels.
            if (try? DreamingEngine.shared.selection(app.home).stage) != .selecting {
                await app.loadAccount()
            }
            #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST && !JARVIS_SANDBOX
            DreamRuntime.shared.tick(app: app, memories: memories)
            DreamSync.shared.tick(app: app, hub: hub)
            #endif
        })
    }

    private func observePermissions() {
        let status = SystemPermissionStatus.shared
        if CommandLine.arguments.contains("--verify-installation") {
            // A foreground refresh can supersede the launch probe. Report the
            // first completed snapshot exactly once, even while signed out.
            status.$snapshot.compactMap { $0 }.first().sink { access in
                let report = ["notifications": access.notifications, "disk": access.disk == .readable,
                              "calendar": access.calendar, "accessibility": access.accessibility]
                if let data = try? JSONEncoder().encode(report) {
                    FileHandle.standardOutput.write(data + Data([10]))
                }
            }.store(in: &subscriptions)
        }
        jobs.append(Task { await status.refresh() })
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { _ in Task { await status.refresh() } }.store(in: &subscriptions)
    }

    private static func lockDesktop(_ app: JarvisStore) {
        app.voice.cancel()
        app.voice.agentCallbacks.cancelAll()
        if app.pending != nil { app.cancel() }
        app.agentHub.cancelAll()
        ChatPreviewWindows.shared.closeAll()
        // Keep shared files, but never resume an old Feishu authorization on the next sign-in.
        app.materials.pending = nil
        app.materials.resume = nil
        DreamNotifications.shared.discardQueuedNavigation()
        app.searchDestination = nil
        app.showSettings = false
        app.showLogin = false
        app.showSearch = false
        app.editSidebar = false
        app.editTodo = nil
        app.firstPanel = nil
        app.firstReady = false
        app.weeklyPopup = nil
        app.reportArchive = false
        app.composing = false
    }

    #if !JARVIS_PREVIEW && !JARVIS_MEMORY_TEST && !JARVIS_SANDBOX
    private func startPolling(app: JarvisStore, memories: MemoryStore, hub: ConnectorHub) {
        hub.$lastRefresh.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { _ in
                DreamRuntime.shared.tick(app: app, memories: memories)
                DreamSync.shared.tick(app: app, hub: hub)
            }.store(in: &subscriptions)
        jobs.append(Task {
            while !Task.isCancelled {
                await Task.detached(priority: .utility) { ConnectorRuntime.upgradeSchedule() }.value
                if !app.storageProblem {
                    RecordingSync.shared.tick(hub: hub, app: app)
                    RecordingSync.pulse.tick(hub: hub, app: app)
                    JarvisWatchSync.shared.tick(app: app, memories: memories)
                    await AdditionalRefresh.shared.tick(hub: hub, app: app)
                    DreamSync.shared.tick(app: app, hub: hub)
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        })
        jobs.append(Task {
            while !Task.isCancelled {
                await app.planner.tick(app)
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        })
    }
    #endif
}
