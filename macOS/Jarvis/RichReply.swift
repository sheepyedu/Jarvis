import AppKit
import SwiftUI

/// A single selection and text storage cover the entire reply. Only controls
/// that need their own gestures (scrolling, paging, previews) have a SwiftUI
/// view over their attachment. They keep the original environment and identity.
struct RichReply: View {
    let blocks: [WorkMarkdown.Block]
    let english: Bool
    let points: CGFloat
    var preview: Int?
    var streaming = false
    var gap: CGFloat = 9

    @State private var heights: [Int: CGFloat] = [:]
    @State private var frames: [Int: CGRect] = [:]

    var body: some View {
        if blocks.count == 1, let block = blocks.first, case .literal(let source) = block.content {
            // The oversized-document fallback still uses one native reader per page.
            WorkSourcePages(source: source, english: english)
        } else {
            document
        }
    }

    private var document: some View {
        let components = blocks.filter(\.usesReplyAttachment)
        let quotes = blocks.filter { $0.nest.quote && !$0.usesReplyAttachment }
        return TranscriptText(content: .markdown(blocks, english: english, heights: heights, gap: gap),
                              points: points, frames: $frames)
            .frame(maxWidth: .infinity, alignment: .leading)
            .deskMeasure("回复正文", .label)
            .background(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(quotes) { block in
                        if let frame = frames[block.id] {
                            block.nest.quoteBackground
                                .frame(height: frame.height)
                                .offset(y: frame.minY)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                // A top-aligned overlay does not contribute its height twice.
                ZStack(alignment: .topLeading) {
                    ForEach(components) { block in
                        WorkParagraph(block: block, english: english, preview: preview == block.id,
                                      streaming: streaming, chatSize: points)
                            .equatable()
                            .environment(\.insideReplyAttachment, true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                                if height > 0 { heights[block.id] = height }
                            }
                            .offset(y: frames[block.id]?.minY ?? 0)
                            .opacity(frames[block.id] == nil ? 0 : 1)
                            .allowsHitTesting(frames[block.id] != nil)
                    }
                }
            }
    }
}

extension EnvironmentValues {
    @Entry var insideReplyAttachment = false
}

private extension WorkMarkdown.Block {
    var usesReplyAttachment: Bool {
        switch content {
        case .prose(let value, _):
            return InlineMath.contains(value) || value.runs.contains { $0[ChatImageSource.self] != nil }
        case .snippet, .table, .literal, .rule: return true
        }
    }

    /// Plain-text representation for a native selection spanning an attachment.
    /// No serialized view, U+FFFC or private file locator goes to the clipboard.
    var attachmentText: String {
        switch content {
        case .snippet(let snippet): return snippet.code.hasSuffix("\n") ? String(snippet.code.dropLast()) : snippet.code
        case .table(let table):
            return table.rows.map { row in row.map { String($0.characters) }.joined(separator: "\t") }
                .joined(separator: "\n")
        case .prose(let value, _): return String(value.characters)
        case .rule: return "—"
        case .literal(let value): return value
        }
    }
}

enum TranscriptContent {
    case plain(AttributedString, secondary: Bool)
    case markdown([WorkMarkdown.Block], english: Bool, heights: [Int: CGFloat], gap: CGFloat)
    case table(ReplyTablePage)
}

struct TranscriptText: NSViewRepresentable {
    let content: TranscriptContent
    let points: CGFloat
    var frames: Binding<[Int: CGRect]>?

    func makeNSView(context: Context) -> TranscriptTextView {
        let view: TranscriptTextView
        if case .table = content {
            // NSTextTableBlock requires compatibility layout. Isolate it to
            // this page so the surrounding reply never leaves TextKit 2.
            view = ReplyTableTextView(usingTextLayoutManager: false)
            view.identifier = .init("chat.table")
        } else {
            view = TranscriptTextView(usingTextLayoutManager: true)
            if context.environment.insideReplyAttachment { view.identifier = .init("chat.attachment") }
        }
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = !(view is ReplyTableTextView)
        view.textContainer?.heightTracksTextView = false
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand, .foregroundColor: NSColor.linkColor]
        return view
    }

    func updateNSView(_ view: TranscriptTextView, context: Context) {
        let env = context.environment
        view.frames = frames
        let root = env.chatMediaRoot
        let remote = env.chatRemoteContext
        let projects = env.chatProjectRoots
        let open = env.openURL
        let mediaRoot = remote.map { StableDigest.remoteMarker($0.serverID, $0.workspacePath) } ?? root
        let options = TextOptions(points: points, typeface: env.deskTypeface,
                                  font: env.font ?? .system(size: points), limit: env.lineLimit,
                                  alignment: env.multilineTextAlignment, supportsFiles: mediaRoot != nil)
        let english: Bool
        switch content {
        case .table(let page):
            english = JarvisLanguage.english
            (view as? ReplyTableTextView)?.update(page, options: options, environment: env)
        case .plain(let value, let secondary):
            english = JarvisLanguage.english
            view.updatePlain(value, secondary: secondary, options: options, environment: env)
        case .markdown(let blocks, let en, let heights, let gap):
            english = en
            view.updateReply(blocks, english: english, heights: heights, gap: gap, options: options, environment: env)
        }
        view.open = { link in
            if let file = (link as? ReplyFileLink)?.file, let mediaRoot {
                let base = remote == nil ? file.base(mediaRoot, projects: projects) : mediaRoot
                ChatPreviewWindows.shared.show(file, in: base, en: english, remote: remote)
            } else if let url = link as? URL, WorkMarkdown.permitted(url) {
                open(url)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TranscriptTextView, context: Context) -> CGSize? {
        if let table = view as? ReplyTableTextView { return table.pageSize }
        let width = min(1_000_000, max(1, proposal.width ?? 1_000_000))
        // Allow for paragraph breaks in a folded reply, then measure only
        // the lines that fit. Hidden paragraphs must not push Expand down.
        let limit = context.environment.lineLimit.map { lines in
            let height = CGFloat(lines) * points * ChatTypography.leading
            guard case .markdown(let blocks, _, _, _) = content else { return height }
            let breaks = max(0, min(lines, blocks.count) - 1)
            return height + CGFloat(breaks) * ChatTypography.paragraphSpacing(at: points)
        }
        let constraint = CGSize(width: width, height: limit ?? .greatestFiniteMagnitude)
        guard let measured = view.measuredText(fitting: constraint) else { return nil }
        let height = min(constraint.height, max(1, measured.height))
        if case .markdown = content { return CGSize(width: width, height: height) }
        return CGSize(width: min(width, ceil(measured.width)), height: height)
    }
}

/// NSLink supports arbitrary objects. A local link is never an actionable URL.
private final class ReplyFileLink: NSObject {
    let file: TranscriptFile
    init(_ file: TranscriptFile) { self.file = file }
}

struct TextOptions: Equatable {
    let points: CGFloat
    let typeface: DeskTypeface
    let font: Font
    let limit: Int?
    let alignment: TextAlignment
    let supportsFiles: Bool

    func paragraph(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        // Reserve room for both faces inside the line box. TextKit adds
        // lineSpacing between lines, so it cannot protect the first and last.
        let standard = (size * 1.3 * 2).rounded() / 2
        style.minimumLineHeight = typeface == DeskTypeface() ? standard :
            max(standard, typeface.minimumLineHeight(for: .systemFont(ofSize: size, weight: weight)))
        style.maximumLineHeight = style.minimumLineHeight
        style.lineSpacing = max(0, size * ChatTypography.leading - style.minimumLineHeight)
        switch alignment {
        case .center: style.alignment = .center
        case .trailing: style.alignment = .right
        default: style.alignment = .natural
        }
        return style
    }

    func richText(_ value: AttributedString, font: Font, style: NSParagraphStyle,
                  secondary: Bool = false, environment: EnvironmentValues) -> NSMutableAttributedString {
        let rich = NSMutableAttributedString(string: String(value.characters))
        for run in value.runs {
            let range = NSRange(run.range, in: value)
            let intent = run.inlinePresentationIntent ?? []
            var face = run.font ?? font
            if intent.contains(.stronglyEmphasized) { face = face.bold() }
            if intent.contains(.emphasized) { face = face.italic() }
            let color = run.appKit.foregroundColor ?? run.swiftUI.foregroundColor.map(NSColor.init)
            var attributes: [NSAttributedString.Key: Any] = [
                .paragraphStyle: style,
                .foregroundColor: color ?? (secondary ? NSColor.secondaryLabelColor : NSColor.labelColor),
                .font: face.resolve(in: environment.fontResolutionContext).ctFont as NSFont
            ]
            if let bg = run.swiftUI.backgroundColor { attributes[.backgroundColor] = NSColor(bg) }
            if run.swiftUI.strikethroughStyle != nil { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = run.link, WorkMarkdown.permitted(url) { attributes[.link] = url }
            if supportsFiles, let path = run[ChatFileSource.self], let file = TranscriptFile.parse(path) {
                attributes[.link] = ReplyFileLink(file)
            }
            rich.addAttributes(attributes, range: range)
        }
        typeface.apply(to: rich)
        return rich
    }
}

/// Selection, word and paragraph boundaries, cursor tracking and dragging
/// belong to NSTextView. Keep the same layout stack for the view's lifetime.
class TranscriptTextView: NSTextView {
    fileprivate var frames: Binding<[Int: CGRect]>?
    fileprivate var open: ((Any) -> Void)?
    private var options: TextOptions?
    private var plain: AttributedString?
    private var secondary = false
    private var english = false
    private var gap: CGFloat = 0
    private var parts: [Part] = []
    private var attachments: [Part] = []
    private var outsideClick: Any?
    private var selectionObserver: NSObjectProtocol?
    private var lastFrames: [Int: CGRect] = [:]
    private var positioned: [Int] = []
    private var positionedSize: CGSize?
    private final class Measurement {
        let constraint: CGSize
        var size: CGSize?
        var blockEnds: [CGFloat] = []

        init(_ constraint: CGSize) { self.constraint = constraint }
    }
    private var measurements: [Measurement] = []

    // SwiftUI can ask for the same sizes again while scrolling. Keep the
    // actual width and a few speculative proposals local to this reader.
    fileprivate func measuredText(fitting constraint: CGSize) -> CGSize? {
        let entry: Measurement
        if let hit = measurements.first(where: { $0.constraint == constraint }) {
            if let size = hit.size { return size }
            entry = hit
        } else {
            entry = Measurement(constraint)
            if measurements.count == 4 { measurements.removeFirst() }
            measurements.append(entry)
        }
        guard let store = textStorage else { return nil }
        let drawing: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        if parts.isEmpty || options?.limit != nil {
            // A folded message has a single line budget across all paragraphs.
            entry.size = store.boundingRect(with: constraint, options: drawing).size
        } else {
            // Each block starts on its own line. Preserve finished blocks at
            // this width even as the last Markdown paragraph keeps growing.
            for index in entry.blockEnds.count..<parts.count {
                let part = parts[index]
                let end = index + 1 < parts.count ? parts[index + 1].offset - 1 : store.length
                let height: CGFloat
                if let reserved = part.height {
                    height = reserved
                } else {
                    let text = store.attributedSubstring(from: NSRange(part.offset..<end))
                    height = text.boundingRect(with: constraint, options: drawing).height
                }
                var y = entry.blockEnds.last ?? 0
                if part.offset > 0 {
                    // TextKit 2 adds both spaces above the incoming paragraph.
                    // A standalone boundingRect omits them, including for attachments.
                    let current = store.attribute(.paragraphStyle, at: part.offset, effectiveRange: nil) as? NSParagraphStyle
                    y += (current?.lineSpacing ?? 0) + (current?.paragraphSpacingBefore ?? 0)
                }
                entry.blockEnds.append(y + height)
            }
            entry.size = CGSize(width: constraint.width, height: entry.blockEnds.last ?? 0)
        }
        return entry.size
    }

    private func invalidateMeasurements(keeping prefix: Int = 0) {
        for entry in measurements {
            entry.size = nil
            if prefix < entry.blockEnds.count { entry.blockEnds.removeSubrange(prefix...) }
        }
        // Appending prose after a table or code block leaves its frame intact.
        if prefix == 0 || lastFrames.count != positioned.count || (positioned.last ?? -1) >= prefix {
            positionedSize = nil
        }
        needsLayout = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateMeasurements()
    }

    private struct Part {
        let block: WorkMarkdown.Block
        let offset: Int
        let height: CGFloat?

        func margins(at points: CGFloat, gap: CGFloat) -> (top: CGFloat, bottom: CGFloat) {
            switch block.content {
            case .prose(_, let level) where level > 0:
                // H1 through H4+ use 1.75, 1.5, 1.25 and 1 em above.
                // Keep the heading closer to the content it introduces.
                let top = (points * (2 - CGFloat(min(level, 4)) / 4)).rounded()
                return (top, top / 2)
            case .snippet, .table:
                return (points, points)
            default:
                let space = height != nil || block.nest.quote ? gap : ChatTypography.paragraphSpacing(at: points)
                return (space, space)
            }
        }
    }

    private func configure(_ style: TextOptions) {
        options = style
        textContainer?.maximumNumberOfLines = style.limit ?? 0
        textContainer?.lineBreakMode = style.limit == nil ? .byWordWrapping : .byTruncatingTail
    }

    fileprivate func updatePlain(_ value: AttributedString, secondary: Bool,
                                 options: TextOptions, environment: EnvironmentValues) {
        guard self.options != options || plain != value || self.secondary != secondary else { return }
        configure(options)
        self.secondary = secondary
        plain = value
        parts.removeAll()
        attachments.removeAll()
        positioned.removeAll()
        replaceTail(from: 0, with: options.richText(value, font: options.font, style: options.paragraph(options.points),
                                                   secondary: secondary, environment: environment))
    }

    fileprivate func updateReply(_ blocks: [WorkMarkdown.Block], english: Bool, heights: [Int: CGFloat],
                                 gap: CGFloat, options: TextOptions, environment: EnvironmentValues) {
        // StreamingMarkdown reuses finished blocks. Apply only the changed tail
        // to the existing storage, including the separator when appending.
        var first = 0
        if self.options == options && plain == nil && self.english == english && self.gap == gap {
            while first < min(parts.count, blocks.count) {
                let old = parts[first]
                guard old.block == blocks[first],
                      old.height == nil || old.height == (heights[old.block.id] ?? 32) else { break }
                first += 1
            }
            if first == blocks.count && first == parts.count { return }
            if first == min(blocks.count, parts.count) { first = max(0, first - 1) }
        } else {
            configure(options)
            plain = nil
            self.english = english
            self.gap = gap
        }
        let start = first < parts.count ? parts[first].offset : 0
        parts.removeSubrange(first...)
        let tail = NSMutableAttributedString()
        for index in first..<blocks.count {
            let block = blocks[index]
            let height = block.usesReplyAttachment ? heights[block.id] ?? 32 : nil
            let part = Part(block: block, offset: start + tail.length, height: height)
            // Collapse adjacent margins into the following paragraph. A streaming
            // append never has to add trailing space to an already laid-out block.
            let before = parts.last.map { previous in
                max(previous.margins(at: options.points, gap: gap).bottom,
                    part.margins(at: options.points, gap: gap).top)
            } ?? 0
            let paragraph = options.format(block, height: height, before: before,
                                           english: english, environment: environment)
            if index + 1 < blocks.count, paragraph.length > 0 {
                paragraph.append(NSAttributedString(string: "\n", attributes: [
                    .paragraphStyle: paragraph.attribute(.paragraphStyle, at: paragraph.length - 1,
                                                          effectiveRange: nil) ?? options.paragraph(options.points),
                    .font: NSFont.systemFont(ofSize: height == nil ? options.points : 1)
                ]))
            }
            tail.append(paragraph)
            parts.append(part)
        }
        attachments = parts.filter { $0.height != nil }
        positioned = parts.indices.filter { parts[$0].height != nil || parts[$0].block.nest.quote }
        replaceTail(from: start, with: tail, keeping: first)
    }

    func replaceTail(from start: Int, with replacement: NSAttributedString, keeping prefix: Int = 0) {
        guard let store = textStorage else { return }
        let selection = selectedRange()
        let end = NSMaxRange(selection)
        let keep = selection.length > 0 && end <= store.length && end <= start + replacement.length &&
            (end <= start || (store.string as NSString).substring(with: NSRange(max(start, selection.location)..<end)) ==
             (replacement.string as NSString).substring(with: NSRange(max(0, selection.location - start)..<(end - start))))
        store.replaceCharacters(in: NSRange(start..<store.length), with: replacement)
        invalidateMeasurements(keeping: prefix)
        if keep && selectedRange() != selection { setSelectedRange(selection) }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, let manager = textLayoutManager else { return }
        // Only a trailing quote is clipped to the bottom of the reader.
        let clipsQuote = positioned.last == parts.indices.last && parts.last?.block.nest.quote == true
        let size = CGSize(width: bounds.width, height: clipsQuote ? bounds.height : 0)
        guard positionedSize != size else { return }

        let shown = bounds.intersection(visibleRect)
        let viewport = manager.textViewportLayoutController
        let needsFrames = frames != nil && (!positioned.isEmpty || !lastFrames.isEmpty)
        // A cold jump can also land partly beyond TextKit's estimated end.
        let missingTail = !shown.isEmpty && shown.minY > 0 &&
            (!viewport.viewportBounds.intersects(shown) || manager.usageBoundsForTextContainer.maxY + 1 < shown.maxY)
        guard needsFrames || missingTail else { return }

        // Resolving a code block or table changes which characters occupy the
        // same visible rectangle. Refresh the range *after* resolving heights,
        // even if the viewport bounds already cover the entire visible area.
        manager.ensureLayout(for: manager.documentRange)
        if !shown.isEmpty { viewport.layoutViewport() }
        guard needsFrames, let frames, let content = manager.textContentManager else {
            positionedSize = size
            return
        }
        var next = [Int: CGRect]()
        for index in positioned {
            let item = parts[index]
            guard let location = content.location(content.documentRange.location, offsetBy: item.offset),
                  let fragment = manager.textLayoutFragment(for: location), let line = fragment.textLineFragments.first else { continue }
            let y = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY
            if let height = item.height {
                next[item.block.id] = CGRect(x: 0, y: y, width: bounds.width, height: height)
            } else {
                // A quoted callout may cover several paragraphs. Its decoration
                // follows the laid-out text, never a second copy of the glyphs.
                let end = index + 1 < parts.count ? parts[index + 1].offset : (textStorage?.length ?? 0)
                guard let last = content.location(content.documentRange.location, offsetBy: end - 1),
                      let bottom = manager.textLayoutFragment(for: last)?.layoutFragmentFrame.maxY else { continue }
                let top = max(0, y - 5)
                next[item.block.id] = CGRect(x: 0, y: top, width: bounds.width,
                                           height: max(0, min(bounds.height, bottom + 3) - top))
            }
        }
        if next.count == positioned.count { positionedSize = size }
        guard next != lastFrames else { return }
        lastFrames = next
        DispatchQueue.main.async { [weak self] in
            guard self?.lastFrames == next, frames.wrappedValue != next else { return }
            frames.wrappedValue = next
        }
    }

    // Let AppKit copy ordinary rich text as usual. For a selection containing
    // controls, export their text rather than a blank object replacement glyph.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let range = selectedRange()
        if attachments.contains(where: { NSLocationInRange($0.offset, range) }) { return [.string] }
        return super.writablePasteboardTypes
    }

    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let range = selectedRange()
        let included = attachments.filter { NSLocationInRange($0.offset, range) }
        guard type == .string, !included.isEmpty else { return super.writeSelection(to: board, type: type) }
        let text = NSMutableString(string: (string as NSString).substring(with: range))
        for item in included.reversed() {
            text.replaceCharacters(in: NSRange(location: item.offset - range.location, length: 1),
                                   with: item.block.attachmentText)
        }
        return board.setString(text as String, forType: .string)
    }

    override func clicked(onLink link: Any, at charIndex: Int) { open?(link) }

    // Avoid bypassing the application's URL confirmation in the system link menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if let store = textStorage, index <= store.length {
            for i in max(0, index - 1)...index where i < store.length {
                if store.attribute(.link, at: i, effectiveRange: nil) != nil { return nil }
            }
        }
        return super.menu(for: event)
    }

    // SwiftUI can expose the whole hosting view as this reader's visibleRect.
    // Only clicks delivered to this reader belong to its native selection.
    private func ownsClick(_ point: NSPoint, in window: NSWindow) -> Bool {
        guard bounds.contains(convert(point, from: nil)), let root = window.contentView else { return false }
        let location = root.superview?.convert(point, from: nil) ?? point
        guard let hit = root.hitTest(location) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }

    // A native selection can change without the hosting window changing
    // first responder. Track only while there is a selection to dismiss.
    private func trackSelection() {
        guard selectedRange().length > 0 else {
            stopTrackingSelection()
            return
        }
        guard outsideClick == nil else { return }
        outsideClick = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let self, let window = self.window, event.window === window,
               !event.modifierFlags.contains(.control),
               !self.ownsClick(event.locationInWindow, in: window) {
                self.clearSelection()
            }
            return event
        }
    }

    private func stopTrackingSelection() {
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        clearSelection()
        return true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        selectionObserver = nil
        stopTrackingSelection()
        if newWindow == nil { clearSelection() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        selectionObserver = NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: self, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackSelection() }
        }
        trackSelection()
    }

    private func clearSelection() {
        let range = selectedRange()
        if range.length > 0 { setSelectedRange(NSRange(location: range.location, length: 0)) }
    }

}

private extension TextOptions {
    func format(_ block: WorkMarkdown.Block, height: CGFloat?, before: CGFloat,
                english: Bool, environment: EnvironmentValues) -> NSMutableAttributedString {
        guard height == nil, case .prose(let value, let level) = block.content else {
            let height = height ?? 32
            let attachment = NSTextAttachment()
            attachment.bounds = CGRect(x: 0, y: 0, width: 1, height: height)
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = height
            style.maximumLineHeight = height
            style.paragraphSpacingBefore = before
            let result = NSMutableAttributedString(attachment: attachment)
            result.addAttributes([.paragraphStyle: style, .font: NSFont.systemFont(ofSize: 1)],
                                 range: NSRange(location: 0, length: 1))
            return result
        }

        let size = points + (level == 1 ? 8 : level == 2 ? 4 : level == 3 ? 2 : 0)
        let font: Font = level == 0 ? .system(size: points) :
            .system(size: size, weight: level == 1 ? .bold : .semibold, design: level <= 2 ? .rounded : .default)
        let style = paragraph(size, weight: level == 0 ? .regular : (level == 1 ? .bold : .semibold))
        let nest = block.nest
        let left = CGFloat(min(7, max(0, nest.depth - 1))) * 21 + (nest.quote ? 13 : 0)
        style.firstLineHeadIndent = left
        style.headIndent = left
        if nest.quote { style.tailIndent = -13 }
        let rich = NSMutableAttributedString()
        if let marker = nest.marker {
            let prefix: String
            var ink = NSColor.secondaryLabelColor
            switch marker {
            case .bullet: prefix = nest.depth > 1 ? "◦" : "•"
            case .ordinal(let ordinal): prefix = "\(ordinal)."
            case .task(let done):
                prefix = done ? "☑" : "○"
                if done { ink = .systemGreen }
            case .continuation: prefix = ""
            }
            let markerFont = NSFont.monospacedDigitSystemFont(ofSize: points, weight: .medium)
            let advance = (prefix as NSString).size(withAttributes: [.font: markerFont]).width
            style.headIndent += max(25, ceil(advance) + 7)
            style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
            if prefix.isEmpty {
                style.firstLineHeadIndent = style.headIndent
            } else {
                style.firstLineHeadIndent = style.headIndent - 7 - ceil(advance)
                rich.append(NSAttributedString(string: prefix + "\t", attributes: [
                    .font: markerFont, .foregroundColor: ink, .paragraphStyle: style
                ]))
            }
        }
        if let label = nest.callout {
            rich.append(NSAttributedString(string: label.title(english) + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: points, weight: .semibold),
                .foregroundColor: NSColor(label.color), .paragraphStyle: style
            ]))
        }
        let body = supportsFiles && value.runs.contains(where: { $0[ChatFileSource.self] != nil })
            ? ChatRichParagraph.linkedText(value).0 : value
        rich.append(richText(body.sizingInlineCode(size), font: font, style: style, environment: environment))
        if rich.length == 0 {
            rich.append(NSAttributedString(string: "\u{200B}", attributes: [.paragraphStyle: style]))
        }
        // Markdown soft breaks and <br> are newlines inside this block. Only
        // the first native paragraph starts a new Markdown paragraph.
        if before > 0, let first = style.mutableCopy() as? NSMutableParagraphStyle {
            first.paragraphSpacingBefore = before
            let range = (rich.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
            rich.addAttribute(.paragraphStyle, value: first, range: range)
        }
        return rich
    }
}
