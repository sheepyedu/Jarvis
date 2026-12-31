import AppKit
import SwiftUI

/// Each presenter owns exactly one child. The parent and any sheets above it
/// keep their own dismiss actions, even when an inner editor closes its owner.
struct DeskDismiss {
    let action: () -> Void
    func callAsFunction() { action() }
}

private enum DeskDismissKey: EnvironmentKey {
    static let defaultValue: DeskDismiss? = nil
}

extension EnvironmentValues {
    var deskDismiss: DeskDismiss {
        get {
            if let action = self[DeskDismissKey.self] { return action }
            let native = dismiss
            return DeskDismiss { native() }
        }
        set { self[DeskDismissKey.self] = newValue }
    }
}

extension View {
    /// Attach once per window, including detached file previews.
    func deskPanelHost() -> some View {
        modifier(DeskPanelHost())
            .disclosureGroupStyle(DeskDisclosureStyle())
            .progressViewStyle(DeskProgressStyle())
    }

    func deskSheet<Panel: View>(
        isPresented: Binding<Bool>, fitsOwner: Bool = false, dismissOnBackdrop: Bool = false, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        background {
            if isPresented.wrappedValue {
                DeskPanelAnchor(edge: nil, fitsOwner: fitsOwner, dismissOnBackdrop: dismissOnBackdrop, content: content(), close: {
                    if isPresented.wrappedValue { isPresented.wrappedValue = false }
                }, didClose: onDismiss)
                .transition(.identity)
            }
        }
    }

    func deskSheet<Item: Identifiable, Panel: View>(
        item: Binding<Item?>, fitsOwner: Bool = false, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Panel
    ) -> some View {
        background {
            if let value = item.wrappedValue {
                DeskPanelAnchor(edge: nil, fitsOwner: fitsOwner, content: content(value), close: {
                    if item.wrappedValue?.id == value.id { item.wrappedValue = nil }
                }, didClose: onDismiss)
                .id(value.id).transition(.identity)
            }
        }
    }

    func deskMenuPanel<Panel: View>(
        isPresented: Binding<Bool>, point: CGPoint? = nil, @ViewBuilder content: () -> Panel
    ) -> some View {
        background {
            if isPresented.wrappedValue {
                DeskPanelAnchor(edge: .top, dismissOnBackdrop: true, content: content(), close: {
                    isPresented.wrappedValue = false
                }, didClose: nil, isMenu: true, menuPoint: point)
                .transition(.identity)
            }
        }
    }

    func deskPopover<Panel: View>(
        isPresented: Binding<Bool>, arrowEdge: Edge? = nil,
        @ViewBuilder content: @escaping () -> Panel
    ) -> some View {
        background {
            if isPresented.wrappedValue {
                DeskPanelAnchor(edge: arrowEdge ?? .top, dismissOnBackdrop: true, content: content(), close: {
                    if isPresented.wrappedValue { isPresented.wrappedValue = false }
                }, didClose: nil)
                .transition(.identity)
            }
        }
    }
}

/// Draw the hairlines inward so they don't affect layout or hit targets.
enum DeskSurfaceStyle {
    static let windowRadius: CGFloat = 15
    static let contentInset: CGFloat = 20
    static let closeInset: CGFloat = 12
    static let footerInset: CGFloat = 12
    static let titleBarHeight = ToolGlyph.side + 2 * closeInset

    /// Match the top of the visible text to the leading margin. The surrounding
    /// row also reserves space for taller controls. Artwork uses the full inset.
    static func titledInsets(rowHeight: CGFloat = ToolGlyph.side, content: CGFloat = contentInset) -> EdgeInsets {
        let titleInkHeight: CGFloat = 18
        let top = max(0, content - max(0, rowHeight - titleInkHeight) / 2)
        return EdgeInsets(top: top, leading: content, bottom: content, trailing: content)
    }

    static func headerInsets(leading: CGFloat = contentInset) -> EdgeInsets {
        EdgeInsets(top: titledInsets(content: leading).top, leading: leading, bottom: closeInset, trailing: closeInset)
    }

    /// The footer buttons and panel share the centers of their lower corners.
    static let radius = footerInset + DeskActionStyle.iconRadius
    static let shadowRadius: CGFloat = 14
    static let shadowOffset: CGFloat = 4

    static func outline(radius: CGFloat = Self.radius, inset: CGFloat = 0) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: max(0, radius - inset), style: .continuous)
    }
}

/// Reserve space in the header. The panel draws the control at its own corner
/// so wrapping a heading or changing its icon cannot move the hit target.
struct DeskPanelClose: View {
    private let title: String
    private let shortcut: KeyboardShortcut?
    private let action: () -> Void

    init(_ title: String, shortcut: KeyboardShortcut? = .cancelAction, action: @escaping () -> Void) {
        self.title = title
        self.shortcut = shortcut
        self.action = action
    }

    var body: some View {
        Color.clear.frame(width: ToolGlyph.side, height: ToolGlyph.side)
            .allowsHitTesting(false).accessibilityHidden(true)
            .preference(key: PanelCloseKey.self, value: self)
    }

    fileprivate var button: some View {
        ToolGlyph("xmark", title, action: action)
            .accessibilityIdentifier("desk.panel.close")
            #if JARVIS_TODO_WINDOW_TEST
            .windowTarget("panel-close")
            #endif
            .keyboardShortcut(shortcut)
            .onExitCommand(perform: shortcut == .defaultAction ? action : nil)
    }
}

private struct PanelCloseKey: PreferenceKey {
    typealias Value = DeskPanelClose?
    static var defaultValue: Value { nil }
    static func reduce(value: inout Value, nextValue: () -> Value) {
        value = value ?? nextValue()
    }
}

extension View {
    func deskPanelCloseLayer() -> some View {
        overlayPreferenceValue(PanelCloseKey.self) { close in
            if let close {
                close.button
                    .padding([.top, .trailing], DeskSurfaceStyle.closeInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        // The UI Kit's example panel owns its close action independently.
        .transformPreference(PanelCloseKey.self) { $0 = nil }
    }
}

struct DeskPanelCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = DeskSurfaceStyle.outline()
        let dark = scheme == .dark
        let strong = contrast == .increased
        let outside = Color.black.opacity(dark ? (strong ? 1 : 0.78) : (strong ? 0.58 : 0.36))
        let inside = Color.white.opacity(dark ? (strong ? 0.30 : 0.16) : 0.78)
        content
            // One opaque backing clipped with the content. A second material
            // under the opaque preferences page showed through at the corners.
            .background(DeskPalette.content(scheme))
            .deskPanelCloseLayer()
            .deskMeasurementLayer()
            .clipShape(shape)
            .overlay {
                ZStack {
                    shape.strokeBorder(outside, lineWidth: 1)
                    shape.inset(by: 1).strokeBorder(inside, lineWidth: 1)
                }.allowsHitTesting(false)
            }
            .contentShape(shape)
            .shadow(color: Color.black.opacity(dark ? 0.19 : 0.09),
                    radius: DeskSurfaceStyle.shadowRadius, y: DeskSurfaceStyle.shadowOffset)
    }
}

/// Size the panel from its own ideal dimensions. A compact screen can scroll
/// oversized forms without shrinking their text, buttons or input targets.
struct DeskPanelPlacement: Layout {
    let anchor: CGRect
    let edge: Edge?
    var isMenu = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let ideal = card.sizeThatFits(.unspecified)
        let size = CGSize(width: min(ideal.width, bounds.width), height: min(ideal.height, bounds.height))
        let available = ProposedViewSize(size)
        var x = bounds.midX - size.width / 2
        var y = bounds.midY - size.height / 2
        if let edge {
            if isMenu {
                if edge == .leading {
                    let offset = DeskMenuMetrics.inset - DeskMenuMetrics.overlap
                    let right = anchor.maxX + offset
                    let left = anchor.minX - offset - size.width
                    x = right + size.width <= bounds.maxX || (left < bounds.minX && anchor.midX < bounds.midX)
                        ? right : left
                    y = anchor.minY - DeskMenuMetrics.inset
                } else {
                    let context = anchor.size == .zero
                    let gap: CGFloat = context ? 0 : 4
                    let alignRight = context ? anchor.minX + size.width > bounds.maxX : anchor.midX > bounds.midX
                    x = alignRight ? anchor.maxX - size.width : anchor.minX
                    let below = anchor.maxY + gap
                    let above = anchor.minY - gap - size.height
                    y = below + size.height > bounds.maxY && anchor.midY > bounds.midY ? above : below
                }
            } else if edge == .leading || edge == .trailing {
                let right = anchor.maxX + 7, left = anchor.minX - size.width - 7
                x = (edge == .trailing || right + size.width > bounds.maxX) && left >= bounds.minX ? left : right
                y = anchor.midY - size.height / 2
            } else {
                let below = anchor.maxY + 7, above = anchor.minY - 7 - size.height
                x = anchor.midX - size.width / 2
                y = (edge == .bottom || below + size.height > bounds.maxY) && above >= bounds.minY ? above : below
            }
            x = min(max(x, bounds.minX), bounds.maxX - size.width)
            y = min(max(y, bounds.minY), bounds.maxY - size.height)
        }
        card.place(at: CGPoint(x: x.rounded(), y: y.rounded()), anchor: .topLeading, proposal: available)
    }
}

// The rectangular, borderless NSPanel must stay transparent outside the card.
// Draw each backdrop in the surface it darkens. AppKit clips the desktop itself,
// including its title bar, resizing corners and full-screen transitions.
@MainActor @Observable final class DeskDimming {
    let parent: DeskDimming?
    private var depth = 0
    var isBlocking: Bool { depth > 0 }

    func opacity(in scheme: ColorScheme) -> Double {
        1 - pow(scheme == .dark ? 0.62 : 0.76, Double(depth))
    }

    init(parent: DeskDimming? = nil) { self.parent = parent }

    // Count overlapping presentations so a rapid close/reopen cannot clear
    // the new backdrop when an earlier sheet finishes dismissing.
    func adjust(by delta: Int) {
        depth += delta
        parent?.adjust(by: delta)
    }
}

extension EnvironmentValues {
    @Entry var deskDimming: DeskDimming?
}

private struct DeskPanelHost: ViewModifier {
    @State private var dimming = DeskDimming()

    func body(content: Content) -> some View {
        content
            .deskMeasurementLayer(includesTitleBar: true)
            .environment(\.deskDimming, dimming)
            .overlay { DeskBackdrop(dimming: dimming, card: false).ignoresSafeArea() }
    }
}

/// Only this overlay observes depth. The desktop and editors keep their state.
private struct DeskBackdrop: View {
    let dimming: DeskDimming
    let card: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if card { DeskSurfaceStyle.outline().fill(.black) }
            else { Color.black }
        }
        .opacity(dimming.opacity(in: scheme))
        .contentShape(Rectangle())
        .allowsHitTesting(dimming.isBlocking)
        .accessibilityHidden(true)
    }
}

/// Keep the real scroll views and field editors at their final size. Animating
/// the SwiftUI scale of an NSScrollView changes its clip offset while opening.
private final class DeskSheetSurface: NSView {
    private let card: NSView

    init(card: NSView) {
        self.card = card
        super.init(frame: card.frame)
        wantsLayer = true
        card.frame = bounds
        card.autoresizingMask = [.width, .height]
        card.wantsLayer = true
        addSubview(card)
    }

    required init?(coder: NSCoder) { nil }

    func enter(over backdrop: DeskDimming?) {
        let duration = 0.22
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(animate ? .easeInOut(duration: duration) : nil) {
            backdrop?.adjust(by: 1)
        }
        guard animate, let surface = card.layer else { return }
        let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.65, 0.3, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration

        // Keep AppKit's anchor intact. Scale about the card's center and
        // settle upward by 12 points, as in the Work import dialog.
        let scale: CGFloat = 0.965
        let x = (0.5 - surface.anchorPoint.x) * surface.bounds.width * (1 - scale)
        let y = (0.5 - surface.anchorPoint.y) * surface.bounds.height * (1 - scale)
        let offset: CGFloat = surface.superlayer?.isGeometryFlipped == true ? 12 : -12
        var start = CATransform3DMakeScale(scale, scale, 1)
        start.m41 = x
        start.m42 = y + offset
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = NSValue(caTransform3D: start)
        move.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        move.duration = duration
        move.timingFunction = ease
        fade.timingFunction = ease
        surface.add(fade, forKey: "desk.fade")
        surface.add(move, forKey: "desk.enter")
    }
}

private struct DeskPanelLayer: View {
    let content: AnyView
    let anchor: CGRect
    let edge: Edge?
    let dismiss: DeskDismiss
    let dismissOnBackdrop: Bool
    let isMenu: Bool
    let scheme: ColorScheme
    let dimming: DeskDimming
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false

    var body: some View {
        let visible = edge == nil || appeared || reduced
        ZStack {
            // The sheet backdrop fades independently underneath this hit target.
            let shade = Color.clear
                .contentShape(Rectangle()).accessibilityHidden(true)
            if dismissOnBackdrop {
                Button { dismiss() } label: { shade }
                    .buttonStyle(.plain).focusable(false).accessibilityHidden(true)
            } else {
                shade
            }
            if isMenu {
                DeskMenuSurface(anchor: anchor, content: content)
            } else {
                DeskPanelPlacement(anchor: anchor, edge: edge) {
                    DeskPanelCard { content }
                    .overlay { DeskBackdrop(dimming: dimming, card: true) }
                    .animation(reduced ? nil : .timingCurve(0.2, 0.65, 0.3, 1, duration: 0.22)) { layer in
                        layer.scaleEffect(visible ? 1 : 0.965, anchor: .center)
                            .opacity(visible ? 1 : 0)
                    }
                }
                .padding(10)
            }
        }
        .onAppear { if edge != nil && !isMenu { appeared = true } }
        .ignoresSafeArea()
        .environment(\.deskDismiss, dismiss)
        .environment(\.colorScheme, scheme)
        .accessibilityAddTraits(.isModal)
    }
}

/// A transparent child window isolates keyboard shortcuts and field editors
/// from the underlying transcript. Its frame comes only from the owner window.
final class DeskPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    var dismissPopover: (() -> Void)?
    fileprivate var fadingOut = false
    private var shield: Any?

    /// AppKit can deliver a click through a transparent pixel of the child
    /// window straight to the owner, bypassing the popover's tap gesture.
    /// Block that route too, including native views and the dismissal fade.
    fileprivate func shieldOwner() {
        shield = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .magnify, .rotate, .swipe, .mouseMoved
        ]) { [weak self] event in
            guard let self, let owner = self.parent, event.window === owner,
                  owner.presentedDeskPanel === self else { return event }
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                var top = self
                while let child = top.presentedDeskPanel { top = child }
                if !top.fadingOut { top.dismissPopover?() }
            default: break
            }
            return nil
        }
    }

    fileprivate func stopShielding() {
        if let shield { NSEvent.removeMonitor(shield) }
        shield = nil
    }

    override func sendEvent(_ event: NSEvent) {
        // Keep the window in front while it fades without firing another action.
        if !fadingOut { super.sendEvent(event) }
    }

    override func cancelOperation(_ sender: Any?) {
        if let dismissPopover { dismissPopover() }
        else { super.cancelOperation(sender) }
    }
}

extension NSWindow {
    var presentedDeskPanel: DeskPanelWindow? {
        childWindows?.compactMap { $0 as? DeskPanelWindow }.last
    }
}

private struct DeskPanelAnchor<Panel: View>: NSViewRepresentable {
    let edge: Edge?
    var fitsOwner = false
    var dismissOnBackdrop = false
    let content: Panel
    let close: () -> Void
    let didClose: (() -> Void)?
    var isMenu = false
    var menuPoint: CGPoint?

    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> DeskPanelSource {
        DeskPanelSource(parentDimming: context.environment.deskDimming)
    }

    func updateNSView(_ view: DeskPanelSource, context: Context) {
        // Carry the originating scene's models, language and appearance across
        // hosting roots. Reset local list/button styling at the panel boundary.
        let environment = context.environment
        let root = content
            .disclosureGroupStyle(DeskDisclosureStyle())
            .progressViewStyle(DeskProgressStyle())
            .lineLimit(nil).buttonStyle(QuietPill(compact: true)).controlSize(.regular)
            .environment(\.deskGroupedActions, false)
            .environment(\.deskDismiss, DeskDismiss { [weak view] in view?.requestClose() })
            .environment(\.deskDimming, view.dimming)
            .environment(\.isEnabled, true)
            .environment(\.self, environment)
        view.menuPoint = menuPoint
        // Adaptive panels own their scrollable content so their header and
        // actions stay fixed. Only fixed-size forms need an outer viewport.
        let body: AnyView
        if isMenu || fitsOwner {
            body = AnyView(root)
        } else {
            body = AnyView(DeskScrollView([.horizontal, .vertical]) { root.fixedSize() }
                .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical]))
        }
        view.update(content: body, edge: edge, dismissOnBackdrop: dismissOnBackdrop,
                    close: close, didClose: didClose, isMenu: isMenu, scheme: scheme)
    }

    static func dismantleNSView(_ view: DeskPanelSource, coordinator: ()) {
        view.detach()
    }
}

@MainActor private final class DeskPanelSource: NSView {
    let dimming: DeskDimming
    var menuPoint: CGPoint?
    private var windowPanel: DeskPanelWindow?
    private var host: NSHostingView<DeskPanelLayer>?
    private var content: AnyView?
    private var edge: Edge?
    private var dismissOnBackdrop = false
    private var close: (() -> Void)?
    private var didClose: (() -> Void)?
    private var needsAnchorLayout = false
    private var queued = false
    private var detached = false
    private var dismissing = false
    private var isMenu = false
    private var scheme: ColorScheme = .light

    init(parentDimming: DeskDimming?) {
        dimming = DeskDimming(parent: parentDimming)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        schedule()
    }

    func update(content: AnyView, edge: Edge?, dismissOnBackdrop: Bool, close: @escaping () -> Void,
                didClose: (() -> Void)?, isMenu: Bool, scheme: ColorScheme) {
        self.scheme = scheme
        self.isMenu = isMenu
        self.content = content
        self.edge = edge
        self.dismissOnBackdrop = dismissOnBackdrop
        self.close = close
        self.didClose = didClose
        schedule()
    }

    @objc private func ownerResized() {
        // SwiftUI can move the source button one layout pass after NSWindow
        // reports its new size. Resolve only the parent and only on resize.
        needsAnchorLayout = edge != nil
        schedule()
    }

    // Never order a window or alter constraints while SwiftUI is updating an
    // NSViewRepresentable. A rapid show/hide can cancel the pending mount.
    @objc private func schedule() {
        guard !queued, !detached else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            queued = false
            if needsAnchorLayout && !detached {
                needsAnchorLayout = false
                window?.contentView?.layoutSubtreeIfNeeded()
            }
            guard !detached, !dismissing, let content, let owner = window else { return }
            present(content, in: owner)
        }
    }

    @objc func requestClose() {
        guard !detached, !dismissing else { return }
        dismissing = true
        close?()
    }

    private func present(_ content: AnyView, in owner: NSWindow) {
        guard let parent = owner.contentView else { return }
        let frame = owner.convertToScreen(parent.convert(parent.bounds, to: nil))
        guard frame.width > 0, frame.height > 0 else { return }
        let rect = owner.convertToScreen(convert(bounds, to: nil))
        var target = CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY,
                            width: rect.width, height: rect.height)
        if let menuPoint {
            target = CGRect(x: target.minX + menuPoint.x, y: target.minY + menuPoint.y, width: 0, height: 0)
        }
        let dismiss = DeskDismiss { [weak self] in self?.requestClose() }
        let layer = DeskPanelLayer(content: content, anchor: target, edge: edge, dismiss: dismiss,
                                   dismissOnBackdrop: dismissOnBackdrop, isMenu: isMenu, scheme: scheme, dimming: dimming)
        // A detached hosting root doesn't inherit changes to preferredColorScheme.
        // Refresh both AppKit and SwiftUI in place, keeping the current editor alive.
        let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
        if let panel = windowPanel, let host {
            if panel.appearance?.name != appearance { panel.appearance = NSAppearance(named: appearance) }
            panel.dismissPopover = dismissOnBackdrop ? dismiss.action : nil
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            host.rootView = layer
            return
        }

        let panel = DeskPanelWindow(contentRect: frame, styleMask: [.borderless],
                                    backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.isMovable = false
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: appearance)
        if dismissOnBackdrop { panel.dismissPopover = dismiss.action }
        let hosted = NSHostingView(rootView: layer)
        hosted.sizingOptions = []
        hosted.frame = CGRect(origin: .zero, size: frame.size)
        let sheet = edge == nil ? DeskSheetSurface(card: hosted) : nil
        panel.contentView = sheet ?? hosted
        host = hosted
        windowPanel = panel
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(ownerResized), name: NSWindow.didResizeNotification, object: owner)
        if edge != nil {
            postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(schedule), name: NSView.frameDidChangeNotification, object: self)
        }
        center.addObserver(self, selector: #selector(detach), name: NSWindow.willCloseNotification, object: owner)
        panel.alphaValue = owner.alphaValue
        // Install the animations in the same transaction as the first visible
        // frame. Subsequent theme, layout and model updates reuse the host.
        sheet?.layoutSubtreeIfNeeded()
        sheet?.enter(over: dimming.parent)
        owner.addChildWindow(panel, ordered: .above)
        // Menus already intercept outside events in DeskMenuEvents.
        if !isMenu { panel.shieldOwner() }
        if owner.isKeyWindow && NSApp.isActive { panel.makeKeyAndOrderFront(nil) }
        if isMenu {
            DeskMenuEvents.shared.opened(panel)
            center.addObserver(self, selector: #selector(requestClose), name: NSWindow.didResignKeyNotification, object: panel)
            center.addObserver(self, selector: #selector(requestClose), name: NSApplication.didResignActiveNotification, object: nil)
        }
    }

    @objc func detach() {
        guard !detached else { return }
        detached = true
        NotificationCenter.default.removeObserver(self)
        content = nil
        close = nil
        guard let panel = windowPanel else { return }
        if isMenu { DeskMenuEvents.shared.closed(panel) }
        let callback = didClose
        didClose = nil
        windowPanel = nil
        host = nil
        let wasSheet = edge == nil
        let backdrop = wasSheet ? dimming.parent : nil
        DispatchQueue.main.async {
            let finish = {
                let owner = panel.parent
                let restore = panel.isKeyWindow
                panel.stopShielding()
                owner?.removeChildWindow(panel)
                panel.orderOut(nil)
                panel.contentView = nil
                if restore, let owner, owner.isVisible, owner.attachedSheet == nil {
                    // A replacement panel can already be attached in this run loop.
                    (owner.presentedDeskPanel ?? owner).makeKey()
                }
                callback?()
            }
            // Fade the owner backdrop and card together. Skip replacements,
            // closing window hierarchies and popovers, which have no dimming layer.
            guard wasSheet, panel.isVisible, panel.parent?.isVisible == true,
                  panel.parent?.presentedDeskPanel === panel, panel.presentedDeskPanel == nil,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                  let surface = panel.contentView else {
                backdrop?.adjust(by: -1)
                finish()
                return
            }
            panel.fadingOut = true
            withAnimation(.easeOut(duration: 0.18)) { backdrop?.adjust(by: -1) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                surface.animator().alphaValue = 0
            } completionHandler: {
                finish()
            }
        }
    }
}
