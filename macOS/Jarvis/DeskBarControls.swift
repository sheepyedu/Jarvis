import SwiftUI

// Adapted from Jarvis Studio’s reading toolbar (Glass.swift and GlassOptics.swift).
// Use a single lens per group, with the Studio Working theme's dimensions and timing.
private enum DeskBarMetrics {
    static let pressScale: CGFloat = 0.92
    static let hoverTime = 0.11
}

private struct DeskBarGroupKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var insideDeskBar: Bool {
        get { self[DeskBarGroupKey.self] }
        set { self[DeskBarGroupKey.self] = newValue }
    }
}

struct DeskBarGroup<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        HStack(spacing: 1) { content }
            .environment(\.insideDeskBar, true)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .modifier(DeskBarMaterial(shape: Capsule()))
            .deskMeasure("工具按钮组", .region)
    }
}

struct DeskBarButton: View {
    let symbol: String
    let title: String
    let keys: [String]
    let selected: Bool
    let action: () -> Void

    init(_ symbol: String, _ title: String, keys: [String] = [], selected: Bool = false,
         action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.keys = keys
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) { Image(deskIcon: symbol) }
            .deskBarControl(selected: selected)
            .accessibilityLabel(title)
            .deskTooltip(title, keys: keys)
    }
}

extension View {
    // Native segments inherit the window accent only while active. Keep page
    // selection neutral without changing keyboard focus or form pickers.
    func deskPageTabs() -> some View {
        pickerStyle(.segmented)
            .tint(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
            .deskHandCursor()
            .deskMeasure("分页标签", .control)
    }

    func deskBarControl(selected: Bool = false) -> some View {
        modifier(DeskBarControl(selected: selected))
            .deskMeasure("工具栏按钮", .control)
    }
}

private struct DeskBarControl: ViewModifier {
    @Environment(\.insideDeskBar) private var grouped
    let selected: Bool

    func body(content: Content) -> some View {
        let button = content.buttonStyle(DeskBarPress(selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
        if grouped {
            button
        } else {
            button.modifier(DeskBarMaterial(shape: Circle()))
        }
    }
}

private struct DeskBarMaterial<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reducedTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isEnabled) private var active

    private var dark: Bool { scheme == .dark }
    private var surface: Color { dark ? Color(red: 37/255, green: 38/255, blue: 42/255) : .white }
    private var responds: Bool { active && !reduced }

    func body(content: Content) -> some View {
        if reducedTransparency {
            content.background {
                shape.fill(surface)
                    .overlay(shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.45 : 0.16), lineWidth: 1))
                    .allowsHitTesting(false)
            }
        } else {
            lens(content).modifier(LensFinish(shape: shape, reacts: responds))
        }
    }

    private func lens(_ content: Content) -> some View {
        #if JARVIS_PREVIEW
        // The offscreen bitmap renderer cannot sample a WindowServer backdrop.
        content.background {
            shape.fill(surface.opacity(dark ? 0.94 : 0.95))
                .overlay {
                    shape.fill(LinearGradient(colors: [
                        .white.opacity(dark ? 0.105 : 0.75), .primary.opacity(dark ? 0.01 : 0.025),
                        .white.opacity(dark ? 0.02 : 0.54),
                    ], startPoint: .top, endPoint: .bottom))
                }.allowsHitTesting(false)
        }
        #else
        // Keep the platform ambient shadow inside the rim. Contact light is painted separately.
        content.glassEffect(.regular.interactive(responds), in: shape).clipShape(shape)
        #endif
    }
}

private struct DeskBarPress: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        PressContent(config: configuration, selected: selected)
    }
    private struct PressContent: View {
        let config: ButtonStyleConfiguration
        let selected: Bool
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) var reduce
        @Environment(\.isEnabled) var enabled
        var body: some View {
            config.label
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(selected ? Color(nsColor: .systemBlue) : Color.primary.opacity(0.86))
                .deskMeasure("工具栏图标", .glyph)
                .frame(width: 30, height: 30)
                .background(
                    Color.primary.opacity(config.isPressed ? 0.092 : hovering && enabled ? 0.055 : selected ? 0.09 : 0),
                    in: Capsule()
                )
                .contentShape(Capsule())
                .opacity(enabled ? 1 : 0.46)
                .scaleEffect(config.isPressed && !reduce ? 0.96 : 1)
                .preference(key: LensPressure.self, value: config.isPressed && enabled)
                .deskHandCursor()
                .onHover { hovering = $0 }
                .animation(reduce ? nil : .easeOut(duration: DeskBarMetrics.hoverTime), value: hovering)
                .animation(reduce ? nil : .snappy(duration: 0.2, extraBounce: 0.025), value: config.isPressed)
        }
    }
}

/// A group shares one lens. Its children report pressure without adding a drag
/// gesture, so keyboard activation, drag-out cancellation and native menus still work.
private struct LensPressure: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

private struct LensPose: Equatable {
    let scaleX: CGFloat
    let scaleY: CGFloat
    let lift: CGFloat

    init(pressed: Bool, nearby: Bool, enabled: Bool, amount: CGFloat) {
        let travel = enabled ? min(0.16, max(0, 1 - amount)) : 0
        scaleX = 1 + (pressed ? -0.19 : nearby ? 0.045 : 0) * travel
        scaleY = 1 + (pressed ? -0.72 : nearby ? 0.11 : 0) * travel
        lift = (pressed ? 7.5 : nearby ? -3.5 : 0) * travel
    }
}

/// The shadow is painted from the lens outline only. This avoids dark glyph halos
/// and bounds its footprint to the breathing space reserved around the toolbar.
private struct ContactLight<S: InsettableShape>: View {
    let shape: S
    let pressed: Bool
    let dark: Bool
    var body: some View {
        let room: CGFloat = 10
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: room, dy: room)
            guard rect.width > 0, rect.height > 0 else { return }
            let outline = shape.path(in: rect)
            context.clip(to: outline, options: .inverse)
            context.addFilter(.shadow(color: .black.opacity(dark ? 0.26 : 0.10),
                                      radius: pressed ? 1.25 : 2.6, y: pressed ? 0.6 : 1.45,
                                      options: .shadowOnly))
            context.fill(outline, with: .color(.black))
        }
        .padding(-room)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Small interactive controls only. Native Liquid Glass is responsible for the
/// backdrop and its refraction. The extra moving glint is local to this one rim.
private struct LensFinish<S: InsettableShape>: ViewModifier {
    let shape: S
    let reacts: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var pressure = false
    @State private var pointer: CGPoint?
    private var dark: Bool { scheme == .dark }
    private var live: Bool { reacts && !reduced }
    private var down: Bool { reacts && pressure }

    func body(content: Content) -> some View {
        let pose = LensPose(pressed: down, nearby: pointer != nil, enabled: live, amount: DeskBarMetrics.pressScale)
        content
            .background { ContactLight(shape: shape, pressed: down, dark: dark) }
            .overlay {
                ZStack {
                    shape.strokeBorder(
                        LinearGradient(stops: [
                            .init(color: .white.opacity(dark ? 0.34 : 0.96), location: 0.02),
                            .init(color: .primary.opacity(dark ? 0.08 : 0.11), location: 0.23),
                            .init(color: .white.opacity(dark ? 0.10 : 0.70), location: 0.54),
                            .init(color: .white.opacity(dark ? 0.16 : 0.94), location: 0.85),
                            .init(color: .black.opacity(dark ? 0.24 : 0.12), location: 1),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.85)
                    if contrast == .increased {
                        shape.strokeBorder(Color.primary.opacity(0.46), lineWidth: 1.25)
                    }
                    if live && (pointer != nil || down) {
                        glint
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            .scaleEffect(x: pose.scaleX, y: pose.scaleY)
            .offset(y: pose.lift)
            .onPreferenceChange(LensPressure.self) { pressure = $0 }
            .onContinuousHover { phase in
                guard live else { return }
                switch phase {
                case .active(let point): pointer = CGPoint(x: point.x.rounded(), y: point.y.rounded())
                case .ended: pointer = nil
                }
            }
            .onChange(of: live) { _, tracking in if !tracking { pointer = nil } }
            .animation(live ? .easeOut(duration: DeskBarMetrics.hoverTime) : nil, value: pointer != nil)
            .animation(live ? (down ? .smooth(duration: 0.105) : .spring(duration: 0.34, bounce: 0.34)) : nil,
                       value: down)
    }

    private var glint: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let x = min(max((pointer?.x ?? w * 0.5) / w, 0), 1)
            let y = min(max((pointer?.y ?? h * 0.5) / h, 0), 1)
            let point = UnitPoint(x: x, y: y)
            shape.fill(
                RadialGradient(colors: [.white.opacity(down ? 0.17 : (dark ? 0.047 : 0.095)), .clear],
                               center: point, startRadius: 0, endRadius: h * (down ? 1.55 : 1)))
            shape.strokeBorder(
                RadialGradient(colors: [.white.opacity(0.96), .white.opacity(0)],
                               center: point, startRadius: 0, endRadius: h * 1.12),
                lineWidth: down ? 1.8 : 1.1)
            // A faint second reflection travels on the opposite side of the curved rim.
            shape.strokeBorder(
                RadialGradient(colors: [Color(nsColor: .systemBlue).opacity(down ? 0.32 : 0.14), .clear],
                               center: UnitPoint(x: 1 - x, y: 1 - y), startRadius: 0, endRadius: h * 1.45),
                lineWidth: down ? 2.4 : 1)
        }.allowsHitTesting(false)
    }
}
