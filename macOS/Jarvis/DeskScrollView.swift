import SwiftUI

extension View {
    // A full page scrolls all the way to the panel's clipped outer edge.
    // The bottom inset only becomes visible after the last row.
    func deskPageScrollGutters(_ width: CGFloat = DeskInsets.side) -> some View {
        deskScrollGutters(width)
            .contentMargins(.bottom, DeskInsets.bottom, for: .scrollContent)
    }

    // Extend the viewport into its parent's gutters, not the width of its rows.
    func deskScrollGutters(_ width: CGFloat = DeskInsets.side) -> some View {
        contentMargins(.horizontal, width, for: .scrollContent)
            .padding(.horizontal, -width)
    }
}

// A transcript already has a position binding for following the latest reply.
private struct ScrollSeekKey: EnvironmentKey {
    static let defaultValue: ((CGFloat, Bool) -> Void)? = nil
}

extension EnvironmentValues {
    var deskScrollSeek: ((CGFloat, Bool) -> Void)? {
        get { self[ScrollSeekKey.self] }
        set { self[ScrollSeekKey.self] = newValue }
    }
}

private struct ScrollExtent: Equatable {
    var viewport: CGFloat = 0
    var total: CGFloat = 0
    var offset: CGFloat = 0

    var distance: CGFloat { max(0, total - viewport) }
    var overflows: Bool { viewport >= 28 && distance > 0.5 }
}

// Keep per-pixel changes local to the scrollbars, outside the document body.
@Observable private final class ScrollMetrics {
    var x = ScrollExtent()
    var y = ScrollExtent()
}

/// A stable hit target at the edge. Only its ink grows, so hovering never
/// changes the document width, wraps text, or displaces nearby controls.
private class DeskThumb: NSView {
    static let hitWidth: CGFloat = 14
    private let vertical: Bool
    private let ink = CALayer()
    private var hovering = false
    private var grab: CGFloat?
    private var start: CGFloat = 0
    private var length: CGFloat = 0
    private var travel: CGFloat = 0
    var seek: ((CGFloat) -> Void)?
    var extent = ScrollExtent() {
        didSet {
            isHidden = !extent.overflows
            if isHidden { grab = nil; hovering = false }
            updateInk()
        }
    }

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
        identifier = .init(vertical ? "desk.scroll.vertical" : "desk.scroll.horizontal")
        wantsLayer = true
        ink.anchorPoint = vertical ? CGPoint(x: 1, y: 0) : CGPoint(x: 0, y: 1)
        layer?.addSublayer(ink)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow
        ], owner: self))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); updateInk() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateInk()
    }

    private func updateInk(animated: Bool = false) {
        let track = (vertical ? bounds.height : bounds.width) - 8
        guard extent.overflows, track > 4 else { ink.isHidden = true; return }
        ink.isHidden = false
        let expanded = hovering || grab != nil
        let thickness = vertical ? bounds.width : bounds.height
        let width: CGFloat = expanded ? min(8, max(3, thickness - 4)) : 3
        length = min(track - 4, max(24, track * extent.viewport / extent.total))
        travel = track - length
        start = 4 + travel * min(1, max(0, extent.offset / extent.distance))
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let access = NSWorkspace.shared
        let opacity: Float = access.accessibilityDisplayShouldIncreaseContrast
            ? (expanded ? 0.85 : 0.48) : (expanded ? 0.48 : (dark ? 0.20 : 0.16))
        let animate = animated && !access.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(!animate)
        CATransaction.setAnimationDuration(0.15)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        ink.backgroundColor = (dark ? NSColor.white : .black).cgColor
        ink.opacity = opacity
        ink.cornerRadius = width / 2
        ink.frame = vertical
            ? CGRect(x: bounds.width - 3 - width, y: start, width: width, height: length)
            : CGRect(x: start, y: bounds.height - 3 - width, width: length, height: width)
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // AppKit can probe a hosted view before it sets currentEvent. Keep
        // that hit target, but leave wheel and context clicks to the content.
        guard extent.overflows else { return nil }
        if let event = NSApp.currentEvent,
           event.type != .leftMouseDown || event.modifierFlags.contains(.control) { return nil }
        return super.hitTest(point)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateInk(animated: true) }
    override func mouseExited(with event: NSEvent) { hovering = false; updateInk(animated: true) }
    override func mouseDown(with event: NSEvent) {
        guard travel > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let local = (vertical ? point.y : point.x) - start
        grab = (0...length).contains(local) ? local : length / 2
        updateInk(animated: true)
        if !(0...length).contains(local) { mouseDragged(with: event) }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let grab, travel > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        seek?(min(1, max(0, ((vertical ? point.y : point.x) - 4 - grab) / travel)))
    }
    override func mouseUp(with event: NSEvent) {
        grab = nil
        hovering = bounds.contains(convert(event.locationInWindow, from: nil))
        updateInk(animated: true)
    }
}

private struct ThumbView: NSViewRepresentable {
    let vertical: Bool
    let extent: ScrollExtent
    let seek: (CGFloat) -> Void

    func makeNSView(context: Context) -> DeskThumb { DeskThumb(vertical: vertical) }
    func updateNSView(_ view: DeskThumb, context: Context) {
        view.seek = seek
        if view.extent != extent { view.extent = extent }
    }
}

private struct ScrollBars: View {
    let metrics: ScrollMetrics
    let seek: (Bool, CGFloat) -> Void
    var body: some View {
        let vertical = metrics.y.overflows
        let horizontal = metrics.x.overflows
        ZStack(alignment: .bottomTrailing) {
            if vertical {
                ThumbView(vertical: true, extent: metrics.y) { seek(true, $0) }
                    .frame(width: DeskThumb.hitWidth).frame(maxHeight: .infinity)
                    .padding(.bottom, horizontal ? 12 : 0)
            }
            if horizontal {
                ThumbView(vertical: false, extent: metrics.x) { seek(false, $0) }
                    .frame(height: DeskThumb.hitWidth).frame(maxWidth: .infinity)
                    .padding(.trailing, vertical ? 12 : 0)
            }
        }
        .accessibilityHidden(true)
    }
}

struct DeskScrollView<Content: View>: View {
    let axes: Axis.Set
    let showsIndicators: Bool
    let content: Content
    @Environment(\.deskScrollSeek) private var transcriptSeek
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.isScrollEnabled) private var enabled
    @State private var position = ScrollPosition()
    @State private var metrics = ScrollMetrics()

    init(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.showsIndicators = showsIndicators
        self.content = content()
    }

    private func seek(vertical: Bool, fraction: CGFloat) {
        if vertical, let transcriptSeek {
            transcriptSeek(metrics.y.distance * fraction, fraction == 1)
        } else if axes == [.horizontal, .vertical] {
            position.scrollTo(point: CGPoint(
                x: vertical ? metrics.x.offset : metrics.x.distance * fraction,
                y: vertical ? metrics.y.distance * fraction : metrics.y.offset))
        } else if vertical {
            position.scrollTo(y: metrics.y.distance * fraction)
        } else {
            position.scrollTo(x: metrics.x.distance * fraction)
        }
    }

    var body: some View {
        let scroll = ScrollView(axes, showsIndicators: showsIndicators && voiceOver) { content }
            .deskMeasureClip()
            .environment(\.deskScrollSeek, nil)
        if showsIndicators && enabled && !voiceOver {
            Group {
                if transcriptSeek == nil { scroll.scrollPosition($position) } else { scroll }
            }
            .onScrollGeometryChange(for: ScrollExtent.self) { g in
                guard axes.contains(.vertical) else { return ScrollExtent() }
                return ScrollExtent(viewport: g.containerSize.height,
                                    total: g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom,
                                    offset: g.contentOffset.y + g.contentInsets.top)
            } action: { _, extent in metrics.y = extent }
            .onScrollGeometryChange(for: ScrollExtent.self) { g in
                guard axes.contains(.horizontal) else { return ScrollExtent() }
                return ScrollExtent(viewport: g.containerSize.width,
                                    total: g.contentSize.width + g.contentInsets.leading + g.contentInsets.trailing,
                                    offset: g.contentOffset.x + g.contentInsets.leading)
            } action: { _, extent in metrics.x = extent }
            .overlay(alignment: .bottomTrailing) { ScrollBars(metrics: metrics, seek: seek) }
        } else {
            scroll
        }
    }
}

// The composer owns its NSScrollView. Install the thumb on that exact clip
// edge from the first layout, without waiting for SwiftUI sibling discovery.
final class DeskEditorScrollView: NSScrollView {
    private let thumb = NativeThumbView.NativeThumb(vertical: true)

    override func layout() {
        super.layout()
        guard thumb.superview != nil else { return }
        let clip = contentView.frame
        // Keep clicks on the last character in the text view, even in a narrow gutter.
        let gutter = (documentView as? NSTextView)?.textContainerInset.width ?? DeskThumb.hitWidth
        let width = min(DeskThumb.hitWidth, gutter, clip.width)
        thumb.frame = CGRect(x: clip.maxX - width, y: clip.minY, width: width, height: clip.height)
    }

    func useSystemBar(_ enabled: Bool) {
        if enabled {
            if thumb.superview != nil { thumb.removeFromSuperview() }
            if !hasVerticalScroller { hasVerticalScroller = true }
        } else if thumb.superview == nil {
            hasVerticalScroller = false
            addSubview(thumb)
            needsLayout = true
        }
    }
}

// TextEditor and List have their own NSScrollView.
// Mirror its clip bounds without adding a second scroll view or replacing
// the control's document, delegate, selection or keyboard handling.
extension View {
    func deskNativeScrollBar() -> some View {
        overlay(alignment: .trailing) {
            NativeThumbView().frame(width: DeskThumb.hitWidth).frame(maxHeight: .infinity).accessibilityHidden(true)
        }
    }
}

private struct NativeThumbView: NSViewRepresentable {
    func makeNSView(context: Context) -> NativeThumb { NativeThumb(vertical: true) }
    func updateNSView(_ view: NativeThumb, context: Context) {
        view.useSystemBar = context.environment.accessibilityVoiceOverEnabled
        view.scheduleAttachment()
    }

    final class NativeThumb: DeskThumb {
        weak var target: NSScrollView?
        var useSystemBar = false
        private var scheduled = false
        private var previousStyle: NSScroller.Style?
        private var previousHidden = false
        private var hadVerticalScroller = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() }
            else if let editor = superview as? DeskEditorScrollView { attach(to: editor) }
            else { scheduleAttachment() }
        }

        func scheduleAttachment() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                if useSystemBar || window == nil { detach(); return }
                if let target, target.window === window, target.superview != nil {
                    syncExtent()
                    return
                }
                detach()
                // Only the immediately adjacent control on this exact edge is
                // eligible. Leave native indicators intact on other layouts.
                guard let host = superview, let parent = host.superview,
                      let index = parent.subviews.firstIndex(of: host), index > 0 else { return }
                let sibling = parent.subviews[index - 1]
                guard let scroll = sibling.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView,
                      let document = scroll.documentView,
                      document is NSTextView || document is NSTableView else { return }
                let frame = scroll.convert(scroll.bounds, to: self)
                guard abs(frame.maxX - bounds.maxX) < 1, abs(frame.minY) < 1,
                      abs(frame.height - bounds.height) < 1 else { return }
                attach(to: scroll)
            }
        }

        func attach(to scroll: NSScrollView) {
            guard target !== scroll, let document = scroll.documentView else { return }
            target = scroll
            // Only replace the bar after its overlay has a matching host.
            // AppKit can unhide an auto-hiding scroller as the draft grows.
            previousStyle = scroll.scrollerStyle
            previousHidden = scroll.verticalScroller?.isHidden ?? false
            hadVerticalScroller = scroll.hasVerticalScroller
            scroll.scrollerStyle = .overlay
            scroll.hasVerticalScroller = false
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            document.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(syncExtent), name: NSView.boundsDidChangeNotification, object: clip)
            center.addObserver(self, selector: #selector(syncExtent), name: NSView.frameDidChangeNotification, object: clip)
            center.addObserver(self, selector: #selector(syncExtent), name: NSView.frameDidChangeNotification, object: document)
            seek = { [weak self] fraction in
                guard let self, let scroll = self.target else { return }
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.documentRect.minY + self.extent.distance * fraction))
                scroll.reflectScrolledClipView(clip)
            }
            syncExtent()
        }

        @objc private func syncExtent(_ notification: Notification? = nil) {
            guard let clip = target?.contentView else { return }
            let rect = clip.documentRect
            extent = ScrollExtent(viewport: clip.bounds.height, total: rect.height, offset: clip.bounds.minY - rect.minY)
        }

        private func detach() {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
            if let previousStyle {
                target?.scrollerStyle = previousStyle
                target?.hasVerticalScroller = hadVerticalScroller
                target?.verticalScroller?.isHidden = previousHidden
            }
            target = nil
            previousStyle = nil
            extent = ScrollExtent()
        }
    }
}
