import Foundation

// Signed launcher with a fixed entry point, no dynamic commands and no network.
let task = Process()
task.executableURL = URL(fileURLWithPath: "__RUNTIME__")
task.arguments = ["-I", "-S", "-B", "-c", "__PROGRAM__"]
task.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
task.currentDirectoryURL = URL(fileURLWithPath: "/")
task.standardInput = FileHandle.nullDevice
task.standardOutput = FileHandle.nullDevice
task.standardError = FileHandle.nullDevice
do {
    try task.run()
    task.waitUntilExit()
    exit(task.terminationStatus)
} catch { exit(2) }
