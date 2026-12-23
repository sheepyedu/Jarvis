import MetalKit
import SwiftUI

extension AuroraGPU {
    /// An NSHostingView bitmap capture does not include CAMetalLayer. Render the actual Metal
    /// pipeline into a shared texture for the offline layout, pixel and animation tests.
    func snapshot(_ size: CGSize, _ frame: AuroraFrame) throws -> CGImage {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        let spec = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        spec.usage = [.renderTarget]
        spec.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: spec), let cmd = queue.makeCommandBuffer() else {
            throw CocoaError(.featureUnsupported)
        }
        draw(to: texture, frame: frame, on: cmd)
        cmd.commit()
        cmd.waitUntilCompleted()
        if let error = cmd.error { throw error }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let flags = CGBitmapInfo.byteOrder32Little.union(
            .init(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: flags,
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else {
            throw CocoaError(.fileReadUnknown)
        }
        return image
    }
}

struct AuroraStill: View {
    let gpu: AuroraGPU
    let dark, editing: Bool
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let frame = AuroraFrame(size: size, time: 2.0, dark: dark, focus: editing ? 1 : 0)
            if let image = try? gpu.snapshot(size, frame) {
                Image(decorative: image, scale: 1)
                    .resizable().frame(width: size.width, height: size.height)
            }
        }
    }
}

@MainActor func checkAurora(_ out: URL) throws {
    let gpu = try AuroraGPU()
    var state = AuroraMotion()
    let size = CGSize(width: 800, height: 610)
    let dt = 1.0 / 60
    for dark in [false, true] {
        state = AuroraMotion()
        state.clock = 2
        let pt = CGPoint(x: 191, y: 193)
        var samples: Set<Data> = []
        func capture() throws {
            // Compare at identical animation times to isolate the gesture from slow rotation.
            var frame = state.frame(size, dark: dark)
            frame.surface.z = 2
            let image = try gpu.snapshot(size, frame)
            samples.insert(image.dataProvider!.data! as Data)
        }
        func tick(_ times: Int, editing: Bool = false) {
            for _ in 0..<times { state.advance(by: dt, editing: editing, reduced: false) }
        }
        try capture()
        state.aim(pt, pressure: 0.86)
        tick(30)
        try capture()
        state.press(pt)
        tick(9)
        try capture()
        state.aim(CGPoint(x: 574, y: 474), pressure: 1.72)
        tick(16)
        try capture()
        state.destination.z = 0
        tick(9)
        try capture()
        tick(9, editing: true)
        precondition(state.progress > 0.45 && state.progress < 0.9)
        try capture()
        tick(60, editing: true)
        precondition(state.progress > 0.998 && state.hand.z < 0.001)
        try capture()
        state.typing = 1
        tick(2, editing: true)
        try capture()
        precondition(samples.count == 8, "Missing Metal gesture, editor or typing response")
        tick(75)
        precondition(state.progress < 0.001)
        let clock = state.clock
        state.press(pt)
        state.advance(by: dt, editing: true, reduced: true)
        precondition(state.clock == clock && state.hand == .zero && state.progress == 1 && state.age == 10)
    }
    print("Metal passed for light/dark, pointer, press, drag, release, focus, typing, reduced motion")
}
