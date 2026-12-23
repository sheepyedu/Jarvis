import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ChatTransfer {
    static let imageIDs = [
        UTType.png.identifier, UTType.jpeg.identifier, UTType.tiff.identifier, UTType.heic.identifier,
        UTType.webP.identifier, UTType.gif.identifier, UTType.image.identifier,
    ]
    static var pasteTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + imageIDs.map { NSPasteboard.PasteboardType($0) }
    }
    static func png(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= 24 * 1024 * 1024,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w <= 32000, h <= 32000, w * h <= 64_000_000
        else { return nil }
        if CGImageSourceGetType(source) as String? == UTType.png.identifier { return data }
        let config: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, config as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
    static func urls(_ board: NSPasteboard) -> [URL] {
        let urls =
            (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL])?.map {
                $0 as URL
            } ?? []
        if !urls.isEmpty { return urls }
        return board.pasteboardItems?.compactMap {
            guard let value = $0.string(forType: .fileURL), let url = URL(string: value), url.isFileURL else {
                return nil
            }
            return url
        } ?? []
    }
    @MainActor @discardableResult static func paste(
        _ board: NSPasteboard, files: ([URL]) -> Void, image: (Data) -> Void
    ) -> Bool {
        let refs = urls(board)
        if !refs.isEmpty {
            files(refs)
            return true
        }
        var count = 0
        for item in board.pasteboardItems ?? [] {
            for type in pasteTypes.dropFirst() where item.types.contains(type) {
                if let data = item.data(forType: type), !data.isEmpty {
                    image(data)
                    count += 1
                    break
                }
            }
        }
        if count == 0, let representation = board.availableType(from: Array(pasteTypes.dropFirst())),
            let data = board.data(forType: representation)
        {
            image(data)
            count += 1
        }
        return count > 0
    }
}

@MainActor extension WorkSession {
    func loadImage(_ data: Data) {
        let owner = address
        pendingTransfers += 1
        Task { [weak self] in
            let png = await Task.detached(priority: .userInitiated) { ChatTransfer.png(data) }.value
            guard let self else { return }
            defer { self.pendingTransfers -= 1 }
            guard self.address == owner else { return }
            if let png { self.pasteImage(png) } else { self.error = JarvisLanguage.text("图片无法解码或尺寸过大", "Invalid or oversized image") }
        }
    }
    func intake(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            if ["heic", "heif", "tif", "tiff", "bmp"].contains(url.pathExtension.lowercased()), !url.hasDirectoryPath
            {
                let owner = address
                pendingTransfers += 1
                Task { [weak self] in
                    let png = await Task.detached(priority: .userInitiated) { () -> Data? in
                        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                            size <= 24 * 1024 * 1024,
                            let data = try? Data(contentsOf: url, options: .mappedIfSafe)
                        else { return nil }
                        return ChatTransfer.png(data)
                    }.value
                    guard let self else { return }
                    defer { self.pendingTransfers -= 1 }
                    guard self.address == owner else { return }
                    if let png { self.pasteImage(png) } else { self.error = JarvisLanguage.text("无法读取图片", "Cannot read image") }
                }
            } else {
                attach([url])
            }
        }
        requestFocus()
    }
    func dropped(_ providers: [NSItemProvider]) -> Bool {
        let owner = address
        var claimed = false
        for provider in providers {
            guard
                let type = ([UTType.fileURL.identifier] + ChatTransfer.imageIDs).first(where: {
                    provider.hasItemConformingToTypeIdentifier($0)
                })
            else { continue }
            pendingTransfers += 1
            claimed = true
            provider.loadDataRepresentation(forTypeIdentifier: type) { [weak self] data, _ in
                Task { @MainActor in
                    guard let self else { return }
                    defer { self.pendingTransfers -= 1 }
                    guard self.address == owner else { return }
                    if type == UTType.fileURL.identifier, let data,
                        let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL
                    {
                        self.intake([url])
                    } else if let data, type != UTType.fileURL.identifier {
                        self.loadImage(data)
                    } else {
                        self.error = JarvisLanguage.text("无法读取拖入的文件", "Drop unavailable")
                    }
                }
            }
        }
        return claimed
    }
}

struct ChatDropZone: ViewModifier {
    @ObservedObject var work: WorkSession
    @EnvironmentObject var app: JarvisStore
    @State private var targeted = false
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $targeted) { providers in
                guard !app.firstRunning else {return false}
                if work.homeEditor { app.composing = true }
                return work.dropped(providers)
            }.overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 20).fill(.indigo.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20).strokeBorder(
                                .indigo, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        )
                        .overlay {
                            Label(app.t("松开以添加附件", "Drop to attach"), systemImage: "paperclip").padding(12)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Collapsed Home has no editable responder. Only intercept the composer's own shortcuts
/// in this key window, never keystrokes in another field, sheet or application.
struct ChatLandingKeys: NSViewRepresentable {
    let app: JarvisStore
    final class KeyView: NSView {
        weak var app: JarvisStore?
        var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let app = self.app, let window = self.window, window.isKeyWindow,
                    event.window === window, window.attachedSheet == nil, !(window.firstResponder is NSTextView),
                    app.section == .jarvis, app.mode == .chat, !app.composing, app.activeChat == nil
                else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                if flags == [.command] && event.keyCode == 9 {
                    let input = app.chatInput
                    if !ChatTransfer.paste(.general, files: input.intake, image: input.loadImage) {
                        guard let text = NSPasteboard.general.string(forType: .string) else { return event }
                        app.draft += text
                    }
                } else if flags.isEmpty && event.characters == "/" {
                    app.draft += "/"
                } else {
                    return event
                }
                app.composing = true
                app.chatInput.requestFocus()
                return nil
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.app = app
        return view
    }
    func updateNSView(_ view: KeyView, context: Context) { view.app = app }
}
