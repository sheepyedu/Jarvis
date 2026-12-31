import AppKit
import SwiftUI

struct ReplyTablePage: Equatable {
    let rows: [[AttributedString]]
    let alignments: [WorkMarkdown.Table.Alignment]
    let widths: [CGFloat]
}

/// One native selection covers every cell on the visible page. AppKit
/// handles wrapping, row height, hit testing and dragging in both directions.
final class ReplyTableTextView: TranscriptTextView {
    private var page: ReplyTablePage?
    private var style: TextOptions?
    private var columnBreaks: [Int] = []
    private var rowFrames: [NSRect] = []
    private(set) var pageSize: CGSize = .zero

    func update(_ page: ReplyTablePage, options: TextOptions, environment: EnvironmentValues) {
        guard self.page != page || style != options,
              let container = textContainer, let manager = layoutManager else { return }
        self.page = page
        style = options
        let width = page.widths.reduce(0, +)
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        let table = NSTextTable()
        table.numberOfColumns = page.widths.count
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.setContentWidth(100, type: .percentageValueType)
        let text = NSMutableAttributedString()
        columnBreaks.removeAll(keepingCapacity: true)
        var rowEnds: [(cell: NSTextTableBlock, offset: Int)] = []
        for (row, values) in page.rows.enumerated() {
            let font = Font.system(size: options.points, weight: row == 0 ? .semibold : .regular).monospacedDigit()
            let face = font.resolve(in: environment.fontResolutionContext).ctFont as NSFont
            for (col, value) in values.enumerated() {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: col, columnSpan: 1)
                cell.setContentWidth(page.widths[col] - 24, type: .absoluteValueType)
                cell.setWidth(12, type: .absoluteValueType, for: .padding)
                for edge in [NSRectEdge.minY, .maxY] {
                    cell.setWidth(9, type: .absoluteValueType, for: .padding, edge: edge)
                }
                let paragraph = options.paragraph(options.points)
                paragraph.textBlocks = [cell]
                switch page.alignments[col] {
                case .right: paragraph.alignment = .right
                case .center: paragraph.alignment = .center
                default: paragraph.alignment = .left
                }
                let body = options.supportsFiles && value.runs.contains(where: { $0[ChatFileSource.self] != nil })
                    ? ChatRichParagraph.linkedText(value).0 : value
                text.append(options.richText(body.sizingInlineCode(options.points), font: font,
                                             style: paragraph, environment: environment))
                if col + 1 < values.count {
                    columnBreaks.append(text.length)
                } else {
                    rowEnds.append((cell, text.length))
                }
                // Even an empty last cell needs a paragraph to participate in layout.
                text.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraph, .font: face]))
            }
        }
        replaceTail(from: 0, with: text)
        manager.ensureLayout(for: container)
        // Measure through the last cell, excluding the trailing empty line.
        rowFrames = rowEnds.map { cell, offset in
            let glyph = manager.glyphIndexForCharacter(at: offset)
            let rect = manager.boundsRect(for: cell, at: glyph, effectiveRange: nil)
            return NSRect(x: 0, y: rect.minY, width: width, height: rect.height)
        }
        pageSize = CGSize(width: width, height: ceil(rowFrames.last?.maxY ?? 0))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // AppKit can omit cell backgrounds when the table is horizontally
        // clipped. Paint the row decoration once behind the native selection.
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        for (row, rect) in rowFrames.enumerated() where rect.intersects(dirtyRect) {
            if row.isMultiple(of: 2) {
                NSColor.labelColor.withAlphaComponent(row == 0 ? 0.065 : 0.022).setFill()
                rect.fill()
            }
            if row > 0 {
                NSColor.labelColor.withAlphaComponent(0.09).setFill()
                NSRect(x: 0, y: rect.minY, width: rect.width, height: pixel).fill()
            }
        }
        super.draw(dirtyRect)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        let range = selectedRange()
        let source = string as NSString
        let copy = NSMutableString(string: source.substring(with: range))
        // Convert only inter-cell breaks, keeping real line breaks inside cells.
        for offset in columnBreaks where NSLocationInRange(offset, range) {
            copy.replaceCharacters(in: NSRange(location: offset - range.location, length: 1), with: "\t")
        }
        if NSMaxRange(range) == source.length, copy.length > 0 {
            copy.deleteCharacters(in: NSRange(location: copy.length - 1, length: 1))
        }
        return board.setString(copy as String, forType: .string)
    }
}
