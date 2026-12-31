import AppKit
import SwiftUI

/// This test target replaces the updater binding in the copied view only.
/// Every action is local, including the mock restart and the preference toggle.
@MainActor final class UpdateUIStub: ObservableObject {
    static let shared = UpdateUIStub()
    static var bundleInfo: [String: Any]? {
        let updated = shared.state == .current
        return ["CFBundleShortVersionString": updated ? "0.2.1" : "0.2.0", "CFBundleVersion": updated ? "21" : "20"]
    }
    enum State: String, CaseIterable {
        case idle, checking, current, available, downloading, waiting, installing, failed
    }
    struct Offer {
        let version = "0.2.1", build = 21, bytes = 12_345_678
        let notes: String
    }
    @Published var automatic = false
    let fraction = 0.62
    @Published var state: State = .idle
    @Published var offer: Offer?
    @Published var detail: String?
    @Published var lastChecked: Date?
    private(set) var attempts = 0
    func check() {
        attempts += 1
        state = .checking
    }
    func download() {
        attempts += 1
        state = .downloading
    }
    func closeForUpdate() {
        attempts += 1
        state = .installing
    }

    func prepare(_ value: State, english: Bool) {
        state = value
        automatic = value == .waiting || value == .downloading
        lastChecked = value == .idle ? nil : Date()
        offer = nil
        detail = nil
        if [.available, .downloading, .waiting, .installing].contains(value) {
            let note =
                english
                ? "• Browse the timeline by day and review original sources.\n• Open related project tasks.\n"
                : "• 按发生时间查看每天的事件，核对原始来源。\n• 可以直接在项目中创建关联任务。\n"
            offer = Offer(notes: String(repeating: note, count: 6))
        }
        if value == .waiting {
            detail = english ? "Save your draft and close Settings before retrying." : "请保存草稿并关闭设置，再重试安装。"
        } else if value == .failed {
            detail = english ? "The download could not be verified. Check again later." : "下载的文件未通过校验，请稍后重新检查。"
        }
    }
}

@main @MainActor enum UpdateControlChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        precondition(AppUpdater.checkFailure(ReleaseFeed.ResponseIssue.http(503),english:true).contains("503"))
        precondition(AppUpdater.checkFailure(ReleaseFeed.Failure.badSignature,english:false).contains("校验"))
        precondition(AppUpdater.checkFailure(URLError(.notConnectedToInternet),english:true).contains("offline"))
        var attempts = 0
        let fetched = try await ReleaseFeed.fetchManifest {
            attempts += 1
            if attempts == 1 {throw URLError(.networkConnectionLost)}
            return Data([1])
        }
        precondition(attempts == 2 && fetched == Data([1]))
        for error:Error in [URLError(.serverCertificateUntrusted) as Error,ReleaseFeed.ResponseIssue.http(503) as Error,
                            ReleaseFeed.Failure.badSignature as Error] {
            attempts = 0
            do {
                _ = try await ReleaseFeed.fetchManifest { attempts += 1; throw error }
                preconditionFailure("invalid reply accepted")
            } catch {precondition(attempts==1)}
        }
        print("PASS failed status diagnostics and transient check retry without TLS, signature or HTTP retry")
        let fm = FileManager.default
        let images = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        let app = JarvisStore(dataFolder: fm.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let data = UpdateUIStub.shared
        app.name = "Taylor"
        app.account = WorkAccount(signedIn: true)
        final class PermissionsFixture {
            var value = SystemPermissionSnapshot(notifications: true, disk: .denied,
                                                 calendar: false, accessibility: false)
        }
        let fixture = PermissionsFixture()
        let permissions = SystemPermissionStatus { fixture.value }
        SystemPermissionStatus.shared = permissions
        let checkNotices = DreamNotifications.shared.optedOut
        for mask in 0..<16 {
            let states = (0..<4).map { mask & (1 << $0) != 0 }
            fixture.value = .init(notifications: states[0], disk: states[1] ? .readable : .denied,
                                  calendar: states[2], accessibility: states[3])
            await permissions.refresh()
            let missing = SystemPermissionSnapshot.Item.allCases.enumerated()
                .compactMap { states[$0.offset] ? nil : $0.element }
            precondition(permissions.snapshot?.pending == missing && permissions.complete == (mask == 15))
            precondition(permissions.needsReview == (mask != 15))
        }
        let all = fixture.value
        fixture.value = .init(notifications: true, disk: .unknown, calendar: true, accessibility: true)
        await permissions.refresh()
        precondition(permissions.needsReview && permissions.snapshot?.pending == [.disk])
        let cold = SystemPermissionStatus { fixture.value }
        precondition(cold.snapshot == nil && !cold.complete)
        await cold.refresh()
        precondition(cold.needsReview)
        fixture.value = all
        await cold.refresh()
        precondition(cold.complete && !cold.needsReview)
        fixture.value = .init(notifications: true, disk: .readable, calendar: false, accessibility: true)
        await cold.refresh()
        precondition(!cold.complete && cold.snapshot?.pending == [.calendar])
        let delayed = SystemPermissionStatus {
            let sample = fixture.value
            if sample != all { try? await Task.sleep(for: .milliseconds(120)) }
            return sample
        }
        let old = Task { await delayed.refresh() }
        while !delayed.checking { await Task.yield() }
        fixture.value = all
        await delayed.refresh()
        await old.value
        precondition(delayed.complete && !delayed.checking)
        precondition(DreamNotifications.shared.optedOut == checkNotices)
        print("PASS all 16 system permission combinations, unknown disk, restart, grant, revocation, late result and mute preservation")
        func render<V: View>(_ name: String, _ content: V, width: Int, height: Int? = nil) async throws {
            let host = NSHostingView(
                rootView: content.background(DeskBackground())
                    .environmentObject(app).environment(\.locale, app.locale))
            let required = host.fittingSize
            let h = height ?? Int(ceil(required.height))
            precondition(required.width <= CGFloat(width) + 1 && h > 0 && h < 670, "Clipping " + name)
            let bounds = NSRect(x: 0, y: 0, width: width, height: h)
            let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: app.english ? .darkAqua : .aqua)
            host.sizingOptions = []
            window.contentView = host
            host.frame = bounds
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            precondition(
                host.bounds.size == bounds.size, "Unexpected " + name + " " + String(describing: host.bounds.size))
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                host.cacheDisplay(in: host.bounds, to: bitmap)
            }
            try bitmap.representation(using: .png, properties: [:])!.write(
                to: images.appendingPathComponent(name + ".png"))
            print(name, width, h)
        }

        for english in [false, true] {
            app.english = english
            let language = english ? "en-" : "zh-"
            fixture.value = .init(notifications: true, disk: .denied, calendar: false, accessibility: false)
            await permissions.refresh()
            app.firstDream = DreamSetup(stage: .deferred)
            try await render(language + "permissions-pending", PreferencePane(), width: 480)
            try await render(language + "permissions-rail", Rail().frame(width: 230, height: 586), width: 230, height: 586)
            try await render(language + "permissions-list", PermissionChecklist(applicationURL:
                URL(fileURLWithPath: "/Applications/MemoraX Work.app")).padding(26).frame(width: 562), width: 562)
            precondition(app.firstDream?.stage == .deferred && app.firstPanel == nil && permissions.needsReview)
            app.firstDream = DreamSetup(stage: .authorized, days: 30, chosenAt: Date())
            fixture.value = .init(notifications: false, disk: .denied, calendar: false, accessibility: false)
            await permissions.refresh()
            let local = MemoryStore(folder:app.home.deletingLastPathComponent().appendingPathComponent("memory"))
            try await render(language + "first-permissions",
                FirstDreamPanel(stage:.permissions,applicationURL:URL(fileURLWithPath:"/Applications/MemoraX Work.app"))
                    .environmentObject(local),width:562)
            try await render(language + "permissions-all-missing", PreferencePane(), width: 480)
            precondition(permissions.needsReview && app.firstDream?.stage == .authorized)
            fixture.value = all
            await permissions.refresh()
            try await render(language + "general", PreferencePane(), width: 480)
            precondition(permissions.complete && app.firstPanel == nil)
            for state in UpdateUIStub.State.allCases {
                data.prepare(state, english: english)
                precondition(UpdateControls.version == (state == .current ? "0.2.1" : "0.2.0"))
                let name = language + state.rawValue
                try await render(name, PreferencePane(updates: true), width: 480)
                try await render(
                    name + "-popover", UpdateControls(inSettings: false).padding(19).frame(width: 364), width: 364)
                try await render(name + "-rail", Rail().frame(width: 230, height: 586), width: 230, height: 586)
            }
        }
        precondition(data.attempts == 0, "Rendering initiated an update")
        print("Update controls passed: eight states, rail, popover and settings in both languages.")
    }
}
