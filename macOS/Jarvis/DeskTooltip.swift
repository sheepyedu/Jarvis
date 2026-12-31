import SwiftUI

struct DeskKeycaps: View {
    enum Style { case compact, shortcut }
    let keys: [String]
    var style: Style = .compact
    static let radius: CGFloat = 4
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: style == .shortcut ? 4 : 3) {
            ForEach(keys.indices, id: \.self) { index in
                let key = Text(verbatim: keys[index])
                if style == .shortcut {
                    key.font(.system(size: 12, weight: .medium, design: .rounded))
                        .padding(.horizontal, 5).frame(minWidth: 23, minHeight: 22)
                        .background(.primary.opacity(0.065), in: .rect(cornerRadius: 6, style: .continuous))
                } else {
                    key.font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(white: dark ? 0.84 : 0.36))
                        .padding(.horizontal, 4)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Color(white: dark ? 0.19 : 0.92),
                                    in: .rect(cornerRadius: Self.radius, style: .continuous))
                }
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

    @ViewBuilder func deskAttachmentHint(_ hint: String, folder: Bool) -> some View {
        if folder {
            modifier(DeskTooltip(title: hint, keys: [], copyPath: true))
                .accessibilityHint(Text(verbatim: hint))
        } else {
            help(hint)
        }
    }
}

private struct FolderPathLabel: View {
    let path: String
    let available: CGSize
    @Environment(\.deskTypeface) private var faces
    @State private var copied = false

    var body: some View {
        let inset: CGFloat = 6, gap: CGFloat = 8, side: CGFloat = 26, leading: CGFloat = 4
        // Set the text width before the host measures its height. An unconstrained
        // ViewThatFits otherwise reports a single line even when the path wraps.
        let font = faces.font(for: .systemFont(ofSize: 12, weight: .medium))
        let ideal = ceil((path as NSString).size(withAttributes: [.font: font]).width) + 1
        let limit = min(520, available.width) - inset * 2 - gap - side - leading
        HStack(spacing: gap) {
            let text = Text(verbatim: path)
                .font(Font(font))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: min(ideal, limit), alignment: .leading)
            ViewThatFits(in: .vertical) {
                text
                ScrollView(.vertical) { text }
            }
            .padding(.leading, leading)
            Button {
                let board = NSPasteboard.general
                board.clearContents()
                copied = board.setString(path, forType: .string)
            } label: {
                Image(deskIcon: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(DeskActionStyle(iconSize: side))
            .accessibilityIdentifier("chat.folder.copyPath")
            .accessibilityLabel(copied ? JarvisLanguage.text("已复制", "Copied") : JarvisLanguage.text("复制路径", "Copy path"))
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.4))
                if !Task.isCancelled { copied = false }
            }
        }
        .foregroundStyle(.white)
        .padding(inset)
        .frame(maxHeight: available.height)
        .background(.black, in: .rect(cornerRadius: DeskKeycaps.radius + inset, style: .continuous))
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}

private struct DeskTooltip: ViewModifier {
    let title: String
    let keys: [String]
    var copyPath = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(Text(verbatim: title))
            .onHover { hovering = $0 }
            .background {
                // Only the folder keeps its anchor while the pointer travels to Copy.
                if hovering || copyPath {
                    HintAnchor(label: DeskTooltipLabel(title: title, keys: keys), copyPath: copyPath, hovering: hovering)
                        .allowsHitTesting(false).accessibilityHidden(true).transition(.identity)
                }
            }
    }
}

private struct HintAnchor: NSViewRepresentable {
    let label: DeskTooltipLabel
    let copyPath: Bool
    let hovering: Bool

    final class Anchor: NSView {
        var label = DeskTooltipLabel(title: "")
        var copyPath = false
        var hovering = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, hovering { HintPresenter.shared.schedule(self, in: window) }
            else { HintPresenter.shared.cancel(self) }
        }
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.hovering = hovering
        view.copyPath = copyPath
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) {
        view.label = label
        guard view.hovering != hovering else { return }
        view.hovering = hovering
        guard let window = view.window else { return }
        if hovering { HintPresenter.shared.schedule(view, in: window) }
        else { HintPresenter.shared.leave(view) }
    }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { HintPresenter.shared.cancel(view) }
}

/// One nonactivating window, independent of the modal panel stack.
@MainActor private final class HintPresenter: NSObject {
    private final class HintPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    static let shared = HintPresenter()
    private weak var anchor: HintAnchor.Anchor?
    private var pending: Task<Void, Never>?
    private var events: Any?
    private var panel: NSPanel?
    private var overPanel = false

    func schedule(_ view: HintAnchor.Anchor, in owner: NSWindow) {
        if anchor === view, panel?.isVisible == true {
            pending?.cancel()
            return
        }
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
            if let panel = self?.panel, event.window === panel, !panel.ignoresMouseEvents { return event }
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

    // Allow crossing the 6 pt gap in either direction without losing the copy button.
    func leave(_ view: HintAnchor.Anchor) {
        guard anchor === view, !view.hovering, !overPanel else { return }
        guard panel?.isVisible == true else { hide(); return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(240))
            if !Task.isCancelled { hide() }
        }
    }

    @objc private func hide() {
        pending?.cancel()
        pending = nil
        anchor = nil
        overPanel = false
        NotificationCenter.default.removeObserver(self)
        if let events { NSEvent.removeMonitor(events) }
        events = nil
        if let panel, panel.contentView != nil {
            panel.orderOut(nil)
            panel.contentView = nil
        }
    }

    @ViewBuilder private func label(for view: HintAnchor.Anchor, available: CGSize) -> some View {
        if view.copyPath {
            FolderPathLabel(path: view.label.title, available: available)
                .onHover { [weak self, weak view] inside in
                    guard let self, let view, anchor === view else { return }
                    overPanel = inside
                    if inside { pending?.cancel() } else { leave(view) }
                }
        } else {
            view.label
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
        let area = view.copyPath ? screen.visibleFrame.intersection(owner.frame) : screen.visibleFrame
        let available = area.insetBy(dx: 6, dy: 6)
        let height = max(available.maxY - target.maxY, target.minY - available.minY) - 6
        if view.copyPath && (available.width < 80 || height < 38) { hide(); return }
        let space = CGSize(width: available.width, height: height)
        let host = NSHostingView(rootView: label(for: view, available: space).deskTypography())
        let size = host.fittingSize
        let x = min(max(available.minX, target.midX - size.width / 2), available.maxX - size.width)
        let below = target.minY - 6 - size.height
        let y = below >= available.minY ? below : target.maxY + 6
        let frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)

        let hint = panel ?? makePanel()
        hint.ignoresMouseEvents = !view.copyPath
        hint.acceptsMouseMovedEvents = view.copyPath
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        hint.setFrame(frame, display: false)
        hint.contentView = host
        hint.orderFront(nil)
    }

    private func makePanel() -> NSPanel {
        let hint = HintPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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
