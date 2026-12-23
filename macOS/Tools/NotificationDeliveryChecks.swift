import AppKit
import SwiftUI
import UserNotifications

/// Separate disposable macOS target. Never start the user's installed binary or access the live store.
@main @MainActor enum NotificationDeliveryChecks {
    enum Failure: Error { case isolation, authorization, enqueue, delivery, route, sheet }
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL",error); exit(1) }
        }
        application.run()
    }

    static func run() async throws {
        let root = Bundle.main.bundleURL.deletingLastPathComponent()
        let profile = root.appendingPathComponent("profile",isDirectory:true)
        guard root.lastPathComponent.hasPrefix("jarvis-alert."),
              root.deletingLastPathComponent().lastPathComponent == "Tools",
              Bundle.main.bundleIdentifier == "local.jarvis.tests.notification-delivery",
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == profile.path else { throw Failure.isolation }
        let suite = "local.jarvis.tests.delivery." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let app = JarvisStore(dataFolder:profile.appendingPathComponent("desktop"),sidebarDefaults:defaults)
        let memories = MemoryStore(folder:profile.appendingPathComponent("memory"))
        app.assistantLibrary = memories
        app.homeAccess = .full
        app.english = false
        let now = Date()
        var cal = Calendar.current
        // Daytime eligibility is covered with a controlled calendar in NotificationChecks.
        // This opt-in smoke test should not depend on the time of the test runner.
        if !(8..<22).contains(cal.component(.hour,from:now)) {
            let utc = Calendar(identifier:.gregorian)
            let hour = utc.component(.hour,from:now.addingTimeInterval(Double(-utc.timeZone.secondsFromGMT())))
            cal.timeZone = TimeZone(secondsFromGMT:(12-hour)*3600)!
        }
        let todo = JournalTodo(text:"示例 · 确认会议材料",due:now.addingTimeInterval(2700),priority:true)
        let note = DreamMessage(at:now,kind:"suggestion",title:"会前准备",text:"演示内容，请核对议程与附件。",
                                todo:todo.id,refs:[],replay:false)
        app.desk.todos = [todo]
        let digest = DreamAttention.collect(at:now,created:[todo.id],notes:[note.id],todos:[todo])!
        var history = DreamHistory()
        history.attention = [digest]
        history.messages = [note]
        try history.save(app.home)
        let center = UNUserNotificationCenter.current()
        var client = DreamNotifications.Client.native
        var payload: UNNotificationRequest?
        let native = CommandLine.arguments.contains("--native")
        if native {
            let access = await center.notificationSettings().authorizationStatus
            if access == .notDetermined {
                _ = try await center.requestAuthorization(options:.provisional)
            }
            let allowed = await center.notificationSettings().authorizationStatus
            guard allowed == .authorized || allowed == .provisional else { throw Failure.authorization }
            print("PASS native temporary authorization")
        } else {
            client.access = { .allowed }
        }
        // Keep the QA window offscreen even when the real notification service is exercised.
        client.activate = {}
        let submit = client.send
        client.send = { request in
            payload = request
            if native { try await submit(request) }
        }
        let publisher = DreamNotifications(client:client,defaults:defaults,calendar:cal)
        publisher.attach(app:app)
        publisher.setDetails(true)
        await publisher.notifyAttention(digest,app:app,now:now,lastInteraction:now,messages:[note],activity:{ _ in true })
        guard !publisher.failed, let request = payload else { throw Failure.enqueue }
        let token = request.identifier
        defer {
            if native {
                center.removeDeliveredNotifications(withIdentifiers:[token])
                center.removePendingNotificationRequests(withIdentifiers:[token])
            }
        }
        var route = token
        if native {
            var received: UNNotification?
            for _ in 0..<50 {
                received = await center.deliveredNotifications().first { $0.request.identifier == token }
                if received != nil { break }
                try await Task.sleep(for:.milliseconds(120))
            }
            guard let received, received.request.content.title == todo.text,
                  received.request.content.body == MemoryTools.excerpt(note.text), !received.request.content.subtitle.isEmpty
            else { throw Failure.delivery }
            route = received.request.identifier
            print("PASS UNUserNotificationCenter delivered matching title, deadline, body and opaque identifier")
        }
        let receiver = DreamNotifications(client:client,defaults:defaults,calendar:cal)
        // Re-enter at the same token boundary as a default notification click, in cold-launch order.
        receiver.open(token:route)
        var revealCount = 0
        receiver.attach(app:app) { revealCount += 1 }
        guard app.mode == .dream,app.dreamMessageID == digest.id,app.dreamFeaturedTodo == todo.id,
              revealCount == 1 else { throw Failure.route }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:950,height:760),styleMask:[.titled,.closable],
                              backing:.buffered,defer:false)
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView:DreamDesk().environmentObject(app).environmentObject(memories))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<40 where window.attachedSheet == nil || app.dreamMessageID != nil {
            try await Task.sleep(for:.milliseconds(100))
        }
        guard app.dreamMessageID == nil, let sheet = window.attachedSheet,
              try DreamHistory.read(app.home).attention?.first?.read != nil else { throw Failure.sheet }
        print("PASS cold notification identifier -> original Dreaming detail sheet -> acknowledged digest")
        window.endSheet(sheet)
    }
}
