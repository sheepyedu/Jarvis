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
                    // Report the first over-limit item, then stop asking the pasteboard for more data.
                    if count > ChatImageQueue.countLimit { return true }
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

// Share one decoder across editor imports. A burst of TIFFs may be
// small on the pasteboard yet occupy hundreds of MB per decoded bitmap.
@MainActor private enum ChatImageQueue {
    static let countLimit = 32
    static let byteLimit = 64 * 1024 * 1024
    private static var reserved = 0
    private static var jobs = 0

    static func submit(to editor: HomeComposer, bytes: Int = 0,
                       operation: @escaping @MainActor (HomeComposer, HomeComposer.DraftFiles) async -> Void) {
        guard editor.files.count + editor.pendingTransfers < countLimit, jobs < countLimit,
              bytes <= 24 * 1024 * 1024, bytes <= byteLimit - reserved else {
            editor.error = JarvisLanguage.text("附件数量或大小超限，请分批添加", "Too many or oversized attachments. Add in smaller batches.")
            return
        }
        // Order imports within one draft. Other drafts can read their drop
        // providers independently; only bitmap decoding needs serialization.
        let owner = editor.attachments
        let prior = owner.tail
        reserved += bytes
        jobs += 1
        owner.pendingTransfers += 1
        owner.tail = Task { [weak editor] in
            defer {
                reserved -= bytes
                jobs -= 1
                owner.pendingTransfers -= 1
                if owner.pendingTransfers == 0 { owner.tail = nil }
            }
            await prior?.value
            guard let editor, !owner.discarded else { return }
            await operation(editor, owner)
        }
    }

    // A stalled drag source must not lock all chat inputs. Ignore a callback
    // after timeout, including providers that reply from their cancel handler.
    @MainActor final class Drop {
        private var completion: CheckedContinuation<Data?, Never>?
        private var timer: Task<Void, Never>?
        private func finish(_ data: Data?) {
            guard let completion else { return }
            self.completion = nil
            timer?.cancel()
            timer = nil
            completion.resume(returning: data)
        }
        func read(_ provider: NSItemProvider, type: String) async -> Data? {
            await withCheckedContinuation { continuation in
                completion = continuation
                let progress = provider.loadDataRepresentation(forTypeIdentifier: type) { [weak self] data, _ in
                    Task { @MainActor in self?.finish(data) }
                }
                timer = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    finish(nil)
                    progress.cancel()
                }
            }
        }
    }
}

@MainActor extension HomeComposer {
    private static func convertImage(_ url: URL) -> Bool {
        !url.hasDirectoryPath && ["heic", "heif", "tif", "tiff", "bmp"].contains(url.pathExtension.lowercased())
    }
    private actor BitmapDecoder {
        static let shared = BitmapDecoder()
        func decode(_ data: Data?, file: URL?) -> Data? {
            autoreleasepool {
                if let data { return ChatTransfer.png(data) }
                guard let file, let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                    attrs.isRegularFile == true, let size = attrs.fileSize, size <= 24 * 1024 * 1024,
                    let content = try? Data(contentsOf: file, options: .mappedIfSafe)
                else { return nil }
                return ChatTransfer.png(content)
            }
        }
    }
    private func importBitmap(_ data: Data? = nil, file: URL? = nil, into owner: DraftFiles) async {
        let png = await BitmapDecoder.shared.decode(data, file: file)
        guard !owner.discarded else { return }
        if let png { pasteImage(png, into: owner) }
        else { owner.error = JarvisLanguage.text("图片无法解码或尺寸过大", "Invalid or oversized image") }
    }
    func loadImage(_ data: Data) {
        ChatImageQueue.submit(to: self, bytes: data.count) { editor, draft in await editor.importBitmap(data, into: draft) }
    }
    func intake(_ urls: [URL]) {
        for url in urls where url.isFileURL && !files.contains(url) {
            guard files.count + pendingTransfers < ChatImageQueue.countLimit else {
                error = JarvisLanguage.text("最多 32 个附件", "32 attachments maximum")
                break
            }
            if Self.convertImage(url) {
                ChatImageQueue.submit(to: self) { editor, draft in await editor.importBitmap(file: url, into: draft) }
            } else {
                attach([url])
            }
        }
        requestFocus()
    }
    func dropped(_ providers: [NSItemProvider]) -> Bool {
        var claimed = false
        for provider in providers {
            guard
                let type = ([UTType.fileURL.identifier] + ChatTransfer.imageIDs).first(where: {
                    provider.hasItemConformingToTypeIdentifier($0)
                })
            else { continue }
            claimed = true
            ChatImageQueue.submit(to: self) { editor, owner in
                let data = await ChatImageQueue.Drop().read(provider, type: type)
                guard !owner.discarded else { return }
                if type == UTType.fileURL.identifier, let data,
                   let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
                    if Self.convertImage(url) { await editor.importBitmap(file: url, into: owner) }
                    else { owner.attach([url]) }
                    if editor.attachments === owner { editor.requestFocus() }
                } else if let data, type != UTType.fileURL.identifier {
                    await editor.importBitmap(data, into: owner)
                } else {
                    owner.error = JarvisLanguage.text("无法读取拖入的文件", "Drop unavailable")
                }
            }
        }
        return claimed
    }
}

struct ChatDropZone: ViewModifier {
    @ObservedObject var work: HomeComposer
    @EnvironmentObject var app: JarvisStore
    @State private var targeted = false
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $targeted) { providers in
                guard !app.firstRunning else { return false }
                app.composing = true
                return work.dropped(providers)
            }.overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 20).fill(.indigo.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20).strokeBorder(
                                .indigo, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                        )
                        .overlay {
                            Label(app.t("松开以添加附件", "Drop to attach"), deskIcon: "paperclip").padding(12)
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
                        app.composer.text += text
                    }
                } else if flags.isEmpty && event.characters == "/" {
                    app.composer.text += "/"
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
