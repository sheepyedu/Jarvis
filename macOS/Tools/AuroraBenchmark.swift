// Run Tools/check-aurora.sh with a previous Aurora.swift implementation.
// No windows, shared user data, downloads or display resolution changes.
import MetalKit

private struct Case {
    var label: String
    var focus: Double
    var typing = 0.0
}

private struct Inputs {
    var size: CGSize
    var time: Double
    var dark: Bool
    var scene: Case
}

private struct Comparison {
    let candidate: AuroraGPU
    let reference: OriginalGPU

    func target(_ w: Int, _ h: Int) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        guard let texture = candidate.device.makeTexture(descriptor: desc) else {
            throw CocoaError(.featureUnsupported)
        }
        return texture
    }

    @discardableResult func draw(_ baseline: Bool, _ f: Inputs, to texture: MTLTexture) throws -> Double {
        guard let c = candidate.queue.makeCommandBuffer() else { throw CocoaError(.featureUnsupported) }
        if baseline {
            reference.draw(
                to: texture,
                frame: OriginalFrame(
                    size: f.size, time: f.time, dark: f.dark, focus: f.scene.focus, typing: f.scene.typing), on: c)
        } else {
            candidate.draw(
                to: texture,
                frame: AuroraFrame(
                    size: f.size, time: f.time, dark: f.dark, focus: f.scene.focus, typing: f.scene.typing), on: c)
        }
        c.commit()
        c.waitUntilCompleted()
        if let error = c.error { throw error }
        precondition(c.status == .completed && c.gpuEndTime > c.gpuStartTime)
        return 1_000 * (c.gpuEndTime - c.gpuStartTime)
    }

    func benchmark(_ scenes: [Case]) throws {
        let image = try target(2000, 1200)
        print("GPU ms · 2000x1200 · 16 warm-up and 96 measured frames per implementation and mode")
        for scene in scenes {
            var a = [Double]()
            var b = [Double]()
            for index in -16..<96 {
                try autoreleasepool {
                    let input = Inputs(
                        size: CGSize(width: 1000, height: 600), time: 1.3 + Double(index + 16) * 0.161,
                        dark: index % 2 != 0, scene: scene)
                    // Alternate order every pair so neither variant always runs first in a given theme.
                    let first = (index / 2) % 2 == 0
                    let x = try draw(first, input, to: image)
                    let y = try draw(!first, input, to: image)
                    if index >= 0 {
                        a.append(first ? x : y)
                        b.append(first ? y : x)
                    }
                }
            }
            a.sort()
            b.sort()
            let x = (a[47] + a[48]) / 2
            let y = (b[47] + b[48]) / 2
            print(
                scene.label,
                String(
                    format: "median %.4f -> %.4f (%+.2f%%), p95 %.4f -> %.4f",
                    x, y, 100 * (y / x - 1), a[91], b[91]))
            fflush(stdout)
        }
    }

    func validate(_ scenes: [Case]) throws {
        var count = 0
        var changed = 0
        var total = 0
        var largest = 0
        var printChanges = 0
        for (w, h, s) in [(790, 670, 1.0), (1000, 600, 2.0), (1237, 803, 1.55)] {
            let image = try target(Int((Double(w) * s).rounded()), Int((Double(h) * s).rounded()))
            let bytes = 4 * image.width * image.height
            let region = MTLRegionMake2D(0, 0, image.width, image.height)
            var a = [UInt8](repeating: 0, count: bytes)
            var b = a
            for dark in [true, false] {
                for (i, scene) in scenes.enumerated() {
                    for t in [0.0, 1.3 + Double(i) * 0.819, 695.624, 63_097.0344, 251_189.9432] {
                        try autoreleasepool {
                            let f = Inputs(size: CGSize(width: w, height: h), time: t, dark: dark, scene: scene)
                            try draw(true, f, to: image)
                            image.getBytes(&a, bytesPerRow: 4 * image.width, from: region, mipmapLevel: 0)
                            try draw(false, f, to: image)
                            image.getBytes(&b, bytesPerRow: 4 * image.width, from: region, mipmapLevel: 0)
                            var delta = 0
                            // The old headland moved. AuroraChecks compares the fixed print across times.
                            let height = Double(h)
                            let printY = height * 0.52 - (height * 0.02 + min(152, height * 0.207)) * scene.focus
                                - min(155, height * 0.213) + 8
                            for j in a.indices where a[j] != b[j] {
                                if scene.focus < 0.55 {
                                    let x = (Double(j / 4 % image.width) + 0.5) * Double(w) / Double(image.width)
                                    let y = (Double(j / 4 / image.width) + 0.5) * height / Double(image.height)
                                    if hypot((x - Double(w) / 2) / 144, (y - printY) / 42) < 1.32 {
                                        printChanges += 1
                                        continue
                                    }
                                }
                                changed += 1
                                delta = max(delta, abs(Int(a[j]) - Int(b[j])))
                            }
                            if delta > 1 { print("Difference", scene.label, w, h, t, dark, delta) }
                            count += 1
                            total += bytes
                            largest = max(largest, delta)
                        }
                    }
                }
            }
        }
        print(
            "BGRA8 comparison ·", count, "pairs,", printChanges, "channel changes inside the print,",
            changed, "elsewhere, max delta outside the print", largest)
        precondition(largest <= 1 && changed * 10000 < total, "Aurora visual regression")
    }
}

@main enum AuroraBenchmark {
    static func main() throws {
        let compare = try Comparison(candidate: AuroraGPU(), reference: OriginalGPU())
        precondition(compare.candidate.device.registryID == compare.reference.device.registryID)
        print(compare.candidate.device.name)
        let states = [
            Case(label: "Idle", focus: 0),
            Case(label: "Folding", focus: 0.67),
            Case(label: "Typing", focus: 1, typing: 1),
        ]
        try compare.benchmark(states)
        try compare.validate(
            states + [
                Case(label: "Fading headland", focus: 0.32),
                Case(label: "Near crop", focus: 0.999, typing: 0.4),
                Case(label: "Cropped", focus: 0.9999, typing: 1),
                Case(label: "Folded", focus: 1),
            ])
    }
}
