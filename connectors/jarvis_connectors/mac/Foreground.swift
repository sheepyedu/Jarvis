import AppKit

let app = NSWorkspace.shared.frontmostApplication
// Only a bundle identifier and a sample timestamp. No front window title or input events.
let sample: [String:Any] = [
    "bundle_id":app?.bundleIdentifier ?? "",
    "sampled_at":ISO8601DateFormatter().string(from:Date())
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject:sample))
