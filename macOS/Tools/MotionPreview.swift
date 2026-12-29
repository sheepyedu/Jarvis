import Foundation
import MetalKit

/// Render the background, fold and typing pulses on a deterministic clock.
@main struct MotionPreview {
    static func main() throws {
        let gpu = try AuroraGPU()
        let size = CGSize(width: 1260, height: 860)
        var field = AuroraMotion()
        field.clock = 1.75
        for index in 0..<600 {
            let t = Double(index) / 60
            if [346, 362, 375, 383, 390, 408, 420].contains(index) { field.typing = min(1, field.typing + 0.75) }
            field.advance(by: 1.0 / 60, editing: (4.55..<7.52).contains(t), reduced: false)
            try autoreleasepool {
                let frame = try gpu.snapshot(size, field.frame(size, dark: true))
                guard let pixels = frame.dataProvider?.data else { throw CocoaError(.fileReadUnknown) }
                try FileHandle.standardOutput.write(contentsOf: pixels as Data)
            }
        }
    }
}
