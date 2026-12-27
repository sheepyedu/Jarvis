import AppKit
import SwiftUI

/// Per-window cache. Keep at most two hidden transcripts. In particular
/// a cached text view must never be reachable via tab, Find or accessibility.
@MainActor final class HomeTranscriptPool {
    final class Host: NSHostingView<AnyView> { var traits: HomeTranscriptHost.Traits? }
    private var views: [UUID: Host] = [:]
    private var recent: [UUID] = []

    func take(_ id: UUID, content: AnyView) -> Host {
        if let host = views.removeValue(forKey: id) {
            recent.removeAll { $0 == id }
            host.isHidden = false
            return host
        }
        let host = Host(rootView: content)
        host.sizingOptions = []
        return host
    }
    func park(_ host: Host, id: UUID, app: JarvisStore) {
        host.isHidden = true
        guard app.desk.chats.contains(where: { $0.id == id && $0.archivedAt == nil }),
              !app.firstRunning, app.chatID != nil else { host.removeFromSuperview(); return }
        recent.removeAll { $0 == id }
        recent.append(id)
        views[id]?.removeFromSuperview()
        views[id] = host
        if recent.count > 2 { views.removeValue(forKey: recent.removeFirst())?.removeFromSuperview() }
    }
    func prune(_ app: JarvisStore) {
        let removed = recent.filter { id in !app.desk.chats.contains { $0.id == id && $0.archivedAt == nil } }
        for id in removed { views.removeValue(forKey: id)?.removeFromSuperview() }
        recent.removeAll { removed.contains($0) }
    }
    func clear() { for view in views.values { view.removeFromSuperview() }; views.removeAll(); recent.removeAll() }
}

// The macOS 26 SDK used in remote-media compatibility builds does not
// always ship the SwiftUI macro plug-in from the current Xcode toolchain.
private enum TranscriptPoolKey: EnvironmentKey {
    static let defaultValue: HomeTranscriptPool? = nil
}
extension EnvironmentValues {
    var homeTranscripts: HomeTranscriptPool? {
        get { self[TranscriptPoolKey.self] }
        set { self[TranscriptPoolKey.self] = newValue }
    }
}

struct HomeTranscriptHost: NSViewRepresentable {
    let chat: UUID
    let pool: HomeTranscriptPool
    let app: JarvisStore
    let visible: Bool
    struct Traits:Equatable {
        let scheme: ColorScheme
        let locale: Locale
        let phase: ScenePhase
        let activity: ControlActiveState
    }
    let traits: Traits
    let content: AnyView

    final class Frame: NSView {
        weak var pool: HomeTranscriptPool?
        weak var app: JarvisStore?
        var id: UUID?
        var active = true
        override func hitTest(_ point:NSPoint) -> NSView? { active ? super.hitTest(point) : nil }
        override func accessibilityChildren() -> [Any]? { active ? super.accessibilityChildren() : [] }
        var host: HomeTranscriptPool.Host?
        override func layout() {
            super.layout()
            if host?.frame != bounds { host?.frame = bounds }
        }
        func detach() {
            guard let host, let id else { return }
            if let app { pool?.park(host, id: id, app: app) }
            self.host = nil
            self.id = nil
        }
    }
    func makeNSView(context: Context) -> Frame { Frame() }
    func updateNSView(_ frame: Frame, context: Context) {
        if visible != frame.active {
            frame.active = visible
            if visible { frame.isHidden = false }
            else {
                if let first=frame.window?.firstResponder as? NSView, first.isDescendant(of:frame) {
                    frame.window?.makeFirstResponder(nil)
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak frame] in
                    if frame?.active == false {frame?.isHidden = true}
                }
            }
        }
        guard frame.id != chat || frame.pool !== pool else {
            if frame.host?.traits != traits { frame.host?.traits = traits; frame.host?.rootView = content }
            return
        }
        frame.detach()
        let host = pool.take(chat, content: content)
        if host.traits != traits { host.rootView = content; host.traits = traits }
        frame.pool = pool
        frame.app = app
        frame.id = chat
        frame.host = host
        if !frame.bounds.isEmpty { host.frame = frame.bounds }
        if host.superview !== frame { host.removeFromSuperview(); frame.addSubview(host) }
        frame.needsLayout = true
    }
    static func dismantleNSView(_ frame: Frame, coordinator: ()) {
        frame.detach()
        for child in frame.subviews { child.removeFromSuperview() }
    }
}
