import JarvisMobileCore
import SwiftUI

enum DeskMode: String, CaseIterable, Identifiable {
    case chat, tasks, review, dream
    var id: Self { self }
    func name(_ en: Bool) -> String {
        switch self {
        case .chat: en ? "Chat" : "聊天"
        case .tasks: en ? "To-do" : "待办"
        case .review: en ? "Review" : "复盘"
        case .dream: en ? "Dreaming" : "整理"
        }
    }
    var icon: String {
        switch self {
        case .chat: "bubble.left"
        case .tasks: "checkmark.circle"
        case .review: "sun.horizon"
        case .dream: "moon.stars"
        }
    }
}

typealias Tone = MobileTone
typealias Appearance = MobileAppearance
typealias Category = MobileMemoryCategory

extension Color {
    static let paper = Color(
        uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.075, green: 0.082, blue: 0.106, alpha: 1)
                : UIColor(red: 0.980, green: 0.984, blue: 0.988, alpha: 1)
        })
    static let card = Color(
        uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.127, green: 0.139, blue: 0.166, alpha: 1) : .white })
}

extension Animation {
    static let glide = Animation.spring(duration: 0.36, bounce: 0.13)
}

@MainActor func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}

extension String {
    var clean: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension View {
    // Only the floating material layer uses glass. Reading surfaces stay opaque.
    func glass(_ radius: CGFloat = 24) -> some View {
        modifier(FloatingSurface(radius: radius))
    }

    @ViewBuilder func glassDisc(_ tint: Color? = nil) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(), in: .circle)
        } else {
            background(tint ?? .secondary.opacity(0.11), in: Circle())
        }
    }
    func tile(padding: CGFloat = 17) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(BriefingSurface())
    }
    func pill(_ color: Color = .secondary) -> some View {
        font(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 5).background(color.opacity(0.105), in: Capsule())
    }
    func actionStyle(_ intent: ActionIntent = .standard) -> some View {
        buttonStyle(CompactActionStyle(intent: intent))
    }
    func jarvisSheet() -> some View {
        modifier(SheetSurface())
    }
    func field() -> some View {
        padding(.horizontal, 14).frame(minHeight: 50)
            .background(.secondary.opacity(0.09), in: .rect(cornerRadius: 16))
    }
    func hitArea() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

private struct FloatingSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    let radius: CGFloat

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *), !reduce {
            content.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content.background(Color.card, in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.06), radius: 10, y: 4)
        }
    }
}

struct GlyphButton: View {
    let icon: String
    let title: String
    let action: () -> Void
    let floating: Bool
    init(_ icon: String, _ title: String, floating: Bool = false, action: @escaping () -> Void) {
        self.floating = floating
        self.icon = icon
        self.title = title
        self.action = action
    }
    var body: some View {
        Group {
            if #available(iOS 26, *), floating {
                Button(action: action) {
                    Image(systemName: icon).font(.body.weight(.medium)).frame(width: 23, height: 23)
                }.buttonBorderShape(.circle).buttonStyle(.glass).foregroundStyle(.primary)
            } else {
                Button(action: action) {
                    Image(systemName: icon).font(.system(size: 18, weight: .medium)).hitArea()
                }.buttonStyle(.plain)
            }
        }.hitArea().accessibilityLabel(title)
    }
}

struct PageTitle<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack {
            Text(title).font(.system(.largeTitle, design: .rounded, weight: .bold))
            Spacer()
            trailing
        }.padding(.horizontal, 20).padding(.vertical, 7)
    }
}

struct ScrollPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) { content }
                .padding(.horizontal, 17).padding(.vertical, 8)
        }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
    }
}

struct EmptyHint: View {
    let message: String
    init(_ message: String) { self.message = message }
    var body: some View {
        VStack(spacing: 14) {
            BriefingListArt()
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.vertical, 42).frame(maxWidth: .infinity)
    }
}

struct SheetHeader: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MobileAppStore.self) private var app
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        HStack {
            Text(title).font(.title2.bold())
            Spacer()
            GlyphButton("xmark", app.t("关闭", "Close"), floating: true) { dismiss() }
        }.padding(.horizontal, 20).padding(.top, 19).padding(.bottom, 6)
    }
}


// UIKit-backed sheets have their own presentation root. Resolve the preference again
// there so forms, pickers and the area outside scrollable content all share it.
private struct SheetSurface: ViewModifier {
    @Environment(MobileAppStore.self) private var app
    @Environment(\.colorScheme) private var inherited

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.paper.ignoresSafeArea())
            .presentationBackground(Color.paper)
            .presentationDragIndicator(.visible)
            .tint(app.accent)
            .environment(\.colorScheme, app.appearance.scheme ?? inherited)
            .preferredColorScheme(app.appearance.scheme)
    }
}

enum ActionIntent {
    case standard, approve, decline, alternate, creative
    func ink(dark: Bool) -> Color {
        switch self {
        case .standard:
            dark ? Color(red: 0.69, green: 0.84, blue: 1) : Color(red: 0.12, green: 0.28, blue: 0.52)
        case .approve:
            dark ? Color(red: 0.49, green: 0.91, blue: 0.78) : Color(red: 0.01, green: 0.37, blue: 0.29)
        case .decline:
            dark ? Color(red: 1, green: 0.68, blue: 0.68) : Color(red: 0.64, green: 0.16, blue: 0.20)
        case .creative:
            dark ? Color(red: 0.84, green: 0.76, blue: 1) : Color(red: 0.37, green: 0.22, blue: 0.60)
        case .alternate:
            dark ? Color(white: 0.85) : Color(white: 0.25)
        }
    }
}

private struct CompactActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceTransparency) private var reduce
    let intent: ActionIntent

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let stronger = contrast == .increased
        let color = enabled ? intent.ink(dark: dark) : Color.secondary
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let tint: Double = configuration.isPressed ? 0.21 : (intent == .alternate ? 0.045 : dark ? 0.095 : 0.075)
        let label = configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(stronger && enabled ? Color.primary : color)
            .padding(.horizontal, 15).padding(.vertical, 8)
            .frame(minHeight: 37)
        return Group {
            if #available(iOS 26, *), !reduce && !stronger && enabled {
                // Keep the material constant during presses and tab transitions.
                // The label supplies the action color, UIKit owns the highlight.
                label.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                label.background(shape.fill(color.opacity(tint)))
                    .overlay(shape.strokeBorder(color.opacity(stronger ? 0.68 : 0.23), lineWidth: stronger ? 1.5 : 0.8))
            }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct ActionRow<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 6) { actions }
        } else { actions }
    }
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { content }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) { content }
        }
    }
}
