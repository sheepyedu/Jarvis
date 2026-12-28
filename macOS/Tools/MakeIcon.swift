import AppKit

/// swiftc -parse-as-library Oddot/Orb.swift Tools/MakeIcon.swift -o .build/MakeIcon
/// .build/MakeIcon .build/Oddot.iconset && iconutil -c icns .build/Oddot.iconset -o Resources/Oddot.icns
@main struct MakeIcon {
    static func main() throws {
        guard CommandLine.arguments.count >= 2 else {
            FileHandle.standardError.write(Data("Usage: MakeIcon output.iconset [mobile-icon.png ...]\n".utf8))
            exit(2)
        }
        let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        // Mobile systems apply their own masks. Export a full-bleed RGB plate
        // so App Store validation does not see a transparent alpha channel.
        if CommandLine.arguments.count > 2 {
            guard let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw CocoaError(.featureUnsupported) }
            context.translateBy(x: 0, y: 1024)
            context.scaleBy(x: 1, y: -1)
            AizuriPlate.draw(context, small: false, masked: false)
            guard let image = context.makeImage(),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            for path in CommandLine.arguments.dropFirst(2) {
                try png.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
        }
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                guard let context = CGContext(
                    data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw CocoaError(.featureUnsupported) }
                let factor = CGFloat(pixels) / AizuriPlate.side
                context.translateBy(x: 0, y: CGFloat(pixels))
                context.scaleBy(x: factor, y: -factor)
                // Choose the cut by physical pixels, including 16 pt @2x.
                AizuriPlate.draw(context, small: pixels <= 32)
                guard let image = context.makeImage(),
                      let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                let suffix = scale == 2 ? "@2x" : ""
                try data.write(to: destination.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
            }
        }
    }
}
