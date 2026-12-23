import AppKit
import SwiftUI

@main struct MakeIcon {
    @MainActor static func main() throws {
        let view = ZStack {
            RoundedRectangle(cornerRadius: 196, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.23, green: 0.36, blue: 0.98), Color(red: 0.30, green: 0.20, blue: 0.91),
                            Color(red: 0.05, green: 0.09, blue: 0.32),
                        ], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 196, style: .continuous).strokeBorder(
                        .white.opacity(0.33), lineWidth: 6)
                )
                .shadow(color: .black.opacity(0.25), radius: 18, y: 14)
                .frame(width: 844, height: 844)
            Prism(icon: true).frame(width: 710, height: 710).offset(x: -25, y: 18)
        }.frame(width: 1024, height: 1024)
        let renderer = ImageRenderer(content: view)
        for n in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                renderer.scale = Double(n * scale) / 1024
                guard let image = renderer.cgImage,
                    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { exit(2) }
                let suffix = scale == 2 ? "@2x" : ""
                try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/icon_\(n)x\(n)\(suffix).png"))
            }
        }
    }
}
