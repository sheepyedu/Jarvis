import Foundation
import Vision
import ImageIO

// Local OCR of only the curated guide images. Never save OCR text or user identifiers.
enum GuideFixtureCheck {
    static func run(in root: URL) throws {
        let fm = FileManager.default
        let allowed = Set([
            "jarvis-pulse","just-press-record","github","feishu","x","notion","zoom","tencent-meeting","browser","calendar","eml",
            "imap","messages","whatsapp","gmail","codex","antigravity","claude","orca","usage","jarvis"
        ])
        var count = 0
        for folder in allowed.sorted() {
            let dir = root.appendingPathComponent(folder)
            let urls = try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.isSymbolicLinkKey])
                .filter { $0.pathExtension=="png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            precondition(!urls.isEmpty)
            for url in urls {
                precondition(url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path+"/"))
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans","en-US"]
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(url:url).perform([request])
                let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
                let text = lines.joined(separator:" ").lowercased().replacingOccurrences(of:" ",with:"")
                let bad = ["/users/", "/private/", "/var/folders/", "jarvisguidefixtures", "github_pat_", "ghp_", "sk-ant-"]
                if bad.contains(where:{text.contains($0)}) || lines.count<3 {
                    print("FAIL review",folder,url.lastPathComponent)
                    exit(1)
                }
                let markers = ["授权","目录","同步","登录","导入","访问","已选","保存","连接","设置","选择"].filter(text.contains)
                print("PASS",folder,url.lastPathComponent,lines.count,"lines",markers.joined(separator:" "))
                count += 1
            }
        }
        print("Checked",count,"guide images")
    }
}
guard CommandLine.arguments.count == 2 else { exit(64) }
try GuideFixtureCheck.run(in:URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))
