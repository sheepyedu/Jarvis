import MetalKit
import SwiftUI

/// Read the last frame submitted to Metal without invalidating the entire SwiftUI tree.
@MainActor final class AuroraStream {
    // The badge compositor consumes the exact same motion sample and target time as Metal.
    var frame: AuroraMotion?
    var bookCenter: CGPoint?
    var renderOrbit: ((AuroraMotion, CFTimeInterval) -> Void)?
    var refresh: (() -> Void)?
    fileprivate var inspectionChanged: (() -> Void)?
    var inspecting = false {
        didSet { if inspecting != oldValue { inspectionChanged?() } }
    }
}

/// Pointer, spring and clock state live on the rendering surface. Only the editor state crosses
/// back into SwiftUI. In particular, moving the pointer doesn't reconstruct the conversation.
struct AuroraMotion {
    var clock = 0.0
    var hand = SIMD3<Double>.zero
    var destination = SIMD3<Double>.zero
    var progress = 0.0
    var velocity = 0.0
    var typing = 0.0
    var origin = CGPoint.zero
    var age = 10.0

    mutating func aim(_ point: CGPoint, pressure: Double) {
        let position = SIMD3(Double(point.x), Double(point.y), pressure)
        if hand.z < 0.001 { hand = SIMD3(position.x, position.y, 0) }
        destination = position
    }

    mutating func press(_ point: CGPoint) {
        age = 0
        origin = point
        aim(point, pressure: 1.65)
    }

    mutating func advance(by elapsed: Double, editing: Bool, reduced: Bool) {
        let target: Double = editing ? 1 : 0
        if reduced {
            progress = target
            velocity = 0
            hand = .zero
            destination = .zero
            typing = 0
            age = 10
            return
        }
        let dt = min(max(elapsed, 0), 0.08)
        // Analytic critically damped response. Reversals preserve velocity, even mid-fold.
        let rate = editing ? 11.5 : 9.2
        let change = progress - target
        let slope = velocity + change * rate
        let decay = exp(-rate * dt)
        velocity = (velocity - rate * dt * slope) * decay
        progress = target + (change + dt * slope) * decay
        hand += (destination - hand) * (1 - exp(-dt * (destination.z > 0 ? 14 : 6.8)))
        typing *= exp(-dt * 4.3)
        age = min(age + dt, 10)
        clock += dt * (0.81 + 0.38 * hand.z + 0.65 * typing + 0.30 * abs(velocity))
    }

    func frame(_ size: CGSize, dark: Bool, dreaming: Bool = false) -> AuroraFrame {
        .init(
            size: size, time: clock, dark: dark, focus: progress, hand: hand, origin: origin, age: age, typing: typing, dreaming: dreaming
        )
    }
}

@MainActor private final class AuroraSurface: MTKView, MTKViewDelegate {
    var dreaming = false
    var editing = false
    var dark = false
    var motion = AuroraMotion()
    weak var stream: AuroraStream? {
        didSet {
            guard stream !== oldValue else { return }
            oldValue?.inspectionChanged = nil
            oldValue?.refresh = nil
            stream?.refresh = { [weak self] in self?.requestStill() }
            stream?.inspectionChanged = { [weak self] in self?.visibility() }
        }
    }
    var reduced = false
    var dismissEditor: () -> Void = {}
    private let gpu: AuroraGPU
    private var lastFrame = 0.0
    private var tracking: NSTrackingArea?
    private var pointerDown = false
    private var previousCount = 0
    private var link: CADisplayLink?
    private var sampleTime = 0.0
    private var lowPower = false
    private var peak = 60
    private var stillPending = false
    private var interactiveUntil = 0.0
    private var front = false

    init(_ gpu: AuroraGPU) {
        self.gpu = gpu
        super.init(frame: .zero, device: gpu.device)
        colorPixelFormat = .bgra8Unorm
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        autoResizeDrawable = false
        // Use the link belonging to this view, including when dragged between displays.
        // MTKView's own clock must stay off or we submit two unrelated sets of frames.
        isPaused = true
        enableSetNeedsDisplay = false
        presentsWithTransaction = true
        delegate = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic view") }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        // Cap the fill rate on external 5K/6K screens while preserving subpixel edges at window sizes.
        let size = bounds.size
        guard size.width > 0 && size.height > 0 else { return }
        let scale = min(window?.backingScaleFactor ?? 2, sqrt(2_400_000 / (size.width * size.height)))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        if target != drawableSize {
            drawableSize = target
            requestStill()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopDisplayLink()
        let center = NotificationCenter.default
        for event in [
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
        ] {
            center.removeObserver(self, name: event, object: nil)
        }
        if let window {
            center.addObserver(
                self, selector: #selector(visibility),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            center.addObserver(
                self, selector: #selector(reschedule),
                name: NSWindow.didChangeScreenNotification, object: window)
            center.addObserver(
                self, selector: #selector(reschedule),
                name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)
            let display = displayLink(target: self, selector: #selector(step(_:)))
            display.isPaused = true
            link = display
            reschedule()
            display.add(to: .main, forMode: .common)
        }
        visibility()
    }

    func stopDisplayLink() {
        link?.invalidate()
        link = nil
        lastFrame = 0
    }

    @objc private func reschedule() {
        peak = max(1, window?.screen?.maximumFramesPerSecond ?? 60)
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        applyRate()
    }

    private func applyRate() {
        let maximum = Float(lowPower ? min(peak, 60) : peak)
        let target = lowPower && interactiveUntil == 0 ? min(maximum, 30) : maximum
        link?.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, target), maximum: maximum, preferred: target)
    }

    @objc private func step(_ link: CADisplayLink) {
        guard !link.isPaused else { return }
        if lowPower && interactiveUntil > 0 && link.targetTimestamp > interactiveUntil {
            interactiveUntil = 0
            applyRate()
        }
        // Sample at expected scanout time instead of baking CPU scheduling jitter into motion.
        sampleTime = link.targetTimestamp
        draw()
    }

    private func requestStill() {
        guard !stillPending, link?.isPaused == true, window?.occlusionState.contains(.visible) == true else { return }
        stillPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stillPending = false
            guard self.link?.isPaused == true, self.window?.occlusionState.contains(.visible) == true else { return }
            self.sampleTime = CACurrentMediaTime()
            self.draw()
        }
    }

    @objc private func visibility() {
        let inactive = !front || reduced || window?.occlusionState.contains(.visible) != true
        let stop = inactive || (stream?.inspecting == true && !editing)
        if let link, link.isPaused != stop {
            link.isPaused = stop
            lastFrame = 0
            if inactive {
                pointerDown = false
                motion.destination = .zero
                motion.hand = .zero
            }
        }
        if inactive { requestStill() }
    }

    func configure(dark: Bool, active: Bool, reduced: Bool, editing: Bool, count: Int, dreaming: Bool) {
        if self.editing != editing || previousCount != count {
            if previousCount != count && editing { motion.typing = min(1, motion.typing + 0.58) }
            interact()
        }
        previousCount = count
        if self.dark != dark || self.dreaming != dreaming { requestStill() }
        if self.dreaming != dreaming {
            self.dreaming = dreaming
            motion = AuroraMotion(clock: motion.clock)
            lastFrame = 0
        }
        self.dark = dark
        self.reduced = reduced
        self.editing = editing
        self.front = active
        if reduced || !active { motion.advance(by: 0, editing: editing, reduced: true) }
        visibility()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
            owner: self)
        tracking = area
        addTrackingArea(area)
    }

    private func pointer(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }
    private func interact() {
        guard lowPower else { return }
        let idle = interactiveUntil == 0
        interactiveUntil = CACurrentMediaTime() + 1.3
        if idle { applyRate() }
    }
    override func mouseMoved(with event: NSEvent) {
        guard !pointerDown && !reduced else { return }
        motion.aim(pointer(event), pressure: 0.86)
        interact()
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) {
        if !pointerDown { motion.destination.z = 0 }
    }
    override func mouseDown(with event: NSEvent) {
        pointerDown = true
        motion.press(pointer(event))
        interact()
    }
    override func mouseDragged(with event: NSEvent) {
        motion.aim(pointer(event), pressure: 1.72)
        interact()
    }
    override func mouseUp(with event: NSEvent) {
        let point = pointer(event)
        let click = hypot(point.x - motion.origin.x, point.y - motion.origin.y) < 5
        pointerDown = false
        motion.aim(point, pressure: bounds.contains(point) ? 0.8 : 0)
        if editing && click { dismissEditor() }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        guard bounds.width > 1 && bounds.height > 1, let drawable = currentDrawable,
            let command = gpu.queue.makeCommandBuffer()
        else { return }
        let now = sampleTime > 0 ? sampleTime : CACurrentMediaTime()
        // Hold the filament under a hovered icon so the hit target and its tooltip stay together.
        if stream?.inspecting != true || editing || reduced {
            motion.advance(by: lastFrame > 0 ? now - lastFrame : 0, editing: editing, reduced: reduced)
        }
        stream?.frame = motion
        lastFrame = now
        gpu.draw(to: drawable.texture, frame: motion.frame(bounds.size, dark: dark, dreaming: dreaming), on: command)
        command.commit()
        // Schedule first, update the small retained layers while the GPU works, then
        // present both in the same transaction. Never wait for rendering to finish.
        stream?.renderOrbit?(motion, now)
        command.waitUntilScheduled()
        drawable.present()
    }
}

private struct AuroraMetalView: NSViewRepresentable {
    let stream: AuroraStream
    let gpu: AuroraGPU
    var dark, active, reduced, editing: Bool
    var count: Int
    var dreaming: Bool
    var dismiss: () -> Void
    func makeNSView(context: Context) -> AuroraSurface {
        let view = AuroraSurface(gpu)
        view.motion.progress = editing ? 1 : 0
        return view
    }
    func updateNSView(_ view: AuroraSurface, context: Context) {
        view.stream = stream
        view.dismissEditor = dismiss
        view.configure(dark: dark, active: active, reduced: reduced, editing: editing, count: count, dreaming: dreaming)
    }
    static func dismantleNSView(_ view: AuroraSurface, coordinator: ()) {
        view.stopDisplayLink()
        view.delegate = nil
        view.stream = nil
        view.dismissEditor = {}
    }
}

struct AuroraBackdrop: View {
    let stream: AuroraStream
    let editing: Bool
    let count: Int
    var dreaming = false
    var dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.controlActiveState) private var activity
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group {
            if let gpu = AuroraGPU.shared {
                #if JARVIS_PREVIEW
                    AuroraStill(gpu: gpu, dark: scheme == .dark, editing: editing)
                #else
                    AuroraMetalView(
                        stream: stream, gpu: gpu, dark: scheme == .dark, active: activity != .inactive,
                        reduced: reduced,
                        editing: editing, count: count, dreaming: dreaming, dismiss: dismiss)
                #endif
            } else {
                GeometryReader { bounds in
                    let size = min(bounds.size.height, bounds.size.width)
                    if dreaming {
                        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced || activity == .inactive)) { context in
                            let time = reduced ? 0 : context.date.timeIntervalSinceReferenceDate
                            let offset = AuroraFrame.drift(time, bounds.size)
                            ZStack {
                                ForEach(0..<3, id: \.self) { i in
                                    Ellipse().stroke(Aizuri.celadon, lineWidth: 1)
                                        .frame(width: size * (0.23 + CGFloat(i) * 0.032),
                                               height: size * (0.08 + CGFloat(i) * 0.014))
                                }
                                Circle().fill(Aizuri.indigo).frame(width: size * 0.125)
                                    .overlay(Circle().stroke(Aizuri.washi, lineWidth: 1.4))
                                Circle().fill(Aizuri.seal).frame(width: size * 0.03)
                                    .overlay(Circle().stroke(Aizuri.washi, lineWidth: 1.4))
                            }
                            .rotationEffect(.radians(-0.18 + 0.08 * sin(time * 0.18)))
                            .position(x: bounds.size.width / 2 + offset.x, y: bounds.size.height * 0.52 + offset.y)
                        }
                    } else {
                        Prism(moving: !reduced, engaged: editing)
                            .frame(width: min(66, size * 0.1), height: min(66, size * 0.1))
                            .position(x: bounds.size.width / 2, y: bounds.size.height * 0.29)
                    }
                }.contentShape(Rectangle()).onTapGesture { if editing { dismiss() } }
            }
        }.accessibilityHidden(true)
    }
}
