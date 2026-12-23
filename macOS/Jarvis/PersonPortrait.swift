import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension MemoryRecord {
    var hasPortrait: Bool { category == .people && (photo != nil || samplePortraitIndex != nil) }
}

/// Bound the stored thumbnail, strip the source metadata and avoid decoding a camera file on the UI thread.
enum PortraitPhoto {
    static func thumbnail(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard url.isFileURL, info.isRegularFile == true, let size = info.fileSize, size <= 32 * 1024 * 1024,
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            (1...20000).contains(width), (1...20000).contains(height), width * height <= 100_000_000
        else { throw CocoaError(.fileReadCorruptFile) }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: min(768, 192 * max(width, height) / min(width, height)),
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let context = CGContext(
                data: nil, width: 192, height: 192, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        let scale = 192.0 / CGFloat(min(image.width, image.height))
        let w = CGFloat(image.width) * scale
        let h = CGFloat(image.height) * scale
        context.setFillColor(gray: 0.93, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 192, height: 192))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (192 - w) / 2, y: (192 - h) / 2, width: w, height: h))
        let bytes = NSMutableData()
        guard let thumb = context.makeImage(),
            let encoder = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        CGImageDestinationAddImage(encoder, thumb, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(encoder), bytes.length <= 65536 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return bytes as Data
    }

    @MainActor private static let cache: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    @MainActor static func image(_ data: Data) -> NSImage? {
        if let found = cache.object(forKey: data as NSData) { return found }
        guard let cg = GitHubProfile.thumbnail(data) else { return nil }
        let image = NSImage(cgImage: cg, size: .zero)
        cache.setObject(image, forKey: data as NSData)
        return image
    }
}

extension MemoryRecord {
    /// Separate the display name from old generated titles. Keep the original
    /// title, aliases, contact identity and all matching keys intact.
    var personName: String {
        guard category == .people else { return title }
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = ["｜", "|", "（", "(", "【", "[", " — ", " – ", " - ", " / ", "：", "　｜", "\n"]
        let end = separators.compactMap { text.range(of: $0)?.lowerBound }.min() ?? text.endIndex
        let name = text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? text : name
    }

    var personSubtitle: String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = title.dropFirst(personName.count)
            .trimmingCharacters(in: CharacterSet(charactersIn: "|｜:：—–-/ ").union(.whitespacesAndNewlines))
        return tail
    }
}

/// Keep full words when possible. Split unspaced names between graphemes,
/// never replacing the end of a name with an ellipsis.
struct PersonNameLabel: View {
    let row: MemoryRecord
    let diameter: CGFloat

    static func lines(_ name: String) -> [String] {
        guard name.count > 4 else { return [name] }
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count > 1 {
            let split =
                (1..<words.count).min {
                    abs(words.prefix($0).joined(separator: " ").count * 2 - name.count)
                        < abs(words.prefix($1).joined(separator: " ").count * 2 - name.count)
                } ?? 1
            return [words.prefix(split).joined(separator: " "), words.dropFirst(split).joined(separator: " ")]
        }
        let half = (name.count + 1) / 2
        return [String(name.prefix(half)), String(name.dropFirst(half))]
    }

    var body: some View {
        let lines = Self.lines(row.personName)
        // Find a common font size for both lines instead of shrinking one surname.
        let target = min(17, diameter * (lines.count == 1 ? 0.24 : 0.19))
        let font = NSFont.systemFont(ofSize: target, weight: .semibold)
        let width = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let inset = diameter * (lines.count == 1 ? 0.85 : 0.77)
        let size = target * min(1, inset / max(width, 1))
        VStack(spacing: 0) {
            ForEach(lines.indices, id: \.self) { i in
                Text(verbatim: lines[i]).lineLimit(1).minimumScaleFactor(0.1)
                    .font(.system(size: size, weight: .semibold))
                    .frame(width: inset)
            }
        }
        .frame(width: diameter, height: diameter)
        .accessibilityElement(children: .ignore).accessibilityLabel(row.personName)
    }
}

struct PersonPortrait: View {
    let row: MemoryRecord
    let diameter: CGFloat

    var body: some View {
        Group {
            if let photo = row.photo, let image = PortraitPhoto.image(photo) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill().privacySensitive()
            } else if let index = row.samplePortraitIndex {
                SamplePortrait(index: index).equatable()
            } else {
                PersonNameLabel(row: row, diameter: diameter)
            }
        }.frame(width: diameter, height: diameter).clipShape(Circle()).accessibilityHidden(true)
    }
}

struct PortraitChooser: View {
    @EnvironmentObject private var app: JarvisStore
    @Binding var draft: MemoryRecord
    @Binding var loading: Bool
    @State private var invalid = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: choose) {
                if loading {
                    ProgressView().controlSize(.small).frame(width: 42, height: 42)
                } else if draft.photo != nil {
                    PersonPortrait(row: draft, diameter: 42)
                } else {
                    Image(systemName: "camera").font(.system(size: 16)).foregroundStyle(.secondary)
                        .frame(width: 42, height: 42).background(.quaternary.opacity(0.6), in: Circle())
                }
            }.buttonStyle(.plain).accessibilityLabel(app.t("选择头像", "Choose photo"))
            Button(draft.photo == nil ? app.t("添加头像", "Add photo") : app.t("更换头像", "Change photo"), action: choose)
                .buttonStyle(QuietPill(compact: true))
            if draft.photo != nil {
                Button(app.t("移除头像", "Remove photo")) { draft.photo = nil }.buttonStyle(.plain).foregroundStyle(
                    .secondary)
            }
        }.disabled(loading)
            .alert(app.t("无法打开图片", "Cannot open image"), isPresented: $invalid) {
                Button(app.t("好", "OK")) {}
            } message: {
                Text(app.t("请选择 32 MB 以内的本机图片。", "Choose a local image up to 32 MB."))
            }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = app.t("头像只在本机保存为小图。", "Only a small thumbnail is saved on this Mac.")
        guard panel.runModal() == .OK, let file = panel.url else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try PortraitPhoto.thumbnail(file) }
                    .value
                if draft.category == .people { draft.photo = data }
            } catch { invalid = true }
        }
    }
}
