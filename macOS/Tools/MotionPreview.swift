import Foundation
import MetalKit

/// Render the live background alone. Uses a deterministic path, no real pointer or window capture.
@main struct MotionPreview {
    static func main() throws {
        let gpu = try AuroraGPU()
        let size = CGSize(width: 1260, height: 860)
        var field = AuroraMotion()
        field.clock = 1.75
        for index in 0..<600 {
            let t = Double(index) / 60
            if t >= 1 && t < 4.2 {
                let a = (t - 1) * 0.94 - 2.7
                let distance = 0.79 + 0.13 * cos(t * 5.35)
                let point = CGPoint(x: 630 + distance * 540 * cos(a), y: 447 + distance * 330 * sin(a))
                if index == 145 { field.press(point) }
                field.aim(point, pressure: index < 145 ? 0.86 : 1.72)
            } else {
                field.destination.z = 0
            }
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
