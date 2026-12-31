import SwiftUI

struct DeskKeycaps: View {
    let keys: [String]
    static let radius: CGFloat = 4
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 3) {
            ForEach(keys.indices, id: \.self) { index in
                Text(verbatim: keys[index])
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(white: dark ? 0.84 : 0.36))
                    .padding(.horizontal, 4)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Color(white: dark ? 0.19 : 0.92),
                                in: .rect(cornerRadius: Self.radius, style: .continuous))
            }
        }
        .fixedSize()
    }
}

/// Shared by the floating hint and the offline design previews.
struct DeskTooltipLabel: View {
    let title: String
    var keys: [String] = []
    private let inset: CGFloat = 6

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: title)
                .deskFont(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.leading, 4)
                .padding(.trailing, keys.isEmpty ? 4 : 0)
            if !keys.isEmpty {
                DeskKeycaps(keys: keys).environment(\.colorScheme, .dark)
            }
        }
        .frame(minHeight: 18)
        .padding(inset)
        .background(.black, in: .rect(cornerRadius: DeskKeycaps.radius + inset, style: .continuous))
        .fixedSize()
    }
}

extension View {
    @ViewBuilder func deskTooltip(_ title: String, keys: [String] = []) -> some View {
        if title.isEmpty { self }
        else { modifier(DeskTooltip(title: title, keys: keys)) }
    }
}

private struct DeskTooltip: ViewModifier {
    let title: String
    let keys: [String]
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(Text(verbatim: title))
            .onHover { hovering = $0 }
            .background {
                // Only the hovered control needs an AppKit anchor. It remains
                // mounted after a click so the hint cannot re-arm until re-entry.
                if hovering {
                    HintAnchor(label: DeskTooltipLabel(title: title, keys: keys))
                        .allowsHitTesting(false).accessibilityHidden(true).transition(.identity)
                }
            }
    }
}

private struct HintAnchor: NSViewRepresentable {
    let label: DeskTooltipLabel

    final class Anchor: NSView {
        var label = DeskTooltipLabel(title: "")
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { HintPresenter.shared.schedule(self, in: window) }
            else { HintPresenter.shared.cancel(self) }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.label = label }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { HintPresenter.shared.cancel(view) }
}

/// One non-interactive window, independent of the modal panel stack.
@MainActor private final class HintPresenter: NSObject {
    static let shared = HintPresenter()
    private weak var anchor: HintAnchor.Anchor?
    private var pending: Task<Void, Never>?
    private var events: Any?
    private var panel: NSPanel?

    func schedule(_ view: HintAnchor.Anchor, in owner: NSWindow) {
        hide()
        anchor = view
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didMoveNotification,
                     NSWindow.didResizeNotification, NSWindow.willBeginSheetNotification] {
            center.addObserver(self, selector: #selector(hide), name: name, object: owner)
        }
        center.addObserver(self, selector: #selector(hide), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(hide), name: NSApplication.didResignActiveNotification, object: nil)
        events = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                            .keyDown, .scrollWheel, .leftMouseDragged]) { [weak self] event in
            self?.hide()
            return event
        }
        pending = Task { @MainActor [weak view] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let view, view === anchor else { return }
            show(view)
        }
    }

    func cancel(_ view: HintAnchor.Anchor) {
        if anchor === view { hide() }
    }

    @objc private func hide() {
        pending?.cancel()
        pending = nil
        anchor = nil
        NotificationCenter.default.removeObserver(self)
        if let events { NSEvent.removeMonitor(events) }
        events = nil
        if let panel, panel.contentView != nil {
            panel.orderOut(nil)
            panel.contentView = nil
        }
    }

    private func show(_ view: HintAnchor.Anchor) {
        // Unclipped AppKit views can report a visibleRect as large as their window.
        let bounds = view.bounds.intersection(view.visibleRect)
        guard let owner = view.window, owner.isKeyWindow, NSApp.isActive, NSEvent.pressedMouseButtons == 0,
              !view.isHiddenOrHasHiddenAncestor, bounds.contains(view.convert(owner.mouseLocationOutsideOfEventStream, from: nil)),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? owner.screen
        else { hide(); return }

        let target = owner.convertToScreen(view.convert(bounds, to: nil))
        let host = NSHostingView(rootView: view.label.deskTypography())
        let size = host.fittingSize
        let available = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let x = min(max(available.minX, target.midX - size.width / 2), available.maxX - size.width)
        let below = target.minY - 6 - size.height
        let y = below >= available.minY ? below : target.maxY + 6
        let frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)

        let hint = panel ?? makePanel()
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        hint.setFrame(frame, display: false)
        hint.contentView = host
        hint.orderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let hint = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hint.isReleasedWhenClosed = false
        hint.isOpaque = false
        hint.backgroundColor = .clear
        hint.hasShadow = false
        hint.ignoresMouseEvents = true
        hint.hidesOnDeactivate = true
        hint.isExcludedFromWindowsMenu = true
        hint.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
        hint.animationBehavior = .none
        hint.level = .popUpMenu
        panel = hint
        return hint
    }
}
