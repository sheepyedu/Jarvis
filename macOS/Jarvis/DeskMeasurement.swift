import AppKit
import SwiftUI

/// Session-only design aid. A window owns its guides, never the other way round.
@MainActor final class DeskMeasurement: ObservableObject {
    static let shared = DeskMeasurement()
    @Published var enabled = false
    fileprivate let guides = NSHashTable<DeskGuides>.weakObjects()

    #if JARVIS_ASSISTANT_FIXTURE
    func visibleGrid(in window: NSWindow) -> NSRect? {
        guard let canvas = guides.allObjects.first(where: { $0.window === window && !$0.embedded }) else { return nil }
        return canvas.convert(canvas.bounds.intersection(canvas.visibleRect), to: window.contentView)
    }
    #endif

    #if MODIFIED_DESK
    func preview(in window: NSWindow, name: String) -> Bool {
        for view in guides.allObjects where view.window === window && !view.embedded {
            if let box = view.boxes.first(where: { $0.title == name }) {
                view.inspect(CGPoint(x: box.visible.midX, y: box.visible.midY))
                return true
            }
        }
        return false
    }
    #endif
}

enum DeskMeasureKind: Int { case region, control, label, glyph }

private struct MeasureAnchor {
    let id: Namespace.ID
    let title: String
    let kind: DeskMeasureKind
    let bounds: Anchor<CGRect>
    var clips: [Anchor<CGRect>] = []
}

private enum MeasureAnchors: PreferenceKey {
    static var defaultValue: [MeasureAnchor] { [] }
    static func reduce(value: inout [MeasureAnchor], nextValue: () -> [MeasureAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

private extension EnvironmentValues {
    @Entry var collectingMeasures = false
}

private struct MeasureMark: ViewModifier {
    let title: String
    let kind: DeskMeasureKind
    @Namespace private var id
    @Environment(\.collectingMeasures) private var enabled

    func body(content: Content) -> some View {
        content.transformAnchorPreference(key: MeasureAnchors.self, value: .bounds) { values, rect in
            guard enabled else { return }
            values.append(MeasureAnchor(id: id, title: title, kind: kind, bounds: rect))
        }
    }
}

extension View {
    func deskMeasure(_ title: String, _ kind: DeskMeasureKind) -> some View {
        modifier(MeasureMark(title: title, kind: kind))
    }

    func deskMeasureClip() -> some View {
        transformAnchorPreference(key: MeasureAnchors.self, value: .bounds) { values, rect in
            for i in values.indices { values[i].clips.append(rect) }
        }
    }

    func deskMeasureVisible(_ visible: Bool) -> some View {
        transformPreference(MeasureAnchors.self) { if !visible { $0.removeAll() } }
    }

    func deskMeasurementLayer(embedded: Bool = false, includesTitleBar: Bool = false) -> some View {
        modifier(MeasurementLayer(embedded: embedded, includesTitleBar: includesTitleBar))
    }
}

private struct MeasurementLayer: ViewModifier {
    let embedded: Bool
    let includesTitleBar: Bool
    @ObservedObject private var measurement = DeskMeasurement.shared

    func body(content: Content) -> some View {
        content.environment(\.collectingMeasures, measurement.enabled)
            .overlayPreferenceValue(MeasureAnchors.self) { anchors in
                if measurement.enabled {
                    GeometryReader { proxy in
                        let viewport = CGRect(origin: .zero, size: proxy.size)
                        let boxes = anchors.compactMap { mark -> Box? in
                            let rect = proxy[mark.bounds]
                            guard !rect.isEmpty, rect.intersects(viewport) else { return nil }
                            let clip = mark.clips.reduce(viewport) { $0.intersection(proxy[$1]) }
                            guard rect.intersects(clip) else { return nil }
                            return Box(id: mark.id, title: mark.title, kind: mark.kind, frame: rect, clip: clip)
                        }
                        GuideLayer(boxes: boxes, embedded: embedded)
                    }
                    // Resolve anchors, hit tests and the grid in the same window coordinates.
                    .ignoresSafeArea(.container, edges: includesTitleBar ? .top : [])
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .transformPreference(MeasureAnchors.self) { $0.removeAll() }
    }
}

private struct GuideLayer: NSViewRepresentable {
    let boxes: [Box]
    let embedded: Bool
    func makeNSView(context: Context) -> DeskGuides {
        let view = DeskGuides(frame: .zero)
        view.embedded = embedded
        return view
    }
    func updateNSView(_ view: DeskGuides, context: Context) { view.apply(boxes) }
    static func dismantleNSView(_ view: DeskGuides, coordinator: ()) { view.stop() }
}

/// Jarvis Studio's redlines in logical points. The two cached NSHostingViews
/// have separate preference trees. They contribute geometry to the same canvas
/// without adding another grid, event monitor or any views to individual rows.
private final class DeskGuides: NSView {
    var embedded = false
    private var localBoxes: [Box] = []
    private var monitor: Any?
    private weak var trackingWindow: NSWindow?
    private var pointer: CGPoint?
    private var parent = false
    private var locked: Reading?
    private let scarlet = NSColor(srgbRed: 1, green: 0.175, blue: 0.255, alpha: 1)
    private let tagRed = NSColor(srgbRed: 0.865, green: 0.075, blue: 0.185, alpha: 1)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    var boxes: [Box] {
        var result = localBoxes
        for source in DeskMeasurement.shared.guides.allObjects
        where source.embedded && source.window === window && !source.isHiddenOrHasHiddenAncestor {
            let clip = bounds.intersection(convert(source.visibleRect, from: source))
            guard !clip.isEmpty else { continue }
            for var box in source.localBoxes {
                box.frame = convert(box.frame, from: source)
                box.clip = clip.intersection(convert(box.clip, from: source))
                if !box.visible.isEmpty { result.append(box) }
            }
        }
        return result
    }

    private func invalidateCanvas() {
        if embedded {
            for view in DeskMeasurement.shared.guides.allObjects where !view.embedded && view.window === window {
                view.needsDisplay = true
            }
        } else { needsDisplay = true }
    }

    func apply(_ boxes: [Box]) {
        guard localBoxes != boxes else { return }
        localBoxes = boxes
        invalidateCanvas()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        DeskMeasurement.shared.guides.add(self)
        invalidateCanvas()
        guard !embedded else { return }
        if !window.acceptsMouseMovedEvents {
            window.acceptsMouseMovedEvents = true
            trackingWindow = window
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(resetHover), name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .mouseMoved, .leftMouseDown, .flagsChanged, .keyDown, .leftMouseDragged, .mouseExited,
        ]) { [weak self] event in
            guard let self else { return event }
            return self.route(event)
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        NotificationCenter.default.removeObserver(self)
        DeskMeasurement.shared.guides.remove(self)
        if let trackingWindow {
            if let next = DeskMeasurement.shared.guides.allObjects.first(where: {
                !$0.embedded && $0.window === trackingWindow
            }) {
                next.trackingWindow = trackingWindow
            } else {
                trackingWindow.acceptsMouseMovedEvents = false
            }
            self.trackingWindow = nil
        }
        if embedded { invalidateCanvas() }
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    private func route(_ event: NSEvent) -> NSEvent? {
        guard let w = window, event.window === w || (event.type == .flagsChanged && w.isKeyWindow) else { return event }
        if event.type == .keyDown {
            guard event.keyCode == 53, locked != nil else { return event }
            locked = nil
            resetHover()
            return nil
        }
        let at = event.type == .flagsChanged ? w.mouseLocationOutsideOfEventStream : event.locationInWindow
        let p = convert(at, from: nil)
        if event.modifierFlags.contains(.option),
           event.modifierFlags.isDisjoint(with: [.command, .control]), bounds.contains(p) {
            let pin = event.type == .leftMouseDown
            inspect(p, parent: event.modifierFlags.contains(.shift), pin: pin)
            if pin { return nil }
        } else if pointer != nil { resetHover() }
        return event
    }

    @objc private func resetHover() {
        pointer = nil
        needsDisplay = true
    }

    func inspect(_ point: CGPoint, parent: Bool = false, pin: Bool = false) {
        pointer = point
        self.parent = parent
        if pin {
            let map = MeasureMap(boxes: boxes, bounds: bounds)
            if let target = map.hit(point, up: parent), target.id != locked?.target.id {
                locked = map.reading(target, at: point, from: locked?.target)
            } else {
                locked = nil
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !embedded, let c = NSGraphicsContext.current?.cgContext else { return }
        let opacity: CGFloat = 0.72
        let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
        c.saveGState()
        c.setLineWidth(pixel)
        let step: CGFloat = 8
        c.setShouldAntialias(false)
        for major in [false, true] {
            c.setStrokeColor(scarlet.withAlphaComponent(opacity * (major ? 0.35 : 0.15)).cgColor)
            for i in 1...max(1, Int(bounds.width / step)) where i.isMultiple(of: 4) == major {
                let x = CGFloat(i) * step
                c.move(to: CGPoint(x: x, y: 0))
                c.addLine(to: CGPoint(x: x, y: bounds.height))
            }
            for i in 1...max(1, Int(bounds.height / step)) where i.isMultiple(of: 4) == major {
                let y = CGFloat(i) * step
                c.move(to: CGPoint(x: 0, y: y))
                c.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            c.strokePath()
        }
        c.setShouldAntialias(true)
        let boxes = self.boxes
        let map = MeasureMap(boxes: boxes, bounds: bounds)
        // Hover can temporarily compare a second element without replacing
        // the pinned labels when Option is released or a screenshot takes focus.
        locked = locked.flatMap { map.refresh($0) }
        var active = locked
        if let pointer, let target = map.hit(pointer, up: parent), target.id != locked?.target.id {
            active = map.reading(target, at: pointer, from: locked?.target)
        }
        for box in boxes where !box.visible.isEmpty {
            c.saveGState()
            c.clip(to: box.clip)
            let small = box.kind.rawValue >= DeskMeasureKind.label.rawValue
            if box.kind.rawValue >= DeskMeasureKind.control.rawValue {
                c.setFillColor(scarlet.withAlphaComponent((small ? 0.115 : 0.064) * opacity).cgColor)
                c.fill(box.frame)
            }
            c.setStrokeColor(scarlet.withAlphaComponent((small ? 0.6 : 0.85) * opacity).cgColor)
            c.stroke(box.frame.insetBy(dx: pixel * 0.5, dy: pixel * 0.5))
            c.restoreGState()
        }
        if let pinned = active?.reference {
            c.saveGState()
            c.setLineDash(phase: 0, lengths: [4, 2])
            c.setStrokeColor(scarlet.cgColor)
            c.setLineWidth(1.5)
            c.stroke(pinned.visible)
            c.restoreGState()
            tag("固定 · \(pinned.title)", x: pinned.visible.midX, y: pinned.visible.maxY + 12)
        }
        if let active {
            let b = active.target
            let r = b.frame
            c.setFillColor(scarlet.withAlphaComponent(0.2).cgColor)
            c.fill(b.visible)
            c.setStrokeColor(scarlet.cgColor)
            c.setLineWidth(1.5)
            c.stroke(b.visible)
            let reference = active.reference
            let gaps = active.gaps
            if let pin = reference {
                c.saveGState()
                c.setLineDash(phase: 0, lengths: [3, 3])
                c.setLineWidth(0.7)
                c.setStrokeColor(scarlet.withAlphaComponent(0.85).cgColor)
                let union = pin.frame.union(r)
                for value in [pin.frame.minX, pin.frame.maxX, r.minX, r.maxX] {
                    c.move(to: .init(x: value, y: union.minY))
                    c.addLine(to: .init(x: value, y: union.maxY))
                }
                for value in [pin.frame.minY, pin.frame.maxY, r.minY, r.maxY] {
                    c.move(to: .init(x: union.minX, y: value))
                    c.addLine(to: .init(x: union.maxX, y: value))
                }
                c.strokePath()
                c.restoreGState()
            }
            for g in gaps where g.length > 0.01 { dimension(g, around: b.visible, in: c) }
            let prefix = b.id == locked?.target.id ? "固定 · " : ""
            let name = "\(prefix)\(b.title)   \(pointText(r.width)) × \(pointText(r.height)) pt"
            let summary = reference.map { pin in
                "与 \(pin.title)  "
                    + gaps.map { ($0.axis == .x ? "横 " : "纵 ") + pointText($0.length) }.joined(separator: "   ")
            } ?? zip(["左", "右", "上", "下"], gaps).map { $0.0 + " " + pointText($0.1.length) }.joined(separator: "   ")
            let p = active.point
            let tx = p.x > bounds.width - 248 ? p.x - 122 : p.x + 122
            let ty = p.y > bounds.height - 85 ? p.y - 62 : p.y + 42
            tag(name + "\n" + summary, x: tx, y: ty, info: true)
        } else if bounds.width > 480, bounds.height > 300 {
            tag("8 pt 栅格    ⌥ 查看间距    ⇧⌥ 查看上层    ⌥ 点击固定    Esc 取消固定",
                x: bounds.midX, y: 24, info: true)
        }
        c.restoreGState()
    }

    private func dimension(_ g: Gap, around target: CGRect, in c: CGContext) {
        // Drawing a tag's white text can change the stroke for the next gap.
        c.setStrokeColor(scarlet.cgColor)
        c.setLineWidth(1)
        func point(_ axis: CGFloat, _ offset: CGFloat) -> CGPoint {
            g.axis == .x ? CGPoint(x: axis, y: g.position + offset) : CGPoint(x: g.position + offset, y: axis)
        }
        c.move(to: point(g.start, 0))
        c.addLine(to: point(g.end, 0))
        for v in [g.start, g.end] {
            c.move(to: point(v, -3))
            c.addLine(to: point(v, 3))
        }
        c.strokePath()
        // Short dimensions around an icon need four separate labels. Continue
        // along each axis instead of stacking two labels in its top-left corner.
        let center = g.axis == .x ? target.midX : target.midY
        let clearance: CGFloat = g.axis == .x ? 25 : 21
        let distance = g.middle - center
        let coordinate = abs(distance) < clearance
            ? center + (distance < 0 ? -clearance : clearance) : g.middle
        let label = point(coordinate, 0)
        tag(pointText(g.length), x: label.x, y: label.y)
    }
    private func tag(_ text: String, x: CGFloat, y: CGFloat, info: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 3
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white, .paragraphStyle: style,
            ])
        let size = attributed.size()
        let w = ceil(size.width) + (info ? 22 : 10)
        let h = ceil(size.height) + (info ? 14 : 4)
        let rect = CGRect(
            x: max(2, min(bounds.width - w - 2, x - w / 2)), y: max(2, min(bounds.height - h - 2, y - h / 2)), width: w,
            height: h)
        let path = NSBezierPath(roundedRect: rect, xRadius: info ? 7 : 4, yRadius: info ? 7 : 4)
        (info ? NSColor(white: 0.1, alpha: 0.98) : tagRed).setFill()
        path.fill()
        if info {
            scarlet.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        attributed.draw(in: rect.insetBy(dx: 3, dy: info ? 7 : 2))
    }
}

private struct Box: Equatable {
    var id: Namespace.ID
    var title: String
    var kind: DeskMeasureKind
    var frame: CGRect
    var clip: CGRect = .infinite
    var visible: CGRect { frame.intersection(clip) }
    var area: CGFloat { frame.width * frame.height }

    func wraps(_ b: Box) -> Bool {
        id != b.id && area > b.area + 0.5 && frame.insetBy(dx: -0.25, dy: -0.25).contains(b.frame)
    }
}

private struct Gap: Equatable {
    enum Axis: Equatable { case x, y }
    var axis: Axis
    var start: CGFloat
    var end: CGFloat
    var position: CGFloat
    var length: CGFloat { abs(end - start) }
    var middle: CGFloat { (start + end) / 2 }
}

private struct Reading {
    let target: Box
    let reference: Box?
    let point: CGPoint
    let gaps: [Gap]
}

/// All coordinates here are logical points in a top-left, flipped content view.
private struct MeasureMap {
    var boxes: [Box]
    var bounds: CGRect

    func reading(_ target: Box, at point: CGPoint, from reference: Box?) -> Reading {
        Reading(target: target, reference: reference, point: point,
                gaps: reference.map { compare($0, target) } ?? neighbors(of: target))
    }

    // Keep the exact numbers even if hover-only neighbors appear or disappear.
    // Re-anchor on a layout change and drop a pin whose target left the viewport.
    func refresh(_ pin: Reading) -> Reading? {
        guard let target = boxes.first(where: { $0.id == pin.target.id }) else { return nil }
        let reference = pin.reference.flatMap { previous in boxes.first { $0.id == previous.id } }
        if target == pin.target && reference == pin.reference { return pin }
        let point = CGPoint(x: pin.point.x + target.frame.minX - pin.target.frame.minX,
                            y: pin.point.y + target.frame.minY - pin.target.frame.minY)
        return reading(target, at: point, from: reference)
    }

    func hit(_ point: CGPoint, up: Bool = false) -> Box? {
        let hits = boxes.filter { $0.visible.contains(point) }.sorted {
            if abs($0.area - $1.area) > 0.1 { return $0.area < $1.area }
            return $0.kind.rawValue > $1.kind.rawValue
        }
        guard let first = hits.first else { return nil }
        if up {
            return hits.dropFirst().first { $0.wraps(first) && $0.kind.rawValue <= DeskMeasureKind.control.rawValue }
                ?? first
        }
        return first
    }

    func neighbors(of target: Box) -> [Gap] {
        let r = target.frame
        var edges = [bounds.minX, bounds.maxX, bounds.minY, bounds.maxY]
        for b in boxes where b.id != target.id && !target.wraps(b) && !b.visible.isEmpty {
            let f = b.visible
            let container = b.wraps(target)
            // Only measure vertically/horizontally aligned neighbors; unrelated diagonals are ignored.
            let yOverlap = min(r.maxY, f.maxY) - max(r.minY, f.minY)
            let xOverlap = min(r.maxX, f.maxX) - max(r.minX, f.minX)
            if yOverlap > 0.5 {
                let left = container ? f.minX : f.maxX
                let right = container ? f.maxX : f.minX
                if left <= r.minX + 0.01 && left >= edges[0] {
                    edges[0] = left
                }
                if right >= r.maxX - 0.01 && right <= edges[1] {
                    edges[1] = right
                }
            }
            if xOverlap > 0.5 {
                let top = container ? f.minY : f.maxY
                let bottom = container ? f.maxY : f.minY
                if top <= r.minY + 0.01 && top >= edges[2] {
                    edges[2] = top
                }
                if bottom >= r.maxY - 0.01 && bottom <= edges[3] {
                    edges[3] = bottom
                }
            }
        }
        return [
            Gap(axis: .x, start: edges[0], end: r.minX, position: r.midY),
            Gap(axis: .x, start: r.maxX, end: edges[1], position: r.midY),
            Gap(axis: .y, start: edges[2], end: r.minY, position: r.midX),
            Gap(axis: .y, start: r.maxY, end: edges[3], position: r.midX),
        ]
    }

    /// For separated rectangles report edge gaps. For containment show all four insets.
    func compare(_ anchor: Box, _ target: Box) -> [Gap] {
        let a = anchor.frame
        let b = target.frame
        var result: [Gap] = []
        let enclosed = a.contains(b) || b.contains(a)
        let overlapX = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let overlapY = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let x = overlapX > 0 ? max(a.minX, b.minX) + overlapX / 2 : b.midX
        let y = overlapY > 0 ? max(a.minY, b.minY) + overlapY / 2 : b.midY
        func append(_ axis: Gap.Axis, _ start: CGFloat, _ end: CGFloat, _ pos: CGFloat) {
            result.append(
                Gap(axis: axis, start: min(start, end), end: max(start, end), position: pos))
        }
        if overlapX <= 0 { append(.x, min(a.maxX, b.maxX), max(a.minX, b.minX), y) }
        if overlapY <= 0 { append(.y, min(a.maxY, b.maxY), max(a.minY, b.minY), x) }
        if enclosed || (overlapX > 0 && overlapY > 0) {
            append(.x, a.minX, b.minX, y)
            append(.y, a.minY, b.minY, x)
            append(.x, a.maxX, b.maxX, y)
            append(.y, a.maxY, b.maxY, x)
        }
        return result
    }
}

private func pointText(_ value: CGFloat) -> String {
    let rounded = (value * 10).rounded() / 10
    return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
}
