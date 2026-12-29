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
    let size = CGSize(width: 800, height: 610)
    let dt = 1.0 / 60
    // Deliver synthetic events only to an offscreen view. No window or system event posting.
    let surface = AuroraSurface(gpu)
    var dismissals = 0
    surface.dismissEditor = { dismissals += 1 }
    func mouse(_ type: NSEvent.EventType, x: CGFloat = 421) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 180), modifierFlags: [], timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    for editing in [false, true] {
        surface.configure(dark: false, active: true, reduced: false, editing: editing, count: 0, dreaming: false)
        let before = surface.motion
        surface.mouseMoved(with: mouse(.mouseMoved))
        surface.mouseDown(with: mouse(.leftMouseDown))
        surface.mouseDragged(with: mouse(.leftMouseDragged, x: 230))
        surface.mouseUp(with: mouse(.leftMouseUp))
        precondition(dismissals == 0 && surface.motion == before)
        surface.mouseDown(with: mouse(.leftMouseDown))
        surface.mouseUp(with: mouse(.leftMouseUp))
        precondition(dismissals == (editing ? 1 : 0) && surface.motion == before)
    }

    for dark in [false, true] {
        var state = AuroraMotion(clock: 2)
        func capture(_ frame: AuroraFrame) throws -> Data {
            let image = try gpu.snapshot(size, frame)
            return image.dataProvider!.data! as Data
        }
        func headland(_ pixels: Data) -> Data {
            // Include the sun, ridges, antialiased edges and reflections inside the paper margin.
            let w = Int(size.width), x = w / 2
            let y = Int(size.height * 0.52 - min(155, size.height * 0.213))
            let sun = ((y - 10) * w + x + 22) * 4
            let ridge = ((y + 20) * w + x) * 4
            precondition(Array(pixels[sun..<sun+3]) == [44, 74, 220])
            precondition(Array(pixels[ridge..<ridge+3]) == (dark ? [174, 173, 143] : [125, 106, 66]))
            var result = Data()
            for row in (y - 18)...(y + 35) {
                let offset = (row * w + x - 105) * 4
                result.append(pixels[offset..<offset + 210 * 4])
            }
            return result
        }
        func tick(_ times: Int, editing: Bool = false) {
            for _ in 0..<times { state.advance(by: dt, editing: editing, reduced: false) }
        }
        let idle = try capture(state.frame(size, dark: dark))
        let printPixels = headland(idle)
        for time in [0.0, 1.2, 5.7, 11.3, 42, 112] {
            let later = try capture(AuroraFrame(size: size, time: time, dark: dark))
            precondition(later != idle && headland(later) == printPixels, "Only the ribbon should move")
        }
        let dream = try capture(state.frame(size, dark: dark, dreaming: true))
        tick(30)
        let drift = try capture(state.frame(size, dark: dark, dreaming: true))
        precondition(dream != idle && dream != drift)
        tick(9, editing: true)
        precondition(state.progress > 0.45 && state.progress < 0.9)
        let folding = try capture(state.frame(size, dark: dark))
        tick(60, editing: true)
        precondition(state.progress > 0.998)
        let folded = try capture(state.frame(size, dark: dark))
        state.typing = 1
        let typing = try capture(state.frame(size, dark: dark))
        precondition(Set([idle, folding, folded, typing]).count == 4)
        tick(2, editing: true)
        precondition(state.typing > 0 && state.typing < 1)
        tick(75)
        precondition(state.progress < 0.001)
        let clock = state.clock
        state.advance(by: dt, editing: true, reduced: true)
        precondition(state == AuroraMotion(clock: clock, progress: 1))
        state.advance(by: dt, editing: false, reduced: true)
        precondition(state == AuroraMotion(clock: clock))
    }
    print("Metal passed for light/dark, fixed print, moving ribbon, click dismissal, drag, fold, typing, Dream and reduced motion")
}
