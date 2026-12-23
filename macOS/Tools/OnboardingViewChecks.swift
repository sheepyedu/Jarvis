import AppKit
import SwiftUI

/// Use a temporary copy of the application sources without the desktop @main,
/// with JARVIS_MEMORY_TEST enabled. No window is shown, and no sources are queried.
@main @MainActor enum OnboardingViewChecks {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("WelcomeView-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let out =
            CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? folder
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let priorLanguage = UserDefaults.standard.object(forKey: "language")
        defer { UserDefaults.standard.set(priorLanguage, forKey: "language") }
        let app = JarvisStore(dataFolder: folder.appendingPathComponent("desktop"))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 774, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var callbacks = 0
        var count = 0
        func render<V: View>(_ card: V, name: String, width: CGFloat, maxHeight: CGFloat, dark: Bool) async throws {
            let root = card.frame(width: width).padding(20).background(DeskBackground())
                .environment(\.locale, app.locale)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.controlActiveState, .active)
                .environmentObject(app)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: root)
            // Measure after attachment so that AppKit uses the window's real
            // display scale, style and control metrics.
            window.contentView = view
            try await Task.sleep(for: .milliseconds(60))
            view.layoutSubtreeIfNeeded()
            let height = ceil(view.fittingSize.height)
            let size = NSSize(width: width + 40, height: height)
            print(name, "view height", height - 40)
            precondition(height > 70 && height <= maxHeight + 40, "\(name) \(view.fittingSize)")
            precondition(view.fittingSize.width == size.width, "\(name) \(view.fittingSize)")
            window.setContentSize(size)
            view.frame = NSRect(origin: .zero, size: size)
            try await Task.sleep(for: .milliseconds(100))
            view.layoutSubtreeIfNeeded()
            precondition(
                view.bounds.size == size && ceil(view.fittingSize.height) <= height,
                "\(name) expected \(size), bounds \(view.bounds.size), fitting \(view.fittingSize)")
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)!
            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            let png = rep.representation(using: .png, properties: [:])!
            precondition(png.count > 2000 && callbacks == 0, name)
            try png.write(to: out.appendingPathComponent(name + ".png"))
            count += 1
        }
        for english in [false, true] {
            app.english = english
            for dark in [false, true] {
                let tag = (english ? "en" : "zh") + (dark ? "-dark" : "-light")
                func card(_ n: Int, waiting: Bool = false) -> DreamWelcomeCard {
                    DreamWelcomeCard(
                        connected: n, waiting: waiting, onConnect: { callbacks += 1 },
                        onStart: { _ in callbacks += 1 },
                        onLater: { callbacks += 1 })
                }
                let progress = FirstDreamProgress(phase: .reviewing, indexed: 184675, recent: 45845,
                    retrieved: 1473, proposed: 78, queries: 116, written: 76, batches: 9, pairs: 8)
                let info = DreamingEngine.FirstProgress(total: 184675, processed: 0, pages: 0, created: 0,
                    missing: [], discovery: progress)
                for width: CGFloat in [420, 690] {
                    try await render(FirstDreamCaption(info: info, english: english, paused: false) { callbacks += 1 },
                        name: "review-\(Int(width))-" + tag, width: width, maxHeight: 112, dark: dark)
                }
                try await render(FirstDreamHelp(english:english), name:"details-"+tag,width:360,maxHeight:480,dark:dark)
                var retry=info
                retry.discovery?.attempt=2
                retry.discovery?.retrieved=4105
                retry.discovery?.thisAttempt=9
                retry.discovery?.currentProposals=23
                try await render(FirstDreamCaption(info:retry,english:english,paused:false){callbacks+=1},
                                 name:"retry-"+tag,width:530,maxHeight:140,dark:dark)
                try await render(card(18), name: "ready-" + tag, width: 560, maxHeight: 325, dark: dark)
                try await render(card(0), name: "empty-" + tag, width: 420, maxHeight: 370, dark: dark)
                try await render(
                    card(1, waiting: true), name: "waiting-" + tag, width: 560, maxHeight: 255, dark: dark)
                try await render(
                    DreamPickHeader { callbacks += 1 }, name: "pick-" + tag, width: 690, maxHeight: 80, dark: dark)
            }
        }
        precondition(count == 32 && callbacks == 0)
        print(
            "PASS: 32 onboarding and first pass renders, English and Chinese, light and dark, narrow and standard, no implicit actions."
        )
    }
}
