import SwiftUI

@main @MainActor enum MessageActionsChecks {
    static func main() async throws {
        let draft = "  已写好的草稿 @文档\n保留换行\n"
        let quoted = TranscriptQuote.draft(draft,replyingTo:"/plan\r\n\r\n下一步",by:"小组 A\nCodex",english:false)
        let parts = TranscriptQuote.split(quoted)
        precondition(parts?.header == "回复 小组 A Codex：" && parts?.rest == draft)
        precondition(parts?.excerpt == "/plan\n\n下一步")
        precondition(quoted.hasPrefix("> 回复 ") && quoted.contains("\n> /plan\n>\n> 下一步\n\n"))
        let second = TranscriptQuote.draft("",replyingTo:quoted,by:"You",english:true)
        precondition(TranscriptQuote.split(second)?.excerpt == draft.trimmingCharacters(in:.whitespacesAndNewlines))
        precondition(TranscriptQuote.split(second)?.rest == "")
        let huge = String(repeating:"👩‍🔬",count:550)
        let clip = TranscriptQuote.draft("",replyingTo:huge,by:"Claude Code",english:true)
        precondition(TranscriptQuote.split(clip)?.excerpt == String(huge.prefix(499)) + "…")
        precondition(TranscriptQuote.split("> Replying to You:\nhello") == nil)
        precondition(TranscriptQuote.draft(draft,replyingTo:"  ",by:"You",english:true) == draft)
        print("PASS quote, nesting, line endings, Unicode limit, command as quoted text, draft preserved")

        let plain = "页面 https://example.org/page 和 \u{60}https://example.org/script\u{60} [拒绝](file:///tmp/test) https://user:password@example.org"
        guard case .prose(let body,_) = WorkMarkdown(plain).blocks.first?.content else { preconditionFailure() }
        precondition(body.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/page"])
        print("PASS explicit web address detection, inline code, credentials and file scheme guarded")
        let fs = FileManager.default
        let fixture = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let base = fixture.appendingPathComponent("scope",isDirectory:true)
        let neighbor = fixture.appendingPathComponent("scope-other",isDirectory:true)
        try fs.createDirectory(at:base,withIntermediateDirectories:true)
        defer { try? fs.removeItem(at:fixture) }
        try fs.createDirectory(at:neighbor,withIntermediateDirectories:true)
        let sample = base.appendingPathComponent("示例 文档.swift")
        let other = neighbor.appendingPathComponent("test.swift")
        try Data().write(to:sample)
        try Data().write(to:other)
        try fs.createSymbolicLink(at:base.appendingPathComponent("link.swift"),withDestinationURL:other)
        try fs.createSymbolicLink(at:base.appendingPathComponent("dir"),withDestinationURL:neighbor)
        let md = "[文件](示例%20文档.swift#L7) \u{60}示例 文档.swift:42:5\u{60} [位置](<示例 文档.swift>) [重复](示例%20文档.swift#L7)"
        let paths = TranscriptFile.candidates(in:md)
        precondition(TranscriptFile.candidates(in:"文件 ./src/module.swift:18:2。").first?.path == "src/module.swift")
        precondition(TranscriptFile.candidates(in:"https://example.org/File.swift").isEmpty)
        let rootAlias = fixture.appendingPathComponent("alias")
        try fs.createSymbolicLink(at:rootAlias,withDestinationURL:base)
        precondition(paths.allSatisfy { $0.resolve(in:rootAlias) == nil })
        precondition(paths.count == 3 && paths.map(\.location) == ["#L7",":42:5",""])
        precondition(paths.allSatisfy { $0.resolve(in:base)?.path == sample.resolvingSymlinksInPath().path })
        precondition(TranscriptFile.parse(sample.absoluteString)?.resolve(in:base) != nil)
        precondition(TranscriptFile.parse(sample.path)?.resolve(in:base) != nil)
        for forbidden in ["/etc/passwd",other.path,"../scope-other/test.swift","./../scope-other/test.swift",
                          "%2e%2e%2fscope-other/test.swift",".hidden",".ssh/config","~/.ssh/id_rsa","link.swift",
                          "dir/test.swift","file://remote/path.txt","javascript:open('bad')","//remote/home/file.txt",
                          "https://example.org/file.txt","data:abc","missing.swift"] {
            precondition(TranscriptFile.parse(forbidden)?.resolve(in:base) == nil,forbidden)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect:NSRect(x:-9000,y:-9000,width:440,height:400),
                              styleMask:.borderless,backing:.buffered,defer:false)
        let quote = TranscriptQuote.draft("请给我看完整的修改。",replyingTo:"已核对示例文件。",by:"Codex",english:false)
        let sampleUI = VStack(alignment:.leading,spacing:14) {
            TranscriptUserText(text:quote)
                .padding(12).background(Color.blue.opacity(0.09),in:.rect(cornerRadius:14))
            WorkCodePanel(snippet:.init(language:"swift",code:"let count = 42"),
                          english:false, showPreview:false)
                .environment(\.transcriptQuote,{ _ in preconditionFailure("unexpected action") })
            TranscriptFiles(source:md,root:base,english:false)
        }.padding(18).frame(width:440).fixedSize(horizontal:false,vertical:true)
            .background(Color.white).environment(\.colorScheme,.light)
        let view = NSHostingView(rootView:sampleUI)
        window.contentView = view
        let initial = view.fittingSize
        for _ in 0..<50 {
            try await Task.sleep(for:.milliseconds(60))
            if view.fittingSize.height > initial.height { break }
        }
        let size = view.fittingSize
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        precondition(size.width == 440 && size.height > initial.height && !window.isVisible)
        let data = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:data)
        let output = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        try data.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent("quote-and-files.png"))
        print("PASS hidden window, code controls, quote and local files loaded",size)
        try fs.removeItem(at:sample)
        try fs.createSymbolicLink(at:sample,withDestinationURL:other)
        precondition(paths.allSatisfy { $0.resolve(in:base) == nil })
        precondition(TranscriptFile.candidates(in:String(repeating:"a",count:262145)+md).isEmpty)
        let many = (1...100).map { "[\($0)](doc\($0).swift)" }.joined(separator:" ")
        precondition(TranscriptFile.candidates(in:many).count == 40)
        print("PASS local paths, line anchor, URL encoding, dedup, size limits, outside scope, symlink changes")
    }
}
