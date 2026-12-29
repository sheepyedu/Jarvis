import AppKit
import SwiftUI

/// A retained layer per icon. Only transforms and opacity change on the display clock.
/// The SwiftUI hierarchy is woken only when the target under the pointer changes.
struct OrbitHover: Equatable {
    var id: String
    var center: CGPoint
}

struct OrbitCanvas: NSViewRepresentable {
    let stream: AuroraStream
    let items: [ConnectorUpdate]
    let seat: CGPoint
    let editing, reduced, dark, english: Bool
    var dreaming = false
    let inspect: (String) -> Void
    let highlight: (OrbitHover?) -> Void

    func makeNSView(context: Context) -> OrbitSurface { OrbitSurface(frame: .zero) }
    func updateNSView(_ view: OrbitSurface, context: Context) { view.configure(self) }
    static func dismantleNSView(_ view: OrbitSurface, coordinator: ()) { view.detach() }
}

/// Keep accessibility hit rectangles in sync without posting layout notifications every frame.
@MainActor private final class OrbitTarget: NSAccessibilityElement {
    weak var owner: OrbitSurface?
    var id = ""
    var hitRect = CGRect.zero
    var center: CGPoint { CGPoint(x: hitRect.midX, y: hitRect.midY) }
    override func accessibilityFrame() -> NSRect {
        guard let owner, let window = owner.window else { return .zero }
        return window.convertToScreen(owner.convert(hitRect, to: nil))
    }
    override func accessibilityPerformPress() -> Bool {
        owner?.activate(id) ?? false
    }
}

@MainActor private final class OrbitNode {
    let target = OrbitTarget()
    let group = CALayer()
    let halo = CALayer()
    let badge = CALayer()
    var muted = false
    private var flakes: [CALayer] = []
    func clearFlakes() {
        guard !flakes.isEmpty else { return }
        flakes.forEach { $0.removeFromSuperlayer() }
        flakes.removeAll()
    }
    func capture(_ p: UpdateFlight.Infall) {
        group.position = p.center
        group.setAffineTransform(.identity)
        group.opacity = 1
        badge.setAffineTransform(p.transform)
        halo.setAffineTransform(p.transform)
        badge.opacity = Float(p.alpha)
        halo.opacity = Float(0.64 * p.alpha)
        guard p.drift > 0 else { clearFlakes(); return }
        if flakes.isEmpty {
            flakes = (0..<64).map { i in
                let flake = CALayer()
                flake.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
                flake.contentsRect = CGRect(x: Double(14 + 4 * (i % 8)) / 60,
                    y: Double(14 + 4 * (i / 8)) / 60, width: 4.0/60, height: 4.0/60)
                flake.contentsScale = 3
                group.addSublayer(flake)
                return flake
            }
        }
        for (i, flake) in flakes.enumerated() {
            let f = p.mote(i)
            flake.contents = badge.contents
            flake.position = f.point
            flake.opacity = Float(f.alpha)
            flake.setAffineTransform(CGAffineTransform(rotationAngle: f.spin).scaledBy(x: f.size, y: f.size))
        }
    }
    init(id: String, view: OrbitSurface) {
        target.id = id
        target.owner = view
        target.setAccessibilityParent(view)
        target.setAccessibilityRole(.button)
        target.setAccessibilityElement(true)
        group.bounds = CGRect(x: 0, y: 0, width: 60, height: 60)
        for part in [halo, badge] {
            part.frame = group.bounds
            part.contentsScale = 3
            part.minificationFilter = .trilinear
            group.addSublayer(part)
        }
        view.layer?.addSublayer(group)
    }
}

@MainActor private enum OrbitArt {
    static let cache = NSCache<NSString, CGImage>()
    static func image(_ id: String?, dark: Bool, dreaming: Bool = false, lit: Bool = false) -> CGImage? {
        // Store only the artwork, never an activity summary.
        let key = "\(id ?? "_halo")/\(dark)/\(dreaming)/\(lit)" as NSString
        if let saved = cache.object(forKey: key) { return saved }
        let size: OrbitBadgeSize = dreaming ? .dream : .home
        let content = ZStack {
            if let id {
                UpdateBadge(id: id, dark: dark, size: size)
            } else {
                UpdateBloom(dark: dark, size: size)
            }
        }
        .brightness(lit ? (dark ? 0.10 : 0.025) : 0)
        .frame(width: 60, height: 60)
        .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        guard let image = renderer.cgImage else { return nil }
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

@MainActor final class OrbitSurface: NSView {
    override var isFlipped: Bool { true }
    private var config: OrbitCanvas?
    private var nodes = [OrbitNode]()
    private var tracking: NSTrackingArea?
    private var hovered: OrbitNode?
    private var pressed: OrbitNode?
    private var from = 0.0
    private var started: Double?
    private var hiddenAtRest = false
    private var canInspect: Bool {
        guard let config else { return false }
        return !config.dreaming && !config.editing && !nodes.isEmpty
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func detach() {
        config?.stream.renderOrbit = nil
        config?.stream.inspecting = false
        config = nil
        setAccessibilityChildren([])
    }

    private func progress(_ time: Double, editing: Bool) -> Double {
        let to = editing ? 1.0 : 0.0
        guard let started else { return to }
        return from + (to - from) * max(0, min(1, (time - started) / 0.88))
    }

    func configure(_ value: OrbitCanvas) {
        let prior = config
        let changes = prior?.dreaming != value.dreaming || prior?.items != value.items || prior?.dark != value.dark || prior?.english != value.english
        let modeChanged = prior?.dreaming != value.dreaming || prior?.editing != value.editing || prior?.reduced != value.reduced
        if prior?.stream !== value.stream {
            prior?.stream.renderOrbit = nil
            prior?.stream.inspecting = false
            value.stream.renderOrbit = { [weak self] sample, timestamp in self?.render(sample, at: timestamp) }
        }
        config = value
        let reorder = prior?.items.map(\.id) != value.items.map(\.id)
        if modeChanged || reorder || prior?.dark != value.dark {
            if hovered != nil { setHover(nil) }
            pressed = nil
        }
        let now = CACurrentMediaTime()
        if modeChanged {
            if let prior, !value.reduced, !prior.reduced, value.editing != prior.editing {
                from = progress(now, editing: prior.editing)
                started = now
            } else {
                started = nil
            }
            hiddenAtRest = false
        }
        if changes {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            var available = Dictionary(grouping:nodes,by:{ $0.target.id })
            let count = value.dreaming && !value.items.isEmpty ? UpdateFlight.dreamCount : value.items.count
            nodes = (0..<count).map { index in
                let item = value.items[index % value.items.count]
                let node = available[item.id]?.popLast() ?? OrbitNode(id:item.id,view:self)
                node.target.setAccessibilityLabel(item.name(value.english))
                node.target.setAccessibilityValue(item.summary(value.english) + "  " + item.moment(value.english))
                node.target.setAccessibilityHelp(value.english ? "Show connected apps" : "查看已接入的应用")
                node.muted = item.isMuted
                node.halo.contents = OrbitArt.image(nil, dark: value.dark, dreaming: value.dreaming)
                node.badge.contents = OrbitArt.image(item.id, dark: value.dark, dreaming: value.dreaming, lit: hovered === node)
                return node
            }
            for retired in available.values.joined() { retired.group.removeFromSuperlayer() }
            CATransaction.commit()
            hiddenAtRest = false
        }
        if changes || modeChanged {
            let enabled = canInspect
            for node in nodes { node.target.setAccessibilityEnabled(enabled) }
            setAccessibilityChildren(enabled ? nodes.map(\.target) : [])
            render(value.stream.frame ?? AuroraMotion(), at: now)
            value.stream.refresh?()
        }
    }

    override func layout() {
        super.layout()
        let previous = hovered?.target.center
        if let config { render(config.stream.frame ?? AuroraMotion(), at: CACurrentMediaTime()) }
        if previous != hovered?.target.center { notifyHighlight() }
    }

    private func render(_ motion: AuroraMotion, at time: Double) {
        guard let config, !nodes.isEmpty, bounds.width > 1, bounds.height > 1 else { return }
        if hiddenAtRest && config.editing { return }
        let fraction = progress(time, editing: config.editing)
        if let started, time >= started + 0.88 { self.started = nil }
        hiddenAtRest = fraction >= 1 && config.editing
        let flight = UpdateFlight(
            size: bounds.size, seat: config.stream.bookCenter ?? config.seat, time: motion.clock,
            progress: fraction, count: nodes.count)
        let points = config.dreaming ? [] : flight.points()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, node) in nodes.enumerated() {
            if config.dreaming {
                node.capture(flight.infall(i))
                continue
            }
            node.clearFlakes()
            node.badge.opacity = 1
            node.badge.setAffineTransform(.identity)
            node.halo.setAffineTransform(.identity)
            let p = points[i]
            let chosen = hovered === node
            let scale = chosen ? p.focusScale : p.scale
            node.target.hitRect = p.hitRect
            node.group.position = p.center
            node.group.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
            node.group.opacity = Float(p.alpha * (chosen ? 1 : (node.muted ? 0.47 : hovered == nil ? 1 : 0.72)))
            node.halo.opacity = Float(chosen ? 1 : 0.55 + p.intensity * 0.32)
        }
        CATransaction.commit()
    }

    private func closest(_ point: CGPoint) -> OrbitNode? {
        guard canInspect, started == nil, bounds.contains(point) else { return nil }
        var hit: OrbitNode?
        var best = CGFloat.infinity
        for node in nodes {
            let dx = node.target.center.x - point.x
            let dy = node.target.center.y - point.y
            let distance = dx * dx + dy * dy
            let radius = node.target.hitRect.width / 2
            if distance < best && distance <= radius * radius {
                best = distance
                hit = node
            }
        }
        return hit
    }
    private func setHover(_ next: OrbitNode?) {
        guard hovered !== next, let config else { return }
        let prior = hovered
        hovered = next
        config.stream.inspecting = next != nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let prior { prior.badge.contents = OrbitArt.image(prior.target.id, dark: config.dark) }
        if let next {
            next.badge.contents = OrbitArt.image(next.target.id, dark: config.dark, lit: true)
            if !config.reduced {
                let pop = CABasicAnimation(keyPath: "transform.scale")
                pop.fromValue = next.group.value(forKeyPath: "transform.scale")
                pop.toValue = next.target.hitRect.width / UpdateFlight.hitDiameter
                pop.duration = 0.14
                pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
                next.group.add(pop, forKey: "focus")
            }
        }
        prior?.group.removeAnimation(forKey: "focus")
        CATransaction.commit()
        render(config.stream.frame ?? AuroraMotion(), at: CACurrentMediaTime())
        notifyHighlight()
    }
    private func notifyHighlight() {
        guard let notify = config?.highlight else { return }
        let value = hovered.map { OrbitHover(id: $0.target.id, center: $0.target.center) }
        DispatchQueue.main.async { notify(value) }
    }

    // The ribbon is a single Tab stop. Arrow keys inspect neighbouring apps without
    // installing a monitor or taking shortcuts away from the composer.
    override var acceptsFirstResponder: Bool { canInspect && started == nil }
    override func becomeFirstResponder() -> Bool {
        guard acceptsFirstResponder, super.becomeFirstResponder() else { return false }
        if let direction = window?.keyViewSelectionDirection, direction != .directSelection {
            setHover(direction == .selectingPrevious ? nodes.last : nodes.first)
        }
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        setHover(nil)
        return true
    }
    override func keyDown(with event: NSEvent) {
        guard acceptsFirstResponder, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else { super.keyDown(with: event); return }
        switch event.specialKey {
        case .leftArrow, .upArrow, .rightArrow, .downArrow:
            let forward = event.specialKey == .rightArrow || event.specialKey == .downArrow
            let index = nodes.firstIndex { $0 === hovered } ?? (forward ? -1 : 0)
            setHover(nodes[(index + (forward ? 1 : nodes.count - 1)) % nodes.count])
        default:
            switch event.characters {
            case " ", "\r", "\u{3}": if let node = hovered ?? nodes.first { _ = activate(node.target.id) }
            case "\u{1b}": setHover(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        closest(convert(point, from: superview)) == nil ? nil : self
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseMoved(with event: NSEvent) { setHover(closest(convert(event.locationInWindow, from: nil))) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }
    override func mouseDown(with event: NSEvent) {
        pressed = closest(convert(event.locationInWindow, from: nil))
        // A moving badge can arrive beneath a stationary pointer without a mouseMoved event.
        setHover(pressed)
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        let next = closest(convert(event.locationInWindow, from: nil))
        guard let pressed, pressed === next else { setHover(next); return }
        _ = activate(pressed.target.id)
    }
    fileprivate func activate(_ id: String) -> Bool {
        guard let config, canInspect, nodes.contains(where: { $0.target.id == id }) else { return false }
        setHover(nil)
        config.inspect(id)
        return true
    }
}
