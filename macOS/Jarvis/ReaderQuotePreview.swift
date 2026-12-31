import AppKit
import SwiftUI

/// A single read-only document. The reader loads only while this panel is open.
struct ReaderQuotePreview: View {
    let markdown: String
    let english: Bool

    @Environment(\.deskDismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.deskTypeface) private var fonts
    @AppStorage(ChatTypography.key) private var size = ChatTypography.defaultSize
    @State private var ready = false
    @State private var failed = false

    private var page: ReaderPage {
        let family = "\(fonts.english.rawValue)-latin, \(fonts.chinese.rawValue)-cjk, -apple-system, sans-serif"
        let settings = ReaderSettings(en: english, dark: scheme == .dark,
            points: ChatTypography.sizes.contains(size) ? size : ChatTypography.defaultSize,
            family: family, root: nil, projects: [])
        return ReaderPage(session: "quote", settings: settings, rows: [ReaderRow(id: "quote", text: markdown)],
                          offset: 0, highlight: "", jump: nil, fraction: 0, bottom: 0, quotePreview: true)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(english ? "Quote preview" : "引用预览")
                    .deskFont(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                DeskPanelClose(english ? "Close" : "关闭") { dismiss() }
            }
            .padding(.leading, DeskSurfaceStyle.contentInset)
            .padding(.trailing, DeskSurfaceStyle.closeInset)
            .frame(height: 54)
            if failed {
                DeskScrollView {
                    Text(verbatim: markdown).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, DeskSurfaceStyle.contentInset)
                }
            } else {
                ReaderSurface(page: page, active: true) { event in
                    switch event.action {
                    case "copy":
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(event.value, forType: .string)
                    case "ready": ready = true
                    case "failed": failed = true
                    default: break
                    }
                }
                .overlay {
                    if !ready { TranscriptLoading(english: english).allowsHitTesting(false) }
                }
            }
        }
        .frame(width: 560, height: 350)
    }
}
