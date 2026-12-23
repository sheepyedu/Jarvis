import Foundation

// Fixed bundled reader, no externally supplied arguments or import paths.
guard let archive = Bundle.main.url(forResource: "reader", withExtension: "pyz"),
      let python = Bundle.main.object(forInfoDictionaryKey: "JarvisPython") as? String
else { exit(2) }
let child = Process()
child.executableURL = URL(fileURLWithPath: python)
child.arguments = ["-I", "-S", "-B", archive.path]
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
