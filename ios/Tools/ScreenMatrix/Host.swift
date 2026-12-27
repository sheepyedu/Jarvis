// Standalone simulator-only SwiftUI render harness. Never a production app target.
#if targetEnvironment(simulator)
import SwiftUI
import JarvisMobileCore

@main
struct ScreenMatrixHost: App {
    @State private var app: MobileAppStore?
    @State private var size: DynamicTypeSize = .large
    @State private var key = ""
    private let directory = URL.documentsDirectory
    var body: some Scene {
        WindowGroup {
            ZStack {
                if let app {
                    RootTabView()
                        .id(key)
                        .environment(app)
                        .environment(\.dynamicTypeSize, size)
                        .environment(\.locale, Locale(identifier: app.english ? "en_US" : "zh_Hans_CN"))
                        .preferredColorScheme(app.appearance.scheme)
                        .tint(app.accent)
                } else { Color.clear }
            }
            .transaction { $0.disablesAnimations = true }
            .task { await run() }
        }
    }

    // Read only this test host's public UIKit objects. Never select a tab or send input.
    private func visibleTabBar(in view: UIView) -> UITabBar? {
        guard !view.isHidden, view.alpha > 0.1 else { return nil }
        if let bar = view as? UITabBar, let window = bar.window,
           bar.bounds.height > 0, window.bounds.intersects(bar.convert(bar.bounds, to: window)) {
            return bar
        }
        for child in view.subviews {
            if let bar = visibleTabBar(in: child) { return bar }
        }
        return nil
    }

    private func tabEvidence() -> [String: String] {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows where window.isKeyWindow {
            if let bar = visibleTabBar(in: window) {
                return ["nativeBar": "UITabBar", "barSelection": bar.selectedItem?.title ?? "-",
                        "barTitles": (bar.items ?? []).map { $0.title ?? "-" }.joined(separator: "|"),
                        "barHeight": String(Int(bar.bounds.height.rounded()))]
            }
        }
        return ["nativeBar": "-"]
    }

    private func run() async {
        let args = CommandLine.arguments
        guard let start = args.firstIndex(of: "--matrix"), args.count > start + 2 else { return }
        let batch = args[start + 1]
        let ready = directory.appending(path: batch + "-ready")
        let captured = directory.appending(path: batch + "-captured")
        while UIApplication.shared.applicationState != .active {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        for token in args.dropFirst(start + 2) {
            if Task.isCancelled { return }
            let row = token.components(separatedBy: "_")
            guard row.count == 5 else { return }
            let route = row[1]
            let store = MobileAppStore(arguments: ["ScreenMatrix", "--demo", "--ui-route", route,
                                                    "--locale", row[2], "--color-scheme", row[3]])
            precondition(store.demo && store.mac == nil && store.transport is LoopbackTransport)
            switch route {
            case "panel-history": store.panel = .history
            case "panel-hosts-empty": store.tab = .settings; store.panel = .hosts
            case "panel-hosts":
                store.tab = .settings
                // The chooser is normally opened after pairing. Render two wholly synthetic rows.
                store.macs = ["Studio Mac", "Travel Mac"].map { name in
                    SavedMac(id: UUID().uuidString,
                             host: MobileHost(relay: URL(string: "https://relay.invalid"), lan: nil,
                                              ik: Data(repeating: 1, count: 32),
                                              pk: Data(repeating: 2, count: 32), name: name))
                }
                store.panel = .hosts
            case "panel-pair": store.tab = .settings; store.panel = .pairing
            case "panel-confirm":
                // A synthetic invitation only. This harness never presses the connect button.
                store.invitation = try! PairingURI(
                    relay: URL(string: "https://relay.invalid"),
                    pk: Data(repeating: 1, count: 32), ik: Data(repeating: 2, count: 32),
                    code: Data(repeating: 3, count: 32), exp: Int64(Date.now.timeIntervalSince1970)+120,
                    name: "Demo Mac")
                store.onboarding = 1
            case "editor-memory", "editor-new-memory", "memory-search", "memory-projects": store.tab = .memory
            case "editor-todo": store.desk = .tasks
            case "alert-push": store.simulatePush()
            default: break
            }
            await store.start()
            if Task.isCancelled { return }
            size = row[4] == "XL" ? .xxLarge : row[4] == "S" ? .small : .large
            // SwiftUI's sheet has its own presentation host. Match its scene trait too.
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                scene.traitOverrides.preferredContentSizeCategory =
                    row[4] == "XL" ? .extraExtraLarge : row[4] == "S" ? .small : .large
            }
            key = row[0]
            app = store
            let slow = route.contains("voice") || route.hasPrefix("editor-") || route.hasPrefix("alert-")
            try? await Task.sleep(for: .milliseconds(slow ? 980 : store.panel == nil ? 430 : 640))
            var state: [String: String] = [
                "id": key, "route": route, "locale": store.english ? "en" : "zh",
                "scheme": store.appearance.rawValue, "tab": store.tab.rawValue, "desk": store.desk.rawValue,
                "panel": store.panel?.rawValue ?? "-", "tour": store.tour.map(String.init) ?? "-",
                "onboarding": store.onboarding.map(String.init) ?? "-", "size": row[4],
                "pending": String(store.queue.pending.count), "conflicts": String(store.conflicts.count),
                "held": String(store.held.count), "demo": String(store.demo),
                "push": String(store.pushPreview != nil), "invitation": String(store.invitation != nil)
            ]
            state.merge(tabEvidence()) { _, latest in latest }
            try! JSONEncoder().encode(state).write(to: ready, options: .atomic)
            for _ in 0..<1200 {
                if (try? String(contentsOf: captured, encoding: .utf8)) == key { break }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard (try? String(contentsOf: captured, encoding: .utf8)) == key else { return }
            let showing = store.panel != nil || store.pushPreview != nil || route.hasPrefix("editor-")
            store.pushPreview = nil
            store.panel = nil
            store.voice?.stop()
            if showing { try? await Task.sleep(for: .milliseconds(390)) }
            app = nil
            try? await Task.sleep(for: .milliseconds(70))
        }
    }
}
#endif
