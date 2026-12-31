import MetalKit
import SwiftUI

final class FrameMeter: @unchecked Sendable {
    static let shared = FrameMeter()
    let lock = NSLock()
    var drawable = [Double]()
    var markers = [Double]()
    var mtime = [Double]()
    var start = 0.0
    func badge(_ time: Double) {
        lock.lock()
        defer { lock.unlock() }
        markers.append(CACurrentMediaTime())
        mtime.append(time)
    }
    func shown(_ t: Double) {
        lock.lock()
        defer { lock.unlock() }
        drawable.append(t)
    }
    func dump() {
        lock.lock()
        defer { lock.unlock() }
        let counts = [("idle", 1.0, 3.5), ("motion", 3.65, 6.15), ("fold", 6.30, 7.02), ("open", 7.45, 8.15)]
        for (name, a, b) in counts {
            for (type, values) in [("onScreen", drawable), ("icons", markers)] {
                let times = values.filter { $0 >= start + a && $0 <= start + b }.sorted()
                guard times.count > 1 else {
                    print(name, type, times.count)
                    continue
                }
                let steps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }.sorted()
                print(
                    name, type, "hz", Double(steps.count) / (times.last! - times.first!), "p50",
                    steps[steps.count / 2], "p95", steps[Int(Double(steps.count) * 0.95)], "max", steps.last!)
            }
        }
        print(
            "All frames", drawable.count, "Icon ticks", markers.count, "Repeated",
            zip(mtime, mtime.dropFirst()).filter { $0 == $1 }.count)
    }
}
@main enum Probe {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run() } catch { exit(2) }
            NSApplication.shared.terminate(nil)
        }
        NSApplication.shared.run()
    }
    @MainActor static func run() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let store = JarvisStore(
            dataFolder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let memory = MemoryStore(folder: store.home)
        ConnectorHub.shared.installBenchmark()
        let host = NSHostingView(
            rootView: RootDesk().environmentObject(store).environmentObject(memory)
                .environment(\.controlActiveState, .key).environment(\.colorScheme, .dark))
        let screen = NSScreen.screens.first!
        print("screen", screen.maximumFramesPerSecond, screen.backingScaleFactor)
        let w = NSWindow(
            contentRect: .init(x: screen.frame.midX - 580, y: screen.frame.midY - 374, width: 1160, height: 748),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = host
        w.level = .floating
        w.title = "MemoraX Work · Motion benchmark"
        w.orderFrontRegardless()
        FrameMeter.shared.start = CACurrentMediaTime()
        try await Task.sleep(for: .milliseconds(6250))
        store.composing = true
        try await Task.sleep(for: .milliseconds(1150))
        store.composing = false
        try await Task.sleep(for: .milliseconds(1100))
        print("visibility", w.isVisible, w.occlusionState.rawValue, NSApp.isRunning)
        w.orderOut(nil)
        FrameMeter.shared.dump()
    }
}
