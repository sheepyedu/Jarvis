import AppKit
import SwiftUI

/// No credentials or network access. Count actions issued by the production SwiftUI controls.
@MainActor private final class WindowSession: FinanceLoginModel {
    @Published var state: FinanceLoginState = .restoring
    var states: Published<FinanceLoginState>.Publisher { $state }
    var restores = 0, logins = 0, retries = 0, cancels = 0
    var expire = false
    var signInAvailable = true
    func enterGuest() { if state.canEnterGuest { state = .guest } }
    func restore() { restores += 1 }
    func login() { logins += 1; state = .waiting }
    func retry() { retries += 1; state = .verifying }
    func cancel() { cancels += 1; state = .signedOut }
    func logout() { state = state == .guest ? .signedOut : .signingOut }
    func checkDeadline() {
        if expire { state = .failed(.expired, .login) }
    }
}

private struct TestDesk: View {
    @Environment(\.financeAccount) var account
    let mounted: (FinanceAccount?) -> Void
    var body: some View {
        PreferencePane().onAppear { mounted(account) }.onDisappear { mounted(nil) }
    }
}

@main @MainActor enum FinanceLoginWindowChecks {
    static func main() async throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(home.resolvingSymlinksInPath() == FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath())
        let system = NSApplication.shared
        system.setActivationPolicy(.prohibited)
        system.applicationIconImage = NSImage(contentsOfFile: CommandLine.arguments[2])
        SystemPermissionStatus.shared = SystemPermissionStatus(probe: {
            .init(notifications: false, disk: .denied, calendar: false, accessibility: false)
        })
        let root = home.appendingPathComponent("Library/Application Support/Jarvis")
        let app = JarvisStore(dataFolder: root.appendingPathComponent("desktop"))
        let memories = MemoryStore(folder: root.appendingPathComponent("memory"))
        let session = WindowSession()
        let services = DesktopServices()
        var reveals = 0
        func start() {
            services.start(app: app, memories: memories, session: session) { reveals += 1 }
        }
        start()
        let observer = app.taskObserver
        start()
        precondition(session.restores == 1 && observer != nil && observer === app.taskObserver)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 736, height: 386), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var account: FinanceAccount?
        var firstPanels = 0
        let count = app.$firstPanel.compactMap { $0 }.sink { _ in firstPanels += 1 }
        defer { count.cancel() }
        let login = FinanceLoginWindow(session: session) {
            TestDesk { account = $0 }
        }.environmentObject(app).environmentObject(memories)
        let host = NSHostingView(rootView: login)
        host.sizingOptions = []
        window.contentView = host
        func render(_ snapshot: String? = nil) async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(180))
            host.layoutSubtreeIfNeeded()
            guard let snapshot, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                host.cacheDisplay(in: host.bounds, to: image)
            }
            let folder = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
            try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(snapshot + ".png"))
        }
        func press(_ key: UInt16, _ text: String) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: text,
                                         charactersIgnoringModifiers: text, isARepeat: false, keyCode: key)!
            precondition(window.performKeyEquivalent(with: event))
        }
        app.name = "Sample"
        app.english = false
        window.appearance = NSAppearance(named: .aqua)
        try await render()
        precondition(SystemPermissionStatus.shared.snapshot != nil)
        session.openDesktop(reveal: { reveals += 1 }) { preconditionFailure("Locked command ran") }
        let mode = app.mode
        DreamNotifications.shared.open(token: "schedule." + UUID().uuidString)
        precondition(reveals == 2 && mode == app.mode && app.firstDream == nil && account == nil)
        session.state = .signedOut
        try await render("login-zh-light")
        press(36, "\r")
        session.performLoginAction(for: .signedOut)
        precondition(session.logins == 1 && session.state == .waiting)
        try await render("waiting-zh-light")
        // Closing an unrelated panel must not cancel the authorization.
        let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.close()
        precondition(session.cancels == 0)
        press(53, "\u{1b}")
        precondition(session.cancels == 1 && session.state == .signedOut)
        app.english = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(.init(width: 320, height: 360))
        session.state = .failed(.network, .verify)
        try await render("retry-en-dark-small")
        press(36, "\r")
        try await render()
        precondition(session.retries == 1 && session.state == .verifying && account == nil && firstPanels == 0)
        print("PASS locked commands, notification, native Return/Escape, duplicate click, retry, light/dark, zh/en")
        app.account = WorkAccount(signedIn: true)
        window.setContentSize(.init(width: 644, height: 712))
        session.state = .signedIn("a@example.invalid")
        try await render("account-en-dark")
        precondition(account?.email == "a@example.invalid" && app.firstDream != nil && firstPanels == 1)
        precondition(FinanceAccount.logoutNotice(false) == "游客和其他账号也能使用此 Mac 上的数据。已配对的设备将继续同步。")
        let todo = JournalTodo(text: "Local item")
        precondition(app.persist(todo))
        let file = TranscriptFile(path: "example.txt", location: "")
        let folder = home.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("Preview".utf8).write(to: folder.appendingPathComponent(file.path))
        await app.materials.upload([folder.appendingPathComponent(file.path)], english: true)
        let imported = app.materials.records.first!
        let authorization = FeishuMaterialSession(kind: "document")
        app.materials.pending = (ConnectorInfo.catalog.first { $0.id == "feishu" }!, authorization)
        app.materials.resume = authorization
        let previews = ChatPreviewWindows.shared
        guard let preview = previews.show(file, in: folder, en: true, present: false) else { preconditionFailure() }
        app.showSettings = true
        app.showSearch = true
        account?.logout()
        try await render()
        precondition(account == nil && !app.showSettings && !app.showSearch && preview.contentView == nil)
        precondition(previews.show(file, in: folder, en: true, present: false) == nil)
        precondition(app.materials.pending == nil && app.materials.resume == nil)
        session.state = .signedOut
        try await render()
        session.signInAvailable = false
        session.state = .failed(.configuration, .login)
        try await render("guest-only-en-dark")
        press(36, "\r")
        try await render()
        precondition(session.state == .guest && account != nil && account?.email == nil && account?.signIn == nil)
        precondition(session.logins == 1 && firstPanels == 1)
        account?.logout()
        try await render()
        precondition(session.state == .signedOut && account == nil)
        session.signInAvailable = true
        session.enterGuest()
        try await render("guest-account-en-dark")
        precondition(account?.email == nil && account?.signIn != nil && session.state.hasDesktopAccess)
        var navigated = false
        session.openDesktop(reveal: {}) { navigated = true }
        precondition(navigated && app.materials.records.contains { $0.id == imported.id })
        account?.signIn?()
        try await render()
        precondition(session.state == .waiting && session.logins == 2 && account == nil)
        print("PASS guest entry without configuration, shared materials, exit and transition to sign-in")
        session.state = .signedIn("b@example.invalid")
        try await render()
        start()
        precondition(account?.email == "b@example.invalid" && firstPanels == 1 && session.restores == 1)
        precondition(app.account?.signedIn == true && observer === app.taskObserver)
        precondition(app.desk.todos.contains { $0.id == todo.id })
        await app.materials.reload(english: true)
        precondition(app.materials.records.map(\.id) == [imported.id])
        let sharedText = try String(contentsOf: imported.fileURL, encoding: .utf8)
        precondition(sharedText == "Preview")
        print("PASS shared materials survive account changes without resuming a stale Feishu authorization")
        session.expire = true
        session.openDesktop(reveal: {}) { preconditionFailure("Expired command ran") }
        try await render()
        precondition(account == nil && !session.state.hasDesktopAccess)
        session.expire = false
        session.state = .waiting
        try await render()
        precondition(session.cancels == 1)
        window.close()
        precondition(session.cancels == 2 && session.state == .signedOut)
        print("PASS single onboarding, settings identity, logout notice, preview cleanup, shared data, expiry, window close")
    }
}
