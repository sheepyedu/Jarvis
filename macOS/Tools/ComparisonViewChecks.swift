import AppKit
import SwiftUI

/// Render a real sheet and its interactive content with local synthetic data.
/// Supply a temporary output directory as the only optional argument.
@main @MainActor enum ComparisonViewChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Compare-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let home = root.appendingPathComponent("desktop")
        let day = Calendar.current.startOfDay(for: Date())
        let file = DreamComparisonData.file(home: home, day: day)
        precondition(file.lastPathComponent == "replay-\(DreamHistory.stamp(day))-compare.json")
        try fm.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let out = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? root
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        func payload(_ days: Int) -> [String: Any] {
            let records = [
                [
                    "category": "people", "title": "小羽 · 展览策划", "private": true,
                    "body": "已确认展览路线和画册印刷方案。下周讨论场地布置。",
                ] as [String: Any],
                [
                    "category": "people", "title": "摄影师 · Nora", "private": false,
                    "body": "Photographer for the river project. Preparing a contact sheet of the night scenes.",
                ],
                [
                    "category": "projects", "title": "River project", "private": false,
                    "body": String(repeating: "The selection is ready for its first review. ", count: 72),
                ],
                ["category": "tasks", "title": "选择相纸", "private": false, "body": "核实库存，确认交付时间。"],
                [
                    "category": "knowledge", "title": "Proofing", "private": false,
                    "body": "[Literal example](https://example.invalid)",
                ],
                // A saved comparison can contain the retired category.
                ["category": "life", "title": "雾中的河岸", "private": true, "body": "清晨散步。"],
            ]
            return [
                "days": days, "events": days == 7 ? 957 : 12531, "links": days == 7 ? 1 : 5,
                "todos": days == 7 ? ["Check proofs"] : ["Check proofs", "补充地址"],
                "held": days == 7 ? 0 : 12, "pages": days == 7 ? 1 : 21,
                "start": days == 7 ? "2026-07-04T00:00:00+08:00" : "2026-06-11T00:00:00.000+08:00",
                "endExclusive": "2026-07-11T00:00:00+08:00",
                "records": days == 7 ? Array(records.prefix(1)) : records,
            ]
        }
        let bytes = try JSONSerialization.data(withJSONObject: ["short": payload(7), "long": payload(30)])
        try bytes.write(to: file)
        let data = try DreamComparisonData.read(file)
        precondition(data.short.count(.people) == 1 && data.long.count(.people) == 2)
        precondition(data.long.count(.knowledge) == 2)
        precondition(data.long.rows(.knowledge, query: "河岸").first?.isPrivate == true)
        precondition(data.short.count(nil) == 1 && data.long.count(nil) == 2)
        precondition(data.long.rows(.people, query: "NORA").count == 1)
        precondition(data.long.rows(.people, query: "印刷").first?.isPrivate == true)
        precondition(data.long.rows(nil, query: "地址").count == 1)
        precondition(data.long.rows(.tasks, query: "NORA").isEmpty)
        precondition(data.short.period(english: false) != nil && data.long.period(english: true) != nil)
        let bad = root.appendingPathComponent("invalid.json")
        let malformed = try JSONSerialization.data(withJSONObject: ["short": payload(30), "long": payload(7)])
        try malformed.write(to: bad)
        precondition((try? DreamComparisonData.read(bad)) == nil)
        let alias = root.appendingPathComponent("alias.json")
        try fm.createSymbolicLink(at: alias, withDestinationURL: file)
        precondition((try? DreamComparisonData.read(alias)) == nil)
        let frame = NSRect(x: 0, y: 0, width: 824, height: 566)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var count = 0
        func render<V: View>(_ content: V, name: String, english: Bool, dark: Bool) async throws {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(
                rootView: content.background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.locale, Locale(identifier: english ? "en_US" : "zh_CN"))
                    .environment(\.colorScheme, dark ? .dark : .light).environment(\.controlActiveState, .active))
            window.setContentSize(frame.size)
            view.frame = frame
            window.contentView = view
            try await Task.sleep(for: .milliseconds(180))
            view.layoutSubtreeIfNeeded()
            precondition(view.bounds.size == frame.size && view.fittingSize == frame.size, name)
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 824, pixelsHigh: 566, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            let png = rep.representation(using: .png, properties: [:])!
            precondition(png.count > 4200)
            try png.write(to: out.appendingPathComponent(name + ".png"))
            count += 1
        }
        for english in [false, true] {
            for dark in [false, true] {
                let name = (english ? "en" : "zh") + (dark ? "-dark" : "-light")
                try await render(
                    DreamComparison(home: home, day: day, english: english),
                    name: name, english: english, dark: dark)
            }
        }
        for (index, type) in (MemoryCategory.allCases.map(Optional.some) + [nil]).enumerated() {
            let english = index.isMultiple(of: 2)
            let panel = DreamComparisonPanel(
                data: data, english: english, length: index == 0 ? 7 : 30, category: type)
            try await render(
                panel.padding(22).frame(width: 824, height: 566),
                name: "section-\(index)", english: english, dark: !english)
        }
        let missing = day.addingTimeInterval(172800)
        try await render(
            DreamComparison(home: home, day: missing, english: false),
            name: "missing", english: false, dark: false)
        let original = try Data(contentsOf: file)
        precondition(count == 4 + MemoryCategory.allCases.count + 2 && original == bytes)
        print(
            "PASS: \(count) comparison renders, all categories, legacy records, to-dos, local date ranges, read-only, malformed and missing data, symlink rejection."
        )
    }
}
