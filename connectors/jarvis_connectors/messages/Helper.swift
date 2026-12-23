import Foundation

// The signed build embeds a fixed program. No caller-controlled command,
// script path, environment search path or network listener.
let program = "__EMBEDDED_ENGINE__"
let child = Process()
child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
child.arguments = ["-I", "-S", "-B", "-c", program]
child.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"]
child.currentDirectoryURL = URL(fileURLWithPath: "/")
child.standardInput = FileHandle.nullDevice
child.standardOutput = FileHandle.nullDevice
child.standardError = FileHandle.nullDevice
do {
    try child.run()
    child.waitUntilExit()
    exit(child.terminationStatus)
} catch { exit(2) }
