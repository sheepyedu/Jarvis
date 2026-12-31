import AppKit
import SwiftUI

/// Resolve installed faces by PostScript name, including the variable font editions.
enum DeskFontFamily: String, CaseIterable {
    case system, miSans, vivoSans

    func title(chinese: Bool, englishUI: Bool) -> String {
        switch self {
        case .system: chinese ? (englishUI ? "PingFang SC" : "苹方") : "SF Pro"
        case .miSans: "MiSans"
        case .vivoSans: "vivo Sans"
        }
    }

    private var names: [String] {
        switch self {
        case .system: ["PingFangSC-Regular", "PingFangSC-Medium", "PingFangSC-Semibold", "PingFangSC-Semibold"]
        case .miSans: ["MiSansVF", "MiSansVF_Medium", "MiSansVF_Semibold", "MiSansVF_Bold"]
        case .vivoSans: ["vivoSans-Regular", "vivoSans-Medium", "vivoSans-Demibold", "vivoSans-Bold"]
        }
    }

    private var alternatives: [String] {
        switch self {
        case .system: []
        case .miSans: ["MiSans-Regular", "MiSans-Medium", "MiSans-Semibold", "MiSans-Bold"]
        case .vivoSans: ["vivoSansSCVF", "vivoSansSCVF-500", "vivoSansSCVF-600", "vivoSansSCVF-700"]
        }
    }

    var isInstalled: Bool { self == .system || face(at: 13, weight: 0) != nil }

    fileprivate func face(at size: CGFloat, weight: CGFloat) -> NSFont? {
        let index = weight > 0.35 ? 3 : weight > 0.26 ? 2 : weight > 0.12 ? 1 : 0
        if let font = NSFont(name: names[index], size: size) { return font }
        if !alternatives.isEmpty, let font = NSFont(name: alternatives[index], size: size) { return font }
        return index == 0 ? nil : face(at: size, weight: 0)
    }
}

struct DeskTypeface: Equatable {
    static let chineseKey = "jarvis.typeface.chinese"
    static let englishKey = "jarvis.typeface.english"
    var chinese: DeskFontFamily = .system
    var english: DeskFontFamily = .system

    // Both custom families include Han glyphs. Restrict the primary face so it
    // cannot consume the other language's glyphs before Core Text cascades.
    private static let latin = CharacterSet(charactersIn: "\u{0020}"..."\u{024f}")
        .union(CharacterSet(charactersIn: "\u{1e00}"..."\u{1eff}"))
        .union(CharacterSet(charactersIn: "\u{0300}"..."\u{036f}"))

    func font(for source: NSFont) -> NSFont {
        guard self != DeskTypeface(), !source.isFixedPitch else { return source }
        let traits = source.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weight = (traits?[.weight] as? NSNumber)?.doubleValue ?? 0
        let size = source.pointSize
        let primary = english == .system ? source : english.face(at: size, weight: weight) ?? source
        guard let cjk = chinese.face(at: size, weight: weight) ?? DeskFontFamily.system.face(at: size, weight: weight)
        else { return source }
        let descriptor = primary.fontDescriptor.addingAttributes([
            .characterSet: Self.latin, .cascadeList: [cjk.fontDescriptor]
        ])
        return NSFont(descriptor: descriptor, size: size) ?? source
    }

    // SwiftUI can measure just the Latin face even when Core Text uses the
    // Chinese fallback. Both runs share a baseline, so reserve each extreme.
    func minimumLineHeight(for source: NSFont) -> CGFloat {
        let primary = font(for: source)
        let han = CTFontCreateForString(primary, "汉" as CFString, CFRangeMake(0, 1)) as NSFont
        let above = max(source.ascender, primary.ascender, han.ascender)
        let below = max(-source.descender, -primary.descender, -han.descender)
        let leading = max(source.leading, primary.leading, han.leading)
        return ceil(above + below + max(0, leading))
    }

    // Scale with the actual point size of each label, including titles and
    // captions inside a group that inherits the menu or window font.
    var lineHeightMultiple: CGFloat? {
        guard self != DeskTypeface() else { return nil }
        let base = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return minimumLineHeight(for: base) / base.pointSize
    }

    func apply(to text: NSMutableAttributedString) {
        guard self != DeskTypeface() else { return }
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let original = value as? NSFont, !original.isFixedPitch else { return }
            let resolved = font(for: original)
            text.addAttribute(.font, value: resolved, range: range)
            if original.fontDescriptor.symbolicTraits.contains(.italic),
               !resolved.fontDescriptor.symbolicTraits.contains(.italic) {
                text.addAttribute(.obliqueness, value: 0.18, range: range)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var deskTypeface = DeskTypeface()
}

private struct DeskTypography: ViewModifier {
    @AppStorage(DeskTypeface.chineseKey) private var chinese = DeskFontFamily.system
    @AppStorage(DeskTypeface.englishKey) private var english = DeskFontFamily.system

    @Environment(\.fontResolutionContext) private var context

    func body(content: Content) -> some View {
        let faces = DeskTypeface(chinese: chinese, english: english)
        let multiple = faces.lineHeightMultiple
        content.environment(\.deskTypeface, faces)
            .transformEnvironment(\.lineHeight) { height in
                if height == nil, let multiple { height = .multiple(factor: multiple) }
            }
            .transformEnvironment(\.font) { font in
                guard faces != DeskTypeface() else { return }
                let source = (font ?? .body).resolve(in: context).ctFont as NSFont
                font = Font(faces.font(for: source))
            }
    }
}

private struct DeskFont: ViewModifier {
    let base: Font
    @Environment(\.deskTypeface) private var faces
    @Environment(\.fontResolutionContext) private var context

    func body(content: Content) -> some View {
        content.font(faces == DeskTypeface() ? base : Font(faces.font(for: base.resolve(in: context).ctFont as NSFont)))
    }
}

extension View {
    func deskTypography() -> some View { modifier(DeskTypography()) }
    func deskFont(_ base: Font) -> some View { modifier(DeskFont(base: base)) }
}
