import AVKit
import SwiftUI

/// AVFoundation can report readyToPlay on a partially written fast-start MP4.
/// Inspect only top-level lengths, never load the media data. Unknown formats,
/// unbounded boxes and long fragmented streams fall through to AVFoundation.
enum MediaIntegrity {
    static func mayOpen(_ url: URL) async -> Bool {
        guard url.isFileURL else { return false }
        return await Task.detached(priority: .userInitiated) { completeBoxLengths(url) }.value
    }

    static func completeBoxLengths(_ url: URL) -> Bool {
        guard url.isFileURL, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            guard size > 0 else { return false }
            guard ["mp4","m4v","mov","m4a"].contains(url.pathExtension.lowercased()) else { return true }
            var offset: UInt64 = 0
            for _ in 0..<256 {
                if offset == size { return true }
                let remaining = size - offset
                // Some encoders pad the end of a valid file with a few zero bytes.
                guard remaining >= 8 else { return offset > 0 }
                try handle.seek(toOffset:offset)
                guard let header = try handle.read(upToCount:16), header.count >= 8 else { return false }
                let kind = String(decoding:header[4..<8], as:UTF8.self)
                if offset == 0 && !["ftyp","moov","mdat","free","wide","skip","styp"].contains(kind) { return true }
                var length = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                if length == 0 { return true }
                if length == 1 {
                    guard header.count >= 16 else { return false }
                    length = header[8..<16].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                    guard length >= 16 else { return false }
                }
                guard length >= 8 && length <= remaining else { return false }
                offset += length
            }
            return true
        } catch { return false }
    }
}

/// A direct native view keeps AVPlayerView available even with release dead stripping.
struct ChatPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    final class PlayerView: AVPlayerView {
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let window, window !== newWindow {
                player?.pause()
                NotificationCenter.default.removeObserver(self, name: NSWindow.didMiniaturizeNotification, object: window)
                NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            }
            super.viewWillMove(toWindow: newWindow)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            for event in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
                NotificationCenter.default.addObserver(self, selector:#selector(pausePlayback(_:)), name:event, object:window)
            }
        }
        @objc private func pausePlayback(_ note: Notification) { player?.pause() }
    }

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView(frame: .zero)
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }
    func updateNSView(_ view: PlayerView, context: Context) {
        if view.player !== player { view.player?.pause(); view.player = player }
    }
    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
