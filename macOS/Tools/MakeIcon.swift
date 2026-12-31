import Foundation

/// Export the canonical bundle icon without redrawing the artwork.
@main struct MakeIcon {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let icon = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/MemoraXWork.icns")
        let export = Process()
        export.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        export.arguments = ["-c", "iconset", "-o", CommandLine.arguments[1], icon.path]
        try export.run()
        export.waitUntilExit()
        if export.terminationStatus != 0 { exit(export.terminationStatus) }
    }
}
